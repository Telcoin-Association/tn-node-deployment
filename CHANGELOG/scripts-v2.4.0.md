# scripts-v2.4.0 (not released yet)

<!-- release: remove this paragraph when the release is cut, and give the title its month -->
`scripts-v2.4.0` will follow `scripts-v2.3.0`. It is not cut yet. This note collects what has
merged into `main` since `scripts-v2.3.0`; `update-scripts.sh` and the installer keep installing
`scripts-v2.3.0` until the release is tagged. Its serial and dates are set then, and its number
may still change.

So far it holds automatic encrypted backups of a node's keys, and the nodes a closed install
trusts by default. A validator, observer or worker gateway encrypts its keys on the host to public
recipients the operator chooses and uploads only the ciphertext to storage the operator chooses,
when the keys change and once a day. Nobody else, the Telcoin Association included, can decrypt
the archives.

A closed install trusts the nodes and bootstrap servers its network publishes, after the
operator's own, and a genesis validator dials the other genesis validators at start. Mainnet
publishes `trusted_nodes.yaml` and `committee_peers.yaml` at `v1.0.0`, so a closed mainnet install
trusts the 17 published nodes there, 7 trusted nodes and 10 bootstrap servers.

It also holds maintainer tooling: a helper that moves the `tn-p2p-allow-sync` pin in
`lib/common.sh` to a release it has verified first. Nothing a host installs changes with it, and
`update-scripts.sh` does not track `tools/`.

## What changed

### setup-backup 1.0.1, lib/backup 1.0.1 and lib/tn-key-backup 1.1.0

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
- The recipients are age public keys, all post-quantum (`age1pq1...`, hybrid ML-KEM-768 +
  X25519, what `age-keygen` makes in age 1.4) or all X25519 (`age1...`): age refuses to mix
  them, and so does the backup. Post-quantum keys are built to resist a future quantum computer
  opening an archive someone kept. Before an upload the run checks one stanza of that kind per
  recipient in the archive's header.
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

### setup-node 2.1.9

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

### edit-config 2.2.5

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

### lib/common 2.2.14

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
- `setup-node.sh --trusted-nodes` takes `default` or `none` beside a file, and `edit-config.sh
  --set trusted_nodes=` and menu 12 take `default` beside a path and `none`.
- `.node-meta` records `TRUSTED_NODES_LOCAL_FILE`: the operator's copy,
  `/etc/telcoin/trusted-nodes.local.yaml`, `none`, or empty. `TRUSTED_NODES_FILE` names the
  merged map, `/etc/telcoin/trusted-nodes.yaml`, or is empty.
- `lib/common.sh`: `TESTNET_TRUSTED_NODES_SHA256`, `MAINNET_TRUSTED_NODES_SHA256`,
  `TESTNET_COMMITTEE_PEERS_SHA256` and `MAINNET_COMMITTEE_PEERS_SHA256`, and
  `TN_PRIVILEGED_PEERS_SIZED` (25) and `TN_PRIVILEGED_PEERS_MAX` (64).
- `tools/pin-p2p-allow.sh` (maintainer tooling): 0 ok, 1 refused, 2 the check could not run.

## Refusals and warnings you may now see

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
- Testnet publishes neither `trusted_nodes.yaml` nor `committee_peers.yaml` at `v0.16.0-adiri`
  and its two pins are empty, so a closed testnet install trusts the operator's map alone. A
  testnet tag that publishes either file is refused until these scripts pin it.
- An account that can write the chain-config directory setup reads (a `--genesis-dir`, say) can
  hold setup: a file it replaces there, between setup's test that it is a regular file and its
  read, with a named pipe makes setup wait on the pipe, and with a link to an endless device such
  as `/dev/zero` makes setup run without end, since the pin and size checks read the whole file
  (CPU only; nothing is written). The older checks of the other chain configs read their files
  the same way.
