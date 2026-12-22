#!/usr/bin/env bash
# check-hub-windows-test.sh -- scripts/check-hub-windows.sh finds both Windows-
# only hub defects, stays quiet on a clean hub, and passes the template's own
# generator. HUB_CHECK_MSYS_ROOT forces the check, so it runs on Linux CI too.
# Exit: 0 all pass, 1 failures.
set -uo pipefail
unset MSYS_NO_PATHCONV

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$REPO/scripts/check-hub-windows.sh"
GEN="$REPO/scripts/generate-hub-page.sh"
exec </dev/null

PASS=0 FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ROOT="C:/Program Files/Git/"     # what cygpath -m / prints, trailing slash included

# expect <desc> <want rc> <dir> [config json] <<< hub body
expect() {
  local desc="$1" want="$2" dir="$WORK/$3" cfg="${4:-}" rc=0
  mkdir -p "$dir/docs"
  cat > "$dir/docs/hub.html"
  [ -n "$cfg" ] && printf '%s\n' "$cfg" > "$dir/hub.config.json"
  ( cd "$dir" && HUB_CHECK_MSYS_ROOT="$ROOT" bash "$CHECK" ) >/dev/null 2>"$dir/err" || rc=$?
  [ "$rc" = "$want" ] && ok "$desc (rc=$rc)" || bad "$desc" "want rc=$want, got $rc: $(head -c 300 "$dir/err")"
}

echo "[hub-windows] MSYS-mangled titles"
expect "a title rewritten to the Git root fails" 1 mangled <<'EOF'
<tr><td><a href="our-projects-review.html">C:/Program Files/Git/our-projects review — Leka Studio</a></td><td><code>docs/our-projects-review.html</code></td></tr>
EOF
expect "a title that starts with '/' passes" 0 clean <<'EOF'
<tr><td><a href="our-projects-review.html">/our-projects review — Leka Studio</a></td><td><code>docs/our-projects-review.html</code></td></tr>
EOF

echo "[hub-windows] excluded pages listed anyway (CRLF patterns)"
EXCL='{"hub":{"exclude":["docs/reports/domyway/*","docs/old.html"]}}'
expect "a page under an exclude glob fails" 1 excl-glob "$EXCL" <<'EOF'
<tr><td><a href="reports/domyway/a.html">A</a></td><td><code>docs/reports/domyway/a.html</code></td></tr>
EOF
expect "a page named by an exact exclude fails" 1 excl-exact "$EXCL" <<'EOF'
<tr><td><a href="old.html">Old</a></td><td><code>docs/old.html</code></td></tr>
EOF
expect "pages no pattern excludes pass" 0 excl-none "$EXCL" <<'EOF'
<tr><td><a href="reports/b.html">B</a></td><td><code>docs/reports/b.html</code></td></tr>
EOF
expect "an excluded page that is also an extra_links target passes" 0 excl-curated \
  '{"hub":{"exclude":["docs/old.html"],"extra_links":[{"label":"Old","path":"/docs/old.html"}]}}' <<'EOF'
<tr><td><a href="../docs/old.html">Old</a></td><td><code>/docs/old.html</code></td></tr>
EOF
expect "the legacy flat exclude_globs key is read too" 1 excl-legacy '{"exclude_globs":["docs/old.html"]}' <<'EOF'
<tr><td><a href="old.html">Old</a></td><td><code>docs/old.html</code></td></tr>
EOF
expect "a config with CRLF line endings still parses" 1 excl-crlf $'{"hub":{"exclude":\r\n["docs/old.html"]}}\r' <<'EOF'
<tr><td><a href="old.html">Old</a></td><td><code>docs/old.html</code></td></tr>
EOF

echo "[hub-windows] the template's generator passes, on this platform for real"
# A repo's own generator (Rule 24) is checked by verify.sh §5 on its own hub,
# not here: this section pins the template's copy, like generate-hub-page-test.sh.
if [ -f "$REPO/.claude/own-generators.conf" ] \
   && awk '{ sub(/#.*/, ""); gsub(/[[:space:]]/, "") } $0 == "generate-hub-page.sh" { f = 1 } END { exit !f }' "$REPO/.claude/own-generators.conf"; then
  echo "  skip scripts/generate-hub-page.sh is this repo's own (.claude/own-generators.conf)"
else
P="$WORK/real"
mkdir -p "$P/docs/reports/domyway"
cp "$GEN" "$P/generate-hub-page.sh"
printf '<html><head><title>/our-projects review — Leka Studio</title></head><body>Generated 2026-01-02</body></html>\n' > "$P/docs/reports/slash.html"
printf '<html><head><title>Hidden</title></head><body>Generated 2026-01-02</body></html>\n' > "$P/docs/reports/domyway/a.html"
printf '<html><head><title>Hidden too</title></head><body>Generated 2026-01-02</body></html>\n' > "$P/docs/reports/domyway/b.html"
printf '%s\n' '{"hub":{"live":{"enabled":false},"exclude":["docs/reports/domyway/a.html","docs/reports/domyway/b.html"]}}' > "$P/hub.config.json"
( cd "$P" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 )
grep -qF 'domyway' "$P/docs/hub.html" && bad "the generator honours every exclude pattern" "$(grep -o '<code>[^<]*domyway[^<]*</code>' "$P/docs/hub.html" | tr '\n' ' ')" \
                                      || ok "the generator honours every exclude pattern"
rc=0; ( cd "$P" && bash "$CHECK" ) 2>"$WORK/real.err" || rc=$?
[ "$rc" = 0 ] && ok "check-hub-windows.sh passes its hub (rc=0)" || bad "check-hub-windows.sh passes its hub" "$(head -c 300 "$WORK/real.err")"
fi

echo
echo "[hub-windows] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
