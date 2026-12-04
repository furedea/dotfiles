# Preserve inherited tool precedence and keep each entry only once.
typeset -U path PATH
function _insert_fallback_paths() {
  local -a _missing
  local _entry _index=1
  for _entry in "$@"; do
    (( ${path[(Ie)$_entry]} )) || _missing+=("$_entry")
  done
  (( ${#_missing} )) || return 0
  for _entry in "${path[@]}"; do
    case "$_entry" in
      /usr/local/bin|/usr/bin|/bin|/usr/sbin|/sbin) break ;;
    esac
    (( _index++ ))
  done
  path=("${(@)path[1,_index-1]}" "${_missing[@]}" "${(@)path[_index,-1]}")
}

_insert_fallback_paths "$HOME/.local/bin" "$HOME/.cargo/bin" "$HOME/.gem/bin"
# Enforced on every zsh start so stale inherited environments
# (e.g. a long-running herdr server snapshot) cannot override it.
export EDITOR=nvim
export VISUAL=nvim
# agent-browser bundles no browser on Darwin; use the Homebrew cask Chrome.
export AGENT_BROWSER_EXECUTABLE_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

# Disable default-on telemetry and update checks (gh, gh-stack, Homebrew, dsh, agent-browser).
export GH_TELEMETRY=disabled
export GH_STACK_NO_UPDATE_NOTIFIER=1
export HOMEBREW_NO_ANALYTICS=1
export DSH_TELEMETRY_DISABLED=1
export AGENT_BROWSER_NO_VERSION_CHECK=1

# gh-gw asks the GitHub Gateway, which the github-gateway launchd agent serves here.
export GITHUB_GATEWAY_SOCKET="$HOME/.local/state/agent-platform/run/github-gateway.sock"

# T3 Code sends telemetry unless this parses as false; the desktop app forwards it to its server (ADR-0048).
export T3CODE_TELEMETRY_ENABLED=false
# Belt and braces: relay tracing also stops when T3 OTel export is disabled (ADR-0048).
export T3CODE_OTEL_SDK_DISABLED=true
# T3 Code 0.1.13+ honors the cross-tool opt-out and the desktop app forwards it too (ADR-0048).
export DO_NOT_TRACK=1
