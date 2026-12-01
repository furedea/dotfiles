REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
export REPO_ROOT

# Throwaway App key, generated per test so no real key is ever read.
function generate_app_key() {
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$1" 2>/dev/null
}

# A curl stand-in that records each request and answers from FAKE_* variables.
# The revoke endpoint answers with only an HTTP status, as curl --write-out '%{http_code}' prints it.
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
case "$url" in
  */app/installations)
    [[ "${FAKE_FAIL_LIST:-0}" == "1" ]] && exit 22
    printf '%s' "${FAKE_INSTALLATIONS:-$default_installations}"
    ;;
  */app/installations/*/access_tokens)
    [[ "${FAKE_FAIL_MINT:-0}" == "1" ]] && exit 22
    printf '%s' "${FAKE_TOKEN_RESPONSE:-$default_token_response}"
    ;;
  */installation/token)
    if [[ -n "${FAKE_HOSTS_SNAPSHOT:-}" ]]; then
      cp "$FAKE_CONFIG_DIR/hosts.yml" "$FAKE_HOSTS_SNAPSHOT"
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
