# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Documentation project providing a guide for securing Ubuntu boot using ukify and Unified Kernel Images (UKI), eliminating the Evil Maid attack vulnerability by replacing GRUB with a signed UKI. Also provides an installation script which installs necessary bits and assists the user to change BIOS settings accordingly.

## Key Concepts

- **Evil Maid attack**: GRUB doesn't verify initrd, allowing tampering with an unattended machine
- **UKI (Unified Kernel Image)**: Bundles kernel + initrd + command line into a single signed PE binary
- **MOK (Machine Owner Key)**: User-managed key enrolled in shim for signing the UKI
- **Boot chain**: UEFI firmware → shim → systemd-boot (as grubx64.efi) → UKI (replaces GRUB)
- **Target**: Ubuntu 25.10+ with dracut and ukify

## Instructions

* Whenever you need to install a deb/apt/dpkg package to test it out or figure how it works, **always** do that
  in docker ubuntu:25.10

## Solution

Complete solution is described in the `SOLUTION.md` file. The verification script spec is in [SOLUTION_VERIFY.md](SOLUTION_VERIFY.md).

See [DECISIONS.md](DECISIONS.md) for all decisions that were made, and what lead to those decisions.

See [NOTES.md](NOTES.md) for research findings, verified platform behaviors, and edge-case observations that informed those decisions.

See [IDEAS.md](IDEAS.md) for future improvement ideas that are out of scope for the initial implementation.

See [TESTING.md](TESTING.md) on how to test this project.

## Files created based on the solution

A shell script is provided, which executes the steps outlined in `SOLUTION.md`: the `install` script.

A `verify` script checks whether the setup is correct, as specified in `SOLUTION_VERIFY.md`.

Also, an user-facing `README.md` is provided, which educates the user on how the solution works, on the key concepts, on key steps, and on how to run the `install` script.

