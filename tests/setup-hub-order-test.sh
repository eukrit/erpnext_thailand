#!/usr/bin/env bash
# ============================================================================
# setup-hub-order-test.sh — scripts/setup-v5.sh must stage the scaffold BEFORE
# it generates the first pages, and stage the pages before it commits.
# ============================================================================
# generate-hub-page.sh lists a file only if git tracks it (hub_includable).
# setup-v5.sh used to generate the hub first and `git add -A` after, so every
# file it had just created — SECURITY.md, COLLABORATORS.md, the other .template
# instantiations — was untracked at generation time and left off the hub. CI's
# clean checkout has them tracked, regenerates a different hub, and fails
# `verify` on the scaffold commit nobody has touched yet (eukrit/memory-context,
# 2026-10-31).
#
#   A. ordering in setup-v5.sh: the first `git add -A` comes before the hub
#      generator, a `git add -A` comes after it, and both precede `git commit`.
#   B. the behaviour the ordering depends on, with the real generator in a
#      throwaway repo: an untracked SECURITY.md is NOT listed; once staged it is.
#      If B ever stops holding, A is no longer the right fix — read the generator.
#
# setup-v5.sh ships only in the template; a scaffolded repo has none, so the
# test skips (exit 2) there.
#
# HERMETIC: one throwaway repo under mktemp, no remote, no network.
# Exit: 0 all pass · 1 failures · 2 skipped
# ============================================================================
set -uo pipefail
unset MSYS_NO_PATHCONV

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="$REPO/scripts/setup-v5.sh"
GEN="$REPO/scripts/generate-hub-page.sh"
[ -f "$SETUP" ] || { echo "skipped: scripts/setup-v5.sh not shipped in this repo"; exit 2; }
[ -f "$GEN" ]   || { echo "[setup-hub-order] missing $GEN" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

# ---- A. ordering -------------------------------------------------------------
# Line numbers of the first executable occurrence of each step (comments skipped).
line_of() { grep -nE "^[[:space:]]*[^#[:space:]].*$1" "$SETUP" | head -n 1 | cut -d: -f1; }
gen_line=$(line_of './scripts/generate-hub-page.sh')
commit_line=$(grep -nE '^[[:space:]]*git commit ' "$SETUP" | head -n 1 | cut -d: -f1)
add_lines=$(grep -nE '^[[:space:]]*git add -A[[:space:]]*$' "$SETUP" | cut -d: -f1)

if [ -z "$gen_line" ] || [ -z "$commit_line" ] || [ -z "$add_lines" ]; then
  bad "setup-v5.sh has a hub generator, a git add -A and a git commit" \
      "gen=${gen_line:-none} commit=${commit_line:-none} add=${add_lines:-none}"
else
  before=0; after=0
  for l in $add_lines; do
    [ "$l" -lt "$gen_line" ] && before=1
    [ "$l" -gt "$gen_line" ] && [ "$l" -lt "$commit_line" ] && after=1
  done
  [ "$before" = 1 ] && ok "scaffold is staged before the hub is generated" \
    || bad "scaffold is staged before the hub is generated" "no git add -A before line $gen_line"
  [ "$after" = 1 ] && ok "generated pages are staged before the scaffold commit" \
    || bad "generated pages are staged before the scaffold commit" "no git add -A between lines $gen_line and $commit_line"
  [ "$gen_line" -lt "$commit_line" ] && ok "hub is generated before the scaffold commit" \
    || bad "hub is generated before the scaffold commit" "gen=$gen_line commit=$commit_line"
fi

# ---- B. the generator lists only tracked files -------------------------------
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
P="$WORK/proj"
git init --quiet -b main "$P"
(
  cd "$P" || exit 1
  git config user.email t@example.com
  git config user.name t
  git config core.autocrlf false
  mkdir -p docs scripts
  cp "$GEN" scripts/generate-hub-page.sh
  printf '# Project Index\n' > PROJECT_INDEX.md
  printf '# Build Log\n'     > BUILD_LOG.md
  git add -A
  git commit --quiet -m init
  printf '# Security\n' > SECURITY.md
) || { bad "fixture repo builds"; exit 1; }

run_gen() { (cd "$P" && bash scripts/generate-hub-page.sh </dev/null >/dev/null 2>&1); }

run_gen
if [ -f "$P/docs/hub.html" ] && ! grep -q 'SECURITY.md' "$P/docs/hub.html"; then
  ok "an untracked SECURITY.md is left off the hub"
else
  bad "an untracked SECURITY.md is left off the hub" "generator output changed; re-check the fix"
fi

(cd "$P" && git add SECURITY.md)
run_gen
if grep -q 'SECURITY.md' "$P/docs/hub.html" 2>/dev/null; then
  ok "a staged SECURITY.md is listed on the hub"
else
  bad "a staged SECURITY.md is listed on the hub"
fi

echo "[setup-hub-order] $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
