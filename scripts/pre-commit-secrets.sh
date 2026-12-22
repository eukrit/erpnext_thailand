#!/usr/bin/env bash
# ============================================================================
# pre-commit-secrets.sh — block commits that stage a credential pattern.
# ============================================================================
# Installed into .git/hooks/pre-commit by setup-v5.sh and migrate-to-v5.sh.
# This is the v4 successor to pre-commit-machine-lock.sh: the active-machine
# lock (Rule 5h) and reconciliation checks were OneDrive-era and have been
# retired. The Rule 12 staged secret-scan defense is preserved here.
# Bypass with --no-verify only when you know what you're doing — pre-push-guard
# will still fire on push.
# ============================================================================
set -euo pipefail

# 1. Gitleaks --staged (Rule 12)
if command -v gitleaks >/dev/null 2>&1; then
  if ! gitleaks protect --staged --no-banner --redact 2>/dev/null; then
    cat >&2 <<EOF
STOP: gitleaks found a staged credential pattern.
   Run \`gitleaks protect --staged --no-banner\` to see the finding.
   Remove the credential, rotate it (Rule 12c), and try again.
EOF
    exit 1
  fi
else
  echo "[pre-commit] WARN: gitleaks not installed — skipping staged scan. Install: https://github.com/gitleaks/gitleaks" >&2
fi

# 2. Credential blocklist (always-block, even if gitleaks missed)
staged=$(git diff --cached --name-only --diff-filter=A 2>/dev/null || true)
if [ -n "$staged" ]; then
  # Block real env files (.env, .env.local, .env.prod, …) but EXEMPT the two
  # committed non-secret config files (.gitignore allowlists !.env.public and
  # !.env.public.example). The grep -vE filter strips those exact names back out
  # of the matched set without weakening any other credential pattern.
  blocked=$(echo "$staged" | grep -E '^(ai-agents-go-[A-Za-z0-9._-]+\.json|ai-agents-eukrit-[A-Za-z0-9._-]+\.json|adc[^/]*\.json|[^/]*-adc\.json|application_default_credentials\.json|[^/]*-key\.json|client_secret_[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com\.json|[a-z_-]+_tokens?\.json|\.env(\.[a-z]+)?$|credentials/.*)' | grep -vE '^\.env\.public(\.example)?$' || true)
  if [ -n "$blocked" ]; then
    cat >&2 <<EOF
STOP: credential blocklist matched these newly-added paths:
$(printf '  %s\n' $blocked)
   These patterns are forbidden in every project. Move secret values to
   GCP Secret Manager and reference them via secrets.manifest.json.
EOF
    exit 1
  fi
fi

exit 0
