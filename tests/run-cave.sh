#!/usr/bin/env bash
# Tests for the cave image: tests/run-cave.sh <image>
set -uo pipefail

IMAGE="${1:?usage: tests/run-cave.sh <image>}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/lib.sh"

section "entrypoint"
out=$(docker run --rm "$IMAGE" true 2>&1)
rc=$?
check "fails without OS_PASSWORD" test "$rc" -ne 0
check "reports missing OS_PASSWORD" contains "$out" "OS_PASSWORD is not set"
uid=$(docker run --rm -e OS_PASSWORD=x "$IMAGE" id -u 2>/dev/null)
check "drops to uid 1000" test "$uid" = 1000
check "menu quits on Q" sh -c "echo Q | docker run --rm -i -e OS_PASSWORD=x '$IMAGE'"

# The remaining tests run inside the container, as the cave user
for t in smoke patches checks dry-run; do
    if ! docker run --rm -e OS_PASSWORD=x -v "$DIR:/tests:ro" "$IMAGE" bash "/tests/cave/$t.sh"; then
        FAILED=$((FAILED + 1))
    fi
done

finish
