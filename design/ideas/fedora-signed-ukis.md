# Fedora-signed UKIs

**Status**: to check, opened 2026-12-08. Only the package facts below are verified.

**Problem**: Fedora ships UKIs it builds and signs itself (`kernel-uki-virt`, [Unified Kernel
Support Phase 2]). The README says they target VMs and do not apply to a laptop. That is
unchecked. Two other questions matter more than whether they could replace our UKIs:

- What happens when a user installs one next to this setup.
- Whether Fedora-signed add-ons let someone who can write the ESP change what our own MOK-signed
  UKI boots.

## Known (verified 2026-12-08, `dnf repoquery` in `fedora:45`)

- `kernel-uki-virt` ("Prebuilt default unified kernel image for virtual machines") is built for
  every kernel, `7.3.8-300.fc45` now. It ships the UKI as
  `/lib/modules/<ver>/vmlinuz-virt.efi`, plus `.vmlinuz-virt.efi.hmac`, `System.map`, `config`
  and a ghost `/boot/efi/EFI/Linux/*-<ver>.efi`.
- `kernel-uki-virt-addons` ("Prebuilt default unified kernel image addons for virtual
  machines") ships Fedora-signed add-ons in
  `/lib/modules/<ver>/vmlinuz-virt.efi.extras.optional/`: `crashkernel-{default,192M,256M,512M,1G,1536M,2G}`,
  `debug`, `fips-enable`, `fips-disable` and `systemd-volatile-overlay`, each
  `*-virt.fedora.x86_64.addon.efi`.

## 1. Fedora-signed add-ons on our own UKI (security; check first)

systemd-stub loads `*.addon.efi` from `EFI/Linux/<uki>.efi.extra.d/` and from `loader/addons/`
on the ESP, and applies their `.cmdline`. If it verifies them against anything shim trusts, as
its docs suggest, a Fedora-signed add-on dropped next to our MOK-signed UKI extends that UKI's
command line. The ESP is unencrypted and the add-on is not from the encrypted root, which breaks
**The installed chain cannot be altered**: our UKI, our signature, someone else's arguments.

- Read systemd-stub's source (262) for how an add-on is verified: through shim's verify
  protocol, `LoadImage`, or the UKI's own key. Does it accept an add-on signed with a different
  key than the UKI's?
- Extract each add-on's `.cmdline` (`ukify inspect`, `objcopy -O binary --only-section=.cmdline`)
  and work out the worst it can do to a LUKS-root laptop. `systemd.volatile=overlay` and the
  `debug` add-on come first: does any of them start a shell, log the passphrase, or skip the
  unlock?
- On the VM snapshot: copy one add-on into our UKI's `.extra.d/`, boot, and read
  `/proc/cmdline`.
- Can the stub be told to ignore add-ons? Look for a ukify or `uki.conf` option, a `.profile`,
  or the stub's own setting. If not, can `verify` flag any `*.addon.efi` on the ESP?
- Do the same for the stub's other ESP sidecars: `*.cred`, `*.sysext.raw` and `*.confext.raw`
  in `.extra.d/` and `loader/`. Is an unencrypted credential accepted? Is a sysext's verity
  signature required in the initrd?
- If the hole is real, it is an `R_` entry, a `D_evil_maid_scope` rewrite or a new `verify`
  check, and a line in `design/ideas/replacement-chain.md`. It also applies to the Ubuntu repo.

## 2. `kernel-uki-virt` installed next to this setup

- `kernel-install add` gets `vmlinuz-virt.efi`. Does `60-ukify.install` rebuild it, or skip it
  as already a UKI? Does `90-uki-copy.install` then copy Fedora's UKI over our MOK-signed UKI of
  the same version (both `<token>-<ver>.efi`)? Either result changes what boots.
- `uki-restore` removes a UKI whose `/usr/lib/modules/<ver>/vmlinuz` is gone. Does
  `kernel-uki-virt` pull in `kernel-core`? If not, the hook deletes Fedora's UKI after every dnf
  run.
- Do `verify` check 11 (UKI ↔ kernel), check 15 (sort order) and `rebuild-ukis` agree on such a
  kernel? `rebuild-ukis` only enumerates `vmlinuz`.
- Decide: should `install` refuse it, `verify` warn about it, or both live side by side?

## 3. Could they replace our locally built UKIs?

If yes, the MOK would only sign systemd-boot. With [OfficiallySignedSystemdBoot], no MOK at all.

- Initrd: extract `.initrd` and run `lsinitrd`. Is `systemd-cryptsetup` there, and LUKS2 with
  Argon2id? Are there real-hardware drivers (NVMe, AHCI, USB HID, i915/amdgpu for Plymouth), or
  only virtio?
- Root: is there a `.cmdline`? Under Secure Boot the stub ignores the boot loader's command line,
  so root must come from the UKI, an add-on, a credential, or the GPT auto-generator. Fedora's
  default root partition has type "Linux filesystem", not the Discoverable Partitions root type.
  Does an encrypted root need `rd.luks.uuid`?
- The keyboard layout at the passphrase prompt: a generic initrd has no host `vconsole.conf`.
- Boot it on the VM snapshot from systemd-boot, with Fedora's default disk layout.

## 4. As a replacement-chain item

A Fedora-signed UKI in `EFI/Linux/` boots through our own systemd-boot, since shim trusts
Fedora. Its initrd is Fedora's, so it is no fake prompt on its own. Combined with the sidecars in
1 it could be one. Check, and add it to `R_shim_trust_sources`' list if so.

## Sources

- [Unified Kernel Support Phase 2]
- [OfficiallySignedSystemdBoot]
- systemd-stub(7), ukify(1), kernel-install(8), systemd 262

[Unified Kernel Support Phase 2]: https://fedoraproject.org/wiki/Changes/Unified_Kernel_Support_Phase_2
[OfficiallySignedSystemdBoot]: https://fedoraproject.org/wiki/Changes/OfficiallySignedSystemdBoot
