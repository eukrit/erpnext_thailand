#!/usr/bin/env python3
"""check-cost-terms.py -- no cost or margin wording on a page anyone but the owner can open.

CLAUDE.md "Cost / COGS confidentiality", rule 8. Reads gateway-pages.json (the gateway's
per-page access record). Every .html page whose visibility is not `admin` is stripped
to its visible text and searched for cost / margin terms. A page fails when it has
more hits for a term than .claude/cost-guard-baseline.json records for it.

The baseline records what was already published when a repo adopted the guard. It is
debt to show the owner, not an allowlist: add to it only for a disclosure the owner
approved, and name that approval in the commit.

  python3 scripts/check-cost-terms.py                    # check (exit 1 on a new hit)
  python3 scripts/check-cost-terms.py --write-baseline   # record today's hits (adoption)

No gateway-pages.json -> nothing to check, exit 0. Standard library only.
"""
import html
import json
import pathlib
import re
import sys

REGISTRY = pathlib.Path("gateway-pages.json")
BASELINE = pathlib.Path(".claude/cost-guard-baseline.json")

# Words that mean cost or margin in every document we write. Deliberately NOT here:
# EXW / FOB / CIF -- an RFQ asks a supplier for exactly those, and a client quote may
# name its delivery terms. "Supplier price" in a client proposal is still caught.
TERMS = re.compile(
    r"\b(?:COGS|cost of goods|gross margin|gross profit|mark-?up|landed cost|cost basis"
    r"|cost build-?up|cost breakdown|unit cost|cost price|supplier price|factory price"
    r"|target cost|safety buffer|\d+(?:\.\d+)?\s*%\s*(?:GM|GP|margin)|(?:GM|GP|margin)\s*%)"
    r"|(?:÷|\bcost\s*/)\s*0\.\d{1,2}\b|ต้นทุน|กำไรขั้นต้น",
    re.IGNORECASE,
)
HIDDEN = re.compile(r"<(script|style|template)\b[^>]*>.*?</\1\s*>|<!--.*?-->", re.S | re.I)


def page_text(path):
    raw = path.read_text(encoding="utf-8", errors="ignore")
    return html.unescape(re.sub(r"<[^>]+>", " ", HIDDEN.sub(" ", raw)))


def scan():
    pages = json.loads(REGISTRY.read_text(encoding="utf-8")).get("pages", [])
    found = {}
    for page in pages:
        rel = page.get("path", "")
        if page.get("visibility", "admin") == "admin" or not rel.endswith((".html", ".htm")):
            continue
        f = pathlib.Path(rel)
        if not f.is_file():
            continue
        counts = {}
        for m in TERMS.finditer(page_text(f)):
            key = re.sub(r"\d+(?:\.\d+)?", "N", m.group(0).lower())
            key = re.sub(r"\s+", " ", key)
            counts[key] = counts.get(key, 0) + 1
        if counts:
            found[rel] = {"visibility": page.get("visibility"), "terms": dict(sorted(counts.items()))}
    return found


def main():
    if not REGISTRY.is_file():
        print("[cost-terms] no gateway-pages.json -- nothing to check")
        return 0
    found = scan()
    if "--write-baseline" in sys.argv[1:]:
        BASELINE.parent.mkdir(exist_ok=True)
        BASELINE.write_text(json.dumps({
            "$comment": "Pages that already carried cost/margin wording when this repo adopted "
                        "scripts/check-cost-terms.py. Debt to show the owner, not an allowlist: "
                        "add a page only for a disclosure the owner approved, named in the commit.",
            "pages": found,
        }, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"[cost-terms] baseline written: {len(found)} page(s) -> {BASELINE}")
        return 0
    base = {}
    if BASELINE.is_file():
        base = json.loads(BASELINE.read_text(encoding="utf-8")).get("pages", {})
    new = []
    for rel, rec in found.items():
        allowed = base.get(rel, {}).get("terms", {})
        over = {k: v for k, v in rec["terms"].items() if v > allowed.get(k, 0)}
        if over:
            new.append((rel, rec["visibility"], over))
    for rel, vis, over in new:
        print(f"::error file={rel}::cost/margin wording on a '{vis}' page: "
              + ", ".join(f"{k} x{v}" for k, v in over.items()))
    if new:
        print(f"[cost-terms] FAIL: {len(new)} page(s) visible beyond the owner carry cost or margin "
              "wording. Strip it, or set the page to admin in gateway-pages.json. CLAUDE.md, "
              "'Cost / COGS confidentiality'.")
        return 1
    print(f"[cost-terms] OK: no new cost wording ({len(found)} baselined page(s) unchanged or better)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
