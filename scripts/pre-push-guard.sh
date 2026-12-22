#!/usr/bin/env bash
# managed-by: scripts/install-git-hooks.sh
# ============================================================================
# pre-push-guard.sh — block pushes that violate Rule 0 / Rule 12
# ============================================================================
# Installed into the repo's hooks dir by scripts/install-git-hooks.sh (also
# copied there by setup-v5.sh and apply-to-existing.sh). The installed copy is a
# COPY: editing this file changes nothing until the installer is re-run.
#
# WHAT IT CHECKS
#   1. Rule 0  — never push to goco-project-template.
#   2. Rule 12 — gitleaks over exactly the commits this push sends: everything
#      reachable from each pushed ref that the remote does not already have.
#
# IT DOES NOT CALL scripts/verify.sh, AND THAT IS THE POINT (v6.10.30).
# Until v6.10.30 this hook ran `bash ./scripts/verify.sh --ci-mode --secrets-only`.
# That coupled a gate the TEMPLATE owns to an interface the REPO owns:
#
#   - hooks live in the common git dir, so ONE hook gates every branch and every
#     worktree of a clone, but ./scripts/verify.sh is read from whichever branch
#     is being pushed, and branches differ;
#   - verify.sh is tier 3, parked on upgrade and kept per repo (Rule 23), and
#     Rule 21 counts 47 distinct versions of it. Not all of them know the flag.
#
# Measured on NCORE100 2026-10-24: data-communications' verify.sh answers
# --secrets-only with `unknown argument` / exit 3, and this hook read that as
# "secrets check failed". From the hook's install on 2026-10-06, every push of a
# branch cut from that repo's main was refused while nothing was scanned at all
# (eukrit/data-communications#287 needed --no-verify; only the one branch that
# had taught its own verify.sh the flag could push). tensile-projects' local
# main has no scripts/verify.sh, so the same hook refuses any push from a branch
# cut from it. And where the flag WAS
# understood, the template's verify.sh --secrets-only exits 0 when gitleaks is
# not installed ("skipping (will run in CI)"): a pass with nothing scanned.
#
# So the gate is self-contained. It reads nothing from the pushed branch except
# the repo's optional .gitleaks.toml / .gitleaksignore, which gitleaks loads
# itself, and which can only narrow what it reports, never stop it scanning.
# verify.sh --secrets-only still exists for people and CI; it is no longer
# anything this hook depends on.
#
# FAIL CLOSED, AND SAY WHICH WAY IT FAILED
#   - gitleaks not installed          → refused: "this push was NOT checked"
#   - a pushed revision won't resolve → refused: "could not determine the range"
#   - gitleaks errors, or logs ERR    → refused: "the scan did not run"
#   - gitleaks finds something        → refused: "found N finding(s)"
# The ERR check is not belt-and-braces. Measured with gitleaks 8.30.1: handed a
# revision git cannot resolve, it logs `ERR [git] fatal: ambiguous argument`,
# scans 0 commits, prints "no leaks found" and EXITS 0. Hence the range is also
# resolved with git here, before gitleaks ever sees it.
#
# Its "N commits scanned" line is NOT a usable cross-check: gitleaks counts only
# commits that carry a textual patch. Measured: of 7 commits (empty, binary-only,
# rename, delete, 3 text) it reported 3, and it skips merge commits.
#
# --no-textconv (v6.18.1): without it `git log -p` renders a diff through any
# textconv driver, and gitleaks scans that rendering instead of the pushed bytes.
# Git for Windows maps *.doc/*.pdf/... to astextplain system-wide; a driver that
# fails refuses a clean push as NOT checked, one that drops a line passes a
# secret. Same fix and measurement as gitleaks-history-scan.sh.
#
# KNOWN LIMIT. gitleaks' git mode reads `git log -p`, which shows no diff for a
# merge commit, so a secret introduced ONLY in a merge's conflict resolution is
# not seen here. CI's full scan (verify.sh, nightly-secrets-scan.yml) still is.
#
# Deliberate bypass, when you mean it: git push --no-verify
# ============================================================================
set -euo pipefail

remote="${1:-origin}"
remote_url="${2:-}"
[ -z "$remote_url" ] && remote_url="$(git remote get-url "$remote" 2>/dev/null || true)"

stop() {
  echo "STOP: $1" >&2
  shift
  for line in "$@"; do echo "      $line" >&2; done
  echo "      Bypass deliberately with: git push --no-verify" >&2
  exit 1
}

# ---- 1. Rule 0 -------------------------------------------------------------
if [[ "$remote_url" == *goco-project-template* ]]; then
  stop "Rule 0 violation — refusing to push to goco-project-template."
fi

# ---- 2. Rule 12 ------------------------------------------------------------
# Git runs this hook from the top of the working tree; make sure of it anyway,
# because gitleaks resolves .gitleaks.toml / .gitleaksignore against ".".
cd "$(git rev-parse --show-toplevel)"

if ! command -v gitleaks >/dev/null 2>&1; then
  stop "gitleaks is not installed — this push was NOT checked for secrets." \
       "Windows: winget install gitleaks.gitleaks    macOS: brew install gitleaks"
fi

# `gitleaks git` arrived in 8.19; `detect` is the older spelling of the same scan.
if gitleaks git --help >/dev/null 2>&1; then
  GITLEAKS=(gitleaks git .)
else
  GITLEAKS=(gitleaks detect --source .)
fi

# Exclude what the remote already has. --remotes=<name> is only meaningful for a
# configured remote; pushing to a bare URL falls back to the ref's old tip alone,
# which scans more, never less.
exclude_remote=""
if [[ "$remote" != *[[:space:]]* ]] && git remote | grep -qxF -- "$remote"; then
  exclude_remote="--remotes=$remote"
fi

FINDINGS_RC=99   # passed as --exit-code, so a finding is never confused with a crash
scanned_any=0

# stdin: one line per ref — <local ref> <local sha> <remote ref> <remote sha>
while read -r local_ref local_sha remote_ref remote_sha || [ -n "${local_ref:-}" ]; do
  [ -n "${local_sha:-}" ] || continue
  # A deletion sends no content.
  [[ "$local_sha" =~ ^0+$ ]] && continue

  revs=("$local_sha" --not)
  [ -n "$exclude_remote" ] && revs+=("$exclude_remote")
  # The ref's old tip, when we have it. A force-push over commits we never
  # fetched leaves it unresolvable; the remote-tracking refs still bound the scan.
  if [ -n "${remote_sha:-}" ] && ! [[ "$remote_sha" =~ ^0+$ ]] \
     && git cat-file -e "${remote_sha}^{commit}" 2>/dev/null; then
    revs+=("$remote_sha")
  fi

  if ! count="$(git rev-list --count "${revs[@]}" 2>/dev/null)"; then
    stop "could not determine which commits $local_ref sends — this push was NOT checked."
  fi
  [ "$count" -eq 0 ] && continue   # nothing the remote lacks

  echo "[pre-push] gitleaks: $count commit(s) on $local_ref → $remote" >&2
  log="$(mktemp)"
  rc=0
  "${GITLEAKS[@]}" --no-banner --no-color --redact --verbose \
    --exit-code "$FINDINGS_RC" --log-opts="--no-textconv ${revs[*]}" >"$log" 2>&1 || rc=$?

  if [ "$rc" = "$FINDINGS_RC" ]; then
    cat "$log" >&2; rm -f "$log"
    stop "gitleaks found a secret in the commits being pushed (shown above, redacted)." \
         "Rotate it first (Rule 12c) — rewriting the commit is not enough once it is out." \
         "A false positive goes in .gitleaks.toml or .gitleaksignore, not past this hook."
  fi
  if [ "$rc" != "0" ] || grep -qE '(^|[[:space:]])ERR([[:space:]]|$)' "$log"; then
    cat "$log" >&2; rm -f "$log"
    stop "the secrets scan did not run cleanly (gitleaks rc=$rc) — this push was NOT checked."
  fi
  rm -f "$log"
  scanned_any=1
done

[ "$scanned_any" = "1" ] && echo "[pre-push] gitleaks: clean" >&2
exit 0
