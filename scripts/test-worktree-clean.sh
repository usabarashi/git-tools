#!/bin/bash
# Regression tests for git-worktree-clean. Run as:
#   BIN=.build/release/git-worktree-clean [GIT_BIN=/usr/bin/git] scripts/test-worktree-clean.sh
set -euo pipefail

BIN=${BIN:-.build/release/git-worktree-clean}
case $BIN in /*) ;; *) BIN="$(cd "$(dirname "$BIN")" && pwd -P)/$(basename "$BIN")" ;; esac
GIT_BIN=${GIT_BIN:-git}
GIT_REAL=$(command -v "$GIT_BIN") || { echo "error: cannot find git binary '$GIT_BIN'" >&2; exit 1; }
[ -x "$BIN" ] || { echo "error: '$BIN' is not executable; run swift build -c release first" >&2; exit 1; }

root=$(mktemp -d "${TMPDIR:-/tmp}/wtc-test.XXXXXX")
root=$(cd "$root" && pwd -P)
trap 'rm -rf "$root"' EXIT

: > "$root/gitconfig"
export GIT_CONFIG_GLOBAL="$root/gitconfig"
export GIT_TERMINAL_PROMPT=0

mkdir -p "$root/realbin"
ln -s "$GIT_REAL" "$root/realbin/git"
TOOL_PATH="$root/realbin:/usr/bin:/bin"
tool() { PATH="$TOOL_PATH" "$BIN" "$@"; }

pass=0
fail=0
check() { # check <description> -- <command...>
  local desc=$1; shift
  if "$@"; then echo "ok   $desc"; pass=$((pass + 1)); else echo "FAIL $desc"; fail=$((fail + 1)); fi
}
contains() { printf '%s' "$2" | grep -qF -- "$1"; }
missing() { ! printf '%s' "$2" | grep -qF -- "$1"; }

new_repo() {
  local dir="$root/$1"
  mkdir -p "$dir"
  cd "$dir"
  if [ "${2:-}" = remote ]; then
    "$GIT_REAL" init -q --bare -b main origin.git
    "$GIT_REAL" clone -q origin.git work 2>/dev/null
    cd work
  else
    "$GIT_REAL" init -q -b main work
    cd work
  fi
  "$GIT_REAL" config user.email test@example.com
  "$GIT_REAL" config user.name test
  printf '.env\nbuild/\n' > .gitignore
  echo base > base.txt
  "$GIT_REAL" add .gitignore base.txt
  "$GIT_REAL" commit -qm base
  if [ "${2:-}" = remote ]; then
    "$GIT_REAL" push -q -u origin main
    "$GIT_REAL" remote set-head origin --auto >/dev/null
  fi
}

make_wrapper() {
  mkdir -p "$root/bin"
  cat > "$root/bin/git" <<'WRAP'
#!/bin/bash
printf '%s\n' "$*" >> "$WTC_LOG"
if [ "${WTC_BREAK_TOPLEVEL:-}" = 1 ] && [ "$1" = "rev-parse" ] && [ "$2" = "--show-toplevel" ]; then
  exit 1
fi
if [ -n "${WTC_WARN_STATUS_IN:-}" ] && [ "$1" = "-C" ] && [ "$3" = "status" ] && [ "$2" = "$WTC_WARN_STATUS_IN" ]; then
  printf 'warning: could not open directory %s/skipped: Permission denied\n' "$2" >&2
  exit 0
fi
if [ "$1" = "-C" ] && [ "$3" = "status" ] && [ -n "${WTC_COUNTERS:-}" ]; then
  key=$(printf '%s' "$2" | shasum | cut -c1-12)
  n=$(cat "$WTC_COUNTERS/$key" 2>/dev/null || echo 0)
  n=$((n + 1)); echo "$n" > "$WTC_COUNTERS/$key"
  if [ "$n" -ge 2 ] && [ "$2" = "${WTC_IGNORED_IN:-/nonexistent}" ]; then
    printf 'SECRET=1\n' > "$2/.env"
  fi
  if [ "$n" -ge 2 ] && [ "$2" = "${WTC_NEST_UNDER:-/nonexistent}" ]; then
    "$WTC_REAL_GIT" -C "$2" worktree add -q "$2/build/latechild" -b latechild >/dev/null 2>&1
  fi
fi
exec "$WTC_REAL_GIT" "$@"
WRAP
  chmod +x "$root/bin/git"
}

no_removal_logged() { # no_removal_logged <log>: the log exists and records no removal
  [ -f "$1" ] || return 1
  local rc=0
  grep -qF -- "worktree remove" "$1" || rc=$?
  [ "$rc" -eq 1 ]
}

new_repo matrix remote
r="$root/matrix"

"$GIT_REAL" branch feat/merged
"$GIT_REAL" worktree add -q "../wt-merged" feat/merged
echo merged > merged.txt
"$GIT_REAL" add merged.txt && "$GIT_REAL" commit -qm merged
"$GIT_REAL" switch -q main && "$GIT_REAL" merge -q --no-ff feat/merged -m "merge feat/merged"
"$GIT_REAL" push -q origin main

"$GIT_REAL" switch -q -c feat/squash main
echo squash > squash.txt
"$GIT_REAL" add squash.txt && "$GIT_REAL" commit -qm squash
"$GIT_REAL" switch -q main
"$GIT_REAL" worktree add -q "../wt-squash" feat/squash
"$GIT_REAL" merge -q --squash feat/squash && "$GIT_REAL" commit -qm "squash feat/squash"
"$GIT_REAL" push -q origin main

"$GIT_REAL" switch -q -c feat/unmerged main
echo nope >> base.txt && "$GIT_REAL" commit -qam unmerged
"$GIT_REAL" switch -q main
"$GIT_REAL" worktree add -q "../wt-unmerged" feat/unmerged

"$GIT_REAL" branch feat/dirty feat/merged
"$GIT_REAL" worktree add -q "../wt-dirty" feat/dirty
echo scratch > "../wt-dirty/untracked.txt"

"$GIT_REAL" branch feat/ignored feat/merged
"$GIT_REAL" worktree add -q "../wt-ignored" feat/ignored
echo SECRET=1 > "../wt-ignored/.env"

"$GIT_REAL" branch feat/locked feat/merged
"$GIT_REAL" worktree add -q "../wt-locked" feat/locked
"$GIT_REAL" worktree lock "../wt-locked"

"$GIT_REAL" branch feat/gone feat/merged
"$GIT_REAL" worktree add -q "../wt-gone" feat/gone
rm -rf "../wt-gone"

"$GIT_REAL" worktree add -q --detach "../wt-detached" origin/main

NEWLINE_PATH="$r/wt-new
line"
"$GIT_REAL" branch feat/newline feat/merged
"$GIT_REAL" worktree add -q "$NEWLINE_PATH" feat/newline

out=$(tool --dry-run --no-fetch --no-gh 2>&1)
check "dry-run lists a merged worktree" contains '/wt-merged' "$out"
check "dry-run lists a squash-merged worktree" contains '/wt-squash' "$out"
check "dry-run lists a worktree path containing a newline" contains 'wt-new
line' "$out"
check "dry-run omits an unmerged worktree" missing '/wt-unmerged' "$out"
check "dry-run omits a detached HEAD" missing '/wt-detached' "$out"
check "dry-run reports uncommitted changes" contains 'uncommitted changes or untracked files' "$out"
check "dry-run reports ignored files" contains 'holds ignored files' "$out"
check "dry-run reports a lock" contains 'locked;' "$out"
check "dry-run reports a stale entry" contains 'its directory is already gone' "$out"
check "dry-run removes nothing" test -e "$r/wt-merged"

rc=0; tool --bogus >/dev/null 2>&1 || rc=$?
check "an unknown option exits non-zero" test "$rc" -ne 0

out=$(tool --yes --no-fetch --no-gh 2>&1)
check "merged worktree removed" test ! -e "$r/wt-merged"
check "squash-merged worktree removed" test ! -e "$r/wt-squash"
check "newline path removed" test ! -e "$NEWLINE_PATH"
check "unmerged worktree kept" test -e "$r/wt-unmerged"
check "dirty worktree kept" test -e "$r/wt-dirty"
check "dirty worktree's untracked file kept" test -e "$r/wt-dirty/untracked.txt"
check "ignored-only worktree kept" test -e "$r/wt-ignored"
check "ignored .env kept" test -e "$r/wt-ignored/.env"
check "locked worktree kept" test -e "$r/wt-locked"
check "detached worktree kept" test -e "$r/wt-detached"
check "branches survive removal" test -n "$("$GIT_REAL" branch --list feat/merged)"

out=$(tool --yes --no-fetch --no-gh --include-ignored 2>&1)
check "--include-ignored removes the ignored-only worktree" test ! -e "$r/wt-ignored"
check "a lock still wins over --include-ignored" test -e "$r/wt-locked"

rm -f "$r/wt-dirty/untracked.txt"
out=$(cd "$r/wt-dirty" && tool --dry-run --no-fetch --no-gh 2>&1)
check "the current worktree is reported, not selected" contains 'this is the current working tree' "$out"
check "the current worktree survives" test -e "$r/wt-dirty"

rc=0; tool --no-fetch --no-gh </dev/null >/dev/null 2>&1 || rc=$?
check "a non-interactive run without --yes refuses" test "$rc" -ne 0

for kind in space newline cr; do
  new_repo "odd-$kind" remote
  make_wrapper
  case $kind in
    space) odd="$root/odd-space/wt-trailing " ;;
    newline) odd="$root/odd-newline/wt-trailing
" ;;
    cr) odd="$root/odd-cr/wt-trailing$(printf '\r')" ;;
  esac
  "$GIT_REAL" worktree add -q "$odd" -b feat/odd
  log="$root/odd-$kind-removals.log"
  rc=0
  out=$(cd "$odd" && PATH="$root/bin:$TOOL_PATH" WTC_LOG="$log" WTC_REAL_GIT="$GIT_REAL" \
          "$BIN" --yes --no-fetch --no-gh 2>&1) || rc=$?
  check "the current worktree is identified by its exact path ($kind)" contains 'this is the current working tree' "$out"
  check "running from it is not an error ($kind)" test "$rc" -eq 0
  check "an odd-named current worktree survives ($kind)" test -e "$odd"
  check "no worktree is removed from an odd-named current worktree ($kind)" no_removal_logged "$log"
done

new_repo identity remote
"$GIT_REAL" branch feat/self
"$GIT_REAL" worktree add -q "../wt-self" feat/self
make_wrapper
log="$root/identity-removals.log"
rc=0
out=$(cd "$root/identity/wt-self" && PATH="$root/bin:$TOOL_PATH" WTC_LOG="$log" \
        WTC_REAL_GIT="$GIT_REAL" WTC_BREAK_TOPLEVEL=1 \
        "$BIN" --yes --no-fetch --no-gh 2>&1) || rc=$?
check "an unidentified current worktree aborts the run" test "$rc" -ne 0
check "the abort explains why" contains 'could not determine the current working tree' "$out"
check "the unidentified current worktree survives" test -e "$root/identity/wt-self"
check "no worktree is removed in that case" no_removal_logged "$log"

new_repo warning remote
"$GIT_REAL" branch feat/warn
"$GIT_REAL" worktree add -q "../wt-warn" feat/warn
make_wrapper
for flags in "--yes --no-fetch --no-gh" "--yes --no-fetch --no-gh --include-ignored"; do
  log="$root/warning-removals.log"
  rc=0
  out=$(PATH="$root/bin:$TOOL_PATH" WTC_LOG="$log" WTC_REAL_GIT="$GIT_REAL" \
          WTC_WARN_STATUS_IN="$root/warning/wt-warn" \
          "$BIN" $flags 2>&1) || rc=$?
  check "a status warning blocks removal ($flags)" contains 'could not read its status' "$out"
  check "the worktree survives a status warning ($flags)" test -e "$root/warning/wt-warn"
  check "nothing is removed after a status warning ($flags)" no_removal_logged "$log"
done

new_repo nested remote
"$GIT_REAL" worktree add -q "../wt-nested" -b feat/nested-parent
"$GIT_REAL" worktree add -q "../wt-nested/build/child" -b feat/nested-child
echo tracked-change > "../wt-nested/build/child/base.txt"   # dirty tracked file in the child
out=$(tool --yes --no-fetch --no-gh --include-ignored 2>&1)
check "a parent holding another worktree is skipped" contains 'contains another worktree' "$out"
check "the dirty nested child is skipped" contains 'uncommitted changes or untracked files' "$out"
check "the parent survives" test -e "$root/nested/wt-nested"
check "the nested child survives" test -e "$root/nested/wt-nested/build/child"
check "the nested child's edit survives" test "$(cat "$root/nested/wt-nested/build/child/base.txt")" = tracked-change

make_wrapper

new_repo race remote
"$GIT_REAL" worktree add -q "../wt-race" -b feat/race
mkdir -p "$root/counters-race"
rc=0
out=$(PATH="$root/bin:$TOOL_PATH" WTC_LOG="$root/race.log" WTC_REAL_GIT="$GIT_REAL" \
        WTC_COUNTERS="$root/counters-race" WTC_IGNORED_IN="$root/race/wt-race" \
        "$BIN" --yes --no-fetch --no-gh 2>&1) || rc=$?
check "a late ignored file blocks the removal" contains 'holds ignored files' "$out"
check "the late .env survives" test -e "$root/race/wt-race/.env"
check "the late-changed worktree survives" test -e "$root/race/wt-race"
check "that run exits non-zero" test "$rc" -ne 0
check "its branch survives" test -n "$("$GIT_REAL" branch --list feat/race)"

new_repo late remote
"$GIT_REAL" worktree add -q "../wt-late" -b feat/late
mkdir -p "$root/counters-late"
rc=0
out=$(PATH="$root/bin:$TOOL_PATH" WTC_LOG="$root/late.log" WTC_REAL_GIT="$GIT_REAL" \
        WTC_COUNTERS="$root/counters-late" WTC_NEST_UNDER="$root/late/wt-late" \
        "$BIN" --yes --no-fetch --no-gh --include-ignored 2>&1) || rc=$?
check "a concurrently created nested worktree blocks the removal" contains 'contains another worktree' "$out"
check "the concurrently-nested parent survives" test -e "$root/late/wt-late"
check "the concurrently-nested child survives" test -e "$root/late/wt-late/build/latechild"
check "that run exits non-zero" test "$rc" -ne 0

new_repo fetch remote
"$GIT_REAL" worktree add -q "../wt-fetch" -b feat/fetch
rc=0
out=$(tool --yes 2>&1) || rc=$?
check "a run with the default fetch exits 0" test "$rc" -eq 0
check "the fetch is announced" contains 'fetching origin' "$out"
check "absent gh is a note, not a failure" contains 'gh unavailable' "$out"
check "that worktree is removed" test ! -e "$root/fetch/wt-fetch"
check "its branch is kept" test -n "$("$GIT_REAL" branch --list feat/fetch)"

out=$(tool --no-fetch --no-gh 2>&1)
check "an idle run says nothing to remove" contains 'Nothing to remove' "$out"

new_repo maintree remote
"$GIT_REAL" switch -q -c feat/main-tree origin/main
echo m > m.txt && "$GIT_REAL" add m.txt && "$GIT_REAL" commit -qm m
"$GIT_REAL" switch -q main && "$GIT_REAL" merge -q --no-ff feat/main-tree -m merge
"$GIT_REAL" push -q origin main
"$GIT_REAL" switch -q feat/main-tree
"$GIT_REAL" worktree list > before.txt
out=$(tool --dry-run --no-fetch --no-gh 2>&1)
check "the main worktree is reported when integrated" contains 'this is the main working tree' "$out"
check "the main worktree is never selected" contains 'Nothing to remove' "$out"
"$GIT_REAL" worktree list > after.txt
check "the worktree list is unchanged" diff -q before.txt after.txt

"$GIT_REAL" switch -q main
"$GIT_REAL" remote set-head origin -d >/dev/null
"$GIT_REAL" update-ref -d refs/remotes/origin/main
rc=0
out=$(tool --no-fetch --no-gh 2>&1) || rc=$?
check "an unresolvable default branch fails" test "$rc" -ne 0
check "the failure names the default branch" contains 'default branch' "$out"

new_repo ghsignal remote
"$GIT_REAL" switch -q -c feat/rebase-merged main
echo rebased > rebased.txt
"$GIT_REAL" add rebased.txt && "$GIT_REAL" commit -qm rebased
merged_head=$("$GIT_REAL" rev-parse HEAD)
"$GIT_REAL" switch -q main
"$GIT_REAL" worktree add -q "../wt-gh" feat/rebase-merged

"$GIT_REAL" worktree add -q "../wt-gh-extra" -b feat/rebase-extra feat/rebase-merged
(cd "$root/ghsignal/wt-gh-extra" && echo later > later.txt && \
  "$GIT_REAL" add later.txt && "$GIT_REAL" commit -qm later)

mkdir -p "$root/bin-gh"
cat > "$root/bin-gh/gh" <<'GH'
#!/bin/bash
printf '[{"headRefName":"feat/rebase-merged","headRefOid":"%s","baseRefName":"main"},' "$WTC_MERGED_HEAD"
printf ' {"headRefName":"feat/rebase-extra","headRefOid":"%s","baseRefName":"main"}]\n' "$WTC_MERGED_HEAD"
GH
chmod +x "$root/bin-gh/gh"

out=$(PATH="$root/bin-gh:$TOOL_PATH" WTC_MERGED_HEAD="$merged_head" \
        "$BIN" --dry-run --no-fetch 2>&1)
check "a merged pull request makes the worktree a candidate" contains '/wt-gh' "$out"
check "the reason names the merge target" contains 'pull request for this branch was merged into main on GitHub' "$out"
check "a branch with commits past the merged head is not trusted" missing '/wt-gh-extra' "$out"

out=$(PATH="$root/bin-gh:$TOOL_PATH" WTC_MERGED_HEAD="$merged_head" \
        "$BIN" --dry-run --no-fetch --no-gh 2>&1)
check "--no-gh falls back to content-only detection" missing '/wt-gh' "$out"

out=$(PATH="$root/bin-gh:$TOOL_PATH" WTC_MERGED_HEAD="$merged_head" \
        "$BIN" --yes --no-fetch 2>&1)
check "the pull-request-merged worktree is removed" test ! -e "$root/ghsignal/wt-gh"
check "the branch whose pull request merged is kept" test -n "$("$GIT_REAL" branch --list feat/rebase-merged)"
check "the over-committed worktree survives" test -e "$root/ghsignal/wt-gh-extra"

mkdir -p "$root/bare"
cd "$root/bare"
"$GIT_REAL" init -q -b main seed
cd seed
"$GIT_REAL" config user.email test@example.com
"$GIT_REAL" config user.name test
echo base > f.txt
"$GIT_REAL" add f.txt
"$GIT_REAL" commit -qm base
cd ..
"$GIT_REAL" clone -q --bare seed origin.git
"$GIT_REAL" clone -q --bare origin.git server.git
cd server.git
"$GIT_REAL" update-ref refs/remotes/origin/main refs/heads/main
"$GIT_REAL" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
"$GIT_REAL" worktree add -q ../bare-wt -b feat/bare
out=$(tool --dry-run --no-fetch --no-gh 2>&1)
check "a bare repository's main record is accepted" contains '/bare-wt' "$out"
check "its linked worktree is a candidate" contains 'feat/bare' "$out"
tool --yes --no-fetch --no-gh > /dev/null 2>&1
check "the linked worktree is removed" test ! -e "$root/bare/bare-wt"
check "the bare repository survives" test "$("$GIT_REAL" rev-parse --is-bare-repository)" = true
check "its branch is kept" test -n "$("$GIT_REAL" branch --list feat/bare)"

echo
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
