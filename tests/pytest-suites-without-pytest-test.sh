#!/usr/bin/env bash
# ============================================================================
# pytest-suites-without-pytest-test.sh — the template's pytest suites never
# fail a project's own stdlib glob over tests/test_*.py
# ============================================================================
# The template ships four pytest suites into tests/ (test_hub_footer_generator_
# path.py, test_architecture_footer_generator_path.py, test_hub_page_heredoc_
# window.py, test_generator_lf_output.py). verify.sh runs them with pytest in an
# isolated tree. But a project's own hook may glob the same directory with the
# standard library: latirra-booking's scripts/verify-project.sh and its Cloud
# Build `unit-tests` step both run `python -m unittest discover -s tests -p
# 'test_*.py'`, in images without pytest. That IMPORTS each suite, so the
# `if __name__ == "__main__"` guard never fired, `import pytest` raised, and the
# required `verify` check went red on the v7.7.0 upgrade (latirra-booking#49,
# 2026-11-29). The fix needs no edit downstream: each suite turns the missing
# pytest into unittest.SkipTest, which the loader reports as a skip.
#
# pytest is hidden with sys.modules["pytest"] = None, so this runs the same on
# a machine that has pytest installed (where the defect also hid locally).
#
#   A. the hiding works: an unguarded `import pytest` suite FAILS discover
#      (the control -- without it, B could pass for the wrong reason)
#   B. unittest discover over the four shipped suites exits 0, skipping all 4
#   C. the same, with tests/ a package (tests/__init__.py present)
#   D. `python tests/test_x.py` for each suite exits 0 (the older glob form)
#
# Exit: 0 all pass · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

SUITES="test_hub_footer_generator_path.py test_architecture_footer_generator_path.py test_hub_page_heredoc_window.py test_generator_lf_output.py"

echo "pytest suites: a stdlib glob over tests/test_*.py passes without pytest"
[ -n "$PY" ] || { echo "  FAIL no python" >&2; exit 1; }
# A python3 that is the Windows Store stub prints nothing useful and exits 9009.
"$PY" -c "import unittest" >/dev/null 2>&1 || PY="$(command -v python || true)"
"$PY" -c "import unittest" >/dev/null 2>&1 || { echo "  FAIL no working python" >&2; exit 1; }

missing=""
for s in $SUITES _shell.py; do [ -f "$REPO/tests/$s" ] || missing="$missing $s"; done
if [ -n "$missing" ]; then
  echo "  FAIL suites missing from tests/:$missing" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Runs python with pytest unimportable; argv after the wrapper is passed through.
NOPY='import runpy, sys
sys.modules["pytest"] = None          # `import pytest` now raises ImportError
mode, rest = sys.argv[1], sys.argv[2:]
if mode == "-m":
    sys.argv = [rest[0]] + rest[1:]
    runpy.run_module(rest[0], run_name="__main__", alter_sys=True)
else:
    sys.argv = [mode] + rest
    sys.path.insert(0, __import__("os").path.dirname(mode))
    runpy.run_path(mode, run_name="__main__")'
nopytest() { PYTHONUTF8=1 PYTHONDONTWRITEBYTECODE=1 "$PY" -c "$NOPY" "$@"; }

project() {  # project <dir> [package]  -- a tree with the shipped suites in tests/
  mkdir -p "$1/tests"
  cp "$REPO/tests/_shell.py" "$1/tests/"
  for s in $SUITES; do cp "$REPO/tests/$s" "$1/tests/"; done
  [ "${2:-}" = package ] && : > "$1/tests/__init__.py"
  return 0
}

# --- A. control -----------------------------------------------------------
mkdir -p "$WORK/control/tests"
printf 'import pytest\n\ndef test_x():\n    pass\n' > "$WORK/control/tests/test_unguarded.py"
rc=0; out="$(cd "$WORK/control" && nopytest -m unittest discover -s tests -p 'test_*.py' 2>&1)" || rc=$?
if [ "$rc" != 0 ] && printf '%s' "$out" | grep -q 'ImportError\|ModuleNotFoundError'; then
  ok "A. control: an unguarded 'import pytest' suite fails discover with pytest hidden"
else
  bad "A. control: pytest was not hidden (rc=$rc), so B and C prove nothing" "$(printf '%s' "$out" | tail -n 3)"
fi

# --- B / C. unittest discover over the shipped suites ---------------------
for layout in plain package; do
  label=B; [ "$layout" = package ] && label=C
  d="$WORK/$layout"; project "$d" "$layout"
  rc=0; out="$(cd "$d" && nopytest -m unittest discover -s tests -p 'test_*.py' 2>&1)" || rc=$?
  if [ "$rc" = 0 ] && printf '%s' "$out" | grep -qE '^Ran 4 tests' && printf '%s' "$out" | grep -qE 'OK \(skipped=4\)'; then
    ok "$label. unittest discover ($layout tests/) exits 0 and skips all 4 suites"
  else
    bad "$label. unittest discover ($layout tests/) rc=$rc" "$(printf '%s' "$out" | grep -E 'Error|^Ran|^OK|^FAILED' | head -n 6)"
  fi
done

# --- D. python tests/test_x.py --------------------------------------------
d="$WORK/plain"
for s in $SUITES; do
  rc=0; out="$(cd "$d" && nopytest "tests/$s" 2>&1)" || rc=$?
  if [ "$rc" = 0 ]; then
    ok "D. python tests/$s exits 0"
  else
    bad "D. python tests/$s rc=$rc" "$(printf '%s' "$out" | tail -n 2)"
  fi
done

echo
echo "pytest-suites-without-pytest: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
