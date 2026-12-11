#!/usr/bin/env bash
# QuadletHub installer: puts this app's Quadlet units in place and starts it under rootless Podman.
#
#   ./setup.sh                    install, or update an installed app (secrets are kept)
#   ./setup.sh --yes              also replace units you edited (a .bak-<time> copy is kept)
#   ./setup.sh --kdbx FILE        also save the secrets it creates into your KeePassXC database
#   ./setup.sh --uninstall        stop and remove the units (data volumes and secrets are kept)
#   ./setup.sh --uninstall --purge   ...and delete the data volumes, networks and secrets too
#
# Exit codes: 0 ok, 2 a check failed (nothing changed), 3 you declined, 4 started but not healthy.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$here/quadlethub.env"

yes=0 uninstall=0 purge=0 kdbx=""
while [ $# -gt 0 ]; do
  case "$1" in
    --yes) yes=1 ;;
    --uninstall) uninstall=1 ;;
    --purge) purge=1 ;;
    --kdbx) kdbx=${2:?--kdbx needs a file}; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "setup.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

die() { echo "setup.sh: $1" >&2; exit "${2:-2}"; }
say() { echo "==> $*"; }

config="${XDG_CONFIG_HOME:-$HOME/.config}"
units_dir="$config/containers/systemd/$QH_APP"
dropin="$config/containers/systemd/traefik.container.d/$QH_APP.conf"
qh="$config/quadlethub"
route="$qh/traefik/dynamic/$QH_APP.yml"
app_config="$qh/$QH_APP"
manifest="$qh/apps/$QH_APP.env"
# Behind Pangolin: Newt joins the app's network (drop-in), and the app's private resources (a fragment)
# go into Newt's one blueprint file, which newt_sync rebuilds from every installed app's fragment.
newt_dropin="$config/containers/systemd/newt.container.d/$QH_APP.conf"
newt_frag="$qh/newt/apps/$QH_APP.yaml"
newt_bp="$qh/newt/blueprints/blueprint.yaml"
# Traefik reaches an app over the app's own network. A drop-in (traefik.container.d/<app>.conf) joins it
# whenever Traefik starts; a Traefik that is already running joins and leaves live instead, because a
# restart would take every site behind it offline for a few seconds.
app_net() { local f="$units_dir/$QH_APP.network" n=""; [ -f "$f" ] && n=$(sed -n 's/^NetworkName=//p' "$f" | head -1); echo "${n:-systemd-$QH_APP}"; }
traefik_running() { systemctl --user is-active --quiet traefik.service; }
# Read the whole list, then match: piping into grep -q fails under pipefail when grep stops reading first.
traefik_on() { local nets; nets=$(podman inspect traefik --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null) || return 1; [[ " $nets " == *" $1 "* ]]; }
traefik_join() { systemctl --user start "$QH_APP-network.service"; traefik_on "$1" || podman network connect "$1" traefik; }
traefik_leave() { if traefik_running && traefik_on "$1"; then podman network disconnect "$1" traefik >/dev/null 2>&1 || true; fi; }
newt_sync() {   # rebuild Newt's blueprint; sets newt_bp_changed=1 when its text changed
  local f body old
  mkdir -p "$(dirname "$newt_frag")" "$(dirname "$newt_bp")"
  body="# Written by QuadletHub setup.sh from newt/apps/*.yaml: the private resources of the apps behind Pangolin."
  if compgen -G "$qh/newt/apps/*.yaml" >/dev/null; then
    body+=$'\n'"private-resources:"
    for f in "$qh"/newt/apps/*.yaml; do body+=$'\n'"$(cat "$f")"; done
  else
    body+=$'\n'"private-resources: {}"
  fi
  old=$(cat "$newt_bp" 2>/dev/null || true)
  newt_bp_changed=0
  if [ "$old" != "$body" ]; then printf '%s\n' "$body" > "$newt_bp"; newt_bp_changed=1; fi
}
newt_running() { systemctl --user is-active --quiet newt.service; }
# Timers and their jobs (backups, heartbeats) are plain systemd user units; the list file records which
# ones this app installed, so uninstall and reinstall never touch another app's units.
sysd="$config/systemd/user"
sysd_list="$qh/apps/$QH_APP.systemd"
sysd_drop() {   # stop (a timer: disable) and remove one of this app's systemd units
  case "$1" in *.timer) systemctl --user disable --now "$1" 2>/dev/null || true ;; *) systemctl --user stop "$1" 2>/dev/null || true ;; esac
  rm -f "$sysd/$1"
}
interactive() { [ -z "${QH_NONINTERACTIVE:-}" ] && [ -t 0 ]; }
host=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')

# ---------- Homepage's QuadletHub group (catalog/homepage) ----------
# When Homepage is installed with its app list on, every installed app with a web page gets a link and a
# live status dot. Homepage joins each app's network the way Traefik does (a drop-in) and checks the app
# there directly: a container cannot reach this machine's own LAN address, and no Podman socket is used.
hp_unit="$config/containers/systemd/homepage/homepage.container"
hp_dropins="$config/containers/systemd/homepage.container.d"
hp_list="$config/quadlethub/homepage/apps.yaml"
hp_wants_list() { grep -q HOMEPAGE_FILE_QUADLETHUB_APPS "$hp_unit" 2>/dev/null; }
hp_sync() {   # rebuild the drop-ins and the list from the installed apps' manifests
  hp_wants_list || return 0
  local m items
  mkdir -p "$hp_dropins" "$(dirname "$hp_list")"
  rm -f "$hp_dropins"/*.conf
  items=$(for m in "$config"/quadlethub/apps/*.env; do
    [ -f "$m" ] || continue
    # shellcheck disable=SC1090  # an installed app's manifest, written by setup.sh
    ( . "$m"
      [ -n "${QH_MONITOR:-}" ] && [ "$QH_APP" != homepage ] || exit 0
      printf '[Container]\nNetwork=%s.network\n' "$QH_APP" > "$hp_dropins/$QH_APP.conf"
      y() { printf '"%s"' "$(printf %s "$1" | sed 's/[\\"]/\\&/g')"; }
      printf '    - %s:\n        href: %s\n        description: %s\n        siteMonitor: %s\n' \
        "$(y "$QH_NAME")" "$(y "${QH_URL//__HOST__/${host:-localhost}}")" "$(y "${QH_DESCRIPTION:-}")" "$(y "$QH_MONITOR")" )
  done)
  # Written in place (same file), because Homepage has this very file mounted.
  if [ -n "$items" ]; then printf -- '- QuadletHub:\n%s\n' "$items" > "$hp_list"; else : > "$hp_list"; fi
}

# ---------- checks (nothing is changed before these pass) ----------
[ "${QH_FAKE_UID:-$(id -u)}" != 0 ] || die "run this as your normal user, not root or sudo: QuadletHub installs rootless Podman units"
command -v podman >/dev/null || die "Podman is not installed; see the QuadletHub docs, 'Install Podman'"
ver=$(podman version --format '{{.Client.Version}}' 2>/dev/null || echo 0)
[ "${ver%%.*}" -ge 5 ] 2>/dev/null || die "Podman 5 or newer is needed, this machine has $ver; see the QuadletHub docs, 'Install Podman'"
systemctl --user show-environment >/dev/null 2>&1 ||
  die "no systemd user session; log in as this user directly (ssh or console), not through su or sudo"

if [ "$uninstall" = 1 ]; then
  say "Removing $QH_NAME"
  # Stop every unit Quadlet generated for this app, not only the main service: the
  # -network/-volume/-pod units stay "active (exited)" otherwise, and a later reinstall
  # would skip recreating what --purge deleted.
  units=("$QH_SERVICE.service") vols=() nets=() net=$(app_net)
  for f in "$units_dir"/*; do
    [ -f "$f" ] || continue
    base=$(basename "$f"); base=${base%.*}
    case "$f" in
      *.container) units+=("$base.service") ;;
      *.network|*.volume|*.pod) units+=("$base-${f##*.}.service") ;;
    esac
  done
  # Traefik first lets go of the app: the drop-in makes Traefik's unit Require the app's network unit, so
  # stopping that unit while the drop-in is loaded would stop Traefik, and every site with it.
  if [ -f "$dropin" ]; then rm -f "$dropin" "$route"; systemctl --user daemon-reload; traefik_leave "$net"; fi
  # Newt likewise (behind Pangolin): its drop-in makes newt.service Require the app's network unit. The
  # resource leaves the blueprint and a running Newt restarts without the network, before anything stops.
  if [ -e "$newt_dropin" ] || [ -e "$newt_frag" ]; then
    newt_was=0; newt_running && newt_was=1
    rm -f "$newt_dropin" "$newt_frag"; newt_sync; systemctl --user daemon-reload
    if [ "$newt_was" = 1 ]; then systemctl --user restart newt.service || true; fi
  fi
  # One by one: a single unit that is not loaded (a pod app's service name is the pod's host name, not
  # a unit) makes one combined "systemctl stop" fail and stop nothing at all.
  for u in "${units[@]}"; do systemctl --user stop "$u" 2>/dev/null || true; done
  for f in "$units_dir"/*.volume "$units_dir"/*.network; do
    [ -f "$f" ] || continue
    base=$(basename "$f"); base=${base%.*}
    named=$(sed -n 's/^\(VolumeName\|NetworkName\)=//p' "$f" | head -1)
    case "$f" in *.volume) vols+=("${named:-systemd-$base}") ;; *) nets+=("${named:-systemd-$base}") ;; esac
  done
  if [ "$QH_APP" = traefik ]; then
    # dynamic/ holds the routes of the apps still installed behind Traefik: keep it, so a
    # reinstalled Traefik serves them again. Remove only the files this download installed.
    rm -rf "$units_dir"
    for f in "$here"/config/*; do [ -e "$f" ] && rm -f "$app_config/$(basename "$f")"; done
  else
    rm -rf "$units_dir" "$app_config"
  fi
  if [ -f "$sysd_list" ]; then while read -r n; do [ -n "$n" ] && sysd_drop "$n"; done < "$sysd_list"; fi
  rm -f "$dropin" "$route" "$manifest" "$sysd_list"
  had_hp=0; [ -f "$hp_dropins/$QH_APP.conf" ] && had_hp=1
  [ "$QH_APP" = homepage ] && rm -rf "$hp_dropins"
  [ "$had_hp" = 1 ] && hp_sync
  systemctl --user daemon-reload
  # A unit that failed while stopping stays listed as "failed" (not-found) after its file is gone.
  for u in "${units[@]}"; do systemctl --user reset-failed "$u" 2>/dev/null || true; done
  # The last app behind Traefik leaves an empty drop-in folder.
  rmdir "$(dirname "$dropin")" 2>/dev/null || true
  # Homepage lets go of the app's network before --purge deletes it.
  [ "$had_hp" = 1 ] && systemctl --user restart homepage.service || true
  if [ "$purge" = 1 ]; then
    for v in "${vols[@]}"; do podman volume rm -f "$v" >/dev/null 2>&1 || true; done
    for n in "${nets[@]}"; do podman network rm -f "$n" >/dev/null 2>&1 || true; done
    for s in ${QH_SECRETS_GEN:-} ${QH_SECRETS_ASK:-}; do podman secret rm "${s%%:*}" >/dev/null 2>&1 || true; done
    say "Removed, including its data and secrets."
  else
    say "Removed. Data volumes and secrets are kept; --uninstall --purge deletes them too."
  fi
  exit 0
fi

if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || echo no)" != yes ]; then
  echo "NOTE: lingering is off, so $QH_NAME stops when you log out and won't start at boot."
  echo "      Fix once, in your own terminal:  sudo loginctl enable-linger $USER"
fi
mem_kb=$(awk '/^MemTotal:/ {print $2}' "${QH_MEMINFO:-/proc/meminfo}" 2>/dev/null || echo 0)
if [ "${QH_MIN_RAM_MB:-0}" -gt 0 ] && [ "$((mem_kb / 1024))" -lt "$QH_MIN_RAM_MB" ]; then
  echo "NOTE: $QH_NAME wants at least ${QH_MIN_RAM_MB} MB of RAM; this machine has $((mem_kb / 1024)) MB."
fi

if [ "${QH_PANGOLIN:-0}" = 1 ]; then
  systemctl --user cat newt.service >/dev/null 2>&1 ||
    die "this download is set up for Pangolin: install the Newt entry first (or download again with 'Behind Pangolin' off)"
fi

# A VPS entry (the VPS path) needs the one-time root step first, run for this very user.
if [ "${QH_VPS:-0}" = 1 ]; then
  prep="${QH_ETC:-/etc}/quadlethub/vps-prep.done"
  prep_user=$(sed -n 's/^user=//p' "$prep" 2>/dev/null || true)
  [ -n "$prep_user" ] || die "run vps-prep.sh first, as root: sudo bash vps-prep.sh (it is in this folder; see the README)"
  [ "$prep_user" = "$(id -un)" ] ||
    die "vps-prep.sh set this VPS up for the user $prep_user; run this as that user: sudo -u $prep_user -H env XDG_RUNTIME_DIR=/run/user/\$(id -u $prep_user) ./setup.sh"
fi

if [ "$QH_TRAEFIK" = 1 ] && [ "$QH_APP" != traefik ]; then
  systemctl --user cat traefik.service >/dev/null 2>&1 ||
    die "this download is set up for Traefik: install the Traefik entry first (or download again with 'Use Traefik' off)"
fi

if ! systemctl --user is-active --quiet "$QH_SERVICE.service"; then
  listeners=$(ss -Htlnup 2>/dev/null || true)
  for p in ${QH_PORT:-} ${QH_EXTRA_PORTS:-}; do
    port=${p%%/*}
    line=$(grep -E "[:.]${port}[[:space:]]" <<<"$listeners" | head -1 || true)
    if [ -n "$line" ]; then
      who=$(sed -n 's/.*users:(("\([^"]*\)".*/\1/p' <<<"$line")
      die "port $port is already in use${who:+ by $who}. Stop that (often the old Docker container), or download again with another port."
    fi
  done
fi

# ---------- what goes where ----------
# Units may say __HOST__ where this machine's LAN address belongs (e.g. a start-page link): staged
# copies get the address, so the comparison and install below see the final text.
units_src="$here/units"
if grep -q __HOST__ "$here"/units/* 2>/dev/null; then
  stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
  cp "$here"/units/* "$stage"/
  sed -i "s/__HOST__/${host:-localhost}/g" "$stage"/*
  units_src=$stage
fi
pairs=()   # "source|destination"
for f in "$units_src"/*; do [ -e "$f" ] && pairs+=("$f|$units_dir/$(basename "$f")"); done
if [ -d "$here/config" ]; then
  for f in "$here"/config/*; do pairs+=("$f|$app_config/$(basename "$f")"); done
fi
if [ -d "$here/systemd" ]; then
  for f in "$here"/systemd/*; do pairs+=("$f|$sysd/$(basename "$f")"); done
fi
if [ -d "$here/newt/blueprints" ]; then
  pairs+=("$here/newt/newt.container.d/$QH_APP.conf|$newt_dropin" "$here/newt/blueprints/$QH_APP.yaml|$newt_frag")
fi
if [ -d "$here/traefik/dynamic" ]; then
  pairs+=("$here/traefik/traefik.container.d/$QH_APP.conf|$dropin" "$here/traefik/dynamic/$QH_APP.yml|$route")
fi

changed=()
for pr in "${pairs[@]}"; do
  src=${pr%%|*} dst=${pr#*|}
  if [ -f "$dst" ] && ! cmp -s "$src" "$dst"; then changed+=("$dst"); fi
done
if [ "${#changed[@]}" -gt 0 ] && [ "$yes" = 0 ]; then
  echo "These installed files differ from this download (you or an older version changed them):"
  printf '  %s\n' "${changed[@]}"
  if interactive; then
    read -r -p "Replace them? A .bak copy of each is kept. [y/N] " a
    [ "$a" = y ] || [ "$a" = Y ] || die "nothing changed" 3
  else
    die "nothing changed; run again with --yes to replace them (a .bak copy of each is kept)" 3
  fi
fi

# ---------- download the images first (nothing is changed if this fails) ----------
# A registry connection can stall for many minutes on one layer while a fresh one is fast, and
# podman does not notice. So each attempt is capped, and the cap grows (90 s, 180 s, ...): a stall
# is cut off quickly while a big, slow-but-moving layer gets longer on later tries.
pull_image() {
  local n=1 tries=${QH_PULL_TRIES:-5} base=${QH_PULL_TIMEOUT:-90}
  while :; do
    timeout --kill-after=10 "$((base * n))" podman pull --quiet "$1" >/dev/null 2>&1 && return 0
    [ "$n" -ge "$tries" ] && return 1
    n=$((n + 1))
    echo "    download of $1 failed or stalled; retrying (attempt $n of $tries)"
  done
}
# Units and scripts that run a container (backups) both name their images; pull them all first.
images=$( { cat "$here"/units/*.container "$here"/config/* 2>/dev/null || true; } | sed -n 's/^Image=//p' | sort -u)
if [ -n "$images" ]; then
  say "Downloading images (this can take a while the first time)"
  while IFS= read -r img; do
    pull_image "$img" || die "could not download $img. Check the internet connection and run ./setup.sh again; nothing was changed."
  done <<<"$images"
fi

# ---------- Quadlet must accept the units before they are installed ----------
quadlet=${QH_QUADLET:-$(command -v quadlet 2>/dev/null || true)}
for c in /usr/libexec/podman/quadlet /usr/lib/podman/quadlet; do [ -n "$quadlet" ] || { [ -x "$c" ] && quadlet=$c; }; done
if [ ! -d "$units_src" ]; then
  :   # an entry with no containers of its own (backups): nothing for Quadlet to check
elif [ -n "$quadlet" ]; then
  pre=$(mktemp -d)
  cp "$units_src"/* "$pre"/
  if ! out=$(QUADLET_UNIT_DIRS="$pre" "$quadlet" -user -dryrun 2>&1 >/dev/null); then
    rm -rf "$pre"
    die "Quadlet rejects these units, so nothing was installed:
$(grep -E 'converting|error' <<<"$out" | sed "s|$pre/||g")
Please report this at https://github.com/smphys-afk/quadlethub/issues"
  fi
  rm -rf "$pre"
else
  echo "NOTE: Quadlet's generator was not found, so the units are installed without checking them first."
fi

# ---------- KeePassXC (checked before anything is created) ----------
kp=${QH_KEEPASSXC_CLI:-keepassxc-cli}
master=""
if [ -n "$kdbx" ]; then
  command -v "$kp" >/dev/null 2>&1 || die "--kdbx: keepassxc-cli not found (install KeePassXC, or run without --kdbx)"
  [ -f "$kdbx" ] || die "--kdbx: no database at $kdbx"
  if [ -n "${QH_KDBX_PASSWORD:-}" ]; then master=$QH_KDBX_PASSWORD   # tests only
  elif interactive; then read -r -s -p "KeePassXC master password for $kdbx: " master; echo
  else die "--kdbx needs a terminal to ask for the database password"; fi
  printf '%s\n' "$master" | "$kp" ls -q "$kdbx" >/dev/null 2>&1 || die "--kdbx: could not open $kdbx (wrong password?)"
fi

# ---------- secrets ----------
created=()
declare -A newval=()
for spec in ${QH_SECRETS_GEN:-}; do
  # name:length or name:length:hex (for keys an app wants as hex)
  name=${spec%%:*} len=${spec#*:} chars='A-Za-z0-9'
  case "$len" in *:hex) len=${len%:hex} chars='a-f0-9' ;; esac
  podman secret exists "$name" && continue
  value=$(set +o pipefail; LC_ALL=C tr -dc "$chars" </dev/urandom 2>/dev/null | head -c "$len")
  printf '%s' "$value" | podman secret create "$name" - >/dev/null
  created+=("$name"); newval[$name]=$value
  unset value
done
optional=" ${QH_SECRETS_OPTIONAL:-} "
for name in ${QH_SECRETS_ASK:-}; do
  podman secret exists "$name" && continue
  is_optional=0; [[ "$optional" == *" $name "* ]] && is_optional=1
  envname="QH_SECRET_${name//-/_}"   # variable names use "_" where the secret name has "-"
  if [ -n "${!envname:-}" ]; then
    value=${!envname}
  elif interactive; then
    prompt="QH_PROMPT_${name//-/_}"
    read -r -s -p "${!prompt:-$name}: " value; echo
  elif [ "$is_optional" = 1 ]; then
    value=""
  else
    die "secret $name is needed; run setup.sh in a terminal so it can ask for it"
  fi
  if [ -z "$value" ] && [ "$is_optional" = 1 ]; then echo "NOTE: $name left empty (optional); run ./setup.sh again to add it later."; continue; fi
  [ -n "$value" ] || die "secret $name was empty; nothing installed"
  printf '%s' "$value" | podman secret create "$name" - >/dev/null
  created+=("$name"); newval[$name]=$value
  unset value
done
[ "${#created[@]}" -eq 0 ] || say "Created Podman secrets: ${created[*]} (see one with: podman secret inspect --showsecret NAME)"

if [ -n "$kdbx" ] && [ "${#created[@]}" -gt 0 ]; then
  printf '%s\n' "$master" | "$kp" mkdir -q "$kdbx" QuadletHub >/dev/null 2>&1 || true
  printf '%s\n' "$master" | "$kp" mkdir -q "$kdbx" "QuadletHub/$QH_APP" >/dev/null 2>&1 || true
  missed=()
  for name in "${created[@]}"; do
    printf '%s\n%s\n' "$master" "${newval[$name]}" | "$kp" add -q -p "$kdbx" "QuadletHub/$QH_APP/$name" >/dev/null 2>&1 ||
      missed+=("$name")
  done
  if [ "${#missed[@]}" -gt 0 ]; then
    echo "NOTE: could not save to KeePassXC: ${missed[*]}. Recover each with: podman secret inspect --showsecret NAME"
  else
    say "Saved ${#created[@]} secret(s) in $kdbx under QuadletHub/$QH_APP"
  fi
fi
unset master newval

# Some apps need a one-time step before their first start (e.g. AdGuard Home's setup page, which
# setup.sh fills in for you). The app's own script does nothing when it is already done. It runs
# before anything is installed (it reads this download's units), so if it fails nothing is installed
# and a reboot cannot start a half-set-up app. Secrets made above stay; a rerun reuses them.
if [ -f "$here/config/first-run.sh" ]; then
  QH_APP=$QH_APP QH_UNITS="$here/units" bash "$here/config/first-run.sh" ||
    die "first-run step failed, so nothing was installed. Run ./setup.sh again; if it fails again, see the README" 4
fi

# ---------- install ----------
stamp=$(date +%Y%m%d%H%M%S)
# A reinstall may have fewer parts than before (a member unticked, Traefik turned off): stop and remove
# what this download no longer has, or the old unit keeps running and the old route stays live.
# One by one, like --uninstall: a unit that is not loaded must not stop the others being stopped.
for f in "$units_dir"/*.container "$units_dir"/*.pod "$units_dir"/*.network "$units_dir"/*.volume; do
  [ -f "$f" ] && [ ! -e "$units_src/$(basename "$f")" ] || continue
  base=$(basename "$f"); base=${base%.*}
  case "$f" in *.container) u="$base.service" ;; *) u="$base-${f##*.}.service" ;; esac
  systemctl --user stop "$u" 2>/dev/null || true
  rm -f "$f"; say "Removed $(basename "$f") (not in this download)"
done
if [ -f "$sysd_list" ]; then
  while read -r n; do [ -n "$n" ] && [ ! -e "$here/systemd/$n" ] && { sysd_drop "$n"; say "Removed $n (not in this download)"; }; done < "$sysd_list"
fi
traefik_dropped=0
if [ ! -d "$here/traefik/dynamic" ] && { [ -e "$dropin" ] || [ -e "$route" ]; }; then
  rm -f "$dropin" "$route"; traefik_dropped=1; say "Removed $QH_NAME's Traefik route (Traefik is off in this download)"
fi
newt_dropped=0
if [ ! -d "$here/newt/blueprints" ] && { [ -e "$newt_dropin" ] || [ -e "$newt_frag" ]; }; then
  rm -f "$newt_dropin" "$newt_frag"; newt_dropped=1; say "Removed $QH_NAME's Pangolin resource (Pangolin is off in this download)"
fi
newt_old=$(cat "$newt_dropin" 2>/dev/null || true)
for pr in "${pairs[@]}"; do
  src=${pr%%|*} dst=${pr#*|}
  mkdir -p "$(dirname "$dst")"
  if [ -f "$dst" ] && ! cmp -s "$src" "$dst"; then cp -p "$dst" "$dst.bak-$stamp"; fi
  cp "$src" "$dst"
done
mkdir -p "$(dirname "$manifest")"
cp "$here/quadlethub.env" "$manifest"
if [ -d "$here/systemd" ]; then (cd "$here/systemd" && ls -1) > "$sysd_list"; else rm -f "$sysd_list"; fi
# Traefik mounts dynamic/ (one route file per app); it must exist before the first start.
[ "$QH_APP" = traefik ] && mkdir -p "$qh/traefik/dynamic"
# Newt mounts blueprints/ and reads blueprint.yaml in it: rebuilt now (its own install: an empty one).
newt_restart=0
if [ "$QH_APP" = newt ] || [ -d "$here/newt/blueprints" ] || [ "$newt_dropped" = 1 ]; then
  newt_sync
  if [ "$QH_APP" != newt ] && { [ "$newt_bp_changed" = 1 ] || [ "$newt_old" != "$(cat "$newt_dropin" 2>/dev/null || true)" ]; }; then newt_restart=1; fi
fi

# Homepage's list: refreshed when Homepage itself is installed, or when an app joins an installed Homepage.
hp_join=0
if [ "$QH_APP" = homepage ]; then hp_sync
elif [ -n "${QH_MONITOR:-}" ] && hp_wants_list; then hp_sync; hp_join=1; fi

say "Starting $QH_NAME"
# A unit that will not start: say which and where to look; a rerun after the fix finishes the install.
start_failed() {
  die "$QH_NAME did not start ($*). Look at: journalctl --user$(printf ' -u %s' "$@") -n 50
Fix what it says, then run ./setup.sh again." 4
}
systemctl --user daemon-reload
if [ -d "$here/traefik/dynamic" ]; then
  if traefik_running; then traefik_join "$(app_net)"; else systemctl --user restart traefik.service || start_failed traefik.service; fi
elif [ "$traefik_dropped" = 1 ]; then traefik_leave "$(app_net)"; fi
# Newt applies a changed blueprint or network drop-in on restart (a few seconds without the tunnel).
if [ "$newt_restart" = 1 ]; then
  if [ "$newt_dropped" = 1 ] && ! newt_running; then :; else systemctl --user restart newt.service || start_failed newt.service; fi
fi
if [ "$hp_join" = 1 ]; then systemctl --user restart homepage.service || start_failed homepage.service; fi
# Every container of the app restarts, in one call so systemd keeps their After= order. Pod members
# are never restarted one by one (restarting the pod under them makes members that Require each other
# fail as "dependency"): stop the members, restart the pod, start the members together.
pods=() members=() others=()
for f in "$here"/units/*.pod; do [ -f "$f" ] && pods+=("$(basename "$f" .pod)-pod.service"); done
for f in "$here"/units/*.container; do
  [ -f "$f" ] || continue
  if grep -q '^Pod=' "$f"; then members+=("$(basename "$f" .container).service")
  else others+=("$(basename "$f" .container).service"); fi
done
if [ "${#pods[@]}" -gt 0 ]; then
  [ "${#members[@]}" -gt 0 ] && systemctl --user stop "${members[@]}"
  systemctl --user restart "${pods[@]}" || start_failed "${pods[@]}"
  if [ "${#members[@]}" -gt 0 ]; then systemctl --user start "${members[@]}" || start_failed "${members[@]}"; fi
fi
if [ "${#others[@]}" -gt 0 ]; then systemctl --user restart "${others[@]}" || start_failed "${others[@]}"; fi
# Timers start after the app they work on.
for f in "$here"/systemd/*.timer; do [ -f "$f" ] && systemctl --user enable --now "$(basename "$f")"; done

# ---------- health ----------
healthy() {
  case "$QH_HEALTH" in
    http)
      if [ "${QH_PANGOLIN:-0}" = 1 ]; then
        # No published port: ask from inside Newt, over the app's own network.
        body=$(podman exec newt wget -q -O - -T 5 "$QH_MONITOR" 2>/dev/null) && code=200 || code=000
        if [ "$code" = 200 ] && [ -n "${QH_HEALTH_EXPECT:-}" ] && ! grep -qF -- "$QH_HEALTH_EXPECT" <<< "$body"; then code=000; fi
      elif [ "$QH_TRAEFIK" = 1 ] && [ "$QH_APP" != traefik ]; then
        body=$(mktemp)
        code=$(curl -sk -o "$body" -w '%{http_code}' --max-time 5 --resolve "$QH_HOSTNAME:$QH_HTTPS_PORT:127.0.0.1" \
          "https://$QH_HOSTNAME:$QH_HTTPS_PORT$QH_HEALTH_PATH" || true)
        # Traefik's own 404 means it has not loaded this app's route yet: not an answer from the app.
        if [ "$code" = 404 ] && [ "$(cat "$body")" = "404 page not found" ]; then code=000; fi
        if [ -n "${QH_HEALTH_EXPECT:-}" ] && ! grep -qF -- "$QH_HEALTH_EXPECT" "$body"; then code=000; fi
        rm -f "$body"
      else
        body=$(mktemp)
        code=$(curl -s -o "$body" -w '%{http_code}' --max-time 5 "http://127.0.0.1:$QH_PORT$QH_HEALTH_PATH" || true)
        # Some apps answer 200 from a temporary startup page first: then the page must also say the word.
        if [ -n "${QH_HEALTH_EXPECT:-}" ] && ! grep -qF -- "$QH_HEALTH_EXPECT" "$body"; then code=000; fi
        rm -f "$body"
      fi
      [ -n "$code" ] && [ "$code" != 000 ] && [ "$code" -lt 500 ] ;;
    container) podman healthcheck run "$QH_SERVICE" >/dev/null 2>&1 ;;
    # No web page (backups): the entry's own check, e.g. "the backup target answers".
    # Its words are kept: if it never passes, they are the reason (it does not run under systemd).
    check) check_said=$(QH_APP=$QH_APP bash "$app_config/check.sh" 2>&1) ;;
    *) systemctl --user is-active --quiet "$QH_SERVICE.service" ;;
  esac
}
deadline=$((SECONDS + ${QH_HEALTH_TIMEOUT:-180}))
until healthy; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    [ "$QH_HEALTH" = check ] && die "$QH_NAME's check did not pass. It said:
$(tail -n 8 <<< "${check_said:-(nothing)}")" 4
    die "$QH_NAME started but is not answering yet. Look at: journalctl --user -u $QH_SERVICE.service -n 50" 4
  fi
  sleep 1
done

# An entry may ship config/post-start.sh: one step that needs the running app (Pangolin: swap the test
# certificate for the real one). Same contract as first-run.sh; the units stay installed if it fails.
if [ -f "$here/config/post-start.sh" ]; then
  QH_APP=$QH_APP QH_UNITS="$here/units" bash "$here/config/post-start.sh" ||
    die "$QH_NAME is installed and running, but its after-start step failed. Run ./setup.sh again; if it fails again, see the README" 4
fi

url=${QH_URL//__HOST__/${host:-localhost}}
say "$QH_NAME is running.${url:+ Open $url}"
if [ -n "${QH_NEXT:-}" ]; then say "Next: $QH_NEXT"; fi
