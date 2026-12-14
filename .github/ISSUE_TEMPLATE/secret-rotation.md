---
name: Secret rotation (Rule 12c)
about: Tracking issue for a secret rotation in progress.
title: 'chore(security): rotate <SECRET-NAME>'
labels: ['security/cred-leak', 'chore/sa-rotation']
assignees: ''
---

## Trigger

- [ ] gitleaks finding (working tree)
- [ ] trufflehog finding (history)
- [ ] PR-time `secrets-auditor` STOP
- [ ] Routine 90-day rotation
- [ ] Offboarding of `<person>`
- [ ] Other: _________

## Secret

- **SM name**: `<name>`
- **Bound env vars** (per `secrets.manifest.json`): `<list>`
- **Hot consumers** (Cloud Run services, scripts): `<list>`

## Rotation steps (Rule 12c)

- [ ] Identify current version: `gcloud secrets versions list <name> --project=ai-agents-go`
- [ ] Generate replacement value (or `gcloud iam service-accounts keys create` if SA key)
- [ ] Add new SM version: `gcloud secrets versions add <name> --data-file=...`
- [ ] Restart / redeploy all consumers so they pick up `:latest`
- [ ] Verify consumers are healthy: <command(s)>
- [ ] Destroy old SM version: `gcloud secrets versions destroy <OLD-VERSION>`
- [ ] If a SA key was leaked: `gcloud iam service-accounts keys delete <KEY-ID>`
- [ ] If in git history: `git filter-repo --invert-paths --path '<FILE>'` + force-push (record pre-purge SHA in BUILD_LOG.md)
- [ ] Audit downstream: `gh search code "<OLD-FINGERPRINT>" --owner eukrit`
- [ ] Update `SECURITY.md` incident log
- [ ] Update `COLLABORATORS.md` if offboarding-related

## Closure criteria

Close ONLY when all of the above are checked. Auto-enricher will NOT auto-close security/* issues.
