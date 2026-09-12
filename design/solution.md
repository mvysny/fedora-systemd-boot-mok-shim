# Solution — the `install` script

The spec: what `install` does, end to end — the boot chain it builds, its preconditions, its
steps in order, and the ongoing behaviour that crosses several decisions and so belongs to
none of them. **This file is the authority: when it and `install` disagree, the script is
wrong.** Change this file (and the `D_` entry under it) first, then the code.

It owns *what* and *how the pieces fit*. It never owns *why* (`decisions.md` — cite `D_`),
*what must hold* (`requirements.md` — cite `R_`), *what upstream does* (`research.md`), how to
operate the result (`README.md`), or `install`'s own arguments and env knobs (that script's
comment header). `verify` has its own spec in `solution-verify.md`. Where a one-line fact
saves a jump it is repeated here; the argument behind it never is.

## Boot chain

```
UEFI firmware
  → shimx64.efi          (verified by firmware via Microsoft/Canonical CA)
    → grubx64.efi         (= systemd-boot, MOK-signed, verified by shim)
      → UKI in EFI/Linux/ (MOK-signed, verified by shim transparently)
```

Shim hardcodes loading `grubx64.efi`. We place a MOK-signed copy of systemd-boot there.
systemd-boot discovers UKIs in `EFI/Linux/` and presents a boot menu.

**How shim verifies UKIs loaded by systemd-boot**: shim 15.8 (Ubuntu 26.04) overrides
the EFI Security2 Architectural Protocol. When systemd-boot calls standard UEFI
`LoadImage()` to load a UKI, the firmware internally invokes the Security2 protocol for
verification — shim's handler checks both firmware db and MOK. This is completely
transparent to systemd-boot; no shim-specific code is needed. See research.md for details.

## Prerequisites

The install script checks these before proceeding:

- **Running as root** (`EUID == 0`)
- **Ubuntu 26.04+** (`/etc/os-release`: `ID=ubuntu`, `VERSION_ID >= 26.04`)
- **UEFI boot** (`/sys/firmware/efi` exists)
- **dracut installed** (`command -v dracut`)
- **mokutil installed** (`command -v mokutil`) — used in step 2 for enrollment. It ships
  with `shim-signed`, so its absence signals the shim-based Secure Boot chain this setup
  presupposes may not be present; the script aborts rather than installing mokutil alone
  (which would not provide shim)
- **ESP at least 1 GB** — each UKI is ~100 MB; with 2–3 kernel versions and two copies
  of systemd-boot, a smaller ESP risks running out of space during initial UKI builds
- **Encrypted root partition** (LUKS) — the MOK private key is stored unencrypted on the
  root filesystem; without disk encryption, physical access exposes the key

The script aborts with a clear error message if any check fails.

`openssl` (needed by step 1) is not a hard precondition: it is near-universal but not
guaranteed, so the script installs it up front (`apt-get install -y openssl`) if missing,
rather than dying with `command not found` mid-run.

## What the install script does

### Step 1: Generate MOK key pair

If `/etc/mok/` does not exist, create RSA 4096 key + self-signed certificate
(100-year validity).

**Files created**:
- `/etc/mok/` — directory, mode `0700`, owned by `root:root`
- `/etc/mok/MOK.key` — private key, mode `0600`, owned by `root:root`
- `/etc/mok/MOK.pem` — certificate (PEM), mode `0600`, owned by `root:root`
- `/etc/mok/MOK.der` — certificate (DER), mode `0644`, owned by `root:root`

The private key must not be world-readable. `MOK.der` can be readable by all — it
contains only the public certificate, needed by `mokutil --import`.

### Step 2: Ensure MOK is enrolled

Check the MOK enrollment state (`D_mok_lifecycle`):

- **Key enrolled** (fingerprint found in `mokutil --list-enrolled`) → continue to step 3
- **Enrollment pending** (`mokutil --list-new` non-empty) → print reminder to reboot
  and enroll in MokManager, then **exit**
- **Not enrolled, not pending** → run `mokutil --import`, prompt for one-time password,
  instruct user to reboot, then **exit**

The script **will not proceed** past this step until the MOK is enrolled. This
guarantees that by the time grubx64.efi is replaced (step 9), shim can already
verify the MOK signature — protecting against mid-run power loss or accidental reboot.

The user must reboot (for MokManager enrollment) and re-run the script to continue.

### Step 3: Install prerequisite packages

```
apt install systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools
```

This installs ukify, sbsign, the EFI stub, and `bootctl` — but not systemd-boot
itself yet. The `60-ukify.install` kernel-install plugin (shipped by `systemd-ukify`),
signing tools, and `bootctl` are now available.

`systemd-boot-tools` is installed here specifically so `bootctl --print-esp-path` is
available in step 5, enabling ESP detection and size validation *before* `systemd-boot`
is installed in step 6. See `D_esp_size_check` for why ESP validation must precede the
systemd-boot install.

**Why a separate apt call**: `systemd-boot`'s postinst (step 6) calls `kernel-install add`
for all installed kernels on first install. For this to produce signed UKIs, the ukify
plugin, signing tools, and configuration files (step 4) must already be in place. A single
`apt install` of all packages would not guarantee this ordering — dpkg may configure
`systemd-boot` before `systemd-ukify`. Two apt calls make the ordering correct by
construction. Performance is not a concern; the script runs once.

### Step 4: Write configuration files

The two static files below live in the repo's `root/` tree, which mirrors the target
filesystem layout: `root/etc/kernel/install.conf` is copied verbatim to
`/etc/kernel/install.conf`, and likewise for `uki.conf`. The tree is the single source
of truth for their content — the script copies it in, and `verify` compares the installed
copies against it byte for byte. The script aborts early if the tree is missing, so it
must run from a complete checkout.

**`/etc/kernel/install.conf`** (from `root/etc/kernel/install.conf`):
```
layout=uki
initrd_generator=dracut
uki_generator=ukify
```

The explicit `layout=uki` is critical: `kernel-install` auto-detects layout when this
is blank or `auto`, and would choose BLS if `$BOOT/loader/entries/` exists (which
`bootctl install` creates in step 6). The explicit setting overrides auto-detection.

**`/etc/kernel/uki.conf`** (from `root/etc/kernel/uki.conf`):
```
[UKI]
SecureBootPrivateKey=/etc/mok/MOK.key
SecureBootCertificate=/etc/mok/MOK.pem
```

**`/etc/kernel/cmdline`** is *not* in the tree — it is per-machine policy: derived from `/proc/cmdline`, stripping `BOOT_IMAGE=`
(loader-added) and `systemd.machine_id=` (re-added by kernel-install at every UKI
build when the entry-token equals the machine-id, so it is not admin policy and
must not round-trip into this file). On re-run, warn and pause if existing content
differs (`D_config_ownership`).

### Step 5: Detect and validate ESP

```
ESP=$(bootctl --print-esp-path)
```

`bootctl` is available from `systemd-boot-tools`, installed as a prerequisite in
step 3. The detected path (typically `/boot/efi`) is used in all subsequent steps
and hardcoded into the APT hook. The script aborts if detection fails.

Validate ESP size before proceeding:

- **Hard minimum**: 500 MiB total / 400 MiB free. Below either, abort — a single
  UKI is ~100 MB and the ESP must hold at least two kernels plus systemd-boot.
- **Recommended**: 1 GiB total. Below 1 GiB, warn but continue — with 2–3 kernel
  versions a smaller ESP may fill up.

Validating here, before `systemd-boot` is installed in step 6, means an undersized
ESP is caught before any packages are touched. See `D_esp_size_check`.

**Convention for the rest of this document**: shell snippets use `$ESP` as the
runtime variable. The APT hook body also uses `$ESP` in this spec, but the install
script must substitute the literal path (e.g. `/boot/efi`) before writing the file —
apt.conf does not perform shell expansion. The tree diagram below uses `ESP/` as a
label for the same mountpoint.

### Step 6: Install systemd-boot

```
apt install systemd-boot
```

The package postinst runs automatically:

1. `bootctl install --make-machine-id-directory=auto` — installs systemd-boot to
   `ESP/EFI/systemd/systemd-bootx64.efi` and `ESP/EFI/BOOT/BOOTX64.EFI`, creates
   "Linux Boot Manager" UEFI boot entry. The `.efi.signed` file does not exist yet
   at this point, so bootctl installs the unsigned binary — step 9 overwrites with
   the signed version.
2. `kernel-install add` for every installed kernel — since `install.conf` is already
   configured for UKI layout, this builds MOK-signed UKIs and places them in
   `ESP/EFI/Linux/`

Both happen automatically inside the postinst. After this step, UKIs are already
built and deployed — but **only on the package's first install**. On a re-run this
apt call is a no-op and builds nothing, which is why step 11 rebuilds them
unconditionally.

### Step 7: Harden ESP mount permissions

Ubuntu mounts the ESP with `fmask=0022,dmask=0022` by default, making the entire
partition world-readable. This causes systemd-boot to emit warnings about the
random seed file being world-accessible, and is a minor security hole (any local
user can read boot binaries and the random seed).

Fix by adding `umask=0077` to the ESP's fstab entry and remounting:

```
# Remove any existing fmask/dmask/umask, add umask=0077
sed -i '/\/boot\/efi/ { s/,\?fmask=[0-9]*//g; s/,\?dmask=[0-9]*//g; s/defaults/defaults,umask=0077/ }' /etc/fstab
mount -o remount /boot/efi
```

Only root needs access to the ESP, so `0077` is safe.

### Step 8: Clean up unwanted UEFI boot entry

The postinst created a "Linux Boot Manager" entry pointing to
`\EFI\systemd\systemd-bootx64.efi`. We don't want this — we boot via shim's existing
"Ubuntu" entry, which loads `grubx64.efi`.

```
# Find and remove the "Linux Boot Manager" entry
entry=$(efibootmgr | grep "Linux Boot Manager" | grep -oP 'Boot\K[0-9A-Fa-f]{4}')
efibootmgr -b "$entry" -B
```

### Step 9: Sign systemd-boot and place on ESP

Sign the systemd-boot binary with the MOK key and deploy to all locations:

```
sbsign --key /etc/mok/MOK.key --cert /etc/mok/MOK.pem \
    --output /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
    /usr/lib/systemd/boot/efi/systemd-bootx64.efi
cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$ESP"/EFI/ubuntu/grubx64.efi
cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$ESP"/EFI/systemd/systemd-bootx64.efi
cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$ESP"/EFI/BOOT/BOOTX64.EFI
```

The third copy matters, and is the *only* thing that signs `EFI/BOOT/BOOTX64.EFI` for the
current systemd-boot version: step 8's `bootctl install` ran before `.efi.signed` existed,
so it deployed the *unsigned* binary there. `bootctl update` (which
`systemd-boot-update.service` runs) will **not** correct this — it is version-gated and
skips a file whose embedded version matches the source ("same boot loader version in place
already, skipping"), regardless of signature. It only ever refreshes `EFI/BOOT/` when a
genuinely *newer* systemd-boot is installed. So without this explicit `cp` the fallback
stays unsigned indefinitely. (A dpkg trigger could fix the ordering more natively but
requires a `.deb` and buys little — see `D_signed_fallback_cp`.)

The `.efi.signed` file is the key integration point: when `bootctl` *does* copy a binary,
it natively looks for this suffix and copies the signed variant instead of the unsigned
one. This means:
- on a systemd-boot **version bump**, `bootctl update` (postinst, service) deploys the new
  signed binary to `EFI/systemd/` and `EFI/BOOT/`
- `systemd-boot-update.service` can be safely enabled — but note the version-gating above:
  it is not a self-heal for a same-version file

Three locations receive the signed binary:
- `EFI/ubuntu/grubx64.efi` — loaded by shim (primary boot path)
- `EFI/systemd/systemd-bootx64.efi` — keeps `bootctl is-installed` working, and
  boots correctly if the "Linux Boot Manager" UEFI entry is used directly
- `EFI/BOOT/BOOTX64.EFI` — written directly here and by the APT hook. This is the
  removable-media fallback, reached **only** on NVRAM reset; normal boot never touches it.
  Signing it is a consistency measure, not a live-boot fix — after an NVRAM reset with
  Secure Boot on, firmware verifies against its own db (Microsoft keys), so a MOK-signed
  systemd-boot fails here regardless. Recovering an NVRAM reset is a documented manual step
  (see the README); automatic self-recovery via shim at this path was considered and rejected
  (`D_no_nvram_self_recovery`).

### Step 10: Write APT post-invoke hook

Write `/etc/apt/apt.conf.d/99-uki-restore` — see "APT hook" section below.

This is the last file written, and the ordering is load-bearing: the hook fails loudly if the
signed binary is missing, so writing it before step 9 has created `.efi.signed` would open a
window in which any concurrent apt invocation aborts. By step 10 both the signed binary and
the first UKIs exist, so the hook cannot fail on them. The script still advises against
running apt concurrently — lock contention and confusing log output remain — but correctness
no longer depends on it.

### Step 11: Rebuild all UKIs

Invoke the repo's `rebuild-ukis` script, which runs `kernel-install add` for every
kernel in `/boot/vmlinuz-*`.

Its presence is checked in the precondition block, not here — finding it missing
after MOK enrollment and ten steps of work would be needlessly cruel.

**This runs unconditionally, and that is deliberate.** On a first run, step 6's
postinst has already built the UKIs, so this repeats a minute or two of dracut work.
Every other case needs it:

- **Re-run after a config change.** The script rewrites `install.conf` and `uki.conf`
  every time, and `/etc/kernel/cmdline` may have been edited at the step 4 prompt.
  Existing UKIs still carry the *old* cmdline until they are rebuilt — nothing in the
  boot chain reads `/etc/kernel/cmdline` at boot, it is baked in at build time.
- **Re-run as repair.** If the dpkg → `kernel-install` bridge silently failed to build
  a UKI for an installed kernel (see the `zz-systemd-boot` gate in research.md), this is
  what fixes it. Before step 11 existed, re-running the install script did *not*
  repair that — the natural instinct after `verify` reports a problem — because step 6
  is a no-op once `systemd-boot` is installed.

Predictability is worth the duplicated first-run build: "the install script always
leaves every installed kernel with a current UKI" is a rule with no exceptions to
remember. A failure here is fatal — the script exits non-zero rather than printing
the success banner, since a kernel without a UKI cannot boot.

### Done — instruct user to reboot

The setup is complete. The user reboots once to start using the new boot chain:

shim → grubx64.efi (systemd-boot, verified via already-enrolled MOK) → UKI

Since MOK was enrolled in step 2 (on a previous run), no MokManager interaction
is needed. The system boots directly into systemd-boot → UKI.

The script prints verification tips for after reboot:

- `bootctl status` — shows the active boot loader; confirm it says "systemd-boot"
- `bootctl list` — lists discovered boot entries (UKIs in `EFI/Linux/`)
- `mokutil --test-key /etc/mok/MOK.der` — should print "is already enrolled"
- Check that the systemd-boot menu appears briefly during boot (if timeout > 0)

## Ongoing maintenance

### Kernel install/removal (apt install linux-image-*, apt remove linux-image-*)

Fully automatic via systemd-boot's existing hooks (for 7.0+ kernels):

1. dpkg runs `zz-systemd-boot` from the kernel hook directory shipped by
   `systemd-boot` at `/usr/share/kernel/postinst.d/zz-systemd-boot` (or `postrm.d/`).
   The 7.0+ `linux-image-<ver>` maintainer scripts run `run-parts` over both
   `/etc/kernel/` and `/usr/share/kernel/`, so the hook fires transparently.
   See research.md for details.
2. Hook calls `kernel-install add` (or `remove`)
3. kernel-install pipeline:
   - `50-dracut.install` builds initrd in staging area
   - `60-ukify.install` assembles UKI (kernel + initrd + cmdline), signs with MOK
   - `90-uki-copy.install` copies UKI to `ESP/EFI/Linux/` (or removes it on `remove`)
4. systemd-boot discovers the new UKI on next boot

No custom hooks needed. This is handled entirely by systemd-boot and kernel-install.

**Known gap**: 6.17.0 HWE kernels (carried over from Ubuntu 25.10 during a dist-upgrade
to 26.04) have older maintainer scripts that only scan `/etc/kernel/` — not
`/usr/share/kernel/`. Their install/removal does not trigger UKI creation or cleanup.
Orphaned UKIs from these kernels can be cleaned up manually with `bootctl cleanup` or
`bootctl unlink <id>`. This is a transitional issue; once the old HWE kernels are removed,
only 7.0+ kernels remain and the lifecycle is fully automatic.

### GRUB package update (apt upgrade grub-efi-amd64-signed)

GRUB's postinst runs `grub-install`, overwriting `grubx64.efi` with the GRUB binary.
The APT post-invoke hook (step 10) fires after dpkg finishes and restores the signed
systemd-boot binary.

### systemd-boot package update (apt upgrade systemd-boot)

The postinst runs `bootctl update --graceful`, which copies `.efi.signed` (still the
previous signed version at this point) to `EFI/systemd/` and `EFI/BOOT/`. It also
re-adds the "Linux Boot Manager" UEFI boot entry at the end of the boot order if missing.

The APT post-invoke hook then:
1. Re-signs the new binary → updates `.efi.signed`
2. Copies to `grubx64.efi`, `EFI/systemd/`, and `EFI/BOOT/` (overwriting the old signed version)

After the hook, all three copies are the new signed binary. `systemd-boot-update.service`
does **not** provide a further backstop here: once `EFI/BOOT/` holds the current version,
the version-gated `bootctl update` skips it. The hook is the mechanism that keeps
`EFI/BOOT/` correct, not the service.

The re-created UEFI boot entry is harmless — it appears at the end of the boot order,
after the "Ubuntu" shim entry, so it does not affect which loader the firmware starts.

## APT hook

`/etc/apt/apt.conf.d/99-uki-restore`:

```
DPkg::Post-Invoke { "sbsign --key /etc/mok/MOK.key --cert /etc/mok/MOK.pem --output /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed /usr/lib/systemd/boot/efi/systemd-bootx64.efi && cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed $ESP/EFI/ubuntu/grubx64.efi && cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed $ESP/EFI/systemd/systemd-bootx64.efi && cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed $ESP/EFI/BOOT/BOOTX64.EFI"; };
```

The inline command:

1. Signs `/usr/lib/systemd/boot/efi/systemd-bootx64.efi` with MOK →
   `/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed`
2. Copies the signed binary to `$ESP/EFI/ubuntu/grubx64.efi`
3. Copies the signed binary to `$ESP/EFI/systemd/systemd-bootx64.efi`
4. Copies the signed binary to `$ESP/EFI/BOOT/BOOTX64.EFI`

The `&&` chaining ensures failure at any step aborts the rest and propagates
the error to apt. No separate script file needed.

Step 1 maintains the `.efi.signed` file that `bootctl` natively uses — on the next
systemd-boot *version bump*, `bootctl update` (from postinst or
`systemd-boot-update.service`) deploys the signed version to `EFI/systemd/` and `EFI/BOOT/`
automatically. At the same version it does nothing (version-gated), which is why steps 3–4
copy explicitly.

Step 2 handles the `grubx64.efi` path that `bootctl` doesn't manage.

Steps 3 and 4 ensure `EFI/systemd/` and `EFI/BOOT/` have the freshly signed version
immediately, without waiting for the next boot. This matters on systemd-boot package
upgrades where the postinst's `bootctl update` runs before this hook and deploys the
previous `.efi.signed` to both locations.

This handles all scenarios:
- **GRUB update** overwrites `grubx64.efi` → restored (step 2)
- **systemd-boot update** provides new binary → re-signed and deployed (steps 1–4)
- **`bootctl update`** in postinst deploys old signed version to `EFI/systemd/` and
  `EFI/BOOT/` → both corrected (steps 3–4)

No `|| true` — failure aborts apt loudly, consistent with the fail-fast principle.
The MOK key must exist; if it doesn't, the installation is broken and sbsign must fail.

The script is fast (sbsign takes milliseconds) and idempotent.

**`.efi.signed` durability**: the file lives in `/usr/lib/systemd/boot/efi/`, which is
package-managed territory, but dpkg does not touch files it doesn't own. The `.efi.signed`
file survives `systemd-boot-efi` upgrades because dpkg has no knowledge of it.

**Ordering note**: the APT post-invoke hook runs after all dpkg postinsts complete. On a
systemd-boot upgrade, the postinst's `bootctl update` runs first and deploys the previous
`.efi.signed` to `EFI/systemd/` and `EFI/BOOT/`; steps 3–4 then correct both immediately.
There is no residual lag. A dpkg file trigger firing *before* the postinst was considered
as a more native fix but rejected in favor of these explicit copies — see `D_signed_fallback_cp`.

## ESP layout after installation

```
ESP/
├── EFI/
│   ├── ubuntu/
│   │   ├── shimx64.efi        ← unchanged, Canonical-signed
│   │   └── grubx64.efi        ← systemd-boot, MOK-signed (primary boot path)
│   ├── systemd/
│   │   └── systemd-bootx64.efi  ← systemd-boot, MOK-signed (bootctl is-installed)
│   ├── BOOT/
│   │   └── BOOTX64.EFI        ← systemd-boot, MOK-signed (via install/hook cp; fallback only)
│   └── Linux/
│       ├── <token>-6.17.0-19-generic.efi  ← UKI, MOK-signed
│       └── <token>-6.17.0-18-generic.efi  ← UKI, MOK-signed (previous kernel)
└── loader/
    └── loader.conf             ← systemd-boot config (created by bootctl)
```

The install script and the APT hook keep all three copies — `grubx64.efi`, `EFI/systemd/`,
and `EFI/BOOT/BOOTX64.EFI` — in sync via explicit `cp`. `bootctl`/`systemd-boot-update.service`
only refresh `EFI/BOOT/` on a systemd-boot version bump (version-gated), so they are not a
reliable path to a signed fallback at the current version — hence the explicit copy.

## Known limitations

**Removing `systemd-boot` is not supported.** `apt remove systemd-boot` breaks the UKI
pipeline silently: the system still boots with existing kernels, but new kernel
installs/removals no longer trigger UKI builds or cleanup. Users who want to revert
must restore GRUB before removing `systemd-boot` — see `design/ideas/uninstall-script.md` for a
future uninstall script. The README must warn against removing the package.

## Two-run design

The script requires two runs separated by a reboot:

- **Run 1**: generates MOK key, queues enrollment, instructs user to reboot → **exits**
- **Reboot**: MokManager enrolls MOK
- **Run 2**: MOK is enrolled → proceeds with steps 3–8 (packages, config, signing, hook)

If the MOK is already enrolled (e.g., re-run for repair), the script proceeds directly
to step 3 in a single run.

## Re-run behavior

The install script is idempotent. On re-run:

- MOK key: skipped if already exists
- MOK enrollment: skipped if already enrolled; re-queued if dismissed (exits for reboot)
- Packages: `apt install` is a no-op if already installed
- Config files: overwritten unconditionally (except `/etc/kernel/cmdline` — see `D_config_ownership`)
- UEFI boot entry cleanup: no-op if entry doesn't exist
- systemd-boot signing: re-signs `.efi.signed` and copies to ESP (idempotent)
- APT hook: overwritten unconditionally
- UKIs: rebuilt unconditionally (step 11) — the one step that actually does work on a
  re-run, and the reason a re-run now repairs a missing or stale UKI

Anything baked into a UKI at build time (`/etc/kernel/cmdline`, `uki.conf`, and the
host-only dracut inputs listed in "dracut hostonly: what the initrd freezes at UKI
build time" in research.md) therefore takes effect by re-running the install script;
`rebuild-ukis` on its own is the narrower tool for the same job.

## Resolved questions

- **`60-ukify.install` availability**: shipped by `systemd-ukify`. The two-phase apt
  install ensures it's in place before systemd-boot's postinst triggers `kernel-install`.

- **BLS vs UKI layout conflict**: `bootctl install` creates `ESP/loader/entries/`, which
  would cause kernel-install's auto-detection to choose BLS. However, the explicit
  `layout=uki` in `install.conf` overrides auto-detection entirely. Auto-detection only
  applies when `layout=` is blank or `auto` (the default).

- **Signing systemd-boot at EFI/systemd/ and EFI/BOOT/**: yes — all ESP copies are
  signed, via explicit `cp` in step 9 and the APT hook. `bootctl`'s `.efi.signed`
  mechanism only helps on a version bump (version-gated `bootctl update`), so it is not
  relied on for `EFI/BOOT/` at the current version — the explicit copy is authoritative.
  Note `EFI/BOOT/` is the NVRAM-reset fallback only; its signature has no effect on normal
  boot (verify treats a bad signature there as a warning, not a failure).

- **Shim verification of MOK-signed UKIs**: confirmed working. Shim 15.8 overrides the
  EFI Security2 protocol; when systemd-boot calls standard `LoadImage()`, shim's handler
  verifies against both firmware db and MOK. See research.md for details.

- **loader.conf**: left at `bootctl install` defaults. systemd-boot's configuration is
  well-documented (`loader.conf(5)`); the user can customize timeout, default entry, etc.
  after installation.

- **systemd-boot-update.service**: left disabled (the default). Safe to enable with
  `.efi.signed` in place, but not required and not sufficient — the install script and APT
  hook handle all three copies (`grubx64.efi`, `EFI/systemd/`, `EFI/BOOT/`) via explicit
  `cp`, and the version-gated service does not refresh `EFI/BOOT/` at the current version
  anyway.
