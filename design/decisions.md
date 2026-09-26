# Decisions

Why this project is the way it is and not otherwise — FAQ-shaped: each entry is a question and
its current answer. Rewrite the answer when it changes; delete the entry when nobody asks any
more. An entry is earned by what it would cost to reverse — half the code base — or by research
the next person would otherwise redo (cited as its `R_`). Not an entry: windows → panels
"because that's the trend", this red over that red, `get_foo` over `is_foo?`, the testing library,
the CI host, a version bump — a comment at the site of the choice, or nothing; nothing about
`design/` itself. Cite by slug, `D_<slug>`, never by position; `grep '^## D_' design/decisions.md`
is the index. The first entry is the ruler: every later one trims to its length — which is how
long this file gets, so keep it short. When you have written an entry, re-read it against the one
above, check it says nothing the doc comments already say, and cut what is left over.

---

## D_shim_mok — Why keep shim and enroll a MOK rather than own the firmware's key database?

The goal is to close the Evil Maid gap — shim verifies GRUB, but GRUB does not verify the initrd
— on a personal laptop, weighed on security, simplicity and brick risk. Ubuntu's Microsoft-signed
shim and its UEFI boot entry stay; a Machine Owner Key is generated, enrolled through MokManager,
and signs the boot payload. shim verifies against `MokList`, its own NVRAM variable, separate
from PK/KEK/db (`R_moklist_nvram_reset`). Why not our own PK/KEK/db with `sbctl` and no shim: the
highest security, and the only road with real brick risk — a bad PK leaves firmware that boots
nothing signed, recoverable only by a reflash or a CMOS reset, and vendor-signed option ROMs may
stop working; for this threat model a worse trade than the attack it removes (**Never brick**).
Why not GRUB with a GPG-signed initrd (`check_signatures=enforce`): a second trust chain beside
Secure Boot, a GRUB keyring and initrd signing on every kernel update, in a mode Ubuntu neither
ships nor tests. The cost we carry: the chain still rests on Microsoft and Canonical never
signing a malicious shim, as the README's Known Limitations state; and a LUKS root is a
precondition, since it is what protects the MOK private key (`D_mok_key_params`).

## D_systemd_boot — Why systemd-boot at `grubx64.efi` rather than the UKI itself?

The project first put the UKI directly at `grubx64.efi`, so `install` owned the whole UKI
lifecycle: its own `postinst.d` / `postrm.d` hooks (systemd-boot's are gated on
`bootctl is-installed`, `R_zz_systemd_boot_gate`), a version-sorting script to pick the newest
UKI, and exactly one bootable kernel — the dominant source of bugs. Since 2026-03-31 a MOK-signed
systemd-boot sits at `grubx64.efi` and owns UKI discovery and ranking, kernel-install
integration, cleanup on kernel removal and a menu of every installed kernel. Why not keep the
UKI at `grubx64.efi`: fewer moving parts only on paper — every item above moves into a
component that already does it correctly and that someone else maintains. The cost we
carry: `bootctl install` deploys to its own paths and registers its own UEFI entry, so `install`
copies the signed binary to `grubx64.efi` and deletes the entry; GRUB updates still clobber
`grubx64.efi` (`D_apt_hook`); and removing the `systemd-boot` package silently breaks the
pipeline (`R_systemd_boot_removal`), which the README warns against.

## D_ukify — Why ukify rather than objcopy or `dracut --uefi`?

ukify parses the stub's PE header and computes section offsets at build time, so it survives
stub layout changes; it emits a spec-compliant UKI with `.sbat`, `.pcrsig`, `.pcrpkey` and
`.uname`; it ships the `60-ukify.install` kernel-install plugin, split cleanly from dracut's
initrd job; and it signs through `SecureBootSigningTool=` in `/etc/kernel/uki.conf` with no shell
glue (`R_ukify_plugin`). Why not objcopy by hand: the caller computes non-overlapping VMAs from
the stub's alignment itself, and a stub update that shifts the layout silently yields an
unbootable UKI; no kernel-install integration, no signing, no `.sbat`. Why not
`dracut --uefi` / `uki_generator=dracut`: with `systemd-ukify` installed it delegates to ukify
anyway; without it, it falls back to the objcopy path, which broke in the
field — dracut 059 built unbootable UKIs when systemd 254 changed the stub layout (dracut #2431)
— and it moves signing configuration into `dracut.conf`, away from `uki.conf`. The cost we carry:
`install.conf` sets `uki_generator=ukify` explicitly, and `systemd-ukify` is a hard prerequisite
(`D_package_set`).

## D_sbsign — Why sbsign rather than pesign?

Both sign PE binaries for Secure Boot, and ukify's `SecureBootSigningTool=` accepts either.
sbsign is stateless — a PEM key and certificate in, a signed binary out — needs no NSS database
or daemon, depends only on OpenSSL, and is Canonical's own, wired into Ubuntu's kernel signing;
installing `sbsigntool` is the whole setup. Why not pesign: its two advantages are PKCS#11
hardware tokens and a privilege-separation daemon that keeps the key out of the calling process,
and neither applies — the key is a plain PEM file on an encrypted root (`D_mok_key_params`) and
hardware tokens are out of scope — so the NSS database and `pesignd` would be pure machinery.

## D_ubuntu_floor — Why Ubuntu 26.04+ and dracut only, with no backport to 24.04 LTS?

The support policy is the latest Ubuntu LTS plus the latest non-LTS release when it is newer;
`install` refuses anything below 26.04, requires dracut — the 26.04 default initrd generator —
and sets `initrd_generator=dracut` (`R_dracut_initramfs_tools`). The floor moved up from 25.10
when 26.04 LTS became the target, 2026-04-16. Why not 24.04 LTS and earlier: they default to
initramfs-tools, so the pipeline would need compatibility work never attempted or verified, and
documented untested support is worse than none; and the dracut + ukify + kernel-install pipeline
had inter-tool bugs ironed out across systemd v252–258 (the v254 staging-area handoff, dracut VMA
fixes, ukify config paths, the v258 hook relocation), so the newest stack inherits fixes instead
of working around them. Why not initramfs-tools on 26.04 as well: only users told not to follow
the guide would reach it, so it would be untested code. The cost we carry: dracut's host-only
defaults freeze host state into the initrd at build time (`R_dracut_hostonly`), and 6.17 HWE
kernels carried over from a 25.10 upgrade get no UKI lifecycle (`R_zz_systemd_boot_hooks`).

## D_mok_key_params — Why RSA 4096, no passphrase and a 100-year certificate?

The MOK is a self-signed trust anchor for one machine, used only when a kernel is installed or
rebuilt, with no revocation infrastructure — no CRL, no OCSP. So: RSA 4096, `-nodes`,
`-days 36500`. Why not RSA 2048: NIST-approved only to roughly 2030, short of the certificate's
life, while 4096's ~4× signing cost is milliseconds on a rare offline operation. Why not an
expiry: it serves no security purpose — replacement after a compromise is `mokutil --delete` and
a fresh enrollment whatever the dates — and would only stop the boot chain one day without
warning. Why not a passphrase on the key: it guards against the threat the LUKS root already
covers, and it breaks unattended kernel updates — ukify reads the key inside every `apt upgrade`
that brings a kernel, so apt would stop and prompt. The cost we carry: without an encrypted root
the private key is readable by anyone with physical access. That configuration is out of scope,
which makes the encrypted root a precondition of **Evil Maid closed**, not a recommendation.

## D_mok_lifecycle — Why does `install` block on MOK enrollment before doing any pipeline work?

Enrollment is reboot-gated: `mokutil --import` only queues a key, and MokManager commits it
before the OS starts (`R_mokutil_key_states`). So `install` is re-runnable and works out, at step
2, where the machine is: enrolled → continue; pending → remind and exit, without re-importing,
which would demand a new one-time password; otherwise — no key yet, or MokManager was dismissed —
`--import` and exit for the reboot. Nothing past step 2 runs until the key is enrolled. Why not
do the pipeline work first and enroll last: blocking first guarantees shim can already verify
the signature by the time step 9 replaces `grubx64.efi`, so power loss or an accidental reboot
mid-run cannot leave an unbootable machine (**Never brick**). The cost we carry: a first install
is two runs with a reboot between, which the README leads with; and a pending key is assumed to
be ours, since only this script's `--import` reaches that state.

## D_mok_enrollment_detection — Why detect enrollment by SHA1 fingerprint rather than `mokutil --test-key`?

`install` and `verify` compute the certificate's SHA1 fingerprint with
`openssl x509 -fingerprint -sha1` and grep for it in `mokutil --list-enrolled`: both formats are
documented, `--list-enrolled` is a read-only structured query, and a content-derived identifier
is immune to mokutil's quirks. Why not `--test-key`'s exit code: it is inverted — 1 when
enrolled — by design and undocumented (`R_mokutil_key_states`), and under `set -euo pipefail` the inversion needs careful
handling at every call site. Why not grep `--test-key`'s output for "is already enrolled": the
strings are hard-coded `printf`s, undocumented and free to change between versions, and the pipe
leaks the inverted exit code into the pipeline status under `pipefail`. The cost we carry:
`openssl` is a dependency, which `install` installs up front rather than dying mid-run.

## D_package_set — Why name five packages in two apt calls rather than one call relying on dependencies?

`systemd-boot-efi` ships the `linuxx64.efi.stub` ukify embeds in every UKI, but only as a
*Recommends* of `systemd-ukify` (`R_systemd_stub_package`); under `--no-install-recommends`,
common on minimal installs, ukify then fails at build time on a missing file. So step 3 names
`systemd-ukify`, `sbsigntool`, `systemd-boot-efi` and `systemd-boot-tools` and checks the stub
exists, and step 6 installs `systemd-boot` alone. Two calls, because `systemd-boot`'s postinst
runs `kernel-install add` for every kernel on first install (`R_systemd_boot_postinst`): the
ukify plugin, the signing tools and step 4's config must already be in place, and dpkg does not
promise to configure `systemd-ukify` first within one invocation. Why not one call: the right
packages in the wrong order — unsigned or unbuilt UKIs on the first install; the script runs
once, so the second call costs nothing. `systemd-boot-tools` goes in early and explicitly, though
`systemd-boot` would pull it, so `bootctl --print-esp-path` is there for `D_esp_size_check`
before anything heavy is installed.

## D_esp_size_check — Why validate the ESP's size before `systemd-boot` is installed rather than after?

`apt-get install systemd-boot` builds a ~100 MB UKI per installed kernel onto the ESP
(`R_uki_size`); on a 256 MiB ESP that was seen to run out of space on the second kernel and leave
`systemd-boot` half-configured. So step 5, before step 6, aborts under 500 MiB total or 400 MiB
free and warns under 1 GiB. Free space is checked on its own because a 512 MiB ESP already
holding Windows or GRUB binaries passes on size and still has no room. On a repair run the
installed kernels' UKIs count as free: step 11 rebuilds each in place (`R_uki_size`), and without
them a 500–800 MiB ESP holding two or three UKIs refused the very repair `verify` asked for. A UKI
with no installed kernel is never rebuilt, so it does not count. Why not a 1 GiB floor: an
ESP created as "1 GB" is 0.93 GiB and would be refused, though it holds several kernels — so
1 GiB only warns. Why not size alone: it misses a full ESP. Why not check after the install: that
is a post-mortem, not a check. The abort point is clean — lightweight packages and idempotent
config only, no UKIs, no UEFI entries — and it is why `bootctl` is installed early
(`D_package_set`).

## D_esp_path_detection — Why detect the ESP once and write its path literally rather than re-detect it in the hook?

The ESP is `/boot/efi` on a stock Ubuntu but may be `/efi` or elsewhere, and hard-coding
`/boot/efi` would break a non-standard layout silently. Step 5 runs `bootctl --print-esp-path`
once — it scans mounted vfat filesystems at well-known paths, so it works before systemd-boot is
installed — aborts if it fails, and every generated file gets the result literally, the APT hook
above all, since `apt.conf` performs no shell expansion. Why not re-detect inside the hook: it
runs unattended at apt time, where a temporarily unmounted ESP turns detection into a new failure
mode, for no gain on a machine whose ESP does not move. The cost we carry: an ESP remounted
elsewhere needs `install` re-run, which is why `verify` check 14 compares the hook's path against
the currently detected one.

## D_config_ownership — Why overwrite the project's config files silently but never `/etc/kernel/cmdline`?

`install.conf`, `uki.conf` and the APT hook are entirely the project's, with no reason for a user
to edit them, so every run overwrites them — a re-run is self-healing after corruption or a
partial failure. `/etc/kernel/cmdline` is baked into every UKI and users do edit it, for kernel
flags or kdump parameters, so `install` creates it if absent, carries on if it matches what it
would derive, and otherwise prints both values and waits for the user — never overwrites. Why not
diff-and-pause for all four: nothing is preserved by pausing over a file nobody touched, and the
prompt trains the user to page past it. Why not overwrite `cmdline` too: it clobbers intentional
edits on exactly the re-run that repairs something else. The cost we carry: two kinds of file —
the static pair lives in `root/`, copied verbatim and compared byte for byte by `verify`; `cmdline`
is per-machine and generated (`D_cmdline_derivation`).

## D_cmdline_derivation — Why derive `/etc/kernel/cmdline` from `/proc/cmdline` minus only `BOOT_IMAGE=` and `systemd.machine_id=`?

The running command line is the configuration known to work on this machine, so step 4 keeps it
verbatim — `quiet`, `splash`, `root=`, `rd.luks.uuid=` and whatever else — except two tokens that
are not admin policy. `BOOT_IMAGE=` is a GRUB artefact pointing into GRUB's filesystem.
`systemd.machine_id=` is re-injected into the UKI's `.cmdline` by kernel-install at every build
when the entry-token equals the machine-id, our layout (`R_ukify_plugin`); kept, it imported a
machine-specific value and raised a phantom "cmdline differs" prompt on every re-run, until it was
stripped on 2026-07-17. Why not filter further, dropping `quiet splash` say: a selectively
filtered cmdline behaves differently from the tested system and makes failures harder to
attribute. Why not keep `systemd.machine_id=` in the file: its home is `/etc/machine-id`, a copy
drifts on a clone or a machine-id reset, and the deployed UKI is byte-identical either way. The
file stays machine-agnostic, safe to template or commit to config management.

## D_apt_hook — Why an APT post-invoke hook to restore `grubx64.efi` rather than removing, diverting or triggering on GRUB?

`grub-efi-amd64-signed`'s postinst runs `grub-install`, which copies GRUB over
`EFI/ubuntu/grubx64.efi` — our systemd-boot — whenever `/boot/grub/x86_64-efi/core.efi` exists,
i.e. always (confirmed by MD5 on Ubuntu 25.10, 2026-03-30). `/etc/apt/apt.conf.d/99-uki-restore`
is a `DPkg::Post-Invoke` `&&` chain that re-signs `.efi.signed` and copies it to all three ESP
paths: self-healing, it blocks no update, and it is a cheap no-op when GRUB was not touched. It
has no `|| true`: a failed copy must abort apt loudly, because GRUB silently left at
`grubx64.efi` boots on the next reboot and defeats the setup. Why not remove or hold GRUB:
`shim-signed` is Essential and depends on `grub-efi-amd64-signed`, so removal takes shim with it,
and `apt-mark hold` risks blocking shim updates. Why not `dpkg-divert`: it intercepts only dpkg's
file extraction, and `grub-install` writes to the ESP at runtime. Why not a dpkg trigger: GRUB
ships no triggers file, and adding one from outside means writing into dpkg's private database
(`R_dpkg_triggers`). The cost we carry: a direct `dpkg` call bypasses `DPkg::Post-Invoke`,
accepted as non-standard on desktop Ubuntu.

## D_signed_fallback_cp — Why a third `cp` to `EFI/BOOT/BOOTX64.EFI` rather than `bootctl update` or a dpkg trigger?

`bootctl install` runs inside step 6, before `.efi.signed` exists, so it deploys the unsigned
binary to the removable-media fallback. Step 9 and the APT hook therefore copy `.efi.signed` there
as well as to `grubx64.efi` and `EFI/systemd/`. Why not let `systemd-boot-update.service` correct
it: `bootctl update` is version-gated and skips a same-version file whatever its signature
(`R_bootctl_update`) — on a real 26.04 install `verify` still reported `BOOTX64.EFI` unsigned
after many reboots (2026-07-17). Why not a dpkg file trigger that re-signs before systemd-boot's
postinst runs `bootctl update`: it needs a `.deb` (`D_no_deb`) — hand-writing
`/var/lib/dpkg/info/<pkg>.triggers` pokes dpkg's private database — and the timing it wins is
near-cosmetic, because `EFI/BOOT/` is reached only after an NVRAM reset, where firmware rejects a
MOK-signed binary anyway (`D_no_nvram_self_recovery`). For the same reason `verify` reports a bad
signature there as a WARN, its one non-fatal signature check.

## D_no_nvram_self_recovery — Why no shim at `EFI/BOOT/` to make NVRAM-reset recovery automatic?

After an NVRAM reset the firmware falls back to `EFI/BOOT/BOOTX64.EFI`, a MOK-signed systemd-boot
it rejects, since it verifies against its own db, not the MOK. Recovery stays manual, documented
in the README with Secure Boot on throughout: recreate the boot entry, and re-enroll the MOK if a
full wipe also took `MokList` (`R_moklist_nvram_reset`). Why not Microsoft-signed shim at
`EFI/BOOT/BOOTX64.EFI` with systemd-boot at `EFI/BOOT/grubx64.efi`: it would work — shim resolves
its second stage relative to its own directory (`R_shim_grubx64_path`) — for two more `cp`s in
`install` and the hook and a `verify` tweak (weighed 2026-07-17), and it lost on three counts. The
manual path is safe and documented. Its best argument, removing the temptation to switch Secure
Boot off to get booting — which an Evil Maid can bet on — is met by a README warning. And it adds
permanent upkeep for a rare event: every systemd-boot upgrade's `bootctl update` rewrites
`EFI/BOOT/BOOTX64.EFI`, so the hook would have to restore two files forever.

## D_rebuild_all_ukis — Why does `install` rebuild every UKI unconditionally rather than only missing or stale ones?

A host booted `7.0.0-30` while `-31` was installed with no UKI for it, and re-running `install`
fixed nothing: it got UKIs only from `apt install systemd-boot`, whose postinst builds them on
first install only (`R_systemd_boot_postinst`) — found 2026-09-06. Step 11 now calls the sibling
`rebuild-ukis` for every `/boot/vmlinuz-*`, and a failure fails the run; calling the sibling keeps
the hand-run repair path and the `install` path identical by construction. Why not rebuild only
what is missing or stale: staleness is invisible in a file listing — an edited `cmdline` or
`uki.conf` leaves existing UKIs carrying the old command line inside — so any conditional cheap
enough to write misses exactly that, and brings back "sometimes it doesn't rebuild". The cost we
carry: a first run repeats one dracut + ukify pass per kernel, a minute or two, for a rule with no
exceptions — `install` always leaves every installed kernel with a current UKI, so re-running it
is a correct answer to a `verify` failure.

## D_further_steps_manual — Why are Secure Boot and firmware hardening documented rather than enforced by `install`?

Full Evil Maid protection needs the signed chain, Secure Boot on, a firmware password and
removable-device boot disabled, and only the first is something a script can do. The README
carries the other three as "Further Steps", and `install` prints them at the end of every run.
Why not make Secure Boot a precondition: the README has the user leave it off for the whole
install and switch it on afterwards, deliberately, so "the UKI doesn't boot" and "shim rejected
the signature" — identical from the outside — stay distinguishable. Why not enforce the password
and removable-boot settings: they are vendor-specific setup screens with no OS-side path at all.
The cost we carry: the reminder is a prompt, not a gate. A user who skips it has a signed chain
with Secure Boot off — an illusory guarantee, which is why the reminder is printed rather than
left to the README, and why `verify` warns while Secure Boot is off.

## D_verify_exit_status — Why does `verify`'s exit status name a remedy rather than a severity?

The caller is a machine-setup script, run attended: it calls `verify`, and on anything but `0`
must know whether to run `install` and reboot, carry on, or stop. Hence `1` fix by hand, `2`
`install`, `3` left to the user, and the lowest non-zero wins: a blocker makes `install` useless,
and `install`'s fixes come before the user's to-do, which survives them and is reported on the
next run; a crash, usually `1`, reads as stop. Why not severity — `1` any failure, `2` warnings
only: Secure Boot off and a stale systemd-boot copy both exited `2`, so "run `install` on
non-zero" rebooted forever on a machine with Secure Boot off, and a nearly full ESP, a warning,
led to an `install` that refuses it. Why not a separate `install` exit code for "reboot to
enroll": in a `verify`-driven loop, `install`'s `0` already means reboot. The cost we carry:
`verify` encodes what `install` can and cannot repair, so widening `install` means moving a
check's remedy with it — only the exit-status tests in `test/verify.bats` notice the drift.

## D_converge — Why does `converge` reboot only on Enter from a terminal rather than unattended?

`converge` is the loop a machine-setup script wraps around `verify` (`D_verify_exit_status`),
and a loop that reboots on `2` can reboot forever: the README calls a second `2` after `install`
and a reboot a bug, but `converge` cannot tell it from the legitimate ones before and after MOK
enrollment without keeping state across reboots. The Enter prompt puts a human, who has just read
`verify`'s output, in front of every reboot. It costs no autonomy: the first `install` asks for
the MOK password and MokManager asks for it at the console, so a first setup is attended anyway.
Why not reboot when there is no terminal: `read` fails on a closed stdin, so the guard would
vanish exactly where nobody watches; `converge` exits `4` instead and leaves the reboot to the
caller. Why not return after `systemctl reboot`: it only queues the reboot, and a caller carrying
on would race systemd stopping the machine, so `converge` sleeps until it is killed. The cost we
carry: a tool must hand `converge` the terminal (`</dev/tty`) to get the reboot.

## D_luks_tries — Why document raising `tries=`, even to 0, but never set it from `install`?

Ubuntu 26.04 gives fewer passphrase attempts than `tries=` promises (`R_luks_tries`), and the
instinct that more attempts is a security downgrade is plausible and wrong here. `tries=` is a
liveness bound, not a control: LUKS has no lockout counter, a reset returns the attacker to
attempt one in 5–7 s on this menu-less chain, Argon2id's ~2 s memory-hard cost is the real
anti-hammer and `tries` does not touch it, and a physical attacker images the header and works
offline anyway. `tries=0` gives up only the "gave up guessing" exit; every real error still drops
to the emergency shell. So the README documents raising it, and `/etc/crypttab` stays untouched.
Why not have `install` write `tries=`: where Plymouth swallows the retry prompt the process never
reaches the `tries` check, so it would ship a setting that looks like a remedy and silently isn't;
it widens an authentication bound behind the admin's back in a file we only read; and it would
outlive the off-by-one, fixed in systemd v261. This rests on the confirmed off-by-one alone; the
Plymouth path stays out of user-facing docs until it is reproduced.

## D_no_deb — Why a git checkout plus an `install` script rather than a Debian package?

The scripts stay a checkout the user reads before running. Packaging's one concrete benefit,
dependency management, is owned by `install`, which installs its prerequisites
(`D_package_set`) and guards the rest with precondition checks. Why not a fat deb whose postinst
reconfigures the boot chain: boot-chain surgery in a non-interactive postinst, where a failure
leaves dpkg half-configured and apt broken system-wide — and it cannot complete the reboot-gated
MOK enrollment or the firmware steps anyway. Why not a thin deb that ships the scripts with
`Depends:`: grub-efi, systemd-boot and rEFInd finish setup in postinst only because they sign
with keys the firmware already trusts, never a user-generated MOK, so this package would install
nothing bootable and merely say "now run the script"; real value needs a PPA, GPG signing and
per-release upkeep, for a project that is a bridge until Ubuntu ships this natively (weighed
2026-07-17). The cost we carry: no dpkg triggers (`D_signed_fallback_cp`), and uninstall must be a
standalone script, since reverting needs a verification reboot and `mokutil --delete` is
reboot-gated (`R_mokutil_key_states`).

## D_docker_tests — Why test in a throwaway Docker container with UEFI stubbed rather than on the host, privileged, or in a VM?

`install` deletes UEFI boot entries with `efibootmgr`, enrolls keys with `mokutil`, and needs
root, Ubuntu 26.04 and an ESP; a buggy run on the development host can delete the host's own boot
entries and leave it unbootable, and some firmware misbehaves under unexpected NVRAM writes. So
the BATS suite runs in `ubuntu:26.04`: real root, a real `/etc/os-release`, a filesystem
discarded on exit, the UEFI tools stubbed, and `/sys/firmware/efi` reached through `EFI_SYS_DIR`
because Docker masks it (`R_docker_masked_paths`). Why not `--privileged`: it removes the
isolation that is the point, so a destructive bug escapes onto the host. Why not a real VM with Ubuntu installed: installing,
rebooting through MokManager and toggling Secure Boot in firmware setup is slow, manual and
unscriptable. The cost we carry: roughly the last 20–30% — a signature real firmware accepts, a
UKI that boots, the machine booting — is outside the harness; QEMU + OVMF is a standing idea in
`design/ideas/qemu-ovmf-integration-tests.md`.
