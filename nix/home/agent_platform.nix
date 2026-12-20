{
  agentGithubToken,
  mintGithubAppToken,
  stamped,
}:
{
  config,
  lib,
  pkgs,
  agent-platform,
  system,
  enableT3Service,
  ...
}:
let
  inherit (agentGithubToken) appId privateKeyPath intervalSecs;
  stateDir = "${config.xdg.stateHome}/agent-platform/gateway";
  runDir = "${config.xdg.stateHome}/agent-platform/run";
in
{
  imports = [ agent-platform.homeManagerModules.default ];

  services.agent-platform = {
    enable = true;
    workflows.enable = enableT3Service;
    trustedOwners = [ "furedea" ];
    appLogin = "furedea-agent[bot]";
    socketPath = "${runDir}/github-gateway.sock";
    tokenPath = "${stateDir}/token";
    stateDir = "${stateDir}/state";
    mirrorsDir = "${stateDir}/mirrors";
    auditLogPath = "${stateDir}/audit.jsonl";

    # Only an inline owner confirmation permits a one-repository workflow token.
    inherit privateKeyPath;
    stepUpMintCommand = [
      "${mintGithubAppToken}"
      "--format"
      "raw"
      "--repository"
      "{name}"
      (toString appId)
      "{private_key_path}"
      "{token_dir}"
      "contents=write"
      "workflows=write"
      "metadata=read"
    ];
  };

  # Agents can connect to the socket but cannot write either directory or read the token.
  home.activation.githubGatewayDirectories =
    lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ]
      ''
        mkdir -p "${stateDir}" "${runDir}"
        chmod 0700 "${stateDir}" "${runDir}"
      '';

  launchd.agents = {
    # The Gateway rereads the regular write token for each request. It never gets workflows permission.
    github-gateway-token = {
      enable = true;
      config = {
        ProgramArguments = stamped "github-gateway-token" [
          "${mintGithubAppToken}"
          "--format"
          "raw"
          (toString appId)
          privateKeyPath
          stateDir
          "actions=write"
          "contents=write"
          "issues=write"
          "metadata=read"
          "pull_requests=write"
        ];
        StartInterval = intervalSecs;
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
          (lib.getExe agent-platform.packages.${system}.github-gateway)
          "--config"
          "${config.xdg.configHome}/agent-platform/github_gateway.json"
        ];
        EnvironmentVariables.PATH = lib.makeBinPath [ pkgs.git ];
        KeepAlive = true;
        RunAtLoad = true;
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/github-gateway.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/github-gateway.log";
      };
    };
  };
}
