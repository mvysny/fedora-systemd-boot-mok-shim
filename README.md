# Fedora Secured Boot with systemd-boot and UKI

A bash script that secures the Fedora boot chain by replacing GRUB with signed
Unified Kernel Images (UKI), closing the unsigned-initrd hole GRUB leaves open.
Fedora owns the pipeline it drives — shim, `kernel-install`, ukify, dracut, the kernel package's scriptlets;
this project owns only what Fedora does not ship: MOK creation and enrollment, a signed
systemd-boot at `grubx64.efi` kept there across package updates, and the firmware to-do list.

## Contents

**Read first**

- [The Problem: Evil Maid Attack on GRUB](#the-problem-evil-maid-attack-on-grub) — what GRUB
  leaves unsigned, and why brief physical access is enough
- [The Solution](#the-solution) — the shim → systemd-boot → UKI chain, and what a MOK is
- [Prerequisites](#prerequisites) — Fedora 45+, LUKS root, dracut. No TPM needed

**Set it up**

- [Installation](#installation) — two runs of `./install` with a MOK enrollment reboot between
- [How It Works](#how-it-works) — what happens on kernel updates, and how GRUB is kept at bay
- [Further Steps](#further-steps) — the three firmware settings the script cannot make for you

**Live with it**

- [Day-to-day operations](#day-to-day-operations) — changing kernel parameters, rebuilding UKIs,
  booting an older kernel, deleting an old MOK
- [Disk unlock passphrase prompts](#disk-unlock-passphrase-prompts) — `tries=`, and why raising it
  is safe
- [Wiping the machine](#wiping-the-machine) — before a reinstall: delete your MOK, back up
  `~/.ssh` and the SSH host keys

**When something goes wrong**

- [Recovery](#recovery) — won't boot, NVRAM reset, suspected tampering. Start here, not in the
  firmware menu
- [TPM2 and this setup](#tpm2-and-this-setup) — why no TPM is used, whether one would help, and
  what is planned
- [Will Fedora make this unnecessary?](#will-fedora-make-this-unnecessary) — Fedora's own
  encryption, signed systemd-boot and UKI plans, how far along they are, and the boot-loader
  change that could break this setup
- [Known Limitations](#known-limitations) — what this does not defend against, and the akmods
  key NVIDIA's driver needs
- [FAQ](#faq) — an older kernel booting by default, TPM2 auto-unlock, encrypting `/boot`
  instead

## The Problem: Evil Maid Attack on GRUB

On a standard Fedora Secure Boot setup:

1. **UEFI firmware** verifies and loads `shimx64.efi` (signed by Microsoft's UEFI CA)
2. **shim** verifies and loads `grubx64.efi` (signed by Fedora)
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
  → shimx64.efi           (signed by Microsoft's UEFI CA, verified by firmware)
    → grubx64.efi         (= systemd-boot, signed with your MOK key)
      → UKI in EFI/Linux/ (signed with your MOK key)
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

- **Fedora 45 or higher**, package mode (not an image-mode/bootc install).
- **ESP at least 500 MiB with 400 MiB free.** Fedora's default 600 MiB ESP is enough: each
  UKI is ~80 MB, and dnf keeps three kernels.
- **Encrypted root filesystem (LUKS)**, as Fedora's installer sets up when you tick
  "Encrypt my data". The MOK private key is stored on the root partition. Without disk
  encryption, an attacker with physical access could read the key and sign their own binaries.
- **dracut**, Fedora's default; and **shim**, which every UEFI install of Fedora has.

**No TPM is required, and none is used.** That surprises people who have seen TPM-backed
full disk encryption such as BitLocker, so it is worth saying up front: this setup verifies the boot
chain by *signature*, not by *measurement*. It works on machines with no TPM chip at all, and
on machines whose TPM has been cleared or replaced. What the difference actually is, and what
this choice costs you, is in "TPM2 and this setup" below.

## Installation

The install script requires **two runs** separated by a reboot.

> **Leave Secure Boot off for the whole install**, and turn it on afterwards in "Further Steps"
> below. MOK enrollment works either way, but taking the new chain's first boot with Secure Boot
> off separates "the UKI doesn't boot" from "shim rejected the signature" — two failures that
> otherwise look identical from the outside.

### Run 1: Generate and enroll MOK key

```bash
sudo ./install
```

The script generates a MOK keypair, queues it for enrollment, and exits with
instructions to reboot. If it warns that this boot did not go through the "Fedora" boot entry,
press Ctrl-C at the password prompt and
[fix that first](#the-firmware-skips-the-fedora-boot-entry): the reboot would not reach
MokManager.

### Reboot: Enroll MOK in MokManager

On reboot, shim detects the pending enrollment and launches **MokManager** (a blue
screen interface):

1. Select **Enroll MOK**
2. Select **Continue**
3. Enter the one-time password you chose
4. Confirm and reboot

If you get **"MokManager is missing on removable media"** and a reset instead, the firmware
skipped the "Fedora" boot entry: see
["The firmware skips the Fedora boot entry"](#the-firmware-skips-the-fedora-boot-entry).

### Run 2: Complete setup

```bash
sudo ./install
```

The script detects that the MOK is enrolled and proceeds to:

- Install packages (`systemd-ukify`, `sbsigntools`, `systemd-boot-unsigned`,
  `libdnf5-plugin-actions`)
- Configure kernel-install for UKI layout with MOK signing, and switch off dracut's rescue
  image, whose boot entry would load an unsigned initrd
- Sign systemd-boot with MOK and place it as `grubx64.efi`, beside Fedora's shim
- Install a dnf hook that keeps it there across package updates
- Build signed UKIs for all installed kernels

When finished, reboot to start using the new boot chain.

### Verify

After rebooting, run the verification script to confirm everything is in place:

```bash
sudo ./verify
```

It checks MOK key material and enrollment, configuration files, packages, ESP layout,
signatures on all boot binaries and UKIs, UEFI boot entries, the update hook, Secure Boot
state, and any other MOK that could sign the boot chain. All green means the system is ready. The exit status tells a script what to do next:

| Exit | Meaning | Next |
|---|---|---|
| `0` | all green | carry on |
| `1` | something needs fixing by hand; `./install` cannot get past it | stop, read the output |
| `2` | `./install` fixes it | run `./install`, reboot, run `./verify` again |
| `3` | the system works; what is left (Secure Boot off, say) only you can fix | show the output, carry on |

A second `2` right after an `./install` and a reboot is a bug in this project — stop and report
it rather than looping.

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

Fully automatic. When dnf installs a kernel:

1. The kernel package calls `kernel-install` itself
2. dracut builds the initrd
3. ukify assembles and signs the UKI with your MOK key
4. The signed UKI is placed in `ESP/EFI/Linux/`
5. systemd-boot discovers it on next boot

When dnf removes a kernel (it keeps three), the package leaves its UKI on the ESP; the dnf hook
removes it at the end of the transaction.

### The dnf hook

`./install` installs `libdnf5-plugin-actions` and a hook it runs after every dnf transaction —
from the command line, `pkcon`, or GNOME Software, offline updates included:
`/usr/local/libexec/uki-restore`, started from
`/etc/dnf/libdnf5-plugins/actions.d/99-uki-restore.actions`. It re-signs systemd-boot with your
MOK, puts it back at `grubx64.efi` and `EFI/systemd/`, and removes the UKIs of removed kernels.

GRUB stays installed but unused: the `grub2-efi-x64` package owns `grubx64.efi`, so removing it
would delete systemd-boot from that path. Every GRUB update copies GRUB back to `grubx64.efi`;
the hook replaces it again before dnf exits. A systemd-boot update is signed and copied the same
way.

If the hook fails, dnf ends with an error naming `99-uki-restore.actions`, and `grubx64.efi` may
be GRUB again: re-run `./install` before rebooting. If `/etc/mok/MOK.key` is gone, restore
`/etc/mok` from a backup first: without the key, `./install` generates a new one, which takes
another enrollment in MokManager. A plain `rpm -U` or `dnf --noplugins` skips the hook:
`./verify` notices GRUB back at `grubx64.efi`, and a systemd-boot update left unsigned while the
older signed copy keeps booting; `./install`, or the next dnf run, repairs either.

GNOME Software hides a hook failure. Installing an app, it says "Unable to install" with only an
exit code in the details, though the app did install; after an offline update it reports
success. The hook's own lines are in `journalctl -u dnf5daemon-server` and, for an offline
update, `dnf5 offline log`; `sudo ./verify` tells whether anything needs fixing.

## Further Steps

After confirming the system boots correctly, harden the firmware:

### 1. Enable Secure Boot

Re-enable Secure Boot in UEFI firmware settings. On the next boot, shim verifies
systemd-boot's MOK signature, and systemd-boot loads MOK-signed UKIs. If the system
boots, the verified chain is active.

This is the step that closes the loop opened in "Installation": you booted the new chain once
with Secure Boot off to prove the UKI itself works, so anything that fails now is a signature
problem, not a boot chain problem.

### 2. Password-protect the UEFI firmware

**This is the control that covers everything below shim.** The signed chain starts at shim:
shim verifies systemd-boot, systemd-boot verifies the UKI. Nothing verifies the firmware
itself, its option ROMs, or the Secure Boot configuration. An attacker who reaches the
firmware setup menu can turn Secure Boot off, change the boot order, or enroll her own key —
and once she controls `db`, "is it signed?" stops being a meaningful question, because she
decides what counts as signed.

A UEFI administrator password is what keeps her out of that menu. Set a strong one.

Note that this is an *administrative* control, not a cryptographic one — it depends on the
firmware enforcing it. Sealing the disk key to the TPM would enforce the same boundary
cryptographically; why this project doesn't, and what it would cost, is in "TPM2 and this
setup" below.

### 3. Disable booting from removable devices

An attacker who can boot from USB can access the ESP or enroll their own MOK keys.
Disable USB/optical boot in UEFI settings.

**If you also lock the boot order** (ThinkPads: Startup → Boot Order Lock), first make sure
"Fedora" is at the top of the firmware's own boot list. A lock set earlier, before Fedora was
installed, keeps "Fedora" out of that list: see
["The firmware skips the Fedora boot entry"](#the-firmware-skips-the-fedora-boot-entry).

## Day-to-day operations

### Changing kernel parameters

With GRUB you would edit `GRUB_CMDLINE_LINUX_DEFAULT` and run `update-grub`. Here the
equivalent is editing `/etc/kernel/cmdline` and rebuilding the UKIs — the command line
is baked into each signed UKI, so editing the file alone changes nothing until rebuild.

1. Edit the command line:

   ```bash
   sudo vim /etc/kernel/cmdline
   ```

   The file is a single line containing the *complete* command line, including `root=`.
   Unlike `GRUB_CMDLINE_LINUX_DEFAULT` (which GRUB appended to an auto-generated
   prefix), there is no auto-generated part here — append your parameter to the
   existing line, don't replace it.

2. Rebuild all UKIs:

   ```bash
   sudo ./rebuild-ukis
   ```

3. Verify the new parameter was baked into the UKIs on the ESP, then reboot:

   ```bash
   sudo bootctl list
   # Each entry's "options:" line should show the new parameter.
   ```

4. After reboot, confirm the running kernel received it:

   ```bash
   cat /proc/cmdline
   ```

Note: with Secure Boot enabled there is no boot-time command-line editing (the way
GRUB's `e` key allowed) — the command line is part of the signed UKI. This is exactly
the Evil Maid hole this setup closes; a one-off temporary parameter requires editing
`/etc/kernel/cmdline` and rebuilding, then reverting the same way.

### Rebuilding all UKIs

Rebuild all UKIs whenever you change anything that is baked into them:

```bash
sudo ./rebuild-ukis
```

This runs `kernel-install add` for every installed kernel, which drives the whole
pipeline per kernel: dracut builds a fresh initrd, ukify packs kernel + initrd +
command line into a UKI, the UKI is signed with your MOK key and installed to the ESP.

`sudo ./install` finishes by doing exactly this, so a re-run of the installer also
brings every UKI up to date. `rebuild-ukis` is the faster, narrower tool when
rebuilding is all you need — it skips the package installs and the command-line
prompt.

**What requires a rebuild:**

- `/etc/kernel/cmdline` — the kernel command line
- `/etc/kernel/uki.conf` — ukify settings, including the signing key/cert
- `/etc/crypttab` — dracut copies it into the initrd, so an edit here does nothing at boot
  until you rebuild
- your **block-device layout** — dracut freezes the host's LUKS UUIDs, LVM names, MD UUIDs
  and root device into the initrd at build time. Re-creating a LUKS container, moving root
  or renaming a volume group needs a rebuild even if you edited no config file at all
- `/etc/dracut.conf` and `/etc/dracut.conf.d/*.conf` — module and driver selection
- `/etc/mdadm.conf` or `/etc/mdadm/mdadm.conf` (MD RAID), `/etc/lvm/lvm.conf` (LVM),
  `/etc/suspend.conf` (resume device)
- `/etc/vconsole.conf` and `/etc/locale.conf` — keymap and font for the passphrase prompt
- `/etc/os-release` — frozen into the UKI's `.osrel` section, which is what `bootctl list`
  reports and what systemd-boot sorts the menu by (see the `uname -r` FAQ below)

`/etc/fstab` is **not** in this list: it is read from the real root filesystem at boot, not
baked in, so editing it needs no rebuild.

One `/etc/crypttab` gotcha while you are in there: dracut keeps an entry only if that
device is a LUKS device **on this machine at build time**. An entry for a disk that is
absent or not yet formatted is dropped from the initrd silently — mark it
`x-initrd.attach` if it has to be unlocked during early boot.

Since these are host-only inputs baked in at build time, **the running system's copy is
irrelevant at boot**. If you edit `/etc/crypttab` and reboot without rebuilding, the
initrd still carries the old one — a common way to end up unable to unlock the root
device.

> **`sudo dracut -f` is not enough.** It regenerates `/boot/initramfs-*.img`, which nothing
> in this boot chain reads: systemd-boot loads the UKI, and the only initrd that matters
> is the copy embedded inside it. Always go through `rebuild-ukis` (or `kernel-install
> add`) so the initrd is repacked *and* re-signed.

After rebuilding, run `sudo ./verify` and confirm the UKI timestamps in the ESP moved
before you reboot:

```bash
ls -l --time-style=full-iso "$(bootctl --print-esp-path)/EFI/Linux/"
```

### Selecting an older kernel

systemd-boot presents a boot menu with all available UKIs. Hold **Space** during boot
(or set a timeout in `ESP/loader/loader.conf`) to access the menu and select an older
kernel.

### Customizing systemd-boot

systemd-boot's configuration lives at `ESP/loader/loader.conf`. See `loader.conf(5)` for
options including timeout, default entry, and console mode.

### Deleting an enrolled MOK whose certificate you no longer have

`mokutil --delete` wants the key's `.der` certificate, which is often gone with the disk of an
earlier install, while the key is still enrolled in the firmware. Export it from there:

```bash
mkdir ~/mok-export && cd ~/mok-export
mokutil --export                       # writes MOK-0001.der, MOK-0002.der, ...

# which file is which key
for f in MOK-*.der; do
  echo "== $f"
  openssl x509 -inform DER -in "$f" -noout -subject -dates -fingerprint -sha1
done

# the key this setup uses now: never delete this one
sudo openssl x509 -inform DER -in /etc/mok/MOK.der -noout -fingerprint -sha1

sudo mokutil --delete MOK-0002.der     # the one to delete; asks for a one-time password
mokutil --list-delete                  # what is queued
```

Reboot and confirm in MokManager: Delete MOK → Continue → Yes → the password. Changed your mind
before the reboot? `sudo mokutil --revoke-delete`.

- **Keep the key this setup uses.** Without it, shim refuses systemd-boot and your UKIs while
  Secure Boot is on.
- **Leave "Fedora Secure Boot CA" alone.** It is shim's own certificate, built into the shim
  binary, so there is nothing to delete.
- **Check that the machine boots through "Fedora" first**, as `./verify` does: a pending delete
  needs MokManager, just like an enrollment
  (["The firmware skips the Fedora boot entry"](#the-firmware-skips-the-fedora-boot-entry)).

`sudo mokutil --reset` needs no certificate, but it removes every enrolled MOK, this setup's
included.

## Disk unlock passphrase prompts

Your root filesystem is encrypted, so early boot asks for the LUKS passphrase. Mistype it
and you should get another go. How many goes you get is set by the `tries=` option in the
options field of `/etc/crypttab`:

```
luks-<uuid> UUID=<uuid> none discard,x-initrd.attach,tries=5
```

The default is `tries=3` — three prompts — and `tries=0` means "keep asking indefinitely".
Anaconda writes no `tries=` (its options are `discard,x-initrd.attach`), so a default install
gets three; add `tries=` at the end and keep the rest. Because
`/etc/crypttab` is baked into the signed UKI, an edit here does nothing until you rebuild
(see "Rebuilding all UKIs" above):

```bash
sudo ./rebuild-ukis
```

One trap: if `/etc/crypttab` has a TPM2, FIDO2 or PKCS#11 token configured, a token that
*fails* also eats one attempt on its way down to the passphrase prompt — so a token plus the
default `tries=3` leaves you two tries. (This project doesn't use the TPM at all; see "TPM2 and
this setup" below.)

### Raising it — including to `tries=0` — does not weaken this setup

Worth spelling out, because "unlimited passphrase attempts" sounds like it must be a
downgrade. It isn't, for four reasons:

- **LUKS has no lockout.** Nothing is recorded anywhere on a wrong guess; the counter lives
  inside one process and dies with it. **Ctrl+Alt+Del puts an attacker back at attempt #1 for
  free** — and on this boot chain that costs about 5–7 seconds, since there is no GRUB, no
  menu delay by default, and the UKI goes straight to the passphrase prompt. A cap you reset
  by rebooting is not a cap.
- **The real defence is the key derivation cost.** `cryptsetup` tunes Argon2id to roughly two
  seconds per attempt, and it is deliberately memory-hard so it can't be parallelised
  cheaply. That cost is charged per attempt and is identical at `tries=3` and `tries=0`.
- **Someone guessing at your keyboard is limited by typing, not by us.** A real passphrase
  takes ~10 s to enter, capping a human at five or six guesses a minute. `tries` shifts that
  by a factor of about three — around 1.6 bits, roughly an eighth of one extra passphrase
  word.
- **A serious attacker never uses the prompt.** With physical access they copy the LUKS
  header off the disk and attack it offline, on hardware of their choosing. Nothing in
  `/etc/crypttab` reaches that.

What `tries=` is genuinely for is making sure a boot *terminates* — so a machine nobody is
sitting at surfaces a failure instead of waiting forever for a prompt no one will answer.
That makes the choice situational rather than a security trade-off:

- **A laptop or desktop you sit in front of** → `tries=0` is a sensible choice.
- **Remote or headless** → keep a bound, so a failure lands somewhere you can reach it.

Either way you keep the ability to fail: only a *wrong passphrase* becomes unlimited. Real
errors — a corrupt LUKS header, no passphrase keyslot, a busy device — still fail
immediately whatever `tries=` says, so the boot still stops rather than looping forever.

Be aware that a stopped boot does not necessarily *look* like an error. If the graphical
splash is still up it is not torn down, so what you see may be an endless spinner rather
than any message. **Press Esc** to switch the splash to its text view and see what actually
happened.

`install` deliberately does **not** set `tries=` for you. Fedora's default works, and quietly
widening an authentication bound that nobody asked to widen is not this project's call to
make. The mechanics, with source references, are in [design/research.md](design/research.md)
under "LUKS passphrase retries"; the reasoning behind `tries=0` being safe is in
[design/decisions.md](design/decisions.md), `D_luks_tries`.

## Wiping the machine

Before you wipe the disk, to reinstall, switch distributions or give the machine away, delete
your MOK from the firmware. Its enrollment is stored in NVRAM, which wiping the disk does not
touch, so shim would keep booting anything signed with it, by anyone who still has a copy.

1. **Back up what you want to keep** to an encrypted medium, above all `~/.ssh`. If the
   machine runs sshd, also its host keys `/etc/ssh/ssh_host_*`, copied as root: they are the
   machine's SSH identity, and with them back, clients that connected before get no "REMOTE
   HOST IDENTIFICATION HAS CHANGED" warning. Leave `/etc/mok` out: the next install generates a new key, and after step 3 the old one signs
   nothing this machine boots. If you added kernel parameters to `/etc/kernel/cmdline`, write
   them down; copy the parameters, not the file, because the new disk's UUIDs differ.
2. **Queue the deletion.** mokutil asks for a one-time password, as at enrollment:

   ```bash
   sudo mokutil --list-enrolled --short   # what is enrolled
   sudo mokutil --delete /etc/mok/MOK.der # add /etc/pki/akmods/certs/public_key.der if listed
   ```

   The list also shows "Fedora Secure Boot CA". That is shim's own certificate, built into the
   shim binary, so there is nothing to delete. For any other key whose certificate you no longer
   have, [export it first](#deleting-an-enrolled-mok-whose-certificate-you-no-longer-have).
3. **Reboot and confirm in MokManager:** Delete MOK → Continue → Yes → the password. From
   then on, the installed system no longer boots: shim refuses systemd-boot with "Security
   Violation". So do this last, right before booting the installer. To boot from its USB,
   re-enable [booting from removable devices](#3-disable-booting-from-removable-devices) in
   the firmware for the install, then disable it again.

Forgot something? Until you wipe the disk, your data is still on it. Boot a trusted Fedora live
USB and unlock the disk as in [the safe recovery path](#the-safe-recovery-path-secure-boot-stays-on),
then copy the files off; no chroot is needed. Do not turn Secure Boot off to boot the old
system instead. Giving the machine away? Also remove the
[firmware password](#2-password-protect-the-uefi-firmware).

After reinstalling Fedora, run `restorecon -Rv ~/.ssh` once `~/.ssh` is back: files moved or
extracted into place can carry the wrong SELinux label, and sshd then ignores
`authorized_keys`. Put the host keys back as root, the private `ssh_host_*_key` files mode
0600 (sshd ignores one others can read), then run `sudo restorecon -Rv /etc/ssh` and
`sudo systemctl restart sshd`: until it restarts, sshd keeps the keys it generated at its first
start. If you set this project up again, `./verify` check 18 confirms that no old
key is still enrolled.

## Recovery

Something is broken — the machine won't boot, the boot order changed, or a firmware
setting is different after the machine was unattended. **Before you touch anything,
triage:** was the machine ever out of your control, or can't you be sure? If so, treat it
as possible tampering and use the safe path below — it recovers a benign failure and a
malicious one exactly the same way. Take the fast path only when you *know* the machine
has stayed under your control.

> The rule underneath every procedure here — and the reason the one fast path below is
> fenced off so tightly: **never disable Secure Boot to recover, and
> never type your LUKS passphrase into a system you booted by an untrusted path.** A
> tampered UKI can only run with Secure Boot off — and once it runs it captures your
> passphrase, after which no rebuild helps. Recover under a trusted kernel with Secure
> Boot **on**.

### The safe recovery path (Secure Boot stays on)

Every procedure below starts by booting a **trusted, Microsoft-signed** binary, so Secure
Boot never has to come off. There are two options, and they differ in *where you land* —
which decides whether you can run `./verify` / `./install` directly or must `chroot` first:

- **Firmware "boot from file" → your installed system.** In UEFI setup, browse to
  `\EFI\fedora\shimx64.efi` and launch it. Shim is Microsoft-signed, boots under Secure
  Boot, and chainloads systemd-boot → your UKI — you land in your **normal installed
  system** (you type your LUKS passphrase at boot, under a signature-verified kernel, so
  it's safe). `./verify`, `./install`, `mokutil` and `efibootmgr` all run **directly, no
  chroot**. Prefer this whenever your firmware offers it.
- **A trusted Fedora live USB → a separate OS.** Its shim is also Microsoft-signed and
  boots under Secure Boot, but you land in the **live environment**, not your install —
  your `/etc/mok`, `/etc/kernel` and packages are not the running root. Before `./verify`
  or `./install` mean anything you must unlock LUKS and `chroot` into the installed system
  (below). Use this if your firmware has no boot-from-file option, or if you suspect the
  ESP itself was tampered with (a live USB never touches the on-disk shim).

> **⚠️ "Trusted" means the whole stick, not just its signature.** Secure Boot verifies only
> the USB's bootloader and kernel — the live filesystem, its init scripts, and everything
> the session runs are **unsigned**. A stick an attacker slipped a boot script onto runs
> their code the moment you boot it, and then unlocking LUKS hands them your passphrase:
> game over, exactly as if you'd booted a tampered UKI. Unless you are certain the stick was
> never out of your control, **re-download the ISO and re-flash it on a computer you still
> trust** before using it here.

**Chroot into the installed system** (live-USB path only — skip it entirely if you booted
via boot-from-file, since you're *already* in the installed system):

```bash
sudo cryptsetup open /dev/nvme0n1p3 root     # unlock LUKS (your root partition)
sudo mount /dev/mapper/root /mnt
sudo mount /dev/nvme0n1p1 /mnt/boot/efi      # the ESP
for d in dev proc sys run; do sudo mount --rbind /$d /mnt/$d; done
sudo chroot /mnt
```

Unlocking LUKS here is safe **on a trusted stick** — no attacker code ran (the live kernel
*and* the stick's files are trusted). Inside the chroot, `./verify`, `./install`, `mokutil`
and `kernel-install` act on the installed system exactly as they would natively. The
scenario sections below build on this path.

### System won't boot

Broken UKI, corrupted signed binary, or a misconfigured boot chain. **Default recovery —
Secure Boot stays on:**

1. Boot via the **safe recovery path** above. Note that shim boot-from-file re-runs the very
   chain that just failed, so it only helps when *something* in that chain still boots — a
   second UKI you can pick from the systemd-boot menu, say. If systemd-boot itself is broken,
   or every UKI is, go straight to the trusted live USB.
2. Run `sudo ./verify` to diagnose what's broken. (Live USB? `chroot` first — see above;
   boot-from-file lands you in the installed system, so run it directly.)
3. Re-run `sudo ./install` — it is idempotent and rebuilds/re-signs everything.
4. Reboot into the restored chain.

> **⚡ Fast path — only if the machine has stayed under your control the whole time** (e.g.
> a UKI you just built yourself broke, and the machine never left your sight since): you
> may disable Secure Boot, run `sudo ./verify; sudo ./install`, then re-enable Secure
> Boot.
>
> **If you cannot be certain the machine was unattended, do not do this.** With Secure Boot
> off nothing verifies the UKI, so a tampered one boots silently and captures your LUKS
> passphrase — and re-running `./install` from that booted system merely re-signs the
> attacker's artifacts. **At that point your system is permanently compromised even with
> Secure Boot back on: attacker code has already run and your secrets are exposed. Game
> over — no rebuild or re-sign undoes it.** When in doubt, use the default path above.

### Recovering from an NVRAM reset

If the firmware's NVRAM is reset — clearing all UEFI boot entries (a "load setup defaults",
some firmware updates, a CMOS-battery replacement) — the "Fedora" entry that pointed at shim
is gone. The firmware then boots `EFI/BOOT/BOOTX64.EFI`, which on Fedora is shim with its
fallback: it recreates the "Fedora" entry from `EFI/fedora/BOOTX64.CSV` and boots on through
shim → systemd-boot → UKI. **There is nothing for you to do.** On a machine with a TPM you see a
blue "Boot Option Restoration" countdown, then a reset. If that screen comes back on every
boot, the firmware is not keeping the entry: see the next section.

If the machine does not boot after a reset, recover by hand as below. **The signed binaries on
the ESP are untouched — only the boot-entry variable was lost.** So recovery is just recreating
that one entry, and it *never* requires disabling Secure Boot.

> **⚠️ Do not "fix" this by disabling Secure Boot and booting the installed system.**
> With Secure Boot off nothing verifies the UKI, so a tampered one boots silently — exactly
> the Evil Maid attack this setup prevents. An attacker with physical access can *deliberately*
> clear NVRAM and plant a malicious UKI, betting you'll disable Secure Boot to recover and thus
> run their payload — and once it has run, no rebuild or re-sign undoes it (see the fast-path
> warning above). Always recover from a trusted binary (shim, or trusted external media) with
> Secure Boot left **on**.

**Recovery — Secure Boot stays on:**

1. **Boot via the safe recovery path above** — shim boot-from-file (`\EFI\fedora\shimx64.efi`)
   lands you in the installed system directly; a live USB requires the unlock-and-`chroot`
   step first. Either way, the `efibootmgr`/`mokutil` commands below then act on the
   installed system.

2. **Recreate the boot entry.** Once booted:

   ```bash
   esp=$(bootctl --print-esp-path)          # usually /boot/efi
   findmnt -no SOURCE "$esp"                 # e.g. /dev/nvme0n1p1  → disk /dev/nvme0n1, part 1
   sudo efibootmgr -c -d /dev/nvme0n1 -p 1 -L "Fedora" -l '\EFI\fedora\shimx64.efi'
   ```

   No loader arguments are needed — shim finds `grubx64.efi` next to itself. (Re-running
   `./install` is *not* the fix: it never creates boot entries, and re-signing is unnecessary
   because the ESP binaries survived the reset.)

3. **Reboot.** The firmware boots the "Fedora" → shim → systemd-boot → UKI chain again.

**If the reset also wiped the enrolled MOK** (a full NVRAM wipe, not just the boot order —
symptom: shim boots but then refuses to load systemd-boot), re-enroll the key and confirm it in
MokManager on the next reboot:

```bash
sudo mokutil --import /etc/mok/MOK.der   # set a one-time password; enroll on reboot
```

### The firmware skips the Fedora boot entry

Symptoms, one or more of:

- a blue "Boot Option Restoration" / "Boot Option Restored" screen on every boot;
- "MokManager is missing on removable media" when a MOK request is pending, then a reset;
- "Fedora" missing from the firmware's boot menu, though `efibootmgr` lists it;
- `BootCurrent` in `efibootmgr` is a generic disk entry such as "NVMe0", not "Fedora"; `./install`
  and `./verify` warn about it.

The firmware boots the disk's generic `EFI/BOOT/BOOTX64.EFI` instead. The machine still starts,
through the same signed chain, but no MOK can be enrolled or deleted that way: Fedora ships
MokManager in `EFI/fedora/` only.

**On a ThinkPad, look for Boot Order Lock**: when on, it keeps new entries out of the boot list.

1. Press F1 at the Lenovo logo; set Startup → Boot Order Lock to Disabled; save with F10.
2. Boot. The blue screen shows once more, and this time the "Fedora" entry stays.
3. Check that `BootCurrent` in `efibootmgr` is now "Fedora", also after a full power-off.
4. Turn the lock back on if you want it, with "Fedora" at the top of Startup → Boot.

**If a MOK request is pending, deal with it first**: until then every boot through the generic
entry ends in the reset, before shim gets to restore "Fedora". Not rebooted yet? Cancel it with
`sudo mokutil --revoke-import`. Otherwise finish it: the request is in NVRAM, so any
shim with MokManager beside it can do that. Pick "Fedora" in the boot menu if it is there,
otherwise boot a Fedora live USB (allow USB boot for that one boot). MokManager opens and offers
the enrollment; then follow the steps above.

### If you suspect tampering (Evil Maid)

A wiped MOK, an unexpectedly-unbootable machine, or a changed firmware setting after the
machine was left unattended can all be signs of physical tampering — though each also has
benign causes (a dead CMOS battery or a firmware update wipes NVRAM too). You can't tell which
from the symptom alone, so if the machine was out of your control, recover cautiously.

**What a tampered ESP can and cannot do.** The ESP is unencrypted, so an attacker with physical
access can rewrite all of it. Your MOK **private key** lives at `/etc/mok/MOK.key` on the
LUKS-encrypted root, so without your passphrase the attacker cannot forge a systemd-boot or UKI
that your enrolled MOK accepts: **the chain this project installed cannot be altered.** But
shim also trusts Fedora's own key and the firmware's Microsoft CAs, and the firmware trusts any
Microsoft-signed shim. So an attacker who rewrites the ESP can put a *different*, fully signed
chain in its place — stock Fedora GRUB back at `grubx64.efi`, another distribution's shim at
`shimx64.efi` — and boot their own initrd with a fake passphrase prompt (see Known Limitations).
**A tampered ESP is therefore not inert**, and it is exactly why this section says live USB rather
than boot-from-file: only replacing the binaries removes a planted chain, which is what "Clean
rebuild" below does.

**The one rule that matters: protect the passphrase above all else.**

> **⚠️ The chapter rule applies with full force here:** never disable Secure Boot to recover,
> and never type your LUKS passphrase into a system you booted by an untrusted path. Wiping and
> re-signing the ESP restores the *machine*; nothing restores a passphrase an attacker already
> captured. Unlock LUKS only under a *trusted* kernel (external media), Secure Boot **on**.

**Minimal safe recovery** (restores security; a tampered UKI still won't boot):

1. Boot a **trusted** Fedora live USB — its shim is Microsoft-signed, so it boots under Secure
   Boot. (A tampered ESP is why this path *requires* external media, not the on-disk shim.)
2. Unlock LUKS and `chroot` into the installed system — the recipe under "The safe recovery
   path" above (safe: no attacker code ran, so your passphrase is fine to type).
3. Re-enroll your key and recreate the boot entry — the two commands from the NVRAM-reset
   section above (`mokutil --import /etc/mok/MOK.der`, `efibootmgr -c … shimx64.efi`).

**Clean rebuild** — belt-and-suspenders, recommended when the machine was unattended and the
cause is unexplained. It removes any planted binary outright (rather than relying on rejection),
including the one case rejection misses: an *old, Microsoft-signed-but-vulnerable* shim/grub
planted for a downgrade attack. From the trusted live USB, LUKS unlocked, chrooted, Secure Boot
left on throughout:

1. **Wipe the ESP.** Single-boot: reformat it — `sudo mkfs.vfat -F32 /dev/…pN` — then remount.
   Dual-boot or a shared ESP: do **not** reformat (you would destroy other OSes' loaders and
   fwupd capsules); instead delete only the directories Fedora and this project write,
   `EFI/fedora`, `EFI/systemd`, `EFI/BOOT`, `EFI/Linux`.
2. **Reinstall the trusted binaries** — the shim and GRUB packages copy theirs back to the ESP
   — and re-run this project's installer:

   ```bash
   sudo dnf reinstall shim-x64 grub2-efi-x64 systemd-boot-unsigned
   sudo ./install
   ```

   `./install` also rebuilds a UKI for every installed kernel, replacing the ones the wipe
   deleted; `bootctl list` should show them all.
3. **Factory-reset the firmware** to clear attacker-set firmware settings (rogue boot entries, a
   firmware password set to lock you out, altered Secure Boot config), then re-set *your* own
   firmware password.

**Know the limit.** This cleans everything *at and above the ESP*. It does **not** address a
firmware/SMM implant (which needs a vendor firmware reflash) or hardware implants — a far higher
bar than the initrd-tampering Evil Maid attack this project targets. If you are a target at that
level, you want hardware attestation, not this guide.

## TPM2 and this setup

Nearly every machine this project targets has a TPM 2.0 chip, and "seal the disk key to the
TPM so it unlocks by itself" is the single most common thing people want to bolt onto a setup
like this one. It is worth being precise about what that would and would not buy you.

### Secure Boot and TPM 2.0 are not the same thing

The two are routinely conflated, and most confusion about this project traces back to that.
They are independent mechanisms solving different problems: you can have either, both, or
neither.

**Secure Boot decides whether code may run. The TPM records what ran.** Secure Boot is a gate
that refuses; the TPM is a tamper-evident logbook attached to a safe.

| | Secure Boot | TPM 2.0 |
|---|---|---|
| **What it is** | Firmware code plus NVRAM variables (`PK`, `KEK`, `db`, `dbx`) — no chip needed | A separate chip, or an enclave inside the CPU |
| **What it does** | Checks a binary's signature before executing it | Records hashes of what executed into PCRs; holds secrets it releases only under a matching PCR state |
| **When it acts** | *Before* execution | *After* execution |
| **How it enforces** | Refuses to run the binary | Withholds a secret. It never stops anything from running |
| **What it verifies** | The **signer** — "is this signed by a key I trust?" | The **bytes** — "is this the exact image that was measured?" |
| **Root of trust** | Whoever controls `db`: Microsoft's CA, plus your own MOK via shim | The chip itself — PCRs can only be *extended*, never written |
| **Failure mode** | Fails closed and loudly: the machine will not boot | Boots normally, just declines to unseal — you get a recovery prompt |
| **Recovery** | Boot trusted external media and re-sign or replace the rejected binary — **not** by switching Secure Boot off; see "Recovery" above | Enter the recovery key or passphrase |

Three consequences are worth internalizing:

- **The TPM is passive.** A machine whose PCRs hold completely unexpected values still boots
  perfectly normally. Measurements do nothing at all unless something *asks* the TPM for a
  sealed secret. Secure Boot is unconditional by comparison — it fires on every binary in the
  chain whether you want it to or not.
- **Signer versus bytes is a real gap, not a technicality.** Secure Boot will happily boot a
  UKI *you* signed six months ago, carrying a kernel whose vulnerabilities are now published.
  The signature is genuinely valid.
- **They fail in opposite directions.** Secure Boot breaking is immediate and obvious, and you
  fix it by booting trusted media and re-signing what it rejected. A TPM seal breaking is
  silent, and it breaks for reasons that have nothing to do with an attack: a BIOS update, a
  `dbx` revocation pushed by `fwupd`, a new GPU, a Secure Boot certificate rotation.

They touch in exactly one place. **PCR 7 is where the TPM records the Secure Boot
configuration** — the `SecureBoot` flag, the contents of `PK`, `KEK`, `db` and `dbx`, and which
certificate authorized each binary. That is how a TPM can attest whether Secure Boot was even
switched on. It is also the most fragile register of the set, for reasons catalogued in
[`design/ideas/tpm2-auto-unlock.md`](design/ideas/tpm2-auto-unlock.md).

### Does this setup use the TPM? No.

Nothing in `install`, `verify` or `rebuild-ukis` touches the TPM. The chain is
**firmware → shim → systemd-boot → UKI**, and every link is checked by *signature*: shim
verifies systemd-boot against your MOK, systemd-boot verifies the UKI against your MOK. No
PCR is read, nothing is sealed, and no TPM state has to stay stable for the machine to boot.

That is a deliberate property rather than an omission, and it is worth knowing what it gets
you:

- **It works on machines with no TPM at all**, and on machines whose TPM has been cleared,
  reset or replaced.
- **Firmware updates cannot lock you out.** Every one of the non-attack PCR changes listed
  above — BIOS update, `dbx` push, certificate rotation, new GPU — would break a sealed key.
  None of them affects a signature check.
- **`sudo ./rebuild-ukis` is free.** Rebuilding is this project's standard remedy for
  anything baked into a UKI — kernel parameters, `/etc/crypttab`, dracut configuration. If
  the disk key were sealed to the UKI's measurement, every rebuild would invalidate it.
- **The disk key stays in your head.** Someone who steals the machine has ciphertext and
  nothing else.

The cost is the obvious one: your LUKS passphrase is the only thing that opens the disk, and
you type it at every boot.

### Would adding TPM2 make it more secure?

Partly — and less than most people expect, because it improves a different axis than the one
this project is built on.

Given the split above, the Evil Maid case resolves quickly: **prevention fires first.** She
swaps the initrd, shim rejects the image on its signature, and the boot stops before any TPM
policy is ever consulted. A seal would only have declined to unseal *after* letting the
tampered image run — so adding one changes nothing about that attack. (Against a whole
*replacement* chain, the limit under "Known Limitations", a seal alone does not help either: the
attacker wants your typed passphrase, not the TPM's key. Only a TPM that proves the chain to you
before you type would; that is a brainstorm in `design/ideas/replacement-chain.md`.)

Two gaps would genuinely close, though, and they deserve naming honestly:

- **Rollback** — the signer-versus-bytes gap above, made concrete. An attacker who can write
  to your ESP restores an older UKI that you signed yourself; the signature is valid and the
  machine boots it. A key sealed to PCR 11, which measures the UKI's actual contents, would
  not unseal for that image.
- **Firmware tampering.** Everything below shim sits outside the signed chain: the firmware
  itself (PCR 0), option ROMs (PCR 2) and the Secure Boot configuration (PCR 7). This
  project's answer is the **UEFI setup password** — see "Further Steps" above for why that
  boundary matters. A PCR seal would enforce the same boundary cryptographically rather than
  administratively.

And one clear loss, if the TPM *replaces* the passphrase rather than joining it:

- **Auto-unlock moves the disk key out of your head and into the machine.** Today, whoever
  takes the laptop has nothing to work with. With auto-unlock they hold the key, the lock and
  unlimited time, and the whole question reduces to whether the sealing policy and the TPM
  hold up. That is a far larger and far less well-understood attack surface — bus sniffing
  between the CPU and a discrete TPM, TPM reset attacks, firmware that reports false PCR
  values (CVE-2023-30633 was exactly that), and policy bugs where the key remains available
  after the initrd hands off (CVE-2026-32606 in IncusOS was exactly that). Against a stolen
  powered-off machine you land at roughly parity with a passphrase; against the Evil Maid you
  have handed her something she did not have before.

The honest summary: **TPM measurement as defence in depth is a modest but real improvement.
TPM auto-unlock as a passphrase replacement is a convenience feature with a security cost,
and that cost lands squarely inside this project's threat model.** If you want both
properties, the thing to ask for is `systemd-cryptenroll --tpm2-with-pin` — a secret you know
*plus* a boot chain the TPM checks. It is strictly stronger than a passphrase alone, but it
is not auto-unlock and will not save you any typing.

There is a mundane cost too: a TPM2 credential that *fails* eats one of your passphrase
retries on the way down to the prompt. With a token enrolled and the default `tries=3` you
get **two** passphrase attempts — see "Disk unlock passphrase prompts" above.

### Please don't enroll a TPM2 keyslot by hand

Both obvious ways to do it on Fedora 45 are bad here, for opposite reasons:

- **Enroll without binding any PCRs** — which is what a bare
  `systemd-cryptenroll --tpm2-device=auto` now does, since systemd v258 stopped defaulting to
  PCR 7. It survives UKI rebuilds, but the TPM then unseals your disk key for *anything* that
  boots the machine. That downgrades "attacker must know the passphrase" to "attacker must be
  able to switch the machine on".
- **Bind the PCRs that actually protect the boot chain** (PCR 4 and/or 11) — right in
  principle, but both change whenever the UKI changes. **Every `sudo ./rebuild-ukis` breaks
  the enrollment**, and rebuilding is the standard remedy for anything baked into a UKI. You
  would be re-enrolling a LUKS keyslot after every kernel update.

### Future plans

Support is wanted, and the design work is tracked in
[`design/ideas/tpm2-auto-unlock.md`](design/ideas/tpm2-auto-unlock.md), with the supporting research in the
[`design/ideas/tpm2-auto-unlock/`](design/ideas/tpm2-auto-unlock/) folder beside it — including what each PCR
register measures and what moves it.

The intended shape is a **signed PCR policy**. `ukify --pcr-private-key` signs the *expected*
PCR 11 values at UKI build time, and `systemd-cryptenroll --tpm2-public-key` binds the LUKS
keyslot to that public key. A newly built UKI then arrives carrying its own pre-authorized
policy, so rebuilds need no re-enrollment while the boot chain stays measured — and PCR 7,
PCR 4 and PCR 2 never enter the policy at all, which sidesteps the firmware-update and
certificate-rotation lockouts entirely. Both halves already ship in Fedora 45's systemd.

It is not done yet because what remains touches LUKS keyslots, the most consequential part of
the system, where a mistake is unbootable-*and*-unrecoverable rather than merely unbootable.
It needs a second keypair with a custody story, changes to `uki.conf` and `rebuild-ukis`, a
tested decision about which boot phases to sign, and `verify` coverage guaranteeing that a
TPM2 keyslot never becomes your only way in.

Waiting costs less than it looks, because the ecosystem itself is still moving:

- **systemd changed its own default in v258** — a bare `--tpm2-device=auto` no longer binds
  PCR 7 — and upstream intends to move to signed or `pcrlock` policies.
- **Fedora's own TPM-backed encryption is still a plan.** See "Will Fedora make this
  unnecessary?" below.

Until then: keep your passphrase, and make sure you did step 2 of "Further Steps" — the UEFI
setup password is what covers this gap today.

## Will Fedora make this unnecessary?

Perhaps one day, in part. Fedora is working toward the same goal, but as of Fedora 45 a default
Workstation install still boots GRUB with an unsigned initramfs from an unencrypted `/boot`.

- **Encrypted by default, unlocked by the TPM.** In April 2023 the Workstation Working Group
  [set out a plan](https://discussion.fedoraproject.org/t/future-of-encryption-in-fedora-desktop-variants/80397)
  for the installer to encrypt systems by default. The key would sit in the TPM, "bound to the
  signatures used to sign the bootloader/kernel/initrd". The plan depends on UKIs, "since
  currently Fedora uses unsigned initrds", which is the hole this project closes. Its
  [tracking ticket](https://forge.fedoraproject.org/workstation/tickets/issues/136) moved to
  Fedora Forge in February 2026. The last progress noted there (October 2025) is btrfs fscrypt
  being upstreamed. No Fedora Change for it has been accepted yet. It differs from this project
  in two ways: it needs a TPM 2.0, so machines without one stay unencrypted by default, and it
  trusts the TPM's measurement where this project trusts your signature (see "TPM2 and this
  setup").
- **A Fedora-signed systemd-boot.**
  [OfficiallySignedSystemdBoot](https://fedoraproject.org/wiki/Changes/OfficiallySignedSystemdBoot)
  is proposed for Fedora 46 and not yet approved. If it ships, this project no longer needs to
  sign systemd-boot with your MOK and put it at `grubx64.efi`. Your UKIs are still built on your
  machine, so they still need your MOK.
- **Fedora-signed UKIs.**
  [Unified Kernel Support Phase 2](https://fedoraproject.org/wiki/Changes/Unified_Kernel_Support_Phase_2)
  ships UKIs that Fedora builds and signs, with a generic initrd. They target cloud and
  confidential-computing VMs, not a laptop whose initrd is built locally for its own disks.
- **A slim GRUB that boots only UKIs.** On 7 July 2026 FESCo
  [accepted](https://lwn.net/Articles/1085609/) a
  [separate, minimal GRUB](https://discussion.fedoraproject.org/t/f45-change-proposal-grub-efi-for-confidential-computing-self-contained/193574)
  for Fedora 45. It boots UKIs from BLS entries in sealed container images on VMs and
  confidential-computing machines. It does not replace the default GRUB. The proposal
  considered and rejected systemd-boot, and several Fedora developers objected to that choice.
  One FESCo member voted for it but wrote that Fedora "should focus on using systemd-boot
  instead".

Until one of these lands on a default desktop install, nothing in Fedora signs the initrd your
machine actually boots. This project does.

One accepted change could break this project instead of replacing it.
[BootLoaderUpdatesPhase1](https://fedoraproject.org/wiki/Changes/BootLoaderUpdatesPhase1),
accepted for Fedora 44, installs GRUB and shim under `/usr` rather than on the ESP. How they will
reach the ESP is "not yet defined": a script, a `kernel-install` verb or bootupd are the options
listed. Fedora 45 still copies GRUB to the ESP during every update of its package, and the
[dnf hook](#the-dnf-hook) relies on that copy happening during the update, so it can put
systemd-boot back right after. Each new Fedora release is checked for this before it is supported.

## Known Limitations

### An attacker who can write the ESP can replace the whole chain

This project makes the chain it installs impossible to alter: shim → systemd-boot → UKI, every
link signed with your MOK. It does not stop an attacker from replacing that chain with a
different one that is just as validly signed:

- stock Fedora GRUB put back at `EFI/fedora/grubx64.efi` — shim trusts Fedora's key, and GRUB
  boots the stock kernels and initramfs still on `/boot`;
- a boot entry for systemd-boot with a Fedora-signed kernel and the attacker's initrd;
- another distribution's Microsoft-signed shim at `EFI/fedora/shimx64.efi` — the firmware trusts
  Microsoft's third-party CA, and that shim trusts its own distribution's GRUB and kernels.

Any of them can show a fake LUKS prompt and record your passphrase. Closing them takes your own
Secure Boot keys in the firmware, or a TPM that proves the chain before you type, and this
project promises neither (see `D_evil_maid_scope` in [design/decisions.md](design/decisions.md)).

What it does do: with a firmware password set and booting from removable devices disabled (see
"Further Steps"), the attacker cannot boot their own USB stick to write the ESP. They have to
take the disk out of the machine — minutes with an M.2 slot, much harder with soldered storage.
And `sudo ./verify` afterwards flags GRUB at `grubx64.efi` and any Type 1 boot entry.

### NVIDIA and other akmods modules: their key can also sign the boot chain

If you run no third-party kernel modules, this does not apply: akmods' key is only trusted if
you enroll it.

NVIDIA's driver from RPM Fusion, and other akmods packages, build their modules on your machine
and sign them with akmods' own key, which RPM Fusion's Secure Boot howto has you enroll as a MOK.
As akmods generates that key today, it is not limited to modules: once enrolled, shim accepts it
for systemd-boot and UKIs just as it accepts your MOK. The `akmods` user, which runs the drivers'
build scripts, can read its private key. So an attacker who gets that user, without root, gets
a key that can sign a replacement for the chain this project installs. The fix, marking the key
for module signing only, is filed with akmods as
[rhbz#2592936](https://bugzilla.redhat.com/show_bug.cgi?id=2592936). Until it ships, generate
akmods' key module-only before you enroll it:

```bash
sudo dnf install akmods
sudo sed -i '/^authorityKeyIdentifier/a extendedKeyUsage                = codeSigning, 1.3.6.1.4.1.2312.16.1.2' \
    /etc/pki/akmods/cacert.config.in
sudo kmodgenca -a -f
sudo openssl x509 -inform DER -in /etc/pki/akmods/certs/public_key.der -noout -ext extendedKeyUsage
# must print: Code Signing, 1.3.6.1.4.1.2312.16.1.2
sudo mokutil --import /etc/pki/akmods/certs/public_key.der
```

Then reboot and enroll it in MokManager, as in "Installation". Shim refuses that key for
anything it boots, and the kernel still loads modules signed with it.

If you already enrolled akmods' key, first save its certificate with
`sudo cp -L /etc/pki/akmods/certs/public_key.der /root/akmods-old.der`. Then run the steps
above, and `sudo akmods --rebuild` to re-sign the modules before you reboot. That covers the
running and the default kernel; for any other installed kernel, also run
`sudo akmods --rebuild --kernels <kernel>`. Once the new key is enrolled, remove the old one with
`sudo mokutil --delete /root/akmods-old.der` and confirm in MokManager on the next boot.

### Trust dependency on Microsoft and Fedora CAs

Shim itself is verified by the UEFI firmware using Microsoft's CA. A nation-state actor
or supply-chain attacker who can sign a malicious shim could bypass the entire setup.
This project targets opportunistic Evil Maid attacks, not sophisticated targeted attacks.

### Do not remove `systemd-boot-unsigned`

`sudo dnf remove systemd-boot-unsigned` also removes `systemd-ukify`, which needs it. The
machine still boots from the UKIs it already has, but:

- **New kernels get no UKI.** kernel-install can no longer build one, and the kernel package
  hides the failure, so a new kernel never appears in the boot menu. `sudo ./verify` reports
  it.
- **Every dnf run fails, starting with the removal itself.** The dnf hook has no systemd-boot
  left to sign.

To repair it, run `sudo dnf install systemd-boot-unsigned systemd-ukify`, then
`sudo ./rebuild-ukis`. There is no tested way back to GRUB yet.

## FAQ

### `uname -r` shows an older kernel even though a newer one is installed

systemd-boot is picking the older UKI as the default. Run `sudo bootctl list` and
look at the `version:` field of each entry. If two UKIs carry **different** `version:`
strings, this is the cause.

Each UKI embeds a frozen copy of `/etc/os-release` from the moment it was built. When
`/etc/os-release` changes between two kernel installs, older and newer UKIs end up with
different version strings, and systemd-boot's sort-by-version logic can rank the older one
ahead of the newer one. This was seen on Ubuntu, when a release was relabeled LTS. Which
Fedora changes trigger it is not yet known.

Fix by rebuilding all UKIs against the current `/etc/os-release`:

```bash
sudo ./rebuild-ukis
sudo bootctl list   # the newest kernel should now show "(default)"
sudo reboot
```

After reboot, `uname -r` reports the newest kernel. See design/research.md for the full
explanation of how systemd-boot's entry comparison interacts with `.osrel` contents.

If you'd rather delete the old kernel than re-sort the menu around it, run
`sudo dnf remove kernel-core-<version>`; the dnf hook removes its UKI.

### Can I use TPM2 auto-unlock, so the disk unlocks without typing a passphrase?

Not today. This setup does not use the TPM at all, and enrolling a TPM2 keyslot by hand on
Fedora 45 either defeats the threat model or breaks on every UKI rebuild. Whether a TPM
would make the setup *more* secure has a more interesting answer than you might expect — and
there are concrete plans. Both are in "TPM2 and this setup" above.

### Why not just encrypt `/boot` instead?

It is easier to set up, but it protects less. GRUB can't sit on the encrypted disk: GRUB and the
small `grub.cfg` that tells it where `/boot` is live on the EFI System Partition, which the
firmware has to read. Shim checks GRUB's signature, but GRUB checks neither that `grub.cfg` nor
the initramfs it loads. So an attacker edits that file to boot a genuine Fedora-signed kernel
with their own initramfs, stored on the EFI System Partition, and that initramfs shows a fake
passphrase prompt. Your encrypted `/boot` is never opened.

An attacker who can write the EFI System Partition can also replace this project's chain (see
"Known Limitations"). The difference is what is left behind: here they have to put a different
chain in place, and `sudo ./verify` flags GRUB put back at `grubx64.efi` or an added boot entry.
With an encrypted `/boot`, they edit a file in the normal boot path, and nothing checks that file.

Encrypting `/boot` also costs you:

- **A weaker passphrase.** Upstream GRUB opens LUKS2 only with PBKDF2 key derivation, not the
  Argon2id your root partition uses, so the `/boot` passphrase is cheaper to brute-force.
- **A slower boot.** GRUB's unlock often takes tens of seconds, and you type the passphrase
  twice unless a key file goes into the initramfs.
- **Setup by hand.** Fedora's installer does not offer it.

This project signs instead of encrypting. After `install`, nothing on `/boot` is used to boot or
to build a UKI, so it doesn't matter that anyone can read or write it. See `D_unencrypted_boot`
in [design/decisions.md](design/decisions.md).

### This is too complex. Isn't there a simpler solution?

No — not for Linux on bare-metal x86. Everything above exists because the PC firmware trust
model leaves the initrd unsigned and hands *you* the job of closing the gap: generate a MOK,
enroll it in shim, bake the kernel+initrd+cmdline into a signed UKI, and defend that chain
across updates. There's no single switch for it.

If you want *both* safety and simplicity, the honest answer is to change the hardware: buy a
Mac and run Fedora **ARM64** inside a VM (e.g. UTM). Apple already solved the whole boot-trust
problem below your OS — the Secure Enclave, signed-boot chain, and disk encryption are the
platform's job, not yours — so the guest Linux doesn't have to. Half a joke, but genuinely
true: it *is* safer, and it *is* simpler. The catch is it's a different machine and an ARM64
userland, which isn't an option for everyone — which is exactly why this project exists.

