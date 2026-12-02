REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
export REPO_ROOT

# A policy as the Nix module renders it, cut down to what the launcher checks.
function write_policy() {
  /bin/cat >|"$1" <<'EOS'
{
  "network": {
    "allowedDomains": ["github.com", "api.openai.com"],
    "deniedDomains": [],
    "allowLocalBinding": true
  },
  "filesystem": {
    "denyRead": ["~/.ssh", "~/.config/gh", "~/.config/agent-harness/gh"],
    "allowWrite": ["~/.cache/nix", "~/.pi"],
    "denyWrite": [
      "~/.config/agent-harness/gh",
      "~/.local/state/agent-harness/audit",
      "~/.local/state/agent-harness/model-rules",
      "~/.local/state/agent-harness/trusted-owners",
      "~/.local/state/agent-harness/verification",
      "~/**/.git/config",
      "~/**/.git/hooks",
      "~/**/.git/worktrees/*/config.worktree",
      "~/.pi/agent/hooks.json"
    ]
  }
}
EOS
}

# The stand-ins print each argument they receive on its own line and record what the launcher
# hands over. The fake srt keeps a copy of the settings file, which the launcher removes on exit.
function create_fakes() {
  /bin/cat >|"$AGENT_STUB" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@"
EOS
  /bin/cat >|"$SRT_STUB" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == --settings && "$3" == -- ]]
cp "$2" "$FAKE_LOG_DIR/settings.json"
printf '%s\n' "$2" >|"$FAKE_LOG_DIR/settings_path"
printf '%s\n' "$PATH" >|"$FAKE_LOG_DIR/agent_path"
shift 3
exec "$@"
EOS
  chmod 0700 "$AGENT_STUB" "$SRT_STUB"
}

# A primary checkout with one linked worktree; prints nothing, sets PRIMARY and LINKED.
function create_linked_worktree() {
  PRIMARY="$BATS_TEST_TMPDIR/primary"
  LINKED="$BATS_TEST_TMPDIR/linked"
  git init --quiet "$PRIMARY"
  git -C "$PRIMARY" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git -C "$PRIMARY" worktree add --quiet "$LINKED"
  PRIMARY="$(cd "$PRIMARY" && pwd -P)"
  LINKED="$(cd "$LINKED" && pwd -P)"
}
