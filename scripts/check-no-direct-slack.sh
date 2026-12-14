#!/usr/bin/env bash
# check-no-direct-slack.sh -- no tracked source talks to Slack directly.
#
# Owner decision 2026-11-21 (workspace Rule 16): every repo and Cloud Run service goes
# through slack-gateway (/notify, /notify/file, /notify/update, /slack/read, /slack/write)
# and never calls the Slack API or holds the bot token itself.
#
# Scans tracked *.py *.js *.mjs *.cjs *.ts *.tsx *.sh *.go for the patterns in PATTERN
# below. Not scanned: docs/**, tests/**, node_modules, and the vendored gateway clients
# **/slack_gateway.py and **/slack-gateway.mjs (they call slack-gateway, not Slack).
#
# Mode:
#   .github/slack-guard-enforce.opt-in present -> a finding FAILS (exit 1)
#   absent                                     -> a finding is reported only (exit 3)
# New scaffolds ship the marker. apply-to-existing.sh never lands it: a repo turns
# enforcement on itself, in its own PR, once its migration to slack-gateway is done.
#
# Escape hatch: .github/slack-direct-allowlist.txt, one entry per line:
#   <path or glob>  # <reason> exp:YYYY-MM-DD
# A glob's * also matches /, so `src/*` covers the whole tree under src/. An entry with
# no reason, no exp: or a past exp: FAILS in either mode, and stops covering its files.
# The one service that legitimately holds the token is slack-gateway itself; its repo
# carries an entry such as:
#   src/*  # slack-gateway is the Slack front door and holds the bot token exp:2027-11-21
#
#   scripts/check-no-direct-slack.sh
#   SLACK_GUARD_TODAY=YYYY-MM-DD    # override today's date (tests)
set -euo pipefail

MARKER=.github/slack-guard-enforce.opt-in
ALLOW=.github/slack-direct-allowlist.txt
TODAY="${SLACK_GUARD_TODAY:-$(date +%F)}"
PATTERN='slack_sdk|from slack_bolt|@slack/web-api|@slack/bolt|https://slack\.com/api/|hooks\.slack\.com/services|SLACK_BOT_TOKEN|xoxb-|/send_slack|slack\.goco\.bz/send'
POINTER="use slack-gateway instead (/notify, /notify/file, /notify/update, /slack/read, /slack/write): see eukrit/slack-gateway clients/README.md"

errors=0
globs=()
if [ -f "$ALLOW" ]; then
  n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n+1)); line="${line%$'\r'}"
    case "$line" in ''|'#'*) continue ;; esac
    path="$(echo "${line%%#*}" | xargs)"
    note="${line#*#}"; [ "$note" = "$line" ] && note=""
    exp="$(echo "$note" | grep -oE 'exp:[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -1 | cut -c5-)" || true
    reason="$(echo "$note" | sed -E 's/exp:[0-9-]+//' | xargs)"
    if [ -z "$path" ] || [ -z "$reason" ] || [ -z "$exp" ]; then
      echo "::error file=$ALLOW,line=$n::allowlist entry needs '<path>  # <reason> exp:YYYY-MM-DD'"; errors=1
    elif [[ "$exp" < "$TODAY" ]]; then
      echo "::error file=$ALLOW,line=$n::allowlist entry for $path expired on $exp -- migrate it or renew it with a reason"; errors=1
    else
      globs+=("$path")
    fi
  done < "$ALLOW"
fi

allowed() { local g; for g in ${globs[@]+"${globs[@]}"}; do [[ "$1" == $g ]] && return 0; done; return 1; }

if [ -f "$MARKER" ]; then level=error; else level=warning; fi
hits=0
while IFS= read -r hit; do
  file="${hit%%:*}"; rest="${hit#*:}"; lineno="${rest%%:*}"
  allowed "$file" && continue
  what="$(echo "${rest#*:}" | grep -oE "$PATTERN" | head -1)"
  echo "::$level file=$file,line=$lineno::direct Slack API use ($what) -- $POINTER"
  hits=$((hits+1))
done < <(git grep -n -I -E "$PATTERN" -- '*.py' '*.js' '*.mjs' '*.cjs' '*.ts' '*.tsx' '*.sh' '*.go' \
           ':(exclude,glob)docs/**' ':(exclude,glob)tests/**' ':(exclude,glob)**/node_modules/**' \
           ':(exclude,glob)**/slack_gateway.py' ':(exclude,glob)**/slack-gateway.mjs' \
           ':(exclude)scripts/check-no-direct-slack.sh' || true)

if [ "$errors" -ne 0 ] || { [ "$hits" -gt 0 ] && [ "$level" = error ]; }; then
  echo "[no-direct-slack] FAIL: $hits direct Slack use(s)$([ "$errors" -ne 0 ] && echo ", allowlist errors")" >&2
  exit 1
fi
if [ "$hits" -gt 0 ]; then
  echo "[no-direct-slack] REPORT-ONLY: $hits direct Slack use(s); enforce with: touch $MARKER" >&2
  exit 3
fi
echo "[no-direct-slack] OK: no direct Slack API use in tracked source"
