#!/usr/bin/env bash
# check-conflict-markers.sh — Guard: no unresolved merge-conflict markers in tracked files.
#
# WHY THIS EXISTS
# ---------------
# `main` on this repo moves very fast, so nearly every session ends with a
# conflicted `git merge origin/main`, almost always on BUILD_LOG.md and
# docs/build-summary.html. scripts/auto-commit-and-merge.sh then stages with
# `git add -A`, which happily stages a HALF-RESOLVED file, commits it, and
# admin-squash-merges the PR to main.
#
# That shipped twice on 2026-08-12 (PRs #569 and #575): six marker lines reached
# main inside docs/build-summary.html, whose Latest-build card was frozen at a
# stale version (1.591.0, then 1.593.0) while BUILD_LOG.md's top entry had moved
# on. Because that file is served publicly at
# https://gateway.goco.bz/leka-projects/docs/build-summary.html, the corruption
# was LIVE to anyone with the link until a human happened to notice.
#
# Nothing caught it. verify.sh's two build-summary guards
# (check-buildlog-version.sh, check-buildsummary-sync.py) both compare the
# summary against the LOCAL BUILD_LOG.md — which was cleanly resolved — so they
# passed while the committed HTML was corrupt. No check anywhere grepped for the
# markers themselves.
#
# This guard is deliberately generic: it does not know about build-summary.html.
# It catches the whole class, in any tracked text file, in ~0.8s across this
# repo's 1,300 tracked files.
#
# WHAT IT MATCHES
# ---------------
# The four markers git can write, anchored at start of line:
#   * the "ours" marker  (7 '<' + space)   — definitive
#   * the "base" marker  (7 '|' + space)   — definitive, diff3 conflictstyle only
#   * the separator      (7 '=' alone)     — see below
#   * the "theirs" marker(7 '>' + space)   — definitive
#
# The separator is only counted inside a file that ALSO carries one of the
# angle/pipe markers. On its own, a line of exactly seven '=' is not evidence of
# a conflict — git never writes a separator without its partners — but it IS a
# legal Markdown setext H1 underline and a common ASCII rule in .py/.sh banners.
# Scoping it this way removes that entire false-positive class without losing any
# real detection.
#
# The marker strings are BUILT AT RUNTIME from printf rather than written
# literally, so this script (and its own docs) can never match itself.
#
# SCOPE
# -----
# Every tracked file that git considers text. `git grep -I` skips binaries, so
# this is a strict superset of the *.md / *.html / *.json / *.py / *.sh minimum
# and needs no extension allow-list to maintain. By default it reads the WORKING
# TREE (not the index), so it fires before the bad content is ever staged.
#
# --staged (alias --cached) scans the INDEX instead — i.e. exactly the tree that
# the next `git commit` will record. auto-commit-and-merge.sh calls it that way
# immediately after `git add`, because the working tree and the index are NOT
# interchangeable at that point: `git add` on a conflicted file stages the
# marker-laden content and clears the unmerged entry, so a check that ran
# earlier (or against a different snapshot) proves nothing about what is about
# to be committed. That gap shipped 9a846cf/PR #581 on 2026-08-13.
#
# PROTOCOL
# --------
# Prints a single `VERDICT::message` line on stdout (PASS / FAIL / NOTE), details
# on stderr, and exits non-zero on FAIL — same contract as
# check-buildlog-version.sh and check-buildsummary-sync.py.

set -uo pipefail

# --- Argument handling -------------------------------------------------------
# Default: scan the working tree. --staged/--cached: scan the index.
# An unknown flag must NOT degrade to "scanned nothing, exit 0" — that is the
# silent-skip shape this guard exists to eliminate — so it is a hard error.
SCAN_ARGS=()
SCOPE="tracked files"
while [ $# -gt 0 ]; do
  case "$1" in
    --staged|--cached) SCAN_ARGS+=(--cached); SCOPE="staged tree"; shift ;;
    *) echo "FAIL::check-conflict-markers.sh: unknown argument '$1' (expected --staged)"
       exit 2 ;;
  esac
done
# bash < 4.4 errors on "${arr[@]}" when arr is empty under `set -u`.
scan() { git -c core.quotePath=false grep ${SCAN_ARGS[@]+"${SCAN_ARGS[@]}"} "$@"; }

cd "$(git rev-parse --show-toplevel 2>/dev/null || echo .)" || {
  echo "NOTE::not inside a git repo — conflict-marker guard skipped"
  exit 0
}

if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "NOTE::not inside a git repo — conflict-marker guard skipped"
  exit 0
fi

# Build the markers so the literals never appear in this file. The base marker is
# built pre-escaped ('\|' x7): an unescaped pipe is ERE alternation, and dropping
# seven of them into the pattern below yields empty branches that match EVERY
# line — the guard then "finds" a conflict in all 1,300 tracked files.
rep() { printf "%${2}s" | tr ' ' "$1"; }
OURS="$(rep '<' 7) "
BASE_RE="$(printf '\\|%.0s' 1 2 3 4 5 6 7) "
SEP="$(rep '=' 7)"
THEIRS="$(rep '>' 7) "

# The separator is the only end-anchored pattern, so it is the only one CRLF can
# defeat: docs/*.html sits in the working tree with CRLF endings, which leaves a
# stray CR before the anchor. Allow one. (The other three are prefix matches
# ending in a space, so line endings never reach them.)
SEP_RE="^${SEP}$(printf '\r')?\$"

# Definitive markers: any hit is a conflict, no corroboration needed.
DEFINITIVE="^${OURS}|^${BASE_RE}|^${THEIRS}"

# Files carrying at least one definitive marker.
FILES="$(scan -I -l -E "$DEFINITIVE" -- . 2>/dev/null || true)"

if [ -z "$FILES" ]; then
  echo "PASS::no unresolved conflict markers in the ${SCOPE}"
  exit 0
fi

# Report definitive hits plus separators, but only within the offending files.
# One file per call, read via `while read`: this repo tracks paths containing
# spaces (data/chachoengsao/po/2026-06-07 PO.1338 ....md among them), so an
# unquoted "$FILES" word-splits them into nonexistent pathspecs and the detail
# listing comes back empty exactly when it is needed most.
DETAIL=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  HIT="$(scan -I -n -E "${DEFINITIVE}|${SEP_RE}" -- "$f" 2>/dev/null || true)"
  [ -n "$HIT" ] && DETAIL="${DETAIL}${HIT}"$'\n'
done <<< "$FILES"
DETAIL="${DETAIL%$'\n'}"
HITS=$(printf '%s\n' "$DETAIL" | grep -c . || true)
NFILES=$(printf '%s\n' "$FILES" | grep -c . || true)
WHERE="$(printf '%s\n' "$FILES" | head -4 | paste -sd ', ' -)"
[ "$NFILES" -gt 4 ] && WHERE="$WHERE (+$((NFILES - 4)) more)"

echo "FAIL::unresolved merge-conflict markers in $NFILES file(s) of the ${SCOPE}, $HITS line(s): $WHERE — resolve the merge before committing; do NOT let auto-commit stage this (PRs #569/#575/#581 shipped exactly this to the public gateway page)"
printf '%s\n' "$DETAIL" | sed 's/^/        /' >&2
exit 1
