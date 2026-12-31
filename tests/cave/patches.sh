#!/usr/bin/env bash
# In the container: the wrappers' patches still apply to the backend scripts.
# Each patch warns itself when it no longer matches (sed_patch), so this only
# runs every patch once and fails on any warning.
set -uo pipefail
. /tests/lib.sh

# Functions only; main does not run when sourced
. /cave/deploy-wrapper.sh
. /cave/exterminate-wrapper.sh
set +eu

# Non-default values, so that every patch runs
export CAVE_HOST_IP=192.0.2.10 CAVE_HOST_SSH_USER=testuser CAVE_PUBLIC_IP=198.51.100.7
unset OS_AUTH_URL

# patched NAME FILE ERRFILE: checks the result of a patch function
patched() {
    check "$1: patched copy created" test -f "$2"
    check "$1: no warning or error" not grep -E 'WARNING|ERROR' "$3"
    check "$1: valid bash" bash -n "$2"
}

section "make_it_so.sh"
p=$(patch_script_if_needed 0 host 2>/tmp/err)
patched "host mode" "$p" /tmp/err
check "host mode: no 10.80.0.100 left" not grep -nF 10.80.0.100 "$p"
# line PATTERN: number of the first matching line
line() { grep -nE -m1 -- "$1" "$p" | cut -d: -f1; }
check "gateway check before the first use of the gateway" \
    test "$(line 'deploy-checks.sh gateway')" -lt "$(line 'scp .*GATEWAY_SSH_OPTS')"
check "Windows check after the inventory" test "$(line 'deploy-checks.sh windows')" -gt "$(line 'cat .*inventory.ini')"
check "Windows check before the playbooks" test "$(line 'deploy-checks.sh windows')" -lt "$(line 'ansible-playbook -i')"
rm -f "$p"
p=$(patch_script_if_needed 300 direct 2>/tmp/err)
patched "direct mode" "$p" /tmp/err
rm -f "$p"

section "exterminate.sh"
p=$(patch_exterminate_if_needed host 2>/tmp/err)
patched "host mode" "$p" /tmp/err
check "host mode: no 10.80.0.100 left" not grep -nF 10.80.0.100 "$p"
rm -f "$p"

# The options the wrappers pass must still exist
section "options used by the wrappers"
for opt in --lab-prefix --wg --floating-ip-range --public --public-vpn-port --skip-host-ssh; do
    check "make_it_so.sh $opt" has_opt /cave/backend/make_it_so.sh "$opt"
done
for opt in --hard --skip-host-ssh --ssh-key; do
    check "exterminate.sh $opt" has_opt /cave/backend/exterminate.sh "$opt"
done

finish
