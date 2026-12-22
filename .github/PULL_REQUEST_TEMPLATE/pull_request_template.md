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

## Fix (required for `fix:` PRs — workspace Rule 68)

<!-- Delete this section for other PR types. CI (check-fix-evidence.sh) reads these lines. -->

Symptom: <!-- the observed error or output, pasted -->
Root cause: <!-- file:line and the mechanism: "X does Y, so when Z, the output is W" -->
Why not caught: <!-- which check should have failed; the guard you added so it can't recur -->
Class sweep: <!-- the search you ran for other instances, and the count: "rg 'python3 ' -> 14 hits, all fixed" -->
Evidence: <!-- the test that is red on the base branch and green here, plus its output -->
<!-- If no test is possible, add a line:  no-test: <why, and how you verified instead> -->

## Checklist

- [ ] `BUILD_LOG.md` has a new dated entry matching this PR's scope
- [ ] `./scripts/verify.sh` is green
- [ ] No new credential files (gitleaks confirms)
- [ ] No raw `*.run.app` / `storage.googleapis.com` / `github.io` URLs in committed docs
- [ ] Hub regenerated if `docs/` changed (`./scripts/generate-hub-page.sh`)
- [ ] `architecture.html` regenerated if components/data-flow changed
- [ ] CODEOWNERS-protected paths approved (cloudbuild.yaml, Dockerfile, src/**/auth*, secrets.manifest.json)
- [ ] Tests added/updated where appropriate
- [ ] `fix:` PR: the new test fails on the base branch and passes here (`/rca` walks through it)
- [ ] Non-trivial change: ran `/code-review` in a Claude Code session and addressed the findings

## Test plan

<!-- How was this verified? Local run? Cloud Build? Manual smoke? -->

## Related

<!-- Issue numbers, related PRs, design docs. Use full URLs. -->

## Rollback

<!-- If this breaks production, how do we roll back? -->
