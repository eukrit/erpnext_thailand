#!/usr/bin/env bash
# ============================================================================
# worktree-spawn.sh — standardize .claude/worktrees/<branch>/
# ============================================================================
# Usage:  ./scripts/worktree-spawn.sh <branch-name> [<base-branch>]
# Output: absolute path to the new worktree (caller can `cd "$(./scripts/worktree-spawn.sh feat/x)"`)
#
# A new branch starts with no upstream, even from origin/main. Its first push,
# `git push -u origin <branch>`, sets one named after the branch itself.
#
# Drops a sentinel `.worktree-of-<HOSTNAME>` for cross-machine cleanup.
# ============================================================================
set -euo pipefail

BRANCH="${1:?usage: worktree-spawn.sh <branch> [<base>]}"
BASE="${2:-main}"
HOST="${HOSTNAME:-$(hostname)}"
DEST=".claude/worktrees/$BRANCH"

mkdir -p .claude/worktrees

if git worktree list --porcelain | grep -q "^worktree.*${DEST}$"; then
  echo "[worktree-spawn] $DEST already exists — reusing" >&2
else
  # Create branch if it doesn't exist
  if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
    git worktree add "$DEST" "$BRANCH"
  else
    # --no-track: from a remote-tracking base such as origin/main, git would
    # otherwise make the new branch track that base (branch.autoSetupMerge).
    # auto-commit-and-merge.sh runs a bare `git push` whenever @{u} resolves;
    # that push fails rc=128 under push.default=simple, and under
    # push.default=upstream it pushes the branch onto main. With no upstream,
    # the first `git push -u origin <branch>` sets the right one.
    git worktree add --no-track "$DEST" -b "$BRANCH" "$BASE"
  fi
fi

# Sentinel
touch "$DEST/.worktree-of-$HOST"

# Line-ending guard. `git worktree add` honors `.gitattributes` correctly, so a
# tree created here is already LF and this is a no-op — it is here so the
# guarantee is enforced rather than assumed, and so any tool that touches the
# tree between creation and first use gets caught. The trees that actually land
# CRLF are the ones the Desktop harness creates for a session; those never run
# this script, which is why `/start` runs the same check. See fix-line-endings.sh.
if [ -x "$DEST/scripts/fix-line-endings.sh" ]; then
  "$DEST/scripts/fix-line-endings.sh" \
    || echo "[worktree-spawn] line-ending repair failed — continuing" >&2
fi

# Output absolute path on stdout for shell caller
realpath "$DEST"
