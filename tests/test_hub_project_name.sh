#!/usr/bin/env bash
# test_hub_project_name.sh — Regression guard: scripts/generate-hub-page.sh must
# never title a hub with a git worktree's folder name, nor leak the branch the
# worktree was spawned on.
#
# Claude Code runs sessions in linked worktrees at
# <project>/.claude/worktrees/<random-slug>/. A generator that takes the name from
# basename($PWD) publishes that slug into the committed <title>, <h1> and gateway
# link of a page the gateway serves, and fails CI's hub-freshness gate with no
# diff in the PR to explain why. It has shipped at least three times:
# eukrit-expenses ("festive-hugle-e702ca", 2026-06-20), nubo-accounting
# (2026-07-28) and go-sales-orders ("zen-bose-cc4f74", 2026-09-16).
#
# The canonical generator was fixed twice — #75 (the --git-common-dir layer) and
# #148 / v0.35.2 (the seven-layer name ladder) — but #148's "six-case matrix
# passes" was run by hand and never committed, so nothing would have stopped a
# third regression. This is that matrix, committed.
#
# go-sales-orders also shows why correcting the OUTPUT by hand is not a fix. Its
# stale vendored copy baked the checked-out branch into hub.live.html's GitHub
# links, so replacing the slug with the project name turned
# /blob/claude/zen-bose-cc4f74/... into /blob/claude/go-sales-orders/... — a
# branch that does not exist, so all five links 404. The worktree cases below
# therefore assert the slug appears NOWHERE in the output: one check covers the
# title, the gateway link and the blob-link ref (#88).
#
# HERMETIC: throwaway repos under mktemp, no system/global git config, no hooks,
# and the origin remotes are never contacted.
#
#   A. linked worktree; no remote, no hub.config.json
#        -> the main checkout's folder name (ladder layer 2). The bug, bare.
#   B. linked worktree; origin remote + gateway.project_id + live hub enabled;
#      folder, repo and slug all differ; generator invoked BY PATH from outside
#        -> the gateway slug titles both pages; the worktree slug is in neither.
#   C. renamed main checkout invoked as `generate-hub-page.sh .`
#        -> the repo name from an SSH-form origin, never "." (#148).
#   D. linked worktree; display_name with "&" and "'" plus a top-level "project"
#        -> escaped display_name titles the page; the gateway URL keeps the slug
#           (display_name must never reach GATEWAY_PROJECT_ID, #148).
#
# NAME_TEST_CORE=1 runs case A only: the one behaviour every generator, forked
# or not, must have. scripts/verify.sh uses it, warn-only, when a repo declares
# generate-hub-page.sh as its own in .claude/own-generators.conf (v7.8.1).
#
# Point it at any copy of the generator — e.g. a vendored one, before adopting
# the canonical script into that repo (Rule 21):
#   HUB_GENERATOR=<repo>/scripts/generate-hub-page.sh bash tests/test_hub_project_name.sh
#
# Exit 0 = every check passed. Exit 1 = regression. Wired into scripts/verify.sh (5a).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
GEN="${HUB_GENERATOR:-$REPO_ROOT/scripts/generate-hub-page.sh}"

if [ ! -f "$GEN" ]; then
  echo "[hub-name-test] FATAL: generator not found: $GEN" >&2
  exit 1
fi
# Absolute, because every case runs the generator from a different directory.
GEN="$(cd "$(dirname "$GEN")" && pwd)/$(basename "$GEN")"

FAILS=0
pass() { echo "  [PASS] $1"; }
fail() { echo "  [FAIL] $1" >&2; FAILS=$((FAILS+1)); }

# verify.sh also runs from a pre-push hook, where git exports GIT_DIR. Any of
# these would aim the throwaway repos' git commands at the REAL repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE

WORK="$(mktemp -d 2>/dev/null || mktemp -d -t hubname)"
trap 'rm -rf "$WORK"' EXIT

# No developer or CI git config leaks in: no hooksPath, no signing, no template.
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$WORK/gitconfig"
mkdir -p "$WORK/no-hooks"
git config --file "$GIT_CONFIG_GLOBAL" user.name  "hub-name-test"
git config --file "$GIT_CONFIG_GLOBAL" user.email "hub-name-test@example.invalid"
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
git config --file "$GIT_CONFIG_GLOBAL" core.hooksPath "$WORK/no-hooks"
git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign false

# The worktree name that actually shipped in go-sales-orders' hub.
SLUG="zen-bose-cc4f74"

# make_repo DIR [ORIGIN_URL] [HUB_CONFIG_JSON]
make_repo() {
  local dir="$1" origin="${2:-}" config="${3:-}"
  mkdir -p "$dir"
  echo "# hub-name-test fixture" > "$dir/README.md"
  # Without these two the live hub emits NO GitHub blob links, and a generator
  # that bakes the checked-out branch into them (#88) would pass case B unseen.
  printf '# fixture\n_Last updated: 2026-01-01_\n' > "$dir/PROJECT_INDEX.md"
  printf '# Build Log\n\n## v0.1.0 — 2026-01-01 — fixture\n' > "$dir/BUILD_LOG.md"
  if [ -n "$config" ]; then printf '%s\n' "$config" > "$dir/hub.config.json"; fi
  git -C "$dir" init -q &&
    git -C "$dir" add -A &&
    git -C "$dir" commit -q -m init || return 1
  if [ -n "$origin" ]; then git -C "$dir" remote add origin "$origin" || return 1; fi
  return 0
}

# add_worktree MAIN — Claude Code's layout and branch naming. Prints the path.
add_worktree() {
  local wt="$1/.claude/worktrees/$SLUG"
  git -C "$1" worktree add -q -b "claude/$SLUG" "$wt" >/dev/null 2>&1 || return 1
  printf '%s' "$wt"
}

# run_gen LABEL CWD [ARG...] — run the generator from CWD; 0 if it exited 0.
run_gen() {
  local label="$1" cwd="$2"; shift 2
  if ( cd "$cwd" && bash "$GEN" "$@" ) >"$WORK/$label.log" 2>&1; then
    return 0
  fi
  fail "$label: generator exited non-zero"
  sed 's/^/        /' "$WORK/$label.log" >&2
  return 1
}

# expect_page LABEL FILE NAME GATEWAY_ID VARIANT — every place the name lands.
# grep -a: the pages carry UTF-8 dashes, and under a non-UTF-8 locale grep would
# otherwise call the file binary.
expect_page() {
  local label="$1" file="$2" name="$3" gw="$4" variant="$5" miss=""
  if [ ! -f "$file" ]; then
    fail "$label: $(basename "$file") was not generated"
    return
  fi
  grep -aqF "<title>$name — Hub Page $variant</title>"   "$file" || miss="$miss <title>"
  grep -aqF "<h1>$name <span"                             "$file" || miss="$miss <h1>"
  grep -aqF "Open $name in Access Gateway</a>"            "$file" || miss="$miss gateway-link-text"
  grep -aqF "href=\"https://gateway.goco.bz/$gw\""         "$file" || miss="$miss gateway-href(/$gw)"
  if [ -z "$miss" ]; then
    pass "$label: $(basename "$file") is titled \"$name\" and links gateway /$gw"
  else
    fail "$label: $(basename "$file") wrong at:$miss — actual $(grep -aoE '<title>[^<]*</title>' "$file" | head -1)"
  fi
}

# expect_no_slug LABEL FILE... — the worktree slug must appear nowhere.
expect_no_slug() {
  local label="$1" f hits; shift
  for f in "$@"; do
    [ -f "$f" ] || continue
    hits=$(grep -acF "$SLUG" "$f" || true)
    if [ "${hits:-0}" = "0" ]; then
      pass "$label: worktree slug absent from $(basename "$f")"
    else
      fail "$label: worktree slug leaked into $(basename "$f") on $hits line(s): $(grep -anF "$SLUG" "$f" | head -3 | cut -c1-160 | tr '\n' ' ')"
    fi
  done
}

echo "[hub-name-test] generator under test: $GEN"

# ── A. linked worktree, nothing else to go on ────────────────────────────────
A_MAIN="$WORK/a/acme-widgets"
if make_repo "$A_MAIN" && A_WT=$(add_worktree "$A_MAIN"); then
  if run_gen A "$A_WT"; then
    expect_page    A "$A_WT/docs/hub.html" "acme-widgets" "acme-widgets" Local
    expect_no_slug A "$A_WT/docs/hub.html"
  fi
else
  fail "A: fixture setup failed (git init / worktree add)"
fi

# Cases B-E exercise ladder layers 3-7, which a forked generator may not have.
if [ "${NAME_TEST_CORE:-0}" != "1" ]; then

# ── B. the go-sales-orders shape: config, remote, live hub, invoked by path ───
B_CONFIG='{
  "LIVE_URL_BASE": "https://gateway.goco.bz/acme-slug",
  "hub": { "live": { "enabled": true } },
  "gateway": { "project_id": "acme-slug" }
}'
B_MAIN="$WORK/b/checkout-2"
if make_repo "$B_MAIN" "https://github.com/example-org/acme-repo.git" "$B_CONFIG" &&
   B_WT=$(add_worktree "$B_MAIN"); then
  if run_gen B "$WORK" "$B_WT"; then
    expect_page    B "$B_WT/docs/hub.html"      "acme-slug" "acme-slug" Local
    expect_page    B "$B_WT/docs/hub.live.html" "acme-slug" "acme-slug" Live
    expect_no_slug B "$B_WT/docs/hub.html" "$B_WT/docs/hub.live.html"
  fi
else
  fail "B: fixture setup failed (git init / worktree add)"
fi

# ── C. `.` in a renamed main checkout ────────────────────────────────────────
C_MAIN="$WORK/c/acme-renamed"
if make_repo "$C_MAIN" "git@github.com:example-org/acme-widgets.git"; then
  if run_gen C "$C_MAIN" .; then
    expect_page C "$C_MAIN/docs/hub.html" "acme-widgets" "acme-widgets" Local
  fi
else
  fail "C: fixture setup failed (git init)"
fi

# ── D. display_name titles the page; the slug stays machine-readable ─────────
D_CONFIG='{ "project": "acme-widgets", "display_name": "Acme'"'"'s Widgets & Co" }'
D_MAIN="$WORK/d/acme-widgets-checkout"
if make_repo "$D_MAIN" "" "$D_CONFIG" && D_WT=$(add_worktree "$D_MAIN"); then
  if run_gen D "$D_WT"; then
    expect_page    D "$D_WT/docs/hub.html" "Acme's Widgets &amp; Co" "acme-widgets" Local
    expect_no_slug D "$D_WT/docs/hub.html"
  fi
else
  fail "D: fixture setup failed (git init / worktree add)"
fi

# ── E. a top-level "title" outranks the slug; a nested title never does ──────
# The template's hub.config ships "title". A checkout named for its owner (the
# Claude cloud shape, eukrit__<repo>) must not title the page (v7.1.1).
E_CONFIG='{
  "project": "acme-widgets",
  "title": "Acme Widgets",
  "gateway": { "project_id": "acme-widgets" },
  "hub": { "extra_links": [ { "title": "Wrong Nested Title", "url": "https://example.invalid" } ] }
}'
E_MAIN="$WORK/e/example-org__acme-widgets"
if make_repo "$E_MAIN" "" "$E_CONFIG"; then
  if run_gen E "$E_MAIN"; then
    expect_page E "$E_MAIN/docs/hub.html" "Acme Widgets" "acme-widgets" Local
    if grep -aqF "example-org__" "$E_MAIN/docs/hub.html"; then
      fail "E: the checkout folder name leaked into hub.html"
    else
      pass "E: the checkout folder name is absent from hub.html"
    fi
  fi
else
  fail "E: fixture setup failed (git init)"
fi

fi  # NAME_TEST_CORE

echo
if [ "$FAILS" -eq 0 ]; then
  echo "[hub-name-test] all checks passed"
  exit 0
fi
echo "[hub-name-test] $FAILS check(s) FAILED" >&2
exit 1
