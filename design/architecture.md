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
  → EFI/fedora/shimx64.efi   (Microsoft-signed, verified by firmware)
    → EFI/fedora/grubx64.efi (= systemd-boot, MOK-signed, verified by shim)
      → EFI/Linux/*.efi      (UKI: kernel + initrd + cmdline, MOK-signed, verified by shim)
```

- shim loads `grubx64.efi` by name from its own directory (`R_shim_grubx64_path`); a signed systemd-boot sits there (`D_systemd_boot`).
- systemd-boot loads a UKI with plain `LoadImage()`, which shim's Security2 hook verifies against db and `MokList` — no shim-specific code (`R_shim_security2`).
- One key signs everything: `/etc/mok/MOK.key` — ukify for every UKI, `install` and the dnf hook for systemd-boot (`D_sbsign`).

## The result

| Piece | What it is | Decided by |
|---|---|---|
| **`/etc/mok/`** | `MOK.key` and `MOK.pem` 0600, `MOK.der` 0644, directory 0700, all root | `D_mok_key_params` |
| **`/etc/kernel/install.conf`** | `layout=uki`, `initrd_generator=dracut`, `uki_generator=ukify`, from `root/`; `layout=` explicit, never auto-detected (`R_kernel_install_layout`) | `D_config_ownership` |
| **`/etc/kernel/uki.conf`** | the MOK key and certificate for ukify's signing, from `root/` | `D_ukify` |
| **`/etc/kernel/cmdline`** | `/proc/cmdline` minus `BOOT_IMAGE=` and `systemd.machine_id=`, on a UKI boot minus what follows it too; never overwritten | `D_cmdline_derivation` |
| **`/etc/dracut.conf.d/90-no-rescue-image.conf`** | `dracut_rescue_image="no"`, from `root/` | `D_no_rescue_image` |
| **`/usr/local/libexec/uki-restore`**, **`/etc/dnf/libdnf5-plugins/actions.d/99-uki-restore.actions`** | the dnf hook from `root/`: re-sign, the two `cp`s, remove removed kernels' UKIs; the line running it after every transaction, ESP path literal | `D_dnf_hook` |
| **`systemd-bootx64.efi.signed`** | beside the unsigned binary in `/usr/lib/systemd/boot/efi/`; RPM leaves it alone (`R_rpm_unowned_files`), `bootctl` prefers it when it copies | `D_systemd_boot` |
| **`ESP/EFI/fedora/grubx64.efi`** | signed systemd-boot, the path every boot takes | `D_systemd_boot` |
| **`ESP/EFI/systemd/systemd-bootx64.efi`** | signed systemd-boot, where `bootctl` looks for it | `D_systemd_boot` |
| **`ESP/EFI/BOOT/`** | Fedora's shim and fallback, untouched; the NVRAM-reset path | `D_shim_fallback` |
| **`ESP/EFI/Linux/<token>-<kver>.efi`** | one signed UKI per installed kernel | `D_rebuild_all_ukis` |
| **the ESP's `/etc/fstab` line** | `umask=0077` as Anaconda writes it; checked, never edited | `D_esp_umask_check` |
| **UEFI entries** | shim's "Fedora" entry, unchanged; `install` adds none | `D_systemd_boot` |

## `install`: the steps, in order

**Preconditions**, before anything is written: root; Fedora 45+, not image mode (`D_fedora_floor`); a UEFI boot,
seen through `EFI_SYS_DIR`; `root/` and `rebuild-ukis` beside the script — checked here, not at
their steps, so a missing one is not discovered after enrollment; `dracut`; `mokutil` — `shim-x64`
requires it, so its absence means no shim, and installing it alone would not bring one. `openssl` is installed if
missing. An encrypted root is a precondition of the design (`D_mok_key_params`) that `install`
does not check.

1. **MOK key** — generate into `/etc/mok/` if absent.
2. **MOK enrolled?** — enrolled → continue; pending → remind and exit; otherwise `mokutil --import` and exit for the reboot (`D_mok_lifecycle`, `D_mok_enrollment_detection`). Unless enrolled, first warn if `BootCurrent` is not shim in `EFI/fedora/` (`R_shim_fallback`).
3. **Packages** — `systemd-ukify sbsigntools systemd-boot-unsigned libdnf5-plugin-actions`, one call; none runs anything when installed; the EFI stub must exist afterwards (`D_package_set`).
4. **Config** — copy `install.conf`, `uki.conf` and `90-no-rescue-image.conf` from `root/`; create or confirm `/etc/kernel/cmdline`: a difference beyond spacing waits for Enter, and fails at end of input (`D_config_ownership`, `D_no_rescue_image`).
5. **ESP** — `bootctl --print-esp-path`, a path of letters, digits and `/._-` only; shim must be in `EFI/fedora/`; abort under 500 MiB total or 400 MiB free, counting the installed kernels' UKIs that step 9 rebuilds in place (`D_esp_path_detection`, `D_esp_size_check`).
6. **ESP permissions** — warn unless mounted `umask=0077`; fstab is never edited (`D_esp_umask_check`).
7. **Sign and place systemd-boot** — `sbsign` to `.efi.signed`, then `cp` to `EFI/fedora/grubx64.efi` and `EFI/systemd/`; `EFI/BOOT/` stays shim's (`D_shim_fallback`).
8. **Update hook** — once `.efi.signed` exists: `uki-restore` from `root/`, then the actions line that arms it (`D_dnf_hook`, `D_esp_path_detection`).
9. **Rebuild every UKI** — `rebuild-ukis`, unconditionally; this builds the first UKIs; a failure fails the run (`D_rebuild_all_ukis`).
10. **Done** — print the Secure Boot state, the post-reboot checks and the firmware steps left to the user (`D_further_steps_manual`).

A first install is two runs: run 1 stops at step 2, the reboot enrolls the key in MokManager, run 2
goes through. Every step past 2 is idempotent, so a re-run is the repair path, and anything baked
into a UKI — `cmdline`, `uki.conf`, the host-only inputs of `R_dracut_hostonly` — takes effect on
a re-run or a `rebuild-ukis`.

## Flows after install

**A kernel installed:**

1. `kernel-core`'s `%posttrans` calls `kernel-install add <ver> /lib/modules/<ver>/vmlinuz` itself, and its `|| exit 0` swallows a failure (`R_kernel_rpm_scriptlets`), so `verify` check 11 is the only net.
2. `50-dracut.install` builds the initrd; `60-ukify.install` assembles the UKI and signs it with the MOK; `90-uki-copy.install` puts it in `EFI/Linux/`.
3. systemd-boot lists it on the next boot.

**A kernel removed:** `kernel-core`'s `%preun` calls `kernel-install remove --entry-type type1`,
which `90-uki-copy.install` skips (`R_kernel_rpm_scriptlets`); once the transaction ends, the dnf
hook removes the UKI with `--entry-type type2` (`D_orphan_uki_removal`).

**A GRUB update:** `grub2-efi-x64`'s `%posttrans` copies GRUB over `grubx64.efi`; the dnf hook,
after the last scriptlet, re-signs and restores both copies (`D_dnf_hook`).

**A systemd-boot update:** the package has no scriptlets (`R_systemd_boot_package`); the dnf hook
signs the new binary and copies it to both paths.

## `verify`: the output contract

- Root only, read-only, and every check runs whatever failed before it: the cascade shows the blast radius.
- One line per check group: `✅` pass, `⚠️` works but suboptimal, `❌` breaks boot or a promise. A group with problems prints one line per problem plus one collapsed line for what passed.
- Header `Verify: Fedora Secure Boot with systemd-boot + MOK-signed UKIs` between `═` rules; footer `N passed[, N warnings][, N failures][ — <the remedy>]`.
- Every problem has a remedy, the table's last column; the exit status is the most urgent one present, never the worst severity (`D_verify_exit_status`): `1` **hand** — the user first, `install` cannot get past it, and when not run as root; `2` **install** — re-run it, reboot, verify again; `3` **user** — the system works, the rest only the user can fix; `0` all passed.
- No fix commands where re-running `install` is the fix, but for a lost `MOK.key` (1), whose line names a backup first: `install` makes a new key to enroll. Every other line names its fix: `rebuild-ukis` (11, 15), a reboot (12), `bootctl unlink` (11, 17), firmware settings (16), the fstab line (5), the README's section on it (13, 18), and each **hand** fix.
- Entries come from `bootctl list --json=short`: UKIs are `type2`, in systemd-boot's ranking; a UKI's kernel version is its filename after the entry token.

## `verify`: the checks, in order

| # | Check | Severity | Remedy |
|---|---|---|---|
| 1 | MOK files exist, key and certificate moduli match; modes and root ownership | FAIL; modes WARN | install with no `MOK.key` — step 1 makes a new pair — else hand; modes user |
| 2 | MOK enrolled (`D_mok_enrollment_detection`), no request pending | FAIL | install |
| 3 | `install.conf`, `uki.conf`, `90-no-rescue-image.conf` byte-identical to `root/`; `cmdline` non-empty | FAIL | install; `root/` missing or `cmdline` empty hand |
| 4 | step 3's packages (`rpm -q`), `dracut`, the EFI stub, `60-ukify.install`, `bootctl` | FAIL | install; `dracut` and `bootctl` (`systemd-udev`) hand, and so is what 5–7, 11, 14 and 17 cannot answer without `bootctl` |
| 5 | ESP detected and mounted; `umask=0077` | FAIL; umask WARN | hand; umask user (`D_esp_umask_check`) |
| 6 | at least 200 MB free on the ESP | FAIL | hand |
| 7 | shim in `EFI/fedora/`, the two systemd-boot copies, `.efi.signed`, at least one UKI | FAIL | install; shim, `bootctl list` hand |
| 8 | `grubx64.efi` contains `systemd-boot` | FAIL | install |
| 9 | MOK signature on `grubx64.efi`, `EFI/systemd/` and every UKI; never `EFI/BOOT/`, which is shim's (`D_shim_fallback`) | FAIL | install |
| 10 | `grubx64.efi` and `EFI/systemd/` byte-identical to `.efi.signed`, whose `LoaderInfo` version is the installed binary's (`R_bootctl_update`); silent without the ESP or `.efi.signed`, which 5 and 7 report | WARN | install; an installed binary with no version user |
| 11 | a UKI for the running kernel and for the newest installed kernel; an older kernel without one, a UKI without a kernel | FAIL; the rest WARN | install; `bootctl list` hand; a UKI without a kernel user |
| 12 | the default UKI is the running kernel; newer → reboot hint, older → silent, check 15 reports it | WARN | user |
| 13 | a `shimx64.efi` UEFI entry in `BootOrder`; `BootCurrent` is shim in `EFI/fedora/` (`R_shim_fallback`) | FAIL; `BootCurrent` WARN | hand; `BootCurrent` user |
| 14 | `uki-restore` byte-identical to `root/` and executable; the actions line exactly as step 8 writes it, with the detected ESP (`D_esp_path_detection`); the actions plugin enabled | FAIL | install; plugin off, `root/` missing hand |
| 15 | the default UKI is the newest *UKI* — ranking among UKIs, never against installed kernels (`R_uki_sort_order`) | WARN | install |
| 16 | Secure Boot on | WARN | user |
| 17 | no Type 1 entry: its initrd is unverified (`D_no_rescue_image`), and nothing here writes one | FAIL | hand |
| 18 | no other MOK can sign the boot chain: each enrolled one is ours, shim's own (its bytes in `shimx64.efi`) or module-only by EKU (`D_akmods_mok`); silent where 2 or 7 fails | WARN | user |

Checks 11, 12 and 15 cover each other's blind spots. Only 11 sees a kernel dnf installed with no
UKI: the running-kernel test is self-fulfilling, and 15 is vacuous with one UKI. 12 is what stays
yellow after `rebuild-ukis` fixes 11, until the reboot.

## What is deliberately absent

- **No write to PK, KEK or db** (`D_shim_mok`).
- **No TPM** — the **No TPM required** promise; TPM2 unlock is an idea (`design/ideas/tpm2-auto-unlock.md`).
- **No systemd-boot at `EFI/BOOT/`** — shim and its fallback stay (`D_shim_fallback`).
- **No RPM, no RPM file triggers** (`D_no_rpm`).
- **No `/etc/crypttab` edit, no `tries=`** (`D_luks_tries`); **no `/etc/fstab` edit** (`D_esp_umask_check`).
- **No firmware-setting enforcement** (`D_further_steps_manual`).
- **No uninstall** — and removing the `systemd-boot` package silently breaks the pipeline (`R_systemd_boot_removal`).
- **`loader.conf` and `systemd-boot-update.service` left at their defaults** — the service does not refresh a same-version file (`R_bootctl_update`).

## Where to start reading

`install` top to bottom — the steps above, each under its `# --- Step N` banner — then `verify`,
whose numbered sections are the table above.
