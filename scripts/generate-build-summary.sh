#!/bin/bash
# generate-build-summary.sh — Regenerate build-summary.html from BUILD_LOG.md (or CHANGELOG.md)
# Called from verify.sh after tests pass. Idempotent.
#
# Usage: ./generate-build-summary.sh [PROJECT_PATH]
#   Defaults to current directory.

set -e

# `$(dirname)` + `$(basename)` cost two forks before this script has read
# anything, and every other fixed fork in the preamble below is gone -- but
# these two stay. A pure-bash `${_self_src##*/}` split was tried and reverted:
# MSYS basename/dirname treat BOTH `/` and `\` as separators, and this script is
# handed a native `C:\...\<name>.sh` whenever a Windows caller invokes it (the
# generator-footer pytest suites do exactly that), which a `/`-only split leaves
# whole -- so the footer published the caller's absolute temp path instead of
# `scripts/<name>.sh`. Caught by tests/test_*_footer_generator_path.py, 9 cases.
# The `cd ... && pwd -P` subshell is separate and necessary: it is the only thing
# here that canonicalises a symlinked or differently-spelled path, which the
# GENERATOR_PATH comparison further down compares against `pwd -P`.
_self_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P || true)
_self_name=$(basename "${BASH_SOURCE[0]}")

PROJECT_PATH="${1:-$PWD}"
cd "$PROJECT_PATH"

# ---- HTML escaping ----------------------------------------------------------
# Two values reaching this page are free-form human-authored text, so both can
# legitimately contain markup and neither may be interpolated raw:
#   * the summary cell — prose lifted verbatim out of the log. playground-rope's
#     v0.5.2 entry discusses the `<title>`/`<h1>` of a generated page; emitted
#     raw, that `<title>` start tag puts an HTML5 parser into RCDATA until a
#     `</title>` that never arrives, so every row below it is swallowed (12 rows
#     in the file, 5 rendered). lxml recovers and hides this — html.parser and
#     real browsers do not.
#   * the project name — hub.config.json `display_name` is the one resolution
#     layer allowed spaces and punctuation, and nist-case sets it to
#     "NIST Case (P&G v. NIST International School)". That bare `&` is an
#     invalid entity reference.
# Escape `&` first, or the entities the later expressions emit get double-escaped.
# Ported from playground-rope (BUILD_LOG v0.6.1), which hit the summary case first.
#
# There is ONE implementation, `_html_escape_var` below, and it takes a variable
# rather than stdin. The `sed` filter this replaced was the last construct in
# either shared generator that could read the script's own stdin: harmless while
# every call site was a pipeline, and a forever-hang with no output the first
# time somebody called it without one. The same change took two forks out of
# every run. tests/generate-build-summary-test.sh pins both properties.

# ---- The per-entry hot path forks NOTHING ------------------------------------
# Every `$(...)` and every pipeline stage is a fork, and a fork costs tens to
# ~140 ms under Git Bash on Windows. The per-entry work used to fork ~6 times
# (echo | sed | _truncate_utf8 | _html_escape for the summary, printf | sed and
# printf | grep x3 for the declared outcome, echo | grep for the fallback,
# $(printf) for the row), so the cost grew with the log: tensile-projects'
# 317-entry log went from 6.6 s to 86.5 s when it adopted this generator, and
# the same shape had earlier reached 429 s at 260 entries there (its #246).
# The in-place `_var` twins below, bash regex matching and `printf -v` do the
# same work with no child process, so the run time no longer scales with forks.
# tests/generate-build-summary-test.sh counts sed/grep calls to keep it that way.
# Ported back from tensile-projects (PR #316), which carried the fork-free loop.
#
# Requires bash >= 4.3 (namerefs). Git Bash, the CI image and Cloud Build all
# ship 5.x.

# HTML-escape a variable in place. Escapes in a fixed order -- & first, or the
# entities the < and > passes introduce get re-escaped. Starts no child process
# and reads no stdin, which is why it is the only escaper here (see above).
_html_escape_var() {
  local -n __he_ref=$1
  # Every local is __he_-prefixed on purpose. A nameref resolves in the
  # function's OWN scope, so `local s` here would shadow a caller that passed a
  # variable named `s` -- the write would land on the local and the caller would
  # see nothing change, silently.
  local __he_s=$__he_ref
  # The \& are load-bearing: in a ${var//pat/rep} replacement bash 5.2 expands a
  # BARE `&` to THE MATCHED TEXT (same rule as sed), so `&lt;` would yield
  # `<lt;`. `&amp;` would survive unescaped only because the match there IS `&`.
  __he_s=${__he_s//&/\&amp;}
  __he_s=${__he_s//</\&lt;}
  __he_s=${__he_s//>/\&gt;}
  __he_ref=$__he_s
}

# ---- UTF-8-safe truncation --------------------------------------------------
# The summary budget is a BYTE budget (it was `head -c 200`), and a byte cut can
# land inside a multi-byte character — leaving a partial sequence in a page that
# declares `<meta charset="utf-8">`. leka-projects' BUILD_LOG is partly Thai
# (U+0E00-U+0E7F, three bytes each, leading 0xE0); its page failed strict UTF-8
# decoding at byte 14421 on `\x97\xe0</`, a 3-byte sequence cut after one byte.
# Pre-dates the v5.3.68 escaping change — the pre-v5.3.68 script fails the same
# way on the same log, at 14409 (the offset differs only because escaping
# lengthened earlier text).
#
# Truncating to 200 *characters* instead is not portable: bash counts characters
# only under a UTF-8 locale, and this script does not assume one (see SEP below).
# Git Bash here runs LANG=en_US.UTF-8 while Cloud Build does not, so `${s:0:200}`
# alone would truncate the same log differently on the two — the cross-platform
# split that the CRLF strip further down exists to prevent. So keep the budget in
# bytes and drop the trailing sequence only when the cut left it incomplete.
#
# `local LC_ALL=C` pins byte semantics for ${#s} and ${s:i:n} whatever the caller
# has set; it is not exported, and this function starts no child process, so
# nothing else in the script sees it. Verified byte-identical output under
# en_US.UTF-8, C.UTF-8, LC_ALL=C and an unset locale.
#
# Pure bash on purpose: nothing new has to exist in both Git Bash and the Cloud
# Build image. (`iconv -c -f UTF-8 -t UTF-8` was the alternative; besides the
# dependency, GNU iconv treats an *incomplete* sequence at end-of-input as a
# separate error from an invalid one, which `-c` does not suppress.)
#
# In place: it takes and returns a VARIABLE rather than filtering stdin, so the
# hot path forks nothing (see "The per-entry hot path" above). It was a filter
# fed by `echo "$line" | ...`, which slurped echo's trailing newline into $s, so
# its budget test was effectively `len(line)+1 > max`; this one tests
# `len(line) > max`. They differ only at exactly `max` bytes, where the filter
# cut the line to `max` bytes -- i.e. to itself -- and this leaves it alone.
_truncate_utf8_var() {
  local -n __tu_ref=$1
  local LC_ALL=C
  # __tu_-prefixed for the same nameref-shadowing reason as _html_escape_var.
  local __tu_max=$2 __tu_s __tu_n=1 __tu_b __tu_need
  __tu_s=$__tu_ref
  [ "${#__tu_s}" -le "$__tu_max" ] && return 0
  __tu_s=${__tu_s:0:$__tu_max}
  # Walk back from the cut over continuation bytes (0x80-0xBF) to the lead byte
  # of the sequence the cut landed in. A UTF-8 sequence is at most 4 bytes, so a
  # lead byte is at most 3 continuations back; valid input always breaks out
  # below. Input that does not (5+ trailing continuation bytes) was not UTF-8 to
  # begin with, and is passed through exactly as the old `head -c` left it.
  while [ "$__tu_n" -le 4 ]; do
    printf -v __tu_b '%d' "'${__tu_s: -__tu_n:1}"
    if [ "$__tu_b" -lt 128 ]; then
      break                                       # ASCII byte — the cut split nothing
    elif [ "$__tu_b" -ge 192 ]; then              # lead byte, n bytes of it survived
      if   [ "$__tu_b" -ge 240 ]; then __tu_need=4   # 0xF0-0xF7 -> 4-byte sequence
      elif [ "$__tu_b" -ge 224 ]; then __tu_need=3   # 0xE0-0xEF -> 3-byte sequence
      else                             __tu_need=2   # 0xC0-0xDF -> 2-byte sequence
      fi
      # incomplete — drop the stub
      [ "$__tu_n" -lt "$__tu_need" ] && __tu_s=${__tu_s:0:$((__tu_max - __tu_n))}
      break
    fi
    __tu_n=$((__tu_n + 1))                        # continuation byte — keep walking
  done
  __tu_ref=$__tu_s
}

# ---- The fixed preamble forks nothing it can help ----------------------------
# The per-entry loop stopped forking at v6.10.4 (above), which left the FIXED
# cost as the whole of the run: measured over eight real workspace logs on this
# machine, a run started 17-25 external processes before and after the loop and
# none inside it, so a 67-entry log cost about as long as a 256-entry one and
# effectively all of it was fork overhead. Those processes were 7x sed, 6x head,
# 3x basename, 1x dirname, 1x date and 1x wc; the two helpers below plus
# `printf '%(...)T'` and a bash line count remove 17 of them. What is left is
# 3 git calls, the `$(dirname)`/`$(basename)` pair above that resolves this
# script's own path (reverted on purpose -- see the note there) and one mkdir --
# git cannot be done in bash. The two page heredocs were a `cat` each until
# v7.7.7; they are now read by the `read` builtin and written with printf (see
# the heredoc-window note at the bottom: the split into two small heredocs
# around a printf of $ROWS is unchanged, only what reads them is).
# tests/generate-build-summary-test.sh counts the calls and pins the ceiling.

# basename(1) in bash, in place. Strips trailing slashes, then takes the last
# component; "/" stays "/", and a path with no slash is itself.
_basename_var() {
  local -n __bn_ref=$1
  # __bn_-prefixed for the same nameref-shadowing reason as _html_escape_var.
  local __bn_p=$2
  while [ "${#__bn_p}" -gt 1 ] && [ "${__bn_p%/}" != "$__bn_p" ]; do __bn_p=${__bn_p%/}; done
  case $__bn_p in
    /)   __bn_ref=/ ;;
    */*) __bn_ref=${__bn_p##*/} ;;
    *)   __bn_ref=$__bn_p ;;
  esac
}

# Capture group 1 of <ere> on the first matching line of <file>, in place. This
# is the `sed -nE 's/.../\1/p' FILE | head -1` pair the ladder below used seven
# times -- two forks each. Three properties are preserved deliberately, because
# the resolved name titles a committed, gateway-served page and the CI
# hub-freshness gate diffs it:
#   * the FIRST matching line wins, which is what `| head -1` did (sed printed
#     one line per match, and head took the first);
#   * each caller's pattern keeps its leading `.*`, so where a line carries the
#     key twice the LAST occurrence is captured. POSIX ERE is leftmost-longest
#     and bash's =~ is a POSIX ERE, so the greedy prefix lands on the same
#     occurrence sed's did. sed's trailing `.*` is dropped: it only deleted the
#     rest of the line for the substitution and cannot move group 1.
#   * the CR of a CRLF config file is stripped, which sed's trailing `.*`
#     absorbed into the discarded remainder. Without this a Windows checkout
#     would resolve a name ending in \r (the same cross-platform split the log
#     loop's CR strip exists to prevent).
# A missing file yields "", which `_name_ok` rejects, so the ladder falls through
# exactly as it did when sed exited 2 into `|| true`.
_json_field_var() {
  local -n __jf_ref=$1
  local __jf_file=$2 __jf_re=$3 __jf_line
  __jf_ref=""
  [ -f "$__jf_file" ] || return 0
  # `|| [ -n "$__jf_line" ]` so a final line with no trailing newline is still
  # read -- sed processes it, and some generated configs end that way.
  while IFS= read -r __jf_line || [ -n "$__jf_line" ]; do
    __jf_line=${__jf_line%$'\r'}
    if [[ $__jf_line =~ $__jf_re ]]; then
      __jf_ref=${BASH_REMATCH[1]}
      return 0
    fi
  done < "$__jf_file"
  return 0
}

# ---- Canonical project name (Rule 13) ---------------------------------------
# The folder basename is WRONG inside git worktrees (.claude/worktrees/<slug>)
# and renamed checkouts: the worktree slug leaks into the committed pages the
# gateway serves and trips the CI hub-freshness gate (leka-fence PR #13,
# data-communications PR #115). Resolve through layers, each overriding the
# previous only when it yields a usable value:
#   1. folder basename                        — last resort
#   2. main checkout name via --git-common-dir — fixes worktrees
#   3. repo name from the `origin` remote      — fixes renamed checkouts, and
#                                                matches the folder<->repo map
#                                                in the root CLAUDE.md
#   4. package.json "name"                     — Node projects
#   5. manifest(.example).json "project_name"
#   6. hub.config.json "project", else gateway.project_id — the gateway slug
#   7. hub.config.json "display_name" — an explicit human-readable title, and
#      the only layer allowed to contain spaces/punctuation. Six projects set it
#      (e.g. "Tensile Technic Calculators", "Playground Rope (Polyfix Catalog)");
#      cabinetry had grown a bespoke post-resolution override for exactly this,
#      and without this layer its architecture page said "cabinetry" while its
#      other two said "Cabinetry".
# A fleet scan over 74 workspace projects resolves 70 to exactly their repo
# name; the rest come from deliberate config (a gateway slug or an npm package
# name) and are left alone.
_name_ok() {
  # Reject scaffolding artifacts rather than let them title a page:
  # unsubstituted {{...}} / [PROJECT_NAME] placeholders, and the read-only
  # template identity. Rule 0 — goco-project-template is never a project name;
  # it had leaked into eukrit-expenses' package.json and would otherwise have
  # outranked that repo's own remote here.
  case "$1" in
    ''|*'{{'*|*'[PROJECT_NAME]'*|goco-project-template) return 1 ;;
  esac
  return 0
}

_basename_var PROJECT_NAME "$PROJECT_PATH"

# (2) In the main checkout --git-common-dir is the bare ".git" (no slash), so
# this arm only fires inside a linked worktree.
_gcd=$(git rev-parse --git-common-dir 2>/dev/null || true)
case "$_gcd" in
  */.git) _basename_var PROJECT_NAME "${_gcd%/.git}" ;;
esac

# (3) Handles both https://host/owner/repo(.git) and git@host:owner/repo(.git) —
# basename splits on "/" in either form once the .git suffix is stripped. A
# result still holding ":" or whitespace means the URL had no path to split, so
# keep the previous layer rather than stamping a hostname into the page.
_ru=$(git remote get-url origin 2>/dev/null || true)
if [ -n "$_ru" ]; then
  _basename_var _rn "${_ru%.git}"
  case "$_rn" in *:*|*' '*) _rn="" ;; esac
  if _name_ok "$_rn"; then PROJECT_NAME="$_rn"; fi
fi

# (4) A bash ERE, not `grep -P`: PCRE grep dies under non-UTF8 locales (Git
# Bash), and the old `grep -P ... | head -1 || echo` fallback never fired (the
# pipeline exits with head's status), silently blanking PROJECT_NAME. It was then
# `sed -nE ... | head -1`, which was correct but cost two forks per field; see
# _json_field_var for why its three semantics are preserved exactly.
if [ -f package.json ]; then
  _json_field_var _pn package.json '.*"name"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if _name_ok "$_pn"; then PROJECT_NAME="$_pn"; fi
fi

# (5)
for _mf in manifest.json manifest.example.json; do
  if [ -f "$_mf" ]; then
    _json_field_var _mn "$_mf" '.*"project_name"[[:space:]]*:[[:space:]]*"([^"]+)"'
    if _name_ok "$_mn"; then PROJECT_NAME="$_mn"; break; fi
  fi
done

# (6) Top-level "project" wins; otherwise gateway.project_id, which every
# gateway-registered project carries even when it has no top-level "project"
# and no manifest.json (data-communications is exactly that case). The first
# pattern cannot match "project_id" — the literal quote after `project` differs.
if [ -f hub.config.json ]; then
  _json_field_var _hcn hub.config.json '.*"project"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if ! _name_ok "$_hcn"; then
    _json_field_var _hcn hub.config.json '.*"project_id"[[:space:]]*:[[:space:]]*"([^"]+)"'
  fi
  if _name_ok "$_hcn"; then PROJECT_NAME="$_hcn"; fi

  # (7) display_name outranks every inferred source: it is the one field whose
  # sole purpose is to title these pages, and the only layer allowed to contain
  # spaces and punctuation. Below it, the top-level "title" (two-space indent,
  # never a nested one), as in generate-hub-page.sh (v7.1.1).
  _json_field_var _tn hub.config.json '^  "title"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if _name_ok "$_tn"; then PROJECT_NAME="$_tn"; fi
  _json_field_var _dn hub.config.json '.*"display_name"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if _name_ok "$_dn"; then PROJECT_NAME="$_dn"; fi
fi

# Every consumer below is an HTML sink (<title>, <h1>). Escape once, here, rather
# than at each interpolation — there is no non-HTML use of the name in this script.
_html_escape_var PROJECT_NAME

# Pick the log file
LOG_FILE=""
if [ -f "BUILD_LOG.md" ]; then
  LOG_FILE="BUILD_LOG.md"
elif [ -f "CHANGELOG.md" ]; then
  LOG_FILE="CHANGELOG.md"
else
  echo "[ERROR] No BUILD_LOG.md or CHANGELOG.md found in $PROJECT_PATH" >&2
  exit 1
fi

# Get repo URL + commit
#
# There is deliberately no BRANCH here. It used to be
# `git rev-parse --abbrev-ref HEAD`, rendered as "Branch: <x>" in the meta line,
# which baked whichever branch the generator happened to run on into a COMMITTED,
# gateway-served artifact — so a page merged from `fix/some-thing` advertised a
# branch that squash-merge then deleted. Same defect the hub generator removed
# from its blob permalinks (#88), and the same family as the worktree-slug leak
# the project-name ladder below guards against: an ephemeral checkout's identity
# published as the project's.
#
# Dropped rather than replaced. The hub generator could substitute the literal
# "HEAD" because it needed a URL path segment GitHub resolves server-side; here
# it is prose, and "Branch: HEAD" tells a reader nothing.
#
# That reasoning once ended "the commit link below already identifies the build
# precisely, so the field only added a way to be wrong." The first half was
# false, and for the same reason the branch was dropped: the link named
# `$(git rev-parse HEAD)`, the feature-branch commit the generator ran on, which
# squash-merge replaces with a commit that does not exist yet at generation
# time. No git command can know the final SHA here, so the link was not fixable
# by resolving it differently.
#
# Measured 2026-10-24 over all 150 distinct SHAs ever published in
# eukrit/vendors' committed docs/build-summary.html:
#   72 were on main   - correct (pages regenerated on main, e.g. at --release)
#   64 were off-main but pinned by refs/pull/N/head, which GitHub never deletes
#      - these resolve, but render with a "does not belong to any branch"
#        banner, advertising a build identity main does not contain
#   14 were reachable from neither, and GitHub 404s all 14 (confirmed via
#      `gh api repos/eukrit/vendors/commits/<sha>`) - branches rebased or
#      force-pushed after the page was generated, orphaning the commit
# So the breakage was real but non-deterministic: whether a published link
# worked depended on what happened to the branch afterwards.
#
# Now a repo-level `/commits/HEAD`, the same trick as the hub generator's
# BLOB_REF: GitHub resolves HEAD server-side at click time, so it reads no git
# state, is byte-identical in a clone, a worktree and a fresh actions/checkout,
# and cannot 404 or name a commit main lacks. The precise build identity stays
# available from the version and date beside it and from BUILD_LOG.md; the SHA
# is not rendered, because a SHA that is wrong 52% of the time is worse than no
# SHA.
# The `| sed -E 's|git@github.com:|https://github.com/|; s|\.git$||'` this
# replaced is two parameter expansions: neither sed expression was global, so
# `${v/pat/rep}` (first occurrence) and `${v%.git}` (trailing only) are exact
# equivalents. The git call itself cannot be done in bash and stays.
REPO_URL=$(git config --get remote.origin.url 2>/dev/null || true)
REPO_URL=${REPO_URL/git@github.com:/https://github.com/}
REPO_URL=${REPO_URL%.git}
COMMIT_URL=""
if [ -n "$REPO_URL" ]; then
  COMMIT_URL="$REPO_URL/commits/HEAD"
fi
# BUILD_LOG.md and PROJECT_INDEX.md live at the REPO ROOT, which this page
# cannot reach by a relative href: the page is served from docs/ — and the
# gateway backends serve docs/ ONLY — so href="BUILD_LOG.md" resolved to
# docs/BUILD_LOG.md, which exists in no repo. Broken in a local checkout AND
# live, in every repo, since the first version of this script; found the first
# time the page was committed in a repo whose verify gates page-link
# reachability (leka-standards #78). blob/HEAD/ lets GitHub resolve the default
# branch server-side, so no branch name is baked into the page (see the
# Branch-field note above). Without a remote the old relative hrefs remain —
# wrong, but a link is not worth failing generation over.
LOG_URL="$LOG_FILE"
INDEX_URL="PROJECT_INDEX.md"
if [ -n "$REPO_URL" ]; then
  LOG_URL="$REPO_URL/blob/HEAD/$LOG_FILE"
  INDEX_URL="$REPO_URL/blob/HEAD/PROJECT_INDEX.md"
fi
# `printf '%(fmt)T'` is a bash builtin (4.2+; this script already requires 4.3
# for namerefs) calling the same strftime in the same local timezone as
# `date +%Y-%m-%d`, with no fork. -1 means "now".
printf -v TODAY '%(%Y-%m-%d)T' -1

# ---- Generator path, for the page footer ------------------------------------
# The footer names the script that wrote the page. It was the literal
# "scripts/generate-build-summary.sh", which is false wherever this file is
# vendored at another path — the site-starter family (tensile-technic-website
# and every Trak site) keeps it at scripts/ci/. A repo adopting it under Rule 21
# then had to choose between editing that line, which makes its copy one more
# distinct version of a shared script, and publishing a footer that names a file
# the repo does not have (trakswing-website shipped the second).
#
# So it is derived from where this script actually is, relative to the project.
# The literal remains the fallback for a script that is not inside the project
# it is generating for: publish-generated-hub.sh runs it against a staging copy.
# Both sides come from `pwd -P`, so a symlinked or differently-spelled path to
# the same directory still compares equal.
GENERATOR_PATH="scripts/generate-build-summary.sh"
_proj_dir=$(pwd -P)
case "$_self_dir" in
  "$_proj_dir")   GENERATOR_PATH="$_self_name" ;;
  "$_proj_dir"/*) GENERATOR_PATH="${_self_dir#"$_proj_dir"/}/$_self_name" ;;
esac
_html_escape_var GENERATOR_PATH

# Parse BUILD_LOG.md entries. Each version entry is expected to match:
#   ## [1.4.2] - 2026-04-22 (semver + date)
#   or  ## 1.4.2 - 2026-04-22
#   or  ## v1.4.2 - 2026-04-22
# followed by a summary line and optional bullet lines.
#
# Status comes from the entry's own outcome declaration when it has one, and only
# falls back to sniffing keywords out of the summary prose when it does not. The
# fallback alone was wrong in a specific, common way: an entry whose summary
# *describes the failure it fixed* ("the scan failed on the working tree", "fixed
# a false-failure in verify.sh") tripped /fail/ and rendered a red "failed" badge
# for a build whose own "Outcome: pass" line sat a few lines below, unread.
# Measured across the 44 build logs in this workspace: of 533 entries carrying an
# explicit outcome, 77 in 18 repos got a badge contradicting their own
# declaration — 11 of them red-on-green like the case above. (No entry was ever
# badged green while declaring failure, so this was a noise bug, not a bug that
# hid failures.) Declarations are read as Outcome:/Status:/Result:.

# BUILD_LOG headers separate version and date with an ASCII hyphen, an en dash, an
# em dash, or a pipe. Spelled as an alternation of literals rather than a bracket
# class ([-–—|]) on purpose: with no UTF-8 locale set bash matches bytes, not
# characters, so a bracket class would only ever match one byte of the 3-byte dashes.
# The version may carry a suffix (1.2.3.1, 1.2.3a, 1.2.3-rc1).
# Capture groups: 1 = version, 2 = separator, 3 = date.
SEP='(-|–|—|\|)'
HEADER_RE="^##[[:space:]]+\[?v?([0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.-]*)\]?[[:space:]]+${SEP}[[:space:]]+([0-9]{4}-[0-9]{2}-[0-9]{2})"

# An entry's own outcome line, in any of the shapes the fleet actually writes:
#   - **Outcome**: pass.          **Outcome:** verified — 13/13 tests
#   - **Status:** redeploying     Result: pending
# Only the first letter is case-flexible. A SHOUTED label (OUTCOME:) falls
# through to the keyword fallback, which is the pre-existing behaviour, so an
# unrecognised spelling can never do worse than before.
# Capture groups: 2 = label, 3 = declared value.
DECL_RE='^[[:space:]]*([-*+][[:space:]]+)?[*_]{0,2}([Oo]utcome|[Ss]tatus|[Rr]esult)[*_]{0,2}[[:space:]]*[*_]{0,2}[[:space:]]*[:=][[:space:]]*(.*)$'

# Map a declared value to a badge status, in place: sets DECLARED_STATUS to
# pending / failed / success, or to "" for prose it does not recognise (in which
# case the caller keeps the keyword fallback).
#
# Anchored on the first word, with an explicit non-alphanumeric boundary rather
# than "\b" — the latter is a GNU extension and this script no more assumes GNU
# grep than it assumes GNU sed or a UTF-8 locale. That boundary is load-bearing:
# without it "redeploying" reads as "red" and "passthrough" reads as "pass".
# Pending is tested first so "partially reverted" is pending, not failed.
#
# Fork-free (see "The per-entry hot path"). Each line below is one of the three
# sed expressions and three `grep -qiE` calls it replaced: the value is trimmed
# of leading whitespace, then leading `*_ markers, then whitespace again, and
# lower-cased once, which is what -i did for the patterns.
_DS_PENDING='^(pending|in[ -]progress|wip|partial|partially|blocked|deferred|redeploying)([^A-Za-z0-9]|$)'
_DS_FAILED='^(fail|failed|failing|failure|revert|reverted|rollback|rolled[ -]back|broken|red)([^A-Za-z0-9]|$)'
_DS_SUCCESS='^(pass|passed|passing|success|successful|successfully|ok|green|done|shipped|complete|completed|deployed|live|verified|clean)([^A-Za-z0-9]|$)'
_declared_status_var() {
  local _dv=$1
  _dv=${_dv#"${_dv%%[![:space:]]*}"}
  while [[ $_dv == [\`*_]* ]]; do _dv=${_dv:1}; done
  _dv=${_dv#"${_dv%%[![:space:]]*}"}
  _dv=${_dv,,}
  DECLARED_STATUS=""
  if   [[ $_dv =~ $_DS_PENDING ]]; then DECLARED_STATUS="pending"
  elif [[ $_dv =~ $_DS_FAILED ]];  then DECLARED_STATUS="failed"
  elif [[ $_dv =~ $_DS_SUCCESS ]]; then DECLARED_STATUS="success"
  fi
}

# The summary cell, from an entry's raw summary line, in place (sets SUMMARY).
#
# Strip the leading list marker, then drop markdown bold markers. Two steps
# because one greedy [-*[:space:]]* run would swallow the opening "**" of
# "- **Summary**: ..." and leave the closing one behind.
#
# The marker must be followed by whitespace, or the first step eats one `*` of a
# summary that OPENS with bold and no bullet — "**Portable Python
# interpreter.** Follow-up to ..." became "*Portable Python interpreter. ..."
# once the surviving `*` had no partner for the second step to pair it with.
# v5.3.68 introduced that edge while fixing the bulleted one; the greedy run it
# replaced happened to handle this case. areda-website writes 18 of its 66
# entries in that style.
#
# Truncate first, then escape, so the 200-byte budget is spent on prose and an
# entity can never be cut in half. That ordering is load-bearing (v5.3.68) and is
# why the truncation cannot simply move after the escape to sidestep UTF-8.
#
# These were the sed expressions `s/^[[:space:]]*[-*+][[:space:]][[:space:]]*//`
# and `s/\*\*//g`; the trims below are their exact parameter-expansion
# equivalents (all leading whitespace; a marker; then at least one, and all,
# whitespace), so no regex engine's sub-match rules are involved.
_summary_from_line() {
  local _sum=$1 _t
  _t=${_sum#"${_sum%%[![:space:]]*}"}
  case $_t in
    [-*+][[:space:]]*) _t=${_t:1}; _sum=${_t#"${_t%%[![:space:]]*}"} ;;
  esac
  _sum=${_sum//\*\*/}
  _truncate_utf8_var _sum 200
  _html_escape_var _sum
  SUMMARY=$_sum
}

# Fallback status phrases -- see _flush_entry. Matched against the lower-cased
# raw summary, which is what `grep -qiE` did.
_FB_FAILED='(build failed|reverted|rolled back|roll[- ]?back:)'
_FB_PENDING='(pending|in-progress|wip)'

ROWS=""
LATEST_VERSION=""
LATEST_DATE=""
LATEST_SUMMARY=""
LATEST_STATUS="pending"

# Entry accumulator. A row can only be emitted once the whole entry has been
# read, because the outcome line usually sits at the bottom of it — the previous
# version emitted on sight of the summary line and never looked further.
VER=""
DATE=""
SUMMARY=""
SUMMARY_SET=""
RAW_SUMMARY=""
DECL=""

_flush_entry() {
  # Emit nothing for a header with no body at all: the previous version keyed row
  # emission off finding a summary line, so a bodiless entry produced no row.
  [ -n "$VER" ] && [ -n "$SUMMARY_SET" ] || { VER=""; return 0; }

  STATUS=""
  if [ -n "$DECL" ]; then
    _declared_status_var "$DECL"
    STATUS=$DECLARED_STATUS
  fi
  if [ -z "$STATUS" ]; then
    # Fallback, for an entry that declares no outcome (or one this script does
    # not recognise). It greps the RAW summary line, not the escaped/truncated
    # cell, and it matches explicit status PHRASES, not bare substrings of prose.
    #
    # It was `(fail|revert|rollback|broken)`, and claude-template-v6 (v5.3.74)
    # kept it byte-identical on the grounds that no ground truth existed to
    # validate a change. One does: an entry that declares its outcome also has a
    # summary line, so any fallback rule can be scored against the declaration.
    # Measured 2026-09-16 over 124 distinct workspace build logs — 3,226 entries
    # with a recognised declaration, not one of which declares a failure — the
    # substring rule badged 59 of them red. The phrase rule badges 5, and in each
    # of those "reverted" describes something other than the build being reverted.
    # The substring rule fired on entries DESCRIBING a failure they fixed ("a
    # broken sitemap ... is fixed", "repaired a tool failing 89% of the time"),
    # which is most of what a build log is, so it mislabelled the common case and
    # a red badge stopped meaning anything. trakcourt-website found it (v0.4.0).
    #
    # The cost is recall on prose alone: an undeclared entry saying a pipeline
    # "has failed on every push" is now green. The 10 measured entries of that
    # shape all DECLARE `pending`, so the declaration above already badges them
    # correctly and they never reach this line. Declare an outcome; do not rely
    # on this rule to notice one.
    local _low=${RAW_SUMMARY,,}
    if [[ $_low =~ $_FB_FAILED ]]; then
      STATUS="failed"
    elif [[ $_low =~ $_FB_PENDING ]]; then
      STATUS="pending"
    else
      STATUS="success"
    fi
  fi

  BADGE_CLASS="badge-$STATUS"
  printf -v ROW '      <tr><td><code>%s</code></td><td>%s</td><td>%s</td><td><span class="badge %s">%s</span></td></tr>' \
    "$VER" "$DATE" "$SUMMARY" "$BADGE_CLASS" "$STATUS"
  ROWS="$ROWS$ROW"$'\n'
  if [ -z "$LATEST_VERSION" ]; then
    LATEST_VERSION="$VER"
    LATEST_DATE="$DATE"
    LATEST_SUMMARY="$SUMMARY"
    LATEST_STATUS="$STATUS"
  fi
  VER=""
}

while IFS= read -r line; do
  # Strip the CR of a CRLF log. On Windows checkouts BUILD_LOG.md/CHANGELOG.md
  # arrive CRLF, so every $line ends in \r and a "blank" separator line is the
  # one-character string $'\r' — which is NOT empty, so it satisfies the
  # `-n "$line"` summary test below and is consumed as the entry's summary.
  # Whether that produces an empty cell or the right text then depends on
  # incidental details of each entry's markdown, so the same log yields
  # different pages on Windows and Linux and the Rule 13 freshness gate fails
  # on one of them. No-op on LF input.
  line=${line%$'\r'}
  if [[ "$line" =~ $HEADER_RE ]]; then
    # Capture BEFORE flushing. _flush_entry matches with =~ too, which overwrites
    # BASH_REMATCH -- harmless while it ran its matching in $(...) subshells, a
    # silent wrong-version bug once it stopped forking (found in the
    # tensile-projects port, PR #316).
    _hver="${BASH_REMATCH[1]}"
    _hdate="${BASH_REMATCH[3]}"
    _flush_entry
    VER=$_hver
    DATE=$_hdate
    SUMMARY=""
    SUMMARY_SET=""
    RAW_SUMMARY=""
    DECL=""
  elif [[ -n "$VER" && -n "$DECL_RE" && -z "$DECL" && "$line" =~ $DECL_RE ]]; then
    # Outcome/Status/Result line. Keep the FIRST one in the entry — that is what
    # the workspace-wide measurement behind this behaviour was taken against.
    # Note this arm precedes the summary arm, so an entry whose very first line
    # IS its declaration ("**Status:** redeploying") is read as a declaration and
    # still supplies the summary text below.
    DECL="${BASH_REMATCH[3]}"
    if [ -z "$SUMMARY_SET" ] && [ -n "$line" ]; then
      SUMMARY_SET=1
      RAW_SUMMARY="$line"
      _summary_from_line "$line"
    fi
  elif [[ -n "$VER" && -z "$SUMMARY_SET" && -n "$line" && ! "$line" =~ ^## ]]; then
    # First non-empty line after the header = summary (see _summary_from_line).
    _summary_from_line "$line"
    SUMMARY_SET=1
    RAW_SUMMARY="$line"
  fi
done < "$LOG_FILE"
# The last entry in the file has no following header to flush it.
_flush_entry

# Fallback if parsing produced nothing
if [ -z "$LATEST_VERSION" ]; then
  LATEST_VERSION="0.1.0"
  LATEST_DATE="$TODAY"
  LATEST_SUMMARY="(No parsed entries — check $LOG_FILE format)"
  LATEST_STATUS="pending"
  ROWS=$(printf '      <tr><td colspan="4">No versions parsed from %s</td></tr>' "$LOG_FILE")
fi

BADGE_CLASS="badge-$LATEST_STATUS"

# Guarded: docs/ already exists in every repo that has ever generated a page, so
# the unconditional `mkdir -p` was a fork on every run to do nothing.
[ -d docs ] || mkdir -p docs
OUTPUT_PATH="docs/build-summary.html"
# Backwards compatibility: if a legacy root build-summary.html exists from a pre-Rule-13
# build, remove it once we've written the new location (Rule 13 requires docs-only layout).
LEGACY_PATH="build-summary.html"
# ---- Written as two small heredocs around a printf, never one holding $ROWS ----
# Git Bash (bash 5.3.9, MSYS runtime 3.6.7) sends a heredoc of up to 65,664
# bytes through a pipe that it fills BEFORE starting the reader, and a Windows
# pipe holds 65,536. A page of 65,537-65,664 bytes therefore blocks forever in
# that write: no error, no output, `cat` never starts, and the redirect has
# already truncated this page to 0 bytes. One byte either side completes, and
# here-strings (<<<) fall in the same window. Measured by bisection on NUC11,
# 2026-09-16, when areda-projects' page grew from 65,245 to 65,593 bytes.
#
# Every release adds a row, so every repo's page walks through this window
# eventually. $ROWS is the only part that grows, so it goes out through printf
# (a builtin, no pipe) and each heredoc stays a fixed ~2 KB. The bytes written
# are identical to the one-heredoc form: its `$ROWS` line emitted $ROWS plus one
# newline, which is exactly what printf '%s\n' emits.
#
# Each heredoc is read by the `read` BUILTIN and written with printf, not `cat`
# (v7.7.7): a `cat` is a process, ~1 s apiece on a loaded Windows box. IFS= keeps
# every space, -r every backslash, -d '' reads to EOF keeping the trailing
# newline; read returns 1 at EOF, hence `|| :`. The bytes are the bytes cat
# wrote. Both heredocs stay small and fixed, so the window above still cannot
# reach them.
{
IFS= read -r -d '' _bs_page <<HTMLEOF || :
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>$PROJECT_NAME — Build Summary</title>
  <style>
    body { font-family: -apple-system, Segoe UI, Roboto, sans-serif; max-width: 960px; margin: 2rem auto; padding: 0 1rem; color: #1a1a1a; }
    h1 { margin-bottom: 0.25rem; }
    h2 { margin-top: 2rem; border-bottom: 1px solid #eee; padding-bottom: 4px; }
    .meta { color: #666; font-size: 0.9rem; margin-bottom: 1.5rem; }
    .badge { display: inline-block; padding: 2px 10px; border-radius: 999px; font-size: 0.8rem; font-weight: 600; }
    .badge-success { background: #d1fae5; color: #065f46; }
    .badge-failed  { background: #fee2e2; color: #991b1b; }
    .badge-pending { background: #fef3c7; color: #92400e; }
    table { width: 100%; border-collapse: collapse; margin-top: 0.5rem; }
    th, td { text-align: left; padding: 8px 12px; border-bottom: 1px solid #eee; vertical-align: top; }
    th { background: #fafafa; font-weight: 600; }
    code { background: #f4f4f5; padding: 1px 6px; border-radius: 4px; font-size: 0.9em; }
    a { color: #2563eb; text-decoration: none; }
    a:hover { text-decoration: underline; }
    .latest-card { background: #f9fafb; border: 1px solid #e5e7eb; border-radius: 8px; padding: 1rem 1.25rem; }
  </style>
</head>
<body>
  <h1>$PROJECT_NAME</h1>
  <div class="meta">
    Repo: <a href="$REPO_URL">$REPO_URL</a> ·
    Generated: $TODAY
  </div>

  <div class="latest-card">
    <h2 style="margin-top:0;border:0">Latest build</h2>
    <p>
      Version <strong>$LATEST_VERSION</strong> &middot; $LATEST_DATE &middot;
      <span class="badge $BADGE_CLASS">$LATEST_STATUS</span>
    </p>
    <p>$LATEST_SUMMARY</p>
    <p>
      <a href="$LOG_URL">Full build log</a> &middot;
      <a href="$COMMIT_URL">Commit history</a> &middot;
      <a href="$INDEX_URL">Project index</a>
    </p>
  </div>

  <h2>All versions</h2>
  <table>
    <thead><tr><th>Version</th><th>Date</th><th>Summary</th><th>Status</th></tr></thead>
    <tbody>
HTMLEOF
printf '%s' "$_bs_page"
printf '%s\n' "$ROWS"
IFS= read -r -d '' _bs_page <<HTMLEOF || :
    </tbody>
  </table>

  <p class="meta">Generated by <code>$GENERATOR_PATH</code> from <code>$LOG_FILE</code>.</p>
</body>
</html>
HTMLEOF
printf '%s' "$_bs_page"
} > "$OUTPUT_PATH"

if [ -f "$LEGACY_PATH" ]; then
  rm "$LEGACY_PATH"
  echo "[CLEANUP] removed legacy $LEGACY_PATH (Rule 13 — build-summary lives in docs/)"
fi
# Counted in bash rather than with `$(wc -l < ...)`, so the run's last fork goes
# too. Both count newlines, and this page always ends with one (the final heredoc
# does), so the number is unchanged.
_out_lines=0
while IFS= read -r _; do _out_lines=$((_out_lines + 1)); done < "$OUTPUT_PATH"
echo "[OK] $OUTPUT_PATH regenerated ($_out_lines lines)"
