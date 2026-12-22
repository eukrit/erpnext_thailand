#!/usr/bin/env bash
# ============================================================================
# generate-architecture-page-test.sh — behaviour tests for
#                                      scripts/generate-architecture-page.sh
# ============================================================================
# This generator runs in every project on every verify and had no test, which
# is how it shipped a page that reported real content as absent:
#
#   Precedence  The databases line read
#                 table_html(db_md) or '<ul>' + ... if md_list(db_md) else "None declared."
#               which Python parses as
#                 (table_html(...) or '<ul>' + ...) if md_list(...) else "None declared."
#               — the whole expression gated on the *list* test. A section
#               written as a TABLE has no bullets, so it fell to the else branch
#               and printed "None declared" with the finished table discarded.
#
#   Shape       Security Surface went through table_html() alone, so a project
#               that wrote that section as bullets got "No security surface
#               declared" on a page pointing at its own SECURITY.md.
#
# Neither was visible from this repo. Its own Databases section is prose ("None.
# The template holds no state.") and its own Security Surface is a table, so the
# template's page rendered correctly while scaffolded projects' pages did not —
# found by hand in leka-standards, which owns a Firestore DB and a bucket.
#
# That is the reason these assertions parse the emitted HTML for the *content*
# rather than grepping for a marker: the failure mode is a well-formed page that
# quietly says nothing is there.
#
# Each case builds a throwaway project — its own PROJECT_INDEX.md, its own copy
# of the script — under a temp dir. Nothing outside it is touched, no network.
#
# Exit: 0 all pass · 1 failures · 2 no python3 (skipped; same convention as the
#       other generator tests and the jq/gitleaks steps in verify.sh)
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$REPO/scripts/generate-architecture-page.sh"
[ -f "$SRC" ] || { echo "[arch-test] missing $SRC" >&2; exit 1; }

# Probe by running, not by `command -v`: on Windows `python` resolves to the
# Microsoft Store stub, which is on PATH and exits non-zero.
PY=""
for c in python3 python py; do
  command -v "$c" >/dev/null 2>&1 || continue
  "$c" -c 'import sys; raise SystemExit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1 \
    && { PY="$c"; break; }
done
[ -n "$PY" ] || { echo "[arch-test] no python3 — skipping (will run in CI)"; exit 2; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

TMP="$(mktemp -d 2>/dev/null || mktemp -d -t archtest)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# build_project <name> <project-index-heredoc-file>  → prints the project dir
build_project() {
  local name="$1" body="$2" dir="$TMP/$1"
  mkdir -p "$dir/scripts" "$dir/docs"
  cp "$SRC" "$dir/scripts/"
  cp "$body" "$dir/PROJECT_INDEX.md"
  ( cd "$dir" && bash scripts/generate-architecture-page.sh . >/dev/null 2>&1 )
  echo "$dir"
}

# section_text <html-file> <h2 text> → the section's rendered text, tags stripped
section_text() {
  "$PY" - "$1" "$2" <<'PYEOF'
import sys, re, pathlib
h = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
head = "<h2>" + sys.argv[2]
i = h.find(head)
if i < 0:
    print("<<SECTION MISSING>>"); raise SystemExit(0)
j = h.find("</h2>", i)
k = h.find("<h2", j)
chunk = h[j:k if k > 0 else j + 1200]
print(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", chunk)).strip())
PYEOF
}

# ---------------------------------------------------------------------------
echo "[arch-test] a section written as a table renders as a table"
# ---------------------------------------------------------------------------
cat > "$TMP/tables.md" <<'EOF'
# demo — Project Index

## Status

- Stage: demo

## Directory map

| Path | Purpose |
|---|---|
| `src/` | Source code |

## Databases & data stores

| Resource | Identifier | Location |
|---|---|---|
| Firestore (Native) | `demo-db` | asia-southeast1 |
| GCS bucket | `gs://demo` | asia-southeast1 |

## Security surface

| Surface | Exposure | Control |
|---|---|---|
| Public HTTP | none | no deployed service |
EOF
DIR="$(build_project tables "$TMP/tables.md")"
OUT="$DIR/docs/architecture.html"

txt="$(section_text "$OUT" 'Databases &amp; Data Stores')"
case "$txt" in
  *"demo-db"*) ok "databases table content reaches the page" ;;
  *) bad "databases table content reaches the page" "got: $txt" ;;
esac
case "$txt" in
  *"None declared"*) bad "a populated databases table is not reported as empty" "got: $txt" ;;
  *) ok "a populated databases table is not reported as empty" ;;
esac

txt="$(section_text "$OUT" 'Security Surface')"
case "$txt" in
  *"no deployed service"*) ok "security surface table content reaches the page" ;;
  *) bad "security surface table content reaches the page" "got: $txt" ;;
esac

txt="$(section_text "$OUT" 'Directory Map')"
case "$txt" in
  *"Source code"*) ok "directory map table content reaches the page" ;;
  *) bad "directory map table content reaches the page" "got: $txt" ;;
esac

# ---------------------------------------------------------------------------
echo "[arch-test] a section written as bullets renders as a list"
# ---------------------------------------------------------------------------
cat > "$TMP/lists.md" <<'EOF'
# demo — Project Index

## Status

- Stage: demo

## Databases & data stores

- Firestore `demo-db` in asia-southeast1
- GCS bucket `gs://demo`

## Security surface

- See `SECURITY.md` — threat model + risk matrix.
EOF
DIR="$(build_project lists "$TMP/lists.md")"
OUT="$DIR/docs/architecture.html"

txt="$(section_text "$OUT" 'Databases &amp; Data Stores')"
case "$txt" in
  *"demo-db"*) ok "databases bullets reach the page" ;;
  *) bad "databases bullets reach the page" "got: $txt" ;;
esac

txt="$(section_text "$OUT" 'Security Surface')"
case "$txt" in
  *"SECURITY.md"*) ok "security surface bullets reach the page" ;;
  *) bad "security surface bullets reach the page" "got: $txt" ;;
esac

# ---------------------------------------------------------------------------
echo "[arch-test] sentence-case headings are matched"
# ---------------------------------------------------------------------------
# The section names in the script are Title Case; PROJECT_INDEX.md.template
# writes them in sentence case. Both fixtures above already use sentence case,
# so this asserts the Title-Case form is equally accepted rather than the
# renderer having merely swapped which one it understands.
cat > "$TMP/titlecase.md" <<'EOF'
# demo — Project Index

## Status

- Stage: demo

## Databases & Data Stores

| Resource | Identifier |
|---|---|
| Firestore (Native) | `titled-db` |
EOF
DIR="$(build_project titlecase "$TMP/titlecase.md")"
txt="$(section_text "$DIR/docs/architecture.html" 'Databases &amp; Data Stores')"
case "$txt" in
  *"titled-db"*) ok "Title Case headings are matched too" ;;
  *) bad "Title Case headings are matched too" "got: $txt" ;;
esac

# ---------------------------------------------------------------------------
echo "[arch-test] a genuinely empty section still says so"
# ---------------------------------------------------------------------------
# The fix must not turn "nothing declared" into a blank or a broken list — this
# repo's own Databases section is exactly this shape.
cat > "$TMP/empty.md" <<'EOF'
# demo — Project Index

## Status

- Stage: demo

## Databases & data stores

_(None. The template holds no state.)_
EOF
DIR="$(build_project empty "$TMP/empty.md")"
txt="$(section_text "$DIR/docs/architecture.html" 'Databases &amp; Data Stores')"
case "$txt" in
  *"None declared"*) ok "an empty databases section still reports as empty" ;;
  *) bad "an empty databases section still reports as empty" "got: $txt" ;;
esac

# ---------------------------------------------------------------------------
echo "[arch-test] the page is well-formed and declares utf-8"
# ---------------------------------------------------------------------------
DIR="$(build_project tables2 "$TMP/tables.md")"
"$PY" - "$DIR/docs/architecture.html" <<'PYEOF' && ok "output parses as HTML and decodes as UTF-8" || bad "output parses as HTML and decodes as UTF-8"
import sys, pathlib
from html.parser import HTMLParser
raw = pathlib.Path(sys.argv[1]).read_bytes()
raw.decode("utf-8")                      # strict: a partial sequence raises
class P(HTMLParser):
    def error(self, m): raise ValueError(m)
P().feed(raw.decode("utf-8"))
PYEOF

# ---------------------------------------------------------------------------
echo "[arch-test] the page is LF, even where text-mode writes are CRLF"
# ---------------------------------------------------------------------------
# The page was written with Path.write_text, which on Windows turns every "\n"
# into CRLF. Fixed by writing bytes (canonical go-access-gateway v0.70.0, #227).
# The native case catches it on Windows. The shim case catches it on Linux CI:
# a sitecustomize on PYTHONPATH gives text-mode writes Windows newline
# translation, which is exactly what Windows does to write_text.
n_cr() { tr -cd '\r' < "$1" | wc -c | tr -d ' '; }   # grep strips CR on Git for Windows

DIR="$(build_project lf-native "$TMP/tables.md")"
n="$(n_cr "$DIR/docs/architecture.html")"
[ "$n" = 0 ] && ok "native: no CR in architecture.html" || bad "native: no CR in architecture.html" "$n CR byte(s)"

SHIM="$TMP/shim-crlf"
mkdir -p "$SHIM"
cat > "$SHIM/sitecustomize.py" <<'PYEOF'
import builtins, functools, io
_real_open = io.open
def _crlf_open(file, mode="r", buffering=-1, encoding=None, errors=None,
               newline=None, closefd=True, opener=None):
    if "b" not in mode and newline is None and any(c in mode for c in "wax+"):
        newline = "\r\n"
    return _real_open(file, mode, buffering, encoding, errors, newline,
                      closefd, opener)
io.open = builtins.open = functools.partial(_crlf_open)  # a partial does not bind as a method (3.10 pathlib keeps io.open as a class attribute)
PYEOF
SHIM_PP="$(cygpath -w "$SHIM" 2>/dev/null || echo "$SHIM")"   # native Windows python needs a Windows path
GPY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)       # the generator's own resolution
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then GPY="$(command -v "$_py_c")"; break; fi
done
# Trust the shim only after proving it bites on that interpreter. Under CI
# (GitHub Actions sets CI; verify.sh --ci-mode, as Cloud Build runs it, sets
# VERIFY_CI_MODE) a shim that does not take effect is a failure, so the Linux
# guard cannot quietly go away. On Windows the probe passes with or without the
# shim, since native write_text already emits CRLF; it proves the shim only on
# Linux, which is the platform that needs it.
PROBE="$TMP/probe.txt"
[ -n "$GPY" ] && PYTHONPATH="$SHIM_PP" "$GPY" -c \
  "import pathlib,sys; pathlib.Path(sys.argv[1]).write_text('a\nb')" "$(cygpath -w "$PROBE" 2>/dev/null || echo "$PROBE")" 2>/dev/null
if [ -f "$PROBE" ] && [ "$(n_cr "$PROBE")" = 1 ]; then
  DIR="$(PYTHONPATH="$SHIM_PP" build_project lf-shim "$TMP/tables.md")"
  n="$(n_cr "$DIR/docs/architecture.html")"
  [ "$n" = 0 ] && ok "crlf-files shim: no CR in architecture.html" || bad "crlf-files shim: no CR in architecture.html" "$n CR byte(s)"
  case "$(section_text "$DIR/docs/architecture.html" 'Databases &amp; Data Stores')" in
    *"demo-db"*) ok "crlf-files shim: the real page was generated" ;;
    *) bad "crlf-files shim: the real page was generated" "fixture content missing" ;;
  esac
elif [ -n "${CI:-}${VERIFY_CI_MODE:-}" ]; then
  bad "crlf-files shim takes effect" "the Linux guard for the LF fix is not running"
else
  echo "  skip crlf-files shim did not take effect on this interpreter"
fi

# ---------------------------------------------------------------------------
echo "[arch-test] _italic_ never reaches into code spans, links or paths"
# ---------------------------------------------------------------------------
# The _italic_ rule ran over the whole rendered string, so it put <em> inside a
# <code> span (`gs://x/_tmp_/`) and inside an href (a /_static_/ URL), breaking
# both. Found in review of go-access-gateway v0.84.0.
cat > "$TMP/italic.md" <<'EOF'
# demo — Project Index

## Status

- Bucket `gs://demo/_tmp_/` holds scratch output
- Assets at https://example.com/_static_/app.js are cached
- Linked [docs](https://example.com/_guide_/index.html) for setup
- This is _really_ important
- snake_case_name and a bare path a/_seg_/b stay as they are
EOF
DIR="$(build_project italic "$TMP/italic.md")"
OUT="$DIR/docs/architecture.html"
has()  { grep -qF -- "$2" "$1"; }
for want in '<code>gs://demo/_tmp_/</code>' \
            'href="https://example.com/_static_/app.js"' \
            'href="https://example.com/_guide_/index.html"' \
            '<em>really</em>' \
            'snake_case_name' \
            'a/_seg_/b'; do
  has "$OUT" "$want" && ok "rendered: $want" || bad "rendered: $want" "$(grep -o '<li>[^<]*\(<[^>]*>[^<]*\)*</li>' "$OUT" | head -5 | tr '\n' ' ')"
done
for unwanted in '<em>tmp</em>' '<em>static</em>' '<em>guide</em>' '<em>seg</em>'; do
  has "$OUT" "$unwanted" && bad "no $unwanted" "found in $(basename "$OUT")" || ok "no $unwanted"
done

echo
echo "[arch-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
