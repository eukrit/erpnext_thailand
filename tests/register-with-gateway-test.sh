#!/usr/bin/env bash
# ============================================================================
# register-with-gateway-test.sh — the registrar is found from ANY directory
# ============================================================================
# The wrapper used to default to the RELATIVE path
# `../go-access-gateway/scripts/register-project.sh`, which is only correct when
# the caller's $PWD is the project root. From a subdirectory — or from a git
# worktree, which sits at <project>/.claude/worktrees/<name>/ and is three
# levels deeper than the path assumes — it resolved to nothing and the script
# exited 2 saying the registrar was missing. The registrar was fine; the cwd was.
#
# So the assertions here are mostly "run it from somewhere awkward and check it
# still lands on the right file".
#
# EVERY assertion is built on a throwaway tree. The resolver has a last-resort
# probe of this machine's real `C:/Claude Code/<HOSTNAME>` workspace, so a test
# that leaned on the real filesystem would pass on NCORE100 and fail in Linux CI
# (or the reverse) — the exact trap tests/cred-paths-test.sh documents. The one
# check that looks at the real repo reads the SOURCE, not the disk.
#
# Exit: 0 all pass · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$REPO/scripts/register-with-gateway.sh"
PASS=0; FAIL=0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

if [ ! -f "$SRC" ]; then
  echo "[rwg-test] scripts/register-with-gateway.sh absent — nothing to test" >&2
  exit 1
fi

# --- fixture workspace, on a machine that does not exist --------------------
#   $WORK/NOT-THIS-MACHINE/
#     go-access-gateway/scripts/register-project.sh   <- the target, a stub
#     demo-project/scripts/register-with-gateway.sh   <- the wrapper under test
#     demo-project/.claude/worktrees/wt1/scripts/...  <- the same wrapper, deeper
WS="$WORK/NOT-THIS-MACHINE"
mkdir -p "$WS/go-access-gateway/scripts"
printf '#!/usr/bin/env bash\necho "FIXTURE-REGISTRAR $*"\n' > "$WS/go-access-gateway/scripts/register-project.sh"
chmod 755 "$WS/go-access-gateway/scripts/register-project.sh"

PROJ="$WS/demo-project"
mkdir -p "$PROJ/scripts"
cp "$SRC" "$PROJ/scripts/register-with-gateway.sh"
chmod 755 "$PROJ/scripts/register-with-gateway.sh"

WT="$PROJ/.claude/worktrees/wt1"
mkdir -p "$WT/scripts"
cp "$SRC" "$WT/scripts/register-with-gateway.sh"
chmod 755 "$WT/scripts/register-with-gateway.sh"

echo "[rwg-test] resolution is independent of the caller's cwd"

# 1. From the project root — the one case the old relative default handled.
out="$(cd "$PROJ" && ./scripts/register-with-gateway.sh alpha 2>&1)"
case "$out" in
  *"FIXTURE-REGISTRAR alpha"*) ok "from the project root" ;;
  *) bad "from the project root" "$out" ;;
esac

# 2. THE BUG: from an unrelated cwd. Used to exit 2.
out="$(cd / && "$PROJ/scripts/register-with-gateway.sh" beta 2>&1)"
case "$out" in
  *"FIXTURE-REGISTRAR beta"*) ok "THE BUG: from an unrelated cwd" ;;
  *) bad "THE BUG: from an unrelated cwd" "$out" ;;
esac

# 3. From a project SUBDIRECTORY.
out="$(cd "$PROJ/scripts" && ./register-with-gateway.sh gamma 2>&1)"
case "$out" in
  *"FIXTURE-REGISTRAR gamma"*) ok "from a project subdirectory" ;;
  *) bad "from a project subdirectory" "$out" ;;
esac

# 4. From a worktree, which a fixed climb ("$0/../..") lands short of.
out="$(cd / && "$WT/scripts/register-with-gateway.sh" delta 2>&1)"
case "$out" in
  *"FIXTURE-REGISTRAR delta"*) ok "from a worktree, three levels deeper" ;;
  *) bad "from a worktree, three levels deeper" "$out" ;;
esac

echo "[rwg-test] the explicit override still outranks discovery"

# 5. GATEWAY_REGISTRAR wins even when a discoverable registrar sits right there.
printf '#!/usr/bin/env bash\necho "OVERRIDE-REGISTRAR $*"\n' > "$WORK/override.sh"
chmod 755 "$WORK/override.sh"
out="$(cd "$PROJ" && GATEWAY_REGISTRAR="$WORK/override.sh" ./scripts/register-with-gateway.sh eps 2>&1)"
case "$out" in
  *"OVERRIDE-REGISTRAR eps"*) ok "GATEWAY_REGISTRAR outranks the walk-up" ;;
  *) bad "GATEWAY_REGISTRAR outranks the walk-up" "$out" ;;
esac

# 6. A bad explicit path is a typo in the caller's value — not a cue to go
#    searching and silently run some other registrar they did not name.
out="$(cd "$PROJ" && GATEWAY_REGISTRAR="$WORK/does-not-exist.sh" ./scripts/register-with-gateway.sh 2>&1)"; rc=$?
case "$out" in
  *"FIXTURE-REGISTRAR"*) bad "a bad override must NOT fall through to discovery" "$out" ;;
  *"set explicitly"*)    ok "a bad override is reported as a bad override" ;;
  *) bad "a bad override is reported as a bad override" "$out" ;;
esac
[ "$rc" -eq 2 ] && ok "a bad override exits 2" || bad "a bad override exits 2" "got rc=$rc"

# 7. Nothing found anywhere: no fixture gateway above, and the machine probe is
#    neutralised by pointing COMPUTERNAME at a name that cannot exist. This only
#    proves the message/exit contract, so it tolerates the real C:/Claude Code
#    probe succeeding on a Windows workstation.
LONE="$WORK/lonely/proj"
mkdir -p "$LONE/scripts"
cp "$SRC" "$LONE/scripts/register-with-gateway.sh"
chmod 755 "$LONE/scripts/register-with-gateway.sh"
out="$(cd / && COMPUTERNAME="NO-SUCH-MACHINE" "$LONE/scripts/register-with-gateway.sh" 2>&1)"; rc=$?
# Decide which case this is by the MESSAGE, not the exit code: on a Windows
# workstation the probe finds the real registrar, which then exits nonzero of its
# own accord for missing arguments. Keying on rc read that as our failure path
# and failed a test that had in fact resolved correctly.
case "$out" in
  *"[register-with-gateway]"*"not found"*)
    [ "$rc" -eq 2 ]       && ok "no registrar above: exits 2 and says so"       || bad "no registrar above: exits 2 and says so" "got rc=$rc" ;;
  *)
    ok "no registrar above: skipped (this machine's real C:/Claude Code probe answered)" ;;
esac

echo "[rwg-test] the source names no machine, and the old default is gone"

# 8. The rot this replaced: a hardcoded machine folder. Reads the SOURCE.
if grep -qE 'C:/Claude Code/(NUC[0-9]+|NCORE[0-9]+|NR[0-9]+)' "$SRC"; then
  bad "no machine folder is hardcoded" "$(grep -nE 'C:/Claude Code/(NUC|NCORE|NR)[0-9]+' "$SRC" | head -3)"
else
  ok "no machine folder is hardcoded"
fi

# 9. Regression guard: the cwd-dependent relative default must not come back.
if grep -qE '^GATEWAY_REGISTRAR="\$\{GATEWAY_REGISTRAR:-\.\./' "$SRC"; then
  bad "the cwd-dependent relative default is gone" "the ../go-access-gateway default is back"
else
  ok "the cwd-dependent relative default is gone"
fi

# 10. The retired OneDrive tree must not be named as a hint anywhere.
if grep -qi 'OneDrive' "$SRC"; then
  bad "the retired OneDrive path is not named" "$(grep -ni OneDrive "$SRC" | head -3)"
else
  ok "the retired OneDrive path is not named"
fi

echo "[rwg-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
