# Ubuntu Secured Boot with systemd-stub and UKI kernel

This project features a bash script which sets up Ubuntu to:

* Use dracut and systemd-stub to create an UKI kernel
* Sign the UKI kernel with your MOK key
* Replaces `grubx64.efi` with the UKI kernel

## Motivation

TODO explain why GRUB is susceptible to the Evil Maid attack, and how does the Secure Boot verification chain work:
shim boots up MOK-signed EFI called `grubx64.efi` etc etc.

## Prerequisites

* Ubuntu 25.10 or higher
* `dracut` installed: run `sudo apt install dracut` and reboot, this removes obsolete `mkinitrd` script and
  starts building kernel using `dracut`. `dracut` integrates better with `systemd-stub` which is the best way to build UKI kernels.
* BIOS protected by password, so that attacker can't defeat this secure boot setup by disabling secure boot in BIOS
* Disable booting from removable devices, to prevent attacker from booting his own Linux and enrolling his own MOK keys

## dracut + systemd-stub

TODO explain what exactly happens when a kernel is updated: how dracut hooks trigger dracut to rebuild initrd; how
systemd-stub hooks trigger systemd-stub to build UKI kernel, how to configure it to sign the UKI kernel with the mok key,
and how to configure systemd-stub to overwrite `/boot/efi/EFI/ubuntu/grubx64.efi`

## Creating a MOK key

TODO explain what MOK key is, and why it's better to use custom MOK than custom pk/KEK/db keys - lower risk of bricking the machine.

TODO write a guide to create a MOK key in `/etc/mok/`, make `/etc/mok/` readable by root only, and how to use `mokutil` to enroll the key, and how the machine reboots, asks for password and enrolls the key. Also write a guide how to verify that the MOK key is enrolled properly.


