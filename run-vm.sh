#!/bin/sh
# One VM, until it powers off or LIMIT passes: `run-vm.sh UNIT USER TAP MAC VCPUS MEM_GB LIMIT DIR [CPUS [SLACK_GB]]`.
# DIR holds `disk.qcow2`, `config` (a read-only disk with the serial `jitcfg`) and `console.log`.
# CPUS are the host's CPUs the VM runs on, and SLACK_GB is what QEMU may use on top of the VM's memory.
# QEMU runs as the unprivileged USER in a unit that sees only what is listed here: /usr, the images, and DIR.
set -eu
unit=$1 user=$2 mem=$6 limit=$7 dir=$8 cpus=${9:-2-7,10-15} slack=${10:-2}
exec systemd-run --quiet --wait --collect --unit "$unit" \
    -p User="$user" -p Group="$user" -p SupplementaryGroups=kvm \
    -p RuntimeMaxSec="$limit" -p AllowedCPUs="$cpus" -p CPUWeight=20 -p IOWeight=20 \
    -p MemoryMax="$((mem + slack))G" -p MemorySwapMax=0 -p TasksMax=512 -p LimitCORE=0 -p UMask=0077 \
    -p TemporaryFileSystem=/:ro -p MountAPIVFS=yes -p PrivateTmp=yes \
    -p BindReadOnlyPaths="/usr /bin /sbin /lib /lib64 /etc/ld.so.cache /var/lib/gh-runner" -p BindPaths="$dir" \
    -p DevicePolicy=closed -p DeviceAllow="/dev/kvm rw" -p DeviceAllow="/dev/net/tun rw" \
    -p ProtectProc=invisible -p ProcSubset=pid -p ProtectKernelTunables=yes -p ProtectKernelModules=yes \
    -p ProtectKernelLogs=yes -p ProtectControlGroups=yes -p ProtectClock=yes -p ProtectHostname=yes \
    -p NoNewPrivileges=yes -p CapabilityBoundingSet= -p RestrictAddressFamilies=AF_UNIX -p RestrictNamespaces=yes \
    -p RestrictSUIDSGID=yes -p LockPersonality=yes -p SystemCallArchitectures=native -p RemoveIPC=yes \
    /usr/local/lib/gh-runner/qemu.sh "$@"
