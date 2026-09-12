# ubuntu-systemd-boot-mok-shim — AGENTS.md

An index, not a manual: each entry is the one-line invariant ("what you must not break") plus
pointers to where the truth and its rationale live — a script's comment header, a decision
(`See D_<slug>`), a requirement (`See R_<slug>`). Never the explanation itself. **Size cap: 34 KB.** Over
it, garbage-collect by moving, never summarising: a rationale to its `D_`, a per-script rule to
that script's comment header, a cross-step flow to `design/solution.md`, a directory's own
invariants and file map to that directory's `AGENTS.md` (`ls */AGENTS.md` for the set; ≤ 10 KB
each, loaded only when work touches the directory). `CLAUDE.md` is exactly `@AGENTS.md`, here
and beside every nested `AGENTS.md`.

## What this is

A documented procedure plus three bash scripts that replace GRUB with a MOK-signed
systemd-boot and MOK-signed Unified Kernel Images, closing the Evil Maid gap on Ubuntu 26.04+.
Ubuntu owns the whole pipeline this drives — shim, `kernel-install`, ukify, dracut,
systemd-boot's own dpkg hooks. This project owns only the parts Ubuntu does not ship: MOK
creation and enrollment, putting a signed systemd-boot at `grubx64.efi`, keeping it there
across package updates, and telling the user what is left to do in firmware.

## Design docs

Rationale and reference live under `design/`; this file holds only what its header says it may.
Each file has one audience and *what it is allowed to own*; every file's preamble states its
entry shape and how to cite it. This section is the whole contract — nothing outside the repo
is needed to follow it.

| File | Owns | Loaded? |
|---|---|---|
| `README.md` | the operator running this on their own laptop: the threat model, install, day-to-day operation, recovery | — |
| `AGENTS.md` (this) | what you must not break from a distance; the module map; this table — its rules are in its header | **every turn** |
| `design/requirements.md` | what must hold — `R_` entries, stated not argued | lazy |
| `design/solution.md` | **the spec for `install`** — boot chain, preconditions, steps in order, ongoing maintenance; **when it and the script disagree, the script is wrong** | lazy |
| `design/solution-verify.md` | **the spec for `verify`** — output contract and the checks in order; same authority | lazy |
| `design/decisions.md` | why this and not that — `D_` entries, roads not taken | lazy |
| `design/research.md` | verified facts about the boot chain we build on — shim and the MOK store, systemd-boot and `bootctl`, `kernel-install` and its plugins, ukify, dracut, dpkg, LUKS/TPM2 in the initrd — each claim `[docs]` / `[src]` / `[verified]` / `[unverified]` | lazy |
| `design/testing.md` | how the test harness works and why: what Docker can and cannot reach, the BATS mocking patterns, what no harness can cover | lazy |
| `design/ideas/` | not yet decided — one file per idea (plus an optional same-stem sidecar folder for its research), `ls` is the index, deleted on graduation | transient |
| each script's comment header | that script's own truth: what it does, its arguments, env knobs and prerequisites | source of truth |

Rules that keep the split from drifting:

- **One home per fact; the others link.** A one-line restatement that saves a jump is fine —
  repeat the *fact*, defer the *explanation*. Compressing a `D_` entry into a bullet here is a
  third copy, not a summary.
- **`decisions.md` argues, `requirements.md` states, `research.md` is about *them* not us,
  `solution.md` / `solution-verify.md` compose and never argue.** A paragraph explaining *why*
  in any file but `decisions.md` has drifted; move it and cite the `D_`.
- **A `D_` is earned by what happened, not by having had an alternative:** it shaped what the
  project is (reverse it and the README's first paragraph changes — shim-plus-MOK, systemd-boot,
  ukify, the Ubuntu floor), or it cost research the next person would otherwise redo. A tool
  among equals, a flag, an output prefix, a version bump — a comment at the site of the choice,
  never an entry. Only decisions already taken; ideas, TODOs and open questions go to
  `design/ideas/`. A shipped decision that is reversed keeps its entry as a tombstone. Nothing
  about `design/` itself or its tooling is an entry.
- **An `R_` is a promise the README's pitch makes, made an official rule — and the owner writes
  it.** An agent never adds, edits or retires one; it proposes, in conversation or as a drafted
  entry in `design/ideas/`. The owner's ruler: allow the opposite everywhere — is it still the
  pitched project? "The initrd is never loaded unverified", "no firmware key database is ever
  touched" → not the same project → `R_`. "The APT hook has no `|| true`", "every ESP copy is
  written by the same `cp` list" → broken in places, same project → an *invariant*: one line in
  this file, named in the promise's *Enforced by*, no `R_`. "Ubuntu 26.04+", "apt runs `-qq`" →
  one line, a comment header or a convention.
- **An invariant is one line here, and nothing more:** the rule, at most one clause of
  consequence, `T_<slug>` if tripwired, `See D_<slug>` only when a `D_` exists — no fork, no
  cite; the agent has the script. A line that will not fit belongs in that script's comment
  header.
- **Slugs:** `D_` decisions, `R_` requirements, `T_` tripwires (cited from a requirement's
  *Enforced by* or a seam line here, defined by the check), `Q_` open questions inside
  `design/ideas/` only — a durable doc never cites a `Q_`. Underscores throughout, backticked
  in prose, cited by slug never by position; `grep '^## D_' design/decisions.md` is the index.
- **`design/verify_design_tripwires.sh`** fails on any cited `D_` / `R_` without a heading, a
  `T_` without a check, an oversized `AGENTS.md`, or a `CLAUDE.md` that isn't the shim. Run it
  before committing a doc change.

### Ideas & their graduation

An idea graduates the moment it is acted on, and graduation is not done until its file (and any
sidecar folder `design/ideas/<name>/`) is gone. An idea and its sidecar are one unit — created,
read, graduated and deleted together, so read the sidecar files too and promote their nuggets
the same way. Where the lasting nuggets land:

- the choice made + the alternatives rejected → a `D_` entry in `design/decisions.md` if it
  passes the gate above; otherwise a comment at the site of the choice
- a promise the pitch makes that must hold from now on → a proposal for the owner, who writes
  the `R_` entry in `design/requirements.md`; the invariant that keeps one → a line in this file
- a new script, or a changed responsibility → one line in the module map below
- what `install` or `verify` must now do → `design/solution.md` / `design/solution-verify.md`
- verified behaviour of the boot chain we build on → `design/research.md`, with a provenance
  marker; **never leave it in a sidecar**, which dies with the idea
- how one script works and why it is shaped so → its comment header
- what a user or operator must know → `README.md`
- a cross-cutting invariant ("never …") → one line in this file: rule, `T_<slug>` if tripwired,
  `See D_<slug>` if a `D_` exists
- work deferred *as a consequence of a logged decision* → that entry's *Consequences*

## Invariants

- **Never run `install`, or any NVRAM-writing `efibootmgr` / `mokutil` command, on the development host.** `install` deletes UEFI boot entries; a buggy run can take the host's own with them and leave it unbootable. Development and tests run in `docker run --rm ubuntu:26.04`. (`verify` is read-only and is meant to be run on a real machine.) See `design/testing.md`.
- **Every ESP copy of systemd-boot is written from `.efi.signed`, and all three are written together.** Dropping one leaves an unsigned or stale binary that Secure Boot rejects on the path that uses it. The list lives in `design/solution.md` step 9 and in the APT hook, and must stay identical in both. See `D_signed_fallback_cp`.
- **Nothing in the boot-critical path gets `|| true`.** A silent failure here leaves GRUB at `grubx64.efi` or a kernel with no UKI — unbootable or insecure, with nothing in the log. See `D_apt_hook`.
- **`root/` is the single source of truth for the static config files.** `install` copies them verbatim and `verify` compares the installed copies byte for byte, so a change to either side alone makes `verify` fail on a correct install. See `D_config_ownership`.
- **Generated files carry the ESP path literally, never `$ESP`.** `apt.conf` performs no shell expansion, so a variable that survives into the written hook silently does nothing. See `D_esp_path_detection`.
- **`install` edits no file it does not own**, `/etc/crypttab` above all. The one exception is the ESP's `/etc/fstab` line, for `umask=0077`. See `D_luks_tries`.
- **Nothing reads under `/sys/firmware` except through `EFI_SYS_DIR`.** A hardcoded path there makes that branch untestable — Docker masks `/sys/firmware` and cannot be bind-mounted over it. `/etc/os-release` and `/proc/cmdline` are real inside the container and need no knob.

## Module map

- `install` — the whole procedure, in the step order of `design/solution.md`; two runs with a MOK-enrollment reboot between.
- `verify` — read-only health check of a live setup, the numbered checks of `design/solution-verify.md`.
- `rebuild-ukis` — `kernel-install add` for every kernel in `/boot/vmlinuz-*`; the repair path, also called by `install` step 11.
- `run_tests` — runs the BATS suite inside `ubuntu:26.04`.
- `root/` — mirrors the target filesystem for the static config files `install` copies in verbatim.
- `test/` — `install.bats`, `verify.bats`, and vendored `bats-core` / `bats-mock` / `bats-support` / `bats-assert` under `helpers/`.

## Conventions

- **Bash, `set -euo pipefail`.** The one deliberate exception is `verify`, which uses `set -uo pipefail` so a failing check does not abort the remaining ones — cascading failures are the point.
- **Fail loudly.** Every error aborts with a message naming what failed; soften a specific case only when experience has shown it warrants it.
- **Output:** informational messages to stdout with a `>>>` prefix so they survive apt's noise; `ERROR:` / `WARNING:` / `BUG:` to stderr with their own prefix and no `>>>`. apt runs `-qq`.
- **Tests: BATS with bats-mock.** `stub`/`unstub` where the call sequence is fixed; a hand-written dispatcher in `$BATS_MOCK_BINDIR` where a command is called repeatedly with varying arguments, always with a loud `*)` catch-all. Pattern: `test/install.bats`.
- **Ubuntu 26.04+ only.** See `D_ubuntu_floor`.

## Commands

- `bash run_tests` — the full suite in Docker; pulls packages from the network, allow up to 5 minutes.
- `design/verify_design_tripwires.sh` — doc-layer tripwires; run before committing a doc change.
- `docker run --rm -it ubuntu:26.04 bash` — where every `dpkg`/`apt` experiment happens, never on the host.

## Working on this codebase

- **If the two specs contradict each other, stop and ask** — that is a bug in the specs, not something to resolve in code.
- **`verify` is read-only and must stay so.** It is what a user runs when something is already wrong; a repair side effect would destroy the evidence.
- **Docker cannot reach UEFI at all** — no NVRAM, no real `mokutil`, no real `efibootmgr`, and `/sys/firmware` is masked by a hardcoded Docker security feature that bind-mounts cannot defeat. Anything touching those is stubbed, and the last 20–30% of `install` is untestable by construction. See `design/testing.md`.
- **A boot-chain change cannot be proven by tests.** `sbsign` producing a signature real firmware accepts, `kernel-install` producing a bootable UKI, and the machine actually booting are all outside the harness; `design/ideas/qemu-ovmf-integration-tests.md` is the standing idea for closing part of that gap.

*Layout seeded from the `design-docs` skill (mvysny, `~/.claude/skills`); this project needs
nothing from it.*
