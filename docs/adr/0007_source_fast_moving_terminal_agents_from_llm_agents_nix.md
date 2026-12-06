# ADR-0007: Source fast-moving terminal agents from llm-agents.nix

In the context of keeping fast-moving terminal agents reproducible, facing dedicated pins
that lagged both upstream and `llm-agents.nix`, we decided for sourcing exactly Claude Code and Codex
from `numtide/llm-agents.nix` and against retaining their dedicated flake inputs or using the
older nixpkgs package, to centralize timely updates without installing the catalog wholesale,
accepting that both tools share one package source and lock-file update boundary.
