# Telcoin Network Node Setup Scripts

Automated setup scripts for running a node on the Telcoin Network. Built for MNO operators — interactive, guided, and validated at every step.

There is one node identity. Every node installs validator-capable and follows consensus from day one; staking and on-chain activation are what let it validate. The protocol decides a node's role from on-chain committee membership each epoch, not from a setup flag.

> **New to running a node?** Follow [`OPERATOR.md`](OPERATOR.md), the step-by-step runbook: install, sync, public RPC, staking, activation and day-2 operations. This README is the reference behind it.
>
> **Mobile network operator evaluating a node?** Start with the short version, the one-page node requirements: [`docs/partner/testnet-node-requirements/testnet-node-requirements.pdf`](docs/partner/testnet-node-requirements/testnet-node-requirements.pdf) for the Adiri testnet and [`docs/partner/mainnet-node-requirements/mainnet-node-requirements.pdf`](docs/partner/mainnet-node-requirements/mainnet-node-requirements.pdf) for mainnet. The partner guide, [`docs/partner/mno-node-guide/mno-node-guide.pdf`](docs/partner/mno-node-guide/mno-node-guide.pdf), is the runbook rewritten for partners and branded for hand-off. Its source is [`docs/partner/mno-node-guide/mno-node-guide.md`](docs/partner/mno-node-guide/mno-node-guide.md). For the protocol itself, partners get the Telcoin Network Technical Specification, [`docs/partner/technical-specification/technical-specification.pdf`](docs/partner/technical-specification/technical-specification.pdf). The same documents are published at <https://run.telcoin.network>: <https://run.telcoin.network/testnet> and <https://run.telcoin.network/mainnet> for the one-pagers, <https://run.telcoin.network/guide> for the guide and <https://run.telcoin.network/spec> for the specification.

> **Maintainers / AI agents:** see [`AGENTS.md`](AGENTS.md) for the operator-vs-maintainer repo boundary — what ships to operators vs. the maintainer-only `common/` tooling that operators never have.

---

## What's Included

| File | Purpose |
|---|---|
| `install.sh` | One-command installer: downloads a signed release of these scripts and verifies it before installing anything |
| `setup-node.sh` | Full guided setup for a node (canonical installer) |
| `check-node.sh` | Health check for any running node |
| `edit-config.sh` | Edit the configuration of a running node |
| `firewall-setup.sh` | Interactive firewall management and hardening |
| `remove-node.sh` | Safely remove a node installation |
| `update-node.sh` | Update a running node to a newer release (source build, signed release binary or Docker image), with a prepare/apply two-phase workflow and one-keystroke rollback |
| `update-scripts.sh` | Install the latest signed release of these scripts, verified before anything changes |
| `prepare-stake.sh` | Check that the node can stake and print the `cast` commands for `stake()` and `activate()`; re-sign the proof of possession for another address |
| `install-caddy.sh` | Serve the public RPC endpoint (https + wss) and the optional dashboard through Caddy |
| `migrate-node-naming.sh` | Move a legacy per-role install onto the unified `telcoin` layout |
| `setup-observability.sh` | Opt-in centralized logging + health monitoring (testnet add-on) |
| `setup-vpn.sh` | Opt-in WireGuard admin SSH for the Telcoin Association (testnet add-on) |
| `setup-alerts.sh` | Opt-in private alerts on every network: a heartbeat from the node host to a monitor you own (Uptime Kuma push, healthchecks.io or a JSON webhook). See [Private alerts](#private-alerts-every-network) |
| `setup-gateway.sh` | Opt-in worker gateway: a public JSON-RPC front for transaction submissions, in front of this node or of a validator on another host (library `lib/gateway.sh`). See [OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway) |
| `setup-backup.sh` | Opt-in encrypted key backups: encrypts the keys on the host to recipients you choose and uploads only the ciphertext to storage you choose, when the keys change and at least every 30 days (libraries `lib/backup.sh`, `lib/tn-key-backup.sh`). See [docs/key-backup.md](docs/key-backup.md). Not in a script release yet |
| `lib/common.sh` | Shared functions used by the above scripts (not run directly) |
| `lib/alerts.sh`, `lib/tn-heartbeat.sh` | The private alerts library, and the heartbeat runner that `setup-alerts.sh` installs as `/usr/local/libexec/telcoin/tn-heartbeat` (not run directly) |
| `lib/release-keys/` | The OpenPGP keys a script release and a node release must be signed with (see [How updates are verified](#how-updates-are-verified)) |
| `open-ui.sh` | Run on your own computer: opens the SSH tunnel to the [web UI](#web-ui-optional) and the browser |

> `setup-observer.sh` and `setup-validator.sh` still exist as thin deprecated shims that forward to `setup-node.sh`.

---

## Run a node

Anyone can run a full node — no approval required. Install the scripts, run `setup-node.sh`, and the node syncs the full chain state, serves JSON-RPC, and follows Narwhal/Bullshark consensus.

Every node is provisioned validator-capable from day one. "Just following consensus" and "validating" are not two install options — the difference is on-chain state (stake plus committee membership) that the protocol reads each epoch. Until you stake and activate, the node behaves like any full node.

Any node that is not in the current committee is an **observer**, including a staked validator between committee seats. The protocol works this out each epoch, and the node reports it through the `tn_nodeMode` JSON-RPC method: `CvvActive` (voting in the committee), `CvvInactive` (in the committee, catching up) or `Observer`.

Setup uses the same ports on every node:

- RPC: **8545** (HTTP) / **8546** (WS) — the reth defaults
- P2P: **49590** (primary) and **49594** (worker), UDP/QUIC, by convention. A node set up on other ports keeps them; `check-node.sh` and the firewall status in `firewall-setup.sh` show the ones it uses.
- Metrics: **9101** (loopback only)

### Become a validator (optional)

To validate you additionally need, in order:

1. **Approval** — Telcoin Association onboarding. Validators must be GSMA-approved MNOs; email support@telcoin.org before purchasing hardware.
2. **Stake** — submit the stake transaction with your BLS public key and proof of possession.
3. **Activation** — call `activate()` on-chain and go active at the next epoch boundary.

The node software does not change. The validator view follows your execution address's stake status in the ConsensusRegistry contract (`getValidator`): Staked, PendingActivation, Active or PendingExit (statuses 1 to 4) count as a staked validator; everything else does not. `check-node.sh`, `update-node.sh`, `prepare-stake.sh` and the web UI all read that status. The UI asks the network's public RPC first, so it shows the validator dashboard as soon as the stake is on-chain, even while the node is still syncing; there is no node-type toggle to flip. Staking makes the node eligible for a committee seat, and it votes only in epochs where it holds one. The step-by-step (with `cast` commands) is in [Validator Onboarding Flow](#validator-onboarding-flow) below.

### One node per VM

Each machine runs exactly **one** node, installed under a single, consistent identity:

- systemd unit: **`telcoin`** (`telcoin.service`)
- Docker container name (Docker installs): **`telcoin`**
- config directory: **`/etc/telcoin`**
- data directory: **`/var/lib/telcoin`**

`/etc/telcoin/.node-meta` records no role. `setup-node.sh` (1.3.0 and later) and
`migrate-node-naming.sh` (1.2.1 and later) remove the old `NODE_TYPE` hint, because the
on-chain stake status decides the validator view. A node migrated by an older
`migrate-node-naming.sh` may still carry `NODE_TYPE=observer`; nothing reads it any more, so
the line is harmless. Because there is only ever one
node on the box, the binary is launched with no node-instance flag and serves RPC on the reth default ports (`8545`/`8546`).

> **Upgrading from an older install?** Earlier versions used a separate unit name and
> per-role config/data directories for each node type. Those legacy per-role installs keep
> working untouched — a compatibility shim (`lib/fallback.sh`) detects the old layout and
> resolves the correct unit, container, and directories automatically. Nothing is renamed or
> migrated on its own; to move an existing install onto the unified layout, run
> `migrate-node-naming.sh`. It takes the update lock, runs the quorum check and waits for the
> epoch boundary before it stops a committee node (`--allow-quorum-risk` overrides the check),
> writes the current start script (`/usr/local/libexec/telcoin/tn-start`, or `tn-start-docker`)
> and unit, stores a passphrase the old unit held as the encrypted credential (on a testnet host
> below systemd 250, the root-only file), and removes the
> legacy unit and wrapper only after the new unit has started the node. A run that fails or is
> interrupted before that start rolls back to the legacy install. An install that used the
> retired TPM sealing is refused. Fresh installs always use the unified `telcoin` identity above.

---

## Requirements

### Hardware

Size the machine for the role you plan to run and the network it joins.
The figures count physical cores, written `N cores (2N vCPU)`: cloud vCPUs are usually hyperthreads, two per core, so an 8 vCPU instance has about 4 physical cores.
The validator rows only matter if you intend to stake and validate.

Testnet (Adiri):

| Role | Minimum | Recommended |
|---|---|---|
| Observer, follower | 2 cores (4 vCPU), 8 GB RAM | 4 cores (8 vCPU), 16 GB RAM |
| Observer, public RPC | 4 cores (8 vCPU), 16 GB RAM | 8 cores (16 vCPU), 32 GB RAM |
| Validator | 3 cores (6 vCPU), 16 GB RAM | 4 cores (8 vCPU), 16 GB RAM |
| Storage, every role | 350 GB SSD (15,000 IOPS, 240 MB/s) | 500 GB TLC NVMe |
| Validator bandwidth | 200 Mbps symmetric | 1 Gbps |

Mainnet:

| Role | Minimum | Recommended |
|---|---|---|
| Observer, follower | 2 cores (4 vCPU), 8 GB RAM | 4 cores (8 vCPU), 16 GB RAM |
| Observer, public RPC | 4 cores (8 vCPU), 16 GB RAM | 8 cores (16 vCPU), 32 GB RAM |
| Validator | 8 cores (16 vCPU), 32 GB ECC RAM | 16 cores (32 vCPU), 64 GB ECC RAM |
| Storage, validator | 2 TB TLC NVMe (20,000 write IOPS, 300 MB/s) | 4 TB |
| Storage, observer | 2 TB TLC NVMe (10,000 write IOPS, 300 MB/s) | 4 TB |
| Validator bandwidth | 200 Mbps symmetric | 1 Gbps |

Prioritise single-core performance: EVM execution is single-threaded, so a high clock speed matters more than extra cores.

The testnet figures follow the five Adiri validators: Google Cloud c3-highcpu-8 machines (4 cores (8 vCPU), 16 GB, Intel Sapphire Rapids), each with a 350 GB pd-ssd disk, which Google caps at 15,000 IOPS and 240 MiB/s on that machine size.

The mainnet validator storage figure comes from Telcoin's published benchmarks at [benchmark.telcoin.network](https://benchmark.telcoin.network).
In the [latest run](https://benchmark.telcoin.network/runs/r20261115-1653/), 10 validators on 8 vCPU and 16 GB with a 20,000 IOPS, 800 MiB/s volume averaged about 9,300 transactions a second, with write IOPS at about 20,000 at the 95th percentile and about 286 MiB/s written.
Execution ran strictly in sequence: the engine was busy about 978 ms of every second while the machine used about 56 % of its 8 vCPUs.
The other mainnet figures come from the hardware requirements page in the telcoin-network documentation.

The hardware check in `setup-node.sh` runs during preflight, once the network is picked, and prints one line per role against that network's table, such as `Validator (minimum): meets minimum (3 cores (6 vCPU) / 16 GB / 350 GB)` on testnet.
It only warns; it never blocks setup.
It counts physical cores, from `lscpu`, `/proc/cpuinfo` or `sysctl hw.physicalcpu`, so an 8 vCPU instance with 4 cores meets the testnet validator minimum, 3 cores (6 vCPU), but not the mainnet one, 8 cores (16 vCPU).
When only the logical count can be read it says so ("8 logical CPUs") and compares that count with the tiers; halve a cloud instance's vCPU count yourself in that case.
It does not check ECC, NVMe, IOPS or throughput, and devnet uses the testnet table.

A `[WARN] <role>: below minimum — needs ≥ ... (have ...)` line means the host is under that role's minimum for the chosen network, and names only the values that fall short, such as `needs ≥ 2 TB disk (have 350 GB disk)`; setup goes on.

> Storage note: TLC NVMe drives are specifically required over QLC. TLC supports 1,000-3,000 P/E cycles vs 100-1,000 for QLC, making TLC significantly more durable for continuous blockchain write operations.

### Supported Operating Systems

| Network | Operating system | systemd floor |
|---|---|---|
| Mainnet | Ubuntu 26.04 LTS (recommended) or 24.04 LTS | 255. Setup stops below it: a mainnet node keeps the BLS passphrase only as an encrypted systemd credential |
| Testnet | Ubuntu 22.04 LTS or later, Debian 12 or later, RHEL 9 and compatible distributions | 247. Below 250 (Ubuntu 22.04 ships 249) setup warns and keeps the passphrase in a root-only file instead of an encrypted credential |

Ubuntu 26.04 LTS is the recommended OS on every network; Ubuntu 24.04 LTS stays supported. `setup-node.sh` checks the systemd version, not the distribution name, and stops below the floor for the network it installs, so RHEL 8 (systemd 239) is not supported. Setup installs Docker itself on Ubuntu and Debian only; elsewhere install Docker Engine first. macOS is not supported for running a node. See [Passphrase delivery](#passphrase-delivery) for what the floor buys.

### Software
The scripts will install or check for everything needed. You do not need to install anything manually beforehand.

### To validate
- GSMA MNO status — only GSMA-approved MNOs may validate
- Hardware approval from the Telcoin Association — email support@telcoin.org before purchasing equipment
- Prior governance approval from the Telcoin Association
- A registered Ethereum address for receiving TEL rewards

---

## Quick Start

All scripts are interactive and guide you through each step. Work through these in order on a fresh Linux machine:

**1. Install the scripts**

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | bash
```

The installer downloads one signed release of these scripts, checks its `MANIFEST.asc` with `gpgv` against the release keys built into the installer and every file against its `MANIFEST` hash, and only then puts the files in `~/telcoin-node-scripts`. When any check fails nothing is installed, and an existing install stays as it was. To replace an existing install without the prompt, end the line with `| bash -s -- --yes`. It needs curl or wget, tar, `base64`, a SHA-256 tool and `gpgv`, which stock Ubuntu has (otherwise `sudo apt-get install -y gpgv`; on macOS `brew install gnupg`). This is the only install path: `install.sh` installs only the signed release its `TN_SCRIPTS_TAG` names, so the copy on `main` installs the latest release and never the tip of `main`, and a plain `git clone` of `main` is not a verified release. See [How updates are verified](#how-updates-are-verified).

From `scripts-v2.3.0` the installer also compares the release's serial with the installed `~/telcoin-node-scripts/MANIFEST`. It refuses an older release, the same serial with a different manifest, or an installed record without a readable serial, and changes nothing; `--allow-older` (or `TN_ALLOW_OLDER=1`) installs it anyway, with a warning. Each release then has its own installer URL, `https://install.telcoin.network/<tag>/install.sh`, with its `MANIFEST` and `MANIFEST.asc` beside it. See [OPERATOR.md section 2.1](OPERATOR.md#21-get-the-scripts).

**2. Run the guided setup**
```bash
sudo bash ~/telcoin-node-scripts/setup-node.sh
```
This provisions a validator-capable node. Staking and on-chain activation (see [Become a validator](#become-a-validator-optional)) are what let it validate later; until then it follows consensus as a full node.

**3. Harden the firewall (recommended)**
```bash
sudo bash ~/telcoin-node-scripts/firewall-setup.sh
```
Opens the ports every node needs: SSH and the node's P2P consensus ports (UDP 49590/49594 unless the node was set up with others). On testnet and devnet it also opens the health port, 43174, to the Association's monitor. With P2P open to every address it also loads a per-source limit on new P2P flows (see [P2P new-flow limit](#p2p-new-flow-limit)). When Caddy serves the public RPC endpoint or the dashboard on the box, it allows TCP 80 and 443 too. On mainnet it needs the addresses SSH may come from (`--ssh-from <CIDR>[,<CIDR>]`); see [Firewall Setup](#firewall-setup).

**4. Check node health any time**
```bash
sudo bash ~/telcoin-node-scripts/check-node.sh

# Include on-chain validator status
sudo bash ~/telcoin-node-scripts/check-node.sh --address 0xYOUR_ADDRESS
```

> On AWS, Google Cloud or Azure, the OpenTofu deployment in [`opentofu/`](opentofu/README.md) is the preferred way to stand up a validator with its worker gateway: it builds the validator host and the worker-gateway host in one private network, installs the scripts on both, sets the gateway up unattended and prints the key generation, firewall and setup commands you run on the validator. It never sees the BLS passphrase. Its hosts need `scripts-v2.3.0` or newer from the installer. See [opentofu/README.md](opentofu/README.md) and [OPERATOR.md section 2.13](OPERATOR.md#213-deploy-with-opentofu).

### Day-to-day operations

```bash
# Edit a running node's configuration (multiaddrs, ports, RPC mode, bootstrap peers, state export, etc.)
sudo bash ~/telcoin-node-scripts/edit-config.sh

# Update the node to a new release (source build, signed release binary or Docker image)
sudo bash ~/telcoin-node-scripts/update-node.sh

# Validators: check that the node can stake and print the stake and activate commands
sudo bash ~/telcoin-node-scripts/prepare-stake.sh

# Update these scripts themselves to the latest signed release
bash ~/telcoin-node-scripts/update-scripts.sh

# Remove a node installation (interactive, with explicit confirmations)
sudo bash ~/telcoin-node-scripts/remove-node.sh
```

> `update-node.sh` vs `update-scripts.sh`: the first updates *the node binary or Docker image* to a new release; the second updates *these helper scripts* themselves to their latest signed release. Different things.

---

## AWS one-click (CloudFormation)

`aws/node.yaml` is a CloudFormation template that builds a ready node host in the operator's own AWS account, for the Adiri testnet. It leaves a host, not a running node: the operator opens a Session Manager shell and runs `setup-node.sh` and `firewall-setup.sh`, so the BLS passphrase never enters AWS. [OPERATOR.md section 2.11](OPERATOR.md#211-aws-one-click) is the walkthrough. The stack is created with the launching user's own permissions (the console's optional CloudFormation service role stays empty, and deployment validations stay on), so it takes an account administrator or a user allowed to create the VPC, EC2, IAM role and Systems Manager resources; its one IAM resource is the instance role, acknowledged as `CAPABILITY_IAM`.

| Path | What it is |
|---|---|
| `aws/node.yaml` | The template. Hand-written YAML: no CDK, no Lambda-backed custom resources, no nested stacks. |
| `aws/rules/*.guard` | cfn-guard rules that pin its security posture; test cases with passing and failing inputs in `aws/rules/tests/`. |
| `aws/requirements-ci.txt` | cfn-lint for CI, every file pinned by hash. |
| `.github/workflows/publish-aws-templates.yml` | Uploads the template of each `scripts-v*` tag for the launch link. |

Parameters: `Preset` (`FullNode`, the default, `c7i.2xlarge, 4 cores (8 vCPU), 16 GiB`; `PublicRPC` `c7i.4xlarge, 8 cores (16 vCPU), 32 GiB` with TCP 80 and 443 open; `Validator` `c7i.2xlarge, 4 cores (8 vCPU), 16 GiB`, the same size as `FullNode`), `InstanceType` (empty for the preset's type, or another x86_64 type), `DataVolumeSize` (`500` GiB, the default, or `350`; `2000` and `4000` stay allowed for stacks launched with them), `AutoUpdate` (`Enabled` or `Disabled`) and `ImageId` (Canonical's public SSM parameter `/aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id`).

The stack creates a VPC with one public subnet, an internet gateway and route, an Elastic IP on the instance's network interface, and a security group with UDP 49590 and 49594 in from everywhere (plus TCP 80 and 443 on `PublicRPC`), no SSH and everything out. The instance runs Ubuntu 26.04 with IMDSv2 required, an encrypted gp3 root volume and an instance role that trusts `ec2.amazonaws.com` only and carries only `AmazonSSMManagedInstanceCore`. The data volume is encrypted gp3, provisioned at 15,000 IOPS and 300 MiB/s, with `DeletionPolicy: Retain` and `UpdateReplacePolicy: Retain`, and no snapshots. The user data writes `install algif_aead /bin/false` to `/etc/modprobe.d/telcoin-algif-aead.conf` first (and unloads the module if it is loaded), turns swap off, formats the data volume ext4 only when it carries no filesystem, mounts it at `/var/lib/telcoin` by UUID with `nofail` (found under `/dev/disk/by-id/` by its volume ID), installs the scripts as `ubuntu` with `install.sh --yes`, and signals a `WaitCondition` with `curl`, `SUCCESS` or `FAILURE` and the reason.

Cores, RAM and disk size follow the recommended column of the testnet table in [Hardware](#hardware); the disk is an EBS network volume, not a local NVMe drive.
A `c7i.2xlarge` sustains 12,000 IOPS and 312.5 MB/s to EBS and bursts above that for 30 minutes at least once every 24 hours, so on `FullNode` and `Validator` the volume gives 12,000 IOPS sustained and 15,000 in bursts.
A `c7i.4xlarge` sustains the full 15,000.

| Output | Value |
|---|---|
| `InstanceId`, `PublicIp` | The instance and its Elastic IP. |
| `SessionManagerUrl` | The Systems Manager console page that opens a shell on the instance. |
| `SetupCommand` | `sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh` |
| `FirewallCommand` | `sudo bash /home/ubuntu/telcoin-node-scripts/firewall-setup.sh --enable --ssh-from <VPC CIDR>` |
| `ApplyUpdateDocument` | The Run Command document that runs `update-node.sh --json --apply --yes`. |
| `DataVolumeId` | The data volume, which deleting the stack keeps. |

With `AutoUpdate` enabled, a State Manager association runs a Command document daily (03:00 UTC, then a random wait of up to an hour): nothing before setup has written `/etc/telcoin/.node-meta`; then `printf 'y\n' | sudo -u ubuntu -H bash update-scripts.sh`, `update-node.sh --json --check`, and when `update_available` is true (read with `python3`) `--json --prepare --ref <latest_ref>` and `--json --apply` without `--yes`. A prepared update that is already pending is applied, not prepared again. On a staked validator, or one whose stake cannot be read, the apply refuses without `--yes` and the prepared update waits for the apply document. When the check reports `storage_migration` true (a one-way update), the association prepares the update and never applies it, on any node; it waits for the apply document too. The association never runs `ui/install-ui.sh --update`, `setup-alerts.sh --refresh` or `setup-backup.sh enable`. A stack launched before `scripts-v2.2.0` installed `scripts-v2.1.0`, whose updater refuses every later release, so its association fails at `update-scripts.sh` until the operator runs the installer once as `ubuntu` from a Session Manager shell (see [Keeping Scripts Up to Date](#keeping-scripts-up-to-date)).

A stack launched from an earlier template keeps running as it is, and the stack itself needs no change.
Its scripts do: a stack launched before `scripts-v2.2.0` needs the installer run once as `ubuntu`, as the paragraph above says.
Do not update a stack to this template.
Every stack update reads Canonical's image parameter again.
Once a newer image is out, the update tries to replace the instance, fails because the old instance holds the network interface, and rolls back.
The volume's IOPS change is made before that failure, so the rollback waits until the volume modification completes, which can take hours, and the stack shows `UPDATE_ROLLBACK_IN_PROGRESS` meanwhile.
If the image has not changed, a `Validator` stack's update stops and starts the instance to change its type, outside the epoch-boundary wait of `update-node.sh`.
Make changes on the resources instead:

- To raise the data volume to 15,000 IOPS, use the EC2 console (`Volumes`, `Modify volume`). The node keeps running, and the volume takes no other modification until this one shows `completed` (at most four modifications in 24 hours).
- To move a `Validator` to `c7i.2xlarge`, change the instance type in the EC2 console at a time when the node may restart.
- A volume can grow but not shrink, and a stack update that picks a smaller `DataVolumeSize` fails. After you grow a volume, grow its filesystem on the host: `sudo resize2fs "$(findmnt -no SOURCE /var/lib/telcoin)"` (the volume has no partition table, and ext4 grows while mounted). Do not snapshot the volume first: a snapshot is a copy of the node keys.

Telcoin gets no access to the account or the node: no cross-account role, no Systems Manager hybrid activation, no Telcoin principal. The guard rules check that the only IAM principal is `ec2.amazonaws.com`, that the role carries `AmazonSSMManagedInstanceCore` and nothing else (no inline policy), that every resource type is on an allowed list of types that take no resource policy, that no ingress rule covers TCP 22 (no all-protocol ingress either), that the instance requires IMDSv2, that every EBS volume is encrypted and that the data volume is retained.

Check a change locally the way the `cfn lint` CI job does:

```bash
python3 -m pip install --require-hashes -r aws/requirements-ci.txt   # Python 3.12
cfn-lint aws/node.yaml
cfn-guard validate --rules aws/rules --data aws/node.yaml
cfn-guard test --dir aws/rules
```

The job installs cfn-guard 3.2.2 from its GitHub release after checking the tarball's sha256. On a `scripts-v*` tag on `main`, `publish-aws-templates.yml` checks that a key of `lib/release-keys` signed the tag, runs `tools/release-scripts.sh --check --tag <tag> --require-fresh` and the same checks, then, in the GitHub environment `aws-templates`, assumes `vars.AWS_TEMPLATES_ROLE_ARN` in us-east-1 and puts the template at `s3://<vars.AWS_TEMPLATES_BUCKET>/templates/<tag>/node.yaml`; the role can only `s3:PutObject` under `templates/*`, and the put never overwrites a template already published for the tag. Nothing under `aws/` is updater-tracked or carries a `.sha256` sidecar: the template reaches operators through that bucket and the release tag, not through `update-scripts.sh`.

Default AWS quotas allow 5 VPCs and 5 Elastic IPs per region, one of each per stack. The costs are the instance, the data volume with its provisioned IOPS and throughput, the Elastic IP, and data transfer out (P2P, and RPC on a public RPC node).

---

## What the Setup Script Does

Each script walks through numbered steps:

**Step 1: Pre-flight Checks, Network and Install Method**
- Checks you are running as root
- Detects your Linux distribution and package manager
- Checks the required ports
- Installs any missing tools (curl, git)
- Asks which network to connect to (Adiri testnet or mainnet), then offers the testnet add-ons and, on every network, [private alerts](#private-alerts-every-network), which it sets up once the node runs. The network is chosen here, so the script's own step headers go from Step 1 to Step 3. Mainnet is on in this script release (`TN_MAINNET_ENABLED=1` in `lib/common.sh`), with its chain configs, bootstrap servers and worker-gateway image pinned from telcoin-network `v1.0.0`. The older `scripts-v2.2.0` keeps it off: there option 2 answers `Mainnet has not launched yet.` and asks again, and `--json --network mainnet` stops with `Mainnet is not enabled in this script release (lib/common.sh TN_MAINNET_ENABLED); nothing on this host was changed.` A mainnet keygen is an ordinary keygen, with every install method; the keygen-only path for mainnet keys before genesis (`TN_MAINNET_KEYGEN_ENABLED=1`, [OPERATOR.md section 2.12](OPERATOR.md#212-generate-mainnet-keys-before-genesis)) applies only while `TN_MAINNET_ENABLED` is 0.
- Checks internet connectivity against the chosen network's public RPC (testnet `https://rpc.adiri.tel`, mainnet `https://rpc.telcoin.network`, devnet `https://rpc.devnet.telcoin.network`), then `https://1.1.1.1`
- Reports the hardware against each role's minimum in the chosen network's table (see [Hardware](#hardware); warns only, never blocks)
- Checks the systemd version against the network's floor (see [Supported Operating Systems](#supported-operating-systems))
- Asks how to obtain the binary: build from source, a signed release binary, Docker, or a binary already on the machine (see [Binary Installation Options](#binary-installation-options))
- Takes release tags only: `vX.Y.Z-adiri` on testnet (or a release candidate, `vX.Y.Z-adiri-rcN`, that you name), `vX.Y.Z` on mainnet. A branch, a commit id or `latest` is refused. On testnet a release older than `v0.13.0-adiri`, the first release that has all three of `keytool set-rpc`, proof-of-possession signing and state export, is refused too
- Installs all dependencies upfront before configuration begins (build tools and the build account's Rust toolchain, the verified release, or the Docker engine and image)
- Picks how the BLS passphrase is kept, without a prompt: an encrypted systemd credential wherever `systemd-creds` works, else (testnet and devnet only) a root-only file. On mainnet a host without a usable TPM2 needs `--allow-no-tpm` (see [Passphrase delivery](#passphrase-delivery))

**Step 3: Node Configuration**
- Asks for port and directory configuration
- Asks for external and listener IP addresses for P2P
- Asks whether RPC is private (default) or public; public asks for a DNS name for the node (`--rpc-domain` answers this up front; see [Public RPC endpoint](#public-rpc-endpoint-https--wss))

**Step 4: System Infrastructure**
- Creates a dedicated system user and group (default: telcoin/telcoin, customisable) with no login shell, and the `telcoin-log` group for accounts that may read the node's log files. An existing account is accepted only with a `nologin` or `false` shell and no admin group
- Creates the directories with the owners and modes in [System Layout](#system-layout): everything root's except the data directory, which belongs to the service user
- Verifies the binary is valid and executable
- Records the install method, the release tag and the Docker image (by digest) or binary path in `.node-meta`, so a later `--json --phase=finalize` can read them back.
  Before it writes the configuration, that finalize checks `--network` against the recorded `NETWORK`, the keys and `node-info.yaml` in the data directory, that the stored passphrase opens the BLS key (`keytool verify`, when the release has it) and, on mainnet, the binary's build features; it reports done only once the node answers RPC (OPERATOR.md section 7.1).
- With `--bootstrap-peers`, `--enable-state-export` or `--state-export-keep`, asks the release whether it has each flag and stops, before any key is made, when it does not. A bootstrap peers map is checked with the release's own parser and installed as `/etc/telcoin/bootstrap-peers.yaml` (see [Bootstrap peers](#bootstrap-peers))
- With `--admission`, checks that the release is `MIN_ADMISSION_VERSION` (0.17.0) or later and stops when it is older.
  A `--trusted-nodes` map is kept as `/etc/telcoin/trusted-nodes.local.yaml`, and the map the node trusts, `/etc/telcoin/trusted-nodes.yaml`, is merged from it and, on a closed install, from the trusted nodes and bootstrap servers the pinned chain-config tag publishes (see [Node admission settings](#node-admission-settings))
- Gets the chain configs from the tag this script release pins (testnet: `v0.16.0-adiri`; mainnet: `v1.0.0`), never from the default branch.
  It fetches that tag from origin into the `/opt/telcoin-source` checkout, reads `genesis.yaml`, `committee.yaml` and `parameters.yaml` at the tag, checks them against the pins and installs them root-owned in `/etc/telcoin/chain-configs/<network>/` (directories 0755, files 0644).
  It never pulls or checks out an existing checkout: the checkout's branch, working tree and submodules stay as they are, and no git runs when `/etc/telcoin/chain-configs/<network>/` already holds the pinned files.
  When the fetch fails, it reads the checkout's own copy of the tag: `Could not fetch v0.16.0-adiri from origin (<git's reason>); reading the testnet chain configs from the local copy of v0.16.0-adiri.`
- A Docker, signed-release or existing-binary install may have no checkout. Then, unless `/etc/telcoin/chain-configs/<network>/` already holds the pinned files, setup asks to clone the repository at the tag into `/opt/telcoin-source` (`Clone the repository now to get the chain-config files?`).
  A path there that is not a checkout is refused before the question (`/opt/telcoin-source exists but is not a git checkout; move it aside first.`).
  A refusal stops setup with `The testnet chain configs were refused (see above); nothing was copied.`, and a failed clone, fetch or install with `Could not get the testnet chain configs (see above).`
  `--genesis-dir <dir>` replaces all of this: the files in that directory are checked against the pins, with no git and no prompt.
  `--json --phase=finalize` runs this step too, before it writes the configuration, and with `--genesis-dir <dir>` it fetches nothing; the Node Manager UI passes a finalize's `genesis_dir` as that flag.
  On mainnet it does the same at `v1.0.0`, the first mainnet release, and a node with no `--bootstrap-peers` map gets the pinned `bootstrap_servers.yaml`.
  Devnet has neither: it still pulls or clones the checkout's default branch and uses its files unchecked

**Step 5: Key Generation**
- Asks for your Ethereum address and P2P multiaddrs
- Asks you to set a BLS key passphrase (entered twice to confirm, never shown on screen)
- Runs the telcoin-network keytool to create the node's cryptographic keys (BLS + P2P)
- With a public RPC domain, has the keytool advertise `https://<domain>/` and `wss://<domain>/` in `node-info.yaml`
- Stores keys in /var/lib/telcoin/node-keys/, owned by the service user
- Stores the passphrase as the encrypted credential `/etc/telcoin/bls-passphrase.cred` (root, mode 0600); on a testnet host below systemd 250, in the root-only file `/etc/telcoin/bls-passphrase` (mode 0600) instead

**Step 6: Configuration**
- Copies the official chain-config files (genesis.yaml, committee.yaml, parameters.yaml) after checking each against the SHA-256 this script release pins for the network (testnet: `chain-configs/testnet` at `v0.16.0-adiri`). It takes the first directory that holds all three: `--genesis-dir`, then on testnet `/etc/telcoin/chain-configs/testnet/` (step 4 put them there), then the checkout's `chain-configs/<network>/` and `/etc/telcoin/chain-configs/<network>/`. A mismatch stops setup. When none holds them (for example, you declined the clone), setup links the files at the tag (`https://github.com/Telcoin-Association/telcoin-network/tree/v0.16.0-adiri/chain-configs/testnet/`), asks you to copy the three raw files into `/etc/telcoin/chain-configs/<network>/` or to run setup again with `--genesis-dir <dir>`, and waits; a `--json` run stops

**Step 7/8: Systemd Service**
- Writes the start script `/usr/local/libexec/telcoin/tn-start` (Docker installs: `tn-start-docker`), root-owned, mode 0755. It holds no secret: it reads the listener addresses from `/etc/telcoin/node.env` and hands the node the passphrase on its standard input (`--bls-passphrase-source stdin`) from the credential systemd provides
- Writes the unit `/etc/systemd/system/telcoin.service` (root, mode 0644) with `LoadCredentialEncrypted=` for the credential (or `LoadCredential=` for the root-only file). A source, release or existing-binary install runs as the service user in a systemd sandbox (`ProtectSystem=strict`, `ProtectHome`, `PrivateDevices`, no capabilities, a system-call filter) that can write only the data directory, plus the node log directory when observability is on (the unit then adds the service user to `telcoin-log` so the node can reach it, and its `UMask=0027` leaves the JSON logs readable by that group). A Docker install's container runs as the service user's uid:gid with every capability dropped, `no-new-privileges`, a read-only root filesystem and a memory cap
- Writes the P2P listener addresses to `/etc/telcoin/node.env` (root, mode 0644)
- Sends the node's output to the journal (`--log-target journal`, the mainnet default, with a 4G journald cap) or to `/var/log/telcoin/telcoin.log` and `telcoin-error.log` (`--log-target file`, the default elsewhere, rotated by logrotate)
- With a bootstrap peers map, the start script passes `--bootstrap-peers "$(cat /etc/telcoin/bootstrap-peers.yaml)"`, so the file is read at every start
- With `--admission`, writes the admission mode, the installed trusted nodes map and, as `committee_peers`, the installed bootstrap peers map when it lists every genesis validator into the data directory's `network-config`, as the service user, before the node starts (see [Node admission settings](#node-admission-settings))
- With a public RPC domain, adds the public RPC limits to the node command (see [Public node tuning](#public-node-tuning))
- Optionally starts the node immediately
- Optionally enables auto-start on server reboot
- With a public RPC domain and a started node: checks DNS, then enables the endpoint through Caddy (no extra node restart when `node-info.yaml` already advertises the URLs)
- Ends with a summary that lists the P2P ports `node-info.yaml` advertises (every worker), uses them in the firewall reminder, and links the [operator runbook](OPERATOR.md)

Every answer and flag that reaches the start script, `node.env`, the unit or `.node-meta` is validated. Interactive prompts ask again until the answer is valid: ports (1 to 65535), the data, config, log and install directories (absolute paths of letters, digits and `. _ / -`, no `..`), the Docker image, the binary path, the execution address (`0x` and 40 hex digits) and the P2P listener and external addresses. A bad flag stops setup before it needs root, with the flag named, and so does a `--json` keygen without `--address`, any of the four multiaddr flags or a passphrase (`--passphrase-stdin` or `TN_BLS_PASSPHRASE`), before any build or install work starts. The region label for the testnet add-ons is reduced to letters, digits, `_` and `-`, at most 32 characters, with a warning.

---

## System Layout

There is one layout for every node; nothing in the paths depends on whether the node
validates. Everything the node runs, and every file its settings come from, belongs to root.
The service account (default `telcoin`) owns only the data directory, so a compromised node
process cannot change its own binary, start script, unit or configuration. `.node-meta`
records this layout as `OWNERSHIP_LAYOUT=2`, and `check-node.sh` compares the host with the
table below and reports any path that differs.

| Path | Owner | Mode | Holds |
|---|---|---|---|
| `/opt/telcoin/` | root | 0755 | The install directory |
| `/opt/telcoin/telcoin-network` | root | 0755 | The node binary (source, release and existing-binary installs) |
| `/opt/telcoin/telcoin-network.version` | root | 0644 | The installed release tag |
| `/usr/local/libexec/telcoin/` | root | 0755 | The start scripts |
| `/usr/local/libexec/telcoin/tn-start` | root | 0755 | What the unit runs on a source, release or existing-binary install. No secret in it |
| `/usr/local/libexec/telcoin/tn-start-docker` | root | 0755 | The same for a Docker install |
| `/usr/local/libexec/telcoin/tn-heartbeat` | root | 0755 | The private alerts runner, a copy of `lib/tn-heartbeat.sh`, only with [private alerts](#private-alerts-every-network) on |
| `/usr/local/libexec/telcoin/tn-p2p-allow-sync` | root | 0755 | The P2P committee allowlist sync tool, from its signed release, only while committee mode is on (see [P2P committee allowlist](#p2p-committee-allowlist)) |
| `/etc/telcoin/` | root | 0755 | Configuration |
| `/etc/telcoin/.node-meta` | root | 0600 | Install metadata read by the helper scripts and the UI |
| `/etc/telcoin/node.env` | root | 0644 | `PRIMARY_LISTENER_MULTIADDR`, `WORKER_LISTENER_MULTIADDR` and `TN_RPC_ADDR`, nothing else. The start script reads these three keys and never sources the file |
| `/etc/telcoin/bls-passphrase.cred` | root | 0600 | The BLS key passphrase, encrypted by `systemd-creds` |
| `/etc/telcoin/bls-passphrase` | root | 0600 | The passphrase in plain text, only on a testnet host below systemd 250 |
| `/etc/telcoin/bootstrap-peers.yaml` | root | 0644 | The bootstrap peers map, only with `--bootstrap-peers` |
| `/etc/telcoin/trusted-nodes.yaml` | root | 0644 | The trusted nodes map the node runs with, merged by setup and `edit-config.sh` from your map and, in mode closed, the published trusted nodes and bootstrap servers; absent when nothing goes in (see [Node admission settings](#node-admission-settings)) |
| `/etc/telcoin/trusted-nodes.local.yaml` | root | 0644 | Your trusted nodes map, byte for byte as given to `--trusted-nodes` or `edit-config.sh --set trusted_nodes=`, which every merge starts from |
| `/etc/telcoin/chain-configs/<network>/` | root | 0755 | `genesis.yaml`, `committee.yaml` and `parameters.yaml` (0644) as they are at the tag this script release pins for the network (testnet `v0.16.0-adiri`), and each of `bootstrap_servers.yaml`, `trusted_nodes.yaml` and `committee_peers.yaml` the network pins. Setup and `edit-config.sh` menu 13 copy the first three into the data directory from here, and `edit-config.sh` merges the published trusted nodes and bootstrap servers from here. Only on a network with a pinned tag, so testnet today |
| `/etc/telcoin/.pending-update` | root | 0600 | An update prepared by `update-node.sh` and not yet applied |
| `/etc/telcoin/build-info` | root | 0644 | The release tag and commit of a source build |
| `/etc/telcoin/alerts/` | root | 0755 | Private alerts configuration, only with private alerts on |
| `/etc/telcoin/alerts/targets` | root | 0600 | The monitor URLs, one `<provider> <url>` per line. They hold the monitors' tokens |
| `/etc/telcoin/alerts/alerts.env` | root | 0644 | The heartbeat's settings (service, local RPC URL, network, label, interval, thresholds). No URL of a monitor |
| `/etc/systemd/system/telcoin.service` | root | 0644 | The unit |
| `/etc/systemd/system/telcoin-heartbeat.service`, `telcoin-heartbeat.timer` | root | 0644 | The private alerts service and the timer that starts it every interval |
| `/etc/systemd/system/telcoin-p2p-allow.service`, `telcoin-p2p-allow-sync.service`, `telcoin-p2p-allow-sync.timer` | root | 0644 | The allowlist's boot unit, sync service and timer, only while committee mode is on |
| `/etc/systemd/system/telcoin-p2p-committee.service`, `telcoin-p2p-committee.timer` | root | 0644 | The service and timer of `--p2p-committee auto`, only while auto is installed |
| `/usr/local/libexec/telcoin/tn-p2p-committee-auto`, `/var/lib/telcoin-p2p-committee/` | root | 0755 | The runner of `--p2p-committee auto` and the directory of its two records (0644): `last`, the last run, and `checkout`, one line naming the scripts checkout `auto` last ran from, read for display only |
| `/usr/local/libexec/telcoin/tn-p2p-committee-engine/` | root | 0755 | The engine copy the timer runs: `firewall-setup.sh` (0755), `lib/*.sh`, `lib/*.env` and `lib/release-keys/*.asc` (0644), refreshed by `auto` (not by one refused before it reads the status) |
| `/var/lib/telcoin/` | service user | 0700 | The data directory: `node-keys/` (P2P and BLS keys; keep them backed up), `node-info.yaml`, `genesis/`, `parameters.yaml`, `network-config` (the node's network settings; see [Node admission settings](#node-admission-settings)), `db/`, `consensus-db/` (in `epochs/`, the consensus packs of finished epochs and the pack of the epoch in progress, `epoch-N`, open for append; the epoch database of the epoch in progress, peer records and batch caches in the MDBX databases `epoch/`, `kad/` and `cache/` on `v0.16.0-adiri` and in `tndb/` from the next release; `state_exports/epoch-N/` when state export is on) |
| `/var/log/telcoin/` | root:telcoin-log | 0750 | `telcoin.log` and `telcoin-error.log` (root:telcoin-log, 0640), which systemd writes for the node with `--log-target file` |
| `/var/log/telcoin/node/` | service user:telcoin-log | 2750 (setgid) | Logs the node writes itself, only with observability on (`NODE_LOG_DIR`); new files take group `telcoin-log` |
| `/var/backups/telcoin/` | root | 0700 | Copies of files the scripts are about to change (see [Backups and the update lock](#backups-and-the-update-lock)) |
| `/var/lib/telcoin-staging/` | root | 0700 | Release downloads and build logs while they are checked |
| `/var/lib/private/telcoin-heartbeat/` | the heartbeat's dynamic user (on disk `nobody` (65534) with systemd 257 or later) | 0700 | The private alerts runner's `state` file, written only by the runner |
| `/var/lib/telcoin-p2p-allow/` | root | 0700 | The allowlist's state: `config` (written by `firewall-setup.sh`), `floor`, `current.nft`, `state.json`, `status` and `lock` (written by the tool, each 0600), only while committee mode is on |
| `/run/telcoin/update.lock` | root | 0600 (directory 0755) | The update lock |
| `/opt/telcoin-source/` | root | | The telcoin-network checkout: at a release tag on a source build; on other installs, a clone you let setup or menu 13 make (at the pinned chain-config tag; on devnet, the default branch). The scripts fetch the pinned tag into it and read the chain configs from there without moving it |
| `/var/lib/tn-build/` | tn-build | 0700 | The build account's home: its Rust toolchain, cargo cache and build output (source builds) |

The private alerts state directory is the one path the scripts set up that belongs to neither
root nor the service account: systemd gives it to the account it makes for each heartbeat run
(`DynamicUser=yes`).

A data directory that already exists must belong to the service user, or be an empty
root-owned directory such as a fresh mount point; setup never re-owns a tree recursively.
Add accounts that should read the node's log files to `telcoin-log`; the service user is not a
member, because systemd opens the files for the node.

A testnet host laid out by an older release (the service account owning `/opt/telcoin` and
`/etc/telcoin`) is moved to this layout by the first root run of `update-node.sh`,
`edit-config.sh`, `install-caddy.sh` or `prepare-stake.sh` after `update-scripts.sh`. The run
takes the update lock, prints each change it makes, stops on a symlink or an owner it does not
expect, and never restarts the node. A mainnet host on the old layout is refused: install it
fresh.

One machine runs one node, so there is a single `telcoin.service` and a single set of
directories whatever the node's role. Installs created by older versions of these scripts used
per-role unit names and per-role subdirectories under `/etc/telcoin` and `/var/lib/telcoin`;
those keep working as-is and the helper scripts locate them automatically via the
compatibility shim in `lib/fallback.sh`.

`.node-meta` is updated one key at a time, so keys that other scripts keep there survive a
re-run of setup. The keys the scripts read back:

| Key | Written by | Holds |
|---|---|---|
| `NETWORK` | setup-node | `testnet`, `mainnet` or `devnet`. check-node, edit-config and prepare-stake take the expected chain from it |
| `INSTALL_METHOD`, `DOCKER_IMAGE`, `BINARY_PATH` | setup-node, at step 4 | What runs the node. `BINARY_PATH` is removed on a Docker install |
| `BOOTSTRAP_PEERS_FILE` | setup-node | The installed peers map, or empty |
| `STATE_EXPORT` | setup-node | `off`, `unlimited`, or the number of exports kept |
| `ADMISSION_MODE`, `TRUSTED_NODES_LOCAL_FILE`, `TRUSTED_NODES_FILE` | setup-node, edit-config | The admission mode written into `network-config` (`open`, `grace` or `closed`, empty when none is set); your copy of the trusted nodes map (`/etc/telcoin/trusted-nodes.local.yaml`), `none` for no trusted node at all, or empty for none of yours; and the merged map the node runs with (`/etc/telcoin/trusted-nodes.yaml`), or empty. See [Node admission settings](#node-admission-settings) |
| `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL`, `PUBLIC_WS_URL` | setup-node, `install-caddy.sh --phase=rpc-enable` | The public RPC hostname and URLs. rpc-disable removes them |
| `VALIDATOR_ADDRESS` | setup-node, `prepare-stake.sh --rotate-address` | The execution address that stakes. check-node warns when it differs from the node's own address |
| `OWNERSHIP_LAYOUT` | setup-node, the first root run that migrates an older host | `2` once the host has the root-owned layout above |
| `PASSPHRASE_METHOD`, `CREDENTIAL_KEY`, `CREDENTIAL_PCRS` | setup-node, `edit-config.sh --migrate-credential` and `--reseal` | How the passphrase is kept (`credential` or `stdin`), the credential's key (`host+tpm2` or `host`) and its PCR binding. See [Passphrase delivery](#passphrase-delivery) |
| `RELEASE_TAG`, `DOCKER_IMAGE_DIGEST` | setup-node, update-node, edit-config | The release the node runs and, on a Docker install, its image digest |
| `LOG_TARGET`, `NODE_LOG_DIR` | setup-node; the observability add-on | Where the node logs (`journal` or `file`), and the directory for logs the node writes itself |
| `SSH_ALLOW_FROM`, `P2P_ALLOW_FROM` | firewall-setup | The source lists of [Firewall Setup](#firewall-setup) |
| `ENABLE_ALERTS` | setup-node, setup-alerts, remove-node | `true`, `pending` (asked for during setup, not enabled yet) or `false`; absent means off. See [Private alerts](#private-alerts-every-network) |
| `P2P_COMMITTEE` | firewall-setup | `on` while the [P2P committee allowlist](#p2p-committee-allowlist) is on, `off` after `--p2p-committee off`; absent reads as off, and a key set twice is refused |
| `P2P_PER_SOURCE` | firewall-setup | `off` after `--p2p-committee off` on a host with `P2P_ALLOW_FROM`: the P2P ports stay open to every address and the list only feeds the committee allowlist; `--p2p-from` or `--p2p-anywhere` removes it |

A `.node-meta` saved with CRLF line endings (edited on Windows, say) is read correctly, and the next script that writes a key rewrites the file with LF endings.

---

## Security Design

The scripts follow Linux security best practices:

- **Dedicated service user**: the node runs as a dedicated system user (default: `telcoin`) with no login shell and no sudo access. The user and group name can be customised during setup. The account owns only the data directory, so a compromised node process cannot reach your other files or accounts, or change its own binary, start script, unit or configuration.
- **Root-owned install**: the binary, the start script, the unit and everything under `/etc/telcoin` belong to root, and the scripts write them only through a temporary file and a rename after checking that no directory on the way is a symlink or writable by another account. See [System Layout](#system-layout).
- **Strict file permissions**: key files are mode 600 (readable only by the service user). The node-keys directory and the data directory are mode 700.
- **Passphrase never on a command line, in the unit or in the start script**: systemd hands the node its BLS passphrase from an encrypted credential, and the node reads it from its standard input. See [Passphrase delivery](#passphrase-delivery).
- **Systemd hardening**: a source, release or existing-binary install runs in a systemd sandbox: `NoNewPrivileges`, `ProtectSystem=strict` with the data directory the only writable path (plus the node log directory with observability on), `ProtectHome`, `PrivateTmp`, `PrivateDevices`, an empty capability set, `RestrictAddressFamilies`, `MemoryDenyWriteExecute` and a system-call filter, among others. A Docker install's container drops every capability, runs with `no-new-privileges`, a read-only root filesystem, a process limit and a memory cap. `check-node.sh` reports the unit's `systemd-analyze security` score.
- **Verified releases**: a script update installs only a release whose `MANIFEST` carries a good OpenPGP signature by a key in `lib/release-keys/`, and a node release is installed or run only after its signature by those same keys and its hashes check out. See [How updates are verified](#how-updates-are-verified).
- **RPC localhost only**: the RPC port defaults to 127.0.0.1 (localhost only). It is never exposed to the internet by default, and on mainnet `edit-config.sh` refuses to bind it to `0.0.0.0`; serve a public endpoint through Caddy instead.
- **CVE-2026-31431 check**: the setup scripts check for the Copy Fail mitigation during preflight and will not proceed until it is applied.

`sudo bash setup-node.sh --audit` and `sudo bash check-node.sh --audit` print a summary of the host's hardening without changing anything: the systemd version against the floor, how the passphrase is stored (never the value), whether a TPM2 is present, whether the data and config directories sit on an encrypted (dm-crypt) volume, core dump settings and `kernel.yama.ptrace_scope`. `check-node.sh --audit` exits 1 when any line warns.

### CVE-2026-31431 (Copy Fail)

A HIGH severity local privilege escalation vulnerability affecting all Linux kernels since 2017. A 732-byte Python script using only standard library modules can give any unprivileged local user a root shell — no race conditions, no kernel-specific offsets, 100% reliable.

The setup scripts detect whether the `algif_aead` kernel module is loaded or unblocked. If the mitigation has not been applied, the script stops and directs the operator to apply it before proceeding.

**Details and mitigation:** https://copy.fail

To apply the mitigation manually:
```bash
# Check current state
modprobe --showconfig | grep -q "install algif_aead /bin/false" && echo "BLOCKED" || echo "NOT BLOCKED"
grep -qE '^algif_aead ' /proc/modules && echo "LOADED" || echo "NOT LOADED"
```

See https://copy.fail for the official mitigation steps.

---

## Passphrase delivery

The BLS key passphrase is never on a command line, never in the unit (no `Environment=` line carries it) and never in the start script. The node reads it once, from its standard input.

`PASSPHRASE_METHOD` in `.node-meta` says how it is stored:

| Method | Stored in | Needs | Unit line |
|---|---|---|---|
| `credential` (the default) | `/etc/telcoin/bls-passphrase.cred`, root, mode 0600, encrypted by `systemd-creds` | systemd 250 or later with `systemd-creds`; on mainnet, systemd 255 (Ubuntu 24.04) | `LoadCredentialEncrypted=bls-passphrase:/etc/telcoin/bls-passphrase.cred` |
| `stdin` (interim, testnet and devnet only) | `/etc/telcoin/bls-passphrase`, root, mode 0600, plain text | systemd 247 | `LoadCredential=bls-passphrase:/etc/telcoin/bls-passphrase` |

When the node starts, systemd decrypts the credential (or copies the file) into the service's private credentials directory, `$CREDENTIALS_DIRECTORY`. The start script opens `$CREDENTIALS_DIRECTORY/bls-passphrase` as the node's standard input and runs the node with `--bls-passphrase-source stdin`; on a Docker install `docker run -i` hands the same input to the container. Neither the unit nor the start script holds the value, so `systemctl show`, `systemctl cat` and the start script reveal nothing. `check-node.sh` checks the unit's environment and the start script, and fails when either carries `TN_BLS_PASSPHRASE`.

The credential's key is recorded as `CREDENTIAL_KEY`:

- `host+tpm2` when `systemd-creds has-tpm2` finds a usable TPM2 (a TPM 2.0 chip, or a vTPM such as a GCP Shielded VM's). `systemd-creds` needs the libraries `libtss2-esys-3.0.2-0t64`, `libtss2-rc0t64` and `libtss2-mu-4.0.1-0t64` for that; when only they are missing, setup and `edit-config.sh` install them with `apt-get` (as root) and ask again, and a refusal names them with the install command. `--allow-no-tpm` is for a host with no TPM2. Decrypting needs both this host's key (`/var/lib/systemd/credential.secret`) and the TPM, so a copy of the disk or of a backup cannot be decrypted elsewhere.
- `host` when there is no usable TPM2. The host key alone encrypts it, so anyone who can read the whole disk can decrypt it. Mainnet refuses this unless setup (or the migration) gets `--allow-no-tpm`.

`--bind-pcrs <list>` (TPM PCR indexes joined by `+`, such as `7`) also binds a `host+tpm2` credential to those PCRs. A firmware or Secure Boot change that alters them stops the node from starting until `sudo bash edit-config.sh --reseal` encrypts it again. The encryption protects copies of the disk; it does not hide the passphrase from root on the running host, which can decrypt the credential the same way systemd does. Keep your offline copy of the passphrase: it is the only way back if the host is rebuilt or the TPM is reset.

Giving it to setup: interactive setup asks twice and never shows it. A `--json` keygen reads it from standard input with `--passphrase-stdin` (one line, read once, without echo; a trailing CR is dropped) or, as before, from `TN_BLS_PASSPHRASE`, which setup takes out of its own environment before it runs anything; giving both is an error. The passphrase may not be empty, hold a line break, or start or end with whitespace, and on mainnet it needs at least 16 bytes.

Changing or moving it (`edit-config.sh`, menu item 5, or the flags):

- `sudo bash edit-config.sh --migrate-credential` moves the node to the encrypted credential and the current start script and unit. It takes a `stdin` install once the host runs systemd 250 or later (255 on mainnet), an older install whose unit still holds the passphrase (`Environment="TN_BLS_PASSPHRASE=..."`, or a `docker run` written into the unit), and an install that used the retired TPM sealing. It reads the stored copy, or asks for the passphrase when none can be read. It restarts the node, waiting for the epoch boundary on a committee node (`--no-epoch-wait` skips the wait), and shreds the old copies once the node is back. Below systemd 250 (testnet and devnet only), a unit that holds the passphrase moves to the root-only file instead. Run it at a time you choose: a node whose unit still holds the passphrase refuses every other edit until it has run.
- `sudo bash edit-config.sh --reseal` encrypts the credential again with the host as it is now: after a TPM or firmware change, to add or drop a PCR binding (`--bind-pcrs <list>` or `--bind-pcrs none`), or to move between `host` and `host+tpm2`. When the old credential no longer decrypts, it asks for the passphrase. If the node does not come back, the old credential is put back.
- Menu item 5 also changes the stored passphrase.
- Before the first write, both flags and both items of menu item 5 run `keytool verify` to check that the passphrase opens the BLS key, on node releases whose keytool lists that command (telcoin-network #1730; none does yet, so today the run logs `keytool verify is not in this release; skipped` and goes on). Where it runs, a passphrase that does not open the key stops the action with nothing written: `<The new passphrase|The passphrase> does not open the BLS key in <data dir> (keytool verify, exit N); nothing was changed. Use the passphrase the key was created with.` A verify that cannot start stops it too (`keytool verify could not run (exit N); nothing was changed. Fix the cause and try again.`).

`--allow-no-tpm` and `--bind-pcrs` work with both flags as they do in setup.

### HashiCorp Vault (not set up by these scripts)

Vault is a dedicated secrets management server. The passphrase never touches the node server's disk: it is fetched from Vault with an authenticated API call at startup, Vault keeps an audit log of every access, and the secret can be rotated without touching the server. The scripts do not set this up. A hand-made start script would feed Vault's answer to the node's standard input, for example:

```bash
#!/bin/bash
# Sketch only. The scripts rewrite /usr/local/libexec/telcoin/tn-start on
# updates and edits, so a hand-made version has to be maintained by hand.
set -euo pipefail
exec < <(vault kv get -field=passphrase secret/telcoin/node)
exec /opt/telcoin/telcoin-network node --bls-passphrase-source stdin \
    --datadir /var/lib/telcoin --metrics 127.0.0.1:9101 \
    --log.stdout.format log-fmt -vvv --http
```

It costs a separate Vault server to run and maintain, which is more infrastructure than a single node operator needs.

---

## Firewall / Router Configuration

### P2P consensus ports
Open the P2P consensus ports — UDP/QUIC **49590** (primary) and **49594** (worker) by convention — on **every** node, not just ones that validate today. A node that later stakes and joins the committee behind a closed firewall is unreachable to its peers and silently misses consensus, so the ports are opened up front while the node is still just following consensus.

A node set up on other ports, or running more than one worker, needs its own ports open. `firewall-setup.sh` reads them from the node: the primary and worker 0 ports from the listener addresses the node starts with (`/etc/telcoin/node.env`, else the start script, else the unit), then from `node-info.yaml`, then the defaults; workers 1 and up from `node-info.yaml`. `check-node.sh` lists them too. To accept consensus traffic only from known peers, give `firewall-setup.sh` a source list with `--p2p-from` (see [Firewall Setup](#firewall-setup)).

**Linux firewall (ufw), default ports:**
```bash
sudo ufw allow 49590/udp
sudo ufw allow 49594/udp
```

**Router port forward (home/bare metal only):**
Forward the node's P2P ports (UDP 49590 and 49594 by default) from WAN to your server's local IP address. Cloud servers handle this via their network configuration.

The RPC port (8545) should **not** be opened to the internet, even for a public endpoint. reth stays on `127.0.0.1` and Caddy serves it on 443 (see [Public RPC endpoint](#public-rpc-endpoint-https--wss)).

### Health Monitoring (Uptime Kuma, testnet and devnet)
Health monitoring is an add-on of testnet and devnet. On a node that runs it, the Telcoin Association's Uptime Kuma monitor probes the health endpoint on TCP port 43174, so the port must be reachable **by the Association monitor, plus any optional operator-chosen IPs**. Restrict it to those source IPs rather than opening it to the whole internet (on `v0.16.0-adiri` the endpoint binds on all interfaces, so a firewall rule is its only protection):

```bash
sudo ufw allow from 104.155.184.201/32 to any port 43174 proto tcp
```

On testnet and devnet, `firewall-setup.sh` does this automatically, source-restricted to the monitor, when you run option 2 ("Enable firewall with recommended defaults"). To also expose it to **your own monitoring host(s)**, run `firewall-setup.sh` → "Manage node ports" → choice 2 ("Association monitor + your IPs"); your additions are persisted and survive a firewall reset. `firewall-setup.sh` never opens the port to every address, so don't run `sudo ufw allow 43174/tcp` by hand either.

From the next release a bare `--healthcheck <port>` binds `127.0.0.1` only. The scripts pass the bare port (`--healthcheck 43174`), so on a node that runs such a release the monitor cannot reach the endpoint, whatever `ufw` allows, until the flag carries an address: `--healthcheck 0.0.0.0:43174` for every interface (keep the source rule; the node logs a warning that begins `listener bound on every interface`), or `--healthcheck <address>:43174` with an address the host owns. `v0.16.0-adiri` does not accept the address form. The probes the scripts and the Node Manager UI run on the host reach a loopback bind either way. See [OPERATOR.md section 4.6](OPERATOR.md#46-testnet-add-ons).

A mainnet node runs no health endpoint: the add-ons refuse mainnet, `firewall-setup.sh` deletes any health-port rule there and keeps the port closed, and `check-node.sh` fails a mainnet node whose node command carries `--healthcheck`, unless `.node-meta` has `GATEWAY_UPSTREAM`: the flag is then the worker gateway's readiness port ([OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway)).

The push heartbeat of [Private alerts](#private-alerts-every-network) is the way forward for node alerts: it works on every network, mainnet included, opens no port, and alerts you rather than the Association.

---

## Private alerts (every network)

`setup-alerts.sh` puts a heartbeat on the node host. A systemd timer (`telcoin-heartbeat.timer`) runs `/usr/local/libexec/telcoin/tn-heartbeat` every 60 seconds; each run checks the node from the host and pushes its status, up or down with a reason, to up to five monitors you own: Uptime Kuma push monitors, healthchecks.io checks or JSON webhooks. The monitor alerts you on a down heartbeat and on silence, so a host that crashed or lost its network shows up too. Private alerts work on every network, mainnet included, open no inbound port, and do not involve the Telcoin Association: they are not one of the [Testnet Add-ons](#testnet-add-ons). The runbook is [OPERATOR.md section 4.14](OPERATOR.md#414-private-alerts).

```bash
# Menu: status, enable, change targets, test, refresh, disable
sudo bash ~/telcoin-node-scripts/setup-alerts.sh

# From a script: the targets on standard input, one "<provider> <url>" per line
printf 'kuma https://kuma.example.org/api/push/AbC123xyz\n' | sudo bash ~/telcoin-node-scripts/setup-alerts.sh --json --enable --targets-stdin

# After update-scripts says the heartbeat runner changed
sudo bash ~/telcoin-node-scripts/setup-alerts.sh --refresh
```

The checks run in this order, and the first that finds the node down gives the reason (`telcoin` stands for the node's service name):

| Check | Down reason | Default threshold |
|---|---|---|
| Node unit (`systemctl show`) | `service telcoin not found`; `service telcoin restarted after a failure (NRestarts N)`; `service telcoin inactive (dead)` (or `failed`, `auto-restart`); `service telcoin activating for Ns` (or `deactivating`) | At once; starting or stopping, 120 s in that state |
| Local RPC (`eth_chainId`) | `rpc 127.0.0.1:8545 not answering (refused)` (or `timeout`, `dns`, `http NNN`, `malformed`, `curl N`); `wrong chain: rpc reports N, expected M` | At once; 120 s after the unit started |
| Consensus header (`tn_latestConsensusHeader`) | `consensus stalled at header N for Ns`; `consensus header unreadable for Ns` when no header was ever read | The larger of 180 s and 3 x interval (`--stall-after`) |
| Node mode (`tn_nodeMode`) | `CvvInactive for Ns: committee member not voting` | The larger of 900 s and the stall threshold (`--inactive-after`) |
| Health endpoint (`/health/network`, only when the node serves one) | `health 503: node reports the network unreachable` | At once |

When the RPC does not answer, the checks after it are skipped. An up heartbeat reports the mode, block and epoch (`CvvActive block 1234567 epoch 42`); in the first 120 seconds after a start it reports `service telcoin restarting (activating, 30s)` or `starting: rpc not answering yet`. When the RPC answers but the tn namespace does not (`tn_nodeMode` or `tn_latestConsensusHeader` missing or unreadable), an up reason ends with ` (consensus check unavailable)`. A down reason does not change.

| Provider | URL to give | Each run sends |
|---|---|---|
| `kuma` | The push URL from the Kuma monitor's page. The query part (`?status=up&msg=OK&ping=`) is dropped, and the path must be `/api/push/<token>` | A GET with `status=up` or `status=down`, `msg=<reason>`, and `ping=<ms>` when the RPC answered |
| `healthchecks` | The check's ping URL. A trailing `/fail`, `/start` or `/log` is dropped; a query string or a fragment (`?` or `#`) is refused | A POST to the URL when up and to `<url>/fail` when down, with the body `up: <reason>` or `down: <reason>` |
| `webhook` | Any URL that takes a JSON POST, used as given | A POST of `{"status":"up","reason":"CvvActive block 1234567 epoch 42","node":"node-1","network":"testnet","mode":"CvvActive","block":1234567,"epoch":42,"ts":1762257600,"changed":false}`: exactly these keys in this order; `block` and `epoch` are `null` and `mode` is `unknown` when the node does not report them, `mode` reads `<mode> (consensus check unavailable)` when the RPC answers but the tn namespace does not (the state file keeps the plain mode), `node` is the label (`--label`, by default the host name) and `changed` is `true` when the status differs from the previous run's (and on the first run) |

A URL starts with `https://`; `http://` is taken for `127.0.0.1`, `[::1]` and `localhost`, and elsewhere only with `--allow-http`. It holds no quote, backslash or space, is at most 512 characters, and redirects are not followed. A push counts as accepted on a 2xx answer (from Kuma, one without `"ok":false`). Nothing else leaves the host: no key, no execution address, no log line. The URLs hold the monitors' tokens and are kept as secrets: in `/etc/telcoin/alerts/targets` (root 0600), handed to the runner as a systemd credential (`LoadCredential=targets:/etc/telcoin/alerts/targets`) and to curl through `-K` from a process substitution, never on a command line the scripts run (only your own `--target` puts one there, and it warns), in the journal, the state file, `.node-meta` or a JSON event. Everywhere else a target is shown as `kind@host` (`kuma@kuma.example.org`).

An enable (menu item 2, or `--enable`) first checks that the node is installed, that systemd is 247 or later and that the node command has `--http` (`The node command has no --http, so the runner cannot read the local RPC; add it with edit-config.sh and run this again. Nothing was changed.`). It writes the files below, sends a test heartbeat and only when a target accepts it starts the timer and records `ENABLE_ALERTS=true`; otherwise it removes what it wrote and leaves `.node-meta` as it was (`No target accepted the test heartbeat; private alerts were not enabled. Check the URLs and run this again.`). Changing the targets replaces the whole list and puts the old one back when no target accepts the test (`No target accepted the test heartbeat; the previous targets were put back.`). `--interval` (default 60, 30 to 3600), `--stall-after` (default max(180, 3 x interval); at least the interval + 30, at most 86400), `--inactive-after` (default max(900, stall); at least the stall threshold, at most 86400) and `--label` tune an `--enable` run; the menu asks only the interval and derives the two thresholds the same way. On a node whose alerts are on, those four given with `--enable` (with or without targets) or with `--refresh` replace the stored values and restart the timer, and a `--json` run's `done` lists `alerts:refreshed`, so `--refresh --interval 120` changes the interval and `--refresh --label X` the label without a disable; one left out keeps its stored value, except that with `--interval` a threshold left out is derived from the new interval as above, even a custom one. `setup-node.sh` asks `Set up private alerts once the node is running?` on every network; a yes records `ENABLE_ALERTS=pending`, and setup runs `setup-alerts.sh --enable` at the end once the node runs. Set the monitor's heartbeat interval to about twice the push interval with 1-2 retries: a node update or a restart you run yourself shows as a short down. A disable (menu item 6, or `--json --disable`) removes everything below, sets `ENABLE_ALERTS=false` and prints `Pause or delete this node's monitor: a push monitor alerts on silence.`; pause the monitor first.

| Path | Owner, mode | Holds |
|---|---|---|
| `/usr/local/libexec/telcoin/tn-heartbeat` | root 0755 | The runner, installed from `lib/tn-heartbeat.sh` after `bash -n`. It sources nothing |
| `/etc/systemd/system/telcoin-heartbeat.service` | root 0644 | A oneshot service with `DynamicUser=yes`, `LoadCredential=` for the targets, `StateDirectory=telcoin-heartbeat`, `ProtectSystem=strict`, no capabilities, `InaccessiblePaths=` for the data directory and the passphrase files, `MemoryMax=64M`, `CPUQuota=20%` and `SyslogIdentifier=tn-heartbeat`; its one root step, `ExecStartPre=-+/bin/sh -c '...'`, writes the node service's state to `/run/telcoin/heartbeat-service` for the runner |
| `/etc/systemd/system/telcoin-heartbeat.timer` | root 0644 | `OnBootSec=120`, `OnUnitActiveSec=<interval>`, `AccuracySec=5` |
| `/etc/telcoin/alerts/targets` | root 0600 | The targets, at most five lines, in `/etc/telcoin/alerts/` (root 0755) |
| `/etc/telcoin/alerts/alerts.env` | root 0644 | `ALERTS_SERVICE`, `ALERTS_RPC_URL`, `ALERTS_NETWORK`, `ALERTS_CHAIN_ID`, `ALERTS_LABEL`, `ALERTS_HEALTH_PORT`, `ALERTS_INTERVAL`, `ALERTS_STALL_AFTER`, `ALERTS_INACTIVE_AFTER`, `ALERTS_RESTART_GRACE`. No URL |
| `/var/lib/private/telcoin-heartbeat/state` | the dynamic user (on disk `nobody` (65534) with systemd 257 or later), directory 0700 | `key=value` lines the runner keeps between runs (never sourced, never a URL) |
| `/run/telcoin/heartbeat-service` | root 0644 | The node service's `systemctl show` (`LoadState`, `ActiveState`, `SubState`, `NRestarts` and two timestamps), rewritten by the service as root before each run and read by the runner, because a dynamic user cannot reach the system bus. Never sourced; without it the runner asks `systemctl show` itself |
| `ENABLE_ALERTS` in `.node-meta` | | `true`, `pending` or `false`; absent means off |

Enable, change, test, refresh and disable take the update lock, never stop or restart the node (so they run neither the quorum check nor the epoch wait), and make the host baseline again after a change on a host that has one; the status needs neither root nor the lock (when it cannot read `.node-meta`, as without root, on a host with the timer unit it says `Private alerts: unknown (run with sudo)`, `"enabled":null` in JSON, and tells on from off with `systemctl is-enabled telcoin-heartbeat.timer`). `check-node.sh` runs the same status and counts its issues: the alerts on but the timer inactive or missing, no run recorded or a last run older than 3 x interval + 30 s, every push failed or none recorded, a targets file missing or not `0600 root:root`, `ENABLE_ALERTS` set twice, a runner missing or of another version than the scripts' copy, an `alerts.env` missing or out of step with the node's service or RPC address. Each warning names its fix, most often `sudo bash setup-alerts.sh --refresh`. Its ownership check covers the runner and `/etc/telcoin/alerts`. `remove-node.sh` removes the alerts before it stops the node. When an update changes `lib/tn-heartbeat.sh` or `lib/alerts.sh` on a host with the timer, `update-scripts.sh` prints `The heartbeat runner or its library changed. Reinstall them on the host:` and the `setup-alerts.sh --refresh` command; it never runs `sudo` itself. The runner logs one line per run (`journalctl -u telcoin-heartbeat -n 20`), such as `up: CvvActive block 1234567 epoch 42 | 1 kuma@kuma.example.org ok 200`, after a `status <old> -> <new>: <reason>` line when the status changed and before `every target failed` when no target accepted, and exits 0 when a target accepted, 1 when every target failed (the timer keeps running it) and 2 on a configuration error. The `--json` forms and exit codes of `setup-alerts.sh` are in [OPERATOR.md section 7.3](OPERATOR.md#73-other-scripts).

---

## Validator Onboarding Flow

Setting up a validator involves both off-chain (node setup) and on-chain (contract interaction) steps. The setup script handles the off-chain steps and guides you through what is needed on-chain.

The Telcoin Network documentation at https://docs.telcoin.network/ also covers staking, but its `stake` and `unstake` signatures are out of date; use the commands below. The runbook walks through the same steps with shell variables and a calldata check: [OPERATOR.md, Validators: stake and activate](OPERATOR.md#6-validators-stake-and-activate). Once the node has keys, `prepare-stake.sh` does the checks of Steps 2 and 3 on the node (whitelist, stake amount, balance, calldata), simulates the stake, and prints the exact `cast send` commands for Steps 3 and 5; see [Prepare to stake](#prepare-to-stake).

The commands below use the testnet RPC, `https://rpc.adiri.tel`. On mainnet, use the mainnet RPC, `https://rpc.telcoin.network` (chain 731), in its place.

### Full Process

**Step 1 — Generate keys and set up node (script handles this)**
Run `setup-node.sh`. The script installs the binary, generates your BLS keys, copies chain configs, and starts the node service.

**Step 2 — Request Governance Approval (operator action)**
Submit your ECDSA validator address to the Telcoin Association for off-chain verification. You do NOT need to send your node-info.yaml — just your address. Upon approval, governance calls `mint(validatorAddress)` on the ConsensusRegistry contract.

Verify you have received your ConsensusNFT:
```bash
cast call 0x07E17e17E17e17E17e17E17E17E17e17e17E17e1 \
  "balanceOf(address)(uint256)" \
  <VALIDATOR_ADDRESS> \
  --rpc-url <RPC_URL>
```

**Step 3 — Stake your TEL (operator action)**
Once whitelisted, export the stake calldata on the node. The keytool reads only `node-info.yaml`; it needs neither the passphrase nor the private keys, and the BLS keys never leave the node. It still insists on a passphrase source, so pass `--bls-passphrase-source no-passphrase` (without it, and without `TN_BLS_PASSPHRASE`, it exits 1). `-q` keeps its log line off stdout, so the output is the calldata alone. Both global flags go before `keytool`:

```bash
sudo /opt/telcoin/telcoin-network -q --bls-passphrase-source no-passphrase \
  keytool export-staking-args \
  --node-info /var/lib/telcoin/node-info.yaml --calldata
```

Docker installs run the same keytool from the node's image ([command in the runbook](OPERATOR.md#610-stake-by-hand)). Copy the `0x...` output to the machine that holds your wallet, read the stake amount, and send the calldata with exactly that value:

```bash
# Stake amount in wei: read the current stake version, then the first value stakeConfig returns
cast call 0x07E17e17E17e17E17e17E17E17E17e17e17E17e1 \
  "getCurrentStakeVersion()(uint8)" --rpc-url https://rpc.adiri.tel
cast call 0x07E17e17E17e17E17e17E17E17E17e17e17E17e1 \
  "stakeConfig(uint8)(uint256,uint256,uint256,uint32)" <VERSION> \
  --rpc-url https://rpc.adiri.tel

# Submit stake: the calldata encodes stake(bytes,(bytes))
cast send 0x07E17e17E17e17E17e17E17E17E17e17e17E17e1 <CALLDATA> \
  --value <STAKE_AMOUNT> \
  --from <VALIDATOR_ADDRESS> --ledger \
  --rpc-url https://rpc.adiri.tel
```

Use `--trezor` for a Trezor. For a key in software, `--account <name>` signs with an encrypted keystore you create once with `cast wallet import <name> --interactive`; `--interactive` asks for the raw key each time, so prefer a hardware wallet or a keystore for a funded validator address. Never use `--private-key`: the key would be on cast's command line, where any user of that machine can read it with `ps`.

**Step 4 — Sync your node**
Wait for the node to catch up with the network. `eth_syncing` always returns `false` on Telcoin Network, so don't use it. Run the health check, which compares your node's block height with the public RPC, until it reports `All checks passed -- node is healthy and caught up`:
```bash
sudo bash ~/telcoin-node-scripts/check-node.sh
```

**Step 5 — Activate (operator action)**
Once synced, call `activate()` to enter the activation queue:
```bash
cast send 0x07E17e17E17e17E17e17E17E17E17e17e17E17e1 \
  "activate()" \
  --from <VALIDATOR_ADDRESS> --ledger \
  --rpc-url https://rpc.adiri.tel
```

**Step 6 — Go active (automatic)**
At the next epoch boundary your status changes to Active, which makes the validator eligible for committee seats. The earliest seat comes two epochs after that: `activate()` mined in epoch E makes the validator active at E+1, with its earliest committee seat at E+3. `check-node.sh` shows the activation epoch, the earliest seat and whether the node is in the committee for this epoch or the next two. It votes only in epochs where it holds a seat; between seats `tn_nodeMode` reports `Observer`, which is normal.

**Leaving later (operator action)**
Call `beginExit()` while Active. The status moves to PendingExit and the protocol exits you once no current or upcoming committee needs you. When the status reads Exited, wait one more epoch (`check-node.sh --address` says when `unstake()` becomes eligible), then reclaim the stake with `unstake(address,bool)` and `false` as the second argument:
```bash
cast send 0x07E17e17E17e17E17e17E17E17E17e17e17E17e1 \
  "beginExit()" \
  --from <VALIDATOR_ADDRESS> --ledger \
  --rpc-url https://rpc.adiri.tel

# once Exited, one epoch later
cast send 0x07E17e17E17e17E17e17E17E17E17e17e17E17e1 \
  "unstake(address,bool)" <VALIDATOR_ADDRESS> false \
  --from <VALIDATOR_ADDRESS> --ledger \
  --rpc-url https://rpc.adiri.tel
```
`unstake` retires the validator permanently and burns its ConsensusNFT. The address cannot stake again; validating again needs new keys and a new NFT.

### Checking Your Status

```bash
sudo bash ~/telcoin-node-scripts/check-node.sh --address 0xYOUR_VALIDATOR_ADDRESS
```

| Status | Meaning | Next Action |
|---|---|---|
| No NFT found | Not yet whitelisted | Submit address to Telcoin Association |
| 0 Undefined | NFT minted, not staked | Run `prepare-stake.sh`, then stake (Step 3) |
| 1 Staked | Staked, not activated | Call `activate()` once synced |
| 2 PendingActivation | Activation queued | Wait for the next epoch boundary |
| 3 Active | Eligible for committee seats | No action needed; keep the node healthy |
| 4 PendingExit | `beginExit()` called | Wait for the protocol to exit you |
| 5 Exited | Out of the validator set | Wait one more epoch, then call `unstake(address,bool)` with `false` |
| Retired (6 with `isRetired` set) | `unstake` ran: stake returned, NFT burned | None; this address cannot stake again |

Statuses 1 to 4 count as a staked validator for `update-node.sh` and the web UI; everything else is treated as not staked. `check-node.sh` decides whether a node missing from the consensus headers is an error from its committee membership, not from the status alone (see [Health Check](#health-check)).

---

## Prepare to stake

`prepare-stake.sh` checks, on the node, everything the stake transaction depends on, then prints the commands to send it. It never reads, asks for or prints a private key, and it never sends a transaction: run the printed commands on the machine that holds the validator wallet.

```bash
sudo bash ~/telcoin-node-scripts/prepare-stake.sh
sudo bash ~/telcoin-node-scripts/prepare-stake.sh --network-rpc https://rpc.adiri.tel
sudo bash ~/telcoin-node-scripts/prepare-stake.sh --json
```

It checks, in this order, and prints each step:

1. The network RPC serves the node's chain. The chain comes from `--network <testnet|mainnet|devnet>` or `NETWORK` in `.node-meta`. With neither, the run exits 1; a `--network` that differs from the record exits 1, and a host recorded for mainnet refuses another network. The default RPC is that network's public RPC: testnet `https://rpc.adiri.tel`, mainnet `https://rpc.telcoin.network`, devnet `https://rpc.devnet.telcoin.network`. `--network-rpc <URL>` overrides it. An RPC that serves another chain stops the run before anything else. The local node's `eth_chainId` must be the same chain: another chain exits 2, and a local RPC that does not answer is a warning.
2. The validator address, read from `node-info.yaml` and shown EIP-55 checksummed. It warns when `.node-meta` records a different address.
3. The governance whitelist: the address holds the ConsensusNFT (`balanceOf`).
4. The validator status (`getValidator`). A staked address gets the `activate()` step only; any later status is reported and the run ends with "nothing to do".
5. The stake amount the registry asks for now, `stakeConfig(getCurrentStakeVersion())`, in TEL and wei.
6. The address's TEL balance against the stake plus gas.
7. The `stake()` calldata, exported by the node's own keytool.
8. A simulation of `stake()` from the address (`eth_estimateGas`). A revert is named (InvalidProofOfPossession, DuplicateBLSPubkey, InvalidStakeAmount, InvalidStatus, a paused registry and more) together with what to do about it. A simulation that did not run (an RPC error, a timeout or a malformed answer) ends the run with "Not ready: the simulation did not run" and exit 3. `--skip-simulation` skips the simulation with a warning and prints the commands.
9. How far the local node trails the network. More than 50 blocks behind is a warning.

Then it prints the `cast send` commands for `stake()` and `activate()` with the network RPC, signing with `--ledger`, and the epoch arithmetic: `activate()` mined in epoch E makes the validator active at E+1, with its earliest committee seat at E+3. A note after the commands names the other key sources: `--trezor` for a Trezor, `--account <name>` for an encrypted keystore created once with `cast wallet import <name> --interactive`, or `--interactive` to paste the key when cast asks. It also says never to use `--private-key`, which would put the key on cast's command line, where any user of that machine can read it with `ps`.

`--json` sends the human output to stderr and prints one JSON object on stdout at the end, holding every value the run read, `local_chain_id` included. `simulation` is `skipped` after `--skip-simulation`.

| Exit code | Meaning |
|---|---|
| 0 | Ready to stake, staked and ready to activate, nothing to do, or rotated ("Rotated: node-info.yaml now names 0x...") |
| 1 | Usage or environment: a bad flag, not root, no `node-info.yaml`, no way to run keytool, no passphrase, a restart that failed; no `--network` and no `NETWORK` in `.node-meta`, a `--network` that differs from the record, or another network on a host recorded for mainnet |
| 2 | The network RPC could not be reached or serves another chain, the local node serves another chain, or the on-chain state could not be read; or keytool ran but could not export the `stake()` calldata ("keytool could not export the stake() calldata ...", with keytool's own error) |
| 3 | Not ready or refused: not whitelisted, short of TEL, the simulation reverts or did not run ("Not ready: the simulation did not run"), a rotation that cannot be done now, or a rotation declined at the confirmation ("Cancelled: nothing changed.") |
| 4 | The rotation failed and `node-info.yaml` was put back |
| 130, 143, 129 | Interrupted by Ctrl-C, SIGTERM or SIGHUP (`state` is `interrupted` in `--json`) |

The script needs the `lib/common.sh` shipped with it; with an older library it stops and says to run `update-scripts.sh`. Its first root run on a testnet host laid out by an older release moves the host to the root-owned layout (see [System Layout](#system-layout)).

### Staking from another address

The execution address is signed into the node's proof of possession. To stake from a different address before anything has staked, keep the keys and re-sign:

```bash
sudo bash ~/telcoin-node-scripts/prepare-stake.sh --rotate-address 0xNEW_ADDRESS
```

This runs keytool `generate pop` for the new address with the same BLS key, keeps a backup of `node-info.yaml` beside it, records the address as `VALIDATOR_ADDRESS` in `.node-meta`, and restarts the node (a committee node waits for the epoch boundary first; see [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary)). `--yes` skips the confirmation and is required with `--json`; `--no-restart` leaves the restart to you. If the re-sign fails, `node-info.yaml` is put back (exit 4).

An interrupted rotation (Ctrl-C, SIGTERM or SIGHUP) never leaves a half-written file. While the proof of possession is being signed, the script lets keytool finish, puts `node-info.yaml` back from the backup, releases the update lock and exits 130, 143 or 129. Once the re-signed file has passed its checks, an interruption leaves it in place and the script prints how to finish: "To finish, run: sudo bash prepare-stake.sh --rotate-address <0xNEW> --yes". That run signs the proof of possession again (so it needs the passphrase), records the address and restarts the node.

Rotation is refused (exit 3) once the current address has any stake status or is retired, because a registered BLS key cannot move to another address; when the new address has staked or is retired; and while `update-node.sh` is applying an update ("Refused: an update is in progress (PID N); try again when it has finished.").

Rotation needs the BLS key passphrase. It comes from `TN_BLS_PASSPHRASE`, else the `bls-passphrase` file in the config directory, else a prompt on the terminal. sudo drops `TN_BLS_PASSPHRASE` unless you run `sudo --preserve-env=TN_BLS_PASSPHRASE`. The file is used only when it is mode 600 or stricter; a file other users can read is skipped with a warning. An install that keeps the passphrase as the encrypted credential has no plaintext file, so use the variable or the prompt. The passphrase reaches keytool only on its standard input, never on a command line or in its environment, and keytool runs as the service user.

---

## Health Check

Run at any time after setup to verify your node is healthy:

```bash
# Health check for the local node
sudo bash ~/telcoin-node-scripts/check-node.sh

# Include validator on-chain status (queries the ConsensusRegistry contract)
sudo bash ~/telcoin-node-scripts/check-node.sh --address 0xYOUR_VALIDATOR_ADDRESS

# Compare against a different network RPC (default: the public RPC of the network in
# .node-meta, testnet https://rpc.adiri.tel; none when the network is unknown)
sudo bash ~/telcoin-node-scripts/check-node.sh --network-rpc https://rpc.example.org

# Skip the network RPC query (fully local / air-gapped diagnostics)
sudo bash ~/telcoin-node-scripts/check-node.sh --no-network

# The report on stderr and one JSON object on stdout at the end
sudo bash ~/telcoin-node-scripts/check-node.sh --json

# Custom local RPC endpoint or service name
sudo bash ~/telcoin-node-scripts/check-node.sh --rpc http://127.0.0.1:8545 --service telcoin

# Only audit the host's node security settings; exits 1 on any warning
sudo bash ~/telcoin-node-scripts/check-node.sh --audit
```

Run it with `sudo`. `/etc/telcoin/.node-meta` is root-only (mode 600), and without root the script can't read the recorded network, execution address, data directory, RPC port or public RPC domain. There is no `--validator` or `--observer` switch any more: the script still accepts both, prints a note and ignores them. A value flag given without its value (`--rpc` as the last argument, say) prints a usage error.

The full check exits 0 when it found no issue and 1 when it found one or more, so a cron job or a runbook can key on it. `--audit` keeps its own exit status. The reference RPC is the public RPC of the node's network (`https://rpc.telcoin.network` on mainnet) unless `--network-rpc <URL>` names another, and a reference RPC that serves another chain than the node's is refused and counts as an issue.

`--json` sends the report to stderr and prints one JSON object on stdout at the end: `event`, `ok`, `exit`, `verdict` (`healthy`, `catching-up`, `issues`, or `aborted` when the run ends before the verdict), `health_issues`, `script_version`, `network`, `expected_chain_id`, `network_queried`, `network_rpc`, `network_chain_id`, `network_wrong_chain`, `network_probe_failed`, `service`, `service_active`, `restarts`, `local_rpc`, `local_rpc_mode`, `local_chain_id`, `consensus_block`, `consensus_tip_age`, `consensus_tip_stale`, `evm_lag`, `catching_up`, `gateway_only`, `address` and `skipped_checks` (a list). Every field is present; block numbers and lags are strings, and a value the run did not reach is `null`. `--json` does not apply to `--audit`.

The health check verifies:
- **Network**, a `Network:` header line names the network from `.node-meta` (testnet, devnet or mainnet), its chain ID and where that came from. The local chain ID must match that network's; with no network recorded, any Telcoin chain ID (2017, 731, 32285) passes with a note. When the network RPC itself serves another chain than the node's, the report refuses the comparison with an error that names chain X, instead of blaming the node. A comparison that did not run (another chain, or a failed probe) counts as an issue; `--no-network` is the way to a local-only check.
- **Execution address** — compares `VALIDATOR_ADDRESS` in `.node-meta` with the address the node runs with (its `tn_info` answer, else `node-info.yaml` on disk) and warns near the top of the report when they differ, also with `--no-network` or the local RPC down. The warning says what to do: restart the node when `node-info.yaml` already holds the `.node-meta` address (as after `prepare-stake.sh --rotate-address --no-restart`); otherwise restart it if you rotated with `--no-restart`, or set `VALIDATOR_ADDRESS` in `.node-meta` to the node's address.
- **Systemd service status**, running, with restart-loop detection (more than 5 restarts is a health issue). The section also lists what the node runs (Docker image or binary), its bootstrap peers and state export when set, its P2P ports and the RPC URLs it advertises.
- **Local RPC mode**, classified as `HEALTHY`, `SLOW` (responding but >6s), `DISABLED` (HTTP 200 but `-32601 method not found`), or `DOWN` (connection refused). Previously all four looked the same. `DOWN` and `DISABLED` count as health issues: the execution checks cannot run.
- **Network consensus state** — queries the network RPC (the public RPC of the network in `.node-meta`, `https://rpc.adiri.tel` on testnet and `https://rpc.telcoin.network` on mainnet, unless `--network-rpc` says otherwise) for ground truth: current block, epoch, how many authors the latest commit has ("N authors in the latest commit"), and how fresh that commit is. The header's `Network RPC:` line says whose endpoint it is (`https://rpc.telcoin.network (mainnet public RPC)`, `<url> (--network-rpc, for testnet)`). When the network is unknown (no `NETWORK` in `.node-meta` and no Telcoin chain ID from the local RPC) and no `--network-rpc` is given, nothing is compared: `Network RPC:  none (network unknown; give --network-rpc URL to compare)`, then `Network query skipped (network unknown; give --network-rpc URL to compare)`, and the sections that fall back to the local view give that reason. It does not count as an issue.
- **Local consensus state**, calls `tn_latestConsensusHeader` on the local node and applies the freshness contract: `block == 0` → ERROR (fully stalled), commit-timestamp age > 60s → WARN (stale, a health issue), else OK. Also reports lag vs network in blocks.
- **Author presence** — checks whether your authority ID appears in the latest commit's consensus headers. Catches the failure mode where a validator is running (systemd green, RPC up) but silent (not authoring headers). The authority ID comes from the node's own `tn_info` answer; `--authority-id <BASE58>` is the fallback when the local node does not answer, and the report says which one it used, or why it has none (for example the local RPC is DOWN, or `tn_info` has no `authority_id`). What absence means depends on on-chain committee membership for the current epoch: an error for a member, expected for anyone else. When membership cannot be read, absence is an error only for an Active or PendingExit validator whose node does not report `Observer`, judged by the stake status of the node's own address (from `tn_info` or `node-info.yaml`, never `.node-meta` or `--address`). With the network RPC down, the check uses the latest commit the local node has seen.
- **Epoch and committee** — the epoch ID, the time to the next boundary and its UTC time, the committee size from the chain ("Committee of epoch E: N members (on-chain)", which can be more than the authors in the latest commit), committee membership for this epoch and the next two, and for a staked validator the activation epoch and the earliest committee seat (activation + 2). It warns when a committee member reports `Observer`, and says to let the node catch up when its epoch is behind, or else to look in the node log (`journalctl -u <svc> -n 200`). It compares the node's worker count with the required count (`WorkerConfigs.numWorkers()`, 1 on testnet today); fewer workers than required is a health issue, and because workers are fixed when the keys are generated and no script adds one, the report says to email support@telcoin.org before the node is due for a committee seat. When the node runs more than one worker, each extra worker's RPC and WebSocket ports are probed. On mainnet, a node whose stake status is Staked, PendingActivation, Active or PendingExit gets a warning when its admission mode (`ADMISSION_MODE` in `.node-meta`, else `admission.mode` in `network-config`) is not closed, with the `edit-config.sh --set admission=closed` command; it never counts as an issue ([OPERATOR.md section 2.9](OPERATOR.md#29-node-admission)).
- **Reputation score** — your own score from `sub_dag.reputation_scores.scores_per_authority` (the singular `reputation_score` of older releases is read as a fallback) alongside the committee average. Flags scores below half-average.
- **Validator on-chain status** — uses the address from `--address`, or the execution address recorded in `.node-meta`, to call the ConsensusRegistry contract and report your validator state (Undefined / Staked / PendingActivation / Active / etc.) with the next step. An Exited validator is told whether `unstake()` is eligible now. When the status cannot be read, the report gives the reason (for example `http 429`).
- **Consensus role** — prints `Consensus role: CvvActive`, `CvvInactive` or `Observer` from `tn_nodeMode` when the node binary supports it. Informational; it never changes the verdict.
- **Legacy `--observer` flag** — warns when the node's launch file still passes `--observer`, which `v0.16.0-adiri` and later reject at startup (exit status 2). `update-node.sh` strips it when it updates to `v0.15.0-adiri` or later.
- **Public RPC** — on a node with a public RPC domain, see [Check it](#check-it). It also warns when the Caddy site predates block v2 (with the command that refreshes it) and when `--http.api` or `--ws.api` names `debug`, `trace` or `admin`. A list that starts with `all` is not warned about: the node reads it as plain `all` and ignores the rest (see [Public node tuning](#public-node-tuning)).
- **Script release** — the last block, `Checking the script release...`, reads the installed release record (`MANIFEST` beside the scripts): `Scripts release: <tag> (serial <n>), released <date>, <age>` and `Scripts release expires <date> (in N days)`. An expired release (`Scripts release <tag> expired N days ago (on <date>): a newer signed release is overdue.`, with `Check for it: bash <dir>/update-scripts.sh --check`) and a missing record (`No signed release installed: <dir> has no MANIFEST record.`) are warnings. It checks no signature, makes no network call and never adds to the issue count.
- **Disk space** — uses the actual data directory from `/etc/telcoin/.node-meta` (falls back to `/var/lib/telcoin`), so the check reports usage on whichever mount actually holds chain data — not just the default. On macOS it reads `df -Pk`.
- **Host security** — the [ownership layout](#system-layout) (an old layout warns on testnet and fails on mainnet; layout 2 is compared path by path), how the passphrase reaches the node (a failure when the unit's environment or the start script carries `TN_BLS_PASSPHRASE`), the unit's sandbox and its `systemd-analyze security` score, a cleartext `bls.key` (a failure without `bls.kw`, a warning beside it), the update lock (who holds it), and, on mainnet, that the testnet health monitor is off (with `GATEWAY_UPSTREAM` in `.node-meta`, a `--healthcheck` on the node line is the worker gateway's readiness port and passes).
- **Memory** — total / available / percent used. On macOS, which has no `/proc/meminfo`, the memory check is skipped with a note and a CPU line shows the physical core count, so the report still runs to the end.

On a host with a worker gateway, the report checks the gateway (`Checking the worker gateway...`) and, when Caddy fronts it, its public edge (`Checking the worker gateway's public edge (Caddy)...`): `/ready`, which counts as an issue on a host with no node; the name's DNS, through `install-caddy.sh --phase=gateway-check-dns`; `GET https://<name>/health` through Caddy on the host, over a verified certificate, with a warning when the certificate expires within 14 days; and `ufw` allowing 80/tcp and 443/tcp from anywhere. The cloud's own firewall rules cannot be seen from the host, and the report says so. On a validator behind a gateway it checks the `ufw` rules for the gateway host, the RPC and health binds and the advertised URL, which on mainnet must be the gateway's `https` URL with no WebSocket URL or the report counts an issue. See [OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway).

With an older `lib/common.sh`, the report warns once in its header, names the checks it skips and runs the rest.

### Why RPC instead of log files?

Earlier versions of `check-node.sh` grepped the node log file for fixed string markers like `peer metrics heartbeat` and `got new consensus`. That approach was fragile (any change to the node binary's log format silently broke it) and gave misleading output — for example a "P2P peers since startup" metric whose label was wrong and whose count had no time window. As of v1.1.31 the script uses `tn_latestConsensusHeader` directly, which is stable, accurate, and works whether or not the node writes a parseable log file.

The author-presence check is the most useful signal — it answers the question *"is the network actually seeing my node participate?"* using the network's own consensus headers as the source of truth. With the local RPC closed off, the node cannot report its authority ID, so pass it with `--authority-id`; the check then runs on the network's headers alone.

---

## Firewall Setup

After setting up your node, run the firewall setup script to harden your server. This script can be run at any time — both to apply changes and to view the current state of your firewall.

```bash
sudo bash ~/telcoin-node-scripts/firewall-setup.sh
```

The script is menu-driven and interactive. It never makes changes without explicit confirmation.

### What it covers

**View current status** — run this at any time to get a full overview of your firewall state, SSH configuration, open ports, and any security warnings. No changes are made. It names the installed node service (`telcoin.service`, or the legacy unit) and reports each P2P port with its label, for example "UDP 51000 is open (primary)". Before firewall-setup 1.6.0 this view stopped right after "Firewall is active" on any box with ufw active; update the scripts if yours still does. When `ufw status verbose` itself fails, the default incoming policy reads as unknown and the view carries on.

**Enable firewall with recommended defaults** — sets default deny inbound, allow outbound, and keeps SSH accessible. When Caddy serves the public RPC endpoint or the dashboard on the box, it allows TCP 80 and 443 before it turns ufw on, so the site stays reachable; the plan shown before the confirmation lists them. Every input (the sshd ports, the source lists, the P2P ports) is checked before anything changes, and the ufw rule files are saved first. The allow rules go in before the default deny, and ufw is turned on last. When a step fails (a `ufw allow` that errors, say), the script names the step and its exit code and puts the saved rules back; Ctrl-C, SIGTERM or SIGHUP during the change does the same. Always do this before restricting SSH access.

**Manage SSH access** — disable password authentication (keys only), disable root login, change SSH port. Each option shows the current state and warns clearly before making any changes. The two hardening options write the drop-in `/etc/ssh/sshd_config.d/00-telcoin-hardening.conf` (root, mode 0644) rather than editing `sshd_config`: the `00-` prefix sorts before cloud-init's `50-cloud-init.conf`, and sshd keeps the first value it reads. `sshd -t` checks the result before sshd is reloaded, and a failed check puts the previous drop-in back. The script warns when `sshd_config` has no `Include` line for `sshd_config.d`, because the drop-in then has no effect.

**Manage node ports** — opens the node's P2P consensus ports inbound on every node and manages the health port. The ports follow the node: the primary and worker 0 ports come from the listener addresses the node starts with (`/etc/telcoin/node.env`, else the start script, else the unit), then from `node-info.yaml`, then the defaults 49590 and 49594; workers 1 and up come from `node-info.yaml`. It doesn't toggle TCP 80/443: `install-caddy.sh` adds the rules when it enables the public RPC endpoint or the dashboard (both served by Caddy), and removes them when the last site is disabled.

**Manage trusted IP whitelist** — add or remove specific IP addresses or CIDR ranges that are allowed SSH access. Shows your current session IP so you don't accidentally lock yourself out.

### Source lists: `--ssh-from` and `--p2p-from`

By default SSH and the P2P ports accept every address. Two flags narrow them, in the menu and with `--enable` or `--reset`:

```bash
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --enable --ssh-from 203.0.113.0/24,198.51.100.7
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --enable --p2p-from /root/tn-peers.txt
```

- `--ssh-from CIDR[,CIDR]` or `--ssh-from FILE` limits SSH to those sources. On a Google Compute Engine VM the IAP range `35.235.240.0/20` is added, so the console's SSH keeps working; on a testnet host in the VPN add-on the overlay admin range is added too.
- `--p2p-from CIDR[,CIDR]` or `--p2p-from FILE` allows the P2P ports from those sources only and removes the open rule for each port.
- A file holds one or more entries per line, separated by commas; `#` starts a comment. Every entry must be an address or a CIDR of /8 or narrower, without leading zeros; the first bad entry stops the run before anything changes. An IPv6 entry must parse as Rust's `Ipv6Addr` parses it (`tn-p2p-allow-sync` reads `P2P_ALLOW_FROM` with that grammar): eight groups of 1 to 4 hex digits, or fewer around one `::`, with no zone (`%eth0`), brackets or dotted IPv4 tail (write `::ffff:192.0.2.1` as `::ffff:c000:201`), so a typo such as `2001:db8:::1` or `2001:db8::12345` is refused before anything is written.
- The lists are stored in `.node-meta` as `SSH_ALLOW_FROM` and `P2P_ALLOW_FROM` and used by later runs. A new list replaces the stored one and deletes the rules of the sources it drops. `--ssh-anywhere` and `--p2p-anywhere` drop a stored list; neither can be combined with its `--*-from` flag.
- After `--p2p-committee off` the stored P2P list is set aside (`P2P_PER_SOURCE=off`, see [P2P committee allowlist](#p2p-committee-allowlist)): later runs keep the P2P ports open to every address until `--p2p-from` gives a list again.
- **Mainnet refuses to enable the firewall without an SSH source list**: give `--ssh-from` (or have `SSH_ALLOW_FROM` stored), or pass `--ssh-anywhere` to keep SSH open to every address on purpose. The Node Manager UI's `--json --enable` refuses the same way.

`--enable` exits 0 when the rules are in place, 1 when it refused and changed nothing, 2 when a step failed and the old rules were restored, and 3 when even the restore failed (the message names the saved rule files).

Every apply path (`--enable`, `--reset`, `--json --enable`, the menu's "Enable recommended defaults" and "Manage node ports") takes the update lock (`/run/telcoin/update.lock`) and releases it after the change; while another script holds it, the run refuses before any change with `Another update is already running (PID N).` `--status` takes no lock.

### P2P new-flow limit

When P2P is open to every address (no `--p2p-from`, no `P2P_ALLOW_FROM`, or `--p2p-anywhere`) and a node is installed, each apply path loads the nftables table `inet tn_p2p` once the ufw rules are complete:

```text
  ->  P2P new-flow limit: UDP 49590 and 49594 accept at most 20 packets of new, not yet answered flows per minute from one IPv4 address or IPv6 /64 after a burst of 40 (nftables table inet tn_p2p).
```

- It counts the packets of UDP flows to the P2P ports that the node has not answered yet (conntrack state new), per source: one IPv4 address, or one IPv6 /64. Above the rate, after the burst, such packets are dropped. Once the node answers, the flow is established and never matches.
- The chain runs at priority -10, before ufw's chains, and only drops; every other packet goes on to ufw, which still decides. A source leaves the set after it sent no such packet for `ceil(burst*60/rate)` seconds (at least 60, at most 86400; 120 at the defaults). Each set holds at most 65535 sources; once it is full, new sources go on to ufw unlimited.
- `TN_P2P_NEW_FLOW_RATE` (default 20 per minute) and `TN_P2P_NEW_FLOW_BURST` (default 40) take a whole number from 1 to 100000 without leading zeros, for one run: nothing stores them, so a later enable without them (a plain `--enable`, the UI's enable, a `sudo` that drops them) goes back to 20 and 40. Through sudo: `sudo TN_P2P_NEW_FLOW_RATE=30 TN_P2P_NEW_FLOW_BURST=60 bash ~/telcoin-node-scripts/firewall-setup.sh --enable`. A bad value refuses before any change on every path: `TN_P2P_NEW_FLOW_RATE is 'X', not a whole number from 1 to 100000 (...); nothing was changed.`
- With a P2P source list, in P2P committee mode (see [P2P committee allowlist](#p2p-committee-allowlist)), or without a node, the table is deleted. Without `nft` the run warns `nftables (nft) is not installed, so the P2P new-flow limit is not applied; P2P stays open to every source` and applies the ufw rules (exit 0). A program `nft` refuses leaves the previous table, with a warning.
- "Manage node ports" writes the table after it opens the P2P ports. When the loaded table and its boot copy already match, nothing is rewritten and the status says the limit is unchanged; a changed port set, rate, burst or boot copy rewrites both.
- Boot copy: `/etc/telcoin/p2p-limit.nft` (root 0640) and `/etc/systemd/system/telcoin-p2p-limit.service` (an enabled oneshot unit, `After=ufw.service network-pre.target`, `ExecStart=<nft> -f /etc/telcoin/p2p-limit.nft` with the `nft` found at write time, `/usr/sbin/nft` on Ubuntu; stopping it deletes the table). A boot copy that cannot be written is a warning: `The P2P new-flow limit is loaded now but will not come back after a reboot: <why>. Fix that and run --enable again.` When the limit is not wanted, the unit is disabled and both files are removed.
- A run stopped while the limit changes finishes or reports the change on its way out, for example `Stopped (exit N) after the P2P new-flow limit was loaded; its boot copy was written too.`
- The status screen shows `New-flow limit:` (active with its rate and burst, `not used` with a P2P list or in committee mode, `not applied`, or `unknown`) and `New-flow limit at boot:` (`loaded by telcoin-p2p-limit.service (enabled)`, or a warning naming the missing file, the unit that is not enabled, or a boot copy that holds another rate, burst or port set). `--json --status` adds `"p2p_new_flow_limit":{"active":true,"rate":20,"burst":40,"reason":null,"persistent":true,"persistent_reason":null}`; inactive, `reason` is `committee` (P2P committee mode is on), `p2p-list`, `nft-missing`, `not-applied` or `unreadable`, and `persistent_reason` is `boot-file-missing`, `unit-not-enabled` or `boot-copy-differs` when `persistent` is false.
- `remove-node.sh` removes the unit, the boot copy and the table with the last node on the host; while another node unit remains they stay whole for it.

On any network but testnet and devnet the status screen does not show the Uptime Kuma block: `Health port TCP 43174 stays closed: health monitoring is a testnet-only add-on`, or a warning when a rule opens it anyway, which "Manage node ports" (or `--enable`) closes.

### P2P committee allowlist

On a validator, P2P committee mode lets only the sources the node itself lists reach the P2P ports and drops every other source before `ufw` sees it.
The list comes from the node's admission snapshot (`tn_admissionSnapshot` on its local RPC): every address the snapshot holds, in the primary and every worker swarm, for the committees, the validators the node tracks for a coming seat, and its trusted and bootstrap peers.
The floor (the bootstrap peers, the genesis committee and the trusted hubs) and the P2P source list are always in it as well, so a wrong snapshot can never cut the peers the node starts with or its hubs.
It is meant for a closed validator (see [Node admission settings](#node-admission-settings)); hubs and observers keep open P2P.
[OPERATOR.md section 2.10](OPERATOR.md#210-p2p-committee-allowlist-validators) has the procedure, the day-2 steps and the limits.

```bash
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee on      # turn it on
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee status  # what it holds now
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee sync    # bring it in step now
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee off     # the kill switch
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee auto    # follow the ConsensusRegistry, with a timer
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee tick    # what the timer runs: one reconcile from the engine copy
```

`--p2p-committee` goes alone: with `--json`, `--status`, `--enable`, `--reset` or `--port` it exits 1, and so does any verb but `on`, `off`, `auto`, `tick`, `sync` and `status`.
It is a server task: the Node Manager UI shows the allowlist but cannot turn it on or off.

**How it works.**

- The scripts orchestrate and a small Rust tool syncs.
  `tn-p2p-allow-sync` fetches the snapshot, keeps a per-key memory of the addresses, adds the floor and the static list, and loads the nftables table `inet tn_p2p_allow` with one `nft -f` transaction.
  `firewall-setup.sh` owns the verbs, the units, the `ufw` and new-flow-limit interplay, `P2P_COMMITTEE` in `.node-meta`, the kill switch and the download and install of the tool.
- The table's input chain runs at priority -20, before the new-flow limit and `ufw`.
  A UDP packet to a P2P port from a listed source counts in `tn_accept_p2p_listed` and goes on to `ufw`, which still decides; a packet from any other source counts in `tn_drop_p2p_unlisted` and is dropped.
  `ufw` keeps its open P2P rules, so a host without the table is back to the earlier state.
- An nftables accept is not final across base chains: a packet accepted at -20 still meets the limit chain at -10.
  So committee mode removes the new-flow limit (`inet tn_p2p`, `/etc/telcoin/p2p-limit.nft` and `telcoin-p2p-limit.service`), and `off` brings it back.
- There is no rule for established flows: the table matches on addresses only, so conntrack is never on the consensus path.
  A validator in committee mode therefore completes connections only with listed sources, in either direction.
- It fails open.
  A snapshot the tool does not take as authoritative (the RPC does not answer, an unknown version, the primary swarm unavailable or under a missing, stale or contradictory fallback, an epoch below the applied one) changes nothing: the last-good program stays loaded and the run is stale (exit 3).
  Nothing flushes the sets on an error path.
  A key the snapshot lists without addresses keeps its last-known ones for 3 epochs, and a key an authoritative snapshot no longer lists goes on the second run in a row that omits it.
- The timer (`telcoin-p2p-allow-sync.timer`) runs one sync two minutes after boot and five minutes after each run; the boot unit loads the last-good program before the node starts.
- `--p2p-committee auto` reads the validator's status from the ConsensusRegistry through the local node (`getValidator` on the `VALIDATOR_ADDRESS` of `.node-meta`) and runs `on` (PendingActivation, Active, PendingExit) or `off` (every other status, and no ConsensusNFT) to match, then installs `telcoin-p2p-committee.timer`, which runs a tick five minutes after boot and every thirty minutes; a status that cannot be read changes nothing (exit 1), and the next run tries again.
  The timer never runs the checkout: `auto` installs a root-owned copy of `firewall-setup.sh`, `lib/*.sh`, `lib/*.env` and the release keys under `/usr/local/libexec/telcoin/tn-p2p-committee-engine`, and the runner `/usr/local/libexec/telcoin/tn-p2p-committee-auto` checks one rule over that copy (root-owned, no group or world write bit, no symlink, up to `/`) and then runs its `firewall-setup.sh --p2p-committee tick`, which reconciles and records but never touches the copy, the runner or the units.
  A tick that wants `on` while the installed `tn-p2p-allow-sync` answers a version other than the one the copy pins changes nothing (exit 1, recorded as `tool-mismatch`) and names one remedy: run `auto` again from the checkout.
  A tick never replaces an installed tool of another version; with no tool installed, its `on` installs the pinned one, and a tick that wants `off` runs `off` whatever the version.
  Every `auto` refreshes the copy, except one refused before it reads the status (no usable `VALIDATOR_ADDRESS`, or an older `lib/common.sh`), which installs nothing, and one that could not install the copy, which says why; `status` and `update-scripts.sh` say when the copy is behind the checkout.
  At its end `auto` checks the installed tool against the pin: another version (a failed download that left an older tool, for example) is an error that names both versions and the rerun, and an exit 0 becomes 1.
  The commands a timer run prints name the scripts checkout `auto` last ran from, which `auto` records in `/var/lib/telcoin-p2p-committee/checkout` (root 0644, one line); the engine copy takes that file only when it is a regular file of one line in a directory that passes the test `auto` makes before it writes there (every directory up to `/` real and root-owned, with no world write bit, and a group write bit only for a system group), and uses it for display only, never sourcing it.
  Without a usable record the commands name `~/telcoin-node-scripts`; a checkout path with a character other than ASCII letters, digits and `. _ / @ + -`, or longer than 1024 characters, is not recorded, and `auto` says so.
  An `off` run by hand removes the timer, its service, the runner, the engine copy and `/var/lib/telcoin-p2p-committee`, also when committee mode is off already, and makes the host baseline again when the runner or the copy went; the `off` that `auto` or a tick runs keeps them, and `auto`, not `on`, resumes the following.
  `auto` exits 0 when it reconciled and installed the copy and the timer; 1 when it refused (no `VALIDATOR_ADDRESS`, one set more than once, or one that is not an address: nothing changed), the status could not be read, `on` or `off` refused (their exit 1), the copy or the timer was not installed, or the installed tool is not the pin; 2 and 3 as `on` and `off` (2 also with an older `lib/common.sh`).
  A tick exits 0 when it reconciled, 1 when it refused, could not read the status or met `tool-mismatch`, and 2 and 3 as `on` and `off`.
  `status` ends with an `Auto:` line from the record in `/var/lib/telcoin-p2p-committee/last` (the last run's date, registry status, mode `on`, `off`, `unchanged` or `tool-mismatch`, and exit code) and, while the timer is installed, an `Engine:` line (OPERATOR.md section 2.10).

**The verbs.**

- `on` refuses with nothing changed (exit 1) unless a node is installed, `ufw` is active, `/usr/sbin/nft` (the path the tool runs) is executable, `nft` is on `PATH` at an absolute path (the scripts' own nft calls), `systemctl` and `flock` are there, the new-flow rate and burst and `P2P_ALLOW_FROM` are valid, and the update lock is free.
  Without `/usr/sbin/nft` it says `The P2P committee allowlist needs /usr/sbin/nft (the path tn-p2p-allow-sync runs); install the nftables package (sudo apt-get install nftables) and run this again. Nothing was changed.`
  Under the update lock it installs the pinned tool when it is missing or answers another version, makes `/var/lib/telcoin-p2p-allow` (root 0700), writes its `config`, captures the floor, and runs one `tn-p2p-allow-sync sync --require-authoritative --wait 30`.
  A snapshot the tool does not take as authoritative is a refusal: `P2P committee mode was not turned on: <reason>. Nothing was changed.`, with the state dir and a tool this run installed removed again.
  The reason names `rpc-method-missing` as `this node release lacks tn_admissionSnapshot, or tn is not in its --http.api; update the node or add tn to --http.api`, and `empty-set` as `the snapshot lists no addresses beyond the floor and static list`.
  Otherwise it writes and enables the three units, starts the timer, keeps the open P2P `ufw` rules, removes the new-flow limit, records `P2P_COMMITTEE=on` and makes the host baseline again: `P2P committee mode is on: only the sources the allowlist lists reach UDP <ports> (epoch N: A IPv4 and B IPv6 sources (K keys, F floor, S static)).`
  A step after the sync that fails turns committee mode off again (exit 2), and exit 3 means that undo did not finish either; the message names `--p2p-committee off`.
  On a host where committee mode is on already, `on` is a resync.
- `sync` rewrites `config`, captures the floor again, reinstalls the tool when it is missing or answers another version than the pin, rewrites the units whose text differs and runs one `tn-p2p-allow-sync sync --wait 30`.
  It exits 0 when the tool reports `result=applied` or `result=unchanged`, 1 when it refused (committee mode is off, the update lock is held, `P2P_COMMITTEE` is set twice), 2 when a step failed (with the tool's `reason=`), 3 when the tool kept its last-good set (stale) or another run held the tool's lock, 4 when it synced with the floor it had because a new capture would drop addresses (below), and 5 when it refused because an `off` did not finish.
  The floor never loses an address on its own: when the files no longer hold an address the saved floor has, `sync` (and every resync hook) keeps the saved floor, warns naming those addresses and `--accept-floor-shrink`, and goes on with the config, the units and the sync, so the loaded table keeps them; it then exits 4 (2 when a later step failed); `--p2p-committee sync --accept-floor-shrink` captures the smaller floor, for a hub removed on purpose.
  With neither `bootstrap-peers.yaml` nor the genesis `committee.yaml` it exits 2 as well, since `trusted-nodes.yaml` never stands in for the committee.
- `off` is the kill switch.
  It never runs the tool, so it works with the binary missing or broken and with an older library.
  It first opens the P2P ports to every source behind the new-flow limit, whatever `P2P_ALLOW_FROM` holds and whether or not the ports took only that list before `on` (the open rule of every port goes in before any per-source rule of the list goes, a failed `ufw` call does not stop the others, then the limit and its boot copy return), then stops and removes the timer, the sync service and the boot unit, deletes the table and the state dir, removes the tool and only then records `P2P_COMMITTEE=off`.
  A `P2P_ALLOW_FROM` it cannot use (an invalid entry, or the key set twice) does not stop it: the value stays as it is, with a warning to correct it before a list or committee mode is asked for again.
  On a host without a source list, `ufw`'s rule files and the limit files end byte for byte as they were before `on`.
  With one, `P2P_ALLOW_FROM` stays for the next `on`, and `P2P_PER_SOURCE=off`, written before the rules change, keeps later `--enable`, `--reset` and "Manage node ports" runs from turning it into per-source rules until `--enable --p2p-from <list>` (which the message names) or `--p2p-anywhere`.
  With the tool's lock held by another process for 30 seconds, or a lock it cannot open, it deletes the table without the lock and keeps the state dir; after a failed `ufw` call it removes the allowlist all the same, since the table can only drop sources.
  Exit 0 off, 1 refused, 3 partly done: the message names what is left and the command that finishes it (`--enable` for a port `ufw` would not open, the `ufw delete` commands for per-source rules it could not delete).
  While the allowlist is not gone or `P2P_PER_SOURCE=off` is not written, `P2P_COMMITTEE` stays `on` and only a rerun of `off` finishes it: until then `sync` (exit 5), `on`, `--enable` and `--reset` install and load nothing and say that the `off` did not finish, whether the table is still loaded or could not be checked, and so do `status` and `check-node.sh`.
- `status` prints the allowlist lines of the status screen (also under "View current firewall status"): whether the table is loaded and what it holds, the last sync and its age, staleness and its reason, the two counters, and whether the timer and the boot unit are in place, each warning with the command that fixes it.
  `rpc-method-missing`, `snapshot-version-*`, `epoch-regressed` and `state-invalid` warn at once, and so do a failed last sync (`RESULT=error`, its reason named) and a failed last run of `telcoin-p2p-allow-sync.service` (exit 3 and 4 count as success), in check-node's words; any other reason once the tool reports the run stale.
- Every writer of the tool's inputs resyncs, and only while `P2P_COMMITTEE` is on: `--enable`, `--reset`, the menu's enable and the UI's enable (after the source list is stored), `edit-config.sh` after an edit that changed `/etc/telcoin/node.env` (it holds the P2P listener addresses), the bootstrap peers or the trusted nodes (both feed the floor), and after the chain-config refresh (the genesis `committee.yaml` feeds the floor too), each once the node came back from its restart, the menu's Restart node (an edit saved with "restart later" reaches the node only then), every `setup-node.sh` re-run that completes, once the node is started (whether or not it changed a map, since an earlier run may have installed one and failed before its resync), and `migrate-node-naming.sh` after it rewrote `RPC_PORT`.
  A hook runs `firewall-setup.sh --p2p-committee sync` as a child once it has released its own update lock, and a failure there is a warning naming the command to run: `--p2p-committee sync --accept-floor-shrink` after exit 4, `--p2p-committee off` after exit 5, else `--p2p-committee sync`.
  `update-scripts.sh` prints `sudo bash <tree>/firewall-setup.sh --p2p-committee sync` after an install that changed `firewall-setup.sh` or `lib/common.sh` while the timer unit exists; it never runs it.

**The tool and its pin.**
`tn-p2p-allow-sync` comes from a signed release of `Telcoin-Association/tn-p2p-allow-sync`, checked against the same keys as node releases (`lib/release-keys`).
`lib/common.sh` pins it: `TN_P2P_ALLOW_VERSION` names the tag (`v0.1.3`) and `TN_P2P_ALLOW_TARBALL_SHA256` the sha256 of its tarball.
The scripts never fetch "latest", so the binary changes only with a scripts release, which moves both values in one `chore` commit.
For maintainers: `bash tools/pin-p2p-allow.sh TAG` moves both values to a release it has verified first (published, a green `verify-release` run for that tag, `SHA256SUMS.asc` signed by a key in `lib/release-keys`, and the `x86_64` tarball downloaded and checked against its signed hash and the installer's file list) and prints that commit message; `tools/pin-p2p-allow.sh --check` verifies the pin held, and CI's release manifest job and the publish workflow run it.
Without a pin, `on` refuses: `These scripts pin no sha256 for the tn-p2p-allow-sync v0.1.3 tarball yet, so it cannot be installed; update the scripts (update-scripts.sh). Nothing was downloaded.`
`tn_p2p_allow_install` downloads `SHA256SUMS`, `SHA256SUMS.asc` and the tarball into a root-only staging dir over HTTPS, checks the signature with `gpgv`, the tarball's sha256 against its line and the pin, and its member list, then runs the binary's `--version` as the `tn-build` account.
The first line must be `tn-p2p-allow-sync` and the tag without its `v`, with a `config-version 1` line and a `snapshot-versions` line that holds 1; `tn_install_root_binary` then installs it as `/usr/local/libexec/telcoin/tn-p2p-allow-sync` (root 0755).
A failure at any step leaves an installed binary as it was.
The release is published for x86_64 only; on another architecture `on` refuses.
No version file is written: the installed binary's own `--version` is what `on` and `sync` compare with the pin.

**Units.**

| Unit | What it does |
|---|---|
| `telcoin-p2p-allow.service` | Enabled oneshot, `After=ufw.service network-pre.target` and before the node unit: loads `/var/lib/telcoin-p2p-allow/current.nft` with `/usr/sbin/nft -f` (the nft the tool runs, written into the unit literally), and does nothing without that file (`ConditionPathExists=`). Stopping it deletes `table inet tn_p2p_allow`. `ProtectKernelModules=` stays off, because the first load after boot may need the kernel to load its nftables modules |
| `telcoin-p2p-allow-sync.service` | One `tn-p2p-allow-sync sync`, after the node and the boot unit; no `[Install]`. `SuccessExitStatus=3 4`, so a stale or busy run is not a failed unit. It keeps `CAP_NET_ADMIN` alone, reaches `localhost` only (`IPAddressAllow=localhost`), writes its state dir only, reads `config` and `floor` read-only and cannot see `/etc/telcoin`, `/var/lib/telcoin` or a data dir elsewhere (`InaccessiblePaths=`). Its journal tag is `tn-p2p-allow` |
| `telcoin-p2p-allow-sync.timer` | `OnBootSec=2min`, `OnUnitActiveSec=5min`, `RandomizedDelaySec=30s` |
| `telcoin-p2p-committee.service` | One run of `/usr/local/libexec/telcoin/tn-p2p-committee-auto` as root, which checks the engine copy's ownership and then runs its `firewall-setup.sh --p2p-committee tick`; no `[Install]`. Written by `auto`, removed by `off` |
| `telcoin-p2p-committee.timer` | `OnBootSec=5min`, `OnUnitActiveSec=30min`, `RandomizedDelaySec=2min` |

**The state dir.**
`/var/lib/telcoin-p2p-allow/` (root 0700) sits outside `/etc/telcoin`, so a sync every five minutes touches nothing auditd or AIDE watch.
The scripts write `config`; the tool writes the rest, each file 0600.

| File | What it holds |
|---|---|
| `config` | `CONFIG_VERSION=1`, `RPC_PORT` (the node's RPC port from `.node-meta`), `P2P_PORTS` (the node's P2P ports, each once) and `P2P_ALLOW_FROM` (the stored source list). A multicast, link-local or unspecified host in the list refuses the write, since it is never a peer's source |
| `floor` | The addresses of `/etc/telcoin/bootstrap-peers.yaml`, the genesis `committee.yaml` in the data dir and `/etc/telcoin/trusted-nodes.yaml`, each one that exists (one of the first two must), captured by `tn-p2p-allow-sync capture-floor` at `on` and every resync; an empty floor warns, and a resync that would drop an address refuses until `--accept-floor-shrink` |
| `current.nft` | The last program loaded, which the boot unit loads |
| `state.json` | The per-key memory |
| `status` | `KEY=VALUE` lines the scripts read key by key: `RESULT`, `LAST_GOOD`, `EPOCH`, `STALE_SINCE`, `STALE_REASON`, the set sizes and more |
| `lock` | The tool's own lock; the scripts never hold it while the tool runs, and `off` and `remove-node.sh` take it (`flock -w 30`) to delete the table and the state dir |

**In `--json --status`.**
The status object ends with `p2p_committee`.
Its first four keys are the scripts' own: `enabled` (`P2P_COMMITTEE` is on; null when the key is set twice), `persistent` (the boot unit is there and enabled), `timer` (the timer is there, enabled and active) and `reason`.
With committee mode on and the tool answering, `reason` is null and the one line of `tn-p2p-allow-sync status --json` follows in the same object: `loaded`, `epoch`, `allowed_v4`, `allowed_v6`, `static`, `floor`, `keys`, `dns_skipped`, `last_good`, `age_secs`, `stale`, `stale_since`, `stale_reason` and `counters` (`accepted`, `dropped`); an unknown value is null.
Otherwise the four keys come alone, with `reason` `off`, `unreadable` (`P2P_COMMITTEE` set twice), `tool-missing` or `tool-error` (the tool failed, or its answer did not pass the shape check).

```json
"p2p_committee":{"enabled":true,"persistent":true,"timer":true,"reason":null,"loaded":true,"epoch":42,"allowed_v4":12,"allowed_v6":2,"static":1,"floor":2,"keys":10,"dns_skipped":0,"last_good":1793952000,"age_secs":140,"stale":false,"stale_since":null,"stale_reason":null,"counters":{"accepted":51234,"dropped":87}}
"p2p_committee":{"enabled":false,"persistent":false,"timer":false,"reason":"off"}
```

**Verify a tool release by hand.**
Check a release before you extract or run anything from it.
The commands take the maintainer keys from the signing submodule at the commit the tool repository's `main` records for `release/`, never from the release's tag, so a tag cannot bring its own key.
Run them in one shell in a new, empty directory, with `TAG` set to the pinned tag:

```sh
TAG="v0.1.3"
REPO="Telcoin-Association/tn-p2p-allow-sync"
TARBALL="tn-p2p-allow-sync-$TAG-x86_64-unknown-linux-musl.tar.gz"
BASE="https://github.com/$REPO/releases/download/$TAG"
if [ -n "$(ls -A)" ]; then echo "Run these commands in a new, empty directory" >&2; false; fi &&
git clone --quiet --depth 1 --branch main --recurse-submodules=release --shallow-submodules "https://github.com/$REPO.git" main &&
for k in main/release/keys/*.asc; do gpg --dearmor < "$k"; done > release-keys.gpg &&
gpg --show-keys --with-fingerprint main/release/keys/*.asc &&
curl -fsSL --fail-early --remote-name-all "$BASE/SHA256SUMS" "$BASE/SHA256SUMS.asc" "$BASE/$TARBALL" &&
gpgv --status-fd 1 --keyring ./release-keys.gpg SHA256SUMS.asc SHA256SUMS |
awk '$2 ~ /^(BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG)$/ { bad = 1 } $2 ~ /^(GOODSIG|BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG)$/ { s = $2; print $2 } $2 == "VALIDSIG" && s == "GOODSIG" { print "signed by primary key " $NF; n++ } END { exit (n && !bad) ? 0 : 1 }' &&
sha256sum --check SHA256SUMS &&
echo "Signature and hashes verified"
```

- Without the last line `Signature and hashes verified` the files are not verified: stop, run nothing from the release and report it.
- The block counts only a `GOODSIG` and fails on any `BADSIG`, `ERRSIG`, `EXPSIG`, `EXPKEYSIG` or `REVKEYSIG`, because `gpgv` prints `Good signature from` and exits 0 even for a revoked or expired key.
- Every primary key fingerprint `gpg --show-keys` printed must appear in the table in `main/release/KEYS.md` and at `https://github.com/<handle>.gpg`, where `<handle>` is the key file's name without `.asc`; stop on any mismatch.

Then check it against the pin and look inside, in the same directory:

```sh
grep -E '^readonly TN_P2P_ALLOW_(VERSION|TARBALL_SHA256)=' ~/telcoin-node-scripts/lib/common.sh &&
sha256sum "$TARBALL" &&
tar -tzf "$TARBALL" &&
tar -xzf "$TARBALL" &&
"${TARBALL%.tar.gz}/tn-p2p-allow-sync" --version
```

- The tag and the sha256 must equal the two pinned values.
- `tar -tzf` lists the directory `tn-p2p-allow-sync-<tag>-x86_64-unknown-linux-musl/` with `LICENSE-APACHE`, `LICENSE-MIT`, `NOTICE` and `tn-p2p-allow-sync`, and nothing else.
- `--version` prints five lines: `tn-p2p-allow-sync` and the tag without its `v`, `commit` and the 40-hex commit the tag names, `target x86_64-unknown-linux-musl`, `snapshot-versions 1` and `config-version 1`.
  It needs no privileges and touches nothing.

Leave the install to `firewall-setup.sh --p2p-committee sync`, which repeats every check against its own keyring.
The tool's own repository documents every input and output it exchanges with these scripts (`docs/contract.md`).

### Important warnings

- **Test SSH in a new terminal** before closing your current session after making any changes
- **Whitelist your IP first** before enabling default deny or restricting SSH
- **Every node** opens its P2P ports inbound (UDP 49590/49594 by convention) — a node that later stakes behind a closed firewall would otherwise miss consensus. A `--p2p-from` list that leaves out committee peers has the same effect
- Never open the RPC port (8545) directly to the internet — serve it through Caddy on port 443 instead (see [Public RPC endpoint](#public-rpc-endpoint-https--wss))
- A reset to a clean slate wipes every ufw rule, but keeps 80/443 while Caddy serves a Node Manager site (public RPC or dashboard). To close them, disable the site with `install-caddy.sh`

### When to run it

Run `firewall-setup.sh` after completing node setup and before going live. For production validator nodes this is strongly recommended. For home/testing setups it is optional but good practice.

### JSON mode (Node Manager UI)

The UI drives the script with `--json --status`, `--json --enable` and `--json --port <port>/<proto> on|off`. On mainnet, `--json --enable` needs `--ssh-from` (or a stored `SSH_ALLOW_FROM`) like the terminal run. A `done` event of `--json --enable` carries `rc` (the exit codes above) and `active`. `--json --status` keeps its `ports` keys and adds `p2p_ports`: one `{"port", "proto", "label", "allowed"}` object per P2P port, with labels `primary` and `worker-N`, and `allowed` set to null while ufw is off (and on a box with no node, where the default ports are listed). When `ufw status verbose` fails, the status object still comes back, with `"default_incoming": "unknown"`. A failed rule step during `--json --enable` ends the run with an `error` event and `done` `ok: false` whose message says the rules added before it stay and ufw was not enabled. The `--port` allowlist is unchanged: 49590/udp, 49594/udp and 43174/tcp.
The status object ends with `p2p_committee`, the state of the [P2P committee allowlist](#p2p-committee-allowlist); `--p2p-committee` has no JSON form.
With an older `lib/common.sh` the script stops with one message saying to run `update-scripts.sh`.

---

```bash
# Start / stop / restart
sudo systemctl start telcoin
sudo systemctl stop telcoin
sudo systemctl restart telcoin

# View live logs
sudo tail -f /var/log/telcoin/telcoin.log

# View logs via journalctl
journalctl -u telcoin -f

# Enable auto-start on boot
sudo systemctl enable telcoin

# Reset after too many failed restarts
# The alerts add-on has already pushed the failure through OnFailure=
# An update-node.sh run that stopped the node and ended early starts it again
sudo systemctl reset-failed telcoin
```

---

## Binary Installation Options

When prompted during setup you can choose how to obtain the `telcoin-network` binary, or pass `--install-method source|release|docker|existing`:

| Option | Description | Notes |
|---|---|---|
| Build from source (`source`) | Checks out a release tag in the root-owned `/opt/telcoin-source`, compares it with the tag on origin (a re-pointed tag is refused) and checks the tag's signature against `lib/release-keys`. The build runs as the unprivileged `tn-build` account with its own Rust toolchain from a `rustup-init` pinned by version and SHA-256. Each build command runs as `tn-build` with no inherited file descriptors, and every process of that account is stopped before root copies the output into its staging directory. `tn-build` runs `--version` on a fresh copy, and root installs its own copy as `/opt/telcoin/telcoin-network` | Takes 20-40 min and about 4 GB of RAM. A tag signature that cannot be checked refuses on mainnet and warns on testnet. `--allow-dirty` (testnet, interactive only) discards local changes in the checkout instead of stopping |
| Signed release (`release`) | Downloads the release's `SHA256SUMS` and `SHA256SUMS.asc`, checks the signature with `gpgv`, the tarball against its line and the chain-config lines against the hashes this script release pins, then takes only the binary out of the tarball and has `tn-build` run its `--version` check before root installs it | Release tarballs are x86_64 only; on aarch64 the install stops because the release has no aarch64 tarball. See [How updates are verified](#how-updates-are-verified) |
| Docker (`docker`) | Runs the network's release image by digest | See [Docker Install Notes](#docker-install-notes) |
| Existing binary (`existing`) | Use a binary already on this machine | Setup searches `PATH`, `/usr/local/bin`, `/opt` and `/home`, or takes `--binary-path <absolute path>`. The file must be root-owned in root-owned directories; `update-node.sh` does not replace it |

Setup takes a release tag, never a branch, a commit id or `latest`: `vX.Y.Z-adiri` on testnet, `vX.Y.Z` on mainnet. Pick it from the list, type it at the prompt, or pass `--release-tag <tag>` (`--build-ref` is the older name of the same flag; when both are given they must name the same release). On testnet a release older than `v0.13.0-adiri` is refused, the first release that has all three of `keytool set-rpc`, proof-of-possession signing and state export.

Testnet also takes a release candidate, `vX.Y.Z-adiri-rcN`, but only when you name it: `--release-tag`, `--docker-image`, a tag typed at a prompt or in a picker, or an update ref. No default picks one: not setup's Docker default, the source picker's default, `update-node.sh --check`, update-node's Docker tag menu or the UI's default image. Release candidates are accepted on testnet, and taking one only when it is named is the conservative reading of that rule. Mainnet takes final releases only.

Downloads and builds stage under `/var/lib/telcoin-staging` in directories named by the run's PID. A run removes its own at exit, also after a signal, and the next run that takes the update lock removes those of runs that died.

### Docker Install Notes

When Docker is selected the script will:
- Install Docker Engine when it is missing, from Docker's own apt repository, after checking that the repository's signing key has the fingerprint the script pins (Ubuntu and Debian only; elsewhere install Docker first). Setup no longer runs the `get.docker.com` script
- Turn on `live-restore` in `/etc/docker/daemon.json`, merged into an existing file with python3 or jq, so a restart of the Docker engine leaves the node running. An empty file counts as `{}`; a file that is not exactly one JSON object stops setup with the manual step. Setup reads the file back and says live-restore is on only when it is
- Ask for the image: a release tag, which it resolves to the digest the signed release publishes, or `<repository>@sha256:<digest>`. Enter takes the newest final release of the network on GitHub, by the digest its signed `IMAGE_DIGEST` names; never a release candidate. Images come from the network's own package, where the release pipeline publishes them: `ghcr.io/telcoin-association/tn-mainnet` on mainnet (tags `vX.Y.Z`) and `ghcr.io/telcoin-association/tn-testnet` on testnet (tags `vX.Y.Z-adiri`); the release tag decides the channel, and so the package. Testnet also takes the legacy Artifact Registry repository `us-docker.pkg.dev/telcoin-network/tn-public/adiri`, which holds `v0.16.0-adiri` and older (`TN_TESTNET_IMAGE_REPOS`). Other repositories are refused, and so is the old single package `ghcr.io/telcoin-association/telcoin-network`, which never held a release (`Image refused: <image>. No release was ever published to ghcr.io/telcoin-association/telcoin-network, so no image is pulled from it; ...`); on testnet and devnet a container that already runs from it is still recognised, and mainnet never accepts it. A mainnet Docker install is refused before setup changes anything on the host until a mainnet release can be verified (the mainnet chain-config pins are not set yet). Devnet takes `<repository>@sha256:<digest>` only, from the legacy repository or `ghcr.io/telcoin-association/tn-dev`, where the node team's dev images go (`TN_DEVNET_IMAGE_REPOS`), and refuses `--release-tag`: devnet tags end in `-devnet` and have no signed release. The legacy repository also holds testnet images, so on devnet the digest you pin is the check. `--docker-image` takes a digest reference only; `--release-tag` names the release instead, and an interactive run refuses the two together
- Pull the image by its digest, which Docker checks the downloaded content against, and check the digest of the pulled image again
- Check that the image was built for the network before anything uses it: its `/usr/local/bin/telcoin --version` runs once in a throwaway container (no network, no capabilities, read-only; limited to 60 seconds where coreutils `timeout` is installed, as on Ubuntu, and without a limit elsewhere), and its one `Build Features:` line must list nothing on mainnet and `adiri` on testnet (`faucet` allowed, nothing else). Any other answer refuses the image with `Image refused: <image> was built with the features <list>, and a <network> image has <rule>, so it is not a <network> image. ...`, and setup stops before a container starts or `.node-meta` is written; a `--json` run ends with an error event and `done`. A run that does not finish in time is refused (`Image refused: <image> did not finish --version within 60 seconds ...`), and its container is removed with `docker rm -f`. Devnet images are not checked. `update-node.sh` and `edit-config.sh` run the same check after their pull
- Generate keys using the Docker image
- Create a systemd service whose start script runs `docker run` as the service user's uid:gid (`--user`), with every capability dropped, `no-new-privileges`, a read-only root filesystem and `--pull=never`

On testnet only, when a release tag is named and no release signing key is installed or the release publishes no signed files (the legacy case: releases made before signed releases), the digest the registry serves for the tag (`ghcr.io/telcoin-association/tn-testnet` first, then the legacy repository) is used instead, with a warning. Enter never takes that path. A release whose files fail verification is never replaced by the registry's answer.

Enter takes the newest signed release of the network; on testnet the first is `v0.18.0-adiri` (`v0.16.0-adiri` and `v0.17.0-adiri` have no signed release). On testnet only, when the Releases API cannot be read or lists no final testnet release, Enter falls back, with a warning, to the newest final tag of the legacy repository by the digest the registry serves, and when that cannot be read either, to `DEFAULT_DOCKER_IMAGE` (`v0.16.0-adiri` by its digest), which stays as the last fallback. When the newest release's signed files cannot be downloaded or checked (not published yet, gpg or a key file missing), testnet takes `DEFAULT_DOCKER_IMAGE` with a warning that gives the reason and mainnet stops; a release that fails a check (a bad signature, a hash that differs) is refused on both networks and nothing is offered; the registry's digest is never taken for a release published on GitHub. Mainnet never falls back. ghcr.io wants an anonymous pull token even for a public package: the scripts fetch one, and a 401, 403 or 404 there counts as an unreadable registry. The start script always holds the digest, never a tag; `.node-meta` records it as `DOCKER_IMAGE_DIGEST` beside `RELEASE_TAG`.

On mainnet an image is named by its release tag. Only the signed release says which digest of `ghcr.io/telcoin-association/tn-mainnet` is a release image, so on mainnet `tn_docker_resolve_ref` refuses a digest alone unless `.node-meta` records it as the image of a mainnet release this node has installed (`DOCKER_IMAGE_DIGEST` with a mainnet `RELEASE_TAG`), with `Image refused: on mainnet an image is named by its release tag, so the digest comes from the signed release; sha256:<digest> is not the image of a mainnet release this node has installed. Give the mainnet release tag instead.` Setup's `--docker-image` and image prompt apply the same rule (`Image refused (see above): on mainnet give the release tag with --release-tag, so the image comes from the signed release. Nothing on this host was changed.`), and so do `update-node.sh` and `edit-config.sh`. On mainnet the image examples in setup's messages name `ghcr.io/telcoin-association/tn-mainnet@sha256:<digest>`. Testnet and devnet digests are taken as before.

The service user can be any name and group. It is no longer forced to UID 1101: the container runs as whatever uid and gid the account has.

---

## Network Binding

During setup you will be asked how the node should listen for incoming P2P connections:

**IPv6** — recommended for cloud and data centre servers. Binds to all IPv6 interfaces (`::`) and is NAT-free, meaning no router port forward is required.

**IPv4** — for home or bare metal servers. The script will auto-detect your server's internal IP address (e.g. `10.x.x.x` on cloud, `192.168.x.x` on home networks) and ask you to confirm it. On home or bare-metal networks, forward UDP ports 49590 and 49594 on your router to this server so the node stays reachable to its peers (and to the committee if it later stakes).

**Important distinction for cloud/data centre operators:**
- **Internal IP** (e.g. `10.70.70.2`) — what the node binds its listener to. Auto-detected by the script via `hostname -I`.
- **External/Public IP** — what peers use to reach your node. Fetched automatically via `api.ipify.org` and used for the node's key registration in `node-info.yaml`.

These are two different addresses on cloud servers and the script handles both correctly.

---

## Restarts and the epoch boundary

A node voting in the committee should not be down when the epoch changes: the epoch closes at the first commit at or after the boundary, and the committee exchanges epoch votes for 60 to 75 seconds afterwards. These scripts check before they restart the node: `update-node.sh` (apply), `edit-config.sh`, `install-caddy.sh --phase=rpc-enable` and `--phase=rpc-disable`, `setup-observability.sh` (enabling health monitoring, logs or metrics), `prepare-stake.sh --rotate-address`, `migrate-node-naming.sh` (before it stops the legacy node) and `setup-node.sh` when it runs over a running node. Each first runs the quorum check below, then the epoch wait. In the Node Manager UI the Stop and Restart buttons, the trace toggles and the node-name change go through the same path: they take the update lock, run the quorum check, wait for the epoch boundary when the node votes, check again and only then stop the node (the page asks first and shows the progress); Start and a plain `systemctl` act at once.

Only a node that reports `CvvActive` from `tn_nodeMode` waits, and only when the boundary is `TN_EPOCH_MARGIN` seconds away or closer: the script waits for the epoch to close, then `TN_EPOCH_SETTLE` seconds more, with a progress line every `TN_EPOCH_POLL` seconds. It never waits longer than `TN_EPOCH_WAIT_MAX`; at that limit it warns and restarts. A node reporting `Observer` or `CvvInactive` (a committee member still catching up) is not delayed, and a restart that rolls back a failed change never waits. When the boundary passed more than `TN_EPOCH_MARGIN` seconds ago and the epoch is still open (a stalled chain, or a node far behind), the script warns once and restarts.

| Variable | Default | Effect |
|---|---|---|
| `TN_SKIP_EPOCH_WAIT=1` | unset | Skip the wait. `update-node.sh` and `edit-config.sh` also take `--no-epoch-wait` |
| `TN_EPOCH_MARGIN` | epoch length / 72, held to 300-900, plus the stop-and-start allowance | Wait only when the boundary is this many seconds away or closer. A whole number you set is used as given, with no allowance |
| `TN_EPOCH_STOP_ALLOWANCE` | 180 | Seconds added to a derived or default margin for the stop, the backup and re-render after it, and the data dir open. A whole number you set is used as given; 0 restores the bare margin. It is not added to a `TN_EPOCH_MARGIN` you set |
| `TN_EPOCH_SETTLE` | epoch length / 240, held to 90-300 | Seconds to wait after the epoch closes. A whole number you set is used as given |
| `TN_EPOCH_JITTER_MAX` | 30 | Then a random pause of up to this many seconds, so nodes that waited for the same boundary do not restart together; 0 turns it off. The committee check runs again after the wait |
| `TN_EPOCH_WAIT_MAX` | 1800 | Longest wait in seconds, settle included; 0 turns the wait off. A value you set is kept; when it is shorter than margin + settle + two polls, the script warns that the restart may land before the epoch has settled and suggests a larger cap or `TN_SKIP_EPOCH_WAIT=1` |
| `TN_EPOCH_POLL` | 15 | Seconds between progress lines, 5 to 20 |

Pass a variable through sudo on the command line, for example `sudo TN_SKIP_EPOCH_WAIT=1 bash ~/telcoin-node-scripts/install-caddy.sh --phase=rpc-disable`. When the node's mode cannot be read, a staked node (or, on mainnet or an unknown network, one whose stake cannot be read) still waits, with the epoch timing taken from the network's public RPC; when no RPC answers, the script warns and waits the margin and settle time, capped by `TN_EPOCH_WAIT_MAX`. A restart by hand (`sudo systemctl restart telcoin`) never waits, so on a committee node check the time to the next boundary with `check-node.sh` first.

The epoch length is `epochDuration` from `tn_getCurrentEpochInfo`, read with the boundary. The 6-hour epoch of mainnet and testnet (21600 s) gives 480 and 90; a 12-hour epoch gives 780 and 180, a 7-day epoch 1080 and 300. These margins include the stop-and-start allowance of 180 s (`TN_EPOCH_STOP_ALLOWANCE`), which leaves room for the stop, the work after it and the data dir open. A `TN_EPOCH_MARGIN` you set gets no allowance, and `TN_EPOCH_STOP_ALLOWANCE=0` gives the bare margin. In the blind wait above, margin and settle derive the same way from the epoch length the release knows for the network (`MAINNET_EPOCH_DURATION` and `TESTNET_EPOCH_DURATION`, 21600 s, so 480 and 90), and are 480 and 90 on a network without one (devnet). The messages end with one sentence naming the values and their source, such as `Margin 480s and settle 90s, derived from a 21600 s epoch. The margin includes the 180s stop-and-start allowance (TN_EPOCH_STOP_ALLOWANCE).`, `Margin 120s from TN_EPOCH_MARGIN; settle 300s derived from a 604800 s epoch.` or, in the blind wait, `Margin 480s and settle 90s (network default: epoch 21600 s). The margin includes the 180s stop-and-start allowance (TN_EPOCH_STOP_ALLOWANCE).` Mainnet's epoch length is confirmed at 6 hours (#49), so the shares and clamps stand.

A committee node that is stopped while the epoch changes anyway (a crash, a restart by hand or a skipped wait) repairs its epoch records when it starts again, and the warnings it logs about them need no action; [OPERATOR.md, Troubleshooting](OPERATOR.md#9-troubleshooting) lists them. It still misses the epoch votes while it is down, so keep to the wait.

### The quorum check

Before the epoch wait, each script above asks whether stopping this node could halt consensus. It reads the current committee and the latest consensus commit (from the node, else from the network's public RPC). With `n` committee members, consensus tolerates `f = floor((n - 1) / 3)` of them down; a member that authored no header in the latest commit counts as down, so a slow member counts too. The script refuses the restart when this node going down would make `f + 1` members down, and says how many are down. A node that is not `CvvActive` passes. When the count cannot be made (no committee, no commit, a commit more than 120 seconds old or from another epoch), testnet and devnet warn and go ahead, as does a mainnet node the registry reports unstaked; a mainnet committee member, or a node of an unknown network, is refused.

For a coordinated restart, once whoever coordinates the fleet confirms the other members are up, override the check with `--allow-quorum-risk` (`setup-node.sh`, `update-node.sh`, `edit-config.sh`, `migrate-node-naming.sh`) or `TN_ALLOW_QUORUM_RISK=1` (any of the scripts, including `install-caddy.sh`, `setup-observability.sh` and `prepare-stake.sh`). The override turns the refusal into a warning. A refused edit in `edit-config.sh` puts back the files it changed.

---

## Backups and the update lock

Before a script changes a file the node depends on (the binary, the start script, the unit, `/etc/telcoin/node.env`, `.node-meta`), it copies the file into `/var/backups/telcoin` (root, mode 0700) as a new root-only file and records its SHA-256. A rollback puts a copy back only when its hash still matches, and refuses otherwise. Backups no longer sit beside the file as `<file>.bak.<timestamp>`. Caddy is the exception: `install-caddy.sh` keeps its five newest `/etc/caddy/Caddyfile.bak.<YYYYmmdd_HHMMSS>` copies and `Caddyfile.tn-orig` (see [Backups](#backups)). A backup of a unit that held the passphrase is shredded once `edit-config.sh --migrate-credential` has moved the node.

Scripts that stop, restart or reconfigure the node take the update lock, `/run/telcoin/update.lock` (the directory root 0755, the file root 0600, holding the holder's PID): `setup-node.sh`, `update-node.sh`, `edit-config.sh`, `install-caddy.sh` (when it edits the node), `prepare-stake.sh`, `migrate-node-naming.sh`, `remove-node.sh` and the add-on scripts when they write `.node-meta`. While one holds it, another refuses with "an update is in progress (PID N); try again when it has finished". `check-node.sh` shows who holds it. `update-scripts.sh` takes no lock.

`/etc/telcoin/node.env` (root, mode 0644) holds the node's listener addresses and RPC bind address, and nothing else: `PRIMARY_LISTENER_MULTIADDR`, `WORKER_LISTENER_MULTIADDR` and `TN_RPC_ADDR`. The start script reads those three keys and never sources the file; the unit loads it with `EnvironmentFile=`. `edit-config.sh` menu item 1 writes it. An older install that kept the listeners as `Environment=` lines in the unit is converted, with backups, when `edit-config.sh` or `update-node.sh` first rewrites its start script and unit.

---

## Editing the configuration

`edit-config.sh` changes the configuration of the installed node without hand-editing the systemd unit, the start script or `/etc/telcoin/node.env`.

```bash
# Interactive menu
sudo bash ~/telcoin-node-scripts/edit-config.sh

# One edit, then a restart and a health check
sudo bash ~/telcoin-node-scripts/edit-config.sh --set state_export=10

# The same with JSON events (what the Node Manager UI runs)
sudo bash ~/telcoin-node-scripts/edit-config.sh --json --set metrics=off
```

| Menu item | What it changes |
|---|---|
| 1 | Listener addresses (`PRIMARY_LISTENER_MULTIADDR`, `WORKER_LISTENER_MULTIADDR`, kept in `/etc/telcoin/node.env`) |
| 2 | Metrics address |
| 3 | Log verbosity |
| 4 | RPC access: private (`127.0.0.1`) or public (`0.0.0.0`, not offered on mainnet). The local RPC always stays on, because the scripts read it |
| 5 | BLS passphrase: change it, move it to the encrypted credential, or seal the credential again (see [Passphrase delivery](#passphrase-delivery)) |
| 6 | P2P ports |
| 7 | Docker image (Docker installs only) |
| 8 | Bootstrap peers |
| 9 | State export (off, every epoch, or the last N epochs) |
| 10 | Private forward targets (private networks only) |
| 11 | Admission mode (open, grace or closed; see [Node admission settings](#node-admission-settings)) |
| 12 | Trusted nodes (the hubs a closed node admits), or none |
| 13 | Refresh chain configs (the genesis, committee and parameters this script release pins; on devnet, the latest). It replaces `parameters.yaml`, so set item 10 again afterwards |
| 14 | Restart node |
| 15 | Exit |

Items 8 to 10 came with edit-config 1.3.0, and items 11 and 12 with edit-config 2.1.0, which moved Refresh chain configs, Restart node and Exit from 11, 12 and 13 to 13, 14 and 15.

| `--set` field | Values |
|---|---|
| `primary_listener`, `worker_listener` | `/ip4/<addr>/udp/<port>/quic-v1` or `/ip6/...`. The UDP port must match the port in the node's external address (`EXTERNAL_PRIMARY_ADDR`, `EXTERNAL_WORKER_ADDR`) |
| `metrics` | `<IPv4>:<port>` adds `--metrics` or changes it; `off` removes it. Only `127.0.0.1` is accepted, unless a root operator passes `--allow-public-metrics` outside `--json` mode |
| `verbosity` | `-v` to `-vvvvv` (`--json` takes up to `-vvv`) |
| `docker_image` | A release tag of the node's network (such as `vX.Y.Z-adiri`, or on testnet a release candidate `vX.Y.Z-adiri-rcN`), resolved to the release's image digest, or the network's image by digest (`<repository>@sha256:<digest>`; see [Docker Install Notes](#docker-install-notes) for the repositories). `latest` and other tags are refused. Docker installs only; the image is pulled first and must be held under that digest, and the start script is rewritten with the digest. A release older than the network's oldest supported one is refused (`<ref> is older than v<floor>, the oldest <network> release these scripts support (...). Pick v<floor> or a newer release. The image is not changed.`); a digest alone is checked by the release `.node-meta` records for it. On mainnet a change is refused until a mainnet release can be verified, and after that a digest alone is taken only for a mainnet release this node has installed |
| `bootstrap_peers` | An absolute path to a peers map, or `none` to remove the flag and the installed file. See [Bootstrap peers](#bootstrap-peers) |
| `state_export` | `off`; `unlimited` (`--enable-state-export`, every export kept, `v0.13.0-adiri` or later); or `N` from 1 to 999999 (`--state-export-keep N` as well, only the newest N kept, `v0.15.0-adiri` or later) |
| `allow_private_forward_targets` | `true` or `false`: the `parameters.yaml` key that lets the node forward transactions to committee RPC endpoints on private addresses. `true` is refused on testnet (2017) and mainnet (731), and when the genesis chain ID cannot be read |
| `admission` | `open`, `grace` or `closed` (the node's `Open`, `Grace` and `Closed` are taken too): the node's connection admission mode, written into `<data dir>/network-config` with the trusted nodes map merged again (in mode closed with the published trusted nodes and bootstrap servers) and, as `committee_peers`, the installed bootstrap peers map when the node command loads one and it lists every genesis validator. Needs node release 0.17.0 or later. See [Node admission settings](#node-admission-settings) |
| `trusted_nodes` | An absolute path to your trusted nodes map, checked and kept as `/etc/telcoin/trusted-nodes.local.yaml`, then merged into `/etc/telcoin/trusted-nodes.yaml`; `default` to drop your entries and keep the published ones; or `none` to trust no node at all, removing both maps and the `trusted_nodes` entry. A path or `default` needs an admission mode set first. See [Node admission settings](#node-admission-settings) |

How an edit runs:

- `bootstrap_peers` and `state_export` ask the installed release whether it has the flag; a release without it refuses the edit and says to update the node first.
- `--set` restarts the node and checks that it stays up. If it does not, every file the edit changed (the launch file, `parameters.yaml`, the peers file, `network-config`, both trusted nodes maps, `.node-meta`) is put back and the node is restarted on its previous configuration. `--set` works without `--json` too, with readable output.
- The menu puts an edit back the same way when the node does not come back from the restart it offers.
  An edit kept for a later restart (No at `Restart the node now to apply changes?`) is not checked: that restart is a plain one.
- An edit that writes `network-config` (`admission`, `trusted_nodes`, and `bootstrap_peers` on a node with an admission mode) is watched longer, because the node reads that file only once it has started.
  For `TN_EDIT_VERIFY_TIMEOUT` seconds (default 60) after the restart the service must stay active without restarting by itself (systemd's `NRestarts`), checked every 5 seconds: `Watching <service> for <seconds>s: the node reads network-config only once it has started`.
- An edit that changes nothing, because the value is already in place, writes nothing and does not restart the node.
  Nor does an edit that changes only `.node-meta`, `/etc/telcoin/trusted-nodes.local.yaml` or both, such as an admission edit that records a key the file lacks, or the first edit on a host set up by an older release, which keeps the trusted nodes map the node runs with as that copy: the node reads neither.
- Every edit takes the update lock. While `update-node.sh` is applying an update, edit-config refuses with "an update is in progress (PID N); try again when it has finished". The first edit on a testnet host laid out by an older release moves it to the root-owned layout first (see [System Layout](#system-layout)); a mainnet host on the old layout is refused.
- Before restarting a committee node it checks that the restart does not take the committee below quorum (`--allow-quorum-risk` overrides) and waits for the epoch boundary (`--no-epoch-wait` skips the wait). See [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary).
- Flag edits and verbosity rewrite the whole start script and unit from `.node-meta`, so hand edits outside the node command line are lost.
- `--migrate-credential` and `--reseal` (with `--allow-no-tpm` and `--bind-pcrs <list>|none`) move or re-encrypt the passphrase; see [Passphrase delivery](#passphrase-delivery).
- An edit is written before that wait, so a run stopped before its restart (Ctrl-C, SIGTERM, SIGHUP, or the Node Manager UI page closing) puts every file it changed back and exits 130, 143 or 129: "Stopped by SIGTERM before the restart, so the edit was rolled back". Once the restart has been issued, the edit stays. Refresh chain configs is the exception: a run stopped once it has copied the chain files (at the restart question or during its wait) keeps them, and the trusted nodes map merged with them, for the next restart, and puts nothing back.
- On a host with the host baseline (see [Host baseline](#host-baseline-auditd-and-aide)), the AIDE baseline is made again after a `--set` restart came back healthy, after a menu edit's restart came back active, after menu item 14 (Restart node) came back active (which folds in an edit saved with "restart later"), and after `--migrate-credential`, `--reseal` or a menu 5 passphrase action that went through. A failure there is a warning.
- A launch file with more than one node command carrying `--http` is refused rather than half edited. Remove or comment out the extra command and try again.
- Refresh chain configs reads `NETWORK` from `.node-meta` and refuses unless the node's genesis and the new one declare the same chain ID. It copies the network's `genesis.yaml`, `committee.yaml` and `parameters.yaml` over the node's, which drops an `allow_private_forward_targets` value, so set that again afterwards.
- On testnet it installs the files at the tag this script release pins (`v0.16.0-adiri`) into `/etc/telcoin/chain-configs/testnet/`, as setup does, and copies them from there.
  It never pulls or checks out `/opt/telcoin-source`; a git worktree there counts as a checkout.
  When the node's data dir already holds the pinned files, and `/etc/telcoin/chain-configs/testnet/` each of `bootstrap_servers.yaml`, `trusted_nodes.yaml` and `committee_peers.yaml` the network pins, it asks nothing, takes no lock and restarts nothing: `Nothing to refresh: the node's data dir already holds the testnet chain configs this script release pins (v0.16.0-adiri), so <service> was not restarted.`, followed by a pointer to `14) Restart node` for a node whose restart was put off.
  With no checkout and no pinned files in `/etc/telcoin/chain-configs/testnet/`, it runs setup's two checks for a path in the way, then offers the clone setup makes: `Clone the repository at v0.16.0-adiri into /opt/telcoin-source now?`.
  Declined or failed, it prints the manual `sudo git clone --branch v0.16.0-adiri ...` line and the three raw-file URLs at the tag; it never tells you to run setup again.
  The update lock is free at every "Press Enter", and on a host with the [host baseline](#host-baseline-auditd-and-aide) the AIDE baseline is made again whenever the refresh wrote files under `/etc/telcoin/chain-configs/`.
- On a network that pins `trusted_nodes.yaml` or `bootstrap_servers.yaml`, with an admission mode recorded, it merges the trusted nodes map again before it copies anything (`Merging the trusted nodes map again`), from your copy and, in mode closed, the published trusted nodes and bootstrap servers it just read, as an admission edit does (see [Node admission settings](#node-admission-settings)); a new pin for either file alone is something to refresh.
  On a network that pins neither, it reads no admission setting for that and leaves the map, `network-config` and `.node-meta` as they are.
  A refused merge stops it and puts back what the merge wrote: `The trusted nodes map was not merged again (see above). Chain configs unchanged.`
  After the copy it writes `network-config` and `.node-meta` again.
  A restart the node fails is not put back, as for the copied files, and with the [P2P committee allowlist](#p2p-committee-allowlist) on, the allowlist is synced after the restart whether or not the merge changed the map.
- On mainnet it does the same with the files at `v1.0.0`, in `/etc/telcoin/chain-configs/mainnet/`. The older `scripts-v2.2.0`, which pins no mainnet chain configs, stops before any prompt: `This script release pins no mainnet chain configs yet, so there is nothing to install. Chain configs unchanged.`
  On devnet it still pulls the checkout's default branch; a failed pull prints git's error and `git pull failed in <dir>. Chain configs unchanged.`
- edit-config needs the `lib/common.sh` shipped with it; with an older library it stops and says to run `update-scripts.sh`.

### Bootstrap peers

A bootstrap peers map replaces the bootstrap servers in the node's genesis with peers you choose; the node dials them at start. It needs `v0.15.0-adiri` or later. The node treats them as discovery hints only: it does not keep them connected ahead of other peers or exempt them from load penalties. The map is YAML or JSON, keyed by each peer's BLS public key, and each value is the `p2p_info` block from that peer's `node-info.yaml` (its primary and its workers):

```yaml
<peer BLS public key>:
  primary:
    network_address: /ip4/198.51.100.20/udp/49590/quic-v1/p2p/<peer id>
    network_key: <primary network key>
    rpc: ~
  workers:
    - network_address: /ip4/198.51.100.20/udp/49594/quic-v1/p2p/<peer id>
      network_key: <worker network key>
      rpc: ~
```

Give it to a new node with `setup-node.sh --bootstrap-peers FILE`, or to a running one with `edit-config.sh --set bootstrap_peers=FILE` (menu item 8). The same rules apply to both:

- The file must be a regular file of at most 64 KiB that its group and other users can already read (`chmod 644`). The map does not stay private: the installed copy is world-readable, and the check passes the map on the node binary's command line, where other users can see it. A file with mode 600, 640 or 604, for example, is refused with the `chmod` to run, before the map reaches the node binary.
- The installed release parses the map first. A rejected map is reported with the parser's reason (for example `expected valid bls public key bytes`), and the map itself is never quoted.
- The map is installed as `/etc/telcoin/bootstrap-peers.yaml` (root, mode 644) through a temporary file and a rename, so an existing map is replaced only once the new one has passed. The start script passes `--bootstrap-peers "$(cat /etc/telcoin/bootstrap-peers.yaml)"`, which reads the file at every start. A hand edit of that file takes effect at the next restart, unchecked, and if the file goes missing or empty the node will not start.
- `.node-meta` records the installed path as `BOOTSTRAP_PEERS_FILE`. `bootstrap_peers=none` removes the flag and the file.
- A node started straight from its systemd unit is refused, because systemd cannot run the `$(cat ...)`. Convert it first with `edit-config.sh --migrate-credential` (next section).
- Without `--bootstrap-peers`, a node dials the bootstrap servers of its genesis `committee.yaml`. telcoin-network #1848 moved the testnet servers into `chain-configs/testnet/bootstrap_servers.yaml`, which a node started as these scripts start it (without `--chain`) does not read. Once a scripts release pins a tag that carries that file (`TESTNET_BOOTSTRAP_SERVERS_SHA256` in `lib/common.sh`, empty while the tag is `v0.16.0-adiri`), setup checks the file against the pin and installs it as the map of a testnet node given none, by the rules above; a map you give, or one the host recorded, wins. Mainnet has that pin (`MAINNET_BOOTSTRAP_SERVERS_SHA256`, the file at `v1.0.0`), so a mainnet node given no map gets the pinned `chain-configs/mainnet/bootstrap_servers.yaml` the same way.
- A genesis validator of a closed install takes the genesis validators' peer map instead, so it dials the other validators at start. When the network pins `committee_peers.yaml` (mainnet does: `MAINNET_COMMITTEE_PEERS_SHA256` is the file at `v1.0.0`; `TESTNET_COMMITTEE_PEERS_SHA256` is empty while the tag is `v0.16.0-adiri`), the run has `--admission closed` and no map given or recorded, and the `bls_public_key` of the node's `node-info.yaml` is one of the `authorities` of the pinned `committee.yaml`, setup checks `committee_peers.yaml` beside the other chain configs against its pin, installs it as the map by the rules above and says `Bootstrap peers: the <network> genesis validators at <tag> (committee_peers.yaml): this node is one of them and no --bootstrap-peers was given`. It is then written into `network-config` as `committee_peers` (next section). A missing or changed file stops setup before the chain configs are copied: `The <network> chain configs at <tag> publish the genesis validators' peer map in committee_peers.yaml, and <dir> has no pinned copy of it (see above). Put chain-configs/<network>/committee_peers.yaml of <tag> there, or pass --bootstrap-peers FILE; nothing was copied.` Every other node, and any node in mode open or grace, keeps the bootstrap servers. A closed genesis validator whose bootstrap peers map is another one (recorded by an earlier run, or given with `--bootstrap-peers`) gets the line `This node is a genesis validator: to dial the other validators at start and have committee_peers written, run again with --bootstrap-peers <chain-config dir>/committee_peers.yaml.`
  `edit-config.sh` never changes the bootstrap peers map on an admission or trusted nodes edit. On a genesis validator whose node does not load the pinned `committee_peers.yaml`, `--set admission=closed` says how: `This node is a genesis validator: to dial the other validators at start and write committee_peers, run edit-config.sh --set bootstrap_peers=/etc/telcoin/chain-configs/<network>/committee_peers.yaml.` That edit installs it by the rules above, merges the trusted nodes map again, comparing it with them (next section), and writes it as `committee_peers`.

### Node admission settings

The node reads its connection admission settings from three top-level entries of `<data dir>/network-config`, a YAML file it writes with its defaults on its first start; no node flag carries them.
The scripts write the three together, as the service user, and replace the entries the node wrote rather than add a second copy, because a key that appears twice stops the node:

- `admission`: the mode, `Open`, `Grace` or `Closed`.
  Open keeps today's discovery behaviour.
  Closed admits only the previous, current and next committees, the trusted nodes and the bootstrap peers.
  Grace enforces nothing beyond Open and differs only in the status the node reports, for a rollout towards Closed.
  A `snapshot_max_age_secs` the entry already holds is kept.
- `trusted_nodes`: the trusted nodes, from the installed map `/etc/telcoin/trusted-nodes.yaml` (root, mode 0644), which setup and `edit-config.sh` merge from your hubs and, on a closed node, the published trusted nodes and bootstrap servers (below), or left out when that map is empty.
- `committee_peers`: the installed bootstrap peers map `/etc/telcoin/bootstrap-peers.yaml` when the node runs with one (see [Bootstrap peers](#bootstrap-peers)) and it lists every validator of the genesis committee, or left out.

Set them on a new node with `setup-node.sh --admission open|grace|closed`, with `--trusted-nodes FILE|default|none` for the hubs, or on a running one with `edit-config.sh --set admission=...` and `--set trusted_nodes=FILE|default|none` (menu items 11 and 12).
Without `--admission`, and with no earlier choice recorded, setup leaves the admission entries of `network-config` alone on every network, mainnet validators included.
Mainnet validators are expected to run `--admission closed`, with their own hubs added by `--trusted-nodes`.
On mainnet, setup warns when a closed install ends up trusting no node at all: `Admission closed with no trusted nodes: the node admits only the previous, current and next committees and the bootstrap peers. Mainnet validators are expected to trust the published trusted nodes and bootstrap servers: run with --trusted-nodes default, or --trusted-nodes <hubs>.`
`edit-config.sh` gives the same warning after an edit that leaves a closed mainnet node trusting no node, ending `run with --set trusted_nodes=default, or --set trusted_nodes=<hubs>.`
There is no `admission=none`: `open` is what the node does without the entry.

Setup merges the map the node trusts each time it writes these entries, from up to three sources in this order: your hubs (`--trusted-nodes FILE`), then, on a closed install only, the network's pinned `trusted_nodes.yaml` and then its pinned `bootstrap_servers.yaml`.
It reads the two published files from the chain-config directory it copies the chain configs from, checks each against its pin (`MAINNET_TRUSTED_NODES_SHA256` and `MAINNET_BOOTSTRAP_SERVERS_SHA256` in `lib/common.sh`, the files at `v1.0.0`; the testnet pair is empty while the tag is `v0.16.0-adiri`, so on testnet the map is your file alone for now), and stops when one is missing or changed there.
It checks and merges copies of the two files, at most 64 KiB and one byte of each, made in a directory only root can write, and installs a bootstrap peers map it took from the chain-config directory only when the copy it installs still carries the pin (`<dir>/<file> changed after it was checked: sha256 <got>, expected <pin> (the <network> pin of <file>); the bootstrap peers map was not installed.`), so a file replaced there after its check is never used.
A key an earlier source names keeps that entry, so your entry wins over a published one with the same key; this node's own `bls_public_key` is left out of every source, with a line that says so.
A bootstrap server's entry is written with worker ids (list item `i` becomes worker `i`) and without `rpc: ~`.
A published entry with more workers than this node runs keeps workers `0` up to the node's number less one, with a line; one with fewer is left out with a warning, because the node refuses a trusted entry without every worker id it runs.
Setup stops before the map or `network-config` is written when the sources contradict each other in a way the node refuses at start: one key with two network keys, one network key under two keys, or another key with one of this node's own network keys.
When the bootstrap peers map is the published `committee_peers.yaml` (a genesis validator's, above), it is compared too, never merged; a map given with `--bootstrap-peers` is not compared.
The refusal names the key, both files and the swarm: `Trusted nodes: <key>… has network key <a>… for its primary in <file1> and <b>… in <file2>; the node refuses to start with both. Correct or remove the entry in <file1>.`
The merged map is then checked as your file is (below: the 64 KiB limit, the shape, the addresses, the node binary's parser), and a refusal names the files it was merged from.
Setup prints what went in, leaving out a source it did not use: `Trusted nodes: <n> installed in /etc/telcoin/trusted-nodes.yaml: <o> from /etc/telcoin/trusted-nodes.local.yaml, <p> from trusted_nodes.yaml and <b> bootstrap servers at <tag>`; the closing summary's `Trusted nodes:` line names the map with `(<o> yours, <p> published, <b> bootstrap servers)`.
When nothing went in, `/etc/telcoin/trusted-nodes.yaml` is removed and `network-config` has no `trusted_nodes`.
With nothing published to add and no entry left out (an open or grace install, or a network that pins neither file), the map is your file byte for byte.
A map whose bytes did not change is not written again.

Your file is kept apart, as `/etc/telcoin/trusted-nodes.local.yaml` (root, mode 0644), and setup merges again from it at every re-run and `--json` finalize, so the map follows the published files after a scripts update moves the pinned tag and keeps your entries; a re-run with nothing new leaves both maps, `network-config` and `.node-meta` byte-identical.
`--trusted-nodes default` drops your entries (the copy is removed) and keeps the published ones; `--trusted-nodes none` trusts no node at all, the published ones included, removes both maps, and stays in effect at later runs until you pass a file or `default`.
A file or `default` needs an admission mode, given or recorded; `none` does not.

`edit-config.sh` merges the same way, from your copy and the recorded mode, at `--set admission=`, at `--set trusted_nodes=`, at `--set bootstrap_peers=` on a node with an admission mode, and in menu 13 before it copies the chain configs (see [Editing the configuration](#editing-the-configuration)).
It reads the two published files from `/etc/telcoin/chain-configs/<network>/`, where setup and menu 13 install them at the pinned tag, and a closed edit stops with nothing written when one is missing or changed there: `the pinned <file> is missing or changed in /etc/telcoin/chain-configs/<network>; run menu 13 (Refresh Chain Configs) first`.
It refuses the same contradictions, naming the same files, checks the merged map as above, and prints the same `Trusted nodes:` line; a refused edit puts back every file it wrote.
`--set trusted_nodes=FILE` checks the file and keeps it as the copy before the merge, `default` removes the copy, and `none` removes both maps and needs no mode.
The merge reads the node's `node-info.yaml`, and an edit stops without it: `cannot read this node's BLS key from <data dir>/node-info.yaml, so the trusted nodes map was not merged.`
A recorded copy that has gone missing stops an edit too: `TRUSTED_NODES_LOCAL_FILE in .node-meta names <file>, which is missing; set trusted_nodes to the map again, or to none, first`.
On a host set up by an older release, a `/etc/telcoin/trusted-nodes.local.yaml` already there with other bytes than the map `TRUSTED_NODES_FILE` names stops every edit that merges until `trusted_nodes` is set again, and nothing is changed: `TRUSTED_NODES_FILE in .node-meta names <file> as your trusted nodes map (a host set up by an older release), but /etc/telcoin/trusted-nodes.local.yaml already exists and differs from it: an edit stopped after it merged the published nodes into <file> leaves them that way, so neither is taken as yours. Check /etc/telcoin/trusted-nodes.local.yaml, then set trusted_nodes to your map again (/etc/telcoin/trusted-nodes.local.yaml itself, if it is yours), or to default or none`.
Menu item 12 takes a path, `default` or `none`, and the configuration display shows the merged map (`Trusted nodes:`) and your copy (`Your trusted nodes:`).

After a merge on a closed install, setup and `edit-config.sh` count the privileged peers on each swarm: the genesis validators besides this node (`<data dir>/genesis/committee.yaml`) and the trusted nodes, a key in both counted once.
Up to 25 they say nothing.
Past 25 they print an ordinary line: `<P> privileged peers on each swarm: <v> genesis validators besides this node and <t> trusted nodes (<d> of them validators too). The node reserves 50 connections per swarm for privileged peers, sized for 25 at two connections each; past that they also use the connections public peers share, up to 128 in all. Every entry is kept.`
With ten genesis validators, seven published trusted nodes and ten bootstrap servers that is 26 on a genesis validator and 27 on any other node.
Past 64 it is a warning: `<P> privileged peers on each swarm: <v> genesis validators besides this node and <t> trusted nodes (<d> of them validators too). At two connections each that is more than the 128 connections a swarm holds, so the node cannot keep all of them connected at once. Every entry is kept; consider removing some of your own trusted nodes.`
Nothing is left out for the count.
When the count cannot be made (no `bls_public_key` in `node-info.yaml`, a genesis `committee.yaml` that cannot be read or names no validator, or a trusted nodes map that cannot be read) they warn with the reason: `cannot count the privileged peers: <reason>`.

A trusted nodes map is keyed by each hub's BLS public key, as in its `node-info.yaml`; each entry holds the hub's `primary` and its `workers`, keyed by worker id (a map, where the bootstrap peers map has a list).
Do not paste an entry from a node-info file; workers are keyed by id.
Every `network_address` is an IP address, `/ip4/<address>/udp/<port>/quic-v1` or the same with `/ip6`, with or without the `/p2p/<peer id>` part: the node does not resolve names, and keeps a `/dns...` or `/tcp` address without ever dialing it.

```yaml
<hub BLS public key>:
  primary:
    network_address: /ip4/198.51.100.30/udp/49590/quic-v1/p2p/<peer id>
    network_key: <primary network key>
  workers:
    0:
      network_address: /ip4/198.51.100.30/udp/49594/quic-v1/p2p/<peer id>
      network_key: <worker network key>
```

- The file must be a regular file of at most 64 KiB that other users can read (`chmod 644`), as a peers map must; the installed copy is world-readable.
- The node has no check command for this map, so `edit-config.sh` checks its shape on a root-only copy before it installs it, and `setup-node.sh` checks the operator's file: base58 BLS keys of 131 or 132 characters, each named once, each entry holding `primary` (with `network_address` and `network_key`) and `workers` (the worker ids of the workers the node runs, `0` alone for one worker, each with its own `network_address` and `network_key`) and nothing else, in block YAML; both then have the installed node binary parse the map before it is written into `network-config`.
  A refusal names the line and writes nothing: `<file> is not a trusted nodes map: <reason>. Each key is a hub's BLS public key, and each entry the hub's primary (network_address, network_key) and its workers keyed by worker id, with the addresses and keys from its node-info.yaml.`
- `setup-node.sh --trusted-nodes` runs the same check (`tn_trusted_nodes_shape_ok` in `lib/common.sh`) in its preflight, on a map it reads back from `.node-meta` and before the install, and stops with `--trusted-nodes: <reason>.` before anything is written or started.
- Both scripts refuse a `/dns`, `/dns4`, `/dns6` or `/dnsaddr` address, a `/tcp` one and a value that is no such multiaddr, naming the line and the entry: `line <n>: the network_address of <key>... is a DNS name (...): the node does not resolve names, so it would never dial it. Give the IP address instead; ...`.
  The bootstrap peers map is held to the same address rule, before the node's own parser, which takes such an address.
- The node itself wants the worker ids `0` up to its own number of workers less one (`0` alone with one worker) in every entry, and refuses to start otherwise.
- `.node-meta` records `ADMISSION_MODE` (in lower case), `TRUSTED_NODES_LOCAL_FILE` (setup's copy of your file, `none`, or empty) and `TRUSTED_NODES_FILE` (the merged map, or empty), the last only where setup merges, so a `--json` keygen leaves it out.
  A `--json` finalize reads `ADMISSION_MODE` and `TRUSTED_NODES_LOCAL_FILE` back from keygen's record, and an interactive re-run reads them back too, with `BOOTSTRAP_PEERS_FILE` when a mode is in effect or the network pins `bootstrap_servers.yaml` or `committee_peers.yaml`, so a re-run keeps the settings it does not name.
  On a host set up by an older release, which records no `TRUSTED_NODES_LOCAL_FILE`, the map `TRUSTED_NODES_FILE` names is your file: setup and `edit-config.sh` take it as the copy and merge it; `edit-config.sh` refuses, naming both files, when a copy with other bytes is already there.
  `edit-config.sh` records the three keys at every edit that merges; `trusted_nodes=default` empties `TRUSTED_NODES_LOCAL_FILE`, and `trusted_nodes=none` records `TRUSTED_NODES_LOCAL_FILE=none` and empties `TRUSTED_NODES_FILE`.

`committee_peers` is the node's launch inventory.
A node that starts during epoch 0 with a nonempty map refuses to start unless the map lists every committee member with its primary and the on-chain number of workers; later a gap is only logged.
At any epoch, the node also refuses an entry with an empty address, or one whose `/p2p/` part names another peer than its network key.
The scripts take the map from the bootstrap peers file, and a new data dir starts at epoch 0 at any time, so they write it only when it lists every validator under `authorities` in the data dir's `genesis/committee.yaml`, this node included; keys beside them, such as hubs, are fine.
The published `committee_peers.yaml` that a genesis validator of a closed install gets as its bootstrap peers map (see [Bootstrap peers](#bootstrap-peers)) lists them all; a map given with `--bootstrap-peers`, or the bootstrap servers of any other node, is held to the same check.
Before every write (setup, and the `admission`, `trusted_nodes` and `bootstrap_peers` edits of `edit-config.sh`) `tn_committee_peers_check` compares the keys; a map that lists fewer, such as one of hubs alone or of the other validators without this node, is left out of `committee_peers` with a warning (`<map> lacks <n> of the <m> validators of the genesis committee in <file> (<the first three keys>), so it is not written to network-config as committee_peers: ...`), and the run goes on.
When that map is the network's pinned `bootstrap_servers.yaml`, the bootstrap peers map of every node outside the genesis committee, setup and `edit-config.sh` say so in one ordinary line instead of the warning: `committee_peers is not written: the bootstrap peers are the published bootstrap servers, not the genesis validators.`
The map stays installed and on the start line, so the node still dials it at start, and it stays in the floor of the [P2P committee allowlist](#p2p-committee-allowlist).
Only the map's first-level keys count, as the node reads them: a validator's block indented under another entry, or a key inside a flow value or a quoted value, is none.
When the map has an entry for this node, it must carry the primary and worker network keys of the data dir's `node-info.yaml`, because the node stops at every start on its own entry with other keys; such a map is left out the same way, with a warning that starts `<map> has an entry for this node, <key>…, whose network keys are not this node's own`.
A map that lists one key twice at its first level is left out too (`<map> lists <key>… more than once at its first level`): the node takes it on its start line, the last entry for the key winning, but cannot read a `committee_peers` that holds it and stops at every start.
The check does not compare the number of workers in each entry.
A `bootstrap_peers` edit on a node with an admission mode writes `network-config` again, so `committee_peers` follows the peers map.

The node reads these entries from `MIN_ADMISSION_VERSION` (0.17.0, in `lib/common.sh`) on.
That floor is the first minor release after `v0.16.0-adiri`, which ignores the keys, and it waits for the node team to confirm it.
Both scripts refuse a release below the floor (`--admission needs node release 0.17.0 or later, and this run installs <release>, which ignores the admission settings of network-config.`); when they cannot tell the version, they warn and write the settings anyway.

`edit-config.sh` restarts the node after an admission edit and watches it for `TN_EDIT_VERIFY_TIMEOUT` seconds (default 60).
A node that refuses the new `network-config` stops, or restarts by itself, and the edit is rolled back byte for byte (`network-config`, both trusted nodes maps and `.node-meta`) and the node restarted on the previous files.
A node that fails after the window, or an edit kept for a later restart, is not rolled back; `journalctl -u telcoin` names the entry the node refuses.
`setup-node.sh` writes the settings before the node's first start and, as for any install, checks only that the service is active 3 seconds after it.

### Older installs: the passphrase in the unit

Two kinds of older install start the node straight from the unit's `ExecStart=` line with the BLS passphrase written into the unit: Docker installs made before setup moved the passphrase out of the unit (`docker run ... -e "TN_BLS_PASSPHRASE=<value>"`), and binary or source installs made before setup v1.1.22 (`Environment="TN_BLS_PASSPHRASE=<value>"`). Such a node refuses every edit except the move, and `update-node.sh` refuses it with the same hint. Convert it with:

```bash
sudo bash ~/telcoin-node-scripts/edit-config.sh --migrate-credential
```

It reads the passphrase out of the unit (or asks for it when it cannot be read back as one plain value), stores it as the encrypted credential, writes the current start script and unit, restarts the node (after the epoch wait on a committee node) and shreds every unit backup that held the passphrase once the node is back. See [Passphrase delivery](#passphrase-delivery). From then on edit-config, install-caddy and setup-observability edit the start script, and nothing holds the passphrase in plain text. No hand conversion is needed.

---

## Updating the node

`update-node.sh` moves the node to a newer release in two phases. Prepare builds or downloads the new binary, or pulls the new image, while the node keeps running; apply stops the node, swaps the binary or image, restarts it and checks it, and a failed check rolls back to the old binary or image, except after a one-way update (below). The phases can run together or apart, so apply can wait for a quiet window.

```bash
sudo bash ~/telcoin-node-scripts/update-node.sh                      # interactive
sudo bash ~/telcoin-node-scripts/update-node.sh --no-epoch-wait      # restart without the epoch wait
sudo bash ~/telcoin-node-scripts/update-node.sh --allow-quorum-risk  # stop even when the committee check refuses
sudo bash ~/telcoin-node-scripts/update-node.sh --discard            # drop a prepared update
```

- Updates take release tags only: `vX.Y.Z-adiri` on testnet (or a release candidate `vX.Y.Z-adiri-rcN` that you name), `vX.Y.Z` on mainnet; a branch, a commit id or `latest` is refused. A source install checks the tag out (refused when origin's tag moved or its signature is bad), builds it as `tn-build` and stages the result root-only. A release install downloads and verifies the release (see [How updates are verified](#how-updates-are-verified)). A Docker install takes only its network's release tags, resolves the tag to the image digest, and checks after the pull that Docker holds the image under that digest. The interactive prompts offer finals only: a release install defaults to the newest release on GitHub, and the Docker tag menu lists the final tags of the network's image repositories (on testnet `ghcr.io/telcoin-association/tn-testnet` and the legacy repository); type a release candidate's tag to take one. `--ref` (the Node Manager UI's flag) takes a release tag or, on a Docker install, the network's image by digest.
- A release older than the running one is refused (the `--json` `done` carries `"downgrade":true`, and `"storage_downgrade":true` when the running release is at or above `v0.16.0-adiri` on testnet; mainnet and devnet have no storage floor, so there it is always `false`). Release candidates sort before their final: rc1, rc2, then the final of the same version, then any release candidate of a higher version. A final over its release candidate and rc2 over rc1 are upgrades; a release candidate over its final is a downgrade. `--allow-downgrade` lets an interactive run on testnet go back anyway. Outside Docker, with no version marker, update-node runs `/opt/telcoin/telcoin-network --version` and logs `No version marker is recorded; the installed binary reports vX.Y.Z.` When the running release is still not known (the binary reports no release, or a digest-only Docker image whose digest differs from the one in `.node-meta`), update-node warns on testnet and devnet that it cannot check for a downgrade and goes on. On mainnet it refuses the update: `The running release is not recorded and could not be read from the installed binary, so whether <new> is older cannot be checked; on mainnet that is refused. Nothing was changed.` (on Docker, `The running release is not recorded (no release tag for the running image), ...`), then `Record the running release first: write one line vX.Y.Z to /opt/telcoin/telcoin-network.version (root, 0644), then run this again.` On Docker that line reads `Record the running release first: in <config dir>/.node-meta, set RELEASE_TAG to its release tag and DOCKER_IMAGE_DIGEST to the running image's digest, or run the image by a <repository>:<release tag> reference, then run this again.` `--allow-downgrade` does not lift this refusal. A Docker image given by digest alone takes its release tag from `.node-meta` when the recorded digest matches.
- A target older than the network's oldest supported release is refused in prepare, before anything is fetched, on all three install methods and with `--json`: `<ref> is older than v<floor>, the oldest <network> release these scripts support (...). Pick v<floor> or a newer release. Nothing was changed.` (testnet's floor is `v0.13.0`, mainnet's `v1.0.0`). A Docker release tag is checked as given, a digest alone by the release `.node-meta` records for it. On mainnet a digest alone is taken only for a mainnet release this node has installed (see [Docker Install Notes](#docker-install-notes)).
- Apply runs the floor check and the downgrade check again before any backup, epoch wait or stop, on all three install methods and with `--json`, since a scripts update can raise the floor after prepare and another apply can change the running release. A refusal keeps the prepared update and prints the same message as prepare; with `--json` it sends an `error` event and one `done` event with `"phase":"apply"`. A testnet downgrade prepared with `--allow-downgrade` needs `--allow-downgrade` again at apply.
- After each verified apply on a host with the host baseline, apply makes the AIDE baseline again before `Update complete` (or the `done` event); a failure there is a warning and never fails the apply.
- A prepared update whose binary or image changed between prepare and apply is refused. The staged binary is removed after apply, rollback or discard.
- Apply checks the committee before it stops the node and refuses a stop that would take the committee below quorum (see [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary)); `--allow-quorum-risk` overrides it for a coordinated restart. It then waits for the epoch boundary before it stops a committee node, in all four apply paths (source or release and Docker, interactive and `--json`), once the update lock is held and the new binary or image is ready. `--no-epoch-wait` or `TN_SKIP_EPOCH_WAIT=1` skips the wait.
- While the node is stopped, apply rewrites the start script and the unit from `.node-meta`, so an older install picks up the current form. The first root run on a testnet host laid out by an older release moves it to the root-owned layout first (see [System Layout](#system-layout)), and a node whose unit still holds the passphrase is refused with the `edit-config.sh --migrate-credential` hint.
- After the restart, apply checks that the node answers with its network's chain ID, that its consensus header advances between reads `TN_UPDATE_VOTE_POLL` seconds apart (default 10), and that a node that was voting (`CvvActive`) before the update votes again. Both share `TN_UPDATE_VOTE_TIMEOUT` seconds (default 600). A wrong chain ID, or a unit that is not active or an RPC that stops answering, rolls back like a failed health check, except after a one-way update. When only the window runs out while the unit is active and its RPC answers `eth_chainId` (the node is still catching up), the update is not failed: the new release keeps running, nothing is rolled back, and the script warns `... Not rolled back: the unit is active and its RPC answers, so the new release keeps running while it catches up. Watch it with check-node.sh or journalctl -u <service> -f (TN_UPDATE_VOTE_ROLLBACK=1 rolls back on this instead).` A terminal run adds `<service> runs the new release but is not following consensus or voting yet; it was not rolled back.` and `Check it again in a few minutes: bash ~/telcoin-node-scripts/check-node.sh`; a `--json` apply ends `"ok":true` with `"voting":false` in its `done`. `TN_UPDATE_VOTE_ROLLBACK=1` (only the value `1`) makes this a failed check: `(TN_UPDATE_VOTE_ROLLBACK=1: failing the update.)`, then the rollback a failed check offers (a `--json` apply rolls back on its own); after a one-way update (to `v0.16.0-adiri`, or from it to `v0.17.0-adiri`) it fails without a rollback.
- When the target is `v0.15.0-adiri` or newer (or a digest), apply removes the retired `--observer` flag from the launch file before it restarts the node.
- On testnet, when the node runs a release older than `v0.16.0-adiri` and the target is `v0.16.0-adiri` or newer (or a digest), apply is one-way. Mainnet and devnet have no storage floor: no update there is one-way. The new release migrates the consensus store in the data dir on its first start, and older releases cannot open it afterwards, so snapshot the data dir while the node is stopped before you apply. Apply warns, and warns again when the free space under `consensus-db/epochs` is less than twice the largest `epoch-N` directory. An interactive run asks whether you have the snapshot. The health window is 600 seconds unless `TN_UPDATE_VERIFY_TIMEOUT` is set to a number, which always wins. A failed check never rolls back and does not stop the node, since it may still be migrating; the unit, start script and `node.env` stay as apply wrote them, and the script prints how to restore the snapshot. A running release that cannot be read counts as older. In `--json` mode the failure ends with a `done` event carrying `"rolled_back":false` and `"storage_migration":true`, and `--check` reports `storage_migration` for the latest release. A `--json --discard` after such an apply had started the new release ends with a `done` carrying `"storage_migration":true`.
- The next release is one-way too: its first start copies the consensus database (the epoch in progress, the peer records and the batch caches) from MDBX into tndb under `consensus-db/tndb/` and deletes the MDBX files once the copy is durable. An older release does not refuse the migrated data dir: `v0.16.0-adiri` starts on it with empty epoch tables, without the node's record of its own votes and proposals, and a committee member run that way can sign conflicting messages. That release is `v0.17.0-adiri`, and `STORAGE_MIGRATION_FLOOR_TESTNET` holds its floor (0.17.0) beside 0.16.0, so apply treats an update across it as one-way: the warning, the snapshot question, the 600-second check and no automatic rollback, and `--check` reports `"storage_migration":true`. Snapshot the data dir before that update, because the snapshot is the only way back, and do not take an `--allow-downgrade` back to `v0.16.0-adiri` (see [OPERATOR.md section 4.2](OPERATOR.md#42-update-the-node)).
- `v0.18.0-adiri` is one-way as well: its first start moves the execution database from MDBX (`db/mdbx.dat`) into tn-lmdb (`db/tn-lmdb.dat`), checks the copy and deletes the MDBX files, and `v0.17.0-adiri` refuses the result at `db/database.version`. `STORAGE_MIGRATION_FLOOR_TESTNET` holds its floor (0.18.0) beside 0.16.0 and 0.17.0, so apply treats an update across it as one-way, as above, and refuses a downgrade below it with `"storage_downgrade":true`. The free-space warning still measures `consensus-db/epochs` only: check by hand that the data dir's filesystem has room for the live pages of `db/mdbx.dat` plus a quarter plus 1 GiB, or the node refuses to start. Upstream supports no way back once a node has started `v0.18.0-adiri`, a snapshot restore included: fix forward.
- A ref that starts with `-` is refused, whether it is typed at the prompt or passed as `--ref`, so it never reaches git or docker as an option; `--ref` without a value is an error too.
- In `--json` mode stdout carries JSON only, and every run ends with exactly one `done` event, including runs that stop because they are not root, find no node, find the lock held or are terminated. `--check` prints one status object and nothing else. Its `latest_ref` is the newest final release, never a release candidate: for release and Docker installs the newest release of the network on GitHub (on testnet a Docker install takes the newest final tag of its image repositories while the network has none there or GitHub cannot be read), for source installs the newest final tag on origin. Its `update_available` is true only when `latest_ref` is newer than the running release in release order, so a node on a release candidate is not offered the older final; the running release is the version marker on release and source installs, and on a Docker install the recorded release tag of the running digest (a digest equal to the newest release's is that release). It adds `"tag_moved"` when origin's tag no longer matches the local one, and `"tag_unknown"` when a Docker node runs a digest no recorded release tag names. A run that ends with the node stopped says so and how to start it; it never starts the node on its own.
- An `existing` install (a binary that setup did not build or download) is not updated by the script. It names the binary the node runs (the one in the launch file, else `BINARY_PATH` in `.node-meta`) and prints the steps: `sudo systemctl stop telcoin`, `sudo install -m 0755 <new binary> <that path>`, `sudo systemctl start telcoin`, with the `gpgv` and `sha256sum` commands that check a downloaded release first (add `--status-fd 1` to its `gpgv` line; see [Node releases](#node-releases)). On a committee node, run only the install line while the node runs, then restart with `edit-config.sh` menu item 14 (Restart node), which waits for the epoch boundary.
- Every file apply changes (the binary, the start script, the unit, `node.env`) is first copied to `/var/backups/telcoin` with its SHA-256, and a rollback refuses a backup whose hash no longer matches (see [Backups and the update lock](#backups-and-the-update-lock)). A rollback puts the unit, start script and `node.env` back with the binary, and `--discard` after an interrupted apply puts those three back too, unless a one-way update has already started the new release.
- From the stop of the node to its start, apply ignores a terminal hang-up (SIGHUP, a dropped SSH session), so the run completes. A run that still ends in that window (TERM, INT, an internal failure) puts the previous binary and launch files back from its backups, starts the unit and prints `telcoin was stopped by this run, which ended before starting it again (rc N); it is started again on the previous files. The pending update is kept: run sudo ./update-node.sh again to apply it.` (with `--json`, an `error` event before `done`). When the previous binary cannot be put back, the unit stays stopped and the error reads `telcoin was stopped by this run and the previous binary could not be put back, so it stays stopped. Recover manually: <restore commands> && sudo systemctl start telcoin`. After a one-way update has reached its first start, nothing is put back and the new release's files are started. A source apply backs up the launch files before the epoch wait and the stop, so the stopped window holds only the install, the re-render and the start.

---

## Removing a Node

Use the dedicated removal script to safely remove a node installation:

```bash
sudo bash ~/telcoin-node-scripts/remove-node.sh
```

The script automatically detects what is installed (including legacy per-role layouts) and the install method (binary/source or Docker). It guides you through removal step by step with individual confirmations for each component.

**What it removes:**
- Systemd service (stops, disables and removes the service file, its drop-ins and old unit backups)
- Docker container and optionally the image (if Docker install)
- Chain data: everything in the data directory except `node-keys/`, which stays for the next step (`Remove chain data?`, also under `TN_ASSUME_YES=true`, never takes the keys)
- Node keys and passphrase (requires typing `DELETE` to confirm -- cannot be undone); the data directory goes with them when the chain data went first
- Binary and source code, the release staging directory `/var/lib/telcoin-staging`, and the `tn-build` account with `/var/lib/tn-build` (its processes are stopped first, and a failed `userdel` is reported)
- The host files beside the node: the start scripts in `/usr/local/libexec/telcoin`, `/etc/telcoin/node.env`, the backups in `/var/backups/telcoin`, and the logrotate and journald files (`/run/telcoin` stays until reboot: it holds the update lock)
- Log directory
- Service user and group, and the `telcoin-log` group (asked separately when you keep the service user, which may still need it)
- On a testnet host, the add-ons' leftovers (the VPN self-heal units and helper, the maintainer key files, the overlay SSH rules and the `telcoin-alloy` account); the Alloy ingest token file and `telcoin-alloy.env` are shredded first
- With the last node unit on the host: the host baseline (the audit rules file, reloaded with `augenrules --load`, the AIDE config, both databases and every `HOST_BASELINE` line: `Host baseline removed. The auditd and aide packages stay installed; remove them with: sudo apt-get purge auditd aide`), the P2P new-flow limit (`telcoin-p2p-limit.service`, `/etc/telcoin/p2p-limit.nft`, the nftables table), and the [P2P committee allowlist](#p2p-committee-allowlist) without running `firewall-setup.sh` or the tool: `telcoin-p2p-allow-sync.timer` first, then `telcoin-p2p-allow-sync.service` and `telcoin-p2p-allow.service` with their unit files, the nftables table `inet tn_p2p_allow` (when nft lists it, or cannot list the tables while something else of the allowlist is there), `/usr/local/libexec/telcoin/tn-p2p-allow-sync` and last `/var/lib/telcoin-p2p-allow`, which stays when nft refused the delete so a later run tries again. The units of `--p2p-committee auto` go the same way: `telcoin-p2p-committee.timer`, then `telcoin-p2p-committee.service` with their unit files, the runner `/usr/local/libexec/telcoin/tn-p2p-committee-auto`, the engine copy `/usr/local/libexec/telcoin/tn-p2p-committee-engine` and `/var/lib/telcoin-p2p-committee`. It deletes the table and removes the state dir holding the tool's lock (`/var/lib/telcoin-p2p-allow/lock`, `flock -w 30`), as `off` does, so a sync in progress ends first; when a run holds the lock for 30 seconds, the lock cannot be opened or `flock` is missing, both stay for a later run, with a warning, and the tool binary still goes.
  While another node unit remains, all three are kept for it and the run says so.
  After removing one node of two, run `sudo ./setup-node.sh --host-baseline` again: the kept rules and AIDE config still name the removed unit.
- The encrypted key backup ([docs/key-backup.md](docs/key-backup.md)) when this run removes the keys it reads (`DELETE` typed, `--scope keys`, the leftover removal) or the worker gateway it reads, also while another node unit remains: before they go, the way `setup-backup.sh disable` does; uploaded archives are not touched. While the keys stay, the backup stays on, and the run says so and prints the `disable` command. A backup of another data dir stays, and the run says so. See [OPERATOR.md section 4.7](OPERATOR.md#47-remove-a-node).
- Any container that runs a node image of the testnet repositories, of `ghcr.io/telcoin-association/tn-mainnet`, of `ghcr.io/telcoin-association/tn-dev` or of the old `ghcr.io/telcoin-association/telcoin-network` package, whatever its name, is offered for removal; each one asks first

The removal takes the update lock before its first change and holds it to the end, so no update or edit runs while it works; it refuses while another script holds the lock. Secrets are overwritten with `shred` before they are deleted: the passphrase credential or file, and the keys and config tree when you remove them. Root-only trees are shredded as root and the data directory as the service user, before that account is removed; the script says that overwriting is best effort on SSDs, copy-on-write and cloud disks. A removal that stopped part way can be finished: run `remove-node.sh` again, and it carries on while `/etc/telcoin`, the backups, the data directory or the start scripts remain. The Node Manager UI's audit log, `/var/log/telcoin-ui/audit.log`, is kept.

The shred note now has a second line: `Decommissioning a host that held a validator key means destroying or crypto-erasing its disk and deleting every snapshot and image taken from it; shred alone does not do that.` [OPERATOR.md section 4.12](OPERATOR.md#412-the-validator-key-backup-restore-rotation-decommissioning) has the procedure.

**Wipe chain data only** (keeps keys and config, forces resync) is also available as an option inside the removal script, under the same lock.

---

## Key Backup

Your node keys are stored in `/var/lib/telcoin/node-keys/`. Back these up immediately after setup.

If you lose your keys you lose your node identity. A node that has already staked must contact the Telcoin Association, because its BLS key is registered on-chain; a node that has not can simply regenerate keys and restart.

Never overwrite or regenerate the keys once the identity has staked: the registered BLS key would no longer match the node. When you re-run `setup-node.sh` on a staked node, answer N to `Overwrite existing keys?`. To stake from a different execution address before anything has staked, keep the keys and re-sign with `prepare-stake.sh --rotate-address` (see [Staking from another address](#staking-from-another-address)).

Every disk snapshot and machine image of the node holds the keys too, and with a host-key credential (no TPM) also the key that decrypts the stored passphrase: count each one as a copy of the key. Restore a backup only once the old host is gone and cannot start again, because two hosts running one BLS key sign conflicting votes. [OPERATOR.md section 4.12](OPERATOR.md#412-the-validator-key-backup-restore-rotation-decommissioning) covers backup, restore, rotation, decommissioning and a lost passphrase step by step.

Store your BLS passphrase separately from the key files — in a password manager or secure offline location. If you lose the passphrase the encrypted key files are unreadable. The encrypted credential on the server is not a backup: it decrypts only on that host (and, with a TPM, only with that TPM).

---

## Keeping Scripts Up to Date

```bash
bash ~/telcoin-node-scripts/update-scripts.sh
```

The updater installs the latest signed release of these scripts. It reads the release tag from `RELEASE` on `main`, downloads that tag's `MANIFEST` and `MANIFEST.asc`, and checks the signature with `gpgv` against the release keys in `lib/release-keys/` (see [How updates are verified](#how-updates-are-verified)). It then lists the files whose hash differs from the manifest and asks `Install these changes? [Y/n]` (Enter means yes). Every changed file is downloaded from the release tag and checked before any is installed: it must match its `MANIFEST` hash, its `.sha256` sidecar when one is published, and `bash -n` when it is a script. Then all the changed files are installed together, files the release no longer ships are removed, and `MANIFEST` and `MANIFEST.asc` in the install directory record the installed release. On any refusal or failure the tree is left exactly as it was.

When a release ships a new `update-scripts.sh`, the running updater first downloads and verifies every changed file, the new updater among them, and then runs the release's verified copy from its staging directory. That copy installs the whole release, itself included, in one pass.

The updater refuses, with nothing changed:

- a manifest that no release key in `lib/release-keys/` signed, or that carries a bad, expired or revoked signature (`The release manifest is not signed by a Telcoin release key (<reason>); nothing was changed.`), or that is malformed or names a different release than `RELEASE`. From update-scripts 2.2.0, when no installed key made a good signature or the signing key has expired, it then prints the installer command (`Re-install the scripts with the verified installer, then run the updater again:` and `curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | bash`); a signature that does not match the manifest means a changed file, not a key problem, and gets no such hint, and neither does a revoked key: a host holds a revoked copy of a key only because a signed release shipped it, so a release signed by that key is a mistake or a compromised key in use, and the installer refuses it too;
- a release older than the installed one (a lower `serial`), or a different manifest that reuses the installed serial;
- a release whose `min_updater` is newer than both the running updater and the release's own copy of it. It then prints the installer one-liner, which installs a current release from scratch.

It does not redeploy the web UI. When UI files changed, it prints the command to run yourself:

```bash
sudo bash ~/telcoin-node-scripts/ui/install-ui.sh --update
```

(or `sudo bash ~/telcoin-node-scripts/ui/install-ui.sh` when the UI is not installed yet). It also prints `sudo systemctl restart telcoin`; on a committee node, restart with `edit-config.sh` menu item 14 (Restart node) instead, which waits for the epoch boundary.

**Release check.** `bash ~/telcoin-node-scripts/update-scripts.sh --check` reports without changing anything: it needs no root, installs nothing, asks nothing and prints no banner (it downloads into a temporary directory under `$TMPDIR` and removes it). It prints `Installed:` and `Newest:` lines (tag, serial, release date, expiry, each `(signature verified)` against `lib/release-keys/`), then `No update pending: every file matches <tag>.` or `Update pending: N file(s) to update, M to remove. Run: bash <dir>/update-scripts.sh`, and on success `Up to date with <tag>; it expires <date> (in N days).` Exit status:

| Code | Meaning |
|---|---|
| 0 | The installed release is the newest and neither has expired |
| 1 | An update is pending, or the installed or the newest release has expired |
| 2 | No signed release is installed; the installed record does not verify; the newest release cannot be fetched or verified; or the updater would refuse it (a lower serial, the installed serial with another manifest, a listed file that is not a regular file). 2 wins over 1 |

**Release expiry.** Each release's `MANIFEST` carries `date=` (the release date) and `expires=` (90 days later unless the release signer chose another). From the expiry day on (UTC) the release has expired: a newer signed release is overdue, but the old one still verifies and still installs. An update run warns `Script release <tag> expired on <date>; a newer signed release is overdue. Installing it anyway.` and `The release still verifies. If no newer one appears soon, tell support@telcoin.org.`, then goes on; `install.sh` prints the same before it installs, and `--check` warns `Installed release <tag> expired on <date> (N days ago); a newer signed release is overdue.` A 2.0.0 release has no expiry and is reported as such.

`update-scripts.sh --help` prints the usage without contacting GitHub, and any other argument is refused with exit status 2. The updater exits 0 when everything is current, updated, or the update is declined, and 1 when GitHub cannot be reached or a release is refused or fails verification. It reads its confirmation from standard input and has no `--yes` option; to answer from a script, run `printf 'y\n' | bash update-scripts.sh`. It needs `gpgv` (`sudo apt-get install -y gpgv` where it is missing; `brew install gnupg` on macOS), and runs under macOS `/bin/bash` 3.2 as well as Linux bash. Without `gpgv` it stops with `gpgv (GnuPG) is needed to verify script releases and is not installed; nothing was changed.`

**The first update from an older install.** A host whose updater is 1.1.72 or older does not know signed releases yet. Its next `update-scripts.sh` run takes the current `update-scripts.sh` through the old channel, where each file is checked against the `.sha256` sidecar published on `main` but nothing is signed. The new updater then finds no release key and no installed release, warns `First signed release on this host: fetching the release keys through their published checksums (one time only).`, takes the key files the release lists through their sidecars on the tag, verifies `MANIFEST.asc` with them and requires them to match the verified `MANIFEST`. From then on every update is a signed manifest checked against the installed keys. To skip that unsigned step, reinstall with the installer one-liner instead: it replaces the whole install directory with a verified release, so local edits to the scripts are lost.

**A host that cloned `main` before `scripts-v2.1.0`.** Its updater, update-scripts 2.0.0 (never released as a tag), checks SSH signatures, which no release carries: it stops with `Release scripts-v2.1.0 has no MANIFEST.sig; nothing was changed.` Run the installer once, with `--yes` to replace the old install:

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | bash -s -- --yes
```

The retired `lib/allowed_signers` file stays in the install directory, unused; you may delete it.

After that update, the first root run of `update-node.sh`, `edit-config.sh`, `install-caddy.sh` or `prepare-stake.sh` moves the host to the root-owned layout (see [System Layout](#system-layout)), and `sudo bash edit-config.sh --migrate-credential`, at a time you choose, moves the passphrase to the encrypted credential (see [Passphrase delivery](#passphrase-delivery)). Docker installs take the new start script and unit with their next `update-node.sh` run.

**A host on `scripts-v2.1.0`.** Its only release key is grantkee's retired RSA key, which signs no release any more, so its updater refuses `scripts-v2.2.0` and every later release: it stops with `The release manifest is not signed by a Telcoin release key (no release key in lib/release-keys made a good signature); nothing was changed.`, after the warning `a signature by key <id>, which is not a release key, was not checked` and `gpgv`'s own lines, names no remedy and exits 1. For `scripts-v2.2.0` the id is `28FD56AD2F9FAE47`, grantkee's ed25519 key, which signs that release. Nothing on the host changes and the node keeps running. Run the installer one-liner above once, as the user who owns `~/telcoin-node-scripts`: it verifies the release with the keys it carries, replaces only `~/telcoin-node-scripts`, puts the old tree back if anything fails, and does not touch the node, its data or its keys. Then `bash ~/telcoin-node-scripts/update-scripts.sh --check` reports the latest release, and where the Node Manager UI runs, `sudo bash ~/telcoin-node-scripts/ui/install-ui.sh --update` brings its copy up to date. An AWS one-click stack launched before `scripts-v2.2.0` runs it as `ubuntu` from a Session Manager shell (`sudo -u ubuntu -H bash -c "set -o pipefail; curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | bash -s -- --yes"`); until then its daily update association fails at `update-scripts.sh`.

---

## How updates are verified

### Script releases

A script release is a `scripts-vX.Y.Z` tag of this repository; `RELEASE` on `main` names the latest one and its date. The tag holds two files besides the scripts:

- `MANIFEST`: `format=1`, `release=<tag>`, a `serial` that every release raises, `min_updater` (the oldest `update-scripts.sh` that may install it), from `scripts-v2.1.0` on `date=YYYY-MM-DD` (the release date) and `expires=YYYY-MM-DD` (see [Keeping Scripts Up to Date](#keeping-scripts-up-to-date)), and one `sha256  <hash>  <path>` line for every file in the release. Updaters and installers of 2.0.0 ignore the two date keys.
- `MANIFEST.asc`: detached OpenPGP signatures over `MANIFEST`, one armored block per signer, by the release keys in `lib/release-keys/*.asc`. These are the same keys that sign node releases (below). `scripts-v2.1.0` is the first signed release (serial 1).

The installer and the updater install a release only when the signature verifies, every file matches its manifest line, and the serial is not lower than the installed one. They install all of it or none of it. A signature verifies when `gpgv`, given a keyring made from `lib/release-keys/*.asc` alone, reports good signatures by at least `TN_SIG_THRESHOLD` of those keys (one today) and no bad, expired or revoked one: the status rules are the ones for node releases below. The installer carries its own copy of the keys, written into it at the release tag; the updater uses the `lib/release-keys/*.asc` already on the host, so a release that changes the key set must be signed by a key that is in both the old set and the new one. The key files are copies of the maintainer keys in `Telcoin-Association/tn-release-signing` (`lib/release-keys/README`). `scripts-v2.2.0` replaces grantkee's RSA key with the ed25519 keys of grantkee, MavenRain and sstanfield, and no key is in both sets: the RSA key no longer signs, so a host on `scripts-v2.1.0` refuses it (`The release manifest is not signed by a Telcoin release key`) and takes it by re-running the installer once. Both read the key files with `base64` and need `gpgv`, not `gpg`.

To check a release by hand you need `gpg` and `gpgv`. Make the keyring once, in an empty directory, from the keys you already trust; the node release check below uses the same keyring:

```bash
for f in ~/telcoin-node-scripts/lib/release-keys/*.asc; do gpg --dearmor < "$f"; done > release-keys.gpg
```

Then check the installed release:

```bash
gpgv --status-fd 1 --keyring ./release-keys.gpg ~/telcoin-node-scripts/MANIFEST.asc ~/telcoin-node-scripts/MANIFEST
(cd ~/telcoin-node-scripts && awk '$1 == "sha256" { print $2 "  " $3 }' MANIFEST | sha256sum -c)
grep -E '^(release|serial|date|expires)=' ~/telcoin-node-scripts/MANIFEST
```

`gpgv` must print a `[GNUPG:] GOODSIG` line and its `[GNUPG:] VALIDSIG` line, which ends in the primary fingerprint of a shipped key (`95A38484E1CBD31D773F6AF928FD56AD2F9FAE47`, `32F886ADE9C3A88218E4B67CA0A69159FC76DBFD` or `9D72ECBEE3AA983FA8671DA511423DE08DDE052C` today), and no `BADSIG`, `EXPSIG`, `EXPKEYSIG`, `REVKEYSIG` or `ERRSIG` line. Read those status lines, not the exit status: `gpgv` exits 0 for an expired or revoked key. Every file must print `OK`, and the last line shows which release it is and until when it is current. To check a release tag before you install it, clone the tag (`git clone --quiet --branch scripts-vX.Y.Z https://github.com/Telcoin-Association/tn-node-deployment.git tnd-check`) and run the same `gpgv` and `sha256sum` lines on its `MANIFEST.asc` and `MANIFEST`, with the keyring made from the keys you already trust; [OPERATOR.md section 4.10](OPERATOR.md#410-verifying-a-release-by-hand) walks through it.

### Node releases

A telcoin-network release publishes `SHA256SUMS` and its detached GPG signature, `SHA256SUMS.asc`, at `https://github.com/Telcoin-Association/telcoin-network/releases/download/<tag>/`. `SHA256SUMS` names exactly five files: `IMAGE_DIGEST` (the release's Docker image digest), the binary tarball, and the network's `chain-configs/<dir>/committee.yaml`, `genesis.yaml` and `parameters.yaml` (`chain-configs/testnet` for an `-adiri` tag, `chain-configs/mainnet` for a mainnet tag).

`setup-node.sh --install-method release`, a Docker install given a release tag, and `update-node.sh` on release and Docker installs check a release the same way:

1. Release tags only: `vX.Y.Z-adiri` or the release candidate `vX.Y.Z-adiri-rcN` on testnet, `vX.Y.Z` on mainnet (finals only). X, Y and Z are `0` or have no leading zero, as the release pipeline names its tags. Branches, commit ids and `latest` are refused. A release candidate is taken only when it is named (see [Binary Installation Options](#binary-installation-options)).
2. `gpgv` checks `SHA256SUMS.asc` against the GPG public keys this script release ships as `lib/release-keys/*.asc`. The release is accepted only on a good signature (`GOODSIG` and `VALIDSIG`) by one of those keys. It is refused on a `BADSIG` by any key, on `EXPKEYSIG`, `REVKEYSIG` or `EXPSIG` (an expired or revoked listed key refuses even beside another good signature), and when no listed key signed it (an unsigned file, or one signed only by keys that are not shipped). A further signature by a key that is not shipped (`NO_PUBKEY`, or `ERRSIG` for a missing key) is not checked and does not refuse: the scripts print one warning that names its key id; any other `ERRSIG` (an error other than a missing key) refuses. The telcoin-network release pipeline refuses to sign, verify or publish a `SHA256SUMS.asc` that carries any signature that is not good or not by an allowlisted maintainer key, and the manual check on the install page refuses one too, so a published release only ever carries allowlisted signatures. The warning covers the one case left: a co-signer allowlisted on telcoin-network main whose key has not shipped in `lib/release-keys/` yet (the scripts' list lags main's until the next script release). The keys reach a host inside the signed script release, like every other file. This script release ships three: `grantkee.asc` (primary key `95A38484E1CBD31D773F6AF928FD56AD2F9FAE47`, expires 2028-11-16), `MavenRain.asc` (primary key `32F886ADE9C3A88218E4B67CA0A69159FC76DBFD`, expires 2028-11-10) and `sstanfield.asc` (primary key `9D72ECBEE3AA983FA8671DA511423DE08DDE052C`, expires 2028-11-19), any one of which may sign a release; the key list, the expiry dates and how a key is renewed are in `lib/release-keys/README`. With no key file installed, every release download is refused.
3. The tarball and `IMAGE_DIGEST` must match their lines, and the three chain-config lines must carry the SHA-256 values this script release pins for the network. The mainnet pins are those of the files at `v1.0.0`.
4. Only the binary is taken out of the tarball, into the root-only staging directory `/var/lib/telcoin-staging`. Its `--version` is run by the unprivileged `tn-build` account, never by root, and must name the tag's version, `X.Y.Z` (a release candidate's binary reports `X.Y.Z` too, without `-rcN`), and the network's build features (none on mainnet; `adiri`, optionally with `faucet`, on testnet).
5. A Docker image is pulled by the digest from `IMAGE_DIGEST`, one line naming the network's package by digest (`ghcr.io/telcoin-association/tn-mainnet@sha256:<digest>` on mainnet, `ghcr.io/telcoin-association/tn-testnet@sha256:<digest>` on testnet, where the legacy repository is accepted too). A line that names another repository refuses the release (`Release <tag>: IMAGE_DIGEST names <image>, but a <network> release image is ... The release is refused and nothing was pulled; report it to the node team.`). `update-node.sh` and `edit-config.sh` check that Docker holds the image under that digest after the pull, and every Docker path checks that its build features fit the network (see [Docker Install Notes](#docker-install-notes)).

A network's newest release, where a script picks one (setup's Docker default, a release install's update prompt, `update-node.sh --check` on release and Docker installs), is the newest final tag among the releases published on GitHub (`https://api.github.com/repos/Telcoin-Association/telcoin-network/releases`): drafts are skipped, pre-releases count on testnet (every Adiri release is one) and are skipped on mainnet. Its image is the one that release's signed `IMAGE_DIGEST` names, not the registry's answer. When its signed files cannot be downloaded or checked (not published yet, gpg or a key file missing), testnet takes `DEFAULT_DOCKER_IMAGE` with a warning that gives the reason and mainnet stops; a release that fails a check (a bad signature, a hash that differs) is refused on both networks and nothing is offered; the registry's digest is never taken for a release published on GitHub.

On testnet only, a Docker install or update given a release tag falls back to the digest the registry serves for that tag (`ghcr.io/telcoin-association/tn-testnet`, then the legacy repository), with a warning, when no key file is installed or the release publishes no signed files; a release that fails a check is never replaced by the registry's answer. The newest-image fallback for a testnet whose releases cannot be read from GitHub is in [Docker Install Notes](#docker-install-notes).

A source build verifies the git tag itself: the tag's signature is checked against the same `lib/release-keys` (a bad signature refuses everywhere, one that cannot be checked refuses on mainnet and warns on testnet), the tag must match the one on origin, and the chain configs, read from the tag this script release pins (testnet `v0.16.0-adiri`) rather than from the tag being built, must match the pins.

Release tarballs are built for x86_64 only. On aarch64 a release install stops with "Release TAG has no aarch64-unknown-linux-gnu tarball"; use a source or Docker install there. To check a release by hand, in an empty directory:

```bash
TAG=vX.Y.Z-adiri   # a published release tag
base=https://github.com/Telcoin-Association/telcoin-network/releases/download/$TAG
curl -fsSL -O "$base/SHA256SUMS" -O "$base/SHA256SUMS.asc" -O "$base/IMAGE_DIGEST" \
  -O "$base/telcoin-network-$TAG-x86_64-unknown-linux-gnu.tar.gz"
for f in ~/telcoin-node-scripts/lib/release-keys/*.asc; do gpg --dearmor < "$f"; done > release-keys.gpg
gpgv --status-fd 1 --keyring ./release-keys.gpg SHA256SUMS.asc SHA256SUMS
git clone --quiet https://github.com/Telcoin-Association/telcoin-network.git tn-main
git -C tn-main archive "refs/tags/$TAG" chain-configs | tar -xf -
sha256sum --check --ignore-missing SHA256SUMS
tar -xzf telcoin-network-$TAG-x86_64-unknown-linux-gnu.tar.gz
telcoin-network-$TAG-x86_64-unknown-linux-gnu/telcoin-network --version
git -C tn-main rev-parse "refs/tags/$TAG^{commit}"
```

Go on only on a `GOODSIG` line and no `BADSIG`, `EXPSIG`, `EXPKEYSIG`, `REVKEYSIG` or `ERRSIG` line: `gpgv` also prints `Good signature from` and exits 0 for a revoked or expired key. `sha256sum` must print `OK` for all five names: the `git archive` line puts the tagged chain configs at the paths `SHA256SUMS` names, and without it `--ignore-missing` skips the three chain-config lines silently. The scripts also compare those three lines with the hashes they pin for the network. Then check the binary's `--version` (run it as an unprivileged user): `telcoin-network-cli Version: X.Y.Z` names the release, `Commit SHA:` is the commit the last line prints, and `Build Features:` reads `adiri` (possibly with `faucet`) on testnet and nothing on mainnet. [OPERATOR.md section 4.10](OPERATOR.md#410-verifying-a-release-by-hand) has the full check.

---

## Web UI (optional)

A small, self-contained web UI for managing a node from your browser: health at a glance, live logs, configuration, and OpenTelemetry traces. It is **optional** — nodes run fine without it.

### Install

```bash
sudo bash ~/telcoin-node-scripts/ui/install-ui.sh
```

The installer creates an unprivileged `telcoin-ui` system user, installs the app under `/opt/telcoin-ui`, and runs it as a systemd service. No further manual `sudo` setup is required. Everything the UI runs is root-owned: the app, its Python venv in `/opt/telcoin-ui-venv` (Flask installed with `pip --require-hashes` from `ui/requirements.txt`), the engine scripts in `/opt/telcoin-ui-update` and the helper. The UI account writes only `/var/lib/telcoin-ui`. The installer takes its files only from a checkout that no account other than root, you or another administrator (`sudo` or `adm` member) can write.

It checks everything before it changes anything that is running. If Flask cannot be installed, a UI source file is missing, the helper does not parse, or `visudo` rejects the new sudoers whitelist, it stops and the running UI, its helper and its sudoers file stay as they were. The whitelist is renamed into place at step 11, just before step 12 starts or restarts the UI service; a failure after the helper is installed leaves the new helper with the old whitelist, so run the installer again.

`update-scripts.sh` does not redeploy the UI. When a script release changes UI files, it prints the command, and you run it:

```bash
sudo bash ~/telcoin-node-scripts/ui/install-ui.sh --update
```

A UI whose helper is older than the server expects shows a banner saying the helper is outdated until you do. After the update, open the UI again with the new `open-ui.sh`.

The UI's privileged actions run its own copy of the scripts in `/opt/telcoin-ui-update`, release keys included (`lib/release-keys/*.asc`). A key that a script release adds or renews reaches the UI only after `install-ui.sh --update`, like every other script file.

### Access

The UI binds to `127.0.0.1:8080` only — it is **never** exposed to the network. Reach it over an SSH tunnel, with the UI's access token.

The installer writes a random token to `/etc/telcoin-ui/token` (root:telcoin-ui, mode 0640). Every API call must carry it, so a page on another site, or another local user who can reach the port, cannot drive the UI. From your local machine, `open-ui.sh` (in the scripts directory; copy it to your computer) reads the token over SSH, opens the tunnel and opens your browser at `http://127.0.0.1:8080/#t=<token>`:

```bash
./open-ui.sh user@SERVER_IP
```

The token travels in the URL fragment, which the browser never sends to the server. The tunnel listens on `127.0.0.1` only, and when another local process already holds port 8080 the tunnel fails and no browser opens. Ctrl+C closes the tunnel.

Or do it by hand:

```bash
ssh -L 127.0.0.1:8080:127.0.0.1:8080 user@SERVER_IP
# on the server: sudo cat /etc/telcoin-ui/token
# then open http://127.0.0.1:8080/#t=<token> in your browser
```

Use `127.0.0.1`, not `localhost`, which may resolve to `::1` first and reach a different listener. To replace the token, which closes every open UI session, run `sudo bash ~/telcoin-node-scripts/ui/install-ui.sh --rotate-token`, then open the UI again with `open-ui.sh`.

### External dashboard access (optional, via Caddy)

By default the UI is localhost-only (SSH tunnel). If you'd rather reach it at your own domain over HTTPS, `install-caddy` puts [Caddy](https://caddyserver.com) in front of it as a reverse proxy with automatic Let's Encrypt TLS and a login.

Public access is **read-only** — Caddy stamps an unforgeable header that the UI server enforces, so every management action (start/stop, config edit, update, setup, remove) is refused over the public path. Full management stays on the **SSH tunnel** (localhost).

Enable it from the UI under **Settings → External Dashboard Access**, or on the server:

```bash
sudo bash ~/telcoin-node-scripts/install-caddy.sh
```

Choose **Dashboard** from the menu, then pick the domain, a login username (not forced to `admin`), and a password of at least 16 characters (the menu offers to generate one). A script passes the password on standard input with `--password-stdin`, never on the command line. The dashboard and public RPC are refused on a staked mainnet validator, and on a mainnet node whose stake cannot be read. When the local node cannot give the stake, it is read from `https://rpc.telcoin.network` only if that endpoint answers with chain 731; otherwise the refusal says the stake was not read there. A node with no `NETWORK` in `.node-meta` and a genesis on neither 731 nor 2017 is refused too, and the message names the chain id it found.

- **Set the DNS A record first.** Point your domain at the server's public IP (the router's public IP if it's behind NAT) **before** enabling — Caddy requests the certificate on first start, so the record must already resolve or issuance fails and Let's Encrypt rate-limits retries. The wizard checks propagation before continuing.
- **Give it its own hostname.** The dashboard can't share a name with the [public RPC endpoint](#public-rpc-endpoint-https--wss). If your node has a public name like `node7.adiri.telcoin.network`, keep that for RPC and put the dashboard on `dashboard.node7.adiri.telcoin.network`.
- **Ports:** forward **443/tcp (required)** to the node; **80/tcp is recommended** (it adds the http→https redirect and a fallback for certificate issuance/renewal) but not required — Caddy obtains the certificate over 443. The script adds the `ufw` rules for 80/443 for you, even while ufw is off, so a later `ufw enable` keeps the site up. (Inbound forwarding is off by default on most routers, so this is something you set up explicitly.)
- **Conflicts:** Apache/Nginx and Caddy can't share ports 80/443. The interactive installer detects a conflicting web server and offers to stop, disable, or remove it (or quit), and it won't overwrite a Caddy config it didn't create.
- **Treat the login as a read-only credential, and rotate it.** The username/password gate only the public **read-only** view (it's stored as a bcrypt hash in the Caddyfile); it grants no management access — that stays on the SSH tunnel. If the credential leaks, the blast radius is read-only, but rotate it anyway by re-running `install-caddy.sh` (re-prompts and rewrites the hash). Don't reuse a password you use elsewhere.

Disable any time from the same **Settings** panel.

### Traces & Settings

The **Settings** tab can start/stop a local Jaeger instance and toggle OpenTelemetry tracing on the node; the **Traces** tab browses the collected spans. Jaeger's own UI (`:16686`) and the OTLP endpoint (`:4317`) are likewise localhost-only and reached through the same tunnel. Tracing registers the node with Jaeger as `telcoin`; the Traces tab still finds spans from an older `telcoin-observer` or `telcoin-validator` name.

### Setup wizard

The wizard runs `setup-node.sh` in two phases: key generation, then finalize once you have backed up the keys. On the Configure step, the Public RPC card asks for the public RPC hostname. It suggests the node's own name, checks the name with the hostname rule below, warns when the name already serves the dashboard, and checks DNS against the public IP the wizard uses (when you press "Check DNS" and when the field loses focus). A DNS mismatch is only a warning, because `setup-node.sh` checks again before it enables public RPC and keeps the node private while the name does not resolve. Continue needs a valid hostname while Public is selected. The review step reads "Public at <hostname>" or "Private".

The Install step offers three methods: a signed release (the release tarball, checked as [How updates are verified](#how-updates-are-verified) describes), a source build of a release tag, and Docker. The tag field starts at the latest release tag for the network. The Docker field takes a release tag or an image digest, and `latest` is refused. Its default is the image the scripts pick as the newest (setup's Enter, never a release candidate); it takes images from both testnet repositories, and a release candidate tag you type on testnet. On testnet the default is the source build. The mainnet defaults are the signed release with logs in the systemd journal, and the wizard offers `--allow-no-tpm` only when the host audit finds no TPM2. The Mainnet card is enabled from the mainnet release, `v1.0.0`; on the older `scripts-v2.2.0` it stays disabled.

When the server refuses a setup request, the wizard shows the server's own message on the step where you clicked; at finalize the button stays available for a retry. After finalize, the completion card shows the public RPC state: enabled or private, the hostname, the HTTPS and WSS URLs `node-info.yaml` advertises, and whether the WebSocket port listens.

Dashboard and public RPC hostnames must have two or more labels of letters, digits and inner hyphens, each label at most 63 characters and the whole name at most 253, and must not be an IPv4 address. The page, the server and the helper apply the same rule, and the page sends names lowercased without a trailing dot.

### System tab

The Public RPC card shows whether `node-info.yaml` advertises the endpoint to peers over HTTPS and WebSocket and whether the node's WebSocket port is listening. It warns when only HTTPS is advertised or the port is closed, and says when the advertised name differs from the one Caddy serves. When `node-info.yaml` advertises an endpoint that Caddy no longer serves, the card offers "Withdraw advertisement", which runs rpc-disable and restarts the node. A Caddy site written by `install-caddy.sh` 1.3.0 or older gets a refresh button, which is a Caddy reload. The hostname field suggests the node's own name, and typing the dashboard's hostname opens a box that moves the dashboard to `dashboard.<name>` in the same step.

Before you confirm public RPC, the page shows the same exposure summary that `install-caddy.sh` prints.

The Host Security Audit card shows the output of `check-node.sh --audit`. When the firewall is off, the firewall card can turn it on: it asks for the SSH sources (addresses or CIDRs, /8 or narrower, at most 16) and passes them to `firewall-setup.sh` as `--ssh-from`. On mainnet `firewall-setup.sh` refuses without a list, and the card shows its message as written. The form also has an optional "P2P sources" field with the same rule (at most 16 addresses or CIDRs of /8 or narrower, split on commas, spaces or new lines; never /0 or the unspecified address), passed as `--p2p-from`: when given, the P2P ports accept those sources only, and the confirm dialog says peers outside the list cannot reach the node. When empty, the engine keeps the `P2P_ALLOW_FROM` it has stored, else every address with the new-flow limit. A bad entry is named by its list (`SSH sources: not an address or a CIDR of /8 or narrower: X`, `P2P sources: ...`, `at most 16 P2P sources`). The form shows only while ufw is off, so to set, change or drop a P2P list on a running firewall use `firewall-setup.sh --enable --p2p-from LIST` or `--p2p-anywhere` on the server; the form has no field for `--ssh-anywhere` either.

The firewall card shows the kept P2P list as "P2P sources" ("every address" when `.node-meta` has none, a note when `P2P_ALLOW_FROM` is set more than once) and, when the engine reports it, "P2P new-flow limit": `active, N packets per minute of new, unanswered flows per source after a burst of B`, with ` (not restored at boot)` when the boot copy is missing or differs, or `inactive:` with the reason (`a P2P source list is set`, `nftables is not installed`, `not applied yet; enable the firewall`, `state could not be read`). The card does not show `persistent_reason`; `firewall-setup.sh --json --status` has it.
A "P2P committee allowlist" row follows the limit row when the engine reports `p2p_committee`: `off`, the reason in words (`on, but tn-p2p-allow-sync is missing; run firewall-setup.sh --p2p-committee sync on the server`, `on, but tn-p2p-allow-sync could not report its status`), or `on` with the addresses allowed, the bootstrap floor, the static networks, the age of the last good sync, staleness and its reason, `not restored at boot` and `the sync timer is not running` when those apply.
The limit row then reads `the P2P committee allowlist replaces it`, and "P2P sources" reads `committee allowlist`, plus the kept list.
The card cannot turn the allowlist on or off; see [P2P committee allowlist](#p2p-committee-allowlist).

The Network tab links the network's status page only where one exists: testnet links `https://status.adiri.telcoin.network/`, and mainnet, devnet and an unknown network show no link (`STATUS_PAGE_LINKS` in `ui/server.py`; the page renders only an https link).

The firewall card lists node ports beyond its three toggles, read-only. CPU counts are physical cores, shown as "8 (16 threads)".

The setup wizard's preflight judges the hardware tiers of the wizard's network, the tables in [Hardware](#hardware). It comes before the Network step, so it shows the testnet tiers until you pick another network and go back to it, which fetches that network's tiers.
It judges cores exactly and RAM and disk with the shell's 5 % slack, and a RAM or disk size read as zero counts as not measured, as in the shell.
Each tier reads like the tables, cores with vCPU (`3 cores (6 vCPU)`) and disks as `350 GB` or `2 TB`, followed by the detected host (its disk in decimal GB), the tier set it compared with and the single-core note.
When the server could count only logical CPUs, the detected line reads `Detected 8 logical CPUs / ...`, followed by `Physical cores could not be counted, so the tiers are compared with logical CPUs; with hyperthreading that is up to twice the physical cores.`

### Validator view

The server decides the view from the network, so a newly staked validator opens in the validator view during its initial sync. It asks the network's public RPC for the node's `getValidator` record first (testnet `https://rpc.adiri.tel`, mainnet `https://rpc.telcoin.network`; at most two endpoints, three seconds each, and only one whose `eth_chainId` matches the node's chain), then the node itself once it is synced, then the last answer saved in `/opt/telcoin-ui/node-role.json` for the same execution address. With none of these the node shows as a full node, and a banner says the role is not known; a banner also says when the view comes from a saved answer. `NODE_TYPE` in `.node-meta`, the legacy unit names and an external container's `node-info.yaml` no longer decide the view.

On a synced node, the Current Epoch tile counts down to the epoch boundary, corrected for a browser clock that differs from the server's, and shows the activation epoch, the earliest committee seat and the epoch the validator is seated in, if it holds a seat in this epoch or the next two.

### Long-running actions

Progress panes read one stream per action. Stray script output appears as log lines, warnings are yellow, and a dropped connection adds a line asking you to check the status before you retry; updates and config saves no longer reconnect on their own, which could run the action a second time. An update or a config save on a committee node can wait up to 30 minutes for the epoch boundary (see [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary)), with a progress line every 15 seconds. Keep the page open until the action finishes: leaving the tab stops the script. A one-way update across `v0.16.0-adiri` (see [Updating the node](#updating-the-node)) shows its warning in the pane when you prepare it (the next release's one-way step does not yet), and after the restart its health check can take up to 10 minutes. Update a committee node to the next release from a terminal, not from this page: the UI's `--json` apply rolls back without asking after a failed check, and that rollback starts `v0.16.0-adiri` on an empty epoch store (see [Updating the node](#updating-the-node)). During an update's epoch wait nothing has changed yet, so stopping there leaves the node as it was. A config save writes its change before it waits, so a save stopped before its restart is rolled back: every file it changed is put back, and the result says so (`rolled_back: true`). Once the restart has been issued, the edit stays.

### Config tab and update panel

The Config tab moves an older install's passphrase to the encrypted credential ("Migrate to an encrypted credential", `edit-config.sh --migrate-credential`) and re-seals an existing credential ("Re-seal the passphrase credential", `edit-config.sh --reseal`). Both run the quorum check, wait for the epoch window and restart a running node, and both put every file back when the node does not come up. The update panel reports a refused downgrade, a node that is not voting after the update (rolled back unless the update was one-way), and a release tag that now points at another commit than the one installed.

### Security model

- Binds `127.0.0.1` only; never `0.0.0.0`. Reached via an SSH tunnel — no new firewall ports — unless you opt into public access via Caddy (above), which is **read-only** and enforced server-side.
- Every API request must name the UI's own host (`127.0.0.1`, `localhost` or `[::1]` on port 8080; anything else gets 421) and carry the access token (401 without it). A request that changes something must also be a JSON `POST` (415 otherwise) with no foreign `Origin` (403). Bodies are capped at 64 KiB, changes are rate-limited (429), and every change and every refused request is logged with secrets left out: by the server to the journal (`journalctl -u telcoin-ui | grep '"audit":1'`), and by the helper to the root-only `/var/log/telcoin-ui/audit.log`.
- `telcoin-ui.service` sets `LimitCORE=0`, which the helpers it runs under sudo inherit, so a crash writes no core dump that could hold the UI token or a setup passphrase. `NoNewPrivileges` stays unset because the UI needs sudo.
- The UI runs as the unprivileged `telcoin-ui` user. Its `sudo` rights come from one sudoers drop-in, `/etc/sudoers.d/telcoin-ui` (mode 440). The installer builds a new whitelist under a dotted name that sudo ignores and checks it with `visudo -c` (step 5). It renames the candidate over the live drop-in at step 11, after the helper, the engine copies, the UI files and the unit are in place; step 12 then starts or restarts the UI. A rejected candidate is discarded and the live drop-in stays as it was. The drop-in grants nothing else:
  - `systemctl start|stop|restart` for the unified `telcoin` unit and for the legacy `telcoin-observer` and `telcoin-validator` units.
  - Named sub-commands of one root-owned helper, `/usr/local/sbin/telcoin-ui-helper`, which performs every other privileged action. Most are pinned to fixed arguments. The few that take a value (an update ref, a config field and value, a hostname, a log-rotation size, a domain, a container name) wildcard it in sudoers, and the helper validates it before use. The helper runs root-owned copies of `update-node.sh`, `edit-config.sh`, `setup-node.sh`, `install-caddy.sh`, `firewall-setup.sh` and `check-node.sh` from `/opt/telcoin-ui-update`. When that copy of the library lacks a function the helper needs, or a script lacks the flag that takes a secret on standard input, the helper refuses the action and says to run `update-scripts.sh` and then `install-ui.sh --update`.
  - Secrets never pass through sudo: the server writes the BLS passphrase and the dashboard password to the helper's standard input, and the helper hands them to the script on its standard input (`setup-node.sh --passphrase-stdin`, `install-caddy.sh --password-stdin`). Only the non-secret `TN_SETUP_*` setup values are kept across sudo, and only for `setup-keygen` and `setup-finalize`.
- The helper speaks API 3 (`helper-version` prints 3): node subcommands take no `observer|validator` argument, every argument is checked against a pattern before anything runs, and the helper finds the node the way `lib/fallback.sh` does. The installer swaps the whitelist in last, so an interrupted run leaves the old whitelist with the new helper.
- `docker-detect` lists the running containers whose image comes from a repository the library recognises for testnet, mainnet or devnet, `ghcr.io/telcoin-association/tn-dev` among them, as remove-node's container scan does; the page shows them as externally deployed nodes, with status and logs only. `docker-status` and `docker-logs` take only a container name that `docker-detect` reports.
- Config edits go through `config-set`, which accepts only these fields and value shapes; `edit-config.sh` then does the full checks: `primary_listener` and `worker_listener` (a QUIC multiaddr), `metrics` (`<IPv4>:<port>` or `off`), `verbosity` (`-v` to `-vvvvv`), `docker_image`, `bootstrap_peers` (`none` or an absolute path), `state_export` (`off`, `unlimited` or 1 to 999999) and `allow_private_forward_targets` (`true` or `false`). The page has no inputs for the last three yet, and its metrics field does not accept `off`; use `edit-config.sh` on the server for those.
  `admission` and `trusted_nodes` are not among the fields `config-set` accepts yet: set them with `edit-config.sh` on the server (see [Node admission settings](#node-admission-settings)).

### Service management

```bash
systemctl status telcoin-ui
journalctl -u telcoin-ui -f
```

---

## Public RPC endpoint (https + wss)

Optional. Serves your node's JSON-RPC at `https://<domain>/` and its WebSocket at `wss://<domain>/`, and advertises both on-network so gateways and wallets can find the node. Without it (the default), RPC stays on `127.0.0.1`.

On mainnet this site is for nodes that are not validators. A mainnet validator's public RPC is its worker gateway, on a host of its own, and its keys advertise the gateway's name: with no `--rpc-domain`, key generation writes the node's default name, `https://v<label>.telcoin.network/` (`<label>` is the first five characters of its BLS public key, lowercased), into `node-info.yaml` with no WebSocket URL and records `RPC_ADVERTISED_VIA=gateway`; the Telcoin Association (TAO) creates its A record once the operator sends it the name and the gateway host's static public IP. A name of your own, given with `--admission closed --rpc-domain <name>` at key generation or later with `install-caddy.sh --phase=rpc-advertise --rpc-domain <name>`, is encouraged; on mainnet `--rpc-domain` without `--admission closed` sets up a node that is not a validator, with a WebSocket URL for this site, and key generation notes that a validator must pass `--admission closed`. `rpc-enable` refuses a mainnet node that runs admission closed, as a validator does, a mainnet node fronted by a gateway (`GATEWAY_UPSTREAM`), and any node that advertises a gateway: a node that is not a validator and kept the default name runs `--phase=rpc-unadvertise`, then `--phase=rpc-enable --rpc-domain <name>`. See [OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway) and [section 2.12](OPERATOR.md#212-generate-mainnet-keys-before-genesis).

reth never listens publicly. [Caddy](https://caddyserver.com) holds the TLS certificate (automatic Let's Encrypt) on port 443 and proxies to reth on loopback: JSON-RPC to `RPC_PORT` (8545), WebSocket upgrades to `WS_PORT` (8546). `install-caddy.sh` keeps this in the same Caddyfile as the optional [dashboard](#external-dashboard-access-optional-via-caddy); changing one site never touches the other. It needs Caddy 2.8.0 or newer (the dashboard's `basic_auth` and the RPC site's page depend on it) and refuses an older Caddy, with install instructions, before it writes anything.

The site `rpc-enable` writes is block v2, stamped `# tn-rpc block v2` in the Caddyfile:

- The WebSocket upgrade match ignores case, so `Connection: upgrade`, as Google's load balancer and nginx send it, gets the WebSocket just as `Connection: Upgrade` does.
- CORS preflight (`OPTIONS`) is answered at the edge.
- A browser `GET` or `HEAD` gets 405 with `Allow: POST, OPTIONS` and a short page: what the hostname is, its https and wss URLs, a `curl` example and a link to https://docs.telcoin.network/. The page lives in the Caddyfile, so rpc-disable removes it with the site.
- JSON-RPC request bodies are capped at 2 MB (Caddy's `2MB`, which is 2,000,000 bytes). A larger request gets 413; reth sees its headers and the first 2,000,000 bytes, then the connection is cut, so reth never receives a complete oversized request. The largest legitimate request, a raw transaction at the pool's 128 KiB limit, is about 256 KiB once hex-encoded. The cap covers the JSON-RPC handler only, not WebSocket messages.
- There are no server timeouts and no per-IP limits. [Public node tuning](#public-node-tuning) explains why, and what to set in reth instead.

### DNS first

The RPC endpoint and the dashboard need different hostnames:

| Hostname | Serves |
|---|---|
| `nodeN.<suffix>`, e.g. `node7.adiri.telcoin.network` | public RPC (https + wss) |
| `dashboard.nodeN.<suffix>`, e.g. `dashboard.node7.adiri.telcoin.network` | Node Manager dashboard (optional) |

One name can't carry both. `install-caddy.sh` refuses the clash before it writes anything. It trims each hostname, lowercases it and drops one trailing dot, then uses only that form; a name that is not valid, or an IP address, is refused with the reason (Caddy needs a DNS name to get a certificate).

Create each A record **before** you enable the site, pointing at the server's inbound public IP. Caddy asks Let's Encrypt for a certificate as soon as the site loads. If the name doesn't resolve to this server yet, issuance fails and retries get rate-limited. Allow inbound TCP 443 (required) and 80 (recommended), and forward both if the server sits behind a router. Behind NAT, or on a server with several addresses, the inbound IP isn't the one the scripts detect; pass it with `--public-ip <ip>`.

### New install

In step 3, `setup-node.sh` asks about RPC access. Choose `2) Public`, enter the domain, and give the inbound IP if you're behind NAT (Enter auto-detects). Flags skip the prompt:

```bash
sudo bash ~/telcoin-node-scripts/setup-node.sh --rpc-domain node7.adiri.telcoin.network
sudo bash ~/telcoin-node-scripts/setup-node.sh --rpc-domain node7.adiri.telcoin.network --public-ip 203.0.113.10
sudo bash ~/telcoin-node-scripts/setup-node.sh --no-public-rpc    # private, no prompt
```

`--rpc-public` on its own no longer makes RPC public. Without `--rpc-domain` it prints a warning and the node stays private.

With a domain, key generation already advertises `https://<domain>/` and `wss://<domain>/` in `node-info.yaml` (keytool `--rpc-http`/`--rpc-ws`, available since `v0.12.0-adiri`), and setup records `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `PUBLIC_WS_URL` in `.node-meta`. After the node starts, setup checks DNS (`install-caddy.sh --phase=rpc-check-dns`) and then enables the endpoint (`--phase=rpc-enable`). That run writes the Caddy site, finds `node-info.yaml` already advertising the URLs, and doesn't restart the node. If DNS doesn't point at the server yet, or you chose not to start the node, setup still completes and prints the exact `rpc-enable` command to run later.

Automation can set the URLs one by one: `--rpc-http` and `--rpc-ws` override what goes into `node-info.yaml`, and `--public-rpc-url` and `--public-ws-url` override the `.node-meta` values. Any of the four left out is derived from `--rpc-domain`. An explicit URL that differs from the domain is replaced when `rpc-enable` runs, and setup warns about that up front. See [setup-node flags](#setup-node-flags).

### Existing node

Set up DNS, then:

```bash
sudo bash ~/telcoin-node-scripts/install-caddy.sh --phase=rpc-enable --rpc-domain node7.adiri.telcoin.network
```

Add `--public-ip <ip>` behind NAT. `rpc-enable` first prints what the endpoint exposes and asks for a yes; run from a script with no terminal, it needs `--yes` (`-y`) and otherwise stops before any change (`setup-node.sh --rpc-domain` passes `--yes`, because the domain is your consent). On mainnet it is refused for a node that runs admission closed or is fronted by a worker gateway, for a staked validator, and when the stake cannot be read. For a guided run, start `sudo bash ~/telcoin-node-scripts/install-caddy.sh` and pick `[2] Public RPC endpoint`; it checks DNS before it changes anything.

**If the dashboard already sits on `nodeN`**, move it and enable RPC in one step. Create the A record for `dashboard.nodeN.<suffix>` first (Caddy needs a certificate for that name too), then:

```bash
sudo bash ~/telcoin-node-scripts/install-caddy.sh --phase=rpc-enable \
  --rpc-domain node7.adiri.telcoin.network \
  --move-dashboard-to dashboard.node7.adiri.telcoin.network
```

Only the dashboard's hostname changes; its login stays the same. The interactive menu offers the same move when it sees the clash.

### What `rpc-enable` does

1. Works out what the node needs before it changes anything: whether reth serves WebSocket or the launch file needs `--ws` (a dry run of that edit on a copy), and whether worker 0 in `node-info.yaml` already advertises the URLs. When both are already right, the node steps below are skipped: nothing is edited, nothing waits and the node is not restarted.
2. When a node change will follow, takes the update lock before anything else. While `update-node.sh` holds it, the run is refused with nothing changed: "an update is in progress (PID N); try again when it has finished."
3. Writes the `tn-rpc` site into `/etc/caddy/Caddyfile`, leaves any dashboard site as it was, reloads Caddy (or starts it), and adds the ufw rules for 80/443 whether or not ufw is active. ufw keeps rules while it is off and applies them once it is enabled, so a later `ufw enable` does not cut the site off.
4. On a node voting in the current committee, checks that a restart keeps the committee above quorum (`TN_ALLOW_QUORUM_RISK=1` overrides) and waits for the epoch boundary before the first node edit (`TN_SKIP_EPOCH_WAIT=1` skips the wait; see [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary)).
5. If nothing listens on `WS_PORT` and the node was started without `--ws`, adds `--ws --ws.addr 127.0.0.1 --ws.port <WS_PORT>` to the node command in the start script, after a backup to `/var/backups/telcoin`. A launch line that ends in a `#` comment is refused with that reason. When the flag cannot be added, it advertises https only and prints why, and the site's page leaves out the wss:// URL.
6. Sets worker 0's `rpc` in `node-info.yaml` to `https://<domain>/`, plus `wss://<domain>/` when step 5 passed. It uses `keytool set-rpc` from the node's own release (the binary or Docker image in the launch file) and falls back to a python3 editor. Only worker 0 is edited, as `set-rpc` does; testnet nodes run one worker today. The node publishes this in its signed kad record, which is where gateways and wallets look for it.
7. Restarts the node once so the record and any new `--ws` flag take effect. If the node fails to start, the `node-info.yaml` and launch-file edits are rolled back, the node is restarted on its old config, and the script says what it rolled back, whether the node came back, and to look in `journalctl -u <svc> -n 100`. A node that is still replaying its database is left to finish; the change applies once it's up.
8. Records `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `PUBLIC_WS_URL` in `.node-meta`, and releases the update lock.

A run can succeed with open items: the endpoint serves, but something is left for later, such as `node-info.yaml` missing (not advertised), no node service to restart, the node still starting after 60 seconds, or wss:// not advertised or not answering yet. Each gets a warning, and the closing summary (the `done` message in `--json` mode) lists them as open items.

Every Caddyfile change runs through `caddy validate` first, with the output shown and password hashes redacted. A failed check leaves the live file alone. A running Caddy is reloaded, not restarted, and a rejected reload puts the previous file back. (One exception: if the Caddyfile being replaced turned off Caddy's admin API, which `reload` needs, Caddy is restarted once and the script says so.) Running `rpc-enable` again with the same domain is safe: the node isn't restarted when `node-info.yaml` and the launch file are already right.

`install-caddy.sh` needs the `lib/common.sh` shipped with it; with an older library it exits 2 and says to run `update-scripts.sh`. In `--json` runs a refusal, such as a hostname clash with the dashboard, is an `error` event carrying the reason, then `done`, and warnings are `warn` events. A value flag given last, with nothing after it (`--rpc-domain` alone, say), is a usage error: exit 2, as an `error` event and `done` in `--json` mode or an `[ERROR]` line otherwise.

### Check it

```bash
sudo bash ~/telcoin-node-scripts/check-node.sh
sudo bash ~/telcoin-node-scripts/install-caddy.sh --phase=rpc-status
```

`check-node.sh` has a public RPC block: the domain, Caddy's state, an https and a wss probe (sent through Caddy on loopback, so the real certificate is checked), the WS port, and the URLs `node-info.yaml` advertises. It ends with `public RPC: OK`, or with `public RPC: WARN -- <reasons>` and the command that fixes it. Run it with `sudo`: `.node-meta` is root-only, and without it the block reports `unknown`. A private node shows `public RPC: not configured (private node)`. On a node that advertises a worker gateway (`RPC_ADVERTISED_VIA=gateway`), the block checks the gateway's name instead, with one `GET https://<name>/health` and no wss probe, and says so when the node's default name does not resolve yet because the TAO has not created its A record ([OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway)).

`--phase=rpc-status` shows whether the site is enabled, what `node-info.yaml` advertises, and whether reth's WebSocket port is listening.

Both report a site written by `install-caddy.sh` 1.3.0 or older as stale (`"block_stale": true` in `--json --phase=rpc-status`) and print the command that refreshes it: `--phase=rpc-enable` again with the same hostname. That rewrites the site with a Caddy reload and does not restart the node when `node-info.yaml` and the launch file are already right. The Node Manager UI offers the same refresh as a button.

### Backups

Before every Caddyfile write, the live file is copied to `/etc/caddy/Caddyfile.bak.<YYYYmmdd_HHMMSS>` with its owner and mode. `install-caddy.sh` keeps the newest five of these and deletes older ones. It never deletes `Caddyfile.tn-orig` (the hand-made Caddyfile it found before it first took over the file) or the backup of the change it is making.

### Turn it off

```bash
sudo bash ~/telcoin-node-scripts/install-caddy.sh --phase=rpc-disable
```

The endpoint goes first. rpc-disable removes the `tn-rpc` site with its page (a Caddy reload: no lock, no wait), then removes `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `PUBLIC_WS_URL` from `.node-meta`. Only then, and only when worker 0 still advertises something, does it take the update lock, wait for the epoch boundary on a committee node, clear worker 0's `rpc` in `node-info.yaml` and restart the node. While `update-node.sh` holds the lock, the site is already gone and the run says that `node-info.yaml` still advertises the endpoint; run rpc-disable again when the update has finished. The dashboard keeps running if it's enabled. Once no site remains, the ufw rules for 80/443 are removed, whether or not ufw is active. The `--ws` flag stays in the launch file; reth's WebSocket only listens on `127.0.0.1`. On a node with more than one worker, workers 1 and up keep advertising the old URL, because the released `keytool set-rpc` edits worker 0 only.

While a Node Manager site is enabled, `firewall-setup.sh --reset` (and the clean-slate reset offered by "Enable firewall with recommended defaults") keeps 80/443 open. Close them by disabling the site in `install-caddy.sh`.

### Public node tuning

reth's request limits and caches are sized for a node that only its operator queries. A public endpoint answers anyone, so the limits that bound a single request matter more, and the caches decide how often a popular query reaches the database. None of the values below has been measured on Telcoin Network. They are unmeasured starting points: change one at a time, then watch the node's memory, CPU and lag behind the network (`check-node.sh` shows the lag) before you change the next.

Request limits (defaults from `telcoin-network node --help` of `v0.16.0-adiri`, the same as in `v0.15.0-adiri`):

| Flag | Default | Unmeasured starting point | Why |
|---|---|---|---|
| `--rpc.max-request-size` | 15 (MB) | 2 | Caddy caps HTTP request bodies at 2 MB, but WebSocket messages pass through it; this puts the same cap on them |
| `--rpc.max-blocks-per-filter` | 100000 | 10000 | Bounds the block range one `eth_getLogs` call or log filter scans |
| `--rpc.max-logs-per-response` | 20000 | 10000 | Bounds what one `eth_getLogs` call returns |
| `--rpc.max-subscriptions-per-connection` | 1024 | 100 | A wallet or dapp needs a handful; this bounds what one WebSocket client makes the node track on every block |
| `--rpc.max-connections` | 500 | 500 | Each WebSocket client holds a connection through Caddy. Raise it only if clients are turned away |

State cache:

| Flag | Default | Unmeasured starting point | Why |
|---|---|---|---|
| `--rpc-cache.max-blocks` | 5000 | 5000 | Recent blocks. Keep the default until memory use is known |
| `--rpc-cache.max-receipts` | 2000 | 5000 | Receipts serve `eth_getTransactionReceipt` and log queries, which wallets and indexers send often |
| `--rpc-cache.max-headers` | 1000 | 5000 | Headers are small, so a larger cache costs little memory |
| `--rpc-cache.max-concurrent-db-requests` | 512 | 512 | Database reads in flight for cache misses. Lower it only if the data disk is saturated |
| `--rpc-cache.max-cached-tx-hashes` | 30000 | 30000 | Transaction hashes kept for lookups by hash |

If memory runs short, lower `--rpc-cache.max-blocks` and `--rpc-cache.max-receipts` first.

A node installed with `setup-node.sh --rpc-domain` starts with the request limits from the table above already set: `--rpc.max-blocks-per-filter 10000 --rpc.max-logs-per-response 10000 --rpc.max-subscriptions-per-connection 100 --rpc.max-request-size 2`, and `--http.api eth,net,web3,tn`. A node that enabled public RPC later does not get them. `edit-config.sh` has no field for these flags. To add them, edit the start script, `/usr/local/libexec/telcoin/tn-start` (`tn-start-docker` on a Docker install), as root and add them to the end of the node command line (the line that starts with `exec` and carries `--http`). For example:

```
--http --http.addr 127.0.0.1 --ws --ws.addr 127.0.0.1 --rpc.max-request-size 2 --rpc.max-blocks-per-filter 10000 --rpc.max-logs-per-response 10000
```

Check the file with `sudo bash -n /usr/local/libexec/telcoin/tn-start`, restart with `edit-config.sh` menu item 14 (Restart node), which waits for the epoch boundary on a committee node, and confirm with `check-node.sh`. The scripts rewrite the start script from `.node-meta` on updates and edits and keep the node command line, but re-running `setup-node.sh` writes it fresh, so add the flags again afterwards.

There are no per-IP limits, on purpose. Mobile carriers put many subscribers behind one address (carrier-grade NAT), so a per-IP limit would throttle a carrier's users together; and stock Caddy has no rate limiter, which would need a custom build. The 2 MB body cap is the only limit at the edge, and reth's limits above bound what one request can cost.

There are no server timeouts either. A read, write or idle timeout would cut long-lived WebSocket sessions, which hold subscriptions open for hours, and slow but legitimate `eth_getLogs` responses over a wide range. The block-range and log limits above bound those requests instead.

Keep `--http.api` and `--ws.api` to the modules a public client needs. A private node starts without either flag, which gives the default set; a node installed with a public RPC domain gets `--http.api eth,net,web3,tn`. Never include `debug`, `trace` or `admin` on a public node: `debug` and `trace` let anyone start CPU-heavy tracing, and `admin` exposes node control. `check-node.sh` warns when either flag names one of them. In `v0.16.0-adiri`, no flag and `all` both enable eth, net, web3, rpc and tn, and a list whose first entry is `all` is read as plain `all` with the rest ignored, so `all,debug` does not turn debug on; check-node does not warn about `all` for that reason. Any other list serves only the modules it names: leave out `tn` and the node stops answering the `tn_*` calls that `check-node.sh`, `update-node.sh` and the Node Manager UI make.

---

## Quick Reference — Common Commands

The systemd unit is `telcoin` for fresh installs. (Nodes installed under an older version may
use a previous per-role unit name — see [One node per VM](#one-node-per-vm); the helper scripts
detect it automatically, but with raw `systemctl` substitute that name below.)

### Service management

```bash
# Start / stop / restart
sudo systemctl start telcoin
sudo systemctl stop telcoin
sudo systemctl restart telcoin

# Enable / disable auto-start on boot
sudo systemctl enable telcoin
sudo systemctl disable telcoin

# Reset after too many failed restarts
# The alerts add-on has already pushed the failure through OnFailure=
# An update-node.sh run that stopped the node and ended early starts it again
sudo systemctl reset-failed telcoin
```

### Logs

```bash
# Tail the node's stdout/stderr log file (--log-target file, the default off mainnet;
# members of the telcoin-log group can read it without sudo)
sudo tail -f /var/log/telcoin/telcoin.log

# Or via journalctl (where the node logs with --log-target journal, the mainnet default)
sudo journalctl -u telcoin -f
```

### Health and configuration

```bash
# Health check for the local node
sudo bash ~/telcoin-node-scripts/check-node.sh

# Health check including on-chain validator state
sudo bash ~/telcoin-node-scripts/check-node.sh --address 0xYOUR_ADDRESS

# Interactive config editor (backs up the unit file before any change)
sudo bash ~/telcoin-node-scripts/edit-config.sh
```

`check-node.sh`, `update-node.sh` and `edit-config.sh` no longer take role flags. Older UI helpers may still pass `--observer` or `--validator`; the scripts accept and ignore them.

### Networks and endpoints

| Network | Chain ID | Public RPC | Explorer | Release tags |
|---|---|---|---|---|
| Adiri testnet | 2017 (`0x7e1`) | `https://rpc.adiri.tel` | `https://adiri.telscan.io`, `https://adiri.telscan.xyz` | `vX.Y.Z-adiri`; `vX.Y.Z-adiri-rcN` when named |
| Mainnet | 731 (`0x2db`) | `https://rpc.telcoin.network` | `https://telscan.io`, `https://telscan.xyz` | `vX.Y.Z` |
| Devnet | 32285 (`0x7e1d`) | `https://rpc.devnet.telcoin.network` | None | none |

The scripts use the public RPC of the node's network, and `check-node.sh` refuses its chain comparison, and counts an issue, when the network RPC serves another chain than the node's; `eth_chainId` tells the networks apart (`0x7e1` on testnet, `0x2db` on mainnet). Setup's summary prints the `.xyz` explorer address of the network. The public RPCs answer JSON-RPC over HTTPS only; for `wss://`, use a node that serves [public RPC](#public-rpc-endpoint-https--wss).

The mainnet chain configs are pinned from `chain-configs/mainnet` at `v1.0.0`, the first mainnet release, with its `bootstrap_servers.yaml` and worker-gateway image; the older `scripts-v2.2.0` pins none of them and refuses mainnet installs.

The testnet values are pinned: chain configs from `chain-configs/testnet` at `v0.16.0-adiri`, read from that tag and never from the default branch. The image packages are set, one per network, where the release pipeline publishes: testnet `ghcr.io/telcoin-association/tn-testnet`, mainnet `ghcr.io/telcoin-association/tn-mainnet`; testnet also takes the legacy `us-docker.pkg.dev/telcoin-network/tn-public/adiri` (see [Docker Install Notes](#docker-install-notes)). Devnet pulls images by digest only, from the legacy repository or `ghcr.io/telcoin-association/tn-dev` (`TN_DEVNET_IMAGE_REPOS`); its tags end in `-devnet` and have no signed release.

### RPC queries

The default RPC port is `8545` (the reth default).

```bash
# eth_chainId
curl -s -X POST -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}' \
  http://127.0.0.1:8545

# eth_blockNumber
curl -s -X POST -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
  http://127.0.0.1:8545

# tn_nodeMode -- the node's consensus role: CvvActive, CvvInactive or Observer
curl -s -X POST -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"tn_nodeMode","params":[],"id":1}' \
  http://127.0.0.1:8545

# tn_latestConsensusHeader -- the authoritative consensus state (use this
# rather than log-grepping for "got new consensus" entries)
curl -s -X POST -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"tn_latestConsensusHeader","params":[],"id":1}' \
  http://127.0.0.1:8545
```

There is no `eth_syncing` example because it always returns `false` on Telcoin Network, even while the node is catching up. Compare `eth_blockNumber` on the node with the same call against the network's public RPC instead (testnet `https://rpc.adiri.tel`, mainnet `https://rpc.telcoin.network`).

### Scripts

```bash
# Update scripts to the latest signed release
bash ~/telcoin-node-scripts/update-scripts.sh

# Check that the node can stake; print the stake and activate commands
sudo bash ~/telcoin-node-scripts/prepare-stake.sh

# Remove a node
sudo bash ~/telcoin-node-scripts/remove-node.sh

# Firewall management
sudo bash ~/telcoin-node-scripts/firewall-setup.sh

# Private alerts: a heartbeat to a monitor you own (every network)
sudo bash ~/telcoin-node-scripts/setup-alerts.sh

# Encrypted key backups: detect, enable, status, run or disable (docs/key-backup.md)
sudo bash ~/telcoin-node-scripts/setup-backup.sh status

# P2P committee allowlist (validators): on, off, auto, tick, sync or status
sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee status
```

### setup-node flags

Interactive setup prompts for everything. The public RPC flags (`--rpc-domain` through `--public-ws-url`), the node flags (`--bootstrap-peers`, `--enable-state-export`, `--state-export-keep`, `--admission`, `--trusted-nodes`), `--install-method`, `--release-tag`, `--binary-path` (for an existing install) and the passphrase, log and restart flags also work there; the public RPC flags skip the RPC prompt and `--install-method` skips the install menu. The rest are for non-interactive `--json` runs. `setup-node.sh --help` prints the public RPC and node flags. The full automation walkthrough is in [OPERATOR.md, Automation](OPERATOR.md#7-automation).

| Flag | What it does |
|---|---|
| `--rpc-domain <name>` | Public RPC on this DNS name. Derives and advertises `https://<name>/` and `wss://<name>/` at key generation, then enables Caddy after the node starts. On a mainnet validator (`--admission closed`) it names the worker gateway instead: `https://<name>/` only (host lowercased), recorded with `RPC_ADVERTISED_VIA=gateway`, and no Caddy site ([OPERATOR.md section 2.12](OPERATOR.md#212-generate-mainnet-keys-before-genesis)) |
| `--public-ip <ip>` | Inbound public IP the A record points at (NAT or multi-IP hosts). In `--json` mode it is also the P2P public IP. A value that is not an IPv4 or IPv6 address is ignored with a warning and not recorded |
| `--rpc-public` | Asks for public RPC. Needs `--rpc-domain`; without one, setup warns and RPC stays private |
| `--no-public-rpc` | Private RPC (`127.0.0.1` only) without the prompt. Can't be combined with `--rpc-domain` or `--rpc-public` |
| `--rpc-http <url>` | Overrides the HTTP RPC URL written to `node-info.yaml`. An `http://` or `https://` URL; on a mainnet validator (`--admission closed`) the worker gateway's URL, `https://` only |
| `--rpc-ws <url>` | Overrides the WebSocket RPC URL written to `node-info.yaml`. A `ws://` or `wss://` URL. Needs `--rpc-http` or `--rpc-domain` |
| `--public-rpc-url <url>` | Overrides `PUBLIC_RPC_URL` in `.node-meta` (UI and tooling only, never sent to the network). An `http://` or `https://` URL |
| `--public-ws-url <url>` | Overrides `PUBLIC_WS_URL` in `.node-meta`. A `ws://` or `wss://` URL |
| `--bootstrap-peers <file>` | Peers the node dials at start, replacing the genesis bootstrap servers. `v0.15.0-adiri` or later. See [Bootstrap peers](#bootstrap-peers) |
| `--enable-state-export` | Export each epoch's final execution state under `<datadir>/consensus-db/state_exports/epoch-N/`. `v0.13.0-adiri` or later. Each export is a full copy of the state, and without `--state-export-keep` none is ever deleted, so setup warns about the disk |
| `--state-export-keep <n>` | Keep only the newest n exports, 1 to 999999; 2 or more keeps the previous export while the next one is written. Turns `--enable-state-export` on as well, and says so. `v0.15.0-adiri` or later |
| `--admission open\|grace\|closed` | The node's connection admission mode, written into the data directory's `network-config` with `trusted_nodes` merged from `--trusted-nodes` and, in mode closed, the published trusted nodes and bootstrap servers, and `committee_peers` from the bootstrap peers map when that map lists every genesis validator. Node release 0.17.0 or later (`MIN_ADMISSION_VERSION`); setup stops on an older one. Without it, and with no earlier choice recorded, setup leaves the admission settings alone. See [Node admission settings](#node-admission-settings) |
| `--trusted-nodes <file>\|default\|none` | Your trusted hubs map, with `--admission` or over a recorded mode, kept as `/etc/telcoin/trusted-nodes.local.yaml` and merged, with the published trusted nodes and bootstrap servers in mode closed, into `/etc/telcoin/trusted-nodes.yaml` (world-readable), which is written into `network-config` under `trusted_nodes`. At most 64 KiB, `chmod 644`; shape-checked in the preflight, IP addresses only. `default` drops your entries and keeps the published ones, and needs a mode too; `none` trusts no node at all, the published ones included, and needs no mode (see [Node admission settings](#node-admission-settings)) |
| `-h`, `--help` | Print the usage and exit. With `--json` the usage goes to stderr and stdout gets one `done` event |
| `--json --phase=keygen\|finalize` | Non-interactive setup in two phases: `keygen` generates the keys (back them up before the next phase), `finalize` writes the config and starts the node. Pass the same flags to both; finalize refuses flags that differ from what keygen recorded, except a Docker image (below). When finalize's flags leave them out, it reads back what keygen recorded in `.node-meta`: the install method, the Docker image or binary, the bootstrap peers and state export. On a Docker install finalize holds the recorded image to the same pull rule and build-feature check as keygen's preflight before it writes the config or the unit or starts the container, and does not pull it: a refusal ends `Refusing the image <image>: ... No container was started; to replace it, run finalize again with ...` and names the way out for the network: `--release-tag <tag>` on mainnet, `--docker-image <repository>@sha256:<digest>` or `--release-tag <tag>` on testnet, `--docker-image` on devnet. Finalize's `--release-tag`, or a `--docker-image` that names another image than the recorded one, replaces it (not both flags together): the new image goes through keygen's steps (the pull rule, a release tag resolved by its signed release and, on mainnet, the digest rule; the release a digest belongs to and the release floor; the pull by digest and its digest check; the build-feature check), and only then is `.node-meta` written, in order: the old `RELEASE_TAG` removed, `DOCKER_IMAGE` and `DOCKER_IMAGE_DIGEST` written, the new `RELEASE_TAG` last when a release names the image. Every other input check runs first, so a refused input pulls nothing, and a refusal anywhere leaves `.node-meta` unchanged. On mainnet the override takes `--release-tag` only. The install method, the data directory and the binary path cannot be replaced at finalize. The passphrase comes from `--passphrase-stdin` or `TN_BLS_PASSPHRASE`. Both phases refuse to run once a node unit exists |
| `--network <name>` | `testnet` (or `adiri`), `mainnet` or `devnet`. Mainnet takes the chain configs this script release pins at `v1.0.0`; the older `scripts-v2.2.0` refuses it (see [Networks and endpoints](#networks-and-endpoints)) |
| `--install-method source\|release\|docker\|existing` | How to get the binary (see [Binary Installation Options](#binary-installation-options)). Keygen needs it; finalize can read it back |
| `--release-tag <tag>` | The release to build, download or run: `vX.Y.Z-adiri` on testnet (or a release candidate, `vX.Y.Z-adiri-rcN`), `vX.Y.Z` on mainnet. A branch, a commit id or `latest` is refused, and on testnet so is a tag older than `v0.13.0-adiri`. A source or release keygen needs one; with `--install-method docker` it picks that release's image by digest. `--build-ref` is the older name of the same flag; given together, the two must agree |
| `--allow-dirty` | Testnet source builds, interactive only: discard local changes and untracked files in `/opt/telcoin-source` instead of stopping |
| `--docker-image <ref>` | The image for a Docker install by digest, `<repository>@sha256:<digest>`, in the network's repository. A tag is refused; pass `--release-tag` to name a release. Without either, setup takes the newest final release image by digest (see [Docker Install Notes](#docker-install-notes)) |
| `--binary-path <path>` | Absolute path to the node binary of an `existing` install, of letters, digits and `. _ / -`; with `--json` it implies `--install-method existing`. Without it, setup searches `PATH`, `/usr/local/bin`, `/opt` and `/home`, and a `--json` run stops when nothing is found |
| `--address <0x...>` | Execution address that stakes and receives rewards: `0x` and 40 hex digits. Required for a `--json` keygen |
| `--data-dir <path>` | Data directory (default `/var/lib/telcoin`): an absolute path of letters, digits and `. _ / -`, with no `..`. A directory under `/home` is refused |
| `--genesis-dir <dir>` | A directory that holds `genesis.yaml`, `committee.yaml` and `parameters.yaml`. Setup copies the chain configs from it after checking them against the network's pins (devnet has none), with no git and no clone prompt. Setup's own hint names it when it cannot find the files |
| `--service-user <name>`, `--service-group <name>` | The account the node runs as (default `telcoin`). An existing account is accepted only with a `nologin` or `false` shell and no admin group; the UID is not forced |
| `--passphrase-stdin` | Read the BLS key passphrase from standard input: one line, read once, without echo, a trailing CR dropped. Giving `TN_BLS_PASSPHRASE` as well is an error. See [Passphrase delivery](#passphrase-delivery) |
| `--passphrase-method credential\|stdin` | Force how the passphrase is kept (default: `credential` wherever `systemd-creds` works). Mainnet takes `credential` only; `tpm` is no longer offered |
| `--allow-no-tpm` | On mainnet, accept a credential encrypted with the host key alone when the host has no usable TPM2 |
| `--bind-pcrs <list>` | Also bind the credential to these TPM PCRs (indexes joined by `+`, such as `7`). A firmware or Secure Boot change to them stops the node from starting until `edit-config.sh --reseal` runs |
| `--log-target journal\|file` | Where the node logs: the systemd journal (the default on mainnet, capped at 4G by a journald drop-in) or `/var/log/telcoin/telcoin.log` and `telcoin-error.log` (the default elsewhere, rotated by logrotate) |
| `--allow-quorum-risk` | When setup runs over a running node and restarts it, restart even when the committee check says the members already down plus this one would halt consensus. For a coordinated restart only (see [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary)) |
| `--audit` | Print a summary of the host's hardening (systemd floor, passphrase storage, TPM2, disk encryption, core dumps, ptrace scope, host baseline) and exit without changing anything |
| `--host-baseline` | Once the node is installed, add auditd watches and an AIDE baseline of the node's files (see [Host baseline](#host-baseline-auditd-and-aide)). Off unless given; never asked. On a host whose node is installed, the flag alone makes the baseline, or makes it again, and changes nothing else. `--json --phase=finalize --host-baseline` adds `"host_baseline":true\|false` to the `done` event; keygen ignores it |

Setup stops on a malformed URL flag and warns when a URL points at a private address or name (loopback, RFC 1918, `.local`, `.internal`) that wallets on the internet cannot reach; a `.local` or `.internal` `--rpc-domain` gets the same warning.

In `--json` mode every input is checked before setup requires root. A flag with no value, an unknown phase, network or install method, a malformed URL, image, address, directory, multiaddr, passphrase method or service user or group, a keygen without `--address`, one of the four multiaddr flags (`--external-primary`, `--external-worker`, `--listener-primary`, `--listener-worker`) or a passphrase, or a release below the testnet floor stops the run with an `error` event and one `done` whose `msg` names the flag and the reason. Finalize applies the same checks to the install method, image and binary path it reads back from `.node-meta`. Every `--json` run prints only JSON on stdout and ends with exactly one `done`; failures later in setup carry their reason in the `error` and `done` events too, and unknown arguments are reported on stderr. Finalize's `done` adds `operator_guide` (the URL of `OPERATOR.md`) and `public_rpc`, an object with `enabled`, `domain`, `http` and `ws` (the URLs as `.node-meta` records them, without a trailing slash). A finalize whose keygen ran under setup-node 1.2.1 has no recorded binary for an `existing` install and needs `--binary-path`. setup-node needs the `lib/common.sh` shipped with it; with an older library it stops and says to run `update-scripts.sh`. A SIGTERM, SIGINT or SIGHUP ends setup with status 143, 130 or 129, and the `--json` `done` event names the signal; a signal during apt or cargo takes effect when that command returns.


### Host baseline (auditd and AIDE)

`sudo bash ~/telcoin-node-scripts/setup-node.sh --host-baseline` runs after the node is installed, public RPC and the testnet add-ons. It installs `auditd` and `aide` with `apt-get install -y -q --no-install-recommends` (without that flag Ubuntu 24.04 also pulls aide-common's daily whole-system check, bsd-mailx and postfix), then:

| File | Owner, mode | What |
|---|---|---|
| `/etc/audit/rules.d/telcoin-node.rules` | root 0640 | `-w <DATA_DIR>/node-keys -p rwxa -k telcoin-keys`, `-w /etc/telcoin -p wa -k telcoin-config`, `-w /etc/systemd/system/<service>.service -p wa -k telcoin-unit`, loaded with `augenrules --load` (a load that fails, as in a container, is a warning: auditd loads the file at boot) |
| `/etc/aide/telcoin-node.conf` | root 0600 | Its own `database_in`/`database_out`, attributes `p+u+g+ftype+n+s+l+sha256+sha512`, anchored rules for `/opt/telcoin`, `/usr/local/libexec/telcoin`, `/etc/telcoin`, the unit and the node binary when `BINARY_PATH` is outside `/opt/telcoin`. Left out: `bls-passphrase`, `bls-passphrase.cred` (and `.new`), `alloy/ingest-token`, the root writers' `.tn.*` temp files. It is not in `/etc/aide/aide.conf.d`, so a system-wide AIDE setup never reads it |
| `/var/lib/aide/telcoin-node.db` | root 0600 | The baseline, written by `aide --init` |

`.node-meta` gets `HOST_BASELINE=true`. Search the audit log with `sudo ausearch -k telcoin-keys`; compare the files with `sudo aide --config=/etc/aide/telcoin-node.conf --check` (exit 0 clean, 1 to 7 differences). Nothing runs that check on a schedule.

It refuses, with a warning and no marker, on a host without apt-get, without a node unit, whose unit still holds `TN_BLS_PASSPHRASE` (`sudo ./edit-config.sh --migrate-credential` first), with `DATA_DIR` set twice or a path outside `[A-Za-z0-9._/-]`, without `<DATA_DIR>/node-keys`, or when `/var/lib/aide` is not owned and writable by root alone (aide-common makes it `_aide:root`; `sudo chown root:root /var/lib/aide` or purge aide-common). A failed run leaves nothing behind: the audit rules are written and loaded only after the AIDE prerequisites pass and are removed again on a later failure. In a full setup a failure is a warning (`The host baseline was not made (see above); the node runs without it. Try again with: sudo ./setup-node.sh --host-baseline`) and setup goes on.

The scripts' own changes are folded in: the baseline is made again (`aide --update`, the new database moved into place) by `update-node.sh` after each verified apply, by `edit-config.sh` after a restart that came back healthy and after a passphrase action that went through, by `install-caddy.sh` after public RPC is turned on or off, by `firewall-setup.sh` after the recommended defaults are applied, after "Manage node ports" opens the P2P ports and after a health-port source is added or removed, by `setup-vpn.sh` after an enable, a key sync that grants or revokes maintainer root, and a disable, and by `setup-observability.sh` after each change that went through. A refresh failure is a warning (a JSON event in `--json` runs) and never fails the run; a refused or failed run does not refresh.

`setup-node.sh --audit` and `check-node.sh --audit` report it: `info  host baseline: off (sudo ./setup-node.sh --host-baseline adds auditd watches and an AIDE baseline)` without it, else `ok    host baseline: HOST_BASELINE=true in .node-meta`, the rules file, whether `auditctl -l` lists `telcoin-keys`, and `ok    AIDE baseline: /var/lib/aide/telcoin-node.db, made N day(s) ago (...)`. A missing piece is a `warn` line ending `make it again: sudo ./setup-node.sh --host-baseline`, and any warning makes `--audit` exit 1; without sudo the root-only checks say `not checked`. `remove-node.sh` removes the rules, the AIDE config, both databases and the marker with the last node unit (while another remains, it keeps them); the packages stay (`sudo apt-get purge auditd aide`).

---

## Testnet Add-ons

Four optional, **testnet-only**, reversible capabilities that let the Telcoin
Association help run the testnet. All are **off by default** and additive — a node that
opts out is unaffected. On mainnet every add-on is refused, and `setup-node.sh` refuses a
mainnet install on a host where one is still present. Full details and trust model: **[docs/testnet-addons.md](docs/testnet-addons.md)**.

- **Health monitoring** — exposes a health endpoint (port `43174`) probed by the
  Association's uptime monitor (plus any IPs you choose to add), so they can alert you
  when your node drops.
- **Centralized logging** — ships your node's logs to the Association's Loki (a Grafana
  Alloy sidecar) to help debug issues. Needs the ingest token from the Association (one
  token the hub accepts from every operator today, not one per operator).
- **Metrics shipping** sends your node's Prometheus metrics to the Association's
  dashboards through the same Alloy agent and ingest token; the node serves a loopback
  `--metrics` endpoint.
- **VPN admin SSH** — lets the Association SSH into your node over a private WireGuard
  overlay (a sudo `tnadmin` user reachable only over the VPN) to help recover it.

[Private alerts](#private-alerts-every-network) are not one of them: they work on every
network, mainnet included, and report to a monitor you own, not to the Association.

You're offered each one during `setup-node.sh` (right after
network selection), or enable them later:

```bash
# Logging + health monitoring
sudo bash ~/telcoin-node-scripts/setup-observability.sh

# The same from a script: the ingest token on standard input, never on the command line
printf '%s\n' "$TOKEN" | sudo bash ~/telcoin-node-scripts/setup-observability.sh --json --enable-logs --token-stdin

# Replace the ingest token (restarts Alloy, not the node)
printf '%s\n' "$NEW_TOKEN" | sudo bash ~/telcoin-node-scripts/setup-observability.sh --rotate-token --token-stdin

# VPN admin SSH (or --disable to remove)
sudo bash ~/telcoin-node-scripts/setup-vpn.sh
```

The ingest token lives in `/etc/telcoin/alloy/ingest-token` (root:telcoin-alloy 0640, one
line), never in `telcoin-alloy.env`, a unit, argv, Alloy's environment or `docker inspect`.
Alloy reads it with `bearer_token_file` (the native unit hands it over with
`LoadCredential=ingest-token:/etc/telcoin/alloy/ingest-token`; the Docker sidecar gets a
read-only bind mount at `/run/credentials/telcoin-alloy/ingest-token` and `--group-add` of
the `telcoin-alloy` group), and both push endpoints pin TLS 1.3 with the push URL's host as
server name. Both Alloy units set `LimitCORE=0` (the container also `--ulimit core=0`).
`--rotate-token` (or menu item 8, `Rotate the ingest token (Alloy restarts, the node does
not)`; Exit is now 9) takes the new token from `--token-stdin`, `--token`, `TN_OBS_TOKEN`
or a hidden prompt on a terminal, never the stored one; it rewrites the token file,
`config.alloy`, the env file and the unit, restarts Alloy only, and puts everything back if
Alloy does not stay running (exit 1; `--json` done `ok:false`). It runs on its own: not with
an enable or disable flag, and not while both pipelines are off. A host set up by 2.0.x
keeps the token in `telcoin-alloy.env` until the next enable, partial disable or rotation,
which moves it (`/etc/telcoin/alloy/telcoin-alloy.env no longer holds the ingest token: it
is in /etc/telcoin/alloy/ingest-token ...`); the status screen and `check-node.sh` warn
until then, so run `--rotate-token` with the same token after updating. A full disable
shreds the token file; `remove-node.sh` shreds it and the env file. A push URL given with
`--push-url` / `--metrics-push-url` is an override that rotations keep (disabling a pipeline
forgets its own); `--push-url default` drops it, and without one the URL follows the release
default. See
[docs/testnet-addons.md](docs/testnet-addons.md#the-ingest-token-file).

Enabling the VPN requires explicit consent (you type `I CONSENT`); it never touches your
own SSH config, runs its host firewall dormant, and is undone by `setup-vpn.sh --disable`.

Health monitoring, logging and metrics need node flags (`--healthcheck`, the JSON log
flags, `--metrics`). `setup-observability.sh` adds the ones missing from the live node
command and restarts the node to pick them up, waiting for the epoch boundary on a
committee node (see [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary));
Alloy restarts never wait. A commented-out flag does not count as present. Enabling logs
and metrics together (`--enable-logs --enable-metrics`) costs one node restart, not two.

Before it touches Alloy, an enable checks its inputs (the token, the push URLs and
`METRICS_PORT`, which must be a port number from 1 to 65535) and rehearses the launch-file
edit on a copy. When a flag cannot go on the node command (no live node command, a launch
line that ends in a comment, a `--log.file.format` other than json, a file that cannot be
written), the script says why, names the flags to add by hand and changes nothing: Alloy is
left alone, the add-on is not recorded in `.node-meta`, the node is not restarted, and a
`--json` run ends with `ok: false`. Run the enable again once the launch file is fixed. A
value flag such as `--token` given without a value is an error too, and `--token VALUE` warns, because the token is then visible in the process list; use `--token-stdin`. The script holds the update lock for the whole menu session, and a node restart goes through the quorum check (`TN_ALLOW_QUORUM_RISK=1` overrides) before the epoch wait. With logs on, a binary install writes its JSON logs to `/var/log/telcoin/node/` (`NODE_LOG_DIR`), and the Alloy agent runs as its own `telcoin-alloy` account, which can read the logs through `telcoin-log` but not the data directory or the passphrase. When the node restart is
left for later, the script suggests `edit-config.sh` menu item 14 (Restart node), which waits
for the epoch boundary; a plain `systemctl restart` does not.

---

## WireGuard admin SSH (testnet)

`setup-vpn.sh` opts your node into the Telcoin Association's private WireGuard overlay and
grants the core team SSH over that overlay only (a sudo `tnadmin` user), so they can help
recover a stuck node. It is opt-in, testnet-only, additive, and reversible — your own SSH
config is untouched and `setup-vpn.sh --disable` removes everything.

```bash
sudo bash setup-vpn.sh                  # enrol (interactive, consent-gated)
sudo bash setup-vpn.sh --status         # diagnose tunnel + keys + firewall (read-only)
sudo bash setup-vpn.sh --sync-keys      # re-apply the maintainer SSH keys after a git pull
sudo bash setup-vpn.sh --apply-firewall # (re)add the overlay->SSH ufw rule if you run ufw
sudo bash setup-vpn.sh --disable        # tear everything down
```

- **[WGVPN.md](WGVPN.md)** — full operator + maintainer guide (enrol, verify, re-key, rename,
  the firewall model).

Run `--status` first whenever a maintainer can't reach the node — it pinpoints which of the
five things (tunnel, reboot persistence, keys, sshd drop-in, firewall) needs attention and
prints the exact fix command.

---

## Changelog

> **Versioning note (from v1.1.48 onwards):** each script bumps `SCRIPT_VERSION`
> independently, so entries are titled `<script> vX.Y.Z`. Earlier entries used
> a flat "all scripts bumped to vX.Y.Z" convention.

<!-- release: remove this block when the release that CHANGELOG/scripts-v2.4.0.md describes is cut -->
> **Not released yet:** the entries from here down to `check-node.sh v2.3.1 and lib/common.sh v2.2.13` are on
> `main` only, and come with the next script release
> ([CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md)).
> `scripts-v2.3.0` ends at `lib/common.sh v2.2.12` below.

### lib/common.sh v2.2.16, setup-node.sh v2.1.10, edit-config.sh v2.2.6 -- missing libtss2 libraries are installed, and named when they cannot be (#102)
When `systemd-creds has-tpm2` reports a TPM2 whose only gap is the three libtss2 libraries (`libtss2-esys-3.0.2-0t64`, `libtss2-rc0t64`, `libtss2-mu-4.0.1-0t64`), `tn_credential_key` installs them with `apt-get` (no recommended packages, waiting for the apt and dpkg locks, one retry after `apt-get update`) and asks again, so a mainnet keygen, `edit-config.sh --reseal`, the passphrase change and the credential migrations get `host+tpm2` with no flag.
When it cannot install them (not root, no `apt-get`, a failed install, `TN_TPM_LIBS_INSTALL=0`), the refusal names the three packages and the `apt-get` command, and says `--allow-no-tpm` is only for a host with no TPM2. `--allow-no-tpm` stays as the last resort. The host audit reports the missing libraries as a warning.

### telcoin-ui v2.1.6 -- a mainnet node asks https://rpc.telcoin.network
`NETWORK_PUBLIC_RPC` lists `https://rpc.telcoin.network` for mainnet (chain 731); the list was empty.
On a mainnet node the Node Manager UI reads the node's `getValidator` record from that endpoint once its `eth_chainId` answers chain 731, the same check as on every network.
The "Network Block" and "Consensus Lag" cards show that endpoint's block and the node's lag against it.
Before, a mainnet node's role came from the node itself or the saved answer, and both cards showed a dash.
See [Validator view](#validator-view).

### lib/backup.sh v1.1.1 and remove-node v2.3.1 -- enable refuses a local destination in a directory of the node scripts, and disable and remove-node never delete archives
Fix for a local destination inside the backup's own state dir (`/var/lib/telcoin-key-backup`): `enable` accepted it, and `disable` and `remove-node.sh` then removed that directory with the archives in it.
- `enable` refuses a local destination in a directory that belongs to the node scripts, which `remove-node.sh` or `disable` removes or removes files from (the backup's own two directories, the data dir, `/etc/telcoin`, `/opt/telcoin`, `/var/backups/telcoin` and the rest of the list in [docs/key-backup.md section 4](docs/key-backup.md#4-choose-and-set-up-the-storage)). It checks the path as written and as the file system resolves it, so a symlink cannot lead around a check (a symlink to `/` included), and refuses a path it cannot resolve, or any path while a directory of that list cannot be resolved, naming that directory.
- `disable` never deletes archives. In `/var/lib/telcoin-key-backup` and `/usr/local/lib/telcoin/backup` it removes only the files the backup put there, follows no symlink, and removes each directory only when nothing else is left in it. A directory that still holds something stays, with a warning: `<dir> stays: it holds the backup destination <destination>, ...` when `backup.env` records a local destination inside it and the destination is there (a host set up before `enable` refused that), otherwise `<dir> stays: it holds files setup-backup.sh did not install there (...)`. Its last line names what went and which directory stays, and a second `disable` is safe.
- `remove-node.sh` does the same: a directory of the backup that holds anything besides its own files, archives included, stays, as with `disable`, and with `--json` the warning is a `warn` event.
See [docs/key-backup.md](docs/key-backup.md) and [OPERATOR.md section 4.7](OPERATOR.md#47-remove-a-node).

### check-node v2.4.1 -- the admission warning names trusted_nodes=default or menu 13, never a hubs file
The warning to a staked mainnet validator whose admission mode is not closed names `edit-config.sh --set admission=closed`, which alone trusts the published trusted nodes and bootstrap servers, with the operator's own map when one is recorded. v2.4.0 also named `--set trusted_nodes=<hubs file>` when no trusted nodes map was recorded, which such a node does not need.
When trusted nodes are set to none (`TRUSTED_NODES_LOCAL_FILE=none`), the command goes on with `, then sudo bash edit-config.sh --set trusted_nodes=default`. When `/etc/telcoin/chain-configs/mainnet` lacks the pinned `trusted_nodes.yaml` or `bootstrap_servers.yaml` or holds another file, as on a host set up by `scripts-v2.3.0`, `edit-config.sh` refuses the admission edit until menu 13 installs them, so the advice starts with `sudo bash edit-config.sh and choose 13) Refresh chain configs, then`.
See [OPERATOR.md section 2.9](OPERATOR.md#29-node-admission).

### firewall-setup v2.4.1 -- the trusted nodes repairs offer trusted_nodes=default, and a map that is not a regular file is removed first
Fix for the repair named when `/etc/telcoin/trusted-nodes.yaml` is a symbolic link, a directory or a FIFO, which the P2P committee allowlist floor refuses: it named `edit-config.sh --set trusted_nodes=FILE` (or `none`), which `edit-config.sh` refuses for a map that is not a regular file. The error now says to remove it (`sudo rm -r -- /etc/telcoin/trusted-nodes.yaml`) and then run `--set trusted_nodes=default` (the published nodes alone), `trusted_nodes=FILE` (a map of your own) or `trusted_nodes=none`.
The warning for a floor with no address also names `--set trusted_nodes=default` for a closed mainnet node, which installs the published trusted nodes and bootstrap servers.
See [OPERATOR.md section 2.10](OPERATOR.md#210-p2p-committee-allowlist-validators).

### lib/tn-key-backup.sh v1.2.0, lib/backup.sh v1.1.0 and setup-backup.sh v1.0.2 -- enable uploads every time, local paths, a refresh upload, and destinations without secrets
- `enable` downloads age and rclone into `/usr/local/lib/telcoin/backup`, never `/tmp`, checks every recipient with the pinned age before it writes the settings (a key with a typo is refused by its line number, exit 1), and its first run always uploads a new archive, also when nothing changed.
- A run uploads again when the last upload is 30 days old (half the Object Lock days when that is shorter) and when `/etc/telcoin/backup/rclone.conf` or the Object Lock settings change, also with unchanged keys. Give Object Lock 3 days or more, so the next archive is locked before the last one's lock ends. The scheduled run uses only the age and rclone that `enable` installed.
- A local path or mounted share as the destination (`/mnt/backups/<node>` or `:local:/mnt/backups/<node>`) works: `enable` makes the directory (root, 0700) and the backup service may write there. `enable` refuses a path under `/tmp`, `/var/tmp`, `/home`, `/root` or `/run/user`, and a remote in `rclone.conf` of `type = local` or an alias of a local path.
- `enable` and the run refuse every rclone option in the destination that rclone 1.76.0 marks as a password or as sensitive (such as `pass`, `bearer_token`, `client_id`, `tenant_id`; `account`, `sse_kms_key_id`, `host`, `user` and `url` stay allowed), and Object Lock settings unless the destination is an `:s3` path or a remote of `type = s3`.
- `status` names the version of the runner that made the last run, and says to run `enable` again with the same options when this checkout holds another.
- A host that turned backups on from `main` before this release runs `enable` again with the same options. See [docs/key-backup.md](docs/key-backup.md).

### remove-node v2.3.0 -- the encrypted key backup goes with the keys it backs up
When it removes the keys the encrypted key backup reads (`DELETE` typed in the menu, `--json --scope keys`, the leftover removal), or the worker gateway a gateway-role backup reads, `remove-node.sh` turns the backup off before they go, the way `setup-backup.sh disable` does, also while another node unit remains; uploaded archives are not touched. While the keys stay, the backup stays on and the run says so: `Encrypted key backup kept: the node keys stay and it goes on backing them up; turn it off with: sudo bash setup-backup.sh disable --yes`.
A backup of another data dir stays and the run says so. When the key deletion takes `/etc/telcoin` and with it the settings of a backup that stays, the run says so and prints `sudo bash setup-backup.sh enable ... --yes`. Without `setup-backup.sh` and its library beside it, or when the removal of the backup ends early, the run prints `sudo bash setup-backup.sh disable --yes`. The `DELETE` warning names `/etc/telcoin/backup/rclone.conf` when it is there.
See [OPERATOR.md section 4.7](OPERATOR.md#47-remove-a-node).

### update-scripts v2.2.4 -- says to run setup-backup.sh enable again when the key backup runner changes
When an update changes `lib/tn-key-backup.sh` or `lib/backup.sh` on a host with `telcoin-key-backup.service`, it prints `The key backup runner or its library changed, and this host still runs the old runner and tools. Run enable again with the same options (they are in /etc/telcoin/backup/backup.env):` and the `setup-backup.sh enable ... --yes` command; it never runs it.
See [OPERATOR.md section 4.1](OPERATOR.md#41-keep-the-scripts-current).

### opentofu/ -- a validator and its worker gateway on AWS, Google Cloud or Azure (new)
`opentofu/` holds root modules for AWS, Google Cloud and Azure that build a validator host and a worker-gateway host in one private network ([opentofu/README.md](opentofu/README.md), [OPERATOR.md section 2.13](OPERATOR.md#213-deploy-with-opentofu)).
The tool is OpenTofu (`tofu`), and a Terragrunt layer in `opentofu/terragrunt/` generates the client-side state encryption.
Without a `state.hcl`, the Terragrunt layer keeps a validator's state as `terraform.tfstate` in the validator's own directory, not inside `.terragrunt-cache`, where `--source-update`, a cleared cache or a moved checkout would lose it, and it copies no state file, variable file or `backend.tf` from `opentofu/` into the cache. A validator directory applied with the earlier `root.hcl` on `main` carries its state over with `terragrunt init -migrate-state` ([opentofu/terragrunt/README.md](opentofu/terragrunt/README.md)).
Terraform >= 1.9 still runs the roots, but you lose three things:

- (a) Client-side state encryption, which only the Terragrunt layer generates, and only for OpenTofu.
- (b) The committed lock files, which pin OpenTofu registry hashes: Terraform has to regenerate them with `terraform init -upgrade` and loses that pinning.
- (c) Support: CI and the tests run with OpenTofu only.

New in this release: opt-in backup of the node keys (`node_keys_backup`) and daily and monthly snapshots of the data disk (`data_disk_snapshots`) on all three clouds, `p2p_forwarding` on Google Cloud, and Ubuntu 26.04 as the default image.
The validator's first boot only mounts the data disk and installs the scripts; the operator runs key generation by hand from the printed `next_steps`, so the BLS passphrase never enters OpenTofu.
First boot keeps a data disk that holds ext4 and refuses one with another filesystem.
A disk on which `blkid -p` finds nothing is formatted only once first boot has shown it readable and empty (`wipefs -n` finds nothing, and its first and last MiB, and on a larger disk its MiB at 128 MiB, read back as zeros); otherwise first boot stops at its `data-disk` step with the disk untouched.
On AWS and Google Cloud the printed steps start with `sudo -iu ubuntu`, which makes the operator `ubuntu`, the user who owns the scripts, in a bash shell, first in every new session; the key-generation step ends a shell that is not bash before it asks for the passphrase at the prompt `Key passphrase (not shown):`.
[Back up the keys](opentofu/README.md#back-up-the-keys) has a copy recipe for each cloud, because the `scp` of [OPERATOR.md section 2.5](OPERATOR.md#25-back-up-the-keys-now) does not reach these hosts by default.
A second apply, once `rpc_domain` is set, creates the gateway host, which sets the gateway up unattended.
Both hosts need `scripts-v2.3.0` or newer from the installer, and their first boot stops at its `scripts-release` step on an older release.
`opentofu/` is not shipped to hosts: `update-scripts.sh` does not track it, and it has no `.sha256` sidecars.

### check-node v2.4.0 -- a gateway host's public edge, a mainnet validator behind a worker gateway, and a staked mainnet validator's admission
On a host where Caddy fronts a worker gateway, a new section `Checking the worker gateway's public edge (Caddy)...` checks `/ready` (an issue on a host with no node), the name's DNS, `GET https://<name>/health` through Caddy over a verified certificate (a warning when it expires within 14 days) and `ufw` allowing 80/tcp and 443/tcp from anywhere, and says that the cloud's own firewall rules cannot be seen from the host.
Fix for a mainnet validator behind a worker gateway: with `GATEWAY_UPSTREAM` in `.node-meta`, the node's `--healthcheck` is the gateway's readiness port and passes, instead of failing as the testnet health monitor.
There, an advertisement other than the gateway's `https` URL with no WebSocket URL is now an issue.
On mainnet, a staked validator whose admission mode is not closed gets a warning that names `edit-config.sh --set admission=closed`; it never counts as an issue.
See [OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway) and [section 2.9](OPERATOR.md#29-node-admission).

### lib/gateway.sh v2.5.0 -- a mainnet worker gateway's query URL must answer chain 731
On mainnet, `setup-gateway.sh --enable` and `--refresh` ask the `--redirect-queries` URL for `eth_chainId` before anything on the host changes, and wait up to 5 seconds for each answer; `--status` and `--remove` never ask, and with `--no-redirect-queries` there is no URL to ask.
Chain 731 passes; another chain, an error or no answer refuses the run: `--redirect-queries must answer eth_chainId with chain 731; give a reachable read RPC for mainnet. Nothing was changed.`
See [OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway).

### firewall-setup v2.4.0 -- --p2p-committee auto holds the tool to its pin, a timer run names the checkout, and an off with the mode off makes the host baseline again
Fix for `--p2p-committee auto` ending with exit 0 while the installed `tn-p2p-allow-sync` is not the pinned version (the download of the pin failed and an older tool stayed, for example): at its end `auto` now checks the tool against the pin, one error names both versions and the rerun, and an exit 0 becomes 1; an exit 2 or 3 stays. Until the tool is the pinned version, the timer's runs do not turn committee mode on or resync it.
Fix for the commands a timer run prints, which named the engine copy: they name the scripts checkout. `auto` records the checkout it runs from in `/var/lib/telcoin-p2p-committee/checkout` (root 0644, one line), and the engine copy reads it for display only: a regular file of one line, in a directory that passes the test `auto` makes before it writes there (every directory up to `/` real and root-owned, with no world write bit, and a group write bit only for a system group); it is never sourced. Without a usable record the commands name `~/telcoin-node-scripts`. A checkout path with a character other than ASCII letters, digits and `. _ / @ + -`, or longer than 1024 characters, is not recorded, and `auto` says so.
Fix for `--p2p-committee off` with committee mode off already: it removed the runner and the engine copy without making the host baseline again, so the next AIDE check reported that change. It now makes the baseline again when the runner or the engine copy went.
See [P2P committee allowlist](#p2p-committee-allowlist) and [OPERATOR.md section 2.10](OPERATOR.md#210-p2p-committee-allowlist-validators).

### lib/tn-key-backup.sh v1.1.0, lib/backup.sh v1.0.1 and setup-backup.sh v1.0.1 -- post-quantum backup recipients

- The backups take post-quantum age recipients (`age1pq1...`, hybrid ML-KEM-768 + X25519, what `age-keygen` makes in age 1.4) as well as X25519 ones (`age1...`). A future quantum computer could open an archive encrypted to X25519 keys by anyone who kept a copy of it and knows a public key; post-quantum keys are built to resist that. One recipients file holds one kind: age refuses to mix them, and so does the backup, before it encrypts anything.
- The header check before an upload counts one stanza per recipient of the file's kind (`mlkem768x25519` or `X25519`) and reads up to 64 KiB, enough for 32 post-quantum recipients.
- The recipients file that `enable` writes no longer says X25519 in its comment line. [docs/key-backup.md](docs/key-backup.md) now makes post-quantum keys.
### setup-node v2.1.9 — closed installs trust the published nodes and bootstrap servers, and genesis validators dial the committee peers
On a closed install whose network pins `trusted_nodes.yaml` or `bootstrap_servers.yaml`, setup writes as `trusted_nodes` the operator's entries, then the entries of the pinned `trusted_nodes.yaml` they do not name, then those of the pinned `bootstrap_servers.yaml`, each file checked against its pin first ([#105](https://github.com/Telcoin-Association/tn-node-deployment/issues/105), [#106](https://github.com/Telcoin-Association/tn-node-deployment/issues/106)).
The merge leaves out this node's own key, keeps the operator's entry for a key named twice, leaves out with a warning a published entry that lacks one of the node's worker ids, and stops setup when the maps give one key two network keys, one network key two keys, or another key one of this node's network keys, which the node refuses at start: the merged map and `network-config` are not written, and the node is not started or restarted.
The merged map is checked as the operator's is, by its size, its shape and the release that runs the node, and installed as `/etc/telcoin/trusted-nodes.yaml` (`TRUSTED_NODES_FILE`).
The operator's map given with `--trusted-nodes FILE` is kept apart as `/etc/telcoin/trusted-nodes.local.yaml` (`TRUSTED_NODES_LOCAL_FILE`), so every later run merges again from it and the current pins; on a host set up by an older release, the map `TRUSTED_NODES_FILE` named is taken as that copy once.
`--trusted-nodes default` keeps the published nodes alone, and `--trusted-nodes none` trusts no node at all, the published ones included.
A genesis validator of a closed install takes the pinned `committee_peers.yaml` as its bootstrap peers map when no `--bootstrap-peers` is given, so it dials the other validators at start, and the map is written as `committee_peers` when it passes the committee check; every other node keeps `bootstrap_servers.yaml`, and when that is its map an ordinary line says that `committee_peers` is not written, in place of the warning that the map lacks the genesis validators.
A closed install prints the number of privileged peers per swarm past the 25 the node's connection reserve is sized for, as a warning past 64, and a count that cannot be made is a warning too; nothing is dropped for the count.
The mainnet warning for a closed install with no trusted node comes after the merge and names `--trusted-nodes default`, so a `--json` keygen no longer prints it.
Open and grace installs, and a network that pins neither file (testnet), get the operator's map alone as before; mainnet pins both at `v1.0.0`, so a closed mainnet install trusts the published nodes and a mainnet genesis validator takes `committee_peers.yaml`.
See [Node admission settings](#node-admission-settings) and [Bootstrap peers](#bootstrap-peers).
It needs lib/common.sh 2.2.14 or later.

### edit-config v2.2.5 — trusted_nodes=default|none and the same merge on admission edits and chain-config refreshes
`--set trusted_nodes=` takes a path, `default` or `none`, as setup's `--trusted-nodes` does: a path is kept as the operator's copy, `/etc/telcoin/trusted-nodes.local.yaml`, `default` removes that copy, and `none` removes both maps and trusts no node, the published ones included ([#105](https://github.com/Telcoin-Association/tn-node-deployment/issues/105), [#106](https://github.com/Telcoin-Association/tn-node-deployment/issues/106)).
The map the node runs with is merged again, as setup merges it, on a `trusted_nodes` edit, an `admission` edit, a `bootstrap_peers` edit with a mode recorded and, on a network that pins `trusted_nodes.yaml` or `bootstrap_servers.yaml`, the chain-config refresh (menu 13).
In mode closed the merge adds the pinned published files from `/etc/telcoin/chain-configs/<network>/`, each checked against its pin first; an edit that finds one missing or changed is refused and names menu 13, and open and grace keep the operator's map alone.
On a host set up by an older release, the first edit that merges keeps the map `TRUSTED_NODES_FILE` named as the copy and records `TRUSTED_NODES_LOCAL_FILE` before it writes the merged map, and does not restart the node when it changes nothing the node reads; a menu 13 run stopped once the chain configs are copied leaves that record in place, and the edit is refused when a copy with other bytes is already there.
The refresh merges before it copies the chain configs into the data dir, so a refused merge leaves them unchanged; once they are copied it puts nothing back.
A new pin for one of the published files alone is now something to refresh.
A genesis validator switched to closed is told to run `--set bootstrap_peers=` with the pinned `committee_peers.yaml`, and its launch line is not changed.
After each merge a closed node prints the number of privileged peers as setup does, and on mainnet one with no trusted node gets setup's warning, naming `--set trusted_nodes=default`.
Menu 12 takes a path, `default` or `none`, and the menu and the config display show the operator's map beside the installed one.
See [Node admission settings](#node-admission-settings).
It needs lib/common.sh 2.2.14 or later.

### lib/common.sh v2.2.15 — the explorers are telscan.xyz
`TESTNET_EXPLORER` is now `https://adiri.telscan.xyz` and `MAINNET_EXPLORER` `https://telscan.xyz`; both were `https://telscan.io`. Setup shows them.
The documents name both addresses of each network: `https://adiri.telscan.io` and `https://adiri.telscan.xyz` for the testnet, `https://telscan.io` and `https://telscan.xyz` for mainnet.

### lib/common.sh v2.2.14 — trusted_nodes.yaml and committee_peers.yaml pinned with the chain configs, the trusted nodes merge, and the privileged peers count
`trusted_nodes.yaml` and `committee_peers.yaml` join `bootstrap_servers.yaml` as optional files of a network's pinned chain configs, under the new `TESTNET_TRUSTED_NODES_SHA256` and `TESTNET_COMMITTEE_PEERS_SHA256`, empty, and `MAINNET_TRUSTED_NODES_SHA256` and `MAINNET_COMMITTEE_PEERS_SHA256`, the sha256 of the two files at `v1.0.0`, so the mainnet set is six files; a tag that carries one of the three with no pin for it is refused with nothing installed, and `ui/test_mainnet_flag.py` requires both mainnet pins while mainnet is on.
New `tn_trusted_nodes_merge`, the merge setup-node and edit-config share, `tn_genesis_authority`, which tells whether a BLS key is a genesis validator, and `tn_privileged_peers_check` with `TN_PRIVILEGED_PEERS_SIZED` (25) and `TN_PRIVILEGED_PEERS_MAX` (64).
New `tn_trusted_nodes_pin`, `tn_committee_peers_pin`, `tn_chain_config_extra_pin`, `tn_chain_config_extra_check` and `tn_chain_config_extras_check`; `tn_bootstrap_servers_check` keeps its arguments, messages and return codes.
`_tn_node_info_flat` reads past a byte order mark on the first line of `node-info.yaml`.

### tools/pin-p2p-allow.sh -- a maintainer helper moves the tn-p2p-allow-sync pin to a verified release

- `bash tools/pin-p2p-allow.sh TAG` checks with `gh` that release `TAG` of `tn-p2p-allow-sync` is published and that its release workflow completed with a green `verify-release` job for that tag, downloads the release's `SHA256SUMS` and `SHA256SUMS.asc`, verifies the signature against `lib/release-keys` with the functions a host runs, and checks that the sums file names one tarball, the `x86_64-unknown-linux-musl` one. For releases published with `GITHUB_TOKEN`, pass the green manual verify run as `--run-url URL` (the run's URL, or the URL of one of its attempts or jobs). The run must be from `main` and its verification log must identify the requested tag; a run of another tag, another workflow or another repository is refused. `--no-run-check` skips `gh`.
- After the signature it downloads that tarball (at most 64 MiB in 600 s, the limits a host sets) and checks its sha256 against its line and its files against the list the installer takes (`tn-p2p-allow-sync`, `LICENSE-APACHE`, `LICENSE-MIT`, `NOTICE`). It does not run the binary. A release without the tarball cannot be checked, and one with other bytes or other files in it is refused.
- It then rewrites `TN_P2P_ALLOW_VERSION` and `TN_P2P_ALLOW_TARBALL_SHA256` in `lib/common.sh` and nothing else, lists the lines of `README.md`, `OPERATOR.md` and `CHANGELOG.md` that name the old tag, and prints the `chore(lib): pin tn-p2p-allow-sync TAG` commit message with the release and run URLs. The new `lib/common.sh` is written beside the old one and renamed over it, so a failed or interrupted write leaves the file as it was. `lib/common.sh.sha256` is left to the `chore(release)` commit. Exit 0 is ok, 1 refused, 2 the check could not run.
- `--check` verifies the pin `lib/common.sh` holds against its release and writes nothing. `--release-dir DIR` reads a release offline, `--base-url URL` names another https host, `--common FILE` another file. With `TN_RELEASE_KEYS_DIR` set (the test hook for other release keys) and no `--release-dir`, every URL on the published release's host is refused, whatever its path and however the host is spelled, and the commit message names the keys directory.
- CI's release manifest job runs `--check`, and the publish workflow runs it before it assembles the site, so a pin whose hash is not the signed release tarball's fails there instead of on every host's install.
- `tools/tests/pin_p2p_allow_test.sh` covers it under `tools/tests/run.sh` with a synthetic release, keys, and `gh` and `curl` stand-ins. Maintainer tooling: no host installs it and the updater does not track `tools/` (#110).

### setup-backup.sh v1.0.0, lib/backup.sh v1.0.0, lib/tn-key-backup.sh v1.0.0 and update-scripts.sh v2.2.3 -- automatic encrypted key backups (new)

- `setup-backup.sh` backs up a node's keys on its own: `node-keys/` and `node-info.yaml` for a validator or observer, the gateway directory and Caddy's data for a worker gateway. It encrypts them on the host with age to public recipients you choose and uploads only the ciphertext with rclone to a destination you choose: Amazon S3, Google Cloud Storage, Azure Blob Storage, or storage in your own server room. systemd runs it when the keys change and once a day. The BLS passphrase is never in an archive.
- There are no default recipients: only the key holders you name can decrypt. `enable` refuses fewer than `--min-recipients` (default 2).
- The upload uses the host's own identity and skips every read, list and head request, so an identity that may only add objects is enough. S3 Object Lock is optional.
- age v1.4.0 and rclone v1.76.0 are installed from their GitHub releases only when each archive's sha256 matches the pin in `lib/backup.sh`.
- `setup-backup.sh detect` reports the cloud the host runs in and the identity rclone would use. It never chooses the destination.
- `update-scripts.sh` 2.2.3 updates the three new files. [docs/key-backup.md](docs/key-backup.md) is the guide.

### check-node.sh v2.3.1 and lib/common.sh v2.2.13 -- early-exit pipelines no longer fail under pipefail

- `check-node.sh` and `lib/common.sh` no longer pipe a `printf`, an `echo` or `docker image inspect` into `grep -q` or into an `awk` that exits on its first match. Under `set -o pipefail` such a pipeline failed when the reader exited before the producer's last write (SIGPIPE, status 141): `check-node.sh` could report a sandbox directive missing from a unit that has it, and `tn_docker_local_digest` and `tn_docker_holds_digest` could miss a digest the image holds. The reader now gets a here-string of the captured output. The checks themselves are unchanged.
- `tools/tests/lib.sh` turns pipefail off for the fixture tests, whose pipelines have the same shape, so the status of a test pipeline is its reader's. The BusyBox `bash:3.2` image showed the race on most loaded runs.

### lib/common.sh v2.2.12, lib/gateway.sh v2.4.1 and telcoin-ui v2.1.5 -- mainnet is on, pinned to telcoin-network v1.0.0

- `lib/common.sh` pins the mainnet chain configs of telcoin-network `v1.0.0`, the first mainnet release: `MAINNET_CHAIN_CONFIGS_TAG` is `v1.0.0`, `MAINNET_GENESIS_SHA256`, `MAINNET_COMMITTEE_SHA256` and `MAINNET_PARAMETERS_SHA256` hold one sha256 each, of `chain-configs/mainnet/genesis.yaml`, `committee.yaml` and `parameters.yaml` at that tag, and `MAINNET_BOOTSTRAP_SERVERS_SHA256` that of `chain-configs/mainnet/bootstrap_servers.yaml`. `MIN_SOURCE_VERSION_MAINNET` is `1.0.0`, so a mainnet release older than `v1.0.0` is refused.
- `lib/gateway.sh` pins the worker-gateway image of `v1.0.0` for mainnet: `GW_MAINNET_IMAGE_PIN` is `ghcr.io/telcoin-association/tn-worker-gateway@sha256:0acca824b63816ca0bef75a34a0d840765211202f559b1990bfa2e8af240610a` and `GW_MAINNET_PIN_RELEASE` is `v1.0.0`, so `setup-gateway.sh --enable` on mainnet takes that image.
- Mainnet is switched on in all three places: `TN_MAINNET_ENABLED=1` in `lib/common.sh`, `TN_MAINNET_ENABLED = True` in `ui/server.py` and `SETUP_MAINNET_ENABLED = true` in `ui/static/index.html`. The network menu's option 2 sets up mainnet, `--json --network mainnet` runs, and the Node Manager UI's setup wizard offers mainnet. Finalize, the interactive install and the gateway are no longer refused on mainnet, and a mainnet keygen is an ordinary keygen with every install method (`TN_MAINNET_KEYGEN_ENABLED` matters only while `TN_MAINNET_ENABLED` is 0).
- Setup, finalize and edit-config's menu 13 get the mainnet chain configs from `v1.0.0` and check them against the pins, and a mainnet node given no `--bootstrap-peers` map gets the pinned `bootstrap_servers.yaml`. A mainnet release install checks the release's chain-config lines against the pins, and a mainnet Docker install or image change is no longer refused for want of pins.
- The binary in the `v1.0.0` release tarball passes `tn_release_version_ok` for mainnet `v1.0.0` (version 1.0.0, no build features), and the image `ghcr.io/telcoin-association/tn-mainnet@sha256:e9999772de1280988db1720ec9731aaa03a8af19b75ab8459fc20daecdb0a1f4` passes `tn_docker_image_network_ok mainnet`.
- Hosts on `scripts-v2.2.0` keep mainnet off, with no mainnet pins, until they take `scripts-v2.3.0`.
- See [Networks and endpoints](#networks-and-endpoints).
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md#libcommon-2212-libgateway-241-and-node-manager-ui-215).

### update-node v2.2.0 -- a run cut short after the stop starts the node again, mainnet refuses an unknown running release, and apply checks again

- From the stop of the node to its start, update-node ignores a terminal hang-up, so a dropped SSH session does not end the run. A run that still ends in that window puts the previous binary and launch files back and starts the unit, then prints `<unit> was stopped by this run, which ended before starting it again (rc N); it is started again on the previous files. The pending update is kept: run sudo ./update-node.sh again to apply it.` When the previous binary cannot be put back, the unit stays stopped and the error names the commands that recover it. After a one-way update has reached its first start, the new release's files are started (this repository's #96).
- With no version marker, update-node reads the running release from the installed binary's `--version` and logs `No version marker is recorded; the installed binary reports vX.Y.Z.` When the running release is still not known, mainnet refuses the update and prints how to record the release; `--allow-downgrade` does not lift that. Testnet and devnet keep the warning and go on.
- Apply runs the floor check and the downgrade check again before any backup, epoch wait or stop. A refusal keeps the prepared update. A testnet downgrade needs `--allow-downgrade` again at apply.
- A source apply backs up the launch files before the epoch wait and the stop.
- See [Updating the node](#updating-the-node) and [OPERATOR.md section 4.2](OPERATOR.md#42-update-the-node).
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md#update-node-220).

### lib/common.sh v2.2.11 -- a failed node start reaches the alerts add-on, and the epoch margin leaves room for the restart

- Both node unit forms (binary and Docker) carry `OnFailure=telcoin-heartbeat.service` after `StartLimitBurst=5`, so a start-limit hit or another failure starts the alerts add-on's heartbeat run at once. Without the alerts add-on, systemd logs one `Failed to enqueue OnFailure= job` line per failure and nothing else happens. An installed node gets the line at its next update.
- A derived or default epoch margin includes the stop-and-start allowance, `TN_EPOCH_STOP_ALLOWANCE` (180 s unless you set a whole number of 1-9 digits). The 6-hour epoch of mainnet and testnet gives a margin of 480 s (was 300), a 12-hour epoch 780, a 7-day epoch 1080 and no epoch length 480; settle is unchanged. A `TN_EPOCH_MARGIN` you set gets no allowance, and `TN_EPOCH_STOP_ALLOWANCE=0` gives the bare margin.
- See [Restarts and the epoch boundary](#restarts-and-the-epoch-boundary).
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md#libcommon-2211).

### lib/alerts.sh v2.1.1 and lib/tn-heartbeat.sh v2.2.1 -- the push names the node unit's failed result

- The heartbeat runner reads the node unit's `Result` with its state, and the down reasons name it when it is not `success`: `service telcoin restarted after a failure (NRestarts N, result start-limit-hit)` and `service telcoin inactive (failed, result start-limit-hit)`.
- See [OPERATOR.md section 4.14](OPERATOR.md#414-private-alerts).
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md#libalerts-211-and-libtn-heartbeat-221).

### check-node v2.3.0 -- the exit status follows the issues found; --json

- The full check exits 1 when it found issues and 0 when it found none; before, it always exited with 0. `--audit` keeps its exit status (this repository's #95).
- These now count as issues: a network comparison that did not run (a reference RPC on another chain, or a failed probe; not with `--no-network`), more than 5 service restarts, a local RPC that is `DOWN` or has `eth_chainId` `DISABLED`, and a consensus tip older than the stale threshold (60 s).
- A reference RPC that serves another chain is refused with an error, not skipped with a warning. Until mainnet launches, `https://rpc.telcoin.network` serves chain 2017, so a mainnet run needs `--network-rpc <mainnet RPC>` or `--no-network`.
- New `--json`: the report goes to stderr and one JSON object goes to stdout at the end, with `verdict` (`healthy`, `catching-up`, `issues` or `aborted`), `exit`, `health_issues` and the values the checks read. It does not apply to `--audit`.
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### prepare-stake v2.1.0 -- the network is named, the local chain is checked, and a simulation that did not run is not ready

- New `--network <testnet|mainnet|devnet>`. With no flag and no `NETWORK` in `.node-meta` the run exits 1; before, it took testnet. A flag that differs from the record exits 1, and a host recorded for mainnet refuses another network. `--rotate-address` reads the registry of the recorded network (this repository's #95).
- The local node's `eth_chainId` is compared with the network's chain id: another chain exits 2, and a local RPC that does not answer is a warning.
- A `stake()` simulation that did not run (an RPC error, a timeout or a malformed answer) ends with "Not ready: the simulation did not run" and exit 3; before, it warned and ended with exit 0 and "Ready to stake". New `--skip-simulation` skips the simulation with a warning and prints the commands.
- `--json` adds `local_chain_id`, and `simulation` can be `skipped`.
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### lib/tn-heartbeat.sh v2.2.0 -- an up heartbeat says when the consensus check could not run

- When the RPC answers but the tn namespace does not (`tn_nodeMode` or `tn_latestConsensusHeader` missing or unreadable), an up reason ends with ` (consensus check unavailable)` and the webhook's `mode` field reads `<mode> (consensus check unavailable)`. Down reasons do not change, and the state file keeps the plain mode (this repository's #95).
- update-scripts says when the heartbeat runner changed; refresh it as [Private alerts](#private-alerts-every-network) says.
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### lib/common.sh v2.2.10 -- tn-p2p-allow-sync v0.1.3

- Pins `tn-p2p-allow-sync` v0.1.3: `TN_P2P_ALLOW_VERSION` moves from v0.1.2 and `TN_P2P_ALLOW_TARBALL_SHA256` to `bb5e28e8e46f7b62ded70e10d02a90e6ac31e168d3b28ae45b6613efd6a15531`, the hash on the tarball's line of the release's signed `SHA256SUMS`. v0.1.3 keeps the keys a swarm with a bad key omits, fails a far-regressed epoch instead of keeping it stale, marks every early exit and bounds the `nft` child, and validates only the snapshot fields the decision reads (tn-p2p-allow-sync #21, #20, #15 and #14). Its `SHA256SUMS.asc` is signed by the key in `lib/release-keys/MavenRain.asc`. `--p2p-committee sync` and `on` install it on a validator that runs v0.1.2.

Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### setup-node v2.1.8 -- finalize checks the keys, the passphrase and the network before it writes, and waits for the node

- A `--json --phase=finalize` checks, before it writes the configuration, that `--network` is the `NETWORK` keygen recorded, that `node-keys/bls.kw` and `node-info.yaml` are in the data directory, and that the stored passphrase decrypts and opens the BLS key (`keytool verify`, when the release has it). A failed check stops the run there.
- After the start, finalize waits until the unit is active and its RPC answers on `127.0.0.1`, every 3 seconds for up to `TN_CRED_HEALTH_SECS` seconds (default 300). A unit that stops, or no answer in that time, ends the run with `... did not hold after the start (...)` and `"ok":false`. Interactive setup keeps its 3-second check.
- Finalize gets the pinned chain configs itself, or takes `--genesis-dir <dir>` and fetches nothing. The non-interactive refusal for missing files now names the files, the directory and `--genesis-dir`.
- On mainnet, finalize holds an existing binary to the build-feature rule and refuses a plaintext passphrase file (`--passphrase-method stdin`, or a recorded `PASSPHRASE_METHOD=stdin`).
- Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### telcoin-ui v2.1.4 -- the finalize request takes a chain config directory
The setup wizard's finalize request takes an optional `genesis_dir`, an absolute path, which the helper passes to finalize as `--genesis-dir` (through `TN_SETUP_GENESIS_DIR`).
install-ui v2.1.1 adds `TN_SETUP_GENESIS_DIR` to the `env_keep` list of the sudoers file it writes; run `sudo bash ui/install-ui.sh --update` when update-scripts prints it.

### update-scripts v2.2.2 -- install.sh refuses an older release; the publish workflows check the signed tag, its expiry and the live serial

- `install.sh` compares the release's serial with the installed `~/telcoin-node-scripts/MANIFEST` after it verifies the release. A newer serial installs, and the same serial with the same manifest installs again. It refuses an older serial, the same serial with a different manifest (the message then names support@telcoin.org) and an installed record without a readable serial: the message names both releases and serials, says `Nothing was changed.` and names `--allow-older`. `--allow-older` (or `TN_ALLOW_OLDER=1`) turns the refusal into a warning. With no installed record it prints a line that says so and installs ([#94](https://github.com/Telcoin-Association/tn-node-deployment/issues/94)).
- update-scripts v2.2.2: `check_serial` warns when there is no installed `MANIFEST` to compare with, where it passed without a word; the serial rule is unchanged.
- `publish-installer.yml` checks that a key of `lib/release-keys` signed the tag (new `tools/check-release-tag.sh`), runs `release-scripts.sh --check --tag <tag> --require-fresh`, so an expired release is not published, and builds the site with the new `tools/assemble-site.sh`, which refuses a serial lower than that of the `MANIFEST` the live site serves, or equal to it with a different manifest.
- The site serves `/<tag>/install.sh`, `/<tag>/MANIFEST` and `/<tag>/MANIFEST.asc` for the published release and every earlier signed release on `main`, beside `/`, `/install.sh`, `/MANIFEST` and `/MANIFEST.asc`, so `https://install.telcoin.network/<tag>/install.sh` is a stable URL for one release.
- `publish-aws-templates.yml` runs the same tag and release checks before cfn-lint and uploads with `--if-none-match '*'`: a published `templates/<tag>/node.yaml` is never overwritten, and a run that would overwrite it fails and says so.

See [OPERATOR.md section 2.1](OPERATOR.md#21-get-the-scripts).
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### remove-node v2.2.2 -- the chain-data step keeps the node keys

- `Remove chain data?` (also under `TN_ASSUME_YES=true`) and `--json --scope data` remove everything in the data directory except `node-keys/`, which stays with the data directory for the key step. Before, the step shredded the keys and removed the whole directory, so a yes to a prompt that named only the chain data took a validator's key, and the typed `DELETE` of the key step was never reached for them.
- The key step (typed `DELETE`, or `--scope keys`) shreds `node-keys/` as before and removes the data directory when the chain data went first, so a full removal ends as it did (this repository's #92).

### firewall-setup v2.3.0 -- --p2p-committee auto follows the ConsensusRegistry

- New `--p2p-committee auto`: reads the validator's status from the ConsensusRegistry (`getValidator` on the `VALIDATOR_ADDRESS` of `.node-meta`, through the local RPC) and runs `on` (PendingActivation, Active, PendingExit) or `off` (Undefined, Staked, Exited, retired, no ConsensusNFT) to match; a status that cannot be read changes nothing and exits 1, so the next run tries again. It records each run in `/var/lib/telcoin-p2p-committee/last` and installs `telcoin-p2p-committee.timer` and `.service`, which run it as root five minutes after boot and every thirty minutes through `/usr/local/libexec/telcoin/tn-p2p-committee-auto`. Without `VALIDATOR_ADDRESS` it refuses with exit 1 and changes nothing ([#85](https://github.com/Telcoin-Association/tn-node-deployment/issues/85)).
- The timer runs a root-owned engine copy, never the checkout: `auto` copies `firewall-setup.sh`, `lib/*.sh`, `lib/*.env` and `lib/release-keys/*.asc` to `/usr/local/libexec/telcoin/tn-p2p-committee-engine` (an unchanged copy is left as it is) and the runner checks one rule over that copy (root-owned, no group or world write bit, no symlink, up to `/`) before it runs the copy's `firewall-setup.sh --p2p-committee tick`. `tick` reconciles and records as `auto` does, never installs the copy, the runner or the units, and changes nothing (exit 1) when the installed `tn-p2p-allow-sync` is not the version the copy pins. `status` adds an `Engine:` line that says when the copy differs from the checkout.
- `--p2p-committee off` also removes the timer, so an `off` run by hand holds until `auto` is run again; `--p2p-committee status` ends with an `Auto:` line (the timer, and the last run's status, action and exit code).
- remove-node v2.2.1: the last node's removal stops and removes the two units, the runner, the engine copy and `/var/lib/telcoin-p2p-committee`, and the leftovers menu lists them.
- update-scripts v2.2.1: when `firewall-setup.sh` or a `lib/` file changed and the auto timer is installed, the update prints the `--p2p-committee auto` line that refreshes the engine copy.

### install-caddy v2.2.2 — on mainnet the public RPC site and a worker gateway never front one node
On mainnet `rpc-enable` refuses a node that runs admission closed, as a validator does (`This mainnet node runs admission closed, as a validator does. A mainnet validator's RPC is served by its worker gateway, never by a Caddy site on the validator. ...`), and a node with `GATEWAY_UPSTREAM` (`... Run edit-config.sh --set gateway_upstream=off first.`), both before the stake is read; the closed-admission refusal comes before the one over a gateway advertisement, whose advice would only strip the validator's URL.
That refusal now names the advertised URL, one with a path as `.node-meta` records it, and says that key generation on mainnet writes it too.
On mainnet, `rpc-advertise` on a host with no node service yet writes the record when `https://<name>/health` does not answer, with a warning and the open item `https://<name>/ not verified`; with a node service, and on testnet and devnet, it still refuses.
`rpc-unadvertise` on a mainnet node running admission closed warns that other nodes can no longer forward transactions to it.
See [OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway).
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### firewall-setup v2.2.1 — the kill switch opens the P2P ports, and the allowlist floor keeps the trusted hubs
Fix for validators in P2P committee mode with a static source list: `--p2p-committee off` turned `P2P_ALLOW_FROM` back into per-source rules and cut off every committee peer outside it.
It now opens the P2P ports to every source behind the new-flow limit, keeps the list for the next `on` and records `P2P_PER_SOURCE=off`, so later runs keep them open until `--enable --p2p-from <list>`.
An `off` that cannot finish exits 3 and says what is left; until a rerun of `off` finishes it, `--enable`, `--reset`, `sync` (exit 5) and `on` install and load nothing and say so.
Fix for validators in P2P committee mode with trusted hubs: the allowlist's floor came from one file, and `trusted-nodes.yaml` was never part of it, so a hub the node stopped listing left the allowlist on the second sync without it.
The floor is now the union of `bootstrap-peers.yaml`, the genesis `committee.yaml` and `trusted-nodes.yaml`, each one that exists.
A resync never takes an address out of the floor on its own: it keeps the floor it had, names the addresses and exits 4, and `--p2p-committee sync --accept-floor-shrink` drops them on purpose.
See [P2P committee allowlist](#p2p-committee-allowlist).
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### setup-node v2.1.7 — committee_peers only from a complete map, the trusted hubs checked before anything is written, mainnet keys before genesis with the worker gateway's default RPC name
Fix for validators set up with `--admission` and a `--bootstrap-peers` map that does not list the whole genesis committee (a map of hubs alone, or of the other validators without this node): setup wrote it as `committee_peers`, and the node then exited within a second of every start during epoch 0 (`Error: committee_peers: missing validator <key>`).
Setup now writes `committee_peers` only from a map that lists every validator of the genesis `committee.yaml` at its first level, each key once, and holds this node's own network keys in this node's entry; any other map is left out of it with a warning naming the gap, and stays installed, dialed and in the allowlist floor.
Fix for validators given a trusted hubs map the node cannot use: `--trusted-nodes` checked only the file, so a hub entry pasted from `node-info.yaml` (workers as a list), one without a `network_key` or one with a DNS name passed, and the node then refused to start, or started and never dialed the hub.
Setup now runs edit-config's shape check, which also refuses `/dns*`, `/tcp` and malformed addresses, in the preflight; the bootstrap peers map gets the same address rule.
Mainnet validators can generate their keys before the mainnet genesis exists: `--json --phase=keygen --network mainnet --install-method existing --binary-path <binary>` runs with a root-owned binary that has no build features, records `NETWORK=mainnet` before any key exists and gets no chain configs ([OPERATOR.md section 2.12](OPERATOR.md#212-generate-mainnet-keys-before-genesis)).
Every other mainnet path stays refused, a host recorded for mainnet refuses a keygen, a finalize or an interactive install for another network, and a keygen over existing keys changes nothing and says what it compared.
A mainnet keygen given no RPC URL writes the node's default name, `https://v<label>.telcoin.network/` (`<label>` the first five characters of its BLS public key, lowercased), into `node-info.yaml` with `keytool set-rpc` and no WebSocket URL, records it as the worker gateway's (`RPC_ADVERTISED_VIA=gateway`), prints the TAO handoff that makes it answer and the route to a name of one's own, and adds `advertised_rpc` to its `done` event; a failure there is a warning, never a failed keygen.
On a mainnet node that runs admission closed, `--rpc-domain` and `--rpc-http` name the worker gateway instead: https only (an `http://` `--rpc-http` is refused before anything changes), stored as the keytool stores it (`--rpc-domain GW.Example.org` records `https://gw.example.org/`), no Caddy site, `--rpc-ws` dropped with a warning.
A URL the keytool stores in yet another form, such as a port written with a leading zero, is recorded as worker 0 reads it back, with one line that says so.
On mainnet without `--admission closed` those flags set up a node that is not a validator, with a WebSocket URL for a public RPC site on the host, and key generation notes that a validator must pass `--admission closed`; given `--rpc-domain <name>` over a record the gateway owns, a finalize or re-run names `rpc-unadvertise` then `rpc-enable --rpc-domain <name>` to such a node, and `rpc-advertise` to a validator.
A finalize or interactive re-run that is not given `--admission` takes the mode `.node-meta` records, so a validator gets the gateway's texts and the `http://` refusal from the first line.
On every network, writing the service leaves `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `PUBLIC_WS_URL` alone while the record is the gateway's, where a `--json` finalize wiped them before.
With P2P committee mode on, every re-run that completes resyncs the allowlist.
It needs lib/common.sh 2.2.8 or later.
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### edit-config v2.2.4 — the same committee_peers and trusted hubs checks, a resync after a trusted nodes edit, and no gateway upstream beside the public RPC site on mainnet
The `admission`, `trusted_nodes` and `bootstrap_peers` edits write the bootstrap peers map as `committee_peers` only when it lists every validator of the genesis `committee.yaml` and its entry for this node holds this node's network keys, as setup-node v2.1.7 does; any other map is installed as before and left out of `committee_peers` with a warning, so the node starts at epoch 0.
`--set trusted_nodes=` and `--set bootstrap_peers=` refuse a `network_address` that is a DNS name (`/dns`, `/dns4`, `/dns6`, `/dnsaddr`), uses TCP or is no multiaddr, naming the line and the entry: the node never dials such an address.
`--set trusted_nodes=` also refuses worker ids other than those of the node's workers, and a map the installed release's parser rejects, quoting the node's reason.
With P2P committee mode on, an edit that changed the trusted nodes map resyncs the allowlist once the node came back from its restart, as an edit of the bootstrap peers already did.
On mainnet `--set gateway_upstream=<list>` refuses a host that serves the public RPC site (`... run sudo bash <dir>/install-caddy.sh --phase=rpc-disable first`); `off` is never refused for it.
The mainnet refusal of `0.0.0.0` in `4) RPC access` names the worker gateway route instead.
It needs lib/common.sh 2.2.8 or later.
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### check-node v2.2.2 — an unfinished --p2p-committee off is reported with the command that finishes it, and a gateway advertisement is checked at the gateway
With `P2P_COMMITTEE=on` in `.node-meta` and the allowlist timer's unit file gone, check-node reports one error, `P2P committee mode is on in .node-meta, but a --p2p-committee off did not finish (...)`, which says whether the table is still loaded, and names `firewall-setup.sh --p2p-committee off` as the fix.
It checks nothing else of the allowlist then.
Fix for nodes that advertise a worker gateway (`RPC_ADVERTISED_VIA=gateway`), on every network: the public RPC block probed a Caddy site they do not have and named `rpc-enable`, which refuses there.
It now compares worker 0 with `https://<name>/` and no WebSocket URL and asks `GET https://<name>/health` once: a name that does not resolve gets the A record to create (for the node's default name, the TAO handoff), and any other answer but 200 names `setup-gateway.sh --status` on the gateway host.
It only warns.
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### migrate-node-naming v2.0.1 — a source list the kill switch set aside stays aside
A P2P source list that `--p2p-committee off` set aside (`P2P_PER_SOURCE=off`) is not turned into per-source rules when the migration opens the P2P ports: both ports open to every source.
The warning after the migration's allowlist resync names the command that works: `--p2p-committee sync --accept-floor-shrink` after exit 4, `--p2p-committee off` after exit 5, else `--p2p-committee sync`.
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### lib/common.sh v2.2.8 — the map checks setup-node and edit-config share, the mainnet keygen switch, and the default RPC name
New `tn_committee_peers_check`, `tn_trusted_nodes_shape_ok` (moved here from edit-config), `tn_map_addr_check`, `tn_trusted_nodes_node_check` and `tn_local_worker_count`: setup-node and edit-config call them before they write `network-config`.
New `TN_MAINNET_KEYGEN_ENABLED=1` and `tn_mainnet_keygen_enabled`, which open setup-node's mainnet keygen and nothing else while `TN_MAINNET_ENABLED` is 0, and `tn_keys_network_ok`, which refuses another network on a host recorded for mainnet.
New `tn_rpc_default_host KEY`, which prints `v<label>.telcoin.network` for a base58 BLS public key of 131 characters, or 132 starting with `2`, and refuses any other.
Full release note: [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).

### update-node v2.1.3 — v0.18.0-adiri is a one-way update
`STORAGE_MIGRATION_FLOOR_TESTNET` lists `0.16.0 0.17.0 0.18.0`. `v0.18.0-adiri` moves the execution database (`db/mdbx.dat`) into tn-lmdb (`db/tn-lmdb.dat`) on its first start and deletes the MDBX files; `v0.17.0-adiri` refuses the migrated database. An update from v0.17.x or older is one-way: the warning, the snapshot question, the 600-second health window, no automatic rollback, and `"storage_migration":true` from `--check`. A downgrade from v0.18.x below 0.18.0 is refused with `"storage_downgrade":true`.
Before the update, check that the data dir's filesystem has free space for the live pages of `db/mdbx.dat` plus a quarter plus 1 GiB: the node refuses to start with less, and update-node does not roll that back. Upstream does not support going back once a node has started v0.18.0-adiri, not even from a snapshot: fix forward.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### lib/common.sh v2.2.7 — v0.18.0-adiri's committee.yaml is accepted; the v0.17.0-adiri exception is gone
`TESTNET_COMMITTEE_SHA256` lists two accepted hashes: `009b6d7b568f7d04734b657080d55621eed70f68ecefe1284dd8cdd0f42f15ce`, the file through `v0.17.0-adiri`, and `886f016b6ce8970f3019ec8f48c0847cf113950b6dc7a7d950e3be4aac50cd1f`, the one in `v0.18.0-adiri`, which lists no bootstrap servers (telcoin-network #1848 moved them into the binary); the validators are unchanged. Docker and signed-release installs of `v0.18.0-adiri` pass the chain-config check, and the new `tn_chain_config_pin_ok` tests a hash against the list. `TESTNET_CHAIN_CONFIGS_TAG` stays `v0.16.0-adiri`, so new testnet installs keep the `committee.yaml` that names the bootstrap servers: a node these scripts start has no `--chain` and dials only the servers that file names. A running node keeps its own copy.
`TN_UNSIGNED_RELEASE_TAG` and `tn_release_unsigned_ok` are removed: `v0.17.0-adiri` is resolved like any testnet tag without a signed release, with a warning.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### setup-node v2.1.6 — the copied chain configs are checked against every accepted hash
The check after the copy (`_setup_copied_configs_ok`) uses `tn_chain_config_pin_ok`, like the check before it, so a `--genesis-dir` the first check takes is not removed by the second. It needs lib/common.sh 2.2.7 or later.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### edit-config v2.2.3 — menu 13 compares the data dir with every accepted hash
"Refresh chain configs" tests the three files in the node's data dir with `tn_chain_config_pin_ok`, so a data dir that holds a pinned file still gets "Nothing to refresh" now that the testnet committee pin lists two hashes. It needs lib/common.sh 2.2.7 or later.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### setup-node v2.1.5 — a node given no peers map gets the pinned bootstrap servers
When `lib/common.sh` pins a `bootstrap_servers.yaml` for the network, setup checks the copy beside the chain configs it copies against the pin and installs it as `/etc/telcoin/bootstrap-peers.yaml`, as it installs a `--bootstrap-peers` map; the start script passes it.
A missing or changed file, or one the release rejects, stops setup before the copy. `--bootstrap-peers`, or a map the host recorded, wins.
No pin is set in this release, so nothing changes yet. See [Bootstrap peers](#bootstrap-peers).
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### lib/common.sh v2.2.6 — bootstrap_servers.yaml joins the pinned testnet chain configs
`TESTNET_BOOTSTRAP_SERVERS_SHA256`, empty while the tag is `v0.16.0-adiri`, says whether the tag carries `chain-configs/testnet/bootstrap_servers.yaml`. With a pin the file is read, checked and installed with the three other chain configs; without one, a tag that carries it is refused. Each fetch runs one more read-only `git ls-tree`. Mainnet's file is never read.
`trusted_nodes.yaml` and `committee_peers.yaml` later joined the set under the same rule (#105): `TESTNET_TRUSTED_NODES_SHA256` and `TESTNET_COMMITTEE_PEERS_SHA256` are empty while the testnet tag carries neither file, `MAINNET_TRUSTED_NODES_SHA256` and `MAINNET_COMMITTEE_PEERS_SHA256` are the sha256 of the two files at `v1.0.0`, and the one `git ls-tree` lists every one of the three files that is not pinned.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### install-caddy v2.2.1 — the mainnet gate names the chain it found and checks the public RPC's chain
With no `NETWORK` in `.node-meta` and a genesis on neither mainnet nor testnet, such as a devnet genesis on chain 487 now that the mainnet id is 731, the gate refused with "no readable genesis chain id" although it had read the id.
The refusal stays, with the reason `tn_detect_network` gives: `The network of this node cannot be told (no NETWORK in .node-meta, and the chain id of <datadir>/genesis/genesis.yaml (487) is neither 731 nor 2017), so this run cannot confirm it is not a staked mainnet validator. ...`
When the local node cannot give the stake, it is read from `https://rpc.telcoin.network` only if that endpoint answers with chain 731; until launch it answers for testnet, so the refusal adds `; https://rpc.telcoin.network does not answer with chain 731, so the stake was not read there`.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### telcoin-ui v2.1.3 — a measured zero is unmeasured, logical CPUs worded as such
The setup preflight treats a MemTotal of 0 and a filesystem of 0 kB as "could not measure", as the shell does, not as "below minimum".
Cores are compared exactly; RAM and disk keep the 5 % slack.
The hardware object gains `cpu_kind` (`physical` or `logical`): with `logical` the page reads `Detected 8 logical CPUs / ...` and adds the shell's sentence about what the tiers were compared with.
A missing RAM figure shows `?`.
`ui/requirements.txt` pins `click` 8.5.1, up from 8.5.0 (Dependabot, pull request #63).
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### edit-config v2.2.2 — menu 13 offers the clone and frees the lock before its prompts
With no repository checkout and no pinned files, menu 13 runs setup's checks for a path in the way, then offers to clone the repository at the pinned tag into `/opt/telcoin-source`, the clone setup makes.
Declined or failed, it prints a manual `sudo git clone --branch <tag> ...` line and the three raw-file URLs; it no longer tells you to re-run `setup-node.sh`.
After `Nothing to refresh: ...` a line points to `14) Restart node`, and a network this release pins nothing for (mainnet today) is refused before any prompt: `This script release pins no mainnet chain configs yet, so there is nothing to install. Chain configs unchanged.`
The update lock is free at every "Press Enter", a git worktree checkout is read, and the AIDE baseline is made again whenever the refresh wrote under `/etc/telcoin/chain-configs/`, a reinstall that only corrects owner or modes included.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### lib/common.sh v2.2.5 — chain-config helpers after verification
A failed fetch gives git's own reason, `Could not fetch <tag> from origin (<git's reason>); reading the <network> chain configs from the local copy of <tag>.`, in place of the blanket "Could not reach origin", and a repository git cannot read is refused with git's reason.
"Already in place" means what the install makes: root-owned directories 0755 holding regular files 0644.
The right files with another owner or mode are reinstalled from where they are, with no git (`Reinstalled the <network> chain configs in <dir> root-owned, directories 0755 and files 0644: ...`).
A symlinked destination, a stray entry under one of the three names and a source path that is not a checkout (`... exists but is not a git checkout; move it aside first.`) are refused before anything is fetched or written; a git worktree checkout is read.
A failed clone's reason and the manual clone line reach a `--json` run, a pin mismatch names the file at the tag, and the helpers' git commands run over https only, without the update lock's descriptor or a stray `GIT_DIR`.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### setup-node v2.1.4 — "were refused", each directory once, a manual hint that names the tag
A refused chain-config step reads `The <network> chain configs were refused (see above); nothing was copied.` instead of "not the pinned ones", which was wrong for a refused checkout.
When the files cannot be found, the error lists each directory once, and the hint says where the files are at the tag and names `--genesis-dir <dir>`.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### update-node v2.1.2 — comment only: no git pull runs there
A comment no longer lists a `git pull`, which update-node never runs.
Nothing changes for the operator.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### lib/common.sh v2.2.4 — the mainnet chain id is 731
The mainnet chain id is 731 (`0x2db`), as on telcoin-network main since #1716; it was 487, which upstream devnet genesis files use now.
`MAINNET_CHAIN_ID` is 731, so a genesis on chain 487 with no `NETWORK` recorded in `.node-meta` is no longer detected as mainnet.
Mainnet has not launched and stays switched off, so no running node changes.

### check-node v2.2.1 — comments only: the mainnet chain id is 731
Comments only: they name the mainnet chain id as 731 (it was 487); check-node reads the id from `lib/common.sh`.
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### update-node v2.1.1 — comments only: the mainnet chain id is 731
Comments only: they name the mainnet chain id as 731 (it was 487); update-node reads the id from `lib/common.sh`.

### telcoin-ui v2.1.2 — mainnet keyed by chain id 731
The network tables key mainnet by 731 (`0x2db`) instead of 487, which upstream devnet genesis files use now (telcoin-network #1716).
A node on chain 487 is no longer named mainnet: the UI has no name for 487 and names such a node by the `NETWORK` in its `.node-meta`.

### aws/node.yaml — the Validator preset is c7i.2xlarge, a 500 GiB data volume at 15,000 IOPS
The presets follow the recommended column of the testnet table for cores and RAM: `Validator` moves from c7i.8xlarge to `c7i.2xlarge, 4 cores (8 vCPU), 16 GiB`, the size of `FullNode`.
`DataVolumeSize` defaults to 500 GiB (was 2000) and allows 350, 500, 2000 and 4000; the two old sizes stay because a volume cannot shrink and stacks were launched with them.
The volume is provisioned at 15,000 IOPS (was 10,000) and 300 MiB/s, and the console's `DataVolumeSize` description says that a c7i.2xlarge (`FullNode`, `Validator`) sustains 12,000 IOPS to EBS and 15,000 in bursts, and a c7i.4xlarge (`PublicRPC`) the full 15,000.
The template has no version.
Existing stacks need no change, and should not be updated to this template: see [AWS one-click](#aws-one-click-cloudformation).

### telcoin-ui v2.1.1 — the setup preflight judges the tiers of the wizard's network
The wizard's preflight compared every host with the mainnet tiers.
The page now sends the wizard's network, and the server answers with that network's tiers, which mirror `lib/common.sh`; a missing or unknown network reads as testnet.
The disk floor is decimal GB with the shell's 5 % slack, so a 350 GB disk gets the same verdict as in setup.
The rows read like the documentation (`3 cores (6 vCPU)`, `350 GB`, `2 TB`) and name the tier set, followed by the single-core note; the reply's `hardware` object gains `network`, and `validator_recommended` gains `ecc`.

### lib/common.sh v2.2.3 — hardware tiers per network
`check_hardware` compared every host with the mainnet tiers, so it warned "below minimum" on the machines the testnet validators run on.
The tiers are now per network, as in [Hardware](#hardware): testnet and devnet use the testnet table, mainnet the mainnet one.
CPU is printed as `N cores (2N vCPU)`, the report names the tier set (`Comparing with the testnet hardware tiers.`) and adds the single-core note.
The network is a new third argument; a caller that passes two arguments gets the mainnet tiers, as before, and the check still only warns.

### setup-node v2.1.3 — the hardware check runs after the network is chosen
Setup checks the hardware once the network is picked, after the internet check, and passes the network to `check_hardware`, so a testnet host is judged against the testnet table.

### edit-config v2.2.1 — menu 13 installs the pinned chain configs instead of pulling
Menu 13 ran `git pull` in the telcoin-network checkout and copied its files. On a source install, whose checkout is detached at a release tag, the pull failed (`git pull failed in /opt/telcoin-source. Chain configs unchanged.`); on the default-branch clone setup made for other installs, it moved the checkout to the branch's tip, and the copy was then refused because those files no longer match the pins.
On testnet it now installs the files at the pinned tag into `/etc/telcoin/chain-configs/testnet/`, as setup does, and copies them from there, with no pull and no submodule command; the host baseline is made again when it installed files.
When the node's data dir already holds the pinned files it prints "Nothing to refresh" and returns without a prompt, the lock or a restart.
The menu label reads `(pinned genesis/committee/parameters)`.
Mainnet keeps its refusal; devnet still pulls.

### lib/common.sh v2.2.2 — chain configs from the pinned tag, not from main
Fresh testnet Docker, signed-release and existing-binary installs failed at step 4 of 8, before any key is made: setup cloned the telcoin-network default branch, whose testnet `committee.yaml` has not matched the pin since 2026-11-14.
The library now reads `genesis.yaml`, `committee.yaml` and `parameters.yaml` at the tag this release pins (`v0.16.0-adiri`), checks them and installs them root-owned in `/etc/telcoin/chain-configs/testnet/`.
The checkout's HEAD, index, working tree and submodules are never touched, and nothing runs when the files are already there.
With no checkout it clones at the tag, without submodules, after the same consent prompt; a failed clone returns an error instead of exiting.
With origin unreachable a local copy of the tag is read, and a checkout that is a symlink or another account's is refused.
`--genesis-dir` is used as given, devnet still pulls, and mainnet has no tag yet and runs no git.

### setup-node v2.1.2 — reads the pinned chain-config directory
On testnet, setup looks for the chain configs in `/etc/telcoin/chain-configs/testnet/` right after `--genesis-dir`, ahead of any checkout.
Its not-found hint links the files at the pinned tag instead of `main`, and a failed clone or fetch reads `Could not get the <network> chain configs (see above).`, apart from a pin mismatch.

### lib/common.sh v2.2.1 — Ubuntu 26.04 recommended
Ubuntu 26.04 LTS is the recommended OS; 24.04 stays supported. The systemd floor messages
recommend 26.04 and say "Ubuntu 24.04 or later" for mainnet; the floors (247, 250, and 255 on
mainnet) are unchanged. Full release note:
[CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### setup-node v2.1.1 — Ubuntu 26.04 recommended
Ubuntu 26.04 LTS is the recommended OS; 24.04 stays supported. `--help` says so for mainnet,
which still needs systemd 255 or later.

### setup-gateway v2.4.0 -- a worker gateway with no query endpoint
`setup-gateway.sh` 2.4.0, with `lib/gateway.sh` 2.4.0, gains `--no-redirect-queries`, on every
network, for a gateway host that cannot reach a query endpoint. `--enable` takes it or
`--redirect-queries <url>`, never both, and refuses with neither. The gateway then sends every call
to the worker, reads included, refuses `tn_`, `debug_`, `trace_` and `admin_` methods with `403`
(`-32011`), and gives every call `503` (`-32000`) while the worker is not ready. The summary the
enable prints before it asks warns `No query is redirected (--no-redirect-queries): ...` (with
`--yes` too, and as a `warn` event with `--json`), and every `--refresh` that goes through warns
again. `gateway.meta` keeps `REDIRECT_QUERIES=` with an empty value, the unit passes no
`--redirect-queries`, and `--status --json` gives `"redirect_queries":null`. With
`--redirect-queries` nothing changes: an installed gateway keeps its unit, and `--refresh` does
not restart it.

### setup-gateway v2.3.0 -- the worker gateway's submission reservation is on
`setup-gateway.sh` 2.3.0, with `lib/gateway.sh` 2.3.0, gains `--rate-limit-submissions N`: the
submissions a second the gateway keeps for single `eth_sendRawTransaction` calls out of its global
bucket, so a flood of queries cannot starve them. The default is 300 (burst 600); `0` turns the
reservation off. The value lives in `gateway.meta` as `RATE_LIMIT_SUBMISSIONS`. A `gateway.meta`
from scripts-v2.2.0 has no such line: it loads with the default, `--status` says the unit differs,
and `--refresh` writes the key and the flag with one restart. `--rate-limit-submissions` joins
`GW_REQUIRED_FLAGS`, so an image whose `--help` lacks it is refused: the testnet pin
`v0.18.0-adiri` has it, and a mainnet pin must be a release that has it. The default is not
load-tested (issue #83).

### setup-gateway v2.2.0 — the worker gateway, a public JSON-RPC front for transaction submissions (new)
`setup-gateway.sh` 2.2.0, with `lib/gateway.sh` 2.2.0 (`GATEWAY_VERSION`), is new. It runs
telcoin-network's worker gateway as `telcoin-gateway.service`: a transaction submission goes to
the worker of the node it fronts, and every other call is proxied to the `--redirect-queries` URL.

- `--enable`, `--status`, `--refresh` and `--remove`, each with `--json`, in the shape of
  `setup-alerts.sh`. Exit 0 done, 1 refused or rolled back, 2 older libraries, 3 a step failed
  after something changed.
- `--mode same-host` runs next to the node (not on mainnet; the node needs `--healthcheck`).
  `--mode standalone` runs on a host with no node, in front of a validator's private IPv4
  (`--upstream` and `--network`).
- `--front caddy` (the default) serves `https://<domain>/` through this host's Caddy. `--front
  none` listens on `0.0.0.0:8655` over plain HTTP, and no script opens that port.
- The unit runs the image by digest under Docker: host network, uid 1101, read-only, no
  capability, never pulled by the unit. An enable with unchanged inputs changes nothing, and a
  failure after the first write puts the previous unit back. It never stops, starts or restarts
  the node.
- devnet takes a digest from `ghcr.io/telcoin-association/tn-dev` (telcoin-network's unsigned
  builds), `ghcr.io/telcoin-association/tn-worker-gateway` (the release images) or
  `us-docker.pkg.dev/telcoin-network/tn-public/worker-gateway`. testnet and mainnet take only
  the pin in `lib/gateway.sh`: an image in `ghcr.io/telcoin-association/tn-worker-gateway`, as
  the `IMAGE_DIGEST-worker-gateway` of a signed telcoin-network release names it, recorded with
  that release. The testnet pin is the image of `v0.18.0-adiri`
  (`tn-worker-gateway@sha256:efed742a...`): `--enable` on testnet takes it and refuses any other
  `--image`. The mainnet pin is empty, and mainnet refuses the enable until a scripts release
  sets one.
- For maintainers: `tools/check-gateway-pin.sh` checks a set pin against its release's signed
  `SHA256SUMS-edge`, in the "release manifest" CI job and before the installer is published.

See [OPERATOR.md section 4.15](OPERATOR.md#415-worker-gateway). Full release note:
[CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### install-caddy v2.2.0 — the gateway site, rpc-advertise and rpc-unadvertise
- A third managed site, `tn-gateway`, serves the gateway's public hostname in front of its
  loopback listener: `POST` is proxied, the probe paths go to the probe listener, and a WebSocket
  upgrade or any other method gets 405. New phases `gateway-status`, `gateway-check-dns`,
  `gateway-enable` and `gateway-disable`; `gateway-enable` also runs on a host with a gateway and
  no node.
- `rpc-advertise` puts the gateway's `https://<host>/` (no WebSocket URL) into `node-info.yaml`
  with one guarded node restart and no Caddy change. It refuses unless `https://<host>/health`
  answers 200 from the node host. `rpc-unadvertise` clears the URL.
- For every operator: each Caddy writer now keeps the gateway site, and the hostname clash check
  and the teardown count three sites. `rpc-disable` leaves an advertisement made by
  `rpc-advertise` alone, and `rpc-enable` refuses while a gateway site or advertisement is present.

Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### firewall-setup v2.2.0 — --gateway-from, and source lists compared the way ufw stores them
- Fix for every operator: the cleanup of stale `--ssh-from` and `--p2p-from` sources compared
  spellings as text, while `ufw` stores `1.2.3.4/32` as `1.2.3.4` and a CIDR by its network
  address. Re-entering a source in another spelling, such as `1.2.3.4` after `1.2.3.4/32`,
  re-allowed its rule and then deleted it as stale; on the SSH list that could lock the operator
  out (reproduced on ufw 0.36.2). Sources are now compared in the form `ufw` stores them.
- `--gateway-from <list>|none`, with `--enable` or `--reset`, lets a gateway host reach the node's
  RPC and health ports. The list is stored as `GATEWAY_ALLOW_FROM` in `.node-meta` and applied
  again by every `--enable` and `--reset`. While the node is bound for a gateway
  (`GATEWAY_UPSTREAM`), `--reset`, `none` and a list that drops a bound host are refused.
- `--json --status` gains `gateway_from`, and the status screen and the expected rules show two
  rows per gateway source. A Caddyfile with the gateway site counts as a public edge, so 80 and
  443 survive a `--reset`. `--enable` works on a host with a gateway and no node.

Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### edit-config v2.2.0 — gateway_upstream for a gateway on another host
`edit-config.sh --set gateway_upstream=<IPv4>[,...]|off` binds the node's RPC and health listener
to every interface for the listed gateway hosts; `off` puts both binds back.

- Refused unless `ufw` is active, already admits those hosts (`firewall-setup.sh --gateway-from`)
  and admits nobody else to either port.
- Refused while the node is starting, stopping or waiting for its automatic restart, and on a node
  whose RPC is already public. A node that was stopped stays stopped.

Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### check-node v2.2.0 — worker gateway checks
- On a host with a gateway: the unit, the image, the three listeners, `/health`, the Caddy site,
  and in same-host mode the node's health listener. `/ready` is reported and is not an issue while
  the node is down. On a host with a gateway and no node, the node sections are skipped.
- On a validator bound for a gateway on another host: the `ufw` rules for each listed host, the
  RPC and health binds against `GATEWAY_UPSTREAM`, that no other source reaches either port, and
  the advertised RPC URL.

Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### remove-node v2.2.0 — the worker gateway goes before the node
- A gateway that serves a node on this host, or whose node this run removes, is removed before the
  node stops: its unit, its container and `/etc/telcoin/gateway`. The image stays, and the Caddy
  site is named, not removed.
- A gateway that runs on its own host stays, and so do the node leftovers next to it; the script
  points at `setup-gateway.sh --remove`.
- The scan for other installs no longer offers the gateway's unit and container as a stray
  install.

Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### update-scripts v2.2.0 — tracks the gateway files and the new release keys
- Tracks `setup-gateway.sh` and `lib/gateway.sh`. When an update changes either on a host with
  `telcoin-gateway.service`, it prints `The worker gateway script or its library changed. Render
  the gateway again on the host:` and the `setup-gateway.sh --refresh` command; it never runs it.
- The release keys change: `lib/release-keys/grantkee.asc` is grantkee's ed25519 key
  (`95A38484E1CBD31D773F6AF928FD56AD2F9FAE47`, replacing the RSA key
  `4E36D35A4AB61B589861D01AC7173F2377CA7573`), and `lib/release-keys/MavenRain.asc`
  (`32F886ADE9C3A88218E4B67CA0A69159FC76DBFD`) and `lib/release-keys/sstanfield.asc`
  (`9D72ECBEE3AA983FA8671DA511423DE08DDE052C`) are new and tracked. The files are copies of
  `keys/` in tn-release-signing, carried as the submodule `vendor/tn-release-signing` (at
  `172be74`) and checked by `tools/check-release-keys.sh`; `install.sh` embeds the same three
  keys. Any one of them may sign a release.
- A host on `scripts-v2.1.0` holds only the RSA key, so it refuses a `scripts-v2.2.0` signed only
  by the new keys (`The release manifest is not signed by a Telcoin release key`) and takes it by
  re-running the installer once.
- When it refuses a manifest that no installed key signed, or one signed by a key that has
  expired, the updater then prints the installer command (`Re-install the scripts with the
  verified installer, then run the updater again:` and the `curl ... | bash` line). A signature
  that does not match the manifest is a changed file, not a key problem, and gets no such hint.
  Nor does a revoked key: a host holds a revoked copy of a key only because a signed release
  shipped it, so a release signed by that key is a mistake or a compromised key in use, and the
  installer refuses it too. The first-run key bootstrap gets no hint either, since the installer
  embeds the same keys.

Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### lib/common.sh v2.2.0 — shared gateway names and checks, tn-p2p-allow-sync v0.1.2
- Pins `tn-p2p-allow-sync` v0.1.2 (`TN_P2P_ALLOW_TARBALL_SHA256`
  `1177ee11c48a5ff27a2de78fed8de8168360e4810ed23956cd169aa5cc0765d8`), v0.1.1's code signed with
  grantkee's new key; v0.1.1 is signed only by the retired RSA key. `--p2p-committee sync` and
  `on` install it on a validator that runs v0.1.1.
- The gateway's paths, unit and container names, default ports and Caddyfile fence
  (`TN_GATEWAY_*`), and the readers the other scripts use: the gateway's meta file, the
  `GATEWAY_ALLOW_FROM` list (`tn_gateway_from_list`), whether `ufw` holds both rules for each
  listed host (`tn_gateway_from_rules_ok`) and whether nobody else reaches the two ports
  (`tn_gateway_ports_private`).
- Sources `lib/gateway.sh` at its end when the file is present, as it does `lib/alerts.sh`.

Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).

### update-scripts v2.1.0 — OpenPGP-signed releases, release expiry and a read-only --check
`update-scripts.sh v2.1.0` installs `scripts-v2.1.0`, the first signed script release (serial 1).

- Releases are signed with OpenPGP: `MANIFEST.asc` holds detached signatures over `MANIFEST` by
  the release keys in `lib/release-keys/*.asc`, the keys that already sign node releases, and
  `gpgv` checks them with the status rules node releases use. At least `TN_SIG_THRESHOLD` keys
  (one) must sign; a bad, expired or revoked signature refuses. The updater needs `gpgv`, not
  `ssh-keygen`. `lib/allowed_signers` and `MANIFEST.sig` are retired.
- A host with no release key and no installed release takes the keys once from the release,
  each through its published `.sha256`, and requires them to match the verified `MANIFEST`.
- A host running update-scripts 2.0.0 from `main` (the retired SSH-signature flow, never tagged)
  stops with `Release scripts-v2.1.0 has no MANIFEST.sig; nothing was changed.` and needs the
  installer run once (`... | bash -s -- --yes`).

- `MANIFEST` can carry `date=YYYY-MM-DD` and `expires=YYYY-MM-DD` after `min_updater=`; each
  appears once at most and must be a real calendar date, or the manifest is malformed. Updaters
  and installers of 2.0.0 ignore both keys (#40).
- From the day `expires=` names (UTC), an update run warns `Script release <tag> expired on
  <date>; a newer signed release is overdue. Installing it anyway.` and installs it: expiry asks
  for a newer release, it revokes nothing. install.sh prints the same warning.
- New `bash ~/telcoin-node-scripts/update-scripts.sh --check` reports the installed and the newest
  signed release (tag, serial, release date, expiry), a pending update and an expired release. It
  needs no root, asks nothing and installs nothing. Exit status 0 when current and fresh, 1 when
  an update is pending or a release has expired, 2 when a release is missing, cannot be fetched or
  does not verify, or the updater would refuse it.
- Tracks `setup-alerts.sh`, `lib/alerts.sh` and `lib/tn-heartbeat.sh`. When an update changes the
  runner or its library on a host with private alerts installed, it prints `The heartbeat runner
  or its library changed. Reinstall them on the host:` and the `setup-alerts.sh --refresh`
  command; it never runs that itself (#60).
- After an install that changed `firewall-setup.sh` or `lib/common.sh` on a host with the P2P committee allowlist's timer, it prints `sudo bash <tree>/firewall-setup.sh --p2p-committee sync`, which rewrites the units and installs the tool the new scripts pin; it never runs it.

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### setup-alerts v2.1.0 — private alerts on every network (new)
`setup-alerts.sh` 2.1.0, with `lib/alerts.sh` 2.1.0 (`ALERTS_VERSION`) and the runner
`lib/tn-heartbeat.sh` 2.1.0 (`HEARTBEAT_VERSION`), is new. It works on every network, mainnet
included, and is not a testnet add-on: the Association is not involved (#60).

- `telcoin-heartbeat.timer` runs `/usr/local/libexec/telcoin/tn-heartbeat` every 60 s by default,
  as a dynamic user that cannot read the data directory or the passphrase. Each run checks the node
  unit, the local RPC and its chain ID, the consensus header, the node mode and, when the node
  serves one, the health endpoint, then pushes up or down with the reason to up to five targets:
  Uptime Kuma push URLs, healthchecks.io ping URLs or JSON webhooks.
- A push carries the status and the reason (node mode, block, epoch); a webhook also carries the
  label, the network, the time and whether the status changed. The URLs stay in
  `/etc/telcoin/alerts/targets` (root 0600), reach the runner as a systemd credential and curl
  through `-K`, and are shown as `kind@host` only.
- An enable sends a test heartbeat and starts the timer only when a target accepts it; a change of
  targets puts the old list back when none does. Enable, change, test, refresh and disable take
  the update lock, make the host baseline again after a change and never restart the node.
- `--json` with one of `--status`, `--enable`, `--test`, `--refresh`, `--disable`; the targets come
  from `--targets-stdin`, `TN_ALERT_TARGETS` or `--target kind=url` (which warns). On a node whose
  alerts are on, `--interval`, `--stall-after`, `--inactive-after` and `--label` given with
  `--enable` or `--refresh` replace the stored values, so changing them needs no disable. Exit 0
  done, 1 nothing changed (`.node-meta` included), 2 a library gap, 3 a step failed after a
  change.

See [Private alerts](#private-alerts-every-network) and
[OPERATOR.md section 4.14](OPERATOR.md#414-private-alerts). Full release note:
[CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### lib/common.sh v2.1.0 — mainnet switch, release floor everywhere, epoch-length margins, host baseline
- `readonly TN_MAINNET_ENABLED=0` gates mainnet (`tn_mainnet_enabled`). While it is 0 the network
  menu loops on "Mainnet has not launched yet." and a `--json` setup on mainnet is refused before
  anything changes; the release that pins the mainnet chain configs flips it (#45). That release
  also sets `MAINNET_BOOTSTRAP_SERVERS_SHA256`, `MAINNET_TRUSTED_NODES_SHA256`,
  `MAINNET_COMMITTEE_PEERS_SHA256` (#105), `MIN_SOURCE_VERSION_MAINNET` and the worker-gateway
  pin in `lib/gateway.sh`; `ui/test_mainnet_flag.py` fails when the flag is 1 and any is empty (#93).
- `tn_ref_min_check`, the release floor, now runs on update and image-change paths too (#51).
- Each network has its own image package (#46): `TN_MAINNET_IMAGE_REPO` is
  `ghcr.io/telcoin-association/tn-mainnet` (tags `vX.Y.Z`), `TN_TESTNET_IMAGE_REPO`
  `ghcr.io/telcoin-association/tn-testnet` (tags `vX.Y.Z-adiri`), and devnet pulls by digest from
  the legacy repository or `ghcr.io/telcoin-association/tn-dev` (`TN_DEV_IMAGE_REPO`). The old
  single package (`TN_GHCR_LEGACY_IMAGE_REPO`) never held a release: on testnet and devnet it is
  recognised for a running container only, mainnet never accepts it, and every new pull refuses
  it (`tn_docker_pull_repo_ok`). A signed
  release's `IMAGE_DIGEST` must name the network's package (on mainnet exactly `tn-mainnet`).
- On mainnet a Docker image is named by its release tag. A digest given alone is taken only when
  `.node-meta` records it as the image of a mainnet release this node installed, since only the
  signed release names a mainnet release image (#46).
- `tn_docker_image_network_ok` checks a pulled image's `Build Features:` line against the network
  before anything uses it: none on mainnet, `adiri` on testnet (`faucet` allowed); devnet is not
  checked.
- `tn_wait_restart_window` derives the margin (epoch length / 72, held to 300-900 s) and the
  settle time (epoch length / 240, held to 90-300 s) from the epoch length; mainnet and testnet
  (6-hour epochs) keep 300 and 90, and so does the blind wait, which derives them from the
  network's epoch constant (`MAINNET_EPOCH_DURATION`, `TESTNET_EPOCH_DURATION`). From lib/common.sh v2.2.11, a derived or default margin
  also gets the 180 s stop-and-start allowance (480 s on a 6-hour epoch). A value you set is used as given, and a `TN_EPOCH_WAIT_MAX` you set is kept and warned about
  when it is shorter than margin + settle + two polls (#49).
- `check_internet` probes the chosen network's public RPC, not adiri's on every network (#47).
- New host baseline functions (`tn_host_baseline_install`, the refresh, the status lines in
  `tn_host_audit`) (#43).
- `tn_keytool_has` counts a wrapper that fails (busybox `setpriv`, a docker error) as a probe that
  could not run, not as "not listed" (#32).
- The setup prompts call the ingest token the hub's token from the Association, and the systemd
  floor messages say that Ubuntu 24.04 ships 255 (#34).
- Sources `lib/alerts.sh` at its end, after the observability library, when the file is present
  (#60).
- New `tn_network_config_render DATA_DIR MODE TRUSTED_FILE COMMITTEE_FILE` writes the node admission settings (`admission`, `trusted_nodes`, `committee_peers`) into the data dir's `network-config` as the service user, replacing the three top-level entries in place rather than appending them.
  `tn_node_supports_admission` is the release gate; its floor `MIN_ADMISSION_VERSION` is 0.17.0 and waits for the node team to confirm it.
- The signed-release fetch serves a second repository: `tn_p2p_allow_install` installs the pinned `tn-p2p-allow-sync` release (`TN_P2P_ALLOW_VERSION`, `TN_P2P_ALLOW_TARBALL_SHA256`) as `/usr/local/libexec/telcoin/tn-p2p-allow-sync`, checked against `lib/release-keys` like a node release; the node path's results are unchanged.
  The tarball pin is set to that release's sha256; without a pin the install refuses.
- An unsigned-release exception, on testnet only, removed again with `v0.17.1-adiri`:
  `v0.17.0-adiri` (`TN_UNSIGNED_RELEASE_TAG`, `tn_release_unsigned_ok`) is the last Adiri release
  cut without the signed pipeline, as an annotated tag and a registry image with no GitHub
  release. A source build of it takes the unsigned tag with a log line instead of the warning,
  and a bad signature on it still refuses. Its Docker image (`--release-tag`, `--docker-image`,
  an update ref, and the newest-release pick when it is the newest release) is the digest the
  registry serves, from the testnet package and then the legacy repository, and no signed release
  is asked for. A release install has no exception, since no tarball is published; mainnet,
  devnet and every other tag are unchanged.

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### telcoin-ui v2.1.0 — P2P sources, the P2P new-flow limit, status link per network
- The firewall card's enable form takes "P2P sources" beside "SSH sources" (at most 16 addresses
  or CIDRs of /8 or narrower). The card shows the kept list and a "P2P new-flow limit" row, with
  "(not restored at boot)" when it would not come back after a reboot (#41).
- A source error names its list (`SSH sources: ...`, `P2P sources: ...`); a list that is not text
  is refused.
- The Network tab links the status page of the node's network: testnet has one; mainnet, devnet
  and an unknown network show no link (#47).
- The helper takes `firewall-enable [<ssh-sources>|-] [<p2p-sources>]` and refuses mainnet setups
  while the library says mainnet is not enabled (#45). The sudoers file is unchanged.
- The wizard's Docker image field names the network's package
  (`ghcr.io/telcoin-association/tn-mainnet@sha256:...` or `.../tn-testnet@sha256:...`); the old
  single package is refused there and never offered as the newest image, and the helper's
  `setup-keygen` checks the image with the same pull rule as setup-node (#46).
- `ui/telcoin-ui.service` has `LimitCORE=0`.
- The firewall card has a read-only "P2P committee allowlist" row from `p2p_committee`, and the P2P sources row and the limit's reason say when the committee allowlist replaces them; no helper subcommand, sudoers line or `HELPER_API` change.

Run the `sudo bash ui/install-ui.sh --update` that update-scripts prints. Full release note:
[CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### install-ui v2.1.0 — sudoers comment
The comment in the sudoers file it writes names no testnet tag (#47). The rules are unchanged.

### lib/observability.sh v2.1.0 — ingest token in a file, TLS 1.3, push URL overrides
`lib/observability.sh` (testnet add-on, used by setup-observability.sh):

- The hub ingest token lives in `/etc/telcoin/alloy/ingest-token` (root:telcoin-alloy 0640), never
  in `telcoin-alloy.env`, the unit, a command line or Alloy's environment. Native Alloy reads it
  with `LoadCredential=`; the Docker sidecar gets a read-only bind mount and `--group-add`. Both
  units carry `LimitCORE=0` (#35).
- `observability/config.alloy` reads the token with `bearer_token_file` and pins TLS 1.3 with the
  push URL's host as the server name.
- A host still on the env-file token moves to the file at the next enable, partial disable or
  token rotation; the status warns until then.
- A push URL given with `--push-url` / `--metrics-push-url` is recorded with
  `OBS_PUSH_URL_SOURCE=override` (`OBS_METRICS_PUSH_URL_SOURCE=override`) and kept;
  `--push-url default` drops it. Without an override the URL follows the release default, and an
  env file written by 2.0.x counts as the default.
- A full disable shreds the token file. The native unit's `InaccessiblePaths=` names
  `/etc/telcoin/bls-passphrase.cred`.

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### setup-node v2.1.0 — --host-baseline, mainnet refusals, network-keyed checks
- New `--host-baseline` installs `auditd` and `aide` (no recommended packages), loads audit
  watches on the node keys, `/etc/telcoin` and the unit, and makes an AIDE baseline of the node's
  files (`/etc/aide/telcoin-node.conf`, `/var/lib/aide/telcoin-node.db`). On an installed node the
  flag alone makes the baseline and changes nothing else. A failure is a warning, and a failed run
  leaves no rules, config or marker behind (#43).
- `--json --network mainnet` is refused while mainnet is not enabled (#45).
- On mainnet a `--docker-image` digest, or one typed at the prompt, is taken only for a mainnet
  release this node recorded: `on mainnet give the release tag with --release-tag, so the image
  comes from the signed release` (#46). The image examples on mainnet show
  `ghcr.io/telcoin-association/tn-mainnet`.
- The Docker preflight checks the pulled image's build features against the network and stops
  before a container starts or `.node-meta` is written (interactive and `--json`).
- The connectivity check probes the chosen network's public RPC and runs after the network is
  selected (#47).
- On every network it asks `Set up private alerts once the node is running?`. A yes records
  `ENABLE_ALERTS=pending`, and when the node runs at the end of setup it starts
  `setup-alerts.sh --enable`; a node that is not running yet keeps them pending. A re-run keeps a
  live `true` or `pending`, and the summary says `Private alerts: on` or `Private alerts: pending.
  To finish: sudo bash setup-alerts.sh` (#60).
- New `--admission open|grace|closed` and `--trusted-nodes <file>` write the node's connection admission settings into `network-config`, with `committee_peers` from the installed bootstrap peers map.
  The trusted nodes map is installed as `/etc/telcoin/trusted-nodes.yaml` (root 0644), and `.node-meta` records `ADMISSION_MODE` and `TRUSTED_NODES_FILE`, which a finalize and an interactive re-run read back.
  A release below 0.17.0 is refused (see [Node admission settings](#node-admission-settings)).

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### update-node v2.1.0 — release floor on every prepare, baseline refresh, storage floor by network
- The storage migration floor is per network: `STORAGE_MIGRATION_FLOOR_TESTNET` is 0.16.0 (and
  0.17.0, below), and mainnet and devnet have none, so no update there is one-way and a downgrade there is never
  refused for the storage reason (`"storage_downgrade":false`).
- `v0.17.0-adiri` is a one-way storage migration on testnet (MDBX to tndb, the MDBX files deleted):
  `STORAGE_MIGRATION_FLOOR_TESTNET` lists the floors `0.16.0 0.17.0`, and an update that crosses
  either is one-way, so `v0.16.0-adiri` to `v0.17.0-adiri` gets the warning, the snapshot question,
  the 600-second check and no automatic rollback, and `--check` reports `"storage_migration":true`.
  A downgrade below either floor is refused for the storage reason. Mainnet and devnet still have
  no floor.
- The Docker prepare paths (interactive and `--json`) check the pulled image's build features
  against the network and stop before anything is prepared.
- Every prepare path (source, release, Docker; interactive and `--json`) refuses a target below
  the network's oldest supported release before anything is fetched (#51), and on mainnet a
  digest alone only for a mainnet release this node recorded (#46).
- After each verified apply on a host with `HOST_BASELINE=true` it makes the AIDE baseline again;
  a failure is a warning (#43).
- `--help` says the restart margin follows the epoch length (#49).
- The post-update check is unchanged: a node still catching up when the vote window ends keeps the
  new release and a `--json` apply ends `"ok":true` with `"voting":false`;
  `TN_UPDATE_VOTE_ROLLBACK=1` fails the check instead. The docs now describe that case (#33).

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### edit-config v2.1.0 — keytool verify before a passphrase write, floor on image changes
- The passphrase change, `--reseal` and `--migrate-credential` check the passphrase with
  `keytool verify` before the first write, on a node release that lists it (telcoin-network
  #1730). None does yet, so today the run logs `keytool verify is not in this release; skipped`. A
  passphrase that does not open the key stops the action with nothing changed (#32).
- The Docker image change (menu and `--set docker_image=`) applies the release floor, and on
  mainnet asks for a mainnet release tag (#46, #51). After the pull it checks the image's build
  features against the network and leaves the image unchanged on a refusal.
- On a host with `HOST_BASELINE=true` it makes the baseline again after a restart that came back,
  the menu's "Restart node", and a passphrase action that went through (#43).
- New `--set admission=open|grace|closed` and `--set trusted_nodes=<path>|none`, and menu items 11 (Admission mode) and 12 (Trusted nodes); Refresh chain configs, Restart node and Exit move to 13, 14 and 15.
  A trusted nodes map has its shape checked before it is installed, and an edit that writes `network-config` is watched for `TN_EDIT_VERIFY_TIMEOUT` seconds (default 60) after its restart and rolled back when the node does not stay up.
  A menu edit whose restart does not come back is put back as with `--set`, and an edit that changes only `.node-meta` does not restart the node (see [Node admission settings](#node-admission-settings)).
- With P2P committee mode on, an edit of `node.env` or the bootstrap peers, the chain-config refresh and the menu's Restart node resync the allowlist (`firewall-setup.sh --p2p-committee sync`) once the node came back from the restart; a failed sync is a warning.

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### install-caddy v2.1.0 — baseline refresh after an RPC change
After an rpc-enable or rpc-disable that went through, a host with `HOST_BASELINE=true` makes the
AIDE baseline again (#43). The dashboard site writes nothing the baseline covers.

### check-node v2.1.0 — the network's own RPC, the script release block
- The comparison RPC is the public RPC of the node's network. When the network is unknown and no
  `--network-rpc` is given, the comparison is skipped (`Network RPC:  none (network unknown; give
  --network-rpc URL to compare)`) instead of made against adiri (#47).
- New `Checking the script release...` block: the installed release, its age and its expiry. An
  expired release or a missing record is a warning that names the command to run; it never counts
  as a health issue (#40).
- `--audit` shows the host baseline lines (#43), and the observability status shows the ingest
  token file (#35).
- New private alerts check: the `setup-alerts.sh` status, with each of its issues counted (the
  timer not running while the alerts are on, a stale last run, every push failed, a targets file
  not 0600 root, a runner of another version than the scripts' copy, an `alerts.env` out of step with
  the node). Without the alerts library it is skipped, and named as skipped, only on a host that
  has the alerts. The ownership check covers the runner and `/etc/telcoin/alerts` (#60).
- With P2P committee mode on, a new check reports a missing tool or table (a failure), a table set dormant by hand, which enforces nothing until a sync wakes it (a failure), a stale allowlist (no good sync for 2 epochs), and at once a failed last sync (its reason and since when), a failed last run of `telcoin-p2p-allow-sync.service`, the stale reasons that need the operator and `epoch-regressed`, which clears by itself once the node is back at the applied epoch; also current committee addresses the table lacks (at most five named), record mismatches, and a config that no longer matches the node (see [P2P committee allowlist](#p2p-committee-allowlist)). Only the failures count as health issues; its warnings, the at-once ones included, do not.

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### firewall-setup v2.1.0 — P2P new-flow limit, the update lock on every apply
- With P2P open to every source on a host with a node, every enable path and "Manage node ports"
  load the nftables table `inet tn_p2p`: at most 20 packets of new, not yet answered P2P flows per
  minute from one IPv4 address or IPv6 /64, after a burst of 40. Answered flows are never limited,
  and ufw still decides every other packet. `TN_P2P_NEW_FLOW_RATE` and `TN_P2P_NEW_FLOW_BURST`
  override the numbers for one run (#41).
- `/etc/telcoin/p2p-limit.nft` and `telcoin-p2p-limit.service` load the table again at boot. A
  limit that already matches is not rewritten. With a P2P source list, or without `nft`, there is
  no table (a warning when `nft` is missing).
- Every enable path and "Manage node ports" take the update lock.
- The status screen and `--json --status` (`p2p_new_flow_limit`) report the limit. The health-port
  block shows on testnet and devnet only (#47).
- A change that went through makes the host baseline again (#43).
- New `--p2p-committee on|off|sync|status`, the [P2P committee allowlist](#p2p-committee-allowlist) for validators: the nftables table `inet tn_p2p_allow` lets only the sources of the node's admission snapshot, the bootstrap floor and `P2P_ALLOW_FROM` reach the P2P ports, kept in step every 5 minutes by the signed `tn-p2p-allow-sync` tool through `telcoin-p2p-allow-sync.timer`.
  Committee mode removes the new-flow limit, `off` is the kill switch back to the earlier P2P rules, `P2P_COMMITTEE` in `.node-meta` records the mode, and `--json --status` ends with a `p2p_committee` object.

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### setup-vpn v2.1.0 — baseline refresh
On a host with `HOST_BASELINE=true`, an enable, a `--sync-keys` that grants or revokes maintainer
root, and a `--disable` make the AIDE baseline again (#43).

### remove-node v2.1.0 — baseline, P2P limit and token teardown; the decommissioning note
- With the last node unit it removes the host baseline (rules, AIDE config and databases, marker;
  the packages stay) and the P2P new-flow limit (unit, boot copy, table). While another node unit
  remains, both stay whole for it, in the menu and with `--json` (#41, #43).
- It shreds the Alloy ingest token file with the add-ons (#35).
- The shred note adds that decommissioning a validator host means destroying or crypto-erasing
  its disk and deleting every snapshot and image of it (#32).
- It also offers to remove containers that run an image of the ghcr.io packages: `tn-mainnet`,
  `tn-testnet`, `tn-dev` and the old single package (#46).
- It removes private alerts (timer, service, runner and state; the targets file shredded) before
  it stops the node, in the menu, with `--json` and when it finishes an interrupted removal, and
  leaves them with a chain-data wipe. It then prints `Pause or delete this node's monitor: a push
  monitor alerts on silence.` (#60).
- With the last node unit it also removes the P2P committee allowlist: its three units, the table `inet tn_p2p_allow`, the tool and `/var/lib/telcoin-p2p-allow`, without running `firewall-setup.sh` or the tool; the table and the state dir go under the tool's lock, as with `off`.

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### setup-observability v2.1.0 — --rotate-token, the token file
- New `--rotate-token` (menu entry 8; Exit is now 9) replaces the ingest token and restarts Alloy
  only, never the node; when Alloy does not stay up it puts the old files back and exits 1. Pipe
  the token in: `printf '%s\n' "$NEW_TOKEN" | sudo bash setup-observability.sh --rotate-token
  --token-stdin` (#35).
- After update-scripts, run it once with the same token to move the token out of
  `telcoin-alloy.env` into `/etc/telcoin/alloy/ingest-token` (lib/observability.sh v2.1.0).
- TERM, INT and HUP remove an interrupted token write and release the update lock.
- A change that went through makes the host baseline again; the token file stays out of it (#43).

Full release note: [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

### lib/common v2.0.1 — devnet Docker images by digest
Devnet can run as a Docker install. `TN_DEVNET_IMAGE_REPO` is the legacy Artifact Registry
repository `us-docker.pkg.dev/telcoin-network/tn-public/adiri`, and `TN_DEVNET_IMAGE_REPOS` also
takes `ghcr.io/telcoin-association/telcoin-network` (retired in 2.1.0: that package never held a
release, and devnet now takes `tn-dev`). A devnet image is named by digest only.
Devnet tags end in `-devnet` (`v0.2.0-devnet`), but devnet has no signed releases, so no devnet
tag resolves to an image and no newest-release pick runs there. When no network is given,
`tn_docker_image_allowed` takes the host's from `_tn_guard_network`, which reads
`NETWORK=devnet` in `.node-meta`; `tn_detect_network` still returns 1 on devnet. Testnet and
mainnet behave as before, except that `tn_docker_repo_ok` now refuses a repository string
containing whitespace and refusal messages mention the devnet grammar. The full entry is in
[CHANGELOG.md](CHANGELOG.md).

### setup-node v2.0.1 — devnet Docker installs
On devnet, `--install-method docker` needs `--docker-image <repository>@sha256:<digest>`.
`--release-tag`, source builds and release installs are refused there before anything on the
host changes, since devnet has no signed release to install. `--install-method existing` still
works.

### update-node v2.0.1 — devnet image changes
`--json --ref <repository>@sha256:<digest>` finds a devnet host through `NETWORK=devnet` in
`.node-meta`, so a devnet Docker node can change its image by digest:
`update-node.sh --json --prepare --ref <repository>@sha256:<digest>`, then
`update-node.sh --json --apply --yes`, or
`edit-config.sh --set docker_image=<repository>@sha256:<digest>`.
The interactive update picker offers no digest, and `--check` does not find a newer image on
devnet: `latest_docker_ref` goes through `detect_network`, and devnet has no release feed. After
the restart an apply checks the chain id against devnet's (32285). A devnet tag is refused, and
the registry is never asked for devnet tags. Source and release updates are still refused on
devnet.

### edit-config v2.0.1 — devnet image changes
`--set docker_image=<repository>@sha256:<digest>` and the Docker image menu work on a devnet
host (`NETWORK=devnet` in `.node-meta`), by digest only. The menu asks for a digest there, not
a release tag.

### telcoin-ui v2.0.1 — devnet tag and repository rules in step with lib/common
The server's copies of the release tag rule and the image repositories match lib/common 2.0.1.
The UI still refuses devnet, and it never looks up a newest release or image for it.

### update-scripts v2.0.0 — signed script releases, all-or-nothing install
> Retired: `scripts-v2.0.0` was never tagged, and the SSH-signature scheme this entry describes
> (`MANIFEST.sig`, `lib/allowed_signers`, `ssh-keygen -Y verify`) never signed a release. The
> first signed release is `scripts-v2.1.0`, signed with OpenPGP (see update-scripts v2.1.0
> above). The rest of this entry is kept as history.

`update-scripts.sh v2.0.0` installs the first signed script release, `scripts-v2.0.0`, which
moves every operator script to 2.0.0 (entries below). From this release on the updater reads
`RELEASE` on main (tag and date), fetches `MANIFEST` and `MANIFEST.sig` from that `scripts-v*`
tag and verifies them with
`ssh-keygen -Y verify -f lib/allowed_signers -I release@telcoin.org -n tn-node-scripts`.

- It refuses a malformed manifest, a serial lower than the installed one, and the same serial
  with different content. When the manifest's `min_updater` is newer than the running
  updater, it prints the installer one-liner and changes nothing.
- It stages every changed file and checks it (the manifest hash, the `.sha256` sidecar when
  one is published, `bash -n`) before it installs any, then installs all of them or none and
  removes files the release no longer ships. A release that ships a new updater runs that
  verified copy from the staging directory, and it installs everything in one pass.
- The installed release is recorded in `MANIFEST` and `MANIFEST.sig` in the scripts
  directory.
- It no longer redeploys the Node Manager UI. When UI files changed it prints
  `sudo bash ui/install-ui.sh --update` for you to run.
- It takes no option besides `--help`; any other argument exits 2.

A host on update-scripts 1.1.72 or older runs its old updater once: that run takes
update-scripts 2.0.0 through the old sidecar channel (hashes from main, unsigned) and
relaunches it, and the new updater fetches `lib/allowed_signers` once through its sidecar,
then installs the rest from the signed manifest. install.sh is now pinned to one tag and
carries the signer list; the copy on main names the latest release. Install with
`curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | bash`. The steps that
follow the update on an existing testnet node are in
[Before you update](CHANGELOG/scripts-v2.0.0.md#before-you-update); the full release note is
[CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### lib/common v2.0.0 — root-owned layout, credential passphrase, signed releases, committee check
The library every script sources. Scripts 2.0.0 refuse to run on an older copy and say
"run update-scripts.sh".

- Root-write primitives: root-owned files are written through a temp file and a rename, backed
  up to `/var/backups/telcoin` (root 0700) with a recorded sha256, and restored only when the
  hash matches. The node binary is installed root-owned in root-owned directories, and its
  path is resolved one link at a time.
- `tn_migrate_ownership` moves a host set up by an older release to the root-owned layout:
  install and config trees root's, the log dir root:telcoin-log, the start script to
  `/usr/local/libexec/telcoin/tn-start` (`tn-start-docker` for Docker). It prints what it
  changed, stops on a symlink, a special file or an unexpected owner, never restarts the node,
  and refuses a mainnet host ("must be installed fresh").
- Writers render `/etc/telcoin/node.env` (root 0644: the two listener multiaddrs and
  `TN_RPC_ADDR`), the start script and the unit from `.node-meta`. The unit is sandboxed and
  loads the BLS passphrase as a systemd credential, which the start script feeds to the node
  on stdin.
- The passphrase is kept as `/etc/telcoin/bls-passphrase.cred`, encrypted with
  `systemd-creds` (`host+tpm2` with a TPM, else `host`; systemd 250 or later). Below systemd
  250, on testnet and devnet only, it stays in the root-only `/etc/telcoin/bls-passphrase`. Mainnet needs
  systemd 255 (Ubuntu 24.04). The old TPM-unseal method is gone.
- The committee check (`tn_committee_down_guard`) refuses a stop when the members already down
  plus this node would halt consensus. A node whose mode cannot be read is counted as voting
  unless `tn_info` on the node proves it authored nothing in the latest commit. When it cannot
  count them it refuses on a mainnet node that may be staked, and warns and goes ahead on
  testnet.
- Releases are verified with `gpgv` against `lib/release-keys/*.asc`: a good signature by a
  listed key is required; BADSIG by any key, EXPKEYSIG, REVKEYSIG and EXPSIG refuse; a
  further signature by a key that is not shipped (NO_PUBKEY, or ERRSIG for a missing key)
  is a warning naming its key id. With no key file every release download is refused. The
  first key ships: `lib/release-keys/grantkee.asc`. Release tags are `vX.Y.Z-adiri` on testnet and `vX.Y.Z` on mainnet.
- Testnet also takes the release candidate `vX.Y.Z-adiri-rcN`, only when it is named; mainnet
  takes finals only. A newest-release pick never takes one (`tn_release_tag_final`).
  `tn_release_tag_key` orders rc1 < rc2 < the final of the same version < any rc of a higher
  version, and replaces `sort -V` over release tags.
- Docker images run by digest. `ghcr.io/telcoin-association/telcoin-network` (retired in 2.1.0,
  which gives each network its own package) was the image repository of testnet and mainnet; testnet also
  takes the legacy `us-docker.pkg.dev/telcoin-network/tn-public/adiri`. Calls to ghcr.io send
  its anonymous pull token (asked for even for a public package), and a ghcr.io that gives
  none counts as unreadable.
- The newest release of a network comes from the GitHub Releases API (drafts skipped,
  pre-releases counted on testnet only, finals only), and its image from the release's signed
  `IMAGE_DIGEST`. On testnet only, while the network has no release on GitHub or the API cannot
  be read, the newest final tag of the legacy repository is taken by its registry digest, then
  `DEFAULT_DOCKER_IMAGE`, each with a warning. `DEFAULT_DOCKER_IMAGE` is `v0.16.0-adiri` by
  digest:
  `us-docker.pkg.dev/telcoin-network/tn-public/adiri@sha256:b905b0982e87d5ca608e2f29192d0c5582793ae0043630074cddb9be1162ffea`.
- Chain configs are checked against pinned sha256 values (`TESTNET_CHAIN_CONFIGS_TAG`
  `v0.16.0-adiri`; the testnet `committee.yaml` pin also takes the file of `v0.18.0-adiri`,
  which lists no bootstrap servers); the mainnet pins are not set yet, so mainnet installs are refused until
  they are, and a mainnet Docker install or image change is refused before anything on the
  host changes.
- A `.node-meta` key set more than once is refused instead of read from its first line.
- Testnet accepts release images from either repository in `TN_TESTNET_IMAGE_REPOS`, mainnet
  from ghcr.io only; devnet has no repository yet. Release staging directories are swept at exit and by the next
  locked run, and the required-helper lists include the release helpers.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### lib/fallback v1.1.0 — a duplicated DATA_DIR is refused
`_tn_meta_get` refuses a `.node-meta` key set more than once (a warning on stderr, rc 2)
instead of reading its first line, and `tn_resolve_data_dir` prints nothing and returns 2
when `DATA_DIR` is duplicated, so no script acts on a guessed data dir. Remove the extra line
and run the script again.

### telcoin-ui v2.0.0 — per-install token, local-only API, helper API 3
The Node Manager UI now needs a per-install token on every API call. The token lives in
`/etc/telcoin-ui/token` (root:telcoin-ui 0640); `open-ui.sh` reads it over SSH and opens
`http://127.0.0.1:8080/#t=<token>`, so use the new `open-ui.sh` from this release.

- The server answers only on a local Host (421 otherwise) and same-origin requests (403).
  Writes are POST with JSON only, 401 without the token; bodies are capped at 64 KiB, changes
  at 30 a minute, and live log streams at 8. Responses carry security headers.
- Secrets reach the scripts on stdin only, and log streams cut every spelling of a secret.
- The helper checks every argument against a pattern and records each call, refused ones
  included, in the root-only `/var/log/telcoin-ui/audit.log`. `HELPER_API` and
  `HELPER_API_REQUIRED` are 3: the server needs the helper's new subcommands for `node.env`,
  the journal, the committee check and the logrotate seed.
- The setup wizard refuses when a node unit or `.node-meta` already exists and holds the
  dashboard password to 16 bytes. It installs a signed release, a source build of a release
  tag, or Docker (a release tag or a digest; `latest` refused). The Docker default comes from
  the library's newest-image pick, never a release candidate; images from both testnet
  repositories are accepted, and so is a release candidate tag typed on testnet. On mainnet
  it defaults to the signed release and journal logging and offers `--allow-no-tpm` only
  without a TPM2; the Mainnet card stays disabled until the mainnet release. Public `/api/nodes` and `/api/system`
  no longer return operator-only fields.
- New actions: migrate the passphrase to the encrypted credential and re-seal it (Config tab),
  the host audit and enabling the firewall with an SSH source list (System tab), and the
  public-RPC exposure summary before you confirm.
- Updates take release tags only; the update panel reports a refused downgrade, a node that is
  not voting after the update, and a moved release tag.
- The helper refuses an action, with a pointer to update-scripts.sh, when the engine copy is
  too old for it.

update-scripts no longer redeploys the UI: after it updates the UI files, run the
`sudo bash ui/install-ui.sh --update` it prints. Full release note:
[CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### install-ui v2.0.0 — root-owned app and hashed venv, token rotation
- Installs the app in `/opt/telcoin-ui` and its Python packages in the venv
  `/opt/telcoin-ui-venv`, both root-owned, from the hashed `ui/requirements.txt`
  (`--require-hashes`; flask 3.1.3, werkzeug 3.1.9). The service account cannot change
  either.
- Creates the per-install token on first install; `--rotate-token` replaces it and closes
  every open session.
- Checks the sudoers file with `visudo` before installing it.
- Checks the checkout before it reads the library: no symlinks, nothing writable by other
  users, owned by root, the operator who ran sudo or a member of the `sudo` or `adm` group,
  never by `telcoin`, `telcoin-ui`, `tn-build` or `telcoin-alloy`. A `su -` root shell
  installs from a checkout owned by root or a `sudo`/`adm` member.
- The UI unit gets `TasksMax=256`, `MemoryMax=512M` and `CPUQuota=50%`; updates and setup
  started from the UI run in their own `systemd-run --scope`, outside those limits.

Run `sudo bash ui/install-ui.sh --update` after update-scripts prints it. Full release note:
[CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### observability v2.0.0 — Alloy under its own account, node logs in their own dir
`lib/observability.sh` (testnet add-on, used by setup-observability.sh):

- Push URLs are empty off testnet and devnet, even with an override.
- Native Alloy runs as the `telcoin-alloy` account (log access through the `telcoin-log`
  group) in a sandbox that cannot see `/var/lib/telcoin`, the data dir or the passphrase
  files; `config.alloy` is root:telcoin-alloy 0640.
- An Alloy tarball install needs a matching `SHA256SUMS` line, and the Grafana apt key is
  pinned by fingerprint.
- The node's JSON logs go to `/var/log/telcoin/node/telcoin-network-logs/` (`NODE_LOG_DIR`,
  service account:telcoin-log 2750, setgid), because `/var/log/telcoin` is now root's. Enabling
  moves an older `--log.file.directory` and rewrites the unit, and the ownership move (any 2.0.0
  script's first run) and update-node 2.0.0 move it too.
- The health check is refused while ufw is missing or inactive.
- Each node restart runs the committee check, then the epoch wait; `TN_ALLOW_QUORUM_RISK=1`
  overrides the check.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### testnet add-ons v1.1.0 — maintainer overlay range and the KEYS file
`lib/testnet-addons.env` adds `TN_OVERLAY_ADMIN_CIDR`, the maintainer overlay range: the only
overlay source the firewall's overlay SSH rule and the VPN sshd drop-in admit. The bundle
gains `lib/wgvpn/peers/ssh/KEYS`, the list of maintainer key fingerprints setup-vpn.sh reads
(see setup-vpn v2.0.0). The vendored `wg-node-bootstrap.sh` gains the `WG_NODE_SUDOERS` guard,
so setup-vpn.sh writes the tnadmin sudo rule itself.

### setup-node v2.0.0 — root-owned install, credential passphrase, signed releases, Docker by digest
- Lays the host out root-owned and records `OWNERSHIP_LAYOUT=2`: `/opt/telcoin` and
  `/etc/telcoin` root 0755, `.node-meta` root 0600, `node.env` root 0644, the start script
  `/usr/local/libexec/telcoin/tn-start` (or `tn-start-docker`) root 0755, the data dir the
  service account's 0700, `/var/log/telcoin` root:telcoin-log 0750.
- No longer forces the service account to UID 1101; an existing 1101 account is accepted only
  with a nologin or false shell and no admin group.
- BLS passphrase: `--passphrase-stdin` reads it from standard input (one line, no echo), and
  `TN_BLS_PASSPHRASE` leaves setup's environment on its first line. Empty, multi-line or
  whitespace-padded passphrases are refused on every network; mainnet needs 16 bytes. It is
  stored as the encrypted credential `/etc/telcoin/bls-passphrase.cred` (systemd 250 or
  later; below that, on testnet and devnet only, in the root-only `/etc/telcoin/bls-passphrase`)
  and fed to the node on stdin. Mainnet takes the credential only, needs systemd 255
  (Ubuntu 24.04), and needs `--allow-no-tpm` on a host without a TPM2. `--bind-pcrs` binds it
  to TPM PCRs; `--passphrase-method tpm` is refused.
- New `--install-method release` installs a signed release (`SHA256SUMS` checked with `gpgv`
  against `lib/release-keys/`, then the tarball, `IMAGE_DIGEST` and chain-config hashes;
  x86_64 only). New `--release-tag` (`--build-ref` is the older name) takes `vX.Y.Z-adiri` on
  testnet (or a release candidate `vX.Y.Z-adiri-rcN`) or `vX.Y.Z` on mainnet; branches,
  commits and `latest` are refused.
- Source builds run as the `tn-build` account with a pinned rustup and Rust 1.94; root only
  installs the result. A tag with a bad signature is refused; on mainnet the tag must be signed
  by a release key, and on testnet an unsigned tag builds with a warning. `--allow-dirty` (testnet, interactive) discards local changes in
  `/opt/telcoin-source`.
- Docker comes from Docker's apt repository after a key fingerprint check (no
  `get.docker.com`), with `live-restore` merged into `/etc/docker/daemon.json`. The image runs
  by digest; `--docker-image` must be `<repository>@sha256:<digest>`.
- Chain configs must match their pinned sha256 before they are copied, and must be readable
  by the service account.
- New `--log-target journal|file` (journal by default on mainnet, capped at 4G); new
  `--allow-quorum-risk`; new `--audit` prints the host's hardening summary.
- A node with public RPC gets RPC limit flags and `--http.api eth,net,web3,tn`.
- A re-run over a running node restarts it after the epoch wait and the committee check. A
  mainnet install is refused while the VPN, observability or Caddy add-ons are present.
- `--json`: accepts `--network mainnet`; keygen and finalize refuse an existing node unit;
  finalize refuses flags that differ from what keygen recorded and an empty listener
  multiaddr; TERM, INT and HUP end the run with 143, 130 and 129.
- Source builds stop every `tn-build` process after each build command and pass it no open
  file descriptors; staging directories are named by the run's PID and removed at exit.
- Images come from `ghcr.io/telcoin-association/telcoin-network` (retired in 2.1.0 for the
  per-network packages), and on testnet also from
  the legacy `us-docker.pkg.dev/telcoin-network/tn-public/adiri`. Without an image flag setup
  takes the newest final release on GitHub by its signed `IMAGE_DIGEST` (on testnet, while there
  is none, the legacy repository's newest final tag, then `DEFAULT_DOCKER_IMAGE`). A mainnet
  Docker install is refused before anything changes until a mainnet release can be verified,
  and devnet has no repository; the pulled digest is checked; an empty `daemon.json` counts as `{}`
  and anything but one JSON object stops setup.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### update-node v2.0.0 — release tags only, verified releases, vote check after apply
- Takes release tags only (`vX.Y.Z-adiri` on testnet, or a release candidate
  `vX.Y.Z-adiri-rcN` when named; `vX.Y.Z` on mainnet). A source tag with
  a bad signature, or one that moved on origin, is refused (on mainnet it must be signed by a
  release key), and the build runs as `tn-build`. Release installs download and verify the
  signed release; Docker installs pull the release image by digest and check the digest after
  the pull.
- Refuses downgrades (`--allow-downgrade` on testnet, interactive only) and a binary that
  changed between prepare and apply. A release candidate is older than its final and newer
  than the rc before it. `--check` adds `"tag_moved"`; its `latest_ref` is the newest final
  release on GitHub for release and Docker installs (on testnet, while there is none or GitHub
  cannot be read, a Docker install takes the registries' newest final tag) and the newest final tag on origin for
  source installs, never a release candidate. `update_available` is true only when that release
  is newer than the running one in release order.
- After the restart it checks that the node follows its chain and that a node that voted
  before the update votes again within `TN_UPDATE_VOTE_TIMEOUT` seconds (600). A node still
  catching up when the window ends keeps the new release (warning, `"voting":false` in the
  `--json` done; `TN_UPDATE_VOTE_ROLLBACK=1` rolls back instead); a dead unit or RPC rolls back.
- Once a one-way update has started the new release, the unit, start script and `node.env`
  stay as apply wrote them: a failed check leaves them, and so does a later `--discard` (its
  `--json` done carries `"storage_migration":true`).
- Apply renders the start script, `node.env` and the unit again from `.node-meta`, so Docker
  hosts take the new start script and unit here; hand edits outside the node line are not
  kept. On an observability host it moves `--log.file.directory` to `/var/log/telcoin/node`.
- The committee check runs before the stop; `--allow-quorum-risk` overrides it.
- The pending update and backups are root 0600, and every rollback checks the backup's hash.
- The first root run on an older host moves it to the root-owned layout under the update
  lock. A mainnet host on the old layout is refused ("must be installed fresh").
- A unit that still holds the BLS passphrase, runs the node command inline or uses the old
  TPM method is refused until `sudo bash edit-config.sh --migrate-credential` has run.
- When a run ends with the node stopped, it says so and how to start it.
- The source picker offers release tags only. The Docker tag menu lists the final tags of the
  network's repositories (both on testnet); a release candidate is taken when typed. A digest-only Docker image takes its release tag
  from `.node-meta` when the recorded digest matches; when the running release is not
  recorded, the downgrade check warns instead of refusing.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### edit-config v2.0.0 — passphrase to an encrypted credential, edits without perl or sed
- New `--migrate-credential` moves the BLS passphrase into the encrypted credential
  `/etc/telcoin/bls-passphrase.cred` and shreds the old copies; it also moves a unit that holds
  the passphrase, runs the node or docker command inline, or uses the old TPM method. Run it
  at a time you choose (systemd 250 or later); the restart waits for the epoch window, and
  `--no-epoch-wait` skips it. Until it has run, such a node refuses every other edit.
- New `--reseal` encrypts the credential again for the host's current TPM and PCR state, with
  `--allow-no-tpm` and `--bind-pcrs <list>|none`.
- Listener addresses live in `/etc/telcoin/node.env`; an older install is moved to the current
  start script, unit and `node.env`, with backups, before an edit that needs them. A `--set`
  listener must keep its advertised UDP port.
- No value reaches perl or sed: verbosity renders the start script again, and RPC bind and
  metrics go through the launch-line editor. A rewrite of the whole start script drops hand
  edits outside the node line.
- Public RPC bind (0.0.0.0) adds the public RPC limits and is refused on mainnet; the
  "disabled" option is gone. Metrics bind to 127.0.0.1 unless a root operator passes
  `--allow-public-metrics` outside `--json`. `--json` caps verbosity at `-vvv`.
- The Docker image is a release tag (resolved to its digest) or
  `<repository>@sha256:<digest>`; `latest` is refused, and the digest is checked after the pull.
  On mainnet the change is refused until a mainnet release can be verified.
- Every restart and stop runs the committee check (`--allow-quorum-risk` overrides it), and a
  refused restart puts the menu edit back.
- The first root run on an older host moves it to the root-owned layout; a mainnet host on the
  old layout is refused ("must be installed fresh").

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### install-caddy v2.0.0 — pinned apt key, admin socket, 16-character dashboard password
- Caddy's apt key is pinned by fingerprint. The admin API listens on
  `/run/caddy/admin.sock` (0600) through the drop-in
  `/etc/systemd/system/caddy.service.d/tn-admin.conf`; the first apply after the switch
  restarts Caddy.
- `/etc/caddy/Caddyfile` is root:caddy 0640; `Caddyfile.bak.<ts>` (5 kept) and
  `Caddyfile.tn-orig` are root 0600.
- The dashboard password needs at least 16 characters; `--password-stdin` reads it from
  stdin, and `TN_CADDY_PASSWORD` is still read and unset at once. The dashboard site sends
  security headers and caps request bodies at 64 KB (an older dashboard gets them when it is
  enabled again).
- The dashboard and public RPC are refused on a mainnet node that is a staked validator, whose
  stake cannot be read, or that has no `VALIDATOR_ADDRESS`; Caddy is refused when the network
  cannot be told.
- rpc-enable shows what it exposes and asks; `--json` sends it as a `warn` event, and a run
  without a terminal needs `--yes`.
- Each node restart runs the committee check, then the epoch wait, and a refusal puts
  `node-info.yaml` and the `--ws` edit back. Node edits run as the service account.
- The first root run on an older host moves it to the root-owned layout.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### check-node v2.0.0 — key, lock, ownership, passphrase delivery and sandbox checks; --audit
New checks: a cleartext `bls.key` without `bls.kw` (a failure) or beside it (a warning); the
update lock's directory, owner, mode 0600 and holder; the ownership layout (the old layout
warns on testnet and fails on mainnet, layout 2 is checked against its owner and mode table);
how the passphrase reaches the node, read from the unit and the start script; the unit
sandbox, the Docker container hardening and the unit's exposure score; and, on mainnet, the
testnet health monitor. New `--audit` audits only the host's node security settings and exits
1 on any warning. With an older library, check-node says once which checks it skipped. Full
release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### firewall-setup v2.0.0 — SSH and P2P source lists, rules restored on any failure
- New `--ssh-from CIDR[,CIDR]|FILE` and `--p2p-from CIDR[,CIDR]|FILE` (stored as
  `SSH_ALLOW_FROM` and `P2P_ALLOW_FROM`); `--ssh-anywhere` and `--p2p-anywhere` drop a stored
  list. On mainnet, enabling needs an SSH source list or `--ssh-anywhere`. On a Google Cloud
  VM the IAP range is kept in the SSH sources.
- Every input is checked before a rule changes; the ufw rule files are saved first, allows go
  in before the default deny, and the firewall is enabled last. A failed step or a TERM, INT or
  HUP puts the saved rules back. Exit status 0 done, 1 refused, 2 failed and restored, 3
  restore failed.
- Sources with leading-zero octets or masks shorter than /8 are refused, and a replaced list
  removes the old sources' rules.
- The health-port and overlay-SSH rules are testnet and devnet only and are deleted elsewhere;
  the health port is never open to everyone.
- SSH hardening goes into `/etc/ssh/sshd_config.d/00-telcoin-hardening.conf`.
- P2P ports are also read from `/etc/telcoin/node.env`.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### setup-vpn v2.0.0 — revocable maintainer keys, recovery commands instead of full root
- Maintainer keys come from `lib/wgvpn/peers/ssh/KEYS` (one `<name> SHA256:<fingerprint>`
  line each). A `# revoked:` line removes a key at the next `--sync-keys` or self-heal after
  update-scripts; `/etc/wgvpn/tnadmin.revoked` is a local deny list.
- Keys live in `/etc/wgvpn/tnadmin.keys` and `/etc/wgvpn/tnadmin.authorized_keys`, and the
  sshd drop-in admits `tnadmin` only from the maintainer overlay range.
- `tnadmin` gets a fixed list of recovery commands through sudo (checked with `visudo`),
  written before the WireGuard bootstrap runs. Full root needs `--grant-maintainer-root`;
  `--revoke-maintainer-root` takes it back. Existing hosts lose `NOPASSWD:ALL` at the next
  sync or self-heal.
- Self-heal runs from the root-owned `/usr/local/sbin/tn-vpn-selfheal`.
- `--status` and `--disable` work on any network; enable, `--sync-keys` and `--apply-firewall`
  are testnet only. Enable refuses a symlinked `~tnadmin` or `.ssh`.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### remove-node v2.0.0 — takes the update lock, shreds secrets, finishes an interrupted removal
- Takes the update lock, and a second run finishes a removal that stopped part way.
- Shreds the passphrase credential and file, unit and passphrase backups, and the node keys
  when the chain data goes (as the service account, before that account is removed). Shred is
  best effort on SSDs and copy-on-write disks, and the run says so.
- Removes the files 2.0.0 adds: the libexec start scripts, `node.env`, `/var/backups/telcoin`,
  logrotate and drop-in files, `/var/lib/telcoin-staging`, and the `tn-build` account and
  `/var/lib/tn-build`; `/run/telcoin` stays until reboot: it holds the update lock. Asks
  before removing the `telcoin-log` group when the service account is kept.
- Also removes the VPN self-heal units and key files, the overlay SSH rules and the
  `telcoin-alloy` account with the testnet add-ons, and the UI venv, token and state with the
  UI; the UI audit log in `/var/log/telcoin-ui` stays.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### migrate-node-naming v2.0.0 — update lock, committee check, new start script path
- Holds the update lock from the confirmation to the end; runs the committee check, then waits
  for the restart window, right before it stops the legacy node. New `--allow-quorum-risk`
  overrides the check.
- Writes the start script `/usr/local/libexec/telcoin/tn-start` (`tn-start-docker` for
  Docker) and the unit through the library writers; backups go to `/var/backups/telcoin`.
- Moves a passphrase the legacy unit holds into the credential and shreds the old copies, and
  migrates units that run the node binary inline. A TPM-sealed install is refused until
  `edit-config.sh --migrate-credential` has run.
- Removes the legacy unit and wrapper only after the new unit is verified; a signal before
  that rolls back. A duplicated `DATA_DIR`, `RPC_PORT`, `INSTALL_METHOD` or
  `HOST_SERVICE_GROUP` stops the run.
- Moved files keep their owners until the next update-node.sh or edit-config.sh run moves
  the host to the root-owned layout.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### prepare-stake v2.0.0 — passphrase on stdin, root-owned layout
`--rotate-address` hands the BLS passphrase to the keytool on stdin instead of its
environment. It takes the update lock after the passphrase and moves an older host to the
root-owned layout before it changes anything (a mainnet host on the old layout exits 3, "must
be installed fresh"). It requires `node-info.yaml` to be a regular file owned by the service
account, and edits and backs it up as that account. A duplicated `NETWORK`,
`VALIDATOR_ADDRESS`, `HOST_SERVICE_*`, `DATA_DIR` or `RPC_PORT` exits 1. It still never sends
a transaction and never reads, asks for or prints a private key. Full release note:
[CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### setup-observability v2.0.0 — token on stdin, update lock, committee check
- New `--token-stdin` reads the ingest token from one line of stdin; `--token` still works and
  warns that the token shows on the command line.
- The menu session holds the update lock, and a write first moves an older host to the
  root-owned layout.
- Each node restart runs the committee check, then the epoch wait (`TN_ALLOW_QUORUM_RISK=1`
  overrides the check).
- A duplicated `.node-meta` key stops the run, and an older library stops it before any
  change.
- Alloy runs as its own `telcoin-alloy` account, the node's JSON logs move to
  `/var/log/telcoin/node/`, and the health check needs ufw active (observability v2.0.0).
- Turning off logs or metrics alone keeps `config.alloy` readable by Alloy and pointed at
  the node logs, and an Alloy that fails to restart or stay up is reported, not ignored.

Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

### update-scripts v1.1.72 — ships update-node v1.2.1 for v0.16.0-adiri
`update-scripts.sh v1.1.72` carries update-node v1.2.1, lib/common v1.6.1 and telcoin-ui
v1.9.1 (entries below), with refreshed `.sha256` sidecars. Run it before you update a node to
`v0.16.0-adiri`: update-node v1.2.0 and older do not know that this update is one-way, and
they roll a slow first start back to a binary or image that can no longer open the data dir.
On a node with the Node Manager UI, the updater redeploys the UI, which also refreshes the
UI's copy of `update-node.sh` in `/opt/telcoin-ui-update/`. v1.1.71 added a maintainer SSH key
to the testnet add-ons bundle (add-ons 1.0.1) and had no entry of its own.

### update-node v1.2.1 — one-way storage migration for v0.16.0-adiri
The first start of `v0.16.0-adiri` migrates the consensus store in
`<data dir>/consensus-db/epochs` to a new format, and older releases cannot open it afterwards.
Putting the old binary or image back is therefore no rollback, and that is what v1.2.0 did when
the first start was slow. An apply from a release older than `v0.16.0-adiri` to `v0.16.0-adiri`
or newer, or to a branch, commit or digest, is now one-way:

- Before it stops the node, it warns that the update is one-way. When the free space under
  `consensus-db/epochs` is less than twice the largest `epoch-N` directory, it warns about the
  disk too; the disk check never blocks. An interactive run then asks whether you have a
  snapshot of the data dir. Answering no cancels the apply and keeps the prepared update.
- The health window is 600 seconds instead of 45, because the first start migrates before the
  node answers. A numeric `TN_UPDATE_VERIFY_TIMEOUT` still wins; unset or non-numeric gives 600
  on a one-way update and 45 otherwise.
- A failed health or identity check never rolls back, and an interactive run does not offer to.
  The node is left on the new release and is not stopped, because it may still be migrating.
  The prepared update is cleared, and the version marker keeps the old release until a verified
  apply. The error names the journal to watch and the way back: stop the node, restore the data
  dir from the pre-update snapshot, copy back the binary, start wrapper or launch file from the
  backup it names, and start the node.
- In `--json` mode that failure ends with an `error` event and then one `done` event with
  `"ok":false`, `"rolled_back":false` and `"storage_migration":true`. `--check` adds a
  `storage_migration` boolean, true when updating from the running release to `latest_ref` is
  one-way. `--json --prepare` sends the one-way warning as a `warn` event before its `done`, so
  the Node Manager UI shows it before you press Apply.
- The running release comes from the image tag on Docker installs and from
  `/opt/telcoin/telcoin-network.version` on source installs, not from the source checkout,
  which a prepare moves. A running release that cannot be read counts as older, so the update
  is treated as one-way.

An update that does not cross into `v0.16.0-adiri` (from `v0.16.0-adiri` to a later release,
for example) keeps the 45-second window and the rollback, and its `done` event has no
`storage_migration` field. `--help` describes one-way updates and `TN_UPDATE_VERIFY_TIMEOUT`.

### lib/common v1.6.1 — default image v0.16.0-adiri
`DEFAULT_DOCKER_IMAGE`, the image setup falls back to when the registry cannot be reached, is
now `us-docker.pkg.dev/telcoin-network/tn-public/adiri:v0.16.0-adiri`. Comments that named the
current release now name `v0.16.0-adiri`: it pins the same tn-contracts commit (10cc12b7) as
`v0.15.0-adiri`, and it rejects `--observer`. Nothing else changes.

### telcoin-ui v1.9.1 — fallback image v0.16.0-adiri
The fallback image (used when the registry cannot be reached) and the image placeholders in
the setup wizard and the Update tab name `v0.16.0-adiri`. The version bump makes
`update-scripts.sh` redeploy the UI, which installs update-node v1.2.1 as the UI's update
engine, so an update started from the UI gets the one-way handling. The one-way warning shows
in the progress pane when you prepare; the status card does not show `storage_migration` yet.

### testnet baseline → v0.16.0-adiri
adiri testnet moves to `v0.16.0-adiri`, built from telcoin-network commit `d72cc2bc`. The image
is `us-docker.pkg.dev/telcoin-network/tn-public/adiri:v0.16.0-adiri` (linux/amd64 only, index
digest `sha256:b905b0982e87d5ca608e2f29192d0c5582793ae0043630074cddb9be1162ffea`). lib/common
v1.6.1 and telcoin-ui v1.9.1 point the defaults at it. `MIN_SOURCE_VERSION_TESTNET` stays at
0.13.0, and the system contracts are unchanged (tn-contracts 10cc12b7, as in `v0.15.0-adiri`).

**The first start migrates the consensus store one way.** Each epoch pack the node opens is
rewritten in the v2 format, with `migrated legacy pack to v2 on open` in the log once per
epoch. Older epochs migrate later, while the node runs, each with a `pre-v2 (legacy) epoch
pack; migrating it to v2` warning. `v0.15.0-adiri` cannot open a migrated data dir; it stops
with `invalid version (should be 0)`. Snapshot the data dir while the node is stopped, before
the first start of `v0.16.0-adiri`: going back means restoring that snapshot, not swapping the
binary or image. Run `update-scripts.sh` first so update-node v1.2.1 handles the apply.

No new fork is armed. The `fork schedule (adiri)` line at startup gains
`subsecond_timestamp_fork_epoch=4294967295`, which never arrives, and the six existing fork
epochs are unchanged. `telcoin --version` still prints 0.1.0; only its `Commit SHA:` line
differs. Other changes an operator can see:

- `--observer` is now an argument error: the node exits with status 2 and
  `unexpected argument '--observer'`. update-node removes the flag when it updates to
  `v0.15.0-adiri` or later, and check-node warns while a launch file still passes it.
- The node locks `<data dir>/telcoin.pid`. A second node process on the same data dir stops
  with `another telcoin process (pid N) holds the lock on this data directory`.
- The advertised addresses in `node-info.yaml` must name a concrete IP with a nonzero UDP port
  over QUIC v1. A wildcard address such as `0.0.0.0`, a multicast address or port 0 is refused.
- The health port (`--healthcheck`, 43174 with the testnet health monitor) also answers
  `GET /health/network`: 200 once the primary and every worker have peers, 503 before that.
- With no `--http.api` or `--ws.api`, or with `all`, the node serves eth, net, web3, rpc and
  tn. An explicit list now serves only what it names, so a list without `tn` drops the `tn_*`
  methods that check-node, update-node's health check and the Node Manager UI call. The scripts
  pass neither flag.

### update-scripts v1.1.70 — integrity check fails closed; runs under macOS bash 3.2
`update-scripts.sh v1.1.70` carries the entries below, down to lib/observability v1.0.2,
and fetches the new `prepare-stake.sh`.

The SHA-256 check now fails closed. A file whose `.sha256` sidecar is missing, empty or
unreadable is not installed (`FAILED (no checksum published -- not installed)`); v1.1.69
skipped the check when no sidecar came back. When the updater replaces itself, it checks the
new copy against `update-scripts.sh.sha256` before it relaunches, and keeps running the
current version when the check fails. `lib/common.sh` and `lib/fallback.sh` are installed
together or not at all, since they only work as a matching pair. The summary counts files
that failed verification apart from files that could not be downloaded, and the run exits 1
when any file failed. A partial download of a version header no longer aborts the run, and
only scripts are made executable.

The updater now runs under macOS `/bin/bash` 3.2. `check_versions` declared its update list
with `declare -ga` and two version maps with `declare -gA`; bash 3.2 has no `declare -g`, so
v1.1.69 exited with `declare: -g: invalid option` right after the connectivity check. The
list is a top-level array now, and the two maps, which nothing read, are gone. The
`source lib/fallback.sh` at the top is guarded, so a lone copy of the updater still starts.
A failing `clear` (no usable terminal) no longer ends the run. Linux output is unchanged.

The updater used to ignore its arguments, so `update-scripts.sh --help` ran a real update
check and, on a terminal, offered to install everything with Enter meaning yes. `-h` and
`--help` now print the usage (what it compares, where it fetches from, the sidecar and pair
rules, the exit statuses) and exit 0 without contacting GitHub; any other argument is refused
with exit status 2. An interrupted run (Ctrl-C or a dropped SSH session) removes the files it
had downloaded but not installed, and a checksum that cannot be downloaded for the updater
itself is reported as a network error instead of a missing checksum.

Not updater-tracked, but part of the same release: `install.sh` installs `prepare-stake.sh`,
ends with a link to the operator runbook, and no longer stops when a script is missing from
the download.

### telcoin-ui v1.9.0 — helper API 2, public RPC in the setup wizard, validator view from the network
The server calls the privileged helper without the old `observer|validator` argument and
asks it for its API version (`helper-version`, cached for a minute). The helper (API 2) finds
the node the way `lib/fallback.sh` does: unit `telcoin`, then `telcoin-validator`, then
`telcoin-observer`; the unified `.node-meta`, then the legacy role directories; the meta's
`DATA_DIR`. Its engine calls carry no role flag, setup calls `setup-node.sh` directly with
`--rpc-domain` from `TN_SETUP_RPC_DOMAIN` and never sends `--rpc-public`, and tracing
registers the node as `telcoin`. `rpc-enable <host> [<ip>|-] [<dashboard-host>]` passes
`--move-dashboard-to` and refuses a dashboard host equal to the RPC host. The sudoers lines
for the old role-argument call form are gone, so this bundle needs the install-ui v1.4.0
whitelist, which `update-scripts.sh` installs with it; a UI updated without re-running the
installer shows a "helper outdated" banner. `config-set` accepts `metrics=off` and the new
edit-config fields `bootstrap_peers`, `state_export` and `allow_private_forward_targets`, with
identical patterns in the helper and the server.

The validator view is decided from the network. The server asks the network's public RPC for
the node's `getValidator` record first (at most two endpoints, three seconds each, and only
one whose `eth_chainId` matches the node's chain), then the node itself once it is synced,
then the last answer saved in `/opt/telcoin-ui/node-role.json` for the same execution
address; with none of these the node shows as a full node. A newly staked validator therefore
opens in the validator view during its initial sync. `/api/nodes` reports how the view was
decided as `role_source` (`network`, `local`, `cached` or `default`), `role_checked_at` and
`role_address`, and the helper check as `helper`, on the SSH-tunnel path only. `NODE_TYPE` in
`.node-meta`, the legacy unit names and an external container's `node-info.yaml` no longer
pick the view, and a legacy install shown as a validator keeps its own data and config paths.
The `getValidator` reply is decoded strictly (seven words, each within its Solidity type,
status 0 to 5 or the retired 6); only the no-ConsensusNFT revert counts as no record, and any
other error counts as no answer. For a synced node, `/api/validator` adds the epoch's start
and end with the server's clock (`epoch_started_at`, `epoch_duration`, `epoch_ends_at`,
`now`), `earliest_seat_epoch` for an activated validator, and `seat_epoch`, the first of the
current and next two epochs whose committee includes the node.

The setup wizard offers public RPC. Choosing Public asks for the hostname, suggests the
node's own name, checks it with the strict hostname rule and checks DNS against the public IP
the wizard uses; a DNS mismatch is a warning, because `setup-node.sh` checks again before it
enables public RPC. The review step shows the choice, the request carries the hostname as
`rpc_domain`, a refused request shows the server's message where the operator clicked, and
the completion card reads the public RPC status after finalize. On the System tab, the RPC
card shows what `node-info.yaml` advertises over HTTPS and WebSocket and whether the WebSocket
port listens, warns when only HTTPS is advertised or the port is closed, says when the
advertised name differs from the one Caddy serves, offers to withdraw an advertisement Caddy
no longer serves, and offers a refresh (a Caddy reload) for a block written by install-caddy
v1.3.0 or older. Its hostname field suggests the node's own name, and typing the dashboard's
hostname offers to move the dashboard to `dashboard.<name>` in the same step; the dashboard
card warns when its hostname is the RPC hostname. The firewall card lists node ports beyond its
three toggles, read-only, from firewall-setup v1.6.0's `p2p_ports`. On the validator view, the
Current Epoch tile of a synced node counts down to the epoch boundary, corrected for a browser
clock that differs from the server's, and shows the activation epoch, the earliest committee
seat and the seated epoch. Banners say when the helper is outdated or answers a newer API than
the page expects, and when the validator view comes from a cached or unknown answer.

Dashboard, public RPC and move-to hostnames follow one strict rule in the page, the server and
the helper: two or more labels of letters, digits and inner hyphens, labels up to 63
characters, at most 253 in all, not an IPv4 address. A bad name gets a 400 that says what is
wrong before anything runs. Setup sends the public RPC hostname as `TN_SETUP_RPC_DOMAIN` and no
longer sets `TN_SETUP_RPC_PUBLIC` or `TN_SETUP_INSTANCE`; public RPC without a hostname is
refused. `/api/rpc/enable` takes `move_dashboard_to`, and `/api/rpc/status` adds `meta_domain`
and passes the advertised and WebSocket fields through. Status and DNS-check replies are read
from the last JSON line, so a warning printed before it no longer hides the result. Every
action stream captures stderr, turns stray output into log lines, sends exactly one `done`
(made up from the exit code when the script sends none, after an `error` line with the stderr
tail when it failed) and then `closed`, and stops cleanly when the browser goes away. The page
reads every stream the same way, and the update and config-save streams no longer use
EventSource, whose automatic reconnect could run the action a second time. Update and
source-build refs that start with `-` are refused. CPU counts are physical cores, shown as
"8 (16 threads)". The testnet comparison endpoint is `https://rpc.adiri.tel`, the unused
`wss://` list is gone, and trace lookups follow the helper's `telcoin` service name. Copy
buttons use one delegated listener instead of inline handlers. Tests:
`ui/test_server_contract.py`, `ui/test_server_chain.py`, `ui/tests/helper_test.sh`.

The role check never waits on a public RPC endpoint inside a request. The network's answer is
kept in memory and refreshed by one background thread, each endpoint's chain ID is remembered
for an hour, and an endpoint that fails is backed off for 5 minutes, doubling to 30. A changed
stake status therefore reaches the view about half a minute later than a blocking probe would
show it, and the dashboard stays responsive when the public RPC is slow or unreachable.

### install-ui v1.4.0 — sudoers whitelist checked first and installed last
The installer builds the new sudoers whitelist under a dotted name in `/etc/sudoers.d` (sudo
ignores it), checks it with `visudo -c`, and renames it over `/etc/sudoers.d/telcoin-ui` only
after the helper, the engine copies, the UI files, the logrotate seed and the unit are
installed. If Flask cannot be installed, a source file is missing, the helper does not parse
or visudo rejects the whitelist, it stops before anything of the UI changes; a failure after
the helper step leaves the old whitelist, which the new helper still serves. Before, the
installer wrote the live drop-in first and deleted it when visudo rejected it. The whitelist adds `helper-version` and the
no-argument forms of the node subcommands, drops the `observer|validator` forms (telcoin-ui
v1.9.0 no longer sends them), keeps `TN_SETUP_RPC_DOMAIN` across sudo and drops
`TN_SETUP_RPC_PUBLIC` and `TN_SETUP_INSTANCE`. The engine copies in `/opt/telcoin-ui-update/`
no longer include the deprecated `setup-observer.sh` and `setup-validator.sh`, and copies left
by earlier versions are removed. The start and enable prompts are read only from a terminal,
default to yes and lowercase with `tr` (bash 3.2 safe), and the sudoers comment no longer runs
`telcoin.service` as a command on every install.

### prepare-stake v1.0.0 — check a node before staking, print the stake and activate commands
New script. `sudo bash prepare-stake.sh` checks that the network RPC serves this node's chain,
reads the validator address from `node-info.yaml`, and checks the governance whitelist
(ConsensusNFT), the validator status, the stake amount the registry asks for now, the
address's TEL balance against the stake plus gas, and the `stake()` calldata the node's own
keytool exports. It then simulates `stake()` from the address with `eth_estimateGas`; a revert
is named (InvalidProofOfPossession, DuplicateBLSPubkey, InvalidStakeAmount, InvalidStatus, a
paused registry and more) together with what to do. It warns when the local node trails the
network by more than 50 blocks, and prints the exact `cast send` commands for `stake()` and
`activate()` with the network RPC, plus the epoch arithmetic: `activate()` mined in epoch E
makes the validator active at E+1, with its earliest committee seat at E+3. No private key is
read, asked for or printed, and nothing is sent. `--rotate-address <0xNEW>` re-signs the proof
of possession for another address with the same BLS key, keeps a backup of `node-info.yaml`,
records the address in `.node-meta` and restarts the node; it is refused once either address
has staked or while an update is running, and a failed re-sign puts `node-info.yaml` back.
`--json` prints one JSON object with every value the run read. Exit codes: 0 ready or nothing
to do, 1 usage or environment, 2 RPC or on-chain state unreadable, 3 not ready or refused,
4 rotation rolled back, and 130, 143 or 129 when Ctrl-C, SIGTERM or SIGHUP interrupts a run. A
rotation interrupted while signing waits for keytool and puts `node-info.yaml` back; one
interrupted after the re-signed file passed its checks prints how to finish. The signing note
names `--ledger`, `--trezor`, `--account <name>` and `--interactive`, and warns against
`--private-key`. See [Prepare to stake](#prepare-to-stake).

`--rotate-address` asks for the BLS passphrase before it takes the update lock, so a prompt
nobody answers never holds up `update-node.sh`, `edit-config.sh` or `install-caddy.sh`.

### setup-node v1.3.0 — input checks before root, release floor, finalize reads keygen's choices, bootstrap peers and state export
setup-node now needs lib/common v1.6.0 and says so when the library is older ("Run
update-scripts.sh and try again"), as an error event in `--json` mode. `--json` runs check
every input before `check_root`: a flag with no value, an unknown phase, network or install
method, a malformed `--rpc-http`, `--rpc-ws`, `--public-rpc-url`, `--public-ws-url` or
`--docker-image`, and on testnet a `--build-ref` or image tag older than v0.13.0-adiri each
stop the run with an `error` event and one `done` that carries the reason. A ref that is not a
release tag (`main`, a commit, an image digest) warns and goes on. Interactive setup applies
the same floor to the ref picked or typed for a source build and to the Docker image typed at
the prompt. Failures later in setup now carry their message in the `done` event too, every
`--json` run ends with exactly one `done` (a run without root says so), and unknown arguments
are reported on stderr instead of being ignored. Every answer and flag that reaches the start
wrapper or `.node-meta` is validated: prompts for ports, directories, the image, the binary
path, the execution address and the P2P addresses ask again until the answer is valid, bad
flags fail before root with the flag named, a `--json` keygen without `--address`, the four
multiaddr flags or `TN_BLS_PASSPHRASE` stops before root (no source build first), and the
region label is reduced to letters, digits, `_` and `-`, at most 32 characters.

A URL flag on a private address or name (loopback, RFC 1918, `.local`, `.internal`) warns that
wallets on the internet cannot reach it; an invalid `--public-ip` is ignored with a warning.
`--binary-path PATH` names the binary of an `--install-method existing` install. Keygen records
the install method and the Docker image or binary in `.node-meta`, and finalize reads them back
when its flags leave them out, so a UI install whose image was picked automatically at keygen
finalizes with that image instead of failing while it writes the start wrapper. `.node-meta` is
now updated one key at a time: keys that other scripts keep there survive a re-run, and the old
`NODE_TYPE` hint is removed. Finalize's `done` event adds `operator_guide` and `public_rpc`. The
closing summary shows the P2P ports `node-info.yaml` advertises, lists every one in the
firewall reminder, and links the operator runbook.

New node flags. `--bootstrap-peers FILE` gives the node a YAML or JSON map of the peers to dial
at start, keyed by BLS public key, in place of the genesis bootstrap servers. The file must be
a regular file of at most 64 KiB that other users can read: the map does not stay private,
since the installed copy is world-readable and the check runs it through the node binary's
command line. Setup checks the file before it touches the box, checks the map with the
installed release's own parser (a rejected map is reported with the parser's reason and
without quoting the map), installs it as `/etc/telcoin/bootstrap-peers.yaml` and has the start
wrapper pass `--bootstrap-peers "$(cat /etc/telcoin/bootstrap-peers.yaml)"`, so the host reads
the file at each start. `--enable-state-export` exports each epoch's execution state, and
`--state-export-keep N` keeps only the newest N exports; on its own it turns state export on
and says so. Setup asks the installed release whether it has each flag given and stops, before
any key is made, when it does not (`--enable-state-export` arrived in v0.13.0-adiri, the other
two in v0.15.0-adiri). The choices are recorded in `.node-meta` as `BOOTSTRAP_PEERS_FILE` and
`STATE_EXPORT` (`off`, `unlimited` or a number), and a `--json` finalize reads them back when
its flags leave them out. `-h` / `--help` prints the usage.

### edit-config v1.3.0 — bootstrap peers, state export and private forward targets; epoch-aware restarts; update lock
Three new settings, in the menu (items 8 to 10; Refresh chain configs, Restart node and Exit
move to 11, 12 and 13) and in `--set`. `bootstrap_peers=<path>` installs a YAML or JSON map of
peers keyed by BLS public key as `/etc/telcoin/bootstrap-peers.yaml`, after the installed node
binary has parsed it, and the start wrapper passes it with `--bootstrap-peers "$(cat …)"` at
each start; `none` removes both. It needs v0.15.0-adiri and a start wrapper: a node started
straight from its systemd unit is refused, because systemd cannot run the `$(cat …)`. It takes
only a file its group and other users can already read, because the installed copy is
world-readable and the check shows the map on the node binary's command line.
`state_export=off|unlimited|N` sets `--enable-state-export` and, for `N`,
`--state-export-keep N`, each only when the installed release lists the flag.
`allow_private_forward_targets=true|false` edits that key in `parameters.yaml`; `true` is
refused on testnet and mainnet and when the genesis chain ID cannot be read, and `false` changes
nothing when the key is absent. `--set metrics=` now adds the flag when it is missing, and
`metrics=off` removes it.

Before any restart of a node that votes in the current committee, edit-config waits for the
epoch boundary when it is within five minutes (at most 30 minutes), like update-node;
`--no-epoch-wait` or `TN_SKIP_EPOCH_WAIT=1` skips it and a rollback restart never waits. Every
edit takes the update lock and is refused while update-node.sh is applying an update. `--set`
without `--json` runs the same edit, restart and health check with readable output, and an edit
that changes nothing no longer restarts the node. A launch file with more than one node command
is refused instead of being half edited. In `--json` mode stdout is JSON only and every run
ends with one `done`, including runs that stop on a bad argument, a missing root, or the lock;
`--set` with no value used to loop forever. The rollback after a failed restart now restores
`parameters.yaml` and the peers file too. Refresh chain configs reads the network from
`.node-meta` and refuses unless the node's genesis and the new one declare the same chain ID. A
Docker image pinned by digest is written literally. A run stopped by Ctrl-C, SIGTERM or SIGHUP
after it wrote an edit but before the restart (the UI stops it when its page closes) puts every
changed file back and exits 130, 143 or 129; the menu's older edits get the same protection.
Needs lib/common v1.6.0.

### update-node v1.2.0 — waits for the epoch boundary before restarting a committee node; --json always ends with done
Apply now holds the stop of a node that votes in the current committee (`tn_nodeMode`
`CvvActive`) when the epoch boundary is at most five minutes away. It waits for the epoch to
close and settle, at most 30 minutes, with a progress line every 15 seconds, so the restart
does not land on the epoch change. All four apply paths (source and Docker, interactive and
`--json`) wait just before the service stops, after the update lock is held and the new binary
or image is ready; a rollback restart never waits. `--no-epoch-wait` or `TN_SKIP_EPOCH_WAIT=1`
skips the wait, and with a lib/common.sh older than v1.5.0 the apply warns and restarts without
waiting.

`--ref` with no value used to loop forever; it is now an error. A ref that starts with `-` is
refused, as `--ref` and at the interactive custom-ref prompt alike, so it never reaches git or
docker as an option. In `--json` mode stdout is pure JSON from the first argument on (unknown
arguments warn on stderr), and every run ends with exactly one `done` event, including runs
that stop because they are not root, find no node, find the lock held or are terminated; the
first two send an `error` event naming the cause first. The wait reports as `step`, `log` and
`warn` events, and the flag-strip and backup warnings are `warn` events now. `--check` still
prints one status object and nothing else. The update lock is released from the script's own
exit trap, and the long-running commands it starts (`cargo build`, `docker pull`, `git fetch`,
`systemctl stop`) no longer inherit the lock, so a killed update does not leave it held. For an
`existing` install it names the binary the node really runs (the launch file's, else
`BINARY_PATH` from `.node-meta`) instead of `/opt/telcoin/telcoin-network`, and prints the stop,
install and start steps, with the epoch-aware alternative for a committee node.

### install-caddy v1.4.0 — RPC block v2, keytool set-rpc, epoch-aware restarts
rpc-enable writes block v2, stamped `# tn-rpc block v2` in its comment. The WebSocket matcher
ignores case, so `Connection: upgrade` as Google's load balancer and nginx send it gets 101
instead of 405. A browser GET or HEAD gets 405 with `Allow: POST, OPTIONS` and a short page
saying the hostname is a JSON-RPC endpoint, with a curl example and the docs link; the page
lives in the Caddyfile, so rpc-disable removes it with the block. JSON-RPC bodies above 2 MB
(Caddy's `2MB`, 2,000,000 bytes) get 413: reth sees the headers and the first 2,000,000 bytes,
then the connection is cut, so it never receives a complete oversized request. A block written
by an older version is reported as stale by `rpc-status` (`"block_stale": true`) with the
command to refresh it: rpc-enable with the same hostname, a Caddy reload.

node-info.yaml is now written with `keytool set-rpc` from the node's own release, falling back
to the python3 editor, and only worker 0 is edited, as set-rpc does. The current value is read
first: when it already matches, nothing is edited and the node is not restarted. Before the
first node edit, a node voting in the current committee waits for the epoch to close
(`TN_SKIP_EPOCH_WAIT=1` skips). `--ws` is added through the shared launch-file helper, so it
lands before a trailing backslash and a line ending in a comment is refused. rpc-enable records
`PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `PUBLIC_WS_URL` in `.node-meta`; rpc-disable removes
them. Caddy below 2.8.0 is refused with install instructions, the ufw rules for 80/443 are added
and removed while ufw is inactive too, and Caddyfile backups are pruned to the newest five. In
`--json` runs a refusal such as a hostname clash with the dashboard is an `error` event with the
reason, then `done`, and warnings are `warn` events. With a lib/common.sh older than v1.6.0
the script warns, skips the `--ws` edit and uses the python3 editor; older than v1.5.0 it also
skips the epoch wait and the update lock. rpc-disable always works. Before any node
edit the script takes the update lock, so rpc-enable is refused with nothing changed while an
update runs ("an update is in progress (PID N); try again when it has finished."), and
rpc-disable removes the site first and only then clears the advertisement under the lock and the
epoch wait. Hostnames are lowercased with one trailing dot dropped, and IP addresses are refused.
A value flag given last is a usage error (exit 2), and a successful run names any open items in
its summary and `done` message.

### check-node v1.2.0 — network from .node-meta, committee membership, epoch and worker checks
check-node compares the node with the network recorded in `.node-meta`: the chain ID check
expects that network's ID (so a devnet node is no longer a "Chain ID mismatch"), and the network
RPC defaults to that network's public RPC (testnet `https://rpc.adiri.tel`) instead of
`https://rpc.telcoin.network`. When `.node-meta` has no network, any Telcoin chain ID passes. If
the network RPC answers for a different chain, as `https://rpc.telcoin.network` does today, the
report warns and skips the comparison rather than blaming the node.

The authority ID now comes from the node's own `tn_info` (`--authority-id` is the fallback). The
old lookup read `primary_network_key`, which is not the ID headers carry, so the author check
never ran. Whether missing from the latest commit's headers is an error now depends on on-chain
committee membership for the current epoch; when membership cannot be read, it is an error only
for an Active or Pending Exit validator whose node does not report Observer. A new epoch section
shows the epoch, the time of the next boundary in UTC, committee membership for this epoch and
the next two, a staked validator's activation epoch and earliest seat, and the worker count
against `WorkerConfigs.numWorkers()`; too few workers is a health issue.

The service section lists the image or binary, bootstrap peers, state export, P2P ports and the
advertised RPC. Public nodes get warnings for a Caddy RPC block older than block v2 and for
debug, trace or admin in `--http.api` / `--ws.api` (not for a list that starts with `all`,
which the node reads as plain `all`), and the wss probe stops as soon as the upgrade answers. On macOS, disk usage comes from `df -Pk` and the memory check is skipped with a
note, so the report runs to the end. Exited validators are told whether `unstake()` is eligible
now. With a lib/common.sh older than v1.6.0, the checks that need its new helpers are skipped
with a warning. A flag given without its value now prints a usage error instead of crashing, and
each run keeps its probe files in its own temporary directory, removed on exit, instead of a
shared `/tmp/check-node.rpc.tmp`. The report now says "N authors in the latest commit" and,
separately, "Committee of epoch E: N members (on-chain)"; it warns, even offline, when
`VALIDATOR_ADDRESS` in `.node-meta` differs from the node's own address and says whether to
restart or fix `.node-meta`; and each finding ends with what to do next. Reputation is read
from `sub_dag.reputation_scores`. The consensus-header parser no longer evaluates strings from
the RPC answer: only base58 IDs and plain integers get through.

### firewall-setup v1.6.0 — P2P rules follow the node's ports; enabling keeps a live Caddy site up
Status, enable, "Manage node ports" and the expected-configuration check now use the node's
actual P2P ports instead of the fixed 49590/49594. The primary and worker 0 ports come from the
listener addresses the node is started with (the `-e` or `export` lines of the start wrapper,
else `Environment=` in the unit), then from `node-info.yaml`, then the defaults; workers 1 and
up come from `node-info.yaml`. A node set up on other ports, or with a second worker, gets the
right rules. Enabling the firewall (menu option 2 or `--json --enable`) allows TCP 80 and 443
before ufw starts whenever Caddy serves the public RPC or dashboard on the box; before, only
`--reset` did, so a plain enable could take a live site down. "View current firewall status"
works again with ufw active: since v1.1.1 it stopped right after "Firewall is active", because
its default-policy read never matched real `ufw status verbose` output and the failure ended the
script. Status shows the node's service (`telcoin.service`) instead of a node type.
`--json --status` keeps its `ports` keys and adds `p2p_ports`, one
`{"port","proto","label","allowed"}` object per port (`allowed` is null while ufw is off); the
`--port` allowlist is unchanged. With a lib/common.sh older than v1.6.0 the script warns and
checks the primary and worker 0 ports only. Every rule step is checked: a failing `ufw allow`
stops the enable before ufw is turned on and, under `--json`, ends with an `error` event and
`done` `ok: false`; a failing `ufw status verbose` reads as `"default_incoming": "unknown"`
instead of ending the status.

### setup-observability v1.2.1 — epoch wait before the health-check restart, clearer flag messages
Enabling health monitoring waits for the epoch boundary before restarting a node that votes in
the committee (`TN_SKIP_EPOCH_WAIT=1` skips the wait), and enabling logs or metrics passes its
progress printer down, so `--json` runs report the wait as `step`, `log` and `warn` events. When
`--healthcheck` cannot be added, the message says why instead of "already has --healthcheck (or
the launch line was not found)". An enable whose node flag is still missing afterwards is not
recorded in `.node-meta` and does not restart the node; in `--json` mode it sends an `error`
event per reason and ends with `done` `ok: false`, and a run with no node service stops before
it changes anything. The "no node" message now says to run `setup-node.sh`. With a
lib/observability.sh older than v1.0.2 the script warns and behaves as v1.2.0.
`--enable-logs --enable-metrics` together render and restart Alloy once and restart the node
once (v1.2.0 restarted it twice), a value flag such as `--token` without a value is an error,
and restart hints point to `edit-config.sh` menu item 14, which waits for the epoch boundary.

### remove-node v1.2.9 — runs under macOS /bin/bash 3.2
The install method, service user and service group of each detected unit moved from three
associative arrays (`declare -A`, bash 4 only) to indexed arrays kept in step with the list of
installed units, so the script no longer stops at `declare: -A: invalid option` on macOS.
Removing a node prunes all four lists together, and the lists that can be empty (no node
installed, no custom installs found) no longer abort with "unbound variable" under bash 3.2.
At end of input the menu now exits cleanly instead of looping, `clear` failing on an unusable
terminal no longer ends the run, and a service group you chose to keep is listed as kept rather
than as possibly orphaned. Prompts, teardown order and output are otherwise unchanged.

### migrate-node-naming v1.2.1 — no nameref; NODE_TYPE removed instead of written
The directory move no longer uses a bash 4.3 nameref (`local -n`), which failed under bash 3.2
and rolled every migration back. The migration now removes the old `NODE_TYPE` hint from
`.node-meta` instead of writing `NODE_TYPE=observer`; a missing hint reads as the plain
full-node view, as before. `.node-meta` keys are written with the library's `meta_set`, so a
custom data directory whose path holds `#` or `&` no longer breaks the migration (the old
sed-based writer rolled it back on `#` and mangled `&`). The already-migrated check no longer
prints the hint, and the help text and final report say the validator view follows the on-chain
stake status (ConsensusRegistry `getValidator`) rather than `tn_isValidator`.

### lib/common v1.6.0 — RPC and epoch helpers, launch-file edits, keytool runner, physical cores
v1.5.0 was never released on its own; its changes are folded into this entry.

The testnet RPC constant is now `https://rpc.adiri.tel`, the explorers are `https://telscan.io`,
`MAINNET_CHAIN_ID` is 487, and `TN_OPERATOR_GUIDE_URL` points at the operator runbook. The oldest
supported testnet release is v0.13.0-adiri, the first release that has all three of
`keytool set-rpc`, proof-of-possession signing and state export (the first two arrived in
v0.12.0-adiri); `tn_ref_min_check` holds release refs and image tags to it. `confirm` lowercases with `tr`, so it runs under macOS `/bin/bash` 3.2. `meta_set`
refuses a malformed key or a value with a line break, and the new `meta_unset` removes a key.
`meta_get` drops a trailing CR, and `meta_set` and `meta_unset` match a key on a CRLF line and
rewrite the file with LF endings, so a `.node-meta` edited on Windows reads correctly instead of
yielding values such as `testnet\r`. `ufw_active` and `ufw_has_allow` read `ufw status` in full
before they match, so a long rule list can no longer read as inactive under `pipefail`.

New helpers: `validate_rpc_url` and `rpc_url_is_private` for operator-supplied URLs;
`tn_genesis_chain_id` and `tn_is_public_chain_id`; a JSON-RPC family (`tn_rpc_call`,
`tn_json_field`, `tn_local_rpc_url`, `tn_node_mode`, `tn_epoch_info`, `tn_epoch_secs_left`)
whose failures say what went wrong (transport, http, rpc-error, malformed); and
`tn_hex_to_dec`, `tn_wei_to_tel` and `tn_stake_amount_wei` for 256-bit amounts without
python3. `tn_wait_restart_window` holds a committee node's restart until the current epoch has
closed and settled, never longer than `TN_EPOCH_WAIT_MAX` (0 turns it off); when the boundary
passed more than `TN_EPOCH_MARGIN` seconds ago and the epoch is still open, it warns once and
lets the restart go ahead. Its sleeps run in the background, so a script stopped during the wait
handles the signal at once instead of after the next poll. A caller that owns its EXIT trap sets
`TN_EXIT_TRAP_OWNED` before
`tn_acquire_update_lock` and releases the lock with `tn_release_update_lock`, which frees the
lock even while an orphaned child process still holds its descriptor.

`node_stake_status` decodes `getValidator` strictly and adds the exit epoch as a fourth field;
failures carry their reason, and status 6 is accepted only as the retired tombstone. The
on-chain status report gives one hint per failure kind (no answer, HTTP 429 rate limiting, an
undecodable answer) and tells an exited validator when `unstake()` becomes eligible. The
staking steps printed after key generation show the live stake amount, read with
`stakeConfig(getCurrentStakeVersion())`, fill it into the `cast send` command, export the
calldata with `-q --bls-passphrase-source no-passphrase`, and point to `prepare-stake.sh`.

`check_hardware` compares the hardware tiers with physical cores. `tn_physical_cores` counts
them from `lscpu`, `/proc/cpuinfo` or `sysctl hw.physicalcpu` and falls back to the logical
count, and the report says which one it measured ("4 physical cores", "8 logical CPUs"), since a
cloud vCPU is usually a hyperthread. An 8-vCPU VM with 4 physical cores now reads as below the
validator minimum.

`tn_node_inject_flags` now edits only the live node command: it skips comment lines (`;` lines
too in a unit), puts flags before a trailing backslash instead of after it, and refuses a line
that ends in a comment. The edit is staged and written back only when the staged copy keeps the
same `--http` lines, reads back as intended and, for a start wrapper, still passes `bash -n`;
owner and mode are kept. Its return code says why nothing changed: 1 already there, 2 no node
launch line, 3 refused, 4 I/O error. `tn_launch_flag_get`, `tn_launch_flag_set` and
`tn_launch_flag_unset` read and edit one flag of the node command by the same rules, quoted
values such as `"$(cat /etc/telcoin/bootstrap-peers.yaml)"` included; a value with an unquoted
shell metacharacter is refused as not a single shell word, and `set` refuses `$`, `%` and
backticks in a systemd unit, where systemd would expand them.

`tn_launch_runner` reads the Docker image or binary path from the launch file, and `tn_keytool`
runs keytool through it: in Docker as the owner of the data directory, with the BLS passphrase
passed by environment only, and with `-q` so a `$(...)` capture gets only the result.
`tn_keytool_has`, `tn_node_has_flag` and `tn_node_parse_check` ask the installed release what it
supports instead of comparing version numbers; a rejected value is reported as one line with the
parser's reason and the value replaced by `'…'`. `tn_node_info_field`,
`tn_node_info_worker_ports` and `tn_node_info_rpc` read `node-info.yaml` in both the v0.15.0
`workers:` shape and the older `worker:` shape, without python3.

### lib/fallback v1.0.3 — role comments, tn_resolve_node_type deprecated
Comments now say the validator view comes from the on-chain stake status (`getValidator`, via
`node_stake_status`), not from `tn_isValidator` or `NODE_TYPE`. `tn_resolve_node_type` is
deprecated: nothing in `lib/` calls it and firewall-setup v1.6.0 no longer does. It stays for
one more release, so a box with this library and an older `firewall-setup.sh` keeps working.
`_tn_meta_get` drops a trailing CR, so a `.node-meta` with CRLF line endings resolves the right
data directory.

### lib/observability v1.0.2 — flag checks ignore comments; epoch-aware node restarts
`obs_ensure_reth_flags` reads the live node command with `tn_launch_flag_get`, so a commented-out
`--metrics` or `--log.file.format json` no longer counts as present, and a command that already
sets `--log.file.format` to something other than json is reported rather than given a second
one. New `obs_inject_flags` words each outcome of `tn_node_inject_flags`: already there, no live
node command, edit the launch file by hand (with the reason), or the file could not be written.
After the edit, each needed flag is checked again; when one is still missing,
`obs_ensure_reth_flags` returns 1 without restarting the node and `obs_enable` returns before it
records anything in `.node-meta`. Before it restarts the node, `obs_restart_window` waits for the
epoch boundary when the node votes in the committee; Alloy restarts never wait. `obs_enable` and
`obs_ensure_reth_flags` take an optional progress function for that wait. The Docker log
directory comes from `DATA_DIR` in `.node-meta` (else the resolved data directory) instead of a
fixed role path. On a lib/common.sh older than v1.6.0 (flag reads) or v1.5.0 (the wait) each
missing piece falls back to the v1.0.1 behaviour with one warning per run. `obs_enable` now
validates its inputs, `METRICS_PORT` included (a port number from 1 to 65535), and rehearses
the launch-file edit on a copy before it touches Alloy, so a flag that cannot be added changes
nothing; `obs_status` no longer stops on an empty `/metrics` answer.

### Maintainer tools — bash 3.2 lint and UI tests in CI
Not shipped to operators and not versioned. `tools/check-bash32.sh` flags bash 4+ syntax that
`bash -n` under macOS `/bin/bash` 3.2 accepts but 3.2 cannot run: `declare -A` and the other
`declare`/`local` options, case modification such as `${v,,}`, `mapfile`, `&>>`, `|&`, `[[ -v`,
`wait -n`, negative subscripts and substring lengths, `exec {fd}>` and more, including inside
one-line `case` arms. CI runs it on every `*.sh` on the Linux and macOS runners, and runs the
Node Manager UI tests (`ui/test_*.py` and `ui/tests/helper_test.sh` under bash 3.2 and 5). See
[Contributing](#contributing).

### update-scripts v1.1.69 — re-cut for setup-node v1.2.1
`update-scripts.sh v1.1.69` re-cut with refreshed `.sha256` sidecars; carries setup-node
v1.2.1 (entry below), so updaters fetch the new banner.

### setup-node v1.2.1 — contact address is support@telcoin.org
The welcome banner now points at support@telcoin.org for Association approval. `OPERATOR.md`
and the README use the one support address for everything, validator onboarding included.

### update-scripts v1.1.68 — re-cut for update-node v1.1.63
`update-scripts.sh v1.1.68` re-cut with refreshed `.sha256` sidecars; carries update-node
v1.1.63 (entry below).

### update-node v1.1.63 — strip decision reads the release ref, not the crate version
The `--observer` strip on a source update decided from `"<ref> <binary --version>"`. The
built binary reports its crate version (`telcoin-network-cli Version: 0.1.0`), not the
release, so an update to a branch or commit (`--ref main`) read `0.1.0`, judged it older than
v0.15.0 and left the flag in place; the node then failed its health check and rolled back.
The decision now reads the ref alone: a tag carries the release version, and a branch or SHA
counts as newest and is stripped. Docker updates were unaffected (they read the image tag).

### update-scripts v1.1.67 — re-cut for the observer-flag removal and public RPC consolidation
`update-scripts.sh v1.1.67` re-cut with refreshed `.sha256` sidecars. It carries lib/common
v1.4.0, setup-node v1.2.0, update-node v1.1.62, check-node v1.1.55, edit-config v1.2.6,
remove-node v1.2.8 and telcoin-ui v1.8.8 (entries below). On a node with the UI installed,
`ui/install-ui.sh --update` refreshes the engine copies in `/opt/telcoin-ui-update/`.

### update-node v1.1.62 — drops the retired --observer flag during updates
The node binary no longer has an `--observer` flag. v0.15.0-adiri still accepts it as a
hidden no-op, but the next release rejects it (`unexpected argument '--observer'`), so a
legacy start wrapper or docker unit that still passes it would leave the node down after an
update. When the update target is v0.15.0 or newer (or a branch, SHA or digest with no
version in it), the apply step now removes the flag from the launch file before restarting
the node. Docker installs reuse the launch-file backup the image swap already takes;
source installs back up the start wrapper first. Either way a failed health check rolls
the file back with the old image or binary. If the strip itself fails, the update warns
and carries on.

`--observer` and `--validator` are still accepted, because older copies of the UI helper
pass one on every `--json` call, but they do nothing. The node's role is decided on-chain.
An interactive run prints one line on stderr saying the flag was ignored; `--json` output
is unchanged. The "Detected node type" line is gone, and the validator downtime prompt now
reads the on-chain stake status directly (`node_is_staked_validator`, lib/common v1.4.0)
instead of parsing the human status report. It still errs toward prompting when the
status can't be read. `--help` now prints only the header block.

### telcoin-ui v1.8.8 — validator view follows the on-chain stake
The dashboard now picks the validator view from the node's stake in the ConsensusRegistry.
Once the node is synced, the UI calls `getValidator` for its execution address. A status of
Staked, PendingActivation, Active or PendingExit shows the validator dashboard; an unstaked
or exited address, or one the registry never whitelisted (the call reverts), shows the full
node view. `tn_isValidator` is no longer consulted, because it only says a BLS key is
recorded and not retired. While the RPC is down or the node is still syncing, the view
stays where it was.

The setup wizard's preflight no longer blocks on disk usage: 90% or more used is now a
warning. It also checks the host against three hardware tiers (full node, public RPC node,
validator minimum), names any shortfall, and shows the recommended validator spec. These
rows are warnings only. "Observer" now reads "Full node", the validator details read
"Staked validator", the fallback Docker image is `v0.15.0-adiri`, and the bump redeploys
the update engine copies in `/opt/telcoin-ui-update/`.

### check-node v1.1.55 — stake status decides validator checks; consensus role; --observer warning
check-node no longer has a validator or observer mode. The role is decided on-chain each
epoch, so the script reads the node's stake status from the ConsensusRegistry once per run
and uses that one answer twice: statuses Staked, Pending Activation, Active and Pending Exit
turn on the validator checks (missing from the committee headers is then an error), and the
same result is printed in the on-chain status section. v1.1.54 got the same answer by
grepping its own rendered report. When the status can't be read, the script says so and
treats the node as a full node for that run. `--validator` and `--observer` are accepted
but ignored with a one-line note on stderr; the `Node type:` header line is gone, and the
block-advancement state file is now a single `check-node.state` instead of one per role.

When the local RPC answers, the consensus section adds a `Consensus role:` line from the
node's `tn_nodeMode` method: `CvvActive` (voting in the current committee), `CvvInactive`
(in the committee, catching up) or `Observer` (following consensus, not in the committee).
Binaries without the method print nothing, and the line never changes the verdict.

The service section now warns when the node's launch file (the start wrapper, or the unit
of a legacy docker install) still passes `--observer`. v0.15.0-adiri ignores the flag, but
later releases reject it, so the node would not start after an update. The warning names
the file and the fix: run `update-scripts.sh` then `update-node.sh`, which strips the flag,
or delete the token and restart the service. It is not counted as a health issue, and it
stays quiet when the launch file can't be read (for example without sudo).

### edit-config v1.2.6 / remove-node v1.2.8 — role flags no longer required
The node binary no longer has an `--observer` flag: its role is decided on-chain each
epoch. `edit-config.sh` stops tracking a node type. The interactive display, its header
and the "Refresh chain configs" prompt now name the resolved service (`telcoin`, or the
legacy unit name on older installs). Node Manager UI helpers that haven't been updated
still pass `--observer` or `--validator` on every `--json --set` call. The flag is
accepted and ignored, and stdout stays pure JSON.

`remove-node.sh --json --remove <observer|validator>` now treats the token as the UI's
slot name, not a role. v1.2.7 compared it with `NODE_TYPE` in `.node-meta` and refused
with "node not installed" when they differed. Every new install records
`NODE_TYPE=observer` as a view hint, so removing from the UI's validator view always
failed. The check is gone, and either token removes the single installed node. The
interactive menu no longer labels the node by role, and the key-deletion warning is the
same for every node, since nothing on the server says whether its keys are staked.

### setup-node v1.2.0 — one domain, one advertisement; hardware gaps in the setup log
`--rpc-domain <hostname>` now fills in the RPC URLs that were separate flags. With a domain
and nothing else, keygen writes `https://<domain>/` and `wss://<domain>/` into
`node-info.yaml`, and `.node-meta` records `PUBLIC_RPC_URL=https://<domain>` and
`PUBLIC_WS_URL=wss://<domain>`. Explicit `--rpc-http`, `--rpc-ws`, `--public-rpc-url` and
`--public-ws-url` still win and are used as given, so the devnet fleet's keygen command
line is byte-for-byte the same as before. All four flags are now documented in the script
header.

When the URLs come from the domain, setup first asks the keytool whether it knows
`--rpc-http`. An older release that doesn't gets a plain keygen and a warning; the
advertisement then lands when `install-caddy.sh --phase=rpc-enable` runs after the node
starts. When keygen already wrote the same URLs, `rpc-enable` finds them in place and does
not restart the node. Setup warns when `--rpc-ws` comes without `--rpc-http` (it is
ignored) and when an explicit URL differs from the domain (`rpc-enable` will replace it).
If public RPC is left pending while `node-info.yaml` already advertises the URL, setup
says so and prints the `--phase=rpc-disable` command to withdraw it.

In `--json` mode the setup log now carries the hardware check: a `hardware:` line with the
summary and, when the box is below the minimum for a role, a `WARNING:` line naming it.
Setup still continues. Keygen no longer aborts on bash 3.2 when no advertised-RPC flags
are passed (an empty argument array under `set -u`).

### lib/common v1.4.0 — stake-status probe, --observer safety net, role-aware hardware check
`node_stake_status` is now the one `getValidator` probe. It prints a single
machine-readable line (`<status> <activation_epoch> <is_retired>`, `none` when the call
reverts because the address holds no ConsensusNFT, or `unknown`), and
`node_is_staked_validator` turns that into a yes / no / unknown exit code.
`check_validator_onchain_status` prints the same report as before through
`print_validator_onchain_status`, with two fixes: a rate limit or other non-revert RPC
error no longer reads as "No validator record found", and status 6 is shown as the `Any`
sentinel it is. A retired validator (the contract parks it at `Any` with `isRetired` set)
still prints `Status: Retired`; any other status with `isRetired` set gets `(Retired)`.

The staking steps printed after key generation now match the live `stake(bytes,(bytes))`
signature: export the calldata on the node with `keytool export-staking-args --calldata`,
send it with `cast send` from the machine that holds the validator wallet, then call
`activate()`.

Releases after v0.15.0-adiri reject `--observer`. `tn_node_strip_observer_flag` removes it
from a start wrapper or legacy docker unit and leaves comments, `--instance` and every
`--http` line alone. It writes the file back only after the edited copy passes those
checks. `tn_target_drops_observer` says whether a target tag, image or version is new
enough for the strip.

`check_hardware` now reports against the per-role tiers from the telcoin-network hardware
page (full node 2 cores / 8 GB, public RPC 4 / 16 GB, validator 8 / 32 GB, all on 2 TB)
instead of one flat baseline. It measures total disk size rather than free space, allows
5 % slack so a 16 GB box or a formatted 2 TB disk passes, warns at 90 % disk use, copes
with a missing `nproc` or GNU-only `df` options, and never stops setup. The fallback
docker image is now v0.15.0-adiri.

### lib/common v1.3.9 — devnet RPC load balancer URL
`DEVNET_RPC_URL` now defaults to `https://rpc.devnet.telcoin.network`, the global load
balancer in front of the devnet nodes, the same way testnet has a canonical URL. It is
still overridable from the environment. `setup-node.sh` no longer prints a blank RPC line
for devnet.

### telcoin-ui v1.8.7 — devnet load balancer, public WebSocket endpoints
The devnet load balancer is tried first for the network block and consensus lag cards,
with the individual node endpoints kept as fallbacks. A matching list of public `wss://`
endpoints sits alongside it. The bump also redeploys the update engine copies in
`/opt/telcoin-ui-update/`, so the UI's dashboard and RPC toggles run install-caddy v1.3.0.

### install-caddy v1.3.0 — safe Caddyfile swaps, one hostname per site, WebSocket preflight
Every Caddyfile write now takes one path: render to a temp file in `/etc/caddy`, run
`caddy validate` with its output shown (bcrypt hashes redacted), copy the live file to
`/etc/caddy/Caddyfile.bak.<YYYYmmdd_HHMMSS>` (never pruned), then rename the new file
into place keeping owner and mode. v1.2.0 validated in `/tmp` with the output hidden,
kept no backup of a managed file, and fell back from `reload` to `restart`, so one bad
config could take every site down. A serving Caddy is now reloaded, not restarted (the
one exception, announced, is replacing a file that set `admin off`, since reload needs
the admin API). A rejected reload restores the backup and exits non-zero, and
`rpc-enable` stops there: nothing is advertised and the node isn't restarted.

(Correction: "never pruned" no longer holds. Since install-caddy v1.4.0 the timestamped
backups are pruned to the newest five; see its entry above.)

The dashboard and the public RPC endpoint need different hostnames. Caddy rejects two
sites on one name, and v1.2.0 surfaced that as a bare validation failure. The node's
public name (e.g. `node7.adiri.telcoin.network`) carries JSON-RPC + WebSocket; the
dashboard goes on `dashboard.<node-domain>`. A clash now dies before anything is written
and prints the fix. `--phase=rpc-enable --move-dashboard-to <hostname>` moves a dashboard
that sits on the RPC name, password hash kept, in the same swap; the interactive menu
offers the same move.

Before advertising `wss://`, `rpc-enable` checks that reth will serve WebSocket. When
nothing listens on `WS_PORT` and the launch lacks `--ws`, it adds `--ws --ws.addr
127.0.0.1 --ws.port <WS_PORT>` to the launch file (rolled back with `node-info.yaml` if
the node then fails to start). When it can't, only `https://` is advertised, with a
warning. Before this, a node started without `--ws` advertised a `wss://` URL that
returned 502.

The `node-info.yaml` editor handles both shapes: the legacy `p2p_info.worker:` map and
the current `p2p_info.workers:` list, where every entry gets the rpc. After a failed node
restart the brick guard runs `systemctl reset-failed` and reports the node's real state.
Hostnames are held to the RFC length limits (63 characters per label, 253 in all).
`--phase=<x>` now works without `--json`: one phase, no prompts, human-readable output
(what `setup-node.sh` uses). `--json --phase=rpc-status` adds `advertised_http`,
`advertised_ws` and `ws_listening`. See
[Public RPC endpoint](#public-rpc-endpoint-https--wss).

### setup-node v1.1.0 — public RPC at install time
Choice 2 ("Public") in the RPC access menu said "coming soon" and fell back to private.
It now asks for the public RPC domain, plus an optional inbound IP for NAT hosts. Flags
do the same without the prompt: `--rpc-domain <hostname>`, `--public-ip <ip>` (passed
through to `install-caddy.sh`), and `--no-public-rpc` to stay private. `--rpc-public`
now needs a domain; without one it warns and RPC stays private. The domain is persisted
in `.node-meta` as `PUBLIC_RPC_DOMAIN`.

Once the service is running, setup runs `install-caddy.sh --phase=rpc-check-dns` and then
`--phase=rpc-enable`: Caddy site, https + wss, the `worker.rpc` advertisement, and one
brick-guarded node restart. If DNS doesn't point at the server yet (or the enable fails),
setup still succeeds and prints the exact `rpc-enable` command to run later. Flags that
take a value now error when the value is missing.

`--rpc-http <url>` and `--rpc-ws <url>` are passed to `keytool generate validator`, so
the RPC endpoints are advertised in `node-info.yaml` from key generation (`--rpc-ws` is
only sent together with `--rpc-http`). `--public-rpc-url` and `--public-ws-url` are
recorded in `.node-meta` as `PUBLIC_RPC_URL` and `PUBLIC_WS_URL`. In `--phase=finalize`
the on-chain validator status check is informational and can no longer abort the phase,
which used to leave a running node that was never enabled for boot.

### check-node v1.1.54 — public RPC block
New section for the public RPC endpoint: the domain (from `.node-meta`, or from the
Caddyfile when that's unset), Caddy's state, https and wss probes sent through Caddy on
loopback with the real certificate, whether reth's WS port is listening, and the URLs
advertised in `node-info.yaml` (both the `worker:` and `workers:` shapes). It ends with an
OK/WARN verdict and, on WARN, the `install-caddy.sh --phase=rpc-enable` command that
fixes it. A private node prints `not configured (private node)`. Without sudo
`.node-meta` isn't readable, so the block says `unknown (.node-meta not readable — run
with sudo)` instead of guessing. Warn-only: it never changes the health verdict or the
exit code.

### firewall-setup v1.5.2 — reset keeps the Caddy edge open
`--reset` (and the clean-slate choice in the menu) wiped every ufw rule and never put
80/443 back, which took a public RPC endpoint or dashboard offline. It now re-adds them
before re-enabling ufw when Caddy is installed and the Caddyfile is managed by the Node
Manager (the marker on its first line, or a `tn-rpc` / `tn-dashboard` fence). To close
80/443, disable the sites in `install-caddy.sh`; it closes them once no site remains.

### lib/fallback v1.0.2 — custom data directories
`tn_resolve_data_dir` now honours `DATA_DIR` from `.node-meta`, so the scripts that find
`node-info.yaml` through it (`install-caddy.sh`, and `setup-node.sh`'s check of the
advertisement) work on nodes installed with a custom data directory instead of looking
under `/var/lib/telcoin`.

`update-scripts.sh v1.1.66` re-cut with refreshed `.sha256` sidecars. `ui/server.py
v1.8.7` refreshes the root-owned copy in `/opt/telcoin-ui-update/`, so the UI's
dashboard and RPC toggles run install-caddy v1.3.0 (see telcoin-ui v1.8.7 above).

### install-caddy v1.2.0 — public RPC site (missed entry)
Shipped 2026-06-30 without a changelog line. The managed Caddyfile gained a second site,
fenced so either can be toggled without touching the other: `https://<rpc-domain>/`
proxies JSON-RPC to reth on loopback (CORS and `OPTIONS` preflight answered at the edge),
and WebSocket upgrades on the same name go to the WS port, so it serves `wss://` too.
Enabling writes `worker.rpc` into `node-info.yaml` so the endpoint is advertised
on-network, then restarts the node under a brick guard that rolls the edit back if the
node fails to start. Adds the interactive menu (dashboard / public RPC / status) and the
`rpc-status`, `rpc-check-dns`, `rpc-enable` and `rpc-disable` JSON phases.

### update-node v1.1.61 — force-fetch tags so a re-cut release tag can't resurrect an old build
Release tags are occasionally re-cut at the same name (a bad `v0.13.0-adiri` build was
retagged to a corrected commit). Both prepare flows checked the requested ref out
local-first, so a node that already held the OLD tag silently rebuilt the retired
commit — and the `git describe` version marker still read like the right release.
Prepare (interactive and `--json`) now runs `git fetch origin --tags --force` before
checkout, and the newest-tag probe (`latest_source_ref`) fetches with `--force` too,
matching the thorough refresh `setup-node.sh` already does on reused clones. Offline
prepares keep working: a failed fetch is tolerated and checkout proceeds against
local refs.

### update-node v1.1.60 — update lock, artifact-identity verify, apply-path hardening
Three operational fixes to the update engine (`lib/common.sh v1.3.8`):

- **One update at a time.** A UI-triggered update and a CLI run could previously run
  concurrently — double service stop, racing writes to `.pending-update`, interleaved
  binary/image swaps. Every mutating mode now takes `/var/lock/telcoin-update.lock`
  (`flock`, kernel-released on any exit, holder PID reported on contention); read-only
  `--check` polls never block a real update.
- **Verify means the new version is live.** Post-apply verification used to pass on
  "service active + RPC responds", which a no-op update also satisfies. Source applies
  now require the installed binary to hash-match the prepared build; docker prepares
  record the pulled image ID and applies require the running container to be on it.
  Mismatch triggers the existing rollback. Pending states written by older versions
  still apply (the identity check skips with a warning).
- **No more mid-apply aborts.** Sourcing `lib/common.sh` had silently re-enabled
  `set -e`, so an unguarded failure after "service stopped" aborted the script with the
  node down and the designed verify→rollback flow never ran. Errexit is now off (as the
  script's own header always intended), every state-changing step is explicitly
  handled, pending-state write failures can no longer report "saved", and a failed
  rollback restore stops loudly with manual recovery steps instead of restarting the
  new artifact and misreporting "rolled back".

### edit-config v1.2.5 — edits now hit the file the service actually reads
Config detection grepped the unit's `ExecStart` for `docker run`, but current installs
launch through the start wrapper (`/opt/telcoin/start-<svc>.sh`) — docker installs were
misdetected as "binary", every field showed unknown, edits silently rewrote unit lines
the service never reads, and the docker-image editor refused to run. Detection and all
edits (listeners, p2p ports, metrics, verbosity, image — menu and `--json set`) now
resolve the launch file the same way `update-node.sh` does and write there; listener
edits on binary installs update the unit `Environment=` line and the wrapper `export`
together. Also fixes a latent verbosity-edit bug where the first ` -v ` on a docker
launch line — the volume flag — could be replaced instead of the verbosity flag. RPC
editing on wrapper installs is refused with manual instructions for now.

### setup-node v1.0.1 — keygen secrets hygiene
The docker keygen passed the BLS passphrase as `-e TN_BLS_PASSPHRASE="<value>"` — visible
in `ps`/`/proc/*/cmdline` for the life of the keygen. It now uses name-only env
pass-through, the same convention as the runtime wrapper. The passphrase file is also
created `0600` from the first byte (umask subshell) instead of write-then-chmod.

`update-scripts.sh v1.1.65` re-cut with refreshed `.sha256` sidecars. `ui/server.py
v1.8.6` carries no UI change — the bump redeploys the root-owned update engine in
`/opt/telcoin-ui-update/` so UI-driven updates and config edits pick these up.

### update-node v1.1.57 — sync submodules before source builds
The v0.12.0-adiri release moved the `tn-contracts` submodule pointer, and the new
code `include_str!`s files that only exist in the new submodule commit. Both source
prepare paths in `update-node.sh` did `git checkout` + `git pull` but never
`git submodule update`, so every source-build node hit a cargo error about a missing
`deployments-*.json` mid-update. (Fresh installs were unaffected — `setup-node.sh`
already syncs.)

`lib/common.sh v1.3.7` adds `tn_sync_submodules`, which runs `git submodule sync`
then `git submodule update --init --recursive --force` to pin submodules to the
checked-out ref. Both `update-node.sh` prepare paths (interactive and UI/`--json`)
now call it and hard-fail with a clear message before any build starts; the
chain-config refresh paths (`ensure_chain_configs_available`, `edit-config.sh
v1.2.4`) sync too but only warn on failure, since chain configs live in the
superproject.

**If your source update already failed on this:** just re-run the update — prepare
now heals the submodule before building. Or fix it manually first:

```bash
sudo git -C /opt/telcoin-source submodule update --init --recursive --force
```

`update-scripts.sh v1.1.64` re-cut with refreshed `.sha256` sidecars. `ui/server.py
v1.8.5` carries no UI change — the bump redeploys the root-owned update engine in
`/opt/telcoin-ui-update/` so UI-driven updates pick up the fix.

### testnet baseline → v0.12.0-adiri
adiri testnet moved to `v0.12.0-adiri`, and this release points every default at it.
`lib/common.sh v1.3.6` bumps `DEFAULT_DOCKER_IMAGE` (the fallback used only when the
registry is unreachable) and raises `MIN_SOURCE_VERSION_TESTNET` from `0.9.1` to
`0.12.0`; `ui/server.py v1.8.4` and the setup wizard's docker-image placeholder follow.

**This upgrade is wire-protocol-breaking — a v0.11 node cannot peer with a v0.12
node at all.** Every libp2p protocol string is now namespaced by chain id, including
the gossipsub protocol id itself (`/meshsub/1.1.0` → `/tn-meshsub-{chain_id}/1.1.0`),
all four gossip topics are renamed, and request-response moved to `/0.0.2`. Multistream
negotiation fails before a subscribe frame is exchanged, so a node left on `v0.11.0-adiri`
is not "behind" — it is partitioned, with no peers and no path back to consensus. Update.

No data-dir wipe and no resync: genesis is unchanged, and v0.12 reads existing v0
consensus packs in place. Note the reverse is NOT true — v0.11 cannot read the packs
v0.12 writes, so a downgrade stops being clean once a new epoch's pack is created
(adiri epochs are 6h).

Source installs rebuild from the tag: `git checkout v0.12.0-adiri` and
`cargo build --release --features adiri`, which `update-node.sh --prepare` does for you
and which takes 20-40 minutes on typical operator hardware. It runs before any downtime.

`update-scripts.sh v1.1.63` re-cut with refreshed `.sha256` sidecars.

### update-node v1.1.56
Docker updates now edit the file that actually launches the container. Current docker
installs run `docker run` from the start wrapper (`/opt/telcoin/start-<svc>.sh`) rather
than the unit's ExecStart, but the update path still read and rewrote the systemd unit —
so `--check` reported no current image and prepare/apply failed on every wrapper-based
install. Image detection and both apply paths now resolve the wrapper-vs-legacy-unit
target via `tn_node_launch_target` and patch whichever file carries the image reference.
Two more fixes ride along: `TN_UPDATE_VERIFY_TIMEOUT=<secs>` overrides the 45s
post-restart health window (a fleet-wide simultaneous restart for a wire-protocol-breaking
upgrade re-forms quorum slower than one node restarting, and the default window triggered
a spurious auto-rollback), and the interactive docker apply no longer corrupts its restore
path — `backup_unit_file` printed its info line to stdout inside the caller's `$(...)`
capture, so a rollback would have copied from a garbage path. `update-scripts.sh v1.1.62`
re-cut with refreshed `.sha256` sidecars.

### VPN admin SSH — fix tnadmin key-login lockout + confirm-and-reuse on re-run
`setup-vpn.sh v1.4.0` fixes opted-in nodes going unreachable to maintainers. `tnadmin` was
created with no password and then `passwd -l`'d, leaving the shadow field `!`-locked; Ubuntu
sshd (`UsePAM yes`) runs PAM **account** management *after* the maintainer key matches, and a
`!`-locked / aging-flagged account is refused there — so the correct key was denied login. It
is now set password-less but login-enabled (shadow `*`, not `!`; aging/expiry cleared),
re-asserted on `--selfheal`, and reported by a new `--status` check (3b). A re-run now also
detects an existing install and offers to **reuse** the overlay IP already in `.node-meta` /
`wg0.conf` instead of re-walking the full assignment prompt. `update-scripts.sh v1.1.61`
re-cut with refreshed `.sha256` sidecars (`setup-vpn.sh`, `update-scripts.sh`).

### Branded install URL + portable checksums
The installer now has a branded front door: `curl -fsSL https://install.telcoin.network | bash`
(the raw GitHub URL still works as a fallback). `main` stays the single source of truth — a
GitHub Pages deploy republishes `install.sh` on every push to `main`, and `update-scripts.sh`
keeps pulling each file from `raw.githubusercontent.com/.../main` as before. `install.sh` also
gains a git-less tarball install path so the one-liner works on a fresh macOS with no `git`.
`update-scripts.sh v1.1.60` routes SHA-256 verification through a portable `_sha256` helper
(`sha256sum` on Linux, `shasum -a 256` on macOS), and every updater-tracked file now ships a
committed `.sha256` sidecar (generated by `tools/gen-checksums.sh`, enforced fresh by CI), so
downloads are verified on macOS observers instead of erroring.

### update-node v1.1.55
Fixes Docker tag auto-suggestion, which silently returned nothing. `fetch_docker_tags`
piped the registry JSON into `python3` while the inline script arrived on the same stdin
via a heredoc, so the parser read its own source instead of the tag list (surfaced by the
new `shellcheck` CI gate, SC2259). The payload is now passed through the environment, so
the "Update available / pick a version" menu is populated again.

### VPN admin SSH — operator self-service verbs
`setup-vpn.sh v1.1.0` adds three verbs so operators can verify and repair overlay SSH
without an admin: `--status` (PASS/FAIL triage across tunnel, reboot persistence, the
maintainer key set, the scoped sshd drop-in, and the active firewall, each with the exact
fix command), `--sync-keys` (re-apply the vendored maintainer keys after a `git pull`;
local-only, so it works before connectivity is fixed), and `--apply-firewall` (idempotently
re-add the overlay→:22 ufw rule for operators who enable/tighten ufw after enrolling).
Completes the vendored maintainer key set (`lib/wgvpn/peers/ssh/grant2.pub`), and
`update-scripts.sh v1.1.55` now ships every maintainer key in `TESTNET_ADDONS_BUNDLE` (it
previously delivered only two of them). New docs: [WGVPN.md](WGVPN.md) and `DEBUG.md` (since folded into WGVPN.md section 8).

### Health endpoint — operator-chosen source IPs
`firewall-setup.sh v1.4.0` lets operators expose the health port (`43174/tcp`) to the
Association monitor **plus** their own monitoring host(s), not TA-only. Use "Manage node
ports" → choice 2 ("Association monitor + your IPs") to add/remove single IPv4, IPv6, or
CIDR sources. The set is persisted in `.node-meta` (`KUMA_EXTRA_SRC`) and reapplied
wherever the TA rule is applied (`lib/common.sh v1.3.0` `apply_kuma_rule`), so it survives
the `ufw --force reset` that "Enable recommended defaults" performs. `setup-observability.sh
v1.1.0` restores the extras when health monitoring is re-enabled and removes their ufw
rules (keeping the persisted set) when it is disabled. See
[docs/testnet-addons.md](docs/testnet-addons.md).

### Testnet add-ons — VPN admin SSH, centralized logging, health monitoring
New opt-in, testnet-only, reversible add-ons for external operators (`lib/common.sh
v1.2.0`; new `setup-vpn.sh`, `setup-observability.sh`, `lib/observability.sh`,
`lib/testnet-addons.env`, `observability/config.alloy`, vendored `lib/wgvpn/`).
Operators are offered each during node setup, or run the standalone scripts later.
`firewall-setup.sh v1.3.0` source-restricts the health port to the Association monitor
(`104.155.184.201/32`), adds a testnet add-on rules menu, and keeps the WireGuard
overlay from being locked out by an SSH whitelist. `setup-validator.sh v1.2.16` /
`setup-observer.sh v1.2.17` bake the healthcheck + JSON-log flags on the first pass and
persist new `.node-meta` keys. `remove-node.sh v1.2.6` / `check-node.sh v1.1.51` tear
down and report the add-ons. See [docs/testnet-addons.md](docs/testnet-addons.md).

### telcoin-ui v1.0.3
Fixes the dashboard "Recent Traces / No traces yet" panel when spans are already
visible in the Jaeger UI: the node registers its OTLP service name as a
`telcoin`-prefixed name plus a node-identity suffix (e.g. `telcoin-QCZPqMY2zfp`),
so the backend's exact-name Jaeger query never matched. Traces, trace stats, and
the Jaeger `service_registered` flag now resolve the real service name by
`telcoin` prefix.

### telcoin-ui v1.0.2
Tracing toggle now restarts the node with `systemctl restart --no-block`, so the
API returns once the restart is queued instead of blocking on the node's stop
window (fixes the "tracing change failed - timeout"). `install-ui.sh` gains a
port-8080 preflight: if the service fails to come up because another process
(e.g. a hand-run `python3 server.py`) is shadowing it, the installer names the
holder and the remedy instead of leaving a silent crash-loop.

### telcoin-ui v1.0.0
First release of the optional web UI: node health, live logs, configuration, and
OpenTelemetry traces over an SSH tunnel. Binds `127.0.0.1` only; all privileged
actions go through one root-owned, arg-validated helper pinned by a no-wildcard
sudoers drop-in. Installed via `ui/install-ui.sh`.

### update-scripts v1.1.49
Tracks the web UI (gated on `ui/server.py`'s `UI_VERSION`): fetches the UI bundle
when a newer version is published and redeploys it via `install-ui.sh --update`.
Loosens the version grep to read Python constants alongside bash `readonly`.

### check-node v1.1.50
Demotes "Consensus tip is STALE" from WARN+HEALTH_ISSUES to info -- it's a
catching-up symptom, not a confirmed failure (completes the v1.1.49 audit).

### check-node v1.1.49
Drops the "stuck on missing epoch pack" / "Block NOT advancing -- likely STUCK"
verdicts; state-sync activity and unchanged-block windows are now info, not
errors. Consolidates §3/§5 output and trims §10 boilerplate.

### check-node v1.1.48
Adds a diagnostic that reads the node log for the "stuck on missing epoch
pack" state-sync warning and surfaces the stuck epoch + consensus height.
(Superseded by v1.1.49.)

### update-scripts v1.1.48
Replaces the `https://github.com` homepage probe with a HEAD on
`${GITHUB_RAW}/README.md` to fix false-positive "No internet connection"
errors on residential links.

### v1.1.47
check-node: network probe failure is now a hard error; adds chain-ID sanity
check; removes the unreliable eth_syncing branch; demotes §4 tip-lag warn to
info; folds data dir into the §8 disk line.

### v1.1.46
Hotfix: `ensure_chain_configs_available()` no longer reassigns the readonly
`TN_SOURCE_DIR` constant (would otherwise abort setup under `set -e`).

### v1.1.45
Hotfix: disables `set -e` in check-node.sh so helpers returning non-zero no
longer abort the report mid-run; `read_prev_block_state` always returns 0.

### v1.1.44
check-node: network execution block now comes from a direct `eth_blockNumber`
call; tracks local-block advancement between runs via a `/tmp` state file to
detect frozen execution.

### v1.1.43
check-node: EVM execution lag is now the authoritative sync signal --
consensus-tip comparison only confirms connectivity, not catch-up. Fixes
false "healthy" verdicts on nodes thousands of EVM blocks behind.

### v1.1.42
update-node.sh: Docker apply gets the hash-check parity that source got in
v1.1.41; adds 5 GB pre-flight disk check, cp exit-code check, hand-off to
check-node.sh on success.

### v1.1.41
update-node.sh: fixes silent "build complete" when nothing actually changed
-- cargo PATH under sudo, cargo exit-code check, binary hash compare before
and after `cargo build` / `cp`.

### v1.1.40
`pick_source_version` correctly identifies named feature branches (e.g.
`log_db_name`) instead of mislabelling them as "detached".

For older entries (v1.1.39 and earlier), see [CHANGELOG.md](./CHANGELOG.md).

---

## Contributing

Operators install and update these scripts from signed `scripts-vX.Y.Z` release tags (see
[How updates are verified](#how-updates-are-verified)), not from `main`: a merge reaches them
only once a maintainer cuts a release, signs its `MANIFEST` with a key in
`lib/release-keys/` (`MANIFEST.asc`) and pushes the tag. `main` still serves `RELEASE`, the
pointer to the latest tag, and the `.sha256` sidecars that older updaters read once on their way
to the first signed release. `tools/cut-release.sh` runs the release steps (`prep`, then `tag`
after the release pull request merges; see AGENTS.md), `tools/release-scripts.sh` prepares a
release and `--check` verifies one. The
CI gates in `.github/workflows/ci.yml` run on every pull request and push to `main`:

- **Shell parse + lint** — `bash -n` on every script under both modern bash and macOS's
  bash 3.2 (operators run some scripts, such as `open-ui.sh`, from a Mac), plus `shellcheck`.
  A parse error on `main` would brick `curl … | bash`, so these are blocking.
- **bash 3.2 lint** — `bash -n` accepts most bash 4 constructs because they fail only when
  the line runs, so `tools/check-bash32.sh` (maintainer-only, never shipped) finds them by
  pattern: `declare -A` and the other `declare`/`local` options 3.2 lacks, `${v,,}` and the
  other case changes, `mapfile`/`readarray`, `&>>`, `|&`, `[[ -v`, `wait -n`, negative
  subscripts and substring lengths, `exec {fd}>`, `${v@Q}` and more. CI runs it on every
  `*.sh` under Linux (mawk) and macOS (`/bin/bash` 3.2, BSD awk). Run it before you push:

  ```bash
  /bin/bash tools/check-bash32.sh $(git ls-files '*.sh')
  ```

  A line marked `# bash32-ok`, with the reason after the marker, is never reported.
- **Fixture tests** — `tools/tests/run.sh` runs the script tests in parallel under bash 5 on
  Linux, under bash 3.2 in the `bash:3.2` image and as root in the `ubuntu:24.04` image; the
  macOS `/bin/bash` 3.2 run covers the BSD userland on pushes to `main` and nightly. A
  documentation-only change skips the suite (`tools/ci-scope.sh`); a `.gitattributes` change
  does not. A failing run names each failing file and its FAIL lines on the run's summary page.
  A test that works on real system paths or accounts as root carries the line
  `# run.sh: alone` and runs after the others, one at a time. New tests go under `tools/tests/`.
- **Hardening lints** — `tools/tests/passphrase_print_test.sh` fails on any line that could
  print the BLS passphrase, and `tools/check-perl-interp.sh` on any perl call that interpolates
  a shell value into its code.
- **Release manifest** — `tools/release-scripts.sh --check` checks that `MANIFEST` matches the
  tree.
- **Node Manager UI tests** — pytest (else `python -m unittest discover -s ui -p 'test_*.py'`)
  for the server, and `ui/tests/helper_test.sh` for the privileged helper under bash 3.2 and
  bash 5.
- **Checksum integrity** — every updater-tracked file has a committed `<file>.sha256` sidecar
  that `update-scripts.sh` verifies after download. **After editing any tracked script you
  must regenerate and commit its sidecar**, or CI fails:

  ```bash
  bash tools/gen-checksums.sh
  git add '*.sha256'      # quoted: git matches sidecars at any depth
  git commit -m "chore: refresh checksums"
  ```

  `tools/gen-checksums.sh` derives its file list from the `SCRIPTS`, `UI_BUNDLE`, and
  `TESTNET_ADDONS_BUNDLE` arrays in `update-scripts.sh`, the same set `tools/release-scripts.sh`
  lists in `MANIFEST`.

Docs move with the code. When a change alters what an operator sees or does (a flag, a
prompt, a default, a status, a command), update [`OPERATOR.md`](OPERATOR.md) in the same pull
request as this README: the runbook is the path operators follow, and the README is the
reference it links into. Carry the same change into the partner guide,
[`docs/partner/mno-node-guide/mno-node-guide.md`](docs/partner/mno-node-guide/mno-node-guide.md),
bump its version and date in `docs/partner/mno-node-guide/metadata.yaml`, and regenerate the PDF
with `bash tools/build-partner-pdf.sh mno-node-guide`. The technical specification,
[`docs/partner/technical-specification/technical-specification.md`](docs/partner/technical-specification/technical-specification.md),
follows the protocol instead: refresh it with every telcoin-network release, name that release
in `protocol:` in its `metadata.yaml`, and rebuild it with
`bash tools/build-partner-pdf.sh technical-specification`; `--all` builds every document. Carry
a change to any fact the node requirements one-pagers repeat into both of them in the same
change (see "Partner documents" in [`AGENTS.md`](AGENTS.md)). Link one partner document from
another by its short link on `run.telcoin.network`, such as `https://run.telcoin.network/guide`,
never by a GitHub URL. A merge to `main` that changes `docs/partner` publishes it:
`.github/workflows/publish-partner-site.yml` starts the Publish workflow of
[tn-partner-site](https://github.com/Telcoin-Association/tn-partner-site) and waits until
`https://run.telcoin.network` serves the merged documents; a red run means it does not.
`gh workflow run publish.yml --repo Telcoin-Association/tn-partner-site --ref main` publishes by
hand, and `git fetch origin && bash tools/check-partner-site.sh --rev origin/main` tells whether
the published copy is current. Keep the README anchors that `OPERATOR.md` links to stable. In all
three files, refer to scripts, functions and flags by name, never by line number or `file:line`;
line numbers go stale with the next edit.

---

## License

Licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or
  <http://www.apache.org/licenses/LICENSE-2.0>)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or <http://opensource.org/licenses/MIT>)

at your option.

### Contribution

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion
in the work by you, as defined in the Apache-2.0 license, shall be dual licensed as above,
without any additional terms or conditions.

---

## Support

Email support@telcoin.org for questions about the Telcoin Network protocol, chain configuration, validator approval or these setup scripts.
