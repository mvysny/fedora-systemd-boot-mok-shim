# Research — the Fedora boot chain: shim, mokutil, systemd-boot, kernel-install, ukify, dracut, the kernel RPM's scriptlets, LUKS/TPM2 in the initrd; and the podman test container

What the things we don't own actually do. About *them*, never us: a sentence starting "we chose"
is a `D_`. `## R_<slug> — <title>`, one claim per bullet, one provenance marker per claim —
**[docs]**, **[src]**, **[verified <date>, <version>]**, **[unverified]** (a hypothesis; a design
built on it says so). A claim is earned by its provenance, or by having cost real work to find
out. Checked against Fedora 45; a version-sensitive claim names the version it was seen on. Entries
carried over from the Ubuntu repo open with an **Ubuntu-sourced** line naming what to redo on
Fedora; until then their upstream claims hold and their packaging claims do not. Cite by slug, `R_<slug>`, never
by position; `grep '^## R_' design/research.md` is the index. The first entry is the ruler: every
later one trims to its length — which is how long this file gets, so keep it short. When you have
written an entry, re-read it against the one above and cut what the provenance markers already
carry.

---

## R_mokutil_key_states — mokutil: key states and commands

- `--import <der>` does not enrol: it queues the key in a pending list in NVRAM behind a
  one-time password; on the next boot shim sees the list and launches MokManager, which asks
  for that password before committing the key to `MokList`. **[docs]**
- `--delete <der>` mirrors `--import` — password, pending request, reboot into MokManager — so
  un-enrolling is just as reboot-gated and interactive. A stale MOK signs nothing, so an
  uninstall may leave it and say so. **[docs]**
- `--list-new` lists keys pending enrolment; empty output and exit 0 when nothing is pending.
  `--list-enrolled` lists the committed `MokList`. **[docs]**
- **`--test-key` exits 1 when the key is enrolled and 0 when it is not** — the inverse of what
  the output strings ("is already enrolled" / "is not enrolled") suggest. The man page documents
  neither. **[verified 2026-04-02, mokutil 0.7.2, Ubuntu 25.10]**
- The inversion is by design: `test_key()` returns 0 for enrolled and 1 for not, `main()` passes
  it through as the exit code, and the value means "is this a valid enrolment request?" rather
  than "is the key enrolled?". Neither exit code nor strings are a stable API. **[src]**
- Four states matter to an installer: no key yet; generated and pending (`--list-new` non-empty);
  enrolled; generated, not enrolled, not pending — MokManager was dismissed at boot. Recovery from
  the last is a fresh `--import`, which sets a new one-time password. **[verified 2026-04-02]**

---

## R_moklist_nvram_reset — MokList survives only a partial NVRAM reset

The enrolled MOK lives in shim's own non-volatile EFI variable `MokList` (vendor GUID
`605dab50-e046-4300-abb6-3dd810dd8b23`), **separate** from the UEFI `BootOrder`/`Boot####`
boot-entry variables **[src]**. So what a given "NVRAM reset" clears decides whether the boot
chain survives — the table's "usually yes" row is **[unverified]**, a generalisation across
firmware vendors rather than a measurement:

| Reset scope | `MokList` survives? | Effect |
|---|---|---|
| `BootOrder`/`Boot####` cleared only (`efibootmgr -B`, some firmware "clear boot order") | yes | Only the boot entry is lost; the enrolled MOK and the signed ESP binaries stay intact |
| Firmware "load setup defaults" | usually yes | Same as above on most firmware |
| Full NVRAM wipe / CMOS-battery death / corruption | **no** | MOK gone too; shim still boots (MS-signed) but rejects the MOK-signed systemd-boot until the key is re-enrolled |

This is why the README's NVRAM-reset recovery has two branches: recreate the boot entry
(`efibootmgr -c … shimx64.efi`) for the common case, plus `mokutil --import` when a full wipe
also took `MokList`. `MokListRT` is the runtime read-only mirror of the same data (`R_dkms_mok`).

---

## R_crashkernel_kdump — kdump-tools: `crashkernel=` never reaches a UKI by itself

> **Ubuntu-sourced.** Fedora ships `kdump-utils`, not `kdump-tools`, and sets `crashkernel=` through `kdumpctl reset-crashkernel`; redo from its sources.

**Provenance: [src]** — read from the `kdump-tools` package's conffile and `postinst.d` hook
on Ubuntu 25.10; the UKI-side consequence follows from `60-ukify.install`'s cmdline resolution
(`R_ukify_plugin`).

`crashkernel=` in `/proc/cmdline` is injected by the `kdump-tools` package
via `/etc/default/grub.d/kdump-tools.cfg` — a conffile it owns. The formula
(`2G-4G:320M,4G-32G:512M,...`) is hardcoded in the package and can change across
`kdump-tools` upgrades (dpkg silently updates unmodified conffiles).

With GRUB, a changed formula takes effect on the next `update-grub` run. With UKI,
`/etc/default/grub.d/kdump-tools.cfg` is **never read** — the cmdline is baked from
`/etc/kernel/cmdline`, which is written once at install time and never updated by
`kdump-tools`. A `kdump-tools` upgrade that changes the formula will silently diverge
from the baked-in UKI cmdline without any warning.

The `kdump-tools` `postinst.d` hook only builds a kdump-specific initramfs using
`mkinitramfs`, and exits early on Ubuntu 25.10 (dracut has replaced initramfs-tools, so
`/usr/sbin/mkinitramfs` is absent). It does not touch `/etc/kernel/cmdline` or trigger
a UKI rebuild.

**Conclusion**: `crashkernel=` is no different from any other baked cmdline parameter —
static in the UKI, never auto-updated. The existing README warning about updating
`/etc/kernel/cmdline` and rebuilding the UKI after parameter changes covers this case.
No special handling is needed.

---

## R_dracut_hostonly — dracut hostonly: what the initrd freezes at UKI build time

> **Ubuntu-sourced.** Re-read against dracut 111 on F45, where hostonly is the default too.

**Provenance: [src]** — Ubuntu 26.04 LTS, `dracut`/`dracut-core` 110-11, read from the
installed modules under `/usr/lib/dracut/modules.d/`. File:line citations below are into that
tree.

**Why it matters here**: with the BLS/GRUB layout the initrd is a loose file that any
`dracut -f` refreshes. With `layout=uki` the initrd is sealed inside a signed PE binary, so
every host-only input dracut consumed at build time stays frozen in the ESP copy until
`kernel-install add` runs again. Editing the live `/etc/*` file changes nothing at boot.
This is the trap behind "I edited `/etc/crypttab` and now the root device won't unlock".

### Host-only `/etc` files copied into the initrd

Enumerated with:

```bash
grep -rhoE '(inst -H|inst_simple -H|mark_hostonly) +/etc/[A-Za-z0-9._/*-]+' \
  /usr/lib/dracut/modules.d/ | awk '{print $NF}' | sort -u
```

| File | Module | Note |
|------|--------|------|
| `/etc/crypttab` | `70crypt` | filtered, not copied verbatim — see below |
| `/etc/lvm/lvm.conf`, `/etc/lvm/lvmlocal.conf` | `70lvm` | |
| `/etc/mdadm.conf` **or** `/etc/mdadm/mdadm.conf` | `70mdraid` | Debian/Ubuntu use the latter; dracut installs it *as* `/etc/mdadm.conf` (`module-setup.sh:95-98`) |
| `/etc/suspend.conf` | `74resume` | |
| `/etc/vconsole.conf`, `/etc/locale.conf` | `20i18n` | keymap/font for the passphrase prompt (`module-setup.sh:135,225`) |

Plus the build-time config that shapes everything else: `/etc/dracut.conf` and
`/etc/dracut.conf.d/*.conf` (module and driver selection).

### Host block-device topology is frozen into `/etc/cmdline.d/` *inside* the initrd

Separately from the UKI's own `.cmdline` section (which comes from `/etc/kernel/cmdline`),
dracut writes host-derived kernel-command-line fragments into `${initdir}/etc/cmdline.d/`
in hostonly mode (`dracut.sh:2681-2807`). Each fragment is generated by a module's
`cmdline()` hook from the *current* host's block devices:

| Fragment | Module | Content |
|----------|--------|---------|
| `20-crypt.conf` | `70crypt` | `rd.luks.uuid=luks-<UUID>` per `crypto_LUKS` host device (`module-setup.sh:84`) |
| `20-root-dev.conf` | `74rootfs-block` | resolved root device |
| `20-lvm.conf` | `70lvm` | VG/LV names |
| `20-mdraid.conf` | `70mdraid` | MD UUIDs |
| `20-btrfs.conf` | `70btrfs` | btrfs device set |
| `20-resume.conf` | `74resume` | resume device |
| `20-multipath.conf`, `20-lunmask.conf`, `20-watchdog.conf`, `20-base.conf` | various | |

Consequence: **re-creating the LUKS container, moving root, or renaming a VG changes a UUID
that is baked into the signed UKI.** The fix is a rebuild, not a config edit — and there is
no boot-time command-line editing to work around it, because the command line is signed.

### `/etc/crypttab` is filtered, and entries can be silently dropped

`70crypt/module-setup.sh:98-155` does not copy `/etc/crypttab` verbatim. It:

1. Resolves `UUID=` / `PARTUUID=` / `ID=` device specs to `/dev/disk/by-*` paths, and
   writes a `/etc/block_uuid.map` alongside.
2. Emits an entry **only if** the device is one of the host's current `crypto_LUKS`
   devices — *unless* the entry's options include `force` or `x-initrd.attach`, which
   force inclusion unconditionally.
3. Deletes the resulting `/etc/crypttab` from the initrd entirely if it came out empty.

So an entry for a device that is absent, not yet formatted, or not LUKS **at build time**
vanishes from the initrd without an error. Mark such entries `x-initrd.attach` if they must
be unlocked in early boot.

The options field *is* preserved verbatim, which matters for `tries=` — see "LUKS
passphrase retries: you get fewer prompts than `tries=` promises" below.

### `/etc/fstab` is *not* baked in

Worth stating explicitly, because it is the intuitive assumption and it is wrong on this
platform. No dracut module installs `/etc/fstab` into the initrd — `74fstab-sys` handles
only the separate opt-in `/etc/fstab.sys`. `/usr` mounting reads the **real root's** fstab
live at boot, after `/sysroot` is mounted (`77usrmount/mount-usr.sh:66,91` read
`$NEWROOT/etc/fstab`). Editing `/etc/fstab` therefore needs no UKI rebuild.

---

## R_uki_size — UKI size and ESP space

**Provenance: [verified 2026-12-08, F45 VM, kernels 7.2.11 and 7.3.8-300.fc45]** for the size —
`ls -l` of `EFI/Linux/` after the first real run, matching the estimate from the kernel image and
the host-only initramfs in `/boot`. **[verified 2026-09-26, Ubuntu 26.04]** for the in-place
rebuild, which is systemd's own `90-uki-copy.install` on both distros.

A UKI bundles the kernel image, the initrd, the command line and a few small sections into one PE
binary. On F45 the UKI for 7.3.8 is **79.4 MB (75.7 MiB)** — `vmlinuz` 19.3 MB plus a host-only
initramfs of 59.4 MB, the initrd dominating — and for 7.2.11 77.5 MB (73.9 MiB). Anaconda's ESP is 600 MiB — `df` reports 598 MiB — with ~20 MiB used by
shim, GRUB and the fallback.

Each UKI sits on the ESP once, in `EFI/Linux/` (placed by `kernel-install`).
`EFI/fedora/grubx64.efi` and `EFI/systemd/` hold systemd-boot, not a UKI (`D_systemd_boot`).

**Rebuilding a UKI takes no extra room.** `90-uki-copy.install` (package `systemd`) writes the
new UKI with `install -m 0644 "$KERNEL_INSTALL_STAGING_AREA/uki.efi" "$UKI_FILE"` straight over
the old one, and `install` never holds both copies at once: on a 3 MB tmpfs, a 2 MB file
replaced another 2 MB file this way. So on the ESP, `kernel-install add` for a kernel that
already has a UKI needs room only for the growth, if any.

**Removal leaves the UKI behind** on Fedora: the kernel package removes with
`--entry-type type1`, which `90-uki-copy.install` skips (`R_kernel_rpm_scriptlets`).

---

## R_zz_systemd_boot_gate — systemd-boot as the dpkg/kernel-install bridge

> **Ubuntu-sourced.** No Fedora counterpart: the kernel package calls `kernel-install` with no gate (`R_kernel_rpm_scriptlets`). Kept while `verify` check 4 still tests the gate; deleted with it.

**Provenance: [src]** — read from the installed plugins and package hooks, 2026-03-30 on
Ubuntu 25.10; hook bodies re-read **[verified 2026-09-06, systemd-boot 259.5, Ubuntu 26.04]**.

`kernel-install` has two separate plugin systems that serve different purposes:

- `/etc/kernel/install.d/*.install` — run by `kernel-install add/remove` directly
- `/etc/kernel/postinst.d/` — run by dpkg via `run-parts` when a kernel *package* is
  installed (invoked from the kernel package's postinst trigger script)

These are entirely separate. `kernel-install` does not read `postinst.d/`; dpkg does not
read `install.d/`.

`systemd-boot` is the package that bridges the two on systemd-based systems. On Ubuntu
25.10 it ships `/etc/kernel/postinst.d/zz-systemd-boot` (calling
`kernel-install add "$1" "$2"`) and `/etc/kernel/postrm.d/zz-systemd-boot` (calling
`kernel-install remove "$1"`); on Ubuntu 26.04+ both moved to `/usr/share/kernel/`
Hook bodies as shipped by systemd-boot
259.5 on Ubuntu 26.04 (verified 2026-09-06):

```sh
# postinst.d/zz-systemd-boot
test -x /usr/bin/bootctl || exit 0
bootctl is-installed --quiet || exit 0
echo "Installing kernel version $1 in systemd-boot..."
kernel-install add "$1" "$2"

# postrm.d/zz-systemd-boot
test -x /usr/bin/bootctl || exit 0
bootctl is-installed --quiet || exit 0
echo "Removing kernel version $1 from systemd-boot..."
kernel-install remove "$1"
```

Both are gated on `bootctl is-installed --quiet`, which returns true only when
`EFI/systemd/systemd-bootx64.efi` is present on the ESP. This project keeps that file in
place precisely so the gate passes (see "The result" in architecture.md), so the hooks fire
and `kernel-install` runs on every kernel install and removal — no custom hooks are
needed.

The gate is also the hook's failure mode: when it fails, the hook exits 0 without
building anything, and dpkg records a success. `verify` therefore tests the predicate
itself (check 4) rather than inferring it from the hook file's presence.

The project's original design (Approach A: shim → UKI directly, no systemd-boot on the
ESP) failed this gate and had to ship its own unconditional `50-uki-build` /
`50-uki-remove` hooks. Those were removed with the move to systemd-boot; see
`D_systemd_boot`.

**Package survey [verified 2026-03-30, Ubuntu 25.10]**: no other installed package ships a
`postinst.d` hook that calls `kernel-install`. The dracut package's
`/etc/kernel/postinst.d/dracut` calls `dracut` directly to build a traditional
`initrd.img-<version>`, bypassing `kernel-install` entirely. With the `zz-systemd-boot`
hook armed, dracut therefore runs twice on kernel install: once via `postinst.d/dracut`
(builds an unused traditional initrd) and once via kernel-install's `50-dracut.install`
(builds the initrd for the UKI). This is redundant but harmless.

---

## R_shim_grubx64_path — shim's grubx64.efi hardcoding

> **Ubuntu-sourced.** Fedora's shim at `\EFI\fedora\` starts `\EFI\fedora\grubx64.efi`, seen on the first real boot (`R_shim_security2`); the `strings -el` check on its `shimx64.efi` (root-only on F45) and the `\EFI\ubuntu\` examples are still to redo.

**Provenance: [src]** — shim upstream source and `strings -el` on Ubuntu's shipped
`shimx64.efi.signed`, except where a claim is marked otherwise.

`grubx64.efi` is the compile-time default in shim's `Make.defaults`
(`DEFAULT_LOADER=\\grub$(ARCH_SUFFIX).efi`). Ubuntu's shim package is compiled with this
default and has shipped it unchanged for years.

**Loader path is resolved relative to shim's own directory.** `generate_path_from_image_path()`
takes shim's own LoadedImage device path, strips the filename, and appends the loader name with
any leading `\` removed. So the `\\grubx64.efi` default — which reads as `\grubx64.efi` via
`strings -el` on Ubuntu's `shimx64.efi.signed` — is absolute-*looking* but effectively relative:
shim at `\EFI\ubuntu\shimx64.efi` loads `\EFI\ubuntu\grubx64.efi`, and shim copied to
`\EFI\BOOT\BOOTX64.EFI` would load `\EFI\BOOT\grubx64.efi` — unless `fbx64.efi` sits beside it,
as on Fedora, where it runs the fallback instead (`R_shim_fallback`, `D_shim_fallback`).

**Removable-media note**: shim logs `Invoked from removable media path, ignoring boot options`
when launched from `\EFI\BOOT\`. It ignores the *LoadOptions*, not the default-loader chainload.
Read from the source; not seen on real firmware. **[unverified]**

There is an upstream RFE — rhboot/shim#472 (filed May 2022) — requesting support for
multiple or configurable second-stage loaders. As of 2026-03-30 it has no implementation.
No concrete plans exist to rename or remove the `grubx64.efi` default.

If the default were changed, the system would either fail to boot (no binary found) or
fall through to GRUB (if a GRUB binary is present), and then fail to boot the OS. It would
be a noisy, immediately visible failure, not a silent one. Such a change would also break
every other distribution using the same convention, making it a major ecosystem-wide event
— not a quiet Ubuntu-specific change.

**Accepted risk**: we rely on `grubx64.efi` remaining the shim default. Given the absence
of any planned change and the ecosystem-wide impact of altering it, this risk is accepted.


---

## R_shim_security2 — How shim verifies binaries loaded by systemd-boot (UKIs)

**Provenance: [src]** — shim 15.8 and 16.1 upstream sources plus systemd-stub, read
2026-03-31; the "Confirmed" subsection at the end is **[verified]**.

Ubuntu 25.10 ships **shim 15.8** (`shim-signed 1.59+15.8-0ubuntu2`). Understanding how
shim enables MOK-based verification for second-stage loaders is critical because the UKIs
are signed with a MOK key, not a key in the firmware's Secure Boot db.

### Mechanism: shim 15.x (Ubuntu 25.10)

Shim 15.x overrides the **EFI Security2 Architectural Protocol**. This protocol is the
firmware's internal hook for verifying PE binaries during `LoadImage()`. Shim replaces it
with its own handler that checks both the firmware's Secure Boot db **and** the MOK list.

The verification flow when systemd-boot loads a UKI:

1. Shim loads, installs its own Security2 protocol handler (db + MOK verification)
2. Shim loads `grubx64.efi` (= systemd-boot) using its built-in verification
3. systemd-boot calls standard UEFI `LoadImage()` to load a UKI
4. Firmware's `LoadImage()` internally invokes the Security2 protocol for verification
5. Shim's replacement Security2 handler checks firmware db + MOK
6. MOK-signed UKI passes verification → `LoadImage()` succeeds
7. systemd-boot calls `StartImage()` → UKI executes

systemd-boot does not need any shim-specific code for this to work. It uses standard
UEFI `LoadImage()`/`StartImage()`, and shim's Security2 override makes MOK verification
transparent.

### Mechanism: shim 16.1+ (future Ubuntu releases)

Shim 16.1 (released August 2024) introduces a more direct approach: it overrides the
`LoadImage()`/`StartImage()`/`UnloadImage()`/`Exit()` functions in the **EFI system
table** itself. Second-stage loaders call `LoadImage()` from the system table and get
shim's implementation, which performs db + MOK verification directly without relying on
the Security2 protocol.

This is a transparent upgrade — systemd-boot's code doesn't change, only shim's
internal mechanism does.

### UKI → kernel loading (systemd-stub)

The kernel is embedded inside the UKI as a PE section. After the UKI is loaded and
validated by shim (via either mechanism above), shim builds an internal allowlist of
all PE sections contained in the UKI. When systemd-stub (the EFI stub embedded in the
UKI) loads the kernel from a section, it is validated against denylists (DBX/MOKX/SBAT)
but **not re-checked against allowlists** — the outer UKI's signature already established
trust for all its contents.

### `ShimRetainProtocol` EFI variable

systemd-boot sets the EFI variable `ShimRetainProtocol-605dab50-e046-4300-abb6-3dd810dd8b23`
to tell shim to keep its protocol available after launching the second stage. By default
(pre-16.1), shim uninstalls its protocol when calling `StartImage()`. This variable
prevents that, ensuring systemd-stub (inside the UKI) can still use shim's verification
for loading addons.

### Confirmed: MOK-signed UKIs work with shim 15.8

The Security2 override mechanism in shim 15.8 is the same mechanism that enables GRUB
to load MOK-signed binaries on standard Ubuntu installations. systemd-boot uses the same
standard UEFI API (`LoadImage`/`StartImage`) and benefits from the same shim override.
No additional configuration is needed.

### Confirmed: shim 16.1 on Fedora 45

**[verified 2026-12-08, shim-x64 16.1-7, systemd-boot-unsigned 262.2-1.fc45]** — the first boot
after `install` on the F45 VM (QEMU Q35, OVMF), Secure Boot on (`mokutil --sb-state`): the
firmware's `Fedora` entry (`efibootmgr`, `BootCurrent`) started `\EFI\fedora\shimx64.efi`, shim
started the MOK-signed systemd-boot at `\EFI\fedora\grubx64.efi` (`bootctl status`: product
systemd-boot 262.2, loader `EFI/fedora/grubx64.efi`), and systemd-boot started the MOK-signed UKI
from `EFI/Linux/`. No configuration beyond the enrolled MOK.

---

## R_no_signed_systemd_boot — systemd-boot-efi-signed: not available on Ubuntu

> **Ubuntu-sourced.** Fedora ships no signed systemd-boot either (`OfficiallySignedSystemdBoot` is proposed for F46); rewrite from Fedora's packaging.

**Provenance: [verified 2026-03-31]** — searched the Ubuntu archive; **[docs]** for the
packaging note quoted below.

`systemd-boot-efi-signed` does not exist in Ubuntu 25.10 or 26.04 (Resolute Raccoon).
Ubuntu's packaging notes for recent systemd builds explicitly state *"Do not build
systemd-boot-efi-{amd64,arm64}-signed-template"* — this is an Ubuntu-specific delta from
Debian, meaning Canonical has deliberately chosen not to produce signed systemd-boot EFI
templates (the mechanism by which a distro-signed systemd-boot is built and shipped),
at least through the current development cycle.

**Implication**: systemd-boot cannot be verified by shim's built-in trust chain
(Canonical's Secure Boot key). It must be signed with a user-managed key (MOK) — which
is exactly what this project does. This confirms the project's validity: without
Canonical-signed systemd-boot, MOK signing is the only way to run systemd-boot under
Secure Boot on Ubuntu.

---

## R_bootctl_esp_layout — systemd-boot: ESP layout and EFI binary placement

**Provenance: [verified 2026-03-31, Ubuntu 25.10, systemd 257.9]** — run and observed;
**[docs]** for the `.efi.signed` preference and `is-installed` semantics.

`bootctl install` copies the systemd-boot EFI binary to two locations on the ESP:

| ESP path | Purpose |
|---|---|
| `ESP/EFI/systemd/systemd-bootx64.efi` | Primary loader |
| `ESP/EFI/BOOT/BOOTX64.EFI` | EFI default/fallback loader (same binary) |

The source binary is `/usr/lib/systemd/boot/efi/systemd-bootx64.efi`, shipped by the
`systemd-boot-efi` package (~120 KB).

**Signed binary preference**: `bootctl` looks for a `.efi.signed` suffix first. If
`/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed` exists, it copies that instead of the
unsigned variant; `bootctl update` does on F45 (`R_bootctl_update`). As of Ubuntu 25.10, the
virtual package `systemd-boot-efi-signed` does not exist in the repos — only the unsigned
`systemd-boot-efi` is available.

**`bootctl is-installed` detection**: checks for the presence of
`ESP/EFI/systemd/systemd-bootx64.efi` on the ESP filesystem. It does not check EFI
variables or whether systemd-boot is the active boot loader. Requires root (needs to
read the ESP vfat filesystem).

**Packages involved**:
- `systemd-boot` (257.9) — integration hooks, systemd services, depends on `systemd-boot-tools`
- `systemd-boot-tools` (257.9) — provides `/usr/bin/bootctl`
- `systemd-boot-efi` (257.9) — provides the EFI binaries (`systemd-bootx64.efi`,
  `linuxx64.efi.stub`, `addonx64.efi.stub`)

The dependency chain is: `systemd-boot` → `systemd-boot-tools` → `systemd-boot-efi`
(prefers `systemd-boot-efi-signed` if available).

---

## R_bootctl_efivars — systemd-boot: UEFI boot entry registration

**Provenance: [docs]** for the flag semantics (man `bootctl`, systemd 257.9);
**[verified 2026-12-08, F45 VM]** for the "Observed on F45" subsection.

### Which commands write to EFI variables (efivars)

| Command | Writes to efivars? | Details |
|---|---|---|
| `bootctl install` | **YES** | Adds "Linux Boot Manager" entry at **top** of boot order |
| `bootctl update` (no flags) | **YES** | Adds entry at **end** of boot order **only if missing** |
| `bootctl update --no-variables` | **NO** | Only updates EFI binary on ESP |
| `bootctl remove` | **YES** | Removes entry and `LoaderSystemToken` EFI variable |
| `bootctl random-seed` | **YES** | Writes `LoaderSystemToken` only |
| `kernel-install add/remove` | **NO** | Only manages files on ESP |
| `systemd-boot-update.service` | **NO** | Uses `--variables=no --graceful` (`R_bootctl_update`) |

### The `--no-variables` flag

Available since systemd v220; systemd 258 documents `--variables=yes|no|auto` in its place, and
F45's unit uses `--variables=no`. From the 257 man page: *"Do not touch the firmware's boot
loader list stored in EFI variables."* This copies the EFI binary to the ESP without creating or
modifying any NVRAM boot entry.

### The `--graceful` flag

Does not suppress variables but tolerates failure: ignores errors when EFI variables
cannot be written, or when systemd-boot is not installed. Used by
`systemd-boot-update.service` in combination with `--variables=no`.

### The `--efi-boot-option-description` flag

`bootctl install` names the UEFI entry "Linux Boot Manager" by default. This can be
overridden with `--efi-boot-option-description=DESCRIPTION`.

### Observed on F45

`efibootmgr -v` after `install`, booted through it:
```
BootCurrent: 0004
BootOrder: 0004,0003,0000,0001
Boot0004* Fedora  HD(1,GPT,…)/\EFI\fedora\shimx64.efi
```

Shim's "Fedora" entry is the only OS entry, first and booted; there is no "Linux Boot Manager":
`systemd-boot-unsigned` has no scriptlets (`R_systemd_boot_package`), so nothing on Fedora runs
`bootctl install`. On Ubuntu, `apt install systemd-boot` ran it and put that entry first.

---

## R_systemd_boot_package — systemd-boot-unsigned: what installing it does

**Provenance: [verified 2026-12-08, systemd 262.2-1.fc45]** — `rpm -q --scripts`, `rpm -ql`,
`rpm -q --requires` / `--provides` in a `fedora:45` container; `rpm -qf /usr/bin/bootctl` and
`systemctl is-enabled` on the F45 VM.

- `systemd-boot-unsigned` has **no scriptlets**: installing or upgrading it runs neither
  `bootctl install` nor `kernel-install`, writes nothing to the ESP and adds no UEFI entry. It
  ships `/usr/lib/systemd/boot/efi/systemd-bootx64.efi`, `linuxx64.efi.stub`,
  `addonx64.efi.stub` and man pages.
- It provides `systemd-boot`, which `systemd-ukify` *requires* on x86-64 through a rich
  dependency (`systemd-boot if (filesystem(x86-64) or …)`), so installing ukify brings the stub.
  On Ubuntu the stub's package was only a Recommends of ukify.
- `bootctl` ships in `systemd-udev`, installed on every Fedora, and so does
  `systemd-boot-update.service` — disabled on F45 (`R_bootctl_update`).

---

## R_bootctl_update — systemd-boot: the `systemd-boot-update.service` and version-gated `bootctl update`

**Provenance: [verified 2026-12-08, systemd 262.2-1.fc45]** — `systemctl cat` and
`systemctl is-enabled` on the F45 VM; the service enabled on a nested F45 VM through a reboot
and a `systemctl restart`, its journal read.

The service file at `/usr/lib/systemd/system/systemd-boot-update.service`, shipped by
`systemd-udev`:

```ini
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=bootctl --variables=no --graceful update

[Install]
WantedBy=sysinit.target
```

- `--variables=no` — **never writes to EFI variables**; it only updates binaries on the ESP.
- `--graceful` — silently does nothing if systemd-boot is not installed.
- Ordered `Before=sysinit.target` (early boot).
- **Disabled** on F45; `systemctl enable systemd-boot-update.service` turns it on.

### `bootctl update` is version-gated — NOT a self-heal for a same-version file

`bootctl update` overwrites an ESP copy only when its source is a **newer version**; otherwise
it logs `Skipping "<file>", same boot loader version in place already.` (or `newer boot loader
version`). Also **[verified 2026-07-17, Ubuntu 26.04]**.

- The source is `.efi.signed` when it exists, and its version is the one compared: with 262.2
  installed by `rpm -U --noplugins` beside a 262-3 `.signed`, it skipped the 262-3 ESP copy.
- The version is the `#### LoaderInfo: systemd-boot <version> ####` marker in the `.sdmagic`
  section: `bootctl`'s messages, read with `strings`, call a binary without that section or
  marker versionless. The 262.2 binary carries the string twice, in `.rodata` and `.sdmagic`,
  both `262.2-1.fc45` (`objdump -h`, `grep -a -b`), and so does its `.efi.signed`.
- It skips shim's `EFI/BOOT/BOOTX64.EFI` and `fbx64.efi` as `owned by another boot loader (no
  version info found)`, and never looks at `EFI/fedora/grubx64.efi`.
- Given a newer `.signed`, it first saves the old copy as
  `EFI/systemd/systemd-boot-fallbackx64.efi`, then copies `.signed` to `EFI/systemd/` only:
  MOK-signed still, but `grubx64.efi` keeps the old version. systemd 261's NEWS adds a fallback
  UEFI entry to this; `--variables=no` adds none.

So the service never re-signs, and acts only on a version bump the dnf hook has not copied yet;
a same-version copy is refreshed by `install` and the hook alone.

---

## R_anaconda_layout — Anaconda: Fedora 45 Workstation's default disk and boot layout

**Provenance: [verified 2026-12-07, Fedora 45 Workstation]** — read on a default install with
encryption checked, before `install` ran; **[docs]** `kernel-install(8)` for `$BOOT`.

| Partition | Type | Mount | Encrypted |
|---|---|---|---|
| `vda1` 600 MiB | vfat, EFI System | `/boot/efi` | no |
| `vda2` 2 GiB | ext4, GPT type "Linux filesystem", not XBOOTLDR | `/boot` | **no** |
| `vda3` | LUKS2 → btrfs, subvolumes `root` and `home` | `/`, `/home` | yes |

- With no XBOOTLDR partition, kernel-install's `$BOOT` is the ESP, so UKIs go to
  `ESP/EFI/Linux/`. **[docs]**
- `/proc/cmdline`: `BOOT_IMAGE=(hd0,gpt2)/vmlinuz-<ver> root=UUID=… ro rootflags=subvol=root
  rd.luks.uuid=luks-… rhgb quiet`.
- `/etc/kernel/cmdline` exists, written by Anaconda, and ends in a trailing space.
  `/etc/kernel/install.conf` does not; `/usr/lib/kernel/install.conf` is all comments.
- `/boot` holds `vmlinuz-<ver>`, `initramfs-<ver>.img`, the `0-rescue-<machine-id>` pair,
  `grub2/` and `loader/entries/`, BLS entries for GRUB; `/etc/default/grub` sets
  `GRUB_ENABLE_BLSCFG=true` and `GRUB_DEFAULT=saved`.
- Secure Boot is on, with shim 16.1 and `mokutil` 0.7.2 installed.

---

## R_kernel_rpm_scriptlets — kernel-core: the package calls kernel-install itself

**Provenance: [verified 2026-12-07, kernel-core 7.3.8-300.fc45, systemd 262.2]** —
`rpm -q --scripts kernel-core` and `/usr/lib/kernel/install.d/90-uki-copy.install` on a Fedora 45
VM; **[docs]** `kernel-install(8)` for `--entry-type`.

- Install: `%posttrans` runs `/bin/kernel-install add <ver> /lib/modules/<ver>/vmlinuz || exit 0`,
  unconditionally — no bridge hook, no gate. The image comes from the module tree on the root
  filesystem, not from `/boot`.
- The `|| exit 0` turns a failed `kernel-install add` — dracut, ukify or signing — into a
  successful RPM transaction; nothing but a later check sees the missing UKI.
- Removal: `%preun` runs `kernel-install remove <ver> --entry-type type1 || exit 0`; the option is
  passed when `kernel-install --help` lists it, as systemd 262's does.
- `--entry-type type1` sets `KERNEL_INSTALL_BOOT_ENTRY_TYPE=type1` for every plugin, and
  `90-uki-copy.install` exits early on it ("not removing UKI related"). **Removing a kernel package
  therefore leaves its UKI in `EFI/Linux/`.** `50-depmod.install` likewise keeps `modules.dep`
  whenever an entry type is set. Also seen when `installonly_limit=3` made dnf remove the oldest
  kernel, not the running one, to install a fourth. **[verified 2026-12-08]**
- `kernel-core` owns its `/boot` files — `vmlinuz`, `initramfs`, `config`, `System.map`, `.hmac`,
  `symvers` — as `%ghost`, so removing a kernel installed before `layout=uki` erases the copies
  GRUB booted. **[verified 2026-12-08]**
- `kernel-uki-virt`, Fedora's prebuilt UKI, removes its own with
  `kernel-install remove <ver> --entry-type type2` in `%preun`. Under `layout=uki`, for a
  version whose `vmlinuz` is gone, the one boot file that call deletes is `90-uki-copy.install`'s
  `<entry-token>-<ver>.efi` with its `.extra.d/`; besides, `50-depmod` deletes the leftover
  `modules.*`, `90-loaderentry` any Type 1 entry for the version, and `95-kernel-hooks` runs
  `/etc/kernel/prerm.d/`; `20-grub` exits on the layout, `51-dracut-rescue` on every remove.
  **[verified 2026-12-08, kernel-uki-virt 7.3.8-300.fc45]** — `rpm -qp --scripts` on the
  downloaded package; the plugins read on the VM.
- With `entry-token=auto`, the token is `/etc/kernel/entry-token` if present, else the machine
  ID once initialised, else os-release's `IMAGE_ID=`, then `ID=`. **[docs]** `kernel-install(8)`

---

## R_grub2_efi_scriptlet — grub2-efi-x64: GRUB is copied back to the ESP on every update

**Provenance: [verified 2026-12-08, grub2-efi-x64 2.12-83.fc45]** — `rpm -q --scripts` and
`rpm -q --qf '[%{FILENAMES} %{FILEFLAGS:fflags}\n]'` on the F45 VM.

- `%posttrans` runs `cp -d --preserve=all /usr/lib/efi/grub2/<evr>/EFI/fedora/* /boot/efi/EFI/fedora || :`
  on every install, update and reinstall, so `grubx64.efi` is GRUB again after any of them. The
  ESP path is hard-coded; image mode (`/run/ostree-booted`) skips the copy.
- It owns `/boot/efi/EFI/fedora/grubx64.efi` and `grub.cfg` only as `%ghost` (size 0, no
  digest), so `rpm -V grub2-efi-x64` stays silent whatever sits there. A ghost is still erased
  with its package. **[docs]**
- `%posttrans` also writes a `grub.cfg` stub beside the real binary, owned as `%config %ghost`;
  it outlives a downgrade or update, keeping that version's directory, unowned and off every boot
  path.
- It ships no RPM triggers.

---

## R_dnf_actions_plugin — libdnf5-plugin-actions: running a command after a dnf transaction

**Provenance: [docs]** `libdnf5-actions(8)`; **[verified 2026-12-08, dnf5 5.4.9]** in a
`fedora:45` container, an action that overwrote `grubx64.efi` around `dnf reinstall
grub2-efi-x64`, `dnf5daemon-client` included; and on the F45 VM with this project's hook, under
`pkcon` (PackageKit 1.4.1) and GNOME Software 51.1, online and offline.

- Not installed by default. It reads `*.actions` files from
  `/etc/dnf/libdnf5-plugins/actions.d/` in lexical order; a line is
  `callback:package_filter:direction:options:command`, `#` starts a comment. **[docs]**
- `post_transaction` with an empty filter runs the command once per transaction, **after every
  RPM scriptlet, `%posttrans` included**: what it writes over `grubx64.efi` stays. **[verified]**
- The command is no shell: it is split on spaces, `${…}` variables are substituted and backslash
  escapes undone; a space is written `\ `. **[docs]**
- `raise_error=1` turns a failed command into a failed dnf run: exit 1 and `File "<file>" on line
  <n>: Exit code: <code>`. The RPM transaction is already committed. **[verified]** Without the
  option the failure is only logged. **[docs]**
- **The command's stdout is a protocol**: every line must be `key=value` (`tmp.`, `conf.`, `var.`,
  `log.<level>=`, `stop=`, `error=`); any other line fails the run like a non-zero exit under
  `raise_error=1`. Its stderr reaches the terminal unchanged. **[verified]**
- `enabled=host-only` skips the action for an `--installroot` operation. **[docs]**
- `dnf5daemon-server` (GNOME Software), PackageKit's `libpk_backend_dnf5` (`pkcon`) and `dnf5
  offline _execute` (offline updates, in `dnf5-offline-transaction.service`) all run actions.
  **[verified]** Plain `rpm` and `dnf --noplugins` bypass the plugin. **[docs]**
- Away from a terminal the command's stderr reaches only the journal of the process running it —
  `dnf5daemon-server`, `packagekitd`, the offline unit — and, offline, `dnf5 offline log`; a
  kernel in the transaction buries it in thousands of lines of dracut output. **[verified]**
- GNOME Software shows a failed action online as "Unable to install <app>", whose details hold
  only the plugin's `File "…" on line <n>: Exit code: <code>`; the app keeps its Install button
  though installed, and the next Download fails until a refresh. **[verified]**
- Offline, a failed action fails the offline unit, whose `OnFailure=` unit reboots; GNOME
  Software then reports "Software Updates Installed", with no trace of the failure but in
  `dnf5 offline status` ("did not finish"), `dnf5 offline log` and the journal. **[verified]**
- GNOME Software's background download stages an offline transaction with a test transaction
  only, which runs no action. **[verified]**

---

## R_dracut_rescue_plugin — dracut-config-rescue: the rescue image and its loader entry

**Provenance: [verified 2026-12-08, dracut-config-rescue 111-5.fc45]** — read from
`/usr/lib/kernel/install.d/51-dracut-rescue.install` and
`/usr/lib/dracut/dracut.conf.d/02-rescue.conf` on the F45 VM, sizes from its `/boot`; **[docs]**
`dracut.conf(5)` for `dracut_rescue_image`.

- On `add`, the plugin sources every `*.conf` in `/etc/dracut.conf.d`,
  `/usr/lib/dracut/dracut.conf.d` and `/run/initramfs/dracut.conf.d`, in basename order (a file
  in `/etc` replaces a same-named one in `/usr`), and builds only if `dracut_rescue_image` ends up
  `"yes"`. `dracut.conf(5)` gives the default as no; the package's `02-rescue.conf` sets yes.
- It builds once per machine — it skips when its loader entry, kernel and initrd already exist —
  copying the kernel and running `dracut --no-hostonly --no-uefi -a rescue`: a 275 MB initrd on
  the VM, against 59 MB host-only.
- Where: if `$BOOT/<entry-token>` exists (the parent of `ENTRY_DIR_ABS`), kernel and initrd go to
  `$BOOT/<token>/0-rescue/` and a Type 1 entry to `$BOOT/loader/entries/<machine-id>-0-rescue.conf`
  with `linux` and `initrd` as loose files. Otherwise they go to `/boot` as
  `vmlinuz-0-rescue-<machine-id>` and `initramfs-0-rescue-<machine-id>.img`, with a BLS entry for
  GRUB in `/boot/loader/entries/`.
- It skips only when `KERNEL_INSTALL_INITRD_GENERATOR` names another generator; it never checks
  the layout, so it runs under `layout=uki` too.

---

## R_shim_fallback — shim-x64: the removable-media fallback on Fedora

**Provenance: [verified 2026-12-08, shim-x64 16.1-7]** — `rpm -ql`, `rpm -q --scripts` and
`rpm -q --whatrequires mokutil` on the F45 VM; **[docs]** shim's upstream `README.fallback` for
what `fbx64.efi` does.

- The package owns `/boot/efi/EFI/BOOT/BOOTX64.EFI` (shim) and `EFI/BOOT/fbx64.efi`, and in
  `EFI/fedora/` `shimx64.efi`, `shim.efi`, `mmx64.efi` and `BOOTX64.CSV`, with copies under
  `/usr/lib/efi/shim/<ver>/`. Its `%posttrans` copies both trees to `/boot/efi` on every install
  and update (`cp -pR … || :`), a hard-coded path, skipped on image mode (`/run/ostree-booted`).
- `shim-x64` requires `mokutil`.
- Started from `EFI/BOOT/` with `fbx64.efi` beside it, shim runs the fallback, which reads each
  `EFI/*/BOOTX64.CSV`, creates the boot entries they name — "Fedora" → `\EFI\fedora\shimx64.efi`
  — and boots the first. **[docs]** With a TPM it counts down "Boot Option Restoration" for 5 s
  and resets instead; a key opens the "Boot Option Restored" menu, whose "Always continue boot"
  skips the countdown from then on. **[src]** shim 16.1 `fallback.c`
- A pending MOK request is handled before the fallback (`check_mok_request()` in `mok.c`), by
  MokManager from shim's own directory. `EFI/BOOT/` has none, so shim says "MokManager is missing
  on removable media" and resets; the request stays, and the fallback never runs. **[src]**;
  **[verified 2026-12-12, ThinkPad T14s Gen 1]**, where a Fedora live USB then enrolled the key.
- Lenovo's Boot Order Lock keeps a new entry out of the firmware's boot list: `efibootmgr` showed
  "Fedora" first in `BootOrder`, yet every boot took the generic "NVMe0" entry and the fallback.
  Lock off, one more fallback, and "Fedora" booted. **[verified 2026-12-12, ThinkPad T14s Gen 1]**;
  the same on an E480, https://bugs.launchpad.net/bugs/1761895.

---

## R_shim_trust_sources — shim and systemd-boot: what boots besides the MOK-signed chain

**Provenance: [src]** shim 16.1 (`verify.c`, `shim.c`, `pe.c`, `loader-proto.c`) and systemd
v262 (`src/boot/boot.c`, `src/boot/linux.c`); **[verified 2026-12-08, shim-x64 16.1-7]**
`mokutil --db`, `--kek`, `--list-enrolled`, `--mokx --list-enrolled` on the F45 VM (OVMF).

- shim checks a second stage, and anything later loaded through its hooks, against denylists
  first — firmware `dbx`, its built-in dbx, `MokListX`, each by image hash and by signing
  certificate — then accepts it if any of these signed it: firmware `db` (skipped once
  `MokIgnoreDB` is set), `MokListRT`, its built-in vendor certificate. **[src]**
- A `db` or MOK certificate whose extended key usage holds `1.3.6.1.4.1.2312.16.1.2`, the
  module-signing-only OID, is skipped (`verify_eku()` in `verify.c`): it signs nothing shim
  boots. **[src]**; seen on the VM in `R_akmods_mok`.
- The VM's `db` holds Microsoft Corporation UEFI CA 2011 and Microsoft UEFI CA 2023, the CAs
  that sign every distribution's shim, beside Windows' own; `MokListRT` lists the Fedora Secure
  Boot CA, shim's vendor certificate, mirrored. **[verified]**
- `mokutil --export` writes every `MokListRT` certificate, the vendor one included, to
  `MOK-NNNN.der` in the current directory; the vendor certificate's DER sits verbatim inside
  `shimx64.efi`. **[verified 2026-12-08, mokutil 0.7.2]**
- So shim starts as `grubx64.efi` stock Fedora GRUB, or anything Microsoft's third-party CA
  signed. Fedora GRUB reads the `EFI/fedora/grub.cfg` stub, which `grub2-efi-x64`'s
  `%posttrans` points at `/boot/grub2/grub.cfg` (`R_grub2_efi_scriptlet`), and boots the stock
  BLS entries, kernels and initramfs still on the unencrypted `/boot`. **[src]**
- systemd-boot starts a Type 1 `linux` entry through `LoadImage()`, so shim accepts a
  Fedora-signed kernel there by the vendor certificate, and reads its `initrd` files unverified.
  The entry's command line stays editable under Secure Boot; only UKIs refuse edits. **[src]**
- The firmware verifies `shimx64.efi` itself against `db`: another distribution's
  Microsoft-signed shim at that path boots under the existing "Fedora" entry and trusts its own
  vendor's GRUB and kernels. No MOK variable reaches the firmware's own check. **[docs]** UEFI
  spec, `db`/`dbx` image verification.
- `MokListX` holding Fedora's CA (`mokutil --mokx --import`) refuses every image shim verifies
  in full whose only signature chains to it: GRUB, a kernel in a Type 1 entry,
  `kernel-uki-virt`, and shim's own MokManager and fallback, which `start_image()` verifies like
  a second stage — MOK changes would then need Secure Boot off. **[src]**
- It would not refuse the Fedora kernel inside a MOK-signed UKI: shim 16's loader protocol
  checks a section already authenticated with its parent against denylists by hash only, never
  by certificate. systemd's comment in `linux.c` says MOKX applies; by certificate it does not.
  **[src]**; unverified on hardware.
- An image with several signatures passes when any one does; a denied one does not veto the
  rest. **[src]**
- `MokIgnoreDB` (`mokutil --ignore-db`) makes shim refuse Microsoft-signed images at
  `grubx64.efi` and through systemd-boot, Windows' boot manager included. **[src]**
- fwupd's `fwupdx64.efi.signed` carries Fedora's signature and kexec under lockdown checks the
  kernel's: what `MokListX` would do to firmware updates and kdump. **[unverified]**

---

## R_kernel_install_layout — kernel-install: layout auto-detection and UKI configuration

> **Ubuntu-sourced in part.** Layout detection and the default configuration were read on Ubuntu; re-read them against systemd 262's `kernel-install(8)`. The Fedora plugins below were read on F45.

**Provenance: [docs]** — `man kernel-install` (systemd 257.9), cross-checked **[src]** against
the installed plugins and `/usr/lib/kernel/install.conf`, 2026-03-31 on Ubuntu 25.10.

### Layout detection: explicit setting overrides auto-detection

`kernel-install` determines the layout (BLS vs UKI) via:

1. Explicit `layout=` in `/etc/kernel/install.conf` or `/usr/lib/kernel/install.conf`
2. Auto-detection (only when `layout=` is blank or `auto`): if `$BOOT/EFI/Linux/` exists
   and `$BOOT/loader/entries/` does not → `uki`; if `$BOOT/loader/entries/` exists → `bls`;
   otherwise → `other`

**Critical**: an explicit `layout=uki` overrides auto-detection entirely. This matters
because `bootctl install` creates `$BOOT/loader/entries/`, which would cause
auto-detection to choose BLS. With explicit `layout=uki`, this directory is ignored and
UKI layout is used regardless. Confirmed via `man kernel-install` (systemd 257.9).

### Default configuration

`/usr/lib/kernel/install.conf` exists but is entirely commented out:
```
#layout=bls|other|...
#initrd_generator=dracut|...
#uki_generator=ukify|...
```

`/etc/kernel/install.conf` does not exist by default.

### Relevant kernel-install plugins

| Plugin | Layout | Purpose |
|---|---|---|
| `50-dracut.install` | any | Builds initrd (or UKI if `uki_generator=dracut`) in staging area |
| `60-ukify.install` | uki | Assembles UKI from kernel + initrd in staging area using ukify. **Shipped by `systemd-ukify` package.** |
| `90-loaderentry.install` | bls | Copies kernel+initrd to ESP, creates Type #1 `.conf` entry |
| `90-uki-copy.install` | uki | Copies `uki.efi` from staging area to `ESP/EFI/Linux/` |

Fedora adds, **[src]** read on the F45 VM 2026-12-08:

| Plugin (package) | Under `layout=uki` |
|---|---|
| `20-grub.install` (`grub2-common`) | exits; otherwise it copies the kernel and its files to `/boot` and writes GRUB's BLS entry |
| `51-dracut-rescue.install` (`dracut-config-rescue`) | runs: the rescue image (`R_dracut_rescue_plugin`) |
| `92-tuned.install` (`tuned`) | on `add`, adds `$tuned_params` to GRUB's `/boot/loader/entries/<machine-id>-*.conf` if they exist |
| `95-kernel-hooks.install` (`grubby`) | runs `/etc/kernel/postinst.d/` or `prerm.d/` when `$BOOT_DIR_ABS` is absent; neither exists on the VM |
| `95-set-boot-entry.install` (`grub2-common`) | on `add`, turns GRUB's `tmp_saved_entry` into `saved_entry` if set |
| `99-grub-mkconfig.install` (`grub2-common`) | exits unless BLS is off, Xen PV or ppc64le OPAL |

So a kernel install under `layout=uki` writes to the ESP only its UKI, and to `/boot` only
`symvers-<ver>.xz`, copied by `kernel-core`'s own `%posttrans`: no `vmlinuz`, `initramfs`,
`config` or `System.map`. **[verified 2026-12-08, kernel-core 7.3.6 and 7.3.7, F45 VM]** — the
ESP and `/boot` listed before and after each install.

### Configuration needed for UKI layout

To switch from BLS (default) to UKI, `/etc/kernel/install.conf` must contain:
```
layout=uki
initrd_generator=dracut
uki_generator=ukify
```

This causes:
1. `50-dracut.install` to build the initrd in the staging area
2. `60-ukify.install` to assemble the UKI (kernel + initrd + cmdline, signed)
3. `90-uki-copy.install` to copy the UKI to `ESP/EFI/Linux/ENTRY-TOKEN-VERSION.efi`
4. `90-loaderentry.install` to skip (wrong layout)

---

## R_rpm_unowned_files — rpm: a file no package owns survives the updates beside it

**Provenance: [verified 2026-12-08, rpm 6.1.0, systemd-boot-unsigned 262-3 → 262.2]** —
`rpm -Uvh --noplugins` on a nested F45 VM, `sha256sum`, `stat` and `rpm -qf` around it.

- An upgrade erases and replaces only the files a package owns, `%ghost` ones included
  (`R_grub2_efi_scriptlet`); a file no package owns is left alone. **[docs]**
- `/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed`, which `install` writes beside the
  package's `systemd-bootx64.efi`, is owned by no package and kept its hash and mtime through
  the upgrade.

---

## R_systemd_boot_removal — Effect of removing the systemd-boot package

**Provenance: [verified 2026-12-08, systemd 262.2-1.fc45]** — `dnf remove --assumeno`, `rpm -qf`
and the plugin source in a `fedora:45` container; the hook's side **[src]** from
`root/usr/local/libexec/uki-restore`. Not run end to end on a live setup.

`dnf remove systemd-boot-unsigned` also removes `systemd-ukify`, listed as a dependent package
(ukify requires `systemd-boot` on x86-64, `R_systemd_boot_package`). The package has no
scriptlets, so nothing on the ESP or in NVRAM changes.

**What survives**: signed systemd-boot at `EFI/fedora/grubx64.efi` and `EFI/systemd/`, the UKIs
in `EFI/Linux/`, `systemd-bootx64.efi.signed` (unowned, so rpm leaves it and its directory), the
actions file, `install.conf` and `uki.conf`. The machine boots its existing kernels.

**What breaks**:

- `60-ukify.install` belongs to `systemd-ukify`, so a new kernel stages no `uki.efi`.
  `90-uki-copy.install` (`systemd-udev`) then falls back to the kernel image, refuses it with
  `Error: … is missing .efi suffix.` and exits 1; `kernel-core`'s `|| exit 0` hides that
  (`R_kernel_rpm_scriptlets`). The new kernel has no UKI; `verify` check 11 reports it.
- `uki-restore`'s `sbsign` finds no `systemd-bootx64.efi`, so the hook fails, from the removing
  transaction on; with `raise_error=1` every dnf run exits 1 (`R_dnf_actions_plugin`).

Repair: reinstall both packages, then `rebuild-ukis`. The README warns against the removal; a
way back to GRUB is `design/ideas/uninstall-script.md`.

---

## R_ukify_plugin — 60-ukify.install: config file resolution and signing

**Provenance: [src]** — read from the installed `60-ukify.install` and `/usr/lib/systemd/ukify`,
2026-03-31 on systemd-ukify 257.9, re-checked 2026-08-25 on 259.5. File:line citations below are
into those files.

`60-ukify.install` is a Python script that loads ukify as a module and calls it
directly. Key behaviors confirmed by reading the source:

### uki.conf resolution

The plugin calls `uki_conf_location()` which searches, in order:
1. `/etc/kernel/uki.conf`
2. `/run/kernel/uki.conf`
3. `/usr/local/lib/kernel/uki.conf`
4. `/usr/lib/kernel/uki.conf`

The first file found is passed to `ukify.apply_config()`, which reads the `[UKI]`
section including `SecureBootPrivateKey` and `SecureBootCertificate`. Our
`/etc/kernel/uki.conf` takes priority over the vendor default at `/usr/lib/kernel/`.

**The whole config is honoured, not a whitelist of keys** (re-checked 2026-08-25 against the
installed `60-ukify.install` and `/usr/lib/systemd/ukify`, systemd 259.5). `call_ukify()` sets
`opts2.config = uki_conf_location()` and then calls ukify's own `apply_config()`, so every
config key ukify knows about is applied — including the `[PCRSignature:NAME]` sections
(`config_key='PCRSignature:/PCRPrivateKey'`, `.../PCRPublicKey`, `.../PCRCertificate`,
`.../Phases` in ukify's option table). The plugin force-overrides only `uname`, `linux`,
`initrd`, `output`, `devicetree`, `stub` and `cmdline` — the last one unconditionally, with
an upstream `TODO: we unconditionally set the cmdline here, ignoring the setting in the config
file. Should we not do that?`. Practical consequence: **signed PCR policies need no patched
tooling on Ubuntu** — dropping a `[PCRSignature:…]` section into `/etc/kernel/uki.conf` is
enough for every subsequent `kernel-install add` to sign them. See
`design/ideas/tpm2-auto-unlock.md`.

### cmdline resolution

The plugin calls `input_file_location('cmdline')` which searches:
1. `/etc/kernel/cmdline`
2. `/usr/lib/kernel/cmdline`

If neither exists, falls back to `/proc/cmdline` with `BOOT_IMAGE=` and `initrd=`
filtered out. Our `/etc/kernel/cmdline` written in step 4 is picked up correctly.

#### `systemd.machine_id=` is auto-injected into the UKI cmdline

Verified on systemd 259, `/usr/lib/kernel/install.d/60-ukify.install:203-205`:

```python
if (opts.entry_token == opts.machine_id and
    not any(opt.startswith('systemd.machine_id=') for opt in options)):
    options += [f'systemd.machine_id={opts.machine_id}']
```

When the entry-token equals the machine-id (our layout — `bootctl install
--make-machine-id-directory=auto`, no custom entry-token, so entry-token defaults to
the machine-id), the plugin appends `systemd.machine_id=<id>` to the UKI's embedded
`.cmdline` **at build time**. The same guard exists for Type #1 BLS entries in
`90-loaderentry.install:103-104`. Two consequences:

- It ends up in `/proc/cmdline` on every boot even though it is **not** in
  `/etc/kernel/cmdline` — the source of the phantom diff the install script used to
  report on re-run.
- The `not any(...)` check makes it idempotent: the built UKI carries the parameter
  exactly once whether or not `/etc/kernel/cmdline` lists it. So the install script
  strips `systemd.machine_id=` from its derived cmdline (alongside `BOOT_IMAGE=`) —
  safe because kernel-install re-adds it deterministically. See `D_cmdline_derivation`.

`systemd.machine_id=` is a PID 1 directive that seeds `/etc/machine-id` only when it is
empty (stateless / first-boot / factory-reset images); on a stateful install it is a
boot-time no-op.

### Layout gating

The plugin checks `KERNEL_INSTALL_LAYOUT` (set by `kernel-install` from `install.conf`)
and exits immediately if it's not `uki`. This confirms that the explicit `layout=uki`
in our `install.conf` is what activates this plugin.

### Config file ownership

Neither `/etc/kernel/install.conf` nor `/etc/kernel/uki.conf` is owned by any package.
Confirmed via `dpkg -S` and `apt-file search`. The vendor defaults at `/usr/lib/kernel/`
are owned by `systemd` (install.conf) and `systemd-ukify` (uki.conf), both entirely
commented out. Our files in `/etc/kernel/` override them without conflict.

---

## R_stub_console — systemd-stub: a `console=` the UKI does not carry, and Plymouth's text view

**Provenance: [verified 2026-12-08, systemd 262.2-1.fc45, plymouth 26.134.222-6.fc45]** — the
first boot of a UKI on the F45 VM (QEMU Q35, OVMF, Secure Boot on): `/proc/cmdline`,
`/etc/kernel/cmdline`, `/sys/firmware/dmi/entries/`, `strings -el` on
`/usr/lib/systemd/boot/efi/linuxx64.efi.stub`, the boot's journal; **[src]**
[systemd#41387](https://github.com/systemd/systemd/pull/41387) for when the stub appends.

- The running command line ends in `console=uart,io,0x3f8 console=tty0`, after the
  `systemd.machine_id=` that `60-ukify.install` puts in `.cmdline` (`R_ukify_plugin`). Neither
  `/etc/kernel/cmdline` nor any kernel-install or dracut config carries them, and the VM has no
  SMBIOS type 11 entry. **[verified]**
- `linuxx64.efi.stub` holds `* console=*`, `console=hvc0`, `console=tty0` and `console=uart,io,`
  with ports 0x3f8, 0x2f8, 0x3e8 and 0x2e8: the stub appends them at boot, under Secure Boot
  too. **[verified]**
- #41387 (merged 2026-04-01): the stub appends only when the command line has no `console=` —
  `hvc0` for exactly one virtio console, else a serial console for exactly one serial device the
  firmware uses. It decides from devices, not files. Its text names `ttyS0` and no `tty0`, so
  262.2's form came later and its exact conditions are unread. **[src]**
- So once a UKI boots, `/proc/cmdline` is no longer `/etc/kernel/cmdline` plus
  `systemd.machine_id=`. The UKI's own `.cmdline` is unread: the ESP is root-only. **[verified]**
- In that boot plymouthd ran in the initrd and took the LUKS passphrase, but in text, not the
  splash; it sent systemd `SIGRTMIN+20` (status output on), and
  `/sys/class/tty/console/active` reads `ttyS0 tty0`. Under GRUB, with no `console=`, the same
  VM showed the splash. **[verified]**
- Plymouth forces its details view when a serial console is active, and
  `plymouth.ignore-serial-consoles` on the command line overrides that. **[unverified]** — a
  2011 plymouth list post and freedesktop bug 22239, not re-read in plymouth 26.

---

## R_dkms_mok — Ubuntu's DKMS MOK: module-signing-only key

> **Ubuntu-sourced.** Fedora's counterpart is akmods' key, which lacks the module-only EKU:
> `R_akmods_mok`.

**Provenance: [verified 2026-04-09, Ubuntu 26.04]** — observed across a real 25.10 → 26.04
upgrade with Nvidia DKMS drivers; the code paths quoted below are **[src]** (`shim-signed`
postinst, `/usr/sbin/dkms`); the OID's meaning to shim is **[src]** in `R_shim_trust_sources`.

Ubuntu generates a separate MOK specifically for signing DKMS kernel modules (e.g. Nvidia
proprietary drivers). This key is distinct from the MOK generated by this project and uses
a special OID that restricts it to module signing only.

### Key details

| Property | Value |
|---|---|
| Private key | `/var/lib/shim-signed/mok/MOK.priv` |
| Certificate (DER) | `/var/lib/shim-signed/mok/MOK.der` |
| CN | `<hostname> Secure Boot Module Signature key` |
| Algorithm | RSA 2048 |
| Validity | 36500 days (~100 years) |
| Passphrase | None |
| Extended Key Usage | `codeSigning`, `1.3.6.1.4.1.2312.16.1.2` (module-signing-only) |
| OpenSSL config | `/usr/lib/shim/mok/openssl.cnf` (shipped by `shim-signed`) |
| Generated by | `update-secureboot-policy --new-key` (from `shim-signed` package) |

### The module-signing-only OID

The OID `1.3.6.1.4.1.2312.16.1.2` is the critical security property. When shim encounters
a MOK certificate with this OID, it makes the certificate available to the Linux kernel for
module signature verification but **does not use it to verify PE boot images**
(bootloaders, UKIs, kernels loaded via `LoadImage()`). This means:

- The DKMS MOK **cannot** sign a malicious bootloader, UKI, or kernel image
- An attacker who compromises `/var/lib/shim-signed/mok/MOK.priv` can sign malicious
  **kernel modules**, but cannot bypass boot image verification
- The evil maid protection provided by this project is **not weakened** by the DKMS MOK

The OID is defined in the kernel source tree (see `Documentation/admin-guide/module-signing.rst`)
and recognized by shim since the feature was coordinated between the kernel and shim
maintainers (https://lkml.org/lkml/2015/8/26/741).

### When is the DKMS MOK generated?

**Only on systems with DKMS modules** — not on all Ubuntu systems. Two code paths:

**1. `shim-signed` postinst migration** (during package upgrade):

```sh
# /var/lib/dpkg/info/shim-signed.postinst (configure case)
if dpkg --compare-versions "$2" lt "1.34.7" && [ -d /var/lib/dkms ]; then
    SHIM_NOTRIGGER=y update-secureboot-policy --new-key
    sign_dkms_modules    # re-signs all installed DKMS modules with the new key
    SHIM_NOTRIGGER=y update-secureboot-policy --enroll-key
fi
```

This fires when upgrading from `shim-signed` < 1.34.7 AND `/var/lib/dkms` exists (i.e.
DKMS has been installed at some point). The `sign_dkms_modules` function iterates over
all installed kernels and DKMS modules, uninstalls each module, re-signs with the new
MOK via `kmodsign`, and reinstalls.

**2. DKMS module build** (on-demand, any time a DKMS module is built):

```sh
# /usr/sbin/dkms, Ubuntu-specific path (~line 970)
mok_signing_key="/var/lib/shim-signed/mok/MOK.priv"
mok_certificate="/var/lib/shim-signed/mok/MOK.der"
if [[ ! -f "${mok_signing_key}" ]] || [[ ! -f "${mok_certificate}" ]]; then
    SHIM_NOTRIGGER=y update-secureboot-policy --new-key
    update-secureboot-policy --enroll-key
fi
```

Additionally, `update-secureboot-policy --enroll-key` has guards in `validate_actions()`
that prevent enrollment when:
- Not running on UEFI
- Secure Boot is not enabled
- Fewer than 2 entries in `/var/lib/dkms` (no real DKMS modules)

### MOK enrollment flow

When the DKMS MOK is generated, `update-secureboot-policy --enroll-key` uses debconf to
prompt the user for a temporary password (8–16 characters), then calls
`mokutil --import /var/lib/shim-signed/mok/MOK.der`. On next reboot, shim's MokManager
prompts the user to enroll the key using that password — the same flow as this project's
MOK enrollment, but triggered automatically by the package system.

### Coexistence with this project's MOK

On a system with both this project and DKMS modules, `mokutil --list-enrolled` shows
three entries:

| Entry | Origin | Can sign boot images? |
|---|---|---|
| Canonical Ltd. Master CA | Shim vendor cert (compiled into shim, exposed via MokListRT) | **Yes** |
| This project's MOK (`/etc/mok/`) | User-enrolled by install script | **Yes** |
| DKMS MOK (`/var/lib/shim-signed/mok/`) | Generated by `shim-signed`/`dkms` | **No** (module-signing-only OID) |

The Canonical certificate (CN=`Canonical Ltd. Master Certificate Authority`, Owner GUID
`605dab50-e046-4300-abb6-3dd810dd8b23`) is not a user-enrolled MOK — it is shim's built-in
vendor certificate, exposed through the same MokListRT NVRAM variable that `mokutil`
enumerates. This is the key that signs Ubuntu's kernels and GRUB.

All three keys coexist without conflict. The DKMS MOK's module-signing-only OID ensures
it cannot interfere with boot image verification. This project's MOK has no such OID
restriction and is the key that shim uses to verify systemd-boot and UKIs.

**Confirmed**: a system running this project survived an Ubuntu 25.10 → 26.04 upgrade
with Nvidia DKMS drivers. The DKMS MOK was generated and enrolled during the upgrade
alongside the existing project MOK, and the system booted successfully with all three
keys enrolled.

---

## R_akmods_mok — akmods: its signing key, and what shim and the kernel make of it

**Provenance:** akmods-0.6.2-14.fc45 **[src]**; the tests **[verified 2026-12-08]** on a Fedora
45 Cloud 1.4 VM — OVMF Secure Boot, shim-x64 16.1-7, kernel 7.2.11-300.fc45 — with two keys from
`kmodgenca -a` enrolled by `virt-fw-vars --add-mok`: the stock one, and one whose template
added `extendedKeyUsage = codeSigning, 1.3.6.1.4.1.2312.16.1.2`.

- `akmods.service` pulls in `akmods-keygen@.service`, which runs `kmodgenca -a` while
  `/etc/pki/akmods/certs/public_key.der` or `private/private_key.priv` is missing. Nothing in
  akmods enrolls it; RPM Fusion's Secure Boot howto has the user `mokutil --import` it. **[src]**
- `cacert.config.in` gives the certificate `CA:FALSE`, `keyUsage = digitalSignature` and no
  `extendedKeyUsage`: RSA 4096, 10 years, no passphrase. `kmodgenca` rebuilds `cacert.config`
  from it on every run. **[src]**
- The private key is `root:akmods 0640`. `akmods` builds the kmod SRPM through
  `runuser … akmods`, and kmodtool signs inside that build: the module's build scripts run as
  a user who can read the key. **[src]**
- Shim booted `systemd-bootx64.efi` signed by the stock key. Signed by the module-only one it
  showed "Verification failed: (0x1A) Security Violation", then on a keypress a second
  dialog, then the firmware went on to the next boot entry. **[verified]**
- Both MOKs and shim's vendor certificate land in `.platform`; `.machine` stays empty. Fedora's
  kernel checks modules against `.platform`: a module signed by either key loads, and an
  unsigned one or one by a key never enrolled is rejected. **[verified]**
- To start a chosen second stage, shim takes a path from the boot entry's optional data only
  when a NUL or a space ends it (`split_load_options()`). `efibootmgr -u` writes neither, so
  the path needs a trailing space. **[src]**, **[verified]**

---

## R_uki_sort_order — UKI sort order can break when `/etc/os-release` changes between kernel installs

> **Ubuntu-sourced.** Seen at Ubuntu's LTS promotion; check what changes Fedora's `os-release` between kernel installs, a release upgrade above all.

**Provenance: [verified 2026-05-21, Ubuntu 26.04]** — observed on a machine after the LTS
promotion, root cause traced **[src]** into systemd-boot's sort order and the UKI `.osrel`
section.

systemd-boot can pick an **older** kernel as the default when two UKIs were built at
different times and `/etc/os-release` changed in between. The symptom: `uname -r` reports
a previous kernel even though a newer one is installed.

### Observed symptom

Two kernels installed (7.0.0-14 and 7.0.0-15), both UKIs present in `EFI/Linux/`, but
the system boots `-14`:

```
$ uname -r
7.0.0-14-generic

$ sudo bootctl list
         type: Boot Loader Specification Type #2 (UKI, .efi)
        title: Ubuntu 26.04 LTS (26.04 (Resolute Raccoon)) (default) (selected)
           id: df0cf129b6244ca396755593be68aff8-7.0.0-14-generic.efi
     sort-key: ubuntu
      version: 26.04 (Resolute Raccoon)
     ...

         type: Boot Loader Specification Type #2 (UKI, .efi)
        title: Ubuntu 26.04 LTS (26.04 LTS (Resolute Raccoon))
           id: df0cf129b6244ca396755593be68aff8-7.0.0-15-generic.efi
     sort-key: ubuntu
      version: 26.04 LTS (Resolute Raccoon)
     ...
```

Note the differing `version:` strings: `-14` carries `"26.04 (Resolute Raccoon)"`,
`-15` carries `"26.04 LTS (Resolute Raccoon)"`.

### Root cause

Each UKI embeds an `.osrel` PE section that is a frozen copy of `/etc/os-release`
captured at UKI build time. The UKI's `version:` shown by `bootctl list` comes from
`VERSION=` in that embedded `.osrel`, not from any live file.

In this case:
- `-14` UKI was built Apr 28 — before Ubuntu 26.04 was promoted to LTS, when
  `VERSION="26.04 (Resolute Raccoon)"`.
- `-15` UKI was built May 18 — after the LTS promotion, when
  `VERSION="26.04 LTS (Resolute Raccoon)"`.

systemd-boot orders entries (see `boot_entry_compare()` in systemd's `src/boot/boot.c`)
by:

1. `sort-key` ascending (both `ubuntu` — tie)
2. `machine-id` ascending (same — tie)
3. `version` **descending** via `strverscmp_improved`
4. filename/id descending via `strverscmp_improved`

The tie-breaker should fall through to step 4 and pick `-15` by filename. It does not,
because `strverscmp_improved` ranks `"26.04 (Resolute Raccoon)"` higher than
`"26.04 LTS (Resolute Raccoon)"` — the parenthesized release name is treated as the
sortable token, and `"Resolute"` > `"LTS"` alphabetically. Step 3 returns a non-zero
result and the comparison never reaches the filename tie-breaker.

### Fix

Rebuild all UKIs so they all carry the **current** `/etc/os-release`. Once both UKIs
have identical `version` strings, step 3 ties and step 4 selects the highest kernel
version by filename:

```bash
sudo ./rebuild-ukis
sudo bootctl list   # confirm the newest kernel now shows "(default)"
```

Confirmed: after `rebuild-ukis`, both UKIs carried `"26.04 LTS (Resolute Raccoon)"`,
`-15` became the default, and the system booted `7.0.0-15-generic`.

### When this can recur

Any change to `/etc/os-release` between two kernel installs will reproduce this:

- Distro version promotion (e.g. 26.04 → 26.04 LTS, the case observed here)
- Point-release name changes
- Downstream rebrands or VERSION_CODENAME tweaks
- Manual edits to `/etc/os-release`

The fix is always the same — run `rebuild-ukis` after the change so old UKIs catch up
with the current OS metadata.

### Why we don't pin sort order in `uki.conf`

`ukify` supports an explicit `[UKI] Version=` that would override the `os-release`
version, giving systemd-boot a stable sort key independent of distro metadata. Not
adopted: rebuilding existing UKIs after an `os-release` change is a one-liner
(`rebuild-ukis`), the trigger is rare (LTS-style metadata changes between kernel
installs), and adding configuration complexity to defend against a rare, easily
recoverable issue is not justified.

---

## R_luks_tries — LUKS passphrase retries: how many prompts `tries=` gives, and what eats them

> **Ubuntu-sourced in part.** §3 (Plymouth), §4's dracut timeouts and "Why this is a UKI
> problem" were read from Ubuntu 26.04's `plymouth` 24.004 and `dracut` 110 sources and are
> not re-read for F45's `plymouth` 26.134 and dracut. The systemd parts are checked against v262.

**Provenance**: §1, §2, §4's unit section and the multi-volume trap **[src]** — systemd tag
`v262`, `src/cryptsetup/cryptsetup.c` (`verb_attach()`'s retry loop) and
`src/shared/generator.c`; F45 ships `systemd` 262.2-1.fc45. §1's prompt count also
**[verified 2026-12-08, F45 VM]**. §3 **[unverified]** throughout — a real code path, never
observed.

**Observed** (F45 VM, `systemd` 262.2-1.fc45, `/etc/crypttab` as Anaconda wrote it: options
`discard,x-initrd.attach`, no `tries=`; Plymouth up, in text mode per `R_stub_console`): mistyping the passphrase gives
**three** prompts, then nothing more is asked. Plymouth relayed every prompt, so §3 did not
occur. Earlier, on Ubuntu 26.04 (`systemd` 259, default `tries=3`), the same test gave two
prompts — §1's off-by-one, fixed since v261.

**Retraction — "hang vs. fail" is NOT a valid discriminator.** An earlier version of this
note claimed a swallowed prompt can only *hang* while an exhausted `tries` budget *fails*,
and that an endless spinner therefore proves §3. That is wrong. When `tries` runs out the
unit fails and the boot stops making progress, but **nothing tears down the Plymouth splash**,
so the user sees an endless spinner and no message. Exhaustion and swallowing look identical
from the outside. Do not use the spinner to tell them apart — read the journal instead, or
press Esc to switch the splash to its text view.

**Where §3 stands.** The `NO_ANSWER` swallow is real code with a real silent-drop path, but it
has **not been observed**: both measurements so far (Ubuntu 26.04 laptop, F45 VM) had Plymouth
relay every prompt. One Ubuntu machine is reported to prompt only once; that is unreproduced.
§3 stays out of the user-facing README until it is reproduced — do not add it, or any
"disable Plymouth" advice derived from it, on the strength of source reading alone.

**Symptom it explains**: at boot you are asked for the LUKS passphrase, you mistype it, and
fewer prompts follow than expected — or none — before the boot stops at the dracut emergency
shell.

### 1. `tries=N` yields `N` prompts (an off-by-one before v261)

In `verb_attach()`, the loop is `for (tries = 0; arg_tries == 0 || tries < arg_tries;
tries++)`, entered with `try_discover_key = !key_file`, i.e. `true` for a passphrase volume.
`discover_key()` looks for `<volume>.key`, which does not exist, and returns 0; v262 then
clears the flag:

```c
if (try_discover_key) {
        r = discover_key(discovered_key_fn, volume, token_type, &discovered_key_data);
        if (r < 0) return r;
        if (r > 0) key_data = &discovered_key_data;
        else try_discover_key = false;
}
```

A wrong passphrase therefore falls straight to the cascade's `passwords` branch, which frees
it, and every iteration issues one prompt: `tries=3` gives three, `tries=N` gives N.

Before v261 the `else` branch was missing: the cascade blamed the nonexistent discovered key
first and kept `passwords`, so the next iteration silently re-tried the same wrong passphrase
and `tries=N` gave `N-1` prompts ([systemd#38495](https://github.com/systemd/systemd/issues/38495),
fixed by commit `7aaa2657`, [PR #42102](https://github.com/systemd/systemd/pull/42102), in
v261). Ubuntu 26.04 ships 259 with it unfixed; F45 is past it.

Per [`crypttab(5)`](https://www.freedesktop.org/software/systemd/man/latest/crypttab.html),
`tries=` defaults to 3 and **`tries=0` queries indefinitely**; `timeout=` defaults to 0,
which waits for input indefinitely.

### 2. Every configured credential eats a try before the human is asked

`tries=` is not a budget for human typing. It bounds the **whole credential fallback
cascade**, and each configured credential consumes one iteration of the same loop. The
source states the priority order outright:

```c
/* When we were able to acquire multiple keys, let's always process them in this order:
 *
 *    1. A key acquired via PKCS#11 or FIDO2 token, or TPM2 chip
 *    2. The configured or discovered key, of which both are exclusive and optional
 *    3. The empty password, in case arg_try_empty_password is set
 *    4. We enquire the user for a password
 */
```

The human is item **4** — the last resort, reached only once everything above it is gone.

Each iteration re-derives what to try from global state, so the only way to move past a
credential is to *destroy* it:

```c
static TokenType determine_token_type(void) {
        if (arg_tpm2_device || arg_tpm2_device_auto)   return TOKEN_TPM2;
        if (arg_fido2_device || arg_fido2_device_auto) return TOKEN_FIDO2;
        if (arg_pkcs11_uri || arg_pkcs11_uri_auto)     return TOKEN_PKCS11;
        return _TOKEN_TYPE_INVALID;
}
```

…which is exactly what the failure cascade at the bottom of the loop does, one item per
iteration — and every branch is a `continue`, so every branch increments `tries`:

```c
if (token_type == TOKEN_TPM2)   { arg_tpm2_device = mfree(arg_tpm2_device);
                                  arg_tpm2_device_auto = false;  continue; }
if (token_type == TOKEN_FIDO2)  { ...                            continue; }
if (token_type == TOKEN_PKCS11) { ...                            continue; }
if (try_discover_key)           { try_discover_key = false;      continue; }
if (key_file)                   { key_file = NULL;               continue; }
if (passwords)                  { passwords = strv_free_erase(passwords); continue; }
```

While any credential is still live the prompt is gated off entirely
(`if (token_type < 0 && !key_file && !key_data && !passwords)`), so the user is not asked
at all until the cascade has burned through everything above them.

Worked trace, `tries=3` with `tpm2-device=auto` in the crypttab options:

| Iter | State at top | Prompt? | Cascade at bottom |
|------|--------------|---------|-------------------|
| 0 | `TOKEN_TPM2` → gate closed; `discover_key()` → 0 clears its flag | no | TPM2 fails → `mfree` → `continue` |
| 1 | token invalid → gate open | **yes** | wrong → `passwords` freed → `continue` |
| 2 | gate open | **yes** | wrong → `passwords` freed → `continue` |
| — | `tries == 3` → exit | | `"Too many attempts to activate; giving up."` |

**Two passphrase prompts**: the general rule is `prompts = max(0, tries − credentials)`.
`key_file` (crypttab's 3rd field, when not `none`) and `try-empty-password` each burn an
iteration by the same mechanism. Before v261 the §1 off-by-one stacked on top, so one
credential left a single prompt — the cheapest explanation for a single-prompt report there.

Prompt count at `tries=3`, by number of configured credentials:

| Credentials configured | Passphrase prompts |
|------------------------|--------------------|
| 0 | 3 |
| 1 | 2 |
| 2 | 1 |
| 3 | **0** — fails without ever asking |

Two things make this worse than it first looks:

- **The burn only happens when the credential fails** — PCR mismatch, TPM cleared, wrong
  PIN, FIDO2 key not plugged in. So the fallback budget is consumed by exactly the failures
  that make you need the fallback.
- **These options only take effect if explicitly present** in `/etc/crypttab`
  (`determine_token_type()` returns invalid otherwise), and `systemd-cryptenroll` does not
  add them for you. So this applies only if you or the installer put them there — which
  makes it a fast discriminator when diagnosing: grep `/etc/crypttab` for `tpm2-device=`,
  `fido2-device=`, `pkcs11-uri=` before suspecting anything subtler.

This project does not support TPM2 unlock today (see "TPM2 unlock vs. UKI rebuilds" below),
so the credential count here should be 0 on a supported setup — but the mechanism is worth
knowing, because it is the cheapest explanation for a single-prompt failure.

### 3. Plymouth can swallow the retry prompt silently (unobserved — code path only)

The unlock runs as `systemd-cryptsetup@<volume>.service`, so stdin is not a tty.
`ask_password_auto()` (`src/shared/ask-password-api.c`) therefore skips `ask_password_tty()`
entirely and falls through to `ask_password_agent()` — the prompt can only reach the user
via a password *agent*. In a dracut initrd with the `45plymouth` module that agent is
`systemd-tty-ask-password-agent --watch --plymouth`.

`plymouthd`'s `on_ask_for_password()` (`src/main.c:563`) has this path:

```c
} else {
        /* No splash, client will have to get password */
        ply_trace ("no splash loaded, replying immediately with no password");
        ply_trigger_pull (answer, NULL);
        return;
}
```

A `NULL` answer makes `ply_boot_connection_send_answer()` reply
`PLY_BOOT_PROTOCOL_RESPONSE_TYPE_NO_ANSWER` (`\x5`). systemd's `ask_password_plymouth()`
maps that to `-ENOENT` ("No password, because UI not shown"), and
`tty-ask-password-agent.c` treats `-ENOENT` as benign:

```c
if (r < 0) {
        /* If the query went away, that's OK */
        if (IN_SET(r, -ETIME, -ENOENT))
                return 0;
```

**Nothing is written to the ask-password socket and nothing is logged.** The prompt simply
never appears.

The console agent cannot cover for it: both `systemd-ask-password-console.path` and
`.service` carry `ConditionPathExists=!/run/plymouth/pid`. `plymouthd` is still *running*
(it just is not *displaying*), so the console agent stays inhibited and there is no
fallback prompt path at all. The plymouth agent additionally needs `splash` on the kernel
command line plus `!nosplash` and `!plymouth.enable=0` — and with a UKI that command line
is whatever was signed into `/etc/kernel/cmdline`.

This is conditional, not deterministic: it bites only when the splash is down at the
moment the retry prompt is issued. Things that take it down mid-unlock: dracut's
`45plymouth/plymouth-emergency.sh`, which is literally `plymouth --hide-splash` wired in
as the `emergency` hook, and on the real-root side `plymouth-quit.service` /
`plymouth-switch-root*`. So the observable outcome ranges from "both prompts appear" to
"only the first prompt appears" depending on timing.

Worth naming precisely, because it decides who would have to fix it: this is not one
component's bug but three locally-reasonable behaviors composing badly. Plymouth honestly
reports "I cannot show a UI". systemd's agent classifies that as "the query went away,
fine" and returns *success*. The console agent, which would otherwise cover, is
condition-locked out because `plymouthd` is still *alive* — just not *drawing*. Nothing
along that chain logs anything.

No upstream issue names this `NO_ANSWER`-swallowing chain directly. The closest is
[systemd#37671](https://github.com/systemd/systemd/issues/37671) (open), which reports the
same confusing shape: a `FAILED` message emitted while the system still appears to be
waiting for input.

### 4. Once tries are exhausted, nothing ever asks again

`generator_write_cryptsetup_service_section()` in `src/shared/generator.c` emits:

```
Type=oneshot
RemainAfterExit=yes
TimeoutSec=infinity   /* the binary handles timeouts on its own */
KeyringMode=shared
```

There is deliberately **no `Restart=`**: the retry policy lives *inside* the binary, in the
`tries=` loop, so the unit does not duplicate it. A `Restart=` layered on top would
multiply out as `tries × restarts`. `tries=` is the single knob, and `tries=0` is how you
say "ask forever". Once `systemd-cryptsetup attach` exits non-zero the unit is `failed` for
the remainder of that boot.

This is systemd *honoring* a policy, not a limitation — retrying is not futile (a further
prompt would boot the machine if the right passphrase were typed), it is simply bounded by
the number the admin asked for. Which is also why the fix is a `crypttab` edit rather than a
unit drop-in.

`systemd-cryptsetup-generator` also symlinks `dev-mapper-<volume>.device` to `requires`
the service, so the failure propagates: device job fails → `sysroot.mount` fails →
`initrd-root-fs.target` fails → dracut emergency. The "emergency mode" / reached-target
text on screen is the aftermath, not the cause.

**Timeouts are not involved**, despite being the intuitive suspect. `timeout=` defaults to
0 (wait indefinitely), the service is `TimeoutSec=infinity`, the generator writes
`JobTimeoutSec=infinity` on `dev-mapper-*.device`, and dracut defaults `rd.timeout` to
`infinity` in both `70crypt/crypt-generator.sh` and `77dracut-systemd/rootfs-generator.sh`.

### Multi-volume bonus trap

`arg_ask_password_flags` defaults to `ASK_PASSWORD_ACCEPT_CACHED | ASK_PASSWORD_PUSH_CACHE`
and the unit sets `KeyringMode=shared`. A *wrong* passphrase is therefore pushed into the
kernel keyring and reused for the next volume's first attempt with no prompt
([systemd#38433](https://github.com/systemd/systemd/issues/38433); both defaults unchanged in
v262) — which burns one of the second volume's three tries before the user is asked anything,
two before v261. Workaround upstream: `KeyringMode=private` via a drop-in.

### Why this is a UKI problem specifically

`tries=` can only be set in `/etc/crypttab`. dracut has **no `rd.luks.options=`**; the only
related command-line knob is `rd.luks.timeout=` (how long to wait for input, default 0).

And `/etc/crypttab` is a host-only dracut input baked into the initrd — see "dracut
hostonly: what the initrd freezes at UKI build time" above. `70crypt/module-setup.sh`
copies the filtered file with the options field preserved verbatim
(`echo "$_mapper $_dev $_luksfile $_luksoptions"`), and that initrd is sealed inside the
**signed** UKI. **Editing `/etc/crypttab` and rebooting changes nothing**; the edit needs
`./rebuild-ukis` to take effect. Same for the `splash` / `plymouth.enable=0` route, since
`/etc/kernel/cmdline` is signed into the UKI too.

### Mitigations

1. Add `tries=0` to the options field in `/etc/crypttab` (unlimited prompts), then run
   `./rebuild-ukis`. A bounded `tries=N` also works and gives N prompts on F45. This is the
   only mitigation the README recommends; on a default F45 install nothing needs mitigating.
2. Press **Esc** at the splash to switch Plymouth to its text view. Worth knowing before
   anything else: a stopped boot behind a spinner is indistinguishable from a hung one, and
   this is how you see which it is.
3. Recovery from a system already sitting in the dracut emergency shell:
   `systemctl restart systemd-cryptsetup@luks-<uuid>.service`, or `cryptsetup open` by hand
   followed by `exit`.
4. **Only if §3 is ever reproduced**: dropping `splash` from `/etc/kernel/cmdline` (or adding
   `plymouth.enable=0`) plus `./rebuild-ukis` would move the prompt to
   `systemd-ask-password-console`, since `plymouth-start.service` is gated on the same
   cmdline conditions and the console agent is held back only by `/run/plymouth/pid`. Kept
   here as a researched option, **not** as current advice — §3 is unobserved.

---

## R_tpm2_pcr_binding — TPM2 unlock vs. UKI rebuilds: the PCR binding dilemma

**Provenance: [src]** — Ubuntu 26.04 LTS, `systemd` 259.5-0ubuntu3.4, `systemd-ukify` 259.5,
read from `src/shared/tpm2-util.h`, `src/fundamental/tpm2-pcr.h`, `src/cryptenroll/cryptenroll.c`
and the installed `ukify build --help`. Nothing here has been run against a TPM: no claim in
this section is `[verified]`, and the "Research hygiene" subsection at the end marks what is
second-hand.

**Why this is in the research file**: TPM2 auto-unlock is a natural thing to want on top of this setup,
and doing it naively is either useless or fragile. This project does **not** support it
today; see `design/ideas/tpm2-auto-unlock.md` for the design work. The user-facing statement of the
limitation is the README chapter "TPM2 and this setup".

### systemd v258 changed the default, and the naive enrollment is now unrestricted

`src/shared/tpm2-util.h` carries the change in a comment:

> Before v258 we used to bind to PCR 7 by default at various places if no explicit PCR mask
> was set. With v258 we stopped doing that (since the SecureBoot DB is as much subject to
> regular updates by tools such as fwupd as the firmware itself), but when unlocking to
> maintain compatibility when no mask is specified we still need to default to PCR 7.

So on Ubuntu 26.04's systemd 259, a bare `systemd-cryptenroll --tpm2-device=auto` with no
`--tpm2-pcrs=`, no `--tpm2-with-pin`, no `--tpm2-public-key=` and no `--tpm2-pcrlock=`
enrolls **with no state restrictions at all**. `cryptenroll.c` even has a notice for it:
*"enrolling TPM2 with an empty policy, i.e. without any state or access restrictions."*

*Unlocking* still falls back to PCR 7 when the LUKS2 JSON records no mask — `cryptsetup.c`
passes `arg_tpm2_pcr_mask == UINT32_MAX ? TPM2_PCR_MASK_DEFAULT_LEGACY : arg_tpm2_pcr_mask`,
where `TPM2_PCR_INDEX_DEFAULT_LEGACY` is `TPM2_PCR_SECURE_BOOT_POLICY` (PCR 7). That is
compatibility for pre-v258 enrollments, not a restriction on new ones.

**An unrestricted TPM2 enrollment is a direct downgrade for this project's threat model.**
The TPM hands the volume key to *whatever* boots. The Evil Maid this whole design targets
simply boots her own image — or the same system with Secure Boot off — and the TPM unseals
for her. It converts "attacker must know the passphrase" into "attacker must be able to
power the machine on".

### But binding the PCRs that actually protect you is what a rebuild breaks

The PCRs that cover the boot chain (`src/fundamental/tpm2-pcr.h`):

| PCR | Name | Measures |
|-----|------|----------|
| 4 | `TPM2_PCR_BOOT_LOADER_CODE` | the PE images the firmware/shim/systemd-boot load |
| 7 | `TPM2_PCR_SECURE_BOOT_POLICY` | Secure Boot variables and the cert used to validate |
| 11 | `TPM2_PCR_KERNEL_BOOT` | systemd-stub's measurements of the UKI's own PE sections |
| 14 | `TPM2_PCR_SHIM_POLICY` | shim's MOK state |

A rebuilt UKI is a different PE binary with different section hashes, so **PCR 4 and PCR 11
both change on every `./rebuild-ukis`**. Bind to either and the enrollment stops working the
next boot: TPM2 unlock fails, and — per "Every configured credential eats a try" above — it
also *consumes one of your `tries`* on the way down to the passphrase prompt.

That produces a genuinely nasty loop: the standard remedy for anything baked into a UKI is
"rebuild the UKIs", and that remedy is itself what invalidates a PCR-bound TPM2 enrollment.

### The way out is a signed PCR policy, not literal PCR values

Bind to a *public key* rather than to measured values, and sign the expected PCR 11 values
at UKI build time. New UKIs are then pre-authorized without re-enrolling anything:

- `cryptenroll.c` already defaults the signed-policy mask to PCR 11 — when
  `--tpm2-public-key-pcrs=` is not given it sets
  `arg_tpm2_public_key_pcr_mask = INDEX_TO_MASK(TPM2_PCR_KERNEL_BOOT)`.
- `ukify` (259.5) has the build-side half: `--pcr-private-key`, `--pcr-public-key`,
  `--pcr-certificate`, `--phases`, `--pcrpkey`, `--pcrsig`, `--pcr-banks`, `--sign-profile`,
  and `--join-pcrsig`. In `uki.conf` these appear as `PCRPKey=`, `PCRSig=`, `PCRBanks=` plus
  `[PCRSignature:NAME]` sections carrying `PCRPrivateKey=`, `PCRPublicKey=`,
  `PCRCertificate=`.

`--tpm2-pcrlock=` (pcrlock policy) is the other candidate. Either way this is real design
work — a second keypair, its storage, and integration with `uki.conf` and `rebuild-ukis` —
which is why it is an idea and not a feature. See `design/ideas/tpm2-auto-unlock.md`.

### Research hygiene: secondary coverage of PCR 7 incidents contradicts itself

When researching a "firmware/OS update broke TPM unlock" report, go to the vendor advisory
or KB — not to the blogs and forum posts covering it. PCR 7 incidents attract a lot of
downstream reporting that garbles the month, the scope, and the mechanism.

Worked example: the 2026 Windows Boot Manager episode. Microsoft's own known-issue entry is
on the **April** KBs (KB5083769 / KB5082052); parts of the secondary coverage put it in
March, and some describe April as *fixing* a March regression. The same coverage inflates a
narrowly scoped issue — it only bites machines whose BitLocker Group Policy explicitly forces
PCR 7 into the validation profile despite binding being reported "Not Possible" — into a mass
outage, and reports a one-time recovery prompt as a per-boot loop. The mechanism gets garbled
too: the update switched the *default boot manager binary* to the 2023-signed one on machines
carrying the Windows UEFI CA 2023 cert in `db`, which naturally changes PCR 7's value.
Windows did not change how it measures PCR 7.

This matters here because the misreported details are exactly the ones a design decision
would hang on — whether an incident was universal or configuration-gated, and whether it was
a one-time re-enrollment or a permanent break. See
`design/ideas/tpm2-auto-unlock/pcr7-fragility.md` for the full fact-check.

---

## R_tpm2_pin — TPM2 PIN: hardware-enforced, but the prompt's trustworthiness comes from Secure Boot

**Provenance: [src]** — Ubuntu 26.04 LTS, `systemd` 259.5-0ubuntu3.4, read from the matching
upstream sources (`v259.5`): `src/shared/tpm2-util.c`, `src/shared/cryptsetup-tpm2.c`,
`src/cryptsetup/cryptsetup.c`, `src/cryptsetup/cryptsetup-tokens/luks2-tpm2.c`,
`src/shared/ask-password-api.c`, `src/boot/stub.c`, `src/boot/measure.c`,
`src/fundamental/tpm2-pcr.h`, plus the installed `man systemd-cryptenroll` and
`/usr/lib/dracut/modules.d/73tpm2-tss/module-setup.sh`. **[docs]** where a man page is quoted;
no claim here has been run against a TPM.

**Why this is in the research file**: this project does not use the TPM today, but "add TPM2 unlock with a
PIN" is the obvious next step and every question it raises is answered in code rather than in
documentation. Design implications live in `design/ideas/tpm2-auto-unlock.md`.

### The PIN is a TPM authValue, and wrong guesses cost real dictionary-attack tries

`systemd-cryptenroll --tpm2-with-pin=yes` does not check the PIN in userspace. The PIN is
salted (PBKDF2-HMAC-SHA256, salt stored in the LUKS2 token), base64-encoded, and installed as
the **authValue of the sealed object**, with `PolicyAuthValue` in the policy. The decisive
line is in `tpm2-util.c`:

```c
/* If protected by PIN, a user-selected low-entropy password, enable DA protection.
   Without a PIN, the key's left protected only by a PCR policy, which does not benefit
   from DA protection. */
hmac_attributes |= pin ? 0 : TPMA_OBJECT_NODA;
```

With a PIN, `TPMA_OBJECT_NODA` is deliberately **not** set, so each wrong guess increments the
TPM's `failedTries`. The blob is sealed under the SRK with `fixedTPM|fixedParent`, so it cannot
be tested off-chip: guessing requires the physical TPM, at a rate the TPM throttles. That is
what makes a short PIN defensible where a short LUKS passphrase would not be.

The lockout itself is a **global TPM property that systemd does not manage**, as the man page
says outright: *"systemd-cryptenroll does not control or configure the lockout mechanism."*
Read the machine's own numbers with `tpm2_getcap properties-variable` (`maxAuthFail`,
`recoveryTime`); they are vendor-set and vary widely.

### "Three wrong PINs" is not a thing — and the retry count depends on which path runs

There are two independent layers, and neither uses three.

**systemd layer.** Two implementations exist, selected by whether libcryptsetup's token plugin
is available:

| Path | Condition | Behaviour on wrong PIN |
|------|-----------|------------------------|
| Plugin (`crypt_activate_by_token_pin_ask_password`, `cryptsetup.c`) | `libcryptsetup-token-systemd-tpm2.so` present — **dracut's `73tpm2-tss` module ships it into the initrd**, so this is what actually runs here | `for (;;)` — **unbounded**. The plugin returns `-ENOANO` ("cryptsetup docs say we should return ENOANO on bad PIN") and the caller simply re-prompts, forever |
| In-tree (`acquire_tpm2_key`, `cryptsetup-tpm2.c`) | plugin missing or libcryptsetup plugin support disabled | `for (int i = 5;; i--)` — exactly **five** attempts, then `-EACCES` → *"TPM2 PIN unlock failed, falling back to traditional unlocking."* |

So on this platform the human is never counted out by systemd; they are counted out by the
TPM.

**TPM layer.** Once `failedTries` reaches `maxAuthFail`, the TPM returns `TPM2_RC_LOCKOUT`,
which systemd maps to `-ENOLCK` → *"TPM is in dictionary attack lock-out mode."* → fallback to
the passphrase. Recovery is not data loss: wait out `recoveryTime` (the TPM self-heals a try
at a time) or run `tpm2_dictionarylockout --clear-lockout` with the lockout-hierarchy auth
(usually empty on Linux). The passphrase keyslot works throughout.

### Every TPM2 failure falls back to the passphrase, by explicit design

A TPM that refuses to unseal does **not** stop the boot. Each of the three TPM2 error paths in
`attach_luks_or_plain_or_bitlk_by_tpm2()` ends the same way:

```c
log_notice_errno(r, "TPM2 operation failed, falling back to traditional unlocking: %m");
return -EAGAIN; /* Mangle error code: let's make any form of TPM2 failure non-fatal. */
```

That covers PCR mismatch after a UKI rebuild (*"TPM policy does not match current system
state. Either system has been tempered with or policy out-of-date"*), dictionary lockout, a
cleared or swapped TPM (`-EREMOTE`, *"Key enrolled in superblock most likely does not belong
to this TPM"*), no TPM present, and no matching token in the header.

There are exactly three ways to turn a TPM2 enrollment into an unbootable machine, and all
three are self-inflicted:

1. **No passphrase keyslot left** — `systemd-cryptenroll --wipe-slot=password` after enrolling
   the TPM. A policy mismatch then yields *"No passphrase or recovery key registered."*
2. **`tries=` starvation** — the failed TPM attempt consumes one iteration of the same loop the
   human types into (see "Every configured credential eats a try" above). `tries=0` is
   effectively mandatory once a TPM2 token is configured.
3. **`headless`** — disables PIN querying (`-ENOPKG`, *"Use the '$PIN' environment variable"*).
   It still falls back, but the interactive PIN is gone.

### The empty-PIN escape hatch

An empty answer at the PIN prompt returns `-ECANCELED` — `ask-password-api.c` does this on both
the TTY path (*"Password query was cancelled."*) and the Plymouth path (*"Received an empty
password."*). That propagates out as a non-`EOPNOTSUPP`/non-`EAGAIN` error and drops straight
through to the passphrase prompt **without touching the TPM**, so a user who has forgotten the
PIN never has to walk themselves into a dictionary-attack lockout. It costs one `tries=`
iteration like any other failed credential. Code-path only — not yet confirmed on hardware.

### The PIN can be supplied non-interactively — and on this platform that always means the ESP

`ask_password_auto()` resolves a passphrase in priority order, and the *first* source it tries
is a **credential**: `systemd-cryptsetup` passes `.credential = "cryptsetup.tpm2-pin"`, and
`ask_password_credential()` reads it via `read_credential()` (i.e.
`$CREDENTIALS_DIRECTORY/cryptsetup.tpm2-pin`) before any prompt is drawn. The plugin path
additionally honours a `$PIN` environment variable (`acquire_pins_from_env_variable()`), which
is what the `headless` option's *"PIN querying disabled via 'headless' option. Use the '$PIN'
environment variable."* message points at.

The catch is *where such a file can live*. In the initrd, before the root volume is unlocked,
the only writable-by-the-admin storage is the **unencrypted ESP**. systemd-stub picks up
sidecar credentials from exactly two places (`stub.c`, `generate_sidecar_initrds()`) — `*.cred`
next to the UKI, and `\loader\credentials\*.cred` — packs them into a synthetic initrd, and
measures them into `TPM2_PCR_KERNEL_CONFIG` (PCR 12):

```c
if (pack_cpio(loaded_image, /* dropin_dir= */ NULL, u".cred", /* exclude_suffix= */ NULL,
              ".extra/credentials", /* dir_mode= */ 0500, /* access_mode= */ 0400,
              /* tpm_pcr= */ TPM2_PCR_KERNEL_CONFIG, u"Credentials initrd", ...
```

So a PIN stored as a credential is plaintext on the ESP, readable by anyone holding the
machine — which collapses PIN + PCR 11 back into an enrollment that unseals for anything that
boots. Encrypting the credential to the TPM (`systemd-creds encrypt --with-key=tpm2`) is
circular: the TPM would have to unseal the PIN that guards the TPM unseal.

Corollary for the boot flow itself: the PIN is consumed **only** by `systemd-cryptsetup` in
the initrd. Nothing in the `dpkg` → `kernel-install` → `ukify` → `sbsign` upgrade path opens a
LUKS volume, so package upgrades never prompt for it. What *would* block an unattended
`apt dist-upgrade` is a passphrase-protected PCR signing key, since `kernel-install` runs
non-interactively — which is why that key has to be stored the way `/etc/mok/MOK.key` already
is.

### systemd-stub honours an external kernel cmdline only when Secure Boot is off — and measures it into PCR 12, not PCR 11

This is the load-bearing fact for any PCR-11-based policy. `src/boot/stub.c`:

```c
/* We'll suppress the custom cmdline if we are in Secure Boot mode, and if either there is
 * already a cmdline baked into the UKI or we are in confidential VM mode. */
if (!isempty(*cmdline)) {
        if (secure_boot_enabled() && (PE_SECTION_VECTOR_IS_SET(sections + UNIFIED_SECTION_CMDLINE) || is_confidential_vm()))
                *cmdline = mfree(*cmdline);        /* Drop the custom cmdline */
        else
                (void) tpm_log_load_options(*cmdline, &m);
}
```

`tpm_log_load_options()` (`measure.c`) extends `TPM2_PCR_KERNEL_CONFIG`, and
`tpm2-pcr.h` pins the numbering: `TPM2_PCR_KERNEL_BOOT = 11`, `TPM2_PCR_KERNEL_CONFIG = 12`.
The UKI's own PE sections — including the baked-in `.cmdline` — go to PCR 11 via
`measure_sections()`.

Consequences:

- With Secure Boot **on** and a UKI that carries `.cmdline` (which every UKI this project
  builds does), an externally supplied command line is silently discarded. Good.
- With Secure Boot **off**, the *genuine, unmodified, MOK-signed* UKI will accept
  `init=/bin/sh` appended by the boot manager, and **PCR 11 is unchanged** because the
  injection is measured into PCR 12. A PCR-11-only TPM2 policy unseals normally. Without a
  PIN that is a complete bypass of disk encryption with no tampering required; with a PIN the
  attacker must phish it first.
- PCR 11 does not measure Secure Boot state at all — that is PCR 7, which the signed-policy
  design deliberately avoids. **A PCR-11 policy is therefore blind to Secure Boot being turned
  off**, which is why any future TPM2 support must gate itself on Secure Boot being enabled
  rather than assume it.
- Other things that extend PCR 12 and nothing else: `.cmdline`/dtb/ucode **addons** loaded from
  the ESP, a non-default UKI **profile**, and the SMBIOS OEM string
  `io.systemd.stub.kernel-cmdline-extra=` — the last of which is **not** gated on Secure Boot
  (only on confidential-VM mode), and whose own comment notes it is *"controlled by the host
  admin"*. On a clean boot of this project's setup nothing extends PCR 12, which makes binding
  PCR 12 to its unextended value a cheap extra check. See `design/ideas/tpm2-auto-unlock.md`.

---

## R_tpm2_foreign_uki — What a TPM2 keyslot does on a UKI it was not enrolled against

**Provenance: [src]** — Ubuntu 26.04 LTS, `systemd` 259.5-0ubuntu3.4, read from upstream
`v259.5` `src/shared/tpm2-util.c`, `src/shared/tpm2-util.h`,
`src/cryptsetup/cryptsetup-tokens/luks2-tpm2.c`, `src/fundamental/uki.h`, `src/boot/stub.c`.
Not run against a TPM: no claim in this section is `[verified]`.

**Why this is in the research file**: the intuitive model — "the TPM keyslot doesn't apply to this UKI, so
it asks for the password" — is wrong in two ways that matter, and one of them decides whether
a prompt shape can be treated as tamper-evidence. Design consequences are in
`design/ideas/tpm2-auto-unlock.md`.

### The keyslot is in the LUKS2 header, not in the UKI — it is always tried

There is no "PIN keyslot". There is **one TPM2 keyslot whose policy is `(PCR policy ∧ PIN)`**,
and a **separate** passphrase keyslot. The TPM2 token lives in the LUKS2 header on disk, so it
is found and attempted under *any* UKI. On a non-enrolled UKI it does not become inapplicable —
it **fails**, on the PCR half of its policy, and `cryptsetup.c` mangles that to `-EAGAIN` so
the passphrase keyslot is used instead.

### The PIN is consumed before the PCR policy is evaluated

The order inside `tpm2_unseal()` is fixed:

```c
r = tpm2_set_auth(c, hmac_key, pin);                    /* PIN goes in here */
r = tpm2_make_policy_session(c, primary_handle, encryption_session, &policy_session);
        /* "Will return EILSEQ on auth failure (i.e. bad PIN)" */
r = tpm2_build_sealing_policy(c, policy_session, hash_pcr_mask, ...);   /* PCRs only now */
/* "If we know the policy hash to expect, and it doesn't match, we can shortcut things
 * here, and not wait until the TPM2 tells us to go away." */
        → -EPERM "Current policy digest does not match stored policy digest"
rc = sym_Esys_Unseal(...);
```

So a PCR mismatch is discovered **after** the PIN has been supplied. In the in-tree path
(`cryptsetup-tpm2.c`) `get_pin()` runs before `tpm2_unseal()` unconditionally, so a
non-enrolled UKI yields *PIN prompt → failure → passphrase prompt*. In the plugin path the
first probe passes `pin=NULL`, so whether a PIN prompt appears first depends on whether the TPM
reports the missing authValue at session-bind time or only at unseal; the code permits both
readings. **Untested on hardware.**

Security corollary: **a PIN prompt is not evidence that the enrolled UKI is running** — it
appears in the ordinary non-adversarial mismatch case too, and an attacker's UKI can render an
identical one.

### `-ENOANO` is both "bad PCR" and "wrong PIN", and the plugin passes it through unchanged

```c
/* tpm2_unseal() returns a bunch of different errors for various flavours of PCR issues */
#define ERRNO_IS_NEG_TPM2_UNSEAL_BAD_PCR(r) IN_SET(r, -EREMCHG, -ENOANO, -EUCLEAN, -EPERM)
```

`luks2-tpm2.c` maps a genuine bad PIN (`-EILSEQ`) to `-ENOANO` deliberately — *"cryptsetup docs
say we should return ENOANO on bad PIN"* — but its bad-PCR branch returns `r` **unchanged**. So
a policy failure that surfaces as `-ENOANO` is indistinguishable from a wrong PIN to
libcryptsetup, whose unbounded loop then re-prompts for a PIN that can never work, with **no
passphrase fallback** (the loop exits only on a non-`ENOANO` error). The escape is the
empty-PIN cancel.

`-ENOANO` originates in `tpm2_policy_or()` (*"None of the PolicyOR branches matched the current
policy state"*), i.e. the `--tpm2-pcrlock=` paths. A plain signed-PCR-11 or literal-PCR
mismatch shortcuts to `-EPERM` before that, so this appears to be a pcrlock-specific hazard —
**verify before choosing pcrlock over the signed-key approach.**

### Signed PCR and literal PCR compose; signed PCR and pcrlock do not

`tpm2_build_sealing_policy()` handles `pubkey_pcr_mask` (signed) and `hash_pcr_mask` (literal)
in two independent blocks, so one enrollment can carry e.g. signed PCR 11 + literal PCR 12.
The one rejected combination is explicit: *"Policies with both signed PCR and pcrlock are
currently not supported."* (`-EOPNOTSUPP`).

### The UKI carries its own signature, and it is excluded from the measurement

systemd-stub unpacks two sections into the initrd (`stub.c`): `.pcrsig` →
`/.extra/tpm2-pcr-signature.json` and `.pcrpkey` → `/.extra/tpm2-pcr-public-key.pem`, which is
how a UKI ships its own pre-authorized policy. `uki.h` excludes `.pcrsig` from PCR 11:

```c
/* Don't include the PCR signature in the PCR measurements, since they sign the expected result
 * of the measurement, and hence shouldn't be input to it. */
return section >= 0 && section < _UNIFIED_SECTION_MAX && section != UNIFIED_SECTION_PCRSIG;
```

Note `.pcrpkey` is *not* excluded, so embedding the public key does change PCR 11 — constant
across rebuilds, but it means enabling the feature changes the measurement for every UKI.

---

## R_container_masked_paths — podman and Docker mask `/sys/firmware` in every container

- podman mounts an empty, read-only tmpfs over `/sys/firmware` in every container — one of its
  masked paths — so no container reads host firmware data. **[verified 2026-12-08, rootless
  podman 6.2.1 on Fedora 45: `mount` inside `ubuntu:26.04`]**
- A bind mount at `/sys/firmware/efi` does not survive: the container's mount table shows a
  tmpfs there and the bound directory is not visible. **[verified 2026-12-08, same]**
- Docker does the same, and a `-v` mount there does not survive either. **[verified, date and
  Docker version not recorded]**
- `--privileged` lifts the mask; podman's `--security-opt unmask=<path>` and Docker's
  `--security-opt systempaths=unconfined` are documented to lift it without full privilege; not
  tried here. **[docs]**

---

## R_prior_art — Other projects: a signed initrd under Secure Boot on Fedora

**Provenance: [docs]** — a web search and each project's README, 2026-12-07.

- None combines MOK only, no firmware key changes, repair after package updates and a read-only
  health check on Fedora.
- [doug445/uki-secureboot-tooling](https://github.com/doug445/uki-secureboot-tooling): Mint,
  Fedora and Arch; systemd-boot and UKIs kept in sync across kernel and DKMS updates, signed
  with an `sbctl` key enrolled in firmware `db`; 0 stars.
- [jellyterra/fedora-secureboot](https://github.com/jellyterra/fedora-secureboot): its own
  PK/KEK/db through `efi-updatevar`, a dracut UKI started straight from firmware, no
  systemd-boot, no update hooks; 4 commits.
- [sashisashi569/fedora-bootc-noctalia-sealed-image](https://github.com/sashisashi569/fedora-bootc-noctalia-sealed-image):
  the same shim → systemd-boot at `grubx64.efi` → MOK-signed UKI chain, for bootc images.
- Guides taking the same approach, useful as cross-checks:
  [Ortham, "Replicating Bitlocker on Fedora 40"](https://blog.ortham.net/posts/2024-05-13-secure-boot-linux/)
  and [natterangell's gist](https://gist.github.com/natterangell/7b77d56c486eda45062d5dbf35a2f53b).
