#!/usr/bin/env bash
# deliverable-guards-test.sh -- the two checks deliverable-guards.yml runs on every PR.
#   check-cost-terms.py   : cost wording fails only on a page someone besides the owner can
#                           open, and only above the adoption baseline
#   check-large-files.sh  : a new or grown file over the limit fails; shrinking one passes
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; }
expect() {  # expect <rc> <name> <cmd...>
  local want="$1" name="$2"; shift 2
  "$@" >"$WORK/out" 2>&1; local rc=$?
  if [ "$rc" = "$want" ]; then ok "$name"; else bad "$name (rc=$rc, want $want)"; cat "$WORK/out" >&2; fi
}
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[deliverable-guards-test] no working python3/python -- skipping (will run in CI)" >&2; exit 2; }
cost() { (cd "$WORK/c" && "$PY" "$REPO/scripts/check-cost-terms.py" "$@"); }

mkdir -p "$WORK/c/docs"
expect 0 "cost: no gateway-pages.json is nothing to check" cost
printf '<p>Total ฿1,000</p><script>var cogs=1</script>\n' > "$WORK/c/docs/quote.html"
printf '<p>COGS 700 · 30%% GM</p>\n'                        > "$WORK/c/docs/pnl.html"
cat > "$WORK/c/gateway-pages.json" <<'JSON'
{"pages": [{"path": "docs/quote.html", "visibility": "public"},
           {"path": "docs/pnl.html", "visibility": "admin"}]}
JSON
expect 0 "cost: a sell-price page passes; script text and admin pages are not read" cost
sed -i 's/"admin"/"shared"/' "$WORK/c/gateway-pages.json"
expect 1 "cost: the same costing page shared with colleagues fails" cost
expect 0 "cost: --write-baseline records it" cost --write-baseline
expect 0 "cost: a baselined page that has not changed passes" cost
printf '<p>COGS 700 · 30%% GM · landed cost 650</p>\n' > "$WORK/c/docs/pnl.html"
expect 1 "cost: a new term on a baselined page fails" cost

G=(git -C "$WORK/g" -c user.email=t@t -c user.name=t)
mkdir -p "$WORK/g"; git -C "$WORK/g" init -q -b main
head -c 3000000 /dev/zero > "$WORK/g/big.bin"; "${G[@]}" add -A; "${G[@]}" commit -qm base
"${G[@]}" switch -qc pr
lf() { (cd "$WORK/g" && LARGE_FILE_LIMIT_MB=2 "$REPO/scripts/check-large-files.sh" main); }
head -c 2500000 /dev/zero > "$WORK/g/big.bin"; "${G[@]}" commit -qam shrink
expect 0 "large: a file over the limit may shrink" lf
head -c 2500000 /dev/zero > "$WORK/g/new.glb"; "${G[@]}" add -A; "${G[@]}" commit -qm add
expect 1 "large: a new file over the limit fails" lf
"${G[@]}" rm -q new.glb; "${G[@]}" commit -qm drop
head -c 3500000 /dev/zero > "$WORK/g/big.bin"; "${G[@]}" commit -qam grow
expect 1 "large: a file over the limit may not grow" lf

echo "deliverable-guards: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
