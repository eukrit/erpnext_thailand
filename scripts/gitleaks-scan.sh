#!/usr/bin/env bash
# ============================================================================
# gitleaks-scan.sh — scan working tree for credential leaks (Rule 12)
# ============================================================================
# Wrapper around `gitleaks detect`. Returns exit 0 on clean, 1 on findings.
# Used by verify.sh and pre-push-guard.sh.
# ============================================================================
set -euo pipefail

VERBOSE=0
REPORT=/tmp/gitleaks-report.json

while [ $# -gt 0 ]; do
  case "$1" in
    --verbose) VERBOSE=1; shift ;;
    --report) REPORT="$2"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

if ! command -v gitleaks >/dev/null 2>&1; then
  echo "[gitleaks-scan] WARN: gitleaks not installed. Install:" >&2
  echo "  Windows: scoop install gitleaks   OR   curl -sSL https://github.com/gitleaks/gitleaks/releases/latest/download/gitleaks_windows_x64.zip" >&2
  echo "  Linux:   curl -sSL https://github.com/gitleaks/gitleaks/releases/latest/download/gitleaks_linux_x64.tar.gz | tar -xz" >&2
  exit 2
fi

# ---------------------------------------------------------------------------
# .gitignore awareness
# ---------------------------------------------------------------------------
# `--no-git` makes gitleaks walk the directory tree verbatim, so it also reads
# files git will never track: virtualenvs, node_modules, build output, scratch
# worktrees under .claude/. Third-party test fixtures in there (e.g. numpy's
# SHA-256 RNG vectors) trip generic-api-key and block every push, even though
# the path is untracked and unstageable.
#
# An ignored file cannot be committed, so it is out of scope for a commit-time
# secret scan by construction. Build a throwaway config that carries the repo
# config and allowlists everything `git` currently ignores.
#
# HOW it carries the repo config depends on which allowlist syntax that config
# uses. Measured with gitleaks 8.30.1 on 2026-10-06 (one finding, suppressed by
# the repo config's own allowlist when the config is used directly):
#
#   repo .gitleaks.toml uses        wrapped with [extend] path   inlined
#   [allowlist]     (singular)      honoured                     FATAL (see below)
#   [[allowlists]]  (no targetRules) honoured                    honoured
#   [[allowlists]] + targetRules    DROPPED - finding returns    honoured
#
# [extend] does not carry an extended file's targetRules allowlists, so wrapping
# a plural-form config silently un-triaged every rule-scoped false positive in it
# (leka-projects, 2026-10-06: 9 findings wrapped, 0 inlined). The two forms also
# cannot share one file -- gitleaks refuses with "[allowlist] is deprecated, it
# cannot be used alongside [[allowlists]]" -- so a singular-form config (this
# repo's, the template's, and most of the fleet's) cannot simply be inlined under
# an appended [[allowlists]] table either. Hence: a plural-form config is inlined
# and the ignore list is appended as [[allowlists]]; any other config keeps the
# [extend] wrapper, which is lossless for it. The appended table always matches
# the repo config's own form, and the generated file never mixes the two.
# A relative `[extend] path` inside an inlined config still resolves: gitleaks
# reads it from the working directory, not from the config file's location.

# gitleaks is a native binary; on Git-Bash/MSYS it cannot resolve /c/... or
# /tmp/... paths, so hand it a native path when cygpath is available.
nativepath() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

CONFIG=""
[ -f ".gitleaks.toml" ] && CONFIG="$(nativepath "$(pwd)/.gitleaks.toml")"

GEN_CONFIG=""
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  ignored="$(git ls-files --others --ignored --exclude-standard --directory --no-empty-directory 2>/dev/null || true)"
  if [ -n "$ignored" ]; then
    # The ".toml" suffix is load-bearing: gitleaks infers the config format from
    # the file extension, so a bare mktemp name fails with
    # `Unsupported Config Type "XXXXXX"`. mktemp -t needs the template to END in
    # XXXXXX, so rename rather than trying to embed the suffix.
    GEN_CONFIG="$(mktemp -t gitleaks-config.XXXXXX)"
    mv "$GEN_CONFIG" "$GEN_CONFIG.toml"
    GEN_CONFIG="$GEN_CONFIG.toml"
    trap 'rm -f "$GEN_CONFIG"' EXIT
    PLURAL=0
    if [ -n "$CONFIG" ] && grep -qE '^[[:space:]]*\[\[[[:space:]]*allowlists[[:space:]]*\]\]' .gitleaks.toml; then
      PLURAL=1
    fi
    {
      if [ "$PLURAL" = "1" ]; then
        cat .gitleaks.toml
        printf '\n\n[[allowlists]]\n'
      else
        if [ -n "$CONFIG" ]; then
          printf '[extend]\npath = "%s"\n\n' "$(printf '%s' "$CONFIG" | sed 's/\\/\\\\/g')"
        else
          printf '[extend]\nuseDefault = true\n\n'
        fi
        printf '[allowlist]\n'
      fi
      printf 'description = "Paths ignored by .gitignore — untracked, therefore uncommittable"\n'
      printf 'paths = [\n'
      # Escape regex metacharacters; a trailing "/" means "everything under it".
      printf '%s\n' "$ignored" | sed -e 's/[].[^$*+?(){}|\\]/\\&/g' \
                                     -e 's|/$|/.*|' \
                                     -e "s|^|  '''^|" -e "s|$|''',|"
      printf ']\n'
    } > "$GEN_CONFIG"
    CONFIG="$(nativepath "$GEN_CONFIG")"
  fi
fi

# --no-git: scan working-tree files only, not git history. History is the
# job of trufflehog-history-scan.sh (and the nightly workflow). gitleaks
# detect's default behavior of walking history causes legitimate cleanup
# PRs to re-flag the very secrets they're removing.
args=(detect --no-banner --redact --no-git --report-format=json --report-path="$REPORT" --exit-code=1 --source=.)
# Repo-local config (allowlist for documentation patterns), possibly wrapped
# above with the .gitignore-derived path allowlist.
[ -n "$CONFIG" ] && args+=(--config="$CONFIG")
[ "$VERBOSE" = "1" ] && args+=(--verbose)

if gitleaks "${args[@]}"; then
  echo "[gitleaks-scan] CLEAN — no findings"
  exit 0
else
  rc=$?
  echo "[gitleaks-scan] FOUND $(jq 'length' "$REPORT" 2>/dev/null || echo '?') finding(s). Report: $REPORT" >&2
  exit $rc
fi
