# Windows Image Builder (Dockerized)

This directory provides a fully containerized and automated environment for building Windows `.qcow2` images. It wraps the `windows-image-generation` tools from the [cave-images repository](https://gitlab.opencode.de/BSI-Bund/cave/cave-images) into an easy-to-use Docker setup.

By default, the underlying OpenStack/QEMU image generation requires manual interaction via a SPICE client to hit "Press any key to boot from CD or DVD", as well as confirming language settings and bypassing product key prompts depending on the ISO used. This Docker wrapper fully automates these steps using a QEMU monitor socket and simulated keystrokes, making the build process completely unattended.

## Prerequisites

1.  **Docker & Docker Compose**: Ensure you have Docker installed.
2.  **KVM Hardware Virtualization**: The host machine must have native KVM enabled (`/dev/kvm` must exist and be accessible).

## Required ISO Files

You need to provide the Windows installation media and the VirtIO drivers. For detailed information on where to obtain these, please refer to the [upstream requirements documentation](https://gitlab.opencode.de/oc000142689289/cave-images/-/tree/main/windows-image-generation#requirements). Place them into the `iso-images/` directory:

*   `install_client.iso` (for Windows 11) or `install_server.iso` (for Windows Server 2025/2022).
*   `virtio-win.iso` (VirtIO drivers, usually from Fedora).

Hint: You can find links to the windows eval images [here](https://github.com/matthewomccorkle/windows_eval_links)

## How to Build an Image

1. Ensure your ISO files are correctly placed in the `iso-images/` folder.
2. If you want to build a different variant than the default `client` (Windows 11), edit the `VARIANT` environment variable in the `docker-compose.yml`. Adjust the ISO mount names accordingly.

   Available variants and required installation media:

   | VARIANT | ISO file | Description |
   | --- | --- | --- |
   | `client` | `install_client.iso` | Windows 11 installation media |
   | `server2025` | `install_server.iso` | Windows Server 2025 installation media |
   | `server` / `server2022` | `install_server2022.iso` | Windows Server 2022 installation media |

### Installed Edition

Each variant installs a fixed edition from the ISO's `install.wim` (set in `bootstrap.sh` of cave-images), so setup does not stop at the "Select Image" prompt:

| VARIANT | Edition |
| --- | --- |
| `client` | Index 1 of the ISO (which edition depends on the ISO; check with `wiminfo`) |
| `server2025` | Datacenter Evaluation, Desktop Experience (index 4) |
| `server` / `server2022` | Standard Evaluation, **Core** (index 1): no desktop, after the build's reboot it logs in to the SConfig menu (see Troubleshooting) |

3. Start the build process:
   ```bash
   # Build the default variant (set in docker-compose.yml)
   docker compose up

   # or build a different variant
   VARIANT=server2025 docker compose up
   # or
   VARIANT=server2022 docker compose up
   ```

The script will automatically start the container, boot QEMU, simulate the necessary key presses to bypass the manual setup screens, and start the unattended Windows installation. Once the installation finishes, the final `.qcow2` image will be copied to your `output/` folder and the container will exit.

## Troubleshooting & Manual Intervention

Because the automation relies on fixed delays (e.g., waiting 60 seconds for WinPE to boot), it might fail if your host machine is exceptionally slow or if the Windows ISO behaves differently than expected.

**Boot screen ends in `Start PXE over IPv4` (`BdsDxe: failed to start ... DVD-ROM ... Time out`):** the "Press any key to boot from CD or DVD" prompt was missed because the VM reached it after the automatic key presses. Raise the window and start again: `BOOT_KEY_DELAY=20 BOOT_KEY_ATTEMPTS=60 docker compose up` (wait seconds before the first key, number of presses, one per second). To recover a running VM without rebuilding, reset it and press a key in noVNC when the prompt shows:
`docker exec cave-windows-builder sh -c 'echo system_reset | nc -w 1 -U /work/qemu-monitor.sock'`

**Build ends in the SConfig menu or on a desktop after a reboot:** expected. After installation a PowerShell window (`bootstrap.ps1`) configures the VM and reboots; after that reboot the scheduled task `cave generalize` runs sysprep invisibly as SYSTEM, while auto-logon shows SConfig (Core) or the desktop. After a few minutes the VM powers off and the image is copied to `output/`. If it stays up for more than ~30 minutes, sysprep failed or hung: in SConfig choose `15` (PowerShell) and read `Get-Content C:\cave-generalize.log` and `C:\Windows\System32\Sysprep\Panther\setuperr.log`.

If the setup seems stuck or the final image is not being generated, you can always intervene manually:

1. Open your web browser and go to: **[http://localhost:8081/vnc.html](http://localhost:8081/vnc.html)**. The host port is 8081 (8080 is taken by Kolla); change it with `NOVNC_PORT=<port> docker compose up`. On a remote host use a tunnel: `ssh -L 8081:localhost:8081 <user>@<host>`.
2. Click **Connect**.
3. You will see the live screen of the QEMU VM. 
4. If the automation missed a prompt (e.g., the language selection or the product key screen), you can simply use your mouse and keyboard inside the browser to click "Next", "I don't have a product key", or select the OS edition.
5. Once you pass the blocking screen, the `autounattend.xml` will pick up the rest of the installation automatically.