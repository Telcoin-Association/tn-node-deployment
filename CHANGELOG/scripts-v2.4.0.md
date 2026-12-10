# scripts-v2.4.0 (not released yet)

<!-- release: remove this paragraph when the release is cut, and give the title its month -->
`scripts-v2.4.0` will follow `scripts-v2.3.0`. It is not cut yet. This note collects what has
merged into `main` since `scripts-v2.3.0`; `update-scripts.sh` and the installer keep installing
`scripts-v2.3.0` until the release is tagged. Its serial and dates are set then, and its number
may still change.

So far it holds automatic encrypted backups of a node's keys, and the nodes a closed install
trusts by default. A validator, observer or worker gateway encrypts its keys on the host to public
recipients the operator chooses (post-quantum `age1pq1` or X25519 keys) and uploads only the
ciphertext to storage the operator chooses, when the keys change and at least every 30 days.
Nobody else, the Telcoin Association included, can decrypt the archives.

A closed install trusts the nodes and bootstrap servers its network publishes, after the
operator's own, and a genesis validator dials the other genesis validators at start. Mainnet
publishes `trusted_nodes.yaml` and `committee_peers.yaml` at `v1.0.0`, so a closed mainnet install
trusts the 17 published nodes there, 7 trusted nodes and 10 bootstrap servers.

It also holds an OpenTofu deployment of a validator and its worker gateway on AWS, Google Cloud
or Azure, with a Terragrunt layer for client-side state encryption, an opt-in backup of the node
keys, opt-in snapshots of the data disk and Ubuntu 26.04 as the default image; a check that a
mainnet worker gateway's query URL answers chain 731; checks of a gateway host's public side and of
a mainnet validator behind a worker gateway in `check-node.sh`; and three fixes to
`firewall-setup.sh --p2p-committee auto`.

It also holds a fix. A mainnet host with a TPM2 whose libtss2 libraries are missing gets them
installed (or a refusal that names them) instead of a refusal that offers only `--allow-no-tpm`
(#102).

It also holds maintainer tooling: a helper that moves the `tn-p2p-allow-sync` pin in
`lib/common.sh` to a release it has verified first, and changes to CI and the fixture-test
runner. Nothing a host installs changes with them, and `update-scripts.sh` does not track
`tools/`.

## What changed

### setup-backup 1.0.2, lib/backup 1.1.1 and lib/tn-key-backup 1.2.0

- `setup-backup.sh enable --role validator|observer|gateway --node-name NAME --destination REMOTE --recipients-file FILE`
  turns backups on. It downloads age v1.4.0 and rclone v1.76.0 from their GitHub releases into
  `/usr/local/lib/telcoin/backup`, never `/tmp`, installs each only when its archive's sha256
  matches the pin in `lib/backup.sh`, checks every recipient with that age, writes the settings
  and starts `telcoin-key-backup.path`, `.timer` and `.service`, then runs the first backup.
  That first run always uploads a new archive, also when nothing changed: after you move the
  store, or when it lost the archive, `enable` with the same options puts one there now.
- A validator or observer backs up `node-keys/` and `node-info.yaml`; a gateway backs up
  `/etc/telcoin/gateway/` and, behind Caddy, Caddy's data dir. The BLS passphrase is never in an
  archive.
- The destination is any rclone remote: Amazon S3, Google Cloud Storage, Azure Blob Storage, or
  storage in your own server room. The upload uses the host's own identity and skips every read,
  list and head request, so an identity that may only add objects is enough. S3 Object Lock is
  optional (`--s3-object-lock-mode`, `--s3-object-lock-retain-days`) and works only with an `:s3`
  path or a remote of `type = s3` in `/etc/telcoin/backup/rclone.conf`: other storage ignores
  it, so `enable` and the run refuse it there.
- The destination holds no credential: `enable` and the run refuse every option that rclone
  1.76.0 marks as a password or as sensitive, such as `pass`, `bearer_token`, `api_key`,
  `sse_customer_key`, `client_id` and `tenant_id`, which `backup.env`, the journal and `status`
  would show to every user of the host. `account`, `sse_kms_key_id`, `host`, `user` and `url`
  stay allowed. A stored credential goes in a remote in `/etc/telcoin/backup/rclone.conf` (root
  0600).
- A local path or mounted share as the destination (`/mnt/backups/<node>` or
  `:local:/mnt/backups/<node>`) is made by `enable` (root, 0700) when it is missing, and the
  backup service may write there and nowhere else. `enable` refuses such a path under `/tmp`,
  `/var/tmp`, `/home`, `/root` or `/run/user`, which the service cannot use, and a remote in
  `rclone.conf` of `type = local` or an alias of a local path: give the path itself. It also
  refuses a path in a directory that belongs to the node scripts, which `remove-node.sh` or
  `disable` removes or removes files from: the backup's own `/var/lib/telcoin-key-backup` and
  `/usr/local/lib/telcoin/backup`, the node's data dir (`/var/lib/telcoin` and the one given
  with `--data-dir`), `/etc/telcoin`, `/usr/local/libexec/telcoin`, `/opt/telcoin`,
  `/opt/telcoin-source`, `/var/log/telcoin`, `/var/backups/telcoin` and the other directories
  `docs/key-backup.md` section 4 lists. It checks the path as written and as the file system
  resolves it, so a symlink cannot lead around a check (a symlink to `/` included), also for a
  path that does not exist yet, and refuses a path it cannot resolve, or any path while a
  directory of that list cannot be resolved, naming that directory.
- There are no default recipients. `enable` refuses fewer than `--min-recipients` (default 2),
  and a recipient that age refuses (a key with a typo), by its line number, before it writes the
  settings.
- The recipients are age public keys, all post-quantum (`age1pq1...`, hybrid ML-KEM-768 +
  X25519, what `age-keygen` makes in age 1.4) or all X25519 (`age1...`): age refuses to mix
  them, and so does the backup. Post-quantum keys are built to resist a future quantum computer
  opening an archive someone kept. Before an upload the run checks one stanza of that kind per
  recipient in the archive's header.
- A run that finds the role's files, the recipients, the destination, the Object Lock settings
  and `rclone.conf` unchanged since the last upload uploads nothing (`unchanged`), until that
  upload is 30 days old (half the Object Lock days when that is shorter, at least one day): then
  it uploads a new archive, so a store that lost its archive gets one again and, with an Object
  Lock of 3 days or more, a locked archive exists as long as the host is up and the runs succeed.
  With 1 or 2 days, for up to about a day and an hour (1 day) or an hour (2 days) no archive is
  locked. A run refuses a cleartext `node-keys/bls.key`, a missing `bls.kw`, and anything in
  `node-keys/` that is not a regular file or directory.
- The scheduled run uses only the age and rclone that `enable` installed: when either is missing
  or unusable, every run fails and says to run `enable`.
- `setup-backup.sh detect` reports the cloud the host runs in and the identity rclone would sign
  in with. The destination is always given, never guessed. `status` and `run` check and back up
  now; `status` names the version of the runner that made the last run and, when this checkout
  holds another one, says to run `enable` again with the same options. `disable` removes the
  backups from the host, and the uploaded archives stay. It never deletes archives: in
  `/var/lib/telcoin-key-backup` and `/usr/local/lib/telcoin/backup` it removes only the files the
  backup put there, follows no symlink, and removes each directory only when nothing else is
  left in it. A directory that still holds something, such as the archives of a destination
  inside it on a host set up before `enable` refused that, stays: `disable` warns, names the
  destination (when it is there) or up to three of the files, and exits 0, and its last line
  names what went and which directory stays. Move the files out, then remove the directory
  yourself. A second `disable` is safe: it removes nothing more and warns again.
- [docs/key-backup.md](../docs/key-backup.md) is the operator guide: storage for each cloud and
  on premises, restore, changing recipients, exit codes, and what a compromised host can and
  cannot do.
- A host that turned backups on from `main` before this release runs `enable` again with the
  same options once it has these scripts (`update-scripts.sh` prints the command): until then it
  runs the old runner, and with a local path as the destination every run fails.

### update-scripts 2.2.4

- `update-scripts.sh` updates `setup-backup.sh`, `lib/backup.sh` and `lib/tn-key-backup.sh`.
- After an update that changes `lib/tn-key-backup.sh` or `lib/backup.sh` on a host with key
  backups on, it prints the `setup-backup.sh enable` command to run again with the same options
  (they are in `/etc/telcoin/backup/backup.env`); until then the host runs the old runner and
  tools. It never runs the command itself.

### remove-node 2.3.1

- `remove-node.sh` turns the encrypted key backup off when it removes the keys the backup reads
  (`DELETE` typed in the menu, `--json --scope keys`, the leftover removal), before they go, or
  the worker gateway a gateway-role backup reads, before the gateway goes, the way
  `setup-backup.sh disable` does; uploaded archives are not touched.
  Left on, the backup would fail on every run once the keys are gone.
  While the keys stay (Enter at the `DELETE` prompt, `--scope service` or `--scope data`) the
  backup stays on and keeps backing them up, and the run says so and prints
  `sudo bash setup-backup.sh disable --yes`.
  On a host with a second node unit, the backup is turned off too when it reads the keys being
  removed; a backup of another data dir stays and the run says so. When the key deletion takes
  `/etc/telcoin` and with it the settings of a backup that stays, the run says so and prints the
  `setup-backup.sh enable` command that sets it up again.
- The `DELETE` warning names `/etc/telcoin/backup/rclone.conf` when it is there, since the key
  deletion removes it with `/etc/telcoin`. A run that finishes a removal that stopped part way
  lists the key backup when it reads what is left or when its `backup.env` is missing or does not
  say what it reads, and turns it off. When the removal of the backup ends early (a signal, an
  error in the library), the run warns and prints `sudo bash setup-backup.sh disable --yes`.
- A directory of the backup that holds anything besides its own files, archives included,
  stays, as with `disable`, and with `--json` the warning is a `warn` event.

### check-node 2.4.1

- A host where Caddy fronts a worker gateway gets a section `Checking the worker gateway's public edge (Caddy)...` after the gateway section (OPERATOR.md section 4.15).
  `/ready` not 200 while the gateway runs is a warning on a node host, and an issue on a host with no node, whose one job is to take transactions to the validator.
  The name's DNS comes from `install-caddy.sh --json --phase=gateway-check-dns`: a name that does not resolve is an issue, and one that resolves to an address that is neither the host's nor local is a warning.
  `GET https://<name>/health` through Caddy on the host (`curl --resolve <name>:443:127.0.0.1`) must answer 200 over a verified certificate, else an issue with its fix; with `openssl` on the host, a certificate that expires within 14 days is a warning, since Caddy's own renewal is failing.
  `ufw` must be active and allow 80/tcp and 443/tcp from anywhere, else an issue naming `firewall-setup.sh --enable`; reading it needs root.
  One information line says that the cloud's own firewall rules cannot be seen from the host.
- Fix for a mainnet validator behind a worker gateway: with `GATEWAY_UPSTREAM` in `.node-meta`, the `--healthcheck` on the node line is the gateway's readiness port, which `edit-config.sh --set gateway_upstream` sets, and check-node failed it as the testnet health monitor.
  It now reports it as OK (`--healthcheck <value> on the node line serves the worker gateway at <upstream> (GATEWAY_UPSTREAM), not the testnet health monitor`); `ENABLE_HEALTHCHECK_MONITOR=true` stays an error, and so does the flag without `GATEWAY_UPSTREAM`.
  A `GATEWAY_UPSTREAM` set more than once gets a warning that whether `--healthcheck` on the node line serves a gateway was not checked; `ENABLE_HEALTHCHECK_MONITOR=true` is still an error then.
- On a mainnet validator with `GATEWAY_UPSTREAM`, a `node-info.yaml` that advertises anything but an `https` URL with no WebSocket URL is now an error that counts as an issue, because transactions forwarded to the validator fail; elsewhere it stays information.
- On mainnet, a node whose stake status is Staked, Pending Activation, Active or Pending Exit gets a section `Checking admission (mainnet validator)...` after the epoch and committee report (OPERATOR.md section 2.9).
  Its admission mode is `ADMISSION_MODE` in `.node-meta`, else `admission.mode` in `network-config`, else unset, which the node runs as Open.
  Any mode but closed is a warning that names `edit-config.sh --set admission=closed`, which alone trusts the published trusted nodes and bootstrap servers, with the operator's own map when one is recorded; it never counts as an issue.
  The warning adds `--set trusted_nodes=default` when trusted nodes are set to none, and asks for menu 13 (Refresh chain configs) first when `/etc/telcoin/chain-configs/mainnet` lacks the pinned `trusted_nodes.yaml` or `bootstrap_servers.yaml` or holds another file, as on a host set up by `scripts-v2.3.0`, where `edit-config.sh` refuses the admission edit until menu 13 installs them.
- Fix for a sandbox directive reported missing from a unit that has it: under `set -o pipefail` a pipeline into `grep -q`, or into an `awk` that exits on its first match, failed when the reader exited before the producer's last write (SIGPIPE, status 141); the reader now gets a here-string of the captured output.

### firewall-setup 2.4.1

- Fix for `--p2p-committee auto` ending with exit 0 while the installed `tn-p2p-allow-sync` is not the pinned version.
  At its end `auto` now checks the installed tool against the pin: another version (an older tool left by a failed download, for example) is one error line that names both versions and the rerun, and the exit status is 1 where it would have been 0, because the timer's runs will not turn the mode on or resync it until the tool is the pin; an exit 2 or 3 stays.
- Fix for the commands a timer run prints, which named the engine copy instead of the scripts checkout (OPERATOR.md section 2.10).
  `auto` now writes the checkout it ran from to `/var/lib/telcoin-p2p-committee/checkout`, so the commands a timer run prints name that checkout, or `~/telcoin-node-scripts` when there is no usable record.
  A path with a character other than ASCII letters, digits and `. _ / @ + -`, or longer than 1024 characters, is not recorded: `auto` removes an older record and says so.
  The engine copy takes the record only from a one-line regular file in a directory that is root-owned up to `/`, and uses it only in the commands it prints.
- Fix for an operator's `--p2p-committee off` with the mode off already: it removed the timer, the service, the runner, the engine copy and `/var/lib/telcoin-p2p-committee` without making the host baseline again, so the next AIDE check reported that change.
  It now makes the host baseline again when the runner or the copy went.
- Fix for the repair named when `/etc/telcoin/trusted-nodes.yaml` is a symbolic link, a directory or a FIFO, which the allowlist floor refuses: it named `edit-config.sh --set trusted_nodes=FILE` (or `none`), which `edit-config.sh` refuses for a map that is not a regular file.
  The error now says to remove it (`sudo rm -r -- /etc/telcoin/trusted-nodes.yaml`) and then run `edit-config.sh --set trusted_nodes=default` (the published nodes alone), `trusted_nodes=FILE` (a map of your own) or `trusted_nodes=none`.
- The warning for an allowlist floor with no address also names `--set trusted_nodes=default` for a closed mainnet node, which installs the published trusted nodes and bootstrap servers.

### lib/gateway 2.5.0

- On mainnet, `setup-gateway.sh --enable` and `--refresh` ask the `--redirect-queries` URL for `eth_chainId`, waiting up to 5 seconds for each answer (`--enable` asks twice, before its confirmation and again under its lock), before anything on the host changes; `--status` and `--remove` never ask, testnet and devnet runs ask nothing, and with `--no-redirect-queries` there is no URL to ask.
  The URL can be another node than the upstream `setup-gateway.sh` already asks, and a mainnet gateway must not send queries to another chain.
  An answer of chain 731 passes without a word.
  Another chain, an error or no answer refuses `--enable` and `--refresh` with exit 1 and nothing changed: `--redirect-queries must answer eth_chainId with chain 731; give a reachable read RPC for mainnet. Nothing was changed.`
  An OpenTofu mainnet gateway host's first boot is refused at its `gateway` step the same way, which it tries three times, 60 seconds apart, before it stops.
- `setup-gateway.sh` is unchanged and keeps its version.

### OpenTofu deployment

- New `opentofu/`: root modules for AWS, Google Cloud and Azure that build a validator host and a worker-gateway host in one private network (`opentofu/README.md`, OPERATOR.md section 2.13).
  The tool is OpenTofu (`tofu`); the modules also stay valid for Terraform >= 1.9, which runs them without the client-side state encryption and the committed lock files' pinning (OPERATOR.md section 2.13 lists what Terraform loses).
  A first apply builds the network, both static IPs, every firewall rule and the validator host; a second apply, once `rpc_domain` is set, creates the gateway host and leaves the validator alone.
- The validator's first boot mounts the data disk and installs the scripts, and stops there: the operator generates the keys from the commands the `next_steps` output prints, so the BLS passphrase never enters OpenTofu, its state or the hosts' user data.
- First boot formats the validator's data disk only when it has shown the disk readable and empty: `blkid -p` finds nothing (exit 2), the disk is at least 2 MiB, its first MiB, its MiB at 128 MiB (on a disk of 129 MiB or more) and its last MiB read back in full as zeros, and `wipefs -n` exits 0 and prints nothing.
  `blkid -p` also exits 2 for a disk it could not read and for an ext4 disk whose primary superblock is damaged, so that answer alone is never taken as blank.
  A disk that carries a filesystem is kept, and one that is not ext4 is refused.
  In every other case first boot stops at its `data-disk` step with the disk untouched, and its message names what it saw, where `opentofu/README.md` says how to check a disk you kept, and the `mkfs.ext4` command for a disk you are certain holds nothing.
- On AWS and Google Cloud the session opens as another user than the one who owns the node scripts (`ssm-user` in `sh` under Session Manager, the operator's own OS Login user on Google Cloud), so the printed steps start with `sudo -iu ubuntu`, which makes the operator `ubuntu` in a bash shell, first in every new session on the host.
  On Azure the session is the admin user's, who owns the scripts, and there is no such step.
  The header says to paste one numbered step at a time.
- The key-generation step starts with a guard that ends a shell that is not bash before anything asks for the passphrase (`Not bash: type nothing more. Reconnect, run sudo -iu ubuntu, then this step.`, on Azure `run bash` in place of `run sudo -iu ubuntu`).
  In bash it asks at the prompt `Key passphrase (not shown):` and reads the passphrase without showing it; two comment lines say to type it only at that prompt and to press Enter if nothing happens after the paste, because a passphrase typed before that Enter lands on the command line.
- `opentofu/README.md` "Back up the keys" has a copy recipe for each cloud, because OPERATOR.md section 2.5's `scp user@SERVER_IP` does not reach these hosts by default.
- The gateway host sets itself up unattended: Docker from Docker's apt repository with its signing key checked against the fingerprint `setup-node.sh` pins, `setup-gateway.sh --enable --mode standalone` behind Caddy, `firewall-setup.sh --enable` and `check-node.sh`.
- Both hosts install the release the installer serves, and stop at their `scripts-release` step on one older than `min_scripts_release`, `scripts-v2.3.0` by default, with the command that runs first boot again once the installer serves it.
- The deployment was converted from Terraform to OpenTofu plus Terragrunt.
  `opentofu/terragrunt/` is the only place OpenTofu-only features, such as client-side state encryption, are generated; the roots and `opentofu/modules/host-plan` use no OpenTofu-only syntax.
  Terraform >= 1.9 still runs the roots but loses the state encryption, the lock files' pinning (they hold OpenTofu registry hashes, so Terraform regenerates them with `terraform init -upgrade`) and support, because CI and the tests run OpenTofu only.
  Without a `state.hcl`, the Terragrunt layer keeps a validator's state as `terraform.tfstate` in the validator's own directory, beside its `terragrunt.hcl`, not inside `.terragrunt-cache`, where `--source-update`, a cleared cache or a moved checkout would lose it.
  A validator directory applied with the earlier `root.hcl` on `main` carries its state over with `terragrunt init -migrate-state` (`opentofu/terragrunt/README.md`, "State kept in the cache by an earlier root.hcl").
  Terragrunt copies no state file, variable file (`*.tfvars`, `*.tfvars.json`) or `backend.tf` from `opentofu/` into a validator's cache, so a validator added beside a root applied directly plans against its own state, without the root's state or variable files.
- New opt-in `node_keys_backup` (`enabled`, `writers`, `readers`, `retention_days`) on all three roots, with an output of the same name, backs up the node keys.
  See `opentofu/README.md`.
- New opt-in `data_disk_snapshots` (`enabled`, `daily_retention`, `monthly_retention`) on all three roots, with an output of the same name, takes daily snapshots of the validator's data disk, and monthly ones on AWS (Google Cloud and Azure refuse `monthly_retention` other than 0).
- New `p2p_forwarding` input on the Google Cloud root only.
  See `opentofu/README.md`.
- The default image of all three roots is now Ubuntu 26.04.
  On AWS a mainnet validator boots the NitroTPM image Telcoin builds and provides (`ami_id`); that build is not part of this repository.
- `opentofu/` is not shipped to hosts: `update-scripts.sh` does not track it and it has no `.sha256` sidecars.
  `tools/check-opentofu.sh` and the CI job `opentofu static checks` (pull requests and pushes to `main`, not a required check) run its static checks (`tofu fmt`, `tofu validate`, `tofu test` and `terragrunt hcl fmt --check`, with tflint and checkov), and `opentofu/REHEARSAL.md` lists what a rehearsal on each cloud must confirm.

### setup-node 2.1.10

- On a mainnet host whose TPM2 lacks only its libtss2 libraries, and where they cannot be
  installed (see lib/common 2.2.16), setup without `--allow-no-tpm` stops in the pre-flight with a
  message that names the three packages and the `apt-get` command that installs them, and says
  `--allow-no-tpm` is only for a host with no TPM2. Before, the message offered only
  `--allow-no-tpm`.
- On a closed install whose network pins `trusted_nodes.yaml` or `bootstrap_servers.yaml`, setup
  writes as `trusted_nodes` the operator's entries, then the entries of the pinned
  `trusted_nodes.yaml` they do not name, then those of the pinned `bootstrap_servers.yaml`, each
  file read from the chain-config directory and checked against its pin before the chain configs
  are copied (this repository's #105 and #106).
- The merge leaves out this node's own key and keeps the operator's entry for a key named twice.
  A published entry that lists more workers than the node runs keeps the ones it runs; one that
  lists fewer is left out with a warning. Maps that give one key two network keys, one network
  key two keys, or another key one of this node's network keys stop setup, since the node
  refuses them at start: the merged map and `network-config` are not written, and the node is
  not started or restarted.
- The merged map is checked as the operator's is, by its size, its shape and the release that
  runs the node, and installed as `/etc/telcoin/trusted-nodes.yaml`; `TRUSTED_NODES_FILE` names
  it, or is empty when nothing goes in.
- The operator's map given with `--trusted-nodes FILE` is kept apart as
  `/etc/telcoin/trusted-nodes.local.yaml` (`TRUSTED_NODES_LOCAL_FILE`), so every later run merges
  again from it and the current pins. On a host set up by an older release, the map
  `TRUSTED_NODES_FILE` named is taken as that copy once.
- `--trusted-nodes default` keeps the published nodes alone and needs an admission mode.
  `--trusted-nodes none` trusts no node at all, the published ones included, needs no mode and is
  recorded as `TRUSTED_NODES_LOCAL_FILE=none`, which later runs keep.
- A genesis validator of a closed install, whose BLS key is under `authorities` of the pinned
  `committee.yaml`, takes the pinned `committee_peers.yaml` as its bootstrap peers map when no
  `--bootstrap-peers` is given, so it dials the other validators at start, and the map is written
  as `committee_peers` when it passes the committee check. A genesis validator with another
  bootstrap map is told how to take the published one. Every other node keeps
  `bootstrap_servers.yaml`, and when that is its map an ordinary line says that `committee_peers`
  is not written, in place of the warning that the map lacks the genesis validators.
- A closed install prints the number of privileged peers per swarm past the 25 the node's
  connection reserve is sized for, as a warning past 64, and a count that cannot be made is a
  warning too; nothing is dropped for the count.
- The mainnet warning for a closed install with no trusted node comes after the merge and names
  `--trusted-nodes default`, so a `--json` keygen no longer prints it.
- Open and grace installs, and a network that pins neither published file (testnet), get the
  operator's map alone, as before.
- `scripts-v2.3.0` pins neither `trusted_nodes.yaml` nor `committee_peers.yaml`, so a closed
  mainnet install by it trusts no node unless the operator passed `--trusted-nodes`, takes the
  bootstrap servers as its bootstrap peers map when no `--bootstrap-peers` was given, and writes
  no `committee_peers`. Once such a host takes these scripts, its next setup run or menu 13,
  which fetch the two files, merges the published nodes in and keeps the bootstrap peers map it
  recorded. A map its operator passed with `--trusted-nodes` is read back once as the operator's
  copy, so its entries come first, and a genesis validator there is told how to take
  `committee_peers.yaml`.

### edit-config 2.2.6

- On a mainnet host whose TPM2 lacks only its libtss2 libraries, and where they cannot be
  installed, `--reseal` and the BLS passphrase menu's "Seal the credential again" and "Change the
  stored passphrase" refuse without `--allow-no-tpm` with the message setup prints, in place of
  one that offered only `--allow-no-tpm`. The passphrase change adds `Passphrase unchanged.`
- `--set trusted_nodes=` and menu 12 take a path, `default` or `none`, as setup's
  `--trusted-nodes` does: a path is kept as the operator's copy,
  `/etc/telcoin/trusted-nodes.local.yaml`, `default` removes that copy, and `none` removes both
  maps and trusts no node, the published ones included.
- The map the node runs with is merged again, as setup merges it, on a `trusted_nodes` edit, an
  `admission` edit, a `bootstrap_peers` edit with a mode recorded and, on a network that pins
  `trusted_nodes.yaml` or `bootstrap_servers.yaml`, the chain-config refresh (menu 13).
- In mode closed the merge adds the pinned published files from
  `/etc/telcoin/chain-configs/<network>/`, each checked against its pin first. An edit that finds
  one missing or changed is refused and names menu 13. Open and grace keep the operator's map
  alone.
- On a host set up by an older release, the first edit that merges keeps the map
  `TRUSTED_NODES_FILE` named as the copy and records `TRUSTED_NODES_LOCAL_FILE` before it writes
  the merged map, and does not restart the node when it changes nothing the node reads. A menu 13
  run stopped once the chain configs are copied leaves that record in place, and the edit is
  refused when a copy with other bytes is already there.
- The refresh merges before it copies the chain configs into the data dir, so a refused merge
  leaves them unchanged; once they are copied it puts nothing back. A new pin for one of the
  published files alone is now something to refresh.
- A genesis validator switched to closed is told to run `--set bootstrap_peers=` with the pinned
  `committee_peers.yaml`, and its launch line is not changed: edit-config never changes the
  bootstrap peers map on its own.
- After each merge a closed node prints the number of privileged peers as setup does, and on
  mainnet one with no trusted node gets setup's warning, naming `--set trusted_nodes=default`.
- The menu and the config display show the operator's map beside the installed one.

### lib/common 2.2.16

- When `systemd-creds has-tpm2` fails on a host whose TPM2 is there but whose libtss2 libraries
  are missing (a `-libraries` line and no `-firmware` or `-driver` line, or with no output its
  exit status; `tn_tpm2_libs_missing`), `tn_credential_key` prints `TPM2 found but its libtss2
  libraries are missing: installing <packages>.` and installs `libtss2-esys-3.0.2-0t64`,
  `libtss2-rc0t64` and `libtss2-mu-4.0.1-0t64` with `DEBIAN_FRONTEND=noninteractive apt-get
  install -y -q -o DPkg::Lock::Timeout=120 --no-install-recommends`, its output discarded. After a
  failed install it runs `apt-get update` and the install once more. It then asks `has-tpm2` again
  and returns `host+tpm2` when that passes. It installs nothing when `TN_TPM_LIBS_INSTALL=0`,
  when it does not run as root or when `apt-get` is missing. When the TPM2 stays unusable it
  warns with the message of `tn_tpm_libs_text`, which names the packages and the `sudo apt-get
  install --no-install-recommends` command and says `--allow-no-tpm` is only for a host with no
  TPM2. Then, as before, it refuses on mainnet without `--allow-no-tpm`, and goes on with `host`
  on testnet, on devnet and with `--allow-no-tpm`. The host audit (`setup-node.sh --audit`,
  `check-node.sh --audit`) reports such a host as the warning `TPM2 present but the libtss2
  libraries are missing: sudo apt-get install --no-install-recommends <packages>`, where it
  printed `no usable TPM2 (credentials rest on the host key)` as information.
- The explorer links are `https://adiri.telscan.xyz` on testnet and `https://telscan.xyz` on
  mainnet; both were `https://telscan.io`. The documents name both addresses of each network:
  `https://adiri.telscan.io` and `https://adiri.telscan.xyz` for the testnet,
  `https://telscan.io` and `https://telscan.xyz` for mainnet.
- `trusted_nodes.yaml` and `committee_peers.yaml` join `bootstrap_servers.yaml` as optional files
  of a network's pinned chain configs. A pinned file is fetched from the chain-config tag, checked
  against its pin and installed in `/etc/telcoin/chain-configs/<network>/`; a tag that carries
  one of the three with no pin for it is refused with nothing installed.
- The mainnet pins are the sha256 of `chain-configs/mainnet/trusted_nodes.yaml` and
  `chain-configs/mainnet/committee_peers.yaml` at `v1.0.0`, so a mainnet install or refresh
  fetches six files. The testnet pins are empty, as `v0.16.0-adiri` carries neither file.
  `ui/test_mainnet_flag.py` requires both mainnet pins while `TN_MAINNET_ENABLED` is 1.
- New `tn_trusted_nodes_merge`, the merge setup-node and edit-config share,
  `tn_genesis_authority`, which tells whether a BLS key is a genesis validator, and
  `tn_privileged_peers_check`.
- New `tn_trusted_nodes_pin`, `tn_committee_peers_pin`, `tn_chain_config_extra_pin`,
  `tn_chain_config_extra_check` and `tn_chain_config_extras_check`; `tn_bootstrap_servers_check`
  keeps its arguments, messages and return codes.
- `_tn_node_info_flat` reads past a byte order mark on the first line of `node-info.yaml`.
- Fix for `tn_docker_local_digest` and `tn_docker_holds_digest` missing a digest the image
  holds: under `set -o pipefail` a pipeline whose reader exited before the producer's last write
  failed (SIGPIPE, status 141); the reader now gets a here-string of the captured output.

### Node Manager UI 2.1.6

- `NETWORK_PUBLIC_RPC` lists `https://rpc.telcoin.network` for mainnet (chain 731); the list was
  empty. On a mainnet node the UI reads the node's `getValidator` record from that endpoint once
  its `eth_chainId` answers chain 731, the same check as on every network. The "Network Block"
  and "Consensus Lag" cards show that endpoint's block and the node's lag against it. Before, a
  mainnet node's role came from the node itself or the saved answer, and both cards showed a
  dash. Run `sudo bash ui/install-ui.sh --update` when update-scripts prints it.

### tools/pin-p2p-allow.sh

`bash tools/pin-p2p-allow.sh TAG`, run on the maintainer's machine, does what the pin recipe did
by hand (#110):

1. Checks with `gh` that release `TAG` of `Telcoin-Association/tn-p2p-allow-sync` is published
   and not a draft, and that its `release.yaml` run of the release event completed with
   conclusion `success` and a green `verify-release` job. A release published with
   `GITHUB_TOKEN` starts no such run; the helper then prints the
   `gh workflow run release.yaml ... -f mode=verify` dispatch and takes the green run's URL as
   `--run-url URL` (the run, or one of its attempts or jobs). The run must have verified `TAG`:
   the release-event run of `TAG`, or a `verify` dispatch from `main` whose `verify-release` log
   shows `RELEASE_TAG: TAG`; a run of another tag, of another workflow or of another repository
   is refused. `--no-run-check` skips `gh`, and the commit message then says the run was not
   checked.
2. Downloads `SHA256SUMS` and `SHA256SUMS.asc` from the release over https and verifies the
   signature against `lib/release-keys` with the functions a host runs (`_tn_release_keyring`,
   `_tn_release_sig_ok`), so a key that is not in the repository cannot pin.
3. Checks that `SHA256SUMS` has the shape the installer takes, one tarball line and nothing
   else, and that it names the `x86_64-unknown-linux-musl` tarball.
4. Downloads that tarball the same way, within the limits a host sets (64 MiB, 600 s), and
   checks that its sha256 is the one of its line and that it holds exactly `tn-p2p-allow-sync`,
   `LICENSE-APACHE`, `LICENSE-MIT` and `NOTICE` (`tn_release_extract_binary`, the host's member
   check). A release without the tarball cannot be checked (exit 2); other bytes or other files
   are refused. The binary is not run; each host still checks its `--version`.
5. Rewrites the two `readonly` lines `TN_P2P_ALLOW_VERSION` and `TN_P2P_ALLOW_TARBALL_SHA256`
   of `lib/common.sh` and nothing else. A pin that already holds both values is left alone;
   `TAG` pinned with another hash is refused. The new content goes into a file beside
   `lib/common.sh` that is renamed over it, so a full disk or an interrupt leaves the file as it
   was.
6. Lists the lines of `README.md`, `OPERATOR.md` and `CHANGELOG.md` that name the old tag,
   reminds about the `COMMON_VERSION` bump, and prints the
   `chore(lib): pin tn-p2p-allow-sync TAG` commit message with the release URL and the run URL.

`--check` verifies the pin `lib/common.sh` holds (steps 2 and 3) and writes nothing, the first
step of a review. `--release-dir DIR` reads `DIR/TAG/SHA256SUMS`, its `.asc` and the tarball
offline, `--base-url URL` names another https host, and `--common FILE` edits the pin lines of
another file. With `TN_RELEASE_KEYS_DIR` set (the test hook) and no `--release-dir`, every URL on
the published release's host is refused, whatever its path and however the host is spelled, and
the commit message names the keys directory used. The helper
leaves `lib/common.sh.sha256` alone: the `chore(release)` commit refreshes the
sidecars with `tools/gen-checksums.sh`. bash 3.2 safe; nothing under `tools/` is
updater-tracked.

CI's release manifest job and the publish workflow run `tools/pin-p2p-allow.sh --check`, so a
pin whose hash is not the signed release tarball's fails the pull request and the release
instead of every host's install.

`tools/tests/pin_p2p_allow_test.sh` runs the helper under `tools/tests/run.sh` against a
synthetic release and keys under `TN_TEST_TMP`: the usage refusals, an offline move and its
re-run, `--check`, a bad signature, a key that is not in the keyring, an extra `SHA256SUMS`
line, a release with no x86_64 tarball, a tarball with other bytes or another file, a missing
release, a `gh` stand-in for the draft, the missing run, the unfinished run, the failed run, the
missing `verify-release` job and a run of another tag, workflow or repository, URLs on the
published host under `TN_RELEASE_KEYS_DIR`, a write that stops part way, and the https path
through a `curl` stand-in. Every case leaves the real `lib/common.sh` unchanged.

### CI and the fixture runner

- A new job, `fixture tests (Ubuntu 24.04 root)`, runs the suite as root in the digest-pinned
  `ubuntu:24.04` image, so the updater's rollback, edit-config's restore, the storage
  migration's backups and the naming migration are tested in CI; they skipped in the other
  jobs.
- A failing fixture job names each failing file and its FAIL lines on the run's summary page
  (`::error::` annotations, ten at most), readable without a login.
- Every job of `ci.yml` times out, after 10 to 60 minutes, instead of holding the runner for six
  hours.
- `tools/tests/run.sh` fails a test file that exits 0 without its summary line, and prints the
  sums of checks, failures and skipped checks over all files.
- `tools/tests/run.sh` runs a test file marked `# run.sh: alone` after the others, one at a
  time. The tests that, as root, work on the real `/opt/telcoin`, `/etc/telcoin`,
  `/run/telcoin`, `/var/log` or accounts carry the mark, so in the root job they no longer
  collide or skip a case when the runner starts them side by side.
- A change to `.gitattributes` no longer counts as documentation only: the tag archive the
  installer takes applies it.

## New keys, flags and exit codes

- `setup-backup.sh`: 0 done, 1 refused (nothing changed; for a recipient that age refuses, age
  and rclone may be installed and nothing else), 2 a step failed, 3 installed but the first backup
  failed (see `status`). `status` exits 0 when backups are on and healthy, 1 when
  they are off or unhealthy.
- The backup run (`/usr/local/libexec/telcoin/tn-key-backup run`, logged to the journal): 0
  uploaded or unchanged, 1 refused (nothing uploaded), 2 failed.
- `firewall-setup.sh --p2p-committee auto` also exits 1 when the installed `tn-p2p-allow-sync` is
  not the pin at its end, where it would have exited 0.
- `/var/lib/telcoin-p2p-committee/checkout`: the scripts checkout `auto` last ran from (root,
  0644, one line), which a timer run names in the commands it prints.
- `setup-node.sh --trusted-nodes` takes `default` or `none` beside a file, and `edit-config.sh
  --set trusted_nodes=` and menu 12 take `default` beside a path and `none`.
- `.node-meta` records `TRUSTED_NODES_LOCAL_FILE`: the operator's copy,
  `/etc/telcoin/trusted-nodes.local.yaml`, `none`, or empty. `TRUSTED_NODES_FILE` names the
  merged map, `/etc/telcoin/trusted-nodes.yaml`, or is empty.
- `lib/common.sh`: `TESTNET_TRUSTED_NODES_SHA256`, `MAINNET_TRUSTED_NODES_SHA256`,
  `TESTNET_COMMITTEE_PEERS_SHA256` and `MAINNET_COMMITTEE_PEERS_SHA256`, and
  `TN_PRIVILEGED_PEERS_SIZED` (25) and `TN_PRIVILEGED_PEERS_MAX` (64).
- `TN_TPM_LIBS_INSTALL=0` in the environment: `tn_credential_key` does not install missing
  libtss2 libraries, and warns, refuses or goes on as it does when the install fails.
- `tools/pin-p2p-allow.sh` (maintainer tooling): 0 ok, 1 refused, 2 the check could not run.
- `tools/tests/run.sh` (maintainer tooling) exits 1 also when a file exits 0 without its summary
  line (`exit 0, no summary line`), and under `GITHUB_ACTIONS=true` ends with an `::error::`
  line per failing file.

## Refusals and warnings you may now see

| Message (shortened) | What to do |
|---|---|
| `The installed tn-p2p-allow-sync reports "<version>", not the pin <pin>, so the timer's runs will not turn P2P committee mode on or resync it until the tool is the pinned version; run: sudo bash <dir>/firewall-setup.sh --p2p-committee auto` (`firewall-setup.sh --p2p-committee auto`, exit 1 where it would be 0) | The pinned tool could not be installed, and a line above says why. Fix that and run the command again. |
| `This checkout's path is not recorded for the timer's runs, so the commands they print name ~/telcoin-node-scripts instead. ...` (`firewall-setup.sh --p2p-committee auto`, information) | The commands the timer's runs print then name `~/telcoin-node-scripts`: run them with this checkout's path in its place (in quotes, when it holds a space). For them to name this checkout, keep it at a path the line allows, and run `auto` from it again. |
| `The gateway's /ready is not 200, so it refuses transactions (503): ...` (`check-node.sh` on a gateway host with no node, issue) | Run `check-node.sh` on the validator host; before a mainnet validator runs this is expected. |
| `DNS: <name> does not resolve, so nobody reaches the gateway by its name; ...` (`check-node.sh` on a gateway host, issue) | Point the name's A record at the gateway host's static public IP. |
| `GET https://<name>/health through Caddy on this host got ... instead of 200` (`check-node.sh` on a gateway host, issue) | Follow the line under it: for a TLS or certificate error, the A record and TCP 80 and 443 from anywhere; else `setup-gateway.sh --status` and `journalctl -u caddy`. |
| `The certificate for <name> expires <date>, within 14 days. ...` (`check-node.sh` on a gateway host, warning) | Caddy's renewal is failing: see `journalctl -u caddy`. |
| `ufw is not active, ...` or `ufw does not allow 80/tcp ... from anywhere; ...` (`check-node.sh` on a gateway host, issue) | `sudo bash <dir>/firewall-setup.sh --enable`. |
| `node-info.yaml advertises RPC ..., ws ...; a mainnet validator behind a worker gateway must advertise the gateway's https URL and no ws URL, ...` (`check-node.sh`, issue) | `install-caddy.sh --phase=rpc-advertise --rpc-domain <name>`. |
| `This node is <status> on mainnet, but its admission mode is <mode> (from <source>); ...` or `... no admission mode is set, so it runs Open; ...` (`check-node.sh`, warning) | Run the commands the warning names, through Grace on a running node (OPERATOR.md section 2.9): `edit-config.sh --set admission=closed` alone trusts the published trusted nodes and bootstrap servers, with your own map if you set one; the warning adds `--set trusted_nodes=default` or menu 13 only where that edit alone would not. |
| `/etc/telcoin/trusted-nodes.yaml is <a symbolic link, a directory, a named pipe (FIFO), ...>, where the P2P committee allowlist floor reads only a regular file, so the floor was not captured. To repair it, remove it (sudo rm -r -- /etc/telcoin/trusted-nodes.yaml) and install the map again, or drop it: ...` (`firewall-setup.sh --p2p-committee`, error; the repair is new) | Remove it as the line says, then run `edit-config.sh --set trusted_nodes=default` for the published nodes alone, `trusted_nodes=FILE` for a map of your own, or `trusted_nodes=none`, and then `firewall-setup.sh --p2p-committee sync`. |
| `The P2P committee allowlist floor holds no address: ... or a trusted nodes map (--set trusted_nodes=FILE, or on a closed mainnet node --set trusted_nodes=default for the published trusted nodes and bootstrap servers).` (`firewall-setup.sh --p2p-committee`, warning; the last command is new) | Give the node one of the maps the line names; on a closed mainnet node, `--set trusted_nodes=default` is enough. |
| `--redirect-queries must answer eth_chainId with chain 731; give a reachable read RPC for mainnet. Nothing was changed.` (`setup-gateway.sh --enable` and `--refresh` on mainnet) | Once the URL answers `eth_chainId` with chain 731 from the gateway host, run it again. To give another URL, run `setup-gateway.sh --enable` with the full set of options: `--refresh` keeps the stored URL and refuses `--redirect-queries`. |
| `The installer put the node scripts <release> on this host; this deployment needs scripts-v2.3.0 or newer. ...` (OpenTofu first boot) | Once the installer serves `scripts-v2.3.0` or newer, run the command the line names on each host. |
| `First boot stopped at step data-disk: The data disk was left untouched: <what was seen>. If it is a disk you kept, do not format it: opentofu/README.md (First boot) says how to check it. If you are certain it holds nothing to keep, format it by hand (sudo mkfs.ext4 -E nodiscard <device>).` (OpenTofu first boot of the validator) | Check a disk you kept as `opentofu/README.md` ("First boot") says. Only for a disk you are certain holds nothing, run the `mkfs.ext4` command the line names, then first boot again: `sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-validator.sh`. |
| `line <N> of <file> is a recipient that age refuses (<first 20 characters>...): check it for a typo; the recipients, backup.env and the units were not changed` (`setup-backup.sh enable`, exit 1) | The key has a typo (its checksum does not match). Copy it again from the key holder's `age-keygen -y` output and run `enable` again. |
| `DESTINATION carries a credential or an account detail (<option>); keep it in /etc/telcoin/backup/rclone.conf (root 0600) and name its remote instead` (`setup-backup.sh enable`, exit 1; the backup run, refused) | Move the option into a remote in `/etc/telcoin/backup/rclone.conf` and run `enable` again with that remote's name in `--destination`. |
| `S3_OBJECT_LOCK_MODE works only with an S3 destination: ...` (`setup-backup.sh enable`, exit 1; the backup run, refused) | Run `enable` again without `--s3-object-lock-mode` and `--s3-object-lock-retain-days`, and turn on the storage's own retention. |
| `DESTINATION <dir> is under /tmp or /var/tmp, ...`, `DESTINATION <dir> is under /home, /root or /run/user, ...`, `DESTINATION / would let the backup service write to the whole file system; ...` or `a local DESTINATION must be an absolute path without . or .. parts: <dir>` (`setup-backup.sh enable`, exit 1) | Give a directory such as `/mnt/backups/<node>`. |
| `DESTINATION <dir> would put the archives in <tree>, which belongs to the node scripts: remove-node.sh or setup-backup.sh disable removes it or files in it; ...`, `DESTINATION <dir> resolves to <path> and would put the archives in <tree>, ...`, `DESTINATION <dir> resolves to <path>, under /tmp or /var/tmp, ...` (or `under /home, /root or /run/user, ...`), `DESTINATION <dir> resolves to /, ...`, `DESTINATION <dir> cannot be resolved: a part of it is a file or a broken symlink, or cannot be entered; ...` or `DESTINATION <dir> cannot be checked against <tree>, which belongs to the node scripts, because <tree> cannot be resolved: ...` (`setup-backup.sh enable`, exit 1) | Give a directory such as `/mnt/backups/<node>`, outside the directories `docs/key-backup.md` section 4 lists and not reached through a symlink into one. When the refusal names a directory that cannot be resolved, fix or remove the broken symlink or file there. |
| `<dir> stays: it holds the backup destination <destination>, and removing it would delete the archives there. Move the archives out of it, then remove <dir> yourself.`, or `<dir> stays: it holds files setup-backup.sh did not install there (<up to three files>). Move them out of it, then remove <dir> yourself.` (`setup-backup.sh disable`, exit 0, and `remove-node.sh`, warning; a `warn` event with `--json`) | Move the files out, then remove the directory yourself. Running `disable` again is safe. |
| `DESTINATION <dest> names a remote in /etc/telcoin/backup/rclone.conf that writes to a local path, ...` (`setup-backup.sh enable`, exit 1) | Give the path itself as `--destination`, such as `/mnt/backups/<node>`. |
| `the destination directory <dir> could not be made; nothing else was changed` (`setup-backup.sh enable`, exit 2) | The line above says why, for example a parent directory that is not root's alone. Fix it or give another path. |
| `the pinned age or rclone executable is missing or unusable; run setup-backup.sh enable` (the backup run, failed; `status` and the journal) | Run `enable` again with the same options. |
| `runner: <version> (this checkout has <version>)` and `run setup-backup.sh enable again with the same options to install it` (`setup-backup.sh status`) | Run `enable` again with the same options. |
| `The key backup runner or its library changed, and this host still runs the old runner and tools. Run enable again with the same options (they are in /etc/telcoin/backup/backup.env):` (`update-scripts.sh`, information) | Run the `setup-backup.sh enable` command it prints, with the options the backup was enabled with in place of `...`. |
| `setup-backup.sh or its library is not beside this script, so the encrypted key backup stays on ...; run update-scripts.sh, then: sudo bash setup-backup.sh disable --yes` (`remove-node.sh`, warning) | Run `update-scripts.sh`, then the `disable` command. |
| `The encrypted key backup was not removed completely (<reason>); finish with: sudo bash setup-backup.sh disable --yes`, or `(exit <status>)` when the removal ended early (`remove-node.sh`, warning) | Run the command. |
| `Encrypted key backup kept: the node keys stay and it goes on backing them up; turn it off with: sudo bash setup-backup.sh disable --yes` (`remove-node.sh`, information; a `log` event with `--json`) | Nothing, while you keep the keys for a reinstall; run the command when they need no backup any more. |
| `The encrypted key backup stays on, but its settings in /etc/telcoin/backup (backup.env, recipients, rclone.conf) went with /etc/telcoin, so each run fails; ...` (`remove-node.sh`, warning) | Run `setup-backup.sh enable` with the options the backup had, or `setup-backup.sh disable --yes` when you no longer want it. |
| `systemd-creds cannot use this host's TPM2 because the libtss2 libraries are missing: install them with "sudo apt-get install --no-install-recommends <packages>" and run this again. --allow-no-tpm is only for a host with no TPM2.` (every script that makes the passphrase credential, warning; on mainnet without `--allow-no-tpm` the script refuses, and `setup-node.sh` and `edit-config.sh`'s `--reseal` and passphrase change print it again as the error) | Run the `apt-get` command it names, then run the script again. The script tried that install itself unless `TN_TPM_LIBS_INSTALL=0` was set, it did not run as root or the host has no `apt-get`, and hid the install's output, so running the command by hand shows why it failed. |
| `TPM2 present but the libtss2 libraries are missing: sudo apt-get install --no-install-recommends <packages>` (`setup-node.sh --audit` and `check-node.sh --audit`, warning, exit 1) | Run the command it names. |

- A chain-config tag with a published file these scripts do not pin: `<tag> carries
  chain-configs/<network>/<file>, but these scripts pin no sha256 for it; nothing was installed.`
- Maps the node would refuse at start: `Trusted nodes: <key>… has network key <a>… for its
  primary in <file1> and <b>… in <file2>; the node refuses to start with both. ...`, and the same
  for one network key under two keys or this node's own network key.
- The warning `Trusted nodes: <key>… of <file> runs <M> worker(s) and this node runs <N>; the
  node refuses a trusted entry without every worker id it runs, so this entry is left out.`
- From setup, `The <network> chain configs at <tag> publish <file>, whose nodes a closed install
  trusts, and <dir> has no pinned copy of it (see above). ...` and, on a closed genesis validator,
  `The <network> chain configs at <tag> publish the genesis validators' peer map in
  committee_peers.yaml, and <dir> has no pinned copy of it (see above). ...`
- From edit-config, `the pinned <file> is missing or changed in <dir>; run menu 13 (Refresh Chain
  Configs) first`, `TRUSTED_NODES_LOCAL_FILE in .node-meta names <file>, which is missing; set
  trusted_nodes to the map again, or to none, first` and, on a host set up by an older release,
  `TRUSTED_NODES_FILE in .node-meta names <file> as your trusted nodes map (a host set up by an
  older release), but /etc/telcoin/trusted-nodes.local.yaml already exists and differs from it:
  ...`; from menu 13, `The trusted nodes map was not merged again (see above). Chain configs
  unchanged.`
- The warning `<P> privileged peers on each swarm: ... At two connections each that is more than
  the 128 connections a swarm holds, so the node cannot keep all of them connected at once. ...`
- From setup and edit-config, the warning `cannot count the privileged peers: <reason>`.
- On mainnet, the warning `Admission closed with no trusted nodes: ... Mainnet validators are
  expected to trust the published trusted nodes and bootstrap servers: run with --trusted-nodes
  default, or --trusted-nodes <hubs>.`, which edit-config words with `--set trusted_nodes=default`.

## Left open

- age, rclone and systemd together on a real host, and live write-only uploads to S3 (with
  Object Lock and KMS), Google Cloud Storage and Azure Blob Storage, are not yet verified.
- `setup-node.sh` and `setup-gateway.sh` do not offer backups yet; the deployment templates,
  the heartbeat and `check-node.sh` do not report on them yet.
- Straight after an `auto` that resynced a mode that was on with a tool that is not the pin, and
  so exits 1, the `Auto:` line of `--p2p-committee status` still shows `mode on, exit 0`; the next
  timer run records `tool-mismatch`.
- `check-node.sh` cannot see a cloud's security groups, firewall rules or network security groups;
  it says so on a gateway host.
- The OpenTofu deployment's points that need a cloud account or a real host, listed in
  `opentofu/REHEARSAL.md`, are not confirmed yet.
- The data-disk rule, the `sudo -iu ubuntu` step and the key-generation step's guard and prompt
  were shown only locally: the fixtures, the OpenTofu tests with mocked providers, a replay of
  the rendered key-generation step in `dash` and `bash` on a pty, and the disk rule against image
  files with the real `blkid`, `wipefs`, `dd` and `mkfs.ext4`. Not shown anywhere: that
  `ssm-user` and an OS Login user can run `sudo -iu ubuntu` without a password, what Session
  Manager does with the rest of a paste after the guard has ended the shell, the disk rule on a
  real cloud block device, and the copy recipes of `opentofu/README.md` "Back up the keys".
- The printed steps assume that one numbered step is pasted at a time. On a terminal that
  brackets pastes, a paste that runs past the key-generation step runs the later steps too, and a
  paste that reaches the host in pieces more than 0.3 s apart can still feed the passphrase
  prompt.
- First boot reads the first MiB, the MiB at 128 MiB and the last MiB of a data disk that
  `blkid -p` finds empty, not the whole disk: a disk whose data lies only elsewhere, with no
  signature `blkid` or `wipefs` knows, is still formatted.
- On Azure the testnet validator size, `Standard_D8s_v5`, caps uncached disk IOPS at 12,800, below
  the 15,000 the data disk is provisioned with.
- Testnet publishes neither `trusted_nodes.yaml` nor `committee_peers.yaml` at `v0.16.0-adiri`
  and its two pins are empty, so a closed testnet install trusts the operator's map alone. A
  testnet tag that publishes either file is refused until these scripts pin it.
- An account that can write the chain-config directory setup reads (a `--genesis-dir`, say) can
  make setup wait or run without end (CPU only; nothing is written). The older checks of the
  other chain configs have the same limit. Keep that directory root-owned.
