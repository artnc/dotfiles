#!/usr/bin/env bash
# https://docs.github.com/en/codespaces/customizing-your-codespace/personalizing-codespaces-for-your-account#dotfiles

set -eu

# Resolve repo-relative paths (e.g. `etc/common`) against this repo instead of
# the caller's cwd
cd "$(dirname "${BASH_SOURCE[0]}")"
source ./lib.sh

# Create missing symlinks within home directory
ensure_symlink() {
  local -r src="${1}"
  local -r dst="${2}"
  local -r dst_dir="$(dirname "${dst}")"
  if [[ ! -d ${dst_dir} && -z ${DRY_RUN:-} ]]; then
    mkdir -p "${dst_dir}"
  fi
  if [[ -n ${CODESPACES:-} ]]; then
    run "Creating ${dst}" ln -fns "${PWD}/${src}" "${dst}"
  # Check `-L` before `-e` since `-e` is false for a dangling symlink, which
  # would make `ln` fail
  elif [[ -L ${dst} ]]; then
    if [[ "$(readlink "${dst}")" == "${PWD}/${src}" ]]; then
      logI "Found existing ${dst}"
    else
      logE "Found ${dst} symlinked to $(readlink "${dst}") instead of ${PWD}/${src}"
    fi
  elif [[ -e ${dst} ]]; then
    logE "Found unsymlinked ${dst}"
  else
    run "Creating ${dst}" ln -s "${PWD}/${src}" "${dst}"
  fi
}
ensure_symlink_if_artnc() {
  local -r dst="${2}"
  if [[ ${GITHUB_USER:-} == artnc ]] || [[ "$(whoami)" == art ]]; then
    ensure_symlink "$@"
  else
    # This repo contains some very personal but not particularly sensitive
    # dotfiles (e.g. ~/.gitignore) that are kept here for illustrative purposes
    # but shouldn't be used by people other than artnc
    logI "Skipping ${dst} since you're not artnc..."
  fi
}

os_name="$(uname)"

# Audit files that we can't easily symlink
audit_nonsymlinks() {
  local -r src="${1}"
  local -r dst="${2}"
  if [[ -f ${dst} ]]; then
    local -r differences="$(diff "${src}" "${dst}" || true)"
    if [[ -n ${differences} ]]; then
      logE "Found mismatched ${dst}. Please resolve conflicts by hand"
      echo "${differences}"
    else
      logI "Found matching ${dst}"
    fi
  else
    logE "Didn't find ${dst}. Please copy from this repo"
  fi
}

# Merge tracked keys into a JSON file that we can't symlink because its owner
# rewrites it via temp file + rename(), which replaces a symlink with a regular
# file on the first write. Values in src win, and untracked keys in dst are kept.
# Arrays get the union of both so that dst keeps entries that its owner added
# (e.g. permissions I approve in Antigravity). Thus deleting an entry from src
# doesn't delete it from dst
merge_json() {
  local -r src="${1}"
  local -r dst="${2}"
  # Merge recursively like jq's `*` operator, but union arrays instead of
  # replacing them
  local -r merge='def m($a; $b): if [$a, $b | type] == ["object", "object"] then reduce ($b | keys_unsorted[]) as $k ($a; .[$k] = m($a[$k]; $b[$k])) elif [$a, $b | type] == ["array", "array"] then $a + ($b - $a) else $b end; m(.[0]; .[1])'
  if [[ ! -f ${dst} ]]; then
    logE "Didn't find ${dst}. Please run its app once and rerun this script"
    return
  fi
  # Arch installs jq only after this runs, so a fresh machine may lack it
  if ! command -v jq > /dev/null; then
    logE "Skipping ${dst} since jq isn't installed"
    return
  fi
  if jq -es "${merge} == .[0]" "${dst}" "${src}" > /dev/null; then
    logI "Found matching ${dst}"
    return
  fi
  run "Updating ${dst}" eval 'jq -s "${merge}" "${dst}" "${src}" > "${dst}.tmp" && mv "${dst}.tmp" "${dst}"'
}

# Write the recursive merge of tracked JSON files to dst (e.g. combining shared
# and work-only Pi configs). Replaces a symlink at dst atomically via rename()
write_merged_json() {
  local -r dst="${1}"
  shift
  if ! command -v jq > /dev/null; then
    logE "Skipping ${dst} since jq isn't installed"
    return
  fi
  local -r expected="$(jq -sS 'reduce .[] as $item ({}; . * $item)' "$@")"
  if [[ -f ${dst} && ! -L ${dst} ]] && [[ "$(< "${dst}")" == "${expected}" ]]; then
    logI "Found matching ${dst}"
    return
  fi
  run "Writing ${dst}" eval 'mkdir -p "$(dirname "${dst}")" && printf "%s\n" "${expected}" > "${dst}.tmp" && mv "${dst}.tmp" "${dst}"'
}

# Merge tracked keys into an INI file that we can't symlink because its owner
# writes secrets into it (e.g. KeePassXC's KeeShare private key) or rewrites it
# via temp file + rename() (e.g. `xdg-mime` and Thunar's "Open With"). Values in
# src win, and untracked keys in dst are kept
merge_ini() {
  local -r src="${1}"
  local -r dst="${2}"
  if [[ ! -f ${dst} ]]; then
    logE "Didn't find ${dst}. Please run its app once and rerun this script"
    return
  fi
  # Arch's package list doesn't include Python, so a fresh machine may lack it
  if ! command -v python3 > /dev/null; then
    logE "Skipping ${dst} since python3 isn't installed"
    return
  fi
  # Print the merged INI only if a tracked key differs. Declare separately so
  # that a Python error trips `set -e`
  local merged
  # Bash 3.2 misparses apostrophes in this heredoc if the substitution is quoted
  merged=$(
    python3 - "${src}" "${dst}" << 'EOF'
import configparser
import sys


def parse(path):
    # Keep `%` literal and keys case-sensitive like Qt's QSettings does
    p = configparser.ConfigParser(delimiters=("=",), interpolation=None)
    p.optionxform = str
    p.read(path)
    return p


src, dst = parse(sys.argv[1]), parse(sys.argv[2])
if any(dst.get(s, k, fallback=None) != v for s in src.sections() for k, v in src.items(s)):
    dst.read_dict(src)
    dst.write(sys.stdout, space_around_delimiters=False)
EOF
  )
  if [[ -z ${merged} ]]; then
    logI "Found matching ${dst}"
    return
  fi
  run "Updating ${dst}" eval 'printf "%s\n" "${merged}" > "${dst}"'
}

# Process all dotfiles
if [[ ${os_name} == Darwin ]]; then
  ensure_symlink aerospace ~/.config/aerospace
  ensure_symlink ghostty/config-macos ~/.config/ghostty/config
  audit_nonsymlinks granted/config ~/.granted/config
  ensure_symlink hammerspoon ~/.hammerspoon
  merge_ini keepassxc/keepassxc.ini ~/Library/Application\ Support/keepassxc/keepassxc.ini
  ensure_symlink unity/Dvorak.shortcut ~/Library/Preferences/Unity/Editor-5.x/shortcuts/default/Dvorak.shortcut
  run 'Applying macOS settings' macos/settings.sh
else
  ensure_symlink dunst ~/.config/dunst
  ensure_symlink fontconfig ~/.config/fontconfig
  ensure_symlink fuzzel ~/.config/fuzzel
  ensure_symlink ghostty/config-linux ~/.config/ghostty/config
  ensure_symlink gtk-3.0 ~/.config/gtk-3.0
  ensure_symlink iftop/.iftoprc ~/.iftoprc
  merge_ini keepassxc/keepassxc.ini ~/.config/keepassxc/keepassxc.ini
  ensure_symlink sway ~/.config/sway
  ensure_symlink swaylock ~/.config/swaylock
  ensure_symlink systemd/git-fetch.service ~/.config/systemd/user/git-fetch.service
  ensure_symlink systemd/git-fetch.timer ~/.config/systemd/user/git-fetch.timer
  ensure_symlink waybar ~/.config/waybar
  ensure_symlink xdg-autostart ~/.config/autostart
  merge_ini xdg-mime/mimeapps.list ~/.config/mimeapps.list
  ensure_symlink yay/config.json ~/.config/yay/config.json
  ensure_symlink zsh/.zprofile ~/.zprofile
fi
# Point `~/git/dotfiles` at this repo since Codespaces clones it elsewhere but
# hooks and scripts (e.g. in `claude/settings.json` and `tmux/.tmux.conf`)
# hardcode that path
if [[ -n ${CODESPACES:-} ]]; then
  ensure_symlink . ~/git/dotfiles
fi
ensure_symlink antigravity/hooks.json ~/.gemini/config/hooks.json
ensure_symlink antigravity/keybindings.json ~/.gemini/antigravity-cli/keybindings.json
ensure_symlink antigravity/mcp_config.json ~/.gemini/config/mcp_config.json
merge_json antigravity/settings.json ~/.gemini/antigravity-cli/settings.json
ensure_symlink claude/CLAUDE.md ~/.claude/CLAUDE.md
ensure_symlink claude/CLAUDE.md ~/.gemini/AGENTS.md
ensure_symlink claude/keybindings.json ~/.claude/keybindings.json
ensure_symlink claude/settings.json ~/.claude/settings.json
ensure_symlink claude/skills ~/.claude/skills
ensure_symlink claude/skills ~/.gemini/config/skills
ensure_symlink ghostty/config-base ~/.config/ghostty/config-base
ensure_symlink git/.git-template ~/.git-template
ensure_symlink_if_artnc git/.gitconfig ~/.gitconfig
ensure_symlink git/.gitignore ~/.gitignore
ensure_symlink micro/bindings.json ~/.config/micro/bindings.json
ensure_symlink micro/colorschemes ~/.config/micro/colorschemes
ensure_symlink micro/plug ~/.config/micro/plug
ensure_symlink micro/settings.json ~/.config/micro/settings.json
ensure_symlink mise/global.toml ~/.config/mise/config.toml
ensure_symlink mpv/mpv.conf ~/.config/mpv/mpv.conf
ensure_symlink opencode/opencode.json ~/.config/opencode/opencode.json
if [[ "$(uname -n)" == 'art-macbook-pro' ]]; then
  ensure_symlink opencode/opencode-work.jsonc ~/.config/opencode/opencode.jsonc
else
  ensure_symlink opencode/opencode-personal.jsonc ~/.config/opencode/opencode.jsonc
fi
ensure_symlink opencode/plugins ~/.config/opencode/plugins
merge_json opencode/cli.json ~/.config/opencode/cli.json
ensure_symlink pi/extensions ~/.pi/agent/extensions
ensure_symlink pi/keybindings.json ~/.pi/agent/keybindings.json
if [[ "$(uname -n)" == 'art-macbook-pro' ]]; then
  write_merged_json ~/.pi/agent/mcp.json pi/mcp.json pi/mcp-work.json
  if [[ -f pi/models.json ]]; then
    ensure_symlink pi/models.json ~/.pi/agent/models.json
  else
    logE "Didn't find pi/models.json! Please copy it from another machine"
  fi
  write_merged_json ~/.pi/agent/settings.json pi/settings.json pi/settings-work.json
else
  ensure_symlink pi/mcp.json ~/.pi/agent/mcp.json
  ensure_symlink pi/settings.json ~/.pi/agent/settings.json
fi
ensure_symlink pi/session-summary.json ~/.pi/agent/session-summary.json
ensure_symlink pi/web-search.json ~/.pi/web-search.json
ensure_symlink ripgrep/.rgignore ~/.rgignore
ensure_symlink tmux/.tmux.conf ~/.tmux.conf
ensure_symlink uv/uv.toml ~/.config/uv/uv.toml
ensure_symlink yazi ~/.config/yazi
ensure_symlink zsh/.zshenv ~/.zshenv
ensure_symlink zsh/.zshrc ~/.zshrc

# Install Arch packages and enable their services. Run this after symlinking
# dotfiles so that yay uses my config. Commented-out packages are ones that
# I've used before but don't currently need
if command -v pacman > /dev/null && [[ -z ${CODESPACES:-} ]]; then
  # Install yay, which installs both official and AUR packages. Every Arch
  # machine needs it since this script and `.zshrc` use it instead of pacman
  # https://github.com/Jguer/yay#binary
  if command -v yay > /dev/null; then
    logI 'Found existing yay'
  else
    logI 'Installing yay...'
    if [[ -z ${DRY_RUN:-} ]]; then
      yay_dir="$(mktemp -d)"
      { sudo pacman -Syu --needed git base-devel && git clone https://aur.archlinux.org/yay-bin.git "${yay_dir}" && (cd "${yay_dir}" && makepkg -si); } || {
        logE 'Failed to install yay'
        exit 1
      }
      rm -rf "${yay_dir}"
    fi
  fi

  # List packages for all machines
  pkgs=(
    base-devel
    cronie
    curl
    # direnv
    fzf
    fzf-tab
    git
    go-yq
    htop
    # iftop
    jq
    man-db
    micro
    mosh
    ncdu
    openssh
    pacman-contrib
    prek
    rclone
    ripgrep
    rsync
    syncthing
    tailscale
    tmux
    unzip
    wget
    yazi
    zip
    zsh
    zsh-autosuggestions
    zsh-syntax-highlighting
  )
  # Arch Linux ARM lacks these. Its mirrorlist uses a GeoIP redirector instead
  # of reflector, and antigravity-cli, claude-code, and rtk-bin have no `armv7h`
  # build. Get RTK from the AUR instead of its installer so that `pu` holds back
  # its updates for 3 days like other AUR packages
  if [[ "$(uname -m)" == x86_64 ]]; then
    pkgs+=(antigravity-cli claude-code reflector rtk-bin)
  fi
  # Set up Hermes only on the machine that runs its gateway. Detect it by
  # hermes-agent itself, and set `HERMES=1` to set up a new machine. Get Hermes
  # from the AUR instead of its installer for the same reason as RTK. Its
  # gateway reaches Signal through signal-cli
  if [[ -n ${HERMES:-} ]] || pacman -Qq hermes-agent &> /dev/null; then
    pkgs+=(hermes-agent signal-cli)
    ensure_symlink systemd/signal-cli.service ~/.config/systemd/user/signal-cli.service
  fi
  # pi isn't packaged: `npm install -g @earendil-works/pi-coding-agent`

  # List packages for graphical machines. Detect them by `sway` (or by
  # `xorg-server` on machines that I haven't moved to Sway yet) rather than
  # `WAYLAND_DISPLAY`, which is unset whenever Sway isn't running. Set
  # `GRAPHICAL=1` to install these on a new machine
  if [[ -n ${GRAPHICAL:-} ]] || pacman -Qq sway &> /dev/null || pacman -Qq xorg-server &> /dev/null; then
    pkgs+=(
      adwaita-fonts # Provides Adwaita Sans, which dunst and fontconfig use
      alsa-utils
      brightnessctl
      chromium # Playwright MCP's browser. See `PLAYWRIGHT_MCP_EXECUTABLE_PATH` in `zsh/.zshenv`
      cliphist
      dex
      docker
      docker-buildx
      docker-compose
      dunst
      ffmpeg
      firefox
      fuzzel
      ghostty
      gimp
      gst-plugins-base # Decodes Ghostty's Ogg Vorbis `bell-audio-path`
      gst-plugins-good # Provides `autoaudiosink`, which plays Ghostty's `bell-audio-path`
      gvfs
      imagemagick
      keepassxc
      libnotify # Provides `notify-send` for Waybar's low-battery warnings
      mpv
      network-manager-applet
      noto-fonts
      noto-fonts-cjk
      noto-fonts-emoji
      npm # Provides the `npx` that Playwright MCP runs
      pacgraph
      pipewire
      pipewire-alsa
      pipewire-pulse
      qt6-wayland # Lets Qt apps (e.g. KeePassXC) run natively instead of via XWayland
      ristretto
      signal-desktop
      sway
      sway-contrib # Provides grimshot
      swaybg
      swayidle
      swaylock
      thunar
      thunar-archive-plugin
      ttf-dejavu
      ttf-liberation
      ttf-ms-fonts # Real Verdana, Georgia, etc. instead of Noto fallbacks
      ttf-roboto
      upower # Hibernates or powers off at 2% battery. See `CriticalPowerAction` in `/etc/UPower/UPower.conf`
      vocalinux
      waybar
      wireplumber
      wl-clipboard
      wtype
      xarchiver
      xdg-desktop-portal-wlr # Lets apps (e.g. Firefox) share and screenshot the screen
      xfce-polkit            # Shows password prompts when GUI apps need root (e.g. nm-applet)
      xorg-xwayland
      xpra
    )
  fi

  # Find and install missing packages
  # https://wiki.archlinux.org/title/System_maintenance#Partial_upgrades_are_unsupported
  mapfile -t missing_pkgs < <(pacman -T "${pkgs[@]}")
  # `pacman -T` exits 127 if some are missing but 1 if it can't check at all
  wait "${!}" || [[ ${?} == 127 ]] || {
    logE 'Failed to check for missing Arch packages'
    exit 1
  }
  logI "Found $((${#pkgs[@]} - ${#missing_pkgs[@]})) existing Arch packages"
  if [[ ${#missing_pkgs[@]} -gt 0 ]]; then
    run "Installing ${missing_pkgs[*]}" yay -Syu --needed "${missing_pkgs[@]}"
  fi

  # Enable services of installed packages
  while read -r scope svc; do
    if systemctl "${scope}" is-enabled "${svc}" &> /dev/null; then
      logI "Found enabled ${svc}"
    elif ! systemctl "${scope}" cat "${svc}" &> /dev/null; then
      logI "Skipping ${svc} since it isn't installed"
    else
      # System units need root, but `sudo` would make user units target root's
      # service manager instead of mine
      run "Enabling ${svc}" $([[ ${scope} == --system ]] && echo sudo) systemctl "${scope}" enable --now "${svc}"
    fi
  done << 'EOF'
--system cronie.service
--system docker.service
--system sshd.service
--system tailscaled.service
--system upower.service
--user git-fetch.timer
--user signal-cli.service
--user ssh-agent.socket
--user syncthing.service
EOF

  # Let me run docker without sudo. Query the group DB rather than this
  # session's groups, which lag `usermod` until I log in again
  if ! getent group docker > /dev/null; then
    logI "Skipping docker group since docker isn't installed"
  elif [[ " $(id -nG "$(whoami)") " == *' docker '* ]]; then
    logI 'Found existing docker group membership'
  else
    run "Adding $(whoami) to docker group" sudo usermod -aG docker "$(whoami)"
  fi

  # Let me control tailscaled without root, which `tailscale systray` needs
  if ! command -v tailscale > /dev/null; then
    logI "Skipping Tailscale operator since Tailscale isn't installed"
  elif [[ "$(tailscale debug prefs | jq -r .OperatorUser)" == "$(whoami)" ]]; then
    logI 'Found existing Tailscale operator'
  else
    run "Setting $(whoami) as Tailscale operator" sudo tailscale set --operator="$(whoami)"
  fi

  # Restart tailscaled after an update since Arch's package doesn't restart it
  # (unlike openssh's pacman hook). Otherwise the CLI warns 'client version
  # "1.106.4" != tailscaled server version "1.104.7"' until reboot
  if tailscale version --daemon --json 2> /dev/null | jq -e '.daemonLong and .long != .daemonLong' > /dev/null; then
    run 'Restarting outdated tailscaled' sudo systemctl restart tailscaled
  fi

  # Set GNOME interface settings, which GTK apps read. Use the same fonts as
  # `fontconfig/fonts.conf`. Make libadwaita apps (e.g. Ghostty) dark since
  # libadwaita doesn't support `GTK_THEME`, and setting it strips the background
  # from Ghostty's toasts
  while read -r key value; do
    # Check the schema instead of just `gsettings` since headless machines can
    # have glib2 without `gsettings-desktop-schemas`, which makes every `get`
    # and `set` fail with "No such schema “org.gnome.desktop.interface”"
    if ! gsettings list-keys org.gnome.desktop.interface &> /dev/null; then
      logI "Skipping ${key} since gsettings or its GNOME schemas aren't installed"
    elif [[ $(gsettings get org.gnome.desktop.interface "${key}") == "'${value}'" ]]; then
      logI "Found existing ${key}"
    else
      run "Setting ${key}" gsettings set org.gnome.desktop.interface "${key}" "${value}"
    fi
  done << 'EOF'
color-scheme prefer-dark
font-name Adwaita Sans 11
monospace-font-name DejaVu Sans Mono 11
EOF

  # Set Thunar's xfconf properties, which can't be symlinked since xfconfd saves
  # each channel via temp file + rename()
  while read -r channel prop type value; do
    if ! command -v xfconf-query > /dev/null; then
      logI "Skipping ${channel}${prop} since xfconf isn't installed"
    elif [[ "$(xfconf-query -c "${channel}" -p "${prop}" 2> /dev/null)" == "${value}" ]]; then
      logI "Found existing ${channel}${prop}"
    else
      run "Setting ${channel}${prop}" xfconf-query -c "${channel}" -p "${prop}" -n -t "${type}" -s "${value}"
    fi
  done << 'EOF'
thunar /default-view string ThunarDetailsView
thunar /last-menubar-visible bool true
thunar /last-restore-tabs bool true
thunar /misc-date-style string THUNAR_DATE_STYLE_YYYYMMDD
thunar /misc-full-path-in-tab-title bool true
thunar /misc-middle-click-in-tab bool true
thunar /misc-open-new-window-as-tab bool true
thunar /misc-single-click bool false
thunar /misc-symbolic-icons-in-sidepane bool false
thunar /shortcuts-icon-emblems bool true
thunar /shortcuts-icon-size string THUNAR_ICON_SIZE_24
EOF

  # Point /etc/resolv.conf at resolved's stub so that NetworkManager and Tailscale
  # both configure DNS through resolved instead of overwriting the file
  if [[ "$(readlink /etc/resolv.conf)" == /run/systemd/resolve/stub-resolv.conf ]]; then
    logI 'Found resolv.conf symlink'
  else
    run 'Linking /etc/resolv.conf to resolved stub' sudo ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  fi

  # Install my /etc files from etc/common, then from this machine's overlay (e.g.
  # etc/x13). Drop-ins are named 90-dotfiles.* in etc/common and 91-dotfiles.*
  # in overlays so that overlays win (except in sshd, which keeps the first
  # value it reads) and stale ones are findable
  etc_changed=()
  etc_wanted=' '
  while read -r src; do
    dst="/etc/${src#etc/*/}"
    etc_wanted+="${dst} "
    if cmp -s "${src}" "${dst}"; then
      logI "Found matching ${dst}"
    else
      etc_changed+=("${dst}")
      run "Installing ${dst}" sudo install -Dm644 "${src}" "${dst}"
    fi
    # The repo version is authoritative for whole files (e.g. reflector.conf),
    # so upstream changes to them are noise
    if [[ -f ${dst}.pacnew ]]; then
      run "Deleting ${dst}.pacnew" sudo rm "${dst}.pacnew"
    fi
  done < <(find etc/common "etc/$(uname -n)" -type f 2> /dev/null)

  # Delete drop-ins that I've since removed from this repo
  while read -r dst; do
    if [[ ${etc_wanted} == *" ${dst} "* ]]; then
      continue
    fi
    etc_changed+=("${dst}")
    run "Deleting ${dst}" sudo rm "${dst}"
  done < <(find /etc -name '9[01]-dotfiles.*' 2> /dev/null)

  # Apply changed /etc files. Dedupe the commands since several files can share
  # one. logind reloads on SIGHUP without dropping sessions since systemd 254,
  # and sshd does too. udevd rereads changed rules by itself before it handles
  # new events, so a trigger is enough
  declare -A etc_cmds=()
  for dst in "${etc_changed[@]}"; do
    case ${dst} in
      /etc/NetworkManager/*) etc_cmds['sudo nmcli general reload']=1 ;;
      /etc/mkinitcpio.conf.d/*) etc_cmds['sudo mkinitcpio -P']=1 ;;
      /etc/ssh/sshd_config.d/*) etc_cmds['sudo systemctl reload sshd']=1 ;;
      /etc/systemd/journald.conf.d/*) etc_cmds['sudo systemctl restart systemd-journald']=1 ;;
      /etc/systemd/logind.conf.d/*) etc_cmds['sudo systemctl reload systemd-logind']=1 ;;
      /etc/udev/rules.d/*) etc_cmds['sudo udevadm trigger --subsystem-match=serio']=1 ;;
    esac
  done
  for cmd in "${!etc_cmds[@]}"; do
    run "Running ${cmd}" ${cmd}
  done

  # Report stock files that my drop-ins replaced but that are still modified,
  # e.g. full copies from before I switched to drop-ins
  for path in /etc/makepkg.conf /etc/mkinitcpio.conf /etc/pacman.conf /etc/security/faillock.conf /etc/systemd/journald.conf; do
    if pkg="$(pacman -Qqo "${path}" 2> /dev/null)" && pacman -Qii "${pkg}" | grep -qF "${path} [modified]"; then
      logE "Found modified ${path}. Please restore it from the ${pkg} package"
    fi
  done

  # https://wiki.archlinux.org/title/Pacman/Pacnew_and_Pacsave
  while read -r path; do
    logE "Found ${path}. Please merge it into ${path%.*} and delete it"
  done < <(find /etc \( -name '*.pacnew' -o -name '*.pacsave' \) 2> /dev/null)
fi

# Install npm packages only once they're 3 days old so that the registry has
# time to pull a hijacked release before I fetch it. Set it via `npm config`
# instead of symlinking `~/.npmrc` since `npm login` writes auth tokens there
if ! command -v npm > /dev/null; then
  logI "Skipping npm min-release-age since npm isn't installed"
elif [[ "$(npm config get min-release-age)" == 3 ]]; then
  logI 'Found existing npm min-release-age'
else
  run 'Setting npm min-release-age' npm config set min-release-age=3
fi

# Delete the RTK that its installer put in `~/.local/bin` before Arch got
# `rtk-bin` since it shadows `/usr/bin/rtk` and `pu` would keep updating it
if [[ -f ~/.local/bin/rtk ]] && pacman -Q rtk-bin &> /dev/null; then
  run 'Deleting ~/.local/bin/rtk' rm ~/.local/bin/rtk
fi

# Install RTK
if command -v rtk > /dev/null; then
  logI 'Found existing rtk'
elif [[ ${os_name} == Darwin ]] && command -v brew > /dev/null; then
  run 'Installing rtk' brew install rtk
else
  # Install to ~/.local/bin. Use `pipefail` so that `sh` exiting 0 on empty
  # input doesn't hide a failed download
  run 'Installing rtk' bash -o pipefail -c 'curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh'
fi

# Install tmux-resurrect, which `tmux/.tmux.conf` loads. Clone it instead of
# using TPM or a package manager so that it installs the same way on every OS
if [[ -d ~/.tmux/plugins/tmux-resurrect ]]; then
  logI 'Found existing tmux-resurrect'
else
  run 'Installing tmux-resurrect' git clone --depth 1 https://github.com/tmux-plugins/tmux-resurrect ~/.tmux/plugins/tmux-resurrect
fi

# yazi doesn't auto-install flavors
if command -v ya > /dev/null; then
  while read -r dep; do
    flavor_name="${dep##*[:/]}"
    if [[ -d ~/.config/yazi/flavors/${flavor_name}.yazi ]]; then
      logI "Found existing yazi ${flavor_name} flavor"
    else
      run "Installing yazi ${flavor_name} flavor" ya pkg install
    fi
  done < <(yq -oy '.flavor.deps[].use' yazi/package.toml)
fi

# Reload running apps so that updated configs take effect without restarting.
# Hammerspoon auto-reloads via `hs.pathwatcher`. Ghostty handles `SIGUSR2` on
# GTK/Linux only, while macOS still needs `Cmd+Shift+,`
if [[ ${os_name} == Darwin ]]; then
  if command -v aerospace > /dev/null && pgrep -u "${UID}" -x AeroSpace &> /dev/null; then
    run 'Reloading aerospace' aerospace reload-config
  fi
else
  if pgrep -u "${UID}" -x dunst &> /dev/null; then
    run 'Reloading dunst' dunstctl reload
  fi
  if pgrep -u "${UID}" -x ghostty &> /dev/null; then
    run 'Reloading ghostty' pkill -u "${UID}" -USR2 -x ghostty
  fi
  # Pass Sway's live IPC socket since SSH lacks `SWAYSOCK` and tmux can keep a
  # stale one. Skip `SIGUSR2` for Waybar when reloading Sway: Sway restarts
  # `swaybar_command` on reload, and signaling the new Waybar before it installs
  # its handler kills it
  if sway_pid="$(pgrep -u "${UID}" -xo sway 2> /dev/null)" && [[ -S "${XDG_RUNTIME_DIR:-}/sway-ipc.${UID}.${sway_pid}.sock" ]]; then
    run 'Reloading sway' swaymsg -q -s "${XDG_RUNTIME_DIR}/sway-ipc.${UID}.${sway_pid}.sock" reload
  elif pgrep -u "${UID}" -x waybar &> /dev/null; then
    run 'Reloading waybar' pkill -u "${UID}" -USR2 -x waybar
  fi
  # Reload my systemd user units if their files changed (e.g. after `git pull`)
  if [[ "$(cd systemd && systemctl --user show -P NeedDaemonReload * 2> /dev/null)" == *yes* ]]; then
    run 'Reloading systemd user units' systemctl --user daemon-reload
  fi
fi
if command -v tmux > /dev/null && tmux list-sessions &> /dev/null; then
  run 'Reloading tmux' tmux source-file ~/.tmux.conf
fi

# Restart outdated coding agent sessions (e.g. after `pu` updates them)
./restart-agents.sh
