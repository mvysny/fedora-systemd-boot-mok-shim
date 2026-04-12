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
  # No check should pass in a bare container
  refute_output --partial "0 failures"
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
