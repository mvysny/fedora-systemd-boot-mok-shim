# Ubuntu Secured Boot with ukify and UKI kernel

This project features a bash script which sets up Ubuntu to:

* Use dracut and ukify to create an UKI kernel
* Sign the UKI kernel with your MOK key
* Replace `grubx64.efi` with the UKI kernel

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
* **Encrypted root filesystem (LUKS)**. The MOK private key is stored unencrypted on the
  root partition (so that kernel updates can sign UKIs automatically, without prompting for
  a passphrase). Without disk encryption, an attacker with physical access could read the
  key and sign their own UKI. If your root partition is not encrypted, this setup does not
  meaningfully protect against the Evil Maid attack.
* `dracut` installed: run `sudo apt install dracut` and reboot to verify the system boots
  correctly with dracut before proceeding. This replaces `initramfs-tools` and is a
  one-way migration that requires a working boot to confirm.
* BIOS protected by password, so that attacker can't defeat this secure boot setup by disabling secure boot in BIOS
* Disable booting from removable devices, to prevent attacker from booting his own Linux and enrolling his own MOK keys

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

The script creates a directory for the MOK key and restricts access to root:

```bash
sudo mkdir -p /etc/mok
sudo chmod 700 /etc/mok
```

The script generates a self-signed X.509 keypair (valid for 10 years):

```bash
sudo openssl req -new -x509 \
  -newkey rsa:4096 -keyout /etc/mok/MOK.key \
  -out /etc/mok/MOK.pem \
  -nodes -days 36500 \
  -subj "/CN=$(hostname) Machine Owner Key/"
```

The script also creates a DER-encoded copy of the certificate, which `mokutil` requires:

```bash
sudo openssl x509 -in /etc/mok/MOK.pem -outform DER -out /etc/mok/MOK.der
```

The script locks down the private key:

```bash
sudo chmod 600 /etc/mok/MOK.key
```

### Enrolling the key

The script requests enrollment using `mokutil`:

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

## dracut + ukify

### What happens when a kernel is updated

When a new kernel is installed (e.g. via `apt upgrade`), the following chain of events produces a signed UKI:

1. **dpkg runs `run-parts /etc/kernel/postinst.d`** — the kernel package's postinst invokes all scripts in `/etc/kernel/postinst.d/` via `run-parts`. Among these is `50-uki-build` (installed by this script), which calls `kernel-install add`. `kernel-install` is systemd's kernel lifecycle manager; it orchestrates the UKI build pipeline by running plugins from `/usr/lib/kernel/install.d/` and `/etc/kernel/install.d/`.

2. **`kernel-install` invokes dracut** — because `initrd_generator=dracut` is configured (see below), `kernel-install` calls dracut to build an initrd for the new kernel version as a temporary artifact.

3. **`kernel-install` invokes `ukify`** — because `uki_generator=ukify` is configured (see below), `kernel-install` calls `ukify` to assemble the UKI. It takes the kernel image, the initrd from the previous step, the kernel command line (from `/etc/kernel/cmdline`), and the systemd-stub EFI stub (`/usr/lib/systemd/boot/efi/linuxx64.efi.stub`), and combines them into a single PE binary — the Unified Kernel Image.

4. **`ukify` signs the UKI** — if configured (see below), `ukify` signs the assembled UKI with your MOK key using `sbsign` before it is placed on the EFI System Partition.

5. **The signed UKI is installed as `grubx64.efi`** — a kernel-install plugin (see below) copies the signed UKI to `/boot/efi/EFI/ubuntu/grubx64.efi`. Since shim is hardcoded to load `grubx64.efi` as its next stage, it will now load your signed UKI directly — no GRUB involved.

### Configuring kernel-install

The script detects the ESP mount point at runtime (by finding the single mounted vfat
partition) and hard-codes the detected path into all generated configuration files and
scripts. The examples below use `/boot/efi`; on your system this may be `/efi` or
another path.

The script creates `/etc/kernel/install.conf`:

```ini
BOOT_ROOT=/boot/efi
layout=uki
initrd_generator=dracut
uki_generator=ukify
```

This tells `kernel-install` to produce a UKI (rather than copying kernel + initrd separately), to use dracut for the initrd, `ukify` for assembling the UKI, and to place the result under the detected ESP path.

### Configuring the kernel command line

`ukify` embeds the kernel command line into the UKI at build time, reading it from `/etc/kernel/cmdline`. This file must exist and contain valid boot parameters before the UKI is built.

The script derives the command line from the currently-working boot:

```bash
cat /proc/cmdline
```

The script creates `/etc/kernel/cmdline` with the relevant parameters, omitting the `BOOT_IMAGE=` entry (which is a GRUB artifact, not needed by systemd-stub):

```bash
# Example — replace with the actual output of your /proc/cmdline minus BOOT_IMAGE=...
echo "root=UUID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx ro quiet splash" \
  | sudo tee /etc/kernel/cmdline
```

At minimum, the file must contain `root=UUID=<your-root-uuid> ro`. If your root partition is on a LUKS volume, include the appropriate `rd.luks.uuid=` parameters as well.

> **Warning**: the kernel command line is baked into the UKI at build time. If your root or LUKS UUID changes (e.g. after re-encryption or restoring to different hardware), the system will not boot until you update `/etc/kernel/cmdline` and rebuild the UKI.

### Configuring UKI signing

The script creates `/etc/kernel/uki.conf`:

```ini
[UKI]
SecureBootSigningTool=/usr/bin/sbsign
SecureBootPrivateKey=/etc/mok/MOK.key
SecureBootCertificate=/etc/mok/MOK.pem
```

This tells `ukify` to sign the assembled UKI with your MOK key using `sbsign`. The script
installs the following packages explicitly:

```bash
sudo apt install systemd-ukify sbsigntool systemd-boot-efi
```

`systemd-boot-efi` provides the EFI stub (`/usr/lib/systemd/boot/efi/linuxx64.efi.stub`)
that `ukify` embeds into the UKI. Although it is listed as a Recommends of
`systemd-ukify`, it is installed explicitly to ensure it is present even on systems
configured with `--no-install-recommends`. After installation the script verifies the
stub exists before proceeding.

### Bridging dpkg and kernel-install

On Ubuntu, when a new kernel package is installed via `apt`, the kernel's postinst script runs `run-parts /etc/kernel/postinst.d`. This is dpkg's domain — it is separate from `kernel-install`'s own plugin system in `/etc/kernel/install.d/`.

The package that normally bridges this gap is `systemd-boot`: it ships both `/etc/kernel/postinst.d/zz-systemd-boot` (calling `kernel-install add`) and `/etc/kernel/postrm.d/zz-systemd-boot` (calling `kernel-install remove`) — but both are gated on `bootctl is-installed`. Since this setup uses shim directly without systemd-boot, that condition is never true and both hooks exit early without invoking `kernel-install`.

The script installs its own bridge hooks.

On kernel **install**, `/etc/kernel/postinst.d/50-uki-build`:

```bash
#!/bin/bash
# /etc/kernel/postinst.d/50-uki-build
set -euo pipefail
kernel-install add "$1" "$2"
```

On kernel **removal**, `/etc/kernel/postrm.d/50-uki-remove`:

```bash
#!/bin/bash
# /etc/kernel/postrm.d/50-uki-remove
set -euo pipefail
kernel-install remove "$1"
```

With these in place, every kernel package install and removal via apt invokes the corresponding `kernel-install` command, which runs the full UKI build pipeline (on install) or removes the UKI from `EFI/Linux/` (on removal).

### Installing the UKI as grubx64.efi

By default, `kernel-install` places UKIs under `$BOOT/EFI/Linux/`. To make shim load the UKI directly, the script installs a kernel-install plugin at `/etc/kernel/install.d/zz-update-grubx64-efi.install` that copies the latest UKI into place:

```bash
#!/bin/bash
# /etc/kernel/install.d/zz-update-grubx64-efi.install
set -euo pipefail
# When invoked as a kernel-install plugin, $1 is "add" or "remove".
# When invoked directly (e.g. from an APT hook), no arguments are passed.
case "${1:-add}" in
    add) ;;
    *) exit 0 ;;
esac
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

### Preventing GRUB from overwriting grubx64.efi

When `grub-efi-amd64-signed` is updated via `apt`, its post-install script calls `grub-install`, which copies the GRUB binary over `/boot/efi/EFI/ubuntu/grubx64.efi` — silently undoing the UKI installation. The `50-uki-build` kernel bridge hook only fires on kernel package installs, not on GRUB package updates.

To fix this, the script adds an APT post-invoke hook that restores the UKI after every `apt` operation:

```bash
echo 'DPkg::Post-Invoke { "/etc/kernel/install.d/zz-update-grubx64-efi.install"; };' \
  | sudo tee /etc/apt/apt.conf.d/99-uki-restore
```

This runs the same plugin used for kernel updates after every `apt` invocation. When no GRUB package was touched it performs a cheap no-op file copy. If the script fails (e.g. no UKI found in `EFI/Linux/`), apt aborts and surfaces the error rather than silently leaving `grubx64.efi` as the GRUB binary.

**Note**: if `dpkg` is invoked directly (bypassing `apt`), this hook does not fire. After a direct `dpkg -i grub-efi-amd64-signed_*.deb`, manually re-run the plugin:

```bash
sudo /etc/kernel/install.d/zz-update-grubx64-efi.install
```

### Building and activating the UKI

With all configuration in place, the script builds a UKI for every installed kernel:

```bash
while IFS= read -r ver; do
  sudo kernel-install add "$ver" "/boot/vmlinuz-$ver"
done < <(linux-version list)
```

`linux-version list` (from `linux-base`, always installed on Ubuntu) enumerates all
installed kernel versions. Running `kernel-install add` for each one ensures all
kernels have a signed UKI in `EFI/Linux/`, regardless of which kernel is currently
running. After each invocation, `zz-update-grubx64-efi.install` runs and keeps
`grubx64.efi` pointing to the highest-versioned UKI. The final result is the
highest-versioned installed kernel active as `grubx64.efi`.

The script verifies the UKI is in place and properly signed:

```bash
ls -lh /boot/efi/EFI/Linux/*.efi
ls -lh /boot/efi/EFI/ubuntu/grubx64.efi
sbverify --cert /etc/mok/MOK.pem /boot/efi/EFI/ubuntu/grubx64.efi
```

Once verified, reboot. Shim will load `grubx64.efi`, which is now your signed UKI — systemd-stub takes over directly, with no GRUB in the chain.

After this setup, every kernel update will automatically rebuild the initrd, assemble and sign a UKI, and install it where shim expects to find `grubx64.efi` — completing the fully verified boot chain.

## Further Steps

The setup above gets the UKI boot chain working, but does not yet activate Secure Boot
verification or harden the firmware against tampering. Work through these steps once you
have confirmed that the system boots correctly with the UKI.

### 1. Verify the UKI boots correctly (Secure Boot disabled)

Before enabling Secure Boot, confirm the UKI boots successfully with Secure Boot **off**.
This separates boot chain problems (wrong cmdline, missing modules, bad UKI assembly) from
signature problems, making failures easier to diagnose.

Once the system boots and is operational with Secure Boot disabled, proceed to the next step.

### 2. Enable Secure Boot

Re-enable Secure Boot in your UEFI firmware settings. On the next boot, shim will verify
the UKI signature against your enrolled MOK key. If the system boots successfully, the
verified boot chain is active.

### 3. Password-protect the UEFI firmware

Without a UEFI setup password, an attacker with physical access can disable Secure Boot,
enroll their own keys, or change the boot order — bypassing everything this setup
provides. Set a strong UEFI administrator password in your firmware settings.

### 4. Disable booting from removable devices

An attacker who can boot from a USB drive can access your unencrypted ESP, enroll their
own MOK keys, or bypass disk encryption depending on your configuration. In your UEFI
firmware settings, disable boot from USB, optical drives, and any other removable media,
or set the internal disk as the only boot device.

---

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
