---
name: ponytail
description: Minimal-code discipline — before writing ANY code, walk the lazy-senior-dev ladder and justify why a simpler option (skip it, stdlib, native platform, an installed dependency, one line) does NOT suffice. Apply on every coding task in this repo. The best code is the code you never wrote. Vendored from DietrichGebert/ponytail; safety carve-outs are never cut.
---

# Ponytail — minimal-code discipline

A *pre-generation* discipline. Before you write code, prove the simpler option
doesn't work. This is the opposite end from `/simplify` and `/code-review`
(which clean up *after* the code exists) — Ponytail makes you write less in the
first place. The best code is the code you never wrote.

## The ladder — walk it top-down, stop at the first rung that works

```
1. Does this need to exist?   -> no:  skip it (YAGNI). Don't build for imagined futures.
2. Stdlib does it?            -> yes: use the standard library, not a new helper or dep.
3. Native platform feature?  -> yes: use it (the framework/runtime/Cloud service already does this).
4. Installed dependency?     -> yes: use a dep already in the lockfile before adding another.
5. One line?                 -> yes: write the one line, not an abstraction around it.
6. Only then                 -> write the minimum that works. No speculative options/flags/layers.
```

Before adding code, state (to yourself) which rung you stopped at and why the
ones above it don't apply. If you can't justify skipping rung 1, you're done —
don't write it.

## Never-cut safety carve-outs (these are NOT "extra code" to trim)

Minimalism applies to *features and abstractions*, never to safety. The ladder
must never be used to justify dropping any of:

- **Trust-boundary validation** — validate/sanitize every input crossing a
  trust boundary (user, network, file, env). Skipping this is a vulnerability,
  not a simplification.
- **Data-loss handling** — error handling on writes, migrations, deletes, and
  anything that can lose or corrupt user/customer data.
- **Security** — authn/authz checks, secret hygiene, least privilege. In this
  workspace that includes **Process Standards Rule 12**: error paths on
  user-facing surfaces echo sanitized summaries only; never raw request/response
  bodies, `os.environ`, or stringified auth objects. Ponytail does not relax Rule 12.
- **Accessibility** — semantic markup, labels, keyboard/contrast affordances on
  any UI.

If "the minimum that works" would skip one of these, it does not work. Write it.

## Scope

- Applies to code generation and edits in this repo. It changes *how much* you
  write, not *whether* you meet the project's correctness, security, and
  Process-Standards requirements.
- Optional companion plugin (global, third-party): see the "Minimal-code
  discipline (Ponytail)" note in `README.md` / `CLAUDE.md` for the
  `/plugin install` command and the `/ponytail-gain` scoreboard. The plugin is
  not required — this vendored skill is the auditable, repo-scoped copy.
