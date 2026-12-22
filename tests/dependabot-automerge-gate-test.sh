#!/usr/bin/env bash
# dependabot-automerge-gate-test.sh -- pins issue #71: dependabot-auto-merge.yml
# must not call `gh pr merge` unless the base branch has >=1 required status
# check, read successfully. Extracts the real "Enable auto-merge" step's script
# from the workflow and runs it against a stubbed gh, so the test exercises the
# shipped YAML, not a copy of it. Offline; no GitHub call leaves the machine.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WF="$REPO_DIR/.github/workflows/dependabot-auto-merge.yml"
PY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[dependabot-gate-test] no python -- skipped"; exit 2; }
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && printf '       %s\n' "$2" >&2; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# A step's `run: |` block, de-indented. stdlib only: CI runners lack PyYAML.
extract() {   # extract <step-name-prefix> <out>
"$PY" - "$WF" "$1" > "$2" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
i = next(n for n, l in enumerate(lines) if l.strip().startswith("- name: " + sys.argv[2]))
j = next(n for n in range(i, len(lines)) if lines[n].strip() == "run: |")
body, ind = [], None
for l in lines[j + 1:]:
    if l.strip() and ind is None:
        ind = len(l) - len(l.lstrip())
    if l.strip() and len(l) - len(l.lstrip()) < ind:
        break
    body.append(l[ind:] if l.strip() else "")
print("\n".join(body))
PY
}
extract "Enable auto-merge" "$T/step.sh"
extract "Approve" "$T/approve.sh"
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
case "$1 $2" in
  "api repos/"*)
    [ "${STUB_API_RC:-0}" = 0 ] || { echo '{"message":"Resource not accessible by integration"}'; exit "$STUB_API_RC"; }
    printf '%s\n' "$STUB_CHECKS"; exit 0 ;;
  "pr merge") echo "merged"; exit 0 ;;
  "pr review") [ -n "${STUB_REVIEW_OUT:-}" ] && echo "$STUB_REVIEW_OUT" >&2; exit "${STUB_REVIEW_RC:-0}" ;;
esac
exit 97
STUB
chmod +x "$T/bin/gh"

run() {   # run <checks-count> [api-rc]
  : > "$T/log"
  OUT="$(env PATH="$T/bin:$PATH" STUB_LOG="$T/log" STUB_CHECKS="$1" STUB_API_RC="${2:-0}" \
           PAT_OK= PR_URL=https://github.com/o/r/pull/1 UPDATE_TYPE=version-update:semver-patch \
           REPO=o/r BASE_REF=main bash "$T/step.sh" 2>&1)"; RC=$?
}
merged() { grep -q '^pr merge' "$T/log"; }

run 0
if [ "$RC" = 0 ] && ! merged && printf '%s' "$OUT" | grep -q 'no readable required status checks'; then
  ok "zero required checks: warns, exits 0, does NOT merge"
else bad "zero required checks: warns, exits 0, does NOT merge" "rc=$RC merged=$(merged && echo y || echo n)"; fi
run "" 1
if [ "$RC" = 0 ] && ! merged; then ok "unreadable protection: fails closed, does NOT merge"
else bad "unreadable protection: fails closed, does NOT merge" "rc=$RC"; fi
run "garbage"
if ! merged; then ok "non-numeric answer: does NOT merge"; else bad "non-numeric answer: does NOT merge"; fi
run 4
if [ "$RC" = 0 ] && grep -q '^pr merge --auto --squash' "$T/log"; then ok "4 required checks: enables auto-merge"
else bad "4 required checks: enables auto-merge" "rc=$RC log=$(tr '\n' ';' < "$T/log")"; fi
if grep -q '^api repos/o/r/branches/main ' "$T/log"; then ok "reads branches/<base>, which GITHUB_TOKEN can read"
else bad "reads branches/<base>, which GITHUB_TOKEN can read" "$(head -1 "$T/log")"; fi

# The approve step: a dead PAT (401) must degrade to GITHUB_TOKEN, not stop the job.
approve() {   # approve <rc> <stderr>
  : > "$T/out"
  OUT="$(env PATH="$T/bin:$PATH" STUB_LOG="$T/log" STUB_REVIEW_RC="$1" STUB_REVIEW_OUT="$2" GITHUB_OUTPUT="$T/out" \
           PR_URL=https://github.com/o/r/pull/1 REPO=o/r bash "$T/approve.sh" 2>&1)"; RC=$?
}
approve 0 ""
if [ "$RC" = 0 ] && grep -qx 'pat_ok=true' "$T/out"; then ok "working PAT: approves, pat_ok=true"
else bad "working PAT: approves, pat_ok=true" "rc=$RC out=$(cat "$T/out")"; fi
approve 1 "HTTP 401: Bad credentials (https://api.github.com/graphql)"
if [ "$RC" = 0 ] && grep -qx 'pat_ok=false' "$T/out" && printf '%s' "$OUT" | grep -q '::warning::DEPENDABOT_APPROVE_TOKEN'; then
  ok "dead PAT (401): warns, exits 0, pat_ok=false"
else bad "dead PAT (401): warns, exits 0, pat_ok=false" "rc=$RC out=$(cat "$T/out")"; fi
approve 1 "GraphQL: Could not resolve to a PullRequest"
if [ "$RC" = 1 ] && ! grep -q 'pat_ok' "$T/out"; then ok "other approve error: still fails the job"
else bad "other approve error: still fails the job" "rc=$RC"; fi
if grep -qF "GH_TOKEN: \${{ steps.approve.outputs.pat_ok == 'true' && secrets.DEPENDABOT_APPROVE_TOKEN || secrets.GITHUB_TOKEN }}" "$WF"; then
  ok "merge step uses the PAT only when the approve step said it works"
else bad "merge step uses the PAT only when the approve step said it works"; fi

# ---- majors are held, not merged ------------------------------------------
# The gate is a step-level `if:` on the ONLY two steps that can advance a PR
# (approve, enable auto-merge). Assert both carry it and that the hold step
# exists -- a workflow that merges majors passes every test above.
MAJ="steps.meta.outputs.update-type != 'version-update:semver-major'"
if grep -qF "if: steps.meta.outputs.update-type != 'version-update:semver-major'" "$WF" \
   && [ "$(grep -cF "$MAJ" "$WF")" -ge 2 ]; then
  ok "approve and enable-auto-merge are both gated on 'not a major'"
else bad "approve and enable-auto-merge are both gated on 'not a major'" \
      "found $(grep -cF "$MAJ" "$WF") gate(s), expected >= 2"; fi

if grep -qF "if: steps.meta.outputs.update-type == 'version-update:semver-major'" "$WF" \
   && grep -q 'Hold majors for a human' "$WF"; then
  ok "a major gets an explicit hold step"
else bad "a major gets an explicit hold step"; fi

# The hold must comment once, not on every push to the branch.
if awk '/Hold majors for a human/,/^      - name: Approve/' "$WF" | grep -q 'ACTION" = opened'; then
  ok "the hold notice is posted once, on 'opened'"
else bad "the hold notice is posted once, on 'opened'"; fi

echo "[dependabot-gate-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
