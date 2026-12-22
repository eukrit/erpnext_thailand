# Secure dev pipeline + recurring repo/site audit — design

Status: **proposal** (2026-10-28). Nothing here is built yet unless a row names the file that
enforces it.

**Phase 1 built 2026-10-31** in `eukrit/repo-template` v7.0.0 (the owner renamed the template
on 2026-10-31: versionless `repo-template`, not `claude-template-v7`; `claude-template-v6` stays
un-archived for now). Enforcing files: `scripts/security-gate.py` (new-findings gate, baseline,
fail-closed), `scripts/install-security-tool.sh` + `.github/security-tools.env` (sha256-pinned
scanners), `.github/workflows/workflow-audit.yml` (zizmor + actionlint),
`.github/security-baseline.json` and `.trivyignore` (baselines). All pinned by
`tests/security-pipeline-test.sh`, run by `verify.sh`. See `BUILD_LOG.md` v7.0.0. Per Rule 5a/16's lesson, every control below names its enforcing file; a control
without one is marked *to build*.

**Owner decisions, 2026-10-28:**
1. The recurring audit lives in **its own repo**, `gocorp1/security-audit` (first PR:
   gocorp1/security-audit#6), not in `go-access-gateway`. It covers repos, sites **and every
   published gateway page** (§4c).
2. The per-repo pipeline hardening (§3, Phase 1) ships as **`claude-template-v7`**, not as a v6
   point release. Repos get it by upgrading to v7.

Phase 0 results are in §5; the Semgrep triage is in §7.

---

## 1. What the history says (measured 2026-10-28, NUC9)

| # | Finding | Evidence | Consequence |
|---|---|---|---|
| H1 | **SAST/SCA/image scans have never blocked anything.** Only **2 of 77** repos on NUC9 carry `.github/security-enforce.opt-in`. | `ls */.github/security-enforce.opt-in` | Semgrep/Trivy are dashboards nobody reads. |
| H2 | **The template itself has 15 untriaged Semgrep findings**, and they can't be triaged from CI: `semgrep.yml` writes `semgrep.json` but never uploads it. | semgrep run on 2026-10-27: `Ran 552 rules on 128 files: 15 findings` | Flipping enforcement today turns every repo red at once — which is why nobody flips it. |
| H3 | **Dependabot alerts are disabled** on `eukrit/claude-template-v6` (API 403 "alerts are disabled"). Version-update PRs run; advisory alerts don't. | `gh api repos/.../dependabot/alerts` | A CVE in a pinned dep is only seen if Trivy happens to report it, in report-only mode. |
| H4 | **Two weekly audits have silently failed since ~2026-08-20.** `ClaudeWorkspaceDriftReport` and `ClaudeWorkspaceStaleAudit` exit `0x80070002` (file not found): the task's Execute is `C:\Claude` and the rest of the path became an argument — an **unquoted space**. Last drift report on disk: `drift-2026-08-20`. | `Get-ScheduledTaskInfo`, `~/.claude/reports/` | Fifth instance of "a control that claims to run and doesn't." Task Scheduler on a starved workstation is not a reliable audit host. |
| H5 | **The bucket audit works and is being ignored.** 2026-10-26 report: **3 violations** (`leka-`, `solid-surface-`, `tensile-marketing-email-assets` are `allUsers` readable, undeclared), 3 warnings. Same buckets recur across weeks. | `bucket-publicity-2026-10-26-NUC9.md` | Reports land in a local folder nobody opens. Audit output must go where people look. |
| H6 | **The Cloud Run publicity audit has never been scheduled** (Rule 14 says so explicitly) — 36/111 services anonymous at last hand-run (2026-09-12). | no `cloud-run-publicity-*` report exists | No recurring view of what the internet can reach. |
| H7 | **No site-level testing at all.** No DAST, header, TLS, or exposed-file checks against `gateway.goco.bz` or the public brand sites. trakcourt (parked domain read as live) and trakswing (believed private, served 200) were both found by accident. | — | The public surface is the least-measured part of the estate. |
| H8 | **Scanner supply chain is loose.** Trivy/gitleaks/trufflehog binaries are version-pinned but **not checksum-verified**; the Semgrep container is `semgrep/semgrep` (**unpinned → latest**); actions are pinned by tag (`actions/checkout@v7`), not SHA. | `cloudbuild.yaml:40`, `semgrep.yml:29`, `grep uses:` | A scanner runs with repo read + (in Cloud Build) deploy rights. Hijacked tags have happened (`tj-actions/changed-files`, 2025). |
| H9 | Secrets layer is the one that genuinely works: pinned trufflehog (fail-closed rc=3), gitleaks, pre-commit + pre-push hooks (`apply-to-existing.sh`), nightly scan — all green for weeks. | verify/nightly runs | Keep it; don't replace it with an action. |

**Constraint that shapes every tool choice:** the repos are **private** and there is no GitHub
Advanced Security. That rules out CodeQL, `github/codeql-action/upload-sarif` (the Security tab /
code scanning is a GHAS feature on private repos — SARIF upload fails), and
`actions/dependency-review-action`. Results must go to job summaries, artifacts, and our own report.

> **Amended 2026-10-31 (§8):** `gocorp1` now has **GitHub Secret Protection** (not Code
> Security). That adds server-side push protection and secret scanning on gocorp1's private
> repos, and nothing else: CodeQL, SARIF upload and `dependency-review-action` are still ruled
> out, because they are Code Security features. Repos under the personal `eukrit` account are
> not covered by the org configuration at all.

## 2. Tool decisions (the list you sent)

| Tool | Decision | Why |
|---|---|---|
| **Trivy** (`fs`, `image`, `config`, `sbom`) | **Keep — as pinned binary, not `trivy-action@master`** | Already in. One engine covers SCA + Dockerfile/IaC misconfig (tfsec is merged into it) + image + SBOM. Add checksum verify. |
| **Semgrep** | **Keep — container, pinned by digest, diff-aware** | `semgrep/semgrep-action` is deprecated by Semgrep in favour of the container we already use. Add `--baseline-commit` so PRs fail only on *new* findings. |
| **TruffleHog** | **Keep — our script, not `trufflehog@main`** | Our `trufflehog-history-scan.sh` is pinned, fail-closed and tested. The action example uses `@main` (unpinned) and `--only-verified` on PRs. |
| **Gitleaks** | **Keep (CLI)** | Already the pre-commit + working-tree gate. `gitleaks-action` needs a paid licence for org repos. |
| **zizmor** + **actionlint** | **Add** (not on your list) | Free static audit of the workflows themselves: unpinned actions, `pull_request_target` misuse, template injection, over-broad `permissions`. Our workflows are now the highest-value attack surface. |
| **OWASP ZAP** (`zap-baseline`) | **Add — scheduled site audit first, pre-promotion gate later** | Free, passive baseline is safe against production. Fills H7. |
| **Dependabot alerts** | **Turn on** (repo setting, free) | Fixes H3. |
| **Bandit** | Skip | Semgrep's `p/python` + `p/bandit` ruleset covers it with one engine. |
| **Checkov / kube-linter** | Skip | No Terraform, no Kubernetes. Trivy `misconfig` covers Dockerfiles + cloudbuild. Revisit if IaC appears. |
| **OWASP Dependency-Check** | Skip | Duplicates Trivy + Dependabot; slow NVD sync. |
| **CodeQL** | Skip | GHAS-only on private repos (already decided). |
| **Snyk / SonarCloud / FOSSA / GitGuardian / StackHawk** | Skip for now | Paid SaaS that duplicates free engines we run; each also ships our source/findings to a third party. Reconsider only for a specific gap (e.g. FOSSA if licence compliance becomes a contractual need). |

## 3. The dev pipeline (per repo, shipped by the template)

```
 L0 local       pre-commit: gitleaks --staged            [exists: .githooks via apply-to-existing.sh]
                pre-push:   trufflehog on pushed commits  [exists]
                 │
 L1 PR          verify.yml        gitleaks + trufflehog + repo tests        BLOCK   [exists]
 (required      semgrep.yml       NEW findings vs base (--baseline-commit)  BLOCK*  [change]
  checks)       trivy-fs.yml      NEW fixable HIGH/CRIT vuln + misconfig    BLOCK*  [change]
                workflow-audit    zizmor + actionlint on .github/           BLOCK   [to build]
                build-check / deliverable-guards                            BLOCK   [exists]
                 │
 L2 Build       verify → build → push (by digest)
 (Cloud Build)  trivy image   fixable CRITICAL                             BLOCK*  [change]
                trivy sbom    CycloneDX → gs://<project>-sbom/<sha>.json   record  [to build]
                deploy --no-allow-unauthenticated                                  [exists]
                 │
 L3 Scheduled   nightly-secrets-scan (full history weekly)                          [exists]
 (per repo)     semgrep + trivy full scan, schedule                                 [exists]

 * BLOCK on NEW findings only; existing ones live in a committed baseline (see §5).
```

Changes to existing files:

1. **`semgrep.yml`** — pin `semgrep/semgrep@sha256:…`; on `pull_request` run with
   `--baseline-commit "$BASE_SHA"` so only findings the PR introduces are reported and gated;
   upload `semgrep.json` as an artifact (fixes H2's "can't triage"); rulesets
   `p/default p/owasp-top-ten p/secrets` + language packs detected from manifests.
2. **`trivy-fs.yml` / `cloudbuild.yaml scan-image`** — download `trivy_<v>_checksums.txt`
   and `sha256sum -c` before extracting; `--ignore-unfixed` for the gate (an unfixable CVE is a
   risk-acceptance decision, not a PR failure); `.trivyignore` with an expiry comment per entry.
3. **All `uses:`** — pin to full commit SHA with the tag as a comment; Dependabot's
   `github-actions` ecosystem (already configured) keeps the SHAs current.
4. **New `workflow-audit.yml`** — `zizmor --min-severity medium .github/workflows` +
   `actionlint`, pinned binaries. `dependabot-auto-merge.yml`'s `pull_request_target` is
   correctly written today (no head checkout); zizmor keeps it that way.
5. **Enforcement switch**: keep the single `.github/security-enforce.opt-in` marker, but make it
   gate *new* findings only — that's what makes it safe to flip on all 77 repos.

**DAST pre-promotion gate (later, public sites only):** deploy with `--no-traffic --tag=pr-<n>`,
run `zap-baseline` against the tag URL (with an ID-token header for private services), then
`update-traffic --to-latest`. Rule 26 warns that a tagged revision left pinned silently freezes
traffic — so the promote step must be in `cloudbuild.yaml`, never manual. Build this only after
the scheduled site audit (§4b) has shown what ZAP actually finds on our sites.

## 4. Recurring audits (fleet-wide, not per repo)

**Host: a Cloud Run job `security-audit`, in its own repo `gocorp1/security-audit`, triggered by Cloud Scheduler
(Mondays 08:00 ICT)** — not Task Scheduler. H4 shows a workstation scheduler fails silently
(bad quoting, CPU starvation per the NUC9 trufflehog note); Rule 7 says schedulers use APIs + SM
secrets. Runs as `claude@ai-agents-go`; GitHub token from SM `github-token`.

**Output** (fixes H5): one dated report → `gs://go-access-gateway-pages/reports/security/<date>.html`
(admin-only gateway page) + one Slack post to the owner listing **only counts and new items
since last week**, with the gateway link. No secret values, no finding bodies in Slack (Rule 12a).
Each finding gets a stable ID so "new / still open / fixed" is computed, not eyeballed.

### 4a. Repo audit (every repo in `eukrit/*` + `gocorp1/*`)

| Check | How | Enforcing file |
|---|---|---|
| Full-history secrets | `trufflehog-history-scan.sh --full` per repo | exists (canonical) |
| SAST / SCA full scan | semgrep + trivy fs on default branch | `audit/repo_scan.py` *to build* |
| Security CI present & enforcing | workflows exist, opt-in marker present, last run green | *to build* |
| Branch protection matches policy | required checks incl. verify/semgrep/trivy | reuse `apply-branch-protection.sh --check` |
| Dependabot alerts enabled + open alert count | GitHub REST | *to build* |
| Action pinning | every `uses:` is a SHA | zizmor `unpinned-uses` |
| Stale/diverged branches | — | `audit-stale-branches.sh` (fix H4 first) |
| Shared-script drift (Rule 21) | `shared_scripts_reconcile.py` | exists |

### 4b. Site audit (owned public surface only)

Inventory is **derived, not listed**: `audit-cloud-run-publicity.sh` (anonymous-reachable
services) + Cloud Run domain mappings + `gateway.goco.bz`. A hand-kept list of sites goes stale
(Rule 14's carve-out list did).

| Check | How |
|---|---|
| Reachability vs declaration (Rule 14) | `audit-cloud-run-publicity.sh` — exists, **schedule it** (H6) |
| Bucket publicity (Rule 17) | `audit-bucket-publicity.sh` — exists, move here from Task Scheduler |
| What is actually served | fetch `/`; record status, final URL, size, title — a 114-byte registrar lander ≠ a live site (trakcourt lesson) |
| TLS | cert expiry < 21 days, protocol ≥ TLS1.2, domain-mapping `Ready` |
| Security headers | HSTS, CSP, `X-Content-Type-Options`, `frame-ancestors`/XFO, `Referrer-Policy` |
| Exposed files | `/.git/HEAD`, `/.env`, `/*.map`, `/server-status`, `/hub.config.json` must not return 200 |
| Passive DAST | `zap-baseline.py -T 10` (passive only — no attack traffic against production) |
| Gateway auth | admin page anonymous → must 302/401; `/pub/<token>` pages → 200 only for minted tokens |

Only domains we own. Never point ZAP's *active* scan at production or at any third-party host.

### 4c. Published-pages audit (every page behind `gateway.goco.bz`)

Inventory: every object in every `<project>-pages` bucket, joined to the gateway's Firestore
page records.

| Check | Why |
|---|---|
| Effective visibility vs intended (`admin` / `shared` / `public`) | a page made public by accident is invisible from the repo |
| Every `/pub/<token>` link: does it exist, and what does it expose | minted links are never revisited |
| Cost / COGS terms on any non-`admin` page | `check-cost-terms.py` only runs on PRs, and only in repos that have a `gateway-pages.json` |
| Orphans: in the bucket but on no hub | branch syncs are additive, so abandoned pages stay live |
| Stale: bucket copy older than the default branch's copy | "sync the MERGED commit" (Rule 14) is not checked anywhere |
| Bucket publicity (Rule 17) | absorbs `audit-bucket-publicity.sh` |

## 5. Rollout

| Phase | Work | Done when |
|---|---|---|
| **0 — Fix what's broken** | Quote the two Task Scheduler paths (H4); declare-or-close the 3 public email-asset buckets (H5 — owner's call); enable Dependabot alerts fleet-wide (H3); triage the template's 15 Semgrep findings | see status below |
| **1 — Harden the template → `claude-template-v7`** | §3 changes 1–4 plus the §7 fixes; baseline mechanism; pin semgrep image | v7 green with `security-enforce.opt-in` on in v7 itself |
| **2 — Fleet audit repo** | `gocorp1/security-audit`: §4a + §4b + §4c, Cloud Run job + scheduler; report page + Slack summary | first Monday report published; tasks moved off Task Scheduler |
| **3 — Roll enforcement out** | backfill via `backfill-security-ci.sh`; generate each repo's baseline; touch the opt-in marker repo by repo (Rule 21: deliberate, not bulk) | enforcing repos tracked in the weekly report, trending to 77/77 |
| **4 — DAST** | add ZAP baseline to the site audit; after 4 weeks of results, add the pre-promotion gate to public-site `cloudbuild.yaml` only | ZAP findings triaged; gate live on public brand sites |

### Phase 0 status (2026-10-28, NUC9)

| Item | Result |
|---|---|
| H4 broken tasks | **Fixed.** `ClaudeWorkspaceDriftReport` and `ClaudeWorkspaceStaleAudit` now run `cmd.exe /c "<quoted .cmd path>"`. Both run once by hand: result `0`, and `drift-2026-10-28-NUC9.md` written (first since 2026-08-20). The stale audit still passes `--auto-delete`, which only deletes local `claude/*` branches that are >7 days old **and 0 commits ahead** of the default branch, so nothing unique can be lost. NUC11 / NCORE100 not checked. |
| H3 Dependabot alerts | **Fixed.** Off on all 172 non-archived, non-fork repos in `eukrit` + `gocorp1`; enabled on all 172 and re-read: 172/172 return `204`. Expect a wave of alert emails/PRs as dependency graphs build. |
| Semgrep triage | **Done** — §7. 13 real (all hardening, none exploitable today), 2 false positives. The fixes go into v7. |
| H5 email-asset buckets | **Open — owner decision** (§6.1). |

## 6. Open decisions for the owner

1. **The 3 `*-marketing-email-assets` buckets** — images embedded in outbound email usually *do*
   need anonymous read. Declare them (Rule 17 trio), or move to signed URLs?
2. **Who receives the weekly Slack summary** — owner DM only, or a `#security` channel?
3. **Baseline policy** — may existing findings stay baselined indefinitely, or does each baseline
   entry expire (proposed: 90 days, then it surfaces as "overdue" in the weekly report)?

## 7. Semgrep triage — `claude-template-v6` (2026-10-28)

Reproduced locally with the CI rulesets (`p/default p/owasp-top-ten`, Semgrep 1.182.1): the
same 15 findings as CI. Also 25 `PartialParsing` errors, all in bash/YAML files, which means
Semgrep only partly covers our shell scripts — another reason the shell-heavy repos lean on
gitleaks/trufflehog and review rather than SAST.

| # | Rule | Where | Verdict | Fix (v7) |
|---|---|---|---|---|
| 1–7 | `github-actions-mutable-action-tag` | `checkout@v7` ×6, `dependabot/fetch-metadata@v3` | **Real** (H8) | pin to commit SHA + tag comment; Dependabot keeps SHAs current |
| 8–10 | `dependabot-missing-cooldown` | `.github/dependabot.yml` (actions, npm, docker) | **Real** | `cooldown: { default-days: 7 }` — don't auto-merge a release in its first week, the window in which hijacked releases are usually caught. Apply to `dependabot.yml.example` too |
| 11 | `run-shell-injection` | `deliverable-guards.yml:29` `${{ github.base_ref }}` | **Real, low** — base ref must already exist in the repo, so only writers control it | pass via `env:` and quote `"$BASE_REF"` |
| 12 | `run-shell-injection` | `nightly-secrets-scan.yml:88` `${{ inputs.strict_history }}` | **Real, low** — boolean `workflow_dispatch` input, writers only | same `env:` pattern; zizmor will hold the line |
| 13 | `missing-user` | `Dockerfile` (`node:24-alpine`, no `USER`) | **Real** — container runs as root | `USER node` before `CMD` |
| 14 | `ifs-tampering` | `scripts/push-secrets.sh:42` | **False positive** — `local IFS='\|'` is function-scoped | `# nosemgrep: <rule>` with reason |
| 15 | `using-http-server` | `src/index.js:11` | **False positive** — Cloud Run terminates TLS in front of the container | `# nosemgrep` with reason |

After these, the template's baseline is **0**, so v7 can ship with `security-enforce.opt-in` on.
CI can't triage today because `semgrep.yml` never uploads `semgrep.json`; v7 uploads it as an
artifact (§3 change 1).

## 8. GitHub Secret Protection on `gocorp1` (2026-10-31)

**Owner decision, 2026-10-31:** buy Secret Protection for the `gocorp1` org; do not buy Code
Security. Applied by the owner in the GitHub UI as the org security configuration
`goco-secret-protection`.

| Setting | Value | Why |
|---|---|---|
| Secret Protection | Enabled | Push protection is the gap: local hooks are skippable (`--no-verify`) and absent in cloud sessions, so today a secret lands in history first and CI fails after. |
| Validity checks + extended metadata | Enabled | Tells Rule 12c which leak to rotate first. |
| Generic patterns | Enabled | |
| AI-detected secrets (alerts) | Enabled | Included in the licence. |
| Block AI-detected secrets (push protection, preview) | Disabled | Metered in AI credits, charged per scanned push even when nothing is found. |
| Push protection | Enabled; bypass = org owners | |
| Code Security / CodeQL default setup | Disabled | Overlaps `semgrep.yml`; the gap is enforcement (H1), which is free. Revisit after Phase 3. |
| Dependency graph, Dependabot alerts, malware alerts | Enabled | Free; keeps H3 fixed for new repos. |
| Dependabot security updates | Enabled | Opens fix PRs; `dependabot-auto-merge.yml` governs whether they merge. |
| Automatic dependency submission | Not set | Costs Actions minutes. |
| Default for new repositories | Private and internal | New repos are covered without a manual step. |
| Enforcement | Enforce for repository owners | |

**Cost.** Licence price is **$19 per active committer per month**: a member or collaborator who
pushed to a covered private repo in the last 90 days, counted once across the org. GitHub App bots
(Dependabot) are not counted; a separate machine *user* account would be. Claude sessions push
as the owner's account, so they add no committer of their own.
With the owner as the only member the steady state is **$19/month**. Former members stay
counted until 90 days after their last push. Check *Billing and licensing* for the live count.
Code Security would be $30 per committer more.

**What does not change.**

- **The CI secrets layer stays** (H9): gitleaks and trufflehog in `verify.yml`, the local hooks
  and `nightly-secrets-scan.yml`. They are pinned, tested, free, and the only control on
  `eukrit/*` repos (including this template), which the org configuration does not reach.
  Secret Protection is a layer in front of them, not a replacement.
- **No workflow uses GHAS.** No `upload-sarif`, no `dependency-review-action`; the template's
  workflows still run unchanged in a repo without it.
- **Accepting a GitHub secret-scanning alert** follows Rule 12c like any other leak: rotate first,
  then close the alert as *revoked*. Closing it as *false positive* or *used in tests* needs the
  same written reason a `.gitleaksignore` entry does.

