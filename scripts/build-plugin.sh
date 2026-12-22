#!/usr/bin/env bash
# ============================================================================
# build-plugin.sh — mirror the canonical harness into the installable plugin.
# ============================================================================
# Single source of truth is .claude/{commands,agents,skills} (what setup-v5.sh
# scaffolds into each project). The installable plugin at plugins/goco-harness/
# is a BUILD ARTIFACT of that source, so the marketplace copy never drifts.
#
# Run this after editing anything under .claude/commands|agents|skills, and
# before publishing / pushing the marketplace. verify.sh checks it is in sync.
#
# $1 (optional): output dir, default plugins/goco-harness. verify.sh passes a
# temp dir so the freshness check never writes to the working tree.
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/.claude"
DST="${1:-$ROOT/plugins/goco-harness}"

# Normalize every text file under $1 to LF, in place.
#
# The mirror is a build artifact that gets COMMITTED, and .gitattributes declares
# every text type `eol=lf` — but the SOURCE can be sitting on disk as CRLF, and
# `cp -R` copies raw bytes. Git is not what puts it there: git honors eol=lf
# everywhere it is in charge, and a plain `git worktree add` reproduces none of
# it. The CRLF comes from the Claude Code Desktop harness, which materializes its
# own surface — CLAUDE.md and .claude/** — through a path that emits CRLF on
# Windows. scripts/fix-line-endings.sh repairs an affected tree (and /start runs
# it); this function is the belt to that braces, so the ARTIFACT is canonical even
# when the tree was never repaired.
#
# `git status` still reports clean — check-in normalization maps the CRLF back to
# LF — so nothing looks wrong, but a `cp -R` mirror silently denormalizes the
# published plugin and inverts verify.sh §5b's result on Linux/CI.
#
# Writing LF unconditionally makes the artifact byte-canonical however the source
# was materialized on disk. Binary detection mirrors git's own `text=auto`
# heuristic: a NUL byte means binary, so leave those bytes alone.
normalize_lf() {
  find "$1" -type f -print0 | while IFS= read -r -d '' f; do
    grep -qI '' "$f" 2>/dev/null || continue   # binary (or empty) — copy verbatim
    sed 's/\r$//' "$f" > "$f.lftmp"
    cat "$f.lftmp" > "$f"                      # rewrite in place: keeps mode + inode
    rm -f "$f.lftmp"
  done
}

for d in commands agents skills; do
  rm -rf "${DST:?}/$d"
  if [ -d "$SRC/$d" ]; then
    mkdir -p "$DST/$d"
    cp -R "$SRC/$d/." "$DST/$d/"
    normalize_lf "$DST/$d"
  fi
done

echo "[build-plugin] mirrored .claude/{commands,agents,skills} -> $DST/"
