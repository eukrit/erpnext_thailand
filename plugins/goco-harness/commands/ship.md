---
description: Release flow — the work the Stop hook used to do. (Do NOT assume Desktop runs no hooks: a user-scope Stop hook fired in a Desktop worktree session on NCORE100 on 2026-09-25 — see CLAUDE.md.) Bump semver, update BUILD_LOG, regenerate hub/build-summary/architecture, run verify, then commit + CI-gate + admin-merge if opted in.
argument-hint: "[patch|minor|major] optional summary"
allowed-tools: Bash, Read, Edit, Glob, Grep, Task
---

You are shipping a release. On the terminal CLI the `Stop` hook runs
`auto-commit-and-merge.sh`; the Desktop app does not run hooks, so **shipping is an
explicit command** — this one.

Ship **once per logical deliverable, not once per turn.** A document still under
revision is published from its branch with `sync-pages-to-gcs.sh` and shipped when
accepted — see CLAUDE.md, *Document deliverables*.

Delegate to the `release-shipper` sub-agent (via the Task tool) with this instruction:

> Ship a release. Bump level: **$1** (default: infer from `git diff main --stat` —
> PATCH for fix/docs/chore, MINOR for any feat or new `src/` file, MAJOR for
> `BREAKING CHANGE`). Summary hint: "$ARGUMENTS". Follow your standard sequence:
> version bump → BUILD_LOG entry → regenerate build-summary + architecture + hub →
> `./scripts/verify.sh --ci-mode` → hand off to `auto-commit-and-merge.sh`
> (which honors `.claude/autocommit.opt-in`, respects "draft only"/"don't push",
> gitleaks-scans, pushes, gates on CI via `check-ci-status.sh`, then admin-merges).
> Never ship if verify failed or `secrets-auditor` said STOP. Never force-push.

**When the ship leaves an open PR** (a feature branch, or one the Rule 5i firewall
created), turn on GitHub's native auto-merge for it instead of polling CI:
`./scripts/enable-pr-automerge.sh <pr>` -- add `--user-asked` only when the user asked for
auto-merge this turn. A PR whose author is an admin of the repo (every session pushes as the
owner's admin account) needs neither the opt-in marker nor `--user-asked` (owner instruction
2026-11-20). It refuses on `.claude/automerge.opt-out` (not on
`.claude/autocommit.opt-out`, which stops only the Stop hook; owner 2026-11-23), on a PR by a non-admin with no
marker or `--user-asked`, when the repo disallows auto-merge, on a PR labelled
`automerge-hold`, and when the base branch has no required status checks; a PR that is
already CLEAN is squash-merged on the spot (workspace Rule 5). Report what it printed,
refusal included.

**Then turn on Auto-fix for that PR** (workspace Rule 35). In the Claude desktop app, call
`mcp__ccd_pr__get_status`; if it does not report the PR, bind it with `mcp__ccd_pr__bind_pr`;
then call `mcp__ccd_pr__set_monitor` with the PR's `url` and `auto_fix: true`, without asking
first. The app then wakes the session on a CI failure, merge conflict or review comment. Where
those tools are missing, say that Auto-fix is off for this PR. Do not poll CI instead.

**After every push an Auto-fix wake-up makes on that PR**, run the script again, pinned to
the commit you just pushed and verified: `./scripts/enable-pr-automerge.sh <pr> --head
"$(git rev-parse HEAD)"` (plus `--user-asked` only if the user asked for auto-merge). GitHub
keeps auto-merge armed across your pushes, so this is usually a no-op; it arms a PR that was
opened without it, and squash-merges one that is already CLEAN on exactly that commit. All
the refusals above still apply. What the push was for decides whether to re-arm:

| The push | Then |
|---|---|
| fixes a CI failure | re-arm with `--head` |
| resolves a merge conflict by Rule 34 (default branch's copy of generated files, both sides of hand-written files kept, `verify.sh` passed on the merged tree) | re-arm with `--head` |
| resolves a conflict by choosing between two edits to the same hand-written lines | `--hold`, and say which file and why |
| answers a review comment, or the wake-up was a review comment | `--hold`; the reviewer decides. Do not re-arm in the same turn |

`--hold` disarms auto-merge, labels the PR `automerge-hold`, and needs no marker. The label
makes the hold last: every later run refuses a labelled PR, so a CI-fix wake-up next turn
cannot re-arm it. Only a person removing the label releases it. It is still best effort: a PR
whose checks went green before the comment arrived may already have merged, because branch
protection here requires checks, not reviews. Never use `--admin`, and never merge around a
red check.

`--head` is an exact pin only for the immediate squash-merge of a CLEAN PR. For auto-merge
GitHub checks the sha once, when arming. A later push by a writer keeps auto-merge armed, and
that commit merges once the required checks pass on it: the checks gate it, not the pin.

If the user said "draft only" / "don't push" this turn, pass that through and stop
after `verify.sh` — do not commit or push.

Report: per-step ✓/✗, the new version, commit SHA(s), and PR URL if the Rule 5i
firewall created one.
