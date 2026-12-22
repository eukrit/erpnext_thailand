#!/usr/bin/env bash
# ============================================================================
# verify-project-hook-test.sh — the scripts/verify-project.sh contract (9b)
# ============================================================================
# verify.sh section 9b is the only place a repo's OWN tests run under CI. Its
# contract is easy to weaken by accident: an exit-2 skip that also passes in the
# PR lane, an exit-2 FAIL that blocks a deploy lane with no toolchain (v6.10.12),
# a `[ -x ]` guard that skips a hook committed 100644, or --ci-mode not reaching
# the hook that needs it to install its dependencies. Each of those turns "the
# project's tests ran" back into "nothing ran and the run was green".
#
# Runs the REAL section, cut out of scripts/verify.sh between its own banners,
# with log/ok/fail/warn stubbed to record what it decided. The rest of verify.sh
# (gitleaks, trufflehog, the inventory) is not needed to judge this block.
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERIFY="$ROOT/scripts/verify.sh"
SECTION="$(awk '/^# ---- 9b\. project tests/{on=1} /^# ---- 10\./{on=0} on' "$VERIFY")"
if [ -z "$SECTION" ]; then
  echo "  FAIL section 9b not found in scripts/verify.sh" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAILED=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "  ok   $1"
    PASS=$((PASS + 1))
  else
    echo "  FAIL $1: expected '$2', got '$3'" >&2
    FAILED=$((FAILED + 1))
  fi
}

# run_section <ci 0|1> <hook body, or "" for no hook> [mode]
# Prints one verdict word: ok / fail / warn / none, plus the recorded message.
# The lane comes from GA (-> GITHUB_ACTIONS) and REQ (-> VERIFY_PROJECT_REQUIRED)
# set as prefixes on the call. Both are cleared first: this test itself runs
# under GitHub Actions, and the caller's GITHUB_ACTIONS=true would leak in.
run_section() {
  local dir="$TMP/r$RANDOM$RANDOM"
  mkdir -p "$dir/scripts"
  if [ -n "$2" ]; then
    if [ "${3:-755}" = "644" ]; then
      # No shebang as well as no exec bit: MSYS reports `[ -x ]` true for any
      # file starting with #!, so on Windows chmod alone would not reproduce a
      # 100644 checkout on Linux, and a `[ -x ]` guard would pass unnoticed.
      printf '%s\n' "$2" > "$dir/scripts/verify-project.sh"
    else
      printf '#!/usr/bin/env bash\n%s\n' "$2" > "$dir/scripts/verify-project.sh"
    fi
    chmod "${3:-755}" "$dir/scripts/verify-project.sh"
  fi
  (
    cd "$dir" || exit 99
    unset GITHUB_ACTIONS VERIFY_PROJECT_REQUIRED
    [ -n "${GA:-}" ] && export GITHUB_ACTIONS="$GA"
    [ -n "${REQ:-}" ] && export VERIFY_PROJECT_REQUIRED="$REQ"
    CI_MODE="$1"; VERBOSE=0; TEST_LOG="$dir/test.log"; VERIFY_SELF="$VERIFY"
    [ -n "${OWN:-}" ] && { mkdir -p tests; : > "tests/$OWN"; }
    VERDICT=none; MSG=""
    log()  { :; }
    ok()   { VERDICT=ok;   MSG="$1"; }
    fail() { VERDICT=fail; MSG="$1"; }
    warn() { VERDICT=warn; MSG="$1"; }
    eval "$SECTION"
    echo "$VERDICT|$MSG"
  ) 2>/dev/null
}

verdict() { echo "${1%%|*}"; }

echo "[verify-project-hook-test] outcomes"
# Rule 26(c): a repo with its own suites and no hook runs none of them in CI.
check "no hook + an own test file: warn" "warn"   "$(verdict "$(OWN=test_billing.py run_section 0 "")")"
check "no hook + an own *-test.sh: warn" "warn"   "$(verdict "$(OWN=notify-test.sh run_section 0 "")")"
check "no hook + only a template suite verify.sh already runs: none" "none"   "$(verdict "$(OWN=verify-project-hook-test.sh run_section 0 "")")"
check "no hook: nothing recorded, nothing failed" "none" \
  "$(verdict "$(run_section 0 "")")"
check "hook exit 0: pass" "ok" "$(verdict "$(run_section 0 'exit 0')")"
check "hook exit 1: fail" "fail" "$(verdict "$(run_section 0 'echo boom; exit 1')")"
check "hook exit 1 under --ci-mode: fail" "fail" "$(verdict "$(run_section 1 'exit 1')")"
OUT="$(run_section 0 'echo "deps missing: flask"; exit 2')"
check "hook exit 2 locally: warn, not pass" "warn" "$(verdict "$OUT")"
check "the warning carries the hook's reason" "yes" \
  "$(case "$OUT" in *"deps missing: flask"*) echo yes ;; *) echo "no ($OUT)" ;; esac)"
check "the failure names the exit code" "yes" \
  "$(case "$(run_section 0 'exit 7')" in *"exit 7"*) echo yes ;; *) echo no ;; esac)"

echo "[verify-project-hook-test] lanes: exit 2 fails only where the tests are required"
check "exit 2 in GitHub Actions (the PR lane): FAIL" "fail" \
  "$(verdict "$(GA=true run_section 1 'exit 2')")"
check "exit 2 under --ci-mode outside GitHub Actions (Cloud Build deploy): WARN" "warn" \
  "$(verdict "$(run_section 1 'echo "node not found"; exit 2')")"
check "exit 1 in the deploy lane still FAILS (only 'cannot run here' is forgiven)" "fail" \
  "$(verdict "$(run_section 1 'exit 1')")"
check "VERIFY_PROJECT_REQUIRED=1 makes the deploy lane fail closed" "fail" \
  "$(verdict "$(REQ=1 run_section 1 'exit 2')")"
check "VERIFY_PROJECT_REQUIRED=0 lets a PR lane that cannot run them warn" "warn" \
  "$(verdict "$(GA=true REQ=0 run_section 1 'exit 2')")"
check "GITHUB_ACTIONS=false is not GitHub Actions" "warn" \
  "$(verdict "$(GA=false run_section 1 'exit 2')")"

echo "[verify-project-hook-test] arguments and mode"
check "--ci-mode reaches the hook in CI" "ok" \
  "$(verdict "$(run_section 1 '[ "${1:-}" = "--ci-mode" ]')")"
check "no --ci-mode locally" "ok" \
  "$(verdict "$(run_section 0 '[ -z "${1:-}" ]')")"
check "a hook committed 100644 still runs (and can fail)" "fail" \
  "$(verdict "$(run_section 0 'exit 1' 644)")"

echo "[verify-project-hook-test] shipped pytest suites survive a hook that runs them as scripts"
# -S -I: no site-packages, so no pytest, as in a project hook's venv.
PY_BIN=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY_BIN="$(command -v "$_py_c")"; break; fi
done
for t in "$(dirname "$0")"/test_*.py; do
  grep -q 'from tests._shell' "$t" || continue
  "$PY_BIN" -S -I "$t" >/dev/null 2>&1; rc=$?
  check "$(basename "$t") exits 0 as a plain script" "0" "$rc"
done

echo "[verify-project-hook-test] $PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
