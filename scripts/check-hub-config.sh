#!/usr/bin/env bash
# ============================================================================
# check-hub-config.sh — assert hub.config.json says only things the hub
#                       generator actually reads (Rule 13)
# ============================================================================
# Usage:  ./scripts/check-hub-config.sh [--strict] [CONFIG]
#         CONFIG defaults to hub.config.json, else hub.config.template.json.
#
# Why this exists
# ---------------
# hub.config.template.json declared live-hub settings under keys
# generate-hub-page.sh never parsed (`live.base_url`, `live.enabled`,
# `exclude_globs`, top-level `extra_links` instead of `LIVE_URL_BASE` +
# `hub.*`). Every project scaffolded by setup-v5.sh therefore resolved
# LIVE_URL_BASE="" and live.enabled=false: docs/hub.live.html was never
# generated and extra_links were dropped, no matter what the config said.
#
# It failed QUIET, which is the actual defect — the config looked correct and
# the generator exited 0. This check makes the same class of mistake loud.
#
# FAIL  = the config asked for something that will not happen (intent violated).
# WARN  = the config says something the generator does not act on, but nothing
#         was promised (a deprecated-but-honored spelling, an inert key).
#         --strict promotes warnings to failures.
#
# Exit: 0 clean (or warnings without --strict) · 1 findings · 2 missing dep
# ============================================================================
set -euo pipefail

STRICT=0
CONFIG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --strict) STRICT=1; shift ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) CONFIG="$1"; shift ;;
  esac
done

if [ -z "$CONFIG" ]; then
  if [ -f hub.config.json ]; then CONFIG=hub.config.json
  elif [ -f hub.config.template.json ]; then CONFIG=hub.config.template.json
  else
    echo "[hub-config] (no hub.config.json — skipping)" >&2
    exit 0
  fi
fi

# First interpreter that actually RUNS -- `command -v python3` can land on the
# Windows Store App Execution Alias, which resolves on PATH but prints "Python
# was not found" and exits 49 without running anything. Probing by name only
# makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
[ -n "$PY" ] || { echo "[hub-config] ERROR: no python on PATH" >&2; exit 2; }
export PYTHONIOENCODING=utf-8 PYTHONUTF8=1

HUB_CONFIG_PATH="$CONFIG" HUB_CONFIG_STRICT="$STRICT" "$PY" - <<'PY'
import json, os, sys

path = os.environ["HUB_CONFIG_PATH"]
strict = os.environ["HUB_CONFIG_STRICT"] == "1"
fails, warns = [], []

# utf-8-sig: six workspace configs carry a BOM. The generator swallows the
# resulting decode error and proceeds with an empty config, so a BOM alone used
# to silently disable every setting in the file.
try:
    with open(path, "rb") as fh:
        raw = fh.read()
    if raw.startswith(b"\xef\xbb\xbf"):
        warns.append("file has a UTF-8 BOM — strip it; some JSON readers reject it outright")
    cfg = json.loads(raw.decode("utf-8-sig"))
except Exception as e:
    print(f"[hub-config] FAIL {path}: not parseable as JSON — {e}", file=sys.stderr)
    sys.exit(1)

if not isinstance(cfg, dict):
    print(f"[hub-config] FAIL {path}: top level must be a JSON object", file=sys.stderr)
    sys.exit(1)

hub = cfg.get("hub") if isinstance(cfg.get("hub"), dict) else {}
legacy_live = cfg.get("live") if isinstance(cfg.get("live"), dict) else {}

# Keys generate-hub-page.sh reads under `hub`. Anything else there is inert:
# the `hub` namespace belongs to that script alone, so an unknown key is a
# setting the author believes is in effect and is not.
HUB_KNOWN = {"live", "exclude", "extra_links", "scan_extra_roots",
             "classification_overrides", "badges"}

# ---- 1. live hub: asked for, but can it be built? ---------------------------
# Spelling-independent on the WRITER side: whichever way the config says "yes",
# a resolved-empty base URL means no docs/hub.live.html will ever appear.
if isinstance(hub.get("live"), dict) and "enabled" in hub["live"]:
    enabled, src = bool(hub["live"]["enabled"]), "hub.live.enabled"
elif "enabled" in legacy_live:
    enabled, src = bool(legacy_live["enabled"]), "live.enabled"
else:
    enabled, src = False, None

base = str(cfg.get("LIVE_URL_BASE") or legacy_live.get("base_url") or "").strip()
if enabled and not base:
    fails.append(
        f"{src}=true but no live base URL resolves — set top-level "
        f'"LIVE_URL_BASE": "https://gateway.goco.bz/<project-id>". '
        "Without it the generator skips docs/hub.live.html entirely and still exits 0."
    )

# ---- 2. extra_links that would be silently dropped --------------------------
if "extra_links" in hub and isinstance(cfg.get("extra_links"), list) and cfg["extra_links"]:
    fails.append(
        "extra_links declared BOTH at hub.extra_links and top level — only "
        "hub.extra_links is read; the top-level list is dropped. Merge them."
    )

links = hub.get("extra_links") if "extra_links" in hub else cfg.get("extra_links")
for i, it in enumerate(links or []):
    if not isinstance(it, dict):
        fails.append(f"extra_links[{i}] is {type(it).__name__}, not an object — dropped")
        continue
    label = str(it.get("label") or it.get("title") or "").strip()
    url = str(it.get("url") or it.get("href") or it.get("path") or "").strip()
    if not label or not url:
        missing = " and ".join(
            m for m, ok in (("a label (`label`/`title`)", label), ("a url (`url`/`href`)", url)) if not ok
        )
        fails.append(
            f"extra_links[{i}] ({json.dumps(it)[:70]}…) has no {missing} — "
            "the generator drops it without a word"
        )

# ---- 3. legacy flat spellings — honored, but converge -----------------------
for key, canonical in (
    ("live.enabled", "hub.live.enabled"),
    ("live.base_url", "LIVE_URL_BASE (top level)"),
):
    leaf = key.split(".", 1)[1]
    if leaf in legacy_live:
        shadowed = (
            leaf == "enabled" and isinstance(hub.get("live"), dict) and "enabled" in hub["live"]
        ) or (leaf == "base_url" and cfg.get("LIVE_URL_BASE"))
        warns.append(
            f"`{key}` is the legacy spelling{' and is SHADOWED by the canonical key (dead weight — delete it)' if shadowed else ''}"
            f" — canonical is `{canonical}`"
        )
if "exclude_globs" in cfg:
    warns.append(
        "`exclude_globs` is the legacy spelling — canonical is `hub.exclude`"
        + (" (shadowed by it — dead weight)" if "exclude" in hub else "")
    )
if isinstance(cfg.get("extra_links"), list) and "extra_links" not in hub:
    warns.append("top-level `extra_links` is the legacy spelling — canonical is `hub.extra_links`")

if "badges" in cfg:
    warns.append(
        "top-level `badges` is not read — move it to `hub.badges`"
        + (" (shadowed by it — dead weight)" if "badges" in hub else "")
    )

# ---- 4. inert keys under `hub` ---------------------------------------------
for k in sorted(hub):
    # `_doc` and `$comment_*` are both established documentation conventions in
    # workspace configs — exempt, not inert.
    if k.startswith(("_", "$")) or k in HUB_KNOWN:
        continue
    warns.append(f"`hub.{k}` is not read by generate-hub-page.sh — it has no effect")

for f in fails:
    print(f"[hub-config] FAIL {f}", file=sys.stderr)
for w in warns:
    print(f"[hub-config] {'FAIL' if strict else 'warn'} {w}", file=sys.stderr)

if fails or (strict and warns):
    print(f"[hub-config] {path}: {len(fails)} failure(s), {len(warns)} warning(s)", file=sys.stderr)
    sys.exit(1)
print(f"[hub-config] {path}: OK ({len(warns)} warning(s))", file=sys.stderr)
PY
