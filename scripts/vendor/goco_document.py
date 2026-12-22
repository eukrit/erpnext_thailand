#!/usr/bin/env python3
"""goco_document.py — the GOCO document house style, as one importable file.

The canonical template for internal, non-brand pages served through
``https://gateway.goco.bz/<project-id>/<path>``: GO Corporation corporate
documents; coding / repo / cloud / architecture / platform / backend /
microservice documents; admin and HR; and any page not tied to a brand or BU.
Brand pages (Leka, Tensile, Areda, Trak, Grand Stone, Park & Garden, ...) keep
their own brand systems and must NOT use this.

Design source: cloud-computing ``docs/reports/discord-vs-buzz-slack-evaluation-2026-12.html``
(generator ``scripts/render_discord_vs_buzz_slack.py``), adopted 2026-12-19.

This file is the single source of truth. ``templates/pages/goco-document.css``
and ``templates/pages/goco-document.html`` are emitted from it
(``python scripts/lib/goco_document.py emit templates/pages``) and a test fails
if they drift. Stdlib only, so a repo can vendor this one file (Rule 21: do not
copy the CSS into each generator).

Typical use from a report generator::

    from goco_document import render_document, section, figs, table, callout

    html = render_document(
        title="Cloud Run cost review — Dec 2026",
        eyebrow="cloud-computing · Monthly review",
        dek="What we run, what it costs, what to retire.",
        meta="Prepared 2026-12-19 on NCORE100.",
        visibility="admin",
        date="2026-12-19",
        project="cloud-computing",
        generator="scripts/render_cost_review.py",
        body=section("1. Summary", intro="...", body=table([...], [...])),
    )

CLI::

    python goco_document.py emit <dir>          # write goco-document.css/.html
    python goco_document.py render --title T --body body.html [--eyebrow ..] -o out.html
    python goco_document.py css                 # print the CSS (for inlining elsewhere)
    python goco_document.py textdiff old.html new.html   # migration check: visible text unchanged?
    python goco_document.py restyle page.html...         # update rendered pages to this version
"""
from __future__ import annotations

import argparse
import difflib
import json
import re
import html as _html
import sys
from html.parser import HTMLParser
from pathlib import Path
from typing import Iterable, Sequence

GOCO_DOCUMENT_VERSION = "1.2.1"

FONT_LINKS = (
    '<link rel="preconnect" href="https://fonts.googleapis.com">\n'
    '<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>\n'
    '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@400;500'
    "&family=IBM+Plex+Sans+Condensed:wght@500;600"
    "&family=IBM+Plex+Sans+Thai:wght@400;500;600"
    '&family=IBM+Plex+Sans:ital,wght@0,400;0,500;0,600;1,400&display=swap">'
)

CSS = """\
/* GOCO document house style v1.1.0 — canonical: go-access-gateway scripts/lib/goco_document.py */
:root {
  --bg: #f5f7f9;
  --surface: #ffffff;
  --ink: #17212b;
  --ink-2: #44525f;
  --ink-3: #6b7885;
  --rule: #d9e0e6;
  --accent: #1d5f86;
  --accent-soft: #dcebf4;
  --ok: #2c7a4b;  --ok-bg: #e2f2e8;
  --warn: #8a5a00; --warn-bg: #fbefd6;
  --hi: #a33a2b;  --hi-bg: #f8e3df;
  --none: #4a5a68; --none-bg: #e7ecf0;
  --code-bg: #eef2f5;
  --f-display: "IBM Plex Sans Condensed", "IBM Plex Sans Thai", "Arial Narrow", "Helvetica Neue", Arial, sans-serif;
  --f-body: "IBM Plex Sans", "IBM Plex Sans Thai", "Segoe UI", "Helvetica Neue", Arial, sans-serif;
  --f-mono: "IBM Plex Mono", ui-monospace, "Cascadia Mono", Consolas, monospace;
}
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) {
  --bg: #0f151b; --surface: #161e26; --ink: #e3e9ee; --ink-2: #b2bec8; --ink-3: #8795a2; --rule: #2a3540;
  --accent: #8cc3e6; --accent-soft: #1b3445;
  --ok: #7fd3a0; --ok-bg: #173527; --warn: #f0c46a; --warn-bg: #3a2e12; --hi: #f29a8b; --hi-bg: #3d1f1a; --none: #b2bec8; --none-bg: #24303a;
  --code-bg: #1b252e; color-scheme: dark; } }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--ink); font: 15px/1.6 var(--f-body); }
.wrap { max-width: 1280px; margin: 0 auto; padding-inline: 20px; padding-block: 32px 72px; display: grid; gap: 40px; }
.topbar { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 10px; border-bottom: 1px solid var(--rule); padding-bottom: 14px; font-size: 12.5px; }
.brand-mark { font: 600 13px/1 var(--f-mono); letter-spacing: 0.14em; text-transform: uppercase; color: var(--ink); text-decoration: none; }
.brand-mark:hover { color: var(--accent); }
.prose { max-width: 82ch; }
h1, h2, h3 { font-family: var(--f-display); text-wrap: balance; margin: 0; line-height: 1.18; }
h1 { font-size: clamp(28px, 4vw, 39px); font-weight: 600; letter-spacing: -0.01em; }
h2 { font-size: 24px; font-weight: 600; }
h3 { font-size: 17.5px; font-weight: 600; }
p { margin: 0; }
ul, ol { margin: 0; padding-left: 20px; display: grid; gap: 6px; }
.stack { display: grid; gap: 14px; }
.eyebrow { font: 500 12px/1.4 var(--f-mono); letter-spacing: 0.08em; text-transform: uppercase; color: var(--accent); }
.dek { font-size: 16.5px; color: var(--ink-2); }
.meta { font-size: 13px; color: var(--ink-3); }
.callout { background: var(--hi-bg); border-left: 4px solid var(--hi); padding: 14px 18px; border-radius: 6px; font-size: 14px; color: var(--ink-2); }
.callout strong { color: var(--ink); }
.callout-info { background: var(--accent-soft); border-left: 4px solid var(--accent); padding: 12px 16px; border-radius: 6px; font-size: 13.5px; color: var(--ink-2); }
.callout-ok { background: var(--ok-bg); border-left: 4px solid var(--ok); padding: 12px 16px; border-radius: 6px; font-size: 13.5px; color: var(--ink-2); }
.callout-warn { background: var(--warn-bg); border-left: 4px solid var(--warn); padding: 12px 16px; border-radius: 6px; font-size: 13.5px; color: var(--ink-2); }
a { color: var(--accent); text-underline-offset: 2px; }
code, .mono-sm { font-family: var(--f-mono); font-size: 0.85em; }
code { background: var(--code-bg); padding: 1px 5px; border-radius: 4px; overflow-wrap: anywhere; }
pre { background: var(--code-bg); border-radius: 6px; padding: 12px 14px; overflow-x: auto; font: 12.5px/1.5 var(--f-mono); margin: 0; }
pre code { background: none; padding: 0; }
.num { font-variant-numeric: tabular-nums; }

.figs { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 1px; background: var(--rule); border: 1px solid var(--rule); border-radius: 8px; overflow: hidden; }
.fig { background: var(--surface); padding: 18px 20px; display: grid; gap: 6px; align-content: start; }
.fig b { font: 600 27px/1.08 var(--f-display); font-variant-numeric: tabular-nums; }
.fig span { font-size: 13px; color: var(--ink-2); }
.fig.lead b { color: var(--accent); }

.two-col { display: grid; grid-template-columns: repeat(auto-fit, minmax(360px, 1fr)); gap: 16px; }
.card-box { background: var(--surface); border: 1px solid var(--rule); border-radius: 8px; padding: 18px 20px; display: grid; gap: 10px; align-content: start; }
.card-box p { color: var(--ink-2); font-size: 13.8px; }

.tag { display: inline-block; font: 600 10.5px/1.1 var(--f-mono); padding: 2px 6px; border-radius: 4px; text-transform: uppercase; letter-spacing: 0.04em; margin-top: 4px; }
.tag-m { background: var(--ok-bg); color: var(--ok); }
.tag-e { background: var(--warn-bg); color: var(--warn); }
.tag-mix { background: var(--accent-soft); color: var(--accent); }

.chip { display: inline-block; font: 600 11px/1.2 var(--f-mono); padding: 3px 7px; border-radius: 4px; }
.chip-ok { background: var(--ok-bg); color: var(--ok); }
.chip-warn { background: var(--warn-bg); color: var(--warn); }
.chip-hi { background: var(--hi-bg); color: var(--hi); }
.chip-none { background: var(--none-bg); color: var(--none); }
.chip-info { background: var(--accent-soft); color: var(--accent); }

.bar-row { display: grid; gap: 4px; }
.bar-head { display: flex; justify-content: space-between; gap: 10px; font-size: 13px; align-items: baseline; }
.bar-track { height: 14px; border-radius: 4px; overflow: hidden; background: var(--code-bg); display: flex; }
.bar-seg { height: 100%; border-radius: 4px; }

.toolbar { display: flex; flex-wrap: wrap; justify-content: space-between; gap: 10px; align-items: center; }
.filter-bar { display: flex; flex-wrap: wrap; gap: 7px; align-items: center; }
.filter-btn { font: 500 12.5px var(--f-body); padding: 6px 12px; border-radius: 999px; border: 1px solid var(--rule); background: var(--surface); color: var(--ink-2); cursor: pointer; }
.filter-btn.active { background: var(--accent); color: #ffffff; border-color: var(--accent); }

.tablebox { overflow-x: auto; border: 1px solid var(--rule); border-radius: 8px; background: var(--surface); }
table { border-collapse: collapse; width: 100%; font-size: 13.4px; }
.tablebox.wide table { min-width: 960px; }
thead th { font: 600 12px/1.3 var(--f-display); letter-spacing: 0.04em; text-transform: uppercase; color: var(--ink-3); text-align: left; padding: 12px 11px; border-bottom: 1px solid var(--rule); }
thead th.num { text-align: right; }
tbody td { padding: 11px; vertical-align: top; border-top: 1px solid var(--rule); color: var(--ink-2); }
tbody td.num { text-align: right; white-space: nowrap; }
.svc { font-weight: 600; color: var(--ink); min-width: 205px; }
.repo { display: block; font: 400 11.5px var(--f-mono); color: var(--ink-3); margin-top: 4px; }
.basis { font-size: 12.6px; color: var(--ink-3); margin-top: 5px; line-height: 1.45; }

details { background: var(--surface); border: 1px solid var(--rule); border-radius: 8px; padding: 12px 16px; }
details > summary { cursor: pointer; color: var(--accent); font-weight: 600; font-size: 14px; }
details ul { margin: 10px 0 0; font-size: 13px; color: var(--ink-2); }

footer { font-size: 12.5px; color: var(--ink-3); border-top: 1px solid var(--rule); padding-top: 18px; display: flex; flex-wrap: wrap; justify-content: space-between; gap: 10px; }
/* Typeface lock: a GOCO page uses the IBM Plex families only, whatever a generator's extra CSS or a
   wrapped legacy page asks for. Mono for code and the template's mono labels (add .goco-mono to opt
   other text in); Condensed for headings, table heads and figures (.goco-display to opt in). */
.wrap, .wrap * { font-family: var(--f-body) !important; }
.wrap :is(h1, h2, h3, h4, h5, h6, th, legend, .fig b, .goco-display) { font-family: var(--f-display) !important; }
.wrap :is(code, pre, kbd, samp, tt, var, .mono, .mono-sm, [class*="mono"], .goco-mono, .brand-mark, .eyebrow, .tag, .chip, .repo),
.wrap :is(code, pre, kbd, samp, tt, var, .mono, .mono-sm, [class*="mono"], .goco-mono) * { font-family: var(--f-mono) !important; }
.wrap :is(button, input, select, textarea, option) { font-size: inherit; }
@media print {
  :root { --bg: #ffffff; --surface: #ffffff; --ink: #111111; --ink-2: #333333; --ink-3: #555555; --rule: #cccccc; }
  .toolbar { display: none; }
  .wrap { max-width: none; padding-block: 0; gap: 28px; }
  .card-box, .fig, tr, .callout, .callout-info { break-inside: avoid; }
  details { border: 0; padding: 0; }
  details > :not(summary) { display: block; }
  a { color: inherit; }
}
/* /goco-document */
"""

# Conformance layer for pages migrated by wrapping legacy markup (shipping-automation ``.gx-legacy``,
# human-resources ``.legacy``, cloud-computing ``#dash``; new wrappers use ``.goco-legacy``). The legacy CSS is kept so charts, forms
# and layouts work, but typography and the bare table / heading / code format are forced back to the
# reference (cloud-computing discord-vs-buzz-slack-evaluation-2026-12.html). ``!important`` is
# deliberate: scoped legacy rules out-rank any plain selector, and the owner's instruction is that the
# typeface and format follow the reference, not the legacy page. Added by ``restyle_html``.
LEGACY_SCOPE = ":is(.goco-legacy, .gx-legacy, .legacy, #dash)"
LEGACY_CSS = """\
/* goco-legacy-conformance v1.1.0 — canonical: go-access-gateway scripts/lib/goco_document.py */
.wrap > * { min-width: 0; }
S { background: transparent !important; max-width: 100%; min-width: 0; overflow-x: auto; color: #17212b; font: 15px/1.6 var(--f-body); }
S :is(h1, h2) { font-size: 24px !important; font-weight: 600 !important; line-height: 1.18 !important; letter-spacing: normal !important; text-transform: none !important; color: #17212b !important; }
S h3 { font-size: 17.5px !important; font-weight: 600 !important; line-height: 1.18 !important; letter-spacing: normal !important; text-transform: none !important; color: #17212b !important; }
S :is(h4, h5, h6) { font-size: 15px !important; font-weight: 600 !important; line-height: 1.3 !important; color: #17212b !important; }
S :is(h1, h2, h3) { margin: 1.4em 0 0.55em; }
S :is(h1, h2, h3):first-child { margin-top: 0; }
S :is(p, li) { color: #44525f; }
S code { font-size: 0.85em !important; background: #eef2f5; padding: 1px 5px; border-radius: 4px; overflow-wrap: anywhere; }
S pre { font-size: 12.5px !important; line-height: 1.5 !important; background: #eef2f5; border-radius: 6px; padding: 12px 14px; overflow-x: auto; }
S pre code { background: none; padding: 0; }
S a { color: #1d5f86; text-underline-offset: 2px; }
S table { border-collapse: collapse !important; font-size: 13.4px !important; background: #ffffff; border: 1px solid #d9e0e6; border-radius: 8px; max-width: 100%; }
S th { font-size: 12px !important; font-weight: 600 !important; line-height: 1.3 !important; letter-spacing: 0.04em !important; text-transform: uppercase !important; color: #6b7885 !important; background: transparent !important; text-align: left; padding: 12px 11px !important; border: 0 !important; border-bottom: 1px solid #d9e0e6 !important; vertical-align: bottom; }
S td { font-size: 13.4px !important; padding: 11px !important; vertical-align: top; border: 0 !important; border-top: 1px solid #d9e0e6 !important; color: #44525f; }
S tbody tr:first-child td { border-top: 0 !important; }
S :is(img, svg, canvas, video, iframe) { max-width: 100%; }
S :is([class*="kpi-value"], [class*="stat-value"], [class*="big-num"], [class*="kpi-num"]) { font-family: var(--f-display) !important; font-weight: 600 !important; font-variant-numeric: tabular-nums; }
@media print { S { overflow: visible; } }
/* /goco-legacy-conformance */
""".replace("S ", LEGACY_SCOPE + " ").replace("S, ", LEGACY_SCOPE + ", ").replace("S {", LEGACY_SCOPE + " {")

# Slots are ``{{name}}``; every slot is filled by render_document (empty string if unused).
TEMPLATE = """\
<!doctype html>
<html lang="{{lang}}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<meta name="color-scheme" content="light dark">
<meta name="generator" content="goco-document {{version}}">
<title>{{title}}</title>
{{font_links}}
<style>
{{css}}{{extra_css}}</style>
{{extra_head}}</head>
<body>
<div class="wrap">

  <nav class="topbar" aria-label="Classification and navigation">
    <a class="brand-mark" href="https://goco.bz" target="_blank" rel="noopener">GO Corporation</a>
    <span class="meta">{{topbar_meta}}</span>
  </nav>

  <header class="stack prose">
    {{eyebrow_html}}<h1>{{title}}</h1>
    {{dek_html}}{{meta_html}}</header>
{{verdict_html}}{{body}}
{{sources_html}}
  <footer>
    <span><a href="https://goco.bz" target="_blank" rel="noopener">GO Corporation Co., Ltd.</a>{{footer_left}}</span>
    <span>{{footer_right}}</span>
  </footer>

</div>
{{scripts}}</body>
</html>
"""

SLOTS = (
    "lang", "version", "title", "font_links", "css", "extra_css", "extra_head",
    "topbar_meta", "eyebrow_html", "dek_html", "meta_html", "verdict_html", "body",
    "sources_html", "footer_left", "footer_right", "scripts",
)


def e(val: object) -> str:
    """HTML-escape any value (None -> empty)."""
    return "" if val is None else _html.escape(str(val), quote=True)


# --------------------------------------------------------------------------- components
# Every component takes trusted HTML for its *_html arguments and escapes plain-text ones.

def figs(items: Iterable[tuple], label: str = "Headline figures") -> str:
    """Headline figure strip. items: (value, caption[, lead: bool]) — plain text."""
    cells = []
    for item in items:
        value, caption = item[0], item[1]
        lead = len(item) > 2 and bool(item[2])
        cls = "fig lead" if lead else "fig"
        cells.append(f'<div class="{cls}"><b class="num">{e(value)}</b><span>{e(caption)}</span></div>')
    return f'  <section class="figs" aria-label="{e(label)}">\n    ' + "\n    ".join(cells) + "\n  </section>\n"


def callout(body_html: str, kind: str = "hi") -> str:
    """Callout box. kind: hi (verdict / warning, red) | info | ok | warn."""
    cls = {"hi": "callout", "info": "callout-info", "ok": "callout-ok", "warn": "callout-warn"}[kind]
    return f'  <div class="{cls}">{body_html}</div>\n'


def chip(text: str, tone: str = "none") -> str:
    """Status chip. tone: ok | warn | hi | none | info."""
    return f'<span class="chip chip-{e(tone)}">{e(text)}</span>'


def card(title: str, body_html: str) -> str:
    return f'<div class="card-box"><h3>{e(title)}</h3>{body_html}</div>'


def cards(items: Iterable[str]) -> str:
    """Two-column grid of card() strings."""
    return '    <div class="two-col">\n      ' + "\n      ".join(items) + "\n    </div>\n"


def table(headers: Sequence[str], rows: Iterable[Sequence[str]], *, num_cols: Iterable[int] = (),
          first_col_strong: bool = True, wide: bool = False) -> str:
    """Data table. Cells are trusted HTML (escape with e() first). num_cols right-align."""
    nums = set(num_cols)
    head = "".join(f'<th class="num">{e(h)}</th>' if i in nums else f"<th>{e(h)}</th>"
                   for i, h in enumerate(headers))
    body_rows = []
    for row in rows:
        tds = []
        for i, cell in enumerate(row):
            cls = []
            if i == 0 and first_col_strong:
                cls.append("svc")
            if i in nums:
                cls.append("num")
            attr = f' class="{" ".join(cls)}"' if cls else ""
            tds.append(f"<td{attr}>{cell}</td>")
        body_rows.append("<tr>" + "".join(tds) + "</tr>")
    box = "tablebox wide" if wide else "tablebox"
    return (f'    <div class="{box}">\n      <table>\n        <thead><tr>{head}</tr></thead>\n'
            f'        <tbody>{"".join(body_rows)}</tbody>\n      </table>\n    </div>\n')


def section(heading: str, body: str = "", *, intro_html: str = "", heading_id: str = "") -> str:
    """Numbered document section: heading + optional intro prose + body components."""
    hid = f' id="{e(heading_id)}"' if heading_id else ""
    intro = f"\n      {intro_html}" if intro_html else ""
    return (f'  <section class="stack">\n    <div class="prose stack">\n      <h2{hid}>{e(heading)}</h2>{intro}\n'
            f"    </div>\n{body}  </section>\n")


def sources(items_html: Sequence[str], summary: str = "") -> str:
    """Collapsible evidence / sources list (trusted HTML items)."""
    if not items_html:
        return ""
    summary = summary or f"Sources and evidence ({len(items_html)})"
    lis = "".join(f"<li>{i}</li>" for i in items_html)
    return f"  <details>\n    <summary>{e(summary)}</summary>\n    <ul>{lis}</ul>\n  </details>\n"


# --------------------------------------------------------------------------- page

def render_document(*, title: str, body: str, eyebrow: str = "", dek: str = "", meta_html: str = "",
                    meta: str = "", visibility: str = "admin", date: str = "", project: str = "",
                    doc_kind: str = "", generator: str = "", data_source: str = "", verdict_html: str = "",
                    sources_html: str = "", extra_css: str = "", extra_head: str = "", scripts: str = "",
                    lang: str = "en", topbar_meta_html: str = "") -> str:
    """Wrap body HTML in the GOCO document shell.

    Plain-text args (title, eyebrow, dek, meta, visibility, date, project, doc_kind, generator,
    data_source) are escaped. *_html args, body, extra_css, extra_head and scripts are trusted.
    """
    if topbar_meta_html:
        topbar = topbar_meta_html
    else:
        bits = [f"Visibility: <code>{e(visibility)}</code>"] if visibility else []
        if date:
            bits.append(e(date))
        topbar = " &middot; ".join(bits)
    left = []
    if project:
        left.append(f"<code>{e(project)}</code>")
    if doc_kind:
        left.append(e(doc_kind))
    right = []
    if generator:
        right.append(f"Generator: <code>{e(generator)}</code>")
    if data_source:
        right.append(f"Data: <code>{e(data_source)}</code>")
    right.append(f"goco-document {GOCO_DOCUMENT_VERSION}")
    meta_block = meta_html or (e(meta) if meta else "")
    values = {
        "lang": e(lang),
        "version": GOCO_DOCUMENT_VERSION,
        "title": e(title),
        "font_links": FONT_LINKS,
        "css": CSS,
        "extra_css": extra_css,
        "extra_head": (extra_head + "\n") if extra_head else "",
        "topbar_meta": topbar,
        "eyebrow_html": f'<div class="eyebrow">{e(eyebrow)}</div>\n    ' if eyebrow else "",
        "dek_html": f'<p class="dek">{e(dek)}</p>\n    ' if dek else "",
        "meta_html": f'<p class="meta">{meta_block}</p>\n  ' if meta_block else "",
        "verdict_html": ("\n" + callout(verdict_html)) if verdict_html else "",
        "body": "\n" + body,
        "sources_html": sources_html,
        "footer_left": (" &middot; " + " &middot; ".join(left)) if left else "",
        "footer_right": " &middot; ".join(right),
        "scripts": (scripts + "\n") if scripts else "",
    }
    return fill(TEMPLATE, values)


def fill(template: str, values: dict) -> str:
    out = template
    for k in SLOTS:
        out = out.replace("{{" + k + "}}", values.get(k, ""))
    return out


def blank_template() -> str:
    """The template with CSS/fonts inlined and content slots left as {{placeholders}}."""
    keep = {k: "{{" + k + "}}" for k in SLOTS}
    keep.update(css=CSS, font_links=FONT_LINKS, version=GOCO_DOCUMENT_VERSION, extra_css="", lang="en")
    return fill(TEMPLATE, keep)


class _Text(HTMLParser):
    """Collect visible text (skips <style>, <script>, <head>)."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.words: list[str] = []
        self._skip = 0

    def handle_starttag(self, tag, attrs):
        if tag in ("style", "script", "head"):
            self._skip += 1

    def handle_endtag(self, tag):
        if tag in ("style", "script", "head") and self._skip:
            self._skip -= 1

    def handle_data(self, data):
        if not self._skip:
            self.words.extend(data.split())


def visible_words(page_html: str) -> list[str]:
    """Visible words of a page, for checking a migration changed presentation only."""
    p = _Text()
    p.feed(page_html)
    return p.words


def text_diff(old_html: str, new_html: str) -> list[str]:
    """Unified diff of visible words (one per line). Empty list == same text."""
    return list(difflib.unified_diff(visible_words(old_html), visible_words(new_html),
                                     "old", "new", lineterm="", n=2))


_CORE_CSS_RE = re.compile(r"/\* GOCO document house style v[\d.]+.*?  a \{ color: inherit; \}\n\}\n(?:/\* /goco-document \*/\n)?", re.S)
_FONT_LINK_RE = re.compile(r'<link rel="stylesheet" href="https://fonts\.googleapis\.com/css2\?family=IBM\+Plex\+Mono[^"]*">')
_DARK_MQ_RE = re.compile(r"prefers-color-scheme\s*:\s*dark\s*\)", re.I)
_DARK_MQ_OFF = "prefers-color-scheme: dark-off-goco-legacy)"
_LEGACY_BLOCK_RE = re.compile(r"<style data-goco-conformance>.*?</style>\n?", re.S)
_LEGACY_MARKER_RE = re.compile(r"""class\s*=\s*["'][^"']*\b(?:goco-legacy|gx-legacy|legacy)\b|\bid\s*=\s*["']dash["']""")


# --------------------------------------------------------------------------- dark legacy -> light
# Some legacy pages were built dark-only (dark panels, light text). Inside the light GOCO shell that is
# not the reference format, so restyle_html turns such a palette light: every colour literal in the
# legacy CSS, style="" attributes and SVG fill/stroke attributes gets its HSL lightness inverted (hue
# and saturation kept, so status colours stay recognisable). Colours built by scripts at run time
# are not touched. A page is "dark" when its background colours are, on average, darker than its text.
_COLOR_RE = re.compile(r"#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})(?![0-9a-zA-Z_-])"
                       r"|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}\s*(?:,\s*[\d.]+%?\s*)?\)")
_STYLE_TAG_RE = re.compile(r"(<style\b[^>]*>)(.*?)(</style>)", re.S | re.I)
_ATTR_COLOR_RE = re.compile(r"""(\b(?:style|fill|stroke|stop-color|bgcolor|color)\s*=\s*)("[^"]*"|'[^']*')""", re.I)
_LIGHT_MARK = 'data-goco-light="1"'


def _rgba(c: str):
    c = c.strip()
    if c.startswith("#"):
        h = c[1:]
        if len(h) in (3, 4):
            h = "".join(ch * 2 for ch in h)
        r, g, b = (int(h[i:i + 2], 16) for i in (0, 2, 4))
        return r, g, b, (h[6:8] if len(h) == 8 else None), "hex"
    nums = re.findall(r"[\d.]+%?", c)
    return int(nums[0]), int(nums[1]), int(nums[2]), (nums[3] if len(nums) > 3 else None), "rgb"


def _luminance(c: str) -> float:
    r, g, b, _a, _f = _rgba(c)
    return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255


def _flip_color(c: str) -> str:
    import colorsys
    r, g, b, a, fmt = _rgba(c)
    h, l, s_ = colorsys.rgb_to_hls(r / 255, g / 255, b / 255)
    r2, g2, b2 = (round(x * 255) for x in colorsys.hls_to_rgb(h, 1 - l, s_))
    if fmt == "hex":
        return f"#{r2:02x}{g2:02x}{b2:02x}{a or ''}"
    return f"rgba({r2}, {g2}, {b2}, {a})" if a is not None else f"rgb({r2}, {g2}, {b2})"


def _decl_colors(css: str, prop_re: str, props: dict) -> list[str]:
    out = []
    for m in re.finditer(prop_re + r"\s*:\s*([^;}]+)", css):
        val = m.group(1)
        for v in re.findall(r"var\(\s*(--[\w-]+)", val):
            val += " " + props.get(v, "")
        out += _COLOR_RE.findall(val)[:1]
    return out


def _strip_dark_off_blocks(css: str) -> str:
    """Drop the @media blocks restyle_html switched off; they no longer paint anything."""
    out, i = [], 0
    for m in re.finditer(r"@media[^{]*dark-off-goco-legacy[^{]*\{", css):
        if m.start() < i:
            continue
        out.append(css[i:m.start()])
        depth, j = 1, m.end()
        while j < len(css) and depth:
            depth += {"{": 1, "}": -1}.get(css[j], 0)
            j += 1
        i = j
    out.append(css[i:])
    return "".join(out)


_THEME_VARIANT_RE = re.compile(
    r"""(?:^|[}\s,])[^{}]*(?:\[data-theme\s*=\s*["']?dark|:not\(\s*\[data-theme\s*=\s*["']?light["']?\s*\]\s*\))[^{}]*\{[^{}]*\}""")


def _strip_theme_variants(css: str) -> str:
    """Drop rules that apply only under a dark theme switch; the shell pins the light theme, so a
    page whose dark palette sits behind ``[data-theme="dark"]`` is a light page, not a dark one."""
    return _THEME_VARIANT_RE.sub(" ", css)


def legacy_is_dark(legacy_css: str) -> bool:
    """True when the legacy CSS paints light text on dark backgrounds."""
    legacy_css = _strip_theme_variants(_strip_dark_off_blocks(legacy_css))
    props = {m.group(1): m.group(2) for m in re.finditer(r"(--[\w-]+)\s*:\s*([^;}]+)", legacy_css)}
    bgs = _decl_colors(legacy_css, r"(?<![\w-])background(?:-color)?", props)
    fgs = _decl_colors(legacy_css, r"(?<![\w-])color", props)
    if not bgs or not fgs:
        return False
    mean = lambda xs: sum(_luminance(x) for x in xs) / len(xs)  # noqa: E731
    return mean(bgs) < 0.35 and mean(fgs) > mean(bgs) + 0.25


def _flip_text(t: str) -> str:
    return _COLOR_RE.sub(lambda m: _flip_color(m.group(0)), t)


def _lighten_legacy(page: str) -> str:
    """Invert the lightness of a dark legacy palette (see the comment above). Idempotent via a marker."""
    if _LIGHT_MARK in page:
        return page
    protected = [m.span() for m in (_CORE_CSS_RE.search(page),) if m]
    protected += [m.span() for m in _LEGACY_BLOCK_RE.finditer(page)]

    def legacy_parts(text, base):
        out, i = [], 0
        for a, b in sorted(protected):
            a, b = a - base, b - base
            if b <= 0 or a >= len(text):
                continue
            out.append((i, max(a, 0)))
            i = min(b, len(text))
        out.append((i, len(text)))
        return out

    css_all = []
    for m in _STYLE_TAG_RE.finditer(page):
        css_all += [m.group(2)[a:b] for a, b in legacy_parts(m.group(2), m.start(2))]
    if not legacy_is_dark("\n".join(css_all)):
        return page

    def fix_style(m):
        body = m.group(2)
        parts = legacy_parts(body, m.start(2))
        new, last = [], 0
        for a, b in parts:
            new.append(body[last:a])
            new.append(_flip_text(body[a:b]))
            last = b
        new.append(body[last:])
        return m.group(1) + "".join(new) + m.group(3)

    out = _STYLE_TAG_RE.sub(fix_style, page)
    bstart = out.lower().find("<body")
    if bstart >= 0:
        out = out[:bstart] + _ATTR_COLOR_RE.sub(lambda m: m.group(1) + _flip_text(m.group(2)), out[bstart:])
    return re.sub(r"<html\b", "<html " + _LIGHT_MARK, out, count=1)


def is_goco_document(page_html: str) -> bool:
    return 'name="generator" content="goco-document' in page_html


def restyle_html(page_html: str) -> str:
    """Bring an already-rendered GOCO document page up to this version. Idempotent.

    * replaces the inlined house-style CSS with the current ``CSS``;
    * if the page wraps legacy markup (``.goco-legacy`` / ``.gx-legacy`` / ``.legacy``), adds the
      ``LEGACY_CSS`` conformance layer as the last stylesheet in ``<head>`` and pins the light theme
      (legacy colours are light-only);
    * bumps the generator meta and footer version.
    Pages that are not GOCO documents are returned unchanged. Visible text is never touched.
    """
    if not is_goco_document(page_html):
        return page_html
    out = _CORE_CSS_RE.sub(lambda _m: CSS, page_html, count=1)
    out = _FONT_LINK_RE.sub(lambda _m: FONT_LINKS.rsplit("\n", 1)[-1], out, count=1)
    out = _LEGACY_BLOCK_RE.sub("", out)
    out = re.sub(r'content="goco-document [\d.]+"', f'content="goco-document {GOCO_DOCUMENT_VERSION}"', out, count=1)
    out = re.sub(r"goco-document \d+\.\d+\.\d+(</span>)", rf"goco-document {GOCO_DOCUMENT_VERSION}\1", out)
    if _LEGACY_MARKER_RE.search(out):
        # Legacy colours are light-only: the shell is pinned light, so the legacy CSS's own dark-mode
        # blocks are switched off too (an unknown media-feature value never matches).
        core = _CORE_CSS_RE.search(out)
        a, b = (core.start(), core.end()) if core else (0, 0)
        out = _DARK_MQ_RE.sub(_DARK_MQ_OFF, out[:a]) + out[a:b] + _DARK_MQ_RE.sub(_DARK_MQ_OFF, out[b:])
        out = out.replace("</head>", f"<style data-goco-conformance>\n{LEGACY_CSS}</style>\n</head>", 1)
        if not re.search(r"<html\b[^>]*data-theme=", out):
            out = re.sub(r"<html\b", '<html data-theme="light"', out, count=1)
        out = _lighten_legacy(out)
    return out


# --- wrapping an existing (non-GOCO) page -------------------------------------------------------
# Ported from shipping-automation scripts/goco_wrap.py (the most complete of the three per-repo
# wrappers written in wave 1) so a repo vendors this one file instead of keeping its own copy.
# The page's markup is kept verbatim inside ``<div class="goco-legacy">``; its CSS is kept too,
# scoped to that container (``html``/``body``/``:root`` become the container) so it cannot restyle
# the shell; legacy class names that collide with the template's own get an ``lg-`` prefix (also
# inside inline scripts, for the few names scripts toggle). The first plain-text ``<h1>`` moves into
# the shell header. Text, numbers, links, tables and images are untouched. Idempotent.

WRAP_SCOPE = ".goco-legacy"
_WRAP_KEEP = {"active", "goco-legacy"}
_WRAP_JS_RENAME = ("chip", "filter-btn")
_CLASS_ATTR_RE = re.compile(r'(\bclass\s*=\s*)(")([^"]*)(")|(\bclass\s*=\s*)(\')([^\']*)(\')', re.I)
_WRAP_REVERT = (
    WRAP_SCOPE + " :where(h1,h2,h3,h4,h5,h6,p,ul,ol,li,a,code,pre,table,thead,tbody,tr,th,td,details,"
    "summary,footer,header,nav,section,figure,button,input,select,textarea,label){all:revert}\n"
    + WRAP_SCOPE + "{min-width:0;overflow-x:auto}\n"
)


def _template_classes() -> list[str]:
    names = set(re.findall(r"\.([a-z][\w-]*)", CSS)) - {"mono-sm"}
    return sorted(names, key=len, reverse=True)


def _wrap_rename(tok: str, tpl: set) -> str:
    return "lg-" + tok if tok in tpl and tok not in _WRAP_KEEP else tok


def _wrap_rename_markup(html: str, tpl: set) -> str:
    def sub(m):
        g = m.groups()
        pre, q, val = (g[0], g[1], g[2]) if g[1] else (g[4], g[5], g[6])
        return f"{pre}{q}{' '.join(_wrap_rename(t, tpl) for t in val.split())}{q}"
    return _CLASS_ATTR_RE.sub(sub, html)


def _wrap_rename_scripts(html: str, tpl: set) -> str:
    names = [t for t in _WRAP_JS_RENAME if t in tpl]

    def fix(m):
        js = m.group(2)
        for t in names:
            js = re.sub(r"(?<![\w$-])" + re.escape(t) + r"(?![\w$-])", "lg-" + t, js)
        return m.group(1) + js + m.group(3)
    return re.sub(r"(<script(?![^>]*\bsrc=)[^>]*>)(.*?)(</script>)", fix, html, flags=re.S | re.I)


def _split_top(s: str, sep: str) -> list[str]:
    out, depth, cur, q = [], 0, [], ""
    for ch in s:
        if q:
            cur.append(ch)
            if ch == q:
                q = ""
            continue
        if ch in "\"'":
            q = ch
        elif ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        elif ch == sep and depth == 0:
            out.append("".join(cur))
            cur = []
            continue
        cur.append(ch)
    out.append("".join(cur))
    return out


def _match_brace(s: str, start: int) -> int:
    depth, i, q = 0, start, ""
    while i < len(s):
        ch = s[i]
        if q:
            if ch == "\\":
                i += 1
            elif ch == q:
                q = ""
        elif ch in "\"'":
            q = ch
        elif s.startswith("/*", i):
            i = s.find("*/", i + 2)
            if i < 0:
                return len(s)
            i += 1
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return len(s)


def _scope_selector(sel: str, scope: str, tpl: set) -> str:
    sel = sel.strip()
    if not sel:
        return sel
    sel = re.sub(r"\.([A-Za-z_][\w-]*)", lambda m: "." + _wrap_rename(m.group(1), tpl), sel)
    # A theme qualifier on the root (``:root[data-theme="dark"]``, ``html:not(.light)``) describes
    # <html>, not the container: keep it there. The shell pins <html data-theme="light">, so a dark
    # variant stays as inert as it was on a light page instead of matching the bare container.
    q = re.match(r"^(?:html|:root)((?:\[[^\]]*\]|:not\([^)]*\)|\.[\w-]+)+)(.*)$", sel, re.S)
    if q:
        rest = re.sub(r"^\s*body(?![\w-])", "", q.group(2))
        return f"html{q.group(1)} {scope}{rest}"
    m = re.match(r"^(html|body|:root)(?![\w-])(.*)$", sel, re.S)
    if m:
        rest = m.group(2)
        rest = re.sub(r"^\s*body(?![\w-])", "", rest) if m.group(1) != "body" else rest
        return scope + rest
    return f"{scope} {sel}"


def scope_css(css: str, scope: str = WRAP_SCOPE) -> str:
    """Prefix every rule in ``css`` with ``scope`` (``html``/``body``/``:root`` become the scope)."""
    tpl = set(_template_classes())
    out, i, n = [], 0, len(css)
    while i < n:
        if css.startswith("/*", i):
            j = css.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append(css[i:j])
            i = j
            continue
        if css[i].isspace():
            out.append(css[i])
            i += 1
            continue
        if css[i] == "@":
            m = re.match(r"@([\w-]+)", css[i:])
            name = m.group(1).lower() if m else ""
            semi, brace = css.find(";", i), css.find("{", i)
            if name in ("import", "charset", "namespace") or (0 <= semi < brace) or brace < 0:
                j = n if semi < 0 else semi + 1
                out.append(css[i:j])
                i = j
                continue
            j = _match_brace(css, brace)
            head, inner = css[i:brace], css[brace + 1:j]
            if name in ("media", "supports", "layer", "container", "document"):
                out.append(head + "{" + scope_css(inner, scope) + "}")
            else:  # keyframes, font-face, page ...
                out.append(head + "{" + inner + "}")
            i = j + 1
            continue
        brace = css.find("{", i)
        if brace < 0:
            out.append(css[i:])
            break
        j = _match_brace(css, brace)
        sels = ",".join(_scope_selector(s, scope, tpl) for s in _split_top(css[i:brace], ","))
        out.append(sels + "{" + css[brace + 1:j] + "}")
        i = j + 1
    return "".join(out)


def wrap_html(page_html: str, *, project: str = "", visibility: str = "admin", doc_kind: str = "",
              generator: str = "", date: str = "", title: str = "") -> str:
    """Re-render a whole existing HTML page in the GOCO document shell. Idempotent.

    ``visibility`` is only the label in the top bar: pass the page's real gateway visibility (this
    function changes no access). A page that is already a GOCO document is only restyled.
    """
    if is_goco_document(page_html):
        return restyle_html(page_html)
    tpl = set(_template_classes())
    html = page_html
    head_m = re.search(r"<head[^>]*>(.*?)</head>", html, re.S | re.I)
    body_m = re.search(r"<body([^>]*)>(.*)</body>", html, re.S | re.I)
    head = head_m.group(1) if head_m else ""
    if body_m:
        battrs, body = body_m.group(1), body_m.group(2)
        if not head_m:
            head = html[: body_m.start()]
    else:
        battrs, body = "", re.sub(r"^\s*<!doctype[^>]*>", "", html, flags=re.I)
    t = re.search(r"<title[^>]*>(.*?)</title>", head, re.S | re.I)
    page_title = _html.unescape(re.sub(r"\s+", " ", t.group(1))).strip() if t else ""
    lang_m = re.search(r"<html[^>]*\blang=[\"']([\w-]+)", html, re.I)

    styles = re.findall(r"<style[^>]*>(.*?)</style>", head, re.S | re.I)
    body_styles = re.findall(r"<style[^>]*>(.*?)</style>", body, re.S | re.I)
    rest_head = re.sub(r"<(title|style)[^>]*>.*?</\1>", "", head, flags=re.S | re.I)
    rest_head = re.sub(r"<meta\b[^>]*>",
                       lambda m: m.group(0) if re.search(r"http-equiv|property=", m.group(0), re.I) else "",
                       rest_head, flags=re.I)
    imports, scoped = [], []
    for css in styles:
        for m in re.finditer(r"@import\s+(?:url\(\s*)?['\"]?([^'\")\s;]+)['\"]?\s*\)?[^;]*;", css):
            imports.append(m.group(1))
        scoped.append(scope_css(re.sub(r"@import\s+[^;]*;", "", css)))
    for css in body_styles:
        if css.strip():
            body = body.replace(css, scope_css(css), 1)
    for url in imports:
        rest_head += f'\n<link rel="stylesheet" href="{url}">'

    h1 = re.search(r"<h1\b[^>]*>(.*?)</h1>", body, re.S | re.I)
    if not title:
        title = page_title
        if h1 and not re.search(r"<[a-z]", h1.group(1), re.I):
            title = _html.unescape(re.sub(r"\s+", " ", h1.group(1))).strip() or page_title
            body = body[: h1.start()] + body[h1.end():]
    title = title or "Untitled"

    body = _wrap_rename_scripts(_wrap_rename_markup(body, tpl), tpl)
    bclass = re.search(r'class\s*=\s*"([^"]*)"', battrs)
    bstyle = re.search(r'style\s*=\s*"([^"]*)"', battrs)
    cls = " ".join(["goco-legacy"] + [_wrap_rename(c, tpl) for c in (bclass.group(1).split() if bclass else [])])
    st = f' style="{bstyle.group(1)}"' if bstyle else ""
    other = re.sub(r'\s*(class|style)\s*=\s*"[^"]*"', "", battrs).strip()
    wrapped = f'<div class="{cls}"{st}{(" " + other) if other else ""}>\n{body}\n</div>'
    out = render_document(
        title=title, body=wrapped, eyebrow=" · ".join(x for x in (project, doc_kind) if x),
        visibility=visibility, date=date, project=project, doc_kind=doc_kind, generator=generator,
        extra_css=_WRAP_REVERT + "\n".join(scoped) + "\n", extra_head=rest_head.strip(),
        lang=lang_m.group(1) if lang_m else "en",
    )
    if page_title and page_title != title:
        # The header shows the h1; the browser tab keeps the page's own, often longer, <title>.
        out = re.sub(r"<title>.*?</title>", lambda _m: f"<title>{e(page_title)}</title>", out, count=1, flags=re.S)
    return restyle_html(out)


def doc_kind_for(rel_path: str) -> str:
    """``docs/reports/x.html`` -> ``reports``; anything else -> ``page``."""
    parts = rel_path.replace("\\", "/").split("/")
    return parts[1] if len(parts) > 2 and parts[0] == "docs" else "page"


def emit(target: Path) -> list[Path]:
    target.mkdir(parents=True, exist_ok=True)
    css_p, html_p = target / "goco-document.css", target / "goco-document.html"
    css_p.write_bytes(CSS.encode("utf-8"))
    html_p.write_bytes(blank_template().encode("utf-8"))
    return [css_p, html_p]


def _main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p_emit = sub.add_parser("emit", help="write goco-document.css and goco-document.html")
    p_emit.add_argument("dir", type=Path)
    sub.add_parser("css", help="print the CSS")
    p_d = sub.add_parser("textdiff", help="diff the visible words of two pages (exit 1 if they differ)")
    p_d.add_argument("old", type=Path)
    p_d.add_argument("new", type=Path)
    p_s = sub.add_parser("restyle", help="update rendered GOCO pages in place to this version")
    p_s.add_argument("files", type=Path, nargs="+")
    p_w = sub.add_parser("wrap", help="re-render whole existing pages in the shell, in place (idempotent)")
    p_w.add_argument("files", type=Path, nargs="+")
    p_w.add_argument("--project", required=True)
    p_w.add_argument("--visibility", default="admin", help="top-bar label for every file (default admin)")
    p_w.add_argument("--visibility-map", type=Path,
                     help="JSON {repo-relative path: visibility}; overrides --visibility per file")
    p_w.add_argument("--root", type=Path, default=Path("."), help="repo root the map's paths are relative to")
    p_w.add_argument("--generator", default="hand-authored")
    p_r = sub.add_parser("render", help="wrap a body HTML fragment")
    p_r.add_argument("--title", required=True)
    p_r.add_argument("--body", type=Path, required=True, help="file holding the body HTML fragment")
    p_r.add_argument("--eyebrow", default="")
    p_r.add_argument("--dek", default="")
    p_r.add_argument("--meta", default="")
    p_r.add_argument("--visibility", default="admin")
    p_r.add_argument("--date", default="")
    p_r.add_argument("--project", default="")
    p_r.add_argument("--generator", default="")
    p_r.add_argument("-o", "--out", type=Path)
    a = ap.parse_args(argv)
    if a.cmd == "emit":
        for p in emit(a.dir):
            print(p)
    elif a.cmd == "textdiff":
        d = text_diff(a.old.read_text(encoding="utf-8"), a.new.read_text(encoding="utf-8"))
        sys.stdout.write("\n".join(d) + ("\n" if d else ""))
        return 1 if d else 0
    elif a.cmd == "restyle":
        for f in a.files:
            src = f.read_text(encoding="utf-8")
            new = restyle_html(src)
            if new != src:
                f.write_bytes(new.encode("utf-8"))
            print(("restyled " if new != src else "unchanged ") + str(f))
    elif a.cmd == "wrap":
        vmap = json.loads(a.visibility_map.read_text(encoding="utf-8")) if a.visibility_map else {}
        root = a.root.resolve()
        for f in a.files:
            try:
                rel = f.resolve().relative_to(root).as_posix()
            except ValueError:
                rel = f.as_posix()
            src = f.read_text(encoding="utf-8")
            new = wrap_html(src, project=a.project, visibility=vmap.get(rel, a.visibility),
                            doc_kind=doc_kind_for(rel), generator=a.generator)
            if new != src:
                f.write_bytes(new.encode("utf-8"))
            print(("wrapped " if new != src else "unchanged ") + rel)
    elif a.cmd == "css":
        sys.stdout.write(CSS)
    else:
        page = render_document(title=a.title, body=a.body.read_text(encoding="utf-8"), eyebrow=a.eyebrow,
                               dek=a.dek, meta=a.meta, visibility=a.visibility, date=a.date,
                               project=a.project, generator=a.generator)
        if a.out:
            a.out.write_bytes(page.encode("utf-8"))
        else:
            sys.stdout.write(page)
    return 0


if __name__ == "__main__":
    raise SystemExit(_main(sys.argv[1:]))
