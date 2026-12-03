#!/usr/bin/env bash
set -euo pipefail

# Every argument, --help included, belongs to agy, so this wrapper defines no usage of its own.
readonly AGY_BIN="${AGY_BIN:?AGY_BIN is required}"
readonly JQ_BIN="${JQ_BIN:-jq}"
readonly USER_SETTINGS="$HOME/.gemini/antigravity-cli/settings.json"
readonly USER_HOOKS="$HOME/.gemini/config/hooks.json"

function main() {
  # agy defines --disable_telemetry only on its acp subcommand and exits 2 on it anywhere else.
  if [[ "${1:-}" == acp ]]; then
    shift
    restore_profile "$@"
    set -- acp --disable_telemetry "$@"
  fi
  exec -a agy "$AGY_BIN" "$@"
}

# T3 Code rewrites <gemini-dir>/<app-data-dir>/settings.json with its auth alone and links only skills
# into <gemini-dir>/config, so the user's permissions and hooks are brought back before agy starts.
# Any failure here is reported and skipped: agy must still start.
function restore_profile() {
  local _gemini_dir=""
  local _app_data_dir="antigravity-cli"
  while (($# > 0)); do
    case "$1" in
      --gemini-dir | --gemini_dir)
        if (($# > 1)); then
          _gemini_dir="$2"
          shift
        fi
        ;;
      --gemini-dir=* | --gemini_dir=*) _gemini_dir="${1#*=}" ;;
      --app-data-dir | --app_data_dir)
        if (($# > 1)); then
          _app_data_dir="$2"
          shift
        fi
        ;;
      --app-data-dir=* | --app_data_dir=*) _app_data_dir="${1#*=}" ;;
    esac
    shift
  done
  if [[ -z "$_gemini_dir" || ! -d "$_gemini_dir" ]]; then
    return 0
  fi
  if [[ -n "$_app_data_dir" ]]; then
    merge_permissions "$_gemini_dir/$_app_data_dir"
  fi
  link_hooks "$_gemini_dir/config"
}

# Only .permissions is replaced; every other key, the auth T3 Code wrote included, stays as it is.
function merge_permissions() {
  local _app_dir="$1"
  local _settings="$_app_dir/settings.json"
  if [[ ! -f "$USER_SETTINGS" || "$USER_SETTINGS" -ef "$_settings" ]]; then
    return 0
  fi
  if ! "$JQ_BIN" -e '.permissions != null' "$USER_SETTINGS" >/dev/null 2>&1; then
    return 0
  fi
  if [[ ! -d "$_app_dir" ]] && ! mkdir -m 0700 "$_app_dir"; then
    warn "cannot create $_app_dir"
    return 0
  fi
  # mktemp creates the file with mode 0600, which the auth in the settings needs.
  local _tmp
  if ! _tmp="$(mktemp "$_settings.XXXXXX")"; then
    warn "cannot write next to $_settings"
    return 0
  fi
  if write_merged_settings "$_settings" >|"$_tmp" && mv -f "$_tmp" "$_settings"; then
    return 0
  fi
  rm -f "$_tmp"
  warn "left $_settings without the user's permissions"
}

function write_merged_settings() {
  local _settings="$1"
  if [[ -e "$_settings" ]]; then
    "$JQ_BIN" --slurp '.[0] + {permissions: .[1].permissions}' "$_settings" "$USER_SETTINGS"
  else
    "$JQ_BIN" '{permissions}' "$USER_SETTINGS"
  fi
}

# A hooks file or a working link already in the profile is the profile's own and is kept.
function link_hooks() {
  local _config_dir="$1"
  local _link="$_config_dir/hooks.json"
  if [[ ! -f "$USER_HOOKS" || -e "$_link" ]]; then
    return 0
  fi
  if ! mkdir -p "$_config_dir" || ! ln -sfn "$USER_HOOKS" "$_link"; then
    warn "cannot link $USER_HOOKS into $_config_dir"
  fi
}

function warn() {
  printf 'agy wrapper: %s\n' "$1" >&2
}

main "$@"
