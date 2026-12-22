#!/usr/bin/env bash
# check-fix-evidence.sh -- a `fix:` PR names its root cause and proves the fix with a test that
# FAILS on the base branch and PASSES on the PR (workspace Rule 68).
#
# Why: a fix verified by "tests pass" proves nothing when the test also passed before the fix,
# and a fix that repairs only the call site that broke comes back as a "fix remaining ..." PR
# (v7.8.22 -> v7.8.26 here). Both failures look green. This check makes them visible.
#
#   PR_TITLE=... PR_BODY=... scripts/check-fix-evidence.sh [base-ref]   # default: origin/main
#
# Checks, only when the title is a Conventional Commit `fix:` / `fix(scope):`:
#   1. The body fills `Root cause:`, `Class sweep:` and `Evidence:` (HTML comments do not count).
#   2. A file under tests/ is added or changed -- or the body says `no-test: <reason>`.
#   3. Red/green: every changed tests/*test*.sh and tests/test_*.py is run twice -- in a worktree
#      of the base commit with the PR's tests/ files copied in (must FAIL), then on the PR (must
#      PASS). A test exiting 2 ("cannot run here", the verify-project.sh contract) is inconclusive.
#      FIX_EVIDENCE_RED_GREEN=0 skips this step.
#
# Report-only (warnings, exit 0) until `.github/fix-evidence-enforce.opt-in` exists; then exit 1.
# Exit 2: the base ref is missing.
set -uo pipefail

BASE="${1:-origin/main}"
TITLE="${PR_TITLE:-}"
BODY="${PR_BODY:-}"
ENFORCE=0; [ -f .github/fix-evidence-enforce.opt-in ] && ENFORCE=1

if ! printf '%s' "$TITLE" | grep -Eq '^fix(\([^)]*\))?!?:'; then
  echo "[fix-evidence] not a fix: PR -- nothing to check"
  exit 0
fi
if ! git rev-parse -q --verify "$BASE^{commit}" >/dev/null; then
  echo "[fix-evidence] base '$BASE' not found -- fetch it first (actions/checkout fetch-depth: 0)" >&2
  exit 2
fi

findings=()
find_() { findings+=("$1"); }

# 1. Root-cause sections. Strip HTML comments so the template's placeholders do not count.
clean=$(printf '%s' "$BODY" | perl -0pe 's/<!--.*?-->//gs')
for field in "Root cause" "Class sweep" "Evidence"; do
  printf '%s\n' "$clean" | grep -Eiq "^[[:space:]>*_#-]*${field}[*_]*:[*_]*[[:space:]]*[^[:space:]]" \
    || find_ "PR body has no filled-in '${field}:' line (see the Fix section of the PR template)"
done

# 2. A test changed, or a stated reason why not.
BASE_SHA=$(git merge-base "$BASE" HEAD)
mapfile -t changed_tests < <(git diff --name-only --diff-filter=AM "$BASE_SHA" HEAD -- tests/)
no_test=$(printf '%s\n' "$clean" | grep -Ei '^[[:space:]>*_-]*no-test[*_]*:[[:space:]]*[^[:space:]]' || true)
if [ "${#changed_tests[@]}" -eq 0 ] && [ -z "$no_test" ]; then
  find_ "no file under tests/ added or changed, and no 'no-test: <reason>' line in the PR body"
fi

# 3. Red/green.
PY=""
for c in python3 python py; do "$c" -c 'import sys' >/dev/null 2>&1 && { PY=$c; break; }; done
run_one() {  # run_one <dir> <test path relative to repo> -> the test's exit code
  local dir="$1" t="$2" to=()
  command -v timeout >/dev/null 2>&1 && to=(timeout 600)
  case "$t" in
    *.sh) (cd "$dir" && "${to[@]}" bash "$t") >/dev/null 2>&1 ;;
    *.py) [ -n "$PY" ] || return 2
          if "$PY" -c 'import pytest' >/dev/null 2>&1; then
            (cd "$dir" && "${to[@]}" "$PY" -m pytest -q "$t") >/dev/null 2>&1
          else
            (cd "$dir" && "${to[@]}" "$PY" "$t") >/dev/null 2>&1
          fi ;;
  esac
}
runnable=()
for t in "${changed_tests[@]}"; do
  case "$t" in tests/*test*.sh|tests/test_*.py|tests/*/test_*.py) runnable+=("$t") ;; esac
done
if [ "${FIX_EVIDENCE_RED_GREEN:-1}" = 1 ] && [ "${#runnable[@]}" -gt 0 ]; then
  WT=$(mktemp -d); rm -rf "$WT"
  trap 'git worktree remove --force "$WT" >/dev/null 2>&1; rm -rf "$WT"' EXIT
  if git worktree add -q --detach "$WT" "$BASE_SHA" 2>/dev/null; then
    for t in "${changed_tests[@]}"; do mkdir -p "$WT/$(dirname "$t")"; cp "$t" "$WT/$t"; done
    for t in "${runnable[@]}"; do
      run_one "$WT" "$t"; red=$?
      run_one "$PWD" "$t"; green=$?
      if [ "$red" = 2 ] || [ "$green" = 2 ]; then
        echo "[fix-evidence] $t: inconclusive (exit 2, cannot run here) -- base=$red pr=$green"
      elif [ "$green" != 0 ]; then
        find_ "$t fails on this PR (exit $green)"
      elif [ "$red" = 0 ]; then
        find_ "$t passes on the base branch too, so it does not prove the fix -- make it reproduce the bug"
      else
        echo "[fix-evidence] $t: red on base (exit $red), green on PR -- proves the fix"
      fi
    done
  else
    echo "[fix-evidence] could not create a base worktree -- red/green skipped" >&2
  fi
fi

if [ "${#findings[@]}" -eq 0 ]; then
  echo "[fix-evidence] OK: root cause, class sweep and evidence stated; tests prove the fix"
  exit 0
fi
level=warning; [ "$ENFORCE" = 1 ] && level=error
for f in "${findings[@]}"; do echo "::$level::fix-evidence: $f"; done
if [ "$ENFORCE" = 1 ]; then
  echo "[fix-evidence] FAIL -- workspace Rule 68 (root cause + red/green evidence)" >&2
  exit 1
fi
echo "[fix-evidence] report-only: ${#findings[@]} finding(s); create .github/fix-evidence-enforce.opt-in to enforce"
exit 0
