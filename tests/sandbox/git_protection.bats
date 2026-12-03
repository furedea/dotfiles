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
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/commondir") != null')" = true ]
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

@test "a .git file that points at a missing git directory stops the launch" {
  mkdir "$WORK/broken"
  printf 'gitdir: %s/missing\n' "$WORK" >|"$WORK/broken/.git"

  run_launcher_in "$WORK/broken"

  assert_not_started
  # Older git answers "not a git repository", so the launcher's own search finds the .git; newer git
  # fails on the gitfile itself, which the launcher reports as an inspection failure. Both refuse.
  [[ "$stderr" == *"not usable by git"* || "$stderr" == *"git could not inspect the repository"* ]]
}
