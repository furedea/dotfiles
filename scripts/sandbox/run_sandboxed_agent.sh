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
readonly TOOLS_PATH="${SANDBOX_TOOLS_PATH:?SANDBOX_TOOLS_PATH is required}"
# The agent inherits the caller's PATH; only the steps before srt starts use TOOLS_PATH.
readonly CALLER_PATH="$PATH"
export PATH="$TOOLS_PATH"

# What no launch may drop, whatever the declaration says: agent credentials stay unreadable, and
# the hook-owned state and the Git hook and config files stay unwritable.
readonly REQUIRED_DENY_READ='["~/.ssh","~/.config/gh","~/.config/agent-harness/gh"]'
readonly REQUIRED_DENY_WRITE='[
  "~/.config/agent-harness/gh",
  "~/.local/state/agent-harness/audit",
  "~/.local/state/agent-harness/model-rules",
  "~/.local/state/agent-harness/trusted-owners",
  "~/.local/state/agent-harness/verification",
  "~/**/.git/config",
  "~/**/.git/hooks",
  "~/**/.git/worktrees/*/config.worktree"
]'
# Directories no agent may be launched from, besides every path in the two lists above.
readonly PROTECTED_LAUNCH_DIRS='["~/.config/git","~/Library/LaunchAgents"]'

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
# even though only the paths in the lists below are denied: ~/.ssh would take authorized_keys,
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
  done < <(jq -r '.[]' <<<"$REQUIRED_DENY_READ$REQUIRED_DENY_WRITE$PROTECTED_LAUNCH_DIRS")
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
}

# The .git files of the submodules that the index of work tree $1 lists, and, for each one that is
# checked out, those of its own submodules, NUL-separated. A checked-out submodule has a .git file
# holding the path of its git directory; rewriting it makes git read the hooks and config of a
# directory the agent planted. An old-style .git directory is left writable: git itself writes there.
# The status is nonzero when git cannot list an index, and the callers must stop the launch.
function submodule_pointer_files() {
  local _dir="$1"
  local _raw _entry _path
  local -a _entries
  _raw="$(git -C "$_dir" ls-files --stage -z | tr '\0' '\001')" || return 1
  mapfile -d $'\001' -t _entries <<<"$_raw"
  for _entry in "${_entries[@]}"; do
    [[ "$_entry" == 160000* ]] || continue
    _path="$_dir/${_entry#*$'\t'}"
    [[ -d "$_path/.git" ]] || printf '%s\0' "$_path/.git"
    if [[ -e "$_path/.git" ]]; then
      submodule_pointer_files "$_path" || return 1
    fi
  done
}

# The .git files that hold the path of a git directory, NUL-separated: the top level's when it is a
# linked worktree or submodule checkout, and those of every submodule under the launch directory.
function git_pointer_files() {
  local _top _launch_dir
  _launch_dir="$(pwd -P)"
  _top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "$_top" && -f "$_top/.git" ]]; then
    printf '%s\0' "$_top/.git"
  fi
  submodule_pointer_files "$_launch_dir" || true
}

# A JSON array of the paths read from stdin, NUL-separated.
function json_array_of_paths() {
  jq -Rs 'split("\u0000") | map(select(. != ""))'
}

# srt blocks renaming the leaf a deny names, not a directory that a * or ** matched: one renamed aside
# and replaced by a planted copy would replace the protected file, so existing ones get exact denies.
#
# The git directories of worktrees and submodules under $1, from the HEAD files $2 found there
# (\001-separated): a directory with a HEAD that has an objects directory (a module) or a commondir
# file (a worktree), NUL-separated.
function git_metadata_dirs() {
  local _head _dir
  local -a _heads
  mapfile -d $'\001' -t _heads < <(printf '%s' "$2")
  for _head in "${_heads[@]}"; do
    _dir="${_head%/HEAD}"
    [[ "$_dir" != "$1" ]] || continue
    if [[ -d "$_dir/objects" || -f "$_dir/commondir" ]]; then
      printf '%s\0' "$_dir"
    fi
  done
}

# Nothing is pruned: a submodule may be named objects, refs, logs, or lfs.
function list_head_files() {
  find "$1" -type f -name HEAD -print0
}

# The enumerations below run in process substitutions, where a failure cannot stop the launch and an
# empty result would leave their paths writable, so the commands they rely on run here first.
function require_git_inspectable() {
  local _git_dir="$1"
  local _error
  [[ -n "$_git_dir" ]] || return 0
  _error="$(git rev-parse --show-toplevel 2>&1 >/dev/null)" ||
    fail "git could not find the work tree: $_error"
  git config --list -z >/dev/null || fail "git could not read its configuration"
  submodule_pointer_files "$(pwd -P)" >/dev/null || fail "git could not list the submodules of the repository"
  local _submodule
  while IFS= read -r -d '' _submodule; do
    git -C "$_submodule" config --list -z >/dev/null ||
      fail "git could not read the configuration of the submodule $_submodule"
  done < <(submodule_dirs)
}

# The paths a single-* write deny of the policy matches now, NUL-separated (a ~ is the home directory).
# The glob is expanded by bash itself, with word splitting off so a space in a path stays in it; the
# compgen builtin is not used because the bash that Nix runs the launcher with is built without it.
function existing_single_star_matches() {
  local _home _pattern _match
  local IFS=
  _home="$(cd "$HOME" && pwd -P)"
  shopt -s nullglob
  while read -r _pattern; do
    # The policy spells the home directory as a literal tilde, as srt reads it.
    # shellcheck disable=SC2088
    [[ "$_pattern" != "~/"* ]] || _pattern="$_home/${_pattern#"~/"}"
    # shellcheck disable=SC2086
    for _match in $_pattern; do
      printf '%s\0' "$_match"
    done
  done < <(jq -r '.filesystem.denyWrite[] | strings | select(test("^[^*]*[*][^*]*$"))' "$POLICY")
  shopt -u nullglob
}

# The words of a git configuration entry ("key\nvalue", read from the configuration file in directory
# $1) that may name a file git runs or reads, one per line. A word is marked "P:" when it is a path
# value, which is denied even before it exists (core.hooksPath, core.fsmonitor, include.path, whose
# relative paths git resolves against the file that holds them), or "C:" when it is a word of a
# command (a filter, a pager, an editor, a helper, a driver, a !-alias, or any value that starts like
# a path), which is denied when it exists, since the words of an ordinary command are not files. A
# leading ~/ is expanded: git does it for a path value itself, so the literal tilde is meant.
# shellcheck disable=SC2088
function configured_words() {
  local _file_dir="$1"
  local _key="${2%%$'\n'*}"
  local _value="${2#*$'\n'}"
  local _name="${_key,,}"
  local -a _words
  read -r -a _words <<<"$_value"
  local _word
  case "$_name" in
    core.hookspath | include.path | includeif.*.path)
      [[ -n "$_value" ]] || return 0
      [[ "$_value" != "~/"* ]] || _value="$(cd "$HOME" && pwd -P)/${_value#"~/"}"
      [[ "$_name" == core.hookspath || "$_value" == /* ]] || _value="$_file_dir/$_value"
      printf 'P:%s\n' "$_value"
      return 0
      ;;
    core.fsmonitor)
      [[ "${_value,,}" != true && "${_value,,}" != false && -n "$_value" ]] || return 0
      printf 'P:%s\n' "$_value"
      ;;
    alias.*) [[ "$_value" == '!'* ]] || return 0 ;;
    *)
      case "${_name##*.}" in
        clean | smudge | process | command | textconv | driver | helper | program | pager | editor | sshcommand | cmd | askpass | gitproxy) ;;
        *) _words=("${_words[0]:-}") ;;
      esac
      ;;
  esac
  for _word in "${_words[@]}"; do
    _word="${_word//[\'\"]/}"
    _word="${_word#!}"
    case "$_name" in
      core.fsmonitor | alias.* | *.clean | *.smudge | *.process | *.command | *.textconv | *.driver | *.helper | *.program | *.pager | *.editor | *.sshcommand | *.cmd | *.askpass | *.gitproxy) ;;
      *) [[ "$_word" == ./* || "$_word" == ../* || "$_word" == /* || "$_word" == "~/"* ]] || continue ;;
    esac
    [[ -n "$_word" ]] || continue
    [[ "$_word" != "~/"* ]] || _word="$(cd "$HOME" && pwd -P)/${_word#"~/"}"
    printf 'C:%s\n' "$_word"
  done
}

# The absolute path $1 with ., .. and // resolved by name, whether or not it exists.
function lexical_path() {
  local -a _parts
  IFS=/ read -r -a _parts <<<"$1"
  local -a _kept=()
  local _part
  for _part in "${_parts[@]}"; do
    case "$_part" in
      "" | .) ;;
      ..) ((${#_kept[@]} == 0)) || unset '_kept[-1]' ;;
      *) _kept+=("$_part") ;;
    esac
  done
  local IFS=/
  printf '/%s\n' "${_kept[*]}"
}

# The path $1 with the symbolic links of its deepest existing part resolved, whether or not it exists.
function resolved_path() {
  local _path _tail=""
  _path="$(lexical_path "$1")"
  while [[ ! -e "$_path" && "$_path" != / ]]; do
    _tail="/$(basename "$_path")$_tail"
    _path="$(dirname "$_path")"
  done
  if [[ -d "$_path" ]]; then
    _path="$(cd "$_path" && pwd -P)"
  else
    _path="$(cd "$(dirname "$_path")" && pwd -P)/$(basename "$_path")"
  fi
  printf '%s%s\n' "${_path%/}" "$_tail"
}

# The resolved path of $3 (relative to the directory $2), when it lies inside one of the write roots
# that follow. $1 is "P" for a path that need not exist, "C" for one that must.
function resolved_inside_roots() {
  local _kind="$1"
  local _path="$3"
  local _base="$2"
  shift 3
  [[ "$_path" == /* ]] || _path="$_base/$_path"
  [[ "$_kind" == P || -e "$_path" ]] || return 1
  _path="$(resolved_path "$_path")"
  local _root
  for _root in "$@"; do
    if [[ "$_path" == "$_root"/* ]]; then
      printf '%s\n' "$_path"
      return 0
    fi
  done
  return 1
}

# The checked-out submodules under the launch directory, NUL-separated.
function submodule_dirs() {
  local _file
  while IFS= read -r -d '' _file; do
    [[ ! -f "$_file" ]] || printf '%s\0' "${_file%/.git}"
  done < <(submodule_pointer_files "$(pwd -P)")
}

# The paths inside the write roots $2... that the effective Git configuration of the repository at $1
# makes git run or read, NUL-separated.
function configured_paths_of_repo() {
  local _repo="$1"
  shift
  local _top
  _top="$(git -C "$_repo" rev-parse --show-toplevel)"
  local _origin _entry _file_dir _word _path
  while IFS= read -r -d '' _origin && IFS= read -r -d '' _entry; do
    _file_dir="$_repo"
    if [[ "$_origin" == file:* ]]; then
      _file_dir="$(dirname "${_origin#file:}")"
      [[ "$_file_dir" == /* ]] || _file_dir="$_repo/$_file_dir"
    fi
    while IFS= read -r _word; do
      _path="$(resolved_inside_roots "${_word%%:*}" "$_top" "${_word#*:}" "$@")" || continue
      printf '%s\0' "$_path"
    done < <(configured_words "$_file_dir" "$_entry")
  done < <(git -C "$_repo" config --list -z --show-origin)
}

# The files and directories that the Git configuration of the launch directory's repository and of
# each checked-out submodule makes git run or read, when they lie inside the launch directory or the
# Git directory $1: the agent could rewrite them and have the next unsandboxed git command run its
# code. NUL-separated.
function configured_command_paths() {
  local _launch_dir
  _launch_dir="$(pwd -P)"
  local -a _roots=("$_launch_dir")
  [[ -z "$1" ]] || _roots+=("$1")
  configured_paths_of_repo "$_launch_dir" "${_roots[@]}"
  local _repo
  while IFS= read -r -d '' _repo; do
    configured_paths_of_repo "$_repo" "${_roots[@]}"
  done < <(submodule_dirs)
}

# Everything that is denied by its exact path because it exists at launch, NUL-separated.
function existing_protected_paths() {
  local _git_dir="$1"
  local _head_files="$2"
  local _meta_dir _name
  git_pointer_files
  existing_single_star_matches
  [[ -n "$_git_dir" ]] || return 0
  configured_command_paths "$_git_dir"
  while IFS= read -r -d '' _meta_dir; do
    for _name in hooks config config.worktree commondir gitdir; do
      printf '%s\0' "$_meta_dir/$_name"
    done
  done < <(git_metadata_dirs "$_git_dir" "$_head_files")
}

# The policy with the launch directory $1 and the Git directory $2 (or empty) as write roots, and the
# JSON array $3 of exact paths added to the write denies.
function compose_settings() {
  jq --arg launch_dir "$1" --arg git_dir "$2" --argjson exact_denies "$3" '
    .filesystem.allowWrite += [$launch_dir]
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
  local _head_files=""
  if [[ -n "$_git_dir" ]]; then
    _head_files="$(list_head_files "$_git_dir" | tr '\0' '\001')" ||
      fail "the git directory could not be searched: $_git_dir"
  fi
  local -a _paths
  mapfile -d '' -t _paths < <(existing_protected_paths "$_git_dir" "$_head_files")
  local _path
  for _path in "${_paths[@]}"; do
    require_plain_path "a protected path" "$_path"
  done
  if ((${#_paths[@]} > 0)); then
    printf '%s\0' "${_paths[@]}" | json_array_of_paths
  else
    printf '[]\n'
  fi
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
  PATH="$CALLER_PATH" exec "$SRT_BIN" --settings "/dev/fd/$_settings_fd" -- "$AGENT_BIN" "$@"
}

function main() {
  require_executable "the agent" "$AGENT_BIN"
  require_executable srt "$SRT_BIN"
  [[ -r "$POLICY" ]] || fail "policy is not readable: $POLICY"

  local _launch_dir
  _launch_dir="$(pwd -P)"
  require_narrow_launch_dir "$_launch_dir"
  require_unprotected_launch_dir "$_launch_dir"
  require_plain_path "the launch directory" "$_launch_dir"
  local _git_dir
  _git_dir="$(git_common_dir)"
  require_plain_path "the Git directory" "$_git_dir"
  require_git_inspectable "$_git_dir"
  local _exact_denies
  _exact_denies="$(exact_denies_json "$_git_dir")"

  local _settings
  _settings="$(mktemp "${TMPDIR:-/tmp}/sandbox-settings.XXXXXX")"
  trap 'rm -f "$_settings"' EXIT
  compose_settings "$_launch_dir" "$_git_dir" "$_exact_denies" >|"$_settings" || fail "policy is not valid JSON: $POLICY"
  settings_are_sound <"$_settings" || fail "policy lacks a required protection or is malformed: $POLICY"
  exec_srt "$_settings" "$@"
}

main "$@"
