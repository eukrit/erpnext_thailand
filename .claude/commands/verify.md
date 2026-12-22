---
description: Run the pre-push verification suite (exec-bit guard, gitleaks, trufflehog history, secrets-manifest, hub freshness, .gitignore, self-check) and summarize failures.
argument-hint: "[--ci-mode] [--secrets-only]"
allowed-tools: Bash(./scripts/verify.sh:*), Read
---

Run the verification suite and report the result.

- Execute: !`./scripts/verify.sh $ARGUMENTS 2>&1 | tail -40`

Then:
1. State **PASS** or **FAIL** plainly.
2. On FAIL, list each failing check from the output and the exact fix (the script
   prints actionable hints — surface them verbatim, do not paraphrase away detail).
3. Do **not** attempt to "fix" by weakening a check. If a secret was found, treat it
   as a Rule 12 incident and recommend `/audit-secrets`.
