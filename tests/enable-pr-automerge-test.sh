#!/usr/bin/env bash
# enable-pr-automerge-test.sh -- native auto-merge is enabled only when something will gate it.
#
# Drives the real scripts/enable-pr-automerge.sh with a stub `gh` first on PATH. Nothing
# reaches GitHub: the stub answers from STUB_* variables and RECORDS any `gh pr merge` call,
# and the assertions read that record. Every refusal must leave the record empty.
#
# EPA_SCRIPT=<path> runs the suite against another copy.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${EPA_SCRIPT:-$REPO/scripts/enable-pr-automerge.sh}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; }

mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "repo view"*)                    echo "o/r" ;;
  "api repos/o/r -q"*)             [ "${STUB_ALLOW_FAIL:-0}" = 1 ] && exit 1; echo "${STUB_ALLOW:-true}" ;;
  "pr view 7 --repo o/r --json baseRefName"*) echo "main" ;;
  "api repos/o/r/branches/main/protection/required_status_checks"*)
                                   [ "${STUB_CHECKS_FAIL:-0}" = 1 ] && { echo '{"message":"Branch not protected"}'; exit 1; }
                                   echo "${STUB_NCHECKS:-4}" ;;
  "pr view 7 --repo o/r --json mergeStateStatus"*) echo "${STUB_STATE:-BLOCKED}" ;;
  "pr view 7 --repo o/r --json headRefOid"*) echo "${STUB_HEAD:-abc1234def5678}" ;;
  "pr view 7 --repo o/r --json autoMergeRequest"*) echo "${STUB_ARMED:-true}" ;;
  "pr view 7 --repo o/r --json labels"*) [ "${STUB_LABELS_FAIL:-0}" = 1 ] && exit 1; echo "${STUB_HELD:-false}" ;;
  "pr view 7 --repo o/r --json author"*) [ "${STUB_AUTHOR_FAIL:-0}" = 1 ] && exit 1; echo "${STUB_AUTHOR:-someone}" ;;
  "api repos/o/r/collaborators/"*"/permission"*)
                                   [ "${STUB_PERM_FAIL:-0}" = 1 ] && { echo '{"message":"Not Found"}'; exit 1; }
                                   echo "${STUB_PERM:-write}" ;;
  "label create"*)                 echo "$*" >> "$MERGE_LOG.labels" ;;
  "pr edit 7 --repo o/r --add-label automerge-hold"*)
                                   [ "${STUB_EDIT_FAIL:-0}" = 1 ] && exit 1; echo "$*" >> "$MERGE_LOG.labels" ;;
  "pr merge"*)                     echo "$*" >> "$MERGE_LOG" ;;
  *)                               echo "stub gh: unexpected: $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$WORK/bin/gh"

# run <name> <want rc> <want merge record: none|auto|now|hold> <marker: none|in|out|acout> [env...] -- [args...]
# out = .claude/automerge.opt-out (the native-auto-merge brake); acout = .claude/autocommit.opt-out,
# which stops only the Stop hook and must NOT stop native auto-merge (owner, 2026-11-23).
# PIN=<sha> additionally asserts the merge call carried --match-head-commit <sha>.
run() {
  local name="$1" want="$2" rec="$3" marker="$4"; shift 4
  local envs=(); while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done; shift
  local d="$WORK/case$((PASS + FAIL))"; mkdir -p "$d/.claude"
  case "$marker" in in) : > "$d/.claude/autocommit.opt-in" ;; out) : > "$d/.claude/automerge.opt-out" ;; acout) : > "$d/.claude/autocommit.opt-out" ;; esac
  local log="$d/merges"; : > "$log"
  (cd "$d" && env PATH="$WORK/bin:$PATH" MERGE_LOG="$log" "${envs[@]}" bash "$SCRIPT" 7 "$@") >"$d/out" 2>&1
  local rc=$? got="none" pinned=1
  grep -q -- "--disable-auto" "$log" && got="hold"
  grep -q -- "--auto --squash" "$log" && got="auto"
  [ "$got" = none ] && grep -q -- "--squash" "$log" && got="now"
  [ -n "${PIN:-}" ] && ! grep -q -- "--match-head-commit $PIN" "$log" && pinned=0
  [ -z "${PIN:-}" ] && grep -q -- "--match-head-commit" "$log" && pinned=0
  if [ "$rc" = "$want" ] && [ "$got" = "$rec" ] && [ "$pinned" = 1 ]; then ok "$name"
  else bad "$name (rc=$rc want $want; merge=$got want $rec; pin ok=$pinned)"; cat "$d/out" "$log" >&2; fi
}

run "opt-out wins even when the user asked"         1 none out -- --user-asked
run "no opt-in, not asked, non-admin author: refuse" 1 none none --
run "no opt-in, not asked, read-only author: refuse" 1 none none STUB_PERM=read --

# Owner instruction 2026-11-20: a PR by an admin of its repo arms auto-merge with no
# marker and no ask. Every other gate still holds.
A=(STUB_AUTHOR=eukrit STUB_PERM=admin)
run "admin author, no marker, pending: auto-merge on" 0 auto none "${A[@]}" --
run "admin author, already CLEAN: squash-merged now"  0 now  none "${A[@]}" STUB_STATE=CLEAN --
run "admin author does not bypass the opt-out"        1 none out  "${A[@]}" --
run "autocommit.opt-out does not stop auto-merge"     0 auto acout "${A[@]}" --
run "autocommit.opt-out, CLEAN: squash-merged now"    0 now  acout "${A[@]}" STUB_STATE=CLEAN --
run "autocommit.opt-out does not stop a user ask"     0 auto acout -- --user-asked
run "admin author does not bypass zero checks"        1 none none "${A[@]}" STUB_NCHECKS=0 --
run "admin author does not bypass unreadable checks"  1 none none "${A[@]}" STUB_CHECKS_FAIL=1 --
run "admin author does not bypass a held PR"          1 none none "${A[@]}" STUB_HELD=true --
run "admin author, repo disallows auto-merge: refuse" 1 none none "${A[@]}" STUB_ALLOW=false --
run "author unreadable: refuse, never assumed admin"  1 none none STUB_AUTHOR_FAIL=1 STUB_PERM=admin --
run "permission unreadable: refuse"                   1 none none STUB_AUTHOR=eukrit STUB_PERM_FAIL=1 --
run "bot author (no collaborator entry): refuse"      1 none none STUB_AUTHOR=app/dependabot STUB_PERM_FAIL=1 --
run "maintain is not admin: refuse"                   1 none none STUB_AUTHOR=x STUB_PERM=maintain --
PIN=abc1234def5678
run "admin author, Auto-fix re-arm --head: pinned"    0 auto none "${A[@]}" -- --head abc1234
PIN=
run "repo disallows auto-merge: refuse"             1 none none STUB_ALLOW=false -- --user-asked
run "repo settings unreadable: refuse"              1 none none STUB_ALLOW_FAIL=1 -- --user-asked
run "required checks unreadable: refuse"            1 none none STUB_CHECKS_FAIL=1 -- --user-asked
run "zero required checks: refuse"                  1 none none STUB_NCHECKS=0 -- --user-asked
run "garbled checks answer: refuse"                 1 none none STUB_NCHECKS=oops -- --user-asked
run "user asked, checks pending: auto-merge on"     0 auto none -- --user-asked
run "opt-in marker, checks pending: auto-merge on"  0 auto in --
run "already CLEAN: squash-merged now, no --auto"   0 now  in STUB_STATE=CLEAN --

# After an Auto-fix push (Rule 35): re-arm, pinned to the commit the session pushed.
PIN=abc1234def5678
run "--head matches, pending: auto-merge pinned"     0 auto in -- --head abc1234
run "--head matches, CLEAN: squash-merged, pinned"   0 now  in STUB_STATE=CLEAN -- --head abc1234def5678
PIN=
run "--head is not the PR head: refuse"              1 none in STUB_STATE=CLEAN -- --head 9999999
run "--head is not a sha: refuse"                    1 none in -- --head main
run "--head too short to trust: refuse"              1 none in -- --head abc12
run "--head does not bypass the opt-out"             1 none out -- --head abc1234 --user-asked
run "--head does not bypass zero required checks"    1 none in STUB_NCHECKS=0 -- --head abc1234
run "--head with an empty sha: refuse, never unpinned" 1 none in STUB_STATE=CLEAN -- --head ""
run "--head as the last argument: refuse"            1 none in STUB_STATE=CLEAN -- --head

# --hold: a review comment or a judgement-call conflict waits for a person.
run "--hold disarms armed auto-merge"                0 hold none --  --hold
run "--hold when nothing is armed: no call, ok"      0 none none STUB_ARMED=false -- --hold
run "--hold works under opt-out (disarm is safe)"    0 hold out -- --hold
run "--hold wins over --user-asked: never merges"    0 hold in STUB_STATE=CLEAN -- --hold --user-asked
run "--hold whose label cannot be added: exit 1"     1 hold none STUB_EDIT_FAIL=1 -- --hold

# A hold lasts: a PR labelled automerge-hold is never armed or merged by a later run.
run "held PR, CI-fix re-arm next turn: refuse"       1 none in STUB_HELD=true -- --head abc1234
run "held PR, already CLEAN: refuse, never merged"   1 none in STUB_HELD=true STUB_STATE=CLEAN --
run "labels unreadable: refuse"                      1 none in STUB_LABELS_FAIL=1 --

# --hold must actually label the PR, or the next run would undo it.
d="$WORK/labelcheck"; mkdir -p "$d"; : > "$d/m"
(cd "$d" && env PATH="$WORK/bin:$PATH" MERGE_LOG="$d/m" bash "$SCRIPT" 7 --hold) >/dev/null 2>&1
if grep -q -- "--add-label automerge-hold" "$d/m.labels" 2>/dev/null; then ok "--hold labels the PR automerge-hold"
else bad "--hold labels the PR automerge-hold (no pr edit --add-label recorded)"; fi

echo "[enable-pr-automerge-test] $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
