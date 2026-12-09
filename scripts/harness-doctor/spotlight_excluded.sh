#!/usr/bin/env bash
set -euo pipefail

function usage() {
  cat <<EOF2
Description:
    Check that Spotlight indexes nothing under FOLDER, which the user keeps out through
    System Settings > Spotlight > Search Privacy. That list is SIP-protected, so this asks
    Spotlight instead of reading it. Exits 1 when Spotlight finds any item under FOLDER,
    when mdfind fails, or when it does not answer within TIMEOUT_SECS, which counts as indexed.

Usage:
    $0 <FOLDER> <TIMEOUT_SECS>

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
  if (($# != 2)); then
    usage >&2
    exit 1
  fi
  local -r _folder="$1"
  local -r _timeout_secs="$2"
  local -r _fix="add $_folder to System Settings > Spotlight > Search Privacy"
  local _count
  local _status=0
  _count=$(timeout "$_timeout_secs" mdfind -onlyin "$_folder" -count -name .) || _status=$?
  if ((_status == 124)); then
    echo "mdfind did not answer within $_timeout_secs s, so $_folder counts as indexed; $_fix" >&2
    exit 1
  fi
  if ((_status != 0)); then
    echo "mdfind exited with status $_status, so whether $_folder is indexed is unknown" >&2
    exit 1
  fi
  if [[ ! "$_count" =~ ^[0-9]+$ ]]; then
    echo "mdfind printed no count (${_count:-empty}), so whether $_folder is indexed is unknown" >&2
    exit 1
  fi
  if ((_count != 0)); then
    echo "Spotlight indexes $_count items under $_folder; $_fix" >&2
    exit 1
  fi
  echo "Spotlight indexes nothing under $_folder"
}

main "$@"
