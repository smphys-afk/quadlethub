#!/usr/bin/env bash
# QuadletHub vps-prep.sh: get a fresh VPS ready for the VPS path. Once, as root; safe to run again.
# It creates the unprivileged user `quadlethub` that owns every container (no sudo, no password, no
# SSH keys), and makes SSH key-only, but only for an admin who already has a key, so you are never
# locked out.
#
#   sudo bash vps-prep.sh                   # from your own sudo user
#   bash vps-prep.sh --admin NAME           # as root on a root-only VPS: also creates your sudo admin
#                                           #   NAME with root's SSH keys (you then log in as NAME)
#   sudo bash vps-prep.sh --tailscale       # also install Tailscale (then: sudo tailscale up)
#   sudo bash vps-prep.sh --dry-run         # print what it would change, change nothing
#   sudo bash vps-prep.sh --remove          # undo the firewall rules, redirect, module and fail2ban jail
#                                           #   (keeps the users, SSH setting and updates; says how to undo)
#
# Debian 13 or Ubuntu 26.04 only (Podman 5+). It never changes the SSH port.
# QH_ETC, QH_HOME_ROOT, QH_RUN, QH_KEYRINGS, QH_OS_RELEASE and QH_FAKE_UID exist only for its tests (sudo clears them).
set -euo pipefail

etc=${QH_ETC:-/etc}
run=${QH_RUN:-/run}
keyrings=${QH_KEYRINGS:-/usr/share/keyrings}
svc=quadlethub
snippet="$etc/ssh/sshd_config.d/10-quadlethub.conf"
marker="$etc/quadlethub/vps-prep.done"
die() { echo "vps-prep.sh: $1" >&2; exit "${2:-2}"; }

here=$(cd "$(dirname "$0")" && pwd)
admin="" dry=0 tailscale=0 remove=0
while [ $# -gt 0 ]; do
  case "$1" in
    --admin) admin="${2:?--admin needs a user name}"; shift 2 ;;
    --dry-run) dry=1; shift ;;
    --tailscale) tailscale=1; shift ;;
    --remove) remove=1; shift ;;
    *) die "unknown option $1 (see the top of this file)" ;;
  esac
done

# shellcheck disable=SC1090  # os-release is plain KEY=value
os_id=$(. "${QH_OS_RELEASE:-/etc/os-release}"; echo "${ID:-}:${VERSION_ID:-}")
case "$os_id" in debian:13|ubuntu:26.04) ;; *) die "needs Debian 13 or Ubuntu 26.04 (this is ${os_id%:*} ${os_id#*:}): older releases ship Podman 4" ;; esac
[ "${QH_FAKE_UID:-$(id -u)}" = 0 ] || die "this creates users and changes SSH: run it with sudo (or as root)"
[[ -z "$admin" || "$admin" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "--admin: not a valid user name: $admin"
[ "$admin" != "$svc" ] && [ "$admin" != root ] || die "--admin must be your own login, not $admin"
! systemctl is-active --quiet firewalld || die "firewalld is running: this script uses UFW (stop and disable firewalld, or open 8080,8443/tcp and 51820,21820/udp yourself)"
# shellcheck disable=SC1090  # os-release is plain KEY=value
codename=$(. "${QH_OS_RELEASE:-/etc/os-release}"; echo "${VERSION_CODENAME:-}")
f2b_filter="$etc/fail2ban/filter.d/quadlethub-pangolin.conf"
f2b_jail="$etc/fail2ban/jail.d/quadlethub-pangolin.conf"
wg_conf="$etc/modules-load.d/quadlethub-wireguard.conf"

if [ "$remove" = 1 ]; then
  # By rule, not by number: "ufw status" lists nothing while UFW is off, "show added" always does.
  # shellcheck disable=SC2086  # the rule is words on purpose
  ufw show added 2>/dev/null | sed -n "s/^ufw allow \(.*\) comment 'quadlethub-\(web\|wg\|tailscale\)'$/\1/p" |
    while read -r r; do ufw --force delete allow $r >/dev/null; done
  bash "$here/redirect.sh" --remove >/dev/null
  rm -f "$f2b_filter" "$f2b_jail" "$wg_conf" "$marker"
  systemctl is-active --quiet fail2ban && fail2ban-client reload >/dev/null || true
  echo "Removed: QuadletHub's firewall rules (SSH stays allowed), the 80/443 redirect, the wireguard module"
  echo "line and the fail2ban jail. Kept (undo by hand if you want):"
  echo "  the user $svc and its apps:  loginctl disable-linger $svc && userdel -r $svc"
  echo "  key-only SSH:                rm $snippet && systemctl reload ssh"
  echo "  automatic updates:           rm $etc/apt/apt.conf.d/20auto-upgrades"
  exit 0
fi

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
  elif [ -n "$ak" ]; then
    # Add only root's keys the admin does not have yet: the admin's own keys are never replaced.
    missing=$(grep -E '^[^#[:space:]]' "$root_keys" | grep -vxF -f "$ak" 2>/dev/null || true)
    [ -s "$ak" ] || missing=$(grep -E '^[^#[:space:]]' "$root_keys" || true)
    if [ -n "$missing" ]; then
      add_keys() { install -d -m 700 "${ak%/*}"; [ -e "$ak" ] || install -m 600 /dev/null "$ak"
        printf '%s\n' "$missing" >> "$ak"; chmod 600 "$ak"; chown -R "$admin:$admin" "${ak%/*}"; }
      act "add root's SSH keys to $admin" add_keys
    fi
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
  if [ -n "$who" ]; then echo "NOTE: kept password login: $who has no SSH key here (add one, then run this again)."
  else echo "NOTE: kept password login: run this with sudo from your own login, or with --admin NAME, to make SSH key-only."; fi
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

# --- packages ---------------------------------------------------------------------------------------
missing=()
# Podman runs the apps (rootless: passt for its network, uidmap for user ids, dbus-user-session for
# systemd --user); the rest guard the VPS.
for p in podman passt uidmap dbus-user-session ufw fail2ban unattended-upgrades nftables; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
if [ "${#missing[@]}" -gt 0 ]; then
  act "install ${missing[*]}" apt-get install -y "${missing[@]}"
fi

# --- firewall: SSH first, then Pangolin's ports --------------------------------------------------------
sshport=$(sshd -T 2>/dev/null | awk '$1 == "port" {print $2; exit}'); sshport=${sshport:-22}
rules=$(ufw show added 2>/dev/null || true)   # lists our rules even while UFW is off
allow() {   # allow "RULE WORDS" COMMENT (each rule its own comment: rerun and --remove find it by that)
  grep -q "comment '$2'\$" <<< "$rules" && return 0
  # shellcheck disable=SC2086  # the rule is words on purpose
  act "firewall: allow $1" ufw allow $1 comment "$2"
}
allow "$sshport/tcp" quadlethub-ssh
allow "8080,8443/tcp" quadlethub-web
allow "51820,21820/udp" quadlethub-wg
[ "$tailscale" = 0 ] || allow "in on tailscale0" quadlethub-tailscale
if ! ufw status 2>/dev/null | grep -q "Status: active"; then act "turn the firewall on" ufw --force enable; fi

# --- 80/443 -> 8080/8443 -------------------------------------------------------------------------------
if ! grep -qs "tcp dport 443 redirect to :8443" "$etc/quadlethub/redirect.nft"; then
  act "redirect 80/443 to 8080/8443 (redirect.sh)" bash "$here/redirect.sh" --ports 8080,8443 --user "$svc" --firewall-done
fi

# --- WireGuard (rootless Gerbil cannot load the module itself) -----------------------------------------
if [ "$(cat "$wg_conf" 2>/dev/null)" != wireguard ]; then
  wg() { mkdir -p "${wg_conf%/*}"; echo wireguard > "$wg_conf"; modprobe wireguard; }
  act "load the wireguard module now and at every boot" wg
fi

# --- fail2ban for Pangolin's login ---------------------------------------------------------------------
if ! cmp -s "$here/vps/fail2ban-pangolin-filter.conf" "$f2b_filter" || ! cmp -s "$here/vps/fail2ban-pangolin-jail.conf" "$f2b_jail"; then
  f2b() {
    install -D -m 0644 "$here/vps/fail2ban-pangolin-filter.conf" "$f2b_filter"
    install -D -m 0644 "$here/vps/fail2ban-pangolin-jail.conf" "$f2b_jail"
    systemctl enable --now fail2ban >/dev/null; fail2ban-client reload
  }
  act "fail2ban: ban an address after 5 failed Pangolin logins in 10 minutes" f2b
fi

# --- automatic security updates ------------------------------------------------------------------------
au="$etc/apt/apt.conf.d/20auto-upgrades"
want_au=$'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";'
if [ "$(cat "$au" 2>/dev/null)" != "$want_au" ]; then
  au_on() { mkdir -p "${au%/*}"; printf '%s\n' "$want_au" > "$au"; }
  act "automatic security updates" au_on
fi

# --- Tailscale (optional) ------------------------------------------------------------------------------
if [ "$tailscale" = 1 ] && ! dpkg -s tailscale >/dev/null 2>&1; then
  os=${os_id%:*}
  ts() {
    mkdir -p "$keyrings"; curl -fsSL -o "$keyrings/tailscale-archive-keyring.gpg" "https://pkgs.tailscale.com/stable/$os/$codename.noarmor.gpg"
    mkdir -p "$etc/apt/sources.list.d"
    echo "deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/$os $codename main" > "$etc/apt/sources.list.d/tailscale.list"
    apt-get update; apt-get install -y tailscale
  }
  act "install Tailscale from its own package repository" ts
  [ "$dry" = 1 ] || echo "Next: sudo tailscale up   (log in; then your devices reach this server over Tailscale)"
fi

# Last: the marker setup.sh checks. Written only after every step above succeeded (set -e stops earlier).
if [ "$dry" = 0 ]; then
  want=$(printf 'user=%s\nuid=%s\n' "$svc" "$uid")
  if [ "$(cat "$marker" 2>/dev/null)" != "$want" ]; then
    mkdir -p "${marker%/*}"; printf '%s\n' "$want" > "$marker"
  fi
fi

if [ "$changed" = 0 ]; then echo "vps-prep: nothing to change."
elif [ "$dry" = 1 ]; then echo "vps-prep: dry run, nothing changed."
else echo "vps-prep: done."; fi
