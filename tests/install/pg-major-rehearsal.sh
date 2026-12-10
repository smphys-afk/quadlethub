#!/usr/bin/env bash
# Rehearses the guide's "Database major versions" steps for real: the catalog's Postgres 18 layout (volume at
# /var/lib/postgresql), a fixture with an app-owned role (like Nextcloud's oc_admin), quoted and empty tables,
# a view and a second schema; dump; Postgres 19 on the SAME volume; roles + restore; row counts identical,
# owners kept, and the 18 data still there for a rollback. Run: bash tests/install/pg-major-rehearsal.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
PG18=$(sed -n 's/^Image=//p' "$root/catalog/nextcloud/nextcloud-db.container")
PG19=docker.io/library/postgres:19.0-alpine3.24
vol=qh-pgmajor-$$ c=qh-pgmajor-$$ work=$(mktemp -d)
cleanup() { podman rm -f "$c" >/dev/null 2>&1; podman volume rm -f "$vol" >/dev/null 2>&1; rm -rf "$work"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; podman logs --tail 30 "$c" >&2 2>/dev/null; exit 1; }
start() { # <image>
  podman run -d --name "$c" --network none -e POSTGRES_USER=app -e POSTGRES_PASSWORD=x -e POSTGRES_DB=app \
    -v "$vol:/var/lib/postgresql:U" "$1" >/dev/null || fail "start $1"
  for _ in $(seq 60); do podman exec "$c" pg_isready -U app -d app -q 2>/dev/null && return; sleep 1; done; fail "$1 not ready"
}
sql() { podman exec -i "$c" psql -U app -d app -v ON_ERROR_STOP=1 -q "$@"; }
counts() { podman exec -i "$c" psql -U app -d app -At < "$root/core/pg-rowcounts.sql"; }

start "$PG18"
sql >/dev/null <<'SQL' || fail fixture
CREATE ROLE oc_admin LOGIN PASSWORD 'secret';
GRANT CREATE ON SCHEMA public TO oc_admin;
SET ROLE oc_admin;
CREATE TABLE users (id int PRIMARY KEY, name text);
INSERT INTO users SELECT g, 'u' || g FROM generate_series(1, 1234) g;
CREATE TABLE "Mixed Case" (x int); INSERT INTO "Mixed Case" VALUES (1), (2), (3);
CREATE TABLE empty_one (x int);
CREATE VIEW v AS SELECT * FROM users;
RESET ROLE;
CREATE SCHEMA other; CREATE TABLE other.t (x int); INSERT INTO other.t VALUES (1);
SQL
counts > "$work/before.txt"
[ "$(cat "$work/before.txt")" = $'Mixed Case|3\nempty_one|0\nusers|1234' ] || fail "row counts wrong: $(cat "$work/before.txt")"
echo "OK: pg-rowcounts.sql: public base tables only, quoted names, empty table, bytewise order"

# The guide's steps 2-4 (app stopped): counts, roles, dump, counts again.
podman exec "$c" pg_dumpall -U app --roles-only > "$work/roles.sql" || fail roles
podman exec "$c" pg_dump -U app -Fc app > "$work/app.pgdump" || fail dump
counts > "$work/after-dump.txt"; cmp -s "$work/before.txt" "$work/after-dump.txt" || fail "counts changed during the dump"

# Step 5: the new major on the same volume (what an update to the new version does).
podman rm -f "$c" >/dev/null; start "$PG19"
[ -z "$(counts)" ] || fail "19 did not start empty"
# Step 6: roles (the existing superuser line errors harmlessly), then restore into the empty database.
podman exec -i "$c" psql -U app -d postgres -q < "$work/roles.sql" >/dev/null 2>&1   # plain psql, as in the guide: goes on past "already exists"
sql -c "SELECT 1 FROM pg_roles WHERE rolname = 'oc_admin'" -At | grep -q 1 || fail "role not restored"
podman exec -i "$c" pg_restore -U app -d app --exit-on-error < "$work/app.pgdump" || fail "pg_restore"
counts > "$work/new.txt"
[ -s "$work/new.txt" ] || fail "no counts on 19"
cmp -s "$work/before.txt" "$work/new.txt" || fail "counts differ: $(diff "$work/before.txt" "$work/new.txt")"
[ "$(sql -At -c "SELECT tableowner FROM pg_tables WHERE schemaname = 'public'" | sort -u)" = oc_admin ] || fail "owners not kept"
echo "OK: 18 -> 19 on the same volume: counts identical ($(wc -l < "$work/new.txt") tables), owned by the app's role"

# Rollback: the 18 data was never touched.
podman rm -f "$c" >/dev/null; start "$PG18"
cmp -s "$work/before.txt" <(counts) || fail "18 data changed"
echo "OK: rollback to 18 finds its data unchanged"

# The guide's clean-up: back on 19, remove the old major's folder; 19 keeps its data.
podman rm -f "$c" >/dev/null; start "$PG19"
podman rm -f "$c" >/dev/null
podman unshare rm -rf "$(podman volume inspect "$vol" --format '{{.Mountpoint}}')/18" || fail "clean-up"
start "$PG19"
cmp -s "$work/before.txt" <(counts) || fail "19 data lost after clean-up"
[ -z "$(podman exec "$c" ls /var/lib/postgresql/18 2>/dev/null)" ] || fail "18 folder still there"
echo "OK: clean-up removed the 18 folder, 19 data intact"
echo "PASS: Postgres major rehearsal"
