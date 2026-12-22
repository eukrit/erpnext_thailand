#!/usr/bin/env bash
# ============================================================================
# fix-line-endings.sh — re-checkout files that landed with the wrong line endings.
# ============================================================================
# Usage:  ./scripts/fix-line-endings.sh [--check|--check-index]
#         --check        report WORKING-TREE offenders and exit 1, changing nothing.
#         --check-index  report COMMITTED-BLOB offenders and exit 1. This is the
#                        CI gate (verify.sh §0a); it never looks at the working tree.
#
# TWO DIFFERENT PROBLEMS
# ----------------------
# CRLF in the WORKING TREE is cosmetic and usually expected here — see below. CRLF
# in the COMMITTED BLOB is a real defect that ships: `scripts/apply-branch-
# protection.sh` was committed with `#!/bin/bash\r\n` and was simply broken on
# Linux (`bad interpreter: /bin/bash^M`) for as long as it existed. The default
# mode and `--check` address the first; `--check-index` addresses the second.
#
# They need separate modes because only the second may ever fail CI. Every Desktop
# session worktree legitimately has working-tree CRLF (see below), so gating on
# that would fail verify.sh in every session.
#
# WHY THIS EXISTS
# ---------------
# `.gitattributes` declares `*.md`/`*.sh`/`*.json`/... as `text eol=lf`, so those
# files must land in the working tree with LF. Git honors that: `git clone`,
# `git worktree add`, and `git checkout` all produce LF here, and
# `scripts/worktree-spawn.sh` (which is just `git worktree add`) is correct.
#
# The Claude Code Desktop harness is not git. In a session worktree it
# materializes its own surface — `CLAUDE.md` and `.claude/**` — through a path
# that writes CRLF on Windows, bypassing `.gitattributes`. Measured across the six
# session worktrees of this repo: `CLAUDE.md` CRLF in 6/6, `.claude/**` CRLF in
# 4/6, while everything git wrote (`README.md`, `docs/`, `plugins/`, `scripts/`,
# `.github/`) is LF in all six. `.gitattributes` and `.env.public` are CRLF and
# that is CORRECT — they are covered only by `* text=auto`, and Git for Windows
# sets `core.autocrlf=true` in system config.
#
# `git status` stays clean throughout — check-in normalization maps the CRLF back
# to LF, which equals the stored blob — so nothing looks wrong until a byte-level
# consumer trips over it. That is exactly what happened to `verify.sh` §5b, whose
# `cp -R` plugin mirror inherited the CRLF and reported all 16 harness files as
# drift.
#
# WHY IT RE-CHECKS OUT RATHER THAN STRIPPING CR
# ---------------------------------------------
# Rewriting the bytes in place (sed 's/\r$//') produces the right content but
# leaves git reporting the file as modified — the working tree no longer matches
# what git recorded for it. Deleting and re-checking-out runs git's own
# conversion, so the file is written exactly as git intends AND the index stat
# cache is updated: the tree comes back genuinely clean. It is also less code.
#
# WHY IT IS SAFE
# --------------
# A file is re-checked-out only when it is (a) attributed `eol=lf`, (b) actually
# CRLF on disk, and (c) identical to the index. Under (c) there is nothing to
# lose — the re-checkout reproduces the same content. Files with uncommitted
# changes are never touched: they are reported and left alone, and verify.sh §5b
# tolerates them (it separates line-ending drift from content drift).
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CHECK_ONLY=0
CHECK_INDEX=0
case "${1:-}" in
  --check)       CHECK_ONLY=1 ;;
  --check-index) CHECK_INDEX=1 ;;
  "")            ;;
  *)             echo "[fix-line-endings] unknown arg: $1" >&2; exit 2 ;;
esac

# ---- --check-index: CR in the committed blob -------------------------------
# `git ls-files --eol` reports the line endings git recorded in the INDEX (`i/`)
# next to the ones on disk (`w/`), so the committed bytes can be judged without
# reading a single file. `i/crlf` (or `i/mixed`) means CR is in the blob itself.
#
# Only the index column is consulted. `w/crlf` is none of this mode's business.
#
# There is no allow-list to maintain: git reports a binary path as `i/-text`, so
# images and PDFs can never match. A path genuinely required to carry CRLF is
# exempted by declaring it in `.gitattributes` (`-text`, or `text eol=crlf` for
# something like a `*.bat` a Windows tool must read) — which is the honest way to
# say so, and leaves the intent in the repo rather than in this script.
#
# Why this is not folded into the default mode: that one repairs by re-checking a
# file out, which for a CRLF blob just writes the CRLF back. The repair here is
# `git add --renormalize`, a different operation on a different object.
if [ "$CHECK_INDEX" = "1" ]; then
  # ls-files --eol emits `i/<eol> w/<eol> attr/<attrs>\t<path>`. The attrs field
  # can itself contain a space (`attr/text eol=lf`), so split on the TAB, not on
  # whitespace, or paths with spaces would be mangled too.
  #
  # Both declarations the comment above promises are honoured: `eol=crlf`, and
  # `-text`, which ls-files reports as `attr/-text`. Until v6.9.17 only the first
  # was, so a path deliberately declared `-text` still failed -- found in
  # water-play (v0.97.1), whose `*.dxf -text` keeps a submitted drawing's CRLF
  # bytes exactly as issued. Renormalising it to pass would have altered them.
  bad="$(git ls-files --eol | awk -F'\t' '
    $1 ~ /^i\/(crlf|mixed)/ && $1 !~ /eol=crlf/ && $1 !~ /attr\/-text/ { printf "    %s  (%s)\n", $2, $1 }
  ')"
  if [ -n "$bad" ]; then
    echo "[fix-line-endings] CR in the COMMITTED BLOB of:" >&2
    echo "$bad" >&2
    echo "[fix-line-endings] a shebang ending \\r\\n is 'bad interpreter: ^M' on Linux." >&2
    echo "[fix-line-endings] fix: git add --renormalize . && git commit" >&2
    exit 1
  fi
  echo "[fix-line-endings] no CR in any committed blob" >&2
  exit 0
fi

# A CR anywhere in a file declared eol=lf means the checkout wrote CRLF. Measured
# with od so the test is immune to how grep/the shell handle CR in a pattern.
has_cr() {
  od -An -tx1 -v "$1" | tr ' ' '\n' | grep -q '^0d$'
}

offenders=()
skipped=0

# `git check-attr --stdin -z` emits NUL-separated <path> <attr> <value> triples —
# one process for the whole tree rather than one per file. Only `eol=lf` paths are
# candidates: a file covered solely by `* text=auto` (`.gitattributes` itself,
# `.env.public`, `*.md.template`) is SUPPOSED to be CRLF here under autocrlf, and
# "fixing" it would be the actual bug.
while IFS= read -r -d '' path && IFS= read -r -d '' _attr && IFS= read -r -d '' value; do
  [ "$value" = "lf" ] || continue
  [ -f "$path" ] || continue
  has_cr "$path" || continue

  if ! git diff --quiet -- "$path" 2>/dev/null; then
    echo "[fix-line-endings]   skip (uncommitted changes): $path" >&2
    skipped=$((skipped + 1))
    continue
  fi

  offenders+=("$path")
done < <(git ls-files -z | git check-attr --stdin -z eol)

note=""
[ "$skipped" -gt 0 ] && note=" (skipped $skipped with uncommitted changes)"

if [ "${#offenders[@]}" -eq 0 ]; then
  echo "[fix-line-endings] no CRLF in eol=lf paths$note" >&2
  exit 0
fi

if [ "$CHECK_ONLY" = "1" ]; then
  printf '[fix-line-endings]   CRLF: %s\n' "${offenders[@]}" >&2
  echo "[fix-line-endings] ${#offenders[@]} file(s) have CRLF but are declared eol=lf — run ./scripts/fix-line-endings.sh$note" >&2
  exit 1
fi

# Remove first so git rewrites unconditionally: with the file still present and a
# stat cache that may look current, `git checkout --` can decide there is nothing
# to do. Safe because every path here is identical to the index.
rm -f -- "${offenders[@]}"
git checkout -- "${offenders[@]}"

still_bad=0
for path in "${offenders[@]}"; do
  has_cr "$path" && still_bad=$((still_bad + 1))
done
if [ "$still_bad" -gt 0 ]; then
  echo "[fix-line-endings] FAILED — $still_bad file(s) still CRLF after re-checkout" >&2
  exit 1
fi

echo "[fix-line-endings] re-checked-out ${#offenders[@]} file(s) as LF$note" >&2
