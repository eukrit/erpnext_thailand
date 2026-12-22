#!/usr/bin/env bash
# ensure-ar-cleanup-policy.sh: applies the fleet policy only where none exists,
# never fails a build, and the policy file keeps its safety rules.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$ROOT/scripts/ensure-ar-cleanup-policy.sh"; P="$ROOT/scripts/ar-cleanup-policy.json"
fail=0; ok() { echo "  ok: $1"; }; bad() { echo "  FAIL: $1"; fail=1; }
PY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done

# 1. The policy keeps 5 newest and latest*/keep-* tags, and every Delete has an age floor.
"$PY" - "$P" <<'PY' && ok "policy has its keep rules and age floors" || bad "policy lost a safety rule"
import json, sys
p = json.load(open(sys.argv[1]))
keep = [r for r in p if r["action"]["type"] == "Keep"]
assert any(r.get("mostRecentVersions", {}).get("keepCount", 0) >= 5 for r in keep)
assert any({"keep-", "latest"} <= set(r.get("condition", {}).get("tagPrefixes", [])) for r in keep)
for r in p:
    if r["action"]["type"] == "Delete":
        assert r["condition"].get("olderThan"), r["name"]
PY

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/w"
# A gcloud stub: describe answers with $STUB_POLICIES rules; set-cleanup-policies is logged.
cat > "$T/bin/gcloud" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
case "$*" in
  *"repositories describe"*) [ "${STUB_MISSING:-0}" = 1 ] && exit 1; echo "repo ${STUB_POLICIES:-}" ;;
  *"set-cleanup-policies"*) exit "${STUB_SET_RC:-0}" ;;
esac
STUB
chmod +x "$T/bin/gcloud"
export PATH="$T/bin:$PATH" STUB_LOG="$T/log"
run() { : > "$STUB_LOG"; (cd "$T/w" && "$S" "$@" >/dev/null 2>&1); echo $?; }

[ "$(STUB_POLICIES= run --repo r --location l)" = 0 ] && grep -q "set-cleanup-policies r --location=l" "$STUB_LOG" \
  && ok "no policy -> applies the fleet one" || bad "did not apply to a repo with no policy"
[ "$(STUB_POLICIES=3 run --repo r --location l)" = 0 ] && ! grep -q set-cleanup "$STUB_LOG" \
  && ok "existing policy -> left alone" || bad "overwrote an existing policy"
[ "$(STUB_POLICIES=3 run --repo r --location l --force)" = 0 ] && grep -q set-cleanup "$STUB_LOG" \
  && ok "--force replaces it" || bad "--force did not replace"
[ "$(STUB_MISSING=1 run --repo r --location l)" = 0 ] && ok "missing repo -> exit 0" || bad "missing repo failed the build"
[ "$(STUB_POLICIES= STUB_SET_RC=1 run --repo r --location l)" = 0 ] && ok "permission denied -> exit 0" || bad "a failed set failed the build"
[ "$(STUB_POLICIES= run --repo r --location l --dry-run)" = 0 ] && ! grep -q set-cleanup "$STUB_LOG" \
  && ok "--dry-run changes nothing" || bad "--dry-run changed something"
printf "substitutions:\n  _REGION: asia-southeast1\n  _AR_REPO: '{{PROJECT_NAME}}-images'\n" > "$T/w/cloudbuild.yaml"
[ "$(run)" = 0 ] && ! grep -q set-cleanup "$STUB_LOG" && ok "unrendered {{PROJECT_NAME}} -> nothing done" || bad "acted on a template placeholder"
printf "substitutions:\n  _REGION: us-central1\n  _AR_REPO: 'shop-images'\n" > "$T/w/cloudbuild.yaml"
[ "$(STUB_POLICIES= run)" = 0 ] && grep -q "set-cleanup-policies shop-images --location=us-central1" "$STUB_LOG" \
  && ok "reads _AR_REPO/_REGION from cloudbuild.yaml" || bad "did not read cloudbuild.yaml"
exit $fail
