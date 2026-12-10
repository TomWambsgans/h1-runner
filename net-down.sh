#!/bin/sh
# Undoes net-up.sh, the taps first: no VM is ever on the network without the firewall.
state=/var/lib/gh-runner
sysctl -q -w net.ipv4.ip_forward=0
for dev in $(ip -o link show | sed -n 's/^[0-9]*: \(ghr-tap[0-9]*\)[:@].*/\1/p'); do
    ip link delete "$dev" 2> /dev/null
done
nft delete table inet ghrunner 2> /dev/null
nft delete table ip ghrunner_nat 2> /dev/null
umount -q "$state/store" 2> /dev/null
losetup -j "$state/store.img" | cut -d: -f1 | xargs -r losetup -d
exit 0
