# Testbed — throwaway Secure Boot Fedora VMs

The BATS suite stops where real firmware starts (`D_container_tests`). Whether shim accepts a
signature, MokManager enrolls a key, a UKI boots, or dnf and GNOME Software run the hook is tried
on a testbed VM: `testbed/vm` builds one, snapshots it, deploys this checkout into it and drives
MokManager. Its header lists the commands; this file is what the VMs are and how to use them.

## Host setup, once

On the development VM, with nested virtualization on (`/dev/kvm` usable):

```bash
sudo dnf install virt-install libvirt-daemon-kvm qemu-kvm edk2-ovmf swtpm passt \
  dosfstools mtools xorriso ImageMagick gnupg2 fedora-gpg-keys git curl
```

Nothing else runs as root: the VMs live in libvirt's user session (`qemu:///session`), whose
daemon starts on demand. The development VM has 7.5 GB of RAM: run one 4 GiB testbed VM at a time.

## What a VM is

- **Firmware**: q35, OVMF with Secure Boot on and Microsoft's keys enrolled, as on a PC; SMM; an
  emulated TPM 2.0 (swtpm). NVRAM is a qcow2 file of libvirt's,
  `~/.config/libvirt/qemu/nvram/<name>_VARS.qcow2`.
- **Disk**: the Fedora Cloud Base Generic image, its CHECKSUM verified with the Fedora key from
  `fedora-gpg-keys`, rebuilt without root: the Cloud image's 100 MiB ESP becomes 600 MiB,
  Anaconda's size, because `install` refuses an ESP under 500 MiB (`D_esp_size_check`). The ESP's
  FAT volume ID and every partition's GPT UUID are kept, so `fstab` and GRUB's search still match.
- **First boot**: a `cidata` seed ISO stays attached as a CD-ROM — user `fedora` with
  passwordless sudo and the testbed's ssh key. Shim's fallback creates the "Fedora" boot entry
  and resets the machine before Linux starts (`R_shim_fallback`); virt-install's own
  `--cloud-init` detaches its seed at that reset, so cloud-init never ran.
- **`--workstation`**: `@workstation-product-environment`, the graphical target, GDM autologin as
  `fedora`, no `gnome-initial-setup`, and `rhgb quiet` on the command line as Anaconda's
  Workstation has it. Even so, Plymouth can hand VT 1 back as it quits, after the autologin
  session took VT 2; GDM then puts its greeter there, over the session, and clicks no longer reach
  the session — a race cold boots tend to lose, and every boot without `rhgb quiet`. `start` and
  `reboot` therefore bring the session back with `loginctl activate`. Without `--workstation` the
  VM is headless, enough for dnf and boot tests.
- **Network**: passt user networking, one host port per VM forwarded to its ssh, from 2230 up.
- **Files**: `~/vms/<name>/` holds `disk.qcow2`, `port`, `password` (the console login),
  `create.log`, `mok-password`, `serial.log`, the seed and `snapshots/`; `~/vms/images/` caches
  the Cloud image; `~/vms/id_ed25519` is the ssh key. `TESTBED_DIR` moves all of it.

**Not an Anaconda install** (`R_anaconda_layout`): no LUKS; `/boot` is a subvolume of the btrfs
root rather than its own ext4; the command line is the Cloud image's, with `console=ttyS0` last;
on a headless VM its `/etc/kernel/cmdline` has a double space after `rootflags=subvol=root`,
which `install` does not count as a difference (`D_config_ownership`; `--workstation`'s `grubby`
rewrites the file with single spaces); and cloud-init stays installed. A test of the LUKS prompt
or a separate unencrypted `/boot` needs a kickstart install instead: a kickstart on an ISO
labelled `OEMDRV` beside the Everything netinst ISO, which Anaconda reads with no boot argument;
`autopart --type=btrfs --encrypted --passphrase=…` for LUKS. It is not scripted.

## Trying a change

```bash
testbed/vm create tb --workstation   # once: ~8 min with the desktop; ends with snapshot "fresh"
testbed/vm deploy tb                 # the working tree in, install, MokManager, install, verify
testbed/vm ssh tb 'cd fedora-systemd-boot-mok-shim && sudo ./verify'
testbed/vm revert tb deployed        # back to just after deploy, or "fresh" before it
testbed/vm start tb
```

- `deploy` copies the working tree — uncommitted and untracked files included, ignored ones not —
  to `~/fedora-systemd-boot-mok-shim` in the guest, then snapshots `deployed`. Snapshot by hand
  before any other `install`, `mokutil` or `efibootmgr` run: AGENTS.md's invariant holds here too.
- A snapshot is the shut-off VM's disk and NVRAM, copied with `cp --reflink=auto`, instant on
  btrfs. The NVRAM matters as much as the disk: MOK enrollment and boot entries live there.
- The serial log, `~/vms/<name>/serial.log`, shows the firmware (`BdsDxe: …`), shim's errors and
  the kernel console.

## MokManager by keystrokes

`enroll-mok`, which `deploy` calls between its two `install` runs, works blind:

1. It reboots the guest and takes a screenshot every half second until the screen's mean colour
   is blue (`magick … -resize 1x1`): MokManager, which boots on after 10 s without a key.
2. A key, then Down and Enter three times — *Enroll MOK*, *Continue* past the key's details,
   *Yes* — then the password, one `virsh send-key KEY_<c>` per character, Enter, and Enter on
   *Reboot*. The password is `[0-9a-f]`, so no key needs Shift.
3. After the boot it checks `mokutil --list-new` is empty; the last screen is in
   `~/vms/<name>/mokmanager.png`.

Piping the password twice into `mokutil --import` works without a terminal; `deploy` feeds it to
`install`'s first run that way. To skip MokManager, as when the test is about something else,
`virt-fw-vars --add-mok 605dab50-e046-4300-abb6-3dd810dd8b23 <cert.der>` enrolls into a shut-off
VM's NVRAM file; it was used on a raw NVRAM.

## GNOME

With `--workstation`, the screen is read with `testbed/vm screenshot` and clicked with
`testbed/vm click` at a screenshot's pixel coordinates; `virsh -c qemu:///session send-key` types.

- Start an app in the running session over ssh, in the background so ssh returns:
  `testbed/vm ssh tb 'WAYLAND_DISPLAY=wayland-0 nohup gnome-software --mode=updates >/dev/null 2>&1 &'`,
  or `--search=<app>`.
- The session starts in the Activities overview, where a click on a window only leaves the
  overview: click again.
- `fedora` is in `wheel`, so GNOME Software installs and updates without a polkit prompt.
- GNOME Software stages offline updates in the background; a `dnf` run on the command line
  invalidates them (`R_dnf_actions_plugin`).
