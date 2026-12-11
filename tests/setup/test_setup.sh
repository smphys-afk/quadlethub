#!/usr/bin/env bash
# setup.sh against fake podman/systemctl/loginctl/ss/curl. Run: bash tests/setup/test_setup.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STUBS="$ROOT/tests/setup/stubs"
fails=0; passed=0

new_case() {   # $1 = extra JSON for values; sets PKG, HOME, STUB_* for one test
  T=$(mktemp -d); export HOME="$T/home" STUB_DIR="$T" STUB_LOG="$T/log"; mkdir -p "$HOME"; : > "$STUB_LOG"
  unset QH_ETC STUB_NEWT STUB_NEWT_ACTIVE STUB_EXEC_FAIL XDG_CONFIG_HOME STUB_PODMAN_VERSION STUB_TRAEFIK STUB_ACTIVE STUB_LINGER STUB_SS STUB_HTTP_CODE QH_FAKE_UID QH_NONINTERACTIVE
  unset STUB_START_FAIL STUB_PULL_FAILS STUB_QUADLET_FAIL QH_PULL_TRIES STUB_HTTP_BODY STUB_MISSING_UNIT STUB_TRAEFIK_NETS STUB_INSPECT_CHUNKED
  export QH_NONINTERACTIVE=1 QH_HEALTH_TIMEOUT=3 QH_FAKE_UID=1000 QH_QUADLET="$STUBS/quadlet" QH_PULL_TIMEOUT=5
  echo "{\"tz\":\"UTC\",\"port\":8999,\"mem\":\"64m\"${1:+,$1}}" > "$T/values.json"
  node "$ROOT/tools/render-cli.mjs" --app hello --values "$T/values.json" --out "$T/pkg" ${2:+"$2"} >/dev/null || exit 1
  PKG="$T/pkg/hello"
}
run() { (cd "$PKG" && PATH="$STUBS:$PATH" ./setup.sh "$@" >"$T/out" 2>"$T/err"); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; echo "--- out"; cat "$T/out"; echo "--- err"; cat "$T/err"; fails=$((fails+1)); fi; }
U="$HOME/.config/containers/systemd"

test_refuses_root() { new_case; export QH_FAKE_UID=0; rc=$(run)
  ok root '[ "$rc" = 2 ] && grep -q rootless "$T/err" && ! grep -q "secret create" "$STUB_LOG"'; }
test_refuses_old_podman() { new_case; export STUB_PODMAN_VERSION=4.9.3; rc=$(run)
  ok oldpodman '[ "$rc" = 2 ] && grep -q "Podman 5" "$T/err"'; }
test_port_busy() { new_case; export STUB_SS='LISTEN 0 4096 0.0.0.0:8999 0.0.0.0:* users:(("docker-proxy",pid=42,fd=4))'; rc=$(run)
  ok portbusy '[ "$rc" = 2 ] && grep -q 8999 "$T/err" && grep -q docker-proxy "$T/err" && ! grep -q "restart hello.service" "$STUB_LOG"'; }
test_fresh_install() { new_case; rc=$(run); U="$HOME/.config/containers/systemd"
  ok fresh '[ "$rc" = 0 ] && [ "$(grep -c "secret create hello_admin" "$STUB_LOG")" = 1 ] && grep -Eq "^hello_admin=[A-Za-z0-9]{48}$" "$STUB_DIR/secrets"'
  ok units '[ -f "$U/hello/hello.container" ] && [ -f "$U/hello/hello.network" ] && [ -f "$HOME/.config/quadlethub/apps/hello.env" ]'
  ok order 'grep -n "daemon-reload\|restart hello.service" "$STUB_LOG" | head -1 | grep -q daemon-reload && grep -q "restart hello.service" "$STUB_LOG"'
  ok url 'grep -q "http://192.0.2.10:8999" "$T/out"'
  ok nosecretleak '! grep -q "$(cut -d= -f2 "$STUB_DIR/secrets")" "$T/out" "$T/err" "$STUB_LOG"'; }
test_rerun_keeps_secrets() { new_case; run >/dev/null; : > "$STUB_LOG"; export STUB_ACTIVE=1 STUB_TRAEFIK_NETS="traefik hello"; rc=$(run --yes)
  ok rerun '[ "$rc" = 0 ] && ! grep -q "secret create" "$STUB_LOG"'; }
test_rerun_active_port_is_ours() { new_case; run >/dev/null; export STUB_ACTIVE=1 STUB_SS='LISTEN 0 4096 0.0.0.0:8999 0.0.0.0:* users:(("rootlessport",pid=7,fd=4))'; rc=$(run)
  ok ownport '[ "$rc" = 0 ]'; }
test_rerun_edited_unit_asks() { new_case; run >/dev/null; U="$HOME/.config/containers/systemd"; echo "# my edit" >> "$U/hello/hello.container"; export STUB_ACTIVE=1
  rc=$(run); ok declined '[ "$rc" = 3 ] && grep -q "my edit" "$U/hello/hello.container"'
  rc=$(run --yes); ok replaced '[ "$rc" = 0 ] && ! grep -q "my edit" "$U/hello/hello.container" && ls "$U/hello/" | grep -q "hello.container.bak-"'; }
test_linger_off_prints_command() { new_case; export STUB_LINGER=no; rc=$(run)
  ok linger '[ "$rc" = 0 ] && grep -q "sudo loginctl enable-linger" "$T/out"'; }
test_traefik_needs_entry() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; rc=$(run)
  ok needtraefik '[ "$rc" = 2 ] && grep -q "install the Traefik entry first" "$T/err"'; }
test_traefik_files() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1; rc=$(run); U="$HOME/.config/containers/systemd"
  ok traefikfiles '[ "$rc" = 0 ] && [ -f "$U/traefik.container.d/hello.conf" ] && [ -f "$HOME/.config/quadlethub/traefik/dynamic/hello.yml" ] && grep -q "restart traefik.service" "$STUB_LOG"'
  ok resolve 'grep -q -- "--resolve hi.myhome.duckdns.org:8443:127.0.0.1" "$STUB_LOG"'; }
test_next_hint() { new_case; sed -i "s|^QH_NEXT=.*|QH_NEXT='Open the setup page first'|" "$PKG/quadlethub.env"; rc=$(run)
  ok next-hint '[ "$rc" = 0 ] && grep -q "^==> Next: Open the setup page first$" "$T/out"'; }
test_no_next_hint() { new_case; rc=$(run); ok no-next-hint '[ "$rc" = 0 ] && ! grep -q "Next:" "$T/out"'; }

test_uninstall() { new_case; run >/dev/null; U="$HOME/.config/containers/systemd"; : > "$STUB_LOG"; rc=$(run --uninstall)
  ok uninstall '[ "$rc" = 0 ] && [ ! -e "$U/hello" ] && [ ! -e "$HOME/.config/quadlethub/apps/hello.env" ] && grep -q "stop hello.service" "$STUB_LOG" && grep -q daemon-reload "$STUB_LOG" && ! grep -q "secret rm" "$STUB_LOG" && ! grep -q "volume rm" "$STUB_LOG"'
  run >/dev/null; : > "$STUB_LOG"; rc=$(run --uninstall --purge)
  ok purge '[ "$rc" = 0 ] && grep -q "secret rm hello_admin" "$STUB_LOG" && grep -q "network rm -f hello" "$STUB_LOG"';
  # The generated network unit stays "active (exited)" unless stopped; a reinstall after
  # --purge would then skip recreating the network and fail ("network not found").
  ok uninstall-stops-network-unit 'grep -q "^systemctl --user stop.* hello-network.service" "$STUB_LOG"'
  # A unit that failed while stopping would stay listed as "failed" (not-found) after its file is gone.
  ok uninstall-resets-failed 'grep -q "^systemctl --user reset-failed hello.service" "$STUB_LOG" && grep -q "^systemctl --user reset-failed hello-network.service" "$STUB_LOG"'; }
test_pulls_images_first() { new_case; rc=$(run)
  ok pull '[ "$rc" = 0 ] && grep -q "^podman pull --quiet docker.io/traefik/whoami:" "$STUB_LOG"'
  ok pull-before-secrets '[ "$(grep -n "podman pull" "$STUB_LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n "secret create" "$STUB_LOG" | head -1 | cut -d: -f1)" ]'; }
test_pull_retries() { new_case; export STUB_PULL_FAILS=2; rc=$(run)
  ok pull-retry '[ "$rc" = 0 ] && [ "$(grep -c "^podman pull" "$STUB_LOG")" = 3 ] && grep -q "attempt 2 of 5" "$T/out"'; }
test_pull_gives_up_changes_nothing() { new_case; export STUB_PULL_FAILS=9 QH_PULL_TRIES=2; rc=$(run); U="$HOME/.config/containers/systemd"
  ok pull-fail '[ "$rc" = 2 ] && grep -q "could not download" "$T/err" && [ "$(grep -c "^podman pull" "$STUB_LOG")" = 2 ]'
  ok pull-fail-nothing '! grep -q "secret create" "$STUB_LOG" && [ ! -e "$U/hello" ] && ! grep -q daemon-reload "$STUB_LOG"'; }
test_preflight_checks_units() { new_case; rc=$(run)
  ok preflight '[ "$rc" = 0 ] && grep -q "^quadlet -user -dryrun units=.*hello.container.*hello.network" "$STUB_LOG"'
  ok preflight-before-install '[ "$(grep -n "^quadlet" "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n daemon-reload "$STUB_LOG" | head -1 | cut -d: -f1)" ]'; }
test_preflight_rejects_changes_nothing() { new_case; export STUB_QUADLET_FAIL=1; rc=$(run); U="$HOME/.config/containers/systemd"
  ok preflight-fail '[ "$rc" = 2 ] && grep -q "Quadlet rejects" "$T/err" && grep -q "unsupported key" "$T/err"'
  ok preflight-fail-nothing '! grep -q "secret create" "$STUB_LOG" && [ ! -e "$U/hello" ] && ! grep -q daemon-reload "$STUB_LOG"'; }
add_db() {   # a second container in the package (a database), optionally both in a pod
  sed 's/^ContainerName=hello$/ContainerName=hello-db/; /PublishPort/d; /traefik}}/d' "$PKG/units/hello.container" > "$PKG/units/hello-db.container"
  if [ "${1:-}" = pod ]; then
    printf '[Pod]\nPodName=hello\nNetwork=hello.network\n' > "$PKG/units/hello.pod"
    for c in hello hello-db; do sed -i 's/^Network=hello.network$/Pod=hello.pod/' "$PKG/units/$c.container"; done
  fi
}
test_restarts_every_container() { new_case; add_db; rc=$(run)
  ok multi '[ "$rc" = 0 ] && grep -Eq "^systemctl --user restart (hello-db.service hello.service|hello.service hello-db.service)$" "$STUB_LOG"'; }
test_pod_restarts_as_a_whole() { new_case; add_db pod; rc=$(run)
  ok pod-order 'grep -E "^systemctl --user (stop|restart|start) " "$STUB_LOG" | grep -v traefik > "$T/seq"; sed -n 1p "$T/seq" | grep -Eq "^systemctl --user stop .*hello.service" && sed -n 2p "$T/seq" | grep -qx "systemctl --user restart hello-pod.service" && sed -n 3p "$T/seq" | grep -Eq "^systemctl --user start .*hello-db.service"'
  ok pod-rc '[ "$rc" = 0 ]'; }
new_traefik_case() {   # the Traefik entry itself (acme off, token given by env)
  new_case; echo '{"tz":"UTC","mem":"128m","domain":"myhome"}' > "$T/values.json"
  node "$ROOT/tools/render-cli.mjs" --app traefik --values "$T/values.json" --out "$T/pkg" --no-acme >/dev/null || exit 1
  PKG="$T/pkg/traefik"; export QH_SECRET_traefik_duckdns_token=test-token STUB_ACTIVE=1  # health "active" asks systemctl
}
test_traefik_entry_install() { new_traefik_case; rc=$(run); Q="$HOME/.config/quadlethub/traefik"
  ok traefik-entry '[ "$rc" = 0 ] && [ -f "$Q/traefik.yml" ] && [ -d "$Q/dynamic" ] && grep -q "restart traefik.service" "$STUB_LOG"'
  ok traefik-token 'grep -q "secret create traefik_duckdns_token" "$STUB_LOG"'; }
test_traefik_uninstall_keeps_routes() { new_traefik_case; run >/dev/null; Q="$HOME/.config/quadlethub/traefik"
  echo "# route of another app" > "$Q/dynamic/other.yml"; rc=$(run --uninstall)
  ok traefik-keeps-routes '[ "$rc" = 0 ] && [ -f "$Q/dynamic/other.yml" ] && [ ! -f "$Q/traefik.yml" ]'; }
test_unhealthy() { new_case; export STUB_HTTP_CODE=000; rc=$(run)
  ok unhealthy '[ "$rc" = 4 ] && grep -q "journalctl --user -u hello.service" "$T/err"'; }

test_host_in_units() { new_case; sed -i 's|^\[Container\]$|[Container]\nLabel=homepage.href=http://__HOST__:8999|' "$PKG/units/hello.container"; rc=$(run)
  U="$HOME/.config/containers/systemd"
  ok hostsub '[ "$rc" = 0 ] && grep -q "^Label=homepage.href=http://192.0.2.10:8999$" "$U/hello/hello.container" && ! grep -rq __HOST__ "$U"'
  ok hostsubpackage 'grep -q __HOST__ "$PKG/units/hello.container"'
  export STUB_ACTIVE=1; rc=$(run)
  ok hostsubrerun '[ "$rc" = 0 ] && ! grep -q "differ" "$T/out" "$T/err"'; }

# Homepage's QuadletHub group: catalog/homepage + the stub environment.
render_homepage() {   # $1 = extra JSON; sets HP
  echo "{\"tz\":\"UTC\",\"port\":3000,\"mem\":\"256m\",\"allowed_hosts\":\"x:3000\"${1:+,$1}}" > "$T/hp.json"
  node "$ROOT/tools/render-cli.mjs" --app homepage --values "$T/hp.json" --out "$T/pkg" >/dev/null || exit 1; HP="$T/pkg/homepage"; }
runhp() { (cd "$HP" && PATH="$STUBS:$PATH" ./setup.sh >"$T/out" 2>"$T/err"); echo $?; }
hp_list() { cat "$HOME/.config/quadlethub/homepage/apps.yaml" 2>/dev/null; }
hp_dropin() { echo "$HOME/.config/containers/systemd/homepage.container.d/hello.conf"; }
test_homepage_after_app() { new_case; run >/dev/null; render_homepage; rc=$(runhp)
  ok hpafter '[ "$rc" = 0 ] && grep -qx "Network=hello.network" "$(hp_dropin)"'
  ok hplist 'hp_list | grep -qx -- "- QuadletHub:" && hp_list | grep -q "\"Hello\":" && hp_list | grep -q "siteMonitor: \"http://hello:8080/\"" && hp_list | grep -q "href: \"http://192.0.2.10:8999\""'; }
test_app_after_homepage() { new_case; render_homepage; runhp >/dev/null; : > "$STUB_LOG"; rc=$(run)
  ok hpjoin '[ "$rc" = 0 ] && grep -qx "Network=hello.network" "$(hp_dropin)" && hp_list | grep -q "\"Hello\":" && grep -q "restart homepage.service" "$STUB_LOG"'
  : > "$STUB_LOG"; rc=$(run --uninstall --purge)
  ok hpleave '[ "$rc" = 0 ] && [ ! -e "$(hp_dropin)" ] && ! hp_list | grep -q Hello'
  ok hpleaveorder 'r=$(grep -n "restart homepage.service" "$STUB_LOG" | head -1 | cut -d: -f1); n=$(grep -n "network rm" "$STUB_LOG" | head -1 | cut -d: -f1); [ -n "$r" ] && [ -n "$n" ] && [ "$r" -lt "$n" ]'; }
test_homepage_list_off() { new_case; run >/dev/null; render_homepage '"auto_list":false'; rc=$(runhp)
  ok hpoff '[ "$rc" = 0 ] && [ ! -e "$(hp_dropin)" ] && [ -z "$(hp_list)" ]'
  : > "$STUB_LOG"; rc=$(run --yes)
  ok hpoffapp '[ "$rc" = 0 ] && [ ! -e "$(hp_dropin)" ] && ! grep -q "restart homepage.service" "$STUB_LOG"'; }
test_no_homepage_no_list() { new_case; rc=$(run)
  ok nohp '[ "$rc" = 0 ] && [ ! -e "$(hp_dropin)" ] && [ ! -e "$HOME/.config/quadlethub/homepage" ] && ! grep -q homepage "$STUB_LOG"'; }

test_kdbx_missing_cli() { new_case; export QH_KEEPASSXC_CLI=/nonexistent/keepassxc-cli; rc=$(run --kdbx "$T/x.kdbx"); unset QH_KEEPASSXC_CLI
  ok kdbxmissing '[ "$rc" = 2 ] && grep -q "keepassxc-cli not found" "$T/err" && ! grep -q "secret create" "$STUB_LOG"'; }
# An app may ship config/first-run.sh (e.g. AdGuard's setup page, done for the user): it runs before
# any unit is installed (it reads the package's own units); if it fails, nothing is installed, so a
# reboot cannot start a half-set-up app. Secrets stay: a rerun reuses them.
add_first_run() {   # $1 = exit code of the hook
  mkdir -p "$PKG/config"
  printf '#!/usr/bin/env bash\necho "firstrun app=$QH_APP units=$QH_UNITS" >> "$STUB_LOG"\nexit %s\n' "$1" > "$PKG/config/first-run.sh"
  chmod 755 "$PKG/config/first-run.sh"
}
test_first_run_hook() { new_case; add_first_run 0; rc=$(run)
  ok firstrun '[ "$rc" = 0 ] && grep -q "^firstrun app=hello units=$PKG/units$" "$STUB_LOG"'
  ok firstrun-order 'b=$(grep -n "^firstrun" "$STUB_LOG" | cut -d: -f1); a=$(grep -n daemon-reload "$STUB_LOG" | head -1 | cut -d: -f1); [ "$b" -lt "$a" ]'; }
test_first_run_fails_no_start() { new_case; add_first_run 1; rc=$(run); U="$HOME/.config/containers/systemd"
  ok firstrun-fail '[ "$rc" = 4 ] && grep -q "first-run step failed" "$T/err" && ! grep -q "restart hello.service" "$STUB_LOG"'
  ok firstrun-fail-nothing-installed '[ ! -e "$U/hello" ] && [ ! -e "$HOME/.config/quadlethub/apps/hello.env" ] && ! grep -q daemon-reload "$STUB_LOG"'
  ok firstrun-fail-keeps-secrets 'grep -q "secret create hello_admin" "$STUB_LOG" && ! grep -q "secret rm" "$STUB_LOG"'; }

# A reinstall with fewer parts (a member unticked, Traefik turned off) removes what the new download
# no longer has: otherwise the old unit keeps running and the old route stays live.
test_reinstall_removes_dropped_unit() { new_case; add_db; run >/dev/null; U="$HOME/.config/containers/systemd"
  rm "$PKG/units/hello-db.container"; : > "$STUB_LOG"; export STUB_ACTIVE=1 STUB_TRAEFIK_NETS="traefik hello"; rc=$(run --yes)
  ok dropped-unit '[ "$rc" = 0 ] && [ ! -e "$U/hello/hello-db.container" ] && [ -f "$U/hello/hello.container" ]'
  ok dropped-unit-stopped 'a=$(grep -n "^systemctl --user stop hello-db.service" "$STUB_LOG" | head -1 | cut -d: -f1); b=$(grep -n daemon-reload "$STUB_LOG" | head -1 | cut -d: -f1); [ -n "$a" ] && [ "$a" -lt "$b" ]'; }
test_reinstall_traefik_off_removes_route() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1; run >/dev/null
  U="$HOME/.config/containers/systemd"; R="$HOME/.config/quadlethub/traefik/dynamic/hello.yml"
  rm -rf "$PKG/traefik"; sed -i 's/^QH_TRAEFIK=.*/QH_TRAEFIK=0/' "$PKG/quadlethub.env"; : > "$STUB_LOG"; export STUB_ACTIVE=1 STUB_TRAEFIK_NETS="traefik hello"; rc=$(run --yes)
  ok traefik-off '[ "$rc" = 0 ] && [ ! -e "$U/traefik.container.d/hello.conf" ] && [ ! -e "$R" ] && ! grep -q "restart traefik.service" "$STUB_LOG"'
  ok traefik-off-leaves 'grep -q "podman network disconnect hello traefik" "$STUB_LOG"'; }
test_no_first_run() { new_case; rc=$(run)
  ok nofirstrun '[ "$rc" = 0 ] && ! grep -q "^firstrun" "$STUB_LOG"'; }

# Apps with a dash in their id (beszel-agent): the asked secret keeps its name, its variables use "_".
test_ask_secret_dash_id() { new_case
  printf "QH_SECRETS_ASK='hello-x_tok'\nQH_PROMPT_hello_x_tok='Token'\n" >> "$PKG/quadlethub.env"
  export QH_SECRET_hello_x_tok=given; rc=$(run); unset QH_SECRET_hello_x_tok
  ok askdash '[ "$rc" = 0 ] && grep -q "secret create hello-x_tok" "$STUB_LOG" && grep -q "^hello-x_tok=given$" "$STUB_DIR/secrets"'; }

# Behind Traefik, Traefik's own 404 means "no route for this app yet", not "the app answers".
test_traefik_own_404_not_healthy() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1 STUB_HTTP_CODE=404
  export STUB_HTTP_BODY=$'404 page not found\n'; rc=$(run)
  ok traefik404 '[ "$rc" = 4 ]'
  new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1 STUB_HTTP_CODE=404 STUB_HTTP_BODY='{"error":"not found"}'; rc=$(run)
  ok app404 '[ "$rc" = 0 ]'; }

# A pod app's service name is the pod's host name, not a unit: stopping must still stop everything else.
test_uninstall_with_missing_unit() { new_case; run >/dev/null; : > "$STUB_LOG"; export STUB_MISSING_UNIT=hello.service; rc=$(run --uninstall --purge)
  ok missingunit '[ "$rc" = 0 ] && grep -q "^systemctl --user stop.*hello-network.service" "$STUB_LOG"'; }

test_hex_secret() { new_case; sed -i "s/^QH_SECRETS_GEN=.*/QH_SECRETS_GEN='hello_admin:48 hello_key:32:hex'/" "$PKG/quadlethub.env"; rc=$(run)
  ok hexsecret '[ "$rc" = 0 ] && grep -Eq "^hello_key=[0-9a-f]{32}$" "$STUB_DIR/secrets" && grep -Eq "^hello_admin=[A-Za-z0-9]{48}$" "$STUB_DIR/secrets"'; }

test_kdbx_real() { command -v keepassxc-cli >/dev/null || { echo "SKIP kdbx_real: keepassxc-cli not installed"; return; }
  new_case; printf 'pw\npw\n' | keepassxc-cli db-create -p "$T/db.kdbx" >/dev/null 2>&1
  export QH_KDBX_PASSWORD=wrong; rc=$(run --kdbx "$T/db.kdbx")
  ok kdbxwrong '[ "$rc" = 2 ] && grep -qi "could not open" "$T/err" && ! grep -q "secret create" "$STUB_LOG"'
  export QH_KDBX_PASSWORD=pw; rc=$(run --kdbx "$T/db.kdbx"); unset QH_KDBX_PASSWORD
  stored=$(printf 'pw\n' | keepassxc-cli show -q -s -a password "$T/db.kdbx" QuadletHub/hello/hello_admin 2>/dev/null)
  ok kdbxsaved '[ "$rc" = 0 ] && [ -n "$stored" ] && [ "hello_admin=$stored" = "$(cat "$STUB_DIR/secrets")" ]'
  ok kdbxnoleak '! grep -q "$stored" "$T/out" "$T/err" "$STUB_LOG"'; }

# Timers (backups, heartbeats): qh-<id>-*.service/.timer templates go to ~/.config/systemd/user; the
# timer starts after the app, and uninstall/reinstall remove what the download no longer has.
add_timer() { mkdir -p "$PKG/systemd"
  printf '[Service]\nType=oneshot\nExecStart=/usr/bin/true\n' > "$PKG/systemd/qh-hello-job.service"
  printf '[Timer]\nOnCalendar=daily\n[Install]\nWantedBy=timers.target\n' > "$PKG/systemd/qh-hello-job.timer"; }
SU() { echo "$HOME/.config/systemd/user"; }
test_timer_installed() { new_case; add_timer; rc=$(run)
  ok timer-files '[ "$rc" = 0 ] && [ -f "$(SU)/qh-hello-job.timer" ] && [ -f "$(SU)/qh-hello-job.service" ]'
  ok timer-after-app 'a=$(grep -n "restart hello.service" "$STUB_LOG" | cut -d: -f1); b=$(grep -n "enable --now qh-hello-job.timer" "$STUB_LOG" | cut -d: -f1); [ -n "$b" ] && [ "$a" -lt "$b" ]'; }
test_timer_uninstall() { new_case; add_timer; run >/dev/null; : > "$STUB_LOG"; rc=$(run --uninstall)
  ok timer-uninstall '[ "$rc" = 0 ] && grep -q "disable --now qh-hello-job.timer" "$STUB_LOG" && [ ! -e "$(SU)/qh-hello-job.timer" ] && [ ! -e "$(SU)/qh-hello-job.service" ]'; }
test_timer_dropped_on_reinstall() { new_case; add_timer; run >/dev/null; rm -rf "$PKG/systemd"; : > "$STUB_LOG"; export STUB_ACTIVE=1 STUB_TRAEFIK_NETS="traefik hello"; rc=$(run --yes)
  ok timer-dropped '[ "$rc" = 0 ] && grep -q "disable --now qh-hello-job.timer" "$STUB_LOG" && [ ! -e "$(SU)/qh-hello-job.timer" ]'; }
test_timer_other_app_untouched() { new_case; add_timer; mkdir -p "$(SU)"; echo x > "$(SU)/qh-hello-extra-job.timer"; run >/dev/null; rc=$(run --uninstall)
  ok timer-other-app '[ -f "$(SU)/qh-hello-extra-job.timer" ]'; }
# health "check": an entry without a web page (backups) proves itself with its own config/check.sh.
add_check() { mkdir -p "$PKG/config"; printf '#!/usr/bin/env bash\necho "check ran" >> "$STUB_LOG"\nexit %s\n' "$1" > "$PKG/config/check.sh"
  sed -i "s/^QH_HEALTH=.*/QH_HEALTH='check'/" "$PKG/quadlethub.env"; }
test_check_health_ok() { new_case; add_check 0; rc=$(run)
  ok check-ok '[ "$rc" = 0 ] && grep -q "check ran" "$STUB_LOG"'; }
test_check_health_fails() { new_case; add_check 1; rc=$(run)
  ok check-fail '[ "$rc" = 4 ]'; }
test_check_failure_says_why() { new_case; add_check 1   # core review #4: the check's own words, not an empty journal
  sed -i '2i echo "repository password does not match" >&2' "$PKG/config/check.sh"; rc=$(run)
  ok check-says-why '[ "$rc" = 4 ] && grep -q "repository password does not match" "$T/err" && ! grep -q journalctl "$T/err"'; }
# core review #5: a unit that will not start ends in setup.sh's own message and exit 4, not a bare exit 1.
test_start_failure_exits_4() { new_case; export STUB_START_FAIL=hello.service; rc=$(run)
  ok start-fail '[ "$rc" = 4 ] && grep -q "did not start" "$T/err" && grep -q "journalctl --user -u hello.service" "$T/err" && grep -q "setup.sh again" "$T/err"'; }
# Optional asked secrets (a push URL): left empty, nothing is created and nothing fails.
test_optional_secret_empty() { new_case
  sed -i "s/^QH_SECRETS_ASK=.*/QH_SECRETS_ASK='hello_push'/" "$PKG/quadlethub.env"; echo "QH_SECRETS_OPTIONAL='hello_push'" >> "$PKG/quadlethub.env"; rc=$(run)
  ok optional-empty '[ "$rc" = 0 ] && ! grep -q "secret create hello_push" "$STUB_LOG"'; }

# An entry with no container at all (catalog/backup): only a timer, its job and config files.
test_entry_without_units() { new_case
  echo '{"tz":"UTC","mem":"512m","repository":"rest:http://srv.lan:8140/backup/pc"}' > "$T/b.json"
  node "$ROOT/tools/render-cli.mjs" --app backup --values "$T/b.json" --out "$T/pkg" >/dev/null || exit 1
  PKG="$T/pkg/backup"; export QH_SECRET_backup_server_password=pw; rc=$(run); unset QH_SECRET_backup_server_password
  ok no-units '[ "$rc" = 0 ] && [ -f "$(SU)/qh-backup-run.timer" ] && [ -f "$HOME/.config/quadlethub/backup/backup.sh" ] && grep -q "enable --now qh-backup-run.timer" "$STUB_LOG"'
  ok no-units-secrets 'grep -q "secret create backup_server_password" "$STUB_LOG" && grep -q "secret create backup_repository_password" "$STUB_LOG" && ! grep -q "secret create backup_heartbeat_url" "$STUB_LOG"'
  ok no-units-dir '[ ! -e "$HOME/.config/containers/systemd/backup/*" ]'; }

# QH_HEALTH_EXPECT: the page must also contain this word (Jellyfin's startup server says 200 "Degraded").
test_health_expect() { new_case; printf "QH_HEALTH_EXPECT='Healthy'\n" >> "$PKG/quadlethub.env"; export STUB_HTTP_BODY=Degraded; rc=$(run)
  ok expect-degraded '[ "$rc" = 4 ]'
  new_case; printf "QH_HEALTH_EXPECT='Healthy'\n" >> "$PKG/quadlethub.env"; export STUB_HTTP_BODY=Healthy; rc=$(run)
  ok expect-healthy '[ "$rc" = 0 ]'
  new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1 STUB_HTTP_BODY=Degraded
  printf "QH_HEALTH_EXPECT='Healthy'\n" >> "$PKG/quadlethub.env"; rc=$(run)
  ok expect-traefik '[ "$rc" = 4 ]'; }

# A running Traefik joins (and leaves) an app's network live: restarting it would cut every site for seconds.
test_traefik_joins_live() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1 STUB_ACTIVE=1; rc=$(run)
  ok live-join '[ "$rc" = 0 ] && ! grep -q "restart traefik.service" "$STUB_LOG" && grep -q "podman network connect hello traefik" "$STUB_LOG"'
  ok live-join-order '[ "$(grep -n "start hello-network.service" "$STUB_LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n "network connect hello" "$STUB_LOG" | cut -d: -f1)" ]'
  ok live-join-dropin '[ -f "$HOME/.config/containers/systemd/traefik.container.d/hello.conf" ]'; }
test_traefik_already_joined() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1 STUB_ACTIVE=1 STUB_TRAEFIK_NETS="traefik hello"; rc=$(run)
  ok joined '[ "$rc" = 0 ] && ! grep -q "network connect" "$STUB_LOG" && ! grep -q "restart traefik.service" "$STUB_LOG"'; }
test_traefik_leaves_live() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1 STUB_ACTIVE=1; run >/dev/null
  export STUB_TRAEFIK_NETS="traefik hello"; : > "$STUB_LOG"; rc=$(run --uninstall --purge)
  ok live-leave '[ "$rc" = 0 ] && ! grep -q "restart traefik.service" "$STUB_LOG" && grep -q "podman network disconnect hello traefik" "$STUB_LOG"'
  ok live-leave-order '[ "$(grep -n "network disconnect hello" "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n "podman network rm" "$STUB_LOG" | head -1 | cut -d: -f1)" ]'
  # Traefik's unit Requires= the app's network unit (from the drop-in): stopping that unit first would stop Traefik.
  # So the drop-in goes and systemd reloads before any of the app's units stop.
  first_stop=$(grep -n "systemctl --user stop" "$STUB_LOG" | head -1 | cut -d: -f1)
  ok leave-before-stop '[ "$(grep -n "daemon-reload" "$STUB_LOG" | head -1 | cut -d: -f1)" -lt "$first_stop" ] && [ "$(grep -n "network disconnect hello" "$STUB_LOG" | cut -d: -f1)" -lt "$first_stop" ]'; }

# The app's network listed first: grep -q matches and exits while tr still writes the rest. Under pipefail that
# read as "not on it", so Traefik kept the network and --purge could not remove it (CI, Ubuntu 26.04 uutils tr).
test_traefik_leaves_when_listed_first() { new_case '"traefik":true,"subdomain":"hi","domain":"myhome"'; export STUB_TRAEFIK=1 STUB_ACTIVE=1; run >/dev/null
  export STUB_TRAEFIK_NETS="hello traefik podman" STUB_INSPECT_CHUNKED=1; : > "$STUB_LOG"
  rc=$(cd "$PKG" && PATH="$ROOT/tests/setup/stubs-uutils:$STUBS:$PATH" ./setup.sh --uninstall --purge >"$T/out" 2>"$T/err"; echo $?)
  ok leave-listed-first '[ "$rc" = 0 ] && grep -q "podman network disconnect hello traefik" "$STUB_LOG" && ! grep -q "write error" "$T/err"'; }

# The VPS path: a VPS entry (QH_VPS=1) installs only after vps-prep.sh ran for THIS user.
vps_case() { new_case; sed -i "s|^QH_VPS=.*|QH_VPS='1'|" "$PKG/quadlethub.env"; export QH_ETC="$T/etc"; mkdir -p "$QH_ETC/quadlethub"; }
test_vps_needs_prep() { vps_case; rc=$(run)
  ok vps-noprep '[ "$rc" = 2 ] && grep -q "run vps-prep.sh first" "$T/err" && ! grep -q "secret create" "$STUB_LOG"'; }
test_vps_wrong_user() { vps_case; printf 'user=someoneelse\nuid=4242\n' > "$QH_ETC/quadlethub/vps-prep.done"; rc=$(run)
  ok vps-wronguser '[ "$rc" = 2 ] && grep -q "someoneelse" "$T/err" && ! grep -q "secret create" "$STUB_LOG"'; }
test_vps_prepared() { vps_case; printf 'user=%s\nuid=%s\n' "$(id -un)" "$(id -u)" > "$QH_ETC/quadlethub/vps-prep.done"; rc=$(run)
  ok vps-ok '[ "$rc" = 0 ]'; }
test_home_app_ignores_prep() { new_case; export QH_ETC="$T/etc"; rc=$(run); ok home-noprep '[ "$rc" = 0 ]'; }

# config/post-start.sh: runs once the app is healthy (Pangolin: staging certificate -> real one).
add_post_start() {   # $1 = exit code of the hook
  mkdir -p "$PKG/config"
  printf '#!/usr/bin/env bash\necho "poststart app=$QH_APP units=$QH_UNITS" >> "$STUB_LOG"\nexit %s\n' "$1" > "$PKG/config/post-start.sh"
  chmod 755 "$PKG/config/post-start.sh"; }
test_post_start_runs_after_health() { new_case; add_post_start 0; rc=$(run)
  ok poststart '[ "$rc" = 0 ] && grep -q "^poststart app=hello units=$PKG/units$" "$STUB_LOG"'
  ok poststart-after-health '[ "$(grep -n "^curl" "$STUB_LOG" | tail -1 | cut -d: -f1)" -lt "$(grep -n "^poststart" "$STUB_LOG" | cut -d: -f1)" ]'
  ok poststart-then-running 'grep -q "is running" "$T/out"'; }
test_post_start_failure_keeps_units() { new_case; add_post_start 1; rc=$(run); U="$HOME/.config/containers/systemd"
  ok poststart-fail '[ "$rc" = 4 ] && grep -q "after-start step failed" "$T/err" && [ -f "$U/hello/hello.container" ] && ! grep -q "is running" "$T/out"'; }

# Behind Pangolin: Newt joins the app's network (drop-in), the app's private resource goes into Newt's
# blueprint, Newt restarts to apply it, and health is checked from inside Newt (no port is published).
PG='"pangolin":true,"subdomain":"hi","domain":"vps.example.com"'
BP() { echo "$HOME/.config/quadlethub/newt/blueprints/blueprint.yaml"; }
test_pangolin_needs_newt() { new_case "$PG"; rc=$(run)
  ok pg-neednewt '[ "$rc" = 2 ] && grep -q "install the Newt entry first" "$T/err" && ! grep -q "secret create" "$STUB_LOG"'; }
test_pangolin_install() { new_case "$PG"; export STUB_NEWT=1; rc=$(run); U="$HOME/.config/containers/systemd"
  ok pg-dropin '[ "$rc" = 0 ] && grep -q "^Network=hello.network$" "$U/newt.container.d/hello.conf"'
  ok pg-blueprint 'head -5 "$(BP)" | grep -q "^private-resources:$" && grep -q "^  hello:$" "$(BP)" && grep -q "full-domain: hi.vps.example.com" "$(BP)"'
  ok pg-restart 'grep -q "^systemctl --user restart newt.service" "$STUB_LOG"'
  ok pg-no-traefik '[ ! -e "$U/traefik.container.d/hello.conf" ] && ! grep -qE "traefik.service|inspect traefik|network connect .* traefik" "$STUB_LOG"'
  ok pg-health 'grep -q "^podman exec newt wget -q -O - -T 5 http://hello:8080/$" "$STUB_LOG"'
  ok pg-url 'grep -q "https://hi.vps.example.com" "$T/out"'; }
test_pangolin_unhealthy() { new_case "$PG"; export STUB_NEWT=1 STUB_EXEC_FAIL=newt; rc=$(run)
  ok pg-unhealthy '[ "$rc" = 4 ]'; }
test_pangolin_rerun_same_blueprint_no_restart() { new_case "$PG"; export STUB_NEWT=1; run >/dev/null; : > "$STUB_LOG"; export STUB_ACTIVE=1 STUB_NEWT_ACTIVE=1; rc=$(run --yes)
  ok pg-rerun '[ "$rc" = 0 ] && ! grep -q "restart newt.service" "$STUB_LOG"'; }
test_pangolin_uninstall() { new_case "$PG"; export STUB_NEWT=1; run >/dev/null; U="$HOME/.config/containers/systemd"; : > "$STUB_LOG"
  export STUB_NEWT_ACTIVE=1; rc=$(run --uninstall --purge)
  ok pg-un '[ "$rc" = 0 ] && [ ! -e "$U/newt.container.d/hello.conf" ] && [ ! -e "$HOME/.config/quadlethub/newt/apps/hello.yaml" ]'
  ok pg-un-bp '! grep -q "hello" "$(BP)" && grep -q "^private-resources: {}$" "$(BP)"'
  ok pg-un-restart-before-net '[ "$(grep -n "restart newt.service" "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n "network rm -f hello" "$STUB_LOG" | cut -d: -f1)" ]'; }
# Review C1: the drop-in makes Newt Require the app's network unit, so Newt must let go (drop-in gone,
# daemon-reload, restart) BEFORE the app's units stop, or stopping the network stops Newt too.
test_pangolin_uninstall_newt_lets_go_first() { new_case "$PG"; export STUB_NEWT=1; run >/dev/null; : > "$STUB_LOG"
  export STUB_NEWT_ACTIVE=1; rc=$(run --uninstall)
  r=$(grep -n "restart newt.service" "$STUB_LOG" | head -1 | cut -d: -f1); s=$(grep -n "stop hello-network.service" "$STUB_LOG" | head -1 | cut -d: -f1)
  d=$(grep -n "daemon-reload" "$STUB_LOG" | head -1 | cut -d: -f1)
  ok pg-un-letgo '[ "$rc" = 0 ] && [ -n "$r" ] && [ -n "$s" ] && [ "$d" -lt "$r" ] && [ "$r" -lt "$s" ]'; }
# Review Focus 5: Newt stopped during uninstall: nothing to restart, the network still goes.
test_pangolin_uninstall_newt_stopped() { new_case "$PG"; export STUB_NEWT=1; run >/dev/null; : > "$STUB_LOG"; export STUB_NEWT_ACTIVE=0; rc=$(run --uninstall --purge)
  ok pg-un-stopped '[ "$rc" = 0 ] && ! grep -q "restart newt.service" "$STUB_LOG" && grep -q "network rm -f hello" "$STUB_LOG" && ! grep -q "hello" "$(BP)"'; }
test_plain_after_pangolin_drops_resource() { new_case "$PG"; export STUB_NEWT=1; run >/dev/null
  node "$ROOT/tools/render-cli.mjs" --app hello --values <(echo '{"tz":"UTC","port":8999,"mem":"64m"}') --out "$T/pkg2" >/dev/null; PKG="$T/pkg2/hello"
  : > "$STUB_LOG"; export STUB_NEWT_ACTIVE=1; rc=$(run --yes); U="$HOME/.config/containers/systemd"
  ok pg-to-plain '[ "$rc" = 0 ] && [ ! -e "$U/newt.container.d/hello.conf" ] && ! grep -q "hello" "$(BP)" && grep -q "restart newt.service" "$STUB_LOG"'; }
# The Newt entry itself: an empty blueprint exists before Newt first starts (its folder is mounted).
test_newt_entry_blueprint() { new_case; echo '{"tz":"UTC","mem":"128m","domain":"vps.example.com"}' > "$T/nv.json"
  node "$ROOT/tools/render-cli.mjs" --app newt --values "$T/nv.json" --out "$T/pkgn" >/dev/null; PKG="$T/pkgn/newt"
  export STUB_NEWT_ACTIVE=1 QH_SECRET_newt_id=test-id QH_SECRET_newt_secret=test-secret; rc=$(run); unset QH_SECRET_newt_id QH_SECRET_newt_secret; ok newt-bp '[ "$rc" = 0 ] && grep -q "^private-resources: {}$" "$(BP)"'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do $t; done
echo "setup.sh tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
