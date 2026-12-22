#!/usr/bin/env bash
# check-no-direct-gmail.sh -- no tracked source sends or reads Gmail outside the router.
#
# Owner decision 2026-12-14 (workspace Rule 15): data-communications is the only Gmail
# gateway. Repos send through its Gmail Router (/send_email, with expectReply when a
# reply is awaited) using the vendored client clients/python/gmail_router.py, and never
# load the domain-wide-delegation key or call the Gmail API or SMTP themselves.
#
# Scans tracked *.py *.js *.mjs *.cjs *.ts *.tsx *.sh *.go for the patterns in PATTERN
# below, and flags any tracked file named send_gmail_dwd.py (a private DWD sender).
# Not scanned: docs/**, tests/**, node_modules, and the vendored router client
# **/gmail_router.py (it calls the router, not Gmail).
#
# Allowed without an entry: the Rule 44 personal mailbox. Its reader loads SM
# `personal-gmail-token` (read-only user OAuth for a consumer account the router cannot
# reach), which matches no pattern here.
#
# Mode:
#   .github/gmail-guard-enforce.opt-in present -> a finding FAILS (exit 1)
#   absent                                     -> a finding is reported only (exit 3)
# The template does not ship the marker and apply-to-existing.sh never lands it: the
# fleet is mid-migration, so a repo turns enforcement on itself, in its own PR, once its
# Gmail use goes through the router.
#
# Escape hatch: .github/gmail-direct-allowlist.txt, one entry per line:
#   <path or glob>  # <reason> exp:YYYY-MM-DD
# A glob's * also matches /. An entry with no reason, no exp: or a past exp: FAILS in
# either mode, and stops covering its files. The router itself is the legitimate holder;
# data-communications carries entries such as:
#   src/*  # data-communications is the Gmail Router exp:2027-12-14
#
#   scripts/check-no-direct-gmail.sh
#   GMAIL_GUARD_TODAY=YYYY-MM-DD    # override today's date (tests)
set -euo pipefail

MARKER=.github/gmail-guard-enforce.opt-in
ALLOW=.github/gmail-direct-allowlist.txt
TODAY="${GMAIL_GUARD_TODAY:-$(date +%F)}"
PATTERN='gmail-service-account|messages\(\)\.send\(|users\.messages\.send\(|smtplib'
POINTER="send through the data-communications Gmail Router (/send_email, expectReply): see eukrit/data-communications clients/README.md"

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
  echo "::$level file=$file,line=$lineno::direct Gmail use ($what) -- $POINTER"
  hits=$((hits+1))
done < <(git grep -n -I -E "$PATTERN" -- '*.py' '*.js' '*.mjs' '*.cjs' '*.ts' '*.tsx' '*.sh' '*.go' \
           ':(exclude,glob)docs/**' ':(exclude,glob)tests/**' ':(exclude,glob)**/node_modules/**' \
           ':(exclude,glob)**/gmail_router.py' \
           ':(exclude)scripts/check-no-direct-gmail.sh' || true)

while IFS= read -r file; do
  [ -n "$file" ] || continue
  allowed "$file" && continue
  echo "::$level file=$file,line=1::private DWD sender (send_gmail_dwd.py) -- $POINTER"
  hits=$((hits+1))
done < <(git ls-files -- '*send_gmail_dwd.py' ':(exclude,glob)docs/**' ':(exclude,glob)tests/**' || true)

if [ "$errors" -ne 0 ] || { [ "$hits" -gt 0 ] && [ "$level" = error ]; }; then
  echo "[no-direct-gmail] FAIL: $hits direct Gmail use(s)$([ "$errors" -ne 0 ] && echo ", allowlist errors")" >&2
  exit 1
fi
if [ "$hits" -gt 0 ]; then
  echo "[no-direct-gmail] REPORT-ONLY: $hits direct Gmail use(s); enforce with: touch $MARKER" >&2
  exit 3
fi
echo "[no-direct-gmail] OK: no direct Gmail use in tracked source"
