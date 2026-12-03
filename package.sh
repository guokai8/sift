#!/usr/bin/env bash
#
# package.sh -- builds the app bundle and the DMG.
#
# The bundle is made from the release build of the app. The DMG holds the
# bundle and a link to the Applications folder, so that the user can drag
# the app into place.
#
# The bundle holds one binary for both kinds of Mac: the Apple silicon
# one and the Intel one. The app runs on every Mac from macOS 13 on,
# without the user having to know which kind they have.
#
# Usage:
#   ./package.sh          build the bundle and the DMG
#

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$ROOT/app"
CORE="$ROOT/core"
DIST="$ROOT/dist"

PROFILE="release"

ARM="arm64"
INTEL="x86_64"

# The name of the Apple silicon one in the world of the Rust.
#
# The Rust calls the Apple silicon one aarch64, and the Swift and the
# linker call it arm64. The two are the same thing.
RUST_ARM="aarch64"

echo "==> building the release binary for both kinds of Mac"
"$ROOT/build.sh" "$PROFILE" universal

BINARY="$APP/.build/$PROFILE/Sift"
if [ ! -e "$BINARY" ]; then
    echo "the binary was not built" >&2
    exit 1
fi

echo "==> the architectures of the binary"
lipo -info "$BINARY"

# The command line program. It shares the engine with the app, and it
# is what the scheduled scan runs. It is put in the bundle so that the
# two are always the same build.
#
# The program lives in Contents/Helpers and not next to the app itself:
# the folder of a bundle is on a filesystem that does not tell the
# difference between "Sift" and "sift", and the two names would be one
# file.
#
# The program is made for both kinds of Mac as well, so that the
# scheduled scan runs on an Intel Mac too.
echo "==> building the command line program for both kinds of Mac"
(
    export PATH="$HOME/.cargo/bin:$PATH"
    export CARGO_TARGET_DIR="$CORE/target"
    export MACOSX_DEPLOYMENT_TARGET="13.0"

    cargo build --release --manifest-path "$CORE/Cargo.toml" --bin sift --target "$INTEL-apple-darwin"
    cargo build --release --manifest-path "$CORE/Cargo.toml" --bin sift --target "$RUST_ARM-apple-darwin"
)

ARM_CLI="$CORE/target/$RUST_ARM-apple-darwin/$PROFILE/sift"
INTEL_CLI="$CORE/target/$INTEL-apple-darwin/$PROFILE/sift"

if [ ! -e "$ARM_CLI" ] || [ ! -e "$INTEL_CLI" ]; then
    echo "the command line program was not built" >&2
    exit 1
fi

CLI="$DIST/sift-universal"
rm -f "$CLI"
lipo -create "$ARM_CLI" "$INTEL_CLI" -output "$CLI"

echo "==> making the bundle"
BUNDLE="$DIST/Sift.app"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources" "$BUNDLE/Contents/Helpers"

cp "$BINARY" "$BUNDLE/Contents/MacOS/Sift"
cp "$CLI" "$BUNDLE/Contents/Helpers/sift"
cp "$APP/Resources/Info.plist" "$BUNDLE/Contents/Info.plist"

# The privacy manifest. The app reads the timestamps of the files, the
# space of the disks and the settings of the user, and the manifest
# says why. It has to be in the bundle under its own name, or the
# system does not find it.
if [ -e "$APP/Resources/PrivacyInfo.xcprivacy" ]; then
    cp "$APP/Resources/PrivacyInfo.xcprivacy" "$BUNDLE/Contents/Resources/PrivacyInfo.xcprivacy"
fi

# The strings of the app. The catalog is compiled into the bundles of
# the languages it holds, so that the system can pick the language of
# the user.
if [ -e "$APP/Resources/Localizable.xcstrings" ]; then
    mkdir -p "$BUNDLE/Contents/Resources/en.lproj"
    xcrun xcstringstool compile \
        --language en \
        --output-directory "$BUNDLE/Contents/Resources" \
        "$APP/Resources/Localizable.xcstrings"
fi

# The icon of the app.
if [ ! -e "$APP/Resources/AppIcon.icns" ]; then
    echo "==> making the icon"
    "$ROOT/tools/make-icon.sh" > /dev/null
fi
cp "$APP/Resources/AppIcon.icns" "$BUNDLE/Contents/Resources/AppIcon.icns"

printf 'APPL????' > "$BUNDLE/Contents/PkgInfo"

# The bundle is signed with an ad-hoc signature. A build that is not
# signed at all is refused by Gatekeeper on a Mac other than the one it
# was built on, and an ad-hoc signature is enough to run it locally.
echo "==> signing the bundle"
codesign --force --deep --sign - "$BUNDLE" 2>&1 | sed 's/^/    /'

echo "==> making the DMG"
# The version is read from the app's own plist, so that the name of
# the file cannot drift away from the version inside it.
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
    "$BUNDLE/Contents/Info.plist")"
DMG="$DIST/Sift-$VERSION-universal.dmg"
rm -f "$DMG"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$BUNDLE" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

hdiutil create \
    -volname "Sift" \
    -srcfolder "$STAGING" \
    -ov \
    -format UDZO \
    "$DMG" > /dev/null

echo "==> done"
echo "    app: $BUNDLE"
echo "    dmg: $DMG"
