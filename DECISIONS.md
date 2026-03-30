# Design Decisions

Internal record of approaches considered, ruled out, and chosen. This complements
`README.md` (which documents decisions the user needs to know) with internal rationale
that doesn't belong in the user-facing guide.

## General Principles

**Fail fast**: fail loudly on every error unless experience shows a specific case warrants a softer approach. Silent failures in a boot security setup can leave the system unbootable without any indication of what went wrong.

---

## /etc/kernel/cmdline: creation and re-run behaviour

### Decision: create on first run; warn and pause if existing content differs

`/etc/kernel/cmdline` is baked into every UKI at build time. After initial setup, users
may intentionally edit it (e.g. to change kdump parameters or add kernel flags). Silently
overwriting it on a re-run of the install script would clobber those changes.

**Behaviour**:
- If the file does not exist: create it by stripping `BOOT_IMAGE=<value>` from
  `/proc/cmdline` and trimming trailing whitespace.
- If the file exists and its content matches what would be derived: proceed silently.
- If the file exists and differs: print both the current contents and the derived value,
  instruct the user to edit the file manually if needed, and wait for confirmation before
  continuing. The script does not overwrite the file in this case.

**Why not auto-overwrite**: the file is the authoritative cmdline for the UKI. On a
re-run (e.g. for repair), the user's intentional edits must be preserved. Showing the
diff and pausing gives the user a chance to reconcile the two without data loss.

---

## Package dependencies: explicit install over Recommends

### Decision: explicitly install `systemd-ukify sbsigntool systemd-boot-efi`

`systemd-boot-efi` provides `/usr/lib/systemd/boot/efi/linuxx64.efi.stub`, the EFI stub
that `ukify` embeds into every UKI. It is listed only as a Recommends of `systemd-ukify`,
not a hard dependency. On systems configured with `--no-install-recommends` (common on
minimal or server installs), installing `systemd-ukify` alone would leave the stub absent
and `ukify` would fail at build time with a missing-file error.

The install script explicitly installs all three packages and verifies that the stub file
exists before proceeding. Relying on Recommends resolution would make the setup silently
fragile on a class of systems the project targets.

---

## MOK key lifecycle in the install script

### Decision: install script owns the full MOK create-and-verify flow

MOK enrollment requires a reboot (MokManager runs before the OS). The install script
must therefore handle being run multiple times and detect where in the lifecycle the
system currently is. Four states are possible:

1. **No key** — generate the keypair, call `mokutil --import`, print reboot instructions,
   exit. The script cannot proceed until the key is enrolled.

2. **Key exists, enrolled** (`mokutil --test-key` exits 0) — continue with pipeline
   setup. Normal second-run path.

3. **Key exists, enrollment pending** (`mokutil --list-new` produces output) — the user
   generated the key and was told to reboot but has not done so yet. Print a reminder and
   exit; do not re-import (that would prompt for a new password unnecessarily).

4. **Key exists, not enrolled, not pending** — MokManager was dismissed or skipped.
   Re-run `mokutil --import` so the user can try again, print reboot instructions, exit.

**Pending-enrollment detection**: `mokutil --list-new | grep -q .` — checks for any
non-empty output, i.e. any key pending enrollment. Since this state is only reached after
the script itself ran `mokutil --import`, a pending key is assumed to be ours.

**Why the script doesn't verify enrollment before the pipeline**: the second-run path
(state 2) simply checks `mokutil --test-key` and proceeds. If the key is enrolled but the
pipeline has already been set up (e.g. the script is re-run for repair), all subsequent
steps are idempotent writes — overwriting config files and re-running `kernel-install add`
is safe.

---

## ESP path detection

### Decision: detect ESP in the install script; hard-code the path into all generated files

The ESP mount point is conventionally `/boot/efi` on Ubuntu but may be `/efi` or
elsewhere. Hardcoding `/boot/efi` throughout would silently produce a broken setup on
non-standard configurations.

**Detection method**: `findmnt -t vfat -n -o TARGET`. On a standard desktop Ubuntu
system there is exactly one vfat mount — the ESP. The install script aborts if zero or
more than one vfat partition is mounted, requiring the user to resolve the ambiguity.

**`bootctl --print-esp-path` was considered** but ruled out: `bootctl` is not available
without installing `systemd-boot-efi`, which this project deliberately does not depend on.

**Dynamic detection in hooks was ruled out**: the post-install hooks (`50-uki-build`,
`zz-update-grubx64-efi.install`) run unattended at apt time. Re-detecting the ESP on
every invocation adds complexity and a failure mode (what if the ESP is temporarily
unmounted?). Instead, the install script detects the ESP once and writes the real path
directly into every generated config file and script. If the ESP is later remounted at a
different path, the install script must be re-run.

---

## Secure Boot and firmware hardening: ordering and install script behavior

### Decision: document as "Further Steps"; install script prints a reminder at the end

The full Evil Maid protection requires four things to be true simultaneously:
1. UKI boot chain in place (what the install script does)
2. Secure Boot enabled in firmware
3. UEFI firmware password-protected
4. Boot from removable devices disabled

Steps 2–4 are not automated because:

- **Step 2 (enable Secure Boot)** is deliberately done *after* verifying the UKI boots
  with Secure Boot off. Mixing boot chain setup with Secure Boot activation makes failures
  harder to diagnose. If the UKI has a bad cmdline or a missing initrd module, the user
  needs to distinguish "UKI doesn't boot" from "shim rejects the signature" — that requires
  testing without Secure Boot first.

- **Steps 3–4 (firmware password, disable removable boot)** are firmware settings that
  vary by vendor and cannot be automated from the OS. They must be done manually in UEFI
  setup.

Since a user who completes the install script but misses the "Further Steps" section of
the README would have a system with an illusory security guarantee (UKI signed but Secure
Boot off, or firmware unprotected), the install script must print a visible reminder of
steps 2–4 at the end of its run. This is not a hard gate — the script does not verify
firmware state — but a user-visible prompt that the job is not done.

---

## Recovery/fallback UEFI boot entry

### Decision: deferred to a later version

Currently, only one UKI is ever active as `grubx64.efi`. If that UKI is broken or missing
(e.g. a failed kernel build, a corrupted ESP write), there is no automatic fallback — the
machine will not boot without manual intervention (booting from USB, mounting the ESP, and
restoring a known-good UKI or re-running the install script).

A proper solution would provide a secondary UEFI boot entry pointing to a known-good UKI
(e.g. the previous kernel version), so the firmware can fall back automatically if the
primary entry fails. This is a meaningful safety gap and should be addressed.

**Deferred**: implementing a recovery entry adds non-trivial complexity (managing
`efibootmgr` entries, keeping the fallback UKI in sync, defining promotion/demotion
logic). This is out of scope for the first version of the project. The limitation is
documented in README Known Limitations. It must be revisited before this setup is
considered production-ready for unattended machines.

---

## Ubuntu version floor: 25.10+

### Decision: Ubuntu 25.10 minimum

Two reasons:

1. **Newest toolchain.** Ubuntu 25.10 is the first release to ship dracut as the default
   initrd generator (replacing initramfs-tools), systemd 257+, and `systemd-ukify` as a
   first-class package. The dracut + ukify + kernel-install pipeline has a history of
   inter-tool bugs that were ironed out across systemd v252–257 (broken staging-area
   handoff in v254, VMA calculation fixes in dracut, config path issues in ukify). Using
   the newest available toolchain means benefiting from fixes already landed rather than
   working around known bugs in older stacks.

2. **No testing on older releases.** This solution is deployed and tested exclusively on
   Ubuntu 25.10+. Older Ubuntu releases (24.04 LTS and earlier) use initramfs-tools by
   default; making the pipeline work there would require additional compatibility work that
   has never been attempted or verified. Documenting support that has not been tested would
   be misleading.

Backporting to 24.04 LTS is not planned. Users on older releases should not follow this
guide without independently verifying compatibility.

---

## UKI assembly tool: ukify vs objcopy vs dracut --uefi

### Decision: ukify (`systemd-ukify`)

Three approaches can produce a UKI on Ubuntu 25.10:

**objcopy (manual)**: GNU binutils. Appends PE sections to the EFI stub directly. The
fundamental problem is VMA offset calculation: callers must parse the stub's PE header
alignment field and compute non-overlapping section addresses manually. Any stub update
that changes the layout silently produces a non-bootable UKI if offsets are hardcoded.
No kernel-install integration, no built-in signing, no `.sbat` or PCR sections. The UAPI
group specification explicitly says "the recommended way is to use a helper program
(ukify)". Ruled out: this is exactly what ukify was created to replace.

**dracut `--uefi` / `uki_generator=dracut`**: dracut's built-in UKI generation. On a
modern system with `systemd-ukify` installed, dracut silently delegates to ukify anyway —
making the distinction partly academic. Without ukify, it falls back to the objcopy path,
which has a history of real breakage: dracut 059 produced non-bootable UKIs when systemd
254 changed the stub layout (dracut issue #2431), requiring a dynamic VMA parser fix.
Additionally, signing is configured in `dracut.conf` separately from `install.conf` /
`uki.conf`, splitting the configuration surface. Ruled out: it either becomes ukify
invisibly, or it reverts to the fragile objcopy path.

**ukify (`systemd-ukify`)**: Python tool maintained by the systemd project. Uses the
`pefile` library to parse the stub's PE header dynamically and compute correct section
offsets at build time — resilient to stub layout changes. Produces a fully spec-compliant
UKI (all sections including `.sbat`, `.pcrsig`, `.pcrpkey`, `.uname`). Native
kernel-install plugin (`60-ukify.install`) with a clean separation of concerns: dracut
builds the initrd, ukify assembles the UKI. Built-in signing via `SecureBootSigningTool=`
in `/etc/kernel/uki.conf` — no shell glue needed. Explicitly named by the UAPI group
specification as the reference implementation tool.

**Decision**: ukify. It is the correct abstraction level, integrates natively with
kernel-install, handles the PE layout correctly by construction, and is the tool the
ecosystem converges on.

---

## UKI signing tool: sbsign vs pesign

### Decision: sbsign (`sbsigntool`)

Two tools can sign PE/EFI binaries for Secure Boot and are both supported by `ukify`'s
`SecureBootSigningTool=` setting: `sbsign` (Canonical) and `pesign` (Red Hat).

**pesign** offers two features sbsign lacks:
- PKCS#11 hardware token support (YubiKey, smartcard, HSM)
- A privilege-separation daemon (`pesignd`) so signing doesn't expose the key to the calling process

Neither applies here: this project uses a plain PEM key on an encrypted root filesystem,
not a hardware token. Hardware token support is explicitly out of scope.

**sbsign** is chosen because:
- Stateless, no NSS database or daemon required — plain PEM key/cert in, signed binary out
- Minimal dependencies (OpenSSL only)
- Written and maintained by Canonical; natively integrated into Ubuntu's kernel signing
  infrastructure and `ukify`'s own documentation
- No setup beyond installing `sbsigntool`

pesign's extra machinery would add complexity with no security benefit for this use case.

---

## MOK key parameters

### Key size: RSA 4096

**Tradeoff**: RSA 2048-bit is NIST-approved through roughly 2030, after which its security
margin narrows as factoring attacks improve. RSA 4096-bit provides a substantially larger
margin with no meaningful downside in this context: MOK signing happens only when a kernel
is installed or rebuilt — a rare, offline operation. The ~4× slower signing time (tens of
milliseconds) is completely irrelevant.

**Decision**: RSA 4096. Given a 100-year certificate validity (see below), 2048-bit would
outlive its recommended security lifetime by a wide margin. 4096-bit costs nothing here and
is the correct choice for long-lived signing keys.

### No passphrase on the private key (`-nodes`)

**Decision**: generate the key without a passphrase.

**Why**: two reasons:

1. **Protected by the encrypted root filesystem.** The MOK private key lives under
   `/etc/mok/MOK.key`, which is on the root partition. If the root partition is encrypted
   (LUKS), an attacker with physical access cannot read the key without the disk passphrase.
   A passphrase on the key itself would be a second factor protecting against the same
   threat — redundant given the disk encryption assumption.

2. **Enables unattended kernel updates.** `ukify` reads the private key during every kernel
   installation (via `kernel-install` → `ukify` → `sbsign`). If the key required a
   passphrase, `apt upgrade` would pause and prompt for it, breaking automated and
   unattended upgrade workflows. Passwordless signing keeps the kernel update pipeline
   fully automated.

**Accepted risk**: if the root filesystem is not encrypted, the private key is readable by
anyone with physical access. This project targets systems with an encrypted root partition;
without disk encryption, the Evil Maid attack is not meaningfully mitigated regardless.

### Certificate validity: 100 years (36500 days)

**Decision**: use `-days 36500` (≈100 years).

**Why**: the MOK certificate is a self-signed trust anchor for your own machine. It does
not participate in any revocation infrastructure (no CRL, no OCSP). If the key or
certificate needs to be replaced — e.g. after a compromise — the correct action is to
remove the old MOK via `mokutil --delete` and enroll a new one, regardless of expiry.
Expiry therefore serves no security purpose here; it would only cause the boot chain to
stop working after the validity period without any warning, requiring re-enrollment.

A 100-year validity eliminates this operational risk entirely. The key is assumed to be
well-protected: root filesystem encrypted, root access granted sparingly per standard
Linux administration practices.

---

## Kernel cmdline: which parameters to include

### Decision: all parameters from /proc/cmdline, omitting only BOOT_IMAGE=

`BOOT_IMAGE=` is a GRUB artifact pointing to the kernel path on the GRUB filesystem; it
has no meaning to systemd-stub and must not be included.

All other parameters — including `quiet`, `splash`, `ro`, `root=`, `rd.luks.uuid=`, and
any other options present in the running system — are preserved verbatim. They represent
the working configuration of the current boot and are all valid in a UKI cmdline.

Selectively filtering parameters (e.g. dropping `quiet splash`) risks producing a cmdline
that behaves differently from the tested system, making failures harder to attribute. Keep
everything that works.

---

## initrd tooling: dracut vs initramfs-tools

### Decision: dracut

This project targets Ubuntu 25.10 Desktop, which ships dracut as the default initrd
generator (replacing initramfs-tools). Since dracut is already present and is the
platform default, there is no reason to add a dependency on initramfs-tools or write
compatibility shims for it.

All UKI assembly instructions and `install` script steps assume dracut.

---

## UKI filename naming and version sorting

### Naming scheme

`kernel-install`'s `90-uki-copy.install` plugin places UKIs at:

```
/boot/efi/EFI/Linux/<entry-token>-<kernel-version>.efi
```

The entry-token defaults to the 32-char hex machine-id from `/etc/machine-id`, but can be overridden via `/etc/kernel/entry-token` (e.g. to `ubuntu`). The kernel-version is the verbatim `uname -r` string, e.g. `6.17.0-19-generic`.

Boot-counting variants append `+<tries>` before `.efi` and are excluded from version selection.

### Decision: regex-based version extraction with `sort -V`

Rather than assuming a specific entry-token format, extract the kernel version from any filename using `\d+\.\d+\.\d+-\d+` (matches `major.minor.bugfix-abi`). This is robust to changes in entry-token configuration and any future naming scheme changes, as long as the version component remains in the filename.

For example, with the default machine-id entry-token a filename looks like `df0cf129b6244ca396755593be68aff8-6.17.0-9-generic.efi`; the regex extracts `6.17.0-9` and the prefix is ignored entirely.

Sorting by mtime (`ls -t`) was ruled out: when all UKIs are rebuilt in one go (e.g. after a dracut reconfiguration), mtimes are arbitrary and do not reflect kernel version order.

`sort -V` correctly handles the ABI number numerically (`6.14.0-9` < `6.14.0-10`).

**Known limitation**: if two files share the same `major.minor.bugfix-abi` but differ only by flavor (e.g. `generic` vs `lowlatency`), the selection is arbitrary. Not a realistic scenario on the target single-kernel desktop system.

### Error handling in the version-picking loop

The outer subshell has no `|| true` — failures in `sort`, `cut`, or other tools blow up via `set -e`. `[ -f "$f" ] || continue` handles the empty-glob case (bash returns the literal `*.efi` string when no files exist). `grep` is given a narrow `|| true` because exit 1 (no version match) is expected and not an error; distinguishing it from exit 2 (PCRE unavailable) would require complex exit-code inspection and is not worth the complexity.

---

## Bridging dpkg and kernel-install

### Decision: ship a custom `/etc/kernel/postinst.d/50-uki-build` hook

On Ubuntu, when a kernel package is installed via apt, the kernel's postinst runs
`run-parts /etc/kernel/postinst.d`. This is dpkg's domain and is entirely separate from
`kernel-install`'s plugin system in `/etc/kernel/install.d/`.

**How other setups bridge this gap**: `systemd-boot` ships both
`/etc/kernel/postinst.d/zz-systemd-boot` (calling `kernel-install add "$1" "$2"`) and
`/etc/kernel/postrm.d/zz-systemd-boot` (calling `kernel-install remove "$1"`) — but
both are gated on `bootctl is-installed`. Since this project uses shim directly without
systemd-boot installed to the ESP, that condition is never met and both hooks exit early.
Without intervention, `kernel-install` (and therefore the entire UKI build/removal
pipeline) is never triggered by apt kernel installs or removals.

**Ruled out: installing systemd-boot as a side-effect dependency**: `systemd-boot`'s
hooks would work if `bootctl is-installed` passed. We could install systemd-boot to the
ESP just to satisfy that condition. This is rejected on two grounds: first, using
systemd-boot as a real second-stage loader (shim → systemd-boot → UKI) is already ruled
out as an architecture (see Approach B in the Secure Boot architecture section) for
adding complexity with no security gain; second, installing it only for the side-effect of
its hooks ties the UKI build trigger to a bootloader we don't use, depends on
undocumented internal behavior of another package, and is fragile if `systemd-boot` is
later uninstalled or `bootctl` changes its detection logic.

**Decision**: install a minimal `/etc/kernel/postinst.d/50-uki-build` that calls
`kernel-install add "$1" "$2"` unconditionally, and a matching
`/etc/kernel/postrm.d/50-uki-remove` that calls `kernel-install remove "$1"`
unconditionally. Both are self-contained, require no additional packages, and clearly
express intent: every kernel package install and removal triggers the corresponding
kernel-install pipeline step.

The `zz-update-grubx64-efi` copy script lives in `/etc/kernel/install.d/` (with
`.install` extension) so that `kernel-install` runs it as part of the pipeline, after
`90-uki-copy.install` places the UKI in `EFI/Linux/`.

**Dual invocation**: `zz-update-grubx64-efi.install` is also called directly by the APT
post-invoke hook (with no arguments). The script handles both calling conventions:
when `$1` is absent or `"add"` it runs the copy; for any other value (e.g. `"remove"`)
it exits cleanly.

---

## Preventing GRUB from overwriting `grubx64.efi`

When `grub-efi-amd64-signed` is updated via apt, its postinst calls `grub-install`,
which copies `/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed` to
`/boot/efi/EFI/ubuntu/grubx64.efi`, overwriting our UKI.

### Investigation findings (2026-03-30, Ubuntu 25.10)

- Postinst script calls `grub-install --target=x86_64-efi` (a compiled ELF binary), not
  dpkg file extraction.
- The install only runs if `/boot/grub/x86_64-efi/core.efi` exists — which is always true
  on an installed system.
- `grub-install` copies `/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed` to
  `/boot/efi/EFI/ubuntu/grubx64.efi` (confirmed via MD5 hash match).
- `grub-efi-amd64-signed` ships no dpkg triggers file.

### Ruled out

- **Remove GRUB packages**: `shim-signed` is essential; apt blocks removing it and its
  dependency `grub-efi-amd64-signed`.
- **`apt-mark hold` on GRUB packages**: Risks blocking `shim-signed` updates and causing
  apt dependency errors.
- **`dpkg-divert`**: Only intercepts dpkg file extraction. Since `grub-install` writes to
  the ESP at runtime, diversions are not respected.
- **dpkg trigger**: `grub-efi-amd64-signed` ships no triggers file; setting one up from
  an external installer script is complex and fragile.

### Decision: APT post-invoke hook

Add a `DPkg::Post-Invoke` hook in `/etc/apt/apt.conf.d/99-uki-restore` that re-copies
the UKI over `grubx64.efi` after every apt operation.

```
DPkg::Post-Invoke { "cp /boot/efi/EFI/ubuntu/uki.efi /boot/efi/EFI/ubuntu/grubx64.efi || true"; };
```

Pros: simple, self-healing, doesn't block any package updates.
Con: runs on every apt invocation, but is a cheap no-op when grub wasn't touched.

### Implementation

In the `install` script, write `/etc/apt/apt.conf.d/99-uki-restore` containing:

```
DPkg::Post-Invoke { "/etc/kernel/install.d/zz-update-grubx64-efi.install"; };
```

This delegates entirely to the existing kernel post-install hook, keeping the logic in one place. There is intentionally no `|| true`: if the script fails (e.g. `cp` errors because the ESP isn't mounted, or no UKI exists in `EFI/Linux/`), apt should abort and surface the error. A silent failure would leave `grubx64.efi` as the GRUB binary with no UKI in place, causing the system to fail to boot on the next reboot — a worse outcome than a failed apt run.

See General Principles above.

**Known gap**: if `dpkg` is invoked directly (bypassing `apt`), the `DPkg::Post-Invoke` hook does not fire. In that scenario, a `grub-efi-amd64-signed` update could overwrite `grubx64.efi` without the UKI being restored. The `50-uki-build` postinst hook still runs for kernel updates regardless, but a direct `dpkg -i grub-efi-amd64-signed` would leave `grubx64.efi` as the GRUB binary. Considered an acceptable edge case: direct `dpkg` invocation is non-standard on desktop Ubuntu.

---

## Trust boundary: shim and the Microsoft/Canonical CA

This setup does not eliminate all trust dependencies. Shim itself (`shimx64.efi`) is verified by UEFI firmware using the **Microsoft UEFI third-party CA**. The chain of trust ultimately rests on:

- Microsoft not signing a malicious or compromised shim
- Canonical not shipping a malicious or compromised shim in Ubuntu packages

A sufficiently sophisticated attacker — such as a nation-state actor — who can produce a shim binary signed by Microsoft's CA, or who can compromise Canonical's signing infrastructure, could replace `shimx64.efi` on the unencrypted ESP and defeat the entire setup.

The alternative is to replace Microsoft's and Canonical's keys with your own (Approach C, `sbctl`), eliminating the CA dependency entirely. This provides the highest security guarantee but carries significant brick risk (see Approach C below).

**Accepted risk**: this project targets opportunistic Evil Maid attacks by moderately capable attackers. Nation-state actors and supply-chain compromises of Microsoft's or Canonical's signing infrastructure are out of scope. The Microsoft/Canonical CA trust dependency is explicitly accepted.

---

## Secure Boot architecture: approach comparison

Goal: close the Evil Maid attack vector (unverified initrd) without bricking the machine.
Evaluated against three criteria: **security**, **simplicity**, and **brick risk**.

---

### Approach A: shim → UKI (current, using MOK) — CHOSEN

Boot chain: `UEFI → shimx64.efi → grubx64.efi (= UKI, MOK-signed)`

The UKI bundles kernel + initrd + cmdline into one PE binary signed with a MOK key. Shim verifies it. GRUB is eliminated. The existing UEFI boot entry and shim binary are untouched.

**Security**: eliminates the Evil Maid gap — the entire boot payload is signed.
**Simplicity**: minimal. No new bootloader, no new UEFI boot entries. One key to manage.
**Brick risk**: very low. MOK lives in shim's own NVRAM variable, completely separate from UEFI PK/KEK/db. A mistake means re-enrolling the key via MokManager, not a firmware reflash. Worst-case fallback: disable Secure Boot in UEFI setup and boot normally.

**Downside**: shim hardcodes loading `grubx64.efi`, so the UKI must be placed there, and an APT hook is needed to prevent `grub-efi-amd64-signed` updates from overwriting it.

---

### Approach B: shim → systemd-boot → UKI

Boot chain: `UEFI → shimx64.efi → systemd-bootx64.efi (MOK-signed) → UKI (MOK-signed)`

Install `systemd-boot` to the ESP, sign it with MOK, point shim at it (e.g. as `grubx64.efi`), and let systemd-boot pick up UKIs from `EFI/Linux/`. systemd-boot can verify UKI signatures natively.

**Security**: equivalent to Approach A — same chain of trust.
**Simplicity**: worse. Adds a bootloader stage, requires signing two binaries (systemd-boot + UKI), and re-introduces the grubx64.efi replacement problem for systemd-boot itself. systemd-boot also needs its own configuration.
**Brick risk**: same as Approach A (MOK only, no UEFI db changes).

**Verdict**: more complexity, same security — no gain over Approach A.

---

### Approach C: custom UEFI db keys (sbctl / no shim)

Boot chain: `UEFI (own PK/KEK/db) → systemd-boot or UKI (self-signed)`

Tools like `sbctl` put the firmware in Setup Mode, wipe Microsoft and Canonical keys, enroll your own PK + KEK + db, and sign everything yourself. Shim is not needed.

**Security**: highest — no dependency on Microsoft's or Canonical's CA.
**Simplicity**: worse. Requires firmware Setup Mode, `efi-updatevar` or `sbctl`, manual management of PK/KEK/db, re-signing of every EFI binary (firmware updates, option ROMs may break).
**Brick risk**: high. Writing a bad PK can leave the machine in a state where it will not boot any signed binary, and recovery may require a firmware reflash or physical CMOS reset. Option ROM drivers (e.g. GPU, NIC) signed with vendor keys may stop working. Firmware updates that replace db entries can also break the setup.

**Verdict**: meaningfully increases attack surface for "brick my laptop". The threat model for most users (Evil Maid on an encrypted laptop) does not require eliminating the Microsoft/Canonical CA — adding MOK to shim's trust database is sufficient.

**Accepted risk**: Approach A retains a trust dependency on Microsoft's UEFI CA and Canonical's signing infrastructure. A nation-state actor or supply-chain attacker who can sign a malicious `shimx64.efi` could bypass the entire setup. This risk is explicitly accepted: the project targets opportunistic Evil Maid attacks, not sophisticated targeted attacks. Documented in README Known Limitations.

---

### Approach D: GRUB with GPG-signed initrd

Keep GRUB, but configure it with `check_signatures=enforce` and sign both the kernel and initrd with a GPG key managed by GRUB's keyring.

**Security**: addresses the initrd gap in principle, but GRUB's GPG verification is independent of Secure Boot and adds a parallel trust chain that is harder to reason about.
**Simplicity**: poor. Requires managing a GPG keyring in GRUB, signing initrd on every kernel update, and configuring GRUB in a non-default mode that Ubuntu doesn't ship or test.
**Brick risk**: medium. GRUB misconfiguration is recoverable (boot from USB), but the setup is fragile and poorly documented for Ubuntu.

**Verdict**: complex, non-standard, and inferior to UKI-based approaches. Ruled out.

---

### Summary

| Approach | Security | Simplicity | Brick risk |
|---|---|---|---|
| A: shim → UKI (MOK) ← **chosen** | ✓ closes gap | best | very low |
| B: shim → systemd-boot → UKI | ✓ closes gap | worse | very low |
| C: custom UEFI db (sbctl) | highest | worst | high |
| D: GRUB + signed initrd | partial | poor | medium |

Approach A is the best balance for the target audience (desktop users who want Evil Maid protection without risking their machine). The only structural downside — the grubx64.efi clobbering problem — is addressed by the APT hook.
