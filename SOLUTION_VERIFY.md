# Solution: Verification Script

A `verify` script that checks whether all pieces of the secure boot setup are
in place and correctly configured. If the script prints all green, the OS should
boot. Run as root.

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

- `/etc/kernel/install.conf` exists and contains `layout=uki`,
  `initrd_generator=dracut`, `uki_generator=ukify`
- `/etc/kernel/uki.conf` exists, references `/etc/mok/MOK.key` and
  `/etc/mok/MOK.pem`, and those files exist
- `/etc/kernel/cmdline` exists and is non-empty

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

### 11. UKI ↔ kernel correspondence — FAIL

Using UKIs discovered by `bootctl list`:

- At least one UKI matches the running kernel (`uname -r`) → FAIL if missing
  (current system cannot be rebooted)

Installed kernels in `/boot/vmlinuz-*` are not checked — UKIs are self-contained
and the UKI list from `bootctl list` is the source of truth.

Pass line: `✅ UKI for running kernel X.Y.Z found, N UKIs total`

### 12. UEFI boot entry — FAIL

- At least one entry in `efibootmgr` output contains `shimx64.efi`
- That entry is in the active boot order (`BootOrder`)

FAIL if missing — firmware won't boot shim.

Pass line: `✅ UEFI boot entry with shimx64.efi in active boot order`

### 13. APT hook — FAIL

- `/etc/apt/apt.conf.d/99-uki-restore` exists
- Its content contains the ESP path reported by `bootctl --print-esp-path`

Missing hook is FAIL — the next GRUB update will overwrite grubx64.efi and
it won't be restored. Wrong ESP path is FAIL for the same reason.

Pass line: `✅ APT hook /etc/apt/apt.conf.d/99-uki-restore present, correct ESP path`

### 14. UKI sort order — WARN

`bootctl list` returns entries in the order systemd-boot would rank them, so the
first type2 UKI is the one that would boot. Extract the kernel version from each
UKI filename (`<token>-<kernel-version>.efi`), find the highest installed version
with `sort -V`, and compare.

WARN if the default UKI's kernel version is not the newest one — a stale older
UKI is outranking a newer one, typically because `/etc/os-release` changed
between two kernel installs (e.g. Ubuntu's LTS-promotion `VERSION=` change). See
the "UKI sort order can break" note in NOTES.md.

This is a manual-fix exception to the "no fix commands" rule, parallel to the
Secure Boot warning. The fix is one of the repo's other scripts, not the install
script.

Pass line: `✅ Default UKI matches newest installed kernel (X.Y.Z)`
Warn line: `⚠️  Default UKI is X but newest installed kernel is Y — run 'sudo ./rebuild-ukis' to fix`

### 15. Secure Boot state — WARN

- `mokutil --sb-state` reports Secure Boot status

WARN if off — the boot chain works but firmware doesn't verify signatures, so
the Evil Maid protection is incomplete.

Pass line: `✅ Secure Boot is ON`
Warn line: `⚠️  Secure Boot is OFF — enable in UEFI firmware settings`
