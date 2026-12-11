#!/bin/sh
# Installs or updates the runner (README.md): `./setup.sh` as root, from this directory. Safe to run again, also
# under a running job: it restarts nothing.
set -eu
cd "$(dirname "$0")"
lib=/usr/local/lib/gh-runner state=/var/lib/gh-runner

# needrestart would restart the host's own services after an install.
apt-get update -q
NEEDRESTART_SUSPEND=1 DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    conntrack genisoimage gpgv qemu-system-x86 qemu-utils ubuntu-keyring xfsprogs
# One account for a job's VM, another for the image build's: neither can touch the other's files or network link.
# net-up.sh makes the account of each slot after the first.
for user in ghrunner ghbuild; do
    id "$user" > /dev/null 2>&1 || useradd --system --home-dir /nonexistent --shell /usr/sbin/nologin "$user"
done

install -d "$lib" "$lib/guest" "$state" "$state/cache" "$state/store"
install -d -m 700 /etc/gh-runner /var/log/gh-runner
install -m 755 gh-runner-supervisor run-vm.sh qemu.sh net-up.sh net-down.sh build-image.sh make-seed.py "$lib/"
install -m 644 firewall.nft firewall-link.nft "$lib/"
install -m 644 guest/* "$lib/guest/"
install -m 644 gh-runner.service gh-runner-net.service gh-runner-image.service gh-runner-image.timer \
    /etc/systemd/system/
systemctl daemon-reload

systemctl enable -q gh-runner-net.service gh-runner.service
systemctl start gh-runner-net.service
"$lib/net-up.sh"
systemctl enable -q --now gh-runner-image.timer
# A new image when there is none, or when what it is made of changed. The next VM starts from it.
if [ ! -e "$state/base.qcow2" ] || [ "$(cat guest/* make-seed.py | sha256sum)" != "$(cat "$state/image-sources" 2> /dev/null)" ]; then
    "$lib/build-image.sh"
fi
# Starts once /etc/gh-runner/token exists. A new supervisor is loaded by `systemctl restart gh-runner`, which ends
# a running job.
systemctl is-active -q gh-runner.service || systemctl start gh-runner.service
