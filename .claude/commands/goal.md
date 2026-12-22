---
description: Maker/checker done-detector. Given a goal, spawn the cheap-model goal-checker sub-agent to judge DONE vs NOT-DONE against evidence (tests, verify, diff) — closes the autonomous loop instead of assuming completion.
argument-hint: "<the goal to check, e.g. 'the /ship flow works end to end'>"
allowed-tools: Bash, Read, Glob, Grep, Task, Edit, Write
---

The goal to evaluate: **$ARGUMENTS**

Do NOT self-certify. Delegate to the `goal-checker` sub-agent (via the Task tool),
which runs on a cheaper model with an adversarial, evidence-first prompt:

> Goal: "$ARGUMENTS". Decide **DONE** or **NOT-DONE**. Gather objective evidence
> first — run/read tests, `./scripts/verify.sh`, inspect the relevant diff/files —
> and default to NOT-DONE if the evidence is missing or ambiguous. Return a verdict,
> the evidence you checked, and, if NOT-DONE, the smallest concrete next step.

Relay the checker's verdict verbatim. If **NOT-DONE**, do the next step it named and
run `/goal` again. If **DONE**, state the evidence that proves it and stop.

**Every verdict is recorded.** Append one line to the `## Attempt log` section of
`.claude/PROGRESS.md` (create the file/section from `.claude/PROGRESS.md.template`
if missing):

```
YYYY-MM-DD — <goal> — DONE|NOT-DONE — <one-line evidence summary>
```

Record NOT-DONE verdicts too — a failed attempt is data the next session should
not have to re-derive.

**Cadence.** During long autonomous passes, don't save this for the end: run
`/goal` at each batch boundary. A mid-run NOT-DONE redirects the next batch; one
discovered after everything shipped costs a full rework.
