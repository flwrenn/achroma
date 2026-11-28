#!/bin/sh
# Builds Achroma and installs it to ~/Applications, where Spotlight, Raycast, and Launchpad find it.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
"$root/scripts/bundle.sh"

dest="$HOME/Applications/Achroma.app"
mkdir -p "$HOME/Applications"
osascript -e 'quit app "Achroma"' 2>/dev/null || true
rm -rf "$dest"
cp -R "$root/dist/Achroma.app" "$dest"
# Tell Launch Services about the new copy so launchers pick up the name and icon right away.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
echo "Installed $dest"
