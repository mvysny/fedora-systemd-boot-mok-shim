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

## Checks

### 1. MOK key material — FAIL

Check `/etc/mok/` directory and its contents:

- Directory exists, mode `0700`, owned by `root:root`
- `MOK.key` exists, mode `0600`, owned by `root:root`
- `MOK.pem` exists, mode `0600`, owned by `root:root`
- `MOK.der` exists, mode `0644`, owned by `root:root`
- Key and certificate match (compare modulus of `.key` and `.pem`)

Any failure here is FAIL — without the key material, nothing can be signed.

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

Any failure here is FAIL — the UKI build pipeline is broken.

Pass line: `✅ Required packages and binaries`

### 5. ESP mount — FAIL/WARN

- `bootctl --print-esp-path` succeeds → ESP path detected
- ESP is mounted (via `findmnt`)

These are FAIL — without a mounted ESP, nothing works.

- Mount options include `umask=0077` → WARN if missing (works but
  world-readable)

Pass line: `✅ ESP mounted at /boot/efi with umask=0077`

### 6. ESP layout — FAIL

Required files exist on the ESP:
- `EFI/ubuntu/shimx64.efi`
- `EFI/ubuntu/grubx64.efi`
- `EFI/systemd/systemd-bootx64.efi`
- `EFI/BOOT/BOOTX64.EFI`
- `EFI/Linux/` contains at least one `.efi` file
- `/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed` exists

Any missing file is FAIL.

Pass line: `✅ ESP layout (shimx64.efi, grubx64.efi, systemd-boot, N UKIs)`

### 7. Signatures — FAIL

Verify MOK signature (via `sbverify --cert MOK.pem`) on:
- `EFI/ubuntu/grubx64.efi`
- `EFI/systemd/systemd-bootx64.efi`
- `EFI/BOOT/BOOTX64.EFI`
- Every UKI in `EFI/Linux/*.efi`

Any invalid signature is FAIL — Secure Boot will reject the binary.

If all pass, show one line. If some fail, show one FAIL line per bad file and
one PASS line for the remaining good files (collapsed).

Pass line: `✅ All signatures valid (grubx64.efi, systemd-boot, BOOTX64.EFI, N UKIs)`

### 8. grubx64.efi identity — FAIL

Check that `EFI/ubuntu/grubx64.efi` is systemd-boot, not GRUB. Detection:
the binary contains the string `systemd-boot`.

FAIL if it's GRUB — shim will launch GRUB instead of systemd-boot.

Pass line: `✅ grubx64.efi is systemd-boot (not GRUB)`

### 9. Consistency — WARN

Compare binary contents:
- `EFI/ubuntu/grubx64.efi` vs `/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed`
- `EFI/systemd/systemd-bootx64.efi` vs `.efi.signed`
- `EFI/BOOT/BOOTX64.EFI` vs `.efi.signed`

Mismatches are WARN — the binary is still signed and functional, just an older
version. Self-corrects on next `bootctl update` or install script re-run.

Pass line: `✅ All systemd-boot copies match systemd-bootx64.efi.signed`

### 10. UKI ↔ kernel correspondence — FAIL/WARN

- At least one UKI in `EFI/Linux/` matches the running kernel (`uname -r`) → FAIL if missing
- Every installed kernel (`/boot/vmlinuz-*`) has a corresponding UKI → WARN if missing
  (the system still boots the current kernel, but the missing kernel can't be selected)

Pass line: `✅ All N installed kernels have a UKI, including running kernel X.Y.Z`

### 11. UEFI boot entries — FAIL/WARN

- An "ubuntu" entry exists in `efibootmgr` pointing to `\EFI\ubuntu\shimx64.efi` → FAIL if missing
- The "ubuntu" entry is in the active boot order → FAIL if missing
- No stale "Linux Boot Manager" entry → WARN if present (harmless if below
  "ubuntu" in boot order, but confusing)

Pass line: `✅ UEFI boot entry "ubuntu" → \EFI\ubuntu\shimx64.efi, in active boot order`

### 12. APT hook — FAIL

- `/etc/apt/apt.conf.d/99-uki-restore` exists
- Its content references the correct ESP path (matches `bootctl --print-esp-path`)

Missing or wrong ESP path is FAIL — the next GRUB update will overwrite
grubx64.efi and it won't be restored.

Pass line: `✅ APT hook /etc/apt/apt.conf.d/99-uki-restore present, correct ESP path`

### 13. Secure Boot state — WARN

- `mokutil --sb-state` reports Secure Boot status

WARN if off — the boot chain works but firmware doesn't verify signatures, so
the Evil Maid protection is incomplete.

Pass line: `✅ Secure Boot is ON`
Warn line: `⚠️  Secure Boot is OFF — enable in UEFI firmware settings`
