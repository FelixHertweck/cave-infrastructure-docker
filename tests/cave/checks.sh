#!/usr/bin/env bash
# In the container: deploy-checks.sh against stub ssh, openstack and uv commands.
set -uo pipefail
. /tests/lib.sh

CHECKS=/cave/deploy-checks.sh
STUB=$(mktemp -d)
export STUB CHECK_INTERVAL=0 GATEWAY_TIMEOUT=0 WINDOWS_TIMEOUT=30

# ssh and uv fail as often as $STUB/<name>.fails says; every call is logged
for cmd in ssh uv; do
    cat > "$STUB/$cmd" <<EOF
#!/bin/bash
echo "$cmd \$*" >> "\$STUB/log"
n=\$(cat "\$STUB/$cmd.fails")
[ "\$n" -eq 0 ] && exit 0
echo \$((n - 1)) > "\$STUB/$cmd.fails"
exit 1
EOF
done
cat > "$STUB/openstack" <<'EOF'
#!/bin/bash
echo "openstack $*" >> "$STUB/log"
EOF
chmod +x "$STUB"/*
OLD_PATH=$PATH

# run FAILURES CMD...: the first FAILURES calls of ssh/uv fail; sets RC and LOG
run() {
    echo "$1" | tee "$STUB/ssh.fails" > "$STUB/uv.fails"
    : > "$STUB/log"
    shift
    PATH="$STUB:$OLD_PATH" "$@" >/dev/null 2>&1
    RC=$?
    LOG=$(cat "$STUB/log")
}
REBOOT="openstack server reboot --hard --wait lab_vpn"

section "gateway"
run 0 "$CHECKS" gateway 192.0.2.1 lab_vpn -i key
check "reachable: succeeds" test "$RC" -eq 0
check "passes the ssh options" contains "$LOG" "-i key ubuntu@192.0.2.1 true"
check "reachable: no reboot" not contains "$LOG" "openstack"
run 1 "$CHECKS" gateway 192.0.2.1 lab_vpn -i key
check "unreachable: reboots and succeeds" test "$RC" -eq 0
check "reboots the gateway" contains "$LOG" "$REBOOT"
run 99 "$CHECKS" gateway 192.0.2.1 lab_vpn -i key
check "still unreachable: fails" test "$RC" -ne 0
check "reboots only once" test "$(grep -c openstack <<<"$LOG")" -eq 1

section "windows"
run 0 "$CHECKS" windows inventory.ini
check "ready: succeeds" test "$RC" -eq 0
check "ready: one run" test "$(wc -l <<<"$LOG")" -eq 1
run 2 "$CHECKS" windows inventory.ini
check "host reboots during the check: repeated" test "$RC" -eq 0
check "three runs" test "$(wc -l <<<"$LOG")" -eq 3
WINDOWS_TIMEOUT=0 run 99 "$CHECKS" windows inventory.ini
check "never ready: fails" test "$RC" -ne 0

section "windows-ready.yml"
printf '[windows]\n' > "$STUB/inventory.ini"
cd /cave/backend || exit 1
check "valid playbook" uv run ansible-playbook -i "$STUB/inventory.ini" --syntax-check /cave/windows-ready.yml
check "no Windows hosts: succeeds" uv run ansible-playbook -i "$STUB/inventory.ini" /cave/windows-ready.yml

finish
