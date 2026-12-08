# Fedora fork: what is left

**Status**: the fork is done (`D_fedora_only`): code ported 2026-12-07/08, and the first real
run booted the chain with `verify` passing (`R_shim_security2`). Left: the items below.
Research entries still carried over from Ubuntu open with an **Ubuntu-sourced** line in
`design/research.md` naming what to redo; the ones the VM hook tests cover are
`design/ideas/dnf-hook-vm-tests.md`'s.

**Problem**: two loose ends of the fork: fixes the Ubuntu repo needs back, and Fedora changes
that could make parts of this project unnecessary. The akmods key is `akmods-mok.md`.

## Port back to the Ubuntu repo

- Its README's "a tampered ESP is inert" and its Evil Maid promise are wrong the same way this
  repo's were: restate them as `D_evil_maid_scope` did, from `R_shim_trust_sources`. Ways to
  close the gap: `design/ideas/replacement-chain.md`. Filed as
  [ubuntu-systemd-boot-mok-shim#1](https://github.com/mvysny/ubuntu-systemd-boot-mok-shim/issues/1),
  2026-12-08.
- Kernel enumeration from `/usr/lib/modules/*/vmlinuz` (`D_kernels_from_modules`): before
  cherry-picking, check that Ubuntu's kernel packages ship `/usr/lib/modules/<ver>/vmlinuz` at
  all.

## Fedora upstream direction (watch)

The README's *Will Fedora make this unnecessary?* gives users the short version; update it when
anything below changes status.

- [Workstation encryption plan](https://discussion.fedoraproject.org/t/future-of-encryption-in-fedora-desktop-variants/80397):
  [ticket 136](https://forge.fedoraproject.org/workstation/tickets/issues/136), last update
  October 2025 (btrfs fscrypt being upstreamed); no Change proposal yet.
- [OfficiallySignedSystemdBoot](https://fedoraproject.org/wiki/Changes/OfficiallySignedSystemdBoot):
  proposed for F46, not approved. If it ships, the "sign systemd-boot and keep it at
  `grubx64.efi`" part can go; the MOK for locally built UKIs stays, and so do the distro-key gap
  and `verify`. Keep that part removable cleanly.
- [BootLoaderUpdatesPhase1](https://fedoraproject.org/wiki/Changes/BootLoaderUpdatesPhase1),
  accepted for F44: moves GRUB and shim to `/usr` with the ESP copy step "not yet defined" (bash
  script, a kernel-install verb, or bootupd). F45 still copies in `%posttrans`
  (`R_grub2_efi_scriptlet`). Re-check every release: the dnf hook relies on the copy finishing
  inside the RPM transaction (`D_dnf_hook`).
- [GRUB for Confidential Computing](https://discussion.fedoraproject.org/t/f45-change-proposal-grub-efi-for-confidential-computing-self-contained/193574)
  (F45) and [Unified Kernel Support Phase 2](https://www.fedoraproject.org/wiki/Changes/Unified_Kernel_Support_Phase_2):
  Fedora-signed UKIs for cloud and confidential VMs, not for a locally built initramfs.
  Unchecked; see `design/ideas/fedora-signed-ukis.md`, which also covers their signed add-ons on
  our own UKIs. Per [LWN](https://lwn.net/Articles/1086117/), FESCo leaned toward systemd-boot
  instead of the slim GRUB.
