# harness-doctor (furedea/dotfiles#580): the command and the success stamps scheduled launchd jobs
# leave for it, shared by the Home Manager module and nix/checks.nix.
{
  pkgs,
  python,
  stateDir,
}:
rec {
  successFile = job: "${stateDir}/jobs/${job}.last-success";
  recordSuccess = pkgs.writeShellScript "record_success" (
    builtins.readFile ../scripts/harness-doctor/record_success.sh
  );
  # A scheduled job's ProgramArguments, run so that each success leaves a stamp the doctor reads.
  stamped =
    job: programArguments:
    [
      "${recordSuccess}"
      (successFile job)
    ]
    ++ programArguments;
  # Asks Spotlight whether it indexes a folder the user keeps out through Search Privacy. timeout is
  # pinned because not every macOS ships one; mdfind comes from /usr/bin on the doctor's PATH.
  spotlightExcluded = pkgs.writeShellApplication {
    name = "spotlight_excluded";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ../scripts/harness-doctor/spotlight_excluded.sh;
  };
  script = ../doctor/harness_doctor.py;
  # settings: what the script reads with --config; passthru.settingsFile lets nix/checks.nix parse it.
  package =
    settings:
    let
      settingsFile = pkgs.writeText "harness-doctor.json" (builtins.toJSON settings);
    in
    (pkgs.writeShellScriptBin "harness-doctor" ''
      exec ${python} -I -B ${script} --config ${settingsFile} "$@"
    '').overrideAttrs
      { passthru = { inherit settingsFile; }; };
}
