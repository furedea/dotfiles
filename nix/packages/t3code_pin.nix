# Pins T3 Code 0.1.15 on top of llm-agents' t3code package until llm-agents ships it.
#
# numtide/llm-agents.nix is stuck at 0.1.14: its scheduled update fails at the t3code.pnpmDeps
# prefetch with ERR_PNPM_OUTDATED_LOCKFILE, and the fix PR (numtide/llm-agents.nix#13408) was closed
# unmerged. The two changes it carried are mirrored here: pnpm 11.29.0 and the 0.1.15 source and
# dependency hashes. Upstream's unwrapped.nix is patched in place instead of copied, so every other
# build detail keeps following llm-agents, and a changed upstream layout fails evaluation.
#
# Remove this file, and the t3code-pin-still-needed check in nix/checks.nix, once llm-agents ships
# t3code >= 0.1.15 (the check fails then); use llm-agents.packages.${system}.t3code directly again.
{
  llm-agents,
  system,
}:
let
  llmNixpkgs = llm-agents.inputs.nixpkgs.legacyPackages.${system};
  inherit (llmNixpkgs) lib;

  upstreamUnwrapped = "${llm-agents}/packages/t3code/unwrapped.nix";

  replaceOnce =
    from: to: text:
    let
      parts = lib.splitString from text;
    in
    if builtins.length parts == 2 then
      lib.concatStringsSep to parts
    else
      throw "t3code_pin.nix: ${upstreamUnwrapped} no longer contains exactly one `${from}`; the pin is stale, so remove it or update it";

  patchedUnwrapped = builtins.toFile "t3code-unwrapped-0.1.15.nix" (
    lib.pipe (builtins.readFile upstreamUnwrapped) [
      (replaceOnce ''version = "0.1.14";'' ''version = "0.1.15";'')
      (replaceOnce "sha256-sR8dtnMN4GgSDIxpHf184n5LmclPPLGXsw+twSI/IlE=" "sha256-Xuey54cYbOaXg3RCbqgC+3+DKx/f56zhJ5CGxtPRR+I=")
      (replaceOnce "sha256-K7j5WuvXwTOWtK1o17e1Eh540BZtIm/8tvA8g1FHDnM=" "sha256-DS+bEMG64ETE8oJPLJbD2OcPMnK7KK59sN8Z+CsEJt0=")
    ]
  );

  # Upstream's lockfile has a direct `catalog:` dependency that a version-selector override also
  # covers (`"undici@^8": "catalog:"`). Only pnpm 11.28.12+ applies such overrides to catalog
  # dependencies (pnpm/pnpm#17922); nixpkgs' pnpm 11.27.0 rejects the lockfile.
  pnpm_11 = llmNixpkgs.pnpm_11.overrideAttrs (_: {
    version = "11.29.0";
    src = llmNixpkgs.fetchurl {
      url = "https://registry.npmjs.org/pnpm/-/pnpm-11.29.0.tgz";
      hash = "sha256-KRC2QNZQT2gqEbSzvKlmj/gS1B3XojzRWWlExEIU23E=";
    };
  });

  unwrapped = llmNixpkgs.callPackage patchedUnwrapped {
    inherit pnpm_11;
    flake = llm-agents;
    # Scope-only helpers of llm-agents that are not in nixpkgs; formatelf exists for Linux only.
    inherit (llm-agents.packages.${system}) versionCheckHomeHook;
    formatelf = llm-agents.packages.${system}.formatelf or null;
  };
in
llm-agents.packages.${system}.t3code.override { t3code-unwrapped = unwrapped; }
