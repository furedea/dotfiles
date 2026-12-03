#!/usr/bin/env bats
# Executable specifications for minting the agents' GitHub App installation token into a gh config.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  setup_minting
}

function write_hosts() {
  local _file="$1"
  local _token="$2"
  mkdir -p "$CONFIG_DIR"
  printf '%s\n' 'github.com:' '    users:' '        x-access-token:' \
    "            oauth_token: $_token" '    git_protocol: https' \
    "    oauth_token: $_token" '    user: x-access-token' >"$CONFIG_DIR/$_file"
}

# The state after two earlier runs: the latest token in hosts.yml, the one before in hosts.previous.yml.
function write_two_runs_of_hosts() {
  write_hosts hosts.previous.yml oldest-token
  write_hosts hosts.yml previous-token
}

function run_minting_token() {
  FAKE_TOKEN_RESPONSE="{\"token\":\"$1\"}" "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"
}

function data_of_request() {
  sed -n '/^--data$/{n;p;}' "$FAKE_LOG_DIR/argv.$1"
}

function jwt_of_request() {
  sed -n 's/^Authorization: Bearer //p' "$FAKE_LOG_DIR/stdin.$1"
}

# ============================================================
# Minting
# ============================================================

@test "writes hosts.yml for gh with the installation token as x-access-token" {
  run "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [ "$(cat "$CONFIG_DIR/hosts.yml")" = "$(
    cat <<'YAML'
github.com:
    users:
        x-access-token:
            oauth_token: fake-installation-token
    git_protocol: https
    oauth_token: fake-installation-token
    user: x-access-token
YAML
  )" ]
}

@test "hosts.yml is readable by the owner only and the config directory is private" {
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(file_mode "$CONFIG_DIR/hosts.yml")" = "600" ]
  [ "$(file_mode "$CONFIG_DIR")" = "700" ]
}

@test "a missing config.yml is created with version 1 and an existing one is kept" {
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"
  [ "$(cat "$CONFIG_DIR/config.yml")" = 'version: "1"' ]

  printf 'version: "1"\neditor: vim\n' >"$CONFIG_DIR/config.yml"
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  grep -qxF 'editor: vim' "$CONFIG_DIR/config.yml"
}

@test "lists the App installations, then mints a token for the only one" {
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(tail -n 1 "$FAKE_LOG_DIR/argv.1")" = "https://api.github.com/app/installations" ]
  [ "$(tail -n 1 "$FAKE_LOG_DIR/argv.2")" = "https://api.github.com/app/installations/42/access_tokens" ]
  grep -qxF -- "POST" "$FAKE_LOG_DIR/argv.2"
}

@test "requests send the API headers and keep the JWT off the command line" {
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  for request in 1 2; do
    grep -qxF "Accept: application/vnd.github+json" "$FAKE_LOG_DIR/stdin.$request"
    grep -qxF "X-GitHub-Api-Version: 2022-11-28" "$FAKE_LOG_DIR/stdin.$request"
    [ -n "$(jwt_of_request "$request")" ]
    run ! grep -qF "$(jwt_of_request "$request")" "$FAKE_LOG_DIR/argv.$request"
  done
}

@test "the JWT is RS256, issued by the App for under ten minutes, and verifies with the App key" {
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"
  local -r now=$(date +%s)
  local -r jwt=$(jwt_of_request 1)
  local header claims signature
  IFS=. read -r header claims signature <<<"$jwt"

  [ "$(base64url_decode "$header" | jq -c .)" = '{"alg":"RS256","typ":"JWT"}' ]
  [ "$(base64url_decode "$claims" | jq -r .iss)" = "12345" ]
  local -r iat=$(base64url_decode "$claims" | jq .iat)
  local -r exp=$(base64url_decode "$claims" | jq .exp)
  ((iat <= now && now - iat <= 120))
  ((exp > now && exp - iat <= 600))
  openssl pkey -in "$KEY" -pubout -out "$BATS_TEST_TMPDIR/app.pub"
  base64url_decode "$signature" >"$BATS_TEST_TMPDIR/signature"
  printf '%s' "$header.$claims" |
    openssl dgst -sha256 -verify "$BATS_TEST_TMPDIR/app.pub" -signature "$BATS_TEST_TMPDIR/signature"
}

@test "the token never reaches standard output or standard error" {
  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [[ "$output$stderr" != *fake-installation-token* ]]
}

@test "the token is requested with only the given permissions" {
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" contents=write issues=write metadata=read

  [ "$(data_of_request 2 | jq -c .)" = '{"permissions":{"contents":"write","issues":"write","metadata":"read"}}' ]
}

@test "a malformed permission fails with usage before any request" {
  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" contents

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
  [ ! -e "$FAKE_LOG_DIR/argv.1" ]
}

# ============================================================
# Revoking the token from two runs ago
# ============================================================

@test "the first and second runs revoke nothing and the third revokes the first token" {
  run_minting_token token-1
  [ -z "$(revoke_requests)" ]

  run_minting_token token-2
  [ -z "$(revoke_requests)" ]

  export FAKE_HOSTS_SNAPSHOT="$BATS_TEST_TMPDIR/hosts-at-revoke"
  run_minting_token token-3
  [ "$(revoke_requests)" = "$FAKE_LOG_DIR/argv.7" ]
  [ "$(tail -n 1 "$FAKE_LOG_DIR/argv.7")" = "https://api.github.com/installation/token" ]
  grep -qxF "Authorization: Bearer token-1" "$FAKE_LOG_DIR/stdin.7"
  grep -qF "oauth_token: token-3" "$FAKE_HOSTS_SNAPSHOT"
}

@test "each run keeps the token it replaces in a private hosts.previous.yml" {
  write_two_runs_of_hosts

  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  grep -qF "oauth_token: previous-token" "$CONFIG_DIR/hosts.previous.yml"
  run ! grep -qF oldest-token "$CONFIG_DIR/hosts.previous.yml"
  [ "$(file_mode "$CONFIG_DIR/hosts.previous.yml")" = "600" ]
  [ -z "$(find "$CONFIG_DIR" -name 'hosts*.yml.*')" ]
}

@test "the token being replaced stays valid" {
  write_two_runs_of_hosts

  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  run ! grep -qF previous-token "$FAKE_LOG_DIR/stdin.3"
}

@test "the revoked token stays off the command line and out of the output" {
  write_two_runs_of_hosts

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  grep -qxF "Authorization: Bearer oldest-token" "$FAKE_LOG_DIR/stdin.3"
  run ! grep -qF oldest-token "$FAKE_LOG_DIR/argv.3"
  [[ "$output$stderr" != *oldest-token* ]]
}

@test "an already expired token is ignored quietly" {
  write_two_runs_of_hosts

  run --separate-stderr env FAKE_REVOKE_STATUS=401 "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "another revoke status is logged without any token, keeping the new hosts.yml" {
  write_two_runs_of_hosts

  run --separate-stderr env FAKE_REVOKE_STATUS=500 "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [[ "$stderr" == *"revoke"*"500"* ]]
  [[ "$stderr" != *-token* ]]
  grep -qF "oauth_token: fake-installation-token" "$CONFIG_DIR/hosts.yml"
}

@test "an unreachable revoke endpoint is logged, keeping the new hosts.yml" {
  write_two_runs_of_hosts
  export FAKE_FAIL_REVOKE=1

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [[ "$stderr" == *"revoke"* ]]
  grep -qF "oauth_token: fake-installation-token" "$CONFIG_DIR/hosts.yml"
}

# ============================================================
# Failures leave the current token in place
# ============================================================

@test "several installations fail without writing hosts.yml" {
  export FAKE_INSTALLATIONS='[{"id":42},{"id":43}]'

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"installed 2 times"* ]]
  [ ! -e "$CONFIG_DIR/hosts.yml" ]
  [ ! -e "$FAKE_LOG_DIR/argv.2" ]
}

@test "a failed request keeps both hosts files and revokes nothing" {
  write_two_runs_of_hosts
  cp "$CONFIG_DIR/hosts.yml" "$BATS_TEST_TMPDIR/before"
  cp "$CONFIG_DIR/hosts.previous.yml" "$BATS_TEST_TMPDIR/previous-before"
  export FAKE_FAIL_MINT=1

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  cmp "$CONFIG_DIR/hosts.yml" "$BATS_TEST_TMPDIR/before"
  cmp "$CONFIG_DIR/hosts.previous.yml" "$BATS_TEST_TMPDIR/previous-before"
  [ -z "$(find "$CONFIG_DIR" -name 'hosts*.yml.*')" ]
  [ ! -e "$FAKE_LOG_DIR/argv.3" ]
}

@test "a response without a token keeps the existing hosts.yml" {
  mkdir -p "$CONFIG_DIR"
  printf 'previous\n' >"$CONFIG_DIR/hosts.yml"
  export FAKE_TOKEN_RESPONSE='{"message":"Bad credentials"}'

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 1 ]
  [ "$(cat "$CONFIG_DIR/hosts.yml")" = "previous" ]
}

@test "an unreadable key fails before any request" {
  run --separate-stderr "$SCRIPT" 12345 "$BATS_TEST_TMPDIR/missing.pem" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  [ ! -e "$FAKE_LOG_DIR/argv.1" ]
  [ ! -e "$CONFIG_DIR/hosts.yml" ]
}

@test "a non-numeric App ID fails with usage" {
  run --separate-stderr "$SCRIPT" app "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
}

@test "missing permissions fail with usage, so a token never gets every App permission" {
  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR"

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
}

# ============================================================
# Options
# ============================================================

@test "an explicit gh format writes hosts.yml as the default does" {
  "$SCRIPT" --format gh 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  grep -qF "oauth_token: fake-installation-token" "$CONFIG_DIR/hosts.yml"
  [ ! -e "$CONFIG_DIR/token" ]
}

@test "an unknown format fails with usage before any request" {
  run --separate-stderr "$SCRIPT" --format yaml 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
  [ ! -e "$FAKE_LOG_DIR/argv.1" ]
}

@test "a format option without a value fails with usage" {
  run --separate-stderr "$SCRIPT" --format

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
}

@test "an unknown option fails with usage before any request" {
  run --separate-stderr "$SCRIPT" --scope all 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
  [ ! -e "$FAKE_LOG_DIR/argv.1" ]
}
