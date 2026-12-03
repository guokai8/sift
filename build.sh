#!/usr/bin/env bash
#
# build.sh -- builds the Sift app.
#
# The Rust core is compiled into a static library that the Swift app links
# against. SwiftPM does not notice when a static library changes, so the
# app is relinked explicitly after the core is built.
#
# The app is built for both kinds of Mac: the Apple silicon and the
# Intel one. The two are made into one binary, so that the app runs on
# every Mac without the user having to know which kind they have.
#
# Usage:
#   ./build.sh                  build everything in debug for this Mac
#   ./build.sh release          build everything in release for this Mac
#   ./build.sh release both     build everything in release for both kinds
#   ./build.sh release universal  build one binary for both kinds
#

set -euo pipefail

PROFILE="${1:-debug}"
MODE="${2:-native}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CORE="$ROOT/core"
APP="$ROOT/app"

export PATH="$HOME/.cargo/bin:$PATH"
export CARGO_TARGET_DIR="$CORE/target"

# The deployment target has to be set here rather than left to
# core/.cargo/config.toml. Cargo reads its configuration from the working
# directory, and cargo is invoked below with --manifest-path from the
# repository root, so that file is never read. Without this, the C
# libraries the core links against (notably SQLite) are built for whatever
# macOS the build machine runs, and the bundle will not launch on the
# version its Info.plist promises.
#
# The app runs on macOS 13 and on every macOS after it.
export MACOSX_DEPLOYMENT_TARGET="13.0"
MACOS_VERSION="13.0"

# The kinds of Mac the app is built for.
#
# The Apple silicon one and the Intel one. The Intel one is built on the
# Apple silicon one and the other way round: a Mac of one kind can build
# for the other, and the build of the native kind is much quicker.
#
# The names here are the ones of the linker. The Rust calls the Apple
# silicon one aarch64, and the two are the same thing.
ARM="arm64"
INTEL="x86_64"
RUST_ARM="aarch64"

# The library of the core, for one kind of Mac.
#
# The library of a build for another kind lives in its own folder, so
# that the two do not tread on each other.
core_lib_dir() {
    local arch="$1"
    local flavour="$2"

    if [ "$arch" = "$NATIVE_ARCH" ]; then
        echo "$CORE/target/$flavour"
    else
        echo "$CORE/target/$(rust_arch "$arch")-apple-darwin/$flavour"
    fi
}

# The name of a kind of Mac in the world of the Rust.
#
# The Rust calls the Apple silicon one aarch64, and the Swift and the
# linker call it arm64. The two are the same thing.
rust_arch() {
    local arch="$1"

    if [ "$arch" = "$ARM" ]; then
        echo "$RUST_ARM"
    else
        echo "$arch"
    fi
}

# The folder the app of one kind of Mac is built in.
#
# SwiftPM puts the build of another kind of Mac in a folder of its own,
# and the name of that folder follows the triple that was asked for.
app_product_dir() {
    local arch="$1"
    local flavour="$2"

    if [ "$arch" = "$NATIVE_ARCH" ]; then
        echo "$APP/.build/$flavour"
    else
        echo "$APP/.build/$arch-apple-darwin/$flavour"
    fi
}
# Builds the core for one kind of Mac.
build_core() {
    local arch="$1"
    local flavour="$2"

    local args=(--manifest-path "$CORE/Cargo.toml")
    if [ "$flavour" = "release" ]; then
        args+=(--release)
    fi

    if [ "$arch" = "$NATIVE_ARCH" ]; then
        cargo build "${args[@]}"
    else
        cargo build "${args[@]}" --target "$(rust_arch "$arch")-apple-darwin"
    fi
}

# Builds the app for one kind of Mac.
#
# The core of that kind is the one the app links against. The library
# that was built before is left alone, because the two kinds need one
# each.
build_app() {
    local arch="$1"
    local flavour="$2"
    local lib_dir="$3"

    local flags=(--package-path "$APP" -c "$flavour")

    if [ "$arch" != "$NATIVE_ARCH" ]; then
        flags+=(--triple "$arch-apple-darwin")

        # The triple alone takes the deployment target of the triple's
        # own minimum, which is older than the app supports. The target
        # is said here, so that the app of the other kind is built for
        # the same macOS as the native one.
        flags+=(-Xswiftc -target -Xswiftc "$arch-apple-macos$MACOS_VERSION")
    fi

    SIFT_CORE_DIR="$lib_dir" swift build "${flags[@]}"

    # SwiftPM caches the link step and does not notice that the static
    # library it links against has changed. Removing the linked product
    # forces the linker to run again. Only the product of this kind is
    # removed: the product of the other kind is not touched, or the
    # two builds would tread on each other.
    #
    # The test bundle has the same problem, so it is removed as well.
    local product_dir
    product_dir="$(app_product_dir "$arch" "$flavour")"
    rm -f "$product_dir/Sift" 2>/dev/null || true
    rm -rf "$product_dir/SiftPackageTests.xctest" 2>/dev/null || true

    SIFT_CORE_DIR="$lib_dir" swift build "${flags[@]}"
}

# The kind of Mac this one is.
NATIVE_ARCH="$(uname -m)"

if [ "$MODE" = "native" ]; then
    FLAVOUR="$PROFILE"

    echo "==> building the core ($FLAVOUR, $NATIVE_ARCH)"
    build_core "$NATIVE_ARCH" "$FLAVOUR"

    LIB_DIR="$(core_lib_dir "$NATIVE_ARCH" "$FLAVOUR")"

    echo "==> building the app ($FLAVOUR, $NATIVE_ARCH)"
    build_app "$NATIVE_ARCH" "$FLAVOUR" "$LIB_DIR"

    echo "==> done: $APP/.build/$FLAVOUR/Sift"
    echo "    core:  $LIB_DIR/libsift_core.a"
    exit 0
fi

if [ "$MODE" != "both" ] && [ "$MODE" != "universal" ]; then
    echo "usage: ./build.sh [debug|release] [native|both|universal]" >&2
    exit 2
fi

FLAVOUR="$PROFILE"

# The Intel one is built first when this Mac is an Apple silicon one,
# and the Apple silicon one first when this Mac is an Intel one. The
# build of the other kind is the slow one, and it wants the machine to
# itself.
if [ "$NATIVE_ARCH" = "$ARM" ]; then
    ORDER=("$INTEL" "$ARM")
else
    ORDER=("$ARM" "$INTEL")
fi

for arch in "${ORDER[@]}"; do
    echo "==> building the core ($FLAVOUR, $arch)"
    build_core "$arch" "$FLAVOUR"
done

for arch in "${ORDER[@]}"; do
    LIB_DIR="$(core_lib_dir "$arch" "$FLAVOUR")"

    echo "==> building the app ($FLAVOUR, $arch)"
    build_app "$arch" "$FLAVOUR" "$LIB_DIR"
done

# The two binaries are made into one, so that the app runs on every Mac
# without the user having to know which kind they have.
echo "==> making the universal binary"

ARM_BINARY="$(app_product_dir "$ARM" "$FLAVOUR")/Sift"
INTEL_BINARY="$(app_product_dir "$INTEL" "$FLAVOUR")/Sift"

for binary in "$ARM_BINARY" "$INTEL_BINARY"; do
    if [ ! -f "$binary" ]; then
        echo "the build for one kind of Mac is missing: $binary" >&2
        exit 1
    fi
done

UNIVERSAL="$(app_product_dir "$NATIVE_ARCH" "$FLAVOUR")/Sift-universal"
rm -f "$UNIVERSAL"

lipo -create "$ARM_BINARY" "$INTEL_BINARY" -output "$UNIVERSAL"

# The binary of the native kind is replaced by the universal one, so
# that everything that expects the binary finds it.
cp "$UNIVERSAL" "$(app_product_dir "$NATIVE_ARCH" "$FLAVOUR")/Sift"

echo "==> done: $(app_product_dir "$NATIVE_ARCH" "$FLAVOUR")/Sift"
lipo -info "$(app_product_dir "$NATIVE_ARCH" "$FLAVOUR")/Sift"
