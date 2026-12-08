#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

# The dnf hook, root/usr/local/libexec/uki-restore, run directly against a fake ESP. That the
# actions plugin runs it after a real dnf transaction is install.bats's integration test.

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'
load 'helpers/bats-mock/stub'

HOOK=/project/root/usr/local/libexec/uki-restore
UNSIGNED=/usr/lib/systemd/boot/efi/systemd-bootx64.efi
SIGNED=/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed
SBSIGN_ARGS="--key /etc/mok/MOK.key --cert /etc/mok/MOK.pem --output $SIGNED $UNSIGNED"

setup() {
  ESP="$BATS_TEST_TMPDIR/esp"
  mkdir -p "$ESP/EFI/fedora" "$ESP/EFI/systemd" "$ESP/EFI/Linux"
  printf 'GRUB' >"$ESP/EFI/fedora/grubx64.efi"
  mkdir -p /usr/lib/systemd/boot/efi /etc/kernel
  printf 'systemd-boot' >"$UNSIGNED"
  printf 'testtoken\n' >/etc/kernel/entry-token
  # A healthy system's key; sbsign is stubbed, so only the hook's own existence test reads it.
  mkdir -p /etc/mok
  : >/etc/mok/MOK.key
}

teardown() {
  rm -rf /usr/lib/systemd /etc/kernel /etc/mok
  # Named explicitly, never globbed, so this can't delete a real kernel.
  rm -rf /usr/lib/modules/9.9.9-installed
  if [[ -e "$BATS_TEST_TMPDIR/machine-id.saved" ]]; then
    mv "$BATS_TEST_TMPDIR/machine-id.saved" /etc/machine-id
  fi
  unstub sbsign         2>/dev/null || true
  unstub uname          2>/dev/null || true
  unstub kernel-install 2>/dev/null || true
}

# sbsign as it behaves for real, called with the MOK on the unsigned binary: the signed file
# appears, and one line of progress goes to stderr, noise on every dnf run.
stub_sbsign_ok() {
  stub sbsign "$SBSIGN_ARGS : printf 'signed systemd-boot' >$SIGNED; echo 'Signing Unsigned original image' >&2"
}

@test "puts signed systemd-boot at both ESP paths, with nothing on stdout and sbsign quiet" {
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"

  run --separate-stderr bash "$HOOK" "$ESP"
  assert_success
  # The actions plugin parses stdout as key=value lines and fails the transaction on any other.
  assert_output ""
  [[ "$stderr" != *"Signing Unsigned original image"* ]]
  cmp "$SIGNED" "$ESP/EFI/fedora/grubx64.efi"
  cmp "$SIGNED" "$ESP/EFI/systemd/systemd-bootx64.efi"
}

@test "recreates EFI/systemd/ when it is missing, as install step 7 does" {
  rm -rf "$ESP/EFI/systemd"
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"

  run bash "$HOOK" "$ESP"
  assert_success
  cmp "$SIGNED" "$ESP/EFI/systemd/systemd-bootx64.efi"
}

@test "a failed signing fails loudly with sbsign's error and leaves grubx64.efi alone" {
  stub sbsign "$SBSIGN_ARGS : echo 'error: cannot load key' >&2; exit 1"

  run bash "$HOOK" "$ESP"
  assert_failure
  assert_output --partial "error: cannot load key"
  assert_output --partial "ERROR: uki-restore failed"
  assert_output --partial "Re-run install"
  refute_output --partial "is missing"
  [ "$(cat "$ESP/EFI/fedora/grubx64.efi")" = "GRUB" ]
}

@test "a lost MOK.key points to a backup before install's new key" {
  rm /etc/mok/MOK.key
  stub sbsign "$SBSIGN_ARGS : exit 1"

  run bash "$HOOK" "$ESP"
  assert_failure
  assert_output --partial "ERROR: /etc/mok/MOK.key is missing. Restore /etc/mok from a backup first"
}

@test "an ESP without EFI/fedora, as when it is not mounted, fails loudly" {
  rm -rf "$ESP/EFI/fedora"
  stub_sbsign_ok

  run bash "$HOOK" "$ESP"
  assert_failure
  assert_output --partial "ERROR: uki-restore failed"
}

@test "refuses to run without an ESP argument" {
  run bash "$HOOK"
  assert_failure
  assert_output --partial "usage: uki-restore ESP"
}

@test "removes the UKI of a removed kernel through kernel-install, type2 only" {
  touch "$ESP/EFI/Linux/testtoken-9.9.9-removed.efi"
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"
  stub kernel-install "remove 9.9.9-removed --entry-type=type2 : exit 0"

  run --separate-stderr bash "$HOOK" "$ESP"
  assert_success
  # Even the hook's own progress line stays off stdout (the plugin's key=value channel).
  assert_output ""
  [[ "$stderr" == *">>> Removing the UKI of removed kernel 9.9.9-removed"* ]]
  unstub kernel-install
}

@test "keeps the UKI of an installed kernel" {
  touch "$ESP/EFI/Linux/testtoken-9.9.9-installed.efi"
  mkdir -p /usr/lib/modules/9.9.9-installed && touch /usr/lib/modules/9.9.9-installed/vmlinuz
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"
  stub kernel-install  # no plan: any call fails

  run bash "$HOOK" "$ESP"
  assert_success
  refute_output --partial "Removing"
}

@test "keeps the running kernel's UKI even when its package is gone, and says so" {
  touch "$ESP/EFI/Linux/testtoken-7.0.0-running.efi"
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"
  stub kernel-install  # no plan: any call fails

  run bash "$HOOK" "$ESP"
  assert_success
  assert_output --partial "WARNING: kernel 7.0.0-running is running but no longer installed; keeping its UKI"
}

@test "never touches a UKI with another entry token, as another OS on the ESP has" {
  touch "$ESP/EFI/Linux/otheros-9.9.9-removed.efi"
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"
  stub kernel-install  # no plan: any call fails

  run bash "$HOOK" "$ESP"
  assert_success
  refute_output --partial "Removing"
}

@test "falls back to the machine ID when there is no entry-token file" {
  rm /etc/kernel/entry-token
  cp -a /etc/machine-id "$BATS_TEST_TMPDIR/machine-id.saved"
  printf '0123456789abcdef0123456789abcdef\n' >/etc/machine-id
  touch "$ESP/EFI/Linux/0123456789abcdef0123456789abcdef-9.9.9-removed.efi"
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"
  stub kernel-install "remove 9.9.9-removed --entry-type=type2 : exit 0"

  run bash "$HOOK" "$ESP"
  assert_success
  assert_output --partial "Removing the UKI of removed kernel 9.9.9-removed"
  unstub kernel-install
}

@test "with no entry token at all, removes nothing and warns, but still restores systemd-boot" {
  rm /etc/kernel/entry-token
  cp -a /etc/machine-id "$BATS_TEST_TMPDIR/machine-id.saved"
  : >/etc/machine-id
  touch "$ESP/EFI/Linux/testtoken-9.9.9-removed.efi"
  stub_sbsign_ok

  run bash "$HOOK" "$ESP"
  assert_success
  assert_output --partial "WARNING: no entry token"
  cmp "$SIGNED" "$ESP/EFI/fedora/grubx64.efi"
  [ -e "$ESP/EFI/Linux/testtoken-9.9.9-removed.efi" ]
}

@test "a failed kernel-install remove fails loudly" {
  touch "$ESP/EFI/Linux/testtoken-9.9.9-removed.efi"
  stub_sbsign_ok
  stub uname "-r : echo 7.0.0-running"
  stub kernel-install "remove 9.9.9-removed --entry-type=type2 : exit 1"

  run bash "$HOOK" "$ESP"
  assert_failure
  assert_output --partial "ERROR: uki-restore failed"
}
