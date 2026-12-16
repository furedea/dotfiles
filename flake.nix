{
  description = "furedea's dotfiles";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-darwin.url = "github:nix-darwin/nix-darwin/nix-darwin-26.05";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager/release-26.05";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    # Homebrew itself is left on the revision nix-homebrew pins. Overriding it
    # strands Homebrew behind homebrew-core, whose formulae always come from the
    # current API: brew 6.0.12 lacked the `symlink overwrite:` keyword and the
    # `bootstrap_cpython` install step, so post-install failed for openssl@3 and
    # python@3.11, and `brew install` then exited non-zero.
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
    llm-agents.url = "github:numtide/llm-agents.nix";
    agent-harness = {
      url = "github:furedea/agent-harness";
      inputs.home-manager.follows = "home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    agent-config = {
      url = "github:furedea/agent-config";
      inputs = {
        agent-harness.follows = "agent-harness";
        nixpkgs.follows = "nixpkgs";
        nixpkgs-unstable.follows = "nixpkgs-unstable";
        treefmt-config.follows = "treefmt-config";
      };
    };
    agent-platform = {
      url = "github:furedea/agent-platform";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        treefmt-config.follows = "treefmt-config";
      };
    };
    treefmt-config = {
      url = "github:furedea/treefmt-config/v0.1.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      nixpkgs-unstable,
      nix-darwin,
      home-manager,
      nix-homebrew,
      llm-agents,
      agent-harness,
      agent-config,
      agent-platform,
      treefmt-config,
      ...
    }:
    let
      username = "kaito";
      system = "aarch64-darwin";
      dotfilesDir = "/Users/${username}/ghq/github.com/furedea/dotfiles";
      allowUnfreePredicate =
        pkg:
        builtins.elem pkg.pname [
          "zsh-abbr"
          "claude-code"
          "antigravity-cli"
          "1password-cli"
        ];
      pkgs = import nixpkgs {
        inherit system;
        config = { inherit allowUnfreePredicate; };
      };
      unstable = import nixpkgs-unstable {
        inherit system;
        config = { inherit allowUnfreePredicate; };
      };
      homeSpecialArgs = {
        inherit
          username
          dotfilesDir
          unstable
          llm-agents
          agent-harness
          agent-config
          agent-platform
          treefmt-config
          system
          ;
      };
      hosts = {
        mba = {
          enableT3Service = false;
          enableAtuinServer = false;
        };
        mbp = {
          enableT3Service = true;
          enableAtuinServer = true;
        };
      };
      homeModules = [
        agent-harness.homeManagerModules.default
        ./nix/home/default.nix
      ];
      hostHomeSpecialArgs =
        { enableT3Service, enableAtuinServer }:
        homeSpecialArgs // { inherit enableT3Service enableAtuinServer; };
      mkDarwinConfiguration =
        host@{
          enableT3Service,
          ...
        }:
        nix-darwin.lib.darwinSystem {
          specialArgs = {
            inherit
              username
              enableT3Service
              agent-config
              ;
          };
          modules = [
            ./nix/darwin/default.nix
            nix-homebrew.darwinModules.nix-homebrew
            home-manager.darwinModules.home-manager
            {
              # Allowlist for packages with non-free licenses (nixpkgs blocks unfree by default).
              # Use allowUnfreePredicate instead of allowUnfree = true to avoid
              # accidentally permitting other proprietary packages.
              #   zsh-abbr         : CC-BY-NC-SA-4.0 + Hippocratic License v3.0 (both free=false)
              #   claude-code      : Anthropic proprietary (via numtide/llm-agents.nix)
              #   antigravity-cli  : Google proprietary (via numtide/llm-agents.nix)
              #   1password-cli    : AgileBits proprietary CLI
              nixpkgs.config.allowUnfreePredicate = allowUnfreePredicate;

              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "bak";
                extraSpecialArgs = hostHomeSpecialArgs host;
                users.${username}.imports = homeModules;
              };
            }
          ];
        };
      # Systems with a dev shell and a formatter; the checks run on aarch64-darwin and x86_64-linux.
      devSystems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      lintToolsFor =
        systemPkgs:
        import ./nix/lint_tools.nix {
          inherit (nixpkgs) lib;
          inherit treefmt-config;
          pkgs = systemPkgs;
        };
      # `nix flake check` fails when a tracked file is not formatted or a linter reports it.
      formattingCheck = systemPkgs: { formatting = (lintToolsFor systemPkgs).treefmt.check self; };
      # `runner` builds the trivial check derivations, so it must match the
      # system that builds them; `pkgs` only supplies Darwin package metadata.
      checkSetFor =
        runner:
        import ./nix/checks.nix {
          inherit pkgs inputs runner;
          inherit (nixpkgs) lib;
          home = self.homeConfigurations."${username}@mbp".config;
          inherit (self) homeConfigurations;
          darwin = self.darwinConfigurations;
        };
    in
    {
      # Evaluation checks run on both systems so Linux CI covers the Darwin
      # configurations; checks that build Darwin binaries stay on Darwin.
      checks = {
        ${system} = with checkSetFor pkgs; evaluation // darwinOnly // formattingCheck pkgs;
        x86_64-linux =
          let
            linuxPkgs = nixpkgs.legacyPackages.x86_64-linux;
          in
          (checkSetFor linuxPkgs).evaluation // formattingCheck linuxPkgs;
      };

      # `nix fmt` formats the whole tree; `treefmt <file>` in the dev shell formats one file.
      formatter = nixpkgs.lib.genAttrs devSystems (
        sys: (lintToolsFor nixpkgs.legacyPackages.${sys}).treefmt
      );

      # The config Home Manager installs as ~/dprint.json; the esa Bats specs format with it.
      packages = nixpkgs.lib.genAttrs devSystems (sys: {
        dprint-config = (lintToolsFor nixpkgs.legacyPackages.${sys}).dprintConfig;
      });

      darwinConfigurations = builtins.mapAttrs (_: mkDarwinConfiguration) hosts;

      # Home Manager picks `<user>@<hostname>` when `--flake` names no output.
      homeConfigurations = nixpkgs.lib.mapAttrs' (
        hostName: host:
        nixpkgs.lib.nameValuePair "${username}@${hostName}" (
          home-manager.lib.homeManagerConfiguration {
            inherit pkgs;
            extraSpecialArgs = hostHomeSpecialArgs host;
            modules = homeModules;
          }
        )
      ) hosts;

      # Dev shell for local work, consumed by direnv (`use flake`).
      devShells = nixpkgs.lib.genAttrs devSystems (
        sys:
        let
          shellPkgs = nixpkgs.legacyPackages.${sys};
          shellUnstable = nixpkgs-unstable.legacyPackages.${sys};
          lintTools = lintToolsFor shellPkgs;
        in
        {
          default = shellPkgs.mkShell {
            env = {
              UV_PYTHON_DOWNLOADS = "never";
              UV_PYTHON_PREFERENCE = "only-system";
            };
            packages = [
              lintTools.treefmt
              shellPkgs.bats
              # `bats --jobs` runs tests through GNU parallel.
              shellPkgs.parallel
              shellPkgs.commitlint
              # The same dprint the Home Manager profile gives the editor.
              shellUnstable.dprint
              # Headless Neovim runs the esa and LSP Bats specs on Linux.
              shellPkgs.neovim
              shellPkgs.prek
              # Same uv and Python as the Home Manager profile; Nix owns the interpreter, uv owns dependencies.
              shellUnstable.uv
              shellUnstable.python315
              # The zsh Bats specs run the startup files under the pinned zsh, not the runner image's.
              shellPkgs.zsh
            ];
            # --overwrite replaces earlier lefthook shims instead of keeping them as `.legacy` hooks.
            # An agent sandbox cannot write the prek cache or the hooks directory; the shell must
            # still start there, including under `set -e` loaders such as direnv.
            shellHook = ''
              prek install --overwrite --quiet || echo "prek install failed; run it outside the sandbox" >&2
            '';
          };
        }
      );
    };
}
