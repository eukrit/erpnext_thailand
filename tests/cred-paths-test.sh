#!/usr/bin/env bash
# ============================================================================
# cred-paths-test.sh — workspace-root resolution must not name a machine
# ============================================================================
# Covers both halves of the v5.3.83 fix, which are twins of one bug:
#
#   src/cred_paths.py.example   the python resolver shipped with every scaffold
#   scripts/push-secrets.sh     the shell resolver that finds the same folder
#
# Both used to find the workspace root by looking for ONE marker folder
# (`Credentials Claude Code`), with a hardcoded machine folder behind it. That
# marker was retired when secrets moved to GCP Secret Manager, so the lookup
# came up empty on every machine and every caller landed on the hardcoded name
# — resolving to another machine's path for a file sitting right there under
# this one's workspace root.
#
# The assertions are built on throwaway trees, so they say the same thing on
# NUC11, in Linux CI, and on a machine that does not exist yet. The one test
# that reads the real filesystem (`no machine folder is hardcoded`) reads the
# SOURCE, not the disk.
#
# Exit: 0 all pass · 1 failures · 2 python3 unavailable (skip)
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# WHERE THE RESOLVER LIVES depends on which repo this runs in, because the
# language swap either renames it (python) or deletes it (node):
#
#   template repo     src/cred_paths.py.example   shipped, not yet swapped
#   python scaffold   src/cred_paths.py           mv-d into place by setup-v5
#   node scaffold     neither                     rm-d; the python half is N/A
#
# Pinning the .example name made this test exit 1 in BOTH scaffold profiles --
# it only ever passed in the template repo, where the .example file survives.
# Every python project failed verify on its own scaffold commit as a result
# (sport-seating, 2026-08-23); node projects failed identically for the other
# reason. Probe for whichever name is present, and treat "neither" as a skip of
# the python half rather than a failure -- a node scaffold is SUPPOSED to carry
# no python resolver, and apply-to-existing-test.sh is what asserts that.
PY_SRC=""
for cand in "$REPO/src/cred_paths.py.example" "$REPO/src/cred_paths.py"; do
  if [ -f "$cand" ]; then PY_SRC="$cand"; break; fi
done
PUSH="$REPO/scripts/push-secrets.sh"
PASS=0; FAIL=0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ok()   { PASS=$((PASS+1)); echo "  ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

PY=""
for c in python3 python py; do
  if command -v "$c" >/dev/null 2>&1 && "$c" -c 'import sys; sys.exit(0 if sys.version_info>=(3,8) else 1)' 2>/dev/null; then
    PY="$c"; break
  fi
done
if [ -z "$PY" ]; then
  echo "[cred-paths-test] python3 not available — skipping (will run in CI)" >&2
  exit 2
fi

# The fixture workspace root is shared by BOTH halves -- the python derivation
# checks below and the shell `--where` checks further down -- so it is defined
# out here. Inside the guard, a node scaffold would leave it unset and `set -u`
# would kill the shell half with "WS: unbound variable".
WS="$WORK/MACHINE-THAT-IS-NOT-THIS-ONE"
mkdir -p "$WS"

# The guarded body below is deliberately NOT indented. Several check calls embed
# a literal newline inside a single-quoted printf format, written across two
# source lines; indenting the continuation would push whitespace INTO the format
# string and emit mis-indented python -- an IndentationError, not a nicer diff.
# Bash ignores indentation, so the reader gets this note instead.
if [ -z "$PY_SRC" ]; then
  echo "python resolver -- skipped: no src/cred_paths.py[.example] (node scaffold)"
else

# ---------------------------------------------------------------------------
# A workspace root on a machine that does not exist, holding one checkout.
#   $WORK/MACHINE-THAT-IS-NOT-THIS-ONE/
#     vendors/                      <- the sibling marker
#     demo-project/.git/            <- a plain clone
#     demo-project/src/cred_paths.py
PROJ="$WS/demo-project"
mkdir -p "$WS/vendors" "$PROJ/.git" "$PROJ/src"
cp "$PY_SRC" "$PROJ/src/cred_paths.py"

# And the same checkout as a linked worktree, where `.git` is a FILE.
WT="$PROJ/.claude/worktrees/some-branch"
mkdir -p "$WT/src"
printf 'gitdir: %s/.git/worktrees/some-branch\n' "$PROJ" > "$WT/.git"
cp "$PY_SRC" "$WT/src/cred_paths.py"

# Run a snippet with `src/` importable and the env overrides cleared, so the
# result reflects derivation and nothing else.
#
# Every assertion is computed INSIDE python and printed as a bare True/False.
# Comparing an absolute path across the bash/python boundary does not work on
# Windows: bash's mktemp yields a POSIX path (`/tmp/x`) that MSYS understands
# and native python reads as a drive-relative `C:/tmp/x`, so a correct resolver
# still "fails". Each snippet derives its own expectation from `cred_paths`'
# own `__file__` instead, which is portable and tests the same claim.
py_in() {  # $1 = src dir to import from; snippet on stdin
  # `cd` first: `python -` and `python -c` put the cwd AHEAD of PYTHONPATH, so
  # a repo keeping its own root-level cred_paths.py (go-sales-orders does)
  # shadowed the module under test -- 6 false failures, found 2026-10-05.
  ( unset GOCO_WORKSPACE_ROOT WORKSPACE_ROOT GOCO_CRED_DIR CREDENTIALS_FOLDER
    cd "$1" && PYTHONPATH="$1" "$PY" - )
}

check() {  # $1 = label, $2 = "True"/"False" verdict, $3 = hint
  if [ "$2" = "True" ]; then ok "$1"; else bad "$1" "${3:-verdict was '$2'}"; fi
}

# `<checkout>/src/cred_paths.py` -> `<checkout>`, whatever the checkout is.
PREAMBLE='import cred_paths as c
from pathlib import Path
here = Path(c.__file__).resolve()
checkout = here.parent.parent'

echo "python resolver — derivation"

check "_repo_root() from a plain clone is the project"   "$(printf '%s
' "$PREAMBLE" 'print(c._repo_root() == checkout)' | py_in "$PROJ/src")"

check "_repo_root() from a worktree climbs out to the project"   "$(printf '%s
' "$PREAMBLE"      '# <project>/.claude/worktrees/<name>/ -> <project>'      'print(c._repo_root() == checkout.parent.parent.parent)' | py_in "$WT/src")"   "a worktree's own .git is a FILE, so the first .git-bearing parent is the
       worktree itself; without the climb the workspace root comes out as
       <project>/.claude/worktrees and every sibling lookup misses"

check "workspace_root() is the checkout's parent"   "$(printf '%s
' "$PREAMBLE" 'c._WS_BASES = ()'      'print(c.workspace_root() == checkout.parent)' | py_in "$PROJ/src")"

check "sibling_project() finds the sibling next to the checkout"   "$(printf '%s
' "$PREAMBLE" 'c._WS_BASES = ()'      'print(c.sibling_project("vendors") == checkout.parent / "vendors")' | py_in "$PROJ/src")"

# A marker folder that is absent must not decide the answer. Drop `vendors` and
# the tree stops looking like a workspace — which is what the RETIRED
# `Credentials Claude Code` did to the old resolver on every machine at once.
rmdir "$WS/vendors"
check "a root with no sibling markers is not mistaken for one"   "$(printf '%s
' "$PREAMBLE"      'print(c._looks_like_workspace(checkout.parent) == False)' | py_in "$PROJ/src")"
mkdir -p "$WS/vendors"

echo "python resolver — env override"
check "GOCO_WORKSPACE_ROOT short-circuits everything"   "$( cd "$PROJ/src" && GOCO_WORKSPACE_ROOT="$WS" PYTHONPATH="$PROJ/src" "$PY" -c       'import os, cred_paths as c
from pathlib import Path
print(c.workspace_root() == Path(os.environ["GOCO_WORKSPACE_ROOT"]))' )"

echo "python resolver — nothing hardcodes a machine folder"
# Docstrings may DESCRIBE the layout; a path literal in code is the bug. Parsed
# with ast rather than grepped, so prose can say `C:/Claude Code/<MACHINE>/`
# without tripping it and a real literal cannot hide behind a comment.
got="$("$PY" - "$PY_SRC" <<'PYEOF'
import ast, sys, pathlib
tree = ast.parse(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
docs = set()
for node in ast.walk(tree):
    body = getattr(node, "body", None)
    if isinstance(body, list) and body:
        first = body[0]
        if (isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant)
                and isinstance(first.value.value, str)):
            docs.add(id(first.value))
base = "C:/Claude Code/"
bad = [n.value for n in ast.walk(tree)
       if isinstance(n, ast.Constant) and isinstance(n.value, str)
       and id(n) not in docs
       and n.value.replace("\\", "/").startswith(base)
       and n.value.replace("\\", "/").rstrip("/") != base.rstrip("/")]
print("|".join(bad))
PYEOF
)"
if [ -z "$got" ]; then
  ok "no non-docstring literal names C:/Claude Code/<machine>"
else
  bad "no non-docstring literal names C:/Claude Code/<machine>" "found: $got"
fi

fi  # end python-resolver half

# ---------------------------------------------------------------------------
echo "shell resolver — scripts/push-secrets.sh --where"

if [ ! -x "$PUSH" ] && [ ! -f "$PUSH" ]; then
  bad "push-secrets.sh present" "$PUSH not found"
else
  got="$( CREDENTIALS_FOLDER= GOCO_CRED_DIR= GOCO_WORKSPACE_ROOT="$WS" \
          bash "$PUSH" --where 2>/dev/null )"
  if [ "$got" = "$WS/Credentials Claude Code" ]; then
    ok "GOCO_WORKSPACE_ROOT decides the credentials folder"
  else
    bad "GOCO_WORKSPACE_ROOT decides the credentials folder" \
        "got '$got' want '$WS/Credentials Claude Code'"
  fi

  got="$( CREDENTIALS_FOLDER= GOCO_CRED_DIR="$WORK/explicit-creds" \
          bash "$PUSH" --where 2>/dev/null )"
  if [ "$got" = "$WORK/explicit-creds" ]; then
    ok "GOCO_CRED_DIR outranks the workspace walk"
  else
    bad "GOCO_CRED_DIR outranks the workspace walk" "got '$got' want '$WORK/explicit-creds'"
  fi

  # With no credentials folder anywhere — the normal case, post-retirement — the
  # printed path must name THIS workspace, not the OneDrive tree deleted in
  # 2026-07 that a reader would then go hunting for.
  got="$( CREDENTIALS_FOLDER= GOCO_CRED_DIR= GOCO_WORKSPACE_ROOT="$WS" HOME="$WORK/nohome" \
          bash "$PUSH" --where 2>/dev/null )"
  case "$got" in
    */OneDrive/*) bad "a missing credentials folder names this workspace, not OneDrive" "got '$got'" ;;
    "$WS/Credentials Claude Code") ok "a missing credentials folder names this workspace, not OneDrive" ;;
    *) bad "a missing credentials folder names this workspace, not OneDrive" "got '$got'" ;;
  esac

  # `--where` must not reach Secret Manager. An unstubbed gcloud on PATH would
  # make this test push real secrets, so assert the exit happens before any call.
  got="$( CREDENTIALS_FOLDER="$WORK/x" PATH="$WORK/nobin:$PATH" \
          bash "$PUSH" --where 2>&1 )"
  case "$got" in
    *"Pushing secrets"*) bad "--where exits before touching Secret Manager" "got '$got'" ;;
    *) ok "--where exits before touching Secret Manager" ;;
  esac
fi

# ---------------------------------------------------------------------------
echo "scaffold wiring"

# setup-v5.sh / apply-to-existing.sh scaffold OTHER repos. A scaffold may delete
# them (issue #5), so assert on them when present and skip when absent -- the
# template, which always has them, keeps full coverage.
for f in scripts/setup-v5.sh scripts/apply-to-existing.sh; do
  if [ ! -f "$REPO/$f" ]; then
    echo "  skip $f handles src/cred_paths.py.example -- not shipped in this repo"
  elif grep -q 'src/cred_paths.py.example' "$REPO/$f"; then
    ok "$f handles src/cred_paths.py.example"
  else
    bad "$f handles src/cred_paths.py.example" \
        "a python scaffold would ship the .example file verbatim, or a node one would keep it"
  fi
done

if [ ! -f "$REPO/scripts/apply-to-existing.sh" ]; then
  echo "  skip apply-to-existing.sh preserves a target's own src/cred_paths.py -- not shipped in this repo"
elif grep -q 'src/cred_paths.py' "$REPO/scripts/apply-to-existing.sh" \
   && grep -q 'APP_OWNED=.*src/cred_paths.py' "$REPO/scripts/apply-to-existing.sh"; then
  ok "apply-to-existing.sh preserves a target's own src/cred_paths.py"
else
  bad "apply-to-existing.sh preserves a target's own src/cred_paths.py" \
      "src/cred_paths.py must be in APP_OWNED or an upgrade clobbers the project's resolver"
fi

echo ""
echo "[cred-paths-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
