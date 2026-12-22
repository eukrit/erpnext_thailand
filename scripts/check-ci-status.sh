#!/usr/bin/env bash
# check-ci-status.sh — CI/CD gate. Polls Cloud Build + GitHub Actions for a
# specific commit and returns once everything is green, or aborts on failure.
#
# Used by auto-commit-and-merge.sh between push and admin-merge so a failing
# build cannot be silently shipped.
#
# Usage:
#   ./scripts/check-ci-status.sh [<commit-sha>] [--max-wait <s>] [--poll <s>]
#                                [--settle <s>] [--allow-no-checks]
#
# Defaults:
#   commit-sha   = HEAD (resolved to the full 40-char sha — gh's --commit filter
#                  matches only full shas, so an unresolved short sha would find
#                  zero runs and pass the gate vacuously)
#   --max-wait   = 600  (10 minutes) — cap on waiting for RUNNING checks
#   --poll       = 10   (seconds between polls)
#   --settle     = 60   (seconds a commit is given to REGISTER any check at all
#                        before "nothing ran" is believed. GitHub Actions
#                        routinely takes 30-60s to create the first run, so a
#                        gate that concludes at t=0 is reading its own latency.)
#   --grace <s>  = alias of --settle, kept because auto-commit-and-merge.sh in
#                  several repos passes `--grace 60` after creating a PR.
#   --allow-no-checks → report green even with NO evidence. Loud, opt-in, and
#                  the only way this gate exits 0 without a single success.
#
# Exit codes:
#   0  = at least one check SUCCEEDED and nothing failed or is outstanding
#   1  = at least one check failed
#   2  = checks still in progress after --max-wait (timeout)
#   3  = the gate could not run (no commit sha; or neither gh nor gcloud present)
#   4  = INCONCLUSIVE — nothing ever reported, or the only conclusions were
#        skipped/neutral, or a REQUIRED status check never reported. The gate
#        has no evidence the commit is good.
#
# Environment:
#   GCB_REGIONS            space-separated Cloud Build regions to search.
#                          Default: "asia-southeast1 us-central1 global".
#                          Cloud Build is regional — a region you leave out is a
#                          region whose failures this gate cannot see.
#   GCB_SCAN_LIMIT         newest builds scanned per region while polling
#                          (default 300). Setting it explicitly also turns OFF
#                          the verdict-time rescan below: an explicit depth is
#                          honoured exactly as given.
#   GCB_DEEP_SCAN_LIMIT    depth of the single rescan made at verdict time when
#                          no Cloud Build run was found and the gate is about to
#                          block (default 5000). See WHY TWO SCAN DEPTHS below.
#   GCB_DEEP_SCAN          0 turns that rescan off.
#   CI_REQUIRED_CONTEXTS   comma/space-separated required check names, used
#                          INSTEAD of reading branch protection. For repos where
#                          the token cannot read the protection API (that call
#                          needs admin) but the required set is known.
#   CI_SETTLE_SECONDS      default for --settle.
#   CI_FOLLOW_MERGED_PR    1 (default): a merge commit of a merged PR is gated
#                          on that PR's head checks (see v7.7.0 below); 0 = off.
#
# ---------------------------------------------------------------------------
# WHY THE DEFAULT IS FAIL-CLOSED (changed 2026-09-14)
#
# This gate used to exit 0 whenever it had nothing to look at. Two shapes of
# that, both observed in one session on eukrit/fundermax PR #11 (2026-09-13),
# either of which would have admin-merged on a gate that verified nothing:
#
#   1. SKIPPED-ONLY COUNTED AS GREEN. The PR conflicted with main, so GitHub
#      could not build a merge ref and none of the five required pull_request
#      workflows (verify, semgrep, trivy-fs, build-check, opt-in-gate) ever
#      fired. The only run was the Dependabot pull_request_target job, which
#      skipped. Output: "all checks green (0/1 success, 1 skipped/neutral)".
#      Zero successes is not green.
#
#   2. NO RUNS AT ALL COUNTED AS GREEN. Polled immediately after the push,
#      before Actions had registered anything: "no CI runs found — assuming OK".
#      That is the gate measuring its own latency and calling it a pass.
#
# So: an absence of evidence is now `4 INCONCLUSIVE`, not `0 OK`, and the
# script waits --settle seconds before believing an absence at all.
#
# The old lenient default existed for a real reason, which is preserved rather
# than discarded: a Cloud Build trigger scoped with includedFiles legitimately
# produces no build for a commit touching none of them. That is why the rule is
# "at least one success somewhere", not "every configured pipeline must run" —
# a green GitHub Actions run satisfies the gate on a commit that correctly
# triggered no Cloud Build. Repos with genuinely zero CI pass --allow-no-checks,
# which now says so loudly instead of being the silent default.
#
# REQUIRED CONTEXTS ARE THE AUTHORITY WHERE THEY EXIST. Counting whatever
# happened to run cannot notice a required check that never fired — which is
# exactly defect 1. When branch protection on the base branch declares required
# contexts, each one must report a success of its own; a required context that
# never reported blocks the merge and names the PR's mergeable state as the
# likely reason (CONFLICTING/DIRTY is why they never ran).
#
# WHY TWO SCAN DEPTHS (added 2026-11-25)
#
# probe_gcb_builds fetches a bounded window of recent builds and matches in awk,
# because --filter is client-side and far too slow to poll with (see the note on
# that function). But that window is really a TIME window, and how much time it
# buys depends entirely on how busy the region is. Measured on ai-agents-go,
# 2026-11-25, newest N builds per region:
#
#   asia-southeast1    100 ->   7 hours     9s     (122 of the 131 triggers)
#                      300 ->  1.4 days    12s
#                     1000 ->    4 days    26s
#                     2000 ->   11 days    40s
#   us-central1        100 ->    9 days    15s
#   global             100 ->  4.5 months  10s
#
# That is ~9s of gcloud startup plus ~15ms per build - and the old default of
# 100 was a SEVEN HOUR window in the one region nearly everything builds in. A
# commit whose build has aged out of that window is indistinguishable, to this
# gate, from a commit that was never built. That is how commit 24aa14f of
# eukrit/go-sales-orders had its asia-southeast1 deploy build (113d1b51,
# SUCCESS) read as "never reported", with a GitHub-only pair of runs reported as
# the whole truth.
#
# No single depth serves both callers. The polling path gates a commit pushed
# seconds ago and re-runs probe_gcb_builds on every iteration, so it has to stay
# cheap. A retry the next morning - --gate-only, or a Rule 35 CI-fix wake-up on
# a PR that sat overnight - is already outside a 7-hour window on its first
# poll. Hence a shallow window while polling, and ONE deep rescan at verdict
# time: after the settle window, when nothing is polling any more and the
# verdict is about to block a merge. Depth is affordable exactly where it has
# stopped being on a hot path. Once escalated the deeper window is kept for the
# rest of the run, so a build found at depth does not vanish from the next poll.
#
# What the rescan does NOT do is satisfy a required status check. Required
# contexts are evaluated from GitHub check-runs and commit statuses alone
# (evaluate_required), because those are what GitHub itself merges on. A Cloud
# Build run recovered by the rescan adds evidence, and can turn a silent absence
# into a named FAILURE (exit 1) - but a required context that never reported
# still blocks, correctly, because GitHub blocks on it too.
#
# Required tools: gh (GitHub CLI), gcloud (optional). Needs neither python nor
# jq — gh has --jq built in. (The old python dependency was a third instance of
# this same bug shape: no interpreter meant no GitHub probe, which meant no
# evidence, which meant green.)
# ---------------------------------------------------------------------------

set -uo pipefail

SHA=""
MAX_WAIT=600
POLL=10
SETTLE="${CI_SETTLE_SECONDS:-60}"
ALLOW_NO_CHECKS=0

while [ $# -gt 0 ]; do
  case "$1" in
    --max-wait) MAX_WAIT="$2"; shift 2 ;;
    --poll)     POLL="$2"; shift 2 ;;
    --settle)   SETTLE="$2"; shift 2 ;;
    --grace)    SETTLE="$2"; shift 2 ;;   # alias — see header
    --allow-no-checks) ALLOW_NO_CHECKS=1; shift ;;
    --strict)   ALLOW_NO_CHECKS=0; shift ;;   # now the default; accepted for callers
    -h|--help)  awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
    *)          [ -z "$SHA" ] && { SHA="$1"; shift; } || { echo "[ci-gate] unknown arg: $1" >&2; exit 3; } ;;
  esac
done

[ -z "$SHA" ] && SHA=$(git rev-parse HEAD 2>/dev/null || echo "")
if [ -z "$SHA" ]; then
  echo "[ci-gate] could not resolve commit sha." >&2
  exit 3
fi
SHORT_SHA=$(echo "$SHA" | cut -c1-12)

# Cloud Build stores the FULL 40-char sha in substitutions.COMMIT_SHA and the
# 7-char form in substitutions.SHORT_SHA, so resolve both up front. If the arg is
# an abbreviation of a commit we actually have, rev-parse expands it; if the
# object is not local (or the arg is already full) we fall back to it verbatim
# and rely on the SHORT_SHA comparison in probe_gcb_builds.
SHA_FULL=$(git rev-parse --verify --quiet "${SHA}^{commit}" 2>/dev/null || echo "$SHA")
SHA_SHORT7=$(echo "$SHA_FULL" | cut -c1-7)

# Newest builds scanned per region. See the --filter note in probe_gcb_builds
# for why this scans rather than filters, and WHY TWO SCAN DEPTHS in the header
# for why the polling window is shallow and the verdict-time one is not. A limit
# the caller set explicitly (to a non-empty value) is honoured as given, and
# suppresses the rescan.
GCB_LIMIT_EXPLICIT=0; [ -n "${GCB_SCAN_LIMIT:+x}" ] && GCB_LIMIT_EXPLICIT=1
GCB_SCAN_LIMIT="${GCB_SCAN_LIMIT:-300}"
GCB_SHALLOW_LIMIT="$GCB_SCAN_LIMIT"
GCB_DEEP_SCAN_LIMIT="${GCB_DEEP_SCAN_LIMIT:-5000}"
GCB_DEEP_SCAN="${GCB_DEEP_SCAN:-1}"
GCB_DEEP_DONE=0

REMOTE_URL=$(git config --get remote.origin.url 2>/dev/null || echo "")
REPO_SLUG=$(echo "$REMOTE_URL" | sed -E 's|.*github\.com[/:]([^/]+/[^/.]+)(\.git)?$|\1|; t; s|.*||')
BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")

HAVE_GH=0;     command -v gh     >/dev/null 2>&1 && HAVE_GH=1
HAVE_GCLOUD=0; command -v gcloud >/dev/null 2>&1 && HAVE_GCLOUD=1

# A gate with no way to observe anything must not report on anything. This is
# distinct from "observed nothing" (exit 4), which is why it exits 3.
if [ "$HAVE_GH" -eq 0 ] && [ "$HAVE_GCLOUD" -eq 0 ]; then
  if [ "$ALLOW_NO_CHECKS" -eq 1 ]; then
    echo "[ci-gate] !! neither gh nor gcloud is installed — the gate observed NOTHING." >&2
    echo "[ci-gate] !! passing only because --allow-no-checks was given." >&2
    exit 0
  fi
  echo "[ci-gate] cannot run: neither gh nor gcloud is installed, so no CI status is observable." >&2
  echo "[ci-gate] install gh, or pass --allow-no-checks to ship without a gate." >&2
  exit 3
fi

if [ "$SETTLE" -gt "$MAX_WAIT" ] 2>/dev/null; then SETTLE="$MAX_WAIT"; fi

ERRF=$(mktemp 2>/dev/null || mktemp -t cigate)
trap 'rm -f "$ERRF"' EXIT

echo "[ci-gate] commit=${SHORT_SHA} repo=${REPO_SLUG:-<none>} branch=${BRANCH:-<none>} max_wait=${MAX_WAIT}s poll=${POLL}s settle=${SETTLE}s"

# ---- PR + branch-protection context ------------------------------------

PR_NUMBER=""; PR_MERGEABLE=""; PR_MERGESTATE=""; PR_BASE=""
resolve_pr_state() {
  PR_NUMBER=""; PR_MERGEABLE=""; PR_MERGESTATE=""; PR_BASE=""
  [ "$HAVE_GH" -eq 1 ] || return 0
  [ -n "$REPO_SLUG" ] && [ -n "$BRANCH" ] && [ "$BRANCH" != "HEAD" ] || return 0
  local out
  out=$(gh pr view "$BRANCH" --repo "$REPO_SLUG" \
          --json number,mergeable,mergeStateStatus,baseRefName \
          --jq '[(.number|tostring), .mergeable, .mergeStateStatus, .baseRefName] | join("|")' 2>/dev/null) || return 0
  IFS='|' read -r PR_NUMBER PR_MERGEABLE PR_MERGESTATE PR_BASE <<< "$out"
}

resolve_pr_state
BASE_BRANCH="$PR_BASE"
if [ -z "$BASE_BRANCH" ]; then
  BASE_BRANCH=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@')
  [ -z "$BASE_BRANCH" ] && BASE_BRANCH="main"
fi

# ---- A merge commit reads its PR's evidence (v7.7.0) --------------------
# Since v7.7.0 verify, semgrep and trivy-fs no longer run on push to main: the
# PR already ran them, and re-running them on every merge commit was one of the
# three largest Actions-minute costs in the fleet (eukrit/cloud-computing#107).
# So a squash- or merge-commit on the default branch has no GitHub Actions runs
# of its own, and gating it on its own sha would be exit 4 for every merge.
#
# GitHub merged that commit on the checks of its PR's head, so those are the
# evidence: when the commit is the merge_commit_sha of a MERGED PR (and no open
# PR is in play), the GitHub probes read that PR's head sha. Cloud Build still
# reads the merge commit's own sha, because the deploy runs on it -- a failed
# deploy of the merge commit still fails this gate. A commit that is NOT a
# merged PR's merge commit (a direct push) is gated on its own sha, as before.
# CI_FOLLOW_MERGED_PR=0 turns this off.
GH_SHA="$SHA_FULL"
MERGED_PR=""
if [ "${CI_FOLLOW_MERGED_PR:-1}" = "1" ] && [ -z "$PR_NUMBER" ] && [ "$HAVE_GH" -eq 1 ] && [ -n "$REPO_SLUG" ]; then
  merged=$(gh api "repos/${REPO_SLUG}/commits/${SHA_FULL}/pulls"             --jq "[.[] | select(.merged_at != null and .merge_commit_sha == \"${SHA_FULL}\")][0] // empty | [(.number|tostring), .head.sha, .base.ref] | join(\"|\")"             2>/dev/null) || merged=""
  if [ -n "$merged" ]; then
    IFS='|' read -r MERGED_PR m_head m_base <<< "$merged"
    if [ -n "$m_head" ]; then
      GH_SHA="$m_head"
      [ -n "$m_base" ] && BASE_BRANCH="$m_base"
      echo "[ci-gate] ${SHORT_SHA} is the merge commit of PR #${MERGED_PR}: GitHub checks read from its head $(echo "$GH_SHA" | cut -c1-12); Cloud Build read for ${SHORT_SHA}."
    else
      MERGED_PR=""
    fi
  fi
fi

# REQ_KNOWN distinguishes "there are no required contexts" from "we were not
# allowed to ask". Only the first is evidence; treating the second as an empty
# required set is how a gate silently stops checking the thing that matters.
REQ_CONTEXTS=""; REQ_KNOWN=0; REQ_SOURCE=""
resolve_required_contexts() {
  if [ -n "${CI_REQUIRED_CONTEXTS:-}" ]; then
    REQ_CONTEXTS=$(printf '%s' "$CI_REQUIRED_CONTEXTS" | tr ', ' '\n\n' | sed '/^$/d')
    REQ_KNOWN=1; REQ_SOURCE="CI_REQUIRED_CONTEXTS"
    return 0
  fi
  [ "$HAVE_GH" -eq 1 ] && [ -n "$REPO_SLUG" ] || return 0
  local out rc
  # Both shapes: the legacy `.contexts` array and the newer `.checks[].context`.
  out=$(gh api "repos/${REPO_SLUG}/branches/${BASE_BRANCH}/protection" \
          --jq '[(.required_status_checks.contexts // [])[], ((.required_status_checks.checks // [])[].context)] | unique | .[]' \
          2>"$ERRF")
  rc=$?
  if [ "$rc" -eq 0 ]; then
    REQ_CONTEXTS=$(printf '%s\n' "$out" | sed '/^$/d')
    REQ_KNOWN=1; REQ_SOURCE="branch protection on ${BASE_BRANCH}"
    return 0
  fi
  # "Branch not protected" is a real answer: there are genuinely none.
  # A 403/404 on the repo is not — leave REQ_KNOWN=0 so the gate never claims
  # it checked a required set it was never shown.
  if grep -qi "not protected" "$ERRF"; then
    REQ_CONTEXTS=""; REQ_KNOWN=1; REQ_SOURCE="${BASE_BRANCH} is not protected"
  fi
  return 0
}

resolve_required_contexts
REQ_COUNT=0
[ -n "$REQ_CONTEXTS" ] && REQ_COUNT=$(printf '%s\n' "$REQ_CONTEXTS" | sed '/^$/d' | wc -l | tr -d ' ')

if [ "$REQ_KNOWN" -eq 1 ] && [ "$REQ_COUNT" -gt 0 ]; then
  echo "[ci-gate] ${REQ_COUNT} required status check(s) from ${REQ_SOURCE}: $(printf '%s' "$REQ_CONTEXTS" | tr '\n' ' ')"
elif [ "$REQ_KNOWN" -eq 1 ]; then
  echo "[ci-gate] no required status checks (${REQ_SOURCE}) — falling back to 'at least one success'."
else
  echo "[ci-gate] required status checks UNKNOWN (cannot read branch protection for ${BASE_BRANCH}) — falling back to 'at least one success'."
fi

# ---- Probes ------------------------------------------------------------

probe_gh_runs() {
  # Returns: "<status>|<conclusion>|<url>|<name>" lines for runs matching $SHA.
  [ "$HAVE_GH" -eq 1 ] || return 0
  [ -n "$REPO_SLUG" ] || return 0
  gh run list --repo "$REPO_SLUG" --commit "$GH_SHA" --limit 40 \
      --json status,conclusion,url,name \
      --jq '.[] | [.status, (.conclusion // ""), (.url // ""), (.name // "")] | join("|")' 2>/dev/null
}

probe_check_contexts() {
  # Returns: "<context-name>|<status>|<conclusion>" lines — the named check runs
  # and commit statuses branch protection itself evaluates. Deliberately distinct
  # from probe_gh_runs, which returns WORKFLOW names: a required context is a JOB
  # name, so matching required contexts against workflow names would silently
  # never match and report every required check as missing.
  [ "$HAVE_GH" -eq 1 ] || return 0
  [ -n "$REPO_SLUG" ] || return 0
  gh api "repos/${REPO_SLUG}/commits/${GH_SHA}/check-runs" --paginate \
      --jq '.check_runs[] | [.name, .status, (.conclusion // "")] | join("|")' 2>/dev/null
  gh api "repos/${REPO_SLUG}/commits/${GH_SHA}/status" \
      --jq '.statuses[] | [.context, "completed", .state] | join("|")' 2>/dev/null
}

probe_gcb_builds() {
  # Returns: "<status>|<id>|<logUrl>" lines for Cloud Build runs of $SHA_FULL,
  # or empty.
  #
  # This probe was blind from the day it was written, so the gate it feeds never
  # gated anything: it always fell through to "no CI runs found - assuming OK"
  # and exited 0. Three independent defects, all verified 2026-09-01 against
  # build dc34b417-264e-4e8b-9dcb-0fb6df654d79 (procurement-automation, commit
  # 011716d):
  #
  #   1. No --region. Cloud Build is REGIONAL and a bare `gcloud builds list`
  #      queries only the *global* endpoint. Of the 131 triggers in ai-agents-go
  #      122 live in asia-southeast1 and 8 in us-central1 - exactly ONE is
  #      global. So the bare list returned unrelated builds and never the one
  #      being gated on. Same regional trap the root CLAUDE.md already documents
  #      for `gcloud builds triggers list`.
  #
  #   2. A short sha never matches substitutions.COMMIT_SHA. That field holds
  #      the FULL 40-char sha; the 7-char form lives in substitutions.SHORT_SHA.
  #      Verified: filtering COMMIT_SHA=011716d returned empty, while
  #      COMMIT_SHA=011716ddf61b59f235918856fa9ebc656192aae9 returned the build.
  #      We now normalize to the full sha up front AND compare against
  #      SHORT_SHA, so either form works even when the object is not local.
  #
  #   3. sourceProvenance.resolvedRepoSource.commitSha does not exist on these
  #      resources, so the second half of the OR was dead weight - gcloud warned
  #      about the unknown key and the term matched nothing.
  #
  # Why no --filter at all: `--filter` is applied CLIENT-side, so gcloud pages
  # through the region's whole build history hunting for matches. Measured on
  # asia-southeast1: 114s for a hit, 132s for a miss - far too slow for a loop
  # that polls every few seconds. Fetching a bounded recent window and matching
  # in awk costs 5-12s per region instead.
  #
  # That reasoning held for the polling path and ONLY for it. "The build being
  # gated on was pushed seconds ago, so it is always inside the newest few" was
  # written about a commit pushed moments earlier, and is false for every other
  # caller - a window of 100 builds is seven hours in asia-southeast1. See WHY
  # TWO SCAN DEPTHS in the header, and GCB_DEEP_SCAN_LIMIT, which is what the
  # gate falls back to at verdict time rather than calling an aged-out build
  # "never reported".
  #
  # Override the region list with GCB_REGIONS="region1 region2 ..." for projects
  # that build elsewhere; "global" queries the unregioned endpoint. Trimming the
  # list is the supported way to cut latency - but a region you omit is a region
  # whose failures ship silently, the exact bug this comment explains.
  [ "$HAVE_GCLOUD" -eq 1 ] || return 0

  local regions="${GCB_REGIONS:-asia-southeast1 us-central1 global}"
  local region region_args out

  for region in $regions; do
    if [ "$region" = "global" ]; then
      region_args=""
    else
      region_args="--region=$region"
    fi

    # shellcheck disable=SC2086
    out=$(gcloud builds list $region_args \
            --format="value(status,id,logUrl,substitutions.COMMIT_SHA,substitutions.SHORT_SHA)" \
            --limit="$GCB_SCAN_LIMIT" 2>/dev/null) || continue

    printf '%s\n' "$out" | awk -F'\t' -v sha="$SHA_FULL" -v short="$SHA_SHORT7" '
      NF>0 && (($4 != "" && $4 == sha) || ($5 != "" && $5 == short)) { print $1"|"$2"|"$3 }'
  done
}

# Status conventions:
#   GitHub Actions: status in {queued, in_progress, completed}; conclusion in {success, failure, cancelled, ...}
#   Cloud Build:    status in {QUEUED, WORKING, SUCCESS, FAILURE, INTERNAL_ERROR, TIMEOUT, CANCELLED}

# Only these GitHub Actions conclusions fail the gate. Every other *completed*
# conclusion is non-failing and merely reported:
#
#   skipped   — the whole workflow's `if:` didn't match. A `dependabot-auto-merge`
#               workflow is skipped on every non-Dependabot PR, so counting it as
#               a failure made the gate misfire on essentially every human/Claude
#               PR (reproduced in `survey` on fd4678dc / PR #78: 5 success + 1
#               skipped was reported as "FAILED — 1/6 check(s) failed"). A gate
#               that cries wolf on every PR is worse than no gate, because a
#               genuine failure then looks exactly like the noise.
#   neutral   — a check that deliberately reported no opinion.
#   cancelled — GH reports this for skip-cancelled runs too, and a human-cancelled
#               run is not evidence that the commit is bad.
#
# NOT FAILING IS NOT THE SAME AS PASSING, which is the distinction the gate used
# to lose: these are counted separately and can never satisfy it on their own.
#
# `startup_failure` IS kept as failing: it means the workflow file itself could
# not be loaded, so the required checks never ran at all. That is the opposite of
# a skip and must not slip through the gate.
gh_conclusion_fails() {
  case "$1" in
    failure|timed_out|action_required|startup_failure) return 0 ;;
    *)                                                return 1 ;;
  esac
}

# ---- Required-context evaluation ---------------------------------------

REQ_PASS_N=0; REQ_PEND_N=0; REQ_FAIL_N=0; REQ_MISSING_N=0; REQ_SKIP_N=0
REQ_NOTES=""
evaluate_required() {
  REQ_PASS_N=0; REQ_PEND_N=0; REQ_FAIL_N=0; REQ_MISSING_N=0; REQ_SKIP_N=0
  REQ_NOTES=""
  [ "$REQ_KNOWN" -eq 1 ] && [ "$REQ_COUNT" -gt 0 ] || return 0

  local ctx rows worst ctx_out
  ctx_out=$(probe_check_contexts)

  while IFS= read -r ctx; do
    [ -z "$ctx" ] && continue
    rows=$(printf '%s\n' "$ctx_out" | awk -F'|' -v n="$ctx" '$1==n')
    if [ -z "$rows" ]; then
      REQ_MISSING_N=$((REQ_MISSING_N+1))
      REQ_NOTES="${REQ_NOTES}\n    - ${ctx}: NEVER REPORTED"
    elif printf '%s\n' "$rows" | awk -F'|' '$2=="completed" && $3=="success" {f=1} END{exit !f}'; then
      REQ_PASS_N=$((REQ_PASS_N+1))
    elif printf '%s\n' "$rows" | awk -F'|' '$2!="completed" {f=1} END{exit !f}'; then
      REQ_PEND_N=$((REQ_PEND_N+1))
      REQ_NOTES="${REQ_NOTES}\n    - ${ctx}: still running"
    elif printf '%s\n' "$rows" | awk -F'|' '$3=="skipped" || $3=="neutral" {f=1} END{exit !f}'; then
      # GitHub itself treats a skipped required check as satisfied for merge, so
      # this does NOT block on its own — but it is not a success either, and the
      # "at least one required check actually passed" rule below still applies.
      REQ_SKIP_N=$((REQ_SKIP_N+1))
      REQ_NOTES="${REQ_NOTES}\n    - ${ctx}: skipped/neutral (not a success)"
    else
      worst=$(printf '%s\n' "$rows" | awk -F'|' 'NR==1{print $3}')
      REQ_FAIL_N=$((REQ_FAIL_N+1))
      REQ_NOTES="${REQ_NOTES}\n    - ${ctx}: ${worst:-<no conclusion>}"
    fi
  done <<< "$REQ_CONTEXTS"
}

# ---- Diagnosis ---------------------------------------------------------
# Printed only when the gate refuses. Says WHY nothing was observed, because
# "no runs found" on its own sends the reader looking in the wrong place — in
# the fundermax case the actual cause was a merge conflict that stopped GitHub
# building a merge ref at all, which no amount of staring at Actions reveals.
diagnose() {
  local reason="$1"
  {
    echo "[ci-gate] INCONCLUSIVE — ${reason}"
    echo "[ci-gate]   commit    : ${SHA_FULL}"
    echo "[ci-gate]   repo      : ${REPO_SLUG:-<no github remote>}  base=${BASE_BRANCH}"
    echo "[ci-gate]   observers : gh=$([ "$HAVE_GH" -eq 1 ] && echo yes || echo NO) gcloud=$([ "$HAVE_GCLOUD" -eq 1 ] && echo yes || echo NO)"
    echo "[ci-gate]   observed  : ${SUCCEEDED} success, ${FAILED} failed, ${PENDING} running, ${NEUTRAL} skipped/neutral (${TOTAL} run(s) total)"

    resolve_pr_state
    if [ -n "$PR_NUMBER" ]; then
      echo "[ci-gate]   PR #${PR_NUMBER}   : mergeable=${PR_MERGEABLE:-?} mergeStateStatus=${PR_MERGESTATE:-?}"
      case "${PR_MERGEABLE}${PR_MERGESTATE}" in
        *CONFLICTING*|*DIRTY*)
          echo "[ci-gate]   >> THIS IS THE CAUSE: the PR conflicts with ${BASE_BRANCH}, so GitHub cannot"
          echo "[ci-gate]   >> build a merge ref and no pull_request workflow can run. Merge/rebase"
          echo "[ci-gate]   >> ${BASE_BRANCH} into the branch, push, then re-run the gate." ;;
        *BEHIND*)
          echo "[ci-gate]   >> the branch is behind ${BASE_BRANCH}; update it and re-run the gate." ;;
        *UNKNOWN*)
          echo "[ci-gate]   >> GitHub has not finished computing mergeability; re-run the gate." ;;
      esac
    elif [ "$HAVE_GH" -eq 1 ] && [ -n "$BRANCH" ]; then
      echo "[ci-gate]   PR        : none open for ${BRANCH} (pull_request workflows cannot run without one)"
    fi

    if [ "$REQ_KNOWN" -eq 1 ] && [ "$REQ_COUNT" -gt 0 ]; then
      echo "[ci-gate]   required  : ${REQ_PASS_N} pass, ${REQ_FAIL_N} failed, ${REQ_PEND_N} running, ${REQ_SKIP_N} skipped, ${REQ_MISSING_N} never reported (of ${REQ_COUNT})"
      [ -n "$REQ_NOTES" ] && printf '%b\n' "$REQ_NOTES"
    elif [ "$REQ_KNOWN" -eq 0 ]; then
      echo "[ci-gate]   required  : unknown — reading branch protection needs admin on ${REPO_SLUG:-the repo}."
      echo "[ci-gate]               Set CI_REQUIRED_CONTEXTS='verify,semgrep,...' to check them anyway."
    fi
    echo "[ci-gate]   escape    : pass --allow-no-checks if this repo genuinely has no CI."
  } >&2
}

pass_no_evidence() {   # --allow-no-checks was given and there is nothing to show
  echo "[ci-gate] !! PASSING WITH NO EVIDENCE — $1" >&2
  echo "[ci-gate] !! --allow-no-checks was given, so this commit ships ungated." >&2
  exit 0
}

# ---- Poll loop ---------------------------------------------------------

START=$(date +%s)
while :; do
  GH_OUT=$(probe_gh_runs)
  GCB_OUT=$(probe_gcb_builds)

  PENDING=0; FAILED=0; SUCCEEDED=0; NEUTRAL=0; TOTAL=0; FAIL_URLS=""; NEUTRAL_NOTES=""

  while IFS='|' read -r status conclusion url name; do
    [ -z "$status" ] && continue
    TOTAL=$((TOTAL+1))
    if [ "$status" != "completed" ]; then
      PENDING=$((PENDING+1))
    elif [ "$conclusion" = "success" ]; then
      SUCCEEDED=$((SUCCEEDED+1))
    elif gh_conclusion_fails "$conclusion"; then
      FAILED=$((FAILED+1)); FAIL_URLS="${FAIL_URLS}\n  - GH ${name}: ${url} (${conclusion})"
    else
      # skipped / neutral / cancelled / empty — not a failure, but never a pass
      # either, and reported so a silently-skipped required check stays visible.
      NEUTRAL=$((NEUTRAL+1)); NEUTRAL_NOTES="${NEUTRAL_NOTES}\n  - GH ${name}: ${conclusion:-<no-conclusion>} (not counted as a success)"
    fi
  done <<< "$GH_OUT"

  while IFS='|' read -r status id url; do
    [ -z "$status" ] && continue
    TOTAL=$((TOTAL+1))
    case "$status" in
      QUEUED|WORKING|PENDING) PENDING=$((PENDING+1)) ;;
      SUCCESS)                SUCCEEDED=$((SUCCEEDED+1)) ;;
      *)                      FAILED=$((FAILED+1)); FAIL_URLS="${FAIL_URLS}\n  - GCB ${id}: ${url:-<no-url>} (${status})" ;;
    esac
  done <<< "$GCB_OUT"

  evaluate_required

  ELAPSED=$(( $(date +%s) - START ))

  # 1. Anything failed → stop now.
  if [ "$FAILED" -gt 0 ] || [ "$REQ_FAIL_N" -gt 0 ]; then
    echo "[ci-gate] FAILED — ${FAILED}/${TOTAL} run(s) failed, ${REQ_FAIL_N} required check(s) failed for ${SHORT_SHA}." >&2
    [ -n "$FAIL_URLS" ] && printf '%b\n' "$FAIL_URLS" >&2
    [ "$REQ_FAIL_N" -gt 0 ] && [ -n "$REQ_NOTES" ] && printf '%b\n' "$REQ_NOTES" >&2
    exit 1
  fi

  # 2. Anything still running → keep waiting (bounded by --max-wait).
  if [ "$PENDING" -gt 0 ] || [ "$REQ_PEND_N" -gt 0 ]; then
    if [ "$ELAPSED" -ge "$MAX_WAIT" ]; then
      echo "[ci-gate] timeout: ${PENDING} run(s) / ${REQ_PEND_N} required check(s) still in progress for ${SHORT_SHA} after ${MAX_WAIT}s." >&2
      exit 2
    fi
    NEUTRAL_SUFFIX=""
    [ "$NEUTRAL" -gt 0 ] && NEUTRAL_SUFFIX=", ${NEUTRAL} skipped/neutral"
    echo "[ci-gate] ${SUCCEEDED}/${TOTAL} green, ${PENDING} pending${NEUTRAL_SUFFIX} — waiting ${POLL}s (elapsed ${ELAPSED}s)..."
    sleep "$POLL"; continue
  fi

  # 3. Nothing is running. Decide whether what settled is actually evidence.
  INCONCLUSIVE=""
  if [ "$REQ_KNOWN" -eq 1 ] && [ "$REQ_COUNT" -gt 0 ]; then
    if [ "$REQ_MISSING_N" -gt 0 ]; then
      INCONCLUSIVE="${REQ_MISSING_N} of ${REQ_COUNT} required status check(s) never reported for ${SHORT_SHA}"
    elif [ "$REQ_PASS_N" -eq 0 ]; then
      INCONCLUSIVE="every required status check was skipped/neutral — none actually passed"
    fi
  elif [ "$TOTAL" -eq 0 ]; then
    INCONCLUSIVE="no CI run ever reported for ${SHORT_SHA} (Cloud Build regions [${GCB_REGIONS:-asia-southeast1 us-central1 global}], GitHub Actions)"
  elif [ "$SUCCEEDED" -eq 0 ]; then
    INCONCLUSIVE="${TOTAL} run(s) reported but NONE succeeded (${NEUTRAL} skipped/neutral) — zero successes is not green"
  fi

  if [ -n "$INCONCLUSIVE" ]; then
    # The settle window separates "polled too early" from "nothing will ever
    # run". Without it the gate reports on its own latency.
    if [ "$ELAPSED" -lt "$SETTLE" ]; then
      echo "[ci-gate] ${INCONCLUSIVE} — inside the ${SETTLE}s settle window, waiting ${POLL}s (elapsed ${ELAPSED}s)..."
      sleep "$POLL"; continue
    fi

    # The polling window is sized for a commit pushed seconds ago, so a build
    # that has aged out of it reads exactly like a build that never happened.
    # Rescan once, deeper, before believing that - the settle window has passed,
    # nothing is polling any more, and this verdict is about to block a merge.
    # Only when the shallow pass matched no Cloud Build run at all: if it matched
    # some, a wider window holds nothing that would change them.
    if [ "$GCB_DEEP_SCAN" -eq 1 ] && [ "$GCB_DEEP_DONE" -eq 0 ] \
       && [ "$GCB_LIMIT_EXPLICIT" -eq 0 ] && [ "$HAVE_GCLOUD" -eq 1 ] \
       && [ -z "$(printf '%s' "$GCB_OUT" | tr -d '[:space:]')" ]; then
      GCB_DEEP_DONE=1
      GCB_SCAN_LIMIT="$GCB_DEEP_SCAN_LIMIT"
      echo "[ci-gate] ${INCONCLUSIVE}"
      echo "[ci-gate] no Cloud Build run in the newest ${GCB_SHALLOW_LIMIT} per region - rescanning ${GCB_DEEP_SCAN_LIMIT} deep before giving up (slow, happens once)."
      continue
    fi

    diagnose "$INCONCLUSIVE"
    [ "$ALLOW_NO_CHECKS" -eq 1 ] && pass_no_evidence "$INCONCLUSIVE"
    exit 4
  fi

  # 4. Green, with at least one real success behind it.
  if [ "$REQ_KNOWN" -eq 1 ] && [ "$REQ_COUNT" -gt 0 ]; then
    echo "[ci-gate] all ${REQ_COUNT} required check(s) satisfied for ${SHORT_SHA} (${REQ_PASS_N} passed, ${REQ_SKIP_N} skipped); ${SUCCEEDED}/${TOTAL} run(s) green."
  else
    echo "[ci-gate] all checks green for ${SHORT_SHA} (${SUCCEEDED}/${TOTAL} success, ${NEUTRAL} skipped/neutral)."
  fi
  [ -n "$NEUTRAL_NOTES" ] && printf '%b\n' "$NEUTRAL_NOTES"
  [ -n "$REQ_NOTES" ] && printf '%b\n' "$REQ_NOTES"
  exit 0
done
