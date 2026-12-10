#!/usr/bin/env bash
# Real backup round trip with the README's own restore steps (needs Podman 5 + user systemd; ~10 min):
# restic-server, Navidrome (a volume), Vaultwarden behind Traefik (its online SQLite dump) and Infisical
# (a Postgres dump) are installed; the nightly job runs once; then a dump comes back out, a deleted volume
# file is restored, and Infisical's database is dropped and restored with identical row counts.
# Run: bash tests/install/backup-roundtrip.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
values=$root/tests/install/values
work=$(mktemp -d); installed=()
fail() { echo "FAIL: $*" >&2; journalctl --user -u qh-backup-run --since "${start:-today}" --no-pager -o cat | grep -E '^(==|   |backup|Fatal)' >&2; exit 1; }
render() { node "$root/tools/render-cli.mjs" --app "$1" --values "${2:-$values/$1.json}" --out "$work" "${@:3}" >/dev/null || fail "render $1"; }
install() { (cd "$work/$1" && QH_NONINTERACTIVE=1 ./setup.sh --yes) || fail "install $1"; installed+=("$1"); }
cleanup() { local i; for ((i=${#installed[@]}-1; i>=0; i--)); do (cd "$work/${installed[i]}" && QH_NONINTERACTIVE=1 ./setup.sh --uninstall --purge --yes >/dev/null 2>&1); done
  rm -rf "$work" /tmp/qh-restic /tmp/qh-music; }
trap cleanup EXIT
mkdir -p /tmp/qh-restic /tmp/qh-music
# shellcheck disable=SC2016  # $$...$$ is Postgres quoting, not shell
pgcount='SELECT count(*) FROM information_schema.tables WHERE table_schema = $$public$$ AND table_type = $$BASE TABLE$$'

render restic-server; install restic-server
render navidrome; install navidrome
render traefik "" --no-acme; (cd "$work/traefik" && QH_SECRET_traefik_duckdns_token=x QH_NONINTERACTIVE=1 ./setup.sh --yes) || fail "install traefik"; installed+=(traefik)
render vaultwarden "" --traefik --no-acme; install vaultwarden
render infisical; install infisical
render backup
export QH_SECRET_backup_server_password; QH_SECRET_backup_server_password=$(podman secret inspect --showsecret --format '{{.SecretData}}' restic-server_password)
install backup; unset QH_SECRET_backup_server_password

start=$(date '+%Y-%m-%d %H:%M:%S')
systemctl --user start qh-backup-run.service || fail "nightly job failed"
log=$(journalctl --user -u qh-backup-run --since "$start" --no-pager -o cat)
grep -q "^backup OK" <<<"$log" || fail "no 'backup OK'"
for d in "vaultwarden: dump vaultwarden.sqlite" "infisical: dump infisical.pgdump" "volumes: navidrome-data"; do
  grep -q "^== $d" <<<"$log" || fail "the job did not run '$d'"
done
echo "OK: nightly job ran (backup OK; both dumps and the volumes)"

# The README's restore helper, as a user would paste it.
r() { podman run --rm -i --network restic-server \
  --secret backup_server_password,type=env,target=RESTIC_REST_PASSWORD \
  --secret backup_repository_password,type=env,target=RESTIC_PASSWORD \
  -e RESTIC_REPOSITORY='rest:http://restic-server:8000/backup/ci' -e RESTIC_REST_USERNAME=backup "$@"; }
IMG=$(sed -n 's/^Image=//p' ~/.config/quadlethub/backup/backup.sh)

r "$IMG" snapshots | grep -q vaultwarden || fail "snapshots do not list the vaultwarden dump"
r "$IMG" dump --tag vaultwarden.sqlite latest vaultwarden.sqlite > "$work/vw.sqlite" || fail "restic dump vaultwarden.sqlite"
head -c 15 "$work/vw.sqlite" | grep -q "SQLite format 3" || fail "vaultwarden dump is not a SQLite file"
echo "OK: Vaultwarden dump restored ($(wc -c < "$work/vw.sqlite") bytes, SQLite)"

systemctl --user stop navidrome
podman run --rm -v navidrome-data:/d docker.io/library/busybox:1.37 rm -f /d/navidrome.db
r -v navidrome-data:/data/navidrome-data "$IMG" restore --tag volumes latest --target / --include /data/navidrome-data >/dev/null || fail "volume restore"
podman run --rm -v navidrome-data:/d docker.io/library/busybox:1.37 test -s /d/navidrome.db || fail "navidrome.db not restored"
systemctl --user start navidrome
echo "OK: Navidrome volume file restored"

before=$(podman exec infisical-db psql -U infisical -d infisical -Atc "$pgcount")
systemctl --user stop infisical
podman exec infisical-db dropdb -U infisical --force infisical || fail "dropdb"
podman exec infisical-db createdb -U infisical infisical || fail "createdb"
r "$IMG" dump --tag infisical.pgdump latest infisical.pgdump | podman exec -i infisical-db pg_restore -U infisical -d infisical --exit-on-error || fail "pg_restore"
after=$(podman exec infisical-db psql -U infisical -d infisical -Atc "$pgcount")
[ -n "$before" ] && [ "$before" -gt 0 ] && [ "$before" = "$after" ] || fail "Infisical tables before=$before after=$after"
systemctl --user start infisical
echo "OK: Infisical Postgres dump restored ($after tables)"
echo "PASS: backup round trip"
