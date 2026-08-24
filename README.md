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

- **Ubuntu 26.04 or higher**
- **ESP at least 1 GB** (Ubuntu's default). Each UKI is ~100 MB; with 2-3 kernel versions,
  a smaller ESP risks running out of space.
- **Encrypted root filesystem (LUKS)**. The MOK private key is stored on the root
  partition. Without disk encryption, an attacker with physical access could read the key
  and sign their own binaries.
- **dracut installed**. Ubuntu 26.04 ships dracut by default. If upgrading from an older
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

Something is broken — the machine won't boot, the boot order changed, or a firmware
setting is different after the machine was unattended. **Before you touch anything,
triage:** was the machine ever out of your control, or can't you be sure? If so, treat it
as possible tampering and use the safe path below — it recovers a benign failure and a
malicious one exactly the same way. Take the fast path only when you *know* the machine
has stayed under your control.

> The rule underneath every procedure here: **never disable Secure Boot to recover, and
> never type your LUKS passphrase into a system you booted by an untrusted path.** A
> tampered UKI can only run with Secure Boot off — and once it runs it captures your
> passphrase, after which no rebuild helps. Recover under a trusted kernel with Secure
> Boot **on**.

### The safe recovery path (Secure Boot stays on)

Every procedure below starts by booting a **trusted, Microsoft-signed** binary, so Secure
Boot never has to come off. There are two options, and they differ in *where you land* —
which decides whether you can run `./verify` / `./install` directly or must `chroot` first:

- **Firmware "boot from file" → your installed system.** In UEFI setup, browse to
  `\EFI\ubuntu\shimx64.efi` and launch it. Shim is Microsoft-signed, boots under Secure
  Boot, and chainloads systemd-boot → your UKI — you land in your **normal installed
  system** (you type your LUKS passphrase at boot, under a signature-verified kernel, so
  it's safe). `./verify`, `./install`, `mokutil` and `efibootmgr` all run **directly, no
  chroot**. Prefer this whenever your firmware offers it.
- **A trusted Ubuntu live USB → a separate OS.** Its shim is also Microsoft-signed and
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
*and* the stick's files are trusted). Inside
the chroot, `./verify`, `./install`, `mokutil` and `kernel-install` act on the installed
system exactly as they would natively. The scenario sections below build on this path.

### System won't boot

Broken UKI, corrupted signed binary, or a misconfigured boot chain. **Default recovery —
Secure Boot stays on:**

1. Boot via the **safe recovery path** above (shim boot-from-file, or a trusted live USB).
2. Run `sudo ./verify` to diagnose what's broken. (Live USB? `chroot` first — see above;
   boot-from-file lands you in the installed system, so run it directly.)
3. Re-run `sudo ./install` — it is idempotent and rebuilds/re-signs everything.
4. Reboot into the restored chain.

> **⚡ Fast path — only if the machine has stayed under your control the whole time** (e.g.
> a UKI you just built yourself broke, and the machine never left your sight since): you
> may disable Secure Boot, run `sudo ./verify && sudo ./install`, then re-enable Secure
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
some firmware updates, a CMOS-battery replacement) — the machine may fail to boot: the
"Ubuntu" entry that pointed at shim is gone, and the only remaining fallback,
`EFI/BOOT/BOOTX64.EFI`, is a MOK-signed systemd-boot that the firmware rejects (it verifies
against its own db, which doesn't know your MOK).

**The signed binaries on the ESP are untouched — only the boot-entry variable was lost.** So
recovery is just recreating that one entry, and it *never* requires disabling Secure Boot.

> **⚠️ Do not "fix" this by disabling Secure Boot and booting the installed system.**
> With Secure Boot off nothing verifies the UKI, so a tampered one boots silently — exactly
> the Evil Maid attack this setup prevents. An attacker with physical access can *deliberately*
> clear NVRAM and plant a malicious UKI, betting you'll disable Secure Boot to recover and thus
> run their payload; re-running `./install` from such a booted system merely re-signs the
> attacker's artifacts. **At that point your system is permanently compromised even with
> Secure Boot back on: attacker code has already run and your secrets are exposed. Game
> over — no rebuild or re-sign undoes it.** Always recover from a trusted binary (shim, or
> trusted external media) with Secure Boot left **on**.

**Recovery — Secure Boot stays on:**

1. **Boot via the safe recovery path above** — shim boot-from-file (`\EFI\ubuntu\shimx64.efi`)
   lands you in the installed system directly; a live USB requires the unlock-and-`chroot`
   step first. Either way, the `efibootmgr`/`mokutil` commands below then act on the
   installed system.

2. **Recreate the boot entry.** Once booted:

   ```bash
   esp=$(bootctl --print-esp-path)          # usually /boot/efi
   findmnt -no SOURCE "$esp"                 # e.g. /dev/nvme0n1p1  → disk /dev/nvme0n1, part 1
   sudo efibootmgr -c -d /dev/nvme0n1 -p 1 -L "Ubuntu" -l '\EFI\ubuntu\shimx64.efi'
   ```

   No loader arguments are needed — shim finds `grubx64.efi` next to itself. (Re-running
   `./install` is *not* the fix: it reuses this entry rather than creating it, and re-signing is
   unnecessary because the ESP binaries survived the reset.)

3. **Reboot.** The firmware boots the "Ubuntu" → shim → systemd-boot → UKI chain again.

**If the reset also wiped the enrolled MOK** (a full NVRAM wipe, not just the boot order —
symptom: shim boots but then refuses to load systemd-boot), re-enroll the key and confirm it in
MokManager on the next reboot:

```bash
sudo mokutil --import /etc/mok/MOK.der   # set a one-time password; enroll on reboot
```

(Automatic self-recovery — shim placed at `EFI/BOOT/` so the firmware fallback itself boots
under Secure Boot — was considered and deliberately not implemented; the manual recovery above
is the supported path. See `DECISIONS.md` for the rationale.)

### If you suspect tampering (Evil Maid)

A wiped MOK, an unexpectedly-unbootable machine, or a changed firmware setting after the
machine was left unattended can all be signs of physical tampering — though each also has
benign causes (a dead CMOS battery or a firmware update wipes NVRAM too). You can't tell which
from the symptom alone, so if the machine was out of your control, recover cautiously.

**Why a tampered ESP is not, by itself, dangerous.** The ESP is unencrypted, so an attacker
with physical access can rewrite all of it. But your MOK **private key** lives at
`/etc/mok/MOK.key` on the LUKS-encrypted root — so without your passphrase the attacker cannot
read it, cannot forge a systemd-boot or UKI that your enrolled MOK will accept, and cannot sign
for the firmware db either. **With Secure Boot on and only your MOK enrolled, a tampered ESP is
inert** — shim rejects anything not signed by your key. The defense holds even if the whole ESP
was rewritten.

**The one rule that matters: protect the passphrase above all else.**

> **⚠️ Never disable Secure Boot to recover, and never type your LUKS passphrase into a system
> you booted by an untrusted path.** If a tampered UKI ever runs (which requires Secure Boot
> off), it captures your passphrase — and then no ESP rebuild helps, because the attacker has
> your disk key. Always unlock LUKS under a *trusted* kernel (external media) with Secure Boot
> **on**.

**Minimal safe recovery** (restores security; a tampered UKI still won't boot):

1. Boot a **trusted** Ubuntu live USB — its shim is Microsoft-signed, so it boots under Secure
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
   fwupd capsules); instead delete only this project's directories `EFI/ubuntu`, `EFI/systemd`,
   `EFI/BOOT`, `EFI/Linux`.
2. **Reinstall the trusted binaries** and re-run this project's installer:

   ```bash
   sudo apt install --reinstall shim-signed systemd-boot-efi
   sudo ./install
   ```

3. **Regenerate the UKIs** — wiping `EFI/Linux/` deleted them, and `./install` only *configures*
   the pipeline; the UKIs are built by `kernel-install`. Trigger it (reinstall the kernel
   packages, or run `kernel-install add` for each installed kernel), then confirm with
   `bootctl list`.
4. **Factory-reset the firmware** to clear attacker-set firmware settings (rogue boot entries, a
   firmware password set to lock you out, altered Secure Boot config), then re-set *your* own
   firmware password.

**Know the limit.** This cleans everything *at and above the ESP*. It does **not** address a
firmware/SMM implant (which needs a vendor firmware reflash) or hardware implants — a far higher
bar than the initrd-tampering Evil Maid attack this project targets. If you are a target at that
level, you want hardware attestation, not this guide.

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

> **`sudo dracut -f` is not enough.** It regenerates `/boot/initrd.img-*`, which nothing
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

## Disk unlock passphrase prompts

Your root filesystem is encrypted, so early boot asks for the LUKS passphrase. Mistype it
and you should get another go. How many goes you get is set by the `tries=` option in the
options field of `/etc/crypttab`:

```
dm_crypt-0 UUID=<uuid> none luks,discard,tries=5
```

The default is `tries=3`, and `tries=0` means "keep asking indefinitely". Because
`/etc/crypttab` is baked into the signed UKI, an edit here does nothing until you rebuild
(see "Rebuilding all UKIs" above):

```bash
sudo ./rebuild-ukis
```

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
immediately and still drop you to the emergency shell no matter what `tries=` says.

### Known problem on Ubuntu 26.04 (and likely later)

On Ubuntu 26.04 you get fewer prompts than `tries=` promises — often exactly one. **Both
causes are upstream bugs, not something this project introduces.** They affect any Ubuntu
26.04 using dracut (the distro default), whichever bootloader got you there.

**First work out which one you have** — they need different fixes, and guessing wrong costs
you a UKI rebuild:

| After one wrong passphrase you see… | Cause | Fix |
|---|---|---|
| an endless spinner, never asked again | Plymouth swallowed the retry prompt | disable Plymouth — `tries=` will **not** help |
| it gives up, and you land in an emergency shell | the retry budget ran out | raise `tries=` |

#### Endless spinner: Plymouth eats the retry

When the graphical splash isn't on screen at the moment the retry prompt is issued, Plymouth
answers "no display available", systemd treats that as nothing-to-do, and the prompt is
dropped with nothing logged anywhere. You may get **no retry at all, and no value of
`tries=` changes that** — the boot simply waits forever.

As far as we can tell this is not reported upstream yet, so there is no fix to wait for.
([systemd#37671](https://github.com/systemd/systemd/issues/37671) is the closest related
report — same confusing shape, different mechanism.)

**Workaround: keep Plymouth out of the prompt.** Add `plymouth.enable=0` to
`/etc/kernel/cmdline`, or remove `splash` from it — either works — then rebuild:

```bash
sudo ./rebuild-ukis
```

**This does not risk locking you out of your own machine.** The graphical prompt is only one
of two password agents systemd can use; the plain text-console one is being held back purely
*because* Plymouth is running. Stop Plymouth from starting and the console agent takes over
automatically. It re-asks reliably, and unlike the splash it actually shows you
`Failed to activate with specified passphrase`, so you can see what happened.

The cost is cosmetic: no graphical boot splash — you see kernel and systemd messages
instead.

#### Gives up after one try: `tries=N` only prompts N-1 times

A systemd bug ([systemd#38495](https://github.com/systemd/systemd/issues/38495)) silently
spends one of your attempts re-testing the passphrase you already got wrong. So the default
`tries=3` gives you **two** prompts, `tries=5` gives four, and so on.

It is fixed upstream in systemd v261, but 26.04 ships 259 and is an **LTS** — supported into
2031 — so don't count on the fix reaching you here. Set the value you want instead:

```
dm_crypt-0 UUID=<uuid> none luks,discard,tries=5
```

followed by `sudo ./rebuild-ukis`. Use `tries=0` if you would rather it just kept asking.

One related trap: if `/etc/crypttab` has a TPM2, FIDO2 or PKCS#11 token configured, a token
that *fails* also eats one attempt on its way down to the passphrase prompt — so a token
plus the default `tries=3` leaves you exactly one try. (This project doesn't support TPM2
unlock yet; see the FAQ.)

---

`install` deliberately does **not** set `tries=` for you. Ubuntu's defaults ought to work,
and quietly widening an authentication bound that nobody asked to widen is not this
project's call to make. The full mechanics of both bugs, with source references, are in
[NOTES.md](NOTES.md) under "LUKS passphrase retries"; the reasoning behind `tries=0` being
safe is in [DECISIONS.md](DECISIONS.md).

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

### After upgrading to 26.04 I still have the old 6.17 kernel and its UKIs. How do I fully remove them?

Upgrading 25.10 → 26.04 leaves you with **two kernels, 6.17 and 7.0**, and you'll often
see old 6.17 UKIs lingering on the ESP (`bootctl list`). Some of that is intentional,
some is a packaging gap:

- **The previous kernel is kept on purpose.** `do-release-upgrade` leaves 6.17 installed
  as a fallback boot path — keep it until you've confirmed 7.0 boots reliably.
- **6.17's UKI isn't cleaned up automatically.** The 6.17.0 HWE kernels from 25.10 carry
  older dpkg maintainer scripts that don't fire systemd-boot's UKI cleanup hook (it moved
  to `/usr/share/kernel/` in systemd 258). So even after the 6.17 *package* is removed,
  its UKI file stays on the ESP. Native 7.0+ kernels don't have this gap.

**Will Ubuntu let me remove 6.17?** Yes — but only while **booted into 7.0**. The
`linux-image-generic` meta-package now points at 7.0, so 6.17 is an orphan that
`apt autoremove` will purge. The one blocker is the *running* kernel: Ubuntu protects
whatever you're booted on (`/etc/apt/apt.conf.d/01autoremove-kernels`) and won't remove
it. If `uname -r` reports `6.17.*`, boot 7.0 first (see the emergency-mode item below),
or the purge silently skips it.

**Full removal (booted into 7.0):**

```bash
uname -r                       # must be 7.0+; if 6.17.*, reboot into 7.0 first

sudo apt autoremove --purge    # removes the orphaned 6.17 packages
# If any 6.17 package is left behind, purge it explicitly:
dpkg -l 'linux-*-6.17*' | grep '^ii'
sudo apt purge 'linux-image-6.17.*' 'linux-modules-6.17.*' 'linux-headers-6.17.*'

sudo bootctl cleanup           # sweep the orphaned 6.17 UKI the postrm left behind
sudo bootctl list              # confirm only 7.0+ remains and 7.0 is (default)
```

To remove one specific UKI instead of sweeping all orphans, use `sudo bootctl unlink <id>`
with the ID from `bootctl list`.

Once the last 6.17.0 HWE kernel is gone, the lifecycle is fully automatic again — every
future kernel install/removal builds and cleans its own UKI.

### `uname -r` shows an older kernel even though a newer one is installed

systemd-boot is picking the older UKI as the default. Run `sudo bootctl list` and
look at the `version:` field of each entry. If the two UKIs carry **different** `version:`
strings (e.g. `"26.04 (Resolute Raccoon)"` vs `"26.04 LTS (Resolute Raccoon)"`), this is
the cause.

Each UKI embeds a frozen copy of `/etc/os-release` from the moment it was built. When
`/etc/os-release` changes between two kernel installs — the classic trigger is Ubuntu
26.04 being promoted to LTS — older and newer UKIs end up with different version strings,
and systemd-boot's sort-by-version logic can rank the older one ahead of the newer one.

Fix by rebuilding all UKIs against the current `/etc/os-release`:

```bash
sudo ./rebuild-ukis
sudo bootctl list   # the newest kernel should now show "(default)"
sudo reboot
```

After reboot, `uname -r` reports the newest kernel. See NOTES.md for the full
explanation of how systemd-boot's entry comparison interacts with `.osrel` contents.

If you'd rather delete the old kernel than re-sort the menu around it, see
"How do I fully remove them?" above.

### Boot drops to emergency mode: "IO charset iso8859-1 not found", can't mount `/boot/efi`

After upgrading to Ubuntu 26.04, boot lands in systemd's emergency shell, and
`journalctl -xb -p err` (or `dmesg`) shows:

```
FAT-fs (sdXY): IO charset iso8859-1 not found
mount: /boot/efi: wrong fs type, bad option, bad superblock on /dev/sdXY
```

The ESP is FAT32, so mounting it needs the `nls_iso8859-1` charset module. The mount
fails because the **running kernel can't load that module** — and the usual reason is
that you're still booting the old **6.17** kernel left over from 25.10, whose module tree
(`/lib/modules/6.17.*`) was removed during the upgrade while its UKI lingered on the ESP
(the same 6.17.0 HWE packaging gap described above). With no matching modules directory,
`nls_iso8859-1` can't load, `/boot/efi` won't mount, and systemd stops at emergency mode.

**Quick check + immediate recovery:** run `uname -r`. If it reports `6.17.*`, just boot
the current kernel — reboot, hold **Space** to reveal the systemd-boot menu, and select
the 7.0+ entry. Its modules are intact, `/boot/efi` mounts, and boot completes.

**Permanent fix:** remove 6.17 for good so it stops being a boot option — see
"How do I fully remove them?" above. Root cause is shared with the two 6.17 items above:
a lingering 6.17 UKI is also what leaves stale UKIs on the ESP and makes `uname -r`
report an old kernel.

### On Ubuntu 26.04 I only get **one** try at my disk unlock passphrase. Mistype it and boot gives up.

Known problem, and the cause is upstream rather than anything this project does. There are
two distinct causes with two different fixes, and the symptom tells you which one you have:
an **endless spinner** means Plymouth swallowed the retry (raising `tries=` will not help —
disable Plymouth instead), while **giving up into an emergency shell** means the retry budget
ran out (raise `tries=`).

Full explanation, the workarounds, and why `tries=0` is a safe choice: see
"Disk unlock passphrase prompts" above.

### Can I use TPM2 auto-unlock, so the disk unlocks without typing a passphrase?

**Not yet — this setup does not support TPM2 unlock today.** The limitation is known, and
proper support is being worked on; the design notes live in `ideas/tpm2-auto-unlock.md`.

Please don't enroll a TPM2 keyslot by hand in the meantime. On Ubuntu 26.04 both of the
obvious ways to do it are bad here, for opposite reasons:

- **Enroll without binding any PCRs** — which is what a bare
  `systemd-cryptenroll --tpm2-device=auto` now does, since systemd v258 stopped defaulting
  to PCR 7. It keeps working across UKI rebuilds, but the TPM then unseals your disk key for
  *anything* that boots the machine. That hands the Evil Maid exactly what this project
  exists to deny her: she boots her own image, or yours with Secure Boot off, and the TPM
  cooperates. It downgrades "attacker must know the passphrase" to "attacker must be able to
  switch the machine on".
- **Bind the PCRs that actually protect the boot chain** (PCR 4 and/or 11) — correct in
  principle, but both change whenever the UKI changes. So **every `sudo ./rebuild-ukis`
  breaks the enrollment**, and rebuilding is the standard remedy for anything baked into a
  UKI. You would be re-enrolling a LUKS keyslot after every kernel update.

There is a proper answer — signing the *expected* PCR values at UKI build time so new UKIs
are pre-authorized, rather than binding to whatever was measured once. Both halves ship in
Ubuntu 26.04 already (`ukify --pcr-private-key`, `systemd-cryptenroll --tpm2-public-key`),
but wiring them up means a second keypair, changes to `uki.conf` and `rebuild-ukis`, and
`verify` coverage to make sure a TPM2 keyslot never becomes your only way in. That is real
work on the most consequential part of the system — LUKS keyslots — so it is not something
to half-do.

One more reason to wait, if you were tempted anyway: a TPM2 credential that *fails* consumes
one of your passphrase retries on the way down to the prompt, which interacts badly with the
retry bug described above. With a token enrolled and the default `tries=3`, you get exactly
**one** passphrase attempt.

### Ubuntu 26.10 plans to drop btrfs support from signed GRUB. Does that break this setup?

No. Ubuntu 26.10 proposes stripping filesystem parsers (btrfs, ZFS, XFS, LVM, LUKS, …)
out of the **signed GRUB binary** to shrink its Secure Boot attack surface. This setup
never runs that binary: shim's `grubx64.efi` slot holds MOK-signed systemd-boot, which
boots UKIs from the ESP (FAT32). **Nothing in the boot chain reads `/boot` at boot time**
— the kernel, initrd and command line are baked inside the signed UKI. So the filesystem
`/boot` sits on is irrelevant to booting; a machine with a btrfs `/boot` keeps booting
after upgrading to 26.10.

Two things we're watching, both cosmetic rather than boot-breaking:

- Ubuntu's release-upgrader may still flag a btrfs `/boot` and block the upgrade to 26.10,
  since it can't tell we've bypassed GRUB.
- GRUB stays installed (it's an Essential dependency of `shim-signed`), so its package
  hooks may print warnings when they probe a btrfs `/boot`.

The change is still a **proposal** as of mid-2026 and Canonical hasn't finalized the
migration story. Our stance is deliberately to **wait for Ubuntu to solidify its plan and
then reuse whatever mechanism they recommend** (most likely: move `/boot` to ext4) rather
than invent our own workaround we'd have to maintain against every future grub/shim
update. Tracking notes and a reference migration sketch live in
`ideas/migrate-boot-off-btrfs.md`.

### This is too complex. Isn't there a simpler solution?

No — not for Linux on bare-metal x86. Everything above exists because the PC firmware trust
model leaves the initrd unsigned and hands *you* the job of closing the gap: generate a MOK,
enroll it in shim, bake the kernel+initrd+cmdline into a signed UKI, and defend that chain
across updates. There's no single switch for it.

If you want *both* safety and simplicity, the honest answer is to change the hardware: buy a
Mac and run Ubuntu **ARM64** inside a VM (e.g. UTM). Apple already solved the whole boot-trust
problem below your OS — the Secure Enclave, signed-boot chain, and disk encryption are the
platform's job, not yours — so the guest Linux doesn't have to. Half a joke, but genuinely
true: it *is* safer, and it *is* simpler. The catch is it's a different machine and an ARM64
userland, which isn't an option for everyone — which is exactly why this project exists.

