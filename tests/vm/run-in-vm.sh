#!/usr/bin/env bash
# No-AVX install test: boot a Debian 13 cloud VM whose CPU (Westmere) has no AVX, install Podman there,
# and run tests/install/run-app.sh for each app given as <id> (plain mode) or <id>:<mode>. Exit code: 0 all
# passed, 1 otherwise.
#   tests/vm/run-in-vm.sh hello navidrome vaultwarden:traefik
# Uses KVM when /dev/kvm is usable; else QEMU's software CPU (much slower, same "no AVX" result).
set -euo pipefail
[ $# -gt 0 ] || { echo "usage: $0 <app-id>[:<mode>]..." >&2; exit 2; }
root=$(cd "$(dirname "$0")/../.." && pwd)
img_url=https://cloud.debian.org/images/cloud/trixie/20261209-2687/debian-13-genericcloud-amd64-20261209-2687.qcow2
img_sha512=5edd7292735159fc16780bd3a4316e35a3efd1cfd0bf4f8696ebb59142c764d793a4b274bbae704c7cf63b8de8dc8bff03ac8ec2c4f6e1d5e7bd0d13607afb9b
cache=${QH_VM_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/quadlethub-vm}
base=$cache/${img_url##*/}
work=$(mktemp -d)
qpid=
# shellcheck disable=SC2329 # called by the EXIT trap
cleanup() { if [ -n "$qpid" ]; then kill "$qpid" 2>/dev/null || true; fi; rm -rf "$work"; }
trap cleanup EXIT
say() { echo "==> $*"; }

mkdir -p "$cache"
if ! { [ -f "$base" ] && echo "$img_sha512  $base" | sha512sum -c --quiet 2>/dev/null; }; then
  say "Downloading Debian 13 cloud image"
  curl -fsSL --retry 3 -o "$base.part" "$img_url"
  echo "$img_sha512  $base.part" | sha512sum -c --quiet || { echo "checksum mismatch: $img_url" >&2; exit 1; }
  mv "$base.part" "$base"
fi

qemu-img create -q -f qcow2 -b "$base" -F qcow2 "$work/disk.qcow2" 20G
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
sed "s|__SSH_KEY__|$(cat "$work/key.pub")|" "$root/tests/vm/user-data.yaml" > "$work/user-data"
printf 'instance-id: qh-noavx\nlocal-hostname: qh-noavx\n' > "$work/meta-data"
genisoimage -quiet -output "$work/seed.iso" -volid cidata -joliet -rock "$work/user-data" "$work/meta-data"

if [ -w /dev/kvm ]; then accel=kvm; wait_s=600; else accel=tcg; wait_s=3600; say "No usable /dev/kvm: software CPU (slow)"; fi
port=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
say "Booting the VM (cpu Westmere, $accel)"
qemu-system-x86_64 -accel "$accel" -cpu Westmere -m 4096 -smp 2 -display none -serial "file:$work/console.log" \
  -drive "file=$work/disk.qcow2,if=virtio" -drive "file=$work/seed.iso,if=virtio,media=cdrom" \
  -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22" -device virtio-net-pci,netdev=n0 &
qpid=$!

vm() { ssh -q -i "$work/key" -p "$port" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  -o ConnectTimeout=10 -o BatchMode=yes qh@127.0.0.1 "$@"; }
deadline=$((SECONDS + wait_s))
until vm true 2>/dev/null; do
  kill -0 "$qpid" 2>/dev/null || { echo "QEMU exited; console:" >&2; tail -30 "$work/console.log" >&2; exit 1; }
  [ "$SECONDS" -lt "$deadline" ] || { echo "VM did not answer ssh in ${wait_s}s; console:" >&2; tail -30 "$work/console.log" >&2; exit 1; }
  sleep 5
done
say "Waiting for cloud-init (installs Podman)"
vm 'cloud-init status --wait >/dev/null; cloud-init status' | grep -q 'status: done' ||
  { echo "cloud-init failed:" >&2; vm 'sudo cat /var/log/cloud-init-output.log 2>/dev/null | tail -30; cloud-init status --long' >&2 || true; exit 1; }

# The first ssh login above started this user's systemd while cloud-init was still installing, before
# dbus-user-session existed, so it has no D-Bus: Podman's health checks (systemd timers over D-Bus) never
# run. Restart it, as the re-login the guide asks users for would.
# shellcheck disable=SC2016 # expanded inside the VM
vm 'sudo systemctl restart "user@$(id -u).service" && sleep 2 && test -S "/run/user/$(id -u)/bus"' ||
  { echo "the user's systemd has no D-Bus socket after the restart" >&2; exit 1; }

avx=$(vm 'grep -wc avx /proc/cpuinfo || true')
say "AVX flags in the VM: $avx"
[ "$avx" = 0 ] || { echo "the VM CPU has AVX; this test would prove nothing" >&2; exit 1; }
vm 'podman --version; node --version'

say "Copying the repository"
# Plus the one package the renderer imports (pure JavaScript, no dependencies of its own).
[ -f "$root/node_modules/yaml/package.json" ] || { echo "run npm ci first (node_modules/yaml is missing)" >&2; exit 1; }
(cd "$root" && { git ls-files -z --cached --others --exclude-standard; printf 'node_modules/yaml\0'; } |
  tar -c --null -T - -f -) | vm 'mkdir -p repo && tar -x -C repo -f -'

rc=0
for arg in "$@"; do
  id=${arg%%:*} mode=plain
  [ "$arg" = "$id" ] || mode=${arg#*:}
  say "Installing $id ($mode)"
  if vm "cd repo && bash tests/install/run-app.sh $(printf %q "$id") $(printf %q "$mode")"; then
    say "PASS (no AVX): $id ($mode)"
  else say "FAIL (no AVX): $id ($mode)"; rc=1; fi
done
exit "$rc"
