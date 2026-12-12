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
  rm -rf /etc/mok /etc/kernel /usr/lib/systemd "$EFI_SYS_DIR"
  rm -f /etc/dracut.conf.d/90-no-rescue-image.conf
  # Step 8's hook. The actions file goes first and always: left behind, it would run the
  # hook against a deleted ESP on every later dnf call in this container.
  rm -f /etc/dnf/libdnf5-plugins/actions.d/99-uki-restore.actions /usr/local/libexec/uki-restore
  # Fake kernel planted by the step 5 and integration tests, and the /boot decoy beside
  # it. Named explicitly, never globbed, so this can't delete a real kernel.
  rm -rf /usr/lib/modules/9.9.9-test
  rm -f /boot/vmlinuz-8.8.8-decoy
  # The precondition tests swap /etc/os-release and plant the image-mode marker.
  if [[ -e "$BATS_TEST_TMPDIR/os-release.saved" || -L "$BATS_TEST_TMPDIR/os-release.saved" ]]; then
    rm -f /etc/os-release
    mv "$BATS_TEST_TMPDIR/os-release.saved" /etc/os-release
  fi
  rm -f /run/ostree-booted
  rm -f "$BATS_MOCK_BINDIR/df" "$BATS_MOCK_BINDIR/efibootmgr"
  unstub dracut     2>/dev/null || true
  unstub mokutil     2>/dev/null || true
  unstub dnf         2>/dev/null || true
  unstub bootctl     2>/dev/null || true
  unstub findmnt     2>/dev/null || true
  unstub sbsign      2>/dev/null || true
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

# Write an efibootmgr stub: a "Fedora" entry 0004 and a ThinkPad's generic disk entry 0019.
# Usage: stub_efibootmgr <BootCurrent>; an empty argument leaves the BootCurrent line out.
# Any argument to efibootmgr itself fails loudly: install only ever lists the entries.
stub_efibootmgr() {
  local current="$1"
  mkdir -p "$BATS_MOCK_BINDIR"
  {
    echo '#!/usr/bin/env bash'
    echo '[[ $# -eq 0 ]] || { echo "BUG: unexpected efibootmgr call: efibootmgr $*" >&2; exit 99; }'
    echo "cat <<'ENTRIES'"
    [[ -z "$current" ]] || echo "BootCurrent: $current"
    echo 'Timeout: 0 seconds'
    echo 'BootOrder: 0004,0019'
    printf 'Boot0004* Fedora\tHD(1,GPT,a161bf45-9d5c-4224-9d5b-019c26f78ece,0x800,0x12c000)/\\EFI\\fedora\\shimx64.efi\n'
    printf 'Boot0019* NVMe0\tVenMsg(bc7838d2-0f82-4d60-8316-c068ee79d25b,001c199932d94c4eae9aa0b6e98eb8a400)\n'
    echo 'ENTRIES'
  } >"$BATS_MOCK_BINDIR/efibootmgr"
  chmod +x "$BATS_MOCK_BINDIR/efibootmgr"
}

# A fake ESP as Fedora leaves it: shim in EFI/fedora/ and in the fallback path.
# Prints its path.
make_esp() {
  local esp="$BATS_TEST_TMPDIR/esp"
  mkdir -p "$esp/EFI/fedora" "$esp/EFI/BOOT"
  printf 'shim' >"$esp/EFI/fedora/shimx64.efi"
  printf 'shim' >"$esp/EFI/BOOT/BOOTX64.EFI"
  echo "$esp"
}

# Replace /etc/os-release for one test; teardown puts the real one back.
fake_os_release() {
  mv /etc/os-release "$BATS_TEST_TMPDIR/os-release.saved"
  printf '%s\n' "$@" >/etc/os-release
}

PACKAGES="systemd-ukify sbsigntools systemd-boot-unsigned libdnf5-plugin-actions"

# Stubs for a Run 1 scenario: MOK not enrolled, not pending, booted through "Fedora".
# Script exits 0 after queuing enrollment.
run1_stubs() {
  stub dracut
  stub_efibootmgr 0004
  stub mokutil \
    "--list-enrolled : exit 0" \
    "--list-new : exit 0" \
    "--import * : exit 0"
}

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

@test "sanity: true exits 0" {
  run true
  assert_success
}

@test "precondition: refuses a distro other than Fedora" {
  fake_os_release 'ID=ubuntu' 'VERSION_ID="26.04"'
  run bash /project/install
  assert_failure
  assert_output --partial "requires Fedora (detected: ubuntu)"
}

@test "precondition: refuses Fedora older than 45" {
  fake_os_release 'ID=fedora' 'VERSION_ID=44'
  run bash /project/install
  assert_failure
  assert_output --partial "Fedora 45 or higher is required (detected: 44)"
}

@test "precondition: refuses image mode" {
  touch /run/ostree-booted
  run bash /project/install
  assert_failure
  assert_output --partial "image mode (bootc/ostree) is not supported"
}

@test "precondition: aborts when the rebuild-ukis sibling script is missing" {
  # Step 9 invokes ./rebuild-ukis, so a partial checkout must fail up front
  # rather than after MOK enrollment and eight steps of work. This check runs
  # before the dracut/mokutil ones, so no stubs are needed to reach it.
  cp /project/install "$BATS_TEST_TMPDIR/install"
  cp -r /project/root "$BATS_TEST_TMPDIR/root"
  run bash "$BATS_TEST_TMPDIR/install"
  assert_failure
  assert_output --partial "rebuild-ukis not found or not executable"
  assert_output --partial "complete checkout"
}

@test "precondition: aborts when the root/ static config tree is missing" {
  # Step 4 copies the static files from ./root, so a partial checkout
  # must fail up front, before MOK enrollment.
  cp /project/install /project/rebuild-ukis "$BATS_TEST_TMPDIR/"
  run bash "$BATS_TEST_TMPDIR/install"
  assert_failure
  assert_output --partial "root/etc/kernel/install.conf not found"
  assert_output --partial "complete checkout"
}

@test "precondition: aborts with a clear error when mokutil is missing" {
  # dracut is stubbed so the earlier precondition passes; mokutil is left
  # unstubbed and is absent from the base image, so the mokutil precondition
  # is the one that fires. Placed before the integration test, whose real dnf
  # installs could pull mokutil in.
  stub dracut
  run bash /project/install
  assert_failure
  assert_output --partial "mokutil is not installed (is shim-x64 present?)"
}

# ---------------------------------------------------------------------------
# Step 1: MOK key generation
# ---------------------------------------------------------------------------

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
  # Stub dnf to fail so the script aborts at step 3 without needing to
  # stub the entire rest of the run. We only care that step 2 passed through.
  stub dnf "* : exit 1"
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"

  run bash /project/install
  assert_failure  # fails at dnf, not at step 2
  assert_output --partial "MOK key is enrolled"
  refute_output --partial "enrollment"
}

@test "step 2: exits and prints reminder when enrollment is pending" {
  create_dummy_mok
  stub dracut
  stub_efibootmgr 0004
  stub mokutil \
    "--list-enrolled : exit 0" \
    "--list-new : echo 'pending_key_data'"

  run bash /project/install
  assert_success
  assert_output --partial "MOK enrollment is pending"
  refute_output --partial "Requesting enrollment"
  refute_output --partial "WARNING"
}

@test "step 2: requests enrollment and exits when MOK is not enrolled" {
  create_dummy_mok
  run1_stubs

  run bash /project/install
  assert_success
  assert_output --partial "MOK key is not enrolled. Requesting enrollment"
  assert_output --partial "MOK enrollment requested"
  refute_output --partial "WARNING"
}

@test "step 2: warns before the import when the boot skipped the Fedora entry" {
  # As on a ThinkPad with Boot Order Lock on: "Fedora" is first in BootOrder, yet the firmware
  # took the disk's generic entry, where shim finds no MokManager (R_shim_fallback).
  create_dummy_mok
  run1_stubs
  stub_efibootmgr 0019

  run bash /project/install
  assert_success  # a warning only: the import still goes through
  assert_output --partial "WARNING: This boot did not go through the \"Fedora\" boot entry"
  assert_output --partial "BootCurrent is 0019: NVMe0"
  assert_output --partial "MOK enrollment requested"
  # Ahead of mokutil's password prompt, where Ctrl-C still leaves nothing queued.
  [[ "${output%%MOK enrollment requested*}" == *"WARNING: This boot"* ]]
}

@test "step 2: warns about the skipped Fedora entry when enrollment is pending too" {
  create_dummy_mok
  stub dracut
  stub_efibootmgr 0019
  stub mokutil \
    "--list-enrolled : exit 0" \
    "--list-new : echo 'pending_key_data'"

  run bash /project/install
  assert_success
  assert_output --partial "MOK enrollment is pending"
  assert_output --partial "BootCurrent is 0019: NVMe0"
  assert_output --partial "mokutil --revoke-import"
}

@test "step 2: warns when BootCurrent is not set or names no entry" {
  create_dummy_mok
  run1_stubs
  stub_efibootmgr ""
  run bash /project/install
  assert_success
  assert_output --partial "BootCurrent is not set: no such entry"

  unstub dracut
  unstub mokutil
  run1_stubs
  stub_efibootmgr 0007
  run bash /project/install
  assert_success
  assert_output --partial "BootCurrent is 0007: no such entry"
}

@test "step 2: an efibootmgr failure is reported and does not stop the enrollment" {
  create_dummy_mok
  run1_stubs
  printf '#!/usr/bin/env bash\nexit 2\n' >"$BATS_MOCK_BINDIR/efibootmgr"

  run bash /project/install
  assert_success
  assert_output --partial "WARNING: efibootmgr failed"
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

@test "step 3: fails when dnf exits non-zero" {
  step3_pre
  stub dnf "-q -y install $PACKAGES : exit 1"

  run bash /project/install
  assert_failure
  assert_output --partial "Installing prerequisite packages"
}

@test "step 3: fails when EFI stub is missing after install" {
  step3_pre
  stub dnf "-q -y install $PACKAGES : exit 0"
  # Do NOT create the EFI stub file — it should be absent.

  run bash /project/install
  assert_failure
  assert_output --partial "EFI stub not found"
}

@test "step 3: installs packages and continues when EFI stub present" {
  step3_pre
  # Step 3 succeeds; step 5 fails so the test stays focused on step 3.
  stub dnf "-q -y install $PACKAGES : exit 0"
  stub bootctl "--print-esp-path : exit 1"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub

  run bash /project/install
  assert_failure  # fails at step 5, not step 3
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
  stub dnf "-q -y install $PACKAGES : exit 0"
  # bootctl fails → script aborts at step 5 (ESP detection), after step 4 completes.
  stub bootctl "--print-esp-path : exit 1"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub
  # A GRUB boot, as on a fresh Fedora; the UKI-boot tests rewrite it and plant StubInfo.
  export PROC_CMDLINE=$BATS_TEST_TMPDIR/cmdline
  echo "BOOT_IMAGE=(hd0,gpt2)/vmlinuz-9.9.9 root=UUID=abc ro rhgb quiet" >"$PROC_CMDLINE"
}

# What systemd-stub leaves on a UKI boot: StubInfo set, and console= after the
# systemd.machine_id= that 60-ukify.install appends to .cmdline (R_stub_console).
uki_boot() {
  mkdir -p "$EFI_SYS_DIR/efivars"
  touch "$EFI_SYS_DIR/efivars/StubInfo-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
  echo "root=UUID=abc ro rhgb quiet systemd.machine_id=0123 console=uart,io,0x3f8 console=tty0" >"$PROC_CMDLINE"
}

@test "step 4: copies the static files verbatim from root/" {
  step4_pre
  # Plant stale content first: a re-run must overwrite it, not leave it.
  mkdir -p /etc/kernel
  echo "layout=bls" >/etc/kernel/install.conf
  run bash /project/install
  # Script fails at step 5 (ESP detect) — step 4 has already completed.
  for f in /etc/kernel/install.conf /etc/kernel/uki.conf /etc/dracut.conf.d/90-no-rescue-image.conf; do
    cmp "/project/root$f" "$f"
    [ "$(stat -c %a "$f")" = "644" ]
  done
}

@test "step 4: switches off dracut's rescue image" {
  step4_pre
  run bash /project/install
  # What 51-dracut-rescue.install reads: the last setting wins, and ours sorts after
  # dracut-config-rescue's 02-rescue.conf.
  # shellcheck disable=SC1091
  source /etc/dracut.conf.d/90-no-rescue-image.conf
  [ "$dracut_rescue_image" = "no" ]
}

@test "step 4: creates cmdline file when absent and strips BOOT_IMAGE" {
  step4_pre
  run bash /project/install
  assert_failure  # fails at step 5 (ESP detect)
  assert_output --partial "Created /etc/kernel/cmdline"
  [ "$(cat /etc/kernel/cmdline)" = "root=UUID=abc ro rhgb quiet" ]
}

@test "step 4: strips systemd.machine_id= wherever it is on a GRUB boot" {
  step4_pre
  echo "BOOT_IMAGE=/vmlinuz root=UUID=abc systemd.machine_id=0123 ro quiet" >"$PROC_CMDLINE"
  run bash /project/install
  assert_failure  # fails at step 5 (ESP detect)
  [ "$(cat /etc/kernel/cmdline)" = "root=UUID=abc ro quiet" ]
}

@test "step 4: on a UKI boot, drops systemd.machine_id= and what systemd-stub appended after it" {
  step4_pre
  uki_boot
  run bash /project/install
  assert_failure  # fails at step 5 (ESP detect)
  assert_output --partial "Created /etc/kernel/cmdline"
  [ "$(cat /etc/kernel/cmdline)" = "root=UUID=abc ro rhgb quiet" ]
}

@test "step 4: a re-run on a UKI boot does not prompt over the stub's console=" {
  step4_pre
  uki_boot
  mkdir -p /etc/kernel
  echo "root=UUID=abc ro rhgb quiet" >/etc/kernel/cmdline

  # No newline on stdin: a prompt would block on read and fail the run here.
  run bash /project/install </dev/null
  assert_failure  # fails at step 5 (ESP detect)
  refute_output --partial "differs from current boot parameters"
}

@test "step 4: skips cmdline prompt when file already matches derived value" {
  step4_pre
  mkdir -p /etc/kernel
  echo "root=UUID=abc ro rhgb quiet" >/etc/kernel/cmdline

  run bash /project/install </dev/null
  assert_failure  # fails at step 5 (ESP detect)
  refute_output --partial "differs from current boot parameters"
  refute_output --partial "Created /etc/kernel/cmdline"
}

@test "step 4: a trailing space in cmdline, as Anaconda writes it, is no difference" {
  step4_pre
  mkdir -p /etc/kernel
  printf '%s \n' "root=UUID=abc ro rhgb quiet" >/etc/kernel/cmdline

  # No newline on stdin: a prompt would end the run here.
  run bash /project/install </dev/null
  assert_failure  # fails at step 5 (ESP detect)
  refute_output --partial "differs from current boot parameters"
}

@test "step 4: a double space inside cmdline, as the Cloud image writes it, is no difference" {
  step4_pre
  mkdir -p /etc/kernel
  echo "root=UUID=abc ro  rhgb quiet" >/etc/kernel/cmdline

  # No newline on stdin: a prompt would end the run here.
  run bash /project/install </dev/null
  assert_failure  # fails at step 5 (ESP detect)
  refute_output --partial "differs from current boot parameters"
}

@test "step 4: a cmdline prompt with stdin at its end fails loudly, naming the file" {
  step4_pre
  mkdir -p /etc/kernel
  echo "custom_kernel_param" >/etc/kernel/cmdline

  run bash /project/install </dev/null
  assert_failure
  assert_output --partial "ERROR: no answer at the /etc/kernel/cmdline prompt"
  [ "$(cat /etc/kernel/cmdline)" = "custom_kernel_param" ]
}

@test "step 4: prompts user when cmdline file differs from boot parameters" {
  step4_pre
  mkdir -p /etc/kernel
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

# Common setup for step-5 tests: steps 1-4 pass, and step 7 fails on a stubbed sbsign,
# so a test that gets past steps 5 and 6 stops there.
# df is stubbed to fail (0 KB) so tests that reach the ESP size check without
# calling stub_df themselves blow up loudly instead of silently passing on the
# large container filesystem.
step5_pre() {
  create_dummy_mok
  local sha1; sha1=$(dummy_mok_sha1)
  stub dracut
  stub mokutil "--list-enrolled : echo 'SHA1 Fingerprint: $sha1'"
  stub dnf "-q -y install $PACKAGES : exit 0"
  stub sbsign "* : exit 1"
  mkdir -p /usr/lib/systemd/boot/efi
  touch /usr/lib/systemd/boot/efi/linuxx64.efi.stub
  stub_df 0 0
}

@test "step 5: fails when bootctl cannot detect ESP" {
  step5_pre
  stub bootctl "--print-esp-path : exit 1"

  run bash /project/install
  assert_failure
  refute_output --partial "Detected ESP"
}

@test "step 5: fails when shim is not on the ESP" {
  step5_pre
  local esp; esp=$(make_esp)
  rm "$esp/EFI/fedora/shimx64.efi"
  stub bootctl "--print-esp-path : echo $esp"

  run bash /project/install
  assert_failure
  assert_output --partial "shim not found at $esp/EFI/fedora/shimx64.efi"
  refute_output --partial "ESP size"
}

@test "step 5: detects ESP and continues" {
  step5_pre
  local esp; esp=$(make_esp)
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 2000000 1800000

  run bash /project/install
  assert_failure  # fails at step 7, not step 5
  assert_output --partial "Detected ESP at: $esp"
  assert_output --partial "Signing systemd-boot"
}

@test "step 5: refuses an ESP path the dnf hook's actions file cannot carry" {
  step5_pre
  local esp="$BATS_TEST_TMPDIR/my esp"
  mkdir -p "$esp/EFI/fedora"
  printf 'shim' >"$esp/EFI/fedora/shimx64.efi"
  stub bootctl "--print-esp-path : echo '$esp'"

  run bash /project/install
  assert_failure
  assert_output --partial "ESP path '$esp' has characters the dnf hook cannot carry"
  refute_output --partial "ESP size"
}

@test "step 5: fails when ESP total size is below 500 MiB" {
  step5_pre
  local esp; esp=$(make_esp)
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 300000 200000  # ~293 MiB total

  run bash /project/install
  assert_failure
  assert_output --partial "At least 500 MiB is required"
  refute_output --partial "Signing systemd-boot"
}

@test "step 5: fails when ESP free space is below 400 MiB" {
  step5_pre
  local esp; esp=$(make_esp)
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 600000 300000  # ~586 MiB total, ~293 MiB free

  run bash /project/install
  assert_failure
  assert_output --partial "At least 400 MiB of free space is required"
  refute_output --partial "Signing systemd-boot"
}

@test "step 5: a repair run counts installed kernels' UKIs as free space" {
  # A 586 MiB ESP holding the UKI of an installed kernel: 293 MiB free on its own,
  # 442 MiB with the 150 MiB UKI that step 9 rebuilds in place.
  step5_pre
  local esp; esp=$(make_esp)
  mkdir -p "$esp/EFI/Linux"
  truncate -s 150M "$esp/EFI/Linux/deadbeef-9.9.9-test.efi"
  mkdir -p /usr/lib/modules/9.9.9-test && touch /usr/lib/modules/9.9.9-test/vmlinuz
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 600000 300000

  run bash /project/install
  assert_failure  # fails at step 7, not step 5
  refute_output --partial "At least 400 MiB of free space is required"
  assert_output --partial "442 MiB usable (sufficient)"
}

@test "step 5: a UKI with no installed kernel does not count as free space" {
  # Nothing rebuilds an orphaned UKI, so it keeps its space.
  step5_pre
  local esp; esp=$(make_esp)
  mkdir -p "$esp/EFI/Linux"
  truncate -s 150M "$esp/EFI/Linux/deadbeef-9.9.9-test.efi"
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 600000 300000

  run bash /project/install
  assert_failure
  assert_output --partial "ESP has only 292 MiB free. At least 400 MiB of free space is required"
}

@test "step 5: Fedora's default 600 MiB ESP passes without a warning" {
  # df's figures for Anaconda's 600 MiB ESP on a fresh F45 install.
  step5_pre
  local esp; esp=$(make_esp)
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 613160 592584

  run bash /project/install
  assert_failure  # fails at step 7, not step 5
  assert_output --partial "ESP size: 598 MiB, 578 MiB usable (sufficient)"
  refute_output --partial "WARNING: ESP"
}

# ---------------------------------------------------------------------------
# Step 6: Check ESP mount permissions
# ---------------------------------------------------------------------------

@test "step 6: accepts the ESP as Anaconda mounts it" {
  step5_pre
  local esp; esp=$(make_esp)
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 2000000 1800000
  # fstab says umask=0077; the kernel reports it as fmask and dmask.
  stub findmnt "-n -o OPTIONS $esp : echo rw,relatime,fmask=0077,dmask=0077,codepage=437,iocharset=ascii,shortname=winnt,errors=remount-ro"

  run bash /project/install
  assert_failure  # fails at step 7
  assert_output --partial "ESP is readable by root only"
  refute_output --partial "umask=0077 to its line"
}

@test "step 6: warns about a world-readable ESP and leaves fstab alone" {
  step5_pre
  local esp; esp=$(make_esp)
  stub bootctl "--print-esp-path : echo $esp"
  stub_df 2000000 1800000
  stub findmnt "-n -o OPTIONS $esp : echo rw,relatime,fmask=0022,dmask=0022"
  local before; before=$(sha256sum /etc/fstab 2>/dev/null || echo absent)

  run bash /project/install
  assert_failure  # fails at step 7
  assert_output --partial "WARNING: $esp is not mounted with umask=0077"
  [ "$(sha256sum /etc/fstab 2>/dev/null || echo absent)" = "$before" ]
}

# ---------------------------------------------------------------------------
# Integration test: full run with real package installs
# ---------------------------------------------------------------------------

@test "integration: full script run with real dnf installs" {
  # dnf is NOT stubbed — packages are installed for real inside the container, and
  # sbsign signs the real systemd-boot binary. UEFI commands (mokutil, bootctl) and
  # dracut are replaced with hand-written fakes rather than bats-mock stubs, because
  # bats-mock is strict about call count and argument patterns.

  local fake_bin fake_esp
  fake_bin=$(mktemp -d)
  fake_esp=$(make_esp)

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
  # key's fingerprint at runtime; handle all other calls (including --sb-state).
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

  # df: dispatch on --output=size / --output=avail; fail on anything else.
  cat > "$fake_bin/df" <<'EOF'
#!/bin/bash
case "$*" in
  *--output=size*)  printf '1K-blocks\n2000000\n' ;;
  *--output=avail*) printf '1K-blocks\n1800000\n' ;;
  *) echo "BUG: unexpected df call: df $*" >&2; exit 99 ;;
esac
EOF

  # bootctl: return fake ESP for --print-esp-path; fail loudly on anything else, since
  # install calls nothing else.
  cat > "$fake_bin/bootctl" <<EOF
#!/bin/bash
if [[ "\$1" == "--print-esp-path" ]]; then
  echo "$fake_esp"
  exit 0
fi
echo "BUG: unexpected bootctl call: bootctl \$*" >&2
exit 99
EOF

  # kernel-install: record each invocation so the step 9 rebuild can be asserted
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

  run bash /project/install
  assert_success
  assert_output --partial "Setup complete"

  # Step 9 rebuilt every installed kernel's UKI...
  assert_output --partial "Rebuilding UKIs for all installed kernels"
  assert_output --partial "Rebuilding UKI for kernel 9.9.9-test"
  # ...by actually calling kernel-install, not just announcing it.
  run cat "$fake_bin/kernel-install.calls"
  assert_output --partial "add 9.9.9-test /usr/lib/modules/9.9.9-test/vmlinuz"
  # ...and never signed an image from the unencrypted /boot.
  refute_output --partial "8.8.8-decoy"

  # Configuration files written
  [ -f /etc/kernel/install.conf ]
  [ -f /etc/kernel/uki.conf ]
  [ -f /etc/kernel/cmdline ]
  [ -f /etc/dracut.conf.d/90-no-rescue-image.conf ]

  # The real systemd-boot, signed with the MOK, at both ESP paths...
  run sbverify --cert /etc/mok/MOK.pem "$fake_esp/EFI/fedora/grubx64.efi"
  assert_success
  cmp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$fake_esp/EFI/fedora/grubx64.efi"
  cmp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$fake_esp/EFI/systemd/systemd-bootx64.efi"
  # ...while shim keeps the fallback path (D_shim_fallback).
  [ "$(cat "$fake_esp/EFI/BOOT/BOOTX64.EFI")" = "shim" ]

  # Step 8: the hook verbatim from root/, and the actions file naming it with the ESP literal.
  cmp /project/root/usr/local/libexec/uki-restore /usr/local/libexec/uki-restore
  [ "$(stat -c %a /usr/local/libexec/uki-restore)" = "755" ]
  run grep -v '^#' /etc/dnf/libdnf5-plugins/actions.d/99-uki-restore.actions
  assert_output "post_transaction:::enabled=host-only raise_error=1:/usr/local/libexec/uki-restore $fake_esp"

  # The real actions plugin, which step 3 installed, runs the hook after a real dnf
  # transaction: GRUB put back at grubx64.efi is replaced by signed systemd-boot again.
  printf 'GRUB' >"$fake_esp/EFI/fedora/grubx64.efi"
  run dnf -q -y reinstall which
  assert_success
  cmp /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "$fake_esp/EFI/fedora/grubx64.efi"

  rm -rf "$fake_bin"
}
