#!/usr/bin/env bash
# ============================================================================
# generate-hub-page-test.sh — behaviour tests for scripts/generate-hub-page.sh
# ============================================================================
# Covers one defect class: which branch ends up in the "Project essentials"
# blob URLs of docs/hub.live.html.
#
#   v5.3.76  BRANCH came from `git rev-parse --abbrev-ref HEAD`, i.e. whatever
#            was checked out when the page was generated. Rule 13 has the hub
#            regenerated in the same commit as the work, so that is almost
#            always a feature branch — which is deleted on merge, taking all
#            five links with it. go-sales-orders shipped a hub.live.html
#            pointing at `claude/escape-build-summary-cells` for six days.
#
#   v6.16.0  The fix that followed resolved the DEFAULT branch client-side
#            (origin/HEAD, else origin/main|master, else main). In a clone made
#            from a LOCAL checkout -- `git clone --shared`, a bundle, the fleet
#            healer -- origin/HEAD names whatever branch the SOURCE checkout had
#            out, so the feature branch came straight back. The ref is now the
#            literal HEAD (GitHub resolves /blob/HEAD/ to the default branch),
#            unless HUB_DEFAULT_BRANCH says otherwise.
#
# Also covered further down: CR-free output under a Linux shim of Windows
# python, overrides naming no hub section, the page index never degrading
# silently, and Live URL labels.
#
# grep could not have caught this: the generated page was well-formed and the
# URLs were syntactically fine. Only the branch SEGMENT was wrong, and only
# relative to a repo state (the branch being merged and deleted) that exists
# after the page is published. So each case below generates the page from a
# deliberately-not-default branch and asserts on the segment.
#
# Each case builds a throwaway git repo under a temp dir with its own origin
# remote (a bare repo on disk — no network). Nothing outside is touched.
#
# Exit: 0 all pass · 1 failures
# ============================================================================
set -uo pipefail

# Git for Windows resolves a bare /tmp/... path natively when MSYS_NO_PATHCONV
# is set, so `git init "$WORK/x"` silently creates the repo somewhere else and
# every case reports NOLIVE. The caller's environment must not decide that.
unset MSYS_NO_PATHCONV

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$REPO/scripts/generate-hub-page.sh"
[ -f "$SRC" ] || { echo "[hub-test] missing $SRC" >&2; exit 1; }

# This suite runs the generator dozens of times with stdin INHERITED. If the
# generator ever regains a stdin-reading child, every one of those untimed runs
# blocks, the suite wedges instead of failing, and the one section that varies
# stdin on purpose ("the generator reads no stdin" below) is never reached --
# which is how a wedged CI job, or a `verify.sh` run from an interactive Git
# Bash, would replace a one-line failure. Pin the suite's own stdin so that
# regression is a bounded failure in that section instead. The section sets its
# own stdin per case, so it is unaffected.
exec </dev/null

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && echo "       $2" >&2; }
eq()  { # eq <desc> <expected> <actual>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want '$2', got '$3'"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Build a project with an origin remote whose default branch is $1, check out
# a second branch $2, run the generator, and echo the branch segment found in
# hub.live.html's blob URLs (or the literal "NONE" / "MULTI:<list>").
branch_segment_for() {
  local default_branch="$1" checked_out="$2" name="$3"
  local proj="$WORK/$name" bare="$WORK/$name.git"

  git init --quiet --bare "$bare"
  git init --quiet -b "$default_branch" "$proj"
  (
    cd "$proj" || exit 1
    git config user.email t@example.com
    git config user.name  t
    git config core.autocrlf false
    mkdir -p docs scripts
    cp "$SRC" scripts/generate-hub-page.sh
    printf '# Project Index\n'  > PROJECT_INDEX.md
    printf '# Build Log\n'      > BUILD_LOG.md
    printf '<html></html>\n'    > docs/placeholder.html
    # Both keys are load-bearing: the live page is gated on
    # `hub.live.enabled == true` AND a non-empty LIVE_URL_BASE. With only the
    # latter the generator exits 0 having written no live page at all.
    cat > hub.config.json <<JSON
{"project_id":"$name","display_name":"$name","LIVE_URL_BASE":"https://gateway.goco.bz/$name","hub":{"live":{"enabled":true}}}
JSON
    git add -A && git commit --quiet -m init
    git remote add origin "$bare"
    git push --quiet origin "$default_branch"
    # Mirror what a real clone has: origin/HEAD pointing at the default branch.
    git remote set-head origin "$default_branch" >/dev/null 2>&1
    # -c only when it is a DIFFERENT branch: `git switch -c main` while on
    # main is fatal, which is exactly the on-the-default-branch case.
    if [ "$checked_out" != "$default_branch" ]; then
      git switch --quiet -c "$checked_out"
    fi
    bash scripts/generate-hub-page.sh >/dev/null 2>&1
  )

  local live="$proj/docs/hub.live.html"
  [ -f "$live" ] || { echo "NOLIVE"; return; }
  local segs
  segs=$(grep -o 'blob/[^/]*/' "$live" 2>/dev/null | sed 's|^blob/||; s|/$||' | sort -u)
  if   [ -z "$segs" ];                   then echo "NONE"
  elif [ "$(echo "$segs" | wc -l)" -gt 1 ]; then echo "MULTI:$(echo "$segs" | tr '\n' ',')"
  else echo "$segs"
  fi
}

# Same, but the project has NO origin remote — and optionally is not a git repo
# at all. This is the shape tests/hub-config-test.sh builds, and the shape that
# exposed the `set -euo pipefail` abort: under pipefail a failing
# `git symbolic-ref` makes the BRANCH assignment non-zero and kills the whole
# script at rc=128, so no live page is written and the failure is silent.
segment_without_origin() {
  local name="$1" init_git="$2"
  local proj="$WORK/$name"
  mkdir -p "$proj/docs"
  cp "$SRC" "$proj/generate-hub-page.sh"
  printf '# Project Index
' > "$proj/PROJECT_INDEX.md"
  printf '<html></html>
'   > "$proj/docs/placeholder.html"
  cat > "$proj/hub.config.json" <<JSON
{"project_id":"$name","display_name":"$name","LIVE_URL_BASE":"https://gateway.goco.bz/$name","hub":{"live":{"enabled":true}}}
JSON
  (
    cd "$proj" || exit 1
    if [ "$init_git" = "git" ]; then
      git init --quiet -b main .
      git config user.email t@example.com
      git config user.name  t
      git config core.autocrlf false
    fi
    bash generate-hub-page.sh >/dev/null 2>&1
  )
  [ -f "$proj/docs/hub.live.html" ] && echo "GENERATED" || echo "NOLIVE"
}

echo "[hub-test] blob URLs name HEAD, never the checked-out branch"

# The regression itself: generating from a feature branch must not name it.
eq "feature branch does not leak into blob URLs" \
   "HEAD" "$(branch_segment_for main feature/some-work leaks)"

# HEAD is right for a master-default repo too: GitHub resolves it server-side.
eq "master-default repo links HEAD" \
   "HEAD" "$(branch_segment_for master feature/some-work masterrepo)"

# Sitting on the default branch is the trivial case and must not regress.
eq "on the default branch already" \
   "HEAD" "$(branch_segment_for main main onmain)"

# A branch name containing a slash is the common real case (claude/foo,
# fix/bar) and is also the one that corrupts the URL PATH, not just the
# segment — worth pinning separately from the generic feature-branch case.
eq "slashed branch name does not corrupt the path" \
   "HEAD" "$(branch_segment_for main claude/escape-build-summary-cells slashed)"

# THE v6.16.0 REVIEW CASE: a clone of a LOCAL checkout that has a feature branch
# out. The clone's origin/HEAD names that branch, and the default-branch chain
# published it. The literal HEAD reads no git state, so nothing can leak.
clone_of_local_checkout() {
  local src="$WORK/localsrc" dst="$WORK/localclone"
  git init --quiet -b main "$src"
  (
    cd "$src" || exit 1
    git config user.email t@example.com
    git config user.name  t
    git config core.autocrlf false
    mkdir -p docs scripts
    cp "$SRC" scripts/generate-hub-page.sh
    printf '# Project Index\n' > PROJECT_INDEX.md
    printf '<html></html>\n'   > docs/placeholder.html
    printf '%s\n' '{"project_id":"localclone","LIVE_URL_BASE":"https://gateway.goco.bz/localclone","hub":{"live":{"enabled":true}}}' > hub.config.json
    git add -A && git commit --quiet -m init
    git switch --quiet -c claude/feature-in-source
  )
  git clone --quiet --shared "$src" "$dst"
  (
    cd "$dst" || exit 1
    git remote set-url origin https://github.com/example/localclone.git
    bash scripts/generate-hub-page.sh >/dev/null 2>&1
  )
  local oh segs
  oh=$(git -C "$dst" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || echo none)
  segs=$(grep -o 'blob/[^/]*/' "$dst/docs/hub.live.html" 2>/dev/null | sed 's|^blob/||; s|/$||' | sort -u | tr '\n' ' ')
  echo "origin/HEAD=$oh blob=${segs% }"
}
eq "a --shared clone of a checkout on a feature branch still links HEAD" \
   "origin/HEAD=origin/claude/feature-in-source blob=HEAD" "$(clone_of_local_checkout)"

# HUB_DEFAULT_BRANCH outranks HEAD, for a repo that publishes from a branch
# GitHub does not call default (tensile-projects #207/#208; the template dropped
# the override until v6.10.4).
eq "HUB_DEFAULT_BRANCH overrides HEAD" \
   "publish" "$(HUB_DEFAULT_BRANCH=publish branch_segment_for main feature/some-work override)"
# ...and an empty one is ignored rather than producing a blob// URL.
eq "an empty HUB_DEFAULT_BRANCH is ignored" \
   "HEAD" "$(HUB_DEFAULT_BRANCH= branch_segment_for main feature/some-work emptyoverride)"

echo
echo "[hub-test] both hub pages tell crawlers to stay out"
# A hub is an internal index. The gateway adds X-Robots-Tag to anonymous
# responses, but the page itself must carry the policy wherever it is copied
# (tensile-projects carried this tag; the template dropped it until v6.10.4).
for page in hub.html hub.live.html; do
  if grep -qF '<meta name="robots" content="noindex, nofollow">' "$WORK/leaks/docs/$page" 2>/dev/null; then
    ok "$page carries <meta name=\"robots\" content=\"noindex, nofollow\">"
  else
    bad "$page carries <meta name=\"robots\" content=\"noindex, nofollow\">" \
        "$([ -f "$WORK/leaks/docs/$page" ] && echo 'tag absent' || echo 'page not generated')"
  fi
done

echo
echo "[hub-test] the live page is still written when origin cannot be resolved"

# The regression this suite initially missed. Both shapes must still produce a
# page — linking HEAD is correct; aborting is not.
eq "git repo with no origin remote still generates"    "GENERATED" "$(segment_without_origin noorigin git)"

eq "no git repo at all still generates"    "GENERATED" "$(segment_without_origin nogit nogit)"

echo
echo "[hub-test] multi-line python values survive Windows line endings"
# On Windows python's stdout writes "\n" as CRLF. Git Bash's $(...) drops only
# the TRAILING "\r\n", and `read` from < <(...) keeps the CR on every line. Six
# values here are multi-line, and before the fix each lost something on Windows
# only: every exclude pattern but the last, every scan_extra_roots entry but the
# last, every classification_overrides page (its section never matched), plus a
# CR per Live URL / Related / extra_links row boundary. Measured on Windows
# against the pre-fix copy: a.html listed; extra-a, docs/misc/moved.html and
# docs/misc2/moved2.html missing; CR in the page.
#
# Linux CI cannot see any of that natively, so the same fixture also runs under
# a sitecustomize shim (MSYS_STDOUT) that reproduces python+Git Bash under GNU
# bash: embedded newlines become CRLF, and the trailing newline is held back
# and written bare at exit, which is what Git Bash strips. A plain CRLF stdout
# would not do: GNU bash keeps the trailing CR MSYS strips, so it would flag the
# single-line values that are clean on Windows. Ported from canonical
# go-access-gateway tests/test_generator_lf_output.py (v0.70.0, #227).
GPY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)   # the generator's own resolution
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then GPY="$(command -v "$_py_c")"; break; fi
done
SHIM="$WORK/shim-msys"
mkdir -p "$SHIM"
cat > "$SHIM/sitecustomize.py" <<'PYEOF'
import atexit, sys

class _MsysStdout:
    def __init__(self, inner):
        self._inner = inner
        self._held = 0
    def write(self, s):
        n = len(s)
        s = "\n" * self._held + s
        body = s.rstrip("\n")
        self._held = len(s) - len(body)
        self._inner.write(body.replace("\n", "\r\n"))
        return n
    def flush(self):
        self._inner.flush()
    def release(self):
        self._inner.write("\n" * self._held)
        self._held = 0
        self._inner.flush()
    def __getattr__(self, name):
        return getattr(self._inner, name)

if sys.stdout is not None:
    sys.stdout.reconfigure(newline="")   # the wrapper translates, not the stream
    sys.stdout = _MsysStdout(sys.stdout)
    atexit.register(sys.stdout.release)
PYEOF
# A native Windows python needs a Windows path in PYTHONPATH.
SHIM_PP="$(cygpath -w "$SHIM" 2>/dev/null || echo "$SHIM")"

multiline_hub() { # multiline_hub <name> [pythonpath] → path of the generated hub.html
  local name="$1" pp="${2:-}" proj="$WORK/$1"
  mkdir -p "$proj/docs/reports" "$proj/docs/misc" "$proj/docs/misc2" "$proj/extra-a" "$proj/extra-b"
  cp "$SRC" "$proj/generate-hub-page.sh"
  cat > "$proj/PROJECT_INDEX.md" <<'EOF'
# demo

## User-Facing Dashboards & URLs

- Hub: https://live.example.com/hub/
- Summary: https://live.example.com/summary.html

## Relationships

- **Depends on**: proj-a, proj-b
- **Depended on by**: proj-c
EOF
  local p
  for p in docs/reports/a docs/reports/b docs/reports/c docs/misc/moved docs/misc2/moved2 extra-a/rootpage-a extra-b/rootpage-b; do
    printf '<html><head><title>T %s</title></head><body>x</body></html>\n' "${p##*/}" > "$proj/$p.html"
  done
  # Two of each list, so "all but the last" is visible. That matters most for
  # the overrides: they are read from < <(...), where Windows leaves a CR on
  # EVERY line, but the shim holds the final newline back, so on Linux only the
  # first of two overrides shows the bug.
  printf '%s\n' '{"project":"demo","hub":{"live":{"enabled":false},"exclude":["docs/reports/a.html","docs/reports/b.html"],"scan_extra_roots":["extra-a","extra-b"],"classification_overrides":{"docs/misc/":"dashboards","docs/misc2/":"reports"},"extra_links":[{"label":"Ext one","url":"https://links.example.com/one"},{"label":"Ext two","url":"https://links.example.com/two"}]}}' \
    > "$proj/hub.config.json"
  # Not a git repo, and git's upward search stops at $WORK, so the project-name
  # and branch lookups cannot read whatever repo $WORK happens to sit inside.
  ( cd "$proj" && env GIT_CEILING_DIRECTORIES="$WORK" ${pp:+"PYTHONPATH=$pp"} bash generate-hub-page.sh >/dev/null 2>&1 )
  echo "$proj/docs/hub.html"
}

check_multiline_hub() { # check_multiline_hub <label> <hub.html>
  local label="$1" hub="$2" n
  [ -f "$hub" ] || { bad "$label: hub generated" "no $hub"; return; }
  # Count CR bytes; Git for Windows' grep strips a trailing CR before matching.
  n="$(tr -cd '\r' < "$hub" | wc -c | tr -d ' ')"
  eq "$label: no CR in hub.html" "0" "$n"
  grep -qF 'docs/reports/a.html' "$hub" && bad "$label: first exclude pattern applies" "a.html listed" \
                                        || ok "$label: first exclude pattern applies"
  grep -qF 'docs/reports/b.html' "$hub" && bad "$label: last exclude pattern applies" "b.html listed" \
                                        || ok "$label: last exclude pattern applies"
  local needle
  for needle in 'docs/reports/c.html' 'extra-a/rootpage-a.html' 'extra-b/rootpage-b.html' \
                'docs/misc/moved.html' 'docs/misc2/moved2.html' \
                'href="https://live.example.com/hub/"' 'href="https://live.example.com/summary.html"' \
                'href="https://links.example.com/one"' 'href="https://links.example.com/two"' \
                '<td>proj-a</td>' '<td>proj-b</td>' '<td>proj-c</td>'; do
    grep -qF "$needle" "$hub" && ok "$label: $needle present" || bad "$label: $needle present" "missing"
  done
}

check_multiline_hub "native" "$(multiline_hub ml-native)"

# Trust the shim only after proving it bites on the interpreter the generator
# uses; otherwise the case could not fail. Under CI (GitHub Actions sets CI;
# verify.sh --ci-mode, as Cloud Build runs it, sets VERIFY_CI_MODE) that is a
# failure, not a skip, so the Linux guard cannot quietly go away. On Windows the
# probe passes with or without the shim, since native python already writes
# CRLF; it proves the shim only on Linux, which is the platform that needs it.
_x="" _y=""
if [ -n "$GPY" ]; then
  _x="$(PYTHONPATH="$SHIM_PP" "$GPY" -c "print('a\nb')" 2>/dev/null)"
  _y="$(PYTHONPATH="$SHIM_PP" "$GPY" -c "print('a')" 2>/dev/null)"
fi
if [ "$_x" = "$(printf 'a\r\nb')" ] && [ "$_y" = "a" ]; then
  check_multiline_hub "msys-stdout shim" "$(multiline_hub ml-shim "$SHIM_PP")"
elif [ -n "${CI:-}${VERIFY_CI_MODE:-}" ]; then
  bad "msys-stdout shim takes effect" "the Linux guard for the CR fix is not running"
else
  echo "  skip msys-stdout shim did not take effect on this interpreter"
fi

echo
echo "[hub-test] an override naming no hub section is listed, not dropped"
# Rows for a section the page does not render went into a bucket nothing prints,
# so a typo'd section -- or, before the CR strip, every section on Windows --
# made its pages vanish from the hub without a word.
section_of() { # section_of <hub.html> <path> → the <h2> above <path>'s row, or NONE
  awk -v want="<code>$2</code>" '
    /<h2>/ { s = $0; sub(/.*<h2>/, "", s); sub(/<\/h2>.*/, "", s) }
    index($0, want) { print s; found = 1; exit }
    END { if (!found) print "NONE" }' "$1"
}
UNK="$WORK/unknown-section"
mkdir -p "$UNK/docs/specs" "$UNK/docs/misc"
cp "$SRC" "$UNK/generate-hub-page.sh"
for p in docs/specs/spec docs/misc/misc; do
  printf '<html><head><title>T %s</title></head><body>x</body></html>\n' "${p##*/}" > "$UNK/$p.html"
done
printf '%s\n' '{"project":"demo","hub":{"live":{"enabled":false},"classification_overrides":{"docs/specs/":"reports","docs/misc/misc.html":"reprots"}}}' \
  > "$UNK/hub.config.json"
( cd "$UNK" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>"$WORK/unknown-section.err" )
eq "a valid override still lands in its section" "Reports"    "$(section_of "$UNK/docs/hub.html" docs/specs/spec.html)"
eq "an unknown section is listed under Other HTML" "Other HTML" "$(section_of "$UNK/docs/hub.html" docs/misc/misc.html)"
if grep -qF "classification_overrides['docs/misc/misc.html'] = 'reprots' is not a hub section" "$WORK/unknown-section.err"; then
  ok "...and the generator warns on stderr"
else
  bad "...and the generator warns on stderr" "stderr: $(head -c 300 "$WORK/unknown-section.err")"
fi

echo
echo "[hub-test] hub.badges label pages after their title"
# silom-grand-terrace kept a forked generator for this: [privileged] on a legal
# brief, [draft] on a TOR. Several badges make a multi-line field, so on Windows
# every line but the last arrived with a CR unless it is stripped.
BDG="$WORK/badges"
mkdir -p "$BDG/docs/documents"
cp "$SRC" "$BDG/generate-hub-page.sh"
for p in brief tor public plain; do
  printf '<html><head><title>T %s</title></head><body>x</body></html>\n' "$p" > "$BDG/docs/documents/$p.html"
done
printf '%s\n' '{"project":"demo","hub":{"live":{"enabled":false},"classification_overrides":{"docs/documents/":"reports"},"badges":{"docs/documents/brief.html":"privileged","docs/documents/tor.html":"draft <v2>","docs/documents/public.html":{"label":"public","color":"#16a34a"}}}}' \
  > "$BDG/hub.config.json"
( cd "$BDG" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 )
for want in \
  '<a href="documents/brief.html">T brief</a> <span style="font-size:.8em;color:#b45309">[privileged]</span></td>' \
  '<a href="documents/tor.html">T tor</a> <span style="font-size:.8em;color:#b45309">[draft &lt;v2&gt;]</span></td>' \
  '<a href="documents/public.html">T public</a> <span style="font-size:.8em;color:#16a34a">[public]</span></td>' \
  '<a href="documents/plain.html">T plain</a></td>'; do
  if grep -qF "$want" "$BDG/docs/hub.html" 2>/dev/null; then ok "badge row: ${want%%</a>*}"; else bad "badge row: ${want%%</a>*}" "$(grep -F "${want%%\">*}" "$BDG/docs/hub.html" | head -1)"; fi
done
if LC_ALL=C grep -q $'\r' "$BDG/docs/hub.html"; then bad "no CR in a badged hub" "CR found"; else ok "no CR in a badged hub"; fi
eq "classification_overrides still apply beside badges" "Reports" "$(section_of "$BDG/docs/hub.html" docs/documents/plain.html)"

echo
echo "[hub-test] the page index never degrades silently"
# build_page_index hands python the page list as a mktemp path. Under Git Bash
# that is /tmp/..., which a native Windows python could open only because MSYS
# rewrites POSIX paths in the environment; with MSYS_NO_PATHCONV=1 it could not,
# and every row silently fell back to its file name with exit 0.
mk_index_project() { # mk_index_project <name> → project dir with two titled pages
  local proj="$WORK/$1"
  mkdir -p "$proj/docs/reports"
  cp "$SRC" "$proj/generate-hub-page.sh"
  printf '<html><head><title>Titled Alpha</title></head><body>Generated 2026-01-02</body></html>\n' > "$proj/docs/reports/alpha.html"
  printf '<html><head><title>Titled Beta</title></head><body>Generated 2026-01-03</body></html>\n'  > "$proj/docs/reports/beta.html"
  printf '%s\n' '{"project":"demo","hub":{"live":{"enabled":false}}}' > "$proj/hub.config.json"
  echo "$proj"
}
IDX="$(mk_index_project index-nopathconv)"
( cd "$IDX" && env GIT_CEILING_DIRECTORIES="$WORK" MSYS_NO_PATHCONV=1 bash generate-hub-page.sh >/dev/null 2>"$WORK/index-nopathconv.err" )
if grep -qF '>Titled Alpha</a>' "$IDX/docs/hub.html" 2>/dev/null && grep -qF '>Titled Beta</a>' "$IDX/docs/hub.html"; then
  ok "MSYS_NO_PATHCONV=1: rows keep their <title>s"
else
  bad "MSYS_NO_PATHCONV=1: rows keep their <title>s" "$(grep -o '<a href="reports/[^<]*</a>' "$IDX/docs/hub.html" 2>/dev/null | tr '\n' ' ') $(head -c 200 "$WORK/index-nopathconv.err")"
fi

# And if python cannot read the list for ANY reason, the generator must fail
# loudly rather than write a hub of bare file names. A sitecustomize shim makes
# exactly that open() fail, on every platform.
NOLIST="$WORK/shim-nolist"
mkdir -p "$NOLIST"
cat > "$NOLIST/sitecustomize.py" <<'PYEOF'
import builtins, io, os
_real_open = io.open
def _no_list(file, *a, **k):
    target = os.environ.get("HUB_LIST")
    if target and str(file) == target:
        raise FileNotFoundError(2, "simulated: page list unreadable", str(file))
    return _real_open(file, *a, **k)
io.open = builtins.open = _no_list
PYEOF
NOLIST_PP="$(cygpath -w "$NOLIST" 2>/dev/null || echo "$NOLIST")"
IDX2="$(mk_index_project index-unreadable)"
rc=0
( cd "$IDX2" && env GIT_CEILING_DIRECTORIES="$WORK" PYTHONPATH="$NOLIST_PP" bash generate-hub-page.sh >/dev/null 2>"$WORK/index-unreadable.err" ) || rc=$?
[ "$rc" != 0 ] && ok "an unreadable page list exits non-zero (rc=$rc)" \
               || bad "an unreadable page list exits non-zero" "rc=0; hub: $(grep -o '<a href="reports/[^<]*</a>' "$IDX2/docs/hub.html" 2>/dev/null | tr '\n' ' ')"
if grep -qF 'page index covers 0 of 2 pages' "$WORK/index-unreadable.err"; then
  ok "...and says why on stderr"
else
  bad "...and says why on stderr" "stderr: $(head -c 300 "$WORK/index-unreadable.err")"
fi
[ ! -f "$IDX2/docs/hub.html" ] && ok "...and writes no hub" || bad "...and writes no hub" "docs/hub.html exists"

echo
echo "[hub-test] Live URL labels drop emphasis and the separator, in either order"
# "- **Hub:** url" put the colon INSIDE the bold. A separator strip that ran
# before the emphasis strip saw "**" at the end and labelled the row "Hub:".
LBL="$WORK/labels"
mkdir -p "$LBL/docs"
cp "$SRC" "$LBL/generate-hub-page.sh"
cat > "$LBL/PROJECT_INDEX.md" <<'EOF'
# demo

## User-Facing Dashboards & URLs

- **Hub:** https://labels.example.com/1
- Hub: https://labels.example.com/2
- **Hub**: https://labels.example.com/3
- Hub — `https://labels.example.com/4`
- [Hub](https://labels.example.com/5)
- `https://labels.example.com/6` → Hub
- **Hub** (v1.0, **staff** tier): https://labels.example.com/7
EOF
printf '%s\n' '{"project":"demo","hub":{"live":{"enabled":false}}}' > "$LBL/hub.config.json"
( cd "$LBL" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 )
for n in 1 2 3 4 5 6; do
  if grep -qF "<tr><td>Hub</td><td><a href=\"https://labels.example.com/$n\">" "$LBL/docs/hub.html" 2>/dev/null; then
    ok "label shape $n is 'Hub'"
  else
    bad "label shape $n is 'Hub'" "$(grep -F "labels.example.com/$n\"" "$LBL/docs/hub.html" 2>/dev/null | head -1)"
  fi
done

# Bold INSIDE the label: the end strip took only the leading "**", leaving
# "Hub** (v1.0, **staff** tier" (survey, steel-fabrication, transport, leka-website).
if grep -qF '<tr><td>Hub (v1.0, staff tier)</td><td><a href="https://labels.example.com/7">' "$LBL/docs/hub.html" 2>/dev/null; then
  ok "label shape 7 drops inner bold marks"
else
  bad "label shape 7 drops inner bold marks" "$(grep -F 'labels.example.com/7"' "$LBL/docs/hub.html" 2>/dev/null | head -1)"
fi

echo
echo "[hub-test] the live hub lists the Architecture Summary once"
# The essentials block carries it; the scan also finds docs/architecture.html
# and files it under Other HTML. The local pass dropped that duplicate, and the
# live pass, which rebuilds every bucket, never did.
ARCH1="$WORK/arch-once"
mkdir -p "$ARCH1/docs"
cp "$SRC" "$ARCH1/generate-hub-page.sh"
printf '<html><head><title>A</title></head><body>Generated 2026-01-01</body></html>\n' > "$ARCH1/docs/architecture.html"
printf '%s\n' '{"project":"demo","LIVE_URL_BASE":"https://gateway.goco.bz/demo","hub":{"live":{"enabled":true}}}' > "$ARCH1/hub.config.json"
( cd "$ARCH1" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 )
for page in hub.html hub.live.html; do
  n="$(grep -cF '<code>docs/architecture.html</code>' "$ARCH1/docs/$page" 2>/dev/null)"
  eq "$page lists docs/architecture.html exactly once" "1" "${n:-0}"
done

echo
echo
echo "[hub-test] the project name reaches the page HTML-escaped"
# A `${var//pat/rep}` replacement treats a BARE `&` the way sed does -- it
# expands to the MATCHED TEXT -- so this generator's escaper, which was written
# `s=${s//</&lt;}`, turned `<` into `<lt;`: it left the character in place and
# appended junk. `&amp;` was the one pass that worked, by accident, because
# there the match IS `&`. Measured on Git Bash (bash 5.3.9), `P&G <v> "x"` came
# out `P&amp;G <lt;v>gt; "quot;x"quot;`, i.e. with `<`, `>` and `"` unescaped in
# a page the gateway publishes -- the exact defect the escaper exists to stop,
# and the one generate-build-summary.sh's `_html_escape_var` comment warns
# about. The replacements now carry `\&`.
#
# hub.config.json `display_name` is the layer this matters for: it is the only
# name source whose sole purpose is to title these pages, so it is the only one
# allowed punctuation (nist-case sets it to "NIST Case (P&G v. NIST
# International School)").
ESC="$WORK/escape"
mkdir -p "$ESC/docs"
cp "$SRC" "$ESC/generate-hub-page.sh"
printf '%s\n' '{"project":"demo","display_name":"P&G <Thailand> Ltd","hub":{"live":{"enabled":false}}}' \
  > "$ESC/hub.config.json"
( cd "$ESC" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 )

esc_title() { sed -n 's/.*<title>\(.*\)<\/title>.*/\1/p' "$ESC/docs/hub.html" 2>/dev/null | head -1; }

# The name is taken from display_name at all, i.e. this case is exercising the
# escaper rather than passing on a page titled "escape".
if grep -q 'P&amp;G' "$ESC/docs/hub.html" 2>/dev/null; then
  ok "precondition: display_name titles the page"
else
  bad "precondition: display_name titles the page" "title is '$(esc_title)'"
fi
# A prefix match, not an equality: the title ends with the variant label
# ("Local" / "Live"), which this case is not about. The NAME's bytes are
# pinned exactly, which is the whole point.
_esc_title="$(esc_title)"
case "$_esc_title" in
  "P&amp;G &lt;Thailand&gt; Ltd"*) ok "the <title> carries the escaped name" ;;
  *) bad "the <title> carries the escaped name" "title is '$_esc_title'" ;;
esac
# The defect signatures, named literally: each is what a bare `&` produced, and
# each would otherwise sit in a well-formed-looking page nobody re-reads.
for _bad_sig in '<lt;' '>gt;' '"quot;'; do
  if grep -qF "$_bad_sig" "$ESC/docs/hub.html" 2>/dev/null; then
    bad "no '$_bad_sig' on the page (bare & in the replacement)" \
        "$(grep -oF -m1 "$_bad_sig" "$ESC/docs/hub.html")"
  else
    ok "no '$_bad_sig' on the page (bare & in the replacement)"
  fi
done

# All four passes, including the `"` one that display_name cannot carry through
# the generator's own `"([^"]+)"` capture. The function is lifted out of the
# script rather than reimplemented here, so this cannot pass against a version
# of it that no longer exists.
ESCFN="$(sed -n '/^_html_escape_var()/,/^}/p' "$SRC")"
if [ -n "$ESCFN" ]; then
  ok "precondition: _html_escape_var was found in the generator"
  # Already-escaped input goes in too: `&amp;` must become `&amp;amp;` exactly
  # once, which is what pins "escape & first" as well as the `\&`.
  eq "all four entities, applied once each" \
     'P&amp;G &lt;v&gt; &quot;x&quot; &amp;amp;' \
     "$(ESCFN="$ESCFN" ESCIN='P&G <v> "x" &amp;' bash -c 'eval "$ESCFN"; v=$ESCIN; _html_escape_var v; printf "%s" "$v"')"
else
  bad "precondition: _html_escape_var was found in the generator" \
      "the escaper was renamed or removed - this section tests nothing"
fi

echo
echo "[hub-test] the generator reads no stdin, so it cannot block on one"
# Rule 13 has this script run after every build, from a terminal and from CI,
# and nothing here wants input. A child that reads the script's OWN stdin is
# invisible until stdin is an open pipe with nobody writing to it -- an
# interactive Git Bash, a CI step with a tty -- and then it waits forever with
# no error and no output, leaving the hub half-written or untouched.
#
# This generator had exactly one such construct: its escaper read stdin through
# `s=$(cat)`. Both call sites were pipelines, which hand the child the pipe
# rather than the script's stdin, so it could not block -- but the first
# non-pipeline call would have, and an escaper is the kind of helper a later
# change calls directly. It now takes a variable. Every `while read` loop here
# already supplies its own input (`<<<` or `< <(...)`), so with that gone
# nothing in the script can touch stdin, which is the property pinned below.
#
# No `</dev/null` is added to the script for this. Measured on NUC11 (Git Bash,
# bash 5.3.9) 2026-11-28: wall-clock >> CPU is the ORDINARY profile of
# fork-heavy work under the MSYS fork emulation (~225 ms per fork, on runs that
# all finish), so it is not evidence of a blocked read, and the stdin source
# made no measurable difference to it. "Nothing reads stdin" is checkable;
# "every caller remembered a redirect" is not.
SIH="$WORK/stdin-hub"
mkdir -p "$SIH/docs"
cp "$SRC" "$SIH/generate-hub-page.sh"
printf '<html><head><title>D</title></head><body>Generated 2026-01-01</body></html>\n' > "$SIH/docs/dash.html"
printf '%s\n' '{"project":"demo","hub":{"live":{"enabled":false}}}' > "$SIH/hub.config.json"

hub_stdin_gen() { ( cd "$SIH" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 ); }

# (1) Nothing CONSUMES stdin: the sentinel survives iff no child read it. True
#     whatever stdin is, and it needs no timeout -- a reader on a regular file
#     gets the bytes at once.
printf 'SENTINEL\n' > "$WORK/hub-stdin.in"
_sh_rc=0
{
  hub_stdin_gen || _sh_rc=$?
  IFS= read -r _sh_left || _sh_left="<CONSUMED>"
} < "$WORK/hub-stdin.in"
eq "exits 0 with a file on stdin" "0"        "$_sh_rc"
eq "leaves stdin unread"          "SENTINEL" "${_sh_left:-<EMPTY>}"
if [ -f "$SIH/docs/hub.html" ]; then
  ok "wrote the page with a file on stdin"
else
  bad "wrote the page with a file on stdin" "docs/hub.html is missing"
fi

# (2) The sentinel method can actually SEE a stdin reader. Without this, (1)
#     would pass just as happily against a generator that reads stdin and was
#     handed an empty one -- i.e. it would be testing nothing.
printf '#!/usr/bin/env bash\ns=$(cat)\nprintf "%%s" "$s" >/dev/null\n' > "$WORK/hub-stdin-reader.sh"
{
  bash "$WORK/hub-stdin-reader.sh" >/dev/null 2>&1 || true
  IFS= read -r _sh_probe || _sh_probe="<CONSUMED>"
} < "$WORK/hub-stdin.in"
if [ "$_sh_probe" != "SENTINEL" ]; then
  ok "precondition: the sentinel method detects a stdin reader"
else
  bad "precondition: the sentinel method detects a stdin reader" \
      "a script doing s=\$(cat) left the sentinel in place - this section would pass without testing anything"
fi

# (3) It finishes when stdin is a pipe that is open and will never deliver data,
#     which is what a terminal looks like to a child that reads it. A FIFO held
#     open read-write on fd 9 is that pipe and leaves no process behind, unlike
#     `< <(sleep N)`. A reintroduced blocking read turns this into a timeout.
_sh_fifo="$WORK/hub-stdin.fifo"
_sh_pipe_rc=0
if mkfifo "$_sh_fifo" 2>/dev/null; then
  ( exec 9<>"$_sh_fifo"
    cd "$SIH" && timeout 90 env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 <&9 ) \
    || _sh_pipe_rc=$?
else
  ( cd "$SIH" && timeout 90 env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 < <(sleep 120) ) \
    || _sh_pipe_rc=$?
fi
case "$_sh_pipe_rc" in
  0)   ok "exits 0 with a never-closing pipe on stdin" ;;
  124) bad "exits 0 with a never-closing pipe on stdin" \
           "timed out - something in the generator is reading stdin and waiting for input" ;;
  *)   bad "exits 0 with a never-closing pipe on stdin" "rc=$_sh_pipe_rc" ;;
esac

# (4) It finishes with no stdin at all. A read then fails with EBADF instead of
#     waiting, which separates "reads stdin" from "needs stdin": a required read
#     fails here even where (3) cannot hang.
_sh_closed_rc=0
( cd "$SIH" && timeout 90 env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 <&- ) \
  || _sh_closed_rc=$?
eq "exits 0 with stdin closed" "0" "$_sh_closed_rc"

echo "[hub-test] an extra_links path with a leading slash joins without a double slash"
# Fleet configs write repo-relative paths as "/docs/x.html". Joined as written,
# the local hub (prefix "../") emitted "..//docs/x.html" and the live hub
# (prefix "<base>/") "<base>//docs/x.html".
SLASH="$WORK/extra-slash"
mkdir -p "$SLASH/docs"
cp "$SRC" "$SLASH/generate-hub-page.sh"
printf '%s
' '{"project":"demo","LIVE_URL_BASE":"https://gateway.goco.bz/demo","hub":{"live":{"enabled":true},"extra_links":[{"label":"Slash","path":"/docs/x.html"},{"label":"Plain","path":"docs/y.html"}]}}' > "$SLASH/hub.config.json"
( cd "$SLASH" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 )
for want in 'hub.html|href="../docs/x.html"' 'hub.html|href="../docs/y.html"'             'hub.html|<code>/docs/x.html</code>'             'hub.live.html|href="https://gateway.goco.bz/demo/docs/x.html"'             'hub.live.html|href="https://gateway.goco.bz/demo/docs/y.html"'; do
  page="${want%%|*}" needle="${want#*|}"
  grep -qF "$needle" "$SLASH/docs/$page" 2>/dev/null && ok "$page: $needle" || bad "$page: $needle" "missing"
done
for page in hub.html hub.live.html; do
  grep -qE 'href="[^"]*[^:]//docs/' "$SLASH/docs/$page" 2>/dev/null     && bad "$page: no double slash before docs/" "$(grep -oE 'href="[^"]*//docs/[^"]*"' "$SLASH/docs/$page" | head -1)"     || ok "$page: no double slash before docs/"
done

echo "[hub-test] page text that starts with '/' reaches the hub unchanged (v7.8.9)"
# Git Bash rewrites any argument or environment value that LOOKS like a POSIX
# path when it hands it to a native Windows program. A generator that passes a
# <title> to python as `HUB_RAW="$title"` gets "/our-projects review" back as
# "C:/Program Files/Git/our-projects review". leka-website committed exactly
# that (gocorp1/leka-website#327): CI on Linux regenerated the real title and
# reported the hub stale, while a Windows verify matched its own mangled output.
# Titles must stay inside python (build_page_index reads them there). This case
# can only fail on Git Bash; on Linux there is no conversion and it passes.
# The three shapes: a leading '/', a POSIX path list, and an extra_links label.
MSYSP="$WORK/msys-title"
mkdir -p "$MSYSP/docs/reports"
cp "$SRC" "$MSYSP/generate-hub-page.sh"
printf '<html><head><title>/our-projects review — Leka Studio</title></head><body>Generated 2026-01-02</body></html>\n' > "$MSYSP/docs/reports/slash.html"
printf '<html><head><title>/a:/b list</title></head><body>Generated 2026-01-03</body></html>\n' > "$MSYSP/docs/reports/colon.html"
printf '%s\n' '{"project":"demo","hub":{"live":{"enabled":false},"extra_links":[{"label":"/live route","path":"docs/z.html"}]}}' > "$MSYSP/hub.config.json"
( cd "$MSYSP" && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 )
for needle in '>/our-projects review — Leka Studio</a>' '>/a:/b list</a>' '>/live route</a>'; do
  grep -qF "$needle" "$MSYSP/docs/hub.html" 2>/dev/null && ok "hub.html: $needle" \
    || bad "hub.html: $needle" "$(grep -o '<a href="[^"]*">[^<]*</a>' "$MSYSP/docs/hub.html" 2>/dev/null | grep -v 'href="http' | tr '\n' ' ' | head -c 400)"
done

echo "[hub-test] a run starts a fixed, small number of processes (v7.7.7)"
# A process costs ~0.1 s on an idle Windows box under Git Bash and over 1 s on a
# loaded one. Until v7.7.7 a hub run started ~25 python interpreters (the config
# read was seven, the two row builders, two extra-links passes, an mtime_of per
# essentials file) and ~25 `cat`s (two per section_block), which measured
# 196 s for leka-quotations on NCORE100. A timing assertion would be flaky, so
# count: every external command the generator could reach is shimmed to log
# its call. The fixture is the expensive shape -- live hub on, extra_links,
# overrides, a PROJECT_INDEX with Live URLs and Relationships, every essentials
# file, docs/architecture.html -- with every page carrying a "Generated:" date,
# so the per-page `git log` (which is per undated page, on purpose; see
# resolve_missing_dates) does not enter the count.
HSHIM="$WORK/shim-count"; HCOUNTS="$WORK/counts"
mkdir -p "$HSHIM" "$HCOUNTS"
for c in git python python3 py cat grep sed awk head tail sort find date mktemp cygpath dirname basename mkdir rm wc tr cut uniq; do
  real=$(command -v "$c" 2>/dev/null) || continue
  case "$real" in /*|[A-Za-z]:*) ;; *) continue ;; esac   # builtins/functions: nothing to shim
  printf '#!/usr/bin/env bash\necho %s >> "$HUB_COUNT_FILE"\nexec "%s" "$@"\n' "$c" "$real" > "$HSHIM/$c"
  chmod +x "$HSHIM/$c"
done
hub_fork_project() { # hub_fork_project <name> <n-pages> -> project dir
  local p="$WORK/$1" i
  mkdir -p "$p/docs/reports" "$p/docs/dashboards" "$p/docs/specs"
  cp "$SRC" "$p/generate-hub-page.sh"
  printf '%s\n' '{"project":"forks","LIVE_URL_BASE":"https://gateway.goco.bz/forks","hub":{"live":{"enabled":true},"extra_links":[{"label":"Sheet","url":"https://example.com/s"},{"label":"Spec","path":"docs/specs/a.html"}],"classification_overrides":{"docs/specs/":"reports"}}}' > "$p/hub.config.json"
  printf '# Index\n\n## User-Facing Dashboards & URLs\n- **Hub:** https://gateway.goco.bz/forks/\n\n## Relationships\n- **Depends on:** go-access-gateway\n' > "$p/PROJECT_INDEX.md"
  printf '# Build log\n\n## v1.0.0 — 2026-01-01\n- first\n' > "$p/BUILD_LOG.md"
  printf '# Security\n\nLast updated: 2026-01-02\n' > "$p/SECURITY.md"
  printf '# Collaborators\n\nLast updated: 2026-01-03\n' > "$p/COLLABORATORS.md"
  printf '<html><head><title>Architecture</title></head><body>Generated: 2026-01-04</body></html>\n' > "$p/docs/architecture.html"
  printf '<html><head><title>Spec</title></head><body>Generated: 2026-01-05</body></html>\n' > "$p/docs/specs/a.html"
  for i in $(seq 1 "$2"); do
    printf '<html><head><title>Report %s</title></head><body>Generated: 2026-02-%02d</body></html>\n' "$i" $((i % 28 + 1)) > "$p/docs/reports/r$i.html"
    printf '<html><head><title>Board %s</title></head><body>Generated: 2026-03-%02d</body></html>\n' "$i" $((i % 28 + 1)) > "$p/docs/dashboards/d$i.html"
  done
  git -C "$p" init -q
  git -C "$p" remote add origin git@github.com:eukrit/forks.git
  git -C "$p" add -A
  git -C "$p" -c user.name=t -c user.email=t@t commit -qm init
  echo "$p"
}
hub_calls_for() { # hub_calls_for <n-pages> -> count file
  local p f="$HCOUNTS/$1"
  p="$(hub_fork_project "forks$1" "$1")"
  : > "$f"
  ( cd "$p" && export HUB_COUNT_FILE="$f" PATH="$HSHIM:$PATH" \
      && env GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>&1 ) \
    || bad "generator exited non-zero on the $1-page fork fixture"
  [ -s "$p/docs/hub.live.html" ] || bad "the $1-page fork fixture wrote no hub.live.html" "the count below would not cover the live pass"
  echo "$f"
}
hf_small=$(hub_calls_for 2)
hf_large=$(hub_calls_for 30)
hf_n=$(wc -l < "$hf_small" | tr -d ' ')
if [ "${hf_n:-0}" -gt 0 ]; then
  ok "precondition: the shims intercept the generator's calls ($hf_n)"
else
  bad "precondition: the shims intercept the generator's calls" \
      "0 calls logged - this section would pass without testing anything"
fi
eq "60 pages start no more processes than 4" "$hf_n" "$(wc -l < "$hf_large" | tr -d ' ')"
# Three interpreters: the hub.config.json read, the page index (which also builds
# the Live URL, Related and extra-link rows and dates the essentials), and ONE
# `-c 'import json'` probe. The probe exists because `command -v python3` can
# resolve to the Windows Store stub, which is on PATH but runs nothing (v7.8.22,
# tests/python-probe-test.sh); it costs one start PER RUN, not per page, which is
# what this budget is really defending. A machine whose python3 is that stub pays
# one more as the loop falls through to `python`.
hf_py=$(grep -cxE 'python3?|py' "$hf_small")
if [ "${hf_py:-99}" -le 4 ]; then
  ok "a run starts python at most four times, probe included ($hf_py)"
else
  bad "a run starts python at most four times, probe included" "started $hf_py"
fi
# Named individually: the heredocs are read by `read`, the architecture filter
# runs in emit_row, and REPO_URL is rewritten by parameter expansion.
for gone in cat grep sed; do
  if grep -qx "$gone" "$hf_small"; then
    bad "a run starts no $gone" "$(grep -cx "$gone" "$hf_small") call(s) logged"
  else
    ok "a run starts no $gone"
  fi
done
# What is left: mktemp, find, sort, cygpath (Windows only), the two pythons and
# git (rev-parse, ls-files, config, log for the BUILD_LOG blob ref). A ceiling,
# not an exact number -- git's own call count is not this test's business -- with
# headroom for one legitimate new call, far below the ~50 that this caught.
# Raised 16 -> 18 in v7.8.22 for the interpreter probe (see the python budget
# above): one `-c 'import json'`, two where python3 is the Windows Store stub.
if [ "${hf_n:-99}" -le 18 ]; then
  ok "a run starts at most 18 processes ($hf_n)"
else
  bad "a run starts at most 18 processes" "started $hf_n: $(sort "$hf_small" | uniq -c | sort -rn | tr -s ' \n' ' ')"
fi

# ---- Undated pages: the git-log fallback (v7.8.15) --------------------------
# A page with no in-content date is dated by its last commit (`git log -1`, as a
# UTC date since the TZ fix -- see the next section). Two ways
# that went wrong in leka-projects, each leaving a PR whose hub CI called stale:
# a transient git failure (empty output, exit 0) fell through to `date -r` and
# stamped the clone date; and a page edited but not yet committed got its
# PREVIOUS commit's date, which the commit then made stale.
UND="$WORK/undated"
mkdir -p "$UND/docs/reports"
cp "$SRC" "$UND/generate-hub-page.sh"
printf '<html><head><title>Undated</title></head><body>no stamp</body></html>\n' > "$UND/docs/reports/undated.html"
printf '%s\n' '{"project":"undated","hub":{"live":{"enabled":false}}}' > "$UND/hub.config.json"
git -C "$UND" init -q
git -C "$UND" -c core.autocrlf=false add -A
GIT_AUTHOR_DATE="2026-01-05T12:00:00" GIT_COMMITTER_DATE="2026-01-05T12:00:00" \
  git -C "$UND" -c user.name=t -c user.email=t@t commit -qm init
UND_SHIM="$WORK/shim-gitlog"; mkdir -p "$UND_SHIM"
UND_REAL_GIT=$(command -v git)
# Fails the first N `--format=%cd` calls (N read from $HUB_GITLOG_FAILS) the way
# a failed fork looked from inside $(...): no output, exit 0.
cat > "$UND_SHIM/git" <<SHIM
#!/usr/bin/env bash
case " \$* " in *" --format=%cd "*)
  n=\$(cat "\$HUB_GITLOG_FAILS" 2>/dev/null || echo 0)
  if [ "\$n" -gt 0 ]; then echo \$((n - 1)) > "\$HUB_GITLOG_FAILS"; exit 0; fi ;;
esac
exec "$UND_REAL_GIT" "\$@"
SHIM
chmod +x "$UND_SHIM/git"
und_date() { grep -F 'reports/undated.html' "$UND/docs/hub.html" 2>/dev/null | grep -oE '<td>[0-9]{4}-[0-9]{2}-[0-9]{2}</td></tr>' | grep -oE '[0-9-]{10}' | head -1; }
und_gen() { # und_gen <failures to inject> -> generator exit code
  local rc=0
  echo "$1" > "$WORK/gitlog-fails"
  ( cd "$UND" && env GIT_CEILING_DIRECTORIES="$WORK" HUB_GITLOG_FAILS="$WORK/gitlog-fails" PATH="$UND_SHIM:$PATH" \
      bash generate-hub-page.sh >/dev/null 2>"$WORK/undated.err" ) || rc=$?
  return $rc
}
und_gen 0; eq "an undated page takes its commit date" "2026-01-05" "$(und_date)"
und_gen 1; eq "one failed git log is retried, not replaced by the file's mtime" "2026-01-05" "$(und_date)"
cp "$UND/docs/hub.html" "$WORK/undated-hub.before"
if und_gen 9; then
  bad "a git log that keeps failing on a tracked page fails the run" "exited 0; row dated $(und_date)"
else
  ok "a git log that keeps failing on a tracked page fails the run"
fi
if cmp -s "$WORK/undated-hub.before" "$UND/docs/hub.html"; then
  ok "...and leaves the committed hub alone"
else
  bad "...and leaves the committed hub alone" "row dated $(und_date)"
fi
printf '<p>edited</p>\n' >> "$UND/docs/reports/undated.html"
und_gen 0; eq "an undated page with uncommitted changes is dated today (UTC)" "$(TZ=UTC0 date +%Y-%m-%d)" "$(und_date)"

# ---- Timezone and run-day independence (hub TZ fix) -------------------------
# The same commit regenerated on NUC11 (ICT, +07:00) and in CI (UTC) gave a
# different docs/hub.html (leka-projects, 2026-12-15), and docs-regen.yml opened
# a fix PR after nearly every merge. Two leaks: `--format=%cs` printed a commit
# date in the COMMITTER's offset, and "Generated <date>" was the wall clock.
# Fixture: an undated page committed at 03:00 ICT on 2026-01-05, which is
# 20:00 UTC on 2026-01-04, beside a page stamped 2026-01-03.
TZP="$WORK/tz"
mkdir -p "$TZP/docs/reports"
cp "$SRC" "$TZP/generate-hub-page.sh"
printf '<html><head><title>Undated</title></head><body>no stamp</body></html>\n' > "$TZP/docs/reports/undated.html"
printf '<html><head><title>Dated</title></head><body>Generated 2026-01-03</body></html>\n' > "$TZP/docs/reports/dated.html"
printf '%s\n' '{"project":"tz","hub":{"live":{"enabled":false}}}' > "$TZP/hub.config.json"
git -C "$TZP" init -q
git -C "$TZP" -c core.autocrlf=false add -A
GIT_AUTHOR_DATE="2026-01-05T03:00:00+07:00" GIT_COMMITTER_DATE="2026-01-05T03:00:00+07:00" \
  git -C "$TZP" -c user.name=t -c user.email=t@t commit -qm init
tz_gen() { ( cd "$TZP" && env TZ="$1" GIT_CEILING_DIRECTORIES="$WORK" bash generate-hub-page.sh >/dev/null 2>"$WORK/tz.err" ) && cp "$TZP/docs/hub.html" "$WORK/hub.$2.html"; }
if tz_gen UTC utc && tz_gen Asia/Bangkok ict && tz_gen America/Los_Angeles lax; then
  if cmp -s "$WORK/hub.utc.html" "$WORK/hub.ict.html" && cmp -s "$WORK/hub.utc.html" "$WORK/hub.lax.html"; then
    ok "TZ=UTC, TZ=Asia/Bangkok and TZ=America/Los_Angeles give a byte-identical hub"
  else
    bad "TZ=UTC, TZ=Asia/Bangkok and TZ=America/Los_Angeles give a byte-identical hub" "$(diff "$WORK/hub.utc.html" "$WORK/hub.ict.html" | head -6 | tr '\n' ' ')"
  fi
  eq "an undated page is dated by its commit's UTC date, not the committer's" "2026-01-04" \
    "$(grep -F 'reports/undated.html' "$WORK/hub.ict.html" | grep -oE '<td>[0-9]{4}-[0-9]{2}-[0-9]{2}</td></tr>' | grep -oE '[0-9-]{10}' | head -1)"
  eq "\"Generated\" is the newest listed date, not the day the generator ran" "2026-01-04" \
    "$(grep -oE 'Generated [0-9]{4}-[0-9]{2}-[0-9]{2}' "$WORK/hub.ict.html" | head -1 | cut -c11-)"
else
  bad "the generator runs under TZ=UTC, Asia/Bangkok and America/Los_Angeles" "$(head -5 "$WORK/tz.err" | tr '\n' ' ')"
fi

echo
echo "[hub-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
