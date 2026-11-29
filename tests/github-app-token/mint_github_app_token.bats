#!/usr/bin/env bats
# Executable specifications for minting the agents' GitHub App installation token into a gh config.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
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

function write_previous_hosts() {
  mkdir -p "$CONFIG_DIR"
  printf '%s\n' 'github.com:' '    users:' '        x-access-token:' \
    '            oauth_token: previous-token' '    git_protocol: https' \
    '    oauth_token: previous-token' '    user: x-access-token' >"$CONFIG_DIR/hosts.yml"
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
# Revoking the previous token
# ============================================================

@test "the previous token is revoked with itself once the new hosts.yml is in place" {
  write_previous_hosts
  export FAKE_HOSTS_SNAPSHOT="$BATS_TEST_TMPDIR/hosts-at-revoke"

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$FAKE_LOG_DIR/argv.3")" = "https://api.github.com/installation/token" ]
  grep -qxF -- "DELETE" "$FAKE_LOG_DIR/argv.3"
  grep -qxF "Authorization: Bearer previous-token" "$FAKE_LOG_DIR/stdin.3"
  grep -qF "oauth_token: fake-installation-token" "$FAKE_HOSTS_SNAPSHOT"
}

@test "the previous token stays off the command line and out of the output" {
  write_previous_hosts

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  run ! grep -qF previous-token "$FAKE_LOG_DIR/argv.3"
  [[ "$output$stderr" != *previous-token* ]]
}

@test "without a previous hosts.yml nothing is revoked" {
  "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ ! -e "$FAKE_LOG_DIR/argv.3" ]
}

@test "an already expired previous token is ignored quietly" {
  write_previous_hosts

  run --separate-stderr env FAKE_REVOKE_STATUS=401 "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "another revoke status is logged without any token, keeping the new hosts.yml" {
  write_previous_hosts

  run --separate-stderr env FAKE_REVOKE_STATUS=500 "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [[ "$stderr" == *"revoke"*"500"* ]]
  [[ "$stderr" != *previous-token* && "$stderr" != *fake-installation-token* ]]
  grep -qF "oauth_token: fake-installation-token" "$CONFIG_DIR/hosts.yml"
}

@test "an unreachable revoke endpoint is logged, keeping the new hosts.yml" {
  write_previous_hosts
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

@test "a failed request keeps the existing hosts.yml and its token" {
  write_previous_hosts
  cp "$CONFIG_DIR/hosts.yml" "$BATS_TEST_TMPDIR/before"
  export FAKE_FAIL_MINT=1

  run --separate-stderr "$SCRIPT" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  cmp "$CONFIG_DIR/hosts.yml" "$BATS_TEST_TMPDIR/before"
  [ -z "$(find "$CONFIG_DIR" -name 'hosts.yml.*')" ]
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
