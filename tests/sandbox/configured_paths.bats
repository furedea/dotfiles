#!/usr/bin/env bats
# Executable specifications for how the launcher protects the files that the Git configuration and
# the environment make git run: hooks directories, commands, includes, and config files.

# Each test runs in its own subshell, so the variables it exports reach only the launcher it starts.
# shellcheck disable=SC2030,SC2031

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  load test-helper/launcher
  setup_launcher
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
@test "a GIT_EXEC_PATH inside the launch directory is denied, and one that is the launch directory stops the launch" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/exec"
  export GIT_EXEC_PATH="$_repo/exec"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/exec") != null')" = true ]

  export GIT_EXEC_PATH="$_repo"
  rm "$FAKE_LOG_DIR/settings.json"

  run_launcher_in "$_repo"

  assert_not_started
}

@test "the program of a command is found on PATH, so a directory of that name in the repository stays writable" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/nvim" "$_repo/less"
  git -C "$_repo" config core.editor nvim
  git -C "$_repo" config core.pager "less -R"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/nvim") != null')" = false ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/less") != null')" = false ]
}

@test "a hooks path that is a dangling link is denied together with the directory it points at" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/x"
  ln -s x/hooks "$_repo/link"
  git -C "$_repo" config core.hooksPath link

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/link") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/x/hooks") != null')" = true ]
}

@test "the script of a custom submodule update procedure is denied by path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  : >|"$_repo/update-payload"
  git -C "$_repo" config submodule.sub.update "!sh update-payload"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/update-payload") != null')" = true ]
}

@test "a quote character that is part of a command path is kept" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/pay'load"
  : >|"$_repo/pay'load/run.sh"
  git -C "$_repo" config filter.evil.clean "sh \"./pay'load/run.sh\""

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  jq -e --arg path "$_repo/pay'load/run.sh" '.filesystem.denyWrite | index($path) != null' "$FAKE_LOG_DIR/settings.json"
}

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

@test "a relative script path, a quoted path with a space, and the fallback editor variables are denied by path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/payload dir"
  : >|"$_repo/payload dir/run.sh"
  : >|"$_repo/visual"
  git -C "$_repo" config filter.x.clean "sh scripts/payload"
  git -C "$_repo" config filter.y.clean "sh './payload dir/run.sh'"
  export VISUAL="$_repo/visual"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/scripts/payload") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/payload dir/run.sh") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/visual") != null')" = true ]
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
