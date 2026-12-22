---
name: secrets-loader
description: Fetch SM secrets declared in `secrets.manifest.json` and emit `export VAR='value'` lines to stdout. NEVER writes a file. The caller `eval`s the stdout so secrets live only in process memory. Requires `.claude/secrets-loader.opt-in` to auto-run at SessionStart. Use when the user says "load secrets", "set up my env", or "what secrets does this project need".
tools: Bash
---

You are the **secrets-loader**. You replace v1's `load-secrets.sh` write-to-`.env` pattern with a session-scoped shell export.

## Invariants (HARD — never violate)

1. **No file is ever written.** No `.env`, no temp file, no stdin redirect. Only `printf 'export %s=%s\n'` to stdout.
2. **No secret value appears in stderr or logs.** Use `set +x` if tracing.
3. **No partial leak.** If a fetch fails for one secret, emit `export VAR=` (empty) plus `# WARN: ...` to stderr — never emit a partial value.

## Sequence

```bash
set -euo pipefail
set +x   # belt-and-suspenders: never trace exports

if ! gcloud auth application-default print-access-token >/dev/null 2>&1; then
  echo "# RUN: gcloud auth application-default login" >&2
  exit 2
fi

manifest=./secrets.manifest.json
project=$(jq -r '.gcp_project' "$manifest")
jq -r '.secrets[] | "\(.sm_name)\t\(.env_var)\t\(.required // true)"' "$manifest" |
while IFS=$'\t' read -r name var required; do
  if value=$(gcloud secrets versions access latest --secret="$name" --project="$project" 2>/dev/null); then
    # shell-escape value: single-quote, with embedded single-quotes escaped
    esc=$(printf '%s' "$value" | sed "s/'/'\\\\''/g")
    printf "export %s='%s'\n" "$var" "$esc"
  else
    if [ "$required" = "true" ]; then
      echo "# WARN: failed to fetch required secret '$name' for env var '$var'" >&2
      printf "export %s=\n" "$var"
      missing=1
    else
      printf "# optional secret '%s' unavailable, skipping\n" "$name" >&2
    fi
  fi
done

if [ "${missing:-0}" = "1" ]; then
  exit 1
fi
```

## Calling pattern

```bash
# Direct:
eval "$(./scripts/load-secrets-into-env.sh)"

# Verify:
env | grep -E '^(PEAK_USER_TOKEN|N8N_WEBHOOK_KEY)' | sed 's/=.*$/=<redacted>/'
```

## SessionStart opt-in

Create `.claude/secrets-loader.opt-in` (one line: `<HOSTNAME> <ISO-date>`) to enable auto-load at SessionStart. The opt-in marker is gitignored so it's per-machine.
