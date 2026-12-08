# Akmods MOK

**Status**: open, split out of `fedora-fork.md` 2026-12-08. Nothing checked yet.

**Problem**: Fedora's `akmods` (NVIDIA etc.) creates its own MOK in `/etc/pki/akmods/` when
used. Not present on the development VM. Decide whether to reuse it or keep a separate
`/etc/mok` key.

- Check whether the akmods key carries the module-signing-only EKU. If it does, shim will not
  accept it for boot images and two keys are required, as with Ubuntu's DKMS MOK
  (`R_dkms_mok`, whose **Ubuntu-sourced** line names this check).
