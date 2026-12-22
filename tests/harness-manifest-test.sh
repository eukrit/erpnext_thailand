#!/usr/bin/env bash
# ============================================================================
# harness-manifest-test.sh — Guard Phase 2 downstream manifest skip invariants
#
# Extracts the real `# >>> verify_manifest` block from scripts/verify.sh and
# verifies fail-closed behaviour:
#   1. Downstream repo with matching LF/CRLF digests skips unchanged suites
#   2. Editing any dependency script invalidates the skip for that suite
#   3. Customizing .gitleaks.toml invalidates gitleaks suite skip
#   4. Absence-guarded file (e.g. !.trufflehog-exclude.conf) invalidates skip when present
#   5. Uncommitted local edits to .template/harness-manifest.sha256 fail closed (no skips)
#   6. VERIFY_FULL_HARNESS=1 and IS_TEMPLATE=1 never skip
# ============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERIFY="$ROOT/scripts/verify.sh"
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[harness-manifest-test] no working python3/python -- skipping (will run in CI)" >&2; exit 2; }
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

sed -n '/^# >>> verify_manifest$/,/^# <<< verify_manifest$/p' "$VERIFY" > "$WORK/manifest_lib.sh"
if [ ! -s "$WORK/manifest_lib.sh" ]; then
  echo "  FAIL verify_manifest block not found in scripts/verify.sh" >&2
  exit 1
fi

REPO="$WORK/downstream"
mkdir -p "$REPO/scripts" "$REPO/tests" "$REPO/.template" "$REPO/src"
git -C "$REPO" init -q -b main
git -C "$REPO" config user.email t@t
git -C "$REPO" config user.name t
git -C "$REPO" config commit.gpgsign false
git -C "$REPO" remote add origin https://github.com/eukrit/sample-downstream.git

printf '#!/usr/bin/env bash\necho tool-v1\n' > "$REPO/scripts/tool.sh"
printf '#!/usr/bin/env bash\necho test-v1\n' > "$REPO/tests/tool-test.sh"
printf '[allowlist]\ndescription = "default"\n' > "$REPO/.gitleaks.toml"
printf '# cred_paths v1\n' > "$REPO/src/cred_paths.py"

"$PY" - "$REPO" <<'PY'
import hashlib, pathlib, sys
repo = pathlib.Path(sys.argv[1])
entries = []
for rel, disk in [
    ("scripts/tool.sh", "scripts/tool.sh"),
    ("tests/tool-test.sh", "tests/tool-test.sh"),
    (".gitleaks.toml", ".gitleaks.toml"),
    ("src/cred_paths.py.example", "src/cred_paths.py"),
]:
    h = hashlib.sha256((repo / disk).read_bytes().replace(b"\r", b"")).hexdigest()
    entries.append(f"{h}  {rel}")
(repo / ".template" / "harness-manifest.sha256").write_bytes(("\n".join(entries) + "\n").encode("utf-8"))
PY

git -C "$REPO" add -A
git -C "$REPO" commit -qm "initial downstream commit"

probe() {
  local extra_env="$1"; shift
  bash -c '
    set -euo pipefail
    REPO="$1"; LIB="$2"; EXTRA="$3"; shift 3
    cd "$REPO"
    VERIFY_FULL_HARNESS=0
    VERBOSE=0
    log() { :; }
    [ -n "$EXTRA" ] && eval "$EXTRA"
    source "$LIB"
    _init_harness_manifest
    if can_skip_suite "$@"; then echo "SKIP"; else echo "RUN"; fi
  ' _ "$REPO" "$WORK/manifest_lib.sh" "$extra_env" "$@"
}

check "matching downstream suite skips" "SKIP" \
  "$(probe "" tests/tool-test.sh scripts/tool.sh)"

# CRLF working-tree bytes on Windows still match LF digest
"$PY" -c '
import pathlib, sys
p = pathlib.Path(sys.argv[1]) / "scripts/tool.sh"
p.write_bytes(p.read_bytes().replace(b"\n", b"\r\n"))
' "$REPO"
check "CRLF working-tree normalization still matches manifest" "SKIP" \
  "$(probe "" tests/tool-test.sh scripts/tool.sh)"

check "cred_paths alias matches src/cred_paths.py against .example digest" "SKIP" \
  "$(probe "" tests/tool-test.sh cred_paths)"

check "VERIFY_FULL_HARNESS=1 forces suite to run" "RUN" \
  "$(probe "VERIFY_FULL_HARNESS=1" tests/tool-test.sh scripts/tool.sh)"

# Template detection via apply-to-existing.sh presence forces full run
touch "$REPO/scripts/apply-to-existing.sh"
check "template repo (apply-to-existing.sh present) never skips" "RUN" \
  "$(probe "" tests/tool-test.sh scripts/tool.sh)"
rm -f "$REPO/scripts/apply-to-existing.sh"

# Absence guard (!path)
check "absence guard skips when custom file absent" "SKIP" \
  "$(probe "" tests/tool-test.sh !.trufflehog-exclude.conf)"
touch "$REPO/.trufflehog-exclude.conf"
check "absence guard runs when custom file present" "RUN" \
  "$(probe "" tests/tool-test.sh !.trufflehog-exclude.conf)"
rm -f "$REPO/.trufflehog-exclude.conf"

# Customizing .gitleaks.toml invalidates skip
printf '# custom rule\n' >> "$REPO/.gitleaks.toml"
check "customized .gitleaks.toml forces gitleaks suite to run" "RUN" \
  "$(probe "" tests/tool-test.sh .gitleaks.toml)"
check "unrelated suite still skips when .gitleaks.toml is customized" "SKIP" \
  "$(probe "" tests/tool-test.sh scripts/tool.sh)"
git -C "$REPO" checkout -- .gitleaks.toml

# Editing dependency script invalidates skip
printf 'echo modified\n' >> "$REPO/scripts/tool.sh"
check "modified dependency script forces suite to run" "RUN" \
  "$(probe "" tests/tool-test.sh scripts/tool.sh)"
git -C "$REPO" checkout -- scripts/tool.sh

# Local uncommitted tampering with manifest fails closed
printf '# local tamper\n' >> "$REPO/.template/harness-manifest.sha256"
check "uncommitted manifest edit fails closed and runs all suites" "RUN" \
  "$(probe "" tests/tool-test.sh scripts/tool.sh)"

echo "[harness-manifest-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
