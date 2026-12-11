#!/usr/bin/env bash
# vps-prep.sh against fake useradd/sshd/systemctl/... and a fake /etc and /home. Run: bash tests/setup/test_vps_prep.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STUBS="$ROOT/tests/setup/stubs"
VSTUBS="$ROOT/tests/setup/stubs-vps"
fails=0; passed=0

# A fresh Debian 13 VPS: root (with or without an SSH key), a sudo group, no quadlethub user.
new_case() {
  T=$(mktemp -d); export STUB_LOG="$T/log" QH_ETC="$T/etc" QH_HOME_ROOT="$T/home" QH_RUN="$T/run" QH_FAKE_UID=0
  export QH_OS_RELEASE="$T/os-release" STUB_LINGER=no
  unset STUB_SSHD_BAD SUDO_USER; : > "$STUB_LOG"
  mkdir -p "$QH_ETC/ssh/sshd_config.d" "$QH_HOME_ROOT/root" "$QH_RUN/user"
  printf 'ID=debian\nVERSION_ID="13"\n' > "$QH_OS_RELEASE"
  printf 'root:x:0:0:root:%s/root:/bin/bash\n' "$QH_HOME_ROOT" > "$QH_ETC/passwd"
  printf 'root:x:0:\nsudo:x:27:\n' > "$QH_ETC/group"
  printf 'someone:100000:65536\n' > "$QH_ETC/subuid"; cp "$QH_ETC/subuid" "$QH_ETC/subgid"
  printf 'Include /etc/ssh/sshd_config.d/*.conf\n' > "$QH_ETC/ssh/sshd_config"
  # useradd's uid is predictable (2000 + lines in passwd): pre-make the runtime dirs linger would start.
  for u in 2001 2002 2003; do mkdir -p "$QH_RUN/user/$u"; done
}
root_key() { mkdir -p "$QH_HOME_ROOT/root/.ssh"; echo "ssh-ed25519 AAAAtest root@laptop" > "$QH_HOME_ROOT/root/.ssh/authorized_keys"; }
run() { (PATH="$VSTUBS:$STUBS:$PATH" bash "$ROOT/core/vps-prep.sh" "$@" >"$T/out" 2>"$T/err" </dev/null); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; echo "--- out"; cat "$T/out"; echo "--- err"; cat "$T/err"; echo "--- log"; cat "$STUB_LOG"; fails=$((fails+1)); fi; }
SNIP() { echo "$QH_ETC/ssh/sshd_config.d/10-quadlethub.conf"; }
MARK() { echo "$QH_ETC/quadlethub/vps-prep.done"; }

test_refuses_unsupported_os() { new_case; printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "$QH_OS_RELEASE"; rc=$(run)
  ok os '[ "$rc" = 2 ] && grep -q "Debian 13 or Ubuntu 26.04" "$T/err" && [ ! -s "$STUB_LOG" ]'
  new_case; printf 'ID=ubuntu\nVERSION_ID="26.04"\n' > "$QH_OS_RELEASE"; rc=$(run)
  ok os-ubuntu-ok '[ "$rc" = 0 ]'; }

test_refuses_non_root() { new_case; export QH_FAKE_UID=1000; rc=$(run)
  ok root '[ "$rc" = 2 ] && grep -q "sudo" "$T/err" && [ ! -s "$STUB_LOG" ]'; }

test_creates_service_user() { new_case; rc=$(run)
  ok user '[ "$rc" = 0 ] && grep -q "^useradd .*quadlethub$" "$STUB_LOG" && grep -q "^quadlethub:" "$QH_ETC/passwd"'
  ok locked 'grep -q "^passwd -l quadlethub$" "$STUB_LOG"'
  ok not-sudo '! grep -q "^useradd .*-G" "$STUB_LOG" && ! grep -q "^sudo:.*quadlethub" "$QH_ETC/group"'
  ok linger 'grep -q "^loginctl enable-linger quadlethub$" "$STUB_LOG"'
  ok marker 'grep -qx "user=quadlethub" "$(MARK)" && grep -qx "uid=2001" "$(MARK)"'; }

test_refuses_privileged_service_user() { new_case
  echo "quadlethub:x:2001:2001::$QH_HOME_ROOT/quadlethub:/bin/bash" >> "$QH_ETC/passwd"
  sed -i 's/^sudo:x:27:$/sudo:x:27:quadlethub/' "$QH_ETC/group"; rc=$(run)
  ok privileged '[ "$rc" = 2 ] && grep -q "privileged group" "$T/err" && [ ! -e "$(MARK)" ]'; }

test_adds_subid_ranges_when_missing() { new_case; rc=$(run)
  # someone owns 100000-165535, so ours starts right after it.
  ok subuid '[ "$rc" = 0 ] && grep -q "usermod --add-subuids 165536-231071 --add-subgids 165536-231071 quadlethub" "$STUB_LOG"'
  : > "$STUB_LOG"; rc=$(run); ok subuid-once '[ "$rc" = 0 ] && ! grep -q "^usermod" "$STUB_LOG"'; }

test_no_lockout_without_keys() { new_case; rc=$(run)
  ok no-snippet '[ "$rc" = 0 ] && [ ! -e "$(SNIP)" ] && ! grep -q "^systemctl reload" "$STUB_LOG"'
  ok says-why 'grep -q "kept password login" "$T/out"'; }

test_admin_gets_root_keys() { new_case; root_key; rc=$(run --admin alice)
  local k="$QH_HOME_ROOT/alice/.ssh/authorized_keys"
  ok admin '[ "$rc" = 0 ] && grep -q "^useradd .*-G sudo .*alice$" "$STUB_LOG" && grep -q "^sudo:.*alice" "$QH_ETC/group"'
  ok admin-keys 'cmp -s "$k" "$QH_HOME_ROOT/root/.ssh/authorized_keys" && [ "$(stat -c %a "$k")" = 600 ] && [ "$(stat -c %a "${k%/*}")" = 700 ] && grep -q "^chown -R alice:alice $QH_HOME_ROOT/alice/.ssh$" "$STUB_LOG"'
  ok admin-password 'grep -q "^passwd alice$" "$STUB_LOG"'
  ok snippet 'grep -qx "PermitRootLogin prohibit-password" "$(SNIP)" && grep -qx "PasswordAuthentication no" "$(SNIP)" && grep -qx "KbdInteractiveAuthentication no" "$(SNIP)"'
  ok checked-then-reload '[ "$(grep -n "^sshd -t" "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n "^systemctl reload ssh" "$STUB_LOG" | cut -d: -f1)" ]'; }

test_admin_without_root_keys_keeps_passwords() { new_case; rc=$(run --admin alice)
  ok admin-nokey '[ "$rc" = 0 ] && grep -q "^quadlethub:" "$QH_ETC/passwd" && grep -q "^alice:" "$QH_ETC/passwd" && [ ! -e "$(SNIP)" ] && grep -q "kept password login" "$T/out"'; }

test_sudo_user_with_key_hardens() { new_case
  echo "bob:x:1000:1000::$QH_HOME_ROOT/bob:/bin/bash" >> "$QH_ETC/passwd"; sed -i 's/^sudo:x:27:$/sudo:x:27:bob/' "$QH_ETC/group"
  mkdir -p "$QH_HOME_ROOT/bob/.ssh"; echo "ssh-ed25519 AAAAbob" > "$QH_HOME_ROOT/bob/.ssh/authorized_keys"
  export SUDO_USER=bob; rc=$(run)
  ok sudo-user '[ "$rc" = 0 ] && [ -e "$(SNIP)" ] && ! grep -q "useradd .*bob" "$STUB_LOG"'; }

test_sshd_invalid_rolls_back() { new_case; root_key; export STUB_SSHD_BAD=1; rc=$(run --admin alice)
  ok rollback '[ "$rc" = 1 ] && [ ! -e "$(SNIP)" ] && ! grep -q "^systemctl reload" "$STUB_LOG" && grep -q "sshd" "$T/err"'; }

test_no_include_skips_ssh() { new_case; root_key; : > "$QH_ETC/ssh/sshd_config"; rc=$(run --admin alice)
  ok no-include '[ "$rc" = 0 ] && [ ! -e "$(SNIP)" ] && grep -q "sshd_config.d" "$T/out"'; }

test_dry_run_changes_nothing() { new_case; root_key; cp -r "$QH_ETC" "$T/etc-before"; rc=$(run --admin alice --dry-run)
  ok dry '[ "$rc" = 0 ] && [ ! -s "$STUB_LOG" ] && diff -r "$T/etc-before" "$QH_ETC" >/dev/null && [ ! -e "$QH_HOME_ROOT/alice" ]'
  ok dry-plan 'grep -q "would: create user quadlethub" "$T/out" && grep -q "would: create admin alice" "$T/out"'; }

test_rerun_is_noop() { new_case; root_key; run --admin alice >/dev/null; : > "$STUB_LOG"; export STUB_LINGER=yes; rc=$(run --admin alice)
  ok rerun '[ "$rc" = 0 ] && ! grep -qE "^(useradd|usermod|passwd|chown|systemctl reload)" "$STUB_LOG" && grep -q "nothing to change" "$T/out"'; }

test_unknown_option() { new_case; rc=$(run --bogus)
  ok unknown '[ "$rc" = 2 ] && grep -q "unknown option --bogus" "$T/err"'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do $t; done
echo "vps-prep.sh tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
