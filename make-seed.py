#!/usr/bin/env python3
"""The image build's cloud-init disk: `make-seed.py SEED NONCE` writes it and prints the runner's version.

The disk installs `guest/` and runs `provision.sh` on the latest release of GitHub's runner, which GitHub requires:
it refuses a runner that is too old."""
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request

LIB = os.path.dirname(os.path.abspath(__file__))


def runner_release():
    request = urllib.request.Request(
        "https://api.github.com/repos/actions/runner/releases/latest", headers={"User-Agent": "gh-runner-image"}
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        release = json.load(response)
    version = release["tag_name"].lstrip("v")
    name = f"actions-runner-linux-x64-{version}.tar.gz"
    digest = next((a.get("digest") or "" for a in release["assets"] if a["name"] == name), "")
    found = re.fullmatch(r"sha256:([0-9a-f]{64})", digest) or re.search(
        r"BEGIN SHA linux-x64 -->([0-9a-f]{64})<", release.get("body") or ""
    )
    if not re.fullmatch(r"[0-9.]+", version) or not found:
        sys.exit("no checksum for the runner's latest release")
    return version, found.group(1)


def guest(name, path, mode):
    content = base64.b64encode(open(f"{LIB}/guest/{name}", "rb").read()).decode()
    return {"path": path, "permissions": mode, "encoding": "b64", "content": content}


version, sha = runner_release()
# The build succeeded when the console shows the word with the host's nonce (build-image.sh).
nonce = sys.argv[2]
if not re.fullmatch(r"[0-9a-f]{32}", nonce):
    sys.exit("the nonce is 32 hex digits")
done = "/root/provision.sh %s %s > /dev/console 2>&1 && echo GH-IMAGE-OK-%s > /dev/console"
user_data = {
    "write_files": [
        guest("provision.sh", "/root/provision.sh", "0755"),
        guest("gh-job", "/usr/local/sbin/gh-job", "0755"),
        guest("gh-selftest", "/usr/local/sbin/gh-selftest", "0755"),
        guest("gh-job.service", "/etc/systemd/system/gh-job.service", "0644"),
    ],
    "runcmd": [["sh", "-c", done % (version, sha, nonce)]],
    "power_state": {"mode": "poweroff", "delay": "now", "condition": True},
}
# The build's VM has its own link and address, apart from a job's.
network = {
    "version": 2,
    "ethernets": {
        "nic": {
            "match": {"name": "en*"},
            "addresses": ["172.31.250.6/30"],
            "routes": [{"to": "default", "via": "172.31.250.5"}],
            "nameservers": {"addresses": ["1.1.1.1", "9.9.9.9"]},
        }
    },
}
with tempfile.TemporaryDirectory() as folder:
    files = {
        "user-data": "#cloud-config\n" + json.dumps(user_data),
        "meta-data": json.dumps({"instance-id": f"gh-image-{version}-{os.getpid()}", "local-hostname": "runner"}),
        "network-config": json.dumps(network),
    }
    for name, text in files.items():
        with open(f"{folder}/{name}", "w") as file:
            file.write(text + "\n")
    subprocess.run(
        ["genisoimage", "-quiet", "-output", sys.argv[1], "-volid", "cidata", "-joliet", "-rock"]
        + [f"{folder}/{name}" for name in files],
        check=True,
    )
print(version)
