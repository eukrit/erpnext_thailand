#!/usr/bin/env bash
# no-direct-gmail-test.sh -- scripts/check-no-direct-gmail.sh: every pattern and a
# send_gmail_dwd.py copy are caught in tracked source, docs/tests/the vendored router
# client and the Rule 44 personal-mailbox reader are not flagged, the allowlist needs a
# reason and an unexpired exp:, and the opt-in marker turns a report into a failure.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; }
skip() { echo "  skip $1 -- $2"; }
expect() {  # expect <rc> <name> <cmd...>
  local want="$1" name="$2"; shift 2
  "$@" >"$WORK/out" 2>&1; local rc=$?
  if [ "$rc" = "$want" ]; then ok "$name"; else bad "$name (rc=$rc, want $want)"; cat "$WORK/out" >&2; fi
}
R="$WORK/r"; mkdir -p "$R/src" "$R/.github"; git -C "$R" init -q -b main
guard() { (cd "$R" && git add -A && GMAIL_GUARD_TODAY=2026-12-14 bash "$REPO/scripts/check-no-direct-gmail.sh"); }
reset() { git -C "$R" rm -rqf --cached . >/dev/null 2>&1; rm -rf "$R/src" "$R/docs" "$R/tests" "$R/lib" "$R/scripts" "$R/.github"; mkdir -p "$R/src" "$R/.github"; }

echo 'print("hello")' > "$R/src/app.py"
expect 0 "a repo with no Gmail use passes" guard

i=0
for p in 'sa = access_secret("gmail-service-account")' \
         'svc.users().messages().send(userId="me", body=b).execute()' \
         'await gmail.users.messages.send({userId: "me"})' \
         'import smtplib'; do
  i=$((i+1)); for ext in py ts; do
    reset; touch "$R/.github/gmail-guard-enforce.opt-in"; echo "$p" > "$R/src/f$i.$ext"
    expect 1 "enforced: caught in .$ext: $p" guard
  done
done
reset; touch "$R/.github/gmail-guard-enforce.opt-in"
for ext in js mjs cjs tsx sh go; do echo 'x="gmail-service-account"' > "$R/src/f.$ext"; done
expect 1 "every scanned extension is read" guard
grep -q 'src/f.go,line=1' "$WORK/out" && grep -q 'clients/README.md' "$WORK/out" \
  && ok "a finding names file:line and points at the router clients/README.md" || bad "finding lacks file:line or pointer"

reset; touch "$R/.github/gmail-guard-enforce.opt-in"; mkdir -p "$R/scripts"
echo 'print("x")' > "$R/scripts/send_gmail_dwd.py"
expect 1 "enforced: a send_gmail_dwd.py copy is caught by name" guard
grep -q 'scripts/send_gmail_dwd.py' "$WORK/out" && ok "the copy is named" || bad "copy not named"

reset; touch "$R/.github/gmail-guard-enforce.opt-in"; mkdir -p "$R/docs" "$R/tests" "$R/lib/x"
echo 'import smtplib' > "$R/docs/example.py"; echo 'import smtplib' > "$R/tests/fixture.py"
echo 'Never load gmail-service-account' > "$R/README.md"; echo 'gmail-service-account' > "$R/src/config.yaml"
echo 'svc.users().messages().send(x)' > "$R/lib/x/gmail_router.py"
echo 'tok = access_secret("personal-gmail-token", project="ai-agents-eukrit")' > "$R/src/personal_gmail.py"
echo 'svc.users().messages().list(userId="me").execute()' >> "$R/src/personal_gmail.py"
expect 0 "enforced: docs/, tests/, *.md, unscanned types, the vendored client and the Rule 44 reader are ignored" guard

reset; echo 'import smtplib' > "$R/src/mail.py"
expect 3 "without the marker a finding is reported only (exit 3)" guard
grep -q '::warning' "$WORK/out" && ok "report-only findings are warnings" || bad "report-only findings not warnings"
touch "$R/.github/gmail-guard-enforce.opt-in"
expect 1 "with the marker the same finding fails" guard

echo 'src/*  # data-communications is the Gmail Router exp:2027-01-01' > "$R/.github/gmail-direct-allowlist.txt"
expect 0 "an allowlisted glob with reason and future exp passes" guard
printf 'src/mail.py  # migrating exp:2026-12-13\r\n' > "$R/.github/gmail-direct-allowlist.txt"
expect 1 "an expired entry fails and stops covering its file" guard
grep -q 'expired on 2026-12-13' "$WORK/out" && ok "expiry is named" || bad "expiry not named"
echo 'src/mail.py exp:2027-01-01' > "$R/.github/gmail-direct-allowlist.txt"
expect 1 "an entry with no reason fails" guard
echo 'src/mail.py  # no date' > "$R/.github/gmail-direct-allowlist.txt"
expect 1 "an entry with no exp: fails" guard
rm "$R/.github/gmail-guard-enforce.opt-in"
printf 'src/mail.py  # old exp:2026-01-01\n' > "$R/.github/gmail-direct-allowlist.txt"
expect 1 "an expired entry fails even without the marker" guard

# apply-to-existing.sh ships in the template only (see no-direct-slack-test.sh).
if [ ! -f "$REPO/scripts/apply-to-existing.sh" ]; then
  skip "apply-to-existing.sh never lands the marker or overwrites a repo's allowlist" \
       "scripts/apply-to-existing.sh is an authoring tool, not shipped in this repo"
else
  sed -n '/^ARCHIVE_EXCLUDE="/,/"$/p' "$REPO/scripts/apply-to-existing.sh" | tr -s ' "' '\n\n' > "$WORK/ex"
  grep -qxF .github/gmail-guard-enforce.opt-in "$WORK/ex" && grep -qxF .github/gmail-direct-allowlist.txt "$WORK/ex" \
    && ok "apply-to-existing.sh never lands the marker or overwrites a repo's allowlist" || bad "apply-to-existing.sh would land the marker or the allowlist"
fi

echo "no-direct-gmail: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
