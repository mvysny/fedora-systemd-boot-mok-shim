# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Documentation project providing a guide for securing Ubuntu boot using ukify and Unified Kernel Images (UKI), eliminating the Evil Maid attack vulnerability by replacing GRUB with a signed UKI. Also provides an installation script which installs necessary bits and assists the user to change BIOS settings accordingly.

## Key Concepts

- **Evil Maid attack**: GRUB doesn't verify initrd, allowing tampering with an unattended machine
- **UKI (Unified Kernel Image)**: Bundles kernel + initrd + command line into a single signed PE binary
- **MOK (Machine Owner Key)**: User-managed key enrolled in shim for signing the UKI
- **Boot chain**: UEFI firmware → shim → systemd-boot (as grubx64.efi) → UKI (replaces GRUB)
- **Target**: Ubuntu 26.04+ with dracut and ukify

## Instructions

* Whenever you need to install a deb/apt/dpkg package to test it out or figure how it works, **always** do that
  in docker ubuntu:26.04

## Solution

Complete solution is described in the `SOLUTION.md` file. The verification script spec is in [SOLUTION_VERIFY.md](SOLUTION_VERIFY.md).

See [DECISIONS.md](DECISIONS.md) for all decisions that were made, and what lead to those decisions.

See [NOTES.md](NOTES.md) for research findings, verified platform behaviors, and edge-case observations that informed those decisions.

See the [`ideas/`](ideas/) folder for future improvement ideas that are out of scope for the
initial implementation — **one markdown file per idea**, no index file. To learn the open
ideas, `ls ideas/`; the filenames are self-describing. When an idea is implemented, **delete
its file** and promote the durable nuggets (verified behaviors, gotchas, rationale) into the
authoritative docs — `SOLUTION.md`, `NOTES.md`, `DECISIONS.md`, or the README as appropriate.

If an idea's supporting research outgrows its file, move the research into a **same-stem sidecar
folder** — `ideas/<name>.md` stays at the top level and stays sharp, `ideas/<name>/` holds one
file per research topic. Split only once the file is genuinely hard to read; one file remains the
default. Worked example: `ideas/tpm2-auto-unlock.md` + `ideas/tpm2-auto-unlock/`.

**An idea and its sidecar are one unit.** They are created, read, graduated and deleted
together. So verified platform behaviour should not live in the sidecar — that belongs in
`NOTES.md`, which outlives the idea — and when graduating, read the sidecar files as well as
the idea file and promote their durable nuggets the same way. Deleting a folder is a quieter
way to lose a finding than deleting a file you just read.

See [TESTING.md](TESTING.md) on how to test this project.

## Files created based on the solution

A shell script is provided, which executes the steps outlined in `SOLUTION.md`: the `install` script.

A `verify` script checks whether the setup is correct, as specified in `SOLUTION_VERIFY.md`.

Also, an user-facing `README.md` is provided, which educates the user on how the solution works, on the key concepts, on key steps, and on how to run the `install` script.

## Source of truth

When docs and code disagree, fix the code to match the spec unless the user says otherwise:

- `SOLUTION.md` is the spec for the `install` script — `install` must match it.
- `SOLUTION_VERIFY.md` is the spec for the `verify` script — `verify` must match it.
- `README.md` is user-facing. If it disagrees with `SOLUTION.md`, trust `SOLUTION.md` and update the README.
- `DECISIONS.md` and `NOTES.md` are rationale and research. They explain *why* a choice was made, but are not authoritative for *what* the code does today — a stale decision entry does not override the current spec.
- The `ideas/` folder is aspirational (one file per idea, plus an optional same-stem sidecar folder for that idea's research). Nothing in `install`, `verify`, or the tests should depend on it.

If two specs conflict with each other (e.g. `SOLUTION.md` and `SOLUTION_VERIFY.md` disagree on a file path or behavior), stop and ask the user — that is a bug in the specs, not something to resolve silently in code.

