#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'

# ---------------------------------------------------------------------------
# Happy path: bare container where everything is missing.
# The verify script should run to completion without crashing and report
# the expected failures/warnings. Until the exit-status tests at the end, no
# scenario gets past what install cannot fix (dracut and the UEFI boot entry are
# missing in the container), so each one exits 1; exactly 1, because a crash on
# an unbound variable is 127.
# ---------------------------------------------------------------------------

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
  assert_line --index 0 "Verify: Ubuntu Secure Boot with systemd-boot + MOK-signed UKIs"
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
}

@test "bare system: dracut package missing" {
  run bash /project/verify
  assert_failure 1
  # dracut is never installed in the test container, so it reliably fails here.
  assert_output --partial "❌ Packages/binaries: package dracut not installed"
}

@test "zz-systemd-boot bridge hook missing is reported" {
  # verify must diagnose a missing bridge hook explicitly — without it, new
  # kernel installs never call kernel-install and new UKIs never get built.
  # Delete the hooks from both release locations first to force the failure
  # path, whatever the image ships.
  rm -f /etc/kernel/postinst.d/zz-systemd-boot \
        /usr/share/kernel/postinst.d/zz-systemd-boot
  run bash /project/verify
  assert_failure 1
  assert_output --partial "zz-systemd-boot kernel hook missing"
}

@test "bare system: ESP detection fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ ESP: bootctl --print-esp-path failed"
}

@test "bare system: APT hook fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ APT hook: /etc/apt/apt.conf.d/99-uki-restore missing"
}

@test "bare system: UEFI boot entry fails" {
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ UEFI boot entry"
}

# ---------------------------------------------------------------------------
# Signature severity: EFI/BOOT/BOOTX64.EFI is the NVRAM-reset-only fallback, so
# a bad signature there is a WARN, not a FAIL (grubx64.efi / systemd-bootx64.efi
# stay FAIL). These tests fake `bootctl` (ESP path) and `sbverify` (which copies
# verify as MOK-signed) on PATH — hand-written fakes rather than bats-mock stubs,
# since verify calls both tools in ways bats-mock's strict matching dislikes.
#
# /etc/mok/MOK.pem is created in the real filesystem (verify hardcodes that path);
# teardown removes it so the bare-system tests above keep seeing it absent. These
# tests run last in the file, so that ordering holds.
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
  rm -rf /usr/lib/modules/1.2.3-4-generic \
         /usr/lib/modules/0.0.1-1-generic \
         /usr/lib/modules/9.9.9-9-generic
  # Files _fake_healthy_env planted where a package would; one it found in place stays.
  rm -f /etc/apt/apt.conf.d/99-uki-restore
  if [[ -f "$BATS_TEST_TMPDIR/planted" ]]; then
    xargs -d '\n' rm -f <"$BATS_TEST_TMPDIR/planted"
  fi
  # Binaries a test hid by moving them aside go back.
  if [[ -f "$BATS_TEST_TMPDIR/hidden" ]]; then
    while IFS= read -r f; do mv "$f.hidden" "$f"; done <"$BATS_TEST_TMPDIR/hidden"
  fi
}

# _fake_sig_env SIGN_BOOTX64 — build a fake ESP with all three loader copies and
# put fake bootctl+sbverify on PATH. If SIGN_BOOTX64=no, the fake sbverify reports
# BOOTX64.EFI as NOT MOK-signed (the real-world bug); everything else verifies OK.
_fake_sig_env() {
  local sign_bootx64=$1
  local esp="$BATS_TEST_TMPDIR/esp"
  mkdir -p "$esp/EFI/ubuntu" "$esp/EFI/systemd" "$esp/EFI/BOOT"
  touch "$esp/EFI/ubuntu/shimx64.efi"
  # 'systemd-boot' marker keeps the grubx64.efi identity check happy too.
  printf 'systemd-boot' >"$esp/EFI/ubuntu/grubx64.efi"
  printf 'systemd-boot' >"$esp/EFI/systemd/systemd-bootx64.efi"
  printf 'systemd-boot' >"$esp/EFI/BOOT/BOOTX64.EFI"

  mkdir -p /etc/mok && touch /etc/mok/MOK.pem

  local fakebin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$fakebin"
  cat >"$fakebin/bootctl" <<EOF
#!/bin/bash
case "\$1" in
  --print-esp-path) echo "$esp"; exit 0 ;;
  is-installed)     exit 0 ;;   # hook gate armed, so check 4 stays green
esac
exit 1   # 'list' etc. fail: no UKIs, which verify tolerates
EOF
  if [[ "$sign_bootx64" == no ]]; then
    cat >"$fakebin/sbverify" <<'EOF'
#!/bin/bash
case "${@: -1}" in *BOOTX64.EFI) exit 1 ;; *) exit 0 ;; esac
EOF
  else
    printf '#!/bin/bash\nexit 0\n' >"$fakebin/sbverify"
  fi
  chmod +x "$fakebin/bootctl" "$fakebin/sbverify"
  export PATH="$fakebin:$PATH"
}

@test "signature: unsigned BOOTX64.EFI is a warning, not a failure" {
  _fake_sig_env no
  run bash /project/verify
  assert_failure 1
  # BOOTX64.EFI reported as a non-fatal warning, with the why-it's-ok explanation.
  assert_output --partial "Signature non-fatal: BOOTX64.EFI"
  assert_output --partial "does not block booting"
  # ...and never as a hard signature failure.
  refute_output --partial "Signature invalid: BOOTX64.EFI"
  # The two real boot-path copies still verify.
  assert_output --partial "All signatures valid"
}

@test "signature: all three copies signed -> no BOOTX64 warning" {
  _fake_sig_env yes
  run bash /project/verify
  assert_failure 1
  refute_output --partial "Signature non-fatal"
  refute_output --partial "Signature invalid"
  assert_output --partial "All signatures valid"
  # The fake bootctl answers is-installed, so check 4 must not blame the hook gate.
  refute_output --partial "bootctl is-installed says"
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
# `uname` is faked alongside bootctl/sbverify so every kernel version in play is
# synthetic and teardown never has to touch a real /usr/lib/modules/*/vmlinuz.
# ---------------------------------------------------------------------------

FAKE_RUNNING=1.2.3-4-generic

# _fake_uki_env "INSTALLED_KVERS" "UKI_KVERS" — space-separated version lists.
# Builds a fake ESP, plants /usr/lib/modules/<v>/vmlinuz for each installed kernel, and puts
# bootctl (esp path + is-installed + list --json=short), sbverify and uname on PATH.
# UKI order in the JSON is the order given, which is what checks 12 and 15 read
# the default UKI from.
_fake_uki_env() {
  local installed=$1 ukis=$2 v
  local esp="$BATS_TEST_TMPDIR/esp"
  mkdir -p "$esp/EFI/ubuntu" "$esp/EFI/systemd" "$esp/EFI/BOOT" "$esp/EFI/Linux"
  touch "$esp/EFI/ubuntu/shimx64.efi"
  printf 'systemd-boot' >"$esp/EFI/ubuntu/grubx64.efi"
  printf 'systemd-boot' >"$esp/EFI/systemd/systemd-bootx64.efi"
  printf 'systemd-boot' >"$esp/EFI/BOOT/BOOTX64.EFI"
  mkdir -p /etc/mok && touch /etc/mok/MOK.pem

  local json="[" sep=""
  for v in $ukis; do
    touch "$esp/EFI/Linux/deadbeef-$v.efi"
    json+="${sep}{\"type\":\"type2\",\"path\":\"$esp/EFI/Linux/deadbeef-$v.efi\"}"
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
  is-installed)     exit 0 ;;
  list)             echo '$json'; exit 0 ;;
esac
exit 1
EOF
  printf '#!/bin/bash\nexit 0\n' >"$fakebin/sbverify"
  printf '#!/bin/bash\n[[ "$1" == "-r" ]] && echo "%s" && exit 0\nexec /usr/bin/uname "$@"\n' \
    "$FAKE_RUNNING" >"$fakebin/uname"
  chmod +x "$fakebin/bootctl" "$fakebin/sbverify" "$fakebin/uname"
  export PATH="$fakebin:$PATH"
}

@test "coverage: newest installed kernel without a UKI is a FAILURE" {
  # The exact host bug: 9.9.9 is installed, only the running kernel has a UKI.
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9-generic" "$FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ UKI ↔ kernel: newest installed kernel 9.9.9-9-generic has no UKI"
  assert_output --partial "sudo ./rebuild-ukis"
  # And the old, false reassurance must be gone.
  refute_output --partial "matches newest installed kernel"
}

@test "coverage: older installed kernel without a UKI is a warning" {
  _fake_uki_env "0.0.1-1-generic $FAKE_RUNNING" "$FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  UKI ↔ kernel: installed kernel 0.0.1-1-generic has no UKI"
  refute_output --partial "❌ UKI ↔ kernel:"
}

@test "coverage: UKI with no installed kernel is a warning" {
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING 0.0.1-1-generic"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  UKI ↔ kernel: UKI deadbeef-0.0.1-1-generic.efi has no installed kernel 0.0.1-1-generic"
  assert_output --partial "sudo bootctl unlink deadbeef-0.0.1-1-generic.efi"
}

@test "coverage: every installed kernel has a UKI -> pass line names both counts" {
  _fake_uki_env "0.0.1-1-generic $FAKE_RUNNING" "$FAKE_RUNNING 0.0.1-1-generic"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "✅ UKI for running kernel $FAKE_RUNNING found, 2 UKIs for 2 installed kernels"
  # The default UKI is the running kernel's, so nothing is pending a reboot.
  assert_output --partial "✅ Running kernel $FAKE_RUNNING is the default UKI"
}

@test "sort order: a stale UKI ranked first warns about UKIs, not kernels" {
  # Both kernels installed and both have UKIs, but bootctl lists the older one
  # first — so this is purely a ranking problem, and the wording must say so.
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9-generic" "$FAKE_RUNNING 9.9.9-9-generic"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  Default UKI is $FAKE_RUNNING but a newer UKI exists for 9.9.9-9-generic"
  refute_output --partial "newest installed kernel is"
  # Coverage is fine here — the ranking warning must not imply a missing UKI.
  refute_output --partial "has no UKI"
  # A reboot would land on the same (running) kernel, so no reboot hint either.
  refute_output --partial "reboot to boot it"
}

@test "sort order: newest UKI first passes without claiming anything about kernels" {
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9-generic" "9.9.9-9-generic $FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "✅ Default UKI is the newest UKI (9.9.9-9-generic)"
}

@test "running kernel: a newer default UKI warns to reboot" {
  # The state right after a kernel install or a rebuild-ukis repair: 9.9.9 has a
  # UKI and is ranked first, but the machine is still running 1.2.3. Checks 11
  # and 15 are both green here; only this check says a reboot is pending.
  _fake_uki_env "$FAKE_RUNNING 9.9.9-9-generic" "9.9.9-9-generic $FAKE_RUNNING"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  Running kernel $FAKE_RUNNING but the default UKI is 9.9.9-9-generic — reboot to boot it"
  refute_output --partial "❌ UKI ↔ kernel:"
}

@test "running kernel: an older default UKI is silent here (check 15 owns it)" {
  # Running 9.9.9, but a stale 1.2.3 UKI is ranked first. Check 15 warns about
  # the ranking; a reboot hint would tell the user to downgrade, so none is given.
  FAKE_RUNNING=9.9.9-9-generic _fake_uki_env "1.2.3-4-generic 9.9.9-9-generic" "1.2.3-4-generic 9.9.9-9-generic"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "⚠️  Default UKI is 1.2.3-4-generic but a newer UKI exists for 9.9.9-9-generic"
  refute_output --partial "reboot to boot it"
  refute_output --partial "Running kernel"
}

@test "bridge hook present but disarmed by bootctl is-installed is a FAILURE" {
  # The hook body is `bootctl is-installed --quiet || exit 0`, so a failing gate
  # makes kernel installs silently build nothing.
  _fake_uki_env "$FAKE_RUNNING" "$FAKE_RUNNING"
  cat >"$BATS_TEST_TMPDIR/bin/bootctl" <<EOF
#!/bin/bash
case "\$1" in
  --print-esp-path) echo "$BATS_TEST_TMPDIR/esp"; exit 0 ;;
  is-installed)     exit 1 ;;
  list)             echo '[{"type":"type2","path":"$BATS_TEST_TMPDIR/esp/EFI/Linux/deadbeef-$FAKE_RUNNING.efi"}]'; exit 0 ;;
esac
exit 1
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/bootctl"
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ Packages/binaries: bootctl is-installed says systemd-boot is not installed to the ESP"
}

# ---------------------------------------------------------------------------
# Exit status: the most urgent remedy, not the worst severity — 1 fix by hand,
# 2 re-run install, 3 left to the user, 0 all green. These start from a system
# where all sixteen checks pass and break one thing at a time. The fakes read
# FAKE_SB_STATE and FAKE_ESP_AVAIL_KB at run time, so a test exports what it
# wants different.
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
  _plant "$signed" systemd-boot
  _plant /usr/lib/kernel/install.d/60-ukify.install '#!/bin/sh'
  _plant /usr/share/kernel/postinst.d/zz-systemd-boot '#!/bin/sh'
  chmod +x /usr/share/kernel/postinst.d/zz-systemd-boot
  cp "$signed" "$esp/EFI/ubuntu/grubx64.efi"
  cp "$signed" "$esp/EFI/systemd/systemd-bootx64.efi"
  cp "$signed" "$esp/EFI/BOOT/BOOTX64.EFI"
  # The Fedora image has no /etc/apt; this goes when verify checks the dnf hook (fedora-fork step 7).
  mkdir -p /etc/apt/apt.conf.d
  echo "DPkg::Post-Invoke { \"cp $signed $esp/EFI/ubuntu/grubx64.efi\"; };" \
    >/etc/apt/apt.conf.d/99-uki-restore

  cat >"$fakebin/mokutil" <<FAKE
#!/bin/bash
case "\$1" in
  --list-enrolled) echo "SHA1 Fingerprint: $sha1" ;;
  --list-new)      ;;
  --sb-state)      echo "\${FAKE_SB_STATE:-SecureBoot enabled}" ;;
  *) echo "BUG: unexpected mokutil call: mokutil \$*" >&2; exit 99 ;;
esac
FAKE
  cat >"$fakebin/findmnt" <<'FAKE'
#!/bin/bash
[[ "$1" == -n ]] && echo "rw,relatime,fmask=0077,dmask=0077"
exit 0
FAKE
  cat >"$fakebin/df" <<'FAKE'
#!/bin/bash
printf 'Avail\n%s\n' "${FAKE_ESP_AVAIL_KB:-1048576}"
FAKE
  printf '#!/bin/bash\n[[ "$1" == -s ]]\n' >"$fakebin/dpkg"
  cat >"$fakebin/efibootmgr" <<'FAKE'
#!/bin/bash
echo "BootCurrent: 0001"
echo "BootOrder: 0001,0000"
echo "Boot0000* Windows Boot Manager	HD(1,GPT)/File(\EFI\Microsoft\Boot\bootmgfw.efi)"
echo "Boot0001* Ubuntu	HD(1,GPT)/File(\EFI\ubuntu\shimx64.efi)"
FAKE
  chmod +x "$fakebin/mokutil" "$fakebin/findmnt" "$fakebin/df" "$fakebin/dpkg" "$fakebin/efibootmgr"
}

@test "exit status: a healthy system exits 0" {
  _fake_healthy_env
  run bash /project/verify
  assert_success
  refute_output --partial "⚠️"
  refute_output --partial "❌"
  assert_equal "${lines[-1]}" "16 passed"
}

@test "exit status: Secure Boot off alone exits 3" {
  _fake_healthy_env
  export FAKE_SB_STATE="SecureBoot disabled"
  run bash /project/verify
  assert_failure 3
  assert_output --partial "⚠️  Secure Boot is OFF"
  assert_equal "${lines[-1]}" "15 passed, 1 warning — nothing for install to fix; the rest is up to you"
}

@test "exit status: a warning install fixes exits 2, not 3" {
  _fake_healthy_env
  printf 'systemd-boot, older' >"$BATS_TEST_TMPDIR/esp/EFI/systemd/systemd-bootx64.efi"
  run bash /project/verify
  assert_failure 2
  assert_output --partial "⚠️  Consistency: systemd-bootx64.efi differs"
  assert_equal "${lines[-1]}" "15 passed, 1 warning — re-run the install script to fix"
}

@test "exit status: a failure install fixes outranks Secure Boot off" {
  _fake_healthy_env
  export FAKE_SB_STATE="SecureBoot disabled"
  rm /etc/apt/apt.conf.d/99-uki-restore
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ APT hook: /etc/apt/apt.conf.d/99-uki-restore missing"
}

@test "exit status: a full ESP exits 1 and outranks what install fixes" {
  _fake_healthy_env
  export FAKE_ESP_AVAIL_KB=102400
  rm /etc/apt/apt.conf.d/99-uki-restore
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ ESP has only 100 MB free"
  assert_equal "${lines[-1]}" "14 passed, 2 failures — install cannot get past this; fix it by hand first"
}

@test "exit status: a lost certificate beside an existing key exits 1" {
  # install keeps an existing MOK.key, so it would never regenerate MOK.der.
  _fake_healthy_env
  rm /etc/mok/MOK.der
  run bash /project/verify
  assert_failure 1
  assert_output --partial "❌ MOK key material: /etc/mok/MOK.der missing — restore /etc/mok from a backup"
}

@test "exit status: a lost key exits 2, since install generates a new pair" {
  _fake_healthy_env
  rm /etc/mok/MOK.key
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ MOK key material: /etc/mok/MOK.key missing"
  refute_output --partial "restore /etc/mok"
}

@test "exit status: no bootctl exits 2, since install installs systemd-boot-tools first" {
  # A machine with the MOK enrolled and nothing else yet: every check that asks
  # bootctl fails, and none of that is the user's to fix.
  _fake_healthy_env
  rm "$BATS_TEST_TMPDIR/bin/bootctl"
  local f
  while f=$(command -v bootctl); do
    mv "$f" "$f.hidden"
    echo "$f" >>"$BATS_TEST_TMPDIR/hidden"
  done
  run bash /project/verify
  assert_failure 2
  assert_output --partial "❌ Packages/binaries: bootctl missing — package systemd-boot-tools not installed"
  assert_output --partial "❌ ESP: cannot detect the ESP without bootctl"
  refute_output --partial "All systemd-boot copies match"
  refute_output --partial "install cannot get past this"
}
