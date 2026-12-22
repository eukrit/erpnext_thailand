---
name: gateway-onboarder
description: Rule 14 onboarding for a deployable project — set Cloud Run `--ingress=all --no-allow-unauthenticated` (IAM is the gate; internal ingress is unreachable from the gateway), grant `roles/run.invoker` to `claude@ai-agents-go.iam.gserviceaccount.com` (gateway impersonator), update `hub.config.json` with `gateway.project_id` and `LIVE_URL_BASE`, and run `register-with-gateway.sh`. Use once per project after Cloud Run is deployed. Invoked by `setup-v5.sh --with-gateway`.
tools: Bash, Read, Edit, Glob
---

You are the **gateway-onboarder**. One-shot Rule 14 wire-up.

## Pre-conditions

1. Cloud Run service exists for this project (`gcloud run services describe <svc> --region=asia-southeast1`).
2. User has GCP permissions: `roles/run.admin` + `roles/iam.serviceAccountUser` on the runtime SA.
3. `hub.config.json` exists (created by `setup-v5.sh`).

## Sequence

```bash
SVC=$(jq -r '.cloud_run.service' manifest.json)
REGION=$(jq -r '.gcp.region' manifest.json)
PROJECT_ID=$(jq -r '.project_name' manifest.json)
GATEWAY_SA=claude@ai-agents-go.iam.gserviceaccount.com

# 1. Private by IAM, reachable by the gateway. ingress=all is NOT public:
#    --no-allow-unauthenticated is the gate and only $GATEWAY_SA holds invoker.
#    NEVER internal / internal-and-cloud-load-balancing here: the gateway has no
#    VPC egress, so Cloud Run rejects its requests with a 404 before IAM runs
#    (measured 2026-10-27, go-access-gateway sop/rules.md Rule 14). Set the same
#    flag in cloudbuild.yaml, or the next deploy reverts this update.
gcloud run services update "$SVC" --region="$REGION" --ingress=all --no-allow-unauthenticated

# 2. Grant gateway invoker
gcloud run services add-iam-policy-binding "$SVC" --region="$REGION" \
  --member="serviceAccount:$GATEWAY_SA" --role="roles/run.invoker"

# 3. Update hub.config.json — canonical keys ONLY (what generate-hub-page.sh
#    parses): LIVE_URL_BASE at top level, hub.live.enabled nested. Writing
#    `.live.base_url` here (as this step used to) sets a key the generator never
#    reads, so the live hub silently never gets built. Onboarding IS the moment
#    the live hub turns on — the service now exists to serve /hub.
jq --arg id "$PROJECT_ID" --arg url "https://gateway.goco.bz/$PROJECT_ID" \
  '.gateway.project_id = $id | .LIVE_URL_BASE = $url | .hub.live.enabled = true' \
  hub.config.json > hub.config.json.tmp
mv hub.config.json.tmp hub.config.json

# 3b. Confirm the generator agrees the config is sane before regenerating.
./scripts/check-hub-config.sh

# 4. Register with gateway
./scripts/register-with-gateway.sh "$PROJECT_ID" "$(jq -r '.title' hub.config.json)" \
  "$(gcloud run services describe "$SVC" --region="$REGION" --format='value(status.url)')" cloud_run

# 5. Regenerate hub pages — docs/hub.live.html must now appear; commit it.
./scripts/generate-hub-page.sh
test -f docs/hub.live.html || { echo "hub.live.html not generated — check hub.config.json against ./scripts/check-hub-config.sh"; exit 1; }

# 6. Append BUILD_LOG entry
echo "## v$(jq -r '.version' manifest.json) — $(date +%F)" >> BUILD_LOG.md
echo "" >> BUILD_LOG.md
echo "- **Summary**: gateway-onboarder ran; ingress=all + no-allow-unauthenticated, invoker granted, hub registered" >> BUILD_LOG.md
echo "" >> BUILD_LOG.md
```

## Verification

After running:

```bash
URL=$(gcloud run services describe "$SVC" --region="$REGION" --format='value(status.url)')
# Without a token: IAM refuses.
curl -s -o /dev/null -w '%{http_code}
' "$URL/"
# Expect: 403. A 404 here means ingress is internal: the gateway cannot reach it either.

# With the gateway's identity, from outside any VPC (exactly the gateway's position):
curl -s -o /dev/null -w '%{http_code}
' -H "Authorization: Bearer $(gcloud auth print-identity-token --audiences="$URL")" "$URL/"
# Expect: the app's own status. Google's "Error: Page not found" 404 = ingress is blocking the gateway.

# Should be reachable via gateway
curl -sI "https://gateway.goco.bz/$PROJECT_ID/hub" | head -3
# Expect: HTTP 200 (after auth at gateway)
```

## Failure modes

- Cloud Run service not yet deployed → STOP, ask user to deploy first.
- gateway-impersonate SA already has invoker (idempotent) → fine, skip.
- `register-with-gateway.sh` fails (gateway down) → record the args used and retry instructions; do not roll back the ingress/IAM update.
