#!/bin/bash
# Readiness checks, called by the patched make_it_so.sh (see deploy-wrapper.sh).
#   deploy-checks.sh gateway <ip> <server-name> <ssh-option>...
#   deploy-checks.sh windows <inventory>
set -uo pipefail

CHECK_INTERVAL="${CHECK_INTERVAL:-10}"
GATEWAY_TIMEOUT="${GATEWAY_TIMEOUT:-240}"
WINDOWS_TIMEOUT="${WINDOWS_TIMEOUT:-2700}"

# wait_for_ssh IP TIMEOUT SSH_OPTION...
wait_for_ssh() {
    local ip="$1" end=$((SECONDS + $2))
    shift 2
    while true; do
        timeout 20 ssh -n -oBatchMode=yes -oConnectTimeout=10 "$@" "ubuntu@$ip" true 2>/dev/null && return 0
        [ "$SECONDS" -lt "$end" ] || return 1
        sleep "$CHECK_INTERVAL"
    done
}

# The gateway can miss its DHCP lease on first boot and then stays without IPv4; a reboot asks again.
check_gateway() {
    local ip="$1" name="$2"
    shift 2
    echo "Waiting for the VPN gateway $name ($ip)..."
    if ! wait_for_ssh "$ip" "$GATEWAY_TIMEOUT" "$@"; then
        echo "VPN gateway not reachable after ${GATEWAY_TIMEOUT}s, rebooting it once"
        openstack server reboot --hard --wait "$name" || return 1
        if ! wait_for_ssh "$ip" "$GATEWAY_TIMEOUT" "$@"; then
            echo "ERROR: VPN gateway $name ($ip) not reachable over SSH, even after a reboot" >&2
            return 1
        fi
    fi
    echo "VPN gateway is reachable"
}

# A host rebooting mid-check fails the playbook run, so repeat it until every host passes.
check_windows() {
    local inventory="$1" end=$((SECONDS + WINDOWS_TIMEOUT)) playbook
    playbook="$(dirname "$(realpath "$0")")/windows-ready.yml"
    echo "Waiting for the Windows hosts to finish their first boot..."
    until ANSIBLE_CONFIG=ansible.cfg uv run ansible-playbook -i "$inventory" --forks 20 "$playbook"; do
        if [ "$SECONDS" -ge "$end" ]; then
            echo "ERROR: Windows hosts not ready after ${WINDOWS_TIMEOUT}s, see the failed hosts above" >&2
            return 1
        fi
        echo "Not all Windows hosts are ready (rebooting?), checking again"
        sleep "$CHECK_INTERVAL"
    done
}

case "${1:-}" in
    gateway) shift; check_gateway "$@" ;;
    windows) shift; check_windows "$@" ;;
    *) echo "usage: $0 gateway|windows ..." >&2; exit 2 ;;
esac
