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
* `dracut` installed: run `sudo apt install dracut` and reboot, this replaces `initramfs-tools` and
  starts building kernel using `dracut`. `dracut` integrates better with `systemd-stub` which is the best way to build UKI kernels.
* BIOS protected by password, so that attacker can't defeat this secure boot setup by disabling secure boot in BIOS
* Disable booting from removable devices, to prevent attacker from booting his own Linux and enrolling his own MOK keys

## dracut + systemd-stub

### What happens when a kernel is updated

When a new kernel is installed (e.g. via `apt upgrade`), the following chain of events produces a signed UKI:

1. **dpkg triggers `kernel-install`** — the kernel package ships post-install hooks in `/etc/kernel/postinst.d/` that invoke `kernel-install add`, which is systemd's kernel lifecycle manager. `kernel-install` orchestrates the entire pipeline by running plugins from `/usr/lib/kernel/install.d/` and `/etc/kernel/install.d/`.

2. **`kernel-install` invokes dracut** — because `initrd_generator=dracut` is configured (see below), `kernel-install` calls dracut to build an initrd for the new kernel version as a temporary artifact.

3. **`kernel-install` invokes `ukify`** — because `uki_generator=ukify` is configured (see below), `kernel-install` calls `ukify` to assemble the UKI. It takes the kernel image, the initrd from the previous step, the kernel command line (from `/etc/kernel/cmdline`), and the systemd-stub EFI stub (`/usr/lib/systemd/boot/efi/linuxx64.efi.stub`), and combines them into a single PE binary — the Unified Kernel Image.

4. **`ukify` signs the UKI** — if configured (see below), `ukify` signs the assembled UKI with your MOK key using `sbsign` before it is placed on the EFI System Partition.

5. **The signed UKI is installed as `grubx64.efi`** — a post-install hook (see below) copies the signed UKI to `/boot/efi/EFI/ubuntu/grubx64.efi`. Since shim is hardcoded to load `grubx64.efi` as its next stage, it will now load your signed UKI directly — no GRUB involved.

### Configuring kernel-install

Create or edit `/etc/kernel/install.conf`:

```ini
BOOT_ROOT=/boot/efi
layout=uki
initrd_generator=dracut
uki_generator=ukify
```

This tells `kernel-install` to produce a UKI (rather than copying kernel + initrd separately), to use dracut for the initrd, `ukify` for assembling the UKI, and to place the result under `/boot/efi`.

### Configuring UKI signing

Create or edit `/etc/kernel/uki.conf`:

```ini
[UKI]
SecureBootSigningTool=/usr/bin/sbsign
SecureBootPrivateKey=/etc/mok/MOK.key
SecureBootCertificate=/etc/mok/MOK.pem
```

This tells `ukify` to sign the assembled UKI with your MOK key using `sbsign`. Make sure `sbsigntool` is installed (`sudo apt install sbsigntool`).

### Installing the UKI as grubx64.efi

By default, `kernel-install` places UKIs under `$BOOT/EFI/Linux/`. To make shim load the UKI directly, create a post-install hook in `/etc/kernel/postinst.d/` that copies the latest UKI into place:

```bash
#!/bin/bash
# /etc/kernel/postinst.d/zz-update-grubx64-efi
set -euo pipefail
latest=$(
  for f in /boot/efi/EFI/Linux/*.efi; do
    [ -f "$f" ] || continue
    [[ "$f" == *+* ]] && continue
    ver=$(basename "$f" | grep -oP '\d+\.\d+\.\d+-\d+' || true)
    [ -n "$ver" ] || continue
    echo "$ver $f"
  done | sort -V | tail -1 | cut -d' ' -f2
)
if [ -n "$latest" ]; then
    cp "$latest" /boot/efi/EFI/ubuntu/grubx64.efi
else
    echo "ERROR: no UKI found in /boot/efi/EFI/Linux/ — grubx64.efi not updated" >&2
    exit 1
fi
```

**Limitation**: if two UKI files share the same `major.minor.bugfix-abi` version but differ only by flavor (e.g. `generic` vs `lowlatency`), the selection between them is arbitrary.

Make it executable:

```bash
sudo chmod +x /etc/kernel/postinst.d/zz-update-grubx64-efi
```

After this setup, every kernel update will automatically rebuild the initrd, assemble and sign a UKI, and install it where shim expects to find `grubx64.efi` — completing the fully verified boot chain.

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
  -out /etc/mok/MOK.pem \
  -nodes -days 3650 \
  -subj "/CN=$(hostname) Machine Owner Key/"
```

Also create a DER-encoded copy of the certificate, which `mokutil` requires:

```bash
sudo openssl x509 -in /etc/mok/MOK.pem -outform DER -out /etc/mok/MOK.der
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

## Known Limitations

### Trust dependency on Microsoft and Canonical CAs

This setup does not protect against an attacker who can produce a shim binary signed by Microsoft's UEFI CA, or who has compromised Canonical's signing infrastructure. Such an attacker could replace `shimx64.efi` on the unencrypted ESP and bypass the entire chain of trust. This level of attack requires nation-state capabilities or a supply-chain compromise and is considered out of scope. Eliminating this dependency would require replacing the UEFI firmware's key database with your own keys, which carries a high risk of bricking the machine.

### Single kernel flavor only

The script that selects the UKI to boot picks the highest-versioned `.efi` file in `/boot/efi/EFI/Linux/`. If multiple kernel flavors are installed (e.g. `generic` and `lowlatency`), the selection between files sharing the same version number is arbitrary. **Use only one kernel flavor.** This is the standard desktop Ubuntu configuration and is not expected to be a problem in practice.

### No automatic kernel rollback

Only one UKI is ever active as `grubx64.efi` — the highest-versioned one. Rolling back to an older kernel requires manually copying the desired UKI over `grubx64.efi`:

```bash
sudo cp /boot/efi/EFI/Linux/<older-uki>.efi /boot/efi/EFI/ubuntu/grubx64.efi
```

This manual selection is also overwritten the next time a kernel or GRUB package is upgraded (the APT hook restores the newest UKI automatically). This is a known and acceptable limitation of this project's design.
