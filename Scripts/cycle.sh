#!/bin/zsh
# Starts and stops the real screensaver. Usage: cycle.sh <count> <seconds on> <seconds off>
# The saver to test must already be selected in System Settings.
for i in {1..$1}; do
  open -a ScreenSaverEngine
  sleep $2
  osascript -e 'tell application "System Events" to stop current screen saver'
  sleep $3
done
