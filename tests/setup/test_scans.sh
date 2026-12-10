#!/usr/bin/env bash
# Leak scans on throwaway git repos. Run: bash tests/setup/test_scans.sh
# shellcheck disable=SC2016,SC2034  # assertions are eval-ed strings; rc is read inside them
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
fails=0; passed=0

new_repo() {
  T=$(mktemp -d); R="$T/repo"; mkdir -p "$R"
  git -C "$R" init -q && git -C "$R" config user.name t && git -C "$R" config user.email t@example.com
}
commit() { git -C "$R" add -A && git -C "$R" commit -q -m "$1"; }
deny() { (cd "$R" && QH_DENYLIST="$1" bash "$ROOT/tools/scan-denylist.sh" >"$T/out" 2>&1); echo $?; }
generic() { (cd "$R" && bash "$ROOT/tools/scan-generic.sh" "${@}" >"$T/out" 2>&1); echo $?; }
ok() { if eval "$2"; then passed=$((passed+1)); else echo "FAIL $1: $2"; cat "$T/out"; fails=$((fails+1)); fi; }

test_denylist_hits_file_and_message() { new_repo; echo "hello SecretWord here" > "$R/a.txt"; commit "add secretword note"
  rc=$(deny $'foo\nsecretword')
  ok deny-hit '[ "$rc" = 1 ] && [ "$(grep -c "denylisted term #2$" "$T/out")" = 2 ] && grep -q "^a.txt:1: denylisted term #2$" "$T/out"'
  ok deny-silent '! grep -qi secretword "$T/out" && ! grep -q "#1$" "$T/out"'; }
test_denylist_history_only() { new_repo; echo "secretword" > "$R/a.txt"; commit one; echo clean > "$R/a.txt"; commit two
  rc=$(deny secretword)
  # added in one commit, removed in the next: both diffs show it, the current file does not
  ok deny-history '[ "$rc" = 1 ] && [ "$(grep -Ec "^[0-9a-f]{12}: denylisted term #1$" "$T/out")" = 2 ] && ! grep -q "^a.txt" "$T/out"'; }
test_denylist_whole_words() { new_repo; echo "max.push(); stash.pop()" > "$R/a.txt"; commit "fine"
  rc=$(deny $'x.p\nh.p\n# a comment\n\n')
  ok deny-words '[ "$rc" = 0 ]'; }
test_denylist_joined_names() { new_repo; printf 'secretword_backup\nxSECRETWORDy\nmyabc_dir\n' > "$R/a.txt"; commit "joined"
  rc=$(deny $'secretword\nabc')
  # 4+ letters match inside longer names; shorter words only as whole words (abc is not one here)
  ok deny-joined '[ "$rc" = 1 ] && grep -q "^a.txt:1: denylisted term #1$" "$T/out" && grep -q "^a.txt:2: denylisted term #1$" "$T/out" && ! grep -q "#2$" "$T/out"'; }
test_denylist_clean() { new_repo; echo "nothing here" > "$R/a.txt"; commit "clean"
  rc=$(deny $'foo\nsecretword'); ok deny-clean '[ "$rc" = 0 ]'; }
test_denylist_needs_list() { new_repo; echo x > "$R/a.txt"; commit x
  rc=$(deny ""); ok deny-empty '[ "$rc" = 2 ] && grep -q "no denylist" "$T/out"'; }
test_denylist_file_option() { new_repo; echo "secretword" > "$R/a.txt"; commit x; printf 'secretword\n' > "$T/list"
  rc=$( (cd "$R" && bash "$ROOT/tools/scan-denylist.sh" --file "$T/list" >"$T/out" 2>&1); echo $?)
  ok deny-file '[ "$rc" = 1 ] && grep -q "term #1" "$T/out"'; }

# Allowed phrases: exact public strings that happen to contain a term; the term is still caught elsewhere.
allow() { printf '%s\n' "$2" > "$T/allow"; (cd "$R" && QH_DENYLIST="$1" bash "$ROOT/tools/scan-denylist.sh" --allow "$T/allow" >"$T/out" 2>&1); echo $?; }
test_denylist_allow_phrase() { new_repo; echo "dump app.SECRETWORDish file" > "$R/a.txt"; commit "add app.secretwordish"
  rc=$(allow secretword "app.secretwordish"); ok deny-allow '[ "$rc" = 0 ]'; }
test_denylist_allow_only_phrase() { new_repo; printf 'app.secretwordish
secretword alone
' > "$R/a.txt"; commit "x secretword"
  rc=$(allow secretword "app.secretwordish")
  ok deny-allow-rest '[ "$rc" = 1 ] && grep -q "^a.txt:2: denylisted term #1$" "$T/out" && ! grep -q "^a.txt:1:" "$T/out" && ! grep -qi secretword "$T/out"'; }
test_denylist_allow_missing_file() { new_repo; echo x > "$R/a.txt"; commit x
  rc=$( (cd "$R" && QH_DENYLIST=foo bash "$ROOT/tools/scan-denylist.sh" --allow "$T/nope" >"$T/out" 2>&1); echo $?)
  ok deny-allow-missing '[ "$rc" = 2 ]'; }

test_generic_private_ip() { new_repo; mkdir -p "$R/catalog/x"; echo "Host=192.168.254.253" > "$R/catalog/x/a.container"; commit x
  rc=$(generic); ok gen-ip '[ "$rc" = 1 ] && grep -q "^catalog/x/a.container:1: private IP address$" "$T/out" && ! grep -q 192.168 "$T/out"'; }
test_generic_other_ranges() { new_repo; printf '10.1.2.3\n172.20.0.1\n100.100.1.2\n' > "$R/a.txt"; commit x
  rc=$(generic); ok gen-ranges '[ "$rc" = 1 ] && [ "$(grep -c "private IP" "$T/out")" = 3 ]'; }
test_generic_public_ok() { new_repo; printf 'version 10.16.0\n192.0.2.10\n172.32.0.1\n1.1.1.1\nyou@example.com\nmyhome.duckdns.org hi.test.duckdns.org {{subdomain}}.{{domain}}.duckdns.org\n' > "$R/a.txt"; commit x
  rc=$(generic); ok gen-clean '[ "$rc" = 0 ]'; }
test_generic_docs_example_ip() { new_repo; mkdir -p "$R/site/src/pages/docs"; echo "open http://192.168.1.50:8096" > "$R/site/src/pages/docs/a.mdx"; echo "192.168.1.50" > "$R/b.txt"; commit x
  rc=$(generic); ok gen-docs '[ "$rc" = 1 ] && grep -q "^b.txt:1:" "$T/out" && ! grep -q "docs/a.mdx" "$T/out"'; }
test_generic_email_tsnet_duckdns() { new_repo; printf 'mail me@real.org\nhost.tail1234.ts.net\nhttps://someone.duckdns.org\n' > "$R/a.txt"; commit x
  rc=$(generic); ok gen-kinds '[ "$rc" = 1 ] && grep -q ":1: email address" "$T/out" && grep -q ":2: tailnet name" "$T/out" && grep -q ":3: DuckDNS name" "$T/out"'; }
test_generic_allowlist() { new_repo; mkdir -p "$R/tools"; echo "10.88.0.1" > "$R/a.txt"; echo "10.88.0.1" > "$R/tools/scan-allow.txt"; commit x
  rc=$(generic); ok gen-allow '[ "$rc" = 0 ]'; }
test_generic_skip_file() { new_repo; mkdir -p "$R/tools"; echo "10.1.2.3" > "$R/fixtures.txt"; echo "10.1.2.3" > "$R/b.txt"; printf 'file: fixtures.txt\n' > "$R/tools/scan-allow.txt"; commit x
  rc=$(generic); ok gen-skip '[ "$rc" = 1 ] && grep -q "^b.txt:1:" "$T/out" && ! grep -q fixtures "$T/out"'; }
test_generic_paths() { new_repo; echo "10.1.2.3" > "$R/a.txt"; echo fine > "$R/b.txt"; commit x
  rc=$(generic b.txt); ok gen-paths '[ "$rc" = 0 ]'; }

test_hook_install() { new_repo; printf '#!/bin/sh\necho secretword\n' > "$T/terms.sh"; chmod +x "$T/terms.sh"
  (cd "$R" && bash "$ROOT/tools/install-pre-push-hook.sh" "$T/terms.sh" >"$T/out" 2>&1)
  ok hook-file '[ -x "$R/.git/hooks/pre-push" ] && grep -q "scan-denylist.sh" "$R/.git/hooks/pre-push" && grep -q "scan-generic.sh" "$R/.git/hooks/pre-push"'
  echo "secretword" > "$R/a.txt"; commit x
  rc=$( (cd "$R" && .git/hooks/pre-push origin url </dev/null >"$T/out" 2>&1); echo $?)
  ok hook-blocks '[ "$rc" != 0 ] && grep -q "term #1" "$T/out" && ! grep -qi secretword "$T/out" && ! ls /tmp/qh-denylist.* 2>/dev/null | grep -q .'; }

test_hook_allow_file() { new_repo; printf '#!/bin/sh\necho secretword\n' > "$T/terms.sh"; chmod +x "$T/terms.sh"
  echo "app.secretwordish" > "$T/allow"
  (cd "$R" && bash "$ROOT/tools/install-pre-push-hook.sh" "$T/terms.sh" "$T/allow" >"$T/out" 2>&1)
  echo "app.secretwordish" > "$R/a.txt"; commit x
  rc=$( (cd "$R" && .git/hooks/pre-push origin url </dev/null >"$T/out" 2>&1); echo $?)
  ok hook-allow '[ "$rc" = 0 ]'
  rm "$T/allow"  # allow file gone later: the hook scans without it (and blocks)
  rc=$( (cd "$R" && .git/hooks/pre-push origin url </dev/null >"$T/out" 2>&1); echo $?)
  ok hook-allow-gone '[ "$rc" != 0 ]'; }

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do "$t"; done
echo "scan tests: $passed passed, $fails failed"
[ "$fails" = 0 ]
