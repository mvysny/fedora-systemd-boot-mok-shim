# Ubuntu Secured Boot with systemd-stub and UKI kernel

This project features a bash script which sets up Ubuntu to:

* Use dracut and systemd-stub to create an UKI kernel
* Sign the UKI kernel with your MOK key
* Replaces `grubx64.efi` with the UKI kernel

## Motivation

### The Evil Maid attack on GRUB

On a standard Ubuntu Secure Boot setup, the boot chain works as follows:

1. **UEFI firmware** verifies and loads `shimx64.efi` (signed by Microsoft's UEFI third-party CA)
2. **shim** verifies and loads `grubx64.efi` (signed by either Canonical's key or your enrolled MOK key)
3. **GRUB** loads the kernel and initrd from the `/boot` partition

The vulnerability lies in step 3. While GRUB itself is verified by shim, **GRUB does not verify the initrd it loads**. The kernel image is verified (since GRUB checks its signature), but the initrd — which contains the early userspace, including scripts that run as root before the real system starts — is loaded without any cryptographic verification.

This opens the door to an **Evil Maid attack**: an attacker with brief physical access to the machine can modify the initrd on the unencrypted `/boot` partition to inject malicious code (e.g. a keylogger that captures your disk encryption passphrase). On the next boot, shim verifies GRUB, GRUB verifies the kernel, but the tampered initrd is loaded without question. The malicious code runs as root during early boot, before any OS-level protections are active.

### How UKI solves this

A **Unified Kernel Image (UKI)** bundles the kernel, initrd, kernel command line, and other boot resources into a single PE binary. This binary is then signed as a whole with your MOK key. The boot chain becomes:

1. **UEFI firmware** verifies and loads `shimx64.efi`
2. **shim** verifies and loads the UKI (installed as `grubx64.efi`, signed by your MOK key)
3. **systemd-stub** (embedded in the UKI) unpacks and boots the kernel with its bundled initrd

Since the entire UKI — including the initrd — is a single signed binary, shim verifies all of it before execution. An attacker can no longer tamper with the initrd without invalidating the signature, which shim will reject. GRUB is removed from the chain entirely, eliminating its verification gap.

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


