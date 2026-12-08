# Akmods MOK

**Status**: waiting on rhbz#2592936. The plan is done (2026-12-08): `R_akmods_mok`,
`D_akmods_mok`, the README's *Known Limitations*, and `verify` check 18.

**Problem**: the README tells akmods users to generate the key module-only by hand, because
akmods' `cacert.config.in` does not do it yet.

Once rhbz#2592936 ships, cut that README section down to re-keying an akmods key enrolled
before the fix, and say which akmods release carries it. Then delete this file.
