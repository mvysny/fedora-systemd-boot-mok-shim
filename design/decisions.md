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
— on a personal laptop, weighed on security, simplicity and brick risk. Fedora's Microsoft-signed
shim and its UEFI boot entry stay; a Machine Owner Key is generated, enrolled through MokManager,
and signs the boot payload. shim verifies against `MokList`, its own NVRAM variable, separate
from PK/KEK/db (`R_moklist_nvram_reset`). Why not our own PK/KEK/db with `sbctl` and no shim: the
highest security, and the only road with real brick risk — a bad PK leaves firmware that boots
nothing signed, recoverable only by a reflash or a CMOS reset, and vendor-signed option ROMs may
stop working; for this threat model a worse trade than the attack it removes (**Never brick**).
Why not GRUB with a GPG-signed initrd (`check_signatures=enforce`): a second trust chain beside
Secure Boot, a GRUB keyring and initrd signing on every kernel update, in a mode Fedora neither
ships nor tests. The cost we carry: the chain still rests on Microsoft and Fedora never
signing a malicious shim, as the README's Known Limitations state; and a LUKS root is a
precondition, since it is what protects the MOK private key (`D_mok_key_params`).

## D_evil_maid_scope — Why promise only that the installed chain cannot be altered rather than shut out a replacement chain with `MokListX`?

With `db` untouched (`D_shim_mok`), whoever can write the ESP can swap in a different, fully
signed chain: stock Fedora GRUB at `grubx64.efi`, booting the stock initramfs on `/boot`; a
Type 1 entry with a Fedora kernel and their own initrd; or another distribution's
Microsoft-signed shim at `shimx64.efi` (`R_shim_trust_sources`). Any of them can show a fake
passphrase prompt. So the promise covers what `install` builds — no altering its shim → systemd-boot
→ UKI chain unnoticed — and the firmware to-do list makes writing the ESP take the disk out of
the machine. Why not `MokListX` with Fedora's CA plus `MokIgnoreDB`: it closes the first two
paths only, the third stays, and it costs MokManager and the fallback (shim refuses them too),
likely fwupd, and Windows from the systemd-boot menu. The cost we carry: an attacker who can
remove the disk can still capture the passphrase; firmware-owned keys or TPM attestation would
close that, and both break a promise (`design/ideas/replacement-chain.md`).

## D_unencrypted_boot — Why sign the boot chain and leave `/boot` unencrypted rather than encrypt `/boot`?

Fedora's installer leaves `/boot` unencrypted (`R_anaconda_layout`), so the kernel and initramfs
GRUB loads from it are an attacker's to swap. Signing makes that irrelevant: every input of a
signed UKI comes from the encrypted root (`D_kernels_from_modules`), so **`/boot` is leftover
data**. Why not encrypt `/boot` and keep GRUB: the installed chain stays alterable — GRUB and its
first `grub.cfg` stay on the unencrypted ESP, GRUB verifies neither the config nor the initramfs,
and an edited `EFI/fedora/grub.cfg` boots a Fedora kernel with the attacker's initramfs. Both
designs fall to an ESP write (`D_evil_maid_scope`), but ours only to a replaced chain, which
`verify` flags. It costs more too: upstream GRUB opens LUKS2 only with PBKDF2, not Argon2id, so
`/boot` resists brute force less than root (Fedora's GRUB: unverified); its unlock takes tens of
seconds; the passphrase is typed twice without a keyfile in the initramfs; Anaconda does not set
it up. The cost we carry: GRUB-era files stay on `/boot` until their kernels go, for a
replacement chain to boot.

## D_systemd_boot — Why systemd-boot at `grubx64.efi` rather than the UKI itself?

The project first put the UKI directly at `grubx64.efi`, so `install` owned the whole UKI
lifecycle: its own `postinst.d` / `postrm.d` hooks (systemd-boot's are gated on
`bootctl is-installed`, `R_zz_systemd_boot_gate`), a version-sorting script to pick the newest
UKI, and exactly one bootable kernel — the dominant source of bugs. Since 2026-03-31 a MOK-signed
systemd-boot sits at `grubx64.efi` and owns UKI discovery and ranking, kernel-install
integration, cleanup on kernel removal and a menu of every installed kernel. Why not keep the
UKI at `grubx64.efi`: fewer moving parts only on paper — every item above moves into a
component that already does it correctly and that someone else maintains. The cost we
carry: Fedora's package puts nothing on the ESP (`R_systemd_boot_package`), so `install` places
the signed binary itself, at `grubx64.efi` and `EFI/systemd/`; GRUB updates still clobber
`grubx64.efi` (`D_dnf_hook`); and removing the `systemd-boot` package silently breaks the
pipeline (`R_systemd_boot_removal`), which the README warns against. If Fedora signs
systemd-boot itself (OfficiallySignedSystemdBoot, proposed for F46), signing it with the MOK
and keeping it at `grubx64.efi` can go, while the MOK stays for the locally built UKIs, so that
part is kept separable.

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
or daemon, and depends only on OpenSSL; installing `sbsigntools` is the whole setup. Why not
pesign, though it is Fedora's own and signs Fedora's kernels: its two advantages are PKCS#11
hardware tokens and a privilege-separation daemon that keeps the key out of the calling process,
and neither applies — the key is a plain PEM file on an encrypted root (`D_mok_key_params`) and
hardware tokens are out of scope — so the NSS database and `pesignd` would be pure machinery.

## D_fedora_floor — Why Fedora 45+ and package-mode only, with no older release, derivative or bootc?

`install` refuses anything but `ID=fedora` at `VERSION_ID` 45 or later. Fedora supports a release
for about 13 months, so a floor at the current release — 45 when the fork was made, 2026-12-07 —
costs a user at most one upgrade; dracut is Fedora's default and only initrd generator, so
requiring it costs nothing. Why not 44 and earlier: nothing here was run on them, and documented
untested support is worse than none. Why not RHEL, CentOS Stream or another derivative: a
different vendor certificate in shim, an older systemd, and none of it tested. Why not
image-mode (bootc): bootupd, not RPM scriptlets, copies GRUB and shim to the ESP, and `/usr` is
read-only, so neither the update hook nor the `.efi.signed` beside systemd-boot carries over. The
cost we carry: Fedora is moving its boot-loader packaging — `BootLoaderUpdatesPhase1`, accepted
for F44, still leaves the ESP copy step undefined on F45, and a signed systemd-boot is proposed for
F46 — so each release is re-checked before the floor moves; and dracut's host-only defaults
freeze host state into the initrd at build time (`R_dracut_hostonly`).

## D_fedora_only — Why a Fedora-only fork of the Ubuntu project rather than one repo for both distros?

The project began on Ubuntu, and its core idea is to drive the distribution's own pipeline,
which differs at nearly every step: package manager and update hook, how a new kernel reaches
kernel-install (a dpkg bridge there, the kernel RPM's own scriptlet here,
`R_kernel_rpm_scriptlets`), GRUB and shim packaging, shim's folder on the ESP, and the default
disk layout (`R_anaconda_layout`). One script would branch on the distribution at almost every
step, and most research would carry two versions. So on 2026-12-07 the repo was forked with its
git history, and the Ubuntu-only parts were deleted or rewritten; research entries not yet
redone open with an **Ubuntu-sourced** line. The cost we carry: what is shared — the MOK
lifecycle, `sbsign`, `verify`'s signature checks — drifts apart; fixes move by `git
cherry-pick`, and research that applies to both, such as `R_shim_trust_sources`, is done once
and ported.

## D_mok_key_params — Why RSA 4096, no passphrase and a 100-year certificate?

The MOK is a self-signed trust anchor for one machine, used only when a kernel is installed or
rebuilt, with no revocation infrastructure — no CRL, no OCSP. So: RSA 4096, `-nodes`,
`-days 36500`. Why not RSA 2048: NIST-approved only to roughly 2030, short of the certificate's
life, while 4096's ~4× signing cost is milliseconds on a rare offline operation. Why not an
expiry: it serves no security purpose — replacement after a compromise is `mokutil --delete` and
a fresh enrollment whatever the dates — and would only stop the boot chain one day without
warning. Why not a passphrase on the key: it guards against the threat the LUKS root already
covers, and it breaks unattended kernel updates — ukify reads the key inside every `dnf upgrade`
that brings a kernel, so dnf would stop and prompt. The cost we carry: without an encrypted root
the private key is readable by anyone with physical access. That configuration is out of scope,
which makes the encrypted root a precondition of **The installed chain cannot be altered**, not a
recommendation.

## D_mok_lifecycle — Why does `install` block on MOK enrollment before doing any pipeline work?

Enrollment is reboot-gated: `mokutil --import` only queues a key, and MokManager commits it
before the OS starts (`R_mokutil_key_states`). So `install` is re-runnable and works out, at step
2, where the machine is: enrolled → continue; pending → remind and exit, without re-importing,
which would demand a new one-time password; otherwise — no key yet, or MokManager was dismissed —
`--import` and exit for the reboot. Nothing past step 2 runs until the key is enrolled. Why not
do the pipeline work first and enroll last: blocking first guarantees shim can already verify
the signature by the time step 7 replaces `grubx64.efi`, so power loss or an accidental reboot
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

## D_akmods_mok — Why two MOKs, with akmods' narrowed upstream, rather than one key or narrowing it from `install`?

NVIDIA's driver and other akmods modules need akmods' key enrolled. As shipped, that key can
also sign boot images, and the `akmods` user, which runs the modules' build scripts, can read it
(`R_akmods_mok`). A non-root compromise would yield a key shim trusts for systemd-boot and UKIs,
and with a later ESP write it could alter the installed chain in place. So two keys: ours,
readable by root only, signs the boot chain; akmods' should carry the module-only EKU, which
shim refuses for boot images while Fedora's kernel still loads modules by it. That is a
one-line fix in akmods' `cacert.config.in`, filed as rhbz#2592936
(https://bugzilla.redhat.com/show_bug.cgi?id=2592936). Why not one key: either way round,
our boot key would sit where the `akmods` user can read it. Why not have `install` make a
module-only key and point kmodtool at it: a key, an RPM macro and an `akmods` group that does not
exist until akmods is installed, all for machines that need no third-party modules; the
maintainer's do not, and can wait for upstream. Why not regenerate akmods' key from `install`:
`install` edits no file it does not own. The cost we carry: until the fix ships, a user who
enrolls akmods' key as RPM Fusion says has a second key that can sign the boot chain, which only
the README and `verify` check 18 warn about.

## D_package_set — Why name four packages in one dnf call rather than rely on dependencies?

`systemd-ukify` builds and signs the UKI, `sbsigntools` signs systemd-boot,
`libdnf5-plugin-actions` runs the update hook (`D_dnf_hook`), and `systemd-boot-unsigned` ships
the two binaries `install` uses directly: the `linuxx64.efi.stub` ukify embeds and the
`systemd-bootx64.efi` step 7 signs. ukify already requires the last one on
x86-64 (`R_systemd_boot_package`), but step 3 names what `install` uses rather than lean on a
packaging detail that differs between distros — on Ubuntu the stub was only a Recommends — and
still checks the stub exists afterwards. One call, because none of the four runs anything when
installed: no UKI is built and nothing is written to the ESP or NVRAM until `install` does it
itself, in order. Why not two calls, as the Ubuntu original made: there, installing systemd-boot
ran `bootctl install` and built UKIs, so ukify and the config had to be in place first; Fedora's
package does neither. `bootctl` ships in `systemd-udev`, on every Fedora, so step 5 has it
without asking. The cost we carry: a renamed package fails step 3 loudly, which is the point.


## D_esp_size_check — Why check the ESP's size and free space before writing to it, at 500 and 400 MiB?

Every UKI lands on the ESP — Fedora's `/boot` is not XBOOTLDR (`R_anaconda_layout`) — and a Fedora UKI is about
75 MiB, the kernel plus its host-only initrd (`R_uki_size`). dnf keeps three kernels, and a
kernel update holds a fourth until the oldest goes, so the peak is four UKIs, ~300 MiB, beside the
~20 MiB Fedora puts there. Step 5 runs before anything is written to the ESP and aborts under
500 MiB total or 400 MiB free. Free space is checked on its own because an ESP shared with
Windows passes on size and still has no room. On a repair run the installed kernels' UKIs count
as free: step 9 rebuilds each in place (`R_uki_size`), and without them a nearly full ESP refused
the very repair `verify` asked for (on the Ubuntu original). A UKI with no installed kernel is
never rebuilt, so it does not count. Why no warning under 1 GiB, as on Ubuntu with its ~100 MB
UKIs: Anaconda's 600 MiB default holds the peak with room, and a warning on every default install
teaches users to skip warnings. Why not size alone: it misses a full ESP. The cost we carry: the
peak holds the removed kernel's UKI too, until the dnf hook removes it at the end of the
transaction (`D_orphan_uki_removal`).

## D_esp_umask_check — Why does `install` only check the ESP's mount mask rather than fix `/etc/fstab`?

Only root needs the ESP. Anaconda already mounts it `umask=0077`, which the kernel reports as
`fmask=0077,dmask=0077` (verified on the F45 VM, 2026-12-08), so step 6 accepts either form and
otherwise warns, naming what to add. Why not edit the ESP's fstab line, as the Ubuntu original
did: it is not our file (**`install` edits no file it does not own**), and the edit was wrong — it
looked for `umask=0077` in what the kernel reports, never found it, and its `sed` turned
Anaconda's `umask=0077,shortname=winnt` into `,shortname=winnt`, a broken line, then remounted.
The cost we carry: a non-default ESP mount stays world-readable until the user acts; `verify`
check 5 warns and leaves it to them.


## D_esp_path_detection — Why detect the ESP once and write its path literally rather than re-detect it in the hook?

The ESP is `/boot/efi` on a stock Fedora but may be `/efi` or elsewhere, and hard-coding
`/boot/efi` would break a non-standard layout silently. Step 5 runs `bootctl --print-esp-path`
once — it scans mounted vfat filesystems at well-known paths, so it works before systemd-boot is
installed — aborts if it fails, and step 8 writes the result literally into the actions file as
the hook's argument. That file is no shell: it splits on spaces and expands `${…}` and backslash
escapes (`R_dnf_actions_plugin`), so step 5 also refuses a path with anything but letters,
digits and `/._-`. Why not re-detect inside the hook: it runs unattended at dnf time, where a
temporarily unmounted ESP turns detection into a new failure mode, for no gain on a machine whose
ESP does not move. The cost we carry: an ESP remounted elsewhere needs `install` re-run, which is
why `verify` check 14 compares the hook's path against the currently detected one.

## D_config_ownership — Why overwrite the project's config files silently but never `/etc/kernel/cmdline`?

`install.conf`, `uki.conf`, `90-no-rescue-image.conf` and the update hook are entirely the
project's, with no reason for a user to edit them, so every run overwrites them — a re-run is
self-healing after corruption or a partial failure. `/etc/kernel/cmdline` is baked into every UKI
and users do edit it, for kernel flags or kdump parameters, so `install` creates it if absent,
carries on if it matches what it would derive, and otherwise prints both values and waits for
the user, never overwrites. Why not diff-and-pause for all of them: nothing is preserved by
pausing over a file nobody touched, and the prompt trains the user to page past it. Why not
overwrite `cmdline` too: it clobbers intentional edits on exactly the re-run that repairs
something else. The cost we carry: two kinds of file — the static ones live in `root/`, copied
verbatim and compared byte for byte by `verify`; `cmdline` is per-machine and generated
(`D_cmdline_derivation`).

The match ignores spacing: both sides have runs of whitespace collapsed to one space and none at
either end, while the prompt shows them as they are. Anaconda writes the file with a trailing
space (`R_anaconda_layout`), the Cloud image with a double one (`design/testbed.md`), and either
stopped `install` at a prompt with nothing to decide. Why not keep the spacing inside a quoted
value, `foo="a  b"`, which the kernel does keep: that takes a parser for a case never seen, and
the prompt only informs — the file is kept either way. At end of input, with nothing piped to a
`sudo ./install` over ssh, the prompt fails with an `ERROR:` naming the file. Why not keep the
file and go on, as Enter does: the prompt is where the admin learns that the file every UKI is
built from is not what booted, and going on signs it in unseen; a script answers with a piped
Enter, and the setup script of `D_verify_exit_status` runs attended. The costs we carry: a quoted
value that differs only in spacing reaches the UKI without a prompt, and an unattended run that
meets a real difference must pipe its Enter.

## D_no_rescue_image — Why switch off dracut's rescue image rather than sign it as a UKI?

`dracut-config-rescue`, installed by default, turns on `51-dracut-rescue.install`, which builds
a generic initrd once per machine and writes a Type 1 loader entry for it, kernel and initrd as
loose files (`R_dracut_rescue_plugin`). Usually they land in `/boot`, which systemd-boot cannot
read; but whenever `$ESP/<entry-token>/` exists they land on the ESP, an entry whose initrd
nothing verifies — the hole this project closes. Step 4 installs
`/etc/dracut.conf.d/90-no-rescue-image.conf` with `dracut_rescue_image="no"`, the switch
`dracut.conf(5)` documents; it sorts after the package's `02-rescue.conf`, so it wins. Why not a
signed rescue UKI: its initrd is 275 MB on the F45 VM, half the default ESP, and systemd-boot
already offers every installed kernel. Why not mask the plugin with a `/dev/null` symlink: it
works too, but the setting is the documented interface, and a file in `root/` is one `verify`
already compares (`D_config_ownership`). The cost we carry: no generic rescue initrd — a machine
that no installed kernel boots recovers from a live USB, as the README describes; the rescue
files already in `/boot` stay as leftover data.


## D_cmdline_derivation — Why derive `/etc/kernel/cmdline` from `/proc/cmdline` minus only what GRUB, kernel-install and systemd-stub add?

The running command line is the configuration known to work on this machine, so step 4 keeps it
verbatim — `rhgb`, `quiet`, `root=`, `rd.luks.uuid=` and whatever else — except two tokens that
are not admin policy. `BOOT_IMAGE=` is a GRUB artefact pointing into GRUB's filesystem.
`systemd.machine_id=` is re-injected into the UKI's `.cmdline` by kernel-install at every build
when the entry-token equals the machine-id, our layout (`R_ukify_plugin`); kept, it imported a
machine-specific value and raised a phantom "cmdline differs" prompt on every re-run, until it was
stripped on 2026-07-17. Why not filter further, dropping `rhgb quiet` say: a selectively
filtered cmdline behaves differently from the tested system and makes failures harder to
attribute. Why not keep `systemd.machine_id=` in the file: its home is `/etc/machine-id`, a copy
drifts on a clone or a machine-id reset, and the deployed UKI is byte-identical either way. The
file stays machine-agnostic, safe to template or commit to config management.

On a re-run after the switch the running kernel came from a UKI, and systemd-stub may have
appended `console=` after `.cmdline` (`R_stub_console`): on the F45 VM a phantom diff again, the
same prompt on every re-run. `install` tells that boot by the stub's `StubInfo` EFI variable and drops
`systemd.machine_id=` and everything after it, since `60-ukify.install` appends that token last
(`R_ukify_plugin`). Why not strip `console=`: on a GRUB boot it is the admin's, and the stub
appends only when `.cmdline` has none, so a token alone cannot tell whose it is. Why not read the
UKI's `.cmdline`: it needs the ESP, detected only in step 5, and a tool to read PE sections, for
the same answer. Why cut only on a stub boot: elsewhere nothing puts the token last, so a cut could drop the
admin's own arguments. The cost we
carry: a UKI built with an entry-token other than the machine-id has no token to cut at, so
the stub's additions reach the prompt there.

## D_dnf_hook — Why a dnf actions hook after every transaction to restore `grubx64.efi` rather than removing GRUB or adding a file trigger?

`grub2-efi-x64`'s `%posttrans` copies GRUB over `EFI/fedora/grubx64.efi`, our systemd-boot, on
every update (`R_grub2_efi_scriptlet`). Step 3 installs `libdnf5-plugin-actions`; step 8 writes
`/usr/local/libexec/uki-restore` and the `99-uki-restore.actions` line that runs it after every
transaction on the host, past every scriptlet (`R_dnf_actions_plugin`). It re-signs `.efi.signed`
and copies it to both ESP paths, as step 7 does. Every transaction, not only GRUB's: a package
filter saves one `sbsign` and loses the repair after a plain `rpm -U`. `raise_error=1` and no
`|| true`: a failed copy fails dnf loudly, since GRUB left at `grubx64.efi` boots silently on the
next reboot. Why not remove GRUB: the package owns `grubx64.efi`, so removing it deletes whatever
sits there, our systemd-boot. Why not an RPM file trigger: it needs a package of ours
(`D_no_rpm`). The cost we carry: `rpm` and `dnf --noplugins` bypass the hook — GRUB put back, or a
systemd-boot update left unsigned while the older signed copy boots (`R_rpm_unowned_files`),
until the next dnf run or `install`; `verify` catches both, the second by the `LoaderInfo`
version, which every RPM update changes (`R_bootctl_update`), not by the bytes, which sbsign
may change beyond the signature it appends; GNOME Software hides a failure — after an offline update it
reports success, online it shows only the plugin's exit code — so "loudly" holds on the command
line alone (`R_dnf_actions_plugin`); the hook must keep its stdout empty, which the plugin reads
as commands.

## D_orphan_uki_removal — Why remove a removed kernel's UKI from the dnf hook rather than from a kernel-install plugin?

`kernel-core`'s `%preun` asks kernel-install to remove Type 1 entries only, so its UKI stays in
`EFI/Linux/` (`R_kernel_rpm_scriptlets`): with dnf's three installed kernels, one ~75 MB orphan
per kernel update until the 600 MiB ESP fills. After restoring systemd-boot, the hook runs
`kernel-install remove <ver> --entry-type type2`, the call Fedora's `kernel-uki-virt` makes for
its own UKI, for every UKI with this machine's entry token whose
`/usr/lib/modules/<ver>/vmlinuz` is gone, the test that decides which kernels get a UKI
(`D_kernels_from_modules`). It keeps the running kernel's UKI, which only `rpm -e` can orphan.
Why not an `/etc/kernel/install.d/` plugin that ignores `type1`: it would run inside a scriptlet
whose `|| exit 0` swallows its failure, and never see the orphans left before `install`; the hook
compares state on every transaction and fails loudly. The cost we carry: the hook reads the entry
token as kernel-install(8) documents it, `/etc/kernel/entry-token` else the machine ID; with
neither, it cannot tell its UKIs from another install's, so it removes none and warns.

## D_shim_fallback — Why leave Fedora's shim at `EFI/BOOT/BOOTX64.EFI` rather than put signed systemd-boot there?

After an NVRAM reset the firmware boots `EFI/BOOT/BOOTX64.EFI`. On Fedora that is shim, with
`fbx64.efi` beside it and `EFI/fedora/BOOTX64.CSV` naming the loader, all written by `shim-x64`
on every update (`R_shim_fallback`): shim runs the fallback, which recreates the "Fedora" entry
and boots shim → `grubx64.efi`, our systemd-boot — recovery with nothing for the user to do,
unless the firmware refuses the new entry or a MOK request is pending. The Ubuntu original put
signed systemd-boot there instead, a binary the firmware rejects, since it verifies against db, not the MOK, and kept recovery manual. Why
not do the same here: every `shim-x64` update writes shim back, so `install` and the hook would
fight the package for a fallback that can only fail. So `install` writes systemd-boot to two
paths, `EFI/fedora/grubx64.efi` and `EFI/systemd/`. The cost we carry: `EFI/BOOT/` is Fedora's;
if its fallback misbehaves, the README's manual recovery — recreate the entry with `efibootmgr`,
re-enroll the MOK after a full wipe (`R_moklist_nvram_reset`) — is the path.


## D_rebuild_all_ukis — Why does `install` rebuild every UKI unconditionally rather than only missing or stale ones?

A host booted one kernel while a newer one was installed with no UKI for it, and re-running
`install` fixed nothing: it got UKIs only as a side effect of installing systemd-boot, which built
them on first install only — found 2026-09-06 on the Ubuntu original. On Fedora the kernel
package's own `kernel-install add … || exit 0` leaves the same state behind silently
(`R_kernel_rpm_scriptlets`). Step 9 calls the sibling `rebuild-ukis` for every installed kernel
(`D_kernels_from_modules`), and a failure fails the run; calling the sibling keeps the hand-run
repair path and the `install` path identical by construction. Why not rebuild only
what is missing or stale: staleness is invisible in a file listing — an edited `cmdline` or
`uki.conf` leaves existing UKIs carrying the old command line inside — so any conditional cheap
enough to write misses exactly that, and brings back "sometimes it doesn't rebuild". The cost we
carry: a first run repeats one dracut + ukify pass per kernel, a minute or two, for a rule with no
exceptions — `install` always leaves every installed kernel with a current UKI, so re-running it
is a correct answer to a `verify` failure.

## D_kernels_from_modules — Why take the installed kernels from `/usr/lib/modules/*/vmlinuz` rather than `/boot/vmlinuz-*`?

`rebuild-ukis` hands each kernel image it finds to `kernel-install add`, and the UKI built from
it is signed with the MOK; `install` step 5 and `verify` check 11 count kernels by the same rule.
Fedora leaves `/boot` unencrypted, so an image read from there is one an attacker with brief
access could have swapped — and the next rebuild would sign it, breaking **`/boot` is leftover
data**. The kernel RPM ships its image at `/usr/lib/modules/<ver>/vmlinuz` on the encrypted
root and hands kernel-install that path itself (`R_kernel_rpm_scriptlets`); the version is the
directory name. `/boot` would be wrong functionally too: under `layout=uki` `20-grub.install`
no longer copies new kernels there, and its `vmlinuz-0-rescue-<machine-id>` is not a kernel
version. A directory with no `vmlinuz` — modules left behind by a removed kernel — is not a
kernel. Why not `kernel-install add-all`: one call, but no per-kernel line in the output and the
same enumeration underneath, so it buys nothing.

## D_further_steps_manual — Why are Secure Boot and firmware hardening documented rather than enforced by `install`?

The promise needs the signed chain, Secure Boot on, a firmware password and removable-device
boot disabled — the last two make writing the ESP take the disk out (`D_evil_maid_scope`) — and
only the first is something a script can do. The README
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

## D_luks_tries — Why document raising `tries=`, even to 0, but never set it from `install`?

Fedora's default `tries=3` gives three prompts (`R_luks_tries`), so there is nothing to
repair; the README still documents raising it, because the instinct that more attempts is a
security downgrade is plausible and wrong here. `tries=` is a liveness bound, not a control:
LUKS has no lockout counter, a reset returns the attacker to attempt one in 5–7 s on this
menu-less chain, Argon2id's ~2 s memory-hard cost is the real anti-hammer and `tries` does not
touch it, and a physical attacker images the header and works offline anyway. `tries=0` gives
up only the "gave up guessing" exit; every real error still drops to the emergency shell. So
the README documents raising it, and `/etc/crypttab` stays untouched. Why not have `install`
write `tries=`: it widens an authentication bound behind the admin's back in a file we only
read, and it would fix nothing — the off-by-one that once cost a prompt is gone since systemd
v261, and where Plymouth swallows the retry prompt the process never reaches the `tries` check
anyway. The Plymouth path stays out of user-facing docs until it is reproduced.

## D_no_rpm — Why a git checkout plus an `install` script rather than an RPM?

The scripts stay a checkout the user reads before running. Packaging's one concrete benefit,
dependency management, is owned by `install`, which installs its prerequisites
(`D_package_set`) and guards the rest with precondition checks. Why not a fat RPM whose scriptlet
reconfigures the boot chain: boot-chain surgery in a non-interactive scriptlet, where a failure is
either swallowed by `|| :` or fails a transaction carrying unrelated updates — and it cannot
complete the reboot-gated MOK enrollment or the firmware steps anyway. Why not a thin RPM that
ships the scripts with `Requires:`: GRUB, shim and systemd-boot finish setup in scriptlets only
because they are signed with keys the firmware already trusts, never a user-generated MOK, so this
package would install nothing bootable and merely say "now run the script"; real value needs a
COPR repository, signing and per-release upkeep, for a project that is a bridge until Fedora ships
a signed systemd-boot. The cost we carry: no RPM file triggers, the native way to react when
`grub2-efi-x64` or `shim-x64` rewrites the ESP, so the dnf hook stands in (`D_dnf_hook`) and a
plain `rpm -U` bypasses it; and uninstall must be a standalone script, since reverting needs a
verification reboot and `mokutil --delete` is reboot-gated (`R_mokutil_key_states`).

## D_container_tests — Why unit-test in a throwaway podman container and boot-test on a snapshotted VM, rather than on a real machine?

`install` deletes UEFI boot entries with `efibootmgr`, enrolls keys with `mokutil`, and needs
root, Fedora 45 and an ESP. So the BATS suite runs in `fedora:45`: real root, a real
`/etc/os-release`, a filesystem discarded on exit, the UEFI tools stubbed, and `/sys/firmware/efi`
reached through `EFI_SYS_DIR` because podman masks it (`R_container_masked_paths`). What the suite
cannot reach — a signature real firmware accepts, a UKI that boots, the machine booting, roughly
the last 20–30% — is tried on a testbed VM nested in the development machine
(`design/testbed.md`), after a snapshot: a buggy run can delete its boot entries and leave it
unbootable, and the snapshot is the undo. Why not `--privileged`: it removes the isolation that is
the point, so a destructive bug escapes onto the host. Why not boot-test on a machine someone
works on: a bad NVRAM write there costs real work, and some firmware misbehaves under unexpected
NVRAM writes; a VM snapshot costs a minute. The cost we carry: `testbed/vm` scripts the VM,
MokManager included, but a boot test's checks are run and read by hand, and a forgotten snapshot
loses the VM; asserted runs are a standing idea in `design/ideas/qemu-ovmf-integration-tests.md`.
Why podman rather than Docker: Fedora ships it and the development VM has no Docker; rootless, a
container's root is not the host's.
