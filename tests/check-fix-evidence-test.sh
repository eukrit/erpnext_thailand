#!/usr/bin/env bash
# check-fix-evidence-test.sh -- scripts/check-fix-evidence.sh (workspace Rule 68).
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; }
expect() {  # expect <rc> <grep pattern or -> <name> <cmd...>
  local want="$1" pat="$2" name="$3"; shift 3
  "$@" >"$WORK/out" 2>&1; local rc=$?
  if [ "$rc" = "$want" ] && { [ "$pat" = - ] || grep -q -- "$pat" "$WORK/out"; }; then ok "$name"
  else bad "$name (rc=$rc, want $want, pattern '$pat')"; cat "$WORK/out" >&2; fi
}
command -v perl >/dev/null 2>&1 || { echo "[check-fix-evidence-test] no perl -- skipping (will run in CI)" >&2; exit 2; }

G=(git -C "$WORK/r" -c user.email=t@t -c user.name=t)
mkdir -p "$WORK/r/tests" "$WORK/r/scripts"; git -C "$WORK/r" init -q -b main
printf '#!/usr/bin/env bash\necho 1\n' > "$WORK/r/scripts/add.sh"    # the bug: should print 2
"${G[@]}" add -A; "${G[@]}" commit -qm base
"${G[@]}" switch -qc pr
chk() { (cd "$WORK/r" && PR_TITLE="$1" PR_BODY="$2" "$REPO/scripts/check-fix-evidence.sh" main); }

GOOD=$'## Fix\nRoot cause: scripts/add.sh:2 hardcodes 1\nClass sweep: rg "echo 1" -> 1 hit\nEvidence: test red on base, green here'
TEMPLATE=$'Root cause: <!-- file:line -->\nClass sweep: <!-- grep -->\nEvidence: <!-- output -->'

expect 0 "nothing to check"    "a feat: PR is not checked"                     chk "feat: x" ""
expect 0 "Root cause"          "report-only: an empty fix PR warns, exits 0"    chk "fix: x" ""
expect 0 "Class sweep"         "template placeholders (comments) do not count"  chk "fix(hub): x" "$TEMPLATE"
expect 0 "no file under tests" "a fix with no test change is flagged"           chk "fix: x" "$GOOD"

# A test that passes on base too does not prove the fix.
printf '#!/usr/bin/env bash\ntest -f scripts/add.sh\n' > "$WORK/r/tests/weak-test.sh"
"${G[@]}" add -A; "${G[@]}" commit -qm weak
expect 0 "passes on the base branch too" "a test green on base is flagged" chk "fix: x" "$GOOD"

# A real reproduction: red on base, green on the PR.
"${G[@]}" rm -q tests/weak-test.sh; mkdir -p "$WORK/r/tests"
printf '#!/usr/bin/env bash\n[ "$(bash scripts/add.sh)" = 2 ]\n' > "$WORK/r/tests/add-test.sh"
printf '#!/usr/bin/env bash\necho 2\n' > "$WORK/r/scripts/add.sh"
"${G[@]}" add -A; "${G[@]}" commit -qm fix
expect 0 "proves the fix" "red on base, green on PR passes cleanly" chk "fix: x" "$GOOD"
expect 0 "OK:"            "and reports OK"                          chk "fix: x" "$GOOD"

# Enforced: findings fail.
mkdir -p "$WORK/r/.github"; touch "$WORK/r/.github/fix-evidence-enforce.opt-in"
expect 1 "::error::"  "enforced: a missing root cause fails"       chk "fix: x" "Evidence: ran it"
expect 0 "OK:"        "enforced: a complete fix PR passes"         chk "fix: x" "$GOOD"
printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/r/tests/add-test.sh"; "${G[@]}" commit -qam broke
expect 1 "fails on this PR" "enforced: a test red on the PR fails" chk "fix: x" "$GOOD"
"${G[@]}" rm -q tests/add-test.sh; "${G[@]}" commit -qm notest
expect 0 "OK:" "enforced: no-test: <reason> is accepted" chk "fix: x" "$GOOD"$'\nno-test: CI-only YAML change, verified by the workflow run'

echo "check-fix-evidence: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
