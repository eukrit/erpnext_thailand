# erpnext_thailand — Changelog

**This project's history is in [`BUILD_LOG.md`](BUILD_LOG.md). Do not append here.**

Rule 2 makes `BUILD_LOG.md` the log, and the tooling agrees: both
`scripts/generate-build-summary.sh` and `scripts/changelog-version.sh` read `BUILD_LOG.md`
whenever it exists, and it always exists in a scaffolded repo. An entry added to this file
would be read by nothing — it would not reach `docs/build-summary.html`, and
`verify.sh` would not see it when it checks that this branch declares a version.

This file is kept only as a signpost for anyone who looks for a `CHANGELOG.md` by habit.
Deleting it instead is fine.
