{
  config,
  pkgs,
  lib,
  username,
  dotfilesDir,
  unstable,
  llm-agents,
  agent-harness,
  agent-config,
  agent-platform,
  treefmt-config,
  system,
  enableT3Service,
  enableAtuinServer,
  ...
}:
let
  omlxServiceEnv = ''
    HF_HUB_DISABLE_TELEMETRY=1
  '';
  link = path: config.lib.file.mkOutOfStoreSymlink "${dotfilesDir}/${path}";
  esaCliPackage = pkgs.callPackage ../packages/esa_cli.nix { };
  ghStackPackage = unstable.gh-stack;
  gitWtPackage = unstable.callPackage ../packages/git_wt.nix { gitWt = unstable.git-wt; };
  rootsPackage = pkgs.callPackage ../packages/roots.nix { };
  terminalBrowserPackage = pkgs.callPackage ../packages/terminal_browser.nix { };
  nodejsPackage = unstable.nodejs_24;
  uvPackage = unstable.uv;
  lintTools = import ../lint_tools.nix { inherit lib pkgs treefmt-config; };
  codexPackage = pkgs.callPackage ../packages/codex.nix { };
  claudePackage = llm-agents.packages.${system}.claude-code;
  antigravityCliPackage = llm-agents.packages.${system}.antigravity-cli;
  agentBrowserPackage = llm-agents.packages.${system}.agent-browser;
  dshPackage = llm-agents.packages.${system}.dsh;
  # pi, dsh, and Freehand start with no OS sandbox of their own, so the launchers on PATH run each of them,
  # with every tool, hook and child process, inside srt under the policy agent-config declares (#535).
  sandboxedAgent = import ../sandboxed_agent.nix {
    inherit lib pkgs;
    agentConfig = agent-config;
    srtPackage = unstable.sandbox-runtime;
    pythonPackage = unstable.python315;
  };
  piCommandCode = import ../pi_command_code.nix { inherit lib pkgs; };
  sandboxedPi = sandboxedAgent.launcherFor {
    name = "pi";
    package = unstable.pi-coding-agent;
    unwrappedVersionQuery = true;
    osc52Clipboard = true;
  };
  sandboxedDsh = sandboxedAgent.launcherFor {
    name = "dsh";
    package = dshPackage;
  };
  sandboxedFreehand = sandboxedAgent.launcherFor {
    name = "freehand";
    package = unstable.callPackage ../packages/freehand.nix { };
  };
  # Only T3 Code launches Codex through srt: its full-access default drops Codex's own Seatbelt. The terminal
  # codex stays the unwrapped signed release so standalone `codex exec -s read-only` keeps its own sandbox.
  sandboxedCodex = sandboxedAgent.launcherFor {
    name = "codex";
    package = codexPackage;
    unwrappedVersionQuery = true;
    homeFallbackDir = "~/.cache/sandboxed-agent/codex";
    appServerFilter = sandboxedAgent.codexAppServerFilter;
    deniedTools = sandboxedAgent.codexDeniedTools;
  };
  # Replace llm-agents' ad-hoc signed Codex on T3's PATH with the srt-wrapped signed release (ADR-0041, ADR-0059).
  t3codeUpstream = llm-agents.packages.${system}.t3code;
  t3codePackage = t3codeUpstream.override {
    providerPackages = [
      sandboxedCodex
    ]
    ++ lib.filter (provider: (provider.pname or "") != "codex") t3codeUpstream.providerPackages;
  };
  # The server bundle that the telemetry check scans is t3codePackage.unwrapped; the wrapper holds only bin/.
  # The Dock shows T3, not Electron, only when the bundle holds the Electron it runs (#494).
  # llm-agents builds T3 against the Electron of its own nixpkgs, not the dotfiles one.
  t3codeDesktopPackage = pkgs.callPackage ../packages/t3code_desktop.nix {
    inherit (llm-agents.inputs.nixpkgs.legacyPackages.${system}) electron_44;
    t3code = t3codePackage;
  };
  agentDesktopPackage = pkgs.callPackage ../packages/agent_desktop.nix { };
  agentHarnessPackage = agent-harness.packages.${system}.default;
  # jev-lint judges the model rules that agent-config's Stop hook runs (furedea/agent-config#74).
  jevLintPackage = agent-config.packages.${system}.jev-lint;
  lspmuxSocket = "${config.home.homeDirectory}/Library/Application Support/lspmux/lspmux.sock";
  nvimLogFile = "${config.xdg.stateHome}/agent-harness/nvim.log";
  # Agents run gh from this config dir with a one-hour GitHub App token; GH_CONFIG_DIR below points here.
  # It reads public repositories only; every GitHub write and private read goes through the Gateway.
  agentGithubToken = {
    appId = 5354507;
    privateKeyPath = "${config.home.homeDirectory}/.ssh/github_app.pem";
    configDir = "${config.home.homeDirectory}/.config/agent-harness/gh";
    # What agents read with gh and git: CI runs, code, Issues, PRs. New App permissions stay out until listed here.
    permissions = [
      "actions=read"
      "contents=read"
      "issues=read"
      "metadata=read"
      "pull_requests=read"
    ];
    # Each run mints a fresh token, so a quarter hour leaves three retries before the current one expires.
    intervalSecs = 15 * 60;
  };
  mintGithubAppToken = pkgs.writeShellScript "mint_github_app_token" ''
    export TOOLS_PATH=${lib.makeBinPath (import ../agent_github_token.nix pkgs).tools}
    ${builtins.readFile ../../scripts/github-app-token/mint_github_app_token.sh}
  '';
  # The GitHub Gateway alone holds a GitHub write token; agents reach it only through gh-gw and its socket
  # (furedea/agent-config#291). Until the management VM (#181) it runs as this user beside the agents.
  agentPlatformPackages = agent-platform.packages.${system};
  githubGatewayStateDir = "${config.xdg.stateHome}/agent-platform/gateway";
  githubGatewayRunDir = "${config.xdg.stateHome}/agent-platform/run";
  githubGatewaySocket = "${githubGatewayRunDir}/github-gateway.sock";
  # The owner's decisions arrive here. It lives in the state directory, which the agent sandboxes deny, and never
  # in the run directory whose agent socket they may connect to.
  githubGatewayAdminSocket = "${githubGatewayStateDir}/admin.sock";
  githubGatewayConfigFile = "agent-platform/github-gateway.json";
  githubGatewayToken = {
    inherit (agentGithubToken) appId privateKeyPath intervalSecs;
    # What the Gateway does for agents: CI reruns, pushes, Issues, PRs.
    permissions = [
      "actions=write"
      "contents=write"
      "issues=write"
      "metadata=read"
      "pull_requests=write"
    ];
  };
  # A push that changes a workflow waits for the owner's approval (`github-gateway admin approve <id>`). Only then does
  # the Gateway mint this token, for the pushed repository alone, use it once, and revoke it. The regular token above
  # never holds `workflows`.
  githubGatewayStepUpPermissions = [
    "contents=write"
    "workflows=write"
    "metadata=read"
  ];
  # Agents started by launchd or T3 do not read .zshenv, so they receive the same opt-outs.
  telemetryOptOuts = {
    GH_TELEMETRY = "disabled";
    GH_STACK_NO_UPDATE_NOTIFIER = "1";
    HOMEBREW_NO_ANALYTICS = "1";
    DSH_TELEMETRY_DISABLED = "1";
    AGENT_BROWSER_NO_VERSION_CHECK = "1";
  };
  pytestWorkers = import ../pytest_workers.nix;
  # The T3 server runs under launchd, so its environment is declared, not inherited from a shell.
  # T3 serves loopback only; Tailscale Serve (HTTPS 8443) is the sole tailnet entry (ADR-0045).
  t3Telemetry = import ../t3_telemetry.nix;
  t3TelemetryState = "${config.xdg.stateHome}/t3-telemetry";
  t3TelemetryCheck = pkgs.writeShellScript "check_t3_telemetry" ''
    export JQ_BIN=${lib.getExe pkgs.jq}
    export TOOLS_PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.gnused
      ]
    }
    export BLOCKED_HOSTS="${lib.concatStringsSep " " t3Telemetry.blockedHosts}"
    export POLICY_FILE="${t3Telemetry.policyFile}"
    export STATE_DIR="${t3TelemetryState}"
    ${lib.optionalString enableT3Service ''export SERVICE_LABEL="${t3Telemetry.serverLabel}"''}
    ${builtins.readFile ../../scripts/t3/check_telemetry.sh}
  '';
  # The sync server runs on MacBook Pro only; Tailscale Serve (HTTPS 8444) is its sole tailnet entry (ADR-0053).
  atuinServerPackage = unstable.callPackage ../packages/atuin_server.nix { };
  atuinServerPort = "8888";
  atuinServerState = "${config.xdg.stateHome}/atuin-server";
  atuinServerLogFile = "${atuinServerState}/server.log";
  # Both Macs sync through the MacBook Pro server that Tailscale Serve publishes on the tailnet.
  atuinSyncAddress = "https://mbp.tailbb556b.ts.net:8444";
  t3ServerPort = "3774";
  t3ServerState = "${config.home.homeDirectory}/.t3";
  t3ServerLogDirectory = "${t3ServerState}/userdata/logs";
  t3ServerLogFile = "${t3ServerLogDirectory}/launchd-server.log";
  t3ServerPath = lib.concatStringsSep ":" [
    "/etc/profiles/per-user/${username}/bin"
    "/run/current-system/sw/bin"
    (lib.makeBinPath t3codePackage.providerPackages)
    # The Tailscale app installs its CLI wrapper here; Nix does not manage it.
    "/usr/local/bin"
    "/usr/bin"
    "/bin"
    "/usr/sbin"
    "/sbin"
  ];
  pythonPackage = unstable.python315;
  automationPython = lib.getExe pythonPackage;
  agentSource = agent-config.packages.${system}.default;
  # Report-only checks that the harness still works on this Mac (furedea/dotfiles#580).
  harnessDoctorStateDir = "${config.xdg.stateHome}/harness-doctor";
  harnessDoctor = import ../harness_doctor.nix {
    inherit pkgs;
    python = automationPython;
    stateDir = harnessDoctorStateDir;
  };
  # agent-config's T3 tool classification test runs from the pinned source, so its Python carries pytest.
  t3ToolsTestPython = pythonPackage.withPackages (packages: [ packages.pytest ]);
  # A token job whose last success is older than the token's one-hour lifetime has let it expire.
  tokenLifetimeSecs = 60 * 60;
  harnessDoctorPackage = harnessDoctor.package {
    state_dir = harnessDoctorStateDir;
    notifier = "/usr/bin/osascript";
    timeout_secs = 30 * 60;
    # launchd jobs come last: after a wake the token jobs run beside the doctor and finish during the suites.
    checks = [
      {
        name = "agent-harness-verify";
        kind = "command";
        # Without --provider, verify checks every provider's files, including disabled ones.
        argv = [
          "${agentHarnessPackage}/bin/agent-harness"
          "verify"
          "--source"
          "${agentSource}"
          "--prefix"
          config.home.homeDirectory
        ]
        ++ lib.concatLists (
          map (provider: [
            "--provider"
            provider
          ]) config.programs.agent-harness.enabledProviders
        );
      }
      {
        name = "macos-bats";
        kind = "bats";
        cwd = dotfilesDir;
        argv = [
          (lib.getExe pkgs.bats)
          "--recursive"
          "--filter-tags"
          "macos"
          "--formatter"
          "tap"
          "tests"
        ];
      }
      {
        name = "t3-tools";
        kind = "pytest";
        cwd = "${agent-config}";
        argv = [
          "${t3ToolsTestPython}/bin/python3"
          "-I"
          "-B"
          "-m"
          "pytest"
          "-p"
          "no:cacheprovider"
          "-o"
          "addopts="
          "-q"
          "-rfEs"
          "tests/test_t3_tools.py"
        ];
      }
    ]
    # The user keeps these out of Spotlight through Search Privacy by hand; nix cannot write that SIP-protected list.
    ++
      map
        (entry: {
          name = "spotlight-skips-${entry.name}";
          kind = "command";
          # A probe that runs over two minutes counts as indexed.
          argv = [
            (lib.getExe harnessDoctor.spotlightExcluded)
            "${config.home.homeDirectory}/${entry.path}"
            (toString (2 * 60))
          ];
        })
        [
          {
            name = "ghq";
            path = "ghq";
          }
          {
            name = "go";
            path = "go";
          }
          {
            name = "pnpm";
            path = "Library/pnpm";
          }
          {
            name = "claude";
            path = "Library/Application Support/Claude";
          }
          {
            name = "codex";
            path = "Library/Application Support/Codex";
          }
        ]
    ++ [
      {
        name = "launchd-jobs";
        kind = "launchd";
        launchctl = "/bin/launchctl";
        # A token mint takes seconds; two minutes covers the runs launchd starts at wake.
        stale_grace_secs = 2 * 60;
        scheduled =
          map
            (job: {
              name = job;
              success_file = harnessDoctor.successFile job;
              max_age_secs = tokenLifetimeSecs;
              log = config.launchd.agents.${job}.config.StandardErrorPath;
            })
            [
              "agent-github-token"
              "github-gateway-token"
            ];
        resident = map (job: {
          name = job;
          label = config.launchd.agents.${job}.config.Label;
          log = config.launchd.agents.${job}.config.StandardErrorPath;
        }) ([ "github-gateway" ] ++ lib.optional enableT3Service "t3-server");
      }
    ];
  };
  # launchd starts the doctor without a login shell; the suites it runs need the profile's tools and Nix.
  harnessDoctorPath = lib.concatStringsSep ":" [
    "${config.home.profileDirectory}/bin"
    "/run/current-system/sw/bin"
    "/nix/var/nix/profiles/default/bin"
    "/usr/bin"
    "/bin"
    "/usr/sbin"
    "/sbin"
  ];
  repoCommand = pkgs.writeShellScriptBin "repo" ''
    exec ${automationPython} -I -B "${dotfilesDir}/github/repo.py" "$@"
  '';
  zshCacheBuilder = pkgs.writeText "build_cache.zsh" (builtins.readFile ../../zsh/build_cache.zsh);
  # The agent-config hooks and the sandbox exclusion accept only plain single calls, which the
  # upstream guides do not follow; these rules go right after the frontmatter so agents read them first.
  insertLocalRules =
    rules:
    "awk -v rules=${rules} '{ print } /^---$/ && ++fences == 2 "
    + "{ print \"\"; while ((getline line < rules) > 0) print line }'";
  agentBrowserLocalRules = pkgs.writeText "agent-browser-local-rules.md" ''
    ## Local rules

    These rules override any conflicting instruction below.

    - Run exactly one agent-browser command per Bash call, as a plain invocation: no `export`, `&&`,
      `;`, pipes, redirects, or `$(...)`. In Claude Code only such a call runs outside the sandbox
      without a confirmation prompt; any other form runs inside the sandbox, where the browser daemon
      cannot start, and asks.
    - To separate sessions, pass `--session <name>`, for example
      `agent-browser --session task open https://example.com`. Do not use the
      `AGENT_BROWSER_SESSION` variable or `agent-browser session id`.
    - The only file outputs that run without a prompt are `agent-browser screenshot` and
      `agent-browser screenshot --full`, which save under `~/.agent-browser/tmp/screenshots` and
      print the path. Other file outputs (a screenshot path, `pdf`, `trace stop`, `profiler stop`,
      `network har stop`) and options this setup does not list ask.
  '';
  agentDesktopLocalRules = pkgs.writeText "agent-desktop-local-rules.md" ''
    ## Local rules

    These rules override any conflicting instruction below.

    - Run exactly one agent-desktop command per Bash call, as a plain invocation: no `export`, `&&`,
      `;`, pipes, redirects, or `$(...)`. In Claude Code only such a call runs outside the sandbox
      without a confirmation prompt; any other form runs inside the sandbox, where agent-desktop
      cannot operate apps, and asks.
    - Window-targeting commands (`snapshot`, `find`, `screenshot`, `list-surfaces`, `resize-window`,
      `move-window`, `focus-window`, `minimize`, `maximize`, `restore`) must name the app with
      `--app <name>`; element actions take an `@ref` from a snapshot.
    - Every path argument must resolve, with symlinks followed, inside the current Git worktree or
      the session's temporary directories, such as `$TMPDIR`; anything else asks.
    - Options this setup does not list for a subcommand (such as `--window-id` or `--headed`),
      keyboard or pointer input to the focused window or a screen position, `batch`, and `launch`
      ask.
  '';
  # The bundled core guide is named "core"; rename it so the installed skill matches its directory.
  agentBrowserSkill = pkgs.runCommand "agent-browser-skill" { } ''
    set -euxCo pipefail
    mkdir -p "$out"
    ${lib.getExe agentBrowserPackage} skills get core \
      | sed '2s/^name: core$/name: agent-browser/' \
      | ${insertLocalRules agentBrowserLocalRules} >| "$out/SKILL.md"
    grep -qx 'name: agent-browser' "$out/SKILL.md"
  '';
  agentDesktopSkill = pkgs.runCommand "agent-desktop-skill" { } ''
    set -euxCo pipefail
    mkdir -p "$out"
    ${lib.getExe agentDesktopPackage} skills get desktop \
      | ${lib.getExe pkgs.jq} -er '.data.content' \
      | ${insertLocalRules agentDesktopLocalRules} >| "$out/SKILL.md"
    grep -qx 'name: agent-desktop' "$out/SKILL.md"
  '';
  # agy is closed source; only its acp subcommand (T3 Code's entry point) accepts --disable_telemetry.
  # The script also restores the user's permissions and hooks in the profile T3 Code passes to acp.
  # agy settings carry no environment, so gh's read-only config dir is exported here.
  telemetryFreeAntigravity = pkgs.writeShellScriptBin "agy" ''
    AGY_BIN=${antigravityCliPackage}/bin/agy
    JQ_BIN=${lib.getExe pkgs.jq}
    export GH_CONFIG_DIR=${agentGithubToken.configDir}
    ${builtins.readFile ../../scripts/agy/run_agy.sh}
  '';
in
{
  imports = [
    ./t3_settings.nix
  ];

  home = {
    inherit username;
    homeDirectory = "/Users/${username}";
    stateVersion = "25.11";
  };

  home.packages = with pkgs; [
    # Shell and environment
    carapace
    direnv
    starship
    zoxide
    zsh-abbr
    zsh-autosuggestions
    zsh-completions
    zsh-fast-syntax-highlighting

    # Files and search
    bat
    dust
    eza
    fd
    fzf
    ripgrep

    # Editors
    tree-sitter

    # Developer workflow
    ghq
    harnessDoctorPackage
    gitWtPackage
    just
    repoCommand
    rootsPackage
    terminalBrowserPackage
    unstable._1password-cli

    # Code quality
    actionlint
    ast-grep
    jevLintPackage
    zizmor
    commitlint
    unstable.lefthook
    ls-lint

    # Content and media
    esaCliPackage
    ffmpeg

    # AI coding agents
    agentBrowserPackage
    agentDesktopPackage
    telemetryFreeAntigravity
    claudePackage
    sandboxedDsh
    codexPackage
    sandboxedFreehand
    agentPlatformPackages.gh-gw
    agentPlatformPackages.github-gateway
    sandboxedPi
    unstable.sandbox-runtime
    t3codePackage
    t3codeDesktopPackage

    # Nix tooling
    deadnix
    home-manager
    nixd
    nixfmt
    statix
    vulnix

    # Shell tooling
    bash-language-server
    bats

    # Python tooling
    pythonPackage

    # Rust tooling
    cargo
    clippy
    lspmux
    rustc
    rustfmt

    # TypeScript tooling
    ni
    nodejsPackage
    unstable.oxfmt
    unstable.oxlint
    pnpm
    unstable.tsgolint
    typescript
    typescript-language-server

    # Lua tooling
    lua-language-server

    # LaTeX tooling
    ltex-ls
    tex-fmt
    texlab

    # Apple development
    unstable.xcodes

    # Formatters and linters the editor and the agent hooks run one file at a time; treefmt
    # runs the same nixpkgs versions in the dev shell, except dprint: before 0.65 it leaves a file
    # outside the config's directory unformatted, which is every buffer formatted with ~/dprint.json.
    autocorrect
    unstable.dprint
    # ruff also serves the editor's language server and the post-edit hook's `uv run ruff`.
    ruff
    selene
    shellcheck
    shfmt
    stylua
  ];

  # omlx runs as a Homebrew launchd service, which does not inherit the shell environment;
  # `brew services` reads this file when it starts the service. Homebrew looks under
  # `$XDG_CONFIG_HOME/homebrew` when that variable is set and under `~/.homebrew` otherwise.
  home.file.".homebrew/services/omlx.env".text = omlxServiceEnv;
  home.file.".config/homebrew/services/omlx.env".text = omlxServiceEnv;

  # Zsh plugin file generated by Nix and sourced from zsh/zshrc
  # ${pkgs.xxx} is expanded to /nix/store/... at evaluation time
  home.file.".config/zsh/nix-plugins.zsh".text = ''
    source ${pkgs.zsh-autosuggestions}/share/zsh-autosuggestions/zsh-autosuggestions.zsh
    source ${pkgs.zsh-fast-syntax-highlighting}/share/zsh/plugins/fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh
    source ${pkgs.zsh-abbr}/share/zsh/zsh-abbr/zsh-abbr.zsh
  '';

  programs = {
    # A project's own exclude-newer wins; this covers projects without one and
    # uvx or uv tool runs outside any project, so a package published in the
    # last week (such as the backdoored litellm 1.107.0) is never resolved.
    uv = {
      enable = true;
      package = uvPackage;
      settings.exclude-newer = "1 week";
    };

    neovim = {
      enable = true;
      withPython3 = false;
      withRuby = false;
      # ~/.config/nvim links to the dotfiles tree, which owns init.lua.
      sideloadInitLua = true;
      plugins = [ pkgs.vimPlugins.lazy-nvim ];
    };

    git = {
      enable = true;
      settings = {
        user = {
          name = "furedea";
          email = "132188853+furedea@users.noreply.github.com";
        };
        init.defaultBranch = "main";
        credential.helper = "osxkeychain";
        column.ui = "auto";
        branch.sort = "-committerdate";
        tag.sort = "version:refname";
        diff = {
          algorithm = "histogram";
          colorMoved = "plain";
          mnemonicPrefix = true;
          renames = true;
        };
        pull.rebase = true;
        push = {
          default = "simple";
          autoSetupRemote = true;
          followTags = true;
        };
        fetch = {
          prune = true;
          pruneTags = true;
          all = true;
        };
        help.autocorrect = "prompt";
        commit.verbose = true;
        rerere = {
          enabled = true;
          autoupdate = true;
        };
        # No core.fsmonitor: one daemon per repository loads fseventsd for little gain here (Issue #586).
        core.untrackedCache = true;
        rebase = {
          autoSquash = true;
          autoStash = true;
          updateRefs = true;
        };
        merge.conflictstyle = "zdiff3";
        transfer.fsckObjects = true;
        fetch.fsckObjects = true;
        receive.fsckObjects = true;
        status.short = true;
        status.branch = true;
        alias.cc = "!f() { tmpf=$(mktemp) && codex exec -s read-only -o \"$tmpf\" 'Review the staged diff and generate a Conventional Commits message. Output ONLY the commit message, nothing else.' && git commit -F \"$tmpf\"; rm -f \"$tmpf\"; }; f";
        alias.wtd = "wt -D";
      };
    };

    delta = {
      enable = true;
      enableGitIntegration = true;
      options = {
        side-by-side = true;
        navigate = true;
        hyperlinks = true;
        true-color = "always";
        syntax-theme = "ansi";
        line-numbers = true;
        features = "decorations unobtrusive-line-numbers";
        plus-style = "#a6e3a1";
        plus-emph-style = "bold #a6e3a1";
        minus-style = "#f38ba8";
        minus-emph-style = "bold #f38ba8";
        zero-style = "normal";
        hunk-header-style = "bold #89b4fa";
        decorations = {
          commit-decoration-style = "bold #f9e2af box ul";
          file-style = "bold #89b4fa ul";
          file-decoration-style = "none";
          hunk-header-decoration-style = "#94e2d5 box ul";
        };
        unobtrusive-line-numbers = {
          line-numbers-left-format = "{nm:>4}┊";
          line-numbers-right-format = "{np:>4}│";
          line-numbers-left-style = "#6c7086";
          line-numbers-right-style = "#6c7086";
          line-numbers-minus-style = "#6c7086";
          line-numbers-zero-style = "#6c7086";
          line-numbers-plus-style = "#6c7086";
        };
      };
    };

    gh = {
      enable = true;
      extensions = [ ghStackPackage ];
      settings = {
        git_protocol = "https";
        prompt = "enabled";
        # config.yml is a read-only store link, so `gh config set telemetry` cannot be used.
        telemetry = "disabled";
        aliases.co = "pr checkout";
      };
    };

    gh-dash = {
      enable = true;
      settings = {
        defaults = {
          view = "issues";
          refetchIntervalMinutes = 5;
        };
        smartFilteringAtLaunch = true;
        issuesSections = [
          {
            title = "Open";
            filters = "is:open -author:app/renovate";
          }
          {
            title = "All repos";
            filters = "is:open user:furedea -author:app/renovate";
          }
        ];
        prsSections = [
          {
            title = "Open";
            filters = "is:open";
          }
          {
            title = "All repos";
            filters = "is:open user:furedea";
          }
        ];
      };
    };

    lazygit = {
      enable = true;
      settings = {
        gui = {
          nerdFontsVersion = "3";
          showIcons = true;
          expandFocusedSidePanel = true;
          showRandomTip = false;
        };
        update.method = "never";
        git = {
          diffRenderers = [
            {
              colorArg = "always";
              command = "delta --paging=never";
            }
          ];
          branchLogCmd = "git log --graph --color=always --pretty='%Cred%h%Creset -%C(auto)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' {{branchName}} --";
          allBranchesLogCmds = [
            "git log --graph --color=always --pretty='%Cred%h%Creset -%C(auto)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' --all"
          ];
        };
        customCommands = [
          {
            key = "C";
            command = ''npx --yes --package czg@1.13.0 --package @commitlint/config-conventional@20.5.3 --call 'NODE_PATH="$(dirname "$(dirname "$(command -v czg)")")''${NODE_PATH:+:$NODE_PATH}" czg' '';
            context = "files";
            loadingText = "Opening czg";
            output = "terminal";
          }
        ];
      };
    };

    direnv = {
      enable = true;
      enableZshIntegration = false; # zsh/zshrc owns shell initialization; hook manually there
      nix-direnv.enable = true;
    };

    atuin = {
      enable = true;
      package = unstable.atuin;
      enableZshIntegration = false; # zsh/zshrc owns shell initialization; eval manually there
      # A Nix-managed launchd agent runs the daemon; `daemon.autostart` would let atuin
      # install and rewrite its own agent outside Nix.
      daemon.enable = true;
      settings = {
        enter_accept = true;
        sync_address = atuinSyncAddress;
        sync.records = true;
        threads.capture = true;
        update_check = false;
      };
    };

    agent-harness = {
      enable = true;
      devin.enable = false;
      dsh.enable = true;
      hermes.enable = false;
      package = agentHarnessPackage;
      source = agentSource;
      skills = {
        agent-browser = agentBrowserSkill;
        agent-desktop = agentDesktopSkill;
        nix-dotfiles = ../../skills/nix-dotfiles;
      };
      # Sandboxed Neovim cannot write ~/.local/state/nvim, so log into the writable hook state directory.
      # gh reads the minted agent token from GH_CONFIG_DIR; the source cannot set it because these values do not expand ~.
      claude.settings.env = {
        NVIM_LOG_FILE = nvimLogFile;
        GH_CONFIG_DIR = agentGithubToken.configDir;
        GITHUB_GATEWAY_SOCKET = githubGatewaySocket;
        DISABLE_TELEMETRY = "1";
        DISABLE_ERROR_REPORTING = "1";
        DISABLE_FEEDBACK_COMMAND = "1";
        CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY = "1";
        ${pytestWorkers.envName} = pytestWorkers.envValue;
      }
      // telemetryOptOuts;
      # Keep Claude-drafted feedback off even if the env opt-outs above are ever dropped; it spends tokens locally.
      claude.settings.feedbackDrafts = "off";
      codex.settings = {
        shell_environment_policy.set = {
          NVIM_LOG_FILE = nvimLogFile;
          GH_CONFIG_DIR = agentGithubToken.configDir;
          GITHUB_GATEWAY_SOCKET = githubGatewaySocket;
          ${pytestWorkers.envName} = pytestWorkers.envValue;
        }
        // telemetryOptOuts;
        analytics.enabled = false;
        otel.metrics_exporter = "none";
        feedback.enabled = false;
        check_for_update_on_startup = false;
        features.daemon_auto_start = false;
      };
    };

    yazi = {
      enable = true;
      extraPackages = [ pkgs.glow ];
      plugins = with pkgs.yaziPlugins; {
        inherit
          git
          piper
          smart-enter
          smart-filter
          vcs-files
          ;
      };
      initLua = ''
        require("git"):setup()
      '';
      settings = {
        mgr.show_hidden = true;
        plugin.prepend_previewers = [
          {
            url = "*.md";
            run = ''piper -- CLICOLOR_FORCE=1 glow -w=$w -s=dark "$1"'';
          }
        ];
        plugin.prepend_fetchers = [
          {
            group = "git";
            url = "*";
            run = "git";
          }
          {
            group = "git";
            url = "*/";
            run = "git";
          }
        ];
      };
      theme.icon.prepend_exts = [
        {
          name = "bats";
          text = "";
        }
      ];
      keymap = {
        mgr.prepend_keymap = [
          {
            on = [ "o" ];
            run = "create";
            desc = "Create a file or directory";
          }
          {
            on = [ "<Esc>" ];
            run = "quit";
            desc = "Quit";
          }
          {
            on = [ "l" ];
            run = "plugin smart-enter";
            desc = "Enter directory or open file";
          }
          {
            on = [ "F" ];
            run = "plugin smart-filter";
            desc = "Smart filter";
          }
          {
            on = [
              "g"
              "c"
            ];
            run = "plugin vcs-files";
            desc = "Show Git file changes";
          }
        ];
      };
    };

  };

  launchd.agents = {
    lspmux = {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe pkgs.lspmux)
          "server"
        ];
        EnvironmentVariables.PATH = "/usr/bin:/bin:/usr/sbin:/sbin";
        KeepAlive = true;
        ProcessType = "Background";
        RunAtLoad = true;
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/lspmux.log";
      };
    };
    agent-github-token = {
      enable = true;
      config = {
        ProgramArguments = harnessDoctor.stamped "agent-github-token" (
          [
            "${mintGithubAppToken}"
            "--public-only"
            (toString agentGithubToken.appId)
            agentGithubToken.privateKeyPath
            agentGithubToken.configDir
          ]
          ++ agentGithubToken.permissions
        );
        # launchd runs a missed interval once after wake.
        StartInterval = agentGithubToken.intervalSecs;
        RunAtLoad = true;
        ProcessType = "Background";
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/agent-github-token.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/agent-github-token.log";
      };
    };
    # The Gateway reads the token file again for every request, so a rotated token needs no restart.
    github-gateway-token = {
      enable = true;
      config = {
        ProgramArguments = harnessDoctor.stamped "github-gateway-token" (
          [
            "${mintGithubAppToken}"
            "--format"
            "raw"
            (toString githubGatewayToken.appId)
            githubGatewayToken.privateKeyPath
            githubGatewayStateDir
          ]
          ++ githubGatewayToken.permissions
        );
        StartInterval = githubGatewayToken.intervalSecs;
        RunAtLoad = true;
        ProcessType = "Background";
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/github-gateway-token.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/github-gateway-token.log";
      };
    };
    github-gateway = {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe agentPlatformPackages.github-gateway)
          "--config"
          "${config.xdg.configHome}/${githubGatewayConfigFile}"
        ];
        # Every git command the Gateway runs gets only this PATH from its environment.
        EnvironmentVariables.PATH = lib.makeBinPath [ pkgs.git ];
        KeepAlive = true;
        RunAtLoad = true;
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/github-gateway.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/github-gateway.log";
      };
    };
  }
  // {
    # Weekly, and after every switch through the activation below; launchd runs a run missed in sleep at wake.
    harness-doctor = {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe harnessDoctorPackage)
          "run"
        ];
        StartCalendarInterval = [
          {
            Weekday = 1;
            Hour = 10;
            Minute = 0;
          }
        ];
        EnvironmentVariables = {
          HOME = config.home.homeDirectory;
          PATH = harnessDoctorPath;
        };
        WorkingDirectory = config.home.homeDirectory;
        ProcessType = "Background";
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/harness-doctor.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/harness-doctor.log";
      };
    };
  }
  // {
    # Weekly background upgrade for Homebrew formulae and casks without built-in auto-updates (no --greedy).
    brew-upgrade = {
      enable = true;
      config = {
        ProgramArguments = [
          "/opt/homebrew/bin/brew"
          "upgrade"
        ];
        StartCalendarInterval = [
          {
            Weekday = 0;
            Hour = 11;
            Minute = 0;
          }
        ];
        EnvironmentVariables = {
          HOME = config.home.homeDirectory;
          HOMEBREW_NO_ANALYTICS = "1";
          HOMEBREW_NO_ENV_HINTS = "1";
          HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS = "1";
          PATH = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/bin:/bin:/usr/sbin:/sbin";
        };
        WorkingDirectory = config.home.homeDirectory;
        ProcessType = "Background";
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/brew-upgrade.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/brew-upgrade.log";
      };
    };
  }
  // {
    # GUI apps started from the Dock or Spotlight inherit launchd's environment, not .zshenv (ADR-0048).
    t3-telemetry-off = {
      enable = true;
      config = {
        # launchctl setenv sets one variable per call.
        ProgramArguments = [
          "/bin/sh"
          "-c"
          "/bin/launchctl setenv ${t3Telemetry.envName} ${t3Telemetry.envValue} && /bin/launchctl setenv ${t3Telemetry.otelEnvName} ${t3Telemetry.otelEnvValue} && /bin/launchctl setenv ${t3Telemetry.doNotTrackEnvName} ${t3Telemetry.doNotTrackEnvValue}"
        ];
        RunAtLoad = true;
      };
    };
    # Caps `pytest -n auto` for agents of apps started from the Dock, such as the T3 desktop app.
    pytest-xdist-workers = {
      enable = true;
      config = {
        ProgramArguments = [
          "/bin/launchctl"
          "setenv"
          pytestWorkers.envName
          pytestWorkers.envValue
        ];
        RunAtLoad = true;
      };
    };
  }
  // lib.optionalAttrs enableAtuinServer {
    atuin-server = {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe' atuinServerPackage "atuin-server")
          "start"
        ];
        EnvironmentVariables = {
          HOME = config.home.homeDirectory;
          # The server writes an example server.toml here when none exists; settings come from below.
          ATUIN_CONFIG_DIR = atuinServerState;
          ATUIN_HOST = "127.0.0.1";
          ATUIN_PORT = atuinServerPort;
          ATUIN_OPEN_REGISTRATION = "false";
          ATUIN_DB_URI = "sqlite://${atuinServerState}/server.db";
        };
        WorkingDirectory = atuinServerState;
        KeepAlive = true;
        ProcessType = "Background";
        RunAtLoad = true;
        StandardOutPath = atuinServerLogFile;
        StandardErrorPath = atuinServerLogFile;
      };
    };
  }
  // lib.optionalAttrs enableT3Service {
    t3-server = {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe' t3codePackage "t3")
          "serve"
          "--no-browser"
        ];
        EnvironmentVariables = {
          HOME = config.home.homeDirectory;
          PATH = t3ServerPath;
          T3CODE_HOME = t3ServerState;
          T3CODE_HOST = "127.0.0.1";
          T3CODE_PORT = t3ServerPort;
          GITHUB_GATEWAY_SOCKET = githubGatewaySocket;
          ${t3Telemetry.envName} = t3Telemetry.envValue;
          ${t3Telemetry.otelEnvName} = t3Telemetry.otelEnvValue;
          ${t3Telemetry.doNotTrackEnvName} = t3Telemetry.doNotTrackEnvValue;
          ${pytestWorkers.envName} = pytestWorkers.envValue;
        };
        WorkingDirectory = config.home.homeDirectory;
        # Provider sessions need the login Keychain, which only the Aqua session has.
        LimitLoadToSessionType = "Aqua";
        # The server exits 78 while the desktop app owns ~/.t3; the throttle
        # turns that into one retry a minute until the desktop app lets go.
        KeepAlive = true;
        ThrottleInterval = 60;
        RunAtLoad = true;
        StandardOutPath = t3ServerLogFile;
        StandardErrorPath = t3ServerLogFile;
      };
    };
  };

  home.activation = {
    # The Gateway creates its state below these but not the socket directory, and agents must not
    # write either; the sandbox denies them both and allows only a connection to the socket.
    githubGatewayDirectories = lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
      mkdir -p "${githubGatewayStateDir}" "${githubGatewayRunDir}"
      chmod 0700 "${githubGatewayStateDir}" "${githubGatewayRunDir}"
    '';
    # launchd opens the log file before the server runs and does not create its directory.
    atuinServerDirectory = lib.mkIf enableAtuinServer (
      lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
        mkdir -p "${atuinServerState}"
        chmod 0700 "${atuinServerState}"
      ''
    );
    # launchd opens the log file before the server runs and does not create its directory.
    t3LogDirectory = lib.mkIf enableT3Service (
      lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
        mkdir -p "${t3ServerLogDirectory}"
      ''
    );
    t3TelemetryCheck = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      if [ "$(cat "${t3TelemetryState}/checked_package" 2>/dev/null)" != "${t3codePackage.unwrapped}" ]; then
        ${t3TelemetryCheck} "${t3codePackage.unwrapped}" \
          || echo "t3-telemetry: the check did not run" >&2
      fi
    '';
    # launchd runs the doctor apart from the switch, so its checks neither delay nor fail it.
    harnessDoctorAfterSwitch = lib.hm.dag.entryAfter [ "setupLaunchAgents" ] ''
      run /bin/launchctl kickstart "gui/$(id -u)/${config.launchd.agents.harness-doctor.config.Label}" \
        || echo "harness-doctor: could not start the run after this switch" >&2
    '';
    # pi owns ~/.pi/agent/settings.json, so merge the thinking levels and codemode tool in instead of linking the file; agent-harness owns the default model.
    piCommandCodeSettings = lib.hm.dag.entryAfter [
      "linkGeneration"
    ] piCommandCode.mergeSettings;
    zshCache = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      "${pkgs.zsh}/bin/zsh" -f \
        "${zshCacheBuilder}" \
        "${config.home.homeDirectory}/.zshrc" \
        "${config.xdg.cacheHome}/zsh/.zcompdump"
    '';
    sshDirectoryPermissions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      if [ -d "$HOME/.ssh" ]; then
        /bin/chmod 0700 "$HOME/.ssh"
      fi
    '';
    sshIdentityCheck = lib.hm.dag.entryAfter [ "sshDirectoryPermissions" ] ''
      if [ ! -f "$HOME/.ssh/id_ed25519.pub" ]; then
        printf '%s\n' \
          'SSH public key is missing. Export it from 1Password (the private key stays in the vault):' \
          '  1Password > the SSH key item > "..." > Copy Public Key, then:' \
          '  pbpaste >| "$HOME/.ssh/id_ed25519.pub"'
      fi
    '';
  };

  # lazygit reads XDG_CONFIG_HOME/lazygit/config.yml first when XDG_CONFIG_HOME is set
  # in the shell, but home-manager writes to ~/Library/Application Support/lazygit/ on macOS.
  # Mirror to the XDG path so the home-manager-generated config is actually used.
  xdg.configFile = {
    "lazygit/config.yml".source =
      config.home.file."Library/Application Support/lazygit/config.yml".source;
    # Automation must not inherit a project's virtualenv interpreter or user site packages.
    "dotfiles/bin/python3".source = automationPython;
    ${githubGatewayConfigFile}.text = builtins.toJSON {
      socket_path = githubGatewaySocket;
      admin_socket_path = githubGatewayAdminSocket;
      gateway = {
        token_path = "${githubGatewayStateDir}/token";
        state_dir = "${githubGatewayStateDir}/state";
        mirrors_dir = "${githubGatewayStateDir}/mirrors";
        audit_log_path = "${githubGatewayStateDir}/audit.jsonl";
        trusted_owners = [ "furedea" ];
        app_login = "furedea-agent[bot]";
        github_api_url = "https://api.github.com";
        git_remote_template = "https://github.com/{repository}.git";
        step_up = {
          mode = "inline";
          mint_command = [
            "${mintGithubAppToken}"
            "--format"
            "raw"
            "--repository"
            "{name}"
            (toString githubGatewayToken.appId)
            githubGatewayToken.privateKeyPath
            "{token_dir}"
          ]
          ++ githubGatewayStepUpPermissions;
        };
        auto_merge = {
          allow = [
            "docs"
            "test"
            "refactor"
            "renovate"
          ];
        };
      };
    };
    # Packages unpack into the shared virtual store outside the project, where the agent sandbox
    # allows the .idea and .vscode directories some packages ship; node_modules holds only links.
    # pnpm 11 reads its own settings only from this YAML file, no longer from rc.
    "pnpm/config.yaml".text = ''
      storeDir: ${config.xdg.dataHome}/pnpm/store
      enableGlobalVirtualStore: true
      updateNotifier: false
    '';
  };

  home.file = {
    # Command Code models in pi: the provider extension, and the output and thinking metadata its endpoint omits.
    ".pi/agent/extensions/commandcode-provider".source = piCommandCode.extension;
    ".pi/agent/models.json".text = builtins.toJSON piCommandCode.modelsJson;

    # Zsh startup files are store copies so worktree edits apply only after activation.
    ".zshrc".source = ../../zsh/zshrc;
    ".zshenv".source = ../../zsh/zshenv;
    ".zprofile".source = link "zsh/.zprofile";

    # Bash
    ".bashrc".source = link "bash/.bashrc";

    # Git ignore
    ".config/git/ignore".source = link "git/ignore";

    # Neovim（多ファイル・頻繁に編集）
    ".config/nvim".source = link "nvim";

    # Keep the analyzer independent of rustup and discover sources from the project toolchain.
    ".local/bin/rust-analyzer".source = lib.getExe' unstable.rust-analyzer-unwrapped "rust-analyzer";
    # lspmux uses the native macOS config directory, not XDG_CONFIG_HOME.
    # The server runs whatever binary a client names, so only the owner may reach it through a Unix socket.
    "Library/Application Support/lspmux/config.toml".text = ''
      listen = "${lspmuxSocket}"
      connect = "${lspmuxSocket}"
      instance_timeout = 300
      pass_environment = [
        "PATH",
        "CARGO_HOME",
        "CARGO_TARGET_DIR",
        "CARGO_BUILD_TARGET",
        "CARGO_ENCODED_RUSTFLAGS",
        "RUSTUP_HOME",
        "RUSTUP_TOOLCHAIN",
        "RUSTC",
        "RUSTC_WRAPPER",
        "RUSTC_WORKSPACE_WRAPPER",
        "RUSTDOC",
        "RUSTDOCFLAGS",
        "RUSTFLAGS",
        "RUST_SRC_PATH",
        "CC",
        "CXX",
        "AR",
        "CFLAGS",
        "CXXFLAGS",
        "LDFLAGS",
        "LIBRARY_PATH",
        "LD_LIBRARY_PATH",
        "DYLD_LIBRARY_PATH",
        "PKG_CONFIG_PATH",
        "PKG_CONFIG_LIBDIR",
        "PKG_CONFIG_SYSROOT_DIR",
        "NIX_CC",
        "NIX_BINTOOLS",
        "NIX_CFLAGS_COMPILE",
        "NIX_CFLAGS_LINK",
        "NIX_LDFLAGS",
        "NIX_ENFORCE_PURITY",
        "SDKROOT",
        "DEVELOPER_DIR",
        "MACOSX_DEPLOYMENT_TARGET",
      ]
    '';

    # Starship
    ".config/starship.toml".source = link "starship/starship.toml";

    # Vim
    ".vimrc".source = link "vim/.vimrc";

    # dprint (global formatter config — dprint looks for ~/dprint.json by default)
    "dprint.json".source = lintTools.dprintConfig;

    # EditorConfig (global fallback for projects without their own)
    ".editorconfig".source = link ".editorconfig";

    # macOS GUI 設定
    ".config/ghostty/config".source = link "ghostty/config";
    ".config/zed/settings.json".source = link "zed/settings.json";
    ".config/karabiner/karabiner.json".source = link "karabiner/karabiner.json";
  };
}
