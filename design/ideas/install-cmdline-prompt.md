# install's cmdline prompt: whitespace, and no terminal

**Status**: open, found 2026-12-08 deploying to a testbed VM (`design/testbed.md`). Nothing
decided.

**Problem**: step 4 compares an existing `/etc/kernel/cmdline` with the line it derives from
`/proc/cmdline` (`D_cmdline_derivation`); when they differ it prints both and waits at `read -r`
for Enter. It goes wrong two ways:

1. **Whitespace counts.** Both sides lose only their trailing whitespace before the comparison.
   Fedora's Cloud image ships an `/etc/kernel/cmdline` with a double space after
   `rootflags=subvol=root`, while `/proc/cmdline` has single spaces, so `install` stops at a
   prompt whose two lines differ in spacing alone. It is the phantom diff `D_cmdline_derivation`
   already removed twice, for `systemd.machine_id=` and for the stub's `console=`.
   `grubby --update-kernel=ALL --args=…` rewrites the file with single spaces (seen on the
   testbed), so a file it last wrote does not show it.
2. **No terminal, no message.** With stdin at end of input — `ssh host 'sudo ./install'` with
   nothing piped in, or `</dev/null` — `read -r` fails, and `set -e` ends `install` with exit 1
   right after the prompt, with no `ERROR:` line naming what failed (AGENTS.md, *Fail loudly*).
   The testbed's `deploy` hit it and now answers the prompt with an empty line.

**Idea**:

1. Compare whitespace-normalised: on both sides, collapse runs of whitespace to one space and
   strip both ends, then compare. Print the lines as they are, so the admin still sees the file.
2. Fail loudly at end of input: `read -r || { echo "ERROR: …" >&2; exit 1; }`, naming the file
   and the two ways on: edit it to match, or run `install` from a terminal. A piped Enter still
   answers, as `test/install.bats` and the testbed's `deploy` do.
3. Tests in `test/install.bats`, step 4: a double space inside the file is no difference, as the
   trailing-space test already does for Anaconda's file; end of input exits 1 with the `ERROR:`.

**Open questions**:

- Whitespace inside a quoted value, `foo="a  b"`, is the kernel's and real. Normalising it too
  would hide a difference there; skipping quotes needs a parser. Is the rare case worth one?
- At end of input, fail, or keep the file as it is and go on, as Enter does? Failing keeps a
  person in the loop for an admin's edit; going on makes `install` scriptable, as a setup script
  driven by `verify`'s exit status wants (`D_verify_exit_status`).
