# NVRAM-reset recovery via EFI/BOOT/ fallback

**Problem**: if firmware NVRAM is reset (clearing all UEFI boot entries), the firmware
falls back to `EFI/BOOT/BOOTX64.EFI`. With the `.efi.signed` mechanism, `bootctl`
deploys a MOK-signed systemd-boot there — but the firmware verifies against its own
Secure Boot db (not MOK), so the MOK signature is not recognized. With Secure Boot
enabled, the system is unbootable without manual intervention (USB recovery).

**Why the current MOK signature there is inert.** Signing `EFI/BOOT/BOOTX64.EFI`
buys zero boot capability under *either* condition:
- **Normal boot** never reaches it — the firmware uses the NVRAM `BootXXXX` entry
  (shim → `grubx64.efi` → UKI), leaving `EFI/BOOT/` untouched.
- **NVRAM reset** *does* invoke it, but the firmware loads it **directly, bypassing
  shim** — and MOK verification is a service *shim* provides, not the firmware. A
  MOK-signed binary is unknown to the firmware's own Secure Boot db, so it is rejected.

So only **shim** at this path (MS-signed → accepted by firmware db) can make the
fallback bootable; the signature on a systemd-boot copy cannot, at any version. That is
why the third `cp` is kept purely as ESP-consistency hygiene and `verify` reports a bad
signature there as WARN, not FAIL (see `SOLUTION.md`, `DECISIONS.md`).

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
