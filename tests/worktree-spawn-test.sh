#!/usr/bin/env bash
# ============================================================================
# worktree-spawn-test.sh — a worktree from worktree-spawn.sh is safe to commit
#                          from and to push
# ============================================================================
# 1. The host sentinel is ignored. worktree-spawn.sh leaves
# `.worktree-of-<HOSTNAME>` at the root of every worktree it makes. Until
# 2026-10-08 nothing ignored it there: `.claude/worktrees/` hides the worktree
# only from the MAIN checkout. A `git add -A` inside the worktree
# (auto-commit-and-merge.sh's default) would commit it, and
# apply-to-existing.sh's `git archive HEAD` would ship it to every upgrade.
#
# 2. A branch spawned from origin/main does not track origin/main. From a
# remote-tracking base, `git worktree add -b` makes the new branch track that
# base (branch.autoSetupMerge) unless it is given --no-track. Measured
# 2026-10-08 on NUC9: auto-commit-and-merge.sh runs a bare `git push` whenever
# @{u} resolves, and under the default push.default=simple that push failed
# rc=128 ("The upstream branch of your current branch does not match the name
# of your current branch"), so auto-commit committed and never pushed. Under
# push.default=upstream the same push sent the feature branch to main.
#
# Runs the real script in a throwaway repo carrying this repo's .gitignore, with
# a throwaway bare origin, so a dropped ignore rule, a renamed sentinel or a
# lost --no-track fails here and not in a commit or a push.
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPAWN="$ROOT/scripts/worktree-spawn.sh"
if [ ! -f "$SPAWN" ]; then
  echo "  skip scripts/worktree-spawn.sh absent -- nothing to test"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAILED=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "  ok   $1"
    PASS=$((PASS + 1))
  else
    echo "  FAIL $1: expected '$2', got '$3'" >&2
    FAILED=$((FAILED + 1))
  fi
}

REPO="$TMP/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" symbolic-ref HEAD refs/heads/main
cp "$ROOT/.gitignore" "$REPO/.gitignore"
git -C "$REPO" add .gitignore
git -C "$REPO" -c user.email=t@t -c user.name=t -c commit.gpgsign=false \
  commit -q -m init

echo "[worktree-spawn-test] the sentinel never reaches a commit"
# The script prints the worktree's path as its last line of stdout.
WT="$(cd "$REPO" && bash "$SPAWN" t/sentinel main 2>/dev/null | tail -n1)"
check "the script made a worktree" "yes" "$([ -d "$WT" ] && echo yes || echo "no ($WT)")"

SENTINEL=""
for f in "$WT"/.worktree-of-*; do
  [ -e "$f" ] && SENTINEL="${f##*/}"
done
check "it dropped a .worktree-of-<host> sentinel at the worktree root" \
  "yes" "$([ -n "$SENTINEL" ] && echo yes || echo no)"

git -C "$WT" check-ignore -q -- "${SENTINEL:-.worktree-of-missing}"
check "the sentinel is ignored inside the worktree" "0" "$?"

# What `git add -A` would stage in the worktree: the whole of the defect.
STAGED="$(git -C "$WT" add -A --dry-run 2>&1)"
check "git add -A in the worktree stages nothing" "" "$STAGED"

check "the main checkout stays clean too" "" "$(git -C "$REPO" status --porcelain 2>&1)"

echo "[worktree-spawn-test] a branch spawned from origin/main does not track it"
ORIGIN="$TMP/origin.git"
git init -q --bare "$ORIGIN"
git -C "$REPO" remote add origin "$ORIGIN"
# Git's own defaults, pinned in the repo so a global setting can neither hide
# the defect (autoSetupMerge=false) nor change what a bare push does.
git -C "$REPO" config branch.autoSetupMerge true
git -C "$REPO" config push.default simple
git -C "$REPO" push -q origin main >/dev/null 2>&1 # also writes origin/main here
if ! git -C "$REPO" rev-parse -q --verify refs/remotes/origin/main >/dev/null; then
  echo "  FAIL setup: could not push main to the scratch origin" >&2
  exit 1
fi
MAIN_TIP="$(git -C "$ORIGIN" rev-parse refs/heads/main)"

BR=t/remote-base
WT2="$(cd "$REPO" && bash "$SPAWN" "$BR" origin/main 2>/dev/null | tail -n1)"
check "the script made a worktree from origin/main" "yes" \
  "$([ -d "$WT2" ] && echo yes || echo "no ($WT2)")"

UP="$(git -C "$WT2" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"
check "its branch has no upstream, or one named after the branch" "yes" \
  "$( { [ -z "$UP" ] || [ "$UP" = "origin/$BR" ]; } && echo yes || echo "no: it tracks $UP")"

commit_in() { # commit_in <worktree> <message>
  git -C "$1" -c user.email=t@t -c user.name=t -c commit.gpgsign=false \
    commit -q --allow-empty -m "$2"
}

# auto-commit-and-merge.sh's push step as it stands there, under "Push; set
# upstream on first push from a new branch".
acm_push() { # acm_push <worktree> <branch>
  if git -C "$1" rev-parse --abbrev-ref --symbolic-full-name "@{u}" >/dev/null 2>&1; then
    git -C "$1" push
  else
    git -C "$1" push -u origin "$2"
  fi
}

commit_in "$WT2" one
# push.default=upstream sends a bare push wherever @{u} points.
DRY="$(git -C "$WT2" -c push.default=upstream push --dry-run --porcelain 2>&1)"
check "a bare push under push.default=upstream cannot reach main" "no" \
  "$(printf '%s\n' "$DRY" | grep -q ':refs/heads/main' && echo yes || echo no)"

acm_push "$WT2" "$BR" >/dev/null 2>&1
check "auto-commit's first push succeeds" "0" "$?"
check "it lands on origin's $BR" "$(git -C "$WT2" rev-parse HEAD)" \
  "$(git -C "$ORIGIN" rev-parse -q --verify "refs/heads/$BR")"
check "the branch then tracks origin/$BR" "origin/$BR" \
  "$(git -C "$WT2" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"

commit_in "$WT2" two
acm_push "$WT2" "$BR" >/dev/null 2>&1
check "its next push, a bare git push, succeeds" "0" "$?"
check "that lands on origin's $BR too" "$(git -C "$WT2" rev-parse HEAD)" \
  "$(git -C "$ORIGIN" rev-parse -q --verify "refs/heads/$BR")"

check "origin's main never moved" "$MAIN_TIP" "$(git -C "$ORIGIN" rev-parse refs/heads/main)"

echo "[worktree-spawn-test] $PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
