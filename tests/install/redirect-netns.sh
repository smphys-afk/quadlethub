#!/usr/bin/env bash
# Real check of redirect.sh's rules, no root needed: a rootless "server" container (its own network
# namespace, NET_ADMIN there only) loads the generated rules twice (a rerun must leave one table) and
# listens on 8443, 8000 and 1053/udp; a "client" container connects to it on 443, 80 and 53/udp.
# Run: bash tests/install/redirect-netns.sh
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d); net="qh-redirect-test-$$"
cleanup() { podman rm -f "$net-srv" >/dev/null 2>&1 || true; podman network rm -f "$net" >/dev/null 2>&1 || true; rm -rf "$T"; }
trap cleanup EXIT
# Rules from redirect.sh itself (fake root, fake /etc, fake installed units; nft check runs for real below).
u="$T/home/.config/containers/systemd"; mkdir -p "$u/traefik" "$u/adguard-home" "$T/etc/systemd/system" "$T/bin"
printf 'PublishPort=8000:8000\nPublishPort=8443:8443\n' > "$u/traefik/traefik.container"
printf 'PublishPort=1053:1053/udp\nPublishPort=1053:1053/tcp\n' > "$u/adguard-home/adguard-home.container"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/nft"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl"; chmod 755 "$T/bin/"*
PATH="$T/bin:$PATH" QH_FAKE_UID=0 QH_ETC="$T/etc" QH_HOME="$T/home" bash "$ROOT/core/redirect.sh" --dns >/dev/null
cp "$T/etc/quadlethub/redirect.nft" "$T/rules.nft"

img=docker.io/library/debian:13-slim
podman network create "$net" >/dev/null
podman run -d --name "$net-srv" --network "$net" --cap-add NET_ADMIN -v "$T/rules.nft:/rules.nft:ro,Z" "$img" sh -c '
  apt-get update -qq >/dev/null && apt-get install -y -qq nftables python3 >/dev/null
  nft -c -f /rules.nft && nft -f /rules.nft && nft -f /rules.nft
  [ "$(nft list tables | grep -c quadlethub)" = 2 ] || { echo "rerun did not replace the tables"; exit 1; }
  python3 -c "
import socket, threading
def tcp(p, msg):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind((\"\", p)); s.listen()
    while True:
        c, _ = s.accept(); c.sendall(msg); c.close()
def udp():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind((\"\", 1053))
    while True:
        d, a = s.recvfrom(100); s.sendto(b\"dns-1053\", a)
threading.Thread(target=tcp, args=(8443, b\"https-8443\"), daemon=True).start()
threading.Thread(target=tcp, args=(8000, b\"http-8000\"), daemon=True).start()
open(\"/tmp/ready\", \"w\").close(); udp()
"' >/dev/null
for _ in $(seq 1 120); do podman exec "$net-srv" test -f /tmp/ready 2>/dev/null && break; sleep 1; done
podman exec "$net-srv" test -f /tmp/ready || { podman logs "$net-srv"; echo "FAIL: server did not start"; exit 1; }
out=$(podman run --rm --network "$net" "$img" bash -c "
  exec 3<>/dev/tcp/$net-srv/443; head -c 10 <&3; echo
  exec 4<>/dev/tcp/$net-srv/80; head -c 9 <&4; echo" 2>&1 || true)
dnsout=$(podman run --rm --network "$net" "$img" bash -c "exec 5<>/dev/udp/$net-srv/53; printf q >&5; timeout 3 head -c 8 <&5" 2>&1 || true)
# The server reaching itself (a desktop that runs the apps): its own address on 443/80, via the output chain.
self=$(podman exec "$net-srv" bash -c '
  a=$(hostname -I | cut -d" " -f1)
  exec 3<>/dev/tcp/$a/443; head -c 10 <&3; echo
  exec 4<>/dev/tcp/127.0.0.1/80; head -c 9 <&4; echo' 2>&1 || true)
echo "$out"; echo "$dnsout"; echo "$self"
if [ "$(printf '%s\n' "$out" | sed -n 1p)" = https-8443 ] && [ "$(printf '%s\n' "$out" | sed -n 2p)" = http-8000 ] && [ "$dnsout" = dns-1053 ] \
   && [ "$(printf '%s\n' "$self" | sed -n 1p)" = https-8443 ] && [ "$(printf '%s\n' "$self" | sed -n 2p)" = http-8000 ]; then
  echo "PASS: 443->8443, 80->8000, 53/udp->1053, from the machine itself too, rerun keeps one table"
else
  echo FAIL; exit 1
fi
