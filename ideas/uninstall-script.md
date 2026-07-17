# Uninstall script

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
