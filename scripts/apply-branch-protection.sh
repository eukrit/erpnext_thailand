#!/bin/bash
# apply-branch-protection.sh — Apply Process Standards Rule 11 branch protection to a GitHub repo's default branch.
# Idempotent; safe to re-run.
#
# Usage: ./apply-branch-protection.sh <owner>/<repo-name> [branch]
#        With no branch, protects the one GitHub reports as the repo's default --
#        main or master. Name a branch only to protect a different one.
#
# Requires: `gh` CLI authenticated with repo admin access.

set -e

REPO="${1:?Usage: ./apply-branch-protection.sh <owner>/<repo> [branch]}"
# Resolved from the repo below unless given. This was "${2:-main}", and both
# callers (apply-to-existing.sh, repo-bootstrap.sh) pass only the slug -- so on a
# master-default repo (eukrit/accounting-automation, among others) protection was
# aimed at a branch that does not exist, and was never applied.
BRANCH="${2:-}"
# Account allowed to merge PRs bypassing the review requirement (the solo owner /
# automation identity). Without this, a solo owner's own PRs deadlock: you cannot
# approve your own PR, there is no second code-owner, and `gh pr merge --admin` does
# NOT bypass required reviews on this org. Override with BYPASS_USER=<login>.
BYPASS_USER="${BYPASS_USER:-eukrit}"

# Verify gh is authenticated
if ! gh auth status > /dev/null 2>&1; then
  echo "[ERROR] gh is not authenticated. Run 'gh auth login' first." >&2
  exit 1
fi

# Check the repo exists and we have access, resolve a MOVED repo to its current
# name, and read its default branch -- all in the SAME request.
#
# Moved: GitHub serves a GET on a transferred or renamed repo's old name through
# a redirect, but answers a PUT to it with HTTP 307, which gh does not follow --
# so protection aimed at an old name was silently never applied. Measured
# 2026-10-06: `gh api repos/eukrit/leka-projects` returns full_name
# gocorp1/leka-projects, while the protection PUT to eukrit/leka-projects got 307.
#
# Judged by gh's exit code, never by whether it printed anything: on an HTTP
# error gh skips --jq and prints the error body on stdout, so the
# `$(gh api ... --jq ... || true)` + empty-check form takes a 404's JSON for the
# answer (measured 2026-10-10 on a missing repo: rc=1, stdout
# {"message":"Not Found",...}).
if ! REPO_INFO="$(gh api "repos/$REPO" --jq '.full_name + " " + .default_branch' 2>/dev/null)" \
   || [ -z "${REPO_INFO#* }" ] || [ "${REPO_INFO#* }" = "$REPO_INFO" ]; then
  echo "[ERROR] Repo $REPO not found or no access." >&2
  [ -z "${REPO_INFO:-}" ] || echo "        GitHub said: ${REPO_INFO:0:300}" >&2
  exit 1
fi
CANON="${REPO_INFO%% *}"
REPO_DEFAULT_BRANCH="${REPO_INFO#* }"
if [ "$(printf '%s' "$CANON" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')" ]; then
  echo "[branch-protection] $REPO has moved to $CANON -- applying to $CANON"
fi
REPO="$CANON"

if [ -z "$BRANCH" ]; then
  BRANCH="$REPO_DEFAULT_BRANCH"
  echo "[branch-protection] branch: $BRANCH (the repo's default)"
elif [ "$BRANCH" = "$REPO_DEFAULT_BRANCH" ]; then
  echo "[branch-protection] branch: $BRANCH (given, and the repo's default)"
else
  echo "[branch-protection] branch: $BRANCH (given; the repo's default is $REPO_DEFAULT_BRANCH)"
fi

echo "=== Applying branch protection to $REPO ($BRANCH) ==="

# Apply the standard protection rules
# Policy (rev10, 2026-08-09): THE MERGE GATE IS CI, NOT HUMAN REVIEW.
# A PR is still required, but it needs zero approvals; required status checks decide.
#
# Why the human-review gate was removed — it was structurally unsatisfiable:
#   1. CODEOWNERS is `* @eukrit` on every repo, and @eukrit authors nearly every PR.
#      GitHub forbids self-approval, so require_code_owner_reviews=true could never be
#      satisfied on an owner PR. It only ever blocked.
#   2. GitHub Actions cannot fill the slot either. The Actions token is refused on
#      APPROVE ("GitHub Actions is not permitted to approve pull requests" — the
#      retired claude-review.sh hit this), and even where the repo setting permits it, a bot is
#      not a code owner: CODEOWNERS accepts only users and teams, never Apps.
#   3. Net effect fleet-wide (audited 2026-08-09, 121 repos): the requirement nobody
#      could satisfy was enforced, while CI — verify / build-check / semgrep / trivy-fs
#      — was purely advisory on 99 of them. Exactly backwards. Required status checks
#      now carry the gate, which is STRONGER: it binds collaborators too, and it cannot
#      be satisfied by a rubber-stamp approval.
#
# - Require a PR, but 0 required approvals (required_approving_review_count = 0)
# - require_code_owner_reviews = false (see #1/#2; CODEOWNERS still drives review
#   *requests* and ownership signalling, it just no longer blocks the merge)
# - Required status checks are the real gate — preserved per-repo, never hardcoded
# - Bypass allowance is org-only and inert at 0 approvals (see the block below)
# - require_last_push_approval = false: inert at 0 approvals, but `true` actively
#   deadlocked every solo-owner PR when it was set on 2026-08-02.
# - Dismiss stale approvals on new push
# - Require linear history (no merge commits from non-PR flows)
# - Require conversation resolution
# - Block force pushes and deletions
# - enforce_admins = false — MUST stay false. Flipping it to true is what broke merges
#   on 32 repos before the 2026-08-09 audit: it holds admins to the same unsatisfiable
#   review rule and makes `gh pr merge --admin` stop bypassing.
# ---- preserve existing required status checks (added 2026-08-02) -------------
# This script used to hardcode "required_status_checks": null. The branch-protection
# PUT endpoint replaces the WHOLE object, so that field was not "leave alone" -- it
# was "delete", silently removing a repo's CI gate on any run. (The claude-template-v5
# lineage hardcoded a fixed contexts list instead, which is worse: it can require
# checks a repo has no workflow for, permanently blocking every merge.)
#
# Required checks are per-repo, so this fleet-wide script cannot name them. It reads
# whatever the branch already has and puts it back verbatim.
#   REQUIRED_CHECKS="a,b,c"   seed a fresh repo (whitespace trimmed)
#   STRICT_CHECKS=true        require branch up to date before merge (default false;
#                             true forces a rebase every time the base branch moves)
#   REQUIRED_CHECKS=none      clear them deliberately -- the ONLY way this script
#                             sends null over a branch that has checks
#
# ---- the READ fails closed (2026-10-06) ---------------------------------------
# Preserving the checks means reading them first, and that read used to fail OPEN.
# Every failure -- network error, 403, 5xx, rate limit, an error body on stdout, a
# python that would not start -- came back as "null", and the PUT writes null as
# DELETE. One transient error was enough to strip a repo's whole CI gate, and the
# script still ended "[OK] Branch protection applied". The 2026-08-02 fix above
# removed the hardcoded null and left this one. gocorp1/leka-projects kept its own
# copy through its v6 upgrade for exactly this reason (BUILD_LOG.d/1.1586.0.md,
# PR #1118).
#
# So only two outcomes may produce null:
#   1. REQUIRED_CHECKS=none -- someone asked for it;
#   2. GitHub's 404 "Branch not protected" -- there is nothing to preserve.
# Any other answer that is not recognisably a protection object aborts BEFORE the
# PUT and prints what came back. That includes 404 "Branch not found" and "Not
# Found" (wrong branch name, no access): those do not mean "unprotected", they
# mean "did not look".

# The first interpreter that actually RUNS. `command -v python3` alone can land on
# the Windows Store alias, which resolves on PATH but exits 9009 without running
# anything -- and the old parser turned that into null too.
_BP_PY=""
for _bp_c in python3 python; do
  if "$_bp_c" -c 'import json' >/dev/null 2>&1; then _BP_PY="$_bp_c"; break; fi
done

_bp_refuse() {   # $1: what went wrong. Says why on stderr; always returns non-zero.
  {
    echo "[ERROR] Could not read the existing protection of $REPO:$BRANCH -- $1"
    echo "        Refusing to PUT: it replaces the WHOLE protection object, so sending it"
    echo "        without the current required checks would DELETE them."
    echo "        Re-run once the read works, or state the checks explicitly:"
    echo "        REQUIRED_CHECKS=a,b,c to set them, REQUIRED_CHECKS=none to clear them."
  } >&2
  return 3
}

# stdin: the body of a SUCCESSFUL read -> stdout: RSC JSON, or "null" for a branch
# that is protected without required checks. Anything it cannot positively identify
# as a protection object (by its own ".../protection" url) exits non-zero and prints
# nothing. Read as bytes: json.loads detects UTF-8 itself, so a non-ASCII check name
# is not mangled by a Windows console code page on the way in.
_bp_extract_rsc() {
  "$_BP_PY" -c '
import json, sys
try:
    d = json.loads(sys.stdin.buffer.read())
except ValueError:
    sys.exit(1)
if not (isinstance(d, dict) and str(d.get("url", "")).endswith("/protection")):
    sys.exit(1)
r = d.get("required_status_checks")
if r is None:
    print("null")
elif isinstance(r, dict) and isinstance(r.get("contexts"), list):
    print(json.dumps({"strict": bool(r.get("strict", False)), "contexts": r["contexts"]}))
else:
    sys.exit(1)
'
}

# $1: the output of a FAILED read -> success only for GitHub's 404 "Branch not
# protected". Matched on the API's own JSON message, which gh and curl both put on
# stdout, rather than on gh's human-readable stderr line.
_bp_not_protected() {
  printf '%s' "$1" | grep -qE '"message"[[:space:]]*:[[:space:]]*"Branch not protected"'
}

_bp_resolve_rsc() {
  if [ -n "${REQUIRED_CHECKS:-}" ]; then
    if [ "$REQUIRED_CHECKS" = "none" ]; then echo null; return; fi
    if [ -z "$_BP_PY" ]; then
      echo "[ERROR] REQUIRED_CHECKS needs python3 or python to build its payload; neither runs here." >&2
      return 3
    fi
    REQUIRED_CHECKS="$REQUIRED_CHECKS" STRICT_CHECKS="${STRICT_CHECKS:-false}" "$_BP_PY" -c '
import json,os,sys
ctx=[c.strip() for c in os.environ["REQUIRED_CHECKS"].split(",") if c.strip()]
if not ctx:
    sys.exit("[ERROR] REQUIRED_CHECKS names no checks. To clear them on purpose, use REQUIRED_CHECKS=none.")
print(json.dumps({"strict": os.environ.get("STRICT_CHECKS","false").lower()=="true",
                  "contexts": ctx}))'
    return
  fi
  [ -n "$_BP_PY" ] || { _bp_refuse "neither python3 nor python runs here, so the reply cannot be parsed"; return; }
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    # `gh api` exits non-zero on ANY HTTP error and writes the error body to
    # STDOUT. So the exit code picks the question: on success, "is this a
    # protection object?"; on failure, "is this the one 404 that means there is
    # nothing to preserve?". 2>&1 so that a refusal can show gh's own message.
    if _bp_raw="$(gh api "repos/$REPO/branches/$BRANCH/protection" 2>&1)"; then
      printf '%s' "$_bp_raw" | _bp_extract_rsc \
        || _bp_refuse "gh returned something that is not a protection object: $(printf '%s' "$_bp_raw" | head -c 400)"
      return
    fi
    if _bp_not_protected "$_bp_raw"; then echo null; return; fi
    _bp_refuse "$(printf '%s' "$_bp_raw" | head -c 400)"
    return
  fi
  _bp_tok="${GH_TOKEN:-}"
  if [ -z "$_bp_tok" ] && command -v gcloud >/dev/null 2>&1; then
    _bp_tok="$(gcloud secrets versions access latest --secret=github-token \
      --project=ai-agents-go 2>/dev/null)" || _bp_tok=""
  fi
  if [ -n "$_bp_tok" ]; then
    # ONE request for body and status: curl without -f exits 0 on an HTTP error,
    # so the status code is the only signal. No HTTP response at all reads 000.
    _bp_raw="$(curl -s -w '\n%{http_code}' -H "Authorization: token $_bp_tok" \
      "https://api.github.com/repos/$REPO/branches/$BRANCH/protection" 2>/dev/null)"
    _bp_code="${_bp_raw##*$'\n'}"
    _bp_raw="${_bp_raw%$'\n'*}"
    case "$_bp_code" in
      200) printf '%s' "$_bp_raw" | _bp_extract_rsc \
             || _bp_refuse "HTTP 200, but not a protection object: $(printf '%s' "$_bp_raw" | head -c 400)"
           return ;;
      404) if _bp_not_protected "$_bp_raw"; then echo null; return; fi ;;
    esac
    _bp_refuse "HTTP ${_bp_code:-000}: $(printf '%s' "$_bp_raw" | head -c 400)"
    return
  fi
  _bp_refuse "no authenticated gh, no GH_TOKEN, and no readable github-token secret"
}

# `if !`, not a bare assignment: the helper's non-zero return IS the refusal, and
# nothing below may run after it -- the PUT least of all.
if ! RSC="$(_bp_resolve_rsc)"; then
  echo "[ERROR] Aborted. Branch protection on $REPO:$BRANCH was NOT changed." >&2
  exit 1
fi
# Never default an empty answer to null: null is the one value that deletes.
[ -n "$RSC" ] || { echo "[ERROR] The required checks resolved to nothing. $REPO:$BRANCH was NOT changed." >&2; exit 1; }
if [ "$RSC" != "null" ] && [ -n "${REQUIRED_CHECKS:-}" ]; then
  echo "[branch-protection] required status checks: from REQUIRED_CHECKS -> $RSC"
elif [ "$RSC" != "null" ]; then
  echo "[branch-protection] required status checks: preserving existing -> $RSC"
elif [ "${REQUIRED_CHECKS:-}" = "none" ]; then
  echo "[branch-protection] required status checks: CLEARING them (REQUIRED_CHECKS=none)"
else
  echo "[branch-protection] required status checks: none configured (leaving unset)"
fi
# -----------------------------------------------------------------------------

# ---- bypass allowance: organization repos only (added 2026-08-03) -----------
# `bypass_pull_request_allowances` is an ORG-ONLY field. Sending it to a
# personal-account repo fails the WHOLE PUT with HTTP 422 "Only organization
# repositories can have users and team restrictions" -- the entire protection
# update is rejected, not just the bypass. `eukrit` is a User account and
# `gocorp1` is an Organization, so an unconditional bypass block breaks branch
# protection across the large majority of the workspace while still succeeding
# on gocorp1/* -- failing selectively enough to look intermittent rather than
# systematically broken.
#
# On a personal repo the equivalent lever already exists: enforce_admins=false
# plus `gh pr merge --admin`, which is how the owner has been merging all along.
OWNER_TYPE="$(gh api "repos/$REPO" --jq .owner.type 2>/dev/null || echo User)"
if [ "$OWNER_TYPE" = "Organization" ]; then
  BYPASS_JSON=",
    \"bypass_pull_request_allowances\": { \"users\": [\"$BYPASS_USER\"], \"teams\": [], \"apps\": [] }"
  echo "[branch-protection] bypass allowance: $BYPASS_USER (organization repo)"
else
  BYPASS_JSON=""
  echo "[branch-protection] bypass allowance: skipped -- $REPO is a personal repo (org-only field); owner merges via enforce_admins=false + gh pr merge --admin"
fi
# -----------------------------------------------------------------------------

gh api -X PUT "repos/$REPO/branches/$BRANCH/protection" \
  --input - <<EOF
{
  "required_status_checks": $RSC,
  "enforce_admins": false,
  "required_pull_request_reviews": {
    "required_approving_review_count": 0,
    "dismiss_stale_reviews": true,
    "require_code_owner_reviews": false,
    "require_last_push_approval": false$BYPASS_JSON
  },
  "restrictions": null,
  "required_linear_history": true,
  "allow_force_pushes": false,
  "allow_deletions": false,
  "block_creations": false,
  "required_conversation_resolution": true,
  "lock_branch": false,
  "allow_fork_syncing": false
}
EOF

echo "[OK] Branch protection applied to $REPO:$BRANCH"

# Verify
echo ""
echo "--- Current protection ---"
gh api "repos/$REPO/branches/$BRANCH/protection" \
  --jq '{
    enforce_admins: .enforce_admins.enabled,
    required_checks: (.required_status_checks.contexts // []),
    checks_strict: (.required_status_checks.strict // false),
    require_pr: .required_pull_request_reviews.required_approving_review_count,
    codeowners: .required_pull_request_reviews.require_code_owner_reviews,
    dismiss_stale: .required_pull_request_reviews.dismiss_stale_reviews,
    force_push: .allow_force_pushes.enabled,
    deletions: .allow_deletions.enabled,
    conversation_resolution: .required_conversation_resolution.enabled
  }'

echo ""
echo "[OK] Done"
