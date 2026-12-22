#!/usr/bin/env python3
"""render-reference-document-kit.py -- build docs/documents/reference-document-kit.html.

The kit page is the "reference pattern" scripts/export-doc-pdf.sh points to: print
rules that keep tall cards from leaving blank pages, plus click-to-zoom photographs.
It used to be a hand-written HTML file with its own theme; since v7.9.0 it is
generated in the GOCO document house style (scripts/vendor/goco_document.py,
vendored from eukrit/go-access-gateway scripts/lib/goco_document.py, Rule 21) and
only the KIT blocks below are specific to it. Edit THIS file, not the HTML.

    python scripts/render-reference-document-kit.py            # write the page
    python scripts/render-reference-document-kit.py --check    # exit 1 if stale

Deterministic: no network, no clock.
"""
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "vendor"))
from goco_document import render_document, section, table, e  # noqa: E402

OUT = HERE.parent / "docs" / "documents" / "reference-document-kit.html"


def _ph(w: str, fill: str, label: str) -> str:
    """Inline SVG placeholder photograph (data URI), as the original kit used."""
    return ("data:image/svg+xml;utf8,%3Csvg xmlns='http://www.w3.org/2000/svg' width='800' height='600'%3E"
            f"%3Crect width='800' height='600' fill='%23{fill}'/%3E%3Ctext x='400' y='310' "
            "font-family='sans-serif' font-size='36' fill='%235b6470' text-anchor='middle'%3E"
            f"{label}%3C/text%3E%3C/svg%3E")


# ===================== KIT -- copy from here (CSS) =====================
# Colours come from the GOCO document variables (--surface, --bg, --rule, --accent,
# --hi, --ink-3), so the kit follows the house style and its dark mode. The print
# block forces a light, colour-exact page whatever the screen theme is.
KIT_CSS = """
  /* Finding cards: photograph left, definitions right. */
  .card { display: grid; grid-template-columns: 260px minmax(0, 1fr); gap: 0;
          background: var(--surface); border: 1px solid var(--rule); border-left: 4px solid var(--hi);
          border-radius: 8px; overflow: hidden; }
  .card > figure { margin: 0; background: var(--bg); }
  .card > figure img { display: block; width: 100%; height: 100%; min-height: 200px; object-fit: cover; }
  .card .body { padding: 16px 20px; min-width: 0; }
  .card-head { display: flex; gap: 8px; align-items: baseline; flex-wrap: wrap; }
  .card-head .ref { font-weight: 700; color: var(--ink-3); font-size: 13px; }
  .card h3 { margin: 4px 0 10px; }
  .card dl { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 6px 14px; margin: 0; }
  .card dt { font-weight: 700; color: var(--accent); }
  .card dd { margin: 0; }
  .card .action { margin: 12px 0 0; padding-top: 10px; border-top: 1px solid var(--rule); }
  .gallery { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 8px; margin: 12px 0 0; }
  .gallery img { display: block; width: 100%; aspect-ratio: 4 / 3; object-fit: cover; border-radius: 8px;
                 border: 1px solid var(--rule); }
  blockquote { margin: 0; padding: 12px 16px; background: var(--surface);
               border-left: 4px solid var(--accent); border-radius: 0 8px 8px 0; }
  @media (max-width: 640px) { .card { grid-template-columns: 1fr; } }

  /* ===================== KIT -- copy from here ===================== */

  /* Click-to-zoom. Card photographs, gallery photographs and any img.zoomable
     open full-size. Tab to a photo, Enter or Space opens, Escape or a click
     outside closes; focus returns to the photo. The caption is the image's alt
     text, so write alt text a reader can use. Hidden in print. */
  .card > figure img, .gallery img, img.zoomable { cursor: zoom-in; }
  .card > figure img:focus-visible, .gallery img:focus-visible, img.zoomable:focus-visible {
    outline: 3px solid var(--accent); outline-offset: 2px; }
  .lbx { position: fixed; inset: 0; z-index: 999; background: rgba(15,18,24,0.92);
         display: none; align-items: center; justify-content: center; padding: 24px; }
  .lbx[open] { display: flex; }
  .lbx img { max-width: 100%; max-height: 100%; object-fit: contain; border-radius: 8px;
             box-shadow: 0 24px 60px rgba(0,0,0,0.5); }
  .lbx .cap { position: absolute; left: 24px; right: 24px; bottom: 16px; margin: 0;
              color: #fff; text-align: center; font-size: 14px; }
  .lbx .x { position: absolute; top: 14px; right: 18px; width: 40px; height: 40px; border: 0;
            border-radius: 999px; background: rgba(255,255,255,0.16); color: #fff;
            font-size: 22px; line-height: 1; cursor: pointer; }
  .lbx .x:hover { background: rgba(255,255,255,0.28); }

  /* Print -- A4.
     1. Cards: two failures pull opposite ways, so the rule is split. Measured on
        real reports before settling on it.
        - A card that fits on a page stays whole. Letting every card split made
          grid cards start at the foot of a page with all their content moved
          on, leaving an EMPTY CARD FRAME (up to 16 pages in one report).
        - A card that can outgrow a page -- it holds a table or a gallery, or is
          marked class="long" -- may split. Keeping it whole cannot be honoured,
          and the engine answers with a BLANK PAGE. In print it also stacks its
          photo above its text: a split grid row leaves a heading stranded and
          an empty photo column running onto the next page, a split block does
          not. Its parts are still held together.
        If a card with neither is still taller than a page, add class="long".
     2. Never strand a lead-in: a heading, a term, or a paragraph that introduces
        a quote or table stays with what follows it.
     3. A short table stays whole; a long one (class="long") splits between rows
        and repeats its header.
     4. Colour is forced through, and the page is light whatever the screen theme. */
  @page { size: A4; margin: 14mm 12mm 16mm; }
  @media print {
    * { -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important; }
    body { background: #fff; }
    .wrap { max-width: none; padding: 0; }
    .lbx { display: none !important; }
    /* Chrome does not honour break-after/break-before between grid items, so the
       document's grid stacks are laid out as blocks on paper. Without this a heading
       or lead-in is stranded at the foot of a page. */
    section > .prose { break-inside: avoid; }
    .stack, .wrap { display: block; }
    .stack > * + * { margin-top: 14px; }
    .wrap > * + * { margin-top: 28px; }
    h1, h2, h3, .card-head, dt, p:has(+ blockquote), p:has(+ table), p:has(+ .tablebox), section > .prose:has(+ .tablebox), section > .prose:has(+ .card) { break-after: avoid; }
    blockquote, figure, table:not(.long), .card-head, dt, dd, .action, .gallery img { break-inside: avoid; }
    h1, h2, h3, h4 { break-inside: avoid; }
    .card { break-inside: avoid; }
    .card.long, .card:has(table, .gallery) { break-inside: auto; display: block; }
    .card.long > figure, .card:has(table, .gallery) > figure { break-after: avoid; }
    .card.long > figure img, .card:has(table, .gallery) > figure img { width: 100%; height: auto; }
    thead { display: table-header-group; }
    tr { break-inside: avoid; }
    .card > figure img { min-height: 0; max-height: 62mm; object-fit: contain; }
  }

  /* ===================== KIT -- copy to here ======================= */
"""

KIT_LIGHTBOX = """\
<!-- ===================== KIT -- copy from here (markup + script) ===================== -->
<div class="lbx" id="lbx" role="dialog" aria-modal="true" aria-label="Enlarged photograph">
  <button class="x" type="button" aria-label="Close">&times;</button>
  <img alt="">
  <p class="cap"></p>
</div>
<script>
(function () {
  var box = document.getElementById('lbx');
  var big = box.querySelector('img');
  var cap = box.querySelector('.cap');
  var last = null;

  function open(src, alt, from) {
    big.src = src; big.alt = alt || '';
    cap.textContent = alt || '';
    box.setAttribute('open', '');
    last = from;
    box.querySelector('.x').focus();
  }
  function close() {
    box.removeAttribute('open');
    big.removeAttribute('src');          /* not src='' -- that re-requests the page */
    if (last) { last.focus(); last = null; }
  }

  document.querySelectorAll('.card > figure img, .gallery img, img.zoomable').forEach(function (img) {
    img.tabIndex = 0;
    img.addEventListener('click', function () { open(img.src, img.alt, img); });
    img.addEventListener('keydown', function (e) {
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); open(img.src, img.alt, img); }
    });
  });

  box.addEventListener('click', function (e) {
    if (e.target === box || e.target.classList.contains('x')) { close(); }
  });
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape' && box.hasAttribute('open')) { close(); }
  });
})();
</script>
<!-- ===================== KIT -- copy to here ======================= -->"""

HEAD_NOTE = """<!--
  REFERENCE DOCUMENT KIT -- print rules and click-to-zoom photographs.
  GENERATED by scripts/render-reference-document-kit.py in the GOCO document style. Do not edit by hand.

  This is the "reference pattern" scripts/export-doc-pdf.sh points to. It is a
  working page, not documentation about one: open it in a browser to try the
  lightbox, and run ./scripts/export-doc-pdf.sh on it to see the print rules hold.

  To use it, copy the KIT blocks (the <style> rules and the lightbox markup + script
  before </body>) into your own generated page. Everything is inline on purpose: a
  page shared by email passcode through the gateway opens ONE page, so a separate
  kit.css or kit.js would be one more file to grant, and forgetting it fails silently.
  A page built with goco_document.render_document passes the CSS as extra_css and
  the markup + script as scripts=.

  Origin: built for leka-standards customer inspection reports (v1.27.0-v1.28.0),
  where whole-card break-inside:avoid cost a real report two blank A4 pages.
-->"""


def build() -> str:
    pattern_rows = [
        ["Short card", "Stays whole", "Letting it split leaves an empty card frame at the page foot"],
        ["Tall card", 'Has a table or gallery, or <code>class="long"</code>: may split, parts whole',
         "Keeping it whole leaves a blank page before it"],
        ["Lead-in paragraph", "No break after it", "A colon at the foot of a page reads as a missing sentence"],
        ["Long table", '<code>class="long"</code>: split between rows, repeat the header',
         "A table taller than a page cannot stay whole"],
        ["Photographs", "Zoom on click; hidden overlay in print",
         "Readers need the detail; paper does not need the overlay"],
    ]
    intro = (
        "<p>Every pattern below is here because it has broken a real document. Export this page with\n"
        "<code>./scripts/export-doc-pdf.sh docs/documents/reference-document-kit.html</code> and every page\n"
        "of the PDF should hold together: no heading at the foot of a page, no quote split in two, no\n"
        "blank page before the tall card, and no empty card frame at the foot of a page.</p>\n"
        "<p>A lead-in like the one ending this paragraph is the classic stranding case. It must travel\n"
        "with the quotation it introduces:</p>\n"
        "<blockquote>Quoted wording goes in a blockquote, never in an ordinary paragraph, so it can be\n"
        "kept whole across a page break and is visibly the other party's words rather than ours.</blockquote>\n"
        "<p>A short table stays in one piece:</p>\n"
    )
    sec1 = section("What this page demonstrates", intro_html="", body="    " + intro.replace("\n", "\n    ")
                   + table(["Pattern", "Rule", "Why"], pattern_rows))

    img = lambda fill, label: _ph("", fill, label)  # noqa: E731
    card1 = f"""    <article class="card">
      <figure><img src="{img('dfe4ec', 'Photograph 1')}" alt="Placeholder photograph for a short finding card"></figure>
      <div class="body">
        <div class="card-head"><span class="ref">F-01</span></div>
        <h3>A short card stays together without being told to</h3>
        <dl>
          <dt>Found</dt><dd>A card shorter than the page fits on it, so the parts rule never has to act.</dd>
          <dt>Rule</dt><dd>Its heading, each definition and its action are each kept whole.</dd>
        </dl>
        <p class="action"><b>Action:</b> nothing &mdash; this is the normal case.</p>
      </div>
    </article>
"""
    gallery = "".join(
        f'\n          <img src="{img(f, "Gallery " + l)}" alt="Gallery placeholder {l}">'
        for f, l in (("d6e2dc", "A"), ("dcd8e8", "B"), ("e8dcd8", "C"), ("dfe8d8", "D")))
    card2 = f"""    <article class="card">
      <figure><img src="{img('e7e1d6', 'Photograph 2')}" alt="Placeholder photograph for a tall finding card"></figure>
      <div class="body">
        <div class="card-head"><span class="ref">F-02</span></div>
        <h3>A tall card splits cleanly instead of leaving a blank page</h3>
        <dl>
          <dt>Found</dt><dd>This card carries a gallery and long text, so it is taller than an A4 text
          column. With <code>break-inside: avoid</code> on the whole card, the print engine cannot keep it
          together, so it moves the card to a fresh page and leaves the page before it empty.</dd>
          <dt>Rule</dt><dd>Because it holds a gallery, the card is allowed to break. Its heading, each
          term, each definition, each photograph and its action are not &mdash; so the split lands between two
          whole parts. A card without a table or gallery stays whole instead: letting every card split
          leaves an empty card frame wherever one starts too near the foot of a page.</dd>
          <dt>Evidence</dt><dd>A customer inspection report lost two A4 pages to exactly this before the
          rule changed. Its table of openings and its product proposal were the two tall cards.</dd>
          <dt>Check</dt><dd>After exporting, look for a page with no text and no image &mdash; that is a blank
          page (counting dark pixels instead flags any light page holding a short table or a footer). Then
          look at the last card on each page: a card-coloured box with nothing in it is an empty frame.</dd>
        </dl>
        <div class="gallery">{gallery}
        </div>
        <p class="action"><b>Action:</b> copy the KIT blocks into any page that carries photographs or
        tall cards, and export it before sending.</p>
      </div>
    </article>
"""
    sec2 = section("Findings", body=card1 + card2)

    long_tbl = table(["#", "Item", "Note"], [
        ["1", "Row", "Rows never split internally."],
        ["2", "Row", "The header row repeats after a page break."],
        ["3", "Row", "Only a table marked long is allowed to break at all."],
    ]).replace("<table>", '<table class="long">', 1)
    sec3 = section(
        "A long table",
        intro_html=('<p>A table that cannot fit on one page gets <code>class="long"</code>: it breaks '
                    "between rows and repeats its header on the next page.</p>"),
        body=long_tbl)

    return render_document(
        title="Reference document kit",
        eyebrow="repo-template \u00b7 Reference kit",
        dek="Print rules and click-to-zoom photographs, in one page you can copy from.",
        visibility="admin",
        project="repo-template",
        doc_kind="Reference kit",
        generator="scripts/render-reference-document-kit.py",
        body=sec1 + sec2 + sec3,
        extra_css=KIT_CSS,
        extra_head=HEAD_NOTE,
        scripts=KIT_LIGHTBOX,
    )


def main(argv: list) -> int:
    page = build()
    if "--check" in argv:
        cur = OUT.read_bytes().decode("utf-8").replace("\r\n", "\n") if OUT.exists() else ""
        if cur != page:
            sys.stderr.write(f"[kit] {OUT} is stale; run scripts/render-reference-document-kit.py\n")
            return 1
        return 0
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(page.encode("utf-8"))
    print(OUT)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
