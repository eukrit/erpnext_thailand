#!/usr/bin/env bash
# ============================================================================
# list-deployed-dockerfiles-test.sh — behaviour tests for
# scripts/list-deployed-dockerfiles.sh
# ============================================================================
# Builds throwaway repo layouts in a temp dir. No docker, no network, nothing
# outside the temp dir is touched — the discovery is a pure function of the
# files on disk, which is exactly why it was split out of the workflow.
#
# The cases that matter most are the ones that must find NOTHING. This step
# gates `docker build` in build-check.yml, a REQUIRED status check, so a false
# positive turns an unrelated PR red and sends someone to "fix" a Dockerfile
# their repo never builds. A parked `Dockerfile.pre-upgrade` is the sharpest
# example: every template upgrade creates one.
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$SCRIPT_DIR/scripts/list-deployed-dockerfiles.sh"
[ -x "$SRC" ] || { echo "[ldd-test] missing or non-executable $SRC" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { echo "  ok   $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL $1" >&2; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# expect <case-name> <expected-newline-separated-or-empty> -- builds nothing,
# just runs the script in $CASE and compares stdout exactly.
expect() {
  local name="$1" want="$2" got
  got="$(cd "$CASE" && bash "$SRC" 2>/dev/null)"
  if [ "$got" = "$want" ]; then
    ok "$name"
  else
    bad "$name — wanted [${want//$'\n'/,}] got [${got//$'\n'/,}]"
  fi
}

new_case() {
  CASE="$TMP/$1"
  mkdir -p "$CASE"
  cd "$CASE" || exit 1
}

echo "[ldd-test] finds what a cloudbuild config names"

# --- the survey shape: two job images, each with its own cloudbuild config ---
new_case survey
: >Dockerfile
: >Dockerfile.scan-engine
: >Dockerfile.trueline
cat >cloudbuild.yaml <<'EOF'
steps:
  - name: gcr.io/cloud-builders/docker
    args: ['build', '-t', 'x', '.']
EOF
cat >cloudbuild.scan-engine.yaml <<'EOF'
steps:
  - name: gcr.io/cloud-builders/docker
    args: ['build', '-f', 'Dockerfile.scan-engine', '-t', 'x', '.']
EOF
cat >cloudbuild.trueline.yaml <<'EOF'
steps:
  - name: gcr.io/cloud-builders/docker
    args: ['build', '-f', 'Dockerfile.trueline', '-t', 'x', '.']
EOF
expect "both named job images" "Dockerfile.scan-engine
Dockerfile.trueline"

# --- configs under cloudbuild/ (go-access-gateway, workspace-bootstrap shape) ---
new_case nested
: >Dockerfile.fleet-wave
mkdir -p cloudbuild
cat >cloudbuild/fleet-wave.yaml <<'EOF'
steps:
  - name: gcr.io/cloud-builders/docker
    args: ['build', '--file=Dockerfile.fleet-wave', '.']
EOF
expect "cloudbuild/ subdirectory, --file= form" "Dockerfile.fleet-wave"

echo "[ldd-test] finds nothing when it should find nothing"

# --- THE REGRESSION THAT MATTERS: a file parked by a template upgrade ---
new_case parked
: >Dockerfile
: >Dockerfile.pre-upgrade
cat >cloudbuild.yaml <<'EOF'
steps:
  - name: gcr.io/cloud-builders/docker
    args: ['build', '-t', 'x', '.']
EOF
expect "a parked Dockerfile.pre-upgrade is never built" ""

# A parked file whose name a config DOES contain as a prefix must still be out.
new_case parked_named
: >Dockerfile.scan-engine
: >Dockerfile.scan-engine.pre-upgrade
cat >cloudbuild.scan-engine.yaml <<'EOF'
steps:
  - args: ['build', '-f', 'Dockerfile.scan-engine', '.']
EOF
expect "the live file is built, its parked copy is not" "Dockerfile.scan-engine"

# --- a template leftover the repo never deploys ---
new_case leftover
: >Dockerfile
: >Dockerfile.python
cat >cloudbuild.yaml <<'EOF'
steps:
  - args: ['build', '-t', 'x', '.']
EOF
expect "Dockerfile.python is owned by its own step, not this one" ""

new_case unreferenced
: >Dockerfile
: >Dockerfile.experiment
cat >cloudbuild.yaml <<'EOF'
steps:
  - args: ['build', '-t', 'x', '.']
EOF
expect "a sibling no config names is not built" ""

# --- a config naming a file that does not exist (stale config) ---
new_case missing
cat >cloudbuild.ghost.yaml <<'EOF'
steps:
  - args: ['build', '-f', 'Dockerfile.ghost', '.']
EOF
expect "a config naming an absent file reports nothing, not an error" ""

# --- no configs at all (node repo, static site) ---
new_case noconfig
: >Dockerfile.scan-engine
expect "no cloudbuild config at all" ""

# --- empty repo ---
new_case empty
expect "empty repo" ""

echo "[ldd-test] the not-deployed marker (v7.6.3)"

# run_case <case> -> sets GOT (stdout), ERR (stderr), RC
run_case() {
  local e="$TMP/stderr.$1"
  GOT="$(cd "$CASE" && bash "$SRC" 2>"$e")"; RC=$?
  ERR="$(cat "$e")"
}

# --- the Trak shape: a CMS config nothing deploys, marked, with its reason ---
new_case marked
: >Dockerfile.cms
cat >cloudbuild-cms.yaml <<'EOF'
# build-check: not-deployed — no deploy-x-cms trigger, no x-cms Cloud Run service, apps/cms has no app/ (2026-11-25)
steps:
  - args: ['build', '-f', 'Dockerfile.cms', '.']
EOF
run_case marked
[ "$RC" -eq 0 ] && [ -z "$GOT" ] && ok "a marked config is skipped (rc=0, nothing built)" \
  || bad "marked config: wanted rc=0 and nothing, got rc=$RC [$GOT]"
case "$ERR" in
  *"SKIPPED cloudbuild-cms.yaml (not deployed): no deploy-x-cms trigger"*) ok "the skip and its reason are reported" ;;
  *) bad "skip not reported on stderr: [$ERR]" ;;
esac

# --- an unmarked config beside a marked one is still built ---
new_case mixed
: >Dockerfile.cms
: >Dockerfile.web
cat >cloudbuild-cms.yaml <<'EOF'
# build-check: not-deployed: CMS has no trigger (2026-11-25)
steps:
  - args: ['build', '-f', 'Dockerfile.cms', '.']
EOF
cat >cloudbuild-web.yaml <<'EOF'
steps:
  - args: ['build', '-f', 'Dockerfile.web', '.']
EOF
expect "an unmarked config is still built beside a marked one" "Dockerfile.web"

# --- a Dockerfile an UNMARKED config also names is still built ---
new_case shared
: >Dockerfile.cms
cat >cloudbuild-cms.yaml <<'EOF'
# build-check: not-deployed - dormant copy (2026-11-25)
steps:
  - args: ['build', '-f', 'Dockerfile.cms', '.']
EOF
cat >cloudbuild.yaml <<'EOF'
steps:
  - args: ['build', '-f', 'Dockerfile.cms', '.']
EOF
expect "a Dockerfile named by an unmarked config is built even if a marked one names it too" "Dockerfile.cms"

# --- a marker with no reason fails, it does not skip ---
for variant in "# build-check: not-deployed" "# build-check: not-deployed —" "  #build-check:not-deployed :  " "# build-check: not-deployed -"; do
  new_case noreason
  : >Dockerfile.cms
  printf '%s\nsteps:\n  - args: [build, -f, Dockerfile.cms, .]\n' "$variant" >cloudbuild-cms.yaml
  run_case noreason
  if [ "$RC" -ne 0 ] && [ -z "$GOT" ] && [[ "$ERR" == *"ERROR cloudbuild-cms.yaml"*"needs a reason"* ]]; then
    ok "marker with no reason fails: '$variant'"
  else
    bad "marker with no reason '$variant': wanted rc!=0 + ERROR, got rc=$RC [$GOT] [$ERR]"
  fi
  rm -rf "$CASE"
done

# --- the marker must be a comment line; prose elsewhere does not skip ---
new_case notcomment
: >Dockerfile.cms
cat >cloudbuild-cms.yaml <<'EOF'
steps:
  - args: ['build', '-f', 'Dockerfile.cms', '.', '--label', 'build-check: not-deployed — nope']
EOF
expect "the marker outside a comment line is ignored" "Dockerfile.cms"

# --- a longer word is not the marker ---
new_case otherword
: >Dockerfile.cms
cat >cloudbuild-cms.yaml <<'EOF'
# build-check: not-deployed-yet — wording that is not the marker
steps:
  - args: ['build', '-f', 'Dockerfile.cms', '.']
EOF
expect "'not-deployed-yet' is not the marker" "Dockerfile.cms"

echo "[ldd-test] exits 0 when there is nothing to build, so 'nothing to build' is not a failure"
new_case rc
: >Dockerfile
(cd "$CASE" && bash "$SRC" >/dev/null 2>&1)
rc=$?
[ "$rc" -eq 0 ] && ok "exit 0 with nothing to report" || bad "expected rc=0, got $rc"

cd "$SCRIPT_DIR" || exit 1
echo "[ldd-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
