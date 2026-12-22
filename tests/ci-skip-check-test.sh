#!/usr/bin/env bash
# ============================================================================
# ci-skip-check-test.sh — the v7.7.0 Actions-minutes cuts stay safe
# ============================================================================
# scripts/ci-skip-check.py decides full / docs / skip for a heavy CI job. These
# pin the decision, offline (--event / --files, never the API):
#
#   A. a code change                         -> full
#   B. docs/, data/, *.md, BUILD_LOG* only   -> docs
#   C. one code file among docs              -> full
#   D. a draft PR                            -> skip
#   E. not a pull_request (dispatch, schedule) -> full
#   F. changed files unknown / empty list    -> full (fails towards running)
#   G. .github/ci-docs-paths.txt REPLACES the defaults (a repo whose tests read
#      data/ drops data/*, so a data change runs them)
#   H. a rename out of docs/ counts its old path too (both sides listed)
#   I. $GITHUB_OUTPUT gets mode= and reason=
#
# And the workflows that use it (static, no YAML parser needed):
#
#   J. verify, semgrep, trivy-fs have no `push:` trigger; build-check neither
#   K. in verify, semgrep, trivy-fs and build-check, every step after the gate
#      step is conditioned on steps.gate.outputs.mode -- one unconditioned heavy
#      step would quietly run on every docs PR again
#   L. no heavy workflow uses paths-ignore / paths (a required check that never
#      reports blocks the merge -- the whole reason the gate is in the job)
#   M. build-check fires on ready_for_review, so a draft gets its build
#   N. nightly-secrets-scan is scheduled and runs gitleaks-history-scan.sh over
#      the full history (no --range), since verify now scans only PR commits
#   O. verify's docs path still scans the PR's commits for secrets
#
# Exit: 0 all pass · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$REPO/scripts/ci-skip-check.py"
WF="$REPO/.github/workflows"
PY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }

echo "ci-skip-check: heavy jobs skip only what is safe to skip"
[ -n "$PY" ] || { echo "  FAIL no python" >&2; exit 1; }
[ -f "$HELPER" ] || { echo "  FAIL $HELPER missing" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root"
printf '{"pull_request":{"number":7,"draft":false}}' > "$WORK/pr.json"
printf '{"pull_request":{"number":7,"draft":true}}'  > "$WORK/draft.json"

# mode <event-name> <event-file> <files-file|-> [root]
mode() {
  local files_args=()
  [ "$3" != "-" ] && files_args=(--files "$3")
  env -u GITHUB_OUTPUT -u GITHUB_STEP_SUMMARY -u GITHUB_TOKEN \
    "$PY" "$HELPER" --event-name "$1" --event "$2" "${files_args[@]}" --root "${4:-$WORK/root}" 2>/dev/null
}
files() { local f="$WORK/files.$RANDOM"; printf '%s\n' "$@" > "$f"; echo "$f"; }

[ "$(mode pull_request "$WORK/pr.json" "$(files src/app.py docs/x.html)")" = full ] \
  && ok "A/C: a code file among docs runs in full" || bad "A/C: code file -> full"
[ "$(mode pull_request "$WORK/pr.json" "$(files scripts/verify.sh)")" = full ] \
  && ok "A: a script change runs in full" || bad "A: script -> full"
m="$(mode pull_request "$WORK/pr.json" "$(files docs/reports/a.html data/projects/x.json README.md BUILD_LOG.md BUILD_LOG.d/v1.md sub/dir/NOTES.md CHANGELOG.md)")"
[ "$m" = docs ] && ok "B: docs/data/Markdown/build-log-only is docs" || bad "B: docs-only -> docs" "got $m"
m="$(mode pull_request "$WORK/draft.json" "$(files src/app.py)")"
[ "$m" = skip ] && ok "D: a draft PR skips" || bad "D: draft -> skip" "got $m"
m="$(mode workflow_dispatch "$WORK/pr.json" "$(files docs/a.html)")"
[ "$m" = full ] && ok "E: workflow_dispatch runs in full" || bad "E: dispatch -> full" "got $m"
m="$(mode schedule "$WORK/draft.json" -)"
[ "$m" = full ] && ok "E: a schedule runs in full, even with a draft-shaped payload" || bad "E: schedule -> full" "got $m"
m="$(mode pull_request "$WORK/pr.json" -)"
[ "$m" = full ] && ok "F: no file list (no token, no API) runs in full" || bad "F: unknown files -> full" "got $m"
: > "$WORK/empty"
m="$(mode pull_request "$WORK/pr.json" "$WORK/empty")"
[ "$m" = full ] && ok "F: an empty file list runs in full" || bad "F: empty -> full" "got $m"

mkdir -p "$WORK/custom/.github"
printf '# this repo tests its data\ndocs/*\n*.md\n' > "$WORK/custom/.github/ci-docs-paths.txt"
m="$(mode pull_request "$WORK/pr.json" "$(files data/estimator.json)" "$WORK/custom")"
[ "$m" = full ] && ok "G: ci-docs-paths.txt without data/* makes a data change run in full" || bad "G: override -> full" "got $m"
m="$(mode pull_request "$WORK/pr.json" "$(files docs/a.html)" "$WORK/custom")"
[ "$m" = docs ] && ok "G: ...and its docs/* still skips" || bad "G: override docs -> docs" "got $m"

# H: the API path lists previous_filename; exercise decide() directly.
h="$("$PY" - "$HELPER" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("csc", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
ev = {"pull_request": {"draft": False}}
print(m.decide("pull_request", ev, ["docs/run.py", "scripts/run.py"], m.DOCS_PATTERNS)[0])
PY
)"
[ "$h" = full ] && ok "H: a rename out of docs/ (old+new path) runs in full" || bad "H: rename -> full" "got $h"

out="$WORK/gh_output"; : > "$out"
GITHUB_OUTPUT="$out" "$PY" "$HELPER" --event-name pull_request --event "$WORK/pr.json" \
  --files "$(files docs/a.html)" --root "$WORK/root" >/dev/null 2>&1
grep -qx "mode=docs" "$out" && grep -q "^reason=" "$out" \
  && ok "I: GITHUB_OUTPUT gets mode= and reason=" || bad "I: GITHUB_OUTPUT" "$(cat "$out")"

# ---- the workflows ---------------------------------------------------------
HEAVY="verify.yml semgrep.yml trivy-fs.yml build-check.yml"
for w in $HEAVY; do
  f="$WF/$w"
  [ -f "$f" ] || { bad "J-M: $w exists"; continue; }
  if "$PY" - "$f" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
on = re.search(r"^on:\n((?:[ #].*\n|\n)*)", text, re.M)
sys.exit(1 if on and re.search(r"^  push:", on.group(1), re.M) else 0)
PY
  then ok "J: $w has no push trigger"; else bad "J: $w has no push trigger" "push: main re-runs what the PR ran"; fi

  grep -qE '^[[:space:]]+(paths|paths-ignore):' "$f" \
    && bad "L: $w uses paths/paths-ignore" "a required check that never reports blocks the merge" \
    || ok "L: $w has no paths filter"

  res="$("$PY" - "$f" <<'PY'
import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
steps, cur = [], None
for ln in lines:
    if re.match(r"^      - ", ln):
        cur = [ln]; steps.append(cur)
    elif cur is not None and (ln.startswith("        ") or not ln.strip()):
        cur.append(ln)
    elif cur is not None and not ln.startswith("      "):
        cur = None
gate = next((i for i, s in enumerate(steps) if any(re.match(r"^\s+id: gate\s*$", l) for l in s)), None)
if gate is None:
    print("no gate step"); sys.exit(0)
for s in steps[gate + 1:]:
    cond = [l for l in s if re.match(r"^\s+if:", l) or re.match(r"^      - if:", l)]
    if not any("steps.gate.outputs.mode" in l for l in cond):
        print("unconditioned: " + s[0].strip()); sys.exit(0)
print("ok")
PY
)"
  [ "$res" = ok ] && ok "K: every $w step after the gate is conditioned on its mode" \
    || bad "K: every $w step after the gate is conditioned on its mode" "$res"
done

grep -A2 '^  pull_request:' "$WF/build-check.yml" | grep -q 'ready_for_review' \
  && ok "M: build-check fires on ready_for_review" || bad "M: build-check fires on ready_for_review"

n="$WF/nightly-secrets-scan.yml"
if grep -qE "^[[:space:]]+- cron:" "$n" \
   && grep -E "gitleaks-history-scan\.sh" "$n" | grep -v -- "--range\|--auto-range" | grep -q .; then
  ok "N: nightly-secrets-scan is scheduled and scans the full gitleaks history"
else
  bad "N: nightly-secrets-scan is scheduled and scans the full gitleaks history" \
      "verify scans only PR commits since v7.7.0; the nightly scan is the full-history backstop"
fi

grep -q "gitleaks-history-scan.sh --auto-range" "$WF/verify.yml" \
  && grep -q "mode == 'docs'" "$WF/verify.yml" \
  && ok "O: verify's docs path still scans the PR's commits for secrets" \
  || bad "O: verify's docs path still scans the PR's commits for secrets"

echo "  ---- $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
