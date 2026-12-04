# Sandbox policy and launcher for agents that bring no sandbox of their own (pi, dsh), shared by
# Home Manager and nix/checks.nix. The policy comes from the pinned agent-config declaration that
# Claude and Codex are built from, so the read-denied, writable, and reachable sets never diverge.
{
  lib,
  pkgs,
  agentConfig,
  srtPackage,
}:
let
  claudeSandbox =
    (builtins.fromJSON (builtins.readFile "${agentConfig}/agents/claude/settings.json")).sandbox;

  # Not in agent-config's denyRead: gh logins, including the token minted for agents.
  extraDenyRead = [
    "~/.config/gh"
    "~/.config/agent-harness/gh"
    githubGatewayStateDir
  ];

  # The GitHub Gateway alone holds a write token: agents may connect to its socket, but neither read
  # its state (the token included) nor replace the socket with one of their own.
  githubGatewayStateDir = "~/.local/state/agent-platform/gateway";
  githubGatewayRunDir = "~/.local/state/agent-platform/run";
  githubGatewaySocket = "${githubGatewayRunDir}/github-gateway.sock";

  # Model APIs the two agents call, on top of the hosts Claude's sandbox allows.
  # pi signs in to ChatGPT (openai-codex), so it also reaches chatgpt.com and auth.openai.com.
  modelApiHosts = [
    "api.anthropic.com"
    "api.deepseek.com"
    "api.openai.com"
    "auth.openai.com"
    "chatgpt.com"
    "generativelanguage.googleapis.com"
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
  };

  policyFor =
    name:
    let
      agent = agents.${name};
    in
    {
      network = {
        allowedDomains = lib.unique (claudeSandbox.network.allowedDomains ++ modelApiHosts);
        deniedDomains = [ ];
        allowUnixSockets = claudeSandbox.network.allowUnixSockets ++ [ githubGatewaySocket ];
        inherit (claudeSandbox.network) allowLocalBinding;
      };
      inherit (claudeSandbox) enableWeakerNetworkIsolation;
      filesystem = {
        denyRead = lib.unique (claudeSandbox.filesystem.denyRead ++ extraDenyRead);
        allowWrite = lib.unique (claudeSandbox.filesystem.allowWrite ++ [ agent.stateDir ]);
        denyWrite = lib.unique (
          claudeSandbox.filesystem.denyWrite
          ++ agent.managedPaths
          ++ [
            githubGatewayStateDir
            githubGatewayRunDir
          ]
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

  launcherFor =
    { name, package }:
    pkgs.writeShellScriptBin name ''
      export SANDBOX_AGENT_NAME=${name}
      export SANDBOX_AGENT_BIN=${lib.getExe' package name}
      export SANDBOX_POLICY=${policyFileFor name}
      export SANDBOX_SRT_BIN=${lib.getExe srtPackage}
      export SANDBOX_TOOLS_PATH=${lib.makeBinPath tools}
      export SANDBOX_LIBRARY_DIR=${../scripts/sandbox}
      ${builtins.readFile ../scripts/sandbox/run_sandboxed_agent.sh}
    '';
in
{
  inherit
    agents
    launcherFor
    policyFor
    policyFileFor
    tools
    ;
}
