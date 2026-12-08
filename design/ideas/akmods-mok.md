# Akmods MOK

**Status**: steps 1–3 done 2026-12-08. The facts are in `R_akmods_mok`, the decision in
`D_akmods_mok`, and the user guidance in the README's *Known Limitations*. The upstream fix is
filed as rhbz#2592936. Step 4 is left.

**Problem**: until akmods ships the fix, an enrolled akmods key can sign the boot chain
(`D_akmods_mok`). Only the README warns about it; `verify` does not notice.

## Plan

4. **`verify` check**: warn about every enrolled MOK that lacks the module-only EKU, other
   than ours and shim's vendor certificate (`fedoraca`, listed in every `--list-enrolled`;
   `R_shim_trust_sources`). Then update `D_akmods_mok`'s cost line and delete this file.

Once rhbz#2592936 ships, cut the README recipe down to re-keying an akmods key enrolled
before the fix.
