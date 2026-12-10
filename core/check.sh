#!/usr/bin/env bash
# QuadletHub machine check: is this machine ready for rootless Podman Quadlets?
# Read-only: it changes nothing. Run as the user who will run the apps (not root):
#   curl -fsSL https://smphys-afk.github.io/quadlethub/check.sh | bash
set -uo pipefail

DOCS=https://smphys-afk.github.io/quadlethub/docs
CPUINFO=${QH_CPUINFO:-/proc/cpuinfo}
MEMINFO=${QH_MEMINFO:-/proc/meminfo}
OS_RELEASE=${QH_OS_RELEASE:-/etc/os-release}
PODMAN=${QH_PODMAN:-podman}
problems=()
notes=()

echo "Arch: $(uname -m)"

if grep -wq avx "$CPUINFO" 2>/dev/null; then
  echo "AVX: yes"
else
  echo "AVX: no (fine: QuadletHub apps are tested without AVX)"
fi

kb=$(awk '/^MemTotal:/ {print $2}' "$MEMINFO" 2>/dev/null)
if [ -n "${kb:-}" ]; then
  echo "RAM: $(awk -v k="$kb" 'BEGIN {printf "%.1f GB", k / 1048576}')"
else
  echo "RAM: unknown"
fi

# Read, not sourced: os-release is data.
distro=$(sed -n 's/^PRETTY_NAME=//p' "$OS_RELEASE" 2>/dev/null | head -1 | tr -d '"')
echo "Distro: ${distro:-unknown}"

if ! command -v "$PODMAN" >/dev/null 2>&1; then
  echo "Podman: not installed"
  problems+=("Podman 5 is not installed: see $DOCS/install-podman")
else
  ver=$("$PODMAN" version --format '{{.Client.Version}}' 2>/dev/null || echo 0)
  if [ "${ver%%.*}" -ge 5 ] 2>/dev/null; then
    echo "Podman: $ver (ok)"
  else
    echo "Podman: $ver (too old)"
    problems+=("Podman $ver is too old, Podman 5 or newer is needed: see $DOCS/install-podman")
  fi
fi

if [ "${QH_FAKE_UID:-$(id -u)}" = 0 ]; then
  problems+=("you are root; run this (and the apps) as a normal user: see $DOCS/rootless-basics")
fi

if systemctl --user show-environment >/dev/null 2>&1; then
  echo "systemd user session: ok"
else
  echo "systemd user session: missing"
  problems+=("no systemd user session (log in directly as this user, not with su): see $DOCS/rootless-basics")
fi

if [ "$(loginctl show-user "$(id -un)" --property=Linger --value 2>/dev/null)" = yes ]; then
  echo "Linger: on"
else
  echo "Linger: off"
  notes+=("apps stop when you log out until you run once:  sudo loginctl enable-linger $(id -un)")
fi

for n in "${notes[@]}"; do echo "Note: $n"; done
if [ "${#problems[@]}" -eq 0 ]; then
  echo READY
else
  printf 'NOT READY: %s\n' "${problems[@]}"
  exit 1
fi
