# Akmods MOK

**Status**: decided 2026-12-08: two keys. Ours signs boot images; akmods' key should be
narrowed to module signing, by an upstream fix rather than by `install`. Step 1 of the
*Plan* is done; step 2 is next.

**Problem**: Fedora's `akmods` (used by NVIDIA's driver and other third-party modules)
generates its own MOK, and RPM Fusion's Secure Boot guide has the user enroll it. Once
enrolled, that key can also sign boot images: it becomes a second key shim trusts for
systemd-boot and UKIs, and a non-root user can read its private key. The system stays safe as
long as no one enrolls akmods' key, which only a machine running NVIDIA's or another akmods
module needs.

## Facts (to graduate into an R_ entry in `research.md`)

- **[verified 2026-12-08, `fedora:45` container, akmods-0.6.2-14.fc45]** `akmods.service`
  pulls in `akmods-keygen@.service`. That service runs `kmodgenca -a`, but only when
  `/etc/pki/akmods/certs/public_key.der` or `private/private_key.priv` is missing. The key is
  RSA 4096, valid 10 years, with no passphrase. `cacert.config` is rebuilt from the RPM's
  `cacert.config.in` on every run, and that template's extensions are `CA:FALSE` and
  `keyUsage = digitalSignature`, with no `extendedKeyUsage`. akmods never calls `mokutil`;
  the user enrolls the key by hand.
- **[verified, same]** The private key is `root:akmods 0640`. `akmods` builds the kmod SRPM
  through `runuser … akmods`, and kmodtool signs the modules inside that build
  (`%__kmodtool_signmodules_privkey`, overridable per `macros.kmodtool`). So the vendor's
  build scripts run as a user that can read the key.
- **[src, rhboot/shim 70f6c63, `verify.c`]** `check_db_cert_in_ram` skips every `db` or MOK
  certificate whose EKU contains `1.3.6.1.4.1.2312.16.1.2` (`verify_eku`), so shim never
  verifies a boot image with such a key. This upgrades `R_dkms_mok`'s **[docs]**.
- **[verified 2026-12-08, VM: Fedora 45 Cloud 1.4, OVMF Secure Boot with Microsoft keys,
  shim-x64-16.1-7, kernel 7.2.11-300.fc45]** Test of step 1, using akmods' default key and a
  variant made by adding the module-only EKU to `cacert.config.in`. Both keys were enrolled
  offline with `virt-fw-vars --add-mok` under shim's GUID:
  - Before any user key is enrolled, `mokutil --list-enrolled` already lists shim's vendor
    certificate, Fedora's `fedoraca` CA (`CA:TRUE`, SHA1 `2b:b0:10:e2:…:1f:68`).
  - Every MOK, `fedoraca` included, lands in `.platform`, and `.machine` stays empty; the
    host kernel has `CONFIG_INTEGRITY_CA_MACHINE_KEYRING_MAX=y`. Fedora still checks module
    signatures against `.platform`: a module signed by either key loads. An unsigned module,
    or one signed by a key never enrolled, is rejected ("Loading of module with unavailable
    key is rejected").
  - Shim boots `systemd-bootx64.efi` signed by akmods' default key; its menu appears. The same
    binary signed by the module-only variant gets "Verification failed: (0x1A) Security
    Violation", then "start_image() returned Security Policy Violation"; after a keypress on
    each dialog, the firmware moves on to the next boot entry.
  - How the test ran: a boot entry for `shimx64.efi` whose optional data names the binary.
    Shim takes that path only if it ends in a NUL or a space (`split_load_options` in shim's
    `load-options.c`), and `efibootmgr -u` writes neither, so the path needs a trailing
    space.

## Consequence

On a powered-off machine nothing changes: both keys sit on the encrypted root. On a running
system, an attacker who compromises the `akmods` user, without root, gets a key that can sign
a UKI or systemd-boot. With a later write to the ESP they can then alter the installed chain
in place. **The installed chain cannot be altered** rules that out, and it is harder to
notice than the replacement chain `D_evil_maid_scope` accepts. Reusing one key for both jobs,
in either direction, would put our boot key within reach of that user, hence two keys.

## Plan (one commit per step, review between)

1. **Done.** **VM test** on a throwaway Fedora 45 VM, QEMU + OVMF with Secure Boot on the host:
   (a) shim refuses systemd-boot or a UKI signed by a module-only key enrolled as a MOK;
   (b) the Fedora kernel loads a module signed by that key, and which keyring holds the key;
   (c) what `mokutil --list-enrolled` shows besides user MOKs (shim's vendor certificate?),
   which the `verify` check in step 4 must not flag. Test (b) decides whether the upstream fix
   works.
2. **Upstream bug** against akmods (`https://bugz.fedoraproject.org/akmods`): add
   `extendedKeyUsage = codeSigning, 1.3.6.1.4.1.2312.16.1.2` to `cacert.config.in`, as
   Ubuntu's `shim-signed` does. Claude drafts it; the user files it.
3. **Record** what was learned:
   - an R_ entry for the facts above;
   - a `D_` entry: why two keys; why we don't make our own module-only key for akmods (the
     maintainer's machines run no NVIDIA and can wait for upstream); why we don't regenerate
     akmods' key (`install` edits no file it does not own);
   - a README section for users of NVIDIA or other akmods modules: what enrolling akmods'
     key costs, and how to generate it module-only before enrolling until upstream ships the
     fix.
4. **`verify` check**: warn about every enrolled MOK that lacks the module-only EKU, other
   than ours and shim's vendor certificate (`fedoraca`, found in (c)). Then delete this file; the bug link moves into the `D_`
   entry.
