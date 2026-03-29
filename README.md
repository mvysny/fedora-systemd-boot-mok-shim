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

### What is a MOK key?

A **Machine Owner Key (MOK)** is an X.509 keypair that you generate and enroll into shim's trust database. Shim checks MOK keys in addition to the keys embedded in the UEFI firmware (PK, KEK, db). Once enrolled, your MOK key can be used to sign EFI binaries — such as UKI kernels — that shim will accept during boot.

### Why MOK instead of PK/KEK/db keys?

The UEFI firmware's own key hierarchy (PK, KEK, db) is the "official" Secure Boot trust chain. You *could* enroll your own signing key there, but this carries serious risks:

* **Bricking risk** — a mistake when writing PK or KEK can render the machine unbootable, and recovery may require a firmware reflash or motherboard replacement.
* **Vendor key conflicts** — replacing or modifying db keys can break UEFI firmware updates, option ROMs, and other vendor-signed components that depend on the factory key set.
* **Complex tooling** — managing PK/KEK/db requires `efi-updatevar` or similar low-level tools with no room for error.

MOK avoids all of this. It lives in a separate NVRAM variable managed by shim, not by the firmware. Enrolling or removing a MOK key cannot affect the firmware's own key database, so there is no risk of bricking. The worst case is a key you need to re-enroll after a mistake.

### Generating the key

Create a directory for your MOK key and restrict access to root:

```bash
sudo mkdir -p /etc/mok
sudo chmod 700 /etc/mok
```

Generate a self-signed X.509 keypair (valid for 10 years):

```bash
sudo openssl req -new -x509 \
  -newkey rsa:2048 -keyout /etc/mok/MOK.key \
  -out /etc/mok/MOK.cer \
  -nodes -days 3650 \
  -subj "/CN=$(hostname) Machine Owner Key/"
```

Also create a DER-encoded copy of the certificate, which `mokutil` requires:

```bash
sudo openssl x509 -in /etc/mok/MOK.cer -outform DER -out /etc/mok/MOK.der
```

Lock down the private key:

```bash
sudo chmod 600 /etc/mok/MOK.key
```

### Enrolling the key

Request enrollment using `mokutil`:

```bash
sudo mokutil --import /etc/mok/MOK.der
```

You will be prompted to create a one-time password. Remember it — you'll need it on the next reboot.

Reboot the machine. Shim will detect the pending enrollment request and launch **MokManager** (a blue screen interface) before the OS boots. Follow the prompts:

1. Select **Enroll MOK**
2. Select **Continue**
3. Enter the one-time password you chose above
4. Confirm and reboot

### Verifying enrollment

After rebooting into the OS, verify that your MOK key is enrolled:

```bash
mokutil --list-enrolled
```

Look for the certificate with the CN you used (e.g. `<hostname> Machine Owner Key`). If it appears in the list, enrollment was successful and shim will now trust binaries signed with this key.
