if [[ "${OSTYPE}" == darwin* ]]; then
  IS_MAC=true
  alias date='gdate'  # GNU `date` provides nanosecond precision
else
  IS_MAC=false
fi
zmodload zsh/datetime # Provides EPOCHREALTIME, avoiding `date` forks
start=${EPOCHREALTIME}

# Alias Tailscale's macOS CLI before defining functions that call it (e.g.
# `send()`) since zsh expands aliases when it parses a function body
# https://tailscale.com/kb/1080/cli/?tab=macos#using-the-cli
tailscale_mac='/Applications/Tailscale.app/Contents/MacOS/Tailscale'
if [[ ${IS_MAC} == true ]] && [[ -f ${tailscale_mac} ]]; then
  alias tailscale="${tailscale_mac}"
fi

##################################################################### Functions

# Mainly intended for use inside this .zshrc
function _command_exists {
  command -v "$1" > /dev/null
}
function _source_if_exists {
  [[ -f "$1" ]] && . "$1"
}
# Source the cached output of a slow `eval "$(cmd)"`-style init command (e.g.
# `brew shellenv`), regenerating the cache whenever the command's binary is
# newer than it. Run `rm -r ~/.cache/zsh` to force regeneration
function _evalcache {
  local -r cache="${XDG_CACHE_HOME:-${HOME}/.cache}/zsh/${1:t}.zsh"
  if [[ ! -s "${cache}" || "${commands[${1:t}]:-${1}}" -nt "${cache}" ]]; then
    mkdir -p "${cache:h}"
    "$@" > "${cache}"
  fi
  . "${cache}"
}

# Run the given command and then play a sound to signal completion
# TODO: Implement for Linux too?
function beep {
  afplay '/System/Library/Sounds/Tink.aiff'
  caffeinate "$@" || true
  afplay '/System/Library/Sounds/Glass.aiff'
}

# Headless Claude Code review and autofixer
function cr() (
  claude -p --dangerously-skip-permissions "/code-review xhigh --fix $*"
)

# Mount/unmount LUKS-encrypted HDD
function hdd {
  local -r mount_name='seagate'
  local -r mount_point="/mnt/${mount_name}"
  local -r mapper_path="/dev/mapper/${mount_name}"
  if mountpoint -q "${mount_point}"; then
    # Unmount. Stop Immich first since its bind mount keeps the fs busy, which
    # makes `luksClose` fail with "device in use"
    docker compose --project-directory ~/immich-app stop immich-server
    sudo umount "${mapper_path}" || return 1
    sleep 1
    sudo cryptsetup luksClose "${mount_name}"
  else
    # Mount. Address the LUKS container by UUID: the drive re-enumerated from
    # sda1 to sdb1 on 2026-10-04, so the hardcoded sda1 opened nothing and ext4
    # aborted its journal with "ext4_journal_check_start" once I/O started failing
    sudo cryptsetup luksOpen /dev/disk/by-uuid/4a49b7bb-8bda-440b-8c60-a073b79d9c60 "${mount_name}" || return 1
    sleep 1
    # Replay the journal and repair before mounting, in case the last unmount was
    # unclean. Preen mode (-p) fixes only unambiguously-safe problems. Exit codes
    # are a bitmask: 1 = errors corrected, 2 = corrected and reboot advised, but
    # >=4 means errors remain, so refuse to mount rather than touch a broken fs
    sudo fsck -p "${mapper_path}"
    if (( $? >= 4 )); then
      echo "hdd: fsck left errors uncorrected. Mapper is still open; run: sudo fsck -f ${mapper_path}" >&2
      return 1
    fi
    sudo mkdir -p "${mount_point}"
    sudo mount "${mapper_path}" "${mount_point}" || return 1
    # Start Immich, which refuses to start at boot while the drive is unmounted
    docker compose --project-directory ~/immich-app up -d
  fi
}

# "p" as in "print". Delegates to `ls` for folders and `less` for files
function p {
  # Avoid naming this `path`, which zsh ties to `$PATH`
  local target="${1:-.}"
  if [[ -L "${target}" ]]; then
    target="$(/usr/bin/readlink -f "${target}")"
  fi
  if [[ -f "${target}" ]]; then
    /usr/bin/less -M "${target}"
  elif [[ ${IS_MAC} = true ]]; then
    /bin/ls -AGlo "${target}"
  else
    /usr/bin/ls --almost-all --color=auto --no-group -l "${target}"
  fi
}

# Stage all files and commit with message
function gc {
  if (( ${#1} > 69 )); then # GitHub wraps first line after 69 chars
    echo "Commit message was ${#1} characters long."
    return
  fi
  [[ -n "${NO_ADD}" ]] || git add --all
  if git config --get remote.origin.url | grep -qF '/duolingo/'; then
    GIT_CONFIG_VALUE_1="$(printf %s "moc.ogniloud@tra" | rev)" git commit -m "$@"
  else
    git commit -m "$@"
  fi
}
function gcna {
  NO_ADD=1 gc "$@"
}

# This function converts the HEAD commit into a new GitHub branch. Workflow:
#   1. Write code while on any branch, e.g. master
#   2. Commit change directly onto branch
#   3. Run `gpr` ("git push to review") to fork a new branch, push it to
#      GitHub, and reset the original branch to its previous commit
function gpr() (
  set -eu
  git log -n 1 | grep -q Chaidarun # Sanity check that I'm on my own commit
  local -r NEW_BRANCH_NAME=$(git log --format=%B -n 1 HEAD \
    | head -1 \
    | xargs -0 echo -n \
    | tr '[:space:]' '-' \
    | tr -cd '[:alnum:]-' \
    | sed -e 's/^-*//g' -e 's/-*$//g' -e 's/---*/-/g' \
    | tr '[:upper:]' '[:lower:]' \
  )
  git checkout -b "${NEW_BRANCH_NAME}"
  git push --set-upstream origin "${NEW_BRANCH_NAME}"
  git checkout -
  git reset --hard HEAD~1
)

# Convert all .mov files in /tmp to .mp4
function mp4 {
  local mov_file
  while read -r mov_file; do
    local base_name="${mov_file%.mov}"
    local mp4_file="${base_name}.mp4"
    if [[ ! -f "${mp4_file}" ]]; then
      echo "Creating ${mp4_file}..."
      ffmpeg -nostdin -i "${mov_file}" -loglevel error -vcodec h264 "${mp4_file}" || return 1
    fi
  done < <(find -H /tmp -maxdepth 1 -type f -name '*.mov' | sort)
  echo 'Done!'
}

# Print the adb transport of the one connected device whose
# ro.build.characteristics matches $1: "watch", or "phone" for anything that is
# not a watch. Empty output and nonzero exit unless exactly one device matches
function _adb_device_of_type {
  local -r want="$1"
  local serial hw characteristics match='' match_hw=''
  # adb's mDNS auto-connect already surfaces paired devices in `adb devices`
  # under their service name, so we just classify whatever is connected
  while read -r serial; do
    # </dev/null so that adb doesn't drain the loop's stdin (the device list)
    read -r hw characteristics < <(adb -s "${serial}" shell 'echo $(getprop ro.serialno) $(getprop ro.build.characteristics)' </dev/null 2>/dev/null | tr -d '\r')
    if [[ "${want}" == watch ]]; then
      [[ "${characteristics}" == *watch* ]] || continue
    else
      [[ "${characteristics}" == *watch* ]] && continue
    fi
    # One device can have two connections (mDNS auto-connect plus `adb connect`
    # by ip:port), so skip any whose hardware serial we already matched
    [[ -n "${match}" && "${hw}" == "${match_hw}" ]] && continue
    # A second distinct match means we can't tell them apart, so refuse to guess
    [[ -n "${match}" ]] && return 1
    match="${serial}" match_hw="${hw}"
  done < <(adb devices | awk 'NR>1 && $2=="device" {print $1}')
  [[ -n "${match}" ]] && print -r -- "${match}"
}

# Best-effort explicit connect for the rare case where adb's mDNS auto-connect
# is off. If auto-connect is on, this adds a second connection to the same device
# under its ip:port, which `_adb_device_of_type` dedupes. Tries every ip:port adb
# advertises for the `_adb-tls-connect._tcp` service, so it doesn't depend on the
# exact column layout of `adb mdns services`
function _adb_mdns_connect {
  local line tok
  adb mdns services 2>/dev/null | while read -r line; do
    [[ "${line}" == *_adb-tls-connect._tcp* ]] || continue
    for tok in ${(z)line}; do
      [[ "${tok}" == *:* ]] && adb connect "${tok}" >/dev/null 2>&1
    done
  done
}

# Fallback for LANs where adb's mDNS discovery finds nothing (e.g. a router that
# drops multicast, or a phone that stops advertising because it wrongly thinks
# that it's still connected). Scans the LAN's devices for open TCP ports in
# Linux's ephemeral range, where wireless debugging's port lands, runs `adb
# connect` on each, and disconnects the ones that don't come up as devices. Only
# reaches devices that this machine has already paired with
function _adb_scan_connect {
  # Don't print job control messages for the background jobs below
  setopt local_options no_monitor no_notify
  local i target

  # Find the LAN interface and this machine's address on it. Use the main
  # table's default route since `ip route get` picks Tailscale's exit node
  local -ra route=(${(z)"$(ip -4 route show default | head -n 1)"})
  local -r dev="${route[${route[(i)dev]}+1]}" src="${route[${route[(i)src]}+1]}"
  [[ -n "${dev}" && -n "${src}" ]] || return 1

  # Ping every address in the /24 so that the device shows up in the neighbor
  # table
  for i in {1..254}; do
    ping -c 1 -W 1 "${src%.*}.${i}" >/dev/null 2>&1 &
  done
  wait

  # Scan the ephemeral ports (Linux's default `ip_local_port_range`) of the
  # neighbors with randomized MAC addresses (i.e. the locally administered bit is
  # set), which Android uses by default. Skipping other devices keeps the scan
  # short. Over Wi-Fi, 4000 connections at a time with a 0.5 s timeout missed
  # most of a phone's ports, but 1000 with 1.5 s found its port
  local -ra targets=($(python3 -I -c '
import asyncio, itertools, sys

async def worker(targets):
    for host, port in targets:
        try:
            _, w = await asyncio.wait_for(asyncio.open_connection(host, port), 1.5)
            w.close()
            print(f"{host}:{port}")
        except Exception:
            pass

async def main():
    targets = itertools.product(sys.argv[1:], range(32768, 61000))
    await asyncio.gather(*(worker(targets) for _ in range(1000)))

asyncio.run(main())
' $(ip -4 neigh show dev "${dev}" | awk '/lladdr/ && $3 ~ /^.[26ae]/ {print $1}')))

  # Try each open port as an adb endpoint, then drop the ones that didn't come up
  for target in "${targets[@]}"; do
    timeout 5 adb connect "${target}" >/dev/null 2>&1 &
  done
  wait
  for target in "${targets[@]}"; do
    [[ "$(adb -s "${target}" get-state 2>/dev/null)" == device ]] || adb disconnect "${target}" >/dev/null 2>&1
  done
}

# Ensure a wireless-debugging device of type $1 ("watch" or "phone") is connected
# over the LAN and print its adb transport on stdout. adb discovers paired
# devices over mDNS on its own (ADB_MDNS_AUTO_CONNECT, on by default), so the
# rotating ip:port never has to be entered - only a one-time pairing does
function _adb_ensure {
  local -r type="$1"
  local found i

  # Wait briefly for mDNS to surface the device (nudging a connect in case
  # auto-connect is off), then classify it by type
  for i in {1..10}; do
    found="$(_adb_device_of_type "${type}")" && { print -r -- "${found}"; return 0; }
    _adb_mdns_connect
    sleep 0.5
  done

  # Scan the LAN in case mDNS discovery is what's broken
  echo "No ${type} found over mDNS. Scanning the LAN for it..." >&2
  _adb_scan_connect
  found="$(_adb_device_of_type "${type}")" && { print -r -- "${found}"; return 0; }

  # Nothing appeared: this machine has probably never paired with the device.
  # Pairing is one-time
  echo "No ${type} found. On the device: Settings > Developer options > Wireless debugging." >&2
  local target code
  if [[ "${type}" == phone ]]; then
    # Pair by QR code like Android Studio does. The QR code holds a made-up
    # service name and password, and scanning it makes the phone advertise a
    # pairing service under that name over mDNS, which reveals its ip:port
    local -r name="studio-${RANDOM}${RANDOM}"
    code="${RANDOM}${RANDOM}${RANDOM}"
    echo 'If this machine has never paired with it, open "Pair device with QR code" and scan:' >&2
    qrencode -t ANSIUTF8 "WIFI:T:ADB;S:${name};P:${code};;" >&2
    local line tok
    for i in {1..120}; do
      line="$(adb mdns services 2>/dev/null | grep -F "${name}" | grep -F _adb-tls-pairing._tcp)"
      for tok in ${(z)line}; do
        [[ "${tok}" == *:* ]] && target="${tok}"
      done
      [[ -n "${target}" ]] && break
      sleep 0.5
    done
    if [[ -z "${target}" ]]; then
      echo 'Timed out waiting for the scan. Is the phone on the same Wi-Fi as this machine?' >&2
      return 1
    fi
  else
    # Watches have no camera, so pair with the code shown on the watch instead
    echo 'If this machine has never paired with it, open "Pair device with pairing code" and enter:' >&2
    local host pair_port
    read "host?Device IP address (top of the Wireless debugging screen): "
    read "pair_port?Pairing port: "
    read "code?Pairing code: "
    target="${host}:${pair_port}"
  fi
  # Send adb's output to stderr since callers capture stdout as the transport
  adb pair "${target}" "${code}" >&2 || return 1

  # After pairing, mDNS auto-connect should bring it online within a few seconds
  for i in {1..20}; do
    found="$(_adb_device_of_type "${type}")" && { print -r -- "${found}"; return 0; }
    _adb_mdns_connect
    sleep 0.5
  done
  echo "Paired but no ${type} came online; is Wireless debugging still enabled?" >&2
  return 1
}

# Build a Gradle module's release APK and install+launch it on a connected
# device. $1 = device addr (ip:port). $2 = Gradle task. $3 = module dir, which is
# also where the release APK and the module's applicationId live
function _adb_deploy {
  local -r addr="$1" task="$2" module="$3"
  echo 'Building APK...'
  JAVA_HOME="${JAVA_HOME:-/opt/android-studio/jbr}" ./gradlew "${task}" || return 1
  # Scope to the AGP output dir so that the search skips the huge
  # build/intermediates tree
  local -r apk="$(find "${module}/build/outputs/apk" -path '*release*' -name '*.apk' -print -quit)"
  if [[ -z "${apk}" ]]; then
    echo "No release APK found in ${module}" >&2
    return 1
  fi
  echo "Installing ${apk}..."
  adb -s "${addr}" install -r --user 0 "${apk}" || return 1
  # Quit at the first applicationId line so that sed skips the rest of the file
  local -r pkg="$(sed -nE '/applicationId =/{s/.*applicationId = "([^"]+)".*/\1/p;q;}' "${module}/build.gradle.kts")"
  if [[ -n "${pkg}" ]]; then
    echo 'Launching app...'
    # Launch via monkey's LAUNCHER intent rather than `am start -n pkg/activity`:
    # the wear activity lives in a `.wear` namespace, not under the applicationId,
    # so a relative component would resolve to the wrong class
    adb -s "${addr}" shell monkey -p "${pkg}" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  fi
}

# Deploy this Android project's phone app over LAN wireless debugging. Connect to
# the device's LAN IP directly. Set a DHCP reservation to keep that IP stable
function phone {
  local addr
  addr="$(_adb_ensure phone)" || return 1
  _adb_deploy "${addr}" :app:assembleRelease app
}

# Deploy this Android project's Wear OS app over LAN wireless debugging
function wear {
  local addr
  addr="$(_adb_ensure watch)" || return 1
  _adb_deploy "${addr}" :wear:assembleRelease wear
}

# Deploy the watch-face repo's WFF watch face over LAN wireless debugging and
# make it the active watch face
function watchface {
  local addr
  addr="$(_adb_ensure watch)" || return 1
  _adb_deploy "${addr}" :watchface:assembleRelease watchface || return 1
  echo 'Activating watch face...'
  adb -s "${addr}" shell am broadcast -a com.google.android.wearable.app.DEBUG_SURFACE --es operation set-watchface --es watchFaceId com.chaidarun.watchface >/dev/null
}

# Send files/folders (default: clipboard contents) to an rsync destination,
# e.g. `send arbok:~/Downloads/ foo.txt`
function send() (
  set -eu

  # Get destination
  if (( $# == 0 )); then
    echo 'Usage: send <host:path> [path...]' >&2
    return 1
  fi
  local dest="${1}" ip
  shift

  # Expand a bare number host to a LAN IP, e.g. `42:~/` to `192.168.0.42:~/`.
  # Swap a Tailscale machine name for its IP since MagicDNS names don't
  # resolve on machines that run Tailscale with `--accept-dns=false`
  if [[ ${dest} == <->:* ]]; then
    dest="192.168.0.${dest}"
  elif [[ ${dest} == *:* ]] && ip="$(tailscale ip -4 "${dest%%:*}" 2>/dev/null)"; then
    dest="${ip}:${dest#*:}"
  fi

  # Default to the clipboard's copied files, else dump its image or text to a file
  local -a items=("$@")
  if (( $# == 0 )); then
    local -r tmp="${TMPDIR:-/tmp}/clipboard"
    trap 'rm -f "${tmp}"' EXIT
    if [[ ${IS_MAC} == true ]]; then
      items=(${(f)"$(osascript -e 'POSIX path of (the clipboard as «class furl»)' 2>/dev/null || true)"})
      (( ${#items} )) || pngpaste "${tmp}" 2>/dev/null || pbpaste > "${tmp}"
    else
      # Strip each file URI's `file://` prefix and decode its `%XX` escapes
      local uri
      for uri in ${(M)${(f)"$(wl-paste -n -t text/uri-list 2>/dev/null | tr -d '\r')"}:#file://*}; do
        items+=("$(printf '%b' "${${uri#file://}//\%/\\x}")")
      done
      (( ${#items} )) || wl-paste -t image/png > "${tmp}" 2>/dev/null || wl-paste -n > "${tmp}"
    fi
    (( ${#items} )) || items=("${tmp}")
  fi

  # Send items
  echo "Sending ${#items} item(s) to ${dest}..."
  rsync -ah "${items[@]}" "${dest}"
)

# SSH / mosh
function ssh() (
  set -eu

  # Remove group/other access since Syncthing can sync loose perms, and SSH
  # refuses private keys that others can read (https://superuser.com/a/215506).
  # Ignore "Operation not permitted" on files I don't own (e.g. created via
  # `sudo`) so that `set -e` doesn't abort the connection
  if [[ -d "${HOME}/.ssh" ]]; then
    chmod -R go-rwx ~/.ssh/ || true
  fi

  # Translate -p flag, which mosh treats differently from ssh. Keep the original
  # args for plain ssh since a `-p` in a remote command (e.g. `mkdir -p`) isn't
  # a port
  local -r args=("$@")
  local ssh_port=() mosh_args=()
  while (( $# > 0 )); do
    case "${1}" in
      -p)
        ssh_port=(-p "${2}")
        shift 2
        ;;
      *)
        mosh_args+=("${1}")
        shift
        ;;
    esac
  done

  # Use mosh only for a bare host and only if present on both local and remote
  # since the probe would append its check to any remote command and mosh
  # rejects ssh-only flags. ControlMaster reuses the probe's auth session and
  # typed password for the real connection. Key the socket by connection (`%C`)
  # so that a master still persisting for one host can't serve another. Keep
  # the socket out of `~/.ssh` since Syncthing syncs that
  local -r socket="${XDG_RUNTIME_DIR:-/tmp}/mosh-probe-%C"
  if (( ${#mosh_args[@]} == 1 )) && _command_exists mosh && command ssh \
      -o ControlMaster=auto \
      -o ControlPath="${socket}" \
      -o ControlPersist=15 \
      "${ssh_port[@]}" "${mosh_args[@]}" 'command -v mosh-server' > /dev/null 2>&1; then
    mosh --predict=experimental --ssh="ssh ${ssh_port[*]} -o ControlPath=${socket}" "${mosh_args[@]}"
  else
    command ssh -o ControlPath="${socket}" "${args[@]}"
  fi
)

# Detach every other attached tmux client, keeping only the one that called this
function tx {
  if [[ -z "${TMUX}" ]]; then
    echo 'Not inside tmux' >&2
    return 1
  fi
  local -r current="$(tmux display-message -p '#{client_tty}')"
  local tty
  while read -r tty; do
    [[ "${tty}" == "${current}" ]] || tmux detach-client -t "${tty}"
  done < <(tmux list-clients -F '#{client_tty}')
}

################################################################# Configure zsh

# Make Ctrl+Left and Ctrl+Right jump between words (this used to work out of the
# box but broke around January 2018 for some reason). Also handle Alt for
# consistency with macOS GUI apps
# https://unix.stackexchange.com/a/167045
bindkey "^[[1;3C" forward-word    # Alt+Right
bindkey "^[[1;3D" backward-word   # Alt+Left
bindkey "^[[1;5C" forward-word    # Ctrl+Right (fallback)
bindkey "^[[1;5D" backward-word   # Ctrl+Left (fallback)
bindkey "^[^?" backward-kill-word # Alt+Backspace (Ghostty sends ESC+DEL)

# Command history settings
export HISTSIZE=1000000
export SAVEHIST=1000000
export HISTFILE="${HOME}/.zsh_history"

# Show how long a command took if it exceeded this (in seconds)
export REPORTTIME=10

# Options
setopt auto_cd              # Don't need to type cd to cd
setopt correct              # Spelling correction
setopt dvorak               # Use Dvorak for spelling correction
setopt hist_find_no_dups    # Skip duplicates when searching history
setopt hist_reduce_blanks   # Strip unnecessary whitespace from history
setopt share_history        # Sync immediately across concurrent shells
setopt no_beep              # Don't ring the terminal bell on ZLE errors
setopt no_check_jobs        # Since no_hup is enabled, don't ask when exiting
setopt no_hist_beep         # Don't ring the bell on missing history entries
setopt no_hup               # Run all background processes with nohup
setopt no_list_beep         # Don't ring the bell on ambiguous tab completion
setopt prompt_subst         # Enable prompt variable expansion

# Prompt formatting
autoload -U colors && colors

function gitprompt {
  if git rev-parse HEAD > /dev/null 2>&1; then
    local branch="$(git rev-parse --abbrev-ref HEAD)"
    # Show the commit subject instead of `HEAD`, which is what `--abbrev-ref`
    # prints for a detached HEAD
    if [[ "${branch}" == HEAD ]]; then
      local -r message="$(git --no-pager log -1 --pretty=%s)"
      branch="(${message:0:24})"
    fi
    local -r num_stashes="$(git stash list | wc -l | awk '{print $1}')"
    local -r stashmarker="$([[ "${num_stashes}" != '0' ]] && printf '*%.0s' {1..${num_stashes}})"
    local -r cleanliness="$([[ $(git status --porcelain 2> /dev/null | tail -n1) != '' ]] && echo 'red' || echo 'blue')"
    # Double any `%` (e.g. in a "Bump to 50%" subject) since the prompt expands
    # this output's `%` escapes
    echo "%B%{$fg[$cleanliness]%} ${branch//\%/%%}$stashmarker%{$reset_color%}%b"
  fi
}

export PROMPT='%{$fg[green]%}%B%1~%{$reset_color%}%b$(gitprompt) '
export RPROMPT=''

# Command completions. compinit's security audit of completion dirs takes
# ~100ms, so skip it (-C) unless the dump is missing or older than a day
autoload -Uz compinit
# Glob qualifiers don't work inside `[[ ]]` without `extended_glob`, so pass
# the glob as an arg, which is empty if the dump is missing or old
() {
  if [[ -n $1 ]]; then
    compinit -C
  else
    compinit
    # compinit only rewrites the dump when completion files change, so reset
    # its age to skip the audit for another day
    touch ${HOME}/.zcompdump
  fi
} ${HOME}/.zcompdump(N.mh-24)
autoload bashcompinit && bashcompinit

####################################################################### Aliases

export PATH
PATH="${HOME}/.local/bin:${HOME}/bin:${PATH}"

# Homebrew. Run this before the `_command_exists` checks below (e.g. for `rg`
# and `fzf`) since a macOS login shell's PATH lacks `/opt/homebrew/bin` until
# `brew shellenv` adds it. Check the binary since the PATH can't find it yet
if [[ -x /opt/homebrew/bin/brew ]]; then
  _evalcache /opt/homebrew/bin/brew shellenv
fi

# Switch between QWERTY and Dvorak, i.e. the layouts in my Sway config. Pass the
# newest IPC socket since SSH lacks `SWAYSOCK` and tmux can keep a stale one
if _command_exists swaymsg; then
  alias aoeu='swaymsg -s "${XDG_RUNTIME_DIR}"/sway-ipc.*.sock(=om[1]) input type:keyboard xkb_switch_layout 1'
  alias asdf='swaymsg -s "${XDG_RUNTIME_DIR}"/sway-ipc.*.sock(=om[1]) input type:keyboard xkb_switch_layout 0'
fi

# Pipe stdout to clipboard via echo "foo" | xc
if _command_exists wl-copy; then
  alias xc='wl-copy'
  alias xp='wl-paste -n'
  if _command_exists jq; then
    alias xj='wl-paste -n | jq -S . | wl-copy'
  fi
elif _command_exists pbcopy; then
  alias xc='pbcopy'
  alias xp='pbpaste'
  if _command_exists jq; then
    alias xj='pbpaste | jq -S . | pbcopy'
  fi
fi

# Linux equivalent of Mac `open`
if ! _command_exists open; then
  alias open='xdg-open'
fi

# make
alias m='make'

# Homebrew / apt / yay
if _command_exists brew; then
  alias pn='brew install'
  function pu() (
    set -e
    if _command_exists agy; then
      agy update
    fi
    if _command_exists claude; then
      claude update
    fi
    if _command_exists pi; then
      pi update --all
    fi
    brew upgrade
    brew upgrade --cask
    ~/git/dotfiles/install.sh
  )
  alias px='brew uninstall'
else
  if _command_exists apt-get; then
    alias pn='sudo apt update && sudo apt install'
    alias px='sudo apt purge --autoremove'
  else
    alias yay='yay --color=auto'
    function _pacman_remove_orphans() (
      set -e
      # https://www.reddit.com/r/archlinux/comments/kc4zq3/removing_orphans/
      local -r _pacman_orphans="$(yay -Qtdq || true)"
      [[ -z ${_pacman_orphans} ]] || printf %s "${_pacman_orphans}" | yay -Rns -
      # Hide the "removing X from target list" warning message that yay spams
      # for each still-needed package
      # https://wiki.archlinux.org/title/Pacman/Tips_and_tricks#Detecting_more_unneeded_packages
      yay -Qqd | yay -Rsu - 2> >(grep -v ' from target list$' >&2)
    )
    alias pn='yay -S --needed'
    function px() (
      set -e
      yay -Rncs "${@}"
      _pacman_remove_orphans
    )
  fi
  function pu() (
    set -e
    # Upgrade packages and clear unneeded ones from disk
    if _command_exists apt-get; then
      sudo apt update
      sudo apt full-upgrade -y
      sudo apt autoremove --purge -y
      sudo apt clean
      if _command_exists agy; then
        agy update
      fi
      if _command_exists claude; then
        claude update
      fi
    else
      _pacman_remove_orphans
      # https://unix.stackexchange.com/a/574496
      yay -Sy --noconfirm archlinux-keyring
      # Skip AUR packages changed in the last 3 days so that the AUR has time to
      # pull a malicious PKGBUILD before yay builds it here unreviewed. Declare
      # separately and use `pipefail` so that a failed lookup (including an error
      # that the RPC returns with HTTP 200) trips `set -e` instead of skipping
      # nothing
      # https://wiki.archlinux.org/title/Aurweb_RPC_interface
      local _aur_recent
      _aur_recent="$(setopt pipefail; yay -Qmq | jq -Rrn '[inputs | "arg[]=" + @uri] | join("&")' | curl -fsS --data @- https://aur.archlinux.org/rpc/v5/info | jq -r --argjson t "$(($(date +%s) - 3 * 86400))" 'if .type == "error" then error(.error) end | [.results[] | select(.LastModified > $t) | .Name] | join(",")')"
      # Use `=` since zsh passes `--ignore "${x}"` in `${x:+...}` as one word
      yay --noconfirm -Syu ${_aur_recent:+--ignore=${_aur_recent}}
      paccache -rk1
      paccache -ruk0
      yay -Sac --noconfirm
    fi

    # Update Pi and its packages since neither pacman nor apt packages Pi and
    # `pi()` below turns off its startup update notice
    if _command_exists pi; then
      pi update --all
    fi

    # Update RTK where `install.sh` used its installer since apt doesn't package
    # it (x86_64 Arch gets the AUR's `rtk-bin` instead, which yay updates above).
    # The installer overwrites `~/.local/bin/rtk` in place. Use `pipefail` so
    # that `sh` exiting 0 on empty input doesn't hide a failed download
    if [[ -x ~/.local/bin/rtk ]]; then
      (set -o pipefail && curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh)
    fi

    # Reapply dotfiles since merged files (e.g. `~/.config/mimeapps.list`) and
    # new packages or symlinks don't take effect until `install.sh` reruns
    ~/git/dotfiles/install.sh
  )
fi

# Coding agents
if _command_exists pi; then
  # Pi has no setting to hide only its "Package updates are available" startup
  # notice (`checkForPackageUpdates()` in `interactive-mode.js` bails out only on
  # `PI_OFFLINE`). Disable startup network checks since `pu` updates Pi and its
  # packages. Package commands must stay
  # online: `PI_OFFLINE=1 pi update` prints "Updated packages" but does nothing
  function pi() (
    if [[ ${1} == (install|update) ]]; then
      command pi "${@}"
    else
      PI_OFFLINE=1 command pi "${@}"
    fi
  )
fi
alias a='agy --dangerously-skip-permissions'
alias c='claude --dangerously-skip-permissions'
alias o='opencode'

# fastmod
alias fm='fastmod --accept-all --hidden'

# Ripgrep
if _command_exists rg; then
  alias g='rg --crlf --engine=auto --hidden --line-number --max-columns=250 --multiline --no-heading --sort-files'
fi

# Append always-used options to common commands
if [[ ${IS_MAC} = true ]]; then
  alias df='df -h'
else
  alias df='df -hT'
fi

# Git
alias g2='git bisect'
alias g2b='git bisect bad'
alias g2g='git bisect good'
alias g2r='git bisect reset'
alias g2s='git bisect start'
alias ga='git add --all'
alias gb='git branch'
alias gbd='git branch | grep -vE "^[*+]| master$" | xargs git branch -D'
alias gca='git commit --amend'
alias gcane='git commit --amend --no-edit'
alias gd='git diff'
alias gds='git diff --stat'
alias gdw='git diff -w'
alias gf='git fetch'
alias gg='git log'
alias gy='git cherry-pick'
alias gk='git checkout'
alias gkm='git checkout master'
alias gl='git pull'
alias gm='git merge'
alias gmm='git merge master'
alias gp='git push'
alias gr='git rebase'
alias gra='git rebase --abort'
alias grc='git rebase --continue'
alias gri='git rebase --interactive'
alias grm='git rebase master'
alias gsa='git stash apply'
alias gsd='git stash drop'
alias gsl='git stash list'
alias gsp='git stash pop'
alias gss='git stash save --include-untracked'
alias gt='git status --untracked-files=all'
alias gv='git revert'
alias gw='git show'
alias gws='git show --stat'
alias gww='git show -w'
alias gx='git reset'
alias gxh='git reset --hard'

# micro
if [[ -n "${CODESPACES}" ]]; then
  alias e='code'
elif [[ -n "${SSH_CONNECTION}" ]]; then
  if _command_exists micro; then
    alias e='micro'
  elif _command_exists nano; then
    alias e='nano'
  fi
elif _command_exists micro; then
  alias e='micro'
elif _command_exists code; then
  alias e='code'
fi

# systemctl
if _command_exists systemctl; then
  alias sc='sudo systemctl'
  alias scs='sudo systemctl start'
  alias scx='sudo systemctl stop'
  alias scr='sudo systemctl restart'
  alias sce='sudo systemctl enable'
  alias scd='sudo systemctl disable'
  alias sct='sudo systemctl status'
fi

# tee
alias tt='tee "$(tty)"'

# tmux
alias ta='tmux new -A'

# ts
alias ts="ts -i %.s | awk '{sub(/^[0-9]+\.[0-9]+/, sprintf(\"%4d\", \$1 * 1000)); print}'"

# Zsh
alias z='. ~/.zshrc'

############################################ Environment variables and sourcing

if [[ ${IS_MAC} = true ]]; then
  export EDITOR=/opt/homebrew/bin/micro
else
  export EDITOR=/usr/bin/micro
fi

# Android Studio
# Appended, never prepended: platform-tools ships its own sqlite3, built without FTS5, and prepending it
# shadowed /usr/bin/sqlite3 for everything that reads a full-text index.
if [[ -d "${HOME}/Android/Sdk" ]]; then
  export ANDROID_HOME="${HOME}/Android/Sdk"
  PATH="${PATH}:${ANDROID_HOME}/platform-tools"
fi

# Antigravity CLI. Hide the logo art in the startup banner but keep its version
# and account lines. `settings.json` has no key for this
export AGY_CLI_HIDE_LOGO=1

# direnv
if _command_exists direnv; then
  _evalcache direnv hook zsh
fi

# Docker
export DOCKER_BUILDKIT=1

# fzf
if _command_exists fzf; then
  _evalcache fzf --zsh
  if _command_exists rg; then
    # Exclude .git explicitly since `~/.rgignore` doesn't apply outside ~ (e.g.
    # in Codespaces' `/workspaces`)
    # https://github.com/junegunn/fzf.vim/issues/121#issuecomment-546360911
    export FZF_DEFAULT_COMMAND='rg --files --hidden --glob=!.git'
    export FZF_CTRL_T_COMMAND="${FZF_DEFAULT_COMMAND}"
  fi

  # Make `gk **<TAB>` show a menu of most recent branches
  function _fzf_complete_gk {
    _fzf_complete --preview='git log --oneline -50 {}' -- "$@" < <(
      git reflog --format='%gs' |
      sed -n 's/checkout: moving from .* to \(.*\)/\1/p' |
      awk '!seen[$0]++' |
      head -50
    )
  }

  _source_if_exists /usr/share/zsh/plugins/fzf-tab/fzf-tab.plugin.zsh
fi

# Git
if [[ ${GITHUB_USER:-} == artnc ]] || [[ "${USER}" == art ]]; then
  export GIT_CONFIG_COUNT=2
  export GIT_CONFIG_KEY_0="user.name"
  export GIT_CONFIG_VALUE_0="Art Chaidarun"
  export GIT_CONFIG_KEY_1="user.email"
  # Reverse the string in pure zsh (split to chars, reverse order, join)
  export GIT_CONFIG_VALUE_1="${(j::)${(Oas::):-moc.nuradiahc@tra}}"
fi

# Java
if [[ -d '/opt/homebrew/opt/openjdk@17' ]]; then
  PATH="/opt/homebrew/opt/openjdk@17/bin:${PATH}"
  export CPPFLAGS='-I/opt/homebrew/opt/openjdk@17/include'
fi

# less
export LESS=-FRXQ

# mise
if _command_exists mise; then
  _evalcache mise activate zsh
fi

# .NET
export DOTNET_CLI_TELEMETRY_OPTOUT=1

# pre-commit. prek warns "the following selectors did not match any hooks", so
# before each prompt we set SKIP to include only hooks the current repo uses
_update_precommit_skip() {
  local -a hooks=(no-commit-to-branch validate-email-domain) words
  words=(${=$(<"$(git rev-parse --show-toplevel 2>/dev/null)/.pre-commit-config.yaml")//[^[:alnum:]_-]/ }) 2>/dev/null
  export SKIP=${(j:,:)hooks:*words}
}
autoload -Uz add-zsh-hook
add-zsh-hook precmd _update_precommit_skip

# Rclone
# https://rclone.org/docs/#environment-variables
if _command_exists rclone; then
  # https://rclone.org/b2/#fast-list
  export RCLONE_FAST_LIST=true
  # https://rclone.org/docs/#p-progress
  export RCLONE_PROGRESS=true
  # https://rclone.org/docs/#track-renames
  export RCLONE_TRACK_RENAMES=true
  # https://rclone.org/b2/#transfers
  export RCLONE_TRANSFERS=32
fi

# Ruby. Computing Gem.user_dir takes ~60ms, so cache it
if _command_exists ruby; then
  _evalcache ruby -r rubygems -e 'puts "PATH=\"#{Gem.user_dir}/bin:${PATH}\""'
fi

# Unity CLI
_source_if_exists "${HOME}/.unity/env"
# Unity crudely greps .zshrc for its own snippet and will silently add it if absent :|
: '
# Unity CLI
. "/Users/art/.unity/env"
'

# VSCode
if [[ ${IS_MAC} = true ]]; then
  PATH="/Applications/Visual Studio Code.app/Contents/Resources/app/bin:${PATH}"
fi

# Let GUI and clipboard commands from SSH, mosh, and tmux reach my Sway session
# and its XWayland. Check the sockets first since wlroots would otherwise run a
# `sway` typed on a TTY nested inside these (nonexistent) displays. Sway skips
# `wayland-0`, so its first socket is `wayland-1`
# https://stackoverflow.com/a/79028896
if [[ -S /tmp/.X11-unix/X0 ]]; then
  export DISPLAY=:0
fi
if [[ -S "${XDG_RUNTIME_DIR:-}/wayland-1" ]]; then
  export WAYLAND_DISPLAY=wayland-1
fi

# zsh-autosuggestions
_source_if_exists /usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh

# zsh-syntax-highlighting (should appear at end of .zshrc)
# https://github.com/zsh-users/zsh-syntax-highlighting
if [[ ${IS_MAC} = true ]]; then
  _source_if_exists /opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
else
  # Arch and Ubuntu install it to different paths
  _source_if_exists /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ||
    _source_if_exists /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
fi

# Duolingo (must be declared last)
_source_if_exists "${HOME}/Documents/Work/Duolingo/duolingo.sh"
_source_if_exists "${HOME}/.duolingo/init.sh"

###############################################################################

printf '\e[2m.zshrc took %.2fs\e[0m\n' $((EPOCHREALTIME - start))
