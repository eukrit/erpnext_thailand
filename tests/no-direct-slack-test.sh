#!/usr/bin/env bash
# no-direct-slack-test.sh -- scripts/check-no-direct-slack.sh: every pattern is caught in
# tracked source, docs/tests/vendored clients are not read, the allowlist needs a reason and
# an unexpired exp:, and the opt-in marker turns a report into a failure.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; }
# An assertion this repo cannot make: neither a pass nor a fail, printed with its
# reason so a skip can never be read as coverage.
skip() { echo "  skip $1 -- $2"; }
expect() {  # expect <rc> <name> <cmd...>
  local want="$1" name="$2"; shift 2
  "$@" >"$WORK/out" 2>&1; local rc=$?
  if [ "$rc" = "$want" ]; then ok "$name"; else bad "$name (rc=$rc, want $want)"; cat "$WORK/out" >&2; fi
}
R="$WORK/r"; mkdir -p "$R/src" "$R/.github"; git -C "$R" init -q -b main
guard() { (cd "$R" && git add -A && SLACK_GUARD_TODAY=2026-11-21 bash "$REPO/scripts/check-no-direct-slack.sh"); }
reset() { git -C "$R" rm -rqf --cached . >/dev/null 2>&1; rm -rf "$R/src" "$R/docs" "$R/tests" "$R/lib" "$R/.github"; mkdir -p "$R/src" "$R/.github"; }

echo 'print("hello")' > "$R/src/app.py"
expect 0 "a repo with no Slack use passes" guard

touch "$R/.github/slack-guard-enforce.opt-in"
i=0
for p in 'import slack_sdk' 'from slack_bolt import App' "require('@slack/web-api')" "import '@slack/bolt'" \
         'fetch("https://slack.com/api/chat.postMessage")' 'url = "https://hooks.slack.com/services/T0/B0/x"' \
         'tok = os.environ["SLACK_BOT_TOKEN"]' 'tok = "xoxb-123"' 'post(DC + "/send_slack")' \
         'u = "https://slack.goco.bz/send"'; do
  i=$((i+1)); for ext in py ts; do
    reset; touch "$R/.github/slack-guard-enforce.opt-in"; echo "$p" > "$R/src/f$i.$ext"
    expect 1 "enforced: caught in .$ext: $p" guard
  done
done
reset; touch "$R/.github/slack-guard-enforce.opt-in"
for ext in js mjs cjs tsx sh go; do echo 'x="xoxb-1"' > "$R/src/f.$ext"; done
expect 1 "every scanned extension is read" guard
grep -q 'src/f.go,line=1' "$WORK/out" && grep -q 'clients/README.md' "$WORK/out" \
  && ok "a finding names file:line and points at slack-gateway clients/README.md" || bad "finding lacks file:line or pointer"

reset; touch "$R/.github/slack-guard-enforce.opt-in"; mkdir -p "$R/docs" "$R/tests" "$R/lib/x"
echo 'import slack_sdk' > "$R/docs/example.py"; echo 'import slack_sdk' > "$R/tests/fixture.py"
echo 'Call https://slack.com/api/ never' > "$R/README.md"; echo 'SLACK_BOT_TOKEN' > "$R/src/notes.md"
echo 'SLACK_BOT_TOKEN=1' > "$R/src/config.yaml"
echo 'import slack_sdk' > "$R/lib/x/slack_gateway.py"; echo "import '@slack/web-api'" > "$R/lib/slack-gateway.mjs"
expect 0 "enforced: docs/, tests/, *.md, unscanned types and vendored clients are ignored" guard

reset; echo 'import slack_sdk' > "$R/src/bot.py"
expect 3 "without the marker a finding is reported only (exit 3)" guard
grep -q '::warning' "$WORK/out" && ok "report-only findings are warnings" || bad "report-only findings not warnings"
touch "$R/.github/slack-guard-enforce.opt-in"
expect 1 "with the marker the same finding fails" guard

echo 'src/*  # slack-gateway holds the bot token exp:2027-01-01' > "$R/.github/slack-direct-allowlist.txt"
expect 0 "an allowlisted glob with reason and future exp passes" guard
printf 'src/bot.py  # migrated soon exp:2026-11-20\r\n' > "$R/.github/slack-direct-allowlist.txt"
expect 1 "an expired entry fails and stops covering its file" guard
grep -q 'expired on 2026-11-20' "$WORK/out" && ok "expiry is named" || bad "expiry not named"
echo 'src/bot.py exp:2027-01-01' > "$R/.github/slack-direct-allowlist.txt"
expect 1 "an entry with no reason fails" guard
echo 'src/bot.py  # no date' > "$R/.github/slack-direct-allowlist.txt"
expect 1 "an entry with no exp: fails" guard
rm "$R/.github/slack-guard-enforce.opt-in"
printf 'src/bot.py  # old exp:2026-01-01\n' > "$R/.github/slack-direct-allowlist.txt"
expect 1 "an expired entry fails even without the marker" guard

# scripts/apply-to-existing.sh is an AUTHORING tool and ships in the template
# only (its own $TEMPLATE_ONLY, and tests/verify-self-check.sh's TEMPLATE_ONLY).
# Unguarded, this assertion failed in every repo that had correctly removed it --
# the sed reads a file that is not there, so the grep finds nothing. Measured on
# an upgraded fixture, 2026-12-03:
#   with scripts/apply-to-existing.sh : no-direct-slack: 34 passed, 0 failed
#   without it                        : no-direct-slack: 33 passed, 1 failed
#     FAIL apply-to-existing.sh would land the marker or the allowlist
if [ ! -f "$REPO/scripts/apply-to-existing.sh" ]; then
  skip "apply-to-existing.sh never lands the marker or overwrites a repo's allowlist" \
       "scripts/apply-to-existing.sh is an authoring tool, not shipped in this repo"
else
  sed -n '/^ARCHIVE_EXCLUDE="/,/"$/p' "$REPO/scripts/apply-to-existing.sh" | tr -s ' "' '\n\n' > "$WORK/ex"
  grep -qxF .github/slack-guard-enforce.opt-in "$WORK/ex" && grep -qxF .github/slack-direct-allowlist.txt "$WORK/ex" \
    && ok "apply-to-existing.sh never lands the marker or overwrites a repo's allowlist" || bad "apply-to-existing.sh would land the marker or the allowlist"
fi
if git -C "$REPO" remote get-url origin 2>/dev/null | grep -qE '/repo-template(\.git)?$'; then
  [ -f "$REPO/.github/slack-guard-enforce.opt-in" ] && ok "the template (and so every new scaffold) enforces" || bad "template lacks .github/slack-guard-enforce.opt-in"
fi

echo "no-direct-slack: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
