#!/usr/bin/env bash
# test_architecture_project_name.sh — Regression guard: scripts/generate-architecture-page.sh
# must never title docs/architecture.html with a git worktree's folder name.
#
# The architecture generator carries the same seven-layer name ladder as the hub
# and build-summary generators, but until v7.8.1 only the hub's was under test
# (tests/test_hub_project_name.sh). Forked copies of this script that still take
# PROJECT_NAME from basename($PWD) title the page "<worktree-slug> — Architecture
# Summary" whenever a Claude session regenerates it from .claude/worktrees/<slug>
# — leka-surfacing's copy did, found with its hub twin in PR #201 (2026-12-08).
#
# HERMETIC: throwaway repos under mktemp, no system/global git config, no hooks,
# and the origin remotes are never contacted.
#
#   A. linked worktree; no remote, no hub.config.json
#        -> the main checkout's folder name (ladder layer 2). The bug, bare.
#   B. linked worktree; origin remote + gateway.project_id; folder, repo and
#      slug all differ; generator invoked BY PATH from outside
#        -> the gateway slug titles the page; the worktree slug is absent.
#   C. renamed main checkout invoked as `generate-architecture-page.sh .`
#        -> the repo name from an SSH-form origin, never ".".
#   D. linked worktree; display_name with "&" and "'"
#        -> the escaped display_name titles the page (python's html.escape,
#           so the apostrophe is &#x27;).
#
# NAME_TEST_CORE=1 runs case A only: the one behaviour every generator, forked
# or not, must have. scripts/verify.sh uses it, warn-only, for a generator a repo
# declares as its own in .claude/own-generators.conf.
#
# Point it at any copy of the generator (Rule 21):
#   ARCH_GENERATOR=<repo>/scripts/generate-architecture-page.sh bash tests/test_architecture_project_name.sh
#
# Exit 0 = every check passed. Exit 1 = regression. Wired into scripts/verify.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
GEN="${ARCH_GENERATOR:-$REPO_ROOT/scripts/generate-architecture-page.sh}"

if [ ! -f "$GEN" ]; then
  echo "[arch-name-test] FATAL: generator not found: $GEN" >&2
  exit 1
fi
GEN="$(cd "$(dirname "$GEN")" && pwd)/$(basename "$GEN")"

FAILS=0
pass() { echo "  [PASS] $1"; }
fail() { echo "  [FAIL] $1" >&2; FAILS=$((FAILS+1)); }

# verify.sh also runs from a pre-push hook, where git exports GIT_DIR.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE

WORK="$(mktemp -d 2>/dev/null || mktemp -d -t archname)"
trap 'rm -rf "$WORK"' EXIT

export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$WORK/gitconfig"
mkdir -p "$WORK/no-hooks"
git config --file "$GIT_CONFIG_GLOBAL" user.name  "arch-name-test"
git config --file "$GIT_CONFIG_GLOBAL" user.email "arch-name-test@example.invalid"
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
git config --file "$GIT_CONFIG_GLOBAL" core.hooksPath "$WORK/no-hooks"
git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign false

# The worktree that leaked into leka-surfacing's committed hub.
SLUG="stoic-borg-b953f9"

# make_repo DIR [ORIGIN_URL] [HUB_CONFIG_JSON]
make_repo() {
  local dir="$1" origin="${2:-}" config="${3:-}"
  mkdir -p "$dir"
  printf '# fixture\n_Last updated: 2026-01-01_\n\n## Architecture\n\nA fixture.\n' > "$dir/PROJECT_INDEX.md"
  printf '# Build Log\n\n## v0.1.0 — 2026-01-01 — fixture\n' > "$dir/BUILD_LOG.md"
  if [ -n "$config" ]; then printf '%s\n' "$config" > "$dir/hub.config.json"; fi
  git -C "$dir" init -q &&
    git -C "$dir" add -A &&
    git -C "$dir" commit -q -m init || return 1
  if [ -n "$origin" ]; then git -C "$dir" remote add origin "$origin" || return 1; fi
  return 0
}

add_worktree() {
  local wt="$1/.claude/worktrees/$SLUG"
  git -C "$1" worktree add -q -b "claude/$SLUG" "$wt" >/dev/null 2>&1 || return 1
  printf '%s' "$wt"
}

run_gen() {
  local label="$1" cwd="$2"; shift 2
  if ( cd "$cwd" && bash "$GEN" "$@" ) >"$WORK/$label.log" 2>&1; then
    return 0
  fi
  fail "$label: generator exited non-zero"
  sed 's/^/        /' "$WORK/$label.log" >&2
  return 1
}

# expect_page LABEL FILE NAME — <title> and <h1> both carry NAME, and the
# worktree slug appears nowhere in the page.
expect_page() {
  local label="$1" file="$2" name="$3" miss="" hits
  if [ ! -f "$file" ]; then
    fail "$label: $(basename "$file") was not generated"
    return
  fi
  grep -aqF "<title>$name — Architecture Summary</title>" "$file" || miss="$miss <title>"
  grep -aqF "<h1>$name <span"                             "$file" || miss="$miss <h1>"
  if [ -z "$miss" ]; then
    pass "$label: architecture.html is titled \"$name\""
  else
    fail "$label: architecture.html wrong at:$miss — actual $(grep -aoE '<title>[^<]*</title>' "$file" | head -1)"
  fi
  hits=$(grep -acF "$SLUG" "$file" || true)
  if [ "${hits:-0}" = "0" ]; then
    pass "$label: worktree slug absent from architecture.html"
  else
    fail "$label: worktree slug leaked into architecture.html on $hits line(s)"
  fi
}

echo "[arch-name-test] generator under test: $GEN"

# ── A. linked worktree, nothing else to go on ────────────────────────────────
A_MAIN="$WORK/a/acme-widgets"
if make_repo "$A_MAIN" && A_WT=$(add_worktree "$A_MAIN"); then
  if run_gen A "$A_WT"; then
    expect_page A "$A_WT/docs/architecture.html" "acme-widgets"
  fi
else
  fail "A: fixture setup failed (git init / worktree add)"
fi

if [ "${NAME_TEST_CORE:-0}" != "1" ]; then
  # ── B. config + remote, invoked by path from outside ───────────────────────
  B_MAIN="$WORK/b/checkout-2"
  if make_repo "$B_MAIN" "https://github.com/example-org/acme-repo.git" '{ "gateway": { "project_id": "acme-slug" } }' &&
     B_WT=$(add_worktree "$B_MAIN"); then
    if run_gen B "$WORK" "$B_WT"; then
      expect_page B "$B_WT/docs/architecture.html" "acme-slug"
    fi
  else
    fail "B: fixture setup failed (git init / worktree add)"
  fi

  # ── C. `.` in a renamed main checkout ──────────────────────────────────────
  C_MAIN="$WORK/c/acme-renamed"
  if make_repo "$C_MAIN" "git@github.com:example-org/acme-widgets.git"; then
    if run_gen C "$C_MAIN" .; then
      expect_page C "$C_MAIN/docs/architecture.html" "acme-widgets"
    fi
  else
    fail "C: fixture setup failed (git init)"
  fi

  # ── D. display_name, escaped ───────────────────────────────────────────────
  D_CONFIG='{ "project": "acme-widgets", "display_name": "Acme'"'"'s Widgets & Co" }'
  D_MAIN="$WORK/d/acme-widgets-checkout"
  if make_repo "$D_MAIN" "" "$D_CONFIG" && D_WT=$(add_worktree "$D_MAIN"); then
    if run_gen D "$D_WT"; then
      expect_page D "$D_WT/docs/architecture.html" "Acme&#x27;s Widgets &amp; Co"
    fi
  else
    fail "D: fixture setup failed (git init / worktree add)"
  fi
fi

echo
if [ "$FAILS" -eq 0 ]; then
  echo "[arch-name-test] all checks passed"
  exit 0
fi
echo "[arch-name-test] $FAILS check(s) FAILED" >&2
exit 1
