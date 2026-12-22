#!/usr/bin/env bash
# ============================================================================
# repo-bootstrap.sh — create the GitHub repo for a new v4 project + wire WIF
# ============================================================================
# Usage: ./scripts/repo-bootstrap.sh <project-name> [--owner eukrit|gocorp1]
#
# --owner defaults to eukrit, a personal account: the repo is created with
# POST user/repos. gocorp1 is an organisation: POST orgs/gocorp1/repos. Posting
# a gocorp1 repo to user/repos would create it under whoever owns the token.
#
# Called by setup-v5.sh after placeholder replacement and template detach.
# Idempotent — re-runnable if the repo already exists.
#
# No hard gh CLI dependency. GitHub token fetched from GCP Secret Manager
# (secret name: github-token, project: ai-agents-go). gh CLI is used as a
# fallback if present.
# ============================================================================
set -euo pipefail

log() { echo "[repo-bootstrap] $*" >&2; }
die() { echo "[repo-bootstrap] ERROR: $*" >&2; exit 1; }

NAME=""
OWNER=eukrit
while [ $# -gt 0 ]; do
  case "$1" in
    --owner) OWNER="${2:-}"; shift 2 ;;
    -*) die "unknown flag: $1" ;;
    *) NAME="$1"; shift ;;
  esac
done
[ -n "$NAME" ] || die "usage: repo-bootstrap.sh <project-name> [--owner eukrit|gocorp1]"
case "$OWNER" in
  eukrit)  CREATE_PATH="user/repos" ;;
  gocorp1) CREATE_PATH="orgs/gocorp1/repos" ;;
  *) die "unknown --owner: '$OWNER' (use eukrit or gocorp1)" ;;
esac
SLUG="$OWNER/$NAME"

# ---- Resolve GitHub token --------------------------------------------------
# Prefer GH_TOKEN env var (set by setup-v5.sh), else fetch from SM, else gh CLI
if [ -z "${GH_TOKEN:-}" ]; then
  if gcloud auth application-default print-access-token >/dev/null 2>&1; then
    log "fetching github-token from Secret Manager..."
    GH_TOKEN=$(gcloud secrets versions access latest \
      --secret="github-token" --project="ai-agents-go" 2>/dev/null) || GH_TOKEN=""
  fi
fi
AUTH_HEADER="Authorization: token ${GH_TOKEN}"

gh_api() {
  # gh_api <method> <path> [--data <json>]
  local method="$1" path="$2"; shift 2
  local data=""
  [ "${1:-}" = "--data" ] && { data="$2"; shift 2; }
  if [ -n "$GH_TOKEN" ]; then
    if [ -n "$data" ]; then
      curl -sf -X "$method" -H "$AUTH_HEADER" -H "Content-Type: application/json" \
        --data "$data" "https://api.github.com/${path}"
    else
      curl -sf -X "$method" -H "$AUTH_HEADER" "https://api.github.com/${path}"
    fi
  elif command -v gh >/dev/null 2>&1; then
    if [ -n "$data" ]; then
      gh api -X "$method" "$path" --input - <<< "$data"
    else
      gh api "$path"
    fi
  else
    die "No GH_TOKEN and no gh CLI. Provide a GitHub token via SM secret 'github-token'."
  fi
}

bind_repo_var() {
  # bind_repo_var <name> <value> — the GitHub API has no PUT-to-upsert route for
  # repo variables: POST .../actions/variables creates, PATCH .../actions/variables/<name>
  # updates. POST first; fall back to PATCH so re-running on an existing repo doesn't break.
  local name="$1" value="$2"
  local data="{\"name\":\"${name}\",\"value\":\"${value}\"}"
  gh_api POST "repos/${SLUG}/actions/variables" --data "$data" >/dev/null 2>&1 && return 0
  gh_api PATCH "repos/${SLUG}/actions/variables/${name}" --data "$data" >/dev/null 2>&1
}

# 1. Create the repo if needed
log "checking if $SLUG exists..."
if gh_api GET "repos/$SLUG" >/dev/null 2>&1; then
  log "$SLUG already exists — reusing"
else
  log "create $SLUG (private)"
  gh_api POST "$CREATE_PATH" --data \
    "{\"name\":\"${NAME}\",\"private\":true,\"auto_init\":false,\"description\":\"Scaffolded from claude-template-v5.\"}" \
    >/dev/null || die "Failed to create repo via GitHub API"
  log "created https://github.com/$SLUG"
fi

# 2. Wire remote if not already set
if ! git remote get-url origin >/dev/null 2>&1; then
  git remote add origin "https://github.com/$SLUG.git"
fi

# 3. Push main if we haven't yet
git fetch origin 2>/dev/null || true
if ! git rev-parse --verify --quiet "refs/remotes/origin/main" >/dev/null 2>&1; then
  log "initial push to main"
  git branch -M main 2>/dev/null || true
  git push -u origin main
fi

# 4. Apply branch protection
log "apply branch protection to the repo's default branch"
if [ -x ./scripts/apply-branch-protection.sh ]; then
  # Seed the standard scaffold checks HERE, not in the script. This is a
  # brand-new repo, so there is nothing to preserve — but the script itself must
  # stay preserve-only, because the same file ships to every existing repo where
  # hardcoded contexts would overwrite that repo's real job names.
  GH_TOKEN="${GH_TOKEN}" \
  REQUIRED_CHECKS="${REQUIRED_CHECKS:-verify,semgrep,trivy-fs,build-check}" \
    ./scripts/apply-branch-protection.sh "$SLUG" || log "WARN: branch protection failed (apply manually)"
fi

# 5. Bind WIF repo vars (best-effort — not all tokens have write:repo scope)
#    These vars only name the provider; whether it ACCEPTS this repo is decided by
#    the provider's attribute condition. It trusts eukrit/* org-wide, so an eukrit
#    scaffold is fine. gocorp1/* repos (scaffolded with --owner gocorp1, or
#    transferred there later) are admitted only by explicit enumeration, and every
#    WIF workflow then fails with "rejected by the attribute condition" until the
#    repo is added. The fix command is in README "Scaffolding outside the eukrit
#    org". Nothing here edits the provider: that changes who can mint tokens for
#    ai-agents-go, so it stays a deliberate manual step.
log "bind WIF repo vars (best-effort)"
if [ "$OWNER" != "eukrit" ]; then
  log "WARN: WIF admits $OWNER/* repos only by explicit enumeration. Before adding a"
  log "      workflow that authenticates to GCP, add '$SLUG' to the provider's"
  log "      attribute condition (README: 'Scaffolding outside the eukrit org')."
fi
bind_repo_var "WIF_PROVIDER" "projects/538978391890/locations/global/workloadIdentityPools/github/providers/github" \
  || log "WARN: could not set WIF_PROVIDER variable (check token scopes)"

# 6. Enable Dependabot auto-merge (repo auto-merge + approve-token secret from SM).
#    Branch protection above already requires the CI checks; this lets Dependabot
#    PRs approve+merge themselves once those checks pass. Best-effort.
log "enable Dependabot auto-merge"
if [ -x ./scripts/setup-dependabot-automerge.sh ]; then
  GH_TOKEN="${GH_TOKEN}" ./scripts/setup-dependabot-automerge.sh "$SLUG" \
    || log "WARN: dependabot auto-merge setup failed (run scripts/setup-dependabot-automerge.sh manually)"
fi

log "DONE — $SLUG bootstrapped"
