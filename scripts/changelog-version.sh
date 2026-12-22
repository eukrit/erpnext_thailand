#!/usr/bin/env bash
# ============================================================================
# changelog-version.sh — stop two concurrent PRs from claiming the same version
# ============================================================================
# The version of a release is chosen at AUTHORING time (typed into BUILD_LOG.md
# / CHANGELOG.md, then read back by generate-build-summary.sh) but only becomes
# real at MERGE time. Nothing used to notice the gap: a PR's own CI stays green
# because its branch predates the competing merge, and GitHub reports MERGEABLE
# right up until the changelog conflict shows up on rebase.
#
# WHERE THE COLLISIONS ACTUALLY COME FROM. Every recorded occurrence in this
# repo (v5.3.2, v5.3.8, v5.3.11) collided with a version that was sitting in
# another OPEN PR at the time of authoring, not one already released on main.
# So checking the local entry against origin/<default> alone would have caught
# none of them at the moment it mattered. The claimed set has to include peers:
#
#   claimed = every version in origin/<default>'s log          (released)
#           ∪ EVERY version another pushed branch's log has
#             that origin/<default>'s does not                 (in flight)
#
# Branch tips are the whole in-flight set — a PR that isn't pushed can't
# conflict with anything. A peer contributes every entry it adds, not just its
# top one: a PR that cuts several builds before it merges holds all of them.
# This used to read the top entry only, on the theory that older entries were
# already released. They are not — on 2026-10-15 PR #64 held v0.15.58, v0.15.59
# and v0.15.60, and `--next` offered v0.15.58 to PR #65 because only v0.15.60
# was counted.
#
# Squash-merge means a merged branch's tip is never an ancestor of main, so
# `merge-base --is-ancestor` cannot identify stale branches. It doesn't need to:
# a merged branch's versions are already in the default branch's history, so
# the difference above removes them and they cost nothing. A genuinely abandoned branch
# holding a FUTURE number is the one case that over-claims — which is why every
# message below names the claiming ref, so it's obvious when the answer is
# "delete that dead branch" rather than "renumber".
#
# Modes:
#   --check   (default) exit 1 if this branch's top version is already claimed,
#             exit 3 if the build summary is stale. TWO DIFFERENT PROBLEMS with two
#             different fixes, so they get two different codes — a caller that
#             collapses them tells the reader to go hunting for a competing branch
#             that does not exist.
#   --next    print the next free version to stdout and exit 0
#   --fix     renumber this branch's top entry to the next free version and
#             regenerate docs/build-summary.html
#
# Exit: 0 clean or skipped · 1 collision / inconsistency · 2 usage error
#
# Set SKIP_VERSION_CHECK=1 to disable (the logged hotfix valve, same convention
# as SKIP_ROUTER_CHECK for Rules 15/16).
# ============================================================================
set -euo pipefail

MODE=check
case "${1:-}" in
  ""|--check) MODE=check ;;
  --next)     MODE=next ;;
  --fix)      MODE=fix ;;
  -h|--help)  sed -n '2,51p' "$0"; exit 0 ;;
  *) echo "usage: $0 [--check|--next|--fix]" >&2; exit 2 ;;
esac

# Everything diagnostic goes to stderr so `--next` has a clean stdout that
# callers can capture: NEXT=$(./scripts/changelog-version.sh --next)
say() { echo "[changelog-version] $*" >&2; }

if [ "${SKIP_VERSION_CHECK:-0}" = "1" ]; then
  say "SKIP_VERSION_CHECK=1 — skipping."
  exit 0
fi

cd "$(git rev-parse --show-toplevel 2>/dev/null || echo .)"

# ---- which log file? Same precedence as generate-build-summary.sh ----------
LOG_FILE=""
for f in BUILD_LOG.md CHANGELOG.md; do
  [ -f "$f" ] && { LOG_FILE="$f"; break; }
done
if [ -z "$LOG_FILE" ]; then
  say "no BUILD_LOG.md or CHANGELOG.md — skipping."
  exit 0
fi

# Print every parseable version in a log stream, in file order (top entry first).
#
# Matches the header shapes generate-build-summary.sh accepts:
#   ## v5.3.11 — 2026-07-28    ## 1.4.2 - 2026-04-22    ## [1.4.2] | 2026-04-22
# Requires whitespace, "]" or end-of-line right after the X.Y.Z, so a suffixed
# header (## v1.2.3-rc1) is skipped rather than mis-read as 1.2.3 — this
# under-claims, which is the safe direction. No bracket expression is used on
# the separator: with no UTF-8 locale (Git Bash) bash/sed match bytes, and a
# class would only ever match one byte of a 3-byte em dash.
_versions() {
  sed -nE 's/^##[[:space:]]+\[?v?([0-9]+\.[0-9]+\.[0-9]+)\]?([[:space:]].*)?$/\1/p'
}

# ---- self-check: the log as it already stands ------------------------------
# Everything below this line is about the version this branch is ADDING. It
# needs an origin, it needs a new entry, and it skips when either is absent —
# three separate `exit 0` paths, none of which ever reads the rest of the file.
# So a log that ALREADY contains the same number twice sails through every one
# of them: the top entry is free, therefore "clean".
#
# Not hypothetical. A fleet sweep of 78 workspace projects found 22 in exactly
# that state — tensile-technic with v0.11.0 three times, areda-website with the
# same number under two different header shapes (`## v1.12.0 —` and
# `## [1.12.0] -`). Run against storage, which carries two v0.4.7 entries, this
# script reported "nothing here can collide. Skipping." and exited 0.
#
# Hence: whole file, every mode, no network, before any skip can fire. This half
# is pure detection and cannot fail open — which also makes the guard useful on
# an offline machine, where the remote survey downgrades itself to advisory.
_self_check() {
  local dupes v lines
  dupes=$(_versions < "$LOG_FILE" | sort | uniq -d) || true
  [ -n "$dupes" ] || return 0
  say "DUPLICATE VERSIONS already in $LOG_FILE:"
  for v in $dupes; do
    lines=$(grep -nE "^##[[:space:]]+\[?v?${v//./\\.}\]?([[:space:]]|$)" "$LOG_FILE" \
            | cut -d: -f1 | tr '\n' ' ')
    say "  v$v at line(s): $lines"
  done
  say "  Two entries cannot share a number: generate-build-summary.sh renders"
  say "  both, and any page stamping 'the latest version' reads only the first"
  say "  header — so a collision further down is invisible in every artifact."
  say "  Renumber the later entry to a free patch number beside its neighbours."
  return 1
}

# Deliberately fatal in every mode, including --next and --fix. Both compute
# "the next free version" from this file, and neither answer means anything
# while the file still contradicts itself.
_self_check || exit 1

MINE=$(_versions < "$LOG_FILE" | head -1 || true)
if [ -z "$MINE" ]; then
  say "no parseable '## vX.Y.Z' header in $LOG_FILE — skipping."
  exit 0
fi

# ---- remote survey ---------------------------------------------------------
if ! git remote get-url origin >/dev/null 2>&1; then
  say "no 'origin' remote — skipping."
  exit 0
fi

# Explicit refspec: a CI checkout or a worktree may have a narrowed
# remote.origin.fetch that only tracks the default branch, and peers are the
# whole point of this check.
ONLINE=1
if ! git fetch --quiet --prune origin '+refs/heads/*:refs/remotes/origin/*' 2>/dev/null; then
  ONLINE=0
  say "could not reach 'origin' — using the local remote-tracking refs, ADVISORY ONLY."
fi

DEFAULT=$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null \
          | sed 's@^refs/remotes/origin/@@' || true)
[ -n "$DEFAULT" ] || DEFAULT=main
if ! git rev-parse --verify --quiet "refs/remotes/origin/$DEFAULT" >/dev/null; then
  say "origin/$DEFAULT not present locally — skipping."
  exit 0
fi

# This branch's own pushed ref must be excluded or it claims our version and we
# collide with ourselves. The checked-out branch is the answer whenever there is
# one; GITHUB_HEAD_REF is the fallback for the case that has none, a GitHub
# Actions pull_request run, where the checkout is a detached head/base merge ref.
# In that order, not the reverse: GITHUB_HEAD_REF is exported to everything in
# the job, so preferring it would make any repo operated on inside a workflow —
# a fixture, a nested clone, a scaffolded project under test — believe it is the
# workflow's PR branch and fail to exclude its real one.
SELF=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
if [ -z "$SELF" ] || [ "$SELF" = "HEAD" ]; then
  SELF="${GITHUB_HEAD_REF:-}"
fi
if [ -z "$SELF" ] || [ "$SELF" = "HEAD" ]; then
  say "detached HEAD and no GITHUB_HEAD_REF — cannot exclude this branch's own"
  say "remote ref, which would self-collide. Skipping."
  exit 0
fi

# BUILD_LOG.md wins over CHANGELOG.md, matching the local precedence above.
_log_for_ref() {
  git show "$1:BUILD_LOG.md" 2>/dev/null \
    || git show "$1:CHANGELOG.md" 2>/dev/null \
    || true
}

# Only a branch that INTRODUCES a top entry can collide. Check this BEFORE
# surveying every remote branch: Dependabot PRs and non-release commits exit
# immediately without reading 100+ peer changelogs. (--next always surveys.)
if [ "$MODE" != next ]; then
  MERGE_BASE=$(git merge-base HEAD "refs/remotes/origin/$DEFAULT" 2>/dev/null || true)
  if [ -z "$MERGE_BASE" ]; then
    say "no merge base with origin/$DEFAULT (shallow clone?) — skipping."
    exit 0
  fi
  BASE_VERSION=$(_log_for_ref "$MERGE_BASE" | _versions | head -1 || true)
  if [ -n "$BASE_VERSION" ] && [ "$BASE_VERSION" = "$MINE" ]; then
    say "v$MINE is inherited from the merge base — this branch adds no new entry, so"
    say "nothing here can collide. Skipping."
    exit 0
  fi
fi

# CLAIMS is "<version> <claiming ref>" per line.
CLAIMS=""
DEFAULT_TOP=""
DEFAULT_VERSIONS=$(_log_for_ref "refs/remotes/origin/$DEFAULT" | _versions)
while IFS= read -r v; do
  [ -n "$v" ] || continue
  [ -n "$DEFAULT_TOP" ] || DEFAULT_TOP="$v"
  CLAIMS="${CLAIMS}${v} origin/${DEFAULT}"$'\n'
done <<< "$DEFAULT_VERSIONS"

# Pre-filter peer branches in ONE `git cat-file --batch-check` pass when there
# are many remote branches: any peer whose active log blob OID equals
# origin/<default>'s log blob OID (or has no log file) cannot contribute new
# versions, avoiding 4-5 forks per branch across 100+ branches while keeping
# small 1-3 branch repos/fixtures fork-minimal.
PEER_REFS=()
while IFS= read -r ref; do
  short="${ref#refs/remotes/origin/}"
  case "$short" in "$DEFAULT"|HEAD|"$SELF") continue ;; esac
  PEER_REFS+=("$ref")
done < <(git for-each-ref --format='%(refname)' refs/remotes/origin/)

CHANGED_PEERS=()
if [ "${#PEER_REFS[@]}" -gt 3 ]; then
  DEF_BLOB=$(git rev-parse -q --verify "refs/remotes/origin/$DEFAULT:BUILD_LOG.md" 2>/dev/null \
    || git rev-parse -q --verify "refs/remotes/origin/$DEFAULT:CHANGELOG.md" 2>/dev/null || true)
  DEF_BLOB="${DEF_BLOB%$'\r'}"
  i=0
  while IFS= read -r status_oid; do
    status_oid="${status_oid%$'\r'}"
    if [ -n "$status_oid" ] && [ "$status_oid" != "$DEF_BLOB" ]; then
      CHANGED_PEERS+=("${PEER_REFS[$i]}")
    fi
    i=$((i + 1))
  done < <(
    for ref in "${PEER_REFS[@]}"; do
      printf '%s:BUILD_LOG.md\n%s:CHANGELOG.md\n' "$ref" "$ref"
    done | git cat-file --batch-check 2>/dev/null \
    | awk '
        NR % 2 == 1 { oid = ($2 == "blob") ? $1 : ""; next }
        {
          if (oid == "" && $2 == "blob") oid = $1
          print oid
        }
      '
  )
else
  CHANGED_PEERS=(${PEER_REFS[@]+"${PEER_REFS[@]}"})
fi

# A peer claims every version it has that the default branch does not. Already
# released ones are dropped rather than double-claimed, so a version on both is
# attributed to origin/<default> and a merged branch contributes nothing.
for ref in ${CHANGED_PEERS[@]+"${CHANGED_PEERS[@]}"}; do
  short="${ref#refs/remotes/origin/}"
  while IFS= read -r v; do
    [ -n "$v" ] && CLAIMS="${CLAIMS}${v} origin/${short}"$'\n'
  done < <(_log_for_ref "$ref" | _versions \
           | grep -vxF -f <(printf '%s\n' "$DEFAULT_VERSIONS") || true)
done

_claimant() { printf '%s' "$CLAIMS" | awk -v v="$1" '$1 == v { print $2; exit }'; }

_bump_patch() { echo "$1" | awk -F. '{ print $1 "." $2 "." $3 + 1 }'; }

# Greater of two X.Y.Z. awk compares the split fields numerically, so this is a
# real semver compare and not the string one `sort` would do (and not `sort -V`,
# which is a GNU extension this template cannot assume everywhere it ships).
_vmax() {
  printf '%s\n%s\n' "$1" "$2" | awk -F. '
    !n || $1 > a || ($1 == a && ($2 > b || ($2 == b && $3 > c))) { a=$1; b=$2; c=$3; s=$0; n=1 }
    END { print s }'
}

# Start the search at the higher of this branch's version and the default
# branch's tip. Starting blindly at this branch's own version walks into any gap
# in the release line when the branch is far behind: one sitting at v5.2.0 after
# the line moved to v5.3.x would be handed v5.2.1 — free, but a series nobody is
# cutting any more.
NEXT=$(_vmax "$MINE" "${DEFAULT_TOP:-$MINE}")
while [ -n "$(_claimant "$NEXT")" ]; do NEXT=$(_bump_patch "$NEXT"); done

# --next is an authoring aid, so it answers even on a branch that has not
# written an entry yet — that is precisely when you need the number.
if [ "$MODE" = next ]; then
  echo "$NEXT"
  exit 0
fi

# ---- --fix -----------------------------------------------------------------
if [ "$MODE" = fix ]; then
  if [ "$NEXT" = "$MINE" ]; then
    say "v$MINE is free — nothing to renumber."
    exit 0
  fi
  # Only the FIRST matching header is rewritten: later entries are released
  # history. index()/substr() rather than sub(), so the match is a literal
  # substring — sub() takes an ERE, where the dots in "5.3.13" are wildcards,
  # and pre-escaping them does not survive: awk expands escape sequences in a
  # -v assignment, so "5\.3\.13" arrives as "5.3.13" anyway (with a warning).
  tmp=$(mktemp)
  awk -v old="$MINE" -v new="$NEXT" '
    !done && /^##[[:space:]]/ {
      p = index($0, old)
      if (p > 0) { $0 = substr($0, 1, p - 1) new substr($0, p + length(old)); done = 1 }
    }
    { print }
  ' "$LOG_FILE" > "$tmp"
  cat "$tmp" > "$LOG_FILE"   # rewrite in place: keeps mode and inode
  rm -f "$tmp"
  say "renumbered $LOG_FILE: v$MINE -> v$NEXT (v$MINE is held by $(_claimant "$MINE"))"
  if [ -x ./scripts/generate-build-summary.sh ]; then
    ./scripts/generate-build-summary.sh >/dev/null
    say "regenerated docs/build-summary.html"
  fi
  say "prose in the entry may still name the old version — grep for it."
  say "then: ./scripts/generate-hub-page.sh && ./scripts/verify.sh"
  exit 0
fi

# ---- --check ---------------------------------------------------------------
RC=0
OWNER=$(_claimant "$MINE")
if [ -n "$OWNER" ]; then
  say "COLLISION: $LOG_FILE claims v$MINE, but $OWNER already claims it."
  say "  next free version: v$NEXT"
  say "  fix:  ./scripts/changelog-version.sh --fix"
  if [ "$ONLINE" = "1" ]; then
    RC=1
  else
    say "  (advisory only — origin was unreachable, so this may be stale.)"
  fi
else
  say "v$MINE is free (checked origin/$DEFAULT history + $(printf '%s' "$CLAIMS" | grep -c . || true) claim(s))."
fi

# docs/build-summary.html is GENERATED from the log, so it has no version of its
# own to collide — but it silently keeps the pre-renumber number if a session
# edits the log and forgets the regen, and nothing else in verify.sh reads it.
# Same class of gate as hub freshness (Rule 13f), one file further down.
BS=docs/build-summary.html
if [ -f "$BS" ]; then
  bs_ver=$(sed -nE 's/.*Version <strong>v?([0-9]+\.[0-9]+\.[0-9]+)<\/strong>.*/\1/p' "$BS" | head -1 || true)
  if [ -n "$bs_ver" ] && [ "$bs_ver" != "$MINE" ]; then
    say "STALE: $BS says v$bs_ver but $LOG_FILE says v$MINE."
    say "  fix:  ./scripts/generate-build-summary.sh"
    # 3, not 1: this is a stale generated page, NOT a version collision. Callers
    # branch on it to print the remedy that actually applies.
    [ "$RC" -eq 0 ] && RC=3
  fi
fi

# One closing line naming which problem, because the detail above scrolls past in CI.
case "$RC" in
  0) ;;
  1) say "RESULT: version v$MINE is CLAIMED on another branch — ./scripts/changelog-version.sh --fix" ;;
  3) say "RESULT: version v$MINE is free; the BUILD SUMMARY is stale — ./scripts/generate-build-summary.sh" ;;
  *) say "RESULT: failed with code $RC" ;;
esac

exit $RC
