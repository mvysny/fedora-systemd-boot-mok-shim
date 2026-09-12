# Solution — the `verify` script

The spec for the second deliverable: a `verify` script that checks whether all pieces of the
secure boot setup are in place and correctly configured. If it prints all green, the OS should
boot. Run as root. **This file is the authority: when it and `verify` disagree, the script is
wrong.**

Same split as `solution.md`, which specs `install`: this file owns the output contract and the
checks in order, never *why* (`decisions.md` — cite `D_`) or *what upstream does*
(`research.md`). If the two spec files ever contradict each other on a path or a behaviour,
that is a bug in the specs — stop and ask the owner rather than resolving it in a script.

## Output format

Flat list, one line per check group. Unicode status indicators:

- `✅` — PASS: group summary of what's good
- `⚠️` — WARN: works but suboptimal; inline description of the issue
- `❌` — FAIL: will break boot; inline description of the problem

A group that fully passes prints one line. A group with problems explodes into
one line per problem (pass items within that group still collapse into one line).

Header and footer:

```
Verify: Ubuntu Secure Boot with systemd-boot + MOK-signed UKIs
═══════════════════════════════════════════════════════════════
... checks ...
═══════════════════════════════════════════════════════════════
N passed, N warnings, N failures
```

Footer variations:
- All green: `11 passed`
- Warnings only: `10 passed, 1 warning`
- Any failures: `N passed, N warnings, N failures — re-run the install script to fix`

No manual fix commands in the output — the install script handles everything.
Only show user-actionable instructions for things the install script cannot fix
(e.g., enabling Secure Boot in firmware settings).

## Prerequisites

The script requires root (`EUID == 0`) and exits immediately if not.

## Cascading failures

All checks run unconditionally, even if earlier checks fail. Cascading failures
(e.g., MOK missing → all signatures fail) are expected and useful — they
communicate the blast radius of a foundational problem.

## UKI discovery

UKIs are discovered via `bootctl list --json=short`, filtered to `type == "type2"`
entries. The `path` field gives the full filesystem path to each UKI. JSON is
parsed with a Python one-liner (always available on Ubuntu, no extra packages).

If `bootctl list` fails (package missing, ESP not mounted), all checks that
depend on UKI file paths fail.

## Checks

### 1. MOK key material — FAIL/WARN

Check `/etc/mok/` directory and its contents:

- Directory exists
- `MOK.key` exists
- `MOK.pem` exists
- `MOK.der` exists
- Key and certificate match (compare modulus of `.key` and `.pem`)

Missing files or mismatched key/cert: FAIL — without the key material, nothing
can be signed.

Permission/ownership checks (dir `0700`, key/pem `0600`, der `0644`, all
`root:root`): WARN if wrong — signing still works but the system is less secure.

Pass line: `✅ MOK key material (/etc/mok/ — key, cert, permissions)`

### 2. MOK enrollment — FAIL

- MOK SHA1 fingerprint appears in `mokutil --list-enrolled`
- `mokutil --list-new` is empty (no pending enrollment)

If not enrolled: FAIL. If enrollment is pending: FAIL (the MOK isn't active yet,
shim won't verify MOK-signed binaries).

Pass line: `✅ MOK enrolled in firmware, no pending requests`

### 3. Configuration files — FAIL

- `/etc/kernel/install.conf` and `/etc/kernel/uki.conf` exist and are byte-identical
  to `root/etc/kernel/install.conf` and `root/etc/kernel/uki.conf` in the repo checkout
  the script runs from — the same tree `install` copies them from. A missing tree is
  itself a FAIL (the script is being run outside a complete checkout); a differing file
  is reported with a hint to re-run `install`.
- `/etc/kernel/cmdline` exists and is non-empty. It is per-machine policy and is *not*
  compared against anything.

Any failure here is FAIL — new kernel installs will produce unsigned or
incorrectly built UKIs.

Pass line: `✅ Configuration files (install.conf, uki.conf, cmdline)`

### 4. Required packages and binaries — FAIL

Packages installed (via `dpkg -s`):
- `systemd-ukify`
- `sbsigntool`
- `systemd-boot-efi`
- `systemd-boot`
- `dracut`

Key files exist:
- `/usr/lib/systemd/boot/efi/linuxx64.efi.stub` (EFI stub)
- `60-ukify.install` kernel-install plugin
- `zz-systemd-boot` bridge hook from the `systemd-boot` package. The path depends on
  the Ubuntu release: `/usr/share/kernel/postinst.d/zz-systemd-boot` on 26.04+.
  The legacy path `/etc/kernel/postinst.d/zz-systemd-boot` is also accepted.
  Without this hook, `kernel-install` is never invoked on kernel package installs and
  new kernels never get a UKI.

The bridge hook is also checked to be *armed*, not merely present: its body is gated
on `bootctl is-installed --quiet` (see the hook body in research.md), and when that gate
fails the hook exits 0 without building anything. A silent success is indistinguishable
from a real one in the dpkg log, so the gate is tested directly rather than inferred.
This overlaps check 7's `EFI/systemd/systemd-bootx64.efi` test, deliberately: check 7
tests a file, this tests the exact predicate the hook evaluates.

Any failure here is FAIL — the UKI build pipeline is broken.

Pass line: `✅ Required packages and binaries`

### 5. ESP mount — FAIL/WARN

- `bootctl --print-esp-path` succeeds → ESP path detected
- ESP is mounted (via `findmnt`)

These are FAIL — without a mounted ESP, nothing works.

- Mount options include `umask=0077` → WARN if missing (works but
  world-readable)

Pass line: `✅ ESP mounted at /boot/efi with umask=0077`

### 6. ESP free space — WARN

- Less than 200 MB free on the ESP partition

WARN if low — the next kernel install may fail mid-build.

Pass line: `✅ ESP has N MB free`

### 7. ESP layout — FAIL

Required files exist on the ESP:
- `EFI/ubuntu/shimx64.efi`
- `EFI/ubuntu/grubx64.efi`
- `EFI/systemd/systemd-bootx64.efi`
- `EFI/BOOT/BOOTX64.EFI`
- At least one UKI discovered by `bootctl list`
- `/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed` exists

Any missing file is FAIL.

Pass line: `✅ ESP layout (shimx64.efi, grubx64.efi, systemd-boot, N UKIs)`

### 8. grubx64.efi identity — FAIL

Check that `EFI/ubuntu/grubx64.efi` contains the string `systemd-boot`
(binary grep). FAIL if not — shim will launch GRUB instead of systemd-boot,
which cannot boot UKIs.

Pass line: `✅ grubx64.efi is systemd-boot (not GRUB)`

### 9. Signatures — FAIL

Verify MOK signature (via `sbverify --cert MOK.pem`) on:
- `EFI/ubuntu/grubx64.efi` — FAIL if invalid
- `EFI/systemd/systemd-bootx64.efi` — FAIL if invalid
- `EFI/BOOT/BOOTX64.EFI` — **WARN** if invalid/missing (non-fatal)
- Every UKI discovered by `bootctl list` — FAIL if invalid

An invalid signature on a FAIL-level binary means Secure Boot will reject it on the
boot path that uses it. `EFI/BOOT/BOOTX64.EFI` is only the removable-media fallback,
reached exclusively when firmware NVRAM is reset — the normal path (shim →
`grubx64.efi`) never touches it — so a bad/missing signature there is a WARN, not a
FAIL, and the warn line explains this. (It also cannot be self-healed by
`systemd-boot-update.service`: `bootctl update` is version-gated and skips a
same-version file — only the install/APT-hook `cp` refreshes it.)

If all pass, show one line. If some fail, show one FAIL line per bad file and
one PASS line for the remaining good files (collapsed).

Pass line: `✅ All signatures valid (grubx64.efi, systemd-boot, N UKIs)`

### 10. Consistency — WARN

Compare binary contents:
- `EFI/ubuntu/grubx64.efi` vs `/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed`
- `EFI/systemd/systemd-bootx64.efi` vs `.efi.signed`

(`EFI/BOOT/BOOTX64.EFI` is deliberately not consistency-checked — its signature is
already covered, non-fatally, in the Signatures check.)

Mismatches are WARN — the binary is still signed and functional, just an older
version. This should not happen if the install script is working correctly;
a mismatch may indicate a bug in the install script.

Pass line: `✅ All systemd-boot copies match systemd-bootx64.efi.signed`

### 11. UKI ↔ kernel correspondence — FAIL/WARN

Compare the UKIs discovered by `bootctl list` against the kernels installed in
`/boot/vmlinuz-<version>`. Kernel versions come from the UKI filenames
(`<token>-<kernel-version>.efi`) and from the `vmlinuz-` prefix respectively;
`sort -V` orders them.

- No UKI matches the running kernel (`uname -r`) → FAIL (the running system
  cannot be rebooted)
- The **newest** installed kernel has no UKI → FAIL
- An older installed kernel has no UKI → WARN (that kernel is unbootable, but
  the newest one still boots)
- A UKI exists whose kernel is not installed → WARN (orphaned UKI — e.g. the
  6.17 HWE `postrm` gap in research.md; it wastes ESP space and can outrank a live
  entry in the sort order)

If `/boot` holds no `vmlinuz-*` at all, the installed-kernel comparisons are
skipped; the running-kernel check still applies.

**Why the newest-kernel check must exist.** This is the silent-degradation case:
apt installs a kernel, `/boot/vmlinuz` and `/boot/initrd.img` are repointed and
`grub.cfg` is regenerated, but the dpkg → `kernel-install` bridge produces no UKI —
so the machine keeps booting the older kernel indefinitely while every other
indicator looks healthy. No other check catches it. The running-kernel test above is
self-fulfilling (a kernel with no UKI can never *be* the running kernel, since the
UKI is the only boot artifact), and check 15 compares UKIs only against other UKIs,
which is vacuously true when a single UKI is present.

**Fix commands are shown here**, a deliberate exception to the "no fix commands"
rule and the same exception check 15 takes. Re-running the install script *does*
repair a missing UKI (solution.md step 11 rebuilds them unconditionally), so the
footer's blanket "re-run the install script" would not be wrong — but
`sudo ./rebuild-ukis` is named explicitly because it is the narrower, faster fix
for exactly this, and it does not walk the user back through package installs and
the cmdline prompt.

Historical note worth keeping: before step 11 existed, re-running `install` did
*not* repair this — it built UKIs only as a side effect of
`apt install systemd-boot` (step 6), whose postinst runs `kernel-install add` for
every installed kernel on **first install only**, making the whole re-run a no-op
on a system that already had the package.

Pass line: `✅ UKI for running kernel X.Y.Z found, N UKIs for N installed kernels`
Pass line (no `/boot/vmlinuz-*`): `✅ UKI for running kernel X.Y.Z found, N UKIs total`
Fail line: `❌ UKI ↔ kernel: newest installed kernel X has no UKI — run 'sudo ./rebuild-ukis' to fix`
Warn line: `⚠️  UKI ↔ kernel: installed kernel X has no UKI — run 'sudo ./rebuild-ukis' to fix`
Warn line: `⚠️  UKI ↔ kernel: UKI <file> has no installed kernel X — run 'sudo bootctl unlink <file>' to remove it`

### 12. Running kernel — WARN

The first type2 entry from `bootctl list` is the default UKI: the kernel a reboot
would land on. Compare its kernel version (from the filename) with `uname -r`:

- Equal → PASS
- Default is newer (`sort -V`) → WARN: a newer kernel is installed, has a UKI and is
  ranked first, but the machine has not been rebooted onto it yet
- Default is older → silent. Check 15 has already reported the ranking problem, and
  a reboot hint here would tell the user to downgrade
- `bootctl list` failed or no UKIs → silent (already reported by check 11)

**Why this check exists.** Right after `rebuild-ukis` repairs a missing UKI (check 11),
or after any kernel install, checks 11 and 15 go green while the old kernel is still
running — and nothing else in verify says so. Ubuntu's own `/run/reboot-required` and
the MOTD "System restart required" notice cover the general case; this one is UKI-aware
and names the kernel a reboot would actually boot.

The reboot hint is a "no fix commands" exception of the same kind as check 16's Secure
Boot warning: the fix is an action no script performs.

Pass line: `✅ Running kernel X.Y.Z is the default UKI`
Warn line: `⚠️  Running kernel X but the default UKI is Y — reboot to boot it`

### 13. UEFI boot entry — FAIL

- At least one entry in `efibootmgr` output contains `shimx64.efi`
- That entry is in the active boot order (`BootOrder`)

FAIL if missing — firmware won't boot shim.

Pass line: `✅ UEFI boot entry with shimx64.efi in active boot order`

### 14. APT hook — FAIL

- `/etc/apt/apt.conf.d/99-uki-restore` exists
- Its content contains the ESP path reported by `bootctl --print-esp-path`

Missing hook is FAIL — the next GRUB update will overwrite grubx64.efi and
it won't be restored. Wrong ESP path is FAIL for the same reason.

Pass line: `✅ APT hook /etc/apt/apt.conf.d/99-uki-restore present, correct ESP path`

### 15. UKI sort order — WARN

`bootctl list` returns entries in the order systemd-boot would rank them, so the
first type2 UKI is the one that would boot. Extract the kernel version from each
UKI filename (`<token>-<kernel-version>.efi`), find the highest of *those* with
`sort -V`, and compare.

WARN if the default UKI's kernel version is not the highest one present — a stale
older UKI is outranking a newer one, typically because `/etc/os-release` changed
between two kernel installs (e.g. Ubuntu's LTS-promotion `VERSION=` change). See
the "UKI sort order can break" note in research.md.

**Both sides of this comparison are UKIs**, never installed kernels — this check
is about *ranking among existing UKIs* and says nothing about whether a UKI is
missing. With a single UKI it passes trivially. Coverage of installed kernels is
check 11's job; the two are complementary and neither substitutes for the other.
Word the output accordingly: an earlier revision claimed "matches newest installed
kernel" here, which was false whenever a kernel had no UKI at all.

This is a manual-fix exception to the "no fix commands" rule, parallel to the
Secure Boot warning. The fix is one of the repo's other scripts, not the install
script.

Pass line: `✅ Default UKI is the newest UKI (X.Y.Z)`
Warn line: `⚠️  Default UKI is X but a newer UKI exists for Y — run 'sudo ./rebuild-ukis' to fix`

### 16. Secure Boot state — WARN

- `mokutil --sb-state` reports Secure Boot status

WARN if off — the boot chain works but firmware doesn't verify signatures, so
the Evil Maid protection is incomplete.

Pass line: `✅ Secure Boot is ON`
Warn line: `⚠️  Secure Boot is OFF — enable in UEFI firmware settings`
