#!/usr/bin/env bash
# ============================================================================
# verify-self-check.sh — confirm the template itself has its expected files
# ============================================================================
# Runs in CI on every push to main of the claude-template-v5 repo.
# Also runs as part of verify.sh --ci-mode for migrated projects.
# ============================================================================
set -euo pipefail

EXPECTED=(
  ".gitignore"
  ".gitattributes"
  "README.md"
  "CHANGELOG.md"
  "CLAUDE.md"
  "SOP_VERSION"
  "BUILD_LOG.md.template"
  "README.md.template"
  "CHANGELOG.md.template"
  "PROJECT_INDEX.md.template"
  "COLLABORATORS.md.template"
  "SECURITY.md.template"
  "manifest.example.json"
  "hub.config.template.json"
  "secrets.manifest.json"
  ".env.public"
  ".env.public.example"
  "schemas/secrets.manifest.schema.json"
  "schemas/tenant.schema.json"

  ".github/CODEOWNERS"
  ".github/PULL_REQUEST_TEMPLATE/pull_request_template.md"
  ".github/ISSUE_TEMPLATE/audit-finding.md"
  ".github/ISSUE_TEMPLATE/secret-rotation.md"
  ".github/ISSUE_TEMPLATE/general.md"
  ".github/workflows/verify.yml"
  ".github/workflows/nightly-secrets-scan.yml"
  ".github/workflows/semgrep.yml"
  ".github/workflows/trivy-fs.yml"
  # build-check is a REQUIRED status check in apply-branch-protection.sh. A repo
  # that scaffolds without it gets branch protection pointing at a check that
  # never reports, so PRs sit pending forever. dependabot-auto-merge is what lets
  # Dependabot PRs land at all. Neither is touched by setup-v5.sh /
  # apply-to-existing.sh, so both must survive into scaffolded repos.
  ".github/workflows/build-check.yml"
  ".github/workflows/dependabot-auto-merge.yml"
  # deliverable-guards runs scripts/check-cost-terms.py + check-large-files.sh,
  # the CI backstops named by the managed CLAUDE.md sections (v6.12.0).
  ".github/workflows/deliverable-guards.yml"
  # The v7.0.0 security pipeline: the workflow audit, the scanner pins, the
  # installer that enforces them, the shared gate and its two baselines, and
  # the test that pins all of it. semgrep.yml / trivy-fs.yml / cloudbuild.yaml
  # call the installer and the gate, so a scaffold without them fails CI.
  ".github/workflows/workflow-audit.yml"
  ".github/security-tools.env"
  ".github/security-baseline.json"
  ".trivyignore"
  "scripts/install-security-tool.sh"
  "scripts/security-gate.py"
  "scripts/check-no-direct-slack.sh"
  "scripts/check-no-direct-gmail.sh"
  "scripts/check-fix-evidence.sh"
  "scripts/check-neutral-pack.py"
  "scripts/check-hub-windows.sh"
  # build-check.yml's third step calls this and SKIPS when it is absent, so a
  # repo that took the workflow without the script would validate nothing and
  # say nothing. The inventory is what makes that impossible to miss.
  "scripts/list-deployed-dockerfiles.sh"
  "tests/no-direct-slack-test.sh"
  "tests/no-direct-gmail-test.sh"
  "tests/check-fix-evidence-test.sh"
  # The reference document kit is generated in the GOCO document style (v7.9.0).
  "scripts/render-reference-document-kit.py"
  "scripts/vendor/goco_document.py"
  "tests/goco-document-kit-test.sh"
  # NOT .github/slack-guard-enforce.opt-in: apply-to-existing.sh never lands it
  # (an upgraded repo enforces in its own PR), so listing it failed CI verify in
  # every repo upgraded to v7.4.0+. tests/no-direct-slack-test.sh already checks
  # that the template itself carries it. Same treatment as security-enforce.opt-in.
  "tests/security-pipeline-test.sh"
  # NOTE: .github/dependabot.yml.example (the all-ecosystems scaffold source) is
  # deliberately NOT listed — setup-v5.sh deletes it from scaffolded repos once
  # the pruned dependabot.yml is installed, and this list must hold for those too.
  ".github/dependabot.yml"

  ".claude/PROGRESS.md.template"
  ".claude/settings.template.json"
  ".claude/agents/git-hygiene.md"
  ".claude/agents/secrets-auditor.md"
  ".claude/agents/release-shipper.md"
  ".claude/agents/secrets-loader.md"
  ".claude/agents/gateway-onboarder.md"
  ".claude/skills/ponytail/SKILL.md"

  ".claude/agents/goal-checker.md"
  ".claude/commands/start.md"
  ".claude/commands/ship.md"
  ".claude/commands/verify.md"
  ".claude/commands/audit-secrets.md"
  ".claude/commands/hub.md"
  ".claude/commands/onboard-gateway.md"
  ".claude/commands/goal.md"
  ".claude/commands/rca.md"

  ".claude-plugin/marketplace.json"
  "plugins/goco-harness/.claude-plugin/plugin.json"

  "scripts/build-plugin.sh"
  "scripts/repo-bootstrap.sh"
  "scripts/load-secrets-into-env.sh"
  "scripts/worktree-spawn.sh"
  "scripts/pre-commit-secrets.sh"
  "scripts/pre-push-guard.sh"
  "scripts/gitleaks-scan.sh"
  "scripts/trufflehog-history-scan.sh"
  "scripts/gitleaks-history-scan.sh"
  "scripts/ci-skip-check.py"
  "scripts/adc-doctor.sh"
  "tests/trufflehog-scan-test.sh"
  "tests/gitleaks-history-scan-test.sh"
  "tests/ci-skip-check-test.sh"
  "tests/apply-branch-protection-test.sh"
  "scripts/verify.sh"
  "scripts/auto-commit-and-merge.sh"
  "scripts/check-ci-status.sh"
  "scripts/apply-branch-protection.sh"
  "scripts/backfill-security-ci.sh"
  "scripts/prune-dependabot-ecosystems.sh"
  "scripts/merge-dependabot-config.py"
  "scripts/generate-hub-page.sh"
  "scripts/check-hub-config.sh"
  "scripts/generate-build-summary.sh"
  "scripts/changelog-version.sh"
  "scripts/generate-architecture-page.sh"
  "scripts/check-branch-base.sh"
  "scripts/branch-base.conf.example"
  "scripts/register-with-gateway.sh"
  "scripts/push-secrets.sh"
  "scripts/check-cost-terms.py"
  "scripts/check-large-files.sh"

  "tests/changelog-version-test.sh"
  "tests/hub-config-test.sh"
  "tests/cred-paths-test.sh"
  "tests/register-with-gateway-test.sh"
  "tests/line-endings-test.sh"
  "tests/generate-build-summary-test.sh"
  "tests/generate-hub-page-test.sh"
  "tests/check-hub-windows-test.sh"
  "tests/generate-architecture-page-test.sh"
  "tests/gitleaks-scan-test.sh"
  "tests/pre-push-guard-test.sh"
  "tests/test_ci_gate_evidence.sh"
  "tests/worktree-spawn-test.sh"
  "tests/dependabot-automerge-gate-test.sh"
  "tests/generate-agents-md-test.sh"
  "tests/verify-project-hook-test.sh"
  "tests/setup-hub-order-test.sh"
  # Canonical go-access-gateway's generator suites, carried under the same names
  # since the two generators became one file (v6.16.0, Rule 21).
  "tests/test_hub_live_urls.sh"
  "tests/test_hub_project_name.sh"
  "tests/test_architecture_project_name.sh"
  "tests/test_generator_lf_output.py"
  "tests/test_hub_footer_generator_path.py"
  "tests/test_architecture_footer_generator_path.py"
  "tests/test_hub_page_heredoc_window.py"
  "tests/_shell.py"
  "tests/pytest-suites-without-pytest-test.sh"
  "tests/verify-parallel-test.sh"
  "tests/harness-manifest-test.sh"
  ".template/harness-manifest.sha256"

)

FORBIDDEN=(
  ".env"
  "credentials"
  "setup.sh"
  "scripts/load-secrets.sh"
  "scripts/claim-machine.sh"
  "scripts/release-machine.sh"
  "scripts/pre-commit-machine-lock.sh"
  "scripts/setup-v2.sh"
  "scripts/migrate-to-v2.sh"
  "scripts/setup-v3.sh"
  "scripts/migrate-to-v3.sh"
  "scripts/setup-v4.sh"
  "scripts/migrate-to-v4.sh"
)

# Authoring scripts scaffold OTHER repos; a scaffolded project never runs them and
# may delete them (issue #5). Required in the template only, detected by the git
# remote as below -- SOP_VERSION carries template-v6.x in scaffolds too.
#
# v7.7.4: "may delete them" became "never receives them". Until then the upgrade
# COPIED all six into every target, and their self-tests then ran there, where
# each one runs the HOST repo as a template source and cannot pass. That is what
# left gocorp1/trakswing-website#53 unmergeable with no repo-local fix: present,
# tests/apply-to-existing-test.sh failed; absent, tests/security-pipeline-test.sh
# failed. This array is the CANONICAL list -- scripts/apply-to-existing.sh's own
# $TEMPLATE_ONLY must name exactly these, and the check further down fails if the
# two drift. A path in one and not the other is either shipped-and-unrunnable or
# required-and-absent, and both land red in every repo the wave touches.
TEMPLATE_ONLY=(
  "scripts/setup-v5.sh"
  "scripts/apply-to-existing.sh"
  "scripts/migrate-to-v5.sh"
  "scripts/generate-harness-manifest.sh"
  "scripts/bootstrap-company.sh"
  "scripts/federate-ring-release.py"
  "tests/apply-to-existing-test.sh"
  "tests/apply-language-detect-test.sh"
  "tests/apply-dockerignore-docs-test.sh"
  "tests/apply-vendored-version-test.sh"
  "tests/vendored-canonical-test.sh"
  "tests/migrate-history-audit-test.sh"
  "tests/setup-v5-test.sh"
  "tests/test_phase2_tenant_bootstrap.py"
)
IS_TEMPLATE_REPO=0
if git remote get-url origin 2>/dev/null | grep -qE 'claude-template-v|/repo-template(\.git)?$'; then
  IS_TEMPLATE_REPO=1
  EXPECTED+=(
    "${TEMPLATE_ONLY[@]}"
    "src/tenant_config.py"
    "templates/tenant/tenant.example.json"
    "templates/tenant/company-manifest-15.json"
  )
fi

missing=()
for f in "${EXPECTED[@]}"; do
  [ -e "$f" ] || missing+=("$f")
done

# Every root *.md.template must be NAMED in setup-v5.sh's instantiation loop.
#
# Existence is not the property that matters -- being copied over the template's own
# file at scaffold time is. README.md.template and CHANGELOG.md.template exist to
# overwrite files that are ALREADY on disk, so a template present but unwired is
# invisible: the scaffold succeeds and ships the template repo's own README and
# CHANGELOG. That is precisely the defect this guards -- 42 repos carried the README
# residue and 73 the CHANGELOG residue when it was measured on 2026-09-16.
unwired=()
if [ -f scripts/setup-v5.sh ]; then
  loop_line=$(grep -m1 "^for src in .*[.]template" scripts/setup-v5.sh || true)
  for tpl in *.md.template; do
    [ -e "$tpl" ] || continue
    case " $loop_line " in
      *" $tpl "*) ;;
      *) unwired+=("$tpl") ;;
    esac
  done
fi

# Every PR-gating workflow the template ships must also be dispatchable by hand.
#
# GitHub runs `pull_request` workflows against the computed merge commit; when it
# cannot compute mergeability the event never fires, and a REQUIRED check that
# never reports leaves the PR permanently unmergeable. `workflow_dispatch` is the
# only way to make it report. build-check.yml shipped without it while the other
# three had it (tensile-projects re-added it, PR #316).
#
# Deliberately the ones the TEMPLATE ships, not every workflow on disk: this
# script also runs in every scaffold, and a project's own workflows are its own
# business -- failing them here would turn an upgraded repo's verify red over a
# file the template does not own (the v6.9.6 / v6.9.8 class of defect).
no_dispatch=()
for wf in .github/workflows/build-check.yml .github/workflows/verify.yml \
          .github/workflows/semgrep.yml .github/workflows/trivy-fs.yml \
          .github/workflows/deliverable-guards.yml; do
  [ -f "$wf" ] || continue
  grep -qE '^[[:space:]]+pull_request:' "$wf" || continue
  grep -qE '^[[:space:]]+workflow_dispatch:' "$wf" || no_dispatch+=("$wf")
done

# scripts/apply-to-existing.sh must EXCLUDE every TEMPLATE_ONLY path from the
# archive it copies into a target. Parsed from its own $TEMPLATE_ONLY block with
# the same sed idiom the security-pipeline test uses on ARCHIVE_EXCLUDE (sed, not
# python: on Windows the python3 launcher reads a .sh argument's shebang and
# refuses to treat it as data). Template only -- a scaffold has no copy to read.
exclude_drift=()
if [ -f scripts/apply-to-existing.sh ]; then
  want="$(printf '%s\n' "${TEMPLATE_ONLY[@]}" | sort)"
  got="$(sed -n '/^TEMPLATE_ONLY="/,/"$/p' scripts/apply-to-existing.sh \
         | tr -s ' "' '\n\n' | grep -E '^(scripts|tests)/' | sort || true)"
  # `|| true`: this file runs under set -e + pipefail, so a grep that matches
  # nothing -- which is the very drift being looked for -- would abort the script
  # silently at the assignment and exit 1 with no message at all.
  if [ "$want" != "$got" ]; then
    exclude_drift+=("verify-self-check.sh has: $(echo $want)")
    exclude_drift+=("apply-to-existing.sh has: $(echo $got)")
  fi
fi

# build-check.yml must put `--if-present` BEFORE the script name. pnpm forwards
# everything after the script name TO the script, so `pnpm run build --if-present`
# reached `next build "--if-present"` and build-check failed on a repo whose build
# is fine (gocorp1/trakswing-website#53; reproduced on pnpm 9.12.3 and 11.6.0,
# 2026-12-03). npm accepts the flag in either position, so one form is right for
# both. A grep, because the real thing needs a package manager and a network; the
# fix is a word order, and word order is what this pins.
bad_if_present=()
if [ -f .github/workflows/build-check.yml ]; then
  while IFS= read -r line; do
    [ -n "$line" ] && bad_if_present+=("$line")
  done < <(grep -nE '(pnpm|npm|yarn)[[:space:]]+run[[:space:]]+[^-][^[:space:]]*[[:space:]]+--if-present' \
           .github/workflows/build-check.yml | grep -vE '^[0-9]+:[[:space:]]*#' || true)
fi
present_forbidden=()
for f in "${FORBIDDEN[@]}"; do
  [ -e "$f" ] && present_forbidden+=("$f")
done

# Check for any v1-style credential filename glob match
shopt -s nullglob
for p in ai-agents-go-*.json client_secret_*.json *_tokens.json *-tokens.json; do
  present_forbidden+=("$p")
done
shopt -u nullglob

manifest_stale=0
if [ "$IS_TEMPLATE_REPO" = "1" ] && [ -f scripts/generate-harness-manifest.sh ]; then
  if ! bash ./scripts/generate-harness-manifest.sh --check >/dev/null; then
    manifest_stale=1
  fi
fi

if [ "${#missing[@]}" -eq 0 ] && [ "${#present_forbidden[@]}" -eq 0 ] && [ "${#unwired[@]}" -eq 0 ] \
   && [ "${#no_dispatch[@]}" -eq 0 ] && [ "${#exclude_drift[@]}" -eq 0 ] && [ "${#bad_if_present[@]}" -eq 0 ] \
   && [ "$manifest_stale" -eq 0 ]; then
  echo "[self-check] OK — ${#EXPECTED[@]} files present, 0 forbidden"
  exit 0
fi

[ "$manifest_stale" -eq 1 ] && {
  echo "[self-check] HARNESS MANIFEST STALE (.template/harness-manifest.sha256):" >&2
  bash ./scripts/generate-harness-manifest.sh --check >&2 || true
}

[ "${#missing[@]}" -gt 0 ] && {
  echo "[self-check] MISSING:" >&2
  printf '  %s\n' "${missing[@]}" >&2
}
[ "${#present_forbidden[@]}" -gt 0 ] && {
  echo "[self-check] FORBIDDEN PRESENT:" >&2
  printf '  %s\n' "${present_forbidden[@]}" >&2
}
[ "${#unwired[@]}" -gt 0 ] && {
  echo "[self-check] TEMPLATE NOT INSTANTIATED by scripts/setup-v5.sh:" >&2
  printf '  %s
' "${unwired[@]}" >&2
  echo "  add it to the 'for src in ... .template' loop, or scaffolds never receive it" >&2
}
[ "${#no_dispatch[@]}" -gt 0 ] && {
  echo "[self-check] PULL_REQUEST WORKFLOW WITHOUT workflow_dispatch:" >&2
  printf '  %s\n' "${no_dispatch[@]}" >&2
  echo "  a required check that cannot be dispatched can strand a PR forever" >&2
}
[ "${#exclude_drift[@]}" -gt 0 ] && {
  echo "[self-check] TEMPLATE_ONLY DRIFT vs scripts/apply-to-existing.sh:" >&2
  printf '  %s
' "${exclude_drift[@]}" >&2
  echo "  an authoring tool the upgrade still copies runs its own self-test in the" >&2
  echo "  target, where it cannot pass; one required but never landed is a red" >&2
  echo "  self-check in every scaffold. Keep both lists identical." >&2
}
[ "${#bad_if_present[@]}" -gt 0 ] && {
  echo "[self-check] --if-present AFTER THE SCRIPT NAME in build-check.yml:" >&2
  printf '  %s
' "${bad_if_present[@]}" >&2
  echo "  pnpm forwards everything after the script name TO the script, so the build" >&2
  echo "  receives --if-present and exits. Write: <pm> run --if-present build" >&2
}
exit 1
