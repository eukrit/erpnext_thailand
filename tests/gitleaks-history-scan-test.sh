#!/usr/bin/env bash
# ============================================================================
# gitleaks-history-scan-test.sh — history is scanned, and a scan that did not
# run is never reported clean
# ============================================================================
# scripts/gitleaks-history-scan.sh (v6.18.0) is verify.sh §3a. These are the
# properties it exists for, each against a throwaway repo:
#
#   A. a secret committed and deleted again: the tree scan passes (the gap),
#      the history scan reports it
#   B. the same finding pinned in .gitleaksignore -> clean
#   C. the secret committed AGAIN after the pin -> reported (a pin is one commit)
#   D. --range over only the deleting commit (a cleanup PR) -> clean
#   E. a file gitignored NOW but committed earlier -> reported (the history scan
#      must not borrow gitleaks-scan.sh's .gitignore allowlist)
#   F. --range git cannot resolve -> exit 3 (gitleaks itself would exit 0)
#   G. shallow clone -> exit 3 (gitleaks would scan one commit and say clean)
#   H. gitleaks not on PATH -> exit 2
#   I. this repo's .gitleaks.toml exempts none of the paths the template's used
#      to: scripts/*.py|sh, docs/*.html, CLAUDE.md, BUILD_LOG.md, README.md.
#      Always run in the template. In a scaffold it is skipped where the repo's
#      config carries an allowlist of its own -- that file is project-owned and
#      may legitimately exempt something.
#   J. gitleaks is handed --no-textconv in --log-opts, for the full scan and for
#      --range. Against a stub that records its argv, so it runs everywhere,
#      gitleaks installed or not.
#   K. a textconv driver that fails does not stop the scan (v6.18.1)
#   L. a textconv driver that hides a secret does not hide it from the scan
#      (v6.18.1). Git for Windows maps *.doc/*.pdf/... to astextplain in its
#      system config; K and L use repo-local drivers so they bite on any OS.
#   M. --auto-range (v7.7.0): on a pull_request (GITHUB_EVENT_NAME, with
#      GITHUB_BASE_REF) it scans <merge base>..HEAD; in any other CI run, and
#      when there is no merge base, it scans the full history. Stub-based, like J.
#   N. --auto-range on a local run (v7.8.2; no CI / GITHUB_ACTIONS /
#      VERIFY_CI_MODE): <merge base with origin/main>..HEAD; GITLEAKS_HISTORY_FULL=1
#      and a repo with no origin default keep the full history; a live lock
#      makes the scan wait, a stale one is taken over. Stub-based.
#
# No secret literal appears in this file: the fixture value is assembled at run
# time, so the template's own scans never see one.
#
# Exit: 0 all pass (skips are not failures) · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HIST="$REPO/scripts/gitleaks-history-scan.sh"
TREE="$REPO/scripts/gitleaks-scan.sh"
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); echo "  ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }
skip() { SKIP=$((SKIP+1)); echo "  skip $1"; echo "       $2"; }
done_() { echo "  ---- $PASS passed, $FAIL failed, $SKIP skipped"; [ "$FAIL" -eq 0 ]; exit $?; }

echo "gitleaks-history-scan: history is scanned, and fails closed"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

g() { git -c user.email=t@t -c user.name=t -c core.autocrlf=false "$@"; }

# --- J (first: it needs no gitleaks) ----------------------------------------
STUB="$WORK/stub-bin"
mkdir -p "$STUB" "$WORK/argv-repo"
cat > "$STUB/gitleaks" <<'EOF'
#!/usr/bin/env bash
[ "${2:-}" = "--help" ] && exit 0      # `gitleaks git --help`: pick the git form
printf '%s\n' "$@" > "$GITLEAKS_ARGV"
EOF
chmod +x "$STUB/gitleaks"
( cd "$WORK/argv-repo" && g init -q . && printf 'x\n' > a.txt && g add -A && g commit -qm one \
  && printf 'y\n' >> a.txt && g commit -qam two ) >/dev/null 2>&1
for rev in HEAD HEAD~1..HEAD; do
  rm -f "$WORK/argv"
  set -- ; [ "$rev" = HEAD ] || set -- --range "$rev"
  ( cd "$WORK/argv-repo" && GITLEAKS_ARGV="$WORK/argv" PATH="$STUB:$PATH" bash "$HIST" "$@" ) >/dev/null 2>&1
  opts="$(sed -n 's/^--log-opts=//p' "$WORK/argv" 2>/dev/null)"
  case " $opts " in
    *" --no-textconv "*) case " $opts " in
                           *" $rev "*) ok "J: --log-opts carries --no-textconv ($rev)" ;;
                           *) bad "J: --log-opts carries --no-textconv ($rev)" "range dropped: '$opts'" ;;
                         esac ;;
    *) bad "J: --log-opts carries --no-textconv ($rev)" "got: '${opts:-no --log-opts; gitleaks not called}'" ;;
  esac
done

# --- M (stub, like J) --------------------------------------------------------
mrepo="$WORK/auto-repo"; mkdir -p "$mrepo"
( cd "$mrepo" && g init -q . && printf 'x
' > a.txt && g add -A && g commit -qm base   && g update-ref refs/remotes/origin/main HEAD   && printf 'y
' >> a.txt && g commit -qam pr-one ) >/dev/null 2>&1
mb="$(git -C "$mrepo" rev-parse refs/remotes/origin/main)"
m_opts() {  # <env assignments...> -- prints gitleaks' --log-opts value
  rm -f "$WORK/argv"
  ( cd "$mrepo" && env -u GITHUB_EVENT_NAME -u GITHUB_BASE_REF -u CI -u GITHUB_ACTIONS -u VERIFY_CI_MODE -u GITLEAKS_HISTORY_FULL "$@"       GITLEAKS_ARGV="$WORK/argv" PATH="$STUB:$PATH" bash "$HIST" --auto-range ) >"$WORK/m.log" 2>&1
  sed -n 's/^--log-opts=//p' "$WORK/argv" 2>/dev/null
}
o="$(m_opts GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main)"
case " $o " in
  *" ${mb}..HEAD "*) ok "M: pull_request scans the PR's commits only (merge base..HEAD)" ;;
  *) bad "M: pull_request scans the PR's commits only" "got: '$o'" ;;
esac
o="$(m_opts CI=true GITHUB_EVENT_NAME=push)"
case " $o " in
  *" HEAD "*) case "$o" in *..*) bad "M: a non-PR run keeps the full history" "got a range: '$o'" ;;
                           *) ok "M: a non-PR run keeps the full history" ;; esac ;;
  *) bad "M: a non-PR run keeps the full history" "got: '$o'" ;;
esac
o="$(m_opts CI=true GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=no-such-branch)"
case "$o" in
  *..*) bad "M: no merge base widens to the full history" "got a range: '$o'" ;;
  *HEAD*) grep -q "full history instead" "$WORK/m.log"             && ok "M: no merge base widens to the full history, and says so"             || bad "M: no merge base widens to the full history" "no warning in the log" ;;
  *) bad "M: no merge base widens to the full history" "got: '$o'" ;;
esac

# --- N (stub, like J and M) -------------------------------------------------
export TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"
o="$(m_opts)"
case " $o " in
  *" ${mb}..HEAD "*) ok "N: a local run scans the commits since origin/main" ;;
  *) bad "N: a local run scans the commits since origin/main" "got: '$o'" ;;
esac
o="$(m_opts VERIFY_CI_MODE=1)"
case "$o" in *..*) bad "N: verify.sh --ci-mode keeps the full history" "got a range: '$o'" ;;
  *HEAD*) ok "N: verify.sh --ci-mode keeps the full history" ;;
  *) bad "N: verify.sh --ci-mode keeps the full history" "got: '$o'" ;; esac
o="$(m_opts GITLEAKS_HISTORY_FULL=1)"
case "$o" in *..*) bad "N: GITLEAKS_HISTORY_FULL=1 forces the full history" "got a range: '$o'" ;;
  *HEAD*) ok "N: GITLEAKS_HISTORY_FULL=1 forces the full history" ;;
  *) bad "N: GITLEAKS_HISTORY_FULL=1 forces the full history" "got: '$o'" ;; esac
nrepo="$WORK/no-origin"; mkdir -p "$nrepo"
( cd "$nrepo" && g init -q . && printf 'x
' > a.txt && g add -A && g commit -qm one ) >/dev/null 2>&1
rm -f "$WORK/argv"
( cd "$nrepo" && env -u CI -u GITHUB_ACTIONS -u VERIFY_CI_MODE -u GITHUB_EVENT_NAME     GITLEAKS_ARGV="$WORK/argv" PATH="$STUB:$PATH" bash "$HIST" --auto-range ) >"$WORK/n.log" 2>&1
o="$(sed -n 's/^--log-opts=//p' "$WORK/argv" 2>/dev/null)"
case "$o" in *..*) bad "N: no origin default widens to the full history" "got a range: '$o'" ;;
  *HEAD*) ok "N: no origin default widens to the full history" ;;
  *) bad "N: no origin default widens to the full history" "got: '$o'" ;; esac
# A live lock (this shell's pid) holds the scan until GITLEAKS_LOCK_WAIT.
mkdir -p "$TMPDIR/gitleaks-history-scan.lock" && echo "$$" > "$TMPDIR/gitleaks-history-scan.lock/pid"
o="$(m_opts GITLEAKS_LOCK_WAIT=2)"
if grep -q "waiting for it" "$WORK/m.log" && grep -q "running anyway" "$WORK/m.log" && [ -n "$o" ]; then
  ok "N: a live lock makes the scan wait, then run"
else bad "N: a live lock makes the scan wait, then run" "$(tr '
' ' ' < "$WORK/m.log")"; fi
[ -d "$TMPDIR/gitleaks-history-scan.lock" ] && ok "N: a scan never removes a lock it does not hold"   || bad "N: a scan never removes a lock it does not hold" "the other owner's lock is gone"
# A stale lock (dead pid) is taken over at once, and released after.
echo 999999 > "$TMPDIR/gitleaks-history-scan.lock/pid"
o="$(m_opts GITLEAKS_LOCK_WAIT=0)"
if grep -q "stale lock" "$WORK/m.log" && [ -n "$o" ] && [ ! -d "$TMPDIR/gitleaks-history-scan.lock" ]; then
  ok "N: a stale lock is taken over and released"
else bad "N: a stale lock is taken over and released" "$(tr '
' ' ' < "$WORK/m.log")"; fi
unset TMPDIR

if ! command -v gitleaks >/dev/null 2>&1; then
  skip "A-I, K, L" "gitleaks is not installed"
  done_
fi

REAL="ghp""_aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5"   # github-pat, always reported

hist() {  # hist <dir> [args...]  -> RC, output in $WORK/out
  local d="$1"; shift
  ( cd "$d" && bash "$HIST" "$@" ) >"$WORK/out" 2>&1
  RC=$?
}

# A repo whose history holds a secret its tip does not: base, add, delete.
D="$WORK/hist"
mkdir -p "$D" && (
  cd "$D" && g init -q . \
  && printf 'base\n' > a.txt && g add -A && g commit -qm base \
  && printf 'TOKEN = "%s"\n' "$REAL" > leak.py && g add -A && g commit -qm add \
  && g rm -q leak.py && g commit -qm remove
) >/dev/null 2>&1 || { bad "fixture: could not build the history repo"; done_; }

# --- A ----------------------------------------------------------------------
( cd "$D" && bash "$TREE" --report "$WORK/tree.json" ) >/dev/null 2>&1
TREE_RC=$?
hist "$D"
if [ "$TREE_RC" -eq 0 ] && [ "$RC" -eq 1 ]; then
  ok "A: a deleted secret passes the tree scan and fails the history scan"
else
  bad "A: a deleted secret passes the tree scan and fails the history scan" \
      "tree rc=$TREE_RC (want 0), history rc=$RC (want 1): $(tail -n 2 "$WORK/out")"
fi

# --- B ----------------------------------------------------------------------
FP="$(grep -oE '[0-9a-f]{40}:leak\.py:[a-z-]+:[0-9]+' "$WORK/out" | head -1)"
if [ -z "$FP" ]; then
  bad "B: a pinned fingerprint is honoured" "no fingerprint printed for the finding"
else
  printf '%s\n' "$FP" > "$D/.gitleaksignore"
  hist "$D"
  if [ "$RC" -eq 0 ]; then ok "B: a pinned fingerprint is honoured"
  else bad "B: a pinned fingerprint is honoured" "rc=$RC: $(tail -n 2 "$WORK/out")"; fi

  # --- C --------------------------------------------------------------------
  ( cd "$D" && printf 'TOKEN = "%s"\n' "$REAL" > again.py && g add again.py && g commit -qm again \
    && g rm -q again.py && g commit -qm "remove again" ) >/dev/null 2>&1
  hist "$D"
  if [ "$RC" -eq 1 ]; then ok "C: the same secret committed again is reported despite the pin"
  else bad "C: the same secret committed again is reported despite the pin" "rc=$RC"; fi
fi

# --- D ----------------------------------------------------------------------
hist "$D" --range HEAD~1..HEAD
if [ "$RC" -eq 0 ]; then ok "D: a range holding only the deleting commit is clean (cleanup PRs pass)"
else bad "D: a range holding only the deleting commit is clean (cleanup PRs pass)" "rc=$RC"; fi

# --- E ----------------------------------------------------------------------
E="$WORK/ignored"
mkdir -p "$E" && (
  cd "$E" && g init -q . \
  && printf 'TOKEN = "%s"\n' "$REAL" > vendored.py && g add -A && g commit -qm add \
  && g rm -q --cached vendored.py && printf 'vendored.py\n' > .gitignore && g add -A && g commit -qm ignore
) >/dev/null 2>&1
hist "$E"
if [ "$RC" -eq 1 ]; then ok "E: a now-gitignored file's committed secret is still reported"
else bad "E: a now-gitignored file's committed secret is still reported" "rc=$RC"; fi

# --- F ----------------------------------------------------------------------
hist "$D" --range no-such-ref..HEAD
if [ "$RC" -eq 3 ]; then ok "F: an unresolvable range is exit 3, not clean"
else bad "F: an unresolvable range is exit 3, not clean" "rc=$RC"; fi

# --- G ----------------------------------------------------------------------
SRC_PATH="$D"; command -v cygpath >/dev/null 2>&1 && SRC_PATH="$(cygpath -m "$D")"
SRC_URL="file://$SRC_PATH"
if git clone -q --depth 1 "$SRC_URL" "$WORK/shallow" >/dev/null 2>&1 \
   && [ "$(git -C "$WORK/shallow" rev-parse --is-shallow-repository)" = "true" ]; then
  hist "$WORK/shallow"
  if [ "$RC" -eq 3 ]; then ok "G: a shallow clone is exit 3, not clean"
  else bad "G: a shallow clone is exit 3, not clean" "rc=$RC"; fi
else
  skip "G: a shallow clone is exit 3, not clean" "could not make a shallow clone here"
fi

# --- H ----------------------------------------------------------------------
NO_GL=""
IFS=: read -ra parts <<<"$PATH"
for p in "${parts[@]}"; do
  if [ -x "$p/gitleaks" ] || [ -x "$p/gitleaks.exe" ]; then continue; fi
  NO_GL="${NO_GL:+$NO_GL:}$p"
done
( cd "$D" && PATH="$NO_GL" bash "$HIST" ) >/dev/null 2>&1
RC=$?
if [ "$RC" -eq 2 ]; then ok "H: no gitleaks on PATH is exit 2"
else bad "H: no gitleaks on PATH is exit 2" "rc=$RC"; fi

# --- I ----------------------------------------------------------------------
# In the template the check always runs: its default must never regain a path
# glob. Template detected by the git remote, as verify.sh §7 does.
CFG="$REPO/.gitleaks.toml"
IS_TEMPLATE=0
git -C "$REPO" remote get-url origin 2>/dev/null | grep -qE "claude-template-v|/repo-template(\.git)?$" && IS_TEMPLATE=1
if [ ! -f "$CFG" ]; then
  skip "I: .gitleaks.toml exempts no human-authored path" "this repo has no .gitleaks.toml"
elif [ "$IS_TEMPLATE" = 0 ] && grep -qE '^[[:space:]]*\[\[?[[:space:]]*allowlists?[[:space:]]*\]\]?' "$CFG"; then
  skip "I: .gitleaks.toml exempts no human-authored path" \
       "this repo's .gitleaks.toml carries its own allowlist (project-owned)"
else
  I="$WORK/paths"
  mkdir -p "$I/scripts" "$I/docs" && (
    cd "$I" && g init -q . && cp "$CFG" .gitleaks.toml
    for f in scripts/x.py scripts/x.sh docs/x.html CLAUDE.md BUILD_LOG.md README.md; do
      printf 'TOKEN = "%s"\n' "$REAL" > "$f"
    done
    g add -A && g commit -qm paths
  ) >/dev/null 2>&1
  ( cd "$I" && bash "$TREE" --report "$WORK/paths.json" ) >/dev/null 2>&1
  missed=""
  for f in scripts/x.py scripts/x.sh docs/x.html CLAUDE.md BUILD_LOG.md README.md; do
    grep -q "\"$f\"" "$WORK/paths.json" 2>/dev/null || missed="$missed $f"
  done
  if [ -z "$missed" ]; then ok "I: .gitleaks.toml exempts no human-authored path"
  else bad "I: .gitleaks.toml exempts no human-authored path" "not reported:$missed"; fi
fi

# --- K, L -------------------------------------------------------------------
# Repo-local textconv drivers. git runs them through its own sh, which Git for
# Windows may not share a /tmp with, hence the native path.
TC="$WORK"; command -v cygpath >/dev/null 2>&1 && TC="$(cygpath -m "$WORK")"
printf '#!/bin/sh\necho "I cannot open $1 for reading" >&2\nexit 1\n' > "$WORK/tc-fail"
printf '#!/bin/sh\necho redacted\n' > "$WORK/tc-hide"
textconv_repo() {  # textconv_repo <dir> <driver> <glob> <file> <content>
  mkdir -p "$1" && (
    cd "$1" && g init -q . \
    && g config "diff.$2.textconv" "sh '$TC/tc-$2'" \
    && printf '%s diff=%s\n' "$3" "$2" > "$(g rev-parse --git-path info/attributes)" \
    && printf '%s\n' "$5" > "$4" && g add -A && g commit -qm "add $4"
  ) >/dev/null 2>&1
}

textconv_repo "$WORK/tc-k" fail '*.doc' notes.doc 'meeting notes'
hist "$WORK/tc-k"
if [ "$RC" -eq 0 ]; then ok "K: a failing textconv driver does not stop the scan"
else bad "K: a failing textconv driver does not stop the scan" "rc=$RC (want 0): $(tail -n 3 "$WORK/out")"; fi

textconv_repo "$WORK/tc-l" hide '*.cfg' app.cfg "TOKEN = \"$REAL\""
hist "$WORK/tc-l"
if [ "$RC" -eq 1 ] && grep -q 'app\.cfg' "$WORK/out"; then
  ok "L: the committed bytes are scanned, not a textconv rendering of them"
else
  bad "L: the committed bytes are scanned, not a textconv rendering of them" "rc=$RC (want 1): $(tail -n 3 "$WORK/out")"
fi

done_
