#!/usr/bin/env bash
# catalog/backup's backup.sh against fake podman/curl and fake installed apps. Run: bash tests/setup/test_backup.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STUBS="$ROOT/tests/setup/stubs"
fails=0; passed=0

new_case() {   # the backup entry rendered, plus two installed apps (a volume-only one, one with a dump)
  T=$(mktemp -d); export HOME="$T/home" STUB_DIR="$T" STUB_LOG="$T/log"; : > "$STUB_LOG"
  unset STUB_EXEC_FAIL STUB_RESTIC_START_DELAY STUB_RESTIC_NEW STUB_RESTIC_FAIL STUB_RESTIC_INIT_FAIL XDG_CONFIG_HOME
  echo '{"tz":"UTC","mem":"512m","repository":"rest:http://srv.lan:8140/backup/pc"}' > "$T/v.json"
  node "$ROOT/tools/render-cli.mjs" --app backup --values "$T/v.json" --out "$T/pkg" >/dev/null || exit 1
  B="$T/pkg/backup/config/backup.sh"
  local a="$HOME/.config/quadlethub/apps"; mkdir -p "$a"
  printf "QH_APP='navidrome'\nQH_VOLUMES='navidrome-data'\nQH_BACKUP_DUMPS=''\n" > "$a/navidrome.env"
  printf "QH_APP='vaultwarden'\nQH_VOLUMES='vaultwarden-data'\nQH_BACKUP_DUMPS='vaultwarden.sqlite|vaultwarden|cat /data/x | gzip'\n" > "$a/vaultwarden.env"
  printf "QH_APP='backup'\nQH_VOLUMES=''\nQH_BACKUP_DUMPS=''\n" > "$a/backup.env"
}
run() { (PATH="$STUBS:$PATH" bash "$B" "$@" >"$T/out" 2>"$T/err"); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; echo "--- out"; cat "$T/out"; echo "--- err"; cat "$T/err"; echo "--- log"; cat "$STUB_LOG"; fails=$((fails+1)); fi; }

test_backs_up_every_installed_app() { new_case; rc=$(run)
  ok all '[ "$rc" = 0 ] && grep -q "backup OK" "$T/out"'
  ok dump 'grep -q "^podman exec vaultwarden sh -c cat /data/x | gzip$" "$STUB_LOG" && grep -q -- "--stdin-filename vaultwarden.sqlite .*--tag vaultwarden.sqlite" "$STUB_LOG"'
  ok volumes 'grep -q -- "-v navidrome-data:/data/navidrome-data:ro" "$STUB_LOG" && grep -q -- "-v vaultwarden-data:/data/vaultwarden-data:ro" "$STUB_LOG"'
  ok hardened 'grep -q -- "--read-only" "$STUB_LOG" && grep -q -- "--cap-drop ALL" "$STUB_LOG" && grep -q -- "--security-opt no-new-privileges" "$STUB_LOG"'
  ok one-cap-only '[ "$(grep -o -- "--cap-add [A-Z_]*" "$STUB_LOG" | sort -u)" = "--cap-add DAC_READ_SEARCH" ]  # /why names exactly this'
  ok secrets-as-env 'grep -q -- "--secret backup_server_password,type=env,target=RESTIC_REST_PASSWORD" "$STUB_LOG" && grep -q -- "--secret backup_repository_password,type=env,target=RESTIC_PASSWORD" "$STUB_LOG" && grep -q -- "RESTIC_REPOSITORY=rest:http://srv.lan:8140/backup/pc" "$STUB_LOG"'
  ok pinned 'grep -q "docker.io/restic/restic:[0-9.]*@sha256:" "$STUB_LOG"'; }
test_uninstalled_app_not_backed_up() { new_case; rm "$HOME/.config/quadlethub/apps/navidrome.env"; rc=$(run)
  ok gone '[ "$rc" = 0 ] && ! grep -q navidrome "$STUB_LOG"'; }
test_dump_failure_fails_run_but_keeps_others() { new_case; export STUB_EXEC_FAIL=vaultwarden; rc=$(run)
  ok dump-fail '[ "$rc" = 1 ] && grep -q "vaultwarden.sqlite FAILED" "$T/out" && grep -q -- "-v navidrome-data:/data/navidrome-data:ro" "$STUB_LOG"'; }
test_heartbeat_only_on_success() { new_case; echo "backup_heartbeat_url=https://kuma.lan/api/push/SECRETTOKEN" >> "$T/secrets"; rc=$(run)
  ok hb-sent '[ "$rc" = 0 ] && grep -qx "curl-config url = \"https://kuma.lan/api/push/SECRETTOKEN\"" "$STUB_LOG"'
  ok hb-not-in-argv '! grep -q "^curl .*SECRETTOKEN" "$STUB_LOG"'   # core review #6
  ok hb-not-printed '! grep -q SECRETTOKEN "$T/out" "$T/err"'
  : > "$STUB_LOG"; export STUB_RESTIC_FAIL=1; rc=$(run)
  ok hb-not-on-failure '[ "$rc" = 1 ] && ! grep -q "^curl" "$STUB_LOG"'; }
test_no_heartbeat_without_url() { new_case; rc=$(run)
  ok hb-none '[ "$rc" = 0 ] && ! grep -q "^curl" "$STUB_LOG"'; }
test_new_repository_is_initialised() { new_case; export STUB_RESTIC_NEW=1; rc=$(run --check)
  ok init '[ "$rc" = 0 ] && grep -q "@sha256:[0-9a-f]* init$" "$STUB_LOG" && ! grep -q "@sha256:[0-9a-f]* backup " "$STUB_LOG"'; }

test_every_dump_of_an_app_runs() { new_case   # review C1: the first dump must not swallow the list
  printf "QH_APP='nextcloud'\nQH_VOLUMES='nextcloud-data'\nQH_BACKUP_DUMPS='nextcloud.pgdump|nextcloud-db|pg_dump x\nnextcloud-roles.sql|nextcloud-db|pg_dumpall y'\n" > "$HOME/.config/quadlethub/apps/nextcloud.env"
  rc=$(run)
  ok both-dumps '[ "$rc" = 0 ] && grep -q -- "--stdin-filename nextcloud.pgdump" "$STUB_LOG" && grep -q -- "--stdin-filename nextcloud-roles.sql" "$STUB_LOG"'; }
test_failed_dump_is_not_stored() { new_case; export STUB_EXEC_FAIL=vaultwarden; rc=$(run)   # review I1
  ok killed-before-eof '[ "$rc" = 1 ] && ! grep -q "restic stored vaultwarden.sqlite" "$STUB_LOG" && grep -q -- "--name qh-backup-vaultwarden.sqlite" "$STUB_LOG"'; }
test_dump_failing_before_restic_runs_stores_nothing() { new_case   # core review #1
  # The app's container is down: the dump fails at once, while restic's container is only "created".
  export STUB_EXEC_FAIL=vaultwarden STUB_RESTIC_START_DELAY=0.5; rc=$(run)
  ok no-empty-snapshot '[ "$rc" = 1 ] && ! grep -q "restic stored vaultwarden.sqlite" "$STUB_LOG"'
  unset STUB_EXEC_FAIL; : > "$STUB_LOG"; rc=$(run)
  ok good-dump-stored '[ "$rc" = 0 ] && grep -q "restic stored vaultwarden.sqlite [1-9]" "$STUB_LOG"'; }
test_old_manifest_fails_loudly() { new_case   # review I2: installed before backups existed
  printf "QH_APP='immich'\nQH_SERVICE='immich-server'\n" > "$HOME/.config/quadlethub/apps/immich.env"; rc=$(run)
  ok old-manifest '[ "$rc" = 1 ] && grep -q "immich was installed by an older QuadletHub" "$T/out" && grep -q -- "-v navidrome-data:" "$STUB_LOG"'; }
test_init_failure_names_password() { new_case; export STUB_RESTIC_NEW=1 STUB_RESTIC_INIT_FAIL=1; rc=$(run --check)   # review I3
  ok init-msg '[ "$rc" = 1 ] && grep -q "repository password" "$T/out"'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do $t; done
echo "backup.sh tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
