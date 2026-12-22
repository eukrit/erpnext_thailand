#!/usr/bin/env bash
# generate-hub-page.sh — Regenerate docs/hub.html (and docs/hub.live.html) per Rule 13.
#
# Usage:  ./generate-hub-page.sh [PROJECT_PATH]
#         Defaults to $PWD.
#
# ONE copy, two homes (Rule 21): canonical in go-access-gateway/scripts/, adopted
# byte-identically by claude-template-v6/scripts/. The two had forked (714 changed
# lines) with fixes on each side the other lacked; this file is the union of both,
# and each fork's generator tests are ported to the other repo under the same
# names. Edit it in go-access-gateway, then copy it, never the other way round.
#
# Reads:
#   - hub.config.json at project root. CANONICAL shape: LIVE_URL_BASE + GATEWAY_URL
#     at top level, everything else under `hub` (live.enabled, exclude, extra_links,
#     scan_extra_roots, classification_overrides). A LEGACY flat shape
#     (live.base_url / live.enabled / exclude_globs / top-level extra_links) is
#     accepted as a fallback — see the config block below.
#   - PROJECT_INDEX.md "User-Facing Dashboards & URLs" and "Relationships" sections
# Scans:
#   - *.html under docs/ (max 3 deep), plus hub.scan_extra_roots
#   - The markdown essentials listed in Rule 13d (no PDFs/CSVs/arbitrary md)
# Emits:
#   - docs/hub.html              (always; relative links)
#   - docs/hub.live.html         (only when hub.live.enabled && LIVE_URL_BASE)
# Environment:
#   - HUB_DEFAULT_BRANCH         the ref the live hub's GitHub blob links name
#                                (default: the literal HEAD, i.e. the repo's default branch)
#
# Idempotent — byte-identical when inputs don't change.

set -euo pipefail

# Force UTF-8 for all python invocations — otherwise on Windows stdout defaults
# to cp1252 and em-dashes/non-ASCII characters in HTML <title> tags get garbled.
export PYTHONIOENCODING=utf-8
export PYTHONUTF8=1

# Resolve the interpreter portably: Git Bash on Windows ships python3 with no
# `python` alias, while some Linux images ship only `python`. Never hardcode.
# First interpreter that actually RUNS -- `command -v python3` can land on the
# Windows Store App Execution Alias, which resolves on PATH but prints "Python
# was not found" and exits 49 without running anything. Probing by name only
# makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[hub] ERROR: no 'python3' or 'python' on PATH — install Python or add it to PATH." >&2; exit 1; }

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
# Take the name from the RESOLVED path, not the argument as typed. The obvious
# invocation `scripts/generate-hub-page.sh .` set PROJECT_NAME to "." and
# published `<title>. — Hub Page</title>` into a committed, gateway-served page.
# A linked worktree hid it (the --git-common-dir arm below overwrote the "."
# before anyone saw it), so it only reproduced in a main checkout.
PROJECT_PATH="$PWD"

# HTML-escape a variable in place. PROJECT_NAME and GENERATOR_PATH below are
# free-form text whose only consumers are HTML sinks (<title>, <h1>, link text,
# the footer), so both are escaped once, where they are resolved.
#
# The `\&` are load-bearing. In a ${var//pat/rep} replacement bash 5.2 expands a
# BARE `&` to THE MATCHED TEXT (the same rule as sed), so the previous
# `s=${s//</&lt;}` yielded `<lt;` -- it left the `<` in place and appended junk.
# Measured on Git Bash, bash 5.3.9: `P&G <v> "x"` came out as
# `P&amp;G <lt;v>gt; "quot;x"quot;`, i.e. `<`, `>` and `"` UNESCAPED in a
# published page, which is the defect this function exists to prevent. `&amp;`
# survived only by accident, because there the match IS `&`. Identical rule, and
# identical fix, to generate-build-summary.sh's `_html_escape_var`.
#
# In place, taking a variable rather than stdin: the previous form read stdin
# through `$(cat)`, which was the last construct in either shared generator that
# could read the script's OWN stdin. Harmless while every call site was a
# pipeline, and a forever-hang with no output the first time somebody called it
# without one. It also forked twice per call (the subshell's `cat`). Every
# `while read` loop in this script already supplies its own input (`<<<` or
# `< <(...)`), so with this gone nothing here can block on stdin.
# tests/generate-hub-page-test.sh pins the escaping and the no-stdin property.
#
# Requires bash >= 4.3 (namerefs). Git Bash, the CI image and Cloud Build all
# ship 5.x.
_html_escape_var() {
  local -n __he_ref=$1
  # Every local is __he_-prefixed on purpose. A nameref resolves in the
  # function's OWN scope, so `local s` here would shadow a caller that passed a
  # variable named `s` -- the write would land on the local and the caller would
  # see nothing change, silently.
  local __he_s=$__he_ref
  __he_s=${__he_s//&/\&amp;}
  __he_s=${__he_s//</\&lt;}
  __he_s=${__he_s//>/\&gt;}
  __he_s=${__he_s//\"/\&quot;}
  __he_ref=$__he_s
}

# ---- The name ladder forks nothing ------------------------------------------
# The ladder below is deliberately the same code in all three page generators
# (each carries the same resolution-order note). It used to resolve every config
# field with a `sed -nE 's/.../\1/p' FILE | head -1` pair -- two forks per field,
# up to 13 a run -- plus three `$(basename ...)`, a `$(date ...)` and a
# `$(wc -l ...)`. (The `$(dirname)`/`$(basename)` pair resolving this script's
# own path above is deliberately NOT one of them -- see the note there.) A fork costs tens to ~140 ms under Git Bash
# on Windows, and measured over eight real workspace repos those fixed processes
# were effectively the whole of a build-summary run: 17-25 of them, none in the
# per-entry loop, so a 67-entry log cost about as long as a 256-entry one. The
# two helpers here do the same work in-process.
# tests/generate-build-summary-test.sh counts the calls and pins the ceiling.

# basename(1) in bash, in place. Strips trailing slashes, then takes the last
# component; "/" stays "/", and a path with no slash is itself.
_basename_var() {
  local -n __bn_ref=$1
  # __bn_-prefixed on purpose: a nameref resolves in the function's OWN scope,
  # so an unprefixed local would shadow a caller that passed that same name.
  local __bn_p=$2
  while [ "${#__bn_p}" -gt 1 ] && [ "${__bn_p%/}" != "$__bn_p" ]; do __bn_p=${__bn_p%/}; done
  case $__bn_p in
    /)   __bn_ref=/ ;;
    */*) __bn_ref=${__bn_p##*/} ;;
    *)   __bn_ref=$__bn_p ;;
  esac
}

# Capture group 1 of <ere> on the first matching line of <file>, in place -- the
# `sed ... | head -1` pair. Three properties are preserved deliberately, because
# the resolved name titles a COMMITTED, gateway-served page that the CI
# hub-freshness gate diffs, so a change in which occurrence wins would land as a
# fleet-wide verify failure rather than a cosmetic difference:
#   * the FIRST matching line wins, which is what `| head -1` did;
#   * each caller's pattern keeps its leading `.*`, so where a line carries the
#     key twice the LAST occurrence is captured. bash's =~ is a POSIX ERE, so
#     leftmost-longest lands on the same occurrence sed's greedy prefix did.
#     sed's trailing `.*` is dropped: it only deleted the rest of the line for
#     the substitution and cannot move group 1.
#   * the CR of a CRLF config file is stripped, which sed's trailing `.*`
#     absorbed into the discarded remainder. Without it a Windows checkout would
#     resolve a name ending in CR, and the same repo would produce two different
#     pages on Windows and Linux.
# A missing file yields "", which `_name_ok` rejects, so the ladder falls through
# exactly as it did when sed exited into `|| true`.
_json_field_var() {
  local -n __jf_ref=$1
  local __jf_file=$2 __jf_re=$3 __jf_line
  __jf_ref=""
  [ -f "$__jf_file" ] || return 0
  # `|| [ -n "$__jf_line" ]` so a final line with no trailing newline is still
  # read -- sed processed it, and some generated configs end that way.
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
# data-communications PR #115). Identical ladder to generate-build-summary.sh
# and generate-architecture-page.sh, so the three first-class artifacts agree
# about what the project is called.
#
# Layers, each overriding the previous only when it yields a usable value:
#   1. folder basename                         — last resort
#   2. main checkout name via --git-common-dir — fixes worktrees
#   3. repo name from the `origin` remote      — fixes renamed checkouts
#   4. package.json "name"                     — Node projects
#   5. manifest(.example).json "project_name"
#   6. hub.config.json "project", else gateway.project_id — the gateway slug
#   7. hub.config.json "display_name" — an explicit human-readable title, and the
#      only layer allowed to contain spaces/punctuation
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

# (4) sed, not grep -P: PCRE grep dies under non-UTF8 locales (Git Bash), and
# the old `grep -P ... | head -1 || echo` fallback never fired (the pipeline
# exits with head's status), silently blanking PROJECT_NAME.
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
fi

# The gateway slug is captured HERE, before layer 7. display_name exists to title
# a page and may contain spaces and punctuation ("Tensile Technic Calculators");
# feeding that to GATEWAY_PROJECT_ID would mint a broken gateway URL. The slug
# keeps the machine-readable layers only.
PROJECT_SLUG="$PROJECT_NAME"

# (7) display_name outranks every inferred source: it is the one field whose sole
# purpose is to title these pages. Below it, the top-level "title" the template's
# hub.config ships (v7.1.1). Matched at two-space indent, the template's own
# layout, so a nested hub.extra_links[].title can never title the page. With
# neither, a repo whose own generator lacked layers 3-6 titled its pages with the
# checkout folder: "eukrit__sport-product-catalogs — Hub Page" (2026-11-07).
if [ -f hub.config.json ]; then
  _json_field_var _tn hub.config.json '^  "title"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if _name_ok "$_tn"; then PROJECT_NAME="$_tn"; fi
  _json_field_var _dn hub.config.json '.*"display_name"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if _name_ok "$_dn"; then PROJECT_NAME="$_dn"; fi
fi

# PROJECT_NAME's only consumers below are HTML sinks (<title>, <h1>, link text),
# and layer 7 is free-form text from config. Escape once, here.
_html_escape_var PROJECT_NAME

# ---- Generator path, for the page footer ------------------------------------
# The footer names the script that wrote the page. It was the literal
# "scripts/generate-hub-page.sh", which is false wherever this file is vendored
# at another path -- the site-starter family (tensile-technic-website and every
# Trak site) keeps it at scripts/ci/. Same defect, and the same fix, as
# generate-build-summary.sh (v0.42.0): a repo adopting this under Rule 21 should
# not have to choose between editing the line (one more distinct version of a
# shared script) and publishing a footer naming a file it does not have.
#
# Derived from where this script actually is, relative to the project. The
# literal remains the fallback for a script run from outside the project it is
# generating for. Both sides come from `pwd -P`, so a symlinked or
# differently-spelled path to the same directory still compares equal.
GENERATOR_PATH="scripts/generate-hub-page.sh"
_proj_dir=$(pwd -P)
case "$_self_dir" in
  "$_proj_dir")   GENERATOR_PATH="$_self_name" ;;
  "$_proj_dir"/*) GENERATOR_PATH="${_self_dir#"$_proj_dir"/}/$_self_name" ;;
esac
_html_escape_var GENERATOR_PATH

# Require docs/ per Rule 13a
[ -d docs ] || mkdir -p docs

CONFIG="hub.config.json"
EXCLUDE_PATTERNS=()
EXTRA_LINKS_JSON="[]"
SCAN_ROOTS=("docs")
OV_PREFIX=()
OV_SECTION=()
declare -A BADGES=()   # hub.badges: docs path -> rendered " <span>[label]</span>"
LIVE_URL_BASE=""
HUB_LIVE_ENABLED="false"
GATEWAY_URL="https://gateway.goco.bz"
GATEWAY_PROJECT_ID="$PROJECT_SLUG"

if [ -f "$CONFIG" ]; then
  # Minimal JSON extraction via python (portable, no jq dep).
  #
  # ---- Two config shapes, canonical wins --------------------------------------
  # This script has always read LIVE_URL_BASE at top level and everything else
  # under `hub` (that is what ~40 workspace projects — every one carrying curated
  # content — actually ship). hub.config.template.json once declared a DIFFERENT
  # flat shape (`live.base_url`, `live.enabled`, `exclude_globs`, top-level
  # `extra_links`) that nothing here parsed, so every project scaffolded from it
  # silently got LIVE_URL_BASE="" and live.enabled=false: no docs/hub.live.html
  # was ever generated and any extra_links were dropped, regardless of what the
  # config said. The flat spelling is honored here as a FALLBACK so the repos
  # already scaffolded with it work on adoption instead of needing hand edits.
  #
  # Fallback is by KEY PRESENCE, not truthiness: a project that migrated to
  # `hub.live.enabled: false` while a stale `live.enabled: true` lingers must get
  # false. claude-template-v6's `scripts/check-hub-config.sh` warns on the legacy
  # spelling so configs converge rather than sitting on the alias forever.
  #
  # encoding='utf-8-sig': six workspace configs are UTF-8 with a BOM, on which a
  # plain json.load() raises — and with `2>/dev/null || echo ""` on every line
  # that meant the ENTIRE config was silently ignored, the same fail-quiet class
  # this block exists to kill. It also pins UTF-8 against Windows' cp1252 default.
  #
  # Every value is printed with `or`, never a .get() default: a JSON null would
  # otherwise print as the string "None" (LIVE_URL_BASE="None" is a live hub
  # pointing nowhere).
  #
  # ---- ONE interpreter for every field (v7.7.7) ---------------------------------
  # This was seven `python -c` calls plus an eighth for classification_overrides,
  # one interpreter per field. A python start costs ~100 ms on an idle Windows box
  # and 3-7 s on a loaded one (NCORE100, 2026-12-06: ~190 bash/git processes from
  # concurrent sessions), which made this block alone most of a minute. One
  # interpreter now evaluates every field and keeps each field's OWN fallback:
  # a field whose expression raises gets the default its `_cfg_get ... || echo`
  # call gave it, a config json.load cannot read gives every field its default,
  # and a python that cannot start at all leaves every field at the default below.
  # Each value is the text `$(print(...))` produced on Linux -- trailing newlines
  # stripped, NULs dropped -- written as BYTES, so Windows' CRLF never arrives.
  # Fields are NUL-terminated: 8 fixed ones, then (prefix, section) pairs for the
  # overrides, each pair already split the way `IFS=$'\t' read -r _pfx _sec` split
  # the old `print(f'{k}\t{v}')` line.
  _cfg=()
  while IFS= read -r -d '' _f; do _cfg+=("$_f"); done < <(HUB_CONFIG="$CONFIG" "$PY" - 2>/dev/null <<'PY' || true
import html, json, os, sys

DEFAULTS = ["", "false", "https://gateway.goco.bz", "", "", "[]", "", ""]

def field(text):
    return str(text).rstrip("\n").replace("\0", "")

def live_url_base(d, hub, legacy_live):
    return d.get('LIVE_URL_BASE') or legacy_live.get('base_url') or ''

def hub_live_enabled(d, hub, legacy_live):
    hl = hub.get('live') if isinstance(hub.get('live'), dict) else None
    v = hl['enabled'] if hl and 'enabled' in hl else legacy_live.get('enabled', False)
    return str(bool(v)).lower()

def gateway_url(d, hub, legacy_live):
    return d.get('GATEWAY_URL') or 'https://gateway.goco.bz'

def gateway_project_id(d, hub, legacy_live):
    return (d.get('gateway') or {}).get('project_id') or ''

def excludes(d, hub, legacy_live):
    return '\n'.join(hub['exclude'] if 'exclude' in hub else d.get('exclude_globs') or [])

def extra_links(d, hub, legacy_live):
    return json.dumps((hub['extra_links'] if 'extra_links' in hub else d.get('extra_links')) or [])

def extra_roots(d, hub, legacy_live):
    return '\n'.join(hub.get('scan_extra_roots') or [])

# hub.badges — {docs-path: "label"} or {docs-path: {"label":..,"color":..}}.
# One "path<TAB>label<TAB>color" line each, label and colour already
# HTML-escaped and whitespace-collapsed, so the row builder needs no python.
def badges(d, hub, legacy_live):
    out = []
    for k, v in (hub.get('badges') or {}).items():
        lab, col = (v.get('label'), v.get('color')) if isinstance(v, dict) else (v, None)
        lab = ' '.join(str(lab or '').split())
        col = ''.join(str(col or '#b45309').split())
        if k and lab:
            out.append(f"{k}\t{html.escape(lab, quote=True)}\t{html.escape(col, quote=True)}")
    return '\n'.join(out)

FIELDS = [live_url_base, hub_live_enabled, gateway_url, gateway_project_id,
          excludes, extra_links, extra_roots, badges]

out = []
try:
    d = json.load(open(os.environ["HUB_CONFIG"], encoding='utf-8-sig'))
    hub = d.get('hub') or {}
    legacy_live = d.get('live') or {}
except Exception:
    d = None
for i, fn in enumerate(FIELDS):
    try:
        out.append(field(fn(d, hub, legacy_live)) if d is not None else DEFAULTS[i])
    except Exception:
        out.append(DEFAULTS[i])
try:
    lines = ''.join(f'{k}\t{v}\n' for k, v in ((d.get('hub') or {}).get('classification_overrides') or {}).items())
except Exception:
    lines = ''
for line in lines.split('\n')[:-1]:
    s = line.replace("\0", "").strip('\t')
    pfx, _, sec = s.partition('\t')
    out += [pfx, sec.lstrip('\t')]
sys.stdout.buffer.write(b"".join(v.encode("utf-8", "surrogateescape") + b"\0" for v in out))
PY
)
  LIVE_URL_BASE=${_cfg[0]-}
  HUB_LIVE_ENABLED=${_cfg[1]-false}
  GATEWAY_URL=${_cfg[2]-https://gateway.goco.bz}
  # The slug default is applied in bash, not interpolated into the python source:
  # a value holding a quote would be a syntax error there, and the fallback would
  # then be whatever was interpolated.
  GATEWAY_PROJECT_ID=${_cfg[3]-}
  [ -n "$GATEWAY_PROJECT_ID" ] || GATEWAY_PROJECT_ID="$PROJECT_SLUG"
  # Exclude list joined by \n — `hub.exclude`, else legacy top-level `exclude_globs`.
  EXCLUDES=${_cfg[4]-}
  # ---- Strip CR from multi-line python output ----------------------------
  # (here, EXTRA_ROOTS, the classification_overrides loop, LIVE_URL_ROWS,
  # RELATED_ROWS and EXTRA_LINK_ROWS). On Windows python's stdout writes every
  # "\n" as CRLF. Git Bash's command substitution drops the TRAILING "\r\n" but
  # keeps the embedded ones, and `read` from a `< <(...)` keeps the CR on every
  # line. So a single-line value comes back clean and a multi-line one does not:
  #   - every exclude pattern except the last ended in "\r" and never matched,
  #   - every scan_extra_roots entry except the last failed `[ -d ]` and was
  #     not scanned,
  #   - every classification_overrides section ended in "\r", matched none of
  #     the sections the page renders, and its pages vanished from the hub,
  #   - the Live URL, Related and extra_links row builders put a CR at each
  #     row boundary.
  # None of it shows on Linux CI, so a hub generated on Windows listed different
  # pages than CI regenerated. Neither source can legitimately hold a CR (config
  # values are paths and section names; PROJECT_INDEX.md is read in text mode,
  # which folds CRLF to LF), so stripping is lossless, and a no-op on POSIX.
  # build_page_index below avoids the problem by writing bytes.
  EXCLUDES=${EXCLUDES//$'\r'/}
  while IFS= read -r pat; do
    [ -n "$pat" ] && EXCLUDE_PATTERNS+=("$pat")
  done <<< "$EXCLUDES"

  # hub.extra_links — curated links the file scan cannot discover: live routes,
  # sibling-repo hubs, files outside the scanned roots. 22 workspace projects
  # set it (accounting-automation 31 entries, solar-project 26); a hub generated
  # without it silently drops every one of those links.
  EXTRA_LINKS_JSON=${_cfg[5]-[]}

  # hub.scan_extra_roots — additional directories to scan for *.html beyond
  # docs/ (solar-project's `documents/` tree).
  EXTRA_ROOTS=${_cfg[6]-}
  EXTRA_ROOTS=${EXTRA_ROOTS//$'\r'/}   # Windows CRLF, see EXCLUDES above
  while IFS= read -r r; do
    [ -n "$r" ] && [ -d "$r" ] && SCAN_ROOTS+=("$r")
  done <<< "$EXTRA_ROOTS"

  # hub.badges — a short label after a page's title: [privileged] on a legal
  # brief, [draft] on a TOR. Hand-typed into a hub, a label is dropped by the
  # next regeneration, so it lives in config. The colour carries meaning (amber
  # warns, green is safe to share), so a value may set it. silom-grand-terrace
  # kept a forked generator for this until v7.8.14.
  BADGE_LINES=${_cfg[7]-}
  BADGE_LINES=${BADGE_LINES//$'\r'/}   # Windows CRLF, see EXCLUDES above
  while IFS=$'\t' read -r _bpath _blabel _bcolor; do
    [ -n "$_bpath" ] && [ -n "$_blabel" ] || continue
    BADGES["$_bpath"]=" <span style=\"font-size:.8em;color:${_bcolor}\">[${_blabel}]</span>"
  done <<< "$BADGE_LINES"

  # hub.classification_overrides — {path_or_prefix: section}. Read once into
  # parallel arrays rather than shelling out to python per file: the scan runs
  # this for every HTML file.
  #
  # A section the page does not render must not swallow its rows. A typo
  # ("reprots") or a stray CR put the pages in a ROWS_BY_SECTION bucket that no
  # section_block prints, and the hub dropped them without a word -- 57 pages in
  # areda-projects (v0.228.0) before the CR strip below existed. List them under
  # Other HTML and say so.
  # The pairs follow the 8 fixed fields in _cfg (see the config block above),
  # already split the way `IFS=$'\t' read -r _pfx _sec` split each line.
  for ((_i = 8; _i + 1 < ${#_cfg[@]}; _i += 2)); do
    _pfx=${_cfg[_i]} _sec=${_cfg[_i+1]}
    _sec=${_sec%$'\r'}   # Windows CRLF, see EXCLUDES above
    [ -n "$_pfx" ] && [ -n "$_sec" ] || continue
    case "$_sec" in
      essentials|dashboards|reports|forms|summaries|documents|catalogs|other|skip) ;;
      *) echo "[hub] WARN: hub.classification_overrides['$_pfx'] = '$_sec' is not a hub section -- listed under Other HTML" >&2
         _sec="other" ;;
    esac
    OV_PREFIX+=("$_pfx"); OV_SECTION+=("$_sec")
  done
fi
GATEWAY_URL="${GATEWAY_URL%/}"
GATEWAY_DIRECTORY_URL="${GATEWAY_URL}/"
GATEWAY_PROJECT_URL="${GATEWAY_URL}/${GATEWAY_PROJECT_ID}"

# Every date this script prints is a UTC calendar date (v7.8.x, hub TZ fix).
# The same commit regenerated on NUC11 (ICT, +07:00) and in CI (UTC) used to
# give a different docs/hub.html: `git log --format=%cs` prints the date in the
# COMMITTER's own offset, `date -r` and strftime in the machine's, so a commit
# made between 00:00 and 07:00 ICT -- or a run either side of midnight -- moved
# a date by a day. leka-projects' docs-regen.yml opened a fix PR after nearly
# every merge from that drift alone. Pinning TZ makes strftime, `date -r` and
# git's `format-local` dates (GIT_DATE_UTC below) agree on every machine.
export TZ=UTC0
GIT_DATE_UTC=(--date=format-local:%Y-%m-%d --format=%cd)

# `printf '%(fmt)T'` is a bash builtin (4.2+; this script already requires 4.3
# for namerefs) calling strftime with no fork. -1 means "now". TODAY dates only
# a page changed since HEAD (a working-tree state CI never sees); the hub's own
# "Generated" stamp is derived from content -- see HUB_GENERATED below.
printf -v TODAY '%(%Y-%m-%d)T' -1

# ---- Reproducibility filter (Rule 13f) -------------------------------------
# The hub must be reproducible from a CLEAN CHECKOUT, because verify.sh gates it
# by regenerating and comparing hashes. Anything the hub lists that exists only
# on one developer's machine makes the committed hub permanently "stale" in CI,
# with no diff in the PR to explain why.
#
# That is not hypothetical: `.claude/PROGRESS.md` is gitignored, was listed as
# "Progress (local)", and failed go-access-gateway PR #127 on every run until the
# hub was regenerated with the file moved aside. hub.live.html passed throughout
# because it omits PROGRESS.md by design — which is what identified the cause.
#
# So: a file may appear only if a clean checkout would also have it. Two ways to
# qualify — git tracks it, or the build pipeline regenerates it BEFORE the hub.
#
# The second exemption is load-bearing, not a hedge. In the leka-* family the
# three first-class artifacts are gitignored (leka-standards) or simply
# uncommitted (leka-projects, leka-maintenance); cloudbuild/sync-pages.cloudbuild.yaml
# regenerates all three ahead of the hub, so CI and a developer machine agree on
# them. Filtering them out would silently strip Build Summary and Architecture
# Summary from those repos' hubs and quietly break Rule 4.
HUB_ALWAYS_INCLUDE="docs/hub.html docs/hub.live.html docs/build-summary.html docs/architecture.html"
HUB_IN_GIT=0
git rev-parse --is-inside-work-tree >/dev/null 2>&1 && HUB_IN_GIT=1

# The tracked set, read ONCE. A `git ls-files --error-unmatch` per page is a
# process per page (~50-170 ms each under Git Bash), which is exactly the cost
# build_page_index below exists to remove. A path found here is tracked; a path
# NOT found here still gets the original per-file check, so the answer is the
# same by construction (a case-folding or pathspec subtlety can only cost time,
# never change what is listed) and only untracked pages pay for a process.
declare -A HUB_TRACKED=()
if [ "$HUB_IN_GIT" = 1 ]; then
  while IFS= read -r -d '' _t; do
    HUB_TRACKED["$_t"]=1
  done < <(git ls-files -z -- "${SCAN_ROOTS[@]}" PROJECT_INDEX.md BUILD_LOG.md CHANGELOG.md \
             SECURITY.md COLLABORATORS.md .claude/PROGRESS.md 2>/dev/null || true)
fi

# 0 = list it, 1 = skip it.
hub_includable() {
  local p="${1#./}"
  # Outside a work tree (tarball, container build, `git` absent) there is nothing
  # to check against, so fall back to listing everything rather than emitting an
  # empty hub.
  [ "$HUB_IN_GIT" = 1 ] || return 0
  case " $HUB_ALWAYS_INCLUDE " in *" $p "*) return 0 ;; esac
  [ -n "${HUB_TRACKED[$p]+set}" ] && return 0
  git ls-files --error-unmatch -- "$p" >/dev/null 2>&1
}

# ---- "Updated" column (Rule 13f) -------------------------------------------
# Derive each row's date from the file's OWN content, NOT from
# `git log -1 --format=%cs`.
#
# %cs is unknowable at generation time. The hub is regenerated BEFORE the commit
# that ships it, so a hub built alongside an edit to PROJECT_INDEX.md or
# CHANGELOG.md bakes in that file's PREVIOUS commit date. The instant the commit
# lands %cs advances and the committed docs/hub.html is already stale — a
# chicken-and-egg that every commit touching a hub-listed file walks into.
# verify.sh has masked the symptom since v5.0.x by normalizing the Updated cells
# out of its freshness hash; this fixes the cause, so the dates the hub actually
# DISPLAYS are correct and reproducible rather than merely un-checked. The two
# mechanisms are independent — keep both.
#
# Tiers, first one that matches wins; newest date within a tier:
#   markdown — "## vX.Y.Z — YYYY-MM-DD" / "## [X.Y.Z] - YYYY-MM-DD" version
#              headers (CHANGELOG.md, BUILD_LOG.md), then a line-leading
#              "Last updated|build|reviewed: YYYY-MM-DD" (PROJECT_INDEX.md).
#   html     — the "Generated <date>" stamp every generator in scripts/ writes,
#              then <meta name="generated|date|last-modified" content="...">.
#
# Residual: a file that states no date anywhere (SECURITY.md, COLLABORATORS.md)
# still falls back to %cs. Opt such a file in by giving it a
# "Last updated: YYYY-MM-DD" line — that is tier 2, and commit-invariant.
#
# Sets $REPLY rather than echoing (v7.7.7): `$(mtime_of ...)` was a subshell
# fork per call, and the in-content tier comes from MD_DATE, which
# build_page_index fills in its one python pass for every file this script
# dates outside the page scan (the essentials markdown and
# docs/architecture.html). A path it did not cover still gets the per-call
# python below. Each answer is memoised, so the live hub's second pass over the
# same files forks nothing.
declare -A MD_DATE=() MTIME_MEMO=()
mtime_of() {
  local path="$1" m=""
  if [ -n "${MTIME_MEMO[$path]+set}" ]; then REPLY=${MTIME_MEMO[$path]}; return; fi
  if [ -n "${MD_DATE[$path]+set}" ]; then
    m=${MD_DATE[$path]}
  else
  m=$(HUB_DATE_PATH="$path" "$PY" - <<'PY' 2>/dev/null || true
import os, re, sys

p = os.environ["HUB_DATE_PATH"]
try:
    with open(p, "r", encoding="utf-8", errors="ignore") as f:
        text = f.read(400000)
except Exception:
    sys.exit(0)

D = r"(\d{4}-\d{2}-\d{2})"
if p.lower().endswith((".html", ".htm")):
    tiers = [
        r"Generated:?\s*" + D,
        r'<meta[^>]+name="(?:generated|date|last-modified)"[^>]*content="' + D,
    ]
else:
    # Dash alternation, not a [-/en/em] character class: bracketed multibyte
    # dashes have already burned this template once (the build-summary version
    # parser), so both generator families spell it out the same explicit way.
    tiers = [
        r"(?m)^#{1,6}\s*\[?v?\d+(?:\.\d+)*\]?\s*(?:—|–|-|:)\s*" + D,
        r"(?im)^[\s>*+|-]{0,8}(?:\*\*)?last[ -](?:updated|build|reviewed)\b\D{0,24}" + D,
    ]

for pat in tiers:
    hits = re.findall(pat, text)
    if hits:
        sys.stdout.write(max(hits))
        break
PY
)
  fi
  # For an UNTRACKED file `git log` exits 0 with EMPTY output, so an `|| date -r`
  # chain never falls back — guard on emptiness at each step, not exit status.
  [ -n "$m" ] || m=$(git log -1 "${GIT_DATE_UTC[@]}" -- "$path" 2>/dev/null || true)
  [ -n "$m" ] || m=$(date -r "$path" +%Y-%m-%d 2>/dev/null || echo "")
  MTIME_MEMO[$path]=$m
  REPLY=$m
}

# Classify an .html file path into a section id (essentials/dashboards/reports/forms/summaries/documents/catalogs/other).
# Sets $REPLY rather than echoing. It is pure bash with no side effects,
# but calling it in a command substitution forks a subshell per page.
classify() {
  local p="$1"
  # hub.classification_overrides first: exact path, or a directory prefix.
  local i pfx
  for i in "${!OV_PREFIX[@]}"; do
    pfx="${OV_PREFIX[$i]}"
    if [ "$p" = "$pfx" ] || [ "${p#"${pfx%/}/"}" != "$p" ]; then
      REPLY="${OV_SECTION[$i]}"; return
    fi
  done
  case "$p" in
    docs/dashboards/*) REPLY="dashboards" ;;
    docs/reports/*)    REPLY="reports" ;;
    docs/forms/*)      REPLY="forms" ;;
    docs/summaries/*)  REPLY="summaries" ;;
    docs/documents/*)  REPLY="documents" ;;
    docs/catalogs/*)   REPLY="catalogs" ;;
    docs/build-summary.html) REPLY="essentials" ;;
    docs/index.html)   REPLY="dashboards" ;;
    docs/hub.html|docs/hub.live.html) REPLY="skip" ;;
    docs/*)            REPLY="other" ;;
    *)                 REPLY="other" ;;
  esac
}

is_excluded() {
  local p="$1"
  for pat in "${EXCLUDE_PATTERNS[@]:-}"; do
    [[ "$p" == $pat ]] && return 0
  done
  return 1
}

# Collect HTML rows
declare -A ROWS_BY_SECTION
ROWS_BY_SECTION[essentials]=""
ROWS_BY_SECTION[dashboards]=""
ROWS_BY_SECTION[reports]=""
ROWS_BY_SECTION[forms]=""
ROWS_BY_SECTION[summaries]=""
ROWS_BY_SECTION[documents]=""
ROWS_BY_SECTION[catalogs]=""
ROWS_BY_SECTION[other]=""

# ---------------------------------------------------------------------------
# PAGE INDEX -- scan every page ONCE, in ONE process.
#
# emit_row spawned three python interpreters (date, title, escape) plus a
# `git log` per file. A python spawn costs ~100 ms and a `git log` ~170 ms on
# Windows, while the real work -- reading each page for its date and <title> --
# is under a second, so this was ~99.9% process overhead. On a large repo it
# pushed the run past the caller's timeout, and that failure is dangerous rather
# than merely slow: the caller sees no output and an empty diff, which looks
# exactly like "hub already up to date".
#
# The extraction rules are unchanged -- same tiers, same fallbacks, same
# escaping -- so the emitted HTML is byte-identical.
declare -A PAGE_DATE=() PAGE_TITLE=()

build_page_index() {
  local listfile="$1" p d t list_native="$1"
  # A NATIVE path for python. $listfile comes from mktemp (/tmp/...), and a native
  # Windows python can open that only because Git Bash rewrites POSIX paths in the
  # environment on the way in. With MSYS_NO_PATHCONV=1 it does not: python could
  # not open the list, the error went by, and every row fell back to its file name
  # with exit 0. cygpath -m gives C:/... form, which both sides accept; elsewhere
  # (Linux, macOS) there is no cygpath and the path is already native.
  if command -v cygpath >/dev/null 2>&1; then
    list_native=$(cygpath -m "$listfile" 2>/dev/null || printf '%s' "$listfile")
  fi
  # Unit-separator delimited, NOT tab. Tab counts as IFS *whitespace*, so bash
  # folds a run of them into one delimiter and drops empty fields: a page with
  # no in-content date would emit "path<SEP><SEP>title" and `read p d t` would
  # put the title into $d, leaving PAGE_TITLE empty -- still correct output, but
  # none of the speed-up. 0x1f is non-whitespace, so empty fields survive.
  while IFS=$'\x1f' read -r p d t; do
    [ -n "$p" ] || continue
    PAGE_DATE["$p"]="$d"
    PAGE_TITLE["$p"]="$t"
  done < <(HUB_LIST="$list_native" HUB_EXTRAS="$list_native.x" \
            HUB_DATED="$HUB_DATED" HUB_LIVE_PREFIX="$HUB_LIVE_PREFIX" \
            EXTRA_LINKS_JSON="$EXTRA_LINKS_JSON" "$PY" - <<'PY'
import html as _html
import json
import os
import re
import sys

D = r"(\d{4}-\d{2}-\d{2})"
# Same two tiers mtime_of applies to HTML, in the same order.
DATE_TIERS = [
    re.compile(r"Generated:?\s*" + D),
    re.compile(r'<meta[^>]+name="(?:generated|date|last-modified)"[^>]*content="' + D),
]
TITLE_RE = re.compile(r"<title>(.*?)</title>", re.I | re.S)

with open(os.environ["HUB_LIST"], "r", encoding="utf-8") as fh:
    paths = [ln.rstrip("\n") for ln in fh if ln.strip()]

out = []
for p in paths:
    fallback = os.path.basename(p)
    if fallback.endswith(".html"):
        fallback = fallback[: -len(".html")]
    date = ""
    title = fallback
    try:
        with open(p, "r", encoding="utf-8", errors="ignore") as fh:
            head = fh.read(400000)          # date tiers scan the first 400 KB
    except OSError:
        head = ""
    if head:
        for pat in DATE_TIERS:
            hits = pat.findall(head)
            if hits:
                date = max(hits)
                break
        # The title extractor only ever looked at the first 8 KB; keep that so
        # a stray </title> deeper in a page cannot change the answer.
        m = TITLE_RE.search(head[:8000])
        if m:
            title = m.group(1).strip()
        title = _html.unescape(title)
        title = re.sub(r"\s+", " ", title)
    out.append(f"{p}\x1f{date}\x1f{_html.escape(title, quote=True)}")

# Write BYTES, not text. On Windows python's text stdout translates "\n" to
# "\r\n", the CR survives `read` as the last character of the title field, and
# every row lands in the page with a stray carriage return inside the <a>. It
# does not render, so the page looks perfect -- but the bytes differ from what
# Linux CI produces, so the two would overwrite each other forever.
sys.stdout.buffer.write(("\n".join(out) + ("\n" if out else "")).encode("utf-8"))

# ---- Everything else this script used to start a python for (v7.7.7) -------
# Written to a side file, NUL-separated, in the order the bash below reads it:
# LIVE_URL_ROWS, RELATED_ROWS, EXTRA_LINK_ROWS for the local hub, the same for
# the live hub, then a (path, date) pair per file in HUB_DATED. Each used to be
# its own interpreter -- two row builders, two extra-links passes and up to a
# dozen mtime_of calls. The code of each is the code that ran before; only the
# transport differs. A value is what `$(...)` made of the old print(): NULs
# dropped, trailing newlines stripped, then the CR strip the bash applied. A
# builder that raises yields "", as an old one that died before its print did.

def _captured(text):
    return text.replace("\0", "").rstrip("\n").replace("\r", "")


# Live URLs — parsed from PROJECT_INDEX.md "User-Facing Dashboards & URLs" block
def live_url_rows():
    try:
        text=open("PROJECT_INDEX.md","r",encoding="utf-8").read()
    except Exception:
        return ""
    # Header match is case-insensitive: PROJECT_INDEX.md may use sentence case
    # ("## User-facing dashboards & URLs"). Without re.I the section silently never
    # matched and the whole Live URLs block was dropped from the page — a fleet scan
    # found 32 of the 64 projects carrying this section write it in sentence case.
    m=re.search(r'## User-Facing Dashboards & URLs(.*?)(?=^## |\Z)',text,re.S|re.M|re.I)
    if not m:
        return ""
    rows=[]
    for line in m.group(1).splitlines():
        line=line.strip()
        if not line.startswith("- "): continue
        body=line[2:]
        # First URL — stop at whitespace and at the punctuation that ends a markdown
        # span: ')' for [label](url), and '`' for the bare-URL-in-code-span form
        # (`- Name — `https://host/path``), which is what most PROJECT_INDEX files
        # actually use. Without the backtick the href carried a trailing ` and 404'd.
        u=re.search(r'https?://[^\s`)\]>,]+',body)
        if not u: continue
        # Prefer the markdown link text as the label. Otherwise take the text BEFORE
        # the URL — NOT body.split(":")[0], which splits on the URL's own scheme colon
        # and yields labels like "Projects catalog + capture viewer — `https".
        md=re.match(r'\[([^\]]+)\]\([^)]*\)',body)
        if md:
            label=md.group(1)
        else:
            # The separator before the URL is not part of the name: an em/en dash
            # ("Name — url") or a colon ("Name: url", the shape the old split(":")
            # parser was written for, and the label canonical's tests pin). Strip the
            # emphasis and code marks FIRST: in "- **Hub:** url" the colon sits inside
            # the bold, so a separator strip that ran first saw "**" at the end, did
            # nothing, and labelled the row "Hub:".
            # Paired emphasis anywhere in the label goes too, not only at its ends:
            # "**Staff upload** (v1, **staff** tier):" kept "Staff upload** (v1, **staff** tier".
            label=re.sub(r'(\*\*|__)(.+?)\1',r'\2',body[:u.start()])
            label=label.strip().strip('`*_ ')
            label=re.sub(r'\s*[—–:-]\s*$','',label).strip('`*_ ')
            if not label:
                # URL-FIRST entries (`- `https://host/path` → what it is`) have no text
                # before the URL, so the pre-URL label is empty. Falling back to
                # body[:60] printed a truncated copy of the URL as its own label
                # ("`https://host/path` → Cloud Run `/"). Use the text AFTER the URL —
                # the description — which is what a reader actually wants in that cell.
                tail=body[u.end():].lstrip()
                tail=re.sub(r'^[`\s]*[→—–>-]+\s*','',tail).strip('`*_ ')
                label=tail or u.group(0)
        rows.append(f'<tr><td>{_html.escape(label.strip())}</td><td><a href="{_html.escape(u.group(0))}">{_html.escape(u.group(0))}</a></td></tr>')
    return "\n".join(rows)


# Related projects — "## Relationships" block
def related_rows():
    try:
        text=open("PROJECT_INDEX.md","r",encoding="utf-8").read()
    except Exception:
        return ""
    m=re.search(r'## Relationships(.*?)(?=^## |\Z)',text,re.S|re.M)
    if not m:
        return ""
    rows=[]
    for line in m.group(1).splitlines():
        line=line.strip()
        if not line.startswith("- "): continue
        # Extract project names from "- **Depends on:** proj-a, proj-b"
        body=line[2:]
        m2=re.match(r'\*\*(Depends on|Depended on by)\*\*:\s*(.*)',body)
        if not m2: continue
        direction=m2.group(1)
        for name in [n.strip() for n in m2.group(2).split(",") if n.strip() and n.strip() != "[other projects]"]:
            rows.append(f'<tr><td>{direction}</td><td>{name}</td><td><a href="https://github.com/eukrit/{name}">repo</a></td></tr>')
    return "\n".join(rows)


# hub.extra_links → rows. `prefix` is what a repo-relative url is resolved
# against: "../" for the local hub (which sits at docs/hub.html) or the gateway
# base for the live hub. An absolute http(s) url is emitted untouched.
def extra_link_rows(prefix):
    try:
        items = json.loads(os.environ.get("EXTRA_LINKS_JSON", "[]")) or []
    except Exception:
        items = []
    rows = []
    for it in items:
        if not isinstance(it, dict):
            continue
        # Accept the spellings the fleet actually ships. A `label`-only read dropped
        # every entry in 5 repos that wrote `title` (accounting-automation 31 links,
        # wooden-products, panpruksa-website, tensile-projects, tensile-prefab) and
        # every `href` entry in the leka-* configs — silently, since a dropped entry
        # is just an absent row. check-hub-config.sh fails on an entry that resolves
        # to neither spelling, so a typo is a build error rather than a missing link.
        label = str(it.get("label") or it.get("title") or "").strip()
        url = str(it.get("url") or it.get("href") or it.get("path") or "").strip()
        if not label or not url:
            continue
        # A repo-relative url may be written with a leading "/" ("/docs/x.html";
        # tensile-technic shipped that until its v0.35.1). Joined as written it gave
        # "..//docs/x.html" locally and "<base>//docs/x.html" live, so strip it
        # before joining. The <code> cell still shows the url as the config has it.
        href = url if url.startswith(("http://", "https://")) else prefix + url.lstrip("/")
        rows.append(
            f'<tr><td><a href="{_html.escape(href)}">{_html.escape(label)}</a></td>'
            f'<td><code>{_html.escape(url)}</code></td><td></td></tr>'
        )
    return "\n".join(rows)


# mtime_of's in-content tiers, for the files it dates outside the page scan.
# Markdown and HTML tiers exactly as mtime_of's own python spells them.
MD_TIERS = [
    # Dash alternation, not a [-/en/em] character class: bracketed multibyte
    # dashes have already burned this template once (the build-summary version
    # parser), so both generator families spell it out the same explicit way.
    r"(?m)^#{1,6}\s*\[?v?\d+(?:\.\d+)*\]?\s*(?:—|–|-|:)\s*" + D,
    r"(?im)^[\s>*+|-]{0,8}(?:\*\*)?last[ -](?:updated|build|reviewed)\b\D{0,24}" + D,
]
HTML_TIERS = [
    r"Generated:?\s*" + D,
    r'<meta[^>]+name="(?:generated|date|last-modified)"[^>]*content="' + D,
]


def content_date(p):
    try:
        with open(p, "r", encoding="utf-8", errors="ignore") as f:
            text = f.read(400000)
    except Exception:
        return ""
    for pat in (HTML_TIERS if p.lower().endswith((".html", ".htm")) else MD_TIERS):
        hits = re.findall(pat, text)
        if hits:
            return max(hits)
    return ""


def _safe(fn, *a):
    try:
        return _captured(fn(*a)).encode("utf-8")
    except Exception:
        return b""


live_prefix = os.environ.get("HUB_LIVE_PREFIX", "")
fields = [_safe(live_url_rows), _safe(related_rows), _safe(extra_link_rows, "../"),
          _safe(extra_link_rows, live_prefix) if live_prefix else b""]
for p in os.environ.get("HUB_DATED", "").split("\n"):
    if p:
        fields += [p.encode("utf-8", "surrogateescape"), _safe(content_date, p)]
with open(os.environ["HUB_EXTRAS"], "wb") as fh:
    fh.write(b"".join(f + b"\0" for f in fields))
PY
  )
  # The side file: four row blocks, then (path, date) pairs -- see the python.
  local _x=()
  if [ -f "$listfile.x" ]; then
    while IFS= read -r -d '' p; do _x+=("$p"); done < "$listfile.x"
  fi
  # Too short means the python pass failed. Report it after the coverage check
  # below, whose message names the more likely cause (an unreadable page list).
  PAGE_INDEX_SIDE_FIELDS=${#_x[@]}
  [ "${#_x[@]}" -ge 4 ] || return 0
  PRE_LIVE_URL_ROWS=${_x[0]} PRE_RELATED_ROWS=${_x[1]}
  PRE_EXTRA_LINK_ROWS_LOCAL=${_x[2]} PRE_EXTRA_LINK_ROWS_LIVE=${_x[3]}
  local i
  for ((i = 4; i + 1 < ${#_x[@]}; i += 2)); do MD_DATE[${_x[i]}]=${_x[i+1]}; done
}

# Resolve the pages that carry no in-content date, using the SAME two fallbacks
# mtime_of used and in the same order, so the answer is identical by construction.
#
# A batched `git log --name-only -- "${SCAN_ROOTS[@]}"` walk looks tempting here
# and was tried first, but it is NOT equivalent to a per-file
# `git log -1 -- <path>`. Git's history simplification is applied PER PATHSPEC:
# simplifying over a root keeps a different set of commits than simplifying over
# one file under it, so a page can resolve to a different commit -- and therefore
# a different date -- depending on which way it was asked. tensile-technic hit
# exactly this and the two runs disagreed on docs/flange-configurator.html
# (2026-05-11 per-file vs 2026-06-01 batched). So each undated page still costs
# one `git log` here. In most repos that is a handful (7 of 429 in
# go-sales-orders, ~0.4 s), but a repo whose pages carry no "Generated:" stamp
# pays it for most of them: 491 of leka-projects' 572 pages, which is most of
# its ~60 s run on Windows -- the same as before this index existed. The fix for
# such a repo is a date stamp in its pages, not a batched walk.
#
# Two guards on that fallback (v7.8.15), each from a PR that stuck in
# leka-projects because docs-regen's commit-back parks the next CI runs at
# `action_required`:
#   * A page changed since HEAD is dated TODAY. Its own %cs is the PREVIOUS
#     commit's date until the change lands, so the hub committed with it was
#     stale by construction (leka-projects#1946, 2026-11-21 vs 2026-12-13).
#   * For a TRACKED page, empty `git log` output means git failed, not "no
#     history". Under memory pressure on Windows a fork fails now and then, and
#     the old `date -r` fallback then stamped the clone date on a page last
#     changed months earlier (leka-projects#1948, 2026-12-13 vs 2026-09-02).
#     Retry, then refuse to write a hub rather than guess.
declare -A HUB_DIRTY=()
if [ "$HUB_IN_GIT" = 1 ]; then
  while IFS= read -r -d '' _t; do
    HUB_DIRTY["$_t"]=1
  done < <(git diff -z --name-only HEAD -- "${SCAN_ROOTS[@]}" 2>/dev/null || true)
fi
resolve_missing_dates() {
  local p r d n
  for p in "${!PAGE_DATE[@]}"; do
    [ -n "${PAGE_DATE[$p]}" ] && continue
    r=${p#./}
    if [ -n "${HUB_DIRTY[$r]+set}" ]; then PAGE_DATE["$p"]=$TODAY; continue; fi
    d=""
    for n in 1 2 3; do
      d=$(git log -1 "${GIT_DATE_UTC[@]}" -- "$p" 2>/dev/null || true)
      [ -n "$d" ] && break
      [ -n "${HUB_TRACKED[$r]+set}" ] || break
    done
    if [ -z "$d" ] && [ -n "${HUB_TRACKED[$r]+set}" ]; then
      echo "[hub] ERROR: git log returned nothing for tracked page $r after $n tries -- refusing to date it from its mtime. Re-run the generator." >&2
      exit 1
    fi
    [ -n "$d" ] || d=$(date -r "$p" +%Y-%m-%d 2>/dev/null || echo "")
    PAGE_DATE["$p"]=$d
  done
}

emit_row() {
  local section="$1" path="$2" href="$3"
  local mtime title
  # Indexed above; fall back to the per-file path for anything not in the index
  # (keeps this correct if emit_row is ever called outside the scan loop).
  if [ -n "${PAGE_TITLE[$path]+set}" ]; then
    mtime="${PAGE_DATE[$path]}"
    title="${PAGE_TITLE[$path]}"
  else
    mtime_of "$path"; mtime=$REPLY
    local fallback
    fallback=${path##*/}; fallback=${fallback%.html}
    title=$(HUB_RAW="$fallback" "$PY" - <<'PY'
import os, sys, html
sys.stdout.buffer.write(html.escape(os.environ.get("HUB_RAW", ""), quote=True).encode("utf-8"))
PY
)
  fi
  local row="<tr><td><a href=\"${href}\">${title}</a>${BADGES[$path]-}</td><td><code>${path}</code></td><td>${mtime}</td></tr>"
  # The Architecture Summary row is promoted into the essentials block, so it is
  # kept out of Other HTML here rather than by a `| grep -v` afterwards (v7.7.7;
  # that was a subshell and an exec per hub). Same test as the grep: a row is
  # one line (titles are whitespace-collapsed), matched as a regex, unquoted.
  if [ "$section" = "other" ] && [ -n "$HUB_DROP_ARCH" ] && [[ $row =~ $HUB_ARCH_RE ]]; then
    return
  fi
  ROWS_BY_SECTION[$section]+="${row}"$'\n'
}

# What the old filter's `$(... | grep -v ...)` also did: strip the trailing
# newlines of the Other HTML bucket. Keeps the page byte-identical.
strip_other_trailing_newlines() {
  local v=${ROWS_BY_SECTION[other]}
  while [[ $v == *$'\n' ]]; do v=${v%$'\n'}; done
  ROWS_BY_SECTION[other]=$v
}
HUB_ARCH_RE='docs/architecture.html'
HUB_DROP_ARCH=""
[ -f "docs/architecture.html" ] && HUB_DROP_ARCH=1

# Scan the configured roots (docs/ plus hub.scan_extra_roots) up to 3 deep for
# .html. The hub itself lives at docs/hub.html, so a docs/ path links by its
# tail and anything outside docs/ has to climb one level first.
# Sets $REPLY rather than printing. `$(href_from_hub "$rel")` was a second
# subshell fork for every page, on top of the one classify() cost.
href_from_hub() {
  case "$1" in
    docs/*) REPLY="${1#docs/}" ;;
    *)      REPLY="../$1" ;;
  esac
}

HUB_PAGE_LIST=$(mktemp)
trap 'rm -f "$HUB_PAGE_LIST" "$HUB_PAGE_LIST.x"' EXIT

SCAN_PATHS=()
while IFS= read -r -d '' f; do
  rel="${f#./}"
  is_excluded "$rel" && continue
  hub_includable "$rel" || continue   # clean-checkout reproducibility, see above
  classify "$rel"; section="$REPLY"
  [ "$section" = "skip" ] && continue
  SCAN_PATHS+=("$rel")
  printf '%s\n' "$rel" >> "$HUB_PAGE_LIST"
done < <(find "${SCAN_ROOTS[@]}" -maxdepth 3 -type f -name "*.html" -print0 2>/dev/null | LC_ALL=C sort -z)

# Files mtime_of dates outside the scan, so build_page_index dates them in the
# same pass: the essentials markdown (add_md, add_md_abs) and the architecture row.
HUB_DATED=$'PROJECT_INDEX.md\nBUILD_LOG.md\nCHANGELOG.md\nSECURITY.md\nCOLLABORATORS.md\n.claude/PROGRESS.md\ndocs/architecture.html'
HUB_LIVE_PREFIX=""
if [ "$HUB_LIVE_ENABLED" = "true" ] && [ -n "$LIVE_URL_BASE" ]; then
  HUB_LIVE_PREFIX="${LIVE_URL_BASE%/}/"
fi
build_page_index "$HUB_PAGE_LIST"
# Never degrade silently. Every listed page must come back from the index; if the
# python pass could not run, or could not read the list, rows would quietly lose
# their titles and dates and the hub would still exit 0 -- and verify.sh would
# compare that against the committed hub and call it stale for no visible reason.
if [ "${#PAGE_TITLE[@]}" -lt "${#SCAN_PATHS[@]}" ]; then
  echo "[hub] ERROR: the page index covers ${#PAGE_TITLE[@]} of ${#SCAN_PATHS[@]} pages -- python could not read the page list ($HUB_PAGE_LIST). Refusing to write a hub with titles and dates missing." >&2
  exit 1
fi
if [ "${PAGE_INDEX_SIDE_FIELDS:-0}" -lt 4 ]; then
  echo "[hub] ERROR: the page index wrote no side file ($HUB_PAGE_LIST.x) -- refusing to write a hub without its Live URL, Related and extra-link rows." >&2
  exit 1
fi
resolve_missing_dates

for rel in ${SCAN_PATHS[@]+"${SCAN_PATHS[@]}"}; do
  classify "$rel"; section="$REPLY"
  href_from_hub "$rel"
  emit_row "$section" "$rel" "$REPLY"
done

# Essentials markdown — referenced from the Local hub only (hub.live.html omits PROGRESS.md)
ESSENTIALS_MD_ROWS=""
add_md() {
  local path="$1" label="$2"
  [ -f "$path" ] || return 0
  hub_includable "$path" || return 0
  local mtime
  mtime_of "$path"; mtime=$REPLY
  # Local hub lives at docs/hub.html → link is ../<path>
  ESSENTIALS_MD_ROWS+="<tr><td><a href=\"../${path}\">${label}</a></td><td><code>${path}</code></td><td>${mtime}</td></tr>"$'\n'
}
add_md "PROJECT_INDEX.md" "Project Index"
add_md "BUILD_LOG.md"     "Build Log"
add_md "CHANGELOG.md"     "Changelog"
add_md "SECURITY.md"      "Security Surface"
add_md "COLLABORATORS.md" "Collaborators & Access"
# Listed only where git TRACKS it (hub_includable). It is gitignored in every
# repo scaffolded from claude-template-v6, so there it never appears: a CI
# checkout cannot have it on disk, and listing it from a developer's machine made
# verify.sh's freshness check fail permanently (go-access-gateway PR #127). A
# repo that commits its PROGRESS.md gets the row, because a clean checkout has it.
add_md ".claude/PROGRESS.md" "Progress (local)"

# Architecture summary lives at docs/architecture.html — already swept up by the
# HTML scan loop above, but we want it sorted into the essentials block alongside
# build-summary.html. Promote via classification override.
ARCHITECTURE_HTML_ROW=""
if [ -f "docs/architecture.html" ]; then
  mtime_of "docs/architecture.html"; arch_mtime=$REPLY
  ARCHITECTURE_HTML_ROW="<tr><td><a href=\"architecture.html\">Architecture Summary</a></td><td><code>docs/architecture.html</code></td><td>${arch_mtime}</td></tr>"$'\n'
  # Also remove it from the 'other' bucket if classified there (emit_row
  # already skipped the row; this finishes what the old grep filter did).
  strip_other_trailing_newlines
fi

# Live URLs — parsed from PROJECT_INDEX.md "User-Facing Dashboards & URLs" block
LIVE_URL_ROWS=""
if [ -f "PROJECT_INDEX.md" ]; then
  # Built by build_page_index's python pass (live_url_rows there).
  LIVE_URL_ROWS=$PRE_LIVE_URL_ROWS
fi

# Related projects
RELATED_ROWS=""
if [ -f "PROJECT_INDEX.md" ]; then
  # Built by build_page_index's python pass (related_rows there).
  RELATED_ROWS=$PRE_RELATED_ROWS
fi

# The local hub sits at docs/hub.html, so ../ reaches the repo root. The live hub is
# served from a URL where that path does not exist; the live branch overrides this.
INDEX_HREF="../PROJECT_INDEX.md"

# hub.extra_links → rows. `prefix` is what a repo-relative url is resolved
# against: "../" for the local hub (which sits at docs/hub.html) or the gateway
# base for the live hub. An absolute http(s) url is emitted untouched.
EXTRA_LINK_ROWS=""
# Both prefixes are built by build_page_index's python pass (extra_link_rows
# there); the live one only when the live hub is written.
build_extra_links() {
  case "$1" in
    local) EXTRA_LINK_ROWS=$PRE_EXTRA_LINK_ROWS_LOCAL ;;
    live)  EXTRA_LINK_ROWS=$PRE_EXTRA_LINK_ROWS_LIVE ;;
  esac
}

# Emit a section block only if it has rows.
#
# ---- Two small heredocs around a printf, never one holding $rows ----
# Git Bash (bash 5.3.9, MSYS runtime 3.6.7) sends a heredoc of up to 65,664
# bytes through a pipe that it fills BEFORE starting the reader, and a Windows
# pipe holds 65,536. A heredoc body of 65,537-65,664 bytes therefore blocks
# forever in that write: no error, no output, `cat` never starts, and the hub
# is left truncated at the start of that section. One byte either side
# completes, and here-strings (<<<) fall in the same window. Linux is not
# affected, so CI can never show it. Measured on NUC11, 2026-09-16; same defect
# and same fix as generate-build-summary.sh.
#
# One section block used to be one heredoc, so any single section whose block
# (`  <h2>` through `  </table>\n`) landed in the window hung hub generation --
# and verify.sh regenerates the hub on every run. Reports sections already pass
# through it as a repo grows (go-sales-orders: 70,939 bytes local, 87,859 live).
# $rows is the only part that grows, so it goes out through printf (a builtin,
# no pipe) and each heredoc stays a few hundred bytes.
#
# The bytes are identical to the one-heredoc form. Its `${rows}    </tbody>`
# line put `    </tbody>` straight after $rows with NO newline in between, so
# printf '%s' adds none either: $rows built by emit_row ends in its own newline,
# while LIVE_URL_ROWS, RELATED_ROWS, EXTRA_LINK_ROWS and the
# architecture-filtered `other` bucket come out of $(...) with the trailing
# newline stripped, and in those `    </tbody>` lands on the last row's line --
# exactly as it always has. The tail heredoc is quoted: it expands nothing.
#
# The two heredocs are read by the `read` BUILTIN, not `cat` (v7.7.7): each
# `cat` was a process, 2 per section and 22 per hub, ~0.1 s apiece on an idle
# Windows box and over a second on a loaded one. IFS= keeps every space, -r
# every backslash, and -d '' reads to EOF keeping the trailing newline; it
# returns 1 at EOF, hence `|| :`. The bytes printed are the bytes cat printed.
section_block() {
  local title="$1" rows="$2" headers="$3" _sb
  if [ -n "$rows" ]; then
    IFS= read -r -d '' _sb <<SEC || :
  <h2>${title}</h2>
  <table>
    <thead><tr>${headers}</tr></thead>
    <tbody>
SEC
    printf '%s' "$_sb"
    printf '%s' "$rows"
    IFS= read -r -d '' _sb <<'SEC' || :
    </tbody>
  </table>
SEC
    printf '%s' "$_sb"
  fi
}

# CSS/header shared by both variants
HEAD_CSS='<style>
  body{font-family:-apple-system,Segoe UI,Roboto,sans-serif;max-width:960px;margin:2rem auto;padding:0 1rem;color:#1a1a1a}
  h1{margin-bottom:.25rem}
  h2{margin-top:2rem;border-bottom:1px solid #eee;padding-bottom:4px}
  .meta{color:#666;font-size:.9rem;margin-bottom:1.5rem}
  .toggle{background:#f9fafb;border:1px solid #e5e7eb;border-radius:8px;padding:.5rem 1rem;margin-bottom:1rem;font-size:.9rem}
  .gateway-bar{background:#1f2937;color:#f9fafb;border-radius:8px;padding:.55rem 1rem;margin-bottom:1rem;font-size:.9rem;display:flex;align-items:center;gap:.5rem}
  .gateway-bar a{color:#93c5fd;text-decoration:none;font-weight:600}
  .gateway-bar a:hover{text-decoration:underline}
  .gateway-bar .sep{opacity:.5}
  table{width:100%;border-collapse:collapse;margin-top:.5rem}
  th,td{text-align:left;padding:8px 12px;border-bottom:1px solid #eee;vertical-align:top}
  th{background:#fafafa;font-weight:600}
  code{background:#f4f4f5;padding:1px 6px;border-radius:4px;font-size:.9em}
  a{color:#2563eb;text-decoration:none}
  a:hover{text-decoration:underline}
</style>'

write_hub() {
  local out="$1" variant="$2" toggle_html="$3" url_prefix="$4" _wh
  # HEAD and FOOT stay heredocs because they expand only bounded values (name,
  # URLs, date, fixed CSS, one toggle line). Anything that grows with docs/
  # goes through section_block's printf -- see the window note above it, and
  # tests/test_hub_page_heredoc_window.py, which fails if that ever changes.
  #
  # noindex: a hub is an internal index of one project's pages. The gateway
  # serves it behind sign-in, but a copy that is ever reachable without one (a
  # `public` page, a mis-set bucket) must still not be indexed. The gateway
  # adds `X-Robots-Tag: noindex, nofollow` to anonymous responses; this tag
  # travels with the file, so it holds wherever the file ends up.
  {
    # read + printf rather than cat: see the note above section_block.
    IFS= read -r -d '' _wh <<HEAD || :
<!doctype html>
<html lang="en"><head><meta charset="utf-8"/>
<meta name="robots" content="noindex, nofollow">
<title>${PROJECT_NAME} — Hub Page ${variant}</title>
${HEAD_CSS}
</head><body>
<div class="gateway-bar">
  <a href="${GATEWAY_PROJECT_URL}">↗ Open ${PROJECT_NAME} in Access Gateway</a>
  <span class="sep">·</span>
  <a href="${GATEWAY_DIRECTORY_URL}">Workspace directory</a>
</div>
<h1>${PROJECT_NAME} <span style="font-weight:400;color:#666">— Hub Page ${variant}</span></h1>
<div class="meta">Generated ${HUB_GENERATED} · See <a href="${INDEX_HREF}">PROJECT_INDEX.md</a> · Rule 13 · The three first-class artifacts (Build Log · Build Summary · Architecture Summary) appear under <em>Project essentials</em>.</div>
${toggle_html}
HEAD
    printf '%s' "$_wh"
    section_block "Project essentials" "${ESSENTIALS_MD_ROWS}${ARCHITECTURE_HTML_ROW}${ROWS_BY_SECTION[essentials]}" "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Dashboards"         "${ROWS_BY_SECTION[dashboards]}" "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Reports"            "${ROWS_BY_SECTION[reports]}"    "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Forms"              "${ROWS_BY_SECTION[forms]}"      "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Summaries"          "${ROWS_BY_SECTION[summaries]}"  "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Documents"          "${ROWS_BY_SECTION[documents]}"  "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Catalogs"           "${ROWS_BY_SECTION[catalogs]}"   "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Other HTML"         "${ROWS_BY_SECTION[other]}"      "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Extra links"        "${EXTRA_LINK_ROWS}"             "<th>Title</th><th>Path</th><th>Updated</th>"
    section_block "Live URLs"          "${LIVE_URL_ROWS}"               "<th>Name</th><th>URL</th>"
    section_block "Related projects"   "${RELATED_ROWS}"                "<th>Direction</th><th>Project</th><th>Link</th>"
    IFS= read -r -d '' _wh <<FOOT || :
<p class="meta">Regenerated by <code>${GENERATOR_PATH}</code>. Do not edit by hand — edit <code>hub.config.json</code> or the source sub-pages.</p>
</body></html>
FOOT
    printf '%s' "$_wh"
  } > "$out"
}

# ---- "Generated" stamp ------------------------------------------------------
# The newest date the hub lists, NOT the wall clock. A wall-clock stamp made
# every regeneration on a later day -- or in ICT versus UTC on the same day --
# differ from the committed hub with nothing else changed, and docs-regen
# opened a PR for it. The newest row date moves exactly when content does.
# Fallbacks, for a hub that lists no dated row: HEAD's commit date in UTC, then
# TODAY (outside git, where nothing else can be known).
HUB_GENERATED=""
for _d in "${PAGE_DATE[@]}" "${MTIME_MEMO[@]}"; do
  [[ $_d =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
  [[ $_d > $HUB_GENERATED ]] && HUB_GENERATED=$_d
done
if [ -z "$HUB_GENERATED" ] && [ "$HUB_IN_GIT" = 1 ]; then
  HUB_GENERATED=$(git log -1 "${GIT_DATE_UTC[@]}" HEAD 2>/dev/null || true)
fi
[ -n "$HUB_GENERATED" ] || HUB_GENERATED=$TODAY

# Local hub
TOGGLE_LOCAL=""
# Rule 14: <base>/ resolves to the project hub for every backend kind. /hub is not
# a route anywhere - gateway.goco.bz/hub answers 404, unauthenticated, to this day.
if [ "$HUB_LIVE_ENABLED" = "true" ] && [ -n "$LIVE_URL_BASE" ]; then
  TOGGLE_LOCAL="<div class=\"toggle\">Viewing <strong>Hub Page Local</strong> · <a href=\"${LIVE_URL_BASE%/}/\">View Hub Page Live →</a></div>"
fi
# Local hub sits at docs/hub.html, so a repo-relative extra link climbs one level.
build_extra_links local
write_hub "docs/hub.html" "Local" "$TOGGLE_LOCAL" ""

# Counted in bash rather than with `$(wc -l < ...)`: both count newlines, and
# the page always ends with one, so the number is unchanged and the fork is not.
_hub_lines=0
while IFS= read -r _; do _hub_lines=$((_hub_lines + 1)); done < docs/hub.html
echo "[OK] docs/hub.html regenerated ($_hub_lines lines)"

# Live hub — rewrite relative hrefs to absolute using LIVE_URL_BASE
if [ "$HUB_LIVE_ENABLED" = "true" ] && [ -n "$LIVE_URL_BASE" ]; then
  BASE="${LIVE_URL_BASE%/}"
  # Rebuild rows with absolute URLs for sub-pages
  for k in "${!ROWS_BY_SECTION[@]}"; do ROWS_BY_SECTION[$k]=""; done
  # Reuses the index and page list already built for the local hub, so this
  # second pass costs no extra processes.
  for rel in ${SCAN_PATHS[@]+"${SCAN_PATHS[@]}"}; do
    classify "$rel"; section="$REPLY"
    # KEEP the docs/ prefix. Both gateway backends serve it there:
    #   cloud_run  - the service routes /docs/<path> (survey's src/main.py does)
    #   gcs_bucket - sync-pages-to-gcs.sh syncs into gs://<id>-pages/docs/
    # Stripping it produced <base>/build-summary.html, which 404s on both. Every
    # live hub carried those links until go-access-gateway v0.53.0; see
    # tests/test_hub_live_urls.sh. A scan_extra_roots path keeps its full
    # repo-relative path the same way.
    emit_row "$section" "$rel" "${BASE}/${rel}"
  done
  # Same promotion as the local hub: the essentials block carries the
  # Architecture Summary row, so it must not also appear under Other HTML. The
  # live pass rebuilt the buckets and, until v0.84.0, never re-applied this, so
  # every hub.live.html listed docs/architecture.html twice.
  if [ -f "docs/architecture.html" ]; then
    strip_other_trailing_newlines   # emit_row skipped the row itself
  fi
  # Essentials — link to GitHub blob URLs for markdown
  ESSENTIALS_MD_ROWS=""
  # Parameter expansion, not a `| sed` -- one fork fewer, same rewrite (the form
  # generate-build-summary.sh uses for the same URL).
  REPO_URL=$(git config --get remote.origin.url 2>/dev/null || true)
  REPO_URL=${REPO_URL/git@github.com:/https://github.com/}
  REPO_URL=${REPO_URL%.git}
  # Ref used in the blob permalinks below. The LITERAL string "HEAD", not a
  # branch name: GitHub resolves /blob/HEAD/<path> server-side to whatever the
  # repository's default branch is at click time -- `main` and `master` alike.
  #
  # It used to be `git rev-parse --abbrev-ref HEAD`, which baked whichever branch
  # happened to regenerate the hub into docs/hub.live.html -- a COMMITTED, gateway-
  # served page. go-access-gateway v0.19.1 (#88) was cut from a feature branch and
  # published /blob/claude/surgical-region-sweep/... links that 404'd the moment
  # that branch was deleted on merge; go-sales-orders shipped a hub.live.html
  # pointing at `claude/escape-build-summary-cells` for six days.
  #
  # Resolving the default branch client-side does NOT fix that. claude-template-v6
  # tried origin/HEAD, then origin/main|master, then `main`. In any clone made from
  # a LOCAL checkout (`git clone --shared`, a bundle, the fleet healer's recipe)
  # origin/HEAD names whatever branch the SOURCE checkout had out, so the feature
  # branch came straight back: /blob/claude/unify-hub-arch-generators/... and, on
  # leka-projects, /blob/claude/vinci-pi-vs-boq-price-lock/... (found in review of
  # go-access-gateway v0.84.0). Where origin/HEAD is absent the chain fell back to
  # `main`, which a fresh CI checkout and a dev clone of a master-default repo
  # disagreed about. "HEAD" reads no git state at all, so it is byte-identical in
  # every checkout and verify.sh can gate hub.live.html on it.
  #
  # HUB_DEFAULT_BRANCH overrides it, for a repo that publishes from a branch that
  # is not its GitHub default (tensile-projects' #207/#208). An empty value is
  # ignored. generate-build-summary.sh's /commits/HEAD link reuses this BLOB_REF
  # reasoning; keep the two in step.
  BLOB_REF="${HUB_DEFAULT_BRANCH:-HEAD}"
  add_md_abs() {
    local path="$1" label="$2"
    [ -f "$path" ] || return 0
    local mtime
    mtime_of "$path"; mtime=$REPLY
    local url="${REPO_URL}/blob/${BLOB_REF}/${path}"
    ESSENTIALS_MD_ROWS+="<tr><td><a href=\"${url}\">${label}</a></td><td><code>${path}</code></td><td>${mtime}</td></tr>"$'\n'
  }
  add_md_abs "PROJECT_INDEX.md" "Project Index"
  add_md_abs "BUILD_LOG.md"     "Build Log"
  add_md_abs "CHANGELOG.md"     "Changelog"
  add_md_abs "SECURITY.md"      "Security Surface"
  add_md_abs "COLLABORATORS.md" "Collaborators & Access"
  # The essentials architecture row was built relative for the local hub (it sits
  # beside hub.html); the live hub needs it absolute and under /docs/ like the rest.
  if [ -f "docs/architecture.html" ]; then
    mtime_of "docs/architecture.html"
    ARCHITECTURE_HTML_ROW="<tr><td><a href=\"${BASE}/docs/architecture.html\">Architecture Summary</a></td><td><code>docs/architecture.html</code></td><td>${REPLY}</td></tr>"$'\n'
  fi
  # ../PROJECT_INDEX.md resolves against the gateway root on the live hub, where no
  # such path exists. Use the blob URL the other markdown essentials already use.
  INDEX_HREF="${REPO_URL}/blob/${BLOB_REF}/PROJECT_INDEX.md"
  TOGGLE_LIVE="<div class=\"toggle\">Viewing <strong>Hub Page Live</strong> · <a href=\"hub.html\">← View Hub Page Local</a></div>"
  # Live hub resolves repo-relative extra links against the gateway base.
  build_extra_links live
  write_hub "docs/hub.live.html" "Live" "$TOGGLE_LIVE" "$BASE"
  _live_lines=0
  while IFS= read -r _; do _live_lines=$((_live_lines + 1)); done < docs/hub.live.html
  echo "[OK] docs/hub.live.html regenerated ($_live_lines lines)"
fi
