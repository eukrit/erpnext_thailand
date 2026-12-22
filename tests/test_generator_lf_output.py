"""Generated pages are LF on every platform, so Windows and Linux CI agree.

Two generators leaked CR into their output on Windows (Git Bash + python):

* generate-architecture-page.sh wrote the page with ``Path.write_text``. Text
  mode on Windows translates every "\\n" to CRLF, so docs/architecture.html was
  CRLF throughout. Found by the claude-template-v6 apply-to-existing fixture
  "bytes: a CRLF-configured template still delivers LF files" (v6.9.10), which
  had to scope docs/*.html out of its assertion because of it.

* generate-hub-page.sh reads three multi-line values from python through
  ``$(...)``: the ``hub.exclude`` patterns and the Live URL / Related rows.
  Python's stdout on Windows is CRLF too, and Git Bash's command substitution
  drops only the TRAILING "\\r\\n". So every exclude pattern except the last
  ended in "\\r" and never matched (an excluded page was listed, on Windows
  only), and each row boundary put a CR into docs/hub.html.

Measured 2026-10-10 on NCORE100 against WSL Ubuntu, same fixture: Linux output
is byte-identical before and after this fix, and Windows output now equals it.

CI runs on Linux, and nothing runs pytest before a push (the pre-push guard
calls ``verify.sh --secrets-only``, which exits before the pytest section). So
each generator also gets a test that reproduces the Windows behaviour on Linux,
through a sitecustomize shim on PYTHONPATH:

* ``CRLF_FILES``: text-mode writes translate "\\n" to CRLF. That is exactly what
  Windows does to ``write_text``.
* ``MSYS_STDOUT``: python's stdout writes every embedded "\\n" as CRLF and holds
  the trailing newline back, writing it bare at exit. Under GNU bash's ``$(...)``
  that gives exactly what Python plus Git Bash gives: embedded CRs kept, the
  trailing one gone. A plain CRLF stdout would not do, because GNU bash keeps
  the trailing CR that MSYS strips, so it would also flag the single-line
  values that are clean on Windows.

Each shim checks itself before it is trusted. If it does not take effect, the
test skips locally and FAILS under CI, so the Linux guard cannot quietly go
away. The native tests catch the real thing on Windows.

Point either generator at a vendored copy before adopting canonical:

    ARCH_GENERATOR=<repo>/scripts/generate-architecture-page.sh \\
    HUB_GENERATOR=<repo>/scripts/generate-hub-page.sh \\
        python -m pytest tests/test_generator_lf_output.py
"""
from __future__ import annotations

if __name__ == "__main__":
    # A pytest suite: it has nothing to do as a plain script. Some project hooks
    # run tests/test_*.py by glob with python, in a venv without pytest, and this
    # file must not fail them (leka-sliders, 2026-10-31).
    raise SystemExit(0)

import os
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

REPO_ROOT = Path(__file__).resolve().parents[1]
ARCH = Path(
    os.environ.get(
        "ARCH_GENERATOR", REPO_ROOT / "scripts" / "generate-architecture-page.sh"
    )
)
HUB = Path(
    os.environ.get("HUB_GENERATOR", REPO_ROOT / "scripts" / "generate-hub-page.sh")
)
BASH = find_bash()  # never the WSL launcher; see tests/_shell.py
# A name, not a literal in each message: a backslash inside an f-string
# expression is a SyntaxError before Python 3.12.
CR = b"\r"

OWNED = own_generator_reason(REPO_ROOT, {
        "generate-architecture-page.sh": "ARCH_GENERATOR",
        "generate-hub-page.sh": "HUB_GENERATOR",
    })

pytestmark = [
    pytest.mark.skipif(BASH is None, reason="bash not on PATH"),
    pytest.mark.skipif(OWNED is not None, reason=OWNED or ""),
]

# Multi-line content in every section the two generators turn into rows: a
# wrapped bullet, a table, two Live URLs and three Related rows.
INDEX = """\
# demo-project

## Status

- Scaffold stage.
- Second status bullet
  wrapping onto a continuation line.

## Directory Map

| Path | Purpose |
|---|---|
| `src/` | code |
| `docs/` | pages |

## Connectors

- Slack: `#demo`
- Gmail Router

## User-Facing Dashboards & URLs

- Hub: https://gateway.goco.bz/demo-project/
- Summary: https://gateway.goco.bz/demo-project/build-summary.html

## Relationships

- **Depends on**: proj-a, proj-b
- **Depended on by**: proj-c
"""

CRLF_FILES = '''\
import builtins, functools, io
_real_open = io.open
def _crlf_open(file, mode="r", buffering=-1, encoding=None, errors=None,
               newline=None, closefd=True, opener=None):
    if "b" not in mode and newline is None and any(c in mode for c in "wax+"):
        newline = "\\r\\n"
    return _real_open(file, mode, buffering, encoding, errors, newline,
                      closefd, opener)
io.open = builtins.open = functools.partial(_crlf_open)  # a partial does not bind as a method (3.10 pathlib keeps io.open as a class attribute)
'''

MSYS_STDOUT = '''\
import atexit, sys

class _MsysStdout:
    def __init__(self, inner):
        self._inner = inner
        self._held = 0
    def write(self, s):
        n = len(s)
        s = "\\n" * self._held + s
        body = s.rstrip("\\n")
        self._held = len(s) - len(body)
        self._inner.write(body.replace("\\n", "\\r\\n"))
        return n
    def flush(self):
        self._inner.flush()
    def release(self):
        self._inner.write("\\n" * self._held)
        self._held = 0
        self._inner.flush()
    def __getattr__(self, name):
        return getattr(self._inner, name)

if sys.stdout is not None:
    sys.stdout.reconfigure(newline="")   # the wrapper translates, not the stream
    sys.stdout = _MsysStdout(sys.stdout)
    atexit.register(sys.stdout.release)
'''

# Same interpreter resolution as the generators: probe by RUNNING the candidate,
# never by resolving its name (tests/python-probe-test.sh explains why).
_PY = ('PY=""; for _c in python3 python py; do '
       '"$_c" -c \'import json\' >/dev/null 2>&1 && { PY="$(command -v "$_c")"; break; }; '
       'done; ')
PROBE_CRLF_FILES = (
    _PY + '"$PY" -c "import pathlib,sys; pathlib.Path(sys.argv[1]).write_text(\'a\\nb\')" "$1"'
    ' && [ "$(od -An -c "$1" | tr -d \' \')" = "a\\r\\nb" ]'
)
PROBE_MSYS_STDOUT = (
    _PY + 'x=$("$PY" -c "print(\'a\\nb\')"); y=$("$PY" -c "print(\'a\')");'
    ' [ "$x" = "$(printf \'a\\r\\nb\')" ] && [ "$y" = a ]'
)


def _env(tmp_path: Path, extra: dict[str, str] | None = None) -> dict[str, str]:
    # Strip GIT_* so a pre-push hook's exported GIT_DIR cannot aim the
    # generators' git calls at the real repository, and stop git's upward
    # search at tmp_path: a basetemp inside a work tree would otherwise make
    # the hub drop untracked fixture pages and read the outer repo's name.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env["GIT_CEILING_DIRECTORIES"] = str(tmp_path)
    env.update(extra or {})
    return env


def _shim_env(tmp_path: Path, shim: str, probe: str) -> dict[str, str]:
    shim_dir = tmp_path / "shim"
    shim_dir.mkdir()
    (shim_dir / "sitecustomize.py").write_bytes(shim.encode("utf-8"))
    prior = os.environ.get("PYTHONPATH")
    path = str(shim_dir) + (os.pathsep + prior if prior else "")
    env = _env(tmp_path, {"PYTHONPATH": path})
    # Prove the shim bites on the interpreter the generator will pick, or the
    # test could not fail.
    ok = subprocess.run(
        [BASH, "-c", probe, "probe", str(tmp_path / "probe.txt")],
        env=env, capture_output=True, timeout=60,
    ).returncode == 0
    if not ok:
        msg = "sitecustomize shim did not take effect on this interpreter"
        if os.environ.get("CI"):
            pytest.fail(msg + " — the Linux guard for this fix is not running")
        pytest.skip(msg)
    return env


def _project(tmp_path: Path) -> Path:
    project = tmp_path / "demo-project"
    (project / "docs" / "reports").mkdir(parents=True)
    (project / "PROJECT_INDEX.md").write_bytes(INDEX.encode("utf-8"))
    return project


def _run(script: Path, project: Path, env: dict[str, str]) -> None:
    try:
        subprocess.run(
            [BASH, str(script), str(project)],
            cwd=project, env=env, check=True, capture_output=True, timeout=180,
        )
    except subprocess.CalledProcessError as e:
        tail = e.stderr.decode("utf-8", "replace")[-2000:]
        pytest.fail(f"{script.name} exited {e.returncode}:\n{tail}")


def _architecture(tmp_path: Path, env: dict[str, str]) -> bytes:
    project = _project(tmp_path)
    _run(ARCH, project, env)
    page = (project / "docs" / "architecture.html").read_bytes()
    # Fixture text, not the title: the no-PROJECT_INDEX.md placeholder also
    # says "Architecture Summary", and must not pass for the real page.
    assert b"Second status bullet" in page
    return page


def _hub(tmp_path: Path, env: dict[str, str]) -> bytes:
    project = _project(tmp_path)
    for name in ("a", "b", "c"):
        (project / "docs" / "reports" / f"{name}.html").write_bytes(
            f"<html><head><title>Report {name}</title></head>"
            f"<body>{name}</body></html>\n".encode("utf-8")
        )
    # Two patterns: before the fix only the LAST one matched on Windows.
    (project / "hub.config.json").write_bytes(
        b'{"project":"demo-project","hub":{"live":{"enabled":false},'
        b'"exclude":["docs/reports/a.html","docs/reports/b.html"]}}\n'
    )
    _run(HUB, project, env)
    page = (project / "docs" / "hub.html").read_bytes()

    assert b"docs/reports/c.html" in page, "the fixture's control page is missing"
    assert b"docs/reports/a.html" not in page, "first hub.exclude pattern ignored"
    assert b"docs/reports/b.html" not in page, "last hub.exclude pattern ignored"
    # Both row builders produced several rows, so the CR check covers the
    # boundaries between them. Owner-agnostic, for vendored copies.
    for cell in (b"<td>Hub</td>", b"<td>Summary</td>",
                 b"<td>proj-a</td>", b"<td>proj-b</td>", b"<td>proj-c</td>"):
        assert cell in page, f"row {cell!r} missing"
    return page


def test_architecture_page_is_lf_under_crlf_translation(tmp_path):
    page = _architecture(tmp_path, _shim_env(tmp_path, CRLF_FILES, PROBE_CRLF_FILES))
    assert CR not in page, f"{page.count(CR)} CR byte(s) in architecture.html"


def test_architecture_page_is_lf_native(tmp_path):
    page = _architecture(tmp_path, _env(tmp_path))
    assert CR not in page, f"{page.count(CR)} CR byte(s) in architecture.html"


def test_hub_applies_every_exclude_and_is_lf_under_msys_stdout(tmp_path):
    page = _hub(tmp_path, _shim_env(tmp_path, MSYS_STDOUT, PROBE_MSYS_STDOUT))
    assert CR not in page, f"{page.count(CR)} CR byte(s) in hub.html"


def test_hub_applies_every_exclude_and_is_lf_native(tmp_path):
    page = _hub(tmp_path, _env(tmp_path))
    assert CR not in page, f"{page.count(CR)} CR byte(s) in hub.html"
