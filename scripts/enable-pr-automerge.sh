#!/usr/bin/env bash
# enable-pr-automerge.sh -- turn on GitHub's native auto-merge (squash) for one PR, fail closed.
#
# Workspace Rule 5 (go-access-gateway sop/rules.md). Native auto-merge is not the Stop hook's
# auto-commit-and-merge.sh: it commits nothing from the working tree, it merges exactly the PR
# that was opened, and GitHub itself waits for the base branch's required checks. That is why
# it may be used by default where auto-commit stays off by default.
#
# Refuses (exit 1, nothing enabled, nothing merged) unless ALL of these hold:
#   - no .claude/automerge.opt-out in this checkout. This is the native-auto-merge brake.
#     .claude/autocommit.opt-out does NOT stop it (owner instruction 2026-11-23): that marker
#     stops the Stop hook's working-tree auto-commit, whose failures (merging before CI
#     started, sweeping unreviewed files, eukrit/vendors #207/#235) native auto-merge cannot
#     have -- it commits nothing and GitHub waits for the required checks.
#   - one of: the PR's author holds `admin` on the repo (owner instruction 2026-11-20:
#     every session pushes as the owner's own account, an admin of every repo, so its
#     PRs auto-merge by default); .claude/autocommit.opt-in exists; or --user-asked
#     (the user asked for THIS PR). The author's permission is read from
#     `repos/{o}/{r}/collaborators/{author}/permission`; a read that fails refuses.
#     A PR by anyone else (a collaborator with write, a bot) is left alone.
#   - the repo allows auto-merge (allow_auto_merge; scripts/setup-dependabot-automerge.sh sets it)
#   - the PR's base branch has at least one required status check. Without one, "auto-merge"
#     means "merge now on nothing" (7 repos had no workflows at all on 2026-10-05). A read that
#     fails -- unprotected branch, no access, network -- refuses; it never reads as "fine".
#
# A PR that is already CLEAN (its required checks passed) cannot take auto-merge: GitHub
# answers "Pull request is in clean status". It is squash-merged now instead, which is exactly
# what auto-merge would have done a moment later.
#
# Branch deletion is left to the repo's delete_branch_on_merge setting: `gh pr merge
# --delete-branch` also deletes the LOCAL branch, which fails in a git worktree.
#
# Run it when the PR is opened, AND again after every push an Auto-fix wake-up makes
# (workspace Rule 35). GitHub keeps auto-merge armed across pushes by a writer, so the
# second run is usually a no-op; it exists for the PR that was opened without it, which is
# how eukrit/contractors#124 sat CLEAN and unmerged until the owner said "merge".
#   --head <sha>  the commit this session just pushed and verified. Refuses unless it is the
#                 PR's head, and refuses an empty value, so a failed `git rev-parse` cannot
#                 silently drop the pin. Both merge calls carry --match-head-commit. For the
#                 immediate squash-merge of a CLEAN PR that is a real pin: only that commit
#                 can merge. For auto-merge GitHub checks it ONCE, when arming. Auto-merge then
#                 stays armed across later pushes by a writer, so a later commit can still
#                 merge once the required checks pass on it. The checks gate it; this does not.
#   --hold        disarm auto-merge and label the PR `automerge-hold`, for a person to decide.
#                 For a push that answers a review comment, or that resolved a conflict by
#                 judgement in a hand-written file. Needs no marker: holding is always allowed.
#                 The label is what makes the hold last: every later run refuses to arm or
#                 merge a PR that carries it, so a CI-fix push next turn cannot undo the hold.
#                 A person removing the label releases it.
#
# Usage: ./scripts/enable-pr-automerge.sh <pr-number|url> [--user-asked] [--head <sha>]
#                                         [--hold] [--repo owner/name]
set -uo pipefail

PR=""; ASKED=0; REPO=""; HEAD=""; HEAD_SET=0; HOLD=0
HOLD_LABEL="automerge-hold"
while [ $# -gt 0 ]; do
  case "$1" in
    --user-asked) ASKED=1 ;;
    --hold) HOLD=1 ;;
    --head) HEAD="${2:-}"; HEAD_SET=1; shift ;;
    --repo) REPO="${2:-}"; shift ;;
    -h|--help) sed -n '2,50p' "$0"; exit 0 ;;
    *) PR="$1" ;;
  esac
  shift
done

die() { echo "[automerge] REFUSED: $*" >&2; exit 1; }

[ -n "$PR" ] || die "usage: $0 <pr-number|url> [--user-asked] [--head <sha>] [--hold] [--repo owner/name]"

if [ "$HOLD" = 1 ]; then
  [ -n "$REPO" ] || REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)"
  [ -n "$REPO" ] || die "cannot resolve the repository"
  armed="$(gh pr view "$PR" --repo "$REPO" --json autoMergeRequest -q '.autoMergeRequest != null' 2>/dev/null)" \
    || die "cannot read PR $PR"
  if [ "$armed" = "true" ]; then
    gh pr merge "$PR" --repo "$REPO" --disable-auto || die "could not disarm auto-merge on $REPO#$PR"
    what="auto-merge disarmed"
  else
    what="auto-merge was not armed"
  fi
  # Disarm first, label second: if labelling fails, the PR is at least not merging now.
  gh label create "$HOLD_LABEL" --repo "$REPO" --force --color B60205 \
    --description "Auto-merge held for a person (enable-pr-automerge.sh --hold)" >/dev/null 2>&1 || true
  gh pr edit "$PR" --repo "$REPO" --add-label "$HOLD_LABEL" >/dev/null \
    || die "$what on $REPO#$PR, but could not add the $HOLD_LABEL label: a later run may re-arm it"
  echo "[automerge] HELD: $what on $REPO#$PR, labelled $HOLD_LABEL; it waits for a person"
  exit 0
fi

[ "$HEAD_SET" = 0 ] || [ -n "$HEAD" ] \
  || die "--head was given no sha (did 'git rev-parse HEAD' fail?); refusing to merge unpinned"
case "$HEAD" in
  '') ;;
  *[!0-9a-f]*|?|??|???|????|?????|??????) die "--head is not a commit sha (7+ hex digits): '$HEAD'" ;;
esac
[ -f .claude/automerge.opt-out ] && die ".claude/automerge.opt-out is present (native auto-merge is off for this repo)"

[ -n "$REPO" ] || REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)"
[ -n "$REPO" ] || die "cannot resolve the repository"

# Who may arm it. The marker and --user-asked need no API call; otherwise the PR's
# author must be an admin of this repo. A bot author (app/dependabot) has no
# collaborator permission to read, so it refuses here: Dependabot PRs have their own
# workflow. Any failed read refuses -- it never reads as "admin".
if [ "$ASKED" = 1 ]; then
  why="the user asked"
elif [ -f .claude/autocommit.opt-in ]; then
  why=".claude/autocommit.opt-in"
else
  author="$(gh pr view "$PR" --repo "$REPO" --json author -q .author.login 2>/dev/null)"
  [ -n "$author" ] || die "cannot read the author of PR $PR"
  perm="$(gh api "repos/$REPO/collaborators/$author/permission" -q .permission 2>/dev/null)" \
    || die "cannot read $author's permission on $REPO"
  [ "$perm" = "admin" ] \
    || die "$REPO#$PR is by $author ($perm, not admin), there is no .claude/autocommit.opt-in, and the user did not ask (--user-asked)"
  why="its author $author is an admin of $REPO"
fi

allow="$(gh api "repos/$REPO" -q .allow_auto_merge 2>/dev/null)" || die "cannot read $REPO settings"
[ "$allow" = "true" ] || die "$REPO does not allow auto-merge (run scripts/setup-dependabot-automerge.sh $REPO)"

base="$(gh pr view "$PR" --repo "$REPO" --json baseRefName -q .baseRefName 2>/dev/null)"
[ -n "$base" ] || die "cannot read PR $PR"

n="$(gh api "repos/$REPO/branches/$base/protection/required_status_checks" \
      -q '([.contexts[]?] + [.checks[]?.context]) | unique | length' 2>/dev/null)" \
  || die "cannot read the required checks on $base (unprotected, or no access)"
case "$n" in ''|*[!0-9]*) die "unreadable required-checks answer for $base: '$n'" ;; esac
[ "$n" -gt 0 ] || die "$base has no required status checks, so nothing would gate the merge"

held="$(gh pr view "$PR" --repo "$REPO" --json labels \
          -q "any(.labels[]; .name == \"$HOLD_LABEL\")" 2>/dev/null)" \
  || die "cannot read the labels of PR $PR"
case "$held" in
  false) ;;
  true) die "$REPO#$PR is labelled $HOLD_LABEL: a person decides. Remove the label to release it" ;;
  *) die "unreadable labels answer for PR $PR: '$held'" ;;
esac

pin=()
if [ -n "$HEAD" ]; then
  head_now="$(gh pr view "$PR" --repo "$REPO" --json headRefOid -q .headRefOid 2>/dev/null)"
  [ -n "$head_now" ] || die "cannot read the head commit of PR $PR"
  case "$head_now" in
    "$HEAD"*) ;;
    *) die "PR $PR head is $head_now, not $HEAD: something was pushed after it (or the push has not landed)" ;;
  esac
  pin=(--match-head-commit "$head_now")
fi

state="$(gh pr view "$PR" --repo "$REPO" --json mergeStateStatus -q .mergeStateStatus 2>/dev/null)"
[ -n "$state" ] || die "cannot read the merge state of PR $PR"

if [ "$state" = "CLEAN" ]; then
  gh pr merge "$PR" --repo "$REPO" --squash ${pin[@]+"${pin[@]}"} || die "squash-merge of $REPO#$PR failed"
  echo "[automerge] $REPO#$PR was already CLEAN ($n required check(s) passed on $base): squash-merged ($why)"
else
  gh pr merge "$PR" --repo "$REPO" --auto --squash ${pin[@]+"${pin[@]}"} || die "gh pr merge --auto failed for $REPO#$PR"
  echo "[automerge] enabled on $REPO#$PR: squash-merges once $n required check(s) pass on $base ($why)"
fi
