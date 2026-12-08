# fedora-systemd-boot-mok-shim

## What this is

A bash script that secures the Fedora boot chain by replacing GRUB with signed
Unified Kernel Images (UKI), closing the unsigned-initrd hole GRUB leaves open.
Fedora owns the pipeline it drives — shim, `kernel-install`, ukify, dracut, the kernel package's scriptlets;
this project owns only what Fedora does not ship: MOK creation and enrollment, a signed
systemd-boot at `grubx64.efi` kept there across package updates, and the firmware to-do list.

## Promises

- **The installed chain cannot be altered.** Brief physical access to the powered-off machine cannot change what shim → systemd-boot → UKI boots: every link is signed, and every input to a signed image comes from the encrypted root. Not promised: a whole replacement chain written to the ESP — stock Fedora GRUB, a Type 1 entry, another distribution's shim — still boots, since `db` is never touched; the firmware to-do list makes writing the ESP take the disk out. See `D_evil_maid_scope`.
- **`/boot` is leftover data.** Fedora leaves `/boot` unencrypted; after `install` nothing on it is in the boot path or read when a UKI is built, so tampering there changes nothing that runs.
- **The initrd is signed too.** Kernel, initrd and command line ship as one signed image, so altering any of them invalidates the signature.
- **Never brick.** The firmware's own key database (PK/KEK/db) is never touched, and every failure is recoverable by re-enrolling a MOK or turning Secure Boot off.
- **No TPM required.** The chain is verified by signature, never by measurement: it works unchanged with no TPM, a cleared one, or a replaced one.

## Design docs

| File | Owns | Loaded |
|---|---|---|
| `README.md` | the pitch and threat model, install, day-to-day operation, recovery | — |
| `AGENTS.md` (this) | promises, invariants, the module map, conventions, commands | every turn |
| `design/architecture.md` | the boot chain, the result, `install`'s steps in order, the maintenance flows, `verify`'s contract and checks; normative | lazy |
| `design/decisions.md` | why this and not that — `D_` entries, FAQ-shaped | lazy |
| `design/research.md` | what shim, systemd-boot, `kernel-install`, ukify, dracut, the kernel RPM's scriptlets and LUKS/TPM2 actually do — `R_` entries, each claim with provenance | lazy |
| `design/testbed.md` | the testbed's Secure Boot VMs: what one is, host setup, trying a change, MokManager by keystrokes, GNOME | lazy |
| script comment headers | what one script does, its arguments, env knobs and prerequisites | at the script |

Every fact lives in exactly one of these; the others link to it.

## Invariants

- **Snapshot a VM before running `install`, or any NVRAM-writing `efibootmgr` / `mokutil` command, on it.** Real boots are tried on testbed VMs, or on the development VM itself, a disposable Fedora VM; a buggy run can delete its boot entries and leave it unbootable. See `D_container_tests`.
- **`verify` stays read-only.** It is what a user runs when something is already wrong; a repair side effect destroys the evidence.
- **Every ESP copy of systemd-boot is written from `.efi.signed`, both together — `EFI/fedora/grubx64.efi` and `EFI/systemd/` — by the same list in `install` step 7 and the update hook.** Dropping one leaves a stale or unsigned binary on the path that uses it. See `D_systemd_boot`.
- **Nothing in the boot-critical path gets `|| true`.** A silent failure leaves GRUB at `grubx64.efi` or a kernel with no UKI, with nothing in the log. See `D_dnf_hook`.
- **Nothing past `install` step 2 runs before the MOK is enrolled.** Otherwise a reboot mid-run can leave a `grubx64.efi` shim cannot verify. See `D_mok_lifecycle`.
- **`root/` is the single source of truth for the static files, config and the dnf hook.** `install` copies them and `verify` compares byte for byte, so changing either side alone fails a correct install. See `D_config_ownership`.
- **Generated files carry the ESP path literally, never `$ESP`.** The actions file is no shell, so a surviving variable reaches the hook as literal text. See `D_esp_path_detection`.
- **`install` edits no file it does not own, `/etc/crypttab` above all.** An edit there is invisible to the admin and outlives its reason. See `D_luks_tries`.
- **Nothing reads under `/sys/firmware` except through `EFI_SYS_DIR`.** Podman masks that path, so a hardcoded read is a branch no test reaches. See `D_container_tests`.

## Module map

- `install` — the whole procedure; two runs with a MOK-enrollment reboot between.
- `verify` — read-only health check of a live setup, eighteen numbered checks.
- `rebuild-ukis` — `kernel-install add` for every `/usr/lib/modules/*/vmlinuz`; the repair path, and `install` step 9.
- `run_tests` — the doc tripwire, then `test/in_container` inside `podman run fedora:45`.
- `.github/workflows/test.yml` — GitHub Actions CI; `run_tests` as is, on every push and pull request.
- `root/` — the static files, laid out as on the target filesystem: the config, and `usr/local/libexec/uki-restore`, the dnf hook that keeps systemd-boot at `grubx64.efi` and removes removed kernels' UKIs.
- `test/` — `install.bats`, `uki-restore.bats`, `verify.bats`; vendored bats-core, bats-mock, bats-support, bats-assert under `helpers/`.
- `testbed/vm` — builds, snapshots and drives the testbed's Secure Boot VMs, MokManager included (`design/testbed.md`).

## Conventions

- **Bash, `set -euo pipefail`** — except `verify`, on `set -uo pipefail` so a failing check does not stop the rest.
- **Fail loudly.** Every error aborts with a message naming what failed; soften a case only when experience shows it warrants it.
- **Output:** `>>>` prefix on stdout so it survives dnf's noise; `ERROR:` / `WARNING:` / `BUG:` to stderr without it; dnf runs `-q`. The dnf hook sends everything to stderr: its stdout is the actions plugin's command channel (`R_dnf_actions_plugin`).
- **Tests: BATS + bats-mock in podman, UEFI stubbed.** `stub`/`unstub` for a fixed call sequence; a hand-written dispatcher in `$BATS_MOCK_BINDIR` with a loud `*)` catch-all for a command called repeatedly (`stub_df` in `test/install.bats`).
- **A boot-chain change is not proven by the tests.** A signature firmware accepts, a bootable UKI and an actual boot are outside the harness; say so, and try it on a real machine.
- **Fedora 45+ only, package-mode only** (not bootc/image-mode). See `D_fedora_floor`.

## Commands

- `bash run_tests` — `design/verify_design_tripwires.sh`, then the suite in podman; pulls packages, allow up to 5 minutes. CI runs it as is on GitHub Actions.
- `design/verify_design_tripwires.sh` — the doc tripwire alone.
- `podman run --rm -it fedora:45 bash` — where `dnf`/`rpm` experiments that need a clean system happen; boot-chain experiments run on a testbed VM.
- `testbed/vm create NAME [--workstation]`, then `testbed/vm deploy NAME` — a Secure Boot Fedora VM with this checkout installed and verified; `design/testbed.md`.

## Skills this project follows

- **Ideas:** undecided work is one file in `design/ideas/`, deleted once acted on after its nuggets land per *Design docs*; the `ideas-folder` skill.

## Maintenance of this file

Loaded every turn; cap 34 KB, a module's own `AGENTS.md` 10 KB. Over it, in this order:
delete what has no home — status, history, class lists, what the code already says; trim
each line to its fact plus one clause and send the explanation home — why →
`design/decisions.md`, how across symbols → `design/architecture.md`, how in one symbol →
its doc comment, what upstream does → `design/research.md`; only then a module's own
`AGENTS.md`, peripheral modules first, never the core. Never paraphrase a lazy entry into a
line here. `design/verify_design_tripwires.sh` checks the caps and the cites.
