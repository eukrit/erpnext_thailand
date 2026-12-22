#!/usr/bin/env bash
# generate-architecture-page.sh — Emit docs/architecture.html from PROJECT_INDEX.md.
#
# Per Rule 4 (refresh): every project has three first-class artifacts —
#   1. Build Log         (BUILD_LOG.md / CHANGELOG.md, markdown, append-only)
#   2. Build Summary     (docs/build-summary.html, latest build status with badge)
#   3. Architecture Summary (docs/architecture.html, this file's output)
#
# ONE copy, two homes (Rule 21): canonical in go-access-gateway/scripts/, adopted
# byte-identically by claude-template-v6/scripts/. The two had forked (324 changed
# lines); this file is the union of both, and each fork's generator tests are
# ported to the other repo under the same names. Edit it in go-access-gateway.
#
# Source-of-truth is PROJECT_INDEX.md. We pull these sections and lay them out:
#   - Status        → header card (bullets)
#   - Directory Map → table
#   - Databases & Data Stores → table, else bullets, else "None declared."
#   - Cloud Build & CI/CD → bullets
#   - Scheduled / Cron / Cloud Scheduler → table
#   - Connectors    → grouped list
#   - Security Surface → table, else bullets, else "No security surface declared."
#   - Relationships → cross-links (bullets)
#   - Architecture Notes → passed through (### subheads, bullets, paragraphs);
#                          omitted entirely when the section is absent
#
# Heading lookup is CASE-INSENSITIVE: the template writes these in sentence
# case ("## Databases & data stores") while the names above are Title Case.
# Bullets may wrap onto indented continuation lines; fenced code blocks under
# a bullet are skipped, not folded into it. Rule 10 does not dictate the shape
# of PROJECT_INDEX.md, and every place this renderer was strict about casing or
# formatting, it printed "not declared" over content that was in fact there.
#
# Hand-curated escape hatch: if docs/architecture.html starts with the literal
# comment "<!-- HAND-CURATED -->" the generator leaves it alone and exits 0.
#
# Usage:  ./generate-architecture-page.sh [PROJECT_PATH]   (defaults to $PWD)

set -euo pipefail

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
[ -n "$PY" ] || { echo "[architecture] ERROR: no 'python3' or 'python' on PATH — install Python or add it to PATH." >&2; exit 1; }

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
# invocation `scripts/generate-architecture-page.sh .` used to set PROJECT_NAME
# to "." and publish `<title>. — Architecture Summary</title>` into a committed,
# gateway-served page. Same class as the worktree leak handled just below: a
# wrong name lands silently in the artifact rather than failing.
PROJECT_PATH="$PWD"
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
# Identical ladder to generate-build-summary.sh, which has carried it since the
# leka-fence #13 / data-communications #115 fixes while this page and the hub
# kept resolving the name from the filesystem path alone. That split is the bug:
# in one checkout the three first-class artifacts could disagree about what the
# project is called, and only build-summary was right.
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
  # template identity (Rule 0 — goco-project-template is never a project name).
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

# (3) Handles both https://host/owner/repo(.git) and git@host:owner/repo(.git).
# A result still holding ":" or whitespace means the URL had no path to split,
# so keep the previous layer rather than stamping a hostname into the page.
_ru=$(git remote get-url origin 2>/dev/null || true)
if [ -n "$_ru" ]; then
  _basename_var _rn "${_ru%.git}"
  case "$_rn" in *:*|*' '*) _rn="" ;; esac
  if _name_ok "$_rn"; then PROJECT_NAME="$_rn"; fi
fi

# (4) sed, not grep -P: PCRE grep dies under non-UTF8 locales (Git Bash).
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

# (6) Top-level "project" wins; otherwise gateway.project_id. The first pattern
# cannot match "project_id" — the literal quote after `project` differs.
# (7) display_name then outranks every inferred source.
if [ -f hub.config.json ]; then
  _json_field_var _hcn hub.config.json '.*"project"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if ! _name_ok "$_hcn"; then
    _json_field_var _hcn hub.config.json '.*"project_id"[[:space:]]*:[[:space:]]*"([^"]+)"'
  fi
  if _name_ok "$_hcn"; then PROJECT_NAME="$_hcn"; fi
  # Top-level "title" (two-space indent, never a nested one), as in generate-hub-page.sh.
  _json_field_var _tn hub.config.json '^  "title"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if _name_ok "$_tn"; then PROJECT_NAME="$_tn"; fi
  _json_field_var _dn hub.config.json '.*"display_name"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if _name_ok "$_dn"; then PROJECT_NAME="$_dn"; fi
fi

# PROJECT_NAME stays RAW here. The generator below passes it to python as argv
# and that path already calls html.escape(project) at both sinks, so escaping it
# in the shell would double-escape an "&" in a display_name. The one sink python
# does not own is the no-PROJECT_INDEX.md placeholder heredoc, which interpolates
# straight into HTML — that one gets its own escaped copy.
PROJECT_NAME_HTML=$(printf '%s' "$PROJECT_NAME"   | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g')
# ---- Generator path, for the page footer ------------------------------------
# The footer names the script that wrote the page. It was the literal
# "scripts/generate-architecture-page.sh", which is false wherever this file is
# vendored at another path — the site-starter family (tensile-technic-website and
# every Trak site) keeps it at scripts/ci/. A repo adopting canonical under
# Rule 21 then had to choose between editing that line, which makes its copy one
# more distinct version of a shared script, and publishing a footer that names a
# file the repo does not have. generate-build-summary.sh fixed this for itself in
# v0.42.0 and generate-hub-page.sh in v0.53.x; this page was the last of the
# three still hardcoding it, so the three artifacts disagreed about where their
# own generators live.
#
# So it is derived from where this script actually is, relative to the project.
# The literal remains the fallback for a script that is not inside the project it
# is generating for: publish-generated-hub.sh runs these against a staging copy.
# Both sides come from `pwd -P`, so a symlinked or differently-spelled path to the
# same directory still compares equal.
GENERATOR_PATH="scripts/generate-architecture-page.sh"
_proj_dir=$(pwd -P)
case "$_self_dir" in
  "$_proj_dir")   GENERATOR_PATH="$_self_name" ;;
  "$_proj_dir"/*) GENERATOR_PATH="${_self_dir#"$_proj_dir"/}/$_self_name" ;;
esac
# Same split as PROJECT_NAME above: python escapes its own sink, the placeholder
# heredoc needs a pre-escaped copy.
GENERATOR_PATH_HTML=$(printf '%s' "$GENERATOR_PATH" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g')

# `printf '%(fmt)T'` is a bash builtin (4.2+; this script already requires 4.3
# for namerefs) calling the same strftime in the same local timezone as
# `date +%Y-%m-%d`, with no fork. -1 means "now".
printf -v TODAY '%(%Y-%m-%d)T' -1
OUT="docs/architecture.html"

[ -d docs ] || mkdir -p docs

if [ -f "$OUT" ] && head -1 "$OUT" | grep -q "HAND-CURATED"; then
  echo "[architecture] $OUT is hand-curated — skipping."
  exit 0
fi

if [ ! -f PROJECT_INDEX.md ]; then
  echo "[architecture] no PROJECT_INDEX.md — emitting placeholder."
  cat > "$OUT" <<HTML
<!doctype html>
<html lang="en"><head><meta charset="utf-8"/>
<title>${PROJECT_NAME_HTML} — Architecture Summary</title>
<style>body{font-family:-apple-system,Segoe UI,Roboto,sans-serif;max-width:960px;margin:2rem auto;padding:0 1rem;color:#1a1a1a}</style>
</head><body>
<h1>${PROJECT_NAME_HTML} — Architecture Summary</h1>
<p>No <code>PROJECT_INDEX.md</code> present. Create one from <code>Credentials Claude Code/Instructions/PROJECT_INDEX.template.md</code> and re-run <code>${GENERATOR_PATH_HTML}</code>.</p>
</body></html>
HTML
  exit 0
fi

"$PY" - "$PROJECT_NAME" "$TODAY" "$OUT" "$GENERATOR_PATH" <<'PY'
import sys, re, html, pathlib, json
project, today, out, generator = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
txt = pathlib.Path("PROJECT_INDEX.md").read_text(encoding="utf-8", errors="ignore")

def section(name):
    # re.I is load-bearing. The section names this script asks for are Title
    # Case, but the PROJECT_INDEX.md template writes them in sentence case
    # ("## Directory map", "## Databases & data stores", "## Security surface",
    # "## Scheduled / cron / Cloud Scheduler"). Measured across the workspace on
    # 2026-09-12: 76 repos use "Directory map", 76 "Security surface", 75
    # "Databases & data stores", 70 "Scheduled / cron / Cloud Scheduler". Under
    # case-sensitive matching each of those resolved to "", so a populated
    # PROJECT_INDEX.md published as "No directory map declared." / "None
    # declared." — 49 repos were dropping a Databases section that had real
    # content in it, which is a larger silent data loss than the `or`/ternary
    # precedence bug below and hides it completely.
    #
    # 41 of the 112 fleet copies already carried this fix (claude-template-v5
    # and -v6 among them) but it had never been brought back to the canonical
    # copy — exactly the one-repo-fix problem Rule 21 exists to stop. Matching
    # case-insensitively repairs those projects on their next regeneration,
    # with no heading edits anywhere.
    m = re.search(rf'^##\s+{re.escape(name)}\b(.*?)(?=^##\s+|\Z)', txt, re.S | re.M | re.I)
    return m.group(1).strip() if m else ""

def md_table_to_rows(md):
    # Deliberately NOT given the continuation-joining that md_list() has. A
    # markdown table row must be one line, so a wrapped one is malformed rather
    # than common — and the workspace bears that out: a scan on 2026-09-12 of
    # every section this script reads found exactly one non-"|" line following
    # a table row, and it was a bullet opening the next block, not a wrapped
    # cell. Joining here would have folded that bullet into the table instead.
    rows = []
    for line in md.splitlines():
        line = line.strip()
        if not line.startswith("|"): continue
        cells = [c.strip() for c in line.strip("|").split("|")]
        # Skip header separator like |---|---|
        if all(re.fullmatch(r":?-+:?", c or "") for c in cells): continue
        rows.append(cells)
    return rows

def md_list(md):
    # A bullet that wraps onto a second line is one item, not a truncated one.
    # This used to keep only lines starting with "- " and drop every
    # continuation, so any wrapped bullet published cut off mid-sentence —
    # trakswing-website's Cloud Build section shipped "push to main,
    # cloudbuild-web.yaml," and "only needed when the". Measured across the
    # workspace on 2026-09-12: 566 wrapped continuation lines sit in the
    # sections this script reads, so the truncation was the norm, not an edge.
    #
    # A line continues the previous item when it is indented, non-empty, and
    # opens no new block. A blank line ends the item, which keeps the rule on
    # wrapped prose and off the second paragraph of a list item.
    #
    # Fenced code blocks are skipped rather than joined. An indented ``` fence
    # can follow a bullet with no blank line between (areda-aqara's Cloud Build
    # section does exactly that), and folding a multi-line gcloud invocation
    # into the bullet text would be a worse defect than the truncation this
    # fixes. Skipping preserves the previous behaviour for fenced content.
    items = []
    in_fence = False
    prev_blank = False
    for line in md.splitlines():
        s = line.strip()
        if s.startswith("```"):
            in_fence = not in_fence
            prev_blank = False
            continue
        if in_fence:
            continue
        if not s:
            prev_blank = True
            continue
        if s.startswith("- "):
            items.append(s[2:])
            prev_blank = False
            continue
        if (items and not prev_blank and line[:1] in " \t"
                and not s.startswith(("|", "#", "* ", "+ "))
                and not re.match(r"\d+\.\s", s)):
            items[-1] = items[-1].rstrip() + " " + s
        prev_blank = False
    return items

def linkify(s):
    s = html.escape(s, quote=False)
    s = re.sub(r'\[([^\]]+)\]\(([^)]+)\)', r'<a href="\2">\1</a>', s)
    s = re.sub(r'(?<![\">])(https?://[^\s<)]+)', r'<a href="\1">\1</a>', s)
    s = re.sub(r'`([^`]+)`', r'<code>\1</code>', s)
    s = re.sub(r'\*\*([^*]+)\*\*', r'<strong>\1</strong>', s)
    # _italic_ — matches render_ul() in generate-build-summary.sh. The word-char
    # guards keep snake_case identifiers (foo_bar_baz) from being eaten, and the
    # "/" guards keep path segments (`x/_tmp_/`) whole. Applied only OUTSIDE code
    # spans and links: run over the whole string it put <em> inside <code>
    # (`gs://x/_tmp_/`) and inside an href (a /_static_/ URL), breaking both.
    parts = re.split(r'(<code>.*?</code>|<a\s[^>]*>.*?</a>)', s)
    for i in range(0, len(parts), 2):
        parts[i] = re.sub(r'(?<![\w`/])_([^_\s][^_]*)_(?![\w/])', r'<em>\1</em>', parts[i])
    return "".join(parts)

# --- pull sections -----------------------------------------------------
status_md       = section("Status")
dirmap_md       = section("Directory Map")
db_md           = section("Databases & Data Stores")
conn_md         = section("Connectors (external services — API-first per Rule 7)") or section("Connectors")
rel_md          = section("Relationships")
sec_md          = section("Security Surface")
ci_md           = section("Cloud Build & CI/CD")
sched_md        = section("Scheduled / Cron / Cloud Scheduler")
# Free-form escape hatch. The eight sections above are fixed, so project-specific
# architecture prose had nowhere to live and was being hand-edited straight into
# the generated HTML — where the next regeneration silently deleted it
# (data-communications carried a hand-written "Outreach Automation" block this
# way). Anything under '## Architecture Notes' in PROJECT_INDEX.md is rendered
# here, so that prose survives regeneration and stays version-tracked in
# PROJECT_INDEX.md, which Rule 10 already makes the source of truth.
notes_md        = section("Architecture Notes")

# --- header card ----
status_html = "".join(f"<li>{linkify(i)}</li>" for i in md_list(status_md)) or "<li>(no Status section)</li>"

# --- generic table renderer ----
def table_html(md, default=""):
    rows = md_table_to_rows(md)
    if not rows:
        return f"<p class='meta'>{default}</p>" if default else ""
    head, *body = rows
    th = "".join(f"<th>{linkify(c)}</th>" for c in head)
    trs = "".join("<tr>" + "".join(f"<td>{linkify(c)}</td>" for c in r) + "</tr>" for r in body if r and any(r))
    return f"<table><thead><tr>{th}</tr></thead><tbody>{trs}</tbody></table>"

def bullets_html(md):
    return "<ul>" + "".join(f"<li>{linkify(i)}</li>" for i in md_list(md)) + "</ul>"

def table_or_bullets(md, empty):
    """Render a section that may be written either way: table first, then
    bullets, then the placeholder.

    Both call sites used to inline this choice in the f-string below, and the
    Databases one was wrong:

        {table_html(db_md) or '<ul>'... if md_list(db_md) else "None declared."}

    A conditional expression binds looser than `or`, so Python parsed that as
    `(table_html(db_md) or '<ul>'...) if md_list(db_md) else "None declared."`
    — the TABLE was emitted only when the section ALSO contained a `- ` bullet.
    A section that is purely a table, which is the shape this script's own
    header comment prescribes, fell through to the placeholder and the table
    was discarded. trakswing-website published "None declared" while holding a
    Firestore database of PII and a GCS bucket.

    Security Surface had the mirror-image defect: table-only, so a section
    written as bullets rendered "No security surface declared." Same silent
    drop, opposite input. Both now share this one explicit ladder.

    NOTE: this must be defined AFTER table_html — putting it up with the
    section variables raises NameError.
    """
    if md_table_to_rows(md):
        return table_html(md)
    if md_list(md):
        return bullets_html(md)
    return f"<p class='meta'>{empty}</p>"

db_html  = table_or_bullets(db_md,  "None declared.")
sec_html = table_or_bullets(sec_md, "No security surface declared.")

# --- connectors: keep markdown structure (subheaders + bullets) ----
def connectors_html(md):
    if not md: return ""
    out = []
    for line in md.splitlines():
        s = line.rstrip()
        if s.startswith("### "):
            out.append(f"<h3>{html.escape(s[4:])}</h3><ul>")
        elif s.startswith("- "):
            out.append(f"<li>{linkify(s[2:])}</li>")
        elif s == "":
            if out and out[-1].endswith("</li>"): out.append("</ul>")
        else:
            pass
    if out and not out[-1].endswith("</ul>"): out.append("</ul>")
    return "".join(out)

# --- relationships: bullets ----
def relationships_html(md):
    items = md_list(md)
    if not items: return "<p class='meta'>No declared relationships.</p>"
    return "<ul>" + "".join(f"<li>{linkify(i)}</li>" for i in items) + "</ul>"

def notes_html(md):
    """Render '## Architecture Notes' — '###' subheads, '-' bullets, paragraphs.

    Deliberately minimal: enough for the prose that was previously hand-edited
    into the generated HTML, without pulling in a markdown dependency.
    """
    if not md.strip():
        return ""
    out, para, bullets = [], [], []
    def flush():
        if bullets:
            out.append("<ul>" + "".join(f"<li>{linkify(b)}</li>" for b in bullets) + "</ul>")
            bullets.clear()
        if para:
            out.append(f"<p>{linkify(' '.join(para))}</p>")
            para.clear()
    for raw in md.splitlines():
        s = raw.strip()
        if not s:
            flush()
        elif s.startswith("### "):
            flush(); out.append(f"<h3>{linkify(s[4:])}</h3>")
        elif s.startswith("- "):
            if para: flush()
            bullets.append(s[2:])
        else:
            if bullets: flush()
            para.append(s)
    flush()
    return "".join(out)

# Pre-rendered so the no-notes case contributes nothing at all to the page — an
# inline conditional in the f-string still emits its own newline. Must sit below
# notes_html(): a declaration-site version only appeared to work because the
# else-branch short-circuits for projects that have no Architecture Notes.
notes_section   = ("\n\n<h2>Architecture Notes</h2>" + notes_html(notes_md)) if notes_md.strip() else ""

# --- emit ----
HTML = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"/>
<title>{html.escape(project)} — Architecture Summary</title>
<style>
  body {{ font-family: -apple-system, Segoe UI, Roboto, sans-serif; max-width: 1040px; margin: 2rem auto; padding: 0 1rem; color: #1a1a1a; }}
  h1 {{ margin-bottom: 0.25rem; }}
  h2 {{ margin-top: 2rem; border-bottom: 1px solid #eee; padding-bottom: 4px; }}
  h3 {{ margin-top: 1.5rem; color: #374151; }}
  .meta {{ color: #666; font-size: 0.9rem; margin-bottom: 1.5rem; }}
  .card {{ background: #f9fafb; border: 1px solid #e5e7eb; border-radius: 8px; padding: 1rem 1.25rem; }}
  table {{ width: 100%; border-collapse: collapse; margin-top: 0.5rem; }}
  th, td {{ text-align: left; padding: 8px 12px; border-bottom: 1px solid #eee; vertical-align: top; }}
  th {{ background: #fafafa; font-weight: 600; }}
  code {{ background: #f4f4f5; padding: 1px 6px; border-radius: 4px; font-size: 0.9em; }}
  a {{ color: #2563eb; text-decoration: none; }}
  a:hover {{ text-decoration: underline; }}
  ul {{ margin-top: 0.4rem; }}
</style>
</head><body>
<h1>{html.escape(project)} <span style="font-weight:400;color:#666">— Architecture Summary</span></h1>
<div class="meta">Generated {today} from <a href="../PROJECT_INDEX.md">PROJECT_INDEX.md</a> · Rule 4 (refresh)</div>

<div class="card">
  <h2 style="margin-top:0;border:0">Status</h2>
  <ul>{status_html}</ul>
</div>

<h2>Directory Map</h2>
{table_html(dirmap_md, "No directory map declared.")}

<h2>Databases &amp; Data Stores</h2>
{db_html}

<h2>Cloud Build &amp; CI/CD</h2>
<ul>{''.join(f'<li>{linkify(i)}</li>' for i in md_list(ci_md)) or "<li class='meta'>No CI/CD declared.</li>"}</ul>

<h2>Scheduled / Cron</h2>
{table_html(sched_md, "No scheduled jobs.")}

<h2>Connectors</h2>
{connectors_html(conn_md) or "<p class='meta'>No connectors declared.</p>"}

<h2>Security Surface</h2>
{sec_html}

<h2>Relationships</h2>
{relationships_html(rel_md)}{notes_section}

<p class="meta">Regenerated by <code>{html.escape(generator)}</code>. To opt-out of regeneration, replace this file with one whose first line is <code>&lt;!-- HAND-CURATED --&gt;</code>.</p>
</body></html>
"""

# Bytes, not write_text. write_text opens in text mode, which on Windows
# translates every "\n" to CRLF, so a page generated under Git Bash was CRLF
# throughout while the same page from a Linux runner was LF. Found by the
# claude-template-v6 apply-to-existing fixture (v6.9.10), which had to scope
# docs/*.html out of its LF assertion because of this line (go-access-gateway
# v0.70.0, #227). On POSIX the two calls produce identical bytes.
pathlib.Path(out).write_bytes(HTML.encode("utf-8"))
print(f"[architecture] wrote {out}")
PY
