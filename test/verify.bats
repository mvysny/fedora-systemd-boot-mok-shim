#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'

# ---------------------------------------------------------------------------
# Happy path: bare container where everything is missing.
# The verify script should run to completion without crashing and report
# the expected failures/warnings. Until the exit-status tests at the end, no
# scenario gets past what install cannot fix (the UEFI boot entry is missing in
# the container), so each one exits 1; exactly 1, because a crash on an unbound
# variable is 127.
# ---------------------------------------------------------------------------

HOOK=/usr/local/libexec/uki-restore
ACTIONS_FILE=/etc/dnf/libdnf5-plugins/actions.d/99-uki-restore.actions
ACTIONS_CONF=/etc/dnf/libdnf5-plugins/actions.conf

@test "bare system: does not crash, reports failures" {
  run bash /project/verify
  assert_failure 1
  # Footer must contain "failures"
  assert_output --partial "failures"
  # No check should pass in a bare container. Match the exact token ", 0 failures"
  # so that counts like 10, 20, 30 don't accidentally match on "0 failures".
  refute_output --partial ", 0 failures"
}

@test "bare system: header and footer format" {
  run bash /project/verify
  assert_failure 1
  assert_line --index 0 "Verify: Fedora Secure Boot with systemd-boot + MOK-signed UKIs"
  assert_line --index 1 "═══════════════════════════════════════════════════════════════"
  # Last two lines: separator + summary
  local last="${lines[-1]}"
  local sep="${lines[-2]}"
  assert_equal "$sep" "═══════════════════════════════════════════════════════════════"
  assert_regex "$last" "^[0-9]+ passed"
}

@test "bare system: MOK key material fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ MOK key material: /etc/mok directory missing"
}

@test "bare system: MOK enrollment fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ MOK not enrolled"
}

@test "bare system: configuration files fail" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ Configuration: /etc/kernel/install.conf missing"
  assert_output --partial "❌ Configuration: /etc/kernel/uki.conf missing"
  assert_output --partial "❌ Configuration: /etc/dracut.conf.d/90-no-rescue-image.conf missing"
  assert_output --partial "❌ Configuration: /etc/kernel/cmdline missing"
}

@test "configuration: static files are compared byte-for-byte against root/" {
  # A uki.conf that still mentions both key paths but lost its [UKI] section
  # header passes any keyword check, yet ukify's config parser rejects it. Only
  # a content comparison against the source tree catches this.
  mkdir -p /etc/kernel
  cp /project/root/etc/kernel/install.conf /etc/kernel/install.conf
  printf 'SecureBootPrivateKey=/etc/mok/MOK.key\nSecureBootCertificate=/etc/mok/MOK.pem\n' \
    >/etc/kernel/uki.conf
  run bash /project/verify
  assert_failure 1
  refute_output --partial "install.conf missing"
  refute_output --partial "install.conf differs"
  assert_output --partial "❌ Configuration: /etc/kernel/uki.conf differs from /project/root/etc/kernel/uki.conf"
  assert_output --partial "re-run 'sudo ./install' to fix"
}

@test "configuration: matching static files pass the content check" {
  mkdir -p /etc/kernel /etc/dracut.conf.d
  cp /project/root/etc/kernel/install.conf /project/root/etc/kernel/uki.conf /etc/kernel/
  cp /project/root/etc/dracut.conf.d/90-no-rescue-image.conf /etc/dracut.conf.d/
  echo "root=UUID=x ro quiet" >/etc/kernel/cmdline
  run bash /project/verify
  assert_failure 1
  assert_output --partial "✅ Configuration files (install.conf, uki.conf, 90-no-rescue-image.conf, cmdline)"
}

@test "configuration: verify run outside a checkout reports the missing root/ tree" {
  cp /project/verify "$BATS_TEST_TMPDIR/verify"
  run bash "$BATS_TEST_TMPDIR/verify"
  assert_failure 1
  assert_output --partial "❌ Configuration: $BATS_TEST_TMPDIR/root/etc/kernel/install.conf missing — run verify from a complete checkout"
  assert_output --partial "❌ dnf hook: $BATS_TEST_TMPDIR/root$HOOK missing — run verify from a complete checkout"
}

@test "bare system: ESP detection fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ ESP: bootctl --print-esp-path failed"
}

@test "bare system: dnf hook fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ dnf hook: $HOOK missing"
  assert_output --partial "❌ dnf hook: $ACTIONS_FILE missing"
}

@test "bare system: UEFI boot entry fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ UEFI boot entry"
}

# ---------------------------------------------------------------------------
# The tests below fake `bootctl`, `sbverify`, `uname`, `rpm` and friends on PATH —
# hand-written fakes rather than bats-mock stubs, since verify calls them in ways
# bats-mock's strict matching dislikes.
#
# /etc/mok and the dnf hook files are created in the real filesystem (verify hardcodes
# those paths); teardown removes them so the bare-system tests above keep seeing them
# absent. These tests run last in the file, so that ordering holds.
# ---------------------------------------------------------------------------

teardown() {
  rm -rf /etc/mok
  # Config files planted by the configuration tests; the bare-system tests
  # expect /etc/kernel and the rescue switch absent.
  rm -rf /etc/kernel
  rm -f /etc/dracut.conf.d/90-no-rescue-image.conf
  # Fake kernels planted by _fake_uki_env. Only ever these synthetic versions —
  # never "$(uname -r)" — so the glob can't delete a real kernel if these tests
  # are ever run outside the container.
  rm -rf /usr/lib/modules/1.2.3-4.fc45.x86_64 \
         /usr/lib/modules/0.0.1-1.fc45.x86_64 \
         /usr/lib/modules/9.9.9-9.fc45.x86_64
  # The dnf hook as install writes it. The actions file above all: left behind, it would
  # run the hook against a deleted ESP on every later dnf call in this container.
  rm -f "$ACTIONS_FILE" "$HOOK"
  if [[ -f "$BATS_TEST_TMPDIR/actions.conf.saved" ]]; then
    mv "$BATS_TEST_TMPDIR/actions.conf.saved" "$ACTIONS_CONF"
  fi
  # Files _fake_healthy_env planted where a package would; one it found in place stays.
  if [[ -f "$BATS_TEST_TMPDIR/planted" ]]; then
    xargs -d '\n' rm -f <"$BATS_TEST_TMPDIR/planted"
  fi
  # Binaries a test hid by moving them aside go back.
  if [[ -f "$BATS_TEST_TMPDIR/hidden" ]]; then
    while IFS= read -r f; do mv "$f.hidden" "$f"; done <"$BATS_TEST_TMPDIR/hidden"
  fi
}

FAKE_RUNNING=1.2.3-4.fc45.x86_64

# _loader VERSION — a systemd-boot binary's bytes as far as verify reads them.
_loader() {
  printf 'MZ #### LoaderInfo: systemd-boot %s ####\n.sdmagic #### LoaderInfo: systemd-boot %s ####' "$1" "$1"
}

# _fake_uki_env "INSTALLED_KVERS" "UKI_KVERS" ["TYPE1_IDS"] — space-separated lists.
# Builds a fake ESP as install leaves it, plants /usr/lib/modules/<v>/vmlinuz for each
# installed kernel, and puts bootctl (esp path + list --json=short), sbverify, uname and rpm
# on PATH. UKI order in the JSON is the order given, which is what checks 12 and 15 read
# the default UKI from. The fakes read at run time:
#   FAKE_UNSIGNED       — a file name sbverify rejects
#   FAKE_RPM_MISSING    — space-separated packages rpm -q reports as not installed
_fake_uki_env() {
  local installed=$1 ukis=$2 type1=${3:-} v
  local esp="$BATS_TEST_TMPDIR/esp"
  mkdir -p "$esp/EFI/fedora" "$esp/EFI/systemd" "$esp/EFI/BOOT" "$esp/EFI/Linux"
  touch "$esp/EFI/fedora/shimx64.efi"
  # systemd-boot, as _fake_healthy_env plants it: it passes the grubx64.efi identity check, and
  # calling this again after _fake_healthy_env keeps the copies consistent.
  _loader 262.2-1.fc45 >"$esp/EFI/fedora/grubx64.efi"
  _loader 262.2-1.fc45 >"$esp/EFI/systemd/systemd-bootx64.efi"
  # shim, as shim-x64 leaves it (D_shim_fallback); verify must not look at it.
  printf 'shim' >"$esp/EFI/BOOT/BOOTX64.EFI"
  mkdir -p /etc/mok && touch /etc/mok/MOK.pem

  local json="[" sep=""
  for v in $ukis; do
    touch "$esp/EFI/Linux/deadbeef-$v.efi"
    json+="${sep}{\"type\":\"type2\",\"id\":\"deadbeef-$v.efi\",\"path\":\"$esp/EFI/Linux/deadbeef-$v.efi\"}"
    sep=","
  done
  for v in $type1; do
    json+="${sep}{\"type\":\"type1\",\"id\":\"$v\",\"path\":\"$esp/loader/entries/$v\"}"
    sep=","
  done
  json+="]"

  for v in $installed; do mkdir -p "/usr/lib/modules/$v" && touch "/usr/lib/modules/$v/vmlinuz"; done

  local fakebin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$fakebin"
  cat >"$fakebin/bootctl" <<EOF
#!/bin/bash
case "\$1" in
  --print-esp-path) echo "$esp"; exit 0 ;;
  list)             echo '$json'; exit 0 ;;
esac
exit 1
EOF
  cat >"$fakebin/sbverify" <<'EOF'
#!/bin/bash
[[ -n "${FAKE_UNSIGNED:-}" && "${@: -1}" == */"$FAKE_UNSIGNED" ]] && exit 1
exit 0
EOF
  printf '#!/bin/bash\n[[ "$1" == "-r" ]] && echo "%s" && exit 0\nexec /usr/bin/uname "$@"\n' \
    "$FAKE_RUNNING" >"$fakebin/uname"
  cat >"$fakebin/rpm" <<'EOF'
#!/bin/bash
[[ "$1" == -q ]] || { echo "BUG: unexpected rpm call: rpm $*" >&2; exit 99; }
for p in ${FAKE_RPM_MISSING:-}; do [[ "$2" == "$p" ]] && exit 1; done
exit 0
EOF
  chmod +x "$fakebin/bootctl" "$fakebin/sbverify" "$fakebin/uname" "$fakebin/rpm"
  export PATH="$fakebin:$PATH"
}

@test "packages: dracut missing is a fix by hand" {
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING"
  export FAKE_RPM_MISSING=dracut
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ Packages/binaries: package dracut not installed — install it first: dnf install dracut"
}

@test "signature: an unsigned grubx64.efi is a failure, the other copies still pass" {
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING"
  export FAKE_UNSIGNED=grubx64.efi
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ Signature invalid: grubx64.efi"
  assert_output --partial "✅ Signatures valid: systemd-bootx64.efi deadbeef-$FAKE_RUNNING.efi"
}

@test "signature: shim at EFI/BOOT/BOOTX64.EFI is never checked against the MOK" {
  # shim-x64 owns the fallback path (D_shim_fallback); its Fedora signature is not ours.
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING"
  export FAKE_UNSIGNED=BOOTX64.EFI
  run bash /project/verify
  assert_failure 1
  refute_output --partial "BOOTX64"
  assert_output --partial "✅ All signatures valid (grubx64.efi, systemd-boot, 1 UKIs)"
}

# ---------------------------------------------------------------------------
# UKI <-> installed-kernel coverage (check 11), running kernel vs default UKI
# (check 12) and UKI ranking (check 15).
#
# The regression these guard: a kernel package installs, but its scriptlet swallows a
# failed UKI build (R_kernel_rpm_scriptlets). Every other check
# stays green — check 11's running-kernel test cannot fail (a kernel with no UKI
# is never the running one) and check 15 compares UKIs only to other UKIs, which
# is vacuously true with a single UKI. Before this, verify printed
# "Default UKI matches newest installed kernel" on exactly that broken system.
#
# `uname` is faked so every kernel version in play is synthetic and teardown never has
# to touch a real /usr/lib/modules/*/vmlinuz.
# ---------------------------------------------------------------------------

@test "coverage: newest installed kernel without a UKI is a FAILURE" {
  # The exact host bug: 9.9.9 is installed, only the running kernel has a UKI.
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9.fc45.x86_64" "$FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ UKI ↔ kernel: newest installed kernel 9.9.9-9.fc45.x86_64 has no UKI"
  assert_output --partial "sudo ./rebuild-ukis"
  # And the old, false reassurance must be gone.
  refute_output --partial "matches newest installed kernel"
}

@test "coverage: older installed kernel without a UKI is a warning" {
  _fake_uki_env "0.0.1-1.fc45.x86_64 $FAKE_RUNNING" "$FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  UKI ↔ kernel: installed kernel 0.0.1-1.fc45.x86_64 has no UKI"
  refute_output --partial "❌ UKI ↔ kernel:"
}

@test "coverage: UKI with no installed kernel is a warning" {
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING 0.0.1-1.fc45.x86_64"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  UKI ↔ kernel: UKI deadbeef-0.0.1-1.fc45.x86_64.efi has no installed kernel 0.0.1-1.fc45.x86_64"
  assert_output --partial "sudo bootctl unlink deadbeef-0.0.1-1.fc45.x86_64.efi"
}

@test "coverage: every installed kernel has a UKI -> pass line names both counts" {
  _fake_uki_env "0.0.1-1.fc45.x86_64 $FAKE_RUNNING" "$FAKE_RUNNING 0.0.1-1.fc45.x86_64"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "✅ UKI for running kernel $FAKE_RUNNING found, 2 UKIs for 2 installed kernels"
  # The default UKI is the running kernel's, so nothing is pending a reboot.
  assert_output --partial "✅ Running kernel $FAKE_RUNNING is the default UKI"
}

@test "sort order: a stale UKI ranked first warns about UKIs, not kernels" {
  # Both kernels installed and both have UKIs, but bootctl lists the older one
  # first — so this is purely a ranking problem, and the wording must say so.
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9.fc45.x86_64" "$FAKE_RUNNING 9.9.9-9.fc45.x86_64"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  Default UKI is $FAKE_RUNNING but a newer UKI exists for 9.9.9-9.fc45.x86_64"
  refute_output --partial "newest installed kernel is"
  # Coverage is fine here — the ranking warning must not imply a missing UKI.
  refute_output --partial "has no UKI"
  # A reboot would land on the same (running) kernel, so no reboot hint either.
  refute_output --partial "reboot to boot it"
}

@test "sort order: newest UKI first passes without claiming anything about kernels" {
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9.fc45.x86_64" "9.9.9-9.fc45.x86_64 $FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "✅ Default UKI is the newest UKI (9.9.9-9.fc45.x86_64)"
}

@test "running kernel: a newer default UKI warns to reboot" {
  # The state right after a kernel install or a rebuild-ukis repair: 9.9.9 has a
  # UKI and is ranked first, but the machine is still running 1.2.3. Checks 11
  # and 15 are both green here; only this check says a reboot is pending.
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9.fc45.x86_64" "9.9.9-9.fc45.x86_64 $FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  Running kernel $FAKE_RUNNING but the default UKI is 9.9.9-9.fc45.x86_64 — reboot to boot it"
  refute_output --partial "❌ UKI ↔ kernel:"
}

@test "running kernel: an older default UKI is silent here (check 15 owns it)" {
  # Running 9.9.9, but a stale 1.2.3 UKI is ranked first. Check 15 warns about
  # the ranking; a reboot hint would tell the user to downgrade, so none is given.
  FAKE_RUNNING=9.9.9-9.fc45.x86_64 _fake_uki_env "1.2.3-4.fc45.x86_64 9.9.9-9.fc45.x86_64" "1.2.3-4.fc45.x86_64 9.9.9-9.fc45.x86_64"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  Default UKI is 1.2.3-4.fc45.x86_64 but a newer UKI exists for 9.9.9-9.fc45.x86_64"
  refute_output --partial "reboot to boot it"
  refute_output --partial "Running kernel"
}

# ---------------------------------------------------------------------------
# Exit status: the most urgent remedy, not the worst severity — 1 fix by hand,
# 2 re-run install, 3 left to the user, 0 all green. These start from a system
# where all eighteen checks pass and break one thing at a time. The fakes read
# FAKE_SB_STATE, FAKE_ESP_AVAIL_KB, FAKE_ESP_OPTS and FAKE_BOOT_CURRENT at run time, so a
# test exports what it wants different.
# ---------------------------------------------------------------------------

# _plant PATH CONTENT — create a file a package would own, unless one is there;
# teardown removes only what this planted.
_plant() {
  [[ -e "$1" ]] && return
  mkdir -p "$(dirname "$1")"
  printf '%s' "$2" >"$1"
  echo "$1" >>"$BATS_TEST_TMPDIR/planted"
}

_fake_healthy_env() {
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING"
  local esp="$BATS_TEST_TMPDIR/esp" fakebin="$BATS_TEST_TMPDIR/bin"
  local signed=/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed

  # A real key pair: check 1 compares moduli and check 2 the certificate's fingerprint.
  rm -rf /etc/mok && mkdir -m 700 /etc/mok
  openssl req -new -x509 -newkey rsa:2048 -keyout /etc/mok/MOK.key \
    -out /etc/mok/MOK.pem -nodes -days 1 -subj "/CN=Test/" 2>/dev/null
  openssl x509 -in /etc/mok/MOK.pem -outform DER -out /etc/mok/MOK.der
  chmod 600 /etc/mok/MOK.key /etc/mok/MOK.pem
  chmod 644 /etc/mok/MOK.der
  local sha1
  sha1=$(openssl x509 -inform DER -in /etc/mok/MOK.der -noout -fingerprint -sha1 | sed 's/.*=//')

  mkdir -p /etc/kernel /etc/dracut.conf.d
  cp /project/root/etc/kernel/install.conf /project/root/etc/kernel/uki.conf /etc/kernel/
  cp /project/root/etc/dracut.conf.d/90-no-rescue-image.conf /etc/dracut.conf.d/
  echo "root=UUID=x ro quiet" >/etc/kernel/cmdline

  _plant /usr/lib/systemd/boot/efi/linuxx64.efi.stub stub
  # systemd-boot carries its version twice, in .rodata and .sdmagic (R_bootctl_update); check 10
  # compares the signed copy's with the installed binary's.
  _plant "$signed" "$(_loader 262.2-1.fc45)"
  _plant "${signed%.signed}" "$(_loader 262.2-1.fc45)"
  _plant /usr/lib/kernel/install.d/60-ukify.install '#!/bin/sh'
  cp "$signed" "$esp/EFI/fedora/grubx64.efi"
  cp "$signed" "$esp/EFI/systemd/systemd-bootx64.efi"

  # The dnf hook as install step 8 writes it.
  install -D -m 755 "/project/root$HOOK" "$HOOK"
  mkdir -p "$(dirname "$ACTIONS_FILE")"
  printf '# comment\npost_transaction:::enabled=host-only raise_error=1:%s %s\n' "$HOOK" "$esp" \
    >"$ACTIONS_FILE"
  _plant "$ACTIONS_CONF" $'[main]\nname = actions\nenabled = 1\n'

  # What mokutil --export writes, one file per entry: shim's vendor certificate, which
  # Fedora's shim lists among the MOKs (R_shim_trust_sources), then ours. Check 18 knows the
  # vendor certificate by its bytes inside shimx64.efi; _enroll_other adds more.
  local enrolled="$BATS_TEST_TMPDIR/enrolled"
  mkdir -p "$enrolled"
  openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=fedoraca/" \
    -keyout /dev/null -outform DER -out "$enrolled/1-vendor.der" 2>/dev/null
  cp /etc/mok/MOK.der "$enrolled/2-ours.der"
  { printf 'MZ shim'; cat "$enrolled/1-vendor.der"; printf 'more shim'; } \
    >"$esp/EFI/fedora/shimx64.efi"

  cat >"$fakebin/mokutil" <<FAKE
#!/bin/bash
case "\$1" in
  --list-enrolled) echo "SHA1 Fingerprint: $sha1" ;;
  --list-new)      ;;
  --export)        n=0
                   for f in "$enrolled"/*.der; do
                     n=\$((n + 1)); cp "\$f" "\$(printf 'MOK-%04d.der' "\$n")"
                   done ;;
  --sb-state)      echo "\${FAKE_SB_STATE:-SecureBoot enabled}" ;;
  *) echo "BUG: unexpected mokutil call: mokutil \$*" >&2; exit 99 ;;
esac
FAKE
  cat >"$fakebin/findmnt" <<'FAKE'
#!/bin/bash
[[ "$1" == -n ]] && echo "${FAKE_ESP_OPTS:-rw,relatime,fmask=0077,dmask=0077}"
exit 0
FAKE
  cat >"$fakebin/df" <<'FAKE'
#!/bin/bash
printf 'Avail\n%s\n' "${FAKE_ESP_AVAIL_KB:-1048576}"
FAKE
  cat >"$fakebin/efibootmgr" <<'FAKE'
#!/bin/bash
echo "BootCurrent: ${FAKE_BOOT_CURRENT:-0001}"
echo "BootOrder: 0001,0000,0019"
echo "Boot0000* Windows Boot Manager	HD(1,GPT)/File(\EFI\Microsoft\Boot\bootmgfw.efi)"
echo "Boot0001* Fedora	HD(1,GPT)/File(\EFI\fedora\shimx64.efi)"
echo "Boot0019* NVMe0	VenMsg(bc7838d2-0f82-4d60-8316-c068ee79d25b,001c199932d94c4eae9aa0b6e98eb8a400)"
FAKE
  chmod +x "$fakebin/mokutil" "$fakebin/findmnt" "$fakebin/df" "$fakebin/efibootmgr"
}

@test "exit status: a healthy system exits 0" {
  _fake_healthy_env
  run bash /project/verify
  assert_success
  refute_output --partial "⚠️"
  refute_output --partial "❌"
  assert_output --partial "✅ All systemd-boot copies match systemd-bootx64.efi.signed, at the installed version 262.2-1.fc45"
  assert_output --partial "✅ dnf hook $ACTIONS_FILE runs $HOOK $BATS_TEST_TMPDIR/esp"
  assert_output --partial "✅ No Type 1 boot entries"
  assert_output --partial "✅ No other MOK can sign the boot chain (0 module-only)"
  assert_equal "${lines[-1]}" "18 passed"
}

@test "exit status: Secure Boot off alone exits 3" {
  _fake_healthy_env
  export FAKE_SB_STATE="SecureBoot disabled"
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  Secure Boot is OFF"
  assert_equal "${lines[-1]}" "17 passed, 1 warning — nothing for install to fix; the rest is up to you"
}

@test "exit status: a pending reboot alone exits 3, since only a reboot fixes it" {
  # After a kernel install, or a deliberate boot of an older kernel: re-running install
  # would be the wrong advice.
  _fake_healthy_env
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9.fc45.x86_64" "9.9.9-9.fc45.x86_64 $FAKE_RUNNING"
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  Running kernel $FAKE_RUNNING but the default UKI is 9.9.9-9.fc45.x86_64 — reboot to boot it"
  assert_equal "${lines[-1]}" "17 passed, 1 warning — nothing for install to fix; the rest is up to you"
}

@test "exit status: a world-readable ESP is the user's to fix, since install leaves fstab alone" {
  _fake_healthy_env
  export FAKE_ESP_OPTS="rw,relatime,fmask=0022,dmask=0022"
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  ESP: ESP mount options missing umask=0077 — add it to the ESP's line in /etc/fstab"
}

@test "exit status: a boot that skipped the Fedora entry is the user's to fix, in the firmware" {
  # A ThinkPad with Boot Order Lock on: Fedora is first in BootOrder, yet the firmware took the
  # disk's generic entry (R_shim_fallback). install cannot change that, so never exit 2.
  _fake_healthy_env
  export FAKE_BOOT_CURRENT=0019
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  UEFI boot entry: this boot did not go through Fedora's shimx64.efi entry (BootCurrent 0019: NVMe0)"
  assert_equal "${lines[-1]}" "17 passed, 1 warning — nothing for install to fix; the rest is up to you"

  # An entry deleted since the boot, as after efibootmgr -B.
  export FAKE_BOOT_CURRENT=0007
  run bash /project/verify
  assert_failure 3
  assert_output --partial "(BootCurrent 0007: no such entry)"
}

@test "exit status: a warning install fixes exits 2, not 3" {
  _fake_healthy_env
  printf 'systemd-boot, older' >"$BATS_TEST_TMPDIR/esp/EFI/systemd/systemd-bootx64.efi"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "⚠️  Consistency: systemd-bootx64.efi differs"
  assert_equal "${lines[-1]}" "17 passed, 1 warning — re-run the install script to fix"
}

@test "consistency: a systemd-boot update the dnf hook never signed is install's to fix" {
  # rpm -U --noplugins: the unsigned binary is newer, .efi.signed and both ESP copies still
  # match one another, and their signatures still pass.
  _fake_healthy_env
  _loader 262.3-1.fc45 >/usr/lib/systemd/boot/efi/systemd-bootx64.efi
  run bash /project/verify
  assert_failure 2
  assert_output --partial "⚠️  Consistency: systemd-bootx64.efi.signed is systemd-boot 262.2-1.fc45, but 262.3-1.fc45 is installed — an update the dnf hook never signed"
  assert_equal "${lines[-1]}" "17 passed, 1 warning — re-run the install script to fix"
}

@test "consistency: a .efi.signed with no version is install's to fix" {
  _fake_healthy_env
  printf 'systemd-boot' >/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed
  cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$BATS_TEST_TMPDIR/esp/EFI/fedora/grubx64.efi"
  cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$BATS_TEST_TMPDIR/esp/EFI/systemd/systemd-bootx64.efi"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "⚠️  Consistency: systemd-bootx64.efi.signed is systemd-boot of no version, but 262.2-1.fc45 is installed"
}

@test "consistency: an installed systemd-boot with no version warns rather than passes" {
  # A systemd-boot whose version string verify no longer finds: the check must not go green.
  _fake_healthy_env
  printf 'systemd-boot' >/usr/lib/systemd/boot/efi/systemd-bootx64.efi
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  Consistency: /usr/lib/systemd/boot/efi/systemd-bootx64.efi carries no 'LoaderInfo: systemd-boot' version"
  refute_output --partial "All systemd-boot copies match"
  assert_equal "${lines[-1]}" "17 passed, 1 warning — nothing for install to fix; the rest is up to you"
}

@test "exit status: a failure install fixes outranks Secure Boot off" {
  _fake_healthy_env
  export FAKE_SB_STATE="SecureBoot disabled"
  rm "$ACTIONS_FILE"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ dnf hook: $ACTIONS_FILE missing"
}

@test "exit status: a full ESP exits 1 and outranks what install fixes" {
  _fake_healthy_env
  export FAKE_ESP_AVAIL_KB=102400
  rm "$ACTIONS_FILE"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ ESP has only 100 MB free"
  assert_equal "${lines[-1]}" "16 passed, 2 failures — install cannot get past this; fix it by hand first"
}

@test "exit status: a lost certificate beside an existing key exits 1" {
  # install keeps an existing MOK.key, so it would never regenerate MOK.der.
  _fake_healthy_env
  rm /etc/mok/MOK.der
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ MOK key material: /etc/mok/MOK.der missing — restore /etc/mok from a backup"
}

@test "exit status: a lost key exits 2, since install generates a new pair, but names a backup first" {
  # install's new pair takes a MokManager enrollment; restoring the old key does not.
  _fake_healthy_env
  rm /etc/mok/MOK.key
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ MOK key material: /etc/mok/MOK.key missing — restore /etc/mok from a backup, or re-run install to generate and enroll a new key"
  # Not the blocker's remedy for a key that is there.
  refute_output --partial "move it aside"
}

@test "exit status: no bootctl exits 1, since install needs systemd-udev and never installs it" {
  _fake_healthy_env
  rm "$BATS_TEST_TMPDIR/bin/bootctl"
  local f
  while f=$(command -v bootctl); do
    mv "$f" "$f.hidden"
    echo "$f" >>"$BATS_TEST_TMPDIR/hidden"
  done
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ Packages/binaries: bootctl missing — install package systemd-udev: dnf install systemd-udev"
  assert_output --partial "❌ ESP: bootctl --print-esp-path failed"
  refute_output --partial "All systemd-boot copies match"
}

@test "exit status: a missing package install installs exits 2" {
  _fake_healthy_env
  export FAKE_RPM_MISSING=libdnf5-plugin-actions
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ Packages/binaries: package libdnf5-plugin-actions not installed"
}

# ---------------------------------------------------------------------------
# The dnf hook (check 14) and Type 1 entries (check 17).
# ---------------------------------------------------------------------------

@test "dnf hook: an actions file naming another ESP fails, and install fixes it" {
  _fake_healthy_env
  printf 'post_transaction:::enabled=host-only raise_error=1:%s /efi\n' "$HOOK" >"$ACTIONS_FILE"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ dnf hook: $ACTIONS_FILE does not run '$HOOK $BATS_TEST_TMPDIR/esp' after every transaction"
}

@test "dnf hook: an actions line that no longer raises errors fails" {
  # Without raise_error=1 a failed hook is only logged and dnf succeeds (R_dnf_actions_plugin).
  _fake_healthy_env
  printf 'post_transaction::::%s %s\n' "$HOOK" "$BATS_TEST_TMPDIR/esp" >"$ACTIONS_FILE"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ dnf hook: $ACTIONS_FILE does not run"
}

@test "dnf hook: a hook script that differs from root/ fails, and install fixes it" {
  _fake_healthy_env
  echo "# edited" >>"$HOOK"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ dnf hook: $HOOK differs from /project/root$HOOK"
}

@test "dnf hook: a hook script that is not executable fails" {
  _fake_healthy_env
  chmod 644 "$HOOK"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ dnf hook: $HOOK not executable"
}

@test "dnf hook: the actions plugin switched off is a fix by hand" {
  _fake_healthy_env
  cp -a "$ACTIONS_CONF" "$BATS_TEST_TMPDIR/actions.conf.saved"
  printf '[main]\nname = actions\nenabled = 0\n' >"$ACTIONS_CONF"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ dnf hook: the actions plugin is switched off in $ACTIONS_CONF — set enabled = 1"
}

@test "boot entries: a Type 1 entry is a fix by hand, named for bootctl unlink" {
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING" "0123abcd-0-rescue.conf"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ Boot entries: Type 1 entry 0123abcd-0-rescue.conf loads an initrd nothing verifies"
  assert_output --partial "'sudo bootctl unlink 0123abcd-0-rescue.conf'"
  # Not a UKI: coverage and signatures count only the one UKI.
  assert_output --partial "✅ All signatures valid (grubx64.efi, systemd-boot, 1 UKIs)"
}

# ---------------------------------------------------------------------------
# Other MOKs (check 18): any enrolled key but ours and shim's own can sign the boot chain
# unless its EKU marks it module-only (D_akmods_mok).
# ---------------------------------------------------------------------------

# _enroll_other CN [EKU] — one more MOK in what the fake mokutil --export writes, made as
# akmods' kmodgenca makes its key; EKU as openssl's extendedKeyUsage value.
_enroll_other() {
  local ext=(-addext "basicConstraints=critical,CA:FALSE" -addext "keyUsage=digitalSignature")
  [[ -n "${2:-}" ]] && ext+=(-addext "extendedKeyUsage=$2")
  openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$1/" "${ext[@]}" \
    -keyout /dev/null -outform DER -out "$BATS_TEST_TMPDIR/enrolled/3-$1.der" 2>/dev/null
}

@test "other MOKs: akmods' stock key can sign the boot chain, which only the user can fix" {
  _fake_healthy_env
  _enroll_other akmods-stock
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  Other MOKs: CN=akmods-stock (SHA1 "
  assert_output --partial "can sign the boot chain, not only modules"
  assert_equal "${lines[-1]}" "17 passed, 1 warning — nothing for install to fix; the rest is up to you"
}

@test "other MOKs: a module-only key passes" {
  _fake_healthy_env
  _enroll_other akmods-narrowed "codeSigning,1.3.6.1.4.1.2312.16.1.2"
  run bash /project/verify
  assert_success
  assert_output --partial "✅ No other MOK can sign the boot chain (1 module-only)"
}

@test "other MOKs: shim's certificate is known by its bytes in shim, not by its name" {
  _fake_healthy_env
  openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=fedoraca/" \
    -keyout /dev/null -outform DER -out "$BATS_TEST_TMPDIR/enrolled/3-impostor.der" 2>/dev/null
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  Other MOKs: CN=fedoraca (SHA1 "
  # The real vendor certificate, also CN=fedoraca, is not reported.
  assert_equal "$(grep -c 'Other MOKs: CN=fedoraca' <<<"$output")" 1
}
