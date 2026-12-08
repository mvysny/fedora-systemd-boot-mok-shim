# Fedora fork

**Status**: forked; steps 1–2 of *Suggested order* done 2026-12-07, steps 3–9 2026-12-08. Written
2026-12-07 from a read-only look at a default Fedora 45 Workstation VM, plus a web search.
Entries still to port open with an **Ubuntu-sourced** line in `design/research.md` and
`design/decisions.md`, naming the step that rewrites them.

**Problem**: stock Fedora 45 is open to the Evil Maid attack the same way stock Ubuntu is,
and nothing ready-made closes it with MOK only (see *Prior art*).

**Decision**: fork this repo, delete the Ubuntu-specific parts, and rebuild it for Fedora
only. Do not make one repo support both distros.

- The project's core idea is to rely on the distro's own pipeline, and that pipeline differs
  at nearly every step: package manager and update hook, how a new kernel triggers a UKI
  build, GRUB and shim packaging, the shim folder on the ESP, and the default disk layout.
  One script would branch on the distro at almost every step.
- Most `R_` / `D_` entries cite dpkg, `shim-signed`, `grub-efi-amd64-signed` or Ubuntu
  versions. In the fork each is either rewritten from Fedora sources or deleted.
- Cost: shared logic will drift apart (MOK lifecycle, `sbsign`, `verify`'s signature
  checks). Fork with git history kept so fixes can move with `git cherry-pick`. Research
  that applies to both (the distro-key gap below) is done once and ported back.

## The target: default Fedora 45 layout (verified on the VM)

Anaconda's default with encryption checked:

| Partition | Type | Mount | Encrypted |
|---|---|---|---|
| `vda1` 600 MiB | vfat, EFI System | `/boot/efi` | no |
| `vda2` 2 GiB | ext4, GPT type "Linux filesystem" (not XBOOTLDR) | `/boot` | **no** |
| `vda3` | LUKS2 → btrfs, subvolumes `root` and `home` | `/`, `/home` | yes |

- `/proc/cmdline`: `BOOT_IMAGE=(hd0,gpt2)/vmlinuz-<ver> root=UUID=… ro rootflags=subvol=root
  rd.luks.uuid=luks-… rhgb quiet`. `install`'s `BOOT_IMAGE=` stripping works on it.
- `/etc/kernel/cmdline` already exists (Anaconda writes it) and ends with a **trailing
  space**; `install` compares both sides stripped (`D_config_ownership`).
- `/etc/kernel/install.conf` does not exist; only the commented-out
  `/usr/lib/kernel/install.conf`.
- `/boot` holds `vmlinuz-<ver>`, `initramfs-<ver>.img`, `vmlinuz-0-rescue-<machine-id>`,
  `initramfs-0-rescue-…`, `grub2/`, `loader/entries/` (BLS for GRUB).
- `/etc/default/grub`: `GRUB_ENABLE_BLSCFG=true`, `GRUB_DEFAULT=saved`.
- Secure Boot is enabled; `mokutil` 0.7.2 is installed; shim is 16.1.
- The ESP is 600 MiB, ~20 MiB used; a UKI comes to 75.7 MiB, measured (`R_uki_size`, `D_esp_size_check`).
- Because `/boot` is not XBOOTLDR, kernel-install's `$BOOT` is the ESP, and UKIs go to
  `ESP/EFI/Linux/`.

## What carries over unchanged

- The boot chain: firmware → Fedora's Microsoft-signed shim → `grubx64.efi` from shim's own
  folder (`EFI/fedora/`, not `EFI/ubuntu/`) → MOK-signed systemd-boot → MOK-signed UKI.
- MOK generation and enrollment, `sbsign` signing, the two-run design, `verify`'s
  signature checks.
- kernel-install + ukify + dracut are Fedora's native tools; `layout=uki`,
  `initrd_generator=dracut`, `uki_generator=ukify` and `uki.conf` work as on Ubuntu.
- The ESP is already mounted `umask=0077` by Anaconda; `install` now only checks it
  (`D_esp_umask_check`).

## Packages (verified with `dnf5 repoquery` on F45)

| Ubuntu | Fedora | Installed by default |
|---|---|---|
| `systemd-boot-efi` + `systemd-boot` | `systemd-boot-unsigned` | no |
| `systemd-ukify` | `systemd-ukify` | no |
| `sbsigntool` | `sbsigntools` | no |
| `systemd-boot-tools` (`bootctl`) | `systemd-udev` (ships `/usr/bin/bootctl`) | yes |
| `shim-signed` | `shim-x64` | yes |
| `grub-efi-amd64-signed` | `grub2-efi-x64` | yes |
| `dracut` | `dracut` | yes (the default) |
| APT `DPkg::Post-Invoke` | `libdnf5-plugin-actions` (post-transaction actions) | no |

`pesign` is Fedora's own signing tool; `sbsigntools` is packaged too, and `uki.conf`'s
`SecureBootPrivateKey=` path goes through ukify, so keep `sbsign` unless there is a reason
not to.

## Fedora packaging facts that change the design (verified on the VM)

- **The kernel package calls kernel-install itself.** `kernel-core`'s scriptlet runs
  `/bin/kernel-install add <ver> /lib/modules/<ver>/vmlinuz || exit 0`. No dpkg bridge is
  needed, and the kernel comes from the encrypted root. But **`|| exit 0` hides a failed UKI
  build**: the project's "no `|| true` in the boot-critical path" rule cannot hold for code
  we do not own, so `verify`'s every-kernel-has-a-UKI check is the only safety net.
- **kernel-install plugins on F45** (`/usr/lib/kernel/install.d/`):
  - `20-grub.install` (grub2-common): exits early when `KERNEL_INSTALL_LAYOUT=uki`. So once
    `layout=uki` is set, **new kernels no longer appear in `/boot`**.
  - `51-dracut-rescue.install` (dracut-config-rescue): builds a generic non-hostonly
    rescue kernel+initrd and, when the entry directory exists, writes a **Type 1 loader
    entry with a loose, unsigned initrd** (`R_dracut_rescue_plugin`). Switched off in step 5
    (`D_no_rescue_image`); `verify` check 17 flags any Type 1 entry.
  - `95-set-boot-entry.install` (grub2-common): calls `grub2-editenv`; harmless but GRUB-only.
  - `99-grub-mkconfig.install`: no-op while `GRUB_ENABLE_BLSCFG=true`.
  - `92-tuned.install`, `95-kernel-hooks.install`, `90-uki-copy.install`,
    `90-loaderentry.install`, `50-dracut.install`, `50-depmod.install`: check each under
    `layout=uki` on the VM.
- **GRUB and shim are copied to the ESP on every update** (`R_grub2_efi_scriptlet`,
  `R_shim_fallback`); the dnf hook (`D_dnf_hook`) and `D_shim_fallback` answer it. Fedora's
  accepted change [BootLoaderUpdatesPhase1] (F44) moves these files to `/usr` with a copy step
  "not yet defined" (bash script, a kernel-install verb, or bootupd). F45 is in a transitional
  state; re-check every release, since the hook relies on the copy finishing inside the RPM
  transaction.
- The scriptlets skip the ESP copy on image-mode (bootc) systems, where bootupd does it.
  Target package-mode Fedora only, at least at first.

## Security model on Fedora

### `/boot` is unencrypted, and that is the default

The Ubuntu promise "everything they protect sits on an encrypted root" does not hold
literally on default Fedora. The fork's promise instead: **after `install`, nothing on
`/boot` is in the boot path or an input to a signed UKI.** `/boot` becomes leftover data.
Write this promise down first; it is the main way the fork differs.

What has to change for it to hold:

- Kernels come from `/usr/lib/modules/*/vmlinuz`, not `/boot` (`D_kernels_from_modules`). Done
  in step 3.
- Dracut builds the initrd from the root filesystem; fine.

### Why not just encrypt `/boot`

Considered and rejected:

- GRUB can decrypt AES-XTS; the weak point is the **key derivation**, not the cipher.
  Upstream GRUB opens LUKS1, or LUKS2 only with PBKDF2, not the Argon2id default, so `/boot`
  would resist brute force less than root does. Whether Fedora's GRUB adds Argon2 support:
  unverified.
- Costs: GRUB's unlock is slow (often tens of seconds), the passphrase is typed twice
  unless a keyfile goes into the initramfs, and Anaconda does not set it up.
- **It does not close the hole, it only moves it.** GRUB and its first `grub.cfg` stay on
  the unencrypted ESP, and GRUB verifies neither its config nor the initramfs. An attacker
  edits `EFI/fedora/grub.cfg` (or drops in a whole setup) to boot a Fedora-signed kernel
  plus their own initramfs from the ESP, which shows a fake passphrase prompt.
- Signing (this project) instead of encrypting makes an unencrypted `/boot` and ESP
  irrelevant: any change breaks the UKI signature.

### Researched: shim trusts more than the MOK (affects Ubuntu too)

Done in step 8: `R_shim_trust_sources`, `D_evil_maid_scope`. A whole replacement chain written
to the ESP still boots — stock GRUB, a Type 1 entry, another distribution's shim — so the
promise now covers the installed chain only; `MokListX` was rejected. Ways to close it are a
brainstorm in `design/ideas/replacement-chain.md`. **Port to the Ubuntu repo**: its README's
"a tampered ESP is inert" and its Evil Maid promise are wrong the same way.

## dnf hook: still to check on the VM (step 9)

The hook is built (`D_dnf_hook`, `D_orphan_uki_removal`, `R_dnf_actions_plugin`); verified in a
container only. On the snapshotted VM:

- Offline updates, GNOME Software's default: `dnf5 offline _execute` and PackageKit's libdnf5
  backend are unverified to run actions. If either skips them, an offline GRUB update leaves
  GRUB at `grubx64.efi` until the next dnf run; consider a `systemd` path or boot-time unit.
- How a hook failure shows in GNOME Software, which has no terminal.
- SELinux: that the hook, run from `dnf5daemon-server`, may write
  `/usr/lib/systemd/boot/efi/*.signed` and the ESP, and read `/etc/mok`.
- A real kernel update with `installonly_limit=3`: the new UKI built, the oldest one removed.
- `systemd-boot-update.service` (disabled on F45) never touches `grubx64.efi`; confirm it stays
  harmless if a user enables it.

## Akmods MOK

Fedora's `akmods` (NVIDIA etc.) creates its own MOK in `/etc/pki/akmods/` when used. Not
present on this VM. Decide whether to reuse it or keep a separate `/etc/mok` key. Check
whether the akmods key carries the module-signing-only EKU; if it does, shim will not accept
it for boot images and two keys are required (as with Ubuntu's DKMS MOK).

## Prior art (searched 2026-12-07)

No existing tool does MOK only + no firmware key changes + update-hook repair + read-only
`verify` on Fedora.

- [doug445/uki-secureboot-tooling](https://github.com/doug445/uki-secureboot-tooling):
  Mint/Fedora/Arch, systemd-boot + UKIs, kept in sync across kernel and DKMS updates; signs
  with an `sbctl` db key in firmware (against "never brick"); 0 stars; multi-distro.
- [jellyterra/fedora-secureboot](https://github.com/jellyterra/fedora-secureboot): own
  PK/KEK/db via `efi-updatevar`, a dracut UKI started straight from firmware, no
  systemd-boot, no update hooks; 4 commits.
- [sashisashi569/fedora-bootc-noctalia-sealed-image](https://github.com/sashisashi569/fedora-bootc-noctalia-sealed-image):
  the same shim → systemd-boot-as-`grubx64.efi` → MOK-signed UKI chain, but for bootc
  images.
- Guides with the same approach, useful as cross-checks:
  [Ortham, "Replicating Bitlocker on Fedora 40"](https://blog.ortham.net/posts/2024-05-13-secure-boot-linux/),
  [natterangell's gist](https://gist.github.com/natterangell/7b77d56c486eda45062d5dbf35a2f53b).

## Fedora upstream direction (watch)

The README's *Will Fedora make this unnecessary?* gives users the short version; update it when
anything below changes status.

- [Workstation encryption plan](https://discussion.fedoraproject.org/t/future-of-encryption-in-fedora-desktop-variants/80397)
  (2023): encrypted by default, with the key in the TPM bound to the boot chain's signatures,
  which depends on UKIs. [Ticket 136](https://forge.fedoraproject.org/workstation/tickets/issues/136)
  moved from Pagure to Forge in February 2026; its last update (October 2025) is btrfs fscrypt
  being upstreamed. There is no Change proposal yet.
- [OfficiallySignedSystemdBoot](https://fedoraproject.org/wiki/Changes/OfficiallySignedSystemdBoot):
  proposed for F46, not approved. systemd-boot signed with Fedora's shim-trusted key, an
  installer option to pick it over GRUB. If it ships, the fork's "sign systemd-boot and keep
  it at `grubx64.efi`" part can go; the MOK for locally built UKIs stays. The fork still has
  value either way: local UKIs, the distro-key gap, `verify`. Build that part so it can be
  removed cleanly.
- [BootLoaderUpdatesPhase1](https://fedoraproject.org/wiki/Changes/BootLoaderUpdatesPhase1):
  accepted for F44; see *Fedora packaging facts*.
- [GRUB for Confidential Computing](https://discussion.fedoraproject.org/t/f45-change-proposal-grub-efi-for-confidential-computing-self-contained/193574)
  (F45) and [Unified Kernel Support Phase 2](https://www.fedoraproject.org/wiki/Changes/Unified_Kernel_Support_Phase_2):
  Fedora-signed UKIs for cloud and confidential VMs; not applicable to a locally built
  initramfs. Unchecked; see `design/ideas/fedora-signed-ukis.md`, which also covers their
  signed add-ons on our own UKIs. Per [LWN](https://lwn.net/Articles/1086117/), FESCo leaned toward systemd-boot
  instead of the slim GRUB.

## Testing

- Unit tests: same BATS + bats-mock harness, in `podman run fedora:45`, stubbing `dnf`/`rpm`
  instead of `apt-get`/`dpkg`.
- Real boots: the development machine is itself a disposable Fedora 45 VM, and the user has
  decided experiments may run there directly. The fork's `AGENTS.md` invariant "never run
  `install` on the development host" must be rewritten to match. Take a VM snapshot before
  any `install`, `mokutil` or `efibootmgr` run.

## Suggested order

One commit per step; the user reviews each.

1. ~~Rename; rewrite `AGENTS.md`'s promises for Fedora, including the `/boot` promise.~~ Done.
2. ~~Doc cleanup: delete Ubuntu-only entries, rewrite the decided ones (`D_fedora_floor`,
   `D_no_rpm`, `D_container_tests`), mark the rest Ubuntu-sourced; drop Ubuntu-only README FAQ
   items and idea files.~~ Done. Code is untouched; the README's other Ubuntu parts change with
   the code steps.
3. ~~Switch kernel enumeration to `/usr/lib/modules/*/vmlinuz` in `rebuild-ukis`, `install`
   and `verify`.~~ Done. Before cherry-picking to the Ubuntu repo, check that Ubuntu's kernel
   packages ship `/usr/lib/modules/<ver>/vmlinuz` at all.
4. ~~Test harness on `fedora:45`: `run_tests`, CI, `dnf`/`rpm` stubs.~~ Done: `verify.bats` and
   `converge.bats` run on `fedora:45`; `install.bats` stays on `ubuntu:26.04`, since `install`
   refuses Fedora until step 5. The stubs move to the steps that port what they stub.
5. ~~Port `install`: `ID=fedora` / version check, `dnf`, `EFI/fedora`, packages, the cmdline
   trailing-space fix, the rescue plugin (decided: `dracut_rescue_image=no`), `EFI/BOOT`
   (decided: leave shim and fallback there, drop the third `cp`). Move `install.bats` to
   `fedora:45` and stub `dnf`; drop the Ubuntu run from `run_tests`.~~ Done. Also: steps 6
   (`apt install systemd-boot`) and 8 (delete "Linux Boot Manager") went, since no Fedora
   package runs `bootctl install`, and the rest renumbered; step 6, ESP permissions, now only
   checks; step 8, the hook, prints a warning until step 6 of this plan.
6. ~~dnf hook, including the removed-kernel UKI cleanup.~~ Done: a `libdnf5-plugin-actions`
   `post_transaction` line on every transaction, not a file trigger (`D_no_rpm`); the script
   lives in `root/` as `uki-restore` and is tested alone (`uki-restore.bats`) and through the
   real plugin (`install.bats` integration).
7. ~~Port `verify`: check 14 becomes the actions file naming the detected ESP plus `uki-restore`
   byte-identical to `root/`, and `libdnf5-plugin-actions` installed; check 11's UKI without a
   kernel is now the hook's job, so its remedy changes; checks for Type 1 entries, the rescue
   plugin; drop the
   `bootctl is-installed` gate check; `rpm` replaces `dpkg -s`, stubbed in `verify.bats`;
   `EFI/fedora` paths; drop the `EFI/BOOT/BOOTX64.EFI` checks (7, 9, 10), which shim now
   owns; the umask warning's remedy becomes the user, since `install` no longer edits fstab.~~
   Done. Also: a missing `bootctl` is a fix by hand, since `install` never installs
   `systemd-udev`; Type 1 entries are new check 17, a fix by hand; check 14 also fails when the
   actions plugin is switched off. Check 11's orphan stays the user's (`bootctl unlink`): one
   the hook left is a plain-`rpm` removal, the running kernel's, or another install's.
8. ~~Research the distro-key gap; record it as an `R_` entry plus a `D_` decision.~~ Done:
   restate, no `MokListX` (`D_evil_maid_scope`).
9. ~~First real run on a VM snapshot; record what actually happened in `research.md`.~~ Done
   2026-12-08: both runs and the MOK enrollment went through, the chain booted, `verify` passed
   (`R_shim_security2`). One surprise: systemd-stub appends `console=` on the VM, and Plymouth
   then shows text, not the splash (`R_stub_console`); `install`'s re-run no longer prompts over
   it (`D_cmdline_derivation`). The text-mode Plymouth stays as is: decided 2026-12-08 as a VM-only
   effect, nothing to change or document. `R_luks_tries` on systemd 262: three prompts at the
   default `tries=3`, the off-by-one is gone; the README's Ubuntu bug section and FAQ item went.

[BootLoaderUpdatesPhase1]: https://fedoraproject.org/wiki/Changes/BootLoaderUpdatesPhase1
