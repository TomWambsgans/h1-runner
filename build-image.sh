#!/bin/sh
# Builds the job image (README.md) beside the one in use, then makes it current: the next VM starts from it.
# The build's VM has its own user, folder and network link: a job's VM reaches none of them.
set -eu
lib=/usr/local/lib/gh-runner state=/var/lib/gh-runner build=/var/lib/gh-runner/store/build
exec 8> /run/gh-runner-image.lock
flock -n 8 || { echo "an image build is running" >&2; exit 1; }
mountpoint -q "$state/store" || { echo "the store is not mounted: start gh-runner-net" >&2; exit 1; }
[ "$(df --output=avail -B1G "$state" | tail -1)" -ge 12 ] || { echo "under 12 GiB free for an image" >&2; exit 1; }

# Ubuntu's cloud image, by its signed checksum.
img=noble-server-cloudimg-amd64.img url=https://cloud-images.ubuntu.com/noble/current
cd "$state/cache"
curl -fsSL --max-time 120 -o SHA256SUMS "$url/SHA256SUMS"
curl -fsSL --max-time 120 -o SHA256SUMS.gpg "$url/SHA256SUMS.gpg"
gpgv -q --keyring /usr/share/keyrings/ubuntu-cloudimage-keyring.gpg SHA256SUMS.gpg SHA256SUMS 2> /dev/null
grep " \*$img\$" SHA256SUMS > "$img.sha256"
if ! sha256sum -c --status "$img.sha256" > /dev/null 2>&1; then
    curl -fsSL --max-time 1800 -o "$img" "$url/$img"
    sha256sum -c --quiet "$img.sha256"
fi

stamp=$(date -u +%Y%m%dT%H%M%SZ)
# Only this build's VM knows the word that marks its success.
nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
disk=$build/disk.qcow2 seed=$build/config console=$build/console.log
systemctl stop gh-runner-image-vm 2> /dev/null || true
rm -f "$disk" "$seed" "$console"
qemu-img convert -O qcow2 "$img" "$disk"
# More than the store holds: a job's swap file takes room in the VM's filesystem and none on the host until used.
qemu-img resize -q "$disk" 80G
version=$(python3 -I "$lib/make-seed.py" "$seed" "$nonce")
: > "$console"
chown ghbuild:ghbuild "$disk" "$console"
chown root:ghbuild "$seed"
chmod 600 "$disk" "$console"
chmod 640 "$seed"
off=0
"$lib/run-vm.sh" gh-runner-image-vm ghbuild ghr-tap1 52:54:00:67:68:02 4 8 40min "$build" && off=1
conntrack -D -s 172.31.250.6 > /dev/null 2>&1 || true
head -c 20000000 "$console" > "/var/log/gh-runner/image-$stamp.log"
# The VM powered off by itself, after its provisioning said the word.
if [ "$off" = 1 ] && grep -qF "GH-IMAGE-OK-$nonce" "$console"; then
    base=$state/base-$stamp.qcow2
    qemu-img convert -f qcow2 -O qcow2 "$disk" "$base.tmp"
    chmod 644 "$base.tmp"
    mv "$base.tmp" "$base"
    ln -sfn "$base" "$state/base.qcow2.new"
    mv -T "$state/base.qcow2.new" "$state/base.qcow2"
    rm -f "$disk" "$seed" "$console"
    cat "$lib"/guest/* "$lib/make-seed.py" | sha256sum > "$state/image-sources"
    echo "image $stamp, runner $version"
else
    rm -f "$disk" "$seed" "$console"
    echo "the image build failed: /var/log/gh-runner/image-$stamp.log" >&2
    exit 1
fi
