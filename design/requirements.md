# Requirements

What must hold — the promises the README's pitch makes, as official rules. One entry per
promise. A requirement *states*; it never argues: the fork behind it, if there is one, is a `D_`
entry it cites.

- **Owner-written.** An agent never adds, edits or retires an entry here; it proposes one — in
  conversation, or as a drafted entry in `design/ideas/<slug>.md` — and the owner moves it in.
- A requirement is a promise the README's pitch makes — what this project does differently, or
  better, than the alternatives. The owner's ruler for a proposal: **allow the opposite
  everywhere — is it still the pitched project?** "The initrd is never loaded unverified", "the
  firmware's own key database is never touched" → not the same project → an entry. "The APT hook
  has no `|| true`", "every ESP copy is written from the same `cp` list" → broken or different in
  places, same project → not an entry: an *invariant* — the rule that *keeps* a promise — is an
  `AGENTS.md` one-liner, named here under *Enforced by*; "Ubuntu 26.04+" or "apt runs `-qq`" is
  one convention line.
- One file per pitch, at the root beside the README that makes it.
- Cite by slug — `R_<slug>`. `grep '^## R_' design/requirements.md` is the index.
- Shape: `## R_<slug> — <the promise in its operational form, one sentence>`, then **Status**
  (Active, or Retired <date> — see `D_<slug>`), **If violated** (the observable failure, one or two
  sentences — not the argument, which is the `D_`'s), **Enforced by** (a test, a tripwire cited as
  `T_<slug>` — this line is that slug's home — or "review only"), **See** (the pitch passage and
  the `D_` entries behind it).
- A retired requirement stays as a tombstone. A requirement that wants a *Rejected:* section is a
  decision — move it to `decisions.md`.
- **The first entry is the ruler**: later entries are trimmed to its length, never the other way
  round.

---

## R_evil_maid_closed — An attacker with brief physical access to the powered-off machine cannot leave behind code that runs on the next boot: every link from firmware to userspace is signed, and everything those links protect sits on an encrypted root

**Status:** Active.
**If violated.** The one thing the README's opening promises is back: someone borrows the
machine for a few minutes, plants a keylogger in early boot, and the owner types their disk
passphrase into it. A single unprotected link is enough — an unsigned payload component, or a
plaintext filesystem holding anything the chain trusts — however well the rest is defended.
**Enforced by.** The signing half by `verify`'s signature checks, named under
`R_signed_boot_payload`. The encryption half only by documentation today: `solution.md` lists an
encrypted root among the preconditions but `install` does not yet test for one, even though the
MOK private key lives at `/etc/mok/MOK.key` on the root filesystem. The firmware settings no
script can make are covered by the README's "Further Steps" and `install`'s closing reminder
(`D_further_steps_manual`).
**See.** README "The Problem: Evil Maid Attack on GRUB" and "Prerequisites", `D_shim_mok`,
`D_mok_key_params`, `D_further_steps_manual`.

## R_signed_boot_payload — Everything the firmware hands control to is verified before it runs, and that includes the initrd: kernel, initrd and command line ship as one signed image, so altering any of them invalidates the signature

**Status:** Active.
**If violated.** An attacker with brief physical access edits the initrd on the unencrypted ESP
or `/boot` and the machine boots it anyway — the exact attack the README's first section says
this closes. A boot path that loads any payload component from outside the signed image reopens
it, even if everything else is signed.
**Enforced by.** `verify` checks a MOK signature on every UKI and on `grubx64.efi`; `uki.conf`
makes signing part of every `kernel-install` run; the "every ESP copy of systemd-boot is written
from `.efi.signed`" invariant in `AGENTS.md`.
**See.** README "The Problem" and "The Solution", `D_shim_mok`, `D_ukify`.

## R_never_brick — No failure of this setup can leave the machine unable to boot: the firmware's own key database (PK/KEK/db) is never touched, and every failure is recoverable by re-enrolling a MOK or turning Secure Boot off

**Status:** Active.
**If violated.** A user following the README ends up at a firmware that boots nothing signed,
recoverable only by a reflash or a CMOS reset — the risk the README explicitly promises MOK
enrollment does not carry. Any write to PK, KEK or db violates this whatever its purpose.
**Enforced by.** Nothing in `install` calls `efi-updatevar` or writes firmware key variables;
`install` blocks until the MOK is enrolled, so `grubx64.efi` is never replaced before shim can
verify it. Otherwise review.
**See.** README "The Solution" and "Recovery", `D_shim_mok`, `D_mok_lifecycle`.

## R_no_tpm_required — The boot chain is verified by signature, never by measurement: it works unchanged on a machine with no TPM, a cleared TPM, or a replaced one

**Status:** Active.
**If violated.** A machine with no TPM, or one whose TPM was cleared or swapped, stops booting
or silently loses its protection — after a README that says up front that no TPM is required and
none is used.
**Enforced by.** No `install` step touches the TPM; TPM2 auto-unlock stays an idea
(`design/ideas/tpm2-auto-unlock.md`) and, if it ever ships, must be opt-in with the passphrase
keyslot retained. Otherwise review.
**See.** README "Prerequisites" and "TPM2 and this setup".
