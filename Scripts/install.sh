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
# Forget what the old copy registered, in case a saver was renamed.
for x in "$app"/Contents/PlugIns/*.appex(N); do pluginkit -r "$x" || true; done
rm -rf "$app"
ditto "$built" "$app"
# Xcode registers what it builds. Forget that copy, then delete it.
for x in "$built"/Contents/PlugIns/*.appex; do pluginkit -r "$x" || true; done
$lsregister -u "$built" || true
rm -rf "$built"
$lsregister -f "$app"
for x in "$app"/Contents/PlugIns/*.appex; do pluginkit -a "$x"; done
# Registering takes a moment.
for i in {1..10}; do
  pluginkit -mADv -p com.apple.screensaver | grep "$id" && break
  (( i < 10 )) || { echo "not registered"; exit 1; }
  sleep 1
done
# Running copies keep the old code until their host restarts.
pkill -x 'GTRain|GTPipes' || true
# The wallpaper host caches extensions, including their IDs. It restarts itself.
killall WallpaperAgent || true
