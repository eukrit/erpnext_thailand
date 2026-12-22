#!/usr/bin/env bash
# export-doc-pdf.sh — render a docs/ HTML page to PDF via headless Chrome.
#
# Why this exists: documents go to external counterparties who must never be
# sent a raw .html attachment — many mail clients strip or quarantine it, and it
# renders unpredictably. Attach the PDF this produces instead. (A gateway page is
# a goco.bz sign-in wall to outsiders unless it has been shared with them by email
# passcode; even then, attach the PDF.)
#
# The source page is expected to carry an `@media print` block; without one the
# dark screen theme prints as a black page. The reference pattern — print rules
# that keep tall cards from leaving blank pages, plus click-to-zoom photographs —
# is docs/documents/reference-document-kit.html. Copy its KIT blocks. That page is
# GENERATED in the GOCO document style by scripts/render-reference-document-kit.py;
# a page built with scripts/vendor/goco_document.py passes the KIT CSS as extra_css
# and the lightbox markup + script as scripts=. Its print rules are tested by
# tests/goco-document-kit-test.sh. Chrome ignores break-after between grid items,
# so the kit lays the document's grid stacks out as blocks on paper.
#
# Usage:  ./scripts/export-doc-pdf.sh docs/documents/<page>.html [out.pdf]
set -euo pipefail

SRC="${1:?usage: export-doc-pdf.sh <path-to-html> [out.pdf]}"
[ -f "$SRC" ] || { echo "[export-pdf] ERROR: no such file: $SRC" >&2; exit 1; }
OUT="${2:-${SRC%.html}.pdf}"

CHROME="${CHROME_BIN:-}"
if [ -z "$CHROME" ]; then
  for c in "/c/Program Files/Google/Chrome/Application/chrome.exe" \
           "/c/Program Files (x86)/Microsoft/Edge/Application/msedge.exe" \
           "$(command -v google-chrome || true)" "$(command -v chromium || true)"; do
    [ -n "$c" ] && [ -f "$c" ] && { CHROME="$c"; break; }
  done
fi
[ -n "$CHROME" ] || { echo "[export-pdf] ERROR: no Chrome/Edge found. Set CHROME_BIN." >&2; exit 1; }

# Convert a POSIX path to one Chrome can open. `cygpath -m` handles every MSYS
# mount; the old `sed 's#^/c/#C:/#'` did not, so a page under a mounted path
# (Git Bash shows %TEMP% as /tmp/...) went to Chrome as a nonexistent path and
# the script reported OK over a PDF of Chrome's "file not found" page.
win_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"
  else printf '%s' "$1" | sed 's#^/\([a-zA-Z]\)/#\U\1:/#'; fi
}
ABS_SRC="$(win_path "$(cd "$(dirname "$SRC")" && pwd)/$(basename "$SRC")")"
ABS_OUT="$(win_path "$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")")"

"$CHROME" --headless --disable-gpu --no-pdf-header-footer \
  --print-to-pdf="$ABS_OUT" "file:///${ABS_SRC#/}" 2>&1 | tail -1

[ -f "$OUT" ] || { echo "[export-pdf] ERROR: no PDF produced" >&2; exit 1; }
echo "[export-pdf] OK  $OUT  ($(wc -c < "$OUT") bytes)"

# Page-break check. Prints the last line of every page (a page ending in a colon
# has stranded a lead-in; one ending mid-sentence has split a quote or table) and
# flags BLANK pages. A page is blank only if it has no text AND no image —
# counting dark pixels instead flags any light page holding a short table or a
# footer. Needs PyMuPDF; without it, prints the command to run by hand.
# First interpreter that actually RUNS -- `command -v python3` can land on the
# Windows Store App Execution Alias, which resolves on PATH but prints "Python
# was not found" and exits 49 without running anything. Probing by name only
# makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
if [ -n "$PY" ] && "$PY" -c "import fitz" 2>/dev/null; then
  echo "[export-pdf] Page breaks — read these before sending:"
  PYTHONIOENCODING=utf-8 "$PY" - "$OUT" <<'PYCHECK'
import sys, fitz
doc = fitz.open(sys.argv[1])
blank = []
for i, page in enumerate(doc):
    text = page.get_text().strip()
    if not text and not page.get_images(full=True):
        blank.append(i + 1)
        print(f"    {i+1:3}  (BLANK PAGE)")
    else:
        last = text.split(chr(10))[-1][:70] if text else "(images only)"
        print(f"    {i+1:3}  {last!r}")
print(f"[export-pdf] {doc.page_count} page(s); blank: {blank or 'none'}")
first = doc[0].get_text() if doc.page_count else ""
if any(sig in first for sig in ("ERR_FILE_NOT_FOUND", "ERR_ACCESS_DENIED",
                                "couldn\u2019t be accessed", "couldn't be accessed")):
    print("[export-pdf] ERROR: Chrome could not open the source page; this PDF is "
          "its error page, not your document.", file=sys.stderr)
    sys.exit(3)
PYCHECK
else
  echo "[export-pdf] Check page breaks before sending (pip install pymupdf to have this run for you):"
  echo "    python -c \"import fitz;d=fitz.open('$OUT');[print(i+1,repr(p.get_text().strip().split(chr(10))[-1][:70]) if p.get_text().strip() or p.get_images() else '(BLANK PAGE)') for i,p in enumerate(d)]\""
fi
