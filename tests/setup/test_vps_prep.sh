#!/usr/bin/env bash
# vps-prep.sh against fake useradd/sshd/systemctl/... and a fake /etc and /home. Run: bash tests/setup/test_vps_prep.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STUBS="$ROOT/tests/setup/stubs"
VSTUBS="$ROOT/tests/setup/stubs-vps"
fails=0; passed=0

# A fresh Debian 13 VPS: root (with or without an SSH key), a sudo group, no quadlethub user.
new_case() {
  T=$(mktemp -d); export STUB_LOG="$T/log" QH_ETC="$T/etc" QH_HOME_ROOT="$T/home" QH_RUN="$T/run" QH_FAKE_UID=0
  export QH_OS_RELEASE="$T/os-release" STUB_LINGER=no
  unset STUB_APT_FAIL STUB_SSHD_BAD SUDO_USER STUB_FIREWALLD STUB_SSH_PORT; : > "$STUB_LOG"
  export STUB_UFW_RULES="$T/ufw-rules" STUB_UFW_STATUS=inactive STUB_DPKG="podman passt uidmap dbus-user-session ufw fail2ban unattended-upgrades nftables"; : > "$STUB_UFW_RULES"
  mkdir -p "$QH_ETC/ssh/sshd_config.d" "$QH_ETC/systemd/system" "$QH_HOME_ROOT/root" "$QH_RUN/user"; export QH_KEYRINGS="$T/keyrings"
  printf 'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\n' > "$QH_OS_RELEASE"
  printf 'root:x:0:0:root:%s/root:/bin/bash\n' "$QH_HOME_ROOT" > "$QH_ETC/passwd"
  printf 'root:x:0:\nsudo:x:27:\n' > "$QH_ETC/group"
  printf 'someone:100000:65536\n' > "$QH_ETC/subuid"; cp "$QH_ETC/subuid" "$QH_ETC/subgid"
  printf 'Include /etc/ssh/sshd_config.d/*.conf\n' > "$QH_ETC/ssh/sshd_config"
  # useradd's uid is predictable (2000 + lines in passwd): pre-make the runtime dirs linger would start.
  for u in 2001 2002 2003; do mkdir -p "$QH_RUN/user/$u"; done
}
root_key() { mkdir -p "$QH_HOME_ROOT/root/.ssh"; echo "ssh-ed25519 AAAAtest root@laptop" > "$QH_HOME_ROOT/root/.ssh/authorized_keys"; }
run() { (PATH="$VSTUBS:$STUBS:$PATH" bash "$ROOT/core/vps-prep.sh" "$@" >"$T/out" 2>"$T/err" </dev/null); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; echo "--- out"; cat "$T/out"; echo "--- err"; cat "$T/err"; echo "--- log"; cat "$STUB_LOG"; fails=$((fails+1)); fi; }
SNIP() { echo "$QH_ETC/ssh/sshd_config.d/10-quadlethub.conf"; }
MARK() { echo "$QH_ETC/quadlethub/vps-prep.done"; }

test_refuses_unsupported_os() { new_case; printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "$QH_OS_RELEASE"; rc=$(run)
  ok os '[ "$rc" = 2 ] && grep -q "Debian 13 or Ubuntu 26.04" "$T/err" && [ ! -s "$STUB_LOG" ]'
  new_case; printf 'ID=ubuntu\nVERSION_ID="26.04"\n' > "$QH_OS_RELEASE"; rc=$(run)
  ok os-ubuntu-ok '[ "$rc" = 0 ]'; }

test_refuses_non_root() { new_case; export QH_FAKE_UID=1000; rc=$(run)
  ok root '[ "$rc" = 2 ] && grep -q "sudo" "$T/err" && [ ! -s "$STUB_LOG" ]'; }

test_creates_service_user() { new_case; rc=$(run)
  ok user '[ "$rc" = 0 ] && grep -q "^useradd .*quadlethub$" "$STUB_LOG" && grep -q "^quadlethub:" "$QH_ETC/passwd"'
  ok locked 'grep -q "^passwd -l quadlethub$" "$STUB_LOG"'
  ok not-sudo '! grep -q "^useradd .*-G" "$STUB_LOG" && ! grep -q "^sudo:.*quadlethub" "$QH_ETC/group"'
  ok linger 'grep -q "^loginctl enable-linger quadlethub$" "$STUB_LOG"'
  ok marker 'grep -qx "user=quadlethub" "$(MARK)" && grep -qx "uid=2001" "$(MARK)"'; }

test_refuses_privileged_service_user() { new_case
  echo "quadlethub:x:2001:2001::$QH_HOME_ROOT/quadlethub:/bin/bash" >> "$QH_ETC/passwd"
  sed -i 's/^sudo:x:27:$/sudo:x:27:quadlethub/' "$QH_ETC/group"; rc=$(run)
  ok privileged '[ "$rc" = 2 ] && grep -q "privileged group" "$T/err" && [ ! -e "$(MARK)" ]'; }

test_adds_subid_ranges_when_missing() { new_case; rc=$(run)
  # someone owns 100000-165535, so ours starts right after it.
  ok subuid '[ "$rc" = 0 ] && grep -q "usermod --add-subuids 165536-231071 --add-subgids 165536-231071 quadlethub" "$STUB_LOG"'
  : > "$STUB_LOG"; rc=$(run); ok subuid-once '[ "$rc" = 0 ] && ! grep -q "^usermod" "$STUB_LOG"'; }

test_no_lockout_without_keys() { new_case; rc=$(run)
  ok no-snippet '[ "$rc" = 0 ] && [ ! -e "$(SNIP)" ] && ! grep -q "^systemctl reload" "$STUB_LOG"'
  ok says-why 'grep -q "kept password login" "$T/out"'; }

test_admin_gets_root_keys() { new_case; root_key; rc=$(run --admin alice)
  local k="$QH_HOME_ROOT/alice/.ssh/authorized_keys"
  ok admin '[ "$rc" = 0 ] && grep -q "^useradd .*-G sudo .*alice$" "$STUB_LOG" && grep -q "^sudo:.*alice" "$QH_ETC/group"'
  ok admin-keys 'cmp -s "$k" "$QH_HOME_ROOT/root/.ssh/authorized_keys" && [ "$(stat -c %a "$k")" = 600 ] && [ "$(stat -c %a "${k%/*}")" = 700 ] && grep -q "^chown -R alice:alice $QH_HOME_ROOT/alice/.ssh$" "$STUB_LOG"'
  ok admin-password 'grep -q "^passwd alice$" "$STUB_LOG"'
  ok snippet 'grep -qx "PermitRootLogin prohibit-password" "$(SNIP)" && grep -qx "PasswordAuthentication no" "$(SNIP)" && grep -qx "KbdInteractiveAuthentication no" "$(SNIP)"'
  ok checked-then-reload '[ "$(grep -n "^sshd -t" "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n "^systemctl reload ssh" "$STUB_LOG" | cut -d: -f1)" ]'; }

test_admin_without_root_keys_keeps_passwords() { new_case; rc=$(run --admin alice)
  ok admin-nokey '[ "$rc" = 0 ] && grep -q "^quadlethub:" "$QH_ETC/passwd" && grep -q "^alice:" "$QH_ETC/passwd" && [ ! -e "$(SNIP)" ] && grep -q "kept password login" "$T/out"'; }

test_sudo_user_with_key_hardens() { new_case
  echo "bob:x:1000:1000::$QH_HOME_ROOT/bob:/bin/bash" >> "$QH_ETC/passwd"; sed -i 's/^sudo:x:27:$/sudo:x:27:bob/' "$QH_ETC/group"
  mkdir -p "$QH_HOME_ROOT/bob/.ssh"; echo "ssh-ed25519 AAAAbob" > "$QH_HOME_ROOT/bob/.ssh/authorized_keys"
  export SUDO_USER=bob; rc=$(run)
  ok sudo-user '[ "$rc" = 0 ] && [ -e "$(SNIP)" ] && ! grep -q "useradd .*bob" "$STUB_LOG"'; }

test_sshd_invalid_rolls_back() { new_case; root_key; export STUB_SSHD_BAD=1; rc=$(run --admin alice)
  ok rollback '[ "$rc" = 1 ] && [ ! -e "$(SNIP)" ] && ! grep -q "^systemctl reload" "$STUB_LOG" && grep -q "sshd" "$T/err"'; }

test_no_include_skips_ssh() { new_case; root_key; : > "$QH_ETC/ssh/sshd_config"; rc=$(run --admin alice)
  ok no-include '[ "$rc" = 0 ] && [ ! -e "$(SNIP)" ] && grep -q "sshd_config.d" "$T/out"'; }

test_dry_run_changes_nothing() { new_case; root_key; cp -r "$QH_ETC" "$T/etc-before"; rc=$(run --admin alice --dry-run)
  ok dry '[ "$rc" = 0 ] && ! grep -qE "^(useradd|usermod|passwd|chown|ufw (allow|--force)|apt-get|modprobe|fail2ban-client|curl|systemctl (reload|enable|restart|daemon-reload)|nft -f|loginctl enable)" "$STUB_LOG" && diff -r "$T/etc-before" "$QH_ETC" >/dev/null && [ ! -e "$QH_HOME_ROOT/alice" ]'
  ok dry-plan 'grep -q "would: create user quadlethub" "$T/out" && grep -q "would: create admin alice" "$T/out"'; }

test_rerun_is_noop() { new_case; root_key; run --admin alice >/dev/null; : > "$STUB_LOG"; export STUB_LINGER=yes; rc=$(run --admin alice)
  ok rerun '[ "$rc" = 0 ] && ! grep -qE "^(useradd|usermod|passwd|chown|systemctl reload)" "$STUB_LOG" && grep -q "nothing to change" "$T/out"'; }

# Review I1: the admin's own keys stay; root's missing keys are added once, and a rerun changes nothing.
test_admin_keeps_own_keys() { new_case; root_key; run --admin alice >/dev/null; k="$QH_HOME_ROOT/alice/.ssh/authorized_keys"
  echo "ssh-ed25519 AAAAlaptop alice@laptop" >> "$k"; : > "$STUB_LOG"; export STUB_LINGER=yes; rc=$(run --admin alice)
  ok admin-own-keys '[ "$rc" = 0 ] && grep -q "AAAAlaptop" "$k" && grep -q "AAAAtest" "$k" && grep -q "nothing to change" "$T/out"'
  echo "ssh-ed25519 AAAAnew root@other" >> "$QH_HOME_ROOT/root/.ssh/authorized_keys"; rc=$(run --admin alice)
  ok admin-add-missing '[ "$rc" = 0 ] && grep -q "AAAAlaptop" "$k" && grep -q "AAAAnew" "$k" && [ "$(grep -c AAAAtest "$k")" = 1 ]'; }
# Review I2: the "prepared" marker is written last, so a run that fails half-way does not unlock setup.sh.
test_failed_run_writes_no_marker() { new_case; root_key; export STUB_APT_FAIL=1 STUB_DPKG=nftables; rc=$(run --admin alice)
  ok fail-no-marker '[ "$rc" != 0 ] && [ ! -e "$(MARK)" ]'; }
test_unknown_option() { new_case; rc=$(run --bogus)
  ok unknown '[ "$rc" = 2 ] && grep -q "unknown option --bogus" "$T/err"'; }

# --- Task 3: firewall, redirect, WireGuard, fail2ban, updates, Tailscale, remove ---
L() { grep -n "$1" "$STUB_LOG" | head -1 | cut -d: -f1; }
F2B() { echo "$QH_ETC/fail2ban/$1/quadlethub-pangolin.conf"; }

test_installs_missing_packages() { new_case; export STUB_DPKG="nftables"; rc=$(run)
  ok apt '[ "$rc" = 0 ] && grep -q "^apt-get install -y podman passt uidmap dbus-user-session ufw fail2ban unattended-upgrades$" "$STUB_LOG"'
  new_case; rc=$(run); ok apt-none '! grep -q "^apt-get install" "$STUB_LOG"'; }

test_ufw_allows_ssh_first() { new_case; export STUB_SSH_PORT=2222; rc=$(run)
  ok ufw-ssh '[ "$rc" = 0 ] && grep -q "^ufw allow 2222/tcp comment quadlethub-ssh$" "$STUB_LOG"'
  ok ufw-order '[ "$(L "^ufw allow 2222")" -lt "$(L "^ufw --force enable")" ]'
  ok ufw-web 'grep -q "^ufw allow 8080,8443/tcp comment quadlethub-web$" "$STUB_LOG"'
  ok ufw-wg 'grep -q "^ufw allow 51820,21820/udp comment quadlethub-wg$" "$STUB_LOG"'
  ok ufw-no-tailscale '! grep -q "tailscale0" "$STUB_LOG"'; }

test_ufw_already_active_not_reenabled() { new_case; export STUB_UFW_STATUS=active; rc=$(run)
  ok ufw-active '[ "$rc" = 0 ] && ! grep -q "^ufw --force enable" "$STUB_LOG"'; }

test_refuses_firewalld() { new_case; export STUB_FIREWALLD=1; rc=$(run)
  ok firewalld '[ "$rc" = 2 ] && grep -q "firewalld" "$T/err" && ! grep -qE "^(useradd|ufw|apt-get)" "$STUB_LOG"'; }

test_redirect() { new_case; rc=$(run)
  ok redirect '[ "$rc" = 0 ] && grep -q "tcp dport 443 redirect to :8443" "$QH_ETC/quadlethub/redirect.nft" && grep -q "tcp dport 80 redirect to :8080" "$QH_ETC/quadlethub/redirect.nft"'
  ok redirect-no-hint '! grep -q "allow those" "$T/out"'; }

test_wireguard_module() { new_case; rc=$(run)
  ok wg '[ "$rc" = 0 ] && grep -qx "wireguard" "$QH_ETC/modules-load.d/quadlethub-wireguard.conf" && grep -q "^modprobe wireguard$" "$STUB_LOG"'; }

test_fail2ban_files() { new_case; rc=$(run)
  ok f2b-files '[ "$rc" = 0 ] && [ "$(stat -c %a "$(F2B filter.d)")" = 644 ] && [ "$(stat -c %a "$(F2B jail.d)")" = 644 ]'
  ok f2b-jail 'grep -q "journalpath=/var/log/journal" "$(F2B jail.d)" && grep -q "^maxretry = 5$" "$(F2B jail.d)" && grep -q "^bantime.maxtime   = 1w$" "$(F2B jail.d)" && grep -q "100.64.0.0/10" "$(F2B jail.d)"'
  ok f2b-reload 'grep -q "^systemctl enable --now fail2ban" "$STUB_LOG" && grep -q "^fail2ban-client reload$" "$STUB_LOG"'; }

# fail2ban's <ADDR> is its own IP pattern; Python's re stands in for it here.
test_fail2ban_regex_anchor() { new_case
  local re; re=$(sed -n 's/^failregex = //p' "$ROOT/core/vps/fail2ban-pangolin-filter.conf")
  got=$(RE="$re" python3 -I -c '
import os, re
r = re.compile(os.environ["RE"].replace("<ADDR>", r"(?P<ip>[0-9a-f.:]+?)"))
for l in ["2026-12-11T05:52:49+00:00 [\x1b[32minfo\x1b[39m]: Username or password incorrect. Email: admin@example.com. IP: 192.0.2.10.",
          "2026-12-11T05:52:49+00:00 [info]: Two-factor code incorrect. Email: x. IP: 198.51.100.1. IP: 192.0.2.10.\\n",
          "2026-12-11T05:52:49+00:00 [info]: Logged in. Email: a@example.com. IP: 203.0.113.9."]:
    m = r.search(l); print(m.group("ip") if m else "-")')
  ok f2b-regex '[ "$got" = "$(printf "192.0.2.10\n192.0.2.10\n-")" ]'; }

test_auto_updates() { new_case; rc=$(run); local f="$QH_ETC/apt/apt.conf.d/20auto-upgrades"
  ok updates '[ "$rc" = 0 ] && grep -q "APT::Periodic::Update-Package-Lists \"1\";" "$f" && grep -q "APT::Periodic::Unattended-Upgrade \"1\";" "$f"'; }

test_tailscale_optional() { new_case; rc=$(run)
  ok ts-off '[ "$rc" = 0 ] && ! grep -q tailscale "$STUB_LOG"'
  new_case; rc=$(run --tailscale)
  ok ts-repo '[ "$rc" = 0 ] && grep -q "^curl .*https://pkgs.tailscale.com/stable/debian/trixie.noarmor.gpg" "$STUB_LOG" && grep -q "^apt-get install -y tailscale$" "$STUB_LOG"'
  ok ts-list 'grep -q "https://pkgs.tailscale.com/stable/debian trixie main" "$QH_ETC/apt/sources.list.d/tailscale.list"'
  ok ts-ufw 'grep -q "^ufw allow in on tailscale0 comment quadlethub-tailscale$" "$STUB_LOG"'
  ok ts-up 'grep -q "sudo tailscale up" "$T/out"'; }

test_remove_only_own() { new_case; run >/dev/null; echo "443/tcp ALLOW IN Anywhere" >> "$STUB_UFW_RULES"; : > "$STUB_LOG"; rc=$(run --remove)
  ok rm-rc '[ "$rc" = 0 ]'
  ok rm-ufw '! grep -qE "# quadlethub-(web|wg|tailscale)$" "$STUB_UFW_RULES" && grep -q "^443/tcp ALLOW IN Anywhere$" "$STUB_UFW_RULES" && grep -q "quadlethub-ssh" "$STUB_UFW_RULES"'
  ok rm-files '[ ! -e "$(F2B jail.d)" ] && [ ! -e "$(F2B filter.d)" ] && [ ! -e "$QH_ETC/modules-load.d/quadlethub-wireguard.conf" ] && [ ! -e "$QH_ETC/quadlethub/redirect.nft" ] && [ ! -e "$(MARK)" ]'
  ok rm-keeps-user 'grep -q "^quadlethub:" "$QH_ETC/passwd" && ! grep -q "userdel" "$STUB_LOG" && grep -q "userdel -r quadlethub" "$T/out"'; }

test_rerun_is_noop_full() { new_case; run --tailscale >/dev/null; export STUB_LINGER=yes STUB_UFW_STATUS=active STUB_DPKG="$STUB_DPKG tailscale"; : > "$STUB_LOG"; rc=$(run --tailscale)
  ok rerun-full '[ "$rc" = 0 ] && ! grep -qE "^(ufw allow|ufw --force|apt-get|modprobe|fail2ban-client|curl)" "$STUB_LOG" && grep -q "nothing to change" "$T/out"'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do $t; done
echo "vps-prep.sh tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
