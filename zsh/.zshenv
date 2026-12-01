# Drop duplicate PATH entries, which nested shells and re-sourcing .zshrc via
# `z` add since init commands such as the one below prepend to PATH each time
typeset -U path

# Doing this here instead of in .zshrc so that Claude Code can run node etc
if [[ -d "${HOME}/.local/share/mise/shims" ]]; then
  export PATH="${HOME}/.local/share/mise/shims:${PATH}"
fi

# Unity CLI (installed by Unity's install script into ~/.unity/bin) for non-interactive shells
export PATH="${HOME}/.unity/bin:${PATH}"

# Make mosh-server exit after 1 week without client contact. Otherwise orphans from
# ungraceful disconnects hold their UDP ports forever, and external mosh has only 11
# (60000-60010). Set here because mosh starts the server via non-interactive `zsh -c`
export MOSH_SERVER_NETWORK_TMOUT=604800

# Discover wirelessly paired Android devices over mDNS across all shells and
# coding agents
export ADB_MDNS_AUTO_CONNECT=1

# Point Playwright MCP at Arch's system Chromium instead of downloading its own
if [[ -x /usr/bin/chromium ]]; then
  export PLAYWRIGHT_MCP_EXECUTABLE_PATH=/usr/bin/chromium
fi

# Point SSH at the agent that `ssh-agent.socket` starts on demand so that
# KeePassXC can load my SSH key into it on unlock. Set here so that Sway apps (via
# `.zprofile`) and mosh sessions inherit it. Keep an existing value, e.g. from macOS
# launchd or a forwarded agent
if [[ -z ${SSH_AUTH_SOCK:-} && -S "${XDG_RUNTIME_DIR:-}/ssh-agent.socket" ]]; then
  export SSH_AUTH_SOCK="${XDG_RUNTIME_DIR}/ssh-agent.socket"
fi
