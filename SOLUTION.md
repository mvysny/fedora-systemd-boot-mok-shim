# Solution: Secure Boot with systemd-boot and MOK-signed UKIs

## Boot chain

```
UEFI firmware
  → shimx64.efi          (verified by firmware via Microsoft/Canonical CA)
    → grubx64.efi         (= systemd-boot, MOK-signed, verified by shim)
      → UKI in EFI/Linux/ (MOK-signed, verified by shim via systemd-boot)
```

Shim hardcodes loading `grubx64.efi`. We place a MOK-signed copy of systemd-boot there.
systemd-boot discovers UKIs in `EFI/Linux/` and presents a boot menu.

## What the install script does

### Step 1: Generate MOK key pair

Create RSA 4096 key + self-signed certificate (100-year validity) at `/etc/mok/`.
Skip if the key already exists.

**Files created**: `/etc/mok/MOK.key`, `/etc/mok/MOK.pem`, `/etc/mok/MOK.der`

### Step 2: Install packages

Two-phase install to ensure correct ordering:

```
apt install systemd-ukify sbsigntool systemd-boot-efi
```

This installs ukify, sbsign, and the EFI stub — but not systemd-boot itself yet.
The `60-ukify.install` kernel-install plugin and signing tools are now available.

### Step 3: Write configuration files

**`/etc/kernel/install.conf`**:
```
layout=uki
initrd_generator=dracut
uki_generator=ukify
```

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

### Step 6: Sign systemd-boot and place as grubx64.efi

Sign the systemd-boot binary with the MOK key:

```
sbsign --key /etc/mok/MOK.key --cert /etc/mok/MOK.pem \
    --output ESP/EFI/ubuntu/grubx64.efi \
    /usr/lib/systemd/boot/efi/systemd-bootx64.efi
```

This overwrites the GRUB binary. From this point, shim loads systemd-boot instead
of GRUB.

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
2. Copies the signed binary to `ESP/EFI/ubuntu/grubx64.efi`

This handles both GRUB updates (grubx64.efi overwritten → restored) and systemd-boot
updates (new binary → re-signed and copied). No `|| true` — failure aborts apt
loudly, consistent with the fail-fast principle.

The script is fast (sbsign takes milliseconds) and idempotent. Running it when
neither GRUB nor systemd-boot was updated is a harmless no-op that produces the
same output.

## ESP layout after installation

```
ESP/
├── EFI/
│   ├── ubuntu/
│   │   ├── shimx64.efi        ← unchanged, Canonical-signed
│   │   └── grubx64.efi        ← systemd-boot, MOK-signed (was GRUB)
│   ├── systemd/
│   │   └── systemd-bootx64.efi  ← unsigned, placed by bootctl install
│   ├── BOOT/
│   │   └── BOOTX64.EFI        ← fallback, placed by bootctl install
│   └── Linux/
│       ├── <token>-6.17.0-19-generic.efi  ← UKI, MOK-signed
│       └── <token>-6.17.0-18-generic.efi  ← UKI, MOK-signed (previous kernel)
└── loader/
    └── loader.conf             ← systemd-boot config (created by bootctl)
```

`EFI/systemd/systemd-bootx64.efi` exists solely so that `bootctl is-installed`
returns true, which gates the `zz-systemd-boot` dpkg hooks. It is unsigned and
never loaded by shim (shim only loads `EFI/ubuntu/grubx64.efi`).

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

1. **BLS cleanup**: when systemd-boot is first installed (step 4), the postinst runs
   `kernel-install add` for all kernels. If `install.conf` is already configured for
   UKI layout, this produces UKIs. But `bootctl install` also creates
   `ESP/loader/entries/` — does `kernel-install add` with `layout=uki` leave any
   BLS artifacts? If so, are they harmless or do they cause duplicate boot menu entries?

2. **`60-ukify.install` availability**: which package ships this plugin? If it comes
   from `systemd-ukify`, the two-phase apt install (step 2 then step 4) ensures it's
   in place before systemd-boot's postinst triggers `kernel-install add`. If it comes
   from another package, the ordering may need adjustment.

3. **loader.conf**: `bootctl install` creates `ESP/loader/loader.conf` with a default
   config. Does it need customization for our use case? E.g., default entry selection,
   timeout, etc.

4. **Signing systemd-boot at ESP/EFI/systemd/**: should the unsigned copy at
   `EFI/systemd/systemd-bootx64.efi` also be signed? It's not loaded by shim, but
   if a user boots via the "Linux Boot Manager" UEFI entry directly (bypassing shim),
   it would fail Secure Boot verification. Signing it too would be harmless and
   might prevent confusion.

5. **systemd-boot-update.service**: should we enable it? It updates the ESP binary
   on every boot (with `--no-variables`). Currently disabled by default. The postinst
   already handles updates on package upgrades, and the APT hook handles grubx64.efi.
   Probably not needed — but worth verifying.
