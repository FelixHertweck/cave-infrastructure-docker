#!/usr/bin/env bash
# In the container: deploy-checks.sh against stub ssh and openstack commands and a stub WinRM library.
set -uo pipefail
. /tests/lib.sh

CHECKS=/cave/deploy-checks.sh
STUB=$(mktemp -d)
export STUB CHECK_INTERVAL=0 GATEWAY_TIMEOUT=0

# ssh fails as often as $STUB/ssh.fails says; every call is logged
cat > "$STUB/ssh" <<'EOF'
#!/bin/bash
echo "ssh $*" >> "$STUB/log"
n=$(cat "$STUB/ssh.fails")
[ "$n" -eq 0 ] && exit 0
echo $((n - 1)) > "$STUB/ssh.fails"
exit 1
EOF
cat > "$STUB/openstack" <<'EOF'
#!/bin/bash
echo "openstack $*" >> "$STUB/log"
EOF
chmod +x "$STUB"/*
OLD_PATH=$PATH

# run FAILURES CMD...: the first FAILURES calls of ssh fail; sets RC and LOG
run() {
    echo "$1" > "$STUB/ssh.fails"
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
# Stub WinRM: each host answers with its comma-separated ansible_password entries, the last one forever
mkdir -p "$STUB/py/winrm"
cat > "$STUB/py/winrm/exceptions.py" <<'EOF'
class InvalidCredentialsError(Exception):
    pass
class WinRMOperationTimeoutError(Exception):
    pass
EOF
cat > "$STUB/py/winrm/__init__.py" <<'EOF'
from types import SimpleNamespace
from .exceptions import InvalidCredentialsError
calls = {}
class Session:
    def __init__(self, url, auth, **kwargs):
        self.url, self.answers = url, auth[1].split(",")
    def run_ps(self, script):
        assert "cloudbase-init" in script
        n = calls[self.url] = calls.get(self.url, -1) + 1
        answer = self.answers[min(n, len(self.answers) - 1)]
        if answer == "down":
            raise ConnectionError
        if answer == "denied":
            raise InvalidCredentialsError
        return SimpleNamespace(std_out=answer.encode())
EOF
cd /cave/backend || exit 1
# windows TIMEOUT ANSWERS...: one host per ANSWERS; sets RC and OUT
windows() {
    local timeout=$1 i=0 answers
    shift
    printf '[windows:vars]\nansible_port=5985\n[windows]\n[windows:children]\nlab\n[lab]\n' > "$STUB/inventory.ini"
    for answers in "$@"; do
        i=$((i + 1))
        echo "192.0.2.$i ansible_user=admin ansible_password='$answers'" >> "$STUB/inventory.ini"
    done
    OUT=$(PYTHONPATH="$STUB/py" CHECK_INTERVAL=0.1 LOGIN_INTERVAL=0.1 WINDOWS_TIMEOUT=$timeout \
        timeout 60 "$CHECKS" windows "$STUB/inventory.ini" 2>&1)
    RC=$?
}
windows 30 READY "down,WAIT: reboot pending,down,READY"
check "all ready: succeeds" test "$RC" -eq 0
check "counts the ready hosts" contains "$OUT" "(2/2)"
check "first boot reported" contains "$OUT" "booting"
check "reason reported" contains "$OUT" "reboot pending"
check "reboot reported" contains "$OUT" "rebooting"
check "no error for a reboot" not contains "$OUT" "ERROR"
windows 30 "denied,READY"
check "single rejected login: succeeds" test "$RC" -eq 0
windows 30 READY denied
check "login always rejected: fails" test "$RC" -eq 1
check "names the host and reason" contains "$OUT" "192.0.2.2       login as admin rejected"
windows 2 READY "WAIT: Windows setup"
check "never ready: fails" test "$RC" -eq 1
check "names the last state" contains "$OUT" "192.0.2.2       Windows setup"
windows 30
check "no Windows hosts: succeeds" test "$RC" -eq 0
check "real WinRM library available" uv run python -c "import winrm"

section "Ansible SSH retries"
# Stub ssh: the first connection times out, like an idle VM does
cat > "$STUB/flaky-ssh" <<'EOF'
#!/bin/bash
echo x >> "$STUB/flaky"
[ "$(wc -l < "$STUB/flaky")" -gt 1 ] && { echo ok; exit 0; }
echo "Connection timed out during banner exchange" >&2
exit 255
EOF
chmod +x "$STUB/flaky-ssh"
# flaky_raw: run a command on a host behind the stub
flaky_raw() {
    rm -f "$STUB/flaky"
    uv run ansible all -i "192.0.2.1," -m raw -a true -e "ansible_ssh_executable=$STUB/flaky-ssh" >/dev/null 2>&1
}
check "without retries: first timeout is fatal" not flaky_raw
eval "$(grep '^export ANSIBLE_SSH_RETRIES=' /cave/deploy-wrapper.sh)"
check "with the wrapper's setting: retried" flaky_raw

finish
