<!-- GENERATED FILE — DO NOT EDIT BY HAND.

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

# erpnext_thailand — Codex session protocol

Scaffolded from `repo-template`. SOP rev: see `SOP_VERSION`.

## Identity

- **Project:** `erpnext_thailand`
- **GitHub:** `eukrit/erpnext_thailand`
- **GCP project:** `ai-agents-go` (538978391890, asia-southeast1) — **never `ai-agents-eukrit`** (that's the personal-expenses exception project, owned by the `eukrit-expenses` folder; `kids` also reads one secret from it). **Never run `gcloud config set project`** — the active gcloud configuration is ONE file shared by every concurrent session on this machine, so a switch inside one folder silently repoints every other session's CLI, including scheduled and background work. Pin it per process instead: `export CLOUDSDK_CORE_PROJECT=ai-agents-go` for the shell, or `--project ai-agents-go` on a single call. `setup-v5.sh` and `apply-to-existing.sh` do exactly that (v6.9.1) and change nothing globally.
- **Runtime SA:** `claude@ai-agents-go.iam.gserviceaccount.com`
- **Cloud Run service:** `erpnext_thailand` (--no-allow-unauthenticated; gateway invokes)
  - **Unless this project is a public-facing WEBSITE.** A site that must answer anonymously
    on its own domain deploys `--allow-unauthenticated`, and going public is **two acts, never
    one** (Rule 14): the deploy flag AND all three keys at the top level of `hub.config.json` —
    `"public_cloud_run": true`, `"cloud_run_service": "<service>"`,
    `"public_reason": "<why>"`. An undeclared public service is a Rule 14 violation even when
    going public was right.
  - **The site is public; `docs/` is not.** Publishing a website does not publish its
    dashboards, reports, summaries, build-summary, architecture or hub — those stay behind
    `gateway.goco.bz`. Keep them out of the image.
  - The private default above is still correct for every project that is not a website. Do not
    flip it because a scaffold comment somewhere says Rule 14 authorises public: that exact
    inversion shipped in the tensile-technic site-starter and put two services public
    undeclared (Rule 14, finding of 2026-09-12).
- **Hub:** `https://gateway.goco.bz/erpnext_thailand/`
- **Owner / primary contact:** Eukrit Kraikosol | อุกฤษ ไกรโกศล · `eukrit@goco.bz` · `@eukrit`
  — copy this string verbatim into any signature block, contact row or rendered document. The **authority** is `human-resources/data/canonical_names.json`; this line is a copy of it. Do not retype the Thai from memory: the superseded spelling `เอกฤทธิ์ ไกรโกศล` was carried by hand in 21 files of `procurement-automation` and was wrong in every one, reaching real vendor email before anyone checked.

## Session-start checklist (Rule 6)

1. Read `.claude/PROGRESS.md` (session continuity). **That path is correct and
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
   `.claude/PROGRESS.md`.

## Credentials (Rule 12 hardening)

There are NO local credential files in this project. Period.

- No `credentials/` folder, no `.env`, no `*.json` SA keys, no `*_tokens.json`.
- Public, non-secret config: `.env.public` (committed).
- SM secret bindings: `secrets.manifest.json` (committed; names only).
- To populate your shell with secrets for the session:

  ```bash
  eval "$(./scripts/load-secrets-into-env.sh)"
  ```

  Secrets live only in your process memory, never on disk.

- Runtime: Cloud Build uses `availableSecrets` in `cloudbuild.yaml`; Cloud Run uses `--set-secrets` at deploy time.
- GitHub Actions: the shipped workflows need no GCP credentials. A project workflow that does must use WIF — never an SA key in GitHub Secrets.

If you encounter a v1-style `credentials/` folder or `.env` with secret values in this repo, **STOP** — that is a Rule 12 incident. Run `secrets-auditor` and follow Rule 12c rotation.

### Workspace paths (never hardcode a machine)

`src/cred_paths.py` (python scaffolds) and `scripts/push-secrets.sh` resolve the
workspace root — the folder holding every sibling project. Use them; do not spell
a path out.

```python
from cred_paths import sibling_project, cred_file
catalogue = sibling_project("vendors", "some-catalog", "parsed", "items.json")
```

```bash
./scripts/push-secrets.sh --where     # which credentials folder did it resolve?
```

Resolution: `GOCO_WORKSPACE_ROOT` / `WORKSPACE_ROOT` env → walk up for a folder
holding the sibling projects → the parent of this checkout (a project sits
directly under the root, and the walk climbs out of `.claude/worktrees/<name>/`)
→ probe `C:\Claude Code\<HOSTNAME>` and every other root under
`C:\Claude Code\`.

**Never key resolution on ONE marker folder.** Both of these used to look for
`Credentials Claude Code` and fall back to a hardcoded machine folder. That
marker was retired when secrets moved to Secret Manager, so the lookup came up
empty on *every* machine at once and every caller landed on the hardcoded name —
resolving to another machine's path for a file sitting right there under this
one's root. It failed silently, as a missing file, months after the change that
caused it. Multiple markers, plus derivation, plus probing: any one of them can
rot without taking the resolver with it.

### Google credentials (ADC)

The Google credential `google.auth.default()` resolves is **not** a project secret
and does not live in this repo. It is machine state. Diagnose it with:

```bash
./scripts/adc-doctor.sh          # what am I actually authenticated as?
./scripts/adc-doctor.sh --assert # silent; exit code only
```

**Resolution order** — `GOOGLE_APPLICATION_CREDENTIALS` **wins**, then
`<CLOUDSDK_CONFIG|APPDATA|~/.config>/gcloud/application_default_credentials.json`,
then the GCE / Cloud Run metadata server. On Cloud Run and in CI it is always the
metadata server or WIF, and there is no key file anywhere.

**`gcloud auth application-default login` OVERWRITES the ADC file.** It is the
right answer for exactly one case — the installed credential is `authorized_user`
or absent. On a workstation deliberately set up with a service-account credential
it silently downgrades to a user credential whose refresh token dies on the
Workspace "Google Cloud session control" schedule, often overnight. **Check the
type before you run it**; `adc-doctor.sh` prints it and gives a remedy matched to
what you actually have. Never paste that command into a script's error path
without a type check.

**Any credential *check* must request a scope:**

```python
creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/cloud-platform"])
creds.refresh(google.auth.transport.requests.Request())
```

Refreshing an *unscoped* service-account credential raises
`RefreshError: invalid_scope` — on a credential that works for every real call,
because the client libraries (`firestore.Client()`, `storage.Client()`) scope it
themselves. Only an explicit `.refresh()` is affected, and the bug is invisible
under a user ADC, which carries its own scopes. It surfaces the moment a machine
switches to a service-account ADC, and it fails **closed**: a preflight written
without `scopes=` takes down every script that calls it. Put any such preflight
**after** `parse_args()` so `--help` still works with no credentials.

Node: same rule —
`new GoogleAuth({ scopes: ['https://www.googleapis.com/auth/cloud-platform'] })`.
The node profile ships no Google dependency and makes no Google call, so there is
nothing to assert until you add one; do not add `google-auth-library`
speculatively. `adc-doctor.sh` is bash + gcloud and runs unchanged in a node
project.

**Never paste key material, or the contents of a credential file, into any
committed file** — `CLAUDE.md`, `BUILD_LOG.md`, `docs/*.html` and `scripts/` included.
Since v6.18.0 the template's `.gitleaks.toml` exempts no path, and
`scripts/gitleaks-history-scan.sh` reads commits, not just the tree, so a key
that is pasted and then deleted still fails CI until it is rotated and its
fingerprint pinned in `.gitleaksignore`: on a PR, verify.sh §3a scans the PR's
own commits, and `nightly-secrets-scan.yml` scans the full history every night
(since v7.7.0; before, every verify run scanned the full history). A repo upgraded from an older template
may still carry the old path allowlist in its own `.gitleaks.toml`; check before
relying on the scan. `adc-doctor.sh` prints only non-secret identifiers.

### Adding a secret — worked example (Notion)

`secrets.manifest.json` ships `"secrets": []`; declare only what this project uses (names only, never values):

```json
{ "sm_name": "notion-api-key", "env_var": "NOTION_API_KEY", "required": false }
```

`load-secrets-into-env.sh` then exports it into your session. Read it **fail-closed** — env var only, no hardcoded fallback:

```python
TOKEN = os.environ.get("NOTION_API_KEY")
if not TOKEN:
    raise SystemExit("NOTION_API_KEY not set — eval scripts/load-secrets-into-env.sh")
```

`os.environ.get("NOTION_API_KEY", "ntn_…")` is a **Rule 12 finding**: a fallback default works without the env var, so nothing ever forces the credential path.

### Notion CLI (`ntn`)

`ntn` reads `NOTION_API_TOKEN` (not `NOTION_API_KEY`). Load both from the one SM secret without adding it to the manifest:

```bash
eval "$(./scripts/ntn-auth.sh)"
```

Put that line in `~/.bashrc` (or set `$env:NOTION_API_TOKEN`/`$env:NOTION_API_KEY` from the same `gcloud secrets versions access` call in your PowerShell `$PROFILE`) to auto-load each shell. Fetched live, nothing on disk — rotations apply on the next shell.

## Minimal-code discipline (Ponytail)

`.claude/skills/ponytail/SKILL.md` is active in this repo. **Before writing any code**, walk the ladder — *does this need to exist? → stdlib? → native platform feature? → installed dependency? → one line? → only then the minimum that works.* Stop at the first rung that works. The best code is the code you never wrote.

Safety carve-outs are **never** cut by this discipline: trust-boundary validation, data-loss handling, security (including **Rule 12** secret hygiene), and accessibility. "The minimum that works" that skips one of these does not work.

This is the *pre-generation* complement to the post-hoc `/simplify` and `/code-review`. An optional global plugin (`/plugin install ponytail@ponytail`) adds the `/ponytail-gain` scoreboard — not required; the vendored skill is the auditable copy. See `README.md`.

## Security CI (GitLab parity)

Beyond secret detection (gitleaks + trufflehog), this repo ships SAST (`semgrep.yml`), dependency/SCA (`dependabot.yml`), dependency+IaC scan (`trivy-fs.yml`), a Trivy container-image CVE gate (`scan-image` step in `cloudbuild.yaml`), and an audit of the workflows themselves (`workflow-audit.yml`: zizmor + actionlint). CodeQL is intentionally not used (paid Code Security on private repos). The `gocorp1` org additionally runs GitHub **Secret Protection** (push protection + secret scanning, org configuration `goco-secret-protection`); it does not reach `eukrit/*` repos and does not replace gitleaks/trufflehog (design §8). Design: `docs/design/secure-pipeline-and-audit.md`.

- **Enforcement.** semgrep, trivy-fs and the image scan are report-only until `.github/security-enforce.opt-in` exists; then **new** findings fail the check or block the deploy (image: fixable CRITICAL only). `workflow-audit.yml` always blocks. One decision script for all three scans: `scripts/security-gate.py`.
- **Accepting a finding** is a committed, dated decision, never a silenced scanner: semgrep → `.github/security-baseline.json` (`python3 scripts/security-gate.py semgrep --report semgrep.json --write-baseline .github/security-baseline.json --reason "<why>"`, from the `semgrep-report` artifact); trivy → `.trivyignore` with `exp:YYYY-MM-DD` and a reason line; zizmor → an inline `# zizmor: ignore[<audit>]` with the reason. A scanner that fails to run fails closed.
- **Pins.** Every `uses:` is a commit SHA with its tag as a comment (Dependabot keeps them current, after a 7-day `cooldown`). The semgrep image is pinned by digest. Scanner binaries are installed only by `scripts/install-security-tool.sh`, which checks each sha256 against `.github/security-tools.env`; bump a tool there, version and hash together. It downloads through the authenticated GitHub API when `GH_TOKEN` is set, which every workflow install step does with `github.token` (anonymous traffic is what GitHub throttles first), and anonymously otherwise.
- **Checked by** `tests/security-pipeline-test.sh` (run by `verify.sh`). Upgrading a repo never switches enforcement on: `apply-to-existing.sh` does not land the marker. Write the repo's baselines first, then create the marker. To put the stack into a repo not on this template: `scripts/backfill-security-ci.sh`.

## Desktop-native harness (hooks → commands)

Claude Code's Desktop app runs no local `settings.json` hooks, so its lifecycle
automation is exposed as slash commands under `.claude/commands/`. **None of that
applies to a non-Claude session, and none of it needs to.** Every one of those
commands is a thin wrapper over a script in `scripts/`, and the scripts are the
real mechanism: they run identically from any agent, any shell, and CI.

Use the scripts. They are listed in the next section.

## Session commands

The Claude-side slash command is given only so the two documents can be read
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
stray at the repo root is exactly what that sweeps.

## Roles (v5)

Claude Code splits work across sub-agents defined in `.claude/agents/`
(`git-hygiene`, `secrets-auditor`, `release-shipper`, `goal-checker`,
`secrets-loader`, `gateway-onboarder`).

**No equivalent is described here.** Not because other runtimes lack a mechanism,
but because this file documents only what has been verified in this repo, and
that has not been. The work each role does is reachable directly through the
scripts in the table above; do it inline.

## Working tree (Rule 5 — machine-local, single tree per checkout)

- **Workspace root:** `C:\Claude Code\<MACHINE>\` where `<MACHINE>` is the current host — `NCORE100`, `NUC11`, or `NUC9`. Machine-local, outside OneDrive. No git-meta relocation, no active-machine lock. **Resolve it, never type it** — see *Workspace paths* above.
- `.git/` lives in the project root. v3 retired the OneDrive-era machinery (Rule 5c / 5h); v5 keeps that posture.
- `./scripts/worktree-spawn.sh feat/x` for parallel work via `git worktree`.
- **Risky changes are proposals.** Multi-file refactors, migrations, and anything
  `git-hygiene` would class as destructive run in a worktree
  (`./scripts/worktree-spawn.sh feat/x`), not the main tree. Review the worktree's
  diff as a changeset before it lands: **merge = accept; delete the worktree and
  branch = discard.** Nothing touches the main tree until you accept.
- Shell: PowerShell primary; bash via Git Bash (Bash tool). Scripts use `#!/usr/bin/env bash`.
- `gh` CLI is installed and authenticated (account `eukrit`) — prefer it for GitHub ops. Scripts and CI stay gh-optional: they fetch `github-token` from GCP Secret Manager and use the REST API, so they also run where `gh` is absent.

If you see `.claude/reconciliation-in-progress`: someone is doing manual branch surgery. The Stop-hook auto-commit and SessionStart hygiene enter report-only — do not auto-commit, do not push.

## Cost / COGS confidentiality — never share unless asked (MANDATORY)

<!-- managed-section: cost-cogs v2 · owned by repo-template; apply-to-existing.sh replaces this section on upgrade, so change it there, not here -->

Owner's standing instruction, recorded 2026-09-29 in `leka-projects`, `areda-projects`,
`tensile-projects`, `sport-projects` and `water-play`; made template-wide 2026-10-15 after a
Slack audit found the rule broken anyway (below).

**Never share cost or COGS data with anyone unless the owner (Eukrit) explicitly asks for that
specific disclosure.** "Anyone" means clients, consultants, main contractors, suppliers,
subcontractors **and colleagues**. It covers every channel: email, **Slack channels and threads**,
LINE, gateway pages, PDFs, spreadsheets, shared drives and drafts of a verbal summary.

**What counts as cost / COGS data:**

- direct cost, COGS, cost basis, and any cost build-up or breakdown;
- supplier, vendor, factory, landed, EXW/FOB/CIF and subcontractor prices, and the quotations and
  price lists that carry them;
- unit cost rates, the internal price book and rate cards built on cost, and freight, duty and FX
  assumptions;
- GM / margin %, GP, mark-up, safety buffer %, a Prelim **rate** (the Prelim value may be shown),
  and any pricing formula that reveals them (`cost ÷ 0.70`, `landed / 0.75`, "priced to 30% GM");
- an internal P&L, a margin-risk analysis ("if Form E is refused, GM falls to 18.5%"), and
  per-line cost columns next to sell prices.

Selling prices, line totals and the grand total a client is quoted are **not** cost data.

**How to apply:**

1. **Before any send, post, publish, share or PDF, check the output against the list above.** If
   any of it is present and the owner did not ask for it in this conversation, strip it before
   release, or ask.
2. **A label is not a control.** "(internal)", "do not forward", ":lock: GO-internal only", or a
   channel description saying "Internal — cost & margin" does **not** make a post safe. Every
   member of a Slack channel can read, screenshot and forward it, and project and customer
   channels hold sales and site staff. If the content needs a "do not forward" warning, it must
   not be posted there at all.
3. **Status posts describe what the client received, not how we priced it.** A "proposal sent" /
   "tender submitted" post may carry the quoted totals, options, validity and programme. It
   carries no cost column, no GM, no P&L, no pricing basis and no margin risk.
4. **Where cost data may go when the owner wants it:** a DM to the owner, or an `admin`-visibility
   gateway page linked from a post that itself contains no cost figures. Never grant such a page to
   a named person or tier unless the owner asks.
5. **A request is scoped.** Asking to share a *proposal* is not asking to share its *costing*.
   Permission given once does not carry over to the next document, the next recipient, the next
   channel or the next project.
6. RFQs to suppliers never carry another supplier's price or our target cost.
7. **If you find cost data already posted** where it should not be, tell the owner with the link.
   Do not delete or edit someone's message yourself; the owner decides.
8. **Pages have a CI backstop; it does not replace rule 1.** Where the repo has a
   `gateway-pages.json`, `scripts/check-cost-terms.py` (run by `deliverable-guards.yml` on every
   PR) fails a PR that adds cost terms to a page anyone but the owner can open. Pages that already
   carried them when the repo adopted the guard are listed in `.claude/cost-guard-baseline.json`.
   That list is a record of debt to show the owner, not an allowlist: add a page to it only when
   the owner approved that disclosure, and name the approval in the commit message. The guard
   knows words, not meaning, so a cost figure it has no word for still gets through.

**Why this section exists.** Recording the rule in five repos on 2026-09-29 did not stop it being
broken. A Slack audit on 2026-10-15 found AI Agents posts carrying cost or margin in shared
channels, some written *after* the rule existed: a full tender P&L with per-item cost and GM in a
14-member project channel (2 Oct, under the heading "Internal P&L (do not forward)"), proposal
repricing posts spelling out `cost ÷ 0.70 (30% GM)`, a climbing-wall rate card announcing "40%
gross margin on supply" in a sales channel, and a shade proposal "priced to a 30% gross margin"
addressed to a salesperson. Every one was labelled internal. That is why rule 2 exists.

## Generated HTML — publish to the gateway, link it in chat (MANDATORY)

<!-- managed-section: publish-html v2 · owned by repo-template; apply-to-existing.sh replaces this section on upgrade, so change it there, not here -->

Recorded 2026-10-19 on the owner's instruction.

**Every time you render or change an HTML page under `docs/`, publish it to the gateway and give the
user the clickable link in your chat reply.** A page that exists only in the working tree, or that
is mentioned only by file path, has not been delivered.

1. **Publish by the path this repo actually has.** There are three. This repo's own sections must
   name the one it uses, and nothing else:
   - **Sync (default).** Run `<workspace root>/go-access-gateway/scripts/sync-pages-to-gcs.sh` from
     this checkout after the page is regenerated and `./scripts/verify.sh` passes. A branch is fine:
     the sync is additive, so see *Document deliverables* below for the branch workflow.
   - **Surgical.** The gateway project has `pages_publish_mode: "surgical"` and the bucket's objects
     carry temporary holds. Publish one page at a time with `./scripts/publish-gateway-page.sh <path>`.
     Never `rsync` such a bucket: each session holds only its own branch's `docs/`, so a sync that
     deletes unmatched objects removes everyone else's pages.
   - **On merge.** The repo has a `.github/workflows/publish-pages.yml` **whose last run on `main`
     is green**. Merging to `main` publishes the pages the merge changed. A session without gcloud
     credentials, which includes every cloud session, has only this path. Its link goes live at the
     merge, so say that in the reply.

   Check that the path works, not just that a file exists. A red publish run publishes nothing.
   leka-projects' `publish-pages.yml` failed all 46 runs from 2026-09-25 to 10-22 because its two
   Workload Identity repo variables were never set, so for four weeks no merge published a page.
   The repo's own sections must say which path it uses and whether it is live. Fix them in the PR
   where you notice they are wrong. If no path is open to you, rule 4 applies.
2. **Link.** Reply with `https://gateway.goco.bz/<project>/<path>` as a markdown hyperlink. Never give a
   local path, a raw `storage.googleapis.com` / `*.run.app` URL, or a GitHub URL (Rule 14a).
3. **Visibility does not change by default.** A new page is `admin` (owner only). Make it public
   (`go-access-gateway/scripts/publish_page.sh <project> <path>`, which mints a `/pub/<token>/…`
   link) **only on an explicit instruction**, and only for a client-safe page. Costing and internal
   pages never get a `/pub` link (see *Cost / COGS confidentiality*). Record any `/pub` link you mint next
   to the page's data, for example in the project's brief or a `share.json`.
4. **If you cannot publish, say so.** For example: no gateway checkout, no credentials, or the sync
   failed. Put that in the reply instead of a link, so nobody takes the page for live.
5. **Keep heavy binaries out of git.** `scripts/check-large-files.sh` (in `deliverable-guards.yml`)
   fails a PR that adds a file over 10 MB, or grows one that is already over it. Embedded base64
   images, `.glb` / `.mp4` / `.dxf` and CAD caches are the usual causes. Link media from the pages
   bucket and gitignore caches. Every cloud session clones the repo, and history never shrinks:
   leka-projects reached 1.6 GB this way.

## Outbound documents — never attach HTML (MANDATORY)

**Never send a `.html` file as an email attachment.** Export to **PDF** and attach that.

Why: mail clients strip, quarantine or refuse to preview HTML attachments, rendering is
unpredictable across Outlook/Gmail/mobile, and a recipient behind a corporate mail gateway may
never receive it at all. Anything going to a customer, supplier or counterparty has to arrive
intact the first time.

An external recipient must not be sent a **gateway link** in place of the document either. By
default `https://gateway.goco.bz/...` requires a `goco.bz` sign-in, so for anyone outside the
workspace it is a login wall, not a document. A page *can* be opened to named outsiders by email
passcode: set it to `visibility: shared` with their addresses in `shared_with`, and grant its image
folder with `go-access-gateway/scripts/set_pub_assets.py` — a passcode opens **one page**, not what
it embeds, so without the grant the photographs arrive broken. Send that link **alongside** the
PDF, never instead of it.

**The path for any document that leaves the company:**

1. Write the document as Markdown in `docs/documents/`.
2. Render to HTML with an `@media print` block — a light palette (generated pages here use a
   dark screen theme, which prints as a black page) and explicit break control. **Copy the KIT
   blocks from `docs/documents/reference-document-kit.html`** rather than writing them fresh: its
   card rule was measured on real reports (a card that fits on a page stays whole; one holding a
   table or gallery splits and stacks its photo — letting every card split left empty card frames
   at the foot of up to 16 pages of one report), and it adds click-to-zoom photographs.
3. `./scripts/export-doc-pdf.sh docs/documents/<page>.html`
4. **Look at the page breaks before sending.** Never attach a PDF you have not checked. With
   PyMuPDF installed the exporter now does the reading for you: it prints the last line of every
   page, flags **blank pages** (tested as *no text and no image* — counting dark pixels flags any
   light page holding a short table or footer), and **exits non-zero if Chrome could not open the
   page**, which previously produced a PDF of Chrome's error screen reported as OK. Then look at
   the last card on each page for an **empty card frame** — a coloured box running to the page
   foot with nothing in it. Without PyMuPDF, run by hand:

   ```bash
   python -c "import fitz; d=fitz.open('docs/documents/<page>.pdf'); [print(i+1, repr(p.get_text().strip().split(chr(10))[-1][:70])) for i,p in enumerate(d)]"
   ```

   A page ending in a colon means a lead-in ("Requested:", "Proposed:") has been stranded from
   the text it introduces. A page ending mid-sentence means a quote or table was split. The
   fixes are `p:has(+ blockquote){break-after:avoid}`, `blockquote,table{break-inside:avoid}`,
   `thead{display:table-header-group}` and `tr{break-inside:avoid}` — and putting every block
   of quoted wording in a `<blockquote>` rather than an inline paragraph. All of these are in the
   reference kit already.
5. Attach the PDF. Internal recipients — and outsiders the page has been shared with by
   passcode — can also be given the gateway link.

## Outbound email that needs an answer — arm a reply watch (MANDATORY)

Recorded 2026-10-08 (SOP Rule 15). Any email sent through the Gmail Router that is **waiting on
a reply** (an RFQ, a query to a consultant, a document awaiting sign-off) arms a reply watch **in
the same `/send_email` call**:

```json
"expectReply": {"notifySlackChannel": "C0XXXXXXX", "byDays": 7, "label": "Vortex WMS RFQ"}
```

Optional: `"by": "YYYY-MM-DD"` instead of `byDays`, and `"expectFrom": ["@domain", "a@b.com"]`
(default: any address at an external recipient's domain). Check `replyWatch.armed` in the
response, and write `gmailThreadId` + the watch into the send record in `correspondence/`.

The router posts **"Reply received"** to that channel when an expected sender writes on the
thread, and **one "No reply yet"** nudge once the deadline passes. Messages from goco.bz on the
thread do not close the watch. The Slack post does **not** quote the reply unless you pass
`"includeSnippet": true`. Leave it off whenever the answer may carry prices: the channel is read by
colleagues, and supplier pricing is cost data. For mail already sent:

```bash
python "<workspace>/data-communications/scripts/arm_reply_watch.py" --thread <gmailThreadId> --to <addr> --channel <C…> --by-days 7 --label "<title>"
```

`--list` shows open watches; `--cancel <thread>` closes one. Do not poll the mailbox or schedule
a session wake-up instead — the watch is the record. **A Gmail message ID is not a thread ID:**
passing one as `threadId` makes the send 404 (water-play, 2026-10-07).

Enforced by `data-communications/src/reply_watch.py` (Firestore `reply_watches`), live from
data-communications v0.44.0.

## Internal comms — Slack, not email (MANDATORY)

<!-- managed-section: internal-comms v1 · owned by repo-template; apply-to-existing.sh replaces this section on upgrade, so change it there, not here -->

Workspace Rule 27 (`go-access-gateway/sop/rules.md`). Owner's standing instruction, recorded
2026-10-23.

**Internal comms go on Slack, not email.** Messages to GO Corporation staff (e.g. Niwat, Phat,
the shipping@goco.bz team) are posted to the relevant Slack channel, tagging the people involved
(for example `#vendor-durasein` for Durasein supplier/freight matters). Use email only for
external parties: suppliers, forwarders, customers. Internal staff may be cc'd on those external
emails where useful, but internal summaries, instructions and reminders go to Slack.

The cost rule above still applies to every Slack post: a channel is read by everyone in it.

## Runtime guardrails — coalesce, ship inert, test in CI (MANDATORY)

<!-- managed-section: runtime-guardrails v2 · owned by repo-template; apply-to-existing.sh replaces this section on upgrade, so change it there, not here -->

Workspace Rule 26 (`go-access-gateway/sop/rules.md`). Three lessons from one incident chain,
2026-10-15 → 18, each of which failed **silently**, and a fourth from leka-projects (2026-10-22).

1. **An event-triggered job that does global work must coalesce.** If a handler runs per event
   (Pub/Sub push, webhook, one email) but recomputes something global (a full enrichment, a
   dashboard, a sweep), N events must not mean N full runs. Run one at a time; an event that
   arrives mid-run records itself and returns, and the running pass goes once more. On a
   request-billed Cloud Run service keep that extra pass **inside the request**. Copy
   `accounting-automation/sync/coalesce.py` (`Coalescer`, with tests) rather than writing a new
   one. *Why:* 19 overlapping 2–3-minute runs on one instance made Cloud Run answer 429 to 35
   requests, 17 of them Slack events.
2. **New behaviour ships inert behind a default-off flag, and degrades to the old path when its
   dependency is missing.** Flag on but secret or URL absent → old path, with a warning. Rollback
   is the flag. If `cloudbuild.yaml` deploys with `--set-env-vars` (which replaces the whole set),
   the flag and any `--set-secrets` mount go **in `cloudbuild.yaml` as a substitution**, never in
   a manual `gcloud run services update`, which the next deploy silently reverts.
   - **Unpin traffic in the same session as any tagged / no-traffic test revision.** A service
     pinned to a named revision keeps it: every later deploy reports SUCCESS and serves 0%. Check
     `gcloud run services describe <svc> --region=asia-southeast1 --format='value(status.traffic)'`
     shows `latestRevision: True`, or run `gcloud run services update-traffic <svc> --to-latest`.
3. **CI runs this repo's own tests.** `scripts/verify.sh` §9b runs `scripts/verify-project.sh`
   (project-owned; contract: exit 0 pass, 2 "cannot run here", anything else fail). If you add
   tests under `tests/`, add or extend that hook in the same PR. `verify.sh` **warns** when it
   finds test files of yours and no hook, because then CI runs none of them while PRs show green.
4. **A merge that does not change the service does not redeploy it.** The Cloud Build trigger
   deploys on every push to `main`. In a repo whose merges are mostly documents, that means a new
   revision several times a day for nothing. Each one is another chance to pick up an unrelated
   env or traffic change. Give the trigger `--ignored-files` for the paths the image never reads:
   ```bash
   gcloud builds triggers list --region=asia-southeast1 --format='value(name,ignoredFiles)'
   gcloud builds triggers update github <trigger> --region=asia-southeast1 \
     --ignored-files='docs/**,BUILD_LOG.d/**,BUILD_LOG.md,CHANGELOG.md,**/*.md,data/**,projects/**,tests/**,.claude/**'
   ```
   Use ignored, not included: a build is skipped only when *every* changed file is ignored, so a
   path you forgot still deploys. Paths the Dockerfile `COPY`s never go in the list.
   `check-ci-status.sh` already treats "no build for this commit" as normal.

## Mandatory after every code change

0. **A `fix:` change follows workspace Rule 68** (root cause, class sweep, red/green evidence;
   `/rca` walks through it). Fill the PR template's **Fix** section. CI's
   `deliverable-guards` / `fix-evidence` job (`scripts/check-fix-evidence.sh`) runs every
   changed test against the base branch, where it must fail, and against the PR, where it must
   pass. It is report-only until `.github/fix-evidence-enforce.opt-in` exists.
1. Append a dated semver entry to `BUILD_LOG.md` (Rule 2). **Take the version from
   `./scripts/changelog-version.sh --next`, not from reading the top of the file.**
   The version becomes real only at merge time, so a number that is free in your
   working tree can already be claimed by an open PR you cannot see. `--next`
   scans the default branch's released history *and* every entry each other pushed
   branch adds to it. If you collided anyway, `--fix` renumbers the entry and
   regenerates the build summary in one step.
2. Regenerate hub + build-summary + (if structure changed) architecture:
   ```bash
   ./scripts/generate-build-summary.sh
   ./scripts/generate-architecture-page.sh
   ./scripts/generate-hub-page.sh
   ```
3. Run `./scripts/verify.sh` — gitleaks + trufflehog-history + hub freshness +
   changelog-version collision. The version gate needs `origin`; it downgrades to
   advisory when the network is down and honors `SKIP_VERSION_CHECK=1`.
   **This project's own tests go in `scripts/verify-project.sh`** (project-owned: the
   template never ships one, so an upgrade never overwrites it). `verify.sh` §9b runs
   it locally and in CI with `--ci-mode`; exit 2 = "cannot run here": a FAIL in GitHub
   Actions (the PR lane), a WARN anywhere else — including the Cloud Build deploy step,
   whose builder image has no venv, pip or node (`VERIFY_PROJECT_REQUIRED=1|0`
   overrides). Exit 2, not 127, when the toolchain is missing. Without the hook, CI
   runs none of this repo's tests.
4. Run `/ship` to cut the release (bump + BUILD_LOG + regen + verify + commit + CI-gate + admin-merge, honoring `.claude/autocommit.opt-in`). **Steps 1–4 happen once per logical deliverable, not once per turn.** Steps 2–3 are cheap and can run on every revision. Steps 1 and 4 are the release, and a document that is still being revised is not released yet. See *Document deliverables* below. On the CLI a `Stop` hook can auto-run this. **Do not rely on "Desktop runs no hooks" — it is false on at least one machine.** Measured on NCORE100, 2026-09-25, inside a Desktop `.claude/worktrees/` session: the user-scope `SessionStart` hooks ran (session-bootstrap emitted its project-context block) and the user-scope `Stop` hook fired, producing commit `f67b038 chore: auto-commit (1 file(s): AGENTS.md...)` — message format matching line 252 of `auto-commit-and-merge.sh` — which swept an untracked, unreviewed file from the repo root into a feature branch. `/ship` remains the right way to trigger a release deliberately; what is wrong is assuming nothing else can fire. Check `~/.claude/settings.json` for a `Stop` hook before assuming, and drop `.claude/autocommit.opt-out` in any repo where auto-commit must never run.

   > **This template's `auto-commit-and-merge.sh` IS opt-in gated — and the injected SOP says the opposite.** Rule 5's own correction states that the script *"never reads `autocommit.opt-in`"* and that *"its only gate is `if [ -f \".claude/autocommit.opt-out\" ]`"*, concluding it is **opt-OUT** and therefore live and unguarded wherever it is invoked. That was measured on **NUC11**, against whatever copy that machine holds. It is **not true of the copy in this template**, which checks `optin_markers=( .claude/autocommit.opt-in* )` first and exits when the marker is absent, *then* honours the opt-out marker. Verified 2026-09-20.
   >
   > **Measured on NCORE100 the same day** (a machine Rule 5 lists as *unmeasured*, so neither its presence nor its absence claims applied there): a **user-scope `Stop` hook does exist** in `~/.claude/settings.json`, running the `Credentials Claude Code/Instructions/` copy — which is **also opt-in gated**, and which **differs byte-wise from this template's copy**. `accounting-automation` carries the marker and duly auto-commits; a repo without the marker does not.
   >
   > **What to take from this — it is Rule 21, not a footnote.** There is no single `auto-commit-and-merge.sh`: there are ~90 deployed copies across ~17 versions, and *"the script is opt-out"* is a statement about one copy on one machine. **Read the gate in the copy that will actually run** (`~/.claude/settings.json` → the hook's path), not the one in the repo you happen to be sitting in, and not the description in the rules. Scaffolding from this template gives a project the **opt-in** behaviour, so a new repo does not auto-commit until someone creates `.claude/autocommit.opt-in` — which is machine-local and gitignored, and must stay that way.

### Document deliverables: iterate and publish from the branch, ship once

A quotation, proposal or report under `docs/` that the user revises turn by turn is **one
deliverable**. Publishing it does not require a merge. `go-access-gateway/scripts/sync-pages-to-gcs.sh`
syncs the local `docs/` tree to `gs://<project>-pages` and never looks at git. By default it is
**additive-only**, so syncing from a branch cannot delete anything already published.

1. **Use one branch for the whole deliverable.** For each revision: edit, regenerate (step 2),
   run `./scripts/verify.sh` locally (that is the per-revision gate), commit, then run
   `<workspace root>/go-access-gateway/scripts/sync-pages-to-gcs.sh` from this checkout (it reads
   `./docs`; in a `.claude/worktrees/` session the gateway repo is *not* at `../`). The gateway
   link updates within seconds, with no PR and no CI wait.
2. **A draft PR is optional.** If you open one, open it early and keep pushing to it, so CI runs
   in the background without blocking anyone.
3. **Merge once**, when the user accepts the document. Use `/ship`, so you get **one** BUILD_LOG
   entry for the deliverable. That entry can list the revisions. Then sync once more from merged
   `main`. That final sync is what Rule 14's "sync the MERGED commit" asks for. The rule guards
   against publishing a tree that is *behind* main. A branch cut from current main is ahead of
   it, not behind.
4. **Never keep committing on a branch after it has been squash-merged.** In a
   `.claude/worktrees/` session, `auto-commit-and-merge.sh` deletes the *remote* branch, but the
   local branch stays checked out with its pre-squash commits. The next push recreates the branch
   from those commits, and the PR opens CONFLICTING against its own squashed copy. If you must
   merge mid-stream, start a fresh branch from `origin/main`:
   `git fetch origin && git switch -c <new> origin/main`.
5. **If an instruction is ambiguous and the readings differ in price or outcome, ask once, and
   show the readings side by side** (for example, a bill table per reading). Do not ship each
   interpretation in turn. Each one costs a release, and the user ends up picking from PRs
   instead of from numbers.

Measured in `sport-projects` (2026-09-26 → 10-05): one quotation went through 11 revisions and
produced PRs #30–#40. Nine of them opened CONFLICTING for the reason in point 4, and each needed
a reset, a cherry-pick, a force-push and a second CI wait. Four of the PRs were readings of a
single ambiguous pricing instruction.

**Limits of this pattern:**
- **Pages only.** Code and anything a Cloud Run service serves still ships through a PR. A
  Cloud Build trigger deploys only from `main`.
- **What you sync is live.** A gateway page published from a branch you later abandon stays
  published. Removing it takes `sync-pages-to-gcs.sh --prune` from up-to-date `main`.
- **The bucket's `hub.html` is the branch's copy until the final sync.** It will not list a page
  that another session merged in the meantime. The final sync from `main` corrects it.
- **Run the generators before every sync.** In repos that gitignore `docs/build-summary.html` /
  `docs/architecture.html` (not v6 scaffolds, which commit them), a checkout that has not
  regenerated them syncs without them. Because the sync is additive, the bucket keeps the last
  copies it had, which may be stale.
- **Opted-in repos with a `Stop` hook:** with `.claude/autocommit.opt-in` present, the hook can
  merge at the end of every turn, which brings back the PR-per-turn loop. To pause it for the
  iteration, create `.claude/autocommit.opt-out` (every copy of the script honours it). Delete it
  before the final `/ship`, because `/ship` runs the same script.

## Branch strategy

- `main` — protected; production auto-deploys via Cloud Build trigger.
- `claude/<slug>-<id>` — Claude Code Cloud sessions; CI gate then auto-merge if opted in.
- `feat/<name>` — human feature branches; PR + CODEOWNERS review.
- `auto/<YYYY-MM-DD>-<HOST>-<sha>` — created automatically by Rule 5i firewall when >5 files staged direct to default.
- `recovery/<date>-<host>` — created by `git-hygiene` when destructive ops would otherwise lose work.

## Commit convention

Conventional Commits: `feat:`, `fix:`, `docs:`, `chore:`, `test:`, `refactor:`,
`perf:`, `ci:`, `build:`.

Co-author every agent-written commit with the agent and model that wrote it, so
the history says which one did it. The Claude side ships:

```
Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
```

Use the equivalent trailer for whichever model authored the commit. Do not copy
the line above onto a commit a different model wrote — a co-author trailer is a
statement of fact about authorship.

## Connectors (Desktop) — reach for the API first, even interactively

> **Note for a non-Claude session.** The paragraph below describes where *Claude
> Desktop* keeps its connector configuration. The mechanism is harness-specific;
> **the rule is the project's and applies to you unchanged** — API-first, and for
> anything that sends, writes or publishes, commit the script. Read the four
> reasons; they cost real sessions.

MCP connectors on Desktop are configured in the **claude.ai connector settings**, not a local `.mcp.json` (Desktop does not read a project `.mcp.json`). Do not ship a `.mcp.json` expecting Desktop to load it.

**Rule 7 is API-first, MCP-second, and that ordering applies to interactive sessions too — not only to Cloud Run, CI and schedulers.** When a task can be done either way, write the API call: token from Secret Manager, REST or the vendor SDK, in a script that lives in `src/`.

Four reasons, each of which has cost a real session:

1. **The connector may simply not be there.** A connector needs an OAuth flow, and a session that cannot run one — non-interactive, resumed, backgrounded, or just not yet authorised — has no Slack, no Gmail, no Notion. A script with an SM token works in all of them.
2. **A connector leaves nothing behind.** An MCP send is an action with no artefact: no file, no commit, no record that a client-facing document was circulated. A script writes its own log into the repo, which is the same reason a Firestore access grant has to be recorded by hand.
3. **It only works once.** A connector call cannot be re-run next quarter, scheduled, or handed to CI. A script is the thing you already have when someone asks for it again.
4. **It is reviewable.** The message text, the recipients and the redaction rules sit in a file that a person can read in a diff before it is sent, instead of being composed in the moment.

Use a connector for what it is genuinely better at: **exploring**. Reading a thread to find out what was said, browsing a Drive folder, checking whether a channel exists. The moment the task turns into *sending, writing or publishing*, move to the API and commit the script.

The pattern to copy — from `sport-projects/src/post_to_slack.py`, which posts a proposal to a sales channel:

- token from Secret Manager, never a file and never the repo;
- `--dry-run` that prints exactly what would be sent;
- a fingerprint of channel + body + attachments, so a re-run reports the existing post instead of duplicating it;
- every send appended to a `comms-log.json` in the repo with the timestamp and permalink;
- **a fallback path when a client library breaks.** That script hit `AttributeError: 'ProtoType' object has no attribute 'DESCRIPTOR'` from a proto-plus/protobuf skew in `google-cloud-secret-manager`, before any request left the machine. The REST endpoint is the same API under the same ADC and was unaffected. A library version is not a reason to abandon the API path.

## Slack: the gateway owns the door, this repo owns the work

**Never set a per-project Slack request URL** (Rule 16). Slack's URLs belong to
`eukrit/slack-gateway`, which verifies the signature once, normalises Slack's
double delivery, decides what a message *means*, remembers the thread, and calls
whoever owns the work. A project that wants to be reachable from Slack registers
a **skill**; it does not receive Slack traffic directly.

A skill is a registry entry in `slack-gateway` pointing at an endpoint here:

```json
{ "skill": "maintenance.log_job",
  "description": "Record a defect, repair or maintenance job against a site",
  "examples_th": ["ประสานงานส่งทีมมาจัดการเรื่องสนิม"],
  "examples_en": ["record this as pending maintenance work"],
  "endpoint": "https://<your-service>-…run.app/slack/skill",
  "audience": "https://<your-service>-…run.app",
  "owner_repo": "eukrit/<your-project>" }
```

Your side is one authenticated route. The gateway calls it with a Google ID
token (grant `roles/run.invoker` to `claude@ai-agents-go`), having already
verified Slack's signature — **so your endpoint must not be public, and must not
re-derive intent.** Return what the user should see; the gateway posts it.

Three things this arrangement exists to prevent, all of which happened:

1. **Every service deciding a mention is theirs.** Before the gateway, each one
   defended itself with a keyword list, a channel-id constant or a staff
   allowlist, and the first gate that matched won. A maintenance request with a
   photograph of rust was read as a purchase order, spent 97 seconds on it, and
   failed, recording nothing.
2. **Deriving a project from a channel NAME.** A regex over `#so24-013-...`
   yields the wrong slug for most projects and fails outright on older prefixes.
   Bind by channel **id**, from stored data.
3. **`if secret and not verify(...)`.** Two services in this workspace verify
   Slack that way, so an unset signing secret does not fail — it disables
   verification entirely. **Fail closed:** no secret, no request.

`USES_SLACK_ROUTER=1` in `hub.config.json` is documentation, not enforcement —
nothing consumes it. Read `slack-gateway/docs/design/slack-dependency-map.md`
before changing any Slack setting; it records what actually runs, measured,
which is not what the older design documents describe.

**Sending and reading go through the gateway too** (owner decision 2026-11-21):
`/notify`, `/notify/file`, `/notify/update`, `/slack/read`, `/slack/write`. No code
here imports a Slack SDK, calls `slack.com/api`, posts to a webhook or holds the
bot token. `scripts/check-no-direct-slack.sh` (run by `verify.sh`) reports any
that does, with file:line; it fails once `.github/slack-guard-enforce.opt-in` is
committed (new scaffolds ship it; an upgrade never lands it). A real exception
goes in `.github/slack-direct-allowlist.txt` as `<path>  # <reason> exp:YYYY-MM-DD`.
Clients to copy: `eukrit/slack-gateway` `clients/README.md`.

**Gmail goes through the data-communications Gmail Router** (Rule 15, owner
decision 2026-12-14): send with `/send_email`, adding `expectReply` when a reply is
awaited, using the vendored client in `eukrit/data-communications`
`clients/README.md`. No code here loads `gmail-service-account`, calls
`messages().send(` or uses `smtplib`, and no repo keeps a `send_gmail_dwd.py`.
`scripts/check-no-direct-gmail.sh` (run by `verify.sh`) reports any that does, with
file:line. It is report-only until a repo commits
`.github/gmail-guard-enforce.opt-in` (neither scaffolds nor upgrades ship it). The
Rule 44 personal-mailbox reader (`personal-gmail-token`) is allowed. A real
exception goes in `.github/gmail-direct-allowlist.txt` as
`<path>  # <reason> exp:YYYY-MM-DD`.

## Referenced standards

See `Credentials Claude Code/Instructions/Claude Process Standards.md` Rules 0–17 (rev6). v5 intentionally does **not** implement Rule 5c (git-meta relocation) or Rule 5h (active-machine lock) — both were OneDrive-era; this project's working tree is machine-local.

---

## Session Bootstrap (v6)

**READ THIS ONE CAREFULLY: it is the section where a non-Claude session differs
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
  Treat any fleet relationship you have not read out of a file as unknown.
