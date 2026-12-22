#!/usr/bin/env python3
"""generate-agents-md.py -- derive AGENTS.md from CLAUDE.md, without lying.

AGENTS.md is the session protocol a Codex session reads, the way CLAUDE.md is the
one a Claude session reads. Almost all of it is the same document, because almost
all of it is about the PROJECT rather than about the agent: the GCP identity, the
credential posture, ADC resolution, workspace-path resolution, the security CI,
the branch strategy, what must happen after every code change.

CANONICAL COPY: go-access-gateway/scripts/generate-agents-md.py (Rule 21)

Every other copy is a DEPLOYMENT. Fix it here, then adopt it where it is wanted;
do not edit a consumer's copy and expect the fleet to follow. `claude-template-v6`
carries a copy so new repos inherit it at scaffold time, and

    python scripts/shared_scripts_reconcile.py --script generate-agents-md.py --show-repos

reports the spread across the fleet.

THIS REPO IS THE HOME, NOT A CONSUMER. `go-access-gateway/CLAUDE.md` is a service
architecture document, not a scaffolded session protocol: it has no
`# <project> — Claude session protocol` H1 and none of the template's sections.
Running this script here fails with a message saying so, and that is correct
rather than a defect. Its `--check` is deliberately NOT wired into this repo's
verify.sh.

WHY THIS IS A GENERATOR AND NOT A find-and-replace

The first AGENTS.md in this workspace was a blind `s/Claude/Codex/` over
CLAUDE.md, and the substitution did not stop at branding. It produced:

    Runtime SA: Codex@ai-agents-go.iam.gserviceaccount.com

which is not a service account that exists. It also produced
`Codex-template-v5`, the folder `2026 Eukrit Expenses Codex`, and the paths
`.Codex/PROGRESS.md` and `.Codex/worktrees/`. A reader acting on any of those
would have been acting on a fact corrupted by a text replace.

So this script never does a global replace. Every section is classified:

  * INVARIANT  -- copied BYTE FOR BYTE. Most of the document. If it is about the
    project, there is nothing to rewrite: the project does not change because a
    different agent is reading it.
  * PRELUDE    -- copied byte for byte with an authored note prepended. For a
    section whose SUBSTANCE is a project rule but whose opening sentence claims a
    Claude-specific mechanism. Restating the body in this file instead would
    duplicate it, and a duplicate drifts.
  * REWRITTEN  -- replaced with authored text. Slash commands, Desktop hooks,
    sub-agent roles and the Session Bootstrap tiers have no automatic
    translation, and pretending otherwise is how the first version got invented.

A GUARD then asserts every protected literal survived and no known corruption
shape appears. It fails closed: nothing is written.

REPO-AGNOSTIC BY CONSTRUCTION. The project name, the scaffold template and the
hub URL are DERIVED from the source document, not hardcoded, so the same script
works in the template (where they are `{{PROJECT_NAME}}` placeholders) and in
every repo scaffolded from it. Sections are matched by prefix, because the same
section carries slightly different heading text across repos.

WHAT THE REWRITTEN SECTIONS SAY INSTEAD

Mostly: run the SCRIPTS. `/verify` is a thin wrapper over `scripts/verify.sh`,
`/ship` over `scripts/auto-commit-and-merge.sh`. Those are the actual mechanism
and they run identically from any agent, any shell and CI.

The exception worth knowing about is Session Bootstrap. A Claude Code session on
a configured machine receives workspace Rules 0-17 automatically, via managed
settings. **A Codex session does not.** A blind port would have promised that
injection and been wrong, so the rewritten section says plainly that the rules
must be read from `go-access-gateway/sop/rules.md` instead.

Deliberately NOT invented: a Codex agents/skills layout. An untracked
`.codex/agents/*.toml` and `.agents/skills/` tree exists in some checkouts from
the earlier port; its `hooks.json` references `CLAUDE_CODE_REMOTE` and its TOML
carries literal `\\r` inside instruction strings. None of it is described here,
because this script will not document a format it has not verified.

ONE PROGRESS FILE, NOT TWO. AGENTS.md points a Codex session at
`.claude/PROGRESS.md` -- the same file, under its real name. Two session-
continuity files for one repo would diverge by the second session, and the
directory a file sits in is not worth that.

Run:
  python scripts/generate-agents-md.py            # write AGENTS.md
  python scripts/generate-agents-md.py --check    # fail if missing or stale
"""

from __future__ import annotations

import argparse
import io
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(REPO, "CLAUDE.md")
TARGET = os.path.join(REPO, "AGENTS.md")


#: Sections copied byte for byte, matched on heading PREFIX. Prefixes, because
#: the same section is titled slightly differently across repos -- the template
#: has "Connectors (Desktop) - reach for the API first, even interactively"
#: where a scaffolded repo has plain "Connectors (Desktop)".
INVARIANT = (
    "Identity",
    "Credentials",
    "Minimal-code discipline",
    "Security CI",
    "Working tree",
    "Outbound documents",
    "Outbound email",
    "Slack:",
    "Mandatory after every code change",
    "Branch strategy",
    "Referenced standards",
    # Owner-mandated project rules, recorded 2026-09-28/29 in water-play,
    # leka-projects, areda-projects, tensile-projects and sport-projects. They
    # bind every agent equally -- a Codex session must not leak COGS or show a
    # Prelim rate any more than a Claude one -- so they are copied verbatim.
    # Without them the generator refused those CLAUDE.md files outright, and
    # the v6 verify.sh AGENTS.md gate failed on the upgrade (water-play v0.97.1).
    # water-projects (2026-10 split from water-play): its one-folder-per-project
    # layout and how it imports water-play's engines (lib/wp_roots.py). Project
    # facts every agent needs, so copied verbatim. Carried only in that repo's
    # own copy until v7.5.2, so each upgrade dropped them and the generator then
    # refused its CLAUDE.md (eukrit/water-projects#39).
    "Layout — one folder per project",
    "How this repo reaches water-play's engines",
    "Cost / COGS confidentiality",
    "Generated HTML — publish to the gateway",
    "Pricing standard",
    # Workspace Rule 26 (2026-10-19): binds every agent, copied verbatim.
    "Runtime guardrails",
    # Workspace Rule 27 (2026-10-23): binds every agent, copied verbatim.
    "Internal comms — Slack, not email",
    # Project content, not harness: what the repo owns and how its client
    # documents are built. Both bind a Codex session exactly as they bind a
    # Claude one. Without them the generator refused sport-projects' CLAUDE.md
    # and the v6 verify.sh failed on the upgrade (sport-projects v0.15.86).
    "Purpose & scope",
    "Client proposal standard",
    # Project rules and project facts. Each was found refusing a v6 upgrade,
    # and each binds a Codex session exactly as it binds a Claude one, so it is
    # copied verbatim -- a rewrite could only restate it, and a restatement
    # drifts. Prefixes, because every heading carries a per-repo suffix.
    #   Page Hosting           -- 30 local CLAUDE.md files; "(Rule 14)" in
    #                             marketing-automation (#90, 2026-10-18).
    #   Materials              -- leka-fence "— standing notes": an unused
    #                             supplier credit and a timber rate to check
    #                             before pricing (leka-fence v0.44.6, 2026-10-13).
    #   Project-specific rules -- marketing-automation "(non-negotiable)": no
    #                             unattended send, no guessed address, VN
    #                             consent, both suppression scopes ...
    "Page Hosting",
    "Materials",
    "Project-specific rules",
    # What the repo is for binds a Codex session too. "What this project does"
    # refused leka-sliders' upgrade (2026-10-31); the capitalised form is in use
    # as well.
    "What this project",
    "What This Project",
    # sport-product-catalogs (2026-11-07): where its data lives, two commercial
    # rules, what it chose not to copy from Leka, and that nothing is
    # provisioned yet. Project facts and rules, so copied verbatim.
    "This repo is NOT the home of record",
    "Two absolute commercial rules",
    "What was deliberately not copied",
    "Infrastructure",
    # jumping-net: what it engineers, the reference material it keeps outside
    # the repo, and its hard rules. Project facts and rules that bind a Codex
    # session as much as a Claude one, so copied verbatim. Carried only in that
    # repo's own copy until v7.5.3, so the v6, v7.2.12 and v7.5.1 upgrades each
    # dropped them and the generator then refused its CLAUDE.md
    # (eukrit/jumping-net#50). go-petty-cash has a "Hard rules for this
    # project" section too.
    "Domain",
    "Reference material",
    "Hard rules for this project",
    # lighting-website: its deployables and its hard rules (cost data never
    # reaches Medusa, Xero is Nubo only). Project facts and rules, so copied
    # verbatim. That repo is on v5 and has no generator yet, so its first
    # upgrade would have refused its CLAUDE.md on both (2026-11-24).
    "Architecture",
    "Hard rules for this repo",
    # project-automation (2026-11-16): eight project rules and project facts,
    # each of which refused that repo's upgrade until listed. All bind a Codex
    # session exactly as they bind a Claude one -- the Slack corpus is
    # confidential whoever reads it, and src/pa/slack_read.py cannot post
    # whoever imports it -- so they are copied verbatim rather than restated; a
    # restatement would duplicate a project rule into a second file and drift.
    #
    # THEY WERE HERE BEFORE, in that repo's OWN copy, added during its v7.2.7
    # upgrade on 2026-11-13. The v7.2.12 upgrade deleted all 22 lines, because
    # this generator is tier 3 and the template's copy replaces the repo's. That
    # is the Rule 24 shape precisely -- fixed locally, reverted by the next
    # upgrade -- and it cost the same reasoning twice. Hence: in the template.
    #
    # Prefixes stop before the em-dash in each heading. Matching is on prefix
    # anyway, and a non-ASCII character in this tuple is one more thing to break
    # on a cp1252 console -- which is not hypothetical in that repo, where a
    # UnicodeEncodeError killed a 187-channel harvest at channel 36 while the
    # shell reported exit 0.
    "The corpus is confidential",
    "n8n is retired",
    #
    # Three more came later and were re-added by hand at that repo's v7.7.0 and
    # v7.7.2 upgrades (eukrit/project-automation#78), the same loss again:
    #   Client status pages (v0.26.0), Project status engine (v0.27.1),
    #   Skill `thread.answer` (v0.29.0).
    "The engine:",
    "Client status pages",
    "Project status engine",
    "SO <-> Slack channel map",
    "Project intake",
    "Skill `thread.answer`",
    "Slack access is READ-ONLY",
    "Email status checks",
    "Worktree cleanup",
    # case-mall6: the case facts, the READ-ONLY evidentiary corpus, where the
    # data lives, how the pipeline runs, how the moot court is run and the Thai
    # legal glossary. Project facts and rules that bind a Codex session as much
    # as a Claude one, so copied verbatim. Carried only in that repo's own copy:
    # five since its v7.2.7 upgrade (2026-11-14), "Moot court" since 2026-11-27.
    # The v7.6.5 upgrade replaced that copy, and the generator then refused its
    # CLAUDE.md (eukrit/case-mall6#71).
    #
    # "Pipeline" and "Data stores" are generic. On 2026-11-27 no other CLAUDE.md
    # among the 145 read on NCORE100 (each at its default branch) had a section
    # any of the six would match. A repo that later writes one gets it copied
    # verbatim, where before the generator stopped and asked.
    "The case",
    "Source corpus",
    "Data stores",
    "Pipeline",
    "Moot court",
    "Thai legal glossary",
    # The repo-template v7.8.2 fleet upgrade (2026-12-11) found eight more
    # project sections, each refusing its repo's CLAUDE.md until the repo's own
    # copy carried the prefix -- a copy the next upgrade replaces. Project
    # rules and facts that bind a Codex session as much as a Claude one, so
    # copied verbatim:
    #   areda-amanta     -- "Relationships"; "AREDA DESIGN RULE — numerals ..."
    #   leka-minigolf    -- "Brand logo on every page (owner rule, 2026-10-26)"
    #   family-insurance -- "Scope & data classification (MANDATORY)"
    #   nubo-stripe      -- "Purpose" (also matches the "Purpose & scope" above)
    #   pineda-salary    -- "The payroll workbook (read this before ...)"
    #   transport        -- "Single-machine mode (Rule 5)"
    #   water-play       -- "⛔ SHARED ENGINES ONLY — project sessions go to ..."
    "Relationships",
    "AREDA DESIGN RULE",
    "Brand logo on every page",
    "Scope & data classification",
    "Purpose",
    "The payroll workbook",
    "Single-machine mode",
    "⛔ SHARED ENGINES ONLY",
    # eukrit/vendors (2026-12-17, v7.8.26): five repo-specific sections that
    # bind every agent equally (template divergence notes, vendor pipeline,
    # raw-zone pricing posture, Rule 14 page hosting, and shipping flow).
    "Divergence from template v6",
    "The vendor pipeline",
    "Raw zone",
    "Page hosting",
    "Shipping",
)

#: Copied verbatim, with an authored note prepended. See PRELUDE in the module
#: docstring for why these are not simply rewritten.
PRELUDE = {
    "Connectors": """> **Note for a non-Claude session.** The paragraph below describes where *Claude
> Desktop* keeps its connector configuration. The mechanism is harness-specific;
> **the rule is the project's and applies to you unchanged** — API-first, and for
> anything that sends, writes or publishes, commit the script. Read the four
> reasons; they cost real sessions.
""",
}

#: Replaced entirely with authored text, matched on heading prefix.
REWRITTEN = {
    "Session-start checklist": """1. Read `.claude/PROGRESS.md` (session continuity). **That path is correct and
   is not a typo.** There is one progress file per repo and every agent reads and
   writes it; two would diverge by the second session.
2. Read `PROJECT_INDEX.md` (single-page reference).
3. Read this file (you are here). `CLAUDE.md` is its sibling and the source it is
   generated from — everything outside the harness sections is identical to it by
   construction.
4. Session-start hygiene, which Claude Code exposes as `/start`, is these checks —
   run them directly:
   ```bash
   git fetch --prune && git status --short && git branch --show-current
   gcloud config get-value project      # MUST print ai-agents-go
   ```
   then read the `## Open tasks` and `## Attempt log` sections of
   `.claude/PROGRESS.md`.""",

    "Desktop-native harness": """Claude Code's Desktop app runs no local `settings.json` hooks, so its lifecycle
automation is exposed as slash commands under `.claude/commands/`. **None of that
applies to a non-Claude session, and none of it needs to.** Every one of those
commands is a thin wrapper over a script in `scripts/`, and the scripts are the
real mechanism: they run identically from any agent, any shell, and CI.

Use the scripts. They are listed in the next section.""",

    "Session commands": """The Claude-side slash command is given only so the two documents can be read
against each other. **Run the script.**

| Do this | Script | (Claude slash command) |
|---|---|---|
| Verify before pushing | `./scripts/verify.sh` | `/verify` |
| Cut a release | `./scripts/auto-commit-and-merge.sh` | `/ship` |
| Audit secrets | `./scripts/gitleaks-scan.sh` + `./scripts/trufflehog-history-scan.sh` | `/audit-secrets` |
| Regenerate the three artefacts | `./scripts/generate-build-summary.sh`, `./scripts/generate-architecture-page.sh`, `./scripts/generate-hub-page.sh` | `/hub` |
| Onboard to the gateway | `./scripts/register-with-gateway.sh` | `/onboard-gateway` |
| Next free version | `./scripts/changelog-version.sh --next` | — |
| Regenerate this file | `python scripts/generate-agents-md.py` | — |

`auto-commit-and-merge.sh` is **default-off** and gated on
`.claude/autocommit.opt-in`. Check `git status` for untracked files before
invoking it — depending on the copy it may run `git add -A`, and an unignored
stray at the repo root is exactly what that sweeps.""",

    "Roles": """Claude Code splits work across sub-agents defined in `.claude/agents/`
(`git-hygiene`, `secrets-auditor`, `release-shipper`, `goal-checker`,
`secrets-loader`, `gateway-onboarder`).

**No equivalent is described here.** Not because other runtimes lack a mechanism,
but because this file documents only what has been verified in this repo, and
that has not been. The work each role does is reachable directly through the
scripts in the table above; do it inline.""",

    "Commit convention": """Conventional Commits: `feat:`, `fix:`, `docs:`, `chore:`, `test:`, `refactor:`,
`perf:`, `ci:`, `build:`.

Co-author every agent-written commit with the agent and model that wrote it, so
the history says which one did it. The Claude side ships:

```
Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
```

Use the equivalent trailer for whichever model authored the commit. Do not copy
the line above onto a commit a different model wrote — a co-author trailer is a
statement of fact about authorship.""",

    "Session Bootstrap": """**READ THIS ONE CAREFULLY: it is the section where a non-Claude session differs
materially, and where a naive port would promise something false.**

A Claude Code session on a configured machine receives workspace **Rules 0-17
automatically**, injected as a managed `claudeMd` payload from
`go-access-gateway`. That is tier 1, it is machine-wide, and it is why neither
`CLAUDE.md` nor this file restates those rules.

**A Codex session receives none of it.** There is no managed-settings injection
for this runtime. So:

* **Read the rules yourself, from the one canonical source:**
  `go-access-gateway/sop/rules.md`. Do not work from a per-repo copy — 38 repos
  once carried one and they drifted, which is the whole reason tier 1 exists.
* **Tier 2 still works for you unchanged**, because it is just a file in this
  repo: `hub.config.json` → `ard`. Read it in place. Fill it in when scaffolding;
  put `parent` there if known, never children or aliases — only the registry
  knows those.
* **Tier 3 (fleet edges, from the registry cache) is a Claude-side refresh.**
  Treat any fleet relationship you have not read out of a file as unknown.""",
}

#: Facts that must survive untouched, independent of which repo this runs in.
#: Each was corrupted by the original find-and-replace.
#:
#: Each is required in the output ONLY WHEN THE SOURCE CONTAINS IT. The guard's
#: question is "did the transformation keep this fact?", and a fact the source
#: never stated cannot have been lost by it. Requiring it unconditionally made
#: the guard a CLAUDE.md content rule instead: water-play's pre-v6 CLAUDE.md
#: never mentions `eukrit-expenses` (nothing in that repo touches it), so its
#: v0.97.1 upgrade had to add an Identity line about another project purely to
#: get AGENTS.md written. Strictly a relaxation -- any source that carries a
#: literal is held to exactly the old standard, and FORBIDDEN still catches the
#: corruption shapes whatever the source says.
PROTECTED_STATIC = {
    "claude@ai-agents-go.iam.gserviceaccount.com": "the runtime service account",
    "ai-agents-go": "the GCP project",
    "eukrit-expenses": "the folder that owns ai-agents-eukrit",
    ".claude/PROGRESS.md": "the one session-continuity file",
}

#: Shapes the original version actually contained. Any of them means the blind
#: replace has come back.
FORBIDDEN = (
    (re.compile(r"Codex@"), "a service account renamed by find-and-replace"),
    (re.compile(r"Codex-template"), "the scaffold template renamed"),
    (re.compile(r"\.Codex/"), "a directory path renamed"),
    (re.compile(r"Expenses Codex"), "a folder name renamed"),
    (re.compile(r"Codex Code\b"), "the product name mangled"),
)

HEADER = """<!-- GENERATED FILE — DO NOT EDIT BY HAND.

     Source:    CLAUDE.md
     Generator: scripts/generate-agents-md.py
     Regenerate after any CLAUDE.md change:
         python scripts/generate-agents-md.py

     Every section except the harness ones is copied byte for byte from
     CLAUDE.md, because it is about the project and not about the agent. The
     generator refuses to write if a protected literal — the service account,
     the scaffold template, the GCP project — has changed, because the first
     hand-made version of this file was a find-and-replace that renamed a
     service account to one that does not exist.
-->
"""


def derive(source):
    """Project name, scaffold template and hub URL, read out of the source.

    Derived rather than hardcoded so one script serves the template and every
    repo scaffolded from it. The template's values are `{{PROJECT_NAME}}`
    placeholders, which are just text and derive fine.
    """
    facts = {}
    m = re.search(r"^#\s+(.+?)\s+—\s+Claude session protocol\s*$", source, re.M)
    if not m:
        raise SystemExit(
            "cannot find the H1 '# <project> — Claude session protocol' in "
            "CLAUDE.md.\n"
            "The generator derives the project name from it rather than guessing.\n"
            "\n"
            "If this repo was NOT scaffolded from repo-template (or claude-template-v6), its CLAUDE.md\n"
            "is a different kind of document and has no AGENTS.md to generate. That\n"
            "is expected, not a defect: go-access-gateway, which owns the canonical\n"
            "copy of this script, is itself one such repo.")
    facts["project"] = m.group(1)
    m = re.search(r"Scaffolded from `([^`]+)`", source)
    if m:
        facts["scaffold"] = m.group(1)
    m = re.search(r"\*\*Hub:\*\*\s*`?(https://gateway\.goco\.bz/[^`\s]+)", source)
    if m:
        facts["hub"] = m.group(1).rstrip("`")
    return facts


#: The source document's own H1. Matched so it can be dropped from the preamble.
_H1_RE = re.compile(r"^#\s+.+?\s+—\s+Claude session protocol\s*$", re.M)


def split_sections(text):
    """[(heading_or_None, body)] in document order. None is the preamble."""
    parts, heading, buf = [], None, []
    for line in text.splitlines():
        match = re.match(r"^## (.+?)\s*$", line)
        if match:
            parts.append((heading, "\n".join(buf).strip("\n")))
            heading, buf = match.group(1), []
        else:
            buf.append(line)
    parts.append((heading, "\n".join(buf).strip("\n")))
    return parts


def classify(heading):
    """('invariant'|'prelude'|'rewritten', key) or (None, None) if unknown."""
    for prefix in INVARIANT:
        if heading.startswith(prefix):
            return "invariant", prefix
    for prefix in PRELUDE:
        if heading.startswith(prefix):
            return "prelude", prefix
    for prefix in REWRITTEN:
        if heading.startswith(prefix):
            return "rewritten", prefix
    return None, None


def build():
    with io.open(SOURCE, encoding="utf-8") as fh:
        source = fh.read()

    facts = derive(source)
    sections = split_sections(source)

    unknown = [h for h, _ in sections if h and classify(h)[0] is None]
    if unknown:
        # A new section in CLAUDE.md is a DECISION, not something to guess at.
        # Copying blindly could carry harness detail into this file; dropping
        # silently would lose project detail. Stop and be told which it is.
        raise SystemExit(
            "CLAUDE.md has section(s) this generator has no rule for:\n  - "
            + "\n  - ".join(unknown)
            + "\nAdd a heading prefix for each to INVARIANT, PRELUDE or REWRITTEN"
              " in scripts/generate-agents-md.py.")

    out = [HEADER, "# %s — Codex session protocol" % facts["project"], ""]
    for heading, body in sections:
        if heading is None:
            # Drop the source's own H1 from the preamble. It is not a `## `
            # heading, so the splitter leaves it in the preamble body, and
            # emitting it after our own title produced TWO H1s -- which shipped
            # in sport-products v0.1.32 before anything looked at the output.
            # Everything else in the preamble (the "Scaffolded from" line) is a
            # fact and is kept.
            body = _H1_RE.sub("", body, count=1).strip("\n")
            if body.strip():
                out.extend([body, ""])
            continue
        kind, key = classify(heading)
        out.extend(["## " + heading, ""])
        if kind == "rewritten":
            out.append(REWRITTEN[key])
        elif kind == "prelude":
            out.append(PRELUDE[key].rstrip("\n"))
            out.extend(["", body])
        else:
            out.append(body)
        out.append("")
    return "\n".join(out).rstrip("\n") + "\n", facts, source


def guard(page, facts, source):
    """Fail closed. Nothing is written if this finds anything."""
    protected = {lit: why for lit, why in PROTECTED_STATIC.items() if lit in source}
    protected[facts["project"]] = "the project name"
    if "scaffold" in facts:
        protected[facts["scaffold"]] = "the scaffold template"
    if "hub" in facts:
        protected[facts["hub"]] = "the hub URL"

    problems = []
    for literal, why in protected.items():
        if literal not in page:
            problems.append("protected literal missing (%s): %r" % (why, literal))
    for rx, why in FORBIDDEN:
        match = rx.search(page)
        if match:
            problems.append("forbidden shape (%s): %r" % (why, match.group(0)))
    if problems:
        raise SystemExit(
            "generate-agents-md FAILED — AGENTS.md not written:\n  - "
            + "\n  - ".join(problems))
    return protected


def main():
    ap = argparse.ArgumentParser(description="Derive AGENTS.md from CLAUDE.md.")
    ap.add_argument("--check", action="store_true",
                    help="exit 1 if AGENTS.md is missing or stale")
    args = ap.parse_args()

    page, facts, source = build()
    protected = guard(page, facts, source)

    if args.check:
        if not os.path.exists(TARGET):
            print("AGENTS.md is missing — run: python scripts/generate-agents-md.py")
            return 1
        with io.open(TARGET, encoding="utf-8") as fh:
            if fh.read() != page:
                print("AGENTS.md is STALE against CLAUDE.md — run: "
                      "python scripts/generate-agents-md.py")
                return 1
        print("AGENTS.md is current (%d protected literals checked)" % len(protected))
        return 0

    with io.open(TARGET, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(page)
    print("wrote AGENTS.md (%d bytes) for project %r"
          % (len(page.encode("utf-8")), facts["project"]))
    print("guard: %d protected literals present, %d forbidden shapes absent"
          % (len(protected), len(FORBIDDEN)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
