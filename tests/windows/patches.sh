#!/usr/bin/env bash
# In the windows-image-builder container: patch-bootstrap.sh still applies to cave-images' bootstrap.sh.
# Each patch warns itself when it no longer matches, so this fails on any warning.
set -uo pipefail
. /tests/lib.sh

B=/tmp/bootstrap.sh
cp /work/bootstrap.sh "$B"

section "bootstrap.sh patches"
/work/patch-bootstrap.sh "$B" 2>/tmp/err
rc=$?
check "patch script runs" test "$rc" -eq 0
check "no warning" not grep WARNING /tmp/err
check "patched script valid bash" bash -n "$B"

# The options wrapper.sh passes must still exist
for opt in --variant --new-disk; do
    check "$opt supported" has_opt "$B" "$opt"
done

section "files and tools"
check "wrapper.sh executable" test -x /work/wrapper.sh
check "patch-bootstrap.sh executable" test -x /work/patch-bootstrap.sh
check "OVMF code is a file" test -f /work/OVMF_CODE_4M.ms.fd -a ! -L /work/OVMF_CODE_4M.ms.fd
check "OVMF vars is a file" test -f /work/OVMF_VARS_4M.ms.fd -a ! -L /work/OVMF_VARS_4M.ms.fd
for cmd in qemu-system-x86_64 qemu-img swtpm websockify nc genisoimage curl git; do
    check "$cmd installed" command -v "$cmd"
done
check "noVNC files" test -f /usr/share/novnc/vnc.html

finish
