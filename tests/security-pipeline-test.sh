#!/usr/bin/env bash
# security-pipeline-test.sh -- pins the v7.0.0 security pipeline (design doc
# docs/design/secure-pipeline-and-audit.md, section 3). Each control below is
# named in that doc by the file that enforces it; this test is what keeps the
# claim true. Run by verify.sh. Offline: no download, no GitHub call.
#
#   static     every `uses:` is a commit SHA with a tag comment; the semgrep image
#              is pinned by digest; no workflow or Cloud Build step downloads a
#              scanner except through scripts/install-security-tool.sh; every
#              pin in .github/security-tools.env has a version and a sha256, and
#              the trufflehog version agrees with verify.yml + nightly; every
#              Dependabot ecosystem has a cooldown; workflow-audit.yml runs
#              zizmor + actionlint; the three scans decide via security-gate.py.
#   installer  a matching hash installs; a wrong hash or a missing pin refuses,
#              and installs nothing. With a token the authenticated API is tried
#              first and the token never reaches argv; without one the release
#              URL, then the anonymous API; a body that fails the pin moves on to
#              the next source, and a mismatch from every source still refuses.
#   gate       new findings fail only when enforcing; baselined ones pass and
#              survive a line shift; an expired entry is reported OVERDUE; a
#              scanner that failed or wrote no report fails closed when
#              enforcing; trivy blocks by severity.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[security-pipeline-test] no python -- skipped"; exit 2; }
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && printf '       %s\n' "$2" >&2; }
check() { if [ "$2" = "0" ]; then ok "$1"; else bad "$1" "${3:-}"; fi; }
# An assertion this repo cannot make. Counted as neither a pass nor a fail, and
# printed with its reason, so a skip can never be read as coverage.
skip() { echo "  skip $1 -- $2"; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
WF="$ROOT/.github/workflows"

# ---- static ------------------------------------------------------------------
out="$(grep -nE '^\s*-?\s*uses:' "$WF"/*.yml | grep -vE 'uses:\s*\./' \
       | grep -vE 'uses:\s*[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}\s+#\s*v[0-9]' || true)"
check "every uses: is pinned to a commit SHA with a # vX tag comment" "$([ -z "$out" ]; echo $?)" "$out"

out="$(grep -nE '^\s*image:' "$WF"/*.yml | grep -vE '@sha256:[0-9a-f]{64}\s*$' || true)"
check "every workflow container image is pinned by digest" "$([ -z "$out" ]; echo $?)" "$out"

# Every Cloud Build config in <dir>: cloudbuild.yaml, cloudbuild-<svc>.yaml,
# cloudbuild.<job>.yaml, and cloudbuild/<job>.yaml (issue #42, matching
# scripts/list-deployed-dockerfiles.sh). Parked *.pre-upgrade copies are excluded.
list_cb_configs() {
  local dir="$1" f ng=0
  shopt -q nullglob && ng=1
  shopt -s nullglob
  for f in "$dir"/cloudbuild*.yaml "$dir"/cloudbuild*.yml "$dir"/cloudbuild/*.yaml "$dir"/cloudbuild/*.yml; do
    [ -f "$f" ] || continue
    case "$f" in *.pre-upgrade) continue ;; esac
    printf '%s\n' "$f"
  done
  [ "$ng" = 1 ] || shopt -u nullglob
}

# Run the three Cloud Build static controls against <dir> (check 1 also takes
# optional workflow files after <dir>). Extracted so the suite exercises
# per-service and cloudbuild/*.yaml fixtures directly alongside $ROOT.
check_cloudbuild_controls() {
  local dir="$1"; shift
  local cbs=() f rel marker reason dl_out="" bare_out=""
  while IFS= read -r f; do
    [ -n "$f" ] && cbs+=("$f")
  done < <(list_cb_configs "$dir")

  if [ "$#" -gt 0 ] || [ "${#cbs[@]}" -gt 0 ]; then
    dl_out="$(grep -nE 'releases/download|contrib/install\.sh|install\.sh *\|' "$@" "${cbs[@]}" 2>/dev/null || true)"
  fi
  check "no workflow or Cloud Build step downloads a scanner except via install-security-tool.sh" \
    "$([ -z "$dl_out" ]; echo $?)" "$dl_out"

  # Each Cloud Build config is checked for scan-image only when it is deployed
  # and builds a container image: a repo that deploys Cloud Functions or Cloud Run
  # from source has no image to scan (v7.0.4), and an undeployed config marked
  # `# build-check: not-deployed — <reason>` (v7.6.3) ships no image either.
  for f in "${cbs[@]}"; do
    rel="${f#$dir/}"
    marker="$(grep -m1 -E '^[[:space:]]*#[[:space:]]*build-check:[[:space:]]*not-deployed([^A-Za-z0-9_-]|$)' "$f" 2>/dev/null || true)"
    if [ -n "$marker" ]; then
      reason="$(printf '%s' "$marker" | tr -d '\r' \
        | sed -E 's/^[[:space:]]*#[[:space:]]*build-check:[[:space:]]*not-deployed//' \
        | sed -E 's/^([[:space:]]|-|:|—|–)+//; s/[[:space:]]+$//')"
      if [ -z "$reason" ]; then
        bad "$rel: '# build-check: not-deployed' carries a reason" \
          "add a reason after '# build-check: not-deployed — <what you checked, and when>'"
      else
        skip "$rel builds an image, so it scans it via security-gate.py" "not deployed: $reason"
      fi
      continue
    fi
    if grep -qE "cloud-builders/docker|docker (build|push)|^images:|trivy image" "$f"; then
      grep -q 'scripts/security-gate.py' "$f"
      check "$rel builds an image, so it scans it via security-gate.py" "$?" \
        "no image scan in $rel. Copy the 'scan-image' step from repo-template's cloudbuild.yaml right after the step that pushes the image; if the steps use waitFor:, give the push and deploy steps id: fields (e.g. push-image, deploy) and add 'scan-image' to the deploy step's waitFor list. It only reports until .github/security-enforce.opt-in."
    fi
  done

  # v7.0.5: cloud-sdk 592.0.0 has no python3 on PATH, so a bare `python3` in a
  # cloud-sdk step fails the deploy (measured 2026-11-04; slack-gateway v0.7.8).
  if [ "${#cbs[@]}" -gt 0 ]; then
    bare_out="$(grep -nHE '^[[:space:]]+python3 scripts/' "${cbs[@]}" 2>/dev/null || true)"
  fi
  check "no Cloud Build step calls a bare python3 script" "$([ -z "$bare_out" ]; echo $?)" "$bare_out"
}

out="$(grep -nE 'releases/download|contrib/install\.sh|install\.sh *\|' "$WF"/*.yml 2>/dev/null || true)"
# Checked together with every Cloud Build config below (check_cloudbuild_controls).

# v7.2.5: a workflow step that installs a scanner passes the job's token, so the
# download is authenticated (anonymous traffic is what GitHub throttles first).
# Steps are split on their `- ` at step indent; each one that runs the installer
# must carry `GH_TOKEN: ${{ github.token }}` in its own env.
out="$("$PY" - "$WF"/*.yml <<'PY'
import os, re, sys
for path in sys.argv[1:]:
    text = open(path, encoding="utf-8").read()
    for step in re.split(r"(?m)^(?=      - )", text):
        code = "\n".join(l for l in step.splitlines() if not l.lstrip().startswith("#"))
        if "install-security-tool.sh" in code and not re.search(
                r"(?m)^\s+GH_TOKEN: \$\{\{ github\.token \}\}\s*$", code):
            print(f"{os.path.basename(path)}: {code.strip().splitlines()[0]}")
PY
)"
check "every workflow step that runs install-security-tool.sh passes GH_TOKEN (authenticated download)" \
  "$([ -z "$out" ]; echo $?)" "$out"

ENV="$ROOT/.github/security-tools.env"
tools="$(sed -n 's/^  \([a-z]*\))[[:space:]].*/\1/p' "$ROOT/scripts/install-security-tool.sh")"
missing=""
for t in $tools; do
  U="$(printf '%s' "$t" | tr '[:lower:]' '[:upper:]')"
  grep -qE "^${U}_VERSION=[0-9][0-9.]*$" "$ENV" || missing="$missing ${U}_VERSION"
  grep -qE "^${U}_SHA256=[0-9a-f]{64}$" "$ENV" || missing="$missing ${U}_SHA256"
done
check "security-tools.env pins a version and sha256 for each of: $(echo $tools)" \
  "$([ -n "$tools" ] && [ -z "$missing" ]; echo $?)" "missing:$missing"

pin="$(sed -n 's/^TRUFFLEHOG_VERSION=//p' "$ENV")"
bad_pins=""
for f in verify.yml nightly-secrets-scan.yml; do
  v="$(sed -n "s/^[[:space:]]*TRUFFLEHOG_VERSION:[[:space:]]*['\"]\{0,1\}\([0-9.]*\).*/\1/p" "$WF/$f")"
  [ "$v" = "$pin" ] || bad_pins="$bad_pins $f=$v"
done
check "TRUFFLEHOG_VERSION in verify.yml and nightly-secrets-scan.yml matches security-tools.env ($pin)" \
  "$([ -z "$bad_pins" ]; echo $?)" "env=$pin;$bad_pins"

for f in "$ROOT/.github/dependabot.yml" "$ROOT/.github/dependabot.yml.example"; do
  [ -f "$f" ] || continue
  r="$("$PY" - "$f" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
blocks = re.split(r"(?m)^  - package-ecosystem:", s)[1:]
bad = [b.split("\n", 1)[0].strip() for b in blocks if not re.search(r"(?m)^    cooldown:\n      default-days: [1-9]", b)]
print(len(blocks), ",".join(bad))
PY
)"
  n="${r%% *}"; b="${r#* }"
  check "$(basename "$f"): all $n ecosystems set a cooldown" "$([ "$n" -gt 0 ] && [ -z "$b" ]; echo $?)" "no cooldown: $b"
done

A="$WF/workflow-audit.yml"
grep -q 'install-security-tool.sh zizmor' "$A" 2>/dev/null \
  && grep -q 'install-security-tool.sh actionlint' "$A" \
  && grep -qE '^\s*run: zizmor ' "$A" && grep -qE '^\s*run: actionlint' "$A"
check "workflow-audit.yml installs and runs zizmor + actionlint" "$?"

# cloudbuild.yaml is checked only when it builds a container image: the gate there
# is the `trivy image` scan, and a repo that deploys Cloud Functions or Cloud Run
# from source has no image to scan. cloudbuild.yaml is project-owned and kept on
# upgrade, so requiring the step everywhere failed every such repo (v7.0.4).
miss=""
for f in "$WF/semgrep.yml" "$WF/trivy-fs.yml"; do
  grep -q 'scripts/security-gate.py' "$f" || miss="$miss $(basename "$f")"
done
check "semgrep.yml and trivy-fs.yml decide via security-gate.py" "$([ -z "$miss" ]; echo $?)" "missing:$miss"
# Checks every root cloudbuild*.y*ml and cloudbuild/*.y*ml (issue #42): direct
# scanner downloads (with $WF/*.yml), scan-image via security-gate.py on every
# deployed image-building config, and no bare `python3 scripts/`.
check_cloudbuild_controls "$ROOT" "$WF"/*.yml

# scripts/apply-to-existing.sh is an AUTHORING tool: it ships in the template and
# nowhere else (its own $TEMPLATE_ONLY, and tests/verify-self-check.sh's
# TEMPLATE_ONLY). scripts/verify.sh, tests/cred-paths-test.sh and
# tests/setup-hub-order-test.sh all skip when it is absent. This assertion did
# not, and that was the second half of the gocorp1/trakswing-website#53 deadlock:
# with the script removed by hand, verify.sh skipped tests/apply-to-existing-test.sh
# exactly as designed and THIS test failed instead, on an upgraded repo where the
# file is correctly gone. Measured on an upgraded fixture, 2026-12-03:
#   with scripts/apply-to-existing.sh : [security-pipeline-test] 41 passed, 0 failed
#   without it                        : [security-pipeline-test] 40 passed, 1 failed
#     FAIL apply-to-existing.sh never lands the enforcement marker on an upgraded repo
#
# `grep >/dev/null`, never `grep -q`, after a pipe: under pipefail `grep -q` exits on
# the first match and the writer upstream can die of SIGPIPE (141), failing the
# check at random (PR #87's CI, 2026-12-22).
# sed, not python: on Windows the python3 launcher reads the shebang of a .sh
# argument and refuses to treat it as data.
if [ ! -f "$ROOT/scripts/apply-to-existing.sh" ]; then
  skip "apply-to-existing.sh never lands the enforcement marker on an upgraded repo" \
       "scripts/apply-to-existing.sh is an authoring tool, not shipped in this repo"
else
  sed -n '/^ARCHIVE_EXCLUDE="/,/"$/p' "$ROOT/scripts/apply-to-existing.sh" | tr -s ' "' '\n\n' \
    | grep -xF '.github/security-enforce.opt-in' >/dev/null
  check "apply-to-existing.sh never lands the enforcement marker on an upgraded repo" "$?"
fi

if git -C "$ROOT" remote get-url origin 2>/dev/null | grep -qE 'claude-template-v|/repo-template(\.git)?$'; then
  check "the template enforces its own scans (.github/security-enforce.opt-in)" \
    "$([ -f "$ROOT/.github/security-enforce.opt-in" ]; echo $?)"
fi

# ---- installer -----------------------------------------------------------------
mkdir -p "$T/pkg" "$T/dest" "$T/bin"
printf '#!/bin/sh\necho fake-trivy\n' > "$T/pkg/trivy"; chmod +x "$T/pkg/trivy"
tar -czf "$T/trivy.tgz" -C "$T/pkg" trivy
SUM="$(sha256sum "$T/trivy.tgz" | cut -d' ' -f1)"
cat > "$T/bin/curl" <<STUB
#!/usr/bin/env bash
# stub: copy the fixture to whatever -o names; never touch the network
while [ \$# -gt 0 ]; do [ "\$1" = "-o" ] && { cp "$T/trivy.tgz" "\$2"; exit 0; }; shift; done
exit 22
STUB
chmod +x "$T/bin/curl"
inst() {  # inst <env-file> — token-free, so a GH_TOKEN in the caller's shell cannot change the path
  rm -f "$T/dest/trivy"
  env -u GH_TOKEN -u GITHUB_TOKEN SECURITY_TOOLS_ENV="$1" CURL="$T/bin/curl" \
    bash "$ROOT/scripts/install-security-tool.sh" trivy "$T/dest" >"$T/inst.log" 2>&1
}
printf 'TRIVY_VERSION=9.9.9\nTRIVY_SHA256=%s\n' "$SUM" > "$T/good.env"
inst "$T/good.env"; rc=$?
check "installer: matching sha256 installs the binary" "$([ "$rc" = 0 ] && [ -x "$T/dest/trivy" ]; echo $?)" "$(cat "$T/inst.log")"
printf 'TRIVY_VERSION=9.9.9\nTRIVY_SHA256=%s\n' "$(printf '0%.0s' $(seq 64))" > "$T/bad.env"
inst "$T/bad.env"; rc=$?
check "installer: wrong sha256 refuses and installs nothing" \
  "$([ "$rc" != 0 ] && [ ! -e "$T/dest/trivy" ] && grep -q 'CHECKSUM MISMATCH' "$T/inst.log"; echo $?)" "$(cat "$T/inst.log")"
printf 'TRIVY_VERSION=9.9.9\n' > "$T/nohash.env"
inst "$T/nohash.env"; rc=$?
check "installer: a tool with no sha256 pin refuses" "$([ "$rc" != 0 ] && [ ! -e "$T/dest/trivy" ]; echo $?)" "$(cat "$T/inst.log")"

# The fallback (v7.2.2). The release asset 504'd for hours on 2026-11-08 while
# the asset existed, so a stub that refuses github.com and serves the API is the
# shape of the real outage. The fixture prints uploader.id BEFORE the asset's own
# id, and carries a decoy asset, because both are ways the extraction could pick
# the wrong number and still look like it worked.
cat > "$T/rel.json" <<'J'
{
  "tag_name": "v9.9.9",
  "assets": [
    { "url": "https://api.github.com/x", "name": "trivy_9.9.9_checksums.txt",
      "uploader": { "login": "bot", "id": 111 }, "id": 4241 },
    { "url": "https://api.github.com/y", "name": "trivy_9.9.9_Linux-64bit.tar.gz",
      "uploader": { "login": "bot", "id": 222 }, "id": 4242 }
  ]
}
J
# One stub network for every source (v7.2.5). Each host answers by mode:
#   STUB_RELEASE    github.com release URL        good | bad | fail
#   STUB_API_ANON   api.github.com, no token      good | bad | fail | empty
#   STUB_API_AUTH   api.github.com, with the token STUB_TOKEN (any other token: fail)
# good serves the fixture, bad serves a 200 that is not the tarball (the
# 2026-11-09 throttle page), fail is curl -f's exit 22 (a 504), empty is a release
# with no assets. STUB_RAE=1 makes the `--retry-all-errors --version` probe pass.
# Every call's argv goes to net.log, and a header read from stdin (-H @-) goes
# there as its own HDR line, so a test can tell argv from the header.
cat > "$T/bin/curl-net" <<'STUB'
#!/usr/bin/env bash
args=("$@"); hdr=""; out=""; url="${!#}"
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    -H) [ "${args[i+1]:-}" = "@-" ] && hdr="$(cat)" ;;
    -o) out="${args[i+1]:-}" ;;
  esac
done
echo "ARGV $*" >> "$STUB_T/net.log"
[ -n "$hdr" ] && echo "HDR $hdr" >> "$STUB_T/net.log"
if [ "$url" = "--version" ]; then
  case " $* " in *" --retry-all-errors "*) [ "${STUB_RAE:-0}" = 1 ] || exit 2 ;; esac
  exit 0
fi
case "$url" in
  https://github.com/*) mode="${STUB_RELEASE:-fail}" ;;
  https://api.github.com/*)
    if [ -z "$hdr" ]; then mode="${STUB_API_ANON:-fail}"
    elif [ "$hdr" = "Authorization: Bearer ${STUB_TOKEN:-}" ]; then mode="${STUB_API_AUTH:-fail}"
    else mode=fail; fi ;;
  *) mode=fail ;;
esac
case "$mode" in
  fail)  exit 22 ;;
  bad)   if [ -n "$out" ]; then printf '<html>throttled</html>\n' > "$out"; else printf '<html>throttled</html>\n'; fi; exit 0 ;;
  empty) case "$url" in */releases/tags/*) printf '{"tag_name":"v9.9.9","assets":[]}'; exit 0 ;; esac; exit 22 ;;
esac
case "$url" in
  */releases/tags/*)                         cat "$STUB_T/rel.json" ;;
  */releases/assets/4242|https://github.com/*) [ -n "$out" ] && cp "$STUB_T/trivy.tgz" "$out" ;;
  *)                                         exit 22 ;;
esac
STUB
chmod +x "$T/bin/curl-net"
netinst() {  # netinst <env-file> [VAR=value ...] — token-free unless a VAR names one
  local pins="$1"; shift
  rm -f "$T/dest/trivy" "$T/net.log"
  env -u GH_TOKEN -u GITHUB_TOKEN STUB_T="$T" SECURITY_TOOLS_ENV="$pins" CURL="$T/bin/curl-net" "$@" \
    bash "$ROOT/scripts/install-security-tool.sh" trivy "$T/dest" >"$T/inst.log" 2>&1
}
installed() { [ -x "$T/dest/trivy" ]; }
refused()   { [ ! -e "$T/dest/trivy" ]; }
logs()      { printf '%s\n--- net.log\n%s' "$(cat "$T/inst.log")" "$(cat "$T/net.log" 2>/dev/null)"; }

# No token: the release URL first, and nothing sends an Authorization header.
netinst "$T/good.env" STUB_RELEASE=good; rc=$?
check "installer: a no-token run resolves the pinned version from the release URL, sending no token" \
  "$([ "$rc" = 0 ] && installed && grep -q 'via the release download URL' "$T/inst.log" \
     && ! grep -q '^HDR' "$T/net.log"; echo $?)" "$(logs)"
# The 2026-11-08 shape: the release asset 504'd for hours while it existed.
netinst "$T/good.env" STUB_RELEASE=fail STUB_API_ANON=good; rc=$?
check "installer: no token, a release asset that will not serve falls back to the anonymous API" \
  "$([ "$rc" = 0 ] && installed && grep -q 'via the GitHub API (anonymous)' "$T/inst.log"; echo $?)" "$(logs)"
netinst "$T/bad.env" STUB_RELEASE=fail STUB_API_ANON=good; rc=$?
check "installer: the fallback is still checked against the pin, not trusted" \
  "$([ "$rc" != 0 ] && refused && grep -q 'CHECKSUM MISMATCH' "$T/inst.log"; echo $?)" "$(logs)"
netinst "$T/good.env" STUB_RELEASE=fail STUB_API_ANON=empty; rc=$?
check "installer: neither source serving refuses, and installs nothing" \
  "$([ "$rc" != 0 ] && refused && grep -q 'download failed' "$T/inst.log"; echo $?)" "$(logs)"
# The 2026-11-09 shape: gitleaks came back as a body that was not a tarball.
netinst "$T/good.env" STUB_RELEASE=bad STUB_API_ANON=good; rc=$?
check "installer: a 200 that is not the tarball moves on to the next source" \
  "$([ "$rc" = 0 ] && installed && grep -q 'CHECKSUM MISMATCH .*release download URL' "$T/inst.log" \
     && grep -q 'via the GitHub API (anonymous)' "$T/inst.log"; echo $?)" "$(logs)"

# Token present: the authenticated API first, with every anonymous host refusing
# (2026-11-09: "surge in anonymous users"). The token goes in on stdin, so it must
# never be in a logged argv, nor in the installer's own output.
TOK="tok-$$-secret"
netinst "$T/good.env" GH_TOKEN="$TOK" STUB_TOKEN="$TOK" STUB_API_AUTH=good; rc=$?
check "installer: a token-present run (GH_TOKEN) resolves the pinned version from the authenticated API" \
  "$([ "$rc" = 0 ] && installed && grep -q 'via the GitHub API (authenticated)' "$T/inst.log" \
     && ! grep -q '^ARGV .*https://github.com/' "$T/net.log"; echo $?)" "$(logs)"
check "installer: the token is sent as a header on stdin, never in argv or the log" \
  "$(grep -qxF "HDR Authorization: Bearer $TOK" "$T/net.log" \
     && ! grep '^ARGV' "$T/net.log" | grep -F "$TOK" >/dev/null && ! grep -qF "$TOK" "$T/inst.log"; echo $?)" "$(logs)"
netinst "$T/good.env" GITHUB_TOKEN="$TOK" STUB_TOKEN="$TOK" STUB_API_AUTH=good; rc=$?
check "installer: GITHUB_TOKEN is used when GH_TOKEN is not set" \
  "$([ "$rc" = 0 ] && installed && grep -q 'via the GitHub API (authenticated)' "$T/inst.log"; echo $?)" "$(logs)"
netinst "$T/good.env" GH_TOKEN="expired" STUB_TOKEN="$TOK" STUB_API_AUTH=good STUB_RELEASE=good; rc=$?
check "installer: a token the API refuses falls back to the anonymous release URL" \
  "$([ "$rc" = 0 ] && installed && grep -q 'via the release download URL' "$T/inst.log"; echo $?)" "$(logs)"
netinst "$T/bad.env" GH_TOKEN="$TOK" STUB_TOKEN="$TOK" STUB_API_AUTH=good STUB_RELEASE=good; rc=$?
check "installer: with a token, a checksum mismatch from every source still refuses" \
  "$([ "$rc" != 0 ] && refused && [ "$(grep -c 'CHECKSUM MISMATCH' "$T/inst.log")" = 2 ] \
     && grep -q 'no source served bytes matching the pin' "$T/inst.log"; echo $?)" "$(logs)"

# --retry-all-errors retries a 504 the way --retry alone may not; it is passed
# only when the probe says this curl knows it (curl 7.71+), so an older curl
# is not handed an option that would fail every download with exit 2.
netinst "$T/good.env" STUB_RELEASE=good STUB_RAE=1; a=$?
grep '^ARGV .*https://github.com/' "$T/net.log" | grep -- '--retry-all-errors' >/dev/null; b=$?
netinst "$T/good.env" STUB_RELEASE=good STUB_RAE=0; c=$?
grep '^ARGV .*https://github.com/' "$T/net.log" | grep -- '--retry-all-errors' >/dev/null; d=$?
check "installer: --retry-all-errors is passed when curl supports it, and only then" \
  "$([ "$a$b$c" = 000 ] && [ "$d" != 0 ]; echo $?)" "$(logs)"

# Verified tarball cache (GOCO_TOOL_CACHE_DIR): populates on verified download,
# hits offline after re-verifying sha256 against the pin, and evicts poisoned bytes.
CDIR="$T/tool-cache"
netinst "$T/good.env" GOCO_TOOL_CACHE_DIR="$CDIR" STUB_RELEASE=good; rc=$?
check "installer cache: verified download populates GOCO_TOOL_CACHE_DIR" \
  "$([ "$rc" = 0 ] && installed && [ -f "$CDIR/trivy_9.9.9_trivy_9.9.9_Linux-64bit.tar.gz" ]; echo $?)" "$(logs)"
netinst "$T/good.env" GOCO_TOOL_CACHE_DIR="$CDIR" STUB_RELEASE=fail STUB_API_ANON=fail; rc=$?
check "installer cache: cache hit verifies sha256 and installs offline without network" \
  "$([ "$rc" = 0 ] && installed && grep -q 'via the verified tool cache' "$T/inst.log" && [ ! -s "$T/net.log" ]; echo $?)" "$(logs)"
printf 'poisoned-cache-bytes\n' > "$CDIR/trivy_9.9.9_trivy_9.9.9_Linux-64bit.tar.gz"
netinst "$T/good.env" GOCO_TOOL_CACHE_DIR="$CDIR" STUB_RELEASE=fail STUB_API_ANON=fail; rc=$?
check "installer cache: corrupted cached tarball fails sha256 check, is evicted, and is never installed" \
  "$([ "$rc" != 0 ] && refused && [ ! -e "$CDIR/trivy_9.9.9_trivy_9.9.9_Linux-64bit.tar.gz" ] && grep -q 'CHECKSUM MISMATCH in cache' "$T/inst.log"; echo $?)" "$(logs)"

# ---- gate: semgrep -------------------------------------------------------------
G="$ROOT/scripts/security-gate.py"
R="$T/repo"; mkdir -p "$R/src" "$R/.github"
printf 'a = 1\neval(user_input)\n' > "$R/src/app.py"
cat > "$R/semgrep.json" <<'J'
{"results": [{"check_id": "python.lang.security.audit.eval-detected", "path": "src/app.py",
  "start": {"line": 2, "col": 1}, "end": {"line": 2, "col": 17},
  "extra": {"severity": "WARNING", "lines": "requires login"}}], "errors": []}
J
gate() { (cd "$R" && "$PY" "$G" "$@" >"$T/gate.out" 2>&1); }

gate semgrep --report semgrep.json --rc 0; rc=$?
check "gate: report-only passes a new finding but names it" \
  "$([ "$rc" = 0 ] && grep -q 'report-only' "$T/gate.out" && grep -q '| NEW |' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"
touch "$R/.github/security-enforce.opt-in"
gate semgrep --report semgrep.json --rc 0; rc=$?
check "gate: enforcing fails a new finding" "$([ "$rc" = 1 ]; echo $?)" "$(cat "$T/gate.out")"
gate semgrep --report semgrep.json --write-baseline .github/security-baseline.json; rc=$?
check "gate: --write-baseline refuses without a --reason" "$([ "$rc" != 0 ]; echo $?)"
gate semgrep --report semgrep.json --write-baseline .github/security-baseline.json --reason "test fixture" --today 2026-01-01
gate semgrep --report semgrep.json --rc 0 --today 2026-02-01; rc=$?
check "gate: enforcing passes a baselined finding" "$([ "$rc" = 0 ] && grep -q 'new \*\*0\*\*' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"
printf '# added above\na = 1\neval(user_input)\n' > "$R/src/app.py"
sed 's/"line": 2/"line": 3/g' "$R/semgrep.json" > "$R/shifted.json"
gate semgrep --report shifted.json --rc 0 --today 2026-02-01; rc=$?
check "gate: the baseline survives the finding moving down a line" "$([ "$rc" = 0 ]; echo $?)" "$(cat "$T/gate.out")"
gate semgrep --report shifted.json --rc 0 --today 2026-06-01; rc=$?
check "gate: an expired entry is reported OVERDUE and does not fail (expiry policy is the owner's call)" \
  "$([ "$rc" = 0 ] && grep -q 'OVERDUE' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"
printf '{"results": [], "errors": []}\n' > "$R/empty.json"
gate semgrep --report empty.json --rc 0 --today 2026-02-01; rc=$?
check "gate: a full scan names baseline entries that no longer match" \
  "$([ "$rc" = 0 ] && grep -q 'matches nothing' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"
gate semgrep --report empty.json --rc 0 --today 2026-02-01 --partial; rc=$?
check "gate: a PR-diff scan (--partial) does not call them fixed" \
  "$([ "$rc" = 0 ] && ! grep -q 'matches nothing' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"
gate semgrep --report missing.json --rc 0; rc=$?
check "gate: enforcing fails closed when the report was never written" "$([ "$rc" = 1 ]; echo $?)" "$(cat "$T/gate.out")"
gate semgrep --report empty.json --rc 2; rc=$?
check "gate: enforcing fails closed when the scanner exited with an error" "$([ "$rc" = 1 ]; echo $?)" "$(cat "$T/gate.out")"
rm -f "$R/.github/security-enforce.opt-in"
gate semgrep --report missing.json --rc 0; rc=$?
check "gate: report-only still raises ::error:: for a scan that did not run" \
  "$([ "$rc" = 0 ] && grep -q '::error::' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"

# ---- gate: trivy ---------------------------------------------------------------
cat > "$R/trivy.json" <<'J'
{"Results": [{"Target": "package-lock.json", "Vulnerabilities": [
   {"VulnerabilityID": "CVE-2026-0001", "PkgName": "lib", "InstalledVersion": "1.0", "FixedVersion": "1.1", "Severity": "HIGH"}]},
 {"Target": "Dockerfile", "Misconfigurations": [
   {"ID": "DS002", "Title": "root user", "Severity": "HIGH", "Status": "PASS"}]}]}
J
touch "$R/.github/security-enforce.opt-in"
gate trivy --report trivy.json --rc 0 --fail-on HIGH,CRITICAL; rc=$?
check "gate: trivy blocks a fixable HIGH when HIGH is in --fail-on" "$([ "$rc" = 1 ]; echo $?)" "$(cat "$T/gate.out")"
gate trivy --report trivy.json --rc 0 --fail-on CRITICAL; rc=$?
check "gate: trivy reports but does not block a HIGH under --fail-on CRITICAL (image scan)" \
  "$([ "$rc" = 0 ] && grep -q 'CVE-2026-0001' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"
check "gate: a PASSed misconfiguration is not a finding" "$(! grep -q 'DS002' "$T/gate.out"; echo $?)" "$(cat "$T/gate.out")"
gate trivy --report trivy.json --rc 1 --fail-on CRITICAL; rc=$?
check "gate: trivy failing (non-zero rc) fails closed" "$([ "$rc" = 1 ]; echo $?)" "$(cat "$T/gate.out")"

# ---- cloudbuild: per-service & cloudbuild/*.yaml coverage (issue #42) ----------
run_cb_fixture() {
  (
    PASS=0; FAIL=0
    check_cloudbuild_controls "$1"
    [ "$FAIL" = 0 ]
  ) >"$T/cb.out" 2>&1
}
CBF="$T/cb-unscanned"; mkdir -p "$CBF/cloudbuild"
printf 'steps:\n  - name: gcr.io/cloud-builders/docker\n    args: [push, gcr.io/p/svc:v1]\n' > "$CBF/cloudbuild-web.yaml"
run_cb_fixture "$CBF"; rc=$?
check "cloudbuild: unscanned per-service cloudbuild-web.yaml fails and names id:/waitFor: hint" \
  "$([ "$rc" != 0 ] && grep -q 'FAIL cloudbuild-web.yaml builds an image' "$T/cb.out" && grep -q 'id: fields' "$T/cb.out"; echo $?)" "$(cat "$T/cb.out")"

rm -f "$CBF/cloudbuild-web.yaml"
printf 'steps:\n  - name: gcr.io/cloud-builders/docker\n    args: [push, gcr.io/p/job:v1]\n' > "$CBF/cloudbuild/weekly-job.yaml"
run_cb_fixture "$CBF"; rc=$?
check "cloudbuild: unscanned cloudbuild/weekly-job.yaml fails" \
  "$([ "$rc" != 0 ] && grep -q 'FAIL cloudbuild/weekly-job.yaml builds an image' "$T/cb.out"; echo $?)" "$(cat "$T/cb.out")"

printf 'steps:\n  - name: gcr.io/cloud-builders/docker\n    args: [push, gcr.io/p/job:v1]\n  - name: gcr.io/google.com/cloudsdktool/cloud-sdk\n    args: [bash, -c, "python3 scripts/security-gate.py trivy --report r.json --rc 0"]\n' > "$CBF/cloudbuild/weekly-job.yaml"
printf 'steps:\n  - name: gcr.io/google.com/cloudsdktool/cloud-sdk\n    args:\n      - bash\n      - -c\n      - |\n        python3 scripts/run.py\n' > "$CBF/cloudbuild-helper.yaml"
run_cb_fixture "$CBF"; rc=$?
check "cloudbuild: bare 'python3 scripts/' in non-root config fails" \
  "$([ "$rc" != 0 ] && grep -q 'FAIL no Cloud Build step calls a bare python3 script' "$T/cb.out"; echo $?)" "$(cat "$T/cb.out")"

rm -f "$CBF/cloudbuild-helper.yaml"
printf 'steps:\n  - name: alpine\n    args: [sh, -c, "curl -sSL https://raw.githubusercontent.com/x/y/contrib/install.sh | sh"]\n' > "$CBF/cloudbuild/dl.yaml"
run_cb_fixture "$CBF"; rc=$?
check "cloudbuild: unverified scanner download in cloudbuild/*.yaml fails" \
  "$([ "$rc" != 0 ] && grep -q 'FAIL no workflow or Cloud Build step downloads a scanner' "$T/cb.out"; echo $?)" "$(cat "$T/cb.out")"
rm -f "$CBF/cloudbuild/dl.yaml"

printf '# build-check: not-deployed\nsteps:\n  - name: gcr.io/cloud-builders/docker\n    args: [push, gcr.io/p/cms:v1]\n' > "$CBF/cloudbuild-cms.yaml"
run_cb_fixture "$CBF"; rc=$?
check "cloudbuild: '# build-check: not-deployed' without a reason fails" \
  "$([ "$rc" != 0 ] && grep -q 'carries a reason' "$T/cb.out"; echo $?)" "$(cat "$T/cb.out")"

printf '# build-check: not-deployed — no trigger or service (checked 2026-12-16)\nsteps:\n  - name: gcr.io/cloud-builders/docker\n    args: [push, gcr.io/p/cms:v1]\n' > "$CBF/cloudbuild-cms.yaml"
printf 'steps:\n  - name: gcr.io/cloud-builders/docker\n    args: [push, gcr.io/p/old:v1]\n' > "$CBF/cloudbuild.yaml.pre-upgrade"
run_cb_fixture "$CBF"; rc=$?
check "cloudbuild: scanned cloudbuild/*.yaml + valid not-deployed marker + *.pre-upgrade ignored all pass" \
  "$([ "$rc" = 0 ] && grep -q 'skip cloudbuild-cms.yaml' "$T/cb.out"; echo $?)" "$(cat "$T/cb.out")"

echo "[security-pipeline-test] $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
