#!/usr/bin/env bash
# check.sh against fake podman/systemctl/loginctl and fake /proc files. Run: bash tests/setup/test_check.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STUBS="$ROOT/tests/setup/stubs"
fails=0; passed=0

new_case() {
  T=$(mktemp -d); export STUB_DIR="$T" STUB_LOG="$T/log"; : > "$STUB_LOG"
  unset STUB_PODMAN_VERSION STUB_LINGER STUB_NO_USER_SYSTEMD
  printf 'processor\t: 0\nflags\t\t: fpu sse sse2 avx avx2\n' > "$T/cpuinfo"
  printf 'MemTotal:        8048576 kB\n' > "$T/meminfo"
  printf 'NAME="Fedora Linux"\nPRETTY_NAME="Fedora Linux 45"\n' > "$T/os-release"
  export QH_CPUINFO="$T/cpuinfo" QH_MEMINFO="$T/meminfo" QH_OS_RELEASE="$T/os-release"
}
run() { (PATH="$STUBS:$PATH" bash "$ROOT/core/check.sh" >"$T/out" 2>&1); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; cat "$T/out"; fails=$((fails+1)); fi; }

test_ready() { new_case; rc=$(run)
  ok ready '[ "$rc" = 0 ] && tail -1 "$T/out" | grep -qx READY'
  ok facts 'grep -q "Arch: $(uname -m)" "$T/out" && grep -q "AVX: yes" "$T/out" && grep -q "RAM: 7.7 GB" "$T/out" && grep -q "Podman: 5.4.0 (ok)" "$T/out" && grep -q "Linger: on" "$T/out" && grep -q "Distro: Fedora Linux 45" "$T/out" && grep -q "systemd user session: ok" "$T/out"'; }
test_no_avx() { new_case; printf 'flags\t\t: fpu sse sse2 sse4_2\n' > "$T/cpuinfo"; rc=$(run)
  ok noavx '[ "$rc" = 0 ] && grep -q "AVX: no" "$T/out" && tail -1 "$T/out" | grep -qx READY'; }
test_old_podman() { new_case; export STUB_PODMAN_VERSION=4.9.3; rc=$(run)
  ok oldpodman '[ "$rc" = 1 ] && grep -q "NOT READY: .*Podman 5" "$T/out" && grep -q "docs/install-podman" "$T/out"'; }
test_no_podman() { new_case; export QH_PODMAN=qh-no-such-podman; rc=$(run); unset QH_PODMAN
  ok nopodman '[ "$rc" = 1 ] && grep -q "Podman: not installed" "$T/out" && grep -q "NOT READY" "$T/out"'; }
test_no_user_systemd() { new_case; export STUB_NO_USER_SYSTEMD=1; rc=$(run)
  ok nousersd '[ "$rc" = 1 ] && grep -q "systemd user session: missing" "$T/out" && grep -q "docs/rootless-basics" "$T/out"'; }
test_refuses_root() { new_case; export QH_FAKE_UID=0; rc=$(run); unset QH_FAKE_UID
  ok root '[ "$rc" = 1 ] && grep -q "NOT READY: you are root" "$T/out"'; }
test_linger_off_is_a_note() { new_case; export STUB_LINGER=no; rc=$(run)
  ok lingeroff '[ "$rc" = 0 ] && grep -q "Linger: off" "$T/out" && grep -q "sudo loginctl enable-linger" "$T/out"'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do "$t"; done
echo "check.sh tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
