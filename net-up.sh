#!/bin/sh
# What the VMs run on (README.md): one routed tap per VM, the firewall, and a filesystem of fixed size that holds
# everything a VM writes and the snapshot of main's builds. Idempotent: the supervisor runs it as it starts, so a
# new `SLOTS` in /etc/gh-runner/config needs only `systemctl restart gh-runner`.
set -eu
lib=/usr/local/lib/gh-runner state=/var/lib/gh-runner
uplink=$(ip -4 route show default | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1)
[ -n "$uplink" ] || { echo "no default route" >&2; exit 1; }
slots=$(sed -n 's/^SLOTS=//p' /etc/gh-runner/config 2> /dev/null | tail -1)
slots=${slots:-1}
case $slots in *[!0-9]*) echo "SLOTS is a number" >&2; exit 1 ;; esac
[ "$slots" -ge 1 ] && [ "$slots" -le 15 ] || { echo "SLOTS is from 1 to 15" >&2; exit 1; }

# A link is a tap that only the account of its VM opens, the host's address on it, and firewall rules of its own.
# Link N holds 172.31.250.4N/30: the host has the first address, the VM the second.
rules=$(mktemp)
trap 'rm -f "$rules"' EXIT
cp "$lib/firewall.nft" "$rules"
link() { # NUMBER USER
    id "$2" > /dev/null 2>&1 || useradd --system --home-dir /nonexistent --shell /usr/sbin/nologin "$2"
    ip link show "ghr-tap$1" > /dev/null 2>&1 || ip tuntap add dev "ghr-tap$1" mode tap user "$2"
    sysctl -q -w "net.ipv6.conf.ghr-tap$1.disable_ipv6=1"
    ip addr replace "172.31.250.$((4 * $1 + 1))/30" dev "ghr-tap$1"
    ip link set "ghr-tap$1" up
    sed "s/@LINK@/$1/g; s/@ADDRESS@/172.31.250.$((4 * $1 + 2))/g" "$lib/firewall-link.nft" >> "$rules"
}
# Link 0 is the first slot's and link 1 the image build's, as when there was one slot. Slot N has link N + 1, the
# account `ghrunnerN` and the folder `store/jobN`.
link 0 ghrunner
link 1 ghbuild
folders="job build"
slot=1
while [ "$slot" -lt "$slots" ]; do
    link "$((slot + 1))" "ghrunner$slot"
    folders="$folders job$slot"
    slot=$((slot + 1))
done
nft -D "uplink=$uplink" -f "$rules"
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
    rm -rf "$state"/store/job* "$state/store/build"
fi
for folder in $folders; do install -d "$state/store/$folder"; done
install -d -m 700 "$state/store/cache"
