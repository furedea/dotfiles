# PATH / env vars
export PATH="/opt/homebrew/bin:$PATH"
export PATH="$HOME/.local/bin:$PATH"
export PATH="$HOME/.gem/bin:$PATH"
export XDG_CONFIG_HOME="$HOME/.config"

# Cargo
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

# Homebrew
eval "$(/opt/homebrew/bin/brew shellenv)"

# Tool initializations (bash)
eval "$(zoxide init bash --cmd j)"
eval "$(starship init bash)"
eval "$(atuin init bash --disable-up-arrow)"

# Aliases
alias vi="nvim"
alias vim="nvim"
alias view="nvim -R"
# ls, cat, grep, find and du stay the real commands: bash has no abbreviations, and rg and fd are
# not option-compatible with grep and find (see zsh/zshrc). Call eza, bat, rg, fd and dust by name.
alias ll="eza -la --git"
alias lt="eza --tree --level=2"
alias cd="j"
