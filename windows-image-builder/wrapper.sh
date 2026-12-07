#!/bin/bash
set -e

# Default variant to 'client' if not set
VARIANT=${VARIANT:-client}
export SPICE_PORT=5900

# Default to using -new-disk flag unless explicitly disabled via environment variable
if [ "${DISABLE_NEW_DISK:-false}" != "true" ]; then
    NEW_DISK_FLAG="--new-disk"
else
    NEW_DISK_FLAG=""
fi

echo "Starting noVNC on port 8080..."
# Start websockify for noVNC - QEMU VNC 0 listens on 5900
websockify --web /usr/share/novnc/ 8080 localhost:5900 &

echo "Patching bootstrap.sh (VNC instead of SPICE, monitor socket, swtpm paths in /tmp)..."
/work/patch-bootstrap.sh /work/bootstrap.sh

echo "Symlinking ISO images from /work/iso-images to /work..."
# Create symbolic links for all ISO files so bootstrap.sh finds them in its working directory
ln -s /work/iso-images/*.iso /work/ 2>/dev/null || true

echo "Running bootstrap.sh for variant $VARIANT in the background..."
# Execute the bootstrap script in background so we can send the automated keystroke
# Uses --new-disk by default unless DISABLE_NEW_DISK=true is set
bash /work/bootstrap.sh --variant $VARIANT $NEW_DISK_FLAG &
BOOTSTRAP_PID=$!

echo "Waiting for the QEMU monitor socket to initialize..."
while [ ! -S /work/qemu-monitor.sock ]; do
    # check if process died early
    if ! kill -0 $BOOTSTRAP_PID 2>/dev/null; then
        echo "Error: QEMU process died before initializing."
        exit 1
    fi
    sleep 1
done

# Wait for QEMU and the VM to actually reach the CD-ROM boot prompt. 
# Depending on the system, this can take a few seconds. 
BOOT_KEY_DELAY="${BOOT_KEY_DELAY:-5}"
BOOT_KEY_ATTEMPTS="${BOOT_KEY_ATTEMPTS:-30}"
echo "Waiting ${BOOT_KEY_DELAY} seconds for the VM to start and show the 'Press any key to boot from CD or DVD...' prompt..."
sleep "$BOOT_KEY_DELAY"

echo "Sending automated 'Enter' keypresses to QEMU via monitor to kickstart the installation..."
# One 'sendkey ret' per second: the prompt only shows for a few seconds, at a host-dependent time
for i in $(seq 1 "$BOOT_KEY_ATTEMPTS"); do
    echo "Pressing Enter (Attempt $i/$BOOT_KEY_ATTEMPTS)..."
    echo "sendkey ret" | nc -w 1 -U /work/qemu-monitor.sock || true
    sleep 1
done

echo "Automated keypress sequence complete for CD boot."

echo "You can monitor the progress via the noVNC interface at http://localhost:${NOVNC_PORT:-8080}/vnc.html"

# Wait for the QEMU process to finish its installation and shut down
wait $BOOTSTRAP_PID

echo "Installation finished! Copying output image if /work/output is mounted..."
if [ -d "/work/output" ]; then
    cp -v *.qcow2 /work/output/
    echo "Image copied to output directory."
fi
