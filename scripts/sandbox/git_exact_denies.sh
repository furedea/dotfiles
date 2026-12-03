# shellcheck shell=bash
# The exact-path denies of run_sandboxed_agent.sh: what exists now inside the launch directory or the
# Git directory and would let git run code from a path the agent could rewrite. Sourced by the
# launcher, which provides fail, POLICY, and the strict-mode shell options.

# The .git files of the submodules that the index of work tree $1 lists, and, for each one that is
# checked out, those of its own submodules, NUL-separated. A checked-out submodule has a .git file
# holding the path of its git directory; rewriting it makes git read the hooks and config of a
# directory the agent planted. An old-style .git directory is listed too; the callers tell it from a file.
# The status is nonzero when git cannot list an index, and the callers must stop the launch.
function submodule_pointer_files() {
  local _dir="$1"
  local _index _entry _path
  local -a _entries
  _index="$(mktemp "${TMPDIR:-/tmp}/sandbox-index.XXXXXX")" || return 1
  git -C "$_dir" ls-files --stage -z >|"$_index" || {
    rm -f "$_index"
    return 1
  }
  mapfile -d '' -t _entries <"$_index"
  rm -f "$_index"
  for _entry in "${_entries[@]}"; do
    [[ "$_entry" == 160000* ]] || continue
    _path="$_dir/${_entry#*$'\t'}"
    printf '%s\0' "$_path/.git"
    if [[ -e "$_path/.git" ]]; then
      submodule_pointer_files "$_path" || return 1
    fi
  done
}

# The top of the work tree of the repository the launch directory is in, empty outside one.
function work_tree_top() {
  git rev-parse --show-toplevel 2>/dev/null || true
}

# The .git files that hold the path of a git directory, NUL-separated: the top level's when it is a
# linked worktree or submodule checkout, and those of every submodule of the repository.
function git_pointer_files() {
  local _top
  _top="$(work_tree_top)"
  [[ -n "$_top" ]] || return 0
  if [[ -f "$_top/.git" ]]; then
    printf '%s\0' "$_top/.git"
  fi
  local _file
  while IFS= read -r -d '' _file; do
    [[ -d "$_file" ]] || printf '%s\0' "$_file"
  done < <(submodule_pointer_files "$_top" 2>/dev/null || true)
}

# A JSON array of the paths read from stdin, NUL-separated.
function json_array_of_paths() {
  jq -Rs 'split("\u0000") | map(select(. != ""))'
}

# srt blocks renaming the leaf a deny names, not a directory that a * or ** matched: one renamed aside
# and replaced by a planted copy would replace the protected file, so existing ones get exact denies.
#
# The git directories of worktrees and submodules under $1, from the file $2 that lists the HEAD files
# found there (NUL-separated): a directory with a HEAD that has an objects directory (a module) or a
# commondir file (a worktree), NUL-separated.
function git_metadata_dirs() {
  local _head _dir
  local -a _heads
  mapfile -d '' -t _heads <"$2"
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
  [[ -n "$1" ]] || return 0
  local _error
  _error="$(git rev-parse --show-toplevel 2>&1 >/dev/null)" ||
    fail "git could not find the work tree: $_error"
  git config --list -z >/dev/null || fail "git could not read its configuration"
  submodule_pointer_files "$(work_tree_top)" >/dev/null || fail "git could not list the submodules of the repository"
  local _submodule
  while IFS= read -r -d '' _submodule; do
    if ! { git -C "$_submodule" config --list -z --show-origin && git -C "$_submodule" rev-parse --show-toplevel; } >/dev/null; then
      fail "git could not read the configuration of the submodule $_submodule"
    fi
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

# The home directory of the user $1 (the current one when empty). Fails for a name that is not a plain
# account name (it must start with a letter, digit, or underscore, so ~- and ~+ stay as written) or names nobody; only a checked name reaches the shell.
function user_home() {
  if [[ -z "$1" ]]; then
    (cd "$HOME" && pwd -P)
  elif [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
    local _home
    _home="$(eval "printf '%s' ~$1")"
    [[ "$_home" != '~'* ]] && printf '%s\n' "$_home"
  else
    return 1
  fi
}

# The word $1 with a leading ~ or ~user expanded the way git expands a path value; any other word,
# and a ~user that does not name a user, is returned as it is.
# shellcheck disable=SC2088
function expand_tilde() {
  local _head="${1%%/*}"
  if [[ "$_head" != '~'* ]]; then
    printf '%s\n' "$1"
    return 0
  fi
  local _home
  _home="$(user_home "${_head#\~}")" || {
    printf '%s\n' "$1"
    return 0
  }
  printf '%s%s\n' "$_home" "${1#"$_head"}"
}

# The words of a git configuration entry ("key\nvalue", read from the configuration file in directory
# $1) that may name a file git runs or reads, one per line. A word is marked "P:" when it is a path
# value, which is denied even before it exists (core.hooksPath, core.fsmonitor, include.path, whose
# relative paths git resolves against the file that holds them), or "C:" when it is a word of a
# command (a filter, a pager, an editor, a helper, a driver, a !-alias, or any value that starts like
# a path), which is denied when it exists, since the words of an ordinary command are not files. A
# leading ~ or ~user is expanded: git does it for a path value itself, so the literal tilde is meant.
# shellcheck disable=SC2088
function configured_words() {
  local _key="${2%%$'\n'*}"
  local _value=""
  [[ "$2" != *$'\n'* ]] || _value="${2#*$'\n'}"
  local _name="${_key,,}"
  case "$_name" in
    core.hookspath | include.path | includeif.*.path)
      [[ -n "$_value" ]] || return 0
      _value="$(expand_tilde "$_value")"
      [[ "$_name" == core.hookspath || "$_value" == /* ]] || _value="$1/$_value"
      printf 'P:%s\0' "$_value"
      return 0
      ;;
    core.fsmonitor)
      [[ "${_value,,}" != true && "${_value,,}" != false && -n "$_value" ]] || return 0
      printf 'P:%s\0' "$(expand_tilde "$_value")"
      ;;
    alias.*) [[ "$_value" == '!'* ]] || return 0 ;;
  esac
  command_words "$_name" "$_value"
}

# The words of the value $2 of the setting $1 that may name a file: every word of a command-valued
# setting, the first word of any other, each marked "P:" when it spells a path (denied even before it
# exists) and "C:" otherwise (denied only when it is a file now, since most words of an ordinary
# command are not).
# Whether every word of the value $2 of the setting $1 is part of a command (a filter, a pager, an
# editor, a helper, a driver, an external diff, a !-alias or any other !-value such as a custom
# submodule update), as opposed to a value that only starts with a path.
function is_command_setting() {
  [[ "$2" != '!'* ]] || return 0
  case "${1##*.}" in
    clean | smudge | process | command | textconv | driver | helper | program | pager | editor | sshcommand | cmd | askpass | gitproxy | external | packobjectshook | defaultkeycommand | receivepack | uploadpack | difffilter) return 0 ;;
  esac
  [[ "$1" == alias.* || "$1" == core.fsmonitor || "$1" == pager.* ]]
}

# Splits the string $1 into words the way a shell does for single quotes, double quotes, and backslashes
# (xargs reads the same quoting), into the array named $2; an unbalanced quote falls back to splitting
# on blanks.
function shell_words() {
  local -n _out="$2"
  mapfile -d '' -t _out < <(printf '%s' "$1" | xargs -n1 printf '%s\0' 2>/dev/null)
  ((${#_out[@]} > 0)) || read -r -a _out <<<"$1"
}

# shellcheck disable=SC2088
function command_words() {
  local -a _words
  shell_words "$2" _words
  is_command_setting "$1" "$2" || _words=("${_words[0]:-}")
  local _word _index=0
  for _word in "${_words[@]}"; do
    _word="${_word//[\'\"]/}"
    _word="${_word#!}"
    if [[ -n "$_word" ]]; then
      emit_command_word "$1" "$_word" "$_index" "$2"
    fi
    _index=$((_index + 1))
  done
}

# One word $2 of a command (at position $3) of the setting $1 whose value is $4, marked "P:" when it spells a path and
# "C:" when it is a later word that is not one. The first word of a command is the program, which the
# shell finds on PATH and not in the repository, so a bare one (nvim, vi, less) names no file.
function emit_command_word() {
  if [[ "$2" == ./* || "$2" == ../* || "$2" == /* || "$2" == '~'* ]] ||
    { is_command_setting "$1" "$4" && [[ "$2" == */* ]]; }; then
    printf 'P:%s\0' "$(expand_tilde "$2")"
  elif is_command_setting "$1" "$4" && (($3 > 0)); then
    printf 'C:%s\0' "$2"
  fi
}

# The absolute path $1 with ., .. and // resolved by name, whether or not it exists.
function lexical_path() {
  local -a _parts
  IFS=/ read -r -d '' -a _parts < <(printf '%s' "$1") || true
  local -a _kept=()
  local _part
  for _part in "${_parts[@]}"; do
    case "$_part" in
      "" | .) ;;
      ..) ((${#_kept[@]} == 0)) || unset '_kept[-1]' ;;
      *) _kept+=("$_part") ;;
    esac
  done
  (IFS=/ && printf '/%s\n' "${_kept[*]}")
}

# The path $1 with the symbolic links of its deepest existing part resolved, the last one included,
# whether or not the path exists. A dangling link is followed to the path it names.
function resolved_path() {
  local _path _tail="" _target _hops=0
  _path="$(lexical_path "$1")"
  while [[ "$_path" != / ]]; do
    if [[ -L "$_path" && ! -e "$_path" ]] && ((_hops < 20)); then
      # A dangling link: follow its target by name, since the agent could create what it points at.
      _hops=$((_hops + 1))
      _target="$(readlink "$_path")"
      [[ "$_target" == /* ]] || _target="$(dirname "$_path")/$_target"
      _path="$(lexical_path "$_target")"
      continue
    fi
    [[ ! -e "$_path" ]] || break
    _tail="/$(basename "$_path")$_tail"
    _path="$(dirname "$_path")"
  done
  _path="$(realpath "$_path")"
  printf '%s%s\n' "${_path%/}" "$_tail"
}

# The checked-out submodules of the repository (a .git file or an old-style .git directory), NUL-separated.
function submodule_dirs() {
  local _file
  while IFS= read -r -d '' _file; do
    [[ ! -e "$_file" ]] || printf '%s\0' "${_file%/.git}"
  done < <(submodule_pointer_files "$(work_tree_top)")
}

# Prints the path $2 NUL-terminated when it lies inside one of the write roots that follow $2. $1 is
# "P" for a path that need not exist, "C" for one that must. A "P" path that is a write root itself is
# printed with a leading !, which the launcher turns into a refusal: denying the whole root would stop
# all work, and leaving it writable would let the agent create the hooks.
function print_if_inside_roots() {
  local _kind="$1"
  local _path="$2"
  shift 2
  local _root
  for _root in "$@"; do
    if [[ "$_path" == "$_root"/* ]]; then
      printf '%s\0' "$_path"
      return 0
    elif [[ "$_kind" == P && "$_path" == "$_root" ]]; then
      printf '!%s\0' "$_path"
      return 0
    fi
  done
  return 0
}

# Prints, NUL-terminated, the path $3 (relative to the directory $2) as written and, when a symbolic
# link makes it differ, with the links resolved, each when it lies inside a write root $4... The
# written spelling matters: the agent could replace a link that points outside the roots by a
# directory of its own, so the entry inside the roots is denied as well as the target.
function print_inside_roots() {
  local _kind="$1"
  local _path="$3"
  local _base="$2"
  shift 3
  [[ "$_path" == /* ]] || _path="$_base/$_path"
  [[ "$_kind" == P || -e "$_path" || -L "$_path" ]] || return 0
  print_if_inside_roots "$_kind" "$(lexical_path "$_path")" "$@"
  print_if_inside_roots "$_kind" "$(resolved_path "$_path")" "$@"
}

# The files inside the write roots $1... that environment variables make git run (an external diff, an
# ssh or askpass command, a pager, an editor), read as the words of a command, NUL-separated.
function env_command_paths() {
  local _var _word _launch_dir
  _launch_dir="$(pwd -P)"
  for _var in GIT_EXTERNAL_DIFF GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS SSH_ASKPASS GIT_PAGER GIT_EDITOR GIT_SEQUENCE_EDITOR GIT_PROXY_COMMAND VISUAL EDITOR PAGER; do
    [[ -n "${!_var:-}" ]] || continue
    while IFS= read -r -d '' _word; do
      print_inside_roots C "$_launch_dir" "${_word#*:}" "$@"
    done < <(configured_words "$_launch_dir" $'env.command\n'"${!_var}")
  done
  # The directory git runs its sub-programs from: a path value, refused when it is a write root.
  [[ -z "${GIT_EXEC_PATH:-}" ]] || print_inside_roots P "$_launch_dir" "$GIT_EXEC_PATH" "$@"
}

# The paths inside the write roots $2... that the effective Git configuration of the repository at $1
# makes git run or read, NUL-separated.
function configured_paths_of_repo() {
  local _repo="$1"
  shift
  local _top
  _top="$(git -C "$_repo" rev-parse --show-toplevel)"
  local _origin _entry _file_dir _word _last_origin=""
  while IFS= read -r -d '' _origin && IFS= read -r -d '' _entry; do
    _file_dir="$_repo"
    if [[ "$_origin" == file:* ]]; then
      _file_dir="$(dirname "${_origin#file:}")"
      [[ "$_file_dir" == /* ]] || _file_dir="$_repo/$_file_dir"
      # The file that holds a value is itself writable when it lies inside a write root (a config
      # selected by GIT_CONFIG_GLOBAL, an included file), so the agent could add settings to it.
      if [[ "$_origin" != "$_last_origin" ]]; then
        _last_origin="$_origin"
        print_inside_roots C "$_repo" "${_origin#file:}" "$@"
      fi
    fi
    while IFS= read -r -d '' _word; do
      print_inside_roots "${_word%%:*}" "$_top" "${_word#*:}" "$@"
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
  env_command_paths "${_roots[@]}"
  local _repo
  while IFS= read -r -d '' _repo; do
    configured_paths_of_repo "$_repo" "${_roots[@]}"
  done < <(submodule_dirs)
}

# The hooks and config of the git directory inside each old-style submodule, NUL-separated. srt
# protects the leaves it names but not the .git directory above them, so they are denied by exact path.
function old_style_submodule_denies() {
  local _dir
  while IFS= read -r -d '' _dir; do
    [[ ! -d "$_dir/.git" ]] || printf '%s\0' "$_dir/.git/hooks" "$_dir/.git/config" "$_dir/.git/config.worktree"
  done < <(submodule_dirs)
}

# The files of every worktree and module git directory listed in the file $2 under $1 that redirect
# git or hold its hooks and configuration, NUL-separated.
function metadata_dir_denies() {
  local _dir _name
  while IFS= read -r -d '' _dir; do
    for _name in hooks config config.worktree commondir gitdir; do
      printf '%s\0' "$_dir/$_name"
    done
  done < <(git_metadata_dirs "$1" "$2")
}

# Everything that is denied by its exact path because it exists at launch, NUL-separated: the Git
# directory $1 (or empty outside a repository) and the file $2 listing its HEAD files.
function existing_protected_paths() {
  git_pointer_files
  existing_single_star_matches
  [[ -n "$1" ]] || return 0
  configured_command_paths "$1"
  old_style_submodule_denies
  metadata_dir_denies "$1" "$2"
}
