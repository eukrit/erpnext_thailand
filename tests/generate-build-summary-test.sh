#!/usr/bin/env bash
# ============================================================================
# generate-build-summary-test.sh — behaviour tests for
#                                  scripts/generate-build-summary.sh
# ============================================================================
# This generator runs in every project on every verify, and it was the only
# heavily-exercised script here with no test. It took two fixes in one day, both
# found by hand in a downstream repo rather than by CI:
#
#   v5.3.68  the summary cell and the project name were interpolated into HTML
#            unescaped. A summary that discusses a generated page's `<title>`
#            puts an HTML5 parser into RCDATA at that point, and every row below
#            it is swallowed — playground-rope had 12 entries in its log and
#            rendered 5. The project name hit the same edge from the other side:
#            hub.config.json `display_name` is the one resolution layer allowed
#            punctuation, and nist-case sets it to "NIST Case (P&G v. NIST
#            International School)", whose bare `&` is an invalid entity.
#   v5.3.69  `head -c 200` cut the summary on a BYTE boundary, so it could split
#            a multi-byte character and leave a partial sequence in a page that
#            declares `<meta charset="utf-8">`. Five repos were shipping an
#            invalid-UTF-8 page.
#
# Neither class is visible to `grep`, which is why every check in this repo went
# green while the pages were broken.
#
# Ported to go-access-gateway (the Rule 21 canonical) from claude-template-v6,
# which had the only test of this script anywhere in the workspace. Canonical
# had none, which is how the two copies drifted apart in both directions:
# canonical dropped the published branch (v0.34.3) and v6 never did, v6 learnt
# to read an entry's declared outcome (v5.3.74) and canonical never did. The
# sections after "status inference" pin the reconciliation, so a future port in
# either direction cannot silently undo one side of it. So the assertions below are made by an HTML
# parser and by a strict UTF-8 decode, never by pattern-matching the output.
#
# Each case builds a throwaway project — its own git repo, its own log, its own
# copy of the script — under a temp dir. Nothing outside it is touched, and no
# network is used.
#
# Exit: 0 all pass · 1 failures · 2 no python3 (skipped; same convention as the
#       jq/gitleaks/trufflehog steps in verify.sh)
# ============================================================================
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$REPO/scripts/generate-build-summary.sh"
[ -f "$SRC" ] || { echo "[bs-test] missing $SRC" >&2; exit 1; }

# The version probe is the point, not the `command -v`: on Windows `python`
# resolves to the Microsoft Store stub, which exists on PATH and exits non-zero.
PY=""
for c in python3 python py; do
  command -v "$c" >/dev/null 2>&1 || continue
  "$c" -c 'import sys; raise SystemExit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1 \
    && { PY="$c"; break; }
done
[ -n "$PY" ] || { echo "[bs-test] no python3 — skipping (will run in CI)"; exit 2; }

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

# ---- the assertions that need a parser -------------------------------------
cat > "$WORK/check.py" <<'PYEOF'
import html, io, re, sys
from html.parser import HTMLParser

# Windows python defaults stdout to cp1252, which cannot encode Thai or an
# emoji: without this every multi-byte assertion dies in the checker instead of
# reporting on the page. Input is read as bytes throughout, never decoded by the
# platform.
try:
    sys.stdout.reconfigure(encoding='utf-8')
except AttributeError:  # < 3.7
    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding='utf-8')

mode, path = sys.argv[1], sys.argv[2]
raw = open(path, 'rb').read()

# The v5.3.69 assertion, stated exactly as the bug was: the file either decodes
# as UTF-8 or it does not. `head -c 200` produced files that did not.
if mode == 'utf8':
    try:
        raw.decode('utf-8')
        print('ok')
    except UnicodeDecodeError as e:
        print('INVALID at byte %d (%s): %r' % (e.start, e.reason,
                                               raw[max(0, e.start - 10):e.start + 4]))
    raise SystemExit(0)

text = raw.decode('utf-8', 'replace')

# Every `&` the generator emits must open a complete entity. Truncating AFTER
# escaping leaves `&am`, which reads fine to grep and is invalid to a parser.
if mode == 'entities':
    bad = [m.group(0) for m in re.finditer(
        r'&(?!(?:[a-zA-Z][a-zA-Z0-9]*|#[0-9]+|#[xX][0-9a-fA-F]+);).{0,14}', text)]
    print('ok' if not bad else 'INVALID ' + ' | '.join(bad))
    raise SystemExit(0)

# Rows are emitted one per line by a single printf, so the summary cell can be
# recovered positionally without a tree.
if mode in ('cell', 'cellbytes'):
    m = re.search(r'<tr><td><code>' + re.escape(sys.argv[3])
                  + r'</code></td><td>[^<]*</td><td>(.*?)</td><td><span', text)
    if not m:
        print('NO-SUCH-ROW')
    else:
        print(len(m.group(1).encode('utf-8')) if mode == 'cellbytes' else m.group(1))
    raise SystemExit(0)


class Doc(HTMLParser):
    # `title` is an RCDATA element: per HTML5 a start tag runs to the next
    # `</title>` and swallows everything in between, which is why one unescaped
    # `<title>` in a summary cost playground-rope 7 of its 12 rows.
    #
    # Pinned here rather than inherited: CPython >= 3.13 models this natively
    # (RCDATA_CONTENT_ELEMENTS), 3.12 and older do not. Left to the host
    # interpreter, this file would keep passing on a buggy page wherever CI
    # happens to run an older python — a test that cannot fail.
    #
    # NOT lxml, and this is the whole reason v5.3.68 shipped unnoticed: libxml2
    # recovers from the unclosed tag and reports the full row count, so the bug
    # is invisible to exactly the parser one reaches for first.
    CDATA_CONTENT_ELEMENTS = HTMLParser.CDATA_CONTENT_ELEMENTS + ('title',)

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.rows = 0
        self.titles = 0
        self.in_title = False
        self.title_text = ''

    def handle_starttag(self, tag, attrs):
        if tag == 'tr':
            self.rows += 1
        if tag == 'title':
            self.titles += 1
            self.in_title = self.titles == 1

    def handle_endtag(self, tag):
        if tag == 'title':
            self.in_title = False

    def handle_data(self, data):
        if self.in_title:
            self.title_text += data


d = Doc()
d.feed(text)
d.close()
# html.parser's CDATA mode is stricter than HTML5's RCDATA — it hands back the
# title's raw source, character references and all — so resolve them here. That
# is what a browser shows, and the round-trip is the assertion.
print({'rows': d.rows, 'titles': d.titles,
       'titletext': html.unescape(d.title_text)}[mode])
PYEOF

py() { "$PY" "$WORK/check.py" "$@"; }

# ---- fixtures ---------------------------------------------------------------
# A real git repo per project: the generator asks git for the commit and (layer
# 2/3 of the name resolution) the worktree and origin. With no remote
# the name falls back to the folder basename, which keeps these pages stable.
mk_project() { # mk_project <name> -> path
  local dir="$WORK/$1"
  rm -rf "$dir"; mkdir -p "$dir/scripts"
  git -C "$dir" init -q
  git -C "$dir" config user.email bs@test
  git -C "$dir" config user.name bs-test
  git -C "$dir" config core.autocrlf false
  cp "$SRC" "$dir/scripts/generate-build-summary.sh"
  chmod +x "$dir/scripts/generate-build-summary.sh"
  printf '# Log\n\n' > "$dir/CHANGELOG.md"
  echo "$dir"
}

# ASCII hyphen separator and a fixed date: this file stays pure ASCII on purpose
# (see the byte constants below), and none of these cases depends on the date.
entry() { # entry <dir> <version> <summary>
  printf '## v%s - 2026-01-01\n\n%s\n\n' "$2" "$3" >> "$1/CHANGELOG.md"
}

rep() { printf "%${1}s" '' | tr ' ' 'a'; }   # <n> filler bytes

gen() { # gen <dir> [locale] -> rc
  local dir="$1" loc="${2:-}"
  rm -f "$dir/docs/build-summary.html"
  if [ -n "$loc" ]; then
    ( export LC_ALL="$loc" LANG="$loc"; "$dir/scripts/generate-build-summary.sh" "$dir" ) \
      >/dev/null 2>&1
  else
    "$dir/scripts/generate-build-summary.sh" "$dir" >/dev/null 2>&1
  fi
}

# Written as byte escapes, so this file needs no non-ASCII byte of its own and
# cannot be broken by a checkout, an editor or a re-encode — which would be a
# silent way to stop testing the thing this file exists to test.
TWO=$(printf '\xc3\xa9')          # U+00E9  e-acute        2 bytes
THREE=$(printf '\xe0\xb8\x81')    # U+0E01  Thai KO KAI    3 bytes
FOUR=$(printf '\xf0\x9f\x99\x82') # U+1F642 slightly-smiling face, 4 bytes

# ============================================================================
echo "[bs-test] escaping (v5.3.68)"
# ============================================================================
# The `<title>` sits in the MIDDLE entry, which is how playground-rope hit it:
# the rows above still render, so the page looks plausible and only a row count
# gives it away.
d="$(mk_project rcdata)"
entry "$d" 1.6.0 "sixth entry"
entry "$d" 1.5.0 "fifth entry"
entry "$d" 1.4.0 "Rename the generated page <title> and <h1> to the display name"
entry "$d" 1.3.0 "third entry"
entry "$d" 1.2.0 "second entry"
entry "$d" 1.1.0 "first entry"
gen "$d" || bad "generator exited non-zero on the rcdata fixture"
page="$d/docs/build-summary.html"

# 6 data rows + the thead row. Unescaped, the parser sees 4 (thead + the two
# above the stray tag) and the last three entries vanish off the page.
eq "THE BUG: a summary containing <title> keeps every row" "7" "$(py rows "$page")"
eq "only one title element in the document" "1" "$(py titles "$page")"

if grep -qF '&lt;title&gt;' "$page"; then
  ok "the tag survives as text, not as markup"
else
  bad "the tag survives as text, not as markup" "$(grep -o 'Rename[^<]*.\{0,20\}' "$page")"
fi
eq "entity scan clean" "ok" "$(py entities "$page")"

# The other half of v5.3.68 — display_name is the only name layer allowed
# punctuation, and this is the real value from nist-case.
d="$(mk_project amp)"
entry "$d" 2.0.0 "an ordinary summary"
printf '{\n  "display_name": "NIST Case (P&G v. NIST International School)"\n}\n' \
  > "$d/hub.config.json"
gen "$d" || bad "generator exited non-zero on the display_name fixture"
page="$d/docs/build-summary.html"

if grep -qF 'P&amp;G' "$page"; then
  ok "THE BUG: a bare & in display_name becomes a valid entity"
else
  bad "THE BUG: a bare & in display_name becomes a valid entity" "$(grep -o '<h1>.*</h1>' "$page")"
fi
eq "entity scan clean" "ok" "$(py entities "$page")"
# Escaped once and only once: the parser must hand back the original text.
case "$(py titletext "$page")" in
  *"NIST Case (P&G v. NIST International School)"*)
    ok "the name round-trips through a parser unchanged" ;;
  *) bad "the name round-trips through a parser unchanged" "$(py titletext "$page")" ;;
esac

# ============================================================================
echo "[bs-test] UTF-8-safe truncation (v5.3.69)"
# ============================================================================
# The budget is 200 BYTES. Each summary below is padded so the cut lands inside
# a multi-byte character, once per sequence length, and once exactly on a
# boundary to prove the walk-back does not over-trim a character that fits.
d="$(mk_project utf8)"
entry "$d" 1.6.0 "$(rep 199)$TWO tail"    # 1 of 2 bytes survive the cut
entry "$d" 1.5.0 "$(rep 199)$THREE tail"  # 1 of 3
entry "$d" 1.4.0 "$(rep 198)$THREE tail"  # 2 of 3
entry "$d" 1.3.0 "$(rep 199)$FOUR tail"   # 1 of 4
entry "$d" 1.2.0 "$(rep 197)$FOUR tail"   # 3 of 4
entry "$d" 1.1.0 "$(rep 197)$THREE"       # exactly 200 bytes — must be kept
entry "$d" 1.0.0 "$THREE $FOUR $TWO short" # under budget — never truncated
gen "$d" || bad "generator exited non-zero on the utf8 fixture"
page="$d/docs/build-summary.html"

eq "THE BUG: the page is valid UTF-8" "ok" "$(py utf8 "$page")"

# Pins the walk-back arithmetic per sequence length. A stub left behind shows up
# as a cell one, two or three bytes longer than these.
eq "2-byte character: the split stub is dropped" "199" "$(py cellbytes "$page" 1.6.0)"
eq "3-byte character, cut after one byte"        "199" "$(py cellbytes "$page" 1.5.0)"
eq "3-byte character, cut after two bytes"       "198" "$(py cellbytes "$page" 1.4.0)"
eq "4-byte character, cut after one byte"        "199" "$(py cellbytes "$page" 1.3.0)"
eq "4-byte character, cut after three bytes"     "197" "$(py cellbytes "$page" 1.2.0)"

# The other failure mode: a walk-back that fires on a character that fits would
# silently shorten every affected summary instead of corrupting it.
eq "a character ending exactly on the budget is kept" "200" "$(py cellbytes "$page" 1.1.0)"
case "$(py cell "$page" 1.1.0)" in
  *"$THREE") ok "and it is kept whole (the cell ends on the character)" ;;
  *) bad "and it is kept whole (the cell ends on the character)" ;;
esac
eq "a short multi-byte summary passes through untouched" \
   "$THREE $FOUR $TWO short" "$(py cell "$page" 1.0.0)"

# ============================================================================
echo "[bs-test] truncation runs before escaping"
# ============================================================================
# Ordering is load-bearing and easy to "tidy" the wrong way: moving the truncate
# after the escape would sidestep UTF-8 entirely, at the cost of cutting an
# entity in half. `&` is walked across the boundary so at least one placement
# lands mid-entity under the wrong order.
d="$(mk_project entity)"
entry "$d" 1.4.0 "$(rep 197)& tail"   # escape-first would emit '&am'
entry "$d" 1.3.0 "$(rep 198)& tail"   # escape-first would emit '&a'
entry "$d" 1.2.0 "$(rep 199)& tail"   # the budget's last byte is the &
entry "$d" 1.1.0 "$(rep 200)& tail"   # the & is past the budget
gen "$d" || bad "generator exited non-zero on the entity fixture"
page="$d/docs/build-summary.html"

eq "THE BUG: no half-written entity anywhere on the page" "ok" "$(py entities "$page")"
case "$(py cell "$page" 1.2.0)" in
  *"&amp;") ok "an & on the last budgeted byte expands whole (budget is spent on prose)" ;;
  *) bad "an & on the last budgeted byte expands whole" "$(py cell "$page" 1.2.0)" ;;
esac
case "$(py cell "$page" 1.1.0)" in
  *"&"*) bad "an & past the budget leaked into the cell" "$(py cell "$page" 1.1.0)" ;;
  *) ok "an & past the budget is simply absent" ;;
esac
eq "escaping does not eat into the 200-byte prose budget" "204" "$(py cellbytes "$page" 1.2.0)"

# ============================================================================
echo "[bs-test] locale determinism"
# ============================================================================
# Byte-identical output whatever the locale, on a log full of multi-byte text.
# Git Bash here runs LANG=en_US.UTF-8 and Cloud Build does not, so a generator
# that counts characters under one and bytes under the other produces two
# different pages from one log — and the Rule 13 freshness gate then fails on
# whichever machine did not write the committed copy. This is what rules out
# `${var:0:200}`, and what a future "simplification" would break first.
#
# An unavailable locale degrades to C rather than erroring, so this can only
# fail on a real divergence, never on a thin CI image.
d="$WORK/utf8"
locales="C en_US.UTF-8 C.UTF-8"
first=""
for loc in $locales; do
  if gen "$d" "$loc"; then
    cp "$d/docs/build-summary.html" "$WORK/page.$loc"
    [ -z "$first" ] && first="$loc"
  else
    bad "generator failed under LC_ALL=$loc"
  fi
done
for loc in $locales; do
  [ "$loc" = "$first" ] && continue
  [ -f "$WORK/page.$loc" ] || continue
  if cmp -s "$WORK/page.$first" "$WORK/page.$loc"; then
    ok "byte-identical under LC_ALL=$first and LC_ALL=$loc"
  else
    bad "byte-identical under LC_ALL=$first and LC_ALL=$loc" \
        "$(cmp "$WORK/page.$first" "$WORK/page.$loc" 2>&1)"
  fi
done
eq "and still valid UTF-8 under LC_ALL=C" "ok" "$(py utf8 "$WORK/page.C")"

# ============================================================================
echo "[bs-test] leading marker stripping (v5.3.71)"
# ============================================================================
# Both shapes occur across the fleet and each broke under one of the two
# implementations, so both are pinned here:
#   "- **Summary**: x"  the bulleted form. A single greedy [-*[:space:]]* run
#                       swallows "- **" and leaves the closing "**" stranded —
#                       the case v5.3.68 split into two expressions to fix.
#   "**Summary.** x"    opens with bold and no bullet. The two-expression form
#                       then ate one `*` as if it were the bullet, leaving an
#                       orphan `*` with no partner to pair off. areda-website
#                       writes 18 of its 66 entries this way; the fan-out of
#                       v5.3.69 would have shipped every one of them degraded.
# Requiring whitespace after the marker satisfies both.
d="$(mk_project markers)"
entry "$d" 2.6.0 "- **Bulleted bold**: the classic form"
entry "$d" 2.5.0 "**Opens with bold.** Then prose."
entry "$d" 2.4.0 "* star bullet, no bold"
entry "$d" 2.3.0 "-   bullet with extra spaces"
entry "$d" 2.2.0 "+ plus bullet"
entry "$d" 2.1.0 "plain prose, no marker at all"
entry "$d" 2.0.0 "**Bold to end of line**"
gen "$d"
page="$d/docs/build-summary.html"
eq "bulleted bold loses the bullet and both markers" \
   "Bulleted bold: the classic form"     "$(py cell "$page" 2.6.0)"
eq "bold-first entry keeps every character of its first word" \
   "Opens with bold. Then prose."        "$(py cell "$page" 2.5.0)"
eq "star bullet is still a bullet"       "star bullet, no bold"        "$(py cell "$page" 2.4.0)"
eq "extra spaces after the marker collapse" "bullet with extra spaces" "$(py cell "$page" 2.3.0)"
eq "plus bullet is still a bullet"       "plus bullet"                 "$(py cell "$page" 2.2.0)"
eq "unmarked prose is untouched"         "plain prose, no marker at all" "$(py cell "$page" 2.1.0)"
eq "a fully bold line keeps its first character" "Bold to end of line" "$(py cell "$page" 2.0.0)"

# ---- status inference (v5.3.74) --------------------------------------------
# The badge used to come only from keyword-sniffing the summary line, so an entry
# whose summary DESCRIBED the failure it fixed ("the scan failed on the working
# tree") was badged red while its own "Outcome: pass" line sat unread a few lines
# below. The entry's declaration now wins; the keyword rule stays as the fallback
# for the entries that declare nothing.
echo "[bs-test] status inference (v5.3.74)"

# The row is a single line, so the badge can be read without the HTML parser.
status_of() { # status_of <page> <version>
  sed -n "s|.*<code>$2</code>.*badge badge-\([a-z]*\)\".*|\1|p" "$1" | head -1
}

sp="$(mk_project statuses)"
# 1. the reported bug: fail-ish prose, explicit pass
entry "$sp" 3.0.0 "$(printf -- '- **Summary**: the scan failed on the working tree with 3,985 findings\n- **Outcome**: pass.')"
# 2. clean prose, explicit failure — must not be badged green
entry "$sp" 3.1.0 "$(printf -- '- **Summary**: shipped the new pipeline\n- **Outcome**: failed, rolled back')"
# 3. explicit pending
entry "$sp" 3.2.0 "$(printf -- '- **Summary**: shipped the new pipeline\n- **Outcome**: pending')"
# 4. "**Outcome:** value" — colon inside the bold
entry "$sp" 3.3.0 "$(printf -- '- **Summary**: reverted nothing at all\n- **Outcome:** pass')"
# 5. Status label, and the boundary that keeps "redeploying" from reading as "red"
entry "$sp" 3.4.0 "$(printf -- '**Status:** redeploying')"
# 6. Result label with the vocabulary this fleet actually writes most
entry "$sp" 3.5.0 "$(printf -- '- **Summary**: broken pipe handling reworked\n- **Result**: verified (13/13 contract tests pass)')"
# 7. declaration present but unrecognised prose -> fall back to the summary rule
entry "$sp" 3.6.0 "$(printf -- '- **Summary**: the build failed twice\n- **Outcome**: see the notes below')"
# 8. no declaration, prose DESCRIBING a fix -> not a failure (the phrase rule)
entry "$sp" 3.7.0 "$(printf -- '- **Summary**: fixed a broken thing')"
# 9. no declaration, clean prose
entry "$sp" 3.8.0 "$(printf -- '- **Summary**: added a new report')"
gen "$sp"
page="$sp/docs/build-summary.html"

eq "explicit pass beats 'failed' in the summary prose" success "$(status_of "$page" 3.0.0)"
eq "explicit failure beats clean prose"                 failed  "$(status_of "$page" 3.1.0)"
eq "explicit pending is honoured"                       pending "$(status_of "$page" 3.2.0)"
eq "'**Outcome:** pass' parses too"                     success "$(status_of "$page" 3.3.0)"
eq "'redeploying' is pending, not 'red'"                pending "$(status_of "$page" 3.4.0)"
eq "'Result: verified' is a success"                    success "$(status_of "$page" 3.5.0)"
eq "unrecognised declaration falls back to the summary" failed  "$(status_of "$page" 3.6.0)"
eq "no declaration: prose describing a fix is not a failure" success "$(status_of "$page" 3.7.0)"
eq "no declaration: clean prose is a success"          success "$(status_of "$page" 3.8.0)"

# The row is now emitted at the END of an entry rather than on sight of its
# summary, so these two guard the rewrite itself.
sp2="$(mk_project statuses_edges)"
printf '## v4.0.0 - 2026-01-01\n\n## v4.1.0 - 2026-01-01\n\n- **Summary**: has a body\n- **Outcome**: pass\n' >> "$sp2/CHANGELOG.md"
gen "$sp2"
page2="$sp2/docs/build-summary.html"
eq "a header with no body still emits no row"    ""        "$(status_of "$page2" 4.0.0)"
eq "the last entry in the file is still flushed" success   "$(status_of "$page2" 4.1.0)"

# ============================================================================
echo "[bs-test] fallback matches status phrases, not substrings"
# ============================================================================
# The keyword fallback was (fail|revert|rollback|broken). A build log mostly
# records fixes, and a fix names what was broken, so the substring rule badged
# the common case red: trakcourt-website's "a broken sitemap ... is fixed" was
# `failed`. Scored against the 3,226 workspace entries that declare an outcome,
# it produced 59 red badges on entries declaring success or pending; the phrase
# rule produces 5. Every case here declares nothing, so the fallback decides.
fp="$(mk_project fallback_phrases)"
entry "$fp" 5.0.0 "- **Type:** fix - a broken sitemap and two blind gates are fixed"
entry "$fp" 5.1.0 "repaired a tool failing 89% of the time"
entry "$fp" 5.2.0 "tests failed on a clean checkout of main; the fixture is regenerated"
entry "$fp" 5.3.0 "Build failed: the image push timed out"
entry "$fp" 5.4.0 "Reverted v5.2.0 - it broke the deploy"
entry "$fp" 5.5.0 "rolled back the migration after the smoke test"
entry "$fp" 5.6.0 "Rollback: the new schema could not be read"
entry "$fp" 5.7.0 "roll-back: bad image"
entry "$fp" 5.8.0 "WIP - the page is half built"
gen "$fp" || bad "generator exited non-zero on the fallback fixture"
page="$fp/docs/build-summary.html"
eq "a broken thing that is fixed is a success"   success "$(status_of "$page" 5.0.0)"
eq "'failing' in prose about a repair is a success" success "$(status_of "$page" 5.1.0)"
eq "'failed' describing the fixed bug is a success" success "$(status_of "$page" 5.2.0)"
eq "'Build failed' is still a failure"           failed  "$(status_of "$page" 5.3.0)"
eq "'Reverted' is still a failure"               failed  "$(status_of "$page" 5.4.0)"
eq "'rolled back' is still a failure"            failed  "$(status_of "$page" 5.5.0)"
eq "'Rollback:' is still a failure"              failed  "$(status_of "$page" 5.6.0)"
eq "'roll-back:' is still a failure"             failed  "$(status_of "$page" 5.7.0)"
eq "the pending keywords are unchanged"          pending "$(status_of "$page" 5.8.0)"

# The phrase rule's measured cost is prose like "has failed on every push" going
# green. Every such workspace entry declares `pending`, so pin that the
# declaration is what badges them — the fallback never sees them.
entry "$fp" 5.9.0 "$(printf -- '- **Summary**: deploy-transport has failed on every push since #26\n- **Outcome**: pending - redeploy after the fix merges')"
gen "$fp"
eq "failing prose with a declared pending stays pending" pending "$(status_of "$page" 5.9.0)"

# ============================================================================
echo "[bs-test] header separators (parity with services/access_gateway/version.py)"
# ============================================================================
# The site-starter family's copy of this script required an ASCII hyphen, while
# its own BUILD_LOG template writes an em dash — so every site scaffolded from
# it published "0.1.0 / No parsed entries" from its first build. The shapes here
# are the ones tests/test_health_version.py pins for /health: if the page and
# /health ever disagree on a heading, they report different versions for one
# commit. Dashes are byte escapes so this file needs none of its own.
EN=$(printf '\xe2\x80\x93')   # U+2013 en dash
EM=$(printf '\xe2\x80\x94')   # U+2014 em dash
hp="$(mk_project headers)"
printf '# Log\n\n' > "$hp/CHANGELOG.md"
printf '## [6.9.0] %s 2026-09-16\n\nbracketed, em dash\n\n'   "$EM" >> "$hp/CHANGELOG.md"
printf '## v6.8.0 %s 2026-09-15 %s titled\n\nen dash\n\n'     "$EN" "$EN" >> "$hp/CHANGELOG.md"
printf '## v6.7.0 | 2026-09-14 | pipe\n\npipe\n\n'                     >> "$hp/CHANGELOG.md"
printf '## 6.6.0 - 2026-09-13\n\nhyphen, no v\n\n'                    >> "$hp/CHANGELOG.md"
printf '## v6.5.0-rc1 %s 2026-09-12\n\nsuffixed\n\n'          "$EM" >> "$hp/CHANGELOG.md"
printf '## v6.4.0.1 %s 2026-09-11\n\nfour part\n\n'           "$EM" >> "$hp/CHANGELOG.md"
printf '## Unreleased\n\nnot a version\n\n'                            >> "$hp/CHANGELOG.md"
# Under every locale: the separators are multi-byte, and a C-locale bash matches
# bytes. That is the trap the site-starter copy fell into, so it is pinned per
# locale rather than on whatever the host shell happens to run.
page="$hp/docs/build-summary.html"
for loc in C en_US.UTF-8 C.UTF-8; do
  gen "$hp" "$loc" || bad "generator exited non-zero on the header fixture under LC_ALL=$loc"
  eq "every versioned heading is a row under LC_ALL=$loc (+ thead)" "7" "$(py rows "$page")"
done
gen "$hp" || bad "generator exited non-zero on the header fixture"
eq "THE BUG: an em-dash heading parses"     success "$(status_of "$page" 6.9.0)"
eq "an en-dash heading parses"              success "$(status_of "$page" 6.8.0)"
eq "a pipe heading parses"                  success "$(status_of "$page" 6.7.0)"
eq "a hyphen heading parses"                success "$(status_of "$page" 6.6.0)"
eq "a suffixed version keeps its suffix"    success "$(status_of "$page" 6.5.0-rc1)"
eq "a four-part version keeps all four"     success "$(status_of "$page" 6.4.0.1)"
eq "every versioned heading is a row (+ thead)" "7" "$(py rows "$page")"
if grep -q 'No parsed entries' "$page"; then
  bad "the fallback page did not fire"
else
  ok "the fallback page did not fire"
fi
if grep -qF 'Version <strong>6.9.0</strong>' "$page"; then
  ok "the latest card reports the top heading"
else
  bad "the latest card reports the top heading" "$(grep -o 'Version <strong>[^<]*' "$page")"
fi

# ============================================================================
echo "[bs-test] footer names the generator's real path"
# ============================================================================
# It was the literal scripts/generate-build-summary.sh. The site-starter family
# vendors this file at scripts/ci/, so adopting it verbatim published a footer
# naming a file the repo does not have, and correcting the line made the copy a
# distinct version of a Rule 21 shared script. Derived now; literal as fallback.
footer_of() { sed -n 's|.*Generated by <code>\([^<]*\)</code>.*|\1|p' "$1" | head -1; }

fp2="$(mk_project footer_scripts)"
entry "$fp2" 7.0.0 "canonical layout"
gen "$fp2"
eq "scripts/ layout names scripts/" "scripts/generate-build-summary.sh" \
   "$(footer_of "$fp2/docs/build-summary.html")"

fc="$(mk_project footer_ci)"
entry "$fc" 7.1.0 "site-starter layout"
mkdir -p "$fc/scripts/ci"
mv "$fc/scripts/generate-build-summary.sh" "$fc/scripts/ci/generate-build-summary.sh"
rm -f "$fc/docs/build-summary.html"
( cd "$fc" && ./scripts/ci/generate-build-summary.sh ) >/dev/null 2>&1 \
  || bad "generator exited non-zero from scripts/ci/"
eq "scripts/ci/ layout names scripts/ci/" "scripts/ci/generate-build-summary.sh" \
   "$(footer_of "$fc/docs/build-summary.html")"

# Relative invocation from a different directory: BASH_SOURCE must be resolved
# before the script changes into the project, or this names the wrong path.
rm -f "$fc/docs/build-summary.html"
( cd "$fc/scripts" && ./ci/generate-build-summary.sh "$fc" ) >/dev/null 2>&1 \
  || bad "generator exited non-zero on a relative call from scripts/"
eq "a relative call from another directory still resolves" \
   "scripts/ci/generate-build-summary.sh" "$(footer_of "$fc/docs/build-summary.html")"

# A script outside the project it generates for (publish-generated-hub.sh runs
# the gateway's copy against a staging directory) keeps the literal.
fo="$(mk_project footer_outside)"
entry "$fo" 7.2.0 "staged project"
rm -f "$fo/scripts/generate-build-summary.sh"
"$fc/scripts/ci/generate-build-summary.sh" "$fo" >/dev/null 2>&1 \
  || bad "generator exited non-zero against an outside project"
eq "a script outside the project keeps the literal" "scripts/generate-build-summary.sh" \
   "$(footer_of "$fo/docs/build-summary.html")"

# ============================================================================
echo "[bs-test] the page does not publish the branch it was generated on"
# ============================================================================
# go-access-gateway v0.34.3. The committed page advertised whichever branch the
# generator ran on — every Trak site's page named a deleted claude/* branch.
# claude-template-v6 never had this fix, and a reconciliation that started from
# its copy would have silently restored the field, so it is pinned here.
bp="$(mk_project nobranch)"
git -C "$bp" checkout -q -b claude/some-ephemeral-branch
entry "$bp" 8.0.0 "branch guard"
gen "$bp"
if grep -qE 'claude/some-ephemeral-branch|Branch:' "$bp/docs/build-summary.html"; then
  bad "no branch on the page" "$(grep -nE 'Branch|ephemeral' "$bp/docs/build-summary.html")"
else
  ok "no branch on the page"
fi

# ============================================================================
echo "[bs-test] the per-entry loop starts no process (template v6.10.4, gateway v0.61.8)"
# ============================================================================
# A fork costs tens to ~140 ms under Git Bash on Windows, so any process the
# parse loop starts PER ENTRY makes the run time grow with the log.
# tensile-projects' 317-entry log took 6.6 s on its fork-free copy and 86.5 s on
# this template's, which forked ~6 times an entry (echo|sed|..., printf|grep x3,
# $(printf)). A timing assertion would be flaky, so count instead: every external
# command the generator could reach is shimmed to log its call, and a 60-entry
# log must cost exactly as many calls as a 4-entry one.
SHIM="$WORK/shim"; COUNTS="$WORK/counts"
mkdir -p "$SHIM" "$COUNTS"
for c in sed grep head tail tr cut awk cat wc date git basename dirname mkdir rm iconv; do
  real=$(command -v "$c" 2>/dev/null) || continue
  case "$real" in /*|[A-Za-z]:*) ;; *) continue ;; esac   # builtins/functions: nothing to shim
  printf '#!/usr/bin/env bash\necho %s >> "$BS_COUNT_FILE"\nexec "%s" "$@"\n' "$c" "$real" > "$SHIM/$c"
  chmod +x "$SHIM/$c"
done
calls_for() { # calls_for <n-entries> -> number of external calls
  local p i f="$COUNTS/$1"
  p="$(mk_project "forks$1")"
  for i in $(seq 1 "$1"); do
    case $((i % 4)) in
      0) entry "$p" "9.$i.0" "$(printf -- '- **Summary**: the scan failed & was <fixed>\n- **Outcome**: pass')" ;;
      1) entry "$p" "9.$i.0" "**Status:** redeploying" ;;
      2) entry "$p" "9.$i.0" "Reverted v9.0.0 - $(rep 230)" ;;
      3) entry "$p" "9.$i.0" "-   plain bullet $THREE $TWO" ;;
    esac
  done
  : > "$f"
  ( export BS_COUNT_FILE="$f" PATH="$SHIM:$PATH"; "$p/scripts/generate-build-summary.sh" "$p" ) >/dev/null 2>&1 \
    || bad "generator exited non-zero on the $1-entry fork fixture"
  wc -l < "$f" | tr -d ' '
}
small=$(calls_for 4)
large=$(calls_for 60)
if [ "${small:-0}" -gt 0 ]; then
  ok "precondition: the shims intercept the generator's calls ($small)"
else
  bad "precondition: the shims intercept the generator's calls" \
      "0 calls logged - this section would pass without testing anything"
fi
eq "60 entries start no more processes than 4" "$small" "$large"

# The per-entry count being flat left the FIXED cost as the whole of the run:
# measured over eight real workspace logs, a run started 17-25 processes and all
# of them outside the loop, so a 67-entry log cost about as long as a 256-entry
# one. v7.7.2 removed 17 of them (7x sed, 6x head, 2x basename, date, wc),
# leaving 3 git calls, the two page heredocs, the `$(dirname)`/`$(basename)` pair
# that resolves this script's own path, and at most one mkdir. v7.7.7 removed
# the two heredocs' `cat`s as well (the `read` builtin reads them now). A
# ceiling, not an exact number: git's own call count is not this script's
# business, and docs/ already existing saves the mkdir. The point is that the
# `sed ... | head -1` pairs cannot creep back one field at a time. The ceiling
# is 8, not the 6 this shape actually starts (it was 10 until v7.7.7): the
# number worth catching is 23, and a ceiling with no headroom fails on the next
# legitimate git call rather than on a regression.
#
# The self-path pair is deliberately still there, which is why `basename` is NOT
# in the by-name list below. Replacing it with `${BASH_SOURCE[0]##*/}` published
# the caller's absolute path in the footer: MSYS basename/dirname split on `\` as
# well as `/`, and a Windows caller hands these scripts a native
# `C:\...\<name>.sh` that a `/`-only split leaves whole. Nine cases in
# tests/test_hub_footer_generator_path.py and its architecture twin caught it.
# Only the LADDER's copies of basename had to go.
#
# Counted on the WORST case for the name ladder -- every config file it reads,
# plus a remote -- because that is the shape that cost 25 and the bare fixture
# above only reaches 6. A repo with none of these files would pass a ceiling
# that a real repo blows straight through.
fork_ceiling_project() {
  local p; p="$(mk_project forkceiling)"
  git -C "$p" remote add origin git@github.com:eukrit/forkceiling-fixture.git
  printf '{\n  "name": "forkceiling-pkg"\n}\n'          > "$p/package.json"
  printf '{\n  "project_name": "forkceiling-man"\n}\n'  > "$p/manifest.json"
  printf '{\n  "project": "forkceiling-hub",\n  "title": "Fork Ceiling",\n  "display_name": "Fork Ceiling Fixture"\n}\n' \
                                                        > "$p/hub.config.json"
  entry "$p" 1.0.0 "fork ceiling"
  echo "$p"
}
fc="$(fork_ceiling_project)"
fcf="$COUNTS/ceiling"; : > "$fcf"
( export BS_COUNT_FILE="$fcf" PATH="$SHIM:$PATH"; "$fc/scripts/generate-build-summary.sh" "$fc" ) >/dev/null 2>&1 \
  || bad "generator exited non-zero on the fork-ceiling fixture"
fc_n=$(wc -l < "$fcf" | tr -d ' ')
if [ "${fc_n:-99}" -le 8 ]; then
  ok "a run reading every config file starts at most 8 processes ($fc_n)"
else
  bad "a run reading every config file starts at most 8 processes" \
      "started $fc_n: $(sort "$fcf" | uniq -c | sort -rn | tr -s ' \n' ' ')"
fi
# Named individually: these are the ones whose removal the fix is, and a ceiling
# alone would pass if a `sed` came back while a `git` call went away.
for gone in sed head date wc cat; do
  if grep -qx "$gone" "$fcf"; then
    bad "the name ladder starts no $gone" "$(grep -cx "$gone" "$fcf") call(s) logged"
  else
    ok "the name ladder starts no $gone"
  fi
done

# ============================================================================
echo "[bs-test] the name ladder reads config files as its sed pair did (v7.7.2)"
# ============================================================================
# The ladder's seven `sed -nE 's/.../\1/p' FILE | head -1` pairs became
# _json_field_var, a bash ERE over the file -- 13 of the 19 forks v7.7.2
# removed. The resolved name titles a COMMITTED, gateway-served page that the CI
# hub-freshness gate diffs, so a change in WHICH occurrence wins would land as a
# verify failure across the fleet rather than as a cosmetic difference. Three
# properties have to hold, and the first two are the ones a reimplementation gets
# wrong:
#   * first matching LINE wins          (what `| head -1` did)
#   * last occurrence ON that line wins (what sed's greedy leading `.*` did;
#     bash's =~ is a POSIX ERE, so leftmost-longest picks the same one)
#   * the CR of a CRLF config is not part of the name (sed's trailing `.*`
#     absorbed it; _json_field_var strips it explicitly)
# The expectation is not written out by hand: the sed pipeline that was removed
# runs here as the oracle, so this section states the equivalence rather than my
# belief about it. display_name is used throughout because it is the TOP layer,
# which makes the page's <h1> that one field's value and the comparison 1:1.
name_of() { sed -n 's|.*<h1>\(.*\)</h1>.*|\1|p' "$1" | head -1; }

occ_case() { # occ_case <desc> <hub.config.json bytes>
  local d want got
  d="$(mk_project nameladder)"
  printf '%s' "$2" > "$d/hub.config.json"
  entry "$d" 1.0.0 "name ladder"
  gen "$d" || bad "generator exited non-zero: $1"
  want=$(sed -nE 's/.*"display_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$d/hub.config.json" 2>/dev/null | head -1 || true)
  got=$(name_of "$d/docs/build-summary.html")
  if [ -n "$want" ]; then
    eq "$1 -> '$want'" "$want" "$got"
  else
    bad "$1" "the sed oracle itself captured nothing -- fixture is wrong, not the code"
  fi
}

# One line, the key twice: sed's greedy `.*` walked to the LAST one.
occ_case "two on one line: the last wins" \
  '{ "display_name": "First Name", "display_name": "Second Name" }
'
# Two lines: sed printed both and `head -1` took the FIRST.
occ_case "two on separate lines: the first line wins" \
  '{
  "display_name": "Line One",
  "display_name": "Line Two"
}
'
# CRLF, as every Windows checkout has it. A name ending in \r would differ from
# the oracle here, and would also make the same log produce two different pages
# on Windows and Linux -- the split the log loop's CR strip exists to prevent.
occ_case "a CRLF config yields no trailing CR" \
  '{
  "display_name": "CRLF Name"
}
'
crlf="$(mk_project nameladder-crlf)"
printf '{\r\n  "display_name": "CRLF Name"\r\n}\r\n' > "$crlf/hub.config.json"
entry "$crlf" 1.0.0 "crlf ladder"
gen "$crlf" || bad "generator exited non-zero on the CRLF config fixture"
eq "a literal CRLF config resolves to the bare name" \
   "CRLF Name" "$(name_of "$crlf/docs/build-summary.html")"

# `"title"` is read only at two-space indent (a nested one is some other
# object's), and `"project"` cannot match `"project_id"` -- the quote after
# `project` differs. Both were load-bearing in the sed expressions and both are
# easy to lose when a pattern is retyped.
ti="$(mk_project nameladder-title)"
printf '{\n  "gateway": {\n    "title": "Nested Title"\n  },\n  "project": "flat-project"\n}\n' \
  > "$ti/hub.config.json"
entry "$ti" 1.0.0 "title indent"
gen "$ti" || bad "generator exited non-zero on the nested-title fixture"
eq "a nested \"title\" does not title the page" \
   "flat-project" "$(name_of "$ti/docs/build-summary.html")"

pid="$(mk_project nameladder-pid)"
printf '{\n  "gateway": {\n    "project_id": "gateway-slug"\n  }\n}\n' > "$pid/hub.config.json"
entry "$pid" 1.0.0 "project_id fallback"
gen "$pid" || bad "generator exited non-zero on the project_id fixture"
eq "project_id supplies the name when there is no \"project\"" \
   "gateway-slug" "$(name_of "$pid/docs/build-summary.html")"

# A file the ladder cannot read must fall through, not blank the name. sed exited
# into `|| true` and produced ""; _json_field_var returns "" for a missing file.
mi="$(mk_project nameladder-missing)"
printf '{\n  "display_name": ""\n}\n' > "$mi/hub.config.json"
entry "$mi" 1.0.0 "empty display_name"
gen "$mi" || bad "generator exited non-zero on the empty-display_name fixture"
eq "an empty display_name falls through to the folder name" \
   "nameladder-missing" "$(name_of "$mi/docs/build-summary.html")"

# _basename_var replaced `$(basename ...)`: a trailing slash on the path the
# generator is pointed at must not reach the page as an empty name.
tsl="$(mk_project nameladder-slash)"
entry "$tsl" 1.0.0 "trailing slash"
rm -f "$tsl/docs/build-summary.html"
"$tsl/scripts/generate-build-summary.sh" "$tsl/" >/dev/null 2>&1 \
  || bad "generator exited non-zero when the project path ended in /"
eq "a trailing slash on the project path still names the folder" \
   "nameladder-slash" "$(name_of "$tsl/docs/build-summary.html")"

# ============================================================================
echo "[bs-test] root-file links reach the repo root (leka-standards #78)"
# ============================================================================
# The page lives in docs/ and the gateway backends serve docs/ ONLY, so a bare
# href="BUILD_LOG.md" resolved to docs/BUILD_LOG.md — missing in every repo,
# locally and live, since the first version of this script. With a remote the
# footer links now go through blob/HEAD/, so GitHub resolves the default branch
# server-side and no branch name lands on the page (same pinning concern as the
# no-branch section above); without one, generation still succeeds and the old
# relative hrefs remain.
rl="$(mk_project rootlinks)"
git -C "$rl" remote add origin git@github.com:eukrit/rootlinks-fixture.git
entry "$rl" 10.0.0 "root links"
gen "$rl"
rl_page="$rl/docs/build-summary.html"
if grep -q 'href="https://github.com/eukrit/rootlinks-fixture/blob/HEAD/CHANGELOG.md"' "$rl_page"; then
  ok "the build-log link goes through blob/HEAD"
else
  bad "the build-log link goes through blob/HEAD" \
      "$(grep -o 'href="[^"]*CHANGELOG[^"]*"' "$rl_page" | head -1)"
fi
if grep -q 'href="https://github.com/eukrit/rootlinks-fixture/blob/HEAD/PROJECT_INDEX.md"' "$rl_page"; then
  ok "the project-index link goes through blob/HEAD"
else
  bad "the project-index link goes through blob/HEAD" \
      "$(grep -o 'href="[^"]*PROJECT_INDEX[^"]*"' "$rl_page" | head -1)"
fi

rn="$(mk_project rootlinks_noremote)"
entry "$rn" 10.1.0 "no remote"
gen "$rn"
if grep -q 'href="CHANGELOG.md"' "$rn/docs/build-summary.html"; then
  ok "without a remote the relative href remains (generation not blocked)"
else
  bad "without a remote the relative href remains" \
      "$(grep -o 'href="[^"]*CHANGELOG[^"]*"' "$rn/docs/build-summary.html" | head -1)"
fi

echo "[bs-test] the page does not publish the commit it was generated on"
# ============================================================================
# Sibling of the branch guard above, and the same family of defect: an ephemeral
# checkout's identity published as the project's. The footer linked
# "$REPO_URL/commit/$(git rev-parse HEAD)" - the feature-branch commit the
# generator ran on. squash-merge replaces that commit with one that does not
# exist yet when the page is written, so no git command here could have produced
# the right SHA.
#
# Measured 2026-10-24 over all 150 distinct SHAs ever published in
# eukrit/vendors' committed docs/build-summary.html: 72 were on main, 64 were
# off-main but still served because refs/pull/N/head pins them (they render with
# GitHub's "does not belong to any branch" banner), and 14 were 404 outright -
# branches rebased or force-pushed after generation. Non-deterministic by
# construction, which is why this is pinned.
#
# The fix is the hub generator's BLOB_REF trick: a repo-level /commits/HEAD that
# GitHub resolves server-side. The property worth testing is that it reads NO git
# state, so the same bytes come out of any branch.
cp_="$(mk_project nocommit)"
git -C "$cp_" remote add origin git@github.com:eukrit/vendors.git
git -C "$cp_" checkout -q -b claude/ephemeral-one
entry "$cp_" 9.0.0 "commit guard"
# A real commit on purpose: the point is that the generator HAD a resolvable
# SHA and still published none. Without it rev-parse fails, head_sha is empty,
# and the grep below matches every line.
git -C "$cp_" add -A
git -C "$cp_" commit -qm "seed commit guard"
gen "$cp_"
page="$cp_/docs/build-summary.html"
head_sha="$(git -C "$cp_" rev-parse HEAD)"
[ -n "$head_sha" ] || bad "fixture has a resolvable HEAD"

if grep -q 'href="https://github.com/eukrit/vendors/commits/HEAD"' "$page"; then
  ok "the footer links /commits/HEAD"
else
  bad "the footer links /commits/HEAD" "$(grep -o '<a href="[^"]*">Commit[^<]*</a>' "$page")"
fi

if grep -qE "commit/[0-9a-f]{7,40}" "$page" || grep -q "${head_sha:0:7}" "$page"; then
  bad "no per-commit URL and no SHA on the page" "$(grep -nE "commit/[0-9a-f]{7,40}|${head_sha:0:7}" "$page" | head -3)"
else
  ok "no per-commit URL and no SHA on the page"
fi

# The determinism that makes it safe to commit: a different branch, a different
# HEAD, byte-identical footer.
footer_one="$(grep -o '<a href="[^"]*">Commit[^<]*</a>' "$page")"
git -C "$cp_" checkout -q -b claude/ephemeral-two
entry "$cp_" 9.1.0 "commit guard again"
# Commit, so HEAD actually MOVES. Without this the second generation runs at the
# same SHA and the comparison passes against the old generator too - i.e. it
# would assert nothing.
git -C "$cp_" add -A
git -C "$cp_" commit -qm "second branch moves HEAD"
gen "$cp_"
eq "the link is identical from another branch" "$footer_one"    "$(grep -o '<a href="[^"]*">Commit[^<]*</a>' "$page")"

echo "[bs-test] the growing rows never pass through a heredoc"
# Git Bash blocks forever writing a 65,537-65,664 byte heredoc to a Windows pipe,
# with the page already truncated to 0 bytes (go-access-gateway #164). Timing
# cannot pin that window portably, so pin the shape: $ROWS goes out through printf.
if grep -qE '^\$ROWS$' "$REPO/scripts/generate-build-summary.sh"; then
  bad "\$ROWS is written through printf, not a heredoc"
else
  ok "\$ROWS is written through printf, not a heredoc"
fi

# ============================================================================
echo "[bs-test] the generator reads no stdin, so it cannot block on one"
# ============================================================================
# Rule 4 and Rule 13 have this script run after every build, from a terminal and
# from CI, and NOTHING here is supposed to want input. A child that reads the
# script's own stdin is therefore invisible until the day stdin is an open pipe
# with nobody writing to it -- an interactive Git Bash, a CI step with a tty,
# `bash gen.sh` typed by hand -- and then it waits forever, with no error and no
# output. go-sales-orders v0.40.5 could not regenerate its Rule 4 artifact
# because of a run that behaved this way.
#
# This generator had one such construct, `_html_escape() { sed ...; }`, fed by
# `printf | _html_escape` at two call sites. A pipeline hands the child the pipe,
# not the script's stdin, so it could not actually block -- but the first
# non-pipeline call would have, and the escaper is exactly the kind of helper a
# later change calls directly. It was replaced by `_html_escape_var`, which
# takes a variable.
#
# Measured on NUC11 (Git Bash, bash 5.3.9) 2026-11-28, which is also why there
# is no `</dev/null` anywhere in this script: wall-clock >> CPU is the ORDINARY
# profile of fork-heavy work under the MSYS fork emulation (~225 ms per fork
# here, on runs that all finish), so it is not evidence of a blocked read, and
# the stdin source made no measurable difference to it (/dev/null 13.5 s, a real
# empty file 13.7 s, a never-closing pipe 11.4 s for the same 60 forks). The
# property worth pinning is that nothing reads stdin at all, which is what the
# three assertions below do -- not that every caller remembers a redirect.
SI="$(mk_project stdin)"
entry "$SI" "1.0.0" "ordinary entry & a <tag>"
entry "$SI" "1.1.0" "second entry"

# (1) Nothing CONSUMES stdin. The sentinel survives iff no child read it. This
#     is the assertion that holds whatever stdin happens to be, and it needs no
#     timeout: a reader on a regular file gets the bytes immediately.
printf 'SENTINEL\n' > "$WORK/stdin.in"
_si_rc=0
{
  "$SI/scripts/generate-build-summary.sh" "$SI" >/dev/null 2>&1 || _si_rc=$?
  IFS= read -r _si_left || _si_left="<CONSUMED>"
} < "$WORK/stdin.in"
eq "exits 0 with a file on stdin"            "0"        "$_si_rc"
eq "leaves stdin unread"                     "SENTINEL" "${_si_left:-<EMPTY>}"
if [ -f "$SI/docs/build-summary.html" ]; then
  ok "wrote the page with a file on stdin"
else
  bad "wrote the page with a file on stdin" "docs/build-summary.html is missing"
fi

# (2) The sentinel method can actually SEE a stdin reader. Without this the
#     assertion above would pass just as happily against a generator that reads
#     stdin but happens to be handed an empty one -- i.e. it would be testing
#     nothing. A stub that reads stdin the way the old escaper did must fail it.
printf '#!/usr/bin/env bash\ns=$(cat)\nprintf "%%s" "$s" >/dev/null\n' > "$WORK/stdin-reader.sh"
chmod +x "$WORK/stdin-reader.sh"
{
  bash "$WORK/stdin-reader.sh" >/dev/null 2>&1 || true
  IFS= read -r _si_probe || _si_probe="<CONSUMED>"
} < "$WORK/stdin.in"
if [ "$_si_probe" != "SENTINEL" ]; then
  ok "precondition: the sentinel method detects a stdin reader"
else
  bad "precondition: the sentinel method detects a stdin reader" \
      "a script doing s=\$(cat) left the sentinel in place - this section would pass without testing anything"
fi

# (3) It finishes when stdin is a pipe that is open and will never deliver data,
#     which is what a terminal looks like to a child that reads it. A FIFO held
#     open read-write on fd 9 is that pipe, and unlike `< <(sleep N)` it leaves
#     no process behind. A reintroduced blocking read turns this into a timeout.
_si_fifo="$WORK/stdin.fifo"
_si_pipe_rc=0
if mkfifo "$_si_fifo" 2>/dev/null; then
  ( exec 9<>"$_si_fifo"
    timeout 90 "$SI/scripts/generate-build-summary.sh" "$SI" >/dev/null 2>&1 <&9 ) \
    || _si_pipe_rc=$?
else
  # No FIFO support: a sleeping process substitution is the same shape.
  timeout 90 "$SI/scripts/generate-build-summary.sh" "$SI" >/dev/null 2>&1 < <(sleep 120) \
    || _si_pipe_rc=$?
fi
case "$_si_pipe_rc" in
  0)   ok "exits 0 with a never-closing pipe on stdin" ;;
  124) bad "exits 0 with a never-closing pipe on stdin" \
           "timed out - something in the generator is reading stdin and waiting for input" ;;
  *)   bad "exits 0 with a never-closing pipe on stdin" "rc=$_si_pipe_rc" ;;
esac

# (4) It finishes with no stdin at all. A read then fails with EBADF instead of
#     waiting, so this separates "reads stdin" from "needs stdin": a generator
#     that grew a required read would fail here even where (3) cannot hang.
_si_closed_rc=0
timeout 90 "$SI/scripts/generate-build-summary.sh" "$SI" >/dev/null 2>&1 <&- || _si_closed_rc=$?
eq "exits 0 with stdin closed" "0" "$_si_closed_rc"

echo "[bs-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
