#!/bin/bash
# check-branch-base.sh — warn when this branch was cut from a stale base.
#
# Reports how far the current branch's merge-base is behind the integration
# branch, and — the part that actually matters — WHICH conventions and
# directories landed on it in the meantime.
#
# CANONICAL COPY (Rule 21). This file is the source; copies in other repos are
# deployments. Fix it here, then adopt it where it is wanted — one repo at a
# time, reading the diff first. Never edit a repo's copy and expect the fleet
# to follow.
#
# Usage:
#   ./scripts/check-branch-base.sh                 # human output, fetches first
#   ./scripts/check-branch-base.sh --format=hook   # terse, for a SessionStart hook
#   ./scripts/check-branch-base.sh --no-fetch      # skip the network call
#   ./scripts/check-branch-base.sh --verbose       # explain silent/skipped runs
#
# Tuning, in order of precedence (environment beats file beats built-in):
#   BRANCH_BASE_QUIET_MAX      silent below this many commits behind  (25)
#   BRANCH_BASE_INFO_MAX       'note' up to here, 'STALE BASE' above  (40)
#   BRANCH_BASE_INTEGRATION    integration ref            (auto-detected)
#   BRANCH_BASE_FETCH_TIMEOUT  seconds before giving up on the fetch   (15)
#   BRANCH_BASE_CONFIG         per-repo file      (.claude/branch-base.conf)
#
# The path lists below are a FLEET-WIDE baseline. A repo adds its own without
# forking this script by committing .claude/branch-base.conf — see the block
# headed 'Per-repo additions', and scripts/branch-base.conf.example.
#
# ALWAYS exits 0. This is a warning, never a gate — see the closing note.
#
# Why it exists: vendors PR #210 was written in a worktree 65 commits behind
# main. The cost was not the merge conflict, it was the duplicated work — the
# same Slack channel had already been swept by a directory added since, the
# build-log convention had moved to BUILD_LOG.d/ fragments, a .gitleaks.toml
# was written from scratch that main already had, and a costing convention had
# changed. None of that was discoverable from inside the stale worktree.

set -u

FORMAT="human"
DO_FETCH=1
VERBOSE=0
FETCH_TIMEOUT="${BRANCH_BASE_FETCH_TIMEOUT:-15}"

for arg in "$@"; do
  case "$arg" in
    --format=hook)  FORMAT="hook" ;;
    --format=human) FORMAT="human" ;;
    --no-fetch)     DO_FETCH=0 ;;
    --verbose|-v)   VERBOSE=1 ;;
    --help|-h)
      # To the first blank line, so the range cannot drift out of date and
      # truncate mid-sentence the way the hardcoded one did.
      sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *)
      echo "check-branch-base: unknown argument '$arg' (ignored)" >&2 ;;
  esac
done

# Thresholds. Below QUIET_MAX the script says nothing at all — a handful of
# commits behind is normal, and a guard that fires every session gets muted.
#
# 25 is MEASURED, not guessed. Across 380 live worktrees in every repo on
# NCORE100 (2026-09-27, scripts/measure-branch-base-distribution.sh) the
# merge-base distance to each repo's default branch was:
#
#   median 6 · p75 16 · p83 25 · p90 41 · max 291
#
#   QUIET_MAX     10    15    20    25    30    40
#   fires on      39%   28%   20%   17%   14%   11%
#
# At the original 10 it fired on nearly two in five worktrees; that is the
# muting failure mode described above, not a guard. 25 silences 83% and keeps
# the top sixth, where the duplicated-work risk actually lives.
#
# It does NOT sit in a gap in the distribution — below 50 the values are dense,
# with no run of 5 consecutive unused counts. An earlier version of this comment
# claimed a gap at 25->30->39; that was an artifact of sampling only the eight
# busiest repos, where the median is 12 rather than 6. There is no natural
# break to snap to, so this is a judgement about acceptable noise, and anything
# from roughly 20 to 30 is equally defensible (20% -> 14%).
#
# Re-measure before changing it. The distribution is a property of how many
# long-lived worktrees the fleet runs, not of this script, and the stale tail is
# spread across many repos (leka-projects 7, vendors 6, areda-projects 5, ...)
# rather than being one repo's habit.
QUIET_MAX="${BRANCH_BASE_QUIET_MAX:-25}"
INFO_MAX="${BRANCH_BASE_INFO_MAX:-40}"

# ---------------------------------------------------------------------------
# Paths whose change on the integration branch means "the way we work moved".
# These are what cause duplicated work; a raw commit count does not.
#
# FLEET-WIDE BASELINE — every entry here should be meaningful in an arbitrary
# repo in this workspace. Anything that names a directory, module or convention
# belonging to ONE repo goes in that repo's .claude/branch-base.conf instead,
# not here: a baseline that lists another project's files is noise everywhere
# it is deployed, and noise is how a warning gets muted.
# ---------------------------------------------------------------------------
CONVENTION_PATHS=(
  "CLAUDE.md"
  ".claude/settings.json"
  "verify.sh"
  ".gitattributes"
  ".gitleaks.toml"
  "hub.config.json"
  "manifest.json"
  "cloudbuild.yaml"
  "PROJECT_INDEX.md"
  "COLLABORATORS.md"
  "SECURITY.md"
  "BUILD_LOG.d/README.md"
  "scripts/*.sh"
  ".github/workflows/*"
  ".github/CODEOWNERS"
)

# Shared code — not a convention, but rebuilding a helper that already moved is
# the same wasted work by another name. The baseline can only assume the naming
# patterns the fleet actually shares: an underscore-prefixed module under
# scripts/ is this workspace's helper convention, and src/common/ is the
# vendored-shared-module directory. Name your real ones in the per-repo file.
SHARED_CODE_PATHS=(
  "scripts/_*.py"
  "src/common/*"
)

say() { [ "$VERBOSE" = "1" ] && echo "check-branch-base: $*" >&2; return 0; }
quiet_exit() { say "$*"; exit 0; }

# ---------------------------------------------------------------------------
# Preconditions — every failure here is silent unless --verbose.
# ---------------------------------------------------------------------------
git rev-parse --git-dir >/dev/null 2>&1 || quiet_exit "not a git repository"

# ---------------------------------------------------------------------------
# Per-repo additions. Optional, committed, and APPENDED to the baseline above
# rather than replacing it — so a repo gains its own conventions without also
# opting out of the fleet's, which is the failure mode of a fork.
#
#   .claude/branch-base.conf
#     CONVENTION_PATHS_EXTRA=( "data_paths.py" "vendor-template/*" )
#     SHARED_CODE_PATHS_EXTRA=( "scripts/build_log_release.py" )
#     QUIET_MAX=40          # optional; an env var still overrides this
#
# Sourced, not parsed. That is not a new trust boundary: this script is itself
# a committed file in the same repo and already runs at session start, so a
# branch that can write the conf can equally write the script.
# ---------------------------------------------------------------------------
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || echo .)"
CONFIG_FILE="${BRANCH_BASE_CONFIG:-$REPO_ROOT/.claude/branch-base.conf}"
if [ -f "$CONFIG_FILE" ]; then
  CONVENTION_PATHS_EXTRA=()
  SHARED_CODE_PATHS_EXTRA=()
  # shellcheck disable=SC1090
  if . "$CONFIG_FILE"; then
    [ "${#CONVENTION_PATHS_EXTRA[@]}" -gt 0 ] && CONVENTION_PATHS+=("${CONVENTION_PATHS_EXTRA[@]}")
    [ "${#SHARED_CODE_PATHS_EXTRA[@]}" -gt 0 ] && SHARED_CODE_PATHS+=("${SHARED_CODE_PATHS_EXTRA[@]}")
    say "loaded $CONFIG_FILE (+${#CONVENTION_PATHS_EXTRA[@]} convention, +${#SHARED_CODE_PATHS_EXTRA[@]} shared)"
  else
    # A broken conf must not take the session start down with it.
    say "$CONFIG_FILE failed to load — continuing on the baseline alone"
  fi
fi

# Environment beats the file, which beats the built-in default.
[ -n "${BRANCH_BASE_QUIET_MAX:-}" ] && QUIET_MAX="$BRANCH_BASE_QUIET_MAX"
[ -n "${BRANCH_BASE_INFO_MAX:-}" ] && INFO_MAX="$BRANCH_BASE_INFO_MAX"

git remote get-url origin >/dev/null 2>&1 || quiet_exit "no 'origin' remote configured"

# Resolve the integration branch: honour an explicit override, else origin/HEAD,
# else whichever of main/master the remote actually has.
INTEGRATION="${BRANCH_BASE_INTEGRATION:-}"
if [ -z "$INTEGRATION" ]; then
  if head_ref=$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null); then
    INTEGRATION="${head_ref#refs/remotes/}"
  elif git rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
    INTEGRATION="origin/main"
  elif git rev-parse --verify --quiet origin/master >/dev/null 2>&1; then
    INTEGRATION="origin/master"
  else
    quiet_exit "cannot determine the integration branch"
  fi
fi
REMOTE_BRANCH="${INTEGRATION#origin/}"

CURRENT="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)"
[ "$CURRENT" = "HEAD" ] && quiet_exit "detached HEAD — nothing to compare"

# Being ON the integration branch is not a stale base; `git pull` is the answer
# there, and nagging about it is not this script's job.
[ "$CURRENT" = "$REMOTE_BRANCH" ] && quiet_exit "on $REMOTE_BRANCH itself — not a feature branch"

# ---------------------------------------------------------------------------
# Fetch. Without this the whole check is theatre: a stale origin/main ref
# reports 0 behind, which is exactly the false all-clear that let #210 happen.
# ---------------------------------------------------------------------------
FETCH_NOTE=""
if [ "$DO_FETCH" = "1" ]; then
  if command -v timeout >/dev/null 2>&1; then
    FETCH_OK=0
    timeout "$FETCH_TIMEOUT" git fetch --quiet origin "$REMOTE_BRANCH" >/dev/null 2>&1 && FETCH_OK=1
  else
    # No coreutils timeout (some minimal images): lean on git's own stall guard
    # so a dead network cannot hang a session start indefinitely.
    FETCH_OK=0
    GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME="$FETCH_TIMEOUT" \
      git fetch --quiet origin "$REMOTE_BRANCH" >/dev/null 2>&1 && FETCH_OK=1
  fi
  if [ "$FETCH_OK" = "1" ]; then
    say "fetched origin/$REMOTE_BRANCH"
  else
    # Offline is common and fine. Say so in the report rather than reporting a
    # confidently wrong count from a stale ref.
    FETCH_NOTE="count is from a possibly stale ref — 'git fetch origin $REMOTE_BRANCH' failed (offline?)"
    say "$FETCH_NOTE"
  fi
else
  FETCH_NOTE="--no-fetch given — count is only as fresh as the local ref"
  say "$FETCH_NOTE"
fi

git rev-parse --verify --quiet "$INTEGRATION" >/dev/null 2>&1 \
  || quiet_exit "$INTEGRATION does not exist locally"

BASE="$(git merge-base HEAD "$INTEGRATION" 2>/dev/null)" || BASE=""
[ -n "$BASE" ] || quiet_exit "no common ancestor with $INTEGRATION"

BEHIND="$(git rev-list --count "${BASE}..${INTEGRATION}" 2>/dev/null || echo 0)"
BASE_DATE="$(git log -1 --format=%ad --date=short "$BASE" 2>/dev/null || echo 'unknown date')"
BASE_SHORT="$(git rev-parse --short "$BASE" 2>/dev/null || echo '?')"

if [ "$BEHIND" -lt "$QUIET_MAX" ]; then
  say "base is $BEHIND commit(s) behind $INTEGRATION — below the $QUIET_MAX threshold, staying quiet"
  exit 0
fi

# ---------------------------------------------------------------------------
# What actually changed.
# ---------------------------------------------------------------------------
changed_paths() {
  # Added or modified only; a deletion on main is not a duplication risk.
  git diff --name-only --diff-filter=AM "${BASE}..${INTEGRATION}" -- "$@" 2>/dev/null | sort -u
}

CONVENTIONS="$(changed_paths "${CONVENTION_PATHS[@]}")"
SHARED="$(changed_paths "${SHARED_CODE_PATHS[@]}")"

# New top-level directories: present in the integration tree, absent at the base.
# An exact set comparison, not a diff heuristic — a directory can gain files
# without being new, and that is not the question being asked.
#
# Ordered by file count, largest first, because the list gets capped: sorted
# alphabetically the cap drops entries at random, and in the #210 case it would
# have hidden education-furniture/ — the one directory that mattered — behind
# "(+20 more)". Size is a decent proxy for "substantive work you might redo".
NEW_DIRS="$(
  awk 'NR==FNR { is_new[$0]=1; next } is_new[$2] { print $2 }' \
    <(comm -13 \
        <(git ls-tree -d --name-only "$BASE" 2>/dev/null | sort) \
        <(git ls-tree -d --name-only "$INTEGRATION" 2>/dev/null | sort)) \
    <(git ls-tree -r --name-only "$INTEGRATION" 2>/dev/null \
        | awk -F/ 'NF>1 { c[$1]++ } END { for (d in c) print c[d], d }' \
        | sort -k1,1nr -k2,2)
)"

# Pending build-log fragments name the work that is in flight elsewhere.
NEW_FRAGMENTS="$(git diff --name-only --diff-filter=A "${BASE}..${INTEGRATION}" -- 'BUILD_LOG.d/*.md' 2>/dev/null \
  | grep -v 'BUILD_LOG.d/README.md' | sort -u)"

# Collapse a newline-separated list on stdin into "a, b, c", capped at $1
# entries with a "(+N more)" tail. An uncapped list on a very stale branch runs
# to dozens of entries and stops being read, which defeats the whole point.
join_capped() {
  local max="$1" all n shown
  all="$(cat)"
  [ -z "$all" ] && return 0
  n="$(printf '%s\n' "$all" | grep -c .)"
  shown="$(printf '%s\n' "$all" | head -n "$max" | paste -sd, - | sed 's/,/, /g')"
  if [ "$n" -gt "$max" ]; then
    printf '%s (+%d more)\n' "$shown" "$((n - max))"
  else
    printf '%s\n' "$shown"
  fi
}

# List caps scale with severity: the prominent tier has earned more of the
# reader's attention, and a very stale branch is exactly where the interesting
# entry sits further down the list. At the #210 base, education-furniture/ —
# the directory whose existence made the work redundant — ranks 9th by size.
if [ "$BEHIND" -gt "$INFO_MAX" ]; then
  SEVERITY="STALE BASE"
  CAP_CONV=12; CAP_DIRS=15; CAP_SHARED=8; CAP_FRAG=8
else
  SEVERITY="note"
  CAP_CONV=8;  CAP_DIRS=8;  CAP_SHARED=5; CAP_FRAG=5
fi

# A linked worktree has a .git *file*, not a directory. Worth surfacing: the
# incident happened in one, and a worktree's staleness is easy to forget.
WORKTREE_NOTE=""
[ -f "$(git rev-parse --show-toplevel 2>/dev/null)/.git" ] && WORKTREE_NOTE=" (worktree)"

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
if [ "$FORMAT" = "hook" ]; then
  echo "[$SEVERITY] branch '$CURRENT'$WORKTREE_NOTE was cut $BEHIND commits behind $INTEGRATION"
  echo "            last common commit $BASE_SHORT, $BASE_DATE"
else
  echo ""
  echo "=== branch base check ==="
  echo "branch base is $BEHIND commits behind $INTEGRATION (last common commit $BASE_SHORT, $BASE_DATE)"
fi

[ -n "$CONVENTIONS" ] && \
  echo "since then $INTEGRATION changed conventions in: $(printf '%s\n' "$CONVENTIONS" | join_capped "$CAP_CONV")"

[ -n "$SHARED" ] && \
  echo "shared code changed: $(printf '%s\n' "$SHARED" | join_capped "$CAP_SHARED")"

if [ -n "$NEW_DIRS" ]; then
  DIRS_SLASHED="$(printf '%s\n' "$NEW_DIRS" | sed 's;$;/;')"
  echo "new top-level directories on $INTEGRATION: $(printf '%s\n' "$DIRS_SLASHED" | join_capped "$CAP_DIRS")"
fi

[ -n "$NEW_FRAGMENTS" ] && \
  echo "build-log fragments added since: $(printf '%s\n' "$NEW_FRAGMENTS" | join_capped "$CAP_FRAG")"

[ -n "$FETCH_NOTE" ] && echo "caveat: $FETCH_NOTE"

echo "run: git fetch origin $REMOTE_BRANCH && git merge $INTEGRATION"

if [ "$BEHIND" -gt "$INFO_MAX" ] && [ -n "${NEW_DIRS}${CONVENTIONS}" ]; then
  echo "Read the listed directories and conventions before starting — work done on"
  echo "this base may duplicate what already landed."
fi

[ "$FORMAT" = "human" ] && echo ""

# Why warn, never block: working from an older base is sometimes correct (a
# hotfix onto a release point, a deliberate bisect, a branch parked in review).
# A hard failure here would be bypassed within a day and then ignored, which is
# strictly worse than a warning that is actually read.
exit 0
