#!/usr/bin/env bash
# Quadlet syntax check: render every app (plain and behind Traefik) with its test values and
# run Quadlet's own dry-run on the result. Also checks a Volume= source containing a space.
# Usage: tests/install/quadlet-dryrun.sh
#   QH_QUADLET_IMAGE=quay.io/podman/stable:v5.0  run Quadlet from that image instead of this host
#   QH_ENGINE=docker                              engine for the image (default podman)
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
values=$root/tests/install/values
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

quadlet() { # <units-dir>  -> dry-run output, exit code of Quadlet
  if [ -n "${QH_QUADLET_IMAGE:-}" ]; then
    "${QH_ENGINE:-podman}" run --rm -e QUADLET_UNIT_DIRS=/units -v "$1:/units:ro,z" \
      "$QH_QUADLET_IMAGE" /usr/libexec/podman/quadlet -dryrun -user
  else
    QUADLET_UNIT_DIRS=$1 /usr/libexec/podman/quadlet -dryrun -user
  fi
}

check() { # <label> <units-dir>
  local out rc
  out=$(quadlet "$2" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] || grep -qiE 'converting .* failed|unsupported key' <<<"$out"; then
    echo "FAIL: $1 (quadlet exit $rc)"; grep -iE 'error|failed|unsupported' <<<"$out" | head -20
    failed=1
  else
    echo "ok: $1"
  fi
}

ids=$(node "$root/tools/changed-apps.mjs" --all | node -e 'JSON.parse(require("fs").readFileSync(0,"utf8")).forEach(i=>console.log(i))')
for id in $ids; do
  [ -f "$values/$id.json" ] || { echo "FAIL: $id has no tests/install/values/$id.json"; failed=1; continue; }
  # The same modes CI installs (tools/changed-apps.mjs): apps without a web port have nothing to route.
  read -r -a modes < <(node --input-type=module -e "
    import { loadCatalog } from '$root/tools/catalog.mjs'; import { installMatrix } from '$root/tools/changed-apps.mjs';
    const apps = (await loadCatalog('$root/catalog')).filter((a) => a.id === process.argv[1]);
    console.log([...new Set(installMatrix(apps).map((m) => m.mode))].join(' '));" "$id")
  for mode in "${modes[@]}"; do
    flags=(); [ "$mode" = traefik ] && flags=(--traefik --no-acme)
    node "$root/tools/render-cli.mjs" --app "$id" --values "$values/$id.json" --out "$work/$id-$mode" "${flags[@]}" >/dev/null ||
      { echo "FAIL: render $id ($mode)"; failed=1; continue; }
    check "$id ($mode)" "$work/$id-$mode/$id/units"
  done
done

# Users type paths like "/home/me/My Media"; Quadlet must accept a space in a Volume= source.
mkdir -p "$work/space"
printf '[Container]\nImage=docker.io/library/alpine:3\nVolume=/tmp/My Media:/data:ro,z\n' > "$work/space/space.container"
check "Volume= path with a space" "$work/space"
if [ "$failed" = 0 ]; then
  out=$(quadlet "$work/space" 2>&1)
  grep -qE '"/tmp/My( |\\x20)Media:/data' <<<"$out" || { echo "FAIL: Volume= with a space is not passed as one quoted argument:"; grep ExecStart= <<<"$out"; failed=1; }
fi

if [ "$failed" = 0 ]; then echo "PASS: quadlet dry-run"; else echo "quadlet dry-run FAILED"; exit 1; fi
