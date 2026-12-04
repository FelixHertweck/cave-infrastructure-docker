#!/bin/sh
# network.sh - host networking for a Kolla-Ansible all-in-one deployment (+ CAVE) on a single-NIC VM
#
#   kolla0 (bridge, 10.10.10.10/24)   internal management network, not attached to any NIC
#                                     -> OpenStack APIs/Horizon are only reachable from the host
#   veth0 <-> veth1                   virtual "external" network for Neutron (replaces a second NIC)
#     veth1                           neutron_external_interface (Kolla attaches it to br-ex)
#     veth0 (10.20.20.1/24)           gateway of the external network on the host
#   NAT 10.20.20.0/24                 floating IPs / router gateways get internet access
#   DOCKER-USER ACCEPT veth0          Docker sets the FORWARD policy to DROP
#
# See README.md (step 3).
#
# Usage (as root):
#   sudo ./network.sh install   install script, systemd units and sysctl, then start
#   sudo ./network.sh up        interfaces, IPs, forwarding, NAT (runs at boot before Docker)
#   sudo ./network.sh fw        DOCKER-USER rules (runs at boot after Docker)
#   sudo ./network.sh down      remove interfaces and rules (systemd units stay installed)
#   sudo ./network.sh uninstall down + remove systemd units, sysctl file and installed script
#        ./network.sh status    show current state

set -eu

# --- Configuration --------------------------------------------------------------------------------
MGMT_BR="kolla0"
MGMT_IP="10.10.10.10/24"                 # network_interface; the VIP 10.10.10.250 lives here too

EXT_HOST_IF="veth0"
EXT_NEUTRON_IF="veth1"                   # neutron_external_interface
EXT_GW_IP="10.20.20.1/24"                # external network gateway (subnet: README step 7)
EXT_NET="10.20.20.0/24"

INSTALL_PATH="/usr/local/sbin/kolla-net.sh"

# Skip bridged traffic (Neutron qbr*), otherwise floating IP traffic to VMs gets masqueraded
NAT_RULE="-s $EXT_NET ! -d $EXT_NET -m physdev ! --physdev-is-bridged -j MASQUERADE"
NAT_RULE_OLD="-s $EXT_NET ! -d $EXT_NET -j MASQUERADE"
# --------------------------------------------------------------------------------------------------

log() { echo "[network.sh] $*"; }
die() { echo "[network.sh] ERROR: $*" >&2; exit 1; }

need_root() { [ "$(id -u)" -eq 0 ] || die "must be run as root (sudo)"; }

# Uplink NIC, only used for informational output (NAT does not depend on it)
uplink_if() {
    ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'
}

# Idempotent iptables helpers
ipt_add() {   # ipt_add <table> <A|I> <chain> <rule...>
    t="$1"; mode="$2"; chain="$3"; shift 3
    iptables -t "$t" -C "$chain" "$@" 2>/dev/null || iptables -t "$t" "-$mode" "$chain" "$@"
}
ipt_del() {   # ipt_del <table> <chain> <rule...>
    t="$1"; chain="$2"; shift 2
    while iptables -t "$t" -C "$chain" "$@" 2>/dev/null; do iptables -t "$t" -D "$chain" "$@"; done
}

cmd_up() {
    need_root

    # The dummy port gives the bridge carrier, otherwise it stays in state DOWN
    ip link show "$MGMT_BR" >/dev/null 2>&1 || ip link add "$MGMT_BR" type bridge
    ip link show "${MGMT_BR}-dummy" >/dev/null 2>&1 || ip link add "${MGMT_BR}-dummy" type dummy
    ip link set "${MGMT_BR}-dummy" master "$MGMT_BR" up
    ip addr replace "$MGMT_IP" dev "$MGMT_BR"
    ip link set "$MGMT_BR" up

    ip link show "$EXT_HOST_IF" >/dev/null 2>&1 || ip link add "$EXT_HOST_IF" type veth peer name "$EXT_NEUTRON_IF"
    ip addr replace "$EXT_GW_IP" dev "$EXT_HOST_IF"
    ip link set "$EXT_HOST_IF" up
    ip link set "$EXT_NEUTRON_IF" up

    # No "-o <nic>": works without a default route at boot and survives NIC renames
    sysctl -q -w net.ipv4.ip_forward=1
    ipt_del nat POSTROUTING $NAT_RULE_OLD
    ipt_add nat A POSTROUTING $NAT_RULE

    log "up: $MGMT_BR=$MGMT_IP, $EXT_HOST_IF=$EXT_GW_IP, NAT for $EXT_NET"
}

cmd_fw() {
    need_root
    # DOCKER-USER only exists once Docker has started
    i=0
    until iptables -n -L DOCKER-USER >/dev/null 2>&1; do
        i=$((i + 1)); [ "$i" -ge 30 ] && { log "fw: no DOCKER-USER chain (Docker not running?), skipped"; return 0; }
        sleep 1
    done
    ipt_add filter I DOCKER-USER -i "$EXT_HOST_IF" -j ACCEPT
    ipt_add filter I DOCKER-USER -o "$EXT_HOST_IF" -j ACCEPT
    log "fw: forwarding via $EXT_HOST_IF allowed in DOCKER-USER"
}

cmd_down() {
    need_root
    ipt_del filter DOCKER-USER -i "$EXT_HOST_IF" -j ACCEPT 2>/dev/null || true
    ipt_del filter DOCKER-USER -o "$EXT_HOST_IF" -j ACCEPT 2>/dev/null || true
    ipt_del nat POSTROUTING $NAT_RULE || true
    ipt_del nat POSTROUTING $NAT_RULE_OLD || true
    ip link del "$EXT_HOST_IF" 2>/dev/null || true          # also removes the peer veth1
    ip link del "${MGMT_BR}-dummy" 2>/dev/null || true
    ip link del "$MGMT_BR" 2>/dev/null || true
    log "down: interfaces and rules removed (ip_forward left enabled)"
}

cmd_uninstall() {
    need_root
    systemctl disable --now kolla-net-fw.service kolla-net.service 2>/dev/null || true
    cmd_down
    rm -f /etc/systemd/system/kolla-net.service /etc/systemd/system/kolla-net-fw.service \
          /etc/sysctl.d/99-kolla-net.conf "$INSTALL_PATH"
    systemctl daemon-reload
    log "uninstall: done"
}

cmd_install() {
    need_root
    src="$(readlink -f "$0")"
    if [ "$src" != "$INSTALL_PATH" ]; then
        tr -d '\r' < "$src" > "$INSTALL_PATH"                # strip CRLF in case it was edited on Windows
    fi
    chmod 755 "$INSTALL_PATH"

    cat > /etc/systemd/system/kolla-net.service <<EOF
[Unit]
Description=Kolla network: kolla0, veth0/veth1, NAT
After=network.target
Before=docker.service

[Service]
Type=oneshot
ExecStart=$INSTALL_PATH up
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

    cat > /etc/systemd/system/kolla-net-fw.service <<EOF
[Unit]
Description=Kolla network: DOCKER-USER rules for veth0
After=docker.service kolla-net.service
Requires=kolla-net.service
PartOf=docker.service

[Service]
Type=oneshot
ExecStart=$INSTALL_PATH fw
RemainAfterExit=yes

[Install]
WantedBy=docker.service
EOF

    echo "net.ipv4.ip_forward = 1" > /etc/sysctl.d/99-kolla-net.conf

    systemctl daemon-reload
    systemctl enable kolla-net.service kolla-net-fw.service
    systemctl restart kolla-net.service
    if systemctl is-active -q docker.service; then systemctl restart kolla-net-fw.service; fi

    log "install: done"
}

cmd_status() {
    echo "Uplink NIC: $(uplink_if || true)"
    echo "--- Interfaces"
    ip -br addr show "$MGMT_BR" 2>/dev/null || echo "$MGMT_BR missing"
    ip -br addr show "$EXT_HOST_IF" 2>/dev/null || echo "$EXT_HOST_IF missing"
    ip -br link show "$EXT_NEUTRON_IF" 2>/dev/null || echo "$EXT_NEUTRON_IF missing"
    echo "--- ip_forward: $(cat /proc/sys/net/ipv4/ip_forward)"
    if [ "$(id -u)" -eq 0 ]; then
        echo "--- NAT"
        iptables -t nat -S POSTROUTING | grep -F "$EXT_NET" || echo "no NAT rule"
        echo "--- DOCKER-USER"
        iptables -S DOCKER-USER 2>/dev/null | grep -F "$EXT_HOST_IF" || echo "no rule (or Docker not running)"
    else
        echo "(iptables only visible with sudo)"
    fi
    echo "--- Services"
    systemctl is-active kolla-net.service kolla-net-fw.service 2>/dev/null || true
    echo "--- $(hostname) -> $(getent hosts "$(hostname)" | awk '{print $1}' | tr '\n' ' ')"
}

case "${1:-}" in
    up)      cmd_up ;;
    fw)      cmd_fw ;;
    down)    cmd_down ;;
    install) cmd_install ;;
    status)  cmd_status ;;
    uninstall) cmd_uninstall ;;
    *) echo "Usage: $0 {install|up|fw|down|uninstall|status}"; exit 1 ;;
esac
