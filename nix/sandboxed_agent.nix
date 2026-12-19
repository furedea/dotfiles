# Sandbox policy and launcher for agents that run whole inside srt (pi, dsh, Freehand, and T3 Code's
# Codex), shared by Home Manager and nix/checks.nix. The policy comes from the pinned agent-config
# declaration that Claude and Codex are built from, so the read-denied, writable, and reachable sets
# never diverge.
{
  lib,
  pkgs,
  agentConfig,
  srtPackage,
  pythonPackage,
}:
let
  claudeSandbox =
    (builtins.fromJSON (builtins.readFile "${agentConfig}/agents/claude/settings.json")).sandbox;

  # Not in agent-config's denyRead: gh logins, including the token minted for agents.
  # The GitHub Gateway's socket and state need no entry here: agent-config declares them (reachable
  # socket, unreadable state, unwritable state and run directories) for every agent.
  # Hyphenated token files such as antigravity-oauth-token match none of agent-config's `*_token`, `*.token`, or
  # `*token*.json`, so they are named here.
  extraDenyRead = [
    "~/.config/gh"
    "~/.config/agent-harness/gh"
    "**/*oauth-token*"
  ];

  # Model APIs the agents call, on top of the hosts Claude's sandbox allows.
  # pi signs in to ChatGPT (openai-codex), so it also reaches chatgpt.com and auth.openai.com; Freehand's
  # ChatGPT sign-in uses auth.openai.com and api.openai.com, and its API keys api.openai.com and api.anthropic.com.
  # pi's Command Code provider reads its model list and sends every request through api.commandcode.ai.
  # pi's Google AI Ultra sign-in (google-ai-ultra) gets and refreshes its tokens at oauth2.googleapis.com.
  modelApiHosts = [
    "api.anthropic.com"
    "api.commandcode.ai"
    "api.deepseek.com"
    "api.openai.com"
    "auth.openai.com"
    "chatgpt.com"
    "generativelanguage.googleapis.com"
    "oauth2.googleapis.com"
  ];

  # Each agent writes its own state under stateDir. What agent-harness deploys there (hook
  # manifest, hook bridge, instructions, skills) is write-protected: the agent must not be able to
  # unregister the hooks that guard it.
  agents = {
    pi = {
      stateDir = "~/.pi";
      managedPaths = [
        "~/.pi/hooks"
        "~/.pi/agent/AGENTS.md"
        "~/.pi/agent/hooks.json"
        "~/.pi/agent/extensions/hook_bridge.ts"
        "~/.pi/agent/skills"
      ];
    };
    dsh = {
      stateDir = "~/.dsh";
      managedPaths = [
        "~/.dsh/AGENTS.md"
        "~/.dsh/bridge"
        "~/.dsh/hooks"
        "~/.dsh/hooks.json"
        "~/.dsh/skills"
        "~/.dsh/profiles/*/package.json"
      ];
    };
    # Only T3 Code's Codex runs under srt; the terminal codex stays the unwrapped signed release so
    # standalone invocations such as `codex exec -s read-only` keep their own Seatbelt sandbox.
    codex = {
      stateDir = "~/.codex";
      managedPaths = [
        "~/.codex/AGENTS.md"
        "~/.codex/config.toml"
        "~/.codex/hooks"
        "~/.codex/hooks.json"
        "~/.codex/rules"
        "~/.codex/skills"
      ];
    };
    # agent-harness has no Freehand provider, so it deploys nothing under ~/.freehand to protect. Freehand's
    # own hooks (~/.freehand/config.json) run inside the same srt boundary, so rewriting them escapes nothing.
    freehand = {
      stateDir = "~/.freehand";
      managedPaths = [ ];
    };
  };

  # What agent-harness's hooks write while they run. Claude and Codex run their hooks outside their sandbox, so
  # agent-config denies those agents these paths. pi, dsh, and Freehand run the hooks inside srt, with the
  # agent's own permissions: with these paths denied, SessionStart cannot register the session and every tool
  # call then fails with "Verification unresolved". They are writable here, which also lets the agent forge a
  # verification record or edit the audit log (accepted by the owner; the hook-owned model-rules and
  # trusted-owners, the gh login, the Gateway state, and the Git hooks and config stay denied).
  hookStatePaths = [
    "~/.local/state/agent-harness/verification"
    "~/.local/state/agent-harness/audit"
    "~/.local/state/agent-harness/test-first"
  ];

  policyFor =
    name:
    let
      agent = agents.${name};
    in
    {
      network = {
        allowedDomains = lib.unique (claudeSandbox.network.allowedDomains ++ modelApiHosts);
        deniedDomains = [ ];
        inherit (claudeSandbox.network) allowUnixSockets allowLocalBinding;
      };
      inherit (claudeSandbox) enableWeakerNetworkIsolation;
      filesystem = {
        denyRead = lib.unique (claudeSandbox.filesystem.denyRead ++ extraDenyRead);
        allowWrite = lib.unique (claudeSandbox.filesystem.allowWrite ++ [ agent.stateDir ]);
        denyWrite = lib.unique (
          lib.subtractLists hookStatePaths claudeSandbox.filesystem.denyWrite ++ agent.managedPaths
        );
      };
    };

  policyFileFor =
    name: pkgs.writeText "${name}-sandbox-policy.json" (builtins.toJSON (policyFor name));

  # Tools the launcher runs with; the sandboxed agent inherits the caller's PATH, not this one.
  tools = [
    pkgs.coreutils
    pkgs.findutils
    pkgs.git
    pkgs.jq
  ];

  # agent-config classifies T3 Code's MCP tools; its denied list is the source for both the sandboxed
  # providers and T3 Code's Codex app-server. tool_call is T3 Code's server-side proxy that invokes any
  # T3 tool by name without consulting Codex's client-side disabled_tools, so block it too.
  t3ToolsPolicy = builtins.fromJSON (builtins.readFile "${agentConfig}/agents/t3_tools.json");
  codexDeniedTools = lib.unique (
    (lib.concatLists (builtins.attrValues t3ToolsPolicy.denied)) ++ [ "tool_call" ]
  );
  codexAppServerFilter = pkgs.writeShellScript "codex-app-server-filter" ''
    exec ${lib.getExe pythonPackage} ${../scripts/codex/filter_app_server.py} "$@"
  '';

  # unwrappedVersionQuery lets a lone `--version` run the agent without srt, from any directory. pi and codex have
  # been checked to print their version and exit before reading a session, extension, or project file (T3 Code
  # probes them that way from the home directory).
  # homeFallbackDir lets a launcher started in the home directory run from that dedicated directory instead of
  # refusing the launch: T3 Code starts its Codex provider probes from its home-directory working directory, and
  # the home directory itself must never become a write root.
  launcherFor =
    {
      name,
      package,
      unwrappedVersionQuery ? false,
      homeFallbackDir ? null,
      # srt blocks com.apple.pasteboard.1, which keeps a sandboxed agent from reading clipboard secrets with
      # pbpaste, so pi copies from its TUI by write-only OSC 52 instead; a caller's own value wins over the default.
      osc52Clipboard ? false,
      # appServerFilter interposes a stdio JSON-RPC filter on invocations whose first argument is app-server;
      # deniedTools is baked into the launcher as read-only JSON so the filter and Codex see the same list.
      appServerFilter ? null,
      deniedTools ? null,
    }:
    pkgs.writeShellScriptBin name ''
      export SANDBOX_AGENT_NAME=${name}
      export SANDBOX_AGENT_BIN=${lib.getExe' package name}
      export SANDBOX_POLICY=${policyFileFor name}
      export SANDBOX_SRT_BIN=${lib.getExe srtPackage}
      export SANDBOX_TOOLS_PATH=${lib.makeBinPath tools}
      export SANDBOX_LIBRARY_DIR=${../scripts/sandbox}
      export SANDBOX_VERSION_QUERY_UNWRAPPED=${if unwrappedVersionQuery then "1" else "0"}
      ${lib.optionalString (
        homeFallbackDir != null
      ) "export SANDBOX_HOME_FALLBACK_DIR=${lib.escapeShellArg homeFallbackDir}\n"}
      ${lib.optionalString (
        appServerFilter != null
      ) "export SANDBOX_APP_SERVER_FILTER=${appServerFilter}\n"}
      ${lib.optionalString (
        deniedTools != null
      ) "export SANDBOX_CODEX_DENIED_TOOLS=${lib.escapeShellArg (builtins.toJSON deniedTools)}\n"}
      ${lib.optionalString osc52Clipboard "export PI_CLIPBOARD_OSC52=\"\${PI_CLIPBOARD_OSC52:-1}\"\n"}
      ${builtins.readFile ../scripts/sandbox/run_sandboxed_agent.sh}
    '';
in
{
  inherit
    agents
    codexAppServerFilter
    codexDeniedTools
    hookStatePaths
    launcherFor
    policyFor
    policyFileFor
    tools
    ;
}
