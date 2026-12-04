#!/bin/bash
# Patches cave-images' bootstrap.sh for running in this container.
# Usage: patch-bootstrap.sh [FILE] (default: /work/bootstrap.sh)
set -e

FILE="${1:-/work/bootstrap.sh}"

# Restarting an existing container runs wrapper.sh again on the already patched file
if grep -qF -- '-monitor unix:/work/qemu-monitor.sock' "$FILE"; then
    echo "bootstrap.sh already patched"
    exit 0
fi

# sed_patch WHAT SED_SCRIPT: sed -i on FILE, warns if it did not change (cave-images changed?)
sed_patch() {
    local before
    before=$(md5sum < "$FILE")
    sed -i "$2" "$FILE"
    if [ "$(md5sum < "$FILE")" = "$before" ]; then
        echo "WARNING: $1 not patched (bootstrap.sh changed?)" >&2
    fi
}

# Replace SPICE with VNC so we can use noVNC in the browser (VNC display :0 = port 5900)
sed_patch "VNC display" 's/-spice port=$SPICE_PORT,addr=127.0.0.1,disable-ticketing=on,image-compression=auto_glz/-vnc 127.0.0.1:0/g'

# Swap stdio monitor with a unix socket so we can send QMP/monitor commands with netcat
sed_patch "QEMU monitor socket" 's/-monitor stdio/-monitor unix:\/work\/qemu-monitor.sock,server,nowait/g'

# Debian/Ubuntu's swtpm AppArmor profile denies non-standard paths (e.g. /work); /tmp is permitted.
sed_patch "swtpm socket" 's#--ctrl type=unixio,path=./swtpm.sock#--ctrl type=unixio,path=/tmp/swtpm.sock#g'
sed_patch "TPM chardev" 's#-chardev socket,id=chrtpm0,path=./swtpm.sock#-chardev socket,id=chrtpm0,path=/tmp/swtpm.sock#g'
sed_patch "TPM state dir" 's#^TPM_DIR=tpm2_${VIRTIO_DRV_FOLDER}#TPM_DIR=/tmp/tpm2_${VIRTIO_DRV_FOLDER}#g'
