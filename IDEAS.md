# Ideas for Future Improvements

Ideas that are out of scope for the initial implementation but worth revisiting later.

---

## NVRAM-reset recovery via EFI/BOOT/ fallback

**Problem**: if firmware NVRAM is reset (clearing all UEFI boot entries), the firmware
falls back to `EFI/BOOT/BOOTX64.EFI`. With the `.efi.signed` mechanism, `bootctl`
deploys a MOK-signed systemd-boot there — but the firmware verifies against its own
Secure Boot db (not MOK), so the MOK signature is not recognized. With Secure Boot
enabled, the system is unbootable without manual intervention (USB recovery).

**Idea**: place shim as `EFI/BOOT/BOOTX64.EFI` and a MOK-signed systemd-boot as
`EFI/BOOT/grubx64.efi`. Shim resolves `grubx64.efi` relative to its own directory
(confirmed: the DEFAULT_LOADER in Ubuntu's shim binary is `\\grubx64.efi`, a relative
path). The recovery chain would be:

```
firmware → EFI/BOOT/BOOTX64.EFI (= shim) → EFI/BOOT/grubx64.efi (= systemd-boot) → UKI
```

**Complication**: `bootctl update` (run by the systemd-boot postinst on package upgrades)
overwrites `EFI/BOOT/BOOTX64.EFI` with unsigned systemd-boot. The APT hook would need to
restore shim there after every apt run, adding two more files to maintain:
- `EFI/BOOT/BOOTX64.EFI` ← copy of `shimx64.efi`
- `EFI/BOOT/grubx64.efi` ← MOK-signed systemd-boot

**Deferred because**: NVRAM reset is rare in practice. The added complexity (more files
for the APT hook to manage, potential interactions with `bootctl update`) is not justified
for the initial version. Document the limitation in README instead.

**Note**: shim logs `Invoked from removable media path, ignoring boot options` when
loaded from `EFI/BOOT/`. This may affect behavior — would need testing before
implementing.

---

## dpkg trigger for re-signing systemd-boot

**Problem**: the APT post-invoke hook runs after all dpkg postinsts. On a systemd-boot
upgrade, the postinst's `bootctl update` runs first and deploys the previous
`.efi.signed` to `EFI/systemd/` and `EFI/BOOT/`. The APT hook then corrects
`EFI/systemd/`, but `EFI/BOOT/` isn't updated until the next boot.

**Idea**: use a dpkg file trigger instead of (or in addition to) the APT hook:

```
interest-noawait /usr/lib/systemd/boot/efi/systemd-bootx64.efi
```

The trigger fires when the watched file changes during dpkg processing — i.e., when
`systemd-boot-efi` is upgraded. The signing script runs as part of dpkg processing,
**before** the `systemd-boot` postinst calls `bootctl update`. This means `.efi.signed`
is already current when `bootctl update` picks it up, and all ESP locations get the
new signed version immediately.

**Prior art**: a blog post by copyninja describes this exact approach for personal
Secure Boot setups.

**Complication**: dpkg triggers require either a `.deb` package or manually placing
files in `/var/lib/dpkg/info/` (unconventional and fragile). For a standalone install
script, the APT hook is simpler and more robust.

**Deferred because**: the ordering issue is minor (one boot with the old signed version
at `EFI/BOOT/`, which is still functional) and `systemd-boot-update.service` catches up
on the next boot. The APT hook + step 3 correction is sufficient for the initial version.

---

## Uninstall script

**Problem**: there is no automated way to revert the system to a standard GRUB boot
chain. A user who wants to remove this setup must manually:

1. Restore `grubx64.efi` to the original GRUB binary (via `grub-install` or by
   copying `/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed`)
2. Remove the APT hook (`/etc/apt/apt.conf.d/99-uki-restore`)
3. Remove the kernel-install UKI configuration (`/etc/kernel/install.conf`,
   `/etc/kernel/uki.conf`)
4. Optionally remove the MOK key (`mokutil --delete`, reboot for MokManager)
5. Optionally remove `systemd-boot` package and clean up ESP
6. Run `update-grub` to regenerate GRUB configuration

**Idea**: provide an `uninstall` script that reverses the install script's changes and
restores GRUB as the boot loader.

**Deferred because**: the install script is the priority. Uninstall can be documented
as manual steps in the README for the initial version.

---

## QEMU + OVMF integration tests

**Problem**: the current BATS + bats-mock suite covers roughly 70–80% of the install
script's code paths — all branching logic, config file generation, error messages,
idempotency behavior. What it cannot cover:

- That `sbsign` produces a signature that shim actually accepts
- That `kernel-install` actually builds a valid UKI with the MOK-signed certificates
- That systemd-boot successfully loads and presents UKIs from `EFI/Linux/`
- That the full boot chain (shim → systemd-boot → UKI) actually works
- That `efibootmgr -B` correctly removes the UEFI entry in real firmware
- That the APT hook fires and re-signs correctly after a simulated package update

**Idea**: run end-to-end tests inside QEMU with OVMF (the open-source UEFI firmware).
Everything runs isolated from the host: UEFI NVRAM is stored in a file, `efibootmgr`
inside the VM modifies only that file, and the VM can be discarded after the test.

### Setup

```bash
# Install on the host
sudo apt install ovmf qemu-system-x86 cloud-image-utils
```

OVMF provides:
- `/usr/share/OVMF/OVMF_CODE_4M.secboot.fd` — firmware code (read-only)
- `/usr/share/OVMF/OVMF_VARS_4M.ms.fd` — NVRAM template (copy per VM)

```bash
# Per-VM NVRAM copy (isolated from host and other VMs)
cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd /tmp/test-vm-nvram.fd

qemu-system-x86_64 \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd \
  -drive if=pflash,format=raw,file=/tmp/test-vm-nvram.fd \
  -drive file=ubuntu-26.04.qcow2,format=qcow2 \
  -m 4G -cpu host -enable-kvm \
  -nographic
```

The NVRAM file is the VM's UEFI variable store. All `efibootmgr` and `mokutil`
operations inside the VM read and write this file. The host's NVRAM is never
touched.

### Automating the test run with cloud-init

Ubuntu cloud images + cloud-init allow fully unattended script execution inside
a fresh VM:

```bash
# Download Ubuntu 26.04 cloud image
wget https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img
qemu-img convert -f qcow2 -O qcow2 ubuntu-26.04-server-cloudimg-amd64.img test-vm.qcow2
qemu-img resize test-vm.qcow2 20G

# Create cloud-init seed ISO
cat > user-data <<'EOF'
#cloud-config
runcmd:
  - apt-get install -y dracut
  - bash /mnt/install 2>&1 | tee /var/log/install-run1.log
  - echo "Run 1 exit: $?" >> /var/log/install-run1.log
EOF
cat > meta-data <<'EOF'
instance-id: test-vm-1
local-hostname: test-vm
EOF
cloud-localds seed.iso user-data meta-data

# Mount the script into the VM
qemu-system-x86_64 \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd \
  -drive if=pflash,format=raw,file=/tmp/test-vm-nvram.fd \
  -drive file=test-vm.qcow2 \
  -drive file=seed.iso,media=cdrom \
  -virtfs local,path=$(pwd),mount_tag=hostshare,security_model=mapped \
  -m 4G -cpu host -enable-kvm -nographic
```

### The MokManager problem

MokManager is a UEFI application that presents an interactive blue screen during
boot for MOK enrollment. It requires a human (or VNC automation) to navigate its
menu. This is the **one step that cannot be automated** cleanly.

Options for dealing with it:

1. **Pre-enroll the MOK key in the NVRAM file before booting.** The
   [qemu-ovmf-secureboot](https://github.com/rhuefi/qemu-ovmf-secureboot)
   project provides scripts to inject keys directly into the OVMF VARS file,
   bypassing MokManager entirely. This allows testing Run 2 of the script
   (the part after MOK is already enrolled) without any interactive step.

2. **VNC + `expect`-style automation.** Connect to QEMU's VNC output and
   simulate keypresses to navigate MokManager. Fragile, but possible.
   Not recommended for CI.

3. **Accept the gap.** Test Run 1 (key generation + `mokutil --import` call)
   via BATS mocking. Test Run 2 in QEMU with a pre-enrolled key. The
   MokManager interaction itself is shim firmware behavior, not install script
   logic — it's reasonable to treat it as tested-by-shim.

### TPM emulation (optional extension)

QEMU supports TPM 2.0 emulation via `swtpm`:

```bash
sudo apt install swtpm
mkdir /tmp/tpm-state
swtpm socket --tpmstate dir=/tmp/tpm-state --ctrl type=unixio,path=/tmp/swtpm.sock --tpm2

# Add to qemu command
-chardev socket,id=chrtpm,path=/tmp/swtpm.sock \
-tpmdev emulator,id=tpm0,chardev=chrtpm \
-device tpm-tis,tpmdev=tpm0
```

This enables testing measured boot and PCR-based unsealing if that becomes
relevant to the project.

### Recommended full testing strategy

| Layer | Tool | Scope |
|---|---|---|
| Logic / branching | BATS + bats-mock (current) | All branches in the script; idempotency; error messages |
| File outputs | BATS + temp dirs (current) | Config file content; permissions; APT hook content |
| Signing | BATS (real sbsign) (current) | That sbsign runs without error; output file exists |
| Full integration | QEMU + OVMF + cloud-init (this idea) | End-to-end: key generation, UKI build, boot chain |
| MOK enrollment UI | Not automated | Treat as tested-by-shim; document manually |

**Deferred because**: BATS coverage catches regressions in script logic, which is
the dominant source of bugs. The integration layer adds substantial infrastructure
(cloud image fetch, MOK pre-enrollment, VM orchestration, longer CI runtime) for
incremental confidence on a narrower slice. Worth revisiting when the script
stabilises or when a signing/UKI-build regression slips through BATS.
