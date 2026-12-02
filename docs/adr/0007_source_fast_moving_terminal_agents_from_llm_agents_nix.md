# ADR-0007: Source fast-moving terminal agents from llm-agents.nix

In the context of keeping fast-moving terminal agents reproducible, facing a dedicated Herdr pin
that lagged both upstream and `llm-agents.nix`, we decided for sourcing exactly Claude Code, Codex,
and Herdr from `numtide/llm-agents.nix` and against retaining the dedicated Herdr flake or using the
older nixpkgs package, to centralize timely updates without installing the catalog wholesale,
accepting that all three tools now share one package source and lock-file update boundary. An earlier
decision that sourced only Claude Code and Codex from `llm-agents.nix`, instead of keeping their dedicated
flake inputs, is widened to include Herdr, whose dedicated pin lagged.
