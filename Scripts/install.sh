#!/bin/zsh
# Builds, then leaves exactly one registered copy: the one in /Applications.
set -euo pipefail
cd "${0:A:h}/.."
app="/Applications/GT Savers.app"
id=com.gtharp.gtsavers
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

log=$(Scripts/build.sh "$@" 2>&1) || { echo "$log" | tail -20; echo "build failed, nothing installed"; exit 1; }
built=$(echo "$log" | tail -1)
pkill -x "GT Savers" || true
rm -rf "$app"
ditto "$built" "$app"
# Xcode registers what it builds. Forget that copy, then delete it.
for x in "$built"/Contents/PlugIns/*.appex; do pluginkit -r "$x" || true; done
$lsregister -u "$built" || true
rm -rf "$built"
$lsregister -f "$app"
for x in "$app"/Contents/PlugIns/*.appex; do pluginkit -a "$x"; done
sleep 1
pluginkit -mADv -p com.apple.screensaver | grep "$id" || { echo "not registered"; exit 1; }
# Running copies keep the old code until their host restarts.
pkill -x GTTest || true
# The wallpaper host caches extensions, including their IDs. It restarts itself.
killall WallpaperAgent || true
