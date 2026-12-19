#!/usr/bin/env bash
set -euo pipefail
# A failed step inside $(...) must stop the script, not yield a partial value.
shopt -s inherit_errexit

# Runs an agent, and every tool, hook and child process it starts, inside srt. Every argument,
# --help included, belongs to the agent, so this launcher defines no usage of its own.
# The policy is checked before srt starts: srt itself would run with built-in defaults, or with
# looser rules than the declaration, only if this check were skipped, so any doubt stops here.
readonly AGENT_NAME="${SANDBOX_AGENT_NAME:?SANDBOX_AGENT_NAME is required}"
readonly AGENT_BIN="${SANDBOX_AGENT_BIN:?SANDBOX_AGENT_BIN is required}"
readonly POLICY="${SANDBOX_POLICY:?SANDBOX_POLICY is required}"
readonly SRT_BIN="${SANDBOX_SRT_BIN:?SANDBOX_SRT_BIN is required}"
# Set to 1 only for an agent whose "--version" is known to exit before it reads anything (see is_version_query).
readonly VERSION_QUERY_UNWRAPPED="${SANDBOX_VERSION_QUERY_UNWRAPPED:-0}"
readonly TOOLS_PATH="${SANDBOX_TOOLS_PATH:?SANDBOX_TOOLS_PATH is required}"
# A launcher started from the home directory may use this dedicated directory as its launch directory instead
# of refusing the launch. Empty for agents whose hosts do not probe from the home directory.
readonly HOME_FALLBACK_DIR="${SANDBOX_HOME_FALLBACK_DIR:-}"
# When set, an app-server invocation runs this stdio filter inside srt, with the agent binary and its arguments
# after it. Other invocations still exec the agent directly.
readonly APP_SERVER_FILTER="${SANDBOX_APP_SERVER_FILTER:-}"
# The agent inherits the caller's PATH; only the steps before srt starts use TOOLS_PATH.
readonly CALLER_PATH="$PATH"
export PATH="$TOOLS_PATH"

# What no launch may drop, whatever the declaration says: agent credentials stay unreadable, and
# the state the owner's hooks read and the Git hook and config files stay unwritable. The state the agent's own
# hooks write (verification, audit, test-first) is not listed: they run inside this sandbox.
readonly REQUIRED_DENY_READ='["~/.ssh","~/.config/gh","~/.config/agent-harness/gh"]'
readonly REQUIRED_DENY_WRITE='[
  "~/.config/agent-harness/gh",
  "~/.local/state/agent-harness/model-rules",
  "~/.local/state/agent-harness/trusted-owners",
  "~/**/.git/config",
  "~/**/.git/hooks",
  "~/**/.git/worktrees/*/config.worktree"
]'
# srt reads every terminal device by default, so the agent could take the keystrokes meant for another terminal
# of the user. Only /dev/tty, the controlling terminal handed over below, stays usable.
readonly DENY_READ_OTHER_TERMINALS='["/dev/ttys*"]'
# Directories no agent may be launched from, besides every path in the two lists above.
readonly PROTECTED_LAUNCH_DIRS='["~/.config/git","~/Library/LaunchAgents"]'

# The Git protections that need the repository, kept in their own file. The Nix wrapper points
# SANDBOX_LIBRARY_DIR at the stored copy; run directly, the file sits next to this script.
# shellcheck source=git_exact_denies.sh
source "${SANDBOX_LIBRARY_DIR:-$(dirname "${BASH_SOURCE[0]}")}/git_exact_denies.sh"

function fail() {
  printf '%s: sandbox not started: %s\n' "$AGENT_NAME" "$*" >&2
  exit 1
}

function require_executable() {
  [[ -x "$2" ]] || fail "$1 is not executable: $2"
}

# srt reads these characters as a pattern, so a directory named with them would be denied
# or allowed as a different set of paths than the one that was meant.
function require_plain_path() {
  # One quoted literal per character: a bracket expression here crashed bash 5.3 intermittently.
  [[ "$2" != *'*'* && "$2" != *'?'* && "$2" != *'['* && "$2" != *']'* ]] ||
    fail "$1 contains a glob character: $2"
}

# The launch directory is the write root; one that holds the home directory would make the
# declared denies the only protection of everything the user owns.
function require_narrow_launch_dir() {
  local _dir="$1"
  local _home
  _home="$(cd "$HOME" && pwd -P)" || fail "the home directory is not accessible: $HOME"
  [[ "$_home/" != "${_dir%/}/"* ]] || fail "refusing to run in $_dir, which is or contains the home directory"
}

# A launch directory that is, lies inside, or holds a protected path would make that path writable
# even though it is only denied for reads, or the denies below are all there is. The protected paths are the
# required lists and every non-pattern read or write deny of the policy: ~/.ssh would take authorized_keys,
# ~/.config the gh login and the global Git hooks, ~/Library/LaunchAgents a login item.
function require_unprotected_launch_dir() {
  local _dir="${1%/}/"
  local _home
  _home="$(cd "$HOME" && pwd -P)"
  local _protected
  while IFS= read -r _protected; do
    [[ "$_protected" != *'*'* ]] || continue
    # The lists spell the home directory as a literal tilde, as srt reads it.
    # shellcheck disable=SC2088
    [[ "$_protected" != "~/"* ]] || _protected="$_home/${_protected#"~/"}"
    [[ "$_dir" != "${_protected%/}/"* && "${_protected%/}/" != "$_dir"* ]] ||
      fail "refusing to run in ${_dir%/}, which is, holds, or lies inside the protected path $_protected"
  done < <(
    jq -r '.[]' <<<"$REQUIRED_DENY_READ$REQUIRED_DENY_WRITE$PROTECTED_LAUNCH_DIRS"
    jq -r '.filesystem | (.denyRead + .denyWrite)[] | strings' "$POLICY"
  )
}

# Empty outside a repository. In a linked worktree this is the primary checkout's .git, where
# commits and branches are written, and it is not under the launch directory. Submodules keep
# their own git directories under it, and a linked worktree keeps its submodules' under
# worktrees/<name>/modules, so their hooks and config are denied too.
function git_common_dir() {
  local _error
  git rev-parse --path-format=absolute --git-common-dir 2>/dev/null && return
  # A failure other than "not a repository" (dubious ownership, a broken repository) must not read
  # as "no repository", or the Git directory would be left without its hooks and config denies.
  _error="$(env LC_ALL=C git rev-parse --git-dir 2>&1 >/dev/null || true)"
  [[ "$_error" == *"not a git repository"* ]] || fail "git could not inspect the repository: $_error"
  # A .git file or directory that git cannot use is a broken repository, not an ordinary directory:
  # treating it as one would leave a .git file that points at a missing git directory writable.
  local _dir
  _dir="$(pwd -P)"
  while [[ "$_dir" != / ]]; do
    [[ ! -e "$_dir/.git" && ! -L "$_dir/.git" ]] || fail "a .git at $_dir/.git is not usable by git: $_error"
    _dir="$(dirname "$_dir")"
  done
}

# The policy with the launch directory $1 and the Git directory $2 (or empty) as write roots, and the
# JSON array $3 of exact paths added to the write denies.
function compose_settings() {
  jq --arg launch_dir "$1" --arg git_dir "$2" --argjson exact_denies "$3" \
    --argjson other_terminals "$DENY_READ_OTHER_TERMINALS" '
    .filesystem.allowWrite += [$launch_dir]
    | .filesystem.denyRead += $other_terminals
    # Repositories below the launch directory, wherever it is: srt adds only the hooks and config of
    # a .git it finds there, not those of submodules and worktrees.
    | .filesystem.denyWrite += [
        $launch_dir + "/**/.git/worktrees/*/config.worktree",
        $launch_dir + "/**/.git/worktrees/*/commondir",
        $launch_dir + "/**/.git/worktrees/*/gitdir",
        $launch_dir + "/**/.git/modules/**/hooks",
        $launch_dir + "/**/.git/modules/**/config",
        $launch_dir + "/**/.git/modules/**/config.worktree",
        $launch_dir + "/**/.git/modules/**/commondir",
        $launch_dir + "/**/.git/modules/**/gitdir"
      ]
    | if $git_dir == "" then .
      else
        .filesystem.allowWrite += [$git_dir]
        | .filesystem.denyWrite += [
            $git_dir + "/hooks",
            $git_dir + "/config",
            $git_dir + "/config.worktree",
            $git_dir + "/commondir",
            $git_dir + "/worktrees/*/config.worktree",
            $git_dir + "/worktrees/*/commondir",
            $git_dir + "/worktrees/*/gitdir",
            $git_dir + "/modules/**/hooks",
            $git_dir + "/modules/**/config",
            $git_dir + "/modules/**/config.worktree",
            $git_dir + "/modules/**/commondir",
            $git_dir + "/modules/**/gitdir",
            $git_dir + "/worktrees/*/modules/**/hooks",
            $git_dir + "/worktrees/*/modules/**/config",
            $git_dir + "/worktrees/*/modules/**/config.worktree",
            $git_dir + "/worktrees/*/modules/**/commondir",
            $git_dir + "/worktrees/*/modules/**/gitdir"
          ]
      end
    | .filesystem.denyWrite += $exact_denies
  ' "$POLICY"
}

function settings_are_sound() {
  local _physical_home _launch_dir
  _physical_home="$(cd "$HOME" && pwd -P)"
  _launch_dir="$(pwd -P)"
  jq -e \
    --argjson required_deny_read "$REQUIRED_DENY_READ" \
    --argjson required_deny_write "$REQUIRED_DENY_WRITE" \
    --arg home "$HOME" \
    --arg physical_home "$_physical_home" \
    --arg launch_dir "$_launch_dir" '
    def paths: map(if type == "object" then .path else . end);
    # The directory a write root names: the part before a glob character, up to its last slash.
    def root_of:
      if test("[*?\\[]") then
        (capture("^(?<before>[^*?\\[]*)").before
          | if endswith("/") then . else sub("/[^/]*$"; "") end)
      else . end
      | if . == "" then "/" else . end;
    # The absolute path with ~, relative parts, //, ., and .. resolved, as srt reads it.
    def normalized:
      (if . == "~" then $home
       elif startswith("~/") then $home + "/" + .[2:]
       elif startswith("/") then .
       else $launch_dir + "/" + . end)
      | split("/")
      | reduce .[] as $part ([];
          if $part == "" or $part == "." then .
          elif $part == ".." then .[:-1]
          else . + [$part] end)
      | "/" + join("/");
    def covers($dir): . as $root | ($dir + "/") | startswith(if $root == "/" then "/" else $root + "/" end);
    all([.filesystem.denyRead, .filesystem.allowWrite, .filesystem.denyWrite,
         .network.allowedDomains, .network.deniedDomains][]; type == "array")
    and ((.filesystem.disabled // false) == false)
    and ((.network.allowedDomains | length) > 0)
    and (($required_deny_read - (.filesystem.denyRead | paths)) | length == 0)
    and (($required_deny_write - (.filesystem.denyWrite | paths)) | length == 0)
    # No write root may be, or lie above, the home directory (spelled either way).
    and ((.filesystem.allowWrite | paths | map(root_of | normalized)
          | map(covers($home) or covers($physical_home)) | any) | not)
  ' >/dev/null
}

# The JSON array of the paths denied by their exact path for the Git directory $1 (or empty). One walk
# of the git directory serves every enumeration, and a failure of find stops the launch here.
function exact_denies_json() {
  local _git_dir="$1"
  local _heads
  _heads="$(mktemp "${TMPDIR:-/tmp}/sandbox-heads.XXXXXX")"
  if [[ -n "$_git_dir" ]]; then
    list_head_files "$_git_dir" >|"$_heads" || {
      rm -f "$_heads"
      fail "the git directory could not be searched: $_git_dir"
    }
  fi
  local -a _paths
  mapfile -d '' -t _paths < <(existing_protected_paths "$_git_dir" "$_heads")
  rm -f "$_heads"
  local _path
  for _path in "${_paths[@]}"; do
    [[ "$_path" != '!'* ]] || fail "the Git configuration points a hook or command path at a write root: ${_path#!}"
    require_plain_path "a protected path" "$_path"
  done
  if ((${#_paths[@]} > 0)); then
    printf '%s\0' "${_paths[@]}" | json_array_of_paths
  else
    printf '[]\n'
  fi
}

# A TUI puts its terminal in raw mode with tcsetattr. srt's profile allows that ioctl on /dev/tty only, not on the
# /dev/ttysNNN the caller's terminal is named by, and allowPty would open every /dev/ttys* of the user to the
# agent, which could then feed keystrokes to an unsandboxed shell. So a terminal on stdin or stdout is handed over
# as /dev/tty, which names only the controlling terminal of this process. Anything else (an RPC mode's pipes, a
# file) is left as it is, and so is stderr.
function use_controlling_terminal() {
  [[ -t 0 || -t 1 ]] || return 0
  # Without a controlling terminal, or one that cannot be opened, the agent keeps the descriptors it was given.
  { : </dev/tty; } 2>/dev/null || return 0
  [[ ! -t 0 ]] || exec 0</dev/tty
  [[ ! -t 1 ]] || exec 1>/dev/tty
  [[ ! -t 2 ]] || exec 2>/dev/tty
}

# Replaces the launcher with srt, which reads the settings file $1 through a descriptor opened before
# the file is removed, so nothing is left behind and signals reach srt and the agent directly. The
# arguments need no quoting: after "--", srt 0.0.83 single-quotes each one (dist/cli.js,
# quote(commandArgs)) before its own bash -c, so they reach the agent as given.
# tests/sandbox/enforcement.bats checks that.
function exec_srt() {
  local _settings_fd
  exec {_settings_fd}<"$1"
  rm -f "$1"
  shift
  use_controlling_terminal
  PATH="$CALLER_PATH" exec "$SRT_BIN" --settings "/dev/fd/$_settings_fd" -- "$@"
}

# A host such as T3 Code probes the agent with exactly "--version" from the directory it was started in, which may be
# the home directory, and the launch checks below refuse that directory. The agent prints its version and exits
# before it reads a session, an extension, or a project file, and no other argument takes this path, so it runs
# as it is, without srt, from wherever it was asked. Only an agent whose launcher opts in gets this: that behaviour
# is checked for each agent separately.
function is_version_query() {
  [[ "$VERSION_QUERY_UNWRAPPED" == 1 ]] && (($# == 1)) && [[ "$1" == --version ]]
}

function exec_version_query() {
  require_executable "the agent" "$AGENT_BIN"
  PATH="$CALLER_PATH" exec "$AGENT_BIN" --version
}

function main() {
  ! is_version_query "$@" || exec_version_query
  # srt marks the processes it runs. A second srt cannot be applied inside one on macOS, and running the
  # agent without it would depend on the outer policy, so say so instead of failing inside srt.
  [[ "${SANDBOX_RUNTIME:-}" != 1 ]] || fail "already inside an srt sandbox; start $AGENT_NAME from outside it"
  require_executable "the agent" "$AGENT_BIN"
  require_executable srt "$SRT_BIN"
  [[ -r "$POLICY" ]] || fail "policy is not readable: $POLICY"
  local -a _exec_argv=("$AGENT_BIN" "$@")
  if [[ -n "$APP_SERVER_FILTER" && "${1:-}" == app-server ]]; then
    require_executable "the app-server filter" "$APP_SERVER_FILTER"
    _exec_argv=("$APP_SERVER_FILTER" "$AGENT_BIN" "$@")
  fi

  local _launch_dir
  _launch_dir="$(pwd -P)"
  if [[ -n "$HOME_FALLBACK_DIR" ]]; then
    local _home
    local _fallback="$HOME_FALLBACK_DIR"
    _home="$(cd "$HOME" && pwd -P)" || fail "the home directory is not accessible: $HOME"
    _fallback="${_fallback/#\~/$HOME}"
    if [[ "$_launch_dir" == "$_home" ]]; then
      mkdir -p "$_fallback" || fail "could not create the home fallback directory: $_fallback"
      cd "$_fallback" || fail "could not enter the home fallback directory: $_fallback"
      _launch_dir="$(pwd -P)"
    fi
  fi
  require_narrow_launch_dir "$_launch_dir"
  require_unprotected_launch_dir "$_launch_dir"
  require_plain_path "the launch directory" "$_launch_dir"
  local _git_dir
  _git_dir="$(git_common_dir)"
  # Compared with the launch directory by name, so the symbolic links of the Git directory are resolved too.
  [[ -z "$_git_dir" ]] || _git_dir="$(cd "$_git_dir" && pwd -P)"
  require_plain_path "the Git directory" "$_git_dir"
  require_git_inspectable "$_git_dir"
  local _exact_denies
  _exact_denies="$(exact_denies_json "$_git_dir")"

  local _settings
  _settings="$(mktemp "${TMPDIR:-/tmp}/sandbox-settings.XXXXXX")"
  trap 'rm -f "$_settings"' EXIT
  compose_settings "$_launch_dir" "$_git_dir" "$_exact_denies" >|"$_settings" || fail "policy is not valid JSON: $POLICY"
  settings_are_sound <"$_settings" || fail "policy lacks a required protection or is malformed: $POLICY"
  exec_srt "$_settings" "${_exec_argv[@]}"
}

main "$@"
