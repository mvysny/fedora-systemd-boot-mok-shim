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

When `grub-efi-amd64-signed` is updated via apt, its postinst calls `grub-install`, which
overwrites `/boot/efi/EFI/ubuntu/grubx64.efi` with the GRUB binary. We counter this with
an APT post-invoke hook. See [DECISIONS.md](DECISIONS.md) for full rationale.

### TODO

- Implement the APT post-invoke hook in the `install` script:
  write `/etc/apt/apt.conf.d/99-uki-restore` containing
  `DPkg::Post-Invoke { "cp /boot/efi/EFI/ubuntu/uki.efi /boot/efi/EFI/ubuntu/grubx64.efi || true"; };`
