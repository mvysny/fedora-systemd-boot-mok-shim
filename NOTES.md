# Notes

Research findings, verified behaviors, and edge-case observations that informed design
decisions but don't belong in DECISIONS.md's decision-record format or in the user-facing
README.

---

## dracut vs initramfs-tools coexistence on Ubuntu 25.10

**Finding**: `apt install dracut` (the full package) removes `initramfs-tools`. They cannot
fully coexist via the full `dracut` package; coexistence is only possible via `dracut-core`,
which is not what this project installs.

**Upgrade behavior**:
- Fresh Ubuntu 25.10 installs already ship dracut as the default — no manual step needed.
- Systems upgraded from older Ubuntu releases keep `initramfs-tools` by default. There is no
  automatic migration; users must manually install dracut, which removes `initramfs-tools`
  and immediately rebuilds the initrd.
- `initramfs-tools` remains supported (in `universe`) until Ubuntu 26.10.

**Why this step is a manual prerequisite**: installing dracut replaces the initrd generator
and requires a reboot to verify the system still boots correctly with the new initrd. This
is a potentially disruptive, one-way migration that the `install` script should not perform
unattended. The user must complete it and confirm a successful boot before running the script.

---

## shim's grubx64.efi hardcoding

**Finding**: `grubx64.efi` is the compile-time default in shim's `Make.defaults`
(`DEFAULT_LOADER=\\grub$(ARCH_SUFFIX).efi`). Ubuntu's shim package is compiled with this
default and has shipped it unchanged for years.

There is an upstream RFE — rhboot/shim#472 (filed May 2022) — requesting support for
multiple or configurable second-stage loaders. As of 2026-03-30 it has no implementation.
No concrete plans exist to rename or remove the `grubx64.efi` default.

If the default were changed, the system would either fail to boot (no binary found) or
fall through to GRUB (if a GRUB binary is present), and then fail to boot the OS. It would
be a noisy, immediately visible failure, not a silent one. Such a change would also break
every other distribution using the same convention, making it a major ecosystem-wide event
— not a quiet Ubuntu-specific change.

**Accepted risk**: we rely on `grubx64.efi` remaining the shim default. Given the absence
of any planned change and the ecosystem-wide impact of altering it, this risk is accepted.

---

## ESP not mounted during apt (chroot, live recovery)

**Finding**: the APT post-invoke hook (`zz-update-grubx64-efi`) has no `|| true`. If the
ESP is not mounted when apt runs (e.g. inside a chroot or live recovery session), the hook
fails and apt aborts.

**Decision**: this is correct behavior. A silent skip would leave `grubx64.efi` as the GRUB
binary with no indication — resulting in an unbootable system on next reboot. Aborting apt
loudly is the safer failure mode. The user is responsible for ensuring the ESP is mounted
before running apt in a recovery context.

This is consistent with the fail-fast general principle in DECISIONS.md.
