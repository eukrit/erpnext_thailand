#!/usr/bin/env bash
# ============================================================================
# gitleaks-scan-test.sh — the repo's own allowlists survive the .gitignore wrap
# ============================================================================
# scripts/gitleaks-scan.sh (canonical in go-access-gateway, Rule 21; its fix is
# go-access-gateway#210) wraps the repo's .gitleaks.toml in a throwaway config
# that also allowlists every path git ignores. It used to wrap it with
# `[extend] path = <repo config>`, and gitleaks 8.30.1 DROPS every global
# allowlist with `targetRules` across that merge: tensile-projects' documented
# false positive (src/pricing_seed.py, its PR #316) came back and failed the gate.
#
# The obvious fix -- inline the repo config and append `[[allowlists]]` -- is
# itself a regression for a repo whose config uses the singular `[allowlist]`,
# the template's own included: gitleaks refuses to load a file holding both
# forms. So both shapes are asserted here, plus the two controls that stop
# either from passing by accident:
#
#   A. plural + targetRules repo config  -> its false positive stays allowlisted
#   B. singular [allowlist] repo config  -> still loads and still allowlists
#   D. a gitignored file with a real leak -> not reported (the wrap's purpose)
#   E. a TRACKED real leak               -> still fails, under every shape
#
# (No case C: a SINGULAR [allowlist] carrying targetRules would still lose it to
# the [extend] wrapper. The canonical script deliberately inlines only the plural
# form, and 0 of 103 .gitleaks.toml files on NCORE100 use that shape.)
#
# No secret literal appears in this file: every fixture value is assembled at
# run time, so the template's own gitleaks/trufflehog scans never see one.
#
# Needs gitleaks on PATH (skips otherwise). A and the plural half of E also
# need a gitleaks that reads `[[allowlists]]`; CI's verify.yml pins 8.18.4,
# which ignores that form entirely, so those are probed for and SKIPPED there
# rather than failed for a reason that has nothing to do with this script.
#
# Exit: 0 all pass (skips are not failures) · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCAN="$REPO/scripts/gitleaks-scan.sh"
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); echo "  ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }
skip() { SKIP=$((SKIP+1)); echo "  skip $1"; echo "       $2"; }

echo "gitleaks-scan: repo allowlists survive the .gitignore wrap"

if ! command -v gitleaks >/dev/null 2>&1; then
  skip "all scenarios" "gitleaks is not installed"
  echo "  ---- $PASS passed, $FAIL failed, $SKIP skipped"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Fixture values, assembled so no literal exists in this file.
#  - FP_LINE: the shape of tensile-projects' false positive. generic-api-key
#    fires on it with the default rules; a line-regex + targetRules allowlist
#    is the narrow way to silence it.
#  - REAL: a GitHub PAT-shaped token, which a default rule always reports.
FP_KEY="foundation""_concrete""_m3"
FP_LINE="    {\"name\": \"x\", \"qty\": {\"key\": \"${FP_KEY}\"}},"
REAL="ghp""_aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5"

PLURAL_TR='[extend]
useDefault = true

[[allowlists]]
id = "boq-qty-lookup-keys"
description = "pricing-table field names"
targetRules = ["generic-api-key"]
regexTarget = "line"
regexes = ['"'''"'"qty":\s*\{\s*"key":\s*"[a-z][a-z0-9_]*"\s*\}'"'''"']'

SINGULAR_PATHS='[extend]
useDefault = true

[allowlist]
description = "documented example"
paths = ['"'''"'^src/seed\.py$'"'''"']'

mk_repo() {  # mk_repo <name> <config-text> [tracked-real-leak]
  local d="$WORK/$1"
  rm -rf "$d"; mkdir -p "$d/src" "$d/ign"
  (
    cd "$d" || exit 1
    git init -q .
    printf 'ign/\n' > .gitignore
    printf '%s\n' "$2" > .gitleaks.toml
    printf 'ITEMS = [\n%s\n]\n' "$FP_LINE" > src/seed.py
    printf 'TOKEN = "%s"\n' "$REAL" > ign/vendored_fixture.py
    if [ "${3:-}" = "leak" ]; then printf 'TOKEN = "%s"\n' "$REAL" > src/real.py; fi
    git add -A >/dev/null 2>&1
  )
  echo "$d"
}

scan() {  # scan <dir> <label>  -> sets RC, log in $WORK/<label>.log
  ( cd "$1" && bash "$SCAN" --report "$WORK/$2.json" ) >"$WORK/$2.log" 2>&1
  RC=$?
}

# Does this gitleaks understand `[[allowlists]]`? Ask it directly, with the
# scan script out of the loop: on 8.18.4 the plural table is silently ignored,
# so the allowlisted false positive is reported.
PROBE="$(mk_repo probe "$PLURAL_TR")"
rm -rf "$PROBE/ign"
( cd "$PROBE" && gitleaks detect --no-banner --no-git --source=. --config=.gitleaks.toml --exit-code=1 ) >/dev/null 2>&1
HAS_PLURAL=$([ $? -eq 0 ] && echo 1 || echo 0)
PLURAL_WHY="$(gitleaks version 2>/dev/null) does not read [[allowlists]] - the form cannot be exercised"

# --- A. plural + targetRules ---------------------------------------------------
if [ "$HAS_PLURAL" = 1 ]; then
  D="$(mk_repo plural "$PLURAL_TR")"
  scan "$D" plural
  if [ "$RC" -eq 0 ]; then
    ok "A: a [[allowlists]] + targetRules false positive stays allowlisted"
  else
    bad "A: a [[allowlists]] + targetRules false positive stays allowlisted" \
        "rc=$RC - the wrap dropped the repo's allowlist: $(grep -iE 'leaks|FTL' "$WORK/plural.log" | head -2)"
  fi
  if grep -q 'allowlists' "$D/.gitleaks.toml" && [ -d "$D/ign" ]; then
    ok "A: precondition - the wrap was exercised (a gitignored path exists)"
  else
    bad "A: precondition - the wrap was exercised (a gitignored path exists)"
  fi
else
  skip "A: a [[allowlists]] + targetRules false positive stays allowlisted" "$PLURAL_WHY"
fi

# --- B. singular [allowlist] ---------------------------------------------------
D="$(mk_repo singular "$SINGULAR_PATHS")"
scan "$D" singular
if [ "$RC" -eq 0 ]; then
  ok "B: a singular [allowlist] config still loads and still allowlists"
elif grep -q 'cannot be used alongside' "$WORK/singular.log"; then
  bad "B: a singular [allowlist] config still loads and still allowlists" \
      "gitleaks refused the generated config: singular and plural forms mixed"
else
  bad "B: a singular [allowlist] config still loads and still allowlists" \
      "rc=$RC: $(grep -iE 'leaks|FTL' "$WORK/singular.log" | head -2)"
fi

# --- D. the gitignored leak is out of scope -----------------------------------
# Every fixture above has a real token in ign/, which .gitignore covers. B passing
# already shows it was not reported; assert it directly against the report too,
# so this cannot pass merely because the scan found nothing at all.
if [ -f "$WORK/singular.json" ] && grep -q 'vendored_fixture' "$WORK/singular.json"; then
  bad "D: a leak in a gitignored path is not reported" "ign/vendored_fixture.py is in the report"
else
  ok "D: a leak in a gitignored path is not reported"
fi

# --- E. negative controls: a TRACKED leak still fails -------------------------
D="$(mk_repo singleak "$SINGULAR_PATHS" leak)"
scan "$D" singleak
if [ "$RC" -eq 1 ]; then
  ok "E: a tracked leak still fails the scan (singular config)"
else
  bad "E: a tracked leak still fails the scan (singular config)" "rc=$RC - the gate is not gating"
fi
if [ "$HAS_PLURAL" = 1 ]; then
  D="$(mk_repo plurleak "$PLURAL_TR" leak)"
  scan "$D" plurleak
  if [ "$RC" -eq 1 ]; then
    ok "E: a tracked leak still fails the scan (inlined plural config)"
  else
    bad "E: a tracked leak still fails the scan (inlined plural config)" "rc=$RC - the gate is not gating"
  fi
else
  skip "E: a tracked leak still fails the scan (inlined plural config)" "$PLURAL_WHY"
fi

# --- F. --auto-range scopes PR scans and widens on config edits ----------------
AR_BARE="$WORK/ar-origin.git"; AR_R="$WORK/ar-repo"
git init -q --bare "$AR_BARE"
mkdir -p "$AR_R/src" "$AR_R/docs"
(
  cd "$AR_R" || exit 1
  git init -q -b main .
  git config user.email t@t
  git config user.name t
  git config commit.gpgsign false
  printf '%s\n' "$SINGULAR_PATHS" > .gitleaks.toml
  printf 'ITEMS = [\n%s\n]\n' "$FP_LINE" > src/seed.py
  # Pre-existing leak on main (simulating an un-touched large tree file; PR scan scopes to PR diff, GITLEAKS_FULL=1 or config edit catches it)
  printf 'OLD = "%s"\n' "$REAL" > docs/legacy.txt
  git add -A && git commit -qm "base"
  git remote add origin "$AR_BARE"
  git push -q -u origin main
  git checkout -q -b pr-clean
  printf 'clean = 1\n' > src/clean_feature.py
  git add src/clean_feature.py && git commit -qm "clean feature"
)
( cd "$AR_R" && GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main bash "$SCAN" --auto-range --report "$WORK/ar-clean.json" ) >"$WORK/ar-clean.log" 2>&1
if [ $? -eq 0 ] && grep -q 'scoped scan: 1 changed/untracked' "$WORK/ar-clean.log"; then
  ok "F: --auto-range scopes PR working-tree scan to changed files"
else
  bad "F: --auto-range scopes PR working-tree scan to changed files" "$(cat "$WORK/ar-clean.log")"
fi

printf 'NEW_LEAK = "%s"\n' "$REAL" > "$AR_R/src/new_leak.py"
( cd "$AR_R" && GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main bash "$SCAN" --auto-range --report "$WORK/ar-leak.json" ) >"$WORK/ar-leak.log" 2>&1
if [ $? -eq 1 ]; then
  ok "F: --auto-range catches a leak in an untracked/changed PR file"
else
  bad "F: --auto-range catches a leak in an untracked/changed PR file" "$(cat "$WORK/ar-leak.log")"
fi
rm -f "$AR_R/src/new_leak.py"

printf '\n# touched config\n' >> "$AR_R/.gitleaks.toml"
( cd "$AR_R" && GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main bash "$SCAN" --auto-range --report "$WORK/ar-cfg.json" ) >"$WORK/ar-cfg.log" 2>&1
if [ $? -eq 1 ] && ! grep -q 'scoped scan:' "$WORK/ar-cfg.log"; then
  ok "F: --auto-range widens to full-tree scan when .gitleaks.toml changes"
else
  bad "F: --auto-range widens to full-tree scan when .gitleaks.toml changes" "$(cat "$WORK/ar-cfg.log")"
fi

if [ "$SKIP" -gt 0 ]; then
  echo "  ---- $PASS passed, $FAIL failed, $SKIP skipped"
else
  echo "  ---- $PASS passed, $FAIL failed"
fi
[ "$FAIL" -eq 0 ]
