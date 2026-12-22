#!/usr/bin/env python3
"""Rule 63 Mother-to-Tenant Sanitization Gate.

Deterministic stdlib scanner that hard-fails (exit 1) if any downstream tenant
template, compliance cartridge, neutral standards pack, or Ring 2/3 federation
bundle contains Mother-tenant identifiers, real GO Slack/GCP/billing IDs,
internal GO supplier names, or cost/margin figures (Rules 25, 63).

Usage:
  python3 scripts/check-neutral-pack.py [--tenant-literals PATH] [--json] <target...>
  python3 scripts/check-neutral-pack.py --self-test [templates/tenant]
"""
from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import json
import pathlib
import re
import sys
import tempfile
from typing import Iterable

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
THIS_FILE = pathlib.Path(__file__).resolve()

SKIP_DIRS = frozenset({".git", "__pycache__", "node_modules", ".venv", "venv", ".pytest_cache"})
BINARY_EXTS = frozenset({
    ".png", ".jpg", ".jpeg", ".gif", ".ico", ".pdf", ".zip", ".tar", ".gz",
    ".tgz", ".woff", ".woff2", ".ttf", ".eot", ".pyc", ".exe", ".dll", ".so",
})


@dataclass(frozen=True)
class Rule:
    rule_id: str
    category: str
    pattern: re.Pattern[str]
    description: str


@dataclass(frozen=True)
class Finding:
    file: str
    line: int
    rule_id: str
    category: str
    match: str
    description: str


def _c(expr: str, flags: int = re.IGNORECASE) -> re.Pattern[str]:
    return re.compile(expr, flags)


BUILTIN_RULES: tuple[Rule, ...] = (
    Rule(
        "mother-gcp-project",
        "mother_infra",
        _c(r"\b(?:ai-agents-go|ai-agents-eukrit|538978391890)\b"),
        "Mother GCP project ID or number",
    ),
    Rule(
        "mother-billing-account",
        "mother_billing",
        _c(r"\b(?:01F2F6-6E8017-B0A4A7|011B97-EE77DF-A244A2)\b"),
        "Mother GCP billing account ID",
    ),
    Rule(
        "mother-domain-org",
        "mother_identity",
        _c(r"(?:goco\.bz|eukrit@gmail\.com|\bgocorp1\b|\bgoco-workspace\b|\bgoco-project-template\b|GO Corporation)"),
        "Mother domain, email, or GitHub org",
    ),
    Rule(
        "mother-owner-en",
        "mother_owner",
        _c(r"(?<![a-z0-9])eukrit(?![a-z0-9])"),
        "Mother owner English name/handle",
    ),
    Rule(
        "mother-owner-th",
        "mother_owner",
        re.compile(r"(?:พี่เอ็ก|คุณเอ็ก|(?<![ก-์])เอ็ก(?![ก-์])|อุกฤษ|ไกรโกศล|เอกฤทธิ์)"),
        "Mother owner Thai name/nickname",
    ),
    Rule(
        "mother-brands",
        "mother_brand",
        _c(r"(?<![a-z0-9])(?:leka|areda|tensile|panpruksa|nubo|pineda|latirra)(?![a-z0-9])"),
        "Mother business/brand name",
    ),
    Rule(
        "mother-address",
        "mother_address",
        _c(r"(?:Sukhumvit\s+23|P23\s+Unit\s+8A|P23\s+Tower|11/2\s+P23|อาคารพี23|ห้องเลขที่\s*8เอ)"),
        "Mother headquarters street address",
    ),
    Rule(
        "mother-slack-channel-id",
        "mother_slack",
        re.compile(r"\bC0[A-Z0-9]{8,10}\b"),
        "Hardcoded Slack channel ID (C0...)",
    ),
    Rule(
        "mother-slack-user-id",
        "mother_slack",
        re.compile(r"\bU07[A-Z0-9]{6,9}\b"),
        "Hardcoded Slack user ID (U07...)",
    ),
    Rule(
        "mother-internal-suppliers",
        "internal_supplier",
        _c(r"(?<![a-z0-9])(?:durasein|fundermax|hengxiang|yisheng|caisheng|qide)(?![a-z0-9])"),
        "Internal GO supplier name",
    ),
    Rule(
        "rule25-cost-margin-terms",
        "cost_confidentiality",
        _c(
            r"(?:\b(?:COGS|cost of goods|gross margin|gross profit|mark-?up|landed cost|cost basis"
            r"|cost build-?up|cost breakdown|unit cost|cost price|supplier price|factory price"
            r"|target cost|safety buffer|buy cost|buy price|supplier quote|prelim rate"
            r"|[0-9]+(?:\.[0-9]+)?\s*%\s*(?:GM|GP|margin)|(?:GM|GP|margin)\s*%)"
            r"|(?:÷|\bcost\s*/)\s*0\.[0-9]{1,2}\b|ต้นทุน|กำไรขั้นต้น)"
        ),
        "Rule 25/63 confidential cost, margin, or pricing-formula wording",
    ),
)


def _extract_strings(obj: object) -> list[str]:
    out: list[str] = []
    if isinstance(obj, str):
        out.append(obj)
    elif isinstance(obj, list):
        for item in obj:
            out.extend(_extract_strings(item))
    elif isinstance(obj, dict):
        for k, v in obj.items():
            if k.startswith("_") or k in {"forbidden_spellings_th", "client_facing_substitutes", "origin_country"}:
                continue
            out.extend(_extract_strings(v))
    return out


# Generic strings that also validly appear in neutral tenant schemas/configs.
_GENERIC_ALLOW = frozenset({
    "asia-southeast1",
    "peak",
    "xero",
    "2025-12-31",
    "2026-01-01",
    "2026-12-03",
    "my billing account 1",
    "tailscale (100.64.0.0/10)",
})


def load_rules_from_literals(path: pathlib.Path) -> list[Rule]:
    """Load additional Mother-tenant literal rules from a JSON overlay (e.g. goco.json)."""
    try:
        data = json.loads(path.read_text(encoding="utf-8-sig"))
    except (OSError, ValueError) as exc:
        raise ValueError(f"cannot read tenant literals file {path}: {exc}") from None
    if not isinstance(data, dict):
        raise ValueError(f"tenant literals file {path} must be a JSON object")

    extras: list[str] = []
    for s in _extract_strings(data):
        val = s.strip()
        if len(val) < 4 or val.lower() in _GENERIC_ALLOW:
            continue
        if val.startswith("eukrit/") and len(val) > 7:
            extras.append(val)
            continue
        extras.append(val)
        # Also catch short tenant_id / domain / legal fragments when distinctive.
        if "@" in val:
            extras.append(val.split("@", 1)[1])

    # Deduplicate longest-first.
    seen: list[str] = []
    for item in sorted(set(extras), key=len, reverse=True):
        if len(item) < 4 or item.lower() in _GENERIC_ALLOW:
            continue
        # Skip descriptive multi-word sentences like "go-accounting (ERPNext v16)" if already covered,
        # while keeping distinctive company names, addresses, domains, IDs.
        if item not in seen:
            seen.append(item)

    if not seen:
        return []

    escaped = "|".join(re.escape(x) for x in seen)
    return [
        Rule(
            "tenant-literals-overlay",
            "mother_overlay",
            re.compile(f"(?:{escaped})", re.IGNORECASE),
            f"Literal extracted from {path.name}",
        )
    ]


def _iter_files(targets: Iterable[pathlib.Path]) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for target in targets:
        if target.is_file():
            files.append(target)
            continue
        if not target.is_dir():
            raise FileNotFoundError(f"target path not found: {target}")
        for p in sorted(target.rglob("*")):
            if any(part in SKIP_DIRS for part in p.parts):
                continue
            if not p.is_file():
                continue
            if p.resolve() == THIS_FILE:
                continue
            if p.suffix.lower() in BINARY_EXTS:
                continue
            files.append(p)
    return files


def scan_paths(
    targets: Iterable[pathlib.Path],
    *,
    rules: Iterable[Rule] = BUILTIN_RULES,
    display_root: pathlib.Path | None = None,
) -> list[Finding]:
    """Scan files or directories deterministically and return all Rule 63 findings."""
    rule_list = tuple(rules)
    findings: list[Finding] = []
    seen_keys: set[tuple[str, int, str, str]] = set()

    for fpath in _iter_files(targets):
        raw = fpath.read_bytes()
        if b"\x00" in raw:
            continue
        text = raw.decode("utf-8", errors="replace")
        try:
            rel = fpath.resolve().relative_to(display_root.resolve()).as_posix() if display_root else fpath.as_posix()
        except ValueError:
            rel = fpath.as_posix()

        for lineno, line in enumerate(text.splitlines(), 1):
            for rule in rule_list:
                for m in rule.pattern.finditer(line):
                    matched = m.group(0)
                    key = (rel, lineno, rule.rule_id, matched)
                    if key in seen_keys:
                        continue
                    seen_keys.add(key)
                    findings.append(
                        Finding(
                            file=rel,
                            line=lineno,
                            rule_id=rule.rule_id,
                            category=rule.category,
                            match=matched[:80],
                            description=rule.description,
                        )
                    )
    return sorted(findings, key=lambda f: (f.file, f.line, f.rule_id, f.match))


def run_self_test(neutral_target: pathlib.Path) -> tuple[bool, list[str]]:
    """Verify clean neutral target passes (0 findings) and seeded synthetic leaks fail closed."""
    notes: list[str] = []
    if not neutral_target.exists():
        return False, [f"neutral target missing: {neutral_target}"]

    clean_findings = scan_paths([neutral_target], display_root=REPO_ROOT)
    if clean_findings:
        notes.append(f"FAIL: clean target {neutral_target} had {len(clean_findings)} finding(s):")
        for f in clean_findings[:10]:
            notes.append(f"  {f.file}:{f.line} [{f.rule_id}] {f.match!r}")
        return False, notes
    notes.append(f"OK: {neutral_target} passed with 0 findings")

    seeded_cases = {
        "gcp_project.json": '{"gcp_project_id": "ai-agents-go"}\n',
        "personal_proj.json": '{"exception": "ai-agents-eukrit"}\n',
        "gateway.yaml": "url: https://gateway.goco.bz/sample\n",
        "owner_en.md": "Contact Eukrit for approvals.\n",
        "owner_th.md": "แจ้ง พี่เอ็ก เพื่อยืนยัน\n",
        "brands.md": "Use Leka, Areda, Tensile, Panpruksa, Nubo templates.\n",
        "address.txt": "Deliver to P23 Unit 8A, Sukhumvit 23, Bangkok\n",
        "slack_ids.json": '{"chan": "C0CRMEV2ZFZ", "user": "U07F297K8UQ"}\n',
        "billing.json": '{"account": "01F2F6-6E8017-B0A4A7"}\n',
        "cost_leak.md": "Target 30% GM using cost ÷ 0.70 COGS and supplier price from Durasein.\n",
    }
    with tempfile.TemporaryDirectory() as tmp:
        tdir = pathlib.Path(tmp)
        for name, content in seeded_cases.items():
            p = tdir / name
            p.write_text(content, encoding="utf-8")
            hits = scan_paths([p], display_root=tdir)
            if not hits:
                notes.append(f"FAIL: seeded leak {name!r} was NOT caught")
                return False, notes
        notes.append(f"OK: all {len(seeded_cases)} seeded synthetic leak fixtures failed closed")
    return True, notes


def _configure_stdio() -> None:
    """Keep stdout/stderr UTF-8 safe even under Windows cp1252 or python -S -I."""
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except OSError:
                pass


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()
    ap = argparse.ArgumentParser(description="Rule 63 Mother-to-Tenant Sanitization Gate.")
    ap.add_argument("--tenant-literals", help="Optional JSON overlay of Mother-tenant literals (e.g. goco.json)")
    ap.add_argument("--self-test", action="store_true", help="Run built-in neutral pass + synthetic leak self-test")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    ap.add_argument("targets", nargs="*", help="Files or directories to scan")
    args = ap.parse_args(argv)

    rules = list(BUILTIN_RULES)
    if args.tenant_literals:
        try:
            rules.extend(load_rules_from_literals(pathlib.Path(args.tenant_literals)))
        except ValueError as exc:
            print(f"[check-neutral-pack] ERROR: {exc}", file=sys.stderr)
            return 2

    if args.self_test:
        target = pathlib.Path(args.targets[0]) if args.targets else (REPO_ROOT / "templates" / "tenant")
        ok, notes = run_self_test(target)
        if args.json:
            print(json.dumps({"ok": ok, "notes": notes}, indent=2, ensure_ascii=True))
        else:
            for line in notes:
                print(f"[check-neutral-pack] {line}", file=sys.stdout if ok else sys.stderr)
        return 0 if ok else 1

    if not args.targets:
        ap.error("at least one target path is required unless --self-test is set")

    try:
        findings = scan_paths([pathlib.Path(t) for t in args.targets], rules=rules)
    except OSError as exc:
        print(f"[check-neutral-pack] ERROR: {exc}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps({"ok": not findings, "count": len(findings), "findings": [asdict(f) for f in findings]}, indent=2, ensure_ascii=True))
    else:
        if findings:
            for f in findings:
                print(f"{f.file}:{f.line}: [{f.rule_id}] {f.description} (matched: {f.match!r})", file=sys.stderr)
            print(f"[check-neutral-pack] FAIL: {len(findings)} Mother-tenant or Rule 25 leak(s) found", file=sys.stderr)
        else:
            print(f"[check-neutral-pack] OK: 0 findings across {len(args.targets)} target(s)")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
