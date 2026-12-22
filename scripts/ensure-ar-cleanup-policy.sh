#!/usr/bin/env bash
# Give this repo's Artifact Registry repository the fleet cleanup policy.
#
# WHY THIS EXISTS
# ---------------
# Measured 2026-12-08 in ai-agents-go: 94 Docker repositories, 1,523 GB, and not
# one had a cleanup policy. Every Cloud Build push was kept for ever. Images were
# the fifth-largest line on the bill (cloud-computing
# docs/reports/cloud-savings-and-migration-2026-12.html, item 2). The policy was
# applied to all 94 by hand that day; this script is what stops repo 95 starting
# without one. The fleet check is
# `workspace-bootstrap/scripts/fleet/repo-health-audit.sh --ar-cleanup`.
#
# THE POLICY (scripts/ar-cleanup-policy.json)
# -------------------------------------------
#   keep   the 5 newest versions of every package;
#   keep   any version tagged `latest*`, and any tag starting with `keep-` (the fleet tags
#          every digest a Cloud Run service, job or function runs as
#          `keep-live-<digest12>`, and a person can pin anything the same way);
#   delete untagged versions older than 14 days;
#   delete tagged versions older than 30 days.
# A Keep rule always beats a Delete rule. The 30-day floor on tagged deletes is
# deliberate: a revision that serves traffic is normally one of the 5 newest,
# but a pinned or rolled-back revision may not be, and 30 days is time for the
# weekly re-tag to protect it.
#
# BEHAVIOUR
# ---------
# Idempotent and never fatal: it is called from cloudbuild.yaml after the push,
# and an image-retention chore must never fail a deploy. A repository that
# already has ANY cleanup policy is left alone (its owner may have tuned it)
# unless --force. A missing repository or a missing permission is a WARN and
# exit 0.
#
# Usage:
#   scripts/ensure-ar-cleanup-policy.sh                       # _AR_REPO/_REGION from cloudbuild.yaml
#   scripts/ensure-ar-cleanup-policy.sh --repo X --location asia-southeast1 [--project ai-agents-go]
#   ... --force      replace an existing policy with the fleet one
#   ... --dry-run    print what it would do; change nothing
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POLICY="$HERE/ar-cleanup-policy.json"
REPO=""; LOC=""; PROJECT="${GCP_PROJECT_ID:-ai-agents-go}"; FORCE=0; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)     REPO="${2:-}"; shift 2 ;;
    --location) LOC="${2:-}"; shift 2 ;;
    --project)  PROJECT="${2:-}"; shift 2 ;;
    --force)    FORCE=1; shift ;;
    --dry-run)  DRY=1; shift ;;
    -h|--help)  sed -n '2,40p' "$0"; exit 0 ;;
    *)          echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

say()  { echo "[ar-cleanup] $*"; }
warn() { echo "[ar-cleanup] WARN: $*" >&2; }

# Default to the values cloudbuild.yaml deploys with, so a bare call does the right thing.
sub() { [ -f cloudbuild.yaml ] && sed -n "s/^[[:space:]]*$1:[[:space:]]*['\"]\{0,1\}\([^'\"#]*\)['\"]\{0,1\}.*/\1/p" cloudbuild.yaml | head -1 | tr -d ' \r'; }
[ -n "$REPO" ] || REPO="$(sub _AR_REPO)"
[ -n "$LOC" ]  || LOC="$(sub _REGION)"
[ -n "$LOC" ]  || LOC=asia-southeast1
case "$REPO" in ''|*'{{'*) warn "no Artifact Registry repo named (pass --repo, or set _AR_REPO in cloudbuild.yaml)"; exit 0 ;; esac
[ -f "$POLICY" ] || { warn "missing $POLICY"; exit 0; }
command -v gcloud >/dev/null 2>&1 || { warn "gcloud not on PATH; nothing done"; exit 0; }

have="$(gcloud artifacts repositories describe "$REPO" --location="$LOC" --project="$PROJECT" \
         --format='value(name.basename(),cleanupPolicies.len())' 2>/dev/null)" || {
  warn "repository $LOC/$REPO not found in $PROJECT, or no permission to read it; nothing done"; exit 0; }
n="$(printf '%s' "$have" | awk '{print ($2=="" ? 0 : $2)}')"
if [ "${n:-0}" != "0" ] && [ "$FORCE" = "0" ]; then
  say "$LOC/$REPO already has $n cleanup rule(s); left alone (--force replaces them)"; exit 0
fi
if [ "$DRY" = "1" ]; then
  say "would apply $(basename "$POLICY") to $PROJECT/$LOC/$REPO (live, not dry-run)"; exit 0
fi
if gcloud artifacts repositories set-cleanup-policies "$REPO" --location="$LOC" --project="$PROJECT" \
     --policy="$POLICY" --no-dry-run --quiet >/dev/null 2>&1; then
  say "applied the fleet cleanup policy to $PROJECT/$LOC/$REPO"
else
  warn "could not set the cleanup policy on $LOC/$REPO (needs artifactregistry.repositories.update); nothing done"
fi
exit 0
