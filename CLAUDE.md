# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Documentation project providing a guide for securing Ubuntu boot using systemd-stub and Unified Kernel Images (UKI), eliminating the Evil Maid attack vulnerability by replacing GRUB with a signed UKI.

The entire project is a single `README.md` hosted on Codeberg (`codeberg.org/mvysny/ubuntu-systemd-stub`).
A shell script will be produced as well - ongoing work.

## Key Concepts

- **Evil Maid attack**: GRUB doesn't verify initrd, allowing tampering with an unattended machine
- **UKI (Unified Kernel Image)**: Bundles kernel + initrd + command line into a single signed PE binary
- **MOK (Machine Owner Key)**: User-managed key enrolled in shim for signing the UKI
- **Boot chain**: UEFI firmware → shim → UKI (replaces GRUB)
- **Target**: Ubuntu 25.10+ with dracut and systemd-stub

## Shell script

A shell script is provided, which executes the steps outlined in `README.md`: the `install` script.

## Open: Preventing GRUB from overwriting grubx64.efi

When `grub-efi-amd64-signed` is updated via apt, its postinst copies the real GRUB binary to
`/boot/efi/EFI/ubuntu/grubx64.efi`, overwriting the UKI. We need to prevent this.

### Ruled out approaches

- **Remove GRUB packages**: `shim-signed` is marked as essential; removing it (and its dependency `grub-efi-amd64-signed`) is blocked by apt as removing essential system-critical packages.
- **`apt-mark hold` on GRUB packages**: Risks blocking `shim-signed` updates and causing apt dependency errors.
- **`dpkg-divert`**: GRUB's postinst writes to the ESP via `grub-install` (a runtime tool), not via dpkg file extraction, so diversions are not respected.

### Remaining candidates

- **APT post-invoke hook** (leading candidate): Add a `DPkg::Post-Invoke` hook in `/etc/apt/apt.conf.d/` that re-copies the latest signed UKI over `grubx64.efi` after every apt operation. Simple, self-healing, doesn't block updates. Downside: runs on every apt invocation (cheap no-op when grub wasn't touched).
- **dpkg trigger**: Fire only when `grub-efi-amd64-signed` is configured. More precise but more complex to set up from a shell script installer.

### Verified findings (2026-03-30)

- **Confirmed: postinst uses `grub-install`** (compiled ELF binary), not dpkg file extraction.
- Postinst calls `grub-install --target=x86_64-efi` only if `/boot/grub/x86_64-efi/core.efi` exists (always true on an installed system).
- `grub-install` copies `/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed` → `/boot/efi/EFI/ubuntu/grubx64.efi`.
- `grub-efi-amd64-signed` has no dpkg triggers file, ruling out a simple dpkg trigger without extra infrastructure.
- **Decision: APT post-invoke hook** is the chosen approach.

### TODO

- Implement the APT post-invoke hook in the `install` script:
  write `/etc/apt/apt.conf.d/99-uki-restore` containing
  `DPkg::Post-Invoke { "cp /boot/efi/EFI/ubuntu/uki.efi /boot/efi/EFI/ubuntu/grubx64.efi || true"; };`
