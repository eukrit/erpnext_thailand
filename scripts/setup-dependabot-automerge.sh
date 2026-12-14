#!/usr/bin/env bash
# setup-dependabot-automerge.sh — turn on Dependabot auto-merge for a repo.
#
# Complements apply-branch-protection.sh (which sets the required CI checks:
# verify / semgrep / trivy-fs / build-check) and the shipped workflow
# .github/workflows/dependabot-auto-merge.yml. Does the two things the workflow
# cannot do for itself:
#   1. enable repo-level auto-merge (+ delete-branch-on-merge) -- REQUIRED;
#      without it the workflow's `gh pr merge --auto` fails. The setting is
#      repo-wide, so it also lets scripts/enable-pr-automerge.sh turn on native
#      auto-merge for Claude's own PRs (workspace Rule 5)
#   2. set the DEPENDABOT_APPROVE_TOKEN Actions secret from Secret Manager
#      (SM secret: github-dependabot-approve-token) -- OPTIONAL. Under the rev10
#      protection baseline (zero required approvals) the workflow merges with
#      its own GITHUB_TOKEN. The code-owner PAT matters only for a repo whose
#      protection still demands a code-owner review; if you set it, declare it
#      under `github_actions_secrets` in secrets.manifest.json.
#
# The token value is piped Secret Manager -> gh and is never printed or written
# to disk. Idempotent; safe to re-run.
#
# Usage: ./scripts/setup-dependabot-automerge.sh <owner>/<repo>

set -euo pipefail

REPO="${1:?Usage: ./scripts/setup-dependabot-automerge.sh <owner/repo>}"
GCP_PROJECT="${GCP_PROJECT:-ai-agents-go}"
SM_SECRET="github-dependabot-approve-token"

# Resolve a GitHub token (repo admin scope needed to set secrets + settings).
GH_TOKEN="${GH_TOKEN:-$(gcloud secrets versions access latest --secret="github-token" --project="$GCP_PROJECT" 2>/dev/null || true)}"
[ -n "${GH_TOKEN:-}" ] || { echo "[ERROR] No GH_TOKEN (SM 'github-token') — cannot configure $REPO" >&2; exit 1; }
export GH_TOKEN

# 1. Enable repo-level auto-merge + delete-branch-on-merge.
if curl -sf -X PATCH -H "Authorization: token $GH_TOKEN" -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$REPO" \
    -d '{"allow_auto_merge": true, "delete_branch_on_merge": true}' >/dev/null; then
  echo "[OK] auto-merge enabled on $REPO"
else
  echo "[ERROR] failed to enable auto-merge on $REPO" >&2; exit 1
fi

# 2. Set DEPENDABOT_APPROVE_TOKEN from Secret Manager (value piped SM -> gh, never printed).
# Check the PAT first: copying a dead one makes the workflow's approve step 401.
# The 2026-07-14 PAT expired on 2026-10-12 and stayed in 122 repos for weeks.
# rate_limit answers 200 for any live token and is not counted against the limit;
# the header goes through stdin so the token is never in a process argument.
# Strip a trailing CR: the 2026-07-14 versions were stored with CRLF, and a header
# carrying it gets 400, which would read as "dead" for a live token.
pat_status() {
  gcloud secrets versions access latest --secret="$SM_SECRET" --project="$GCP_PROJECT" 2>/dev/null \
    | { IFS= read -r t || [ -n "$t" ]; printf 'Authorization: Bearer %s\n' "${t%$'\r'}"; } \
    | curl -s -o /dev/null -w '%{http_code}' -H @- https://api.github.com/rate_limit
}
if gcloud secrets versions access latest --secret="$SM_SECRET" --project="$GCP_PROJECT" >/dev/null 2>&1 \
    && [ "$(pat_status)" != 200 ]; then
  echo "[WARN] SM '$SM_SECRET' holds a PAT GitHub rejects (status $(pat_status)) -- DEPENDABOT_APPROVE_TOKEN NOT set on $REPO." >&2
  echo "       Dependabot PRs still auto-merge with GITHUB_TOKEN under the rev10 baseline (0 approvals)." >&2
  echo "       For a repo that needs the PAT: store a new one as a new version of '$SM_SECRET', then re-run." >&2
  echo "       A repo already holding the dead secret can drop it: gh secret delete DEPENDABOT_APPROVE_TOKEN --repo $REPO" >&2
elif gcloud secrets versions access latest --secret="$SM_SECRET" --project="$GCP_PROJECT" >/dev/null 2>&1; then
  if gcloud secrets versions access latest --secret="$SM_SECRET" --project="$GCP_PROJECT" \
      | gh secret set DEPENDABOT_APPROVE_TOKEN --repo "$REPO"; then
    echo "[OK] DEPENDABOT_APPROVE_TOKEN set on $REPO"
  else
    echo "[ERROR] failed to set DEPENDABOT_APPROVE_TOKEN on $REPO (check gh + token scope)" >&2; exit 1
  fi
else
  echo "[WARN] SM secret '$SM_SECRET' not found in $GCP_PROJECT -- DEPENDABOT_APPROVE_TOKEN not set." >&2
  echo "       Dependabot PRs still auto-merge with GITHUB_TOKEN under the rev10 baseline (0 approvals)." >&2
  echo "       Only a repo whose protection requires a code-owner review needs the PAT." >&2
fi

echo "[OK] Dependabot auto-merge configured for $REPO"
