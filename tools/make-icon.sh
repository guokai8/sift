#!/usr/bin/env bash
#
# make-icon.sh -- draws the icon and makes the .icns file.
#
# The icon is drawn by tools/make-icon.swift, which writes the PNGs
# that `iconutil` needs. The result is app/Resources/AppIcon.icns.
#
# Usage:
#   ./tools/make-icon.sh
#

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/app/Resources/AppIcon.icns"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> drawing the icon"
swift "$ROOT/tools/make-icon.swift" "$WORK"

echo "==> making the iconset"
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"

# The iconset holds a picture for every size the system asks for, and
# the @2x pictures are the ones of the retina screens.
#
# The @2x picture of a size is the picture of twice that size: the
# 16pt icon of a retina screen is drawn at 32 pixels. Copying the
# picture of a size into the @2x slot of the same size puts a picture
# that is too small in that slot, and the icon looks soft on every
# retina screen.
#
# The sizes that are asked for are the ones below. The 1024 picture is
# the @2x picture of the 512 one.
declare -a SIZES=(
    "16 16"
    "32 32"
    "128 128"
    "256 256"
    "512 512"
)

for entry in "${SIZES[@]}"; do
    set -- $entry
    size="$1"

    cp "$WORK/icon_${size}.png" "$ICONSET/icon_${size}x${size}.png"
    cp "$WORK/icon_$((size * 2)).png" "$ICONSET/icon_${size}x${size}@2x.png"
done

echo "==> making the icns"
iconutil -c icns "$ICONSET" -o "$OUT"

echo "    icon: $OUT"
