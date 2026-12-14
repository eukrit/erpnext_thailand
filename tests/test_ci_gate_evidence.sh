#!/usr/bin/env bash
# test_ci_gate_evidence.sh — Regression guard for scripts/check-ci-status.sh.
#
# The defect this guards is "exits 0 on no evidence", which is invisible until
# it matters: a gate that reports green having verified nothing looks exactly
# like a gate that verified everything. Observed twice in one session on
# eukrit/fundermax PR #11 (2026-09-13), either of which would have admin-merged:
#
#   1. SKIPPED-ONLY COUNTED AS GREEN. The PR conflicted with main, so GitHub
#      could not build a merge ref and none of the five required pull_request
#      workflows ever fired. The only run was the Dependabot pull_request_target
#      job, which skipped. Output: "all checks green (0/1 success, 1 skipped)".
#   2. NO RUNS AT ALL COUNTED AS GREEN. Polled before Actions had registered
#      anything: "no CI runs found — assuming OK".
#
# Scenarios:
#   A. one completed run, conclusion=skipped          → MUST NOT exit 0 (defect 1)
#   B. zero runs, settle window elapsed               → MUST NOT exit 0 (defect 2)
#   C. required contexts declared, none ever reported → MUST NOT exit 0, and MUST
#      name the missing contexts + the DIRTY merge state as the cause
#   D. a genuine success                              → MUST exit 0
#   E. a genuine failure                              → MUST exit 1 (unchanged)
#   F. zero runs + --allow-no-checks                  → exit 0, but LOUDLY
#   G. runs register on the 2nd poll                  → MUST wait, then exit 0
#      (the settle window separating "too early" from "never")
#   H. --grace <n> accepted                           → MUST NOT be "unknown arg"
#      (auto-commit-and-merge.sh passes `--grace 60` in several repos; dropping
#      the flag would turn adoption into an exit-3 tooling error)
#   I. neither gh nor gcloud installed                → MUST exit 3, not 0
#   J. a skipped required check alongside a real pass → MUST exit 0 (the gate
#      must not cry wolf on legitimately-skipped checks)
#   Q. a merge commit with no runs of its own, whose merged PR's head passed
#      → MUST exit 0, reading the PR head (v7.7.0: no push-to-main re-runs)
#   R. a direct push with no runs and no merged PR → still exit 4
#
# HERMETIC: stubs gh/gcloud/git on PATH. No network, no GCP, no GitHub.
# Exit 0 = all scenarios pass. Exit 1 = a regression. Wired into scripts/verify.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/check-ci-status.sh"

if [ ! -f "$SCRIPT" ]; then
  echo "[ci-gate-test] FATAL: $SCRIPT not found" >&2
  exit 1
fi

FAILS=0
pass() { echo "  [PASS] $1"; }
fail() { echo "  [FAIL] $1" >&2; FAILS=$((FAILS+1)); }

WORK="$(mktemp -d 2>/dev/null || mktemp -d -t cigate)"
trap 'rm -rf "$WORK"' EXIT
BIN="$WORK/bin"
mkdir -p "$BIN"

SHA_FULL="bb573165abbf1234567890abcdef1234567890ab"

# ── stub git ────────────────────────────────────────────────────────────────
# Everything the script asks git for: the sha, the remote slug, the branch, and
# the default branch. Stubbed rather than run against a real repo so the result
# does not depend on the checkout the suite happens to run in.
cat > "$BIN/git" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "config --get")     echo "https://github.com/eukrit/fake-repo.git"; exit 0 ;;
  "rev-parse --abbrev-ref") echo "${FAKE_BRANCH:-feature/x}"; exit 0 ;;
  "rev-parse --verify")     echo "${FAKE_SHA:?}"; exit 0 ;;
  "symbolic-ref refs/remotes/origin/HEAD") echo "refs/remotes/origin/main"; exit 0 ;;
esac
case "$1" in
  rev-parse) echo "${FAKE_SHA:?}"; exit 0 ;;
esac
exit 0
STUB

# ── stub gh ─────────────────────────────────────────────────────────────────
# Driven entirely by env vars so each scenario configures it:
#   FAKE_RUNS       file of "<status>|<conclusion>|<url>|<name>" rows
#   FAKE_RUNS_2ND   file used from the 2nd `gh run list` call onward (scenario G)
#   FAKE_PROT       "none" (branch unprotected) | "unknown" (403/404) | a file of
#                   required context names
#   FAKE_CHECKRUNS  file of "<name>|<status>|<conclusion>" rows
#   FAKE_PR         file holding one "num|mergeable|mergeStateStatus|base" row,
#                   or unset for "no PR open"
#   FAKE_MERGED_PR  file holding one "num|head_sha|base" row: the merged PR whose
#                   merge commit is the sha under test (commits/<sha>/pulls)
#   FAKE_ONLY_SHA   when set, run list / check-runs answer only for that sha --
#                   so a gate reading the wrong commit sees nothing
cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
ALL="$*"
case "$ALL" in
  *"/pulls"*)
    [ -n "${FAKE_MERGED_PR:-}" ] && [ -f "$FAKE_MERGED_PR" ] && cat "$FAKE_MERGED_PR"
    exit 0 ;;
  *"run list"*)
    if [ -n "${FAKE_ONLY_SHA:-}" ] && [[ "$ALL" != *"$FAKE_ONLY_SHA"* ]]; then exit 0; fi
    n=0
    [ -n "${RUNLIST_COUNTER:-}" ] && { n=$(cat "$RUNLIST_COUNTER" 2>/dev/null || echo 0); echo $((n+1)) > "$RUNLIST_COUNTER"; }
    if [ "$n" -ge 1 ] && [ -n "${FAKE_RUNS_2ND:-}" ]; then cat "$FAKE_RUNS_2ND"; exit 0; fi
    [ -n "${FAKE_RUNS:-}" ] && [ -f "$FAKE_RUNS" ] && cat "$FAKE_RUNS"
    exit 0 ;;
  *"/protection"*)
    case "${FAKE_PROT:-unknown}" in
      none)    echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
      unknown) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
      *)       cat "$FAKE_PROT"; exit 0 ;;
    esac ;;
  *"/check-runs"*)
    if [ -n "${FAKE_ONLY_SHA:-}" ] && [[ "$ALL" != *"$FAKE_ONLY_SHA"* ]]; then exit 0; fi
    [ -n "${FAKE_CHECKRUNS:-}" ] && [ -f "$FAKE_CHECKRUNS" ] && cat "$FAKE_CHECKRUNS"
    exit 0 ;;
  *"/status"*) exit 0 ;;
  *"pr view"*)
    [ -n "${FAKE_PR:-}" ] && [ -f "$FAKE_PR" ] && { cat "$FAKE_PR"; exit 0; }
    echo "no pull requests found" >&2; exit 1 ;;
esac
exit 0
STUB

# ── stub gcloud ─────────────────────────────────────────────────────────────
#   FAKE_GCB           file of TAB-separated
#                      "status<TAB>id<TAB>logUrl<TAB>COMMIT_SHA<TAB>SHORT_SHA",
#                      returned at any --limit: a build inside the shallow window.
#   FAKE_GCB_DEEP      same shape, returned ONLY when --limit >= FAKE_GCB_DEEP_AT.
#                      Stands in for a build that has aged out of the shallow
#                      window and is reachable only by the verdict-time rescan —
#                      the eukrit/go-sales-orders 24aa14f shape, where a SUCCESS
#                      deploy build 64 days old read as "never reported".
#   FAKE_GCB_DEEP_AT   that threshold (default 5000, the GCB_DEEP_SCAN_LIMIT).
#   GCB_LIMIT_LOG      file; every --limit the gate asked for, one per line.
cat > "$BIN/gcloud" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"builds list"*)
    lim=""
    for a in "$@"; do case "$a" in --limit=*) lim="${a#--limit=}" ;; esac; done
    [ -n "${GCB_LIMIT_LOG:-}" ] && echo "$lim" >> "$GCB_LIMIT_LOG"
    [ -n "${FAKE_GCB:-}" ] && [ -f "$FAKE_GCB" ] && cat "$FAKE_GCB"
    if [ -n "${FAKE_GCB_DEEP:-}" ] && [ -f "${FAKE_GCB_DEEP:-}" ] && [ -n "$lim" ] \
       && [ "$lim" -ge "${FAKE_GCB_DEEP_AT:-5000}" ] 2>/dev/null; then
      cat "$FAKE_GCB_DEEP"
    fi
    exit 0 ;;
esac
exit 0
STUB

chmod +x "$BIN/git" "$BIN/gh" "$BIN/gcloud"

# run_gate <extra script args...>  → echoes the exit code; output in $WORK/out.log
run_gate() {
  ( cd "$WORK" && PATH="$BIN:$PATH" FAKE_SHA="$SHA_FULL" \
      bash "$SCRIPT" "$SHA_FULL" "$@" >"$WORK/out.log" 2>&1 )
  echo $?
}

: > "$WORK/empty"

echo "[ci-gate-test] scenario A — a single skipped run is NOT green (defect 1)"
printf 'completed|skipped||dependabot-auto-merge\n' > "$WORK/runs_skipped"
rc=$(FAKE_RUNS="$WORK/runs_skipped" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" != "0" ] && grep -qi "zero successes is not green" "$WORK/out.log"; then
  pass "refused a skipped-only result (rc=$rc)"
else
  fail "expected a non-zero refusal; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario B — no runs at all is NOT green (defect 2)"
rc=$(FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "4" ] && grep -qi "no CI run ever reported" "$WORK/out.log"; then
  pass "refused an empty result set with exit 4"
else
  fail "expected exit 4 for zero evidence; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario C — a required check that never reported blocks, and names the cause"
printf 'verify\nsemgrep\ntrivy-fs\nbuild-check\nopt-in-gate\n' > "$WORK/prot"
printf 'dependabot-auto-merge|completed|skipped\n'             > "$WORK/checkruns"
printf '11|CONFLICTING|DIRTY|main\n'                           > "$WORK/pr"
rc=$(FAKE_RUNS="$WORK/runs_skipped" FAKE_PROT="$WORK/prot" \
     FAKE_CHECKRUNS="$WORK/checkruns" FAKE_PR="$WORK/pr" run_gate --settle 0 --poll 1)
if [ "$rc" = "4" ] \
   && grep -q "5 of 5 required status check(s) never reported" "$WORK/out.log" \
   && grep -q "verify: NEVER REPORTED" "$WORK/out.log" \
   && grep -q "THIS IS THE CAUSE" "$WORK/out.log"; then
  pass "blocked on 5 unreported required checks and reported the merge conflict as the cause"
else
  fail "expected exit 4 naming the missing contexts + DIRTY state; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario D — a genuine success is green"
printf 'completed|success|https://gh/run/1|verify\n' > "$WORK/runs_ok"
printf 'verify|completed|success\n'                  > "$WORK/checkruns_ok"
rc=$(FAKE_RUNS="$WORK/runs_ok" FAKE_PROT="$WORK/prot_one" FAKE_CHECKRUNS="$WORK/checkruns_ok" \
     run_gate --settle 0 --poll 1)
printf 'verify\n' > "$WORK/prot_one"
rc=$(FAKE_RUNS="$WORK/runs_ok" FAKE_PROT="$WORK/prot_one" FAKE_CHECKRUNS="$WORK/checkruns_ok" \
     run_gate --settle 0 --poll 1)
if [ "$rc" = "0" ] && grep -qi "required check(s) satisfied" "$WORK/out.log"; then
  pass "passed on a real success with its required context satisfied"
else
  fail "expected exit 0; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario E — a genuine failure still fails"
printf 'completed|failure|https://gh/run/2|verify\n' > "$WORK/runs_bad"
rc=$(FAKE_RUNS="$WORK/runs_bad" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "1" ] && grep -qi "FAILED" "$WORK/out.log"; then
  pass "failed closed on a failing run (rc=1)"
else
  fail "expected exit 1; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario F — --allow-no-checks still passes, but loudly"
rc=$(FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1 --allow-no-checks)
if [ "$rc" = "0" ] && grep -q "PASSING WITH NO EVIDENCE" "$WORK/out.log"; then
  pass "escape hatch works and announces itself"
else
  fail "expected a loud exit 0; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario G — settle window waits for late-registering runs"
: > "$WORK/counter"
rc=$( ( cd "$WORK" && PATH="$BIN:$PATH" FAKE_SHA="$SHA_FULL" \
        FAKE_RUNS="$WORK/empty" FAKE_RUNS_2ND="$WORK/runs_ok" \
        RUNLIST_COUNTER="$WORK/counter" FAKE_PROT=none \
        bash "$SCRIPT" "$SHA_FULL" --settle 30 --poll 1 >"$WORK/out.log" 2>&1 ); echo $? )
if [ "$rc" = "0" ] && grep -qi "settle window" "$WORK/out.log"; then
  pass "waited inside the settle window instead of concluding at t=0"
else
  fail "expected a wait then exit 0; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario H — --grace is accepted (auto-commit-and-merge.sh passes it)"
rc=$(FAKE_RUNS="$WORK/runs_ok" FAKE_PROT=none run_gate --grace 0 --poll 1)
if [ "$rc" = "0" ] && ! grep -qi "unknown arg" "$WORK/out.log"; then
  pass "--grace accepted as a --settle alias"
else
  fail "expected --grace to be accepted; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario I — no observers installed is exit 3, never 0"
# PATH must contain NEITHER gh NOR gcloud, and trimming to "/usr/bin:/bin" does
# not achieve that: on the GitHub-hosted Ubuntu runner `gh` IS /usr/bin/gh, so
# that spelling passed on a Windows dev box and failed in CI (the gate found gh,
# probed, saw nothing and correctly returned 4). So build a PATH of ONLY shims.
#
# The shims are bash WRAPPERS that exec the real tool by absolute path, not
# copies or symlinks: on Git Bash a copied binary cannot find its msys DLLs and
# `ln -s` degrades to a copy, so both break off-Linux. bash is invoked by
# absolute path for the same reason — it is not on the trimmed PATH.
NOBIN="$WORK/nobin"; mkdir -p "$NOBIN"
BASH_BIN="$(command -v bash)"
cp "$BIN/git" "$NOBIN/git"
for _t in awk sed grep date mktemp cut tr wc sleep rm; do
  _p="$(command -v "$_t" 2>/dev/null)" || continue
  [ -n "$_p" ] || continue
  printf '#!%s\nexec "%s" "$@"\n' "$BASH_BIN" "$_p" > "$NOBIN/$_t"
  chmod +x "$NOBIN/$_t"
done
# Assert the premise before asserting the behaviour: if either observer is still
# reachable the scenario proves nothing, and must say so rather than pass.
_leak=$( PATH="$NOBIN" command -v gh 2>/dev/null; PATH="$NOBIN" command -v gcloud 2>/dev/null )
if [ -n "$_leak" ]; then
  fail "scenario I premise broken — still reachable on the trimmed PATH: $_leak"
else
  rc=$( ( cd "$WORK" && PATH="$NOBIN" FAKE_SHA="$SHA_FULL" \
          "$BASH_BIN" "$SCRIPT" "$SHA_FULL" --settle 0 --poll 1 >"$WORK/out.log" 2>&1 ); echo $? )
  if [ "$rc" = "3" ] && grep -qi "cannot run" "$WORK/out.log"; then
    pass "reported a capability failure instead of green"
  else
    fail "expected exit 3 with no gh and no gcloud; rc=$rc"
    sed 's/^/      /' "$WORK/out.log" >&2
  fi
fi

echo "[ci-gate-test] scenario J — a legitimately skipped required check does not cry wolf"
printf 'verify\nopt-in-gate\n'                                        > "$WORK/prot_two"
printf 'verify|completed|success\nopt-in-gate|completed|skipped\n'    > "$WORK/checkruns_mix"
rc=$(FAKE_RUNS="$WORK/runs_ok" FAKE_PROT="$WORK/prot_two" FAKE_CHECKRUNS="$WORK/checkruns_mix" \
     run_gate --settle 0 --poll 1)
if [ "$rc" = "0" ] && grep -q "opt-in-gate: skipped/neutral" "$WORK/out.log"; then
  pass "passed on 1 real success + 1 skipped required check, and said so"
else
  fail "expected exit 0 with the skip reported; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

# ── K–O: the two scan depths ────────────────────────────────────────────────
# A 100-build window is seven hours in asia-southeast1, so "no Cloud Build run
# for this commit" and "its build scrolled out of the window" were the same
# observation. These pin the escalation that separates them.

echo "[ci-gate-test] scenario K — a build outside the shallow window is recovered at verdict time"
printf 'SUCCESS\t113d1b51\thttps://example.invalid/log\t%s\tbb57316\n' "$SHA_FULL" > "$WORK/gcb_deep_ok"
: > "$WORK/limits_k"
rc=$(GCB_REGIONS=asia-southeast1 GCB_LIMIT_LOG="$WORK/limits_k" \
     FAKE_GCB_DEEP="$WORK/gcb_deep_ok" FAKE_GCB_DEEP_AT=5000 \
     FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "0" ] && grep -q "rescanning 5000 deep" "$WORK/out.log" \
   && grep -q "all checks green" "$WORK/out.log" \
   && grep -qx "300" "$WORK/limits_k" && grep -qx "5000" "$WORK/limits_k"; then
  pass "recovered an aged-out Cloud Build run and went green (rc=0)"
else
  fail "expected exit 0 via the deep rescan; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario L — a FAILED build the shallow window missed fails the gate, not INCONCLUSIVE"
printf 'FAILURE\tdeadbeef\thttps://example.invalid/log\t%s\tbb57316\n' "$SHA_FULL" > "$WORK/gcb_deep_bad"
rc=$(GCB_REGIONS=asia-southeast1 FAKE_GCB_DEEP="$WORK/gcb_deep_bad" FAKE_GCB_DEEP_AT=5000 \
     FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "1" ] && grep -q "GCB deadbeef" "$WORK/out.log"; then
  pass "surfaced an aged-out FAILED build as a failure (rc=1)"
else
  fail "expected exit 1 naming the failed build; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario M — GCB_DEEP_SCAN=0 turns the rescan off"
: > "$WORK/limits_m"
rc=$(GCB_REGIONS=asia-southeast1 GCB_DEEP_SCAN=0 GCB_LIMIT_LOG="$WORK/limits_m" \
     FAKE_GCB_DEEP="$WORK/gcb_deep_ok" FAKE_GCB_DEEP_AT=5000 \
     FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "4" ] && ! grep -q "rescanning" "$WORK/out.log" \
   && ! grep -qx "5000" "$WORK/limits_m"; then
  pass "stayed INCONCLUSIVE with no deep scan attempted (rc=4)"
else
  fail "expected exit 4 and no rescan; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario N — an explicit GCB_SCAN_LIMIT is honoured exactly, and suppresses the rescan"
: > "$WORK/limits_n"
rc=$(GCB_REGIONS=asia-southeast1 GCB_SCAN_LIMIT=42 GCB_LIMIT_LOG="$WORK/limits_n" \
     FAKE_GCB_DEEP="$WORK/gcb_deep_ok" FAKE_GCB_DEEP_AT=5000 \
     FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "4" ] && grep -qx "42" "$WORK/limits_n" \
   && [ "$(sort -u "$WORK/limits_n" | grep -c .)" = "1" ] \
   && ! grep -q "rescanning" "$WORK/out.log"; then
  pass "used the caller's depth and nothing else (rc=4)"
else
  fail "expected exit 4 at limit 42 only; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario O — the deep rescan happens exactly once, never in a loop"
: > "$WORK/limits_o"
rc=$(GCB_REGIONS=asia-southeast1 GCB_LIMIT_LOG="$WORK/limits_o" \
     FAKE_GCB_DEEP="$WORK/gcb_deep_ok" FAKE_GCB_DEEP_AT=99999 \
     FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "4" ] && [ "$(grep -c 'rescanning' "$WORK/out.log")" = "1" ] \
   && [ "$(grep -cx '5000' "$WORK/limits_o")" = "1" ]; then
  pass "escalated once, then concluded instead of rescanning every poll (rc=4)"
else
  fail "expected exactly one rescan then exit 4; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario P - GCB_SCAN_LIMIT= (empty) counts as unset, so the rescan still fires"
: > "$WORK/limits_p"
rc=$(GCB_REGIONS=asia-southeast1 GCB_SCAN_LIMIT= GCB_LIMIT_LOG="$WORK/limits_p"      FAKE_GCB_DEEP="$WORK/gcb_deep_ok" FAKE_GCB_DEEP_AT=5000      FAKE_RUNS="$WORK/empty" FAKE_PROT=none run_gate --settle 0 --poll 1)
if [ "$rc" = "0" ] && grep -qx "300" "$WORK/limits_p" && grep -qx "5000" "$WORK/limits_p"; then
  pass "an empty limit fell back to the default and still escalated (rc=0)"
else
  fail "expected exit 0 at the default depth then a rescan; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario Q - a merge commit reads its merged PR's head checks (v7.7.0)"
HEAD_SHA="cc11223344556677889900aabbccddeeff001122"
printf '42|%s|main
' "$HEAD_SHA" > "$WORK/merged_pr"
rc=$(FAKE_MERGED_PR="$WORK/merged_pr" FAKE_ONLY_SHA="$HEAD_SHA"      FAKE_RUNS="$WORK/runs_ok" FAKE_PROT="$WORK/prot_one" FAKE_CHECKRUNS="$WORK/checkruns_ok"      run_gate --settle 0 --poll 1)
if [ "$rc" = "0" ] && grep -q "merge commit of PR #42" "$WORK/out.log"    && grep -qi "required check(s) satisfied" "$WORK/out.log"; then
  pass "gated the merge commit on PR #42's head checks (rc=0)"
else
  fail "expected exit 0 via the merged PR's head; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo "[ci-gate-test] scenario R - a direct push with no runs and no merged PR is still exit 4"
rc=$(FAKE_ONLY_SHA="$HEAD_SHA"      FAKE_RUNS="$WORK/runs_ok" FAKE_PROT="$WORK/prot_one" FAKE_CHECKRUNS="$WORK/checkruns_ok"      run_gate --settle 0 --poll 1)
if [ "$rc" = "4" ] && ! grep -q "merge commit of PR" "$WORK/out.log"; then
  pass "no merged PR, so no borrowed evidence (rc=4)"
else
  fail "expected exit 4 for a commit with no evidence of its own; rc=$rc"
  sed 's/^/      /' "$WORK/out.log" >&2
fi

echo ""
if [ "$FAILS" -eq 0 ]; then
  echo "[ci-gate-test] OK — all 18 scenarios passed."
  exit 0
else
  echo "[ci-gate-test] FAILED — $FAILS scenario(s) regressed." >&2
  exit 1
fi
