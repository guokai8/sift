#!/usr/bin/env bash
#
# verify.sh -- proves that the app finds duplicates and cleans up safely.
#
# The test runs entirely inside a temporary directory with synthetic
# files. Nothing outside that directory is touched, and the directory is
# removed afterwards.
#
# What it checks:
#   1. The core finds files with the same content.
#   2. The core groups them, and reports the size that can be freed.
#   3. A cleanup is refused when no drive is allowed.
#   4. A cleanup is refused when the drive is offline.
#   5. A cleanup on an allowed drive moves the files to the Trash.
#   6. The keeper is never moved.
#

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CORE="$ROOT/core"

export PATH="$HOME/.cargo/bin:$PATH"
export CARGO_TARGET_DIR="$CORE/target"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sift-verify.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

echo "==> work directory: $WORK"

# The synthetic files.
mkdir -p "$WORK/files/a" "$WORK/files/b" "$WORK/files/unique"
printf 'the same content\n' > "$WORK/files/a/one.txt"
printf 'the same content\n' > "$WORK/files/b/two.txt"
printf 'the same content\n' > "$WORK/files/b/three.txt"
printf 'different content\n' > "$WORK/files/unique/other.txt"

echo "==> running the checks"
cargo run --quiet --manifest-path "$CORE/Cargo.toml" --bin verify -- "$WORK"
