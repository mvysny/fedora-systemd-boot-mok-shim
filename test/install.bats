#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'
load 'helpers/bats-mock/stub'

setup() {
  # EFI_SYS_DIR is set by run_tests / test/in_container to /tmp/fake-efi; create it so the
  # precondition check passes. The real /sys/firmware is masked by podman.
  mkdir -p "$EFI_SYS_DIR"
}

teardown() {
  rm -rf /etc/mok /etc/kernel /usr/lib/systemd /etc/apt/apt.conf.d/99-uki-restore "$EFI_SYS_DIR"
  # Fake kernel planted by the step 5 and integration tests, and the /boot decoy beside
  # it. Named explicitly, never globbed, so this can't delete a real kernel.
  rm -rf /usr/lib/modules/9.9.9-test
  rm -f /boot/vmlinuz-8.8.8-decoy
  rm -f "$BATS_MOCK_BINDIR/df"
  unstub dracut      2>/dev/null || true
  unstub mokutil     2>/dev/null || true
  unstub apt-get     2>/dev/null || true
  unstub bootctl     2>/dev/null || true
  unstub efibootmgr  2>/dev/null || true
}

# Place dummy MOK files so step 1 is skipped in tests focused on later steps.
# The DER must be a real certificate so openssl can compute its fingerprint.
create_dummy_mok() {
  mkdir -p /etc/mok
  openssl req -new -x509 -newkey rsa:2048 -keyout /etc/mok/MOK.key \
    -out /etc/mok/MOK.pem -nodes -days 1 -subj "/CN=Test/" 2>/dev/null
  openssl x509 -in /etc/mok/MOK.pem -outform DER -out /etc/mok/MOK.der
}

# SHA1 fingerprint of the dummy MOK, for use in mokutil stubs.
# Must be called after create_dummy_mok.
dummy_mok_sha1() {
  openssl x509 -inform DER -in /etc/mok/MOK.der -noout -fingerprint -sha1 \
    | sed 's/.*=//' | tr '[:upper:]' '[:lower:]'
}

# Write a df stub that dispatches on --output=size / --output=avail.
# Usage: stub_df <size_kb> <avail_kb>
# Any other df invocation fails loudly.
stub_df() {
  local size_kb="$1" avail_kb="$2"
  mkdir -p "$BATS_MOCK_BINDIR"
  cat > "$BATS_MOCK_BINDIR/df" <<SCRIPT
#!/usr/bin/env bash
case "\$*" in
  *--output=size*)  printf '1K-blocks\n${size_kb}\n' ;;
  *--output=avail*) printf '1K-blocks\n${avail_kb}\n' ;;
  *) echo "BUG: unexpected df call: df \$*" >&2; exit 99 ;;
esac
SCRIPT
  chmod +x "$BATS_MOCK_BINDIR/df"
}

# Stubs for a Run 1 scenario: MOK not enrolled, not pending.
# Script exits 0 after queuing enrollment.
run1_stubs() {
  stub dracut
  stub mokutil \
    "--list-enrolled : exit 0" \
    "--list-new : exit 0" \
    "--import * : exit 0"
}

# ---------------------------------------------------------------------------
# Step 1: MOK key generation
# ---------------------------------------------------------------------------

@test "sanity: true exits 0" {
  run true
  assert_success
}

@test "precondition: aborts when the rebuild-ukis sibling script is missing" {
  # Step 11 invokes ./rebuild-ukis, so a partial checkout must fail up front
  # rather than after MOK enrollment and ten steps of work. This check runs
  # before the dracut/mokutil ones, so no stubs are needed to reach it.
  cp /project/install "$BATS_TEST_TMPDIR/install"
  cp -r /project/root "$BATS_TEST_TMPDIR/root"
  run bash "$BATS_TEST_TMPDIR/install"
  assert_failure
  assert_output --partial "rebuild-ukis not found or not executable"
  assert_output --partial "complete checkout"
}

@test "precondition: aborts when the root/ static config tree is missing" {
  # Step 4 copies install.conf and uki.conf from ./root, so a partial checkout
  # must fail up front, before MOK enrollment.
  cp /project/install /project/rebuild-ukis "$BATS_TEST_TMPDIR/"
  run bash "$BATS_TEST_TMPDIR/install"
  assert_failure
  assert_output --partial "root/etc/kernel/install.conf not found"
  assert_output --partial "complete checkout"
}

@test "precondition: aborts with a clear error when mokutil is missing" {
  # dracut is stubbed so the earlier precondition passes; mokutil is left
  # unstubbed and is absent from the base image (only openssl is installed by
  # run_tests), so the mokutil precondition is the one that fires. Placed
  # before any test that runs real apt-get installs, so nothing has pulled
  # mokutil in yet.
  stub dracut
  run bash /project/install
  assert_failure
  assert_output --partial "mokutil is not installed"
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
  create_dummy_mok
  run1_stubs
  run bash /project/install
  assert_success
  assert_output --partial "MOK key already exists"
  refute_output --partial "Generating MOK key pair"
}

# ---------------------------------------------------------------------------
# Step 2: MOK enrollment
# ---------------------------------------------------------------------------

@test "step 2: continues when MOK is enrolled" {
  create_dummy_mok
  local sha1; sha1=$(dummy_mok_sha1)
  stub dracut
  # Stub apt-get to fail so the script aborts at step 3 without needing to
  # stub the entire rest of the run. We only care that step 2 passed through.
  stub apt-get "* : exit 1"
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"

  run bash /project/install
  assert_failure  # fails at apt-get, not at step 2
  assert_output --partial "MOK key is enrolled"
  refute_output --partial "enrollment"
}

@test "step 2: exits and prints reminder when enrollment is pending" {
  create_dummy_mok
  stub dracut
  stub mokutil \
    "--list-enrolled : exit 0" \
    "--list-new : echo 'pending_key_data'"

  run bash /project/install
  assert_success
  assert_output --partial "MOK enrollment is pending"
  refute_output --partial "Requesting enrollment"
}

@test "step 2: requests enrollment and exits when MOK is not enrolled" {
  create_dummy_mok
  run1_stubs

  run bash /project/install
  assert_success
  assert_output --partial "MOK key is not enrolled. Requesting enrollment"
  assert_output --partial "MOK enrollment requested"
}

# ---------------------------------------------------------------------------
# Step 3: Install prerequisite packages
# ---------------------------------------------------------------------------

# Common setup for step-3 tests: MOK enrolled, preconditions pass.
step3_pre() {
  create_dummy_mok
  local sha1; sha1=$(dummy_mok_sha1)
  stub dracut
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"
}

@test "step 3: fails when apt-get exits non-zero" {
  step3_pre
  stub apt-get "-qq install -y systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools : exit 1"

  run bash /project/install
  assert_failure
  assert_output --partial "Installing prerequisite packages"
}

@test "step 3: fails when EFI stub is missing after install" {
  step3_pre
  stub apt-get "-qq install -y systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools : exit 0"
  # Do NOT create the EFI stub file — it should be absent.

  run bash /project/install
  assert_failure
  assert_output --partial "EFI stub not found"
}

@test "step 3: installs packages and continues when EFI stub present" {
  step3_pre
  # Step 3 succeeds; step 5 fails so the test stays focused on step 3.
  stub apt-get \
    "-qq install -y systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools : exit 0" \
    "-qq install -y systemd-boot : exit 1"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub
  mkdir -p /etc/kernel  # step 4 writes config files here

  run -127 bash /project/install
  assert_failure  # fails at step 5 (bootctl not found), not step 3
  assert_output --partial "Installing prerequisite packages"
  refute_output --partial "EFI stub not found"
}

# ---------------------------------------------------------------------------
# Step 4: Write configuration files
# ---------------------------------------------------------------------------

# Common setup for step-4 tests: steps 1-3 pass, step 5 (ESP detect) fails.
# This means step 4 runs to completion before the script exits.
step4_pre() {
  create_dummy_mok
  local sha1; sha1=$(dummy_mok_sha1)
  stub dracut
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"
  stub apt-get \
    "-qq install -y systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools : exit 0"
  # bootctl fails → script aborts at step 5 (ESP detection), after step 4 completes.
  stub bootctl "--print-esp-path : exit 1"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub
  mkdir -p /etc/kernel
}

@test "step 4: copies install.conf and uki.conf verbatim from root/" {
  step4_pre
  # Plant stale content first: a re-run must overwrite it, not leave it.
  echo "layout=bls" >/etc/kernel/install.conf
  run bash /project/install
  # Script fails at step 5 (ESP detect) — step 4 has already completed.
  cmp /project/root/etc/kernel/install.conf /etc/kernel/install.conf
  cmp /project/root/etc/kernel/uki.conf /etc/kernel/uki.conf
  [ "$(stat -c %a /etc/kernel/install.conf)" = "644" ]
  [ "$(stat -c %a /etc/kernel/uki.conf)" = "644" ]
}

@test "step 4: creates cmdline file when absent and strips BOOT_IMAGE and machine_id" {
  step4_pre
  run bash /project/install
  assert_failure
  assert_output --partial "Created /etc/kernel/cmdline"
  [ -f /etc/kernel/cmdline ]
  run grep "BOOT_IMAGE" /etc/kernel/cmdline
  assert_failure  # BOOT_IMAGE must have been stripped out
  run grep "systemd.machine_id" /etc/kernel/cmdline
  assert_failure  # systemd.machine_id= is re-added at build time, must not round-trip
}

@test "step 4: skips cmdline prompt when file already matches derived value" {
  step4_pre
  derived=$(sed -E 's/BOOT_IMAGE=[^ ]* ?//; s/systemd\.machine_id=[^ ]* ?//' /proc/cmdline | sed 's/[[:space:]]*$//')
  echo "$derived" > /etc/kernel/cmdline

  run bash /project/install
  assert_failure  # fails at step 5 (ESP detect)
  refute_output --partial "differs from current boot parameters"
  refute_output --partial "Created /etc/kernel/cmdline"
}

@test "step 4: prompts user when cmdline file differs from boot parameters" {
  step4_pre
  echo "custom_kernel_param" > /etc/kernel/cmdline

  # Pipe a newline to unblock the read -r prompt; script then continues to
  # step 5 (ESP detect) where bootctl fails.
  run bash -c 'echo "" | bash /project/install'
  assert_failure  # fails at step 5 (ESP detect) after user "presses Enter"
  assert_output --partial "differs from current boot parameters"
}

# ---------------------------------------------------------------------------
# Step 5: Detect and validate ESP
# ---------------------------------------------------------------------------

# Common setup for step-5 tests: steps 1-4 pass.
# df is stubbed to fail (0 KB) so tests that reach the ESP size check without
# calling stub_df themselves blow up loudly instead of silently passing on the
# large container filesystem.
step5_pre() {
  create_dummy_mok
  local sha1; sha1=$(dummy_mok_sha1)
  stub dracut
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"
  stub apt-get \
    "-qq install -y systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools : exit 0"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub
  mkdir -p /etc/kernel
  stub_df 0 0
}

@test "step 5: fails when bootctl cannot detect ESP" {
  step5_pre
  stub bootctl "--print-esp-path : exit 1"

  run bash /project/install
  assert_failure
}

@test "step 5: detects ESP and continues" {
  step5_pre
  mkdir -p "$BATS_TEST_TMPDIR/esp"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 2000000 1800000

  run bash /project/install
  assert_failure  # fails at step 6, not step 5
  assert_output --partial "Detected ESP at: $BATS_TEST_TMPDIR/esp"
}

@test "step 5: fails when ESP total size is below 500 MiB" {
  step5_pre
  mkdir -p "$BATS_TEST_TMPDIR/esp"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 300000 200000  # ~293 MiB total

  run bash /project/install
  assert_failure
  assert_output --partial "At least 500 MiB is required"
  refute_output --partial "Installing systemd-boot"
}

@test "step 5: fails when ESP free space is below 400 MiB" {
  step5_pre
  mkdir -p "$BATS_TEST_TMPDIR/esp"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 600000 300000  # ~586 MiB total, ~293 MiB free

  run bash /project/install
  assert_failure
  assert_output --partial "At least 400 MiB of free space is required"
  refute_output --partial "Installing systemd-boot"
}

@test "step 5: a repair run counts installed kernels' UKIs as free space" {
  # A 586 MiB ESP holding the UKI of an installed kernel: 293 MiB free on its own,
  # 443 MiB with the 150 MiB UKI that step 11 rebuilds in place.
  step5_pre
  mkdir -p "$BATS_TEST_TMPDIR/esp/EFI/Linux"
  truncate -s 150M "$BATS_TEST_TMPDIR/esp/EFI/Linux/deadbeef-9.9.9-test.efi"
  mkdir -p /usr/lib/modules/9.9.9-test && touch /usr/lib/modules/9.9.9-test/vmlinuz
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 600000 300000

  run bash /project/install
  assert_failure  # fails at step 6, not step 5
  refute_output --partial "At least 400 MiB of free space is required"
  assert_output --partial "WARNING: ESP is only"
}

@test "step 5: a UKI with no installed kernel does not count as free space" {
  # Nothing rebuilds an orphaned UKI, so it keeps its space.
  step5_pre
  mkdir -p "$BATS_TEST_TMPDIR/esp/EFI/Linux"
  truncate -s 150M "$BATS_TEST_TMPDIR/esp/EFI/Linux/deadbeef-9.9.9-test.efi"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 600000 300000

  run bash /project/install
  assert_failure
  assert_output --partial "ESP has only 292 MiB free. At least 400 MiB of free space is required"
}

@test "step 5: warns when ESP is below 1 GiB" {
  step5_pre
  mkdir -p "$BATS_TEST_TMPDIR/esp"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 600000 500000  # ~586 MiB total, ~488 MiB free

  run bash /project/install
  assert_failure  # fails at step 6, not step 5
  assert_output --partial "WARNING: ESP is only"
  assert_output --partial "1 GiB or more is recommended"
}

@test "step 5: reports sufficient when ESP is 1 GiB or more" {
  step5_pre
  mkdir -p "$BATS_TEST_TMPDIR/esp"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 2000000 1800000  # ~1.9 GiB

  run bash /project/install
  assert_failure  # fails at step 6, not step 5
  assert_output --partial "ESP size:"
  assert_output --partial "sufficient"
}

# ---------------------------------------------------------------------------
# Step 6: Install systemd-boot
# ---------------------------------------------------------------------------

# Common setup for step-6 tests: steps 1-5 pass.
step6_pre() {
  create_dummy_mok
  local sha1; sha1=$(dummy_mok_sha1)
  stub dracut
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub
  mkdir -p /etc/kernel
  mkdir -p "$BATS_TEST_TMPDIR/esp"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 2000000 1800000
}

@test "step 6: fails when apt-get exits non-zero" {
  step6_pre
  stub apt-get \
    "-qq install -y systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools : exit 0" \
    "-qq install -y systemd-boot : exit 1"

  run bash /project/install
  assert_failure
  assert_output --partial "Installing systemd-boot"
}

# ---------------------------------------------------------------------------
# Step 8: Clean up unwanted UEFI boot entry
# ---------------------------------------------------------------------------

# Common setup for step-8 tests: steps 1-7 pass; step 9 fails naturally
# because sbsign is not installed in the unit-test container image.
step8_pre() {
  create_dummy_mok
  local sha1; sha1=$(dummy_mok_sha1)
  stub dracut
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"
  stub apt-get \
    "-qq install -y systemd-ukify sbsigntool systemd-boot-efi systemd-boot-tools : exit 0" \
    "-qq install -y systemd-boot : exit 0"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub
  mkdir -p /etc/kernel
  mkdir -p "$BATS_TEST_TMPDIR/esp/EFI/ubuntu" "$BATS_TEST_TMPDIR/esp/EFI/systemd" "$BATS_TEST_TMPDIR/esp/EFI/BOOT"
  stub bootctl "--print-esp-path : echo $BATS_TEST_TMPDIR/esp"
  stub_df 2000000 1800000
}

@test "step 8: skips removal when no Linux Boot Manager entry exists" {
  step8_pre
  stub efibootmgr "* : echo 'BootCurrent: 0001'"

  run -127 bash /project/install
  assert_failure  # fails at step 9 (sbsign not installed in unit-test image)
  assert_output --partial "No 'Linux Boot Manager' UEFI boot entry found (already clean)"
  refute_output --partial "Removed"
}

@test "step 8: removes Linux Boot Manager entry when found" {
  step8_pre
  stub efibootmgr \
    "* : echo 'Boot0001* Linux Boot Manager'" \
    "-b 0001 -B : exit 0"

  run -127 bash /project/install
  assert_failure  # fails at step 9
  assert_output --partial "Removed 'Linux Boot Manager' UEFI boot entry (Boot0001)"
  refute_output --partial "already clean"
}

# ---------------------------------------------------------------------------
# Integration test: full run with real package installs
# ---------------------------------------------------------------------------

@test "integration: full script run with real apt-get installs" {
  # apt-get is NOT stubbed — packages are installed for real inside the container.
  # UEFI commands (mokutil, bootctl, efibootmgr) and dracut are replaced with
  # hand-written fakes rather than bats-mock stubs, because bats-mock is strict
  # about call count and argument patterns, and package postinst scripts (e.g.
  # systemd-boot's postinst calls bootctl) would trigger unexpected stub hits.

  local fake_bin fake_esp
  fake_bin=$(mktemp -d)
  fake_esp=$(mktemp -d)
  mkdir -p "$fake_esp/EFI/ubuntu" "$fake_esp/EFI/systemd" "$fake_esp/EFI/BOOT"

  # Pre-create the MOK key to simulate run 2 (key already exists, MOK enrolled).
  # Without this, the script detects a freshly generated key that appears
  # enrolled immediately, which correctly trips the integrity guard.
  create_dummy_mok

  # dracut: only checked with `command -v`; a no-op binary is sufficient.
  cat > "$fake_bin/dracut" <<'EOF'
#!/bin/bash
exit 0
EOF

  # mokutil: simulate "MOK enrolled" for --list-enrolled by computing the
  # key's fingerprint at runtime (the key doesn't exist yet when this fake
  # is written); handle all other calls (including --sb-state).
  cat > "$fake_bin/mokutil" <<'EOF'
#!/bin/bash
case "$1" in
  --list-enrolled)
    sha1=$(openssl x509 -inform DER -in /etc/mok/MOK.der -noout -fingerprint -sha1 2>/dev/null \
      | sed 's/.*=//' | tr '[:upper:]' '[:lower:]')
    echo "SHA1 Fingerprint: $sha1"
    ;;
  --sb-state) echo "SecureBoot disabled" ;;
  *) exit 0 ;;
esac
EOF

  # efibootmgr: return output with no "Linux Boot Manager" entry.
  cat > "$fake_bin/efibootmgr" <<'EOF'
#!/bin/bash
echo "BootCurrent: 0001"
exit 0
EOF

  # df: dispatch on --output=size / --output=avail; fail on anything else.
  cat > "$fake_bin/df" <<'EOF'
#!/bin/bash
case "$*" in
  *--output=size*)  printf '1K-blocks\n2000000\n' ;;
  *--output=avail*) printf '1K-blocks\n1800000\n' ;;
  *) echo "BUG: unexpected df call: df $*" >&2; exit 99 ;;
esac
EOF

  # bootctl: return fake ESP for --print-esp-path; silently ignore all other
  # invocations (e.g. from systemd-boot postinst scripts).
  cat > "$fake_bin/bootctl" <<EOF
#!/bin/bash
if [[ "\$1" == "--print-esp-path" ]]; then
  echo "$fake_esp"
fi
exit 0
EOF

  # kernel-install: record each invocation so the step 11 rebuild can be asserted
  # on. The container has no real kernels, so /usr/lib/modules/9.9.9-test/vmlinuz is
  # planted below to give rebuild-ukis something to iterate over, and a kernel on /boot
  # that it must ignore (D_kernels_from_modules).
  cat > "$fake_bin/kernel-install" <<EOF
#!/bin/bash
echo "\$*" >>"$fake_bin/kernel-install.calls"
exit 0
EOF
  mkdir -p /usr/lib/modules/9.9.9-test && touch /usr/lib/modules/9.9.9-test/vmlinuz
  touch /boot/vmlinuz-8.8.8-decoy

  chmod +x "$fake_bin"/*
  export PATH="$fake_bin:$PATH"
  export DEBIAN_FRONTEND=noninteractive

  run bash /project/install
  assert_success
  assert_output --partial "Setup complete"

  # Step 11 rebuilt every installed kernel's UKI...
  assert_output --partial "Rebuilding UKIs for all installed kernels"
  assert_output --partial "Rebuilding UKI for kernel 9.9.9-test"
  # ...by actually calling kernel-install, not just announcing it.
  run cat "$fake_bin/kernel-install.calls"
  assert_output --partial "add 9.9.9-test /usr/lib/modules/9.9.9-test/vmlinuz"
  # ...and never signed an image from the unencrypted /boot.
  refute_output --partial "8.8.8-decoy"

  # MOK key pair present (pre-created above to simulate run 2)
  [ -f /etc/mok/MOK.key ]
  [ -f /etc/mok/MOK.pem ]
  [ -f /etc/mok/MOK.der ]

  # Configuration files written
  [ -f /etc/kernel/install.conf ]
  [ -f /etc/kernel/uki.conf ]
  [ -f /etc/kernel/cmdline ]

  # Signed systemd-boot deployed to all three ESP locations
  [ -f "$fake_esp/EFI/ubuntu/grubx64.efi" ]
  [ -f "$fake_esp/EFI/systemd/systemd-bootx64.efi" ]
  [ -f "$fake_esp/EFI/BOOT/BOOTX64.EFI" ]

  # APT hook written with correct content
  run cat /etc/apt/apt.conf.d/99-uki-restore
  assert_output --partial 'DPkg::Post-Invoke'
  assert_output --partial 'sbsign --key /etc/mok/MOK.key --cert /etc/mok/MOK.pem'
  assert_output --partial "$fake_esp/EFI/ubuntu/grubx64.efi"
  assert_output --partial "$fake_esp/EFI/systemd/systemd-bootx64.efi"
  assert_output --partial "$fake_esp/EFI/BOOT/BOOTX64.EFI"

  rm -rf "$fake_bin" "$fake_esp"
}
