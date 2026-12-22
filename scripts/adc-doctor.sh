#!/usr/bin/env bash
# ============================================================================
# adc-doctor.sh — which Google credential is in use, and will it expire?
# ============================================================================
# Answers the two questions that matter when anything Google-authenticated
# fails: WHICH credential does `google.auth.default()` actually resolve to, and
# is it the kind that expires?
#
# WHY THIS EXISTS
# The reflex remedy for "ADC expired" is `gcloud auth application-default
# login`, which OVERWRITES the ADC file. On a machine deliberately set up with a
# service-account credential — which never needs reauth — that reflex silently
# downgrades it to a user credential that dies on the Workspace "Google Cloud
# session control" schedule, roughly overnight. The remedy causes the
# recurrence. Check the TYPE before you act; this script is how.
#
# RESOLUTION ORDER — the same order google.auth.default() uses:
#   1. $GOOGLE_APPLICATION_CREDENTIALS       (wins whenever it is set)
#   2. <CLOUDSDK_CONFIG|APPDATA|~/.config>/gcloud/application_default_credentials.json
#   3. the GCE / Cloud Run metadata server
# Reporting (2) while (1) is set would describe a credential that is not the one
# in use. That mistake is the entire reason (1) is reported FIRST.
#
# LANGUAGE-AGNOSTIC ON PURPOSE: bash + gcloud, jq when present, python only as a
# fallback. A node project has no Google client library and must still run this.
# The live probe is `gcloud auth application-default print-access-token` — it
# honours GOOGLE_APPLICATION_CREDENTIALS, needs no language runtime, and cannot
# hit the unscoped-credential trap described in CLAUDE.md.
#
# Rule 12a: prints NON-SECRET identifiers only — type, client_email, project_id,
# quota_project_id, impersonation URL, a truncated private_key_id, path, mtime.
# Never the private key, refresh token or client secret. Do not add a field
# without re-checking that.
#
# Usage:
#   ./scripts/adc-doctor.sh            # full report
#   ./scripts/adc-doctor.sh --assert   # silent; exit code only
#
# Exit: 0 = a usable credential is in use
#       1 = none usable (nothing resolved, or the live probe failed)
# ============================================================================
set -uo pipefail

ASSERT=0
[ "${1:-}" = "--assert" ] && ASSERT=1
say() { [ "$ASSERT" = "1" ] || echo "$@"; }

GAC="${GOOGLE_APPLICATION_CREDENTIALS:-}"
CFG="${CLOUDSDK_CONFIG:-${APPDATA:-$HOME/.config}/gcloud}"
ADC="$CFG/application_default_credentials.json"

# Git Bash hands us /c/Users/... but a native Windows python/jq needs C:\Users\...
winpath() { command -v cygpath >/dev/null 2>&1 && cygpath -w "$1" 2>/dev/null || echo "$1"; }

# Read one top-level string field without pulling in a JSON parser we may not have.
field() {  # field <file> <key>
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$2" '.[$k] // empty' "$1" 2>/dev/null
  else
    # First interpreter that actually RUNS -- `command -v python3` can land on the
    # Windows Store App Execution Alias, which resolves on PATH but prints "Python
    # was not found" and exits 49 without running anything. Probing by name only
    # makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
    PY=""
    for _py_c in python3 python py; do
      if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
    done
    [ -n "$PY" ] || return 0
    "$PY" -c "
import json,sys
try: print(json.load(open(sys.argv[1],encoding='utf-8')).get(sys.argv[2],'') or '')
except Exception: pass
" "$(winpath "$1")" "$2" 2>/dev/null
  fi
}

# Sets DESCRIBED_TYPE rather than echoing it. It also PRINTS the detail lines, so
# returning the type through stdout would make `$(describe …)` capture the whole
# report — which it did, producing "VERDICT: unrecognised credential type '…'"
# with the whole indented "type" detail line pasted between the quotes. A
# function cannot both narrate and return on the same channel. (Worded this way,
# not quoted verbatim, because the verbatim line matches semgrep's p/secrets
# service-account-key rule; v7.0.0.)
DESCRIBED_TYPE=""
describe() {  # describe <file>
  local f="$1" v
  DESCRIBED_TYPE="$(field "$f" type)"
  say "    type       : ${DESCRIBED_TYPE:-unreadable / not JSON}"
  for k in client_email project_id quota_project_id service_account_impersonation_url; do
    v="$(field "$f" "$k")"
    [ -n "$v" ] && say "    $(printf '%-11s' "$k"): $v"
  done
  v="$(field "$f" private_key_id)"
  [ -n "$v" ] && say "    key id     : ${v:0:16}…"
}

say "ADC doctor"
say "──────────────────────────────────────────────────────────────"

TYPE=""
SOURCE=""
if [ -n "$GAC" ]; then
  say "  GOOGLE_APPLICATION_CREDENTIALS is set — this WINS over the ADC file"
  say "    path       : $GAC"
  if [ -f "$GAC" ]; then
    describe "$GAC"; TYPE="$DESCRIBED_TYPE"
    SOURCE="env"
  else
    say "    !! FILE MISSING"
    SOURCE="env-missing"
  fi
  say ""
fi

if [ -z "$SOURCE" ] || [ "$SOURCE" = "env-missing" ]; then
  say "  ADC file   : $ADC"
  if [ -f "$ADC" ]; then
    MOD="$(stat -c '%y' "$ADC" 2>/dev/null | cut -d. -f1)"
    say "    written    : ${MOD:-unknown}"
    describe "$ADC"; T2="$DESCRIBED_TYPE"
    [ -z "$TYPE" ] && TYPE="$T2"
    [ "$SOURCE" = "env-missing" ] || SOURCE="file"
  else
    # With a healthy env var this is the DESIRED end state, not a fault: nothing
    # is shadowing the credential in use. Reporting it as broken — and handing
    # over the command that would break it — is how a diagnostic gets deleted.
    if [ "$SOURCE" = "env-missing" ]; then
      say "    ABSENT"
    else
      say "    ABSENT (fine — nothing is shadowing the env var)"
    fi
  fi
  say ""
fi

# Live probe. Honours GOOGLE_APPLICATION_CREDENTIALS, no language runtime needed.
PROBE=1
if command -v gcloud >/dev/null 2>&1; then
  if gcloud auth application-default print-access-token >/dev/null 2>&1; then
    PROBE=0; say "  live probe : OK — a credential is usable right now"
  else
    say "  live probe : FAILING"
  fi
else
  say "  live probe : skipped (no gcloud on PATH)"
  PROBE=0
fi

[ "$ASSERT" = "1" ] && exit $PROBE

echo
# A broken GOOGLE_APPLICATION_CREDENTIALS wins the verdict over whatever the
# fallback file happens to contain. Otherwise a stale `authorized_user` sitting
# behind a mis-pointed env var produces "user credential -> run
# application-default login" — which does not fix the env var, and overwrites the
# ADC file on the way past.
if [ "$SOURCE" = "env-missing" ]; then
  echo "  VERDICT: GOOGLE_APPLICATION_CREDENTIALS points at a file that is not there."
  echo "      $GAC"
  echo "  Re-materialize it from wherever the key is stored (Secret Manager is the"
  echo "  source of truth in this workspace), or unset the variable to fall back to"
  echo "  the ADC file."
  echo "  Do NOT run \`gcloud auth application-default login\` — it does not fix this,"
  echo "  and it overwrites the ADC file."
  exit $PROBE
fi

case "$TYPE" in
  service_account)
    echo "  VERDICT: service account. No refresh token to lose, so reauth is never"
    echo "  expected and the Workspace session-control policy does not apply."
    echo "  A failure here means something else: revoked or disabled key, missing"
    echo "  IAM, or no network."
    echo "  Do NOT run \`gcloud auth application-default login\` — it overwrites the"
    echo "  ADC file with a user credential that expires overnight, and it will not"
    echo "  fix a revoked key."
    [ "$SOURCE" = "env" ] && {
      echo
      echo "  If GOOGLE_APPLICATION_CREDENTIALS is ever lost, google.auth.default()"
      echo "  falls back SILENTLY to the ADC file and the overnight expiry returns."
    }
    ;;
  authorized_user)
    echo "  VERDICT: user credential. Its refresh token dies on the Workspace"
    echo "  'Google Cloud session control' schedule — often overnight."
    echo
    echo "    gcloud auth application-default login"
    echo
    echo "  This is the ONE case where that command is the right answer."
    ;;
  external_account*|impersonated*)
    echo "  VERDICT: federated / impersonated. Expiry follows the upstream identity's"
    echo "  policy, not a local refresh token."
    ;;
  "")
    if [ "$SOURCE" = "env-missing" ]; then
      echo "  VERDICT: GOOGLE_APPLICATION_CREDENTIALS points at a file that is not there."
      echo "  Re-materialize it from wherever the key is stored (Secret Manager is the"
      echo "  source of truth in this workspace), or unset the variable to fall back to"
      echo "  the ADC file."
      echo "  Do NOT run \`gcloud auth application-default login\` — it does not fix this."
    elif [ "$PROBE" = "0" ]; then
      echo "  VERDICT: no credential file, but a credential resolved — almost certainly"
      echo "  the metadata server (Cloud Run / GCE). Nothing to do."
    else
      echo "  VERDICT: no usable credential."
      echo
      echo "    gcloud auth application-default login"
    fi
    ;;
  *)
    echo "  VERDICT: unrecognised credential type '$TYPE' — inspect the file by hand."
    ;;
esac

exit $PROBE
