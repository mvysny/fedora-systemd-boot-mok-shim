# What each PCR register measures, and what moves it

*Research backing [`../tpm2-auto-unlock.md`](../tpm2-auto-unlock.md). Background for the
design work, not spec — researched 2026-08-25. Verified platform behaviour belongs in
`research.md`; what lives here is the sourcing and reasoning behind the design choices, and it
dies with the idea.*

## The PCR registers

A PCR is a fixed-size hash register inside the TPM that cannot be written, only *extended*:
`PCR_new = H(PCR_old || measurement)`. That makes the value a one-way, order-dependent
digest of everything measured into it since the last reset, and PCRs reset only on platform
reset. "Sealing to a PCR" means the TPM will release a secret only when the register holds
one specific value, so *any* change to *any* component measured into it — in any order —
locks the secret away.

The allocation below is the UAPI Group's "Linux TPM PCR Registry", which is the de-facto
authority for how systemd and the Linux boot chain use the TCG-defined registers.

### PCRs 0–7 — the TCG-defined range, owned by firmware

| PCR | Name | What it measures | What changes it |
|-----|------|------------------|-----------------|
| 0 | Platform firmware / SRTM, POST BIOS, embedded drivers | The core firmware executable code (the BIOS/UEFI image itself) | **Any BIOS/UEFI firmware update.** Also CPU microcode updates on some platforms |
| 1 | Platform configuration | SMBIOS type 1/2/11 data, firmware setup values | **BIOS setup changes** (boot order, virtualization toggles, memory settings) and **hardware replacement** — CPU, RAM, board serials |
| 2 | Drivers and apps / extended or pluggable executable code | Option ROMs and UEFI drivers from add-in cards | **Adding, removing or reflashing a GPU, NIC, RAID/HBA or Thunderbolt card**; a dGPU vBIOS update |
| 3 | Drivers and apps configuration | Configuration data belonging to those option ROMs | Option-ROM setting changes (e.g. a RAID controller's config) |
| 4 | Boot manager code and boot attempts | Every PE binary the firmware launches — shim, systemd-boot/GRUB, the UKI — plus the boot-attempt sequence | **Every bootloader update, every shim update, every UKI rebuild.** Also a *failed* boot attempt before a successful one, on firmware that does not emit `EV_OMIT_BOOT_DEVICE_EVENTS` |
| 5 | Boot manager configuration / GPT | The GPT partition table, `loader.conf` | **Repartitioning**, resizing, adding a partition; boot-entry configuration changes |
| 6 | Platform manufacturer specific | Vendor-defined; on many platforms effectively unused | Vendor-dependent |
| 7 | Secure Boot policy | The `SecureBoot` flag, and the contents of `PK`, `KEK`, `db`, `dbx` — plus an `EV_EFI_VARIABLE_AUTHORITY` event naming **the certificate that authenticated each binary** (not the binary's own hash), plus `EV_EFI_ACTION` events for degraded firmware states ("UEFI Debug Mode", "DMA Protection Disabled") | **Toggling Secure Boot; enrolling or rotating PK/KEK/db keys; any `dbx` revocation update (fwupd does these unattended); a firmware update that rewrites the certificate store; enabling a firmware debugger; disabling DMA protection.** Notably *not* changed by rebuilding a binary that is signed by the same certificate |

### PCRs 8–15 — the OS range

| PCR | Name | Measured by | What it measures | What changes it |
|-----|------|-------------|------------------|-----------------|
| 8 | Boot loader commands | GRUB | GRUB commands and the kernel command line | Any `grub.cfg` / kernel-cmdline change (GRUB-only; unused in a systemd-boot + UKI setup) |
| 9 | Boot loader files / kernel initrd | GRUB, Linux kernel | Every file GRUB reads; initrds loaded via `LOAD_FILE2` | Kernel/initrd updates |
| 10 | IMA | IMA subsystem | The IMA measurement log | Any file IMA measures |
| 11 | Kernel boot / UKI | systemd-stub, `systemd-pcrphase` | The UKI's own PE sections (kernel, initrd, cmdline, osrel, …) and the boot-phase strings (`enter-initrd`, `leave-initrd`, `sysinit`, `ready`) | **Every UKI rebuild.** Also advances *during* boot as each phase is entered — this is what makes "only the initrd may unseal" enforceable |
| 12 | Kernel config | systemd-stub | Kernel command line, credentials, config images, addons — **this is the PCR Canonical's secboot calls the "kernel config" PCR** | Cmdline changes, credential/addon changes; on Ubuntu Core, also the model assertion |
| 13 | Sysext | systemd-stub | System extension images for the initrd | sysext changes |
| 14 | MOK / shim policy | shim | shim's MOK certificates and hashes (`MokList`, `MokListX`, …) | **`mokutil --import` / `--delete`, MOK enrollment via MokManager, MOK key rotation** — i.e. exactly what this project's `install` does |
| 15 | System identity | `systemd-cryptsetup`, `systemd-pcrmachine`, `systemd-pcrfs` | LUKS volume keys, machine-id, filesystem mount data | Unsealing the root volume (deliberately — see [`incusos-signed-policies.md`](incusos-signed-policies.md)), machine-id change, root-fs change |

### PCRs 16–23

16 is the debug PCR (resettable from the OS — never seal to it). 17–22 are the DRTM/locality
range, used by Intel TXT / AMD SKINIT; 23 is application-specific and OS-resettable. Under
the Linux registry 16–23 are simply unallocated and free for OS use. **Never seal to a
resettable PCR** — software can put it back to a known value at will, which voids the
guarantee entirely.

**Sources**: [UAPI.7 Linux TPM PCR Registry](https://uapi-group.org/specifications/specs/linux_tpm_pcr_registry/),
[canonical/secboot `internal/efi/tcg_pcrs.go`](https://github.com/canonical/secboot/blob/master/internal/efi/tcg_pcrs.go),
[canonical/secboot `efi/pcr_profile.go`](https://github.com/canonical/secboot/blob/master/efi/pcr_profile.go).
