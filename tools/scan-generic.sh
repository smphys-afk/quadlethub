#!/usr/bin/env bash
# Public leak scan (CI and pre-push): no private IP addresses, real email addresses, tailnet names
# or real DuckDNS names in the repo. Prints path:line and the kind, never the matched text.
#   tools/scan-generic.sh [PATH...]     default: every tracked file
# Allowed: 192.168.1.x examples in site/src/pages/docs/, you@example.com (and other example.* /
# noreply addresses), myhome/test.duckdns.org, {{...}} template forms, and every literal line of
# tools/scan-allow.txt ("file: PATH" lines there skip a whole file). Exit: 0 clean, 1 findings.
# shellcheck disable=SC2094,SC2001  # report() only prints the path; the sed is a regex, not a literal swap
set -uo pipefail

top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "scan-generic: not in a git repository" >&2; exit 2; }
cd "$top" || exit 2
allow=() skip=()
if [ -f tools/scan-allow.txt ]; then
  while IFS= read -r a; do
    [ -z "$a" ] || [ "${a:0:1}" = "#" ] && continue
    if [[ $a == "file: "* ]]; then skip+=("${a#file: }"); else allow+=("$a"); fi
  done < tools/scan-allow.txt
fi

O='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
IP_PRIVATE="(^|[^0-9.])(10\.$O|172\.(1[6-9]|2[0-9]|3[01])|192\.168|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\.$O\.$O([^0-9.]|$)"
DOCS_EXAMPLE_IP='192\.168\.1\.[0-9]{1,3}'
EMAIL='[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
EMAIL_OK='^[^@]+@(example\.(com|org|net)|users\.noreply\.github\.com|anthropic\.com)$|^noreply@'
TSNET='[A-Za-z0-9-]+\.ts\.net'
DUCK='[A-Za-z0-9.-]*[A-Za-z0-9-]\.duckdns\.org'
DUCK_OK='(^|\.)(myhome|test)\.duckdns\.org$|^www\.duckdns\.org$'

if [ "$#" -gt 0 ]; then files=("$@"); else mapfile -t files < <(git ls-files); fi

found=0
report() { echo "$1:$2: $3"; found=1; }

for f in "${files[@]}"; do
  [ -f "$f" ] || continue
  [ "$f" = tools/scan-allow.txt ] && continue
  for s in "${skip[@]}"; do [ "$f" = "$s" ] && continue 2; done
  grep -Iq . "$f" 2>/dev/null || continue   # binary or empty
  n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    for a in "${allow[@]}"; do line=${line//"$a"/}; done
    if [[ $line =~ $IP_PRIVATE ]]; then
      rest=$line
      [[ $f == site/src/pages/docs/* ]] && rest=$(sed -E "s/$DOCS_EXAMPLE_IP//g" <<< "$rest")
      [[ $rest =~ $IP_PRIVATE ]] && report "$f" "$n" "private IP address"
    fi
    if [[ $line == *@* ]]; then
      while IFS= read -r e; do
        [[ $e =~ $EMAIL_OK ]] || { report "$f" "$n" "email address"; break; }
      done < <(grep -oE "$EMAIL" <<< "$line")
    fi
    [[ $line =~ $TSNET ]] && report "$f" "$n" "tailnet name"
    if [[ $line == *duckdns.org* ]]; then
      while IFS= read -r d; do
        [[ $d =~ $DUCK_OK ]] || { report "$f" "$n" "DuckDNS name"; break; }
      done < <(sed 's/{{[^}]*}}//g' <<< "$line" | grep -oE "$DUCK")
    fi
  done < "$f"
done
exit "$found"
