#!/usr/bin/env bash
# ============================================================================
# gitleaks-history-scan.sh — gitleaks over the commits, not just the tip
# ============================================================================
# Usage:
#   gitleaks-history-scan.sh                  every commit reachable from HEAD
#   gitleaks-history-scan.sh --range A..B     only those commits (e.g. a PR's)
#   gitleaks-history-scan.sh --auto-range     a PR's commits in GitHub Actions
#                     (GITHUB_EVENT_NAME=pull_request); on a workstation the
#                     commits since origin/<default> (merge base..HEAD); in
#                     any other CI run (CI, GITHUB_ACTIONS, VERIFY_CI_MODE) or
#                     with GITLEAKS_HISTORY_FULL=1, every commit
#   --report <path>   write the (redacted) JSON report there. Without it, a
#                     private mktemp file, removed on a clean exit and kept,
#                     with its path printed, when there are findings.
#
# Exit codes -- callers depend on these:
#   0  the scan ran and, after .gitleaksignore, found nothing
#   1  findings
#   2  gitleaks is not installed (verify.sh treats this as a skip, as it does
#      for gitleaks-scan.sh: CI installs it)
#   3  the scan did NOT run -- shallow clone, a revision git cannot resolve, not
#      a git work tree, or gitleaks itself failed. UNKNOWN, never clean.
# ============================================================================
# WHY THIS EXISTS (v6.18.0). The two scans it sits between each leave a gap:
#
#   - gitleaks-scan.sh reads the WORKING TREE (--no-git). A secret committed and
#     deleted again -- inside one PR, or long ago -- is not in the tree.
#   - trufflehog-history-scan.sh walks history, but --only-verified over the
#     last 100 commits: it reports only a secret it can log in with, for a
#     service it has a detector for, committed recently.
#
# Measured 2026-10-24 on NCORE100 (gitleaks 8.30.1, 125 repos, each origin
# default branch): 47 findings in 9 repos exist ONLY in history. The
# real-looking ones are API keys and tokens hardcoded in scripts and then
# deleted, and most sit 200-650 commits back, far outside trufflehog's window.
# Several are for services trufflehog has no detector for at all, so even a
# full trufflehog history run could not report them. Full-history gitleaks
# took a median 0.9 s per repo (max 52 s, 1,081 commits) -- cheap enough to run
# on every verify.
#
# WHAT IT READS
#   .gitleaks.toml, as-is. NOT gitleaks-scan.sh's .gitignore wrap: that wrap
#     allowlists every path git ignores TODAY, and a file ignored today may have
#     been committed yesterday -- which is exactly the commit this scan is for.
#   .gitleaksignore, which gitleaks loads itself from the repo root. A history
#     fingerprint is <commit>:<file>:<rule>:<line>: it pins ONE finding in ONE
#     commit. The same secret committed again is a new commit and is reported.
#
# CLEANUP PRs. gitleaks reads only the lines a commit ADDS, so a commit that
# removes a secret is never flagged -- the --range form never re-flags a cleanup
# PR. The full form still sees the commit that added it, because it is still in
# history and still in every clone. Rotate the secret, then pin that finding in
# .gitleaksignore in the same PR: the pin is the written record that someone
# looked. (This is what the comment in gitleaks-scan.sh about cleanup PRs is
# about; fingerprints are the answer to it, not skipping history.)
#
# FAIL CLOSED. Measured with gitleaks 8.30.1: handed a revision git cannot
# resolve, gitleaks logs "0 commits scanned", prints "no leaks found" and EXITS
# 0. In a shallow clone it scans the one commit it has and reports clean. So the
# range is resolved with git first, a shallow clone is refused, and findings use
# their own exit code (99) so a gitleaks crash (1) is never read as either.
#
# --no-textconv (v6.18.1). gitleaks reads `git log -p`, and git renders a diff
# through any textconv driver the attributes name. Git for Windows ships one in
# its system config: astextplain, for *.doc/*.pdf/*.docx/... Measured 2026-10-24
# (eukrit/nist-case, gitleaks 8.30.1): it could not open a Thai-named .doc,
# wrote to stderr, gitleaks logged ERR, and every Windows run was exit 3. Where
# a driver succeeds, gitleaks scans its rendering, not the committed bytes; a
# driver that drops the line drops the finding. A secret scan reads the bytes.
#
# KNOWN LIMIT. `git log -p` shows no diff for a merge commit, so a secret that
# exists only in a merge's conflict resolution is not seen here. It is in the
# tree that merge produced, which gitleaks-scan.sh reads.
# ============================================================================
set -euo pipefail

RANGE=""
REPORT=""
AUTO_RANGE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --range) RANGE="${2:-}"; [ -n "$RANGE" ] || { echo "--range needs a revision range" >&2; exit 2; }; shift 2 ;;
    --report) REPORT="${2:-}"; shift 2 ;;
    --auto-range) AUTO_RANGE=1; shift ;;
    # The usage block and the exit-code table: lines 2-23. Keep in step.
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

say() { echo "[gitleaks-history-scan] $*" >&2; }

if ! command -v gitleaks >/dev/null 2>&1; then
  say "WARN: gitleaks not installed. Windows: winget install gitleaks.gitleaks   macOS: brew install gitleaks"
  exit 2
fi

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  say "not a git work tree -- history NOT scanned"
  exit 3
fi
# gitleaks resolves .gitleaks.toml / .gitleaksignore against ".".
cd "$(git rev-parse --show-toplevel)"

if [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = "true" ]; then
  say "shallow clone -- history NOT scanned. In GitHub Actions: actions/checkout with fetch-depth: 0"
  exit 3
fi

# --auto-range (v7.7.0). Full history on every CI run was the largest single
# step in the fleet's Actions bill: 13 of the 31 minutes of a
# gocorp1/leka-projects verify run (eukrit/cloud-computing#107). On a
# pull_request the commits that can add a secret are the PR's own, so scan
# base..HEAD, where base is the merge base with the PR's target branch. HEAD
# there is GitHub's merge ref, so the range is the PR's commits plus that merge.
# The full history is still scanned every night by nightly-secrets-scan.yml.
# Anywhere else -- a local or pre-push run, Cloud Build, a schedule, a dispatch
# -- this is the full scan, exactly as before. If the merge base cannot be found
# the scan widens to full history; it never narrows to nothing.
#
# LOCAL RUNS (v7.8.2). On a workstation --auto-range scans <merge base with
# origin/<default>>..HEAD: the commits this checkout has that the default
# branch does not, which is every commit a local session can have added. The
# full history is already scanned by CI (Cloud Build's --ci-mode, any non-PR
# Actions run) and by nightly-secrets-scan.yml. Why: on 2026-12-09 eight
# parallel sessions on NUC11 each ran a full-history scan from verify.sh at
# once; each `git log -p` took 1.5-2.3 GB and minutes of CPU, about 17 GB in
# all, and the box sat at 100% CPU. "Local" means none of CI, GITHUB_ACTIONS or
# VERIFY_CI_MODE (verify.sh --ci-mode) is set. GITLEAKS_HISTORY_FULL=1 forces
# the full scan anywhere. No origin/<default> -> full history, as before.
LOCAL_RUN=0
if [ -z "${CI:-}" ] && [ -z "${GITHUB_ACTIONS:-}" ] && [ -z "${VERIFY_CI_MODE:-}" ]; then
  LOCAL_RUN=1
fi
if [ "$AUTO_RANGE" = 1 ] && [ -z "$RANGE" ] && [ "${GITLEAKS_HISTORY_FULL:-0}" != 1 ]; then
  if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && [ -n "${GITHUB_BASE_REF:-}" ]; then
    if mb="$(git merge-base "origin/${GITHUB_BASE_REF}" HEAD 2>/dev/null)" && [ -n "$mb" ]; then
      RANGE="${mb}..HEAD"
      say "pull_request: scanning this PR's commits ($RANGE); full history runs nightly"
    else
      say "WARN: no merge base with origin/${GITHUB_BASE_REF} -- scanning the full history instead"
    fi
  elif [ "$LOCAL_RUN" = 1 ]; then
    base="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)"
    if [ -z "$base" ]; then
      for b in origin/main origin/master; do
        if git rev-parse -q --verify "$b^{commit}" >/dev/null 2>&1; then base="$b"; break; fi
      done
    fi
    if [ -n "$base" ] && mb="$(git merge-base "$base" HEAD 2>/dev/null)" && [ -n "$mb" ]; then
      RANGE="${mb}..HEAD"
      say "local run: scanning the commits since $base ($RANGE); CI and the nightly scan read the full history (GITLEAKS_HISTORY_FULL=1 to force it here)"
    else
      say "WARN: no origin default branch to compare with -- scanning the full history instead"
    fi
  fi
fi

REVS="${RANGE:-HEAD}"
if ! N_COMMITS="$(git rev-list --count "$REVS" 2>/dev/null)"; then
  say "git cannot resolve '$REVS' -- history NOT scanned"
  exit 3
fi
if [ "$N_COMMITS" = "0" ]; then
  say "CLEAN -- 0 commits in $REVS, nothing to scan"
  exit 0
fi

# gitleaks is a native binary; on Git-Bash/MSYS hand it native paths (same as
# gitleaks-scan.sh, including for --report-path: under MSYS_NO_PATHCONV=1 a
# POSIX path is silently written somewhere else).
nativepath() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

OWN_REPORT=0
if [ -z "$REPORT" ]; then
  REPORT="$(mktemp "${TMPDIR:-/tmp}/gitleaks-history.XXXXXX")"
  OWN_REPORT=1
fi
LOG="$(mktemp "${TMPDIR:-/tmp}/gitleaks-history-log.XXXXXX")"
KEEP_REPORT=0
# One scan at a time per machine (v7.8.2), on local runs only. Parallel
# sessions each starting a gitleaks + `git log -p` pair is what pinned NUC11.
# mkdir is the lock (atomic everywhere, unlike flock, which Git for Windows
# lacks). A lock whose owner is gone, or older than 30 minutes, is stale and
# taken over; after GITLEAKS_LOCK_WAIT seconds (default 900) the scan runs
# anyway rather than fail verify.
LOCK_DIR="${TMPDIR:-/tmp}/gitleaks-history-scan.lock"
HAVE_LOCK=0
take_lock() {
  local waited=0 max="${GITLEAKS_LOCK_WAIT:-900}" owner said=0
  while :; do
    if mkdir "$LOCK_DIR" 2>/dev/null; then
      echo "$$" > "$LOCK_DIR/pid"; HAVE_LOCK=1; return 0
    fi
    owner="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    if { [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; }        || [ -n "$(find "$LOCK_DIR" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then
      say "taking over a stale lock (pid ${owner:-?})"
      rm -rf "$LOCK_DIR"; continue
    fi
    if [ "$waited" -ge "$max" ]; then
      say "WARN: waited ${max}s for another scan (pid ${owner:-?}) -- running anyway"
      return 0
    fi
    [ "$said" = 1 ] || { say "another history scan is running (pid ${owner:-?}) -- waiting for it"; said=1; }
    sleep 2; waited=$((waited + 2))
  done
}
cleanup() {
  if [ "$HAVE_LOCK" = 1 ]; then rm -rf "$LOCK_DIR"; fi
  rm -f "$LOG"
  if [ "$OWN_REPORT" = 1 ] && [ "$KEEP_REPORT" = 0 ]; then rm -f "$REPORT"; fi
}
trap cleanup EXIT

# `gitleaks git` arrived in 8.19; `detect` without --no-git is the older
# spelling of the same history scan.
if gitleaks git --help >/dev/null 2>&1; then
  args=(git .)
else
  args=(detect --source=.)
fi
args+=(--no-banner --redact --exit-code=99 "--log-opts=--no-textconv $REVS"
       --report-format=json "--report-path=$(nativepath "$REPORT")")
[ -f .gitleaks.toml ] && args+=("--config=$(nativepath "$(pwd)/.gitleaks.toml")")

if [ "$LOCAL_RUN" = 1 ]; then take_lock; fi
rc=0
gitleaks "${args[@]}" >"$LOG" 2>&1 || rc=$?

# gitleaks reports some failures (a git error mid-log) only as an ERR line, and
# colours its log even when stderr is not a terminal -- strip that first.
if { [ "$rc" != 0 ] && [ "$rc" != 99 ]; } \
   || sed 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -qE '(^|[[:space:]])(ERR|FTL)([[:space:]]|$)'; then
  say "FAILED -- gitleaks exited $rc. History was NOT scanned; this is not a clean result."
  tail -n 20 "$LOG" | sed 's/^/    /' >&2
  exit 3
fi

if [ "$rc" = 99 ]; then
  KEEP_REPORT=1
  # First interpreter that actually RUNS -- `command -v python3` can land on the
  # Windows Store App Execution Alias, which resolves on PATH but prints "Python
  # was not found" and exits 49 without running anything. Probing by name only
  # makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
  py=""
  for _py_c in python3 python py; do
    if "$_py_c" -c 'import json' >/dev/null 2>&1; then py="$(command -v "$_py_c")"; break; fi
  done
  n="?"
  if [ -n "$py" ]; then
    n="$("$py" -c 'import json,sys; print(len(json.load(open(sys.argv[1], encoding="utf-8"))))' "$REPORT" 2>/dev/null || echo '?')"
    "$py" - "$REPORT" <<'PY' >&2 || true
import json, sys
for d in json.load(open(sys.argv[1], encoding="utf-8")):
    print(f"    {d.get('Fingerprint', '?')}   ({d.get('Date', '')[:10]})")
PY
  fi
  say "FOUND $n finding(s) in $N_COMMITS commit(s) of $REVS. Report (redacted): $REPORT"
  say "  Each line above is a .gitleaksignore fingerprint. A real secret: ROTATE it first."
  say "  Pin a fingerprint only for a secret already rotated, or a false positive."
  exit 1
fi

say "CLEAN -- $N_COMMITS commit(s) of $REVS scanned"
exit 0
