#!/usr/bin/env bats

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'
load 'helpers/bats-mock/stub'

setup() {
  # EFI_SYS_DIR is set by run_tests to /tmp/fake-efi; create it so the
  # precondition check passes. The real /sys/firmware is masked by Docker.
  mkdir -p "$EFI_SYS_DIR"
}

teardown() {
  rm -rf /etc/mok "$EFI_SYS_DIR"
  unstub dracut  2>/dev/null || true
  unstub mokutil 2>/dev/null || true
}

# Stubs that let the script pass preconditions and exit cleanly after Run 1
# (MOK not yet enrolled). Tests that need to go further override these.
run1_stubs() {
  # puts dracut on PATH so 'command -v dracut' succeeds; never actually called
  stub dracut
  # MOK not enrolled, not pending → script queues enrollment and exits (Run 1)
  stub mokutil \
    "--test-key * : exit 1" \
    "--list-new : exit 0" \
    "--import * : exit 0"
}

@test "sanity: true exits 0" {
  run true
  assert_success
}

@test "step 1: generates MOK key pair when absent" {
  run1_stubs
  run bash /project/install
  assert_success
  assert_output --partial "MOK key generated"

  # All three key files must exist
  [ -f /etc/mok/MOK.key ]
  [ -f /etc/mok/MOK.pem ]
  [ -f /etc/mok/MOK.der ]

  # Permissions: directory 700, private files 600, public DER 644
  [ "$(stat -c %a /etc/mok)"         = "700" ]
  [ "$(stat -c %a /etc/mok/MOK.key)" = "600" ]
  [ "$(stat -c %a /etc/mok/MOK.pem)" = "600" ]
  [ "$(stat -c %a /etc/mok/MOK.der)" = "644" ]
}

@test "step 1: skips key generation when MOK key already exists" {
  mkdir -p /etc/mok
  touch /etc/mok/MOK.key /etc/mok/MOK.pem /etc/mok/MOK.der

  run1_stubs
  run bash /project/install
  assert_success
  assert_output --partial "MOK key already exists"
  refute_output --partial "Generating MOK key pair"
}
