#!/usr/bin/env bash
# Tests for the windows-image-builder image: tests/run-windows.sh <image>
set -uo pipefail

IMAGE="${1:?usage: tests/run-windows.sh <image>}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/lib.sh"

if ! docker run --rm -v "$DIR:/tests:ro" "$IMAGE" bash /tests/windows/patches.sh; then
    FAILED=$((FAILED + 1))
fi

finish
