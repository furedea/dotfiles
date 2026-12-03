REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
export REPO_ROOT

# The stub stands in for the real agy and prints each argument it receives on its own line.
function create_agy_stub() {
  /bin/cat >|"$AGY_STUB" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@"
EOS
  chmod 0700 "$AGY_STUB"
}

# The user's own agy settings, as furedea/agent-config deploys them under the real HOME.
function create_user_settings() {
  mkdir -p "$FAKE_HOME/.gemini/antigravity-cli"
  printf '%s\n' "$1" >|"$FAKE_HOME/.gemini/antigravity-cli/settings.json"
}

function create_user_hooks() {
  mkdir -p "$FAKE_HOME/.gemini/config"
  printf '%s\n' '{"hooks":{"PreToolUse":[]}}' >|"$FAKE_HOME/.gemini/config/hooks.json"
}

# The settings T3 Code writes into its own profile right before it starts agy acp.
function create_profile_settings() {
  mkdir -p "$PROFILE/antigravity-acp"
  printf '%s\n' "$1" >|"$PROFILE/antigravity-acp/settings.json"
  chmod 0600 "$PROFILE/antigravity-acp/settings.json"
}
