#!/usr/bin/env bats
# Executable specifications for limiting the token to the installation's public repositories.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  setup_minting
}

# ============================================================
# --public-only: a token for the installation's public repositories only
# ============================================================

readonly TOKENS_URL="https://api.github.com/app/installations/42/access_tokens"
readonly REPOSITORIES_URL="https://api.github.com/installation/repositories?per_page=100"

function serve_one_page_of_repositories() {
  export FAKE_REPOSITORIES_PAGE_1='{"total_count":3,"repositories":[{"id":11,"private":false},{"id":12,"private":true},{"id":13,"private":false}]}'
}

function requests_to() {
  grep -lxF -- "$1" "$FAKE_LOG_DIR"/argv.* 2>/dev/null || true
}

# The bodies of token requests other than the temporary metadata=read one.
function target_token_requests() {
  local _request
  for _request in $(requests_to "$TOKENS_URL"); do
    sed -n '/^--data$/{n;p;}' "$_request" | jq -c 'select(. != {permissions: {metadata: "read"}})'
  done
}

function metadata_token_requests() {
  local _request
  for _request in $(requests_to "$TOKENS_URL"); do
    sed -n '/^--data$/{n;p;}' "$_request" | jq -c 'select(. == {permissions: {metadata: "read"}})'
  done
}

@test "public-only lists repositories with a temporary token limited to metadata read" {
  serve_one_page_of_repositories

  "$SCRIPT" --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(metadata_token_requests | wc -l)" -eq 1 ]
  local -r listing=$(requests_to "$REPOSITORIES_URL&page=1")
  [ -n "$listing" ]
  grep -qxF "Authorization: Bearer fake-metadata-token" "${listing/argv/stdin}"
}

@test "public-only requests the token for exactly the public repositories" {
  serve_one_page_of_repositories

  "$SCRIPT" --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(target_token_requests)" = '{"permissions":{"contents":"write","issues":"write"},"repository_ids":[11,13]}' ]
  grep -qF "oauth_token: fake-installation-token" "$CONFIG_DIR/hosts.yml"
}

@test "public-only collects public repositories from every page" {
  FAKE_REPOSITORIES_PAGE_1=$(jq -nc '{total_count: 101, repositories: [range(1; 101) | {id: ., private: (. % 2 == 0)}]}')
  export FAKE_REPOSITORIES_PAGE_1
  export FAKE_REPOSITORIES_PAGE_2='{"total_count":101,"repositories":[{"id":500,"private":false}]}'

  "$SCRIPT" --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(target_token_requests | jq -c .repository_ids)" = "$(jq -nc '[range(1; 100; 2)] + [500]')" ]
  [ -z "$(requests_to "$REPOSITORIES_URL&page=3")" ]
}

@test "public-only revokes the temporary metadata token" {
  serve_one_page_of_repositories

  run --separate-stderr "$SCRIPT" --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [ "$(revoke_requests | wc -l)" -eq 1 ]
  grep -qxF "Authorization: Bearer fake-metadata-token" "$(revoke_requests | sed 's/argv/stdin/')"
  [[ "$output$stderr" != *-token* ]]
}

@test "public-only with raw format writes the public-only token to the token file" {
  serve_one_page_of_repositories

  "$SCRIPT" --format raw --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(cat "$CONFIG_DIR/token")" = "fake-installation-token" ]
  [ "$(target_token_requests | jq -c .repository_ids)" = '[11,13]' ]
  [ ! -e "$CONFIG_DIR/hosts.yml" ]
}

@test "public-only fails closed without public repositories, keeping the token and minting nothing" {
  write_two_runs_of_raw_tokens
  export FAKE_REPOSITORIES_PAGE_1='{"total_count":1,"repositories":[{"id":12,"private":true}]}'

  run --separate-stderr "$SCRIPT" --format raw --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  [[ "$stderr" == *"public"* ]]
  [ -z "$(target_token_requests)" ]
  [ "$(cat "$CONFIG_DIR/token")" = "previous-token" ]
  [ "$(cat "$CONFIG_DIR/token.previous")" = "oldest-token" ]
}

@test "public-only fails closed when listing fails, still revoking the metadata token" {
  write_two_runs_of_raw_tokens
  export FAKE_FAIL_REPOSITORIES=1

  run --separate-stderr "$SCRIPT" --format raw --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  [ -z "$(target_token_requests)" ]
  [ "$(cat "$CONFIG_DIR/token")" = "previous-token" ]
  grep -qxF "Authorization: Bearer fake-metadata-token" "$(revoke_requests | sed 's/argv/stdin/')"
}

@test "public-only fails closed when a listing page has no repositories field" {
  write_two_runs_of_raw_tokens
  export FAKE_REPOSITORIES_PAGE_1='{"message":"Bad credentials"}'

  run --separate-stderr "$SCRIPT" --format raw --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  [ -z "$(target_token_requests)" ]
  [ "$(cat "$CONFIG_DIR/token")" = "previous-token" ]
}

@test "public-only fails closed when the metadata token cannot be minted" {
  write_two_runs_of_raw_tokens
  export FAKE_FAIL_METADATA_MINT=1

  run --separate-stderr "$SCRIPT" --format raw --public-only 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  [ -z "$(target_token_requests)" ]
  [ "$(cat "$CONFIG_DIR/token")" = "previous-token" ]
}
