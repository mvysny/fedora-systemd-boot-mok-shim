# Akmods MOK

**Status**: patch ready, not submitted (2026-12-12). Blocked on logging in to
src.fedoraproject.org: 504 Gateway Timeout. Our side is done since 2026-12-08: `R_akmods_mok`,
`D_akmods_mok`, the README's *Known Limitations*, and `verify` check 18.

**Problem**: the README tells akmods users to generate the key module-only by hand, because
akmods' `cacert.config.in` does not do it yet.

## Where it stands

- rhbz#2592936: the maintainer (kwizart) agreed on 2026-12-09 to restrict the key, and asked for
  a patch at https://src.fedoraproject.org/rpms/akmods. Their own RFE to sign kernels with the
  akmods key, rhbz#2070866, can use a separate certificate.
- Fedora account registered, FPCA signed.
- The patch is local only: `~/work/my/akmods`, branch `module-only-eku`, commit `5a09256`, based
  on rawhide. It adds the `extendedKeyUsage` line to `cacert.config.in`, and a note to
  `README.secureboot` on checking and replacing an existing key.
- Tested in a `fedora:45` container: `kmodgenca -a -f` with the patched template gives
  `Code Signing, 1.3.6.1.4.1.2312.16.1.2`. Not tested: the note's key replacement, end to end.

## Next steps

1. Log in at https://src.fedoraproject.org/rpms/akmods and click **Fork**.
2. `sudo dnf install fedpkg`: non-packagers can push only over HTTPS, and fedpkg does the login.
3. Push. The command is put together from fedpkg's source and not tried yet:

   ```
   cd ~/work/my/akmods
   git remote add fork https://src.fedoraproject.org/forks/USERNAME/rpms/akmods.git
   git -c credential.helper="/usr/bin/fedpkg gitcred" -c credential.useHttpPath=true push -u fork module-only-eku
   ```

4. Open the PR against `rawhide`; the description is in `~/work/my/akmods/.git/pr-description.md`.
   It asks for f45 too.
5. Reply in rhbz#2592936:

   > Thanks! I opened a pull request: LINK. It restricts the generated key to module signing and
   > adds a note to README.secureboot on replacing existing keys. For rhbz#2070866, a separate
   > certificate without this restriction would still work for signing kernels.
   >
   > One correction to my report: re-signing modules that are already built needs
   > `akmods --rebuild`, not `akmods --force`.

## Once the fix ships

Cut that README section down to re-keying an akmods key enrolled before the fix, and say which
akmods release carries it. Update `D_akmods_mok`, which calls the fix filed. Then delete this file.
