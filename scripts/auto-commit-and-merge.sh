#!/usr/bin/env bash
# auto-commit-and-merge.sh — Rule 5 canonical helper.
#
# DEFAULT-OFF pipeline (since SOP rev4): verify → stage → commit → push → (if feature branch) admin-squash PR.
# Per Rule 5, the Stop hook only runs the full pipeline on projects that have
# explicitly opted in via `.claude/autocommit.opt-in`. Without that marker the
# script exits 0.
#
# Opt-outs / blockers (still apply on opted-in projects):
#   - `.claude/autocommit.opt-out` file (legacy belt-and-braces)
#   - `.claude/reconciliation-in-progress*` markers (Rule 5g)
#   - Rule 0 goco-project-template protection
#   - any --no-push / --dry-run CLI flag the caller passes
#
# Usage:
#   ./scripts/auto-commit-and-merge.sh                     # full pipeline, stages ALL changes (git add -A)
#   ./scripts/auto-commit-and-merge.sh --paths <p1> <p2>   # stage only the listed paths (scoped commit)
#   ./scripts/auto-commit-and-merge.sh -m "feat: ..."      # override commit message
#   ./scripts/auto-commit-and-merge.sh --tracked-only      # git add -u: never stage untracked files
#   ./scripts/auto-commit-and-merge.sh --dry-run           # stop after staging, show diff
#   ./scripts/auto-commit-and-merge.sh --no-push           # commit but don't push
#   ./scripts/auto-commit-and-merge.sh --no-merge          # push but don't open/merge PR
#
# --paths is the safe default when the working tree has unrelated WIP you don't want to bundle.
# Turn-level opt-out is handled upstream (the caller Claude inspects the user's message for
# "draft only" / "don't push" / "don't commit" / "hold off" and skips calling this helper).

set -euo pipefail

COMMIT_MSG=""
DRY_RUN=0
NO_PUSH=0
NO_MERGE=0
PATHS=()
USE_PATHS=0
TRACKED_ONLY=0

while [ $# -gt 0 ]; do
  case "$1" in
    -m|--message) COMMIT_MSG="$2"; shift 2 ;;
    --dry-run)    DRY_RUN=1; shift ;;
    --tracked-only) TRACKED_ONLY=1; shift ;;
    --no-push)    NO_PUSH=1; shift ;;
    --no-merge)   NO_MERGE=1; shift ;;
    --paths)      USE_PATHS=1; shift
                  while [ $# -gt 0 ] && [[ "$1" != --* ]] && [[ "$1" != -m ]]; do
                    PATHS+=("$1"); shift
                  done
                  ;;
    *) echo "[auto-commit] unknown arg: $1" >&2; exit 2 ;;
  esac
done

PROJECT_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || echo "")"
if [ -z "$PROJECT_ROOT" ]; then
  echo "[auto-commit] not inside a git repo — aborting." >&2
  exit 1
fi
cd "$PROJECT_ROOT"
WORKTREE_NAME=$(basename "$PROJECT_ROOT")

# Resolve the MAIN repo directory so the repo-mapping check works from a linked
# worktree. `git rev-parse --git-common-dir` returns the path to the main repo's
# .git (shared across all worktrees); its parent is the main checkout.
GIT_COMMON_DIR="$(git rev-parse --git-common-dir 2>/dev/null || echo ".git")"
GIT_COMMON_ABS="$(cd "$GIT_COMMON_DIR" 2>/dev/null && pwd)"
if [ -n "$GIT_COMMON_ABS" ]; then
  MAIN_REPO_DIR="$(dirname "$GIT_COMMON_ABS")"
else
  MAIN_REPO_DIR="$PROJECT_ROOT"
fi
PROJECT_NAME=$(basename "$MAIN_REPO_DIR")

# THIS_HOST labels any auto/<date>-<host>-<sha> firewall branch created below.
THIS_HOST="${HOSTNAME:-$(hostname)}"

# ---- Opt-IN gate (Rule 5, rev4) ----
# As of SOP 2026.05.04-rev4, auto-commit defaults to OFF. A project must
# explicitly opt in by creating `.claude/autocommit.opt-in` (any contents;
# typically a one-line `<HOSTNAME> <date>` stamp).
shopt -s nullglob
optin_markers=( .claude/autocommit.opt-in* )
shopt -u nullglob
if [ ${#optin_markers[@]} -eq 0 ]; then
  echo "[auto-commit] no .claude/autocommit.opt-in marker — skipping (Rule 5 default-off)."
  exit 0
fi

# ---- Opt-out gates (Rule 5 + 5g) — still honored as belt-and-braces ----
# Markers may be plain (.claude/reconciliation-in-progress) or suffixed
# (.claude/reconciliation-in-progress.<note>) — both forms are detected.
shopt -s nullglob
optout_markers=( .claude/autocommit.opt-out* )
recon_markers=( .claude/reconciliation-in-progress* )
shopt -u nullglob
if [ ${#optout_markers[@]} -gt 0 ]; then
  echo "[auto-commit] autocommit opt-out marker(s) present: ${optout_markers[*]} — skipping."
  exit 0
fi
if [ ${#recon_markers[@]} -gt 0 ]; then
  echo "[auto-commit] reconciliation marker(s) present (Rule 5g): ${recon_markers[*]} — skipping."
  exit 0
fi

# ---- Rule 0: goco-project-template protection ----
REMOTE_URL=$(git config --get remote.origin.url 2>/dev/null || echo "")
REMOTE_NAME=$(basename -s .git "$REMOTE_URL" 2>/dev/null || echo "")
if [ "$WORKTREE_NAME" = "goco-project-template" ] \
   || [ "$PROJECT_NAME" = "goco-project-template" ] \
   || [ "$REMOTE_NAME" = "goco-project-template" ]; then
  echo "[auto-commit] goco-project-template is READ-ONLY (Rule 0). Aborting." >&2
  exit 1
fi

# ---- Repo mapping check (Rule 5 step 1) ----
if [ -z "$REMOTE_URL" ]; then
  echo "[auto-commit] no origin remote configured. Propose running:" >&2
  echo "    gh repo create eukrit/${PROJECT_NAME} --private --source=. --push" >&2
  exit 1
fi
if [ -n "$REMOTE_NAME" ] && [ "$REMOTE_NAME" != "$PROJECT_NAME" ]; then
  echo "[auto-commit] MISMATCH: local folder '$PROJECT_NAME' vs remote '$REMOTE_NAME'." >&2
  echo "              Fix the remote or rename the folder before pushing (Rule 5)." >&2
  exit 1
fi

# ---- Mid-merge and conflict-marker gates ----
# `git add -A` does not care whether a merge is finished. It stages a file that
# still holds conflict markers, and `git commit` then records somebody else's
# conflicted merge as a finished one. In gocorp1/leka-projects that reached main
# three times (PRs #569 and #575 on 2026-08-12, #581 on 2026-08-13), each time in
# docs/build-summary.html, which the gateway serves.
#
# #581 is why the gates are functions run more than once. The Stop hook is async:
# the first check passed on a clean tree, the session then ran a conflicted
# `git merge origin/main` while verify.sh was still running, and `git add -A`
# staged the markers (which also clears the unmerged index entries). A check that
# ran minutes before the commit proves nothing about what is committed, so both
# gates run again right before staging, right before committing and before push,
# and the marker gate reads the INDEX, the tree the commit records.
# Regression test: tests/autocommit-conflict-gate-test.sh.
resolution_advice() {
  cat >&2 <<'EOM'
[auto-commit]
[auto-commit] Finish the merge first. Generated files (docs/*.html): take either
[auto-commit] side, then re-run their generator and commit its output; never
[auto-commit] hand-merge them. Append-only logs (BUILD_LOG.md, CHANGELOG.md): keep
[auto-commit] BOTH sides and renumber your entry above the default branch's top one.
[auto-commit] Then: git add <paths> && git commit, and re-run this script.
EOM
}

# $1 = stage label, so the log says which call tripped.
assert_not_mid_merge() {
  local stage="$1" in_progress="" git_dir unmerged
  git rev-parse -q --verify MERGE_HEAD       >/dev/null 2>&1 && in_progress="merge"
  git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && in_progress="${in_progress:+$in_progress, }cherry-pick"
  git rev-parse -q --verify REVERT_HEAD      >/dev/null 2>&1 && in_progress="${in_progress:+$in_progress, }revert"
  git_dir="$(git rev-parse --git-dir 2>/dev/null || echo ".git")"
  if [ -d "$git_dir/rebase-merge" ] || [ -d "$git_dir/rebase-apply" ]; then
    in_progress="${in_progress:+$in_progress, }rebase"
  fi
  # After `git add`, conflicted paths are no longer unmerged; only MERGE_HEAD
  # survives. That is why the post-staging call still matters.
  unmerged="$(git diff --name-only --diff-filter=U 2>/dev/null || true)"
  if [ -n "$in_progress" ] || [ -n "$unmerged" ]; then
    echo "[auto-commit] FAIL [${stage}]: repository is mid-${in_progress:-merge}; refusing to commit." >&2
    if [ -n "$unmerged" ]; then
      echo "[auto-commit] unmerged path(s):" >&2
      printf '%s\n' "$unmerged" | sed 's/^/                /' >&2
    fi
    resolution_advice
    exit 1
  fi
}

# Grep the INDEX for conflict markers. Uses scripts/check-conflict-markers.sh
# when the repo has it; otherwise an inline scan for the definitive markers
# (7 '<', 7 '|' or 7 '>' then a space, at line start), so a repo that took this
# script without the guard is still protected rather than silently skipped.
assert_no_conflict_markers() {
  local stage="$1" out rc=0 m
  if [ -f "./scripts/check-conflict-markers.sh" ]; then
    out="$(bash ./scripts/check-conflict-markers.sh --staged 2>&1)" || rc=$?
  else
    # Built at runtime so this file never matches itself.
    m="^($(printf '%7s' | tr ' ' '<')|$(printf '\\|%.0s' 1 2 3 4 5 6 7)|$(printf '%7s' | tr ' ' '>')) "
    out="$(git -c core.quotePath=false grep --cached -I -n -E "$m" -- . 2>/dev/null || true)"
    [ -n "$out" ] && rc=1
  fi
  if [ "$rc" -ne 0 ]; then
    echo "[auto-commit] FAIL [${stage}]: conflict markers in the staged tree." >&2
    printf '%s\n' "$out" | head -40 | sed 's/^/                /' >&2
    resolution_advice
    echo "[auto-commit] Nothing was committed, pushed or merged." >&2
    exit 1
  fi
  echo "[auto-commit] [${stage}] conflict-marker gate: clean."
}

assert_not_mid_merge "pre-verify"

# ---- Verify (Rule 5 step 2) ----
if [ -x "./scripts/verify.sh" ]; then
  echo "[auto-commit] running ./scripts/verify.sh ..."
  ./scripts/verify.sh
elif [ -x "./verify.sh" ]; then
  echo "[auto-commit] running ./verify.sh ..."
  ./verify.sh
else
  # Minimum baseline: gitleaks if available, and hub regeneration.
  if command -v gitleaks >/dev/null 2>&1; then
    echo "[auto-commit] running gitleaks (no project verify.sh) ..."
    gitleaks detect --no-git --source . --verbose || { echo "[auto-commit] gitleaks failed" >&2; exit 1; }
  fi
  if [ -x "./scripts/generate-hub-page.sh" ]; then
    echo "[auto-commit] regenerating Hub Page ..."
    ./scripts/generate-hub-page.sh
  fi
fi

# ---- Stage ----
# Re-check first: verify.sh takes minutes, and a merge started in that window is
# invisible to the pre-verify call (#581). The marker scan runs BEFORE the
# clean-tree exit below, so markers already committed on the branch (no
# MERGE_HEAD left, the #569/#575 shape) fail loudly instead of exiting 0 and
# waiting for the next run to push them.
assert_not_mid_merge "pre-stage"
assert_no_conflict_markers "pre-stage"

if [ "$USE_PATHS" -eq 1 ]; then
  if [ ${#PATHS[@]} -eq 0 ]; then
    echo "[auto-commit] --paths given with no arguments — nothing to stage." >&2
    exit 2
  fi
  echo "[auto-commit] scoped staging: ${PATHS[*]}"
  for p in "${PATHS[@]}"; do
    git add -- "$p" 2>/dev/null || echo "[auto-commit] warn: could not stage $p" >&2
  done
else
  # Sanity: anything to commit?
  if [ -z "$(git status --porcelain)" ]; then
    echo "[auto-commit] working tree clean — nothing to commit."
    exit 0
  fi
  if [ "$TRACKED_ONLY" -eq 1 ]; then
    # Stage modifications to ALREADY-TRACKED files only -- never untracked ones.
    #
    # WHY: `git add -A` has no concept of authorship. Invoked from a Stop hook it
    # stages whatever is dirty, including files another session or tool left
    # behind. On 2026-09-25 that swept 7 files / 590 lines of
    # .codex/agents/*.toml + AGENTS.md -- untracked, authored by nobody in that
    # session -- into an auto/ branch and pushed it. Every one of those files was
    # UNTRACKED, which is exactly what `git add -u` excludes.
    #
    # This is the mode a Stop hook should use, because a hook cannot know what the
    # session touched. A human or agent calling this deliberately can still pass
    # --paths for an explicit scope, or neither flag for the historical add -A.
    echo "[auto-commit] tracked-only staging (git add -u; untracked files left alone)"
    git add -u
  else
    git add -A
  fi
fi

# Second sanity after staging — scoped staging may have picked up nothing
if [ -z "$(git diff --cached --name-only)" ]; then
  echo "[auto-commit] nothing staged — nothing to commit."
  exit 0
fi

# ---- Rule 5i default-branch firewall (rev6) ----
# If we're on main/master and the staged change isn't a small docs/log-only
# update, create an auto/<date>-<host>-<sha> branch first. Guarantees a PR
# exists for every non-trivial change.
CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
DEFAULT_BRANCH=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@' || echo "main")

NEEDS_AUTO_BRANCH=0
if [ "$CURRENT_BRANCH" = "$DEFAULT_BRANCH" ] || [ "$CURRENT_BRANCH" = "main" ] || [ "$CURRENT_BRANCH" = "master" ]; then
  STAGED_COUNT=$(git diff --cached --name-only | wc -l | tr -d ' ')
  if [ "$STAGED_COUNT" -gt 5 ]; then
    NEEDS_AUTO_BRANCH=1
  else
    while IFS= read -r f; do
      [ -z "$f" ] && continue
      case "$f" in
        docs/*|BUILD_LOG.md|CHANGELOG.md|README.md|*.md) : ;;
        *) NEEDS_AUTO_BRANCH=1; break ;;
      esac
    done < <(git diff --cached --name-only)
  fi
fi

if [ "$NEEDS_AUTO_BRANCH" -eq 1 ]; then
  TODAY_SLUG=$(date +%Y-%m-%d)
  SHORT_SHA=$(git rev-parse --short HEAD 2>/dev/null || echo "init")
  AUTO_BRANCH="auto/${TODAY_SLUG}-${THIS_HOST}-${SHORT_SHA}"
  echo "[auto-commit] Rule 5i firewall: ${STAGED_COUNT:-?} staged file(s) on '${CURRENT_BRANCH}' — checking out '${AUTO_BRANCH}'"
  if git checkout -b "$AUTO_BRANCH" 2>/dev/null; then
    CURRENT_BRANCH="$AUTO_BRANCH"
  else
    echo "[auto-commit] failed to create '${AUTO_BRANCH}' — aborting before commit so nothing lands on '${DEFAULT_BRANCH}'." >&2
    exit 1
  fi
fi

# ---- Last gate before the commit ----
# What `git commit` will actually record: MERGE_HEAD (staging clears the unmerged
# entries but not the merge state) and the staged bytes.
assert_not_mid_merge "pre-commit"
assert_no_conflict_markers "pre-commit"

# ---- Dry-run exit ----
if [ "$DRY_RUN" -eq 1 ]; then
  echo "[auto-commit] --dry-run — staged changes (not committing):"
  git --no-pager diff --cached --stat
  exit 0
fi

# ---- Commit message ----
if [ -z "$COMMIT_MSG" ]; then
  CHANGED=$(git diff --cached --name-only | head -5 | paste -sd "," -)
  COUNT=$(git diff --cached --name-only | wc -l | tr -d ' ')
  COMMIT_MSG="chore: auto-commit (${COUNT} file(s): ${CHANGED}...)"
fi

git commit -m "$COMMIT_MSG"

# ---- Push ----
if [ "$NO_PUSH" -eq 1 ]; then
  echo "[auto-commit] --no-push — commit made locally."
  exit 0
fi

# Before anything leaves this machine: after the commit the index and HEAD's tree
# are the same bytes, so this also covers markers inherited from earlier commits.
assert_no_conflict_markers "pre-push"

# CURRENT_BRANCH was set earlier (Rule 5i firewall block); reuse it here.
# Push; set upstream on first push from a new branch
if git rev-parse --abbrev-ref --symbolic-full-name "@{u}" >/dev/null 2>&1; then
  git push
else
  git push -u origin "$CURRENT_BRANCH"
fi

PUSHED_SHA=$(git rev-parse HEAD)

# Feature-branch test shared by the PR-create and merge steps below.
IS_FEATURE=0
if [ "$CURRENT_BRANCH" != "$DEFAULT_BRANCH" ] && [ "$CURRENT_BRANCH" != "main" ] && [ "$CURRENT_BRANCH" != "master" ]; then
  IS_FEATURE=1
fi

# ---- Open PR (Rule 5 step 4a) ----
# The PR must exist BEFORE the CI gate polls: this repo's checks (verify,
# semgrep, trivy, build-check) trigger on pull_request, not
# on a feature-branch push, so gating first found zero runs and passed
# vacuously (observed on leka-minigolf's v0.9.2 ship, its PR #24). Create → gate → merge.
PR_CREATED=0
if [ "$NO_MERGE" -eq 0 ] && [ "$IS_FEATURE" -eq 1 ] && command -v gh >/dev/null 2>&1; then
  echo "[auto-commit] opening PR for ${CURRENT_BRANCH} → ${DEFAULT_BRANCH} (pre-gate, so pull_request checks run) ..."
  gh pr create --fill --base "$DEFAULT_BRANCH" --head "$CURRENT_BRANCH" 2>/dev/null || true
  PR_CREATED=1
fi

# ---- CI/CD gate (Rule 5 step 4.5) ----
# Wait for Cloud Build + GitHub Actions on this commit; abort merge on failure.
# Block on direct-to-main pushes too: surface the failing build URL even though
# we can't un-push (the next commit becomes the rollback driver).
# DEFAULT_BRANCH was set earlier (Rule 5i firewall block); reuse it here.
CI_OK=1
if [ -x "./scripts/check-ci-status.sh" ]; then
  echo "[auto-commit] running CI/CD gate for ${PUSHED_SHA:0:12} ..."
  # A fresh PR's runs take a few seconds to register — the grace window keeps
  # the gate polling instead of letting the no-CI fallback declare OK early.
  GRACE_ARGS=""
  [ "$PR_CREATED" -eq 1 ] && GRACE_ARGS="--grace 60"
  if ./scripts/check-ci-status.sh "$PUSHED_SHA" $GRACE_ARGS; then
    CI_OK=1
  else
    CI_RC=$?
    CI_OK=0
    echo "[auto-commit] CI/CD gate failed (rc=${CI_RC}) — admin-merge BLOCKED." >&2
  fi
else
  echo "[auto-commit] no scripts/check-ci-status.sh — skipping CI gate (run bootstrap-hub-pages.sh to install)."
fi

# ---- Auto-merge feature branches (Rule 5 step 4b) ----
if [ "$NO_MERGE" -eq 0 ] && [ "$IS_FEATURE" -eq 1 ]; then
  if [ "$CI_OK" -ne 1 ]; then
    echo "[auto-commit] feature branch ${CURRENT_BRANCH} pushed, PR left open, NOT merged — fix CI then re-run." >&2
    exit 1
  fi
  if command -v gh >/dev/null 2>&1; then
    echo "[auto-commit] admin-squash-merging PR for ${CURRENT_BRANCH} → ${DEFAULT_BRANCH} ..."
    if [ "$(git rev-parse --git-dir)" = "$(git rev-parse --git-common-dir)" ]; then
      gh pr merge --admin --squash --delete-branch "$CURRENT_BRANCH"
    else
      # Linked worktree: --delete-branch would try to check out the default
      # branch HERE, but the primary tree already holds it, so gh dies with
      # "'main' is already used by worktree at ..." AFTER the merge — nonzero
      # exit and the remote branch survives. Merge without it, then do the
      # cleanup gh would have done, minus any local checkout.
      gh pr merge --admin --squash "$CURRENT_BRANCH"
      git push origin --delete "$CURRENT_BRANCH" \
        || echo "[auto-commit] warn: could not delete remote branch ${CURRENT_BRANCH} (may already be gone)." >&2
      if [ "$(git -C "$MAIN_REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null)" = "$DEFAULT_BRANCH" ]; then
        echo "[auto-commit] ff-only pulling ${DEFAULT_BRANCH} in primary tree ${MAIN_REPO_DIR} ..."
        git -C "$MAIN_REPO_DIR" pull --ff-only \
          || echo "[auto-commit] warn: ff-only pull failed — pull ${DEFAULT_BRANCH} in ${MAIN_REPO_DIR} manually." >&2
      else
        echo "[auto-commit] primary tree ${MAIN_REPO_DIR} is not on ${DEFAULT_BRANCH} — pull it manually."
      fi
    fi
  else
    echo "[auto-commit] gh CLI not installed; push done but PR not auto-merged." >&2
  fi
fi

echo "[auto-commit] done — ${PROJECT_NAME} @ ${CURRENT_BRANCH}"
