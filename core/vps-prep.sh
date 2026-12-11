#!/usr/bin/env bash
# QuadletHub vps-prep.sh: get a fresh VPS ready for the VPS path. Once, as root; safe to run again.
# It creates the unprivileged user `quadlethub` that owns every container (no sudo, no password, no
# SSH keys), and makes SSH key-only, but only for an admin who already has a key, so you are never
# locked out.
#
#   sudo bash vps-prep.sh                   # from your own sudo user
#   bash vps-prep.sh --admin NAME           # as root on a root-only VPS: also creates your sudo admin
#                                           #   NAME with root's SSH keys (you then log in as NAME)
#   sudo bash vps-prep.sh --dry-run         # print what it would change, change nothing
#
# Debian 13 or Ubuntu 26.04 only (Podman 5+). It never changes the SSH port.
# QH_ETC, QH_HOME_ROOT, QH_RUN, QH_OS_RELEASE and QH_FAKE_UID exist only for its tests (sudo clears them).
set -euo pipefail

etc=${QH_ETC:-/etc}
run=${QH_RUN:-/run}
svc=quadlethub
snippet="$etc/ssh/sshd_config.d/10-quadlethub.conf"
marker="$etc/quadlethub/vps-prep.done"
die() { echo "vps-prep.sh: $1" >&2; exit "${2:-2}"; }

admin="" dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --admin) admin="${2:?--admin needs a user name}"; shift 2 ;;
    --dry-run) dry=1; shift ;;
    *) die "unknown option $1 (see the top of this file)" ;;
  esac
done

# shellcheck disable=SC1090  # os-release is plain KEY=value
os_id=$(. "${QH_OS_RELEASE:-/etc/os-release}"; echo "${ID:-}:${VERSION_ID:-}")
case "$os_id" in debian:13|ubuntu:26.04) ;; *) die "needs Debian 13 or Ubuntu 26.04 (this is ${os_id%:*} ${os_id#*:}): older releases ship Podman 4" ;; esac
[ "${QH_FAKE_UID:-$(id -u)}" = 0 ] || die "this creates users and changes SSH: run it with sudo (or as root)"
[[ -z "$admin" || "$admin" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "--admin: not a valid user name: $admin"
[ "$admin" != "$svc" ] && [ "$admin" != root ] || die "--admin must be your own login, not $admin"

changed=0
act() {   # act "what, in words" command...: run it (or, with --dry-run, only say it)
  local what=$1; shift; changed=1
  if [ "$dry" = 1 ]; then echo "would: $what"; else echo "==> $what"; "$@"; fi
}
exists() { getent passwd "$1" >/dev/null; }
home_of() { getent passwd "$1" | cut -d: -f6; }
privileged() { id -nG "$1" | tr ' ' '\n' | grep -Eqx 'sudo|wheel|admin|adm'; }

# --- the service user -------------------------------------------------------------------------------
if exists "$svc"; then
  privileged "$svc" && die "$svc is in a privileged group; remove it (gpasswd -d $svc GROUP) and run again"
else
  act "create user $svc (no sudo, no password, no SSH keys)" useradd --create-home --shell /bin/bash --comment "QuadletHub apps" "$svc"
  act "lock $svc's password" passwd -l "$svc"
fi

next_subid() {   # first free start after every existing range, at least 100000
  awk -F: 'BEGIN{m=100000} NF>=3 {e=$2+$3; if (e>m) m=e} END{print m}' "$etc/subuid" "$etc/subgid" 2>/dev/null || echo 100000
}
if ! grep -q "^$svc:" "$etc/subuid" 2>/dev/null || ! grep -q "^$svc:" "$etc/subgid" 2>/dev/null; then
  s=$(next_subid); e=$((s + 65535))
  act "give $svc the user id range $s-$e (rootless Podman needs one)" usermod --add-subuids "$s-$e" --add-subgids "$s-$e" "$svc"
fi

if [ "$dry" = 1 ]; then
  exists "$svc" || echo "would: keep $svc's services running without a login (linger)"
elif [ "$(loginctl show-user "$svc" -p Linger --value 2>/dev/null || true)" != yes ]; then
  act "keep $svc's services running without a login (linger)" loginctl enable-linger "$svc"
fi

if [ "$dry" = 0 ]; then
  uid=$(id -u "$svc")
  for _ in $(seq 15); do [ -d "$run/user/$uid" ] && break; sleep 1; done
  [ -d "$run/user/$uid" ] || die "the user manager for $svc did not start (loginctl enable-linger $svc)" 1
  want=$(printf 'user=%s\nuid=%s\n' "$svc" "$uid")
  if [ "$(cat "$marker" 2>/dev/null)" != "$want" ]; then
    mkdir -p "${marker%/*}"; printf '%s\n' "$want" > "$marker"
  fi
fi

# --- your admin login -------------------------------------------------------------------------------
who=${admin:-${SUDO_USER:-}}
if [ -n "$admin" ] && ! exists "$admin"; then
  act "create admin $admin (sudo)" useradd --create-home --shell /bin/bash -G sudo "$admin"
  if [ "$dry" = 0 ]; then
    echo "Set a password for $admin (sudo asks for it):"
    passwd "$admin" || echo "WARNING: no password set; run: passwd $admin"
  fi
fi

keys_of() { local h; h=$(home_of "$1") || return 0; [ -n "$h" ] && echo "$h/.ssh/authorized_keys"; }
root_keys=$(keys_of root)
if [ -n "$admin" ] && [ -s "$root_keys" ]; then
  ak=$(keys_of "$admin")
  if [ "$dry" = 1 ] && [ -z "$ak" ]; then echo "would: copy root's SSH keys to $admin"
  elif [ -n "$ak" ] && ! cmp -s "$root_keys" "$ak"; then
    copy_keys() { install -d -m 700 "${ak%/*}"; install -m 600 "$root_keys" "$ak"; chown -R "$admin:$admin" "${ak%/*}"; }
    act "copy root's SSH keys to $admin" copy_keys
  fi
fi

# --- SSH: key-only, only when the person logging in has a key ---------------------------------------
want_snip=$'# QuadletHub vps-prep.sh: keys only. Remove this file and reload ssh to undo.\nPermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no'
has_key=0
if [ -n "$who" ]; then
  k=$(keys_of "$who"); { [ -n "$k" ] && [ -s "$k" ]; } && has_key=1
  [ "$dry" = 1 ] && [ -n "$admin" ] && [ -s "$root_keys" ] && has_key=1
fi
if [ "$has_key" = 0 ]; then
  echo "NOTE: kept password login: ${who:-no admin user} has no SSH key here (add one, then run this again)."
elif ! grep -Eqs '^[[:space:]]*Include[[:space:]].*sshd_config\.d' "$etc/ssh/sshd_config"; then
  echo "NOTE: SSH left alone: $etc/ssh/sshd_config does not include sshd_config.d/*.conf."
elif [ "$(cat "$snippet" 2>/dev/null)" != "$want_snip" ]; then
  harden() {
    printf '%s\n' "$want_snip" > "$snippet"
    if ! sshd -t; then rm -f "$snippet"; die "sshd rejected the new setting; nothing changed" 1; fi
    systemctl reload ssh
  }
  act "SSH: keys only, root by key only (checked with sshd -t first)" harden
fi

if [ "$changed" = 0 ]; then echo "vps-prep: nothing to change."
elif [ "$dry" = 1 ]; then echo "vps-prep: dry run, nothing changed."
else echo "vps-prep: done."; fi
