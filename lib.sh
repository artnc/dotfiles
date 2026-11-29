#!/usr/bin/env bash
# Helpers that `install.sh` and `restart-agents.sh` source

# Colored stderr loggers
logE() {
  printf '%s%s%s\n' "$(tput setaf 1 2> /dev/null)" "${1//"${HOME}"/\~}" "$(tput sgr0 2> /dev/null)" >&2
}
logI() {
  printf '%s%s%s\n' "$(tput setaf 2 2> /dev/null)" "${1//"${HOME}"/\~}" "$(tput sgr0 2> /dev/null)" >&2
}

# Log an action (the first arg), then run its command (the other args) unless
# `DRY_RUN` is set. Log a failure instead of tripping `set -e` so that later
# steps still run. Pass a compound command to `eval` as one single-quoted string
run() {
  logI "${1}..."
  if [[ -n ${DRY_RUN:-} ]]; then
    return
  fi
  "${@:2}" || logE "${1} failed"
}
