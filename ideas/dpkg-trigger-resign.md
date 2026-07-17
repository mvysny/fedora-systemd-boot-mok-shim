# dpkg trigger for re-signing systemd-boot

**Problem**: the APT post-invoke hook runs after all dpkg postinsts. On a systemd-boot
upgrade, the postinst's `bootctl update` runs first and deploys the previous
`.efi.signed` to `EFI/systemd/` and `EFI/BOOT/`. The APT hook then corrects
`EFI/systemd/`, but `EFI/BOOT/` isn't updated until the next boot.

**Idea**: use a dpkg file trigger instead of (or in addition to) the APT hook:

```
interest-noawait /usr/lib/systemd/boot/efi/systemd-bootx64.efi
```

The trigger fires when the watched file changes during dpkg processing — i.e., when
`systemd-boot-efi` is upgraded. The signing script runs as part of dpkg processing,
**before** the `systemd-boot` postinst calls `bootctl update`. This means `.efi.signed`
is already current when `bootctl update` picks it up, and all ESP locations get the
new signed version immediately.

**Prior art**: a blog post by copyninja describes this exact approach for personal
Secure Boot setups.

**Complication**: dpkg triggers require either a `.deb` package or manually placing
files in `/var/lib/dpkg/info/` (unconventional and fragile). For a standalone install
script, the APT hook is simpler and more robust.

**Deferred because**: the ordering issue is minor (one boot with the old signed version
at `EFI/BOOT/`, which is still functional) and `systemd-boot-update.service` catches up
on the next boot. The APT hook + step 3 correction is sufficient for the initial version.
