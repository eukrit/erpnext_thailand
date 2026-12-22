#!/usr/bin/env bash
# ============================================================================
# trufflehog-history-scan.sh — scan git history for credential leaks
# ============================================================================
# Unlike gitleaks (working tree by default), trufflehog walks the whole git
# history. Used by verify.sh on push and by nightly-secrets-scan.yml.
#
# Exit codes — callers depend on these:
#   0  trufflehog ran to completion and, after exclusions, 0 findings remain
#   1  findings remain after exclusions
#   2  the trufflehog binary is not installed. Callers treat this as a SKIP:
#      CI installs trufflehog, local dev boxes often do not. This exemption is
#      deliberate and narrow — it covers "no scanner", never "scanner broke".
#   3  trufflehog WAS invoked but failed to complete (bad flag, detector-data
#      fetch failure, OOM, killed) and left no findings to judge. The scan did
#      not happen, so the repo is UNKNOWN, not clean. Fail closed.
#
# Exit 3 exists because this script used to `exit 0` in that case: an empty
# report was read as "nothing found" no matter why it was empty, so verify.sh
# printed "OK trufflehog history clean" for a scan that never ran and a broken
# scanner was indistinguishable from a clean repo. Noticed 2026-08-07 while
# excluding the Lob detector — a typo in a flag name would have taken CI green
# with zero history scanning.
# ============================================================================
set -euo pipefail

STRICT_HISTORY=0
AUTO_RANGE=0
REPORT=""   # default assigned after arg parsing: a private mktemp path, see below
SINCE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --strict-history) STRICT_HISTORY=1; shift ;;
    --auto-range) AUTO_RANGE=1; shift ;;
    --since-commit) SINCE="$2"; shift 2 ;;
    --report) REPORT="$2"; shift 2 ;;
    # Range covers the whole banner through the exit-code table (line 23).
    # Keep it in step with the header — it was 2,12 when the header ended there.
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

# No --report: use a fresh mktemp file, never a fixed /tmp name. On Windows
# /tmp is one directory shared by every concurrent Git Bash session, and a
# climbing-wall session's stderr was seen overwriting a fixed
# /tmp/trufflehog-report.jsonl(.stderr) mid-run. Callers that need to read the
# report afterwards (verify.sh, the nightly workflow) pass --report explicitly;
# the path is printed with any findings below.
if [ -z "$REPORT" ]; then
  REPORT="$(mktemp "${TMPDIR:-/tmp}/trufflehog-report.XXXXXX")"
fi

if ! command -v trufflehog >/dev/null 2>&1; then
  # Suggest the version CI installs (TRUFFLEHOG_VERSION in verify.yml), not
  # whatever is latest. With no pin to read, fall back to the unpinned command.
  PIN="$(sed -n "s/^[[:space:]]*TRUFFLEHOG_VERSION:[[:space:]]*['\"]\{0,1\}\([0-9][0-9.]*\)['\"]\{0,1\}.*/\1/p" \
    .github/workflows/verify.yml 2>/dev/null | head -1)" || PIN=""
  echo "[trufflehog-history-scan] WARN: trufflehog not installed. Install:" >&2
  echo "  curl -sSL https://raw.githubusercontent.com/trufflesecurity/trufflehog/main/scripts/install.sh | sh -s -- -b /usr/local/bin${PIN:+ v$PIN}" >&2
  exit 2
fi

LOCAL_RUN=0
if [ -z "${CI:-}" ] && [ -z "${GITHUB_ACTIONS:-}" ] && [ -z "${VERIFY_CI_MODE:-}" ]; then
  LOCAL_RUN=1
fi
if [ "$AUTO_RANGE" = "1" ] && [ -z "$SINCE" ] && [ "$STRICT_HISTORY" = "0" ] && [ "${TRUFFLEHOG_FULL:-0}" != "1" ]; then
  if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && [ -n "${GITHUB_BASE_REF:-}" ]; then
    if [ "$(git rev-parse --is-shallow-repository 2>/dev/null | tr -d '\r')" = "true" ]; then
      echo "[trufflehog-history-scan] FAILED — shallow clone on pull_request; history was NOT scanned." >&2
      exit 3
    fi
    if mb="$(git merge-base "origin/${GITHUB_BASE_REF}" HEAD 2>/dev/null)" && [ -n "$mb" ]; then
      n_pr="$(git rev-list --count "${mb}..HEAD" 2>/dev/null || echo "")"
      if [ "$n_pr" = "0" ]; then
        : > "$REPORT"
        printf 'finished scanning 0 commits in %s..HEAD\n' "$mb" > "$REPORT.stderr"
        echo "[trufflehog-history-scan] CLEAN — 0 commits in ${mb}..HEAD, nothing to scan"
        exit 0
      fi
      SINCE="$mb"
      echo "[trufflehog-history-scan] pull_request: scanning commits since $mb; full history runs nightly" >&2
    fi
  elif [ "$LOCAL_RUN" = "1" ]; then
    base="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)"
    if [ -z "$base" ]; then
      for b in origin/main origin/master; do
        if git rev-parse -q --verify "$b^{commit}" >/dev/null 2>&1; then base="$b"; break; fi
      done
    fi
    if [ -n "$base" ] && mb="$(git merge-base "$base" HEAD 2>/dev/null)" && [ -n "$mb" ]; then
      n_loc="$(git rev-list --count "${mb}..HEAD" 2>/dev/null || echo "")"
      if [ "$n_loc" = "0" ]; then
        : > "$REPORT"
        printf 'finished scanning 0 commits in %s..HEAD\n' "$mb" > "$REPORT.stderr"
        echo "[trufflehog-history-scan] CLEAN — 0 commits since $base, nothing to scan"
        exit 0
      fi
      SINCE="$mb"
    fi
  fi
fi

if [ -z "$SINCE" ] && [ "$STRICT_HISTORY" = "0" ]; then
  # Default: last 100 commits
  SINCE="$(git rev-list --max-count=100 HEAD | tail -1 2>/dev/null || echo '')"
fi

# --since-commit is EXCLUSIVE: trufflehog scans the commits after it, never the
# commit itself. With 100 or fewer commits the window resolves to the root, so
# the root commit (in a scaffolded repo, the whole template bootstrap) was never
# scanned. A secret planted only in a root commit gave 0 findings with
# `--since-commit <root>` and 1 without it (trufflehog 3.97.4, 2026-10-08). With
# no parent there is nothing older to exclude, so drop the base and scan the full
# history, which IS "the last N commits" when N >= history. Also covers a shallow
# clone's boundary commit, whose parent is not present locally.
if [ -n "$SINCE" ] && ! git rev-parse --verify -q "$SINCE^" >/dev/null 2>&1; then
  SINCE=""
fi

# --only-verified: only report findings that pass live verification (not
# regex matches alone). Avoids false positives from rotated/invalid keys
# that still pattern-match — exactly what claude-code's cleanup PR needs.
#
# `pwd` under MSYS/Git-Bash/Cygwin returns a POSIX path (/c/Claude Code/...).
# The native Windows trufflehog.exe turns that into file://C:/c/Claude%20Code/...,
# its `git clone` fails with "does not appear to be a git repository", it exits
# 1 with no findings and this script exits 3 on every Windows machine.
# `cygpath -m` yields the mixed form (C:/...) that the native binary and this
# shell both accept. Guarded on cygpath so Linux and macOS keep plain `pwd`.
#
# Deliberately NOT `pwd -W` (v0.51.0): that flag exists only on Git Bash's
# builtin `pwd`, and `pwd -W 2>/dev/null || pwd` silently falls back to the
# broken /c/... form on any Windows bash without it (Cygwin). cygpath ships with
# Git Bash, MSYS2 and Cygwin alike. Same logic as claude-template-v6.
SCAN_PATH="$(pwd)"
if command -v cygpath > /dev/null 2>&1; then
  SCAN_PATH="$(cygpath -m "$SCAN_PATH")"
fi
args=(git "file://$SCAN_PATH" --json --no-update --only-verified)
[ -n "$SINCE" ] && args+=(--since-commit "$SINCE")

# stderr used to go to /dev/null, which is why a failed run was both invisible
# and undiagnosable. Capture it instead: it is the only place trufflehog says
# WHY it stopped. It is echoed to the terminal solely on the failure path
# below, where by definition no findings survived, so no secret material can
# ride out in it.
STDERR_LOG="$REPORT.stderr"

rc=0
trufflehog "${args[@]}" > "$REPORT" 2> "$STDERR_LOG" || rc=$?

# Count helper. `grep -c .` rather than `wc -l`: wc undercounts a final line
# with no trailing newline (a partially-written report from a scanner killed
# mid-write would count 0 and read as clean — the exact fail-open shape this
# script exists to avoid), and it also counts blank lines.
#
# `grep -c` prints the count on stdout AND exits non-zero when that count is 0,
# so the fallback must sit OUTSIDE the substitution: `$(grep -c . f || echo 0)`
# appends a second "0" to the "0" already printed, yielding a two-line value
# that makes `[ "$n" -gt 0 ]` fail with "integer expression expected". Same trap
# documented in .github/workflows/nightly-secrets-scan.yml.
count_lines() {
  local n
  n=$(grep -c . "$1" 2>/dev/null) || n=0
  printf '%s' "${n:-0}"
}

# ---------------------------------------------------------------------------
# Excluded detectors (.trufflehog-exclude.conf)
#
# Findings are still written to the report and still printed here — they are
# dropped from the PASS/FAIL decision only, never hidden. Every exclusion carries
# a written justification in the config file.
# ---------------------------------------------------------------------------
EXCLUDE_CONF="${EXCLUDE_CONF:-.trufflehog-exclude.conf}"
EXCLUDED=""
if [ -f "$EXCLUDE_CONF" ]; then
  EXCLUDED=$(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$EXCLUDE_CONF" | grep -v '^$' | paste -sd, -)
fi

total=$(count_lines "$REPORT")

# Prefer python3: `python` is absent on plenty of Linux images, and if the
# interpreter is missing the heredoc below dies under `set -e` with a bare
# "command not found" — which verify.sh would then report as findings. If
# neither exists, skip filtering entirely: the findings stay in the report and
# the run fails on them, which is the safe direction to be wrong in.
PY_BIN=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY_BIN="$(command -v "$_py_c")"; break; fi
done
if [ -n "$EXCLUDED" ] && [ "$total" -gt 0 ] && [ -z "$PY_BIN" ]; then
  echo "[trufflehog-history-scan] WARN: no python3/python — detector exclusions NOT applied." >&2
  echo "[trufflehog-history-scan] Excluded detectors will be judged as findings." >&2
fi

if [ -n "$EXCLUDED" ] && [ "$total" -gt 0 ] && [ -n "$PY_BIN" ]; then
  echo "[trufflehog-history-scan] excluded detectors: $EXCLUDED" >&2
  KEPT="${REPORT}.kept"
  EXCL="$EXCLUDED" PYTHONUTF8=1 "$PY_BIN" - "$REPORT" "$KEPT" <<'PY'
import json, os, sys
excluded = {d.strip() for d in os.environ["EXCL"].split(",") if d.strip()}
src, dst = sys.argv[1], sys.argv[2]
dropped, kept = [], []
for line in open(src, encoding="utf-8", errors="replace"):
    line = line.strip()
    if not line:
        continue
    try:
        d = json.loads(line)
    except Exception:
        kept.append(line)          # unparseable: fail closed, keep it
        continue
    (dropped if d.get("DetectorName") in excluded else kept).append(line)
for line in dropped:
    d = json.loads(line)
    md = d.get("SourceMetadata", {}).get("Data", {}).get("Git", {})
    print(f"    EXCLUDED {d.get('DetectorName')} "
          f"file={md.get('file')} commit={(md.get('commit') or '')[:7]}", file=sys.stderr)
with open(dst, "w", encoding="utf-8") as fh:
    fh.write("\n".join(kept) + ("\n" if kept else ""))
PY
  mv "$KEPT" "$REPORT"
fi

n=$(count_lines "$REPORT")

# Findings first: anything surviving exclusions is a leak regardless of how
# trufflehog exited, and that has always been exit 1.
if [ "$n" -gt 0 ]; then
  echo "[trufflehog-history-scan] FOUND $n verified finding(s). Report: $REPORT" >&2
  exit 1
fi

# Nothing survived. That is only good news if the scan actually completed —
# otherwise the emptiness means the scanner died, not that the repo is clean.
# This deliberately also fires when trufflehog failed after emitting only
# excluded findings: the run still did not finish, so the rest of the history is
# unscanned and unknown.
if [ "$rc" -ne 0 ]; then
  echo "[trufflehog-history-scan] FAILED — trufflehog exited $rc with no findings left to judge." >&2
  echo "[trufflehog-history-scan] The history was NOT scanned. This is not a clean result." >&2
  if [ -s "$STDERR_LOG" ]; then
    echo "[trufflehog-history-scan] last 20 line(s) of trufflehog stderr ($STDERR_LOG):" >&2
    tail -n 20 "$STDERR_LOG" | sed 's/^/    /' >&2
  else
    echo "[trufflehog-history-scan] (trufflehog produced no stderr output)" >&2
  fi
  exit 3
fi

# rc == 0 and nothing left. Corroborate against trufflehog's own end-of-scan log
# line so an exit-0-without-scanning regression is at least visible. Deliberately
# a WARN and not a failure: that wording is a log string, not an API, and
# hard-failing on it would break every project the day trufflehog rewords it.
# The exit-code check above is the load-bearing gate.
if ! grep -qi 'finished scanning' "$STDERR_LOG" 2>/dev/null; then
  echo "[trufflehog-history-scan] WARN: exit 0 but no 'finished scanning' line in stderr." >&2
  echo "[trufflehog-history-scan] Confirm the scan really ran: $STDERR_LOG" >&2
fi

if [ "$total" -gt 0 ]; then
  echo "[trufflehog-history-scan] CLEAN — 0 verified findings (after exclusions)"
else
  echo "[trufflehog-history-scan] CLEAN — 0 verified findings"
fi
exit 0
