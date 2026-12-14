#!/usr/bin/env bash
# ============================================================================
# load-secrets-into-env.sh — stdout-only secret exporter
# ============================================================================
# Reads secrets.manifest.json, fetches SM values via gcloud, and emits shell
# `export VAR='value'` lines to stdout. The caller `eval`s the output:
#
#   eval "$(./scripts/load-secrets-into-env.sh)"
#
# NEVER writes a file. Replaces v1's load-secrets.sh.
#
# Exit: 0 all required secrets fetched · 1 a required secret failed (its
# variable is exported EMPTY and a `# WARN` line goes to stderr) · 2 setup
# error (no manifest, no ADC, unreadable manifest).
# ============================================================================
set -euo pipefail
set +x   # belt-and-suspenders — never trace exports

manifest="${1:-./secrets.manifest.json}"
[ -f "$manifest" ] || { echo "# ERROR: $manifest not found" >&2; exit 2; }

if ! gcloud auth application-default print-access-token >/dev/null 2>&1; then
  echo "# RUN: gcloud auth application-default login" >&2
  exit 2
fi

# Native jq on Windows (1.8.2, measured on NUC11 2026-09-24) ends every line
# with CRLF. Everything read from the MANIFEST is therefore stripped of CR —
# without it the last TSV field arrived as "true<CR>", so a missing REQUIRED
# secret was treated as optional and the script exited 0. Secret values are
# never passed through tr.
project="$(jq -r '.gcp_project' "$manifest" | tr -d '\r')"
[ -n "$project" ] && [ "$project" != "null" ] || { echo "# ERROR: gcp_project missing in $manifest" >&2; exit 2; }

# One row per secret: sm_name, env_var, required.
#   required — only an explicit `false` makes a secret optional. Absent, null or
#   anything else is required (fail closed). Not `.required // true`: jq's `//`
#   treats false like null, so `"required": false` came out as "true".
# The rows are captured FIRST and the loop reads a here-string, never
# `jq ... | while`: the right-hand side of a pipe runs in a subshell, so the
# `missing=1` set inside it never reached `exit $missing` (always exit 0).
# Capturing first also keeps a jq failure (no .secrets array) fatal under
# pipefail; `while ... done < <(jq ...)` would have swallowed it.
if ! rows=$(jq -r '.secrets[] | [.sm_name, .env_var, ((.required == false) | not | tostring)] | @tsv' "$manifest" | tr -d '\r'); then
  echo "# ERROR: could not read .secrets[] from $manifest" >&2
  exit 2
fi

missing=0
while IFS=$'\t' read -r name var required; do
  # Defensive: strip a trailing CR from each field even though rows is clean.
  name=${name%$'\r'}; var=${var%$'\r'}; required=${required%$'\r'}
  [ -n "$name" ] || continue   # an empty .secrets[] yields one empty line
  if value=$(gcloud secrets versions access latest --secret="$name" --project="$project" 2>/dev/null); then
    # shell-escape value: single-quote, embedded single-quotes -> '\''
    esc=$(printf '%s' "$value" | sed "s/'/'\\\\''/g")
    printf "export %s='%s'\n" "$var" "$esc"
  else
    if [ "$required" = "true" ]; then
      echo "# WARN: failed to fetch required secret '$name' for '$var'" >&2
      printf "export %s=\n" "$var"
      missing=1
    else
      echo "# optional secret '$name' unavailable, skipping" >&2
    fi
  fi
done <<< "$rows"

exit $missing
