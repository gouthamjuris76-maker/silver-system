#!/usr/bin/env bash
# =============================================================================
# Code Secure Escrow - Production Fingerprint Script            version 1.0
#
# READ-ONLY. Computes a SHA-256 fingerprint of every application file in a
# deployed directory and records the runtime versions on this server.
# It does not read databases, does not change any file, does not send data
# anywhere. Its only output is one manifest file in the output directory.
#
# Usage:
#   ./csv_fingerprint.sh -c <component> -d <deployed_app_dir> [-o <out_dir>] [-x <exclude_file>]
# Example:
#   ./csv_fingerprint.sh -c audit360-web-rails -d /var/www/audit360/current -o /tmp
# =============================================================================
set -euo pipefail
export LC_ALL=C

COMPONENT=""; APPDIR=""; OUTDIR="/tmp"; EXCLUDE_FILE=""
while getopts "c:d:o:x:" opt; do
  case $opt in
    c) COMPONENT="$OPTARG" ;; d) APPDIR="$OPTARG" ;;
    o) OUTDIR="$OPTARG" ;;   x) EXCLUDE_FILE="$OPTARG" ;;
    *) echo "usage: $0 -c component -d app_dir [-o out_dir] [-x exclude_file]"; exit 2 ;;
  esac
done
[[ -n "$COMPONENT" && -n "$APPDIR" ]] || { echo "usage: $0 -c component -d app_dir [-o out_dir] [-x exclude_file]"; exit 2; }
[[ -d "$APPDIR" ]] || { echo "ERROR: $APPDIR is not a directory"; exit 1; }
APPDIR="$(cd "$APPDIR" && pwd -P)"   # resolve symlinks such as 'current'

# Files that legitimately differ between escrow and production, or are secrets.
# These are NEVER fingerprinted. Extra patterns may be agreed and passed with -x.
DEFAULT_EXCLUDES=(
  './.git' './log' './logs' './tmp' './temp' './storage' './node_modules'
  './vendor/bundle' './.bundle' './coverage' './__pycache__' './.venv' './venv'
  './config/master.key' './config/credentials/*.key' './.env' './.env.*'
  '*.log' '*.pid' '*.sock' '*.pyc'
)
EXCLUDES=("${DEFAULT_EXCLUDES[@]}")
if [[ -n "$EXCLUDE_FILE" ]]; then
  while IFS= read -r line; do [[ -n "$line" && "${line:0:1}" != "#" ]] && EXCLUDES+=("$line"); done < "$EXCLUDE_FILE"
fi

TS="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$OUTDIR/csv-fingerprint-${COMPONENT}-$(hostname -s 2>/dev/null || hostname)-${TS}.txt"

# Build the find expression: prune excluded directories, skip excluded files.
FIND_ARGS=( . )
PRUNE=( '(' )
first=1
for p in "${EXCLUDES[@]}"; do
  [[ $first -eq 1 ]] && first=0 || PRUNE+=( -o )
  if [[ "$p" == ./* ]]; then PRUNE+=( -path "$p" ); else PRUNE+=( -name "$p" ); fi
done
PRUNE+=( ')' )
FIND_ARGS+=( "${PRUNE[@]}" -prune -o -type f -print0 )

ver() { command -v "$1" >/dev/null 2>&1 && { "$@" 2>&1 | head -1; } || echo "not installed"; }

{
  echo "# CODE SECURE ESCROW - PRODUCTION FINGERPRINT MANIFEST v1.0"
  echo "# component:   $COMPONENT"
  echo "# host:        $(hostname 2>/dev/null)"
  echo "# app_dir:     $APPDIR"
  echo "# utc_time:    $TS"
  echo "# run_by:      $(id -un 2>/dev/null)"
  echo "# os:          $(uname -srm)"
  echo "# ruby:        $(ver ruby -v)"
  echo "# bundler:     $(ver bundle -v)"
  echo "# node:        $(ver node -v)"
  echo "# python:      $(ver python3 --version)"
  echo "# dotnet:      $(ver dotnet --list-runtimes)"
  echo "# passenger:   $(ver passenger -v)"
  echo "# nginx:       $(ver nginx -v)"
  echo "# redis:       $(ver redis-server -v)"
  echo "# postgres:    $(ver psql --version)"
  echo "# excluded:    ${EXCLUDES[*]}"
  echo "# format:      sha256<two spaces>relative_path   (sorted by path)"
  echo "#"
  cd "$APPDIR"
  find "${FIND_ARGS[@]}" | sort -z | xargs -0 -r sha256sum
} > "$OUT"

COUNT=$(grep -vc '^#' "$OUT" || true)
SEAL=$(sha256sum "$OUT" | cut -d' ' -f1)
echo "Files fingerprinted : $COUNT"
echo "Manifest            : $OUT"
echo "Manifest SHA-256    : $SEAL"
echo "Read this SHA-256 aloud on the recorded session, then upload the manifest to the Escrow Platform."
