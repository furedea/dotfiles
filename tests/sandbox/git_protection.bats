#!/usr/bin/env bats
# Executable specifications for how the launcher protects Git metadata: worktrees, submodules, and
# the paths the Git configuration points to.

# Each test runs in its own subshell, so the variables it exports reach only the launcher it starts.
# shellcheck disable=SC2030,SC2031

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  load test-helper/launcher
  setup_launcher
}

@test "repositories below a launch directory that is no repository keep their submodule denies" {
  run_launcher_in "$WORK"

  [ "$(settings '.filesystem.denyWrite | index("'"$WORK"'/**/.git/modules/**/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$WORK"'/**/.git/worktrees/*/commondir") != null')" = true ]
}

@test "in a linked worktree the primary .git is writable but its hooks and config are not" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _linked="$PHYSICAL_TMPDIR/linked"
  create_linked_worktree "$_primary" "$_linked"

  run_launcher_in "$_linked"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.allowWrite | index("'"$_linked"'") != null')" = true ]
  [ "$(settings '.filesystem.allowWrite | index("'"$_primary"'/.git") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/config.worktree") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/commondir") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/gitdir") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_linked"'/.git") != null')" = true ]
  # srt does not protect a directory a * matched from being renamed, so the existing one is named exactly.
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/commondir") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/config.worktree") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/config.worktree") != null')" = true ]
}

@test "a repository with a .git directory has no .git file to protect" {
  git init --quiet "$PHYSICAL_TMPDIR/plain"

  run_launcher_in "$PHYSICAL_TMPDIR/plain"

  [ "$(settings '.filesystem.denyWrite | map(select(endswith("/plain/.git"))) | length')" = 0 ]
}

@test "from a subdirectory of a repository the .git of the repository is writable" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _linked="$PHYSICAL_TMPDIR/linked"
  create_linked_worktree "$_primary" "$_linked"
  mkdir "$_primary/sub"

  run_launcher_in "$_primary/sub"

  [ "$(settings '.filesystem.allowWrite | index("'"$_primary"'/sub") != null')" = true ]
  [ "$(settings '.filesystem.allowWrite | index("'"$_primary"'/.git") != null')" = true ]
}

@test "the hooks and config of submodules under the .git are not writable either" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  create_linked_worktree "$_primary" "$PHYSICAL_TMPDIR/linked"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" sub

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ -d "$_primary/.git/modules/sub" ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/sub/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/sub/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.git") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/**/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/**/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/**/config.worktree") != null')" = true ]
}

@test "the submodules of a linked worktree keep their hooks and config unwritable" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _linked="$PHYSICAL_TMPDIR/linked"
  local -r _module="$PHYSICAL_TMPDIR/module"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" sub
  git -C "$_primary" -c user.name=t -c user.email=t@example.com commit --quiet -m submodule
  git -C "$_primary" worktree add --quiet "$_linked"
  git -C "$_linked" -c protocol.file.allow=always submodule update --quiet --init

  run_launcher_in "$_linked"

  [ "$status" -eq 0 ]
  [ -d "$_primary/.git/worktrees/linked/modules/sub/hooks" ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/modules/sub/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/modules/sub/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/modules/**/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/modules/**/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/modules/**/config.worktree") != null')" = true ]
}

@test "an unreadable index stops the launch instead of leaving submodule .git files writable" {
  git init --quiet "$PHYSICAL_TMPDIR/broken"
  git -C "$PHYSICAL_TMPDIR/broken" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  printf 'not an index' >|"$PHYSICAL_TMPDIR/broken/.git/index"

  run_launcher_in "$PHYSICAL_TMPDIR/broken"

  assert_not_started
  [[ "$stderr" == *"could not list the submodules"* ]]
}

@test "the .git files of nested submodules are not writable either" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _outer="$PHYSICAL_TMPDIR/outer"
  local -r _inner="$PHYSICAL_TMPDIR/inner"
  git init --quiet "$_inner"
  git -C "$_inner" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_outer"
  git -C "$_outer" -c protocol.file.allow=always submodule add --quiet "$_inner" nested
  git -C "$_outer" -c user.name=t -c user.email=t@example.com commit --quiet -m nested
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_outer" sub
  git -C "$_primary" -c protocol.file.allow=always submodule update --quiet --init --recursive
  [ -f "$_primary/sub/nested/.git" ]

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.git") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/nested/.git") != null')" = true ]
}

@test "a submodule named like a git internal directory still gets its exact denies" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" objects

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ -d "$_primary/.git/modules/objects" ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/objects/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/objects/hooks") != null')" = true ]
}

@test "a hooks directory and an fsmonitor command that the repository configures are denied by path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/.githooks"
  : >|"$_repo/.githooks/pre-commit"
  : >|"$_repo/.fsmonitor"
  : >|"$_repo/pager.sh"
  git -C "$_repo" config core.hooksPath .githooks
  git -C "$_repo" config core.fsmonitor ./.fsmonitor
  git -C "$_repo" config core.pager "./pager.sh --flag"
  git -C "$_repo" config core.editor vi
  git -C "$_repo" config core.excludesFile /nonexistent/ignore

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/.githooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/.fsmonitor") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/pager.sh") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | map(select(contains("vi") or contains("nonexistent"))) | length')" = 0 ]
}

@test "a hooks directory inside the common git directory of a linked worktree is denied" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _linked="$PHYSICAL_TMPDIR/linked"
  create_linked_worktree "$_primary" "$_linked"
  mkdir "$_primary/.git/evil-hooks"
  git -C "$_primary" config core.hooksPath "$_primary/.git/evil-hooks"

  run_launcher_in "$_linked"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/evil-hooks") != null')" = true ]
}

@test "a hooks directory that a submodule configures is denied" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" sub
  mkdir "$_primary/sub/.githooks"
  git -C "$_primary/sub" config core.hooksPath .githooks

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.githooks") != null')" = true ]
}

@test "a script that an interpreter in a configured command runs is denied by path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  : >|"$_repo/.git/payload"
  : >|"$_repo/helper.py"
  git -C "$_repo" config filter.evil.clean "sh .git/payload"
  git -C "$_repo" config alias.go '!python3 helper.py --fast'
  git -C "$_repo" config user.name payload

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/.git/payload") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/helper.py") != null')" = true ]
}

@test "a configured hooks directory with a space in its name is denied whole" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/hooks dir"
  git -C "$_repo" config core.hooksPath "hooks dir"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/hooks dir") != null')" = true ]
}

@test "a configured hook path is denied before it exists, so the agent cannot create it" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  git -C "$_repo" config core.hooksPath .githooks
  git -C "$_repo" config core.fsmonitor ./.fsmonitor
  git -C "$_repo" config core.pager "./missing-pager"
  git -C "$_repo" config core.editor "missing-editor-word"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/.githooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/.fsmonitor") != null')" = true ]
  # A word that spells a path is denied before it exists; another word of a command only if it is a file.
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/missing-pager") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/missing-editor-word") != null')" = false ]
}

# false, not true: a true value would make every git command start a background fsmonitor daemon.
@test "a boolean core.fsmonitor names no path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  git -C "$_repo" config core.fsmonitor false

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/false") != null')" = false ]
}

@test "an included config is resolved against the file that includes it" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  : >|"$_repo/inc"
  git -C "$_repo" config include.path ../inc

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/inc") != null')" = true ]
}

@test "from a subdirectory the submodules of the whole repository are inspected" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" sub
  mkdir "$_primary/nested" "$_primary/.git/modules/sub/evil-hooks"
  git -C "$_primary/sub" config core.hooksPath "$_primary/.git/modules/sub/evil-hooks"

  run_launcher_in "$_primary/nested"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/sub/evil-hooks") != null')" = true ]
}

@test "a submodule path holding the byte 0x01 gets its real .git file denied" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  local -r _sub=$'sub\001x'
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" "$_sub"

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  jq -e --arg path "$_primary/$_sub/.git" '.filesystem.denyWrite | index($path) != null' "$FAKE_LOG_DIR/settings.json"
}

@test "a config file inside the launch directory that GIT_CONFIG_GLOBAL selects is denied" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  printf '[user]\n\tname = someone\n' >|"$_repo/global.gitconfig"
  export GIT_CONFIG_GLOBAL="$_repo/global.gitconfig"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/global.gitconfig") != null')" = true ]
}

@test "a hooks path that is the launch directory itself stops the launch" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  git -C "$_repo" config core.hooksPath "$_repo"

  run_launcher_in "$_repo"

  assert_not_started
  [[ "$stderr" == *"write root"* ]]
}

@test "a configured hooks directory with a newline in its name is denied whole" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  local -r _dir=$'hooks\ndir'
  git init --quiet "$_repo"
  mkdir "$_repo/$_dir"
  git -C "$_repo" config core.hooksPath "$_dir"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  jq -e --arg path "$_repo/$_dir" '.filesystem.denyWrite | index($path) != null' "$FAKE_LOG_DIR/settings.json"
}

# The tildes are literal on purpose: the function under test expands them.
# shellcheck disable=SC2088
@test "a ~user path value is expanded to that user's home directory" {
  # shellcheck source=../../scripts/sandbox/git_exact_denies.sh
  source "$REPO_ROOT/scripts/sandbox/git_exact_denies.sh"
  local -r _name="$(id -un)"
  local -r _home="$(eval "printf '%s' ~$_name")"

  [ "$(expand_tilde "~$_name/repo/.githooks")" = "$_home/repo/.githooks" ]
  [ "$(expand_tilde "~/repo")" = "$(physical_path "$HOME")/repo" ]
  [ "$(expand_tilde "~nonexistent-user-xyz/repo")" = "~nonexistent-user-xyz/repo" ]
  [ "$(expand_tilde "plain/path")" = "plain/path" ]
}

@test "the script of an external diff, a pager alias, and a pack hook is denied by path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  : >|"$_repo/diff-payload"
  : >|"$_repo/pager-payload"
  : >|"$_repo/pack-payload"
  git -C "$_repo" config diff.external "sh diff-payload"
  git -C "$_repo" config pager.log "sh pager-payload"
  git -C "$_repo" config uploadpack.packObjectsHook "sh pack-payload"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/diff-payload") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/pager-payload") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/pack-payload") != null')" = true ]
}

@test "a config file with a newline in its name that GIT_CONFIG_GLOBAL selects is denied whole" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  local -r _file=$'global\nconfig'
  git init --quiet "$_repo"
  printf '[user]\n\tname = someone\n' >|"$_repo/$_file"
  export GIT_CONFIG_GLOBAL="$_repo/$_file"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  jq -e --arg path "$_repo/$_file" '.filesystem.denyWrite | index($path) != null' "$FAKE_LOG_DIR/settings.json"
}

# The tilde is literal on purpose: git expands it in a pathname value.
# shellcheck disable=SC2088
@test "a core.fsmonitor path written with ~/ is expanded before it is denied" {
  local -r _repo="$HOME/repo"
  git init --quiet "$_repo"
  git -C "$_repo" config core.fsmonitor "~/repo/.fsmonitor"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$(physical_path "$HOME")"'/repo/.fsmonitor") != null')" = true ]
}

@test "a script that an environment variable makes git run is denied by path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  : >|"$_repo/payload"
  export GIT_EXTERNAL_DIFF="sh $_repo/payload"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/payload") != null')" = true ]
}

@test "a hooks path that is a symbolic link to outside the write roots is denied as written" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$PHYSICAL_TMPDIR/elsewhere"
  ln -s "$PHYSICAL_TMPDIR/elsewhere" "$_repo/linked-hooks"
  git -C "$_repo" config core.hooksPath linked-hooks

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/linked-hooks") != null')" = true ]
}

@test "a configured script that is a symbolic link is denied together with its target" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/tools"
  : >|"$_repo/real.sh"
  ln -s ../real.sh "$_repo/tools/clean"
  git -C "$_repo" config filter.x.clean ./tools/clean

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/tools/clean") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/real.sh") != null')" = true ]
}

@test "an old-style submodule with its git directory inside gets exact denies for hooks and config" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" sub
  rm "$_primary/sub/.git"
  mv "$_primary/.git/modules/sub" "$_primary/sub/.git"
  git config --file "$_primary/sub/.git/config" --unset core.worktree

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.git/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.git/config") != null')" = true ]
  # The pointer-file deny is for a .git file; this one is a directory that git writes into.
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.git") != null')" = false ]
}

@test "a configured path outside the launch directory is not denied" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$PHYSICAL_TMPDIR/shared-hooks"
  git -C "$_repo" config core.hooksPath "$PHYSICAL_TMPDIR/shared-hooks"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | map(select(contains("shared-hooks"))) | length')" = 0 ]
}

@test "a git failure other than not being in a repository stops the launch" {
  local -r EXTRA_TOOLS_DIR="$BATS_TEST_TMPDIR/fakebin"
  mkdir "$EXTRA_TOOLS_DIR"
  printf '#!%s\necho "fatal: detected dubious ownership in repository at /x" >&2\nexit 128\n' "$BASH" \
    >|"$EXTRA_TOOLS_DIR/git"
  chmod 0700 "$EXTRA_TOOLS_DIR/git"

  run_launcher_in "$WORK"

  assert_not_started
  [[ "$stderr" == *"dubious ownership"* ]]
}
