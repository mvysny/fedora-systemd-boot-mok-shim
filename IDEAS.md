# Ideas for Future Improvements

Ideas that are out of scope for the initial implementation but worth revisiting later.

---

## NVRAM-reset recovery via EFI/BOOT/ fallback

**Problem**: if firmware NVRAM is reset (clearing all UEFI boot entries), the firmware
falls back to `EFI/BOOT/BOOTX64.EFI`. Currently, `bootctl install` places unsigned
systemd-boot there. With Secure Boot enabled, the firmware rejects the unsigned binary
and the system is unbootable without manual intervention (USB recovery).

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
