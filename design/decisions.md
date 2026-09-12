# Decisions

Why this project is the way it is: one entry per decision *already taken*, with the
roads not taken. Not what the code does (`solution.md`, `solution-verify.md` and the
scripts' own comment headers), not what must hold (`requirements.md`), not what upstream
does (`research.md`).

- Cite an entry by slug — `D_<slug>` — never by position. `grep '^## D_' design/decisions.md`
  is the index; there is no table of contents.
- **An entry is earned by what happened, not by having had an alternative:** the decision shaped
  what the project is (reverse it and the README's first paragraph changes), or it cost research
  the next person would otherwise redo — and *Rejected:* then says what was done to rule the road
  out. A tool, a library among equals, the CI host, a version bump: a comment at the site of the
  choice, never an entry. Nothing about `design/` itself is an entry.
- Entries are mutable: refine in place, newest first. A *shipped* decision that is reversed
  keeps its entry as a tombstone (`Status: Superseded by D_<slug>`); the replacement is written fresh.
- Shape: `## D_<slug> — <title> (<decided date>)`, then **Status**, **Context**, **Decision**,
  one **Rejected: …** paragraph per alternative, **Consequences**.
- **The oldest entry — at the bottom — is the ruler**: later entries are trimmed to its length,
  never the other way round.

---

## D_rebuild_all_ukis — `install` ends by rebuilding every UKI, unconditionally (2026-09-06)

**Status:** Accepted; shipped.

**Context.** A host booted `7.0.0-30-generic` while `-31` was installed: `/boot/vmlinuz` and
`grub.cfg` pointed at `-31`, but no UKI for it existed on the ESP, and the UKI is the only boot
artifact — so the machine quietly kept booting the older kernel. Re-running `install`, the
natural response, fixed nothing: the script never called `kernel-install` itself, it got UKIs
only as a side effect of `apt install systemd-boot`, whose postinst runs `kernel-install add`
for all kernels **on first install only**.

**Decision.** Step 11 of `install` invokes the sibling `rebuild-ukis` script for every kernel in
`/boot/vmlinuz-*`, always, and a failure fails the whole run. Calling the sibling rather than
inlining the loop keeps the hand-run repair path and the `install` path identical by
construction; its presence is therefore checked in the precondition block, not at step 11.

**Rejected: rebuild only what is missing or stale.** Staleness is not detectable from a file
listing — a re-run that edited `/etc/kernel/cmdline` or `uki.conf` leaves existing UKIs carrying
the *old* command line baked inside. Any conditional cheap enough to write would miss exactly
that, and would reintroduce the "sometimes it doesn't rebuild" surprise that produced this entry.

**Consequences.** A first run repeats one dracut+ukify pass per kernel, a minute or two, for the
rule "install always leaves every installed kernel with a current UKI" with no exceptions to
remember. `verify`'s check-11 hint still names `sudo ./rebuild-ukis` as the narrower fix, but
re-running `install` is now a correct answer too, which it was not before. `rebuild-ukis` gained
a `nullglob` guard in the same change — its loop previously handed `kernel-install` the literal
string `/boot/vmlinuz-*` on a `/boot` with no kernels.

---

## D_luks_tries — Raising `tries=` is safe, and `install` still does not set it (2026-08-24)

**Status:** Accepted; shipped (as documentation — no code change).

**Context.** Ubuntu 26.04 gives fewer passphrase attempts than `tries=` promises, on two counts
(`research.md`, "LUKS passphrase retries"). The obvious remedy is to raise `tries=`, and the
instinct that "unlimited passphrase attempts must be a security downgrade" is strong, plausible,
and wrong on this platform — without a written entry it gets re-litigated on every read of the
README's passphrase chapter.

**Decision.** Document raising `tries=`, up to and including `tries=0` (unlimited), as a
supported remedy; `install` leaves `/etc/crypttab` alone. `tries=` is a liveness bound, not a
security control: LUKS has no lockout counter, a reset returns the attacker to attempt #1 in
5–7 s on this menu-less chain, and the real anti-hammer is Argon2id's ~2 s memory-hard cost,
which `tries` does not touch. A physical attacker images the LUKS2 header and works offline
anyway. What `tries=0` gives up is only the "gave up guessing" exit — every real error
(`r != -EAGAIN`) still drops to the emergency shell.

**Rejected: have `install` write `tries=`.** It would not fix the common case — where Plymouth
swallows the retry prompt the process never reaches the `tries` check — so it would ship a
setting that looks like a remedy and silently isn't. It also widens an authentication bound
behind the admin's back in a file we otherwise only read, and would outlive the bug: the
off-by-one is fixed in systemd v261.

**Consequences.** The README chapter carries the explanation, both workarounds and the
situational recommendation (`tries=0` at a machine you sit at, a bound when headless). This
entry rests solely on the confirmed off-by-one; the Plymouth path is unobserved and stays out
of the user-facing docs until it is reproduced.

---

## D_no_deb — Distribute as a git repo plus an `install` script, not a Debian package (2026-07-17)

**Status:** Accepted; shipped.

**Context.** Shipping `install` / `verify` / `rebuild-ukis` as a `.deb` was weighed in two
variants, for dependency management and clean uninstall.

**Decision.** Stay a checkout plus a script the user reads before running. Dependency management
— the packaging road's one concrete benefit — is owned by `install` instead: it `apt install`s
its runtime prerequisites (`D_package_set`) and guards the rest with precondition checks.

**Rejected: a fat deb whose postinst does the reconfiguration.** Boot-chain surgery in a
non-interactive postinst; a failure leaves dpkg half-configured and apt broken system-wide; and
it cannot complete the reboot-gated MOK enrollment or the manual firmware steps regardless.

**Rejected: a thin deb that ships the scripts to `/usr/bin` and declares `Depends:`.** It cannot
encapsulate the one step that defines the project. grub-efi, systemd-boot and rEFInd all finish
their boot-chain setup in postinst, but only because they sign with keys the firmware already
trusts — never a user-generated MOK. So the package would install nothing bootable and merely
print "now run the script", breaking the install-and-done convention every bootloader deb
honours. Real value would need a PPA plus GPG signing and per-release upkeep, against a project
that is a temporary bridge until Ubuntu ships this natively.

**Consequences.** No dpkg triggers are available to us, which is one leg of `D_signed_fallback_cp`.
Uninstall belongs in a standalone script (`design/ideas/uninstall-script.md`) — `dpkg -r` would
remove files but reverting the boot chain needs a verification reboot and cannot run safely in a
non-interactive `prerm`, and `mokutil --delete` is reboot-gated anyway (`research.md`, "mokutil").

---

## D_no_nvram_self_recovery — No shim at `EFI/BOOT/`; NVRAM-reset recovery stays manual (2026-07-17)

**Status:** Accepted; shipped (nothing was built).

**Context.** After an NVRAM reset the firmware falls back to `EFI/BOOT/BOOTX64.EFI`, which holds
a MOK-signed systemd-boot the firmware rejects — it verifies against its own db, not the MOK — so
the fallback is dead under Secure Boot. The proposed fix: put MS-signed **shim** at
`EFI/BOOT/BOOTX64.EFI` and MOK-signed systemd-boot at `EFI/BOOT/grubx64.efi`, making the fallback
self-boot.

**Decision.** Don't. Document the manual recovery in the README instead, in both branches — MOK
intact → recreate the boot entry; full wipe that also took `MokList` → re-enroll — with Secure
Boot left on throughout.

**Rejected: build the self-recovering fallback.** Feasibility was confirmed rather than assumed,
and is recorded so it need not be re-derived: shim resolves its second stage *relative to its own
directory* (`research.md`, "shim's grubx64.efi hardcoding"), so shim at `EFI/BOOT/` would load
`EFI/BOOT/grubx64.efi`; the delta was two `cp`s in `install` and the APT hook plus a `verify`
tweak. Three things killed it. The manual path is documented and safe, so the user-facing need is
already met. Its strongest argument — removing the *temptation to disable Secure Boot* to get
booting again, which an Evil Maid can bet on — was captured by a README warning instead, no code.
And it carries permanent upkeep for a rare event: `bootctl update` rewrites
`EFI/BOOT/BOOTX64.EFI` with an unsigned binary on every systemd-boot upgrade, so the APT hook
would have to restore *two* files forever.

**Consequences.** `EFI/BOOT/BOOTX64.EFI` stays systemd-boot, which is why `D_signed_fallback_cp`
targets that path. Had this landed, that third `cp` would have moved to `EFI/BOOT/grubx64.efi`.
Graduated from `design/ideas/nvram-reset-recovery.md`, since deleted; its research nuggets are
in `research.md`.

---

## D_signed_fallback_cp — Keep `EFI/BOOT/BOOTX64.EFI` current with a third `cp`, not a dpkg trigger (2026-07-17)

**Status:** Accepted; shipped.

**Context.** The removable-media fallback was left unsigned: at install, `bootctl install` runs
before `.efi.signed` exists, so it deploys the *unsigned* binary there. The assumption that
`systemd-boot-update.service` would correct it on a later boot turned out to be false — confirmed
on a real 26.04 install, `verify` still reported `BOOTX64.EFI` unsigned after many reboots.
`bootctl update` is **version-gated** ("same boot loader version in place already, skipping"), so
it refreshes `EFI/BOOT/` only on a genuine version bump, never at the same version, regardless of
signature.

**Decision.** Add a third `cp` of `.efi.signed` to `EFI/BOOT/BOOTX64.EFI` in step 9 *and* in the
APT hook. It is the only mechanism that corrects the same-version case, works now, needs no
packaging, and behaves identically if this ever does become a deb.

**Rejected: a dpkg file trigger** (`interest-noawait` on the systemd-boot binary) that re-signs
during dpkg processing, *before* systemd-boot's postinst calls `bootctl update`, so `.efi.signed`
is already current when bootctl picks it up. Prior art exists (a copyninja blog post on personal
Secure Boot setups). It requires a `.deb` we have decided against (`D_no_deb`) — hand-writing
`/var/lib/dpkg/info/<pkg>.triggers` and poking dpkg's private database is unowned and fragile —
and even with one the timing win targets a near-cosmetic property: `EFI/BOOT/` is reached only on
NVRAM reset, where a MOK-signed binary fails firmware verification anyway (`D_no_nvram_self_recovery`).

**Consequences.** Because the signature there has no effect on normal boot, `verify` treats a
bad or missing one as a **WARN** with an inline explanation, not a FAIL — the one signature check
in `solution-verify.md` that is not fatal.

---

## D_cmdline_derivation — `/etc/kernel/cmdline` is `/proc/cmdline` minus `BOOT_IMAGE=` and `systemd.machine_id=` (2026-07-17)

**Status:** Accepted; shipped. Extends the original 2026-03-30 rule with the machine-id strip.

**Context.** Step 4 derives `/etc/kernel/cmdline` from `/proc/cmdline`. `BOOT_IMAGE=` is a GRUB
artifact pointing into GRUB's filesystem and means nothing to systemd-stub. `systemd.machine_id=`
looked like admin policy but is not: kernel-install re-injects it into the UKI's embedded
`.cmdline` at every build when the entry-token equals the machine-id — our layout — verified in
`60-ukify.install:203-205` (`research.md`). Deriving verbatim therefore imported a
machine-specific value into the file and flagged a phantom "cmdline differs" prompt on every
re-run.

**Decision.** Strip both tokens, keep everything else verbatim — `quiet`, `splash`, `ro`,
`root=`, `rd.luks.uuid=` and whatever else the running system carries. The machine-id strip is a
second `sed` clause anchored on the exact `systemd.machine_id=` token, so other `systemd.*`
parameters are untouched.

**Rejected: filtering further** (dropping `quiet splash`, say). The running cmdline is the
configuration known to work on this machine; a selectively filtered one behaves differently from
the tested system and makes failures harder to attribute.

**Rejected: keeping `systemd.machine_id=` in the file.** The machine ID's canonical home is
`/etc/machine-id`, so duplicating it invites drift on a clone or a machine-id reset, and it buys
nothing: the injection guard is idempotent, and kernel-install re-adds the parameter
deterministically at the next build.

**Consequences.** `/etc/kernel/cmdline` stays machine-agnostic and safe to template, copy or
commit to config management. The deployed UKI is byte-identical either way.

---

## D_ubuntu_floor — Ubuntu 26.04+ only; no backport to 24.04 LTS (2026-04-16)

**Status:** Accepted; shipped. Supersedes the original 25.10 floor.

**Context.** The support policy is the latest Ubuntu LTS plus the latest non-LTS release when it
is newer; 25.10 was dropped when 26.04 LTS became the target and reached EOL in July 2026.

**Decision.** `install` refuses anything below 26.04, checked against `/etc/os-release`.

**Rejected: supporting 24.04 LTS and earlier.** They default to initramfs-tools, so the pipeline
would need compatibility work that has never been attempted or verified, and documenting untested
support is worse than documenting none. 26.04 also ships the newest toolchain — dracut as the
default initrd generator, systemd 259, `systemd-ukify` as a first-class package — and the
dracut + ukify + kernel-install pipeline has a history of inter-tool bugs ironed out across
systemd v252–258 (broken staging-area handoff in v254, dracut VMA fixes, ukify config path
issues, the v258 hook relocation). Targeting the newest stack means inheriting fixes rather than
working around them.

**Consequences.** Users on older releases are told not to follow the guide without independently
verifying compatibility. 6.17.0 HWE kernels carried over from a 25.10 dist-upgrade remain a
transitional gap — their maintainer scripts scan only `/etc/kernel/`, so they get no UKI
lifecycle (`solution.md`, "Known gap").

---

## D_dkms_mok_faq — Document the DKMS MOK coexistence in a README FAQ (2026-04-09)

**Status:** Accepted; shipped.

**Context.** Upgrading `shim-signed` past 1.34.7 on a system with DKMS modules makes Ubuntu
generate its own MOK at `/var/lib/shim-signed/mok/MOK.der` and enroll it via MokManager. A user
of this project then meets a second MOK enrollment prompt on reboot and three entries in
`mokutil --list-enrolled`.

**Decision.** A README FAQ section answering both questions the situation raises: the upgrade did
not overwrite anything (separate key, separate path), and the new key does not make this project
unnecessary — it carries the module-signing-only OID `1.3.6.1.4.1.2312.16.1.2`, which shim
ignores when verifying boot images, so it closes nothing in the initrd path
(`research.md`, "Ubuntu's DKMS MOK").

**Rejected: saying nothing.** A user who invested effort in their boot chain and then meets an
unexpected MOK prompt during an OS upgrade will reasonably either refuse the enrollment and break
their third-party drivers, or conclude this project is obsolete. Both outcomes are bad, and both
are cheap to prevent with prose.

**Consequences.** The FAQ also covers the narrower question of whether the DKMS MOK appears at
all on systems without third-party modules.

---

## D_mok_enrollment_detection — Detect enrollment by SHA1 fingerprint in `--list-enrolled` (2026-04-02)

**Status:** Accepted; shipped.

**Context.** `install` must decide, on every run, whether its MOK is already enrolled. Three ways
were available; the obvious two both rest on undocumented mokutil behaviour.

**Decision.** Compute the certificate's SHA1 fingerprint with `openssl x509 -fingerprint -sha1`
and grep for it in `mokutil --list-enrolled`. The fingerprint format is documented on both sides,
`--list-enrolled` is a read-only structured query, and a content-derived identifier is immune to
mokutil's exit-code quirks. The check requires `[ -n "$mok_sha1" ]` first: an unreadable DER file
would otherwise leave the variable empty and `grep -qi ""` would match everything.

**Rejected: `mokutil --test-key`'s exit code.** It is inverted — exit 1 when enrolled, 0 when
not — confirmed on mokutil 0.7.2 and traced to upstream source, where the value answers "is this
a valid enrollment request?" (`research.md`, "mokutil"). The man page documents no exit codes,
and under `set -euo pipefail` the inversion needs careful handling at every call site.

**Rejected: grepping `--test-key`'s output for "is already enrolled".** It works today, but the
strings come from hardcoded `printf` calls in the source, are undocumented, and can change between
versions; piping also leaks the inverted exit code into the pipeline status under `pipefail`.

**Consequences.** `install` depends on `openssl`, which it installs up front rather than dying
mid-run on `command not found`.

---

## D_esp_size_check — Validate ESP size before `systemd-boot` is installed (2026-04-01)

**Status:** Accepted; shipped.

**Context.** `apt-get install systemd-boot` triggers `kernel-install add` for every installed
kernel, building ~100 MB UKIs onto the ESP. On a 256 MiB ESP this was observed to run out of
space installing the second kernel's UKI, leaving `systemd-boot` half-configured. Checking
afterwards is too late.

**Decision.** Two checks at step 5, before step 6 touches `systemd-boot`: total size at least
500 MiB, and at least 400 MiB free. Below either, print an error and exit. Between 500 MiB and
1 GiB, warn and continue. The free-space check is separate because a 512 MiB ESP already holding
Windows bootloaders or GRUB can pass on total size and still have no room.

**Rejected: checking only total size, or checking after the install.** The first misses a full
ESP; the second is not a check but a post-mortem.

**Consequences.** The abort point is clean: only lightweight prerequisites are installed and
idempotent config files written — no UKIs built, no UEFI entries touched, no boot chain altered.
It is also why `bootctl` must be on the system early, which shapes `D_package_set` and
`D_esp_path_detection`. 1 GiB as the warn threshold is deliberately conservative; 900 MiB is
likely fine in practice but worth flagging for unattended kernel upgrades.

---

## D_systemd_boot — systemd-boot as the second-stage loader, placed at `grubx64.efi` (2026-03-31)

**Status:** Accepted; shipped. Supersedes the original shim → UKI arrangement.

**Context.** The project first put the UKI directly at `grubx64.efi`, which made `install` own
the whole UKI lifecycle: custom `postinst.d`/`postrm.d` hooks to bridge dpkg to kernel-install
(systemd-boot's own hooks were gated on a `bootctl is-installed` that failed with no systemd-boot
on the ESP), a version-sorting script to pick the newest UKI and copy it into place, and no
fallback — exactly one UKI was ever bootable. That shell-script lifecycle was the dominant source
of bugs and edge cases.

**Decision.** Install systemd-boot to the ESP as `grubx64.efi`, MOK-signed, giving
`shim → grubx64.efi (= systemd-boot) → UKI`. systemd-boot then owns UKI discovery and version
sorting, kernel-install integration (its `zz-systemd-boot` hooks now activate because
`bootctl is-installed` passes), cleanup on kernel removal, and a boot menu offering every
installed kernel. `install` shrinks to: MOK key and enrollment, placing and signing systemd-boot,
configuring UKI signing, the APT hook, and triggering the build.

**Rejected: keeping the UKI at `grubx64.efi`.** Its one advantage was fewer moving parts on
paper. In practice the added loader stage is a net simplification: every item in the list above
disappears into a component that already implements it correctly and is maintained by someone
else.

**Consequences.** Three new problems, each with its own step in `solution.md`: `bootctl install`
deploys to its own path, so the signed binary is copied to `grubx64.efi` (step 9); it registers
its own UEFI boot entry, which is deleted afterwards (step 8); and GRUB updates still clobber
`grubx64.efi`, so the APT hook survives (`D_apt_hook`) — now restoring a static binary instead of
selecting a UKI. Removing the `systemd-boot` package silently breaks the pipeline, which the
README must warn against.

---

## D_esp_path_detection — Detect the ESP once, hard-code the path into generated files (2026-03-30)

**Status:** Accepted; shipped.

**Context.** The ESP is conventionally at `/boot/efi` on Ubuntu but may be `/efi` or elsewhere.
Hardcoding `/boot/efi` throughout would silently produce a broken setup on a non-standard layout.

**Decision.** `install` runs `bootctl --print-esp-path` once, at step 5, and writes the resolved
path literally into every file it generates — the APT hook above all, since `apt.conf` performs
no shell expansion. Detection failure aborts the run. `bootctl` finds the ESP by scanning mounted
filesystems for a vfat partition at well-known paths, so it works before systemd-boot is
installed or active.

**Rejected: re-detecting the ESP inside the hooks.** They run unattended at apt time, where a
temporarily unmounted ESP turns a re-detection into a new failure mode, and the extra logic buys
nothing on a machine whose ESP does not move.

**Consequences.** If the ESP is later remounted elsewhere, `install` must be re-run.
`solution-verify.md`'s check 14 compares the hook's baked-in path against the currently detected
one for exactly this reason.

---

## D_package_set — Install all five packages explicitly, never via Recommends (2026-03-30)

**Status:** Accepted; shipped.

**Context.** `systemd-boot-efi` ships `/usr/lib/systemd/boot/efi/linuxx64.efi.stub`, which ukify
embeds into every UKI — but it is only a *Recommends* of `systemd-ukify`. On a system configured
with `--no-install-recommends`, common on minimal and server installs, installing `systemd-ukify`
alone leaves the stub absent and ukify fails at build time on a missing file.

**Decision.** `install` names all five: `systemd-ukify`, `sbsigntool`, `systemd-boot-efi`,
`systemd-boot-tools`, `systemd-boot` — and verifies the stub and `bootctl` exist before
proceeding. They go in **two** apt calls, not one: `systemd-boot`'s postinst runs
`kernel-install add` for every installed kernel on first install, so the ukify plugin, the
signing tools and the config files of step 4 must all be in place first, and dpkg gives no
guarantee it configures `systemd-ukify` before `systemd-boot` within a single invocation.

**Rejected: one apt call, relying on dependencies.** It gets the right packages and the wrong
order, producing unsigned or unbuilt UKIs on the first install. Two calls make the ordering
correct by construction, and the script runs once — the cost is irrelevant.

**Consequences.** `systemd-boot-tools` is pulled in early and explicitly, though `systemd-boot`
would bring it, so `bootctl --print-esp-path` is available for `D_esp_size_check` before anything
heavy is installed. It is lightweight and its installation triggers no kernel builds, UKI
assembly or UEFI modification.

---

## D_config_ownership — Project-owned config files are overwritten silently; `cmdline` is not (2026-03-30)

**Status:** Accepted; shipped.

**Context.** `install` writes four files under `/etc`. Three of them — `install.conf`,
`uki.conf` and the APT hook — are entirely the project's, with no legitimate reason for a user to
edit them. `/etc/kernel/cmdline` is different: it is baked into every UKI at build time and users
*do* legitimately edit it, to add kernel flags or change kdump parameters.

**Decision.** Overwrite the project-owned three unconditionally on every run, which makes a re-run
self-healing after manual corruption or a partial failure. For `/etc/kernel/cmdline`: create it
if absent; proceed silently if its content matches what would be derived; if it differs, print
both values, tell the user to edit the file if needed, and wait for confirmation — never
overwrite.

**Rejected: diff-and-pause for all four.** Nothing is preserved by pausing over a file the user
has no reason to have touched, and the prompt would train the user to page past it.

**Rejected: silently overwriting `cmdline` too.** It would clobber intentional edits on exactly
the re-run that repairs something else.

**Consequences.** `install.conf` and `uki.conf` are static, so they live in the repo's `root/`
tree and are copied verbatim; `verify` compares the installed copies against it byte for byte.
`/etc/kernel/cmdline` is per-machine and therefore generated, not in the tree
(`D_cmdline_derivation`).

---

## D_mok_lifecycle — `install` owns the whole MOK create-and-enroll flow across reboots (2026-03-30)

**Status:** Accepted; shipped.

**Context.** MOK enrollment is reboot-gated: `mokutil --import` only queues a key, and MokManager
commits it before the OS starts (`research.md`, "mokutil"). So `install` must be re-runnable and
must work out where in the lifecycle the machine currently is.

**Decision.** Four states, handled at step 2, and the script **will not proceed past it** until
the key is enrolled. No key → generate, `--import`, print reboot instructions, exit. Enrolled →
continue. Pending (`mokutil --list-new` non-empty) → remind and exit, without re-importing, which
would pointlessly demand a new one-time password. Generated but neither enrolled nor pending —
MokManager was dismissed — → `--import` again and exit.

**Rejected: doing the pipeline work first and enrolling last.** Blocking at step 2 is what
guarantees that by the time `grubx64.efi` is replaced at step 9, shim can already verify the
signature. Mid-run power loss or an accidental reboot then cannot leave an unbootable machine.

**Consequences.** A first-time install is a two-run procedure with a reboot between, which the
README leads with. A pending key is assumed to be ours, since that state is only reachable after
this script ran `--import`. Everything after step 2 is an idempotent write, so a repair re-run
needs no further state detection.

---

## D_apt_hook — An APT post-invoke hook restores `grubx64.efi` after GRUB updates (2026-03-30)

**Status:** Accepted; shipped.

**Context.** `grub-efi-amd64-signed`'s postinst calls `grub-install`, which copies GRUB's signed
binary over `/boot/efi/EFI/ubuntu/grubx64.efi` — our systemd-boot. Confirmed by MD5 match on
Ubuntu 25.10, 2026-03-30; the install runs whenever `/boot/grub/x86_64-efi/core.efi` exists,
i.e. always.

**Decision.** `/etc/apt/apt.conf.d/99-uki-restore`, a `DPkg::Post-Invoke` chain that re-signs
`.efi.signed` and copies it to all three ESP locations. Simple, self-healing, blocks no package
update, and a cheap no-op when GRUB was not touched. There is deliberately no `|| true`: a failed
copy must abort apt loudly, because silently leaving GRUB at `grubx64.efi` boots GRUB on the next
reboot and defeats the whole setup.

**Rejected: removing or holding the GRUB packages.** `shim-signed` is Essential to Ubuntu and apt
refuses to remove it; `grub-efi-amd64-signed` is a dependency of it, so removing GRUB pulls shim
out with it, and `apt-mark hold` risks blocking `shim-signed` updates.

**Rejected: `dpkg-divert`.** It only intercepts dpkg file extraction, and `grub-install` writes
to the ESP at runtime, so diversions are not consulted.

**Rejected: a dpkg trigger.** `grub-efi-amd64-signed` ships no triggers file, and setting one up
from an external installer means writing into dpkg's private database (see `D_signed_fallback_cp`,
where the same road was walked again and rejected again).

**Consequences.** Because the hook fails loudly, it must be written last — `solution.md` step 10
carries the ordering and why. Known gap: a direct `dpkg` invocation bypasses `DPkg::Post-Invoke`
entirely, accepted as non-standard on desktop Ubuntu.

---

## D_further_steps_manual — Secure Boot and firmware hardening are documented, not automated (2026-03-30)

**Status:** Accepted; shipped.

**Context.** Full Evil Maid protection needs four things at once: the UKI chain, Secure Boot
enabled, a firmware password, and removable-device boot disabled. Only the first is something a
script can do.

**Decision.** The README carries them as "Further Steps", and `install` prints a visible reminder
of the remaining three at the end of its run.

**Rejected: making Secure Boot a precondition `install` enforces.** The README tells the user to
leave it *off* for the whole install and switch it on afterwards, deliberately: it keeps "the UKI
doesn't boot" and "shim rejected the signature" distinguishable, and those two failures look
identical from the outside. The firmware password and removable-boot settings are vendor-specific
UEFI setup screens with no OS-side path at all, so they could not be enforced even in principle.

**Consequences.** The reminder is a prompt, not a gate — `install` does not verify firmware
state. A user who completes the script and skips the section has an illusory guarantee (a signed
chain with Secure Boot off), which is precisely why the reminder is printed rather than left to
the README.

---

## D_mok_key_params — RSA 4096, no passphrase, 100-year validity (2026-03-30)

**Status:** Accepted; shipped.

**Context.** The MOK is a self-signed trust anchor for one machine, used only when a kernel is
installed or rebuilt, and it participates in no revocation infrastructure — no CRL, no OCSP.

**Decision.** RSA 4096, `-nodes`, `-days 36500`. 2048 is NIST-approved only to roughly 2030 and
would outlive its margin under a 100-year certificate; the ~4× signing cost is tens of
milliseconds on a rare offline operation. Expiry would serve no security purpose and would only
stop the boot chain working one day without warning; replacement after a compromise is
`mokutil --delete` plus a fresh enrollment, regardless of dates.

**Rejected: a passphrase on the private key.** It would protect against the same threat the
encrypted root already covers — the key lives at `/etc/mok/MOK.key` on a LUKS root
(`D_shim_mok`) — and it would break unattended kernel updates, since ukify reads the key inside
every `apt upgrade` that installs a kernel. `apt` would stop and prompt.

**Consequences.** Accepted risk: on a machine whose root is *not* encrypted, the private key is
readable by anyone with physical access. That configuration is out of scope — without disk
encryption the Evil Maid attack is not meaningfully mitigated by anything this project does — so
an encrypted root is a precondition of the whole design (`R_evil_maid_closed`), not a
recommendation.

---

## D_ukify — ukify assembles the UKI; not objcopy, not `dracut --uefi` (2026-03-30)

**Status:** Accepted; shipped.

**Context.** Three tools can produce a UKI on Ubuntu 26.04, and the choice decides how the build
integrates with kernel-install and how signing is configured.

**Decision.** ukify, from `systemd-ukify`. It parses the stub's PE header with `pefile` and
computes section offsets at build time, so it survives stub layout changes; it emits a
spec-compliant UKI with `.sbat`, `.pcrsig`, `.pcrpkey` and `.uname`; it ships the native
`60-ukify.install` kernel-install plugin, cleanly split from dracut's initrd job; and it signs
via `SecureBootSigningTool=` in `/etc/kernel/uki.conf` with no shell glue. The UAPI group
specification names it as the reference implementation.

**Rejected: objcopy by hand.** The caller must parse the stub's PE alignment field and compute
non-overlapping VMAs itself, and any stub update that shifts the layout silently yields a
non-bootable UKI if offsets were hardcoded. No kernel-install integration, no signing, no
`.sbat`. This is precisely what ukify was written to replace.

**Rejected: `dracut --uefi` / `uki_generator=dracut`.** With `systemd-ukify` installed it
silently delegates to ukify anyway; without it, it falls back to the objcopy path, which has
broken in the field — dracut 059 produced non-bootable UKIs when systemd 254 changed the stub
layout (dracut issue #2431), fixed only by adding a dynamic VMA parser. It also moves signing
configuration into `dracut.conf`, splitting the configuration surface away from `uki.conf`.

**Consequences.** `/etc/kernel/install.conf` must set `uki_generator=ukify` explicitly, and
`systemd-ukify` becomes a hard prerequisite (`D_package_set`).

---

## D_sbsign — sbsign signs the UKI and systemd-boot; not pesign (2026-03-30)

**Status:** Accepted; shipped.

**Context.** ukify's `SecureBootSigningTool=` accepts either `sbsign` (Canonical) or `pesign`
(Red Hat), and both can sign PE binaries for Secure Boot.

**Decision.** sbsign, from `sbsigntool`. It is stateless — a PEM key and certificate in, a signed
binary out — needs no NSS database or daemon, depends only on OpenSSL, and is written by Canonical
and wired into Ubuntu's own kernel signing infrastructure and ukify's documentation. Installing
the package is the entire setup.

**Rejected: pesign.** Its two advantages over sbsign are PKCS#11 hardware token support
(YubiKey, smartcard, HSM) and a privilege-separation daemon that keeps the key out of the calling
process. Neither applies: this project signs with a plain PEM key on an encrypted root
(`D_mok_key_params`), and hardware tokens are explicitly out of scope. The NSS database and
`pesignd` would be pure added machinery.

**Consequences.** The same tool signs both artefacts — ukify calls it for the UKI, `install` and
the APT hook call it directly for systemd-boot — so there is one signing path to reason about.

---

## D_dracut — dracut builds the initrd; no initramfs-tools compatibility (2026-03-30)

**Status:** Accepted; shipped.

**Context.** Ubuntu 26.04 ships dracut as the default initrd generator, replacing
initramfs-tools.

**Decision.** Use the platform default. `install` requires dracut as a precondition, sets
`initrd_generator=dracut` in `/etc/kernel/install.conf`, and every step assumes it.

**Rejected: supporting initramfs-tools as well.** It is only reachable on releases this project
does not target (`D_ubuntu_floor`), so the compatibility shims would be untested code carried for
users who are told not to follow the guide anyway.

**Consequences.** dracut's host-only defaults freeze real host state into the initrd at UKI build
time — `/etc/crypttab` filtering, block-device topology written into `/etc/cmdline.d/` *inside*
the initrd — which is why several classes of change only take effect after a rebuild
(`research.md`, "dracut hostonly").

---

## D_shim_mok — Keep shim, enroll a MOK; never touch the firmware's own key database (2026-03-30)

**Status:** Accepted; shipped. The founding decision.

**Context.** The goal is to close the Evil Maid gap — shim verifies GRUB, but GRUB does not
verify the initrd it loads — on a personal laptop, judged on security, simplicity and brick risk.

**Decision.** Keep Ubuntu's Canonical-signed shim and the existing UEFI boot entry, generate a
Machine Owner Key, enroll it through MokManager, and sign the boot payload with it. shim verifies
against `MokList`, which lives in shim's own NVRAM variable, entirely separate from PK/KEK/db.

**Rejected: own PK/KEK/db, with `sbctl` and no shim.** Highest security — no dependency on
anyone's CA — and the only option with real brick risk: a bad PK can leave a machine that boots
nothing signed, recoverable only by a firmware reflash or a CMOS reset, and vendor-signed option
ROMs may stop working. A worse trade than the Evil Maid risk it removes, for this threat model.

**Rejected: GRUB with a GPG-signed initrd** (`check_signatures=enforce`). It addresses the gap in
principle but adds a second trust chain, parallel to Secure Boot and harder to reason about,
requires a GRUB keyring and initrd signing on every kernel update, and runs GRUB in a mode Ubuntu
neither ships nor tests.

**Consequences.** Accepted risk: the chain still rests on Microsoft not signing a malicious shim
and Canonical not shipping one — an attacker who can do either replaces `shimx64.efi` on the
unencrypted ESP and wins. The project targets opportunistic Evil Maid attacks, not nation-state
or supply-chain compromise, and says so in the README's Known Limitations. A LUKS root is a
precondition, not a suggestion: it is what protects the MOK private key (`D_mok_key_params`).
