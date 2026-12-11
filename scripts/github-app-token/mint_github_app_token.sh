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
readonly REPOSITORIES_PER_PAGE=100
# A repository name as GitHub allows it, without the owner.
readonly REPOSITORY_NAME_PATTERN='^[A-Za-z0-9._-]+$'
readonly METADATA_READ_REQUEST='{"permissions":{"metadata":"read"}}'

function usage() {
  cat <<EOF
Description:
    Mint a one-hour installation access token for a GitHub App, limited to the given
    permissions, and write it to TARGET_DIR. The App must have exactly one installation.
    TARGET_DIR is made private (0700), and the token file is replaced atomically with mode 0600;
    on any failure the current file stays. The replaced file is kept next to it, so a client
    started before the run keeps a valid token until the next run. Once the new file is in place,
    the token the kept file held, minted two runs ago, is revoked, so at most two stay live; a
    revoke failure is logged and does not fail the run. Nothing secret is printed.

Usage:
    $0 [OPTIONS] <APP_ID> <PRIVATE_KEY> <TARGET_DIR> <PERMISSION>=<ACCESS>...

    Example permission: contents=write

Environment:
    TOOLS_PATH: PATH for every external tool the script runs (required)

Options:
    --format gh|raw: how the token is written (default: gh)
        gh: as the gh login of TARGET_DIR in hosts.yml, keeping hosts.previous.yml. A missing
            config.yml is written with version "1" so gh skips its multi-account migration.
        raw: as the token and a newline in TARGET_DIR/token, keeping token.previous.
    --public-only: limit the token to the installation's public repositories. A temporary
        metadata=read token lists them and is revoked; a failed listing or no public repository
        fails the run instead of minting a token for every repository.
    --repository NAME: limit the token to the one repository NAME, given without its owner.
        It cannot be combined with --public-only.
    --help, -h: print this
EOF
}

function main() {
  local _format=gh
  local _is_public_only=false
  local _repository=""
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --help | -h)
        usage
        exit 0
        ;;
      --format)
        if [[ "${2:-}" != gh && "${2:-}" != raw ]]; then
          usage >&2
          exit 1
        fi
        _format="$2"
        shift 2
        ;;
      --public-only)
        _is_public_only=true
        shift
        ;;
      --repository)
        if [[ ! "${2:-}" =~ $REPOSITORY_NAME_PATTERN ]]; then
          usage >&2
          exit 1
        fi
        _repository="$2"
        shift 2
        ;;
      -*)
        usage >&2
        exit 1
        ;;
      *) break ;;
    esac
  done
  if [[ "$#" -lt 4 || ! "$1" =~ ^[1-9][0-9]*$ ]] || ! are_permissions "${@:4}" ||
    [[ "$_is_public_only" == true && -n "$_repository" ]]; then
    usage >&2
    exit 1
  fi
  local _app_id="$1"
  local _private_key="$2"
  local _target_dir="$3"
  local _request
  _request=$(permissions_request "${@:4}")
  if [[ -n "$_repository" ]]; then
    _request=$(limited_to_repository "$_request" "$_repository")
  fi

  local _jwt
  _jwt=$(app_jwt "$_app_id" "$_private_key")
  local _installation_id
  _installation_id=$(single_installation_id "$_jwt")
  if [[ "$_is_public_only" == true ]]; then
    local _repository_ids
    _repository_ids=$(public_repository_ids "$_jwt" "$_installation_id")
    _request=$(limited_to_repositories "$_request" "$_repository_ids")
  fi
  local _token
  _token=$(installation_token "$_jwt" "$_installation_id" "$_request")
  local _oldest_token _previous_token
  _oldest_token=$(stored_token "$_format" "$_target_dir/$(previous_file_name "$_format")")
  _previous_token=$(stored_token "$_format" "$_target_dir/$(current_file_name "$_format")")
  store_token "$_format" "$_target_dir" "$_token"
  if [[ -n "$_oldest_token" && "$_oldest_token" != "$_previous_token" && "$_oldest_token" != "$_token" ]]; then
    revoke_token "$_oldest_token" "the token from two runs ago"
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

function limited_to_repositories() {
  local _request="$1"
  local _repository_ids="$2"
  jq -c --arg ids "$_repository_ids" '. + {repository_ids: ($ids | split("\n") | map(tonumber))}' <<<"$_request"
}

function limited_to_repository() {
  local _request="$1"
  local _repository="$2"
  jq -c --arg name "$_repository" '. + {repositories: [$name]}' <<<"$_request"
}

# Listing repositories needs an installation token, so a metadata=read one is minted for it and
# revoked right after. Any failure, or no public repository, fails the run instead of falling back
# to a token for every repository.
function public_repository_ids() {
  local _jwt="$1"
  local _installation_id="$2"
  local _metadata_token
  _metadata_token=$(installation_token "$_jwt" "$_installation_id" "$METADATA_READ_REQUEST")
  local _ids
  local _is_listed=true
  _ids=$(public_repository_ids_visible_to "$_metadata_token") || _is_listed=false
  revoke_token "$_metadata_token" "the temporary metadata token"
  if [[ "$_is_listed" != true ]]; then
    echo "mint_github_app_token: could not list the installation repositories" >&2
    return 1
  fi
  if [[ -z "$_ids" ]]; then
    echo "mint_github_app_token: the installation has no public repository" >&2
    return 1
  fi
  printf '%s' "$_ids"
}

# Every failure returns explicitly, because the caller's || turns errexit off inside this function.
function public_repository_ids_visible_to() {
  local _token="$1"
  local _page=1
  local _repositories
  while true; do
    _repositories=$(
      github_api "$_token" GET "/installation/repositories?per_page=$REPOSITORIES_PER_PAGE&page=$_page" |
        jq -ce '.repositories | arrays'
    ) || return 1
    jq -r '.[] | select(.private == false) | .id' <<<"$_repositories" || return 1
    if (($(jq length <<<"$_repositories") < REPOSITORIES_PER_PAGE)); then
      return 0
    fi
    _page=$((_page + 1))
  done
}

# Each format keeps the file it replaces, so a client started before a run keeps a valid token.
function current_file_name() {
  local _format="$1"
  case "$_format" in
    gh) printf '%s' hosts.yml ;;
    raw) printf '%s' token ;;
  esac
}

function previous_file_name() {
  local _format="$1"
  case "$_format" in
    gh) printf '%s' hosts.previous.yml ;;
    raw) printf '%s' token.previous ;;
  esac
}

function stored_token() {
  local _format="$1"
  local _file="$2"
  [[ -f "$_file" ]] || return 0
  case "$_format" in
    gh) hosts_yml_token "$_file" ;;
    raw) raw_token "$_file" ;;
  esac
}

function hosts_yml_token() {
  local _hosts_file="$1"
  local _line
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    if [[ "$_line" =~ ^\ *oauth_token:\ (.+)$ ]]; then
      printf '%s' "${BASH_REMATCH[1]}"
      return 0
    fi
  done <"$_hosts_file"
}

function raw_token() {
  local _token_file="$1"
  local _token=""
  IFS= read -r _token <"$_token_file" || true
  printf '%s' "$_token"
}

# GitHub answers 204 on revoke and 401 when the token already expired; neither needs a log line.
function revoke_token() {
  local _token="$1"
  local _description="$2"
  local _status
  if ! _status=$(
    api_headers "$_token" |
      curl --silent --show-error --max-time 30 --request DELETE --header @- \
        --output /dev/null --write-out '%{http_code}' "$API_URL/installation/token"
  ); then
    echo "mint_github_app_token: could not reach GitHub to revoke $_description" >&2
    return 0
  fi
  if [[ "$_status" != "204" && "$_status" != "401" ]]; then
    echo "mint_github_app_token: failed to revoke $_description (HTTP $_status)" >&2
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

function store_token() {
  local _format="$1"
  local _target_dir="$2"
  local _token="$3"
  local _current_file
  _current_file="$_target_dir/$(current_file_name "$_format")"
  umask 077
  mkdir -p "$_target_dir"
  chmod 700 "$_target_dir"
  if [[ "$_format" == gh && ! -e "$_target_dir/config.yml" ]]; then
    printf 'version: "1"\n' >"$_target_dir/config.yml"
  fi
  if [[ -f "$_current_file" ]]; then
    replace_file "$_target_dir/$(previous_file_name "$_format")" <"$_current_file"
  fi
  token_file_content "$_format" "$_token" | replace_file "$_current_file"
}

function token_file_content() {
  local _format="$1"
  local _token="$2"
  case "$_format" in
    gh) hosts_yml "$_token" ;;
    raw) printf '%s\n' "$_token" ;;
  esac
}

# Readers see the old or the new file, never a partial one.
function replace_file() {
  local _file="$1"
  local _temporary
  _temporary=$(mktemp "$_file.XXXXXX")
  trap 'rm -f "$_temporary"' EXIT
  cat >"$_temporary"
  mv -f "$_temporary" "$_file"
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
