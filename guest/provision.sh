#!/bin/sh
# Runs once, in the image build's VM (build-image.sh): Ubuntu's cloud image becomes the job image.
# `provision.sh RUNNER_VERSION RUNNER_SHA256`.
set -eux
version=$1 sha=$2
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get upgrade -y -q
apt-get install -y -q --no-install-recommends \
    build-essential ca-certificates clang cmake curl file git git-lfs gnupg jq lld netcat-openbsd pkg-config \
    libssl-dev python3 python3-pip python3-venv rsync time unzip wget xz-utils zip zstd

# The account GitHub's own runners use, with their passwordless sudo.
useradd --create-home --uid 1001 --shell /bin/bash runner
echo 'runner ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/runner
chmod 440 /etc/sudoers.d/runner
# Its systemd user session exists from boot, as on GitHub's runners: a job can make scopes (`systemd-run --user`).
loginctl enable-linger runner

install -d -o runner -g runner /opt/actions-runner
curl -fsSL -o /tmp/runner.tgz \
    "https://github.com/actions/runner/releases/download/v$version/actions-runner-linux-x64-$version.tar.gz"
echo "$sha  /tmp/runner.tgz" | sha256sum -c -
sudo -u runner tar -xzf /tmp/runner.tgz -C /opt/actions-runner
rm /tmp/runner.tgz
/opt/actions-runner/bin/installdependencies.sh

# A job VM takes the address of its link (net-up.sh) from its network card's: the card on link N is
# 52:54:00:67:68:(N + 1). Only one entry matches a VM's card; the metrics differ because netplan refuses the same
# default route twice. cloud-init, which set the build's, is off from now on.
{
    printf 'network:\n  version: 2\n  ethernets:\n'
    link=0
    while [ "$link" -lt 16 ]; do
        printf '    link%d:\n      match: { macaddress: "52:54:00:67:68:%02x" }\n' "$link" "$((link + 1))"
        printf '      addresses: [172.31.250.%d/30]\n' "$((4 * link + 2))"
        printf '      routes: [{ to: default, via: 172.31.250.%d, metric: %d }]\n' "$((4 * link + 1))" "$((link + 100))"
        printf '      nameservers: { addresses: [1.1.1.1, 9.9.9.9] }\n'
        link=$((link + 1))
    done
} > /etc/netplan/01-gh.yaml
chmod 600 /etc/netplan/01-gh.yaml
rm -f /etc/netplan/50-cloud-init.yaml
touch /etc/cloud/cloud-init.disabled

systemctl enable gh-job.service
# Nothing takes the package lock under a job, and nobody logs in.
systemctl disable ssh.service ssh.socket apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service || true
systemctl mask ssh.service ssh.socket apt-daily.service apt-daily-upgrade.service unattended-upgrades.service
apt-get clean
