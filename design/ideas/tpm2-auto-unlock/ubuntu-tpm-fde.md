# What Ubuntu's own TPM-FDE binds to, and how it fails on `dbt` firmware

*Research backing [`../tpm2-auto-unlock.md`](../tpm2-auto-unlock.md). Background for the
design work, not spec — researched 2026-08-25. Verified platform behaviour belongs in
`research.md`; what lives here is the sourcing and reasoning behind the design choices, and it
dies with the idea.*

## What Ubuntu 26.04's TPM-FDE actually binds to

Ubuntu's TPM-FDE is **not** `systemd-cryptenroll`. It is snapd driving Canonical's own
[`canonical/secboot`](https://github.com/canonical/secboot) library, sealing to a TPM2 policy
built from `secboot/efi` PCR profiles. Reading the source rather than the marketing page:

`snapd/secboot/secboot_tpm.go` builds the profile with, at minimum:

```go
options = append(options,
    sb_efi.WithAllowSecureBootUserMode(),
    sb_efi.WithSecureBootPolicyProfile(),   // PCR 7
    sb_efi.WithBootManagerCodeProfile(),    // PCR 4
    sb_efi.WithSignatureDBUpdates(updateDB...),
)
```

plus `WithKernelConfigProfile()` → **PCR 12** (`kernelConfigPCR tpm2.Handle = 12` in
`efi/efi.go`), which on Ubuntu Core also binds the model assertion and the initrd phase.

The newer `preinstall.WithAutoTCGPCRProfile()` path picks the set adaptively, and its logic is
the interesting part. **PCR 7 is always included.** Then:

- **PCR 4 and PCR 2 are added unless the active Secure Boot CA is trusted** for boot code /
  addon drivers respectively. The trust table (`efi/preinstall/profile.go`) explicitly
  **distrusts the Microsoft UEFI CA 2011 for both** — *"we know it signed boot code that
  doesn't meet our requirements for FDE"*. So on any ordinary Ubuntu machine booting a
  2011-CA-signed shim, **PCR 4 and PCR 2 are both in the policy**, and PCR 4 moves on every
  bootloader or UKI change.
- **PCR 0** is added when locking to platform firmware is requested, or automatically as a
  partial discrete-TPM reset-attack mitigation (`RequestPartialDiscreteTPMResetAttackMitigation`)
  — the code comments call this *"additional PCR fragility"* in as many words.
- **PCR 1/3/5** are reachable only through options that the code marks *"currently unsupported
  and will result in an error"*.

That last point matters more than it looks. There *is* a documented fallback for when PCR 7
can't be used (`PCRProfileOptionPermitNoSecureBootPolicyProfile`), and it requires PCRs
0,1,2,3,4,5 — but PCRs 1, 3 and 5 have no implementation, so the fallback path runs straight
into `newUnsupportedRequiredPCRsError`. **When PCR 7 is unusable on Ubuntu today, there is no
working degraded mode — the setup just fails.** That is the mechanism behind "the installer
refuses to proceed".

Two further things worth knowing before treating Ubuntu's implementation as a model:

- Ubuntu's boot chain for TPM-FDE is **shim → GRUB → `kernel.efi` (a UKI)**, with shim, GRUB
  and the kernel delivered as **snaps** and the GRUB config supplied by snapd. Choosing TPM-FDE
  at install time therefore switches the machine to a snap-managed boot stack: `boot-managed-by-snapd`
  conflicts with `linux-image-*` debs, so **deb kernels and self-built UKIs are off the table**.
  That is a very different system from what this project builds, and it is why "just reuse
  Ubuntu's mechanism" is not a drop-in option here.
- Resealing on update is snapd's job, and it is only possible *because* snapd controls every
  measured component. This project cannot borrow that property without borrowing the whole
  snap boot stack.

**Sources**: [snapd `secboot/secboot_tpm.go`](https://github.com/canonical/snapd/blob/master/secboot/secboot_tpm.go),
[secboot `efi/preinstall/profile.go`](https://github.com/canonical/secboot/blob/master/efi/preinstall/profile.go),
[Ubuntu security docs — Full disk encryption](https://documentation.ubuntu.com/security/security-features/storage/encryption-full-disk/),
[Canonical: TPM-backed FDE is coming to Ubuntu](https://ubuntu.com/blog/tpm-backed-full-disk-encryption-is-coming-to-ubuntu),
[bare.systems: Enabling Ubuntu's TPM encryption switches you to a snap kernel](https://bare.systems/posts/ubuntu-tpm-snap/).

## The known Ubuntu 26.04 failure: `PCR_UNUSABLE` on firmware with `dbt`

The most-reported TPM-FDE failure on 26.04 is verbatim:

```
PCR_UNUSABLE: error with secure boot policy (PCR7) measurements: generating secure boot
profiles for systems with timestamp revocation (dbt) support is currently not supported
```

This is not a heuristic guess — it is a hard `return errors.New(...)` in
[`efi/preinstall/check_pcr7.go`](https://github.com/canonical/secboot/blob/master/efi/preinstall/check_pcr7.go):

```go
if osIndicationsSupported&efi.OSIndicationTimestampRevocation > 0 {
    // Timestamp verification relies on another database (dbt) which we currently don't support
    // in WithSecureBootPolicyProfile(). It's theoretically possible we might see this in the
    // wild and might have to add support for it in the future.
    return nil, errors.New("generating secure boot profiles for systems with timestamp revocation (dbt) support is currently not supported")
}
```

secboot walks a fixed configuration list — `SecureBoot`, `PK`, `KEK`, `db`, `dbx` — with a
`// TODO: Add optional dbt / SPDM in the future.` next to it. Firmware that merely *advertises*
`dbt` support in `OsIndicationsSupported` is rejected outright; the database does not need to
contain anything.

Reported on Framework 16 (AMD), Framework 13 (AMD 7040 and 12th-gen Intel), ASUS NUC13ANK,
Lenovo LOQ, ASRock Industrial and others. There is **no BIOS workaround** — `dbt` is a firmware
property, not a setting. Users' options were classic LUKS-with-passphrase or reverting to 24.04.
A sibling check rejects OS-recovery (`dbr`) firmware the same way, and a third reports
*"generating profiles for PCR 1 is not supported yet"*.

Related `PCR_UNUSABLE` variants seen in the wild come from event-log shape rather than firmware
features — e.g. *"unexpected `EV_EFI_BOOT_SERVICES_APPLICATION` event … after already seeing a
verification event during the OS-present environment"* (secboot issue #517), which is a
boot-from-USB artifact.

**Sources**: [secboot `check_pcr7.go`](https://github.com/canonical/secboot/blob/master/efi/preinstall/check_pcr7.go),
[secboot issue #517](https://github.com/canonical/secboot/issues/517),
[Framework community: Ubuntu 26.04 hardware-backed encryption](https://community.frame.work/t/ubuntu-26-04-hardware-backed-encryption/82110),
[Ubuntu Discourse: TPM on 26.04 testing](https://discourse.ubuntu.com/t/tpm-on-26-04-testing/74679).
