#!/usr/bin/env bash
set -euo pipefail
# A failed step inside $(...) must stop the script, not yield a partial JWT or token.
shopt -s inherit_errexit

# launchd runs with a minimal PATH, so every external tool comes from the caller-given TOOLS_PATH.
readonly TOOLS_PATH="${TOOLS_PATH:?TOOLS_PATH is required}"
export PATH="$TOOLS_PATH"

readonly API_URL="https://api.github.com"
readonly API_VERSION="2022-11-28"
# GitHub accepts an App JWT issued up to 60 seconds in the past and living at most 10 minutes.
readonly JWT_BACKDATE_SECS=60
readonly JWT_LIFETIME_SECS=540

function usage() {
  cat <<EOF
Description:
    Mint a one-hour installation access token for a GitHub App, limited to the given
    permissions, and write it as the gh login of CONFIG_DIR. The App must have exactly one
    installation. hosts.yml is replaced atomically with mode 0600; on any failure the current
    hosts.yml stays. Once the new one is in place, the token of the previous hosts.yml is revoked
    so only one stays live; a revoke failure is logged and does not fail the run. A missing
    config.yml is written with version "1" so gh skips its multi-account migration. Nothing
    secret is printed.

Usage:
    $0 <APP_ID> <PRIVATE_KEY> <CONFIG_DIR> <PERMISSION>=<ACCESS>...

    Example permission: contents=write

Environment:
    TOOLS_PATH: PATH for every external tool the script runs (required)

Options:
    --help, -h: print this
EOF
}

function main() {
  if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    usage
    exit 0
  fi
  if [[ "$#" -lt 4 || ! "$1" =~ ^[1-9][0-9]*$ ]] || ! are_permissions "${@:4}"; then
    usage >&2
    exit 1
  fi
  local _app_id="$1"
  local _private_key="$2"
  local _config_dir="$3"
  local _request
  _request=$(permissions_request "${@:4}")

  local _jwt
  _jwt=$(app_jwt "$_app_id" "$_private_key")
  local _installation_id
  _installation_id=$(single_installation_id "$_jwt")
  local _token
  _token=$(installation_token "$_jwt" "$_installation_id" "$_request")
  local _previous_token
  _previous_token=$(current_token "$_config_dir")
  write_gh_config "$_config_dir" "$_token"
  if [[ -n "$_previous_token" && "$_previous_token" != "$_token" ]]; then
    revoke_token "$_previous_token"
  fi
}

function are_permissions() {
  local _permission
  for _permission in "$@"; do
    [[ "$_permission" =~ ^[a-z_]+=(read|write|admin)$ ]] || return 1
  done
}

function permissions_request() {
  printf '%s\n' "$@" | jq -cRn '{permissions: [inputs | split("=") | {(.[0]): .[1]}] | add}'
}

function app_jwt() {
  local _app_id="$1"
  local _private_key="$2"
  local _now
  _now=$(date +%s)
  local _header _claims _signature
  _header=$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | base64url)
  _claims=$(
    printf '{"iat":%d,"exp":%d,"iss":"%s"}' \
      "$((_now - JWT_BACKDATE_SECS))" "$((_now + JWT_LIFETIME_SECS))" "$_app_id" | base64url
  )
  _signature=$(printf '%s' "$_header.$_claims" | openssl dgst -sha256 -sign "$_private_key" -binary | base64url)
  printf '%s' "$_header.$_claims.$_signature"
}

function base64url() {
  openssl base64 -A | tr '+/' '-_' | tr -d '='
}

function single_installation_id() {
  local _jwt="$1"
  local _ids
  _ids=$(github_api "$_jwt" GET /app/installations | jq -r '.[].id')
  local _count
  _count=$(grep -c . <<<"$_ids" || true)
  if [[ "$_count" -ne 1 ]]; then
    echo "mint_github_app_token: the GitHub App is installed $_count times; expected exactly one" >&2
    return 1
  fi
  printf '%s' "$_ids"
}

function installation_token() {
  local _jwt="$1"
  local _installation_id="$2"
  local _request="$3"
  local _token
  _token=$(
    github_api "$_jwt" POST "/app/installations/$_installation_id/access_tokens" --data "$_request" |
      jq -r '.token // empty'
  )
  if [[ -z "$_token" ]]; then
    echo "mint_github_app_token: GitHub returned no token for installation $_installation_id" >&2
    return 1
  fi
  printf '%s' "$_token"
}

function current_token() {
  local _config_dir="$1"
  local _line
  if [[ -f "$_config_dir/hosts.yml" ]]; then
    while IFS= read -r _line || [[ -n "$_line" ]]; do
      if [[ "$_line" =~ ^\ *oauth_token:\ (.+)$ ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
        return 0
      fi
    done <"$_config_dir/hosts.yml"
  fi
}

# GitHub answers 204 on revoke and 401 when the token already expired; neither needs a log line.
function revoke_token() {
  local _previous_token="$1"
  local _status
  if ! _status=$(
    api_headers "$_previous_token" |
      curl --silent --show-error --max-time 30 --request DELETE --header @- \
        --output /dev/null --write-out '%{http_code}' "$API_URL/installation/token"
  ); then
    echo "mint_github_app_token: could not reach GitHub to revoke the previous token" >&2
    return 0
  fi
  if [[ "$_status" != "204" && "$_status" != "401" ]]; then
    echo "mint_github_app_token: failed to revoke the previous token (HTTP $_status)" >&2
  fi
}

# Extra arguments go to curl before the URL, which stays last.
function github_api() {
  local _jwt="$1"
  local _method="$2"
  local _path="$3"
  api_headers "$_jwt" |
    curl --silent --show-error --fail --max-time 30 --request "$_method" --header @- "${@:4}" "$API_URL$_path"
}

# Headers go through standard input so no credential appears in the process list.
function api_headers() {
  local _credential="$1"
  printf '%s\n' \
    "Accept: application/vnd.github+json" \
    "Authorization: Bearer $_credential" \
    "X-GitHub-Api-Version: $API_VERSION" \
    "User-Agent: dotfiles-mint-github-app-token"
}

function write_gh_config() {
  local _config_dir="$1"
  local _token="$2"
  umask 077
  mkdir -p "$_config_dir"
  chmod 700 "$_config_dir"
  if [[ ! -e "$_config_dir/config.yml" ]]; then
    printf 'version: "1"\n' >"$_config_dir/config.yml"
  fi
  local _temporary
  _temporary=$(mktemp "$_config_dir/hosts.yml.XXXXXX")
  trap 'rm -f "$_temporary"' EXIT
  hosts_yml "$_token" >"$_temporary"
  mv -f "$_temporary" "$_config_dir/hosts.yml"
  trap - EXIT
}

function hosts_yml() {
  local _token="$1"
  cat <<EOF
github.com:
    users:
        x-access-token:
            oauth_token: $_token
    git_protocol: https
    oauth_token: $_token
    user: x-access-token
EOF
}

main "$@"
