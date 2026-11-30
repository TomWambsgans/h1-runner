#!/bin/sh
# What the VMs run on (README.md): one routed tap per VM, the firewall, and a filesystem of fixed size that holds
# everything a VM writes and the snapshot of main's builds. Idempotent.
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

# XFS, whose reflinks make a job's cache disk an instant private copy of the snapshot. Only the snapshot (`cache/`)
# outlives a VM: a mount empties the rest.
new_store() {
    echo "gh-runner: a new store ($1): the build cache starts empty" >&2
    losetup -j "$state/store.img" 2> /dev/null | cut -d: -f1 | xargs -r losetup -d
    rm -f "$state/store.img"
    truncate -s 140G "$state/store.img"
    mkfs.xfs -q -m reflink=1 "$state/store.img"
}
attach() {
    chmod 600 "$state/store.img"
    dev=$(losetup --find --show --direct-io=on "$state/store.img")
    mount -o nodev,nosuid,noexec,discard "$dev" "$state/store"
}
if mountpoint -q "$state/store"; then
    # An older store stays until its last VM has ended: `systemctl restart gh-runner-net` replaces it.
    [ "$(findmnt -no FSTYPE "$state/store")" = xfs ] \
        || echo "gh-runner: the store is not XFS, so no build cache: restart gh-runner-net when no job runs" >&2
else
    losetup -j "$state/store.img" 2> /dev/null | cut -d: -f1 | xargs -r losetup -d
    [ "$(blkid -o value -s TYPE "$state/store.img" 2> /dev/null)" = xfs ] || new_store "none yet, or not XFS"
    attach || { new_store "the old one does not mount"; attach; }
    rm -rf "$state/store/job" "$state/store/build"
    install -d "$state/store/job" "$state/store/build"
    install -d -m 700 "$state/store/cache"
fi
