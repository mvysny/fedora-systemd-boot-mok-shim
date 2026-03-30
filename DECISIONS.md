# Design Decisions

Internal record of approaches considered, ruled out, and chosen. This complements
`README.md` (which documents decisions the user needs to know) with internal rationale
that doesn't belong in the user-facing guide.

---

## initrd tooling: dracut vs initramfs-tools

### Decision: dracut

This project targets Ubuntu 25.10 Desktop, which ships dracut as the default initrd
generator (replacing initramfs-tools). Since dracut is already present and is the
platform default, there is no reason to add a dependency on initramfs-tools or write
compatibility shims for it.

All UKI assembly instructions and `install` script steps assume dracut.

---

## Preventing GRUB from overwriting `grubx64.efi`

When `grub-efi-amd64-signed` is updated via apt, its postinst calls `grub-install`,
which copies `/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed` to
`/boot/efi/EFI/ubuntu/grubx64.efi`, overwriting our UKI.

### Investigation findings (2026-03-30, Ubuntu 25.10)

- Postinst script calls `grub-install --target=x86_64-efi` (a compiled ELF binary), not
  dpkg file extraction.
- The install only runs if `/boot/grub/x86_64-efi/core.efi` exists — which is always true
  on an installed system.
- `grub-install` copies `/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed` to
  `/boot/efi/EFI/ubuntu/grubx64.efi` (confirmed via MD5 hash match).
- `grub-efi-amd64-signed` ships no dpkg triggers file.

### Ruled out

- **Remove GRUB packages**: `shim-signed` is essential; apt blocks removing it and its
  dependency `grub-efi-amd64-signed`.
- **`apt-mark hold` on GRUB packages**: Risks blocking `shim-signed` updates and causing
  apt dependency errors.
- **`dpkg-divert`**: Only intercepts dpkg file extraction. Since `grub-install` writes to
  the ESP at runtime, diversions are not respected.
- **dpkg trigger**: `grub-efi-amd64-signed` ships no triggers file; setting one up from
  an external installer script is complex and fragile.

### Decision: APT post-invoke hook

Add a `DPkg::Post-Invoke` hook in `/etc/apt/apt.conf.d/99-uki-restore` that re-copies
the UKI over `grubx64.efi` after every apt operation.

```
DPkg::Post-Invoke { "cp /boot/efi/EFI/ubuntu/uki.efi /boot/efi/EFI/ubuntu/grubx64.efi || true"; };
```

Pros: simple, self-healing, doesn't block any package updates.
Con: runs on every apt invocation, but is a cheap no-op when grub wasn't touched.

### Implementation

In the `install` script, write `/etc/apt/apt.conf.d/99-uki-restore` containing:

```
DPkg::Post-Invoke { "cp /boot/efi/EFI/ubuntu/uki.efi /boot/efi/EFI/ubuntu/grubx64.efi || true"; };
```
