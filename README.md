# h1 runner

A self-hosted GitHub Actions runner for `leanEthereum/leanVM` on h1 (`77.42.5.36`), the machine that also serves ots.golf. Every job runs in its own virtual machine, which is deleted when the job ends.

## How it works

- **`gh-runner-supervisor`** (systemd `gh-runner.service`, Python, root, on the host) asks GitHub for a just-in-time runner, valid for one job, and boots a VM that holds it. It asks GitHub every 30 seconds what the runner does, and ends the VM when the VM powers off, when GitHub says the job is over, or 6 h 30 after the job started. Then it deletes the VM's disk and starts the next. It never looks at a job.
- **The VM** (`run-vm.sh`, `qemu.sh`): QEMU with KVM, 12 vCPUs on CPUs 2-7 and 10-15 at low priority, 28 GiB, no nested virtualization. Its disk is a fresh copy-on-write layer over the image, 80 GiB in the VM. QEMU runs as the unprivileged user `ghrunner`, in a systemd unit whose filesystem holds only `/usr`, the images (read-only) and the VM's own folder: no `/etc`, `/root`, `/home`, `/srv`, `/run`.
- **In the VM** (`guest/gh-job`): the account `runner` (uid 1001, passwordless `sudo` and a systemd user session, as on GitHub's runners) runs GitHub's runner on the one-job configuration, then the VM powers off.
- **Network** (`net-up.sh`, `firewall.nft`, `firewall-link.nft`): each VM has a point-to-point link to the host and a fixed address. It reaches the web (TCP 80 and 443) and two public DNS resolvers, with at most 4096 connections, 200 new ones a second and 25 MB/s of upload. It reaches nothing on the host, no other VM, no private range, no other port (no SSH, no mail), and has no IPv6. The host's own services (22, 80, 443, loopback) stay out of connection tracking, so a VM cannot fill the table under them.
- **Disk** (`net-up.sh`): everything a VM writes is in a 140 GiB filesystem of its own (`/var/lib/gh-runner/store`, XFS), in folders that belong to root. No VM starts unless the host has room for that filesystem to fill, plus 6 GiB.
- **Build cache**: a job's VM has a second disk, mounted at `/cache`, where a workflow keeps what is slow to rebuild (leanVM's `lean.yml` keeps its Lake builds there). It is an instant private copy (an XFS reflink) of a snapshot, `store/cache/trusted.raw`. When the VM powers off, the supervisor asks GitHub what that runner ran: the copy becomes the snapshot only after a successful `lean-vm-formalization` job of `.github/workflows/lean.yml`, in a run a push to `main` of `leanEthereum/leanVM` started, on a commit that was lately `main`'s tip (`CACHE_REPO`, `CACHE_BRANCH`, `CACHE_WORKFLOW`, `CACHE_JOB` in the config). `journalctl -u gh-runner` says why a copy was not kept. Any other job's copy is deleted. The host never reads the disk's contents.
- **Slots** (`SLOTS` in the config, 1 unless set): the supervisor keeps that many VMs waiting, each for one job, so that many jobs run at once. A slot has its own folder (`store/job`, then `store/job1`, …), unit (`gh-runner-vm`, `gh-runner-vm1`, …), account (`ghrunner`, `ghrunner1`, …), network link and firewall limits: a VM that broke out of QEMU reads no other slot's disks and opens no other slot's link. All slots start from the same snapshot of the build cache. When the jobs of two slots may both leave their builds, the snapshot keeps those of the later workflow run, in whichever order they end. The slots share the host's CPUs (`CPUS`), each VM with the same weight; their memory adds up, and so does what they write to the store.
- **The image** (`build-image.sh`, weekly by `gh-runner-image.timer`): Ubuntu 24.04's cloud image, checked against Canonical's signed checksum, with build tools and the latest GitHub runner (`guest/provision.sh`). Its build VM has its own user (`ghbuild`), folder and network link, so it runs beside a job that can reach none of them. The next VM starts from the new image.
- An idle runner is replaced after 20 hours and after an image build, so it never runs outdated software.

## Install or update

From this folder, on your machine:

```sh
rsync -az --delete --exclude .git ./ h1:/root/h1-runner/
ssh h1 /root/h1-runner/setup.sh
```

`setup.sh` installs QEMU, the users `ghrunner` and `ghbuild`, the network, firewall and store (`gh-runner-net.service`), the scripts and units, and builds the image if there is none or if `guest/` changed. It restarts nothing, so it is safe under a running job. `systemctl restart gh-runner` loads a new supervisor and ends a running job; `systemctl restart gh-runner-net` does too, and remounts the store (needed once, when the store was made before the build cache: it is then made again as XFS).

The supervisor starts once it has a token:

```sh
ssh h1 'cat > /etc/gh-runner/token && chmod 600 /etc/gh-runner/token && systemctl restart gh-runner'
```

The token: a fine-grained token on the organization `leanEthereum` with the organization permission *Self-hosted runners*, read and write, and nothing else. The supervisor also reads the repository's public workflow runs with it, to decide what the build cache keeps. It creates and removes runners, and whoever steals it can register a runner that receives h1's jobs. It expires: the runner then stops, and `journalctl -u gh-runner` says "GitHub gave no runner". The runner is in its own runner group, `h1` (id 7, `GROUP_ID=7` in the config), limited to the repository `leanVM` with public repositories allowed. The Default group holds other runners of the organization and stays as it is. The token itself can create such a group: `POST /orgs/leanEthereum/actions/runner-groups` with `visibility: selected`, `selected_repository_ids` and `allows_public_repositories: true`.

`/etc/gh-runner/config` (optional, `KEY=value` lines) overrides `SCOPE` (`orgs/leanEthereum`), `GROUP_ID` (the runner group, `1` unless set), `LABELS` (`self-hosted,linux,x64,h1`), `NAME`, `VCPUS`, `MEM_GB`, `CPUS` (the host's CPUs the VMs run on, `2-7,10-15`), `MEM_SLACK_GB` (what QEMU may use on top of a VM's memory, `2`) and `SLOTS`. `KEY_N=value` is the setting of slot N alone, the first being 0: `VCPUS_0=24`, `LABELS_0=self-hosted,linux,x64,h1,h1-large`. The runner of slot N is named `NAME-N-…`, the first slot's `NAME-…`. `systemctl restart gh-runner` applies a change, new slots included. `CACHE_REPO=` (empty) keeps no snapshot. `SCOPE=repos/leanEthereum/leanVM` makes a repository runner, but its token needs *Administration*, which also deletes the repository and changes its settings: do not put that one on h1.

## Using it in a workflow

```yaml
runs-on: ${{ (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && 'h1' || 'ubuntu-latest' }}
```

A pull request from a fork stays on GitHub's runners. This line is a convenience, not a protection: a pull request can edit the workflow and ask for `h1` itself. What protects the runner is the repository setting *Actions, General, Approval for running fork pull request workflows*: keep it on **Require approval for all external contributors**, and read a pull request's workflow changes before approving a run.

There is one VM at a time for each slot: jobs that ask for `h1` beyond that queue.

## Operating it

- **Pause:** `touch /etc/gh-runner/paused` (a running job finishes, an idle runner is removed); `rm` it to resume.
- **Check what a job can reach:** `systemctl stop gh-runner`, `gh-runner-supervisor --selftest 77.42.5.36`, `systemctl start gh-runner`. It tries both ends of every slot's link too. `--slot N --selftest …` boots the VM in slot N: run it for each slot after `SLOTS` grew.
- **One job without a token on h1,** from a machine whose `gh` administers the repository: `gh api -X POST repos/leanEthereum/leanVM/actions/runners/generate-jitconfig -f name=h1-manual -F runner_group_id=1 -f 'labels[]=self-hosted' -f 'labels[]=h1' --jq .encoded_jit_config | ssh h1 /usr/local/lib/gh-runner/gh-runner-supervisor --jit-stdin`.
- **Logs:** `journalctl -u gh-runner`; each VM's console in `/var/log/gh-runner/`. A console holds what the job printed: read it with `less`, not `cat`.
- **Empty the build cache:** `touch /etc/gh-runner/paused`, wait for the VM to end, `rm /var/lib/gh-runner/store/cache/trusted.raw`, resume. The next build of `main` fills it.
- **Stop it:** `systemctl disable --now gh-runner`. Remove the network and the store too: `systemctl disable --now gh-runner-net`.

## What it protects, and what not

- Job code runs only in the VM. It cannot read or write the host, reach ots.golf's local services, or stay after its job: the supervisor ends a VM whose job GitHub reports over.
- The token never enters a VM. A VM gets a configuration that is spent once its job starts.
- A job cannot fill the host's disk or its connection table.
- A pull request's job cannot change the build cache later jobs start from: it writes a copy that is deleted. What a job says about itself decides nothing: GitHub's record of the run does.
- Not protected:
  - A job uses h1's address on the web, within the limits above, for up to 6 h 30.
  - A job shares the machine: 12 of 16 CPU threads at low priority, up to 30 GiB of 61, and the disk's throughput. A heavy job can slow ots.golf.
  - A flaw in KVM or QEMU would give a job the host as its slot's account (`ghrunner`, `ghrunner1`, …): that account sees `/usr` and the images, and writes only the job's own folder.
  - The build cache is as trustworthy as `main`: a commit merged there, or an action its workflow uses, can leave a wrong build that later jobs reuse, until the cache is emptied. GitHub's own cache has the same limit.
  - Whoever can run a workflow in the repository can use the runner: everyone with write access, and any pull request a maintainer approves.
  - `nft flush ruleset` (a firewall tool installed later) removes the rules. The supervisor checks them every 30 seconds and ends the VM if they are gone.
