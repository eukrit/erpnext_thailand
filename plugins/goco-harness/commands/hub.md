---
description: Regenerate the three first-class artifacts — build-summary, architecture (if structure changed), and the hub page — then report what changed so it can be committed.
argument-hint: (no args)
allowed-tools: Bash(./scripts/generate-build-summary.sh:*), Bash(./scripts/generate-architecture-page.sh:*), Bash(./scripts/generate-hub-page.sh:*), Bash(git status:*), Bash(git diff:*), Read
---

Regenerate the per-project HTML artifacts (Rule 4 / Rule 13):

- Build summary: !`./scripts/generate-build-summary.sh 2>&1 | tail -3`
- Architecture: !`./scripts/generate-architecture-page.sh 2>&1 | tail -3`
- Hub page: !`./scripts/generate-hub-page.sh 2>&1 | tail -3`
- What changed: !`git status --porcelain docs/ 2>&1`

Report which of `docs/build-summary.html`, `docs/architecture.html`, `docs/hub.html`
(and `docs/hub.live.html` if present) changed. Remind: the hub is the source of
truth for what `gateway.goco.bz/<project-id>/` shows — commit the diff in the same
change, or `/verify` will fail the hub-freshness check.
