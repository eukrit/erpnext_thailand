#!/usr/bin/env bash
# check-hub-windows.sh -- find the two Windows-only hub defects that a Windows
# regeneration reproduces exactly, so the freshness hash cannot see them here
# and only Linux CI disagrees, as a bare "hub stale" (v7.8.9).
#
#   1. MSYS path conversion. Git Bash rewrites an argument or environment value
#      that looks like a POSIX path when it starts a native program. A generator
#      that hands a <title> to python as `HUB_RAW="$title"` turns
#      "/our-projects review" into "C:/Program Files/Git/our-projects review"
#      (gocorp1/leka-website#327).
#   2. CRLF. hub.exclude read from python's stdout keeps a \r on every pattern
#      but the last, so `[[ $p == $pat ]]` never matches and the excluded pages
#      are listed (eukrit/nubo-projects#73).
#
# The template's generate-hub-page.sh has neither defect (tests/generate-hub-
# page-test.sh pins both). A repo's own generator (.claude/own-generators.conf)
# may. Run from the project root, after regenerating the hub:
#
#   scripts/check-hub-windows.sh [hub.html ...]   default: docs/hub.html docs/hub.live.html
#
# Does nothing outside Git Bash (no cygpath), where neither defect occurs.
# HUB_CHECK_MSYS_ROOT=<root> forces the check anywhere, for tests.
# Exit: 0 clean or not Git Bash, 1 a defect found (each printed on stderr).
set -uo pipefail

root="${HUB_CHECK_MSYS_ROOT:-}"
if [ -z "$root" ]; then
  command -v cygpath >/dev/null 2>&1 || exit 0
  root=$(cygpath -m / 2>/dev/null || true)
fi
root=${root%/}        # cygpath -m / prints "C:/Program Files/Git/"

[ "$#" -gt 0 ] || set -- docs/hub.html docs/hub.live.html

# P<pattern> for each exclude pattern, C<path> for each extra_links target: a
# curated link may point at a page the scan excludes, and that is not a defect.
# Read the way the generator reads it (canonical hub.*, then the legacy flat keys).
excl=()
# First interpreter that actually RUNS -- `command -v python3` can land on the
# Windows Store App Execution Alias, which resolves on PATH but prints "Python
# was not found" and exits 49 without running anything. Probing by name only
# makes every caller believe it has an interpreter. See tests/python-probe-test.sh.
PY=""
for _py_c in python3 python py; do
  if "$_py_c" -c 'import json' >/dev/null 2>&1; then PY="$(command -v "$_py_c")"; break; fi
done
if [ -f hub.config.json ] && [ -n "$PY" ]; then
  while IFS= read -r -d '' x; do excl+=("$x"); done < <("$PY" - 2>/dev/null <<'PY' || true
import json, sys
try:
    d = json.load(open("hub.config.json", encoding="utf-8-sig"))
    hub = d.get("hub") or {}
    pats = hub["exclude"] if "exclude" in hub else d.get("exclude_globs") or []
    links = (hub["extra_links"] if "extra_links" in hub else d.get("extra_links")) or []
    curated = {str(l.get("path") or l.get("url") or "").lstrip("/") for l in links if isinstance(l, dict)}
except Exception:
    sys.exit(0)
out = ["P" + str(p) for p in pats if str(p).strip()] + ["C" + c for c in sorted(curated) if c]
sys.stdout.buffer.write(b"".join(v.replace("\r", "").encode("utf-8") + b"\0" for v in out))
PY
)
fi

rc=0
for h in "$@"; do
  [ -f "$h" ] || continue
  if [ -n "$root" ] && grep -qF ">$root/" "$h"; then
    echo "$h: a page title became '$root/...': the hub generator passed page text to python as an argument or env value, and Git Bash rewrote its leading '/'. Adopt the template's generate-hub-page.sh (it reads titles inside python), or pass the text on stdin." >&2
    rc=1
  fi
  [ "${#excl[@]}" -gt 0 ] || continue
  while IFS= read -r p; do
    curated=""
    for x in "${excl[@]}"; do [ "$x" = "C$p" ] && { curated=1; break; }; done
    [ -n "$curated" ] && continue
    for x in "${excl[@]}"; do
      [ "${x:0:1}" = P ] || continue
      # shellcheck disable=SC2053  # a glob match, as the generator's is_excluded does
      if [[ "$p" == ${x:1} ]]; then
        echo "$h: lists $p, which hub.exclude pattern '${x:1}' excludes: the hub generator kept a CR on each pattern it read from python (Windows CRLF). Adopt the template's generate-hub-page.sh, or strip \\r from the list." >&2
        rc=1
        break
      fi
    done
  done < <(grep -o '<code>[^<]*</code>' "$h" | sed 's#</\{0,1\}code>##g')
done
exit "$rc"
