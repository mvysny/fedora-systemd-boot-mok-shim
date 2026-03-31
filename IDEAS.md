# Ideas for Future Improvements

Ideas that are out of scope for the initial implementation but worth revisiting later.

---

## NVRAM-reset recovery via EFI/BOOT/ fallback

**Problem**: if firmware NVRAM is reset (clearing all UEFI boot entries), the firmware
falls back to `EFI/BOOT/BOOTX64.EFI`. With the `.efi.signed` mechanism, `bootctl`
deploys a MOK-signed systemd-boot there — but the firmware verifies against its own
Secure Boot db (not MOK), so the MOK signature is not recognized. With Secure Boot
enabled, the system is unbootable without manual intervention (USB recovery).

**Idea**: place shim as `EFI/BOOT/BOOTX64.EFI` and a MOK-signed systemd-boot as
`EFI/BOOT/grubx64.efi`. Shim resolves `grubx64.efi` relative to its own directory
(confirmed: the DEFAULT_LOADER in Ubuntu's shim binary is `\\grubx64.efi`, a relative
path). The recovery chain would be:

```
firmware → EFI/BOOT/BOOTX64.EFI (= shim) → EFI/BOOT/grubx64.efi (= systemd-boot) → UKI
```

**Complication**: `bootctl update` (run by the systemd-boot postinst on package upgrades)
overwrites `EFI/BOOT/BOOTX64.EFI` with unsigned systemd-boot. The APT hook would need to
restore shim there after every apt run, adding two more files to maintain:
- `EFI/BOOT/BOOTX64.EFI` ← copy of `shimx64.efi`
- `EFI/BOOT/grubx64.efi` ← MOK-signed systemd-boot

**Deferred because**: NVRAM reset is rare in practice. The added complexity (more files
for the APT hook to manage, potential interactions with `bootctl update`) is not justified
for the initial version. Document the limitation in README instead.

**Note**: shim logs `Invoked from removable media path, ignoring boot options` when
loaded from `EFI/BOOT/`. This may affect behavior — would need testing before
implementing.

---

## dpkg trigger for re-signing systemd-boot

**Problem**: the APT post-invoke hook runs after all dpkg postinsts. On a systemd-boot
upgrade, the postinst's `bootctl update` runs first and deploys the previous
`.efi.signed` to `EFI/systemd/` and `EFI/BOOT/`. The APT hook then corrects
`EFI/systemd/`, but `EFI/BOOT/` isn't updated until the next boot.

**Idea**: use a dpkg file trigger instead of (or in addition to) the APT hook:

```
interest-noawait /usr/lib/systemd/boot/efi/systemd-bootx64.efi
```

The trigger fires when the watched file changes during dpkg processing — i.e., when
`systemd-boot-efi` is upgraded. The signing script runs as part of dpkg processing,
**before** the `systemd-boot` postinst calls `bootctl update`. This means `.efi.signed`
is already current when `bootctl update` picks it up, and all ESP locations get the
new signed version immediately.

**Prior art**: a blog post by copyninja describes this exact approach for personal
Secure Boot setups.

**Complication**: dpkg triggers require either a `.deb` package or manually placing
files in `/var/lib/dpkg/info/` (unconventional and fragile). For a standalone install
script, the APT hook is simpler and more robust.

**Deferred because**: the ordering issue is minor (one boot with the old signed version
at `EFI/BOOT/`, which is still functional) and `systemd-boot-update.service` catches up
on the next boot. The APT hook + step 3 correction is sufficient for the initial version.

---

## Uninstall script

**Problem**: there is no automated way to revert the system to a standard GRUB boot
chain. A user who wants to remove this setup must manually:

1. Restore `grubx64.efi` to the original GRUB binary (via `grub-install` or by
   copying `/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed`)
2. Remove the APT hook (`/etc/apt/apt.conf.d/99-uki-restore`)
3. Remove the kernel-install UKI configuration (`/etc/kernel/install.conf`,
   `/etc/kernel/uki.conf`)
4. Optionally remove the MOK key (`mokutil --delete`, reboot for MokManager)
5. Optionally remove `systemd-boot` package and clean up ESP
6. Run `update-grub` to regenerate GRUB configuration

**Idea**: provide an `uninstall` script that reverses the install script's changes and
restores GRUB as the boot loader.

**Deferred because**: the install script is the priority. Uninstall can be documented
as manual steps in the README for the initial version.
