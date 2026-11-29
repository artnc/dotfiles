#!/usr/bin/env bash

# Record whether this tmux session is busy or idle (the first arg) so that
# `restart-agents.sh` can restart idle sessions after an upgrade. Antigravity
# has no session files like Claude Code's `~/.claude/sessions/<pid>.json`
# https://antigravity.google/docs/hooks
if [[ -z ${TMUX_PANE:-} ]]; then
  exit 0
fi

# Find the `agy` process since hooks run under a shell
pid=$$
while [[ $(ps -o comm= -p "${pid}") != *agy ]]; do
  pid=$(($(ps -o ppid= -p "${pid}")))
  if ((pid <= 1)); then
    exit 0
  fi
done

# Write "<state> <conversation> <pane>". Treat a `Stop` with `fullyIdle` false
# as busy since background subagents or tasks still run
dir="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/agy-sessions"
mkdir -p "${dir}"
jq -r --arg event "${1}" --arg pane "${TMUX_PANE}" '"\(if $event == "idle" and .fullyIdle != false then "idle" else "busy" end) \(.conversationId) \($pane)"' > "${dir}/${pid}"

# Never fail since a failed hook could block the turn
exit 0
