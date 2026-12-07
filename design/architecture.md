# Architecture

How the pieces compose — what no single script can say and what would be expensive to overturn:
the boot chain, the inventory of the result, the steps `install` runs in order, the flows that
keep the result working, and `verify`'s contract. **Normative: the scripts conform.** Change this
file first, then the code. Not here: why (`decisions.md` — cite the `D_`), what upstream does
(`research.md` — cite the `R_`), one script's arguments and knobs (its comment header), the module
map (`AGENTS.md`). Cap 12 KB — over it, research or comment-header content has crept in.

---

## The boot chain

```
UEFI firmware
  → EFI/ubuntu/shimx64.efi   (Microsoft-signed, verified by firmware)
    → EFI/ubuntu/grubx64.efi (= systemd-boot, MOK-signed, verified by shim)
      → EFI/Linux/*.efi      (UKI: kernel + initrd + cmdline, MOK-signed, verified by shim)
```

- shim loads `grubx64.efi` by name from its own directory (`R_shim_grubx64_path`); a signed systemd-boot sits there (`D_systemd_boot`).
- systemd-boot loads a UKI with plain `LoadImage()`, which shim's Security2 hook verifies against db and `MokList` — no shim-specific code (`R_shim_security2`).
- One key signs everything: `/etc/mok/MOK.key` — ukify for every UKI, `install` and the APT hook for systemd-boot (`D_sbsign`).

## The result

| Piece | What it is | Decided by |
|---|---|---|
| **`/etc/mok/`** | `MOK.key` and `MOK.pem` 0600, `MOK.der` 0644, directory 0700, all root | `D_mok_key_params` |
| **`/etc/kernel/install.conf`** | `layout=uki`, `initrd_generator=dracut`, `uki_generator=ukify`, from `root/`; `layout=` is explicit because `bootctl install` creates `loader/entries/`, which auto-detection reads as BLS (`R_kernel_install_layout`) | `D_config_ownership` |
| **`/etc/kernel/uki.conf`** | the MOK key and certificate for ukify's signing, from `root/` | `D_ukify` |
| **`/etc/kernel/cmdline`** | `/proc/cmdline` minus two tokens; never overwritten | `D_cmdline_derivation` |
| **`/etc/apt/apt.conf.d/99-uki-restore`** | re-sign, then the three `cp`s; the ESP path literal | `D_apt_hook` |
| **`systemd-bootx64.efi.signed`** | beside the unsigned binary in `/usr/lib/systemd/boot/efi/`; dpkg leaves it alone (`R_dpkg_unmanaged_files`), `bootctl` prefers it when it copies | `D_signed_fallback_cp` |
| **`ESP/EFI/ubuntu/grubx64.efi`** | signed systemd-boot, the path every boot takes | `D_systemd_boot` |
| **`ESP/EFI/systemd/systemd-bootx64.efi`** | signed systemd-boot; keeps `bootctl is-installed` — the kernel hooks' gate — true (`R_zz_systemd_boot_gate`) | `D_systemd_boot` |
| **`ESP/EFI/BOOT/BOOTX64.EFI`** | signed systemd-boot; the NVRAM-reset fallback only | `D_signed_fallback_cp` |
| **`ESP/EFI/Linux/<token>-<kver>.efi`** | one signed UKI per installed kernel | `D_rebuild_all_ukis` |
| **the ESP's `/etc/fstab` line** | `umask=0077`, so the ESP is not world-readable | — |
| **UEFI entries** | shim's "Ubuntu" entry, unchanged; the "Linux Boot Manager" entry `bootctl install` adds is deleted | `D_systemd_boot` |

## `install`: the steps, in order

**Preconditions**, before anything is written: root; Fedora 45+ (`D_fedora_floor`); a UEFI boot,
seen through `EFI_SYS_DIR`; `root/` and `rebuild-ukis` beside the script — checked here, not at
their steps, so a missing one is not discovered after enrollment; `dracut`; `mokutil` — its absence
means no `shim-signed`, and installing it alone would not bring shim. `openssl` is installed if
missing. An encrypted root is a precondition of the design (`D_mok_key_params`) that `install`
does not check.

1. **MOK key** — generate into `/etc/mok/` if absent.
2. **MOK enrolled?** — enrolled → continue; pending → remind and exit; otherwise `mokutil --import` and exit for the reboot (`D_mok_lifecycle`, `D_mok_enrollment_detection`).
3. **Packages, first call** — `systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools`; the EFI stub must exist afterwards (`D_package_set`).
4. **Config** — copy `install.conf` and `uki.conf` from `root/`; create or confirm `/etc/kernel/cmdline` (`D_config_ownership`).
5. **ESP** — `bootctl --print-esp-path`; abort under 500 MiB total or 400 MiB free, counting the installed kernels' UKIs that step 11 rebuilds in place; warn under 1 GiB (`D_esp_path_detection`, `D_esp_size_check`).
6. **systemd-boot** — `apt-get install systemd-boot`. On first install its postinst runs `bootctl install` — unsigned binaries, a new UEFI entry — and `kernel-install add` for every kernel, which builds signed UKIs because steps 3–4 are in place (`R_systemd_boot_postinst`). A no-op on a re-run.
7. **ESP permissions** — `umask=0077` into the ESP's fstab line, then remount.
8. **UEFI entry** — delete every "Linux Boot Manager" entry; firmware keeps booting shim's.
9. **Sign and place systemd-boot** — `sbsign` to `.efi.signed`, then `cp` to the three ESP paths (`D_signed_fallback_cp`).
10. **APT hook** — the last file written: it fails loudly without `.efi.signed`, so writing it before step 9 would open a window in which a concurrent apt aborts.
11. **Rebuild every UKI** — `rebuild-ukis`, unconditionally; a failure fails the run (`D_rebuild_all_ukis`).
12. **Done** — print the Secure Boot state, the post-reboot checks and the firmware steps left to the user (`D_further_steps_manual`).

A first install is two runs: run 1 stops at step 2, the reboot enrolls the key in MokManager, run 2
goes through. Every step past 2 is idempotent, so a re-run is the repair path, and anything baked
into a UKI — `cmdline`, `uki.conf`, the host-only inputs of `R_dracut_hostonly` — takes effect on
a re-run or a `rebuild-ukis`.

`converge` walks that loop from `verify`'s exit status: `2` runs `install`, then reboots on Enter
or, with no terminal, exits `4`; `1` exits `1`; `0` and `3` exit `0` (`D_converge`). A fresh
machine takes three runs: enrollment, setup, nothing left.

## Flows after install

**A kernel installed:**

1. `kernel-core`'s `%posttrans` calls `kernel-install add <ver> /lib/modules/<ver>/vmlinuz` itself, and its `|| exit 0` swallows a failure (`R_kernel_rpm_scriptlets`), so `verify` check 11 is the only net.
2. `50-dracut.install` builds the initrd; `60-ukify.install` assembles the UKI and signs it with the MOK; `90-uki-copy.install` puts it in `EFI/Linux/`.
3. systemd-boot lists it on the next boot.

**A kernel removed:** `kernel-core`'s `%preun` calls `kernel-install remove --entry-type type1`,
which `90-uki-copy.install` skips, so the UKI stays on the ESP (`R_kernel_rpm_scriptlets`);
`verify` check 11 reports it as an orphan. Removing it is open (`design/ideas/fedora-fork.md`).

**A GRUB update:** `grub-install` overwrites `grubx64.efi`; the APT hook re-signs and restores all
three copies (`D_apt_hook`).

**A systemd-boot update:**

1. Its postinst's `bootctl update --graceful` copies the *previous* `.efi.signed` to `EFI/systemd/` and `EFI/BOOT/`, and re-adds "Linux Boot Manager" at the end of the boot order — harmless behind shim's entry.
2. The APT hook signs the new binary and copies it to all three paths, so no copy lags (`R_bootctl_update`).

## `verify`: the output contract

- Root only, read-only, and every check runs whatever failed before it: the cascade shows the blast radius.
- One line per check group: `✅` pass, `⚠️` works but suboptimal, `❌` breaks boot. A group with problems prints one line per problem plus one collapsed line for what passed.
- Header `Verify: Ubuntu Secure Boot with systemd-boot + MOK-signed UKIs` between `═` rules; footer `N passed[, N warnings][, N failures][ — <the remedy>]`.
- Every problem has a remedy, the table's last column; the exit status is the most urgent one present, never the worst severity (`D_verify_exit_status`): `1` **hand** — the user first, `install` cannot get past it, and when not run as root; `2` **install** — re-run it, reboot, verify again; `3` **user** — the system works, the rest only the user can fix; `0` all passed.
- No fix commands where re-running `install` is the fix; every other line names its fix: `rebuild-ukis` (11, 15), a reboot (12), `bootctl unlink` (11), firmware settings (16), and each **hand** fix.
- UKIs come from `bootctl list --json=short`, `type2` entries, in systemd-boot's ranking; a UKI's kernel version is its filename after the entry token.

## `verify`: the checks, in order

| # | Check | Severity | Remedy |
|---|---|---|---|
| 1 | MOK files exist, key and certificate moduli match; modes and root ownership | FAIL; modes WARN | install with no `MOK.key` — step 1 makes a new pair — else hand; modes user |
| 2 | MOK enrolled (`D_mok_enrollment_detection`), no request pending | FAIL | install |
| 3 | `install.conf`, `uki.conf` byte-identical to `root/`; `cmdline` non-empty | FAIL | install; `root/` missing or `cmdline` empty hand |
| 4 | the packages, the EFI stub, `60-ukify.install`, and `zz-systemd-boot` present *and* its `bootctl is-installed` gate true | FAIL | install; dracut hand; without `bootctl`, what it could not answer in 5–7, 11 and 14 is install too, since step 3 installs it |
| 5 | ESP detected and mounted; `umask=0077` | FAIL; umask WARN | hand; umask install |
| 6 | at least 200 MB free on the ESP | FAIL | hand |
| 7 | shim, the three systemd-boot copies, `.efi.signed`, at least one UKI | FAIL | install; shim, `bootctl list` hand |
| 8 | `grubx64.efi` contains `systemd-boot` | FAIL | install |
| 9 | MOK signature on `grubx64.efi`, `EFI/systemd/` and every UKI; on `EFI/BOOT/BOOTX64.EFI` (`D_signed_fallback_cp`) | FAIL; fallback WARN | install |
| 10 | `grubx64.efi` and `EFI/systemd/` byte-identical to `.efi.signed`; silent without the ESP or `.efi.signed`, which 5 and 7 report | WARN | install |
| 11 | a UKI for the running kernel and for the newest installed kernel; an older kernel without one, a UKI without a kernel | FAIL; the rest WARN | install; `bootctl list` hand; a UKI without a kernel user |
| 12 | the default UKI is the running kernel; newer → reboot hint, older → silent, check 15 reports it | WARN | install |
| 13 | a `shimx64.efi` UEFI entry in `BootOrder` | FAIL | hand |
| 14 | the APT hook exists and names the detected ESP (`D_esp_path_detection`) | FAIL | install |
| 15 | the default UKI is the newest *UKI* — ranking among UKIs, never against installed kernels (`R_uki_sort_order`) | WARN | install |
| 16 | Secure Boot on | WARN | user |

Checks 11, 12 and 15 cover each other's blind spots. Only 11 sees a kernel apt installed with no
UKI: the running-kernel test is self-fulfilling, and 15 is vacuous with one UKI. 12 is what stays
yellow after `rebuild-ukis` fixes 11, until the reboot.

## What is deliberately absent

- **No write to PK, KEK or db** (`D_shim_mok`).
- **No TPM** — the **No TPM required** promise; TPM2 unlock is an idea (`design/ideas/tpm2-auto-unlock.md`).
- **No shim at `EFI/BOOT/`** (`D_no_nvram_self_recovery`).
- **No RPM, no RPM file triggers** (`D_no_rpm`).
- **No `/etc/crypttab` edit, no `tries=`** (`D_luks_tries`).
- **No firmware-setting enforcement** (`D_further_steps_manual`).
- **No uninstall** — and removing the `systemd-boot` package silently breaks the pipeline (`R_systemd_boot_removal`).
- **`loader.conf` and `systemd-boot-update.service` left at their defaults** — the service does not refresh a same-version file (`R_bootctl_update`).

## Where to start reading

`install` top to bottom — the steps above, each under its `# --- Step N` banner — then `verify`,
whose numbered sections are the table above.
