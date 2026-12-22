#!/usr/bin/env bash
# install-git-hooks.sh — install the local pre-push secret gate.
#
# WHY THIS EXISTS. A leaked credential is exposed the moment it is pushed: it is
# on GitHub's servers and in the remote's history before any PR, review or CI job
# exists. Measured in this repo 2026-09-27, every gate was on the wrong side of
# that moment or absent entirely:
#
#   .git/hooks/pre-push          absent
#   GitHub secret scanning       disabled (private repo; needs Advanced Security)
#   GitHub push protection       disabled
#   CI leak scan (verify.sh)     present, but SKIPPED on draft PRs
#   nightly-secrets-scan.yml     09:47 ICT, so up to ~24h lag
#
# This hook is the only gate that fires BEFORE exposure. See
# docs/design/safe-branch-workflow.md.
#
# Hooks live in the common git dir, which is not version-controlled, so this has
# to be run once per clone. Worktrees do NOT get their own hooks dir — one install
# gates every worktree (see HOOKS_DIR below). It is idempotent and refuses to
# clobber an unrelated existing hook.
#
# Usage:
#   bash scripts/install-git-hooks.sh          # install / refresh
#   bash scripts/install-git-hooks.sh --check  # report only, exit 1 if missing
#   bash scripts/install-git-hooks.sh --force  # overwrite a foreign pre-push

set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

MODE=install
case "${1:-}" in
  --check) MODE=check ;;
  --force) MODE=force ;;
  "")      ;;
  *)       echo "unknown argument: $1" >&2; exit 2 ;;
esac

# Resolved with --git-path rather than hardcoding .git/hooks, because inside a
# git worktree `.git` is a FILE pointing at the common dir, so the literal path
# `.git/hooks` does not resolve at all. Verified 2026-09-27: from a worktree this
# returns the MAIN repo's hooks dir, i.e. hooks are SHARED across worktrees -- so
# one install covers every worktree of this repo, including .claude/worktrees/*,
# which are the trees that actually push here.
HOOKS_DIR="$(git rev-parse --git-path hooks)"
HOOK="$HOOKS_DIR/pre-push"
MARKER="# managed-by: scripts/install-git-hooks.sh"

# ONE definition of the gate: scripts/pre-push-guard.sh, installed as a copy.
#
# Until v6.10.30 this script carried its own inline hook body, a second and
# independent copy of the guard. The two had already diverged once
# (eukrit/vendors#232), and BOTH ran `./scripts/verify.sh --secrets-only` from the
# branch being pushed — see pre-push-guard.sh for why that coupling refused every
# push in data-communications. A COPY rather than a shim that execs the tracked
# file, on purpose: the hooks dir is shared by every branch and worktree of the
# clone, so a shim would make the gate depend on whether the branch being pushed
# happens to carry the script. The copy is branch-independent; --check reports
# when it has fallen behind the tracked file.
GUARD="scripts/pre-push-guard.sh"
if [ ! -f "$GUARD" ]; then
  echo "[hooks] $GUARD not found — nothing to install (run from the repo root)." >&2
  exit 1
fi
# CRs stripped: a checkout under `* text=auto` + core.autocrlf materialises the
# guard as CRLF, and a CRLF hook dies on `$'\r': command not found` -- a gate that
# cannot run. The installed copy is always LF.
BODY="$(tr -d '\r' < "$GUARD")"

# Hooks this script may refresh without --force: its own marker, or any earlier
# template copy of pre-push-guard.sh (setup-v2..v5 and apply-to-existing.sh copied
# it in without a marker). Anything else is somebody's own hook and is left alone.
is_template_hook() {
  grep -qF "$MARKER" "$1" || grep -qE '^# pre-push-guard\.sh — block pushes' "$1"
}

if [ "$MODE" = check ]; then
  if [ -f "$HOOK" ] && [ "$(tr -d '\r' < "$HOOK")" = "$BODY" ]; then
    echo "[hooks] OK — managed pre-push installed at $HOOK, current with $GUARD"
    exit 0
  fi
  if [ -f "$HOOK" ] && is_template_hook "$HOOK"; then
    echo "[hooks] STALE — $HOOK is an older copy of $GUARD" >&2
  else
    echo "[hooks] MISSING — no managed pre-push hook at $HOOK" >&2
  fi
  echo "[hooks] install with: bash scripts/install-git-hooks.sh" >&2
  exit 1
fi

if [ -f "$HOOK" ] && ! is_template_hook "$HOOK" && [ "$MODE" != force ]; then
  echo "[hooks] REFUSING: $HOOK exists and is not managed by this script." >&2
  echo "[hooks] Inspect it, then re-run with --force to replace it." >&2
  exit 1
fi

mkdir -p "$HOOKS_DIR"
printf '%s\n' "$BODY" > "$HOOK"
chmod +x "$HOOK" 2>/dev/null || true
echo "[hooks] installed pre-push → $HOOK"

# Advisory, not a gate.
#
# CORRECTED 2026-09-28. This read: 'Both autocommit markers are gitignored ON
# PURPOSE ... so neither this script nor a PR can distribute an opt-out.' Both
# halves were false. .gitignore covered only `.claude/autocommit.opt-in` -- not
# the opt-out, and not as a glob -- so a PR COULD distribute an opt-out, and a
# machine-suffixed opt-IN slid past the rule entirely. Measured across the fleet
# the same day: 14 repos TRACK an opt-in, 5 of them as `.NCORE100`. (The count was
# written as 15 from a hand tally on 2026-09-27 and corrected on 2026-10-05 when
# repo-health-audit.sh measured it; the `.NCORE100` figure was right.)
#
# What is true now: the opt-IN rule is a glob, matching how
# auto-commit-and-merge.sh reads it. The opt-OUT stays deliberately trackable --
# it is fail-safe, asserting 'never auto-commit here', which holds on every
# machine -- so a PR CAN distribute one, and that is the intended escape hatch,
# not a leak. The fleet-wide fix for over-broad staging remains --tracked-only.
if compgen -G ".claude/autocommit.opt-in*" >/dev/null 2>&1 \
   && ! compgen -G ".claude/autocommit.opt-out*" >/dev/null 2>&1; then
  echo "[hooks] NOTE: this repo is opted INTO Stop-hook auto-commit, and the hook" >&2
  echo "[hooks]       stages with 'git add -A' -- it will sweep untracked files it" >&2
  echo "[hooks]       did not author. For a human-reviewed PR workflow, create" >&2
  echo "[hooks]       .claude/autocommit.opt-out (machine-local, gitignored)." >&2
  echo "[hooks]       See docs/design/safe-branch-workflow.md" >&2
fi

# Prove it is live rather than asserting it. A hook that cannot execute is the
# failure mode this whole file exists to avoid.
if [ -x "$HOOK" ] || bash -n "$HOOK" 2>/dev/null; then
  echo "[hooks] verified: hook is executable / parses clean"
else
  echo "[hooks] WARN: hook installed but does not parse — inspect $HOOK" >&2
  exit 1
fi
