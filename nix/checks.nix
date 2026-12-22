# Evaluate configuration contracts in Nix; executable integration remains in Bats.
#
# `evaluation` checks only read option values, so they run on any host: the
# runner derivation is a bare `touch` and the contracts are asserted at
# evaluation time. `darwinOnly` checks build or execute Darwin binaries and
# are exposed for aarch64-darwin alone.
{
  pkgs,
  runner,
  lib,
  home,
  homeConfigurations,
  darwin,
  inputs,
}:
let
  names = packages: map (package: package.pname or package.name) packages;
  versions =
    name: packages:
    map (package: package.version) (builtins.filter (package: (package.pname or "") == name) packages);
  homeNames = names home.home.packages;
  mbp = darwin.mbp.config;
  mba = darwin.mba.config;
  mbpHome = mbp.home-manager.users.kaito;
  mbaHome = mba.home-manager.users.kaito;
  codexPackage = pkgs.callPackage ./packages/codex.nix { };
  agentDesktopPackage = pkgs.callPackage ./packages/agent_desktop.nix { };
  atuinServerPackage =
    inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.callPackage
      ./packages/atuin_server.nix
      { };
  chromeExecutable = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
  antigravityPackage = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.antigravity-cli;
  antigravityWrapperText = lib.concatMapStrings (package: package.text or "") (
    builtins.filter (package: (package.name or "") == "agy") home.home.packages
  );
  homeCodex = builtins.head (
    builtins.filter (package: (package.pname or package.name) == "codex") home.home.packages
  );
  t3Service = mbpHome.launchd.agents.t3-server.config;
  atuinServer = mbpHome.launchd.agents.atuin-server.config;
  atuinServerEnv = atuinServer.EnvironmentVariables;
  atuinSettings = host: host.programs.atuin.settings;
  atuinSyncAddress = "https://mbp.tailbb556b.ts.net:8444";
  t3Package = builtins.head (
    builtins.filter (package: (package.pname or "") == "t3code") mbpHome.home.packages
  );
  t3DesktopPackage = builtins.head (
    builtins.filter (
      package: (package.pname or package.name or "") == "t3code-desktop"
    ) mbpHome.home.packages
  );
  t3Telemetry = import ./t3_telemetry.nix;
  t3PolicyFile = t3Telemetry.policyJson pkgs;
  t3Activation = host: host.system.activationScripts.postActivation.text;
  expectedAppTelemetryHosts = [
    "us.i.posthog.com"
    "us-assets.i.posthog.com"
    "eu.i.posthog.com"
    "eu-assets.i.posthog.com"
    "app.posthog.com"
    "f.kiok.jp"
  ];
  appTelemetryBlockLine =
    host:
    builtins.filter (lib.hasInfix "HOSTS_BLOCK_NAME=app-telemetry-block ") (
      lib.splitString "\n" (t3Activation host)
    );
  appTelemetryBlockedHosts =
    host:
    builtins.filter (word: word != "" && word != "\\") (
      lib.splitString " " (
        lib.last (lib.splitString "/etc/hosts " (lib.head (appTelemetryBlockLine host ++ [ "" ])))
      )
    );
  blocksOnlyAppTelemetryHosts =
    host:
    lib.length (appTelemetryBlockLine host) == 1
    &&
      lib.sort (a: b: a < b) (appTelemetryBlockedHosts host)
      == lib.sort (a: b: a < b) expectedAppTelemetryHosts
    && !(host.environment.etc ? "hosts");
  officePreferences = host: host.system.defaults.CustomUserPreferences."com.microsoft.office" or { };
  officeLimitsTelemetry =
    host:
    let
      office = officePreferences host;
    in
    office.DiagnosticDataTypePreference or null == "ZeroDiagnosticData"
    && office.OfficeExperiencesAnalyzingContentPreference or null == false
    && office.OfficeExperiencesDownloadingContentPreference or null == false
    && office.OptionalConnectedExperiencesPreference or null == false
    && !(office ? ConnectedOfficeExperiencesPreference);
  tinycastPreferences =
    host: host.system.defaults.CustomUserPreferences."com.abueammar.tinycast" or { };
  tinycastDeclaresAppHotkey =
    host: bundleId: keyCode:
    let
      tinycast = tinycastPreferences host;
    in
    builtins.elem bundleId (tinycast.boundAppBundleIDs or [ ])
    &&
      (tinycast."hotkey.app.${bundleId}" or null)
      == ''{"combo":{"_0":{"carbonKeyCode":${toString keyCode},"carbonModifiers":2048}}}'';
  tinycastUnmanagedKeys = [
    "AppleLanguages"
    "AppleShowScrollBars"
    "NSNavPanelExpandedSizeForOpenMode"
    "NSOSPLastRootDirectory"
    "aiDefaultModel"
    "boundQuicklinkIDs"
  ];
  tinycastUnmanagedKeyPrefixes = [
    "NSStatusItem"
    "NSWindow Frame"
  ];
  tinycastManagesStableSettingsOnly =
    host:
    let
      tinycast = tinycastPreferences host;
      retiredBundleIds = [
        "org.nixos.T3 Code (Beta)"
        "com.mitchellh.ghostty"
        "com.openai.codex"
      ];
      activation = host.system.activationScripts.postActivation.text;
    in
    tinycast != { }
    # Retired bundle IDs (the old T3 Code, Ghostty, Codex) neither stay bound nor keep a hotkey.
    && lib.all (
      bundleId:
      !(builtins.elem bundleId (tinycast.boundAppBundleIDs or [ ]))
      && !(tinycast ? "hotkey.app.${bundleId}")
    ) retiredBundleIds
    # CustomUserPreferences never deletes keys, so a stale hotkey of a host migrated earlier is removed on activation.
    && lib.all (
      bundleId:
      lib.hasInfix "defaults delete com.abueammar.tinycast ${lib.escapeShellArg "hotkey.app.${bundleId}"}" activation
    ) retiredBundleIds
    # Window frames, panel state, binary values and the Quicklinks sqlite stay with the app.
    && !(lib.any (key: builtins.hasAttr key tinycast) tinycastUnmanagedKeys)
    && !(lib.any (key: lib.any (prefix: lib.hasPrefix prefix key) tinycastUnmanagedKeyPrefixes) (
      builtins.attrNames tinycast
    ));
  rexPreferences = host: host.system.defaults.CustomUserPreferences."com.superlogical.rex" or { };
  rexStableKeys = [
    "SUAutomaticallyUpdate"
    "SUEnableAutomaticChecks"
    "Workspace.activityGrouping"
    "Workspace.activityGroupingResetToPriority"
    "Workspace.appearance"
    "Workspace.inactivePaneFadeMode"
    "Workspace.launchKeyboardLayoutID"
    "Workspace.lightThemeID"
    "Workspace.sidebarPosition"
    "Workspace.sidebarShowsActivity"
    "Workspace.tabIconTintMode"
    "Workspace.tabStyle"
    "Workspace.terminalFallbackFontNames"
    "Workspace.terminalFontName"
    "Workspace.usesStandardInactiveWindowPaneStyles"
    "rex.developer-mode-enabled"
    "rex.server.automatic-restart-enabled"
    "rex.server.block-plugin-reload-enabled"
    "rex.server.run-mode"
    "rex.server.tailnet-enabled"
    "rex.server.web-client-origin-patterns"
  ];
  rexUnmanagedKeys = [
    "NSNavPanelExpandedSizeForOpenMode"
    "NSOSPLastRootDirectory"
    "Onboarding.firstRun"
    "RexSync.servers"
    "SUHasLaunchedBefore"
    "SULastCheckTime"
    "SUScheduledCheckInterval"
    "SUUpdateGroupIdentifier"
    "Shortcuts.newSessionSwapPrompt"
    "Shortcuts.tabMoveArrowsPrompt"
    "Workspace.customThemes"
    "Workspace.darkThemeID"
    "Workspace.lastFocusedSession"
    "Workspace.programActivitySeen"
    "Workspace.sidebarWidth"
    "rex.local-server.cached-route.v1"
    "rex.sync.hosts-migrated.v1"
  ];
  rexUnmanagedKeyPrefixes = [ "NSWindow Frame" ];
  rexManagesStableSettingsOnly =
    host:
    let
      rex = rexPreferences host;
    in
    lib.all (key: builtins.hasAttr key rex) rexStableKeys
    && rex."rex.server.run-mode" or null == "bundled"
    && rex."Workspace.terminalFontName" or null == "JetBrains Mono"
    && rex."Workspace.terminalFallbackFontNames" or null == [ "Hiragino Sans" ]
    && rex."rex.server.web-client-origin-patterns" or null == [ "https://rex.superlogical.com" ]
    # Window frames, update state, sync state and themes holding host-local IDs stay with the app.
    && !(lib.any (key: builtins.hasAttr key rex) rexUnmanagedKeys)
    && !(lib.any (key: lib.any (prefix: lib.hasPrefix prefix key) rexUnmanagedKeyPrefixes) (
      builtins.attrNames rex
    ));
  t3SetenvAgent = host: host.home-manager.users.kaito.launchd.agents.t3-telemetry-off.config;
  pytestWorkers = import ./pytest_workers.nix;
  pytestWorkersSetenvAgent =
    host: host.home-manager.users.kaito.launchd.agents.pytest-xdist-workers.config;
  t3ServicePath = lib.splitString ":" t3Service.EnvironmentVariables.PATH;
  t3ServiceState = "${mbpHome.home.homeDirectory}/.t3";
  claudePackage = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code;
  unstablePackages = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  sandboxedAgent = import ./sandboxed_agent.nix {
    inherit lib pkgs;
    agentConfig = inputs.agent-config;
    srtPackage = unstablePackages.sandbox-runtime;
    pythonPackage = unstablePackages.python315;
  };
  sandboxedCodex = sandboxedAgent.launcherFor {
    name = "codex";
    package = codexPackage;
    unwrappedVersionQuery = true;
    homeFallbackDir = "~/.cache/sandboxed-agent/codex";
    appServerFilter = sandboxedAgent.codexAppServerFilter;
    deniedTools = sandboxedAgent.codexDeniedTools;
  };
  sandboxedCodexLauncherText = sandboxedCodex.text or "";
  t3ToolsPolicy = builtins.fromJSON (builtins.readFile "${inputs.agent-config}/agents/t3_tools.json");
  t3DeniedTools = lib.unique (
    (lib.concatLists (builtins.attrValues t3ToolsPolicy.denied)) ++ [ "tool_call" ]
  );
  pathSandboxedAgentNames = [
    "dsh"
    "freehand"
    "pi"
  ];
  expectedCodexManagedPaths = [
    "~/.codex/AGENTS.md"
    "~/.codex/config.toml"
    "~/.codex/hooks"
    "~/.codex/hooks.json"
    "~/.codex/rules"
    "~/.codex/skills"
  ];
  freehandPackage = unstablePackages.callPackage ./packages/freehand.nix { };
  sandboxedAgentNames = builtins.attrNames sandboxedAgent.agents;
  sandboxedLaunchers = builtins.filter (
    package: (package ? text) && builtins.elem (package.name or "") sandboxedAgentNames
  ) home.home.packages;
  sandboxedLauncherText =
    name:
    lib.concatMapStrings (package: package.text) (
      builtins.filter (package: package.name == name) sandboxedLaunchers
    );
  # What agent-config declares for every provider that has an OS sandbox; the sandboxed agents must not drift from it.
  declaredSandbox =
    (builtins.fromJSON (builtins.readFile "${inputs.agent-config}/agents/claude/settings.json"))
    .sandbox;
  # Written out here on purpose: the module's own list would make the check agree with itself.
  expectedModelApiHosts = [
    "api.anthropic.com"
    "api.commandcode.ai"
    "api.deepseek.com"
    "api.openai.com"
    "auth.openai.com"
    "chatgpt.com"
    "generativelanguage.googleapis.com"
    "oauth2.googleapis.com"
  ];
  sandboxedAgentPolicyContracts =
    name:
    let
      policy = sandboxedAgent.policyFor name;
      agent = sandboxedAgent.agents.${name};
      inherit (policy) filesystem network;
      includes = expected: actual: builtins.all (entry: builtins.elem entry actual) expected;
      stateDirPrefix = "${agent.stateDir}/";
    in
    {
      "${name}-sandbox-reads-follow-agent-config" =
        includes declaredSandbox.filesystem.denyRead filesystem.denyRead;
      "${name}-sandbox-writes-follow-agent-config" =
        includes declaredSandbox.filesystem.allowWrite filesystem.allowWrite
        # Except the state the agent's own hooks write, which "-sandbox-lets-its-hooks-write-their-state" requires open.
        && includes (lib.subtractLists [
          "~/.local/state/agent-harness/verification"
          "~/.local/state/agent-harness/audit"
          "~/.local/state/agent-harness/test-first"
        ] declaredSandbox.filesystem.denyWrite) filesystem.denyWrite;
      # Reaching only the Claude hosts and the model APIs: nothing else may enter the list.
      "${name}-sandbox-network-is-claude-hosts-plus-model-apis" =
        lib.sort lib.lessThan network.allowedDomains == lib.sort lib.lessThan (
          lib.unique (declaredSandbox.network.allowedDomains ++ expectedModelApiHosts)
        )
        && network.deniedDomains == [ ]
        # Written out here, like the hosts: agent-config widening its sockets must not widen the sandboxed agents unseen.
        &&
          network.allowUnixSockets == [
            "/nix/var/nix/daemon-socket/socket"
            "~/.local/state/agent-platform/run/github-gateway.sock"
          ]
        && network.allowLocalBinding == declaredSandbox.network.allowLocalBinding;
      "${name}-sandbox-denies-sockets-in-gateway-state" =
        !(sandboxAllowsGatewayStateSocket home network.allowUnixSockets);
      "${name}-sandbox-denies-agent-credentials" = includes [
        "~/.ssh"
        "~/.config/gh"
        "~/.config/agent-harness/gh"
      ] filesystem.denyRead;
      # Not covered by agent-config's token patterns: a hyphenated file such as antigravity-oauth-token.
      "${name}-sandbox-denies-hyphenated-oauth-token-files" =
        builtins.elem "**/*oauth-token*" filesystem.denyRead;
      # The Gateway alone holds the write token; agents only connect to its socket, never replace it.
      "${name}-sandbox-keeps-github-gateway-state-private" =
        builtins.elem "~/.local/state/agent-platform/gateway" filesystem.denyRead
        && includes [
          "~/.local/state/agent-platform/gateway"
          "~/.local/state/agent-platform/run"
        ] filesystem.denyWrite;
      "${name}-sandbox-protects-git-and-hook-state" = includes [
        "~/**/.git/config"
        "~/**/.git/hooks"
        "~/**/.git/worktrees/*/config.worktree"
        "~/.local/state/agent-harness/model-rules"
        "~/.local/state/agent-harness/trusted-owners"
      ] filesystem.denyWrite;
      # The agent's hooks run inside srt, so the state they write must not be denied, or SessionStart cannot
      # register the session and every tool call fails. Written out here, apart from the module's own list.
      "${name}-sandbox-lets-its-hooks-write-their-state" =
        builtins.elem "~/.local/state/agent-harness" filesystem.allowWrite
        && builtins.all (path: !(builtins.elem path filesystem.denyWrite)) [
          "~/.local/state/agent-harness"
          "~/.local/state/agent-harness/verification"
          "~/.local/state/agent-harness/audit"
          "~/.local/state/agent-harness/test-first"
        ];
      # The agent writes its own state, but not what agent-harness deploys into it (its hook manifest and bridge).
      # An agent agent-harness has no provider for (Freehand) gets nothing deployed, so nothing there is managed.
      # The test is whether the provider option exists, not whether it is enabled: once agent-harness can deploy
      # into an agent's state, its paths must be listed before that provider is ever switched on.
      "${name}-sandbox-state-writable-except-deployed-files" =
        builtins.elem agent.stateDir filesystem.allowWrite
        && (agent.managedPaths != [ ]) == (home.programs.agent-harness ? ${name})
        && builtins.all (
          path: lib.hasPrefix stateDirPrefix path && builtins.elem path filesystem.denyWrite
        ) agent.managedPaths
        && !(builtins.elem agent.stateDir filesystem.denyWrite);
      # allowPty would let the agent open every /dev/ttys* the user owns and inject input into an unsandboxed shell.
      # The launcher hands the agent its own terminal as /dev/tty instead, which srt's profile already allows ioctl on.
      "${name}-sandbox-opens-no-other-terminal" = !(policy.allowPty or false);
      "${name}-sandbox-has-no-broad-write-root" =
        !(builtins.any (root: builtins.elem root filesystem.allowWrite) [
          "/"
          "~"
          "~/"
          "."
        ])
        && !(policy.filesystem ? disabled);
    };
  lsp = home.launchd.agents.lspmux;
  lspSettings =
    builtins.fromTOML
      home.home.file."Library/Application Support/lspmux/config.toml".text;
  telemetryOptOuts = {
    GH_TELEMETRY = "disabled";
    GH_STACK_NO_UPDATE_NOTIFIER = "1";
    HOMEBREW_NO_ANALYTICS = "1";
    DSH_TELEMETRY_DISABLED = "1";
    AGENT_BROWSER_NO_VERSION_CHECK = "1";
  };
  omlxServiceEnvPaths = [
    ".homebrew/services/omlx.env"
    ".config/homebrew/services/omlx.env"
  ];
  telemetryOptOutExports = lib.mapAttrsToList (
    name: value: "export ${name}=${value}"
  ) telemetryOptOuts;
  agentHarness = home.programs.agent-harness;
  # agent-harness keeps its composition private: like its module, read the profile's source settings
  # at evaluation time and overlay the Home Manager settings, which is what it renders.
  agentSourceTree =
    let
      tree = agentHarness.source.tree or agentHarness.source;
      profileTree = tree + "/profiles/${agentHarness.profile}";
    in
    if builtins.pathExists profileTree then profileTree else tree;
  composedAgentSettings = {
    claude = lib.recursiveUpdate (builtins.fromJSON (
      builtins.readFile (agentSourceTree + "/claude/settings.json")
    )) agentHarness.claude.settings;
    codex = lib.recursiveUpdate (builtins.fromTOML (
      builtins.readFile (agentSourceTree + "/codex/config.toml")
    )) agentHarness.codex.settings;
    antigravity = lib.recursiveUpdate (
      if builtins.pathExists (agentSourceTree + "/antigravity/settings.json") then
        builtins.fromJSON (builtins.readFile (agentSourceTree + "/antigravity/settings.json"))
      else
        { }
    ) agentHarness.antigravity.settings;
  };
  codexSettings = composedAgentSettings.codex;
  lspmuxSocket = "${home.home.homeDirectory}/Library/Application Support/lspmux/lspmux.sock";
  serviceNames = config: builtins.attrNames config.launchd.agents;
  zedSettingLines = map lib.trim (lib.splitString "\n" (builtins.readFile ../zed/settings.json));
  hasAll = expected: actual: builtins.all (value: builtins.elem value actual) expected;
  shellEditorDefinitions = [
    "export EDITOR="
    "export VISUAL="
  ];
  shellConfigs = map builtins.readFile [
    ../bash/.bashrc
    ../zsh/zshrc
  ];
  noSecrets =
    environment:
    builtins.all (
      name: builtins.match ".*(token|password|credential|secret).*" (lib.toLower name) == null
    ) (builtins.attrNames environment);
  cacheTrusted =
    config:
    (config.nix.settings.extra-substituters or [ ]) == [ "https://cache.numtide.com" ]
    &&
      (config.nix.settings.extra-trusted-public-keys or [ ])
      == [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
  check =
    name: contracts:
    let
      failures = builtins.attrNames (lib.filterAttrs (_: valid: !valid) contracts);
    in
    assert lib.assertMsg (failures == [ ]) (
      "Failed dotfiles contracts: " + lib.concatStringsSep ", " failures
    );
    runner.runCommand name { passthru = { inherit contracts; }; } ''
      touch "$out"
    '';
  nvimLogFile = "${home.xdg.stateHome}/agent-harness/nvim.log";
  # Agents keep the gh config dir they had under agent-harness; dotfiles sets GH_CONFIG_DIR to it for Claude, Codex and Antigravity.
  ghConfigDir = "${home.home.homeDirectory}/.config/agent-harness/gh";
  agentGithubTokenJob = host: host.launchd.agents.agent-github-token.config;
  gatewayStateDir = host: "${host.xdg.stateHome}/agent-platform/gateway";
  gatewaySocket = host: "${host.xdg.stateHome}/agent-platform/run/github-gateway.sock";
  # The text refers to the mint script's store path; reading it as data needs the context dropped.
  gatewayConfig =
    host: builtins.fromJSON (builtins.unsafeDiscardStringContext (gatewayConfigFile host).text);
  gatewayStepUpMintCommand = host: (gatewayConfig host).gateway.step_up.mint_command;
  # Sandbox policies can spell the private state directory with either ~ or an absolute path.
  sandboxAllowsGatewayStateSocket =
    host: allowedSockets:
    let
      stateDir = gatewayStateDir host;
      tildeStateDir = "~/${lib.removePrefix "${host.home.homeDirectory}/" stateDir}";
    in
    builtins.any (
      socket: lib.hasPrefix stateDir socket || lib.hasPrefix tildeStateDir socket
    ) allowedSockets;
  gatewayTokenJob = host: host.launchd.agents.github-gateway-token.config;
  gatewayService = host: host.launchd.agents.github-gateway.config;
  gatewayConfigFile = host: host.xdg.configFile."agent-platform/github_gateway.json";
  automationPython =
    inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.python315;
  harnessDoctorPackage =
    host:
    builtins.head (
      builtins.filter (package: (package.name or "") == "harness-doctor") host.home.packages
    );
  harnessDoctorSettingsParser = pkgs.writeText "parse_harness_doctor_settings.py" ''
    import sys
    from importlib import util
    from pathlib import Path

    spec = util.spec_from_file_location("harness_doctor", sys.argv[1])
    module = util.module_from_spec(spec)
    sys.modules["harness_doctor"] = module
    spec.loader.exec_module(module)
    checks = module.load_config(Path(sys.argv[2])).checks
    names = [check.name for check in checks]
    assert names == ["agent-harness-verify", "macos-bats", "t3-tools", "spotlight-skips-ghq", "spotlight-skips-go", "spotlight-skips-pnpm", "spotlight-skips-claude", "spotlight-skips-codex", "launchd-jobs"], names
    verify = next(check for check in checks if check.name == "agent-harness-verify")
    verify_providers = [
        verify.argv[i + 1] for i, arg in enumerate(verify.argv[:-1]) if arg == "--provider"
    ]
    assert verify_providers == ${builtins.toJSON agentHarness.enabledProviders}, verify_providers
    assert "devin" not in verify_providers, verify_providers
    spotlight = [check for check in checks if check.name.startswith("spotlight-skips-")]
    spotlight_paths = [check.argv[1].removeprefix("${home.home.homeDirectory}/") for check in spotlight]
    assert spotlight_paths == ["ghq", "go", "Library/pnpm", "Library/Application Support/Claude", "Library/Application Support/Codex"], spotlight_paths
    assert all(len(check.argv) == 3 for check in spotlight)
  '';
  # Only the stamp paths and wrapper are read here, so the doctor's interpreter is never evaluated.
  harnessDoctorFor =
    host:
    import ./harness_doctor.nix {
      inherit pkgs;
      python = null;
      stateDir = "${host.xdg.stateHome}/harness-doctor";
    };
  agentPlatformPackages = inputs.agent-platform.packages.${pkgs.stdenv.hostPlatform.system};
  githubAppKey = "${home.home.homeDirectory}/.ssh/github_app.pem";
  # A deny entry covers the key when it names the key or a directory above it, in any spelling the harnesses accept.
  denyCoversGithubAppKey =
    entry:
    let
      inner = lib.removeSuffix ")" (lib.removePrefix "read_file(" (lib.removePrefix "Read(" entry));
      absolute =
        if lib.hasPrefix "//" inner then
          lib.removePrefix "/" inner
        else if lib.hasPrefix "~/" inner then
          "${home.home.homeDirectory}/${lib.removePrefix "~/" inner}"
        else
          inner;
      path = lib.removeSuffix "/**" absolute;
    in
    path == githubAppKey || lib.hasPrefix "${path}/" githubAppKey;
  anyDenyCoversGithubAppKey =
    prefix: entries:
    builtins.any denyCoversGithubAppKey (builtins.filter (lib.hasPrefix prefix) entries);
  # Claude Code reads `Read(/path)` relative to the project; only `Read(//path)` is absolute.
  claudeReadDenyCoversGithubAppKey =
    entries:
    anyDenyCoversGithubAppKey "Read(" (
      builtins.filter (entry: !(lib.hasPrefix "Read(/" entry && !(lib.hasPrefix "Read(//" entry))) entries
    );
  claudeSettings = composedAgentSettings.claude;
  claudeEnv = claudeSettings.env;
  codexEnv = codexSettings.shell_environment_policy.set;
  # Forcing the derivation path evaluates the whole system without building it.
  evaluatesToDerivation =
    config:
    lib.hasSuffix ".drv" (builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath);
  # T3 settings fixtures and the documents the user chose for them (Issue #489, step 5).
  t3StopRule = {
    key = "ctrl+c";
    command = "thread.stop";
    when = "turnRunning && !terminalFocus";
  };
  t3MaximizeRule = {
    key = "mod+alt+m";
    command = "rightPanel.toggleMaximized";
    when = "rightPanelOpen";
  };
  t3UnrelatedRule = {
    key = "mod+b";
    command = "sidebar.toggle";
  };
  t3ManagedClientSettings = {
    notificationMode = "notifications-and-sound";
    inAppNotificationsEnabled = true;
    confirmThreadUnpin = true;
    confirmThreadArchive = true;
    confirmThreadDelete = true;
    confirmQuit = "double-click";
    language = "ja";
    fontFamilyCode = "JetBrains Mono";
    mathRenderingEnabled = true;
    composerRichTextEnabled = false;
    diffLayout = "split";
    browserAutoShowFloatingPreview = false;
  };
  t3ManagedThreadDetails = {
    openIn = false;
    scripts = false;
    servers = false;
    automations = false;
    usage = true;
    context = true;
  };
  t3ManagedServerSettings = {
    enableAgentBrowserAccess = false;
    workflowsEnabled = true;
    defaultAutoPull = true;
    defaultModelSelection = {
      instanceId = "antigravity";
      model = "gemini-4-neon";
      options = [
        {
          id = "thought_level";
          value = "high";
        }
      ];
    };
    # The fallback must name an enabled provider: T3 keeps the default selection when the
    # fallback provider is disabled.
    fallbackModelSelection = {
      instanceId = "claudeAgent";
      model = "claude-opus-5-5";
      options = [
        {
          id = "effort";
          value = "high";
        }
      ];
    };
    defaultRuntimeMode = "full-access";
    snoozeLimitedThreads = true;
    autoResumeLimitedThreads = true;
    addProjectBaseDirectory = "~/ghq";
    ghqCloneLayout = true;
    removeAgentCreditsOnMerge = true;
    pullRequestMergeMethod = "squash";
    # T3 Code launches Codex through the srt wrapper, so full-access is safe (ADR-0059).
    providerInstances.codex.enabled = true;
  };
  t3Fixtures = {
    keybindings = pkgs.writeText "keybindings.json" (
      builtins.toJSON [
        t3UnrelatedRule
        {
          key = "escape";
          command = "thread.stop";
        }
        t3StopRule
        {
          key = "mod+shift+m";
          command = "rightPanel.toggleMaximized";
        }
      ]
    );
    serverSettings = builtins.toJSON {
      providerInstances.antigravity.driver = "antigravity";
      # UI-enabled Codex with unmanaged keys: the merge must keep it enabled and keep the rest.
      providerInstances.codex = {
        driver = "codex";
        displayName = "Codex";
        enabled = true;
      };
      idleCompaction = "onReturn";
      defaultRuntimeMode = "auto";
      storageCleanup = {
        worktreeOnMerge = false;
        worktreeOnArchive = true;
      };
      defaultModelSelection = {
        instanceId = "codex";
        model = "gpt-5";
        options = [
          {
            id = "reasoningEffort";
            value = "high";
          }
        ];
      };
    };
    clientSettings = builtins.toJSON {
      language = "en";
      fontSizeCode = 13;
      threadDetailsItems = {
        openIn = true;
        branch = false;
      };
    };
  };
  t3Expected = {
    mbpKeybindings = builtins.toJSON [
      t3UnrelatedRule
      t3StopRule
      t3MaximizeRule
    ];
    mbpServerSettings = builtins.toJSON (
      t3ManagedServerSettings
      // {
        # The deep merge keeps the fixture's unmanaged provider keys, spelled out in full here.
        providerInstances = {
          antigravity.driver = "antigravity";
          codex = {
            driver = "codex";
            displayName = "Codex";
            enabled = true;
          };
        };
        idleCompaction = "onReturn";
        storageCleanup = {
          worktreeOnMerge = true;
          worktreeOnDelete = true;
          worktreeOnArchive = true;
        };
      }
    );
    mbpClientSettings = builtins.toJSON (
      t3ManagedClientSettings
      // {
        fontSizeCode = 13;
        threadDetailsItems = t3ManagedThreadDetails // {
          branch = false;
        };
      }
    );
    mbpDesktopSettings = builtins.toJSON { localEnvironmentEnabled = false; };
    mbaKeybindings = builtins.toJSON [
      t3StopRule
      t3MaximizeRule
    ];
  };
in
{
  evaluation = {
    sandboxed-agent-policy = check "sandboxed-agent-policy" (
      lib.foldl' (
        contracts: name: contracts // sandboxedAgentPolicyContracts name
      ) { } sandboxedAgentNames
    );

    home-configuration = check "home-configuration" {
      # The composed settings are what the harness renders into settings.json and config.toml.
      agent-claude-env-managed-paths =
        (claudeEnv.NVIM_LOG_FILE or null) == nvimLogFile
        && (claudeEnv.GH_CONFIG_DIR or null) == ghConfigDir;
      agent-codex-env-managed-paths =
        (codexEnv.NVIM_LOG_FILE or null) == nvimLogFile && (codexEnv.GH_CONFIG_DIR or null) == ghConfigDir;
      # T3 Code's Codex runs inside srt, which protects the files agent-harness deploys under ~/.codex.
      codex-sandbox-denies-managed-paths =
        let
          policy = sandboxedAgent.policyFor "codex";
        in
        builtins.elem "~/.codex" policy.filesystem.allowWrite
        && builtins.all (path: builtins.elem path policy.filesystem.denyWrite) expectedCodexManagedPaths
        && builtins.elem "~/.local/state/agent-harness" policy.filesystem.allowWrite;
      # agy settings carry no environment, so its wrapper exports the read-only gh config dir.
      agent-antigravity-env-managed-paths = lib.hasInfix "export GH_CONFIG_DIR=${ghConfigDir}\n" antigravityWrapperText;
      # Every rendered provider with a read-deny surface keeps the App key out of agents' reach.
      github-app-key-covers-every-rendered-provider =
        builtins.attrNames (
          lib.filterAttrs (
            _: provider: builtins.isAttrs provider && (provider.enable or false) && provider ? settings
          ) (removeAttrs agentHarness [ "github" ])
        ) == [
          "antigravity"
          "claude"
          "codex"
        ];
      github-app-key-unreadable-by-claude =
        claudeReadDenyCoversGithubAppKey (claudeSettings.permissions.deny or [ ])
        && anyDenyCoversGithubAppKey "" (claudeSettings.sandbox.filesystem.denyRead or [ ]);
      github-app-key-unreadable-by-codex =
        let
          profile = codexSettings.default_permissions or null;
          filesystem = codexSettings.permissions.${profile}.filesystem or { };
        in
        profile != null
        && builtins.any (name: filesystem.${name} == "deny" && denyCoversGithubAppKey name) (
          builtins.attrNames filesystem
        );
      github-app-key-unreadable-by-antigravity = anyDenyCoversGithubAppKey "read_file(" (
        composedAgentSettings.antigravity.permissions.deny or [ ]
      );
      # The gh config dir holds the minted agent token and the gh guard trusts it, so no agent may write it.
      agent-gh-config-unwritable-by-claude =
        builtins.elem "Edit(~/.config/agent-harness/gh/**)" (claudeSettings.permissions.deny or [ ])
        && builtins.elem "~/.config/agent-harness/gh" (claudeSettings.sandbox.filesystem.denyWrite or [ ]);
      agent-gh-config-unwritable-by-codex =
        let
          profile = codexSettings.default_permissions or null;
          filesystem = codexSettings.permissions.${profile}.filesystem or { };
        in
        profile != null && (filesystem."~/.config/agent-harness/gh" or null) == "read";
      agent-gh-config-unwritable-by-antigravity = builtins.elem "write_file(~/.config/agent-harness/gh)" (
        composedAgentSettings.antigravity.permissions.deny or [ ]
      );
      # dotfiles mints the agents' GitHub App token; agent-harness only keeps a removal notice for its old option.
      agent-harness-github-option-removed = !(builtins.tryEval agentHarness.github).success;
      agent-github-token-job-on-both =
        builtins.all
          (
            host:
            let
              job = agentGithubTokenJob host;
            in
            host.launchd.agents.agent-github-token.enable
            &&
              lib.drop 3 job.ProgramArguments == [
                "--public-only"
                "5354507"
                "${host.home.homeDirectory}/.ssh/github_app.pem"
                ghConfigDir
                "actions=read"
                "contents=read"
                "issues=read"
                "metadata=read"
                "pull_requests=read"
              ]
            && job.RunAtLoad
          )
          [
            mbpHome
            mbaHome
          ];
      # Agents write to GitHub only through the Gateway, so no permission of their gh token can write.
      agent-github-token-read-only = builtins.all (
        argument: !(lib.hasInfix "=" argument) || lib.hasSuffix "=read" argument
      ) (agentGithubTokenJob home).ProgramArguments;
      # Installation tokens live one hour; each run mints a new one, so several runs fit in that hour.
      agent-github-token-refreshes-within-lifetime =
        (agentGithubTokenJob home).StartInterval * 3 < 60 * 60;
      # The Gateway alone holds the write token, in its own job and file, with every write agents need.
      github-gateway-token-job-on-both =
        builtins.all
          (
            host:
            let
              job = gatewayTokenJob host;
            in
            host.launchd.agents.github-gateway-token.enable
            &&
              lib.drop 3 job.ProgramArguments == [
                "--format"
                "raw"
                "5354507"
                "${host.home.homeDirectory}/.ssh/github_app.pem"
                (gatewayStateDir host)
                "actions=write"
                "contents=write"
                "issues=write"
                "metadata=read"
                "pull_requests=write"
              ]
            && job.StartInterval * 3 < 60 * 60
            && job.RunAtLoad
          )
          [
            mbpHome
            mbaHome
          ];
      github-gateway-service-on-both =
        builtins.all
          (
            host:
            let
              service = gatewayService host;
            in
            host.launchd.agents.github-gateway.enable
            && !(host.xdg.configFile ? "agent-platform/auto_merge.json")
            && (host.home.sessionVariables.GITHUB_GATEWAY_SOCKET or null) == gatewaySocket host
            &&
              service.ProgramArguments == [
                (lib.getExe agentPlatformPackages.github-gateway)
                "--config"
                "${host.xdg.configHome}/agent-platform/github_gateway.json"
              ]
            && service.KeepAlive
            && service.RunAtLoad
            # The Gateway runs git with the PATH it was started with.
            && builtins.elem "${pkgs.git}/bin" (lib.splitString ":" service.EnvironmentVariables.PATH)
            &&
              gatewayConfig host == {
                socket_path = gatewaySocket host;
                gateway = {
                  token_path = "${gatewayStateDir host}/token";
                  state_dir = "${gatewayStateDir host}/state";
                  mirrors_dir = "${gatewayStateDir host}/mirrors";
                  audit_log_path = "${gatewayStateDir host}/audit.jsonl";
                  trusted_owners = [ "furedea" ];
                  app_login = "furedea-agent[bot]";
                  github_api_url = "https://api.github.com";
                  git_remote_template = "https://github.com/{repository}.git";
                  step_up = {
                    mint_command = [
                      (builtins.head (gatewayStepUpMintCommand host))
                      "--format"
                      "raw"
                      "--repository"
                      "{name}"
                      "5354507"
                      "${host.home.homeDirectory}/.ssh/github_app.pem"
                      "{token_dir}"
                      "contents=write"
                      "workflows=write"
                      "metadata=read"
                    ];
                  };
                  auto_merge = {
                    enabled = false;
                    allowed_pr_types = [ ];
                    required_labels = [ ];
                    blocked_labels = [ ];
                    blocked_repositories = [ ];
                    blocked_paths = [ ];
                  };
                };
              }
          )
          [
            mbpHome
            mbaHome
          ];
      # A workflow-changing push waits for the owner, so the token agents' pushes use never holds `workflows`.
      github-gateway-regular-token-has-no-workflows =
        builtins.all
          (
            host:
            !(builtins.any (lib.hasPrefix "workflows=") (
              (gatewayTokenJob host).ProgramArguments ++ (agentGithubTokenJob host).ProgramArguments
            ))
          )
          [
            mbpHome
            mbaHome
          ];
      # `workflows=write` exists only in the step-up mint command, which also limits the token to one repository.
      github-gateway-workflows-write-only-in-step-up =
        builtins.all
          (
            host:
            let
              mintCommand = gatewayStepUpMintCommand host;
              inherit ((gatewayConfig host)) gateway;
              withoutStepUp = (gatewayConfig host) // {
                gateway = removeAttrs gateway [ "step_up" ];
              };
            in
            lib.hasSuffix "-mint_github_app_token" (builtins.head mintCommand)
            && builtins.elem "workflows=write" mintCommand
            && builtins.elem "--repository" mintCommand
            && builtins.elem "{name}" mintCommand
            && !(lib.hasInfix "workflows" (builtins.toJSON withoutStepUp))
            && !(builtins.any (agent: builtins.any (lib.hasInfix "workflows") agent.config.ProgramArguments) (
              builtins.attrValues host.launchd.agents
            ))
          )
          [
            mbpHome
            mbaHome
          ];
      # Claude and Codex take their socket lists from agent-config; the sandboxed agents are checked per policy.
      github-gateway-state-sockets-in-no-agent-sandbox =
        !(sandboxAllowsGatewayStateSocket home (claudeSettings.sandbox.network.allowUnixSockets or [ ]))
        && !(sandboxAllowsGatewayStateSocket home (
          builtins.attrNames (codexSettings.permissions.guarded.network.unix_sockets or { })
        ));
      # The Gateway keeps its write token and mirrors below this directory.
      github-gateway-state-dir-is-created-private =
        builtins.all
          (
            host:
            let
              activation = host.home.activation.githubGatewayDirectories.data;
              stateDir = gatewayStateDir host;
            in
            lib.hasInfix ''mkdir -p "${stateDir}"'' activation
            && lib.hasInfix ''chmod 0700 "${stateDir}"'' activation
          )
          [
            mbpHome
            mbaHome
          ];
      # harness-doctor tells when a token job last succeeded from the stamp its wrapper leaves (#580).
      token-jobs-stamp-their-success =
        builtins.all
          (
            host:
            builtins.all
              (
                job:
                lib.take 2 host.launchd.agents.${job}.config.ProgramArguments
                == (harnessDoctorFor host).stamped job [ ]
              )
              [
                "agent-github-token"
                "github-gateway-token"
              ]
          )
          [
            mbpHome
            mbaHome
          ];
      # The doctor runs weekly on both Macs and again after each switch, started apart from the switch.
      harness-doctor-weekly-and-after-switch =
        builtins.all
          (
            host:
            host.launchd.agents.harness-doctor.enable
            && host.launchd.agents.harness-doctor.config.StartCalendarInterval != [ ]
            && lib.hasInfix "launchctl kickstart" host.home.activation.harnessDoctorAfterSwitch.data
          )
          [
            mbpHome
            mbaHome
          ];
      agent-platform-tools-on-path = hasAll [
        agentPlatformPackages.gh-gw
        agentPlatformPackages.github-gateway
        agentPlatformPackages.gh-auto-merge
      ] home.home.packages;
      # gh-gw finds the Gateway through this variable in agents that skip .zshenv.
      github-gateway-socket-in-agent-envs =
        (claudeEnv.GITHUB_GATEWAY_SOCKET or null) == gatewaySocket home
        && (codexEnv.GITHUB_GATEWAY_SOCKET or null) == gatewaySocket home;
      # Default-on telemetry and update checks stay off in login shells and in agents that skip .zshenv.
      telemetry-opt-outs-in-agent-envs =
        builtins.all (name: (claudeEnv.${name} or null) == telemetryOptOuts.${name}) (
          builtins.attrNames telemetryOptOuts
        )
        && builtins.all (name: (codexEnv.${name} or null) == telemetryOptOuts.${name}) (
          builtins.attrNames telemetryOptOuts
        );
      telemetry-opt-outs-in-zshenv = builtins.all (
        line: lib.hasInfix "${line}\n" (builtins.readFile ../zsh/zshenv)
      ) telemetryOptOutExports;
      # Parallel agent lanes each run `pytest -n auto`; the cap reaches shells, agents and the T3 server.
      pytest-xdist-workers-capped-for-agents =
        builtins.all (env: (env.${pytestWorkers.envName} or null) == pytestWorkers.envValue) [
          claudeEnv
          codexEnv
          t3Service.EnvironmentVariables
        ]
        && lib.hasInfix "export ${pytestWorkers.envName}=${pytestWorkers.envValue}\n" (
          builtins.readFile ../zsh/zshenv
        );
      codex-analytics-disabled =
        (codexSettings.analytics.enabled or true) == false
        && (codexSettings.otel.metrics_exporter or null) == "none"
        && (codexSettings.feedback.enabled or true) == false;
      codex-no-update-check = (codexSettings.check_for_update_on_startup or true) == false;
      omlx-service-no-hub-telemetry = builtins.all (
        path: (home.home.file.${path}.text or null) == "HF_HUB_DISABLE_TELEMETRY=1\n"
      ) omlxServiceEnvPaths;
      # agy accepts --disable_telemetry only after acp; tests/agy runs the script's argument placement.
      # The wrapper runs that script against the real binary and replaces the package on PATH.
      antigravity-telemetry-disabled =
        lib.hasInfix "AGY_BIN=${builtins.unsafeDiscardStringContext "${antigravityPackage}/bin/agy"}\n" antigravityWrapperText
        && lib.hasInfix (builtins.readFile ../scripts/agy/run_agy.sh) antigravityWrapperText
        && lib.hasInfix "set -- acp --disable_telemetry" antigravityWrapperText
        && !(builtins.elem "antigravity-cli" homeNames);
      # The acp profile restore merges settings with the pinned jq, not whatever jq is on PATH.
      antigravity-wrapper-pins-jq = lib.hasInfix "JQ_BIN=${builtins.unsafeDiscardStringContext (lib.getExe pkgs.jq)}\n" antigravityWrapperText;
      claude-feedback-disabled =
        (claudeEnv.DISABLE_FEEDBACK_COMMAND or null) == "1"
        && (claudeEnv.CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY or null) == "1"
        && (claudeSettings.feedbackDrafts or null) == "off"
        && !(claudeEnv ? CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC);
      codex-daemon-auto-start-disabled = (codexSettings.features.daemon_auto_start or true) == false;
      claude-telemetry-disabled =
        (claudeEnv.DISABLE_TELEMETRY or null) == "1"
        && (claudeEnv.DISABLE_ERROR_REPORTING or null) == "1"
        && !(claudeEnv ? CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC);
      gh-config-telemetry-disabled = (home.programs.gh.settings.telemetry or null) == "disabled";
      atuin-no-update-check = (home.programs.atuin.settings.update_check or true) == false;
      # Session capture and sync run through a self-hosted server, never Atuin's cloud (ADR-0053).
      atuin-threads-capture-on-both = builtins.all (host: (atuinSettings host).threads.capture or false) [
        mbpHome
        mbaHome
      ];
      atuin-daemon-managed-by-launchd =
        builtins.all
          (
            host:
            host.programs.atuin.daemon.enable
            && host.launchd.agents ? atuin-daemon
            && !((atuinSettings host).daemon.autostart or false)
          )
          [
            mbpHome
            mbaHome
          ];
      atuin-sync-through-mbp-server =
        builtins.all
          (host: (atuinSettings host).sync_address == atuinSyncAddress && (atuinSettings host).sync.records)
          [
            mbpHome
            mbaHome
          ];
      atuin-never-syncs-with-cloud =
        builtins.all (host: !(lib.hasInfix "atuin.sh" (atuinSettings host).sync_address))
          [
            mbpHome
            mbaHome
          ];
      atuin-server-only-on-mbp =
        mbpHome.launchd.agents ? atuin-server && !(mbaHome.launchd.agents ? atuin-server);
      atuin-server-loopback = atuinServerEnv.ATUIN_HOST == "127.0.0.1";
      atuin-server-own-port =
        atuinServerEnv.ATUIN_PORT == "8888"
        && atuinSyncAddress != "https://mbp.tailbb556b.ts.net:8443"
        && lib.hasSuffix ":8444" atuinSyncAddress;
      atuin-server-registration-closed = atuinServerEnv.ATUIN_OPEN_REGISTRATION == "false";
      atuin-server-sqlite-under-state =
        lib.hasPrefix "sqlite://${mbpHome.xdg.stateHome}/atuin-server/" atuinServerEnv.ATUIN_DB_URI
        && atuinServerEnv.ATUIN_CONFIG_DIR == "${mbpHome.xdg.stateHome}/atuin-server";
      atuin-server-runs-pinned-server-binary =
        lib.hasSuffix "/bin/atuin-server" (builtins.head atuinServer.ProgramArguments)
        && builtins.elemAt atuinServer.ProgramArguments 1 == "start";
      atuin-server-same-version-as-client =
        let
          serverPackage = builtins.head (
            builtins.filter (package: (package.pname or "") == "atuin") mbpHome.home.packages
          );
        in
        lib.hasInfix "-atuin-server-${serverPackage.version}/" (builtins.head atuinServer.ProgramArguments);
      atuin-server-no-environment-credentials = noSecrets atuinServerEnv;
      atuin-server-directory-activation =
        mbpHome.home.activation ? atuinServerDirectory && !(mbaHome.home.activation ? atuinServerDirectory);
      lazygit-no-update-check = (home.programs.lazygit.settings.update.method or null) == "never";
      lspmux-unix-socket-only =
        (lspSettings.listen or null) == lspmuxSocket && (lspSettings.connect or null) == lspmuxSocket;
      carapace-no-uninstalled-bridge = !(lib.hasInfix "inshellisense" (builtins.readFile ../zsh/zshrc));
      # Herdr is gone with its integrations; agents run in T3 Code and get no external hooks.
      herdr-removed =
        !(builtins.elem "herdr" homeNames)
        && !(home.home.activation ? herdrConfigReload)
        && !(home.home.file ? ".config/herdr/config.toml")
        && builtins.attrNames home.programs.agent-harness.hooks == [ ];
      # Sandboxed agents cannot write ~/.local/state/nvim, so Neovim would drop nvim.log in the workspace.
      agent-nvim-log-in-writable-state =
        let
          claude = claudeSettings;
        in
        claude.env.NVIM_LOG_FILE == nvimLogFile
        && builtins.elem "~/.local/state/agent-harness" claude.sandbox.filesystem.allowWrite;
      github-stacked-pr-extension =
        names home.programs.gh.extensions == [
          "gh-stack"
          "gh-dash"
        ];
      mosh-removed = !(builtins.elem "mosh" homeNames);
      neovim-nix-managed-plugin-loader = names home.programs.neovim.plugins == [ "lazy.nvim" ];
      yazi-bats-icon =
        (home.programs.yazi.theme.icon.prepend_exts or [ ]) == [
          {
            name = "bats";
            text = "";
          }
        ];
      ssh-no-keychain-loader = !(home.launchd.agents ? ssh-agent-loader);
      # ~/.ssh/config holds private host details and stays out of this public repository.
      ssh-client-config-unmanaged = !(home.home.file ? ".ssh/config");
      git-leaves-local-commits-and-tags-unsigned =
        !(home.programs.git.settings.commit.gpgsign or false)
        && !(home.programs.git.settings.tag.gpgsign or false)
        && !(home.programs.git.settings ? gpg)
        && !(home.programs.git.settings.user ? signingkey);
      # A global fsmonitor left one daemon per repository running (71 seen) and loaded fseventsd,
      # while `git status` takes about 10 ms without it (Issue #586). It must be absent, not
      # merely false, so the global config carries no fsmonitor setting at all.
      git-fsmonitor-off =
        !(home.programs.git.settings.core ? fsmonitor)
        && (home.programs.git.settings.core.untrackedCache or false) == true;
      ssh-identity-creation-left-to-user = !(home.home.activation ? sshKeyGen);
      zsh-cache-after-startup-links = home.home.activation.zshCache.after == [ "linkGeneration" ];
      global-language-toolchains = hasAll [
        "python3"
        "uv"
        "nodejs"
        "zizmor"
        "pnpm"
        "cargo"
        "rustc"
        "clippy"
        "rustfmt"
      ] homeNames;
      pnpm-shared-virtual-store =
        home.xdg.configFile."pnpm/config.yaml".text == ''
          storeDir: ${home.xdg.dataHome}/pnpm/store
          enableGlobalVirtualStore: true
          updateNotifier: false
        '';
      no-mutable-language-installers =
        !(builtins.elem "rustup" homeNames)
        && !(home.home.activation ? rustupInit)
        && !(home.home.activation ? uvPythonInstall);
      managed-automation-python =
        toString home.xdg.configFile."dotfiles/bin/python3".source
        == lib.getExe inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.python315;
      agent-packages =
        builtins.filter (
          name:
          builtins.elem name [
            "agy"
            "claude-code"
            "codex"
          ]
        ) homeNames == [
          "agy"
          "claude-code"
          "codex"
        ];
      automation-cli-packages =
        versions "agent-browser" home.home.packages != [ ]
        && versions "agent-desktop" home.home.packages == [ agentDesktopPackage.version ];
      automation-cli-skills = hasAll [
        "agent-browser"
        "agent-desktop"
      ] (builtins.attrNames home.programs.agent-harness.skills);
      # agent-browser on Darwin bundles no browser; it must point at the cask-installed Chrome.
      agent-browser-uses-cask-chrome =
        lib.hasInfix ''export AGENT_BROWSER_EXECUTABLE_PATH="${chromeExecutable}"'' (
          builtins.readFile ../zsh/zshenv
        )
        && lib.hasInfix ''"google-chrome"'' mbp.homebrew.brewfile;
      # Building codexPackage runs its install check: the vendor Developer ID signature must survive.
      codex-official-signed-release =
        lib.hasInfix "/releases/download/rust-v${codexPackage.version}/" codexPackage.src.url
        && homeCodex.outPath == codexPackage.outPath;
      no-unguarded-agent-packages = !(builtins.elem "opencode" homeNames);
      # The editor formats with the dprint config treefmt checks commits with.
      editor-dprint-config-from-treefmt =
        toString home.home.file."dprint.json".source == toString
          (import ./lint_tools.nix {
            inherit lib pkgs;
            inherit (inputs) treefmt-config;
          }).dprintConfig;
      # The agents' post-edit hook runs `uv run --frozen ruff` in a uv project, and ruff left this
      # repository's uv.lock for treefmt, so uv must find ruff on PATH.
      post-edit-hook-ruff-on-path = builtins.elem "ruff" homeNames;
      # lefthook before 2.1.6 runs hook commands under a pty, which agent sandboxes deny.
      sandbox-compatible-git-hooks =
        let
          lefthookVersions = versions "lefthook" home.home.packages;
        in
        lefthookVersions != [ ]
        && builtins.all (version: lib.versionAtLeast version "2.1.6") lefthookVersions;
      commit-message-alias-avoids-removed-codex-flag =
        !(lib.hasInfix "--full-auto" home.programs.git.settings.alias.cc);
      shared-agent-input =
        inputs ? llm-agents
        && !(inputs ? nix-claude-code)
        && !(inputs ? codex-cli-nix)
        && !(inputs ? herdr);
      terminal-browser-version = versions "terminal-browser" home.home.packages == [ "0.6.0" ];
      czg-pinned-commitlint-config =
        let
          pinned =
            command:
            builtins.match ".*@commitlint/config-conventional@[0-9]+\\.[0-9]+\\.[0-9]+ .*" command != null;
          lazygitCommands = map (entry: entry.command) (home.programs.lazygit.settings.customCommands or [ ]);
        in
        lazygitCommands != [ ]
        && builtins.all pinned lazygitCommands
        && builtins.any pinned (lib.splitString "\n" (builtins.readFile ../zsh/zshrc));
      lspmux-persistent = lsp.enable && lsp.config.RunAtLoad && lsp.config.KeepAlive;
      lspmux-server =
        lib.hasPrefix "/nix/store/" (builtins.head lsp.config.ProgramArguments)
        && builtins.elemAt lsp.config.ProgramArguments 1 == "server"
        && builtins.elem "lspmux" homeNames;
      rust-analyzer-unwrapped = lib.hasInfix "rust-analyzer-unwrapped" (
        toString home.home.file.".local/bin/rust-analyzer".source
      );
      lspmux-timeout = lspSettings.instance_timeout == 300;
      zed-settings-linked = (home.home.file.".config/zed/settings.json" or { }) ? source;
      zed-telemetry-disabled = hasAll [
        "\"diagnostics\": false,"
        "\"metrics\": false,"
      ] zedSettingLines;
      lspmux-project-environment = hasAll [
        "PATH"
        "RUSTUP_TOOLCHAIN"
        "RUSTC"
        "RUST_SRC_PATH"
        "NIX_CFLAGS_COMPILE"
        "SDKROOT"
      ] lspSettings.pass_environment;
    };

    host-configuration = check "host-configuration" {
      binary-cache-trust = cacheTrusted mbp && cacheTrusted mba;
      no-shell-specific-editor-defaults = builtins.all (
        source: builtins.all (definition: !(lib.hasInfix definition source)) shellEditorDefinitions
      ) shellConfigs;
      zsh-user-owned-completion = !mba.programs.zsh.enableGlobalCompInit;
      zsh-no-bash-completion = !mba.programs.zsh.enableBashCompletion;
      zsh-starship-prompt = mba.programs.zsh.promptInit == "";
      no-homebrew-zsh-integration = !mba.nix-homebrew.enableZshIntegration;
      no-homebrew-moshi = builtins.all (host: !(lib.hasInfix "moshi" host.homebrew.brewfile)) [
        mbp
        mba
      ];
      homebrew-analytics-disabled =
        (mbp.homebrew.onActivation.extraEnv.HOMEBREW_NO_ANALYTICS or null) == "1"
        && (mba.homebrew.onActivation.extraEnv.HOMEBREW_NO_ANALYTICS or null) == "1";
      homebrew-on-activation-no-upgrade =
        mbp.homebrew.onActivation.upgrade == false && mba.homebrew.onActivation.upgrade == false;
      blender-not-installed-by-homebrew =
        !(builtins.elem "blender" mbp.homebrew.casks) && !(builtins.elem "blender" mba.homebrew.casks);
      brew-upgrade-weekly-launchd-agent =
        mbpHome.launchd.agents.brew-upgrade.enable
        && mbaHome.launchd.agents.brew-upgrade.enable
        &&
          mbpHome.launchd.agents.brew-upgrade.config.ProgramArguments == [
            "/opt/homebrew/bin/brew"
            "upgrade"
          ]
        &&
          mbaHome.launchd.agents.brew-upgrade.config.ProgramArguments == [
            "/opt/homebrew/bin/brew"
            "upgrade"
          ]
        && mbpHome.launchd.agents.brew-upgrade.config.EnvironmentVariables.HOMEBREW_NO_ANALYTICS == "1"
        && mbaHome.launchd.agents.brew-upgrade.config.EnvironmentVariables.HOMEBREW_NO_ANALYTICS == "1"
        &&
          mbpHome.launchd.agents.brew-upgrade.config.EnvironmentVariables.HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS
          == "1"
        &&
          mbaHome.launchd.agents.brew-upgrade.config.EnvironmentVariables.HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS
          == "1";
      no-homebrew-unused-apps = !(lib.hasInfix ''"firefox"'' mbp.homebrew.brewfile);
      # tinycast resolves from homebrew/cask; no third-party tap is trusted for it.
      tinycast-from-official-cask =
        lib.hasInfix ''cask "tinycast"'' mbp.homebrew.brewfile
        && !(lib.hasInfix "abue-ammar" mbp.homebrew.brewfile);
      # Claude Desktop (Projects) comes from homebrew/cask, which serves Anthropic's own build.
      claude-desktop-cask-on-both-hosts =
        builtins.all (host: lib.hasInfix ''cask "claude"'' host.homebrew.brewfile)
          [
            mbp
            mba
          ];
      app-telemetry-hosts-blocked-only =
        blocksOnlyAppTelemetryHosts mbp && blocksOnlyAppTelemetryHosts mba;
      office-telemetry-limited = officeLimitsTelemetry mbp && officeLimitsTelemetry mba;
      tinycast-t3-code-hotkey =
        tinycastDeclaresAppHotkey mbp "org.nixos.t3code-desktop" 38
        && tinycastDeclaresAppHotkey mba "org.nixos.t3code-desktop" 38;
      tinycast-rex-hotkey =
        tinycastDeclaresAppHotkey mbp "com.superlogical.rex" 40
        && tinycastDeclaresAppHotkey mba "com.superlogical.rex" 40;
      tinycast-manages-stable-settings-only =
        tinycastManagesStableSettingsOnly mbp && tinycastManagesStableSettingsOnly mba;
      # Build outputs and agent worktrees stay out of the file index; the built-in ignores stay too.
      tinycast-file-search-skips-dev-outputs =
        builtins.all
          (
            host:
            let
              tinycast = tinycastPreferences host;
            in
            tinycast.fileSearchIgnorePatterns or [ ] == [
              "~/.t3"
              "target"
              ".pnpm-store"
              ".direnv"
              "result"
            ]
            && !(tinycast ? fileSearchRemovedDefaultPatterns)
          )
          [
            mbp
            mba
          ];
      # Apps started from the Dock, the T3 desktop app among them, inherit launchd's environment.
      pytest-xdist-workers-setenv-agent-on-both =
        builtins.all
          (
            host:
            let
              agent = pytestWorkersSetenvAgent host;
            in
            agent.ProgramArguments == [
              "/bin/launchctl"
              "setenv"
              pytestWorkers.envName
              pytestWorkers.envValue
            ]
            && agent.RunAtLoad
            && agent.KeepAlive == null
          )
          [
            mbp
            mba
          ];
      rex-manages-stable-settings-only =
        rexManagesStableSettingsOnly mbp && rexManagesStableSettingsOnly mba;
      noninteractive-homebrew-cleanup = mbp.homebrew.onActivation.extraFlags == [ "--force" ];
      no-moshi-hook-package =
        builtins.all
          (
            home:
            !(builtins.elem "moshi-hook" (names home.home.packages))
            && !(home.home.file ? ".local/bin/moshi-hook")
          )
          [
            mbpHome
            mbaHome
          ];
      no-moshi-hook-launchd-agent =
        builtins.all
          (
            home:
            builtins.filter (name: lib.hasPrefix "moshi" name) (builtins.attrNames home.launchd.agents) == [ ]
          )
          [
            mbpHome
            mbaHome
          ];
      standalone-home-services-match-host =
        builtins.all
          (
            host:
            serviceNames homeConfigurations."kaito@${host}".config
            == serviceNames darwin.${host}.config.home-manager.users.kaito
          )
          [
            "mbp"
            "mba"
          ];
      t3-service-only-on-mbp =
        mbpHome.launchd.agents ? t3-server && !(mbaHome.launchd.agents ? t3-server);
      t3-service-login-launcher =
        t3Service.RunAtLoad
        && t3Service.LimitLoadToSessionType == "Aqua"
        &&
          t3Service.ProgramArguments == [
            (lib.getExe' t3Package "t3")
            "serve"
            "--no-browser"
          ];
      # Exit 78 (the desktop owns ~/.t3) must not restart in a tight loop.
      t3-service-throttled-restart = t3Service.KeepAlive && t3Service.ThrottleInterval == 60;
      t3-service-existing-state = t3Service.EnvironmentVariables.T3CODE_HOME == t3ServiceState;
      t3-service-github-gateway-socket =
        (t3Service.EnvironmentVariables.GITHUB_GATEWAY_SOCKET or null) == gatewaySocket mbpHome;
      t3-service-packaged-workflows =
        let
          policyJson = t3Service.EnvironmentVariables.T3_ISSUE_TO_PR or null;
          policy = builtins.fromJSON policyJson;
          repos = map (entry: entry.repository) policy.repositories;
        in
        (t3Service.EnvironmentVariables.T3CODE_WORKFLOWS or null) == "${agentPlatformPackages.t3-workflows}"
        && builtins.isString policyJson
        && policy.trusted_owners == [ "furedea" ]
        &&
          policy.trusted_authors == [
            "U_kgDOB-EKtQ"
            "BOT_kgDOFH54dg"
          ]
        &&
          policy.trusted_labelers == [
            "U_kgDOB-EKtQ"
            "BOT_kgDOFH54dg"
          ]
        && policy.concurrency == 6
        && policy.model.instance_id == "codex"
        && policy.model.name == "gpt-6.3-astra"
        &&
          policy.model.options == [
            {
              id = "reasoningEffort";
              value = "xhigh";
            }
          ]
        && builtins.length repos == 15
        && builtins.elem "furedea/agent-config" repos
        && builtins.elem "furedea/dotfiles" repos
        && builtins.elem "furedea/reusable-workflows" repos
        && !(mbaHome.home.sessionVariables ? T3CODE_WORKFLOWS);
      t3-service-loopback = t3Service.EnvironmentVariables.T3CODE_HOST == "127.0.0.1";
      t3-service-own-port =
        t3Service.EnvironmentVariables.T3CODE_PORT == "3774"
        && t3Service.EnvironmentVariables.T3CODE_PORT != "3773";
      t3-service-home = t3Service.EnvironmentVariables.HOME == mbpHome.home.homeDirectory;
      t3-service-path-profiles = hasAll [
        "/etc/profiles/per-user/kaito/bin"
        "/run/current-system/sw/bin"
      ] t3ServicePath;
      t3-service-path-providers =
        hasAll [
          (lib.makeBinPath [ claudePackage ])
          (lib.makeBinPath [ sandboxedCodex ])
        ] t3ServicePath
        && !(builtins.elem (lib.makeBinPath [ codexPackage ]) t3ServicePath);
      # T3 Code's providerPackages carries the srt-wrapped Codex; the home `codex` stays the signed release.
      t3-provider-codex-is-srt-wrapped =
        builtins.any (package: package.outPath == sandboxedCodex.outPath) t3Package.providerPackages
        && !(builtins.any (package: package.outPath == codexPackage.outPath) t3Package.providerPackages)
        && homeCodex.outPath == codexPackage.outPath
        &&
          builtins.filter (package: (package ? text) && (package.name or "") == "codex") home.home.packages
          == [ ];
      t3-service-path-tailscale = builtins.elem "/usr/local/bin" t3ServicePath;
      t3-service-logs-under-state =
        lib.hasPrefix "${t3ServiceState}/userdata/logs/" t3Service.StandardOutPath
        && lib.hasPrefix "${t3ServiceState}/userdata/logs/" t3Service.StandardErrorPath;
      t3-service-log-directory-activation =
        mbpHome.home.activation ? t3LogDirectory && !(mbaHome.home.activation ? t3LogDirectory);
      t3-service-no-environment-credentials = noSecrets t3Service.EnvironmentVariables;
      # T3 Code telemetry stays off in four layers (ADR-0048): config, policy, hosts, setenv.
      t3-telemetry-service-env = t3Service.EnvironmentVariables.${t3Telemetry.envName} == "false";
      t3-telemetry-service-otel-disabled =
        t3Service.EnvironmentVariables.T3CODE_OTEL_SDK_DISABLED == "true";
      # DO_NOT_TRACK=1 takes precedence over T3CODE_TELEMETRY_ENABLED from T3 0.1.13 on.
      t3-telemetry-service-do-not-track = (t3Service.EnvironmentVariables.DO_NOT_TRACK or null) == "1";
      t3-telemetry-zshenv-do-not-track = lib.hasInfix "export DO_NOT_TRACK=1\n" (
        builtins.readFile ../zsh/zshenv
      );
      t3-telemetry-zshenv-otel-disabled =
        lib.hasInfix "export T3CODE_OTEL_SDK_DISABLED=true\n" (builtins.readFile ../zsh/zshenv)
        && !(lib.hasInfix "export OTEL_SDK_DISABLED" (builtins.readFile ../zsh/zshenv));
      t3-telemetry-zshenv-env = lib.hasInfix "export T3CODE_TELEMETRY_ENABLED=false\n" (
        builtins.readFile ../zsh/zshenv
      );
      # T3 Connect is unused (ADR-0045) and Nix owns updates; `clients` stays open for the phone.
      t3-telemetry-policy-content =
        t3Telemetry.policy == {
          schemaVersion = 1;
          organization = "dotfiles";
          limits = {
            telemetry = false;
            connect = false;
            updates.mode = "off";
          };
          settings."agentFeedback.mode" = {
            value = "off";
            locked = true;
          };
        };
      # The file that activation installs is the one t3-policy-accepted validates.
      t3-telemetry-policy-checked-file-installed =
        builtins.all
          (host: lib.hasInfix (builtins.unsafeDiscardStringContext "${t3PolicyFile}") (t3Activation host))
          [
            mbp
            mba
          ];
      t3-telemetry-policy-installed-root-owned =
        builtins.all
          (
            host:
            let
              text = t3Activation host;
            in
            lib.hasInfix "/usr/bin/install -d -o root -g wheel -m 0755 \"/Library/Application Support/T3Code\"" text
            && lib.hasInfix "/usr/bin/install -o root -g wheel -m 0644" text
            && lib.hasInfix "\"/Library/Application Support/T3Code/policy.json\"" text
          )
          [
            mbp
            mba
          ];
      t3-telemetry-hosts-blocked-on-both =
        builtins.all
          (
            host:
            lib.hasInfix "update_hosts_block /etc/hosts" (t3Activation host)
            && builtins.all (name: lib.hasInfix name (t3Activation host)) [
              "ingest.t3.codes"
              "api.axiom.co"
              "relay.t3.codes"
            ]
          )
          [
            mbp
            mba
          ];
      t3-telemetry-setenv-agent-on-both =
        builtins.all
          (
            host:
            let
              agent = t3SetenvAgent host;
            in
            agent.ProgramArguments == [
              "/bin/sh"
              "-c"
              "/bin/launchctl setenv T3CODE_TELEMETRY_ENABLED false && /bin/launchctl setenv T3CODE_OTEL_SDK_DISABLED true && /bin/launchctl setenv DO_NOT_TRACK 1"
            ]
            && agent.RunAtLoad
            && agent.KeepAlive == null
          )
          [
            mbp
            mba
          ];
      t3-telemetry-check-on-both =
        builtins.all (host: host.home-manager.users.kaito.home.activation ? t3TelemetryCheck)
          [
            mbp
            mba
          ];
      t3-service-mbp-stays-awake-on-charger =
        lib.hasInfix "pmset -c sleep 0" mbp.system.activationScripts.postActivation.text
        && !(lib.hasInfix "pmset -c sleep 0" mba.system.activationScripts.postActivation.text);
      nogon-absent =
        !(mbp.launchd.user.agents ? hister)
        && !(mba.launchd.user.agents ? hister)
        && !(mbp.services.hister.enable or false)
        && !(mba.services.hister.enable or false)
        &&
          lib.all
            (
              host:
              !(builtins.elem "nogon" (names host.home.packages))
              && !(builtins.elem "hister" (names host.home.packages))
              && !(host.home.file ? "Library/Preferences/hister/config.yml")
            )
            [
              mbpHome
              mbaHome
            ];
    };

    # A broken module option in any host fails here, long before a switch builds it.
    system-configurations = check "system-configurations" {
      # pi, dsh, and Freehand run only through the launchers: no unsandboxed binary of any of them reaches PATH.
      sandboxed-agents-launch-through-srt =
        builtins.sort builtins.lessThan (map (package: package.name) sandboxedLaunchers) == [
          "dsh"
          "freehand"
          "pi"
        ]
        # A raw agent package (no launcher script text) would shadow or collide with its launcher.
        &&
          builtins.filter (
            package:
            builtins.elem (package.pname or package.name or "") (
              pathSandboxedAgentNames
              ++ [
                "freehand-ai"
                "pi-coding-agent"
              ]
            )
            && !(package ? text)
          ) home.home.packages == [ ]
        && builtins.all (
          name:
          let
            text = sandboxedLauncherText name;
          in
          lib.hasInfix "SANDBOX_AGENT_NAME=${name}\n" text
          && lib.hasInfix "SANDBOX_SRT_BIN=${builtins.unsafeDiscardStringContext (lib.getExe unstablePackages.sandbox-runtime)}\n" text
          && lib.hasInfix "SANDBOX_POLICY=${builtins.unsafeDiscardStringContext "${sandboxedAgent.policyFileFor name}"}\n" text
          && lib.hasInfix (builtins.readFile ../scripts/sandbox/run_sandboxed_agent.sh) text
          && lib.hasInfix "SANDBOX_LIBRARY_DIR=${builtins.unsafeDiscardStringContext "${../scripts/sandbox}"}\n" text
        ) pathSandboxedAgentNames
        # T3 Code, not the user's PATH, gets the srt-wrapped Codex.
        &&
          builtins.filter (package: (package ? text) && (package.name or "") == "codex") home.home.packages
          == [ ]
        && lib.hasInfix "SANDBOX_AGENT_NAME=codex\n" sandboxedCodexLauncherText
        && lib.hasInfix "SANDBOX_APP_SERVER_FILTER=${builtins.unsafeDiscardStringContext "${sandboxedAgent.codexAppServerFilter}"}\n" sandboxedCodexLauncherText
        && lib.hasInfix "SANDBOX_CODEX_DENIED_TOOLS=${lib.escapeShellArg (builtins.toJSON t3DeniedTools)}\n" sandboxedCodexLauncherText
        && lib.all (tool: lib.hasInfix tool sandboxedCodexLauncherText) (
          lib.concatLists (builtins.attrValues t3ToolsPolicy.denied)
        )
        && lib.hasInfix "SANDBOX_CODEX_DENIED_TOOLS" sandboxedCodexLauncherText
        && !(lib.hasInfix "SANDBOX_CODEX_DENIED_TOOLS" (sandboxedLauncherText "pi"))
        && !(lib.hasInfix "SANDBOX_CODEX_DENIED_TOOLS" (sandboxedLauncherText "dsh"))
        && !(lib.hasInfix "SANDBOX_CODEX_DENIED_TOOLS" (sandboxedLauncherText "freehand"))
        && homeCodex.outPath == codexPackage.outPath
        && !(homeCodex ? text)
        && lib.hasInfix "SANDBOX_HOME_FALLBACK_DIR='~/.cache/sandboxed-agent/codex'\n" sandboxedCodexLauncherText
        && lib.hasInfix "SANDBOX_POLICY=${builtins.unsafeDiscardStringContext "${sandboxedAgent.policyFileFor "codex"}"}\n" sandboxedCodexLauncherText;
      # SDK 2.x drops the x-api-key header Freehand's API-key sign-in needs. Pinning anthropic in the whole Python
      # set, not only in Freehand's own list, keeps any dependency that later needs it on the same 1.x.
      freehand-python-set-pins-anthropic-1 = lib.hasPrefix "1." (
        freehandPackage.passthru.python.pkgs.anthropic.version or ""
      );
      sandboxed-agent-binaries =
        lib.hasInfix "SANDBOX_AGENT_BIN=${builtins.unsafeDiscardStringContext "${unstablePackages.pi-coding-agent}/bin/pi"}\n" (
          sandboxedLauncherText "pi"
        )
        && lib.hasInfix "SANDBOX_AGENT_BIN=${builtins.unsafeDiscardStringContext "${inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.dsh}/bin/dsh"}\n" (
          sandboxedLauncherText "dsh"
        )
        && lib.hasInfix "SANDBOX_AGENT_BIN=${builtins.unsafeDiscardStringContext "${freehandPackage}/bin/freehand"}\n" (
          sandboxedLauncherText "freehand"
        )
        && lib.hasInfix "SANDBOX_AGENT_BIN=${builtins.unsafeDiscardStringContext "${codexPackage}/bin/codex"}\n" sandboxedCodexLauncherText
        && lib.hasInfix "SANDBOX_VERSION_QUERY_UNWRAPPED=1\n" sandboxedCodexLauncherText;
      # srt blocks com.apple.pasteboard.1, so pi cannot copy through pbpaste; write-only OSC 52 is its TUI clipboard
      # path. Only pi's launcher sets it, and a caller's own value wins over the default the launcher supplies.
      pi-launcher-copies-by-osc52 =
        lib.hasInfix "export PI_CLIPBOARD_OSC52=\"\${PI_CLIPBOARD_OSC52:-1}\"\n" (
          sandboxedLauncherText "pi"
        )
        && !(lib.hasInfix "PI_CLIPBOARD_OSC52" (sandboxedLauncherText "dsh"))
        && !(lib.hasInfix "PI_CLIPBOARD_OSC52" (sandboxedLauncherText "freehand"));
      # Claude's sandbox section is the declaration the sandboxed agents read; an overlay on it would split the two.
      sandbox-declaration-not-overlaid = composedAgentSettings.claude.sandbox == declaredSandbox;
      # The launcher is written against this srt: argument quoting after "--", settings read from /dev/fd/N,
      # the ioctl on /dev/tty that the terminal hand-over relies on, and the deny semantics, which only
      # tests/sandbox/enforcement.bats (macOS, not in CI) exercises. A newer srt fails here until that file has
      # been run on a Mac and this version is raised. It is the version the launcher was written against, not one
      # that has been run on a Mac yet.
      sandbox-runtime-pinned-to-the-reviewed-version =
        unstablePackages.sandbox-runtime.version == "0.0.83";
      # Without maxTokens pi caps output at the extension's 32768 and reasoning can use all of it; without a mapped
      # value pi does not offer `max`. Written out here on purpose: the module's own values would agree with themselves.
      pi-command-code-models =
        let
          overrides =
            (builtins.fromJSON home.home.file.".pi/agent/models.json".text)
            .providers.command-code.modelOverrides;
        in
        overrides."meta/muse-ember-1.1:free" == {
          maxTokens = 524288;
          thinkingLevelMap.max = "max";
        }
        &&
          overrides."deepseek/deepseek-v4.1-flash" == {
            maxTokens = 393216;
          };
      pi-command-code-extension-pinned =
        lib.hasPrefix "0.3."
          home.home.file.".pi/agent/extensions/commandcode-provider".source.version;
      mbp-system-evaluates = evaluatesToDerivation mbp;
      mba-system-evaluates = evaluatesToDerivation mba;
    };
  };

  # These build or run Darwin binaries, so they cannot execute on a Linux runner.
  darwinOnly = {
    # gh-gw selects the service schema by file name. Validate the actual Home Manager file.
    github-gateway-config = pkgs.runCommand "github-gateway-config" { } ''
      ln -s ${(gatewayConfigFile home).source} github_gateway.json
      ${lib.getExe agentPlatformPackages.gh-gw} config validate --config github_gateway.json
      touch "$out"
    '';

    # Building the package runs the vendor signature check on the release binary.
    codex-official-signed = codexPackage;

    # The blacklisted CA bundle fails to build once nixpkgs drops a listed root, which evaluation alone misses.
    ca-certificate-bundle = mbp.environment.etc."ssl/certs/ca-certificates.crt".source;

    # The launchd agent runs bin/atuin-server with these variables: it must exist, read them, bind loopback and refuse registration.
    atuin-server-smoke =
      pkgs.runCommand "atuin-server-smoke"
        {
          nativeBuildInputs = [ pkgs.curl ];
          # The darwin build sandbox denies loopback sockets without this.
          __darwinAllowLocalNetworking = true;
        }
        ''
          export ATUIN_CONFIG_DIR="$PWD/config" ATUIN_DB_URI="sqlite://$PWD/server.db"
          export ATUIN_HOST=${atuinServerEnv.ATUIN_HOST} ATUIN_PORT=18991
          export ATUIN_OPEN_REGISTRATION=${atuinServerEnv.ATUIN_OPEN_REGISTRATION}
          mkdir -p "$ATUIN_CONFIG_DIR"
          ${lib.getExe' atuinServerPackage "atuin-server"} start &
          server=$!
          trap 'kill $server' EXIT
          for _ in $(seq 50); do
            curl -fs "http://$ATUIN_HOST:$ATUIN_PORT/" >/dev/null && break
            sleep 0.2
          done
          curl -fs "http://$ATUIN_HOST:$ATUIN_PORT/" | grep -q '"version":"${atuinServerPackage.version}"'
          code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' \
            -d '{"username":"x","email":"x@example.com","password":"pw"}' "http://$ATUIN_HOST:$ATUIN_PORT/register")
          test "$code" = 400
          test -f server.db
          touch $out
        '';

    # Each host's doctor settings parse with the doctor's own loader, so a key Nix and Python
    # name differently fails here instead of in the weekly launchd run.
    harness-doctor-settings = pkgs.runCommand "harness-doctor-settings" { } ''
      ${lib.concatMapStrings
        (host: ''
          ${lib.getExe automationPython} -I -B ${harnessDoctorSettingsParser} \
            ${(harnessDoctorFor host).script} ${(harnessDoctorPackage host).settingsFile}
        '')
        [
          mbpHome
          mbaHome
        ]
      }
      touch $out
    '';

    # The Bats specification again, with the script limited to the tools the launchd job pins
    # (curl stays faked), so a tool the job does not ship fails here instead of in launchd.
    agent-github-token-script =
      pkgs.runCommand "agent-github-token-script"
        {
          nativeBuildInputs = [
            pkgs.bats
            pkgs.coreutils
            pkgs.findutils
            pkgs.gnused
            pkgs.jq
            pkgs.openssl
          ];
          src = lib.fileset.toSource {
            root = ../.;
            fileset = lib.fileset.unions [
              ../scripts/github-app-token
              ../tests/github-app-token
            ];
          };
          MINT_TOOLS_PATH = lib.makeBinPath (
            builtins.filter (tool: tool != pkgs.curl) (import ./agent_github_token.nix pkgs).tools
          );
        }
        ''
          bats "$src/tests/github-app-token"
          touch $out
        '';

    # The launcher's Bats specification, plus the policies the Nix module declares, which it must accept
    # with every protection it requires. srt is faked: enforcement itself needs an unsandboxed macOS.
    sandboxed-agent-launcher =
      pkgs.runCommand "sandboxed-agent-launcher"
        {
          nativeBuildInputs = [
            pkgs.bats
            pkgs.git
            pkgs.jq
          ];
          src = lib.fileset.toSource {
            root = ../.;
            fileset = lib.fileset.unions [
              ../scripts/sandbox
              ../tests/sandbox
            ];
          };
          # The launcher runs with exactly the tools it ships; the Bats run must not reach for others.
          SANDBOX_TEST_TOOLS_PATH = lib.makeBinPath sandboxedAgent.tools;
          DECLARED_POLICY_PI = sandboxedAgent.policyFileFor "pi";
          DECLARED_POLICY_DSH = sandboxedAgent.policyFileFor "dsh";
          DECLARED_POLICY_FREEHAND = sandboxedAgent.policyFileFor "freehand";
          DECLARED_POLICY_CODEX = sandboxedAgent.policyFileFor "codex";
        }
        ''
          bats --filter-tags '!macos' --print-output-on-failure "$src/tests/sandbox"
          touch $out
        '';

    # Building the package runs versionCheckHook against agent-desktop --version.
    agent-desktop-release = agentDesktopPackage;

    # Building the package runs versionCheckHook against freehand --version and imports the pinned anthropic 1.x.
    freehand-release = freehandPackage;

    # Runs the pinned agent-harness Codex sync on a fixture config: the Nix value alone does not show
    # what reaches the user's ~/.codex/config.toml (the sync owns which keys are written).
    codex-config-sync =
      pkgs.runCommand "codex-config-sync"
        {
          nativeBuildInputs = [ pkgs.python3 ];
          agentHarness = lib.getExe home.programs.agent-harness.package;
          generated = (pkgs.formats.toml { }).generate "codex-config.toml" codexSettings;
          fixture = ''
            [projects."/fixture/project"]
            trust_level = "trusted"

            [analytics]
            enabled = true
          '';
        }
        ''
          set -euo pipefail
          mkdir -p target
          printf '%s' "$fixture" >target/config.toml
          "$agentHarness" sync-config --provider codex --source "$generated" --target target/config.toml
          python3 - target/config.toml <<'PY'
          import sys, tomllib
          with open(sys.argv[1], "rb") as f:
              c = tomllib.load(f)
          expected = {
              "analytics.enabled": c.get("analytics", {}).get("enabled") is False,
              "otel.metrics_exporter": c.get("otel", {}).get("metrics_exporter") == "none",
              "feedback.enabled": c.get("feedback", {}).get("enabled") is False,
              "check_for_update_on_startup": c.get("check_for_update_on_startup") is False,
              "features.daemon_auto_start": c.get("features", {}).get("daemon_auto_start") is False,
              "unrelated key kept": c.get("projects", {}).get("/fixture/project", {}).get("trust_level") == "trusted",
          }
          bad = [k for k, ok in expected.items() if not ok]
          if bad:
              sys.exit("sync left wrong values: " + ", ".join(bad) + "\n" + str(c))
          PY
          touch "$out"
        '';

    # Runs each host's real activation on fixture homes: T3 also writes these files from its UI.
    t3-settings-merge =
      pkgs.runCommand "t3-settings-merge"
        {
          nativeBuildInputs = [ pkgs.jq ];
          mbpActivation = mbpHome.home.activation.t3Settings.data;
          mbaActivation = mbaHome.home.activation.t3Settings.data;
          inherit (t3Fixtures) keybindings serverSettings clientSettings;
          expectedMbpKeybindings = t3Expected.mbpKeybindings;
          expectedMbpServerSettings = t3Expected.mbpServerSettings;
          expectedMbpClientSettings = t3Expected.mbpClientSettings;
          expectedMbpDesktopSettings = t3Expected.mbpDesktopSettings;
          expectedMbaKeybindings = t3Expected.mbaKeybindings;
        }
        ''
          set -euo pipefail
          activate() {
            local home="$1" activation="$2"
            (
              export HOME="$home"
              run() { "$@"; }
              eval "$activation"
            )
          }
          equals() {
            local file="$1" expected="$2"
            [ -f "$file" ] && [ ! -L "$file" ]
            jq -e --argjson expected "$expected" '. == $expected' "$file" >/dev/null || {
              echo "unexpected $file: $(cat "$file")" >&2
              exit 1
            }
          }

          mbp="$PWD/mbp/.t3/userdata"
          mkdir -p "$mbp"
          ln -s "$keybindings" "$mbp/keybindings.json"
          printf '%s' "$serverSettings" >"$mbp/settings.json"
          chmod 0600 "$mbp/settings.json"
          printf '%s' "$clientSettings" >"$mbp/client-settings.json"
          activate "$PWD/mbp" "$mbpActivation"
          equals "$mbp/keybindings.json" "$expectedMbpKeybindings"
          equals "$mbp/settings.json" "$expectedMbpServerSettings"
          equals "$mbp/client-settings.json" "$expectedMbpClientSettings"
          equals "$mbp/desktop-settings.json" "$expectedMbpDesktopSettings"
          cmp "$keybindings" ${t3Fixtures.keybindings}
          # The merge never widens a file's permissions; new files are private to the user.
          [ "$(stat -c %a "$mbp/settings.json")" = 600 ]
          [ "$(stat -c %a "$mbp/desktop-settings.json")" = 600 ]

          before=$(cat "$mbp"/*.json | sha256sum)
          activate "$PWD/mbp" "$mbpActivation"
          [ "$(cat "$mbp"/*.json | sha256sum)" = "$before" ]

          mba="$PWD/mba/.t3/userdata"
          mkdir -p "$mba"
          printf '%s' "$serverSettings" >"$mba/settings.json"
          printf '{not json' >"$mba/client-settings.json"
          activate "$PWD/mba" "$mbaActivation"
          [ "$(cat "$mba/settings.json")" = "$serverSettings" ]
          [ ! -e "$mba/desktop-settings.json" ]
          [ "$(cat "$mba/client-settings.json")" = '{not json' ]
          equals "$mba/keybindings.json" "$expectedMbaKeybindings"

          touch "$out"
        '';

    # pi finds an extension directory by the entry points in its package.json, so the pinned package must still declare one.
    pi-command-code-extension-entry =
      pkgs.runCommand "pi-command-code-extension-entry"
        {
          nativeBuildInputs = [ pkgs.jq ];
          extension = home.home.file.".pi/agent/extensions/commandcode-provider".source;
        }
        ''
          jq -e '.pi.extensions == ["./index.ts"]' "$extension/package.json" >/dev/null
          [ -f "$extension/index.ts" ]
          touch "$out"
        '';

    # pi rewrites settings.json itself, so the activation must declare the levels and the codemode tool, keep
    # the default model written by agent-harness, and keep what pi or the owner saved otherwise.
    pi-command-code-settings =
      pkgs.runCommand "pi-command-code-settings"
        {
          nativeBuildInputs = [ pkgs.jq ];
          activation = mbpHome.home.activation.piCommandCodeSettings.data;
        }
        ''
          set -euo pipefail
          activate() {
            (
              export HOME="$PWD/home"
              eval "$activation"
            )
          }
          settings="$PWD/home/.pi/agent/settings.json"
          levels() { jq -c '.modelThinkingLevels' "$settings"; }

          # A first run creates the file with both levels and codemode added to the default tools, and leaves
          # the default provider, model, and thinking level to agent-harness.
          activate
          jq -e '(has("defaultProvider") | not)
            and (has("defaultModel") | not)
            and (has("defaultThinkingLevel") | not)
            and .defaultTools == ["+codemode"]
            and .codemode.mode == "on"' "$settings" >/dev/null
          [ "$(levels)" = '{"command-code/deepseek/deepseek-v4.1-flash":"high","command-code/meta/muse-ember-1.1:free":"max"}' ]

          # Other keys survive, the default model stays as agent-harness wrote it, a level pi saved wins, codemode
          # is added after the tool entries pi or the owner saved, and a repeat run changes nothing.
          printf '{"defaultProvider":"openai-codex","defaultModel":"gpt-5.6-luna","defaultThinkingLevel":"high","theme":"dark","defaultTools":["read","+grep","-write"],"codemode":{"mode":"only","inlineBudget":1234},"modelThinkingLevels":{"command-code/meta/muse-ember-1.1:free":"high","other/m":"low"}}' >"$settings"
          activate
          jq -e '.defaultProvider == "openai-codex"
            and .defaultModel == "gpt-5.6-luna"
            and .defaultThinkingLevel == "high"
            and .theme == "dark"
            and .defaultTools == ["read", "+grep", "-write", "+codemode"]
            and .codemode.mode == "on"
            and .codemode.inlineBudget == 1234
            and .modelThinkingLevels["command-code/meta/muse-ember-1.1:free"] == "high"
            and .modelThinkingLevels["command-code/deepseek/deepseek-v4.1-flash"] == "high"
            and .modelThinkingLevels["other/m"] == "low"' "$settings" >/dev/null
          before=$(sha256sum "$settings")
          activate
          [ "$(sha256sum "$settings")" = "$before" ]

          # A codemode entry the owner removed is re-enabled, and the entries that remain keep their order.
          printf '{"defaultTools":["-codemode","+grep"]}' >"$settings"
          activate
          jq -e '.defaultTools == ["+grep", "+codemode"]' "$settings" >/dev/null

          # A file that is not JSON is left alone, and no temporary file stays behind.
          printf '{not json' >"$settings"
          activate 2>/dev/null
          [ "$(cat "$settings")" = '{not json' ]
          [ "$(ls "$PWD/home/.pi/agent")" = settings.json ]

          touch "$out"
        '';

    # macOS names the Dock and Cmd+Tab entry after the bundle of the running binary, so the
    # launcher must exec the Electron inside the T3 bundle with the llm-agents wrapper's environment.
    t3-desktop-app-bundle =
      pkgs.runCommand "t3-desktop-app-bundle"
        {
          nativeBuildInputs = [ pkgs.cctools ];
          app = "${t3DesktopPackage}/Applications/T3 Code (Beta).app";
          upstreamApp = "${t3Package.desktop}/Applications/T3 Code (Beta).app";
          upstreamLauncher = "${t3Package.desktop}/bin/t3code-desktop";
          unwrappedLauncher = "${t3Package.unwrapped.desktop}/bin/t3code-desktop";
          appDirectory = "${t3Package.unwrapped.desktop}/libexec/t3code/apps/desktop";
          wrappedCodex = lib.makeBinPath [ sandboxedCodex ];
        }
        ''
          info() { /usr/bin/plutil -extract "$2" raw -o - "$1/Contents/Info.plist"; }
          wrapperPath() { strings "$1" | sed -n "s/^ *--prefix 'PATH' ':' '\(.*\)' .*$/\1/p"; }
          test "$(info "$app" CFBundleName)" = 'T3 Code (Beta)'
          test "$(info "$app" CFBundleDisplayName)" = 'T3 Code (Beta)'
          # Apple allows only letters, digits, "-" and "." in a bundle identifier.
          info "$app" CFBundleIdentifier | grep -qxE '[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+'
          info "$app" CFBundleIdentifier | grep -qF t3code
          cmp "$app/Contents/Resources/$(info "$app" CFBundleIconFile)" "$upstreamApp/Contents/Resources/t3code.icns"

          launcher="$app/Contents/MacOS/$(info "$app" CFBundleExecutable)"
          test -f "$launcher" && test -x "$launcher" && test ! -L "$launcher"
          strings "$launcher" | grep -qF "$app/Contents/MacOS/Electron"
          strings "$launcher" | grep -qF "$appDirectory"
          test -n "$(wrapperPath "$upstreamLauncher")"
          test "$(wrapperPath "$launcher")" = "$(wrapperPath "$upstreamLauncher")"
          wrapperPath "$launcher" | tr ':' '\n' | grep -qxF "$wrappedCodex"
          # llm-agents' launchers default telemetry off; the copied Electron needs the same defaults.
          strings "$launcher" | grep -qF -- "--set-default 'T3CODE_TELEMETRY_ENABLED' 'false'"
          strings "$launcher" | grep -qF -- "--set-default 'DO_NOT_TRACK' '1'"

          # Electron looks its helpers up as "Electron Helper*.app".
          test -x "$app/Contents/Frameworks/Electron Helper.app/Contents/MacOS/Electron Helper"
          upstreamElectron=$(strings "$unwrappedLauncher" | grep -m1 -oE '/nix/store/[^ ]*-electron-[^/ ]*/bin/electron')
          test "$(info "$app" CFBundleVersion)" = "$(info "''${upstreamElectron%/bin/electron}/Applications/Electron.app" CFBundleVersion)"

          /usr/bin/codesign --verify --deep --strict "$app"
          touch "$out"
        '';

    # T3 refuses to start on a policy it cannot decode (unknown key, wrong value), so the installed
    # T3 validates the generated file before a switch can install it.
    t3-policy-accepted =
      pkgs.runCommand "t3-policy-accepted"
        {
          t3 = lib.getExe' t3Package "t3";
          policy = t3PolicyFile;
        }
        ''
          export HOME="$TMPDIR"
          "$t3" policy check "$policy"
          touch "$out"
        '';

    # Skills are generated by running the installed Darwin CLIs, so only a build proves the bundled text.
    automation-cli-skills =
      pkgs.runCommand "automation-cli-skills"
        {
          browserSkill = home.programs.agent-harness.skills.agent-browser;
          desktopSkill = home.programs.agent-harness.skills.agent-desktop;
        }
        ''
          grep -qx 'name: agent-browser' "$browserSkill/SKILL.md"
          grep -q 'agent-browser snapshot' "$browserSkill/SKILL.md"
          grep -qx 'name: agent-desktop' "$desktopSkill/SKILL.md"
          grep -q 'agent-desktop snapshot' "$desktopSkill/SKILL.md"
          # Only a plain single call escapes the sandbox, so the local rules must precede the upstream body.
          for skill in "$browserSkill" "$desktopSkill"; do
            awk '
              /^---$/ { fences++; next }
              fences == 2 && NF { print; exit }
            ' "$skill/SKILL.md" | grep -qx '## Local rules'
            grep -q 'one .* command per Bash call' "$skill/SKILL.md"
          done
          grep -q -- '--session <name>' "$browserSkill/SKILL.md"
          grep -q -- '--app <name>' "$desktopSkill/SKILL.md"
          touch "$out"
        '';
  };
}
