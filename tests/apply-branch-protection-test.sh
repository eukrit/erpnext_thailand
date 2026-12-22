#!/usr/bin/env bash
# ============================================================================
# apply-branch-protection-test.sh — a failed protection READ must never DELETE
# ============================================================================
# apply-branch-protection.sh PUTs the WHOLE protection object, so to keep a
# branch's required status checks it first reads them and writes them back.
# That read used to fail OPEN: a network error, 403, 5xx, rate limit, an error
# body, or a python that would not start all came back as "null" -- and
# `"required_status_checks": null` in the PUT deletes every required check on
# the branch. One transient error stripped a repo's CI merge gate, and the
# script still printed "[OK] Branch protection applied".
#
# The contract under test:
#   - the ONLY outcomes that may PUT null are REQUIRED_CHECKS=none and GitHub's
#     404 "Branch not protected";
#   - everything else that is not recognisably a protection object exits
#     non-zero BEFORE any PUT -- including 404 "Branch not found" / "Not Found",
#     which mean "wrong name or no access", not "unprotected";
#   - with no branch argument -- how both callers run it -- the branch is the
#     repo's default as GitHub reports it, so a master-default repo is read and
#     PUT at master, not at a "main" it does not have. A branch argument still
#     wins, and a failed repo lookup refuses before anything is read.
#
# Drives the real script with stubs first on PATH: gh, curl and gcloud, plus
# python3/python for the interpreter cases. Nothing reaches GitHub. The gh stub
# RECORDS the PUT's endpoint and body instead of sending them, and the
# assertions read those.
# The 404 bodies are the ones the API returned when measured on 2026-10-06.
#
# ABP_SCRIPT=<path> runs the suite against another copy. Point it at the pre-fix
# script to see the suite catch the bug it was written for.
#
# Exit: 0 all pass · 1 failures · 2 no working python (the script needs one)
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ABP_SCRIPT:-$ROOT/scripts/apply-branch-protection.sh}"
PASS=0; FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && printf '       %s\n' "$2" >&2; }

if [ ! -f "$SCRIPT" ]; then
  echo "[abp-test] $SCRIPT absent -- nothing to test" >&2
  exit 1
fi

# A python that RUNS, found the way the script finds one, and resolved to a path
# now -- before any stub directory goes in front of it.
REAL_PY=""
for c in python3 python; do
  if "$c" -c 'import json' >/dev/null 2>&1; then REAL_PY="$(command -v "$c")"; break; fi
done
if [ -z "$REAL_PY" ]; then
  echo "[abp-test] no working python3/python -- skipping (will run in CI)" >&2
  exit 2
fi

# ---- stubs ------------------------------------------------------------------
BIN="$TMP/bin"; mkdir -p "$BIN"

# gh: logs every call. The protection READ answers from STUB_READ_{OUT,ERR,RC};
# the repo lookup answers STUB_DEFAULT_BRANCH (default main), or with
# STUB_REPO_RC fails the way real gh does. The PUT's endpoint goes to
# $STUB_PUT_PATH and its body to $STUB_PUT, and nowhere else.
cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
if [ "$1" = auth ]; then
  # STUB_AUTH_OK=N: the first N auth checks pass and later ones fail -- the
  # mid-run drop that sends the script down its fallback read path.
  n=$(grep -c '^auth' "$STUB_LOG")
  [ "$n" -le "${STUB_AUTH_OK:-99}" ]; exit
fi
shift   # "api"
method=GET; jq=""; path=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X)      method="$2"; shift 2 ;;
    --jq)    jq="$2"; shift 2 ;;
    --input) shift 2 ;;
    *)       path="$1"; shift ;;
  esac
done
if [ "$method" = PUT ]; then printf '%s' "$path" > "$STUB_PUT_PATH"; cat > "$STUB_PUT"; echo '{}'; exit 0; fi
case "$path" in
  */protection)
    if [ -n "$jq" ]; then echo '{}'; exit 0; fi     # the post-PUT summary
    [ -n "${STUB_READ_OUT:-}" ] && printf '%s' "$STUB_READ_OUT"
    [ -n "${STUB_READ_ERR:-}" ] && printf '%s\n' "$STUB_READ_ERR" >&2
    exit "${STUB_READ_RC:-0}" ;;
  repos/*)
    if [ "${STUB_REPO_RC:-0}" -ne 0 ]; then
      # As real gh does on an HTTP error: --jq is skipped and the error body
      # goes to STDOUT, so a caller that ignores the exit code reads it as the
      # answer (measured 2026-10-10 with gh 2.96.0).
      printf '%s' '{"message":"Not Found","documentation_url":"https://docs.github.com/rest/repos/repos#get-a-repository","status":"404"}'
      echo "gh: Not Found (HTTP 404)" >&2
      exit "$STUB_REPO_RC"
    fi
    case "$jq" in
      .owner.type)     echo User ;;
      .default_branch) printf '%s\n' "${STUB_DEFAULT_BRANCH-main}" ;;
      '.full_name + " " + .default_branch')
                       printf '%s %s\n' "${STUB_FULL_NAME:-${path#repos/}}" "${STUB_DEFAULT_BRANCH-main}" ;;
      *)               echo "${path#repos/}" ;;    # .full_name, or a bare existence check
    esac
    exit 0 ;;
esac
echo "stub gh: unexpected call: $*" >&2
exit 97
STUB

# curl: behaves as real curl does for the flags these scripts use -- -o, -w, and
# -f (no body, exit 22 on an HTTP error) -- so a copy run through ABP_SCRIPT is
# judged on its own behaviour, not on the stub's.
cat > "$BIN/curl" <<'STUB'
#!/usr/bin/env bash
echo curl >> "$STUB_LOG"   # never the argv: it carries the token header
code="${STUB_CURL_CODE:-000}"; rc="${STUB_CURL_RC:-0}"; out=""; fmt=""; failmode=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) fmt="$2"; shift 2 ;;
    -H) shift 2 ;;
    --*) shift ;;
    -*f*) failmode=1; shift ;;
    *) shift ;;
  esac
done
if [ -n "$failmode" ] && [ "$code" -ge 400 ] 2>/dev/null; then
  rc=22
elif [ -n "$out" ]; then
  printf '%s' "${STUB_CURL_BODY:-}" > "$out"
else
  printf '%s' "${STUB_CURL_BODY:-}"
fi
case "$fmt" in
  '')               ;;
  '\n%{http_code}') printf '\n%s' "$code" ;;
  '%{http_code}')   printf '%s' "$code" ;;
  *) echo "stub curl: unhandled -w format: $fmt" >&2; exit 98 ;;
esac
exit "$rc"
STUB

# gcloud: never has the secret, so no real token can be fetched.
cat > "$BIN/gcloud" <<'STUB'
#!/usr/bin/env bash
echo gcloud >> "$STUB_LOG"
exit 1
STUB
chmod +x "$BIN/gh" "$BIN/curl" "$BIN/gcloud"

# A stand-in for the Windows Store alias: on PATH, exits 9009, runs nothing.
STORE_ALIAS='#!/usr/bin/env bash
echo "Python was not found; run without arguments to install from the Microsoft Store" >&2
exit 9009'
ALIAS3="$TMP/alias-python3"; mkdir -p "$ALIAS3"     # python3 is the alias, python works
printf '%s\n' "$STORE_ALIAS" > "$ALIAS3/python3"
printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$REAL_PY" > "$ALIAS3/python"
NOPY="$TMP/no-python"; mkdir -p "$NOPY"             # neither one runs
printf '%s\n' "$STORE_ALIAS" > "$NOPY/python3"
printf '%s\n' "$STORE_ALIAS" > "$NOPY/python"
chmod +x "$ALIAS3"/* "$NOPY"/*

# ---- harness ----------------------------------------------------------------
# run [VAR=value ...] [-- ARG ...] -- one run of the script with those stub
# settings, and ARGs as its arguments ("demo-owner/demo-repo main" unless given).
# Sets RC, OUT (stdout+stderr), PUT -- the "required_status_checks" value the PUT
# carried -- and PUT_PATH, the endpoint it went to; both are "<no PUT>" when none
# was sent. A PATH=... argument overrides the default.
run() {
  local envs=() args=(demo-owner/demo-repo main)
  while [ $# -gt 0 ]; do
    case "$1" in
      --) shift; args=("$@"); break ;;
      *)  envs+=("$1"); shift ;;
    esac
  done
  : > "$TMP/calls.log"; rm -f "$TMP/put.json" "$TMP/put.path"
  OUT="$(env PATH="$BIN:$PATH" STUB_LOG="$TMP/calls.log" STUB_PUT="$TMP/put.json" \
           STUB_PUT_PATH="$TMP/put.path" GH_TOKEN= REQUIRED_CHECKS= STRICT_CHECKS= \
           "${envs[@]}" bash "$SCRIPT" "${args[@]}" 2>&1)"
  RC=$?
  if [ -f "$TMP/put.json" ]; then
    PUT="$(sed -nE 's/^[[:space:]]*"required_status_checks":[[:space:]]*(.*),[[:space:]]*$/\1/p' "$TMP/put.json")"
    PUT_PATH="$(cat "$TMP/put.path")"
  else
    PUT="<no PUT>"; PUT_PATH="<no PUT>"
  fi
}
why() { printf 'rc=%s put=%s at=%s :: %s' "$RC" "$PUT" "$PUT_PATH" "$(printf '%s' "$OUT" | tail -n 3 | tr '\n' ' ')"; }
expect_put() {      # expect_put <name> <the required_status_checks the PUT must carry>
  if [ "$RC" -eq 0 ] && [ "$PUT" = "$2" ]; then ok "$1"; else bad "$1" "$(why)"; fi
}
expect_put_at() {   # expect_put_at <name> <the endpoint the PUT must have gone to>
  if [ "$RC" -eq 0 ] && [ "$PUT_PATH" = "$2" ]; then ok "$1"; else bad "$1" "$(why)"; fi
}
reads_were() {      # reads_were <name> [branch ...] -- the protection READs asked for exactly these
  local b want="" got
  for b in "${@:2}"; do want+="api repos/demo-owner/demo-repo/branches/$b/protection "; done
  got="$(grep -E '^api repos/.*/protection$' "$TMP/calls.log" | tr '\n' ' ')"
  if [ "$got" = "$want" ]; then ok "$1"; else bad "$1" "protection reads: ${got:-none}"; fi
}
expect_refusal() {  # expect_refusal <name> -- non-zero exit, and NO PUT was sent
  if [ "$RC" -ne 0 ] && [ "$PUT" = "<no PUT>" ]; then ok "$1"; else bad "$1" "$(why)"; fi
}
expect_out() {      # expect_out <name> <glob the output must match>
  case "$OUT" in $2) ok "$1" ;; *) bad "$1" "$(why)" ;; esac
}
called() { grep -qx "$1" "$TMP/calls.log"; }

U="https://api.github.com/repos/demo-owner/demo-repo/branches/main/protection"
WITH_CHECKS='{"url":"'$U'","required_status_checks":{"url":"'$U'/required_status_checks","strict":false,"contexts":["verify","build-check"],"checks":[{"context":"verify","app_id":15368},{"context":"build-check","app_id":15368}]},"enforce_admins":{"url":"'$U'/enforce_admins","enabled":false}}'
NO_CHECKS='{"url":"'$U'","enforce_admins":{"url":"'$U'/enforce_admins","enabled":false}}'
KEPT='{"strict": false, "contexts": ["verify", "build-check"]}'
DOC='"documentation_url":"https://docs.github.com/rest/branches/branch-protection#get-branch-protection"'
NOT_PROTECTED='{"message":"Branch not protected",'$DOC',"status":"404"}'
TOKEN=fake-token-for-test

# ---- cases ------------------------------------------------------------------
echo "[abp-test] a successful read is put back"
run STUB_READ_OUT="$WITH_CHECKS"
expect_put "protected with checks: the checks are preserved verbatim" "$KEPT"
run STUB_READ_OUT="$NO_CHECKS"
expect_put "protected without required checks: stays without" "null"
# Python decodes a piped stdin with the locale code page (cp1252 on Windows), so
# reading the reply as TEXT turned this name into mojibake -- and PUT a required
# check that never reports, blocking every merge. The expected value is computed,
# not typed: the name decoded as the UTF-8 GitHub sends, escaped by json.dumps.
THAI='ตรวจสอบ'
THAI_KEPT="$(printf '%s' "$THAI" | "$REAL_PY" -c 'import json, sys
print(json.dumps({"strict": False, "contexts": ["verify", sys.stdin.buffer.read().decode("utf-8")]}))')"
run STUB_READ_OUT="${WITH_CHECKS//build-check/$THAI}"
expect_put "a non-ASCII check name survives the round trip" "$THAI_KEPT"

echo "[abp-test] the one failed read that means 'nothing to preserve'"
run STUB_READ_RC=1 STUB_READ_OUT="$NOT_PROTECTED" STUB_READ_ERR="gh: Branch not protected (HTTP 404)"
expect_put "404 Branch not protected: proceeds, and the PUT carries null" "null"
expect_out "... and says none were configured" "*none configured*"

echo "[abp-test] THE BUG: every other failed read refuses, and no PUT is sent"
run STUB_READ_RC=1 STUB_READ_OUT='{"message":"Server Error"}' STUB_READ_ERR="gh: Server Error (HTTP 500)"
expect_refusal "HTTP 500"
expect_out "... the refusal shows what GitHub said" "*Server Error*"
expect_out "... names the remedy, and says nothing was changed" "*REQUIRED_CHECKS=none*NOT changed*"
run STUB_READ_RC=1 STUB_READ_OUT='<html><body><h1>502 Bad Gateway</h1></body></html>' STUB_READ_ERR="gh: HTTP 502"
expect_refusal "HTTP 502 with an HTML body"
run STUB_READ_RC=1 STUB_READ_OUT='{"message":"Resource not accessible by integration",'"$DOC"',"status":"403"}' \
    STUB_READ_ERR="gh: Resource not accessible by integration (HTTP 403)"
expect_refusal "HTTP 403"
run STUB_READ_RC=1 STUB_READ_OUT='{"message":"API rate limit exceeded for user ID 1.",'"$DOC"',"status":"403"}' \
    STUB_READ_ERR="gh: API rate limit exceeded for user ID 1. (HTTP 403)"
expect_refusal "rate limited"
run STUB_READ_RC=1 STUB_READ_ERR="error connecting to api.github.com"
expect_refusal "network error, nothing on stdout"
run STUB_READ_RC=1 STUB_READ_OUT='{"message":"Branch not found",'"$DOC"',"status":"404"}' \
    STUB_READ_ERR="gh: Branch not found (HTTP 404)"
expect_refusal "404 Branch not found is not 'unprotected'"
run STUB_READ_RC=1 STUB_READ_OUT='{"message":"Not Found",'"$DOC"',"status":"404"}' \
    STUB_READ_ERR="gh: Not Found (HTTP 404)"
expect_refusal "404 Not Found (no access) is not 'unprotected'"

echo "[abp-test] a read that exits 0 but is not a protection object refuses too"
run STUB_READ_OUT='<html>sign in to continue</html>'
expect_refusal "exit 0 with HTML"
run STUB_READ_OUT='{"message":"Server Error"}'
expect_refusal "exit 0 with an error body"
run STUB_READ_OUT='{}'
expect_refusal "exit 0 with an empty object"
run STUB_READ_OUT=''
expect_refusal "exit 0 with no output at all"

echo "[abp-test] REQUIRED_CHECKS is the only deliberate override"
run REQUIRED_CHECKS=none STUB_READ_OUT="$WITH_CHECKS"
expect_put "REQUIRED_CHECKS=none clears checks the branch has" "null"
expect_out "... and says it is clearing them" "*CLEARING*"
if called "api repos/demo-owner/demo-repo/branches/main/protection"; then
  bad "... without reading them first" "the protection was read"
else
  ok "... without reading them first"
fi
run REQUIRED_CHECKS="verify, build-check"
expect_put "REQUIRED_CHECKS=a,b sets exactly those" "$KEPT"
run REQUIRED_CHECKS=" , " STUB_READ_OUT="$WITH_CHECKS"
expect_refusal "a REQUIRED_CHECKS that names nothing does not clear them"

echo "[abp-test] the fallback read (gh auth drops mid-run) fails closed too"
run STUB_AUTH_OK=1 GH_TOKEN="$TOKEN" STUB_CURL_CODE=200 STUB_CURL_BODY="$WITH_CHECKS"
expect_put "curl 200: the checks are preserved" "$KEPT"
run STUB_AUTH_OK=1 GH_TOKEN="$TOKEN" STUB_CURL_CODE=404 STUB_CURL_BODY="$NOT_PROTECTED"
expect_put "curl 404 Branch not protected: null" "null"
run STUB_AUTH_OK=1 GH_TOKEN="$TOKEN" STUB_CURL_CODE=500 STUB_CURL_BODY='{"message":"Server Error"}'
expect_refusal "curl HTTP 500"
if called curl; then ok "... and it was curl that answered"; else bad "... and it was curl that answered" "curl was never called"; fi
run STUB_AUTH_OK=1 GH_TOKEN="$TOKEN" STUB_CURL_CODE=000 STUB_CURL_RC=7
expect_refusal "curl could not connect"
run STUB_AUTH_OK=1
expect_refusal "no gh, no GH_TOKEN, no secret: nothing to read with"
if called gcloud; then ok "... after asking Secret Manager"; else bad "... after asking Secret Manager" "gcloud was never called"; fi

echo "[abp-test] the interpreter"
run PATH="$ALIAS3:$BIN:$PATH" STUB_READ_OUT="$WITH_CHECKS"
expect_put "python3 is the Store alias but python works: still preserved" "$KEPT"
run PATH="$NOPY:$BIN:$PATH" STUB_READ_OUT="$WITH_CHECKS"
expect_refusal "no python that runs: refuses"

echo "[abp-test] which branch: the repo's default, unless one is given"
# Both callers pass only the slug. That used to mean "main" whatever the repo
# was, so a master-default repo was aimed at a branch it does not have.
MASTER_CHECKS="${WITH_CHECKS//"/branches/main/"/"/branches/master/"}"
run STUB_DEFAULT_BRANCH=master STUB_READ_OUT="$MASTER_CHECKS" -- demo-owner/demo-repo
expect_put "master-default repo, no branch given: the checks are preserved" "$KEPT"
reads_were "... read from master" master
expect_put_at "... and PUT to master" "repos/demo-owner/demo-repo/branches/master/protection"
expect_out "... and it says it chose the repo's default" "*branch: master (the repo's default)*"
run STUB_DEFAULT_BRANCH=master STUB_READ_OUT="$WITH_CHECKS" -- demo-owner/demo-repo main
reads_were "a branch given wins over the default: read from main" main
expect_put_at "... and PUT to main" "repos/demo-owner/demo-repo/branches/main/protection"
expect_out "... and it says the default differs" "*branch: main (given; the repo's default is master)*"

echo "[abp-test] a moved repo is protected under its current name"
# The moved-repo resolution and the default-branch read share ONE request, so
# both must survive: PUT to the canonical name, on its default branch.
run STUB_FULL_NAME=new-owner/demo-repo STUB_DEFAULT_BRANCH=master STUB_READ_OUT="$MASTER_CHECKS" -- demo-owner/demo-repo
expect_put_at "moved + master-default: PUT to the new name, on master" "repos/new-owner/demo-repo/branches/master/protection"
expect_out "... and it says the repo moved" "*has moved to new-owner/demo-repo*"

echo "[abp-test] the repo lookup is judged by its exit code"
# gh prints a failed request's error body on stdout, so a lookup that only checks
# for output takes {"message":"Not Found",...} for the branch name.
run STUB_REPO_RC=1 STUB_READ_OUT="$WITH_CHECKS" -- demo-owner/demo-repo
expect_refusal "repo not found: refuses, and no PUT is sent"
reads_were "... before reading any protection"
expect_out "... and shows what GitHub said" "*not found or no access*Not Found*"
run STUB_DEFAULT_BRANCH= STUB_READ_OUT="$WITH_CHECKS" -- demo-owner/demo-repo
expect_refusal "a lookup that names no default branch refuses too"

echo "[abp-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
