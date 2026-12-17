#!/usr/bin/env bash
# Set macOS system settings

set -euo pipefail

# Snapshot Dock and Finder prefs to detect changes at the end
dock_prefs="$(defaults export com.apple.dock -)"
finder_prefs="$(defaults export com.apple.finder -)"

defaults write NSGlobalDomain AppleICUDateFormatStrings -dict 1 "y-MM-dd"                                           # ISO 8601 short date format
defaults write NSGlobalDomain AppleICUForce24HourTime -bool true                                                    # 24-hour clock
defaults write NSGlobalDomain AppleInterfaceStyle -string "Dark"                                                    # Dark mode
defaults write NSGlobalDomain AppleReduceDesktopTinting -bool true                                                  # Reduce wallpaper tinting in windows
defaults write NSGlobalDomain AppleShowScrollBars -string "Always"                                                  # Always show scrollbars
defaults write NSGlobalDomain NSAutomaticDashSubstitutionEnabled -bool false                                        # Disable smart dashes
defaults write NSGlobalDomain NSAutomaticQuoteSubstitutionEnabled -bool false                                       # Disable smart quotes
defaults write NSGlobalDomain com.apple.swipescrolldirection -bool false                                            # Disable natural scrolling
defaults write NSGlobalDomain com.apple.trackpad.scaling -float 3                                                   # Max trackpad tracking speed
defaults write com.apple.AppleMultitouchTrackpad Clicking -bool true                                                # Tap to click
defaults write com.apple.AppleMultitouchTrackpad TrackpadFiveFingerPinchGesture -int 0                              # Disable five-finger pinch (Apps)
defaults write com.apple.AppleMultitouchTrackpad TrackpadFourFingerHorizSwipeGesture -int 0                         # Disable four-finger horizontal swipe
defaults write com.apple.AppleMultitouchTrackpad TrackpadFourFingerPinchGesture -int 0                              # Disable four-finger pinch (Apps)
defaults write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerHorizSwipeGesture -int 0                        # Disable three-finger horizontal swipe (switch spaces)
defaults write com.apple.AppleMultitouchTrackpad TrackpadTwoFingerFromRightEdgeSwipeGesture -int 0                  # Disable two-finger swipe from right edge (Notification Center)
defaults write com.apple.WindowManager EnableTiledWindowMargins -bool false                                         # No margins on tiled windows
defaults write com.apple.dock autohide -bool true                                                                   # Auto-hide
defaults write com.apple.dock expose-group-apps -bool true                                                          # Group windows by app in Mission Control
defaults write com.apple.dock launchanim -bool false                                                                # Don't animate app launches
defaults write com.apple.dock mru-spaces -bool false                                                                # Don't auto-rearrange Spaces based on recent use
defaults write com.apple.dock orientation -string "left"                                                            # Position on left
defaults write com.apple.dock show-recents -bool false                                                              # Don't show recent apps
defaults write com.apple.dock showDesktopGestureEnabled -bool false                                                 # Disable show-desktop trackpad gesture
defaults write com.apple.dock wvous-br-corner -int 1                                                                # Disable bottom-right hot corner
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad Clicking -bool true                               # Tap to click
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFiveFingerPinchGesture -int 0             # Disable five-finger pinch (Apps)
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFourFingerHorizSwipeGesture -int 0        # Disable four-finger horizontal swipe
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFourFingerPinchGesture -int 0             # Disable four-finger pinch (Apps)
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerHorizSwipeGesture -int 0       # Disable three-finger horizontal swipe (switch spaces)
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadTwoFingerFromRightEdgeSwipeGesture -int 0 # Disable two-finger swipe from right edge (Notification Center)
defaults write com.apple.finder FXPreferredViewStyle -string "Nlsv"                                                 # Default to list view
defaults write com.apple.finder NewWindowTarget -string "PfAF"                                                      # New windows open Recents
defaults write com.apple.finder ShowHardDrivesOnDesktop -bool false                                                 # Don't show internal hard drives on desktop
defaults write com.apple.loginwindow TALLogoutSavesState -bool false                                                # Don't reopen windows on login
defaults write com.apple.menuextra.clock ShowSeconds -bool true                                                     # Show seconds in the clock
defaults write com.apple.screencapture location -string "/private/tmp"                                              # Save screenshots to /tmp instead of Desktop
defaults write com.apple.spaces spans-displays -bool true                                                           # All displays share one space (disable "Displays have separate Spaces")

# Disable hotkeys. Write via `defaults` instead of PlistBuddy since cfprefsd
# caches the plist and can overwrite direct edits to the file. This also creates
# the `AppleSymbolicHotKeys` dict if it's missing, where PlistBuddy's `Add` fails
disable_hotkey() {
  defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "${1}" '<dict><key>enabled</key><false/></dict>'
}
# IDs aren't documented, but many dotfiles agree on them, e.g.
# https://gist.github.com/mattrighetti/24b02c00c8a3a53966bc04f7305f99aa
for key in {118..129}; do
  disable_hotkey "${key}" # Ctrl+1 through Ctrl+12 (switch to desktop N)
done
disable_hotkey 64 # Spotlight search
disable_hotkey 79 # Ctrl+Left Arrow (move left a space)
disable_hotkey 81 # Ctrl+Right Arrow (move right a space)

# Reload keyboard shortcuts and trackpad settings without logging out
/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u

# Restart the Dock and Finder because they only read prefs at launch. Skip
# unchanged ones because restarting flashes the Dock and closes Finder windows.
# Ignore `killall` errors when they aren't running (e.g. over SSH before login)
if [[ $(defaults export com.apple.dock -) != "${dock_prefs}" ]]; then
  killall Dock || true
fi
if [[ $(defaults export com.apple.finder -) != "${finder_prefs}" ]]; then
  killall Finder || true
fi
