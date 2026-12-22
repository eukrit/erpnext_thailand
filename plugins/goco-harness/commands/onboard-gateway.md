---
description: One-time wire-up of this project to go-access-gateway (hub.config.json, gateway registration in Firestore, page-hosting block). Run once per project.
argument-hint: (no args)
allowed-tools: Bash, Read, Edit, Glob, Task
---

Delegate to the `gateway-onboarder` sub-agent (via the Task tool):

> Onboard this project to `go-access-gateway` (Rule 14). Ensure `hub.config.json`
> exists and is correct, register the project in Firestore `gateway-access/projects/<id>`
> with the right backend kind (cloud_run / gcs_bucket / static), confirm the
> `## Page Hosting` block is in `CLAUDE.md`, and print the `register-with-gateway.sh`
> command. Do not create any public Cloud Run service or public GCS bucket (Rule 14/17).

Report the resulting gateway URL (`https://gateway.goco.bz/<project-id>/`) and what,
if anything, still needs a manual step.
