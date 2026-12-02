#!/usr/bin/env bash
# Restart coding agents that run an outdated version (e.g. after `pu`): Hermes's
# gateway, and sessions in tmux panes, resuming each conversation in the same
# pane. Skip sessions that are mid-task (e.g. one that runs `install.sh`) so
# that we don't interrupt them

set -eu
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
shopt -s nullglob

# Restart Hermes's gateway if pacman updated Hermes after the gateway started,
# since the gateway would otherwise keep running its old code against the new
# files. `reload` makes the gateway finish its in-flight replies before it
# restarts itself (`ExecReload` in its unit). Compare times instead of inodes
# since the gateway runs the system Python, which Hermes updates don't replace
if command -v pacman > /dev/null && systemctl --user is-active --quiet hermes-gateway.service 2> /dev/null; then
  gateway_start="$(systemctl --user show -P ActiveEnterTimestamp --timestamp=unix hermes-gateway.service)"
  for desc in /var/lib/pacman/local/hermes-agent-[0-9]*/desc; do
    if (($(stat -c %Y "${desc}") > ${gateway_start#@})); then
      run 'Restarting Hermes gateway' systemctl --user reload hermes-gateway.service
    fi
  done
fi

if ! tmux list-sessions &> /dev/null; then
  exit 0
fi

# Kill an idle session's process, then type its resume command into its pane
restart_session() {
  local -r name="${1}"
  local -r state="${2}"
  local -r pid="${3}"
  local -r pane="${4}"
  shift 4
  if [[ ${state} != idle ]]; then
    logI "Skipping ${state} ${name}"
    return
  fi
  logI "Restarting ${name} in pane ${pane}..."
  if [[ -n ${DRY_RUN:-} ]]; then
    return
  fi
  # Wait for the pane's shell prompt to return before typing the command
  kill "${pid}"
  while kill -0 "${pid}" 2> /dev/null; do sleep 0.1; done
  tmux send-keys -t "${pane}" "$*" Enter
}

# Restart Claude Code sessions
if command -v claude > /dev/null; then
  while read -r pid id pane state name; do
    # Skip stale session files whose PID is gone or reused
    [[ $(ps -o args= -p "${pid}") == *claude* ]] || continue
    restart_session "Claude session ${name}" "${state}" "${pid}" "${pane}" claude --dangerously-skip-permissions --resume "${id}"
    # Pass /dev/null so that jq doesn't read stdin when no session files exist.
    # Skip Agent SDK sessions (e.g. under an ACP client), which also claim to
    # be "interactive" but run in a pane that has no shell to type `claude` into
  done < <(jq -r --arg v "$(claude --version | cut -d ' ' -f 1)" 'select(.entrypoint == "cli" and .kind == "interactive" and .version != $v and .tmux != null) | "\(.pid) \(.sessionId) \(.tmux | split(".")[-1]) \(.status) \(.name)"' ~/.claude/sessions/*.json /dev/null)
fi

# Restart Antigravity sessions. Read the session files that
# `antigravity/hook-status.sh` writes
if command -v agy > /dev/null; then
  for session_file in "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}"/agy-sessions/*; do
    pid="${session_file##*/}"
    # Skip stale session files whose PID is gone or reused
    [[ $(ps -o comm= -p "${pid}") == *agy ]] || continue
    # Skip sessions that still run the installed binary. Compare inodes since
    # pacman deletes the old binary while the self-updater of a writable install
    # renames it to `agy.<timestamp>.old`. Ask `lsof` on macOS, which lacks
    # `/proc`
    if [[ "$(uname)" == Linux ]]; then
      exe_inode="$(ls -iL "/proc/${pid}/exe" | awk '{ print $1 }')"
    else
      exe_inode="$(lsof -a -p "${pid}" -d txt -Fi | awk '/^i/ { print substr($0, 2); exit }')"
    fi
    [[ ${exe_inode} != "$(ls -iL "$(command -v agy)" | awk '{ print $1 }')" ]] || continue
    read -r state id pane < "${session_file}"
    restart_session "Antigravity session ${id}" "${state}" "${pid}" "${pane}" agy --dangerously-skip-permissions --conversation "${id}"
  done
fi
