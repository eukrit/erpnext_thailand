#!/usr/bin/env bash
# ============================================================================
# register-with-gateway.sh — thin wrapper around go-access-gateway's register-project.sh
# ============================================================================
# Usage:  ./scripts/register-with-gateway.sh <project-id> "<display>" <backend-url> <kind>
#   kind: cloud_run | static | redirect
#
# The real script lives at:
#   <workspace root>/go-access-gateway/scripts/register-project.sh
# Set GATEWAY_REGISTRAR to point somewhere else.
# ============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Resolving the registrar.
#
# The default used to be the relative path `../go-access-gateway/scripts/...`,
# which is only correct when the caller's $PWD is the project root. That is a
# silent constraint: from a subdirectory, or from a git worktree — which lives at
# <project>/.claude/worktrees/<name>/ and is therefore three levels deeper than
# the path assumes — it resolves to nothing and the script exits 2 claiming the
# registrar is missing, when it is the *caller's cwd* that was wrong.
#
# A fixed climb ("$0/../..") is the same bug in another shape: it lands short
# from a worktree. So walk UP from this script's own location instead, which
# covers the plain checkout and the worktree in one pass, because a worktree's
# parent chain still runs through the workspace root.
#
# Look for the REGISTRAR ITSELF at each level, not for "markers" that identify a
# workspace. The target is a specific file at a known relative position, so
# testing for it directly is both simpler and immune to a marker list rotting as
# repos are added and removed — which is exactly how the previous default rotted.
#
# Precedence, highest first:
#   1. $GATEWAY_REGISTRAR        — explicit wins, always, even if it does not exist
#                                  (so a typo is reported as a typo, not silently
#                                  replaced by a discovered path)
#   2. walk up from this script  — the normal case, cwd-independent
#   3. C:/Claude Code/<HOSTNAME> — this machine's workspace root
#   4. any other C:/Claude Code/* root that is actually on disk
# No machine's folder name is spelled out anywhere.
# ---------------------------------------------------------------------------
_REGISTRAR_REL="go-access-gateway/scripts/register-project.sh"

_resolve_registrar() {
  local dir parent base host cand

  # 2. Walk up from this script's own directory.
  dir="$(cd "$(dirname "$0")" 2>/dev/null && pwd)" || dir=""
  while [ -n "$dir" ]; do
    if [ -f "$dir/$_REGISTRAR_REL" ]; then
      printf '%s\n' "$dir/$_REGISTRAR_REL"
      return 0
    fi
    parent="$(dirname "$dir")"
    [ "$parent" = "$dir" ] && break
    dir="$parent"
  done

  # 3/4. Probe the machine-local roots: this machine first, then any other.
  base="C:/Claude Code"
  host="${COMPUTERNAME:-${HOSTNAME:-$(hostname 2>/dev/null || true)}}"
  if [ -n "$host" ] && [ -f "$base/$host/$_REGISTRAR_REL" ]; then
    printf '%s\n' "$base/$host/$_REGISTRAR_REL"
    return 0
  fi
  if [ -d "$base" ]; then
    for cand in "$base"/*/; do
      cand="${cand%/}"
      if [ -f "$cand/$_REGISTRAR_REL" ]; then
        printf '%s\n' "$cand/$_REGISTRAR_REL"
        return 0
      fi
    done
  fi
  return 1
}

if [ -n "${GATEWAY_REGISTRAR:-}" ]; then
  RESOLVED_BY="GATEWAY_REGISTRAR"
else
  GATEWAY_REGISTRAR="$(_resolve_registrar || true)"
  RESOLVED_BY="walk-up from $(dirname "$0")"
fi

if [ -z "$GATEWAY_REGISTRAR" ] || [ ! -x "$GATEWAY_REGISTRAR" ]; then
  if [ "$RESOLVED_BY" = "GATEWAY_REGISTRAR" ]; then
    # An explicit path that is missing or not executable is a typo in the value
    # the caller supplied — say that, rather than explaining a search that was
    # deliberately skipped because they overrode it.
    HINT="   GATEWAY_REGISTRAR was set explicitly, so no search was performed.
   Check the path exists and is executable (chmod +x), or unset it to let this
   script find the registrar itself."
  else
    HINT="   This walks up from the script's own location, so it does not matter which
   directory you run it from. Not finding it means go-access-gateway is not
   checked out alongside this project.

   Fix by either:
     git -C \"<workspace root>\" clone https://github.com/eukrit/go-access-gateway
   or pointing at an existing checkout:
     GATEWAY_REGISTRAR=/abs/path/to/register-project.sh ./scripts/register-with-gateway.sh"
  fi
  cat >&2 <<EOF
[register-with-gateway] register-project.sh not found.
   looked for: $_REGISTRAR_REL
   resolved:   ${GATEWAY_REGISTRAR:-<nothing found>}  (via $RESOLVED_BY)

$HINT
EOF
  exit 2
fi

exec "$GATEWAY_REGISTRAR" "$@"
