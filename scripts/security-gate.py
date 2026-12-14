#!/usr/bin/env python3
"""security-gate.py — the one gate semgrep.yml, trivy-fs.yml and cloudbuild.yaml share.

Reads a scanner's JSON report, splits findings into NEW / baselined / overdue,
writes a markdown summary to stdout (callers append it to $GITHUB_STEP_SUMMARY)
and decides the exit code:

  enforcing (.github/security-enforce.opt-in exists)
      exit 1 on any NEW finding, or when the scanner itself failed
  report-only (no marker)
      exit 0 always; a failed scanner is still reported as an ::error:: annotation

"The scanner failed" is decided from the scanner's own exit code (--rc) and from
the report being missing or unreadable. A broken scanner must never read as a
clean repo -- the same contract as trufflehog-history-scan.sh's rc=3.

Baselines (the reason enforcement is safe to switch on in a repo with history):
  semgrep  .github/security-baseline.json -- findings accepted on purpose, keyed
           by a line-number-independent fingerprint, each with a reason and an
           expiry. Generate with --write-baseline. On a pull request semgrep also
           runs with --baseline-commit, so only findings the PR adds are reported.
  trivy    .trivyignore -- trivy's own format; give each entry `exp:YYYY-MM-DD`
           and a `#` reason line. trivy applies it itself, so findings reaching
           this gate are already the unbaselined ones.

An expired baseline entry is reported as OVERDUE but does not fail the gate: the
expiry policy is an open owner decision (design doc section 6.3, proposed 90 days).

Usage:
  security-gate.py semgrep --report semgrep.json --rc N [--baseline FILE]
  security-gate.py semgrep --report semgrep.json --write-baseline FILE --reason TEXT
  security-gate.py trivy   --report trivy.json   --rc N --fail-on HIGH,CRITICAL --title T
Common: --marker FILE (default .github/security-enforce.opt-in), --root DIR, --today YYYY-MM-DD
"""
import argparse
import datetime as dt
import hashlib
import json
import os
import pathlib
import sys

EXPIRY_DAYS = 90


def load_json(path):
    try:
        return json.loads(pathlib.Path(path).read_text(encoding="utf-8")), None
    except FileNotFoundError:
        return None, f"report {path} was not written"
    except (OSError, ValueError) as e:
        return None, f"report {path} is unreadable ({type(e).__name__})"


def fingerprint(root, result):
    """sha256 of rule + path + the matched source, whitespace-normalised.

    Line numbers are left out so an unrelated edit above a finding does not
    un-baseline it. semgrep OSS no longer returns the matched text
    (extra.lines is "requires login"), so it is read from the file.
    """
    path = result.get("path", "")
    start = int(result.get("start", {}).get("line", 0))
    end = int(result.get("end", {}).get("line", start))
    try:
        lines = (pathlib.Path(root) / path).read_text(encoding="utf-8", errors="replace").splitlines()
        src = "\n".join(l.strip() for l in lines[max(start - 1, 0):end])
    except OSError:
        src = f"@{start}-{end}"
    key = "\0".join([result.get("check_id", ""), path.replace("\\", "/"), src])
    return hashlib.sha256(key.encode("utf-8")).hexdigest()


def semgrep_findings(root, report):
    out = []
    for r in report.get("results", []):
        out.append({
            "fingerprint": fingerprint(root, r),
            "rule": r.get("check_id", "?"),
            "path": r.get("path", "?"),
            "line": r.get("start", {}).get("line", 0),
            "severity": r.get("extra", {}).get("severity", "?"),
        })
    return out


def trivy_findings(report, fail_on):
    out = []
    for res in report.get("Results") or []:
        target = res.get("Target", "?")
        for v in res.get("Vulnerabilities") or []:
            out.append({"rule": v.get("VulnerabilityID", "?"), "path": target,
                        "severity": v.get("Severity", "?"),
                        "detail": f"{v.get('PkgName', '?')} {v.get('InstalledVersion', '')} -> {v.get('FixedVersion') or 'no fix'}"})
        for m in res.get("Misconfigurations") or []:
            if m.get("Status", "FAIL") == "PASS":
                continue
            out.append({"rule": m.get("ID") or m.get("AVDID", "?"), "path": target,
                        "severity": m.get("Severity", "?"), "detail": m.get("Title", "")})
    blocking = [f for f in out if f["severity"] in fail_on]
    return out, blocking


def load_baseline(path):
    if not path or not os.path.exists(path):
        return []
    data, err = load_json(path)
    if err or not isinstance(data, dict):
        raise SystemExit(f"[security-gate] baseline {path} is unreadable -- fix it; refusing to guess")
    return data.get("semgrep", [])


def annotate(level, f):
    loc = f"file={f['path']},line={f['line']}" if f.get("line") else f"file={f['path']}"
    print(f"::{level} {loc}::{f['rule']} ({f['severity']})", file=sys.stderr)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("kind", choices=["semgrep", "trivy"])
    ap.add_argument("--report", required=True)
    ap.add_argument("--rc", type=int, default=0, help="the scanner's own exit code")
    ap.add_argument("--baseline", default=".github/security-baseline.json")
    ap.add_argument("--marker", default=".github/security-enforce.opt-in")
    ap.add_argument("--root", default=".")
    ap.add_argument("--fail-on", default="HIGH,CRITICAL")
    ap.add_argument("--title", default=None)
    ap.add_argument("--scope", default=None, help="one line saying what was scanned")
    ap.add_argument("--partial", action="store_true",
                    help="the scan covered only part of the repo (a PR diff): do not report baseline entries as fixed")
    ap.add_argument("--today", default=None)
    ap.add_argument("--write-baseline", metavar="FILE")
    ap.add_argument("--reason")
    a = ap.parse_args()

    today = dt.date.fromisoformat(a.today) if a.today else dt.date.today()
    enforcing = os.path.exists(os.path.join(a.root, a.marker))
    title = a.title or {"semgrep": "Semgrep SAST", "trivy": "Trivy"}[a.kind]
    report, err = load_json(a.report)
    # semgrep: 0 = ran, 1 = ran and found something (--error); anything else is
    # semgrep itself failing. trivy is run with --exit-code 0, so any rc is failure.
    ok_rcs = {0, 1} if a.kind == "semgrep" else {0}
    if err is None and a.rc not in ok_rcs:
        err = f"scanner exited {a.rc}"

    if a.write_baseline:
        if err:
            raise SystemExit(f"[security-gate] cannot write a baseline: {err}")
        if not a.reason:
            raise SystemExit("[security-gate] --write-baseline needs --reason (why these findings are accepted)")
        if a.kind != "semgrep":
            raise SystemExit("[security-gate] trivy baselines live in .trivyignore (exp:YYYY-MM-DD per entry)")
        keep = {e["fingerprint"]: e for e in load_baseline(a.write_baseline)}
        for f in semgrep_findings(a.root, report):
            keep.setdefault(f["fingerprint"], {
                "fingerprint": f["fingerprint"], "rule": f["rule"], "path": f["path"],
                "reason": a.reason, "added": today.isoformat(),
                "expires": (today + dt.timedelta(days=EXPIRY_DAYS)).isoformat()})
        doc = {"_doc": "Accepted semgrep findings. See scripts/security-gate.py. Each entry needs a "
                       "reason; expired entries are reported as OVERDUE.",
               "semgrep": sorted(keep.values(), key=lambda e: (e["path"], e["rule"], e["fingerprint"]))}
        pathlib.Path(a.write_baseline).write_text(json.dumps(doc, indent=2) + "\n", encoding="utf-8")
        print(f"[security-gate] wrote {len(keep)} entr{'y' if len(keep) == 1 else 'ies'} to {a.write_baseline}")
        return 0

    print(f"## {title}\n")
    if a.scope:
        print(f"Scope: {a.scope}\n")
    print(f"Mode: **{'enforcing' if enforcing else 'report-only'}**"
          + ("" if enforcing else f" -- create `{a.marker}` to make new findings blocking") + "\n")
    if err:
        print(f"**The scanner did not produce a usable result: {err}.** Nothing was checked.")
        print(f"::error::{title}: {err} -- the scan did not run, so this repo was NOT checked", file=sys.stderr)
        return 1 if enforcing else 0

    overdue, fixed = [], []
    if a.kind == "semgrep":
        findings = semgrep_findings(a.root, report)
        base = {e.get("fingerprint"): e for e in load_baseline(os.path.join(a.root, a.baseline))}
        seen = set()
        new = []
        for f in findings:
            e = base.get(f["fingerprint"])
            if e is None:
                new.append(f)
                continue
            seen.add(f["fingerprint"])
            exp = e.get("expires")
            if exp and dt.date.fromisoformat(exp) < today:
                overdue.append({**f, "expires": exp})
        fixed = [] if a.partial else [e for k, e in base.items() if k not in seen]
        print(f"Findings: **{len(findings)}** -- new **{len(new)}**, baselined {len(findings) - len(new)}"
              f" (overdue {len(overdue)})\n")
    else:
        fail_on = {s.strip().upper() for s in a.fail_on.split(",") if s.strip()}
        findings, new = trivy_findings(report, fail_on)
        print(f"Findings: **{len(findings)}** -- blocking (fixable, {', '.join(sorted(fail_on))}) **{len(new)}**."
              " `.trivyignore` was applied by trivy.\n")

    rows = [("NEW", f) for f in new] + [("OVERDUE", f) for f in overdue] \
        + [("report", f) for f in findings if f not in new and a.kind == "trivy"]
    if rows:
        print("| status | rule | where | severity |\n|---|---|---|---|")
        for status, f in rows[:200]:
            where = f"{f['path']}:{f['line']}" if f.get("line") else f["path"]
            detail = f" -- {f['detail']}" if f.get("detail") else ""
            print(f"| {status} | `{f['rule']}` | `{where}`{detail} | {f['severity']} |")
        if len(rows) > 200:
            print(f"\n... and {len(rows) - 200} more (see the uploaded report artifact).")
    if overdue:
        print(f"\n{len(overdue)} baseline entr{'y has' if len(overdue) == 1 else 'ies have'} passed "
              "their expiry: fix the finding or renew the entry with a fresh reason.")
    if fixed:
        print(f"\n{len(fixed)} baseline entr{'y matches' if len(fixed) == 1 else 'ies match'} nothing any more"
              " -- remove from the baseline: " + ", ".join(f"`{e.get('rule')}` in `{e.get('path')}`" for e in fixed[:20]))
    for f in new:
        annotate("error" if enforcing else "warning", f)
    for f in overdue:
        annotate("warning", f)
    return 1 if (enforcing and new) else 0


if __name__ == "__main__":
    sys.exit(main())
