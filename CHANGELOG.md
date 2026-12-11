# Telcoin Node Scripts -- Older Changelog

Historical changelog entries from v1.1.39 and earlier.
For recent entries (v1.1.40 onwards), see the Changelog section of README.md.

---

## Unreleased

### The explorers are telscan.xyz, and the Node Manager UI asks the mainnet public RPC, December 2026 -- lib/common 2.2.15, Node Manager UI 2.1.6
Not yet in a scripts release; part of the pending note
[CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md). The explorer links setup prints are
`https://adiri.telscan.xyz` on testnet and `https://telscan.xyz` on mainnet, where both were
`https://telscan.io`, and the documents name both addresses of each network:
`https://adiri.telscan.io` and `https://adiri.telscan.xyz`, `https://telscan.io` and
`https://telscan.xyz`. On a mainnet node the Node Manager UI reads the node's validator record from
`https://rpc.telcoin.network` once its `eth_chainId` answers chain 731. Its "Network Block" and
"Consensus Lag" cards show that endpoint's block and the node's lag against it; before, the mainnet
list was empty, the role came from the node or the saved answer, and both cards showed a dash.

### The pin helper checks the tarball it pins, trusted nodes advice names trusted_nodes=default, a root fixture job, Terragrunt state beside each validator, and key backups that refresh and go with their keys, December 2026 -- check-node 2.4.1, firewall-setup 2.4.1, lib/tn-key-backup 1.2.0, lib/backup 1.1.1, setup-backup 1.0.2, remove-node 2.3.1, update-scripts 2.2.4
Not yet in a scripts release; part of the pending note
[CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md). `tools/pin-p2p-allow.sh` accepts a
release workflow run only when it verified the tag being pinned, takes a run's attempt or job URL
as `--run-url`, downloads the `x86_64` tarball and checks its hash and files the way a host does,
writes the new `lib/common.sh` beside the old one and renames it over it, and with
`TN_RELEASE_KEYS_DIR` set refuses every URL on the published release's host; CI's release
manifest job and the publish workflow run its `--check`. check-node's admission warning on a
staked mainnet validator names `edit-config.sh --set admission=closed`, which alone trusts the
published trusted nodes and bootstrap servers, adds `--set trusted_nodes=default` when trusted
nodes are set to none and menu 13 first when a pinned chain-config file it needs is missing or
changed, and never asks for a hubs file. firewall-setup's repair for a `trusted-nodes.yaml` that is
not a regular file says to remove it first and offers `trusted_nodes=default`, and its warning for
an empty allowlist floor names `trusted_nodes=default` for a closed mainnet node. CI also runs the
fixture suite as root in `ubuntu:24.04`, every job of `ci.yml` times out, `tools/tests/run.sh` fails
a file that exits 0 without its summary line and names the failing files on the run's summary page,
and a `.gitattributes` change runs the suite. Without a `state.hcl`, the Terragrunt layer keeps a
validator's state in the validator's own directory instead of `.terragrunt-cache`, and copies no
state or variable file from `opentofu/` into the cache. setup-backup's `enable` downloads age and
rclone into `/usr/local/lib/telcoin/backup` instead of `/tmp`, refuses a recipient that age refuses
by its line number, and always uploads in its first run; a run uploads again every 30 days with
unchanged keys (half the Object Lock days when that is shorter) and when `rclone.conf` or the Object
Lock settings change, and uses only the age and rclone that `enable` installed. A local path as the
destination works, and `enable` refuses one the backup service cannot use and a remote in
`rclone.conf` that writes to a local path. `enable` also refuses a local path in a directory of the
node scripts, as written and as the file system resolves it. `disable` and remove-node never delete
archives: they remove only the backup's own files and keep, with a warning, a directory that holds
anything else. The destination may hold no option that rclone marks as a password or as sensitive,
other than `account`, `sse_kms_key_id`, `host`, `user` and `url`; Object Lock settings work only
with S3. `status` names the runner's version. remove-node turns the key backup off when it removes
the keys or the worker gateway the backup reads, also while another node unit remains, and keeps it
on, and says so, while the keys stay; update-scripts prints the `setup-backup.sh enable` command
when the runner or its library changes.

### OpenTofu deployment, the gateway checks and a mainnet gateway's query URL check, December 2026 -- check-node 2.4.0, firewall-setup 2.4.0, lib/gateway 2.5.0
Not yet in a scripts release; part of the pending note
[CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md). `opentofu/` builds a validator host
and a worker-gateway host in one private network on AWS, Google Cloud or Azure
([opentofu/README.md](opentofu/README.md)). The validator's first boot mounts the data disk and
installs the scripts, the operator runs key generation by hand from the printed `next_steps`, so
the BLS passphrase never enters OpenTofu, and a second apply with `rpc_domain` set creates the
gateway host, which sets the gateway up unattended. First boot keeps a data disk that holds ext4
and refuses one with another filesystem. It formats a disk on which `blkid -p` finds nothing only
when it has shown it readable and empty (zeros in its first and last MiB, and at 128 MiB on a
larger disk, and nothing found by `wipefs -n`), and otherwise stops at its `data-disk` step with
the disk untouched. On AWS and Google Cloud the printed steps start with `sudo -iu ubuntu`, which
makes the operator `ubuntu`, the user who owns the scripts, in a bash shell; the key-generation
step ends a shell that is not bash before it asks for the passphrase at the prompt
`Key passphrase (not shown):`. "Back up the keys" in `opentofu/README.md` has a copy recipe for
each cloud, since OPERATOR.md section 2.5's `scp` does not reach these hosts by default. Both hosts
need `scripts-v2.3.0` or newer from the installer and stop at their `scripts-release` step on an
older release. `opentofu/` is not shipped to hosts. On mainnet, `setup-gateway.sh --enable` and
`--refresh` ask the `--redirect-queries` URL for `eth_chainId` and refuse the run unless it answers
chain 731; with `--no-redirect-queries` there is no URL to ask. check-node checks a Caddy-fronted
gateway host's `/ready`, DNS, certificate and `ufw`, takes a mainnet validator's `--healthcheck` as
its gateway's readiness port when `GATEWAY_UPSTREAM` is set, counts an advertisement other than the
gateway's `https` URL behind a mainnet gateway as an issue, and warns a staked mainnet validator
whose admission mode is not closed. `firewall-setup.sh --p2p-committee auto` exits 1 instead of 0
when the installed `tn-p2p-allow-sync` is not the pin at its end, it records the checkout it ran
from in `/var/lib/telcoin-p2p-committee/checkout` so the commands a timer run prints name that
checkout, and an operator's `off` with the mode off already makes the host baseline again when the
runner or the engine copy went.

### Post-quantum backup recipients, December 2026 -- lib/tn-key-backup 1.1.0, lib/backup 1.0.1, setup-backup 1.0.1
Not yet in a scripts release; part of the pending note
[CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md). The backups take post-quantum age
recipients (`age1pq1...`, hybrid ML-KEM-768 + X25519, what `age-keygen` makes in age 1.4) as well
as X25519 ones (`age1...`). A future quantum computer could open an archive encrypted to X25519
keys by anyone who kept a copy of it and knows a public key; post-quantum keys are built to resist
that. One recipients file holds one kind, because age refuses to mix them. The header check counts
one stanza of that kind per recipient and reads up to 64 KiB, enough for 32 post-quantum
recipients. [docs/key-backup.md](docs/key-backup.md) now makes post-quantum keys.
### Default trusted nodes and the genesis validators' peer map on closed installs, December 2026 -- setup-node 2.1.9, edit-config 2.2.5, lib/common 2.2.14
Not yet in a scripts release; part of the pending note
[CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md).
`trusted_nodes.yaml` and `committee_peers.yaml` join `bootstrap_servers.yaml` as optional files of a
network's pinned chain configs, under `TESTNET_TRUSTED_NODES_SHA256`,
`MAINNET_TRUSTED_NODES_SHA256`, `TESTNET_COMMITTEE_PEERS_SHA256` and
`MAINNET_COMMITTEE_PEERS_SHA256` in `lib/common.sh`: a pinned file is fetched from the chain-config
tag, checked against its pin and installed in `/etc/telcoin/chain-configs/<network>/`, a tag that
carries one of the three with no pin for it is refused with nothing installed, and
`ui/test_mainnet_flag.py` requires both mainnet pins while `TN_MAINNET_ENABLED` is 1. The mainnet
pins are the sha256 of `chain-configs/mainnet/trusted_nodes.yaml` and
`chain-configs/mainnet/committee_peers.yaml` at `v1.0.0`, so a mainnet install or refresh fetches
six files; the testnet pins are empty, as `v0.16.0-adiri` carries neither file. On a closed install
whose network pins `trusted_nodes.yaml` or `bootstrap_servers.yaml`, setup and edit-config write as
`trusted_nodes` the operator's entries, then the entries of the pinned `trusted_nodes.yaml`, then
those of the pinned `bootstrap_servers.yaml`, each BLS key once with the entry of the first file
that names it and each published file checked against its pin first (setup checks them before it
copies the chain configs). This node's own key is left out, a published entry that lists more
workers than the node runs keeps the ones it runs, one that lists fewer is left out with a warning,
and maps that give one key two network keys, one network key two keys, or another key one of this
node's network keys stop the run, since the node would refuse them at start (`scripts-v2.3.0`
leaves a network key of this node or of another entry to that refusal): setup writes neither the
merged map nor `network-config` and does not start or restart the node, and edit-config puts back
every file the edit wrote. The merged map is checked as the operator's is, by its size, its
shape and the release that runs the node, and installed as `/etc/telcoin/trusted-nodes.yaml`;
`TRUSTED_NODES_FILE` names it, or is empty when nothing goes in. The operator's map is kept apart as
`/etc/telcoin/trusted-nodes.local.yaml` (`TRUSTED_NODES_LOCAL_FILE`), so a setup re-run, the
`admission` and `trusted_nodes` edits, a `bootstrap_peers` edit with a mode recorded and, on a
network that pins a published trusted file, the chain-config refresh (menu 13) merge again from it
and the current pins; on a host set up by an older release, the map `TRUSTED_NODES_FILE` named is
taken as that copy once. `--trusted-nodes default` and `--set trusted_nodes=default` keep the
published nodes alone and need an admission mode, and `none` trusts no node, the published ones
included, needs no mode and is recorded as `TRUSTED_NODES_LOCAL_FILE=none`, which later runs keep;
edit-config's menu 12 takes a path, `default` or `none`. A genesis validator of a closed install,
whose BLS key is under `authorities` of the pinned `committee.yaml`, takes the pinned
`committee_peers.yaml` as its bootstrap peers map when no `--bootstrap-peers` is given, so it dials
the other validators at start, and the map is written as `committee_peers` when it passes the
committee check; a genesis validator with another bootstrap map is told how to take the published
one, and edit-config never changes the map on its own. Every other node keeps
`bootstrap_servers.yaml`, and when that is its map an ordinary line says that `committee_peers` is
not written, in place of the warning that the map lacks the genesis validators. A closed install
prints the number of privileged peers per swarm past the 25 the node's connection reserve is sized
for, as a warning past 64, and a count that cannot be made is a warning too; nothing is dropped
for the count. The mainnet warning for a closed
install with no trusted node comes after the merge and names `--trusted-nodes default`, so a
`--json` keygen no longer prints it. Open and grace installs, and a network that pins neither
published file (testnet), get the operator's map alone as before. An operator may now see these
refusals and warnings: `<tag> carries chain-configs/<network>/<file>, but these scripts pin no
sha256 for it; nothing was installed.`; `Trusted nodes: <key>… has network key <a>… for its primary
in <file1> and <b>… in <file2>; the node refuses to start with both. ...`, and the same for one
network key under two keys or this node's own network key; the warning `Trusted nodes: <key>… of
<file> runs <M> worker(s) and this node runs <N>; the node refuses a trusted entry without every
worker id it runs, so this entry is left out.`; from setup `The <network> chain configs at <tag>
publish <file>, whose nodes a closed install trusts, and <dir> has no pinned copy of it (see above).
...` and, on a closed genesis validator, `The <network> chain configs at <tag> publish the genesis
validators' peer map in committee_peers.yaml, and <dir> has no pinned copy of it (see above). ...`;
from edit-config `the pinned <file> is missing or changed in <dir>; run menu 13 (Refresh Chain
Configs) first`, and from menu 13 `The trusted nodes map was not merged again (see above). Chain
configs unchanged.`; the warning `<P> privileged peers on each swarm: ... At two connections each
that is more than the 128 connections a swarm holds, so the node cannot keep all of them connected
at once. ...`; from setup and edit-config the warning `cannot count the privileged peers: <reason>`;
and on mainnet the warning `Admission closed with no trusted nodes: ... Mainnet
validators are expected to trust the published trusted nodes and bootstrap servers: run with
--trusted-nodes default, or --trusted-nodes <hubs>.`, which edit-config words with `--set
trusted_nodes=default`. On mainnet the merge and the genesis validators' peer map are in effect: a
closed install trusts the 17 published nodes of `v1.0.0`, 7 trusted nodes and 10 bootstrap servers,
and a genesis validator dials the other genesis validators (this repository's #105 and #106).
`scripts-v2.3.0` pins neither of the two files, so a closed mainnet install by it trusts no node
unless the operator passed `--trusted-nodes`, takes the bootstrap servers as its bootstrap peers map
when no `--bootstrap-peers` was given, and writes no `committee_peers`. Once such a host takes these
scripts, its next setup run or menu 13, which fetch the two files, merges the published nodes in and
keeps the bootstrap peers map it recorded (a closed edit that merges before that is refused and
names menu 13), a map its operator passed with `--trusted-nodes` is read back once as the operator's
copy, so its entries come first, and a genesis validator there is told how to take
`committee_peers.yaml`.

### tools/pin-p2p-allow.sh, December 2026 -- a maintainer helper moves the tn-p2p-allow-sync pin to a verified release
Not in a script release yet; see
[CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md). `bash tools/pin-p2p-allow.sh TAG`
checks that the `tn-p2p-allow-sync` release is published with a green `verify-release` run for
that tag, verifies its signed `SHA256SUMS` against `lib/release-keys`, downloads the `x86_64`
tarball and checks its hash and files, writes `TN_P2P_ALLOW_VERSION` and
`TN_P2P_ALLOW_TARBALL_SHA256` in `lib/common.sh`, and prints the `chore(lib)` commit message;
`--check` verifies the pin held. Maintainer tooling under `tools/`, which no host installs (#110).

### Automatic encrypted key backups, December 2026 -- setup-backup 1.0.0, lib/backup 1.0.0, lib/tn-key-backup 1.0.0, update-scripts 2.2.3
Not yet in a scripts release; part of the pending note
[CHANGELOG/scripts-v2.4.0.md](CHANGELOG/scripts-v2.4.0.md). `setup-backup.sh` backs up a
validator's or observer's `node-keys/` and `node-info.yaml`, or a worker gateway's directory and
Caddy data, when they change and once a day. It encrypts them on the host with age to public
recipients the operator chooses, with no default recipients, and uploads only the ciphertext with
rclone and the host's own identity to S3, Google Cloud Storage, Azure Blob Storage or any rclone
remote, skipping every read, list and head request. age v1.4.0 and rclone v1.76.0 are pinned by
sha256 in `lib/backup.sh`. `setup-backup.sh detect` reports the cloud and the identity; the
destination is always given. The guide is [docs/key-backup.md](docs/key-backup.md).

### Early-exit pipelines no longer fail under pipefail, December 2026 -- check-node 2.3.1, lib/common 2.2.13
`check-node.sh` and `lib/common.sh` no longer pipe a `printf`, an `echo` or `docker image inspect`
into `grep -q` or into an `awk` that exits on its first match. Both scripts run with
`set -o pipefail`, so such a pipeline failed when the reader exited before the producer's last
write (SIGPIPE, status 141). `check-node.sh` could then report a sandbox directive missing from a
unit that has it, and `tn_docker_local_digest` and `tn_docker_holds_digest` could miss a digest the
image holds. The reader now gets a here-string of the captured output. The fixture suite showed the
race under the BusyBox `bash:3.2` image and under parallel load; the checks themselves are
unchanged.

### Mainnet switched on with the pins of telcoin-network v1.0.0, December 2026 -- lib/common 2.2.12, lib/gateway 2.4.1, Node Manager UI 2.1.5
Part of `scripts-v2.3.0`; see
[CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md). `lib/common.sh` pins the mainnet chain
configs of telcoin-network `v1.0.0`, the first mainnet release: `MAINNET_CHAIN_CONFIGS_TAG` is
`v1.0.0`, the three `MAINNET_*_SHA256` pins hold one sha256 each, of the mainnet `genesis.yaml`,
`committee.yaml` and `parameters.yaml` in `chain-configs/mainnet` at that tag,
`MAINNET_BOOTSTRAP_SERVERS_SHA256` holds that of `bootstrap_servers.yaml` there, and
`MIN_SOURCE_VERSION_MAINNET` is `1.0.0`. `lib/gateway.sh` pins the mainnet worker-gateway image of
that release, `GW_MAINNET_IMAGE_PIN`
`ghcr.io/telcoin-association/tn-worker-gateway@sha256:0acca824b63816ca0bef75a34a0d840765211202f559b1990bfa2e8af240610a`
with `GW_MAINNET_PIN_RELEASE` `v1.0.0`; `tools/check-gateway-pin.sh` passes for both pins.
The switch is flipped in all three places, `TN_MAINNET_ENABLED=1` in `lib/common.sh`,
`TN_MAINNET_ENABLED = True` in `ui/server.py` and `SETUP_MAINNET_ENABLED = true` in
`ui/static/index.html`, so option 2 of the network menu, `--json --network mainnet` and the UI's
setup wizard set up mainnet, and finalize, the interactive install, the worker gateway and the Node
Manager UI are no longer refused there. A mainnet keygen is an ordinary keygen with every install
method; `TN_MAINNET_KEYGEN_ENABLED` matters only while `TN_MAINNET_ENABLED` is 0. Setup, finalize
and edit-config's menu 13 fetch the mainnet chain configs at `v1.0.0` and check them against the
pins, a mainnet node given no `--bootstrap-peers` map gets the pinned `bootstrap_servers.yaml`, a
mainnet release install checks the release's chain-config lines against the pins, a mainnet Docker
install or image change is no longer refused for want of pins, and a mainnet ref older than
`v1.0.0` is refused. The binary of the `v1.0.0` release tarball passes `tn_release_version_ok` for
mainnet `v1.0.0`, and the image
`ghcr.io/telcoin-association/tn-mainnet@sha256:e9999772de1280988db1720ec9731aaa03a8af19b75ab8459fc20daecdb0a1f4`
passes `tn_docker_image_network_ok mainnet`. Hosts on `scripts-v2.2.0` keep mainnet off, with no
mainnet pins, until they take `scripts-v2.3.0`.

### Restart safety in update-node and an alert on a failed start, December 2026 -- update-node 2.2.0, lib/common 2.2.11, lib/alerts 2.1.1, lib/tn-heartbeat 2.2.1
Part of `scripts-v2.3.0`; see
[CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md). update-node.sh no longer leaves the node
stopped when its run ends between the stop of the node unit and its start (this repository's #96).
It ignores a terminal hang-up (SIGHUP, a dropped SSH session) in that window, so the run completes.
When the run still ends there (TERM, INT, an internal failure), the EXIT trap puts the previous
binary and launch files back from the backups the run took, reloads systemd, starts the unit and
prints
`<unit> was stopped by this run, which ended before starting it again (rc N); it is started again on the previous files. The pending update is kept: run sudo ./update-node.sh again to apply it.`
(an `error` event before `done` with `--json`). When the previous binary cannot be put back, the
unit stays stopped and the error ends with the manual recovery
(`... could not be put back, so it stays stopped. Recover manually: ...`). After the first start of
a one-way update (the storage migration marker) nothing is put back and the new release's files are
started. The pending update is kept either way.
With no version marker, the new `installed_binary_version` runs the installed binary with
`--version` (20 s at most where `timeout` exists), and update-node logs
`No version marker is recorded; the installed binary reports vX.Y.Z.` A running release that is
still unknown is refused on mainnet, for binary and Docker installs, with a message that ends
`Nothing was changed.` and a line that says how to record the release; `--allow-downgrade` does not
lift it, and testnet and devnet keep the warning. The new `apply_recheck` runs the floor check and
the downgrade check again first in every apply path, before any backup, epoch wait or stop, so a
testnet downgrade prepared with `--allow-downgrade` needs the flag again at apply.
Both node unit forms carry `OnFailure=telcoin-heartbeat.service` after `StartLimitBurst=5`, so a
start-limit hit starts the alerts add-on's heartbeat run at once, and the pushed reason names the
unit's result, for example `service telcoin inactive (failed, result start-limit-hit)`; without the
add-on systemd logs one `Failed to enqueue OnFailure= job` line per failure. A derived or default
epoch margin gets a stop-and-start allowance, `TN_EPOCH_STOP_ALLOWANCE` (180 s by default, 0 turns
it off): the 6-hour epoch gives 480 s (was 300), a 12-hour epoch 780 and a 7-day epoch 1080, and a
`TN_EPOCH_MARGIN` you set gets none. The source apply paths back up the launch files before the
epoch wait and the stop.

### Health and stake verdicts follow what the tools found, December 2026 -- check-node 2.3.0, prepare-stake 2.1.0, lib/tn-heartbeat 2.2.0
Part of `scripts-v2.3.0`; see
[CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md). `check-node.sh` now counts as issues a
network comparison that did not run (a reference RPC on another chain or a failed probe, unless
`--no-network`), more than 5 service restarts, a local RPC that is `DOWN` or has `eth_chainId`
`DISABLED`, and a consensus tip older than the stale threshold. A reference RPC that serves
another chain is refused with an error; until mainnet launches `https://rpc.telcoin.network`
serves chain 2017, so a mainnet run needs `--network-rpc <mainnet RPC>` or `--no-network`. The
full check exits 1 when it found issues and 0 when it found none, where it exited with 0 whatever
it found; `--audit` keeps its exit status. The new `--json` sends the report to stderr and prints
one JSON object on stdout at the end, with `verdict` `healthy`, `catching-up`, `issues` or
`aborted`. `prepare-stake.sh` takes `--network <testnet|mainnet|devnet>`: with neither the flag
nor a `NETWORK` record it exits 1, where it took testnet; a flag that differs from the record
exits 1, and a host recorded for mainnet refuses another network. `--rotate-address` reads the
registry of the recorded network. It compares the local node's `eth_chainId` with the network's
(another chain exits 2; a silent local RPC is a warning). A `stake()` simulation that did not run
ends `Not ready: the simulation did not run` with exit 3, where it warned and ended `Ready to
stake`; the new `--skip-simulation` skips it with a warning. Its JSON adds `local_chain_id`, and
`simulation` can be `skipped`. `lib/tn-heartbeat.sh` adds ` (consensus check unavailable)` to an
up reason, and to the webhook's `mode`, when the RPC answers but `tn_nodeMode` or
`tn_latestConsensusHeader` is missing or unreadable; down reasons and the state file do not
change (this repository's #95).

### Worker gateway with no query endpoint, December 2026 -- setup-gateway 2.4.0, lib/gateway 2.4.0
Part of `scripts-v2.3.0`; see
[CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md). `setup-gateway.sh --enable` needed
`--redirect-queries <url>`. The new `--no-redirect-queries` (no value, every network) enables a
gateway with no query endpoint, for a gateway host that cannot reach one, such as the gateway of a
validator that sits behind a firewall and takes bridge transactions. The gateway then forwards
every call to the worker, reads included; it refuses methods that start with `tn_`, `debug_`,
`trace_` or `admin_` with `403` (`-32011`), and while the worker is not ready every call gets
`503` (`-32000`), not only submissions. The enable takes the flag or the URL: with both, or with
neither, it refuses. The summary it prints before it asks, with `--yes` too and as a `warn` event
with `--json`, warns `No query is redirected (--no-redirect-queries): ...`, and so does every
`--refresh` that goes through. `gateway.meta` keeps the `REDIRECT_QUERIES=` line with an empty
value (no new key; `GATEWAY_META_VERSION` stays 1), the unit passes no `--redirect-queries` and no
`--denied-method-prefixes` (the gateway's default applies), `--status` says
`for every call (no query redirect)` and `--status --json` gives `"redirect_queries":null`. The
new `gw_routing_text` gives the summary's routing line and the warning, and `gateway_require_lib`
lists it. To go back, run `--enable` again with `--redirect-queries <url>` and the full set of
options. With `--redirect-queries` the argument line is byte for byte what it was, so an installed
gateway keeps its unit and `--refresh` does not restart it.

### Finalize checks what keygen left and waits for the node, November 2026 -- setup-node 2.1.8, install-ui 2.1.1, telcoin-ui 2.1.4
Part of `scripts-v2.3.0`; see
[CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md). A `--json --phase=finalize` checks what
keygen left before it writes the configuration (this repository's #91). The new
`finalize_network_check` refuses a `--network` other than the `NETWORK` keygen recorded, right
after the root check; before, only a mainnet record refused another network. The new
`finalize_keys_ready` requires `node-keys/bls.kw` and `node-info.yaml` in the data directory,
decrypts the stored passphrase and has the release's `keytool verify` open the BLS key with it. A
credential that does not decrypt on the host, a passphrase that does not open the key and a keytool
that cannot run are refused before anything is written; a release with no `keytool verify` is
logged and not refused. The passphrase stays in an unexported shell variable, never on a command
line or in a message. On mainnet, finalize holds an existing binary to the build-feature rule of
the mainnet keygen (`check_binary_mainnet`) and refuses a plaintext passphrase file, given with
`--passphrase-method stdin` or recorded as `PASSPHRASE_METHOD=stdin`; finalize stays refused on
mainnet until a release enables it. The new `finalize_chain_configs` gets the pinned chain configs
before the configuration is written, or takes `--genesis-dir <dir>` and fetches nothing, and the
non-interactive refusal for missing files names the files, the directory and `--genesis-dir`. After
the start, the new `setup_confirm_started` polls every 3 seconds, up to `TN_CRED_HEALTH_SECS`
(default 300), until the unit is active and `eth_chainId` answers on `127.0.0.1`; a unit that
stops, or no answer in that time, fails the run with `... did not hold after the start (...)`, so
`"ok":true` now means the node runs and read its key. Interactive setup keeps its 3-second check.
The Node Manager UI's finalize request takes an optional `genesis_dir` (an absolute path, no `..`),
which the server passes to the helper as `TN_SETUP_GENESIS_DIR` and the helper to finalize as
`--genesis-dir`; install-ui adds the variable to the sudoers `env_keep` list.

### Serial check in install.sh and release gates in the publish workflows, November 2026 -- update-scripts 2.2.2, install.sh, publish-installer.yml, publish-aws-templates.yml
Part of `scripts-v2.3.0`; see
[CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md). After it verifies a release,
`install.sh` compares its serial with the installed record, `~/telcoin-node-scripts/MANIFEST`: a
newer serial installs, the same serial with the same manifest installs again, and an older serial,
the same serial with a different manifest (the message then names support@telcoin.org) or a record
without a readable serial is refused with a message that names both releases and serials, says
`Nothing was changed.` and names `--allow-older`. `--allow-older` (or `TN_ALLOW_OLDER=1`) turns the
refusal into a warning; with no installed record the installer prints a line that says so and
installs. `update-scripts.sh` 2.2.2 warns in `check_serial` when there is no installed `MANIFEST`
to compare with, where it passed without a word; the serial rule is unchanged.
`publish-installer.yml` now checks that a key of `lib/release-keys` signed the tag (new
`tools/check-release-tag.sh TAG`, which builds a private keyring from `lib/release-keys/*.asc` and
runs `git verify-tag --raw`), runs `tools/release-scripts.sh --check --tag TAG --require-fresh`,
which refuses an expired release, and builds the site with the new `tools/assemble-site.sh`. That
script reads the `MANIFEST` the live site serves and refuses a serial lower than the live one, or
equal to it with a different manifest; a re-run of the same release passes, and when the site has
no `MANIFEST` yet it reads the tag from the live `install.sh` and takes that tag's serial from git.
The site holds the installer at `/` and `/install.sh`, the release record at `/MANIFEST` and
`/MANIFEST.asc`, and `/<tag>/install.sh`, `/<tag>/MANIFEST` and `/<tag>/MANIFEST.asc` for the
published release and every earlier signed release on main. `publish-aws-templates.yml` runs the
same tag and release checks before cfn-lint and uploads with `--if-none-match '*'`, so a published
`templates/<tag>/node.yaml` is never overwritten; such a run fails and says so
(this repository's #94).

### Mainnet flip ties and the mainnet bootstrap-servers pin, November 2026 -- lib/common 2.2.9
Part of `scripts-v2.3.0`.
`MAINNET_BOOTSTRAP_SERVERS_SHA256` joins the mainnet pins in `lib/common.sh`, empty until the
genesis ceremony, and `tn_bootstrap_servers_pin mainnet` mirrors testnet's arm.
`tn_chain_configs_from_tag` now refuses a tag that carries
`chain-configs/<network>/bootstrap_servers.yaml` while the network pins nothing for it, on every
network: before, the guard never fired on mainnet, so a mainnet install from a tag with the file
got no peers map and the node dialed no one. `ui/test_mainnet_flag.py` ties the flip constants to
the flag: with `TN_MAINNET_ENABLED=1` it fails while `MAINNET_CHAIN_CONFIGS_TAG`, the three
`MAINNET_*_SHA256` pins, `MAINNET_BOOTSTRAP_SERVERS_SHA256`, `MIN_SOURCE_VERSION_MAINNET` or
`GW_MAINNET_IMAGE_PIN` with `GW_MAINNET_PIN_RELEASE` is empty (presence only;
`tools/check-gateway-pin.sh` checks the gateway pin against the signed release).
`tools/tests/release_fetch_test.sh` runs `tn_release_version_ok` on the node's own `--version`
form, whose `Build Features: ` line is always printed and empty on a feature-free build (this
repository's #93).

### The chain-data step of remove-node keeps the node keys, November 2026 -- remove-node 2.2.2
Part of `scripts-v2.3.0`.
`remove-node.sh`'s `Remove chain data?` prompt (a yes under `TN_ASSUME_YES=true` too) and
`--json --scope data` remove everything in the data directory except `node-keys/`, which stays
for the key step: the typed `DELETE`, or `--scope keys`, which shreds the keys and then removes
the data directory. Before, the chain-data step shredded the keys and removed the whole
directory, so a yes to a prompt that named only the chain data took a validator's key (this
repository's #92).

### --p2p-committee auto follows the ConsensusRegistry, November 2026 -- firewall-setup 2.3.0, remove-node 2.2.1, update-scripts 2.2.1
Part of `scripts-v2.3.0`.
`firewall-setup.sh --p2p-committee auto` reads the validator's status from the ConsensusRegistry
(`node_stake_status` on the `VALIDATOR_ADDRESS` of `.node-meta`, through the local RPC) and runs
`on` (PendingActivation, Active, PendingExit) or `off` (every other status, and no ConsensusNFT)
to match. It then installs a root-owned engine copy of the script, `lib/*.sh`, `lib/*.env` and the
release keys under `/usr/local/libexec/telcoin/tn-p2p-committee-engine`, the runner
`/usr/local/libexec/telcoin/tn-p2p-committee-auto` and `telcoin-p2p-committee.timer`, which runs
the runner as root five minutes after boot and every thirty minutes. The runner checks one rule
over the copy (root-owned, no group or world write bit, no symlink, up to `/`) and runs the copy's
`firewall-setup.sh --p2p-committee tick`, which reconciles and records and never installs; the
checkout is never run as root. A status that cannot be read changes nothing and exits 1; a tick
that finds `tn-p2p-allow-sync` at a version other than the pin changes nothing and exits 1. `off`
removes the timer and the copy, `status` ends with `Auto:` and `Engine:` lines from the record in
`/var/lib/telcoin-p2p-committee/last` and the copy, remove-node removes the units, the runner,
the copy and that directory with the last node, and update-scripts prints the `auto` line when
the script or a `lib/` file changed under an installed timer (this repository's #85).

### Default RPC name for a mainnet validator's worker gateway, November 2026 -- setup-node 2.1.7, install-caddy 2.2.2, edit-config 2.2.4, check-node 2.2.2, lib/common 2.2.8
Part of `scripts-v2.3.0`; see
[CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md). A mainnet keygen given no RPC URL
writes the node's default name, `https://v<label>.telcoin.network/` (`<label>` the first five
characters of the `bls_public_key` in `node-info.yaml`, lowercased, from the new
`tn_rpc_default_host`), into worker 0 with `keytool set-rpc` and no WebSocket URL, and records it
as the worker gateway's: `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `RPC_ADVERTISED_VIA=gateway`.
To make it answer, the operator sends the name and the gateway host's static public IP to the
Telcoin Association (TAO), which creates the A record; a name of one's own, given with
`--admission closed --rpc-domain <name>` at keygen or later with
`install-caddy.sh --phase=rpc-advertise`, is encouraged. A failure to write the default is a
warning, never a failed keygen. On a mainnet node that runs admission closed, `--rpc-domain` and
`--rpc-http` name the gateway: https only (an `http://` `--rpc-http` is refused), stored as the
keytool stores it (lowercase host, no default port, `/` for an empty path, or the form worker 0
reads back when the keytool rewrites more, with a line that says so), no Caddy site. A finalize or
interactive re-run not given `--admission` takes the mode `.node-meta` records, so a validator gets
those texts and the refusal from the first line. Without `--admission closed` the two flags set up
a node that is not a validator, with a WebSocket URL for a public RPC site on the host, and key
generation notes that a validator must pass `--admission closed`. On mainnet `rpc-enable` refuses
a node that runs admission closed (naming a recorded gateway URL as it is recorded) and a node
with `GATEWAY_UPSTREAM`, and `edit-config.sh --set gateway_upstream=` refuses a host that serves
the public RPC site. On every network setup keeps a record the gateway owns when it writes the
service, and check-node checks it at `https://<name>/health` instead of through a Caddy site. On
mainnet, `rpc-advertise` on a host with no node service yet writes the record with a warning when
the name does not answer; testnet and devnet refuse as before.

### Worker gateway submission reservation on, November 2026 -- setup-gateway 2.3.0, lib/gateway 2.3.0
Part of `scripts-v2.3.0`; see [CHANGELOG/scripts-v2.3.0.md](CHANGELOG/scripts-v2.3.0.md).
`setup-gateway.sh --rate-limit-submissions N` sets the submissions a second the worker gateway
keeps for single `eth_sendRawTransaction` calls out of its global bucket of 3000 requests a
second; the default is 300 (burst 600), and `0` turns the reservation off. The gateway binary
ships with it off, so every gateway these scripts installed shared one bucket between queries and
submissions (Telcoin-Association/telcoin-network#1902 and #1625; this repository's #83).
`gateway.meta` gains `RATE_LIMIT_SUBMISSIONS`; a file from scripts-v2.2.0 loads with the default
and `--refresh` writes the key and the flag. `--rate-limit-submissions` joins `GW_REQUIRED_FLAGS`,
so a pin must be a release whose `--help` lists it: the testnet pin `v0.18.0-adiri` does.

### Testnet worker-gateway pin, a third release key and the updater's installer hint, November 2026 -- lib/gateway 2.2.0, update-scripts 2.2.0
Part of `scripts-v2.2.0`; see [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
`lib/gateway.sh` pins the testnet worker-gateway image: `GW_TESTNET_IMAGE_PIN` is
`ghcr.io/telcoin-association/tn-worker-gateway@sha256:efed742a…bcffb`, the
`IMAGE_DIGEST-worker-gateway` of the signed telcoin-network `v0.18.0-adiri`, with
`GW_TESTNET_PIN_RELEASE` `v0.18.0-adiri`, so `setup-gateway.sh --enable` runs on testnet. The
mainnet pin stays empty, and mainnet still refuses the enable. `v0.18.0-adiri`, published on
2026-11-24, is the first signed release on the testnet channel. A third release key ships:
`lib/release-keys/sstanfield.asc`, sstanfield's ed25519 key
(`9D72ECBEE3AA983FA8671DA511423DE08DDE052C`, expires 2028-11-19), copied from tn-release-signing at
`172be74`. Any of the three keys may sign, one good signature is still enough, and the release's
`install.sh` embeds all three. `update-scripts.sh` now prints the installer one-liner after it
refuses a release that no installed key signed, or one signed by a key that has expired; it
does not print it for a signature that does not match the manifest or for a revoked key, which
the installer refuses too. `update-scripts.sh`
(`SCRIPT_VERSION`) and `lib/gateway.sh` (`GATEWAY_VERSION`) stay 2.2.0 in number, since both
already carry this cycle's bump. A host on `scripts-v2.1.0` holds only the retired RSA key, so its
`update-scripts.sh` refuses `scripts-v2.2.0` and every later release, and the hint cannot reach
it: run `curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | bash -s -- --yes`
once, and on an AWS one-click stack run it as the stack's `ubuntu` user (the release note gives
the command).

### Node release v0.18.0-adiri, November 2026 -- lib/common 2.2.7, update-node 2.1.3, setup-node 2.1.6, edit-config 2.2.3
Part of `scripts-v2.2.0`; see [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
The scripts take telcoin-network `v0.18.0-adiri`. Its testnet `committee.yaml` lists no bootstrap
servers (`bootstrap_servers: {}`), because telcoin-network #1848 moved them into the binary;
`genesis.yaml`, `parameters.yaml`, the five validators and their addresses are unchanged.
`TESTNET_COMMITTEE_SHA256` now lists two accepted hashes, `009b6d7b…f15ce` (the file through
`v0.17.0-adiri`) and `886f016b…50cd1f` (`v0.18.0-adiri`'s), so a Docker or signed-release install
of `v0.18.0-adiri` passes the chain-config check that refused it. `TESTNET_CHAIN_CONFIGS_TAG`
stays `v0.16.0-adiri`: a node these scripts start has no `--chain` and dials the bootstrap
servers its data dir's `committee.yaml` names, so new testnet installs keep the file that names
them. setup-node and edit-config's menu 13 check the copied files with the same list
(`tn_chain_config_pin_ok`). A running node keeps its own `committee.yaml`; update-node never
touches it. `v0.18.0-adiri` moves the execution database
from MDBX to tn-lmdb on its first start, one way: `STORAGE_MIGRATION_FLOOR_TESTNET` lists
`0.16.0 0.17.0 0.18.0`, so update-node treats an update to it as one-way (the warning, the
snapshot question, the 600-second check, no automatic rollback) and refuses a downgrade from it.
The exception that let the unsigned `v0.17.0-adiri` through without a signed release
(`TN_UNSIGNED_RELEASE_TAG`, `tn_release_unsigned_ok`) is gone; that tag now takes the same
testnet path as any tag without a signed release, with a warning.

### Bootstrap servers from the pinned tag, November 2026 -- lib/common 2.2.6, setup-node 2.1.5
Part of `scripts-v2.2.0`; see [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
telcoin-network #1848 moved the testnet bootstrap servers out of `committee.yaml` into
`chain-configs/testnet/bootstrap_servers.yaml`, which the node reads only when started with
`--chain`; these scripts start it without. `TESTNET_BOOTSTRAP_SERVERS_SHA256` pins that file and is
empty while `TESTNET_CHAIN_CONFIGS_TAG` stays `v0.16.0-adiri`, whose `committee.yaml` still names
the servers, so nothing changes in this release. Once a later release moves the tag and sets the
pin, setup reads the file with the other chain configs, checks it, and installs it as
`/etc/telcoin/bootstrap-peers.yaml` for a new testnet node given no `--bootstrap-peers` map; the
start script passes it as it passes an operator's map. A tag that carries the file while no hash is
pinned, a changed file, or one the release rejects, is refused. `--bootstrap-peers` and a map the
host recorded win. Mainnet has no pin and gets no default.

### Partner guide 1.13 and node requirements one-pagers 1.3, November 2026 -- hardware requirements per network, chain configs at the pinned tag, mainnet chain id 731
The partner guide (`docs/partner/mno-node-guide/`, version 1.13) and the testnet and mainnet node
requirements one-pagers (version 1.3, November 2026) carry the hardware requirements per network.
The testnet figures follow the five Adiri validators, Google Cloud `c3-highcpu-8` machines with a
350 GB `pd-ssd` disk: a validator needs at least 3 cores (6 vCPU), 16 GB RAM and a 350 GB SSD
(15,000 IOPS, 240 MB/s). On mainnet a validator needs at least 8 cores (16 vCPU), 32 GB ECC RAM
and a 2 TB TLC NVMe drive (20,000 write IOPS, 300 MB/s), the storage figure from Telcoin's
published benchmarks. CPU is written as cores with the vCPU count. The documents say that setup
reads the chain configs from the telcoin-network tag the script release pins, and give the
mainnet chain id as 731 (`0x2db`) instead of 487. To stay on one page, both one-pagers replace
the hyperthread bullet with the single-core sentence ("Prioritise single-core performance: EVM
execution is single-threaded, so a high clock speed matters more than extra cores."). The testnet
page drops its QLC bullet and keeps that advice in the "Every node" bullet, which now reads
"Every node: swap off, time sync on, data directory on ext4 or xfs, no QLC drives; the scripts
check none of these." The mainnet page drops its QLC bullet (both its storage rows say TLC NVMe),
splits the storage row into validator (20,000 write IOPS) and observer (10,000 write IOPS), shows
chain ID 731 (`0x2db`), and shortens the "Every node" bullet to "Every node: swap off, time sync
on, ext4 or xfs; none checked." No type size, margin or column width changed. The technical
specification is unchanged at 1.3. After the change merges, run the Publish workflow of
tn-partner-site and check `source.txt`, as the run.telcoin.network entry below says.

### Mainnet chain id 731, November 2026 -- lib/common 2.2.5, check-node 2.2.1, update-node 2.1.2, Node Manager UI 2.1.3, install-caddy 2.2.1
Part of `scripts-v2.2.0`; see [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
telcoin-network moved the mainnet chain id from 487 to 731 (`0x2db`) in #1716 on 2026-11-12, and
upstream devnet genesis files use 487 now. `MAINNET_CHAIN_ID` in `lib/common.sh` is 731
(lib/common 2.2.4) and the UI's network tables key mainnet by 731 (telcoin-ui 2.1.2); check-node
2.2.1 and update-node 2.1.1 change comments only. A genesis on chain 487 with no `NETWORK` in
`.node-meta` is no longer detected as mainnet. install-caddy 2.2.1's mainnet gate names the chain
it found when it cannot tell the network, and reads a stake from the mainnet public RPC only when
that endpoint answers with chain 731. Mainnet has not launched and stays switched off, so no
running node changes.

### Hardware requirements per network, November 2026 -- lib/common 2.2.5, setup-node 2.1.4, Node Manager UI 2.1.3, the AWS one-click stack
Part of `scripts-v2.2.0`; see [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
The hardware check compared every host with the mainnet figures, so it warned "below minimum" on
the machines the testnet validators run on. It now runs once the network is chosen, compares the
host with that network's tiers, and still only warns. Testnet follows the five Adiri validators:
2 cores (4 vCPU) and 8 GB RAM for a follower, 4 cores (8 vCPU) and 16 GB for public RPC, and
3 cores (6 vCPU) and 16 GB for a validator (4 cores (8 vCPU) recommended), each with a 350 GB SSD
(15,000 IOPS, 240 MB/s). Mainnet keeps the follower and public RPC figures, asks 8 cores
(16 vCPU) and 32 GB ECC RAM of a validator, and 2 TB TLC NVMe of every role (20,000 write IOPS
for a validator, 10,000 for an observer, 300 MB/s). CPU is written as cores with the vCPU count.
The Node Manager UI's setup preflight judges the wizard's network with the same figures. The AWS
one-click stack's `Validator` preset moves from `c7i.8xlarge` to `c7i.2xlarge`, the size of
`FullNode`, and its data volume defaults to 500 GiB (350 allowed) at 15,000 IOPS and 300 MiB/s.
Existing stacks need no change; do not update them to the new template (OPERATOR.md section
2.11).

### Chain configs from the pinned tag, November 2026 -- lib/common 2.2.5, setup-node 2.1.4, edit-config 2.2.2
Part of `scripts-v2.2.0`; see [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
Fresh testnet Docker, signed-release and existing-binary installs have failed since 2026-11-14,
at step 4 of 8, before any key is made. Setup
took `genesis.yaml`, `committee.yaml` and `parameters.yaml` from the default branch of the
telcoin-network repository, whose testnet `committee.yaml` then stopped matching the pinned
sha256. Setup now reads the three files from the tag the script release pins
(`TESTNET_CHAIN_CONFIGS_TAG`, `v0.16.0-adiri`), checks them against the pins, installs them
root-owned in `/etc/telcoin/chain-configs/<network>/` and copies them from there. No checkout is
pulled or moved; with no checkout, setup asks and then clones at the tag. edit-config's menu 13
installs the pinned files the same way instead of pulling, and leaves a node that already has
them alone. Devnet still pulls, and mainnet has no tag yet. Before a host takes this release, a
testnet install on `scripts-v2.1.0` works with `--genesis-dir <dir>`, where `<dir>` holds the
three files of `chain-configs/testnet` at `v0.16.0-adiri`.

### Partner documents at run.telcoin.network, November 2026 -- the four PDFs and their short links, and one-pagers 1.1 that link the guide there
A new repo, `Telcoin-Association/tn-partner-site`, publishes the four partner PDFs at
`https://run.telcoin.network`: `/testnet-node-requirements.pdf`,
`/mainnet-node-requirements.pdf`, `/mno-node-guide.pdf` and `/technical-specification.pdf`, with
the short links `/testnet`, `/mainnet`, `/guide` and `/spec`. File names carry no version, so
each link serves the revision published last. The testnet and mainnet node requirements
one-pagers, now at version 1.1, end their Contact section with a link to
`https://run.telcoin.network/guide` instead of the guide's PDF on GitHub; nothing else on either
page changed. The site reads `docs/partner` from `main` only when it builds, so after a change
under `docs/partner` merges, run its Publish workflow from the Actions tab of tn-partner-site or
with `gh workflow run publish.yml --repo Telcoin-Association/tn-partner-site --ref main`. The
site is current when `source_tree` in `https://run.telcoin.network/source.txt` equals
`git rev-parse origin/main:docs/partner` after `git fetch origin`. `README.md` and `AGENTS.md`
("Partner documents") say how to link one partner document from another, how to publish and
how to check.

### Technical specification 1.3, November 2026 -- no confidentiality footer, because the partner documents are published
The partner documents are now published, so the Telcoin Network Technical Specification
(`docs/partner/technical-specification/`, version 1.3) no longer prints "Telcoin Association
Confidential and Proprietary Information." in its running footer. The footer line prints the
version and date instead, as the cover does, and keeps its place: the specification is still 37
pages, and its content is otherwise unchanged from 1.2. `metadata.yaml` drops the
`confidentiality:` key, and `tools/build-partner-pdf.sh` no longer requires it. The build now
fails when "Confidential and Proprietary" appears, in any case and across line breaks, in a
partner document's Markdown, `metadata.yaml`, `template.html` or `theme.css` (checked before
anything is built) or, when `pdftotext` is installed, in the PDF text.
`AGENTS.md` ("Partner documents") lists it with the other forbidden text.

### Release keys from tn-release-signing, November 2026 -- grantkee's ed25519 key and MavenRain's key, tn-p2p-allow-sync v0.1.2
Part of `scripts-v2.2.0`; see "The release keys" in
[CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
`lib/release-keys/grantkee.asc` is now grantkee's ed25519 key
(`95A38484E1CBD31D773F6AF928FD56AD2F9FAE47`) instead of the RSA key
`4E36D35A4AB61B589861D01AC7173F2377CA7573`, and `lib/release-keys/MavenRain.asc`
(`32F886ADE9C3A88218E4B67CA0A69159FC76DBFD`) is new; `update-scripts.sh` tracks it and
`install.sh` embeds both. The files are byte-for-byte copies of `keys/` in tn-release-signing,
the maintainers' key allowlist, carried as the submodule `vendor/tn-release-signing`;
`tools/check-release-keys.sh` fails when they drift, and the "checksum freshness" CI job runs it.
`lib/common.sh` pins `tn-p2p-allow-sync` v0.1.2, signed with the new key (v0.1.1 is signed only
by the RSA key). Hosts on `scripts-v2.1.0` hold only the RSA key, which no longer signs: they
refuse `scripts-v2.2.0` and re-run the installer once.
Later in this cycle a third key, sstanfield's, was added (see the first entry of this section).

### Worker gateway, November 2026 -- setup-gateway.sh runs telcoin-network's worker gateway, a public JSON-RPC front for transaction submissions
Full release note: [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md). The Changelog
section of README.md has one 2.2.0 entry per script; this summary goes by area.

`setup-gateway.sh` (new, with `lib/gateway.sh`) installs the worker gateway as
`telcoin-gateway.service`: the worker-gateway image under Docker, host network, uid 1101,
read-only, no capability, never pulled by the unit. A submission goes to the worker of the node
it fronts; every other call is proxied to the `--redirect-queries` URL. It has `--enable`,
`--status`, `--refresh` and `--remove`, each with `--json`, in the shape of `setup-alerts.sh`.
Two layouts: `--mode same-host` next to the node (not on mainnet; the node needs
`--healthcheck`) and `--mode standalone` on a host with no node, in front of a validator's
private IPv4. Front `caddy` (the default) serves `https://<domain>/` through this host's Caddy;
`none` listens on `0.0.0.0:8655` over plain HTTP. The settings live in
`/etc/telcoin/gateway/gateway.meta`; an enable with unchanged inputs changes nothing, and a
failure after the first write puts the previous unit back. `setup-gateway.sh` never stops,
starts or restarts the node.
`install-caddy.sh` gains a third managed site, `tn-gateway`, and the phases `gateway-status`,
`gateway-check-dns`, `gateway-enable`, `gateway-disable`, `rpc-advertise` (the gateway's
`https://<host>/` and no WebSocket URL into `node-info.yaml`, one guarded node restart, no
Caddy change) and `rpc-unadvertise`. `firewall-setup.sh --gateway-from <list>|none`, with
`--enable` or `--reset`, lets a gateway host reach the node's RPC and health ports; the list is
stored as `GATEWAY_ALLOW_FROM` and applied again by every `--enable` and `--reset`; while the
node is bound for a gateway, `--reset`, `none` and a list that drops a bound host are refused.
`edit-config.sh --set gateway_upstream=<IPv4>[,...]|off` binds the RPC and the health check to
every interface for those hosts, refused unless `ufw` already admits them and keeps every other
address out, and refused while the node is starting or restarting; a node that was stopped stays
stopped. `check-node.sh` checks the gateway, and on a validator the gateway rules,
binds and advertised URL; on a host with only a gateway it skips the node sections.
`remove-node.sh` removes a gateway before it stops the node and keeps its image and Caddy site;
on a host with no node it removes only a same-host gateway, never one that runs on its own, and
keeps a node's leftovers next to such a gateway. `rpc-advertise` refuses until
`https://<host>/health` answers 200 from the node host. On a host with no node, `--enable` and
`--refresh` refuse an upstream whose chain id belongs to another network than the one named.
Nothing changes for an operator who does not use it, except: every Caddy writer now keeps the
gateway site, and the hostname clash check and the teardown count three sites; `rpc-disable`
leaves an advertisement made by `rpc-advertise` alone, and `rpc-enable` refuses while a gateway
site or advertisement is present; `firewall-setup.sh --json --status` gains `gateway_from`, and
the status screen and the expected rules gain two rows per gateway source; a Caddyfile with the
gateway site counts as a public edge, so 80 and 443 survive a `--reset`;
`firewall-setup.sh --enable` works on a host with a gateway and no node; and the scan of
`remove-node.sh` for other installs no longer offers the gateway's unit and container as a stray
install.
Fix for every operator: `firewall-setup.sh` compared the sources of `--ssh-from` and
`--p2p-from` with the stored list as text, while `ufw` stores `1.2.3.4/32` as `1.2.3.4` and a
CIDR by its network address. Re-entering a source in another spelling, such as `1.2.3.4` after
`1.2.3.4/32`, confirmed its rule and then deleted it as stale; for the SSH list that could lock
the operator out (confirmed on ufw 0.36.2). Sources are now compared the way `ufw` stores them.
Limits: no signed telcoin-network release with a worker-gateway image exists yet. devnet takes a
digest from `ghcr.io/telcoin-association/tn-dev`, `ghcr.io/telcoin-association/tn-worker-gateway`
or `us-docker.pkg.dev/telcoin-network/tn-public/worker-gateway`; testnet and mainnet refuse the
enable until a scripts release pins the image of a signed release (next entry). Later in this
cycle the testnet pin was set to the image of the signed `v0.18.0-adiri` (first entry of this
section); mainnet still refuses. Each client IP
gets 100 requests a second and 32 connections, so a relay that forwards many users'
transactions counts as one client. The runbook is OPERATOR.md section 4.15.

### Worker-gateway pins from signed telcoin-network releases, November 2026 -- testnet and mainnet pins name tn-worker-gateway and the release they come from, checked in CI
Part of `scripts-v2.2.0`; see "setup-gateway 2.2.0 and lib/gateway 2.2.0" in [CHANGELOG/scripts-v2.2.0.md](CHANGELOG/scripts-v2.2.0.md).
`lib/gateway.sh` takes a testnet or mainnet worker-gateway image only from `ghcr.io/telcoin-association/tn-worker-gateway`, the package every signed telcoin-network release publishes it to, and records beside each pin the telcoin-network release it comes from: `GW_TESTNET_IMAGE_PIN` with `GW_TESTNET_PIN_RELEASE`, `GW_MAINNET_IMAGE_PIN` with `GW_MAINNET_PIN_RELEASE`, one line per network.
Both pins stay empty: no signed release with a worker-gateway image exists yet.
Later in this cycle the testnet pin was set to the image of the signed `v0.18.0-adiri` (first entry of this section); the mainnet pin stays empty.
On testnet and mainnet nothing changes for an operator until a scripts release sets a pin: the enable is refused as before, and the refusal now says that a later scripts release pins the image of a signed telcoin-network release.
Devnet also takes `ghcr.io/telcoin-association/tn-dev`, where telcoin-network's unsigned gateway builds go, and the release package.
The maintainer tool `tools/check-gateway-pin.sh` checks a set pin against its release: the release must be a tag of that network, so a release candidate never backs the mainnet pin; `SHA256SUMS-edge.asc` must verify against `lib/release-keys` under the rule node releases follow; `SHA256SUMS-edge` must list only that release's edge files, the worker gateway's among them; and the `IMAGE_DIGEST-worker-gateway` it lists must hold the pin.
The "release manifest" CI job runs it on every `scripts-v*` tag, on every push to main and on a pull request that changes the pins, the verification code, the release keys, the check or a release, and the installer is published only when it passes.
With both pins empty it downloads nothing and passes.

### Node requirements one-pagers 1.0, November 2026 -- one A4 page each for the Adiri testnet and mainnet, from guide 1.9
Two new partner documents for prospective node operators, each a single A4 page with no cover
and no contents: "Adiri testnet node requirements" (`docs/partner/testnet-node-requirements/`)
and "Mainnet node requirements" (`docs/partner/mainnet-node-requirements/`), both version 1.0,
November 2026. A page holds the network's facts, the hardware for each role, the operating
system and host, the ports, the install, what validating takes and the contact address. The
pages follow guide 1.9, which stays their source of truth, and the mainnet page marks
everything not yet decided "set at launch". `tools/build-partner-pdf.sh` builds them by name
or with `--all`, like the guide and the specification: `toc-depth: 0` in `metadata.yaml` now
means no contents and no section numbers, the page bounds are set per document (15 to 150 for
the guide and the specification, exactly 1 for a one-pager), and the "legacy" lint covers the
one-pagers. The two directories hold byte-identical `template.html` and `theme.css`; the
header's status label comes from `badge:` in `metadata.yaml`. `AGENTS.md` ("Partner
documents"), `README.md` and `docs/partner/assets/README.md` list the new documents.

### Partner guide 1.5 and technical specification 1.2, November 2026 -- the documents describe telcoin-network main at 7167e7800
`main` (28a7cc7: the mainnet hardening round and scripts-v2.0.0, the devnet Docker images, a
dependabot bump) is merged into the `docs/technical-specification` branch; the conflicts in
`AGENTS.md`, `CHANGELOG.md`, `OPERATOR.md`, `followup.md`, the guide and the task notes keep
both sides. The guide (1.5) and the specification (1.2) now describe telcoin-network `main` at
7167e7800 (2 November 2026, 27 commits past `v0.16.0-adiri`, still the newest tag; the
specification's cover prints `Protocol v0.16.0-adiri, main at 7167e7800`, and its Introduction
says so). Where an operator acts differently on the two, the guide, OPERATOR.md and README.md
name the release ("on `v0.16.0-adiri`", "from the next release"); a committee node takes the
tndb update from a terminal, because the Node Manager UI's `--json` apply rolls back on its own
after a failed check.
Corrected: a committee member whose newest epoch record is for a later epoch starts the epoch
as `CvvInactive` (2635e26a); a `CvvInactive` node refuses new `eth_sendRawTransaction` calls with
`validator is inactive; retry another endpoint` instead of holding them (#1553); the certifier
and vote-barrier lines end `; ending the epoch (the node stops if its stores cannot write)`,
after which the node exits with status 1 and systemd restarts it (#1558); a dial tries a peer's
signed addresses in turn, 10 seconds each, four at most, 45 seconds in all (#1690); committee
members count against the fixed connection ceilings (128 per swarm, 8 per peer); the release
hand check reads the `gpgv --status-fd 1` status lines, because `gpgv` prints `Good signature
from` and exits 0 on an expired or revoked key (#694). Added: the consensus database of the next
release is tndb at `consensus-db/tndb/{epoch,kad,cache}`, migrated from MDBX on its first start,
one way; the `Cannot check database (epoch)` check and its remedy exist from that release only, and
`v0.16.0-adiri` has no such check (#1572, #1558); the QUIC
receive windows (2 MiB per stream, 4 MiB per connection, 256 streams) and the gossip frame
limits (#1677 and the security merges); the sync-stream admission tiers with slots reserved for
the committee and the Mild penalty for a held slot; gossip from authors outside a replayed
epoch's allowlist is dropped without penalty; workers serve batches for their own epoch and the
one before (#1737) and the batch requester's time bounds (#1740); a bare `--healthcheck <port>`
binds loopback from the next release (#1696); `admission` and `serve_budget` join the opt-in
`network-config` keys; a lowered worker count hands the removed workers' transactions to worker
0 (#1544-#1546); mainnet is planned with six-hour epochs (#1559); the `Commit SHA` and
`Build Features` lines of `--version` in the release hand check; three host settings from the
hardware page (ext4 or xfs, no address-space limit, power saving off). The fork table, the
hardware figures, the clock-drift rule, the rejoin window, the chain-config pins and the stdin
passphrase delivery are unchanged. `--bls-passphrase-source credential` and
`--bootstrap-peers-file` (#1715) are script follow-ups, not document changes.
Both covers print the month only ("November 2026", never a day); the guide template now guards
its `dcterms` tags like the specification's, so a month-only date leaves the PDFs without a
creation date and the build byte-reproducible. The guide's contact is `devs@telcoin.org`
throughout (main's guide 1.3.3 said `support@telcoin.org`); OPERATOR.md and README.md keep
`support@telcoin.org`. Both PDFs are rebuilt in the `tn-pdf-tools` container (pandoc 3.8.3,
WeasyPrint 70.0). Nothing updater-tracked changed.

### Devnet Docker images, October 2026 -- lib/common v2.0.1, setup-node v2.0.1, update-node v2.0.1, edit-config v2.0.1, telcoin-ui v2.0.1
A devnet node can now run as a Docker install. lib/common, setup-node, update-node and
edit-config are 2.0.1. The UI server is 2.0.1 too (`UI_VERSION`), but only to keep its copies
of the library rules in step: it still refuses devnet. Testnet and mainnet behave as before,
except that `tn_docker_repo_ok` now refuses a repository string containing whitespace and
refusal messages mention the devnet grammar.

#### Image repositories
`TN_DEVNET_IMAGE_REPO` is the public legacy Artifact Registry repository,
`us-docker.pkg.dev/telcoin-network/tn-public/adiri`. `TN_DEVNET_IMAGE_REPOS` also allows
`ghcr.io/telcoin-association/telcoin-network`, the way `TN_TESTNET_IMAGE_REPOS` does on testnet,
and `tn_docker_repo_ok` reads the network's list on testnet and devnet. A devnet image runs by
digest, `<repository>@sha256:<64 hex>`, and the devnet fleet always pins it that way.

#### Devnet tags
Devnet tags end in `-devnet`, such as `v0.2.0-devnet`: `tn_release_tag_ok` takes
`^[A-Za-z0-9][A-Za-z0-9._-]*-devnet$` on devnet (ASCII letters and digits only, in every
locale), and ui/server.py has the same rule. The rule is there for named tags and to match the
UI. `tn_release_tag_final` is false on devnet, so no newest-release pick runs there, and an
image named by tag is still refused unless `TN_DOCKER_REQUIRE_DIGEST=0`.
`setup-node.sh --release-tag` is refused on devnet, because a devnet tag has no signed release.

#### Network checks
`update-node.sh --json --ref <repository>@sha256:...`, the chain id check after an apply and an
image change in edit-config.sh now take the network from `_tn_guard_network` instead of
`detect_network`, and so does the image comparison in `update-node.sh --check`.
`_tn_guard_network` also reads `NETWORK=devnet` from `.node-meta`, so a devnet host can change
its image by digest: `update-node.sh --json --prepare --ref <repository>@sha256:<digest>`, then
`update-node.sh --json --apply --yes`, or `edit-config.sh --set docker_image=`. The
interactive update picker offers no digest. `--check` does not find a newer image on devnet:
`latest_docker_ref` goes through `detect_network` and devnet has no release feed, so the
comparison is never reached there. `tn_docker_image_allowed`, and so `validate_docker_image`,
falls back to
`_tn_guard_network` when neither its argument nor the `NETWORK` global names a network. Before,
it fell back to `tn_detect_network`, so the checks that pass no network (edit-config's
start-script swap, update-node's pending `NEW_IMAGE`) refused every devnet image.
`tn_detect_network` is unchanged and still returns 1 on devnet.

#### Caveat
`tn-public/adiri` also holds the testnet images, so the allow-list cannot stop a testnet image
from being pinned on a devnet node. The real guard is the digest pin together with the
`telcoin --version` probe in the devnet fleet tooling.

### Mainnet hardening round, October 2026 -- scripts-v2.0.0, update-scripts v2.0.0
Full release note: [CHANGELOG/scripts-v2.0.0.md](CHANGELOG/scripts-v2.0.0.md).

Note (November 2026): `scripts-v2.0.0` was never tagged. The SSH signatures below
(`MANIFEST.sig` against `lib/allowed_signers`) are retired, and the single image package named
below never held a release. The first signed script release is `scripts-v2.1.0` (serial 1),
signed with OpenPGP (`MANIFEST.asc`, `lib/release-keys/`), and from it each network has its own
image package; see [CHANGELOG/scripts-v2.1.0.md](CHANGELOG/scripts-v2.1.0.md).

This round prepares the scripts for mainnet and is the first tagged, signed script release,
`scripts-v2.0.0`. Every operator script moves to 2.0.0, with lib/common 2.0.0, lib/fallback
1.1.0, lib/observability 2.0.0, testnet add-ons 1.1.0, telcoin-ui 2.0.0 (`HELPER_API` 3) and
install-ui 2.0.0. The Changelog section of README.md has one entry per script; this summary
goes by area.

#### Signed script updates
update-scripts reads `RELEASE` on main and installs a `scripts-v*` tag only when its
`MANIFEST.sig` verifies against `lib/allowed_signers`. It refuses a lower serial, or the same
serial with different content, and stages and checks every changed file before it installs
all of them or none. install.sh is pinned to one tag and carries the signer list; the copy on
main refuses to run. The updater no longer redeploys the UI by itself: it prints
`sudo bash ui/install-ui.sh --update`.

#### Root-owned layout
Root owns `/opt/telcoin`, `/etc/telcoin`, the start script (now
`/usr/local/libexec/telcoin/tn-start`, or `tn-start-docker`) and the node binary; the service
account owns only the data dir. Listener addresses move to `/etc/telcoin/node.env`, the log
dir becomes root:telcoin-log, backups go to `/var/backups/telcoin` and the update lock to
`/run/telcoin/update.lock`. The first root run of update-node, edit-config, install-caddy or
`prepare-stake --rotate-address` migrates an existing testnet host in place; a mainnet host on
the old layout is refused and installed fresh. The service account is no longer forced to UID
1101.

#### BLS passphrase
The passphrase is an encrypted systemd credential, `/etc/telcoin/bls-passphrase.cred`
(`host+tpm2` when the host has a TPM, else `host`), and the start script feeds it to the node
on stdin. It is never on a command line or in a unit `Environment=`. setup-node takes it with
`--passphrase-stdin`; `edit-config.sh --migrate-credential` moves an existing install, and
`--reseal` re-encrypts it. Mainnet needs systemd 255 (Ubuntu 24.04). The old TPM-unseal method
is gone.

#### Node releases and images
Releases are checked with `gpgv` against the keys in `lib/release-keys/`, and the tarball,
`IMAGE_DIGEST` and chain-config hashes against `SHA256SUMS`. The first key ships with this
release: `lib/release-keys/grantkee.asc` (primary `4E36D35A4AB61B589861D01AC7173F2377CA7573`,
expires 2028-10-16), tracked by the updater like the scripts; the UI's copy takes it with
`install-ui.sh --update`. A release needs a good signature by a shipped key; a BADSIG by any
key, an expired or revoked key and an expired signature refuse it, and a further signature by
a key that has not shipped yet is a warning that names its key id. Updates take release tags only
(testnet `vX.Y.Z-adiri`, mainnet `vX.Y.Z`), refuse downgrades and check afterwards that a
voting node votes again. Testnet also takes a release candidate, `vX.Y.Z-adiri-rcN`, when it is
named; no newest-release pick takes one, and an rc sorts below its final. Source builds run as
`tn-build`. Docker images run by digest from `ghcr.io/telcoin-association/telcoin-network`, where
the release pipeline publishes them for both networks (testnet also takes the legacy Artifact
Registry repository), and the newest image is the one the signed `IMAGE_DIGEST` of the newest
release on GitHub names. On testnet, while there is no release on GitHub, the scripts fall back
to the legacy repository and then `DEFAULT_DOCKER_IMAGE` (`v0.16.0-adiri`), with a warning.
Docker comes from its own apt repository after a key check, and `live-restore` is on.

#### Restarts and the committee
Before setup-node, update-node, edit-config, migrate-node-naming or an add-on stops or
restarts a committee node, it checks that the members already down plus this one would not
halt consensus; `--allow-quorum-risk` overrides the check for a coordinated restart. The node
unit and the Docker container run sandboxed, and mainnet logs to the journal by default.

#### Firewall and add-ons
firewall-setup takes `--ssh-from` and `--p2p-from` source lists (mainnet needs one for SSH),
puts the old rules back on any failure, and hardens sshd through a drop-in. The VPN add-on
reads revocable maintainer keys from a `KEYS` file and gives `tnadmin` a recovery command list
instead of full root. Observability runs Alloy as its own account. Caddy pins its apt key,
moves its admin API to a socket and needs a 16-character dashboard password.

#### Node Manager UI
The UI needs a per-install token on every call; `open-ui.sh` opens
`http://127.0.0.1:8080/#t=<token>`. install-ui builds root-owned trees and a hashed venv. The
wizard's default Docker image comes from the library's newest-image pick, never a release
candidate.

#### Before you update
Run `update-scripts.sh` once, then let the next update-node or edit-config run migrate the
layout, and run `sudo bash edit-config.sh --migrate-credential` when it suits you. UI hosts run
the printed `install-ui.sh --update`. The release note has the full order and the new
refusals.

#### Still open
The mainnet image repository is now set: ghcr.io, as for testnet. The mainnet genesis,
committee and parameters hashes are not set yet, so no mainnet release can be verified and
mainnet installs, Docker installs among them, are refused until they are. The mainnet public
RPC is set at launch.

### Partner guide 1.4, October 2026 -- the guide describes telcoin-network main
The MNO node guide (`docs/partner/mno-node-guide/`, version 1.4) now describes telcoin-network
`main` at 98849a221, three merges past `v0.16.0-adiri` (#1622, #1647 and #1572, the epoch
restart recovery). Corrected: a validator holds its vote on a header timestamped ahead of its
clock, up to one second on adiri, and rejects one more than five to six seconds ahead (its drift
tolerance plus the five-second vote timeout); the old "rejects more than a second ahead" line was
wrong. Added: a committee node stopped inside the
epoch-boundary window repairs its epoch records on restart and logs warnings that need no
action; a node whose epoch database fails its start-up check stops with `Cannot check database
(epoch)` and the Service and keys row gives the remedy (move `consensus-db/epoch`, the epoch in
progress, aside once the network has closed that epoch, never `consensus-db/epochs`); the
`initiating node shutdown` line after which the node keeps running but cannot vote until it is
restarted; a `CvvInactive` member rejoins within 20 rounds of the newest commit and logs
`attempting to rejoin consensus`; a worker the network has dropped answers
`eth_sendRawTransaction` with `-32000` `worker is inactive`; bootstrap peers are
discovery hints only; and a short note on the opt-in `network-config` keys (`process_budget`,
`source_admission`, `trusted_nodes`, `committee_peers`). OPERATOR.md and README.md carry the
same facts in their own style. Nothing updater-tracked changed.

### Partner documents, October 2026 -- docs/partner/ reorganised, technical specification added
`docs/partner/` now holds one directory per partner document plus a shared `assets/` tree.
The MNO node guide moved unchanged into `docs/partner/mno-node-guide/` (version 1.3: the
partner contact is `devs@telcoin.org`). `docs/partner/technical-specification/` is new: the
Telcoin Network Technical Specification the Association hands to partners, transcribed from
the April 2026 document into Markdown, brought up to telcoin-network `v0.16.0-adiri`
(`protocol:` in its `metadata.yaml`), and rendered with its own template and theme (Inter,
the light lavender palette, the card cover) into a committed PDF. `tools/build-partner-pdf.sh`
takes the document name or `--all`; the reference toolchain is pandoc 3.12.1, WeasyPrint
70.0 and poppler 26.10.0. AGENTS.md "Partner documents" has the rules. Nothing updater-tracked
changed.

### v0.16.0-adiri round, October 2026 -- update-scripts v1.1.72
Full release note: [CHANGELOG/v0.16.0-adiri.md](CHANGELOG/v0.16.0-adiri.md).

This round moves the adiri testnet to `v0.16.0-adiri` (telcoin-network `d72cc2bc`). Operators
receive the scripts below through `update-scripts.sh` v1.1.72; the Changelog section of
README.md has one entry per script and a "testnet baseline" entry for the release itself.

#### One-way updates
The first start of `v0.16.0-adiri` migrates the consensus store in the data dir, and older
releases cannot open it afterwards. update-node v1.2.1 treats an apply across that line as
one-way: it warns before it stops the node, warns again when the disk has less than twice the
largest `epoch-N` free, asks an interactive operator about a snapshot, and gives the first start
600 seconds unless `TN_UPDATE_VERIFY_TIMEOUT` is a number. A failed check no longer rolls back;
the node is not stopped, and the error says how to restore the pre-update snapshot. In `--json`
mode the failed `done` carries `"rolled_back":false` and `"storage_migration":true`, `--check`
reports `storage_migration`, and prepare sends the warning so the Node Manager UI shows it
before Apply. A source install's running release comes from the version marker, not the
checkout, and a running release that cannot be read counts as older.

#### Defaults
lib/common v1.6.1 and telcoin-ui v1.9.1 name `v0.16.0-adiri` as the fallback image and in the
UI's placeholders. The UI bump also redeploys the UI's copy of update-node.

#### Docs
README.md, OPERATOR.md and the partner guide (version 1.2) describe one-way updates, how to
snapshot the data dir before one and how to go back, and the release's other visible changes:
`--observer` is now an argument error (exit status 2), the `telcoin.pid` lock, the refusal of
wildcard and port-0 advertised addresses, `/health/network`, and an explicit `--http.api` list
that no longer serves `tn_*` methods unless it names `tn`. No new fork is armed
(`subsecond_timestamp_fork_epoch=4294967295`).

### Backlog round, October 2026 -- update-scripts v1.1.70
This round worked through the `followup.md` backlog left by the public-RPC and observer-flag
work. Operators receive every script below through `update-scripts.sh` v1.1.70. The Changelog
section of README.md has one entry per script; this summary goes by area.

#### Library
`lib/common.sh` v1.6.0 (v1.5.0 was folded into it) holds the helpers the scripts below share:
JSON-RPC calls that report why they failed, epoch and stake-amount reads, a keytool runner that
uses the node's own release, `node-info.yaml` readers for both worker layouts, launch-file edits
that touch only the live node command, and the epoch-boundary wait, which a signal interrupts
at once instead of after the next poll. Its constants name
`https://rpc.adiri.tel` as the testnet RPC, `https://telscan.io` as the explorer and 487 as the
mainnet chain ID, and the oldest testnet release it accepts is v0.13.0-adiri. The hardware check
counts physical cores, so an 8-vCPU VM with 4 physical cores reads as below the validator
minimum, and `getValidator` replies are decoded strictly. `lib/fallback.sh` v1.0.3 deprecates
`tn_resolve_node_type`, which nothing calls any more.

#### Setup and configuration
`setup-node.sh` v1.3.0 checks every input before it asks for root, refuses testnet releases older
than v0.13.0-adiri, and carries the install method and the image or binary chosen at keygen
through to finalize, so a UI install whose image was picked automatically no longer fails while
it writes the start wrapper. It adds `--bootstrap-peers FILE`, `--enable-state-export`,
`--state-export-keep N` and `--help`; each node flag is checked against the installed release
before any key is made. `.node-meta` is updated one key at a time and no longer carries
`NODE_TYPE`. A `--json` keygen refuses up front, before root and before any build, when
`--address`, one of the four multiaddrs or `TN_BLS_PASSPHRASE` is missing. `edit-config.sh`
v1.3.0 adds bootstrap peers, state export and `allow_private_forward_targets` (devnet only) to
its menu and to `--set`. It takes the update lock, refuses a chain-config refresh that would
change the chain ID, and does not restart the node for an edit that changes nothing. An edit
interrupted before its restart is rolled back. Both scripts need lib/common v1.6.0 and say so.

#### Updates and restarts
update-node v1.2.0, edit-config v1.3.0, install-caddy v1.4.0, setup-observability v1.2.1 and
`prepare-stake.sh --rotate-address` (v1.0.0) hold the restart of a node that votes in the
current committee when the epoch boundary is at most five minutes away, and restart once the
epoch has closed and settled, waiting 30 minutes at most. `--no-epoch-wait` (update-node,
edit-config) or `TN_SKIP_EPOCH_WAIT=1` skips the wait, a rollback never waits, and a node outside
the committee is never held. update-node's `--json` runs end with exactly one `done` event, a ref
that starts with `-` is refused, and a killed update no longer leaves the update lock held.
remove-node v1.2.9 and migrate-node-naming v1.2.1 run under macOS `/bin/bash` 3.2, and a
migration removes the old `NODE_TYPE` hint instead of writing it.

#### Public RPC
`install-caddy.sh` v1.4.0 writes RPC block v2. Its WebSocket match ignores case, so an upgrade
that comes through Google's load balancer or nginx gets 101 instead of 405; a browser gets a 405
page that says the hostname is a JSON-RPC endpoint; a request body over 2 MB gets 413.
`rpc-status` reports a block written by an older version as stale, with the command that
refreshes it (a Caddy reload, no node restart). The advertised RPC in `node-info.yaml` is written
with the node's own `keytool set-rpc`, and the node is not restarted when the value already
matches. rpc-enable and rpc-disable keep the public RPC keys in `.node-meta` current, and
rpc-disable takes the Caddy site down before it withdraws the advertisement. Edits that restart
the node take the update lock, hostnames follow a strict rule, Caddyfile backups are pruned to
the newest five, and Caddy older than 2.8.0 is refused.

#### Health check
`check-node.sh` v1.2.0 compares the node with the network recorded in `.node-meta`, so a devnet
node is no longer reported as a chain ID mismatch, and its testnet comparison endpoint is
`https://rpc.adiri.tel`. When the comparison endpoint serves another chain, as
`https://rpc.telcoin.network` does until mainnet launches, it warns and skips the comparison.
Whether a node missing from the latest headers is an error now follows on-chain committee
membership, the authority ID comes from the node's own `tn_info`, and reputation is read from the
key the live RPC returns. A new epoch section shows the next boundary, committee membership for
this epoch and the next two, a staked validator's activation epoch and earliest seat, and the
worker count against `WorkerConfigs.numWorkers()`. The report runs to the end on macOS, and the
wss probe returns as soon as the upgrade answers instead of waiting eight seconds.

#### Firewall and add-ons
`firewall-setup.sh` v1.6.0 opens the node's own P2P ports, read from its launch line and then
`node-info.yaml` (every worker), instead of the fixed 49590 and 49594. Enabling the firewall
allows 80 and 443 whenever Caddy serves a site on the box, so turning ufw on no longer takes the
public RPC or the dashboard offline, and "View current firewall status" works again with ufw
active (it had stopped early since v1.1.1). `setup-observability.sh` v1.2.1 with
`lib/observability.sh` v1.0.2 ignores commented-out flags, says why a flag could not be added,
records nothing and skips the restart when a flag is still missing, and waits for the epoch
boundary before it restarts a committee node.

#### Staking helper
`prepare-stake.sh` v1.0.0 is new. It checks a node before it stakes: that the network RPC serves
the node's chain, that the address holds the whitelist NFT, its stake status, the stake amount
the registry asks for now, the TEL balance, and the calldata from the node's own keytool. It
simulates `stake()`, names any revert with what to do, and prints the `cast send` commands for
`stake()` and `activate()` with the epoch arithmetic. It sends nothing and never reads a private
key. `--rotate-address 0xNEW` re-signs the proof of possession for another execution address and
is refused once either address has staked; it asks for the BLS passphrase before it takes the
update lock, so an unanswered prompt never holds up another script. `install.sh` installs the
script and the updater tracks it.

#### Node Manager UI
telcoin-ui v1.9.0 needs install-ui v1.4.0 (helper API 2); a UI updated without re-running the
installer shows a "helper outdated" banner. The setup wizard offers public RPC with a hostname and
a DNS check. The System tab's RPC card shows what the node advertises, offers to refresh a stale
Caddy block, and can move the dashboard off the RPC hostname in the same step. The validator view
is decided from the network first (the node's `getValidator` record on the public RPC), so a
newly staked validator opens in the validator view while it syncs, and `NODE_TYPE` no longer
picks the view. On a synced node that view counts down to the epoch boundary and shows the
activation epoch and the earliest committee seat. Every action stream ends with one `done`, and
updates and config saves no longer use EventSource, whose reconnect could run an action twice.
Hostnames follow one strict rule in the page, the server and the helper. The role check never
waits on a public RPC endpoint inside a request: a background thread refreshes the network's
answer, each endpoint's chain ID is remembered for an hour, and a failing endpoint is backed off.

#### Updater and integrity
`update-scripts.sh` v1.1.70 fails closed: a file whose `.sha256` sidecar is missing, empty or
unreadable is not installed, the updater checks its own replacement against its sidecar before it
relaunches, `lib/common.sh` and `lib/fallback.sh` are installed together or not at all, and the
run exits 1 when any file failed. It now runs under macOS `/bin/bash` 3.2 (v1.1.69 stopped at
`declare -g`) and fetches `prepare-stake.sh`. `--help` prints the usage without contacting
GitHub, and an unknown argument is refused instead of ignored. An interrupted run removes the
files it downloaded but did not install, and a checksum the updater cannot download for its own
replacement is reported as a network error. `install.sh`, which is not
updater-tracked, installs `prepare-stake.sh`, ends with a link to the operator runbook, and no
longer stops when a script is missing from the download.

#### Maintainer tooling and CI
`tools/check-bash32.sh` flags bash 4+ syntax that macOS `/bin/bash` 3.2 parses but cannot run,
such as `declare -A`, `${v,,}`, `mapfile`, `&>>` and negative subscripts, including inside
one-line `case` arms. CI runs it on every `*.sh` under `/bin/bash` on macOS and under bash on
Ubuntu, and runs the UI tests: `ui/test_*.py`, and `ui/tests/helper_test.sh` under bash 3.2 and 5.
`ui/dev/serve.py` serves the page against canned scenarios for walk-throughs. None of this ships
to operators.

#### Docs
README.md and OPERATOR.md describe every new flag, the epoch wait, `prepare-stake.sh`, bootstrap
peers and the canonical endpoints: `https://rpc.adiri.tel` for testnet, and
`https://rpc.telcoin.network`, which serves the testnet chain until mainnet launches. The partner
guide is at version 1.1. The upstream fixes from the old "Docs upstream" list (the staking ABI,
worker port 49594, the `p2p_info.workers` shape, endpoints and explorers, the support address,
advertising an RPC endpoint) sit on a telcoin-network docs branch prepared locally, to be opened
as a PR; a devnet-genesis commit corrects the `config.sh` comment.

#### Security
Hardening in this round:

- Launch-file edits refuse a value with an unquoted shell metacharacter, and a systemd unit
  refuses `$`, `%` and backticks, so an edited flag value cannot become a second command in the
  start wrapper (lib/common v1.6.0).
- Every interactive answer and `--json` flag that reaches the root-run start wrapper, the unit or
  `.node-meta` is validated: ports, directories, the Docker image, the binary path, the execution
  address and the listener addresses. A pasted value such as `9101;id` can no longer be written
  there, and a prompt asks again until its answer is valid (setup-node v1.3.0).
- An interrupted UI config save can no longer leave an unapplied edit on disk for the next
  restart to pick up: edit-config rolls the edit back when the run ends before its restart
  (edit-config v1.3.0).
- A bootstrap-peers map is never echoed back: a rejected map is reported with the parser's reason
  and the value replaced. setup-node and edit-config accept only a peers file that other users can
  already read, because the installed copy is world-readable and the parse check puts the map on
  a command line, so the UI cannot be used to read a line of a root-only file (setup-node v1.3.0,
  edit-config v1.3.0, lib/common v1.6.0).
- The UI helper no longer takes a role argument, which shrinks its sudoers whitelist. install-ui
  v1.4.0 checks the new whitelist with `visudo -c` under a name sudo ignores and installs it last,
  so a rejected whitelist never replaces the live one.
- check-node no longer `eval`s strings taken from the consensus header the RPC returns. An answer
  holding `$(...)` would have run under sudo (present since 1.1.x); only base58 IDs and plain
  integers get through now (check-node v1.2.0).
- The updater installs nothing whose sidecar is missing and verifies its own replacement before it
  relaunches (update-scripts v1.1.70).
- update-node refuses a ref that starts with `-`, in `--json` runs and at the interactive prompt
  alike, so a ref can no longer pass an option to git or docker running as root (update-node
  v1.2.0).
- The observability add-on checks its input before it touches Alloy: `METRICS_PORT` must be a
  port number, and the launch-file edits are rehearsed first (setup-observability v1.2.1,
  lib/observability v1.0.2).
- A public RPC block caps request bodies at 2 MB; a larger JSON-RPC request gets 413 and never
  reaches reth in full (install-caddy v1.4.0).
- prepare-stake never puts the BLS passphrase or a key on a command line. The passphrase reaches
  only the keytool call that re-signs, through its environment; no private key is read or asked
  for, and the printed signing note warns against `cast --private-key`, which `ps` shows to every
  user of the machine (prepare-stake v1.0.0).
- The update lock is released on SIGTERM even while an orphaned child still holds its descriptor,
  and update-node's long-running children no longer inherit it, so a killed update does not block
  the next one (lib/common v1.6.0, update-node v1.2.0).

#### Known remaining
`followup.md` lists what this round left open, each item with its reason: provisioning more than
one worker, the fleet Caddy changes in the maintainer repo, the upstream docs PR, the ownership of
`/opt/telcoin`, `/etc/telcoin` and `.node-meta` (a security item with a recommended fix), and
smaller script and UI gaps.

### Partner guide for mobile network operators -- docs/partner/
`docs/partner/mno-node-guide.md` is the runbook rewritten for a partner reader, with no
legacy-install material and support@telcoin.org as the only contact. `tools/build-partner-pdf.sh`
renders it through pandoc and WeasyPrint into the branded `docs/partner/mno-node-guide.pdf`
(Telcoin colours, Geist fonts, cover, contents and running headers), which is committed next
to its sources. AGENTS.md has the sync rule.

### One contact address -- support@telcoin.org
The `setup-node.sh` welcome banner, `OPERATOR.md` and the README now give support@telcoin.org
for everything, validator onboarding, approval and hardware included. Ships in setup-node
v1.2.1 and update-scripts v1.1.69.

### Operator runbook -- `OPERATOR.md`
A standalone runbook (deploy, sync, public RPC, stake, activate, day-2 operations) now lives
at the repo root; README stays the reference and links to it. `followup.md` holds the
operator-facing backlog.

### Dynamic node role -- `setup-node.sh` replaces the observer/validator split
Telcoin Network decides a node's role from on-chain committee membership each epoch, not
from a setup-time flag: a staked validator that is out of the committee behaves exactly like
a never-staked full node, and both just follow consensus. Setup no longer splits into
observer vs validator. `setup-node.sh` is the canonical installer; `setup-observer.sh` and
`setup-validator.sh` stay as thin deprecated shims that forward to it. The `--observer`
binary flag is removed and is no longer emitted anywhere, the Vault `start-telcoin.sh`
example included. Because any node can later stake and join the committee, `firewall-setup.sh`
now opens the P2P consensus ports (UDP 49590 primary, 49594 worker) on every node; one that
staked behind a closed firewall would be unreachable and silently miss consensus. The
hardware preflight checks against the 8 cores / 16 GB / 500 GB baseline to run a node and
prints the 16 cores / 128 GB / 4 TB validator spec as informational, not a hard requirement.
The web UI selects the validator dashboard from the on-chain `tn_isValidator` RPC rather than
a manual toggle; `.node-meta` keeps `NODE_TYPE` only as a non-authoritative default-view hint
(new installs write `observer`). Existing per-role installs keep working via `lib/fallback.sh`,
and `migrate-node-naming.sh` is the safe, opt-in path onto the unified layout.
Superseded in part: hardware tiers now follow the per-role numbers in telcoin-network's
hardware-requirements page (validator minimum 8 physical cores / 32 GB ECC / 2 TB NVMe) and
the validator view follows the on-chain stake status (`getValidator`) rather than
`tn_isValidator`; see the README changelog. setup-node v1.3.0 and migrate-node-naming v1.2.1
remove `NODE_TYPE` from `.node-meta`, and the UI asks the network first.

### Unified node naming -- single `telcoin` identity
Collapses the historical dual observer/validator identity into one identity for
NEW installs (operators run one node per VM). The systemd unit, docker `--name`,
and log files are all named `telcoin` (`telcoin.service`); config and data live
directly in `/etc/telcoin` and `/var/lib/telcoin` (no `/observer` or `/validator`
suffix), with the node type recorded as `NODE_TYPE=` in `/etc/telcoin/.node-meta`.
Drops the `--instance` flag, so observers now use the reth default RPC/WS ports
8545/8546. Existing per-role installs (`telcoin-validator` / `telcoin-observer`
units, `/etc/telcoin/<role>`, `/var/lib/telcoin/<role>`) keep working untouched
via the new `lib/fallback.sh` compatibility shim -- the management scripts detect
them and operate on them in place rather than renaming or migrating anything.

### Opt-in migration to unified naming -- `migrate-node-naming.sh`
New on-node script that migrates a legacy `telcoin-{observer,validator}` install to
the unified layout on demand (the fallback shim never migrates on its own). It
stops the node, relocates `/etc/telcoin/<role>` and `/var/lib/telcoin/<role>` up to
`/etc/telcoin` and `/var/lib/telcoin`, rewrites the unit + start wrapper to the
unified paths / `--name telcoin`, sets `NODE_TYPE=` in `.node-meta`, then restarts
as `telcoin.service`. For an observer it also converts to a validator -- it deletes
the single `--observer` launch line (the only runtime difference between the two)
and sets `NODE_TYPE=validator`, for an observer later staked + activated on-chain.
The node keeps its existing BLS key; RPC/WS ports are preserved (the `--instance` in
the launch flags is untouched). Idempotent, collision-guarded, and self-rolling-back
(restores the legacy unit/wrapper, moves the dirs back, restarts the legacy service
on any failure). Shipped via `update-scripts.sh`.

### Node Manager UI -- detect a staked validator on-chain
The dashboard now reads a node's TRUE role from the chain instead of only its
`NODE_TYPE`: after the node is synced it calls `tn_isValidator` with the node's BLS
key (base58 -> the 96-byte `0x` hex the contract requires) and, when true, shows the
node on the validator tab and renders the validator dashboard. So an observer that
was staked + activated is displayed correctly even before it is migrated. (UI 1.7.66.)

### v1.1.39
`pick_source_version` distinguishes "at tip of main" from "behind main";
replaces the binary `on_main` check with a tip/behind/none state machine.

### v1.1.38
`pick_source_version`: fixes wrong "<-- current" marker on tag lists via
proper exact-match detection; hides source versions older than v0.9.1.

### v1.1.37
Hotfix: removes duplicate readonly `TN_SOURCE_DIR` in update-node.sh that
slipped through v1.1.36 (would otherwise abort the script on start).

### v1.1.36
Source-build picker now follows official Telcoin testnet guidance: defaults
to the latest `-adiri` tag rather than `main`.

### v1.1.35
update-node.sh shows available versions upfront in a numbered menu (marks
current + latest) before prompting prepare/apply.

### v1.1.34
New update-node.sh: two-phase prepare/apply workflow for safe node version
upgrades (source + Docker), with auto-rollback on health-check failure.

### v1.1.33
check-node.sh adds EVM execution state (`eth_blockNumber` + `eth_syncing`);
older changelog entries (v1.1.28 and earlier) moved to this CHANGELOG.md.

### v1.1.32
check-node.sh auto-detects node type from installed systemd units;
`--observer` / `--validator` are now optional.

### v1.1.31
check-node.sh redesigned around the consensus RPC (`tn_latestConsensusHeader`):
adds author-presence and reputation checks; removes the fragile log-grep
heuristics that produced false positives.

### v1.1.30
firewall-setup.sh "recommended defaults" now opens every port a node
actually needs (SSH, Uptime Kuma, validator UDP) instead of just SSH.

### v1.1.29
Audit-driven hardening pass across all scripts: input validation, backups
before unit-file edits, atomic SSH port change, pre-increment counters to
avoid the `set -e` post-increment trap.

### v1.1.28
Hotfix: applies the v1.1.27 network-selection fix to setup-validator.sh
(missed due to differing script structure).

### v1.1.27
Network selection now happens before install method selection so testnet
source builds correctly receive `--features faucet`.

### v1.1.26
Service user is added to the `tss` group when TPM passphrase method is
selected (required for `/dev/tpmrm0` access).

### v1.1.25
Corrects the TPM unseal sequence (uses `tpm2_load` before `tpm2_unseal`);
adds a TPM seal-verification step before deleting the plaintext file.

### v1.1.24
When TPM passphrase method is used, `LoadCredential` is no longer written
to the systemd unit (fixes `status=243/CREDENTIALS` startup failure).

### v1.1.23
Adds optional TPM/vTPM passphrase sealing for binary/source installs
(GCP Shielded VMs, AWS Nitro, bare-metal TPM2); falls back to LoadCredential.

### v1.1.22
Binary/source installs use systemd `LoadCredential` for the BLS passphrase;
adds a hard systemd 247+ check; install-method selection moved to preflight.

### v1.1.21
Adds Uptime Kuma port to firewall-setup.sh; partial-install detection in
remove-node.sh; service user/group name validation.

### v1.1.20
Adds clang and libclang-dev to source-build deps; auto-installs the Rust
toolchain version declared in `rust-toolchain.toml` before building.

### v1.1.19
Adds branch/tag selection for source builds; testnet builds always include
`--features faucet`.

### v1.1.18
Source builds: internal/external IP split (binds internal, advertises
public); auto-install of missing build dependencies.

### v1.1.17
Fixes edit-config.sh refresh-chain-configs chown error when the service
group does not exist on the system.

### v1.1.16
Updates default Docker image to `v0.9.1-adiri`.

### v1.1.15
Updates default Docker image to `v0.9.1-adiri`.

### v1.1.14
Fixes setup-observer.sh final summary `primary_multiaddr` unbound-variable
error.

### v1.1.13
Setup scripts: network-binding choice now happens before keytool key
generation (previously keys were generated with `127.0.0.1`, causing
consensus failures).

### v1.1.12
Fixes observer keytool key generation -- adds the missing
`--external-primary-addr` and `--external-worker-addrs` flags.

### v1.1.11
Fixes check-node.sh P2P peer-count crash on some systems; simplifies to
count all unique peers since startup.

### v1.1.10
Fixes check-node.sh peer-check crash when sudo requires a password (the
log file is world-readable, so sudo is not needed).

### v1.1.9
Fixes check-node.sh P2P peer count showing `00` instead of `0` on fresh
nodes (timestamp range matching via awk).

### v1.1.8
IPv4 binding now uses `0.0.0.0` per official docs; removes the v1.1.5
NAT-detection logic.

### v1.1.7
Docker service file adds `ExecStartPre=-/usr/bin/docker rm -f` to remove
stale containers before starting (fixes exit 125 after crash).

### v1.1.6
Fixes edit-config.sh `apply_changes` crash; restart failure now shows an
error and returns to the menu instead of exiting.

### v1.1.5
Adds NAT / public-IP awareness to IPv4 binding (binds internal, advertises
public); same fix applied to edit-config.sh.

### v1.1.4
Fixes check-node.sh consensus-peer messaging -- observer consensus peers
no longer assumed to be 0; adds a firewall hint when 0.

### v1.1.3
Multiple small fixes: check-node.sh whitespace strip, remove-node.sh Docker
crash, edit-config.sh crash, `.node-meta` on Docker installs. Adds
install.sh and `SCRIPT_VERSION` tracking.

### v1.1.2
Adds install.sh, remove-node.sh, update-scripts.sh; implements Docker
install option in setup scripts; new edit-config.sh options (P2P ports,
Docker image, chain config refresh, restart).

### v1.1.1
Adds CVE-2026-31431 (Copy Fail) preflight check to setup; new
firewall-setup.sh interactive script with status/SSH/node-port management.

### v1.1.0
Custom service user/group selection in setup scripts; improved peer count
read directly from node log; improved sync messaging cross-references
block number.

### v1.0.9
Splits hardware requirements into separate validator and observer specs;
broadens supported OS list; adds network requirements (1 Gbps validator /
24 Mbps observer).

### v1.0.8
Observer setup: final summary now shows actual P2P listener addresses;
removes inbound port-forwarding from observer next steps.

### v1.0.7
Updates hardware requirements to 16 cores / 128 GB / 4 TB NVMe; fixes
validator onboarding (submit ECDSA to governance, not node-info.yaml);
uses `eth_syncing`.

### v1.0.6
Fixes edit-config.sh RPC editing -- service file no longer mangled when
switching between private/public/disabled RPC modes.

### v1.0.5
Adds edit-config.sh: interactive configuration editor for running nodes
(listener addresses, instance number, metrics, RPC, BLS passphrase).

### v1.0.4
IPv6/IPv4 binding descriptions use neutral wording; coming-soon options
now pause with a clear message so operators know their selection was
received.

### v1.0.3
IPv4 binding auto-detects the server's internal IP (handles cloud/datacentre
environments with split internal/external IPs); removes the unsupported
IPv4+IPv6 combined option.

### v1.0.1
Adds validator on-chain status check via ConsensusRegistry contract; adds
`--address` flag to check-node.sh.

### v1.0.0
Initial release: observer and validator setup scripts, health check,
systemd unit with BLS passphrase, build from source.
