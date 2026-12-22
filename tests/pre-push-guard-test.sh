#!/usr/bin/env bash
# ============================================================================
# pre-push-guard-test.sh — the pre-push gate scans what is pushed, and only that
# ============================================================================
# scripts/pre-push-guard.sh used to run `./scripts/verify.sh --ci-mode
# --secrets-only` from the branch being pushed. data-communications' verify.sh
# answers that flag with exit 3, so every push from a branch cut from its main
# was refused as "secrets check failed" while nothing was scanned (v6.10.30).
# These cases drive real `git push`es into a local bare remote:
#
#   A. no scripts/verify.sh at all          -> clean push passes
#   B. a verify.sh that rejects every flag  -> clean push passes (the regression)
#   C. a commit carrying a secret           -> refused, as a FINDING
#   D. a secret already on the remote       -> a clean push on top passes
#   E. gitleaks not on PATH                 -> refused, as NOT CHECKED
#   F. a pushed sha git cannot resolve      -> refused, as NOT CHECKED
#      (gitleaks itself exits 0 on that: it logs ERR, scans 0 commits)
#   G. a branch deletion                    -> passes, nothing scanned
#   H. install-git-hooks.sh installs the guard as an LF copy, --check reports
#      OK / STALE, refreshes an older template hook, refuses a foreign one
#   I. a textconv driver that fails       -> clean push passes
#      a textconv driver that hides a secret -> refused, as a FINDING (v6.18.1)
#      Repo-local drivers: GIT_CONFIG_NOSYSTEM=1 below hides Git for Windows'
#      astextplain, which is how this went unnoticed.
#
# No secret literal appears in this file: the fixture is assembled at run time.
# Needs git and gitleaks on PATH (skips otherwise).
#
# Exit: 0 all pass (skips are not failures) · 1 failures
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="$REPO/scripts/pre-push-guard.sh"
INSTALLER="$REPO/scripts/install-git-hooks.sh"
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); echo "  ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }
skip() { SKIP=$((SKIP+1)); echo "  skip $1"; echo "       $2"; }
summary() { echo "  ---- $PASS passed, $FAIL failed, $SKIP skipped"; [ "$FAIL" -eq 0 ]; }

echo "pre-push-guard: scans the pushed range, independent of verify.sh"

if ! command -v gitleaks >/dev/null 2>&1; then
  skip "all scenarios" "gitleaks is not installed"
  summary; exit $?
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
       GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# A GitHub PAT-shaped token: a default gitleaks rule always reports it.
REAL="ghp""_aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5"

# A clone of a fresh bare remote, with the guard installed as its pre-push hook.
new_clone() {  # new_clone <name> -> prints the clone path
  local d="$WORK/$1"
  git init -q --bare "$d.remote.git"
  git clone -q "$d.remote.git" "$d" 2>/dev/null
  git -C "$d" config core.autocrlf false
  git -C "$d" commit -q --allow-empty -m root
  git -C "$d" push -q --no-verify origin HEAD:refs/heads/main 2>/dev/null
  git -C "$d" fetch -q origin
  cp "$GUARD" "$(git -C "$d" rev-parse --path-format=absolute --git-path hooks)/pre-push"
  chmod +x "$(git -C "$d" rev-parse --path-format=absolute --git-path hooks)/pre-push"
  echo "$d"
}
commit_file() {  # commit_file <clone> <path> <content>
  mkdir -p "$(dirname "$1/$2")"
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add -- "$2" && git -C "$1" commit -q -m "add $2"
}
push() {  # push <clone> <refspec> -> exit code; output in $1.log
  git -C "$1" push origin "$2" >"$1.log" 2>&1
}

# ---- A ----------------------------------------------------------------------
D="$(new_clone a)"
commit_file "$D" src/app.py 'print("hello")'
if push "$D" HEAD:refs/heads/feat && grep -q 'gitleaks: clean' "$D.log"; then
  ok "A: clean push with no scripts/verify.sh passes, and says it scanned"
else
  bad "A: clean push with no scripts/verify.sh passes, and says it scanned" "$(tail -n 5 "$D.log")"
fi

# ---- B ----------------------------------------------------------------------
D="$(new_clone b)"
commit_file "$D" scripts/verify.sh '#!/usr/bin/env bash
for a in "$@"; do echo "verify.sh: unknown argument '"'"'$a'"'"'" >&2; exit 3; done'
commit_file "$D" src/app.py 'print("hello")'
if push "$D" HEAD:refs/heads/feat; then
  ok "B: a verify.sh that rejects --secrets-only no longer blocks a clean push"
else
  bad "B: a verify.sh that rejects --secrets-only no longer blocks a clean push" "$(tail -n 5 "$D.log")"
fi

# ---- C ----------------------------------------------------------------------
D="$(new_clone c)"
commit_file "$D" config.txt "token = \"$REAL\""
if push "$D" HEAD:refs/heads/feat; then
  bad "C: a pushed secret is refused" "push succeeded"
elif grep -q 'found a secret' "$D.log" && ! grep -qF "$REAL" "$D.log"; then
  ok "C: a pushed secret is refused as a finding, and the output is redacted"
else
  bad "C: a pushed secret is refused as a finding, and the output is redacted" "$(tail -n 8 "$D.log")"
fi
if git -C "$D" ls-remote --exit-code origin refs/heads/feat >/dev/null 2>&1; then
  bad "C: the refused branch did not reach the remote"
else
  ok "C: the refused branch did not reach the remote"
fi

# ---- D ----------------------------------------------------------------------
D="$(new_clone d)"
commit_file "$D" old.txt "token = \"$REAL\""
git -C "$D" push -q --no-verify origin HEAD:refs/heads/main 2>/dev/null
git -C "$D" fetch -q origin
commit_file "$D" src/app.py 'print("hello")'
if push "$D" HEAD:refs/heads/main && push "$D" HEAD:refs/heads/feat2; then
  ok "D: a secret already on the remote does not block new clean work (update and new branch)"
else
  bad "D: a secret already on the remote does not block new clean work (update and new branch)" "$(tail -n 5 "$D.log")"
fi

# ---- E ----------------------------------------------------------------------
NOGL=""
IFS=':' read -r -a dirs <<<"$PATH"
for p in "${dirs[@]}"; do
  [ -e "$p/gitleaks" ] || [ -e "$p/gitleaks.exe" ] || NOGL="${NOGL:+$NOGL:}$p"
done
D="$(new_clone e)"
commit_file "$D" src/app.py 'print("hello")'
if ! PATH="$NOGL" command -v git >/dev/null 2>&1; then
  skip "E: missing gitleaks" "git lives beside gitleaks on this PATH; cannot remove one without the other"
elif PATH="$NOGL" git -C "$D" push origin HEAD:refs/heads/feat >"$D.log" 2>&1; then
  bad "E: no gitleaks means the push is refused" "push succeeded with no scanner"
elif grep -q 'NOT checked' "$D.log"; then
  ok "E: no gitleaks means the push is refused, and it says the push was NOT checked"
else
  bad "E: no gitleaks means the push is refused, and it says the push was NOT checked" "$(tail -n 5 "$D.log")"
fi

# ---- F ----------------------------------------------------------------------
D="$(new_clone f)"
Z="0000000000000000000000000000000000000000"
BOGUS="1234567890abcdef1234567890abcdef12345678"
if (cd "$D" && printf 'refs/heads/x %s refs/heads/x %s\n' "$BOGUS" "$Z" \
      | bash "$GUARD" origin "$D.remote.git") >"$D.log" 2>&1; then
  bad "F: an unresolvable pushed sha is refused" "guard exited 0"
elif grep -q 'NOT checked' "$D.log"; then
  ok "F: an unresolvable pushed sha is refused as NOT checked (gitleaks alone would pass it)"
else
  bad "F: an unresolvable pushed sha is refused as NOT checked" "$(tail -n 5 "$D.log")"
fi

# ---- G ----------------------------------------------------------------------
D="$(new_clone g)"
git -C "$D" push -q --no-verify origin HEAD:refs/heads/gone 2>/dev/null
if push "$D" :refs/heads/gone && ! grep -q 'gitleaks:' "$D.log"; then
  ok "G: a branch deletion passes without a scan"
else
  bad "G: a branch deletion passes without a scan" "$(tail -n 5 "$D.log")"
fi

# ---- H ----------------------------------------------------------------------
D="$WORK/h"
git init -q "$D"
mkdir -p "$D/scripts"
# CRLF on disk, as a `* text=auto` checkout under core.autocrlf leaves it.
sed 's/$/\r/' "$GUARD" > "$D/scripts/pre-push-guard.sh"
cp "$INSTALLER" "$D/scripts/install-git-hooks.sh"
HOOK="$D/.git/hooks/pre-push"
if (cd "$D" && bash scripts/install-git-hooks.sh) >"$D.log" 2>&1 \
   && [ -f "$HOOK" ] && ! grep -q $'\r' "$HOOK" && bash -n "$HOOK"; then
  ok "H: installs the guard as an LF copy that parses"
else
  bad "H: installs the guard as an LF copy that parses" "$(tail -n 5 "$D.log")"
fi
if (cd "$D" && bash scripts/install-git-hooks.sh --check) >/dev/null 2>&1; then
  ok "H: --check reports a current hook as OK"
else
  bad "H: --check reports a current hook as OK"
fi
printf '# a newer guard\n' >> "$D/scripts/pre-push-guard.sh"
if (cd "$D" && bash scripts/install-git-hooks.sh --check) >"$D.log" 2>&1; then
  bad "H: --check reports a hook behind the tracked guard" "--check exited 0"
elif grep -q STALE "$D.log"; then
  ok "H: --check reports a hook behind the tracked guard as STALE"
else
  bad "H: --check reports a hook behind the tracked guard as STALE" "$(cat "$D.log")"
fi
printf '#!/usr/bin/env bash\n# ============\n# pre-push-guard.sh — block pushes that violate Rule 0 / Rule 12\nexit 0\n' > "$HOOK"
if (cd "$D" && bash scripts/install-git-hooks.sh) >/dev/null 2>&1 && grep -q 'a newer guard' "$HOOK"; then
  ok "H: refreshes an older, marker-less template hook without --force"
else
  bad "H: refreshes an older, marker-less template hook without --force"
fi
printf '#!/bin/sh\necho mine\n' > "$HOOK"
if (cd "$D" && bash scripts/install-git-hooks.sh) >/dev/null 2>&1; then
  bad "H: refuses to replace somebody's own hook" "installer exited 0"
elif grep -q 'echo mine' "$HOOK"; then
  ok "H: refuses to replace somebody's own hook, and leaves it intact"
else
  bad "H: refuses to replace somebody's own hook, and leaves it intact" "hook was modified"
fi

# ---- I ----------------------------------------------------------------------
TC="$WORK"; command -v cygpath >/dev/null 2>&1 && TC="$(cygpath -m "$WORK")"
printf '#!/bin/sh\necho "I cannot open $1 for reading" >&2\nexit 1\n' > "$WORK/tc-fail"
printf '#!/bin/sh\necho redacted\n' > "$WORK/tc-hide"
textconv() {  # textconv <clone> <driver> <glob>
  git -C "$1" config "diff.$2.textconv" "sh '$TC/tc-$2'"
  printf '%s diff=%s\n' "$3" "$2" > "$(git -C "$1" rev-parse --path-format=absolute --git-path info/attributes)"
}
D="$(new_clone i1)"
textconv "$D" fail '*.doc'
commit_file "$D" notes.doc 'meeting notes'
if push "$D" HEAD:refs/heads/feat && grep -q 'gitleaks: clean' "$D.log"; then
  ok "I: a failing textconv driver does not refuse a clean push"
else
  bad "I: a failing textconv driver does not refuse a clean push" "$(tail -n 5 "$D.log")"
fi
D="$(new_clone i2)"
textconv "$D" hide '*.cfg'
commit_file "$D" app.cfg "token = \"$REAL\""
if push "$D" HEAD:refs/heads/feat; then
  bad "I: a secret behind a textconv driver is refused" "push succeeded"
elif grep -q 'found a secret' "$D.log"; then
  ok "I: a secret behind a textconv driver is refused as a finding"
else
  bad "I: a secret behind a textconv driver is refused as a finding" "$(tail -n 5 "$D.log")"
fi

summary
