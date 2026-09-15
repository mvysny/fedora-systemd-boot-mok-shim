# TPM2 auto-unlock that survives UKI rebuilds

**Status**: not supported today; this file stays **open**. **No design showstopper** as of
2026-08-25. The current proposal — signed PCR policy, mandatory PIN, Secure Boot gating, and
key rotation as the revocation story — is settled (see "The decision" below); the
exact PCR set and `--phases` selection are still open, and what else remains is hardware
verification rather than design.

The user-facing statement lives in the README chapter "TPM2 and this setup". Verified mechanics
are in research.md under "TPM2 unlock vs. UKI rebuilds: the PCR binding dilemma", "TPM2 PIN:
hardware-enforced, but the prompt's trustworthiness comes from Secure Boot", and "What a TPM2
keyslot does on a UKI it was not enrolled against".

**Three things to carry away before reading further**, because each overturns an intuition:
Secure Boot gates *execution* while PCR 11 only gates *key release*; the PIN prompt is not
evidence that the enrolled UKI is running; and a passphrase prompt where you expected a PIN is
an operational anomaly, never tamper-evidence to act on.

## The problem

### What adopting this would actually buy

The naive pitch — "unlock without typing" — is not on offer here: this design keeps a PIN, so
typing stays (see "The cadence this buys"). State the real gains up front, because they are
what justify the complexity, and one of them is not obvious:

1. **A short secret replaces a long one at every boot.** A 6–8 character DA-throttled PIN
   instead of a high-entropy passphrase, several times a day on a laptop. This is the plain
   usability win, and on its own it might not justify the machinery.
2. **The secret you type routinely stops being the crown jewel.** Today the thing typed at
   every boot is the *passphrase* — recovery-grade, opens the disk on any machine, and the
   thing an Evil Maid's fake prompt, a keylogger, a shoulder-surfer or a coercive border guard
   is trying to capture. Afterwards the routine secret is a PIN that is **worthless without
   this machine's TPM**, while the recovery-grade secret moves to rare, deliberate use. That
   shrinks the blast radius of every capture-the-typed-secret attack, and it is the strongest
   argument for the whole feature.
3. **The disk key is released only to a measured boot chain** — narrowing "anything Secure
   Boot trusts" (which includes a Canonical-signed GRUB plus an attacker's initrd, and any
   live USB) down to "my UKIs specifically". See "The gap PCR 11 closes" in the reasoning.

Equally important, what it does **not** buy, so nobody adopts it expecting these:

- **Not stronger encryption.** The passphrase keyslot is retained by design, so the offline
  floor against a stolen disk is unchanged — still the passphrase.
- **Not unattended boot.** Headless reboots stay out of scope; they are already blocked today
  by the passphrase prompt, so this is neither a gain nor a regression.
- **Not tamper-evidence you can act on.** See the prompt-shape chapter in the reasoning.

### Requirements any solution must meet

These are the yardstick. Every rejected alternative below fails a specific one, and the
decisions in the next section exist to satisfy them.

They are `Q_` slugs, not promises: the feature does not exist, so these are open questions
scoped to this idea, not promises the project makes. On graduation each one either becomes a
promise proposal for the owner (the *Promises* section of `AGENTS.md`), an invariant line, or is
absorbed into the `D_` entry that records the choice — and this file goes away.

| ID | Requirement | Why |
|---|---|---|
| `Q_enrolled_once` | **Enrolled once.** No re-enrollment on kernel updates; deliberate manual re-enrollment is fine | A monthly chore gets skipped, and the feature decays to unused |
| `Q_promptless_apt` | **No prompts in `apt`.** Package upgrades stay unattended | `kernel-install` runs inside `dpkg`; a prompt there breaks upgrades |
| `Q_never_brick` | **Never brick.** Every failure degrades to the passphrase prompt | Keyslot work is the highest-consequence operation in this project |
| `Q_passphrase_preserved` | **The passphrase keyslot is always retained, and the passphrase is never stored on disk** | It is the recovery secret that must outlive any compromise |
| `Q_no_esp_secrets` | **No secret on the unencrypted ESP** | Anything there is readable by the attacker this project exists to stop |
| `Q_no_blind_unseal` | **The TPM must not unseal for an arbitrary boot chain** | Otherwise it undoes the Evil Maid protection that is the point of the project |
| `Q_survives_rebuilds` | **Survives UKI rebuilds** | A rebuild is the standard remedy for anything baked into a UKI |
| `Q_opt_in` | **Opt-in.** Plain passphrase stays the default | A passphrase-only setup must remain fully supported |

### Why the obvious approaches fail

On this setup the two obvious ways to seal to the TPM are either useless or fragile:

- **Bind no PCRs** — which is what a bare `systemd-cryptenroll --tpm2-device=auto` does on
  systemd ≥ 258 (Ubuntu 26.04 ships 259). It survives UKI rebuilds, but the TPM unseals for
  *anything* that boots. That defeats the entire point of this project: the Evil Maid boots
  her own image, or the same system with Secure Boot off, and the TPM hands over the key.
  "Attacker must know the passphrase" becomes "attacker must be able to press the power
  button". **Fails `Q_no_blind_unseal`.**
- **Bind PCR 4 and/or 11** — which does protect the boot chain, but both change whenever the
  UKI changes. Every `./rebuild-ukis` invalidates the enrollment, and a rebuild is the
  standard remedy for anything baked into a UKI. Worse, the failed TPM2 attempt also eats
  one of the crypttab `tries` on the way down to the passphrase prompt (see research.md,
  "Every configured credential eats a try before the human is asked"), so the fallback
  budget shrinks exactly when the fallback is needed. **Fails `Q_survives_rebuilds`, and —
  because re-enrollment re-registers the PIN — `Q_enrolled_once`.**

## The decision (settled 2026-08-25)

Not a finished spec — this file stays open — but these three are settled, and re-opening them
should require a new argument rather than a fresh preference. Each exists to satisfy the
requirements above:

1. **Signed PCR policy, not literal PCR binding.** (`Q_enrolled_once`, `Q_promptless_apt`,
   `Q_survives_rebuilds` — literal binding fails `Q_enrolled_once`.)
2. **A PIN is mandatory**, and enrollment/`verify` are **gated on Secure Boot being enabled**.
   (`Q_no_blind_unseal`, and benefit 2 above: without a PIN the routine secret is nothing at all.)
3. **Revocation is handled by rotating the PCR signing key on demand** — deliberately, when
   there is a reason (a kernel CVE worth locking out, a suspected compromise, a yearly
   hygiene pass), not on Ubuntu's kernel release cadence. (Keeps `Q_enrolled_once` while
   closing the downgrade gap the signed policy otherwise leaves open.)

Mechanically: `ukify` signs the *expected* PCR 11 values at UKI build time with a dedicated
keypair, and `systemd-cryptenroll` binds the LUKS keyslot to that public key. A newly built UKI
arrives carrying its own pre-authorized policy signature, so rebuilds need no re-enrollment
while the boot chain stays measured.

### The cadence this buys

To state the cadence precisely, because "typing stays" and "it's a one-time thing" are both
half-true and they are not the same half:

| | How often |
|---|---|
| Enrolling the PIN (`systemd-cryptenroll --tpm2-with-pin=yes`) | **Once**, by the admin. Never repeated for a UKI rebuild, a kernel update, or an `apt dist-upgrade` |
| Typing the PIN | **Every boot**, in the initrd — exactly where the LUKS passphrase prompt is today, and instead of it |
| Re-enrolling after a rebuild | **Never**, with the signed PCR policy. That is the whole point of this idea |

So the boot-time interaction is not new, it is *replaced*: a short, DA-throttled PIN in place
of a long passphrase. Nothing in the package-upgrade path prompts at all.

### What is already resolved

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

### Residual risks

**Residual risks that no amount of design removes** — document them, don't pretend them away:

- An attacker who can disable Secure Boot can still phish the PIN on visit one and use it on
  visit two. The firmware password is the mitigation, and it is defeated by anyone willing to
  clear NVRAM/CMOS physically. This is the floor of the threat model, not a bug in the plan.
- TPM dictionary-attack lockout is a self-DoS vector: enough mistyped PINs and the machine
  falls back to the passphrase for hours. Recoverable, never data loss, but alarming if
  undocumented.
- Enrollment writes to LUKS keyslots — the highest-consequence operation in this project.
  That, not the PIN, is why this stays an opt-in script rather than part of `install`.

## What to build

### The pieces that already exist

Both halves are shipped on Ubuntu 26.04 — nothing needs to be invented, only wired up.

**Enrollment side** (`systemd-cryptenroll`, verified in `src/cryptenroll/cryptenroll.c`):

- `--tpm2-public-key=` / `--tpm2-public-key-pcrs=` — bind to a public key rather than to
  measured values. When the PCR list is omitted it defaults to PCR 11
  (`arg_tpm2_public_key_pcr_mask = INDEX_TO_MASK(TPM2_PCR_KERNEL_BOOT)`), which is exactly
  the PCR systemd-stub measures the UKI's sections into.
- `--tpm2-with-pin=` — **mandatory here, not orthogonal** (see "A PIN is required, not
  optional" in the reasoning below). Note the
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

### The design work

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
   (details in research.md, "60-ukify.install: config file resolution and signing"). What still
   needs checking is the other direction: that a UKI built *without* a `.pcrsig` section still
   boots and still unlocks via the passphrase (graceful degradation for existing installs).
3. **`--phases` selection.** Decide which boot phases to sign for. Signing too few makes the
   policy fail at unlock time; signing too many weakens what the measurement proves. This
   needs actual testing, not a guess.
4. **Enrollment flow** (`Q_opt_in`). Almost certainly a separate opt-in script rather than part of
   `install`, since it touches LUKS keyslots — the highest-consequence thing in the whole
   project. A mistake here is unbootable-and-unrecoverable, not merely unbootable.
5. **Recovery story** (`Q_never_brick`, `Q_passphrase_preserved`). A TPM2 keyslot must never be the
   *only* one. Keep the passphrase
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
   Boot hole is bigger than phishing" in the reasoning below.

## Open questions

Still genuinely undecided. The settled points are in "The decision" above; literal-vs-signed
binding is no longer on this list.

- **The exact PCR set.** PCR 11 signed alone, or PCR 11 signed + PCR 12 literal (bound to its
  unextended value)? The latter closes the Secure-Boot-off cmdline-injection path at no
  re-enrollment cost, but needs the empirical check that PCR 12 really is unextended in
  production — and a decision about what happens to it if addons or a non-default UKI profile
  are ever adopted.
- Is `--tpm2-pcrlock=` a better fit than the signed-key path for a single-machine,
  admin-managed setup? It trades a keypair for a generated policy file that must be
  regenerated on component changes — possibly a wash, possibly simpler.
- Ubuntu ships its own TPM-backed FDE story (snapd-based, for its own installer path). Check
  whether it becomes reusable here rather than maintaining a parallel mechanism — the same
  "wait for Ubuntu, then reuse their mechanism" logic as
  [[migrate-boot-off-btrfs]].

---

*Everything below is the reasoning behind the decisions above. Skip it unless you are
re-opening one of them — each chapter is the argument for a decision, not new information.*

## Why literal binding lost, precisely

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
  holds the credential that outlives every remediation"*. **Fails `Q_passphrase_preserved`**, and
  not worth saving a
  monthly prompt.
- **Re-enroll manually each month.** Honest, no stored secrets — but a recurring keyslot write
  plus two prompts, on a cadence the user did not choose. **Fails `Q_enrolled_once`**, which exists
  precisely
  because features with monthly chores get disabled, and a disabled feature protects nothing.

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

*Added 2026-08-25, after working through the phishing case. Mechanics are verified in research.md,
"TPM2 PIN: hardware-enforced, but the prompt's trustworthiness comes from Secure Boot".*

`systemd-cryptenroll --tpm2-with-pin=yes` is a genuine security boundary, not a userspace
nicety: the PIN is the sealed object's **authValue**, hardware-throttled by the TPM's
dictionary-attack counter, and the blob cannot be attacked off-chip at all. That is why a short
PIN is defensible where a short passphrase would not be. (Mechanics and citations: research.md.)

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
does not bind (see [`tpm2-auto-unlock/pcr7-fragility.md`](tpm2-auto-unlock/pcr7-fragility.md)).
A PCR-11-only policy is therefore blind to Secure Boot
having been switched off. And with Secure Boot off, the attacker does not even need her own
UKI:

`systemd-stub` suppresses an externally supplied kernel command line **only** when Secure Boot
is on; with it off, the cmdline is honoured and measured into **PCR 12**, not PCR 11 (research.md
has the code and the exact condition). So she boots the *genuine, untouched, MOK-signed* UKI —
PCR 11 matches exactly — with `init=/bin/sh` appended:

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

Three worries that look like showstoppers and are not. research.md carries the code for each; the
conclusions are:

- **A UKI rebuild does not re-register the PIN** — under the signed policy. The PIN lives in
  the LUKS2 keyslot, which is never rewritten; what a rebuild moves is PCR 11, which the signed
  policy absorbs. Under *literal* binding the opposite holds, and that is what decided the
  choice — see "Why literal binding lost, precisely".
- **`apt dist-upgrade` never prompts for the PIN.** The PIN is consumed in exactly one place:
  `systemd-cryptsetup` in the initrd. The upgrade path never opens a LUKS volume. The prompt
  appears on the *next boot*, once, in place of the passphrase prompt the user types today.
- **The real promptless-ness hazard is the other key**: `kernel-install` runs unattended inside
  `apt`, so the PCR signing key must be stored unencrypted, exactly like `/etc/mok/MOK.key`.
  Design item 1 states this.

And one that is a genuine trap: **the PIN must not be supplied from a file.** It technically can
be — `systemd-cryptsetup` reads a `cryptsetup.tpm2-pin` credential before prompting, and the
plugin path honours `$PIN` — but in the initrd the only place such a file can live is the
**unencrypted ESP**, where it is plaintext to the very Evil Maid the PIN exists to stop. That
collapses PIN + PCR 11 back into "unseals for anything that boots" — **fails `Q_no_esp_secrets` and
`Q_no_blind_unseal`**;
sealing the credential to the TPM is circular. research.md has the mechanism.

So the honest trade is: **typing stays.** TPM2 + PIN buys a shorter secret, hardware-throttled
guessing, and a key that cannot leave this machine — not an unattended boot. Anyone who wants
zero typing is asking for TPM-without-PIN, the configuration this file opens by rejecting.

## What PCR 11 prevents, who prevents it, and what the prompt shape tells you

*Worked out 2026-08-25. Mechanics verified in research.md, "What a TPM2 keyslot does on a UKI it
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

`tpm2_unseal()` supplies the PIN, *then* evaluates the PCR policy (research.md has the call
order), so on a non-enrolled UKI the user may be asked for the PIN first and only then dropped
to the passphrase.

**Corollary, and it is a security one: a PIN prompt is not evidence that the enrolled UKI is
running.** Never document it as one. This is the same phishing surface as before, now visible
in the ordinary non-adversarial case too.

### "Passphrase prompt instead of PIN prompt = tampering?" — a weak signal, and the natural
response to it is harmful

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

---

## Research backing this idea

Sourcing and reasoning too long for this file live alongside it, one file per topic. They are
background, not spec, and they are deleted together with this idea:

- [`tpm2-auto-unlock/pcr-registers.md`](tpm2-auto-unlock/pcr-registers.md) — what each PCR
  register measures and what moves it.
- [`tpm2-auto-unlock/ubuntu-tpm-fde.md`](tpm2-auto-unlock/ubuntu-tpm-fde.md) — what Canonical's
  snapd/secboot stack binds to, and the `PCR_UNUSABLE` failure on firmware advertising `dbt`.
- [`tpm2-auto-unlock/pcr7-fragility.md`](tpm2-auto-unlock/pcr7-fragility.md) — fact-check of the
  "PCR 7 is brittle" claims, and the upstream consensus against sealing to it.
- [`tpm2-auto-unlock/incusos-signed-policies.md`](tpm2-auto-unlock/incusos-signed-policies.md) —
  the PCR 15 phase gate, and IncusOS arriving at signed policies independently.

**Verified platform behaviour does not live here** — it goes to `research.md`, which outlives this
idea. These files hold only the sourcing and the reasoning.
