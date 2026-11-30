#!/bin/sh
# What the VMs run on (README.md): one routed tap per VM, the firewall, and a filesystem of fixed size that holds
# everything a VM writes. Idempotent.
set -eu
state=/var/lib/gh-runner
uplink=$(ip -4 route show default | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1)
[ -n "$uplink" ] || { echo "no default route" >&2; exit 1; }

tap() { # NAME USER ADDRESS
    ip link show "$1" > /dev/null 2>&1 || ip tuntap add dev "$1" mode tap user "$2"
    sysctl -q -w "net.ipv6.conf.$1.disable_ipv6=1"
    ip addr replace "$3" dev "$1"
    ip link set "$1" up
}
tap ghr-tap0 ghrunner 172.31.250.1/30
tap ghr-tap1 ghbuild 172.31.250.5/30
nft -D "uplink=$uplink" -f /usr/local/lib/gh-runner/firewall.nft
sysctl -q -w net.ipv4.ip_forward=1

# Formatted at every mount: nothing in it outlives a VM.
if ! mountpoint -q "$state/store"; then
    [ -e "$state/store.img" ] || truncate -s 60G "$state/store.img"
    chmod 600 "$state/store.img"
    losetup -j "$state/store.img" | cut -d: -f1 | xargs -r losetup -d
    mkfs.ext4 -q -F -m 0 "$state/store.img"
    dev=$(losetup --find --show --direct-io=on "$state/store.img")
    mount -o nodev,nosuid,noexec,discard "$dev" "$state/store"
    install -d "$state/store/job" "$state/store/build"
fi
