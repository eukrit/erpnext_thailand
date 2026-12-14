#!/usr/bin/env python3
"""ci-skip-check.py -- decide how much of a heavy CI job a pull request needs.

Prints one of three modes, and writes `mode=<mode>` and `reason=<text>` to
$GITHUB_OUTPUT when that is set:

  full     run the job as usual
  docs     every changed path is docs or data (see DOCS_PATTERNS). Heavy jobs
           skip their work; verify still scans the PR's commits for secrets.
  skip     a draft PR. Nothing runs until it is marked ready for review, which
           fires `ready_for_review` and a full run.

Usage (in a workflow step, after a checkout that holds this file):
  python3 scripts/ci-skip-check.py            reads $GITHUB_EVENT_PATH and the API
  python3 scripts/ci-skip-check.py --event E --files F   (tests: no network)

WHY IT RUNS INSIDE THE JOB (v7.7.0). A workflow-level `paths-ignore` creates no
run at all, and a REQUIRED check that never reports blocks the merge (semgrep and
trivy-fs are required in most repos). So the job always runs, asks this script,
and its later steps are conditioned on `mode == 'full'`: a skipped STEP leaves
the job's conclusion `success`, which satisfies branch protection and
scripts/check-ci-status.sh alike. Measured cost this addresses:
eukrit/cloud-computing#107 (docs-only PRs running the full verify, semgrep,
trivy-fs and build-check).

FAILS TOWARDS RUNNING. Any doubt -- not a pull_request event, no event file, the
API unreachable or refusing, more files than the API lists (3000), an empty file
list -- is `full`. This script can save minutes; it must never be the reason a
check did not run on code.

PER-REPO PATTERNS. `.github/ci-docs-paths.txt`, if present, REPLACES the default
list: one fnmatch glob per line, `#` comments allowed. A repo whose tests read
data/ (an estimator, a registry) drops `data/*` there, so a data change still
runs its tests.

Stdlib only: it also runs inside the semgrep container (Alpine, python3, no gh).
"""
from __future__ import annotations

import argparse
import fnmatch
import json
import os
import sys
import urllib.error
import urllib.request

# fnmatch's `*` matches `/` too, so `docs/*` is the whole docs/ tree and `*.md`
# is any Markdown file at any depth.
DOCS_PATTERNS = [
    "docs/*",
    "data/*",
    "*.md",
    "BUILD_LOG*",
    "*/BUILD_LOG*",
    "BUILD_LOG.d/*",
    "CHANGELOG*",
    "LICENSE",
]

API_FILE_LIMIT = 3000  # GET /pulls/{n}/files lists at most this many


def load_patterns(root: str) -> list[str]:
    path = os.path.join(root, ".github", "ci-docs-paths.txt")
    if not os.path.isfile(path):
        return DOCS_PATTERNS
    pats = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.split("#", 1)[0].strip()
            if line:
                pats.append(line)
    return pats


def is_docs(path: str, patterns: list[str]) -> bool:
    return any(fnmatch.fnmatchcase(path, p) for p in patterns)


def api_files(repo: str, number: int, token: str) -> list[str] | None:
    """Every path the PR touches (both sides of a rename), or None on any error."""
    api = os.environ.get("GITHUB_API_URL", "https://api.github.com").rstrip("/")
    if not api.startswith("https://"):
        # Only an https API is ever called: no file://, no plain http.
        print("[ci-skip-check] GITHUB_API_URL is not https; running in full", file=sys.stderr)
        return None
    out: list[str] = []
    page = 1
    while True:
        req = urllib.request.Request(
            f"{api}/repos/{repo}/pulls/{number}/files?per_page=100&page={page}",
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": f"Bearer {token}",
                "X-GitHub-Api-Version": "2022-11-28",
            },
        )
        try:
            # nosemgrep: python.lang.security.audit.dynamic-urllib-use-detected.dynamic-urllib-use-detected -- the URL is https-only (checked above), built from GITHUB_API_URL and the PR number
            with urllib.request.urlopen(req, timeout=30) as resp:
                batch = json.load(resp)
        except (urllib.error.URLError, OSError, ValueError) as exc:
            print(f"[ci-skip-check] could not list PR files ({type(exc).__name__}); running in full", file=sys.stderr)
            return None
        if not isinstance(batch, list):
            return None
        for f in batch:
            out.append(f.get("filename", ""))
            if f.get("previous_filename"):
                out.append(f["previous_filename"])
        if len(batch) < 100:
            return out
        page += 1
        if page > API_FILE_LIMIT // 100:
            return None  # truncated list: cannot prove the rest are docs


def decide(event_name: str, event: dict, files: list[str] | None, patterns: list[str]) -> tuple[str, str]:
    if event_name != "pull_request":
        return "full", f"event is {event_name or 'unknown'}, not pull_request"
    pr = event.get("pull_request") or {}
    if pr.get("draft"):
        return "skip", "draft PR -- runs in full when marked ready for review"
    if files is None:
        return "full", "changed files unknown"
    if not files:
        return "full", "no changed files listed"
    code = [f for f in files if not is_docs(f, patterns)]
    if code:
        return "full", f"{len(code)} of {len(files)} changed path(s) are not docs/data, e.g. {code[0]}"
    return "docs", f"all {len(files)} changed path(s) are docs/data"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--event", help="event payload JSON (default $GITHUB_EVENT_PATH)")
    ap.add_argument("--event-name", help="default $GITHUB_EVENT_NAME")
    ap.add_argument("--files", help="file with one changed path per line (skips the API)")
    ap.add_argument("--root", default=".", help="repo root, for .github/ci-docs-paths.txt")
    args = ap.parse_args()

    event_name = args.event_name or os.environ.get("GITHUB_EVENT_NAME", "")
    event_path = args.event or os.environ.get("GITHUB_EVENT_PATH", "")
    event: dict = {}
    if event_path and os.path.isfile(event_path):
        try:
            with open(event_path, encoding="utf-8") as fh:
                event = json.load(fh)
        except (OSError, ValueError):
            event = {}

    files: list[str] | None = None
    if args.files:
        with open(args.files, encoding="utf-8") as fh:
            files = [ln.strip() for ln in fh if ln.strip()]
    elif event_name == "pull_request" and not (event.get("pull_request") or {}).get("draft"):
        pr = event.get("pull_request") or {}
        repo = os.environ.get("GITHUB_REPOSITORY", "")
        token = os.environ.get("GITHUB_TOKEN", "")
        changed = pr.get("changed_files")
        if isinstance(changed, int) and changed >= API_FILE_LIMIT:
            files = None
        elif repo and token and pr.get("number"):
            files = api_files(repo, int(pr["number"]), token)

    mode, reason = decide(event_name, event, files, load_patterns(args.root))
    print(f"[ci-skip-check] mode={mode}: {reason}", file=sys.stderr)
    print(mode)
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write(f"mode={mode}\nreason={reason}\n")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary and mode != "full":
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write(f"**ci-skip-check: {mode}** -- {reason}. The heavy steps of this job did not run.\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
