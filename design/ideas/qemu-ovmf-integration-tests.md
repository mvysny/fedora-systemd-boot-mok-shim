# QEMU + OVMF integration tests

**Status**: undecided. The testbed (`design/testbed.md`) builds Secure Boot VMs, deploys this
checkout and drives MokManager; what is left is a boot test that asserts its own result.

**Problem**: BATS + bats-mock covers the scripts' logic in a container (`D_container_tests`).
What it cannot reach is tried by hand on a testbed VM: a signature shim accepts, a UKI that
boots, systemd-boot listing the UKIs, the dnf hook after a real transaction, `efibootmgr` on real
firmware. Each needs someone to run it and read the result.

**Idea**: scenarios on top of `testbed/vm`, each starting from a snapshot and ending in a pass or
fail:

- `deploy`, then `verify` exits 0 and `bootctl status` reports systemd-boot from `grubx64.efi`
  and a UKI booted with Secure Boot on.
- A `grub2-efi-x64` downgrade, then `grubx64.efi` is signed systemd-boot again and the next boot
  comes up through it.
- A kernel install and removal: a UKI appears and goes, and the new kernel boots.

**Open questions**: run time — `create --workstation` takes about 20 minutes, so scenarios would
start from a cached `deployed` snapshot; whether a CI runner offers `/dev/kvm`; MokManager by
keystrokes, as `deploy` does, or a key pre-enrolled with `virt-fw-vars --add-mok`, faster but
skipping the enrollment path.

**Deferred because**: BATS catches the logic regressions that dominate, and a change that touches
the boot chain is tried by hand on the testbed.
