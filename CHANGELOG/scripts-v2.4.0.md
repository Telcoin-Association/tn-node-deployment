# scripts-v2.4.0 (not released yet)

<!-- release: remove this paragraph when the release is cut, and give the title its month -->
`scripts-v2.4.0` will follow `scripts-v2.3.0`. It is not cut yet. This note collects what has
merged into `main` since `scripts-v2.3.0`; `update-scripts.sh` and the installer keep installing
`scripts-v2.3.0` until the release is tagged. Its serial and dates are set then, and its number
may still change.

So far it holds automatic encrypted backups of a node's keys. A validator, observer or worker
gateway encrypts its keys on the host to public recipients the operator chooses and uploads only
the ciphertext to storage the operator chooses, when the keys change and once a day. Nobody else,
the Telcoin Association included, can decrypt the archives.

It also holds an OpenTofu deployment of a validator and its worker gateway on AWS, Google Cloud
or Azure, with a Terragrunt layer for client-side state encryption, an opt-in backup of the node
keys, opt-in snapshots of the data disk and Ubuntu 26.04 as the default image; a check that a
mainnet worker gateway's query URL answers chain 731; checks of a gateway host's public side and of
a mainnet validator behind a worker gateway in `check-node.sh`; and three fixes to
`firewall-setup.sh --p2p-committee auto`.

It also holds maintainer tooling: a helper that moves the `tn-p2p-allow-sync` pin in
`lib/common.sh` to a release it has verified first. Nothing a host installs changes with it, and
`update-scripts.sh` does not track `tools/`.

## What changed

### setup-backup 1.0.0, lib/backup 1.0.0 and lib/tn-key-backup 1.0.0

- `setup-backup.sh enable --role validator|observer|gateway --node-name NAME --destination REMOTE --recipients-file FILE`
  turns backups on. It installs age v1.4.0 and rclone v1.76.0 from their GitHub releases, only
  when each archive's sha256 matches the pin in `lib/backup.sh`, writes the settings and starts
  `telcoin-key-backup.path`, `.timer` and `.service`, then runs the first backup.
- A validator or observer backs up `node-keys/` and `node-info.yaml`; a gateway backs up
  `/etc/telcoin/gateway/` and, behind Caddy, Caddy's data dir. The BLS passphrase is never in an
  archive.
- The destination is any rclone remote: Amazon S3, Google Cloud Storage, Azure Blob Storage, or
  storage in your own server room. The upload uses the host's own identity and skips every read,
  list and head request, so an identity that may only add objects is enough. S3 Object Lock is
  optional (`--s3-object-lock-mode`, `--s3-object-lock-retain-days`).
- There are no default recipients. `enable` refuses fewer than `--min-recipients` (default 2).
- A run that finds nothing changed since the last upload uploads nothing (`unchanged`). A run
  refuses a cleartext `node-keys/bls.key`, a missing `bls.kw`, and anything in `node-keys/` that
  is not a regular file or directory.
- `setup-backup.sh detect` reports the cloud the host runs in and the identity rclone would sign
  in with. The destination is always given, never guessed. `status` and `run` check and back up
  now; `disable` removes the backups from the host, and the uploaded archives stay.
- [docs/key-backup.md](../docs/key-backup.md) is the operator guide: storage for each cloud and
  on premises, restore, changing recipients, exit codes, and what a compromised host can and
  cannot do.

### update-scripts 2.2.3

- `update-scripts.sh` updates `setup-backup.sh`, `lib/backup.sh` and `lib/tn-key-backup.sh`.

### check-node 2.4.0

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
  Any mode but closed is a warning that names `edit-config.sh --set admission=closed`, and `--set trusted_nodes=<hubs file>` too when no trusted nodes map is recorded; it never counts as an issue.

### firewall-setup 2.4.0

- Fix for `--p2p-committee auto` ending with exit 0 while the installed `tn-p2p-allow-sync` is not the pinned version.
  At its end `auto` now checks the installed tool against the pin: another version (an older tool left by a failed download, for example) is one error line that names both versions and the rerun, and the exit status is 1 where it would have been 0, because the timer's runs will not turn the mode on or resync it until the tool is the pin; an exit 2 or 3 stays.
- Fix for the commands a timer run prints, which named the engine copy instead of the scripts checkout (OPERATOR.md section 2.10).
  `auto` now writes the checkout it ran from to `/var/lib/telcoin-p2p-committee/checkout`, so the commands a timer run prints name that checkout, or `~/telcoin-node-scripts` when there is no usable record.
  A path with a character other than ASCII letters, digits and `. _ / @ + -`, or longer than 1024 characters, is not recorded: `auto` removes an older record and says so.
  The engine copy takes the record only from a one-line regular file in a directory that is root-owned up to `/`, and uses it only in the commands it prints.
- Fix for an operator's `--p2p-committee off` with the mode off already: it removed the timer, the service, the runner, the engine copy and `/var/lib/telcoin-p2p-committee` without making the host baseline again, so the next AIDE check reported that change.
  It now makes the host baseline again when the runner or the copy went.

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
- New opt-in `node_keys_backup` (`enabled`, `writers`, `readers`, `retention_days`) on all three roots, with an output of the same name, backs up the node keys.
  See `opentofu/README.md`.
- New opt-in `data_disk_snapshots` (`enabled`, `daily_retention`, `monthly_retention`) on all three roots, with an output of the same name, takes daily snapshots of the validator's data disk, and monthly ones on AWS (Google Cloud and Azure refuse `monthly_retention` other than 0).
- New `p2p_forwarding` input on the Google Cloud root only.
  See `opentofu/README.md`.
- The default image of all three roots is now Ubuntu 26.04.
  On AWS a mainnet validator boots the NitroTPM image Telcoin builds and provides (`ami_id`); that build is not part of this repository.
- `opentofu/` is not shipped to hosts: `update-scripts.sh` does not track it and it has no `.sha256` sidecars.
  `tools/check-opentofu.sh` and the CI job `opentofu static checks` (pull requests and pushes to `main`, not a required check) run its static checks (`tofu fmt`, `tofu validate`, `tofu test` and `terragrunt hcl fmt --check`, with tflint and checkov), and `opentofu/REHEARSAL.md` lists what a rehearsal on each cloud must confirm.

### tools/pin-p2p-allow.sh

`bash tools/pin-p2p-allow.sh TAG`, run on the maintainer's machine, does what the pin recipe did
by hand (#110):

1. Checks with `gh` that release `TAG` of `Telcoin-Association/tn-p2p-allow-sync` is published
   and not a draft, and that its `release.yaml` run of the release event completed with
   conclusion `success` and a green `verify-release` job. A release published with
   `GITHUB_TOKEN` starts no such run; the helper then prints the
   `gh workflow run release.yaml ... -f mode=verify` dispatch and takes the green run's URL as
   `--run-url URL`. `--no-run-check` skips `gh`, and the commit message then says the run was
   not checked.
2. Downloads `SHA256SUMS` and `SHA256SUMS.asc` from the release over https and verifies the
   signature against `lib/release-keys` with the functions a host runs (`_tn_release_keyring`,
   `_tn_release_sig_ok`), so a key that is not in the repository cannot pin.
3. Checks that `SHA256SUMS` has the shape the installer takes, one tarball line and nothing
   else, and that it names the `x86_64-unknown-linux-musl` tarball.
4. Rewrites the two `readonly` lines `TN_P2P_ALLOW_VERSION` and `TN_P2P_ALLOW_TARBALL_SHA256`
   of `lib/common.sh` and nothing else. A pin that already holds both values is left alone;
   `TAG` pinned with another hash is refused.
5. Lists the lines of `README.md`, `OPERATOR.md` and `CHANGELOG.md` that name the old tag,
   reminds about the `COMMON_VERSION` bump, and prints the
   `chore(lib): pin tn-p2p-allow-sync TAG` commit message with the release URL and the run URL.

`--check` verifies the pin `lib/common.sh` holds (steps 2 and 3) and writes nothing, the first
step of a review. `--release-dir DIR` reads `DIR/TAG/SHA256SUMS` and its `.asc` offline,
`--base-url URL` names another https host, and `--common FILE` edits the pin lines of another
file. The helper leaves `lib/common.sh.sha256` alone: the `chore(release)` commit refreshes the
sidecars with `tools/gen-checksums.sh`. bash 3.2 safe; nothing under `tools/` is
updater-tracked.

`tools/tests/pin_p2p_allow_test.sh` runs the helper under `tools/tests/run.sh` against a
synthetic release and keys under `TN_TEST_TMP`: the usage refusals, an offline move and its
re-run, `--check`, a bad signature, a key that is not in the keyring, an extra `SHA256SUMS`
line, a release with no x86_64 tarball, a missing release, a `gh` stand-in for the draft, the
missing run, the unfinished run, the failed run and the missing `verify-release` job, and the
https path through a `curl` stand-in. Every case leaves the real `lib/common.sh` unchanged.

## New keys, flags and exit codes

- `setup-backup.sh`: 0 done, 1 refused (nothing changed), 2 a step failed, 3 installed but the
  first backup failed (see `status`). `status` exits 0 when backups are on and healthy, 1 when
  they are off or unhealthy.
- The backup run (`/usr/local/libexec/telcoin/tn-key-backup run`, logged to the journal): 0
  uploaded or unchanged, 1 refused (nothing uploaded), 2 failed.
- `firewall-setup.sh --p2p-committee auto` also exits 1 when the installed `tn-p2p-allow-sync` is
  not the pin at its end, where it would have exited 0.
- `/var/lib/telcoin-p2p-committee/checkout`: the scripts checkout `auto` last ran from (root,
  0644, one line), which a timer run names in the commands it prints.
- `tools/pin-p2p-allow.sh` (maintainer tooling): 0 ok, 1 refused, 2 the check could not run.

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
| `This node is <status> on mainnet, but its admission mode is <mode> (from <source>); ...` or `... no admission mode is set, so it runs Open; ...` (`check-node.sh`, warning) | Move the validator to Closed admission with its trusted hubs, through Grace on a running node (OPERATOR.md section 2.9). |
| `--redirect-queries must answer eth_chainId with chain 731; give a reachable read RPC for mainnet. Nothing was changed.` (`setup-gateway.sh --enable` and `--refresh` on mainnet) | Once the URL answers `eth_chainId` with chain 731 from the gateway host, run it again. To give another URL, run `setup-gateway.sh --enable` with the full set of options: `--refresh` keeps the stored URL and refuses `--redirect-queries`. |
| `The installer put the node scripts <release> on this host; this deployment needs scripts-v2.3.0 or newer. ...` (OpenTofu first boot) | Once the installer serves `scripts-v2.3.0` or newer, run the command the line names on each host. |
| `First boot stopped at step data-disk: The data disk was left untouched: <what was seen>. If it is a disk you kept, do not format it: opentofu/README.md (First boot) says how to check it. If you are certain it holds nothing to keep, format it by hand (sudo mkfs.ext4 -E nodiscard <device>).` (OpenTofu first boot of the validator) | Check a disk you kept as `opentofu/README.md` ("First boot") says. Only for a disk you are certain holds nothing, run the `mkfs.ext4` command the line names, then first boot again: `sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-validator.sh`. |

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
