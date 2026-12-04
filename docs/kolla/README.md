# OpenStack All-in-One with Kolla-Ansible

**[Kolla]** This page is backend-specific. Generic setup of the wrapper: [../../README.md](../../README.md).

Single-host OpenStack (Kolla-Ansible `stable/2026.2`) on Ubuntu 24.04 as the backend for CAVE.
Based on the [Kolla-Ansible quickstart](https://docs.openstack.org/kolla-ansible/latest/user/quickstart.html).

## Network layout

| Interface | Address | Purpose |
|---|---|---|
| `kolla0` (bridge, no NIC) | `10.10.10.10/24`, VIP `10.10.10.250` | management network; APIs and Horizon only reachable from the host |
| `veth1` | – | `neutron_external_interface` (no second NIC needed) |
| `veth0` | `10.20.20.1/24` | gateway of the external network, NAT to the internet |

## Requirements

- Ubuntu 24.04 (the only Ubuntu release Kolla-Ansible 2026.2 supports)
- A normal user with passwordless sudo (needed by Ansible)
- Nested virtualization: `ls /dev/kvm` must exist, otherwise see step 4

Run long commands (step 5) in `tmux` so an SSH disconnect does not kill them.

## 1. System packages

```bash
sudo apt update
sudo apt install -y git python3-dev python3-venv python3-apt gcc libffi-dev libssl-dev \
  libdbus-1-dev libdbus-glib-1-dev libglib2.0-dev pkg-config
```

## 2. Kolla-Ansible

```bash
python3 -m venv ~/kolla-venv
source ~/kolla-venv/bin/activate
pip install -U pip
pip install git+https://opendev.org/openstack/kolla-ansible@stable/2026.2
pip install -U 'docker>=7.1.0' dbus-python

# Ansible package_facts needs python3-apt from the system
sed -i 's/include-system-site-packages = false/include-system-site-packages = true/' ~/kolla-venv/pyvenv.cfg

sudo mkdir -p /etc/kolla && sudo chown $USER:$USER /etc/kolla
cp -r ~/kolla-venv/share/kolla-ansible/etc_examples/kolla/* /etc/kolla
mkdir -p ~/kolla && cd ~/kolla
cp ~/kolla-venv/share/kolla-ansible/ansible/inventory/all-in-one .
kolla-ansible install-deps
kolla-genpwd
```

For a newer release, replace `2026.2` here and in step 6.

The Docker SDK must be installed in the venv. Otherwise the old Ubuntu package `python3-docker` is used
(system site packages), and `prechecks` fails with `Not supported URL scheme http+docker`.

## 3. Host network

Copy [network.sh](network.sh) to the host and install it:

```bash
sudo sh network.sh install
sudo sh network.sh status
```

This creates the interfaces above, IP forwarding and NAT for `10.20.20.0/24`. Two systemd units restore it at boot:
`kolla-net.service` (before Docker) and `kolla-net-fw.service` (after Docker, allows `veth0` in `DOCKER-USER`).

## 4. Configuration

```bash
cp /etc/kolla/globals.yml /etc/kolla/globals.yml.orig
```

Set in `/etc/kolla/globals.yml`:

```yaml
kolla_base_distro: "debian"
network_interface: "kolla0"
neutron_external_interface: "veth1"
kolla_internal_vip_address: "10.10.10.250"

# Keep Docker's default bridge, NAT and IP forwarding (CAVE runs in Docker)
docker_disable_default_iptables_rules: "no"
docker_disable_default_network: "no"
docker_disable_ip_forward: "no"

# Only without /dev/kvm (slow)
# nova_compute_virt_type: "qemu"
```

**Overcommit (optional):** Nova's defaults are CPU 4× and RAM 1× (no RAM overcommit). To allow more,
e.g. RAM 1.5×:

```bash
mkdir -p /etc/kolla/config
cat > /etc/kolla/config/nova.conf <<'EOF'
[DEFAULT]
cpu_allocation_ratio = 4.0
ram_allocation_ratio = 1.5
EOF
```

Applied by `deploy` in step 5; to change it later: `kolla-ansible reconfigure -i ./all-in-one --tags nova`.
Deleting the file does not restore the defaults; set `4.0` and `1.0` explicitly instead.
RAM overcommit only works as long as the VMs do not use all their RAM at once; otherwise the kernel's OOM
killer stops VMs. Swap on the host lowers that risk.

## 5. Deploy

```bash
cd ~/kolla && source ~/kolla-venv/bin/activate
kolla-ansible bootstrap-servers -i ./all-in-one
sudo systemctl restart kolla-net-fw.service
kolla-ansible prechecks -i ./all-in-one
kolla-ansible deploy -i ./all-in-one
sudo udevadm control --reload && sudo udevadm trigger /dev/kvm
```

- `bootstrap-servers` installs Docker. Afterwards `/etc/docker/daemon.json` must not contain
  `"bridge": "none"`, `"iptables": false` or `"ip-forward": false`.
- `deploy` installs the udev rule `99-kolla-kvm.rules` (`/dev/kvm` for the `nova_libvirt` group) but does not
  apply it until the next reboot; `udevadm trigger` applies it now. Without it VMs fail with
  `Could not access KVM kernel module`.
- Expected: `failed=0`, all containers `healthy` (`sudo docker ps`).

## 6. Post-deploy

```bash
kolla-ansible post-deploy -i ./all-in-one
mkdir -p ~/.config/openstack && cp /etc/kolla/clouds.yaml ~/.config/openstack/
pip install python-openstackclient -c https://releases.openstack.org/constraints/upper/2026.2
export OS_CLOUD=kolla-admin
openstack service list
```

`post-deploy` also writes `/etc/kolla/admin-openrc.sh` for the host CLI. Credentials for the wrapper: see [Credentials for the wrapper](#credentials-for-the-wrapper).

## 7. External network

```bash
openstack network create --external --share \
  --provider-network-type flat --provider-physical-network physnet1 public1
openstack subnet create --network public1 --no-dhcp \
  --subnet-range 10.20.20.0/24 --gateway 10.20.20.1 \
  --allocation-pool start=10.20.20.100,end=10.20.20.199 public1-subnet
```

Use the network name CAVE expects if it differs from `public1`.

## 8. Quotas

The default quotas (10 instances, 20 vCPUs, 50 GB RAM) are too small for CAVE. Raise them for the project
CAVE deploys into (`OS_PROJECT_NAME` in `.env`, here `admin`):

```bash
PROJECT=admin
openstack quota set --instances 40 --cores 64 --ram 245760 $PROJECT    # RAM in MB (240 GB)
openstack quota set --networks -1 --subnets -1 --ports -1 --routers -1 \
  --floating-ips -1 --secgroups -1 --secgroup-rules -1 $PROJECT        # -1 = unlimited
openstack quota show $PROJECT
```

Quotas are only limits. The host must actually provide the resources, apart from Nova's overcommit
(default CPU 4×, RAM 1×; adjustable in step 4). The number of floating IPs is also limited by the pool in step 7 (100 addresses).

## 9. Smoke test (optional)

Boots a CirrOS VM with a floating IP to check compute, networking and NAT before setting up CAVE.

```bash
wget https://download.cirros-cloud.net/0.6.2/cirros-0.6.2-x86_64-disk.img
openstack image create --disk-format qcow2 --container-format bare \
  --file cirros-0.6.2-x86_64-disk.img test-cirros
openstack flavor create --vcpus 1 --ram 512 --disk 1 test.tiny

openstack network create test-net
openstack subnet create --network test-net --subnet-range 192.168.100.0/24 test-subnet
openstack router create test-router
openstack router set --external-gateway public1 test-router
openstack router add subnet test-router test-subnet

openstack security group create test-sg
openstack security group rule create --protocol icmp test-sg
openstack security group rule create --protocol tcp --dst-port 22 test-sg

openstack server create --image test-cirros --flavor test.tiny --network test-net \
  --security-group test-sg --wait test-vm
FIP=$(openstack floating ip create public1 -f value -c floating_ip_address)
openstack server add floating ip test-vm $FIP
```

| Check | Command | Expected |
|---|---|---|
| VM running | `openstack server list` | `test-vm` ACTIVE |
| Boot / metadata | `openstack console log show test-vm` | login prompt, no metadata errors |
| Floating IP | `ping -c 3 $FIP` | replies |
| Internet from VM | `ssh cirros@$FIP` (password `gocubsgo`), then `ping -c 3 1.1.1.1` | replies |

Clean up:

```bash
openstack server delete --wait test-vm
openstack floating ip delete $FIP
openstack router remove subnet test-router test-subnet
openstack router delete test-router
openstack network delete test-net
openstack security group delete test-sg
openstack flavor delete test.tiny
openstack image delete test-cirros
rm cirros-0.6.2-x86_64-disk.img
```

## Access

- **Horizon:** http://10.10.10.250 (from another machine: `ssh -L 8080:10.10.10.250:80 <user>@<host>`)
- **Login:** `admin`, password: `grep keystone_admin_password /etc/kolla/passwords.yml`
- **CLI:** `source ~/kolla-venv/bin/activate && export OS_CLOUD=kolla-admin`

### Credentials for the wrapper

Set in `.env` (same values as `/etc/kolla/admin-openrc.sh`, see the main [README](../../README.md#2-configuration)):

```
OS_AUTH_URL=http://10.10.10.250:5000
OS_USERNAME=admin
OS_PASSWORD=<keystone_admin_password from /etc/kolla/passwords.yml>
OS_PROJECT_NAME=admin
OS_USER_DOMAIN_NAME=Default
OS_PROJECT_DOMAIN_NAME=Default
OS_REGION_NAME=RegionOne
OS_IDENTITY_API_VERSION=3
OS_INTERFACE=internal
```

CAVE uses the user and project set here; `admin` is just the simplest choice. With your own project and
user, raise the quotas for that project (step 8). `init-flavors.sh` needs admin rights to create the public
flavors, so run it once as `admin` or create the flavors beforehand.

The VIP is reachable from the `cave` container on the same host, not from other machines.

## CAVE

Set in CAVE's `.env`:

```
CAVE_PUBLIC_IP=<see below>
```

`CAVE_HOST_IP` can stay unset: the VIP from `OS_AUTH_URL` is used for SSH. `OS_NAT_SUBNET`, `OS_EXTERNAL_IF`
and `OS_BRIDGE_IF` are not needed: only `host-init.sh network` uses them, which is skipped on Kolla.

**`CAVE_PUBLIC_IP`** depends on where the VM sits:

- **VM directly reachable:** the VM's IP.
- **VM behind NAT** (hypervisor NAT, cloud floating IP): the external IP, with UDP
  `CAVE_PUBLIC_VPN_PORT` (default 51800) forwarded to the VM.
- **Tests only from the host:** `CAVE_ACCESS_MODE=direct` or `--no-public`.

### Host setup

Run `sudo ./scripts/host-init.sh deploy-user` (see [host-init.sh](../../scripts/host-init.sh)); `network` is skipped automatically:

- `network.sh` already sets up NAT and forwarding.
- `netfilter-persistent save` would persist stale Docker/Neutron rules.

`fix_ovn_metadata.sh` and `ovmf-snap.sh` are MicroStack-only and not needed (Kolla uses Open vSwitch, not OVN).

`CAVE_ACCESS_MODE=direct` skips the host steps; clients outside cannot reach the gateway's floating IP then.

### Windows VMs: OVMF

No fix needed: the `nova_libvirt` image installs Debian trixie's `ovmf`, which ships only the 4M firmware the
Windows images are built with. To check a running VM:
`sudo docker exec nova_libvirt virsh dumpxml <instance> | grep loader` (expected: `OVMF_CODE_4M...`).

### Floating IP range

Auto-detected from the external subnet (`10.20.20.0/24` here). Override with `CAVE_FLOATING_IP_RANGE`.

## Maintenance

- **Configuration change:** edit `/etc/kolla/globals.yml`, then `kolla-ansible reconfigure -i ~/kolla/all-in-one`
- **Logs:** `/var/log/kolla/` or `sudo docker logs <container>`
- **Uninstall:** `kolla-ansible destroy -i ~/kolla/all-in-one --yes-i-really-really-mean-it --include-images`,
  then `sudo sh network.sh uninstall` (removes interfaces, rules, systemd units and the installed script)
