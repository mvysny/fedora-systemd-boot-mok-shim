# Strip auto-injected `systemd.machine_id=` from the derived cmdline

**Decision: `/etc/kernel/cmdline` should NOT contain `systemd.machine_id=`. It is
derived machine state that kernel-install re-adds deterministically at build time.
The fix is for `install` to strip it from the cmdline it derives from `/proc/cmdline`,
the same way it already strips `BOOT_IMAGE=`.**

## Symptom

On an already-installed machine, re-running `./install` reports a cmdline diff and
asks to add `systemd.machine_id=<id>` — with no explanation:

```
>>>   Current file : root=UUID=… ro quiet splash crashkernel=…
>>>   Derived      : root=UUID=… ro quiet splash crashkernel=… systemd.machine_id=df0cf129…
```

The system boots fine without it in `/etc/kernel/cmdline`, so the prompt looks like a
real drift but is a phantom.

## Root cause: kernel-install injects it at UKI build time

`install` derives its target cmdline from the *running* kernel (`install:142`):

```sh
derived_cmdline=$(sed 's/BOOT_IMAGE=[^ ]* \?//' /proc/cmdline | sed 's/[[:space:]]*$//')
```

`/proc/cmdline` carries `systemd.machine_id=` because kernel-install bakes it into the
UKI's embedded `.cmdline` section whenever the entry-token equals the machine-id — which
is this project's layout (`bootctl install --make-machine-id-directory=auto`, no custom
entry-token → entry-token defaults to the machine-id). Verified in systemd 259 on the
target machine, `/usr/lib/kernel/install.d/60-ukify.install:203-205`:

```python
if (opts.entry_token == opts.machine_id and
    not any(opt.startswith('systemd.machine_id=') for opt in options)):
    options += [f'systemd.machine_id={opts.machine_id}']
```

The same guard exists for Type #1 BLS entries in `90-loaderentry.install:103-104`. Two
consequences follow from the guard:

- **It is build-time, not runtime.** The value lands in the UKI itself; that is why
  `/proc/cmdline` has it while `/etc/kernel/cmdline` does not.
- **It is idempotent.** The `not any(... 'systemd.machine_id=')` check means the built
  UKI ends up with the parameter exactly once whether or not `/etc/kernel/cmdline` lists
  it. Listing it buys nothing.

## What `systemd.machine_id=` actually does

It is a directive to PID 1: *if* `/etc/machine-id` is empty/uninitialized, seed it with
this value. It exists for stateless / first-boot / factory-reset images. On a normal
stateful install `/etc/machine-id` is already committed (and equals the injected value),
so the parameter is a boot-time no-op.

## Why keep it out of `/etc/kernel/cmdline`

| Reason | |
| --- | --- |
| **Policy vs. derived state** | The file is the admin's *chosen* parameters. `machine_id` is *computed* from `/etc/machine-id`, not chosen. |
| **No functional benefit** | The idempotent guard re-adds it at build time regardless; the UKI is identical either way. |
| **DRY** | The machine ID's canonical home is `/etc/machine-id`. A second copy can only drift (clone, machine-id reset). |
| **Portability** | Keeps `/etc/kernel/cmdline` machine-agnostic — safe to template / copy / commit to config management. Hard-coding one host's ID poisons that. |
| **No-op at boot** | On a stateful install it does nothing anyway. |

## Proposed fix (deferred — not yet implemented)

Strip `systemd.machine_id=` in the same derivation step that already strips
`BOOT_IMAGE=` (`install:142`), so the derived policy cmdline matches the clean file and
the phantom prompt disappears. Sketch:

```sh
derived_cmdline=$(sed -E 's/BOOT_IMAGE=[^ ]* ?//; s/systemd\.machine_id=[^ ]* ?//' /proc/cmdline \
  | sed 's/[[:space:]]*$//')
```

Notes for whoever implements it:

- **Anchor on the exact token `systemd.machine_id=`** so other `systemd.*` params are
  untouched. `machine_id` can appear at end-of-line, so the trailing-space handling must
  cope with both mid-line and end-of-line positions.
- This also fixes the **first-install path** (`install:144-146`), which currently writes
  `derived_cmdline` verbatim into a fresh `/etc/kernel/cmdline` — i.e. it would bake
  `machine_id` into the file on a clean machine.
- Safe by construction: kernel-install re-adds `machine_id` at the next UKI build, so the
  deployed UKI is byte-identical with or without the strip.
- Consider a matching note in `SOLUTION.md` (the cmdline step) so the spec and script agree.
- Audit for *other* runtime-injected tokens that leak the same way (none observed beyond
  `BOOT_IMAGE=` and `systemd.machine_id=`, but worth a glance before shipping).
