#!/usr/bin/env bash
# ============================================================================
# changelog-version-test.sh — behaviour tests for scripts/changelog-version.sh
# ============================================================================
# Builds a throwaway repo with a real bare "origin" and a peer branch, so the
# remote survey is exercised for real rather than mocked. Nothing outside the
# temp dir is touched, and no network is used.
#
# The cases that matter most are the SKIPS. A version guard that fails a PR it
# has no business failing (a dependabot bump, an offline machine) is worse than
# no guard, because the fix it suggests — renumber — is wrong.
# ============================================================================
set -uo pipefail

# The fixture must own its environment. Under CI this test runs inside a
# workflow whose GITHUB_HEAD_REF names the *outer* PR branch, and the script
# uses that to identify — and exclude — its own pushed ref. Left set, the
# fixture's own branch stops being excluded and the "names the claiming ref"
# case reports the fixture's branch instead of the peer's. Passed locally,
# failed in CI, which is exactly the class of bug this file exists to catch.
unset GITHUB_HEAD_REF

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$SCRIPT_DIR/scripts/changelog-version.sh"
[ -x "$SRC" ] || { echo "[cv-test] missing or non-executable $SRC" >&2; exit 1; }

PASS=0
FAIL=0
ok()   { echo "  ok   $1"; PASS=$((PASS + 1)); }
bad()  { echo "  FAIL $1" >&2; FAIL=$((FAIL + 1)); }
is()   { # is <desc> <expected-rc> <actual-rc>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want rc=$2, got rc=$3)"; fi
}
eq()   { # eq <desc> <expected> <actual>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$2', got '$3')"; fi
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

git init -q --bare "$TMP/origin"
WORK="$TMP/work"
git init -q -b main "$WORK"
# Guarded: without it a failed cd leaves this script committing and pushing from
# whatever repo it was started in. That reached GitHub on 2026-10-31, when
# MSYS_NO_PATHCONV=1 made native git and the shell disagree about /tmp.
cd "$WORK" || { echo "[cv-test] setup: cannot cd to $WORK" >&2; exit 1; }
git config user.email cv@test && git config user.name cv-test
git config commit.gpgsign false
# Keep the fixture byte-stable on Windows, where Git for Windows sets
# core.autocrlf=true system-wide, and keep the checkouts below from being
# blocked by the resulting phantom modifications.
git config core.autocrlf false

mkdir -p scripts docs
cp "$SRC" scripts/ && chmod +x scripts/changelog-version.sh

# Released line has a deliberate gap (1.0.1 -> 1.1.0) so "next free" cannot be
# satisfied by wandering back into an abandoned series.
printf '# Log\n\n## v1.1.0 - 2026-01-04\n\nrelease three\n\n## v1.0.1 - 2026-01-02\n\nrelease two\n\n## v1.0.0 - 2026-01-01\n\nrelease one\n' > CHANGELOG.md
git add -A && git commit -qm init
git remote add origin "$TMP/origin"
git push -q -u origin main
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main

_add_entry() { # _add_entry <version> <body>
  local tmpf; tmpf=$(mktemp)
  { head -2 CHANGELOG.md; printf '## v%s - 2026-01-05\n\n%s\n\n' "$1" "$2"; tail -n +3 CHANGELOG.md; } > "$tmpf"
  cat "$tmpf" > CHANGELOG.md; rm -f "$tmpf"
}

# A peer PR that has already pushed v1.1.1.
git checkout -q -b peer && _add_entry 1.1.1 "peer work"
git commit -qam peer && git push -q -u origin peer

# Our PR, colliding on v1.1.1.
git checkout -q main && git checkout -q -b mine && _add_entry 1.1.1 "our work on v1.1.1"
git commit -qam mine && git push -q -u origin mine

echo "[cv-test] collision detection"
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "collides with a peer branch, not just the default branch" 1 $?
out=$(./scripts/changelog-version.sh --check 2>&1 >/dev/null)
case "$out" in *"origin/peer"*) ok "names the ref holding the version" ;; *) bad "does not name origin/peer: $out" ;; esac
eq "--next skips the claimed version" "1.1.2" "$(./scripts/changelog-version.sh --next 2>/dev/null)"

# Regression: a stray GITHUB_HEAD_REF must not override an attached HEAD, or the
# branch stops excluding its own pushed ref and blames itself for its version.
out=$(GITHUB_HEAD_REF=not-this-branch ./scripts/changelog-version.sh --check 2>&1 >/dev/null)
case "$out" in
  *"origin/peer"*) ok "attached HEAD wins over a stray GITHUB_HEAD_REF" ;;
  *) bad "GITHUB_HEAD_REF overrode the real branch: $out" ;;
esac

echo "[cv-test] --fix"
./scripts/changelog-version.sh --fix >/dev/null 2>&1
eq "renumbers the top header" "## v1.1.2 - 2026-01-05" "$(grep -m1 '^## ' CHANGELOG.md)"
eq "leaves released headers alone" "3" "$(grep -c '^## v1\.\(0\.0\|0\.1\|1\.0\) ' CHANGELOG.md)"
case "$(sed -n '5p' CHANGELOG.md)" in *"our work on v1.1.1"*) ok "does not rewrite prose (only the header)" ;; *) bad "prose was altered: $(sed -n '5p' CHANGELOG.md)" ;; esac
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "clean after --fix" 0 $?

echo "[cv-test] docs/build-summary.html consistency"
printf '<p>Version <strong>1.1.1</strong> &middot; x</p>\n' > docs/build-summary.html
# rc 3, NOT 1. A stale build summary and a claimed version are different problems with
# different fixes, and the caller prints the remedy for whichever it gets — so the codes
# have to stay distinguishable. This assertion IS the contract: relax it and verify.sh
# goes back to telling people to renumber a version that is perfectly free.
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "a stale build summary exits 3, not 1" 3 $?
# Captured, not piped: under `set -o pipefail` a pipeline takes the non-zero exit of
# changelog-version.sh (3 here) even when grep matches perfectly, so `| grep -q` reports
# a failure that did not happen.
cv_out=$(./scripts/changelog-version.sh --check 2>&1 || true)
case "$cv_out" in
  *"BUILD SUMMARY is stale"*) ok "and its RESULT line names the stale summary" ;;
  *) bad "RESULT line did not name the stale summary: $cv_out" ;;
esac
printf '<p>Version <strong>1.1.2</strong> &middot; x</p>\n' > docs/build-summary.html
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "passes when they agree" 0 $?

echo "[cv-test] branches that introduce no entry (the dependabot case)"
# Branch off main and change something that is not the changelog. Its top
# version is inherited and already released — it must NOT be asked to renumber.
# Commit first: an unstaged CHANGELOG.md from --fix above blocks the checkout,
# and a silently-aborted `git checkout main` would leave these three cases
# running on the wrong branch and passing for the wrong reason.
git add -A && git commit -qm "wip from earlier cases" || { echo "[cv-test] setup: commit failed" >&2; exit 1; }
git checkout -q main || { echo "[cv-test] setup: could not return to main" >&2; exit 1; }
git checkout -q -b nochangelog || { echo "[cv-test] setup: could not create nochangelog" >&2; exit 1; }
echo "bump" > some-file.txt && git add -A && git commit -qm bump
git push -q -u origin nochangelog || { echo "[cv-test] setup: could not push nochangelog" >&2; exit 1; }
eq "fixture: branch really has no new entry" "1.1.0" "$(sed -nE 's/^##[[:space:]]+v?([0-9.]+).*/\1/p' CHANGELOG.md | head -1)"
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "no new entry => skip, not a collision" 0 $?
cp CHANGELOG.md "$TMP/before"
./scripts/changelog-version.sh --fix >/dev/null 2>&1
if cmp -s "$TMP/before" CHANGELOG.md; then ok "--fix refuses to renumber released history"; else bad "--fix rewrote a released entry"; fi
eq "--next still answers, skipping the abandoned 1.0.x series" "1.1.2" "$(./scripts/changelog-version.sh --next 2>/dev/null)"

echo "[cv-test] a peer that adds several entries claims all of them"
# The 2026-10-15 bug: PR #64 added v0.15.58, v0.15.59 and v0.15.60, only its
# top entry was counted as claimed, and --next offered v0.15.58 to PR #65.
# Self-contained: both branches are deleted again so later cases see the same
# origin they always did.
git checkout -q main || { echo "[cv-test] setup: could not return to main" >&2; exit 1; }
git checkout -q -b multi && _add_entry 1.1.2 "multi, first build" && _add_entry 1.1.3 "multi, second build"
git commit -qam multi && git push -q -u origin multi || { echo "[cv-test] setup: could not push multi" >&2; exit 1; }
git checkout -q main && git checkout -q -b late && _add_entry 1.1.2 "late work"
git commit -qam late && git push -q -u origin late || { echo "[cv-test] setup: could not push late" >&2; exit 1; }
eq "fixture: the contested entry is not the peer's top" "1.1.3" \
   "$(git show origin/multi:CHANGELOG.md | sed -nE 's/^##[[:space:]]+v?([0-9.]+).*/\1/p' | head -1)"
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "a peer's LOWER new entry is claimed" 1 $?
out=$(./scripts/changelog-version.sh --check 2>&1 >/dev/null || true)
case "$out" in
  *"origin/multi already claims"*) ok "names the peer holding the lower entry" ;;
  *) bad "lower entry not attributed to origin/multi: $out" ;;
esac
eq "--next skips every entry the peer adds" "1.1.4" "$(./scripts/changelog-version.sh --next 2>/dev/null)"
git checkout -q nochangelog
git push -q origin --delete multi late && git branch -q -D multi late && git fetch -q --prune origin \
  || { echo "[cv-test] setup: could not remove multi/late" >&2; exit 1; }

echo "[cv-test] fail-safe skips"
git checkout -q mine
git remote set-url origin "$TMP/nonexistent-remote"
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "unreachable origin is advisory, never fatal" 0 $?
git remote set-url origin "$TMP/origin"
git remote remove origin
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "no origin remote => skip" 0 $?
git remote add origin "$TMP/origin" && git fetch -q origin
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main

git checkout -q --detach
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "detached HEAD without GITHUB_HEAD_REF => skip" 0 $?
# The pull_request shape: detached merge ref, branch name only in the env.
out=$(GITHUB_HEAD_REF=nochangelog ./scripts/changelog-version.sh --check 2>&1 >/dev/null)
case "$out" in
  *"Skipping"*|*"is free"*) ok "detached HEAD falls back to GITHUB_HEAD_REF" ;;
  *) bad "detached fallback did not identify the branch: $out" ;;
esac
git checkout -q mine

SKIP_VERSION_CHECK=1 ./scripts/changelog-version.sh --check >/dev/null 2>&1; is "SKIP_VERSION_CHECK=1 => skip" 0 $?

mv CHANGELOG.md "$TMP/stash.md"
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "no log file => skip" 0 $?
mv "$TMP/stash.md" CHANGELOG.md

# ---- the log already contradicts itself ------------------------------------
# Every case above is about the version this branch ADDS, and none of them reads
# past the top entry. So a log already carrying the same number twice used to
# pass the lot unread: run against `storage`, which has two v0.4.7 entries, this
# script said "nothing here can collide. Skipping." and exited 0. A sweep found
# 22 of 78 workspace projects in that state.
cp CHANGELOG.md "$TMP/good.md"

printf '# Log\n\n## v1.1.0 - 2026-01-04\n\nthree\n\n## v1.0.1 - 2026-01-02\n\ntwo\n\n## v1.0.1 - 2026-01-01\n\ntwo again, by mistake\n' > CHANGELOG.md
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "THE BUG: duplicate deeper in the file => fail" 1 $?

out=$(./scripts/changelog-version.sh --check 2>&1 >/dev/null || true)
case "$out" in
  *"v1.0.1 at line(s): 7 11"*) ok "names the version and every line it sits on" ;;
  *) bad "duplicate report did not name both lines: $out" ;;
esac

# --next and --fix both derive "the next free version" from this file. Neither
# answer means anything while the file disagrees with itself, so it is fatal in
# every mode rather than check-only.
./scripts/changelog-version.sh --next >/dev/null 2>&1; is "--next refuses a self-contradicting log" 1 $?

# The hotfix valve still has to open — a guard that cannot be bypassed during an
# incident gets deleted instead of used.
SKIP_VERSION_CHECK=1 ./scripts/changelog-version.sh --check >/dev/null 2>&1; is "SKIP_VERSION_CHECK=1 still opens the valve" 0 $?

# One number written two ways is still one number. This is how areda-website hid
# a collision for weeks: `## v1.12.0 —` against `## [1.12.0] -`.
printf '# Log\n\n## v1.1.0 - 2026-01-04\n\nthree\n\n## [1.1.0] - 2026-01-02\n\nthree again, bracketed\n' > CHANGELOG.md
./scripts/changelog-version.sh --check >/dev/null 2>&1; is "cross-format duplicate is caught" 1 $?

# A suffixed header is skipped by _versions() rather than mis-read as X.Y.Z, so
# it must not be reported as colliding with the bare version.
printf '# Log\n\n## v1.2.0 - 2026-01-04\n\nrelease\n\n## v1.2.0-rc1 - 2026-01-02\n\ncandidate\n' > CHANGELOG.md
out=$(./scripts/changelog-version.sh --check 2>&1 >/dev/null || true)
case "$out" in
  *"DUPLICATE VERSIONS"*) bad "1.2.0-rc1 was mis-read as a duplicate of 1.2.0" ;;
  *) ok "a suffixed header is not mistaken for the bare version" ;;
esac

cp "$TMP/good.md" CHANGELOG.md
out=$(./scripts/changelog-version.sh --check 2>&1 >/dev/null || true)
case "$out" in
  *"DUPLICATE VERSIONS"*) bad "restored log still reported duplicates" ;;
  *) ok "restored log reports no duplicates" ;;
esac

echo "[cv-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
