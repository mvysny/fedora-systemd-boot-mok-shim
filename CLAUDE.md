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

A shell script will be created, which provides the following steps:

0. The script checks that it's running on Ubuntu, and dracut is installed.
1. Assists the user to create the MOK key, enroll it using mokutil and tells the user to reboot, explaining what happens during the reboot. The script terminates, to allow the user to reboot manually. Skip this step if the MOK key exists.
2. Installs all necessary packages to enable the UKI installing pipeline: systemd-stub, sbsigntool
3. Configures the entire UKI pipeline: puts all scripts and config files into place. TODO list all files that must be created.
4. TODO we need to prevent grub upgrades to overwrite `grubx64.efi` - what's the best way?
