#!/usr/bin/env bash
# python-probe-test.sh — no script may decide it has Python from `command -v` alone.
#
# Why
# ---
# On Windows, `command -v python3` resolves to the Store App Execution Alias at
# %LOCALAPPDATA%/Microsoft/WindowsApps/python3. It is on PATH, so `command -v`
# succeeds and the probe reports an interpreter -- but running it prints "Python
# was not found..." and exits 49 without executing anything.
#
# Measured on NUC9, 2026-12-16: apply-to-existing.sh took that stub as its
# interpreter and `set -euo pipefail` killed it at the first use. The files were
# already copied, so the upgrade LOOKED done -- while the exec-bit staging, the
# .gitignore re-include pass and the DONE line never ran. The downstream repo
# landed six scripts at 100644 (red CI), lost its own .gitignore block, and took
# the template's raw dependabot.yml instead of a merge. One missing probe, three
# unrelated-looking symptoms, no error message anywhere.
#
# The contract: probe by RUNNING the candidate (`"$c" -c 'import json'`), never
# by resolving its name. Each script keeps its own 4-line loop rather than
# sourcing a helper, because these scripts are vendored into downstream repos
# individually and a sourced helper would have to be vendored with every one.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
fails=0
t_fail() { echo "  FAIL: $*" >&2; fails=$((fails + 1)); }

echo "[python-probe-test] 1. no name-only probe in scripts/ or tests/"
# `command -v python3 ... || command -v python` (with or without redirections)
# or a `for ... in python3 ...; do command -v` loop that does not run `-c`:
# both shapes accept the Windows Store stub.
bad_or=$(grep -rlE 'command -v python3[^|&;]*\|\|[[:space:]]*command -v python' scripts/ tests/ 2>/dev/null \
  | grep -v '^tests/python-probe-test.sh$' || true)
bad_loop=""
for _f in scripts/*.sh tests/*.sh; do
  [ -f "$_f" ] || continue
  [ "$_f" = "tests/python-probe-test.sh" ] && continue
  if awk '
    /^[[:space:]]*for [A-Za-z0-9_]+ in python3/ { in_loop=1; saw_cmdv=0; saw_run=0; next }
    in_loop && /command -v/ { saw_cmdv=1 }
    in_loop && /-c / { saw_run=1 }
    in_loop && /^[[:space:]]*done([[:space:];]|$)/ {
      if (saw_cmdv && !saw_run) { bad=1 }
      in_loop=0
    }
    END { exit(bad ? 0 : 1) }
  ' "$_f"; then
    bad_loop="${bad_loop:+$bad_loop$'\n'}$_f"
  fi
done
bad=$(printf '%s\n%s\n' "$bad_or" "$bad_loop" | sed '/^$/d' | sort -u)
if [ -n "$bad" ]; then
  t_fail "name-only interpreter probe (accepts the Windows Store stub):"
  echo "$bad" | sed 's/^/      /' >&2
  echo "      Fix: for _py_c in python3 python py; do \"\$_py_c\" -c 'import json' && ... ; done" >&2
else
  echo "  OK — no script resolves an interpreter by name alone"
fi

echo "[python-probe-test] 2. every probing script runs its candidate"
# A script that mentions python3 as a candidate must also execute one.
for f in $(grep -rl '_py_c\|_bp_py\|_BP_PY' scripts/ 2>/dev/null); do
  grep -q -- '-c .import json.' "$f" || t_fail "$f names a candidate but never runs one"
done
echo "  OK — probing scripts execute the candidate"

echo "[python-probe-test] 3. the loop degrades to empty, not to the stub"
# Simulate: a PATH holding ONLY a python3 that behaves like the Store alias.
# Resolve bash BEFORE narrowing PATH: the fixture PATH must hold the stubs and
# nothing else. An earlier draft added /usr/bin so `bash` stayed findable, and on
# a Linux runner the loop then fell through to a REAL /usr/bin/python and the
# assertion failed -- the fixture has to starve every candidate, not just python3.
BASH_BIN="$(command -v bash)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# /bin/sh, not `env bash`: the fixture PATH holds only the stubs, so an `env`
# lookup for the interpreter would fail before the stub ever ran.
for c in python3 python py; do
  printf '#!/bin/sh\necho "Python was not found; run without arguments to install from the Microsoft Store" >&2\nexit 49\n' > "$tmp/$c"
  chmod +x "$tmp/$c"
done

probe_new='PY=""; for _py_c in python3 python py; do if "$_py_c" -c "import json" >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi; done; echo "[$PY]"'
probe_old='PY="$(command -v python3 || command -v python || true)"; echo "[$PY]"'

got=$(PATH="$tmp" "$BASH_BIN" -c "$probe_new")
[ "$got" = "[]" ] || t_fail "probe accepted a stub interpreter: got $got, expected []"
# The old shape must ACCEPT the same stub — proving this test tells them apart.
old=$(PATH="$tmp" "$BASH_BIN" -c "$probe_old")
[ "$old" != "[]" ] || t_fail "control case broken: the old probe should have accepted the stub"
echo "  OK — the loop rejects a stub the old probe accepted"

if [ "$fails" -gt 0 ]; then
  echo "[python-probe-test] FAILED ($fails)" >&2; exit 1
fi
echo "[python-probe-test] PASS"
