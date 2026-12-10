#!/usr/bin/env bash
# Installs .git/hooks/pre-push in the current repo. Before every push it runs:
#   1. TERMS_COMMAND (a private script that prints the denylist, one word per line) into a temp
#      file only you can read, then tools/scan-denylist.sh --file on it; the file is deleted after;
#   2. tools/scan-generic.sh.
# The word list is built fresh each time and never stored in the repo. ALLOW_FILE (optional): exact
# phrases that may contain a word (see scan-denylist.sh --allow); used when it exists at push time.
#   tools/install-pre-push-hook.sh /path/to/terms-command [ALLOW_FILE]
set -euo pipefail
cmd=${1:?usage: install-pre-push-hook.sh TERMS_COMMAND}
cmd=$(cd "$(dirname "$cmd")" && pwd)/$(basename "$cmd")
allow=${2:-}
case $allow in ''|/*) ;; *) allow=$PWD/$allow ;; esac
case $allow in *"'"*) echo "allow file path must not contain a quote" >&2; exit 2 ;; esac
[ -x "$cmd" ] || { echo "not executable: $cmd" >&2; exit 2; }
tools=$(cd "$(dirname "$0")" && pwd)
hook="$(git rev-parse --git-path hooks)/pre-push"
mkdir -p "$(dirname "$hook")"
cat > "$hook" <<HOOK
#!/usr/bin/env bash
# Written by tools/install-pre-push-hook.sh. Blocks the push on any leak finding.
set -uo pipefail
list=\$(mktemp "\${TMPDIR:-/tmp}/qh-denylist.XXXXXX"); chmod 600 "\$list"
trap 'rm -f "\$list"' EXIT
if ! '$cmd' > "\$list" 2>/dev/null || [ ! -s "\$list" ]; then
  echo "pre-push: could not build the denylist ($cmd); push blocked" >&2; exit 1
fi
rc=0
allow=()
[ -n '$allow' ] && [ -f '$allow' ] && allow=(--allow '$allow')
bash '$tools/scan-denylist.sh' --file "\$list" "\${allow[@]}" || rc=1
bash '$tools/scan-generic.sh' || rc=1
[ "\$rc" = 0 ] || echo "pre-push: leak scan found something (see above); push blocked" >&2
exit "\$rc"
HOOK
chmod 755 "$hook"
echo "installed $hook"
