#!/usr/bin/env bash
# test_hub_live_urls.sh — Regression guard: every URL scripts/generate-hub-page.sh
# writes into docs/hub.live.html must be one the gateway can actually serve.
#
# The bug this locks down (v0.53.0): the live rows were built by STRIPPING the
# docs/ prefix, so the hub advertised <base>/build-summary.html. Nothing serves
# that path. Both gateway backends keep the prefix:
#   cloud_run  - the service routes /docs/<path> (survey src/main.py)
#   gcs_bucket - sync-pages-to-gcs.sh syncs into gs://<id>-pages/docs/
# Verified live on survey: /docs/build-summary.html 200, /build-summary.html 404.
#
# Three more links in the same family are checked here, all 404s before v0.53.0:
#   - the Architecture Summary row, built relative for the local hub and emitted
#     unchanged into the live one;
#   - the meta line's ../PROJECT_INDEX.md, which on the live hub resolves against
#     the gateway root;
#   - the local hub's "View Hub Page Live" toggle, pointed at /hub. There is no
#     /hub route on any backend - gateway.goco.bz/hub answers 404 to this day.
#
# HERMETIC: a throwaway repo under mktemp, no system/global git config, no hooks,
# and the origin remote is never contacted.
#
# Point it at a vendored copy before adopting the canonical script (Rule 21):
#   HUB_GENERATOR=<repo>/scripts/generate-hub-page.sh bash tests/test_hub_live_urls.sh
#
# Exit 0 = every check passed. Exit 1 = regression. Wired into scripts/verify.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
GEN="${HUB_GENERATOR:-$REPO_ROOT/scripts/generate-hub-page.sh}"
[ -f "$GEN" ] || { echo "[hub-live-test] FATAL: generator not found: $GEN" >&2; exit 1; }
GEN="$(cd "$(dirname "$GEN")" && pwd)/$(basename "$GEN")"

FAILS=0
pass() { echo "  [PASS] $1"; }
fail() { echo "  [FAIL] $1" >&2; FAILS=$((FAILS + 1)); }
has()  { grep -qF "$2" "$1"; }

BASE="https://gateway.goco.bz/demo-project"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0

proj="$TMP/demo-project"
mkdir -p "$proj/docs/reports" "$proj/docs/dashboards"
cd "$proj" || exit 1
git init -q . && git config user.email t@t && git config user.name t
git remote add origin https://github.com/example/demo-project.git
printf '# Demo\n' > PROJECT_INDEX.md
printf '# Build log\n' > BUILD_LOG.md
for f in docs/build-summary.html docs/architecture.html docs/reports/ponding.html \
         docs/dashboards/catalog.html; do printf '<html></html>\n' > "$f"; done
cat > hub.config.json <<JSON
{"LIVE_URL_BASE": "$BASE", "gateway": {"project_id": "demo-project"},
 "hub": {"live": {"enabled": true}}}
JSON
git add -A && git commit -qm init

bash "$GEN" >/dev/null 2>&1 || { echo "[hub-live-test] FATAL: generator failed" >&2; exit 1; }
[ -f docs/hub.live.html ] || { echo "[hub-live-test] FATAL: no docs/hub.live.html" >&2; exit 1; }

echo "[hub-live-test] live rows keep the docs/ prefix"
for p in build-summary.html architecture.html reports/ponding.html dashboards/catalog.html; do
  if has docs/hub.live.html "$BASE/docs/$p"; then pass "$BASE/docs/$p"
  else fail "missing $BASE/docs/$p"; fi
  if has docs/hub.live.html "\"$BASE/$p\""; then fail "prefix-stripped link present: $BASE/$p"
  else pass "no prefix-stripped $p"; fi
done

echo "[hub-live-test] no relative hrefs survive into the live hub"
for bad in 'href="architecture.html"' 'href="build-summary.html"' 'href="../PROJECT_INDEX.md"'; do
  if has docs/hub.live.html "$bad"; then fail "relative href on the live hub: $bad"
  else pass "no $bad"; fi
done

echo "[hub-live-test] the local hub's live toggle points at a real page"
if has docs/hub.html "$BASE/hub\""; then fail "toggle points at /hub, which 404s"
else pass "toggle is not /hub"; fi
if has docs/hub.html "$BASE/\">View Hub Page Live"; then pass "toggle points at $BASE/"
else fail "toggle does not point at $BASE/"; fi

echo "[hub-live-test] the local hub keeps its own relative links"
if has docs/hub.html 'href="build-summary.html"'; then pass "local rows stay relative"
else fail "local hub lost its relative rows"; fi

if [ "$FAILS" -eq 0 ]; then echo "[hub-live-test] all checks passed"; exit 0; fi
echo "[hub-live-test] $FAILS check(s) failed" >&2; exit 1
