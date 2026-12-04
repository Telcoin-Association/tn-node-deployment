# Rehearsal checklists

Each checklist below rehearses this deployment on one cloud with the testnet (Adiri), from `tofu init` to `check-node.sh` passing on both hosts and a transaction sent through the gateway's name, and then tears it down.
[README.md](README.md) explains each step; these lists are what to tick.
A line that starts with "Confirm" names something nobody could check without a cloud account or a real host: note what you saw beside it, and report anything that differs.

## Before any cloud

- [ ] Confirm the installer serves `min_scripts_release` or newer (default `scripts-v2.3.0`): `curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | grep -m1 'TN_SCRIPTS_TAG='` names that release or a later one.
- [ ] If it names an older release, the first boot of both hosts stops at `scripts-release`: confirm once that the log says so and names the command to run again, and that the console line is `TELCOIN-FIRST-BOOT <role>: FAILED at scripts-release`, then wait for the release before going on.
- [ ] Check out this repository at the release tag, and run `bash tools/check-opentofu.sh` (it needs Docker, and exits 2 when Docker does not answer).
- [ ] `tofu version` prints 1.9 or later, below 2.0. To rehearse the Terragrunt path as well, `terragrunt --version` prints 1.2.3 or later, below 2.0.
- [ ] Have ready a testnet execution address, the current testnet release tag (OPERATOR.md section 7.1), the trusted hubs map and a BLS passphrase.
- [ ] Have ready a test name in a domain you control, whose A record you can create and delete.
- [ ] Have ready a funded testnet account and `cast` on your own machine, for the transaction at the end.

## AWS

Plan and first apply:

- [ ] `aws sts get-caller-identity` names the rehearsal account, and `session-manager-plugin --version` runs.
- [ ] `terraform.tfvars` sets `region`, `availability_zone`, `network = "testnet"`, `validator_address`, `node_release_tag`, `trusted_nodes_file` and `rpc_domain = ""`.
- [ ] Confirm `availability_zone` is required and must be a letter zone of `region`: a plan without it stops, and one with a Local Zone such as `us-west-2-lax-1a` is refused.
- [ ] Confirm m7i reports NVMe EBS as required and NitroTPM as supported: `aws ec2 describe-instance-types --instance-types m7i.large m7i.2xlarge m7i.4xlarge --query 'InstanceTypes[].[InstanceType,EbsInfo.NvmeSupport,NitroTpmSupport]'`.
- [ ] Confirm whether Canonical's stock 24.04 and 26.04 AMIs report `tpm_support = v2.0` (`aws ec2 describe-images --image-ids <ami> --query 'Images[0].TpmSupport'`, the AMI from Canonical's SSM parameter of each release); if not, a mainnet deployment needs `allow_no_tpm = true` or an `ami_id` registered with NitroTPM.
- [ ] Confirm the rehearsal account can launch the NitroTPM AMI Telcoin provides for the rehearsal Region: `describe-images` shows `v2.0`, `uefi` and `v2.0` for `TpmSupport`, `BootMode` and `ImdsSupport`, and on an `m7i.large` launched from it `systemd-creds has-tpm2` prints `yes` and the `host+tpm2` round trip of a disposable credential returns it.
- [ ] Confirm the plan of a mainnet deployment with that AMI as `ami_id` passes its TPM check, and refuses without `ami_id` or `allow_no_tpm`.
- [ ] `tofu init`, then `tofu plan`: no gateway instance, two Elastic IPs, every security group rule as README.md describes.
- [ ] `tofu apply`.

Validator first boot:

- [ ] Confirm Session Manager reaches the validator with `session_command.validator` (the SSM agent comes with Canonical's AMI and the instance profile is attached).
- [ ] Confirm the session opens `sh` as `ssm-user`: `echo "$0 $(id -un)"` names `sh` and `ssm-user`.
- [ ] Confirm the first printed step, `sudo -iu ubuntu`, asks for no password and gives `ubuntu` in bash: after it, `echo "$BASH_VERSION $(id -un)"` prints a version number and `ubuntu`, and `sudo -n true` exits 0.
- [ ] Confirm `TELCOIN-FIRST-BOOT validator: ok` reaches the console: `aws ec2 get-console-output --instance-id <id> --latest --output text`.
- [ ] `sudo ls /var/lib/telcoin-first-boot` shows `done`, and `/var/log/telcoin-first-boot.log` shows every step.
- [ ] Confirm the login user `ubuntu` existed when cloud-init's `runcmd` started: the `node-scripts` step did not stop on it.
- [ ] Confirm the data volume appeared as `/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_<volume id without the dash>`.
- [ ] Confirm the blank-disk checks (`blkid -p`, `blockdev --getsize64`, the reads of the first MiB, the MiB at 128 MiB and the last MiB, and `wipefs -n`), `mkfs.ext4`, the fstab line and the mount worked on the real disk: the log says `The data disk is blank; formatting it as ext4.`, `findmnt /var/lib/telcoin` shows ext4, and `/etc/fstab` holds one `UUID=... /var/lib/telcoin ext4 defaults,nofail 0 2` line.
- [ ] Confirm a second run formats nothing: `sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-validator.sh` logs that the disk already carries a filesystem, `/etc/fstab` still holds one line, and after `sudo reboot` the disk is mounted again.
- [ ] Confirm `DPkg::Lock::Timeout` held while unattended-upgrades ran: the log shows no dpkg lock failure.
- [ ] Confirm the Elastic IP is the host's public address from first boot: `curl -4 -s https://checkip.amazonaws.com` on the host prints `validator_public_ip`.

Validator setup:

- [ ] Confirm the guard before key generation, with no passphrase near it: open a fresh session with `session_command.validator`, do not run `sudo -iu ubuntu`, and paste the key-generation step whole. It prints `Not bash: type nothing more. Reconnect, run sudo -iu ubuntu, then this step.`, the session ends, and your own machine's prompt returns with none of the pasted lines on it; no `Key passphrase (not shown):` prompt appears anywhere. Type nothing until your prompt is back; if pasted lines reach your own shell, press Ctrl-C and note what you saw.
- [ ] Confirm a value typed at the prompt is not shown and stays out of the history, without running key generation: after `sudo -iu ubuntu`, paste the key-generation step (press Enter if nothing happens), type `not-a-passphrase` at `Key passphrase (not shown):` and press Ctrl-C instead of Enter. Nothing shows, key generation does not start, and what you type next shows again. Paste the step again, type `not-a-passphrase` at `Key passphrase (not shown):` and `not-a-passphrase-2` at `Key passphrase again (not shown):`: it prints `The two passphrases differ: nothing ran. Paste this step again.` and key generation does not start. Then `exit`, run `sudo -iu ubuntu` again, and `grep -c not-a-passphrase ~/.bash_history` prints 0. If key generation started, those keys have a passphrase anyone can read here: move `node-keys/` and `node-info.yaml` aside, as OPERATOR.md section 2.5 says, before the real run.
- [ ] Run the steps of `tofu output -raw next_steps` in order: `sudo -iu ubuntu`, key generation (its `done` event says `"ok":true`), the offline backup (README.md, Back up the keys), finalize, the firewall and `gateway_upstream`. After the firewall step `sudo ufw status` lists 49590/udp and 49594/udp.
- [ ] Confirm the key-generation step, pasted whole in `ubuntu`'s bash, either waits for Enter or shows `Key passphrase (not shown):` at once, then `Key passphrase again (not shown):`, shows nothing of what you type at either prompt, and runs key generation once: one `done` event.
- [ ] Confirm README.md's AWS copy recipe (Back up the keys) after the firewall step, with `admin_ssh_cidrs` empty and a throwaway file in place of the archive: as `ubuntu`, add your SSH public key to `~/.ssh/authorized_keys` and run `echo throwaway > ~/copy-test.txt`; the recipe's `scp`, with `ubuntu@<instance id>:copy-test.txt .`, brings the file to your own machine. Then `shred -u ~/copy-test.txt` and delete the key line.
- [ ] Confirm the opt-in backups, with `node_keys_backup = { enabled = true, writers = [<your role>], readers = [<your role>], retention_days = 1 }` and `data_disk_snapshots = { enabled = true, daily_retention = 1, monthly_retention = 1 }` applied beforehand: `tofu output node_keys_backup` and `tofu output data_disk_snapshots` are not null, `aws s3 cp copy-test.txt s3://<bucket>/copy-test.txt` from your own machine succeeds as a writer and is refused as an identity outside `writers`, the object is encrypted with the key of the output, and the snapshot policy of the output exists in the console.
- [ ] `sudo bash /home/ubuntu/telcoin-node-scripts/check-node.sh` shows the node catching up.

The name and the second apply:

- [ ] Create the test name's A record for `gateway_public_ip`, and wait until `dig +short <name>` prints that address.
- [ ] Set `rpc_domain`, then `tofu plan` shows the gateway instance and its Elastic IP association, and no change to the validator.
- [ ] `tofu apply`, and `validator_user_data_sha256` is the same as before.

Gateway first boot:

- [ ] Confirm Session Manager reaches the gateway with `session_command.gateway`, and the console shows `TELCOIN-FIRST-BOOT gateway: ok`.
- [ ] Confirm Docker's apt repository and signing key were reachable and the key's fingerprint matched the pinned one: the `docker` step passed.
- [ ] Confirm the real `install-caddy.sh --phase=gateway-check-dns`, `setup-gateway.sh --enable ... --json` and `firewall-setup.sh --enable --ssh-from ...` ran unattended as root, in that order (the `dns`, `gateway` and `firewall` steps of the log), and `curl -sS https://<rpc_domain>/health` from your own machine answers 200.
- [ ] Confirm `firewall-setup.sh --enable` on this host left 80/tcp and 443/tcp open: `sudo ufw status` lists both from Anywhere.
- [ ] Confirm the Elastic IP is the gateway's public address from first boot: `curl -4 -s https://checkip.amazonaws.com` on the host prints `gateway_public_ip`.

Finish:

- [ ] On the validator, run the last step of `next_steps` (`rpc-advertise`), then `check-node.sh` ends `All checks passed -- node is healthy and caught up` once the node has caught up.
- [ ] On the gateway host, `sudo bash /home/ubuntu/telcoin-node-scripts/check-node.sh` reports no issue: the gateway, its DNS, `https://<rpc_domain>/health` over a verified certificate and `ufw` with 80 and 443.
- [ ] From your own machine, a transaction sent with `cast send --rpc-url https://<rpc_domain>/ ...` from the funded account gets its receipt.

Tear down:

- [ ] Delete the test name's A record.
- [ ] Set `prevent_destroy = false` on the data volume, both Elastic IPs and the validator instance in the checkout, run `tofu destroy`, and check in the console that no volume, Elastic IP or instance of `name_prefix` is left.
- [ ] Put the checkout back (`git checkout -- opentofu/aws`).

## Google Cloud

Plan and first apply:

- [ ] `gcloud config get-value project` names the rehearsal project, and `gcloud auth application-default login` has run.
- [ ] Confirm `gcloud compute ssh` needs `compute.instances.get` and `compute.projects.get` on the project, which the root does not grant: your account has `roles/compute.viewer` there, or the shell fails.
- [ ] `terraform.tfvars` sets `project`, `region`, `zone`, `network = "testnet"`, `admin_members` with your account, `validator_address`, `node_release_tag`, `trusted_nodes_file` and `rpc_domain = ""`.
- [ ] Confirm `c3-standard-8` (testnet) and `c3d-standard-16` (mainnet) are offered in the zone: `gcloud compute machine-types describe <type> --zone <zone>` for each.
- [ ] Confirm against Google's documentation the machine series the instance-type descriptions name, which were written from memory: C3, C3D, C4 and N4 take Hyperdisk Balanced, N2 and E2 do not; E2, N2 and C3 take pd-balanced, C4 and N4 do not.
- [ ] `tofu init`, then `tofu plan`: no gateway instance, two static external addresses, the firewall rules as README.md describes.
- [ ] `tofu apply`.

Validator first boot:

- [ ] Confirm IAP and OS Login open a shell with `session_command.validator`.
- [ ] Confirm the session logs you in as your own OS Login user, in bash: `echo "$BASH_VERSION $(id -un)"` prints a version number and your OS Login user name, and `getent passwd "$(id -un)"` ends in `/bin/bash`.
- [ ] Confirm the first printed step, `sudo -iu ubuntu`, asks for no password and gives `ubuntu` in bash with the scripts in its home: after it, `echo "$BASH_VERSION $(id -un)"` prints a version number and `ubuntu`, and `ls ~/telcoin-node-scripts` lists the scripts. It needs `roles/compute.osAdminLogin`, which `admin_members` get.
- [ ] Confirm `TELCOIN-FIRST-BOOT validator: ok` reaches the serial console: `gcloud compute instances get-serial-port-output <name_prefix>-validator --zone <zone>`.
- [ ] `sudo ls /var/lib/telcoin-first-boot` shows `done`, and `/var/log/telcoin-first-boot.log` shows every step.
- [ ] Confirm the `ubuntu` user exists on the image at first boot: the `node-scripts` step did not stop on it.
- [ ] Confirm the Hyperdisk Balanced data disk appeared at `/dev/disk/by-id/google-tn-data` on `c3-standard-8`, and, where you can try one, on `c3d-standard-16`.
- [ ] Confirm the blank-disk checks (`blkid -p`, `blockdev --getsize64`, the reads of the first MiB, the MiB at 128 MiB and the last MiB, and `wipefs -n`), `mkfs.ext4`, the fstab line and the mount worked on the real disk: the log says `The data disk is blank; formatting it as ext4.`, `findmnt /var/lib/telcoin` shows ext4, and `/etc/fstab` holds one `UUID=... /var/lib/telcoin ext4 defaults,nofail 0 2` line.
- [ ] Confirm a second run formats nothing: `sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-validator.sh` logs that the disk already carries a filesystem, `/etc/fstab` still holds one line, and after `sudo reboot` the disk is mounted again.
- [ ] Confirm `DPkg::Lock::Timeout` held while unattended-upgrades ran: the log shows no dpkg lock failure.

Validator setup:

- [ ] Confirm, before key generation, that a value typed at the prompt is not shown and stays out of the history, without running key generation: after `sudo -iu ubuntu`, paste the key-generation step (press Enter if nothing happens), type `not-a-passphrase` at `Key passphrase (not shown):` and press Ctrl-C instead of Enter. Nothing shows, key generation does not start, and what you type next shows again. Paste the step again, type `not-a-passphrase` at `Key passphrase (not shown):` and `not-a-passphrase-2` at `Key passphrase again (not shown):`: it prints `The two passphrases differ: nothing ran. Paste this step again.` and key generation does not start. Then `exit`, run `sudo -iu ubuntu` again, and `grep -c not-a-passphrase ~/.bash_history` prints 0. If key generation started, those keys have a passphrase anyone can read here: move `node-keys/` and `node-info.yaml` aside, as OPERATOR.md section 2.5 says, before the real run.
- [ ] Run the steps of `tofu output -raw next_steps` in order: `sudo -iu ubuntu`, key generation (its `done` event says `"ok":true`), the offline backup (README.md, Back up the keys), finalize, the firewall and `gateway_upstream`. After the firewall step `sudo ufw status` lists 49590/udp and 49594/udp.
- [ ] Confirm the key-generation step, pasted whole in `ubuntu`'s bash, either waits for Enter or shows `Key passphrase (not shown):` at once, then `Key passphrase again (not shown):`, shows nothing of what you type at either prompt, and runs key generation once: one `done` event.
- [ ] After the firewall step, a new `session_command.validator` shell still opens (IAP's range is in the host's SSH sources).
- [ ] Confirm README.md's Google Cloud copy recipe (Back up the keys) after the firewall step, with a throwaway file in place of the archive: as your OS Login user, not `ubuntu`, run `echo throwaway > ~/copy-test.txt`; the recipe's `gcloud compute scp`, with `<name_prefix>-validator:copy-test.txt .`, brings the file to your own machine. Then `shred -u ~/copy-test.txt`.
- [ ] Confirm the opt-in backups, with `node_keys_backup = { enabled = true, writers = [<your member>], readers = [<your member>], retention_days = 1 }` and `data_disk_snapshots = { enabled = true, daily_retention = 1, monthly_retention = 0 }` applied beforehand: `tofu output node_keys_backup` and `tofu output data_disk_snapshots` are not null, `gcloud storage cp copy-test.txt gs://<bucket>/copy-test.txt` from your own machine succeeds as a writer and is refused as an identity outside `writers`, and the snapshot policy of the output exists in the console.
- [ ] `sudo bash /home/ubuntu/telcoin-node-scripts/check-node.sh` shows the node catching up.

The name and the second apply:

- [ ] Create the test name's A record for `gateway_public_ip`, and wait until `dig +short <name>` prints that address.
- [ ] Set `rpc_domain`, then `tofu plan` shows the gateway instance and no change to the validator.
- [ ] `tofu apply`, and `validator_user_data_sha256` is the same as before.

Gateway first boot:

- [ ] Confirm gVNIC works on the gateway's `e2-standard-2`: the host has its network and `session_command.gateway` opens a shell.
- [ ] Confirm the serial console shows `TELCOIN-FIRST-BOOT gateway: ok`.
- [ ] Confirm Docker's apt repository and signing key were reachable and the key's fingerprint matched the pinned one: the `docker` step passed.
- [ ] Confirm the real `install-caddy.sh --phase=gateway-check-dns`, `setup-gateway.sh --enable ... --json` and `firewall-setup.sh --enable --ssh-from ...` ran unattended as root, in that order (the `dns`, `gateway` and `firewall` steps of the log), and `curl -sS https://<rpc_domain>/health` from your own machine answers 200.
- [ ] Confirm `firewall-setup.sh --enable` on this host left 80/tcp and 443/tcp open: `sudo ufw status` lists both from Anywhere.

Finish:

- [ ] On the validator, run the last step of `next_steps` (`rpc-advertise`), then `check-node.sh` ends `All checks passed -- node is healthy and caught up` once the node has caught up.
- [ ] On the gateway host, `sudo bash /home/ubuntu/telcoin-node-scripts/check-node.sh` reports no issue: the gateway, its DNS, `https://<rpc_domain>/health` over a verified certificate and `ufw` with 80 and 443.
- [ ] From your own machine, a transaction sent with `cast send --rpc-url https://<rpc_domain>/ ...` from the funded account gets its receipt.

Tear down:

- [ ] Delete the test name's A record.
- [ ] Set `prevent_destroy = false` on the data disk, both static external addresses and the validator instance in the checkout, run `tofu destroy`, and check that `gcloud compute disks list` and `gcloud compute addresses list` show nothing of `name_prefix`.
- [ ] Put the checkout back (`git checkout -- opentofu/gcp`).

## Google Cloud with `p2p_forwarding`

Rehearse this once, in a project (or folder) with the organization policy `constraints/compute.vmExternalIpAccess` denying external IPs on VMs, after or instead of the Google Cloud list above; the steps that do not name the validator's address are the same.

- [ ] Confirm that without `p2p_forwarding` the plan is refused or the apply fails under the policy, so the setting is what is needed: note which.
- [ ] With `p2p_forwarding = true`, `tofu plan` shows no external IP on the validator VM, a Cloud NAT and router, two EXTERNAL forwarding rules (UDP 49590 and 49594) on the static address `validator_public_ip`, and a target instance of the validator.
- [ ] With `rpc_domain` set too, the plan shows no external IP on the gateway VM and two EXTERNAL forwarding rules (TCP 80 and 443) on `gateway_public_ip` to the gateway's target instance; after the apply the certificate is issued and `https://<rpc_domain>/` answers.
- [ ] Confirm the validator VM has no external IP after the apply: `gcloud compute instances describe <name_prefix>-validator --zone <zone> --format='value(networkInterfaces[0].accessConfigs)'` prints nothing.
- [ ] Confirm outbound goes through Cloud NAT: first boot reaches the installer and the Docker and apt repositories, and `TELCOIN-FIRST-BOOT validator: ok` reaches the serial console.
- [ ] Confirm IAP and OS Login still open a shell with `session_command.validator`.
- [ ] `tofu output -raw next_steps` prints `--listener-primary /ip4/0.0.0.0/udp/49590/quic-v1` and `--listener-worker /ip4/0.0.0.0/udp/49594/quic-v1`, and `--external-primary` and `--external-worker` on `validator_public_ip`. After finalize, `sudo ss -ulpn` on the host shows the node bound to `0.0.0.0:49590` and `0.0.0.0:49594`.
- [ ] Confirm the P2P ports answer through the forwarding rules once the node runs: from a machine outside the project, `nc -u -z -v <validator_public_ip> 49590` and `49594` (UDP gives only a weak signal, so also check on the host that peers connect, with `check-node.sh`).
- [ ] Confirm the host's own firewall lets UDP 49590 and 49594 through when a forwarded packet arrives with `validator_public_ip` as its destination: `sudo ufw status` after the firewall step lists 49590/udp and 49594/udp, and `sudo tcpdump -ni any udp port 49590` on the host shows peers' packets.

## Azure

Plan and first apply:

- [ ] `az account show` names the rehearsal subscription.
- [ ] Confirm Premium SSD v2 and the `Standard_D8s_v5` and `Standard_D16s_v5` sizes are offered in the region and zone: `az vm list-skus --location <location> --zone --output table` lists `PremiumV2_LRS` and both sizes for that zone.
- [ ] `terraform.tfvars` sets `location`, `zone`, `network = "testnet"`, `admin_ssh_public_key`, `admin_ssh_cidrs` or `enable_bastion = true`, `validator_address`, `node_release_tag`, `trusted_nodes_file` and `rpc_domain = ""`.
- [ ] `tofu init`, then `tofu plan`: no gateway VM, two static public IPs, the security rules as README.md describes.
- [ ] Confirm the Canonical image is Trusted Launch capable: `tofu apply` creates the validator VM with secure boot and vTPM on.

Validator first boot:

- [ ] Confirm `session_command.validator` opens a shell, and with `enable_bastion` that `az network bastion ssh` works.
- [ ] Confirm the session logs you in as `admin_username`, in bash, with the scripts in its home: `echo "$BASH_VERSION $(id -un)"` prints a version number and `admin_username`, and `ls ~/telcoin-node-scripts` lists the scripts.
- [ ] Confirm `TELCOIN-FIRST-BOOT validator: ok` reaches the boot log: `az vm boot-diagnostics get-boot-log --name <name_prefix>-validator --resource-group <name_prefix>-rg`.
- [ ] `sudo ls /var/lib/telcoin-first-boot` shows `done`, and `/var/log/telcoin-first-boot.log` shows every step.
- [ ] Confirm cloud-init created the admin user (default `ubuntu`) before `runcmd`: the `node-scripts` step did not stop on it.
- [ ] Confirm `/dev/disk/azure/scsi1/lun0` appears and the data disk attaches within the 10-minute wait, on 26.04 and on 24.04 (WALinuxAgent's udev rules make the link; without it the validator's first boot times out waiting for the device).
- [ ] Confirm the blank-disk checks (`blkid -p`, `blockdev --getsize64`, the reads of the first MiB, the MiB at 128 MiB and the last MiB, and `wipefs -n`), `mkfs.ext4`, the fstab line and the mount worked on the real disk: the log says `The data disk is blank; formatting it as ext4.`, `findmnt /var/lib/telcoin` shows ext4, and `/etc/fstab` holds one `UUID=... /var/lib/telcoin ext4 defaults,nofail 0 2` line.
- [ ] Confirm a second run formats nothing: `sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-validator.sh` logs that the disk already carries a filesystem, `/etc/fstab` still holds one line, and after `sudo reboot` the disk is mounted again.
- [ ] Confirm `DPkg::Lock::Timeout` held while unattended-upgrades ran: the log shows no dpkg lock failure.
- [ ] Confirm what the testnet size gives the data disk: `Standard_D8s_v5` caps uncached disk IOPS at 12,800, below the 15,000 the disk is provisioned with (Azure's size documentation, or a read test on `/var/lib/telcoin` with a tool such as `fio`).

Validator setup:

- [ ] `tofu output -raw next_steps` has no `sudo -iu` step: step 1 is key generation, and its guard line says `run bash`.
- [ ] Run the steps of `tofu output -raw next_steps` in order: key generation (its `done` event says `"ok":true`), the offline backup (README.md, Back up the keys), finalize, the firewall and `gateway_upstream`. After the firewall step `sudo ufw status` lists 49590/udp and 49594/udp.
- [ ] Confirm the key-generation step, pasted whole in bash, either waits for Enter or shows `Key passphrase (not shown):` at once, then `Key passphrase again (not shown):`, shows nothing of what you type at either prompt, and runs key generation once: one `done` event.
- [ ] Confirm README.md's Azure copy recipe (Back up the keys) with `admin_ssh_cidrs`, after the firewall step, with a throwaway file in place of the archive: as `admin_username`, run `echo throwaway > ~/copy-test.txt`; from a machine in those networks, `scp <admin_username>@<validator_public_ip>:copy-test.txt .` brings it over, and `ssh <admin_username>@<validator_public_ip> 'shred -u ~/copy-test.txt'` removes it.
- [ ] Confirm README.md's Bastion copy recipe the same way with `enable_bastion`, after the firewall step, with `~/copy-test.txt` made again as `admin_username`: with the recipe's `az network bastion tunnel ... --resource-port 22 --port 2222` running, `scp -P 2222 -i <private key of admin_ssh_public_key> <admin_username>@127.0.0.1:copy-test.txt .` in a second terminal brings the file over, and `ssh -p 2222 -i <private key of admin_ssh_public_key> <admin_username>@127.0.0.1 'shred -u ~/copy-test.txt'` removes it.
- [ ] Confirm the opt-in backups, with `node_keys_backup = { enabled = true, writers = [<your object ID>], readers = [<your object ID>], retention_days = 1 }` and `data_disk_snapshots = { enabled = true, daily_retention = 1, monthly_retention = 0 }` applied beforehand: `tofu output node_keys_backup` and `tofu output data_disk_snapshots` are not null, `az storage blob upload --auth-mode login --account-name <storage account> --container-name <container> --name copy-test.txt --file copy-test.txt` from your own machine succeeds as a writer and is refused as an identity outside `writers`, and the snapshot policy of the output exists in the portal.
- [ ] Confirm the platform address 168.63.129.16, which network security groups do not filter, reaches nothing on the RPC ports but the node itself: `sudo ufw status` admits 8545 and 43174 from the gateway's private address only.
- [ ] `sudo bash /home/<admin_username>/telcoin-node-scripts/check-node.sh` shows the node catching up.

The name and the second apply:

- [ ] Create the test name's A record for `gateway_public_ip`, and wait until `dig +short <name>` prints that address.
- [ ] Set `rpc_domain`, then `tofu plan` shows the gateway VM and no change to the validator.
- [ ] `tofu apply`, and `validator_user_data_sha256` is the same as before.

Gateway first boot:

- [ ] Confirm `session_command.gateway` opens a shell, and the boot log shows `TELCOIN-FIRST-BOOT gateway: ok`.
- [ ] Confirm Docker's apt repository and signing key were reachable and the key's fingerprint matched the pinned one: the `docker` step passed.
- [ ] Confirm the real `install-caddy.sh --phase=gateway-check-dns`, `setup-gateway.sh --enable ... --json` and `firewall-setup.sh --enable --ssh-from ...` ran unattended as root, in that order (the `dns`, `gateway` and `firewall` steps of the log), and `curl -sS https://<rpc_domain>/health` from your own machine answers 200.
- [ ] Confirm `firewall-setup.sh --enable` on this host left 80/tcp and 443/tcp open: `sudo ufw status` lists both from Anywhere.

Finish:

- [ ] On the validator, run the last step of `next_steps` (`rpc-advertise`), then `check-node.sh` ends `All checks passed -- node is healthy and caught up` once the node has caught up.
- [ ] On the gateway host, `sudo bash /home/<admin_username>/telcoin-node-scripts/check-node.sh` reports no issue: the gateway, its DNS, `https://<rpc_domain>/health` over a verified certificate and `ufw` with 80 and 443.
- [ ] From your own machine, a transaction sent with `cast send --rpc-url https://<rpc_domain>/ ...` from the funded account gets its receipt.

Tear down:

- [ ] Delete the test name's A record.
- [ ] Set `prevent_destroy = false` on the data disk, both static public IPs and the validator VM in the checkout, run `tofu destroy`, and check that `az group show --name <name_prefix>-rg` finds no group.
- [ ] Put the checkout back (`git checkout -- opentofu/azure`).

## On any cloud, once

- [ ] Confirm Ubuntu 24.04 still works: with `ubuntu_version = "24.04"` the plan names a 24.04 image, the first boot of the validator ends `done`, and the data disk step passes as on 26.04.
- [ ] Confirm the Terragrunt path: copy `terragrunt/examples/<cloud>` to a new directory in the checkout, set its `inputs` as in the checklist above, and `terragrunt plan` shows the same resources as `tofu plan` of the root; `terragrunt apply` builds them, and `terragrunt output -raw next_steps` prints the same commands. The `trusted_nodes_file` path, given with `get_terragrunt_dir()`, reaches the validator.
- [ ] Confirm `terragrunt run --all plan` from a folder holding two validator directories (with different `name_prefix` values) plans both.
- [ ] Confirm a `state.hcl` (from the cloud's `state.hcl.example`, pointing at a bucket you created) makes `terragrunt init` use that backend with a key per directory, and that `terragrunt init -migrate-state` moves existing local state into it.
- [ ] Confirm client-side encryption with OpenTofu: with `encryption.hcl` and `TN_STATE_PASSPHRASE` set, the state in the backend (or `terraform.tfstate`) is an encrypted document and not readable JSON; a run without `TN_STATE_PASSPHRASE` stops before anything is planned; with `migrate_from_unencrypted = true` an existing unencrypted state is read and written encrypted, and with it `false` afterwards a plain state is refused.
- [ ] Confirm that with `TG_TF_PATH=terraform` and Terraform 1.9 or later the layer generates no `encryption.tf` and the plan still runs, with `terraform init -upgrade` regenerating the lock file.

- [ ] Confirm Caddy gets the certificate by itself when the A record appears late: with a name whose record you create only after the gateway has booted, the `dns` step logs its warning after 30 minutes and the boot goes on, `https://<name>/health` answers once the record resolves, and `sudo systemctl reload caddy` starts a new attempt at once.

## Mainnet

A mainnet deployment prints the testnet steps with mainnet's values: key generation installs a signed mainnet release (`vX.Y.Z`, `node_release_tag`), finalize fetches the mainnet chain configs at their pinned tag, and the firewall, `gateway_upstream` and the check follow as on testnet.
No mainnet deployment has been rehearsed with these steps yet: the "Confirm" lines below are unchecked.

- [ ] The installer serves `min_scripts_release` or newer, as above.
- [ ] `network = "mainnet"`, `validator_address` set to the Safe, `node_release_tag` set to the current mainnet release (OPERATOR.md section 2.3), the default machine types (8 cores, 64 GiB); on AWS the plan's TPM check passes, or `allow_no_tpm` or `ami_id` is set.
- [ ] The first apply and the validator's first boot end `done`.
- [ ] Confirm key generation installs the release (`INSTALL_METHOD=release` in `/etc/telcoin/.node-meta`), ends `"ok":true` and prints the default name, `https://v<label>.telcoin.network/`.
- [ ] `node-keys/` and `node-info.yaml` are backed up offline.
- [ ] Confirm finalize gets the mainnet chain configs by itself, with no `--genesis-dir`, and starts the node; after the firewall step `sudo ufw status` lists 49590/udp and 49594/udp, and `gateway_upstream` is accepted.
- [ ] `v<label>.telcoin.network` and `tao_handoff.ipv4` went to the TAO, or a name of your own points at `gateway_public_ip`.
- [ ] Once the name resolves, `rpc_domain` is set and the second apply creates the gateway host, whose first boot ends `done` once the query URL (`redirect_queries_url`, or mainnet's default) answers chain 731; until then the `gateway` step is refused and first boot ends `failed` (README.md, Deploy, step 3). Its log may hold `setup-gateway.sh`'s warning that the network could not be confirmed, since no node answers yet.
- [ ] `sudo bash <dir>/setup-gateway.sh --status` on the gateway host shows the image `lib/gateway.sh` pins for mainnet (`GW_MAINNET_IMAGE_PIN`, the worker gateway of telcoin-network `v1.0.0`).
- [ ] The name and the certificate check out: `curl -sS https://<name>/health` from your own machine answers 200, and `check-node.sh` on the gateway host reports DNS and the https probe as OK.
- [ ] The last printed step on the validator: `rpc-advertise` only for a name of your own, then `check-node.sh` shows the node catching up.
- [ ] Confirm `update-node.sh` (OPERATOR.md section 4.2) takes the validator as a release install: it does not stop with its refusal of an `existing` install.
- [ ] The validator's approval, stake and activation follow OPERATOR.md section 6.
