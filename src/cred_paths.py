"""cred_paths.py — locate the workspace root and the credentials folder.

SOP rev7 (2026-06-08) moved the workspace off OneDrive to machine-local
``C:\\Claude Code\\<MACHINE>\\``, and the OneDrive tree was deleted 2026-07-07.
Every script that spelled the old absolute path out inline raised
``FileNotFoundError`` on first use. Resolve through here instead of hardcoding.

Two things live at the workspace root and are what callers actually want:

* every **sibling project** — ``vendors/``, ``leka-product-catalogs/``,
  ``shipping-automation/`` — reached with :func:`sibling_project`
* the retired ``Credentials Claude Code`` folder, reached with :func:`cred_file`
  / :func:`cred_path` for the few *user OAuth tokens* and *API-key text files*
  that ADC cannot replace

Resolution order:

1. ``GOCO_WORKSPACE_ROOT`` / ``WORKSPACE_ROOT`` (or ``GOCO_CRED_DIR`` /
   ``CREDENTIALS_FOLDER`` for the credentials folder) env override
2. walk up from this file for a folder that holds the sibling projects
3. the parent of this repo's own checkout — a project sits directly under the
   workspace root, so ``<repo>/..`` *is* that root
4. ``C:\\Claude Code\\<HOSTNAME>``, then every other machine-local root found
   under ``C:\\Claude Code\\``
5. the retired OneDrive mirror — last resort, for machines that never migrated

Deriving the root from our own location (2, 3) and probing for it (4) means no
machine's folder name is ever hardcoded, and it keeps working from a git
worktree (``<project>/.claude/worktrees/<name>/``), whose parent chain still
passes through the workspace root.

**Step 2 must not key off ``Credentials Claude Code`` alone, and that is the
whole reason this file exists in the template.** The original resolver did
exactly that, with one hardcoded machine folder behind it as a fallback. That
marker folder was then *retired* — secrets moved to GCP Secret Manager — so the
walk came up empty on every machine and every caller fell through to the single
hardcoded name. Downstream, ``sibling_project("vendors")`` raised
``FileNotFoundError`` naming another machine's path, for a file that was sitting
right there under this machine's workspace root. A resolver keyed on ONE marker
is a resolver that breaks silently the day that marker is deleted.

Usage::

    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from cred_paths import cred_file, sibling_project

    catalogue = sibling_project("vendors", "some-catalog", "parsed", "items.json")
    token = cred_file("token_gmail_settings.json")

Service-account credentials should go through ``google.auth.default()`` /
Secret Manager rather than this module — Rule 12b.
"""
from __future__ import annotations

import os
import platform
from pathlib import Path
from typing import Iterable

CRED_MARKER = "Credentials Claude Code"

_ENV_VARS = ("GOCO_CRED_DIR", "CREDENTIALS_FOLDER")
_WS_ENV_VARS = ("GOCO_WORKSPACE_ROOT", "WORKSPACE_ROOT")

# Where machine-local workspaces live — ``<base>/<MACHINE>/``. The *base* is
# stable across machines; the machine folder underneath it is probed, never
# spelled out.
_WS_BASES = (Path("C:/Claude Code"),)

# Long-lived siblings that only ever sit side-by-side at the workspace root.
# A folder holding any one of them is a workspace root. ``CRED_MARKER`` stays in
# the list for machines that still have it, but cannot be the only marker: it is
# retired and absent everywhere, which is exactly how the old walk came up empty.
_WS_MARKERS = (
    CRED_MARKER,
    "vendors",
    "leka-product-catalogs",
    "shipping-automation",
    "go-access-gateway",
    "accounting-automation",
)


def _dedup(paths: Iterable[Path]) -> list[Path]:
    """Order-preserving de-duplication, case-insensitive (Windows paths)."""
    seen: set[str] = set()
    out: list[Path] = []
    for path in paths:
        key = str(path).lower()
        if key not in seen:
            seen.add(key)
            out.append(path)
    return out


def _looks_like_workspace(path: Path) -> bool:
    return any((path / marker).is_dir() for marker in _WS_MARKERS)


def _repo_root() -> Path:
    """This project's own checkout root — ``<workspace>/<project>/``.

    ``.git`` is a directory in a plain clone and a file in a linked worktree, so
    both count. A worktree lives at ``<project>/.claude/worktrees/<name>/``, so
    climb back out of that nesting to land on the project itself either way.
    Without that climb the derived workspace root would come out as
    ``<project>/.claude/worktrees`` and every sibling lookup would miss.
    """
    here = Path(__file__).resolve()
    root = next(
        (q for q in here.parents if (q / ".git").exists()),
        here.parent.parent,  # src/ -> project, when .git is absent entirely
    )
    if root.parent.name == "worktrees" and root.parent.parent.name == ".claude":
        root = root.parent.parent.parent
    return root


def workspace_root_candidates() -> list[Path]:
    """Every plausible workspace root, most-likely first.

    The workspace root is the folder that contains every sibling project
    (``vendors/``, ``leka-product-catalogs/``, ``shipping-automation/``) — i.e.
    ``C:\\Claude Code\\<MACHINE>\\``. The machine name is resolved, never
    hardcoded: derived from our own location, then probed from the hostname and
    the machine-local base folder.
    """
    for var in _WS_ENV_VARS:
        val = os.environ.get(var)
        if val:
            return [Path(val)]

    found = [p for p in Path(__file__).resolve().parents if _looks_like_workspace(p)]

    # This repo sits directly under the workspace root, so its parent *is* that
    # root — the reliable derivation now that no marker folder is guaranteed.
    derived = _repo_root().parent
    if _looks_like_workspace(derived):
        found.append(derived)

    # Probe the machine-local roots: this machine's first, then any other.
    host = os.environ.get("COMPUTERNAME") or platform.node()
    for base in _WS_BASES:
        if host:
            found.append(base / host)
        if base.is_dir():
            found.extend(sorted(c for c in base.iterdir() if c.is_dir()))

    # Unvalidated last resort, so a checkout outside any known workspace still
    # names its own parent rather than some other machine's folder.
    found.append(derived)
    return _dedup(found)


def workspace_root() -> Path:
    """The first workspace root that exists."""
    candidates = workspace_root_candidates()
    for c in candidates:
        if c.is_dir():
            return c
    return candidates[0]


def sibling_project(*parts: str) -> Path:
    """Resolve a path inside a sibling project, e.g.
    ``sibling_project("vendors", "some-catalog")``.

    Prefer this over spelling out ``C:/Claude Code/<MACHINE>/...``. Hardcoding the
    machine name breaks on every *other* machine, and hardcoding the retired
    OneDrive root (deleted 2026-07-07) breaks on all of them. Returns the first
    candidate that exists, else the best-guess path, so callers that guard with
    ``.exists()`` still behave sensibly.
    """
    for base in workspace_root_candidates():
        hit = base.joinpath(*parts)
        if hit.exists():
            return hit
    return workspace_root().joinpath(*parts)


def cred_dir_candidates() -> list[Path]:
    """Every plausible credentials folder, most-likely first."""
    for var in _ENV_VARS:
        val = os.environ.get(var)
        if val:
            return [Path(val)]

    found = [root / CRED_MARKER for root in workspace_root_candidates()]
    # Retired OneDrive mirror (deleted 2026-07-07) — last resort only.
    found.append(Path.home() / "OneDrive/Documents/Claude Code" / CRED_MARKER)
    return _dedup(found)


def cred_dir() -> Path:
    """The first credentials folder that exists.

    Falls back to the first candidate so a caller that formats this into its own
    error message still names a sensible path rather than raising from here.
    """
    candidates = cred_dir_candidates()
    for c in candidates:
        if c.is_dir():
            return c
    return candidates[0]


def find_cred_file(*parts: str) -> Path | None:
    """Resolve a file inside the credentials folder, or ``None`` if absent.

    For callers that already treat a missing credential as "skip this step".
    """
    for base in cred_dir_candidates():
        hit = base.joinpath(*parts)
        if hit.exists():
            return hit
    return None


def cred_path(*parts: str) -> Path:
    """Resolve a credential path **without** requiring that it exist.

    Returns the first candidate that exists, else the path under the best-guess
    credentials folder. Use this for the ``if KEY.exists():`` / optional-credential
    sites, where a missing file means "skip this step" — :func:`cred_file` would
    raise at import instead.
    """
    hit = find_cred_file(*parts)
    return hit if hit is not None else cred_dir().joinpath(*parts)


def cred_file(*parts: str) -> Path:
    """Resolve a file inside the credentials folder, e.g.
    ``cred_file("token_gmail_settings.json")`` or
    ``cred_file("GCP Credentials", "gemini-api-key.txt")``.

    Raises ``FileNotFoundError`` naming every path tried, so a missing credential
    fails here with a useful message instead of at a later ``open()``.
    """
    hit = find_cred_file(*parts)
    if hit is not None:
        return hit
    tried = [str(b.joinpath(*parts)) for b in cred_dir_candidates()]
    raise FileNotFoundError(
        f"{'/'.join(parts)} not found in any credentials folder. "
        f"Tried: {', '.join(tried)}. Set GOCO_CRED_DIR to override."
    )


def maybe_set_adc() -> Path | None:
    """Point ``GOOGLE_APPLICATION_CREDENTIALS`` at the local SA key, if present.

    Replaces the ``SA_KEY = Path(<hardcoded>); if SA_KEY.exists(): os.environ[...]``
    block that gets copy-pasted across projects. Two behaviours worth keeping:

    * A ``GOOGLE_APPLICATION_CREDENTIALS`` that is *set but names a missing file*
      is dropped. That variable outranks every other ADC source, so one stale
      path breaks every google-cloud client in the process with
      ``DefaultCredentialsError`` even when good ADC exists.
    * Falling through to plain ADC is fine for Firestore/GCS/Vertex, but **not**
      for Sheets/Drive — user ADC returns ``ACCESS_TOKEN_SCOPE_INSUFFICIENT``
      there. Those callers need this SA key.

    Returns the key it selected, or ``None`` if it left the environment alone.
    """
    raw = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS", "")
    if raw:
        # A JSON blob (injected via --set-secrets) is content, not a path.
        if raw.lstrip().startswith("{") or Path(raw).exists():
            return None
        del os.environ["GOOGLE_APPLICATION_CREDENTIALS"]

    key = find_cred_file("GCP Credentials", "ai-agents-go-claude.json")
    if key is None:
        return None
    os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(key)
    return key
