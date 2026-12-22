#!/usr/bin/env bash
# ============================================================================
# prune-dependabot-ecosystems.sh — drop `package-ecosystem` blocks from
# .github/dependabot.yml that have no matching manifest in the target repo.
# ============================================================================
# WHY THIS EXISTS
#
# Dependabot does NOT silently skip a declared ecosystem whose manifest is
# absent. The updater container hard-fails:
#
#   | dependency_file_not_found | {"message": "No files found in /"} |
#   ##[error]Dependabot encountered an error performing the update
#
# ...so the repo's weekly "Dependabot Updates" check goes red every Monday
# for a config that was simply over-broad. Observed on eukrit/line-developer
# (node-scaffolded, template shipped a `pip` block): run 30340173749.
#
# The template ships ONE dependabot.yml covering every ecosystem it might
# scaffold; this script trims it to the ecosystems the repo actually has.
# It is invoked by setup-v5.sh and apply-to-existing.sh right after the
# language swap, and by backfill-security-ci.sh after the file is copied.
#
# Detection is by manifest presence rather than by a --language flag so that
# the same pass also trims `docker` from a repo with no Dockerfile, and so
# backfilled repos (which never had a language flag) are handled too.
# An ecosystem this script does not recognize is always KEPT — silence beats
# deleting a block we do not understand.
#
# It also swaps the scaffold source's "THIS FILE IS THE SCAFFOLD SOURCE, NOT A
# LIVE CONFIG" note (between `# >>> scaffold-source-note` and `# <<<` markers)
# for a note saying the file IS live — every installer runs this right after
# copying, so it is the one place that sees every installed copy (v6.10.4).
#
# Usage:
#   scripts/prune-dependabot-ecosystems.sh [repo-root]     # default: cwd
#
# Idempotent, and a no-op when .github/dependabot.yml is absent.
# ============================================================================
set -euo pipefail

ROOT="${1:-.}"

# Resolve the interpreter portably: Git Bash on Windows ships python3 with no
# `python` alias on some boxes, and the reverse on others.
# First interpreter that actually RUNS -- `command -v python3` can land on the
# Windows Store App Execution Alias, which resolves on PATH but prints "Python
# was not found" and exits 49 without running anything. Probing by name only
# makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[dependabot-prune] ERROR: no 'python3' or 'python' on PATH — install Python or add it to PATH." >&2; exit 1; }

"$PY" - "$ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
cfg = root / ".github" / "dependabot.yml"
if not cfg.is_file():
    sys.exit(0)

# Root-relative glob patterns that make an ecosystem's updater viable.
# github-actions is special-cased below (it always reads .github/workflows,
# regardless of the block's `directory:`).
MANIFESTS = {
    "npm":            ["package.json"],
    "pip":            ["requirements.txt", "pyproject.toml", "setup.py",
                       "setup.cfg", "Pipfile"],
    "docker":         ["Dockerfile", "Dockerfile.*", "*.Dockerfile"],
    "gomod":          ["go.mod"],
    "cargo":          ["Cargo.toml"],
    "bundler":        ["Gemfile"],
    "composer":       ["composer.json"],
    "maven":          ["pom.xml"],
    "gradle":         ["build.gradle", "build.gradle.kts"],
    "nuget":          ["*.csproj", "*.sln"],
    "terraform":      ["*.tf"],
}

# Bytes, not read_text/write_text: write_text emits os.linesep, so on Windows
# every run rewrote the file CRLF (v6.10.4). Whatever endings it has, it keeps.
raw = cfg.read_bytes().decode("utf-8")
nl = "\r\n" if "\r\n" in raw else "\n"


def finish(out):
    if out != raw:
        cfg.write_bytes(out.encode("utf-8"))
    sys.exit(0)


# The scaffold source carries a note saying it is NOT a live config. Every
# installer (setup-v5.sh, apply-to-existing.sh, backfill-security-ci.sh) copies
# it into place and then runs this script, so this is the one place that can
# make the installed file stop saying so. Delimited by marker lines rather than
# matched on its prose, so rewording the note cannot silently break the swap.
# Idempotent: a live file has no markers left to match.
SOURCE_NOTE_RE = re.compile(
    r"^# >>> scaffold-source-note.*?^# <<< scaffold-source-note[^\n]*\n",
    re.M | re.S,
)
LIVE_NOTE = (
    "# This IS the live config. It was installed from claude-template-v6's\n"
    "# .github/dependabot.yml.example and trimmed by\n"
    "# scripts/prune-dependabot-ecosystems.sh to the manifests this repo has. The\n"
    "# pruner only REMOVES blocks: if the repo gains a manifest later (say a\n"
    "# pyproject.toml in a node repo), copy the matching block back in by hand.\n"
).replace("\n", nl)
text = SOURCE_NOTE_RE.sub(lambda _m: LIVE_NOTE, raw, count=1)
lines = text.splitlines(keepends=True)

HEAD_RE = re.compile(r"^\s*-\s+package-ecosystem:\s*(.+?)\s*$")

heads = [i for i, l in enumerate(lines) if HEAD_RE.match(l)]
if not heads:
    finish(text)


def owned_start(head):
    """Absorb the comment/blank run directly above a block so a dropped block
    does not leave its orphaned `# Python (requirements.txt ...)` comment."""
    i = head
    while i > 0 and re.match(r"^\s*(#.*)?$", lines[i - 1]):
        i -= 1
    return i


bounds = [owned_start(h) for h in heads] + [len(lines)]


def field(block, name):
    """Read a scalar key nested under the block (NOT the `- package-ecosystem`
    list-item line itself, which is parsed with HEAD_RE)."""
    pat = re.compile(r"^\s+%s:\s*(.+?)\s*$" % re.escape(name))
    for l in block:
        m = pat.match(l)
        if m:
            return m.group(1).strip().strip("\"'")
    return None


def has_manifest(eco, directory):
    if eco == "github-actions":
        wf = root / ".github" / "workflows"
        return any(wf.glob("*.yml")) or any(wf.glob("*.yaml"))
    patterns = MANIFESTS.get(eco)
    if patterns is None:
        return True  # unknown ecosystem — never drop it
    d = root / (directory or "/").lstrip("/")
    if not d.is_dir():
        return False
    return any(next(d.glob(p), None) is not None for p in patterns)


kept, dropped = [], []
for n, head in enumerate(heads):
    block = lines[bounds[n]:bounds[n + 1]]
    eco = HEAD_RE.match(lines[head]).group(1).strip("\"'")
    directory = field(block, "directory")
    # `directories:` (multi-dir list form) is not modelled here — keep as-is.
    multi = any(re.match(r"^\s+directories:", l) for l in block)
    if eco and not multi and not has_manifest(eco, directory):
        dropped.append((eco, directory or "/"))
    else:
        kept.append(block)

if not dropped:
    finish(text)

if not kept:
    # An `updates:` key with no entries is an invalid config — worse than the
    # failing job we are fixing. Leave the ecosystems alone and say so.
    print("[dependabot-prune] WARNING: every ecosystem in %s lacks a manifest; "
          "leaving its ecosystems unchanged." % cfg, file=sys.stderr)
    finish(text)

head_lines = lines[:bounds[0]]
out = "".join(head_lines + [l for block in kept for l in block])
cfg.write_bytes((out.rstrip("\r\n") + nl).encode("utf-8"))

# NOTE: keep this output pure ASCII. Git Bash on Windows hands Python a cp1252
# stdout, where an em dash can raise UnicodeEncodeError and abort the setup run.
for eco, directory in dropped:
    print("[dependabot-prune] dropped '%s' (no manifest in %s) - it would fail "
          "with dependency_file_not_found" % (eco, directory))
PY
