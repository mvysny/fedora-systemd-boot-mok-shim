# TPM2 auto-unlock that survives UKI rebuilds

**Status**: not supported today; design work needed. The user-facing limitation is stated in
a README FAQ entry, and the mechanics are researched in NOTES.md under "TPM2 unlock vs. UKI
rebuilds: the PCR binding dilemma".

**Problem**: users reasonably want the disk to unlock without typing a passphrase, sealed to
the TPM so it only unlocks on *this* machine booting *this* verified boot chain. On this
setup, the obvious way to do that is either useless or fragile:

- **Bind no PCRs** — which is what a bare `systemd-cryptenroll --tpm2-device=auto` does on
  systemd ≥ 258 (Ubuntu 26.04 ships 259). It survives UKI rebuilds, but the TPM unseals for
  *anything* that boots. That defeats the entire point of this project: the Evil Maid boots
  her own image, or the same system with Secure Boot off, and the TPM hands over the key.
  "Attacker must know the passphrase" becomes "attacker must be able to press the power
  button".
- **Bind PCR 4 and/or 11** — which does protect the boot chain, but both change whenever the
  UKI changes. Every `./rebuild-ukis` invalidates the enrollment, and a rebuild is the
  standard remedy for anything baked into a UKI. Worse, the failed TPM2 attempt also eats
  one of the crypttab `tries` on the way down to the passphrase prompt (see NOTES.md,
  "Every configured credential eats a try before the human is asked"), so the fallback
  budget shrinks exactly when the fallback is needed.

**Idea**: bind to a **signed PCR policy** instead of to literal measured values. ukify signs
the *expected* PCR 11 values at UKI build time with a dedicated keypair; cryptenroll binds
the LUKS keyslot to that public key. A newly built UKI then carries its own pre-authorized
policy signature, so rebuilds need no re-enrollment and the boot chain stays measured.

## The pieces that already exist

Both halves are shipped on Ubuntu 26.04 — nothing needs to be invented, only wired up.

**Enrollment side** (`systemd-cryptenroll`, verified in `src/cryptenroll/cryptenroll.c`):

- `--tpm2-public-key=` / `--tpm2-public-key-pcrs=` — bind to a public key rather than to
  measured values. When the PCR list is omitted it defaults to PCR 11
  (`arg_tpm2_public_key_pcr_mask = INDEX_TO_MASK(TPM2_PCR_KERNEL_BOOT)`), which is exactly
  the PCR systemd-stub measures the UKI's sections into.
- `--tpm2-with-pin=` — orthogonal, and worth offering alongside. Note the PIN prompt runs in
  its own unbounded loop inside `crypt_activate_by_token_pin_ask_password()`, so `tries=` has
  never governed it.
- `--tpm2-pcrlock=` — the alternative policy mechanism, worth evaluating against the signed-
  key approach.

**Build side** (`ukify` 259.5, from its own `--help`): `--pcr-private-key`,
`--pcr-public-key`, `--pcr-certificate`, `--phases`, `--pcrpkey`, `--pcrsig`, `--pcr-banks`,
`--sign-profile`, `--join-pcrsig`. In `/etc/kernel/uki.conf` these are `PCRPKey=`, `PCRSig=`,
`PCRBanks=`, plus `[PCRSignature:NAME]` sections with `PCRPrivateKey=`, `PCRPublicKey=`,
`PCRCertificate=`.

## What the design work actually is

1. **A second keypair, and where it lives.** The PCR-signing key is distinct from the MOK
   used to sign the UKI itself. It needs a home (`/etc/mok/` alongside the MOK? a sibling
   directory?), permissions, and a story for what happens if it is lost. Decide whether
   `install` generates it unconditionally or only on opt-in — this feature must not become
   mandatory, since a plain passphrase setup is the safe default.
2. **`uki.conf` integration.** `60-ukify.install` reads `uki.conf`; adding a
   `[PCRSignature:...]` section means every subsequent `kernel-install add` signs PCR
   policies automatically. Confirm the plugin passes these through and that a UKI built
   without them still boots (graceful degradation for existing installs).
3. **`--phases` selection.** Decide which boot phases to sign for. Signing too few makes the
   policy fail at unlock time; signing too many weakens what the measurement proves. This
   needs actual testing, not a guess.
4. **Enrollment flow.** Almost certainly a separate opt-in script rather than part of
   `install`, since it touches LUKS keyslots — the highest-consequence thing in the whole
   project. A mistake here is unbootable-and-unrecoverable, not merely unbootable.
5. **Recovery story.** A TPM2 keyslot must never be the *only* one. Keep the passphrase
   keyslot, and document that clearly. Also decide the interaction with `tries=`: if TPM2 is
   enrolled, `tries=0` becomes close to mandatory, because the TPM attempt burns an
   iteration whenever it fails.
6. **`verify` coverage.** Check that a TPM2-enrolled volume still has a passphrase keyslot,
   that the enrollment is not the unrestricted-empty-policy kind, and that the UKI actually
   carries a `.pcrsig` section.
7. **What still breaks the policy.** A firmware update moves PCR 0/2, a Secure Boot DB update
   (fwupd) moves PCR 7, `mokutil` changes move PCR 14. Signing PCR 11 sidesteps UKI churn but
   not everything — enumerate what remains and make sure each one degrades to a passphrase
   prompt rather than to a brick.

## Open questions

- Is `--tpm2-pcrlock=` a better fit than the signed-key path for a single-machine,
  admin-managed setup? It trades a keypair for a generated policy file that must be
  regenerated on component changes — possibly a wash, possibly simpler.
- Does binding PCR 11 alone give a meaningful guarantee here, given that shim → systemd-boot
  → UKI is already signature-verified under Secure Boot? Arguably PCR 11 is the *right* and
  sufficient anchor precisely because it measures the UKI's contents. Worth reasoning through
  properly before building anything, since it decides how much of the above is needed.
- Ubuntu ships its own TPM-backed FDE story (snapd-based, for its own installer path). Check
  whether it becomes reusable here rather than maintaining a parallel mechanism — the same
  "wait for Ubuntu, then reuse their mechanism" logic as
  [[migrate-boot-off-btrfs]].
