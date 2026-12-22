#!/usr/bin/env bash
# fix-exec-bits.sh — restore the executable bit (git mode 100755) on tracked
# shell scripts WITHOUT ever staging working-tree content.
#
# Why this exists
# ---------------
# A Windows / Git-Bash checkout has core.fileMode=off, so a fresh `git add`
# records new *.sh as 100644 (non-executable) and verify.sh's exec-bit guard
# fails. The obvious manual fix — `chmod +x` then `git add` (or `git commit -a`)
# — ALSO stages whatever content is in the working tree. On a checkout that is
# behind origin, that silently reverts newer committed content while the commit
# message still claims "mode-only". That exact mistake reverted a merged fix on
# more than one repo.
#
# This script makes that impossible:
#   1. stale-checkout guard — refuses to run when HEAD is behind its upstream,
#      so it can never carry older content into a "mode-only" commit;
#   2. it flips the bit with `git update-index --chmod=+x`, which changes ONLY
#      the index mode — it never reads or stages file content;
#   3. it asserts the staged diff is mode-only (numstat 0/0 per file) before
#      committing, and aborts + unstages if any content hunk appears.
#
# Usage:  ./scripts/fix-exec-bits.sh            # stage + commit (guarded)
#         ./scripts/fix-exec-bits.sh --no-commit # stage only, you commit
set -euo pipefail

COMMIT=1
[ "${1:-}" = "--no-commit" ] && COMMIT=0

cd "$(git rev-parse --show-toplevel)"

# ---- 1. stale-checkout guard -------------------------------------------------
if up=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null); then
  git fetch -q "${up%%/*}" 2>/dev/null || true
  behind=$(git rev-list --count "HEAD..@{upstream}" 2>/dev/null || echo 0)
  if [ "${behind:-0}" -gt 0 ]; then
    echo "[fix-exec-bits] ABORT: HEAD is $behind commit(s) behind $up." >&2
    echo "[fix-exec-bits]        Update first (git pull --ff-only, or rebase) and re-run." >&2
    echo "[fix-exec-bits]        Committing from a stale tree would revert newer content." >&2
    exit 1
  fi
fi

# ---- 1b. clean-index guard ---------------------------------------------------
# We commit with no pathspec (see step 5), so a pre-existing staged change would
# be swept into the "mode-only" commit. Refuse unless the index is clean.
if [ "$COMMIT" -eq 1 ] && ! git diff --cached --quiet; then
  echo "[fix-exec-bits] ABORT: the index already has staged changes." >&2
  echo "[fix-exec-bits]        Commit or unstage them first, or run with --no-commit." >&2
  exit 1
fi

# ---- 2. collect tracked scripts missing the exec bit -------------------------
mapfile -t bad < <(git ls-files -s -- 'scripts/*.sh' 'tests/*.sh' \
  | awk '$1!="100755"{print $4}')
if [ "${#bad[@]}" -eq 0 ]; then
  echo "[fix-exec-bits] nothing to do — all tracked scripts/*.sh and tests/*.sh are 100755."
  exit 0
fi
printf '[fix-exec-bits] restoring exec bit on %d file(s):\n' "${#bad[@]}"
printf '    %s\n' "${bad[@]}"

# ---- 3. flip ONLY the index mode bit (never touches content) -----------------
git update-index --chmod=+x -- "${bad[@]}"

# ---- 4. assert the staged change is mode-only --------------------------------
# `git update-index --chmod` stages a pure mode change: numstat reads 0<TAB>0
# per file. Any non-zero line count means content got staged — bail out.
content=$(git diff --cached --numstat -- "${bad[@]}" | awk '$1!="0" || $2!="0"{print $3}')
if [ -n "$content" ]; then
  echo "[fix-exec-bits] ABORT: staged content changes detected (expected mode-only):" >&2
  echo "$content" | sed 's/^/    /' >&2
  git restore --staged -- "${bad[@]}" 2>/dev/null || git reset -q HEAD -- "${bad[@]}"
  exit 1
fi

# ---- 5. commit (provably mode-only) ------------------------------------------
if [ "$COMMIT" -eq 0 ]; then
  echo "[fix-exec-bits] staged ${#bad[@]} mode change(s); --no-commit set, leaving for you to commit."
  exit 0
fi
n="${#bad[@]}"
git commit -q -m "fix(ci): restore the executable bit on $n tracked shell script(s)

Mode-only: staged with 'git update-index --chmod=+x', so the index mode goes
100644 -> 100755 with zero content hunks (asserted before commit). Guarded
against stale checkouts — refuses to run when HEAD is behind its upstream, so
it cannot carry older content into a mode-only commit."
echo "[fix-exec-bits] committed $n mode change(s). Push and open a PR as usual."
