#!/usr/bin/env bash
# In the container: tools and files the scripts rely on.
set -uo pipefail
. /tests/lib.sh

section "tools"
check "tofu runs" tofu version
check "packer runs" packer version
check "openstack CLI runs" openstack --version
check "docker CLI runs" docker --version
check "docker buildx runs" docker buildx version
check "typer importable" python -c "import typer"
# backend.parsing, not backend: /cave/backend would import as an empty namespace package
check "backend package imports" python -c "import backend.parsing"
for cmd in jq wg wg-quick openvpn nmcli ssh ssh-keygen git wget qemu-img unzip xz openssl; do
    check "$cmd installed" command -v "$cmd"
done
check "openvpn has cap_net_admin" sh -c "getcap /usr/sbin/openvpn | grep -q cap_net_admin"

# Syntax is checked by shellcheck (lint.yml); here only what the image build sets up
section "files"
for f in /entrypoint.sh /cave/main-menu.sh /cave/init-flavors.sh /cave/upload-windows-image.sh \
    /cave/pre-build-images.sh /cave/build-images.sh /cave/deploy-wrapper.sh \
    /cave/exterminate-wrapper.sh /cave/backend/make_it_so.sh /cave/backend/exterminate.sh \
    /cave/backend/configs/generate_openstack_config.sh; do
    check "$f executable" test -x "$f"
done
check "host-only scripts not in image" not test -e /cave/host-init.sh
# Submodules: a failed `git submodule update` leaves them empty
for sub in cave-images bsi-lab-infrastructure; do
    check "submodule $sub checked out" sh -c "[ -n \"\$(ls -A /cave/backend/submodule/$sub)\" ]"
done
check "backend dir writable" test -w /cave/backend

finish
