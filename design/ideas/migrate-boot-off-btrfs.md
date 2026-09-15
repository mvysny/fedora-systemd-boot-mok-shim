# Migrate `/boot` off btrfs (to ext4) ahead of Ubuntu 26.10

**Status**: brainstorm. The Ubuntu 26.10 change that motivates this is still a
*proposal* (as of mid-2026), and the enforcement/warning mechanics are not yet
finalized. Revisit once 26.10 ships and the behavior is confirmed.

**Guiding principle — wait for Ubuntu, then reuse their mechanism.** We will only
adopt options **recommended or shipped by Ubuntu itself**. Rationale: this project's
whole value is riding inside Ubuntu's signed boot chain (shim → `grubx64.efi` slot →
MOK). Inventing our own migration/workaround means owning a hack that must be
re-verified against every grub/shim/systemd-boot update — a second treadmill on top
of the APT hook. Whatever Canonical blesses will keep working as they move and will
match what the rest of the toolchain expects. So: sit back, let them figure out the
migration story, then follow it. The ext4 procedure below is a *reference sketch* of
the likely shape — **not** the authority; defer to Ubuntu's documented steps when
they exist.

## Background: what 26.10 changes

To shrink the Secure Boot attack surface, Canonical proposes stripping filesystem
parsers out of the **signed GRUB EFI binary**: `/boot` on btrfs, ZFS, XFS and HFS+
would no longer be readable by signed GRUB, along with LVM, LUKS, non-RAID1 md, and
the JPEG/PNG image parsers. Only ext4, FAT, iso9660 and squashfs remain for `/boot`.

This is a GRUB-binary change only. The **kernel keeps full btrfs support** — btrfs
for root or data is unaffected; you simply can't use btrfs for `/boot` under signed
GRUB. Systems that do would be **blocked from upgrading to 26.10** by the standard
release-upgrader and kept on 26.04 LTS.

## Why our boot chain is unaffected

We never run the signed GRUB binary:

- Shim loads `EFI/ubuntu/grubx64.efi`, which we overwrite with MOK-signed
  **systemd-boot** (`architecture.md`), restored after every apt run by the
  `DPkg::Post-Invoke` hook.
- systemd-boot reads UKIs from the **ESP** (`EFI/Linux/`, FAT32) — never from `/boot`.
- The kernel, initrd and cmdline are baked *inside* the UKI. **Nothing in the boot
  chain reads `/boot` at boot time.** `/boot` is touched only offline, at UKI-build
  time (enumerating `/boot/vmlinuz-*`).

So a machine with btrfs `/boot` keeps booting fine after upgrading to 26.10. The
GRUB btrfs-module removal is irrelevant to a chain that doesn't use GRUB.

## Why warnings / friction may still appear

We cannot remove GRUB: `grub-efi-amd64-signed` is an Essential dependency of
`shim-signed`, so apt refuses to purge it (see `README.md`). The grub packaging
therefore stays live and can rub against the new restrictions in two places:

1. **The release-upgrade gate (the bigger risk).** The upgrader almost certainly
   inspects the actual filesystem of `/boot` — it has no easy way to know we swapped
   `grubx64.efi` for systemd-boot. So our machine looks exactly like a "btrfs /boot"
   system it is meant to block. A **false positive**: we don't need GRUB's btrfs
   support, but the gate is GRUB-shaped and we're stuck with GRUB installed.

2. **`grub-install` / `grub-probe` noise on apt upgrades.** On 26.10, the
   `grub-efi-amd64-signed` postinst still runs `grub-install`, which probes `/boot`.
   A signed GRUB that no longer understands btrfs may warn or exit non-zero when it
   probes a btrfs `/boot`, surfacing on **every apt run that upgrades grub**. Our
   hook re-installs systemd-boot afterward so boot stays correct, but the noise (and
   a possible apt-reported postinst error) is real.

## Recommended mitigation: move `/boot` to ext4

Since our setup never reads `/boot` at boot, its filesystem type is purely cosmetic
to us — `/boot` is just a build-time staging area holding the distro's
`vmlinuz-*` / `initrd.img-*` that `kernel-install` turns into UKIs on the ESP.
Reformatting it ext4 costs us nothing and sidesteps **both** friction points above.

### Migration procedure (separate `/boot` partition)

This assumes `/boot` is its **own partition** (the clean, scriptable case). Confirm
first — `findmnt -no SOURCE,FSTYPE /boot`. If the SOURCE shows a subvolume path like
`/dev/…[/@boot]`, `/boot` is a btrfs *subvolume of root*, not a separate partition —
see the caveat below; the steps here do **not** apply.

Do this from a **live USB / recovery environment** for safety, or live from the
running system (nothing uses `/boot` at runtime — the current kernel is already in
RAM). Either way, take a backup first.

```bash
# 0. Sanity: confirm our setup is active, so reformatting /boot is safe.
#    grubx64.efi must be systemd-boot, and a UKI must exist on the ESP.
grep -qa systemd-boot /boot/efi/EFI/ubuntu/grubx64.efi && echo "grubx64.efi = systemd-boot: OK"
ls /boot/efi/EFI/Linux/*.efi        # at least one UKI present

# 1. Capture the /boot device and its current fstab UUID BEFORE unmounting.
BOOT_DEV=$(findmnt -no SOURCE /boot); echo "$BOOT_DEV"
OLD_UUID=$(blkid -s UUID -o value "$BOOT_DEV"); echo "old UUID: $OLD_UUID"

# 2. Unmount the ESP first (it is mounted *under* /boot at /boot/efi),
#    then back up /boot's contents somewhere OFF /boot (excludes the now-empty
#    /boot/efi mountpoint automatically).
sudo umount /boot/efi
sudo mkdir -p /root/boot-backup
sudo cp -a /boot/. /root/boot-backup/

# 3. Unmount /boot and reformat it ext4 (preserve the label if it had one).
sudo umount /boot
sudo mkfs.ext4 -L boot "$BOOT_DEV"
NEW_UUID=$(blkid -s UUID -o value "$BOOT_DEV"); echo "new UUID: $NEW_UUID"

# 4. Point fstab at the new filesystem: swap the UUID and set fstype ext4.
#    (Review /etc/fstab afterwards — drop any btrfs-specific options like subvol=.)
sudo sed -i "s/UUID=$OLD_UUID/UUID=$NEW_UUID/; /UUID=$NEW_UUID/s/\bbtrfs\b/ext4/" /etc/fstab
sudo systemctl daemon-reload   # re-read fstab on a running system

# 5. Remount and restore, then remount the ESP.
sudo mount /boot
sudo cp -a /root/boot-backup/. /boot/
sudo mount /boot/efi

# 6. Verify and rebuild UKIs (ESP wasn't touched, so boot is already fine —
#    this just re-proves the pipeline end to end).
findmnt /boot                      # FSTYPE should now read ext4
sudo ./rebuild-ukis                # regenerate UKIs from the restored /boot kernels
./verify                           # project verifier
```

Reboot to confirm. Once the reboot succeeds, `sudo rm -rf /root/boot-backup`.

**Why exclude `/boot/efi` in step 2**: the ESP (~100 MB per UKI) lives there and is a
different filesystem we must not copy into the backup. Unmounting it first leaves an
empty mountpoint, so `cp -a /boot/.` skips it cleanly.

### Caveat: `/boot` as a btrfs subvolume of root

If `/boot` is a *directory/subvolume on the root btrfs filesystem* (common on btrfs
installs) rather than a separate partition, there is no partition to reformat in
place. Migration then means carving out a new small partition for `/boot` — shrink
the btrfs root, create a ~1 GB ext4 partition, copy `/boot` onto it, add an fstab
entry, and (if root is LUKS) decide whether the new `/boot` sits inside or outside
the encrypted container. That is a genuine repartitioning exercise and is out of
scope for this sketch; do it from a live USB with a full backup.

## Packaging: a standalone `migrate-boot-to-ext4` script (fallback)

Canonical will most likely ship its own guided migration — the release-upgrader
can't reasonably hard-block a whole class of btrfs-`/boot` users with no remedy. So
the plan is:

1. **Wait and see.** If 26.10 (or the upgrader) offers a `/boot` migration tool,
   just point users at it — nothing to build.
2. **If it doesn't, promote the procedure above into a standalone script**, e.g.
   `migrate-boot-to-ext4`, living alongside `verify` and `rebuild-ukis` (hyphenated
   to match those siblings). It would automate the separate-partition steps with
   strong guards.

Hard requirements for such a script (reformatting `/boot` is destructive):

- **Refuse the subvolume case.** Detect `/boot` = btrfs subvolume of root via
  `findmnt` and *abort with instructions* rather than attempt repartitioning — only
  the separate-partition path is safe to automate.
- **Verify our setup is active first** (`grubx64.efi` is systemd-boot, a UKI exists
  on the ESP) so we never reformat `/boot` on a system that still boots through GRUB.
- Back up before `mkfs`, capture old/new UUIDs, patch fstab, restore, then
  `rebuild-ukis` + `verify`; ideally idempotent / re-runnable.

## Open questions / to research

Load-bearing unknowns behind this idea — resolve before building anything:

1. **How does the release-upgrader actually detect the block?** The "it inspects
   the filesystem of `/boot`" claim above is inference, not confirmed. It might key
   off grub config, grub's probe, or package state instead — and *which* it is
   decides whether migrating `/boot` even clears the gate. Check the
   `ubuntu-release-upgrader` / `DistUpgrade` quirks source once 26.10 exists.

2. **Does the 26.10 grub postinst merely warn, or hard-fail, on a btrfs `/boot`?**
   This forks the whole severity: cosmetic noise vs. `apt` breaking on every upgrade
   (a real defect, not quality-of-life). Testable now in `docker ubuntu` (per
   `CLAUDE.md`): run the new grub packaging against a btrfs `/boot` and observe
   `grub-install` / postinst exit status.

3. **~~Alternative: tame grub's postinst (`dpkg-divert` etc.)~~ — parked.** This is
   exactly the kind of self-invented hack the guiding principle rules out: it would
   fight the maintainer scripts and need re-verifying against every grub update. Do
   **not** pursue unless Ubuntu itself endorses such a workaround.

4. **Ordering: migrate *before* the release upgrade.** If the gate blocks the
   upgrade itself, `/boot` must be ext4 while still on 26.04, then upgrade — not
   after. Confirm and document the sequence.

5. **fstab-edit robustness (for the script).** The `sed` sketch above assumes a
   single `UUID=`-form `/boot` line; it silently misses `LABEL=` / `PARTUUID=` /
   `/dev/…` entries. The real script must parse the existing entry, not string-swap.

## Deferred because

The 26.10 GRUB change is not finalized, and even if it lands, our machines keep
booting regardless of `/boot`'s filesystem. The migration is a *quality-of-life*
fix (silence upgrade-gate false positives and grub-probe noise), not a
correctness fix — worth doing only once 26.10's actual behavior is confirmed.

## Sources

- [Streamlining secure boot for 26.10 — Ubuntu Community Hub](https://discourse.ubuntu.com/t/streamlining-secure-boot-for-26-10/79069)
- [Ubuntu 26.10 could drop btrfs, ZFS and LUKS support from GRUB — OMG! Ubuntu](https://www.omgubuntu.co.uk/2026/03/ubuntu-grub-secure-boot-luks-changes)
- [Ubuntu's GRUBby plans — LWN.net](https://lwn.net/Articles/1065420/)
- [Ubuntu 26.10 Looks To Strip Its GRUB Bootloader To The Bare Minimum — Phoronix](https://www.phoronix.com/news/Ubuntu-26.10-Lighter-GRUB)
