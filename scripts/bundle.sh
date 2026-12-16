#!/bin/sh
# Builds Achroma in release mode and wraps it into dist/Achroma.app with an ad-hoc signature.
# macOS refuses Bluetooth to an unbundled binary, so the app always runs from this bundle.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

# CFBundleVersion must be numeric, so the commit gets its own key. It records
# the checkout as the build starts. Untracked files count as dirty, whatever
# status.showUntrackedFiles says, because SwiftPM compiles untracked Swift
# sources. A tree that is not the top of its own checkout, such as an export
# unpacked inside another repository, has no commit to name, and a status git
# cannot read is not known to be clean.
commit=unknown
if prefix=$(git rev-parse --show-prefix 2>/dev/null) && [ -z "$prefix" ] &&
	head=$(git rev-parse HEAD 2>/dev/null); then
	if status=$(git status --porcelain --untracked-files=normal); then
		commit=$head${status:+-dirty}
	else
		commit=$head-dirty
	fi
fi

swift build -c release --product Achroma
# The deployment target lives in Package.swift; the bundle states the same minimum.
minimum=$(swift package dump-package | plutil -extract platforms.0.version raw -)
bin=$(swift build -c release --product Achroma --show-bin-path)/Achroma

app=dist/Achroma.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Achroma"

# App icon, drawn natively at every size macOS asks for.
iconset=$(mktemp -d)/AppIcon.iconset
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
	swift scripts/make-icon.swift "$iconset/icon_${size}x${size}.png" "$size"
	swift scripts/make-icon.swift "$iconset/icon_${size}x${size}@2x.png" "$((size * 2))"
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$iconset")"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>app.achroma.Achroma</string>
	<key>CFBundleName</key>
	<string>Achroma</string>
	<key>CFBundleDisplayName</key>
	<string>Achroma</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleExecutable</key>
	<string>Achroma</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>AchromaCommit</key>
	<string>$commit</string>
	<key>LSMinimumSystemVersion</key>
	<string>$minimum</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSBluetoothAlwaysUsageDescription</key>
	<string>Achroma uses Bluetooth to control your Hue light.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$app"
echo "Built $root/$app"
