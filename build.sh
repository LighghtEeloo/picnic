#!/bin/zsh
set -eu
cd "${0:A:h}"
swift build -c release --product Picnic
app="$PWD/.build/Picnic.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# Replace rather than truncate an executable the reader may still have open.
cp .build/release/Picnic "$app/Contents/MacOS/Picnic.new"
mv -f "$app/Contents/MacOS/Picnic.new" "$app/Contents/MacOS/Picnic"
cp Info.plist "$app/Contents/"
cp Assets/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign - "$app"
# Icon Services can reuse the old icon when only the bundle's contents change.
touch "$app"
echo "$app"
