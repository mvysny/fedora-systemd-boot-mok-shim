#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'

# ---------------------------------------------------------------------------
# Happy path: bare container where everything is missing.
# The verify script should run to completion without crashing and report
# the expected failures/warnings.
# ---------------------------------------------------------------------------

@test "bare system: does not crash, reports failures" {
  run bash /project/verify
  assert_success
  # Footer must contain "failures"
  assert_output --partial "failures"
  # No check should pass in a bare container. Match the exact token ", 0 failures"
  # so that counts like 10, 20, 30 don't accidentally match on "0 failures".
  refute_output --partial ", 0 failures"
}

@test "bare system: header and footer format" {
  run bash /project/verify
  assert_success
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
  assert_success
  assert_output --partial "❌ MOK key material: /etc/mok directory missing"
}

@test "bare system: MOK enrollment fails" {
  run bash /project/verify
  assert_success
  assert_output --partial "❌ MOK not enrolled"
}

@test "bare system: configuration files fail" {
  run bash /project/verify
  assert_success
  assert_output --partial "❌ Configuration: /etc/kernel/install.conf missing"
  assert_output --partial "❌ Configuration: /etc/kernel/uki.conf missing"
  assert_output --partial "❌ Configuration: /etc/kernel/cmdline missing"
}

@test "bare system: dracut package missing" {
  run bash /project/verify
  assert_success
  # dracut is never installed by prior tests, so it reliably fails here.
  # Other packages (systemd-ukify, sbsigntool, etc.) may have been installed
  # by the install.bats integration test in the same container.
  assert_output --partial "❌ Packages/binaries: package dracut not installed"
}

@test "zz-systemd-boot bridge hook missing is reported" {
  # verify must diagnose a missing bridge hook explicitly — without it, new
  # kernel installs never call kernel-install and new UKIs never get built.
  # install.bats's integration test may have installed the systemd-boot
  # package earlier in the same container, so delete the hooks from both
  # release locations first to force the failure path.
  rm -f /etc/kernel/postinst.d/zz-systemd-boot \
        /usr/share/kernel/postinst.d/zz-systemd-boot
  run bash /project/verify
  assert_success
  assert_output --partial "zz-systemd-boot kernel hook missing"
}

@test "bare system: ESP detection fails" {
  run bash /project/verify
  assert_success
  assert_output --partial "❌ ESP: bootctl --print-esp-path failed"
}

@test "bare system: APT hook fails" {
  run bash /project/verify
  assert_success
  assert_output --partial "❌ APT hook: /etc/apt/apt.conf.d/99-uki-restore missing"
}

@test "bare system: UEFI boot entry fails" {
  run bash /project/verify
  assert_success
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
if [[ "\$1" == "--print-esp-path" ]]; then echo "$esp"; exit 0; fi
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
  assert_success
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
  assert_success
  refute_output --partial "Signature non-fatal"
  refute_output --partial "Signature invalid"
  assert_output --partial "All signatures valid"
}
