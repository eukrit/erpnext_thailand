#!/usr/bin/env bash
# autocommit-conflict-gate-test.sh — regression tests for the conflict gate in
# scripts/auto-commit-and-merge.sh: the SHIP PATH that calls
# scripts/check-conflict-markers.sh (or its inline fallback, case 7).
# Ported from gocorp1/leka-projects tests/test_autocommit_conflict_gate.sh, where
# the gate was written; it was lost there when the template's ungated script
# replaced the repo's copy (leka-projects #1597, 2026-11-26).
#
# WHY THIS EXISTS
# ---------------
# The guard added in v1.601.0 (PR #578) had two layers and markers still reached
# main on 2026-08-13 (65aa23d, squashed as 9a846cf / PR #581): nine marker lines
# in docs/build-summary.html, served publicly at
# gateway.goco.bz/leka-projects/docs/build-summary.html.
#
# The reflog entry is `commit (merge): chore: auto-commit (49 file(s): ...)` —
# auto-commit-and-merge.sh's own `git commit` completed a conflicted merge it did
# not start. Both layers missed it for the same structural reason:
#
#   * the mid-merge gate ran ONCE, at the top of the script. The Stop hook is
#     async, so the session kept working while the hook ran; the conflicted
#     `git merge origin/main` appeared AFTER the gate had already passed on a
#     clean tree. `git add -A` then staged the marker-laden content (which also
#     clears the unmerged index entries) and `git commit` recorded a merge.
#   * check-conflict-markers.sh is wired into verify.sh only, and verify.sh runs
#     minutes before the commit — same stale-snapshot problem — and is skipped
#     entirely on the no-verify.sh fallback path.
#
# So every case below asserts the same thing: NOTHING WAS COMMITTED. Not "the
# markers were reported" — a report the ship path ignores is what shipped #581.
#
# Each case builds a throwaway git repo under $TMPDIR. Nothing is written into
# this working tree: a tracked fixture containing real conflict markers would
# trip the guard against leka-projects itself on every verify.sh run.
#
# Usage: bash tests/test_autocommit_conflict_gate.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Overridable so the test can be pointed at an older copy of the ship path — the
# only way to show it actually reproduces the regression rather than passing
# vacuously. Cases 1-5 and 7 fail against the ungated v7.6.4 script; 6 and 8 pass.
#   git show template-v7.6.4:scripts/auto-commit-and-merge.sh > /tmp/old-ship.sh
#   SHIP_UNDER_TEST=/tmp/old-ship.sh bash tests/test_autocommit_conflict_gate.sh
SHIP="${SHIP_UNDER_TEST:-$REPO_ROOT/scripts/auto-commit-and-merge.sh}"
GUARD="${GUARD_UNDER_TEST:-$REPO_ROOT/scripts/check-conflict-markers.sh}"
PASSED=0
FAILED=0

ok()  { PASSED=$((PASSED+1)); echo "  [ok]   $1"; }
bad() { FAILED=$((FAILED+1)); echo "  [FAIL] $1"; }

# Markers built at runtime so this file never matches itself.
rep() { printf "%${2}s" | tr ' ' "$1"; }
OURS="$(rep '<' 7)"
SEP="$(rep '=' 7)"
THEIRS="$(rep '>' 7)"

conflicted_summary() {  # a docs/build-summary.html in the #581 shape
  { printf '<html><body>\n'
    printf '<h1>Build Summary</h1>\n'
    printf '%s HEAD\n' "$OURS"
    printf '<div class="card">Latest build 1.596.0</div>\n'
    printf '%s\n' "$SEP"
    printf '<div class="card">Latest build 1.604.0</div>\n'
    printf '%s origin/main\n' "$THEIRS"
    printf '</body></html>\n'
  } > docs/build-summary.html
}

# A scratch repo the ship script will accept: folder basename must match the
# origin remote basename (its Rule 5 repo-mapping check), and it needs a
# verify.sh that reports zero failures — the point being that the gate must hold
# WITHOUT help from verify.sh. $1 = extra shell run inside the stub verify.sh,
# which is where a "background job" gets to mutate the tree mid-run.
make_repo() {
  local root="$1" verify_body="${2:-}"
  local dir="$root/leka-projects"
  mkdir -p "$dir/docs" "$dir/scripts"
  cd "$dir" || exit 99
  git init -q -b main .
  git config user.email t@t.local
  git config user.name test
  git config commit.gpgsign false
  git config core.autocrlf false
  git remote add origin "https://example.invalid/gocorp1/leka-projects.git"
  cp "$SHIP" scripts/auto-commit-and-merge.sh
  [ "${NO_GUARD:-0}" = "1" ] || cp "$GUARD" scripts/check-conflict-markers.sh
  # The script is opt-IN (Rule 5): without the marker it exits 0 before any gate,
  # and every case would "pass" or "fail" for the wrong reason.
  mkdir -p .claude && printf 'test\n' > .claude/autocommit.opt-in

  {
    printf '#!/usr/bin/env bash\n'
    printf '# stub verify.sh — always reports zero failures.\n'
    printf 'set -uo pipefail\n'
    printf '%s\n' "$verify_body"
    printf 'cat > verify-report.json <<EOF\n'
    printf '{ "pass": 1, "warn": 0, "fail": 0, "total": 1 }\n'
    printf 'EOF\n'
    printf 'echo "[stub verify] PASS"\n'
    printf 'exit 0\n'
  } > verify.sh
  chmod +x verify.sh
  printf 'verify-report.json\n' > .gitignore

  printf '<html><body><h1>Build Summary</h1>\n<div class="card">Latest build 1.590.0</div>\n</body></html>\n' > docs/build-summary.html
  printf '# Build Log\n\n## [1.590.0]\n' > BUILD_LOG.md
  git add -A >/dev/null 2>&1
  git commit -qm "base" >/dev/null 2>&1
}

# Every case reports "<exit code>|<head before>|<head after>|<commit count delta>".
run_ship() {
  local out rc=0 before after n_before n_after
  before="$(git rev-parse HEAD)"
  n_before="$(git rev-list --count HEAD)"
  out="$(bash scripts/auto-commit-and-merge.sh --no-push -m "test commit" 2>&1)" || rc=$?
  after="$(git rev-parse HEAD)"
  n_after="$(git rev-list --count HEAD)"
  printf '%s\n' "$out" > .ship-output.txt
  echo "$rc|$before|$after|$((n_after - n_before))"
}

expect_blocked() {  # $1 = label, $2 = result
  local label="$1" r="$2"
  local rc="${r%%|*}" rest="${r#*|}"
  local before="${rest%%|*}"; rest="${rest#*|}"
  local after="${rest%%|*}"; local delta="${rest##*|}"
  if [ "$rc" != "0" ] && [ "$before" = "$after" ] && [ "$delta" = "0" ]; then
    ok "$label — blocked (rc=$rc, HEAD unmoved)"
  else
    bad "$label — wanted non-zero rc and an unmoved HEAD, got rc=$rc delta=$delta ($before -> $after)"
  fi
}

expect_committed() {  # $1 = label, $2 = result
  local label="$1" r="$2"
  local rc="${r%%|*}" rest="${r#*|}"
  local before="${rest%%|*}"; rest="${rest#*|}"
  local after="${rest%%|*}"; local delta="${rest##*|}"
  if [ "$rc" = "0" ] && [ "$before" != "$after" ] && [ "$delta" = "1" ]; then
    ok "$label — committed normally"
  else
    bad "$label — wanted rc=0 and exactly one new commit, got rc=$rc delta=$delta"
  fi
}

echo "== auto-commit-and-merge.sh conflict gate =="

# 1. THE #581 SHAPE. The tree is clean when the hook fires; the conflicted
#    `git merge` appears DURING verify.sh, exactly as the session's still-running
#    work did on 2026-08-13. A gate that only runs at the top of the script
#    passes here, `git add -A` stages the markers, and `git commit` writes a
#    merge commit. Nothing may be committed.
case_toctou() {
  local root; root="$(mktemp -d)"
  (
    make_repo "$root" 'git merge --no-edit other >/dev/null 2>&1 || true'
    # Divergent edits to the same generated file on two branches.
    git checkout -q -b other
    printf '<html><body><h1>Build Summary</h1>\n<div class="card">Latest build 1.604.0</div>\n</body></html>\n' > docs/build-summary.html
    git commit -qam "other side" >/dev/null 2>&1
    git checkout -q main
    printf '<html><body><h1>Build Summary</h1>\n<div class="card">Latest build 1.596.0</div>\n</body></html>\n' > docs/build-summary.html
    git commit -qam "our side" >/dev/null 2>&1
    # Real work waiting to be shipped; tree is otherwise clean and mergeable.
    printf 'report body\n' > docs/report.html
    run_ship
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_blocked "merge conflicts DURING verify.sh (PR #581 shape)" "$(case_toctou)"

# 2. Same race, but the background job also runs `git add -A`, so by the time the
#    ship path looks there are no unmerged index entries left — only MERGE_HEAD.
#    This is the state `git add` leaves behind, and the state the original gate
#    would have had to catch to stop #581.
case_staged_conflict() {
  local root; root="$(mktemp -d)"
  (
    make_repo "$root" 'git merge --no-edit other >/dev/null 2>&1 || true; git add -A >/dev/null 2>&1'
    git checkout -q -b other
    printf '<html><body><h1>Build Summary</h1>\n<div class="card">Latest build 1.604.0</div>\n</body></html>\n' > docs/build-summary.html
    git commit -qam "other side" >/dev/null 2>&1
    git checkout -q main
    printf '<html><body><h1>Build Summary</h1>\n<div class="card">Latest build 1.596.0</div>\n</body></html>\n' > docs/build-summary.html
    git commit -qam "our side" >/dev/null 2>&1
    printf 'report body\n' > docs/report.html
    run_ship
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_blocked "conflict already \`git add\`-ed, only MERGE_HEAD left" "$(case_staged_conflict)"

# 3. Markers committed by an EARLIER commit on the branch (#569/#575 shape):
#    resolution "finished", no MERGE_HEAD to find, content still broken. The
#    working tree carries unrelated new work, so the ship path has something to
#    commit — and must refuse, because the commit would carry the markers along.
case_markers_in_head() {
  local root; root="$(mktemp -d)"
  (
    make_repo "$root"
    conflicted_summary
    git commit -qam "hand-resolved merge (markers left inside)" >/dev/null 2>&1
    printf 'report body\n' > docs/report.html
    run_ship
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_blocked "markers inherited from an earlier commit" "$(case_markers_in_head)"

# 4. Markers in HEAD and a CLEAN working tree. The old script exited 0 here
#    ("nothing to commit") and left a corrupt commit sitting on the branch for
#    the next run to push. It must fail loudly instead.
case_markers_clean_tree() {
  local root; root="$(mktemp -d)"
  (
    make_repo "$root"
    conflicted_summary
    git commit -qam "hand-resolved merge (markers left inside)" >/dev/null 2>&1
    run_ship
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_blocked "markers in HEAD, clean tree (no silent exit 0)" "$(case_markers_clean_tree)"

# 5. Markers in a file that is NOT part of a scoped --paths commit are still
#    blocked: the commit inherits every other path in the index, markers included.
case_scoped_paths() {
  local root; root="$(mktemp -d)"
  (
    make_repo "$root"
    conflicted_summary
    git commit -qam "hand-resolved merge (markers left inside)" >/dev/null 2>&1
    printf 'report body\n' > docs/report.html
    local out rc=0 before after
    before="$(git rev-parse HEAD)"
    out="$(bash scripts/auto-commit-and-merge.sh --no-push -m "scoped" --paths docs/report.html 2>&1)" || rc=$?
    after="$(git rev-parse HEAD)"
    echo "$rc|$before|$after|0"
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_blocked "scoped --paths commit with markers elsewhere in the index" "$(case_scoped_paths)"

# 6. CONTROL. A clean tree with ordinary work must still ship. A gate that blocks
#    everything gets deleted within a week and then protects nothing.
case_clean() {
  local root; root="$(mktemp -d)"
  (
    make_repo "$root"
    printf 'report body\n' > docs/report.html
    run_ship
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_committed "clean tree with real work still commits" "$(case_clean)"

# 7. A repo that took the ship script without scripts/check-conflict-markers.sh
#    is still gated, by the inline fallback, not silently skipped.
case_no_guard() {
  local root; root="$(mktemp -d)"
  (
    NO_GUARD=1 make_repo "$root"
    conflicted_summary
    git commit -qam "hand-resolved merge (markers left inside)" >/dev/null 2>&1
    printf 'report body\n' > docs/report.html
    run_ship
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_blocked "no guard script: inline fallback still blocks" "$(case_no_guard)"

# 8. Control for 7: the fallback does not block ordinary work.
case_no_guard_clean() {
  local root; root="$(mktemp -d)"
  (
    NO_GUARD=1 make_repo "$root"
    printf 'report body\n' > docs/report.html
    run_ship
  )
  rm -rf "$root" 2>/dev/null || true
}
expect_committed "no guard script: clean work still commits" "$(case_no_guard_clean)"

echo ""
echo "passed: $PASSED  failed: $FAILED"
[ "$FAILED" -eq 0 ] || exit 1
