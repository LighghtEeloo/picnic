#!/bin/zsh
# Regenerate AppIcon.icns from AppIcon.svg. Requires rsvg-convert (brew install librsvg).
set -eu
cd "${0:A:h}"
work="$(mktemp -d "${TMPDIR:-/tmp}/picnic-icon.XXXXXX")"
trap 'rm -rf "$work"' EXIT
set_dir="$work/AppIcon.iconset"
mkdir "$set_dir"
for size in 16 32 128 256 512; do
    rsvg-convert -w $size -h $size AppIcon.svg -o "$set_dir/icon_${size}x${size}.png"
    rsvg-convert -w $((size * 2)) -h $((size * 2)) AppIcon.svg -o "$set_dir/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$set_dir" -o AppIcon.icns
echo "$PWD/AppIcon.icns"
