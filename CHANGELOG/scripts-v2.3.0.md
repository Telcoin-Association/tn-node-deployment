# scripts-v2.3.0 (not released yet)

<!-- release: remove this paragraph when the release is cut, and give the title its month -->
`scripts-v2.3.0` will follow `scripts-v2.2.0`. It is not cut yet. This note collects what has
merged into `main` since `scripts-v2.2.0`; `update-scripts.sh` and the installer keep installing
`scripts-v2.2.0` until the release is tagged. Its serial and dates are set then, and its number
may still change.

So far it holds five fixes for what could cut a mainnet validator off, or stop it, on genesis day,
a way to generate mainnet keys before the mainnet genesis exists, an RPC URL for a mainnet
validator's worker gateway from those keys on, a finalize that checks those keys before it
writes anything, an update that starts the node again when its run is cut short after the
stop, and mainnet itself, switched on with the pins of telcoin-network `v1.0.0`. Mainnet starts
with ten staked validators on a
closed subnet that the rest of the network reaches through trusted observer hubs, and a validator
that cannot be reached at genesis cannot be fixed in time.

1. The kill switch opens the P2P ports. `firewall-setup.sh --p2p-committee off` on a host with a
   static source list put the per-source rules back and cut off every committee peer outside
   that list (see [firewall-setup 2.2.1](#firewall-setup-221)).
2. The allowlist's floor keeps the trusted hubs, and a resync never takes an address out of the
   floor on its own (see [firewall-setup 2.2.1](#firewall-setup-221)).
3. `committee_peers` is written only from a bootstrap peers map the node will start with (see
   [setup-node 2.1.7](#setup-node-217) and [edit-config 2.2.4](#edit-config-224)).
4. Setup and edit-config share one shape check for the trusted hubs, which takes IP addresses
   only, and hand the map to the node's own parser before anything is written (see
   [setup-node 2.1.7](#setup-node-217)).
5. Mainnet validators can generate their keys before genesis, with a binary they supply (see
   [setup-node 2.1.7](#setup-node-217); OPERATOR.md section 2.12).
6. A mainnet node given no RPC URL advertises its default name,
   `https://v<label>.telcoin.network/`, for its worker gateway from key generation on, and on
   mainnet the node-side public RPC site and a worker gateway no longer front one node together
   (see [setup-node 2.1.7](#setup-node-217) and [install-caddy 2.2.2](#install-caddy-222);
   OPERATOR.md sections 2.12 and 4.15).
7. A `--json` finalize checks the network keygen recorded, the keys and the stored passphrase
   before it writes the configuration, gets the pinned chain configs itself or takes
   `--genesis-dir`, and reports done only once the node answers RPC (see [setup-node
   2.1.8](#setup-node-218) and [Node Manager UI 2.1.4](#node-manager-ui-214-and-install-ui-211);
   OPERATOR.md section 7.1).
8. update-node starts the node again when its run ends between the stop and the start, refuses an
   unknown running release on mainnet, checks the floor and the downgrade again at apply, and
   leaves room for the restart in the epoch margin; a failed start of the node unit reaches the
   alerts add-on at once (see [update-node 2.2.0](#update-node-220),
   [lib/common 2.2.11](#libcommon-2211) and
   [lib/alerts 2.1.1 and lib/tn-heartbeat 2.2.1](#libalerts-211-and-libtn-heartbeat-221);
   OPERATOR.md sections 4.2 and 9).
9. Mainnet is switched on, with the chain configs, the bootstrap servers and the worker-gateway
   image of telcoin-network `v1.0.0`, the first mainnet release, pinned; a mainnet keygen is then
   an ordinary keygen, and the keygen-only run of item 5 no longer applies (see
   [lib/common 2.2.12, lib/gateway 2.4.1 and Node Manager UI
   2.1.5](#libcommon-2212-libgateway-241-and-node-manager-ui-215); OPERATOR.md sections 1.5, 2.12
   and 4.15).

This release enables mainnet: `TN_MAINNET_ENABLED` is 1, and setup, finalize, the interactive
install, the worker gateway and the Node Manager UI take mainnet with the pins of telcoin-network
`v1.0.0`. `scripts-v2.2.0` keeps mainnet off, with no mainnet pins, until this release is cut.

| Component | Version |
|---|---|
| firewall-setup | 2.2.1 |
| setup-node | 2.1.8 |
| edit-config | 2.2.4 |
| check-node | 2.3.0 |
| prepare-stake | 2.1.0 |
| install-caddy | 2.2.2 |
| migrate-node-naming | 2.0.1 |
| update-scripts | 2.2.2 |
| setup-gateway | 2.4.0 |
| lib/common (`COMMON_VERSION`) | 2.2.12 |
| lib/gateway (`GATEWAY_VERSION`) | 2.4.1 |
| lib/tn-heartbeat (`HEARTBEAT_VERSION`) | 2.2.1 |
| telcoin-ui (`UI_VERSION`) | 2.1.5 |
| install-ui | 2.1.1 |
| update-node | 2.2.0 |
| lib/alerts (`ALERTS_VERSION`) | 2.1.1 |

Every other script, library and UI file keeps its version; `ui/telcoin-ui-helper.sh` has no
version line of its own. setup-node 2.1.8, edit-config 2.2.4 and update-node 2.2.0 need lib/common
2.2.11, which the release installs with them.

## What changed

### firewall-setup 2.2.1

- Fix for validators in P2P committee mode with a static source list.
  `--p2p-committee off`, the kill switch, turned `P2P_ALLOW_FROM` back into per-source `ufw` rules and deleted the open rule, so every committee peer outside that list lost the P2P ports (seen on ufw and nftables: 3 of 3 datagrams before `off`, 0 of 3 after).
  `off` now opens the P2P ports to every source behind the new-flow limit, whatever the list holds and whether or not the ports took only that list before committee mode.
  The list stays in `.node-meta` for the next `on`, and the new key `P2P_PER_SOURCE=off` keeps later `--enable` and `--reset` runs from applying it to `ufw` until `--enable --p2p-from <list>` (or `--p2p-anywhere`) removes the key.
  The undo of an unfinished `on` still puts the rules from before it back.
  `off` also runs when `P2P_ALLOW_FROM` is not usable (an invalid entry, or the key set twice), and warns instead of refusing.
  It adds the open rule of every P2P port before it deletes any per-source rule, carries on past a failed `ufw` call and names what is left, and it deletes the table even when another process holds the tool's lock.
  An `off` that did not finish is no longer undone by the next `--enable`, `--reset`, `sync` or `on`, which reinstalled the allowlist without a word: they and `--p2p-committee status` now say that it did not finish, and a rerun of `off` finishes it.
- Fix for validators in P2P committee mode with trusted hubs.
  The allowlist's floor, the addresses it never drops, came from one file: `/etc/telcoin/bootstrap-peers.yaml`, or the genesis `committee.yaml` when there was no peers map.
  `trusted-nodes.yaml` was never part of it, so a hub the node stopped listing left the allowlist on the second sync without it, and a peers map that held only part of the committee replaced `committee.yaml` as the floor.
  The floor is now the union of all three files, each one that exists.
  A floor with no address (a validator with neither map and a `committee.yaml` without addresses) is written with a warning that names the two `edit-config.sh --set` commands that fill it; `on` still goes ahead.
  A resync never takes an address out of the floor on its own: when the files no longer hold an address the floor has (a hub taken out of the trusted nodes map, or a `committee.yaml` gone missing because the data dir's disk is not mounted), it keeps the floor it had, names the addresses and `firewall-setup.sh --p2p-committee sync --accept-floor-shrink`, which drops them on purpose, and finishes the resync with the old floor (`sync` exits 4), so a source list given with `--enable --p2p-from` meanwhile still reaches the table at once.
  The hooks of `setup-node.sh`, `edit-config.sh` and `migrate-node-naming.sh` name that command after such a resync, and the rerun of `--p2p-committee off` after one refused because an `off` did not finish (`sync` exits 5 then); `check-node.sh` reports that unfinished `off` and its command too, instead of `sync`.
  With neither `bootstrap-peers.yaml` nor the genesis `committee.yaml` the capture refuses, as it did before: `trusted-nodes.yaml` never stands in for the committee.
  A symbolic link, directory or FIFO at one of the three refuses the capture too, now with a message that names what is there and the repair (`13) Refresh chain configs` for `committee.yaml`, `edit-config.sh --set` for a map).

### setup-node 2.1.7

- With P2P committee mode on, every re-run that completes runs `firewall-setup.sh --p2p-committee sync` once the node is started and the update lock released, whether or not it changed the bootstrap peers or trusted nodes map (a run that installed one and then failed is caught up by the next); a failed sync is a warning naming that command.
- Fix for validators set up with an admission mode and a bootstrap peers map that does not list the whole genesis committee.
  Setup wrote that map into `network-config` as `committee_peers` without a word, and a node whose `committee_peers` misses a genesis validator exits within a second of every start while its chain is at epoch 0 (`Error: committee_peers: missing validator <key>`, in every admission mode): the first six hours on mainnet, and any time on a new data dir.
  A map of the hubs alone, or of the other validators without this node, did exactly that.
  Setup now checks the map against the validators of the data dir's genesis `committee.yaml` first and writes `committee_peers` only when every one of them, this node included, is a key of the map; keys beside them, such as hubs, are fine, and a complete map is written as before, byte for byte.
  A map that lists fewer is left out of `committee_peers` with a warning naming how many validators are missing and the first three, and setup goes on: the map stays installed, on the start line (the node still dials it) and in the P2P committee allowlist's floor.
  Only the map's first-level keys count, as the node reads them: a validator's block indented under another entry is a field of that entry to the node, which then exits the same way.
  When the map has an entry for this node, that entry must carry the network keys of the node's `node-info.yaml`, because a node whose own entry names others exits at every start, at any epoch (`network key does not match node configuration`), as after keys made again once the map was shared; such a map is left out the same way, with a warning that names the entry.
  A map that lists one key twice at its first level (a validator's block pasted twice) passed both the node's parse check and this check and was written into `committee_peers`, where the node cannot read it and exits at every start (`Error running node: bad yaml data`), although it takes the same map on its start line; such a map is now left out the same way, with a warning that names the key.
- Fix for validators given trusted hubs with `--trusted-nodes`.
  Setup checked only that the file existed, was readable and was small enough, so a hub entry pasted whole from `node-info.yaml` (workers as a list, beside `name` and the other fields), one without a `network_key` and one whose address was a DNS name were installed and written into `network-config` with exit 0.
  The node then exited at start on the first two (`Error: bad yaml data`), and with a `/dns4/...` hub it started but never dialed it, saying so only at debug log level, while the P2P committee allowlist took no address from it.
  Setup now runs edit-config's shape check on the map in its preflight, before key generation or any install step, on a map it reads back from `.node-meta` on a re-run, and again just before the install, and stops with `--trusted-nodes: <reason>.` naming the line and the entry; nothing is written and the node is not started.
  The check holds the worker ids to those of the node's workers (`0` alone for one), and just before the install the release's own parser reads the map, so a bad BLS key, `network_key`, IP literal or peer id, a field given twice or a stray deeper line stops setup with the node's reason before `network-config` is written or a running node restarted.
  The check also refuses an address that is not an IP address with UDP and QUIC v1 (a DNS name, TCP, a value that is no multiaddr): `the network_address of <key>... is a DNS name (...): the node does not resolve names, so it would never dial it. Give the IP address instead; ...`.
  A `--bootstrap-peers` map is held to the same address rule before the release's parser, which accepts such an address.
- Mainnet validators can generate their keys before the mainnet genesis exists (OPERATOR.md section 2.12).
  `--json --phase=keygen --network mainnet` stopped at `Mainnet is not enabled in this script release ...` for every install method, and with only that switch on it still stopped before key generation, at the empty chain-config pins, after it had created the service user, the directories and `.node-meta`.
  It now runs with `--install-method existing --binary-path <binary>`: a binary whose `--version` lists any build feature is refused before anything on the host changes, the chain configs are skipped, the keytool signs the proof of possession for `--address`, the passphrase is stored as an encrypted credential, and the run says to send `node-info.yaml` and never `node-keys/` or the passphrase.
  `release`, `docker` and `source` are refused with a message that names this way.
  Finalize, the interactive install and the Node Manager UI stay refused on mainnet with the message of before while `TN_MAINNET_ENABLED` is 0; [lib/common 2.2.12](#libcommon-2212-libgateway-241-and-node-manager-ui-215) sets it to 1, and a mainnet keygen is then an ordinary keygen.
- An existing binary on mainnet is held to the build-feature rule of mainnet releases and images (none), so a testnet or test build is refused.
  The mainnet keygen ran the `--binary-path` file as root for its `--version` before it checked that the file is root-owned, and with no time limit.
  It now runs it only once it is a root-owned file, not group- or other-writable, in root-owned directories (else `refusing <path>: the node binary must be a root-owned file, ...`, as on testnet), after every other input passed, and gives it 30 seconds (`... its --version did not finish within 30 seconds, ...`).
- Keygen records `NETWORK` in `.node-meta` before it makes the keys, on every network; before, only finalize recorded it, so mainnet keys were finalized as a testnet node without a word.
  On a host recorded for mainnet, a finalize, a keygen or an interactive install for any other network (a `--json` run without `--network` is a testnet run) is refused: `This host is recorded for mainnet (NETWORK=mainnet in <.node-meta>, written before keygen makes mainnet keys), and a mainnet BLS key must never be used on another network, ...`.
  A `--json` finalize or keygen stops right after the root check, before anything on the host changes; an interactive install stops once the network is chosen, before it writes the node's keys, configuration or service.
  A `--json` keygen over an existing `node-keys/` used to rewrite `NETWORK`, `INSTALL_METHOD` and `DATA_DIR` in `.node-meta` before it refused, and then said the keys and `node-info.yaml` were all in place to use without comparing them with the run: an operator correcting a mistyped address was told to send a proof of possession for the old one, and a host with testnet keys was relabelled mainnet.
  It now refuses right after the root check, before anything is written, and compares: keys recorded for another network are not the run's, a `node-info.yaml` for another execution address names both addresses and the way to start over, a `node-info.yaml` with no execution address that can be read (empty, cut short or damaged, or a symbolic link) is not a file to send and gets the same start-over on every network, and only the same address and network get the message of before.
  A host keyed by an older release, with no `NETWORK` before finalize, and every testnet or devnet record keep the behaviour of before.
- A SIGHUP, SIGINT or SIGTERM that reached setup during the keytool call left the keys and a valid `node-info.yaml` with no stored passphrase, which a second keygen (`node-keys already exist ...`) and finalize (`No stored BLS passphrase recorded ...`) both refused without saying the way out.
  New keys now get their stored passphrase before the keytool runs, the three signals are held until the keys are checked, and a keytool that fails or is stopped, or leaves no `node-info.yaml`, has what it wrote and the stored passphrase removed.
  A keygen reports success, and names the file to send, only with the key, `node-info.yaml` and the stored passphrase all in place.
  A second keygen over `node-keys/`, and a finalize without a stored passphrase over keys, say what they found and what to do (OPERATOR.md section 2.12).
- The mainnet keygen also printed the onboarding steps of a testnet validator (governance approval, a ConsensusNFT, the stake it read from the mainnet RPC, `cast send`, `prepare-stake.sh`, re-registering with the Association), none of which applies to a genesis validator.
  It now shows `node-info.yaml` and then only what a genesis validator does next: send `node-info.yaml`, never the keys or the passphrase, and finalize once the mainnet release and genesis are out; it reads no stake.
- A `--json` keygen refuses the zero address before the root check (`--address is the zero address: ...`): the proof of possession is signed over the execution address, which receives the rewards.
- A mainnet node whose keygen is given no RPC URL advertises its default name (OPERATOR.md section 2.12).
  Other nodes forward the transactions they receive to the RPC URL a committee member advertises, and the mainnet keygen left worker 0 with none, so a genesis validator got no forwarded transactions until its operator ran `rpc-advertise`.
  Once the keys exist, keygen runs the keytool's `set-rpc --http https://v<label>.telcoin.network/`, `<label>` being the first five characters of the `bls_public_key` in `node-info.yaml`, lowercased; it passes no WebSocket URL and no passphrase, and keeps the keytool's output off the `--json` stream.
  It reads worker 0 back and records the name as the worker gateway's in `.node-meta`: `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` without the trailing slash and `RPC_ADVERTISED_VIA=gateway`, with no `PUBLIC_WS_URL`.
  The run prints the URL, the handoff that makes it answer (send the name and the static public IP of the worker gateway host to the Telcoin Association (TAO), which creates the A record, then run the gateway with `--domain <name>`) and the encouraged route to a name of one's own, the same on every mainnet node (`rpc-advertise --rpc-domain <name>`, or before key generation `--admission closed --rpc-domain <name>`), as `log` events in `--json` mode, and its `done` event gains `"advertised_rpc":{"http":"https://v<label>.telcoin.network/","via":"gateway","default":true}` before `msg`.
  A BLS key it cannot read, a `set-rpc` that fails (as on a keytool without it), a worker 0 that reads back no https URL, or a WebSocket URL beside it, and a `.node-meta` that cannot be written are warnings naming `install-caddy.sh --phase=rpc-advertise --rpc-domain <name>`: keygen still reports `ok:true`, records no owner, and removes an `RPC_ADVERTISED_VIA` that earlier keys left in `.node-meta`.
  A signal already held when the keys are checked stops setup before `set-rpc` runs.
  Testnet and devnet keygens run no `set-rpc`, and their `done` events are unchanged.
- On a mainnet node that runs admission closed, which is how these scripts tell a validator, `--rpc-domain <d>` and `--rpc-http <url>` name its worker gateway; `setup-node.sh --help` describes both meanings.
  A run that is not given `--admission`, such as a `--json --phase=finalize` or an interactive re-run over an installed node, takes the mode `.node-meta` records, and an interactive run also the recorded network until its network menu sets one, so a validator gets the gateway's texts and the `http://` refusal from the first line; a flag given on the command line wins.
  A `--rpc-http` URL there must be `https://`: an `http://` URL is refused before anything on the host changes (`--rpc-http <url> is refused: a mainnet validator's RPC URL (admission closed) is its worker gateway's, and must be https://. Pass --rpc-http https://<name>/ or --rpc-domain <name>.`).
  The URL is recorded as the keytool stores it, with the scheme and host lowercased, no default port and `/` as the path when it has none, so `--rpc-http https://GW.Example.org:443` and `--rpc-domain GW.Example.org` both record `https://gw.example.org/`.
  When the keytool stores the URL in yet another form (a port written with a leading zero, an IPv6 address not in canonical form, dot segments in a path), the URL worker 0 reads back is recorded, and one line says so: `The keytool stored <given> as <stored>, so that is the URL recorded for your worker gateway.`
  Keygen advertises `https://<d>/` (or the URL) and no WebSocket URL, records it with `RPC_ADVERTISED_VIA=gateway` (`PUBLIC_RPC_DOMAIN` only when the URL is exactly `https://<host>/` with a DNS name, so not for an IP address, a port other than 443 or a path), sets no default, and says to create the name's A record for the gateway host's static public IP (for an IP address, to run the gateway on that host); `done` carries `"default":false`.
  An `--rpc-http` that differs from the `--rpc-domain` URL once both are normalised is advertised as given, with a warning, and `--rpc-public` with no domain says how to name the gateway instead of how to enable a site.
  A `--rpc-ws` given is dropped with a warning (`--rpc-ws <url> is dropped: on a mainnet validator (admission closed) ...`), and when the keytool has no `--rpc-http`, `set-rpc` writes the URL `--rpc-domain` gives once the keys exist, never the default over it.
  On mainnet with another admission mode, or none, `--rpc-domain` or `--rpc-http` sets the node up as one that is not a validator, as before: the name is advertised with a WebSocket URL for a public RPC site on this host, and `rpc-enable` runs at finalize. Key generation then prints a note that a validator must pass `--admission closed`.
- Fix for nodes that advertise a worker gateway (`RPC_ADVERTISED_VIA=gateway`), on every network.
  Writing the service set `PUBLIC_RPC_DOMAIN`, `PUBLIC_RPC_URL` and `PUBLIC_WS_URL` from the run's own flags, so a `--json` finalize, a new process with none of them, wiped the gateway's record, and so did an interactive re-run.
  Setup now leaves the three keys as they are while the record is the gateway's.
  With `--rpc-domain <d>` over such a record, or on a mainnet validator, setup enables no public RPC site: it says that `https://<d>/` is advertised for the gateway, or warns that the record is kept and names the way to `<d>` (on a validator, and on testnet and devnet, `rpc-advertise --rpc-domain <d>`; on a mainnet node that is not a validator `rpc-unadvertise`, then `rpc-enable --rpc-domain <d>`), and the closing summary shows the gateway's URL in place of the https and wss endpoints, with those two commands for a mainnet node that is not a validator.
- On mainnet the interactive RPC prompt says that Enter accepts the default name, shown after key generation; on a mainnet validator it asks for the worker gateway's name, with no inbound IP question.

### setup-node 2.1.8

- Fix for `--json --phase=finalize` on a host whose keys, stored passphrase or network record do not match what finalize is given (this repository's #91).
  Finalize checked only that a stored passphrase file was there, wrote the configuration and the unit, started the node and reported `"ok":true` after one `systemctl is-active` 3 seconds later, so a node that stopped after that was still reported as finalized.
  Before it writes the configuration, finalize now checks that `node-keys/bls.kw` and `node-info.yaml` are regular files in the data directory, decrypts the stored passphrase, and has the release's `keytool verify` open the BLS key with it.
  A missing file (`finalize needs the keys keygen made, and <path> is missing ...`), a credential that does not decrypt on the host (`The stored passphrase credential <cred> does not decrypt on this host, ...`), a passphrase that does not open the key (`The stored passphrase does not open the BLS key in <data dir> (keytool verify, exit <N>). ...`) and a keytool that cannot start (`keytool verify could not run (exit <N>: <first line>); nothing was written.`) stop it.
  A release with no `keytool verify` is not refused: the run logs `keytool verify is not in this release; the stored passphrase is not checked against the key before the start.` and goes on.
  The passphrase stays in an unexported shell variable: it is never on a command line or in a message.
- After the start, finalize waits until the unit is active and its RPC answers `eth_chainId` on `127.0.0.1`, every 3 seconds for up to `TN_CRED_HEALTH_SECS` seconds (default 300).
  A unit that stops, or no answer in that time, ends the run with `"ok":false` and `<service> did not hold after the start (<reason>). It stays installed and enabled; finalize is not reported as done. ...`, so a `done` event that says finalized now means the node runs and read its key.
  An interactive install keeps its 3-second check.
- Finalize gets the chain configs itself.
  It ran no fetch, so a finalize whose `/etc/telcoin/chain-configs/<network>/` did not hold the pinned files stopped with `Chain config files missing and cannot prompt in non-interactive mode.` and no way out in the message.
  It now gets the pinned files before it writes the configuration, as keygen does, and names `--genesis-dir` when it cannot (`The <network> chain configs were refused (see above); nothing was copied. Finalize can also take --genesis-dir <dir>, ...`).
  With `--genesis-dir <dir>` it fetches nothing and checks that directory's files against the pins, as before.
  The refusal for missing files now names the files, the directory to copy them to and `--genesis-dir <dir>`.
- Finalize holds to the network keygen recorded.
  Only a host recorded for mainnet refused another network, so a finalize for another network went ahead over keys made for testnet or devnet.
  A `--network` other than the recorded `NETWORK` is now refused right after the root check: `--network <network> differs from NETWORK=<recorded>, which keygen recorded in <.node-meta>: the keys on this host were made for <recorded>. ...`.
- On mainnet, finalize holds an existing binary to the build-feature rule of the mainnet keygen (`Refusing the node binary at <path>: it is not a mainnet build ...`), and refuses a plaintext passphrase file: `--passphrase-method stdin` at finalize as at keygen, and a recorded `PASSPHRASE_METHOD=stdin` (`PASSPHRASE_METHOD=stdin is recorded in <.node-meta>, and a plaintext passphrase file is not taken on mainnet: ...`).
  Finalize stays refused on mainnet while `TN_MAINNET_ENABLED` is 0, so these two checks run once a release enables it.

### edit-config 2.2.4

- With P2P committee mode on, an edit that changed the trusted nodes map (`--set trusted_nodes=`, or the menu) resyncs the allowlist once the node came back from its restart, as an edit of the bootstrap peers already did, so the floor holds the new hubs at once instead of after the next timer run.
- Fix for the same `committee_peers` gap as in [setup-node 2.1.7](#setup-node-217): `--set admission=`, `--set trusted_nodes=` and `--set bootstrap_peers=` (and the menu items and the Node Manager UI path that reach them) write the bootstrap peers map as `committee_peers` only when it lists every validator of the genesis `committee.yaml`.
  A map that lists fewer is installed and put on the start line as before, the edit goes on with a warning, and `network-config` gets no `committee_peers`, so the node starts instead of exiting at epoch 0.
  As at setup, only the map's first-level keys count, and an entry for this node with other network keys than its `node-info.yaml` leaves the map out too.
- `--set trusted_nodes=` refuses, besides the shapes it refused before, a `network_address` that is a DNS name (`/dns`, `/dns4`, `/dns6`, `/dnsaddr`), uses TCP or is no multiaddr, naming the line and the entry; the node would never dial a hub given by name, and stops at start on a malformed address.
  It also refuses worker ids other than those of the node's workers, and a map the installed release's parser rejects, quoting the node's reason; a map with CRLF line ends or a byte order mark, which it refused before, is taken.
  A quoted field name (`"primary":`) is taken, and UDP port 0, which the node never dials, is refused; so is a DNS name on the line after `network_address:` in a bootstrap peers map.
  `--set bootstrap_peers=` (and the menu and the Node Manager UI path that reach it) refuses the same addresses before the node's parse check, which takes them.
  The shape check now lives in `lib/common.sh`, shared with setup-node.
- On mainnet `--set gateway_upstream=<list>` refuses a host whose `/etc/caddy/Caddyfile` holds the public RPC site's `tn-rpc` block (its `# >>> tn-rpc >>>` line): `this host serves the public RPC site (install-caddy.sh rpc-enable), and on mainnet a node is fronted by that site or by a worker gateway, not both: run sudo bash <dir>/install-caddy.sh --phase=rpc-disable first`.
  Nothing is written; `gateway_upstream=off` is never refused for it, and testnet and devnet keep the behaviour of before.
  On every network a list is also refused while `NETWORK` is set more than once in `.node-meta` (`NETWORK is set more than once in .node-meta; remove the extra lines first`), rather than read as another network.
- The mainnet refusal of `0.0.0.0` in `4) RPC access` names the way a validator's RPC goes public instead: `a mainnet node keeps its RPC on 127.0.0.1. A mainnet validator's public RPC is its worker gateway: run setup-gateway.sh on a separate host, then on this host sudo bash <dir>/firewall-setup.sh --enable --gateway-from <gateway IP> (gateway_upstream is refused until ufw lets the gateway host in) and then sudo bash <dir>/edit-config.sh --set gateway_upstream=<gateway IP>. ...`.

### check-node 2.2.2

- With `P2P_COMMITTEE=on` in `.node-meta` and the allowlist timer's unit file gone, which is an `off` that did not finish, check-node reports one error and checks nothing else of the allowlist: `P2P committee mode is on in .node-meta, but a --p2p-committee off did not finish (the allowlist timer is gone; ...)`.
  The line says whether table `inet tn_p2p_allow` is still loaded, is gone, or could not be checked, and the fix it names is `firewall-setup.sh --p2p-committee off`, which finishes the `off`; a `sync` refuses in that state.
- Fix for nodes that advertise a worker gateway (`RPC_ADVERTISED_VIA=gateway` in `.node-meta`), on every network.
  The public RPC block probed https and wss through a Caddy site such a node does not have, warned that there was no `tn-rpc` vhost, and named `rpc-enable`, which refuses while the advertisement exists.
  It now prints `public RPC: https://<name>/ (the worker gateway's, RPC_ADVERTISED_VIA=gateway; no Caddy site on this host)`, compares worker 0 in `node-info.yaml` with `https://<name>/` and no WebSocket URL (a mismatch names `rpc-advertise --rpc-domain <name>`), and asks `GET https://<name>/health` once, with the options of `rpc-advertise`'s own check.
  A 200 is `public RPC: OK`. A name that does not resolve and is the node's default name (`tn_rpc_default_host`, when the library has it) gets a warning that its A record comes from the TAO, with the handoff and the route to a name of one's own; another such name gets `fix: point the A record of <name> at your worker gateway's static IP`; any other answer names `bash setup-gateway.sh --status` on the gateway host.
  It never probes wss or names `rpc-enable` there, and, like the rest of the block, it only warns: no health issue, no change to the exit code.

### check-node 2.3.0

- Fix for verdicts of healthy on a node that is not (this repository's #95).
  These now count as issues: the network comparison that did not run (a reference RPC on another chain, or a failed probe; not with `--no-network`), more than 5 service restarts, a local RPC that is `DOWN` or has `eth_chainId` `DISABLED`, and a consensus tip older than the stale threshold (60 s).
- A reference RPC that serves another chain is refused with an error (`<rpc> serves chain <X> (<name>), not chain <Y> (<network>) -- the network comparison is refused`), not skipped with a warning.
  On mainnet the default reference RPC, `https://rpc.telcoin.network`, serves chain 2017 until mainnet launches, so a mainnet run needs `--network-rpc <mainnet RPC>` or `--no-network`.
- The full check exits 1 when it found issues and 0 when it found none; before, it exited with 0 whatever it found. `--audit` keeps its exit status.
- New `--json`: the report goes to stderr and one JSON object goes to stdout at the end: `event`, `ok`, `exit`, `verdict` (`healthy`, `catching-up`, `issues`, or `aborted` when the run ends before the verdict), `health_issues`, `script_version`, `network`, `expected_chain_id`, `network_queried`, `network_rpc`, `network_chain_id`, `network_wrong_chain`, `network_probe_failed`, `service`, `service_active`, `restarts`, `local_rpc`, `local_rpc_mode`, `local_chain_id`, `consensus_block`, `consensus_tip_age`, `consensus_tip_stale`, `evm_lag`, `catching_up`, `gateway_only`, `address` and `skipped_checks` (a list). Every field is present; block numbers and lags are strings, and a value the run did not reach is `null`.
  `--json` does not apply to `--audit`.

### prepare-stake 2.1.0

- New `--network <testnet|mainnet|devnet>` (this repository's #95).
  Without the flag and without a `NETWORK` record in `.node-meta` the run exits 1; before, it took testnet. A flag that differs from the record exits 1, and a host recorded for mainnet refuses another network.
  `--rotate-address` reads the registry of the recorded network.
- The local node's `eth_chainId` is read and compared with the network's chain id: a different chain exits 2, and a local RPC that does not answer is a warning.
- New `--skip-simulation`.
  Without it, a `stake()` simulation that did not run (an RPC error, a timeout or a malformed answer) ends `Not ready: the simulation did not run` with exit 3; before, it warned and ended with exit 0 and `Ready to stake`.
  With it, the simulation is skipped with a warning and the commands are printed.
- The JSON output gains `local_chain_id`, and `simulation` can be `skipped`.

### lib/tn-heartbeat 2.2.0

- When the RPC answers but the tn namespace does not (`tn_nodeMode` or `tn_latestConsensusHeader` missing or unreadable), an up heartbeat's reason ends with ` (consensus check unavailable)`, and the webhook JSON `mode` field reads `<mode> (consensus check unavailable)` (this repository's #95).
  Down reasons do not change, and the state file keeps the plain mode.
  update-scripts says when the heartbeat runner changed; refresh it then.

### install-caddy 2.2.2

- On mainnet `rpc-enable` refuses a node that runs admission closed, as a validator does: `This mainnet node runs admission closed, as a validator does. A mainnet validator's RPC is served by its worker gateway, never by a Caddy site on the validator. Advertise the gateway with --phase=rpc-advertise --rpc-domain <name>. Nothing was changed.`
  When `.node-meta` already records the gateway's URL (`RPC_ADVERTISED_VIA=gateway` and `PUBLIC_RPC_URL`), as after a mainnet keygen, it names it instead of the `Advertise ...` sentence: `node-info.yaml already advertises https://<name>/ for the worker gateway; --phase=rpc-advertise --rpc-domain <name> changes the name.`
  It comes before the refusals over a gateway site or a gateway advertisement, whose advice (`rpc-unadvertise`) would only take the validator's URL away, and before the stake is read.
- On mainnet `rpc-enable` refuses a node fronted by a worker gateway: `GATEWAY_UPSTREAM=<list>: a worker gateway fronts this node, and on mainnet a node is fronted by a gateway or by this host's public RPC site, not both. Run edit-config.sh --set gateway_upstream=off first. Nothing was changed.`
  It too comes before the stake is read; testnet and devnet keep the behaviour of before for both refusals.
- On every network the refusal over a gateway advertisement names the URL and both of its writers: `node-info.yaml advertises https://<name>/ for a worker gateway (RPC_ADVERTISED_VIA=gateway, written by key generation on mainnet or by rpc-advertise). Run --phase=rpc-unadvertise first to serve a public RPC site here. Nothing was changed.`
  Both refusals that quote the recorded URL name a bare host with its `/`, as `node-info.yaml` holds it, and a URL with a path as `.node-meta` records it, with no `/` added.
- On mainnet, `rpc-advertise` on a host with no node service yet, such as one with only the mainnet keys of OPERATOR.md section 2.12, writes the record when `https://<name>/health` does not answer 200 from the host, with a warning instead of the refusal: `https://<name>/ is not verified: GET https://<name>/health from this host got <what> instead of 200, and this mainnet host has no node service yet, so nothing can answer before the node and its gateway run. The record is written anyway; check-node.sh verifies it later.`
  The run lists `https://<name>/ not verified` among its open items. On testnet and devnet, and on a mainnet host with a node service, the check still refuses, and no flag skips it.
- `rpc-unadvertise` on a mainnet node that runs admission closed warns `This validator now advertises no RPC URL, so other nodes cannot forward transactions to it until one is set again (--phase=rpc-advertise --rpc-domain <name>).`, unless the clear failed and `node-info.yaml` still holds the URL.
  It does not put the default name back.

### migrate-node-naming 2.0.1

- A P2P source list the kill switch set aside (`P2P_PER_SOURCE=off`) is not applied when the migration opens the P2P ports: both ports open to every source, as `firewall-setup.sh` leaves them.
- The allowlist resync after the migration names the command that works in each state: `--p2p-committee sync --accept-floor-shrink` when the floor kept addresses the files no longer hold (`sync` exit 4), `--p2p-committee off` when an `off` did not finish (exit 5), else `--p2p-committee sync`.

### lib/common 2.2.8

- New `tn_committee_peers_check DATA_DIR MAP`: rc 0 when every validator under `authorities` in `DATA_DIR/genesis/committee.yaml` is a key of the top-level map of the peers map MAP (YAML in block or flow style, JSON included) and MAP's entry for this node, if it has one, carries the primary and worker network keys of `DATA_DIR/node-info.yaml`; else rc 1 with one line that names the gap (a count and the first three keys), the entry, the line it does not read, or why the check could not run.
  It reads the files as the service user, since they sit in the data dir that user writes.
  setup-node and edit-config call it before every render of `committee_peers` and list it in their library checks.
- New `tn_trusted_nodes_shape_ok FILE`, the trusted nodes map's shape check, moved here from edit-config so setup-node runs the same one, and new `tn_map_addr_check FILE`, which it calls.
  `tn_map_addr_check` refuses a `network_address` that is not `/ip4/<address>/udp/<port>/quic-v1` or the same with `/ip6`, with an optional `/p2p/<peer id>`: a DNS name (`/dns`, `/dns4`, `/dns6`, `/dnsaddr`), which the node keeps and never dials because it does not resolve names, a `/tcp` address, which it does not dial either, and a value the node stops on.
  Each refusal names the line, the entry's BLS key shortened and the address; both scripts list the two functions in their library checks.
- New `tn_trusted_nodes_node_check SPEC FILE`: the release of SPEC parses a trusted nodes map as a `--bootstrap-peers` value, its workers turned into a list; and `tn_local_worker_count DATA_DIR`, the number of workers `node-info.yaml` lists (1 before there is one), which `tn_trusted_nodes_shape_ok FILE [WORKERS]` now takes.
- New `readonly TN_MAINNET_KEYGEN_ENABLED=1` and `tn_mainnet_keygen_enabled`: while `TN_MAINNET_ENABLED` is 0, they open setup-node's mainnet keygen and nothing else; at 0 that keygen is refused as before.
- New `tn_keys_network_ok WANTED [META]`: rc 1 when `.node-meta` records `NETWORK=mainnet` and WANTED is another network (the reason on stderr), rc 2 when `NETWORK` is set more than once, else rc 0; setup-node lists it in its library check.
- New `tn_rpc_default_host KEY`: prints the default advertised RPC name for the base58 BLS public key KEY, `v`, then its first five characters lowercased, then `.telcoin.network` (a key starting `pDmpE` gives `vpdmpe.telcoin.network`), and returns 1 with nothing printed when KEY is not 131 characters long, or 132 starting with `2`, or holds a character outside the base58 alphabet.
  The alphabet is spelled out rather than written as bracket ranges, so the locale cannot widen it.
  setup-node lists it, with `tn_node_info_field` and `tn_node_info_rpc`, in its library check; check-node calls it only when the library has it.

### lib/common 2.2.10

- Pins `tn-p2p-allow-sync` v0.1.3: `TN_P2P_ALLOW_VERSION` moves from v0.1.2 and `TN_P2P_ALLOW_TARBALL_SHA256` to `bb5e28e8e46f7b62ded70e10d02a90e6ac31e168d3b28ae45b6613efd6a15531`, the hash on the tarball's line of the release's signed `SHA256SUMS`.
  v0.1.3 keeps the keys a swarm with a bad key omits, fails a far-regressed epoch instead of keeping it stale, marks every early exit and bounds the `nft` child, and validates only the snapshot fields the decision reads (tn-p2p-allow-sync #21, #20, #15 and #14).
  Its `SHA256SUMS.asc` is signed by the key in `lib/release-keys/MavenRain.asc`; `firewall-setup.sh --p2p-committee sync` and `on` install it on a validator that runs v0.1.2.

### Node Manager UI 2.1.4 and install-ui 2.1.1

- The setup wizard's finalize request takes an optional `genesis_dir`: an absolute path of letters, digits, `.`, `_`, `/` and `-`, with no `..`, checked as `data_dir` is.
  An empty value counts as absent; a value that breaks the rule is refused with HTTP 400.
  The server passes it to the helper as `TN_SETUP_GENESIS_DIR`, for finalize only; keygen ignores it.
- The helper checks the value with the same rule (`invalid genesis directory: ...`) and passes `--genesis-dir <dir>` to finalize when setup-node takes the flag.
- install-ui adds `TN_SETUP_GENESIS_DIR` to the `env_keep` list of the sudoers file it writes, so the value reaches the helper.
  Run `sudo bash ui/install-ui.sh --update` when update-scripts prints it.
- `ui/telcoin-ui-helper.sh` has no version line of its own; it changes with the UI.

### install.sh and update-scripts 2.2.2

- After it verifies the release, `install.sh` compares its serial with the installed `~/telcoin-node-scripts/MANIFEST`. It refuses an older serial, the same serial with a different manifest (the message then names support@telcoin.org) and an installed record without a readable serial, with a message that names both releases and serials and says `Nothing was changed.`; `--allow-older` (or `TN_ALLOW_OLDER=1`) installs with a warning instead. A newer serial, or the same release again, installs as before; with no installed record it says so and installs.
- `update-scripts.sh` warns when there is no installed `MANIFEST` to compare the serial with; it passed without a word before.
- When this release is published, `https://install.telcoin.network/<tag>/install.sh` serves it and every earlier signed release, each with its `MANIFEST` and `MANIFEST.asc` at `/<tag>/`. The publish workflows refuse a tag that no release key signed, an expired release and a serial below the live site's, and never overwrite a published AWS template (this repository's #94).

### setup-gateway 2.4.0

- `setup-gateway.sh --enable --no-redirect-queries`, on every network, enables a worker gateway with no query endpoint, for a gateway host that cannot reach one, such as the gateway of a validator that sits behind a firewall and takes bridge transactions (OPERATOR.md section 4.15).
  `--enable` needed `--redirect-queries <url>` before; it now takes one of the two, never both.
  The gateway then forwards every call to the node's worker, reads included, and a batch that mixes submissions with reads goes whole to the worker.
  It refuses methods that start with `tn_`, `debug_`, `trace_` or `admin_` with `403` and JSON-RPC error `-32011` (`method not allowed through this gateway`), and while the worker is not ready every call gets `503` / `-32000`, not only submissions.
- The scripts warn that no query is redirected: `No query is redirected (--no-redirect-queries): the worker gateway forwards every request to the node's worker at http://<host>:<port>, reads included. It still refuses tn_, debug_, trace_ and admin_ methods.`
  The enable prints it in the summary before it asks, with `--yes` too, and in `--json` mode inside the summary's one `warn` event; every `--refresh` that goes through prints it again, also when nothing had to change.
  The first line of `--status`, and the last lines of an enable or a refresh that changed something, say `for every call (no query redirect)` where a gateway with a query endpoint has `queries to <url>`, and the `--status` line for a worker that is not ready ends `every call gets 503 until it is.`
- `gateway.meta` keeps `REDIRECT_QUERIES=` with an empty value (no new key: `GATEWAY_META_VERSION` stays 1, and a file without the line is still refused), the unit passes no `--redirect-queries`, and `--status --json` gives `"redirect_queries":null`.
  To go back to a query endpoint, run `--enable` again with `--redirect-queries <url>` and the full set of options.
- A gateway enabled with `--redirect-queries` sees no change: its unit is byte for byte what it was, so `--refresh` does not restart it.
- `lib/gateway.sh` 2.4.0 holds the change, and `setup-gateway.sh` 2.4.0 needs it: against an older library it stops with exit 2 and names `update-scripts.sh`.
- `setup-gateway.sh` 2.3.0 and `lib/gateway.sh` 2.3.0, also in this release, added `--rate-limit-submissions N`, the submissions a second the gateway keeps for single `eth_sendRawTransaction` calls out of its global bucket (300 by default, `0` turns the reservation off; OPERATOR.md section 4.15).

### update-node 2.2.0

- From the stop of the node unit (`wait_for_service_stopped`) to its start (`start_service`), update-node ignores a terminal hang-up (SIGHUP, a dropped SSH session), so the run completes (#96).
  When the run still ends in that window (TERM, INT, an internal failure), the EXIT trap puts the previous binary and launch files back from the backups the run took, reloads systemd and starts the unit before it writes any output, then prints `<unit> was stopped by this run, which ended before starting it again (rc N); it is started again on the previous files. The pending update is kept: run sudo ./update-node.sh again to apply it.` (an `error` event before `done` with `--json`; the exit code does not change).
  When the previous binary cannot be put back, the unit stays stopped, as a rollback leaves it, and the error reads `<unit> was stopped by this run and the previous binary could not be put back, so it stays stopped. Recover manually: <restore commands> && sudo systemctl start <unit>`.
  When a launch file cannot be put back, a warning says that the unit may run with a launch file this run wrote.
  After a one-way update reached its first start (the storage migration marker), nothing is put back and the new release's files are started. The pending update is kept in every case.
- New `installed_binary_version`: with no version marker, update-node runs `/opt/telcoin/telcoin-network --version` (under `timeout 20` where `timeout` exists), takes the release from its `Version:` field, else the first `x.y.z` it prints, and logs `No version marker is recorded; the installed binary reports vX.Y.Z.`
  When the running release is still unknown, mainnet refuses the update for a binary and a Docker install (`The running release is not recorded and could not be read from the installed binary, so whether <new> is older cannot be checked; on mainnet that is refused. Nothing was changed.`, for Docker `The running release is not recorded (no release tag for the running image), ...`) and prints a line that says how to record the release; `--allow-downgrade` does not lift it. Testnet and devnet keep the warning and go on.
  With `--json` the refusal is an `error` event, then one `done` with the phase, `"downgrade":false` and `"storage_downgrade":false`.
- New `apply_recheck`: every apply path (interactive source and Docker, `--json` source and Docker) runs the floor check and the downgrade check again first, before any backup, epoch wait or stop, since a scripts update can raise the floor after prepare and another apply can change the running release.
  A refusal keeps the pending update and prints the same message as prepare; with `--json`, one `error` event and one `done` with `"phase":"apply"`.
  A testnet downgrade prepared with `--allow-downgrade` needs `--allow-downgrade` again at apply.
- The source apply paths back up the launch files before the epoch wait and the stop, so the stopped window holds only the install, the re-render and the start.

### lib/common 2.2.11

- Both node unit forms of `_tn_node_unit_text` (binary and Docker) carry `OnFailure=telcoin-heartbeat.service` directly after `StartLimitBurst=5`.
  A start-limit hit (five failed starts in 60 s) or any other failed stop starts the alerts add-on's heartbeat run at once, which pushes the node's state and the unit's `Result`.
  Without the alerts add-on that unit does not exist: systemd logs one `Failed to enqueue OnFailure= job` line per failure, and nothing else happens.
  An installed node gets the line the next time update-node applies an update, since apply writes the unit again from `.node-meta`.
- New `_tn_epoch_stop_allowance`: `TN_EPOCH_STOP_ALLOWANCE` when it is a whole number of 1-9 digits, else 180. `_tn_epoch_timing` adds it to a derived or default margin for the stop itself (`TimeoutStopSec` up to 120 s), the post-stop backup and re-render, and the data dir open; a `TN_EPOCH_MARGIN` from the environment gets none, and `TN_EPOCH_STOP_ALLOWANCE=0` restores the bare margin.
  The 6 h epoch of mainnet and testnet gives a margin of 480 s (was 300), a 12 h epoch 780 (was 600), a 7-day epoch 1080 (was 900), and no epoch length 480 (was 300); settle is unchanged.
  When the allowance applies, the timing sentences end `The margin includes the 180s stop-and-start allowance (TN_EPOCH_STOP_ALLOWANCE).` (`_tn_epoch_allowance_text`).

### lib/alerts 2.1.1 and lib/tn-heartbeat 2.2.1

- The heartbeat runner's state read (the `ExecStartPre` that lib/alerts writes) adds `-p Result`, so the state carries the node unit's `Result`.
- lib/tn-heartbeat names that result in its down reasons when it is set and is not `success`: `service telcoin restarted after a failure (NRestarts N, result start-limit-hit)` and `service telcoin inactive (failed, result start-limit-hit)`. A `Result` of `success` adds nothing.

### lib/common 2.2.12, lib/gateway 2.4.1 and Node Manager UI 2.1.5

- lib/common pins the mainnet chain configs of telcoin-network `v1.0.0` (commit `b70e685c1d88cdf3a9d2fdcd40431bbf0cab61a0`), the first mainnet release: `MAINNET_CHAIN_CONFIGS_TAG` is `v1.0.0`, and `MAINNET_GENESIS_SHA256`, `MAINNET_COMMITTEE_SHA256` and `MAINNET_PARAMETERS_SHA256` hold one sha256 each, of `chain-configs/mainnet/genesis.yaml`, `committee.yaml` and `parameters.yaml` at that tag.
  `MAINNET_BOOTSTRAP_SERVERS_SHA256` is the sha256 of `chain-configs/mainnet/bootstrap_servers.yaml` there, so a mainnet node given no `--bootstrap-peers` map gets the pinned file, and `MIN_SOURCE_VERSION_MAINNET` is `1.0.0`, so a mainnet ref older than `v1.0.0` is refused.
- lib/gateway pins the mainnet worker-gateway image of that release: `GW_MAINNET_IMAGE_PIN` is `ghcr.io/telcoin-association/tn-worker-gateway@sha256:0acca824b63816ca0bef75a34a0d840765211202f559b1990bfa2e8af240610a` and `GW_MAINNET_PIN_RELEASE` is `v1.0.0`; `tools/check-gateway-pin.sh` passes for it and for the testnet pin.
  `setup-gateway.sh --enable` on mainnet takes that image.
- The mainnet switch is flipped in all three places: `readonly TN_MAINNET_ENABLED=1` in lib/common, `TN_MAINNET_ENABLED = True` in `ui/server.py` and `const SETUP_MAINNET_ENABLED = true;` in `ui/static/index.html`.
  Option 2 of the network menu sets up mainnet with no `(coming soon)` and no `Mainnet has not launched yet.`, `--json --network mainnet` runs, and the Node Manager UI's setup wizard offers mainnet.
  Finalize, the interactive install and the Node Manager UI are no longer refused on mainnet by the switch, and `setup-gateway.sh` no longer by an empty mainnet pin.
  `TN_MAINNET_KEYGEN_ENABLED` stays 1 but matters only while `TN_MAINNET_ENABLED` is 0 (`setup_mainnet_keygen_only`), so a mainnet keygen is an ordinary keygen, with every install method.
- Setup, finalize and edit-config's menu 13 fetch the mainnet chain configs from `v1.0.0` and check them against the pins.
  A mainnet release install checks the release's chain-config lines against the pins, and a mainnet Docker install or image change is no longer refused for want of pins (`tn_docker_network_ok`).
- The binary in the `v1.0.0` release tarball passes `tn_release_version_ok` for mainnet `v1.0.0` (version 1.0.0, no build features), and the image `ghcr.io/telcoin-association/tn-mainnet@sha256:e9999772de1280988db1720ec9731aaa03a8af19b75ab8459fc20daecdb0a1f4` passes `tn_docker_image_network_ok mainnet`.

## New keys, flags and exit codes

| Key, flag or exit code | What it is |
|---|---|
| `.node-meta` `P2P_PER_SOURCE` | `off` after `--p2p-committee off` on a host with `P2P_ALLOW_FROM`: the P2P ports stay open to every address and the list only feeds the committee allowlist; `--p2p-from` or `--p2p-anywhere` removes it |
| `firewall-setup.sh --p2p-committee sync --accept-floor-shrink` | Captures a smaller floor on purpose, for a hub taken out of the trusted nodes map; no script passes it for you |
| `firewall-setup.sh --p2p-committee sync` exit 4 | Synced with the floor it had, because a new capture would drop addresses |
| `firewall-setup.sh --p2p-committee sync` exit 5 | Refused because an `off` did not finish; a rerun of `off` finishes it |
| `TN_MAINNET_KEYGEN_ENABLED` in `lib/common.sh` | 1: opens setup-node's mainnet keygen, and nothing else, while `TN_MAINNET_ENABLED` is 0 |
| `.node-meta` `RPC_ADVERTISED_VIA=gateway` from key generation | A mainnet keygen writes it with the default name, or in validator posture with the operator's own gateway name; before, only `rpc-advertise` wrote it. Setup leaves it and the `PUBLIC_RPC_*` and `PUBLIC_WS_URL` keys alone when it writes the service |
| Keygen `done` field `advertised_rpc` | `{"http":"<url>","via":"gateway","default":true\|false}`, on a mainnet keygen that recorded a URL for the worker gateway; `default` is false for the operator's own name |
| `setup-node.sh --json --phase=finalize --genesis-dir <dir>` | Finalize takes its chain configs from `<dir>`, checked against the pins, and fetches nothing; without it finalize gets the pinned files itself |
| `TN_CRED_HEALTH_SECS` at finalize | Seconds a `--json` finalize waits after the start for the unit to be active and its RPC to answer (default 300) |
| UI finalize field `genesis_dir`, helper variable `TN_SETUP_GENESIS_DIR` | The directory the helper passes to finalize as `--genesis-dir`; install-ui keeps the variable through sudo |
| `check-node.sh` exit 1 | The full check found one or more issues; 0 when it found none. Before, it exited with 0 whatever it found. `--audit` keeps its exit status |
| `check-node.sh --json` | The report on stderr and one JSON object on stdout at the end, with `verdict` (`healthy`, `catching-up`, `issues` or `aborted`), `exit`, `health_issues` and the values the checks read; not with `--audit` |
| `prepare-stake.sh --network <testnet\|mainnet\|devnet>` | The network to check. It must match `NETWORK` in `.node-meta`; with neither, the run exits 1 |
| `prepare-stake.sh --skip-simulation` | Skips the `stake()` simulation with a warning and prints the commands |
| `prepare-stake.sh` exit 3 with `Not ready: the simulation did not run` | The simulation got an RPC error, a timeout or a malformed answer; before, a warning and exit 0 |
| `prepare-stake.sh --json` field `local_chain_id`; `simulation` value `skipped` | The local node's chain id; `skipped` after `--skip-simulation` |
| Heartbeat webhook `mode` `<mode> (consensus check unavailable)` | The RPC answered but the tn namespace did not; an up reason ends with the same note |
| `install.sh --allow-older`, or `TN_ALLOW_OLDER=1` | Installs a release the serial check refuses (an older serial, the same serial with a different manifest, or an installed record without a readable serial), with a warning instead of the refusal |
| `setup-gateway.sh --enable --no-redirect-queries` | Enables the worker gateway with no query endpoint: the worker gets every call, reads included, and `tn_`, `debug_`, `trace_` and `admin_` methods get `403` (`-32011`). Takes no value; given in place of `--redirect-queries <url>`, never with it |
| `gateway.meta` `REDIRECT_QUERIES=` with an empty value; `--status --json` `"redirect_queries":null` | A gateway with no query endpoint. The key is still required, and `GATEWAY_META_VERSION` stays 1 |
| `TN_EPOCH_STOP_ALLOWANCE` | Seconds a derived or default restart margin adds for the restart itself (default 180; `0` turns it off); a `TN_EPOCH_MARGIN` you set gets none |

## Refusals and warnings you may now see

| Message (shortened) | What to do |
|---|---|
| `--install-method <method> cannot install a mainnet node yet: before genesis no mainnet release, image or source tag can be verified. ...` (mainnet keygen while `TN_MAINNET_ENABLED` is 0) | Generate the keys with `--install-method existing --binary-path <binary>` (OPERATOR.md section 2.12). |
| `Refusing the node binary at <path>: it is not a mainnet build (This build has the features <features>; a mainnet build has none.) ...` | Build `telcoin-network` with no build features (`cargo build -p telcoin-network --bin telcoin-network --release --locked`) and pass that binary. |
| `This host is recorded for mainnet (NETWORK=mainnet in <.node-meta>, written before keygen makes mainnet keys), and a mainnet BLS key must never be used on another network, so a <network> node is refused here. ...` | Finalize this host with `--network mainnet`; set up the testnet or devnet node on another host. |
| `Could not derive the default RPC name from bls_public_key in <node-info.yaml> (...)`, `keytool set-rpc failed (rc <n>: ...)`, `After keytool set-rpc, worker 0 of <node-info.yaml> reads ...` or `Could not record <url> for your worker gateway: ...` (mainnet keygen, warnings) | The keys are fine. Set the URL later with `install-caddy.sh --phase=rpc-advertise --rpc-domain <name>` (OPERATOR.md section 2.12). |
| `--rpc-http <url> is refused: a mainnet validator's RPC URL (admission closed) is its worker gateway's, and must be https://. ...` (keygen, finalize, interactive setup) | Pass `--rpc-http https://<name>/` or `--rpc-domain <name>`. |
| `--rpc-ws <url> is dropped: on a mainnet validator (admission closed) ...` (keygen, warning) | Nothing: the worker gateway serves HTTPS only. |
| `This mainnet node runs admission closed, as a validator does. ...` (`install-caddy.sh rpc-enable`) | Run the worker gateway on its own host and advertise it (OPERATOR.md section 4.15); serve a public RPC site from a node that is not a validator. |
| `GATEWAY_UPSTREAM=<list>: a worker gateway fronts this node, ...` (`install-caddy.sh rpc-enable`) | `edit-config.sh --set gateway_upstream=off` first, if this node is to serve the site. |
| `this host serves the public RPC site (install-caddy.sh rpc-enable), and on mainnet ...` (`edit-config.sh --set gateway_upstream=`) | `install-caddy.sh --phase=rpc-disable` first. |
| `https://<name>/ is not verified: ...` (`install-caddy.sh rpc-advertise` on a mainnet host with no node service, warning) | Run `check-node.sh` once the node and its gateway run. |
| `This validator now advertises no RPC URL, ...` (`install-caddy.sh rpc-unadvertise`, warning) | Advertise a name again with `rpc-advertise --rpc-domain <name>`. |
| `--network <network> differs from NETWORK=<recorded>, which keygen recorded in <.node-meta>: ...` (finalize) | Finalize with `--network <recorded>`. |
| `finalize needs the keys keygen made, and <path> is missing ...` (finalize) | Put the keys back from your backup, or run `--phase=keygen` first. |
| `The stored passphrase credential <cred> does not decrypt on this host, ...` (finalize) | Store the passphrase again (OPERATOR.md section 2.12), then run finalize again. |
| `The stored passphrase does not open the BLS key in <data dir> (keytool verify, exit <N>). ...` (finalize) | Store the passphrase the keys were made with, or put back the keys that go with the stored one. |
| `keytool verify could not run (exit <N>: <first line>); nothing was written.` (finalize) | Fix what the first line names, then run finalize again. |
| `PASSPHRASE_METHOD=stdin is recorded in <.node-meta>, and a plaintext passphrase file is not taken on mainnet: ...` (finalize) | Store the passphrase as an encrypted credential (OPERATOR.md section 2.12), then run finalize again. |
| `The <network> chain configs were refused (see above); nothing was copied. Finalize can also take --genesis-dir <dir>, ...` or `Could not get the <network> chain configs (see above). Finalize can also take --genesis-dir <dir> ...` (finalize) | Fix the cause the warning above names, or pass `--genesis-dir <dir>` with the three files at the pinned tag. |
| `<service> did not hold after the start (stopped)` or `(no RPC within <N> s)` (finalize) | Read `journalctl -u <service> --no-pager -n 50`. The unit stays installed and enabled. |
| The installer names the installed and the downloaded release and their serials, then says `Nothing was changed.` and names `--allow-older` | Nothing was installed. For the same serial with a different manifest, write to support@telcoin.org. To go back to an older release on purpose, run the installer again with `--allow-older`. |
| `<rpc> serves chain <X> (...), not chain <Y> (...) -- the network comparison is refused` (check-node) | Pass `--network-rpc <URL>` with an RPC for the node's chain, or `--no-network`. On mainnet the default RPC serves chain 2017 until mainnet launches. |
| A refusal that names `--network` (prepare-stake, exit 1: no `--network` and no `NETWORK` in `.node-meta`, a `--network` that differs from it, or another network on a host recorded for mainnet) | Pass `--network` with the network the node runs on. |
| The local node serves another chain than the network's (prepare-stake, exit 2) | Check `NETWORK` in `.node-meta` and the node's chain configs. |
| `Not ready: the simulation did not run` (prepare-stake) | Run it again once the network RPC answers, or pass `--skip-simulation`. |
| `No query is redirected (--no-redirect-queries): the worker gateway forwards every request to the node's worker at ..., reads included. ...` (`setup-gateway.sh --enable` and `--refresh`, warning) | Nothing, when the gateway is meant to run without a query endpoint. To give it one, run `setup-gateway.sh --enable` again with `--redirect-queries <url>` and the full set of options. |
| `give --redirect-queries <url> or --no-redirect-queries, not both` (`setup-gateway.sh --enable`) | Give one of the two. |
| `give --redirect-queries <url> (where the gateway sends every call that is not a submission), or --no-redirect-queries to send every call to the worker` (`setup-gateway.sh --enable`; it used to name `--redirect-queries` alone) | Give `--redirect-queries <url>`, or `--no-redirect-queries` for a gateway with no query endpoint (OPERATOR.md section 4.15). |
| `The running release is not recorded and could not be read from the installed binary, so whether <new> is older cannot be checked; on mainnet that is refused. Nothing was changed.` or `The running release is not recorded (no release tag for the running image), ...` (update-node, mainnet) | Binary or source install: write one line `vX.Y.Z`, the running release, to `/opt/telcoin/telcoin-network.version` (root, 0644). Docker: set `RELEASE_TAG` and a matching `DOCKER_IMAGE_DIGEST` in `.node-meta`, or run the image by a `<repository>:<release tag>` reference. Then run the update again. |
| `<ref> is older than v<floor>, ...` or `... is older than the running ...: downgrades are refused.`, now also at apply (update-node) | The prepared update is kept. Discard it and prepare a supported release, or on testnet pass `--allow-downgrade` at apply too. |
| `<unit> was stopped by this run, which ended before starting it again (rc N); it is started again on the previous files. The pending update is kept: run sudo ./update-node.sh again to apply it.` (update-node, warning; an `error` event with `--json`) | Nothing for the node, which runs the previous files. Run the update again to apply it. |
| `<unit> was stopped by this run and the previous binary could not be put back, so it stays stopped. Recover manually: ...` (update-node) | Run the commands the message names; they put the backed-up binary back and start the unit. |
| `service telcoin inactive (failed, result start-limit-hit)` (alerts add-on push) | The node failed five starts within 60 s. Fix the cause from `journalctl -u telcoin`, then `sudo systemctl reset-failed telcoin && sudo systemctl start telcoin` (OPERATOR.md section 9). |

OPERATOR.md section 9 lists the warnings about a bootstrap peers map that is left out of
`committee_peers` and the refusals of a trusted nodes map.

## Left open

- A trusted hub entry whose `/p2p` peer id does not match its `network_key`, or whose network key
  belongs to this node or another hub, passes both checks; the node refuses it only at start.
- A validator's key listed twice in the peers map with one copy written as a YAML escape sequence
  passes the duplicate check.
- `--json --status` reports `tool-missing` for an `off` that did not finish; the text output names
  the state.
- A `setup-node.sh` re-run still restarts the node without a rollback of its config. The checks
  above run before the restart; `edit-config.sh`, which does roll back, is the safer way to
  change hubs or peers on a running validator.
- `check-node.sh` does not flag a `committee_peers` left in `network-config` by an older script
  version.
- A hard kill or power loss during key generation can leave a stored passphrase with no keys; the
  next run says what it found and how to go on.
- The keygen does not warn about an execution address with a wrong EIP-55 checksum (the scripts
  have no keccak-256).
- The default name takes five characters of the BLS key, lowercased, so two keys can give the
  same name; nothing in the scripts detects that.
- `rpc-unadvertise` does not put the default name back. `rpc-advertise` with the default name
  does, once that name answers, or at once on a mainnet host with no node service yet.
- `check-node.sh` does not probe a gateway advertisement whose `.node-meta` has no
  `PUBLIC_RPC_DOMAIN`, as after a `--rpc-http` URL with an IP address, a port other than 443 or a
  path on a mainnet validator; it says so.
- The default name answers only once the TAO has created its A record and a worker gateway runs
  for it, from the mainnet gateway image this scripts release pins.
- The partner guide still says that `--p2p-committee off` puts the earlier rules back. It is
  updated with the release, because the published guide describes the released scripts.
