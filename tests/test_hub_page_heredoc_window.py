"""`generate-hub-page.sh` must never send a section's rows through a heredoc.

The defect these guard: `section_block` used to write each hub section as ONE
heredoc with `${rows}` inside it. Git Bash (bash 5.3.9, MSYS runtime 3.6.7)
sends a heredoc of up to 65,664 bytes through a pipe that it fills before
starting the reader, and a Windows pipe holds 65,536. So any single section
whose block (`  <h2>` through `  </table>\\n`) came to 65,537-65,664 bytes
blocked forever: no error, no output, the hub truncated where that section
should start. verify.sh regenerates the hub on every run, so that repo's verify
hung with it. Sections grow a row per page and walk up through the window:
go-sales-orders' Reports block is already past it (70,939 bytes local, 87,859
live). Measured on NUC11, 2026-09-16; same defect as generate-build-summary.sh.

The hang cannot happen on Linux, so regenerating the hub in CI can never catch
someone folding the rows back into the heredoc. These assert the SHAPE instead
-- rows go out through `printf` (a builtin, no pipe) and every heredoc left
expands only values whose size does not grow with docs/ -- plus one behavioural
check that the split form writes exactly the bytes the one-heredoc form did.
"""
from __future__ import annotations

if __name__ == "__main__":
    # A pytest suite: it has nothing to do as a plain script. Some project hooks
    # run tests/test_*.py by glob with python, in a venv without pytest, and this
    # file must not fail them (leka-sliders, 2026-10-31).
    raise SystemExit(0)

import os
import re
import subprocess
from pathlib import Path

try:
    import pytest
except ImportError:
    # Imported by a stdlib runner without pytest -- a project hook or a Cloud
    # Build step running `python -m unittest discover -s tests -p 'test_*.py'`
    # (latirra-booking, 2026-11-29). The __main__ guard above never fires on an
    # import, so the ImportError failed that run. SkipTest is the one exception
    # unittest's loader reports as a skip; pytest itself never reaches here.
    import unittest

    raise unittest.SkipTest("pytest suite: pytest is not installed") from None

from tests._shell import find_bash, own_generator_reason

BASH = find_bash()  # never the WSL launcher; see tests/_shell.py

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "scripts" / "generate-hub-page.sh"
OWNED = own_generator_reason(REPO_ROOT, {"generate-hub-page.sh": None})

pytestmark = pytest.mark.skipif(OWNED is not None, reason=OWNED or "")

# Every variable an expanding heredoc in the generator may expand. Each is a
# scalar whose size is fixed or capped however many pages docs/ holds. Adding a
# name here is a claim that it stays bounded -- anything that grows with docs/
# (a section's rows) must be printf'd between two heredocs instead.
BOUNDED = {
    "title",                  # section_block: literal section name at each call site
    "headers",                # section_block: literal <th> list at each call site
    "PROJECT_NAME",           # repo/display name, HTML-escaped
    "variant",                # Local | Live
    "HEAD_CSS",               # fixed stylesheet literal
    "GATEWAY_PROJECT_URL",
    "GATEWAY_DIRECTORY_URL",
    "HUB_GENERATED",          # YYYY-MM-DD (newest listed date)
    "toggle_html",            # one <div> holding LIVE_URL_BASE
    "GENERATOR_PATH",         # this script's own path relative to the project
    "INDEX_HREF",             # one href: "../PROJECT_INDEX.md" or a /blob/<BLOB_REF>/ URL (HEAD unless HUB_DEFAULT_BRANCH)
}

# Here-strings go through the same pipe and hang in the same window. The
# generator has three, all reading short lists out of hub.config.json: the
# hub.exclude globs, the hub.scan_extra_roots directory names and the hub.badges
# entries (one line per labelled page, written by hand). Their size is the
# config's, not docs/'s.
BOUNDED_HERE_STRINGS = {"EXCLUDES", "EXTRA_ROOTS", "BADGE_LINES"}

# The pre-fix section_block, verbatim apart from its name.
OLD_SECTION_BLOCK = r"""old_section_block() {
  local title="$1" rows="$2" headers="$3"
  if [ -n "$rows" ]; then
    cat <<SEC
  <h2>${title}</h2>
  <table>
    <thead><tr>${headers}</tr></thead>
    <tbody>
${rows}    </tbody>
  </table>
SEC
  fi
}
"""

# Same parser as tests/test_build_summary_heredoc_window.py.
_OPEN = re.compile(r"(?<!<)<<(-?)\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2(?!<)")
_VAR = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)")
_HERE_STRING = re.compile(r"<<<\s*\"?\$\{?([A-Za-z_][A-Za-z0-9_]*)")


def heredocs(src: str) -> list[tuple[str, bool, str]]:
    """(delimiter, expands_variables, body) for every heredoc in a shell script."""
    found, lines, i = [], src.splitlines(), 0
    while i < len(lines):
        m = None if lines[i].lstrip().startswith("#") else _OPEN.search(lines[i])
        if not m:
            i += 1
            continue
        strip_tabs, quoted, delim = m.group(1) == "-", bool(m.group(2)), m.group(3)
        body, i = [], i + 1
        while i < len(lines) and (lines[i].lstrip("\t") if strip_tabs else lines[i]) != delim:
            body.append(lines[i])
            i += 1
        found.append((delim, not quoted, "\n".join(body)))
        i += 1
    return found


def _expanded(body: str) -> set[str]:
    return set(_VAR.findall(body))


def _src() -> str:
    return SCRIPT.read_text(encoding="utf-8")


def _section_block_function(src: str) -> str:
    m = re.search(r"^section_block\(\) \{\n.*?^\}\n", src, re.S | re.M)
    assert m, "section_block() not found in generate-hub-page.sh"
    return m.group(0)


def test_the_script_has_heredocs_to_check():
    """Guards the guard: a parser that finds nothing would pass everything below."""
    docs = heredocs(_src())
    expanding = {delim for delim, expands, _ in docs if expands}
    assert {"SEC", "HEAD"} <= expanding, docs
    assert any(delim == "PY" and not expands for delim, expands, _ in docs), docs


def test_section_rows_never_expand_inside_a_heredoc():
    for delim, expands, body in heredocs(_src()):
        if expands:
            rows = sorted(v for v in _expanded(body) if "row" in v.lower())
            assert not rows, (
                f"{rows} expand inside the <<{delim} heredoc again: a section block of "
                "65,537-65,664 bytes will hang forever under Git Bash. printf the rows "
                "between two heredocs."
            )


def test_heredocs_expand_only_bounded_values():
    for delim, expands, body in heredocs(_src()):
        if expands:
            unbounded = _expanded(body) - BOUNDED
            assert not unbounded, (
                f"<<{delim} expands {sorted(unbounded)}. If a value grows with docs/, "
                "printf it between heredocs; if it is bounded, add it to BOUNDED."
            )


def test_rows_go_out_through_printf_and_no_unbounded_here_string():
    src = _src()
    assert "printf '%s' \"$rows\"" in _section_block_function(src)
    here = set(_HERE_STRING.findall(src))
    assert here <= BOUNDED_HERE_STRINGS, (
        f"here-string of {sorted(here - BOUNDED_HERE_STRINGS)}: <<< uses the same pipe "
        "as a heredoc and hangs in the same window."
    )


def test_checker_flags_the_single_heredoc_form():
    """Negative control: the pre-fix shape must fail the checks above."""
    (delim, expands, body), = heredocs(OLD_SECTION_BLOCK)
    assert (delim, expands) == ("SEC", True)
    assert "rows" in _expanded(body)
    assert "rows" not in BOUNDED
    # ...while a quoted heredoc, a here-string and a comment are not mistaken for one.
    assert heredocs("cat <<'SEC'\n${rows}\nSEC\n")[0][1] is False
    assert heredocs('read -r x <<< "$rows"\n') == []
    assert heredocs("# cat <<SEC\n") == []
    assert _HERE_STRING.findall('done <<< "$rows"\n') == ["rows"]


# Rows as each call site actually passes them: emit_row/add_md buckets end in a
# newline; LIVE_URL_ROWS, RELATED_ROWS and the architecture-filtered `other`
# bucket come out of $(...) with it stripped, which puts `    </tbody>` on the
# last row's line. Plus shell metacharacters, which an unquoted heredoc does
# not re-expand inside a substituted value and printf '%s' must not interpret.
CASES = {
    "trailing_newline": "<tr><td>a</td></tr>\n<tr><td>b</td></tr>\n",
    "no_trailing_newline": "<tr><td>a</td></tr>\n<tr><td>b</td></tr>",
    "single_row_no_newline": "<tr><td>only</td></tr>",
    "metacharacters": "<tr><td>$HOME `id` $(uname) \\n \\\\ %s %d %% ${x} 'q' \"dq\" &amp;</td></tr>\n",
    "blank_lines": "\n\n<tr><td>a</td></tr>\n\n",
    "empty": "",
}


@pytest.mark.skipif(BASH is None, reason="bash not on PATH")
@pytest.mark.parametrize("case", sorted(CASES))
def test_section_block_writes_the_same_bytes_as_the_single_heredoc_form(case, tmp_path):
    driver = tmp_path / "driver.sh"
    driver.write_bytes(
        (
            _section_block_function(_src())
            + OLD_SECTION_BLOCK
            + '"$1" "$HUB_TITLE" "$HUB_ROWS" "$HUB_HEADERS"\n'
        ).encode("utf-8")
    )
    env = {
        **os.environ,
        "HUB_TITLE": "Reports",
        "HUB_ROWS": CASES[case],
        "HUB_HEADERS": "<th>Title</th><th>Path</th><th>Updated</th>",
    }

    def run(fn: str) -> bytes:
        r = subprocess.run(
            [BASH, driver.as_posix(), fn],
            env=env, capture_output=True, timeout=60, check=True,
        )
        return r.stdout

    old, new = run("old_section_block"), run("section_block")
    assert new == old
    if CASES[case]:
        assert new.endswith(b"  </table>\n")
        assert CASES[case].encode("utf-8") in new
    else:
        assert new == b""
