---
description: Session-start hygiene — the checks the SessionStart hook used to run (the Desktop app does not run local hooks). Fetch/prune, report branch + dirty state, assert the gcloud project, surface PROGRESS.
argument-hint: (no args)
allowed-tools: Bash(git fetch:*), Bash(git status:*), Bash(git log:*), Bash(gcloud config get-value:*), Bash(./scripts/fix-line-endings.sh:*), Read
---

You are running **session-start hygiene**. On the terminal CLI this is a `SessionStart`
hook; the Desktop app does not execute local hooks, so this command does it explicitly.

Run these and report a compact status block — **do not auto-commit or push anything**:

- Fetch & prune: !`git fetch --prune --quiet 2>&1 | tail -3; echo "(fetched)"`
- Branch & tracking: !`git status -sb | head -1`
- Uncommitted changes: !`git status --porcelain | head -40`
- Recently touched (2 days): !`git log --since=2.days --name-only --pretty=format: 2>/dev/null | sort -u | sed '/^$/d' | head -30`
- gcloud project tripwire: !`gcloud config get-value project 2>/dev/null`
- Line endings: !`./scripts/fix-line-endings.sh 2>&1 | tail -3`

Then read `@.claude/PROGRESS.md` and `@PROJECT_INDEX.md` if they exist.

Report exactly:
1. **Branch** and whether the tree is **clean/dirty** (list dirty files if any).
2. **gcloud project** — must be `ai-agents-go` (`ai-agents-eukrit` belongs to the `eukrit-expenses` folder; `kids` reads one secret from it). If it drifted, do **not** tell the user to run `gcloud config set project` — that writes the machine-wide config and repoints every other session. Tell them to pin it per process: `export CLOUDSDK_CORE_PROJECT=ai-agents-go` (this shell) or `--project ai-agents-go` (one call).
3. **Current version** (top of `BUILD_LOG.md`) and the **top 1–3 open tasks** from PROGRESS.
4. **Recent attempts** — the last few `## Attempt log` lines from PROGRESS, NOT-DONE
   entries first, so failed work isn't re-derived. Skip silently if the section is empty.
5. **Line endings** — mention this ONLY if files were repaired or skipped. The Desktop
   harness writes `CLAUDE.md` and `.claude/**` with CRLF in a session worktree even though
   `.gitattributes` says `eol=lf`, and `git status` still reports clean, so it is invisible
   until a byte-level check trips over it. A repair is normal and needs no commit — the
   blobs were already LF. Report skipped files, though: those have uncommitted changes and
   were deliberately left alone.
