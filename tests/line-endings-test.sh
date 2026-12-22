#!/usr/bin/env bash
# ============================================================================
# line-endings-test.sh — fix-line-endings.sh --check-index (verify.sh §0a)
# ============================================================================
# The gate added after scripts/apply-branch-protection.sh shipped a
# `#!/bin/bash\r\n` shebang and stayed broken on Linux for months while every
# check in the repo passed. The regression this pins is not "CRLF is bad" — it is
# the specific asymmetry that let it through:
#
#   CRLF in the COMMITTED BLOB  -> must fail (dead on arrival in CI)
#   CRLF in the WORKING TREE    -> must pass (every Desktop session worktree has
#                                  it; gating on it fails verify for everyone)
#
# Each case builds a throwaway git repo and commits a CRLF blob for real, because
# the bug only exists at the blob level — a fixture that merely writes CR to disk
# would pass the very check it is meant to exercise.
#
# Exit: 0 all pass · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO/scripts/fix-line-endings.sh"
PASS=0; FAIL=0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

# A repo with the template's .gitattributes. core.autocrlf=false keeps the fixture
# deterministic on Windows, and check-in normalization off is what lets a CRLF
# blob be committed at all — exactly the pre-.gitattributes state the real bug
# came from.
#
# The script resolves its own repo as `dirname $0/..` and cds there, so it is
# copied into each fixture rather than invoked from the template. That also means
# every case exercises the real `scripts/`-relative entry point. The copy is
# untracked, so it never appears in the ls-files output under test.
mk_repo() {
  local dir="$WORK/$1"
  rm -rf "$dir"; mkdir -p "$dir/scripts"
  git -C "$dir" init -q
  git -C "$dir" config core.autocrlf false
  git -C "$dir" config user.email t@t.t
  git -C "$dir" config user.name t
  printf '* text=auto\n*.sh text eol=lf\n' > "$dir/.gitattributes"
  cp "$SCRIPT" "$dir/scripts/fix-line-endings.sh"
  echo "$dir"
}

# Commit content verbatim. `git add` would normalize LF per .gitattributes, so the
# CRLF has to be forced into the object store with hash-object + update-index —
# the only way to reproduce a blob git would not create today.
commit_raw() {
  local dir="$1" path="$2" content="$3" mode="${4:-100644}"
  local blob
  blob="$(printf '%b' "$content" | git -C "$dir" hash-object -w --stdin)"
  git -C "$dir" update-index --add --cacheinfo "$mode,$blob,$path"
  git -C "$dir" commit -q -m "add $path"
}

run() { "$1/scripts/fix-line-endings.sh" --check-index 2>&1; }
rc()  { "$1/scripts/fix-line-endings.sh" --check-index >/dev/null 2>&1; echo $?; }

# `run | grep` would be wrong under `set -o pipefail`: on a detected offender the
# script exits 1, so the pipeline reports 1 no matter what grep found. Capture,
# then match.
says() { local out; out="$(run "$1")"; echo "$out" | grep -q "$2"; }

echo "[line-endings-test] --check-index contract"

# ---- the happy path --------------------------------------------------------
d="$(mk_repo clean)"
commit_raw "$d" "scripts/ok.sh" '#!/bin/bash\necho hi\n' 100755
[ "$(rc "$d")" = 0 ] \
  && ok "an all-LF repo exits 0" \
  || bad "an all-LF repo exits 0" "$(run "$d")"

# ---- the actual bug --------------------------------------------------------
d="$(mk_repo crlf-blob)"
commit_raw "$d" "scripts/bad.sh" '#!/bin/bash\r\necho hi\r\n' 100755
[ "$(rc "$d")" = 1 ] \
  && ok "THE BUG: a CRLF shebang in the blob exits 1" \
  || bad "THE BUG: a CRLF shebang in the blob exits 1" "$(run "$d")"

says "$d" 'scripts/bad\.sh' \
  && ok "names the offending path" \
  || bad "names the offending path" "$(run "$d")"

says "$d" 'renormalize' \
  && ok "prints the fix (git add --renormalize)" \
  || bad "prints the fix (git add --renormalize)" "$(run "$d")"

# ---- the regression that would break every session worktree ----------------
# CRLF on disk with an LF blob is the normal Desktop-harness state. If this ever
# fails, verify.sh fails in every session worktree and the gate gets ripped out.
d="$(mk_repo worktree-only)"
commit_raw "$d" "scripts/ok.sh" '#!/bin/bash\necho hi\n' 100755
printf '#!/bin/bash\r\necho hi\r\n' > "$d/scripts/ok.sh"
[ "$(rc "$d")" = 0 ] \
  && ok "working-tree CRLF over an LF blob still exits 0" \
  || bad "working-tree CRLF over an LF blob still exits 0" "$(run "$d")"

# ---- exemptions ------------------------------------------------------------
# A binary blob full of CR bytes is reported by git as i/-text and can never match.
d="$(mk_repo binary)"
printf '*.bin binary\n' >> "$d/.gitattributes"
commit_raw "$d" "blob.bin" '\x00\x01\r\n\r\n\xff'
[ "$(rc "$d")" = 0 ] \
  && ok "a binary blob with CR bytes is not flagged" \
  || bad "a binary blob with CR bytes is not flagged" "$(run "$d")"

# Declared intent is the escape hatch, and it lives in .gitattributes where the
# next reader can see it — not in an allow-list inside the script.
d="$(mk_repo declared-crlf)"
printf 'win.bat text eol=crlf\n' >> "$d/.gitattributes"
commit_raw "$d" "win.bat" '@echo off\r\n'
[ "$(rc "$d")" = 0 ] \
  && ok "a path declared 'text eol=crlf' is exempt" \
  || bad "a path declared 'text eol=crlf' is exempt" "$(run "$d")"

# The OTHER declaration the script's comment promises. Until v6.9.17 only
# `eol=crlf` was honoured, so this failed. Real case: water-play's `*.dxf -text`,
# a submitted CAD drawing whose CRLF bytes must stay exactly as issued.
d="$(mk_repo declared-minus-text)"
printf '*.dxf -text\n' >> "$d/.gitattributes"
commit_raw "$d" "drawings/layout.dxf" '  0\r\nSECTION\r\n  2\r\nHEADER\r\n'
[ "$(rc "$d")" = 0 ] \
  && ok "a path declared '-text' is exempt" \
  || bad "a path declared '-text' is exempt" "$(run "$d")"

# ...and the exemption is the declaration, not the repo: an undeclared CRLF
# shebang next to it must still fail.
commit_raw "$d" "scripts/bad.sh" '#!/bin/bash\r\necho hi\r\n' 100755
says "$d" 'scripts/bad\.sh' && ! says "$d" 'layout\.dxf' \
  && ok "'-text' exempts only the declared path" \
  || bad "'-text' exempts only the declared path" "$(run "$d")"

# ---- output shape ----------------------------------------------------------
# ls-files --eol separates its columns from the path with a TAB, and the attrs
# column contains a space ("attr/text eol=lf"). Splitting on whitespace instead
# would truncate any path containing a space.
d="$(mk_repo spaced-path)"
commit_raw "$d" "scripts/two words.sh" '#!/bin/bash\r\n' 100755
says "$d" 'two words\.sh' \
  && ok "a path containing a space is reported whole" \
  || bad "a path containing a space is reported whole" "$(run "$d")"

# ---- arg handling ----------------------------------------------------------
d="$(mk_repo argcheck)"
commit_raw "$d" "scripts/ok.sh" '#!/bin/bash\n' 100755
"$d/scripts/fix-line-endings.sh" --nonsense >/dev/null 2>&1; [ $? = 2 ] \
  && ok "an unknown flag exits 2, not silently as a check" \
  || bad "an unknown flag exits 2, not silently as a check"

echo "[line-endings-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
