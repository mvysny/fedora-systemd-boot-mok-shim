# Solution: Secure Boot with systemd-boot and MOK-signed UKIs

## Boot chain

```
UEFI firmware
  → shimx64.efi          (verified by firmware via Microsoft/Canonical CA)
    → grubx64.efi         (= systemd-boot, MOK-signed, verified by shim)
      → UKI in EFI/Linux/ (MOK-signed, verified by shim transparently)
```

Shim hardcodes loading `grubx64.efi`. We place a MOK-signed copy of systemd-boot there.
systemd-boot discovers UKIs in `EFI/Linux/` and presents a boot menu.

**How shim verifies UKIs loaded by systemd-boot**: shim 15.8 (Ubuntu 25.10) overrides
the EFI Security2 Architectural Protocol. When systemd-boot calls standard UEFI
`LoadImage()` to load a UKI, the firmware internally invokes the Security2 protocol for
verification — shim's handler checks both firmware db and MOK. This is completely
transparent to systemd-boot; no shim-specific code is needed. See NOTES.md for details.

## What the install script does

### Step 1: Generate MOK key pair

Create RSA 4096 key + self-signed certificate (100-year validity) at `/etc/mok/`.
Skip if the key already exists.

**Files created**: `/etc/mok/MOK.key`, `/etc/mok/MOK.pem`, `/etc/mok/MOK.der`

### Step 2: Install prerequisite packages

```
apt install systemd-ukify sbsigntool systemd-boot-efi
```

This installs ukify, sbsign, and the EFI stub — but not systemd-boot itself yet.
The `60-ukify.install` kernel-install plugin (shipped by `systemd-ukify`) and signing
tools are now available.

**Why a separate apt call**: `systemd-boot`'s postinst (step 4) calls `kernel-install add`
for all installed kernels on first install. For this to produce signed UKIs, the ukify
plugin, signing tools, and configuration files (step 3) must already be in place. A single
`apt install` of all packages would not guarantee this ordering — dpkg may configure
`systemd-boot` before `systemd-ukify`. Two apt calls make the ordering correct by
construction. Performance is not a concern; the script runs once.

### Step 3: Write configuration files

**`/etc/kernel/install.conf`**:
```
layout=uki
initrd_generator=dracut
uki_generator=ukify
```

The explicit `layout=uki` is critical: `kernel-install` auto-detects layout when this
is blank or `auto`, and would choose BLS if `$BOOT/loader/entries/` exists (which
`bootctl install` creates in step 4). The explicit setting overrides auto-detection.

**`/etc/kernel/uki.conf`**:
```
[UKI]
SecureBootPrivateKey=/etc/mok/MOK.key
SecureBootCertificate=/etc/mok/MOK.pem
```

**`/etc/kernel/cmdline`**: derived from `/proc/cmdline`, stripping `BOOT_IMAGE=`.
On re-run, warn and pause if existing content differs (see DECISIONS.md).

### Step 4: Install systemd-boot

```
apt install systemd-boot
```

The package postinst runs automatically:

1. `bootctl install --make-machine-id-directory=auto` — installs systemd-boot to
   `ESP/EFI/systemd/systemd-bootx64.efi` and `ESP/EFI/BOOT/BOOTX64.EFI`, creates
   "Linux Boot Manager" UEFI boot entry
2. `kernel-install add` for every installed kernel — since `install.conf` is already
   configured for UKI layout, this builds MOK-signed UKIs and places them in
   `ESP/EFI/Linux/`

Both happen automatically inside the postinst. After this step, UKIs are already
built and deployed.

### Step 5: Clean up unwanted UEFI boot entry

The postinst created a "Linux Boot Manager" entry pointing to
`\EFI\systemd\systemd-bootx64.efi`. We don't want this — we boot via shim's existing
"Ubuntu" entry, which loads `grubx64.efi`.

```
# Find and remove the "Linux Boot Manager" entry
entry=$(efibootmgr | grep "Linux Boot Manager" | grep -oP 'Boot\K[0-9A-Fa-f]{4}')
efibootmgr -b "$entry" -B
```

### Step 6: Sign systemd-boot and place on ESP

Sign the systemd-boot binary with the MOK key and copy to all three ESP locations:

```
sbsign --key /etc/mok/MOK.key --cert /etc/mok/MOK.pem \
    --output ESP/EFI/ubuntu/grubx64.efi \
    /usr/lib/systemd/boot/efi/systemd-bootx64.efi
cp ESP/EFI/ubuntu/grubx64.efi ESP/EFI/systemd/systemd-bootx64.efi
cp ESP/EFI/ubuntu/grubx64.efi ESP/EFI/BOOT/BOOTX64.EFI
```

Three copies of the signed binary:
- `EFI/ubuntu/grubx64.efi` — loaded by shim (primary boot path)
- `EFI/systemd/systemd-bootx64.efi` — keeps `bootctl is-installed` working, and
  boots correctly if the "Linux Boot Manager" UEFI entry is used directly
- `EFI/BOOT/BOOTX64.EFI` — EFI fallback path, used if firmware NVRAM is reset and
  all boot entries are lost; must be signed for Secure Boot

### Step 7: Write APT post-invoke hook

Write `/etc/apt/apt.conf.d/99-uki-restore` — see "APT hook" section below.

### Step 8: Queue MOK enrollment

```
mokutil --import /etc/mok/MOK.der
```

Prompts for a one-time password. The key is queued for enrollment in NVRAM.

### Step 9: Instruct user to reboot

Two reboots are needed:

- **Reboot 1**: shim detects pending MOK enrollment → launches MokManager → user
  enters the one-time password → MOK enrolled → system reboots automatically
- **Reboot 2**: shim → grubx64.efi (systemd-boot, now verified via enrolled MOK)
  → UKI → system boots

If Secure Boot is off (recommended for initial testing), shim does not verify
signatures, so the system boots on the first reboot after MokManager enrollment.

## Ongoing maintenance

### Kernel install/removal (apt install linux-image-*, apt remove linux-image-*)

Fully automatic via systemd-boot's existing hooks:

1. dpkg runs `/etc/kernel/postinst.d/zz-systemd-boot` (or `postrm.d/`)
2. Hook calls `kernel-install add` (or `remove`)
3. kernel-install pipeline:
   - `50-dracut.install` builds initrd in staging area
   - `60-ukify.install` assembles UKI (kernel + initrd + cmdline), signs with MOK
   - `90-uki-copy.install` copies UKI to `ESP/EFI/Linux/`
4. systemd-boot discovers the new UKI on next boot

No custom hooks needed. This is handled entirely by systemd-boot and kernel-install.

### GRUB package update (apt upgrade grub-efi-amd64-signed)

GRUB's postinst runs `grub-install`, overwriting `grubx64.efi` with the GRUB binary.
The APT post-invoke hook (step 7) fires after dpkg finishes and restores the signed
systemd-boot binary.

### systemd-boot package update (apt upgrade systemd-boot)

The postinst runs `bootctl update --graceful`, which updates
`ESP/EFI/systemd/systemd-bootx64.efi` with the new version. It also re-adds the
"Linux Boot Manager" UEFI boot entry at the end of the boot order if missing.

The APT post-invoke hook then re-signs the new systemd-boot binary and copies it
to `grubx64.efi`.

The re-created UEFI boot entry is harmless — it appears at the end of the boot order,
after the "Ubuntu" shim entry, so it does not affect which loader the firmware starts.

## APT hook

`/etc/apt/apt.conf.d/99-uki-restore`:

```
DPkg::Post-Invoke { "/usr/local/sbin/update-grubx64-efi"; };
```

The hook delegates to a script that:

1. Signs `/usr/lib/systemd/boot/efi/systemd-bootx64.efi` with MOK
2. Copies the signed binary to all three ESP locations:
   `EFI/ubuntu/grubx64.efi`, `EFI/systemd/systemd-bootx64.efi`, `EFI/BOOT/BOOTX64.EFI`

This handles three scenarios:
- **GRUB update** overwrites `grubx64.efi` → restored
- **systemd-boot update** provides new binary → re-signed and deployed to all locations
- **`bootctl update`** overwrites `EFI/systemd/` and `EFI/BOOT/` with unsigned copies
  → overwritten with signed versions

No `|| true` — failure aborts apt loudly, consistent with the fail-fast principle.
The MOK key must exist; if it doesn't, the installation is broken and sbsign must fail.

The script is fast (sbsign takes milliseconds) and idempotent. Running it when
neither GRUB nor systemd-boot was updated produces the same output.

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
│   │   └── BOOTX64.EFI        ← systemd-boot, MOK-signed (EFI fallback)
│   └── Linux/
│       ├── <token>-6.17.0-19-generic.efi  ← UKI, MOK-signed
│       └── <token>-6.17.0-18-generic.efi  ← UKI, MOK-signed (previous kernel)
└── loader/
    └── loader.conf             ← systemd-boot config (created by bootctl)
```

All three systemd-boot copies are the same MOK-signed binary. The APT hook keeps
them in sync after GRUB or systemd-boot package updates.

## Re-run behavior

The install script is idempotent. On re-run:

- MOK key: skipped if already exists and enrolled
- Packages: `apt install` is a no-op if already installed
- Config files: overwritten unconditionally (except `/etc/kernel/cmdline` — see DECISIONS.md)
- UEFI boot entry cleanup: no-op if entry doesn't exist
- systemd-boot signing: re-signs and copies (idempotent)
- APT hook: overwritten unconditionally
- MOK enrollment: skipped if already enrolled; re-queued if dismissed

## Open questions

1. **loader.conf**: `bootctl install` creates `ESP/loader/loader.conf` with a default
   config. Does it need customization for our use case? E.g., default entry selection,
   timeout, etc.

2. **systemd-boot-update.service**: should we enable it? It updates the ESP binary
   on every boot (with `--no-variables`). Currently disabled by default. The postinst
   already handles updates on package upgrades, and the APT hook handles all three ESP
   locations. Probably not needed — but worth verifying.

## Resolved questions

- **`60-ukify.install` availability**: shipped by `systemd-ukify`. The two-phase apt
  install ensures it's in place before systemd-boot's postinst triggers `kernel-install`.

- **BLS vs UKI layout conflict**: `bootctl install` creates `ESP/loader/entries/`, which
  would cause kernel-install's auto-detection to choose BLS. However, the explicit
  `layout=uki` in `install.conf` overrides auto-detection entirely. Auto-detection only
  applies when `layout=` is blank or `auto` (the default).

- **Signing systemd-boot at EFI/systemd/ and EFI/BOOT/**: yes — all three ESP copies
  are signed. `EFI/systemd/` is needed if the "Linux Boot Manager" entry is used
  directly. `EFI/BOOT/BOOTX64.EFI` is the EFI fallback path used after firmware NVRAM
  reset — must be signed for Secure Boot.

- **Shim verification of MOK-signed UKIs**: confirmed working. Shim 15.8 overrides the
  EFI Security2 protocol; when systemd-boot calls standard `LoadImage()`, shim's handler
  verifies against both firmware db and MOK. See NOTES.md for details.
