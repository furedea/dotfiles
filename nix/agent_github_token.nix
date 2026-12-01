# Tools the agent token script runs with, shared by the Home Manager launchd job and nix/checks.nix.
pkgs: {
  tools = [
    pkgs.coreutils
    pkgs.curl
    pkgs.gnugrep
    pkgs.jq
    pkgs.openssl
  ];
}
