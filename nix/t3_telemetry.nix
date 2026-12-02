# What keeps T3 Code from sending telemetry, shared by the darwin and Home Manager modules
# and checked by nix/checks.nix (ADR-0048).
rec {
  envName = "T3CODE_TELEMETRY_ENABLED";
  envValue = "false";

  # Redundant with the opt-out above: relay tracing needs telemetry on and OTel export enabled, so either
  # variable stops it. The generic OTEL_SDK_DISABLED is not set: it would affect other tools.
  otelEnvName = "T3CODE_OTEL_SDK_DISABLED";
  otelEnvValue = "true";

  # The cross-tool opt-out; from T3 0.1.13 on it also stops product events and relay tracing and wins
  # over the variable above.
  doNotTrackEnvName = "DO_NOT_TRACK";
  doNotTrackEnvValue = "1";

  # Product events go to ingest.t3.codes, relay traces to api.axiom.co; T3 Connect is unused (ADR-0045).
  blockedHosts = [
    "ingest.t3.codes"
    "api.axiom.co"
    "relay.t3.codes"
  ];

  policyDirectory = "/Library/Application Support/T3Code";
  policyFile = "${policyDirectory}/policy.json";
  policy = {
    schemaVersion = 1;
    organization = "dotfiles";
    # T3 refuses to start on a key it does not know; t3-policy-accepted in nix/checks.nix runs the
    # installed T3's `t3 policy check` on this document.
    limits = {
      telemetry = false;
      # T3 Connect is unused (ADR-0045). `clients` stays unset: the phone pairs as `remote` over Tailscale.
      connect = false;
      # Nix owns T3 updates.
      updates.mode = "off";
    };
    # Keyed by dot path into T3's server settings (`t3 policy settings`).
    settings."agentFeedback.mode" = {
      value = "off";
      locked = true;
    };
  };
  # One derivation for activation and the check that runs `t3 policy check` on it.
  policyJson = pkgs: pkgs.writeText "t3code-policy.json" (builtins.toJSON policy);

  serverLabel = "org.nix-community.home.t3-server";
}
