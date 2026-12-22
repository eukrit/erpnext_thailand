#!/usr/bin/env bash
# generate-agents-md-test.sh -- pins two v6.10.8 relaxations of the AGENTS.md
# generator, both found upgrading water-play (v0.97.1):
#   - a protected literal is required in AGENTS.md only when CLAUDE.md states it
#     (water-play's CLAUDE.md never mentions eukrit-expenses, and the generator
#     refused it outright);
#   - the owner-mandated "Cost / COGS confidentiality" section is copied verbatim
#     instead of making the generator refuse the file.
# And one from sport-projects (v6.15.4): project "Purpose & scope" and
# "Client proposal standard" sections are copied verbatim, not refused.
# And three prefixes from v6.17.3, each found refusing a v6 upgrade:
#   - "Page Hosting (Rule 14)" and "Project-specific rules (non-negotiable)"
#     (marketing-automation #90, 2026-10-18), "Materials — standing notes"
#     (leka-fence v0.44.6, 2026-10-13). Project rules and facts, copied verbatim
#     -- matched by prefix, suffix and all.
# And three from v7.5.3, eukrit/jumping-net's "Domain — what this project
# engineers", "Reference material — held outside the repo" and "Hard rules for
# this project", which each upgrade dropped (eukrit/jumping-net#50).
# And two from v7.5.4, eukrit/lighting-website's "Architecture (3 deployables
# in this monorepo)" and "Hard rules for this repo", which its first upgrade
# would have refused.
# And six from v7.6.6, eukrit/case-mall6's "The case", "Source corpus —
# READ-ONLY", "Data stores", "Pipeline", "Moot court (the ฎีกา simulation)" and
# "Thai legal glossary", which its v7.6.5 upgrade dropped (eukrit/case-mall6#71).
# Runs the real generator against a throwaway copy of this repo's CLAUDE.md.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
PY=""   # first interpreter that actually RUNS (tests/python-probe-test.sh)
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[agents-md-test] no python -- skipped"; exit 2; }
# The fixture is this repo's own CLAUDE.md, and the generator only derives an
# AGENTS.md from a v6 session protocol. A repo upgraded with its pre-v6 CLAUDE.md
# (kept: it is PROJECT_OWNED) therefore has nothing to test here, and failing it
# turned that repo's required verify check red (shipping-automation, 2026-10-24).
# Same H1 test, and the same skip, as verify.sh's own AGENTS.md freshness check.
grep -qE '^#[[:space:]]+.+[[:space:]]—[[:space:]]+Claude session protocol[[:space:]]*$' "$REPO/CLAUDE.md" 2>/dev/null \
  || { echo "[agents-md-test] CLAUDE.md is not a v6 session protocol -- skipped"; exit 2; }
# Every case below ADDS a section to this repo's own CLAUDE.md and asserts the
# generator still accepts it. That only means something if the generator accepts
# the CLAUDE.md before anything is added. In a scaffold it may not: the project
# writes its own sections, and one with no INVARIANT/PRELUDE/REWRITTEN prefix
# makes the generator refuse the whole file. Every case then failed for that one
# reason, which is not the relaxation under test (sport-product-catalogs #1,
# 2026-11-07: "This repo is NOT the home of record" and three more). verify.sh's
# own AGENTS.md freshness check already fails on that refusal and names the
# sections, so skip here instead of reporting it a second time.
B="$(mktemp -d)"
mkdir -p "$B/scripts"
cp "$REPO/scripts/generate-agents-md.py" "$B/scripts/"
cp "$REPO/CLAUDE.md" "$B/CLAUDE.md"
if ! base_out="$("$PY" "$B/scripts/generate-agents-md.py" 2>&1)"; then
  rm -rf "$B"
  printf '%s\n' "$base_out" | sed 's/^/  /'
  echo "[agents-md-test] the generator refuses this repo's own CLAUDE.md before any test section is added (verify.sh's AGENTS.md check reports why) -- skipped"
  exit 2
fi
rm -rf "$B"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1" >&2; [ -n "${2:-}" ] && printf '       %s\n' "$2" >&2; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts"
cp "$REPO/scripts/generate-agents-md.py" "$T/scripts/"
sed 's/, owned by the `eukrit-expenses` folder//; s/eukrit-expenses/the expenses folder/g' "$REPO/CLAUDE.md" > "$T/CLAUDE.md"
printf '\n## Cost / COGS confidentiality\n\nSENTINEL-COGS: never show a client the cost price.\n' >> "$T/CLAUDE.md"
printf '\n## Purpose & scope\n\nSENTINEL-SCOPE: what this repo owns.\n' >> "$T/CLAUDE.md"
printf '\n## Client proposal standard: the interactive proposal (MANDATORY)\n\nSENTINEL-PROPOSAL: the format.\n' >> "$T/CLAUDE.md"

if grep -q 'eukrit-expenses' "$T/CLAUDE.md"; then
  bad "fixture: CLAUDE.md still names eukrit-expenses" "the sed above no longer matches the template's wording"
fi
if out="$("$PY" "$T/scripts/generate-agents-md.py" 2>&1)"; then
  ok "a CLAUDE.md that never names eukrit-expenses still generates"
else
  bad "a CLAUDE.md that never names eukrit-expenses still generates" "$(printf '%s' "$out" | tail -n 2)"
fi
if grep -q 'SENTINEL-COGS' "$T/AGENTS.md" 2>/dev/null; then
  ok "the Cost / COGS confidentiality section is copied verbatim"
else
  bad "the Cost / COGS confidentiality section is copied verbatim"
fi

for s in SCOPE PROPOSAL; do
  if grep -q "SENTINEL-$s" "$T/AGENTS.md" 2>/dev/null; then
    ok "the project $s section is copied verbatim"
  else
    bad "the project $s section is copied verbatim"
  fi
done

# A separate copy, so a refusal here cannot be mistaken for the literal check above.
T2="$(mktemp -d)"; trap 'rm -rf "$T" "$T2"' EXIT
mkdir -p "$T2/scripts"
cp "$REPO/scripts/generate-agents-md.py" "$T2/scripts/"
cp "$REPO/CLAUDE.md" "$T2/CLAUDE.md"
# heading|sentinel body -- headings exactly as the real repos write them.
SECTIONS=(
  'Page Hosting (Rule 14)|SENTINEL-HOSTING: pages are served only via the gateway.'
  'Materials — standing notes|SENTINEL-MATERIALS: check the unused credit before quoting.'
  'Project-specific rules (non-negotiable)|SENTINEL-PROJECT-RULES: no unattended send.'
  'What this project does|SENTINEL-WHAT: geometry, structure and fabrication.'
  'Domain — what this project engineers|SENTINEL-DOMAIN: what the nets carry.'
  'Reference material — held outside the repo|SENTINEL-REFERENCE: where the source drawings live.'
  'Hard rules for this project|SENTINEL-HARD-RULES: never guess a load.'
  'Architecture (3 deployables in this monorepo)|SENTINEL-ARCHITECTURE: three Cloud Run services.'
  'Hard rules for this repo|SENTINEL-HARD-RULES-REPO: cost data never reaches Medusa.'
  # project-automation (2026-11-16): eight project rules and project facts. Each
  # was added to the INVARIANT tuple of that repo's OWN copy of the generator
  # during its v7.2.7 upgrade (2026-11-13), and the v7.2.12 upgrade deleted all
  # 22 lines again, because the generator is tier 3 and the template's copy
  # replaces the repo's. That is the Rule 24 shape exactly -- fixed locally,
  # reverted by the next upgrade -- so the prefixes live in the template now and
  # these cases are what stops a third loss.
  'The corpus is confidential — never commit it, never publish it verbatim|SENTINEL-CORPUS: data/ is gitignored and pages carry aggregates only.'
  'n8n is retired — and this repo inherits what it was doing|SENTINEL-N8N: do not build anything on n8n.'
  'The engine: auto-registration, order initialisation, full-auto invoicing (owner, 2026-11-10)|SENTINEL-ENGINE: bill only on terms a person confirmed.'
  'SO <-> Slack channel map (owner assigns; v0.16.0)|SENTINEL-CHANMAP: nothing is assigned automatically.'
  'Project intake — tag the bot, the matter is filed (v0.17.0)|SENTINEL-INTAKE: naming is fuzzy and fails closed.'
  'Slack access is READ-ONLY here, by construction|SENTINEL-SLACKRO: the read client cannot post even if asked.'
  "Email status checks read the TEAM's mailboxes through DWD (MANDATORY)|SENTINEL-TEAMMAIL: a mailbox that cannot be read is a finding."
  'Worktree cleanup (Rule 30) — all machines|SENTINEL-WORKTREE: delete only what is proven landed.'
  # case-mall6 (v7.6.6): six project sections, headings as that repo writes
  # them. Five sat in its own copy of the generator from its v7.2.7 upgrade
  # (2026-11-14) and "Moot court" from 2026-11-27; the v7.6.5 upgrade replaced
  # that copy and dropped all six (eukrit/case-mall6#71).
  'The case|SENTINEL-CASE: the parties, the court and where the case stands.'
  'Source corpus — READ-ONLY|SENTINEL-SOURCE-RO: never write under the source folders.'
  'Data stores|SENTINEL-STORES: which database and buckets hold what.'
  'Pipeline|SENTINEL-PIPELINE: every step is resumable and idempotent.'
  'Moot court (the ฎีกา simulation)|SENTINEL-MOOT: rounds never run in this repo.'
  'Thai legal glossary|SENTINEL-GLOSSARY: the terms the record uses.'
)
for s in "${SECTIONS[@]}"; do
  printf '\n## %s\n\n%s\n' "${s%%|*}" "${s#*|}" >> "$T2/CLAUDE.md"
done
if out="$("$PY" "$T2/scripts/generate-agents-md.py" 2>&1)"; then
  ok "a CLAUDE.md with every real-repo section above generates"
else
  bad "a CLAUDE.md with every real-repo section above generates" "$(printf '%s' "$out" | tail -n 2)"
fi
for s in "${SECTIONS[@]}"; do
  h="${s%%|*}"; b="${s#*|}"
  if grep -qxF "## $h" "$T2/AGENTS.md" 2>/dev/null && grep -qxF "$b" "$T2/AGENTS.md"; then
    ok "the $h section is copied verbatim"
  else
    bad "the $h section is copied verbatim"
  fi
done

echo "[agents-md-test] $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
