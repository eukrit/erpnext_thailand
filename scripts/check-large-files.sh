#!/usr/bin/env bash
# check-large-files.sh -- a PR may not add a file over the limit, or grow one already over it.
#
# CLAUDE.md "Generated HTML", rule 5. Every cloud session clones the repo and git history
# never shrinks, so one 30 MB .glb costs every session forever (leka-projects: 1.6 GB).
# Files already over the limit may stay, and may shrink; they may not grow.
#
#   scripts/check-large-files.sh [base-ref]      # default: origin/main
#   LARGE_FILE_LIMIT_MB=10                        # override the limit
set -euo pipefail

BASE="${1:-origin/main}"
LIMIT_MB="${LARGE_FILE_LIMIT_MB:-10}"
LIMIT=$((LIMIT_MB * 1024 * 1024))

if ! git rev-parse -q --verify "$BASE^{commit}" >/dev/null; then
  echo "[large-files] base '$BASE' not found -- fetch it first (actions/checkout fetch-depth: 0)" >&2
  exit 2
fi

fail=0
while IFS= read -r -d '' path; do
  size=$(git cat-file -s "HEAD:$path" 2>/dev/null) || continue
  [ "$size" -gt "$LIMIT" ] || continue
  old=$(git cat-file -s "$BASE:$path" 2>/dev/null || echo 0)
  [ "$size" -gt "$old" ] || continue
  mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}')
  if [ "$old" -eq 0 ]; then why="new file"; else why="grew from $(awk -v s="$old" 'BEGIN{printf "%.1f", s/1048576}') MB"; fi
  echo "::error file=$path::$mb MB, over the ${LIMIT_MB} MB limit ($why). Host media in the pages bucket and link it; gitignore caches."
  fail=1
done < <(git diff -z --name-only --diff-filter=AM "$BASE...HEAD")

if [ "$fail" -ne 0 ]; then
  echo "[large-files] FAIL -- see CLAUDE.md 'Generated HTML', rule 5" >&2
  exit 1
fi
echo "[large-files] OK: nothing added or grown over ${LIMIT_MB} MB since $BASE"
