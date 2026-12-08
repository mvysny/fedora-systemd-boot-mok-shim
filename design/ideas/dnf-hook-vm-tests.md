# dnf hook: tests on the VM

**Status**: T0–T4 done 2026-12-08: T0–T3 pass, T4 recorded (on a nested VM); their results
have landed (*When done*). T5 next. Split out of `fedora-fork.md`'s last open section.

**Problem**: the dnf hook (`D_dnf_hook`, `D_orphan_uki_removal`, `R_dnf_actions_plugin`) is
verified in a container only. Unverified: offline updates (`dnf5 offline _execute`), GNOME
Software's error display, SELinux on the real host, a real `installonly_limit` kernel update,
and `systemd-boot-update.service` when a user enables it. If offline updates skip the actions,
GNOME Software's default update path silently puts stock GRUB back at `grubx64.efi`.

## Facts that shaped the plan (read on the VM)

- GNOME Software 51 updates through `libgs_plugin_dnf5`, i.e. `dnf5daemon-server`, not
  PackageKit; offline it goes through `dnf5-offline-transaction.service`
  (`dnf5 offline _execute`), confirmed by T1. PackageKit's backend is `libpk_backend_dnf5`,
  used by `pkcon` and command-not-found only.
- Repos hold `grub2-*` 2.12-81 (fedora) and -83 (updates), `systemd-boot-unsigned` 262-3 and
  262.2, and only kernels 7.2.11 and 7.3.8; T3 needs two more F45 kernel builds from Koji.
- `sudo` needs a password and Claude Code's shell has no terminal, so the user runs each
  script in their own terminal and Claude reads the log.

## How to run

The scripts live in `/var/tmp/hook-tests/` on the VM (`/tmp` is cleared on reboot), each
writing its log beside it (`t1a.log`, …); `evidence.sh` is sourced by all. After every step,
`evidence` records: whether `EFI/fedora/grubx64.efi` equals `systemd-bootx64.efi.signed`, its
signer, the UKIs in `EFI/Linux/`, ESP usage, installed kernels, new AVC denials since the last
call (`ausearch --checkpoint`), and a full `verify` run. Snapshot the VM before T1, T4 and T5.
One step at a time: Claude reads each log before the next.

## Tests

- **T0 — baseline.** Done; see *Findings*.
- **T1 — GNOME Software offline update, GRUB and kernel together.** The default path; it
  decides whether the design holds, so the rest waits on it.
  - `t1a-grub-downgrade.sh`: `dnf5 -y downgrade 'grub2-*'` online (the hook must restore
    systemd-boot), then `bootctl set-oneshot` the 7.2.11 UKI. Reboot.
  - `t1b-remove-kernel.sh`, on 7.2.11: `dnf5 -y remove` the five 7.3.8 kernel packages; the
    hook must remove its UKI.
  - User: GNOME Software → Updates (grub2 + kernel 7.3.8) → Restart & Update.
  - `t1c-after-offline.sh`: journal of `dnf5-offline-transaction.service`, `dnf5 offline log`,
    evidence. Pass: systemd-boot comes up, a 7.3.8 UKI was built offline, `uki-restore` ran.
  - If stock GRUB comes up, offline updates skip actions: collect evidence first, revert the
    snapshot, and decide a fallback (a path unit or boot-time unit) — a design change.
- **T2 — PackageKit online.** Downgrade grub, `pkcon update grub2-efi-x64`, evidence.
  PackageKit's offline update (`pkcon offline-trigger`) only if T1 surprises: nothing on
  default Workstation uses it.
- **T3 — `installonly_limit=3`.** Install a third Koji kernel with dnf: a new UKI, none
  removed. A fourth: dnf removes the oldest, the hook prints `Removing the UKI of removed
  kernel`, three UKIs remain. Diff `/boot` and the ESP around each to see what `92-tuned` and
  `95-kernel-hooks` write under `layout=uki` (`research.md`'s plugin table, Ubuntu-sourced).
- **T4 — how a failure shows.** Move `/etc/mok/MOK.key` aside: `sbsign` fails before any
  copy, so `grubx64.efi` stays systemd-boot. Then (a) `dnf install` a small package: expect
  `ERROR:` and exit 1; (b) the user installs an RPM app in GNOME Software: what its UI shows;
  (c) an offline update of a non-boot package: what GNOME Software, `dnf5 offline log` and the
  journal show after the reboot. Restore the key, re-run the hook.
- **T5 — `systemd-boot-update.service` and the unowned `.signed`.** `rpm -U --noplugins`
  `systemd-boot-unsigned` 262-3 → 262.2, bypassing the hook: does RPM leave `.efi.signed`
  alone? Enable the service, reboot: `grubx64.efi` unchanged and `EFI/systemd/` still
  MOK-signed? Disable it, re-run the hook.

## Findings

- **T0** (2026-12-08): `verify` 17/17; SELinux enforcing, no AVC since boot, `restorecon -n`
  clean (`uki-restore` `usr_t`, `.signed` `lib_t`, `/etc/mok` and the actions file `etc_t`, ESP
  `dosfs_t`). `installonly_limit = 3`.
  - **`grub2-efi-x64` owns `/boot/efi/EFI/fedora/grubx64.efi` and `grub.cfg` as `%ghost`**
    (size 0, no digest, digest not verified), so `rpm -V` is silent with systemd-boot there:
    `R_grub2_efi_scriptlet` says otherwise and is wrong. The real binary is
    `/usr/lib/efi/grub2/1:2.12-83.fc45/EFI/fedora/grubx64.efi`. Ghosts are still erased with
    the package, so `D_dnf_hook`'s "why not remove GRUB" holds.
  - `efibootmgr -v`: `Boot0004* Fedora HD(1,GPT,…)/\EFI\fedora\shimx64.efi`, first in
    `BootOrder`, `BootCurrent: 0004` (for `research.md`'s Ubuntu-sourced boot-entry entry).
  - `systemd-boot-update.service`: `ExecStart=bootctl --variables=no --graceful update`,
    `WantedBy=sysinit.target`, disabled (for `R_bootctl_update`).
  - `/boot` still holds GRUB's Type 1 BLS entries for both kernels and the rescue image, from
    before `install`: leftover data, as promised.
- **T1a** (2026-12-08): online `dnf5 downgrade 'grub2-*'` 2.12-83 → -81: the hook ran after
  the last erase, `grubx64.efi` stayed signed systemd-boot, `verify` 17/17, no AVC. The
  one-shot reboot came up in systemd-boot 262.2, Secure Boot on, kernel 7.2.11.
  - The hook leaks one line per transaction, `Signing Unsigned original image`: sbsign writes
    it to **stderr**, so `uki-restore`'s `>/dev/null` and its comment ("sbsign's stdout") miss.
  - Each run re-signs, so `.signed`'s hash changes every transaction (signing time in the
    PKCS#7); harmless, both ESP copies still match it.
  - `/usr/lib/efi/grub2/1:2.12-83.fc45/` outlives the downgrade, unowned, holding only a
    159-byte `EFI/fedora/grub.cfg` that GRUB's scriptlet wrote; not in any boot path.
- **T1b** (2026-12-08): online `dnf5 remove` of kernel 7.3.8 from 7.2.11: the hook printed
  `>>> Removing the UKI of removed kernel 7.3.8-300.fc45.x86_64`, one UKI left, ESP 433 →
  509 MB free, `verify` 17/17, no AVC.
  - Before it, on the one-shot boot, `verify` warned "default UKI is 7.3.8 — reboot to boot
    it" and exited 2 with the footer "re-run the install script to fix": wrong remedy for a
    deliberate older-kernel boot, where the warning's own "reboot" is the fix.
- **T1c** (2026-12-08): GNOME Software's offline update (13 `grub2-*` -81 → -83, kernel
  7.3.8 in) ran in `dnf5-offline-transaction.service`, and the actions hook ran in it: its
  `Signing Unsigned original image` line is in that unit's journal after the last erase, and
  `.signed` was rewritten at the same second. `kernel-install` built the 7.3.8 UKI offline.
  Both later boots came up in systemd-boot 262.2 on 7.3.8; `verify` 17/17, no AVC, ESP
  433 MB free. **The design holds on GNOME Software's default path; no fallback unit.**
  - The offline unit's journal carries ~3,000 lines of dracut output (module skips, a full
    image listing), against `dnf -q`'s quiet online runs: `tail` misses the hook's lines, so
    T4(c) greps for `ERROR:` and `>>>` instead.
- **T2** (2026-12-08): after a `dnf5` downgrade, `pkcon -y update` of the 13 `grub2-*`
  packages (-81 → -83, exit 0) ran the hook inside `packagekitd`: `.signed` rewritten during
  the run, `grubx64.efi` still signed systemd-boot, `verify` 17/17, no AVC. So
  `libpk_backend_dnf5` loads libdnf5's actions plugin.
  - The hook's stderr goes to `packagekitd`'s journal, not to `pkcon`'s output: under
    PackageKit an `ERROR:` from the hook is visible only in the journal, unless a failing
    action fails the transaction (T4).
- **T3** (2026-12-08), on 7.3.8 with 7.2.11, Koji's Fedora-signed 7.3.6 and 7.3.7 installed
  from local RPMs: the third kernel added its UKI and removed nothing; the fourth made dnf
  remove 7.2.11 (the oldest, not the running 7.3.8) in the same transaction, the hook printed
  `>>> Removing the UKI of removed kernel 7.2.11-300.fc45.x86_64`, and three UKIs remained.
  `verify` 17/17 after each, no AVC; `R_kernel_rpm_scriptlets`' "removal leaves the UKI" holds.
  - Under `layout=uki` a kernel install writes to `/boot` only `symvers-<ver>.xz` (owned by
    `kernel-core`), and to the ESP only its UKI; `92-tuned` and `95-kernel-hooks` write nothing
    to either. No `vmlinuz`, `initramfs`, `config` or `System.map` for new kernels.
  - Removing 7.2.11 also erased its GRUB-era `/boot` files (`vmlinuz`, `initramfs`, `config`,
    `System.map`, `.hmac`): RPM owns them, so `/boot`'s leftovers age out with the kernels; only
    the unowned `0-rescue` pair and `grub2/` stay.
  - `bootctl list` shows the removed UKI as `reported/absent` until the next boot: the loader's
    own list from this boot, harmless.
- **T4** (2026-12-08), on a nested VM rather than the dev VM: `hook-t4` in `~/vms`, an F45
  Workstation kickstarted with the default layout (600 MB ESP) at the dev VM's package versions,
  `install` run through a real MokManager enrollment, `verify` 18/18; its command line carries
  `console=ttyS0`, so the offline boot showed text, not Plymouth. With `/etc/mok/MOK.key` aside,
  sbsign failed before any copy every time: `grubx64.efi` stayed signed systemd-boot, no AVC.
  Key restored and hook re-run: exit 0, `verify` 18/18.
  - (a) `dnf5 -y install htop`: exit 1, `htop` installed. sbsign's `Can't load key from file`
    and two OpenSSL lines, then the hook's `ERROR: uki-restore failed; … Re-run install before
    rebooting.`, print before dnf's last `[4/4]` progress line; dnf ends on `File
    "…/99-uki-restore.actions" on line 4: Exit code: 1`, with no `Complete!`.
  - (b) GNOME Software, Mines (RPM): a banner "Unable to install Mines", whose Details say only
    `Failed to run transaction: File "/etc/dnf/libdnf5-plugins/actions.d/99-uki-restore.actions"
    on line 4: Exit code: 1`. The page keeps its Install button though `gnome-mines` is installed
    and in `dnf5 history`. The hook's own lines, its remedy included, reach only
    `dnf5daemon-server.service`'s journal.
    - Its next Download failed, "This transaction is no longer valid because the system
      repository has changed since it was loaded", until its refresh button. With the key in
      place, Download right after a GNOME Software install worked.
    - Its background download stages an offline transaction with a test transaction only: the
      hook does not run then.
  - (c) GNOME Software's offline update of `less` 704-4 → 710-2: the packages were upgraded, the
    hook failed, `dnf5` exited 1, `dnf5-offline-transaction.service` failed and its `OnFailure=`
    cleanup unit rebooted. After it GNOME Software notified **"Software Updates Installed"**, its
    Updates page said "Up to Date" and its history listed the update: no trace of the failure.
    `dnf5 offline status` says "An offline transaction was started, but it did not finish"; the
    hook's lines are in `dnf5 offline log` and the unit's journal (27 lines without a kernel).
  - Both remedies on offer, the hook's "Re-run install" and `verify`'s "re-run the install
    script to fix", make install step 1 generate a new key pair and ask for a new enrollment
    when `MOK.key` is gone (read from `install`, not run). Neither names restoring the key from
    a backup, the cheap fix.
  - For the README: under GNOME Software a hook failure is invisible offline and opaque online.

## When done

T0–T4 landed 2026-12-08: `R_dnf_actions_plugin`, `R_grub2_efi_scriptlet`, `R_bootctl_efivars`,
`R_bootctl_update` (the unit file), `R_kernel_install_layout`'s plugin table,
`R_kernel_rpm_scriptlets`, `D_dnf_hook`'s cost line, the README's dnf hook section; and three
fixes: `uki-restore` hides sbsign's success line and names a key backup, `verify` check 12 is
the user's (exit 3), check 1 names a backup for a lost `MOK.key`. Not landed: `bootctl list`
showing a removed UKI as `reported/absent` until the next boot (T3), harmless.

Left for T5: `R_bootctl_update`'s banner and `R_dpkg_unmanaged_files` (the unowned `.signed`,
rename the entry). Then delete this file and the scripts in `/var/tmp/hook-tests/`.
