#!/usr/bin/env bash
set -euo pipefail

function usage() {
  cat <<EOF2
Description:
    Run a scheduled job and, when it exits 0, record the time in seconds since the epoch
    in STAMP_FILE, so harness-doctor can tell when the job last succeeded. A failed job
    leaves the previous stamp and exits with its own status.

Usage:
    $0 <STAMP_FILE> <COMMAND> [ARGUMENTS...]

Options:
    --help, -h: print this
EOF2
}

function main() {
  case "${1-}" in
    --help | -h)
      usage
      exit 0
      ;;
  esac
  if (($# < 2)); then
    usage >&2
    exit 1
  fi
  local _stamp_file="$1"
  shift
  "$@"
  record_success "$_stamp_file"
}

# Readers see the old or the new stamp, never a partial one.
function record_success() {
  local _stamp_file="$1"
  local _temporary
  mkdir -p "$(dirname "$_stamp_file")"
  _temporary=$(mktemp "$_stamp_file.XXXXXX")
  date +%s >"$_temporary"
  mv -f "$_temporary" "$_stamp_file"
}

main "$@"
