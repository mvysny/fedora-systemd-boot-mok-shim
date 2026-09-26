#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'
load 'helpers/bats-mock/stub'

# converge runs its siblings ./verify and ./install, so each test copies it into a scratch
# checkout beside fakes of both; FAKE_VERIFY_RC and FAKE_INSTALL_RC pick their exit status,
# and each appends its name to calls.log. systemctl and sleep are bats-mock stubs, so a
# reboot the test did not plan fails the test.

setup() {
  checkout="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$checkout"
  cp /project/converge "$checkout/"
  local name
  for name in verify install; do
    cat >"$checkout/$name" <<SCRIPT
#!/bin/bash
echo $name >>"$checkout/calls.log"
exit \${FAKE_${name^^}_RC:-0}
SCRIPT
    chmod +x "$checkout/$name"
  done
  stub systemctl
  stub sleep
}

teardown() {
  unstub systemctl
  unstub sleep
}

calls() { cat "$checkout/calls.log"; }

# Runs converge on a pseudo-terminal whose keyboard sends Enter; script(1) is essential.
run_on_terminal() {
  run bash -c "printf '\n' | script -qec '$checkout/converge' /dev/null"
}

@test "verify all green: carries on without install" {
  export FAKE_VERIFY_RC=0
  run "$checkout/converge" </dev/null
  assert_success
  assert_equal "$(calls)" "verify"
}

@test "verify 3, only the user can fix the rest: carries on without install" {
  export FAKE_VERIFY_RC=3
  run "$checkout/converge" </dev/null
  assert_success
  assert_equal "$(calls)" "verify"
}

@test "verify 1: stops for a fix by hand without install" {
  export FAKE_VERIFY_RC=1
  run "$checkout/converge" </dev/null
  assert_failure 1
  assert_output --partial "ERROR: fix the above by hand, then run ./converge again."
  assert_equal "$(calls)" "verify"
}

@test "verify crashing: stops as a fix by hand, never runs install" {
  export FAKE_VERIFY_RC=127
  run "$checkout/converge" </dev/null
  assert_failure 1
  assert_equal "$(calls)" "verify"
}

@test "verify 2 without a terminal: runs install, asks for the reboot, exits 4" {
  export FAKE_VERIFY_RC=2
  run "$checkout/converge" </dev/null
  assert_failure 4
  assert_output --partial ">>> Reboot, then run ./converge again."
  assert_equal "$(calls)" $'verify\ninstall'
}

@test "verify 2, install failing: exits with install's status, no reboot" {
  export FAKE_VERIFY_RC=2 FAKE_INSTALL_RC=5
  run_on_terminal
  assert_failure 5
  refute_output --partial "Press Enter"
  assert_equal "$(calls)" $'verify\ninstall'
}

@test "verify 2 on a terminal: runs install, reboots on Enter and never returns" {
  export FAKE_VERIFY_RC=2
  unstub systemctl; unstub sleep
  stub systemctl "reboot : true"
  stub sleep "infinity : true"
  run_on_terminal
  assert_success
  assert_output --partial ">>> Press Enter to reboot, Ctrl-C to postpone."
  assert_equal "$(calls)" $'verify\ninstall'
}

@test "verify 2 on a terminal, reboot refused: exits with systemctl's status" {
  export FAKE_VERIFY_RC=2
  unstub systemctl
  stub systemctl "reboot : exit 6"
  run_on_terminal
  assert_failure 6
}
