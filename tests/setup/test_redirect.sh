#!/usr/bin/env bash
# redirect.sh against fake nft/systemctl and a fake /etc and home. Run: bash tests/setup/test_redirect.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STUBS="$ROOT/tests/setup/stubs"
fails=0; passed=0

new_case() {   # a user who installed Traefik (ports $1/$2, default 8000/8443); optional AdGuard
  T=$(mktemp -d); export STUB_LOG="$T/log" QH_ETC="$T/etc" QH_HOME="$T/home" QH_SYSNET="$T/sysnet" QH_FAKE_UID=0
  unset STUB_NFT_CHECK_FAIL; : > "$STUB_LOG"; mkdir -p "$QH_ETC/systemd/system" "$QH_SYSNET/eth9"
  local u="$QH_HOME/.config/containers/systemd"
  mkdir -p "$u/traefik"
  printf '[Container]\nPublishPort=%s:8000\nPublishPort=%s:8443\n' "${1:-8000}" "${2:-8443}" > "$u/traefik/traefik.container"
}
add_adguard() { mkdir -p "$QH_HOME/.config/containers/systemd/adguard-home"
  printf '[Container]\nPublishPort=3003:3000\nPublishPort=1053:1053/udp\nPublishPort=1053:1053/tcp\n' > "$QH_HOME/.config/containers/systemd/adguard-home/adguard-home.container"; }
run() { (PATH="$STUBS:$PATH" bash "$ROOT/core/redirect.sh" "$@" >"$T/out" 2>"$T/err"); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; echo "--- out"; cat "$T/out"; echo "--- err"; cat "$T/err"; fails=$((fails+1)); fi; }
R() { echo "$QH_ETC/quadlethub/redirect.nft"; }
UNIT() { echo "$QH_ETC/systemd/system/quadlethub-redirect.service"; }

test_needs_root() { new_case; export QH_FAKE_UID=1000; rc=$(run)
  ok root '[ "$rc" = 1 ] && grep -q "run it with sudo" "$T/err" && [ ! -e "$(UNIT)" ]'; }
test_needs_traefik() { new_case; rm -rf "$QH_HOME/.config/containers/systemd/traefik"; rc=$(run)
  ok no-traefik '[ "$rc" = 2 ] && grep -q "install the Traefik entry first" "$T/err" && [ ! -e "$(R)" ] && [ ! -e "$(UNIT)" ]'; }
test_default_ports() { new_case; rc=$(run)
  ok default '[ "$rc" = 0 ] && grep -q "tcp dport 80 redirect to :8000" "$(R)" && grep -q "tcp dport 443 redirect to :8443" "$(R)"'
  ok both-families 'grep -q "^table ip quadlethub {" "$(R)" && grep -q "^table ip6 quadlethub {" "$(R)"'
  ok unit 'grep -q "ExecStart=/usr/sbin/nft -f /etc/quadlethub/redirect.nft" "$(UNIT)" && grep -q "systemctl enable quadlethub-redirect.service" "$STUB_LOG" && grep -q "systemctl restart quadlethub-redirect.service" "$STUB_LOG"'
  ok checked-first '[ "$(grep -n "^nft -c -f" "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n "systemctl restart" "$STUB_LOG" | cut -d: -f1)" ]'
  ok no-dns '! grep -q "dport 53" "$(R)"'
  ok firewall-hint 'grep -q "8000,8443" "$T/out"'; }
test_custom_ports() { new_case 9000 9443; rc=$(run)
  ok custom '[ "$rc" = 0 ] && grep -q "dport 80 redirect to :9000" "$(R)" && grep -q "dport 443 redirect to :9443" "$(R)"'; }
test_dns() { new_case; add_adguard; rc=$(run --dns)
  ok dns '[ "$rc" = 0 ] && grep -q "meta l4proto { tcp, udp } th dport 53 redirect to :1053" "$(R)"'; }
test_dns_needs_adguard() { new_case; rc=$(run --dns)
  ok dns-no-adguard '[ "$rc" = 2 ] && grep -q "AdGuard Home is not installed" "$T/err" && [ ! -e "$(R)" ]'; }
test_dns_without_traefik() { new_case; rm -rf "$QH_HOME/.config/containers/systemd/traefik"; add_adguard; rc=$(run --dns)
  ok dns-only '[ "$rc" = 0 ] && grep -q "th dport 53 redirect to :1053" "$(R)" && ! grep -q "dport 443" "$(R)"'; }
test_iface() { new_case; rc=$(run --iface eth9)
  ok iface '[ "$rc" = 0 ] && grep -q "iifname \"eth9\" fib daddr type local tcp dport 443" "$(R)"'
  rc=$(run --iface nope0); ok iface-unknown '[ "$rc" = 2 ] && grep -q "no interface called nope0" "$T/err"'; }
test_check_fails_installs_nothing() { new_case; export STUB_NFT_CHECK_FAIL=1; rc=$(run)
  ok check-fail '[ "$rc" = 2 ] && [ ! -e "$(R)" ] && [ ! -e "$(UNIT)" ] && ! grep -q "systemctl" "$STUB_LOG"'; }
test_remove() { new_case; run >/dev/null; : > "$STUB_LOG"; rc=$(run --remove)
  ok remove '[ "$rc" = 0 ] && [ ! -e "$(R)" ] && [ ! -e "$(UNIT)" ] && grep -q "systemctl disable --now quadlethub-redirect.service" "$STUB_LOG"'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do $t; done
echo "redirect.sh tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
