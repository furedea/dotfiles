REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
export REPO_ROOT

# Wires a throwaway App key, a fake curl, and an empty target directory for each test.
# shellcheck disable=SC2034 # SCRIPT and PERMISSIONS are read by the .bats files.
function setup_minting() {
  SCRIPT="$REPO_ROOT/scripts/github-app-token/mint_github_app_token.sh"
  KEY="$BATS_TEST_TMPDIR/app.pem"
  CONFIG_DIR="$BATS_TEST_TMPDIR/gh"
  export FAKE_LOG_DIR="$BATS_TEST_TMPDIR/requests"
  mkdir -p "$FAKE_LOG_DIR"
  generate_app_key "$KEY"
  install_fake_curl "$BATS_TEST_TMPDIR/bin"
  # MINT_TOOLS_PATH lets a Nix check run the script with only the tools it is packaged with.
  export TOOLS_PATH="$BATS_TEST_TMPDIR/bin:${MINT_TOOLS_PATH:-$PATH}"
  export FAKE_CONFIG_DIR="$CONFIG_DIR"
  PERMISSIONS=(contents=write issues=write)
}

function revoke_requests() {
  grep -lxF DELETE "$FAKE_LOG_DIR"/argv.* 2>/dev/null || true
}

# The state after two earlier raw runs: the latest token in token, the one before in token.previous.
function write_two_runs_of_raw_tokens() {
  mkdir -p "$CONFIG_DIR"
  printf 'oldest-token\n' >"$CONFIG_DIR/token.previous"
  printf 'previous-token\n' >"$CONFIG_DIR/token"
}

# Throwaway App key, generated per test so no real key is ever read.
function generate_app_key() {
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$1" 2>/dev/null
}

# A curl stand-in that records each request and answers from FAKE_* variables.
# The revoke endpoint answers with only an HTTP status, as curl --write-out '%{http_code}' prints it.
# A token request for metadata=read alone gets FAKE_METADATA_TOKEN_RESPONSE, and repository page N
# answers FAKE_REPOSITORIES_PAGE_N, empty when unset. Each revoke copies FAKE_SNAPSHOT_SOURCE (hosts.yml by
# default) to FAKE_HOSTS_SNAPSHOT when that is set.
function install_fake_curl() {
  local _bin="$1"
  mkdir -p "$_bin"
  # The script under test runs it with TOOLS_PATH, so it brings its own bash and PATH.
  printf '#!%s\nexport PATH=%q\n' "$BASH" "$PATH" >"$_bin/curl"
  cat >>"$_bin/curl" <<'FAKE'
set -euo pipefail
request_number=$(($(find "$FAKE_LOG_DIR" -name 'argv.*' | wc -l) + 1))
printf '%s\n' "$@" >"$FAKE_LOG_DIR/argv.$request_number"
cat >"$FAKE_LOG_DIR/stdin.$request_number"
url="${*: -1}"
default_installations='[{"id":42,"account":{"id":7}}]'
default_token_response='{"token":"fake-installation-token","expires_at":"2030-01-01T00:00:00Z"}'
default_metadata_token_response='{"token":"fake-metadata-token","expires_at":"2030-01-01T00:00:00Z"}'
empty_repositories='{"total_count":0,"repositories":[]}'
case "$url" in
  */app/installations)
    [[ "${FAKE_FAIL_LIST:-0}" == "1" ]] && exit 22
    printf '%s' "${FAKE_INSTALLATIONS:-$default_installations}"
    ;;
  */app/installations/*/access_tokens)
    data=$(sed -n '/^--data$/{n;p;}' "$FAKE_LOG_DIR/argv.$request_number")
    if jq -e '. == {permissions: {metadata: "read"}}' <<<"$data" >/dev/null; then
      [[ "${FAKE_FAIL_METADATA_MINT:-0}" == "1" ]] && exit 22
      printf '%s' "${FAKE_METADATA_TOKEN_RESPONSE:-$default_metadata_token_response}"
      exit 0
    fi
    [[ "${FAKE_FAIL_MINT:-0}" == "1" ]] && exit 22
    printf '%s' "${FAKE_TOKEN_RESPONSE:-$default_token_response}"
    ;;
  */installation/repositories\?*)
    [[ "${FAKE_FAIL_REPOSITORIES:-0}" == "1" ]] && exit 22
    page_variable="FAKE_REPOSITORIES_PAGE_${url##*page=}"
    printf '%s' "${!page_variable:-$empty_repositories}"
    ;;
  */installation/token)
    if [[ -n "${FAKE_HOSTS_SNAPSHOT:-}" ]]; then
      cp "${FAKE_SNAPSHOT_SOURCE:-$FAKE_CONFIG_DIR/hosts.yml}" "$FAKE_HOSTS_SNAPSHOT"
    fi
    [[ "${FAKE_FAIL_REVOKE:-0}" == "1" ]] && exit 7
    printf '%s' "${FAKE_REVOKE_STATUS:-204}"
    ;;
  *) exit 6 ;;
esac
FAKE
  chmod +x "$_bin/curl"
}

function base64url_decode() {
  local _data="$1"
  _data="${_data//-/+}"
  _data="${_data//_//}"
  while ((${#_data} % 4)); do _data+="="; done
  printf '%s' "$_data" | openssl base64 -d -A
}

# GNU stat takes -c; BSD stat rejects it and takes -f, where GNU -f would report the file system.
function file_mode() {
  stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"
}
