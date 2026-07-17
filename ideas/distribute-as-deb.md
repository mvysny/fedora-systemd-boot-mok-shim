# Distribute as a .deb package

**Verdict: no — not worth it, and the one tempting variant that would add value
(work-in-postinst) is actively dangerous. Leaning to ship nothing as a deb.**

## Why a deb fits this project badly

A `.deb` is good at exactly what this project is *not*:

| deb's sweet spot                     | this project                                          |
| ------------------------------------ | ----------------------------------------------------- |
| Non-interactive, unattended install  | Interactive: MokManager screen, UEFI password, BIOS   |
| Idempotent declarative file placement| Imperative, stateful **two-run + reboot** ritual      |
| postinst finishes → done             | "Done" is 3 manual BIOS steps later, post-reboot      |
| Ships software that then runs        | Ships a *procedure a human performs once*             |

The actual work **cannot happen in a maintainer script**: MOK enrollment needs a
reboot into MokManager; the BIOS steps need a human at the firmware screen. A
non-interactive `postinst` can do neither.

## Two flavours

- **(A) Thin deb** — ship `install`/`verify`/`rebuild-ukis` into `/usr/bin`, declare
  `Depends:` (systemd-ukify, sbsigntool, systemd-boot-efi, systemd-boot-tools,
  systemd-boot, dracut, mokutil). `postinst` touches nothing; the user still runs
  `sudo secure-boot-uki-install` by hand. Safe, but thin.
- **(B) Fat deb** — `postinst` does the reconfiguration. **Never.** Boot-chain surgery
  on package install; a failing `postinst` leaves dpkg half-configured and apt broken
  system-wide; and it *still* can't complete the reboot-gated / BIOS parts.

## Why even (A) is a weak trade

- The deb can't encapsulate the value (the reboot-gated, interactive, BIOS work), so it
  is *only* a file-copier + dep-declarer — a thin win over the existing `git clone` +
  one idempotent command.
- A real benefit needs a **PPA / apt repo + GPG signing + per-release upkeep**. A bare
  hand-downloaded `.deb` is no easier than downloading the script — and you lose the
  chance to read what you're about to run.
- **Uninstall is a trap it only looks like it solves.** `dpkg -r` removes *files*
  cleanly, but reverting the boot chain / restoring GRUB / un-enrolling MOK / undoing
  fstab+apt-hook+efibootmgr changes **cannot run safely in `prerm`** (same
  reboot/interactivity problem). The deb would give a false "clean removal." Keep
  [[uninstall-script]] as a *script*, not a prerm.
- The `99-uki-restore` apt hook and signed-binary copies bake in `$ESP` discovered at
  runtime — they **can't** be static conffiles, so a deb would generate them in
  postinst anyway, i.e. run the script.
- **Ethos conflict.** Guiding principle is *wait for Ubuntu* — this is a temporary
  bridge until Ubuntu ships signed systemd-boot/UKI natively. A deb signals permanence
  and invites a maintenance treadmill, nudging against "delete this when Ubuntu catches
  up."

## The convention it would break (researched, confirmed)

Every bootloader deb honours *install-and-done* — and does so **more** strongly than
"plugs into infra": each does its boot-chain surgery **in `postinst`**, non-interactively.

- **grub-efi-amd64**: `postinst` runs `grub-install` → ESP + NVRAM.
- **systemd-boot** (Debian Trixie): `postinst`/`prerm` install the EFI binaries to the
  ESP and add the EFI boot entry, *shim-aware* (uses `shim-signed` +
  `systemd-boot-efi-*-signed` when GRUB is absent); removal reverses it cleanly.
- **rEFInd**: `postinst` runs `refind-install`, which registers with EFI and even
  detects Secure Boot and configures shim launch.

**Why they can do in postinst exactly what our (B) must never do:** they sign with keys
the firmware **already trusts** (shim + vendor-signed binaries). No new key → no
enrollment, no MokManager, no reboot, no human. Our reason to exist is a **user-generated
MOK**, which *must* be enrolled interactively across a reboot, plus BIOS hardening a human
does at the firmware screen. That step is **intrinsically un-packageable** — not a
limitation of our deb, but inherent to owning your own key. So our deb "does nothing"
because the one thing that matters (MOK enrollment) is the one thing no deb can do.

**Precedent for "ship files, then run a config command"** *does* exist — `ufw` →
`ufw enable`, `certbot` → `certbot`, `git-lfs` → `git lfs install`, `etckeeper init`. But
those ship a **reusable, recurring tool** whose follow-up command is part of ongoing use.
Our `install` runs **once** and is then inert (only the passive `rebuild-ukis` + apt hook
persist). So a thin (A) deb wouldn't join the *bootloader* family (all complete in
postinst) — it'd join the *tool* family, where it fits badly (not a recurring tool).
Telling detail: rEFInd *could* have shipped as "install then run `refind-install`" but
runs it in postinst instead — the bootloader world avoids the run-a-script-after pattern
whenever it can. We can't, but only because of MOK.

**Conclusion:** (A) adds no real value vs. the grub-deb ideal. Our deb would be the lone
"bootloader" package that installs nothing bootable and hands you a script — advertising
install-and-done while unable to deliver it. "Not a deb" is the honest option.

## Higher-leverage alternative

Fold the dependency list into the script's existing precondition checks, and write the
standalone uninstall script ([[uninstall-script]]). That delivers the "managed" feel
with none of the PPA/signing/maintenance cost.
