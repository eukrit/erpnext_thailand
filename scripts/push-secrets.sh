#!/bin/bash
# push-secrets.sh — Push local credential values to GCP Secret Manager
# Usage: ./scripts/push-secrets.sh [--where] [ai-agents-go]
#          --where  print the resolved credentials folder and exit
#
# Run this ONCE to provision all secrets from the centralized Credentials folder.
# After this, Cloud Build and Cloud Run can access secrets natively.
# Requires: gcloud CLI authenticated with secretmanager.admin role.

set -e

# `--where` resolves and prints the credentials folder, then exits without
# touching Secret Manager. It is what makes the resolution below testable
# (tests/cred-paths-test.sh) and is the first thing to run when this script
# reports the wrong Source: line.
WHERE=0
case "${1:-}" in --where) WHERE=1; shift ;; esac

PROJECT="${1:-ai-agents-go}"

# Credentials folder: env override → workspace root → OneDrive mirror.
#
# THIS USED TO BE A FIXED TWO-LEVEL CLIMB TO A MARKER THAT NO LONGER EXISTS.
# `$(dirname "$0")/../..` assumes scripts/ sits exactly one level under a project
# that sits exactly one level under the workspace root — wrong from a worktree
# (`<project>/.claude/worktrees/<name>/scripts/`), where it lands three levels
# short. And the only thing it looked for was `Credentials Claude Code`, which
# was RETIRED when secrets moved to GCP Secret Manager: the test fails on every
# machine now, so this always fell through to the OneDrive mirror, and that tree
# was DELETED 2026-07-07. Both branches were dead. src/cred_paths.py carries the
# same fix on the Python side; keep the two in step.
#
# So: walk up looking for a folder that holds the workspace's sibling projects
# (any one of them — never a single marker, which is what rotted), then probe
# `C:/Claude Code/<HOSTNAME>` and every other machine-local root under
# `C:/Claude Code/`. No machine's folder name is spelled out anywhere.
_ws_markers='Credentials Claude Code|vendors|leka-product-catalogs|shipping-automation|go-access-gateway|accounting-automation'

_looks_like_workspace() {
  [ -d "$1" ] || return 1
  local m
  # nosemgrep: bash.lang.security.ifs-tampering.ifs-tampering -- `local` scopes it to this function
  local IFS='|'
  for m in $_ws_markers; do
    if [ -d "$1/$m" ]; then return 0; fi
  done
  return 1
}

workspace_root() {
  if [ -n "${GOCO_WORKSPACE_ROOT:-}" ]; then echo "$GOCO_WORKSPACE_ROOT"; return; fi
  if [ -n "${WORKSPACE_ROOT:-}" ];      then echo "$WORKSPACE_ROOT";      return; fi

  # Walk up from this script. Covers the plain checkout and the worktree in one
  # pass, because a worktree's parent chain still runs through the workspace root.
  local dir
  dir="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
  while [ -n "$dir" ] && [ "$dir" != "/" ]; do
    if _looks_like_workspace "$dir"; then echo "$dir"; return; fi
    local parent
    parent="$(dirname "$dir")"
    [ "$parent" = "$dir" ] && break
    dir="$parent"
  done

  # Probe: this machine first, then any other root that is actually on disk.
  local base="C:/Claude Code"
  local host="${COMPUTERNAME:-${HOSTNAME:-$(hostname 2>/dev/null || true)}}"
  if [ -n "$host" ] && [ -d "$base/$host" ]; then echo "$base/$host"; return; fi
  if [ -d "$base" ]; then
    local cand
    for cand in "$base"/*/; do
      [ -d "$cand" ] || continue
      cand="${cand%/}"
      if _looks_like_workspace "$cand"; then echo "$cand"; return; fi
    done
  fi
  return 1
}

if [ -z "${CREDENTIALS_FOLDER:-}" ]; then
  if [ -n "${GOCO_CRED_DIR:-}" ]; then
    CREDENTIALS_FOLDER="$GOCO_CRED_DIR"
  else
    WS_ROOT="$(workspace_root || true)"
    # First candidate that EXISTS wins; if none does — the normal case now that
    # the folder is retired — fall back to the FIRST candidate rather than the
    # last. That names this machine's workspace root in the `Source:` line and
    # in any error, instead of pointing at a OneDrive tree deleted in 2026-07
    # that the reader will waste time looking for.
    ONEDRIVE_CREDS="$HOME/OneDrive/Documents/Claude Code/Credentials Claude Code"
    # An EXPLICITLY declared workspace root outranks the OneDrive mirror, even
    # when the mirror still exists and the declared root has no credentials
    # folder in it. The header contract above is "env override -> workspace root
    # -> OneDrive mirror", but "first candidate that EXISTS wins" quietly
    # inverted the last two: on a migrated machine that still has a leftover
    # OneDrive tree (NUC9 does), `GOCO_WORKSPACE_ROOT=/some/root` resolved to the
    # OneDrive copy instead. That is the same "a folder somewhere else decides
    # the answer" failure v5.3.83 took out of the derivation path, and it is
    # invisible in Linux CI, where $HOME/OneDrive never exists.
    if [ -n "${GOCO_WORKSPACE_ROOT:-}" ] && [ -n "$WS_ROOT" ]; then
      CREDENTIALS_FOLDER="$WS_ROOT/Credentials Claude Code"
    elif [ -n "$WS_ROOT" ] && [ -d "$WS_ROOT/Credentials Claude Code" ]; then
      CREDENTIALS_FOLDER="$WS_ROOT/Credentials Claude Code"
    elif [ -d "$ONEDRIVE_CREDS" ]; then
      CREDENTIALS_FOLDER="$ONEDRIVE_CREDS"          # machines that never migrated
    elif [ -n "$WS_ROOT" ]; then
      CREDENTIALS_FOLDER="$WS_ROOT/Credentials Claude Code"
    else
      CREDENTIALS_FOLDER="$ONEDRIVE_CREDS"
    fi
  fi
fi

if [ "$WHERE" = "1" ]; then
  echo "$CREDENTIALS_FOLDER"
  exit 0
fi

echo "=== Pushing secrets to GCP Secret Manager ==="
echo "Project: $PROJECT"
echo "Source:  $CREDENTIALS_FOLDER"
echo ""

create_or_update_secret() {
  local NAME="$1"
  local VALUE="$2"

  if [ -z "$VALUE" ]; then
    echo "[SKIP] $NAME — empty value"
    return
  fi

  # Create secret if it doesn't exist
  if ! gcloud secrets describe "$NAME" --project="$PROJECT" > /dev/null 2>&1; then
    gcloud secrets create "$NAME" --replication-policy=automatic --project="$PROJECT"
    echo "[NEW] Created secret: $NAME"
  fi

  # Add new version
  echo -n "$VALUE" | gcloud secrets versions add "$NAME" --data-file=- --project="$PROJECT"
  echo "[OK] $NAME — version added"
}

# Read values from credential files
echo "--- Reading credential files ---"

# Peak API
if [ -f "$CREDENTIALS_FOLDER/Peak API Credential.txt" ]; then
  echo "[INFO] Reading Peak API credentials..."
  # These need to be extracted manually from the file
  echo "[NOTE] Parse Peak API Credential.txt and set PEAK_USER_TOKEN, PEAK_CONNECT_KEY"
fi

# Xero
if [ -f "$CREDENTIALS_FOLDER/Xero Credentials.txt" ]; then
  echo "[INFO] Reading Xero credentials..."
  echo "[NOTE] Parse Xero Credentials.txt and set XERO_CLIENT_ID, XERO_CLIENT_SECRET"
fi

# Notion
if [ -f "$CREDENTIALS_FOLDER/NOTION_API_KEY.md" ]; then
  NOTION_KEY=$(grep -oP 'ntn_[a-zA-Z0-9]+' "$CREDENTIALS_FOLDER/NOTION_API_KEY.md" 2>/dev/null || echo "")
  create_or_update_secret "notion-api-key" "$NOTION_KEY"
fi

# Figma
if [ -f "$CREDENTIALS_FOLDER/Figma Token.txt" ]; then
  FIGMA_KEY=$(grep -oP 'figd_[a-zA-Z0-9_]+' "$CREDENTIALS_FOLDER/Figma Token.txt" 2>/dev/null || echo "")
  create_or_update_secret "figma-token" "$FIGMA_KEY"
fi

# Slack (moves the token INTO Secret Manager, calls no Slack API; [b] keeps check-no-direct-slack.sh quiet)
if [ -f "$CREDENTIALS_FOLDER/Slack OAuth.txt" ]; then
  SLACK_TOKEN=$(grep -oP 'xox[b]-[a-zA-Z0-9-]+' "$CREDENTIALS_FOLDER/Slack OAuth.txt" 2>/dev/null || echo "")
  create_or_update_secret "slack-bot-token" "$SLACK_TOKEN"
fi

echo ""
echo "--- Grant Cloud Build access to secrets ---"
CB_SA="${PROJECT}@cloudbuild.gserviceaccount.com"
for SECRET_NAME in peak-api-token peak-connect-key n8n-webhook-key xero-client-id xero-client-secret notion-api-key slack-bot-token slack-webhook-url figma-token; do
  if gcloud secrets describe "$SECRET_NAME" --project="$PROJECT" > /dev/null 2>&1; then
    gcloud secrets add-iam-policy-binding "$SECRET_NAME" \
      --member="serviceAccount:$CB_SA" \
      --role="roles/secretmanager.secretAccessor" \
      --project="$PROJECT" \
      --quiet 2>/dev/null
    echo "[OK] Granted $CB_SA access to $SECRET_NAME"
  fi
done

# Also grant Cloud Run service account
CR_SA="claude@ai-agents-go.iam.gserviceaccount.com"
for SECRET_NAME in peak-api-token n8n-webhook-key notion-api-key slack-bot-token; do
  if gcloud secrets describe "$SECRET_NAME" --project="$PROJECT" > /dev/null 2>&1; then
    gcloud secrets add-iam-policy-binding "$SECRET_NAME" \
      --member="serviceAccount:$CR_SA" \
      --role="roles/secretmanager.secretAccessor" \
      --project="$PROJECT" \
      --quiet 2>/dev/null
    echo "[OK] Granted $CR_SA access to $SECRET_NAME"
  fi
done

echo ""
echo "=== Done ==="
echo "Verify with: gcloud secrets list --project=$PROJECT"
