# Akmods MOK

**Status**: PR open since 2026-12-12, waiting for the maintainer:
https://src.fedoraproject.org/rpms/akmods/pull-request/35. Our side is done since 2026-12-08:
`R_akmods_mok`, `D_akmods_mok`, the README's *Known Limitations*, and `verify` check 18.

**Problem**: the README tells akmods users to generate the key module-only by hand, because
akmods' `cacert.config.in` does not do it yet.

## Where it stands

- rhbz#2592936: the maintainer (kwizart) agreed on 2026-12-09 to restrict the key, and asked for
  a patch at https://src.fedoraproject.org/rpms/akmods. Their own RFE to sign kernels with the
  akmods key, rhbz#2070866, can use a separate certificate.
- The PR is commit `5a09256` against rawhide, from the fork `mavi123/rpms/akmods`, branch
  `module-only-eku`; the clone is `~/work/my/akmods`. It adds the `extendedKeyUsage` line to
  `cacert.config.in`, and a note to `README.secureboot` on checking and replacing an existing key.
- To change the PR: commit on that branch and `git push`. The clone's git config has fedpkg as the
  login helper for src.fedoraproject.org; it needs a browser on the same machine.
- Tested in a `fedora:45` container: `kmodgenca -a -f` with the patched template gives
  `Code Signing, 1.3.6.1.4.1.2312.16.1.2`. Not tested: the note's key replacement, end to end.
- Replied in rhbz#2592936 with the PR link, and asked in the PR for f45 too (2026-12-12).
- Packit's builds passed for rawhide and eln. Its two red checks on rawhide need no change:
  rpmlint reports the same 7 packaging errors as on PR 34, before our change; rpminspect only asks
  for a look at the changed `cacert.config.in` and `README.secureboot`. The same two are expected
  to fail on eln. Still running on 2026-12-12: installability on both, and eln's rpmlint,
  rpminspect and license check.

## Next steps

1. Wait for the maintainer's review; only a packager can merge. If asked about the red checks, the
   answer is above.
2. Look at the checks that were still running. Installability on eln errored on PR 34 as well.
3. Once merged, wait for the akmods update to reach Fedora 45. If f45 is left out, ask again.

## Once the fix ships

Cut that README section down to re-keying an akmods key enrolled before the fix, and say which
akmods release carries it. Update `D_akmods_mok`, which calls the fix filed. Then delete this file.
