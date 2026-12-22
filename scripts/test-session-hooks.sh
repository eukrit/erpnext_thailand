#!/usr/bin/env bash
# test-session-hooks.sh — verify the Session Bootstrap hooks actually work here.
#
# WHY THIS EXISTS. The bootstrap hooks (go-access-gateway Phase A) are installed
# once at USER scope and then silently apply to every repo on the machine.
# "Silently" is the problem: a SessionStart hook that fails is indistinguishable
# from one that has nothing to say, because both produce no output and exit 0 by
# design — a session must never fail to start. Two real failures already hid
# behind that contract:
#
#   * refresh.py imported a module absent from the installed copy, so `--all`
#     wrote ZERO cache files and still reported success.
#   * The tier-1 managed-settings install silently did nothing (nested quoting
#     through bash -> PowerShell -> elevated PowerShell), and the operator was
#     told it had worked.
#
# So the hooks need a test that asserts on OUTPUT, not on exit codes. This is
# that test. Run it in any repo; run it after installing or updating the hooks.
#
# Exit codes: 0 all checks pass · 1 a check failed · 2 hooks not installed
#
# Usage:
#   bash scripts/test-session-hooks.sh
#   bash scripts/test-session-hooks.sh --verbose    # print the emitted context

set -uo pipefail

VERBOSE=0
[ "${1:-}" = "--verbose" ] && VERBOSE=1

BOOT="$HOME/.claude/scripts/session-bootstrap"
SETTINGS="$HOME/.claude/settings.json"
CACHE="$HOME/.claude/cache/bootstrap"
# First interpreter that actually RUNS -- `command -v python3` can land on the
# Windows Store App Execution Alias, which resolves on PATH but prints "Python
# was not found" and exits 49 without running anything. Probing by name only
# makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done

PASS=0; FAIL=0
ok()   { echo "  PASS  $1"; PASS=$((PASS+1)); }
bad()  { echo "  FAIL  $1"; FAIL=$((FAIL+1)); }
info() { echo "  ....  $1"; }

echo "Session Bootstrap hook test — $(pwd)"
echo

[ -n "$PY" ] || { echo "no python on PATH" >&2; exit 2; }
[ -d "$BOOT" ] || {
  echo "hooks not installed ($BOOT missing)."
  echo "install: bash <path-to>/go-access-gateway/scripts/session-bootstrap/install.sh"
  exit 2
}

# --- 1. the hook is registered at USER scope -------------------------------
# Project scope would defeat the point: the whole design is one file reaching
# every repo, so assert WHERE it is registered, not merely that it exists.
if "$PY" - "$SETTINGS" <<'PY'
import json, io, sys
try:
    cfg = json.load(io.open(sys.argv[1], encoding="utf-8-sig"))
except Exception:
    sys.exit(1)
groups = (cfg.get("hooks") or {}).get("SessionStart") or []
sys.exit(0 if any("session-bootstrap" in json.dumps(g) for g in groups) else 1)
PY
then ok "SessionStart hook registered in user settings"
else bad "no session-bootstrap hook in $SETTINGS"
fi

# --- 2. emit produces a VALID HOOK ENVELOPE, not just any output ----------
# Claude Code ignores stdout that is not the documented JSON shape, so a hook
# can look healthy in a terminal and inject nothing at all.
OUT="$("$PY" "$BOOT/emit.py" 2>/dev/null)"
if [ -z "$OUT" ]; then
  info "emit produced no output (no ard block and no cache for this repo — legal)"
else
  if echo "$OUT" | "$PY" -c "
import json,sys
d = json.load(sys.stdin)
h = d['hookSpecificOutput']
assert h['hookEventName'] == 'SessionStart', h
assert h['additionalContext'].startswith('<workspace-context'), 'unframed payload'
" 2>/dev/null
  then ok "emit returns a valid SessionStart envelope with a framed payload"
  else bad "emit output is not a valid hook envelope"; echo "$OUT" | head -3
  fi
fi

# --- 3. emit NEVER touches the network ------------------------------------
# The single most important property: this runs on the session-start critical
# path. Assert it structurally rather than trusting the docstring.
# Match IMPORT STATEMENTS only. A bare content grep false-positives on prose:
# emit.py's own docstring names `google.cloud` precisely to say it is not
# imported, and that tripped the check on its first run.
if grep -qE "^[[:space:]]*(import|from)[[:space:]]+(urllib|requests|http|socket|google)\b" "$BOOT/emit.py"; then
  bad "emit.py imports a network module — it must stay local-only"
else
  ok "emit.py has no network imports"
fi

# --- 4. emit is fast ------------------------------------------------------
S=$(date +%s%N); "$PY" "$BOOT/emit.py" >/dev/null 2>&1; E=$(date +%s%N)
MS=$(( (E-S)/1000000 ))
if [ "$MS" -lt 1000 ]; then ok "emit latency ${MS}ms (< 1000ms budget)"
else bad "emit latency ${MS}ms exceeds the 1000ms budget"; fi

# --- 5. emit survives a corrupt cache -------------------------------------
# The never-fail contract has to hold for MALFORMED input, not just missing
# input — a truncated cache is the realistic failure, not an absent one.
# $BOOT is a POSIX path under Git Bash (/c/Users/...). Passing it as a script
# ARGUMENT works (the shell converts it), but embedding it in a Python string
# literal does not - native Windows Python cannot resolve /c/..., the import
# fails, stderr is suppressed, and the slug silently comes back empty. Convert
# it. Deliberately reusing emit.py's own resolver rather than reimplementing
# slug logic here: a second copy would drift from the one that matters.
BOOT_WIN="$(cygpath -w "$BOOT" 2>/dev/null || echo "$BOOT")"
SLUG="$("$PY" -c "
import sys; sys.path.insert(0, r'$BOOT_WIN')
from emit import find_repo_root, resolve
r = find_repo_root('.')
print(resolve(r)[0] if r else '')
" 2>/dev/null)"
if [ -n "$SLUG" ]; then
  ok "slug resolves to '$SLUG'"
  CF="$CACHE/edges-$SLUG.json"
  if [ -f "$CF" ]; then
    cp "$CF" "$CF.bak"
    printf '{"slug": "%s", truncated' "$SLUG" > "$CF"
    if "$PY" "$BOOT/emit.py" >/dev/null 2>&1; then ok "emit survives a corrupt cache (exit 0)"
    else bad "emit failed on a corrupt cache — breaks the never-fail contract"; fi
    mv "$CF.bak" "$CF"
  else
    info "no cache for '$SLUG' yet — run refresh.py (corrupt-cache check skipped)"
  fi
else
  bad "could not resolve a slug for this directory"
fi

# --- 6. refresh is registered ASYNC ---------------------------------------
# If it ever became synchronous, a slow Firestore would stall session startup —
# the exact failure the two-hook split exists to prevent.
if "$PY" - "$SETTINGS" <<'PY'
import json, io, sys
cfg = json.load(io.open(sys.argv[1], encoding="utf-8-sig"))
for g in (cfg.get("hooks") or {}).get("SessionStart") or []:
    for h in g.get("hooks") or []:
        if "refresh.py" in h.get("command", ""):
            sys.exit(0 if h.get("async") is True else 1)
sys.exit(1)
PY
then ok "refresh.py is registered with async: true"
else bad "refresh.py is not async — it would block session start"
fi

[ "$VERBOSE" = "1" ] && [ -n "$OUT" ] && {
  echo; echo "--- emitted context ---"
  echo "$OUT" | "$PY" -c "import json,sys;print(json.load(sys.stdin)['hookSpecificOutput']['additionalContext'])"
}

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
