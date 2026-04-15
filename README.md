# Ubuntu Secured Boot with systemd-boot and UKI

A bash script that secures the Ubuntu boot chain by replacing GRUB with signed
Unified Kernel Images (UKI), eliminating the Evil Maid attack vulnerability.

## The Problem: Evil Maid Attack on GRUB

On a standard Ubuntu Secure Boot setup:

1. **UEFI firmware** verifies and loads `shimx64.efi` (signed by Microsoft's UEFI CA)
2. **shim** verifies and loads `grubx64.efi` (signed by Canonical)
3. **GRUB** loads the kernel and initrd from the `/boot` partition

The vulnerability is in step 3: while GRUB itself is verified by shim, **GRUB does not
verify the initrd**. An attacker with brief physical access can modify the initrd on the
unencrypted `/boot` partition to inject malicious code (e.g., a keylogger that captures
your disk encryption passphrase). On the next boot, the tampered initrd runs as root
during early boot, before any OS-level protections are active.

## The Solution

This project replaces GRUB with **systemd-boot** and **Unified Kernel Images (UKI)**:

```
UEFI firmware
  → shimx64.efi            (verified by firmware via Microsoft/Canonical CA)
    → grubx64.efi           (= systemd-boot, signed with your MOK key)
      → UKI in EFI/Linux/   (signed with your MOK key)
```

A **UKI** bundles the kernel, initrd, and kernel command line into a single PE binary,
signed as a whole with your **Machine Owner Key (MOK)**. Since the entire payload is
signed, an attacker can no longer tamper with the initrd without invalidating the
signature.

**systemd-boot** manages the UKI lifecycle: building UKIs on kernel updates, deploying
them to the ESP, presenting a boot menu with all available kernels, and cleaning up old
UKIs on kernel removal. This is all automatic after initial setup.

**MOK (Machine Owner Key)** is an X.509 keypair that you generate and enroll into shim's
trust database. Unlike modifying the firmware's own key database (PK/KEK/db), MOK
enrollment carries no risk of bricking the machine — the worst case is a key you need to
re-enroll.

## Prerequisites

- **Ubuntu 25.10 or higher**
- **ESP at least 1 GB** (Ubuntu's default). Each UKI is ~100 MB; with 2-3 kernel versions,
  a smaller ESP risks running out of space.
- **Encrypted root filesystem (LUKS)**. The MOK private key is stored on the root
  partition. Without disk encryption, an attacker with physical access could read the key
  and sign their own binaries.
- **dracut installed**. Ubuntu 25.10 ships dracut by default. If upgrading from an older
  release, run `sudo apt install dracut` and reboot to verify the system boots correctly
  before proceeding.

## Installation

The install script requires **two runs** separated by a reboot:

### Run 1: Generate and enroll MOK key

```bash
sudo ./install
```

The script generates a MOK keypair, queues it for enrollment, and exits with
instructions to reboot.

### Reboot: Enroll MOK in MokManager

On reboot, shim detects the pending enrollment and launches **MokManager** (a blue
screen interface):

1. Select **Enroll MOK**
2. Select **Continue**
3. Enter the one-time password you chose
4. Confirm and reboot

### Run 2: Complete setup

```bash
sudo ./install
```

The script detects that the MOK is enrolled and proceeds to:

- Install packages (`systemd-ukify`, `sbsigntool`, `systemd-boot`)
- Configure kernel-install for UKI layout with MOK signing
- Build signed UKIs for all installed kernels
- Sign systemd-boot with MOK and place it as `grubx64.efi`
- Install an APT hook to maintain the setup across package updates

When finished, reboot to start using the new boot chain.

### Verify

After rebooting, run the verification script to confirm everything is in place:

```bash
sudo ./verify
```

It checks MOK key material and enrollment, configuration files, packages, ESP layout,
signatures on all boot binaries and UKIs, UEFI boot entries, the APT hook, and Secure
Boot state. All green means the system is ready.

You can also inspect the setup manually with `bootctl`:

```bash
# Should show systemd-boot as the active boot loader
bootctl status

# Should list your UKIs
bootctl list

# Should print "is already enrolled"
mokutil --test-key /etc/mok/MOK.der
```

## How It Works

### Kernel updates

Fully automatic. When a kernel is installed or removed via apt:

1. systemd-boot's dpkg hook calls `kernel-install`
2. dracut builds the initrd
3. ukify assembles and signs the UKI with your MOK key
4. The signed UKI is placed in `ESP/EFI/Linux/`
5. systemd-boot discovers it on next boot

### GRUB package updates

The GRUB package (`grub-efi-amd64-signed`) is not uninstalled. It is a dependency of
`shim-signed`, which Ubuntu marks with the Essential flag — apt refuses to remove either
package. Force-removing Essential packages can break apt and leave the system
unupgradable. GRUB is left installed but unused.

When `grub-efi-amd64-signed` is updated, its postinst overwrites `grubx64.efi` with the
GRUB binary. An APT post-invoke hook automatically re-signs systemd-boot and restores
it to `grubx64.efi` after every apt operation.

### systemd-boot package updates

When `systemd-boot` is updated, the APT hook re-signs the new binary and deploys it.
The signed binary is also stored as `.efi.signed` alongside the package binary, so that
`bootctl update` natively deploys the signed version.

## Further Steps

After confirming the system boots correctly, harden the firmware:

### 1. Enable Secure Boot

Re-enable Secure Boot in UEFI firmware settings. On the next boot, shim verifies
systemd-boot's MOK signature, and systemd-boot loads MOK-signed UKIs. If the system
boots, the verified chain is active.

Test with Secure Boot **off** first to separate boot chain problems from signature
problems.

### 2. Password-protect the UEFI firmware

Without a setup password, an attacker can disable Secure Boot or change the boot order.
Set a strong UEFI administrator password.

### 3. Disable booting from removable devices

An attacker who can boot from USB can access the ESP or enroll their own MOK keys.
Disable USB/optical boot in UEFI settings.

## Recovery

### System won't boot

If the system fails to boot (e.g. broken UKI, corrupted signed binaries, misconfigured
boot chain), the generic recovery is:

1. Enter BIOS/UEFI settings and **disable Secure Boot**.
2. Boot into Ubuntu.
3. Run `sudo ./verify` to diagnose what's broken.
4. Re-run `sudo ./install` — the script is idempotent and will rebuild/re-sign everything.
5. Reboot, re-enter BIOS/UEFI settings and **re-enable Secure Boot**.

### Rebuilding all UKIs

If you change `/etc/kernel/cmdline` or `/etc/kernel/uki.conf`, rebuild all UKIs:

```bash
for k in /boot/vmlinuz-*; do
    ver=$(basename "$k" | sed 's/^vmlinuz-//')
    sudo kernel-install add "$ver" "$k"
done
```

### Selecting an older kernel

systemd-boot presents a boot menu with all available UKIs. Hold **Space** during boot
(or set a timeout in `ESP/loader/loader.conf`) to access the menu and select an older
kernel.

### Customizing systemd-boot

systemd-boot's configuration lives at `ESP/loader/loader.conf`. See `loader.conf(5)` for
options including timeout, default entry, and console mode.

## Known Limitations

### Trust dependency on Microsoft and Canonical CAs

Shim itself is verified by the UEFI firmware using Microsoft's CA. A nation-state actor
or supply-chain attacker who can sign a malicious shim could bypass the entire setup.
This project targets opportunistic Evil Maid attacks, not sophisticated targeted attacks.

### Do not remove systemd-boot

`apt remove systemd-boot` silently breaks the UKI pipeline: the system still boots with
existing kernels, but new kernel installs no longer build UKIs. If you want to revert to
GRUB, restore the original `grubx64.efi` and remove the configuration files before
removing the package.

### NVRAM reset

If the firmware's NVRAM is reset (clearing all UEFI boot entries), the system may not
boot without manual intervention. This is a rare scenario. See the project's IDEAS.md
for a planned improvement.

## FAQ

### Ubuntu 26.04: Ubuntu asked me to enroll a new MOK during an upgrade. Is my setup broken?

No. Starting with Ubuntu 26.04, Ubuntu generates a **separate** MOK for signing
third-party kernel modules (e.g. Nvidia proprietary drivers). This happens automatically
when the `shim-signed` package is upgraded on a system with DKMS modules. The new key lives at
`/var/lib/shim-signed/mok/MOK.der` — a different path from this project's key at
`/etc/mok/MOK.der`. Your existing MOK and the entire boot chain are untouched.

You should **accept the enrollment** — refusing it will leave your third-party kernel
modules unsigned, which means they won't load under Secure Boot.

After the upgrade, `mokutil --list-enrolled` will show three entries:

| Key | Purpose |
|---|---|
| Canonical Ltd. Master CA | Ubuntu's built-in signing key (kernels, GRUB), coming from shim-signed |
| Your MOK (`/etc/mok/`) | This project — signs systemd-boot and UKIs |
| DKMS MOK (`/var/lib/shim-signed/mok/`) | Ubuntu — signs third-party kernel modules |

### Does Ubuntu's DKMS MOK make this project unnecessary?

No. The DKMS MOK has a **module-signing-only** restriction (OID `1.3.6.1.4.1.2312.16.1.2`)
that limits it to signing kernel modules. Shim ignores this key when verifying boot
images — it cannot sign bootloaders, kernels, or UKIs. The GRUB initrd verification gap
(the Evil Maid vulnerability) remains open on a standard Ubuntu installation, even with
the DKMS MOK enrolled.

This project's MOK has no such restriction and is the key that shim uses to verify
systemd-boot and UKIs — the full boot chain. Both keys serve different, complementary
purposes.

### Does the DKMS MOK only appear on systems with Nvidia/third-party drivers?

Yes. Ubuntu only generates the DKMS MOK when DKMS modules are present on the system.
The generation is triggered either during a `shim-signed` package upgrade (if
`/var/lib/dkms` exists) or when a DKMS module is built for the first time. Systems
without third-party kernel modules will not see this key.

### After upgrading to Ubuntu 26.04, old UKIs are still on my ESP. Why?

`do-release-upgrade` leaves old kernel *packages* installed on purpose, as a fallback
boot path. Since their packages still exist, their UKIs in `ESP/EFI/Linux/` also stay —
cleanup only fires when a kernel package is actually removed. This is expected
behavior, not a bug.

To reclaim the space:

```bash
# Remove old kernel packages that are no longer needed. This triggers
# kernel-install remove, which drops the corresponding UKI from the ESP.
sudo apt autoremove --purge

# Or, to remove a specific UKI by its bootctl-list ID:
sudo bootctl unlink <id>

# Or, to sweep any UKI on the ESP that isn't referenced by a boot entry
# (useful if an earlier hook failed and left an orphan behind):
sudo bootctl cleanup
```

### After upgrading to Ubuntu 26.04, `/etc/kernel/postinst.d/zz-systemd-boot` is gone. Are UKIs still being built for new kernels?

Yes. Starting with systemd 258 (Ubuntu 26.04), the `systemd-boot` package ships its
dpkg-to-`kernel-install` bridge hooks in `/usr/share/kernel/postinst.d/` and
`/usr/share/kernel/postrm.d/` instead of `/etc/kernel/`. The old paths are removed by
`dpkg-maintscript-helper rm_conffile` during the upgrade. The `linux-image` package's
postinst runs `run-parts` over both `/etc/kernel/postinst.d` and
`/usr/share/kernel/postinst.d`, so the hook fires from its new location transparently.

Verify with:

```bash
ls -l /usr/share/kernel/postinst.d/zz-systemd-boot    # should exist on 26.04
sudo bootctl is-installed && echo "hook will fire"     # should print the message
```

Also note: `/etc/initramfs/post-update.d/systemd-boot` exists on both releases but is
only invoked by `update-initramfs`, which dracut-based setups don't call in the kernel
install flow. It is not the mechanism that builds UKIs.
