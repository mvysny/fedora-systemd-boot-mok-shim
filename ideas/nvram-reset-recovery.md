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
`EFI/BOOT/grubx64.efi`. The recovery chain would be:

```
firmware → EFI/BOOT/BOOTX64.EFI (= shim) → EFI/BOOT/grubx64.efi (= systemd-boot) → UKI
```

**Loader path — confirmed the chain resolves as intended.** Shim locates its second-stage
loader *relative to its own directory*: `generate_path_from_image_path()` takes shim's own
LoadedImage device path, strips the filename, and appends the loader name with any leading
`\` removed. So shim at `\EFI\BOOT\BOOTX64.EFI` loads `\EFI\BOOT\grubx64.efi`. The
DEFAULT_LOADER string in Ubuntu's `shimx64.efi.signed` reads as `\grubx64.efi` (verified via
`strings -el`) — absolute-*looking*, but shim makes it relative by joining with its own dir,
which is the same mechanism every distro relies on for `\EFI\ubuntu\`. This is the load-bearing
assumption and it holds.

**Payoff is scenario-dependent — worst case is only partial.** MOK lives in shim's own
non-volatile variable (`MokList`, GUID `605dab50-e046-4300-abb6-3dd810dd8b23`), *separate*
from `BootOrder`/`Boot####`. So what "NVRAM reset" actually clears decides the outcome:

| Scenario | MokList survives? | With shim at EFI/BOOT/ |
|---|---|---|
| `BootOrder`/`Boot####` cleared only (e.g. `efibootmgr` deletion) | yes | **Full silent recovery** |
| Firmware "load setup defaults" (typical) | usually yes | Full recovery |
| Full NVRAM wipe / CMOS-battery death / corruption | **no** — MokList gone too | Shim boots, but systemd-boot fails MOK verification → lands in **MokManager**; user must re-enroll the MOK from the `.cer` on the ESP |

The common "boot entries vanished" case recovers fully — that's the real win. A total wipe
still needs manual MOK re-enrollment, but even then shim-at-fallback is strictly better than
today (today the firmware rejects the MOK-signed systemd-boot outright → dead fallback; with
shim it at least boots into MokManager for guided recovery).

**Ongoing cost — two files now fight `bootctl`.** `bootctl update` (systemd-boot postinst,
on every package upgrade) overwrites `EFI/BOOT/BOOTX64.EFI` with *unsigned* systemd-boot. The
APT hook must restore both files after every apt run:
- `EFI/BOOT/BOOTX64.EFI` ← copy of `shimx64.efi` (MS-signed)
- `EFI/BOOT/grubx64.efi` ← MOK-signed systemd-boot

Our existing `DPkg::Post-Invoke` already runs last (after bootctl during dpkg processing), so
the ordering works — same pattern as the current third `cp`. But it doubles the
fallback-maintenance surface.

**Implementation delta** (small — roughly half a day of edits, dominated by testing):
- `install`: replace the current third `cp` (signed systemd-boot → `BOOTX64.EFI`) with two
  copies — `shimx64.efi` → `BOOTX64.EFI` and signed systemd-boot → `EFI/BOOT/grubx64.efi`.
- APT hook: mirror the same two copies.
- `verify`: `EFI/BOOT/BOOTX64.EFI` is now MS-signed *shim*, not MOK-signed — stop expecting a
  MOK signature there (the WARN already fits); add `EFI/BOOT/grubx64.efi` as a MOK
  consistency target instead.
- Docs: `SOLUTION.md`, `NOTES.md`, `README.md` (the NVRAM-reset limitation flips from
  "unrecoverable" to "recoverable except on full wipe").

**Testing burden is the real effort.** Needs a real Secure Boot firmware, not docker:
OVMF/QEMU with the MOK enrolled, boot normally, then wipe the efivars (delete `Boot####`;
separately test wiping `MokList` too) and confirm the fallback chain boots / lands in
MokManager. Also confirm the removable-media note below in practice.

**Deferred because**: NVRAM reset is rare, and the payoff is full only in the non-wipe case
while the maintenance surface (two ESP files fighting `bootctl`) is permanent. Document the
limitation in README instead.

**Note**: shim logs `Invoked from removable media path, ignoring boot options` when loaded
from `EFI/BOOT/`. It ignores the *LoadOptions*, not the default-loader chainload — our chain
carries no load options, so it should be unaffected, but this needs confirming on real
firmware before implementing.
