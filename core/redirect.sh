#!/usr/bin/env bash
# QuadletHub redirect.sh: clean addresses (no :8443) and DNS on port 53, without root containers.
# One time, as root. The kernel redirects connections arriving on 80/443 (and with --dns, 53) to the
# high ports your rootless Traefik (and AdGuard Home) already use. No sysctl change: other users still
# cannot open low ports. Ports are read from the units you installed. The redirect keeps the client's
# address, but rootless Podman's port forwarding into the app's network then replaces it with an
# internal Podman address, so apps do not see visitors' own addresses (with or without this script).
#
#   sudo bash redirect.sh                     # every interface
#   sudo bash redirect.sh --iface eth0        # only traffic arriving on eth0 (a LAN interface)
#   sudo bash redirect.sh --dns               # also 53 -> AdGuard Home's DNS port
#   sudo bash redirect.sh --user NAME         # whose QuadletHub install (default: the one running sudo)
#   sudo bash redirect.sh --no-dns            # a rerun keeps DNS and the interface from before; this drops DNS
#   sudo bash redirect.sh --ports 8080,8443   # the VPS path (vps-prep.sh): these high ports, no Traefik entry
#   sudo bash redirect.sh --firewall-done     # skip the "allow these ports" hint (vps-prep.sh already did it)
#   sudo bash redirect.sh --remove            # undo
#
# QH_ETC, QH_HOME, QH_SYSNET and QH_FAKE_UID exist only for its tests (sudo clears them anyway).
#
# Works from other machines and from this machine itself (web ports only for its own connections; its
# own DNS lookups are never redirected, so on the server use AdGuard's own port).
set -euo pipefail

etc=${QH_ETC:-/etc}
sysnet=${QH_SYSNET:-/sys/class/net}
unit="$etc/systemd/system/quadlethub-redirect.service"
conf="$etc/quadlethub/redirect.nft"
die() { echo "redirect.sh: $1" >&2; exit "${2:-2}"; }

[ "${QH_FAKE_UID:-$(id -u)}" = 0 ] || die "this changes the firewall: run it with sudo" 1
iface="" dns="" remove=0 user=${SUDO_USER:-} ports="" fw_done=0
while [ $# -gt 0 ]; do
  case "$1" in
    --iface) iface="${2:?--iface needs a name}"; shift 2 ;;
    --dns) dns=1; shift ;;
    --no-dns) dns=0; shift ;;
    --user) user="${2:?--user needs a name}"; shift 2 ;;
    --ports) ports="${2:?--ports needs HTTP,HTTPS}"; shift 2 ;;
    --remove) remove=1; shift ;;
    --firewall-done) fw_done=1; shift ;;   # the caller (vps-prep.sh) already opened the high ports
    *) die "unknown option $1 (see the top of this file)" ;;
  esac
done

if [ "$remove" = 1 ]; then
  systemctl disable --now quadlethub-redirect.service 2>/dev/null || true
  rm -f "$unit" "$conf"
  systemctl daemon-reload
  echo "Removed: the redirect is gone. If you ticked Clean addresses, download the Traefik entry and"
  echo "your apps again with it unticked (their addresses go back to :8443)."
  exit 0
fi

# A rerun keeps what the last run set up (DNS for the whole LAN, the interface) unless told otherwise.
if [ -f "$conf" ]; then
  if [ -z "$dns" ] && grep -q 'dport 53 ' "$conf"; then dns=kept; fi
  old_iface=$(sed -n 's/.*iifname "\([^"]*\)".*/\1/p' "$conf" | head -1)
  if [ -z "$iface" ] && [ -n "$old_iface" ]; then iface=$old_iface; echo "NOTE: kept --iface $iface from before."; fi
fi
dns=${dns:-0}

home=${QH_HOME:-}
if [ -z "$home" ] && { [ -z "$ports" ] || [ "$dns" != 0 ]; }; then
  [ -n "$user" ] || die "run it with sudo from your own user, or pass --user NAME"
  home=$(getent passwd "$user" | cut -d: -f6)
  [ -n "$home" ] || die "no user called $user"
fi
units="$home/.config/containers/systemd"
host_port() {   # host_port FILE CONTAINER_PORT -> the host port published for it
  sed -n "s/^PublishPort=\(.*:\)\{0,1\}\([0-9]\{1,5\}\):$2\(\/tcp\)\{0,1\}$/\2/p" "$1" | head -1
}
t="$units/traefik/traefik.container" http="" https=""
if [ -n "$ports" ]; then
  [[ "$ports" =~ ^([0-9]{4,5}),([0-9]{4,5})$ ]] && [ "${BASH_REMATCH[1]}" -le 65535 ] && [ "${BASH_REMATCH[2]}" -le 65535 ] ||
    die "--ports wants two high ports, HTTP,HTTPS (e.g. 8080,8443)"
  http=${BASH_REMATCH[1]} https=${BASH_REMATCH[2]}
elif [ -f "$t" ]; then
  http=$(host_port "$t" 8000) https=$(host_port "$t" 8443)
  [ -n "$http" ] && [ -n "$https" ] || die "could not read Traefik's ports from $t"
elif [ "$dns" = 0 ]; then
  die "no Traefik in $units: install the Traefik entry first (or use --dns for AdGuard Home only)"
fi
dnsport=""
a="$units/adguard-home/adguard-home.container"
if [ "$dns" = kept ]; then
  if [ -f "$a" ]; then dns=1; echo "NOTE: kept the DNS redirect from before (drop it with --no-dns)."
  else dns=0; echo "NOTE: AdGuard Home is gone, so the DNS redirect from before is dropped."; fi
fi
if [ "$dns" = 1 ]; then
  [ -f "$a" ] || die "--dns: AdGuard Home is not installed in $units"
  dnsport=$(sed -n 's/^PublishPort=\(.*:\)\{0,1\}\([0-9]\{1,5\}\):1053\/udp$/\2/p' "$a" | head -1)
  [ -n "$dnsport" ] || die "--dns: could not read AdGuard Home's DNS port from $a"
fi
[ -n "$https" ] || [ -n "$dnsport" ] || die "nothing to redirect: neither Traefik nor AdGuard Home is installed (to undo, use --remove)"
command -v nft >/dev/null || die "nft not found: install the 'nftables' package"
# Other programs already on these ports. One bound to a single address (a VPN daemon serving HTTPS on its
# own address) keeps it: the rules skip that address. One on every address would lose outside traffic.
# Lines: "<kind> <port> <family> <address> <ss line>", kind = all (every address) or one.
listeners=$(ss -ltnuHp 2>/dev/null | awk -v want=" 80 443 ${dnsport:+53 }" '$0 !~ /rootlessport|pasta|conmon/ {
  ap = $5; n = split(ap, a, ":"); p = a[n]; if (!index(want, " " p " ")) next
  addr = substr(ap, 1, length(ap) - length(p) - 1); sub(/%.*/, "", addr); gsub(/[][]/, "", addr)
  fam = index(addr, ":") ? "ip6" : "ip"
  kind = (addr == "0.0.0.0" || addr == "*" || addr == "::") ? "all" : "one"
  print kind, p, fam, addr, $0 }' || true)
declare -A keep=()
while read -r kind port fam addr _; do
  [ -n "$kind" ] || continue
  if [ "$kind" = one ]; then keep[$fam:$port]+="${keep[$fam:$port]:+, }$addr"; fi
done <<< "$listeners"
if grep -q '^all ' <<< "$listeners"; then
  echo "NOTE: these already listen on a port that will be redirected; they stop getting traffic from other machines:"
  awk '$1 == "all" { $1 = ""; $3 = ""; $4 = ""; print "  port " $2 ":" substr($0, index($0, $5) - 1) }' <<< "$listeners"
fi
if grep -q '^one ' <<< "$listeners"; then
  echo "NOTE: left alone (another program listens on that address, so it is not redirected):"
  awk '$1 == "one" { print "  " $4 " port " $2 ": " substr($0, index($0, $5)) }' <<< "$listeners"
fi
# "ip daddr != { a, b } " for the addresses other programs keep on this port, else nothing.
skip() { local k="$1:$2"; [ -z "${keep[$k]:-}" ] || printf '%s daddr != { %s } ' "$1" "${keep[$k]}"; }
match=""
if [ -n "$iface" ]; then
  [ -d "$sysnet/$iface" ] || die "no interface called $iface (see: ls /sys/class/net)"
  match="iifname \"$iface\" "
fi

tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
{
  echo "# Written by QuadletHub redirect.sh: 80/443 (and 53) -> the rootless containers' high ports."
  for fam in ip ip6; do
    echo "table $fam quadlethub"
    echo "delete table $fam quadlethub"
    echo "table $fam quadlethub {"
    echo "    chain prerouting {"
    echo "        type nat hook prerouting priority dstnat; policy accept;"
    if [ -n "$https" ]; then
      echo "        ${match}fib daddr type local $(skip $fam 80)tcp dport 80 redirect to :$http"
      echo "        ${match}fib daddr type local $(skip $fam 443)tcp dport 443 redirect to :$https"
    fi
    [ -z "$dnsport" ] || echo "        ${match}fib daddr type local $(skip $fam 53)meta l4proto { tcp, udp } th dport 53 redirect to :$dnsport"
    echo "    }"
    # Connections this machine makes to itself (a desktop that also runs the apps) never pass prerouting.
    # Web ports only: redirecting 53 here would catch the machine's own DNS lookups.
    if [ -n "$https" ]; then
      echo "    chain output {"
      echo "        type nat hook output priority -100; policy accept;"
      echo "        fib daddr type local $(skip $fam 80)tcp dport 80 redirect to :$http"
      echo "        fib daddr type local $(skip $fam 443)tcp dport 443 redirect to :$https"
      echo "    }"
    fi
    echo "}"
  done
} > "$tmp"
nft -c -f "$tmp" || die "the generated rules failed nft's check; nothing was installed"

install -d -m 0755 "$etc/quadlethub"
install -m 0644 "$tmp" "$conf"
cat > "$unit" <<'UNIT'
[Unit]
Description=QuadletHub: redirect 80/443 (and 53) to the rootless containers' high ports
After=network-pre.target nftables.service
Wants=network-pre.target
# nftables.service's "flush ruleset" (restart/reload) wipes every table: load ours again after it.
PartOf=nftables.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/quadlethub/redirect.nft
ExecStop=-/usr/sbin/nft delete table ip quadlethub
ExecStop=-/usr/sbin/nft delete table ip6 quadlethub

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable quadlethub-redirect.service >/dev/null
systemctl restart quadlethub-redirect.service
web=${https:+"80 -> $http, 443 -> $https"}
echo "Installed: ${web}${web:+${dnsport:+, }}${dnsport:+53 -> $dnsport}${iface:+ (on $iface only)}."
if [ "$fw_done" = 0 ]; then
  echo "Your firewall sees the high ports after the redirect, so allow those (if it blocks them):"
  ufw="" fwd=""
  [ -z "$https" ] || { ufw="sudo ufw allow $http,$https/tcp"; fwd="--add-port=$http/tcp --add-port=$https/tcp"; }
  [ -z "$dnsport" ] || { ufw="${ufw:+$ufw && }sudo ufw allow $dnsport"; fwd="${fwd:+$fwd }--add-port=$dnsport/tcp --add-port=$dnsport/udp"; }
  echo "  ufw:       $ufw"
  echo "  firewalld: sudo firewall-cmd --permanent $fwd && sudo firewall-cmd --reload"
fi
echo "Check: sudo nft list table ip quadlethub. Undo: sudo bash redirect.sh --remove"
