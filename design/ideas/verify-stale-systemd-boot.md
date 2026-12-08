# verify: notice a systemd-boot update the hook never signed

**Status**: open, found 2026-12-08 in the dnf-hook VM tests (T5). Nothing decided.

**Problem**: `rpm -U` and `dnf --noplugins` skip the dnf hook (`D_dnf_hook`). For a
`grub2-efi-x64` update `verify` notices — check 8 finds GRUB at `grubx64.efi` — but not for
`systemd-boot-unsigned`. RPM replaces the unsigned binary and leaves the unowned `.efi.signed`
alone (`R_rpm_unowned_files`), so `.efi.signed` and both ESP copies stay at the old version, all
three identical and MOK-signed: checks 9 and 10 pass. On the test VM, 262.2 installed this way
beside a 262-3 `.efi.signed` gave `verify` 18/18. The old systemd-boot keeps booting until the
next dnf transaction runs the hook; until then a systemd-boot fix — a security one included —
is installed but not in the boot path, and nothing says so. README and `D_dnf_hook` state the gap.

**Idea**: extend check 10 (Consistency), which already compares both ESP copies with
`.efi.signed`, by one comparison: `.efi.signed` against the installed
`/usr/lib/systemd/boot/efi/systemd-bootx64.efi`. A mismatch is a WARN whose remedy is `install`
(step 7 re-signs; any dnf transaction does too), so exit 2 (`D_verify_exit_status`). Then the
README and `D_dnf_hook` lose their "but not a systemd-boot update", and architecture.md's row 10
gains the comparison.

**How to compare** — the open question:

- **The version string**: each binary carries `LoaderInfo: systemd-boot <version>-<release>`
  (`262.2-1.fc45` on the test VM) in its `.sdmagic` section, the string `bootctl update`
  compares (`R_bootctl_update`); `grep -a -o 'LoaderInfo: systemd-boot [^ ]*'` reads it. It
  catches every update RPM can make, since even a rebuild bumps the release.
- **The bytes**: strip the signature from a copy of `.efi.signed` (`sbattach --remove`) and `cmp`
  it with the unsigned binary. Exact, but only if sbsign changes nothing else in the PE file —
  the checksum, the certificate table's alignment — which is untested.

**Test**: `test/verify.bats`, with an `.efi.signed` and an unsigned binary carrying different
`LoaderInfo` strings; on the testbed, T5's sequence reproduces it — `dnf downgrade
systemd-boot-unsigned`, then `rpm -U --noplugins` back to the newer one.
