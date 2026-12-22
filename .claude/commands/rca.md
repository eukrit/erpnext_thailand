---
description: Root-cause a bug before fixing it (workspace Rule 68) — reproduce, test hypotheses with commands, fix the cause, sweep the class, prove it red/green, and fill the PR's Fix section.
argument-hint: "<the symptom, e.g. 'hub page shows yesterday's date on Windows'>"
allowed-tools: Bash, Read, Glob, Grep, Edit, Write, Task
---

Symptom: **$ARGUMENTS**

Work through these steps in order. Do not edit the fix until step 4. Every claim you make cites
a command you ran (with its output) or a file:line you read. Label anything else **inferred**.

1. **Reproduce.** Run the smallest command that shows the failure, and paste its output. If
   you cannot reproduce it, stop and say so: a fix for a failure you never saw is a guess.
2. **Write the failing test first.** Add or extend a test under `tests/` that fails for the
   reported reason. Run it and paste the failure. This is the "red" half of the evidence.
3. **Find the cause.** List 2–4 hypotheses. For each, name the command or read that would
   confirm or rule it out, run it, and record the result. Keep going until you can point to a
   **file:line and the mechanism**: "X does Y, so when Z, the output is W". "X was wrong" is a
   symptom, not a cause. Then ask "why did nothing catch this?" and name the check that should
   have failed.
4. **Fix the cause.** Change the line that causes the failure, not the place it shows up.
   Retries, wider allowlists, special cases and swallowed exceptions are symptom patches. Use one
   only if the cause is outside this repo, and then say where the cause is and open the fix
   there (workspace Rule 21: fix shared code at its source).
5. **Sweep the class.** Search for every other instance of the same cause (`rg`, `git grep`).
   Fix them all in this change, and record the command and the hit count. If the class can come
   back, add a guard that fails on it (in `verify.sh` or a `scripts/check-*.sh`), so the answer
   to "why did nothing catch this?" is now "this check".
6. **Prove it.** Run the new test (green) and `./scripts/verify.sh`. Then run
   `PR_TITLE="fix: …" PR_BODY="<the Fix section>" ./scripts/check-fix-evidence.sh origin/main`,
   which runs your test against the base branch (must fail) and this branch (must pass).
7. **Check it independently.** Run `/goal "<symptom> is fixed at its root cause"`. If NOT-DONE,
   do its next step and run it again.
8. **Write it down.** Fill the PR template's **Fix** section, and put the same five lines in the
   `BUILD_LOG.md` entry:

   ```
   Symptom:        <observed output>
   Root cause:     <file:line> — <mechanism>
   Why not caught: <the check that should have failed, and the guard you added>
   Class sweep:    <command> → <N hits, all fixed>
   Evidence:       <test> red on base (exit N), green on PR; verify.sh PASS
   ```
