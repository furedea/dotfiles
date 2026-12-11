# Command Code models in pi: the official provider extension, the model metadata pi cannot learn from the
# endpoint, and the startup thinking levels. Shared by Home Manager and nix/checks.nix.
{ lib, pkgs }:
let
  providerId = "command-code";

  # The extension has no runtime dependencies: pi supplies pi-ai and pi-coding-agent to extensions itself, so the
  # pinned npm tarball is used as it is, and the model list is still read live from api.commandcode.ai at startup.
  extension = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "pi-commandcode-provider";
    version = "0.3.0";

    src = pkgs.fetchurl {
      url = "https://registry.npmjs.org/@commandcode/pi-commandcode-provider/-/pi-commandcode-provider-${finalAttrs.version}.tgz";
      hash = "sha256-LuuK10WQdsRqIxGy9O1uQ6ardfWSfdjRKL7umQI3yy4=";
    };

    sourceRoot = "package";

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -R . "$out"
      runHook postInstall
    '';

    meta = {
      description = "Official Command Code provider extension for pi";
      homepage = "https://commandcode.ai";
      license = lib.licenses.asl20;
    };
  });

  # Both are keyed by the id the endpoint reports, which pi uses unchanged as the model id.
  # The free id ends after 2026-12-15; from then on museEmber must be "meta/muse-ember-1.1".
  museEmber = "meta/muse-ember-1.1:free";
  deepseekFlash = "deepseek/deepseek-v4.1-flash";

  # The extension gives a model 32768 output tokens when the endpoint reports no max_output_tokens, and the
  # endpoint reports none. Reasoning at max or high shares that budget with the answer, so state the limits.
  # Pi enables `max` only for a model whose thinkingLevelMap names a provider value for it.
  modelsJson = {
    providers.${providerId}.modelOverrides = {
      ${museEmber} = {
        maxTokens = 524288;
        thinkingLevelMap.max = "max";
      };
      ${deepseekFlash}.maxTokens = 393216;
    };
  };

  # Keyed by exact provider/modelId.
  thinkingLevels = {
    "${providerId}/${museEmber}" = "max";
    "${providerId}/${deepseekFlash}" = "high";
  };

  # T3 Code's pi provider offers only "Pi default", so pi's own default is the model the owner works with.
  defaultModelSettings = {
    defaultProvider = providerId;
    defaultModel = museEmber;
    defaultThinkingLevel = "max";
  };

  # Pi's built-in codemode: a script runs in a QuickJS worker inside the same srt sandbox, and every tool it
  # calls goes through the same tool_call/tool_result hooks as a direct call, so enabling it changes no guard.
  # "+codemode" adds the tool to pi's default selection instead of replacing it.
  codemodeSettings = {
    defaultTools = [ "+codemode" ];
    codemode.mode = "on";
  };

  # settings.json is mutable: pi rewrites it for the default model and every level the owner saves, so Home
  # Manager must not own it. Merge into it instead: the levels keep any value that is already there, while the
  # default model and codemode are declared here, so a model picked inside pi lasts until the next switch.
  # The declared tools are added to the saved defaultTools entries (their opposite entries are dropped), and
  # other codemode keys the owner saved stay.
  mergeSettings = ''
    settings="$HOME/.pi/agent/settings.json"
    if [ -L "$settings" ]; then
      echo "pi: $settings is a symlink; not applying the Command Code settings" >&2
    else
      mkdir -p "$(dirname "$settings")"
      [ -f "$settings" ] || echo '{}' >"$settings"
      merged="$(mktemp "$settings.XXXXXX")"
      if ${lib.getExe pkgs.jq} --argjson levels ${lib.escapeShellArg (builtins.toJSON thinkingLevels)} \
        --argjson defaults ${lib.escapeShellArg (builtins.toJSON defaultModelSettings)} \
        --argjson codemode ${lib.escapeShellArg (builtins.toJSON codemodeSettings.codemode)} \
        --argjson tools ${lib.escapeShellArg (builtins.toJSON codemodeSettings.defaultTools)} \
        '. + $defaults
         | .modelThinkingLevels = ($levels + (.modelThinkingLevels // {}))
         | .codemode = ((if (.codemode | type) == "object" then .codemode else {} end) + $codemode)
         | [$tools[] | if startswith("+") then "-" + .[1:] elif startswith("-") then "+" + .[1:] else empty end] as $opposites
         | .defaultTools = (
             (((.defaultTools // []) | if type == "array" then . else [] end
               | map(select(type == "string"))
               | map(. as $entry | select(($opposites | index($entry)) == null))
               | reduce .[] as $entry ([]; if index($entry) then . else . + [$entry] end))
              | reduce $tools[] as $tool (. ; if index($tool) then . else . + [$tool] end))
           )' "$settings" >"$merged"; then
        ${lib.getExe' pkgs.diffutils "cmp"} -s "$settings" "$merged" || mv "$merged" "$settings"
      else
        echo "pi: could not read $settings; not applying the Command Code settings" >&2
      fi
      rm -f "$merged"
    fi
  '';
in
{
  inherit
    extension
    modelsJson
    thinkingLevels
    defaultModelSettings
    codemodeSettings
    mergeSettings
    ;
}
