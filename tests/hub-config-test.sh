#!/usr/bin/env bash
# ============================================================================
# hub-config-test.sh — generate-hub-page.sh config parsing + check-hub-config.sh
# ============================================================================
# Covers the canonical/legacy shape matrix that motivated v5.3.51: the template
# declared live-hub settings under keys the generator never read, so scaffolded
# projects silently got no docs/hub.live.html and no extra_links.
#
# Shared byte-for-byte by claude-template-v6 and go-access-gateway (Rule 21: the
# generator is one file in both). The checker half needs scripts/check-hub-config.sh
# and hub.config.template.json, which only the template ships, so it skips where
# they are absent; the generator half runs everywhere.
#
# Exit: 0 all pass · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GEN="$REPO/scripts/generate-hub-page.sh"
CHK="$REPO/scripts/check-hub-config.sh"
PASS=0; FAIL=0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ok()   { PASS=$((PASS+1)); echo "  ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

# Build a throwaway project dir with the given hub.config.json, run the
# generator in it, and leave the results for inspection.
mk_project() {
  # Separate `local` statements: bash expands every argument of the builtin
  # before performing any of the assignments, so "$WORK/$name" on the same line
  # would read an unset $name.
  local name="$1"
  local config="$2"
  local dir="$WORK/$name"
  rm -rf "$dir"; mkdir -p "$dir/docs"
  printf '%s' "$config" > "$dir/hub.config.json"
  printf '<html><head><title>Build Summary</title></head><body>Generated 2026-08-03</body></html>' \
    > "$dir/docs/build-summary.html"
  echo "$dir"
}

CANONICAL='{
  "project": "demo",
  "LIVE_URL_BASE": "https://gateway.goco.bz/demo",
  "gateway": {"project_id": "demo"},
  "hub": {
    "live": {"enabled": true},
    "exclude": ["docs/skipme.html"],
    "extra_links": [{"label": "Sibling hub", "url": "https://gateway.goco.bz/other"}]
  }
}'

# The exact shape hub.config.template.json shipped before v5.3.51.
LEGACY='{
  "project": "demo",
  "live": {"enabled": true, "base_url": "https://gateway.goco.bz/demo"},
  "exclude_globs": ["docs/skipme.html"],
  "extra_links": [{"label": "Sibling hub", "url": "https://gateway.goco.bz/other"}]
}'

echo "== generator: canonical shape =="
d=$(mk_project canonical "$CANONICAL")
printf '<html><title>Skip Me</title></html>' > "$d/docs/skipme.html"
( cd "$d" && "$GEN" >/dev/null 2>&1 )
[ -f "$d/docs/hub.live.html" ] && ok "hub.live.html generated" || bad "hub.live.html generated"
grep -q "Sibling hub" "$d/docs/hub.html" && ok "extra_links rendered" || bad "extra_links rendered"
grep -q "skipme" "$d/docs/hub.html" && bad "hub.exclude honored" "skipme.html was listed" || ok "hub.exclude honored"
# Under /docs/: both gateway backends serve the page there, and the docs/-stripped
# form this case used to assert 404s (go-access-gateway v0.53.0,
# tests/test_hub_live_urls.sh).
grep -q "gateway.goco.bz/demo/docs/build-summary.html" "$d/docs/hub.live.html" \
  && ok "live hub uses absolute gateway URLs" || bad "live hub uses absolute gateway URLs"

echo "== generator: legacy flat shape (the pre-fix template) =="
d=$(mk_project legacy "$LEGACY")
printf '<html><title>Skip Me</title></html>' > "$d/docs/skipme.html"
( cd "$d" && "$GEN" >/dev/null 2>&1 )
[ -f "$d/docs/hub.live.html" ] && ok "hub.live.html generated via fallback" || bad "hub.live.html generated via fallback"
grep -q "Sibling hub" "$d/docs/hub.html" && ok "top-level extra_links rendered" || bad "top-level extra_links rendered"
grep -q "skipme" "$d/docs/hub.html" && bad "exclude_globs honored" "skipme.html was listed" || ok "exclude_globs honored"

echo "== generator: canonical wins over stale legacy =="
# hub.live.enabled=false must NOT fall through to a lingering live.enabled=true.
d=$(mk_project mixed '{
  "project": "demo",
  "LIVE_URL_BASE": "https://gateway.goco.bz/demo",
  "live": {"enabled": true, "base_url": "https://gateway.goco.bz/WRONG"},
  "hub": {"live": {"enabled": false}}
}')
( cd "$d" && "$GEN" >/dev/null 2>&1 )
[ -f "$d/docs/hub.live.html" ] && bad "presence-based fallback (false wins)" "live hub built anyway" \
  || ok "presence-based fallback (canonical false wins)"
grep -q "WRONG" "$d/docs/hub.html" && bad "canonical LIVE_URL_BASE wins" || ok "canonical LIVE_URL_BASE wins"

echo "== generator: extra_links key aliases =="
d=$(mk_project aliases '{
  "project": "demo",
  "hub": {"extra_links": [
    {"title": "Title spelling", "url": "https://example.invalid/a"},
    {"label": "Href spelling", "href": "https://example.invalid/b"}
  ]}
}')
( cd "$d" && "$GEN" >/dev/null 2>&1 )
grep -q "Title spelling" "$d/docs/hub.html" && ok "title= alias rendered" || bad "title= alias rendered"
grep -q "Href spelling" "$d/docs/hub.html" && ok "href= alias rendered" || bad "href= alias rendered"

echo "== generator: UTF-8 BOM config is still read =="
d=$(mk_project bom "$CANONICAL")
printf '\xef\xbb\xbf%s' "$CANONICAL" > "$d/hub.config.json"
( cd "$d" && "$GEN" >/dev/null 2>&1 )
[ -f "$d/docs/hub.live.html" ] && ok "BOM config parsed" || bad "BOM config parsed" "whole config was ignored"

# ---- checker ---------------------------------------------------------------
if [ ! -f "$CHK" ]; then
  echo "== checker: skipped -- no scripts/check-hub-config.sh in this repo =="
  echo
  echo "[hub-config-test] $PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ]
  exit
fi

# run_chk <json> -> sets RC and OUT
run_chk() {
  local dir="$WORK/chk"; rm -rf "$dir"; mkdir -p "$dir"
  printf '%s' "$1" > "$dir/hub.config.json"
  OUT=$( cd "$dir" && "$CHK" ${2:-} 2>&1 ); RC=$?
}

echo "== checker: failures =="
run_chk '{"hub": {"live": {"enabled": true}}}'
[ "$RC" = "1" ] && ok "live enabled without a base URL fails" || bad "live enabled without a base URL fails" "rc=$RC"

run_chk '{"live": {"enabled": true}}'
[ "$RC" = "1" ] && ok "legacy live.enabled without base fails too" || bad "legacy live.enabled without base fails too" "rc=$RC"

run_chk '{"hub": {"extra_links": [{"label": "no url here"}]}}'
[ "$RC" = "1" ] && ok "extra_link with no url fails" || bad "extra_link with no url fails" "rc=$RC"

run_chk '{"hub": {"extra_links": [{"url": "https://example.invalid"}]}}'
[ "$RC" = "1" ] && ok "extra_link with no label fails" || bad "extra_link with no label fails" "rc=$RC"

run_chk '{"hub": {"extra_links": [{"label":"a","url":"u"}]}, "extra_links": [{"label":"b","url":"v"}]}'
[ "$RC" = "1" ] && ok "extra_links in both places fails" || bad "extra_links in both places fails" "rc=$RC"

run_chk '{not json'
[ "$RC" = "1" ] && ok "unparseable config fails" || bad "unparseable config fails" "rc=$RC"

echo "== checker: warnings (pass without --strict) =="
run_chk "$LEGACY"
[ "$RC" = "0" ] && ok "legacy shape passes (honored)" || bad "legacy shape passes" "rc=$RC out=$OUT"
echo "$OUT" | grep -q "legacy spelling" && ok "legacy shape warns" || bad "legacy shape warns" "$OUT"
run_chk "$LEGACY" --strict
[ "$RC" = "1" ] && ok "--strict promotes warnings to failures" || bad "--strict promotes warnings" "rc=$RC"

run_chk '{"hub": {"section_order": ["essentials"]}}'
echo "$OUT" | grep -q "hub.section_order" && ok "inert hub.* key warns" || bad "inert hub.* key warns" "$OUT"
[ "$RC" = "0" ] && ok "inert key alone does not fail" || bad "inert key alone does not fail" "rc=$RC"

run_chk '{"hub": {"live": {"enabled": false, "_doc": "note"}, "_doc": "x"}}'
echo "$OUT" | grep -q "_doc" && bad "underscore keys are exempt" "$OUT" || ok "underscore keys are exempt"

echo "== checker: the shipped template passes --strict =="
OUT=$( cd "$REPO" && "$CHK" --strict hub.config.template.json 2>&1 ); RC=$?
[ "$RC" = "0" ] && ok "hub.config.template.json is clean under --strict" \
  || bad "hub.config.template.json is clean under --strict" "$OUT"

echo
echo "[hub-config-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
