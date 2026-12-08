# Shutting out a replacement boot chain

**Status**: brainstorm, opened 2026-12-08. Nothing decided.

**Problem**: whoever can write the ESP can swap the whole chain for a different, fully signed
one and show a fake passphrase prompt (`R_shim_trust_sources`, `D_evil_maid_scope`). A firmware
password and no removable-media boot make that take the disk out of the machine, which is still
minutes on a laptop with an M.2 slot. The three ways in:

1. Stock Fedora GRUB at `EFI/fedora/grubx64.efi`: it boots the stock initramfs on `/boot`.
2. A Type 1 entry in our own systemd-boot: a Fedora-signed kernel with the attacker's initrd.
3. Another distribution's Microsoft-signed shim at `EFI/fedora/shimx64.efi`, with that
   distribution's GRUB and kernel.

## Directions to weigh

- **Firmware-owned keys, Microsoft's third-party CA left out of `db`.** The only
  verification-side fix for 3. Keep Windows' CA (dual boot) and Microsoft Option ROM UEFI CA
  2023, drop UEFI CA 2011/2023. Breaks **Never brick** where an option ROM, a GPU's above all,
  is signed only by the 2011 UEFI CA: a black screen with no way into setup. Could an opt-in
  mode check the machine's option ROMs first, from the TPM event log of a boot?
- **TPM attestation the user checks before typing the passphrase** (tpm2-totp, or a phrase
  sealed to PCR 7 + 4 that only the genuine chain can unseal and show). Detects all three
  ways in. Breaks **No TPM required** unless it is an optional layer; the passphrase
  stays the unlock and the TPM only proves the chain.
- **`MokListX` with Fedora's CA plus `MokIgnoreDB`.** Closes 1 and 2, not 3; costs
  MokManager, the fallback, likely fwupd and Windows from the systemd-boot menu. Rejected as a
  default in `D_evil_maid_scope`; only worth it combined with one of the above.
- **Empty `/boot` of the stock GRUB path** (`grub2/`, BLS entries, old initramfs). Makes 1
  need the attacker's own config and initrd on the ESP: more files, not a closed door.
- **Tamper evidence after the fact.** `verify` could compare `shimx64.efi` and
  `EFI/fedora/grub.cfg` with the RPMs' copies under `/usr/lib/efi/` and flag a Type 1 entry
  (check 17 does). Tells the user after one boot, which is too late for the passphrase but
  says to change it.

## Open questions

- Does shim 16.1 really skip `MokListX` certificate checks for a UKI's embedded kernel on
  hardware, as its source reads (`R_shim_trust_sources`)?
- Which laptops ship option ROMs signed only by the 2011 UEFI CA, and how would an opt-in mode
  know before it enrolls keys?
- Port the outcome back to the Ubuntu repo: the same three ways in apply there.
