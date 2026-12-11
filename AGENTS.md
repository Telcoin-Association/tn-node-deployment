# AGENTS.md

Orientation for AI agents and human maintainers working in this repository. This
file is documentation only. It is not shipped to nodes and is not tracked by the
updater, so it has no `.sha256` sidecar and must not be added to `update-scripts.sh`.

## What this repo is

`tn-node-deployment` is the **public, standalone operator repo**
(`github.com/Telcoin-Association/tn-node-deployment`). Node operators clone it and
run it **alone**. They do not have the maintainer's `devnet-genesis/` checkout or
its `common/` submodule.

That `common/` submodule — `config-caddy.sh`, `dns.sh`, `ops-agent-install.sh`, the
WireGuard hub, the observability backend, the GCP plumbing — is **maintainer-only**
and is **never shipped to operators**. None of it exists on an operator box. Assume
any path under `common/` or `devnet-genesis/` is absent at runtime for a real operator.

`OPERATOR.md` at the repo root is the operator runbook; `README.md` is the reference.
The partner documents are the guide for mobile network operators
(`docs/partner/mno-node-guide/mno-node-guide.md`), the Telcoin Network Technical
Specification (`docs/partner/technical-specification/technical-specification.md`) and the
node requirements one-pagers for the Adiri testnet
(`docs/partner/testnet-node-requirements/testnet-node-requirements.md`) and for mainnet
(`docs/partner/mainnet-node-requirements/mainnet-node-requirements.md`), each the source of
the branded PDF beside it. When a change alters operator-visible behaviour (flags,
prompts, paths, ports), update `OPERATOR.md`, the README and the partner guide together, and
the one-pagers where they repeat it, then rebuild the PDFs (see "Partner documents" below).

## The boundary rule

Operator-facing scripts must **not** depend on any `common/` script at runtime. That
covers:

`setup-node.sh`, `edit-config.sh`, `prepare-stake.sh`, `migrate-node-naming.sh`,
`check-node.sh`, `update-node.sh`, `update-scripts.sh`, `firewall-setup.sh`, `setup-vpn.sh`,
`setup-observability.sh`, `setup-alerts.sh`, `install-caddy.sh`, `remove-node.sh`, `install.sh`,
`open-ui.sh` (it runs on the operator's own computer), the deprecated `setup-observer.sh` and
`setup-validator.sh` shims, and everything under `lib/` and `ui/`.

A comment in one of these may *mention* a `common/` script for provenance, but only
if it is clearly marked maintainer-only. A runtime call, a `source`, or a "now run X"
instruction that points at `common/` is a bug: the operator does not have that file.

**Future agents — do NOT "fix" a `config-caddy.sh` comment by adding an operator
dependency on it.** On an operator box the public RPC proxy is repointed with
`install-caddy.sh` (in this repo). The maintainer fleet path
(`devnet-genesis/tasks/migrate-fleet-staggered.sh` → `common/config-caddy.sh`)
already works and is out of scope for this repo. Leave those as provenance comments.

## Node role

The node binary has no `--observer` flag any more. It was removed upstream in
telcoin-network: v0.15.0-adiri accepts it as a hidden no-op, and v0.16.0-adiri rejects it
when it parses its arguments (`unexpected argument '--observer'`, exit status 2).
Role is derived each epoch from committee membership. Scripts decide the validator view
from the on-chain stake status (`getValidator` status Staked / PendingActivation / Active /
PendingExit) via `node_stake_status` / `node_is_staked_validator` in `lib/common.sh`.
Never add `--observer` / `--validator` behaviour back, and never emit `--observer` to the
binary. `update-node.sh` strips a leftover `--observer` from legacy launch files when
updating to v0.15.0-adiri or later.

The Node Manager UI asks the network first: it reads the node's `getValidator` record from the
network's public RPC (only from an endpoint whose `eth_chainId` matches the node's chain), then
from the node itself once it is synced, then from its last saved answer, and shows a full node
when none of them answers. `.node-meta` no longer carries `NODE_TYPE`: setup-node v1.3.0 and
migrate-node-naming v1.2.1 remove the key (a node migrated by 1.2.0 may keep a stale line), and
nothing reads it to choose a view. Do not write it back. `tn_resolve_node_type` in
`lib/fallback.sh` has no callers and stays one more release only as a deprecated stub; do not
add callers.

## The mainnet switch

`readonly TN_MAINNET_ENABLED` in `lib/common.sh` decides whether mainnet is offered in every
setup path: option 2 of the interactive network menu (`select_network`), `--network mainnet` in a
setup-node `--json` run, and a Node Manager UI setup on mainnet (the helper asks
`tn_mainnet_enabled`, and an older library without that function refuses too). At 0 each refuses
before anything on the host changes. `ui/server.py` `TN_MAINNET_ENABLED` and
`ui/static/index.html` `const SETUP_MAINNET_ENABLED` mirror it, and `ui/test_mainnet_flag.py`
fails unless the three agree. All three are 1 on main, flipped in one change together with
the mainnet chain-config tag and pins (`MAINNET_CHAIN_CONFIGS_TAG`, `tn_chain_config_pin`),
`MAINNET_BOOTSTRAP_SERVERS_SHA256`, `MIN_SOURCE_VERSION_MAINNET` and, in `lib/gateway.sh`,
`GW_MAINNET_IMAGE_PIN` with `GW_MAINNET_PIN_RELEASE`, all from telcoin-network `v1.0.0`, the
first mainnet release; the older `scripts-v2.2.0` still has 0 and no mainnet pins.
`ui/test_mainnet_flag.py` fails when the flag is 1 and any of them is empty (presence only;
`tools/check-gateway-pin.sh` checks the gateway pin against the signed release). The
bootstrap-servers pin is required because
`chain-configs/mainnet/bootstrap_servers.yaml` exists upstream, so the `v1.0.0` tag carries it and
`tn_chain_configs_from_tag` refuses a mainnet install without the pin.
`MAINNET_TRUSTED_NODES_SHA256` and `MAINNET_COMMITTEE_PEERS_SHA256` are required for the same
reason and hold the sha256 of `chain-configs/mainnet/trusted_nodes.yaml` and
`chain-configs/mainnet/committee_peers.yaml` at `v1.0.0`: the tag carries both, a tag that
carries either with no pin is refused, and `ui/test_mainnet_flag.py` checks them with the others.
Before moving these pins
to a later release, run its tarball's binary through `tn_release_version_ok "$(telcoin-network --version)" mainnet <tag>`
and its image through `tn_docker_image_network_ok mainnet <image@sha256:...>`: the node always
prints `Build Features: `, empty on a feature-free build, and `tools/tests/release_fetch_test.sh`
carries that form.

A second switch, `readonly TN_MAINNET_KEYGEN_ENABLED=1` (`tn_mainnet_keygen_enabled`), opens one mainnet path while `TN_MAINNET_ENABLED` is 0: `setup-node.sh --json --phase=keygen --network mainnet`, because validators generate their keys and proofs of possession before the genesis that is built from their `node-info.yaml` files.
It matters only while the first switch is 0 (the older `scripts-v2.2.0` has that switch at 0 and no second switch, so it refuses the mainnet keygen too); with the first switch at 1, as on main, `setup_mainnet_keygen_only` never matches and a mainnet keygen is an ordinary keygen of the full install path, with every install method.
setup-node's `setup_mainnet_keygen_only` names that run (`--json`, keygen, mainnet, the first switch 0, the second 1), and only it passes `json_set_network`.
`json_check_install_flags` then takes `--install-method existing --binary-path` only, because no mainnet release, image or source tag can be verified before genesis; the other methods are refused with a message that names this way.
`check_binary_mainnet` refuses a binary whose `--version` lists any build feature (`tn_release_version_ok ... mainnet`); it runs again in `_preflight_existing` on every mainnet existing install.
It runs the binary only after `_tn_root_binary_ok` passed (setup runs as root), under `timeout -k 5 30` where coreutils `timeout` exists, and `run_json_mode` calls it only once `json_check_keygen_inputs` passed.
`step_create_infrastructure` skips `ensure_chain_configs_available` in that run, and keygen's address, multiaddr, passphrase and existing-keys checks apply unchanged.
Finalize, a full install, the gateway and the UI (its helper asks `tn_mainnet_enabled` and passes no `--binary-path`) stay refused by the first switch with the message of before; with the second switch at 0 the keygen gets that message too.
The run leaves the keys, the stored passphrase and keygen's `.node-meta` record, and no chain configs.
That record includes `NETWORK`, which `step_create_infrastructure` writes on every network before any key exists; it is the network the keys are for.
`tn_keys_network_ok WANTED [META]` in `lib/common.sh` refuses (rc 1) only when it is `mainnet` and WANTED is another network, so mainnet keys never sign on another network; a host keyed by an older release has no `NETWORK` before finalize and passes, as does every testnet or devnet record.
setup-node's `setup_keys_network_check` asks it in `run_json_mode` right after the root check (finalize and keygen, before the lock or any write) and in `step_preflight` once an interactive install has its network.
update-node and edit-config need no call: they stop without an installed unit, which a keygen-only host lacks, and take their network from that same `NETWORK` (`tn_detect_network`).
For new keys `step_generate_keys` stores the passphrase (`setup_store_passphrase`) before the keytool runs and holds HUP, INT and TERM (`setup_hold_signals` to `setup_release_signals`) until the keys are checked; a keytool that fails or writes no `bls.kw` or `node-info.yaml` gets `setup_keygen_undo` (the new `node-keys/` and `node-info.yaml`, the stored passphrase and its `.node-meta` keys).
Over keys that already exist (an interactive overwrite, which the keytool refuses) the passphrase is still stored after the keytool, so the kept keys keep theirs.
`json_phase_keygen` reports success only with the key, `node-info.yaml` and `SETUP_PASS_STORED` all in place, and a keygen re-run over `node-keys/` or a finalize without a stored passphrase says what it found (`setup_keys_found`).
A `--json` keygen over `node-keys/` stops in `run_json_mode` before the lock and before any write (`setup_keygen_keys_refuse`, asked again in `step_generate_keys` under the lock), because `step_create_infrastructure` would otherwise rewrite `NETWORK`, `INSTALL_METHOD` and `DATA_DIR` first.
It compares the keys with the run: a `NETWORK` record for another network, or a `node-info.yaml` whose `execution_address` is not `--address` (case aside), each get their own refusal with the way out (before genesis, a new keygen after removing `node-keys/` and `node-info.yaml`, since `prepare-stake.sh --rotate-address` needs a chain); so does a `node-info.yaml` that is a symbolic link or a file with no `0x`-and-40-hex `execution_address`, on every network, since `--rotate-address` reads that address first; only the same address and network, or keys with no record, get `setup_keys_found`'s "all in place".
`tn_keys_network_ok`'s refusal names the `NETWORK` record, not keys: a failed or stopped mainnet keygen keeps the record (the safe direction) without keys.
So the finalize of such a host, run with the first switch at 1, gets the chain configs itself (`finalize_chain_configs`, below), and it keeps `INSTALL_METHOD=existing`.
`tools/tests/mainnet_keygen_test.sh` covers both switches.

Each network has its own image package, and the channel follows the release tag: mainnet
`ghcr.io/telcoin-association/tn-mainnet` (`TN_MAINNET_IMAGE_REPO`, tags `vX.Y.Z`), testnet
`ghcr.io/telcoin-association/tn-testnet` (`TN_TESTNET_IMAGE_REPO`, tags `vX.Y.Z-adiri`), and
every stage derives the package from the network again (`tn_docker_repo_for`). Testnet also
takes the legacy Artifact Registry repository; devnet pulls by digest from that repository or
from `ghcr.io/telcoin-association/tn-dev` (`TN_DEV_IMAGE_REPO`, the node team's dev images).
The old single package `ghcr.io/telcoin-association/telcoin-network`
(`TN_GHCR_LEGACY_IMAGE_REPO`) never held a release: it stays in the testnet and devnet lists
only so a running container is recognised (remove-node, the status screens), and every new
pull refuses it on every network (`tn_docker_pull_repo_ok`, `tn_docker_pull_repos_for`; the UI
twins are `docker_pull_repo_ok` and `pull_image_allowed`). A signed release's `IMAGE_DIGEST`
must name a repository a new pull for the network takes (on mainnet exactly `tn-mainnet`), or
the release is refused. On mainnet an image is still named by its release tag and the digest
comes from the signed release: `tn_docker_resolve_ref` refuses a bare digest on mainnet unless
`.node-meta` records it as the image of a mainnet release (`DOCKER_IMAGE_DIGEST` with a mainnet
`RELEASE_TAG`), and setup-node's `--docker-image` and image prompt apply the same rule. That
rule is defence in depth: only the signed release says which digest of `tn-mainnet` is a
release image. After the pull and the digest check, and before any container starts or any
launch file or `.node-meta` line names the image, `tn_docker_image_network_ok` runs the image's
`/usr/local/bin/telcoin --version` once (no network, no capabilities, read-only, `--init`; under
`timeout -k 5 60` where coreutils `timeout` exists, else with no limit; on rc 124 or 137 it runs
`docker rm -f` on the named container and refuses) and judges its one `Build Features:` line:
none on mainnet, `adiri` on testnet (`faucet` allowed, nothing else); devnet images are not
checked. setup-node (keygen's preflight, and finalize for the recorded image or the one its
`--release-tag` or `--docker-image` override names), update-node's Docker prepare and
edit-config's image change stop on a refusal, in `--json` mode with an error event and then
`done`. A changed image is recorded in `.node-meta` in one order everywhere (finalize's
override, update-node, edit-config): the old `RELEASE_TAG` removed, `DOCKER_IMAGE` and
`DOCKER_IMAGE_DIGEST` written, the new `RELEASE_TAG` last, so a run stopped half way never
pairs a new digest with the old release. The UI's `DOCKER_REPO` and the library's `tn_docker_repo_for` must agree, and
`ui/test_csrf.py` pins that. The release floor
(`tn_ref_min_check`, `MIN_SOURCE_VERSION_<NETWORK>`) applies to setup-node, to every update-node
prepare path and to edit-config's Docker image change; new code that picks a node release
calls it too.

## Chain configs

Setup and edit-config's menu 13 read `genesis.yaml`, `committee.yaml` and `parameters.yaml` from
the telcoin-network tag the script release pins (`TESTNET_CHAIN_CONFIGS_TAG`,
`MAINNET_CHAIN_CONFIGS_TAG`), never from a
branch: the default branch moves on, and its files stop matching the pins (on 2026-11-14 its
testnet `committee.yaml` did, and fresh testnet installs failed at keygen).
`tn_chain_configs_from_tag` fetches the tag into `refs/tn-remote-tags/<tag>` of the checkout in
`/opt/telcoin-source`, reads the three files there, checks them against the pins and installs them
root-owned in `/etc/telcoin/chain-configs/<network>/` (`tn_chain_configs_dir`); setup's
`step_write_config` and menu 13 copy them from there. It never moves the checkout (no checkout,
pull, reset or submodule command), so a source install's build tree stays where it is. Do not add
a pull to the testnet or mainnet path; devnet, which has no pins, still pulls.

- `TESTNET_CHAIN_CONFIGS_TAG`, the three `TESTNET_*_SHA256` pins and the files in
  `tools/tests/genesis.d/testnet/` move together, in one change.
- `TESTNET_BOOTSTRAP_SERVERS_SHA256` moves with them. It is empty while the tag keeps the bootstrap
  servers in `committee.yaml` (`v0.16.0-adiri` does) and is the sha256 of
  `chain-configs/testnet/bootstrap_servers.yaml` at a tag from telcoin-network #1848 on, which
  keeps them in that file; a tag that carries the file with no pin, or a pin with a tag that does
  not, is refused. With a pin, setup gives the file to a node that has no peers map
  (`setup_default_bootstrap_peers`), because the scripts start the node without `--chain`, the only
  way the node reads it. `MAINNET_BOOTSTRAP_SERVERS_SHA256` is the sha256 of
  `chain-configs/mainnet/bootstrap_servers.yaml` at `v1.0.0`, which carries the file.
- `TESTNET_TRUSTED_NODES_SHA256` and `TESTNET_COMMITTEE_PEERS_SHA256` move with them the same way:
  each is empty while the tag carries no `chain-configs/testnet/trusted_nodes.yaml` or
  `chain-configs/testnet/committee_peers.yaml` (`v0.16.0-adiri` carries neither) and is the
  sha256 of the file at a tag that carries it. With a pin the file is read, checked and installed
  with the others (`TN_CHAIN_CONFIG_EXTRAS`, `tn_chain_config_extra_pin`); a tag that carries it
  with no pin, or a pin with a tag that does not, is refused. One read-only `git ls-tree` per
  fetch lists every one of the three optional files that is not pinned. Their mainnet pins,
  `MAINNET_TRUSTED_NODES_SHA256` and `MAINNET_COMMITTEE_PEERS_SHA256`, are the sha256 of the
  two files at `v1.0.0`, which carries both.
- A pin may list several hashes, space-separated; any of them passes
  (`tn_chain_config_pin_ok`), and the first is the file at the tag. `TESTNET_COMMITTEE_SHA256`
  lists the `committee.yaml` of `v0.16.0-adiri`, which names the five bootstrap servers, and the
  one of `v0.18.0-adiri`, which lists none (they moved into the binary). The tag stays
  `v0.16.0-adiri`: a node these scripts start has no `--chain` and dials only the bootstrap
  servers its data dir's `committee.yaml` names. Compare a hash with a pin through
  `tn_chain_config_pin_ok`, never with `==`.
- `MAINNET_CHAIN_CONFIGS_TAG` is `v1.0.0`, the first mainnet release, and the three
  `MAINNET_*_SHA256` pins hold one hash each, of the files at that tag; there is no mainnet fixture
  directory in `tools/tests/genesis.d/`. In `scripts-v2.2.0` mainnet has neither a tag nor pins,
  so a mainnet install there stops at the chain-config check and menu 13 refuses mainnet before
  any prompt.
- Menu 13 asks the library's own checks and clone (`_tn_chain_configs_dest_ok`,
  `_tn_chain_configs_clone_target`, `_tn_chain_configs_clone`) in the order
  `ensure_chain_configs_available` runs them, so setup and the menu refuse the same cases.
- setup-node and edit-config list the chain-config helpers they call in their `tn_require_fns`
  checks.

A `--json` finalize checks what keygen left before it writes the configuration.
`finalize_network_check`, right after `setup_keys_network_check` and before the lock, refuses a
`--network` other than the `NETWORK` in `.node-meta`. On mainnet, `finalize_install_inputs` runs
`check_binary_mainnet` on an existing binary and refuses a recorded `PASSPHRASE_METHOD=stdin`, and
`json_check_keygen_inputs` refuses `--passphrase-method stdin` in both phases.
`finalize_keys_ready` requires `node-keys/bls.kw` and `node-info.yaml` as regular files, reads the
stored passphrase into the unexported `TN_KEYTOOL_PASS` (unset on every path, never on argv or in a
message) and runs `keytool verify` with it; a release without `verify` is logged and passed, as in
`edit_keytool_verify`. `finalize_chain_configs` then calls `ensure_chain_configs_available` under
the lock when the network has pins and no `--genesis-dir` is given; the UI's `genesis_dir` reaches
finalize as `TN_SETUP_GENESIS_DIR`, which the helper turns into `--genesis-dir`. After the start,
`setup_confirm_started` polls every 3 s, up to `TN_CRED_HEALTH_SECS` (default 300), until the unit
is active and `eth_chainId` answers on `127.0.0.1:${RPC_PORT}`; a stopped unit or no answer fails
the run, so finalize's `done` with `"ok":true` means the node read its key. It does not call
`_tn_cred_confirm`, which takes its URL from `tn_local_rpc_url`. Interactive setup keeps its
3-second check. `tools/tests/finalize_inputs_test.sh` and `tools/tests/finalize_keys_test.sh` cover
these.

## Ownership: root owns the install

On a node host the service account (`telcoin` by default) owns one tree: the data dir
(`/var/lib/telcoin`, 0700). Everything else the scripts install belongs to root: the install
and config dirs (`/opt/telcoin`, `/etc/telcoin`, root 0755), `.node-meta` (root 0600),
`node.env` (0644), `bootstrap-peers.yaml` and `trusted-nodes.yaml` (0644), the passphrase files, the start scripts under `/usr/local/libexec/telcoin`,
the node binary and every directory above it, the log dir (`/var/log/telcoin`,
root:telcoin-log 0750), `/var/backups/telcoin`, `/var/lib/telcoin-staging`, the P2P committee allowlist's tool `/usr/local/libexec/telcoin/tn-p2p-allow-sync`, state dir `/var/lib/telcoin-p2p-allow` (0700) and units, and the update lock
under `/run/telcoin`. One more tree is not root's: the state dir of the private alerts runner
(`/var/lib/private/telcoin-heartbeat`, 0700), which systemd creates for the heartbeat service's
dynamic user (`DynamicUser=yes`, `StateDirectory=telcoin-heartbeat`). With systemd 257 or later
(Ubuntu 26.04) and ID-mapped mounts, systemd leaves its files owned by `nobody` (65534) on disk and
maps them to the dynamic user while the service runs; `/var/lib/private` (root 0700) keeps every
other account out either way, so do not "fix" that owner. Only the runner writes in
it; the teardown removes it with `systemctl clean --what=state` (see "Private alerts").
`.node-meta` records the layout as `OWNERSHIP_LAYOUT=2`, `check-node.sh`
checks the owners and modes (`check_ownership_layout`), and the README has the full table.
Code that runs as root keeps it that way:

- Write a root-owned file only through the primitives in `lib/common.sh`, or the writers built
  on them (`meta_set`, `tn_write_node_env`, `tn_write_start_script`, `tn_write_node_unit`,
  `tn_store_credential`): `tn_write_root_file` (a temp file in the destination's directory,
  owner and mode set, then one rename), `tn_install_root_binary`, `tn_backup_file` and
  `tn_restore_backup` (copies under `/var/backups/telcoin`, restored only while the hash still
  matches), and `create_directories` for the layout itself. They refuse a destination whose
  directory fails `tn_root_dir_ok` (every directory up to `/` real, root-owned and not writable
  by other accounts). Do not write a root file with your own `>`, `cp`, `sed -i` or `mv`.
- Write inside the data dir as the service user, through `tn_as_service_user` (setpriv or
  runuser, no supplementary groups), never as root.
- The data dir's `network-config` is the service user's, and the node writes it too.
  The scripts change it only through `write_advertised_name` (the `hostname` line) and `tn_network_config_render` (the admission entries), both run as the service user, the second through `network-config.tn-new` and one rename.
  edit-config backs it up and puts it back as that user (`edit_backup_copy`, `edit_restore_one`), so root never opens a path the service user controls.
- The trusted nodes map is installed with `tn_write_root_file` as `/etc/telcoin/trusted-nodes.yaml` (root 0644): from the operator's file in setup-node (`install_trusted_nodes`), once it passed the shape check, and from a root-only copy that passed the same check in edit-config (`edit_trusted_install`).
- The P2P committee allowlist (`firewall-setup.sh --p2p-committee`) keeps the same rules.
  `tn_p2p_allow_install` installs the tool with `tn_install_root_binary` as `/usr/local/libexec/telcoin/tn-p2p-allow-sync` (root 0755), `_tn_root_layout_dir` makes the state dir `/var/lib/telcoin-p2p-allow` root 0700 (it is on `tn_root_dir_ok`'s strict list; a numeric mode is padded to five digits, `00700`, so GNU `install` and `chmod` clear an inherited setgid bit the tool would refuse), `fw_allow_write_config` writes its `config` 0600 with `tn_write_root_file` from a here-string, and `fw_allow_unit_put` writes `telcoin-p2p-allow.service`, `telcoin-p2p-allow-sync.service` and `telcoin-p2p-allow-sync.timer` root 0644 the same way.
  The tool writes every other file in the state dir itself; the scripts never write there except `config`, and `off` (`fw_allow_uninstall`) removes the dir only after a `-L` and `-d` check, under the tool's lock; `remove-node.sh` (`_rm_p2p_allow`) removes it with the last node under the same lock.
  The state dir sits outside `/etc/telcoin` on purpose: a sync every five minutes must not raise an auditd event or need an AIDE refresh.
  In the fixtures, `tools/tests/fwstub.sh` provides the `tn-p2p-allow-sync` stand-in (a `#!/bin/sh` script driven by `TN_P2P_STUB_*` knobs that records each call) and an nft stub that models `table inet tn_p2p_allow`.
- Never `chown -R`. `create_directories` sets the owner and mode of each directory it makes
  with `install -d`, and `tn_migrate_ownership` re-owns an older install one entry at a time
  (`chown -h`, parents first). The one recursive chown, in `ui/install-ui.sh`, runs on the temp
  tree that script has just built, before it renames the tree into place.
- Every script that writes `.node-meta` on an existing install takes the update lock and runs
  `tn_migrate_ownership` before its first write, because `meta_set` and `meta_unset` refuse on
  a host still laid out by an older release. setup-node (on a re-run), update-node, edit-config
  and prepare-stake call it right after they take the lock; install-caddy, firewall-setup,
  setup-vpn, setup-observability and setup-alerts go through `addon_meta_write_begin`. A
  teardown or a read that must also work on the old layout takes the lock alone
  (`addon_meta_lock`). On mainnet the migration refuses with rc 3: a mainnet host on the old
  layout is installed fresh.
- Feed a root writer (`tn_write_root_file`, `write_pending_state`, `_tn_meta_write`) from a
  here-string, a here-document or a file, never from a pipe. The right-hand side of a pipe runs
  in a forked subshell that can outlive the script and finish its write after the update lock
  is released. `tools/tests/root_write_pipe_test.sh` fails on a pipe into any of the three.
  The writers of the passphrase file and the credential are the exception to the here-string
  rule: they read from a process substitution run in the main shell
  (`< <(trap - ERR; printf '%s\n' "$TN_CRED_PASS")`), because bash before 5.1 keeps the text of
  a here-string in a temporary file, which would put the passphrase on disk.
- A script that owns its EXIT trap calls `tn_remove_inflight_tmp` from it, so an interrupted
  write leaves no temp file behind (`TN_INFLIGHT_TMP` names it until the rename).
  A temp file of a script's own that outlives a call to `tn_write_root_file` has a variable of
  its own that the EXIT trap removes (setup-node's `SETUP_MERGE_TMP`, edit-config's `EDIT_TMP`),
  since the primitive takes `TN_INFLIGHT_TMP` for its own temp file.
- On a host with `HOST_BASELINE=true` in `.node-meta` (`setup-node.sh --host-baseline`), the
  AIDE database `/var/lib/aide/telcoin-node.db` (config `/etc/aide/telcoin-node.conf`) hashes
  `/opt/telcoin`, `/usr/local/libexec/telcoin`, `/etc/telcoin` and the node unit. A script that
  changes one of them calls `tn_host_baseline_refresh <say-fn>` once its change went through,
  before it releases the update lock, as update-node, edit-config and the five add-ons do
  (guarded with `declare -F` in the add-ons, which run against older libraries). It is a no-op
  without the marker and only ever warns. Files that change on their own schedule stay out of
  the AIDE config: `bls-passphrase`, `bls-passphrase.cred`, `alloy/ingest-token` and the
  writers' `.tn.*` temp files. The Alloy ingest token is root:telcoin-alloy 0640 in
  `/etc/telcoin/alloy/ingest-token`, written with `tn_write_root_file`, and never goes into an
  environment file, a unit or argv.

## The BLS key passphrase

The node reads its BLS key passphrase on standard input (`--bls-passphrase-source stdin`). The
start script feeds it from `$CREDENTIALS_DIRECTORY/bls-passphrase`, which systemd fills from the
encrypted credential `/etc/telcoin/bls-passphrase.cred` (`PASSPHRASE_METHOD=credential`,
`LoadCredentialEncrypted=`) or, in the interim form, from the root 0600 file
`/etc/telcoin/bls-passphrase` (`PASSPHRASE_METHOD=stdin`, `LoadCredential=`). setup-node takes
the passphrase on standard input with `--passphrase-stdin`, or from `TN_BLS_PASSPHRASE`, which
it copies and unsets before anything else runs. On mainnet the credential is sealed with the
TPM (`host+tpm2`) unless the operator passes `--allow-no-tpm`, and the host needs systemd 255
(`TN_MAINNET_MIN_SYSTEMD`). The old TPM-unseal method is gone: `PASSPHRASE_METHOD=tpm` is
refused with a pointer to `edit-config.sh --migrate-credential`. Do not bring it back.

Rules for code that handles the passphrase:

- It never goes on a command line, never into a unit `Environment=` line, and is never
  exported. The units carry `UnsetEnvironment=TN_BLS_PASSPHRASE`, and `tn_as_service_user`
  removes that variable from what it runs.
- The scripts hold it in plain shell variables: `TN_SETUP_PASS` (setup-node),
  `TN_KEYTOOL_PASS` (the input of `tn_keytool`) and `TN_CRED_PASS` (the credential writers).
  Set `TN_KEYTOOL_PASS` with a plain assignment, not as a prefix of the call
  (`TN_KEYTOOL_PASS=x tn_keytool ...` exports it to that call); `tn_keytool` returns 4 when it
  is exported. The value reaches another process only on that process's standard input,
  written by the `printf` builtin: keytool (`--bls-passphrase-source stdin`),
  `systemd-creds encrypt`, or `tn_write_root_file` for the root 0600 file.
- No script prints it. The passphrase-print lint enforces that (see "Lints").

## Restarts and the epoch boundary

A committee node restarted just before an epoch boundary can miss the epoch transition.
`tn_wait_restart_window` in `lib/common.sh` holds the restart of a node that votes in the
current committee (`tn_nodeMode` `CvvActive`): when the boundary is within `TN_EPOCH_MARGIN`
seconds, it waits for the epoch to close and then `TN_EPOCH_SETTLE` seconds, never longer than
`TN_EPOCH_WAIT_MAX` (1800; 0 turns the wait off). `TN_SKIP_EPOCH_WAIT=1`, and
`--no-epoch-wait` where a script offers it, skip the wait.

Margin and settle follow the epoch length (`epochDuration` of `tn_getCurrentEpochInfo`, read with
the boundary): margin is epochDuration / 72 held to 300-900 s plus the stop-and-start allowance,
settle epochDuration / 240 held to 90-300 s (`_tn_epoch_timing`, integer division). The allowance
(`_tn_epoch_stop_allowance`: `TN_EPOCH_STOP_ALLOWANCE` when it is 1-9 digits, else 180) covers the
stop itself (`TimeoutStopSec` up to 120 s), the post-stop backup and re-render, and the data dir
open; it is added only to a derived or default margin, never to a `TN_EPOCH_MARGIN` from the
environment. The 6 h epoch of mainnet and testnet gives 480 and 90, a 12 h epoch 780 and 180, a
7-day epoch 1080 and 300, an unknown length 480 and 90. A whole number of seconds in
`TN_EPOCH_MARGIN` or `TN_EPOCH_SETTLE` is used as given and never clamped. The messages end with one
sentence naming the values and where they came from ("Margin 480s and settle 90s, derived from a
21600 s epoch."), then the allowance sentence of `_tn_epoch_allowance_text` ("The margin includes
the 180s stop-and-start allowance (TN_EPOCH_STOP_ALLOWANCE).") unless the margin came from the
environment or the allowance is 0. A `TN_EPOCH_WAIT_MAX` set in the environment is kept as set,
never raised: when it is shorter than margin + settle + two polls (`TN_EPOCH_POLL`, 15, held to
5-20), the script warns that the restart may land before the epoch has settled and suggests a
larger cap or `TN_SKIP_EPOCH_WAIT=1`. The default 1800 covers the largest derived sum, 1420.
Mainnet's epoch is 6 h, equal to telcoin-network's `MAINNET_EPOCH_DURATION_SECS` (#49), so the
shares and clamps stand. Each network's epoch length is a constant at the top of `lib/common.sh`
(`MAINNET_EPOCH_DURATION` and `TESTNET_EPOCH_DURATION`, 21600; `DEVNET_EPOCH_DURATION` empty,
since no devnet genesis is kept here), read through `tn_network_epoch_duration`.

A node whose mode cannot be read still waits when it is staked (or, on mainnet or an unknown
network, when its stake cannot be read either). When the boundary cannot be read from the node
or from the network's public RPC, it waits `TN_EPOCH_MARGIN` + `TN_EPOCH_SETTLE` seconds, capped
by `TN_EPOCH_WAIT_MAX`. Unless set, both derive the same way from the epoch constant of the
network `tn_detect_network` reports (300 + 90 on mainnet and testnet), and are the fixed 300 +
90 when there is none (devnet, or a network that cannot be told), so changing a constant moves
the blind wait with it. Its warning ends with the source of each value ("Margin 300s and settle
90s (network default: epoch 21600 s)."). A `CvvActive` node whose epoch answer cannot be read
continues without a wait.

Stopping a committee member can also cost the committee its quorum. `tn_committee_down_guard`
counts the members that authored no header in the latest consensus commit (a slow member
counts as down) and refuses (rc 1) when stopping this node would leave f + 1 of the n members
down, with f = floor((n - 1) / 3). When it cannot make the count, it refuses (rc 2) on a
mainnet node that is not known to be unstaked and on an unknown network; testnet, devnet and
an unstaked mainnet node only get a warning. `--allow-quorum-risk` (`TN_ALLOW_QUORUM_RISK=1`)
turns both refusals into a warning, for a restart the fleet coordinator has checked.

update-node, edit-config (the credential switch included), setup-node on a re-run over a
running node, migrate-node-naming, install-caddy and the observability add-on run the guard
and then the wait, once they hold the update lock; `prepare-stake.sh --rotate-address` runs
the wait. setup-alerts runs neither, because it never stops or restarts the node. update-node
runs both just before it stops the node. edit-config, install-caddy and the observability
add-on write their files first and run both right before the restart. When the guard refuses,
nothing restarts: update-node leaves the running node as it was, and edit-config and
install-caddy put back what they wrote. `--no-epoch-wait` and
`TN_SKIP_EPOCH_WAIT=1` skip the wait, never the guard. Rollback restarts run neither. Any new
code that stops or restarts the node runs the guard, then the wait, right before the stop:
"wait first, then stop" is about the stop, not about every file edit. A script that owns its
EXIT trap sets `TN_EXIT_TRAP_OWNED=1` before `tn_acquire_update_lock` and calls
`tn_release_update_lock` from that trap.

update-node.sh ignores HUP (`trap '' HUP`) only between the stop of the node unit and its start:
`wait_for_service_stopped` sets it, with `UPDATE_STOPPED_NODE`, before the stop, and `start_service`
clears both. Its EXIT trap (`update_on_exit`) owns the restart in that window: when the run ends
between the two, it puts the previous binary and launch files back (nothing after a one-way update's
first start), reloads systemd and starts the unit before it writes any output, keeps the pending
state and leaves the exit code as it was. Both node unit forms of `_tn_node_unit_text` keep
`OnFailure=telcoin-heartbeat.service` directly after `StartLimitBurst=5`; on a host without the
alerts add-on systemd logs one "Failed to enqueue OnFailure= job" line per failure, which is
expected.

## Node admission settings

The node reads its connection admission settings from three top-level entries of `<data dir>/network-config`: `admission` (mode `Open`, `Grace` or `Closed`), `trusted_nodes` and `committee_peers`.
setup-node (`--admission`, `--trusted-nodes`: `admission_read_back`, `require_admission_release`, `install_trusted_nodes`, `setup_trusted_nodes_merge`, `setup_admission_config`) and edit-config (`--set admission=`, `--set trusted_nodes=`, `--set bootstrap_peers=` with a mode, menu items 11, 12 and 13: `set_admission`, `set_trusted_nodes`, `edit_admission_follow_peers`, `refresh_chain_configs`, through `edit_trusted_merge`, `edit_admission_write`, `edit_admission_render` and `edit_admission_record`) write them through `tn_network_config_render` in `lib/common.sh`.
Rules for any code that touches them:

- Replace, never append.
  The node writes a full default `network-config` on its first start, which already holds all three entries, and a key that appears twice stops the node.
  Go through `tn_network_config_render`, which rewrites the three entries where they stand and keeps everything else line for line; never add them with `>>`, `sed` or a second writer.
  It always writes the three together, so every edit renders the whole set again from what `.node-meta` records.
- The service user writes `network-config` (`tn_as_service_user`), never root; see "Ownership: root owns the install".
- The floor gate comes first.
  Code that writes the settings asks `tn_node_supports_admission` about the release that will read them: rc 1 (below `MIN_ADMISSION_VERSION`) refuses before anything is written, rc 2 (the release cannot be told) warns and writes.
  `MIN_ADMISSION_VERSION` (0.17.0, marked `TODO(node team): confirm`) changes together with the floor in the `--help` text of setup-node and edit-config and in README, OPERATOR.md and the changelog.
- The shape check is advisory; the restart-and-verify is the net.
  The node has no check flag for the trusted nodes map, so `tn_trusted_nodes_shape_ok` in `lib/common.sh` (awk, block YAML) refuses the common mistakes before anything is written, with the worker ids held to those of the workers the data dir's `node-info.yaml` lists (`tn_local_worker_count`, one before keys exist).
  `tn_trusted_nodes_node_check` then has the installed release parse the map as a `--bootstrap-peers` value, line for line with each worker id turned into a list item, because both maps hold one entry type: the node's own parser judges every BLS key, `network_key`, IP literal, peer id and YAML line, before anything is rendered or restarted (setup-node in `install_trusted_nodes`, the first point of a run with a binary; edit-config on its root-only copy).
  What only the node's start checks, a `/p2p` peer id that is not the one of its `network_key`, edit-config catches after the restart and rolls back; a setup-node re-run over a running node restarts it with no rollback, so that node stays down until the map is fixed.
  A network key that this node or another entry holds is refused before that, by the merge (below).
  It is the one check of both scripts: setup-node runs it in `trusted_nodes_file_ok` (the preflight `init_node_extra_flags`, the read-back of a recorded map and `install_trusted_nodes`), edit-config on its root-only copy; a second shape check is a bug.
  Its address rule, `tn_map_addr_check`, holds every `network_address` to `/ip4` or `/ip6`, `/udp/<port>/quic-v1`, then an optional `/p2p/<peer id>`, because the node's P2P transport is QUIC over IP alone: it starts with a `/dns*` or `/tcp` address, keeps it and never dials it (logged at debug level only), and the allowlist takes no address from a name.
  The bootstrap peers map gets the same rule (setup-node's `peers_file_ok`, edit-config's `set_bootstrap_peers` on its staged copy, before the node's parse check, which accepts such an address).
  Both scripts list the two functions in their `tn_require_fns` checks; `tools/tests/trusted_shapes.sh` is the shapes table both admission tests run, so a shape added there is held to both scripts.
  An edit that writes `network-config` records it with `edit_backup`, which is what makes `edit_watch_secs` give `edit_verify_up` its `TN_EDIT_VERIFY_TIMEOUT` window (default 60 s, polls of `is-active` and `NRestarts` every 5 s); a failure goes through `edit_rollback_restart`, in `--set` and in the menu.
  Do not drop the backup or bypass the verify for an admission edit.
- `.node-meta` keys: `ADMISSION_MODE` (lower case, empty for none), `TRUSTED_NODES_LOCAL_FILE` (the operator's copy, `none`, or empty) and `TRUSTED_NODES_FILE` (the merged map, or empty); every edit that merges records all three (`edit_admission_record`; a value already in place is left alone), setup records `TRUSTED_NODES_FILE` only where it merges (never at a `--json` keygen), and setup reads the first two back on a finalize and on an interactive re-run.
  An edit that changes only `.node-meta`, the operator's copy `trusted-nodes.local.yaml` or both keeps them without a restart (`edit_only_meta_changed`): the node reads neither, and the first edit on an older host's record writes both and, when its value is in place, nothing else.
- `committee_peers` is the installed bootstrap peers map, when the node command loads one and the map names every validator of the data dir's genesis `committee.yaml` (its `authorities` keys), the node's own included.
  A node whose nonempty `committee_peers` misses one exits at start while its chain is at epoch 0, in every admission mode, and a new data dir is always at epoch 0, so the two render points, `setup_admission_config` and `edit_admission_render`, ask `tn_committee_peers_check` first and pass `none` with a warning when it fails; a new render point does the same.
  In `edit_admission_render` a map that is the network's pinned `bootstrap_servers.yaml` (`edit_peers_servers`, by sha256) is left out with one ordinary line instead of the warning: every node outside the genesis committee runs with it.
  A map left out stays installed, on the launch line and in the allowlist floor (`fw_allow_capture_floor` reads the file, never `network-config`), and the run does not fail.
  Extra keys (hubs) are fine, as the node accepts them; the check compares keys, not worker counts.
  A key counts only at the map's first level, as the node reads it: the check reads the map as YAML, block or flow style (JSON included), so a validator's block indented under another entry, or a key inside a flow value or a quoted value, is no key, and YAML the reader does not take (anchors, tags, block scalars, explicit keys, a value over several lines) fails the check, naming the line.
  A key listed twice at the first level makes the check fail too (the reader's `top()` keeps the first such key, exit 9, naming it): the node's `--bootstrap-peers` parse takes such a map (the last entry wins), but a `committee_peers` that holds it is YAML the node cannot read, and it exits at every start (`bad yaml data`).
  The node also stops at every epoch when its own entry names another primary `network_key`, or another `network_key` for a worker it runs, than its `node-info.yaml` (`validate_local_committee_peer`), so the check compares that entry with the data dir's `node-info.yaml` too; a data dir without one has no entry to compare.
  It reads the files as the service user, because they are in the data dir; setup copies the committee file in `step_write_config`, which runs before `step_create_service` on every path.
  Anything that changes that map on a node with a recorded mode renders `network-config` again, as `set_bootstrap_peers` does through `edit_admission_follow_peers`.
- The trusted nodes map is merged, never copied, at every point that writes the settings: setup's `setup_trusted_nodes_merge` (from `setup_admission_config`: an install, a re-run, a `--json` finalize, never keygen) and edit-config's `edit_trusted_merge` (`set_admission`, `set_trusted_nodes`, `edit_admission_follow_peers`, and `refresh_chain_configs` before it copies anything); a new write point merges too.
  Both call `tn_trusted_nodes_merge` in `lib/common.sh`, with the sources in this order: the operator's copy, then, in mode closed only, the network's pinned `trusted_nodes.yaml` and `bootstrap_servers.yaml`, each checked against its pin first (`tn_chain_config_extra_check`), and a missing or changed one refuses.
  setup-node reads the published files from the run's chain-config directory, edit-config from `tn_chain_configs_dir NETWORK` (the refresh from the directory it copies from).
  The bootstrap peers map is compared, never merged, and only when it is the pinned `committee_peers.yaml` (edit-config's `edit_peers_committee` tells by its sha256).
  The merge refuses what the node refuses at start (one key with two network keys, one network key under two keys, another key with one of this node's network keys), leaves out this node's own key, and is a byte copy of the operator's file when it adds and leaves out nothing; it reads `node-info.yaml`, so every merge point needs it.
  The merged map is checked as the operator's file is (`trusted_nodes_file_ok`, `tn_trusted_nodes_shape_ok`, `tn_trusted_nodes_node_check`), written root 0644 through `tn_write_root_file` only when its bytes change, and removed when empty; edit-config records each write and removal with `edit_backup`, so a refusal or a failed restart puts both maps back.
- The operator's map is kept apart, byte for byte, as `/etc/telcoin/trusted-nodes.local.yaml`, and every merge starts from it.
  `TRUSTED_NODES_LOCAL_FILE` names it, or is `none` (no trusted node at all: nothing is merged and both maps go) or empty (no entries of the operator's: `default`).
  A `.node-meta` without the key, from an older release, has the map `TRUSTED_NODES_FILE` names taken as the operator's copy and merged, in both scripts.
  edit-config keeps it with `edit_trusted_keep <map> installed`: a node check of that map that cannot run (rc 4) is a warning, as for the merged map, since the node already runs with it; a map of the operator's given with `trusted_nodes=` is still refused then.
  edit-config records `TRUSTED_NODES_LOCAL_FILE` as soon as it has kept the copy, while the edit is still pending (menu 13 is not, once the chain configs are copied), and refuses, naming both files, when a `trusted-nodes.local.yaml` with other bytes is already there.
- After a merge in mode closed, `tn_privileged_peers_check` counts the privileged peers: rc 1 is an ordinary progress line, rc 2 a warning, rc 4 (the count could not be made) a warning with the reason, and nothing is dropped or refused for the count.
  On mainnet a closed node whose merged map is empty warns (`edit_admission_closed_warn`, and setup after its merge); it does not refuse.
- edit-config never changes the bootstrap peers map on an admission or trusted nodes edit; `edit_admission_genesis_hint` tells a genesis validator whose node does not load the pinned `committee_peers.yaml` which `--set bootstrap_peers=` gives it one.
  A chain-config refresh sets `EDIT_CC_REFRESHED` and clears `EDIT_PENDING` once the chain configs are copied, so `apply_changes` never puts its restart back, a run stopped after the copy puts nothing back (`edit_backup` leaves `EDIT_PENDING` false while `EDIT_CC_REFRESHED` is true), and `edit_committee_resync` syncs the allowlist after it (with `P2P_COMMITTEE` on), whatever its merge recorded.
  The refresh merges, and reads the admission records, the launch file and `node-info.yaml` for it, only when the network pins `trusted_nodes.yaml` or `bootstrap_servers.yaml` (`tn_chain_config_extra_pin`) and a mode is recorded; otherwise it is the plain copy and restart.
- setup-node and edit-config list `tn_network_config_render`, `tn_node_supports_admission`, `tn_committee_peers_check`, `tn_trusted_nodes_merge`, `tn_genesis_authority`, `tn_privileged_peers_check` and the extra pins' functions in their `tn_require_fns` checks.
- Not wired yet: the UI helper's and `ui/server.py`'s `--set` allowlists, check-node, remove-node's listing and update-node's floor check do not know the settings.

## P2P committee allowlist

`firewall-setup.sh --p2p-committee on|off|auto|tick|sync|status` puts the nftables table `inet tn_p2p_allow` in front of `ufw` on a validator: listed sources go on to `ufw`'s P2P rules, every other source to the P2P ports is dropped.
The list comes from the node's `tn_admissionSnapshot`, the bootstrap floor and `P2P_ALLOW_FROM`, and the Rust tool `tn-p2p-allow-sync` (its own repository, a signed release pinned in `lib/common.sh`) builds and loads it.
The tool's `docs/contract.md` is the cross-repository contract: every input, output, exit code and reason token the two sides exchange.
Rules for any code that touches it:

- Bash orchestrates, the binary syncs.
  The tool owns the fetch, the validation, the per-key memory, the floor, the static list, the render, the apply, `state.json`, `status` and `check`.
  The scripts own the verbs, the units, the `ufw` and new-flow-limit interplay, `P2P_COMMITTEE` in `.node-meta`, the kill switch and the download, verify and install of the binary.
  Bash reads the tool only through its exit codes, its one stdout result line (`fw_allow_word`), the `status` file and `status` output key by key (`fw_allow_kv`, `_cn_allow_kv`, value grammar `[A-Za-z0-9._:-]*`) and the one line of `status --json`, spliced whole after a shape check (`json_fw_committee`), and, after a capture, whether `floor` holds a line after its header (`fw_allow_floor_warn`), and before a resync's capture the address lines of the saved `floor` and of a scratch capture, compared as whole strings (`fw_allow_floor_lost`; the floor file's lines are canonical addresses); it never parses the snapshot, never sources a tool file and never needs python3.
  The one log-line exception is `check`: check-node reads the `reason=` word of the tool's `error` and `stale` lines, which the contract names as part of it.
- Never hold the tool's lock (`/var/lib/telcoin-p2p-allow/lock`) while the binary runs: a second open file description conflicts with the tool's own `flock`, and the tool skips its run as busy (exit 4).
  The timer never takes the update lock either; the verbs take the update lock (`fw_meta_lock`) and pass `--wait 30` to the tool.
- `off` never runs the binary, so it works with the binary missing or broken and with an older library; it holds `flock -w 30` on the tool's lock itself around the table delete and the removal of the state dir.
  When that lock stays busy for 30 seconds or cannot be opened, `fw_allow_uninstall` deletes the table without it (the units are stopped by then) and keeps the state dir for a rerun of `off`, so a held lock does not keep the allowlist loaded.
  It opens the P2P ports to every source behind the new-flow limit (`fw_p2p_open`: the open rule of every port first, then the per-source rules of `P2P_ALLOW_FROM` on each port whose open rule went in, carrying on past a failed `ufw` call; then `fw_p2p_limit_sync`) before it removes anything, whatever the static list holds and whether or not the ports took only that list before `on`, so a committee peer the allowlist admitted keeps its path.
  A `P2P_ALLOW_FROM` it cannot use (an invalid entry, the key set twice) does not stop it, since it applies no list; it stays as it is, with a warning.
  The allowlist goes even when a `ufw` call failed, because the table can only take sources away (its accept does not end a packet's way through `ufw`'s chains): without it every port takes at least what it took with it.
  A port whose open rule `ufw` refused then takes only what `ufw` admits, and `off` exits 3 naming the port and `--enable`; a per-source rule it could not delete is named with its `ufw delete` command (`FW_P2P_OPEN_FAILED`, `FW_P2P_OPEN_LEFT`).
  `off` refuses, changing nothing, only when `systemctl` or `flock` is missing, `TN_P2P_NEW_FLOW_RATE` or `TN_P2P_NEW_FLOW_BURST` is invalid, the update lock is held elsewhere or `P2P_COMMITTEE` is set twice.
  `P2P_ALLOW_FROM` stays in `.node-meta` for committee mode; `fw_p2p_set_aside` records `P2P_PER_SOURCE=off` before the rules change, which makes `fw_sources p2p` give no list, so `--enable`, `--reset`, "Manage node ports" and the status keep P2P open until `--enable --p2p-from` (or `--p2p-anywhere`) removes the key in `fw_persist_sources`.
  The allowlist config reads `P2P_ALLOW_FROM` itself and is not affected.
  The undo of an unfinished `on` is not the kill switch: `fw_allow_undo_on` takes `fw_committee_teardown back`, the rules from before the run (`fw_p2p_allow`).
  `off` writes `P2P_COMMITTEE=off` last, only after the allowlist is gone and `P2P_PER_SOURCE=off` is recorded, so a partial `off` (killed, `.node-meta` not writable, the tool's lock held) still reads as on, and only a rerun of `off` finishes it; a TERM, INT or HUP is finished in the same run by `fw_allow_on_exit`.
  Nothing else may finish or undo it: `P2P_COMMITTEE=on` without the timer unit, which `on` writes before it records the mode and `off` removes first, is an unfinished `off` (`fw_allow_off_unfinished`).
  In that state `fw_committee_sync`, quiet or not, installs and loads nothing, names the rerun of `off` and returns 5 (`on` turns it into its refusal, 1), so `--enable`, `--reset`, the menu, the edit-config, setup-node and migrate-node-naming hooks and `on` cannot bring the allowlist back, and `fw_committee_report` names the rerun of `off`, never `sync`.
  `fw_allow_off_unfinished_text` says whether the table is still loaded, gone, or could not be checked (no `nft`, or `nft list tables` failed); it never calls a table it could not list gone.
  check-node's `check_p2p_committee` reads the same state from the timer unit file and reports it as one failure naming `off`, before its other committee checks, whose fixes name `sync`.
  `remove-node.sh` (`_rm_p2p_allow`) holds it the same way on fd 8; on a busy lock, one it cannot open, or no `flock`, it leaves the table and the state dir for a later run and warns.
  Both open the lock only when it is missing or a regular file, never through a symlink: a FIFO there would block the open, and a failed `exec 8>>` prints a raw shell error and ends a POSIX-mode shell.
- `auto` (`fw_committee_auto`) and `tick` (`fw_committee_tick`) share `fw_auto_reconcile`, which decides from `node_stake_status` on `VALIDATOR_ADDRESS` alone (2, 3, 4 on; every other status and `none` off; unreadable changes nothing, exit 1), never from `tn_nodeMode`, and runs the real `fw_committee_on` or `fw_committee_off` with `FW_AUTO_INFLIGHT=true`, which is what keeps `fw_committee_off` from removing the auto timer and the engine copy; an operator's `off` removes them (`fw_auto_units_remove`), so keep that order. Only `auto` installs: the engine copy `/usr/local/libexec/telcoin/tn-p2p-committee-engine` (`fw_auto_engine_install`: `install -o root` of `fw_auto_engine_files`, this script, `lib/*.sh`, `lib/*.env` and `lib/release-keys/*.asc`, regular files only, built in a temp tree beside the copy and moved over it; byte-identical means unchanged; a new file sourced by `firewall-setup.sh` must match that glob), the runner `/usr/local/libexec/telcoin/tn-p2p-committee-auto` (`fw_auto_runner_text`, which knows no checkout and checks one rule over the copy: real directories owned by uid 0 with no group or world write bit up to `/`, and no symlink, other owner or write bit under it) and the units, after `fw_auto_runner_check` (the runner's `--check`) passed. The timer runs the runner, which runs the copy's `firewall-setup.sh --p2p-committee tick`; a tick refuses to run `on` while the installed tool's version is not the pin (`fw_auto_tool_mismatch`, record `tool-mismatch`, exit 1), because `fw_allow_bin_ensure` would reinstall the pin of a stale copy. The timer never runs the checkout, only the copy, so never `chown` the checkout for it. Each run is recorded in `/var/lib/telcoin-p2p-committee/last` (`fw_auto_record`), one line `<utc> <status word> <on|off|none|tool-mismatch> <rc>` that `fw_auto_report` reads with `read -r`, so a status word never holds a space; `fw_auto_engine_report` says whether the copy matches the checkout (`fw_auto_engine_matches`).
  `auto` also records the checkout it runs from, its `SCRIPT_DIR`, in `/var/lib/telcoin-p2p-committee/checkout` (`fw_auto_checkout_record`: root 0644 through `tn_write_root_file`, after the engine copy, only when the record differs, never from the engine copy); a failed write is a warning that removes an older record and leaves the exit code alone.
  `fw_auto_checkout_ok` is the one rule for that path: absolute, only the ASCII letters, digits and `. _ / @ + -` its bracket lists one by one (a range such as `A-Z` also takes non-ASCII letters in a glibc UTF-8 locale), at most 1024 characters, no empty, `.` or `..` component, and not the engine copy or a path under it; a path it refuses is not recorded, an older record is removed, and `auto` says so.
  The engine copy reads the record at source time into `FW_CMD_DIR` (`fw_auto_checkout_read`: a regular file, not a symlink, of exactly one line, in a directory that passes `tn_root_dir_ok`, the test `tn_write_root_file` makes; read with `read -r` and never sourced, evaluated or split), and falls back to `~/telcoin-node-scripts`.
  After the units and the baseline refresh, `fw_committee_auto` holds the installed tool to the pin (`fw_auto_tool_mismatch`): another version is one error naming both versions and the rerun, and turns rc 0 into 1, never another rc, because every tick that wants `on` would refuse that tool.
  An operator's `off` runs `fw_auto_units_remove` before its nothing-to-do check, so it removes the auto pieces with the mode off already too; that branch refreshes the host baseline only when the runner or the engine copy went (`FW_AUTO_COVERED_REMOVED`; the units and the record directory are outside the baseline), and the path with the mode on refreshes it anyway.
  `tools/tests/host_baseline_test.sh` pins the 12 bare `fw_baseline_refresh` lines of `firewall-setup.sh`, so a new one moves that count.
  Tests stub `node_stake_status`, `tn_root_dir_ok`, `fw_auto_engine_put` (`install -m`) and `fw_auto_runner_check`.
  The driver of `p2p_committee_mode_test.sh` also stubs `tn_root_dir_ok` while it sources the script, through a `RETURN` trap set before the `source`, because the engine copy reads its checkout record at source time, after `lib/common.sh` has defined the real one and before the driver's other stubs.
- Every command `firewall-setup.sh` prints for the operator (`sudo bash <dir>/firewall-setup.sh ...`, `sudo bash <dir>/edit-config.sh ...` and the like) builds its directory from `FW_CMD_DIR`, never from `SCRIPT_DIR`.
  A timer run executes the root-owned engine copy, where `SCRIPT_DIR` is the copy, which the operator never runs and which holds no `edit-config.sh`; `FW_CMD_DIR` is `SCRIPT_DIR` in a checkout, and in the copy the recorded checkout or `~/telcoin-node-scripts`.
  `FW_CMD_DIR` is for display only: nothing is run, sourced or read from it, and `SCRIPT_DIR` stays for sourcing and for reading the checkout's files.
  The `commands:` rows of `p2p_committee_mode_test.sh` read the script's text and fail when a line holds `bash ${SCRIPT_DIR}/`, when `${FW_CMD_DIR}/` does not appear the number of times they pin (a new command moves that count), or when the unfinished `off`'s `printf` is not fed `$FW_CMD_DIR`.
- The tool runs its `--nft` default, `/usr/sbin/nft` (`FW_ALLOW_NFT`), because neither the units nor the verbs pass `--nft`.
  `on` and `fw_allow_units_write` require that path executable (`fw_allow_nft_ok`) and name it in the refusal, and the boot unit writes it literally; the scripts' own nft calls still use the `nft` on `PATH`.
- `validate_ipv6` is the grammar of Rust's `Ipv6Addr::from_str`, which the tool parses `P2P_ALLOW_FROM` with, so a source list the scripts store is one the tool reads; `validate_health_src` still refuses a dotted IPv4 tail, because `fw_allow_src_dropped` knows an IPv4-mapped host only in hex.
  Their character classes list every character (`[0123456789ABCDEFabcdef]`, never `[0-9A-Fa-f]`): in a glibc UTF-8 locale such as en_US.UTF-8 a range also matches look-alikes (full-width digits, Arabic-Indic digits, `é`) that the tool refuses, and `addon_gates_test.sh` checks the grammar in that locale.
- check-node and `--p2p-committee status` warn at once on `rpc-method-missing`, `snapshot-version-*`, `epoch-regressed` and `state-invalid`, on `RESULT=error` (its `STALE_REASON` named) and, when the status names no failed sync, on a failed run of the sync unit (`systemctl show -p Result -p ExecMainStatus`; exit 0, 3 and 4 are success; `fw_allow_unit_why` in firewall-setup).
  The `rpc-method-missing` text of `fw_allow_reason_text` appears byte for byte in check-node's line, the failed-sync and failed-unit sentences byte for byte in both scripts, and `p2p_reason_text_test.sh` keeps the two in step.
- Run the binary only through `fw_allow_run` (or `_cn_allow_run` in check-node): stdin from `/dev/null`, no descriptor above 2 (`_tn_exec_closed`), `TN_BLS_PASSPHRASE` unset, and as root outside the sync unit's sandbox, which hides `/etc/telcoin` and the data dir from it.
- An exit 0 of `sync` counts only with `result=applied` or `result=unchanged` on its line (`fw_allow_fresh`); a failure names the line's `reason=`.
  `on` runs `sync --require-authoritative`, so the first table is never built from a snapshot the tool does not trust.
- The config file is a contract with a version.
  `fw_allow_write_config` writes exactly `CONFIG_VERSION`, `RPC_PORT`, `P2P_PORTS` and `P2P_ALLOW_FROM`, once each, unquoted, with every P2P port once and no host the tool would refuse (`fw_allow_src_dropped`); `TN_P2P_ALLOW_CONFIG_VERSION` names the version, and the installed binary's `--version` must list it (`_tn_p2p_allow_version_ok`: the first line, `config-version`, `snapshot-versions`).
  A change to the format moves `CONFIG_VERSION` and the pin together, in one scripts release.
- The floor is the union of `bootstrap-peers.yaml`, the data dir's genesis `committee.yaml` and `trusted-nodes.yaml`, each one that exists: `fw_allow_capture_floor` hands them all to one `capture-floor`, which unites them, so a partial peers map never hides the committee file and a hub the node stops listing stays.
  A missing file is skipped, but with neither `bootstrap-peers.yaml` nor `committee.yaml` the capture refuses (a data dir that is not mounted must not leave the hubs alone in the floor), and a symlink or special file refuses it too: `fw_allow_floor_src_refuse` names what is there and the repair (a refusal, not a skip, because root never follows a link in the data dir the service user writes, and a skip would shrink the floor).
  An empty floor is no refusal, since refusing could block `on`: `fw_allow_floor_warn` warns with the consequence and the two `edit-config.sh --set` commands that fill it.
- A resync never takes an address out of the floor without the operator's word.
  `fw_committee_sync_run` calls `fw_allow_capture_floor keep`: `fw_allow_floor_lost` has the tool capture the same files into a scratch state dir (`fw_allow_run_in`, mktemp under `TN_FW_SNAP_PARENT`), and an address of the saved floor that the scratch floor lacks stops the capture, keeping the saved floor (`FW_FLOOR_KEPT`), with a warning naming it and `--p2p-committee sync --accept-floor-shrink` (`FW_FLOOR_SHRINK`), the one way to drop it; a floor that grows or stays is captured as before.
  Only the capture is skipped: the resync goes on with the saved floor (units, `sync --wait 30`), because the config is written by then and the operator's other inputs, a `--enable --p2p-from` for a peer behind NAT say, must reach the table now; `fw_committee_sync` then returns 4 (over a fresh, stale or busy sync; a failed step stays 2) and `on` while on returns 0.
  `on` from off has no loaded table to protect and does not compare, and `off` never captures, so the kill switch is never held up by this.
  No hook passes the flag: a hub removed with edit-config stays on the floor, and the hook's warning names that command, until the operator runs it.
- Every writer of `RPC_PORT`, the P2P ports, `P2P_ALLOW_FROM` or the floor's sources (`bootstrap-peers.yaml`, the genesis `committee.yaml`, `trusted-nodes.yaml`) ends with a resync, and only while `P2P_COMMITTEE` is on.
  Inside firewall-setup that is `fw_committee_sync quiet`, after `fw_persist_sources`; any other script releases its update lock and runs `bash firewall-setup.sh --p2p-committee sync </dev/null` as a child, because firewall-setup.sh runs `main` when sourced and the lock cannot be handed to a child (`edit_committee_resync`, `resync_committee_allowlist`, `setup_committee_resync`).
  edit-config resyncs when the edit backed up `node.env`, `bootstrap-peers.yaml` or `trusted-nodes.yaml`, or recorded no backup (the chain-config refresh), once the node came back from its restart; setup-node at the end of every run that gets past `step_create_service`, right after main releases the lock that step held, whether or not the run changed a file.
  The genesis `committee.yaml` in the data dir has exactly those two writers (setup-node's copy and edit-config's refresh; `tn_chain_configs_from_tag` writes the checkout's `chain-configs/`, not the data dir).
  A run that stops first (a setup-node `setup_fail` after the maps were installed, an edit whose node did not come back) does not resync: the next completed setup-node run, a later edit's resync or a manual `--p2p-committee sync` captures the floor, and the timer alone never does.
  A failed resync warns with the command to run; it never fails the writer.
  The hooks read the child's exit code: 3 (stale or busy) is a note that the timer syncs again, 4 names `--p2p-committee sync --accept-floor-shrink`, 5 names the rerun of `--p2p-committee off`, and any other failure names `--p2p-committee sync`.
- No `ct state established` rule.
  The table matches on addresses and never on connection state, so conntrack stays off the consensus path, and a committee-mode validator completes connections only with listed sources in either direction.
  An `established,related` accept first (counter `tn_accept_p2p_established`) was considered and rejected: it would admit the replies of every peer the node dials, strangers found by discovery included, and put conntrack on the consensus path.
- Committee mode removes the new-flow limit `inet tn_p2p`: an nftables accept is not final across base chains, so a packet the allowlist accepts at -20 would still meet the limit's drop at -10.
- The pin (`TN_P2P_ALLOW_VERSION`, `TN_P2P_ALLOW_TARBALL_SHA256`) moves only in a `chore` commit of a scripts release; the scripts never fetch "latest". `bash tools/pin-p2p-allow.sh TAG` makes that move: it checks that the release is published with a green `verify-release` run for that tag (the release-event run of TAG, or a verify dispatch from `main` whose log names TAG), verifies its `SHA256SUMS.asc` against `lib/release-keys`, downloads the `x86_64` tarball and checks its sha256 and members with `tn_release_extract_binary`, rewrites only the two lines (a new file beside `lib/common.sh`, renamed over it), and prints the commit message; `--check` verifies the pin held, and CI's release manifest job and `publish-installer.yml` run it. The sidecar stays with the `chore(release)` commit.
  The install refuses without the tarball hash.
- The touched scripts' `.sha256` sidecars are refreshed by the final `chore(release)` commit of a change, never by a feature commit (`tools/gen-checksums.sh`).

## One-way storage migration (v0.16.0-adiri)

The first start of v0.16.0-adiri migrates the consensus store (`<data dir>/consensus-db/epochs`,
epoch packs v1 to v2), and older releases cannot open the data dir afterwards (`invalid
version`). So update-node (since 1.2.1) never rolls back on its own across the 0.16.0 floor
(`STORAGE_MIGRATION_FLOOR_TESTNET`, read through `storage_migration_floor`). The floor is per
network: mainnet and devnet have none (`STORAGE_MIGRATION_FLOOR_MAINNET` and `_DEVNET` are
empty), so no update there is one way and no downgrade there is refused for the storage
reason (the `--json` downgrade refusal carries `"storage_downgrade":false`). A node whose
network cannot be told takes the testnet floor. `storage_migrating_upgrade` judges the running
release from the image tag on Docker installs (for an image run by digest, the `RELEASE_TAG`
recorded with that `DOCKER_IMAGE_DIGEST`) and from the root-owned
`/opt/telcoin/telcoin-network.version` on source and release installs, never from the
checkout's `git describe`; an unreadable running release counts as older. A failed check does not stop the node or restore the old binary or image,
clears the pending state, keeps the version marker, prints the snapshot-restore steps and
leaves the launch files as the apply wrote them; a later `--discard` keeps them too
(`STORAGE_MIGRATION_STARTED` in the pending state). In `--json` mode it ends with a `done`
carrying `"rolled_back":false` and `"storage_migration":true`, and `--check` reports the same
boolean. The maintainer fleet driver (adiri-genesis `adiri-update-all.sh`, maintainer-only)
reads both fields and sets `TN_UPDATE_VERIFY_TIMEOUT`, so keep those names. Do not re-add an
automatic binary or image rollback for that case: only a data dir snapshot taken before the
update can undo it.

## Staking helper

`prepare-stake.sh` checks a node before it stakes and prints the `cast send` commands for
`stake()` and `activate()`; the operator signs and sends them with their own wallet. The script
never sends a transaction and never reads, asks for or prints a private key, and its signing note
tells operators not to use `cast --private-key`. The BLS passphrase reaches only the keytool call
that re-signs the proof of possession for `--rotate-address`, on keytool's standard input
(`tn_keytool` with `TN_KEYTOOL_PASS`, a plain unexported variable), never a command line or an
environment; the script removes `TN_BLS_PASSPHRASE` from its own environment before anything
runs. Future agents must keep it that way: do not add a send, a signing step or a key prompt to
it.

## Private alerts

`setup-alerts.sh` installs a push heartbeat. A timer (`telcoin-heartbeat.timer`) runs
`telcoin-heartbeat.service`, a oneshot that checks the node on this host (the service state,
the local RPC, the consensus header, the node mode and `/health/network`) and pushes up or down
with a reason to at most five monitors the operator owns (Uptime Kuma push URLs, healthchecks.io
ping URLs, JSON webhooks). No port opens and the Telcoin Association is not involved. The
library is `lib/alerts.sh`; the runner is `lib/tn-heartbeat.sh`, installed root 0755 as
`/usr/local/libexec/telcoin/tn-heartbeat` with `tn_install_root_binary` after `bash -n`.
`.node-meta` records `ENABLE_ALERTS=true|pending|false` (absent means false). Rules:

- Every network. `setup-alerts.sh`, `lib/alerts.sh` and `lib/tn-heartbeat.sh` call neither
  `require_testnet` nor `is_testnet`/`is_testnet_like`. The alerts are not a testnet add-on:
  `tn_testnet_addons_present` does not report them, and their files never join
  `TESTNET_ADDONS_BUNDLE`. They are three `SCRIPTS` rows with their own version variables
  (`SCRIPT_VERSION`, `ALERTS_VERSION`, `HEARTBEAT_VERSION`); `_file_version` reads the first
  assignment of that name in the file, so keep the real one first.
- The runner sources nothing, `lib/common.sh` included. It holds `hb_*` functions only and runs
  `hb_main` only when it is executed, not when it is sourced; `lib/alerts.sh` sources it for the
  shared parsers (`hb_target_normalize`, `hb_url_host`, `hb_header_number`, `hb_state_get`). It
  reads its settings from `/etc/telcoin/alerts/alerts.env` (validated key by key), finds its
  tools on `PATH` and parses JSON with `[[ =~ ]]`, `grep`, `sed` and POSIX awk only.
- A target URL is a secret: it carries the monitor's token. It lives only in
  `/etc/telcoin/alerts/targets` (root 0600, one `<kind> <url>` line each, written with
  `tn_write_root_file` from a process substitution run in the main shell), which systemd hands to
  the runner as a credential (`LoadCredential=targets:/etc/telcoin/alerts/targets`). curl gets
  each URL through `-K <(printf 'url = "%s"\n' "$url")`, because `/proc/<pid>/cmdline` is
  readable by every account. A URL never goes on a command line (the operator's own `--target`
  is the one exception, and it warns), into the environment of a child, a log line, a JSON
  event, the state file or `.node-meta`; `TN_ALERT_TARGETS` is copied and unset before anything
  else runs. Wherever a target is shown or logged, it is `kind@host` (`kuma@kuma.example.org`).
- The service runs as a dynamic user (`DynamicUser=yes`, never `User=`) with
  `StateDirectory=telcoin-heartbeat` and the sandbox of `alerts_unit_text`
  (`InaccessiblePaths=` covers the data dir and the passphrase files). Its state file
  (`/var/lib/private/telcoin-heartbeat/state`) is written by the runner only, never sourced, and
  checked key by key when read. That state dir is the one exception to root ownership besides
  the data dir (see "Ownership").
- The node service's state comes from root. A dynamic user cannot use the system bus
  (`dbus-daemon` drops a connection from a uid it cannot resolve), so the runner's own
  `systemctl show` fails. The unit's `ExecStartPre=-+/bin/sh -c '...'` line, right after
  `ExecStart=`, runs as root outside the sandbox and rewrites `/run/telcoin/heartbeat-service`
  (root 0644, in the root 0755 update-lock dir) before each run: it removes the old file, writes
  `systemctl show` of `${ALERTS_SERVICE}.service` to a `.tmp` and renames it. The runner reads
  that file when it is a regular file, not a symlink, through the same key whitelist
  (`_hb_svc_field`), and asks `systemctl show` itself only when the file is absent.
  `alerts_disable` and `remove_alerts` remove the file and its `.tmp`, never `/run/telcoin`.
  This is the one root write outside the `lib/common.sh` primitives, and systemd, not a script,
  makes it. Never give the runner bus access (no static `User=`, no D-Bus policy) or any other
  root helper beyond this one line, and keep the line reading the service state and nothing else.
- Enabling, changing the targets, testing, refreshing and disabling never stop or restart the
  node, so they run neither `tn_committee_down_guard` nor `tn_wait_restart_window`. A write takes
  the update lock through `addon_meta_write_begin`, `--test` takes `addon_meta_lock`, `--status`
  takes none, and a change that went through calls `tn_host_baseline_refresh` behind a
  `declare -F` guard. An enable or a target change that no monitor accepts is undone,
  `.node-meta` included: the undo of a failed fresh enable writes back the `ENABLE_ALERTS` value
  it read at the start (setup-node records `pending` before it runs the enable), or removes the
  key when it was absent, and never writes a hard `false`; only an operator's disable does. Exit
  1 from setup-alerts then means nothing on the host changed, so that path needs no baseline
  refresh.
- remove-node.sh removes the alerts (`remove_alerts`) before the node stops, at every scope of
  the menu and of `--json` and on the leftover path, but not in the chain-data-only wipe, which
  keeps the node. It then prints "Pause or delete this node's monitor: a push monitor alerts on
  silence." `remove_alerts` uses fixed paths and calls nothing in `lib/alerts.sh`, so it works
  on a host that has the script without the library; with no alerts file on the host it does
  and says nothing.
- update-scripts.sh never reinstalls the runner. When `lib/tn-heartbeat.sh` or `lib/alerts.sh`
  changed and the timer unit exists, it prints `sudo bash <dir>/setup-alerts.sh --refresh`, and
  the installed copy stays as it was until the operator runs that.
- What a push carries is an operator-visible contract: up or down and the reason (the node mode,
  block and epoch on an up run, the problem on a down run), to every kind. Kuma gets `status`,
  `msg` and `ping` (the local RPC's answer time in ms); healthchecks gets `<url>` or `<url>/fail`
  with a `<status>: <message>` body; the webhook JSON has the keys `status`, `reason`, `node` (the
  host's label), `network`, `mode`, `block`, `epoch`, `ts` and `changed`, in that order. Nothing
  else leaves the host. Adding, renaming or removing a field is an operator-visible
  change: update `OPERATOR.md`, the README and the partner guide with it.

The fixture tests are `tools/tests/heartbeat_test.sh` (the runner), `tools/tests/alerts_test.sh`
(the library) and `tools/tests/setup_alerts_test.sh` (the script); `tools/tests/vm.d/P0-alerts.sh`
runs the whole path on a VM with systemd.

## Worker gateway

`setup-gateway.sh` and `lib/gateway.sh` install telcoin-network's worker gateway as
`telcoin-gateway.service` (container `telcoin-gateway`), a public JSON-RPC front for transaction
submissions, next to a node (`--mode same-host`) or on a host with no node in front of a
validator's private address (`--mode standalone`). `install-caddy.sh` owns its `tn-gateway`
site; `firewall-setup.sh --gateway-from` and `edit-config.sh --set gateway_upstream` are the
validator side. Rules:

- `setup-gateway.sh` and `lib/gateway.sh` never stop, start or restart the node and never write
  `.node-meta`, the node's launch file or a firewall rule; a node restart belongs only to the
  validator-side phases (`gateway_upstream`, `rpc-advertise`, `rpc-unadvertise`) and their guards.
- An image is `<repository>@sha256:<64 lowercase hex>` and never a tag: on devnet from
  `GW_DEVNET_IMAGE_REPOS` (the Artifact Registry repository
  `us-docker.pkg.dev/telcoin-network/tn-public/worker-gateway`, telcoin-network's dev package
  `ghcr.io/telcoin-association/tn-dev` and `GW_RELEASE_IMAGE_REPO`), on testnet and mainnet only
  `GW_TESTNET_IMAGE_PIN` / `GW_MAINNET_IMAGE_PIN` in `lib/gateway.sh`, which the signed MANIFEST
  covers.
- A pin is the `IMAGE_DIGEST-worker-gateway` line of a signed telcoin-network release, an image
  in `GW_RELEASE_IMAGE_REPO` (`ghcr.io/telcoin-association/tn-worker-gateway`, the package every
  release publishes the gateway to), and that release's tag shares its line:
  `GW_TESTNET_IMAGE_PIN="..." GW_TESTNET_PIN_RELEASE="..."`, the same for mainnet. The tag is a
  release tag of that network (`tn_release_tag_ok`), and `_gw_pin_ok` refuses a pin of another
  form or one without such a tag. Set a pin and its release together in a `chore` commit of a
  scripts release; `tools/check-gateway-pin.sh` must pass. From `scripts-v2.2.0` the testnet
  pin is set (the image of the signed `v0.18.0-adiri` release; the line is in `lib/gateway.sh`)
  and the mainnet pin is empty, so a mainnet enable there refuses ("this scripts release pins no
  worker-gateway image for mainnet yet"). From `scripts-v2.3.0` the mainnet pin is set too: the
  image of the signed `v1.0.0` release.
- The unit never pulls (`--pull=never`): `gw_image_ensure` pulls by digest before anything is
  written, and `gw_image_probe` needs every flag of `GW_REQUIRED_FLAGS` in the image's `--help`,
  so a flag added to the unit goes into that list too.
- The Caddyfile is rebuilt from its managed blocks on every write (`caddy_write_managed <dash>
  <rpc> <gateway>`), so every writer passes back the blocks it does not change, the gateway one
  included.
- A gateway host may have no node and no `.node-meta`, so gateway code reads `gateway.meta`
  (`tn_gateway_installed`, `tn_gateway_meta_get`) and never assumes a node, as
  `firewall-setup.sh` (`FW_GW_ONLY`) and `caddy_gateway_gate` do.
- The gateway's state lives only in `/etc/telcoin/gateway/gateway.meta` (root 0600,
  `GATEWAY_META_VERSION=1`), and `--refresh` renders the unit from it alone (on testnet and
  mainnet with the image the release pins).
- `RATE_LIMIT_SUBMISSIONS` is the one optional `gateway.meta` key: a file scripts-v2.2.0 wrote
  has no line, loads with the default (`GW_RATE_LIMIT_SUBMISSIONS_DEFAULT`, 300), and
  `--refresh` writes the line and the `--rate-limit-submissions` flag. A flag added to the
  unit goes into `GW_REQUIRED_FLAGS` too, so `gw_image_probe` refuses an image without it.
- An empty `REDIRECT_QUERIES` in `gateway.meta` means no query endpoint
  (`setup-gateway.sh --no-redirect-queries`): the gateway sends every call to the worker. The key
  stays mandatory (a file without the line is refused as one that lacks it), no key is added and
  `GATEWAY_META_VERSION` stays 1. `--no-redirect-queries` and a `--redirect-queries` URL are
  exclusive: `gw_validate_inputs` refuses a run that gives both, and one that gives neither.
  `gw_render_args` leaves the flag out when the URL is empty, and must keep the line with a URL
  byte-identical, so `--refresh` does not restart an installed gateway. `GW_REQUIRED_FLAGS` is
  every flag a unit can pass, so it still lists `--redirect-queries`. The warning comes from
  `gw_routing_text`, which `sg_summary_enable` prints before the consent and
  `_gw_refresh_locked` after every refresh that went through; `gateway_require_lib` lists it.
  The unit does not pass `--denied-method-prefixes`: the gateway's default
  (`tn_,debug_,trace_,admin_`) applies, and the second phase of `gateway_smoke.sh` pins that on
  the real image.
- On a host with a gateway and no node, the firewall's state (`SSH_ALLOW_FROM`) lives in
  `gateway.meta` too: `firewall-setup.sh` writes it with `meta_set`, and `lib/gateway.sh` writes
  that file key by key (`meta_set`), so each keeps the other's keys.
- Every refusal ends "Nothing was changed." (`_gw_refuse` appends it), and exit 1 means nothing
  on the host changed.
- An enable or refresh whose inputs equal what is installed writes and restarts nothing, and a
  failure after the first write puts back the files `tn_backup_file` saved.
- The library takes the update lock (`addon_meta_lock`) for every change; `gw_status` takes none
  and needs no root.
- `remove-node.sh` removes the gateway (`remove_gateway node`) next to `remove_alerts`, before
  the node stops, with fixed paths and no `lib/gateway.sh` call. With no node unit it removes only
  a gateway whose `gateway.meta` says `MODE=same-host` (`rm_gateway_same_host`): any other
  gateway, and the leftovers of a node next to it, stay, and it points at
  `setup-gateway.sh --remove`.
- `rpc-advertise` records `RPC_ADVERTISED_VIA=gateway`; `rpc-disable` leaves that advertisement
  alone and `rpc-enable` refuses while it or a `tn-gateway` block exists, because one host never
  serves both sites.
- The worker gateway owns a mainnet validator's advertisement. Validator posture is
  `NETWORK=mainnet` with `ADMISSION_MODE=closed` and nothing else (the keygen before genesis runs
  for observers too); `setup_rpc_gateway_posture` in `setup-node.sh` decides it. On a finalize
  and an interactive run, a mode the run is not given comes from `.node-meta`, and so does an
  interactive run's network until its menu sets one, so a validator's RPC texts and refusals apply
  from the first line; a flag given wins, and a `--json` keygen goes by its flags alone. Only two
  writers set `RPC_ADVERTISED_VIA=gateway`: `install-caddy.sh rpc-advertise`, and setup-node's
  mainnet keygen (`setup_rpc_advertise_record`), which gives a node with no RPC URL its default name
  from `tn_rpc_default_host` (`lib/common.sh`, the one place that builds the name; callers
  never compose it) and, in posture, records an operator's `--rpc-domain` or `--rpc-http` for the
  gateway: https only (an `http://` `--rpc-http` is refused before anything changes), normalised
  as the keytool stores it (`setup_rpc_url_normal`: lowercase scheme and host, no default port,
  `/` for an empty path) and, when worker 0 reads back another https URL with no WebSocket URL
  after `set-rpc` (the keytool's parser rewrites more), recorded as read back with an info line
  (`setup_rpc_gateway_write`), `PUBLIC_RPC_DOMAIN` only for a DNS name with no other port and no
  path (`setup_rpc_url_host`), no `PUBLIC_WS_URL`, no Caddy site. Outside posture on mainnet those
  flags set up a node that is not a validator (https plus wss for a Caddy site on the host), with
  a note that a validator passes `--admission closed`. When `--rpc-domain` meets a record the
  gateway owns, `public_rpc_gateway_note` names `rpc-unadvertise` then `rpc-enable` to a mainnet
  node outside posture, and `rpc-advertise` to a validator and off mainnet; the keygen's default
  block names `rpc-advertise` to every node. The default never goes into the
  shell variable `PUBLIC_RPC_DOMAIN`, which `step_public_rpc` would serve through Caddy
  (`RPC_DEFAULT_HOST` holds it). A failure to derive or write it is a warning, never a failed
  keygen. `step_create_service` leaves `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `PUBLIC_WS_URL`
  alone while the record is the gateway's (`setup_rpc_gateway_owned`), since a `--json` finalize
  is a new process with those variables empty.
- On mainnet the node-side public RPC site and a gateway never front one node:
  `caddy_rpc_enable_precheck` refuses a Closed node (before the advertisement refusal, whose
  advice would strip a validator's URL) and a node with `GATEWAY_UPSTREAM`, both before
  `caddy_mainnet_gate`; `set_gateway_upstream` in `edit-config.sh` refuses a host whose Caddyfile
  holds the `tn-rpc` block (`off` is never refused), and on every network a list while `NETWORK`
  is set more than once in `.node-meta`. `rpc-advertise` writes a name it cannot
  verify, with a warning, only on mainnet and only while the host has no node service; anywhere
  else its `/health` check refuses. `check-node.sh` checks a gateway-owned advertisement at
  `https://<name>/health` (`report_public_rpc_gateway`, warn-only), never through Caddy.
- While `.node-meta` holds `GATEWAY_UPSTREAM`, `firewall-setup.sh` refuses, and never just warns
  about, a run that would drop the gateway's rules or turn `ufw` off: `--reset`, and a
  `--gateway-from` list or `none` that leaves out a host it names (`fw_gw_upstream_guard`).
- Firewall sources are compared in the form `ufw` stores them, an IPv4 host without `/32` and a
  CIDR by its network address (`fw_src_canon` and `fw_src_in` in `firewall-setup.sh`,
  `tn_gateway_src_canon` in `lib/common.sh`), never as the text given.
- The network chooses the image rule, so `--enable`, `--refresh` and `--status` check it: against
  the node's `.node-meta NETWORK` on a node host, else against the upstream's `eth_chainId`
  (`_gw_chain_check`, `_gw_chain_fits`); an upstream that does not answer is not a refusal.
- `GATEWAY_VERSION` stays the first assignment of that name in `lib/gateway.sh`, and each pin
  line keeps its `# network-gated:` marker; the pin and its release stay on one line, below its
  marker.

The fixture tests are `tools/tests/gateway_setup_test.sh`, `gateway_check_remove_test.sh`,
`gateway_remove_test.sh`, `gateway_validator_test.sh`, `gateway_upstream_test.sh`,
`caddy_gateway_test.sh` and `gateway_pin_test.sh` (`tools/check-gateway-pin.sh`, with its
fixture `tools/tests/gateway-pin.d/`);
`gateway_setup_test.sh` first checks that each pin the tree ships and its release are set
together and that a set pin passes `_gw_pin_ok`, then blanks both pins, so its cases run on the
pins they set themselves, whatever the tree pins.
`gateway_smoke.sh <image>` and `caddy_gateway_smoke.sh <image>` need Docker and are not run by
`run.sh`.

## Key backups

`setup-backup.sh` and `lib/backup.sh` install the runner `lib/tn-key-backup.sh` as
`/usr/local/libexec/telcoin/tn-key-backup` with `telcoin-key-backup.service`, `.path` and `.timer`.
The runner encrypts the role's keys on the host with age and uploads the ciphertext with rclone.
The operator guide is `docs/key-backup.md`.

- No default recipients. No code path, fixture or doc example ships a real age recipient; the
  archive goes only to the native age recipients in the operator's file (all post-quantum
  `age1pq1...` or all X25519 `age1...`: age refuses to mix them), at least `--min-recipients`
  of them. Nobody outside the operator's key holders, the Telcoin Association included, may be
  able to decrypt an archive.
- The BLS passphrase never enters an archive or the unit: `UnsetEnvironment=TN_BLS_PASSPHRASE`
  and `InaccessiblePaths=` on the passphrase files stay in the unit.
- A run refuses a cleartext `node-keys/bls.key`, a missing `bls.kw`, and anything in `node-keys/`
  that is not a regular file or directory, and a refused run uploads nothing. Before an upload it
  checks the archive's age header: exactly one stanza per recipient, of the recipients' kind
  (`mlkem768x25519` or `X25519`).
- Uploads are write-only: `rclone copyto` with `--no-check-dest`, `--s3-no-check-bucket`,
  `--s3-no-head`, `--gcs-no-check-bucket` and `--azureblob-no-check-container`. Never add a step
  that lists or reads the destination; deployments give the host an identity that may only add
  objects.
- The destination is configuration and never inferred. `detect` and `enable` may ask the
  metadata service where the host runs; the runner never does (only rclone, to sign in).
- `enable` refuses a local destination inside a directory that belongs to the node scripts and
  that `remove-node.sh` or `setup-backup.sh disable` removes or removes files from. The one list
  is the default of `bk_dest_tree` in `lib/backup.sh`: the state dir and `BK_LIB_DIR`, the
  backup's data dir and `/var/lib/telcoin` (also when the data dir is another one), and every
  directory `remove-node.sh` removes or removes files from (`/etc/telcoin`, `/opt/telcoin`,
  `/var/backups/telcoin` and the rest). A directory `remove-node.sh` starts to remove joins that
  list in the same change; comments beside `remove_node_host_files` and `remove_leftovers` say
  so. `bk_dest_tree` resolves the symlinks on both sides (shell builtins `cd -P` and `pwd -P` on
  the deepest part that exists, repeated slashes squeezed, because `pwd -P` prints a leading
  `//` after a symlink to `/`). A destination it cannot resolve counts as inside, and so does
  one outside every tree while a tree cannot be resolved (rc 2, the tree printed and named in
  the refusal). `bk_precheck` refuses before anything is written. A host set up before this
  check may still record such a destination in `backup.env`; `disable` keeps its archives (next
  bullet), and `remove-node.sh` removes the node's directories as before.
- `bk_disable` never runs `rm -rf` on the state dir or `BK_LIB_DIR`, and does not depend on
  `backup.env`: it removes only the files the scripts put there, by name (`_bk_owned`, the one
  list), never following a symlink, then each directory with `rmdir`. A download dir
  (`deps.XXXXXXXX`) goes only when it holds nothing but the download's files. A directory that
  still holds anything else stays with one warning each (`BK_KEPT`, rc 0); the warning names the
  recorded `DESTINATION` when it is there and lies inside (`bk_dest_tree`), else up to three of
  the files. rc 2 means a file of ours could not be removed, and a second run is always safe.
  Code that writes a new file in either directory adds its name to `_bk_owned` in the same
  change.
- age and rclone are pinned in `lib/backup.sh` (`BK_AGE_VERSION`, `BK_RCLONE_VERSION` and a
  sha256 per architecture). A pin moves only in a `chore` commit of a scripts release, with the
  new sums; never "latest".
- Fixture tests: `tools/tests/key_backup_test.sh` (the runner) and
  `tools/tests/setup_backup_test.sh` (setup, `detect` against a metadata stand-in, `status`).

## AWS one-click stack

`aws/node.yaml` is a hand-written CloudFormation template that operators launch from a
quick-create link to get a ready node host in their own AWS account (OPERATOR.md section 2.11).
It leaves a host, not a running node: the operator runs `setup-node.sh` and `firewall-setup.sh`
from a Session Manager shell, so the BLS passphrase never enters AWS. Rules:

- Telcoin gets no access to the account or the node, on any network: no cross-account role, no
  Systems Manager hybrid activation, no Telcoin principal anywhere in the template. The instance
  role trusts `ec2.amazonaws.com` only and carries `AmazonSSMManagedInstanceCore` only. Mainnet
  refuses Telcoin access (`require_testnet`); never work around that from here.
- `aws/rules/*.guard` pins the posture: the role's principal and policy, no ingress on TCP 22 (no
  all-protocol ingress either), IMDSv2 required, every EBS volume encrypted, the data volume
  retained, and an allowed list of resource types that take no resource policy. A new resource
  type goes on that list only after review, and every rule keeps passing and failing cases in
  `aws/rules/tests/`.
- Updates are pull-only, through the State Manager association: `update-scripts.sh` answered
  `y`, then `update-node.sh --json --check`, `--prepare --ref <latest_ref>` and `--apply`. The
  association never passes `--yes` to `--apply`, so a staked validator's prepared update waits for
  the operator's apply document, the one place `--yes` appears. It never applies an update whose
  check reports `storage_migration` true, on any node: that update waits for the apply document
  too, because `update-node.sh` asks for no snapshot in `--json` mode. It never runs
  `ui/install-ui.sh --update` or `setup-alerts.sh --refresh`.
- The presets follow the recommended column of the testnet hardware table (`HW_TESTNET_*`) for
  cores and RAM, and `DataVolumeSize` its disk sizes. The `Preset` and `DataVolumeSize`
  descriptions, which the console shows, state the instance types and what each sustains to EBS:
  change them with the figures.
- No snapshots or backup plan for the data volume: a snapshot is a copy of the node keys. The
  volume keeps `DeletionPolicy: Retain` and `UpdateReplacePolicy: Retain`, and the user data
  formats it only when it carries no signature.
- `aws/` is not updater-tracked: no `.sha256` sidecars, never a row of `SCRIPTS`, `UI_BUNDLE` or
  `TESTNET_ADDONS_BUNDLE`. When the template would need a script to change, change the script in
  a scripts release first.
- CI checks the template with cfn-lint and cfn-guard, not the shell inside it. After editing the
  user data or a document's `runCommand`, extract them and run `bash -n` and `shellcheck` (the
  documents' scripts with `-s sh`: Run Command may run them with `sh`, so keep them POSIX).
- Publishing is a contract with ta-aws-infra: `publish-aws-templates.yml` runs on a `scripts-v*`
  tag on main, in the GitHub environment `aws-templates`, assumes `vars.AWS_TEMPLATES_ROLE_ARN`
  (the role `tn-node-templates-publish`) in us-east-1, and writes
  `templates/<tag>/node.yaml` in `vars.AWS_TEMPLATES_BUCKET` with one `s3:PutObject`. Its check
  job runs `tools/check-release-tag.sh <tag>` and
  `release-scripts.sh --check --tag <tag> --require-fresh` before cfn-lint. The put passes
  `--if-none-match '*'`, so it never overwrites a published template: a run for a tag whose
  template exists fails and says so. The role may only put objects under `templates/*`, so
  the workflow never lists, deletes or sets ACLs.
  Change the environment, the variables or the key layout only together with ta-aws-infra.
- The `cfn lint` CI job (not a required check) installs cfn-lint by hash from
  `aws/requirements-ci.txt` and cfn-guard by sha256; the cfn-guard version and sha256 appear in
  `ci.yml` and in `publish-aws-templates.yml`, so move them together.

## OpenTofu deployment

`opentofu/` builds a validator host and a worker-gateway host in one private network on AWS,
Google Cloud or Azure (OPERATOR.md section 2.13; `opentofu/README.md` is the operator's page and
`opentofu/REHEARSAL.md` the rehearsal checklists). The tool is OpenTofu (`tofu`) and the state
layer is Terragrunt; the modules are written OpenTofu-first but stay valid for Terraform >= 1.9
(see the compatibility rule below). Each root (`opentofu/aws`, `opentofu/gcp`,
`opentofu/azure`) calls `opentofu/modules/host-plan`, which creates nothing: it renders each
host's env file and cloud-config and the `next_steps` and `tao_handoff` outputs. cloud-init runs
`opentofu/first-boot/first-boot-validator.sh` or `first-boot-gateway.sh`, with
`first-boot-lib.sh`, once as root. Rules:

- `opentofu/` and `tools/` are not shipped to hosts: never a row of `SCRIPTS`, `UI_BUNDLE` or
  `TESTNET_ADDONS_BUNDLE`, no `.sha256` sidecars. The first-boot scripts reach a host only in its
  user data, from the operator's checkout.
- A host installs the node scripts the published installer serves, so first boot refuses a
  release older than `min_scripts_release` (`TN_FB_MIN_RELEASE`, against `release=` in the
  installed `MANIFEST`) at its `scripts-release` step. A flag that first boot or `next_steps`
  passes to a node script raises that default to the first release that has it.
- Nothing in OpenTofu is secret: no input, state or output holds a passphrase or key, and no
  output is sensitive. The validator's first boot never runs `setup-node.sh` or
  `firewall-setup.sh`; the operator generates the keys from `next_steps`.
- The env-file contract: `host-plan` writes `/etc/telcoin-first-boot/first-boot.env` as ordered
  `KEY='value'` lines of `TN_FB_*` keys whose values hold only `[A-Za-z0-9._:/,@-]` (an output
  precondition), and `first-boot-lib.sh` parses it, never sources it: a line of another form, a
  character outside that set or a key given twice is refused, and `fb_validate_env` checks every
  value again, as the node scripts check them, before the host changes. A key is added on both
  sides in one change (`FB_KEYS` and `fb_validate_env` in the library, the pairs in
  `host-plan/main.tf`); `tools/tests/opentofu_static_test.sh` checks that each role renders
  exactly the keys its script takes, none twice. The validator's pairs never take `rpc_domain`,
  so the apply that sets it leaves the validator's user data alone (`validator_user_data_sha256`).
- Two values mirror the scripts, and `opentofu_static_test.sh` keeps them equal: the
  per-network redirect URLs in `host-plan` (`TESTNET_RPC_URL` and `MAINNET_RPC_URL` of
  `lib/common.sh`) and the Docker apt key fingerprint in `first-boot-gateway.sh`
  (`TN_DOCKER_APT_FINGERPRINT` of `setup-node.sh`). Change a source and its mirror together.
- The plan-time validations in `opentofu/modules/host-plan/variables.tf` and the roots mirror
  the checks of `opentofu/first-boot/first-boot-lib.sh` and `first-boot-gateway.sh`, which in
  turn mirror what `setup-gateway.sh` and `firewall-setup.sh` accept. A change to one side is
  made on the other in the same commit, and the sample tables of
  `host-plan/tests/first_boot_rules.tftest.hcl` and `tools/tests/first_boot_test.sh`
  (`plan_table`) are kept row for row.
- The data disk, both static public IPs and the validator VM keep `prevent_destroy`; the
  validator ignores a new image and new user data (on Azure its SSH key too), because its boot
  disk holds the stored passphrase credential, and the gateway VM is replaced when its user data
  changes. `opentofu_static_test.sh` pins both lists (`PROTECTED`, `LIFECYCLE`).
- The three roots take the same shared inputs and give the same outputs, which
  `opentofu/README.md` lists; keep them in step. That includes the opt-in `node_keys_backup`
  (`enabled`, `writers`, `readers`, `retention_days`) and `data_disk_snapshots` (`enabled`,
  `daily_retention`, `monthly_retention`) inputs and the outputs of the same names. `p2p_forwarding`
  is the one GCP-only input and has no counterpart in the AWS and Azure roots. The default image
  is Ubuntu 26.04 on all three clouds. Telcoin builds the AWS NitroTPM image in its own private
  pipeline and operators pass its AMI ID as `ami_id`; do not add an image build to this public
  repository. There is no DNS lookup in any root and no backend block.
- OpenTofu first, Terraform >= 1.9 compatible: the roots and `host-plan` use no OpenTofu-only
  syntax, so a Terraform >= 1.9 binary can still run them. Anything only OpenTofu understands,
  such as client-side state encryption, is generated by the Terragrunt layer in
  `opentofu/terragrunt/` and nowhere else; do not add an `encryption` block, a backend block or an
  OpenTofu-only function to a root or module. CI and the tests run OpenTofu only, and the committed
  `.terraform.lock.hcl` files pin OpenTofu registry hashes.
- `bash tools/check-opentofu.sh` runs `tofu fmt -check`, `tofu validate` and `tofu test` (mocked
  providers) per root, `terragrunt hcl fmt --check` on `opentofu/terragrunt/`, tflint and checkov
  from images pinned by digest, and exits 2 when Docker does not answer; the CI job `opentofu`
  runs it (see CI). `tools/tests/opentofu_static_test.sh` and `tools/tests/first_boot_test.sh`
  need neither OpenTofu nor Docker and run in `run.sh`. Nothing here runs `tofu apply` or needs
  cloud credentials.

## Partner documents

`docs/partner/` holds one directory per partner document plus a shared `assets/` tree:

- `docs/partner/mno-node-guide/` is the guide the Association hands to prospective mobile
  network operators.
- `docs/partner/technical-specification/` is the Telcoin Network Technical Specification
  handed to partners. It describes the protocol as of the telcoin-network release named by
  `protocol:` in its `metadata.yaml`; refresh it with every protocol release.
- `docs/partner/testnet-node-requirements/` is "Adiri testnet node requirements", a one-page
  summary of the guide for prospective operators of an Adiri testnet node.
- `docs/partner/mainnet-node-requirements/` is "Mainnet node requirements", the same page for
  a mainnet node.

Each directory holds `<name>.md` (the source), `<name>.pdf` (generated, never edited by hand,
committed), `metadata.yaml` (version, date, subtitle, contact and `toc-depth`; the
specification also sets `protocol`, the one-pagers `badge`), `template.html` and `theme.css`.
The shared `docs/partner/assets/` is vendored: the fonts (Geist and Geist Mono under
`fonts/geist/` for the guide and the one-pagers, Inter under `fonts/inter/` for the
specification, all under the SIL Open Font License 1.1 with their licence files beside
them), the logos (the two white wordmarks `telcoin-network-light.svg` and
`telcoin-association-white.svg` for dark backgrounds, the two `-dark` ones for light
backgrounds) and `covers/`. Record the provenance of every vendored file in
`docs/partner/assets/README.md`.

- Rebuild with `bash tools/build-partner-pdf.sh <name>` after changing a document's Markdown,
  `metadata.yaml`, `template.html` or `theme.css`, and with `--all` after a change under
  `assets/`, which can move every PDF. Preview the HTML without WeasyPrint using
  `--html-only --open`. Scratch output goes to `docs/partner/<name>/build/`, which is
  gitignored. Where WeasyPrint cannot run natively, build in the `tn-pdf-tools` container
  from the repo root (its toolchain is in the reference-toolchain item below):

  ```
  docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD:/w" -w /w tn-pdf-tools bash tools/build-partner-pdf.sh --all
  ```

- Bump `version` and `date` in the document's `metadata.yaml` with every content change. The
  build still only warns when the Markdown changed and the metadata did not; CI fails it.
  `tools/check-partner-docs.sh [--base REV] [ROOT]`, run by the "partner documents" job (see
  "CI"), checks every document (a `docs/partner/<name>/` that holds `<name>.md` and
  `metadata.yaml`) against three rules. First, `version` looks like `1.2` or `1.2.3` and `date`
  is an English month name and a four-digit year: the two patterns are `VERSION_RE` and
  `DATE_RE` of `build-site.sh` in tn-partner-site (its gate 3) and change only together with
  that file. Second, page 1 of `<name>.pdf` prints the line `Version <version> · <date>` (the
  site's gate 4), which catches a PDF not rebuilt after a metadata bump. Third, only with a
  usable base (`--base` names a commit that is an ancestor of `HEAD`), each document whose
  Markdown differs from the base raises `version` above the base's (a document new in the
  change passes) and sets `date` to the month of the newest commit of the change that touched
  its Markdown, not of a later commit that only rebuilt the PDF or bumped the metadata. The
  author month or the committer month of that commit passes, each read in the commit's own
  time zone, so a rebase alone forces no rebuild; merge commits never count, because the merge
  commit GitHub makes for a pull request run is dated when CI runs. CI gives a base on pull
  requests only: on `main` a squash merge is dated when it merges, so the third rule there
  would fail a document written on the last day of a month. Each failure prints one
  `error: <name>: ...` line that names the fix (exit 1); exit 2 means the check could not run
  (a usage error, or awk or `pdftotext` missing). The tool needs awk and `pdftotext`, and git
  only for the third rule.
- The document title is the single `#` heading in the Markdown. Do not add a `title:` key
  to `metadata.yaml`, and keep no prose between the `#` heading and the first `##`.
- A one-pager is a single A4 page with no cover and no contents: its `metadata.yaml` sets
  `toc-depth: 0`, and the build fails unless the PDF is exactly one page. The guide and the
  specification keep their bounds of 15 to 150 pages.
- The two one-pager directories hold byte-identical copies of `template.html` and of
  `theme.css`: edit one, copy it to the other and check with `cmp`. Every difference between
  the networks lives in the Markdown and `metadata.yaml`, the header's `badge:` label included.
- A one-pager's Markdown carries three raw-HTML hooks, described at the top of `theme.css`:
  `<div class="wide">` (the full-width block with the hardware table), `<div class="columns">`
  (the two columns) and `<div class="col-break"></div>` (starts the right column). The page is
  full: an added line usually tips it to two pages and fails the build. Fit by cutting words,
  never by shrinking type below the floors in `theme.css`, and read the rendered page
  (`pdftoppm -png -r 110`) after every change, because a longer table cell squeezes its
  neighbours.
- The guide is the one-pagers' source of truth. A change to its "Before you start" facts
  (hardware, operating system, ports, networks and endpoints), or to any other statement a
  one-pager repeats, updates both one-pagers in the same change, bumps their `version` and
  `date` and rebuilds them.
- The mainnet page states only what the scripts enforce on a live mainnet and invents no
  figure. Neither page prints what moves with each release: the node version, the scripts
  version, which node release starts signed releases or the oldest supported node release.
- A document that names a network's explorer names both of its addresses, the `.io` one
  first (testnet `https://adiri.telscan.io` and `https://adiri.telscan.xyz`, mainnet
  `https://telscan.io` and `https://telscan.xyz`); the scripts print the `.xyz` one
  (`TESTNET_EXPLORER`, `MAINNET_EXPLORER`), and a document that quotes their output keeps it.
- The build refuses partner-unsafe text in any document, in the Markdown and (when
  `pdftotext` is present) in the PDF text: `--observer`, `migrate-node-naming`,
  `setup-observer.sh`, `setup-validator.sh`, personal addresses, repo-relative links and,
  because the partner documents are published, the marking "Confidential and Proprietary"
  that the specification's footer carried up to version 1.2. The marking is matched in any
  case and across line breaks in each document's Markdown, `metadata.yaml`, `template.html`
  and `theme.css`, and in the PDF text when `pdftotext` is present.
  The guide and the one-pagers may not say "legacy" either, because partner readers never
  see legacy installs; the specification may, since EVM legacy transactions are part of the
  protocol.
- The only contact in any document is `devs@telcoin.org`, the script's `CONTACT`. Each
  `metadata.yaml` must set `contact` to it, the Markdown of the guide and of each one-pager
  must mention it, and the specification carries it only on its cover. The build fails on
  any other value.
- Links to repository files are absolute URLs under `https://github.com/Telcoin-Association/`
  (for this repo, `https://github.com/Telcoin-Association/tn-node-deployment/blob/main/`),
  because the PDF has no repo around it. A link to another partner document is instead its
  short link (`https://run.telcoin.network/guide`, `/spec`, `/testnet` or `/mainnet`), never
  its PDF on GitHub: the reader has the PDF outside the repo, and the short link always serves
  the revision published last. Cross-references inside a document are heading
  links such as `[Back up the keys now](#back-up-the-keys-now)`, and the build fails on one
  that matches no heading. Headings and prose carry no manual numbers; pandoc numbers the
  chapters at build time when `toc-depth` is 1 to 3, and `toc-depth: 0` (a one-pager)
  means no contents and no numbers.
- Commit the PDF together with the sources that produced it. If only the toolchain changed
  (a pandoc or WeasyPrint upgrade), the script keeps the committed PDF and warns "toolchain
  drift"; pass `--force` to overwrite it deliberately. Same inputs and same toolchain give
  byte-identical output; a second run prints "PDF unchanged".
- [tn-partner-site](https://github.com/Telcoin-Association/tn-partner-site) serves the four
  PDFs at `https://run.telcoin.network`: `/testnet-node-requirements.pdf`,
  `/mainnet-node-requirements.pdf`, `/mno-node-guide.pdf` and `/technical-specification.pdf`,
  and the short links `/testnet`, `/mainnet`, `/guide` and `/spec` forward to them. File names
  carry no version, so each link serves the revision published last. That repo stores no copy:
  its Publish workflow reads `docs/partner` from `main` of this repo each time it runs. A merge
  to `main` that changes `docs/partner` publishes it: `.github/workflows/publish-partner-site.yml`
  starts Publish with the token of a GitHub App installed on tn-partner-site alone, then waits
  until the site serves the merged tree (see "CI"). A red run means the site does not serve
  the merged documents: the site's build refused a document (read the Publish run in
  tn-partner-site, and see the next item), the credential is broken (the token step fails), or
  the deploy took longer than the wait (run the workflow again by hand on `main`). The manual
  command stays as the fallback:

  ```
  gh workflow run publish.yml --repo Telcoin-Association/tn-partner-site --ref main
  ```

  `bash tools/check-partner-site.sh [--wait] [--rev REV] [ROOT]` tells whether the site is
  current: it fetches `source.txt` from the site (`TN_SITE_URL`, default
  `https://run.telcoin.network`) and compares its `source_tree` with
  `git rev-parse <REV>:docs/partner` (REV defaults to `HEAD`; `--rev origin/main` after
  `git fetch origin` asks about `main`). Compare the tree, not the commit: a merge that changes
  nothing under `docs/partner` moves `main` and leaves the served files as they are. It prints
  one line, `current: tree <t>, built <built_at> from <commit>` or
  `not current: the site serves <t>, <REV> has <t>`, and nothing of the answer raw; exit 0 is
  current, 1 not current, and 2 means the check could not run: a usage error, git or curl
  missing, a REV without `docs/partner`, or (without `--wait`) a failed fetch or a
  `source.txt` that names no `source_tree`.
- Among its checks, the site's build refuses to publish when a document's `version` does not
  look like `1.2` or `1.2.3`, when its `date` is not an English month name and a four-digit
  year (such as `November 2026`), when page 1 of its PDF does not print the line
  `Version <version> · <date>` with the values in its `metadata.yaml` (a PDF not rebuilt after
  a metadata bump), or when the text of any PDF contains "Confidential and Proprietary",
  matched in any case and across line breaks. Every partner template must print that version
  line on page 1. `tools/build-partner-pdf.sh` only checks that `version` and `date` exist, so
  `date: 20 November 2026` still builds here, but `tools/check-partner-docs.sh` refuses it in
  CI before the merge, as it refuses a PDF whose page 1 lacks the version line. A refused run
  leaves the live site as it was: fix the document here and merge the fix, which publishes
  again.
- Every file the site reads must be a regular file committed as it is; a symbolic link, or a
  file that differs from its blob in `HEAD`, is refused. It reads the three files of each
  document (`<name>.md`, `metadata.yaml` and `<name>.pdf`) and five shared assets: four under
  `assets/fonts/geist/` (`Geist-Regular.woff2`, `Geist-SemiBold.woff2`, `LICENSE.txt` and
  `OFL.txt`) and `assets/logos/telcoin-network-light.svg`. Renaming or removing one of the five
  fails every Publish run until `build-site.sh` in tn-partner-site is changed to match. The
  logo is pinned: `build-site.sh` holds the SHA-256 of `telcoin-network-light.svg` in
  `LOGO_SHA256`, so a changed logo is refused until someone reviews it and updates the
  constant in tn-partner-site. A new document or a renamed directory needs a matching change
  in tn-partner-site once the change here has merged; "Add or rename a document" in its
  README lists the places. A short link, once sent to partners, is never renamed or removed.
- Reference toolchain: pandoc 3.12.1, WeasyPrint 70.0 and poppler 26.10.0 from Homebrew
  (`brew install pandoc weasyprint poppler`). poppler provides `pdftotext` for the checks on
  the PDF text and is optional. The `tn-pdf-tools` container is a locally built Debian 12
  image with pandoc 3.8.3 and WeasyPrint 70.0; no Dockerfile for it is committed. The script
  checks for pandoc 3.8+ and WeasyPrint 61+.
- What moves a PDF's bytes is the text stack under WeasyPrint, not pandoc. On Ubuntu 26.04
  (Pango 1.57.0, HarfBuzz 12.3.2) with pandoc 3.14 and WeasyPrint 70.0, the sources of guide
  1.12 and one-pagers 1.2 build to the committed PDFs byte for byte, and guide 1.13 and
  one-pagers 1.3 were built there: `ubuntu:26.04` with `python3-venv`, `poppler-utils`,
  `libpango-1.0-0`, `libpangoft2-1.0-0`, `libharfbuzz0b` and `libharfbuzz-subset0` from apt,
  `weasyprint==70.0` from pip in a venv, and the static `pandoc` binary of the
  `pandoc/minimal:3.14` image. The Debian 12 container (Pango 1.50.12, HarfBuzz 6.0.0) lays
  the same text out with some lines broken earlier, with pandoc 3.8.3 and with 3.14 alike, so
  do not commit a PDF built there. A build that only differs by toolchain is kept out by the
  script ("no source changed since"); `--force` replaces the committed PDF.
- Nothing under `docs/partner/` or `tools/` is updater-tracked or carries a `.sha256`
  sidecar.

## Vendored files

Some files are **vendored from `deploy-networks-common`** (the repository `adiri-genesis`
checks out as its `common/` submodule) and kept in sync by hand:

- `lib/wgvpn/*` — the WireGuard node bootstrap and hub coordinates
- `observability/config.alloy`
- the maintainer SSH public keys under `lib/wgvpn/peers/ssh/`

Before editing any of these, read the **"Sync note (vendored files)"** section in
`docs/testnet-addons.md`. It records what each file mirrors upstream, which parts must
stay byte-identical, and how to re-vendor without drifting.

The release keys `lib/release-keys/*.asc` come from the git submodule `vendor/tn-release-signing`
(`github.com/Telcoin-Association/tn-release-signing`, the maintainers' key allowlist): they are
byte-for-byte copies of its `keys/*.asc` at the commit the tree records, the same names and the
same bytes. The submodule is only their source. GitHub's tag archive, which `install.sh`
downloads, never holds a submodule's files, and the updater installs what `MANIFEST` lists, so
the keys ship as ordinary files, with their `SCRIPTS` rows, sidecars and the `install.sh` key
block as before. `tools/check-release-keys.sh` fails when the copies drift: it reads the
gitlink from the index and the keys from the submodule's object store at that commit, never
from its checkout. The "checksum freshness" CI job checks the submodule out and runs it, and
`tools/tests/release_keys_test.sh` tests it. To add, remove or rotate a key, the change lands
in tn-release-signing first; then move the pointer, copy the files and run the check, as
`lib/release-keys/README` ("Adding or removing a key") shows. The path is `vendor/`, not the
`release/` of tn-release-signing's own docs: the root file `RELEASE` and a `release/` directory
are one name on a case-insensitive filesystem (macOS). Nothing globs `vendor/` as shipped
content: the `*.sh` sweeps run `git ls-files`, which does not enter a submodule, and the tests
that copy the tree skip it.

`lib/wgvpn/peers/ssh/KEYS` has no upstream copy yet, so nothing keeps it in sync for you.
setup-vpn installs only the `.pub` files `KEYS` lists, each with a matching fingerprint: when a
maintainer key is mirrored in, add its `KEYS` line by hand in the same commit (the Sync note
shows the command), and keep both files in `TESTNET_ADDONS_BUNDLE`.

## Self-update and integrity contract

Operators install and update the scripts from signed releases only. A release is a
`scripts-vX.Y.Z` tag on a commit of main. That commit carries `MANIFEST` and `MANIFEST.asc` at
the repository root, and `RELEASE` on main (one line, `<tag> <date>`) names the current tag.
`scripts-v2.1.0` is the first signed release (serial 1); `scripts-v2.0.0` was never tagged.

- `MANIFEST` holds `format=1`, `release=<tag>`, `serial=<n>`, `min_updater=<version>`,
  `date=YYYY-MM-DD` and `expires=YYYY-MM-DD`, then one `sha256  <hash>  <path>` line per file.
  `date=` and `expires=` are optional, each at most once, and must be real calendar dates in
  that form with ASCII digits; a repeated, empty or malformed one makes the updater refuse the
  manifest and the installer refuse the release. Updaters and installers of 2.0.0 ignore both
  keys (unknown header keys are ignored), so a manifest with them needs no `min_updater` bump.
  `tools/release-scripts.sh` builds it from the
  `SCRIPTS`, `UI_BUNDLE` and `TESTNET_ADDONS_BUNDLE` arrays in `update-scripts.sh`, plus
  `install.sh` and `open-ui.sh`. The release keys `lib/release-keys/*.asc` are `SCRIPTS` rows
  like any other file (copies of `keys/` in the `vendor/tn-release-signing` submodule; see
  "Vendored files"). The three arrays stay the single source of truth for what operators
  receive.
- `MANIFEST.asc` holds detached OpenPGP signatures over `MANIFEST`, one armored block per
  signer, by the maintainer release keys in `lib/release-keys/*.asc`: the same keys, and the
  same `gpgv` status policy (`_tn_gpg_status_verdict`), that the scripts trust for
  telcoin-network releases. The first signer runs
  `gpg --armor --detach-sign --local-user <FPR>! --output MANIFEST.asc MANIFEST`; a further
  signer appends with `--output - MANIFEST >> MANIFEST.asc`. Hosts run
  `gpgv --status-fd 1 --keyring <keyring> MANIFEST.asc MANIFEST` with a keyring made from
  `lib/release-keys/*.asc` alone: the keyring is the allowlist, and there is no separate allow
  file. A release is accepted when at least `TN_SIG_THRESHOLD` (1) distinct primary keys made a
  `GOODSIG` followed by a `VALIDSIG` (whose last field is the primary fingerprint). Any
  `BADSIG`, `EXPKEYSIG`, `REVKEYSIG` or `EXPSIG`, or an `ERRSIG` with a code other than 9,
  refuses. `ERRSIG` code 9 or `NO_PUBKEY` (a key that is not in `lib/release-keys`) counts for
  nothing, refuses nothing and is named in a warning. `TN_SIG_THRESHOLD` is the hook for a
  2-of-N signing policy (#40).
- The RELEASE SIGNATURES block (`TN_SIG_FILE`, `TN_SIG_THRESHOLD`, `TN_KEYS_DIR`,
  `tn_dearmor_keys`, `tn_sig_verdict`, `tn_verify_manifest`, `tn_sig_reason`) is the same text
  in `update-scripts.sh`, `install.sh` and `tools/release-scripts.sh`;
  `tools/tests/release_scripts_test.sh` checks that the three copies match. None of them sources
  `lib/common.sh`, because each runs where `lib/` may not exist yet. `tn_dearmor_keys` makes the
  binary keyring in shell (awk and `base64`, with the armor headers, the CRC line and the END
  line dropped), so the updater and the installer need `gpgv` (apt `gpgv`, brew `gnupg`) and
  never `gpg`.
- Invariant: every verifier takes its verdict from the gpg or `gpgv` status lines, never from
  the exit status: `update-scripts.sh`, `install.sh` and `tools/release-scripts.sh` through
  `tn_sig_verdict`, `tools/cut-release.sh` for a tag's signature (`git verify-tag --raw`), and
  `lib/common.sh` for node releases and source tags. `gpgv` 2.4.8 exits 0 on `EXPKEYSIG` and
  `REVKEYSIG`, so a check of the exit status would accept a release signed by an expired or
  revoked key. Keep the `|| true` after the `gpgv` call and the verdict on the parser in every
  copy.
- Key files use LF line endings and end with a newline, as `gpg --armor --export` writes them.
  `release-scripts.sh` (prepare and `--check`) refuses a key file with CR ("<file> has CR line
  endings: write it with LF line endings (as gpg --armor --export does)"), one without a final
  newline ("<file> does not end with a newline: export the key again with gpg --armor --export
  <fingerprint> > <file> (install.sh embeds the key files one after the other)") and, where gpg
  is installed, a key file gpg reads no primary key from ("gpg reads no primary key from
  <file>: export the key again with gpg --armor --export <fingerprint>"), so none of them can
  ship. The updater's dearmor and the
  installer's splitter of its embedded keys read CRLF too.
- `install.sh` carries every key file, sorted by name, in its `TN_RELEASE_KEYS` heredoc, which
  `release-scripts.sh` writes in the release commit. That embedded set is the installer's trust
  root: it verifies `MANIFEST.asc` with it, then installs only files that match the signed
  `MANIFEST`, the release's own `lib/release-keys/*.asc` among them, so a release may add a key.
- `serial` rises with every release. The updater refuses a serial lower than the installed
  one, and the same serial with a different manifest; from 2.2.2 it warns when there is no
  installed `MANIFEST` to compare with. `install.sh` applies the same rule after it verifies a
  release, refuses an installed record without a readable serial too, and with `--allow-older`
  (or `TN_ALLOW_OLDER=1`) installs with a warning instead. `min_updater` is the oldest
  `update-scripts.sh` that can install the release (`--min-updater`; by default the previous
  release's value, and never above the tree's own `SCRIPT_VERSION`). A host whose updater and
  the release's copy of it are both older is told to rerun the installer one-liner.
- `update-scripts.sh` reads `RELEASE`, fetches `MANIFEST` and `MANIFEST.asc` from that tag and
  verifies them, then downloads every changed file from the tag into a staging dir
  (`$SCRIPT_DIR/.tn-update.XXXXXX`) and checks each one against its MANIFEST hash, its
  `.sha256` sidecar when one is published, and `bash -n`. Only when every file passes does it
  install them, all together. It removes files the release no longer lists and writes
  `MANIFEST` and `MANIFEST.asc` last, as the record of the installed release, and only after
  every move and removal succeeded: after a failed one the old record stays ("The release record
  was not updated: run the updater again.") and the next run records the new release. A refusal
  or a failure before the install pass leaves the tree as it was. The updater takes no lock, and it no longer redeploys the
  Node Manager UI: it prints `sudo bash ui/install-ui.sh --update` for the operator to run.
- When the release lists a different `update-scripts.sh`, the running updater stages and
  verifies the whole release first, then runs the release's copy from the staging dir with
  `TN_UPDATER_RELAUNCHED=1`. That copy sees that it runs from a `.tn-update.*` dir, adopts the
  staging dir and installs everything, itself included, in one pass. Every future
  `update-scripts.sh` must keep that detection; without it the relaunched copy would treat the
  staging dir as the install. `tools/tests/updater_manifest_test.sh` checks it.
- The one-time bootstrap: hosts on update-scripts 1.1.72 or older know nothing of manifests.
  They fetch each tracked file from main and check it against its `<file>.sha256` sidecar, so
  their next run installs the current `update-scripts.sh` that way (unsigned, hashes from
  main), and every update after that is a signed manifest. The first signed run on a tree with
  neither `lib/release-keys/*.asc` nor an installed `MANIFEST` warns "First signed release on
  this host: fetching the release keys through their published checksums (one time only).",
  takes the key files the not yet verified `MANIFEST` lists, each through its `.sha256`
  sidecar on the tag (which must exist and match), verifies `MANIFEST.asc` with them, and
  requires their hashes to be the lines of the verified `MANIFEST`. That is trust on first use,
  by design; hosts that already carry `lib/release-keys/grantkee.asc` (shipped for node
  releases) never bootstrap. From then on a new key set arrives only inside a manifest that
  verifies against the installed keys. That is why the sidecars stay: `tools/gen-checksums.sh`
  still writes them from the three arrays, the `checksums` CI job fails on a stale or missing
  one, and `release-scripts.sh` requires a fresh sidecar for every array file, the key files
  included.
- Hosts whose updater is the SSH-signature flow of main before `scripts-v2.1.0`
  (update-scripts 2.0.0, never tagged, but on hosts that cloned main) refuse the
  OpenPGP-signed release with "Release scripts-v2.1.0 has no MANIFEST.sig; nothing was
  changed." and need the installer once
  (`curl --proto '=https' --tlsv1.2 -fsSL https://install.telcoin.network | bash -s -- --yes`).
  The retired `lib/allowed_signers` stays on such a host, unused: the updater removes only
  files an installed `MANIFEST` lists.
- Expiry: a release has expired from the day `expires=` names (UTC). It is a reminder that a
  newer signed release is due, not a revocation: nothing refuses an expired release. The
  updater warns on every update run ("Script release <tag> expired on <date>; a newer signed
  release is overdue.") and installs as usual; `install.sh` warns the same way before it
  installs; check-node's "Checking the script release..." block reports the installed record
  (tag, serial, release date, expiry) and never counts an issue.
  `bash update-scripts.sh --check` reports the installed and the newest release without
  installing anything, needing root or asking anything: exit 0 when the installed release is
  the newest and neither has expired, 1 when an update is pending or either release has
  expired, 2 when no signed release is installed, the installed record or the newest release
  cannot be verified or fetched, or the updater would refuse the newest one (2 wins over 1).
- Rotating a signing key: updaters verify a new release against the keys they already have
  (`lib/release-keys/*.asc` on the host), `install.sh` against its embedded keys, and
  `release-scripts.sh --check` against the tree's `lib/release-keys`. A release that adds,
  removes or replaces a key must therefore be signed by a key that is in both the old and the
  new set. `scripts-v2.2.0` has none: it replaces grantkee's RSA key
  (`4E36D35A4AB61B589861D01AC7173F2377CA7573`, the only key of `scripts-v2.1.0`, removed from
  tn-release-signing) with the ed25519 keys of grantkee, MavenRain and sstanfield. The RSA key
  no longer signs, so a host on 2.1.0 refuses 2.2.0 ("The release manifest is not signed by a
  Telcoin release key (no release key in lib/release-keys made a good signature); nothing was
  changed.", with no remedy named) and re-runs the installer, whose embedded keys are the new
  ones. With three keys held on separate YubiKeys, losing one no longer strands hosts: a
  release signed by another key of the installed set verifies.
- The reinstall hint: from `scripts-v2.2.0`, `verify_manifest` in `update-scripts.sh` follows
  that "not signed by a Telcoin release key" error with `reinstall_hint` (the installer
  one-liner) when the verdict is `NOSIG` or `EXPKEYSIG`, the two cases where the installer's
  embedded keys can differ from the host's. It prints no hint for `REVKEYSIG`: a host holds a
  revoked copy of a key only because a signed release shipped it, so a release signed by that
  key is a mistake or a compromised key in use, and the installer verifies the same release with
  the same key and refuses it too. None for `BADSIG` (a changed file, not a key problem),
  `EXPSIG` or `ERRSIG` either, and none when the keys are the ones the one-time key bootstrap
  fetched (`nohint`): those are the release's own keys, which its installer embeds too. A run
  never prints the hint twice, the `--check` paths that print it themselves included. Keep it
  that way: the hint cannot reach a 2.1.0 host, but it makes the next key change explain itself.
  When `TN_SIG_THRESHOLD` rises above 1, a `THRESHOLD` verdict on a release co-signed by a key
  the host lacks is a key-set problem too, and joins the hint's verdicts then.
- Key expiry: the release keys' primaries expire on 2028-11-16 (grantkee,
  `95A38484E1CBD31D773F6AF928FD56AD2F9FAE47`), 2028-11-10 (MavenRain,
  `32F886ADE9C3A88218E4B67CA0A69159FC76DBFD`) and 2028-11-19 (sstanfield,
  `9D72ECBEE3AA983FA8671DA511423DE08DDE052C`). From a key's expiry date `gpgv` reports
  `EXPKEYSIG` for it on a host whose installed copy is the old one, and that host refuses
  every later release that key signed, script or node. Only a release that verifies against
  the installed copy can renew it, so the extended key (re-exported with the new expiry into
  tn-release-signing) must ship in a script release signed before that date. A host that has
  not installed that release by then re-runs the installer, whose embedded keys are the
  extended ones.

To cut a release, use `tools/cut-release.sh` from a clean clone of the repository: untracked
files count as uncommitted changes, as for `release-scripts.sh` prepare. Every step prints its
command and asks `[Enter] run / s skip / q quit` (`--yes` runs every step without asking). The
three checks (prep step 6, tag steps 2 and 4) ask `[Enter] run / q quit` and cannot be skipped,
because the steps after them push, tag or publish what they check. A step whose result is
already there is reported as "already done" and passed over, so running
the same command again carries on where a run stopped. The tool never sets `commit.gpgsign` or
`user.signingkey`: the commit and the tag name the key with `-S` and `--local-user`.
`TN_CUT_POLL_SECONDS` (default 30) and `TN_CUT_POLL_TRIES` (default 120) pace its waits.

1. `bash tools/cut-release.sh prep scripts-vX.Y.Z [--serial N] [--key FPR] [--sig-from FILE] [--yes]`
   opens the release pull request. It fetches origin; checks the signing key (`--key`, else
   `git config user.signingkey`, else the one key in `lib/release-keys/`; with three keys there,
   it refuses until `--key` or `user.signingkey` names one) before it creates or
   enters any branch: the key must be the primary key of a `lib/release-keys/*.asc` file of
   the branch to be (`origin/main` for a new one), else it refuses ("... is not a primary key of
   lib/release-keys/*.asc on origin/main") and creates nothing; creates
   `release/scripts-vX.Y.Z` from `origin/main`, or switches to it; checks that the card answers
   (`gpg --card-status`); prepares the release with
   `bash tools/release-scripts.sh [--serial N] scripts-vX.Y.Z` (when `release/TAG` already holds
   a `MANIFEST` for the tag with another serial than `--serial N`, step 4 refuses and names both
   serials: rerun with the prepared serial, or delete the branch with the commands it prints,
   `rm -f MANIFEST MANIFEST.asc RELEASE && git checkout -f main && git branch -D release/TAG`
   and, when origin has the branch too, `git push origin --delete release/TAG`); signs
   `MANIFEST` with
   `gpg --armor --detach-sign --local-user <FPR>! --output MANIFEST.asc MANIFEST`; runs
   `bash tools/release-scripts.sh --check --require-sig --tag scripts-vX.Y.Z`; stages and
   commits `MANIFEST`, `MANIFEST.asc`, `RELEASE` and `install.sh` in one prompt
   (`git add ... && git commit -S<FPR>! -F ...`, message `release: scripts-vX.Y.Z`); pushes the
   branch; and opens the pull request with `gh pr create --base main`.
   - The signing key is the maintainer's YubiKey. When the tool runs on a remote host, the card
     answers through a gpg-agent forwarded from the maintainer's client. When no card answers,
     the sign step prints the gpg command and waits until `MANIFEST.asc` appears: sign
     `MANIFEST` on the machine with the key and copy the file in. `--sig-from FILE` copies a
     signature made elsewhere and skips the card check with a warning; the commit is still
     signed with `-S`, so the key must answer for that step.
   - The prepare step (`release-scripts.sh`, which never signs) takes `--serial N` (required
     for the first release), `--min-updater X.Y.Z`, `--date YYYY-MM-DD` (default today, UTC,
     written to `RELEASE` and to `MANIFEST` `date=`) and `--expires DAYS` (`expires=` is the
     date plus DAYS, default 90, 1 to 3650). It needs at least one `lib/release-keys/*.asc`,
     each an armored public key and a row of an updater array. It writes `MANIFEST`, `RELEASE`
     and the tag and the `TN_RELEASE_KEYS` block in `install.sh`, removes the previous
     `MANIFEST.asc`, prints the release and expiry dates and the signing command for each key,
     and warns when the expiry is on or before today. `--check` prints the release date and
     expiry, fails when `RELEASE` and `MANIFEST` disagree on the date, `expires=` is not after
     `date=`, or the keys embedded in `install.sh` differ from `lib/release-keys/*.asc`, and
     only warns about an expired release unless `--require-fresh` is given (the "release
     manifest" CI job does not pass it; both publish workflows do).
2. The "release manifest" CI job runs `release-scripts.sh --check --require-sig` on the release
   pull request. Merge it with a merge commit, so the signed release commit stays on main as
   it was made.
3. Right after the merge, `bash tools/cut-release.sh tag scripts-vX.Y.Z [--key FPR] [--yes]`
   tags it. Right after the fetch it prints the commit `origin/main` names ("origin/main is
   <sha>: steps 2 to 5 check, tag and push this commit"), and works on that commit only. It
   checks that the commit carries the release (its `MANIFEST` names the tag; its `MANIFEST` and
   `MANIFEST.asc` are those of origin's `release/TAG` as fetched, or of the local branch when
   origin has none, and are not compared when neither exists; and `--check --require-sig --tag`
   passes in a clean temporary worktree of it, which an interrupted run removes); makes the
   signed tag (`git tag -s --local-user=<FPR>! -m TAG TAG <sha>`), refusing with nothing tagged
   when `origin/main` has moved since step 1; checks it with `git verify-tag --raw`, whose
   status lines must show a good signature (`GOODSIG` then `VALIDSIG`) by a key of
   `lib/release-keys/*.asc` at that commit and no `BADSIG`, `EXPKEYSIG`, `REVKEYSIG`, `EXPSIG` or
   `ERRSIG` (an existing tag passes only this way too; it refuses with "<TAG> carries no good
   signature by a key of lib/release-keys/*.asc on origin/main <sha>" and reports "<TAG> is
   signed by release key <FPR>" when it passes); pushes it, and the pushed tag must name that
   commit; waits for the tag's `ci.yml` and `publish-installer.yml` runs and prints their
   conclusions; and checks that `https://install.telcoin.network` names the
   tag in its `TN_SCRIPTS_TAG` line. `RELEASE` on main names the tag from the merge on, and
   until the tag exists every updater that reads it fails to fetch the release, including the
   first signed run on a host that has just bootstrapped.
4. The tag push runs `publish-installer.yml`. Its build job checks that the tag is on main,
   that `tools/check-release-tag.sh TAG` passes (it builds a private keyring from
   `lib/release-keys/*.asc` and runs `git verify-tag --raw`, so a release key must have
   signed the tag) and that `release-scripts.sh --check --tag TAG --require-fresh` passes, so
   an expired release is refused. `tools/assemble-site.sh` then reads the `MANIFEST` the live
   site serves and refuses a serial lower than the live one, or equal to it with a different
   manifest; a re-run of the same release passes, and when the site has no `MANIFEST` yet it
   reads the tag from the live `install.sh` and takes that tag's serial from git. The job
   publishes the site to GitHub Pages as `https://install.telcoin.network`: `/` and
   `/install.sh` are the tag's installer, `/MANIFEST` and `/MANIFEST.asc` its release record,
   and `/<tag>/install.sh`, `/<tag>/MANIFEST` and `/<tag>/MANIFEST.asc` are there for the
   published release and every earlier signed release on main, so each release keeps a
   stable installer URL. The `github-pages` environment must allow `scripts-v*` tags.
   `install.sh` is pinned to its tag and carries the release keys; a copy without a tag
   refuses ("names no release"). The same tag runs `publish-aws-templates.yml`, which makes
   the same two checks before cfn-lint and never overwrites a published template (the
   ta-aws-infra contract above).
5. `bash tools/cut-release.sh status` prints what exists for the newest `release/*` branch and
   `scripts-v*` tag: the branch and its commit, the `MANIFEST` serial, whether `MANIFEST.asc`
   verifies, which release key signed the tag (a key of `lib/release-keys` at the tag) and the
   tag's CI runs.

The first ceremony: after PR #59 merges, run `bash tools/cut-release.sh prep scripts-v2.1.0
--serial 1`, merge the release pull request with a merge commit, then run
`bash tools/cut-release.sh tag scripts-v2.1.0`.

So after you edit any tracked file:

1. Bump its version constant (`SCRIPT_VERSION`, `COMMON_VERSION`, `UI_VERSION`, etc.). The
   updater shows these versions to operators, and the changelog names them.
2. Run `bash tools/gen-checksums.sh` and commit the refreshed `*.sha256` sidecars.
3. Record the change in the Changelog section of `README.md` and in the release note under
   `CHANGELOG/`.
4. Keep it bash 3.2 / Ubuntu safe: indexed arrays only — no `declare -A`, no
   `${var,,}`, no `mapfile`/`readarray`, no `&>>`. Run
   `/bin/bash tools/check-bash32.sh <file>` and the fixture tests before you commit.

`MANIFEST` on main stays the previous release's until the next release is cut; CI compares it
with the tree only on a release change or a release tag.

Between releases `main` runs ahead of the release, and hosts keep installing the tag `RELEASE`
names: from `main` the updater reads only `RELEASE` and a HEAD probe of `README.md`, and
everything else from the tag. A change merged after a tag goes into the pending note
`CHANGELOG/scripts-v<next>.md` (titled "not released yet"), never into the note of a release
that is already cut, and bumps each touched file's version above the released one. Its README
changelog entries sit under the "Not released yet" marker at the top of the Changelog, and
`OPERATOR.md` carries the same marker below its introduction, with what differs on the released
scripts. Each marker follows a `<!-- release: remove ... -->` comment. The release change
removes the three (`grep -rn 'release: remove' README.md OPERATOR.md CHANGELOG`), dates the note
and updates the partner guide, which is published from `main` and so describes released
scripts only. While a change is unreleased, do not touch `RELEASE`, `MANIFEST`, `MANIFEST.asc`
or `install.sh`.

`AGENTS.md` itself is intentionally untracked (docs are not shipped to nodes), so it
has no sidecar and is absent from the updater arrays. Keep it that way.
The same holds for the other docs and the maintainer tooling: `OPERATOR.md`,
`CHANGELOG.md`, `CHANGELOG/`, `README.md`, `docs/` (the partner documents and their build
inputs included), `.github/`, `tools/` (the lints, `gen-checksums.sh`,
`release-scripts.sh` and `tools/tests/` included) and the Node Manager UI's tests and dev
runner (`ui/tests/`, `ui/dev/`, `ui/test_*.py`) are documentation or maintainer tooling, are
not updater-tracked, carry no `.sha256` sidecar, and must never be added to the updater
arrays. `RELEASE`, `MANIFEST` and `MANIFEST.asc` are release metadata, not tracked files: the
updater reads them from the tag and keeps the installed `MANIFEST` and `MANIFEST.asc` as its
record.
`README.md` must stay at the repo root, because `update-scripts.sh` HEAD-probes it as its
connectivity check. `tasks/` is a maintainer's local working directory: `.gitignore` lists
`/tasks/`, and nothing in it is ever committed.

## Scripts and an older library

The scripts and `lib/common.sh` ship together, but a host can still end up with a script newer
than its library (a file copied by hand, or an older updater that installed some files and not
others). The entry scripts refuse to run against a library that lacks a helper they call:
setup-node, update-node, edit-config, prepare-stake and migrate-node-naming check their list
with `declare -F` before anything else and stop with one message naming `update-scripts.sh`
(in a `--json` run, as the `done` event). check-node degrades instead: a check whose helpers
are missing is skipped, and one warning at the end names every skipped check
(`cn_report_skipped`). The add-on scripts do the same as the entry scripts through their own
`*_require_lib` (`caddy_require_lib`, `fw_require_lib`, `vpn_require_lib`,
`addons_require_lib`, `alerts_require_lib`), which exit 2 with one message. When a script
starts calling a library helper it did not call before, add the helper to that script's list.

## Lints

The bash 3.2 lint, `tools/check-bash32.sh`, finds bash 4+ syntax that `bash -n` under 3.2
accepts but 3.2 cannot run, because it fails only when the line executes. CI runs it on every
`*.sh` under `/bin/bash` on the macOS runner and under bash on the Ubuntu runner. It flags
`declare`, `typeset` or `local` with `-A`, `-g`, `-n`, `-l` or `-u`, case modification such as
`${v,,}` and `${v^^}`, `mapfile`, `readarray` and `coproc`, `&>>`, `|&`, `[[ -v` and `wait -n`,
negative subscripts and substring lengths, `exec {fd}>`, `${v@Q}` and the other `@`
transformations, `printf` with `%(...)T`, and the `;;&` and `;&` case terminators, inside
one-line `case` arms too. A line containing `# bash32-ok` is never reported; put the reason
after the marker. Neither the lint nor `bash -n` under 3.2 sees one more 3.2 failure: a `case`
pattern's `)` inside `$( )` is a syntax error when the line runs. Put such a `case` in a
function, or write the pattern as `(pat)`.

The perl interpolation lint, `tools/check-perl-interp.sh FILE...`, flags a perl program that
expands a shell variable, which perl would then parse as code (the `@` of an image pinned by
digest reads as a perl array). It reports a double-quoted `-e` or `-E` program (also inside a
cluster such as `-pe` or `-i.bak -pe`) that holds a `$name`, `${...}`, `$(...)` or backtick;
an unquoted heredoc or here-string program; a `-M`, `-m`, `-d:` or `-I` value taken from a
variable; and a program it cannot see, such as perl reading its program from a pipe, a process
substitution or `/dev/stdin`. Pass values as data instead (`$ENV{NAME}`, `@ARGV`, or `-s`
switches after `--`) and keep the program in single quotes. A perl command with
`# perl-interp-ok REASON` on one of its lines is not reported. Its blind spots, which review
has to cover: perl in a string run by `bash -c`, `sh -c`, `eval` or `ssh`; an argv array built
in a variable; a program passed through `"$@"`; perl reached through a variable
(`"$PERL" -e`); a stdin program behind a wrapper given options (`sudo -u u perl`,
`env -i perl`); and perl written into a generated script. A file whose quoting it cannot
follow to the end is an error (exit 2). No shipped script runs perl today.

The root-write pipe lint, `tools/tests/root_write_pipe_test.sh`, scans the shipped scripts
(the repo root and `lib/`, without the vendored `lib/wgvpn/`) for a pipe into
`tn_write_root_file`, `write_pending_state` or `_tn_meta_write`, on one line or across a line
that ends or starts with `|`. The rule is in "Ownership: root owns the install".

The passphrase-print lint, `tools/tests/passphrase_print_test.sh`, flags any `echo` or
`printf` whose arguments expand `TN_BLS_PASSPHRASE`, `TN_SETUP_PASS`, `TN_KEYTOOL_PASS` or
`TN_CRED_PASS`, in every tracked `*.sh` outside `tools/tests/`. It lets through output piped
straight into a consuming command's standard input (unless that command is `tee`, `cat`,
`logger`, `echo`, `printf` or `xargs`), comment lines, and a line marked
`# passphrase-stdin-ok REASON` (REASON not empty) whose code is a single `printf '%s'` or
`printf '%s\n'` of the bare variable to standard output, with no redirection other than
`2>/dev/null`, no command substitution and no second passphrase expansion. The marker is for
a feed function whose output the caller pipes into the consumer, such as `_tn_feed_pass`.
Redirection to a file or to stderr is always flagged.

The network-hits lint, `tools/check-network-hits.sh [--list] [ROOT]`, reports every line that
names the testnet (`adiri` in any case) or a hub or monitor address of
`lib/testnet-addons.env` (the obs hub host, the WireGuard hub address without its port, the
Kuma monitor address without its prefix; read as text, never sourced) without a reason why it
is safe on mainnet. It scans `lib/*.sh` (not `lib/wgvpn/`), the root `*.sh`, `ui/server.py`,
`ui/telcoin-ui-helper.sh`, `ui/install-ui.sh`, `ui/static/index.html` and
`observability/config.alloy`; docs, tests, `tools/` and `common/` are out of scope. ROOT
defaults to the repository the tool lives in. A hit passes when its line carries the marker,
or when the line right above it is nothing but the marker comment:

```
# network-gated: <reason>          shell, Python
// network-gated: <reason>         JavaScript, Alloy
<!-- network-gated: <reason> -->   HTML outside scripts
```

The reason must hold a letter or a digit. A trailing marker covers its own line only. Some
places cannot hold a marker. Inside a JavaScript template literal an HTML marker becomes part
of the page and `//` is plain text, so move the testnet text into a constant below a `//`
marker line. Inside a heredoc the marker is written into the file the heredoc makes, so
reword the line to name no testnet. Inside a Python docstring the marker is docstring text,
so put the name on the docstring's first line and the marker comment between `def` and the
docstring. In the `--help` header of setup-node, edit-config and update-node a marker line is
fine: their help printers leave `# network-gated:` lines out. Exit status: 0 clean (a summary
on stderr), 1 unannotated hits (one `FILE:LINE: <line>` each on stdout), 2 for a usage error,
a missing or unreadable scanned file, or a `testnet-addons.env` value it cannot read.
`--list` prints every hit with its reason. `tools/tests/network_hits_test.sh` tests the lint
and runs it over the tree.

The two lints under `tools/tests/` run with the fixture tests. The CI job `hardening-lint`
runs the passphrase-print lint, the perl lint on every tracked `*.sh` and the network-hits
lint.

## CI

`.github/workflows/ci.yml` runs on pushes to main, on `scripts-v*` tags and on pull requests.
Every action is pinned to a full commit SHA with its tag in a comment, the workflow token gets
no permissions by default (`permissions: {}`) and each job asks for `contents: read`; checkouts set
`persist-credentials: false`. `tools/tests/ci_pins_test.sh` checks these rules, and also that the hardening lints job
runs the passphrase-print, perl and network-hits lints; the fixture jobs run
`tools/tests/run.sh` (the macOS one under `/bin/bash`, the Linux bash 3.2 one in the
digest-pinned `bash:3.2` image and the root one in the digest-pinned `ubuntu:24.04` image, both
docker jobs with `-e GITHUB_ACTIONS`); the macOS fixture job carries `if: github.event_name !=
'pull_request'`; the shellcheck job scopes its files with `tools/ci-scope.sh`; those four
Linux jobs (shellcheck and the three Linux fixture jobs) check out with `fetch-depth: 0`; every
job of `ci.yml` sets `timeout-minutes`; the release manifest job runs
`tools/pin-p2p-allow.sh --check` and `publish-installer.yml` runs it too; the workflow cancels
superseded pull request runs only; the checksum job runs
`tools/gen-checksums.sh`, checks out the submodule and runs `tools/check-release-keys.sh`;
the partner documents job checks out with `fetch-depth: 0` too and runs
`tools/check-partner-docs.sh` against the first parent of a pull request's merge commit; the UI job installs the test requirements by hash and runs pytest;
the UI and macOS jobs run the three UI shell tests; the hardening lints and UI jobs have no
`if [ -f` fallback and the UI job no unittest fallback; no required job, and no step of one,
carries an `if:` or a `continue-on-error` (other than `false`); no run line in a required job ends with
`|| true`, `|| :` or `|| exit 0`; `publish-installer.yml` writes no `.nojekyll`; and, for
`publish-partner-site.yml`, one line of one workflow names the app's private key and one the
`partner-site` environment, the `publish` job carries the `refs/heads/main` guard and no other
`if:` or `continue-on-error` than the `if: failure()` of its last step, its one app-token step
has exactly the five inputs of the paragraph below, and the job makes one `gh api` call, the
dispatch with `ref=main`, and runs `tools/check-partner-site.sh --wait` (those two `run:`
lines and the lines of the `partner-docs` job that choose the base and run the tool are
matched whole, so a comment or a longer command cannot stand in). A
skipped required check counts as passed on GitHub, and `continue-on-error` turns a failure
into a pass. The jobs:

- `parse-linux` ("bash -n (Linux)"): `bash -n` on every tracked `*.sh`, then
  `tools/check-bash32.sh` under Ubuntu's bash (with mawk).
- `parse-macos` ("bash -n and bash-3.2 lint (macOS bash 3.2)"): the same two checks under
  macOS `/bin/bash` 3.2 (with BSD awk), then `ui/tests/helper_test.sh`,
  `ui/tests/install_ui_test.sh` and `ui/tests/open_ui_test.sh` under `/bin/bash` 3.2.
- `shellcheck` ("shellcheck"): one `shellcheck -x --severity=warning --format=gcc` pass,
  4 processes of 16 files through `xargs -P`. Errors block; warnings are advisory (the step
  prints them and fails only on ` error: ` lines). On a pull request the files are the
  changed `*.sh` plus every script whose `source` line or `# shellcheck source=` directive
  names one of them (`tools/ci-scope.sh --base BASE scripts`); on main, on tags and nightly
  every tracked `*.sh`.
- `fixture-tests` ("fixture tests (Linux bash 5)"): `bash tools/tests/run.sh` under bash 5,
  `tools/tests/network_hits_test.sh` included. The step exits 0 at once when
  `tools/ci-scope.sh --base BASE kind` prints `docs-only` (every changed path is a root
  `*.md`, `CHANGELOG/`, `LICENSE*`, `.gitignore` or `.github/CODEOWNERS`; a renamed file counts
  under its old name too). A change to `.gitattributes` runs the suite: the tag archive the
  installer takes applies it.
- `fixture-tests-bash32` ("fixture tests (Linux bash 3.2)"): the same suite and docs-only
  exit in the digest-pinned `bash:3.2` image (bash 3.2.57, BusyBox, no git or gpg: those
  tests skip). The bash 3.2 gate for pull requests.
- `fixture-tests-root` ("fixture tests (Ubuntu 24.04 root)"): the same suite and docs-only
  exit as root in the digest-pinned `ubuntu:24.04` image with nothing installed (GNU
  coreutils, `useradd`, `flock`, `setpriv`; no git, gpg or python3: those tests skip and run
  in the bash 5 job). The checks that need root in a container run only here: the updater's
  backup and rollback, edit-config's backup and restore, the storage migration's backups and
  the naming migration. It is not one of the eight required checks below; `ci_pins_test.sh`
  guards its name.
- `fixture-tests-macos` ("fixture tests (macOS bash 3.2)"): the same suite under macOS
  `/bin/bash` 3.2 with the BSD userland, on pushes to main and tags, nightly (06:17 UTC)
  and by `workflow_dispatch`; not on pull requests and not a required check (its run took
  20 minutes).
- `hardening-lint` ("hardening lints"): the passphrase-print lint,
  `tools/check-perl-interp.sh` on every tracked `*.sh`, and `tools/check-network-hits.sh`
  (step "network hits").
- `manifest` ("release manifest"): on a `scripts-v*` tag, `release-scripts.sh --check --tag
  <tag>`; on a change that touches `MANIFEST`, `MANIFEST.asc` or `RELEASE`,
  `release-scripts.sh --check --require-sig`; otherwise nothing is compared. A second step runs
  `tools/check-gateway-pin.sh` on every `scripts-v*` tag and every push to main, and on a pull
  request that changes `lib/gateway.sh`, `lib/common.sh`, `lib/release-keys/`, the tool, `ci.yml`,
  `publish-installer.yml`, `MANIFEST`, `MANIFEST.asc` or `RELEASE`; with both pins empty it
  downloads nothing and passes, and for each pin that is set (testnet from `scripts-v2.2.0`, and
  mainnet from `scripts-v2.3.0`) it downloads that release's signed files and checks the pin
  against them. A third step runs `tools/pin-p2p-allow.sh --check` on every `scripts-v*` tag
  and every push to main, and on a pull request that changes `lib/common.sh`,
  `lib/release-keys/`, the tool, `ci.yml`, `publish-installer.yml`, `MANIFEST`, `MANIFEST.asc`
  or `RELEASE`: it downloads the pinned release's `SHA256SUMS` and `SHA256SUMS.asc`, verifies
  the signature against `lib/release-keys` and fails when `TN_P2P_ALLOW_TARBALL_SHA256` is not
  the hash they give the tarball (gpg, gpgv and curl; no gh, no token).
- `opentofu` ("opentofu static checks", not a required check): `bash tools/check-opentofu.sh`
  on pull requests and pushes to main, never on a tag (`if: github.ref_type != 'tag'`), since it
  fetches providers and rulesets from public registries and an outage there must not fail a
  release tag's run. It has `contents: read`, the pinned checkout with
  `persist-credentials: false` and no other `uses:`, and passes the job token to tflint only, for
  the ruleset download.
- `ui-tests` ("Node Manager UI tests"): on Python 3.10, installs `ui/requirements.txt` and
  `ui/tests/requirements-dev.txt` with `--require-hashes`, runs `python -m pytest -q ui` (there
  is no unittest fallback), then the three UI shell tests under bash 5. As the runner user,
  not root, `install_ui_test.sh` checks only that the installer refuses a non-root run; its
  ownership and mode cases need root (run them in `bash:3.2`, which runs as root).
- `checksums` ("checksum freshness"): checks out the submodule `vendor/tn-release-signing`,
  runs `tools/check-release-keys.sh` (the release keys are its `keys/*.asc`), then runs
  `tools/gen-checksums.sh` and fails on a stale, missing or uncommitted sidecar.
- `partner-docs` ("partner documents"): checks out with the full history (`fetch-depth: 0`),
  runs "Install pdftotext if missing", then `bash tools/check-partner-docs.sh --base "$base"`.
  On a pull request the base is `HEAD^1`: `HEAD` there is GitHub's merge of the base branch's
  tip and the pull request's head, so its first parent is the commit the change is judged
  against, and the step fails when `HEAD` is not such a merge. It does not take
  `github.event.pull_request.base.sha`, which can be older than that parent: a document `main`
  gained in between would be judged as part of the change. The base is empty on a push, a tag,
  the nightly run and a manual run, so only the first two rules run there (see "Partner
  documents"). It runs on every event and takes seconds, so it is not scoped through
  `tools/ci-scope.sh`, and it carries no `if:`, no `continue-on-error` and no `|| true`.

`.github/workflows/integration.yml` has two jobs with the same steps: `vm-assertions` ("Ubuntu
24.04 VM assertions") on an Ubuntu 24.04 runner and `vm-assertions-2604` ("Ubuntu 26.04 VM
assertions", not required) on an Ubuntu 26.04 runner. On the runner (a full VM with systemd),
each installs logrotate, ufw, openssh-server and nftables and runs every
`tools/tests/vm.d/P0-*.sh` assertion file as root with `TN_VM_TEST=1`. Only that glob runs: a
new assertion file needs the `P0-` prefix.

`.github/workflows/publish-installer.yml` runs on a `scripts-v*` tag (or by hand on one). Its
`build` job checks that the tag is on main, that `tools/check-release-tag.sh` finds a good
signature by a release key on it, that `release-scripts.sh --check --tag --require-fresh`
passes, that `tools/check-gateway-pin.sh` passes and that `tools/pin-p2p-allow.sh --check`
passes, then `tools/assemble-site.sh` checks the
serial against the live site (release step 4) and assembles the Pages site (`index.html`,
`install.sh`, `MANIFEST`, `MANIFEST.asc`, a `<tag>/` directory per signed release and
`CNAME`; no `.nojekyll`, since
`upload-pages-artifact` v4 and later drop dotfiles and artifact deploys never run Jekyll);
`deploy` publishes it to GitHub Pages.

`.github/workflows/publish-partner-site.yml` ("Publish partner site") starts the Publish
workflow of tn-partner-site (see "Partner documents"). It runs on a push to `main` that changes
`docs/partner/**` and by hand. Its one job, `publish` ("publish run.telcoin.network"), runs in
the GitHub environment `partner-site`, whose deployments are limited to `main` and which holds
the variable `PARTNER_SITE_APP_CLIENT_ID` and the secret `PARTNER_SITE_APP_PRIVATE_KEY`, and
carries `if: github.ref == 'refs/heads/main'`, so a manual run on another branch does nothing.
They are the client ID and private key of a GitHub App installed on tn-partner-site only, with
the single repository permission Actions: Read and write. `actions/create-github-app-token`
makes a token from them with `owner: Telcoin-Association`, `repositories: tn-partner-site` and
`permission-actions: write`, and the job makes one API call with it:
`gh api --method POST repos/Telcoin-Association/tn-partner-site/actions/workflows/publish.yml/dispatches -f ref=main`.
No commit is passed: Publish keeps reading `main` of this repo, so the token can never choose
what is published. `bash tools/check-partner-site.sh --wait` then polls every
`TN_SITE_POLL_SECONDS` (20) seconds, at most `TN_SITE_POLL_TRIES` (60) times: 20 minutes, the
CDN's 10-minute cache lifetime plus a deploy, and up to 40 when every fetch takes its full
20 s. The job's `timeout-minutes` (45) stays above that, because a job cut off by its limit
counts as cancelled and skips the last step. That step, `if: failure()`, needs no app token
and prints the manual command, the Actions URL of tn-partner-site's Publish and its latest
runs; `ci_pins_test.sh` knows it by its name. The concurrency group is per ref with
`cancel-in-progress: true`, so a newer docs merge replaces a run still waiting, and a manual
run on another branch, which does nothing, cancels no run of `main`. Publish is started with
`workflow_dispatch`, not `repository_dispatch`: a repository dispatch needs Contents: write, a
permission that can also push to tn-partner-site and so change what run.telcoin.network
serves, while Actions: write manages workflows and their runs (start, cancel, re-run, disable,
delete runs and caches) and cannot change a file. Future agents must not widen the token or
switch the event. The environment and its branch rule must exist before the workflow first
runs: a job that names an environment that does not exist creates it, without the rule. To
rotate the key, generate a new private key in the
app's settings, run
`gh secret set PARTNER_SITE_APP_PRIVATE_KEY --env partner-site --repo Telcoin-Association/tn-node-deployment < key.pem`,
run the workflow by hand on `main` and see it green, then delete the old key in the app's
settings and the `.pem` file.

Required status checks match the jobs' display names (their `name:` lines, such as "bash -n
(Linux)"), not the job ids. The main-branch ruleset in issue #30 lists eight: "bash -n
(Linux)", "bash -n and bash-3.2 lint (macOS bash 3.2)", "shellcheck", "fixture tests (Linux
bash 5)", "hardening lints", "release manifest", "Node Manager UI tests" and "checksum
freshness". `tools/tests/ci_pins_test.sh` guards those and four more, "fixture tests (Linux
bash 3.2)", "fixture tests (Ubuntu 24.04 root)", "partner documents" and "Ubuntu 24.04 VM
assertions", so any of them can be made required without a rename: each of the twelve must be
the display name of exactly one job in its workflow. "partner documents" is not in the ruleset
yet. "fixture
tests (macOS bash 3.2)" does not run on pull requests, so it must not be required. Do not
rename a job without changing the ruleset and `tools/tests/ci_pins_test.sh` in the same
change; a renamed job leaves a required check that never reports.

## Contributing

Pull requests to main need the required checks above green. Once the main-branch ruleset of
issue #30 is on, a pull request also needs one approving review (a later push dismisses an
approval, and the last push must be approved by someone other than its pusher) and signed
commits: sign every commit (`git commit -S`, or `commit.gpgsign=true` with an SSH or GPG
signing key registered on GitHub). `.github/CODEOWNERS` lists three owners on every line,
so the ruleset can require that review from a code owner (`require_code_owner_review`);
`ci_pins_test.sh` requires at least two owners on every owned path. The release path has lines
of its own, among them `/lib/release-keys/`, `/vendor/tn-release-signing` and `/.gitmodules`
(the pointer decides which keys `lib/release-keys` must copy), `/tools/release-scripts.sh`,
`/tools/cut-release.sh`, `/tools/check-gateway-pin.sh`, `/MANIFEST`, `/MANIFEST.asc` and
`/RELEASE`. Do not rename a CI job and do not make a required job skippable (`if:`) or
non-blocking (`continue-on-error`, `|| true`): `ci_pins_test.sh` rejects both.

## Fixture tests (`tools/tests/`)

`tools/tests/*_test.sh` are fixture tests for the scripts and the library. They build fake
installs under a private temp dir (`TN_ROOT_PREFIX` points the path probes at it) and stub
system tools on `PATH`; none of them needs a node. Run them in all four environments before
you hand back a change:

```
bash tools/tests/run.sh                                                  # bash 5
docker run --rm -v "$PWD:/w" -w /w bash:3.2 bash tools/tests/run.sh      # bash 3.2, busybox
docker run --rm -v "$PWD:/w" -w /w ubuntu:24.04 bash tools/tests/run.sh  # root, GNU tools
docker run --rm -v "$PWD:/w" -w /w ubuntu:26.04 bash tools/tests/run.sh  # root, the recommended OS
```

CI runs the first three on every pull request that is not documentation only (the jobs
"fixture tests (Linux bash 5)", "fixture tests (Linux bash 3.2)" and "fixture tests (Ubuntu
24.04 root)", the images pinned by digest), and the suite under macOS `/bin/bash` 3.2 on pushes
to main and tags, nightly and by hand; no CI job runs the fourth.

`run.sh` runs each file as its own process under the bash that runs it, `TN_TEST_JOBS` files
at a time (default: the processors), largest file first, each file's output printed as one
block when it ends; name files to run only those. `TN_TEST_SHARD=i/n` runs the i-th of n
round-robin slices for a job matrix. A file with the line `# run.sh: alone` (a reason may
follow after a space) among its first 40 lines starts only when every other file has ended,
and the marked files run one at a time. A test that, as root, creates, changes or removes
anything outside its own temp dir that another test may use (the real `/opt/telcoin`,
`/etc/telcoin`, `/run/telcoin` or `/var/log`, an account or a group) must carry it: two such
files side by side collide or skip a case, and a file that reads those paths sees the other's
state. A file passes when it exits 0 and its output holds the
line `finish` prints (`<n> checks, <f> failures, <s> skipped`); one that exits 0 without it
fails as `exit 0, no summary line`. Before its last line `run.sh` prints `all files: <n>
checks, <f> failures, <s> skipped`, the sums of those lines. Under GitHub Actions
(`GITHUB_ACTIONS=true`) it ends with an `::error::` line per failing file (the file, its exit
status, its first ten FAIL lines or its last line), ten lines at most, so a run's summary page
names them without the log. On macOS the test tree goes under `/tmp` (gpg-agent
sockets inside the throwaway homes would pass the 104-byte socket path limit under
`$TMPDIR`, and every `gpg --import` then waits 8 s); `TN_TEST_TMPDIR` overrides it, and a
sandbox that cannot write `/tmp` needs `TN_TEST_TMPDIR="$TMPDIR"`. The `bash:3.2` image has
busybox tools and no git, gpg, perl, `mv -T` or `setpriv`, and the Ubuntu images have no git or
gpg, so tests that need them print `SKIP` there and still pass; they run for real under bash 5,
and the Ubuntu containers run all but the git and gpg ones as root.

To write one, source `tools/tests/lib.sh` at the top level, check with `check`, `check_has`,
`check_lacks`, `check_rc` and `skip`, and end with `finish`; a file that exits 0 without
reaching `finish` fails. Load the library with
`eval "$(tn_test_source_common)"` at the top level of the test, never inside a function: bash
3.2 keeps a `readonly` array assigned inside a function local to that function. Set
`TN_ROOT_PREFIX` (and `SERVICE_USER` or `SERVICE_GROUP` when the test needs them) before that
line.

- `tools/tests/vm.d/` holds host-level assertions for a disposable VM: they create users,
  write under `/etc`, `/opt` and `/usr/local` and change the firewall. They refuse to run
  unless they run as root with `TN_VM_TEST=1`; `integration.yml` runs the `P0-*.sh` ones. An
  item whose code is not in the tree reports SKIP. Do not run them on a machine you care
  about.
  `vm.d/P0-p2p-allow.sh` installs the pinned `tn-p2p-allow-sync` release from GitHub and drives the P2P committee allowlist on the runner's systemd and kernel; it reports SKIP while `lib/common.sh` pins no tarball sha256 or the release cannot be downloaded.
- `tools/tests/genesis.d/testnet/` holds `genesis.yaml`, `committee.yaml` and
  `parameters.yaml` from telcoin-network at the pinned tag (`TESTNET_CHAIN_CONFIGS_TAG`),
  unchanged. `genesis_hash_test.sh` checks them against the first hash of each
  `TESTNET_*_SHA256` pin in `lib/common.sh`, and derives the `v0.18.0-adiri` `committee.yaml`
  from the fixture for the second committee hash; refresh the files, the pins and the tag together.
  `chain_configs_tag_test.sh` drives `tn_chain_configs_from_tag` and
  `ensure_chain_configs_available` with real git against a local bare origin whose tag holds
  these files while its `main` carries another `committee.yaml`, the shape of the 2026-11-14
  break; its git cases need git, so they skip in the `bash:3.2` image.
  `chain_configs_refresh_test.sh` covers edit-config's menu 13 (`refresh_chain_configs`).
  `bootstrap_servers_test.sh` covers `TESTNET_BOOTSTRAP_SERVERS_SHA256`: the fetch and setup with
  the empty pin as shipped, then with a pin (`tn_bootstrap_servers_pin` replaced) the file read,
  installed and given to a node with no peers map, and each refusal.
- `tools/tests/trusted.d/mainnet/` holds `committee_peers.yaml`, `bootstrap_servers.yaml` and `trusted_nodes.yaml` from telcoin-network's `chain-configs/mainnet/`, unchanged, and a `committee.yaml` written for the tests with the ten validators' keys under `authorities`; `trusted.d/README` says where each came from.
  The three published files are those of `v1.0.0`, and their sha256 are the mainnet pins of `lib/common.sh`, so a test may use those pins with them; maintainers refresh them, with the pins, whenever the mainnet tag moves (`trusted.d/README` gives the command).
  No pin in `lib/common.sh` names `committee.yaml`: a test that needs its pin replaces the pin function with one that prints the file's sha256.
  `chain_config_extras_test.sh` covers the trusted-nodes and committee-peers pins of the library (the set, the check, the fetch and its refusals); `trusted_merge_test.sh` covers `tn_trusted_nodes_merge`, `tn_genesis_authority` and `tn_privileged_peers_check` on these files.
  `trusted_defaults_setup_test.sh` (on the driver of `setup_node_admission_test.sh`) and `trusted_defaults_edit_test.sh` (on the driver of `edit_config_admission_test.sh`, with menu 13's `tn_chain_configs_from_tag` stood in for) drive setup-node and edit-config with the mainnet pins replaced.
- `tools/tests/perl-interp.d/` holds the perl lint's fixtures, and `tools/tests/signing.sh`
  the OpenPGP release-signing helpers of `updater_manifest_test.sh`, `install_test.sh`,
  `release_scripts_test.sh`, `cut_release_test.sh`, `p2p_allow_install_test.sh`, `gateway_pin_test.sh` and `pin_p2p_allow_test.sh`: `newkey NAME [EXPIRY|--expired|--revoked]`,
  `sign_file FILE KEYNAME...` and `sign_file_bad FILE KEYNAME`, with throwaway keys in a
  temporary `GNUPGHOME`. `REAL_GPG` is 1 when the real `gpg` and `gpgv` work there; elsewhere
  (the `bash:3.2` and `ubuntu:24.04` images), or with `TN_TEST_FAKE_GPG=1`, stand-in `gpg` and
  `gpgv` print the real status lines, so the status parser runs in every environment.
  `cut_release_test.sh` drives `cut-release.sh` against a bare repository on disk with
  stand-in `gh`, `gpg` and `curl`.
- The P2P committee allowlist has `p2p_allow_install_test.sh` (the signed install of the tool and every refusal, each leaving an installed binary byte-identical, the config writer, and the floor capture: the union of files it hands the tool, the refusal without a peers map or committee file, the shrink refusal and `--accept-floor-shrink`, and the empty-floor warning) and `p2p_committee_mode_test.sh` (the verbs, the units, the kill switch, the lock rule, `auto` with its timer, runner and record, and the `p2p_committee` status object), both on the stubs of `tools/tests/fwstub.sh`: a `#!/bin/sh` `tn-p2p-allow-sync` stand-in that records argv, environment and stdin, takes its output and exit codes from `TN_P2P_STUB_*` and writes a capture's floor from `TN_P2P_STUB_FLOOR`, and an nft stub that models `table inet tn_p2p_allow`; its systemctl stub prints `$SYSTEMCTL_SHOW` as it is for `show` (nothing when unset), which feeds check-node's and the status screen's read of the sync unit's last run. `pin_p2p_allow_test.sh` covers the maintainer helper `tools/pin-p2p-allow.sh` with a synthetic release and keys under `TN_TEST_TMP` and `gh` and `curl` stand-ins; every case leaves the real `lib/common.sh` unchanged.
  `p2p_reason_text_test.sh` checks that `fw_allow_reason_text rpc-method-missing` appears byte for byte in check-node.sh, and that both scripts word a failed sync and a failed unit run the same.
  `edit_config_resync_test.sh` covers edit-config's resync hook and its three call sites; `edit_config_admission_test.sh` and `setup_node_admission_test.sh` cover the resync after a changed trusted nodes or bootstrap peers map.
- `release_keys_test.sh` drives `tools/check-release-keys.sh` on a fixture superproject and
  submodule (a changed byte, a missing, extra or symlinked key file, a pointer moved without the
  copies, an uninitialized submodule), then runs it over the tree; that last check is skipped
  where git or the submodule is missing, and the "checksum freshness" job runs the tool itself.
  `release_scripts_test.sh` and `cut_release_test.sh` copy the tracked files without the
  submodule and keep one throwaway key in the `SCRIPTS` row of `grantkee.asc`.
- `partner_docs_check_test.sh` drives `tools/check-partner-docs.sh` on fixture trees, where a
  text file stands in for each PDF and a stand-in `pdftotext` prints its page 1: the form of
  `version` and `date`, the version line on page 1, the note when no base is given, usage
  errors and a missing `pdftotext` or awk. Then, on throwaway git repositories whose commits
  carry fixed dates, under a `TZ` that differs from every commit's offset, it covers the third
  rule (a raised `version`, and the month of the newest non-merge commit by committer or
  author date in the commit's own time zone) and an empty, missing or unusable base. Its git
  cases skip where git is missing (the `bash:3.2` image), and its last case, the tool over the
  tree with no base, skips where `pdftotext` is missing. `partner_site_check_test.sh` drives
  `tools/check-partner-site.sh` on a throwaway repository with a stand-in `curl` and `sleep`,
  never the network: current and not current, the tree compared and not the commit, `--rev`,
  `--wait` (turning current, running out, over failed fetches), a failed fetch and a
  `source.txt` with no or a malformed `source_tree`, no raw line of the answer printed, and
  usage errors and an unknown REV refused before any fetch. Its git cases skip where git is
  missing; the usage errors run everywhere.
- `tools/tests/gateway-pin.d/` holds a release from a local dry run of telcoin-network's release script (`RELEASE_DRY_RUN=1`), signed by a throwaway key that is never a release key: `release/<tag>/` with its `SHA256SUMS-edge`, `SHA256SUMS-edge.asc` and `IMAGE_DIGEST-*` files, `node/` with the same run's `SHA256SUMS` and its signature, and the key's public half in `keys/rehearsal.asc`.
  Its digest lines name the dry run's local registry, so `gateway_pin_test.sh` passes a `--gateway-lib` file that sets `GW_RELEASE_IMAGE_REPO` to that repository.
  The test trusts the throwaway key through `TN_RELEASE_KEYS_DIR` with `--release-dir`, so `lib/release-keys` is never touched.
  The key does not expire; the cases on its real signature skip without a working real `gpg` (`REAL_GPG`), and every other case re-signs copies of the files with `signing.sh` keys and runs in all three environments.
  Every file is as the dry run wrote it, and all of them are refreshed together from a new dry run (`gateway-pin.d/README`).
- The node admission settings have `network_config_test.sh` (the renderer, and `tn_committee_peers_check` against the testnet `committee.yaml` of `genesis.d/`), `setup_node_admission_test.sh` and `edit_config_admission_test.sh`.
  The last two put a genesis `committee.yaml` in the fixture data dir whose validators are the keys of their complete peers map, and cover the maps left out of `committee_peers` (hubs only, nine of ten, the others without this node, no committee file) next to the complete one, which renders as before.
- The hardware check has `hardware_check_test.sh`: the output for the testnet validators' machine
  on both networks, the 350 GB boundary, the logical-CPU fallback and the order of the calls in
  `step_preflight`. The UI's twin is `hardware_profile` in `ui/server.py`, and
  `ui/test_hw_mirror.py` compares its `HW_TIERS` and `HW_VALIDATOR_RECOMMENDED` with the
  `HW_TESTNET_*` and `HW_MAINNET_*` constants of `lib/common.sh`, so the two change together.

Nothing under `tools/tests/` is updater-tracked or carries a sidecar. The UI's own tests live
in `ui/tests/` (`helper_test.sh`, `open_ui_test.sh`, `install_ui_test.sh`) and `ui/test_*.py`.
