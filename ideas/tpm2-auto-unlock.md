# TPM2 auto-unlock that survives UKI rebuilds

**Status**: not supported today; this file stays **open**. **No design showstopper** as of
2026-08-25. The current proposal — signed PCR policy, mandatory PIN, Secure Boot gating, and
key rotation as the revocation story — is settled (see "Current solution proposal" below); the
exact PCR set and `--phases` selection are still open, and what else remains is hardware
verification rather than design. The
user-facing statement lives in the README chapter "TPM2 and this setup". Verified mechanics are
in NOTES.md under "TPM2 unlock vs. UKI rebuilds: the PCR binding dilemma", "TPM2 PIN:
hardware-enforced, but the prompt's trustworthiness comes from Secure Boot", and "What a TPM2
keyslot does on a UKI it was not enrolled against".

**Three things to carry away before reading further**, because each overturns an intuition:
Secure Boot gates *execution* while PCR 11 only gates *key release*; the PIN prompt is not
evidence that the enrolled UKI is running; and a passphrase prompt where you expected a PIN is
an operational anomaly, never tamper-evidence to act on.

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

## Current solution proposal (settled 2026-08-25)

Not a finished spec — this file stays open — but these three are settled, and re-opening them
should require a new argument rather than a fresh preference:

1. **Signed PCR policy, not literal PCR binding.**
2. **A PIN is mandatory**, and enrollment/`verify` are **gated on Secure Boot being enabled**.
3. **Revocation is handled by rotating the PCR signing key on demand** — deliberately, when
   there is a reason (a kernel CVE worth locking out, a suspected compromise, a yearly
   hygiene pass), not on Ubuntu's kernel release cadence.

Still open, and genuinely so: **the exact PCR set** (PCR 11 alone, or PCR 11 signed plus PCR 12
literal), `--phases` selection, and whether `--tpm2-pcrlock=` is a better fit than the
signed-key path.

### Why literal binding lost, precisely

Literal binding is attractive: no second keypair, no `uki.conf` integration, no `--phases`
decision, and a *stronger* security property — exactly one UKI unlocks, so downgrade to an
older signed UKI is blocked by construction. It was seriously considered and rejected on one
structural fact:

**A TPM2 keyslot's `authPolicy` digest bakes the PCR values in at creation.** Change PCR 11 and
you must create a *new* sealed object — and creating a PIN-protected one takes the PIN as
input, because the PIN *is* its authValue. There is no "keep the authValue, swap the policy"
operation in the TPM. So literal binding means **the PIN is re-enrolled on every kernel
update**, roughly monthly, forever, each time rewriting a keyslot on the live encrypted volume.

| | Literal PCR 11 | Signed PCR policy |
|---|---|---|
| PIN typed at boot | every boot | every boot |
| **PIN re-enrolled** | **every kernel update (~monthly)** | **once, ever** |
| Passphrase typed | ≥once per kernel update | never, in normal operation |
| LUKS keyslot writes | ~monthly, forever | one, at install |
| Older/other UKI | blocked (passphrase) | unlocks, if signed by your key |
| Extra keypair | none | one, unencrypted on root like `MOK.key` |
| Design complexity | low | moderate |

Two escape routes exist and both are worse:

- **Store the secrets and automate it.** `systemd-cryptenroll` accepts `$NEWPIN` (or the
  `cryptenroll.new-tpm2-pin` credential) and `$PASSWORD` / `cryptenroll.passphrase`, so an
  unattended `tpm2-reenroll` is buildable — but only by keeping **both the PIN and the LUKS
  passphrase** in files on the encrypted root. That is not circular (reading them needs the
  disk key, which needs them), so it is not the ESP disaster; the problem is specific to the
  passphrase. It is the permanent recovery secret, the one thing in this design that never
  leaves the owner's head, and filing it converts *"attacker got root once"* into *"attacker
  holds the credential that outlives every remediation"*. Not worth saving a monthly prompt.
- **Re-enroll manually each month.** Honest, no stored secrets — but a recurring keyslot write
  plus two prompts, on a cadence the user did not choose. Features with monthly chores get
  disabled, and a disabled feature protects nothing.

So: **"the PIN is enrolled exactly once, ever" is the property the signed policy buys**, and it
is a better argument for it than the promptless-`apt` one. The keyslot is never rewritten; new
UKIs are authorized by signature, so the sealed object — and with it the PIN — is created at
install and never touched again.

### Not all literal binding is equal

Worth stating so this decision is not over-generalised: literal binding is only a problem for
PCRs that **change**. Binding PCR 12 literally to its *unextended* value is stable across UKI
rebuilds by construction — nothing extends it on a normal boot — so it does **not** reintroduce
re-enrollment. "Signed policy for PCR 11, literal binding for PCR 12" is a coherent
combination, and `tpm2_build_sealing_policy()` handles the two in independent blocks. That is
why the exact PCR set is still an open question rather than a settled consequence of this
decision.

## A PIN is required, not optional — and it is not a substitute for PCR binding

*Added 2026-08-25, after working through the phishing case. Mechanics are verified in NOTES.md,
"TPM2 PIN: hardware-enforced, but the prompt's trustworthiness comes from Secure Boot".*

`systemd-cryptenroll --tpm2-with-pin=yes` is a genuine security boundary rather than a
userspace nicety: the PIN becomes the **authValue of the sealed object**, and systemd
deliberately leaves `TPMA_OBJECT_NODA` off so the TPM's dictionary-attack counter throttles
guessing (`tpm2-util.c`: *"If protected by PIN, a user-selected low-entropy password, enable
DA protection"*). The blob is `fixedTPM|fixedParent` under the SRK, so it cannot be attacked
off-chip at all. That is why a short PIN is defensible where a short passphrase would not be.

But a PIN and a PCR policy defend against **different attacks**, and neither covers the
other's gap:

| Enrollment | Evil Maid boots her own UKI | Result |
|-----------|------------------------------|--------|
| PIN only, no PCRs | Her initrd prompts, you type the PIN | **Unsealed.** The policy is `PolicyAuthValue` alone; the TPM has no idea *what* is asking |
| PCR 11 only, no PIN | Her UKI has different section hashes → different PCR 11 | Not unsealed — but see the Secure Boot hole below |
| PCR 11 + PIN | She can still render a pixel-perfect `Please enter TPM2 PIN:` and **harvest** it; the unseal fails on PCR 11 | Not unsealed *this* boot — but she now has the PIN, and on a second visit with the genuine UKI restored, PCR 11 matches and the PIN works |

So the honest statement is: **PCR 11 makes the policy meaningful; Secure Boot makes the
prompt trustworthy.** PIN + PCR 11 is only sound because shim + MOK stop the attacker's UKI
from running in the first place — there is then no fake prompt to phish. The PIN's own
contribution is that it removes "attacker must be able to press the power button" as a win
condition, and downgrades every Secure-Boot-off path from *instant* compromise to *requires a
second visit*.

### The Secure Boot hole is bigger than phishing

PCR 11 does **not** measure Secure Boot state — that is PCR 7, which this design deliberately
does not bind (see the appendix). A PCR-11-only policy is therefore blind to Secure Boot
having been switched off. And with Secure Boot off, the attacker does not even need her own
UKI:

`systemd-stub` suppresses an externally supplied kernel command line **only** when Secure Boot
is enabled and the UKI carries a baked-in `.cmdline` (`src/boot/stub.c`). With Secure Boot off
it honours the passed cmdline and measures it into **PCR 12**, not PCR 11. So she boots the
*genuine, untouched, MOK-signed* UKI — PCR 11 matches exactly — with `init=/bin/sh` appended:

- **without a PIN**: the TPM unseals automatically → root shell on an unlocked disk. Total
  bypass, no tampering, nothing to notice afterwards.
- **with a PIN**: she still has to phish it first. This is the single clearest argument for
  making the PIN mandatory rather than optional.

Two consequences for the design:

1. **Gate the whole feature on Secure Boot.** Enrollment must refuse on a machine with Secure
   Boot disabled, and `verify` must fail if TPM2 is enrolled while Secure Boot is off. The
   README's firmware-password recommendation stops being "further hardening" and becomes a
   prerequisite: without it, switching Secure Boot off is a menu entry.
2. **Consider binding PCR 12 to its unextended value**, alongside the signed PCR 11 policy —
   the same trick IncusOS uses with an uninitialized PCR 15. In this setup nothing extends
   PCR 12 on a normal boot (no addons, no non-default profile, cmdline baked into the UKI and
   measured into 11 as a section), so a literal binding to the all-zero value costs nothing
   and stays stable across UKI rebuilds — while catching cmdline injection, ESP-dropped
   `.cmdline`/dtb/ucode addons, and the SMBIOS `io.systemd.stub.kernel-cmdline-extra=` path
   (which is *not* gated on Secure Boot at all). `systemd-cryptenroll` accepts a literal
   `--tpm2-pcrs=12` and a signed `--tpm2-public-key-pcrs=11` in the same enrollment. **Verify
   empirically that PCR 12 really is unextended on a production boot before relying on this.**

### What the PIN costs operationally — and what it does *not* interrupt

Three worries that look like showstoppers and are not. All checked against systemd v259.5
(`src/cryptsetup/cryptsetup.c`, `src/shared/ask-password-api.c`, `src/boot/stub.c`).

**The PIN does not need re-registering after a UKI rebuild.** The PIN is the authValue of the
sealed object inside the **LUKS2 keyslot**; it is not part of the UKI and no UKI operation
touches it. What a rebuild moves is PCR 11 — which is precisely what the signed PCR policy
exists to absorb. Even in the naive literal-PCR variant, the thing you would re-run is
`systemd-cryptenroll` (an admin step, authenticated with the *passphrase*), not a PIN
re-registration.

**`apt dist-upgrade` never prompts for the PIN.** The PIN is consumed in exactly one place:
`systemd-cryptsetup` in the initrd, unlocking the root volume at boot. The upgrade path is
`dpkg` → `kernel-install` → `ukify` → `sbsign`, which never opens a LUKS volume. The prompt
appears on the *next boot*, once, in place of the LUKS passphrase prompt the user already
types today — a shorter secret, not an extra one.

**The real promptless-ness hazard is the other key.** `kernel-install` runs unattended inside
`apt`, so the **PCR signing key must be readable without a passphrase**, exactly like
`/etc/mok/MOK.key` is today (mode `0600`, unencrypted, root-only). A passphrase-protected PCR
key would genuinely block `apt dist-upgrade` on a prompt. Design item 1 should say so
explicitly.

**Can the PIN be supplied from a file instead of typed?** Technically yes — and it must not
be. `ask_password_auto()` reads the `cryptsetup.tpm2-pin` **credential** before prompting
(`read_credential()`, i.e. `$CREDENTIALS_DIRECTORY/cryptsetup.tpm2-pin`), and the plugin path
additionally accepts a `$PIN` environment variable (that is what the `headless` option's
*"Use the '$PIN' environment variable"* message refers to). But in the initrd, before the root
volume is open, the only place such a file can live is the **unencrypted ESP**: sidecar
`*.cred` files next to the UKI, or `\loader\credentials\*.cred`, which systemd-stub packs into
an initrd (and measures into PCR 12). A PIN stored there is plaintext to the same Evil Maid
the PIN exists to stop — it collapses PIN + PCR 11 straight back into "unseals for anything
that boots". Encrypting that credential to the TPM is circular: the TPM would have to unseal
the PIN that guards the TPM unseal.

So the honest trade is: **typing stays.** TPM2 + PIN buys a shorter secret, hardware-throttled
guessing, and a key that cannot leave this machine — not an unattended boot. Anyone who wants
zero typing is asking for TPM-without-PIN, which is the configuration this file opened by
rejecting. Unattended reboots (headless servers) remain out of scope either way; they are
already blocked today by the passphrase prompt, so this is no regression.

### Verdict: no design showstopper — enrolled once, typed every boot

To state the cadence precisely, because "typing stays" and "it's a one-time thing" are both
half-true and they are not the same half:

| | How often |
|---|---|
| Enrolling the PIN (`systemd-cryptenroll --tpm2-with-pin=yes`) | **Once**, by the admin. Never repeated for a UKI rebuild, a kernel update, or an `apt dist-upgrade` |
| Typing the PIN | **Every boot**, in the initrd — exactly where the LUKS passphrase prompt is today, and instead of it |
| Re-enrolling after a rebuild | **Never**, with the signed PCR policy. That is the whole point of this idea |

So the boot-time interaction is not new, it is *replaced*: a short, DA-throttled PIN in place
of a long passphrase. Nothing in the package-upgrade path prompts at all.

**On that basis there is no showstopper in the design.** The pieces all exist on Ubuntu 26.04,
the failure modes all degrade to the passphrase prompt, and the operational cadence is no
worse than today's. What remains is verification work, not open design questions:

- **Resolved 2026-08-25**: `60-ukify.install` passes the *entire* `uki.conf` to ukify's own
  `apply_config()`, and ukify's option table carries `PCRSignature:/PCRPrivateKey`,
  `/PCRPublicKey`, `/PCRCertificate` and `/Phases`. Signed PCR policies therefore need **no
  patched tooling** — this was the one unknown with the potential to sink the whole approach.
- **Resolved 2026-08-25**: `enroll_tpm2()` takes the literal-PCR values and the signed-policy
  public-key mask as independent arguments, so one enrollment can carry signed PCR 11 +
  literal PCR 12 + a PIN. No mutual exclusion.
- **Still to test on hardware**: `--phases` selection; that PCR 12 really is unextended on a
  production boot; and one full enroll → rebuild → reboot → unlock cycle.

**Residual risks that no amount of design removes** — document them, don't pretend them away:

- An attacker who can disable Secure Boot can still phish the PIN on visit one and use it on
  visit two. The firmware password is the mitigation, and it is defeated by anyone willing to
  clear NVRAM/CMOS physically. This is the floor of the threat model, not a bug in the plan.
- TPM dictionary-attack lockout is a self-DoS vector: enough mistyped PINs and the machine
  falls back to the passphrase for hours. Recoverable, never data loss, but alarming if
  undocumented.
- Enrollment writes to LUKS keyslots — the highest-consequence operation in this project.
  That, not the PIN, is why this stays an opt-in script rather than part of `install`.

## What PCR 11 prevents, who prevents it, and what the prompt shape tells you

*Worked out 2026-08-25. Mechanics verified in NOTES.md, "What a TPM2 keyslot does on a UKI it
was not enrolled against".*

### Secure Boot gates execution; PCR 11 gates key release

These are different jobs and it is worth never conflating them:

| | Mechanism | What it actually does |
|---|---|---|
| **Secure Boot** (shim + MOK) | Refuses to *execute* | The only gate. Unsigned code never runs |
| **PCR 11** | Refuses to *unseal* | The TPM is passive — a UKI with an unexpected PCR 11 boots perfectly fine, it just does not get the disk key |

PCR 11 prevents **nothing** from booting. It decides *who the key is released to*.

### The gap PCR 11 closes: Secure Boot's trust set is far wider than "my UKIs"

This is the real argument for binding PCR 11 at all, given Secure Boot is already enforcing.
shim trusts Microsoft's CA, **Canonical's Master CA**, *and* this project's MOK. So plenty of
things boot with Secure Boot fully enabled:

- an Ubuntu live USB (the README's own recovery path depends on this working);
- Canonical-signed GRUB + Canonical-signed generic kernel + **an attacker-supplied initrd** —
  the original Evil Maid vector this project exists to close, still available to anyone who
  reinstalls GRUB;
- any other Microsoft- or Canonical-signed bootloader.

Today all of them hit the passphrase prompt and stop. Under an *unrestricted* TPM enrollment
all of them would be handed the disk key. **PCR 11 is what narrows "release the key to
anything Secure Boot trusts" down to "release the key to my UKIs specifically"** — a
distinction Secure Boot structurally cannot make, because its answer is per-signature, not
per-image. Add the `enter-initrd` phase gate and it narrows further: only the initrd stage of
those UKIs can unseal.

### Other UKIs boot; whether they *unlock* is what the binding decides

| Binding | Enrolled UKI | Another MOK-signed UKI (incl. older kernels) |
|---------|--------------|----------------------------------------------|
| Literal PCR 11 | unlocks | boots, **passphrase** — every rebuild invalidates, so this fires on every kernel update |
| Signed PCR policy | unlocks | unlocks, if it carries a `.pcrsig` signed by the enrolled key |

Ubuntu keeps several kernels and `kernel-install add` builds one UKI each (`rebuild-ukis`
iterates `/boot/vmlinuz-*`), so under the signed policy old kernels keep unlocking. Two
consequences:

1. **UKIs built before PCR signing is enabled carry no `.pcrsig`** — they boot but fall back
   to the passphrase. Enabling the feature must be followed by `./rebuild-ukis`, like every
   other UKI-baked change.
2. **The signed policy has no revocation.** Any UKI ever signed with that key stays authorized
   forever; PCR 11 cannot tell "my current UKI" from "my old, vulnerable UKI". An attacker who
   keeps a copy of an old signed UKI can boot it and it *will* unlock — the downgrade path the
   README's recovery chapter already worries about. The signed policy deliberately trades
   revocation away for rebuild-survivability. **Settled 2026-08-25**: the answer is to
   **rotate the PCR signing key on demand** — generate a new keypair, `./rebuild-ukis`,
   re-enroll once. Same operation literal binding would impose monthly, but performed when
   there is a reason to perform it, which turns unbounded downgrade exposure into a window the
   owner controls. Pruning old UKIs from the ESP is worth doing alongside (it removes the
   convenient downgrade target, though it revokes nothing); `--tpm2-pcrlock=` remains the only
   option with true NV-counter anti-rollback, and remains an open question.

### The PIN is consumed *before* the PCR policy is evaluated

Order inside `tpm2_unseal()` is fixed: `tpm2_set_auth(pin)` → `tpm2_make_policy_session()` →
`tpm2_build_sealing_policy()` → known-policy-hash shortcut → `Esys_Unseal()`. The PCR mismatch
is therefore discovered *after* the PIN has been supplied, and on a non-enrolled UKI the user
may be asked for the PIN first and only then dropped to the passphrase.

**Corollary, and it is a security one: a PIN prompt is not evidence that the enrolled UKI is
running.** Never document it as one. This is the same phishing surface as before, now visible
in the ordinary non-adversarial case too.

### "Passphrase prompt instead of PIN prompt = tampering?" — a weak signal, and the natural response to it is harmful

Tempting, and not safe to rely on:

- **It is forgeable in the direction that matters.** An attacker's UKI can render a
  pixel-identical PIN prompt, so "PIN prompt ⇒ genuine" is simply false. The signal only ever
  runs one way, and the useful way is the one an attacker controls.
- **It cries wolf.** A passphrase prompt also means: a UKI without `.pcrsig`, a TPM in
  dictionary-attack lockout, a cleared or BIOS-disabled TPM, PCR 12 extended by an addon, or a
  `kernel-install` run that could not reach the PCR signing key. Under *literal* binding it
  additionally fires on **every kernel update**, which trains the user to dismiss it — the
  worst possible outcome for an alarm.
- **The instinctive response makes the attack succeed.** Seeing the passphrase prompt, a user
  types the passphrase — handing the *high-value* secret to whatever is running. Under
  TPM+PIN, a tampered boot degrades precisely to "type your passphrase into the attacker's
  initrd". The fallback that makes this design safe against bricking is also the attacker's
  harvesting opportunity.

So: treat it as an **operational anomaly, never as a security control**. The right user-facing
guidance is *"if you get the passphrase prompt when you expected the PIN, do not type it —
power off and investigate from a live USB"*, and the tamper-evidence that actually holds is
Secure Boot refusing to execute, not a human noticing a prompt changed shape.

This is also a second, independent argument for the signed policy over literal binding: it
keeps the anomaly rare enough to stay meaningful.

## The pieces that already exist

Both halves are shipped on Ubuntu 26.04 — nothing needs to be invented, only wired up.

**Enrollment side** (`systemd-cryptenroll`, verified in `src/cryptenroll/cryptenroll.c`):

- `--tpm2-public-key=` / `--tpm2-public-key-pcrs=` — bind to a public key rather than to
  measured values. When the PCR list is omitted it defaults to PCR 11
  (`arg_tpm2_public_key_pcr_mask = INDEX_TO_MASK(TPM2_PCR_KERNEL_BOOT)`), which is exactly
  the PCR systemd-stub measures the UKI's sections into.
- `--tpm2-with-pin=` — **mandatory here, not orthogonal** (see the section above). Note the
  PIN prompt runs in its own unbounded loop inside `crypt_activate_by_token_pin_ask_password()`
  whenever libcryptsetup's `libcryptsetup-token-systemd-tpm2.so` is in the initrd — which
  dracut's `73tpm2-tss` module does ship — so `tries=` has never governed it. Without the
  plugin, systemd's in-tree path caps it at five attempts instead.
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
   directory?), permissions, and a story for what happens if it is lost. It **must be stored
   unencrypted** (mode `0600`, root-only — the `/etc/mok/MOK.key` pattern), because
   `kernel-install` signs PCR policies unattended from inside `apt`; a passphrase-protected
   key would block `apt dist-upgrade` on a prompt. Decide whether
   `install` generates it unconditionally or only on opt-in — this feature must not become
   mandatory, since a plain passphrase setup is the safe default.
2. **`uki.conf` integration.** ~~Confirm the plugin passes these through~~ — **confirmed
   2026-08-25**: `60-ukify.install` hands the whole `uki.conf` to `ukify.apply_config()`, whose
   option table includes the `[PCRSignature:NAME]` keys, so adding such a section means every
   subsequent `kernel-install add` signs PCR policies automatically, with no patched tooling
   (details in NOTES.md, "60-ukify.install: config file resolution and signing"). What still
   needs checking is the other direction: that a UKI built *without* a `.pcrsig` section still
   boots and still unlocks via the passphrase (graceful degradation for existing installs).
3. **`--phases` selection.** Decide which boot phases to sign for. Signing too few makes the
   policy fail at unlock time; signing too many weakens what the measurement proves. This
   needs actual testing, not a guess.
4. **Enrollment flow.** Almost certainly a separate opt-in script rather than part of
   `install`, since it touches LUKS keyslots — the highest-consequence thing in the whole
   project. A mistake here is unbootable-and-unrecoverable, not merely unbootable.
5. **Recovery story.** A TPM2 keyslot must never be the *only* one. Keep the passphrase
   keyslot, and document that clearly — `--wipe-slot=password` after a TPM2 enrollment is the
   one move in this whole feature that produces an unrecoverable machine (*"No passphrase or
   recovery key registered."*). Also decide the interaction with `tries=`: if TPM2 is
   enrolled, `tries=0` becomes close to mandatory, because the TPM attempt burns an
   iteration whenever it fails. Document the empty-PIN escape hatch (an empty answer cancels
   straight through to the passphrase without spending a TPM dictionary-attack try) and the
   lockout recovery path (`tpm2_dictionarylockout --clear-lockout`, or simply waiting out
   `recoveryTime`) — neither loses data.
6. **`verify` coverage.** Check that a TPM2-enrolled volume still has a passphrase keyslot,
   that the enrollment is not the unrestricted-empty-policy kind, that a PIN is required
   (`tpm2-pin: true` in the LUKS2 token), that **Secure Boot is actually enabled**, and that
   the UKI carries a `.pcrsig` section.
7. **What still breaks the policy.** A firmware update moves PCR 0/2, a Secure Boot DB update
   (fwupd) moves PCR 7, `mokutil` changes move PCR 14. Signing PCR 11 sidesteps UKI churn but
   not everything — enumerate what remains and make sure each one degrades to a passphrase
   prompt rather than to a brick. The good news, verified in the systemd sources: *every* TPM2
   error path in `cryptsetup.c` is mangled to `-EAGAIN` with the comment *"let's make any form
   of TPM2 failure non-fatal"*, so PCR mismatch, dictionary lockout, a swapped TPM and a
   missing TPM all land on the passphrase prompt. The brick scenarios are self-inflicted:
   no passphrase keyslot, or a starved `tries=` budget.
8. **The PIN itself.** Decide the enrollment UX (confirm-twice, minimum length), and whether
   to inspect and/or document the machine's dictionary-attack parameters at enrollment time —
   `tpm2_getcap properties-variable` reports `maxAuthFail` and `recoveryTime`, which are
   vendor-set and vary widely. A user who does not know their TPM locks out after N tries and
   self-heals in H hours will read a lockout as a brick.
9. **Secure Boot gating.** Enrollment refuses when Secure Boot is off; `verify` fails when a
   TPM2 keyslot exists and Secure Boot is off. Non-negotiable, for the reason in "The Secure
   Boot hole is bigger than phishing" above.

## Open questions

*The three settled points are in "Current solution proposal" above; what follows is what
remains genuinely open. Literal-vs-signed binding is no longer on this list.*

- **The exact PCR set.** PCR 11 signed alone, or PCR 11 signed + PCR 12 literal (bound to its
  unextended value)? The latter closes the Secure-Boot-off cmdline-injection path at no
  re-enrollment cost, but needs the empirical check that PCR 12 really is unextended in
  production.
- Is `--tpm2-pcrlock=` a better fit than the signed-key path for a single-machine,
  admin-managed setup? It trades a keypair for a generated policy file that must be
  regenerated on component changes — possibly a wash, possibly simpler.
- Does binding PCR 11 alone give a meaningful guarantee here, given that shim → systemd-boot
  → UKI is already signature-verified under Secure Boot? Arguably PCR 11 is the *right* and
  sufficient anchor precisely because it measures the UKI's contents. Worth reasoning through
  properly before building anything, since it decides how much of the above is needed.
- Should PCR 12 be bound to its unextended value alongside the signed PCR 11 policy? It looks
  free and it closes the Secure-Boot-off cmdline-injection path, but it needs an empirical
  check that nothing on a production boot extends PCR 12 — and a decision about what happens
  to it if addons or a non-default UKI profile are ever adopted.
- Ubuntu ships its own TPM-backed FDE story (snapd-based, for its own installer path). Check
  whether it becomes reusable here rather than maintaining a parallel mechanism — the same
  "wait for Ubuntu, then reuse their mechanism" logic as
  [[migrate-boot-off-btrfs]].

---

# Research appendix: the PCR registers, what Ubuntu binds to, and how brittle PCR 7 really is

*Researched 2026-08-25. This appendix is background for the design work above — it is
research, not spec. Sources are listed at the end of each section.*

## 1. The PCR registers

A PCR is a fixed-size hash register inside the TPM that cannot be written, only *extended*:
`PCR_new = H(PCR_old || measurement)`. That makes the value a one-way, order-dependent
digest of everything measured into it since the last reset, and PCRs reset only on platform
reset. "Sealing to a PCR" means the TPM will release a secret only when the register holds
one specific value, so *any* change to *any* component measured into it — in any order —
locks the secret away.

The allocation below is the UAPI Group's "Linux TPM PCR Registry", which is the de-facto
authority for how systemd and the Linux boot chain use the TCG-defined registers.

### PCRs 0–7 — the TCG-defined range, owned by firmware

| PCR | Name | What it measures | What changes it |
|-----|------|------------------|-----------------|
| 0 | Platform firmware / SRTM, POST BIOS, embedded drivers | The core firmware executable code (the BIOS/UEFI image itself) | **Any BIOS/UEFI firmware update.** Also CPU microcode updates on some platforms |
| 1 | Platform configuration | SMBIOS type 1/2/11 data, firmware setup values | **BIOS setup changes** (boot order, virtualization toggles, memory settings) and **hardware replacement** — CPU, RAM, board serials |
| 2 | Drivers and apps / extended or pluggable executable code | Option ROMs and UEFI drivers from add-in cards | **Adding, removing or reflashing a GPU, NIC, RAID/HBA or Thunderbolt card**; a dGPU vBIOS update |
| 3 | Drivers and apps configuration | Configuration data belonging to those option ROMs | Option-ROM setting changes (e.g. a RAID controller's config) |
| 4 | Boot manager code and boot attempts | Every PE binary the firmware launches — shim, systemd-boot/GRUB, the UKI — plus the boot-attempt sequence | **Every bootloader update, every shim update, every UKI rebuild.** Also a *failed* boot attempt before a successful one, on firmware that does not emit `EV_OMIT_BOOT_DEVICE_EVENTS` |
| 5 | Boot manager configuration / GPT | The GPT partition table, `loader.conf` | **Repartitioning**, resizing, adding a partition; boot-entry configuration changes |
| 6 | Platform manufacturer specific | Vendor-defined; on many platforms effectively unused | Vendor-dependent |
| 7 | Secure Boot policy | The `SecureBoot` flag, and the contents of `PK`, `KEK`, `db`, `dbx` — plus an `EV_EFI_VARIABLE_AUTHORITY` event naming **the certificate that authenticated each binary** (not the binary's own hash), plus `EV_EFI_ACTION` events for degraded firmware states ("UEFI Debug Mode", "DMA Protection Disabled") | **Toggling Secure Boot; enrolling or rotating PK/KEK/db keys; any `dbx` revocation update (fwupd does these unattended); a firmware update that rewrites the certificate store; enabling a firmware debugger; disabling DMA protection.** Notably *not* changed by rebuilding a binary that is signed by the same certificate |

### PCRs 8–15 — the OS range

| PCR | Name | Measured by | What it measures | What changes it |
|-----|------|-------------|------------------|-----------------|
| 8 | Boot loader commands | GRUB | GRUB commands and the kernel command line | Any `grub.cfg` / kernel-cmdline change (GRUB-only; unused in a systemd-boot + UKI setup) |
| 9 | Boot loader files / kernel initrd | GRUB, Linux kernel | Every file GRUB reads; initrds loaded via `LOAD_FILE2` | Kernel/initrd updates |
| 10 | IMA | IMA subsystem | The IMA measurement log | Any file IMA measures |
| 11 | Kernel boot / UKI | systemd-stub, `systemd-pcrphase` | The UKI's own PE sections (kernel, initrd, cmdline, osrel, …) and the boot-phase strings (`enter-initrd`, `leave-initrd`, `sysinit`, `ready`) | **Every UKI rebuild.** Also advances *during* boot as each phase is entered — this is what makes "only the initrd may unseal" enforceable |
| 12 | Kernel config | systemd-stub | Kernel command line, credentials, config images, addons — **this is the PCR Canonical's secboot calls the "kernel config" PCR** | Cmdline changes, credential/addon changes; on Ubuntu Core, also the model assertion |
| 13 | Sysext | systemd-stub | System extension images for the initrd | sysext changes |
| 14 | MOK / shim policy | shim | shim's MOK certificates and hashes (`MokList`, `MokListX`, …) | **`mokutil --import` / `--delete`, MOK enrollment via MokManager, MOK key rotation** — i.e. exactly what this project's `install` does |
| 15 | System identity | `systemd-cryptsetup`, `systemd-pcrmachine`, `systemd-pcrfs` | LUKS volume keys, machine-id, filesystem mount data | Unsealing the root volume (deliberately — see IncusOS below), machine-id change, root-fs change |

### PCRs 16–23

16 is the debug PCR (resettable from the OS — never seal to it). 17–22 are the DRTM/locality
range, used by Intel TXT / AMD SKINIT; 23 is application-specific and OS-resettable. Under
the Linux registry 16–23 are simply unallocated and free for OS use. **Never seal to a
resettable PCR** — software can put it back to a known value at will, which voids the
guarantee entirely.

**Sources**: [UAPI.7 Linux TPM PCR Registry](https://uapi-group.org/specifications/specs/linux_tpm_pcr_registry/),
[canonical/secboot `internal/efi/tcg_pcrs.go`](https://github.com/canonical/secboot/blob/master/internal/efi/tcg_pcrs.go),
[canonical/secboot `efi/pcr_profile.go`](https://github.com/canonical/secboot/blob/master/efi/pcr_profile.go).

## 2. What Ubuntu 26.04's TPM-FDE actually binds to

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

## 3. The known Ubuntu 26.04 failure: `PCR_UNUSABLE` on firmware with `dbt`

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

## 4. Fact-check of the "PCR 7 is brittle" claims

The framing *"PCR 7 is meaningful — it does measure what it's supposed to — but it's had a
rocky, brittle track record in practice"* holds up. The supporting claims are mostly accurate,
with three that need correcting.

### ✅ True — BitLocker's certificate requirement and the PCR 0,2,4,11 fallback

Microsoft's own words, verbatim: *"BitLocker only accepts the Microsoft Windows PCA 2011
certificate to be used to sign early boot components that will be validated during boot. Any
other signature present on boot code will cause BitLocker to use TPM profile 0, 2, 4, 11 instead
of 7, 11."* The docs name option ROMs specifically: *"UEFI CA can be used to sign third-party
applications, Option ROMs or even third-party boot loaders… In this case, BitLocker switches to
PCR 0, 2, 4, 11."*

### ⚠️ Overstated — "PCR7 binding fails outright"

The same Microsoft page says *"Windows is secure regardless of using TPM profile 0, 2, 4, 11 or
profile 7, 11."* "Binding Not Possible" in `msinfo32` means BitLocker declines to use the *PCR 7
profile* and measures exact binary hashes instead — not that encryption fails. The real
user-visible consequence is narrower: **automatic Device Encryption** on consumer Windows
requires PCR 7 binding, so it silently doesn't turn on. Explicit BitLocker still works.

The prevalence claim ("gaming motherboards, dGPU laptops, multi-vendor-firmware machines") is
anecdotal but very well attested — Dell, HP and ASUS all carry KB articles or long forum threads
on it, and the mechanism (a third-party-CA-signed option ROM in the chain) predicts exactly
that population.

### ✅ True — HP's April 2026 BIOS updates

HP acknowledged (advisory 11 May 2026) that BIOS **01.04.05 Rev A**, pushed in April 2026 to
*"all HP Commercial Notebooks, Commercial Desktops, and Workstation Computers"*, altered Secure
Boot variables and therefore the TPM measurements: *"Because these measurements no longer match
the values BitLocker sealed its key against, the chip refuses to release its cryptographic key."*
The recovery loop genuinely persisted past a correct key: *"After entering the correct BitLocker
password, which will allow a successful boot to the Operating System, the computer may boot to
the same BitLocker recovery screen again upon reboot."* Rolling the BIOS back was the working
workaround. This one is a clean, vendor-confirmed instance of a firmware update silently moving
PCR 7.

### ✅ True, but it is a *separate* incident — the TCG event-log ordering bug

The "extra authority event in the wrong place" report is real, but it is an **ASUS Z690**
motherboard on firmware 2305, not part of the HP episode — the two got merged into one paragraph.
The log contained an `EV_EFI_VARIABLE_AUTHORITY` event carrying a `dbx` signature *before* the
`EV_SEPARATOR`, followed by a valid one after it, which violates the TCG spec and made PCR 7
structurally unusable regardless of user configuration. BitLocker reported *"BitLocker determined
that the TCG log is invalid for use of Secure Boot"*.

This is not a Windows-only hazard, and secboot's own PCR 7 documentation states the same
requirement: the profile *"will only generate a policy that works for devices … which measure the
secure boot configuration events in the correct order (SecureBoot -> PK -> KEK -> db -> dbx)"*.
secboot additionally carries a `shimFixVariableAuthorityEventsMatchSpec` quirk flag, gated on
shim ≥ 15.3, because **shim itself changed how it measures authority events into PCR 7** — so a
shim upgrade can move PCR 7 too.

### ❌ Wrong on the details — "Microsoft's April 2026 updates changed how Windows measures PCR7"

Something real happened, but not that. Per Microsoft's known-issue text for **KB5083769 /
KB5082052 (April 2026)**, the update makes the **2023-signed Windows Boot Manager** the default
on machines that already have the **Windows UEFI CA 2023** certificate in the Secure Boot `db`.
Booting a *different boot manager binary* changes PCR 7's value. Windows did **not** change its
measurement method.

Two further corrections:

- Not "mass" — Microsoft scopes it to devices with *an unrecommended BitLocker Group Policy
  configuration*: it only bites when a policy **explicitly forces PCR 7 into the validation
  profile even though binding is reported "Not Possible."** Under default behaviour Windows
  picks the profile itself and the issue does not occur.
- The prompt is **one-time**, not per-boot: *"the BitLocker recovery key only needs to be entered
  once – other (and following) restarts will not trigger the BitLocker recovery screen, as long
  as the policy configuration remains unchanged."*

The durable, transferable lesson is still exactly the one the quote is reaching for, and it
applies to Linux verbatim: **a Secure Boot certificate transition moves PCR 7 even when nothing
the user controls has changed.**

### ⚠️ True in outcome, wrong in framing — the DMA-protection BIOS setting

Users really have traced "PCR7 binding is not supported" to Kernel DMA Protection state and to
an ACPI deep-sleep (S4/S5) setting. But DMA protection is **not** unrelated to security, and its
effect on PCR 7 is **by design, not a quirk**: the TCG PC Client spec defines an `EV_EFI_ACTION`
event with the string `"DMA Protection Disabled"` measured *into PCR 7*, alongside `"UEFI Debug
Mode"`. Canonical's secboot reads exactly these:

```go
// checkSecureBootPolicyPCRForDegradedFirmwareSettings checks PCR7 for the indication of degraded
// firmware settings:
//   - Whether a debugging endpoint is enabled … ErrUEFIDebuggingEnabled
//   - Whether DMA protection was disabled at some point … ErrInsufficientDMAProtection
```

and snapd threads an `AllowInsufficientDmaProtection` escape hatch through to
`sb_efi.WithAllowInsufficientDmaProtection()`. So the honest version of the claim is: *PCR 7
deliberately records firmware security posture, which means firmware settings most admins never
think of as "boot chain" nonetheless change it.* Still a fragility argument — a better one,
actually, because it is intentional rather than accidental.

### ✅ True — the Insyde firmware bug

**CVE-2023-30633**, INSYDE-SA-2023045, CVSS 6.1, in InsydeH2O's `TrEEConfigDriver`. A
compromised device could *"masquerade as a healthy device by extending arbitrary values into
Platform Configuration Register (PCR) banks"*, and exploitation *"requires physical access to a
target victim's device, or an attacker would already have had to compromise a legitimate user's
credentials."* Accurately reported. Note the threat-model overlap: physical access is precisely
the Evil Maid this project targets, so this is a firmware-integrity dependency of *any*
TPM-sealed design, PCR 7 or not.

## 5. Correction on IncusOS: PCR 4 is their *fallback*, not their preference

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

## 6. Independent confirmation that PCR 7 is the wrong anchor for us

The upstream Linux consensus already points away from sealing to PCR 7 directly:

- The **ArchWiki** `systemd-cryptenroll` page warns that PCR 7's state changes when firmware
  certificates change — *implicitly by fwupd* (a `dbx` push) or explicitly by rotating Secure
  Boot keys — risking lockout, and states the recommendation plainly: **do not bind disk
  encryption to PCR 7**, with systemd intending to move to *"signatures of PCR values with
  either pcrlock policies or signed public key based policies."*
- Fedora and Arch users have reported exactly this lockout after an fwupd firmware update.
- **systemd v258 already acted on it**: a bare `systemd-cryptenroll --tpm2-device=auto` no longer
  defaults to PCR 7 (see NOTES.md, "TPM2 unlock vs. UKI rebuilds").
- secboot's own doc comments describe the PCR 7 and PCR 4 profiles as **"inherently fragile"**,
  because pre-OS drivers and system-preparation applications land in both and *"it is not possible
  to pre-generate policy to accomodate updates of these components."*

**This does not change the plan above — it strengthens it.** The signed-PCR-policy design
(`ukify --pcr-private-key` + `systemd-cryptenroll --tpm2-public-key`, binding **PCR 11**, gated
to the initrd phase) sidesteps every failure mode catalogued here: `dbt` firmware, `dbx` pushes,
certificate transitions, option ROMs, shim measurement changes, TCG log ordering bugs, and DMA
settings all live in PCR 7 / PCR 4 / PCR 2, none of which the policy would touch. Item 7 of
"What the design work actually is" ("What still breaks the policy") should be read with this
appendix in hand — and the answer it lands on is that **not binding PCR 7 at all** is the
feature, not a compromise.

**Sources**: [Microsoft Learn — PCR7 configuration "Binding not possible"](https://learn.microsoft.com/en-us/troubleshoot/windows-server/setup-upgrade-and-drivers/pcr7-configuration-binding-not-possible),
[Dell KB 000203995](https://www.dell.com/support/kbdoc/en-us/000203995/platform-configuration-register-7-binding-not-possible-message-when-used-with-tpm-and-bitlocker),
[HP Support Community — April 2026 BIOS updates BitLocker looping](https://h30434.www3.hp.com/t5/Business-Notebooks/April-2026-BIOS-Updates-BitLocker-Looping-SecureBoot-UEFI/td-p/9643448),
[Windows Latest — HP admits its latest BIOS update is bricking Windows 11](https://www.windowslatest.com/2026/05/26/hp-admits-its-latest-bios-update-is-bricking-windows-11-with-bitlocker-loop-blocking-secure-boot-2023-fix/),
[ASUS ROG forum — TPM PCR7 binding fails due to firmware breaking TCG spec](https://rog-forum.asus.com/t5/gaming-motherboards/tpm-pcr7-binding-fails-due-to-firmware-breaking-tcg-spec/td-p/919252),
[Mindcore — April 2026 Windows security updates can trigger a one-time BitLocker recovery screen](https://blog.mindcore.dk/2026/04/the-recent-april-2026-windows-security-updates-can-trigger-a-one-time-bitlocker-recovery-screen-on-startup/),
[Microsoft Q&A — PCR7 binding not possible / Kernel DMA Protection](https://learn.microsoft.com/en-us/answers/questions/3898114/pcr7-binding-not-possible),
[Insyde SA-2023045 (CVE-2023-30633)](https://www.insyde.com/security-pledge/SA-2023045),
[GHSA-wj2j-qwcf-cfcc / CVE-2026-32606 — IncusOS LUKS encryption bypass](https://github.com/lxc/incus-os/security/advisories/GHSA-wj2j-qwcf-cfcc),
[lxc/incus-os issue #707](https://github.com/lxc/incus-os/issues/707),
[lxc/incus-os issue #792](https://github.com/lxc/incus-os/issues/792),
[ArchWiki — systemd-cryptenroll](https://wiki.archlinux.org/title/Systemd-cryptenroll),
[secboot `efi/preinstall/check_host_security.go`](https://github.com/canonical/secboot/blob/master/efi/preinstall/check_host_security.go),
[secboot `efi/shim_load_handler.go`](https://github.com/canonical/secboot/blob/master/efi/shim_load_handler.go).
