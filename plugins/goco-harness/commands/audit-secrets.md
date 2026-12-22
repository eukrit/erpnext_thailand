---
description: Run the secrets-auditor — gitleaks working tree + trufflehog history + Rule 12 posture check (no local credential files, no hardcoded SA-key paths, sanitized error paths). Use pre-release, on demand, or when verify flags a secret.
argument-hint: "[--strict-history]"
allowed-tools: Bash, Read, Glob, Grep, Task
---

Delegate to the `secrets-auditor` sub-agent (via the Task tool):

> Audit this repo for Rule 12 compliance. Run gitleaks on the working tree and
> trufflehog over history ($ARGUMENTS). Check: no `credentials/` dir, no `.env`
> with secret values, no `*_tokens.json` / `ai-agents-go-*.json` / `client_secret_*`
> committed, no hardcoded SA-key file paths in code (must use ADC or SM), and that
> user-facing error paths echo sanitized summaries only. Report findings with
> severity and, for any real secret, the exact Rule 12c rotation steps.

Return the auditor's verdict verbatim. If it returns **STOP**, do not proceed with
any ship/commit until it is resolved.
