# How brittle PCR 7 really is: a fact-check, and the upstream consensus

*Research backing [`../tpm2-auto-unlock.md`](../tpm2-auto-unlock.md). Background for the
design work, not spec — researched 2026-08-25. Verified platform behaviour belongs in
`research.md`; what lives here is the sourcing and reasoning behind the design choices, and it
dies with the idea.*

## Fact-check of the "PCR 7 is brittle" claims

The framing *"PCR 7 is meaningful — it does measure what it's supposed to — but it's had a
rocky, brittle track record in practice"* holds up. The supporting claims are mostly accurate,
with three that need correcting.

### ✅ True — BitLocker's certificate requirement and the PCR 0,2,4,11 fallback

Microsoft's own words, verbatim: *"BitLocker only accepts the Microsoft Windows PCA 2011
certificate to be used to sign early boot components that will be validated during boot. Any
other signature present on boot code will cause BitLocker to use TPM profile 0, 2, 4, 11 instead
of 7, 11."* The docs name option ROMs specifically: *"UEFI CA can be used to sign third-party
applications, Option ROMs or even third-party boot loaders… In this case, BitLocker switches to
PCR 0, 2, 4, 11."*

### ⚠️ Overstated — "PCR7 binding fails outright"

The same Microsoft page says *"Windows is secure regardless of using TPM profile 0, 2, 4, 11 or
profile 7, 11."* "Binding Not Possible" in `msinfo32` means BitLocker declines to use the *PCR 7
profile* and measures exact binary hashes instead — not that encryption fails. The real
user-visible consequence is narrower: **automatic Device Encryption** on consumer Windows
requires PCR 7 binding, so it silently doesn't turn on. Explicit BitLocker still works.

The prevalence claim ("gaming motherboards, dGPU laptops, multi-vendor-firmware machines") is
anecdotal but very well attested — Dell, HP and ASUS all carry KB articles or long forum threads
on it, and the mechanism (a third-party-CA-signed option ROM in the chain) predicts exactly
that population.

### ✅ True — HP's April 2026 BIOS updates

HP acknowledged (advisory 11 May 2026) that BIOS **01.04.05 Rev A**, pushed in April 2026 to
*"all HP Commercial Notebooks, Commercial Desktops, and Workstation Computers"*, altered Secure
Boot variables and therefore the TPM measurements: *"Because these measurements no longer match
the values BitLocker sealed its key against, the chip refuses to release its cryptographic key."*
The recovery loop genuinely persisted past a correct key: *"After entering the correct BitLocker
password, which will allow a successful boot to the Operating System, the computer may boot to
the same BitLocker recovery screen again upon reboot."* Rolling the BIOS back was the working
workaround. This one is a clean, vendor-confirmed instance of a firmware update silently moving
PCR 7.

### ✅ True, but it is a *separate* incident — the TCG event-log ordering bug

The "extra authority event in the wrong place" report is real, but it is an **ASUS Z690**
motherboard on firmware 2305, not part of the HP episode — the two got merged into one paragraph.
The log contained an `EV_EFI_VARIABLE_AUTHORITY` event carrying a `dbx` signature *before* the
`EV_SEPARATOR`, followed by a valid one after it, which violates the TCG spec and made PCR 7
structurally unusable regardless of user configuration. BitLocker reported *"BitLocker determined
that the TCG log is invalid for use of Secure Boot"*.

This is not a Windows-only hazard, and secboot's own PCR 7 documentation states the same
requirement: the profile *"will only generate a policy that works for devices … which measure the
secure boot configuration events in the correct order (SecureBoot -> PK -> KEK -> db -> dbx)"*.
secboot additionally carries a `shimFixVariableAuthorityEventsMatchSpec` quirk flag, gated on
shim ≥ 15.3, because **shim itself changed how it measures authority events into PCR 7** — so a
shim upgrade can move PCR 7 too.

### ❌ Wrong on the details — "Microsoft's April 2026 updates changed how Windows measures PCR7"

Something real happened, but not that. Per Microsoft's known-issue text for **KB5083769 /
KB5082052 (April 2026)**, the update makes the **2023-signed Windows Boot Manager** the default
on machines that already have the **Windows UEFI CA 2023** certificate in the Secure Boot `db`.
Booting a *different boot manager binary* changes PCR 7's value. Windows did **not** change its
measurement method.

Two further corrections:

- Not "mass" — Microsoft scopes it to devices with *an unrecommended BitLocker Group Policy
  configuration*: it only bites when a policy **explicitly forces PCR 7 into the validation
  profile even though binding is reported "Not Possible."** Under default behaviour Windows
  picks the profile itself and the issue does not occur.
- The prompt is **one-time**, not per-boot: *"the BitLocker recovery key only needs to be entered
  once – other (and following) restarts will not trigger the BitLocker recovery screen, as long
  as the policy configuration remains unchanged."*

The durable, transferable lesson is still exactly the one the quote is reaching for, and it
applies to Linux verbatim: **a Secure Boot certificate transition moves PCR 7 even when nothing
the user controls has changed.**

### ⚠️ True in outcome, wrong in framing — the DMA-protection BIOS setting

Users really have traced "PCR7 binding is not supported" to Kernel DMA Protection state and to
an ACPI deep-sleep (S4/S5) setting. But DMA protection is **not** unrelated to security, and its
effect on PCR 7 is **by design, not a quirk**: the TCG PC Client spec defines an `EV_EFI_ACTION`
event with the string `"DMA Protection Disabled"` measured *into PCR 7*, alongside `"UEFI Debug
Mode"`. Canonical's secboot reads exactly these:

```go
// checkSecureBootPolicyPCRForDegradedFirmwareSettings checks PCR7 for the indication of degraded
// firmware settings:
//   - Whether a debugging endpoint is enabled … ErrUEFIDebuggingEnabled
//   - Whether DMA protection was disabled at some point … ErrInsufficientDMAProtection
```

and snapd threads an `AllowInsufficientDmaProtection` escape hatch through to
`sb_efi.WithAllowInsufficientDmaProtection()`. So the honest version of the claim is: *PCR 7
deliberately records firmware security posture, which means firmware settings most admins never
think of as "boot chain" nonetheless change it.* Still a fragility argument — a better one,
actually, because it is intentional rather than accidental.

### ✅ True — the Insyde firmware bug

**CVE-2023-30633**, INSYDE-SA-2023045, CVSS 6.1, in InsydeH2O's `TrEEConfigDriver`. A
compromised device could *"masquerade as a healthy device by extending arbitrary values into
Platform Configuration Register (PCR) banks"*, and exploitation *"requires physical access to a
target victim's device, or an attacker would already have had to compromise a legitimate user's
credentials."* Accurately reported. Note the threat-model overlap: physical access is precisely
the Evil Maid this project targets, so this is a firmware-integrity dependency of *any*
TPM-sealed design, PCR 7 or not.

## Independent confirmation that PCR 7 is the wrong anchor for us

The upstream Linux consensus already points away from sealing to PCR 7 directly:

- The **ArchWiki** `systemd-cryptenroll` page warns that PCR 7's state changes when firmware
  certificates change — *implicitly by fwupd* (a `dbx` push) or explicitly by rotating Secure
  Boot keys — risking lockout, and states the recommendation plainly: **do not bind disk
  encryption to PCR 7**, with systemd intending to move to *"signatures of PCR values with
  either pcrlock policies or signed public key based policies."*
- Fedora and Arch users have reported exactly this lockout after an fwupd firmware update.
- **systemd v258 already acted on it**: a bare `systemd-cryptenroll --tpm2-device=auto` no longer
  defaults to PCR 7 (see research.md, "TPM2 unlock vs. UKI rebuilds").
- secboot's own doc comments describe the PCR 7 and PCR 4 profiles as **"inherently fragile"**,
  because pre-OS drivers and system-preparation applications land in both and *"it is not possible
  to pre-generate policy to accomodate updates of these components."*

**This does not change the proposal — it strengthens it.** The signed-PCR-policy design
(`ukify --pcr-private-key` + `systemd-cryptenroll --tpm2-public-key`, binding **PCR 11**, gated
to the initrd phase) sidesteps every failure mode catalogued here: `dbt` firmware, `dbx` pushes,
certificate transitions, option ROMs, shim measurement changes, TCG log ordering bugs, and DMA
settings all live in PCR 7 / PCR 4 / PCR 2, none of which the policy would touch. Item 7 of
"What the design work actually is" ("What still breaks the policy") in
[`../tpm2-auto-unlock.md`](../tpm2-auto-unlock.md) should be read with this file in hand — and
the answer it lands on is that **not binding PCR 7 at all** is the
feature, not a compromise.

**Sources**: [Microsoft Learn — PCR7 configuration "Binding not possible"](https://learn.microsoft.com/en-us/troubleshoot/windows-server/setup-upgrade-and-drivers/pcr7-configuration-binding-not-possible),
[Dell KB 000203995](https://www.dell.com/support/kbdoc/en-us/000203995/platform-configuration-register-7-binding-not-possible-message-when-used-with-tpm-and-bitlocker),
[HP Support Community — April 2026 BIOS updates BitLocker looping](https://h30434.www3.hp.com/t5/Business-Notebooks/April-2026-BIOS-Updates-BitLocker-Looping-SecureBoot-UEFI/td-p/9643448),
[Windows Latest — HP admits its latest BIOS update is bricking Windows 11](https://www.windowslatest.com/2026/05/26/hp-admits-its-latest-bios-update-is-bricking-windows-11-with-bitlocker-loop-blocking-secure-boot-2023-fix/),
[ASUS ROG forum — TPM PCR7 binding fails due to firmware breaking TCG spec](https://rog-forum.asus.com/t5/gaming-motherboards/tpm-pcr7-binding-fails-due-to-firmware-breaking-tcg-spec/td-p/919252),
[Mindcore — April 2026 Windows security updates can trigger a one-time BitLocker recovery screen](https://blog.mindcore.dk/2026/04/the-recent-april-2026-windows-security-updates-can-trigger-a-one-time-bitlocker-recovery-screen-on-startup/),
[Microsoft Q&A — PCR7 binding not possible / Kernel DMA Protection](https://learn.microsoft.com/en-us/answers/questions/3898114/pcr7-binding-not-possible),
[Insyde SA-2023045 (CVE-2023-30633)](https://www.insyde.com/security-pledge/SA-2023045),
[GHSA-wj2j-qwcf-cfcc / CVE-2026-32606 — IncusOS LUKS encryption bypass](https://github.com/lxc/incus-os/security/advisories/GHSA-wj2j-qwcf-cfcc),
[lxc/incus-os issue #707](https://github.com/lxc/incus-os/issues/707),
[lxc/incus-os issue #792](https://github.com/lxc/incus-os/issues/792),
[ArchWiki — systemd-cryptenroll](https://wiki.archlinux.org/title/Systemd-cryptenroll),
[secboot `efi/preinstall/check_host_security.go`](https://github.com/canonical/secboot/blob/master/efi/preinstall/check_host_security.go),
[secboot `efi/shim_load_handler.go`](https://github.com/canonical/secboot/blob/master/efi/shim_load_handler.go).
