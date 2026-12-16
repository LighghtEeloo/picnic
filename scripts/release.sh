#!/bin/zsh
set -eu
cd "${0:A:h}/.."

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
app="$PWD/.build/Picnic.app"
archive="$PWD/.build/Picnic-${version}.zip"
checksum="$archive.sha256"

sri_hash() {
    printf 'sha256-%s\n' "$(openssl dgst -sha256 -binary "$1" | openssl base64 -A)"
}

update_flake() {
    if [[ ! -f "$archive" ]]; then
        echo "error: missing $archive (run ./scripts/release.sh first)" >&2
        exit 1
    fi
    local nix_hash
    nix_hash="$(sri_hash "$archive")"
    VERSION="$version" NIX_HASH="$nix_hash" /usr/bin/perl -i -0pe '
        my $v = s/^(\s*version\s*=\s*")[^"]+(";)/$1$ENV{VERSION}$2/m;
        my $h = s/^(\s*hash\s*=\s*")sha256-[^"]+(";)/$1$ENV{NIX_HASH}$2/m;
        die "error: failed to update version/hash in flake.nix\n" unless $v == 1 && $h == 1;
    ' flake.nix
    echo "==> Updated flake.nix ($version, $nix_hash)"
}

if [[ "${1:-}" == "--update-flake" ]]; then
    update_flake
    exit 0
fi

identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)}"

if [[ -z "$identity" || "$identity" == "-" ]]; then
    echo "error: no Developer ID Application signing identity found (set SIGN_IDENTITY)" >&2
    exit 1
fi

echo "==> Building universal Picnic.app ($version) with $identity"
UNIVERSAL=1 SIGN_IDENTITY="$identity" ./build.sh

echo "==> Verifying architectures and signature"
lipo -info "$app/Contents/MacOS/Picnic"
codesign --verify --deep --strict --verbose=2 "$app"
codesign -dvv "$app" 2>&1 | grep -E '^(Authority|TeamIdentifier|Identifier|Signature|Timestamp|Runtime Version)=' || true

rm -f "$archive" "$checksum"
ditto -c -k --keepParent "$app" "$archive"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "==> Submitting to Apple Notary Service (profile: $NOTARY_PROFILE)"
    xcrun notarytool submit "$archive" --keychain-profile "$NOTARY_PROFILE" --wait
    echo "==> Stapling notarization ticket"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose=4 "$app"
    rm -f "$archive"
    ditto -c -k --keepParent "$app" "$archive"
else
    echo "==> Skipping notarization (set NOTARY_PROFILE=<keychain-profile> to notarize)"
fi

(cd "$PWD/.build" && shasum -a 256 "Picnic-${version}.zip" > "Picnic-${version}.zip.sha256")
echo "==> Packaged $archive"
cat "$checksum"
echo "Nix SRI: $(sri_hash "$archive")"
