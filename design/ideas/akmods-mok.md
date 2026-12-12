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

## Next steps

1. Reply in rhbz#2592936:

   > Thanks! I opened a pull request: https://src.fedoraproject.org/rpms/akmods/pull-request/35
   >
   > It restricts the generated key to module signing and adds a note to README.secureboot on
   > replacing existing keys. For rhbz#2070866, a separate certificate without this restriction
   > would still work for signing kernels.
   >
   > One correction to my report: re-signing modules that are already built needs
   > `akmods --rebuild`, not `akmods --force`.

2. Ask in the PR for f45 as well; its description does not mention it.
3. Watch the PR: Packit's scratch builds (rawhide, eln), then the maintainer's review.
4. Once merged, wait for the akmods update to reach Fedora 45.

## Once the fix ships

Cut that README section down to re-keying an akmods key enrolled before the fix, and say which
akmods release carries it. Update `D_akmods_mok`, which calls the fix filed. Then delete this file.
