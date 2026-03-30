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

## ESP not mounted during apt (chroot, live recovery)

**Finding**: the APT post-invoke hook (`zz-update-grubx64-efi`) has no `|| true`. If the
ESP is not mounted when apt runs (e.g. inside a chroot or live recovery session), the hook
fails and apt aborts.

**Decision**: this is correct behavior. A silent skip would leave `grubx64.efi` as the GRUB
binary with no indication — resulting in an unbootable system on next reboot. Aborting apt
loudly is the safer failure mode. The user is responsible for ensuring the ESP is mounted
before running apt in a recovery context.

This is consistent with the fail-fast general principle in DECISIONS.md.
