#!/usr/bin/env bash
# ============================================================================
# ntn-auth.sh — stdout-only Notion token exporter (ntn CLI + notion scripts)
# ============================================================================
# Fetches SM secret `notion-api-key` via ADC and emits shell `export` lines for:
#   NOTION_API_TOKEN  — the Notion CLI (`ntn`) reads this
#   NOTION_API_KEY    — python notion helpers read this (os.environ.get, no default)
# eval the output into your shell:
#
#   eval "$(./scripts/ntn-auth.sh)"
#
# Or auto-load every shell by putting that line in ~/.bashrc (bash) or setting
# $env:NOTION_API_TOKEN/$env:NOTION_API_KEY from the same `gcloud secrets
# versions access` call in your PowerShell $PROFILE.
#
# NEVER writes a file; nothing at rest; fetched live so a rotation (new enabled
# SM version) is picked up on the next run. Fail-closed: on any fetch failure it
# emits nothing and exits non-zero, so the vars stay unset and downstream tools
# fail closed rather than run on a stale or blank key. Sibling of
# load-secrets-into-env.sh — use when you want only the Notion token without
# declaring it in secrets.manifest.json.
# ============================================================================
set -euo pipefail
set +x   # belt-and-suspenders — never trace the exported value

secret="${1:-notion-api-key}"
project="${GCP_PROJECT_ID:-ai-agents-go}"

if ! gcloud auth application-default print-access-token >/dev/null 2>&1; then
  echo "# RUN: gcloud auth application-default login" >&2
  exit 2
fi

if value=$(gcloud secrets versions access latest --secret="$secret" --project="$project" 2>/dev/null); then
  # shell-escape value: single-quote, embedded single-quotes -> '\''
  esc=$(printf '%s' "$value" | sed "s/'/'\\\\''/g")
  printf "export NOTION_API_TOKEN='%s'\n" "$esc"
  printf "export NOTION_API_KEY='%s'\n" "$esc"
else
  echo "# ERROR: could not fetch secret '$secret' from project '$project'" >&2
  exit 2
fi
