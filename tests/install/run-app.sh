#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091  # quadlethub.env is rendered at run time
# Real install test: render one app, install it with setup.sh, probe it, always uninstall.
# Usage: tests/install/run-app.sh <id> plain|traefik|pangolin
# Values come from tests/install/values/<id>.json. In traefik mode the Traefik entry is
# installed first (values/traefik.json, --no-acme) and the app is reached through it. In pangolin mode
# the Newt entry is installed first (values/newt.json; no Pangolin answers, Newt keeps retrying) and the
# app is checked from inside Newt, over the app's own network, as setup.sh does.
set -uo pipefail

id=${1:?usage: run-app.sh <id> plain|traefik|pangolin}
mode=${2:?usage: run-app.sh <id> plain|traefik|pangolin}
case $mode in plain|traefik|pangolin) ;; *) echo "mode must be plain, traefik or pangolin" >&2; exit 2 ;; esac

root=$(cd "$(dirname "$0")/../.." && pwd)
values=$root/tests/install/values

# CI preamble: GitHub runners have no lingering user session, so user systemd is not up.
if [ "${CI:-}" = true ]; then
  sudo loginctl enable-linger "$USER"
  XDG_RUNTIME_DIR=/run/user/$(id -u); export XDG_RUNTIME_DIR
  for _ in $(seq 1 30); do systemctl --user status >/dev/null 2>&1 && break; sleep 1; done
  systemctl --user status >/dev/null || { echo "user systemd not reachable" >&2; exit 1; }
fi

work=$(mktemp -d)
installed=()

# Folder fields (*_path) point at the user's own data. Tests use throwaway folders under /tmp/qh-*,
# created here with one sample file, so a read-only mount has something to read.
made_dirs=()
for p in $(node -e 'const d=process.argv[1];const v=require(d+"/"+process.argv[2]+".json");const all=[v,...(v.requires_apps??[]).map(a=>require(d+"/"+a+".json"))];for(const x of all)for(const[k,p]of Object.entries(x))if(k.endsWith("_path"))console.log(p)' "$values" "$id"); do
  case $p in /tmp/qh-*) ;; *) echo "test folder $p must be under /tmp/qh-" >&2; exit 2 ;; esac
  mkdir -p "$p" && echo "QuadletHub test file" > "$p/readme.txt" && made_dirs+=("$p")
done
# Some apps need a real data file to start (Kiwix: a ZIM). "test_files" in the values: [{path, url, sha256}],
# path inside one of those test folders; downloaded and checked here, never committed.
while IFS=$'\t' read -r path url sum; do
  [ -n "$path" ] || continue
  case $path in /tmp/qh-*) ;; *) echo "test file $path must be under /tmp/qh-" >&2; exit 2 ;; esac
  curl -fsSL --retry 3 -o "$path" "$url" || { echo "download failed: $url" >&2; exit 1; }
  echo "$sum  $path" | sha256sum -c --quiet - || { echo "checksum mismatch: $url" >&2; exit 1; }
done < <(node -e 'for(const f of require(process.argv[1]).test_files??[])console.log([f.path,f.url,f.sha256].join("\t"))' "$values/$id.json")

render() { # <app-id> [extra render-cli flags...]
  local app=$1; shift
  node "$root/tools/render-cli.mjs" --app "$app" --values "$values/$app.json" --out "$work" "$@" >/dev/null
  # "test_env" in the values: settings for THIS TEST only, added to the rendered main unit (slskd: never
  # log in to the real Soulseek network with the dummy test account). Users never get them.
  local svc unit
  svc=$(sed -n "s/^QH_SERVICE=//p" "$work/$app/quadlethub.env" | tr -d "'")
  unit="$work/$app/units/$svc.container"
  while IFS= read -r kv; do
    [ -n "$kv" ] || continue
    [ -f "$unit" ] || fail "test_env: no $svc.container in $app"
    sed -i "/^\[Container\]/a Environment=$kv" "$unit"
  done < <(node -e 'for(const[k,v]of Object.entries(require(process.argv[1]).test_env??{}))console.log(k+"="+v)' "$values/$app.json")
}

# "test_fake_urls" in the values: secrets that are a URL this machine must reach (the heartbeat's Kuma
# push URL; its check pings it). They point at a local listener that answers 200 and records each request.
fake=""
fake_url() { # -> URL of the local listener, started on first use
  if [ -z "$fake" ]; then
    fake_port=$((20000 + RANDOM % 20000)); : > "$work/fake-hits"
    python3 -I -c '
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        open(sys.argv[2], "a").write(self.path + "\n"); self.send_response(200); self.end_headers(); self.wfile.write(b"{\"ok\":true}")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' "$fake_port" "$work/fake-hits" & fake=$!
    for _ in $(seq 1 20); do curl -fs -o /dev/null "http://127.0.0.1:$fake_port/ready" && break; sleep 0.25; done
  fi
  echo "http://127.0.0.1:$fake_port/api/push/qh-test?status=up"
}

install() { # <app-id>
  # Secrets the user would type (e.g. the DuckDNS token) get a dummy value: tests run with ACME off.
  # "test_secrets" in the values copies one from an app installed first (the backup entry: the restic
  # server's password).
  local s from fakes
  fakes=" $(node -e 'console.log((require(process.argv[1]).test_fake_urls??[]).join(" "))' "$values/$1.json") "
  for s in $fakes; do fake_url >/dev/null; done # start it here: a $( ) subshell would lose its pid
  (cd "$work/$1" && . ./quadlethub.env &&
    for s in $QH_SECRETS_ASK; do
      from=$(node -e 'console.log((require(process.argv[1]).test_secrets??{})[process.argv[2]]??"")' "$values/$1.json" "$s")
      if [[ $fakes == *" $s "* ]]; then export "QH_SECRET_${s//-/_}=$(fake_url)"
      elif [ -n "$from" ]; then export "QH_SECRET_${s//-/_}=$(podman secret inspect --showsecret --format '{{.SecretData}}' "$from")"
      else export "QH_SECRET_${s//-/_}=qh-test-dummy"; fi
    done &&
    # A VPS entry installs only after vps-prep.sh (root). Its marker, for this user, in a test-only /etc.
    if [ "${QH_VPS:-0}" = 1 ]; then
      export QH_ETC="$work/etc"; mkdir -p "$QH_ETC/quadlethub"
      printf 'user=%s\nuid=%s\n' "$(id -un)" "$(id -u)" > "$QH_ETC/quadlethub/vps-prep.done"
    fi &&
    QH_NONINTERACTIVE=1 ./setup.sh --yes)
}

containers() { # <app-id> -> container names from its units
  grep -h '^ContainerName=' "$work/$1"/units/*.container 2>/dev/null | cut -d= -f2
}

objects() { # <app-id> -> "kind name" lines for everything the install may create
  local f n
  for f in "$work/$1"/units/*.container; do [ -e "$f" ] && echo "container $(grep -m1 '^ContainerName=' "$f" | cut -d= -f2)"; done
  for f in "$work/$1"/units/*.volume "$work/$1"/units/*.network; do
    [ -e "$f" ] || continue
    n=$(grep -m1 -E '^(VolumeName|NetworkName)=' "$f" | cut -d= -f2)
    echo "${f##*.} ${n:-systemd-$(basename "${f%.*}")}"
  done
  (. "$work/$1/quadlethub.env"; for x in $QH_SECRETS_GEN; do echo "secret ${x%%:*}"; done; for x in $QH_SECRETS_ASK; do echo "secret $x"; done)
}

diagnose() { # <app-id>
  local svc
  svc=$(. "$work/$1/quadlethub.env" && echo "$QH_SERVICE")
  echo "::group::journal $svc"; journalctl --user -u "$svc" -n 200 --no-pager; echo "::endgroup::"
  for c in $(containers "$1"); do
    echo "::group::podman logs $c"; podman logs --tail 200 "$c" 2>&1; echo "::endgroup::"
  done
}

cleanup() {
  local i
  for ((i=${#installed[@]}-1; i>=0; i--)); do
    (cd "$work/${installed[i]}" && QH_NONINTERACTIVE=1 ./setup.sh --uninstall --purge --yes) || true
  done
  [ -n "$fake" ] && kill "$fake" 2>/dev/null
  rm -rf "$work" "${made_dirs[@]}"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; diagnose "$id"; exit 1; }

if [ "$mode" = traefik ]; then
  render traefik --no-acme || fail "render traefik"
  install traefik || { diagnose traefik; fail "traefik install exited $?"; }
  installed+=(traefik)
  render "$id" --traefik --no-acme || fail "render $id"
elif [ "$mode" = pangolin ]; then
  render newt || fail "render newt"
  install newt || { diagnose newt; fail "newt install exited $?"; }
  installed+=(newt)
  render "$id" --pangolin || fail "render $id"
else
  render "$id" || fail "render $id"
fi

# "requires_apps" in the values: apps this one needs installed first (the backup entry: a restic server).
for dep in $(node -e 'for(const a of require(process.argv[1]).requires_apps??[])console.log(a)' "$values/$id.json"); do
  render "$dep" || fail "render $dep"
  install "$dep" || { diagnose "$dep"; fail "$dep install exited $?"; }
  installed+=("$dep")
done

install "$id"; rc=$?
installed+=("$id")
[ "$rc" -eq 0 ] || fail "setup.sh exited $rc"

# Probe apps that publish HTTP. setup.sh already waited for health; this is the independent check.
. "$work/$id/quadlethub.env"
if [ "${QH_PANGOLIN:-0}" = 1 ]; then
  url=$QH_MONITOR
  if podman exec newt wget -q -O "-" -T 10 "$url" > "$work/body" 2>/dev/null; then code=200; else code=000; fi
elif [ "$QH_TRAEFIK" = 1 ] && [ -n "$QH_HOSTNAME" ]; then
  url="https://$QH_HOSTNAME:$QH_HTTPS_PORT$QH_HEALTH_PATH"
  code=$(curl -sk -o "$work/body" -w '%{http_code}' --max-time 10 --resolve "$QH_HOSTNAME:$QH_HTTPS_PORT:127.0.0.1" "$url" || true)
elif [ -n "$QH_PORT" ]; then
  url="http://127.0.0.1:$QH_PORT$QH_HEALTH_PATH"
  code=$(curl -s -o "$work/body" -w '%{http_code}' --max-time 10 "$url" || true)
elif [ -n "$(node -e 'console.log((require(process.argv[1]).test_probe??{}).host??"")' "$values/$id.json")" ]; then
  # "test_probe" in the values: {host, port, path, expect} for an entry with no port of its own (Pangolin:
  # its dashboard API through the pod's Traefik, self-signed while ACME is off).
  read -r ph pp ppath QH_HEALTH_EXPECT < <(node -e 'const p=require(process.argv[1]).test_probe;console.log([p.host,p.port,p.path,p.expect??""].join(" "))' "$values/$id.json")
  url="https://$ph:$pp$ppath"
  code=$(curl -sk -o "$work/body" -w '%{http_code}' --max-time 10 --resolve "$ph:$pp:127.0.0.1" "$url" || true)
else
  url="" code=""
fi
if [ -n "$url" ]; then
  [ "$code" != 000 ] && [ "$code" -lt 500 ] || fail "$url answered '$code'"
  if [ -n "${QH_HEALTH_EXPECT:-}" ]; then grep -qF -- "$QH_HEALTH_EXPECT" "$work/body" || fail "$url did not say '$QH_HEALTH_EXPECT'"; fi
  echo "OK: $url -> $code"
fi

# A fake URL handed out must have been used (the heartbeat's check pinged it).
if [ -n "$fake" ]; then grep -q '^/api/push/qh-test' "$work/fake-hits" || fail "nothing reached the fake URL"; echo "OK: fake URL got $(grep -c "^/api/push/qh-test" "$work/fake-hits") ping(s)"; fi

# Uninstall now (not only in the trap) so leftovers can be asserted.
expect_gone=$(for a in "${installed[@]}"; do objects "$a"; done)
cleanup
trap - EXIT
present=$( { podman ps -a --format 'container {{.Names}}'
             podman volume ls --format 'volume {{.Name}}'
             podman network ls --format 'network {{.Name}}'
             podman secret ls --format 'secret {{.Name}}'; } | sort -u)
left=$(comm -12 <(echo "$expect_gone" | sort -u) <(echo "$present"))
[ -z "$left" ] || { echo "FAIL: left behind after --purge:" >&2; echo "$left" >&2; exit 1; }
echo "PASS: $id ($mode)"
