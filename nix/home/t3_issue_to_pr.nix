# Policy for agent-platform's packaged T3 `issue_to_pr.ts` workflow.
# Only issues explicitly labeled `agent:run` by a trusted actor are dispatched.
{ homeDirectory }:
let
  ghq = repo: "${homeDirectory}/ghq/github.com/furedea/${repo}";
  gated = repo: implementationChecks: {
    repository = "furedea/${repo}";
    project = ghq repo;
    required_checks = [
      "all-green"
      "review-gate / review-gate"
    ];
    implementation_checks = implementationChecks;
  };
in
{
  trusted_owners = [ "furedea" ];
  # GraphQL node IDs for @furedea and @furedea-agent[bot].
  # Adding `agent:run` through gh-gw always requires inline owner confirmation.
  trusted_authors = [
    "U_kgDOB-EKtQ"
    "BOT_kgDOFH54dg"
  ];
  trusted_labelers = [
    "U_kgDOB-EKtQ"
    "BOT_kgDOFH54dg"
  ];
  blocked_repositories = [ ];
  concurrency = 6;
  model = {
    instance_id = "codex";
    name = "gpt-6.3-astra";
    options = [
      {
        id = "reasoningEffort";
        value = "xhigh";
      }
    ];
  };
  repositories = [
    (gated "agent-config" [
      "static-checks"
      "test"
      "bats"
      "render"
      "execpolicy"
      "bootstrap"
      "nix-build"
      "nix-check / nix-check"
    ])
    (gated "agent-harness" [
      "static-checks"
      "test"
      "kani"
      "nix-check / nix-check"
    ])
    (gated "agent-platform" [
      "static-checks"
      "test"
      "kani"
      "release-binary"
      "nix-check / nix-check"
    ])
    (gated "dotfiles" [
      "test-bats"
      "typecheck-python"
      "test-python"
      "depcheck-python"
      "nix-check / nix-check"
    ])
    (gated "furedea" [ "validate" ])
    (gated "furedea.com" [
      "lint"
      "format"
      "typecheck"
      "test"
      "build"
      "e2e"
      "nix-check / nix-check"
    ])
    (gated "renovate-config" [
      "renovate-config"
      "nix-check / nix-check"
    ])
    {
      repository = "furedea/reusable-workflows";
      project = ghq "reusable-workflows";
      required_checks = [ "all-green" ];
      implementation_checks = [
        "test"
        "nix-check / nix-check"
        "nix-setup"
      ];
    }
    (gated "template-go" [
      "static-checks"
      "test"
      "nix-check / nix-check"
    ])
    (gated "template-minimal" [ "nix-check / nix-check" ])
    (gated "template-python" [
      "typecheck-python"
      "depcheck-python"
      "test-python"
      "nix-check / nix-check"
    ])
    (gated "template-rust" [
      "static-checks"
      "test"
      "nix-check / nix-check"
    ])
    (gated "template-tex" [ "nix-check / nix-check" ])
    (gated "template-typescript" [
      "static-checks"
      "test"
      "nix-check / nix-check"
    ])
    (gated "treefmt-config" [ "nix-check / nix-check" ])
  ];
}
