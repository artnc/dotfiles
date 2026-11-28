#!/usr/bin/env bash

set -eu

# Title the notification by event, since the Notification hook also runs this
# script for permission prompts and MCP forms
if [[ "$(jq -r .hook_event_name)" == Notification ]]; then
  title='Claude needs input'
else
  title='Claude finished'
fi

# Show notification
dir_name="$(basename "${PWD}")"
if [[ "$(uname)" == Darwin ]]; then
  # Pass text as arguments instead of interpolating it into the script, so that
  # a quote in the directory name can't break or inject AppleScript
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title (item 2 of argv)' -e 'end run' "${dir_name}" "${title}"
else
  # Ignore failure on headless sessions, e.g. "GDBus.Error:org.freedesktop.DBus.Error.
  # ServiceUnknown: The name is not activatable"
  notify-send "${title}" "${dir_name}" 2> /dev/null || true
fi
# Ring the bell via Claude Code, which makes Ghostty play its `bell-audio-path`
# sound. Hooks have no controlling terminal, so writes to `/dev/tty` fail. This
# must be the script's only stdout
# https://code.claude.com/docs/en/hooks#emit-terminal-notifications
echo '{"terminalSequence": "\u0007"}'

# Transfer Claude permission declarations from local repo to global settings
global_settings="${HOME}/.claude/settings.json"
local_settings=".claude/settings.local.json"
if [[ -f ${local_settings} ]]; then
  yq -i ". *+ load(\"${local_settings}\")" "${global_settings}"
  rm "${local_settings}"
fi

# Sort Claude settings and drop array duplicates, which the `*+` merge above
# appends. `-e` aborts on an empty file (e.g. mid-write by another session),
# which jq would otherwise "sort" into a blank `settings.json`
new_json="$(jq -eS 'walk(if type == "array" then unique else . end)' "${global_settings}")"
# Rewrite only on change, since each write reloads settings in all running
# sessions and lets them read a half-written file
if [[ ${new_json} != "$(< "${global_settings}")" ]]; then
  echo "${new_json}" > "${global_settings}"
fi
