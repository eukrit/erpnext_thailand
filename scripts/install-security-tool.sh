#!/usr/bin/env bash
# install-security-tool.sh — download a pinned scanner, verify its sha256, install it.
#
# Usage: scripts/install-security-tool.sh <gitleaks|trufflehog|trivy|actionlint|zizmor> [dest-dir]
#        dest-dir defaults to /usr/local/bin (sudo is used if it is not writable).
#
# Versions and hashes come from .github/security-tools.env and nowhere else.
# A hash mismatch, a missing pin or a failed download exits non-zero BEFORE
# anything is extracted, so a job can never go on to run an unverified binary.
# Linux x86_64 only: this is for CI runners and the Cloud Build scan step.
#
# A release asset that will not serve is not a reason for a red security check.
# On 2026-11-08 github.com answered 504 for every aquasecurity/trivy release
# asset, on two versions, while both the release and the asset existed — and it
# blocked a merge for hours. So the download falls back to the GitHub API's own
# asset endpoint, which serves the identical bytes from a different host. That
# is safe because the sha256 is pinned in this repo either way: a second source
# cannot weaken the check, it can only answer when the first will not.
#
# Anonymous traffic is what GitHub throttles first. On 2026-11-09 (~07:30Z,
# "Increased timeouts due to surge in anonymous users") the anonymous
# release URLs for trufflehog and trivy returned 504 and gitleaks returned a
# body that was not a tarball, and every required `verify` check failed in
# its install step. So when GH_TOKEN or GITHUB_TOKEN is set (the workflows
# pass `github.token`), the authenticated API endpoint is tried FIRST and the
# anonymous URL is the fallback. With no token (a local run, the Cloud Build
# scan step) the order is the v7.2.2 one: anonymous URL, then anonymous API.
# Each source is tried in turn until one serves bytes that match the pin, so
# a throttle page served with a 200 moves on to the next source instead of
# failing the job. Every request retries all errors (504s included) with
# curl's exponential backoff, capped per request.
#
# Env overrides (tests): SECURITY_TOOLS_ENV (pin file), CURL (download command).
# Token: GH_TOKEN, else GITHUB_TOKEN. It is handed to curl on stdin, never in
# argv, and curl does not forward it when the API redirects to the asset host.
set -euo pipefail

TOOL="${1:?usage: install-security-tool.sh <tool> [dest-dir]}"
DEST="${2:-/usr/local/bin}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PINS="${SECURITY_TOOLS_ENV:-$ROOT/.github/security-tools.env}"
CURL="${CURL:-curl}"

[ -f "$PINS" ] || { echo "[install-security-tool] pin file not found: $PINS" >&2; exit 1; }
# shellcheck disable=SC1090
. "$PINS"

# REPO and ASSET are split out of the URL so the fallback names the same asset
# the direct download does, from one source.
case "$TOOL" in
  gitleaks)   V="${GITLEAKS_VERSION:-}";   H="${GITLEAKS_SHA256:-}"
              REPO=gitleaks/gitleaks;          ASSET="gitleaks_${V}_linux_x64.tar.gz" ;;
  trufflehog) V="${TRUFFLEHOG_VERSION:-}"; H="${TRUFFLEHOG_SHA256:-}"
              REPO=trufflesecurity/trufflehog; ASSET="trufflehog_${V}_linux_amd64.tar.gz" ;;
  trivy)      V="${TRIVY_VERSION:-}";      H="${TRIVY_SHA256:-}"
              REPO=aquasecurity/trivy;         ASSET="trivy_${V}_Linux-64bit.tar.gz" ;;
  actionlint) V="${ACTIONLINT_VERSION:-}"; H="${ACTIONLINT_SHA256:-}"
              REPO=rhysd/actionlint;           ASSET="actionlint_${V}_linux_amd64.tar.gz" ;;
  zizmor)     V="${ZIZMOR_VERSION:-}";     H="${ZIZMOR_SHA256:-}"
              REPO=zizmorcore/zizmor;          ASSET="zizmor-x86_64-unknown-linux-gnu.tar.gz" ;;
  *) echo "[install-security-tool] unknown tool: $TOOL" >&2; exit 2 ;;
esac
TAG="v${V}"
URL="https://github.com/$REPO/releases/download/$TAG/$ASSET"
API="https://api.github.com/repos/$REPO/releases"

if [ -z "$V" ] || ! printf '%s' "$H" | grep -qxE '[0-9a-f]{64}'; then
  echo "[install-security-tool] $TOOL has no version or no valid sha256 in $PINS" >&2
  exit 1
fi

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"

# api <0|1> <curl args...> — an API request, with the token when $1 is 1. The
# header goes in on stdin (-H @-) so the token is never in argv or a trace.
api() {
  if [ "$1" = 1 ]; then
    shift
    "$CURL" -H @- "$@" <<<"Authorization: Bearer $TOKEN"
  else
    shift
    "$CURL" "$@"
  fi
}

# No jq and no python here: the Cloud Build scan step runs on cloud-sdk:slim,
# which has neither. The API pretty-prints, so whitespace goes first — matching
# `"name":"…"` against the raw body finds nothing, which is a fallback that
# silently never fires. Splitting the asset array on `},{` is then safe for this
# payload, because the only nested object in an asset is `uploader`, which is
# followed by `,"` and never by `,{`; it is deleted first, so the `"id"` that
# survives is the asset's own, whatever order the API prints its keys in. A wrong
# id would still be caught by the sha256 check below, never installed.
asset_id() {  # asset_id <0|1: with token>
  api "$1" -fsSL "${RETRY[@]}" "$API/tags/$TAG" \
    | tr -d ' \t\r\n' | sed 's/},{/}\n{/g' \
    | grep -F "\"name\":\"$ASSET\"" \
    | sed 's/"uploader":{[^}]*}//' \
    | grep -oE '"id":[0-9]+' | head -1 | cut -d: -f2
}

from_api() {  # from_api <0|1: with token> <out-file>
  local id
  id="$(asset_id "$1" || true)"
  if [ -z "$id" ]; then
    echo "[install-security-tool] no asset named $ASSET in $REPO $TAG from the API" >&2
    return 1
  fi
  api "$1" -fsSL "${RETRY[@]}" -H 'Accept: application/octet-stream' -o "$2" "$API/assets/$id"
}

if [ -n "$TOKEN" ]; then SOURCES=(api-token release); else SOURCES=(release api); fi
describe() {
  case "$1" in
    cache)     echo "the verified tool cache ($CACHE_FILE)" ;;
    api-token) echo "the GitHub API (authenticated)" ;;
    api)       echo "the GitHub API (anonymous)" ;;
    release)   echo "the release download URL (anonymous)" ;;
  esac
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PKG="$TMP/pkg.tar.gz"
VIA=""; MISMATCH=0
CACHE_DIR="${GOCO_TOOL_CACHE_DIR:-}"
CACHE_FILE=""
if [ -n "$CACHE_DIR" ]; then
  CACHE_FILE="$CACHE_DIR/${TOOL}_${V}_${ASSET}"
  if [ -f "$CACHE_FILE" ]; then
    GOT="$(sha256sum "$CACHE_FILE" | cut -d' ' -f1)"
    if [ "$GOT" = "$H" ]; then
      cp "$CACHE_FILE" "$PKG"
      VIA="cache"
    else
      echo "[install-security-tool] CHECKSUM MISMATCH in cache for $TOOL $V ($CACHE_FILE) — evicting" >&2
      rm -f "$CACHE_FILE"
    fi
  fi
fi

if [ -z "$VIA" ]; then
  # Shared by every network request. Probed only on cache miss.
  RETRY=(--retry 5 --retry-max-time 60 --connect-timeout 20 --speed-limit 1024 --speed-time 30)
  "$CURL" --retry-all-errors --version >/dev/null 2>&1 && RETRY+=(--retry-all-errors)
  for src in "${SOURCES[@]}"; do
    rm -f "$PKG"
    case "$src" in
      api-token) from_api 1 "$PKG" ;;
      api)       from_api 0 "$PKG" ;;
      release)   "$CURL" -fsSL "${RETRY[@]}" -o "$PKG" "$URL" ;;
    esac || { echo "[install-security-tool] $(describe "$src") would not serve $ASSET" >&2; continue; }
    GOT="$(sha256sum "$PKG" | cut -d' ' -f1)"
    if [ "$GOT" = "$H" ]; then
      VIA="$src"
      if [ -n "$CACHE_DIR" ]; then
        mkdir -p "$CACHE_DIR" 2>/dev/null || true
        if cp "$PKG" "${CACHE_FILE}.tmp.$$" 2>/dev/null; then
          mv -f "${CACHE_FILE}.tmp.$$" "$CACHE_FILE" 2>/dev/null || rm -f "${CACHE_FILE}.tmp.$$"
        fi
      fi
      break
    fi
    MISMATCH=1
    echo "[install-security-tool] CHECKSUM MISMATCH for $TOOL $V from $(describe "$src")" >&2
    echo "  expected $H" >&2
    echo "  got      $GOT" >&2
  done
fi
if [ -z "$VIA" ]; then
  if [ "$MISMATCH" = 1 ]; then
    echo "[install-security-tool] refusing $TOOL $V: no source served bytes matching the pin" >&2
  else
    echo "[install-security-tool] download failed: $TOOL $V from every source ($URL)" >&2
  fi
  exit 1
fi
tar -xzf "$PKG" -C "$TMP" "$TOOL"
if [ -w "$DEST" ]; then
  install -m 0755 "$TMP/$TOOL" "$DEST/$TOOL"
else
  sudo install -m 0755 "$TMP/$TOOL" "$DEST/$TOOL"
fi
echo "[install-security-tool] $TOOL $V verified (sha256 $H) via $(describe "$VIA") -> $DEST/$TOOL"
