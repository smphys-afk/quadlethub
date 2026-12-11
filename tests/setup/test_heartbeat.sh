#!/usr/bin/env bash
# catalog/heartbeat's heartbeat.sh with podman (secret), curl, df and mountpoint faked.
# Adapted from a production homelab's tested disk heartbeat. Run: bash tests/setup/test_heartbeat.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
fails=0; passed=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/podman" <<'SH'
#!/bin/bash
case "$1 $2" in
  "secret exists") [ -s "$T/url" ] ;;
  "secret inspect") cat "$T/url" ;;
esac
SH
# argv goes to log (other users can read it in ps); a config read from stdin (-K-) goes to cfg.
cat > "$T/bin/curl" <<'SH'
#!/bin/bash
echo "curl $*" >> "$T/log"; [[ " $* " == *" -K- "* ]] && cat >> "$T/cfg"; exit "${FAKE_CURL_EXIT:-0}"
SH
printf '#!/bin/bash\nprintf "Use%%%%\\n %%s%%%%\\n" "${FAKE_DF_PCT:-50}"\n' > "$T/bin/df"
printf '#!/bin/bash\n[ -e "$T/mounted" ]\n' > "$T/bin/mountpoint"
chmod +x "$T"/bin/*; export T
echo '{"tz":"UTC","mem":"64m","mount":"/srv/data","max_percent":"90"}' > "$T/v.json"
node "$ROOT/tools/render-cli.mjs" --app heartbeat --values "$T/v.json" --out "$T/pkg" >/dev/null || exit 1
H="$T/pkg/heartbeat/config/heartbeat.sh"
run() { : > "$T/log"; : > "$T/cfg"; (PATH="$T/bin:$PATH" bash "$H" >"$T/out" 2>"$T/err"); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; cat "$T/out" "$T/err" "$T/log"; fails=$((fails+1)); fi; }

echo 'https://kuma.lan/api/push/SECRETTOKEN?status=up' > "$T/url"; touch "$T/mounted"
rc=$(FAKE_DF_PCT=60 run)
ok under-limit-pings '[ "$rc" = 0 ] && [ "$(wc -l < "$T/log")" = 1 ] && grep -q -- "--max-time 10" "$T/log"'
ok url-not-in-argv '! grep -q SECRETTOKEN "$T/log" && grep -qx "url = \"https://kuma.lan/api/push/SECRETTOKEN?status=up\"" "$T/cfg"'   # core review #6
ok url-never-printed '! grep -q SECRETTOKEN "$T/out" "$T/err"'
rc=$(FAKE_DF_PCT=90 run)
ok at-limit-silent '[ "$rc" = 0 ] && [ ! -s "$T/log" ]'
rc=$(FAKE_DF_PCT=97 run)
ok over-limit-silent '[ "$rc" = 0 ] && [ ! -s "$T/log" ]'
rm "$T/mounted"; rc=$(FAKE_DF_PCT=10 run)
ok unmounted-silent '[ "$rc" = 0 ] && [ ! -s "$T/log" ]'
touch "$T/mounted"; rc=$(FAKE_CURL_EXIT=22 FAKE_DF_PCT=10 run)
ok failed-ping-exits-0 '[ "$rc" = 0 ] && grep -q "ping to Kuma failed" "$T/err" && ! grep -q SECRETTOKEN "$T/err"'
: > "$T/url"; rc=$(FAKE_DF_PCT=10 run)
ok no-url-exits-0 '[ "$rc" = 0 ] && [ ! -s "$T/log" ] && grep -q "no push URL" "$T/err"'

# core review #3: setup.sh's check (check.sh -> heartbeat.sh --check) must fail, with the reason, when
# nothing would reach Kuma; the timer run stays quiet (exit 0).
C="$T/pkg/heartbeat/config/check.sh"
check() { : > "$T/log"; : > "$T/cfg"; (PATH="$T/bin:$PATH" bash "$C" >"$T/out" 2>"$T/err"); echo $?; }
echo 'https://kuma.lan/api/push/SECRETTOKEN?status=up' > "$T/url"; touch "$T/mounted"
rc=$(FAKE_DF_PCT=10 check)
ok check-ok '[ "$rc" = 0 ] && [ "$(wc -l < "$T/log")" = 1 ]'
rc=$(FAKE_CURL_EXIT=22 FAKE_DF_PCT=10 check)
ok check-ping-fails '[ "$rc" != 0 ] && grep -q "ping to Kuma failed" "$T/err" && ! grep -q SECRETTOKEN "$T/out" "$T/err"'
rc=$(FAKE_DF_PCT=95 check)
ok check-over-limit '[ "$rc" != 0 ] && grep -q "95% full" "$T/err"'
rm "$T/mounted"; rc=$(FAKE_DF_PCT=10 check)
ok check-unmounted '[ "$rc" != 0 ] && grep -q "/srv/data is not mounted" "$T/err"'
touch "$T/mounted"; : > "$T/url"; rc=$(FAKE_DF_PCT=10 check)
ok check-no-url '[ "$rc" != 0 ] && grep -q "no push URL" "$T/err"'

echo "heartbeat.sh tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
