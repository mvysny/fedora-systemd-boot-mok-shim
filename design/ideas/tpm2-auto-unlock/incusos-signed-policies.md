# IncusOS: PCR 4 is their fallback, and signed policies are their conclusion

*Research backing [`../tpm2-auto-unlock.md`](../tpm2-auto-unlock.md). Background for the
design work, not spec — researched 2026-08-25. Verified platform behaviour belongs in
`research.md`; what lives here is the sourcing and reasoning behind the design choices, and it
dies with the idea.*

## Correction on IncusOS: PCR 4 is their *fallback*, not their preference

The claim that IncusOS *"explicitly chose not to rely on PCR7 … opting for PCR4 instead"* is
close but backwards in emphasis. Their actual policy is **PCR 7 + PCR 11**, and after
**CVE-2026-32606** (`GHSA-wj2j-qwcf-cfcc`, "LUKS encryption bypass due to insufficient TPM
policy") also **PCR 15**. PCR 4 appears only *"when running without UEFI Secure Boot"*.

The PCR 4 path comes from [issue #707](https://github.com/lxc/incus-os/issues/707), a
TPM-**only** boot mode for hardware that cannot do Secure Boot properly — Cisco UCS servers with
a binary on/off switch and no way to enroll keys. There, they *"rely on TPM PCR4 which includes
measurements of the boot entry, bootloader and UKI"*, locking to **PCR 4 + PCR 11**, and the
issue calls this **"degraded boot security"** outright. The predictability quote is real —
*"being able to use this in policy requires our ability to predict future values for that
register which should be possible by combining what we know about our updates along with the TPM
log"* — but it is about making the fallback workable, not about preferring PCR 4 on its merits.

Two genuinely valuable things do come out of IncusOS, though:

1. **PCR 15 as a phase gate.** The CVE was that PCR 7 + PCR 11 let the TPM *"release the key to
   the booted system rather than just from the initrd part of the signed kernel image (UKI)"* —
   so an attacker could swap in their own encrypted root, boot it (Secure Boot still passes,
   because the UKI is untouched), and have the initrd hand over the real disk's key. Binding to
   an **uninitialized PCR 15** means *"only the initrd will be able to automatically decrypt the
   partitions"*; once `systemd-cryptsetup` extends PCR 15, the policy no longer matches. **If
   this project ever ships TPM2 unlock, this is a required ingredient, not a nice-to-have** — and
   `systemd`'s equivalent is binding to PCR 11's `enter-initrd` boot phase.
2. **[Issue #792](https://github.com/lxc/incus-os/issues/792) reaches the same conclusion this
   idea file already did**: PCR fragility is solved by **authorized (signed) policies** —
   *"policies that can change, but they are validated by a signature … the TPM2 can validate the
   signature using the public part, and unseal the secret using the PCRs values stored in the new
   policy"* — citing openSUSE's approach and the **`pcr-oracle`** tool, which predicts future PCR
   values and seals under them. `pcr-oracle` is worth evaluating alongside `ukify --pcr-private-key`
   and `systemd-cryptenroll --tpm2-pcrlock=`.
