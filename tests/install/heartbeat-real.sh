#!/usr/bin/env bash
# The heartbeat entry installed for real, against a fake Uptime Kuma (a local HTTP listener that records
# requests). Needs user systemd + python3. Run: bash tests/install/heartbeat-real.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d); port=$((20000 + RANDOM % 20000))
cleanup() { [ -n "${kuma:-}" ] && kill "$kuma" 2>/dev/null; (cd "$work/heartbeat" 2>/dev/null && QH_NONINTERACTIVE=1 ./setup.sh --uninstall --purge --yes >/dev/null 2>&1); rm -rf "$work"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; journalctl --user -u qh-heartbeat-disk -n 20 --no-pager >&2; exit 1; }

python3 -I -c '
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        open(sys.argv[2], "a").write(self.path + "\n"); self.send_response(200); self.end_headers(); self.wfile.write(b"{\"ok\":true}")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' "$port" "$work/pings" & kuma=$!
sleep 1

echo '{"tz":"UTC","mem":"64m","mount":"/","max_percent":"99"}' > "$work/v.json"
node "$root/tools/render-cli.mjs" --app heartbeat --values "$work/v.json" --out "$work" >/dev/null || fail render
(cd "$work/heartbeat" && QH_SECRET_heartbeat_url="http://127.0.0.1:$port/api/push/TOKEN?status=up" QH_NONINTERACTIVE=1 ./setup.sh --yes) > "$work/install.txt" 2>&1 || { cat "$work/install.txt"; fail "install"; }
grep -q TOKEN "$work/install.txt" && fail "install printed the push URL"
[ "$(grep -c '^/api/push/TOKEN' "$work/pings" 2>/dev/null)" -ge 1 ] || fail "no ping at install"
echo "OK: install pinged fake Kuma"
systemctl --user is-active --quiet qh-heartbeat-disk.timer || fail "timer not active"
before=$(wc -l < "$work/pings")
systemctl --user start qh-heartbeat-disk.service || fail "job failed"
[ "$(wc -l < "$work/pings")" -gt "$before" ] || fail "the timer's job did not ping"
journalctl --user -u qh-heartbeat-disk -n 20 --no-pager | grep -q TOKEN && fail "the journal shows the push URL"
echo "OK: timer job pinged; URL never printed"
echo "PASS: heartbeat (real)"
