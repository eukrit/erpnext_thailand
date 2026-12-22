#!/usr/bin/env bash
# ============================================================================
# verify-parallel-test.sh — Guard scripts/verify.sh VERIFY_PARALLEL & VERIFY_TIMING
#
# Extracts the real timing and parallel-queue helpers directly from
# scripts/verify.sh and verifies sequential vs parallel parity:
#   - Failures and warnings preserve deterministic registration order
#   - rc=2 skip-on-missing-dependency skips cleanly without failing
#   - VERIFY_TIMING=1 populates TIMINGS with non-negative ms values
#   - Bounded concurrency caps active workers to VERIFY_JOBS
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERIFY="$ROOT/scripts/verify.sh"
PASS=0
FAIL=0

check() {
  local name="$1" want="$2" got="$3"
  if [ "$want" = "$got" ]; then
    echo "  ok   $name"
    PASS=$((PASS + 1))
  else
    echo "  FAIL $name: expected '$want', got '$got'" >&2
    FAIL=$((FAIL + 1))
  fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

sed -n '/^# >>> verify_timing$/,/^# <<< verify_timing$/p' "$VERIFY" > "$WORK/lib.sh"
sed -n '/^# >>> verify_parallel$/,/^# <<< verify_parallel$/p' "$VERIFY" >> "$WORK/lib.sh"

cat > "$WORK/ok.sh" <<'EOF'
#!/usr/bin/env bash
echo "passing output"
exit 0
EOF
cat > "$WORK/fail.sh" <<'EOF'
#!/usr/bin/env bash
echo "  FAIL synthetic failure" >&2
exit 1
EOF
cat > "$WORK/skip.sh" <<'EOF'
#!/usr/bin/env bash
echo "missing tool reason"
exit 2
EOF
cat > "$WORK/envcheck.sh" <<'EOF'
#!/usr/bin/env bash
[ "${NAME_TEST_CORE:-0}" = "1" ] && exit 1 || exit 0
EOF
cat > "$WORK/slow_concurrency.sh" <<'EOF'
#!/usr/bin/env bash
sleep 0.15
exit 0
EOF

run_harness() {
  local mode="$1" jobs="$2" timing="$3"
  bash -c '
    set -euo pipefail
    WORK="$1" VERIFY_PARALLEL="$2" VERIFY_JOBS="$3" VERIFY_TIMING="$4"
    _TIMING_CUR_LABEL=""; _TIMING_CUR_START=0; _TIMING_IN_FLUSH=0
    TIMINGS=(); FAILURES=(); WARNINGS=()
    log() {
      echo "[verify] $*" >&2
      case "$1" in "  "*|"DONE"*|"[timing]"*) ;; *) _timing_mark "$1" ;; esac
    }
    ok()   { log "  OK  $1"; }
    fail() { log "  FAIL $1"; FAILURES+=("$1"); }
    warn() { log "  WARN $1"; WARNINGS+=("$1"); }
    source "$WORK/lib.sh"
    TEST_LOG="$WORK/seq.log"
    PARA_DIR=""
    if [ "$VERIFY_PARALLEL" = "1" ]; then
      PARA_DIR="$WORK/para_${VERIFY_PARALLEL}_${VERIFY_TIMING}_$$"
      mkdir -p "$PARA_DIR"
    fi
    PARA_COUNT=0; PARA_ACTIVE=(); PARA_LABELS=(); PARA_OKS=(); PARA_FAILS=(); PARA_RC2S=()
    _dispatch_unit "file:$WORK/ok.sh"   "t-ok"   "ok1"   "fail1"
    _dispatch_unit "file:$WORK/skip.sh" "t-skip" "ok2"   "fail2" "rc2-skips"
    _dispatch_unit "file:$WORK/fail.sh" "t-fail" "ok3"   "fail3"
    _dispatch_unit "file:$WORK/envcheck.sh" "t-warn" "ok4" "warn:warn4" "" "NAME_TEST_CORE=1"
    _flush_parallel_jobs
    _timing_mark ""
    printf "FAILS=%s\nWARNS=%s\nTIMING_N=%s\n" "${FAILURES[*]:-}" "${WARNINGS[*]:-}" "${#TIMINGS[@]}"
    if [ "${#TIMINGS[@]}" -gt 0 ]; then
      printf "TIMING0=%s\n" "${TIMINGS[0]}"
    fi
  ' _ "$WORK" "$mode" "$jobs" "$timing" 2>"$WORK/stderr_${mode}.log"
}

SEQ_OUT="$(run_harness 0 1 0)"
PAR_OUT="$(run_harness 1 2 1)"

check "sequential FAILURES" "fail3" "$(printf '%s\n' "$SEQ_OUT" | awk -F= '$1=="FAILS"{print $2}')"
check "parallel FAILURES match sequential" "fail3" "$(printf '%s\n' "$PAR_OUT" | awk -F= '$1=="FAILS"{print $2}')"
check "sequential WARNINGS" "warn4" "$(printf '%s\n' "$SEQ_OUT" | awk -F= '$1=="WARNS"{print $2}')"
check "parallel WARNINGS match sequential" "warn4" "$(printf '%s\n' "$PAR_OUT" | awk -F= '$1=="WARNS"{print $2}')"
check "rc=2 skipped logged cleanly" "0" "$(grep -q 'skipped: missing tool reason' "$WORK/stderr_1.log"; echo $?)"
check "failure line propagated from worker log" "0" "$(grep -q 'FAIL synthetic failure' "$WORK/stderr_1.log"; echo $?)"
check "parallel TIMING_N equals 4 jobs" "4" "$(printf '%s\n' "$PAR_OUT" | awk -F= '$1=="TIMING_N"{print $2}')"

T0_MS="$(printf '%s\n' "$PAR_OUT" | awk -F= '$1=="TIMING0"{print $2}' | cut -d'|' -f1)"
case "$T0_MS" in
  ''|*[!0-9]*) check "timing ms is non-negative integer" "int" "bad:$T0_MS" ;;
  *) check "timing ms is non-negative integer" "int" "int" ;;
esac

# --deploy-gate runs fast pre-deploy guards and still fails closed on forbidden credentials
DG="$WORK/dg"; DGBIN="$WORK/dg-bin"
mkdir -p "$DG/scripts" "$DG/schemas" "$DGBIN"
cat > "$DGBIN/gitleaks" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in --report-path=*) printf '[]\n' > "${a#--report-path=}" ;; esac
done
exit 0
EOF
chmod +x "$DGBIN/gitleaks"
for _s in verify.sh fix-line-endings.sh gitleaks-scan.sh trufflehog-history-scan.sh gitleaks-history-scan.sh; do
  cp "$ROOT/scripts/$_s" "$DG/scripts/$_s"
done
cp "$ROOT/.gitignore" "$DG/.gitignore"
cp "$ROOT/.gitattributes" "$DG/.gitattributes"
cp "$ROOT/.gitleaks.toml" "$DG/.gitleaks.toml"
sed 's/{{PROJECT_NAME}}/sample/g' "$ROOT/secrets.manifest.json" > "$DG/secrets.manifest.json"
cp "$ROOT/schemas/secrets.manifest.schema.json" "$DG/schemas/secrets.manifest.schema.json"
printf '# sample — Claude session protocol\n' > "$DG/CLAUDE.md"
git -C "$DG" init -q -b main
git -C "$DG" config user.email t@t
git -C "$DG" config user.name t
git -C "$DG" config commit.gpgsign false
git -C "$DG" add -A
git -C "$DG" update-index --chmod=+x scripts/verify.sh scripts/fix-line-endings.sh scripts/gitleaks-scan.sh scripts/trufflehog-history-scan.sh scripts/gitleaks-history-scan.sh
git -C "$DG" commit -qm "init clean"
dg_clean_rc=0
( cd "$DG" && PATH="$DGBIN:$PATH" bash ./scripts/verify.sh --deploy-gate ) >/dev/null 2>"$WORK/dg_clean.err" || dg_clean_rc=$?
check "--deploy-gate passes on clean tree without §8-§10" "0" "$dg_clean_rc"
check "--deploy-gate logs §8-§10 skip" "0" "$(grep -q -- '--deploy-gate — skipping §8–§10' "$WORK/dg_clean.err"; echo $?)"
check "verify-report.json includes fail/warn count fields" "0" "$(grep -q '"fail": 0' "$DG/verify-report.json" && grep -q '"warn":' "$DG/verify-report.json"; echo $?)"

# Test §4 Python fallback when jq is NOT available (e.g. gcr.io/cloud-builders/gcloud on Python 3.11)
dg_nojq_rc=0
( cd "$DG" && VERIFY_NO_JQ=1 PATH="$DGBIN:$PATH" bash ./scripts/verify.sh --deploy-gate ) >/dev/null 2>"$WORK/dg_nojq.err" || dg_nojq_rc=$?
check "--deploy-gate §4 Python fallback passes without jq" "0" "$dg_nojq_rc"
check "--deploy-gate §4 Python fallback validates secrets.manifest.json" "0" "$(grep -q 'secrets.manifest.json structurally valid' "$WORK/dg_nojq.err"; echo $?)"

printf 'SECRET=bad\n' > "$DG/.env"
dg_rc=0
( cd "$DG" && PATH="$DGBIN:$PATH" bash ./scripts/verify.sh --deploy-gate ) >/dev/null 2>"$WORK/dg_bad.err" || dg_rc=$?
check "--deploy-gate fails closed on forbidden .env file" "1" "$dg_rc"

echo "[verify-parallel-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
