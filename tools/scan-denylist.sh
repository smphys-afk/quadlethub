#!/usr/bin/env bash
# Private leak scan: fails if any denylisted word appears in a tracked file, or anywhere in history
# (commit messages and every diff on every branch). Case-insensitive. Words of 4+ characters match
# anywhere, also inside longer names (name_backup, xnamey); shorter ones only as whole words, so a
# 3-character host like "h.p" does not flag "stash.pop".
# It never prints a word: only where it is and its number in the list.
#   QH_DENYLIST=$'word1\nword2' tools/scan-denylist.sh
#   tools/scan-denylist.sh --file LIST        (one word per line; blank lines and # comments ignored)
# Exit: 0 clean, 1 hits, 2 usage error.
set -uo pipefail

list=${QH_DENYLIST:-}
if [ "${1:-}" = --file ]; then
  [ -r "${2:-}" ] || { echo "scan-denylist: cannot read ${2:-<missing>}" >&2; exit 2; }
  list=$(cat "$2")
fi

terms=()
while IFS= read -r t; do
  t=${t%$'\r'}
  [ -z "${t//[[:space:]]/}" ] && continue
  [ "${t:0:1}" = "#" ] && continue
  terms+=("$t")
done <<< "$list"
[ "${#terms[@]}" -gt 0 ] || { echo "scan-denylist: no denylist given (QH_DENYLIST or --file)" >&2; exit 2; }

git rev-parse --git-dir >/dev/null 2>&1 || { echo "scan-denylist: not in a git repository" >&2; exit 2; }

MIN_SUBSTRING=4
long=$(mktemp); short=$(mktemp); chmod 600 "$long" "$short"
trap 'rm -f "$long" "$short"' EXIT
for t in "${terms[@]}"; do
  if [ "${#t}" -ge "$MIN_SUBSTRING" ]; then echo "$t" >> "$long"; else echo "$t" >> "$short"; fi
done

# Does the text on stdin contain any term?
any_term() {
  local text
  text=$(cat)
  { [ -s "$long" ] && grep -Fqi -f "$long" <<< "$text"; } || { [ -s "$short" ] && grep -Fqiw -f "$short" <<< "$text"; }
}

# Which list numbers occur in the text on stdin (printed as numbers only).
which_terms() {
  local text i w
  text=$(cat)
  for i in "${!terms[@]}"; do
    w=-w; [ "${#terms[$i]}" -ge "$MIN_SUBSTRING" ] && w=
    if grep -Fqi $w -e "${terms[$i]}" <<< "$text"; then echo $((i + 1)); fi
  done
}

# Tracked-file lines that may hold a term (path:line:text).
candidates() {
  [ -s "$long" ] && git grep -I -n -F -i -f "$long" 2>/dev/null
  [ -s "$short" ] && git grep -I -n -F -i -w -f "$short" 2>/dev/null
  true
}

hits=0
# Tracked files, as they are now.
while IFS= read -r line; do
  path=${line%%:*}; rest=${line#*:}; n=${rest%%:*}; content=${rest#*:}
  for k in $(which_terms <<< "$content"); do echo "$path:$n: denylisted term #$k"; hits=1; done
done < <(candidates | sort -u)

# History: every commit's message and diff.
while IFS= read -r c; do
  text=$(git show --no-color --format=%B -p "$c" 2>/dev/null)
  any_term <<< "$text" || continue
  for k in $(which_terms <<< "$text"); do echo "${c:0:12}: denylisted term #$k"; hits=1; done
done < <(git rev-list --all)

exit "$hits"
