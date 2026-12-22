#!/usr/bin/env bash
# ============================================================================
# backfill-security-ci.sh — drop the GitLab-parity security CI stack into an
# EXISTING repo that was never scaffolded from claude-template-v5.
# ============================================================================
# Adds (additively — never overwrites without --force):
#   .github/dependabot.yml           (SCA update + security alerts)
#   .github/workflows/semgrep.yml    (SAST)
#   .github/workflows/trivy-fs.yml   (dependency + IaC scan)
#   .github/workflows/workflow-audit.yml (zizmor + actionlint on the workflows;
#                                     ALWAYS blocking -- expect it to flag the
#                                     target's own unpinned `uses:` first)
#   .github/security-tools.env, scripts/install-security-tool.sh,
#   scripts/security-gate.py         (pinned scanners + the shared gate, v7.0.0)
#   .github/security-baseline.json, .trivyignore
#                                    (empty baselines -- write the target's own
#                                     before enforcing: security-gate.py
#                                     --write-baseline, then exp: in .trivyignore)
#
# After copying, dependabot.yml is trimmed to the ecosystems the target repo
# actually has (scripts/prune-dependabot-ecosystems.sh) — a declared ecosystem
# with no manifest does NOT get skipped, it fails the weekly Dependabot job.
#
# For repos whose Cloud Build builds a container image, it ALSO prints the
# `scan-image` step to paste into cloudbuild.yaml (Container Scanning). YAML
# layouts vary too much across repos to patch safely, so this is emitted, not
# auto-applied.
#
# All three scanners are report-only until you `touch .github/security-enforce.opt-in`.
#
# Usage:
#   scripts/backfill-security-ci.sh <target-repo-dir> [<target-repo-dir> ...]
#   scripts/backfill-security-ci.sh --force <dir>      # overwrite existing files
#
# Run, review the git diff in each target, then commit:
#   git add .github && git commit -m "ci: add SAST + dependency + container scanning"
# ============================================================================
set -euo pipefail

TEMPLATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FORCE=0
TARGETS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    -*) echo "[backfill] unknown flag: $1" >&2; exit 2 ;;
    *)  TARGETS+=("$1"); shift ;;
  esac
done

[ "${#TARGETS[@]}" -gt 0 ] || { echo "[backfill] no target dirs given (see --help)" >&2; exit 2; }

FILES=(
  ".github/workflows/semgrep.yml"
  ".github/workflows/trivy-fs.yml"
  ".github/workflows/workflow-audit.yml"
  ".github/security-tools.env"
  ".github/security-baseline.json"
  ".trivyignore"
  "scripts/install-security-tool.sh"
  "scripts/security-gate.py"
)

# dependabot.yml is installed from the all-ecosystems scaffold source rather
# than from this repo's own (node-shaped) live config — see copy_as() below.
DEPENDABOT_SRC=".github/dependabot.yml.example"
DEPENDABOT_DST=".github/dependabot.yml"

copy_as() {
  local dst_root="$1" rel_src="$2" rel_dst="$3"
  local src="$TEMPLATE_DIR/$rel_src" dst="$dst_root/$rel_dst"
  [ -f "$src" ] || { echo "  SKIP  $rel_dst (not in template)"; return; }
  mkdir -p "$(dirname "$dst")"
  if [ -f "$dst" ] && [ "$FORCE" -eq 0 ]; then
    echo "  KEEP  $rel_dst (exists — use --force to overwrite)"
  else
    cp "$src" "$dst"
    echo "  ADD   $rel_dst"
  fi
}

for t in "${TARGETS[@]}"; do
  if [ ! -d "$t/.git" ]; then
    echo "[backfill] $t — not a git repo, skipping." >&2
    continue
  fi
  echo "[backfill] $t"
  for rel in "${FILES[@]}"; do copy_as "$t" "$rel" "$rel"; done
  copy_as "$t" "$DEPENDABOT_SRC" "$DEPENDABOT_DST"

  # dependabot.yml ships every ecosystem the template knows about; Dependabot
  # hard-fails (dependency_file_not_found) on any declared ecosystem with no
  # manifest, so trim it to what THIS repo has. Also corrects a pre-existing
  # over-broad config in a KEEP (not overwritten) repo.
  if [ -x "$TEMPLATE_DIR/scripts/prune-dependabot-ecosystems.sh" ]; then
    "$TEMPLATE_DIR/scripts/prune-dependabot-ecosystems.sh" "$t" || \
      echo "  WARN  dependabot ecosystem prune failed — check .github/dependabot.yml by hand" >&2
  fi

  # Container-scanning hint: only relevant when a Cloud Build builds an image.
  if grep -rlq 'cloud-builders/docker' "$t"/cloudbuild*.yaml 2>/dev/null; then
    echo "  NOTE  $t builds a container — add this step to cloudbuild.yaml"
    echo "        (after the 'push' step; set deploy's waitFor to ['scan-image']):"
    cat <<'SNIPPET'
        --- paste into steps: ---
        - id: scan-image
          name: gcr.io/google.com/cloudsdktool/cloud-sdk:slim
          entrypoint: bash
          args:
            - -c
            - |
              set -e
              ./scripts/install-security-tool.sh trivy /usr/local/bin
              gcloud auth configure-docker ${_REGION}-docker.pkg.dev --quiet
              IMG='<your image ref>:${SHORT_SHA}'
              set +e
              trivy image "$$IMG" --severity HIGH,CRITICAL --ignore-unfixed --ignorefile .trivyignore \
                --no-progress --exit-code 0 --format json --output /tmp/trivy-image.json
              RC=$$?
              set -e
              PY="$$(command -v python3 || gcloud info --format='value(basic.python_location)')"
              "$$PY" scripts/security-gate.py trivy --report /tmp/trivy-image.json --rc "$$RC" \
                --fail-on CRITICAL --title "Trivy image scan"
          waitFor: ['push']
        -------------------------
SNIPPET
  fi
done

echo ""
echo "[backfill] done. Review each repo's diff, then commit .github/."
echo "[backfill] scanners are REPORT-ONLY until: touch .github/security-enforce.opt-in"
