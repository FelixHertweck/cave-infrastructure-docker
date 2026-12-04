#!/usr/bin/env bash
# In the container: deploy/exterminate wrappers with --dry-run against a stub openstack CLI.
# Checks the make_it_so.sh/exterminate.sh command line they would run and that bad input fails.
set -uo pipefail
. /tests/lib.sh

# Stub openstack CLI: fixed answers for what setup_openstack_toml asks
mkdir -p /tmp/stub
cat > /tmp/stub/openstack <<'EOF'
#!/bin/bash
case "$*" in
    "keypair show"*) exit 0 ;;
    "network list --external -f value -c ID") echo net-0001 ;;
    "network list --external -f value -c Name") echo public ;;
    "subnet list"*) echo subnet-0001 ;;
    "subnet show"*) echo 10.20.20.0/24 ;;
    *) echo "openstack stub: unexpected call: $*" >&2; exit 1 ;;
esac
EOF
chmod +x /tmp/stub/openstack
export PATH="/tmp/stub:$PATH"

mkdir -p /home/cave/.ssh
rm -f /home/cave/.ssh/cave_test /home/cave/.ssh/cave_test.pub
ssh-keygen -q -t ed25519 -N "" -f /home/cave/.ssh/cave_test
export SSH_KEY_NAME=cave_test
unset OS_AUTH_URL LAB_PREFIX CAVE_ACCESS_MODE CAVE_HOST_IP CAVE_HOST_SSH_USER CAVE_PUBLIC_IP \
    CAVE_FLOATING_IP_RANGE CAVE_PUBLIC_VPN_PORT CAVE_WAIT_TIME

# run CMD...: answers "y" to the confirmation; sets RC, CMD (dry-run command line, spaces squeezed), LOG
run() {
    local out
    out=$(echo y | "$@" 2>/tmp/stderr)
    RC=$?
    CMD=$(tail -n1 <<<"$out" | tr -s ' ')
    LOG="$out
$(cat /tmp/stderr)"
}

# succeeds / fails: checks RC of the last run, shows its output if wrong
succeeds() { [ "$RC" -eq 0 ] || { printf 'exit %s\n%s\n' "$RC" "$LOG"; return 1; }; }
fails() { [ "$RC" -ne 0 ] || { printf 'exit 0\n%s\n' "$LOG"; return 1; }; }

DEPLOY=/cave/deploy-wrapper.sh
EXTERMINATE=/cave/exterminate-wrapper.sh
TOML=/cave/backend/configs/openstack.toml

# Any example config shipped with the backend (name does not matter)
configs=(/cave/backend/configs/*.json5)
CFG=$(basename "${configs[0]}" .json5)
section "example config"
check "found: $CFG" test -f "${configs[0]}"

section "deploy: host mode, public VPN"
run env CAVE_PUBLIC_IP=198.51.100.7 "$DEPLOY" "$CFG" --dry-run
check "succeeds" succeeds
check "patched make_it_so.sh" contains "$CMD" "/cave/backend/.make_it_so_"
check "config copy and SSH key" contains "$CMD" "/tmp/cave_configs/$CFG.json5 /home/cave/.ssh/cave_test"
check "lab prefix from config name" contains "$CMD" "--lab-prefix $CFG"
check "floating IP range from subnet" contains "$CMD" "--floating-ip-range 10.20.20.0/24"
check "public VPN" contains "$CMD" "--public --public-vpn-port 51800"
check "no --skip-host-ssh" not contains "$CMD" "--skip-host-ssh"
check "openstack.toml written" has "$TOML" 'public_network_id = "net-0001"'

section "deploy: direct mode, WireGuard, custom prefix"
run "$DEPLOY" "$CFG" --access direct --wg --lab-prefix mylab --dry-run
check "succeeds" succeeds
check "--skip-host-ssh" contains "$CMD" "--skip-host-ssh"
check "--wg" contains "$CMD" "--wg"
check "custom prefix" contains "$CMD" "--lab-prefix mylab"
check "no public VPN" not contains "$CMD" "--public"
check "no floating IP range" not contains "$CMD" "--floating-ip-range"

section "deploy: host mode, --no-public"
run "$DEPLOY" "$CFG" --no-public --dry-run
check "succeeds" succeeds
check "no public VPN" not contains "$CMD" "--public"

section "deploy: bad input fails"
run "$DEPLOY" "$CFG" --access foo --dry-run
check "invalid --access" fails
run "$DEPLOY" "$CFG" --bogus --dry-run
check "unknown option" fails
run "$DEPLOY" "$CFG" --dry-run
check "public VPN without CAVE_PUBLIC_IP" fails
run env CAVE_PUBLIC_IP=198.51.100.7 "$DEPLOY" "$CFG" --public-vpn-port 70000 --dry-run
check "VPN port out of range" fails
run env CAVE_FLOATING_IP_RANGE=bogus "$DEPLOY" "$CFG" --no-public --dry-run
check "invalid floating IP range" fails
run "$DEPLOY" nope --no-public --dry-run
check "unknown config" fails
run env SSH_KEY_NAME=missing "$DEPLOY" "$CFG" --no-public --dry-run
check "missing SSH key" fails
chmod 644 /home/cave/.ssh/cave_test
run "$DEPLOY" "$CFG" --no-public --dry-run
check "SSH key not 0600" fails
chmod 600 /home/cave/.ssh/cave_test

section "exterminate"
run "$EXTERMINATE" testlab --dry-run
check "host mode succeeds" succeeds
check "host mode: SSH key for iptables cleanup" contains "$CMD" \
    "/cave/backend/exterminate.sh testlab --ssh-key /home/cave/.ssh/cave_test"
run "$EXTERMINATE" testlab --access direct --hard --dry-run
check "direct mode succeeds" succeeds
check "direct mode: --hard --skip-host-ssh" contains "$CMD" "--hard --skip-host-ssh"
check "direct mode: no --ssh-key" not contains "$CMD" "--ssh-key"
run "$EXTERMINATE" testlab --access foo --dry-run
check "invalid --access fails" fails

finish
