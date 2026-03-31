# Notes

Research findings, verified behaviors, and edge-case observations that informed design
decisions but don't belong in DECISIONS.md's decision-record format or in the user-facing
README.

---

## mokutil: key states and useful commands

`mokutil` manages the MOK (Machine Owner Key) list stored in UEFI NVRAM, via shim's
MokManager interface. Relevant commands and their semantics:

- **`mokutil --import <der>`** — queues a key for enrollment. Prompts for a one-time
  password. The key is not yet enrolled; it is placed in a pending list in NVRAM. On the
  next boot, shim detects the pending list and launches MokManager, which asks for the
  one-time password before committing the key to the enrolled MOK list.

- **`mokutil --test-key <der>`** — exits 0 if the key is currently enrolled in the MOK
  list, non-zero otherwise. Does not indicate pending state.

- **`mokutil --list-new`** — lists keys that are queued for enrollment (pending reboot
  into MokManager). Returns empty output (exit 0) if nothing is pending.

- **`mokutil --list-enrolled`** — lists all currently enrolled MOK keys.

**Key lifecycle states** relevant to the install script:

| State | `--test-key` | `--list-new` |
|---|---|---|
| Not yet generated | — | empty |
| Generated, enrollment pending | non-zero | non-empty |
| Enrolled | 0 | empty |
| Generated, not enrolled, not pending | non-zero | empty |

The last state occurs when MokManager was dismissed or skipped during reboot. The correct
recovery is to re-run `mokutil --import` (a new one-time password will be set).

---

## crashkernel= and kdump-tools decoupling

**Finding**: `crashkernel=` in `/proc/cmdline` is injected by the `kdump-tools` package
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

## dracut vs initramfs-tools coexistence on Ubuntu 25.10

**Finding**: `apt install dracut` (the full package) removes `initramfs-tools`. They cannot
fully coexist via the full `dracut` package; coexistence is only possible via `dracut-core`,
which is not what this project installs.

**Upgrade behavior**:
- Fresh Ubuntu 25.10 installs already ship dracut as the default — no manual step needed.
- Systems upgraded from older Ubuntu releases keep `initramfs-tools` by default. There is no
  automatic migration; users must manually install dracut, which removes `initramfs-tools`
  and immediately rebuilds the initrd.
- `initramfs-tools` remains supported (in `universe`) until Ubuntu 26.10.

**Why this step is a manual prerequisite**: installing dracut replaces the initrd generator
and requires a reboot to verify the system still boots correctly with the new initrd. This
is a potentially disruptive, one-way migration that the `install` script should not perform
unattended. The user must complete it and confirm a successful boot before running the script.

---

## UKI size and ESP space

**Finding**: a UKI bundles the kernel image + initramfs + cmdline into a single PE binary.
Typical sizes range from **50–150 MB**, with the initramfs as the dominant contributor.
Ubuntu's default ESP is **1 GB**, so a handful of UKIs coexist comfortably.

Two copies of the active UKI live on the ESP at all times: one in `EFI/Linux/` (placed by
`kernel-install`) and one at `EFI/ubuntu/grubx64.efi` (copied by the post-install hook).
At ~100 MB each, this is not a concern on a 1 GB ESP.

**Stale UKI accumulation**: `kernel-install remove` includes a `90-uki-copy.install`
plugin that is supposed to remove the corresponding `.efi` from `EFI/Linux/` when a kernel
is uninstalled. In practice, stale files have been observed to accumulate on Fedora/RHEL
systems (Red Hat KB article, Fedora discussion). Whether Ubuntu 25.10's implementation is
reliable is not yet verified.

If old UKIs are not cleaned up, each uninstalled kernel leaves a ~100 MB orphan on the
ESP. With a 1 GB ESP and Ubuntu's typical retention of 2–3 kernel versions, this is
manageable but worth monitoring. `bootctl cleanup` can remove orphaned entries.

**Action needed**: verify cleanup behavior on Ubuntu 25.10 and document accordingly in
README if manual cleanup is required.

---

## systemd-boot as the dpkg/kernel-install bridge

**Finding** (2026-03-30, Ubuntu 25.10): `kernel-install` has two separate plugin systems
that serve different purposes:

- `/etc/kernel/install.d/*.install` — run by `kernel-install add/remove` directly
- `/etc/kernel/postinst.d/` — run by dpkg via `run-parts` when a kernel *package* is
  installed (invoked from the kernel package's postinst trigger script)

These are entirely separate. `kernel-install` does not read `postinst.d/`; dpkg does not
read `install.d/`.

`systemd-boot` is the package that bridges the two on systemd-based systems. It ships
`/etc/kernel/postinst.d/zz-systemd-boot` (calling `kernel-install add "$1" "$2"`) and
`/etc/kernel/postrm.d/zz-systemd-boot` (calling `kernel-install remove "$1"`):

```sh
# postinst.d/zz-systemd-boot
kernel-install add "$1" "$2"

# postrm.d/zz-systemd-boot
kernel-install remove "$1"
```

Both are gated on `bootctl is-installed --quiet`, which returns true only when
systemd-boot is installed to the ESP. On this project's setup (shim → UKI, no
systemd-boot on the ESP), both hooks exit early and `kernel-install` is never invoked by
apt for either installs or removals.

**Replacing systemd-boot's role**: this project installs its own
`/etc/kernel/postinst.d/50-uki-build` (calling `kernel-install add "$1" "$2"`) and
`/etc/kernel/postrm.d/50-uki-remove` (calling `kernel-install remove "$1"`),
both unconditional, without requiring systemd-boot to be present or installed to the ESP.
These are the minimal, self-contained equivalents of what the two `zz-systemd-boot` hooks
do in a systemd-boot setup.

**Package survey** (2026-03-30, Ubuntu 25.10): no other installed package ships a
`postinst.d` hook that calls `kernel-install`. The dracut package's
`/etc/kernel/postinst.d/dracut` calls `dracut` directly to build a traditional
`initrd.img-<version>`, bypassing `kernel-install` entirely. With our `50-uki-build`
hook in place, dracut runs twice on kernel install: once via `postinst.d/dracut` (builds
an unused traditional initrd) and once via kernel-install's `50-dracut.install` (builds
the initrd for the UKI). This is redundant but harmless.

---

## systemd-stub: not a standalone package

**Finding**: there is no `systemd-stub` package on Ubuntu 25.10. The EFI stub binary
(`linuxx64.efi.stub`) is shipped by `systemd-boot-efi`. It is pulled in automatically as
a Recommends dependency of `systemd-ukify`, so installing `systemd-ukify` is sufficient.

---

## shim's grubx64.efi hardcoding

**Finding**: `grubx64.efi` is the compile-time default in shim's `Make.defaults`
(`DEFAULT_LOADER=\\grub$(ARCH_SUFFIX).efi`). Ubuntu's shim package is compiled with this
default and has shipped it unchanged for years.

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

## Code snippets

### dpkg/kernel-install bridge hooks

`/etc/kernel/postinst.d/50-uki-build` — invoked by dpkg on kernel package install:

```bash
#!/bin/bash
# /etc/kernel/postinst.d/50-uki-build
set -euo pipefail
kernel-install add "$1" "$2"
```

`/etc/kernel/postrm.d/50-uki-remove` — invoked by dpkg on kernel package removal:

```bash
#!/bin/bash
# /etc/kernel/postrm.d/50-uki-remove
set -euo pipefail
kernel-install remove "$1"
```

### zz-update-grubx64-efi.install

`/etc/kernel/install.d/zz-update-grubx64-efi.install` — kernel-install plugin that
copies the highest-versioned UKI from `EFI/Linux/` to `grubx64.efi`. Also used as the
APT post-invoke hook to restore `grubx64.efi` after GRUB package updates.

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

---

## ESP not mounted during apt (chroot, live recovery)

**Finding**: the APT post-invoke hook (`zz-update-grubx64-efi`) has no `|| true`. If the
ESP is not mounted when apt runs (e.g. inside a chroot or live recovery session), the hook
fails and apt aborts.

**Decision**: this is correct behavior. A silent skip would leave `grubx64.efi` as the GRUB
binary with no indication — resulting in an unbootable system on next reboot. Aborting apt
loudly is the safer failure mode. The user is responsible for ensuring the ESP is mounted
before running apt in a recovery context.

This is consistent with the fail-fast general principle in DECISIONS.md.
