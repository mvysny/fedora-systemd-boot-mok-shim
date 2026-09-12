# Uninstall script

**Problem**: there is no automated way to revert the system to a standard GRUB boot
chain. A user who wants to remove this setup must manually undo everything `install` did.

**Idea**: provide an `uninstall` script that reverses the install script's changes and
restores GRUB as the boot loader.

## Feasibility (researched) — a *script* is viable; a `prerm` is not

Unlike `install`, uninstall does **not** hit a hard reboot/interactive wall for its core
purpose (restore stock GRUB boot). The only reboot-gated piece is optional (see MOK
below). So a standalone script can safely do ~90% of the revert non-interactively. It is
still unfit for a deb `prerm` — boot-chain surgery plus a wise verification reboot cannot
run safely in a non-interactive maintainer script (see [[distribute-as-deb]]).

### What the revert must do — and the critical ordering

1. **Remove the APT hook `/etc/apt/apt.conf.d/99-uki-restore` FIRST.** This is the
   subtle trap: the hook re-signs systemd-boot onto `EFI/ubuntu/grubx64.efi` on every
   apt transaction. If GRUB is reinstalled while the hook still exists, the next `apt`
   run silently clobbers `grubx64.efi` back to systemd-boot and re-breaks the uninstall.
2. **Revert `/etc/kernel/install.conf`** (drop `layout=uki`/`uki_generator`/
   `initrd_generator`) so `kernel-install` stops building UKIs; remove `uki.conf`,
   `cmdline`. Remove the UKIs from `$ESP/EFI/Linux/`.
3. **Restore GRUB as `grubx64.efi`**: `grub-install` + `update-grub` repopulates
   `$ESP/EFI/ubuntu/grubx64.efi` (which install overwrote with signed systemd-boot).
   Ubuntu's shim (`shimx64.efi`) chainloads it, so the GRUB chain is restored. GRUB
   packages were never removed by install, so this just regenerates.
4. **Remove `systemd-boot` package** — its `prerm` cleans `EFI/systemd/` and the boot
   entry. Recreate the `ubuntu` NVRAM entry if missing (grub-install does this).
5. **Revert fstab `umask=0077`** (cosmetic; low risk). Delete `/etc/mok`.

### The genuine hazards (not a reboot wall, but real)

- **No backups exist.** `install` edits fstab in place, overwrites `grubx64.efi`, and
  deletes the "Linux Boot Manager" NVRAM entry — taking no backups. Nothing is truly
  lost (all regenerable), but uninstall *reconstructs* rather than *restores*. A future
  install improvement: stash originals so uninstall can restore exactly.
- **A verification reboot is wise.** Like install, a safe uninstall wants a "reboot and
  confirm GRUB boots" checkpoint before declaring success — you don't want to discover a
  dead bootloader at next power-on. So uninstall inherits install's human-in-the-loop
  character (though not the reboot *gating*).
- **Secure Boot stays safe.** Ubuntu's restored `grubx64.efi` is Canonical-signed, so it
  boots under Secure Boot via shim — restoring GRUB does not brick an SB-on machine.

### MOK un-enrollment — the one reboot-gated step, and it's optional

`mokutil --delete MOK.der` hits the **same reboot + MokManager + password wall** as
enrollment: it only queues the request; the user must reboot into MokManager and confirm
with the password. BUT leaving the MOK enrolled after uninstall is **harmless** — it's a
trusted key that now signs nothing. So uninstall should **skip** un-enrollment by default
and document it as an optional, reboot-gated extra step. This is why uninstall, unlike
install, is not fundamentally reboot-gated.

**Deferred because**: the install script is the priority. Uninstall can be documented as
manual steps in the README for the initial version.
