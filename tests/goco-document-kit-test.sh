#!/usr/bin/env bash
# goco-document-kit-test.sh -- docs/documents/reference-document-kit.html is GENERATED in the GOCO
# document house style by scripts/render-reference-document-kit.py (vendored scripts/vendor/goco_document.py),
# and keeps the print + click-to-zoom KIT blocks scripts/export-doc-pdf.sh points authors at.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; }
PY=""
for c in python3 python py; do "$c" -c 'import json' >/dev/null 2>&1 && { PY="$c"; break; }; done
[ -n "$PY" ] || { echo "[goco-document-kit-test] no python -- skipping (will run in CI)" >&2; exit 2; }
KIT="$REPO/docs/documents/reference-document-kit.html"
GEN="$REPO/scripts/render-reference-document-kit.py"

has() { grep -q -- "$2" "$1" && ok "$3" || bad "$3 (missing: $2)"; }

[ -f "$REPO/scripts/vendor/goco_document.py" ] && ok "goco_document.py is vendored" || bad "scripts/vendor/goco_document.py missing"
has "$REPO/scripts/vendor/goco_document.py" '^GOCO_DOCUMENT_VERSION = ' "vendored template carries its version"
"$PY" "$GEN" --check >"$WORK/o" 2>&1 && ok "kit page is what the generator writes" || { bad "kit page is stale vs generator"; cat "$WORK/o" >&2; }
has "$KIT" 'name="generator" content="goco-document ' "kit page is rendered by goco_document"
has "$KIT" 'class="topbar"' "kit page has the GOCO topbar"
has "$KIT" '@page { size: A4' "print: A4 page rule kept"
has "$KIT" 'break-inside: avoid' "print: keep-whole rules kept"
has "$KIT" 'id="lbx"' "click-to-zoom lightbox markup kept"
has "$KIT" 'KIT -- copy from here' "KIT copy markers kept"
# No second theme: the kit must not carry its own :root palette beside the house style.
n="$(grep -c -- '--paper:' "$KIT" || true)"; [ "$n" = "0" ] && ok "no private palette (--paper) beside the house style" || bad "kit still defines its own palette"

# A stale page is caught: copy the generator tree, damage the page, expect rc 1.
mkdir -p "$WORK/t/scripts" "$WORK/t/docs/documents"
cp -r "$REPO/scripts/vendor" "$WORK/t/scripts/vendor"; cp "$GEN" "$WORK/t/scripts/"
sed 's/Reference document kit/Reference document KIT/' "$KIT" > "$WORK/t/docs/documents/reference-document-kit.html"
"$PY" "$WORK/t/scripts/render-reference-document-kit.py" --check >/dev/null 2>&1; rc=$?
[ "$rc" = "1" ] && ok "--check exits 1 on a stale page" || bad "--check rc=$rc on a stale page, want 1"

echo "[goco-document-kit-test] $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
