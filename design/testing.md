# Testing — how the install script is exercised

How this project is tested and why it is tested that way: what the Docker harness can and
cannot reach, the BATS mocking patterns the suite relies on, and what is out of reach of any
harness. Written for someone about to add or change a test.

It describes the harness as it is; the scripts are the truth, not this file. The command to run
the suite lives in `AGENTS.md`, the reasoning here, and a *why* that shaped the project belongs
in `decisions.md` instead.

## Running the tests

```bash
bash run_tests
```

The test suite runs inside a Docker container and downloads packages from the
internet during setup. Allow up to **5 minutes** depending on network speed.

## The problem

The install script does things that are inherently hard to test in isolation:

- Calls `efibootmgr` to delete UEFI boot entries — dangerous on a real host
- Calls `mokutil` to check/enroll MOK keys — needs real UEFI NVRAM
- Calls `bootctl` — needs an EFI system partition and UEFI firmware
- Requires Ubuntu 26.04+, root, UEFI boot, and dracut
- Requires a human-interactive reboot cycle (MokManager blue screen)
- Calls `apt-get` — modifies the running system

## Why Docker is used (and what it cannot do)

Docker containers do not emulate UEFI firmware — there is no EFI NVRAM, no real
`mokutil`, no real `efibootmgr`. Those commands must still be stubbed. However,
Docker gives us a real Ubuntu 26.04 environment with true root access and a
throwaway filesystem, which eliminates most other testing obstacles:

- Root is real — the `EUID` check passes without any tricks
- `/etc/os-release` is real — the Ubuntu version check passes for free
- All other paths (`/etc/mok`, `/etc/kernel`, `/etc/apt`) are writable and
  discarded when the container exits — no host contamination

The one remaining obstacle is `/sys/firmware/efi`: Docker deliberately masks
`/sys/firmware` with an empty tmpfs in every container. This is a hardcoded
Docker security feature ("masked paths") that prevents containers from reading
host firmware data. It cannot be overridden without `--privileged`.

### Why not `--privileged`

`--privileged` removes all container isolation and gives the container full access
to the host kernel, devices, and filesystem. If the script (or a bug in a test)
does something destructive, it can escape the sandbox and damage the host — exactly
the scenario we are trying to prevent. It is never used.

### Why bind-mount does not work

Bind-mounting a host directory at `/sys/firmware/efi` or `/sys/firmware` fails
because Docker applies its masked-paths tmpfs after processing bind-mounts,
overwriting them. This was confirmed experimentally: the mount table inside the
container shows a tmpfs at `/sys/firmware` regardless of what is passed via `-v`.

### Why an env var override is used for EFI_SYS_DIR

Since bind-mount cannot work and `--privileged` is off the table, the script
exposes a single env var: `EFI_SYS_DIR=${EFI_SYS_DIR:-/sys/firmware/efi}`.
In production it resolves to the real path. In tests, `run_tests` passes
`-e EFI_SYS_DIR=/tmp/fake-efi` and `setup()` creates that directory.
This is a legitimate parameterization, not test pollution: the path is an
environment detail, not a hardcoded truth.

## Why "just use a real VM with Ubuntu installed" is overkill

It works, but setting one up manually (install Ubuntu, configure BIOS, run script,
reboot, interact with MokManager, check results) is a slow, non-reproducible,
non-automatable process. It also requires manual BIOS interaction for Secure Boot
enrollment, which cannot be scripted.

## Why running efibootmgr on the host is dangerous

`efibootmgr` writes directly to UEFI NVRAM. If you run step 7 on the host (which
deletes any "Linux Boot Manager" entry), you risk deleting your host's own boot
entries. Some UEFI implementations are buggy and misbehave under unexpected write
patterns. Depending on what's in the NVRAM, you could make the host unbootable.
**Never run the install script or efibootmgr on the development host.**

---

## Unit tests with BATS + command mocking

[BATS](https://github.com/bats-core/bats-core) (Bash Automated Testing System)
runs bash scripts as unit tests. Together with
[bats-mock](https://github.com/buildkite-plugins/bats-mock), you can stub any
external command to return a controlled output/exit code, without touching the
real system.

### What this covers

Almost everything except the actual UEFI interactions:

| Script step | Testable with mocking? | Notes |
|---|---|---|
| Precondition checks | Yes | Fake `/etc/os-release`, fake `/sys/firmware/efi`, stub `command -v dracut` |
| Step 1: MOK key generation | Yes | `openssl` runs for real; check file existence and permissions |
| Step 2: MOK enrollment logic | Partial | Stub `mokutil`; can test all three branches (enrolled, pending, not enrolled) but not actual NVRAM interaction |
| Step 3: apt install | Yes | Stub `apt-get` to exit 0 |
| Step 4: Config file writing | Yes | Write to temp dir; diff the output |
| Step 5: ESP detection + validation | Yes | Stub `bootctl --print-esp-path` to return a temp dir; `stub_df` controls reported size/avail for all four thresholds |
| Step 6: systemd-boot install | Partial | Stub `apt-get`; cannot test postinst UKI generation |
| Step 7: Harden ESP mount | Yes | Check fstab modification |
| Step 8: UEFI entry cleanup | Yes | Stub `efibootmgr`; test both "entry found" and "no entry" branches |
| Step 9: Signing + deploy | Yes | `sbsign` runs for real (needs a real EFI binary or a dummy); test file placement in temp ESP |
| Step 10: APT hook | Yes | Check file content written to temp dir |

### How mocking works

bats-mock creates a stub binary on `PATH` that overrides the real command:

```bash
# test/install.bats
load 'helpers/mocks/stub'

setup() {
  export TMPDIR="$(mktemp -d)"
  # Fake a UEFI-booted Ubuntu 26.04 system
  mkdir -p "$TMPDIR/sys/firmware/efi"
  mkdir -p "$TMPDIR/etc"
  echo 'ID=ubuntu' > "$TMPDIR/etc/os-release"
  echo 'VERSION_ID="26.04"' >> "$TMPDIR/etc/os-release"

  stub mokutil \
    "--list-enrolled" "echo 'SHA1 Fingerprint: aa:bb:cc:...'" \   # MOK is enrolled
    "--sb-state"     "echo 'SecureBoot enabled'"
  stub efibootmgr \
    "" "echo 'Boot0000* Ubuntu'" \                                   # listing
    "-b 0000 -B" "echo 'Removed Boot0000'"                          # deletion
  stub bootctl \
    "--print-esp-path" "echo '$TMPDIR/esp'"
  stub apt-get "* " "exit 0"
}

teardown() {
  unstub mokutil
  unstub efibootmgr
  unstub bootctl
  unstub apt-get
  rm -rf "$TMPDIR"
}

@test "step 7: removes Linux Boot Manager entry" {
  stub efibootmgr \
    "" "echo 'Boot0001* Linux Boot Manager'" \
    "-b 0001 -B" "exit 0"
  run sudo bash install   # or source with env overrides
  assert_output --partial "Removed 'Linux Boot Manager'"
  unstub efibootmgr
}
```

### Custom stubs for multi-call commands

bats-mock matches calls sequentially: plan line 1 handles the first call, line 2
handles the second, and so on. This works well for commands that are called once
or in a predictable order (e.g. `bootctl --print-esp-path`). It breaks down for
commands that are called multiple times with varying arguments in no guaranteed
order.

For these commands, bypass bats-mock and write a dispatcher script directly into
`$BATS_MOCK_BINDIR`. Since that directory is prepended to `PATH`, it shadows the
real binary. The script inspects its arguments and returns the appropriate output:

```bash
# test/install.bats — stub_df helper
stub_df() {
  local size_kb="$1" avail_kb="$2"
  mkdir -p "$BATS_MOCK_BINDIR"
  cat > "$BATS_MOCK_BINDIR/df" <<SCRIPT
#!/usr/bin/env bash
case "\$*" in
  *--output=size*)  printf '1K-blocks\n${size_kb}\n' ;;
  *--output=avail*) printf '1K-blocks\n${avail_kb}\n' ;;
  *) echo "BUG: unexpected df call: df \$*" >&2; exit 99 ;;
esac
SCRIPT
  chmod +x "$BATS_MOCK_BINDIR/df"
}
```

Key properties of this pattern:

- **Argument-based dispatch** — a `case` statement routes on argument content,
  not call order. The install script can call `df --output=size` and
  `df --output=avail` in any order, any number of times.
- **Fail-closed** — the `*)` catch-all rejects unexpected calls loudly instead of
  silently succeeding. This prevents the real `df` from running unnoticed (e.g.
  inside Docker where the container filesystem is large and all size checks would
  pass by accident).
- **Cleanup** — since bats-mock's `unstub` does not know about the file, teardown
  must remove it explicitly: `rm -f "$BATS_MOCK_BINDIR/df"`.
- **Safety net via step helpers** — `step5_pre()` calls `stub_df 0 0` so that any
  test reaching the ESP size check without overriding `stub_df` fails immediately
  instead of depending on the Docker host's disk size.

Use bats-mock (`stub`/`unstub`) when the call sequence is fixed and small. Use a
custom dispatcher when the command is called multiple times with different
arguments, or when you need the stub to survive repeated calls.

### Faking filesystem paths

The script reads `/etc/os-release`, `/sys/firmware/efi`, and `/proc/cmdline`
directly. You cannot redirect these without modifying the script to accept env
var overrides (e.g., `OS_RELEASE=${OS_RELEASE:-/etc/os-release}`). A small
refactor — adding a handful of `${VAR:-/real/path}` fallbacks — makes the entire
script testable without touching real system paths.

This is the **highest-leverage change** for testability: touch nothing else,
just make the paths injectable.

### Coverage realistic estimate

With BATS mocking, you can cover roughly 70–80% of the script's code paths:
all the branching logic, all the config file generation, all the error messages,
all the idempotency behavior. What you cannot cover: that `sbsign` actually
produces a valid Secure Boot signature, that `kernel-install` actually builds UKIs,
or that the system actually boots afterward. End-to-end coverage via QEMU + OVMF
is described as a future idea in [`design/ideas/qemu-ovmf-integration-tests.md`](design/ideas/qemu-ovmf-integration-tests.md).

---

## What cannot be tested at all

- **Physical Secure Boot enforcement**: hardware-specific quirks in consumer UEFI
  firmware cannot be emulated. Even an OVMF-based integration test (see
  `design/ideas/qemu-ovmf-integration-tests.md`)
  would not catch these.

- **BIOS password and removable-device-boot-disable**: these are manual UEFI
  firmware settings. No emulation path exists. The README tells the user to do
  these manually; there is nothing to test.

- **Edge cases in shim verification**: shim's MOK verification behavior is
  well-documented and tested upstream. Treating it as a black box that works
  correctly is reasonable.

- **MokManager UI interaction**: the blue-screen enrollment flow is shim
  firmware behavior, not install-script logic. Treated as tested-by-shim.
