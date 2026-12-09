{
  lib,
  fetchFromGitHub,
  python3,
  versionCheckHook,
}:
let
  # Freehand requires anthropic>=1.13,<2: SDK 2.x changes API-key authentication, and Anthropic-compatible
  # endpoints still need the x-api-key header (Freehand 0.1.2 changelog). nixpkgs-unstable carries 2.x, so pin
  # the newest 1.x, the release Freehand's own installer (`uv tool install`) resolves. Its dependencies match 2.x.
  # The pin replaces anthropic in the whole Python set, so a dependency that ever needs it gets the same 1.x.
  python = python3.override {
    self = python;
    packageOverrides = _: super: {
      anthropic = super.anthropic.overridePythonAttrs {
        version = "1.17.0";
        src = fetchFromGitHub {
          owner = "anthropics";
          repo = "anthropic-sdk-python";
          tag = "v1.17.0";
          hash = "sha256-A4MOxZKCsc9LFiVDH1pL6ejDchOopJ4jHQiZQAwfbVU=";
        };
      };
    };
  };
in
python.pkgs.buildPythonApplication (finalAttrs: {
  pname = "freehand-ai";
  version = "0.1.4";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "microsoft";
    repo = "FreeHand";
    tag = "v${finalAttrs.version}";
    hash = "sha256-ksJ6s9HQshDNuz0rBtY/h3KhpDfGWm7uMWicz4s9T2o=";
  };

  build-system = [ python.pkgs.setuptools ];

  dependencies = [
    python.pkgs.anthropic
    python.pkgs.prompt-toolkit
    python.pkgs.rich
  ];

  pythonImportsCheck = [
    "anthropic"
    "freehand.cli"
  ];

  nativeInstallCheckInputs = [ versionCheckHook ];
  doInstallCheck = true;

  passthru = { inherit python; };

  meta = {
    description = "Agent harness that leaves the decisions to the model";
    homepage = "https://github.com/microsoft/FreeHand";
    changelog = "https://github.com/microsoft/FreeHand/blob/v${finalAttrs.version}/CHANGELOG.md";
    license = lib.licenses.mit;
    mainProgram = "freehand";
  };
})
