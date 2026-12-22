#!/usr/bin/env bash
# List the sibling Dockerfiles this repo's own CI/CD actually builds.
#
# WHY THIS EXISTS
# ---------------
# `build-check.yml` builds `./Dockerfile` (when a cloudbuild config builds an
# image) and `Dockerfile.python` (a dedicated step, because the template repo
# carries both profiles). Nothing built any OTHER `Dockerfile.*`.
#
# Measured on eukrit/survey, 2026-11-23: that repo deploys three images -
# `Dockerfile` (the web service), `Dockerfile.scan-engine` and
# `Dockerfile.trueline` (two Cloud Run jobs), the last two still on
# python:3.11-slim. PR #275 raised `scipy>=1.18.1` in the SHARED
# requirements.txt. scipy 1.18 declares Requires-Python >=3.12 and ships no
# cp311 wheel, so BOTH job images became unbuildable. All six required checks
# passed and it merged; the two Cloud Build triggers then failed within the
# minute, and nothing in CI had looked at either file.
#
# THE RULE, AND WHY IT IS THIS RULE
# ---------------------------------
# A Dockerfile is built in CI **iff some cloudbuild config in the repo names
# it** — whether it sits at the root as `Dockerfile.<suffix>` or under a
# subdirectory as `<dir>/Dockerfile[.suffix]`. The root `Dockerfile` itself is
# excluded here because build-check's first step already builds it.
#
# That is deliberately narrower than "every Dockerfile in the tree":
#
#   - It builds exactly the images this repo's own CI/CD builds, which is the
#     set whose breakage actually reaches production.
#   - It cannot fire on `Dockerfile.pre-upgrade`, which `apply-to-existing.sh`
#     parks beside a replaced file - no config names a parked copy, so a
#     template upgrade can never turn into a spurious build failure.
#   - It cannot fire on a template leftover a repo never deploys. Many repos
#     carry a `Dockerfile.python` they do not build; the dedicated step in
#     build-check.yml owns that file, and this script excludes it.
#
# A CONFIG NOTHING DEPLOYS: THE not-deployed MARKER (v7.6.3)
# -----------------------------------------------------------
# "Some config names it" assumes every config is wired to a trigger. The Trak
# sites (gocorp1/trak*-website, tensile-technic-website, scaffolded from its
# site-starter) all carry `cloudbuild-cms.yaml` -> `Dockerfile.cms` for a
# Payload CMS that has no trigger, no Cloud Run service and an `apps/cms` with
# no `app/` directory, so the image cannot build and is never deployed
# (measured 2026-11-25). build-check went red on all three upgrade PRs for an
# image nothing ships.
#
# A config is skipped when one of its COMMENT lines reads
#
#     # build-check: not-deployed — <why: what you checked, and when>
#
# Because this weakens a check, three things hold:
#   - The reason is mandatory. A marker with no reason (or only "-", "—" or
#     ":") is an ERROR: the script names the config and exits 1. It does not
#     quietly skip.
#   - Every skip is reported on stderr on every run, with its reason, so
#     build-check's log shows what was not built each time.
#   - Only the marked config is skipped. A Dockerfile that an unmarked config
#     also names is still built.
#
# Prints one path per line, sorted, or nothing. Exits 0 otherwise: "this repo
# deploys no sibling images" is a normal answer, not a failure.

set -euo pipefail

root="${1:-.}"
cd "$root"

# Every cloudbuild config shape in use across the fleet: cloudbuild.yaml,
# cloudbuild.<name>.yaml (survey), and cloudbuild/<name>.yaml (go-access-gateway,
# workspace-bootstrap). -maxdepth keeps it off node_modules and vendored trees.
configs=$(
  {
    find . -maxdepth 1 -type f -name 'cloudbuild*.y*ml' -print 2>/dev/null || true
    find ./cloudbuild -maxdepth 1 -type f -name '*.y*ml' -print 2>/dev/null || true
  } | sort -u
)

[ -n "$configs" ] || exit 0

# Drop configs carrying the not-deployed marker; refuse a marker with no reason.
kept=""
bad_marker=0
while IFS= read -r c; do
  [ -n "$c" ] || continue
  marker=$(grep -m1 -E '^[[:space:]]*#[[:space:]]*build-check:[[:space:]]*not-deployed([^A-Za-z0-9_-]|$)' "$c" 2>/dev/null || true)
  if [ -z "$marker" ]; then
    kept="${kept}${c}"$'\n'
    continue
  fi
  reason=$(printf '%s' "$marker" | tr -d '\r' \
    | sed -E 's/^[[:space:]]*#[[:space:]]*build-check:[[:space:]]*not-deployed//' \
    | sed -E 's/^([[:space:]]|-|:|—|–)+//; s/[[:space:]]+$//')
  if [ -z "$reason" ]; then
    echo "[list-deployed-dockerfiles] ERROR ${c#./}: '# build-check: not-deployed' needs a reason after it (what you checked, and when) — refusing to skip" >&2
    bad_marker=1
    continue
  fi
  echo "[list-deployed-dockerfiles] SKIPPED ${c#./} (not deployed): ${reason}" >&2
done <<<"$configs"
[ "$bad_marker" -eq 0 ] || exit 1
configs=$(printf '%s' "$kept" | sed '/^$/d')

[ -n "$configs" ] || exit 0

named=$(
  # A config names a Dockerfile as `-f <path>`, `--file=<path>`, or bare in an
  # args list. Two shapes count, and the root `Dockerfile` is deliberately in
  # neither (build-check's FIRST step owns it):
  #
  #   <dir>/Dockerfile[.suffix]   a Dockerfile under a subdirectory
  #   Dockerfile.<suffix>         a dot-suffixed sibling at the root
  #
  # The subdirectory shape was missing until v7.8.30 and is the commoner one:
  # measured across this workspace on 2026-12-18, FIFTEEN repos build a
  # deployed image from a path-prefixed Dockerfile that nothing in CI looked
  # at — accounting-automation (mcp_server/), business-automation
  # (erp-gateway/), data-communications (enrichment/, slack-history/),
  # go-customer-service (voice/), go-sales-orders (report_app/), goco-agent
  # and pm-agent (runner/), leka-product-catalogs, solid-surface and
  # sport-product-catalogs (medusa-backend/), leka-projects (ctx/),
  # leka-website (catalogs/), vendors (two under vinci-play-catalog/ and
  # rampline-catalog/) and wechat-automation (web/, Cloud Run `wechat-web`).
  #
  # `vendors` shows why the old pattern missed them even when it appeared to
  # match: `vinci-play-catalog/Dockerfile.pricelist-enrich` yielded the token
  # `Dockerfile.pricelist-enrich`, which is no file at the root, so the
  # `[ -f ]` filter below dropped it and the image was never built.
  # shellcheck disable=SC2086
  grep -ohE '([A-Za-z0-9_.-]+/)+Dockerfile(\.[A-Za-z0-9][A-Za-z0-9._-]*)?|Dockerfile\.[A-Za-z0-9][A-Za-z0-9._-]*' $configs 2>/dev/null | sort -u || true
)

[ -n "$named" ] || exit 0

while IFS= read -r f; do
  [ -n "$f" ] || continue
  # The ROOT Dockerfile.python has its own build-check step (the python
  # profile). An exact match, so `svc/Dockerfile.python` is still built —
  # that is a service's own file, not the template's parked profile.
  [ "$f" = "Dockerfile.python" ] && continue
  # No `*.pre-upgrade` filter here, deliberately. $named holds only tokens that
  # appear INSIDE a cloudbuild config, and no config names a parked copy, so a
  # filter would be dead code — it was written, then removed when a sabotage run
  # showed the tests passed identically with and without it. The parked-file
  # safety comes from the config-naming rule itself, which is what
  # tests/list-deployed-dockerfiles-test.sh exercises.
  [ -f "$f" ] || continue
  printf '%s\n' "$f"
done <<<"$named" | sort -u
