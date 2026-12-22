"""The bash the generator tests run their scripts with.

``shutil.which("bash")`` is the wrong answer on Windows when python was started
from PowerShell or cmd. There, PATH resolves ``C:\\Windows\\System32\\bash.exe``
first, which is the WSL launcher, not a bash. It runs inside the Linux VM and
cannot open a script by its Windows path. So every test that shells out failed,
for a reason unrelated to the script it was testing. Measured on NCORE100,
2026-10-24: run from PowerShell, ``test_generator_lf_output.py`` and
``test_hub_footer_generator_path.py`` gave 6 failed, 2 skipped. Run from Git
Bash, the same lookup finds Git's own bash, which is why verify.sh never saw it.

So the lookup changes only when it would hand back the launcher (or nothing) on
Windows. In that case it uses Git for Windows' bash, found next to ``git``,
else in Program Files. If there is no usable bash, it returns None, and the
callers skip rather than fail. On Linux and macOS this is
``shutil.which("bash")``, unchanged.

``own_generator_reason`` is the other thing every generator suite needs. These
suites pin the TEMPLATE's generators, so a repo that keeps its own declares it
in ``.claude/own-generators.conf`` (Rule 24) and verify.sh's ``gen_test_applies``
skips the shell suites for it. pytest never asked: a project's
``scripts/verify-project.sh`` collects ``tests/`` whole, so the four pytest
suites ran against the repo's own generator and failed by construction.
eukrit/pineda-accounting, 2026-10-29, upgrading v6.0.0 -> v6.17.0: 12
assertions, e.g. a footer naming ``scripts/ci/...`` and "50 CR byte(s) in
architecture.html". Each suite now skips itself on the same declaration.
"""
from __future__ import annotations

import os
import shutil
from pathlib import Path

# Directories whose bash.exe is the WSL launcher, never a Git Bash.
_LAUNCHER_DIRS = {"system32", "sysnative", "windowsapps"}


def _git_bash_candidates() -> list[Path]:
    out: list[Path] = []
    git = shutil.which("git")
    if git:
        # ...\Git\cmd\git.exe and ...\Git\mingw64\bin\git.exe both sit at most
        # three levels below the install root, whose bin\bash.exe is Git Bash.
        for parent in list(Path(git).resolve().parents)[:3]:
            out.append(parent / "bin" / "bash.exe")
    for env in ("ProgramFiles", "ProgramW6432", "LOCALAPPDATA"):
        root = os.environ.get(env)
        if root:
            sub = ("Programs", "Git") if env == "LOCALAPPDATA" else ("Git",)
            out.append(Path(root, *sub, "bin", "bash.exe"))
    return out


def find_bash() -> str | None:
    found = shutil.which("bash")
    if os.name != "nt":
        return found
    if found and Path(found).parent.name.lower() not in _LAUNCHER_DIRS:
        return found
    for cand in _git_bash_candidates():
        if cand.is_file():
            return str(cand)
    return None


def own_generator_reason(root: Path, generators: dict[str, str | None]) -> str | None:
    """Why to skip a suite that pins these generators, or None to run it.

    ``generators`` maps each script name the suite runs to the environment
    variable that points the suite at another copy (None if it has none). A
    generator set that way is the one under test on purpose, so its
    declaration does not count. Parsing matches verify.sh's ``gen_test_applies``:
    ``#`` starts a comment, all whitespace is dropped, the name must match whole.
    """
    conf = Path(root) / ".claude" / "own-generators.conf"
    try:
        lines = conf.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None
    declared = {"".join(l.split("#", 1)[0].split()) for l in lines}
    owned = [g for g, env in generators.items() if g in declared and not (env and env in os.environ)]
    if not owned:
        return None
    return (
        f"scripts/{', scripts/'.join(owned)} is this repo's own "
        "(.claude/own-generators.conf, Rule 24); the test pins the template's"
    )
