#!/usr/bin/env bash
# ============================================================================
# credential-files-test.sh — behaviour tests for verify.sh §1's
# find_credential_files
# ============================================================================
# Runs the function exactly as verify.sh defines it: the body is cut from
# scripts/verify.sh between its `# >>> find_credential_files` and
# `# <<< find_credential_files` markers, so this cannot drift from the copy
# that gates CI.
#
# The check is a security control, so most cases assert it still REPORTS.
# The one carve-out (v7.6.2) is a file named exactly `design-tokens.json` with
# no credential key in it: a W3C design-token palette that the
# `*-tokens.json` pattern matched in every Trak site (trakaqua-website#40,
# trakcourt-website#51, tensile-technic-website#130).
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/scripts/verify.sh"
[ -f "$SRC" ] || { echo "[cred-files-test] missing $SRC" >&2; exit 1; }

FN="$(sed -n '/^# >>> find_credential_files$/,/^# <<< find_credential_files$/p' "$SRC")"
if [ -z "$FN" ] || ! printf '%s\n' "$FN" | grep -q '^find_credential_files()'; then
  echo "  FAIL find_credential_files markers not found in scripts/verify.sh" >&2
  exit 1
fi
eval "$FN"

PASS=0
FAIL=0
ok()  { echo "  ok   $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL $1" >&2; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PALETTE='{ "$schema": "https://design-tokens.github.io/community-group/format/",
  "color": { "brand": { "accent": { "$value": "#0A7", "$type": "color" } } } }'

# expect <case> <relative path> <content> <reported|skipped>
expect() {
  local name="$1" path="$2" content="$3" want="$4" dir out
  dir="$TMP/$name"
  mkdir -p "$dir/$(dirname "$path")"
  printf '%s\n' "$content" > "$dir/$path"
  out="$(cd "$dir" && find_credential_files)"
  if [ "$want" = reported ]; then
    if [ "$out" = "./$path" ]; then ok "$name: ./$path reported"
    else bad "$name: expected ./$path reported, got '${out}'"; fi
  else
    if [ -z "$out" ]; then ok "$name: ./$path skipped"
    else bad "$name: expected nothing, got '${out}'"; fi
  fi
}

# --- the carve-out --------------------------------------------------------
expect palette-docs-brand     docs/brand/design-tokens.json "$PALETTE" skipped
expect palette-root           design-tokens.json            "$PALETTE" skipped
expect palette-brand-prefixed docs/brand-design-tokens.json "$PALETTE" skipped
expect palette-leka-prefixed  shangdong-catalog/research/leka-design-tokens.json "$PALETTE" skipped

# --- a design-tokens.json carrying a credential key is still a credential --
expect dt-refresh  docs/brand/design-tokens.json '{"refresh_token": "1//abc", "client_id": "x"}' reported
expect dt-access   docs/brand/design-tokens.json '{ "ACCESS_TOKEN" : "ya29''.x" }'               reported
expect dt-prefixed docs/brand-design-tokens.json '{ "access_token": "ya29''.x" }'               reported
expect dt-token    docs/brand/design-tokens.json '{"token": "ya29''.x", "scopes": []}'            reported
expect dt-secret   docs/brand/design-tokens.json '{"client_secret": "GOCSPX-x"}'               reported
expect dt-sa       docs/brand/design-tokens.json '{"type": "service_''account", "private_key": "-----BEGIN"}' reported
expect dt-apikey   docs/brand/design-tokens.json '{"api_key": "AIza"}'                         reported

# --- only design-tokens.json and *-design-tokens.json are carved out ------
expect oauth-dash        gmail-tokens.json             "$PALETTE" reported
expect design-underscore design_tokens.json            "$PALETTE" reported
expect underscore        oauth_tokens.json             '{}'       reported
expect token-prefix      token_eukrit.json             '{}'       reported
expect nested-oauth      secrets/drive-tokens.json     '{}'       reported

# --- names the check never matched stay unmatched -------------------------
expect tokens-ts   apps/web/lib/design-tokens.ts           'export const x = 1' skipped
expect template    docs/brand/design-tokens.json.template "$PALETTE"           skipped

# --- the rest of the list is untouched ------------------------------------
expect client-secret client_secret_123.apps.json '{}' reported
expect sa-key        ai-agents-go-0123abcd.json  '{}' reported
expect adc           application_default_credentials.json '{}' reported
expect dotenv        .env                        'A=1' reported

# --- a palette and a token file side by side: only the token file ---------
dir="$TMP/mixed"; mkdir -p "$dir/docs/brand"
printf '%s\n' "$PALETTE" > "$dir/docs/brand/design-tokens.json"
printf '{}\n' > "$dir/gmail-tokens.json"
out="$(cd "$dir" && find_credential_files)"
[ "$out" = "./gmail-tokens.json" ] && ok "mixed: only ./gmail-tokens.json reported" \
  || bad "mixed: expected ./gmail-tokens.json only, got '${out}'"

echo "[cred-files-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
