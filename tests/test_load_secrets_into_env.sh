#!/usr/bin/env bash
# test_load_secrets_into_env.sh — regression guard for scripts/load-secrets-into-env.sh
#
# Guards the three FAILURE-path defects fixed in v0.89.18. The success path was
# always right; every one of these was silent:
#
#   1. Native jq on Windows ends lines with CRLF, so the last TSV field arrived
#      as "true\r" and a missing REQUIRED secret was treated as optional.
#      Measured on NUC11 2026-09-24 adopting into areda-italy: stderr said
#      "optional secret ... skipping", stdout was empty, exit 0.
#   2. `exit $missing` always exited 0 — `missing=1` was set on the right-hand
#      side of `jq | while`, which bash runs in a subshell.
#   3. `.required // true` turned `"required": false` into "true", because jq's
#      `//` treats false like null — so an optional secret failed the load.
#
# HERMETIC: `gcloud` is a stub on PATH answering from a fixture map; `jq` is the
# real jq behind a wrapper that, when JQ_CRLF=1, rewrites its output to CRLF.
# That reproduces defect 1 on Linux CI, which has no Windows jq. No network.
#
# SCRIPT=<path> points it at another repo's copy (Rule 21 adoption check).
# Exit 0 = all scenarios pass. Exit 1 = a regression. Wired into scripts/verify.sh §11e.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="${SCRIPT:-$REPO_ROOT/scripts/load-secrets-into-env.sh}"

[ -f "$SCRIPT" ] || { echo "[load-secrets-test] FATAL: $SCRIPT not found" >&2; exit 1; }
REAL_JQ="$(command -v jq || true)"
# jq is the script's own hard dependency, so a missing jq is a failure, never a skip.
[ -n "$REAL_JQ" ] || { echo "[load-secrets-test] FATAL: jq not on PATH" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
STUB="$TMP/bin"; mkdir -p "$STUB"

# gcloud stub: ADC check succeeds; `secrets versions access` prints the value
# from $FIXTURE_DIR/<secret> (no trailing newline, like gcloud) or exits 1.
cat > "$STUB/gcloud" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "auth application-default") exit 0 ;;
  "secrets versions")
    for a in "$@"; do case "$a" in --secret=*) s="${a#--secret=}" ;; --project=*) p="${a#--project=}" ;; esac; done
    # A CR reaching --project means the manifest stream was not cleaned.
    case "$p" in *$'\r'*) echo "stub: CR in --project" >&2; exit 3 ;; esac
    [ -f "$FIXTURE_DIR/$s" ] || exit 1
    cat "$FIXTURE_DIR/$s"; exit 0 ;;
esac
exit 2
EOF
cat > "$STUB/jq" <<EOF
#!/usr/bin/env bash
if [ "\${JQ_CRLF:-0}" = "1" ]; then
  out=\$("$REAL_JQ" "\$@"); rc=\$?
  [ -n "\$out" ] && printf '%s\n' "\$out" | sed 's/\$/\r/'
  exit \$rc
fi
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$STUB/gcloud" "$STUB/jq"

FIX="$TMP/fixtures"; mkdir -p "$FIX"
printf 'alpha-value' > "$FIX/sm-alpha"
printf "it's quoted" > "$FIX/sm-quote"

FAILS=0; CHECKS=0
pass() { CHECKS=$((CHECKS + 1)); echo "  ok   $1"; }
bad()  { CHECKS=$((CHECKS + 1)); FAILS=$((FAILS + 1)); echo "  FAIL $1" >&2; }

# run <manifest-json> <crlf 0|1>  -> sets OUT, ERR, RC
run() {
  printf '%s' "$1" > "$TMP/m.json"
  OUT=$(PATH="$STUB:$PATH" FIXTURE_DIR="$FIX" JQ_CRLF="$2" bash "$SCRIPT" "$TMP/m.json" 2>"$TMP/err"); RC=$?
  ERR=$(cat "$TMP/err")
}

for crlf in 0 1; do
  tag="lf"; [ "$crlf" = 1 ] && tag="crlf"

  echo "[load-secrets-test] ($tag) A. all secrets present — exports, exit 0"
  run '{"gcp_project":"p","secrets":[{"sm_name":"sm-alpha","env_var":"ALPHA"},{"sm_name":"sm-quote","env_var":"QUOTE"}]}' "$crlf"
  if [ "$RC" = 0 ] && ( eval "$OUT"; [ "$ALPHA" = "alpha-value" ] && [ "$QUOTE" = "it's quoted" ] ); then
    pass "($tag) values round-trip through eval, exit 0"
  else
    bad "($tag) expected exit 0 and both values; rc=$RC out=[$OUT] err=[$ERR]"
  fi

  echo "[load-secrets-test] ($tag) B. required secret missing — WARN, empty export, exit 1"
  run '{"gcp_project":"p","secrets":[{"sm_name":"sm-alpha","env_var":"ALPHA"},{"sm_name":"sm-absent","env_var":"GONE","required":true}]}' "$crlf"
  if [ "$RC" = 1 ] && grep -q "WARN: failed to fetch required secret 'sm-absent'" <<<"$ERR" \
     && grep -qx "export GONE=" <<<"$OUT" && grep -q "export ALPHA='alpha-value'" <<<"$OUT"; then
    pass "($tag) missing required secret fails closed"
  else
    bad "($tag) missing required secret did not fail closed; rc=$RC out=[$OUT] err=[$ERR]"
  fi

  echo "[load-secrets-test] ($tag) C. required omitted — defaults to required"
  run '{"gcp_project":"p","secrets":[{"sm_name":"sm-absent","env_var":"GONE"}]}' "$crlf"
  if [ "$RC" = 1 ] && grep -qx "export GONE=" <<<"$OUT"; then
    pass "($tag) omitted 'required' is treated as required"
  else
    bad "($tag) omitted 'required' not treated as required; rc=$RC out=[$OUT] err=[$ERR]"
  fi

  echo "[load-secrets-test] ($tag) D. required:false missing — skipped, exit 0"
  run '{"gcp_project":"p","secrets":[{"sm_name":"sm-alpha","env_var":"ALPHA"},{"sm_name":"sm-absent","env_var":"OPT","required":false}]}' "$crlf"
  if [ "$RC" = 0 ] && grep -q "optional secret 'sm-absent' unavailable" <<<"$ERR" && ! grep -q "OPT" <<<"$OUT"; then
    pass "($tag) explicit optional secret is skipped without failing"
  else
    bad "($tag) explicit optional secret mishandled; rc=$RC out=[$OUT] err=[$ERR]"
  fi
done

echo "[load-secrets-test] E. manifest without .secrets[] — setup error, never exit 0"
run '{"gcp_project":"p"}' 0
if [ "$RC" = 2 ] && [ -z "$OUT" ]; then
  pass "unreadable .secrets is exit 2"
else
  bad "unreadable .secrets returned rc=$RC out=[$OUT] err=[$ERR]"
fi

echo "[load-secrets-test] F. empty .secrets[] — nothing to do, exit 0"
run '{"gcp_project":"p","secrets":[]}' 1
if [ "$RC" = 0 ] && [ -z "$OUT" ]; then
  pass "empty manifest is a clean no-op"
else
  bad "empty manifest returned rc=$RC out=[$OUT] err=[$ERR]"
fi

echo
if [ "$FAILS" -eq 0 ]; then
  echo "[load-secrets-test] $CHECKS checks passed"
  exit 0
fi
echo "[load-secrets-test] $FAILS of $CHECKS checks failed" >&2
exit 1
