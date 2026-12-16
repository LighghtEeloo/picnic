#!/bin/zsh
set -eu
cd "${0:A:h}"

typeset -a build_args=(-c release --product Picnic)
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    build_args+=(--arch arm64 --arch x86_64)
fi

swift build "${build_args[@]}"
bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
binary="$bin_dir/Picnic"

app="$PWD/.build/Picnic.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# Replace rather than truncate an executable the reader may still have open.
cp "$binary" "$app/Contents/MacOS/Picnic.new"
mv -f "$app/Contents/MacOS/Picnic.new" "$app/Contents/MacOS/Picnic"
cp Info.plist "$app/Contents/"
cp Assets/AppIcon.icns "$app/Contents/Resources/"

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)"
    [[ -n "$identity" ]] || identity="-"
fi

if [[ "$identity" == "-" ]]; then
    codesign --force --entitlements Picnic.entitlements --sign - "$app"
else
    codesign --force --options runtime --timestamp --entitlements Picnic.entitlements --sign "$identity" "$app"
fi

# Icon Services can reuse the old icon when only the bundle's contents change.
touch "$app"
echo "$app"
