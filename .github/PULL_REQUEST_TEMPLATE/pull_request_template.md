## Summary

<!-- One or two sentences. What does this PR do and why? -->

## Type

- [ ] feat
- [ ] fix
- [ ] docs
- [ ] chore
- [ ] refactor
- [ ] test
- [ ] ci / build
- [ ] migration / breaking

## Checklist

- [ ] `BUILD_LOG.md` has a new dated entry matching this PR's scope
- [ ] `./scripts/verify.sh` is green
- [ ] No new credential files (gitleaks confirms)
- [ ] No raw `*.run.app` / `storage.googleapis.com` / `github.io` URLs in committed docs
- [ ] Hub regenerated if `docs/` changed (`./scripts/generate-hub-page.sh`)
- [ ] `architecture.html` regenerated if components/data-flow changed
- [ ] CODEOWNERS-protected paths approved (cloudbuild.yaml, Dockerfile, src/**/auth*, secrets.manifest.json)
- [ ] Tests added/updated where appropriate
- [ ] Non-trivial change: ran `/code-review` in a Claude Code session and addressed the findings

## Test plan

<!-- How was this verified? Local run? Cloud Build? Manual smoke? -->

## Related

<!-- Issue numbers, related PRs, design docs. Use full URLs. -->

## Rollback

<!-- If this breaks production, how do we roll back? -->
