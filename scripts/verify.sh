#!/usr/bin/env bash
# ============================================================================
# verify.sh — pre-push / CI verification suite (v2)
# ============================================================================
# Differences from v1's verify.sh:
#   - No `credentials/` checks (the folder is forbidden, not expected)
#   - Adds trufflehog-history-scan (history, not just working tree)
#   - Validates secrets.manifest.json against its schema
#   - Validates the v2 file inventory (calls tests/verify-self-check.sh)
#
# Exit:
#   0  — clean
#   1  — failures
#   2  — missing dependency
# ============================================================================
set -euo pipefail

CI_MODE=0
DEPLOY_GATE=0
SECRETS_ONLY=0
VERBOSE=0
VERIFY_PARALLEL="${VERIFY_PARALLEL:-0}"
VERIFY_JOBS="${VERIFY_JOBS:-4}"
VERIFY_TIMING="${VERIFY_TIMING:-0}"
VERIFY_FULL_HARNESS="${VERIFY_FULL_HARNESS:-0}"
case "$VERIFY_JOBS" in
  ''|*[!0-9]*|0) VERIFY_JOBS=4 ;;
esac
if [ "$VERIFY_JOBS" -gt 16 ]; then VERIFY_JOBS=16; fi
REPORT_JSON=verify-report.json
REPORT_TXT=verify-report.txt
FAILURES=()
TIMINGS=()
_TIMING_CUR_LABEL=""
_TIMING_CUR_START=0
_TIMING_IN_FLUSH=0
# Advisory findings. A WARN never affects the exit code — see the report block
# at the bottom, and the note on warn() below.
WARNINGS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --ci-mode) CI_MODE=1; shift ;;
    --deploy-gate) DEPLOY_GATE=1; CI_MODE=1; shift ;;
    --secrets-only) SECRETS_ONLY=1; shift ;;
    --verbose) VERBOSE=1; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

# A test that guards a fix with a platform shim FAILS, rather than skips, when
# the shim cannot run in CI (generate-{hub,architecture}-page-test.sh). GitHub
# Actions sets CI; Cloud Build runs `verify.sh --ci-mode` and sets nothing, so
# say it explicitly, under a name no other tool reads.
if [ "$CI_MODE" = "1" ]; then export VERIFY_CI_MODE=1; fi

# >>> verify_timing
_now_ms() {
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local t="$EPOCHREALTIME"
    local s="${t%%.*}"
    local f="${t#*.}000"
    printf '%s%s\n' "$s" "${f:0:3}"
  else
    printf '%s000\n' "$(date +%s)"
  fi
}

_timing_mark() {
  [ "$VERIFY_TIMING" = "1" ] && [ "$_TIMING_IN_FLUSH" = "0" ] || return 0
  local now; now="$(_now_ms)"
  if [ -n "$_TIMING_CUR_LABEL" ]; then
    TIMINGS+=("$((now - _TIMING_CUR_START))|$_TIMING_CUR_LABEL")
  fi
  _TIMING_CUR_LABEL="$1"
  _TIMING_CUR_START="$now"
}
# <<< verify_timing

log() {
  echo "[verify] $*" >&2
  case "$1" in
    "  "*|"DONE"*|"[timing]"*) ;;
    *) _timing_mark "$1" ;;
  esac
}
ok()   { log "  OK  $1"; }
fail() { log "  FAIL $1"; FAILURES+=("$1"); }
# warn() exists so an advisory check has somewhere to go that is NOT fail().
# Before it, the one warn-only section (10) had to emit `log "  WARN ..."` by
# hand, which reads identically to a real finding in the log and is invisible in
# both report files — so the next person to touch it could reasonably "fix" it
# into fail() and silently turn a warning into a gate. A warning that gets
# bypassed is worse than no warning, so the tier is explicit.
warn() { log "  WARN $1"; WARNINGS+=("$1"); }

# ---- 0. shell-script exec-bit guard ----------------------------------------
# Every tracked *.sh under scripts/ and tests/ MUST be committed with git mode
# 100755. A Windows/OneDrive checkout has core.fileMode=off, so a fresh `git add`
# records new scripts as 100644 (non-executable). actions/checkout then restores
# that mode and verify.yml dies with "./scripts/verify.sh: Permission denied"
# (exit 126) — cryptic, and it hits the whole repo at once. Catch it here, early,
# with an actionable message instead.
log "shell-script exec bits (git mode 100755)"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  nonexec=$(git ls-files -s -- 'scripts/*.sh' 'tests/*.sh' \
    | awk '$1!="100755"{printf "    %s  %s\n", $1, $4}')
  if [ -n "$nonexec" ]; then
    fail "shell scripts missing the executable bit (git mode != 100755):"
    echo "$nonexec" >&2
  log "  fix: ./scripts/fix-exec-bits.sh   (safe: mode-only via git update-index --chmod, guarded against stale checkouts)"
  else
    ok "all tracked scripts/*.sh and tests/*.sh are 100755"
  fi
else
  log "  (not a git work tree — skipping exec-bit check)"
fi

# ---- 0a. CRLF-in-the-committed-blob guard ----------------------------------
# Sibling of §0: both catch something git RECORDED that breaks the file on Linux,
# and both are invisible on a Windows checkout until CI runs it. §0 is the mode
# bit; this is the bytes. `scripts/apply-branch-protection.sh` shipped for months
# with a `#!/bin/bash\r\n` shebang — `bad interpreter: /bin/bash^M`, dead on
# arrival in CI — and nothing here noticed.
#
# scripts/fix-line-endings.sh already existed for line endings and could not have
# caught it: it reads the working tree and skips paths with uncommitted changes,
# and a CRLF blob's own phantom diff (checkout writes CRLF, status normalizes it
# back to LF, so the file always looks modified) IS an uncommitted change. It
# skipped that file on every run. Hence a separate, index-only mode.
#
# Deliberately NOT gating on working-tree CRLF: the Desktop harness materializes
# CLAUDE.md and .claude/** as CRLF in every session worktree, so that would fail
# verify for everyone, always. Only the committed blob is a defect.
log "committed-blob line endings (no CR in any blob)"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1 && [ -x ./scripts/fix-line-endings.sh ]; then
  if ./scripts/fix-line-endings.sh --check-index >/dev/null 2>&1; then
    ok "no CR in any committed blob"
  else
    fail "CR in a committed blob — breaks the file on Linux (fix: git add --renormalize .)"
    ./scripts/fix-line-endings.sh --check-index 2>&1 >/dev/null | sed 's/^/  /' >&2 || true
  fi
else
  log "  (not a git work tree, or fix-line-endings.sh absent — skipping)"
fi

# ---- 1. credential-file forbid check ---------------------------------------
# ./.claude/worktrees is pruned along with ./.git. A primary checkout hosts the
# Desktop app's session worktrees there -- each a full checkout of the repo --
# so walking them scanned other sessions' files and reported them as this tree's,
# at the cost of a full tree walk per worktree. Measured 2026-10-06:
# leka-projects' primary checkout, 54 worktrees, 1m27s for this one `find`;
# go-access-gateway's, 5 worktrees, 1,592 ms -> 105 ms with the prune. Each
# worktree runs its own verify, so nothing goes unchecked.
#
# One carve-out, and only one: a file named `design-tokens.json` or
# `*-design-tokens.json` is a design-token palette (colour, type, spacing), not
# an OAuth token store. `*-tokens.json` matched it, so Trak sites shipping
# docs/brand/design-tokens.json (trakaqua-website#40, trakcourt-website#51,
# tensile-technic-website#130, 2026-11-25) and eukrit/vendors shipping
# shangdong-catalog/research/leka-design-tokens.json (2026-12-17) failed verify
# on their own brand palettes. The carve-out is by basename AND content: any
# matching file holding a credential key below is still reported. `*_tokens.json`,
# `token_*.json` and every other `*-tokens.json` are unchanged. The function sits
# between the markers so tests/credential-files-test.sh runs exactly this code.
# >>> find_credential_files
find_credential_files() {
  local f
  find . \( -path ./.git -o -path ./.claude/worktrees \) -prune -o -type f \( \
      -name 'ai-agents-go-*.json' -o -name 'ai-agents-eukrit-*.json' \
      -o -name 'client_secret_*.json' -o -name '*_tokens.json' \
      -o -name '*-tokens.json' -o -name 'token_*.json' \
      -o -name 'adc*.json' -o -name '*-adc.json' \
      -o -name 'application_default_credentials.json' -o -name '*-key.json' \
      -o -name '.env' -o -name '.env.local' \
    \) -print 2>/dev/null | while IFS= read -r f; do
    case "${f##*/}" in
      design-tokens.json|*-design-tokens.json)
        if ! grep -qiE '"(access_token|refresh_token|id_token|token|client_secret|private_key|private_key_id|api_key|apikey)"[[:space:]]*:' "$f" 2>/dev/null; then
          continue
        fi
        ;;
    esac
    printf '%s\n' "$f"
  done
}
# <<< find_credential_files
log "checking for forbidden credential files in working tree"
forbidden=$(find_credential_files || true)
if [ -n "$forbidden" ]; then
  fail "credential files present:"
  echo "$forbidden" >&2
else
  ok "no forbidden credential files"
fi
if [ -d credentials ]; then
  fail "credentials/ directory exists (v1 antipattern)"
fi

# ---- 2. gitleaks working-tree scan -----------------------------------------
log "gitleaks working-tree scan"
GL_REPORT="$(mktemp "${TMPDIR:-/tmp}/gitleaks-report.XXXXXX")"
if ./scripts/gitleaks-scan.sh --auto-range --report "$GL_REPORT"; then
  rm -f "$GL_REPORT"
  ok "gitleaks clean"
else
  rc=$?
  if [ "$rc" = "2" ]; then
    # missing tool — warn only on local dev (CI installs gitleaks), don't fail
    rm -f "$GL_REPORT"
    log "  gitleaks not installed — skipping (will run in CI)"
  else
    # Surface redacted finding details so the failure is actionable
    if [ -f "$GL_REPORT" ]; then
      log "  finding(s):"
      GL_NATIVE="$GL_REPORT"
      command -v cygpath >/dev/null 2>&1 && GL_NATIVE="$(cygpath -m "$GL_REPORT")"
      _gl_py=""
      for _py_c in python3 python py; do
        if "$_py_c" -c 'import json' >/dev/null 2>&1; then _gl_py="$(command -v "$_py_c")"; break; fi
      done
      if [ -n "$_gl_py" ]; then
        "$_gl_py" - "$GL_NATIVE" <<'PY' 2>/dev/null || head -100 "$GL_REPORT"
import json, sys
with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
    data = json.load(f)
for x in data:
    print(f"    rule={x.get('RuleID','?')} file={x.get('File','?')} line={x.get('StartLine','?')} match={(x.get('Match','') or '')[:90]}")
PY
      else
        head -100 "$GL_REPORT"
      fi
    fi
    fail "gitleaks findings (rc=$rc)"
  fi
fi

# ---- 3. trufflehog history scan (last 100 commits) -------------------------
log "trufflehog history scan (last 100 commits)"
# Private report path, not a fixed /tmp name: /tmp is shared by every
# concurrent Git Bash session on Windows and one session's run can overwrite
# another's report before it is read back below.
TH_REPORT="$(mktemp "${TMPDIR:-/tmp}/trufflehog-report.XXXXXX")"
# Redacted findings printer for when python3 is absent, fails, or is the
# Windows Store stub that exits without printing. Bash only, and it reads the
# same three fields as the python printer below: DetectorName and the Git
# commit and file. Each match stops at its field's closing quote, so none can
# run on into Raw, RawV2, Redacted or ExtraData.
th_redacted_findings() {
  local line det commit file git seen=$'\n'
  local re_det='"DetectorName":"([^"]*)"' re_git='"Git":[{]([^}]*)[}]'
  local re_commit='"commit":"([^"]*)"' re_file='"file":"([^"]*)"'
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    det='?'; commit='?'; file='?'
    if [[ $line =~ $re_det ]]; then det="${BASH_REMATCH[1]}"; fi
    if [[ $line =~ $re_git ]]; then
      git="${BASH_REMATCH[1]}"
      if [[ $git =~ $re_commit ]]; then commit="${BASH_REMATCH[1]:0:7}"; fi
      if [[ $git =~ $re_file ]]; then file="${BASH_REMATCH[1]}"; fi
    fi
    case "$seen" in *$'\n'"$det $file"$'\n'*) continue ;; esac
    seen="$seen$det $file"$'\n'
    printf '    detector=%s commit=%s file=%s\n' "$det" "$commit" "$file"
  done < "$1"
}
if ./scripts/trufflehog-history-scan.sh --auto-range --report "$TH_REPORT"; then
  ok "trufflehog history clean"
  # Nothing survived, so nothing is left to open: remove the pair rather than
  # leave one per run in $TMPDIR. (Any EXCLUDED findings were printed above.)
  # The stderr log stays only when the scan could not corroborate its exit 0,
  # because that warning prints the log's path for the user to read; findings
  # and rc=3 keep both files for the same reason. Inline, not an EXIT trap,
  # because only this branch knows which case it is in.
  rm -f "$TH_REPORT"
  if grep -qi 'finished scanning' "$TH_REPORT.stderr" 2>/dev/null; then
    rm -f "$TH_REPORT.stderr"
  fi
else
  rc=$?
  if [ "$rc" = "2" ]; then
    log "  trufflehog not installed — skipping (will run in CI)"
    rm -f "$TH_REPORT"   # still mktemp's empty file: the scan never started
  elif [ "$rc" = "3" ]; then
    # The scanner itself failed -- no history was scanned. Distinct from rc=1
    # (real findings) and from rc=2 (no scanner at all, the deliberate local-dev
    # skip). trufflehog-history-scan.sh has already printed the captured stderr
    # tail, so don't try to parse a report that was never written.
    fail "trufflehog history scan FAILED to run (rc=3) -- history was NOT scanned"
  else
    # Surface redacted finding details so the failure is actionable -- and
    # never the report itself, not even as a fallback. Every line of it holds
    # the verified secret in Raw/RawV2, and this output reaches terminals, CI
    # logs and session transcripts (Rule 12a). A failing python3 used to fall
    # through to `head -10` of the report. On Windows that was every
    # findings run while the path was hard-coded inside `python3 -c`, because
    # native Python resolved '/tmp/...' to C:\tmp\... and could not open it.
    if [ -f "$TH_REPORT" ]; then
      log "  finding(s):"
      _th_py=""
      for _py_c in python3 python py; do
        if "$_py_c" -c 'import json' >/dev/null 2>&1; then _th_py="$(command -v "$_py_c")"; break; fi
      done
      th_found=""
      if [ -n "$_th_py" ]; then
        th_found="$("$_th_py" -c "
import json, sys
seen = set()
for line in open(sys.argv[1]):
    try:
        d = json.loads(line)
        det = d.get('DetectorName','?')
        git = d.get('SourceMetadata',{}).get('Data',{}).get('Git',{})
        commit = git.get('commit','?')[:7]
        path = git.get('file','?')
        key = (det, path)
        if key in seen: continue
        seen.add(key)
        print(f'    detector={det} commit={commit} file={path}')
    except: pass
" "$TH_REPORT" 2>/dev/null)" || th_found=""
      fi
      if [ -z "$th_found" ]; then th_found="$(th_redacted_findings "$TH_REPORT")" || true; fi
      if [ -n "$th_found" ]; then printf '%s\n' "$th_found"; fi
      log "  $TH_REPORT holds the raw secret -- open it, never paste it"
    fi
    fail "trufflehog history findings (rc=$rc)"
  fi
fi

# ---- 3a. gitleaks history scan (every commit reachable from HEAD) ----------
# §2 reads the working tree and §3 reports only secrets trufflehog can verify
# live, in the last 100 commits. A key committed and deleted again -- in this PR
# or 500 commits ago -- passes both. Measured 2026-10-24 (v6.18.0): 47 findings
# in 9 of 125 repos exist only in history, most 200-650 commits back. Known,
# already-rotated findings are pinned per commit in .gitleaksignore; see the
# header of scripts/gitleaks-history-scan.sh. Exit 3 (shallow clone, bad range,
# gitleaks failed) is a FAIL: the history was not scanned.
#
# SCOPE (v7.7.0, v7.8.2). In GitHub Actions on a pull_request, --auto-range
# scans only the PR's commits (merge base..HEAD); nightly-secrets-scan.yml scans
# the full history every night. Cloud Build's --ci-mode and any other CI run
# scan the full history. A LOCAL run (and the pre-push hook's --secrets-only)
# scans only the commits since origin/<default> -- every commit this checkout
# can have added -- and takes a machine-wide lock so parallel sessions queue
# instead of each running `git log -p` over the whole history (NUC11,
# 2026-12-09: eight at once, ~17 GB, 100% CPU). GITLEAKS_HISTORY_FULL=1 forces
# the full scan locally. Why v7.7.0: the full scan was 13 of the 31 minutes of
# a leka-projects verify run (eukrit/cloud-computing#107).
log "gitleaks history scan (PR / local: commits since the default branch; other CI: every commit)"
if [ ! -f ./scripts/gitleaks-history-scan.sh ]; then
  fail "scripts/gitleaks-history-scan.sh missing -- history was NOT scanned"
else
  rc=0
  bash ./scripts/gitleaks-history-scan.sh --auto-range || rc=$?
  case "$rc" in
    0) ok "gitleaks history clean" ;;
    2) log "  gitleaks not installed — skipping (will run in CI)" ;;
    3) fail "gitleaks history scan FAILED to run (rc=3) -- history was NOT scanned" ;;
    *) fail "gitleaks history findings (rc=$rc) -- rotate, then pin in .gitleaksignore" ;;
  esac
fi

[ "$SECRETS_ONLY" = "1" ] && {
  log "--secrets-only — skipping rest"
  _timing_mark ""
  [ ${#FAILURES[@]} -eq 0 ] && exit 0 || exit 1
}

# ---- 4. secrets.manifest.json schema check ---------------------------------
log "validate secrets.manifest.json"
if [ -f secrets.manifest.json ] && [ -f schemas/secrets.manifest.schema.json ]; then
  if [ "${VERIFY_NO_JQ:-0}" != "1" ] && command -v jq >/dev/null 2>&1; then
    # Basic structural check — full schema validation needs ajv-cli; we accept jq for now.
    project=$(jq -r '.project // empty' secrets.manifest.json)
    gcp=$(jq -r '.gcp_project // empty' secrets.manifest.json)
    sa=$(jq -r '.service_account.name // empty' secrets.manifest.json)
    if [ -z "$project" ] || [ -z "$gcp" ] || [ -z "$sa" ]; then
      fail "secrets.manifest.json missing required fields"
    else
      ok "secrets.manifest.json structurally valid (project=$project, gcp=$gcp)"
    fi
  else
    _sm_py=""
    for _py_c in python3 python py "$(gcloud info --format='value(basic.python_location)' 2>/dev/null || true)"; do
      if [ -n "$_py_c" ] && "$_py_c" -c 'import json' >/dev/null 2>&1; then
        _sm_py="$_py_c"
        break
      fi
    done
    if [ -n "$_sm_py" ]; then
      sm_vals="$("$_sm_py" -c '
import json
d = json.load(open("secrets.manifest.json", encoding="utf-8"))
sa = (d.get("service_account") or {}).get("name", "")
print("%s|%s|%s" % (d.get("project", ""), d.get("gcp_project", ""), sa))
' 2>/dev/null | tr -d '\r' || echo '||')"
      project="${sm_vals%%|*}"; rest="${sm_vals#*|}"
      gcp="${rest%%|*}"; sa="${rest#*|}"
      if [ -z "$project" ] || [ -z "$gcp" ] || [ -z "$sa" ]; then
        fail "secrets.manifest.json missing required fields"
      else
        ok "secrets.manifest.json structurally valid (project=$project, gcp=$gcp)"
      fi
    else
      log "  jq not installed — skipping (will run in CI)"
    fi
  fi
else
  log "  (no secrets.manifest.json or schema — skipping)"
fi

# ---- 5. hub freshness (Rule 13f) -------------------------------------------
if [ "$DEPLOY_GATE" != "1" ]; then
log "hub freshness"
if [ -x ./scripts/generate-hub-page.sh ] && [ -f docs/hub.html ]; then
  # Hash hub content excluding the two git/time-derived cosmetic fields, so the
  # freshness check compares STRUCTURE (which files, titles, paths, sections) and
  # not volatile dates. Rule 13f. Excluded:
  #   1. The "Generated <date>" meta line — changes when verify runs on a later
  #      day than the hub was committed (e.g. re-running an old PR).
  #   2. The per-file "Updated" <td> cells. These USED to come straight from
  #      `git log -1 --format=%cs`, the last commit that touched each listed
  #      file. The hub is generated BEFORE the commit that bumps that date, so
  #      the committed hub baked in the prior date; CI (and any later regen)
  #      re-derived the newer post-commit date and the hashes diverged. That
  #      false-failed every PR touching a hub-listed file (CHANGELOG.md,
  #      build-summary.html, ...) and was platform-independent — it just
  #      surfaced first in CI, which always runs post-commit.
  #      generate-hub-page.sh now derives those dates from each file's own
  #      content (see mtime_of), so they are commit-invariant at the source for
  #      any file that states a date. This normalization stays as an
  #      independent backstop for the ones that state none (SECURITY.md,
  #      COLLABORATORS.md, hand-written HTML) and still fall back to %cs.
  #      `<td>YYYY-MM-DD</td>` -> `<td></td>` keeps the hash insensitive to
  #      commit timing while structural changes (added/removed/renamed files,
  #      changed titles) still register. See CHANGELOG.md v5.3.24.
  _hub_hash() {
    grep -v 'class="meta">Generated ' "$1" \
      | sed -E 's#<td>[0-9]{4}-[0-9]{2}-[0-9]{2}</td>#<td></td>#g' \
      | sha256sum | awk '{print $1}'
  }
  before=$(_hub_hash docs/hub.html)
  live_before=0; [ -f docs/hub.live.html ] && live_before=1
  # Back up (don't `git checkout --`) before regenerating: git checkout would
  # discard any uncommitted edit to docs/hub.html (or docs/hub.live.html) that
  # hasn't been committed yet — the same data-loss pattern already fixed in 5b
  # for the plugin mirror (v5.1.1, PR #10). A plain file copy restores exactly
  # what was on disk regardless of its git state (staged, unstaged, or absent).
  tmp_hub_bak=$(mktemp)
  cp docs/hub.html "$tmp_hub_bak"
  tmp_live_bak=""
  if [ -f docs/hub.live.html ]; then
    tmp_live_bak=$(mktemp)
    cp docs/hub.live.html "$tmp_live_bak"
  fi
  ./scripts/generate-hub-page.sh >/dev/null 2>&1 || true
  after=$(_hub_hash docs/hub.html)
  live_after=0; [ -f docs/hub.live.html ] && live_after=1
  # Git Bash only (v7.8.9): two defects a Windows regeneration repeats, so the
  # hash above agrees with itself and only Linux CI disagrees, as "hub stale":
  # a title MSYS rewrote to the Git root, and an excluded page listed because
  # the patterns kept a CR. The template's generator has neither; a repo's own
  # generator (own-generators.conf) may. See scripts/check-hub-windows.sh.
  if [ -x ./scripts/check-hub-windows.sh ]; then
    _hw_err=$(mktemp)
    if ! ./scripts/check-hub-windows.sh 2>"$_hw_err"; then
      while IFS= read -r _hw; do fail "$_hw (CI will report this hub stale)"; done < "$_hw_err"
    fi
    rm -f "$_hw_err"
  fi
  cp "$tmp_hub_bak" docs/hub.html
  rm -f "$tmp_hub_bak"
  if [ -n "$tmp_live_bak" ]; then
    cp "$tmp_live_bak" docs/hub.live.html
    rm -f "$tmp_live_bak"
  elif [ "$live_after" = "1" ]; then
    # Generated for the first time by OUR regeneration — remove it again so
    # verify leaves the tree exactly as it found it (the failure below is the
    # report; mutating the tree is the shipper's job, not the checker's).
    rm -f docs/hub.live.html
  fi
  if [ "$before" = "$after" ]; then
    ok "docs/hub.html is fresh"
  else
    fail "docs/hub.html was stale (regenerated — commit the diff)"
  fi
  # End-to-end live-hub assertion. The config-vs-generator key mismatch that
  # motivated check-hub-config.sh was invisible precisely because nothing ever
  # compared what the config ASKED for against what the generator PRODUCED —
  # both sides reported success. This closes that loop from the output side, so
  # it holds no matter how the config or the reader is respelled later.
  if [ "$live_before" = "0" ] && [ "$live_after" = "1" ]; then
    fail "config enables the live hub but docs/hub.live.html is not committed — run ./scripts/generate-hub-page.sh and commit it"
  fi
else
  log "  (no hub.html or generator yet — skipping; will warn after first build)"
fi

# ---- 5a. hub.config.json says only what the generator reads (Rule 13) -------
log "hub.config.json keys are ones generate-hub-page.sh reads"
if [ -x ./scripts/check-hub-config.sh ]; then
  if ./scripts/check-hub-config.sh; then
    ok "hub config keys understood by the generator"
  else
    fail "hub.config.json declares settings the generator ignores (see above)"
  fi
else
  log "  (no check-hub-config.sh — skipping)"
fi
fi # end DEPLOY_GATE != 1 (§5/§5a)

# ---- 5a2. no direct Slack API (slack-gateway is the front door) -------------
# Owner decision 2026-11-21: every repo goes through slack-gateway and never
# calls Slack itself. REPORT-ONLY (exit 3 -> WARN) until the repo commits
# .github/slack-guard-enforce.opt-in; new scaffolds ship it, upgrades never land
# it. Exceptions: .github/slack-direct-allowlist.txt (see the script header).
# Run with bash, never gated on [ -x ] (a 100644 copy would skip silently).
log "no direct Slack API use (slack-gateway only)"
if [ -f ./scripts/check-no-direct-slack.sh ]; then
  slack_rc=0
  slack_out="$(bash ./scripts/check-no-direct-slack.sh 2>&1)" || slack_rc=$?
  echo "$slack_out" | sed 's/^/  /' >&2
  case "$slack_rc" in
    0) ok "no direct Slack API use" ;;
    3) warn "direct Slack API use found (report-only; enforce with: touch .github/slack-guard-enforce.opt-in)" ;;
    *) fail "direct Slack API use, or a bad .github/slack-direct-allowlist.txt entry (see above)" ;;
  esac
else
  log "  (no check-no-direct-slack.sh -- skipping)"
fi

# ---- 5a3. no direct Gmail (the data-communications Gmail Router is the gateway) --
# Owner decision 2026-12-14 (Rule 15): repos send through the router's /send_email
# and never load the DWD key or call the Gmail API / SMTP. Report-only
# unless .github/gmail-guard-enforce.opt-in exists; the template ships no marker.
# Exceptions: .github/gmail-direct-allowlist.txt (see the script header).
log "no direct Gmail use (Gmail Router only)"
if [ -f ./scripts/check-no-direct-gmail.sh ]; then
  gmail_rc=0
  gmail_out="$(bash ./scripts/check-no-direct-gmail.sh 2>&1)" || gmail_rc=$?
  echo "$gmail_out" | sed 's/^/  /' >&2
  case "$gmail_rc" in
    0) ok "no direct Gmail use" ;;
    3) warn "direct Gmail use found (report-only; enforce with: touch .github/gmail-guard-enforce.opt-in)" ;;
    *) fail "direct Gmail use, or a bad .github/gmail-direct-allowlist.txt entry (see above)" ;;
  esac
else
  log "  (no check-no-direct-gmail.sh -- skipping)"
fi

# ---- 5b. plugin mirror freshness -------------------------------------------
if [ "$DEPLOY_GATE" != "1" ]; then
# plugins/goco-harness/{commands,agents,skills} is a build artifact of
# .claude/{commands,agents,skills}. Only the template repo carries it; scaffolded
# projects don't (guard skips them). Build into a TEMP dir and diff — never
# build in place or `git checkout` the mirror: plugins/goco-harness/ also holds
# hand-edited files (.claude-plugin/plugin.json) whose uncommitted changes a
# blanket revert destroys (it did, during the v5.1.0 release). In CI the working
# tree IS the committed state, so a stale committed mirror still fails.
log "plugin mirror in sync (plugins/goco-harness == .claude)"
if [ -x ./scripts/build-plugin.sh ] && [ -d plugins/goco-harness ]; then
  tmp_mirror=$(mktemp -d)
  ./scripts/build-plugin.sh "$tmp_mirror" >/dev/null 2>&1 || true
  mirror_drift=""
  eol_drift=""
  for d in commands agents skills; do
    { [ -d "$tmp_mirror/$d" ] || [ -d "plugins/goco-harness/$d" ]; } || continue
    diff -rq "$tmp_mirror/$d" "plugins/goco-harness/$d" >/dev/null 2>&1 && continue
    # Bytes differ. Re-compare ignoring trailing CR to separate CONTENT drift (a
    # real stale mirror — rebuild and commit) from LINE-ENDING drift (the Desktop
    # harness wrote .claude/** as CRLF — the committed blobs are LF either way, and
    # `git status` is clean, so there is nothing to commit; scripts/fix-line-endings.sh
    # repairs the tree). Telling a session the mirror is "stale" when
    # only the line endings differ pushes it to run build-plugin.sh in place and
    # commit the result, which is exactly how CRLF gets into the published mirror.
    #
    # Deliberately NOT `diff -rq --strip-trailing-cr`: with --brief, some diffutils
    # versions short-circuit on differing file size before comparing content, and a
    # CRLF file is always larger than its LF twin — so -q can report "differ" while
    # ignoring the flag entirely. Dropping -q forces the full content comparison.
    if diff -r --strip-trailing-cr "$tmp_mirror/$d" "plugins/goco-harness/$d" >/dev/null 2>&1; then
      eol_drift="$eol_drift $d"
    else
      mirror_drift="$mirror_drift $d"
    fi
  done
  rm -rf "$tmp_mirror"
  if [ -n "$mirror_drift" ]; then
    fail "plugins/goco-harness has CONTENT drift (in:$mirror_drift) — run ./scripts/build-plugin.sh and commit the diff (it writes LF, so this is safe from any checkout)"
  else
    ok "plugin mirror in sync"
    if [ -n "$eol_drift" ]; then
      log "  note: line-ending-only difference in:$eol_drift — a CRLF working-tree artifact, not drift (fix: ./scripts/fix-line-endings.sh)."
      log "        The committed blobs are LF and git status is clean; nothing to commit."
    fi
  fi
  # plugin.json and marketplace.json version fields must agree (both are
  # hand-bumped; v5.1.0 shipped with them at risk of diverging silently).
  if [ -f plugins/goco-harness/.claude-plugin/plugin.json ] \
     && [ -f .claude-plugin/marketplace.json ]; then
    if command -v jq >/dev/null 2>&1; then
      plugin_ver=$(jq -r '.version // empty' plugins/goco-harness/.claude-plugin/plugin.json)
      market_ver=$(jq -r '.plugins[] | select(.name == "goco-harness") | .version // empty' .claude-plugin/marketplace.json)
      if [ -n "$plugin_ver" ] && [ "$plugin_ver" = "$market_ver" ]; then
        ok "plugin version fields agree ($plugin_ver)"
      else
        fail "plugin version mismatch: plugin.json=${plugin_ver:-?} marketplace.json=${market_ver:-?} — align both files"
      fi
    else
      log "  jq not installed — skipping version-field check (will run in CI)"
    fi
  fi
else
  log "  (no plugin mirror here — skipping)"
fi

# ---- 5b2. template SOP_VERSION tracks the release (template repo only) -----
# apply-to-existing.sh copies SOP_VERSION into every repo it upgrades, and
# Session Bootstrap (go-access-gateway) compares a repo's SOP_VERSION with the
# template's to tell a session the repo is behind (Rule 23). Until v6.13.0 the
# template never bumped it -- 2026.09.04-template-v6.0.0 from v6.0.0 through
# v6.12.0 -- so every upgraded repo looked current forever. Only the template's
# own checkout can be checked: elsewhere SOP_VERSION and BUILD_LOG are unrelated.
case "$(git remote get-url origin 2>/dev/null)" in
  *claude-template-v6|*claude-template-v6.git|*/repo-template|*/repo-template.git)
    log "SOP_VERSION matches the template release"
    sop_v="$(grep -m1 -oE 'template-v[0-9]+\.[0-9]+\.[0-9]+' SOP_VERSION 2>/dev/null | sed 's/^template-v//')"
    rel_v="$(grep -m1 -oE '^## v[0-9]+\.[0-9]+\.[0-9]+' BUILD_LOG.md 2>/dev/null | sed 's/^## v//')"
    if [ -n "$sop_v" ] && [ "$sop_v" = "$rel_v" ]; then
      ok "SOP_VERSION is v$rel_v, the latest BUILD_LOG release"
    else
      fail "SOP_VERSION says v${sop_v:-?} but BUILD_LOG's latest release is v${rel_v:-?} -- set it to <date>-template-v${rel_v:-X.Y.Z}"
    fi
    ;;
esac

# ---- 5c. changelog version collision (Rule 2) ------------------------------
# The release version is picked at authoring time but only becomes real at merge
# time, and nothing else notices the gap: a PR's CI stays green because its
# branch predates the competing merge, and GitHub reports MERGEABLE until the
# changelog conflict appears on rebase. This is the pre-push gate — verify.sh
# runs from auto-commit-and-merge.sh before every push and from release-shipper
# before every ship, so the collision surfaces while renumbering is still one
# command instead of a rebase. Skips itself when origin is unreachable; see the
# script header for why peer branches (not just the default branch) are scanned.
#
# It now also self-checks the log AS COMMITTED — the same number appearing twice
# anywhere in the file. That half needs no network and honours none of the skips
# above, because it answers a different question: not "is the version I am about
# to add taken", but "does this file already contradict itself". A sweep found
# 22 of 78 workspace projects where it did, every one of them reported clean.
log "changelog version free on origin, and unique within the log"
if [ -x ./scripts/changelog-version.sh ]; then
  # --check has TWO distinct failures and they need two distinct remedies. Reporting
  # both as "already claimed" sends the reader looking for a competing branch that
  # does not exist, while the real cause — a stale build summary — sits one line
  # above in the output where CI scrolls past it.
  # `|| cv_rc=$?` is not decoration: this script runs under `set -e`, so a bare call
  # that returns non-zero kills it on the spot. Written that way, verify.sh exited 3
  # with no FAIL line and no DONE line — indistinguishable from a crash. The `if`
  # form this replaced was exempt from `set -e`; a plain command is not.
  cv_rc=0
  ./scripts/changelog-version.sh --check || cv_rc=$?
  case "$cv_rc" in
    0) ok "top changelog version is free" ;;
    3) fail "build summary is stale (version is fine) — ./scripts/generate-build-summary.sh" ;;
    1) fail "changelog version already claimed — ./scripts/changelog-version.sh --fix" ;;
    *) fail "changelog-version.sh --check failed with code $cv_rc (see above)" ;;
  esac
else
  log "  (no changelog-version.sh — skipping)"
fi
fi # end DEPLOY_GATE != 1 (§5b/§5b2/§5c)

# ---- 6. .env / .gitignore consistency --------------------------------------
log ".gitignore enforces credential blocklist"
if [ -f .gitignore ]; then
  for pat in '.env' 'credentials/' 'ai-agents-go-*.json' '*_tokens.json' 'client_secret_*.json'; do
    grep -qF "$pat" .gitignore || fail ".gitignore missing pattern: $pat"
  done
  [ "${#FAILURES[@]}" -eq 0 ] && ok ".gitignore covers required patterns" || true
else
  fail ".gitignore missing"
fi

# ---- 7. scaffold placeholders resolved -------------------------------------
# CLAUDE.md plus the language-profile sources. Checking only CLAUDE.md let a
# real breakage through: setup-v5.sh's PLACEHOLDER_FILES omitted the node pair
# (package.json, src/index.js) up to v5.3.8, and an unresolved
# "name": "{{PROJECT_NAME}}" is not cosmetic — npm rejects it, so `npm ci` dies
# the moment the project reaches a build. Three scaffolds shipped that way
# before anyone noticed. Only files that exist are scanned, so the node and
# python profiles each check their own sources and neither trips on the other's.
# Skipped INSIDE the template repo — placeholders are intentional there;
# setup-v5.sh / apply-to-existing.sh replace them when scaffolding.
log "scaffold placeholders (CLAUDE.md + language-profile sources)"
IS_TEMPLATE=0
# Detect the template repo via the git remote — SOP_VERSION carries
# "template-v5.x.y" even in scaffolded projects, so it cannot distinguish them.
if git remote get-url origin 2>/dev/null | grep -qE 'claude-template-v|/repo-template(\.git)?$'; then
  IS_TEMPLATE=1
fi
if [ "$IS_TEMPLATE" = "1" ]; then
  log "  skipped (template repo — placeholders are intentional)"
else
  placeholder_dirty=""
  for f in CLAUDE.md package.json src/index.js src/main.py; do
    [ -f "$f" ] || continue
    if grep -qE '\{\{(PROJECT_NAME|TODAY)\}\}' "$f"; then
      placeholder_dirty="$placeholder_dirty $f"
    fi
  done
  if [ -n "$placeholder_dirty" ]; then
    fail "leftover {{PROJECT_NAME}}/{{TODAY}} placeholders in:$placeholder_dirty"
  else
    ok "scaffold placeholders resolved"
  fi
fi

# ---- 8. Self-check (template inventory) ------------------------------------
if [ "$DEPLOY_GATE" = "1" ]; then
  log "--deploy-gate — skipping §8–§10 (PR checks already gated main)"
else
if [ "$CI_MODE" = "1" ] && [ -f ./tests/verify-self-check.sh ]; then
  log "tests/verify-self-check.sh"
  ./tests/verify-self-check.sh && ok "self-check clean" || fail "self-check found inventory drift"
fi

# AGENTS.md is generated from CLAUDE.md and must not drift from it. The first
# hand-made version of that file renamed the runtime service account to one that
# does not exist, so the generator's guard re-runs here: --check fails on a stale
# file AND on a corrupted protected literal.
if [ -f ./scripts/generate-agents-md.py ]; then
  log "AGENTS.md freshness (generated from CLAUDE.md)"
  # First interpreter that actually RUNS -- `command -v python3` can land on the
  # Windows Store App Execution Alias, which resolves on PATH but prints "Python
  # was not found" and exits 49 without running anything. Probing by name only
  # makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
  PY_BIN=""
  for _py_c in python3 python py; do
    if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY_BIN="$(command -v "$_py_c")"; break; fi
  done
  if [ -z "$PY_BIN" ]; then
    log "  python not installed - skipping AGENTS.md check (will run in CI)"
  else
    rc=0
    if ! grep -qE '^#[[:space:]]+.+[[:space:]]—[[:space:]]+Claude session protocol[[:space:]]*$' CLAUDE.md 2>/dev/null; then
      # No '# <project> — Claude session protocol' H1: CLAUDE.md is not a v6
      # session protocol, so there is no AGENTS.md to derive -- the generator
      # says so itself ("expected, not a defect"). Checked here, not inside the
      # generator, because that script is canonical in go-access-gateway (Rule
      # 21). Before 2026-10-05 this FAILED every repo upgraded with its own
      # pre-v6 CLAUDE.md (go-sales-orders).
      rc=skip
    else
      "$PY_BIN" ./scripts/generate-agents-md.py --check >/dev/null 2>&1 || rc=$?
    fi
    if [ "$rc" = "0" ]; then
      ok "AGENTS.md is current with CLAUDE.md"
    elif [ "$rc" = "skip" ]; then
      log "  CLAUDE.md is not a v6 session protocol - AGENTS.md not applicable, skipped"
    else
      "$PY_BIN" ./scripts/generate-agents-md.py --check 2>&1 | sed 's/^/  /' >&2 || true
      fail "AGENTS.md is stale or corrupted (fix: python scripts/generate-agents-md.py)"
    fi
  fi
fi

# ---- 9. unit tests ---------------------------------------------------------
# Each test runs ONCE and is judged from that run's kept output. Until
# 2026-10-06 most blocks below ran a failed test a SECOND time just to grep its
# FAIL lines: double the cost of every red run, and a test that had been killed
# was promptly started again. leka-projects stopped a runaway
# apply-to-existing-test.sh at 7.8 GB of fixtures, and verify relaunched it.
TEST_LOG="$(mktemp)"
PARA_DIR=""
[ "$VERIFY_PARALLEL" = "1" ] && PARA_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_LOG" "${PARA_DIR:-}"' EXIT
PARA_COUNT=0
PARA_ACTIVE=()
PARA_LABELS=()
PARA_OKS=()
PARA_FAILS=()
PARA_RC2S=()
PARA_WALL_START=0
[ "$VERIFY_PARALLEL" = "1" ] && {
  PARA_WALL_START="$(_now_ms)"
  log "§9 unit tests (parallel=${VERIFY_JOBS})"
}

# >>> verify_parallel
_prune_slots() {
  local next=() entry idx pid
  for entry in ${PARA_ACTIVE[@]+"${PARA_ACTIVE[@]}"}; do
    idx="${entry%%:*}"; pid="${entry#*:}"
    if [ -f "$PARA_DIR/j_${idx}.done" ]; then
      wait "$pid" 2>/dev/null || true
    else
      next+=("$entry")
    fi
  done
  PARA_ACTIVE=(${next[@]+"${next[@]}"})
}

_report_unit_result() {  # _report_unit_result <rc> <ok_msg> <fail_spec> <rc2_spec> <logf>
  local rc="$1" ok_msg="$2" fail_spec="$3" rc2_spec="$4" logf="$5"
  if [ "$rc" = "0" ]; then
    if [ "$ok_msg" = "fn:pytest_summary" ]; then
      ok_msg="generator pytest suites: $(grep -a -Eo '[0-9]+ passed' "$logf" | tail -1)"
    fi
    ok "$ok_msg"
  elif [ "$rc" = "2" ] && [ -n "$rc2_spec" ]; then
    if [ "$rc2_spec" = "rc2-skips" ]; then
      log "  skipped: $(tail -n 1 "$logf")"
    else
      log "  $rc2_spec"
    fi
  elif [ "${fail_spec#warn:}" != "$fail_spec" ]; then
    warn "${fail_spec#warn:}"
  else
    if [ "$ok_msg" = "fn:pytest_summary" ]; then
      tail -n 40 "$logf" >&2
    else
      grep -E '^\s+FAIL' "$logf" >&2 || true
    fi
    fail "$fail_spec"
  fi
}

_dispatch_unit() {  # _dispatch_unit <target> <label> <ok_msg> <fail_spec> [rc2_spec] [extra_env]
  local target="$1" label="$2" ok_msg="$3" fail_spec="$4" rc2_spec="${5:-}" extra_env="${6:-}"
  if [ "$VERIFY_PARALLEL" != "1" ]; then
    local rc=0
    log "$label"
    if [ "${target#fn:}" != "$target" ]; then
      "${target#fn:}" "$TEST_LOG" || rc=$?
    elif [ -n "$extra_env" ]; then
      env "$extra_env" bash "${target#file:}" >"$TEST_LOG" 2>&1 || rc=$?
    else
      bash "${target#file:}" >"$TEST_LOG" 2>&1 || rc=$?
    fi
    _report_unit_result "$rc" "$ok_msg" "$fail_spec" "$rc2_spec" "$TEST_LOG"
    return 0
  fi

  _prune_slots
  while [ "${#PARA_ACTIVE[@]}" -ge "$VERIFY_JOBS" ]; do
    if [ "${BASH_VERSINFO[0]:-0}" -ge 5 ]; then
      local wrc=0
      wait -n 2>/dev/null || wrc=$?
      [ "$wrc" -eq 127 ] && break
    else
      sleep 0.05
    fi
    _prune_slots
  done

  local idx="$PARA_COUNT"
  PARA_COUNT=$((PARA_COUNT + 1))
  PARA_LABELS+=("$label")
  PARA_OKS+=("$ok_msg")
  PARA_FAILS+=("$fail_spec")
  PARA_RC2S+=("$rc2_spec")
  local logf="$PARA_DIR/j_${idx}.log" donef="$PARA_DIR/j_${idx}.done"
  {
    local rc=1 t0 t1
    t0="$(_now_ms)" || t0=0
    trap 'printf "%s|0\n" "$rc" > "${donef}.tmp" 2>/dev/null && mv "${donef}.tmp" "$donef" 2>/dev/null || true' EXIT
    rc=0
    (
      trap - EXIT
      if [ "${target#fn:}" != "$target" ]; then
        "${target#fn:}" "$logf"
      elif [ -n "$extra_env" ]; then
        env "$extra_env" bash "${target#file:}" >"$logf" 2>&1
      else
        bash "${target#file:}" >"$logf" 2>&1
      fi
    ) || rc=$?
    t1="$(_now_ms)" || t1="$t0"
    trap - EXIT
    printf '%s|%s\n' "$rc" "$((t1 - t0))" > "${donef}.tmp"
    mv "${donef}.tmp" "$donef"
  } &
  PARA_ACTIVE+=("${idx}:$!")
}

_flush_parallel_jobs() {
  [ "$VERIFY_PARALLEL" = "1" ] || return 0
  local entry pid i rc elapsed
  for entry in ${PARA_ACTIVE[@]+"${PARA_ACTIVE[@]}"}; do
    pid="${entry#*:}"
    wait "$pid" 2>/dev/null || true
  done
  PARA_ACTIVE=()
  _TIMING_IN_FLUSH=1
  for ((i = 0; i < PARA_COUNT; i++)); do
    IFS='|' read -r rc elapsed < "$PARA_DIR/j_${i}.done" || { rc=1; elapsed=0; }
    log "${PARA_LABELS[$i]}"
    if [ "$VERIFY_TIMING" = "1" ]; then
      TIMINGS+=("${elapsed}|${PARA_LABELS[$i]}")
    fi
    _report_unit_result "$rc" "${PARA_OKS[$i]}" "${PARA_FAILS[$i]}" "${PARA_RC2S[$i]}" "$PARA_DIR/j_${i}.log"
  done
  _TIMING_IN_FLUSH=0
}
# <<< verify_parallel

# run_test <test file> <ok message> <fail message> [rc2-skips]
#   With a 4th argument, rc=2 means "cannot run here" (no python3, or a suite
#   that declines a host too large for it): it is LOGGED with the test's own
#   last line as the reason, never passed. A test that did not run must not
#   look like a test that passed.
run_test() {
  _dispatch_unit "file:$1" "${1#./}" "$2" "$3" "${4:-}"
}

# >>> verify_manifest
_MANIFEST_READY=0
_MANIFEST_MATCHED=$'\n'
MANIFEST_SKIPPED=0

_init_harness_manifest() {
  _MANIFEST_READY=0
  _MANIFEST_MATCHED=$'\n'
  local mf=".template/harness-manifest.sha256"
  [ "${VERIFY_FULL_HARNESS:-0}" != "1" ] || return 0
  [ ! -f ./scripts/apply-to-existing.sh ] || return 0
  if grep -q '{{PROJECT_NAME}}' CLAUDE.md 2>/dev/null; then return 0; fi
  if git remote get-url origin 2>/dev/null | grep -qE 'claude-template-v|/repo-template(\.git)?$'; then
    return 0
  fi
  [ -f "$mf" ] || return 0
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    [ -n "$(git ls-files -- "$mf" 2>/dev/null)" ] || return 0
    git diff --quiet -- "$mf" 2>/dev/null || return 0
    git diff --cached --quiet -- "$mf" 2>/dev/null || return 0
  fi
  local mpy="" _c
  for _c in python3 python py; do
    if command -v "$_c" >/dev/null 2>&1 && "$_c" -c "import hashlib" >/dev/null 2>&1; then
      mpy="$_c"
      break
    fi
  done
  [ -n "$mpy" ] || return 0
  local out=""
  out="$("$mpy" - "$mf" <<'PY' 2>/dev/null
import hashlib, pathlib, sys
mf = pathlib.Path(sys.argv[1])
cred_want = None
matched = []
for raw_line in mf.read_bytes().replace(b"\r", b"").decode("utf-8", errors="replace").splitlines():
    if not raw_line or raw_line.startswith("#") or "  " not in raw_line:
        continue
    want, rel = raw_line.split("  ", 1)
    if rel == "src/cred_paths.py.example":
        cred_want = want
    p = pathlib.Path(rel)
    if p.is_file():
        got = hashlib.sha256(p.read_bytes().replace(b"\r", b"")).hexdigest()
        if got == want:
            matched.append(rel)
if cred_want is not None:
    ok_cred = True
    for cp in (pathlib.Path("src/cred_paths.py"), pathlib.Path("src/cred_paths.py.example")):
        if cp.is_file():
            if hashlib.sha256(cp.read_bytes().replace(b"\r", b"")).hexdigest() != cred_want:
                ok_cred = False
    if ok_cred:
        matched.append("@cred_paths")
sys.stdout.buffer.write(("\n".join(matched)).encode("utf-8"))
PY
)" || return 0
  _MANIFEST_MATCHED=$'\n'"$out"$'\n'
  _MANIFEST_READY=1
}

can_skip_suite() {
  [ "$_MANIFEST_READY" = "1" ] || return 1
  local dep opt
  for dep in "$@"; do
    if [ "${dep#!}" != "$dep" ]; then
      [ ! -e "${dep#!}" ] || return 1
    elif [ "$dep" = "cred_paths" ]; then
      case "$_MANIFEST_MATCHED" in
        *$'\n'@cred_paths$'\n'*) ;;
        *) return 1 ;;
      esac
    elif [ "${dep#\?}" != "$dep" ]; then
      opt="${dep#\?}"
      if [ -e "$opt" ]; then
        case "$_MANIFEST_MATCHED" in
          *$'\n'"$opt"$'\n'*) ;;
          *) return 1 ;;
        esac
      fi
    else
      [ -e "$dep" ] || return 1
      case "$_MANIFEST_MATCHED" in
        *$'\n'"$dep"$'\n'*) ;;
        *) return 1 ;;
      esac
    fi
  done
  return 0
}
# <<< verify_manifest

_init_harness_manifest

run_manifest_test() {  # run_manifest_test "<space-separated deps>" <test file> <ok> <fail> [rc2-skips]
  local deps="$1"; shift
  local tf="${1#./}"
  # shellcheck disable=SC2086
  if can_skip_suite "$tf" $deps; then
    MANIFEST_SKIPPED=$((MANIFEST_SKIPPED + 1))
    if [ "$VERBOSE" = "1" ]; then
      log "  [manifest-skip] $tf"
    fi
    return 0
  fi
  run_test "$@"
}

# A SANCTIONED opt-out for the generator tests (workspace Rule 24: "regenerate
# with the repo's OWN generator, never the template's"). generate-hub-page,
# hub-config, generate-build-summary and generate-architecture-page tests assert
# the TEMPLATE's generator implementations against whatever is in scripts/, so a
# repo that keeps its own generator fails them by construction -- leka-projects,
# 2026-10-06, against its own generators: build-summary 15 of 68 failing, hub
# 6 of 6, hub-config 7 of 25. tests/verify-self-check.sh requires the files, so
# deleting them was never an option, and editing this script is not one either:
# verify.sh is the template's copy and an upgrade replaces it.
#
# The declaration is a committed file, .claude/own-generators.conf, one script
# name per line ('#' comments), e.g. `generate-hub-page.sh`. apply-to-existing.sh
# writes it when it keeps a target's own generator. Every skip is logged by name
# on every run. To adopt the template's generator later, copy it over yours and
# delete its line, and the tests run again.
OWN_GENERATORS_CONF=.claude/own-generators.conf
gen_test_applies() {  # gen_test_applies <test file> <generator script name>
  if [ -f "$OWN_GENERATORS_CONF" ] \
     && awk -v want="$2" '{ sub(/#.*/, ""); gsub(/[[:space:]]/, "") } $0 == want { found = 1 } END { exit !found }' "$OWN_GENERATORS_CONF"; then
    log "${1#./} -- skipped: scripts/$2 is this repo's own ($OWN_GENERATORS_CONF, Rule 24); the test pins the template's"
    return 1
  fi
  return 0
}

if [ -f ./tests/deliverable-guards-test.sh ]; then
  run_manifest_test "scripts/check-cost-terms.py scripts/check-large-files.sh" \
    ./tests/deliverable-guards-test.sh "deliverable-guards tests pass" "deliverable-guards tests failed"
fi

# Workspace Rule 68: fix: PRs state their root cause and prove the fix red/green.
if [ -f ./tests/check-fix-evidence-test.sh ]; then
  run_manifest_test "scripts/check-fix-evidence.sh !.github/fix-evidence-enforce.opt-in" \
    ./tests/check-fix-evidence-test.sh "fix-evidence check flags missing root cause and tests green on base" "check-fix-evidence tests failed"
fi

if [ -f ./tests/no-direct-slack-test.sh ]; then
  run_manifest_test "scripts/check-no-direct-slack.sh !.github/slack-guard-enforce.opt-in !.github/slack-direct-allowlist.txt" \
    ./tests/no-direct-slack-test.sh "no-direct-slack guard catches direct Slack use and honours its allowlist" "no-direct-slack guard tests failed"
fi

if [ -f ./tests/no-direct-gmail-test.sh ]; then
  run_manifest_test "scripts/check-no-direct-gmail.sh !.github/gmail-guard-enforce.opt-in !.github/gmail-direct-allowlist.txt" \
    ./tests/no-direct-gmail-test.sh "no-direct-gmail guard catches direct Gmail use and honours its allowlist" "no-direct-gmail guard tests failed"
fi

if [ -f ./tests/enable-pr-automerge-test.sh ]; then
  run_manifest_test "scripts/enable-pr-automerge.sh" \
    ./tests/enable-pr-automerge-test.sh "native auto-merge is enabled only behind real required checks" "enable-pr-automerge tests failed"
fi

# The fail-closed secrets loader (v7.8.4): a missing required secret exits 1, an
# omitted `required` means required, CRLF jq output cannot demote one to optional.
# The template copy was the pre-fix loader until then, so every upgrade overwrote
# repos' fixed copies and failed 5 of these 10 checks (2026-12-11 wave).
# The test needs jq (the loader's own dependency). The Cloud Build gcloud image has
# none, so there it is skipped like the other jq checks; GitHub Actions runs it.
if [ -f ./tests/test_load_secrets_into_env.sh ]; then
  if command -v jq >/dev/null 2>&1; then
    run_manifest_test "scripts/load-secrets-into-env.sh" \
      ./tests/test_load_secrets_into_env.sh "load-secrets-into-env.sh fails closed on a missing required secret" "load-secrets-into-env.sh does not fail closed"
  else
    log "  jq not installed — skipping load-secrets test (will run in CI)"
  fi
fi

if [ -f ./tests/credential-files-test.sh ]; then
  run_manifest_test "scripts/verify.sh" \
    ./tests/credential-files-test.sh "credential-file check reports token files and skips a clean design-tokens.json" "credential-files tests failed"
fi

if [ -f ./tests/goco-document-kit-test.sh ]; then
  run_manifest_test "scripts/render-reference-document-kit.py scripts/vendor/goco_document.py docs/documents/reference-document-kit.html" \
    ./tests/goco-document-kit-test.sh "reference document kit is rendered in the GOCO document style and keeps its print rules" "goco-document-kit tests failed"
fi

if [ -f ./tests/list-deployed-dockerfiles-test.sh ]; then
  run_manifest_test "scripts/list-deployed-dockerfiles.sh" \
    ./tests/list-deployed-dockerfiles-test.sh "build-check finds exactly the sibling Dockerfiles a cloudbuild config names" "list-deployed-dockerfiles tests failed"
fi

if [ -f ./tests/ensure-ar-cleanup-policy-test.sh ]; then
  run_manifest_test "scripts/ensure-ar-cleanup-policy.sh scripts/ar-cleanup-policy.json" \
    ./tests/ensure-ar-cleanup-policy-test.sh "AR cleanup policy is applied only where none exists and never fails a build" "ensure-ar-cleanup-policy tests failed"
fi

if [ -f ./tests/autocommit-conflict-gate-test.sh ]; then
  run_manifest_test "scripts/auto-commit-and-merge.sh scripts/check-conflict-markers.sh" \
    ./tests/autocommit-conflict-gate-test.sh "auto-commit refuses to commit a conflicted merge or conflict markers" "autocommit-conflict-gate tests failed"
fi

if [ -f ./tests/changelog-version-test.sh ]; then
  run_manifest_test "scripts/changelog-version.sh" \
    ./tests/changelog-version-test.sh "changelog-version tests pass" "changelog-version tests failed"
fi

if [ -f ./tests/generate-hub-page-test.sh ] && gen_test_applies ./tests/generate-hub-page-test.sh generate-hub-page.sh; then
  run_manifest_test "scripts/generate-hub-page.sh" \
    ./tests/generate-hub-page-test.sh "generate-hub-page tests pass" "generate-hub-page tests failed"
fi

if [ -x ./tests/python-probe-test.sh ]; then
  run_test \
    ./tests/python-probe-test.sh "no script decides it has Python from \`command -v\` alone" "python-probe tests failed"
fi

if [ -x ./tests/check-hub-windows-test.sh ]; then
  run_manifest_test "scripts/check-hub-windows.sh ?scripts/generate-hub-page.sh" \
    ./tests/check-hub-windows-test.sh "check-hub-windows tests pass" "check-hub-windows tests failed"
fi

# Pins that the architecture page reports what PROJECT_INDEX.md actually
# declares. It rendered "None declared" over a populated Databases table for
# every project that wrote that section as a table — a well-formed page saying
# nothing is there, which no grep-based check can see. rc=2 is the "no python3"
# skip used by the other generator tests.
if [ -f ./tests/generate-architecture-page-test.sh ] && gen_test_applies ./tests/generate-architecture-page-test.sh generate-architecture-page.sh; then
  run_manifest_test "scripts/generate-architecture-page.sh" \
    ./tests/generate-architecture-page-test.sh "generate-architecture-page tests pass" "generate-architecture-page tests failed" rc2-skips
fi

# Exercises the hub generator's config parsing as well as check-hub-config.sh,
# so it pins the template's generate-hub-page.sh too.
if [ -f ./tests/hub-config-test.sh ] && gen_test_applies ./tests/hub-config-test.sh generate-hub-page.sh; then
  run_manifest_test "scripts/check-hub-config.sh scripts/generate-hub-page.sh" \
    ./tests/hub-config-test.sh "hub-config tests pass" "hub-config tests failed"
fi

# ---- canonical generator tests (go-access-gateway, Rule 21) -----------------
# generate-hub-page.sh and generate-architecture-page.sh are ONE file in this
# template and in canonical go-access-gateway (v6.16.0). Each repo carries the
# other's generator tests under the same names, so a future adoption is a plain
# copy and neither suite can quietly lose what the other pins.
#
# Two bash suites: every live-hub URL is one the gateway can serve (docs/
# prefix kept, no relative hrefs, toggle at <base>/ not /hub), and the hub is
# never titled with a worktree slug, a "." or a display_name in its gateway URL.
if [ -f ./tests/test_hub_live_urls.sh ] && gen_test_applies ./tests/test_hub_live_urls.sh generate-hub-page.sh; then
  run_manifest_test "scripts/generate-hub-page.sh" \
    ./tests/test_hub_live_urls.sh "live hub URLs are servable paths" "live hub URL regression"
fi
# The two name suites test BEHAVIOUR, not the template's implementation, so a
# repo's OWN generator is not exempt from the core of them (v7.8.1): run from a
# linked worktree with nothing else to go on, it must title the page with the
# main checkout's name, never the worktree slug. A fork that still takes
# basename($PWD) commits "<slug> — Hub Page" from every Claude session and fails
# the hub-freshness gate in CI with no diff to explain it (leka-surfacing PR
# #201, 2026-12-08). For a declared fork that is a WARN, not a FAIL: 70 repos
# keep forked hub generators, and turning them all red at once on upgrade would
# block unrelated work. The warning names the fix.
name_test() {  # name_test <test file> <generator script name> <what>
  [ -f "$1" ] || return 0
  if gen_test_applies "$1" "$2" 2>/dev/null; then
    run_manifest_test "scripts/$2" "$1" "$3 generator resolves the project name, never the worktree slug" "$3 generator name regression"
    return
  fi
  _dispatch_unit "file:$1" "${1#./} (core case only: scripts/$2 is this repo's own)" \
    "own $3 generator titles a worktree's page with the project name" \
    "warn:scripts/$2 (this repo's own) titles pages with the worktree folder name when run from .claude/worktrees/<slug>; port the name ladder from repo-template's copy, or adopt that copy and drop its line from $OWN_GENERATORS_CONF" \
    "" "NAME_TEST_CORE=1"
}
name_test ./tests/test_hub_project_name.sh generate-hub-page.sh hub
name_test ./tests/test_architecture_project_name.sh generate-architecture-page.sh architecture
if [ -f ./tests/setup-hub-order-test.sh ] && gen_test_applies ./tests/setup-hub-order-test.sh generate-hub-page.sh; then
  run_manifest_test "scripts/generate-hub-page.sh ?scripts/setup-v5.sh" \
    ./tests/setup-hub-order-test.sh "setup-v5.sh stages the scaffold before generating its hub" "setup-v5.sh generates the hub before staging, so the first commit fails verify" rc2-skips
fi

# Four pytest suites: the footers name the generator where it actually lives
# (test_hub_footer_generator_path.py, test_architecture_footer_generator_path.py),
# the hub never sends a section's rows through a heredoc -- the Git Bash 64 KiB
# hang (test_hub_page_heredoc_window.py), and both pages are LF
# (test_generator_lf_output.py). They run in an ISOLATED tree: the suites,
# tests/_shell.py and the two generators copied under a private dir with an
# empty pytest.ini. A scaffold's own tests/conftest.py, pytest addopts or a
# missing tests/__init__.py therefore cannot break them, and they cannot touch
# the project's tests.
#
# Without pytest: the template repo's own GitHub Actions lane installs it into a
# throwaway venv, because this is the copy every scaffold adopts and it must be
# proven where it is published. Anywhere else the suites are logged NOT RUN,
# never passed; canonical go-access-gateway runs them on every PR.
GEN_PYTESTS=()
_gp_hub=0; _gp_arch=0
[ -f ./scripts/generate-hub-page.sh ] && gen_test_applies tests/test_hub_footer_generator_path.py generate-hub-page.sh && _gp_hub=1
[ -f ./scripts/generate-architecture-page.sh ] && gen_test_applies tests/test_architecture_footer_generator_path.py generate-architecture-page.sh && _gp_arch=1
[ "$_gp_hub" = 1 ] && GEN_PYTESTS+=(test_hub_footer_generator_path.py test_hub_page_heredoc_window.py)
[ "$_gp_arch" = 1 ] && GEN_PYTESTS+=(test_architecture_footer_generator_path.py)
[ "$_gp_hub$_gp_arch" = 11 ] && GEN_PYTESTS+=(test_generator_lf_output.py)
_gp_have=()
for _t in ${GEN_PYTESTS[@]+"${GEN_PYTESTS[@]}"}; do [ -f "tests/$_t" ] && _gp_have+=("$_t"); done
_run_gen_pytests() {  # _run_gen_pytests <log_file>
  local out_log="$1"
  local GP_DIR GP_PY="" _gp_install_failed=0 _c _t _g _gp_args=() rc=0
  GP_DIR="$(mktemp -d)"
  mkdir -p "$GP_DIR/tests" "$GP_DIR/scripts"
  : > "$GP_DIR/tests/__init__.py"
  printf '[pytest]\n' > "$GP_DIR/pytest.ini"
  cp tests/_shell.py "$GP_DIR/tests/"
  for _t in "${_gp_have[@]}"; do cp "tests/$_t" "$GP_DIR/tests/"; done
  for _g in generate-hub-page.sh generate-architecture-page.sh; do
    [ -f "scripts/$_g" ] && cp "scripts/$_g" "$GP_DIR/scripts/"
  done
  for _c in python3 python py; do
    if command -v "$_c" >/dev/null 2>&1 && "$_c" -c "import pytest" >/dev/null 2>&1; then GP_PY="$_c"; break; fi
  done
  if [ -z "$GP_PY" ] && [ "${GITHUB_ACTIONS:-}" = "true" ] \
     && git remote get-url origin 2>/dev/null | grep -qE 'claude-template-v|/repo-template(\.git)?$'; then
    if python3 -m venv "$GP_DIR/venv" >/dev/null 2>&1 \
       && "$GP_DIR/venv/bin/python" -m pip install --quiet pytest >"$out_log" 2>&1; then
      GP_PY="$GP_DIR/venv/bin/python"
    else
      echo "pytest install failed in the template's CI" >>"$out_log"
      _gp_install_failed=1
      rc=1
    fi
  fi
  if [ -n "$GP_PY" ]; then
    for _t in "${_gp_have[@]}"; do _gp_args+=("tests/$_t"); done
    ( cd "$GP_DIR" && "$GP_PY" -m pytest -q -p no:cacheprovider "${_gp_args[@]}" ) >"$out_log" 2>&1 || rc=$?
  elif [ "$_gp_install_failed" = 0 ]; then
    rc=2
  fi
  rm -rf "$GP_DIR"
  return "$rc"
}
if [ "${#_gp_have[@]}" -gt 0 ] && [ -f tests/_shell.py ]; then
  _gp_deps=(tests/_shell.py)
  for _t in "${_gp_have[@]}"; do _gp_deps+=("tests/$_t"); done
  [ "$_gp_hub" = 1 ] && _gp_deps+=("scripts/generate-hub-page.sh")
  [ "$_gp_arch" = 1 ] && _gp_deps+=("scripts/generate-architecture-page.sh")
  if can_skip_suite "${_gp_deps[@]}"; then
    MANIFEST_SKIPPED=$((MANIFEST_SKIPPED + 1))
    [ "$VERBOSE" = "1" ] && log "  [manifest-skip] generator pytest suites"
  else
    _dispatch_unit "fn:_run_gen_pytests" "generator pytest suites: ${_gp_have[*]}" "fn:pytest_summary" "generator pytest suites failed (${_gp_have[*]})" "pytest not installed -- generator pytest suites NOT RUN (pip install pytest)"
  fi
fi

# The same four suites must never fail a PROJECT's own stdlib glob over
# tests/test_*.py -- `python -m unittest discover` imports them, without pytest
# (latirra-booking#49, v7.7.5). Needs no pytest, so it runs everywhere.
if [ -f ./tests/pytest-suites-without-pytest-test.sh ]; then
  run_manifest_test "tests/_shell.py ?tests/test_hub_footer_generator_path.py ?tests/test_hub_page_heredoc_window.py ?tests/test_architecture_footer_generator_path.py ?tests/test_generator_lf_output.py" \
    ./tests/pytest-suites-without-pytest-test.sh "the template's pytest suites skip cleanly under a stdlib unittest glob" "a template pytest suite fails a project's own 'unittest discover -s tests' when pytest is absent"
fi

# Pins that the workspace root is RESOLVED and never hardcoded — on both sides of
# the same bug: src/cred_paths.py.example (python) and scripts/push-secrets.sh
# (shell). The original of each keyed off a single marker folder, and when that
# folder was retired the lookup came up empty everywhere and fell through to one
# hardcoded machine name. Built on throwaway trees, so it asserts the same thing
# on every machine; rc=2 is the "no python3" skip, as in the blocks below.
if [ -f ./tests/cred-paths-test.sh ]; then
  run_manifest_test "scripts/push-secrets.sh cred_paths" \
    ./tests/cred-paths-test.sh "cred-paths resolution tests pass" "cred-paths resolution tests failed" rc2-skips
fi

# Pins that the gateway wrapper finds register-project.sh from ANY directory. Its
# old default was the relative `../go-access-gateway/...`, correct only when $PWD
# was the project root — so it exited 2 from a subdirectory or from a worktree
# (which sits three levels deeper) and blamed a missing registrar for what was
# really the caller's cwd. Built on throwaway trees so it says the same thing in
# Linux CI as on a Windows workstation.
if [ -f ./tests/register-with-gateway-test.sh ]; then
  run_manifest_test "scripts/register-with-gateway.sh" \
    ./tests/register-with-gateway-test.sh "gateway wrapper resolves the registrar from any cwd" "gateway wrapper resolution tests failed"
fi

# Pins that applying the scaffold to an already-written repo does not eat that
# repo's source. Runs the real script against throwaway git repos with a stubbed
# gcloud, so it needs neither ADC nor the network. Slower than the other tests
# (three full scaffold runs), which is why it is CI-only — the pre-push path
# already takes long enough that people start passing --no-verify.
# rc=2: the suite archives this repo once per fixture, and declines a repo whose
# tree is over its budget (see the test's header) -- logged as a skip.
# A scaffold may delete the authoring scripts it never runs (issue #5); the suite
# needs the script it exercises, so it skips rather than fails without it.
if [ "$CI_MODE" = "1" ] && [ -f ./tests/apply-to-existing-test.sh ] && [ ! -f ./scripts/apply-to-existing.sh ]; then
  log "tests/apply-to-existing-test.sh -- skipped (scripts/apply-to-existing.sh not shipped in this repo)"
elif [ "$CI_MODE" = "1" ] && [ -f ./tests/apply-to-existing-test.sh ]; then
  run_test ./tests/apply-to-existing-test.sh "apply-to-existing preserves the target's own files" "apply-to-existing clobbers files the target owns" rc2-skips
fi
# Without --language the upgrade reads the profile from the target. It used to
# assume node, and a Python repo took package.json + src/index.js silently
# (goco-agent, 2026-12-19). Dry runs only, so cheap enough to run everywhere.
if [ -f ./tests/apply-language-detect-test.sh ] && [ -f ./scripts/apply-to-existing.sh ]; then
  run_test ./tests/apply-language-detect-test.sh "apply-to-existing detects the language profile when --language is not given" "apply-to-existing picks the wrong language profile without --language" rc2-skips
fi
# A service that serves docs/ keeps docs/ in its image: the template's
# .dockerignore lands without docs/* (eukrit/scaffolding#97, 2026-12-21). Real
# applies (~70 s), so CI only, like apply-to-existing-test.sh.
if [ "$CI_MODE" = "1" ] && [ -f ./tests/apply-dockerignore-docs-test.sh ] && [ -f ./scripts/apply-to-existing.sh ]; then
  run_test ./tests/apply-dockerignore-docs-test.sh "apply-to-existing keeps docs/ in the image of a service that serves it" "apply-to-existing excludes docs/ from a service that serves it" rc2-skips
fi

# A versioned vendored file is never downgraded by the upgrade: a repo's newer
# goco_document.py survives (gocorp1/security-audit, 2026-12-21). Real applies,
# so CI only, like the tests above.
if [ "$CI_MODE" = "1" ] && [ -f ./tests/apply-vendored-version-test.sh ] && [ -f ./scripts/apply-to-existing.sh ]; then
  run_test ./tests/apply-vendored-version-test.sh "apply-to-existing never downgrades a vendored file" "apply-to-existing replaces a newer vendored file with the template's older copy" rc2-skips
fi
# The template's vendored copies match their canonical source (Rule 21). Needs a
# sibling go-access-gateway checkout, so it runs locally and skips (rc 2) in CI.
if [ -f ./tests/vendored-canonical-test.sh ]; then
  run_test ./tests/vendored-canonical-test.sh "vendored files match their canonical source" "a vendored file has drifted from its canonical source -- re-vendor it" rc2-skips
fi

# Pins that a scaffold made from a `git archive` + `git init` tree commits its
# scripts 100755 (gocorp1/security-audit, 2026-10-28: all 58 landed 100644) and
# that --owner reaches the remote, the create call, ard.repo and CLAUDE.md. Runs
# the real setup-v5.sh twice with gcloud/curl/gh stubbed and GitHub rewritten to
# a local bare repo, so no ADC and no network -- and CI-only for the same reason
# as the suite above: two full scaffolds take minutes on a loaded machine.
# rc=2: not the template (no {{PROJECT_NAME}} left to scaffold from), or no python.
if [ "$CI_MODE" = "1" ] && [ -f ./tests/setup-v5-test.sh ] && [ -f ./scripts/setup-v5.sh ]; then
  run_test ./tests/setup-v5-test.sh "setup-v5 scaffolds executable scripts under the right owner" "setup-v5 scaffold regression" rc2-skips
fi

# Pins what generate-build-summary.sh puts on the page: escaped cells (v5.3.68)
# and a character-boundary cut (v5.3.69). Both shipped broken, in one day, and
# both were found by hand in a downstream repo — nothing here could see them,
# because neither is visible to grep. The test asserts through an HTML parser and
# a strict UTF-8 decode instead.
#
# rc=2 is the "no python3" skip (run_test's `|| rc=$?` keeps a non-zero from
# aborting verify under `set -e` before the report is written).
if [ -f ./tests/generate-build-summary-test.sh ] && gen_test_applies ./tests/generate-build-summary-test.sh generate-build-summary.sh; then
  run_manifest_test "scripts/generate-build-summary.sh" \
    ./tests/generate-build-summary-test.sh "build-summary generator tests pass" "build-summary generator tests failed" rc2-skips
fi

# Pins §0a's contract in both directions against real fixture repos with real
# CRLF blobs. The case that matters most is the negative one: working-tree CRLF
# must keep exiting 0, because every Desktop session worktree has it and a gate
# that fires there would be disabled within a day.
if [ -f ./tests/line-endings-test.sh ]; then
  run_manifest_test "scripts/fix-line-endings.sh" \
    ./tests/line-endings-test.sh "line-endings tests pass" "line-endings tests failed"
fi

# Exercises trufflehog-history-scan.sh's exit-code contract against a stub
# binary. Offline and independent of whether the real trufflehog is installed,
# so it guards the fail-closed behaviour even on the dev boxes that skip the
# scan itself at step 3.
#
# Gated on -f and invoked through `bash`, not -x: a test committed with mode
# 100644 is invisible to `[ -x ]`, so the suite would skip it and report success
# having run nothing -- the same fail-open shape this release fixes in the
# trufflehog scan. A test that cannot run must not look like a test that passed.
if [ -f ./tests/trufflehog-scan-test.sh ]; then
  run_manifest_test "scripts/trufflehog-history-scan.sh scripts/verify.sh .github/workflows/verify.yml .github/workflows/nightly-secrets-scan.yml .trufflehog-exclude.conf" \
    ./tests/trufflehog-scan-test.sh "trufflehog scan exit-code contract holds" "trufflehog scan exit-code contract broken"
fi

# Pins §3a: a secret committed and deleted again is reported, a pinned one is
# not, a cleanup range is not re-flagged, and a shallow clone or an unresolvable
# range is exit 3, never clean. Also pins that this repo's .gitleaks.toml exempts
# no human-authored path. Skips cleanly with no gitleaks.
if [ -f ./tests/gitleaks-history-scan-test.sh ]; then
  run_manifest_test "scripts/gitleaks-history-scan.sh scripts/gitleaks-scan.sh .gitleaks.toml" \
    ./tests/gitleaks-history-scan-test.sh "gitleaks history scan reports what the tree scan cannot" "gitleaks history scan missed history or passed a scan that did not run"
fi

# Pins the v7.7.0 Actions-minutes cuts: scripts/ci-skip-check.py's full / docs /
# skip decision (it fails towards running), and that the heavy workflows keep
# every step after the gate conditioned, use no paths filter, have no push:
# main re-run, and that nightly-secrets-scan still walks the full history.
# Always runs: inspects the host repo's own .github/workflows/*.yml.
if [ -f ./tests/ci-skip-check-test.sh ]; then
  run_test ./tests/ci-skip-check-test.sh "heavy jobs skip only docs/data-only and draft PRs" "ci-skip-check or a heavy workflow would skip, or stop gating, the wrong PRs"
fi

# Pins that a failed branch-protection READ can never become a DELETE. The script
# PUTs the whole protection object, and it used to turn any read error -- 5xx,
# 403, rate limit, garbage, a python that would not start -- into
# "required_status_checks": null, stripping the repo's CI merge gate while
# printing "[OK]". Stubbed gh/curl/gcloud on PATH: offline, and no PUT leaves the
# machine. rc=2 is the "no python" skip, as in the blocks above.
if [ -f ./tests/apply-branch-protection-test.sh ]; then
  if can_skip_suite tests/apply-branch-protection-test.sh scripts/apply-branch-protection.sh; then
    MANIFEST_SKIPPED=$((MANIFEST_SKIPPED + 1))
    [ "$VERBOSE" = "1" ] && log "  [manifest-skip] tests/apply-branch-protection-test.sh"
  else
    _dispatch_unit "file:./tests/apply-branch-protection-test.sh" "tests/apply-branch-protection-test.sh" \
      "branch-protection reads fail closed" \
      "branch-protection tests failed — a failed read could delete required checks" \
      "python not installed — skipping branch-protection tests (will run in CI)"
  fi
fi

# Pins that gitleaks-scan.sh's .gitignore wrap keeps the repo's own allowlists
# (v6.10.2's fix, go-access-gateway#210): `[extend] path` dropped targetRules
# allowlists under gitleaks 8.30.1, and inlining unconditionally would break a
# singular [allowlist]. Skips cleanly with no gitleaks, and skips the plural
# cases on a gitleaks too old to read them (the 8.18.4 CI pin, before v6.10.2).
if [ -f ./tests/gitleaks-scan-test.sh ]; then
  run_manifest_test "scripts/gitleaks-scan.sh .gitleaks.toml" \
    ./tests/gitleaks-scan-test.sh "gitleaks scan keeps the repo's allowlists" "gitleaks scan wrap dropped or broke the repo's allowlists"
fi

# The pre-push gate scans the commits being pushed and nothing else, and no
# longer depends on this file's flags (v6.10.30). Real pushes to a bare remote.
if [ -f ./tests/pre-push-guard-test.sh ]; then
  run_manifest_test "scripts/pre-push-guard.sh scripts/install-git-hooks.sh scripts/verify.sh" \
    ./tests/pre-push-guard-test.sh "pre-push gate scans the pushed range, independent of verify.sh" "pre-push gate passed or refused the wrong push"
fi

# Pins the CI gate fail-closed (v6.10.4, adopted from go-access-gateway, Rule
# 21): no evidence, skipped-only and unreported required checks are exit 4,
# never 0. Hermetic -- gh, gcloud and git are stubbed. Test file kept under its
# canonical name so the next adoption is a plain copy.
if [ -f ./tests/test_ci_gate_evidence.sh ]; then
  run_manifest_test "scripts/check-ci-status.sh" \
    ./tests/test_ci_gate_evidence.sh "CI gate fails closed on missing evidence" "CI gate passes without evidence (see tests/test_ci_gate_evidence.sh)"
fi

# Pins migrate-to-v5.sh step H.1 to that same contract. H.1 ran trufflehog itself
# and nothing could stop a migration: trufflehog exits 0 on findings unless --fail
# is set, and on Windows its `file://$(pwd)` clone failed into an empty report.
# CI-only, like the apply-to-existing test and for the same reason: the cases
# that get past H.1 run a whole --dry-run migration, which is seconds on a Linux
# runner and tens of seconds on a Windows workstation.
if [ "$CI_MODE" = "1" ] && [ -f ./tests/migrate-history-audit-test.sh ] && [ ! -f ./scripts/migrate-to-v5.sh ]; then
  log "tests/migrate-history-audit-test.sh -- skipped (scripts/migrate-to-v5.sh not shipped in this repo)"
elif [ "$CI_MODE" = "1" ] && [ -f ./tests/migrate-history-audit-test.sh ]; then
  run_test ./tests/migrate-history-audit-test.sh "migrate-to-v5 H.1 honours the history-scan exit codes" "migrate-to-v5 H.1 does not honour the history-scan exit codes"
fi

# Pins the AGENTS.md generator's v6.10.8 relaxations: a protected literal is
# required only when CLAUDE.md states it, and Cost / COGS confidentiality is
# copied verbatim. rc=2 is the "no python" skip.
if [ -f ./tests/generate-agents-md-test.sh ]; then
  run_test ./tests/generate-agents-md-test.sh "AGENTS.md generator accepts a CLAUDE.md that omits an unused fact" "AGENTS.md generator refuses a valid CLAUDE.md" rc2-skips
fi

# Pins issue #71: dependabot-auto-merge.yml merges only when the base branch has
# >=1 required status check, read successfully. Runs the shipped step script
# against a stubbed gh. rc=2 is the "no python" skip.
if [ -f ./tests/dependabot-automerge-gate-test.sh ] && [ -f ./.github/workflows/dependabot-auto-merge.yml ]; then
  run_manifest_test ".github/workflows/dependabot-auto-merge.yml" \
    ./tests/dependabot-automerge-gate-test.sh "Dependabot auto-merge refuses a branch with no required checks" "Dependabot auto-merge would merge with nothing gating it" rc2-skips
fi

# Pins the v7.0.0 security pipeline (docs/design/secure-pipeline-and-audit.md
# section 3): SHA-pinned actions, a digest-pinned semgrep image, scanners only via
# the sha256-checking installer, Dependabot cooldowns, workflow-audit.yml, and
# security-gate.py's baseline + fail-closed behaviour. rc=2 is the "no python" skip.
# Always runs: inspects the host repo's own workflows, cloudbuild*.yaml, and dependabot.yml.
if [ -f ./tests/security-pipeline-test.sh ] && [ -f ./scripts/security-gate.py ]; then
  run_test ./tests/security-pipeline-test.sh "security pipeline: pins, installer and gate hold" "security pipeline control broken (see tests/security-pipeline-test.sh)" rc2-skips
fi

# Pins two things about the worktrees worktree-spawn.sh makes. The
# .worktree-of-<host> sentinel it drops is ignored inside the worktree, where
# `git add -A` would otherwise commit it. And a branch spawned from origin/main
# does not track origin/main: if it did, auto-commit-and-merge.sh's bare
# `git push` would fail rc=128, or go to main under push.default=upstream.
if [ -f ./tests/worktree-spawn-test.sh ]; then
  run_manifest_test "scripts/worktree-spawn.sh .gitignore" \
    ./tests/worktree-spawn-test.sh "worktree sentinel is ignored; a spawned branch does not track its base" "worktree sentinel would be committed, or a spawned branch tracks its base"
fi

# Pins the scripts/verify-project.sh contract in section 9b below: pass, fail,
# local-only skip, --ci-mode pass-through, and that a 100644 hook still runs.
if [ -f ./tests/verify-project-hook-test.sh ]; then
  run_manifest_test "scripts/verify.sh" \
    ./tests/verify-project-hook-test.sh "verify-project.sh hook contract holds" "verify-project.sh hook contract broken"
fi

if [ -f ./tests/verify-parallel-test.sh ]; then
  run_manifest_test "scripts/verify.sh" \
    ./tests/verify-parallel-test.sh "parallel unit-test runner and timing instrumentation hold" "verify-parallel tests failed"
fi

if [ -f ./tests/harness-manifest-test.sh ]; then
  run_manifest_test "scripts/verify.sh" \
    ./tests/harness-manifest-test.sh "downstream harness manifest skip fails closed on edits" "harness-manifest tests failed"
fi

# Phase 2 Track A: tenant parameterization, Rule 63 sanitization gate, 15-repo
# bootstrap, and 3-ring federation suite (template-only).
if [ -f ./tests/test_phase2_tenant_bootstrap.py ]; then
  _run_phase2_pytests() {
    local out_log="$1" _p2_py="" _py_c rc=0
    for _py_c in python3 python py; do
      if "$_py_c" -c 'import json' >/dev/null 2>&1; then _p2_py="$(command -v "$_py_c")"; break; fi
    done
    [ -n "$_p2_py" ] || return 2
    PYTHONUTF8=1 PYTHONDONTWRITEBYTECODE=1 "$_p2_py" -m unittest tests/test_phase2_tenant_bootstrap.py -v >"$out_log" 2>&1 || rc=$?
    return "$rc"
  }
  _dispatch_unit "fn:_run_phase2_pytests" "tests/test_phase2_tenant_bootstrap.py" \
    "Phase 2 tenant config, Rule 63 sanitization, 15-repo bootstrap & 3-ring federation tests pass" \
    "Phase 2 tenant bootstrap tests failed" \
    "python3 not installed -- skipping Phase 2 tenant bootstrap tests"
fi

_flush_parallel_jobs
if [ "$MANIFEST_SKIPPED" -gt 0 ]; then
  log "  manifest skip: ${MANIFEST_SKIPPED} unchanged template suite(s) matched .template/harness-manifest.sha256 (set VERIFY_FULL_HARNESS=1 to run all)"
fi

# ---- 9b. project tests -----------------------------------------------------
# The one place a repo's OWN tests run. Everything in section 9 pins the
# template's scripts; nothing ran a project's unit tests, so a repo that kept
# them in its own runner had them run only by hand: CI runs this script, not
# that one. go-sales-orders, 2026-10-13: 21 python suites listed in its root
# verify.sh, none run by any workflow. Listing them in this file is not an
# option -- it is the template's copy and an upgrade replaces it.
#
# scripts/verify-project.sh is PROJECT-OWNED: the template never ships one, so
# apply-to-existing.sh has nothing to overwrite. Contract:
#   exit 0  pass
#   exit 2  "cannot run here" (say why on the last line). A FAILURE where the
#           tests are REQUIRED, a WARN everywhere else: a test that did not run
#           must not look like a test that passed, but a lane that cannot run
#           them must not be blocked by them either.
#   other   fail
# REQUIRED means GitHub Actions (GITHUB_ACTIONS=true): the PR lane, which is
# what verify.yml exists for and where a hook can install its toolchain.
# v6.10.12 keyed this on --ci-mode instead, and --ci-mode is ALSO the
# pre-deploy step in cloudbuild.yaml, run in gcr.io/cloud-builders/gcloud (no
# python3-venv, no pip, no node). So every hook's exit 2 became a FAIL there and
# stopped the deploy: eukrit/loans#63 merged and deploy-loans failed. The deploy
# lane never ran project tests before 9b existed; WARN there restores that, and
# the PR lane still fails closed. VERIFY_PROJECT_REQUIRED=1|0 overrides either
# way, for a lane that does carry the toolchain or a PR lane that cannot.
# Run with `bash`, never gated on `[ -x ]`: a hook committed 100644 from a
# Windows checkout would be skipped on Linux and report success (Rule 13's
# 11 repos). --ci-mode is passed through so the hook can install what it needs.
PROJECT_HOOK=./scripts/verify-project.sh
PROJECT_TESTS_REQUIRED="${VERIFY_PROJECT_REQUIRED:-$([ "${GITHUB_ACTIONS:-}" = "true" ] && echo 1 || echo 0)}"
if [ -f "$PROJECT_HOOK" ]; then
  log "${PROJECT_HOOK#./}"
  HOOK_ARGS=()
  [ "$CI_MODE" = "1" ] && HOOK_ARGS=(--ci-mode)
  hook_rc=0
  bash "$PROJECT_HOOK" "${HOOK_ARGS[@]+"${HOOK_ARGS[@]}"}" >"$TEST_LOG" 2>&1 || hook_rc=$?
  [ "$VERBOSE" = "1" ] && cat "$TEST_LOG" >&2
  if [ "$hook_rc" = "0" ]; then
    ok "project tests pass (${PROJECT_HOOK#./})"
  elif [ "$hook_rc" = "2" ] && [ "$PROJECT_TESTS_REQUIRED" != "1" ]; then
    warn "project tests did not run here: $(tail -n 1 "$TEST_LOG")"
  else
    tail -n 40 "$TEST_LOG" >&2
    fail "project tests failed (${PROJECT_HOOK#./} exit $hook_rc)"
  fi
else
  # Rule 26(c). A repo with its own suites and no hook runs NONE of them in CI
  # while its PRs show green: slack-gateway had six (2026-10-16), go-sales-orders
  # 21. "Its own" = a test file this script does not itself reference, so the
  # template's shipped suites never count and the list maintains itself.
  OWN_TESTS="$(find tests -maxdepth 2 -type f \( -name '*-test.sh' -o -name 'test_*.py' -o -name '*.test.js' -o -name '*.test.ts' \) 2>/dev/null \
    | sort | while read -r t; do grep -qF "$(basename "$t")" "${VERIFY_SELF:-$0}" || echo "$t"; done)"
  if [ -n "$OWN_TESTS" ]; then
    warn "$(echo "$OWN_TESTS" | wc -l | tr -d ' ') project test file(s) and no ${PROJECT_HOOK#./} -- CI runs none of them (Rule 26c): $(echo "$OWN_TESTS" | head -3 | tr '\n' ' ')"
  else
    log "${PROJECT_HOOK#./} -- none; this repo declares no project tests"
  fi
fi

# ---- 10. branch base freshness ---------------------------------------------
# WARN-ONLY, deliberately. Working from an older base is sometimes correct, and
# a hard gate here would be bypassed within a day and then ignored. The control
# that actually prevents the problem is the SessionStart hook in
# .claude/settings.json, which fires BEFORE the work is written; this is a late
# backstop for anyone running without it.
if [ -f ./scripts/check-branch-base.sh ]; then
  BASE_ARGS=""
  # CI has just cloned, so the ref is already fresh and the network call is waste.
  [ "$CI_MODE" = "1" ] && BASE_ARGS="--no-fetch"
  BASE_OUT="$(bash ./scripts/check-branch-base.sh $BASE_ARGS 2>/dev/null)"
  if [ -n "$BASE_OUT" ]; then
    log "$BASE_OUT"
    warn "branch base is stale - see above before assuming this work is new"
  else
    ok "branch base current enough (or not a feature branch)"
  fi
fi
fi # end DEPLOY_GATE != 1 (§8–§10)

# ---- report --------------------------------------------------------------
_timing_mark ""
# `"${FAILURES[@]:-}"` expands an EMPTY array to one empty word, so both loops
# below used to run once on a clean pass — emitting a bogus "  - " bullet under
# "failures: 0" in the text report and `"failures": [""]` in the JSON, and
# invoking jq on every run rather than only on failure. Guard on the count.
json_str() {  # JSON-encode "$1" using only bash — no jq, no python
  # Deliberately depends on NOTHING external. The first attempt at this fell
  # back to `python3`, which on Windows resolves to the Microsoft Store stub in
  # WindowsApps: it exits silently with no output, so the report came out as
  # `"failures": [ , ]` — malformed JSON, and only on the machines that lacked
  # jq, i.e. exactly the ones this fix is for. A tool that reports failures must
  # not itself need tools that might be missing.
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\t'/\\t}
  s=${s//$'\r'/\\r}
  s=${s//$'\n'/\\n}
  printf '"%s"' "$s"
}

{
  echo "verify.sh report — $(date -u +%FT%TZ)"
  echo "host: ${HOSTNAME:-$(hostname)}"
  echo "failures: ${#FAILURES[@]}"
  if [ "${#FAILURES[@]}" -gt 0 ]; then
    for f in "${FAILURES[@]}"; do echo "  - $f"; done
  fi
  echo "warnings: ${#WARNINGS[@]}"
  if [ "${#WARNINGS[@]}" -gt 0 ]; then
    for w in "${WARNINGS[@]}"; do echo "  - $w"; done
  fi
} > "$REPORT_TXT"

{
  echo '{'
  echo "  \"timestamp\": \"$(date -u +%FT%TZ)\","
  echo "  \"host\": \"${HOSTNAME:-$(hostname)}\","
  echo "  \"fail\": ${#FAILURES[@]},"
  echo "  \"warn\": ${#WARNINGS[@]},"
  echo "  \"failures\": ["
  if [ "${#FAILURES[@]}" -gt 0 ]; then
    first=1
    for f in "${FAILURES[@]}"; do
      [ "$first" = "1" ] && first=0 || echo ","
      printf '    %s' "$(json_str "$f")"
    done
    echo
  fi
  echo "  ],"
  echo "  \"warnings\": ["
  if [ "${#WARNINGS[@]}" -gt 0 ]; then
    first=1
    for w in "${WARNINGS[@]}"; do
      [ "$first" = "1" ] && first=0 || echo ","
      printf '    %s' "$(json_str "$w")"
    done
    echo
  fi
  echo "  ]"
  if [ "$VERIFY_TIMING" = "1" ]; then
    echo "  ,\"timings\": ["
    if [ "${#TIMINGS[@]}" -gt 0 ]; then
      first=1
      for t in "${TIMINGS[@]}"; do
        [ "$first" = "1" ] && first=0 || echo ","
        printf '    {"label": %s, "ms": %s}' "$(json_str "${t#*|}")" "${t%%|*}"
      done
      echo
    fi
    echo "  ]"
  fi
  echo "}"
} > "$REPORT_JSON"

if [ "$VERIFY_TIMING" = "1" ] && [ "${#TIMINGS[@]}" -gt 0 ]; then
  log "  [timing] slowest stages:"
  printf '%s\n' "${TIMINGS[@]}" | sort -t'|' -k1 -nr | head -n 10 | while IFS='|' read -r ms lbl; do
    log "  [timing] $(printf '%7s' "$ms") ms  $lbl"
  done
fi

WARN_NOTE=""
[ "${#WARNINGS[@]}" -gt 0 ] && WARN_NOTE=" (${#WARNINGS[@]} warning(s))"
if [ "${#FAILURES[@]}" -eq 0 ]; then
  # Deliberately still exit 0 with warnings present. Warnings are advisory by
  # definition; a non-zero exit here would make every caller treat them as
  # failures and the tier would collapse back into fail().
  log "DONE — clean${WARN_NOTE}"
  exit 0
else
  log "DONE — ${#FAILURES[@]} failure(s)${WARN_NOTE}. See $REPORT_TXT"
  exit 1
fi
