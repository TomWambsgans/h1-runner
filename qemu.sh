#!/bin/sh
# QEMU itself, inside run-vm.sh's unit, with the same arguments. The guest writes the console: its log is capped.
# No nested virtualization: it is KVM's largest surface, and no job needs it.
set -eu
tap=$3 mac=$4 vcpus=$5 mem=$6 dir=$8
# A job's VM has a cache disk (the supervisor's copy of the snapshot); the image build's has none.
cache=
if [ -e "$dir/cache.raw" ]; then
    cache="-drive file=$dir/cache.raw,if=none,id=cache,format=raw,cache=none,discard=unmap,werror=report
        -device virtio-blk-pci,drive=cache,serial=ghcache"
fi
qemu-system-x86_64 -name "$1" -machine q35,accel=kvm,vmport=off,sata=off,smbus=off,usb=off \
    -cpu host,svm=off -smp "$vcpus" -m "${mem}G" \
    -nodefaults -no-user-config -display none -serial stdio -no-reboot \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -drive "file=$dir/disk.qcow2,if=none,id=disk,format=qcow2,cache=none,discard=unmap,werror=report" \
    -device virtio-blk-pci,drive=disk,bootindex=0 \
    -drive "file=$dir/config,if=none,id=extra,format=raw,readonly=on" \
    -device virtio-blk-pci,drive=extra,serial=jitcfg $cache \
    -netdev "tap,id=net0,ifname=$tap,script=no,downscript=no" \
    -device "virtio-net-pci,netdev=net0,mac=$mac,romfile=" \
    -device virtio-rng-pci < /dev/null 2>&1 | { head -c 20000000; cat > /dev/null; } > "$dir/console.log"
