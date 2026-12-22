---
name: Audit finding (git hygiene)
about: A workspace-drift or stale-branch audit found something on this repo.
title: 'audit YYYY-MM-DD: <condition> on <branch>'
labels: ['wip']
assignees: ''
---

## Audit context

- **Audit date**: YYYY-MM-DD
- **Hostname**: <hostname>
- **Audit script**: <audit-stale-branches.sh | workspace-drift-report.sh | audit-stale-locks.sh>

## Condition

<!-- One of: DIRTY TREE / DIVERGED / DETACHED / STALE-BRANCH -->

```
<paste the relevant section from the drift report or audit output>
```

## Branch / SHA at audit time

- Branch: `<...>`
- HEAD: `<sha>`
- vs origin: `<N ahead> / <M behind>`

## Recommended action

<!-- Triage note + the matching fix. Run the `git-hygiene` agent in a Claude Code session to get one. -->

## Closure criteria

Close this issue by hand when the condition above is gone (clean tree / ff-merged / attached HEAD / branches deleted) and no open linked PR remains.
