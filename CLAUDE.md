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

### TODO

- Verify on an actual UEFI system how `grub-efi-amd64-signed` postinst writes `grubx64.efi` (confirm `grub-install` vs dpkg file extraction).
- Decide between APT post-invoke hook vs dpkg trigger.
- Implement the chosen approach in the `install` script.
