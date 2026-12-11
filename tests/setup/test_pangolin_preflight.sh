#!/usr/bin/env bash
# Pangolin's first-run check (catalog/pangolin/first-run.sh.tmpl) against a fake Cloudflare, DNS and podman.
# Run: bash tests/setup/test_pangolin_preflight.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STUBS="$ROOT/tests/setup/stubs-preflight"
fails=0; passed=0

new_case() {   # $1 = extra JSON values
  T=$(mktemp -d); export STUB_LOG="$T/log"; : > "$STUB_LOG"
  unset STUB_CF STUB_RESOLVES STUB_MY_IP QH_SKIP_PREFLIGHT; export STUB_RESOLVES=203.0.113.10
  echo "{\"tz\":\"UTC\",\"mem\":\"1g\",\"domain\":\"vps.example.com\"${1:+,$1}}" > "$T/values.json"
  node "$ROOT/tools/render-cli.mjs" --app pangolin --values "$T/values.json" --out "$T/pkg" >/dev/null || exit 1
  F="$T/pkg/pangolin/config/first-run.sh"
}
run() { (PATH="$STUBS:$PATH" QH_APP=pangolin bash "$F" >"$T/out" 2>"$T/err"); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; echo "--- out"; cat "$T/out"; echo "--- err"; cat "$T/err"; echo "--- log"; cat "$STUB_LOG"; fails=$((fails+1)); fi; }

test_all_good() { new_case; rc=$(run)
  ok good '[ "$rc" = 0 ] && grep -q "tokens/verify" "$STUB_LOG" && grep -q "pangolin.vps.example.com" "$T/out"'
  ok token-not-in-argv '! grep -q "^curl .*cf-test-token" "$STUB_LOG" && grep -q "^curl-config .*Bearer cf-test-token" "$STUB_LOG"'; }
test_bad_token() { new_case; export STUB_CF=bad; rc=$(run)
  ok bad-token '[ "$rc" = 1 ] && grep -q "Invalid API Token" "$T/err" && grep -q "podman secret rm pangolin_cloudflare_token" "$T/err"'; }
test_cloudflare_down() { new_case; export STUB_CF=down; rc=$(run)
  ok cf-down '[ "$rc" = 1 ] && grep -qi "could not reach Cloudflare" "$T/err" && grep -q "QH_SKIP_PREFLIGHT=1" "$T/err"'; }
test_name_missing() { new_case; export STUB_RESOLVES=""; rc=$(run)
  ok no-dns '[ "$rc" = 1 ] && grep -q "pangolin.vps.example.com does not resolve" "$T/err" && grep -q "\*.vps.example.com" "$T/err"'; }
test_other_address_warns() { new_case; export STUB_RESOLVES=198.51.100.7; rc=$(run)
  ok other-ip '[ "$rc" = 0 ] && grep -q "198.51.100.7" "$T/out" && grep -qi "NAT" "$T/out"'; }
test_duckdns_no_token_call() { new_case '"domain":"myhome"'; rc=$(run)
  ok duck '[ "$rc" = 0 ] && ! grep -q "cloudflare" "$STUB_LOG" && grep -q "pangolin.myhome.duckdns.org" "$T/out"'; }
test_acme_off_does_nothing() { new_case '"acme":false'; rc=$(run)
  ok acme-off '[ "$rc" = 0 ] && [ ! -s "$STUB_LOG" ]'; }
test_skip() { new_case; export STUB_CF=bad QH_SKIP_PREFLIGHT=1; rc=$(run)
  ok skip '[ "$rc" = 0 ] && [ ! -s "$STUB_LOG" ] && grep -qi "skipped" "$T/out"'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do $t; done
echo "pangolin preflight tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
