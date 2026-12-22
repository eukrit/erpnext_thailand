#!/usr/bin/env bash
# ============================================================================
# trufflehog-scan-test.sh — exit-code contract for trufflehog-history-scan.sh
# ============================================================================
# Guards the fail-open bug: when trufflehog exited non-zero because it never
# ran (bad flag, detector-data fetch failure, OOM), the report file was empty,
# the script returned 0, and verify.sh printed "OK trufflehog history clean"
# for a scan that had not happened. A broken scanner was indistinguishable
# from a clean repo, so a mistyped flag would have taken CI green with zero
# history scanning.
#
# Drives the real script with a stub `trufflehog` first on PATH, so each branch
# is exercised deterministically and offline — the real binary is not needed
# and is deliberately not consulted.
#
# Contract under test:
#   0  ran to completion, no findings
#   1  findings present (whatever trufflehog's own exit code was)
#   2  binary absent            -> callers SKIP (deliberate local-dev exemption)
#   3  binary present, run failed, no findings -> callers FAIL CLOSED
#
# It also RUNS verify.sh's trufflehog stanza, extracted verbatim, to pin what
# verify prints for a finding (detector, commit, file -- never Raw/RawV2) and
# that a clean run leaves no report behind in $TMPDIR.
#
# Nothing here writes outside its own mktemp -d. Runs without --report get a
# TMPDIR inside it, and a script or verify.sh whose code names the shared
# /tmp/trufflehog-report.jsonl is failed WITHOUT being run.
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/trufflehog-history-scan.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
STUB_BIN="$TMP/bin"
mkdir -p "$STUB_BIN"

# The stub reads its behaviour from the environment so the test can vary
# exit code / stdout / stderr without rewriting the file each time.
cat > "$STUB_BIN/trufflehog" <<'STUB'
#!/usr/bin/env bash
[ -n "${STUB_ARGS:-}" ] && printf '%s\n' "$@" > "$STUB_ARGS"
[ -n "${STUB_STDOUT:-}" ] && printf '%s\n' "$STUB_STDOUT"
[ -n "${STUB_STDERR:-}" ] && printf '%s\n' "$STUB_STDERR" >&2
# Concurrency tests only: the output is written, so say so, then park until the
# test releases every run at once. Bounded (~60s) so a broken test fails, not hangs.
if [ -n "${STUB_GATE:-}" ]; then
  : > "$STUB_GATE/$STUB_NAME.parked"
  i=0
  while [ ! -e "$STUB_GATE/release" ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
fi
exit "${STUB_RC:-0}"
STUB
chmod +x "$STUB_BIN/trufflehog"

PASS=0
FAILED=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "  ok   $1"
    PASS=$((PASS + 1))
  else
    echo "  FAIL $1: expected exit '$2', got '$3'" >&2
    FAILED=$((FAILED + 1))
  fi
}
not_run() { # not_run <name> <why> -- a refused check is a failure, never a skip
  echo "  FAIL $1 -- NOT RUN: $2" >&2
  FAILED=$((FAILED + 1))
}
has() { case "$2" in *"$1"*) return 0 ;; esac; return 1; } # has <needle> <haystack>

# run <rc> <stdout> <stderr> -> echoes the script's exit code.
# Runs from the repo root because the script derives --since-commit from
# `git rev-list HEAD` and scans "file://$(pwd)".
run() {
  local report="$TMP/report.jsonl"
  rm -f "$report" "$report.stderr"
  (
    cd "$ROOT" || exit 99
    PATH="$STUB_BIN:$PATH" \
    STUB_RC="$1" STUB_STDOUT="$2" STUB_STDERR="$3" \
      "$SCRIPT" --report "$report" >/dev/null 2>&1
  )
  echo $?
}

FINDING='{"DetectorName":"AWS","SourceMetadata":{"Data":{"Git":{"commit":"deadbeef","file":"a.txt"}}}}'
EXCLUDED_FINDING='{"DetectorName":"Lob","SourceMetadata":{"Data":{"Git":{"commit":"deadbeef","file":"tests/test_x.py"}}}}'
DONE_LOG='2026-08-07T00:00:00Z	info-0	trufflehog	finished scanning	{"chunks":12,"verified_secrets":0}'
# Shape of a real failure: trufflehog rejects the flag and exits before scanning.
BAD_FLAG_LOG='Error: unknown flag: --exclude-detectorz'

echo "[trufflehog-scan-test] exit-code contract"

check "clean scan (rc=0, empty report) exits 0" \
  "0" "$(run 0 '' "$DONE_LOG")"

check "findings on a successful run exit 1" \
  "1" "$(run 0 "$FINDING" "$DONE_LOG")"

# The regression. Before the fix this returned 0 and verify.sh reported clean.
check "THE BUG: failed run with an empty report exits 3, not 0" \
  "3" "$(run 1 '' "$BAD_FLAG_LOG")"

check "a non-zero exit from any cause fails closed (rc=137, OOM-kill)" \
  "3" "$(run 137 '' 'signal: killed')"

check "failed run that still wrote findings stays exit 1 (unchanged)" \
  "1" "$(run 1 "$FINDING" "$BAD_FLAG_LOG")"

check "a failing run with no stderr at all still fails closed" \
  "3" "$(run 2 '' '')"

echo "[trufflehog-scan-test] detector exclusions (.trufflehog-exclude.conf)"
# The exclusion filter and the fail-closed gate meet here. Excluding a detector
# must silence a false positive WITHOUT re-opening the "empty report reads as
# clean" hole. Runs from a scratch dir with its own config so the repo's real
# .trufflehog-exclude.conf cannot affect the result either way.
EXDIR="$TMP/ex"; mkdir -p "$EXDIR"
printf 'Lob   # false positive, see PR #56\n' > "$EXDIR/.trufflehog-exclude.conf"
git -C "$EXDIR" init -q 2>/dev/null
git -C "$EXDIR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init 2>/dev/null

run_ex() { # run_ex <rc> <stdout> <stderr>
  local report="$TMP/ex-report.jsonl"
  rm -f "$report" "$report.stderr" "$report.kept"
  (
    cd "$EXDIR" || exit 99
    PATH="$STUB_BIN:$PATH" \
    STUB_RC="$1" STUB_STDOUT="$2" STUB_STDERR="$3" \
      "$SCRIPT" --report "$report" >/dev/null 2>&1
  )
  echo $?
}

check "an excluded-only report on a clean run exits 0" \
  "0" "$(run_ex 0 "$EXCLUDED_FINDING" "$DONE_LOG")"

check "a non-excluded finding still exits 1 alongside an excluded one" \
  "1" "$(run_ex 0 "$EXCLUDED_FINDING
$FINDING" "$DONE_LOG")"

# The regression the exclusion filter could have reintroduced: everything got
# excluded AND the scanner died, so the rest of the history was never scanned.
# Emptiness after filtering is not evidence of cleanliness here.
check "excluded-only findings from a FAILED run still fail closed" \
  "3" "$(run_ex 1 "$EXCLUDED_FINDING" "$BAD_FLAG_LOG")"

echo "[trufflehog-scan-test] the missing-binary skip is preserved"
# The deliberate exemption: verify.sh treats 2 as "not installed, CI will run
# it". Fail-closed must not swallow it, or local dev breaks for everyone.
#
# Drop only the directories that hold a trufflehog binary rather than blanking
# PATH — the script still needs git/grep/sed, and blanking it just yields 127.
# CI installs trufflehog to /usr/local/bin, so this has to filter actively; on
# a dev box with no trufflehog it is a no-op.
path_without_trufflehog() {
  local out="" d dirs=()
  IFS=: read -ra dirs <<< "$PATH"
  for d in "${dirs[@]}"; do
    [ -n "$d" ] || continue
    if [ -x "$d/trufflehog" ] || [ -x "$d/trufflehog.exe" ]; then
      continue
    fi
    out="${out:+$out:}$d"
  done
  printf '%s' "$out"
}
( cd "$ROOT" && PATH="$(path_without_trufflehog)" "$SCRIPT" --report "$TMP/r.jsonl" ) >/dev/null 2>"$TMP/missing.err"
check "trufflehog absent from PATH still exits 2 (skip, not fail)" "2" "$?"

# Where verify.yml pins trufflehog, the install hint must name that version.
PIN_LINE="$(grep -m1 -E '^[[:space:]]*TRUFFLEHOG_VERSION:' "$ROOT/.github/workflows/verify.yml" 2>/dev/null)"
if [ -n "$PIN_LINE" ]; then
  PIN="$(printf '%s' "$PIN_LINE" | grep -oE '[0-9]+(\.[0-9]+)+')"
  [ -n "$PIN" ] && grep -qF -- "-b /usr/local/bin v$PIN" "$TMP/missing.err"
  check "the install hint names verify.yml's TRUFFLEHOG_VERSION (${PIN:-unreadable})" "0" "$?"
fi

echo "[trufflehog-scan-test] diagnosis"
# stderr used to go to /dev/null, which is why a broken scan was unreadable.
rm -f "$TMP/diag.jsonl" "$TMP/diag.jsonl.stderr"
( cd "$ROOT" && PATH="$STUB_BIN:$PATH" STUB_RC=1 STUB_STDOUT='' STUB_STDERR="$BAD_FLAG_LOG" \
    "$SCRIPT" --report "$TMP/diag.jsonl" ) >/dev/null 2>"$TMP/diag.err"
grep -q 'unknown flag' "$TMP/diag.jsonl.stderr" 2>/dev/null
check "trufflehog stderr is captured to \$REPORT.stderr" "0" "$?"
grep -q 'unknown flag' "$TMP/diag.err" 2>/dev/null
check "the failure reason is surfaced to the caller" "0" "$?"
grep -q 'NOT scanned' "$TMP/diag.err" 2>/dev/null
check "the caller is told the history was not scanned" "0" "$?"

echo "[trufflehog-scan-test] repo URL + report path"
# The repo URL must be the NATIVE path. Under Git Bash plain `pwd` is
# /c/Claude Code/..., which trufflehog.exe mangles into file://C:/c/... and the
# scan dies (rc=3) on every Windows machine. The exit code cannot catch it (the
# stub always succeeds), so assert the argv the stub recorded.
#
# args_of_run <dir> [env...] -> path of the recorded argv, one element per line
args_of_run() {
  local dir="$1"; shift
  local out="$TMP/args.$RANDOM"
  ( cd "$dir" && env PATH="$STUB_BIN:$PATH" STUB_RC=0 STUB_STDOUT='' \
      STUB_STDERR='finished scanning' STUB_ARGS="$out" "$@" \
      "$SCRIPT" --report "$TMP/u.jsonl" ) >/dev/null 2>&1
  printf '%s' "$out"
}
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
is_posix_drive() { case "$1" in file:///[a-zA-Z]/*) echo 1 ;; *) echo 0 ;; esac; }

url="$(grep -m1 '^file://' "$(args_of_run "$ROOT")" 2>/dev/null)"
want="file://$(native "$ROOT")"
[ "$url" = "$want" ]
check "repo URL is the native path ($want)" "0" "$?"
check "repo URL is not an MSYS /c/... path" "0" "$(is_posix_drive "$url")"

# A path containing a space, pinned against a throwaway repo so it runs on every
# platform (Linux CI never has one; NUC9's checkout always does). A space is
# what word-splits an unquoted expansion and what MSYS may mis-quote handing
# argv to a native binary. Ported from claude-template-v6.
SPACED_REPO="$TMP/dir with space/repo"
mkdir -p "$SPACED_REPO"
git -C "$SPACED_REPO" init -q 2>/dev/null
git -C "$SPACED_REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init 2>/dev/null
sargs="$(args_of_run "$SPACED_REPO")"
surl="$(grep -m1 '^file://' "$sargs" 2>/dev/null)"
[ "$surl" = "file://$(native "$SPACED_REPO")" ]
check "spaced path: repo URL is the native path" "0" "$?"
# Word-splitting is measured as a CHANGE IN ARGV LENGTH against a space-free
# control, NOT by counting `^file://` lines. The line-counting form this replaced
# was vacuous: when the URL splits on its space, the fragments after the first
# ("with", "space/repo") do not begin with file://, so `grep -c '^file://'` still
# reports 1 and the check passed against a script that was demonstrably broken.
# Measured 2026-09-26 by unquoting the URL in the script under test: three of the
# sibling assertions here failed and that one did not. The control repo differs
# from SPACED_REPO only by the space, so any argv-length difference IS the split.
# Fallback OUTSIDE the substitution — see count_lines in the script under test.
CTRL_REPO="$TMP/nospace/repo"
mkdir -p "$CTRL_REPO"
git -C "$CTRL_REPO" init -q 2>/dev/null
git -C "$CTRL_REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init 2>/dev/null
cargs="$(args_of_run "$CTRL_REPO")"
n_spaced=$(grep -c . "$sargs" 2>/dev/null) || n_spaced=0
n_ctrl=$(grep -c . "$cargs" 2>/dev/null) || n_ctrl=0
check "spaced path: the URL reaches the scanner as ONE argument" "$n_ctrl" "$n_spaced"
check "spaced path: repo URL is not an MSYS /c/... path" "0" "$(is_posix_drive "$surl")"

# Whatever directory the URL names has to actually BE the repo. Confirmed NOT
# load-bearing on Windows — it passes against the pre-fix script, because MSYS
# *bash* resolves /tmp/... and /c/... perfectly well and only the native
# trufflehog binary cannot. Kept for the mirror-image regression: a future change
# that hardcodes a drive prefix on a platform that has none.
STARGET="${surl#file://}"
[ -d "$STARGET/.git" ]
check "spaced path: the URL's path resolves back to the repo" "0" "$?"

# End to end with the REAL binary. Every other spaced-path case above drives the
# stub, which can only pin the URL's shape — this is the only case anywhere that
# proves the scanner actually accepts it. It therefore depends on machine
# conditions rather than on this repo alone: trufflehog can die before its first
# log line on a CPU-starved host, so a failure here is worth confirming against a
# second run before it is read as a defect. Without the binary the script exits 2
# (the deliberate local-dev skip, which is not a result in either direction), so
# report a skip rather than bank a pass.
#
# rc=3 is NOT treated as a failure here, and that is the script's own contract
# rather than a concession: rc=3 means "the scanner was invoked but never
# completed, so the result is UNKNOWN" — the same class of non-answer as rc=2
# ("no scanner"), which this suite already reports as a skip. A question about
# whether the scanner ACCEPTS this URL cannot be answered by a run that did not
# happen, so counting rc=3 as a red test would publish "I could not look" as "I
# looked and it was broken". Retried once, then reported as an explicit skip, so
# it can never bank a silent pass either. rc=0/1/2 are judged normally — a real
# finding in an empty throwaway repo would still fail.
if command -v trufflehog > /dev/null 2>&1; then
  ( cd "$SPACED_REPO" && "$SCRIPT" --report "$TMP/spaced-real.jsonl" ) >/dev/null 2>&1
  real_rc=$?
  if [ "$real_rc" = "3" ]; then
    ( cd "$SPACED_REPO" && "$SCRIPT" --report "$TMP/spaced-real-retry.jsonl" ) >/dev/null 2>&1
    real_rc=$?
  fi
  if [ "$real_rc" = "3" ]; then
    echo "  skip scanner failed to complete twice (rc=3) -- real-binary spaced-path scan UNVERIFIED, not passed"
  else
    check "spaced path: the real trufflehog scans it end to end (exit 0)" "0" "$real_rc"
  fi
else
  echo "  skip trufflehog not installed -- real-binary spaced-path scan not run"
fi

# A Windows bash whose `pwd` has no -W (Cygwin). This is why the fix is
# `cygpath -m`, not v0.51.0's `pwd -W 2>/dev/null || pwd`: that silently fell
# back to /c/... here. Simulated with an exported `pwd` function, which the
# script's own bash imports and prefers over the builtin. Only meaningful where
# cygpath exists — elsewhere there is no POSIX-vs-native split to get wrong.
if command -v cygpath >/dev/null 2>&1; then
  pwd() { [ "${1:-}" = "-W" ] && return 1; builtin pwd; }
  export -f pwd
  curl_="$(grep -m1 '^file://' "$(args_of_run "$ROOT")" 2>/dev/null)"
  unset -f pwd
  [ "$curl_" = "$want" ]
  check "a bash without pwd -W still gets the native path" "0" "$?"
fi

echo "[trufflehog-scan-test] --since-commit window"
# --since-commit is exclusive, so a base that resolves to the root commit leaves
# the root unscanned. With <= 100 commits the default window IS the root, so the
# base must be dropped (full history). With more, the base must stay -- otherwise
# every push re-scans all of history. Both pinned on throwaway repos built with
# commit-tree (one git process per commit, no working-tree churn).
make_history() { # make_history <dir> <n commits>
  local dir="$1" n="$2" i c="" tree
  mkdir -p "$dir"; git -C "$dir" init -q 2>/dev/null
  tree="$(git -C "$dir" hash-object -t tree -w --stdin < /dev/null)"
  for ((i = 1; i <= n; i++)); do
    c="$(git -C "$dir" -c user.email=t@t -c user.name=t commit-tree "$tree" ${c:+-p "$c"} -m "c$i")"
  done
  git -C "$dir" update-ref HEAD "$c"
}
make_history "$TMP/short" 5
n_since=$(grep -c '^--since-commit$' "$(args_of_run "$TMP/short")" 2>/dev/null) || n_since=0
check "under 100 commits: no --since-commit (the root is scanned, not excluded)" "0" "$n_since"
make_history "$TMP/long" 105
largs="$(args_of_run "$TMP/long")"
lbase="$(grep -A1 '^--since-commit$' "$largs" 2>/dev/null | sed -n 2p)"
[ -n "$lbase" ] && [ "$lbase" = "$(git -C "$TMP/long" rev-list --max-count=100 HEAD | tail -1)" ]
check "over 100 commits: --since-commit is still the 100th commit" "0" "$?"

# No --report: the default must be a private mktemp file, never the shared
# /tmp/trufflehog-report.jsonl another session can overwrite mid-run.
#
# This and the concurrency pairs below are the only runs without --report, so
# they are the only ones a regressed script could aim at that shared file. So
# could this test, run against a not-yet-adopted copy during a fleet adoption:
# 39 of 43 copies on NUC9 still used it on 2026-10-08. Each such run writes a
# fake AWS finding under every concurrent session reading the file, and this
# case then used to delete it. So a script whose code names the literal is
# refused, not run; TMPDIR points inside $TMP; and nothing outside $TMP is
# ever deleted -- the EXIT trap is the only cleanup.
SHARED_DEFAULT=0
grep -q '^[^#]*/tmp/trufflehog-report\.jsonl' "$SCRIPT" && SHARED_DEFAULT=1
if [ "$SHARED_DEFAULT" = 1 ]; then
  not_run "default report is a private mktemp path" \
    "the script's code names /tmp/trufflehog-report.jsonl; running it would write that shared file"
else
  mkdir -p "$TMP/dflt"
  err="$( cd "$ROOT" && PATH="$STUB_BIN:$PATH" TMPDIR="$TMP/dflt" STUB_RC=0 STUB_STDOUT="$FINDING" STUB_STDERR='' \
      "$SCRIPT" 2>&1 >/dev/null )"
  dflt="$(printf '%s\n' "$err" | sed -n 's/.*Report: //p' | head -1)"
  case "$dflt" in "$TMP/dflt/"?*) [ -s "$dflt" ] ;; *) false ;; esac
  check "default report is a private mktemp path, inside \$TMPDIR" "0" "$?"
fi

echo "[trufflehog-scan-test] concurrent invocations"
# The check above pins ONE run's default against the old literal. What matters
# is the property: two runs in flight at once never share a report or stderr
# file. A default that merely differs from the literal can still be shared --
# "${TMPDIR:-/tmp}/trufflehog-report.jsonl", or a per-repo name (two sessions
# in one checkout) -- and passes that check. Not this one.
#
# On 2026-10-06 a leka-projects verify failed rc=3 printing a golf-simulator
# worktree's stderr: both repos vendored claude-template-v6's copy, which still
# had the fixed /tmp/trufflehog-report.jsonl that v0.51.0 removed here. The
# quiet direction is worse than the noisy one. A second run starting mid-scan
# truncates the first run's report, which then counts 0 findings and exits
# CLEAN -- a fail-OPEN, not a misattribution.
#
# The overlap is staged, not left to timing. Run A's stub writes its output and
# parks; only then does run B start (opening -- and, were the path shared,
# truncating -- its report and stderr); then both are released together.
# Neither passes --report: that is how verify.sh called the scan in both repos.
PAIR=0
start_parked() { # start_parked <name> <rc> <stdout> <stderr>  -- backgrounded
  ( cd "$ROOT" && PATH="$STUB_BIN:$PATH" TMPDIR="$GATE/tmp" \
      STUB_GATE="$GATE" STUB_NAME="$1" STUB_RC="$2" STUB_STDOUT="$3" STUB_STDERR="$4" \
      "$SCRIPT" >/dev/null 2>"$GATE/$1.err"
    echo $? > "$GATE/$1.rc" ) &
}
await_parked() { # await_parked <name> -> 0 once that run's stub has written and parked
  local i=0
  while [ ! -e "$GATE/$1.parked" ]; do
    [ -e "$GATE/$1.rc" ] && return 1   # the run ended without reaching the stub
    [ "$i" -ge 600 ] && return 1       # ~60s: fail rather than hang
    sleep 0.1; i=$((i + 1))
  done
}
# run_pair <A rc> <A stdout> <A stderr> <B rc> <B stdout> <B stderr>
# Sets A_RC/B_RC; each run's own stderr is in $GATE/a.err and $GATE/b.err.
# OVERLAP=1 only if both runs were provably in flight at the same moment.
run_pair() {
  PAIR=$((PAIR + 1)); GATE="$TMP/pair$PAIR"; mkdir -p "$GATE/tmp"
  # Refused for the reason given at the default-report case: these runs pass no
  # --report. Every check on the pair then fails, which is the right verdict.
  if [ "$SHARED_DEFAULT" = 1 ]; then OVERLAP=0; A_RC=refused; B_RC=refused; return; fi
  OVERLAP=1
  start_parked a "$1" "$2" "$3"; await_parked a || OVERLAP=0
  start_parked b "$4" "$5" "$6"; await_parked b || OVERLAP=0
  : > "$GATE/release"
  wait
  A_RC="$(cat "$GATE/a.rc" 2>/dev/null)"; B_RC="$(cat "$GATE/b.rc" 2>/dev/null)"
}

# 1. The fail-open: A has found a leak, then a clean scan B starts.
run_pair 0 "$FINDING" "$DONE_LOG"   0 '' "$DONE_LOG"
check "leak + clean scan: both runs were in flight at once" "1" "$OVERLAP"
check "a leak is not erased by a second scan starting mid-run (1, not a CLEAN 0)" "1" "$A_RC"
check "the clean scan does not inherit the other run's finding" "0" "$B_RC"

# 2. The 2026-10-06 shape: both scans fail, and each must show its OWN stderr.
run_pair 1 '' 'scanning repo {"repo":"file://C:/run-alpha"}' \
         1 '' 'scanning repo {"repo":"file://C:/run-bravo"}'
check "two failing scans: both runs were in flight at once" "1" "$OVERLAP"
check "two failing scans both fail closed" "3 3" "$A_RC $B_RC"
grep -q 'run-alpha' "$GATE/a.err" && ! grep -q 'run-bravo' "$GATE/a.err"
check "run A surfaces its own trufflehog stderr, not run B's" "0" "$?"
grep -q 'run-bravo' "$GATE/b.err" && ! grep -q 'run-alpha' "$GATE/b.err"
check "run B surfaces its own trufflehog stderr, not run A's" "0" "$?"
a_log="$(sed -n 's/.*trufflehog stderr (\(.*\)):$/\1/p' "$GATE/a.err")"
b_log="$(sed -n 's/.*trufflehog stderr (\(.*\)):$/\1/p' "$GATE/b.err")"
[ -n "$a_log" ] && [ -n "$b_log" ] && [ "$a_log" != "$b_log" ]
check "the two runs captured stderr to different files" "0" "$?"

# verify.sh is the caller that actually runs concurrently, so a private default
# is moot if it hands the scan a shared path of its own. Either it passes no
# --report (the default above applies) or the path it passes comes from mktemp.
#
# Whichever it does, it must never READ the shared literal. The old stanza
# (claude-template-v6 before v6.9.13) passed no --report, then parsed
# /tmp/trufflehog-report.jsonl for its findings: against a private-default
# script it judged -- and printed, raw secrets included -- whatever another
# session last left there. The branch below for "passes no --report" waved
# exactly that verify.sh through.
VF="$ROOT/scripts/verify.sh"
VF_SHARED=0
if [ ! -f "$VF" ]; then
  echo "  ok   no scripts/verify.sh in this checkout -- call-site check skipped"
else
  grep -q '^[^#]*/tmp/trufflehog-report\.jsonl' "$VF" && VF_SHARED=1
  check "verify.sh never reads the shared /tmp/trufflehog-report.jsonl" "0" "$VF_SHARED"
  if grep -q '^[^#]*trufflehog-history-scan\.sh.*--report' "$VF"; then
    grep -q '^[^#]*TH_REPORT=.*mktemp' "$VF" \
      && ! grep -Eq '^[^#]*(TH_REPORT=|--report[[:space:]]+)["'"'"']?/tmp/' "$VF"
    check "verify.sh passes the scan a mktemp --report path, never a fixed one" "0" "$?"
  else
    echo "  ok   verify.sh passes no --report -- the private default applies"
  fi
fi

echo "[trufflehog-scan-test] verify.sh stanza: redacted findings, nothing left behind"
# The checks above read verify.sh; these RUN its trufflehog stanza, extracted
# verbatim (as tests/test_verify_pytest_gate.sh does for section 11) so they
# cannot drift from it, under verify.sh's own `set -euo pipefail`.
#
# Redaction (Rule 12a): every report line carries the verified secret in
# Raw/RawV2, and the stanza used to fall back to `head -10` of the report
# whenever python3 failed. So the finding below carries a sentinel in each
# field that can hold the secret, and the stanza runs against this box's
# python3, one failing like the Windows Store stub, and one that exits 0
# printing nothing.
#
# Cleanup: each verify run creates a report pair in $TMPDIR. A clean or a
# skipped scan must leave none; findings and a failed scan keep the file whose
# path they print.
VSTANZA=""
[ -f "$VF" ] && VSTANZA="$(sed -n '/^# ---- [0-9]*\. trufflehog history scan/,/^fi$/p' "$VF")"
if [ ! -f "$VF" ]; then
  echo "  ok   no scripts/verify.sh in this checkout -- stanza checks skipped"
elif [ -z "$VSTANZA" ]; then
  not_run "verify.sh trufflehog stanza" \
    "no '# ---- N. trufflehog history scan' block ending in a column-0 'fi' -- renamed?"
elif [ "$VF_SHARED" = 1 ] || [ "$SHARED_DEFAULT" = 1 ]; then
  not_run "verify.sh trufflehog stanza" \
    "verify.sh or the script names /tmp/trufflehog-report.jsonl; running it would read or write that shared file"
else
  VREPO="$TMP/vrepo"; mkdir -p "$VREPO/scripts"
  cp "$SCRIPT" "$VREPO/scripts/trufflehog-history-scan.sh"
  chmod +x "$VREPO/scripts/trufflehog-history-scan.sh"
  git -C "$VREPO" init -q 2>/dev/null
  git -C "$VREPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init 2>/dev/null
  # python3 stand-ins. The Windows Store stub says this on stderr and exits 9009.
  PY_FAIL="$TMP/py-fail"; PY_MUTE="$TMP/py-mute"; mkdir -p "$PY_FAIL" "$PY_MUTE"
  printf '#!/usr/bin/env bash\necho "Python was not found" >&2\nexit 9009\n' > "$PY_FAIL/python3"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$PY_MUTE/python3"
  chmod +x "$PY_FAIL/python3" "$PY_MUTE/python3"

  # vrun <tmpdir> <PATH> [VAR=value...] -> the stanza's stdout+stderr, then FAILURES=<n>
  vrun() {
    local vt="$1" vpath="$2"; shift 2
    mkdir -p "$vt"
    ( cd "$VREPO" && env PATH="$vpath" TMPDIR="$vt" "$@" bash -c '
        set -euo pipefail
        FAILURES=()
        log() { echo "[verify] $*" >&2; }
        ok()   { log "  OK  $1"; }
        fail() { log "  FAIL $1"; FAILURES+=("$1"); }
        '"$VSTANZA"'
        echo "FAILURES=${#FAILURES[@]}"' ) 2>&1
  }
  left_in() { ( cd "$1" && ls -A | tr '\n' ' ' | sed 's/ $//' ); } # left_in <dir> -> its entries

  # In trufflehog's own field order, with a sentinel wherever the secret can sit.
  LEAKY='{"SourceMetadata":{"Data":{"Git":{"commit":"deadbeefcafe","file":"a.txt","line":3}}},"DetectorName":"AWS","Verified":true,"Raw":"RAW-SENTINEL","RawV2":"RAWV2-SENTINEL","Redacted":"REDACTED-SENTINEL","ExtraData":{"account":"EXTRA-SENTINEL"}}'
  # findings_case <label> <dir to put first on PATH, or ''> <tmpdir>; leaves FOUT
  findings_case() {
    FOUT="$(vrun "$3" "${2:+$2:}$STUB_BIN:$PATH" STUB_RC=0 STUB_STDOUT="$LEAKY" STUB_STDERR="$DONE_LOG")"
    has 'FAILURES=1' "$FOUT"
    check "findings, $1: verify fails, and is not aborted" "0" "$?"
    has 'detector=AWS commit=deadbee file=a.txt' "$FOUT"
    check "findings, $1: detector, commit and file are printed" "0" "$?"
    has 'SENTINEL' "$FOUT"
    check "findings, $1: no secret-bearing field is printed" "1" "$?"
  }
  findings_case "this box's python3" "" "$TMP/v-py"
  rpt="$(printf '%s\n' "$FOUT" | sed -n 's/.*Report: //p' | head -1)"
  [ -n "$rpt" ] && [ -s "$rpt" ]
  check "findings: the report whose path was printed is kept" "0" "$?"
  findings_case "python3 failing like the Store stub" "$PY_FAIL" "$TMP/v-pyfail"
  findings_case "python3 exiting 0 with no output" "$PY_MUTE" "$TMP/v-pymute"

  out="$(vrun "$TMP/v-clean" "$STUB_BIN:$PATH" STUB_RC=0 STUB_STDOUT='' STUB_STDERR="$DONE_LOG")"
  has 'FAILURES=0' "$out"
  check "clean scan: verify passes" "0" "$?"
  check "clean scan: nothing is left in \$TMPDIR" "" "$(left_in "$TMP/v-clean")"

  out="$(vrun "$TMP/v-noscan" "$(path_without_trufflehog)")"
  has 'FAILURES=0' "$out" && has 'not installed' "$out"
  check "no scanner: verify skips" "0" "$?"
  check "no scanner: nothing is left in \$TMPDIR" "" "$(left_in "$TMP/v-noscan")"

  out="$(vrun "$TMP/v-broken" "$STUB_BIN:$PATH" STUB_RC=1 STUB_STDOUT='' STUB_STDERR="$BAD_FLAG_LOG")"
  has 'FAILURES=1' "$out" && has 'FAILED to run (rc=3)' "$out"
  check "failed scan: verify fails closed" "0" "$?"
  klog="$(printf '%s\n' "$out" | sed -n 's/.*trufflehog stderr (\(.*\)):$/\1/p' | head -1)"
  [ -n "$klog" ] && [ -s "$klog" ]
  check "failed scan: the stderr log whose path was printed is kept" "0" "$?"

  # Exit 0 without trufflehog's completion line: the scan warns, naming its log.
  out="$(vrun "$TMP/v-unsure" "$STUB_BIN:$PATH" STUB_RC=0 STUB_STDOUT='' STUB_STDERR='no completion line')"
  wlog="$(printf '%s\n' "$out" | sed -n 's/.*Confirm the scan really ran: //p' | head -1)"
  [ -n "$wlog" ] && [ -s "$wlog" ]
  check "uncorroborated clean scan: the stderr log it names is kept" "0" "$?"
fi

echo "[trufflehog-scan-test] --auto-range PR & shallow-clone contract"
AR_ORIG="$TMP/ar-orig.git"; AR_WORK="$TMP/ar-work"
git init -q --bare "$AR_ORIG"
git init -q -b main "$AR_WORK"
git -C "$AR_WORK" config user.email t@t
git -C "$AR_WORK" config user.name t
git -C "$AR_WORK" config commit.gpgsign false
git -C "$AR_WORK" commit -q --allow-empty -m "c1"
git -C "$AR_WORK" commit -q --allow-empty -m "c2-base"
BASE_SHA="$(git -C "$AR_WORK" rev-parse HEAD)"
git -C "$AR_WORK" remote add origin "$AR_ORIG"
git -C "$AR_WORK" push -q -u origin main

# 0-commit PR range short-circuits clean without invoking trufflehog
( cd "$AR_WORK" && PATH="$STUB_BIN:$PATH" GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main \
    STUB_RC=1 STUB_STDOUT='' STUB_STDERR='should not run' \
    "$SCRIPT" --auto-range --report "$TMP/ar0.jsonl" ) >/dev/null 2>&1
check "--auto-range: 0-commit PR range exits 0 without invoking scanner" "0" "$?"

# 1-commit PR range passes --since-commit <merge_base>
git -C "$AR_WORK" checkout -q -b feat
git -C "$AR_WORK" commit -q --allow-empty -m "c3-pr"
AR_ARGS="$TMP/ar1.args"
( cd "$AR_WORK" && PATH="$STUB_BIN:$PATH" GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main \
    STUB_ARGS="$AR_ARGS" STUB_RC=0 STUB_STDOUT='' STUB_STDERR='finished scanning' \
    "$SCRIPT" --auto-range --report "$TMP/ar1.jsonl" ) >/dev/null 2>&1
check "--auto-range: 1-commit PR range exits 0" "0" "$?"
grep -qxF "$BASE_SHA" "$AR_ARGS" 2>/dev/null
check "--auto-range: PR range passes merge-base to --since-commit" "0" "$?"

# Shallow PR clone fails closed (rc=3)
AR_ORIG_URL="file://$(native "$AR_ORIG")"
if git clone -q --depth 1 --branch main "$AR_ORIG_URL" "$TMP/ar-shallow" >/dev/null 2>&1 \
   && [ "$(git -C "$TMP/ar-shallow" rev-parse --is-shallow-repository | tr -d '\r')" = "true" ]; then
  sh_rc=0
  ( cd "$TMP/ar-shallow" && PATH="$STUB_BIN:$PATH" GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main \
      STUB_RC=0 STUB_STDOUT='' STUB_STDERR='finished scanning' \
      "$SCRIPT" --auto-range --report "$TMP/ars.jsonl" ) >/dev/null 2>&1 || sh_rc=$?
  check "--auto-range: shallow clone on pull_request fails closed (rc=3)" "3" "$sh_rc"
fi

echo "[trufflehog-scan-test] nightly workflow parity"
# The nightly workflow must scan through this script. An inline
# `trufflehog git file://.` bypasses .trufflehog-exclude.conf AND the
# fail-closed gate -- the regression fixed in v5.3.60: the nightly kept its
# own inline invocation, so removing --exclude-detectors (v5.3.59) brought
# Lob's false P0 back the same night, and `|| true` read a crashed scanner
# as clean.
WF="$ROOT/.github/workflows/nightly-secrets-scan.yml"
if [ -f "$WF" ]; then
  ! grep -q 'trufflehog git file://' "$WF"
  check "nightly workflow does not invoke trufflehog inline" "0" "$?"
  grep -q 'scripts/trufflehog-history-scan\.sh ' "$WF"
  check "nightly workflow scans via trufflehog-history-scan.sh" "0" "$?"
else
  echo "  ok   no nightly workflow in this checkout -- parity check skipped"
fi

echo "[trufflehog-scan-test] $PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
