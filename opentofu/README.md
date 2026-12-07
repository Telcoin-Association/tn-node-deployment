# OpenTofu deployment

This directory builds the hosts of a Telcoin Network validator and its worker gateway on AWS, Google Cloud or Azure, with [OpenTofu](https://opentofu.org).
Each cloud has its own root module, `aws/`, `gcp/` and `azure/`, and you apply one of them, directly or through the Terragrunt layer in `terragrunt/`.
They share `modules/host-plan/`, which renders each host's first-boot input and the commands you run next, and `first-boot/`, the scripts cloud-init runs once on each host.
It is the preferred way to stand up a validator with its worker gateway; the runbook is [OPERATOR.md](../OPERATOR.md), and this page covers what OpenTofu does around it.
Terraform 1.9 or later still runs the roots, with the losses [Using Terraform instead](#using-terraform-instead) lists.

## Read this first

OpenTofu never sees the BLS key passphrase.
The validator's first boot only prepares the host: it mounts the data disk and installs the node scripts, and it never runs `setup-node.sh`.
You generate the keys by hand, in a shell on the validator host, with the commands `tofu output -raw next_steps` prints, and the passphrase goes from your keyboard to `setup-node.sh` on that host and nowhere else.
Nothing in the OpenTofu input, state or outputs is secret.

Both hosts install whatever node-scripts release the public installer, `https://install.telcoin.network`, serves when they boot.
This deployment needs `min_scripts_release` or newer, by default `scripts-v2.3.0`, the first release whose `setup-gateway.sh`, key generation and checks it relies on.
Until the installer serves that release, the first boot of both hosts stops at its `scripts-release` step, right after the scripts are installed: on the validator that is its last step, and on the gateway host it comes before Docker.
The log then says `The installer put the node scripts <release> on this host; this deployment needs scripts-v2.3.0 or newer. Once https://install.telcoin.network serves scripts-v2.3.0 or newer, run this script again: sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-<role>.sh`, and the console line is `TELCOIN-FIRST-BOOT <role>: FAILED at scripts-release`.
Once the release is out, run that command on each host; it starts again from the top and repeats nothing destructive.
Do not lower `min_scripts_release` to get past the step: an older release lacks what first boot and the printed commands use, such as `setup-gateway.sh --rate-limit-submissions`.

## What it builds

- One private network with one subnet, in one zone: the validator takes the subnet's 10th address and the worker gateway its 20th (`10.42.1.10` and `10.42.1.20` with the defaults).
- A validator host with a static public IPv4 for P2P (UDP 49590 and 49594 from anywhere) and a data disk, mounted at `/var/lib/telcoin` by its first boot.
  On Google Cloud with `p2p_forwarding`, the static IP is not on the VM: see [Google Cloud without an external VM IP](#google-cloud-without-an-external-vm-ip).
- Firewall rules that let the validator's RPC (TCP 8545) and health port (TCP 43174) be reached from the worker gateway's private address alone.
- A worker-gateway host with a static public IPv4 and TCP 80 and 443 open from anywhere, which runs the worker gateway in standalone mode behind Caddy for your RPC name (OPERATOR.md section 4.15).
- No TCP 22 from the internet, unless `admin_ssh_cidrs` lists networks (see [Admin access](#admin-access)).

The gateway VM is created only once `rpc_domain` is set.
Its static IP, its private address and every firewall rule exist from the first apply, so the address the RPC name points at is known before the VM boots.

`gateway_enabled = false` builds a single node with no gateway resources at all, for an observer or an RPC node.

Two more things exist only when you ask for them, on all three clouds: a store for the node-keys archive (`node_keys_backup`) and scheduled snapshots of the data disk (`data_disk_snapshots`).
[Optional backups](#optional-backups) describes both.

## Prerequisites

- OpenTofu 1.9 or later, below 2.0.
  Each root's `.terraform.lock.hcl` pins the provider release and its OpenTofu registry hashes.
- Optional: Terragrunt 1.2.3 or later, below 2.0, to run one or many validators from [terragrunt/](terragrunt/README.md).
- On AWS mainnet: the AMI ID of the NitroTPM image Telcoin provides for your Region, or `allow_no_tpm = true` (see [The TPM on AWS](#the-tpm-on-aws)).
- The cloud's CLI and credentials that OpenTofu's provider can read: the AWS CLI v2 with the Session Manager plugin, `gcloud`, or `az`.
- An account allowed to create a network, VMs, disks, static IPs and firewall rules, plus an IAM role and instance profile on AWS, a service account and instance IAM bindings on Google Cloud, and Azure Bastion when you turn it on.
- A checkout of this repository at a release tag that holds `opentofu/`.
  The roots read `first-boot/` and `modules/host-plan/` from the checkout, so the first-boot scripts are those of that tag.
- For a validator: its execution address (on mainnet its Safe) and the trusted hubs map from the Telcoin Association.
- An RPC name for the worker gateway: on mainnet the validator's default name or a name of your own, on testnet a name of your own in a domain you control.

## Deploy

### 1. The first apply

```bash
cd opentofu/aws                     # or opentofu/gcp, opentofu/azure
cp terraform.tfvars.example terraform.tfvars
${EDITOR:-vi} terraform.tfvars       # leave rpc_domain = ""
tofu init
tofu apply
```

Or run the same root through Terragrunt, which is the way to run several validators and to keep state in a bucket or encrypt it (see [terragrunt/README.md](terragrunt/README.md)).
Copy an example directory, `terragrunt/examples/aws`, `gcp` or `azure`, to a new one inside your checkout, set its `inputs` as you would `terraform.tfvars` (leave `rpc_domain = ""`) and run:

```bash
cd opentofu/terragrunt/validator-1
terragrunt apply
```

A state or a `terraform.tfvars` that a direct apply left in the root's directory is not copied into a validator directory's run: each plans against its own state and its own inputs.
In the rest of this page, `terragrunt` takes the place of `tofu` there: `terragrunt output -raw next_steps`, `terragrunt apply`.

Either way, the first apply creates the network, both static IPs, every firewall rule and the validator host; no gateway VM yet.
Then read what to do next:

```bash
tofu output -raw next_steps
tofu output session_command
tofu output tao_handoff
```

### 2. On the validator host

Open a shell with the `session_command` output's `validator` command.
On AWS it opens `sh` as `ssm-user`, on Google Cloud it logs you in as your own OS Login user, and on Azure it logs you in as `admin_username`, the login user (see [Admin access](#admin-access)).
Wait until `sudo ls /var/lib/telcoin-first-boot` shows `done`; `failed` means a step stopped, and [First boot](#first-boot) says where to look.
Run the commands of `next_steps` in order, as printed, and paste one numbered step at a time.

On AWS and Google Cloud the first step is `sudo -iu ubuntu`, which makes you `ubuntu`, the user who owns the node scripts, in a bash shell.
Run it first in every new session on the host.
Azure has no such step.
On both networks the steps after it are key generation, finalize (which writes the configuration and starts the node), the host firewall and `edit-config.sh --set gateway_upstream=<gateway private IP>`.
Key generation installs the signed node release that `node_release_tag` names (`--install-method release`), so `update-node.sh` updates the node later (see [Updating](#updating)); finalize fetches the network's pinned chain configs itself.
The firewall step comes after finalize because `firewall-setup.sh` opens the node's P2P ports, UDP 49590 and 49594, only once finalize has set up the node, and before `gateway_upstream`, which is refused until the host firewall admits the gateway.
A validator set up from an earlier `next_steps`, which printed the firewall step before finalize, has no 49590/udp and 49594/udp in `sudo ufw status`: run the printed firewall step again.

The key-generation step first checks that it runs in bash.
In any other shell, such as the `sh` that Session Manager opens, it prints `Not bash: type nothing more. Reconnect, run sudo -iu ubuntu, then this step.` and ends the session, before anything asks for the passphrase; on Azure the message says `run bash` instead.
In bash, it shows the prompt `Key passphrase (not shown):`, then `Key passphrase again (not shown):`, reads the passphrase at each without showing it, and runs key generation only when the two are the same.
An empty passphrase or two that differ end the step with one line (`The passphrase is empty: ...` or `The two passphrases differ: nothing ran. Paste this step again.`) before key generation starts.
Type the passphrase only at those prompts: a pasted step can wait for Enter, and anything typed before that Enter lands on the command line, where it is shown.
If nothing happens after you paste the step, press Enter.
Back up `node-keys/` and `node-info.yaml` offline right after it, as [Back up the keys](#back-up-the-keys) says.
Without `trusted_nodes_file`, copy the hubs map to `/etc/telcoin-first-boot/trusted-nodes.yaml` on the host (root-owned, mode 0644, at most 64 KiB) before key generation.
Without `validator_address`, the printed command holds a placeholder that `setup-node.sh` refuses; set the variable and apply again, which changes only the output.
The same goes for `node_release_tag`, whose placeholder is `vX.Y.Z-adiri` on testnet and `vX.Y.Z` on mainnet.
On mainnet the key-generation step also points at OPERATOR.md section 6 for the validator's approval, stake and activation.

### 3. The RPC name and the second apply

On mainnet, key generation prints the validator's default name, `https://v<label>.telcoin.network/`, and `node-info.yaml` advertises it from then on (OPERATOR.md section 2.12).
Send `v<label>.telcoin.network` and `tao_handoff.ipv4`, the gateway's static IP, to the Telcoin Association (TAO), which creates the A record; or create an A record for a name of your own at that address.
On testnet, create an A record for a name of your own at `gateway_public_ip`.

Once the name resolves to that address, set `rpc_domain` to it (lowercase, no `https://`, no trailing dot or slash) and apply again:

```bash
tofu apply
```

This apply creates the gateway VM (on AWS with its Elastic IP association) and changes nothing on the validator: `validator_user_data_sha256` stays the same, and the plan shows no change to the validator host.
The gateway's first boot installs Docker and the node scripts, waits up to 30 minutes for the name to reach it, enables the gateway, turns on its firewall and runs `check-node.sh`; open a shell with `session_command.gateway` and wait for `done` as on the validator.
On mainnet, the `gateway` step asks the query URL (`redirect_queries_url`, or mainnet's default) for its chain ID, and is refused until it answers chain 731: it is tried three times 60 seconds apart, and first boot ends `failed` before its `firewall` step; once that URL answers chain 731, run first boot again.

### 4. Back on the validator host

`tofu output -raw next_steps` now fills in the name.
On testnet, run its last step: `install-caddy.sh --phase=rpc-advertise --rpc-domain <rpc_domain>`, which makes `node-info.yaml` advertise the gateway, then `check-node.sh`.
Run `sudo bash /home/<login user>/telcoin-node-scripts/check-node.sh` on the gateway host too.
On mainnet run the same step; `rpc-advertise` is needed only for a name of your own, since key generation already advertises the default one (OPERATOR.md section 4.15).

## Back up the keys

Back up `node-keys/` and `node-info.yaml` right after key generation, and keep the BLS passphrase somewhere else.OPERATOR.md section 2.5 makes an archive of both in your home directory on the host and copies it off with a plain `scp` from your own machine, which these hosts do not allow as built: no TCP 22 is open from the internet unless `admin_ssh_cidrs` lists networks.
Below is one way per cloud to copy the same archive off.
Each names the account that makes the archive, because the copy logs in as one account and reads that account's home directory.
Never move the archive through the session's terminal, with `cat`, `base64` or the like: a session can be logged.
These recipes have not been run in a cloud yet; [REHEARSAL.md](REHEARSAL.md) lists each one to confirm.
Treat the archive as a secret; OPERATOR.md section 4.12 says how to restore the keys from it.

On AWS, make the archive as `ubuntu` and copy it with SSH through Session Manager, which needs sshd on the host but no open port.
In a Session Manager shell, after `sudo -iu ubuntu`, add the line of your SSH public key and make the archive:

```bash
(umask 077; mkdir -p ~/.ssh; echo '<your SSH public key line>' >> ~/.ssh/authorized_keys)
(umask 077; sudo tar -C /var/lib/telcoin -czf - node-keys node-info.yaml > ~/telcoin-keys.tgz)
```

From your own machine, with the AWS CLI, its Session Manager plugin and `ssm:StartSession` on the `AWS-StartSSHSession` document, and the region and instance ID of `session_command.validator`:

```bash
scp -o ProxyCommand="aws ssm start-session --region <region> --target %h --document-name AWS-StartSSHSession --parameters portNumber=%p" \
  ubuntu@<instance id>:telcoin-keys.tgz .
```

Back in the shell as `ubuntu`, run `shred -u ~/telcoin-keys.tgz`, then delete the key line from `~/.ssh/authorized_keys` again with an editor.
The SSH connection reaches sshd from the host itself, so neither the security group nor the host firewall stops it.

On Google Cloud, make the archive as your own OS Login user, since `gcloud compute scp` logs in as that user: before `sudo -iu ubuntu`, or after `exit` from the `ubuntu` shell.

```bash
(umask 077; sudo tar -C /var/lib/telcoin -czf - node-keys node-info.yaml > ~/telcoin-keys.tgz)
```

From your own machine, with the project and zone of `session_command.validator` (and without `--tunnel-through-iap` when that command has none):

```bash
gcloud compute scp --project <project> --zone <zone> --tunnel-through-iap <name_prefix>-validator:telcoin-keys.tgz .
```

Then, in the shell as your OS Login user, run `shred -u ~/telcoin-keys.tgz`.

On Azure with `admin_ssh_cidrs`, follow OPERATOR.md section 2.5 as written, from a machine in one of those networks: make the archive as `admin_username`, and copy and shred it with `scp <admin_username>@<validator_public_ip>:telcoin-keys.tgz .` and `ssh <admin_username>@<validator_public_ip> 'shred -u ~/telcoin-keys.tgz'`.

On Azure with Bastion only, make the archive as `admin_username` in the Bastion session.
From your own machine, open a tunnel to the validator's port 22 and leave it running; the resource ID is the `--target-resource-id` of `session_command.validator`, and any free local port of 1024 or above can stand in for 2222:

```bash
az network bastion tunnel --name <name_prefix>-bastion --resource-group <name_prefix>-rg \
  --target-resource-id <validator resource ID> --resource-port 22 --port 2222
```

In a second terminal, copy the archive, shred it on the host, then stop the tunnel with Ctrl-C:

```bash
scp -P 2222 -i <private key of admin_ssh_public_key> <admin_username>@127.0.0.1:telcoin-keys.tgz .
ssh -p 2222 -i <private key of admin_ssh_public_key> <admin_username>@127.0.0.1 'shred -u ~/telcoin-keys.tgz'
```

The tunnel needs the Standard SKU with native client support, which the root sets up with `enable_bastion`; Bastion connects from `bastion_subnet_cidr`, inside `vpc_cidr`, which the host firewall admits.

### Upload the archive to the backup store

With `node_keys_backup.enabled = true` the apply also creates a store for the archive in your own account (see [Optional backups](#optional-backups)).
Upload the archive to it from your workstation, once you have copied it there as above and before you shred it on the host; the hosts never upload it themselves.
Run `tofu output node_keys_backup` (`terragrunt output node_keys_backup`): `location` names where the archive goes and `key` the key that encrypts it there.
Your own identity must be one of `node_keys_backup.writers`, or the upload is refused.
With the names from `location`:

```bash
aws s3 cp telcoin-keys.tgz s3://<bucket>/telcoin-keys.tgz                      # AWS
gcloud storage cp telcoin-keys.tgz gs://<bucket>/telcoin-keys.tgz               # Google Cloud
az storage blob upload --auth-mode login --account-name <storage account> \
  --container-name <container> --name telcoin-keys.tgz --file telcoin-keys.tgz  # Azure
```

The archive stays a secret in the store: only `node_keys_backup.readers` should be able to read it back, and the BLS passphrase goes nowhere near it.
`retention_days` sets how long the store keeps what you upload.
To restore, download the archive and follow OPERATOR.md section 4.12.

## First boot

cloud-init runs `/usr/local/libexec/telcoin-first-boot/first-boot-validator.sh` or `first-boot-gateway.sh` once, as root, with the values of `/etc/telcoin-first-boot/first-boot.env`.
Every value is checked before anything on the host changes.

| Step | Validator | Worker gateway |
|---|---|---|
| `env` | The env file | The env file |
| `trusted-nodes` | The hubs file is readable, when one was given | |
| `apt-lock` | apt waits up to 15 minutes for the dpkg lock | The same |
| `cve-2026-31431` | The `algif_aead` modprobe line `setup-node.sh` asks for; the module unloaded if loaded | The same |
| `swap` | Swap off | The same |
| `data-disk` | Waits up to 10 minutes for the disk, keeps an ext4 filesystem and refuses any other, formats the disk ext4 only when it reads as empty (below), and mounts it by UUID with `nofail` at `/var/lib/telcoin` | |
| `node-scripts` | The installer, run as the login user, three tries | The same |
| `scripts-release` | The installed release is `min_scripts_release` or newer | The same, before Docker |
| `docker` | | Docker Engine from Docker's apt repository, its signing key checked against a pinned fingerprint first |
| `docker-service` | | The Docker daemon enabled and answering |
| `dns` | | Up to 30 minutes for `rpc_domain` to reach this host; a name that never does is logged and the boot goes on |
| `gateway` | | `setup-gateway.sh --enable --mode standalone ... --json`, up to three tries 60 seconds apart while it exits 1; exit 3 stops the boot before the firewall step |
| `firewall` | | `firewall-setup.sh --enable --ssh-from <admin_ssh_cidrs and vpc_cidr>`, which keeps 80 and 443 open for Caddy |
| `check-node` | | `check-node.sh`, its output into the log; it never stops the boot |

The validator's first boot never runs `setup-node.sh` or `firewall-setup.sh`.

The `data-disk` step keeps a disk on which `blkid -p` finds a filesystem: ext4 is mounted, and anything else stops the step with `The data disk holds no ext4 filesystem (found: <type>); it was left untouched.`
A disk on which `blkid -p` finds nothing is formatted only when it reads as empty: its size is at least 2 MiB, its first MiB, its last MiB and, on a disk of 129 MiB or more, the MiB at 128 MiB (where ext4 keeps its first backup superblock) read back in full as zeros, and `wipefs -n` finds nothing.
The zero checks read those MiB and nowhere else, so a disk whose start and end were wiped but which still holds data in between would be formatted.
In every other case the step stops with the disk untouched, and the log says what it saw and the device path:

```
First boot stopped at step data-disk: The data disk was left untouched: <what was seen>. If it is a disk you kept, do not format it: opentofu/README.md (First boot) says how to check it. If you are certain it holds nothing to keep, format it by hand (sudo mkfs.ext4 -E nodiscard <device>).
```

`<what was seen>` names the check that failed, such as `its first MiB does not read back in full as zeros`.
If it is a disk you kept, as when you run first boot again or start a new VM on the data disk, do not format it.
It does not read as blank, so it may hold your keys and chain data.
Look at it read-only first, through ext4's first backup superblock, with the device path from the message:

```bash
sudo e2fsck -n -b 32768 -B 4096 <device>
```

`-b 32768 -B 4096` is where the 4 KiB-block ext4 that first boot makes keeps its first backup superblock.
`-n` opens the disk read-only and answers no to every repair, so the command changes nothing, and it can end with `Filesystem still has errors` even when the filesystem is there.
When it finds the filesystem, it runs its five passes and ends with a count of files and blocks.
Do not repair or format the disk before you have your backup of the keys at hand; OPERATOR.md section 4.12 says how to restore them from it.

Where to look:

- `/var/log/telcoin-first-boot.log` has every step and the output of the scripts it ran; the same lines go to cloud-init's output log and to the journal (`journalctl -t telcoin-first-boot`).
- `/var/lib/telcoin-first-boot/` holds `done` or `failed` (root only); `failed` names the step and the reason.
- The last line of a run reaches the console: `TELCOIN-FIRST-BOOT <role>: ok` or `TELCOIN-FIRST-BOOT <role>: FAILED at <step>`.
  Read it without a shell with `aws ec2 get-console-output --instance-id <id> --latest --output text`, `gcloud compute instances get-serial-port-output <name> --zone <zone>` or `az vm boot-diagnostics get-boot-log --name <name> --resource-group <name_prefix>-rg`.

After a fix, run the script again with `sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-<role>.sh`, as the log says.
It starts at the top and repeats nothing destructive: a data disk that holds a filesystem, or does not read as empty, is never formatted, and its fstab line is added once.

When the gateway's name resolves late, the gateway is set up anyway and Caddy keeps asking for the certificate by itself, with growing pauses; `sudo systemctl reload caddy` starts a new attempt at once.

## Admin access

| Cloud | Way in | Notes |
|---|---|---|
| AWS | Session Manager, with no port open. | The instance role trusts `ec2.amazonaws.com` and carries only `AmazonSSMManagedInstanceCore`. `session_command` is `aws ssm start-session --region <region> --target <instance id>`. `admin_ssh_cidrs` opens TCP 22 to those networks, but the root installs no SSH key: add yours to `/home/ubuntu/.ssh/authorized_keys` from a Session Manager shell first. |
| Google Cloud | IAP TCP forwarding with OS Login (`enable_iap`, on by default). | `admin_members` get OS Login with sudo and, with `enable_iap`, the IAP tunnel on both instances, and `roles/iam.serviceAccountUser` on the hosts' service account. `gcloud compute ssh` also needs `compute.instances.get` and `compute.projects.get` on the project (`roles/compute.viewer` has both), which the root does not grant. Project-wide SSH keys are blocked, and the hosts' service account holds no roles. |
| Azure | SSH from `admin_ssh_cidrs`, Azure Bastion (`enable_bastion`), or both; the plan refuses a deployment with neither. | `admin_ssh_public_key` is installed for `admin_username` on both hosts, passwords are off, VM extensions are off and neither host has a managed identity. With Bastion, `session_command` is `az network bastion ssh ...`, with the path of your private key in place of its placeholder; without it, `ssh <admin_username>@<public IP>`. A new `admin_ssh_public_key` replaces the gateway and is ignored on the validator: rotate the validator's key on the host. |

The login user, who runs the installer and owns `~/telcoin-node-scripts`, is `ubuntu` on AWS and Google Cloud and `admin_username` on Azure (default `ubuntu`, never `telcoin`).
On Azure the session logs you in as that user, in bash.
On AWS, Session Manager opens `sh` as `ssm-user`.
On Google Cloud, `gcloud compute ssh` logs you in as your own OS Login user, whose home is not `/home/ubuntu`.
So on AWS and Google Cloud, run `sudo -iu ubuntu` first in every new session, as the first printed step does: it makes you `ubuntu`, in a bash shell in `/home/ubuntu`.
The printed commands give the scripts' full path, but the key-generation step needs bash, and commands written with `~/telcoin-node-scripts` work only as `ubuntu`.
Which user and shell each session gives, that `sudo -iu ubuntu` asks for no password, and what Session Manager does with the rest of a paste after the key-generation guard has ended the shell, have not been confirmed in a cloud yet; [REHEARSAL.md](REHEARSAL.md) lists them.
The hosts' own firewall, which the printed command turns on for the validator and first boot for the gateway, lets SSH in from `admin_ssh_cidrs` and from `vpc_cidr`, where Bastion and other tunnels inside the network connect from; on Google Cloud `firewall-setup.sh` adds IAP's range to that list by itself.

## Google Cloud without an external VM IP

Some organizations deny external IPs on VMs (the `constraints/compute.vmExternalIpAccess` policy).
With `p2p_forwarding = true` the Google Cloud root builds for that:

- Neither VM has an external IP.
- The validator's static IP stays the address peers dial (`validator_public_ip`), but it fronts external protocol-forwarding rules for UDP 49590 and 49594 that send the traffic to the validator as their target instance, without address translation.
- The gateway's static IP (`gateway_public_ip`) fronts the same kind of rules for TCP 80 and 443, so your RPC name and its certificate work as before.
- Outbound traffic from the hosts goes through Cloud NAT, so first boot, the installer and the node still reach the internet.
  Outbound P2P therefore leaves from the NAT address, not from the validator's static IP.
- Each VM must accept packets addressed to its forwarded IP, which is not an address of its network interface; Google's guest environment on the Ubuntu images normally adds the local route for it.
- A socket bound to the validator's private address does not take packets addressed to its static IP, so the key generation step of `next_steps` prints `--listener-primary /ip4/0.0.0.0/udp/49590/quic-v1` and `--listener-worker /ip4/0.0.0.0/udp/49594/quic-v1`, with a comment that says why, in place of the private address.
  The external addresses stay `validator_public_ip`, and the worker gateway still reaches the node's RPC and health port at the private address.
- Access is unchanged: IAP and OS Login (see [Admin access](#admin-access)).

Without it, each VM carries its static IP itself.
Choose it before the first apply, and read the plan before you change it on a running validator.

## Optional backups

Both are off by default, on all three clouds, because the node-keys archive and a snapshot of the data disk are copies of the node keys.
Turn one on only when you want that copy in your own account, and give it the care of the keys.

`node_keys_backup` creates a store (a bucket on AWS and Google Cloud, a container on Azure) for the archive that [Back up the keys](#back-up-the-keys) makes.
Only the principals in `writers` may upload to it and only those in `readers` may read it.
Nothing on the hosts uploads the archive: you do, from your workstation, as [Upload the archive to the backup store](#upload-the-archive-to-the-backup-store) says.
The BLS passphrase never goes into it.
The encrypted key backups that a host makes by itself are another thing: `setup-backup.sh enable` turns them on, and they need storage and a host identity of their own, set up as [docs/key-backup.md](../docs/key-backup.md) says, because `node_keys_backup` gives the hosts no access to its store.
A host gets `setup-backup.sh` with the first scripts release that holds it; `scripts-v2.3.0` does not.

`data_disk_snapshots` takes scheduled snapshots of the data disk, which the output `data_disk_snapshots.policy` names, and keeps `daily_retention` daily and `monthly_retention` monthly ones.
On Google Cloud and Azure only daily snapshots are kept, because a Compute Engine snapshot schedule runs hourly, daily or weekly and Azure Backup for disks keeps daily snapshots only: set `monthly_retention = 0` there, or the plan refuses it.
On Azure, also confirm that Azure Disk Backup supports the data disk's Premium SSD v2 type in your region.
A snapshot holds the chain data as well as the keys.

## Variables

Copy `terraform.tfvars.example` to `terraform.tfvars`; every value in it is public.
All three roots take these:

| Variable | Default | What it sets |
|---|---|---|
| `network` | `testnet` | `testnet` or `mainnet`. |
| `name_prefix` | `telcoin` | The start of every resource name, also set as a tag (a label on Google Cloud): a lowercase letter, then 1 to 20 lowercase letters, digits or `-`; on AWS not `sg-...`. |
| `gateway_enabled` | `true` | `false` builds a single node with no gateway resources. |
| `rpc_domain` | `""` | The RPC name the worker gateway serves. Empty on the first apply; setting it creates the gateway VM. Refused with `gateway_enabled = false`. |
| `admin_ssh_cidrs` | `[]` | IPv4 networks that may reach TCP 22 of both hosts, each /8 or narrower and never `0.0.0.0`, given by their network address (`198.51.100.7/24` is refused). |
| `vpc_cidr` | `10.42.0.0/16` | The private range, inside 10/8, 172.16/12, 192.168/16 or 100.64/10; on AWS from /16 to /27. |
| `subnet_cidr` | `10.42.1.0/24` | The hosts' subnet, /27 or larger, inside `vpc_cidr`. |
| `validator_instance_type` | `null` | The validator's type; null takes the defaults below. Mainnet refuses fewer than 8 physical cores or less than 32 GiB nominal. |
| `gateway_instance_type` | `null` | The gateway's type; null takes the default below. |
| `data_disk_size_gb` | `null` | 500 GiB on testnet, 2000 on mainnet; the floors are 350 and 2000. A disk can grow later but never shrink. |
| `data_disk_iops` | `null` | 15000 on testnet, 20000 on mainnet, which are also the floors. |
| `data_disk_throughput` | `null` | 300; the floors are 240 on testnet and 300 on mainnet. MiB/s on AWS and Google Cloud, MB/s on Azure; on Google Cloud at least `data_disk_iops`/256. |
| `ubuntu_version` | `26.04` | `26.04` (the default) or `24.04`, both Ubuntu Server LTS. On AWS, Canonical's own images report no NitroTPM (see [The TPM on AWS](#the-tpm-on-aws)). |
| `node_keys_backup` | disabled | An object, `{ enabled, writers, readers, retention_days }`: a store for the node-keys archive, created only with `enabled = true`. `writers` and `readers` are the principals that may upload and read it (AWS IAM ARNs, Google Cloud IAM members, Azure Microsoft Entra object IDs), and `retention_days` is 365 by default. See [Optional backups](#optional-backups). |
| `data_disk_snapshots` | disabled | An object, `{ enabled, daily_retention, monthly_retention }`: scheduled snapshots of the data disk, created only with `enabled = true`, keeping 14 daily and 12 monthly by default. See [Optional backups](#optional-backups). |
| `validator_address` | `""` | The execution address (on mainnet the Safe) in the printed key generation command; empty prints a placeholder. |
| `node_release_tag` | `""` | The node release the printed key generation installs (`--release-tag`): on testnet `vX.Y.Z-adiri`, such as `v0.18.0-adiri`; on mainnet `vX.Y.Z`, such as `v1.0.0`. Empty prints `vX.Y.Z-adiri` or `vX.Y.Z`. A tag of the other network, or a release candidate on mainnet, is refused at plan. |
| `min_scripts_release` | `scripts-v2.3.0` | The oldest node-scripts release first boot accepts on either host. |
| `trusted_nodes_file` | `""` | A local path to the trusted hubs map, written to the validator as `/etc/telcoin-first-boot/trusted-nodes.yaml` through its user data. At most 64 KiB, and it must fit the cloud's user data limit, which the plan checks: 16 KiB gzipped on AWS, one 256 KiB metadata value on Google Cloud, 65535 bytes gzipped on Azure. Empty means you copy it by hand. |
| `redirect_queries_url` | `""` | Where the gateway sends queries. An empty value selects `https://rpc.adiri.tel` on testnet or `https://rpc.telcoin.network` on mainnet. On mainnet, `setup-gateway.sh --enable` and `--refresh` ask this URL for its chain ID and refuse until it answers chain 731. The plan refuses a URL that points at the validator's RPC or readiness port (8545, 43174), or at the gateway's own ports on a loopback name. |
| `gateway_rate_limit_submissions` | `300` | Submissions a second the gateway keeps for `eth_sendRawTransaction`, 0 to 999999; 0 turns the reservation off. |

AWS:

| Variable | Default | What it sets |
|---|---|---|
| `region` | none, required | The region, such as `eu-central-1`. |
| `availability_zone` | none, required | A zone of `region`, such as `eu-central-1a` (a Local Zone is refused). It must offer both hosts' instance types; a plan that finds it does not names the zones that do. Given once and kept: the subnet and the data volume cannot move. |
| `disk_kms_key` | `""` | The ARN of a KMS key of your own (not an alias) for every volume; empty uses the account's AWS managed EBS key. Honoured at the first apply only. |
| `ami_id` | `""` | An amd64 Ubuntu image instead of Canonical's current one, which the root reads from Canonical's public SSM parameter. |
| `allow_no_tpm` | `false` | Accept a mainnet host without NitroTPM (see [The TPM on AWS](#the-tpm-on-aws)). |

Google Cloud:

| Variable | Default | What it sets |
|---|---|---|
| `project` | none, required | The project ID. |
| `region` | `us-central1` | The region of the network, the subnet and the static addresses. |
| `zone` | `null` | The zone of both hosts and the data disk; null means `<region>-a`. It must offer the validator's machine type and Hyperdisk Balanced. |
| `p2p_forwarding` | `false` | For an organization policy that denies external IPs on VMs: see [Google Cloud without an external VM IP](#google-cloud-without-an-external-vm-ip). |
| `enable_iap` | `true` | IAP TCP forwarding to TCP 22 of both hosts, from `35.235.240.0/20`. The plan refuses `false` with an empty `admin_ssh_cidrs`. |
| `admin_members` | `[]` | IAM members (`user:`, `group:`, `serviceAccount:`, `domain:`) given OS Login with sudo and the IAP tunnel. |
| `disk_kms_key` | `""` | A Cloud KMS key, `projects/P/locations/L/keyRings/R/cryptoKeys/K`, for every disk; the project's Compute Engine service agent needs `roles/cloudkms.cryptoKeyEncrypterDecrypter` on it. Empty uses Google's own key. Honoured at the first apply only. |

Azure:

| Variable | Default | What it sets |
|---|---|---|
| `subscription_id` | `null` | The subscription; null reads `ARM_SUBSCRIPTION_ID`. |
| `location` | `eastus2` | The region, which must offer zonal Premium SSD v2 disks. |
| `zone` | `"1"` | `1`, `2` or `3`. |
| `admin_ssh_public_key` | none, required | One `ssh-ed25519` or `ssh-rsa` (2048 bits or more) public key line. |
| `admin_username` | `ubuntu` | The admin user Azure creates on both hosts; never `telcoin`, `telcoin-ui`, `root` or a name Azure reserves. |
| `enable_bastion` | `false` | Azure Bastion, Standard SKU with native-client tunnelling. |
| `bastion_subnet_cidr` | `10.42.2.0/26` | `AzureBastionSubnet`, /26 or larger, inside `vpc_cidr` and apart from `subnet_cidr`. |
| `encryption_at_host_enabled` | `false` | Encrypts the VMs' caches and temporary data on the host too; the subscription needs the `EncryptionAtHost` feature. Managed disks are encrypted at rest either way; a key of your own is not offered. |

The machine defaults:

| | AWS | Google Cloud | Azure |
|---|---|---|---|
| Validator, testnet (4 cores, 32 GiB) | `m7i.2xlarge` | `c3-standard-8` | `Standard_D8s_v5` |
| Validator, mainnet (8 cores, 64 GiB) | `m7i.4xlarge` | `c3d-standard-16` | `Standard_D16s_v5` |
| Worker gateway | `m7i.large` | `e2-standard-2` | `Standard_D2s_v5` |
| Data disk | gp3 | Hyperdisk Balanced | Premium SSD v2 |
| Other types | x86_64 Nitro types | Validator: a series that takes Hyperdisk Balanced, such as C3, C3D, C4 or N4. Gateway: one that takes pd-balanced, such as E2, N2 or C3 | v5 D or E sizes with premium storage (Dsv5, Ddsv5, Dasv5, Dadsv5 and their E counterparts) |

On mainnet the plan refuses less than the node scripts' validator minimum, 8 cores, 32 GB RAM and 2000 GB of disk.
The mainnet default keeps those 8 cores and has 64 GiB, the memory of the scripts' recommended tier (16 cores, 64 GB RAM, 4000 GB disk).
On Azure, `Standard_D8s_v5` sustains 12,800 uncached IOPS and 290 MB/s, a little under the testnet disk's 15,000 and 300, and bursts to 20,000 for up to 30 minutes.

## Outputs

The three roots give the same outputs.

| Output | Value |
|---|---|
| `validator_public_ip` | The validator's static public IPv4, which peers dial. |
| `validator_private_ip` | The validator's fixed private IPv4, the gateway's upstream. |
| `gateway_public_ip` | The gateway's static public IPv4, where the RPC name's A record points; null with `gateway_enabled = false`. |
| `gateway_private_ip` | The gateway's fixed private IPv4, the only source the validator's RPC and health port admit; null with `gateway_enabled = false`. |
| `gateway_created` | Whether the gateway VM exists: true once `rpc_domain` is set. |
| `session_command` | `validator` and `gateway`, the command that opens a shell on each host; `gateway` is null until its VM exists. |
| `next_steps` | The commands to run on the validator host, in order, with this deployment's addresses. Print it with `tofu output -raw next_steps`. |
| `tao_handoff` | The DNS record the RPC name needs: `record` (`A`), `name` (null until `rpc_domain` is set), `ipv4` (the gateway's static IP) and a `note` that says what to do with it. |
| `validator_user_data_sha256` | The SHA-256 of the validator's first-boot input; the second apply leaves it unchanged. |
| `node_keys_backup` | Null unless `node_keys_backup.enabled`; then `location`, where to upload the node-keys archive, and `key`, the key that encrypts it there. |
| `data_disk_snapshots` | Null unless `data_disk_snapshots.enabled`; then `policy`, the snapshot schedule. |

## State

The roots have no backend block, so the state is a local `terraform.tfstate` in the root's directory unless you add a backend of your own beside the root.
Through the Terragrunt layer it is a local `terraform.tfstate` in each validator directory, beside its `terragrunt.hcl` and outside `.terragrunt-cache`, unless `state.hcl` (below) puts it in a bucket; a copy of a validator directory is a copy of its state.
Where to keep it is your choice.
It holds resource IDs, addresses and the rendered first-boot input, the hubs map included: all public, nothing secret.
Keep it anyway: without it OpenTofu no longer knows the resources it made, and they stay in the cloud.
`.gitignore` keeps state files and `terraform.tfvars` out of git.

The Terragrunt layer adds two opt-ins, both off until you create a file in a folder above your validator directories (see [terragrunt/README.md](terragrunt/README.md)):

- `state.hcl` generates an S3, Google Cloud Storage or Azure Blob Storage backend for every validator below it, with a state key of its own for each.
  The bucket or container must exist already.
- `encryption.hcl` turns on OpenTofu's client-side encryption of the state and of saved plans, with a passphrase you export as `TN_STATE_PASSPHRASE`.
  The passphrase is never written to a file; lose it and the state cannot be read.
  It needs OpenTofu (see [Using Terraform instead](#using-terraform-instead)).

## Updating

The node and the scripts are updated on the host, with the repository's own update scripts: `update-scripts.sh` (OPERATOR.md section 4.1) and `update-node.sh` (section 4.2) on the validator, and on the gateway host `update-scripts.sh`, then `setup-gateway.sh --refresh` when it says so (section 4.15).
Those sections write the commands with `~/telcoin-node-scripts`, which on AWS and Google Cloud is the scripts' directory only for `ubuntu`: start with `sudo -iu ubuntu` on either host.
Nothing updates them on its own.

OpenTofu never replaces the validator VM to update it.
Its boot disk holds the stored passphrase credential, which a new VM would not have, so the root ignores a newer image and any later change to the validator's first-boot input.
A change that would replace the validator VM, its data disk or a static IP, such as another zone, region or `disk_kms_key`, stops the plan at `prevent_destroy`.
A data disk can grow (`data_disk_size_gb`); then grow its filesystem on the host with `sudo resize2fs "$(findmnt -no SOURCE /var/lib/telcoin)"`.

The gateway VM holds nothing that its first boot cannot build again, so it can be replaced.
A change to its first-boot input, such as `rpc_domain`, `redirect_queries_url` or `gateway_rate_limit_submissions`, replaces it, and the new VM sets the gateway up again unattended.
A newer Ubuntu image does not replace it on its own; take one on purpose with `tofu apply -replace='aws_instance.gateway[0]'`, `-replace='google_compute_instance.gateway[0]'` or `-replace='azurerm_linux_virtual_machine.gateway[0]'`.
A new gateway VM gets a new certificate when it boots.
After a change of `rpc_domain`, advertise the new name on the validator (`install-caddy.sh --phase=rpc-advertise --rpc-domain <name>`, OPERATOR.md section 4.15).

## Teardown

The data disk, both static IPs and the validator VM carry `prevent_destroy`, so `tofu destroy` stops before it deletes anything, and so does any plan that would delete one of them (turning `gateway_enabled` off after the first apply deletes the gateway's static IP).
The data disk holds the node keys and the chain data: deleting it deletes the keys, so back up `node-keys/` and `node-info.yaml` first if you will need them (OPERATOR.md section 4.12).

- To remove only the gateway VM, set `rpc_domain = ""` and apply; its static IP stays, and the A record still points at it.
- To delete everything on purpose, as after a rehearsal, set `prevent_destroy = false` in the lifecycle blocks of the data disk, the static IPs and the validator VM in your checkout and run `tofu destroy`; or run `tofu state rm` on those resources, `tofu destroy`, and delete them in the cloud console.

## Costs

The costs are the two VMs, the data disk with its provisioned IOPS and throughput, the boot disks, both static public IPv4 addresses (billed while they exist, with a VM or without), data transfer out (P2P traffic and the gateway's replies), a KMS key of your own, Azure Bastion when it is on, and, when you turn them on, the backup store and the disk snapshots, and on Google Cloud with `p2p_forwarding` Cloud NAT and the forwarding rules.
Use the cloud's own pricing calculator for figures.

## What it does not do

- No automatic updates of the node, the scripts or the OS packages.
- One zone, one validator and one worker gateway; no second zone and no load balancer.
- No DNS records: you, or the TAO for a mainnet default name, create the A record.
- No key generation, and nothing for the BLS passphrase: no input, no secret store, no output.
- No snapshots or backups unless you turn them on: `data_disk_snapshots` and `node_keys_backup` are off by default, because a snapshot and the archive are copies of the node keys (see [Optional backups](#optional-backups)).
- No remote state backend in the roots: keeping state in a bucket, or encrypting it, is a choice of the Terragrunt layer (see [State](#state)).

## The TPM on AWS

On mainnet, key generation seals the passphrase credential to a TPM2.
The plan of a mainnet deployment checks that the image reports NitroTPM support (`tpm_support = v2.0`) and the validator's instance type supports NitroTPM, and stops otherwise, naming both.
Either set `ami_id` to a copy of the Ubuntu image registered with `--boot-mode uefi --tpm-support v2.0`, or set `allow_no_tpm = true`, which adds `--allow-no-tpm` to the printed key generation and keeps the credential encrypted with the host key alone.
Canonical's own AMIs report no `TpmSupport`, and an AMI's TPM support is fixed when it is registered.
Telcoin builds and maintains an Ubuntu 26.04 AMI registered with NitroTPM 2.0 (`uefi` boot, IMDSv2) in its own private pipeline, so the image cannot be changed through this public repository.
Set `ami_id` to the AMI ID Telcoin gives you for the Region you deploy in.
The Google Cloud and Azure roots turn a vTPM on for both hosts and have no such input.

## Using Terraform instead

Terraform 1.9 or later, below 2.0, still runs the roots, directly or through the Terragrunt layer with `TG_TF_PATH=terraform`.
What you lose:

- Client-side state encryption.
  Only the Terragrunt layer generates it, and only for OpenTofu: with Terraform nothing is generated and the state is not encrypted.
- The committed lock files.
  They pin OpenTofu registry hashes, so Terraform must regenerate them with `terraform init -upgrade`, and you lose that pinning.
- Support.
  CI and the tests run with OpenTofu only.

Everything else on this page reads the same with `terraform` in place of `tofu`.

## Checking a change

`bash tools/check-opentofu.sh` runs `tofu fmt`, `validate` and `tofu test` with mocked providers for `modules/host-plan` and each root, `terragrunt hcl fmt --check` over `terragrunt/`, then tflint and checkov, each from a Docker image pinned by digest.
It needs Docker and no cloud credentials, and runs no plan or apply outside `tofu test`.
It exits 0 when every check passed, 1 when one failed and 2 when the checks cannot run, such as with no `docker` or a Docker daemon that does not answer.
CI runs it as the `opentofu static checks` job on pull requests and pushes to `main`, not on release tags; it is not a required check.
`tools/tests/opentofu_static_test.sh` and `tools/tests/first_boot_test.sh` need neither OpenTofu nor Docker.

[REHEARSAL.md](REHEARSAL.md) has the checklists for a testnet rehearsal on each cloud.
