#!/usr/bin/env bash
# =============================================================================
# setup-node.sh -- Telcoin Network Node Setup
#
# Sets up a single, unified Telcoin Network node. Every node is provisioned
# validator-capable; the protocol decides a node's role on-chain from committee
# membership at each epoch. Anyone can run a full node; validating is optional
# (Telcoin Association approval + stake + on-chain activation). setup-observer.sh
# and setup-validator.sh are kept as deprecated shims that forward here.
#
# USAGE:
#   sudo bash setup-node.sh [public RPC options] [node flags]
#
# PUBLIC RPC (optional): serve https://<domain>/ + wss://<domain>/ through Caddy and
# advertise both in node-info.yaml (worker.rpc), from the first install. reth stays on
# 127.0.0.1; Caddy (install-caddy.sh, in this repo) is the only public edge.
#   --rpc-domain <hostname>  Public RPC on this DNS name (implies public). Use the node's
# network-gated: example hostname in the testnet domain, in the help text
#                            own public name, e.g. node7.adiri.telcoin.network; the
#                            dashboard, if enabled later, needs a different one
#                            (dashboard.<your-node-domain>). Point its A record at this
#                            server's INBOUND public IP, with TCP 80 + 443 open.
#                            On a mainnet validator (--admission closed) it is the name
#                            of its worker gateway instead: advertised as https only,
#                            with no WebSocket URL and no public RPC site on this host;
#                            its A record points at the gateway host's static public IP.
#   --public-ip <ip>         Inbound public IP the A record points at (NAT / multi-IP
#                            hosts); passed through to install-caddy.sh. In --json mode it
#                            is also the P2P public IP, as before. A value that is not an
#                            IPv4 or IPv6 address is ignored, with a warning.
#   --rpc-public [true]      Public RPC; needs --rpc-domain -- without one, RPC stays private
#                            and a warning prints the command to enable it later (no error:
#                            Node Manager UI releases before 1.9.0 send `--rpc-public
#                            true|false` and never a domain; 1.9.0 sends --rpc-domain when
#                            the operator picks Public, and never --rpc-public).
#                            `--rpc-public false` changes nothing.
#   --no-public-rpc          Private RPC (127.0.0.1 only), without the prompt.
# With none of these, interactive setup asks (Enter = private) and --json stays private.
# A mainnet node given no RPC URL advertises https://v<label>.telcoin.network/ (<label>:
# the first five characters of its BLS public key, lowercased) for its worker gateway.
# If DNS is not ready (or the enable fails), setup still completes, records the domain in
# .node-meta (PUBLIC_RPC_DOMAIN) and prints the install-caddy.sh command to finish later.
#
# RPC URLS (optional; --rpc-domain implies all four, so most installs pass none of them):
#   --rpc-http <url>         Worker HTTP RPC URL written to node-info.yaml at keygen
#                            (keytool --rpc-http) and published to the network. On a
#                            mainnet validator (--admission closed) it is its worker
#                            gateway's URL, https:// only.
#   --rpc-ws <url>           Worker WebSocket RPC URL for node-info.yaml (keytool --rpc-ws).
#                            Needs --rpc-http or --rpc-domain; alone it is ignored, with a
#                            warning. A mainnet validator advertises none: it is dropped,
#                            with a warning.
#   --public-rpc-url <url>   This node's public HTTP RPC address, recorded in .node-meta
#                            (PUBLIC_RPC_URL) for the UI and tooling; never sent to the network.
#   --public-ws-url <url>    The WebSocket counterpart, recorded in .node-meta (PUBLIC_WS_URL).
# --rpc-http and --public-rpc-url take an http:// or https:// URL, --rpc-ws and --public-ws-url
# a ws:// or wss:// one. Setup stops on a malformed URL and warns when one points at a
# private address (loopback, RFC 1918, .local, .internal, ...) that wallets cannot reach.
# Precedence: an explicit --rpc-http / --rpc-ws is written to node-info.yaml as given, and an
# explicit --public-rpc-url / --public-ws-url to .node-meta as given. Any of the four left
# out is derived from --rpc-domain <d>: https://<d>/ + wss://<d>/ for node-info.yaml,
# https://<d> + wss://<d> for .node-meta. Derived URLs reach keygen only when the keytool
# knows --rpc-http (otherwise a warning says they follow at enable time). Enabling public
# RPC after the node starts (install-caddy.sh --phase=rpc-enable) advertises the same
# https://<d>/ + wss://<d>/ and does not restart the node when node-info.yaml already
# holds them; an explicit URL that differs is replaced then (a warning says so up front).
#
# NODE BINARY. --install-method source|release|docker|existing picks how the node is
# obtained (interactive setup asks when it is not given).
#   --install-method release Download a signed release: SHA256SUMS signed by a key in
#                            lib/release-keys, the tarball and the release's chain-config
#                            hashes checked, the binary's --version checked before root
#                            installs it.
# network-gated: the testnet tag form, beside the mainnet one
#   --release-tag <tag>      The release to install or build: vX.Y.Z-adiri on testnet,
#                            vX.Y.Z on mainnet (--build-ref is the older name). Source
#                            builds take release tags only, never a branch or a commit;
#                            with --install-method docker it picks that release's image,
#                            by digest.
#   --allow-dirty            Testnet source builds, interactive only: discard local changes
#                            and untracked files in /opt/telcoin-source instead of stopping.
# Source builds run as the unprivileged tn-build account with its own Rust toolchain
# (rustup-init pinned by version and sha256); root only installs the result. Docker
# images run by digest from the network's repository. In a --json finalize run of a
# Docker install, --release-tag <tag> (that release's image, by the digest the signed
# release names) or --docker-image <repository>@sha256:<digest> naming another image
# than the one keygen recorded replaces it: once every other finalize input has been
# checked, it is checked and pulled as keygen's would be, and recorded in .node-meta
# before the config, the unit and the container. On mainnet a new image is named by
# --release-tag only (a digest alone is taken only for a release this node recorded).
# On mainnet an existing binary must be a mainnet build: its --version prints one empty
# "Build Features:" line. While this release does not offer mainnet, the one mainnet
# run it takes is the key generation ahead of genesis: --json --phase=keygen --network
# mainnet --install-method existing --binary-path <binary> --address <validator Safe>.
# It gets no chain configs and starts nothing; send node-info.yaml from the data dir,
# never node-keys/ or the passphrase, and finalize once the mainnet release is out.
#
# NODE FLAGS (optional). Setup asks the installed release whether it knows each flag
# given, and stops when it does not.
#   --bootstrap-peers <file> The peers the node dials at start, replacing the genesis
# network-gated: release named in the testnet tag form; require_node_flag asks the release on any network
#                            bootstrap servers (v0.15.0-adiri and later). The file holds
#                            a YAML or JSON map keyed by BLS public key; each entry is a
#                            node's primary and workers, as under p2p_info in its
#                            node-info.yaml. At most 64 KiB, and readable by other users
#                            (chmod 644): the map does not stay private. Every
#                            network_address is an IP address (/ip4 or /ip6, UDP, QUIC
#                            v1): the node does not resolve DNS names. Setup checks the
#                            map with the release's own parser and installs it,
#                            world-readable, as /etc/telcoin/bootstrap-peers.yaml; the
#                            start wrapper passes
#                            --bootstrap-peers "$(cat /etc/telcoin/bootstrap-peers.yaml)",
#                            so the file is read again at every start. Without it, on a
#                            network whose pinned chain-config tag keeps the bootstrap
#                            servers in bootstrap_servers.yaml (a pinned sha256 in
#                            lib/common.sh), that file is checked and installed instead.
#   --enable-state-export    Export each epoch's final execution state under
# network-gated: release named in the testnet tag form; require_node_flag asks the release on any network
#                            <datadir>/consensus-db/state_exports/epoch-N/ (v0.13.0-adiri
#                            and later). Each export is a full copy of the state, and
#                            without --state-export-keep none is ever deleted.
#   --state-export-keep <n>  Keep only the newest n exports, 1 to 999999; 2 or more keeps
#                            the previous export while the next one is written. Turns on
# network-gated: release named in the testnet tag form; require_node_flag asks the release on any network
#                            --enable-state-export as well (v0.15.0-adiri and later).
#   --admission open|grace|closed  The node's connection admission mode, written into the
#                            data dir's network-config (admission.mode Open, Grace or
#                            Closed) with trusted_nodes (see --trusted-nodes) and
#                            committee_peers from the bootstrap peers map (left out
#                            when there is none). The map goes in only when it lists
#                            every validator of the genesis committee, this node
#                            included, and its entry for this node holds the network
#                            keys of node-info.yaml: the node would stop at start on
#                            another map, so that is left out with a warning, and the
#                            node still dials it. Closed admits only the previous,
#                            current and next committees, the trusted nodes and the
#                            bootstrap peers; Grace enforces nothing beyond Open and
#                            differs only in the status the node reports. On a network
#                            whose pinned chain-config tag publishes them (a pinned
#                            sha256 in lib/common.sh), closed also trusts the nodes of
#                            trusted_nodes.yaml and the bootstrap servers of
#                            bootstrap_servers.yaml, and a genesis validator (its BLS
#                            key under authorities in the pinned committee.yaml) given
#                            no --bootstrap-peers takes committee_peers.yaml, the
#                            genesis validators' peer map, as its bootstrap peers map,
#                            so it dials the other validators at start and writes them
#                            as committee_peers. Needs a node release 0.17.0 or later:
#                            setup stops on an older one. Without --admission, and
#                            with no earlier choice recorded (see below), setup leaves
#                            the admission settings of
#                            network-config alone on every network, mainnet validators
#                            included. Mainnet validators are expected to run
#                            --admission closed, with their own hubs added by
#                            --trusted-nodes; on mainnet, closed with no trusted nodes
#                            at all gets a warning.
#   --trusted-nodes <file>|default|none  Your trusted hubs, given with --admission or over
#                            a recorded mode (see below): a YAML map keyed by BLS public
#                            key, each entry the node's primary {network_address,
#                            network_key} and its workers by id ({<id>:
#                            {network_address, network_key}}). At most 64 KiB, and
#                            readable by other users (chmod 644). Every network_address
#                            is an IP address (/ip4 or /ip6, UDP, QUIC v1): the node does
#                            not resolve DNS names. Setup checks the map's shape before
#                            anything is written (an entry pasted from a node-info.yaml,
#                            whose workers are a list, is refused) and keeps it,
#                            world-readable, as /etc/telcoin/trusted-nodes.local.yaml.
#                            The map the node runs with is
#                            /etc/telcoin/trusted-nodes.yaml, written into
#                            network-config under trusted_nodes: your entries, then on a
#                            closed install the published trusted nodes and bootstrap
#                            servers that your map does not name (your entry wins for a
#                            key in both), never this node's own key. Setup stops when
#                            the maps give one key two network keys, or one network key
#                            two keys, as the node would at start. default drops your
#                            entries and keeps the published ones; none trusts no node
#                            at all, the published ones included. Each is kept for the
#                            runs after it.
# In a --json finalize run, a flag left out is read back from what keygen recorded in
# .node-meta: BOOTSTRAP_PEERS_FILE for --bootstrap-peers, STATE_EXPORT for the two state
# export flags, ADMISSION_MODE for --admission and TRUSTED_NODES_LOCAL_FILE for
# --trusted-nodes (a host set up by an older release records TRUSTED_NODES_FILE
# instead, which is read once and then kept as TRUSTED_NODES_LOCAL_FILE). An
# interactive run over an earlier install reads the last two back the same way, and
# with an admission mode BOOTSTRAP_PEERS_FILE too (committee_peers comes from that
# map), so a re-run keeps the admission settings it does not name.
#
# BLS KEY PASSPHRASE (key generation). Interactive setup asks for it twice. A --json
# keygen takes it from standard input (--passphrase-stdin) or, as before, from the
# TN_BLS_PASSPHRASE environment variable, which setup removes from its own environment
# before it runs anything; giving both is an error. The passphrase may not be empty, hold
# a line break, or start or end with whitespace; on mainnet it needs at least 16 bytes.
#   --passphrase-stdin       Read the passphrase from standard input: one line, read
#                            once, without echo (a trailing CR is dropped).
#
# PASSPHRASE STORAGE. With systemd 250 or later the passphrase is kept only as a
# systemd credential, /etc/telcoin/bls-passphrase.cred (root 0600), encrypted by
# systemd-creds with the host key and, when the host has a usable TPM2, the TPM; the
# plaintext never lands on disk. Below systemd 250 (testnet and devnet only) it stays in
# the root-only file /etc/telcoin/bls-passphrase. Mainnet needs systemd 255 or later
# (Ubuntu 24.04 or later; Ubuntu 26.04 recommended).
#   --passphrase-method credential|stdin  Force one of the two (default: credential
#                            wherever it works). Mainnet takes credential only.
#   --allow-no-tpm           On mainnet, accept a credential encrypted with the host key
#                            alone when the host has no usable TPM2.
#   --bind-pcrs <list>       Also bind the credential to these TPM PCRs (indexes joined
#                            by +, e.g. 7). A firmware or Secure Boot change to them stops
#                            the node from starting until edit-config.sh --reseal runs.
#   --audit                  Print a summary of the host's hardening (disk encryption,
#                            core dumps, ptrace scope, passphrase storage, host baseline)
#                            and exit.
#   --host-baseline          Once the node is installed, install auditd and aide (apt,
#                            no recommended packages), load audit rules that watch the
#                            node keys, /etc/telcoin and the node unit
#                            (/etc/audit/rules.d/telcoin-node.rules), and make an AIDE
#                            baseline of the node's files with its own config and
#                            database (/etc/aide/telcoin-node.conf,
#                            /var/lib/aide/telcoin-node.db). .node-meta records
#                            HOST_BASELINE=true; update-node.sh and edit-config.sh make
#                            the baseline again after a change they apply, and
#                            remove-node.sh removes it. Off by default and never asked.
#                            In a --json run it takes effect at finalize. On a host
#                            whose node is already installed, --host-baseline alone
#                            makes (or makes again) the baseline and changes nothing else.
#
# PRIVATE ALERTS (optional, every network). Interactive setup asks whether this host
# should push a heartbeat to a monitor you own (an Uptime Kuma push URL, a healthchecks.io
# ping URL or a JSON webhook). Once the node runs, setup starts setup-alerts.sh --enable,
# which asks for the URLs and sends a test heartbeat; .node-meta records ENABLE_ALERTS
# (true, or pending until that is done). A --json run never asks: enable them afterwards
# with setup-alerts.sh --json --enable --targets-stdin.
#
# LOGS AND RESTARTS
#   --log-target journal|file  Where the node logs: the systemd journal (default on
#                            mainnet; capped at 4G by a journald drop-in) or the two files
#                            in /var/log/telcoin (default elsewhere; rotated by logrotate).
#   --allow-quorum-risk      Restart a running committee node even when the members that
#                            are already down plus this one would halt consensus (for a
#                            coordinated restart only).
#
#   -h, --help               Print this text and exit.
# =============================================================================

# The BLS key passphrase leaves the environment before any command runs, so no
# child of setup (dirname, the library's own commands, installers, apt, cargo,
# docker) inherits it. An inherited TN_SETUP_PASS or TN_KEYTOOL_PASS is dropped
# first, or the assignment below would stay exported. main reads TN_SETUP_PASS.
unset TN_SETUP_PASS TN_KEYTOOL_PASS TN_CRED_PASS
TN_SETUP_PASS="${TN_BLS_PASSPHRASE:-}"
unset TN_BLS_PASSPHRASE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/common.sh"
# The library must be the one shipped with this script (a partial update leaves
# an older one, which lacks helpers this script calls): COMMON_VERSION 2.0.0 or
# newer, then the helpers this script calls. Refuse up front with one message.
if ! version_gte "${COMMON_VERSION:-0}" 2.0.0 || ! declare -F tn_require_fns >/dev/null 2>&1 \
    || ! tn_require_fns tn_migrate_ownership tn_passphrase_ok tn_update_lock_path \
        tn_write_root_file tn_write_start_script tn_write_node_unit tn_write_node_env \
        tn_committee_down_guard tn_service_user_ok tn_service_user_can_run tn_host_baseline_install \
        tn_docker_release_tag_for tn_release_stage tn_source_build tn_install_logrotate \
        tn_os_floor_check tn_docker_network_ok tn_release_tag_grammar tn_mainnet_enabled \
        tn_mainnet_keygen_enabled tn_release_version_ok tn_keys_network_ok \
        tn_tpm2_libs_missing tn_tpm_libs_text \
        tn_docker_pull_repo_ok tn_docker_pull_repos_for tn_docker_image_network_ok \
        tn_network_config_render tn_node_supports_admission tn_committee_peers_check \
        tn_trusted_nodes_shape_ok tn_map_addr_check tn_trusted_nodes_node_check tn_local_worker_count \
        tn_chain_configs_tag tn_chain_configs_dir tn_chain_configs_from_tag tn_chain_config_pin_ok \
        tn_bootstrap_servers_pin tn_bootstrap_servers_check \
        tn_trusted_nodes_pin tn_committee_peers_pin tn_chain_config_extra_pin tn_chain_config_extra_check \
        tn_trusted_nodes_merge tn_genesis_authority tn_privileged_peers_check \
        tn_node_info_field tn_node_info_rpc tn_rpc_default_host >/dev/null; then
    _tn_old="lib/common.sh ${COMMON_VERSION:-unknown} is older than this setup-node.sh: run update-scripts.sh and try again."
    case " $* " in
        *" --json "*) printf '{"event":"error","msg":"%s"}\n{"event":"done","ok":false,"msg":"%s"}\n' "$_tn_old" "$_tn_old" ;;
        *) printf '[ERROR] %s\n' "$_tn_old" >&2 ;;
    esac
    exit 1
fi
unset _tn_old

readonly SCRIPT_VERSION="2.1.10"
readonly SERVICE_NAME="telcoin"
# The node's role is decided on-chain from committee membership, and the dashboard's
# validator view follows the on-chain stake status (ConsensusRegistry getValidator).
# Setup records no role: .node-meta carries no NODE_TYPE, and the "node_type":"observer"
# in the --json done events is only the Node Manager UI's presentation slot.

NETWORK=""
CHAIN_ID=""
CHAIN_NAME=""
RPC_URL=""
# Public, operator-facing endpoints this node serves through its Caddy edge.
# Recorded in .node-meta so the UI, operators and tooling can read the node's own
# externally reachable RPC/WS addresses instead of inferring them from a hostname.
PUBLIC_RPC_URL=""
PUBLIC_WS_URL=""
# Advertised worker JSON-RPC endpoint, baked into node-info.yaml at KEYGEN time and carried
# from there into committee.yaml by the genesis build. Distinct from PUBLIC_* above, which
# are operator-facing .node-meta breadcrumbs only: THESE reach the network, published through
# the kademlia node record so wallets and dapps can discover where to submit transactions.
# telcoin-network attaches RpcInfo to the WORKER node only (primary stays null), and
# --rpc-ws requires --rpc-http. With --rpc-domain <d>, any of these two and PUBLIC_* above
# left empty is derived from <d> (derive_public_rpc_urls).
ADVERTISE_RPC_HTTP=""
ADVERTISE_RPC_WS=""
RPC_ADVERTISE_DERIVED=false # true: ADVERTISE_RPC_HTTP came from --rpc-domain, not --rpc-http
# What a mainnet keygen recorded as its worker gateway's advertisement (RPC_ADVERTISED_VIA=gateway
# in .node-meta, setup_rpc_advertise_record): the worker 0 URL, and the default name when that
# URL is the default (v<label>.telcoin.network). The default is never PUBLIC_RPC_DOMAIN, which
# step_public_rpc would serve through Caddy on this host.
RPC_GATEWAY_URL=""
RPC_DEFAULT_HOST=""
RPC_VIA_GATEWAY=false       # true: a mainnet validator, whose RPC its worker gateway serves (setup_rpc_gateway_posture)
EXPLORER_URL=""
INSTALL_METHOD=""
# The node binary (source and existing installs) or image (docker). --binary-path or
# --docker-image set them; keygen records the one in use in .node-meta, and a finalize
# run without the flag reads it back from there.
BINARY_PATH=""
DOCKER_IMAGE=""
# Optional node flags (NODE FLAGS in the header). init_node_extra_flags checks the values
# before check_root; prepare_node_extra_flags asks the release about each flag, installs
# the peers file and builds NODE_EXTRA_FLAGS, the text for the launch line.
BOOTSTRAP_PEERS_SRC=""      # --bootstrap-peers FILE: the peers map to install ('' = none)
STATE_EXPORT_ENABLE=false   # --enable-state-export
STATE_EXPORT_KEEP=""        # --state-export-keep N
STATE_EXPORT=""             # off | unlimited | N (keep the newest N); '' = no flag given
# The node admission settings of network-config (--admission, --trusted-nodes), checked
# by init_node_extra_flags and written by setup_admission_config.
ADMISSION_MODE=""           # open | grace | closed; '' = no flag given
# --trusted-nodes: '' (not given, or no entries of the operator's recorded), a path (the
# operator's map; once installed, its copy), none (no trusted nodes at all) or default
# (the operator's entries dropped, the published ones kept); trusted_nodes_is_file.
TRUSTED_NODES_SRC=""
# What setup_trusted_nodes_merge leaves for the render and the summary: the installed
# trusted nodes map (none when it is empty; '' before the merge runs), and the entries
# it holds from the operator's map, trusted_nodes.yaml and bootstrap_servers.yaml.
SETUP_TRUSTED_MAP=""
SETUP_TRUSTED_COUNTS=""
# The chain-config directory step_write_config copied from, where the merge finds the
# pinned trusted_nodes.yaml and bootstrap_servers.yaml.
SETUP_CHAIN_CONFIGS_DIR=""
# The pinned file setup_default_bootstrap_peers took as the run's bootstrap map (its
# path in that directory), '' when it took none; install_bootstrap_peers checks that
# the copy it installs still carries that file's pin.
SETUP_DEFAULT_PEERS=""
# The root-only directory that holds setup_trusted_nodes_merge's copies of the pinned
# trusted_nodes.yaml and bootstrap_servers.yaml while it runs ('' otherwise).
SETUP_MERGE_COPIES=""
# The temp file beside CONFIG_DIR/trusted-nodes.yaml that setup_trusted_nodes_merge
# merges the map into, while it exists ('' otherwise). Not TN_INFLIGHT_TMP, which
# tn_write_root_file takes for its own temp file while it installs the map.
SETUP_MERGE_TMP=""
NODE_EXTRA_FLAGS=""
NODE_EXTRA_FLAGS_SPEC=""    # the runner spec prepare_node_extra_flags last checked
NODE_FLAG_WARNINGS=()       # notes on the node flags, printed by node_flag_warnings
DATA_DIR="$DEFAULT_DATA_DIR"
CONFIG_DIR="$DEFAULT_CONFIG_DIR"
LOG_DIR="$DEFAULT_LOG_DIR"
INSTALL_DIR="$DEFAULT_INSTALL_DIR"
VALIDATOR_ADDRESS=""
ADVERTISED_NAME=""
PUBLIC_IP=""
# Public RPC (optional): a DNS name for this node that Caddy serves as https:// + wss://
# (install-caddy.sh, in this repo) and that is advertised in node-info.yaml (worker.rpc).
# Empty = private -- reth answers on 127.0.0.1 only, the default. Set by the step_config
# prompt or --rpc-domain; persisted to .node-meta as PUBLIC_RPC_DOMAIN.
ENABLE_PUBLIC_RPC="false"
PUBLIC_RPC_DOMAIN=""
RPC_INBOUND_IP=""           # inbound public IP the A record points at (--public-ip / prompt); '' = auto
RPC_PUBLIC_REQUESTED=false  # --rpc-public [true]: public RPC, which then needs --rpc-domain
NO_PUBLIC_RPC=false         # --no-public-rpc: private RPC, no prompt
PUBLIC_RPC_STATE=""         # set by step_public_rpc: enabled | pending ('' = no domain)
PUBLIC_RPC_REASON=""        # why public RPC is still pending (repeated in the summary)
NODE_STARTED=false          # true once step_create_service starts the node in THIS run
RPC_PRIVATE_NOTE=""         # why a public-RPC flag left RPC private (no usable hostname given)
RPC_DOMAIN_GIVEN=false      # --rpc-domain was passed (even with an empty value)
RPC_INPUT_WARNINGS=()       # notes on the RPC flags, printed by public_rpc_url_warnings
PRIMARY_MULTIADDR=""
WORKER_MULTIADDR=""
PRIMARY_LISTENER_MULTIADDR=""
WORKER_LISTENER_MULTIADDR=""
P2P_PORT="$DEFAULT_P2P_PORT"
WORKER_PORT="$DEFAULT_WORKER_PORT"
RPC_PORT="$DEFAULT_RPC_PORT"
METRICS_PORT="$DEFAULT_METRICS_PORT"
PASSPHRASE_METHOD=""        # credential | stdin ('' = chosen by setup_passphrase_method)
CREDENTIAL_KEY=""           # host+tpm2 | host (the credential's systemd-creds key)
ALLOW_NO_TPM=false          # --allow-no-tpm
BIND_PCRS=""                # --bind-pcrs
AUDIT_ONLY=false            # --audit
HOST_BASELINE=false         # --host-baseline
HOST_BASELINE_STATE=""      # installed | failed, set by step_host_baseline ('' = not asked)
LOG_TARGET=""                        # journal | file (--log-target; empty: by network)
# The BLS key passphrase lives in TN_SETUP_PASS, a plain shell variable: the top of
# this file fills it from TN_BLS_PASSPHRASE (then unset), main from --passphrase-stdin,
# step_generate_keys from the prompt. It is never exported, so no child process inherits it; keytool gets it on its
# standard input (tn_keytool, TN_KEYTOOL_PASS).
PASSPHRASE_STDIN=false      # --passphrase-stdin
TN_SETUP_PASS_SRC=""        # env | stdin: where TN_SETUP_PASS came from ('' = not yet given)
SETUP_LOCK_HELD=false       # true while this run holds the update lock (setup_take_lock)

# Testnet opt-in add-ons (see lib/common.sh / docs/testnet-addons.md). OFF by default;
# set by prompt_testnet_addons (interactive testnet only) and persisted to .node-meta.
ENABLE_HEALTHCHECK_MONITOR="false"
ENABLE_OBSERVABILITY="false"   # log shipping (Alloy -> Loki)
ENABLE_METRICS="false"         # metrics shipping (Alloy -> Prometheus); independent of logs
ENABLE_VPN="false"          # true | pending | false
VPN_OVERLAY_IP=""
VPN_NODE_PUBKEY=""
REGION=""
# Private alerts (setup-alerts.sh), offered on every network: prompt_alerts records
# pending, step_alerts runs setup-alerts.sh once the node runs, .node-meta keeps the value.
ENABLE_ALERTS="false"       # true | pending | false

# =============================================================================
# STEPS
# =============================================================================

step_welcome() {
    clear
    echo ""
    echo "${BLUE}${BOLD}  ████████╗███████╗██╗      ██████╗ ██████╗ ██╗███╗   ██╗"
    echo "     ██╔══╝██╔════╝██║     ██╔════╝██╔═══██╗██║████╗  ██║"
    echo "     ██║   █████╗  ██║     ██║     ██║   ██║██║██╔██╗ ██║"
    echo "     ██║   ██╔══╝  ██║     ██║     ██║   ██║██║██║╚██╗██║"
    echo "     ██║   ███████╗███████╗╚██████╗╚██████╔╝██║██║ ╚████║"
    echo "     ╚═╝   ╚══════╝╚══════╝ ╚═════╝ ╚═════╝ ╚═╝╚═╝  ╚═══╝"
    echo "  ███╗   ██╗███████╗████████╗██╗    ██╗ ██████╗ ██████╗ ██╗  ██╗"
    echo "  ████╗  ██║██╔════╝╚══██╔══╝██║    ██║██╔═══██╗██╔══██╗██║ ██╔╝"
    echo "  ██╔██╗ ██║█████╗     ██║   ██║ █╗ ██║██║   ██║██████╔╝█████╔╝ "
    echo "  ██║╚██╗██║██╔══╝     ██║   ██║███╗██║██║   ██║██╔══██╗██╔═██╗ "
    echo "  ██║ ╚████║███████╗   ██║   ╚███╔███╔╝╚██████╔╝██║  ██║██║  ██╗"
    echo "  ╚═╝  ╚═══╝╚══════╝   ╚═╝    ╚══╝╚══╝  ╚═════╝ ╚═╝  ╚═╝╚═╝  ╚═╝${RESET}"
    echo ""
    echo "  ${BOLD}Telcoin Network -- Node Setup  v${SCRIPT_VERSION}${RESET}"
    echo ""
    print_sep
    echo ""
    print_info "This script sets up a Telcoin Network node. Anyone can run a full"
    print_info "node -- it follows consensus and serves RPC. Validating is optional and"
    print_info "additionally requires Telcoin Association approval, a stake, and on-chain"
    print_info "activation; until then the same node simply follows consensus."
    echo ""
    print_info "Prerequisites:"
    echo "    * A dedicated server meeting the baseline hardware requirements"
    echo "    * You are running this script as root (sudo)"
    echo ""
    print_info "To validate later you must be a GSMA-approved MNO with Telcoin"
    print_info "Association governance approval -- contact support@telcoin.org and see"
    print_info "the staking guide in the docs."
    echo ""
    print_sep
    echo ""

    if ! confirm "Ready to begin node setup?"; then
        print_info "Setup cancelled."
        exit 0
    fi
}

step_preflight() {
    print_header "Step 1 of 8: Pre-flight Checks"
    check_root
    # The update lock (a --json run took it before step_preflight) and, on a re-run over
    # an older install, the move to the root-owned layout, before anything is written.
    setup_take_lock
    detect_distro
    # Before any package is installed: package maintenance must not restart the node.
    setup_write_restart_guards
    check_cve_2026_31431

    # Pick where node data lives BEFORE the disk check, so the check lands on the
    # right drive (a separate data mount, not the boot disk). Interactive only;
    # JSON/UI installs pre-set DATA_DIR via --data-dir (or use the default).
    if ! json_mode; then
        print_step "Available storage (mounted filesystems, largest first)..."
        echo ""
        # Filter on the real fstype column (not a path grep), drop pseudo/boot
        # mounts and sub-GB noise, and sort by free space so the biggest data
        # drive is listed first. Any real drive (ext4/xfs/zfs at /mnt, /data, ...)
        # is shown -- only pseudo filesystems are hidden.
        df -BG --output=fstype,target,avail,size 2>/dev/null \
            | awk 'NR>1 && ($3+0) >= 1 \
                   && $1 !~ /^(tmpfs|devtmpfs|udev|squashfs|overlay|efivarfs|vfat)$/ \
                   && $2 !~ /^\/boot/ { print ($3+0), $2, ($4+0) }' \
            | sort -rn \
            | awk '{printf "    %-28s %dG available / %dG total\n", $2, $1, $3}'
        echo ""
        # df only lists MOUNTED filesystems, so a data drive that hasn't been
        # mounted yet is invisible above. Show physical disks too (incl. unmounted).
        if command -v lsblk >/dev/null 2>&1; then
            print_info "Physical disks (a disk with no MOUNTPOINT is not mounted yet):"
            lsblk -e7 -o NAME,SIZE,FSTYPE,MOUNTPOINT 2>/dev/null | sed 's/^/    /'
            echo ""
            print_info "If your data drive shows no MOUNTPOINT, mount it (and add it to"
            print_info "/etc/fstab) before pointing the node at it."
            echo ""
        fi
        print_step "Selecting data directory..."
        print_info "Where should node data be stored? If it's on a separate drive"
        print_info "(e.g. /mnt/data) enter the full path. Press Enter for the default."
        prompt_setup_path DATA_DIR "Data directory"
        print_ok "Data directory: ${DATA_DIR}"
    fi
    mkdir -p "$DATA_DIR" 2>/dev/null || true

    # Core node ports + the ports the optional features use (Caddy dashboard 80/443,
    # WireGuard VPN 51820, health monitor 43174) so conflicts surface up front.
    check_ports \
        "${P2P_PORT}/udp:P2P primary" \
        "${WORKER_PORT}/udp:P2P worker" \
        "${RPC_PORT}/tcp:RPC" \
        "${METRICS_PORT}/tcp:Metrics (loopback, only if metrics enabled)" \
        "80/tcp:Caddy HTTP (optional dashboard)" \
        "443/tcp:Caddy HTTPS (optional dashboard)" \
        "51820/udp:WireGuard VPN (optional)" \
        "43174/tcp:Health monitor (optional)"

    for tool in curl git; do
        if command_exists "$tool"; then
            print_ok "${tool} is installed"
        else
            install_package "$tool"
        fi
    done

    # network-gated: documents the testnet build feature (tn_cargo_features_for)
    # Select network first so NETWORK is set before source build (needed for --features adiri).
    # In JSON mode network/method/passphrase are already set from flags by the orchestrator.
    echo ""
    print_step "Selecting network..."
    json_mode || select_network
    # A --json run asked this before the lock (run_json_mode).
    json_mode || setup_keys_network_check
    # A mainnet validator's RPC is its worker gateway's: known now, before the RPC choice.
    setup_rpc_gateway_posture
    # After the network is chosen: check_internet probes that network's own RPC, and
    # check_hardware compares the host with that network's tiers.
    check_internet

    check_hardware "node" "$DATA_DIR" "$NETWORK"
    # --json: put the hardware result in the setup log too. Below-minimum hardware is not
    # an error (check_hardware warns and setup goes on), so the gaps go out as a `log`
    # line starting WARNING:, which the Node Manager UI styles as a warning.
    if json_mode; then
        json_event log "hardware: ${TN_HW_SUMMARY:-unknown}"
        if [[ -n "${TN_HW_GAPS:-}" ]]; then
            json_event log "WARNING: hardware below the minimum for: ${TN_HW_GAPS} (setup continues)"
        fi
    fi

    # The systemd floor: 247 everywhere (LoadCredential=), 255 on mainnet
    # (TN_MAINNET_MIN_SYSTEMD: the encrypted credential; Ubuntu 24.04 or later). Below 250
    # elsewhere it warns: the passphrase then stays in a root-only file.
    print_step "Checking systemd version..."
    tn_os_floor_check "$NETWORK" setup_progress || setup_fail "This host's systemd is below the floor for ${NETWORK} (see above)."
    print_ok "systemd $(tn_systemd_version) detected"

    # Testnet opt-in add-ons: ask now ("ask early") so step_create_service can bake the
    # right node-launch flags on the first pass. Side-effect installs run later in
    # step_testnet_addons ("act late"). No-op off testnet / in JSON mode.
    json_mode || prompt_testnet_addons
    # Its region label is free text bound for .node-meta. Keep the part the telemetry
    # pipelines use (letters, digits, _ and -, at most 32), as lib/observability.sh does.
    if [[ -n "$REGION" ]]; then
        local region
        region="$(printf '%s' "$REGION" | tr -cd 'A-Za-z0-9_-' | cut -c1-32)"
        if [[ "$region" != "$REGION" ]]; then
            REGION="${region:-unknown}"
            print_warn "Region label kept as ${REGION} (letters, digits, _ and - only)."
        fi
    fi
    # Private alerts, on every network. A re-run keeps the value an earlier run or
    # setup-alerts.sh recorded (true or pending), so it never turns live alerts off.
    local alerts_meta=""
    setup_meta_read alerts_meta ENABLE_ALERTS "${CONFIG_DIR}/.node-meta"
    case "$alerts_meta" in
        true|pending) ENABLE_ALERTS="$alerts_meta" ;;
    esac
    json_mode || prompt_alerts

    echo ""
    print_step "Selecting install method..."
    # --install-method skips the menu (it was checked in init_install_flags).
    if [[ -z "$INSTALL_METHOD" ]] && ! json_mode; then
        _select_install_method_with_guard
    fi
    # --allow-dirty discards local changes before a testnet source build only.
    if [[ "$ALLOW_DIRTY" == "true" && ( "$INSTALL_METHOD" != "source" || "$NETWORK" != "testnet" ) ]]; then
        setup_fail "--allow-dirty is taken only for a testnet source build."
    fi

    case "$INSTALL_METHOD" in
        source)   _preflight_source ;;
        release)  _preflight_release ;;
        docker)   _preflight_docker ;;
        existing) _preflight_existing ;;
    esac

    setup_passphrase_method

    print_ok "Pre-flight checks complete"
}

_select_install_method_with_guard() {
    while true; do
        select_install_method
        case "$INSTALL_METHOD" in
            binary)
                echo ""
                print_warn "Pre-built binary downloads are coming soon."
                print_info "Official releases will be available at:"
                print_info "  https://github.com/Telcoin-Association/tn-node-deployment/releases"
                print_warn "This option is not yet available -- please choose another method."
                echo ""
                read -r -p "  Press Enter to return to the install method menu..."
                echo ""
                ;;
            *) break ;;
        esac
    done
}

# How the BLS passphrase is kept (PASSPHRASE_METHOD) and, for the encrypted credential,
# its systemd-creds key (CREDENTIAL_KEY): credential wherever systemd-creds works, else
# stdin (the root-only file), which only testnet and devnet take. An explicit
# --passphrase-method is checked, not changed. The key is host+tpm2 when the host has a
# usable TPM2, else host, which mainnet takes only with --allow-no-tpm. Every install
# method uses it (the Docker start script reads the credential as root).
setup_passphrase_method() {
    local supported=false
    if tn_creds_supported; then
        supported=true
    fi
    case "$PASSPHRASE_METHOD" in
        "")
            PASSPHRASE_METHOD=stdin
            [[ "$supported" == "true" ]] && PASSPHRASE_METHOD=credential
            ;;
        credential)
            [[ "$supported" == "true" ]] || setup_fail "--passphrase-method credential needs systemd ${TN_CRED_MIN_SYSTEMD} or later with systemd-creds (Ubuntu 24.04 ships 255)."
            ;;
    esac
    if [[ "$PASSPHRASE_METHOD" == "stdin" ]]; then
        if [[ "$NETWORK" != "testnet" && "$NETWORK" != "devnet" ]]; then
            setup_fail "On ${NETWORK} the BLS passphrase is kept only as an encrypted credential (systemd ${TN_CRED_MIN_SYSTEMD} or later; Ubuntu 24.04 ships 255)."
        fi
        if [[ -n "$BIND_PCRS" ]]; then
            setup_fail "--bind-pcrs needs the encrypted credential, which this host cannot make (systemd ${TN_CRED_MIN_SYSTEMD} or later)."
        fi
        CREDENTIAL_KEY=""
        setup_warn "The BLS passphrase will be kept in the root-only file ${CONFIG_DIR}/bls-passphrase. Once the host runs systemd ${TN_CRED_MIN_SYSTEMD} or later, encrypt it with: sudo ./edit-config.sh --migrate-credential"
        return 0
    fi
    if [[ "$ALLOW_NO_TPM" == "true" ]]; then
        TN_ALLOW_NO_TPM=1
    fi
    CREDENTIAL_KEY="$(tn_credential_key "$NETWORK")" \
        || { if tn_tpm2_libs_missing; then setup_fail "$(tn_tpm_libs_text)"; fi
             setup_fail "No usable TPM2 on this host: on ${NETWORK} pass --allow-no-tpm to keep the passphrase encrypted with the host key alone."; }
    if [[ -n "$BIND_PCRS" && "$CREDENTIAL_KEY" != "host+tpm2" ]]; then
        setup_fail "--bind-pcrs needs a usable TPM2, and this host has none."
    fi
    if [[ "$CREDENTIAL_KEY" == "host" ]]; then
        setup_warn "No usable TPM2: the passphrase credential is encrypted with this host's key (/var/lib/systemd/credential.secret) alone."
    fi
    print_ok "BLS passphrase: encrypted systemd credential (${CREDENTIAL_KEY}${BIND_PCRS:+, PCRs ${BIND_PCRS}})"
    return 0
}

# Store TN_SETUP_PASS the way PASSPHRASE_METHOD says, and record it in .node-meta: the
# encrypted credential (tn_store_credential: encrypted from a pipe, round-trip checked;
# no plaintext file is written and an older one is shredded) or the root 0600 file
# (tn_write_root_file).
setup_store_passphrase() {
    local cred="${CONFIG_DIR}/bls-passphrase.cred" plain="${CONFIG_DIR}/bls-passphrase" meta="${CONFIG_DIR}/.node-meta" rc=0
    if [[ "$PASSPHRASE_METHOD" == "credential" ]]; then
        TN_CRED_PASS="$TN_SETUP_PASS"
        tn_store_credential "$cred" "$CREDENTIAL_KEY" "$BIND_PCRS" || rc=$?
        TN_CRED_PASS=""
        if [[ $rc -ne 0 ]]; then
            setup_fail "Could not store the passphrase as an encrypted credential (${cred}); see above."
        fi
        _tn_shred "$plain"
        write_node_meta "PASSPHRASE_METHOD=credential" "CREDENTIAL_KEY=${CREDENTIAL_KEY}"
        if [[ -n "$BIND_PCRS" ]]; then
            write_node_meta "CREDENTIAL_PCRS=${BIND_PCRS}"
        else
            meta_unset CREDENTIAL_PCRS "$meta" || setup_fail "Could not remove CREDENTIAL_PCRS from ${meta}."
        fi
        SETUP_PASS_STORED=true
        print_ok "Passphrase stored as an encrypted credential (root, mode 600): ${cred}"
        return 0
    fi
    rc=0
    tn_write_root_file "$plain" 0600 < <(trap - ERR; printf '%s\n' "$TN_SETUP_PASS") || rc=$?  # passphrase-stdin-ok stdin of the root writer, a pipe
    [[ $rc -eq 0 ]] || setup_fail "Could not write ${plain}."
    _tn_shred "$cred"
    write_node_meta "PASSPHRASE_METHOD=stdin"
    meta_unset CREDENTIAL_KEY "$meta" || setup_fail "Could not remove CREDENTIAL_KEY from ${meta}."
    meta_unset CREDENTIAL_PCRS "$meta" || setup_fail "Could not remove CREDENTIAL_PCRS from ${meta}."
    SETUP_PASS_STORED=true
    print_ok "Passphrase stored for LoadCredential (root, mode 600): ${plain}"
    return 0
}

# HUP, INT and TERM between setup_hold_signals and setup_release_signals are held: the
# trap notes the signal, the keytool call and the steps around it finish, and
# setup_release_signals puts back main's traps and then stops setup with that signal's
# status, as main's trap would have. step_generate_keys holds them from storing the
# passphrase until the new keys are checked, so a signal cannot leave keys without it.
SETUP_PASS_STORED=false
SETUP_HELD_SIGNAL=""
setup_hold_signals() {
    SETUP_HELD_SIGNAL=""
    trap 'SETUP_HELD_SIGNAL=TERM; SETUP_SIGNAL=TERM' TERM
    trap 'SETUP_HELD_SIGNAL=INT; SETUP_SIGNAL=INT' INT
    trap 'SETUP_HELD_SIGNAL=HUP; SETUP_SIGNAL=HUP' HUP
}
setup_release_signals() {
    trap 'SETUP_SIGNAL=TERM; exit 143' TERM
    trap 'SETUP_SIGNAL=INT; exit 130' INT
    trap 'SETUP_SIGNAL=HUP; exit 129' HUP
    case "$SETUP_HELD_SIGNAL" in
        TERM) SETUP_SIGNAL=TERM; exit 143 ;;
        INT) SETUP_SIGNAL=INT; exit 130 ;;
        HUP) SETUP_SIGNAL=HUP; exit 129 ;;
    esac
    return 0
}

# setup_keygen_undo -- a keygen whose new keys are not usable takes back what it made:
# node-keys/ and node-info.yaml (removed by the service user, whose files they are) and
# the passphrase setup_store_passphrase stored for them, with its .node-meta record, so
# the host is as before the keytool ran and keygen can run again. Never fails.
setup_keygen_undo() {
    local k
    tn_as_service_user rm -rf -- "${DATA_DIR}/node-keys" "${DATA_DIR}/node-info.yaml" || true
    _tn_shred "${CONFIG_DIR}/bls-passphrase.cred"
    _tn_shred "${CONFIG_DIR}/bls-passphrase"
    for k in PASSPHRASE_METHOD CREDENTIAL_KEY CREDENTIAL_PCRS; do
        meta_unset "$k" "${CONFIG_DIR}/.node-meta" 2>/dev/null || true
    done
    SETUP_PASS_STORED=false
    return 0
}

# setup_keys_found DATA_DIR -- what an earlier keygen left in DATA_DIR and what the
# operator does with it, as one or more sentences on stdout: the key (node-keys/bls.kw),
# node-info.yaml and the passphrase stored the way .node-meta's PASSPHRASE_METHOD says.
# All three: nothing to generate. The key and node-info.yaml without the passphrase (a
# run stopped between the two, by an older release or by KILL or a power loss): the
# keys open only with the passphrase typed for that run, so store it if it is still at
# hand, else remove them, generate again and send the new node-info.yaml. Anything
# else: the keytool did not finish and its keys were never reported, so remove them.
setup_keys_found() {
    local dd="$1" meta="${CONFIG_DIR}/.node-meta" pm="" key="" pass=no
    pm="$(meta_get PASSPHRASE_METHOD "$meta" 2>/dev/null)" || pm=""
    case "$pm" in
        credential) [[ -f "${CONFIG_DIR}/bls-passphrase.cred" ]] && pass=yes ;;
        stdin|loadcredential) [[ -f "${CONFIG_DIR}/bls-passphrase" ]] && pass=yes ;;
    esac
    if [[ ! -f "${dd}/node-keys/bls.kw" || ! -f "${dd}/node-info.yaml" ]]; then
        printf 'An earlier keygen did not finish: it left no complete key set (node-keys/bls.kw and %s), and keys it did not finish were never reported. Remove %s and %s (sudo rm -rf), then run keygen again.' \
            "${dd}/node-info.yaml" "${dd}/node-keys" "${dd}/node-info.yaml"
        return 0
    fi
    if [[ "$pass" == "yes" ]]; then
        printf 'An earlier keygen left the keys, %s and the stored passphrase (PASSPHRASE_METHOD=%s), all in place: there is nothing to generate. Use that node-info.yaml, and finalize this host when its release is out.' "${dd}/node-info.yaml" "$pm"
        return 0
    fi
    key="$(meta_get CREDENTIAL_KEY "$meta" 2>/dev/null)" || key=""
    printf 'An earlier keygen left the keys and %s but no stored passphrase (no PASSPHRASE_METHOD, or its file is missing): it stopped before it stored the passphrase, and the keys open only with the passphrase typed for that run. If you still have it, store it as OPERATOR.md section 2.12 shows (systemd-creds encrypt --name=bls-passphrase --with-key=%s - %s, then PASSPHRASE_METHOD=credential and CREDENTIAL_KEY=%s in %s). Otherwise remove %s and %s (sudo rm -rf), run keygen again, and send the new node-info.yaml in place of any you sent.' \
        "${dd}/node-info.yaml" "${key:-host+tpm2}" "${CONFIG_DIR}/bls-passphrase.cred" "${key:-host+tpm2}" "$meta" "${dd}/node-keys" "${dd}/node-info.yaml"
}

# setup_keygen_keys_refuse -- a --json keygen over a DATA_DIR that holds node-keys/
# stops here, before anything is written, saying what it found against this run:
# keys recorded for another network (NETWORK in .node-meta) are not this run's; a
# node-info.yaml no execution_address (0x and 40 hex digits) can be read from (empty,
# cut short, damaged, or a symbolic link, which is not read) is not a file to send,
# and only a new keygen makes one (prepare-stake.sh --rotate-address reads that
# address first); a node-info.yaml whose execution_address is not --address is not
# the file to send for that address (its proof of possession is signed for the other
# one), with the documented ways out; else what setup_keys_found says (the same
# address and network, or no network recorded: all in place, no stored passphrase,
# or an unfinished keygen). run_json_mode asks before the lock and step_generate_keys
# again under it. No node-keys/: returns 0.
setup_keygen_keys_refuse() {
    local dd="$DATA_DIR" meta="${CONFIG_DIR}/.node-meta" info="${DATA_DIR}/node-info.yaml"
    local lead rec="" have="" want="" out
    [[ -e "${dd}/node-keys" || -L "${dd}/node-keys" ]] || return 0
    lead="node-keys already exist at ${dd}/node-keys -- refusing to overwrite in non-interactive mode; nothing on this host was changed."
    rec="$(meta_get NETWORK "$meta" 2>/dev/null)" || rec=""
    if [[ -n "$rec" && "$rec" != "$NETWORK" ]]; then
        setup_fail "${lead} They are recorded for ${rec} (NETWORK=${rec} in ${meta}) and this run is for ${NETWORK}, so they are not this run's keys and their node-info.yaml is not to be sent for it. Generate the ${NETWORK} keys on another host, or, if the ${rec} keys here are no longer wanted, remove ${dd}/node-keys and ${info} (sudo rm -rf) and run keygen again."
    fi
    if [[ -f "$info" && ! -L "$info" ]]; then
        have="$(tn_node_info_field "$info" execution_address 2>/dev/null)" || have=""
        [[ "$have" =~ ^0[xX][0-9a-fA-F]{40}$ ]] || have=""
    fi
    if [[ -z "$have" ]] && [[ -f "$info" || -L "$info" ]]; then
        setup_fail "${lead} ${info} holds no execution address that can be read (it is empty, cut short or damaged, or a symbolic link, which is not read), so it is not a file to send, and prepare-stake.sh --rotate-address (OPERATOR.md 6.6) cannot sign it again, since it reads that address from it. Start over: remove ${dd}/node-keys and ${info} (sudo rm -rf), run keygen again with --address ${VALIDATOR_ADDRESS}, and send the new node-info.yaml in place of any you sent."
    fi
    want="$(printf '%s' "$VALIDATOR_ADDRESS" | tr 'ABCDEFX' 'abcdefx')"
    if [[ -n "$have" && -n "$want" && "$(printf '%s' "$have" | tr 'ABCDEFX' 'abcdefx')" != "$want" ]]; then
        out="${lead} ${info} is for the execution address ${have}, and this run asks for ${VALIDATOR_ADDRESS}: its proof of possession is signed for ${have}, so it is not the file to send for ${VALIDATOR_ADDRESS}."
        if setup_mainnet_keygen_only; then
            out="${out} Before genesis there is no mainnet chain for prepare-stake.sh --rotate-address (OPERATOR.md 6.6) to check, so start over: remove ${dd}/node-keys and ${info} (sudo rm -rf), run keygen again with --address ${VALIDATOR_ADDRESS}, and send the new node-info.yaml in place of any you sent."
        else
            out="${out} Before these keys stake, sudo bash ${SCRIPT_DIR}/prepare-stake.sh --rotate-address ${VALIDATOR_ADDRESS} signs it for that address with the same keys (OPERATOR.md 6.6); or remove ${dd}/node-keys and ${info} (sudo rm -rf) and run keygen again with that address."
        fi
        setup_fail "$out"
    fi
    setup_fail "${lead} $(setup_keys_found "$dd")"
}

# Kept keys keep their stored passphrase: an encrypted credential stays as it is; a
# root-only file moves into the credential when PASSPHRASE_METHOD is credential (read
# with the read builtin, shredded after), else stays. Stops when neither exists.
setup_keep_stored_passphrase() {
    local cred="${CONFIG_DIR}/bls-passphrase.cred" plain="${CONFIG_DIR}/bls-passphrase" cr=$'\r' v=""
    if [[ -f "$cred" && ! -L "$cred" ]]; then
        PASSPHRASE_METHOD=credential
        setup_meta_read v CREDENTIAL_KEY "${CONFIG_DIR}/.node-meta"
        CREDENTIAL_KEY="${v:-$CREDENTIAL_KEY}"
        _tn_shred "$plain"
        print_ok "Keeping the stored passphrase credential: ${cred}"
        return 0
    fi
    if [[ -L "$plain" || ! -f "$plain" ]] || ! _tn_passfile_trim_safe "$plain"; then
        setup_fail "The kept keys have no usable stored passphrase (${cred} or ${plain}); remove ${DATA_DIR}/node-keys and run setup again to make new keys."
    fi
    if [[ "$PASSPHRASE_METHOD" == "credential" ]]; then
        IFS= read -r TN_SETUP_PASS < "$plain" || true
        TN_SETUP_PASS="${TN_SETUP_PASS%"$cr"}"
        setup_store_passphrase
        TN_SETUP_PASS=""
        return 0
    fi
    write_node_meta "PASSPHRASE_METHOD=stdin"
    print_ok "Keeping the stored passphrase: ${plain}"
    return 0
}

# The release tag a source or release install uses (--release-tag; --build-ref is the
# same flag under its older name) and --allow-dirty (testnet, interactive: discard
# local changes in the source checkout before the build).
RELEASE_TAG=""
ALLOW_DIRTY=false

# _setup_tag_example -- a release tag of NETWORK's form, for messages and prompts.
_setup_tag_example() {
    case "$NETWORK" in
        mainnet) printf 'v1.0.0' ;;
        devnet) printf 'v0.2.0-devnet' ;;
        *) printf '%s' "$DEFAULT_DOCKER_TAG" ;;
    esac
}

# _setup_image_example -- an image by digest of NETWORK's form, for messages: on
# devnet and mainnet the network's repository with a <digest> placeholder (devnet
# images are pinned by digest and none is a default here; on mainnet the default
# image is a testnet one, which a mainnet message must not suggest), elsewhere
# DEFAULT_DOCKER_IMAGE.
_setup_image_example() {
    local repo
    case "$NETWORK" in
        devnet) printf '%s@sha256:<digest>' "$TN_DEVNET_IMAGE_REPO" ;;
        mainnet)
            repo="$(tn_docker_repo_for mainnet 2>/dev/null)" || repo="<repository>"
            printf '%s@sha256:<digest>' "$repo"
            ;;
        *) printf '%s' "$DEFAULT_DOCKER_IMAGE" ;;
    esac
}

# _setup_install_staged STAGED TAG -- install the staged node binary (tn_stage_binary)
# as ${INSTALL_DIR}/telcoin-network, root 0755, beside the old one and renamed over it
# (tn_install_root_binary); record TAG in the version marker beside it (the UI reports
# the running release from it); remove the staging directory.
_setup_install_staged() {
    local staged="$1" tag="$2"
    if [[ ! -e "$INSTALL_DIR" && ! -L "$INSTALL_DIR" ]]; then
        if ! install -d -o root -g root -m 0755 -- "$INSTALL_DIR"; then
            tn_staged_cleanup "$staged"
            setup_fail "Could not create ${INSTALL_DIR}."
        fi
    fi
    if ! tn_install_root_binary "$staged" "${INSTALL_DIR}/telcoin-network"; then
        tn_staged_cleanup "$staged"
        setup_fail "Could not install the node binary in ${INSTALL_DIR} (it must be a root-owned directory that only root can write)."
    fi
    tn_staged_cleanup "$staged"
    BINARY_PATH="${INSTALL_DIR}/telcoin-network"
    RELEASE_TAG="$tag"
    if ! tn_write_root_file "${INSTALL_DIR}/telcoin-network.version" 0644 <<< "$tag"; then
        setup_warn "Could not record the installed release in ${INSTALL_DIR}/telcoin-network.version."
    fi
    print_ok "Binary installed: ${BINARY_PATH} (${tag})"
}

# Source builds take a release tag of the node's network only (tn_release_tag_ok): no
# branch, no commit id. tn_source_checkout_tag puts the root-owned /opt/telcoin-source
# at the tag (compared with origin's, its signature checked against lib/release-keys, no
# local changes unless --allow-dirty on testnet); the build runs as the unprivileged
# build account with its own toolchain from a pinned rustup-init, in an empty
# environment (tn_build_user_ensure, tn_rustup_ensure, tn_source_build); root copies the
# result into its staging directory, checks its --version as the build account
# (tn_stage_binary) and installs it.
_preflight_source() {
    print_step "Installing source build dependencies..."

    local build_deps=("build-essential" "cmake" "clang" "libclang-dev" "libclang-16-dev" "pkg-config" "libssl-dev" "libapr1-dev")
    local missing_deps=()
    for _dep in "${build_deps[@]}"; do
        if ! dpkg -l "$_dep" 2>/dev/null | grep -q "^ii"; then
            missing_deps+=("$_dep")
        fi
    done
    if [[ ${#missing_deps[@]} -gt 0 ]]; then
        print_warn "Missing build dependencies: ${missing_deps[*]}"
        if json_mode || confirm "Install missing packages now?"; then
            update_package_index
            for _dep in "${missing_deps[@]}"; do
                install_package "$_dep"
            done
        else
            setup_fail "Required build dependencies not installed. Cannot build from source."
        fi
    else
        print_ok "Build dependencies present"
    fi

    local source_dir="$TN_SOURCE_DIR" build_ref="$RELEASE_TAG"
    if [[ -z "$build_ref" ]]; then
        json_mode && setup_fail "No --release-tag (or --build-ref) supplied for a source build."
        if [[ ! -d "${source_dir}/.git" ]]; then
            print_info "Cloning Telcoin Network repository..."
            GIT_ALLOW_PROTOCOL=https git clone --quiet -- "$TN_REPO" "$source_dir" 9>&- \
                || setup_fail "Could not clone ${TN_REPO} into ${source_dir}."
        fi
        echo ""
        print_header "Source Release Tag Selection"
        print_info "Source builds take a ${NETWORK} release tag (such as $(_setup_tag_example)):"
        print_info "branches and commit ids are refused."
        echo ""
        while true; do
            build_ref=$(pick_source_version "$NETWORK") || setup_fail "No source ref selected -- cannot continue setup."
            tn_release_tag_ok "$NETWORK" "$build_ref" && break
            print_warn "${build_ref} is not a ${NETWORK} release tag; pick one such as $(_setup_tag_example)."
        done
    fi
    tn_release_tag_ok "$NETWORK" "$build_ref" \
        || setup_fail "${build_ref} is not a ${NETWORK} release tag (such as $(_setup_tag_example)); source builds take release tags only."
    check_release_floor "$build_ref"

    print_step "Checking out: ${build_ref}..."
    tn_source_checkout_tag "$source_dir" "$NETWORK" "$build_ref" "$ALLOW_DIRTY" setup_progress \
        || setup_fail "The source checkout of ${build_ref} was refused or failed (see above); nothing was built."
    print_ok "Checked out: ${build_ref}"

    print_step "Preparing the build account ${TN_BUILD_USER} and its toolchain..."
    tn_build_user_ensure setup_progress \
        || setup_fail "Could not prepare the build account ${TN_BUILD_USER} (see above)."
    tn_rustup_ensure setup_progress \
        || setup_fail "Could not give ${TN_BUILD_USER} a Rust toolchain (see above)."

    # The build log is a fresh mktemp file in the root-only staging directory, never a
    # fixed /tmp name. It is removed after a good build and kept when the build fails.
    local log_dir build_log
    log_dir="$(tn_staging_dir)" \
        || setup_fail "Refusing /var/lib/telcoin-staging for the build log: it is not a root-owned 0700 directory."
    build_log="$(mktemp "${log_dir}/tn-build-log.XXXXXX")" || setup_fail "Could not create a build log in ${log_dir}."

    print_info "Building release binary as ${TN_BUILD_USER} (this takes 20-40 minutes)..."
    print_info "Build log: ${build_log}"
    # fd 9 (the update lock) is closed for the build (tn_as_build_user) and for tee, so a
    # build left running after setup stops cannot hold the lock.
    local build_ok=true
    if json_mode; then
        # Stream each build line to the UI (and keep the full log on disk) so the
        # operator sees compile progress instead of a frozen screen.
        tn_source_build "$source_dir" "$NETWORK" 2>&1 | tee "$build_log" 9>&- | while IFS= read -r _line; do
            json_emit "{\"event\":\"log\",\"msg\":\"$(json_escape "$_line")\"}"
        done || build_ok=false
    else
        tn_source_build "$source_dir" "$NETWORK" 2>&1 | tee "$build_log" 9>&- || build_ok=false
    fi

    # The output is read only now that the build has returned: a regular file owned by
    # the build account, copied into root's staging directory and checked there.
    local built="${TN_BUILD_HOME}/target/release/telcoin-network" staged
    if [[ "$build_ok" != "true" ]] || ! tn_built_binary_ok "$built"; then
        setup_fail "Build failed. See ${build_log}"
    fi
    staged="$(tn_stage_binary "$built" "$NETWORK" "" setup_progress)" \
        || setup_fail "The built binary failed its --version check (see above). Build log: ${build_log}"
    rm -f -- "$build_log"
    _setup_install_staged "$staged" "$build_ref"

    # Write build info for Node Manager UI (root 0644, through a temp file and a rename).
    if [[ ! -e /etc/telcoin && ! -L /etc/telcoin ]]; then
        install -d -o root -g root -m 0755 -- /etc/telcoin || setup_fail "Could not create /etc/telcoin."
    fi
    local commit built_at
    commit="$(git -C "$source_dir" rev-parse --short HEAD 2>/dev/null || echo "unknown")"
    built_at="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    if tn_write_root_file /etc/telcoin/build-info 0644 <<EOF
build_ref=${build_ref}
commit=${commit}
branch=detached
built_at=${built_at}
EOF
    then
        print_ok "Build info written: /etc/telcoin/build-info"
    else
        setup_warn "Could not write /etc/telcoin/build-info (the UI shows the build ref from it)."
    fi
}

# Release installs: the node binary of a signed release. tn_release_stage downloads
# SHA256SUMS and its signature (checked with gpgv against lib/release-keys), the
# tarball (checked against its line), compares the release's chain-config hashes with
# this script release's pins, takes only the binary out of the tarball and checks its
# --version (run as the build account, never as root: it must name the tag's version
# and fit the network's build features). Root installs the result.
_preflight_release() {
    local tag="$RELEASE_TAG" staged rc=0
    print_step "Installing the node from a signed release..."
    command_exists gpg || install_package gnupg || setup_fail "gpg is needed to check a release signature."
    command_exists gpgv || install_package gpgv || setup_fail "gpgv is needed to check a release signature."
    if [[ -z "$tag" ]]; then
        json_mode && setup_fail "--install-method release needs --release-tag TAG (a ${NETWORK} release tag such as $(_setup_tag_example))."
        while true; do
            read -r -p "  Release tag to install (such as $(_setup_tag_example)): " tag
            tn_release_tag_ok "$NETWORK" "$tag" && break
            print_warn "${tag:-(empty)} is not a ${NETWORK} release tag (such as $(_setup_tag_example))."
        done
    fi
    tn_release_tag_ok "$NETWORK" "$tag" \
        || setup_fail "${tag} is not a ${NETWORK} release tag (such as $(_setup_tag_example))."
    check_release_floor "$tag"
    tn_build_user_ensure setup_progress \
        || setup_fail "Could not prepare the build account ${TN_BUILD_USER}, which runs the release binary's --version check (see above)."

    print_step "Downloading and verifying release ${tag}..."
    staged="$(tn_release_stage "$tag" "$NETWORK" "" setup_progress)" || rc=$?
    case "$rc" in
        0) ;;
        2) setup_fail "Could not download release ${tag} (see above); nothing was installed." ;;
        3) setup_fail "${tag} is not a ${NETWORK} release tag." ;;
        *) setup_fail "Release ${tag} did not verify (see above); nothing was installed." ;;
    esac
    print_ok "Release ${tag} verified: $(head -n 1 "${staged%/*}/version" 2>/dev/null)"
    _setup_install_staged "$staged" "$tag"
}

# Docker's apt signing key (download.docker.com/linux/<distro>/gpg): its primary key
# fingerprint, read with gpg --show-keys from the published file on 2026-10-15. The
# repository is added only when the downloaded key has exactly this fingerprint.
readonly TN_DOCKER_APT_FINGERPRINT="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"

# _setup_docker_apt -- install Docker Engine from Docker's apt repository: the
# signing key is downloaded over https and compared with TN_DOCKER_APT_FINGERPRINT
# before it is installed (/etc/apt/keyrings/docker.gpg) and the repository listed
# with signed-by= (/etc/apt/sources.list.d/docker.list), both root 0644. Ubuntu and
# Debian only; anything else stops with the manual step.
_setup_docker_apt() {
    local os codename arch parent tmp fpr
    os="$( . /etc/os-release 2>/dev/null; printf '%s' "${ID:-}" )"
    codename="$( . /etc/os-release 2>/dev/null; printf '%s' "${VERSION_CODENAME:-}" )"
    arch="$(dpkg --print-architecture 2>/dev/null)" || arch=""
    if [[ "$PKG_MANAGER" != "apt" || ! "$os" =~ ^(ubuntu|debian)$ || ! "$codename" =~ ^[a-z]+$ || ! "$arch" =~ ^[a-z0-9]+$ ]]; then
        setup_fail "Docker is installed by setup on Ubuntu and Debian only. Install Docker Engine from Docker's own repository (https://docs.docker.com/engine/install/), then run setup again."
    fi
    command_exists gpg || install_package gnupg || setup_fail "gpg is needed to check Docker's apt signing key."
    parent="$(tn_staging_dir)" || setup_fail "The staging directory /var/lib/telcoin-staging is not a root-owned 0700 directory."
    tmp="$(mktemp -d "${parent}/docker-apt.$$.XXXXXX")" || setup_fail "Could not create a temporary directory in ${parent}."
    ( umask 077; mkdir -p -- "${tmp}/gnupg" ) || { _tn_release_cleanup "$tmp"; setup_fail "Could not create a temporary directory in ${parent}."; }
    if ! curl --proto '=https' --tlsv1.2 -fsSL --max-time 60 --max-filesize 1048576 \
        -o "${tmp}/key" --url "https://download.docker.com/linux/${os}/gpg" 9>&-; then
        _tn_release_cleanup "$tmp"
        setup_fail "Could not download Docker's apt signing key."
    fi
    fpr="$(GNUPGHOME="${tmp}/gnupg" gpg --batch --no-tty --with-colons --import-options show-only --import < "${tmp}/key" 2>/dev/null \
        | awk -F: '$1 == "pub" { want = 1; next } $1 == "fpr" && want { print $10; want = 0 }')" || fpr=""
    if [[ "$fpr" != "$TN_DOCKER_APT_FINGERPRINT" ]]; then
        _tn_release_cleanup "$tmp"
        setup_fail "Docker's apt signing key has the fingerprint ${fpr:-(none)}, not the pinned ${TN_DOCKER_APT_FINGERPRINT}; Docker was not installed. Check https://docs.docker.com/engine/install/${os}/ for a key change before going on."
    fi
    if [[ ! -e /etc/apt/keyrings && ! -L /etc/apt/keyrings ]]; then
        install -d -o root -g root -m 0755 -- /etc/apt/keyrings || { _tn_release_cleanup "$tmp"; setup_fail "Could not create /etc/apt/keyrings."; }
    fi
    # The binary keyring goes through a file in the temp dir, not a pipe: the writer
    # then runs in this shell.
    if ! GNUPGHOME="${tmp}/gnupg" gpg --batch --no-tty --dearmor < "${tmp}/key" > "${tmp}/docker.gpg" 2>/dev/null \
        || ! tn_write_root_file /etc/apt/keyrings/docker.gpg 0644 < "${tmp}/docker.gpg"; then
        _tn_release_cleanup "$tmp"
        setup_fail "Could not write /etc/apt/keyrings/docker.gpg."
    fi
    _tn_release_cleanup "$tmp"
    tn_write_root_file /etc/apt/sources.list.d/docker.list 0644 \
        <<< "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${os} ${codename} stable" \
        || setup_fail "Could not write /etc/apt/sources.list.d/docker.list."
    update_package_index
    local pkg
    for pkg in docker-ce docker-ce-cli containerd.io; do
        install_package "$pkg" || setup_fail "Could not install ${pkg} from Docker's repository."
    done
}

# _setup_daemon_json_live_restore FILE -- rc 0 when FILE holds exactly one JSON
# object with "live-restore": true (python3, else jq); rc 1 otherwise, 2 when
# neither tool is installed.
_setup_daemon_json_live_restore() {
    if command_exists python3; then
        python3 -I -c '
import json, sys
t = sys.stdin.read()
d = json.loads(t) if t.strip() else {}
sys.exit(0 if isinstance(d, dict) and d.get("live-restore") is True else 1)
' < "$1" >/dev/null 2>&1
    elif command_exists jq; then
        jq -s -e 'length == 1 and (.[0] | type) == "object" and .[0]["live-restore"] == true' < "$1" >/dev/null 2>&1
    else
        return 2
    fi
}

# _setup_docker_live_restore -- "live-restore": true in /etc/docker/daemon.json, so a
# restart of the Docker engine leaves the node's container running. A missing file is
# written; an existing one must hold exactly one JSON object (an empty file counts as
# {}), which is merged with python3 (else jq), keeping its other settings, and written
# back root 0644 through tn_write_root_file. Anything else (two documents, an array, a
# symlink), or a host with neither tool, stops setup with the manual step. The file is
# read back before setup says live-restore is on. dockerd then reloads its
# configuration (live-restore needs no engine restart).
_setup_docker_live_restore() {
    local d="${TN_ROOT_PREFIX:-}/etc/docker" f merged="" rc=0
    f="${d}/daemon.json"
    local manual="add \"live-restore\": true to ${f} by hand (it must stay one JSON object), then run: systemctl reload docker"
    if [[ -L "$f" || ( -e "$f" && ! -f "$f" ) ]]; then
        setup_fail "${f} is not a regular file; ${manual}"
    fi
    if [[ ! -e "$d" && ! -L "$d" ]]; then
        install -d -o root -g root -m 0755 -- "$d" || setup_fail "Could not create ${d}."
    fi
    if [[ ! -e "$f" ]]; then
        merged="$(printf '{\n  "live-restore": true\n}')"
    elif command_exists python3; then
        merged="$(python3 -I -c '
import json, sys
t = sys.stdin.read()
d = json.loads(t) if t.strip() else {}
if not isinstance(d, dict):
    sys.exit(1)
if d.get("live-restore") is True:
    sys.exit(3)
d["live-restore"] = True
print(json.dumps(d, indent=2))
' < "$f" 2>/dev/null)" || rc=$?
    elif command_exists jq; then
        # -s reads every document in the file: exactly one object, or none (an
        # empty file, taken as {}), is merged; anything else is refused.
        if jq -s -e 'length == 1 and (.[0] | type) == "object" and .[0]["live-restore"] == true' < "$f" >/dev/null 2>&1; then
            rc=3
        else
            merged="$(jq -s 'if length == 0 then {} elif length == 1 and (.[0] | type) == "object" then .[0] else error("not one JSON object") end | . + {"live-restore": true}' < "$f" 2>/dev/null)" || rc=$?
        fi
    else
        setup_fail "Neither python3 nor jq is installed to merge ${f}; ${manual}"
    fi
    case "$rc" in
        0) ;;
        3) print_ok "Docker live-restore already on (${f})"; return 0 ;;
        *) setup_fail "${f} is not a single JSON object setup can merge; ${manual}" ;;
    esac
    [[ -n "$merged" ]] || setup_fail "Could not merge ${f}; ${manual}"
    tn_write_root_file "$f" 0644 <<< "$merged" || setup_fail "Could not write ${f}; ${manual}"
    rc=0
    _setup_daemon_json_live_restore "$f" || rc=$?
    if [[ $rc -eq 1 ]]; then
        setup_fail "${f} does not have \"live-restore\": true after the write; ${manual}"
    fi
    if systemctl reload docker 9>&- 2>/dev/null; then
        print_ok "Docker live-restore on (${f})"
    else
        setup_warn "Wrote live-restore to ${f}, but docker did not reload its configuration; run: systemctl reload docker"
    fi
}

# Docker installs: the engine from Docker's apt repository (fingerprint-pinned key),
# live-restore on, and the node's image by digest: <repository>@sha256:<digest> in a
# repository a new pull for the network takes (tn_docker_pull_repo_ok; never the old
# single ghcr.io package, which holds no release). --docker-image takes a digest reference;
# --release-tag takes the release's image digest (tn_docker_image_for_tag: from the
# signed release, else on testnet from the registry); without either, the newest
# release image by digest (latest_docker_image). Never a tag, never latest. Devnet
# has no signed releases: there --docker-image is required and --release-tag refused.
# _setup_mainnet_digest_ok IMAGE -- rc 0 unless NETWORK is mainnet and IMAGE is a
# digest reference that tn_docker_resolve_ref refuses (a digest no mainnet release
# this node installed names; the reason goes to stderr). A release tag, and every
# image on another network, is rc 0 here: the callers resolve those themselves.
_setup_mainnet_digest_ok() {
    [[ "$NETWORK" == "mainnet" && "${1:-}" == *@sha256:* ]] || return 0
    tn_docker_resolve_ref "$NETWORK" "$1" >/dev/null
}

_preflight_docker() {
    print_step "Setting up Docker..."

    # The network's image repository first: a network without one (or mainnet before
    # a mainnet release can be verified, tn_docker_network_ok) is refused before
    # Docker's apt repository, the engine or daemon.json is touched.
    local repo input tag="$RELEASE_TAG" looked=false
    tn_docker_network_ok "$NETWORK" \
        || setup_fail "A Docker install is refused on ${NETWORK} (see above)."
    repo="$(tn_docker_repo_for "$NETWORK")" \
        || setup_fail "No ${NETWORK} image repository is set (see above), so a Docker install is refused on ${NETWORK}."
    # Devnet has no signed releases: its image is named by digest, never resolved
    # from a release tag or picked as the newest release.
    if [[ "$NETWORK" == "devnet" && ( -n "$tag" || -z "$DOCKER_IMAGE" ) ]]; then
        setup_fail "A devnet Docker install runs the image given by --docker-image $(_setup_image_example), and takes no --release-tag: devnet has no signed releases. Nothing on this host was changed."
    fi

    if ! command -v docker &>/dev/null; then
        print_info "Installing Docker from Docker's apt repository..."
        _setup_docker_apt
        if ! command -v docker &>/dev/null; then
            setup_fail "Docker installation failed. Please install Docker manually."
        fi
        print_ok "Docker installed"
    else
        print_ok "Docker is installed"
    fi
    _setup_docker_live_restore

    echo ""
    print_info "The ${NETWORK} Telcoin Network image comes from:"
    print_info "  ${repo}"
    print_info "and runs by digest (${repo}@sha256:<digest>), never by a tag."
    echo ""

    if [[ -n "$DOCKER_IMAGE" ]]; then
        # On mainnet a digest alone is taken only for a mainnet release this node
        # has installed (tn_docker_resolve_ref): the image comes from the signed
        # release, so a digest no mainnet release names never runs here.
        _setup_mainnet_digest_ok "$DOCKER_IMAGE" \
            || setup_fail "Image refused (see above): on mainnet give the release tag with --release-tag, so the image comes from the signed release. Nothing on this host was changed."
        # By digest alone: the release that digest belongs to (.node-meta's record,
        # else the registry's release tags), if found, is held to the oldest
        # supported release; otherwise that check only warns.
        tag="$(tn_docker_release_tag_for "$NETWORK" "$DOCKER_IMAGE" 2>/dev/null)" || tag=""
        looked=true
        check_release_floor "${tag:-$DOCKER_IMAGE}"
    elif [[ -n "$tag" ]]; then
        check_release_floor "$tag"
        DOCKER_IMAGE="$(tn_docker_image_for_tag "$NETWORK" "$tag" setup_progress)" \
            || setup_fail "Could not resolve release ${tag} to an image digest (see above)."
    elif json_mode; then
        DOCKER_IMAGE="$(latest_docker_image "$NETWORK")" \
            || setup_fail "Could not read the newest ${NETWORK} release image; pass --release-tag or --docker-image <repository>@sha256:<digest>."
    else
        local default_image typed=""
        default_image="$(latest_docker_image "$NETWORK")" || default_image=""
        while true; do
            # At the end of input there is nothing more to ask: stop, rather than
            # take the default no one confirmed or ask again for ever. A last line
            # without a newline still counts (read fails but fills input).
            if ! read -r -p "  Docker image: a release tag, ${repo}@sha256:<digest>, or Enter for
  [${default_image:-none}]: " input && [[ -z "$input" ]]; then
                echo ""
                setup_fail "The input ended at the Docker image prompt, so no usable image was given and the Docker install stops. Nothing was pulled and no container was started."
            fi
            tag=""
            if [[ -z "$input" ]]; then
                DOCKER_IMAGE="$default_image"
            elif tn_release_tag_ok "$NETWORK" "$input"; then
                tag="$input"
                DOCKER_IMAGE="$(tn_docker_image_for_tag "$NETWORK" "$tag")" || DOCKER_IMAGE=""
            else
                DOCKER_IMAGE="$input"
                typed="$input"
            fi
            # A typed digest meets the mainnet rule; an image resolved from a release
            # tag, or the newest release's, already comes from a signed release.
            [[ -n "$DOCKER_IMAGE" ]] && validate_docker_image "$DOCKER_IMAGE" "$NETWORK" \
                && tn_docker_pull_repo_ok "$NETWORK" "${DOCKER_IMAGE%%@*}" \
                && { [[ -z "$typed" ]] || _setup_mainnet_digest_ok "$DOCKER_IMAGE"; } && break
            typed=""
            print_warn "Not usable: ${input:-${default_image:-(none)}}. Give a ${NETWORK} release tag such as $(_setup_tag_example), or the image by digest, such as $(_setup_image_example)."
        done
        if [[ -n "$tag" ]]; then
            check_release_floor "$tag"
        elif [[ -n "$typed" ]]; then
            check_release_floor "$typed"
        fi
    fi
    if ! validate_docker_image "$DOCKER_IMAGE" "$NETWORK" \
        || ! tn_docker_pull_repo_ok "$NETWORK" "${DOCKER_IMAGE%%@*}"; then
        setup_fail "Refusing the image ${DOCKER_IMAGE}: setup runs only ${repo}@sha256:<digest>."
    fi
    # The release tag goes into .node-meta beside the digest, so update-node.sh
    # --check can compare releases; a digest no release tag names is recorded alone.
    if [[ -z "$tag" && "$looked" == false ]]; then
        tag="$(tn_docker_release_tag_for "$NETWORK" "$DOCKER_IMAGE" 2>/dev/null)" || tag=""
    fi
    if [[ -z "$tag" ]]; then
        print_info "No ${NETWORK} release tag names ${DOCKER_IMAGE}; .node-meta records the digest only, and update-node.sh --check reports its release as unknown."
    fi
    RELEASE_TAG="$tag"

    print_step "Pulling Docker image: ${DOCKER_IMAGE}..."
    if ! docker pull "$DOCKER_IMAGE" 9>&-; then
        setup_fail "Failed to pull Docker image: ${DOCKER_IMAGE}"
    fi
    if ! tn_docker_holds_digest "$DOCKER_IMAGE"; then
        setup_fail "Docker does not hold ${DOCKER_IMAGE} under that digest after the pull (digest mismatch); the image was not used."
    fi
    print_ok "Docker image pulled: ${DOCKER_IMAGE}"
    # The image's binary must be built for this network (its Build Features line)
    # before any container of it starts or .node-meta names it.
    if ! tn_docker_image_network_ok "$NETWORK" "$DOCKER_IMAGE" setup_progress; then
        setup_fail "Refusing the image ${DOCKER_IMAGE}: it is not a ${NETWORK} image (see above). No container was started and .node-meta was not written."
    fi

    BINARY_PATH="docker"
}

_preflight_existing() {
    print_step "Locating existing binary..."

    local found input msg
    # --binary-path names it. Otherwise look for one, then ask (interactive only: a
    # --json run has no stdin to answer from).
    if [[ -z "${BINARY_PATH:-}" ]]; then
        found=$(command -v telcoin-network 2>/dev/null || \
                find /usr/local/bin /opt /home -name "telcoin-network" -type f 2>/dev/null | head -1 || \
                echo "")

        if [[ -n "$found" ]]; then
            print_info "Found: ${found}"
            if confirm "Use this binary?"; then
                BINARY_PATH="$found"
            fi
        fi
    fi

    if [[ -z "${BINARY_PATH:-}" ]]; then
        if json_mode; then
            setup_fail "--install-method existing needs --binary-path PATH: no telcoin-network binary was found on PATH or under /usr/local/bin, /opt or /home."
        fi
        while true; do
            read -r -p "  Full path to telcoin binary: " input
            BINARY_PATH="$input"
            msg="$(binary_path_ok)" && break
            print_warn "$msg"
        done
    fi

    check_binary_path
    if ! verify_binary "$BINARY_PATH"; then
        setup_fail "Cannot verify binary at ${BINARY_PATH}."
    fi
    if [[ "$NETWORK" == "mainnet" ]]; then
        check_binary_mainnet
    fi
}

# Stop setup unless the node binary at BINARY_PATH is a mainnet build, judged as a
# mainnet release binary is (tn_release_version_ok on its --version, no version
# wanted): exactly one "Build Features:" line, and it is empty. A testnet or a test
# build is refused before it makes keys or .node-meta names it. The binary runs only
# once it passed _tn_root_binary_ok (setup runs it as root), and its --version gets
# 30 seconds where coreutils timeout exists.
check_binary_mainnet() {
    local v="" why="" rc=0
    if ! _tn_root_binary_ok "$BINARY_PATH"; then
        setup_fail "refusing ${BINARY_PATH}: the node binary must be a root-owned file, not group- or other-writable, in root-owned directories."
    fi
    if command -v timeout >/dev/null 2>&1; then
        v="$(timeout -k 5 30 "$BINARY_PATH" --version 2>&1)" || rc=$?
    else
        v="$("$BINARY_PATH" --version 2>&1)" || rc=$?
    fi
    case "$rc" in
        0) ;;
        124|137) setup_fail "Refusing the node binary at ${BINARY_PATH}: its --version did not finish within 30 seconds, so whether it is a mainnet build cannot be told. The binary was stopped and not used." ;;
        *) setup_fail "Refusing the node binary at ${BINARY_PATH}: its --version did not run, so whether it is a mainnet build cannot be told. The binary was not used." ;;
    esac
    why="$(tn_release_version_ok "$v" mainnet "" 2>&1 >/dev/null)" && return 0
    why="${why##*\[WARN\]}"
    why="${why#"${RESET:-}"}"
    setup_fail "Refusing the node binary at ${BINARY_PATH}: it is not a mainnet build (${why# }). A mainnet node runs telcoin-network built with no build features (cargo build -p telcoin-network --bin telcoin-network --release --locked). The binary was not used."
}

# 0 when BINARY_PATH can go into the start wrapper: an absolute path of letters, digits
# and . _ / - (the wrapper holds it unquoted and runs as root) naming an executable file
# (the wrapper execs it from systemd, where a relative path or a missing file only shows
# up as a crash loop) that passes _tn_root_binary_ok and that the service account can
# read and run (tn_service_user_can_run). Otherwise 1, with the reason on stdout.
binary_path_ok() {
    case "${BINARY_PATH:-}" in
        /*) ;;
        *) printf 'The node binary path must be absolute: %s' "${BINARY_PATH:-(empty)}"; return 1 ;;
    esac
    if ! validate_setup_path "$BINARY_PATH"; then
        printf 'The node binary path may hold only letters, digits and . _ / -, because the start wrapper runs it: %s' "$BINARY_PATH"
        return 1
    fi
    if [[ ! -f "$BINARY_PATH" || ! -x "$BINARY_PATH" ]]; then
        printf 'No executable node binary at %s.' "$BINARY_PATH"
        return 1
    fi
    # The start-script writer and the keytool refuse what these two refuse; say it
    # here, before anything is written.
    if ! _tn_root_binary_ok "$BINARY_PATH"; then
        printf 'refusing %s: the node binary must be a root-owned file, not group- or other-writable, in root-owned directories.' "$BINARY_PATH"
        return 1
    fi
    if ! tn_service_user_can_run "$TN_ROOT_BINARY_REAL"; then
        printf 'refusing %s: the service account %s cannot read and run %s; make it readable and executable (for example chmod 0755) in directories that account can enter.' "$BINARY_PATH" "${SERVICE_USER:-}" "$TN_ROOT_BINARY_REAL"
        return 1
    fi
    return 0
}

# Stop setup unless binary_path_ok accepts BINARY_PATH.
check_binary_path() {
    local msg=""
    msg="$(binary_path_ok)" || setup_fail "$msg"
    return 0
}

step_network() {
    print_header "Step 2 of 8: Network Selection"
    select_network
}

step_config() {
    print_header "Step 3 of 8: Node Configuration"

    # JSON mode: ports and directory paths come from flags/defaults set by the
    # orchestrator (the validator's addresses + multiaddrs are handled in
    # step_generate_keys). Run the same step, non-interactively.
    if json_mode; then
        print_ok "Configuration set (non-interactive)"
        if [[ "$RPC_VIA_GATEWAY" == "true" && -n "$PUBLIC_RPC_DOMAIN" ]]; then
            print_info "RPC access:  $(public_rpc_gateway_access)"
        else
            print_info "RPC access:  $([[ "$ENABLE_PUBLIC_RPC" == "true" ]] && echo "public (https://${PUBLIC_RPC_DOMAIN}/ + wss://${PUBLIC_RPC_DOMAIN}/)" || echo private)"
        fi
        print_info "Ports: P2P ${P2P_PORT} / worker ${WORKER_PORT} / RPC ${RPC_PORT} / metrics ${METRICS_PORT}"
        return 0
    fi

    # RPC access: a flag decides it up front (no prompt); otherwise ask.
    if [[ "$NO_PUBLIC_RPC" == "true" ]]; then
        print_ok "RPC access: private (--no-public-rpc)"
    elif [[ -n "$PUBLIC_RPC_DOMAIN" && "$RPC_VIA_GATEWAY" == "true" ]]; then
        print_ok "RPC access (--rpc-domain): $(public_rpc_gateway_access)"
    elif [[ -n "$PUBLIC_RPC_DOMAIN" ]]; then
        print_ok "RPC access: public -- https://${PUBLIC_RPC_DOMAIN}/ + wss://${PUBLIC_RPC_DOMAIN}/ (--rpc-domain)"
    elif [[ -n "$RPC_PRIVATE_NOTE" ]]; then
        public_rpc_no_domain_notice
    else
        prompt_public_rpc
    fi
    public_rpc_url_warnings

    echo ""
    echo "  Port configuration (press Enter to accept defaults):"
    echo ""

    # Each answer is checked where it is read: the metrics port goes into the root-run
    # start wrapper, the RPC port into .node-meta.
    prompt_port P2P_PORT "P2P primary port"
    prompt_port WORKER_PORT "P2P worker port "
    prompt_port RPC_PORT "RPC port        "
    prompt_port METRICS_PORT "Metrics port    "

    echo ""
    print_info "Data dir:    ${DATA_DIR}"
    print_info "Config dir:  ${CONFIG_DIR}"
    print_info "Log dir:     ${LOG_DIR}"
    print_info "Install dir: ${INSTALL_DIR}"
    echo ""

    if ! confirm "Use these default paths?"; then
        prompt_setup_path CONFIG_DIR "Config directory "
        prompt_setup_path LOG_DIR "Log directory    "
        prompt_setup_path INSTALL_DIR "Install directory"
    fi

    echo ""
    print_info "Advertised node name (optional) -- a public label for this node."
    print_info "Leave blank for none; you can set or change it later in the dashboard."
    read -r -p "  Advertised node name [none]: " ADVERTISED_NAME
    ADVERTISED_NAME="$(printf '%s' "$ADVERTISED_NAME" | tr -d '[:space:]')"
    if [[ -n "$ADVERTISED_NAME" && ! "$ADVERTISED_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]]; then
        print_warn "Invalid name -- ignoring (set it later in the dashboard)."
        ADVERTISED_NAME=""
    fi

    print_ok "Configuration set"
}

# Interactive RPC-access choice (step_config). Public = a DNS name for this node that
# Caddy serves as https:// + wss:// and that is advertised in node-info.yaml, so gateways
# and wallets can discover it; reth itself stays on 127.0.0.1 either way. Sets
# ENABLE_PUBLIC_RPC / PUBLIC_RPC_DOMAIN / RPC_INBOUND_IP. The enable runs at the end of
# setup (step_public_rpc), once the node is up. On a mainnet validator (RPC_VIA_GATEWAY)
# the name is its worker gateway's instead: no Caddy site here, so no inbound IP.
prompt_public_rpc() {
    echo "  RPC access:"
    echo ""
    echo "  1) Private (default) -- RPC reachable from this server only (127.0.0.1)."
    echo "              No DNS or firewall changes needed. Best for personal use,"
    echo "              development, and internal tooling."
    echo ""
    if [[ "$RPC_VIA_GATEWAY" == "true" ]]; then
        echo "  2) Gateway name      -- https://<domain>/, the name of your worker gateway,"
        echo "              advertised in node-info.yaml (https only). No public RPC"
        echo "              site runs on this host."
    else
        echo "  2) Public            -- https://<domain>/ and wss://<domain>/ served by"
        echo "              Caddy (automatic TLS) and advertised to the network in"
        echo "              node-info.yaml. reth itself stays on 127.0.0.1."
    fi
    echo ""
    # On mainnet a node with no RPC URL still advertises one: the default name that
    # key generation writes for the worker gateway (setup_rpc_advertise_record).
    if [[ "$NETWORK" == "mainnet" ]]; then
        print_info "Enter accepts the default name v<first five characters of the BLS key>.telcoin.network, shown after key generation."
        echo ""
    fi
    local rpc_choice input
    while true; do
        read -r -p "  Enter choice [1]: " rpc_choice
        rpc_choice="${rpc_choice:-1}"
        case "$rpc_choice" in
            1|2) break ;;
            *) print_warn "Please enter 1 or 2." ;;
        esac
    done
    if [[ "$rpc_choice" != "2" ]]; then
        ENABLE_PUBLIC_RPC="false"
        return 0
    fi

    echo ""
    local label="Public RPC domain [none = private]" blank="No domain entered -- RPC stays private."
    if [[ "$RPC_VIA_GATEWAY" == "true" ]]; then
        print_info "Enter the DNS name of your worker gateway. It is advertised as https://<name>/"
        print_info "only (no WebSocket URL), and its A record points at the static public IP of"
        print_info "your worker gateway host (OPERATOR.md 4.15). Leave blank for the default name."
        label="Worker gateway name [none = the default name]"
        blank="No name entered -- key generation advertises the default name."
    else
        print_info "Public RPC needs a DNS name for THIS node. Use the node's own public name"
        # network-gated: example hostname in a prompt shown on every network; the operator types their own
        print_info "for the RPC endpoint, e.g. node7.adiri.telcoin.network."
        print_info "The Node Manager dashboard, if you enable it later, needs a DIFFERENT hostname:"
        # network-gated: example hostname in a prompt shown on every network
        print_info "dashboard.<your-node-domain> (e.g. dashboard.node7.adiri.telcoin.network) --"
        print_info "one name cannot serve both."
        print_info "Before setup finishes, point the name's DNS A record at this server's INBOUND"
        print_info "public IP and allow inbound TCP 80 + 443 (Caddy gets its TLS certificate over"
        print_info "them). If DNS is not ready in time, setup still completes and prints the one"
        print_info "command that enables public RPC later. Leave blank to stay private."
    fi
    echo ""
    while true; do
        read -r -p "  ${label}: " input
        input="$(normalize_rpc_domain "$input")"
        if [[ -z "$input" ]]; then
            print_info "$blank"
            ENABLE_PUBLIC_RPC="false"
            PUBLIC_RPC_DOMAIN=""
            return 0
        fi
        validate_rpc_domain "$input" && break
        # network-gated: example hostname in a message shown on every network
        print_warn "Not a bare hostname: ${input}. Enter just the name, e.g. node7.adiri.telcoin.network (no https://, no path, no IP address)."
    done
    PUBLIC_RPC_DOMAIN="$input"
    ENABLE_PUBLIC_RPC="true"
    if [[ "$RPC_VIA_GATEWAY" == "true" ]]; then
        print_ok "RPC access: $(public_rpc_gateway_access)"
        derive_public_rpc_urls
        return 0
    fi

    echo ""
    print_info "Inbound public IP the A record points at. Only needed behind NAT or on a"
    print_info "multi-IP server, where it can differ from the auto-detected (egress) IP."
    while true; do
        read -r -p "  Inbound public IP [${RPC_INBOUND_IP:-auto-detect}]: " input
        input="$(printf '%s' "$input" | tr -d '[:space:]')"
        if [[ -z "$input" ]]; then
            break
        elif validate_public_ip "$input"; then
            RPC_INBOUND_IP="$input"
            break
        fi
        print_warn "Not a valid IPv4/IPv6 address -- try again, or press Enter to auto-detect."
    done
    print_ok "RPC access: public -- https://${PUBLIC_RPC_DOMAIN}/ + wss://${PUBLIC_RPC_DOMAIN}/"
    derive_public_rpc_urls
}

# Canonical form of an RPC domain: whitespace removed, lowercased, one trailing dot (FQDN
# form) dropped. tr, not ${var,,}, to stay bash 3.2 safe.
normalize_rpc_domain() {
    local d
    d="$(printf '%s' "${1:-}" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
    printf '%s' "${d%.}"
}

# 0 when <hostname> is a bare DNS name Caddy can get a certificate for: two or more
# dot-separated labels of [A-Za-z0-9-] (no leading/trailing hyphen, at most 63 chars
# each), at most 253 chars in all, no scheme, port or path, and not an IPv4 address.
# The label regex is install-caddy.sh's caddy_validate_domain, so a name accepted here
# is accepted there.
validate_rpc_domain() {
    local d="${1:-}"
    [[ -n "$d" && "${#d}" -le 253 ]] || return 1
    if [[ "$d" =~ ^[0-9.]+$ ]]; then
        return 1
    fi
    if [[ "$d" =~ [^.]{64} ]]; then     # a DNS label is at most 63 characters
        return 1
    fi
    [[ "$d" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$ ]]
}

# Validate the public-RPC flags once, before any step touches the box, and derive
# ENABLE_PUBLIC_RPC. A bad combination or a malformed URL stops setup (setup_fail). A
# public-RPC flag without a usable hostname is not an error: RPC stays private and
# public_rpc_no_domain_notice says how to enable it later (--json: here; interactive: in
# step_config, after the welcome screen clears). A URL on a private address and an invalid
# --public-ip (dropped from both PUBLIC_IP and the Caddy pass-through) only warn, through
# public_rpc_url_warnings, at the same point.
init_public_rpc_flags() {
    local err="" flag url kind
    if [[ "$NO_PUBLIC_RPC" == "true" ]]; then
        if [[ -n "$PUBLIC_RPC_DOMAIN" || "$RPC_PUBLIC_REQUESTED" == "true" ]]; then
            err="--no-public-rpc conflicts with --rpc-domain / --rpc-public -- pick one."
        fi
    elif [[ -n "$PUBLIC_RPC_DOMAIN" ]] && ! validate_rpc_domain "$PUBLIC_RPC_DOMAIN"; then
        # network-gated: example hostname in a message shown on every network
        err="invalid --rpc-domain ${PUBLIC_RPC_DOMAIN} -- give a bare hostname such as node7.adiri.telcoin.network (no https://, no path, no IP address)."
    elif [[ "$RPC_DOMAIN_GIVEN" == "true" && -z "$PUBLIC_RPC_DOMAIN" ]]; then
        RPC_PRIVATE_NOTE="no public RPC domain given (--rpc-domain was empty)"
    elif [[ "$RPC_PUBLIC_REQUESTED" == "true" && -z "$PUBLIC_RPC_DOMAIN" ]]; then
        RPC_PRIVATE_NOTE="no public RPC domain given (--rpc-public without --rpc-domain <hostname>)"
    fi
    if [[ -n "$err" ]]; then
        setup_fail "$err"
    fi
    # The four URL flags as given. derive_public_rpc_urls fills only the empty ones, from a
    # domain validate_rpc_domain accepted, so it needs no second check.
    for flag in --rpc-http --rpc-ws --public-rpc-url --public-ws-url; do
        case "$flag" in
            --rpc-http)       url="$ADVERTISE_RPC_HTTP"; kind=http ;;
            --rpc-ws)         url="$ADVERTISE_RPC_WS"; kind=ws ;;
            --public-rpc-url) url="$PUBLIC_RPC_URL"; kind=http ;;
            *)                url="$PUBLIC_WS_URL"; kind=ws ;;
        esac
        [[ -n "$url" ]] || continue
        if ! validate_rpc_url "$url" "$kind"; then
            # network-gated: example hostname in a message shown on every network
            setup_fail "invalid ${flag} ${url} -- give a ${kind}:// or ${kind}s:// URL with a host name or IP address, such as ${kind}s://node7.adiri.telcoin.network/ (no spaces, quotes or user@ part)."
        fi
        if rpc_url_is_private "$url"; then
            RPC_INPUT_WARNINGS+=("${flag} ${url} is on a private address or name: wallets on the internet cannot reach it.")
        fi
    done
    if [[ -n "$RPC_INBOUND_IP" ]] && ! validate_public_ip "$RPC_INBOUND_IP"; then
        RPC_INPUT_WARNINGS+=("--public-ip ${RPC_INBOUND_IP} is not an IPv4 or IPv6 address; ignoring it.")
        RPC_INBOUND_IP=""
        PUBLIC_IP=""
    fi
    if [[ -n "$PUBLIC_RPC_DOMAIN" ]]; then
        ENABLE_PUBLIC_RPC="true"
    fi
    derive_public_rpc_urls
    # A --json run, and an interactive run over a node .node-meta records, know here
    # whether it is a mainnet validator's (another interactive run knows once the network
    # is chosen): the notes below, and the URLs keygen gets, follow from it.
    setup_rpc_gateway_posture
    if [[ -n "$RPC_PRIVATE_NOTE" ]] && json_mode; then
        public_rpc_no_domain_notice
    fi
    # --json: the flags are final here. Interactive: step_config warns, once the welcome
    # screen has cleared and the prompt may have supplied a domain.
    if json_mode; then
        public_rpc_url_warnings
    fi
    return 0
}

# --binary-path names the binary of an existing install, and in --json mode implies
# --install-method existing. It must be absolute: the start wrapper runs it from
# systemd. Source and docker installs bring their own binary, so there it is ignored,
# with a warning. Whether the file runs is checked after check_root.
init_install_flags() {
    case "$INSTALL_METHOD" in
        ""|source|release|docker|existing) ;;
        *) setup_fail "unknown --install-method ${INSTALL_METHOD} (expected source, release, docker or existing)" ;;
    esac
    # --build-ref is the older name of --release-tag; the two must agree.
    if [[ -n "$RELEASE_TAG" && -n "$JSON_BUILD_REF" && "$RELEASE_TAG" != "$JSON_BUILD_REF" ]]; then
        setup_fail "--release-tag ${RELEASE_TAG} and --build-ref ${JSON_BUILD_REF} name different releases."
    fi
    RELEASE_TAG="${RELEASE_TAG:-$JSON_BUILD_REF}"
    JSON_BUILD_REF="$RELEASE_TAG"
    # Both name the image to run; neither is dropped in favour of the other.
    if [[ -n "$DOCKER_IMAGE" && -n "$RELEASE_TAG" ]]; then
        setup_fail "Give --docker-image or --release-tag, not both."
    fi
    if [[ "$ALLOW_DIRTY" == "true" ]] && json_mode; then
        setup_fail "--allow-dirty is taken in an interactive run only."
    fi
    [[ -n "$BINARY_PATH" ]] || return 0
    if [[ -z "$INSTALL_METHOD" ]] && json_mode; then
        INSTALL_METHOD="existing"
    fi
    case "$INSTALL_METHOD" in
        ""|existing) ;;
        *)
            setup_warn "--binary-path is used only with --install-method existing; ignoring it."
            BINARY_PATH=""
            return 0
            ;;
    esac
    case "$BINARY_PATH" in
        /*) ;;
        *) setup_fail "--binary-path must be an absolute path: ${BINARY_PATH}" ;;
    esac
    return 0
}

# Check the node flags before anything touches the box: --bootstrap-peers must name a
# readable regular file of at most 64 KiB, --state-export-keep a whole number from 1 to
# 999999. --state-export-keep turns state export on, and a warning says so. Whether the
# release knows each flag, and whether it accepts the peers map, is asked later by
# prepare_node_extra_flags, once the binary or image is known. Warnings wait in
# NODE_FLAG_WARNINGS: --json prints them here, interactive setup after the welcome screen.
# --admission takes open, grace or closed (or the node's own Open, Grace, Closed), kept
# in lower case; --trusted-nodes names a file as --bootstrap-peers does, or is default
# or none, which name no file and skip its checks. A file and default come with
# --admission, except where the run can take a recorded mode (admission_read_back): a
# --json finalize takes keygen's, an interactive run an earlier install's, and the pair
# is checked after that read-back; none needs no mode. A --release-tag known here is held to
# MIN_ADMISSION_VERSION in this preflight, before a build or a download;
# prepare_node_extra_flags asks again about the release the run installs.
init_node_extra_flags() {
    local msg="" rc=0
    if [[ -n "$BOOTSTRAP_PEERS_SRC" ]]; then
        msg="$(peers_file_ok "$BOOTSTRAP_PEERS_SRC")" || setup_fail "--bootstrap-peers: ${msg}."
    fi
    case "$ADMISSION_MODE" in
        "") ;;
        open|Open) ADMISSION_MODE=open ;;
        grace|Grace) ADMISSION_MODE=grace ;;
        closed|Closed) ADMISSION_MODE=closed ;;
        *) setup_fail "--admission takes open, grace or closed, not ${ADMISSION_MODE}." ;;
    esac
    if [[ -n "$ADMISSION_MODE" && -n "$RELEASE_TAG" ]]; then
        tn_node_supports_admission "$RELEASE_TAG" || rc=$?
        [[ $rc -ne 1 ]] || admission_release_refused "$RELEASE_TAG"
    fi
    if trusted_nodes_is_file; then
        msg="$(trusted_nodes_file_ok "$TRUSTED_NODES_SRC")" || setup_fail "--trusted-nodes: ${msg}."
    fi
    if { trusted_nodes_is_file || [[ "$TRUSTED_NODES_SRC" == default ]]; } \
        && [[ -z "$ADMISSION_MODE" ]] && json_mode && [[ "$JSON_PHASE" != "finalize" ]]; then
        setup_fail "--trusted-nodes needs --admission open, grace or closed: the trusted nodes go into network-config together with the admission mode."
    fi
    if [[ -n "$STATE_EXPORT_KEEP" ]]; then
        if [[ ! "$STATE_EXPORT_KEEP" =~ ^[1-9][0-9]{0,5}$ ]]; then
            setup_fail "--state-export-keep needs a whole number from 1 to 999999, not ${STATE_EXPORT_KEEP}."
        fi
        if [[ "$STATE_EXPORT_ENABLE" != "true" ]]; then
            NODE_FLAG_WARNINGS+=("--state-export-keep ${STATE_EXPORT_KEEP} turns state export on: the node also gets --enable-state-export.")
        fi
        STATE_EXPORT="$STATE_EXPORT_KEEP"
    elif [[ "$STATE_EXPORT_ENABLE" == "true" ]]; then
        STATE_EXPORT="unlimited"
        NODE_FLAG_WARNINGS+=("--enable-state-export without --state-export-keep keeps every export, each a full copy of the execution state, until the data volume fills. Add --state-export-keep N to keep only the newest N.")
    fi
    if json_mode; then
        node_flag_warnings
    fi
    return 0
}

# Print the notes init_node_extra_flags collected, once.
node_flag_warnings() {
    local note
    for note in ${NODE_FLAG_WARNINGS[@]+"${NODE_FLAG_WARNINGS[@]}"}; do
        setup_warn "$note"
    done
    NODE_FLAG_WARNINGS=()
    return 0
}

# 0 when FILE can hold a peers map: a readable regular file of at most 64 KiB that its
# group and other users can read too. The map reaches the node as one command-line
# argument, and Linux allows 128 KiB for one. The read bits matter because the map does
# not stay private anyway: the installed copy is 0644, and the parse check passes the map
# on the command line of the node binary, where other local users can see it. Every
# network_address in it must be one the node can dial (tn_map_addr_check: an IP
# address, UDP, QUIC v1); the node's parser, asked later, accepts a DNS name the node
# never resolves. Otherwise 1, with the reason on stdout.
peers_file_ok() {
    _setup_map_file_ok "$1" peers "the installed copy is world-readable (0644) and the check passes the map on the command line of the node binary, where other users can see it" || return 1
    tn_map_addr_check "$1"
}

# 0 when FILE can hold a trusted nodes map: a file by the rules of a peers map (the map
# never reaches a command line, but it does not stay private either: the installed copy
# is 0644, so the service user can read it; and a list of hubs never comes near 64 KiB),
# in the shape the node reads (tn_trusted_nodes_shape_ok, the check edit-config runs
# too, addresses included, with the worker ids of the workers DATA_DIR's node runs).
# The node has no check flag for this map and stops at start on one it cannot read, so
# this runs before anything is written: in the preflight, on a recorded map read back
# and just before the install, where the node binary reads it too
# (install_trusted_nodes). Otherwise 1, with the reason on stdout.
trusted_nodes_file_ok() {
    _setup_map_file_ok "$1" "trusted nodes" "the installed copy is world-readable (0644)" || return 1
    tn_trusted_nodes_shape_ok "$1" "$(tn_local_worker_count "${DATA_DIR:-}")"
}

# 0 when TRUSTED_NODES_SRC names the operator's trusted nodes map, a file: not empty and
# not one of the words none and default.
trusted_nodes_is_file() {
    case "$TRUSTED_NODES_SRC" in
        ""|none|default) return 1 ;;
    esac
    return 0
}

# _setup_map_file_ok FILE KIND WHY -- the checks of peers_file_ok and
# trusted_nodes_file_ok. KIND names the map in the refusals ("a KIND file", "a KIND
# map"); WHY ends the refusal of a file that other users cannot read.
_setup_map_file_ok() {
    local f="$1" kind="$2" why="$3" size="" mode=""
    if [[ ! -e "$f" ]]; then
        printf '%s does not exist' "$f"
        return 1
    fi
    if [[ ! -f "$f" ]]; then
        printf '%s is not a regular file' "$f"
        return 1
    fi
    if [[ ! -r "$f" ]]; then
        printf '%s is not readable' "$f"
        return 1
    fi
    # GNU stat, then BSD stat (macOS).
    mode="$(stat -L -c '%a' "$f" 2>/dev/null || true)"
    if [[ ! "$mode" =~ ^[0-7]+$ ]]; then
        mode="$(stat -L -f '%Lp' "$f" 2>/dev/null || true)"
    fi
    if [[ ! "$mode" =~ ^[0-7]+$ ]]; then
        printf 'could not read the permissions of %s' "$f"
        return 1
    fi
    if (( (8#$mode & 8#044) != 8#044 )); then
        printf '%s is mode %s: other users cannot read it. Setup accepts only a %s file that others can already read, because %s. Run chmod 644 %s first' "$f" "$mode" "$kind" "$why" "$f"
        return 1
    fi
    size="$(wc -c < "$f" 2>/dev/null)" || size=""
    size="${size//[[:space:]]/}"
    if [[ ! "$size" =~ ^[0-9]+$ ]]; then
        printf 'could not read the size of %s' "$f"
        return 1
    fi
    if [[ "$size" -gt 65536 ]]; then
        printf '%s is %s bytes; a %s map may have at most 65536 (64 KiB)' "$f" "$size" "$kind"
        return 1
    fi
    return 0
}

# A --json finalize is a new process, so the node flags it is not given come from what
# keygen recorded in .node-meta: BOOTSTRAP_PEERS_FILE names the installed peers map (empty
# or absent: none) and STATE_EXPORT is off, unlimited or N (absent: off). A recorded value
# that no longer holds stops the run before anything is written.
finalize_node_extra_flags() {
    local meta="${CONFIG_DIR}/.node-meta" v
    peers_read_back
    if [[ -z "$STATE_EXPORT" ]]; then
        setup_meta_read v STATE_EXPORT "$meta"
        case "$v" in
            ""|off|unlimited) ;;
            *)
                if [[ ! "$v" =~ ^[1-9][0-9]{0,5}$ ]]; then
                    setup_fail "STATE_EXPORT=${v} in ${meta} is not off, unlimited or a number from 1 to 999999."
                fi
                ;;
        esac
        STATE_EXPORT="${v:-off}"
    fi
    admission_read_back
    return 0
}

# --bootstrap-peers left out: BOOTSTRAP_PEERS_SRC from BOOTSTRAP_PEERS_FILE in .node-meta,
# the installed peers map (empty or absent: none). A recorded map that no longer holds
# stops the run before anything is written.
peers_read_back() {
    local meta="${CONFIG_DIR}/.node-meta" v msg=""
    [[ -z "$BOOTSTRAP_PEERS_SRC" ]] || return 0
    setup_meta_read v BOOTSTRAP_PEERS_FILE "$meta"
    if [[ -n "$v" ]]; then
        msg="$(peers_file_ok "$v")" || setup_fail "BOOTSTRAP_PEERS_FILE in ${meta}: ${msg}. Put the file back, or pass --bootstrap-peers FILE."
        BOOTSTRAP_PEERS_SRC="$v"
    fi
    return 0
}

# The admission flags a run leaves out come from .node-meta: ADMISSION_MODE (open,
# grace or closed; empty or absent: none) and TRUSTED_NODES_LOCAL_FILE, the operator's
# trusted nodes map as setup keeps it (a path, the copy; none, no trusted nodes at all;
# empty, no entries of the operator's). A host set up by an older release has no
# TRUSTED_NODES_LOCAL_FILE: there TRUSTED_NODES_FILE named the operator's map as it was
# installed, so a path in it is read back as the operator's map, which
# prepare_node_extra_flags then keeps as the copy (empty or absent: no entries). A
# --json finalize reads what keygen recorded (finalize_node_extra_flags); an
# interactive run reads what an earlier install wrote into network-config
# (prepare_node_extra_flags), so a re-run never drops it without a word. With a mode,
# the bootstrap peers map is read back too (peers_read_back; a finalize has done so
# already): committee_peers comes from it, so a re-run that keeps the mode keeps the
# committee peers it was written with. A recorded value that no longer holds, a key
# set twice, or a trusted nodes map or default with no mode, stops the run before
# anything is written; none needs no mode.
admission_read_back() {
    local meta="${CONFIG_DIR}/.node-meta" v="" msg="" key=TRUSTED_NODES_LOCAL_FILE rc=0
    if [[ -z "$ADMISSION_MODE" ]]; then
        setup_meta_read v ADMISSION_MODE "$meta"
        case "$v" in
            ""|open|grace|closed) ADMISSION_MODE="$v" ;;
            *) setup_fail "ADMISSION_MODE=${v} in ${meta} is not open, grace or closed. Fix the line, or pass --admission." ;;
        esac
    fi
    [[ -z "$ADMISSION_MODE" ]] || peers_read_back
    if [[ -z "$TRUSTED_NODES_SRC" ]]; then
        # meta_get, not setup_meta_read: an absent key (rc 1) is an older host's
        # record, and an empty one is not.
        v="$(meta_get TRUSTED_NODES_LOCAL_FILE "$meta" 2>/dev/null)" || rc=$?
        case "$rc" in
            0) ;;
            1)
                key=TRUSTED_NODES_FILE
                setup_meta_read v TRUSTED_NODES_FILE "$meta"
                ;;
            *) setup_fail "TRUSTED_NODES_LOCAL_FILE is set more than once in ${meta}; remove the extra lines and run setup again." ;;
        esac
        if [[ "$key" == TRUSTED_NODES_LOCAL_FILE && "$v" == none ]]; then
            TRUSTED_NODES_SRC=none
        elif [[ -n "$v" ]]; then
            msg="$(trusted_nodes_file_ok "$v")" || setup_fail "${key} in ${meta}: ${msg}. Put the file back, or pass --trusted-nodes FILE, default or none."
            TRUSTED_NODES_SRC="$v"
        fi
    fi
    if [[ -z "$ADMISSION_MODE" ]]; then
        if trusted_nodes_is_file; then
            setup_fail "A trusted nodes map (${TRUSTED_NODES_SRC}) but no admission mode: pass --admission open, grace or closed."
        elif [[ "$TRUSTED_NODES_SRC" == default ]]; then
            setup_fail "--trusted-nodes default but no admission mode: pass --admission open, grace or closed."
        fi
    fi
    return 0
}

# --rpc-domain <d> is the same information as --rpc-http https://<d>/ --rpc-ws wss://<d>/
# --public-rpc-url https://<d> --public-ws-url wss://<d>, so fill whichever of those is
# still EMPTY from PUBLIC_RPC_DOMAIN: an explicit flag always wins. The advertised pair
# (node-info.yaml, keygen) keeps the trailing slash that install-caddy.sh rpc-enable writes;
# the .node-meta pair has none, as the fleet records it. RPC_ADVERTISE_DERIVED marks an
# --rpc-http supplied here, which step_generate_keys checks the keytool supports before
# passing it. No domain: nothing changes. Safe to call more than once.
derive_public_rpc_urls() {
    local d="$PUBLIC_RPC_DOMAIN"
    [[ -n "$d" ]] || return 0
    if [[ -z "$ADVERTISE_RPC_HTTP" ]]; then
        ADVERTISE_RPC_HTTP="https://${d}/"
        RPC_ADVERTISE_DERIVED=true
    fi
    [[ -n "$ADVERTISE_RPC_WS" ]] || ADVERTISE_RPC_WS="wss://${d}/"
    [[ -n "$PUBLIC_RPC_URL" ]] || PUBLIC_RPC_URL="https://${d}"
    [[ -n "$PUBLIC_WS_URL" ]] || PUBLIC_WS_URL="wss://${d}"
    return 0
}

# setup_rpc_gateway_posture -- a mainnet node that runs admission closed is a validator
# (nothing else tells one apart: the key generation before genesis runs for observers
# too), and a mainnet validator's public RPC is served by its worker gateway, never by
# a Caddy site on the validator. There --rpc-domain <d> and --rpc-http <url> name the
# gateway: an https URL and no WebSocket URL, so the wss URLs --rpc-domain derives are
# dropped and a --rpc-ws given is dropped with a warning. An --rpc-http that is not
# https:// stops setup. Sets RPC_VIA_GATEWAY. Called as soon as the network and the
# admission mode are known, before anything uses them: a --json run checks its flags in
# init_public_rpc_flags (NETWORK is set later, by json_set_network, from the --network
# read here; --admission may still be in the case it was given in), an interactive one
# once the network is chosen (step_preflight). step_generate_keys asks again, and so does
# a finalize once it has read the mode back. A run that takes the admission mode it is
# not given from .node-meta (a finalize, an interactive run: admission_read_back) knows
# it from there in init_public_rpc_flags already, and an interactive one takes the
# recorded network until the menu sets one; a flag given wins. A --json keygen records
# the mode it is given, so its flags alone decide. Safe to call more than once.
setup_rpc_gateway_posture() {
    local net="$NETWORK" mode="$ADMISSION_MODE" meta="${CONFIG_DIR}/.node-meta" w
    if [[ -z "$net" ]] && json_mode; then
        net="$JSON_NETWORK_INPUT"
    fi
    if [[ -f "$meta" ]] && { ! json_mode || [[ "$JSON_PHASE" == "finalize" ]]; }; then
        [[ -n "$net" ]] || net="$(meta_get NETWORK "$meta" 2>/dev/null)" || net=""
        [[ -n "$mode" ]] || mode="$(meta_get ADMISSION_MODE "$meta" 2>/dev/null)" || mode=""
    fi
    mode="$(printf '%s' "$mode" | tr '[:upper:]' '[:lower:]')"
    [[ "$net" == "mainnet" && "$mode" == "closed" ]] || return 0
    RPC_VIA_GATEWAY=true
    # No NETWORK yet: an interactive run before its welcome screen. Nothing on the host
    # has changed, and that screen clears what prints here, so step_config prints the
    # warning with the other RPC notes.
    case "$ADVERTISE_RPC_HTTP" in
        ""|https://*) ;;
        *) setup_fail "--rpc-http ${ADVERTISE_RPC_HTTP} is refused: a mainnet validator's RPC URL (admission closed) is its worker gateway's, and must be https://. Pass --rpc-http https://<name>/ or --rpc-domain <name>.$({ json_mode || [[ -z "$NETWORK" ]]; } && printf ' Nothing on this host was changed.')" ;;
    esac
    if [[ -n "$ADVERTISE_RPC_WS" && "$ADVERTISE_RPC_WS" != "wss://${PUBLIC_RPC_DOMAIN}/" ]]; then
        w="--rpc-ws ${ADVERTISE_RPC_WS} is dropped: on a mainnet validator (admission closed) the RPC URL names its worker gateway, which serves HTTPS only, so node-info.yaml advertises no WebSocket URL."
        if json_mode || [[ -n "$NETWORK" ]]; then
            setup_warn "$w"
        else
            RPC_INPUT_WARNINGS+=("$w")
        fi
    fi
    ADVERTISE_RPC_WS=""
    PUBLIC_WS_URL=""
    return 0
}

# setup_rpc_gateway_owned -- rc 0 when .node-meta records the URL worker 0 advertises as
# the worker gateway's (RPC_ADVERTISED_VIA=gateway, written by a mainnet keygen or by
# install-caddy.sh rpc-advertise). That record is the gateway's: setup neither rewrites
# it nor serves it through Caddy on this host.
setup_rpc_gateway_owned() {
    local v=""
    v="$(meta_get RPC_ADVERTISED_VIA "${CONFIG_DIR}/.node-meta" 2>/dev/null)" || v=""
    [[ "$v" == "gateway" ]]
}

# rc 0 when this node's public RPC is its worker gateway's: a mainnet validator, or a
# record that says so.
setup_rpc_via_gateway() {
    [[ "$RPC_VIA_GATEWAY" == "true" ]] || setup_rpc_gateway_owned
}

# Stop setup with MSG: an [ERROR] line on stderr, plus (--json) an error event and the
# run's done event, ok:false, with the same message. Once a done event has gone out,
# stdout gets nothing more. Exits 1.
setup_fail() {
    print_error "$1"
    if json_mode && [[ "$JSON_DONE_EMITTED" != "true" ]]; then
        json_event error "$1"
        json_done "{\"event\":\"done\",\"ok\":false,\"msg\":\"$(json_escape "$1")\"}"
    fi
    exit 1
}

# A warning for the operator: print_warn, plus (--json) a `log` event that starts with
# "WARNING:", which the Node Manager UI styles as a warning.
setup_warn() {
    print_warn "$1"
    if json_mode; then
        json_event log "WARNING: $1"
    fi
    return 0
}

# setup_meta_read VAR KEY FILE -- set VAR to KEY's value in FILE ('' when the key or the
# file is absent). A KEY set on more than one line has no single value (meta_get rc 2):
# setup stops with a message instead of guessing.
setup_meta_read() {
    local _val="" _rc=0
    _val="$(meta_get "$2" "$3" 2>/dev/null)" || _rc=$?
    if [[ $_rc -eq 2 ]]; then
        setup_fail "${2} is set more than once in ${3}; remove the extra lines and run setup again."
    fi
    printf -v "$1" '%s' "$_val"
}

# The passphrase rule for NETWORK, as a message (it never holds the passphrase).
setup_passphrase_rule() {
    local rule="The BLS key passphrase may not be empty, hold a line break, or start or end with whitespace"
    if [[ "${1:-}" == "mainnet" ]]; then
        rule="${rule}, and on mainnet it needs at least 16 bytes"
    fi
    printf '%s.' "$rule"
}

# --passphrase-stdin: read the BLS key passphrase from standard input into TN_SETUP_PASS,
# once: one line, without echo, one trailing CR dropped. TN_BLS_PASSPHRASE as well
# (moved into TN_SETUP_PASS at the top of this file) is refused, as is an empty or
# malformed value; the mainnet length rule follows once the network is known (json_check_keygen_inputs,
# step_generate_keys). Without the flag, records where an inherited value came from.
setup_read_passphrase() {
    local line="" cr=$'\r'
    if [[ "$PASSPHRASE_STDIN" != "true" ]]; then
        if [[ -n "$TN_SETUP_PASS" ]]; then
            TN_SETUP_PASS_SRC="env"
        fi
        return 0
    fi
    if [[ -n "$TN_SETUP_PASS" ]]; then
        TN_SETUP_PASS=""
        setup_fail "Give the BLS key passphrase one way: --passphrase-stdin or TN_BLS_PASSPHRASE, not both."
    fi
    if ! IFS= read -r -s line && [[ -z "$line" ]]; then
        setup_fail "--passphrase-stdin: no passphrase on standard input."
    fi
    TN_SETUP_PASS="${line%"$cr"}"
    line=""
    TN_SETUP_PASS_SRC="stdin"
    if ! tn_passphrase_ok "$TN_SETUP_PASS"; then
        setup_fail "--passphrase-stdin: $(setup_passphrase_rule)"
    fi
    return 0
}

# The passphrase for keygen, in TN_SETUP_PASS: the one given on standard input or (a
# --json run) in TN_BLS_PASSPHRASE, else asked for twice at the prompt. Whatever the
# source, it must pass tn_passphrase_ok for NETWORK; the prompt asks again until it does.
setup_keygen_passphrase() {
    local confirm_pass="" got=0
    if json_mode || [[ "$TN_SETUP_PASS_SRC" == "stdin" ]]; then
        [[ -n "$TN_SETUP_PASS" ]] || setup_fail "No BLS key passphrase: keygen takes it on standard input with --passphrase-stdin, or from TN_BLS_PASSPHRASE."
        tn_passphrase_ok "$TN_SETUP_PASS" "$NETWORK" || setup_fail "$(setup_passphrase_rule "$NETWORK")"
        return 0
    fi
    echo ""
    print_warn "Set a passphrase to encrypt your BLS validator key."
    print_warn "Store this securely -- you need it every time the node starts."
    print_info "$(setup_passphrase_rule "$NETWORK")"
    echo ""
    while true; do
        TN_SETUP_PASS=""
        confirm_pass=""
        got=0
        IFS= read -r -s -p "  Enter BLS key passphrase: " TN_SETUP_PASS || got=1
        echo ""
        IFS= read -r -s -p "  Confirm BLS key passphrase: " confirm_pass || got=1
        echo ""
        if [[ "$got" -ne 0 && -z "$TN_SETUP_PASS" ]]; then
            setup_fail "No BLS key passphrase was entered (end of input)."
        fi
        if [[ "$TN_SETUP_PASS" != "$confirm_pass" ]]; then
            print_warn "Passphrases do not match -- try again."
            continue
        fi
        if ! tn_passphrase_ok "$TN_SETUP_PASS" "$NETWORK"; then
            print_warn "$(setup_passphrase_rule "$NETWORK") Try again."
            continue
        fi
        break
    done
    confirm_pass=""
    TN_SETUP_PASS_SRC="prompt"
    return 0
}

# Take the update lock right after the root check, so setup never runs beside
# update-node.sh, edit-config.sh, install-caddy.sh or another setup, then bring a host an
# older release laid out to the root-owned layout before anything is written
# (setup_migrate_layout); release staging directories of earlier runs are removed
# (tn_staging_sweep). Held until step_create_service has started the node
# (setup_release_lock); json_on_exit releases it on every other way out. Safe to call
# twice.
setup_take_lock() {
    [[ "$SETUP_LOCK_HELD" == "true" ]] && return 0
    TN_EXIT_TRAP_OWNED=1
    if ! tn_acquire_update_lock; then
        setup_fail "Another setup or update holds the update lock ($(tn_update_lock_path))${TN_UPDATE_LOCK_HOLDER:+, PID ${TN_UPDATE_LOCK_HOLDER}}. Wait for it to finish, then run setup again."
    fi
    SETUP_LOCK_HELD=true
    # Release staging directories an earlier run left (it was killed, say).
    tn_staging_sweep stale
    setup_migrate_layout
}

# Release the update lock when this run holds it. Never fails.
setup_release_lock() {
    [[ "$SETUP_LOCK_HELD" == "true" ]] || return 0
    tn_release_update_lock 2>/dev/null || true
    SETUP_LOCK_HELD=false
    return 0
}

# A re-run over an install made by an older release: tn_migrate_ownership makes its
# install, config and log directories root-owned and records OWNERSHIP_LAYOUT=2, which
# every root write below relies on. A first install (no .node-meta) or one already at
# layout 2: nothing to do. It never restarts the node. The service account it reads
# from .node-meta does not replace the one this run was given.
setup_migrate_layout() {
    local rc=0 user="$SERVICE_USER" group="$SERVICE_GROUP"
    tn_migrate_ownership setup_progress || rc=$?
    SERVICE_USER="$user"
    SERVICE_GROUP="$group"
    case "$rc" in
        0) return 0 ;;
        1) setup_fail "The existing install has entries to review before setup can go on (see the messages above): a symlink, a special file, an unexpected owner, or a network that cannot be told." ;;
        3) setup_fail "This mainnet host was installed by an older release and is not migrated in place. Install a fresh host with this release." ;;
        *) setup_fail "Moving the existing install to root ownership failed (rc ${rc}); see the messages above." ;;
    esac
}

# Progress function for the library helpers (`fn step|log|warn MESSAGE`): the message on
# stderr and, in --json mode, as a log event (warnings start with WARNING:).
setup_progress() {
    case "${1:-}" in
        warn) setup_warn "${2:-}" ;;
        step) print_step "${2:-}" ;;
        *)    print_info "${2:-}" ;;
    esac
    if json_mode && [[ "${1:-}" != "warn" ]]; then
        json_event log "${2:-}"
    fi
    return 0
}

# Keep package maintenance from restarting the node behind the operator's back: a
# needrestart rule that never restarts the telcoin or docker services, and an apt rule
# that turns off the unattended-upgrades automatic reboot. Security updates still
# install; restarts and reboots are left to the operator. Both files are written
# root-owned 0644 through tn_write_root_file; a missing directory is created root 0755.
setup_write_restart_guards() {
    local d
    for d in /etc/needrestart/conf.d /etc/apt/apt.conf.d; do
        if [[ ! -e "$d" && ! -L "$d" ]]; then
            install -d -o root -g root -m 0755 -- "$d" \
                || setup_fail "Could not create ${d}."
        fi
    done
    # Here-documents, not pipes: the write runs in this shell, so a signal that ends
    # setup cannot leave a writer running after the lock is released.
    tn_write_root_file /etc/needrestart/conf.d/50-telcoin.conf 0644 <<'EOF' \
        || setup_fail "Could not write /etc/needrestart/conf.d/50-telcoin.conf."
# Managed by tn-node-deployment (setup-node.sh): needrestart never restarts the
# Telcoin node or Docker. Restart them yourself, one validator at a time.
$nrconf{override_rc}{qr(^telcoin)} = 0;
$nrconf{override_rc}{qr(^docker)} = 0;
EOF
    tn_write_root_file /etc/apt/apt.conf.d/52telcoin-no-reboot 0644 <<'EOF' \
        || setup_fail "Could not write /etc/apt/apt.conf.d/52telcoin-no-reboot."
// Managed by tn-node-deployment (setup-node.sh): updates install, reboots are manual.
Unattended-Upgrade::Automatic-Reboot "false";
EOF
    print_ok "Package updates will not restart the node or reboot the host"
}

# Hold REF, a source ref or a docker image, to the oldest release these scripts support
# on NETWORK (tn_ref_min_check). An older release tag stops setup. A ref that is not a
# release tag (main, a commit, an image digest) cannot be checked, so it only warns.
check_release_floor() {
    local msg="" rc=0
    msg="$(tn_ref_min_check "$1" "$NETWORK")" || rc=$?
    case "$rc" in
        0) ;;
        1) setup_fail "$msg" ;;
        *) setup_warn "$msg" ;;
    esac
    return 0
}

# Warn about the RPC inputs: each note init_public_rpc_flags collected (a URL on a private
# address, a dropped --public-ip), a domain only a private network resolves, and an
# advertised-RPC flag that will not end up in node-info.yaml as given. Run after
# derive_public_rpc_urls, once the domain is final.
public_rpc_url_warnings() {
    local d="$PUBLIC_RPC_DOMAIN" given="" note http="$ADVERTISE_RPC_HTTP" dom
    for note in ${RPC_INPUT_WARNINGS[@]+"${RPC_INPUT_WARNINGS[@]}"}; do
        setup_warn "$note"
    done
    if [[ -n "$d" ]] && rpc_url_is_private "https://${d}/"; then
        setup_warn "${d} is a private name (.local, .localhost or .internal): wallets on the internet cannot reach https://${d}/."
    fi
    if [[ -z "$d" ]]; then
        if [[ -n "$ADVERTISE_RPC_WS" && -z "$ADVERTISE_RPC_HTTP" ]]; then
            setup_warn "--rpc-ws ${ADVERTISE_RPC_WS} is ignored: the keytool accepts --rpc-ws only together with --rpc-http (pass --rpc-http too, or --rpc-domain)."
        fi
        return 0
    fi
    dom="https://${d}/"
    # A validator's --rpc-http that spells the --rpc-domain URL another way names the
    # same gateway: the keytool stores the two alike.
    if [[ "$RPC_VIA_GATEWAY" == "true" ]]; then
        http="$(setup_rpc_url_normal "$http")"
        dom="$(setup_rpc_url_normal "$dom")"
    fi
    if [[ "$http" != "$dom" ]]; then
        given="--rpc-http ${ADVERTISE_RPC_HTTP}"
    fi
    # A mainnet validator's --rpc-ws is dropped (setup_rpc_gateway_posture says so).
    if [[ "$RPC_VIA_GATEWAY" != "true" && "$ADVERTISE_RPC_WS" != "wss://${d}/" ]]; then
        given="${given:+${given} and }--rpc-ws ${ADVERTISE_RPC_WS}"
    fi
    if [[ -n "$given" && "$RPC_VIA_GATEWAY" == "true" ]]; then
        setup_warn "${given} differs from --rpc-domain ${d}: on a mainnet validator (admission closed) both name its worker gateway, and keygen advertises ${ADVERTISE_RPC_HTTP} for it, as given."
    elif [[ -n "$given" ]]; then
        setup_warn "${given} differs from --rpc-domain ${d}: keygen writes it to node-info.yaml as given, but enabling public RPC (install-caddy.sh --phase=rpc-enable) replaces it with https://${d}/ + wss://${d}/ once the node starts."
    fi
    return 0
}

validate_service_name() {
    local name="$1"
    local label="$2"
    if [[ ! "$name" =~ ^[a-zA-Z][a-zA-Z0-9_-]{0,31}$ ]]; then
        print_error "${label} name '${name}' is invalid."
        print_info "Must start with a letter, contain only letters/numbers/hyphens/underscores, max 32 chars."
        return 1
    fi
    return 0
}

# 0 when PATH is an absolute path of letters, digits and . _ / - with no ".." in it. The
# data, config, log and install directories and the node binary are written unquoted into
# the start wrapper and the unit, which run as root, so nothing else may get through.
# Same rule as the Node Manager UI's data directory check.
validate_setup_path() {
    [[ "${1:-}" =~ ^/[A-Za-z0-9._/-]+$ && "${1:-}" != *..* ]]
}

# 0 when ADDR is an execution address: 0x and 40 hex digits.
validate_exec_address() {
    [[ "${1:-}" =~ ^0x[0-9a-fA-F]{40}$ ]]
}

# Ask for the port in variable VAR ("LABEL [current]: ", Enter keeps it) until the answer
# is a port, 1 to 65535.
prompt_port() {
    local var="$1" label="$2" input
    while true; do
        read -r -p "  ${label} [${!var}]: " input
        input="${input:-${!var}}"
        if validate_port "$input"; then
            printf -v "$var" '%s' "$input"
            return 0
        fi
        print_warn "Not a port: ${input}. Enter a number from 1 to 65535."
    done
}

# Ask for the directory in variable VAR the same way, until validate_setup_path accepts it.
prompt_setup_path() {
    local var="$1" label="$2" input
    while true; do
        read -r -p "  ${label} [${!var}]: " input
        input="${input:-${!var}}"
        if validate_setup_path "$input"; then
            printf -v "$var" '%s' "$input"
            return 0
        fi
        print_warn "Not a usable path: ${input}. Use an absolute path of letters, digits and . _ / - only."
    done
}

# Check the values that reach the start wrapper, the unit or .node-meta, before anything
# touches the box; the prompts check what they read the same way. The Node Manager UI
# builds these flags from its TN_SETUP_* settings and checks them first; this holds a
# hand-run --json call to the same rules. An empty multiaddr or address is left to the
# step that needs it.
init_node_inputs() {
    local pair flag var val
    if ! validate_setup_path "$DATA_DIR"; then
        setup_fail "invalid --data-dir ${DATA_DIR} -- give an absolute path of letters, digits and . _ / - only."
    fi
    for pair in --external-primary:PRIMARY_MULTIADDR --external-worker:WORKER_MULTIADDR \
                --listener-primary:PRIMARY_LISTENER_MULTIADDR --listener-worker:WORKER_LISTENER_MULTIADDR; do
        flag="${pair%%:*}"
        var="${pair#*:}"
        val="${!var}"
        if [[ -n "$val" ]] && ! validate_multiaddr "$val"; then
            setup_fail "invalid ${flag} ${val} -- expected /ip4/<address>/udp/<port>/quic-v1 or /ip6/<address>/udp/<port>/quic-v1."
        fi
    done
    if [[ -n "$VALIDATOR_ADDRESS" ]] && ! validate_exec_address "$VALIDATOR_ADDRESS"; then
        setup_fail "invalid --address ${VALIDATOR_ADDRESS} -- expected 0x followed by 40 hex digits."
    fi
    case "$PASSPHRASE_METHOD" in
        ""|credential|stdin) ;;
        loadcredential) PASSPHRASE_METHOD=stdin ;;
        tpm) setup_fail "--passphrase-method tpm is no longer offered: the passphrase is kept as an encrypted systemd credential (credential) or, below systemd ${TN_CRED_MIN_SYSTEMD} on testnet and devnet, in a root-only file (stdin)." ;;
        *) setup_fail "unknown --passphrase-method ${PASSPHRASE_METHOD} (expected credential or stdin)" ;;
    esac
    if [[ -n "$BIND_PCRS" ]] && ! tn_pcrs_ok "$BIND_PCRS"; then
        setup_fail "--bind-pcrs takes TPM PCR indexes 0-23 joined by + (for example 7 or 0+7), not ${BIND_PCRS}."
    fi
    if ! validate_service_name "$SERVICE_USER" "Service user" >/dev/null 2>&1; then
        setup_fail "invalid --service-user ${SERVICE_USER} -- a letter, then up to 31 letters, digits, _ or -."
    fi
    if ! validate_service_name "$SERVICE_GROUP" "Service group" >/dev/null 2>&1; then
        setup_fail "invalid --service-group ${SERVICE_GROUP} -- a letter, then up to 31 letters, digits, _ or -."
    fi
    return 0
}

# Write KEY=VALUE pairs to ${CONFIG_DIR}/.node-meta with one meta_set per key, so the
# keys other scripts keep there survive. NODE_TYPE, the role hint older releases wrote,
# is removed: the role is decided on-chain. Stops setup when a key cannot be written.
write_node_meta() {
    local meta="${CONFIG_DIR}/.node-meta" kv
    for kv in "$@"; do
        meta_set "${kv%%=*}" "${kv#*=}" "$meta" || setup_fail "Could not write ${kv%%=*} to ${meta}."
    done
    meta_unset NODE_TYPE "$meta" || setup_fail "Could not remove NODE_TYPE from ${meta}."
    return 0
}

# Record what runs the node: DOCKER_IMAGE for a docker install, removing any BINARY_PATH
# an earlier install left; otherwise BINARY_PATH, with DOCKER_IMAGE written empty as before.
write_node_meta_runner() {
    if [[ "${INSTALL_METHOD:-}" == "docker" ]]; then
        write_node_meta "DOCKER_IMAGE=${DOCKER_IMAGE:-}"
        meta_unset BINARY_PATH "${CONFIG_DIR}/.node-meta" || setup_fail "Could not remove BINARY_PATH from ${CONFIG_DIR}/.node-meta."
    else
        write_node_meta "DOCKER_IMAGE=" "BINARY_PATH=${BINARY_PATH:-}"
    fi
    return 0
}

step_create_infrastructure() {
    print_header "Step 4 of 8: Creating System Infrastructure"

    echo "  The node runs as a dedicated system user for security."
    echo "  Press Enter to accept defaults."
    echo ""
    local input
    # JSON mode keeps the default SERVICE_USER/SERVICE_GROUP (telcoin) -- no prompts.
    while ! json_mode; do
        read -r -p "  Service user name  [${SERVICE_USER}]: " input
        local proposed_user="${input:-$SERVICE_USER}"
        if validate_service_name "$proposed_user" "Service user"; then
            # tn_service_user_ok says why on stderr: root, telcoin-ui, a regular
            # account (UID 1000 or above) or a member of sudo, adm, docker or wheel.
            if tn_service_user_ok "$proposed_user"; then
                SERVICE_USER="$proposed_user"
                break
            fi
            print_info "Please choose a different name or press Enter to use the default."
        fi
    done

    while ! json_mode; do
        read -r -p "  Service group name [${SERVICE_GROUP}]: " input
        local proposed_group="${input:-$SERVICE_GROUP}"
        if validate_service_name "$proposed_group" "Service group" \
            && tn_service_user_ok "$SERVICE_USER" "$proposed_group"; then
            SERVICE_GROUP="$proposed_group"
            break
        fi
    done
    echo ""
    # The same rule for --json and for the values the prompts accepted.
    if ! tn_service_user_ok "$SERVICE_USER" "$SERVICE_GROUP"; then
        setup_fail "The node cannot run as ${SERVICE_USER}:${SERVICE_GROUP} (see the message above)."
    fi
    # A mainnet node is installed without the testnet add-ons (VPN, observability,
    # Caddy): the operator removes them first.
    if [[ "$NETWORK" == "mainnet" ]]; then
        local addons=""
        if addons="$(tn_testnet_addons_present 2>/dev/null)"; then
            setup_fail "Testnet add-ons are present on this host (${addons:-unknown}); a mainnet node is not installed beside them. Remove them first (remove-node.sh)."
        fi
    fi

    # Remove stale groupadd/useradd lock files if present. A crashed process can
    # leave these behind (notably /etc/.pwd.lock, the lckpwdf() lock), making
    # groupadd fail with "cannot lock /etc/group; try again later". This runs
    # unconditionally before any user/group creation -- safe because setup runs
    # as root in a controlled context and no legitimate concurrent process holds
    # these locks during a node install.
    rm -f /etc/.pwd.lock /etc/group.lock /etc/gshadow.lock /etc/passwd.lock /etc/shadow.lock
    print_info "Cleared any stale user/group lock files"

    create_service_user

    # The layout: install and config directories root-owned, the log directory
    # root:telcoin-log with its two files pre-created, and only the data directory the
    # service user's (create_directories). Nothing that exists is re-owned recursively.
    local rc=0
    create_directories "$INSTALL_DIR" "$DATA_DIR" "$LOG_DIR" "$CONFIG_DIR" || rc=$?
    if [[ $rc -ne 0 ]]; then
        setup_fail "Could not lay out the node directories (see the message above)."
    fi
    # Node log rotation (an existing config, such as a size set in the UI, is kept).
    rc=0
    tn_install_logrotate || rc=$?
    if [[ $rc -ne 0 ]]; then
        setup_warn "Could not write the node log rotation config (/etc/logrotate.d/telcoin); the node logs will grow until it is in place."
    fi

    # Record the service account in .node-meta NOW (not just at the end), so an
    # install interrupted after this point still leaves remove-node.sh enough to
    # clean up the user/group. The install method, the data dir and the image or binary
    # go in too: a --json finalize is a new process and reads them back from here when
    # its flags leave them out (and stops when a flag differs). step_create_service
    # later adds the full metadata.
    # OWNERSHIP_LAYOUT=2: this layout is the root-owned one, so nothing is migrated.
    # NETWORK goes in before any key exists: it is the network the keys are for, and
    # a later run for another network is refused over mainnet keys
    # (setup_keys_network_check).
    write_node_meta \
        "HOST_SERVICE_USER=${SERVICE_USER}" \
        "HOST_SERVICE_GROUP=${SERVICE_GROUP}" \
        "INSTALL_METHOD=${INSTALL_METHOD:-binary}" \
        "NETWORK=${NETWORK}" \
        "DATA_DIR=${DATA_DIR}" \
        "OWNERSHIP_LAYOUT=2"
    write_node_meta_runner
    print_ok "Recorded service account in ${CONFIG_DIR}/.node-meta (${SERVICE_USER}:${SERVICE_GROUP})"

    # No home directory for the service account: the unit hides /home and sets HOME to
    # the data dir, where the node's own cache and log files go.

    verify_binary "$BINARY_PATH"
    # Node flags: asked of the release now, before any key exists, and recorded for a
    # --json finalize.
    prepare_node_extra_flags
    # A network with a pinned chain-config tag gets the three files at that tag in
    # tn_chain_configs_dir, read without moving any checkout; step_write_config copies
    # them from there. rc 1: refused (not the pinned files, no pins, or a checkout that
    # cannot be used); rc 2: the clone, the fetch or the install failed. The helper's
    # warning names the cause (a --json log event before this error), so the rc-1 line
    # stays true for every refusal.
    # Mainnet keys ahead of genesis (setup_mainnet_keygen_only): there are no mainnet
    # chain configs to get, and keygen does not read them.
    local cc_rc=0
    if setup_mainnet_keygen_only; then
        setup_progress info "Mainnet chain configs are not published before genesis: keygen goes on without them. Finalize needs them, and runs only from the script release that pins them."
    else
        ensure_chain_configs_available "$NETWORK" setup_progress || cc_rc=$?
    fi
    case "$cc_rc" in
        0) ;;
        1) setup_fail "The ${NETWORK} chain configs were refused (see above); nothing was copied." ;;
        *) setup_fail "Could not get the ${NETWORK} chain configs (see above)." ;;
    esac
    print_ok "Infrastructure ready"
}

# 0 when this release's `keytool generate validator` takes --rpc-http (older releases do
# not, and clap would reject the whole keygen over it). Asks the keytool keygen is about
# to run, the docker image or the installed binary, through tn_keytool_has, which reads
# only the option lines of the help. A probe that cannot run (rc 4) reads as "no", like
# a release without the flag: keygen then goes ahead without the advertisement instead
# of failing.
keytool_supports_rpc_args() {
    tn_keytool_has "$(node_runner_spec)" --rpc-http generate validator
}

# The install-caddy.sh command that advertises NAME for the worker gateway.
setup_rpc_advertise_cmd() {
    printf 'sudo bash %s/install-caddy.sh --phase=rpc-advertise --rpc-domain %s' "$SCRIPT_DIR" "$1"
}

# setup_rpc_url_host URL -- print the host of URL when URL is exactly https://<host>/ and
# <host> a DNS name (validate_rpc_domain: no port, not an IP address).
setup_rpc_url_host() {
    local h=""
    case "${1:-}" in
        https://*/)
            h="${1#https://}"
            h="${h%/}"
            ;;
    esac
    validate_rpc_domain "$h" || return 1
    printf '%s\n' "$h"
}

# setup_rpc_url_normal URL -- URL as the keytool stores it (url::Url): the scheme and
# the host in lower case, no default port (443 for https and wss, 80 for http and ws),
# and / for an empty path. node-info.yaml is read back in that form.
setup_rpc_url_normal() {
    local re='^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)(.*)$' scheme auth rest
    if [[ ! "$1" =~ $re ]]; then
        printf '%s\n' "$1"
        return 0
    fi
    scheme="${BASH_REMATCH[1]}"
    auth="${BASH_REMATCH[2]}"
    rest="${BASH_REMATCH[3]}"
    scheme="$(printf '%s' "$scheme" | tr '[:upper:]' '[:lower:]')"
    auth="$(printf '%s' "$auth" | tr '[:upper:]' '[:lower:]')"
    case "${scheme}:${auth}" in
        https:*:443|wss:*:443) auth="${auth%:443}" ;;
        http:*:80|ws:*:80)     auth="${auth%:80}" ;;
    esac
    [[ "$rest" == /* ]] || rest="/${rest}"
    printf '%s\n' "${scheme}://${auth}${rest}"
}

# A mainnet keygen that records no worker gateway owner leaves none behind: write_node_meta
# keeps the keys it does not write, so an RPC_ADVERTISED_VIA of earlier keys would stay.
# The keys exist by then, so a failure is a warning (rc 1), never the end of keygen.
setup_rpc_owner_clear() {
    local meta="${CONFIG_DIR}/.node-meta"
    meta_unset RPC_ADVERTISED_VIA "$meta" && return 0
    setup_warn "Could not remove RPC_ADVERTISED_VIA, which earlier keys recorded, from ${meta}. The keys are fine; remove that line once the file can be written."
    return 1
}

# setup_rpc_gateway_write URL -- worker 0 of node-info.yaml advertises URL and no
# WebSocket URL, recorded in .node-meta as the worker gateway's: PUBLIC_RPC_DOMAIN (the
# host, when URL is https://<host>/ with a DNS name, setup_rpc_url_host), PUBLIC_RPC_URL
# (no trailing slash, as rpc-advertise writes it), RPC_ADVERTISED_VIA=gateway, and no
# PUBLIC_WS_URL. Once the keys exist nothing here stops setup. URL is taken in the form
# the keytool stores (setup_rpc_url_normal). keytool set-rpc of the release that made the
# keys writes it unless worker 0 already reads so; it reads no passphrase, and its output
# is captured, so its OK line stays off the --json stream. Worker 0 is read back either
# way. The keytool's URL parser rewrites more than setup_rpc_url_normal does (a port with
# leading zeros, an IPv6 address, dot segments): once set-rpc succeeded, an https URL
# with no WebSocket URL read back is the one it stored, and is recorded, with a note.
# rc 0 recorded (RPC_GATEWAY_URL); 1 not: a warning said why, no owner is recorded, and
# the keys are fine.
setup_rpc_gateway_write() {
    local url="" ni="${DATA_DIR}/node-info.yaml" meta="${CONFIG_DIR}/.node-meta"
    local cur="" out="" rc=0 first="" host="" name="<name>" key="" stored="" line
    url="$(setup_rpc_url_normal "$1")"
    host="$(setup_rpc_url_host "$url")" || host=""
    [[ -z "$host" ]] || name="$host"
    cur="$(tn_node_info_rpc "$ni" 2>/dev/null)" || cur=""
    if [[ "$cur" != "${url} none" ]]; then
        out="$(tn_keytool "$(node_runner_spec)" "$DATA_DIR" set-rpc --http "$url" 2>&1)" || rc=$?
        if [[ "$rc" -ne 0 ]]; then
            first="$(printf '%s\n' "$out" | awk 'NF { print; exit }')" || first=""
            setup_warn "keytool set-rpc failed (rc ${rc}${first:+: ${first}}), so node-info.yaml advertises no RPC URL. The keys are fine. Set one with: $(setup_rpc_advertise_cmd "$name")"
            setup_rpc_owner_clear || true
            return 1
        fi
        cur="$(tn_node_info_rpc "$ni" 2>/dev/null)" || cur="unreadable"
        stored="${cur% none}"
        if [[ "$cur" != "${url} none" && "$cur" == "${stored} none" && "$stored" == https://* ]]; then
            url="$stored"
            host="$(setup_rpc_url_host "$url")" || host=""
            name="${host:-<name>}"
            line="The keytool stored ${1} as ${url}, so that is the URL recorded for your worker gateway."
            print_info "$line"
            if json_mode; then
                json_event log "$line"
            fi
        fi
        if [[ "$cur" != "${url} none" ]]; then
            setup_warn "After keytool set-rpc, worker 0 of ${ni} reads '${cur}' instead of '${url} none', so no RPC URL is recorded for your worker gateway. The keys are fine. Set one with: $(setup_rpc_advertise_cmd "$name")"
            setup_rpc_owner_clear || true
            return 1
        fi
    fi
    # Key by key, the owner last: a key that cannot be written records no owner.
    if [[ -n "$host" ]]; then
        meta_set PUBLIC_RPC_DOMAIN "$host" "$meta" || key=PUBLIC_RPC_DOMAIN
    else
        meta_unset PUBLIC_RPC_DOMAIN "$meta" || key=PUBLIC_RPC_DOMAIN
    fi
    [[ -n "$key" ]] || meta_unset PUBLIC_WS_URL "$meta" || key=PUBLIC_WS_URL
    [[ -n "$key" ]] || meta_set PUBLIC_RPC_URL "${url%/}" "$meta" || key=PUBLIC_RPC_URL
    [[ -n "$key" ]] || meta_set RPC_ADVERTISED_VIA gateway "$meta" || key=RPC_ADVERTISED_VIA
    if [[ -n "$key" ]]; then
        setup_warn "Could not record ${url} for your worker gateway: ${key} in ${meta} could not be updated, so no owner is recorded. node-info.yaml advertises it and the keys are fine. Record it with: $(setup_rpc_advertise_cmd "$name")"
        setup_rpc_owner_clear || true
        return 1
    fi
    RPC_GATEWAY_URL="$url"
    return 0
}

# setup_rpc_site_note URL -- a mainnet keygen outside the validator posture advertised URL
# for a public RPC site on this host. A genesis validator that left out --admission closed
# would otherwise not learn that its gateway's name was taken as this host's: one note, on
# stderr and, in --json mode, as a log event.
setup_rpc_site_note() {
    local mode="admission ${ADMISSION_MODE}" ws="" line
    [[ -n "$ADMISSION_MODE" ]] || mode="no --admission"
    [[ -z "$PUBLIC_RPC_DOMAIN" && -z "$ADVERTISE_RPC_WS" ]] || ws=" with a WebSocket URL"
    line="This mainnet node is set up as a non-validator (${mode}): ${1} is advertised${ws} for a public RPC site on this host. A validator must pass --admission closed, so the name is recorded for its worker gateway."
    print_info "$line"
    if json_mode; then
        json_event log "$line"
    fi
    return 0
}

# setup_rpc_advertise_record GIVEN -- once a mainnet keygen made the keys, say who serves
# the URL worker 0 advertises: other nodes forward transactions to it, and on mainnet a
# node's public RPC is served by its worker gateway. A node whose operator gave no URL
# (GIVEN, the --rpc-http or --rpc-domain URL, is empty) advertises its default name,
# https://v<label>.telcoin.network/, <label> the first five characters of its BLS public
# key lowercased (tn_rpc_default_host), written and recorded by setup_rpc_gateway_write
# (RPC_DEFAULT_HOST). A validator's own URL (RPC_VIA_GATEWAY) is recorded the same way,
# and written by set-rpc when a keytool without --rpc-http left it out of the keygen;
# any other node's URL is served by this host's Caddy site, so no owner is recorded
# (setup_rpc_site_note says so).
# Every failure is a warning: the keys are fine, and a URL can be set later with
# install-caddy.sh --phase=rpc-advertise. A keygen that records no owner removes the one
# earlier keys left. Other networks: nothing.
setup_rpc_advertise_record() {
    local given="${1:-}" ni="${DATA_DIR}/node-info.yaml" key="" host="" why=""
    RPC_GATEWAY_URL=""
    RPC_DEFAULT_HOST=""
    [[ "$NETWORK" == "mainnet" ]] || return 0
    if [[ -n "$given" ]]; then
        if [[ "$RPC_VIA_GATEWAY" == "true" ]]; then
            setup_rpc_gateway_write "$given" || true
        else
            setup_rpc_site_note "$given"
            setup_rpc_owner_clear || true
        fi
        return 0
    fi
    key="$(tn_node_info_field "$ni" bls_public_key 2>/dev/null)" || key=""
    if [[ -z "$key" ]]; then
        why="no bls_public_key could be read from it"
    elif ! host="$(tn_rpc_default_host "$key")"; then
        why="it is not a base58 key of 131 or 132 characters"
    fi
    if [[ -n "$why" ]]; then
        setup_warn "Could not derive the default RPC name from bls_public_key in ${ni} (${why}), so node-info.yaml advertises no RPC URL. The keys are fine. Set one with: $(setup_rpc_advertise_cmd '<name>')"
        setup_rpc_owner_clear || true
        return 0
    fi
    if setup_rpc_gateway_write "https://${host}/"; then
        RPC_DEFAULT_HOST="$host"
    fi
    return 0
}

# setup_rpc_default_next -- after the keys are shown: the URL setup_rpc_advertise_record
# recorded for the worker gateway, and what makes it answer. On stderr and, in --json
# mode, as log events. Nothing when it recorded none.
setup_rpc_default_next() {
    local h="$RPC_DEFAULT_HOST" url="$RPC_GATEWAY_URL" line auth
    [[ -n "$url" ]] || return 0
    if [[ -z "$h" ]]; then
        # The operator's own name for the gateway, or its address: a URL whose host is an
        # IP address has no name to point anywhere.
        h="$(setup_rpc_url_host "$url")" || h=""
        auth="${url#*://}"
        auth="${auth%%[/?]*}"
        set -- "Advertised RPC URL: ${url} (worker 0 in node-info.yaml, no WebSocket URL). It belongs to your worker gateway (RPC_ADVERTISED_VIA=gateway in .node-meta), which serves it over HTTPS. No public RPC site runs on this host."
        if [[ -n "$h" ]]; then
            set -- "$@" "To make it answer, create the A record of ${h} for the static public IP of your worker gateway host, then run your gateway with --domain ${h} (OPERATOR.md 4.15)."
        elif [[ "$auth" == \[* || "${auth%:*}" =~ ^[0-9.]+$ ]]; then
            set -- "$@" "To make it answer, run your worker gateway on the host with that IP address (OPERATOR.md 4.15)."
        else
            set -- "$@" "To make it answer, point its name at the static public IP of your worker gateway host and run your gateway for it (OPERATOR.md 4.15)."
        fi
    else
        set -- \
            "Advertised RPC URL: https://${h}/ (worker 0 in node-info.yaml, no WebSocket URL). It is this node's default name: v and the first five characters of its BLS public key, lowercased. It belongs to your worker gateway (RPC_ADVERTISED_VIA=gateway in .node-meta), which serves it over HTTPS. No public RPC site runs on this host." \
            "To make it answer, send ${h} and the static public IP of your worker gateway host to the Telcoin Association (TAO), which creates the A record. Then run your gateway with --domain ${h} (OPERATOR.md 4.15)." \
            "You are encouraged to use a name of your own: create its A record for the gateway's static IP, then run: $(setup_rpc_advertise_cmd '<name>'). Before key generation, a validator passes --admission closed --rpc-domain <name>, and no default is set."
    fi
    for line in "$@"; do
        print_info "$line"
        if json_mode; then
            json_event log "$line"
        fi
    done
    return 0
}

step_generate_keys() {
    print_header "Step 5 of 8: Node Key Management"
    # The network and the admission mode are final here, kept keys or new.
    setup_rpc_gateway_posture

    print_info "Your node needs a BLS key for consensus signing."
    echo ""

    if [[ -d "${DATA_DIR}/node-keys" ]]; then
        if json_mode; then
            setup_keygen_keys_refuse
        fi
        print_warn "Key files already exist in ${DATA_DIR}/node-keys/"
        if ! confirm "Overwrite existing keys?"; then
            print_ok "Keeping existing keys"
            setup_keep_stored_passphrase
            return 0
        fi
    fi

    local input
    if json_mode; then
        # Address + multiaddrs come from flags (init_node_inputs checked their form); the
        # passphrase from --passphrase-stdin or TN_BLS_PASSPHRASE (setup_keygen_passphrase
        # below). json_check_keygen_inputs already refused a missing one before
        # check_root; these checks stay as a safety net.
        [[ -n "$VALIDATOR_ADDRESS" ]] || setup_fail "--address is missing: keygen needs the node's execution address (0x followed by 40 hex digits)."
        for v in PRIMARY_MULTIADDR WORKER_MULTIADDR PRIMARY_LISTENER_MULTIADDR WORKER_LISTENER_MULTIADDR; do
            [[ -n "${!v}" ]] || setup_fail "missing multiaddr: ${v}"
        done
    else
        # The keytool refuses anything else, and the address goes into .node-meta.
        while true; do
            read -r -p "  Node execution address (0x...): " VALIDATOR_ADDRESS
            validate_exec_address "$VALIDATOR_ADDRESS" && break
            print_warn "Not an execution address: ${VALIDATOR_ADDRESS}. Enter 0x followed by 40 hex digits."
        done

        local public_ip
        public_ip=$(curl -s --max-time 10 https://api.ipify.org 2>/dev/null || echo "")
        if [[ -n "$public_ip" ]] && ! validate_public_ip "$public_ip"; then
            print_warn "Auto-detected public IP looks invalid: ${public_ip} -- will prompt instead."
            public_ip=""
        fi
        if [[ -z "$public_ip" ]]; then
            print_warn "Could not auto-detect public IP."
            prompt_with_validation "Enter your public/external IP address" validate_public_ip public_ip || exit 1
        else
            print_info "Detected public IP: ${public_ip}"
        fi
        # Persist for the .node-meta record (read back by the Node Manager UI).
        PUBLIC_IP="$public_ip"

        echo ""
        echo "  External addresses (advertised to peers -- use your public/external IP):"
        local default_primary="/ip4/${public_ip}/udp/${P2P_PORT}/quic-v1"
        while true; do
            read -r -p "  External primary addr [${default_primary}]: " input
            PRIMARY_MULTIADDR="${input:-$default_primary}"
            validate_multiaddr "$PRIMARY_MULTIADDR" && break
            print_warn "Invalid multiaddr. Expected /ip4/<addr>/udp/<port>/quic-v1 or /ip6/..."
        done

        local default_worker="/ip4/${public_ip}/udp/${WORKER_PORT}/quic-v1"
        while true; do
            read -r -p "  External worker addr  [${default_worker}]: " input
            WORKER_MULTIADDR="${input:-$default_worker}"
            validate_multiaddr "$WORKER_MULTIADDR" && break
            print_warn "Invalid multiaddr. Expected /ip4/<addr>/udp/<port>/quic-v1 or /ip6/..."
        done

        local internal_ip
        internal_ip=$(detect_internal_ip)
        if [[ -n "$internal_ip" ]] && ! validate_ipv4 "$internal_ip" && ! validate_ipv6 "$internal_ip"; then
            print_warn "Auto-detected internal IP looks invalid: ${internal_ip} -- will prompt instead."
            internal_ip=""
        fi
        if [[ -z "$internal_ip" ]]; then
            print_warn "Could not auto-detect internal IP."
            read -r -p "  Enter your internal/NIC IP address [0.0.0.0]: " internal_ip
            internal_ip="${internal_ip:-0.0.0.0}"
            if ! validate_ipv4 "$internal_ip" && ! validate_ipv6 "$internal_ip"; then
                setup_fail "Invalid IP: ${internal_ip}"
            fi
        else
            print_info "Detected internal IP: ${internal_ip}"
        fi

        echo ""
        echo "  Listener addresses (what the node binds to -- use your internal/NIC IP):"
        local default_listener_primary="/ip4/${internal_ip}/udp/${P2P_PORT}/quic-v1"
        while true; do
            read -r -p "  Listener primary addr [${default_listener_primary}]: " input
            PRIMARY_LISTENER_MULTIADDR="${input:-$default_listener_primary}"
            validate_multiaddr "$PRIMARY_LISTENER_MULTIADDR" && break
            print_warn "Invalid multiaddr. Expected /ip4/<addr>/udp/<port>/quic-v1 or /ip6/..."
        done

        local default_listener_worker="/ip4/${internal_ip}/udp/${WORKER_PORT}/quic-v1"
        while true; do
            read -r -p "  Listener worker addr  [${default_listener_worker}]: " input
            WORKER_LISTENER_MULTIADDR="${input:-$default_listener_worker}"
            validate_multiaddr "$WORKER_LISTENER_MULTIADDR" && break
            print_warn "Invalid multiaddr. Expected /ip4/<addr>/udp/<port>/quic-v1 or /ip6/..."
        done
    fi

    # The passphrase (TN_SETUP_PASS): given, or asked for here. There is no key without
    # one: an empty passphrase would leave the BLS key in the clear (bls.key).
    setup_keygen_passphrase

    # Advertised-RPC args, built once for both keytool calls below and emitted ONLY when
    # set, so a caller that passes neither gets a byte-identical keytool command line to
    # before. --rpc-ws is gated behind --rpc-http because clap declares
    # `requires = "rpc_http"` and would reject --rpc-ws on its own. Explicit --rpc-http /
    # --rpc-ws pass through as given (the fleet path); URLs derived from --rpc-domain are
    # passed only when this release's keytool knows --rpc-http. Otherwise keygen goes
    # ahead without them and rpc-enable advertises them after the node starts.
    # rpc_given keeps the operator's URL from before that: a mainnet keygen gives worker
    # 0 its default name only when the operator gave none (setup_rpc_advertise_record).
    local probe_rc=0 probe_note rpc_given="$ADVERTISE_RPC_HTTP"
    if [[ "$RPC_ADVERTISE_DERIVED" == "true" && -n "$ADVERTISE_RPC_HTTP" ]]; then
        keytool_supports_rpc_args || probe_rc=$?
    fi
    if [[ "$probe_rc" -ne 0 ]]; then
        probe_note="This telcoin release's keytool cannot advertise RPC at keygen (it has no --rpc-http)"
        if [[ "$probe_rc" -eq 4 ]]; then
            probe_note="Could not ask the keytool whether it can advertise RPC at keygen (its --help did not run)"
        fi
        if [[ "$RPC_VIA_GATEWAY" == "true" ]]; then
            setup_warn "${probe_note}, so keytool set-rpc writes ${ADVERTISE_RPC_HTTP} to node-info.yaml once the keys exist."
        else
            setup_warn "${probe_note}, so ${ADVERTISE_RPC_HTTP} + ${ADVERTISE_RPC_WS} reach node-info.yaml when public RPC is enabled after the node starts (install-caddy.sh --phase=rpc-enable)."
        fi
        ADVERTISE_RPC_HTTP=""
        ADVERTISE_RPC_WS=""
        RPC_ADVERTISE_DERIVED=false
    fi
    local rpc_args=()
    if [[ -n "$ADVERTISE_RPC_HTTP" ]]; then
        rpc_args+=(--rpc-http "$ADVERTISE_RPC_HTTP")
        if [[ -n "$ADVERTISE_RPC_WS" ]]; then
            rpc_args+=(--rpc-ws "$ADVERTISE_RPC_WS")
        fi
    fi

    print_step "Generating validator keys..."
    # tn_keytool runs keytool as the service user (the data dir is that user's) and
    # writes the passphrase to keytool's standard input (--bls-passphrase-source stdin;
    # docker run -i for an image), so it is in no command line and no environment.
    # TN_KEYTOOL_PASS is a plain shell variable for this one call, never exported.
    # New keys get their stored passphrase first (the encrypted credential, or the root
    # 0600 file on testnet and devnet: setup_store_passphrase), so keys never exist
    # without it, and HUP, INT and TERM are held from there until the keys are checked:
    # a keygen that fails, or whose keytool a signal stopped, takes back what the keytool
    # wrote and the stored passphrase (setup_keygen_undo) before setup stops. Over keys
    # that already exist (an interactive overwrite, which the keytool refuses) the
    # passphrase is stored after the keytool, as before, so the one of the kept keys stays.
    local keytool_rc=0 fresh=true
    if [[ -e "${DATA_DIR}/node-keys" || -L "${DATA_DIR}/node-keys" ]]; then
        fresh=false
    fi
    setup_hold_signals
    if [[ "$fresh" == "true" ]]; then
        setup_store_passphrase
    fi
    TN_KEYTOOL_PASS="$TN_SETUP_PASS"
    tn_keytool "$(node_runner_spec)" "$DATA_DIR" generate validator \
        --address "$VALIDATOR_ADDRESS" \
        --external-primary-addr "$PRIMARY_MULTIADDR" \
        --external-worker-addrs "$WORKER_MULTIADDR" \
        ${rpc_args[@]+"${rpc_args[@]}"} || keytool_rc=$?
    unset TN_KEYTOOL_PASS
    if [[ "$keytool_rc" -ne 0 ]]; then
        if [[ "$fresh" == "true" ]]; then
            setup_keygen_undo
            setup_fail "Key generation failed (keytool rc ${keytool_rc}); what it wrote and the stored passphrase were removed, so keygen can run again."
        fi
        setup_fail "Key generation failed (keytool rc ${keytool_rc})."
    fi
    # The key must be the wrapped one: bls.kw present, no cleartext bls.key. Otherwise
    # the new keys directory goes (removed by the service user, whose directory it is).
    if [[ ! -f "${DATA_DIR}/node-keys/bls.kw" || -e "${DATA_DIR}/node-keys/bls.key" || -L "${DATA_DIR}/node-keys/bls.key" ]]; then
        tn_as_service_user rm -rf -- "${DATA_DIR}/node-keys" || true
        [[ "$fresh" != "true" ]] || setup_keygen_undo
        setup_fail "Key generation did not leave an encrypted BLS key (node-keys/bls.kw without node-keys/bls.key); the new keys directory was removed."
    fi
    if [[ "$fresh" == "true" && ! -f "${DATA_DIR}/node-info.yaml" ]]; then
        setup_keygen_undo
        setup_fail "Key generation left no ${DATA_DIR}/node-info.yaml; the new keys and the stored passphrase were removed, so keygen can run again."
    fi
    print_ok "Node keys generated in: ${DATA_DIR}/node-keys/"

    # The passphrase the unit loads: the encrypted credential (encrypted from a pipe, no
    # plaintext file) or the root 0600 file (setup_store_passphrase).
    if [[ "$fresh" != "true" ]]; then
        setup_store_passphrase
    fi
    # Still under the held signals, so a signal cannot stop keytool set-rpc halfway
    # through node-info.yaml. A signal already held stops setup now instead.
    if [[ -z "$SETUP_HELD_SIGNAL" ]]; then
        setup_rpc_advertise_record "$rpc_given"
    fi
    setup_release_signals

    TN_SETUP_PASS=""

    # A genesis validator (setup_mainnet_keygen_only) is registered by the genesis, not
    # by staking: it is shown its node-info.yaml, and json_phase_keygen says what it does
    # next (setup_mainnet_keygen_next), never display_node_info's onboarding and staking
    # steps or its stake read from the network RPC.
    if setup_mainnet_keygen_only; then
        print_step "Node Identity Information"
        echo "  Your node-info.yaml has been generated at:"
        echo "    ${DATA_DIR}/node-info.yaml"
        print_sep
        cat "${DATA_DIR}/node-info.yaml"
        print_sep
    else
        display_node_info "$DATA_DIR" "$VALIDATOR_ADDRESS"
    fi
    setup_rpc_default_next

    echo ""
    print_warn "BACK UP YOUR KEYS NOW."
    if ! setup_mainnet_keygen_only; then
        print_info "If ${DATA_DIR}/node-keys/ is lost, you must re-register with the Association."
    fi
    echo ""
    # JSON mode: the UI enforces the "BACKED UP" gate between keygen and finalize,
    # so no blocking prompt here.
    json_mode || read -r -p "  Press Enter to confirm you have backed up your keys: "
}

step_write_config() {
    print_header "Step 6 of 8: Writing Configuration"

    # Everything below lands in the data dir, so the service user writes it
    # (tn_as_service_user): root never creates, copies or re-owns files there.
    local genesis_dir="${DATA_DIR}/genesis"
    tn_as_service_user mkdir -p -- "$genesis_dir" \
        || setup_fail "Could not create ${genesis_dir} as ${SERVICE_USER}."

    local chain_subdir
    case "$NETWORK" in
        testnet|mainnet|devnet) chain_subdir="$NETWORK" ;;
        *) setup_fail "no chain-configs for network ${NETWORK}" ;;
    esac

    # Only these absolute places, first match wins, never the working directory:
    # TN_GENESIS_DIR (--genesis-dir: the dir holding genesis.yaml, committee.yaml and
    # parameters.yaml); then, on a network with a pinned chain-config tag,
    # tn_chain_configs_dir, where ensure_chain_configs_available put the files at that
    # tag, ahead of any checkout (whose default branch can carry files that no longer
    # match the pins); then the telcoin-network checkout and CONFIG_DIR/chain-configs.
    local tag pinned_dir=""
    tag="$(tn_chain_configs_tag "$NETWORK")"
    [[ -z "$tag" ]] || pinned_dir="$(tn_chain_configs_dir "$NETWORK")"
    local candidates=(
        ${TN_GENESIS_DIR:+"$TN_GENESIS_DIR"}
        ${pinned_dir:+"$pinned_dir"}
        "${TN_SOURCE_DIR}/chain-configs/${chain_subdir}"
        "/opt/telcoin-source/chain-configs/${chain_subdir}"
        "${CONFIG_DIR}/chain-configs/${chain_subdir}"
    )
    # Each directory once, in that order: on a host the pinned directory is
    # CONFIG_DIR/chain-configs/<net> and TN_SOURCE_DIR is /opt/telcoin-source. A later
    # copy of a directory can never be the first match, so dropping it changes nothing.
    local search_paths=() search_path seen found="" try extras f n why
    for search_path in "${candidates[@]}"; do
        for seen in ${search_paths[@]+"${search_paths[@]}"}; do
            [[ "$seen" != "$search_path" ]] || continue 2
        done
        search_paths+=("$search_path")
    done
    for try in 1 2; do
        for search_path in "${search_paths[@]}"; do
            if [[ -f "${search_path}/genesis.yaml" ]] && \
               [[ -f "${search_path}/committee.yaml" ]] && \
               [[ -f "${search_path}/parameters.yaml" ]]; then
                found="$search_path"
                break 2
            fi
        done
        [[ "$try" == 1 ]] || break
        print_warn "Chain config files not found automatically."
        print_info "genesis.yaml, committee.yaml and parameters.yaml are in chain-configs/${chain_subdir}/ at ${tag:-main}:"
        print_info "  https://github.com/Telcoin-Association/telcoin-network/tree/${tag:-main}/chain-configs/${chain_subdir}/"
        print_info "Copy the three raw files, readable by ${SERVICE_USER}, into ${CONFIG_DIR}/chain-configs/${chain_subdir}/,"
        print_info "or run setup again with --genesis-dir <dir>, any directory that holds them."
        if [[ -z "$BOOTSTRAP_PEERS_SRC" && -n "$(tn_bootstrap_servers_pin "$NETWORK" 2>/dev/null)" ]]; then
            print_info "Without --bootstrap-peers, copy bootstrap_servers.yaml from there too: it holds the node's bootstrap servers."
        fi
        # A closed install reads the pinned trusted_nodes.yaml and bootstrap_servers.yaml
        # for its trusted nodes (setup_trusted_nodes_merge), and a genesis validator with
        # no --bootstrap-peers committee_peers.yaml (setup_default_bootstrap_peers).
        if [[ "$ADMISSION_MODE" == "closed" ]]; then
            # At most two: bootstrap_servers.yaml is named above when there is no
            # --bootstrap-peers, and committee_peers.yaml only when there is none. The
            # reason names what the files listed give: the trusted nodes
            # (trusted_nodes.yaml, bootstrap_servers.yaml), a genesis validator's
            # bootstrap peers (committee_peers.yaml).
            extras=""
            n=0
            why=""
            for f in bootstrap_servers.yaml trusted_nodes.yaml committee_peers.yaml; do
                [[ -n "$(tn_chain_config_extra_pin "$NETWORK" "$f" 2>/dev/null)" ]] || continue
                case "$f" in
                    bootstrap_servers.yaml) [[ -n "$BOOTSTRAP_PEERS_SRC" ]] || continue ;;
                    committee_peers.yaml) [[ -z "$BOOTSTRAP_PEERS_SRC" ]] || continue ;;
                esac
                extras="${extras:+${extras} and }${f}"
                n=$((n + 1))
                if [[ "$f" == committee_peers.yaml ]]; then
                    why="${why:+${why}, and }a genesis validator's bootstrap peers"
                else
                    why="the node's trusted nodes"
                fi
            done
            if [[ "$why" == *", and "* ]]; then
                why="${why}, come from them"
            elif [[ $n -eq 2 ]]; then
                why="${why} come from them"
            else
                why="${why} come from it"
            fi
            if [[ -n "$extras" ]]; then
                print_info "With --admission closed, copy ${extras} from there too: ${why}."
            fi
        fi
        echo ""
        if json_mode; then
            setup_fail "Chain config files missing and cannot prompt in non-interactive mode. Copy genesis.yaml, committee.yaml and parameters.yaml into ${CONFIG_DIR}/chain-configs/${chain_subdir}/, or run again with --genesis-dir <dir>."
        fi
        read -r -p "  Press Enter once you have copied the chain config files: " || true
    done
    [[ -n "$found" ]] || setup_fail "Chain config files not found in ${search_paths[*]}."
    print_ok "Found chain-configs at: ${found}"
    # The pinned extra files of a closed install are read from here too, by
    # setup_default_bootstrap_peers below and setup_trusted_nodes_merge in
    # step_create_service.
    SETUP_CHAIN_CONFIGS_DIR="$found"
    # The pinned hashes, before anything is copied.
    tn_chain_configs_check "$found" "$NETWORK" setup_progress \
        || setup_fail "The chain configs in ${found} do not match the ${NETWORK} pins (see above); nothing was copied."
    setup_default_bootstrap_peers "$found"
    # And the published files the merge of a closed install reads (the condition is
    # setup_trusted_nodes_merge's): a missing or changed one would stop setup there,
    # after the chain configs, the bootstrap peers map and .node-meta were written, so
    # it stops setup here. The merge checks its own copies again.
    if [[ "$ADMISSION_MODE" == "closed" && "$TRUSTED_NODES_SRC" != none ]]; then
        for f in trusted_nodes.yaml bootstrap_servers.yaml; do
            tn_chain_config_extra_check "$found" "$NETWORK" "$f" setup_progress \
                || setup_fail "The ${NETWORK} chain configs at ${tag} publish ${f}, whose nodes a closed install trusts, and ${found} has no pinned copy of it (see above). Put chain-configs/${NETWORK}/${f} of ${tag} there and run setup again; nothing was copied."
        done
    fi
    # The service user copies them, so it reads only what it may read: a
    # chain-config directory it cannot read stops setup here.
    if ! tn_as_service_user cp -- "${found}/genesis.yaml" "${genesis_dir}/genesis.yaml" \
        || ! tn_as_service_user cp -- "${found}/committee.yaml" "${genesis_dir}/committee.yaml" \
        || ! tn_as_service_user cp -- "${found}/parameters.yaml" "${DATA_DIR}/parameters.yaml"; then
        setup_fail "Could not copy the chain config files from ${found} as ${SERVICE_USER}: they must be readable by that user."
    fi
    # And the copies, so a file swapped between the check and the copy is caught.
    if [[ "$NETWORK" != "devnet" ]] && ! _setup_copied_configs_ok "$genesis_dir"; then
        tn_as_service_user rm -f -- "${genesis_dir}/genesis.yaml" "${genesis_dir}/committee.yaml" "${DATA_DIR}/parameters.yaml" || true
        setup_fail "The copied chain configs in ${DATA_DIR} do not match the ${NETWORK} pins; they were removed."
    fi
    print_ok "Chain config files copied (sha256 checked)"

    # Optional advertised node name -> data dir's network-config (no-op if blank).
    write_advertised_name "$DATA_DIR" "$ADVERTISED_NAME" || true

    print_ok "Configuration ready under: ${DATA_DIR}"
}

# _setup_copied_configs_ok GENESIS_DIR -- rc 0 when the three copied chain configs
# (GENESIS_DIR/genesis.yaml, GENESIS_DIR/committee.yaml, DATA_DIR/parameters.yaml)
# still carry the NETWORK pins.
_setup_copied_configs_ok() {
    local f got
    for f in "${1}/genesis.yaml" "${1}/committee.yaml" "${DATA_DIR}/parameters.yaml"; do
        got="$(sha256sum < "$f" 2>/dev/null)" || return 1
        tn_chain_config_pin_ok "$NETWORK" "${f##*/}" "${got%% *}" || return 1
    done
    return 0
}

# setup_default_bootstrap_peers DIR -- the bootstrap peers of a node given no map of its
# own. From telcoin-network #1848 on, a tag keeps the bootstrap servers in
# chain-configs/<network>/bootstrap_servers.yaml and its committee.yaml names none, so a
# node these scripts start (without --chain) from that committee.yaml would dial no one.
# When the network pins that file (tn_bootstrap_servers_pin) and the run has no map (no
# --bootstrap-peers; prepare_node_extra_flags has read a recorded one back),
# DIR/bootstrap_servers.yaml, beside the chain configs this run copies, must carry the pin
# and pass peers_file_ok, and becomes the run's map: NODE_EXTRA_FLAGS_SPEC is cleared, so
# prepare_node_extra_flags in step_create_service asks the release for the flag, checks
# the map with its parser, installs it as CONFIG_DIR/bootstrap-peers.yaml and records it,
# as it does an operator's map, and the start wrapper passes it. DIR may be one other
# accounts can write (--genesis-dir), so the copy install_bootstrap_peers makes must
# carry the pin too (SETUP_DEFAULT_PEERS names the file taken). A file that is missing,
# changed or refused stops setup before anything is copied. No pin (devnet; testnet and
# mainnet while their tag keeps the servers in committee.yaml, and mainnet until the
# ceremony sets it): nothing happens. A genesis validator of a closed install
# (setup_genesis_peers_applies) takes DIR/committee_peers.yaml instead, the same way:
# the genesis validators' peer map, which lets it dial the other validators at start
# and which setup_admission_config writes as committee_peers.
setup_default_bootstrap_peers() {
    local dir="$1" pin tag msg=""
    [[ -z "$BOOTSTRAP_PEERS_SRC" ]] || return 0
    if setup_genesis_peers_applies "$dir"; then
        tag="$(tn_chain_configs_tag "$NETWORK")"
        if ! tn_chain_config_extra_check "$dir" "$NETWORK" committee_peers.yaml setup_progress; then
            setup_fail "The ${NETWORK} chain configs at ${tag} publish the genesis validators' peer map in committee_peers.yaml, and ${dir} has no pinned copy of it (see above). Put chain-configs/${NETWORK}/committee_peers.yaml of ${tag} there, or pass --bootstrap-peers FILE; nothing was copied."
        fi
        msg="$(peers_file_ok "${dir}/committee_peers.yaml")" \
            || setup_fail "The ${NETWORK} genesis validators' peer map: ${msg}; nothing was copied."
        BOOTSTRAP_PEERS_SRC="${dir}/committee_peers.yaml"
        SETUP_DEFAULT_PEERS="$BOOTSTRAP_PEERS_SRC"
        NODE_EXTRA_FLAGS_SPEC=""
        print_ok "Bootstrap peers: the ${NETWORK} genesis validators at ${tag} (committee_peers.yaml): this node is one of them and no --bootstrap-peers was given"
        return 0
    fi
    pin="$(tn_bootstrap_servers_pin "$NETWORK" 2>/dev/null)" || return 0
    [[ -n "$pin" ]] || return 0
    tag="$(tn_chain_configs_tag "$NETWORK")"
    if ! tn_bootstrap_servers_check "$dir" "$NETWORK" setup_progress; then
        setup_fail "The ${NETWORK} chain configs at ${tag} keep the bootstrap servers in bootstrap_servers.yaml, not in committee.yaml, and ${dir} has no pinned copy of it (see above). Put chain-configs/${NETWORK}/bootstrap_servers.yaml of ${tag} there, or pass --bootstrap-peers FILE; nothing was copied."
    fi
    msg="$(peers_file_ok "${dir}/bootstrap_servers.yaml")" \
        || setup_fail "The ${NETWORK} bootstrap servers: ${msg}; nothing was copied."
    BOOTSTRAP_PEERS_SRC="${dir}/bootstrap_servers.yaml"
    SETUP_DEFAULT_PEERS="$BOOTSTRAP_PEERS_SRC"
    NODE_EXTRA_FLAGS_SPEC=""
    print_ok "Bootstrap peers: the ${NETWORK} bootstrap servers at ${tag} (no --bootstrap-peers given)"
    return 0
}

# setup_genesis_peers_applies DIR -- 0 when this node is a genesis validator of a closed
# install whose network publishes the genesis validators' peer map: the admission mode
# is closed, the network pins a committee_peers.yaml (tn_committee_peers_pin), and the
# bls_public_key of DATA_DIR/node-info.yaml (step_generate_keys wrote it) is a key under
# authorities of DIR/committee.yaml, the genesis committee this run copies
# (tn_genesis_authority). 1 otherwise, a node-info.yaml or committee.yaml that cannot be
# read included: such a node keeps the default of every other node.
setup_genesis_peers_applies() {
    local own
    [[ "$ADMISSION_MODE" == "closed" ]] || return 1
    [[ -n "$(tn_committee_peers_pin "$NETWORK" 2>/dev/null)" ]] || return 1
    own="$(tn_node_info_field "${DATA_DIR}/node-info.yaml" bls_public_key 2>/dev/null)" || return 1
    tn_genesis_authority "${1}/committee.yaml" "$own" || return 1
    return 0
}

# setup_carries_pin FILE NAME -- 0 when NETWORK pins NAME, one of the published
# chain-config files (tn_chain_config_extra_pin), and FILE is a readable regular file
# with that sha256; 1 otherwise.
setup_carries_pin() {
    local want got
    want="$(tn_chain_config_extra_pin "$NETWORK" "$2" 2>/dev/null)" || return 1
    [[ -n "$want" && -f "$1" && -r "$1" ]] || return 1
    got="$(sha256sum < "$1" 2>/dev/null)" || return 1
    [[ "${got%% *}" == "$want" ]]
}

# Build NODE_EXTRA_FLAGS, the node flags for the launch line, and record the choices in

# .node-meta (BOOTSTRAP_PEERS_FILE, STATE_EXPORT). Each flag in use must be listed by the
# `node --help` of the release this run installs: the flags are opt-in, and a node given
# a flag its release does not know refuses to start, so a missing one stops setup. The
# peers map is checked by the release's own parser and installed root-owned 0644 as
# CONFIG_DIR/bootstrap-peers.yaml. The launch line gets --bootstrap-peers "$(cat <file>)"
# as text: the host reads the file at each start, never during setup. Runs from
# step_create_infrastructure, so keygen stops before it makes keys, and again before the
# start wrapper is written (a --json finalize is a new process); a second run in one
# process, for the same release, does nothing. The admission settings go the same way:
# an interactive run first reads back the ones it was not given (admission_read_back),
# the release must read them (require_admission_release), the operator's trusted nodes
# map is kept root-owned 0644 as CONFIG_DIR/trusted-nodes.local.yaml (none and default
# remove it), and .node-meta records ADMISSION_MODE and TRUSTED_NODES_LOCAL_FILE (the
# copy, none, or empty). The map the node runs with is merged from that copy by
# setup_trusted_nodes_merge, which setup_admission_config runs before it writes
# network-config: here there is no node-info.yaml yet on a first run, so nothing is
# merged and TRUSTED_NODES_FILE is left to the merge.
prepare_node_extra_flags() {
    local spec flags="" peers="${CONFIG_DIR}/bootstrap-peers.yaml" path_re='^/[A-Za-z0-9._/+-]+$' w
    local trusted="${CONFIG_DIR}/trusted-nodes.local.yaml" rec="" pinned=""
    spec="$(node_runner_spec)"
    if [[ "$NODE_EXTRA_FLAGS_SPEC" == "$spec" ]]; then
        return 0
    fi
    node_flag_warnings
    json_mode || admission_read_back
    # Where setup_default_bootstrap_peers has a default to give (the network pins a
    # bootstrap_servers.yaml or a committee_peers.yaml), an interactive run over an
    # earlier install keeps the peers map it recorded, with an admission mode or
    # without: the host's own map wins over the default.
    if ! json_mode && { [[ -n "$(tn_bootstrap_servers_pin "$NETWORK" 2>/dev/null)" ]] \
        || [[ -n "$(tn_committee_peers_pin "$NETWORK" 2>/dev/null)" ]]; }; then
        peers_read_back
    fi
    if [[ -n "$ADMISSION_MODE" ]]; then
        require_admission_release
    fi
    if [[ -n "$BOOTSTRAP_PEERS_SRC" ]]; then
        # The path lands in the wrapper unquoted, inside "$(cat ...)". Only a config
        # directory chosen at the prompt can fail this; the default always passes.
        if [[ ! "$peers" =~ $path_re ]]; then
            setup_fail "The custom config directory ${CONFIG_DIR} cannot be used with --bootstrap-peers: the start wrapper reads the peers file through this path unquoted, so it may hold only letters, digits and . _ / + -. Choose another config directory, or leave --bootstrap-peers out."
        fi
        # network-gated: first release with the flag, named in the testnet tag form for the refusal; require_node_flag asks the release
        require_node_flag "$spec" --bootstrap-peers v0.15.0-adiri
        flags="--bootstrap-peers \"\$(cat ${peers})\""
    fi
    case "${STATE_EXPORT:-off}" in
        off) ;;
        unlimited)
            # network-gated: first release with the flag, named in the testnet tag form for the refusal; require_node_flag asks the release
            require_node_flag "$spec" --enable-state-export v0.13.0-adiri
            flags="${flags:+${flags} }--enable-state-export"
            ;;
        *)
            # network-gated: first release with the flag, named in the testnet tag form for the refusal; require_node_flag asks the release
            require_node_flag "$spec" --enable-state-export v0.13.0-adiri
            # network-gated: first release with the flag, named in the testnet tag form for the refusal; require_node_flag asks the release
            require_node_flag "$spec" --state-export-keep v0.15.0-adiri
            flags="${flags:+${flags} }--enable-state-export --state-export-keep ${STATE_EXPORT}"
            ;;
    esac
    # A node that serves RPC to the internet gets conservative limits and only the
    # namespaces wallets need; its release must list each of those flags too.
    if [[ "${ENABLE_PUBLIC_RPC:-false}" == "true" ]]; then
        for w in $(public_rpc_limit_flags); do
            if [[ "$w" == --* ]]; then
                # network-gated: first release with the flag, named in the testnet tag form for the refusal; require_node_flag asks the release
                require_node_flag "$spec" "$w" v0.13.0-adiri
            fi
        done
        flags="${flags:+${flags} }$(public_rpc_limit_flags)"
    fi
    # The release knows every flag in use; now the map itself.
    if [[ -n "$BOOTSTRAP_PEERS_SRC" ]]; then
        # The default setup_default_bootstrap_peers took is installed only with its pin.
        if [[ -n "$SETUP_DEFAULT_PEERS" && "$BOOTSTRAP_PEERS_SRC" == "$SETUP_DEFAULT_PEERS" ]]; then
            pinned="${SETUP_DEFAULT_PEERS##*/}"
        fi
        install_bootstrap_peers "$spec" "$BOOTSTRAP_PEERS_SRC" "$peers" "$pinned"
        BOOTSTRAP_PEERS_SRC="$peers"
    fi
    # The operator's trusted nodes map, kept apart from the map the node runs with. No
    # map (none, default, or no entries recorded): a copy an earlier run kept goes.
    if trusted_nodes_is_file; then
        install_trusted_nodes "$spec" "$TRUSTED_NODES_SRC" "$trusted"
        TRUSTED_NODES_SRC="$trusted"
        rec="$trusted"
    else
        rm -f -- "$trusted" || setup_fail "Could not remove ${trusted}."
        [[ "$TRUSTED_NODES_SRC" != none ]] || rec=none
    fi
    NODE_EXTRA_FLAGS="$flags"
    write_node_meta "BOOTSTRAP_PEERS_FILE=${BOOTSTRAP_PEERS_SRC:+${peers}}" "STATE_EXPORT=${STATE_EXPORT:-off}" \
        "ADMISSION_MODE=${ADMISSION_MODE}" "TRUSTED_NODES_LOCAL_FILE=${rec}"
    if [[ -n "$flags" ]]; then
        print_ok "Node flags: ${flags}"
        if json_mode; then
            json_event log "node flags: ${flags}"
        fi
    fi
    NODE_EXTRA_FLAGS_SPEC="$spec"
    return 0
}

# setup_quorum_guard URL -- stop setup before a restart that would leave the committee
# one member short of a halt (tn_committee_down_guard); --allow-quorum-risk overrides.
setup_quorum_guard() {
    local rc=0
    tn_committee_down_guard "$1" setup_progress || rc=$?
    if [[ $rc -ne 0 ]]; then
        setup_fail "Not restarting ${SERVICE_NAME}: the committee check refused it (see above). The new files are in place and take effect at the next restart; for a coordinated restart run again with --allow-quorum-risk."
    fi
    return 0
}

# The launch flags of a node that serves public RPC: bounded log queries,
# subscriptions and request size, and HTTP limited to eth, net, web3 and tn.
public_rpc_limit_flags() {
    printf '%s' "--rpc.max-blocks-per-filter 10000 --rpc.max-logs-per-response 10000 --rpc.max-subscriptions-per-connection 100 --rpc.max-request-size 2 --http.api eth,net,web3,tn"
}

# The runner spec (lib/common.sh) of the node this run installs: docker:<image> or
# binary:<path>, the same thing the start wrapper runs.
node_runner_spec() {
    if [[ "${INSTALL_METHOD:-}" == "docker" ]]; then
        printf 'docker:%s\n' "${DOCKER_IMAGE:-}"
    else
        printf 'binary:%s\n' "${BINARY_PATH:-}"
    fi
}

# The release this run installs, as messages name it: "the image <ref>", or "the node
# binary at <path>" plus the source ref setup recorded beside it, when there is one.
node_release_label() {
    local ver=""
    if [[ "${INSTALL_METHOD:-}" == "docker" ]]; then
        printf 'the image %s' "${DOCKER_IMAGE:-}"
        return 0
    fi
    if [[ -f "${BINARY_PATH:-}.version" ]]; then
        ver="$(head -n 1 "${BINARY_PATH}.version" 2>/dev/null || true)"
    fi
    printf 'the node binary at %s%s' "${BINARY_PATH:-}" "${ver:+ (${ver})}"
}

# Stop setup when the `node --help` of runner SPEC does not list FLAG; SINCE is the first
# release that has it. When the release cannot be asked (its --help did not run), warn and
# go on: a node that then rejects the flag fails the start check.
require_node_flag() {
    local spec="$1" flag="$2" since="$3" rc=0
    tn_node_has_flag "$spec" "$flag" || rc=$?
    case "$rc" in
        0) ;;
        1) setup_fail "${flag} needs telcoin-network ${since} or later, and $(node_release_label) does not have it. Pick a newer release or leave ${flag} out." ;;
        *) setup_warn "Could not ask $(node_release_label) whether it has ${flag} (its node --help did not run); adding the flag anyway." ;;
    esac
    return 0
}

# Install the peers map SRC as DEST, root-owned 0644, once the release of runner SPEC
# accepts it: tn_node_parse_check has clap parse the value and print help, which starts
# nothing. That check is the one time a run hands the map to a node binary. SRC is
# checked again just before it is read (setup may have spent a long build since the
# first check), then copied to a temp file next to DEST; that copy is what gets checked
# and renamed into place, so the node reads exactly the bytes that were checked and an
# existing DEST changes only after the check passes. PINNED, when given, is the
# published file SRC is (committee_peers.yaml or bootstrap_servers.yaml, taken by
# setup_default_bootstrap_peers): the copy must carry NETWORK's pin of it, or setup stops
# and DEST is left as it was. A rejected map stops setup with the library's one-line
# reason, in which the map itself is replaced by '…'. A check that cannot run warns, and
# the map is installed unchecked.
install_bootstrap_peers() {
    local spec="$1" src="$2" dest="$3" pinned="${4:-}" tmp msg="" rc=0 got
    msg="$(peers_file_ok "$src")" || setup_fail "--bootstrap-peers: ${msg}."
    tmp="$(mktemp "${dest}.XXXXXX" 2>/dev/null)" || setup_fail "Could not create a temp file next to ${dest}."
    # One byte past the 64 KiB a map may hold, which the check of the copy refuses: SRC
    # may be another file by now, one with no end.
    if ! { head -c 65537 -- "$src" > "$tmp" && chmod 0644 "$tmp"; } 2>/dev/null; then
        rm -f "$tmp"
        setup_fail "Could not copy ${src} to ${tmp}."
    fi
    # The copy as well: the file may have changed since it was checked.
    if ! msg="$(peers_file_ok "$tmp")"; then
        rm -f "$tmp"
        setup_fail "--bootstrap-peers: the copy of ${src} failed its check: ${msg}."
    fi
    if [[ -n "$pinned" ]] && ! setup_carries_pin "$tmp" "$pinned"; then
        got="$(sha256sum < "$tmp" 2>/dev/null)" || got=""
        rm -f "$tmp"
        setup_fail "${src} changed after it was checked: sha256 ${got%% *}, expected $(tn_chain_config_extra_pin "$NETWORK" "$pinned" 2>/dev/null) (the ${NETWORK} pin of ${pinned}); the bootstrap peers map was not installed."
    fi
    msg="$(tn_node_parse_check "$spec" --bootstrap-peers "$(cat "$tmp")")" || rc=$?
    case "$rc" in
        0) ;;
        1)
            rm -f "$tmp"
            setup_fail "The bootstrap peers map in ${src} is not valid for $(node_release_label) (${msg}). Each key must be a node's BLS public key and each value the primary and workers entries from that node's node-info.yaml."
            ;;
        *)
            setup_warn "Could not check the bootstrap peers map in ${src} with $(node_release_label) (${msg}); installing it unchecked."
            ;;
    esac
    if ! { chown root:root "$tmp" && mv -f "$tmp" "$dest"; }; then
        rm -f "$tmp"
        setup_fail "Could not install ${dest}."
    fi
    print_ok "Bootstrap peers map installed: ${dest}"
    return 0
}

# The release this run installs, as tn_node_supports_admission judges it: RELEASE_TAG
# when the run knows it; for a Docker install the release that names the image
# (tn_docker_release_tag_for), else the image itself; otherwise the first line of the
# version marker beside the binary. Empty when none of them is known.
node_release_version() {
    local v=""
    if [[ -n "${RELEASE_TAG:-}" ]]; then
        printf '%s\n' "$RELEASE_TAG"
    elif [[ "${INSTALL_METHOD:-}" == "docker" ]]; then
        v="$(tn_docker_release_tag_for "$NETWORK" "${DOCKER_IMAGE:-}" 2>/dev/null)" || v=""
        printf '%s\n' "${v:-${DOCKER_IMAGE:-}}"
    elif [[ -f "${BINARY_PATH:-}.version" ]]; then
        head -n 1 "${BINARY_PATH}.version" 2>/dev/null || true
    fi
    return 0
}

# Stop setup: the release VERSION this run installs is older than MIN_ADMISSION_VERSION.
admission_release_refused() {
    setup_fail "--admission needs node release ${MIN_ADMISSION_VERSION} or later, and this run installs ${1}, which ignores the admission settings of network-config. Pick a newer release, or leave --admission and --trusted-nodes out."
}

# Stop setup when the release this run installs is older than MIN_ADMISSION_VERSION
# (tn_node_supports_admission): it ignores the admission settings of network-config, so
# the host would look configured while the node admits as it always did. A release that
# cannot be told (a digest no release names, a binary without a version marker, a build
# of a branch) warns and goes on: that is not an older release.
require_admission_release() {
    local ver rc=0
    ver="$(node_release_version)"
    tn_node_supports_admission "$ver" || rc=$?
    case "$rc" in
        0) ;;
        1) admission_release_refused "$ver" ;;
        *) setup_warn "Could not tell whether $(node_release_label) is release ${MIN_ADMISSION_VERSION} or later, which --admission needs (an older release ignores the admission settings); writing them anyway." ;;
    esac
    return 0
}

# setup_committee_resync -- at the end of every run that got as far as
# step_create_service, with P2P_COMMITTEE=on in .node-meta: bring the P2P committee
# allowlist and its floor in step with what the node now runs with (the bootstrap
# peers and trusted nodes maps, the genesis committee.yaml, node.env), by
# firewall-setup.sh --p2p-committee sync, run once this run has released the update
# lock, because that run takes the lock itself. It runs whether or not this run
# changed a file: an earlier run may have installed a map and failed before its own
# resync, and a sync with nothing new is a no-op. With committee mode off it does
# nothing. A failure is a warning naming the command to run: --accept-floor-shrink
# when the sync kept the saved floor (exit 4), the rerun of off when an off did
# not finish (exit 5), else the sync. Never fails.
setup_committee_resync() {
    local mode rc=0 fix="sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee sync"
    mode="$(meta_get P2P_COMMITTEE "${CONFIG_DIR}/.node-meta" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        setup_warn "P2P_COMMITTEE is set more than once in .node-meta, so the P2P committee allowlist was not synced with this setup; remove the extra lines, then run: ${fix}"
        return 0
    fi
    [[ "$mode" == "on" ]] || return 0
    setup_release_lock
    print_step "Syncing the P2P committee allowlist with the node's settings"
    rc=0
    bash "${SCRIPT_DIR}/firewall-setup.sh" --p2p-committee sync < /dev/null 3>&- || rc=$?
    case "$rc" in
        0) ;;
        3) setup_warn "The P2P committee allowlist keeps its last-good set for now (the node may not answer yet after its restart); telcoin-p2p-allow-sync.timer syncs it again within 5 minutes." ;;
        4) setup_warn "The P2P committee allowlist floor keeps addresses that the bootstrap peers map, the trusted nodes map and the genesis committee.yaml no longer hold (firewall-setup.sh exit 4, which names them), so they stay allowed; if they were taken out on purpose, drop them with: ${fix} --accept-floor-shrink" ;;
        5) setup_warn "The P2P committee allowlist was not synced with the node's settings: a --p2p-committee off did not finish (firewall-setup.sh exit 5); finish it with: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee off" ;;
        *) setup_warn "The P2P committee allowlist was not synced with the node's settings (firewall-setup.sh exit ${rc}); run: ${fix}" ;;
    esac
    return 0
}

# Install the operator's trusted nodes map SRC as DEST, the copy setup keeps
# (CONFIG_DIR/trusted-nodes.local.yaml), root-owned 0644, with tn_write_root_file (a
# temp file beside DEST, then one rename); setup_trusted_nodes_merge reads it from there
# in this run and the runs after. SRC is checked again just before it is read, and then
# by the release of runner SPEC (tn_trusted_nodes_node_check): this is the first point
# of a run with a node binary
# or image, and it comes before network-config is written and before a running node
# is restarted. A map the release rejects stops setup with the node's reason; a check
# that cannot run warns, and the map is installed unchecked. SRC that is DEST already
# (a re-run, or a finalize that read keygen's record back) stays as it is.
install_trusted_nodes() {
    local spec="$1" src="$2" dest="$3" msg="" rc=0
    msg="$(trusted_nodes_file_ok "$src")" || setup_fail "--trusted-nodes: ${msg}."
    msg="$(tn_trusted_nodes_node_check "$spec" "$src")" || rc=$?
    case "$rc" in
        0) ;;
        1) setup_fail "--trusted-nodes: $(node_release_label) does not read ${src} (${msg}; the line and column count in that file). Each network_key and network_address (its IP address and /p2p peer id) must be the hub's own, as in its node-info.yaml, and no field may appear twice." ;;
        *) setup_warn "Could not check the trusted nodes map in ${src} with $(node_release_label) (${msg}); installing it unchecked." ;;
    esac
    if [[ "$src" == "$dest" ]]; then
        return 0
    fi
    if ! tn_write_root_file "$dest" 0644 < "$src"; then
        setup_fail "Could not install ${dest} (see the message above)."
    fi
    print_ok "Your trusted nodes map installed: ${dest}"
    return 0
}

# setup_text_sub TEXT FROM TO -- TEXT with every FROM replaced by TO, both read as
# plain text (no pattern characters), on stdout. An empty FROM changes nothing.
setup_text_sub() {
    local s="$1" out=""
    if [[ -n "$2" ]]; then
        while [[ "$s" == *"$2"* ]]; do
            out="${out}${s%%"$2"*}${3}"
            s="${s#*"$2"}"
        done
    fi
    printf '%s\n' "${out}${s}"
}

# setup_merge_named TEXT -- TEXT with setup_trusted_nodes_merge's copies of the
# published files (SETUP_MERGE_COPIES/<file>) named as the files they were copied
# from (SETUP_CHAIN_CONFIGS_DIR/<file>), the ones the operator can look at.
setup_merge_named() {
    if [[ -n "$SETUP_MERGE_COPIES" ]]; then
        setup_text_sub "$1" "${SETUP_MERGE_COPIES}/" "${SETUP_CHAIN_CONFIGS_DIR}/"
    else
        printf '%s\n' "$1"
    fi
}

# setup_merge_progress KIND MESSAGE -- setup_progress for tn_trusted_nodes_merge, its
# message named by setup_merge_named.
setup_merge_progress() {
    setup_progress "${1:-}" "$(setup_merge_named "${2:-}")"
}

# setup_merge_copies_rm -- remove SETUP_MERGE_COPIES, the merge's copies of the
# published files, when there is one.
setup_merge_copies_rm() {
    [[ -z "$SETUP_MERGE_COPIES" ]] || rm -rf -- "$SETUP_MERGE_COPIES"
    SETUP_MERGE_COPIES=""
}

# setup_trusted_nodes_merge -- install the trusted nodes map the node runs with,
# CONFIG_DIR/trusted-nodes.yaml, for setup_admission_config to write into
# network-config (this repository's #105). tn_trusted_nodes_merge makes it from the
# operator's map (TRUSTED_NODES_SRC, the copy prepare_node_extra_flags keeps) and, on a
# closed install, the network's pinned trusted_nodes.yaml and bootstrap_servers.yaml in
# the chain-config directory this run copied from (SETUP_CHAIN_CONFIGS_DIR): the
# operator's entries, then the published ones they do not name, never this node's own
# key. That directory may be one other accounts can write (--genesis-dir), so each
# published file is copied into a directory only root can write (SETUP_MERGE_COPIES,
# removed once the merge has run), its pin is checked on the copy, and the merge reads
# the copy; the messages name the file the copy came from. step_write_config checked
# both files in that directory under the same condition before it copied anything, so
# a refusal here is of a file that changed since. The temp file the map is
# merged into is SETUP_MERGE_TMP while it exists, and json_on_exit removes it and the
# copies, so a signal does not leave them behind.
# The bootstrap peers map is compared too when it is the pinned committee_peers.yaml (a
# genesis validator's), never merged. A contradiction the node would refuse at start
# stops setup here, before network-config is written. An open or grace install, and a
# network that pins neither file, get the operator's map alone, byte for byte; none
# (--trusted-nodes none, or recorded) trusts no node at all. The merged map is checked
# as the operator's is (trusted_nodes_file_ok, then the release:
# tn_trusted_nodes_node_check) and installed root-owned 0644 when its bytes changed; an
# empty one removes the file. Records TRUSTED_NODES_FILE (the map, or empty), sets
# SETUP_TRUSTED_MAP (the map, or none) and SETUP_TRUSTED_COUNTS, and says what went in;
# on a closed install it then gives the number of privileged peers when it is past the
# node's reserve (tn_privileged_peers_check; a warning past the connections a swarm
# holds, or when the count cannot be made), and on mainnet warns when no node is
# trusted at all. Any refusal stops setup.
setup_trusted_nodes_merge() {
    local dir="${SETUP_CHAIN_CONFIGS_DIR:-}" dest="${CONFIG_DIR}/trusted-nodes.yaml" tag f spec copy
    local mine=none published=none servers=none peers=none pub_in=none srv_in=none tmp="" out="" msg="" rc=0
    local o=0 p=0 b=0 merged_from="" list="" n=0
    SETUP_TRUSTED_MAP=none
    SETUP_TRUSTED_COUNTS="0 0 0"
    tag="$(tn_chain_configs_tag "$NETWORK" 2>/dev/null)" || tag=""
    if [[ "$TRUSTED_NODES_SRC" != none ]]; then
        if trusted_nodes_is_file; then
            mine="$TRUSTED_NODES_SRC"
        fi
        if [[ "$ADMISSION_MODE" == "closed" ]]; then
            for f in trusted_nodes.yaml bootstrap_servers.yaml; do
                [[ -n "$(tn_chain_config_extra_pin "$NETWORK" "$f" 2>/dev/null)" ]] || continue
                if [[ -z "$SETUP_MERGE_COPIES" ]]; then
                    SETUP_MERGE_COPIES="$(mktemp -d "${CONFIG_DIR}/trusted-nodes.published.XXXXXX" 2>/dev/null)" \
                        || { SETUP_MERGE_COPIES=""; setup_fail "Could not create a temporary directory in ${CONFIG_DIR}."; }
                fi
                # A file that is missing, not a regular file or unreadable gives no copy,
                # and the check below says so of the file in dir. The read stops one byte
                # past the 64 KiB a map may hold, so a file swapped in after the tests (one
                # with no end, say) cannot fill CONFIG_DIR; a copy that long fails its pin.
                copy="${SETUP_MERGE_COPIES}/${f}"
                if [[ -L "${dir}/${f}" || ! -f "${dir}/${f}" ]] || ! head -c 65537 -- "${dir}/${f}" > "$copy" 2>/dev/null; then
                    rm -f -- "$copy"
                fi
                if ! tn_chain_config_extra_check "$SETUP_MERGE_COPIES" "$NETWORK" "$f" setup_progress "${dir}/"; then
                    setup_merge_copies_rm
                    setup_fail "The ${NETWORK} chain configs at ${tag} publish ${f}, whose nodes a closed install trusts, and ${dir} has no pinned copy of it (see above). Put chain-configs/${NETWORK}/${f} of ${tag} there and run setup again; the trusted nodes map was not merged."
                fi
                if [[ "$f" == trusted_nodes.yaml ]]; then
                    published="${dir}/${f}"
                    pub_in="$copy"
                else
                    servers="${dir}/${f}"
                    srv_in="$copy"
                fi
            done
        fi
        # The installed bootstrap peers map is the pinned committee_peers.yaml when it
        # carries that pin, whichever run installed it.
        if [[ -n "$BOOTSTRAP_PEERS_SRC" ]] && setup_carries_pin "${CONFIG_DIR}/bootstrap-peers.yaml" committee_peers.yaml; then
            peers="${CONFIG_DIR}/bootstrap-peers.yaml"
        fi
        for f in "$mine" "$published" "$servers"; do
            [[ "$f" == none ]] || merged_from="${merged_from:+${merged_from}, }${f}"
        done
        SETUP_MERGE_TMP="$(mktemp "${dest}.XXXXXX" 2>/dev/null)" \
            || { SETUP_MERGE_TMP=""; setup_merge_copies_rm; setup_fail "Could not create a temp file next to ${dest}."; }
        tmp="$SETUP_MERGE_TMP"
        out="$(tn_trusted_nodes_merge "$tmp" "$DATA_DIR" "$mine" "$pub_in" "$srv_in" "$peers" setup_merge_progress)" || rc=$?
        out="$(setup_merge_named "$out")"
        setup_merge_copies_rm
        if [[ $rc -ne 0 ]]; then
            rm -f -- "$tmp"
            setup_fail "${out%.}."
        fi
        read -r o p b <<<"$out"
        n=$(( o + p + b ))
    fi
    # Empty: none, or a union with no entry. A byte copy of the operator's map is never
    # taken for empty, whatever the count: the checks below judge it.
    if [[ -z "$tmp" || ! -s "$tmp" ]]; then
        [[ -z "$tmp" ]] || rm -f -- "$tmp"
        SETUP_MERGE_TMP=""
        if [[ -e "$dest" || -L "$dest" ]]; then
            rm -f -- "$dest" || setup_fail "Could not remove ${dest}."
            print_ok "Trusted nodes: none; ${dest} removed"
        fi
    else
        # The temp file is gone when a refusal is read, so the messages call it the
        # merged map.
        if ! chmod 0644 "$tmp" 2>/dev/null || ! msg="$(trusted_nodes_file_ok "$tmp")"; then
            rm -f -- "$tmp"
            setup_fail "The trusted nodes map merged from ${merged_from}: $(setup_text_sub "${msg:-the merged map could not be made readable}" "$tmp" "the merged map"); it was not installed."
        fi
        spec="$(node_runner_spec)"
        rc=0
        msg="$(tn_trusted_nodes_node_check "$spec" "$tmp")" || rc=$?
        msg="$(setup_text_sub "$msg" "$tmp" "the merged map")"
        case "$rc" in
            0) ;;
            1)
                rm -f -- "$tmp"
                setup_fail "$(node_release_label) does not read the trusted nodes map merged from ${merged_from} (${msg}); it was not installed. Each network_key and network_address (its IP address and /p2p peer id) must be the node's own, as in its node-info.yaml."
                ;;
            *) setup_warn "Could not check the trusted nodes map merged from ${merged_from} with $(node_release_label) (${msg}); installing it unchecked." ;;
        esac
        # The same bytes are not written again, so a re-run with nothing new leaves
        # the file as it was. (tn_write_root_file names its own temp file in
        # TN_INFLIGHT_TMP; the merge's stays SETUP_MERGE_TMP until the next line.)
        if ! cmp -s "$tmp" "$dest"; then
            if ! tn_write_root_file "$dest" 0644 < "$tmp"; then
                rm -f -- "$tmp"
                setup_fail "Could not install ${dest} (see the message above)."
            fi
        fi
        rm -f -- "$tmp"
        SETUP_MERGE_TMP=""
        SETUP_TRUSTED_MAP="$dest"
        SETUP_TRUSTED_COUNTS="${o} ${p} ${b}"
        [[ "$mine" == none ]] || list="${o} from ${mine}"
        if [[ "$published" != none ]]; then
            if [[ "$servers" != none ]]; then
                list="${list:+${list}, }${p} from trusted_nodes.yaml"
            else
                list="${list:+${list} and }${p} from trusted_nodes.yaml"
            fi
        fi
        [[ "$servers" == none ]] || list="${list:+${list} and }${b} bootstrap servers"
        if [[ "$published" != none || "$servers" != none ]]; then
            list="${list} at ${tag}"
        fi
        print_ok "Trusted nodes: ${n} installed in ${dest}: ${list}"
        if json_mode; then
            json_event log "Trusted nodes: ${n} installed in ${dest}: ${list}"
        fi
    fi
    write_node_meta "TRUSTED_NODES_FILE=${SETUP_TRUSTED_MAP#none}"
    if [[ "$ADMISSION_MODE" == "closed" ]]; then
        rc=0
        msg="$(tn_privileged_peers_check "$DATA_DIR" "$SETUP_TRUSTED_MAP")" || rc=$?
        # rc 2: past the connections a swarm holds; rc 4: the count could not be made
        case "$rc" in
            0) ;;
            2|4) setup_warn "$msg" ;;
            *) setup_progress log "$msg" ;;
        esac
        if [[ "$NETWORK" == "mainnet" && "$SETUP_TRUSTED_MAP" == none ]]; then
            setup_warn "Admission closed with no trusted nodes: the node admits only the previous, current and next committees and the bootstrap peers. Mainnet validators are expected to trust the published trusted nodes and bootstrap servers: run with --trusted-nodes default, or --trusted-nodes <hubs>."
        fi
    fi
    return 0
}

# Write the admission settings into the data dir's network-config
# (tn_network_config_render, as the service user): the mode, the trusted nodes map
# setup_trusted_nodes_merge installs under trusted_nodes, and the installed bootstrap
# peers map under committee_peers; a map this run does not use is left out of the
# file. Runs after prepare_node_extra_flags, which checked the release and installed
# the operator's map and the peers map. No admission mode: nothing is merged or
# written, and network-config keeps what it holds. The
# peers map goes in only when it lists every validator of the genesis committee.yaml,
# which step_write_config has copied into the data dir by now
# (tn_committee_peers_check): a node whose committee_peers misses one does not start
# at epoch 0. A map that does not is left out with a warning and stays installed,
# on the launch line and in the allowlist floor; when that map is the published
# bootstrap_servers.yaml (its pin), the expected case for every node outside the
# genesis committee, with an ordinary line instead. A closed genesis validator whose
# bootstrap map is not the published committee_peers.yaml gets a line on how to take it.
setup_admission_config() {
    local committee=none rc=0 msg=""
    [[ -n "$ADMISSION_MODE" ]] || return 0
    setup_trusted_nodes_merge
    # A genesis validator whose bootstrap map is another one (recorded by an earlier
    # run, or --bootstrap-peers) dials that map alone at start: the published one is a
    # flag away.
    if [[ -n "$SETUP_CHAIN_CONFIGS_DIR" ]] && setup_genesis_peers_applies "$SETUP_CHAIN_CONFIGS_DIR" \
        && ! { [[ -n "$BOOTSTRAP_PEERS_SRC" ]] && setup_carries_pin "${CONFIG_DIR}/bootstrap-peers.yaml" committee_peers.yaml; }; then
        setup_progress log "This node is a genesis validator: to dial the other validators at start and have committee_peers written, run again with --bootstrap-peers ${SETUP_CHAIN_CONFIGS_DIR}/committee_peers.yaml."
    fi
    [[ -z "$BOOTSTRAP_PEERS_SRC" ]] || committee="${CONFIG_DIR}/bootstrap-peers.yaml"
    if [[ "$committee" != none ]] && ! msg="$(tn_committee_peers_check "$DATA_DIR" "$committee")"; then
        # The published bootstrap servers, the bootstrap map of every node outside the
        # genesis committee, never list the genesis validators: an ordinary line, not
        # the warning and its advice for an operator's own map.
        if setup_carries_pin "$committee" bootstrap_servers.yaml; then
            setup_progress log "committee_peers is not written: the bootstrap peers are the published bootstrap servers, not the genesis validators."
        else
            setup_warn "$msg"
        fi
        committee=none
    fi
    tn_network_config_render "$DATA_DIR" "$ADMISSION_MODE" "$SETUP_TRUSTED_MAP" "$committee" || rc=$?
    if [[ $rc -ne 0 ]]; then
        setup_fail "The admission settings were not written to ${DATA_DIR}/network-config (see the message above), so setup stops before the node is started."
    fi
    if json_mode; then
        json_event log "admission: ${ADMISSION_MODE}, trusted nodes ${SETUP_TRUSTED_MAP}, committee peers ${committee}"
    fi
    return 0
}

# Make the start script's directory (/usr/local/libexec/telcoin) a root:root 0755
# directory, creating it when absent, and refuse a script path that is a symlink or a
# directory. Stops setup otherwise.
setup_start_script_dir() {
    local script="$1" rc=0
    _tn_root_layout_dir "${script%/*}" root 0755 || rc=$?
    if [[ $rc -ne 0 ]]; then
        setup_fail "Could not prepare ${script%/*} for the start script (it must be a root-owned directory)."
    fi
    if [[ -L "$script" || -d "$script" ]]; then
        setup_fail "Refusing ${script}: it is a symlink or a directory."
    fi
    return 0
}

# The flags appended to the node launch line for METHOD (docker | binary): the testnet
# add-on flags (tn_node_launch_flags), then NODE_EXTRA_FLAGS. The wrapper heredocs expand
# this text once, so a "$(cat FILE)" inside it lands in the wrapper as written and runs
# at each start, not during setup. With no extra flags the line is exactly as before.
node_launch_flags() {
    local flags
    flags="$(tn_node_launch_flags "$1")"
    if [[ -n "$NODE_EXTRA_FLAGS" ]]; then
        flags="${flags:+${flags} }${NODE_EXTRA_FLAGS}"
    fi
    printf '%s' "$flags"
}

step_create_service() {
    print_header "Step 7 of 8: Creating Systemd Service"

    # RPC_PORT is already set/defaulted (validators default to 8545). WS port is the
    # reth base 8546. The launch heredocs below enable --ws and pin both --http.addr/
    # --ws.addr to 127.0.0.1 so RPC + WS are reachable ONLY via the Caddy TLS edge (reth
    # already defaults to loopback; pinning makes the intent explicit + immune to a future
    # default change). WS_PORT is persisted to .node-meta so install-caddy.sh (this repo;
    # write_rpc_block) proxies wss:// to the right port -- verify the real bind with
    # `ss -tlnp` at rollout. (Provenance, maintainer-only: common/config-caddy.sh on the
    # maintainer fleet reads the same key; it is not shipped to operators.)
    WS_PORT=8546
    print_ok "RPC port: ${RPC_PORT}, WS port: ${WS_PORT}"

    local primary_multiaddr="$PRIMARY_LISTENER_MULTIADDR"
    local worker_multiaddr="$WORKER_LISTENER_MULTIADDR"
    print_info "P2P listener (internal): ${primary_multiaddr}"

    local service_file="/etc/systemd/system/${SERVICE_NAME}.service"

    # The UI runs setup as two separate processes (keygen, then finalize). The
    # source build that sets BINARY_PATH happens in keygen; finalize reads it back
    # from .node-meta (finalize_install_inputs). An install whose keygen predates
    # that record has none, and an empty BINARY_PATH would make the wrapper run the
    # system `node` (Node.js) instead of the Telcoin binary. Source builds always
    # install to ${INSTALL_DIR}/telcoin-network, so re-derive it.
    if [[ "${INSTALL_METHOD:-}" != "docker" && "${INSTALL_METHOD:-}" != "existing" && -z "${BINARY_PATH:-}" ]]; then
        BINARY_PATH="${INSTALL_DIR}/telcoin-network"
    fi

    prepare_node_extra_flags
    # here rather than in step_write_config: a --json finalize runs that step before
    # prepare_node_extra_flags has installed the maps the settings name
    setup_admission_config

    # Where the node logs: the journal (default on mainnet) or the two files in the
    # root-owned log dir. Recorded in .node-meta below, so every later rewrite of the
    # unit keeps it.
    if [[ -z "${LOG_TARGET:-}" ]]; then
        LOG_TARGET="file"
        [[ "$NETWORK" == "mainnet" ]] && LOG_TARGET="journal"
    fi

    # node.env, the start script and the unit come from the library writers
    # (tn_write_node_env, tn_write_start_script, tn_write_node_unit), the same ones
    # update-node.sh, edit-config.sh and migrate-node-naming.sh use. The listener
    # addresses live in node.env; the flags stay on the start script's node line; the
    # passphrase reaches the node on stdin from the systemd credential and is never in
    # any of these files.
    if ! tn_write_node_env "$primary_multiaddr" "$worker_multiaddr"; then
        setup_fail "Could not write ${CONFIG_DIR}/node.env (both listener addresses must be set and valid: ${primary_multiaddr:-<empty>}, ${worker_multiaddr:-<empty>})."
    fi
    print_ok "Listener addresses written: ${CONFIG_DIR}/node.env"

    local wrapper runner node_args launch_flags method
    if [[ "${INSTALL_METHOD:-}" == "docker" ]]; then
        # Never a script without an image (docker would take the next word for it).
        if [[ -z "${DOCKER_IMAGE:-}" ]]; then
            setup_fail "No docker image to run (--docker-image) -- cannot write the start script."
        fi
        method="docker"
        runner="$DOCKER_IMAGE"
        # Inside the container the data dir is /home/nonroot (HOME is pinned there too,
        # so the reth logs land in the bind-mounted data dir).
        launch_flags="$(node_launch_flags docker)"
        node_args="--datadir /home/nonroot --log.stdout.format log-fmt -vvv --http --http.addr 127.0.0.1 --ws --ws.addr 127.0.0.1${launch_flags:+ ${launch_flags}}"
    else
        # Never a script with an empty binary path (it would exec the system `node`).
        if [[ -z "${BINARY_PATH:-}" || ! -x "${BINARY_PATH}" ]]; then
            setup_fail "Node binary not found at '${BINARY_PATH:-<unset>}' -- cannot write the start script. A source build installs it at ${INSTALL_DIR}/telcoin-network; an existing install needs --binary-path."
        fi
        method="${INSTALL_METHOD:-source}"
        runner="$BINARY_PATH"
        launch_flags="$(node_launch_flags binary)"
        node_args="--datadir ${DATA_DIR} --log.stdout.format log-fmt -vvv --http --http.addr 127.0.0.1 --ws --ws.addr 127.0.0.1${launch_flags:+ ${launch_flags}}"
    fi
    wrapper="$(tn_start_script_path "$([[ "$method" == docker ]] && echo docker || echo source)")"
    setup_start_script_dir "$wrapper"
    if ! tn_write_start_script "$method" "$runner" "$node_args"; then
        setup_fail "Could not write the start script ${wrapper} (see the message above)."
    fi
    print_ok "Start script written: ${wrapper}"
    if ! tn_write_node_unit "$method"; then
        setup_fail "Could not write ${service_file} (see the message above)."
    fi
    if [[ "$LOG_TARGET" == "journal" ]]; then
        if tn_install_journald_dropin; then
            systemctl restart systemd-journald 2>/dev/null || true
        else
            setup_warn "Could not write the journal size cap (/etc/systemd/journald.conf.d/50-telcoin.conf); journald keeps its own defaults."
        fi
    fi

    systemctl daemon-reload
    print_ok "Service file written: ${service_file}"

    # PUBLIC_RPC_DOMAIN: the public RPC hostname ('' = private). Written even when the
    # enable at the end of setup is still pending, so a later install-caddy.sh run and
    # check-node.sh know which name this node is meant to serve. Each key is set on its
    # own (write_node_meta), so keys other scripts keep in the file survive a re-run.
    # A record the worker gateway owns (setup_rpc_gateway_owned) is left as keygen or
    # rpc-advertise wrote it: a --json finalize is a new process, whose empty variables
    # would wipe it.
    local meta_file="${CONFIG_DIR}/.node-meta" rpc_domain=() rpc_urls=()
    if ! setup_rpc_gateway_owned; then
        rpc_domain=("PUBLIC_RPC_DOMAIN=${PUBLIC_RPC_DOMAIN:-}")
        rpc_urls=("PUBLIC_RPC_URL=${PUBLIC_RPC_URL:-}" "PUBLIC_WS_URL=${PUBLIC_WS_URL:-}")
    fi
    mkdir -p "$CONFIG_DIR"
    write_node_meta \
        "HOST_SERVICE_USER=${SERVICE_USER}" \
        "HOST_SERVICE_GROUP=${SERVICE_GROUP}" \
        "INSTALL_METHOD=${INSTALL_METHOD:-binary}" \
        "PASSPHRASE_METHOD=${PASSPHRASE_METHOD}" \
        "NETWORK=${NETWORK}" \
        "DATA_DIR=${DATA_DIR}" \
        "RPC_PORT=${RPC_PORT}" \
        "WS_PORT=${WS_PORT}" \
        ${rpc_domain[@]+"${rpc_domain[@]}"} \
        "PUBLIC_IP=${PUBLIC_IP:-}" \
        "EXTERNAL_PRIMARY_ADDR=${PRIMARY_MULTIADDR:-}" \
        "EXTERNAL_WORKER_ADDR=${WORKER_MULTIADDR:-}" \
        "VALIDATOR_ADDRESS=${VALIDATOR_ADDRESS:-}" \
        "REGION=${REGION:-}" \
        "ENABLE_HEALTHCHECK_MONITOR=${ENABLE_HEALTHCHECK_MONITOR:-false}" \
        "ENABLE_OBSERVABILITY=${ENABLE_OBSERVABILITY:-false}" \
        "ENABLE_METRICS=${ENABLE_METRICS:-false}" \
        "METRICS_PORT=${METRICS_PORT:-9101}" \
        "ENABLE_VPN=${ENABLE_VPN:-false}" \
        "VPN_OVERLAY_IP=${VPN_OVERLAY_IP:-}" \
        "VPN_NODE_PUBKEY=${VPN_NODE_PUBKEY:-}" \
        "ENABLE_ALERTS=${ENABLE_ALERTS:-false}" \
        ${rpc_urls[@]+"${rpc_urls[@]}"} \
        "LOG_TARGET=${LOG_TARGET}" \
        "OWNERSHIP_LAYOUT=2"
    write_node_meta_runner
    # The digest a Docker node runs, and the release tag the binary or image came from
    # when it is known (a source build, a release install, --release-tag).
    if [[ "${INSTALL_METHOD:-}" == "docker" && "${DOCKER_IMAGE:-}" == *@sha256:* ]]; then
        write_node_meta "DOCKER_IMAGE_DIGEST=${DOCKER_IMAGE##*@}"
    fi
    if [[ -n "${RELEASE_TAG:-}" ]]; then
        write_node_meta "RELEASE_TAG=${RELEASE_TAG}"
    fi
    print_ok "Node metadata written: ${meta_file}"

    # The two log files the unit appends to (StandardOutput=append:) exist before the
    # first start, root:telcoin-log 0640 in the root-owned log dir, so systemd never
    # creates them. A re-run keeps their content.
    tn_precreate_log_files "$LOG_DIR" "$SERVICE_NAME" \
        || setup_fail "Could not prepare the node log files in ${LOG_DIR}."

    echo ""
    if json_mode || confirm "Start the node now?"; then
        if systemctl is-active --quiet "$SERVICE_NAME"; then
            # A re-run over a running node: restart it so the new unit and start script
            # take effect, unless that would leave the committee one member short of a
            # halt, and after the current epoch closes when the node votes in it.
            setup_quorum_guard "http://127.0.0.1:${RPC_PORT}"
            tn_wait_restart_window "http://127.0.0.1:${RPC_PORT}" setup_progress
            # Again after the wait, which can last up to TN_EPOCH_WAIT_MAX.
            setup_quorum_guard "http://127.0.0.1:${RPC_PORT}"
            systemctl restart "$SERVICE_NAME"
        else
            systemctl start "$SERVICE_NAME"
        fi
        local local_rpc="http://127.0.0.1:${RPC_PORT}"
        if json_mode; then
            # A --json finalize is done only once the node holds: the unit stays
            # active and its RPC answers, so the node read its key
            # (setup_confirm_started). The unit is not enabled for boot yet.
            if setup_confirm_started "$SERVICE_NAME" "$local_rpc"; then
                print_ok "Service is running"
                NODE_STARTED=true
            else
                systemctl status "$SERVICE_NAME" --no-pager || true
                setup_fail "${SERVICE_NAME} did not hold after the start (${SETUP_START_WHY}). It stays installed, and it is not enabled for boot; finalize is not reported as done. Check: journalctl -u ${SERVICE_NAME} --no-pager -n 50"
            fi
        else
            sleep 3

            if systemctl is-active --quiet "$SERVICE_NAME"; then
                print_ok "Service is running"
                NODE_STARTED=true
            else
                systemctl status "$SERVICE_NAME" --no-pager || true
                setup_fail "Service failed to start. Check logs: journalctl -u ${SERVICE_NAME} --no-pager -n 50"
            fi

            check_rpc_alive "$local_rpc" 15 6 || print_warn "RPC not yet responding -- normal during startup."
        fi

        echo ""
        # `|| true` is REQUIRED, not defensive. This is a purely informational probe, but
        # it returns 1 whenever the address is missing or malformed ("Invalid validator
        # address -- skipping on-chain check", in lib/common.sh) and this file runs
        # under `set -e`. Bare, it aborts finalize AFTER the service is already up but
        # BEFORE the `systemctl enable` below -- leaving a node that runs now and never
        # comes back from a reboot, while the caller sees only {"ok":false,"rc":1}.
        # The other callers already guard it with `|| true`; this one was the outlier.
        check_validator_onchain_status "$VALIDATOR_ADDRESS" "$local_rpc" || true

        if json_mode || confirm "Enable auto-start on server reboot?"; then
            systemctl enable "$SERVICE_NAME"
            print_ok "Auto-start enabled"
        fi
    fi
}

# =============================================================================
# PUBLIC RPC  (optional -- runs only when a domain was chosen)
#
# Serves https://<domain>/ + wss://<domain>/ through Caddy and advertises both in
# node-info.yaml (worker.rpc) using install-caddy.sh from this repo. It never fails
# setup: if the node is not running, DNS does not point here yet, or the enable does not
# finish, PUBLIC_RPC_STATE=pending records why and the summary prints the exact command
# to finish later. PUBLIC_RPC_DOMAIN is already in .node-meta (step_create_service).
# =============================================================================

# The install-caddy.sh command for <phase> (rpc-enable | rpc-check-dns) on [<domain>]
# (default: this node's PUBLIC_RPC_DOMAIN), as the operator should run it by hand when
# setup could not finish the enable.
public_rpc_cmd() {
    printf 'sudo bash %s/install-caddy.sh --phase=%s --rpc-domain %s%s' \
        "$SCRIPT_DIR" "$1" "${2:-$PUBLIC_RPC_DOMAIN}" "${RPC_INBOUND_IP:+ --public-ip ${RPC_INBOUND_IP}}"
}

# A public-RPC flag came without a usable hostname (RPC_PRIVATE_NOTE says which). Not an
# error -- Node Manager UI releases before 1.9.0 send `--rpc-public true` and never a
# domain -- so RPC stays private and this says how to enable it later. --json: a `log`
# event, never `error`, so the run still ends with done ok:true. A mainnet validator's
# RPC is its worker gateway's: it is told how to name the gateway instead.
public_rpc_no_domain_notice() {
    local cmd way
    if [[ "$RPC_VIA_GATEWAY" == "true" ]]; then
        cmd="$(setup_rpc_advertise_cmd '<name>')"
        way="To name your worker gateway, pass --rpc-domain <name>; once the keys exist, run:"
        print_warn "Public RPC not enabled: ${RPC_PRIVATE_NOTE} -- a mainnet validator's RPC is served by its worker gateway, not by this host."
        print_info "$way"
        echo "    ${cmd}"
        if json_mode; then
            json_event log "public RPC not enabled: ${RPC_PRIVATE_NOTE} -- a mainnet validator's RPC is served by its worker gateway, not by this host. ${way} ${cmd}"
        fi
        return 0
    fi
    cmd="$(public_rpc_cmd rpc-enable '<hostname>')"
    print_warn "Public RPC not enabled: ${RPC_PRIVATE_NOTE} -- RPC stays private (127.0.0.1 only)."
    print_info "To serve public RPC later, point a DNS name at this server and run:"
    echo "    ${cmd}"
    if json_mode; then
        json_event log "public RPC not enabled: ${RPC_PRIVATE_NOTE} -- RPC stays private (127.0.0.1 only). To enable it later, point a DNS name at this server and run: ${cmd}"
    fi
    return 0
}

# Record that public RPC is not enabled yet (and why), and say how to finish.
public_rpc_pending() {
    PUBLIC_RPC_STATE="pending"
    PUBLIC_RPC_REASON="$1"
    local d="$PUBLIC_RPC_DOMAIN" live=""
    echo ""
    print_warn "Public RPC not enabled yet: ${PUBLIC_RPC_REASON}"
    print_info "When that is fixed, run:"
    echo "    $(public_rpc_cmd rpc-enable)"
    # Keygen may already have written the URL into node-info.yaml (--rpc-domain / --rpc-http),
    # so the node record can advertise an endpoint Caddy does not serve yet. Say so, and how
    # to withdraw it if the operator does not mean to finish.
    if grep -qF "https://${d}/" "$(public_rpc_node_info)" 2>/dev/null; then
        live="node-info.yaml already advertises https://${d}/: the advertisement is live in the node record and will serve once rpc-enable completes. To withdraw it instead, run: sudo bash ${SCRIPT_DIR}/install-caddy.sh --phase=rpc-disable"
        print_info "$live"
    fi
    if json_mode; then
        json_event log "public RPC not enabled yet: ${PUBLIC_RPC_REASON} -- to finish, run: $(public_rpc_cmd rpc-enable)"
        if [[ -n "$live" ]]; then
            json_event log "$live"
        fi
    fi
    return 0
}

# The node-info.yaml rpc-enable advertises in. install-caddy.sh resolves it through the lib
# (caddy_node_info_path -> tn_resolve_data_dir), not from --data-dir, so read that same
# file -- otherwise a custom --data-dir would read as permanently pending.
public_rpc_node_info() {
    printf '%s/node-info.yaml' "$(tn_resolve_data_dir 2>/dev/null || echo /var/lib/telcoin)"
}

# What --rpc-domain <d> means on a mainnet validator, for the RPC access lines.
public_rpc_gateway_access() {
    printf '%s is the name of your worker gateway, advertised as https://%s/ only (no WebSocket URL): no public RPC site runs on this host. Its A record points at the static public IP of your worker gateway host.' \
        "$PUBLIC_RPC_DOMAIN" "$PUBLIC_RPC_DOMAIN"
}

# The install-caddy.sh command that withdraws the worker gateway's advertisement.
setup_rpc_unadvertise_cmd() {
    printf 'sudo bash %s/install-caddy.sh --phase=rpc-unadvertise' "$SCRIPT_DIR"
}

# --rpc-domain on a node whose public RPC is its worker gateway's (setup_rpc_via_gateway):
# no Caddy site is enabled here and a record the gateway owns stays as it is.
# PUBLIC_RPC_STATE=gateway; says what node-info.yaml advertises and, when that is not
# https://<domain>/, the way to it: the command that advertises it for the gateway; for
# a mainnet node that is not a validator (it kept the default name keygen recorded), the
# way to a public RPC site of its own here instead, rpc-unadvertise and then rpc-enable.
public_rpc_gateway_note() {
    local d="$PUBLIC_RPC_DOMAIN" cur="" cmd msg way
    PUBLIC_RPC_STATE="gateway"
    cmd="$(setup_rpc_advertise_cmd "$d")"
    cur="$(tn_node_info_rpc "$(public_rpc_node_info)" 2>/dev/null)" || cur=""
    cur="${cur%% *}"
    if ! setup_rpc_gateway_owned; then
        setup_warn "This node runs mainnet admission closed, as a validator does, and a mainnet validator's RPC is served by its worker gateway: no public RPC site for ${d} runs on this host. To advertise https://${d}/ for the gateway, run: ${cmd}"
    elif [[ "$cur" == "https://${d}/" ]]; then
        msg="https://${d}/ is advertised for your worker gateway (RPC_ADVERTISED_VIA=gateway in .node-meta), which serves it over HTTPS. No public RPC site runs on this host."
        print_ok "$msg"
        if json_mode; then
            json_event log "$msg"
        fi
    else
        [[ -n "$cur" && "$cur" != "none" ]] || cur="no RPC URL"
        way="To advertise https://${d}/ for the gateway instead, run: ${cmd}"
        if [[ "$NETWORK" == "mainnet" && "$RPC_VIA_GATEWAY" != "true" ]]; then
            way="To serve https://${d}/ from this host instead, run: $(setup_rpc_unadvertise_cmd), then: $(public_rpc_cmd rpc-enable "$d")"
        fi
        setup_warn "node-info.yaml advertises ${cur} for your worker gateway (RPC_ADVERTISED_VIA=gateway in .node-meta), and that record is kept: no public RPC site for ${d} runs on this host. ${way}"
    fi
    return 0
}

step_public_rpc() {
    [[ -n "$PUBLIC_RPC_DOMAIN" ]] || return 0
    local d="$PUBLIC_RPC_DOMAIN" caddy="${SCRIPT_DIR}/install-caddy.sh"
    local dns_json="" note="" ni propagated_re='"propagated"[[:space:]]*:[[:space:]]*true'
    ni="$(public_rpc_node_info)"
    if setup_rpc_via_gateway; then
        public_rpc_gateway_note
        return 0
    fi

    print_header "Public RPC -- https://${d}/ + wss://${d}/"

    if [[ ! -f "$caddy" ]]; then
        public_rpc_pending "install-caddy.sh is missing (${caddy}) -- restore it with update-scripts.sh."
        return 0
    fi
    # rpc-enable restarts the node to apply the advertisement, so only enable a node this
    # run started (--json, or a yes to "Start the node now?"). Gating on the operator's
    # answer, not `systemctl is-active`, keeps a declined start declined on a re-run over
    # an existing install, whose old unit is still running.
    if [[ "$NODE_STARTED" != "true" ]]; then
        public_rpc_pending "you chose not to start the node now, and enabling public RPC restarts it -- run the command below once the ${SERVICE_NAME} service may be (re)started."
        return 0
    fi

    # DNS gate. The --json check-dns phase is the stable machine contract (the Node Manager
    # UI uses it too): one JSON object whose "propagated" is true only when the A record
    # reaches this host -- its public IP, the --public-ip override, or a bound local IP.
    # Keying on that field (not an exit code or prose) keeps this robust to wording
    # changes. A pass means DNS targets this box, not that 80/443 are open.
    print_step "Checking that ${d} resolves to this server..."
    dns_json="$(TN_ASSUME_YES=false bash "$caddy" --json --phase=rpc-check-dns --rpc-domain "$d" ${RPC_INBOUND_IP:+--public-ip "$RPC_INBOUND_IP"} </dev/null 3>&-)" || true
    note="$(printf '%s\n' "$dns_json" | sed -n 's/.*"note":"\(.*\)"}.*$/\1/p' | head -n1)" || true
    if [[ ! "$dns_json" =~ $propagated_re ]]; then
        public_rpc_pending "DNS for ${d} does not point at this server yet. ${note:-The DNS check returned no result.}"
        return 0
    fi
    print_ok "${note:-${d} resolves to this server.}"

    # Enable: installs Caddy, writes the tn-rpc vhost, checks reth's WebSocket listener,
    # advertises https:// + wss:// in node-info.yaml and restarts the node under
    # install-caddy's brick guard. Run as the human-readable, non-interactive phase (no
    # --json) so its progress shows here. stdin is /dev/null and TN_ASSUME_YES is forced
    # off, so nothing can block on a prompt or auto-accept one (e.g. replacing a Caddyfile
    # this repo did not write); fd3 (the --json event stream) is closed for the child.
    # --yes accepts only the public RPC exposure summary: the operator's --rpc-domain
    # (or the domain typed at the prompt) is that consent.
    print_step "Enabling public RPC for ${d} (Caddy + node-info.yaml advertisement)..."
    # --allow-quorum-risk reaches the child's restart too (it reads the variable).
    if ! TN_ASSUME_YES=false TN_ALLOW_QUORUM_RISK="${TN_ALLOW_QUORUM_RISK:-}" bash "$caddy" --phase=rpc-enable --yes --rpc-domain "$d" ${RPC_INBOUND_IP:+--public-ip "$RPC_INBOUND_IP"} </dev/null 3>&-; then
        public_rpc_pending "install-caddy.sh did not finish enabling it (see the messages above)."
        return 0
    fi
    # rpc-enable exits 0 even when it could only warn about advertising (no python3 / no
    # node-info.yaml), so confirm the advertisement itself -- both URLs -- before calling
    # it done.
    local missing=""
    if ! grep -qF "https://${d}/" "$ni" 2>/dev/null; then missing="https://${d}/"; fi
    if ! grep -qF "wss://${d}/" "$ni" 2>/dev/null; then missing="${missing:+${missing} and }wss://${d}/"; fi
    if [[ -n "$missing" ]]; then
        public_rpc_pending "Caddy serves ${d}, but ${ni} does not advertise ${missing} yet (see the messages above)."
        return 0
    fi
    PUBLIC_RPC_STATE="enabled"
    print_ok "Public RPC enabled: https://${d}/ + wss://${d}/, advertised in node-info.yaml (worker.rpc)."
    if json_mode; then
        json_event log "public RPC enabled: https://${d}/ + wss://${d}/, advertised in node-info.yaml (worker.rpc)"
    fi
    print_info "Caddy obtains the TLS certificate for ${d} when it loads the config; issuance can take a minute."
    return 0
}

# prompt_alerts -- interactive setup, every network: offer private alerts, a heartbeat
# this host pushes to a monitor the operator owns (setup-alerts.sh). Yes records
# ENABLE_ALERTS=pending, no records false; step_alerts asks for the URLs once the node
# runs. Asks nothing under TN_ASSUME_YES, without setup-alerts.sh beside this script, or
# when private alerts are already on.
prompt_alerts() {
    [[ "${TN_ASSUME_YES:-false}" == "true" ]] && return 0
    [[ -f "${SCRIPT_DIR}/setup-alerts.sh" ]] || return 0
    [[ "$ENABLE_ALERTS" == "true" ]] && return 0
    print_header "Private alerts (optional)"
    print_info "A timer on this host pushes a heartbeat to a monitor you own, through an Uptime Kuma push URL, a healthchecks.io ping URL or a JSON webhook."
    print_info "Each heartbeat says up or down with the reason (node mode, block and epoch); a webhook also gets this host's label and the network. Nothing else is sent."
    print_info "No port opens on this host, and the Telcoin Association is not involved."
    print_info "Setup asks for the monitor URLs once the node is running."
    if confirm "Set up private alerts once the node is running?"; then
        ENABLE_ALERTS="pending"
    else
        ENABLE_ALERTS="false"
    fi
    return 0
}

# step_alerts -- interactive setup, after the add-ons: when prompt_alerts recorded pending
# and the node runs, run setup-alerts.sh --enable, which asks for the URLs, sends a test
# heartbeat and takes the update lock itself (setup has released it). A node that is not
# running, or an enable that did not finish, leaves private alerts pending with the
# command that finishes them. It never stops or restarts the node.
step_alerts() {
    local rc=0
    json_mode && return 0
    [[ "$ENABLE_ALERTS" == "pending" ]] || return 0
    print_header "Private alerts"
    if [[ ! -f "${SCRIPT_DIR}/setup-alerts.sh" ]]; then
        print_warn "setup-alerts.sh is missing (${SCRIPT_DIR}/setup-alerts.sh), so private alerts stay pending. Restore it with update-scripts.sh, then run: sudo bash setup-alerts.sh"
        return 0
    fi
    if ! systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        print_warn "The node is not running yet, so private alerts stay pending. Once it runs: sudo bash setup-alerts.sh"
        return 0
    fi
    bash "${SCRIPT_DIR}/setup-alerts.sh" --enable 3>&- || rc=$?
    if [[ $rc -eq 0 ]]; then
        ENABLE_ALERTS="true"
        print_ok "Private alerts are on."
    else
        print_warn "Private alerts were not set up (setup-alerts.sh exit ${rc}, see above); they stay pending. To finish: sudo bash setup-alerts.sh"
    fi
    return 0
}

# step_host_baseline -- --host-baseline: install auditd and aide, the node's audit
# rules and its AIDE baseline (tn_host_baseline_install) under the update lock. It
# runs after public RPC and the add-ons, which write into /etc/telcoin too, so the
# baseline holds their files. A failure is a warning and setup goes on: the node is
# already installed. Sets HOST_BASELINE_STATE.
step_host_baseline() {
    [[ "$HOST_BASELINE" == "true" ]] || return 0
    print_header "Host baseline -- auditd watches and an AIDE baseline"
    if json_mode; then
        json_event step "Installing the host baseline (auditd and AIDE)"
    fi
    setup_take_lock
    if tn_host_baseline_install setup_progress; then
        HOST_BASELINE_STATE=installed
        print_ok "Host baseline in place (HOST_BASELINE=true in .node-meta)."
    else
        HOST_BASELINE_STATE=failed
        setup_warn "The host baseline was not made (see above); the node runs without it. Try again with: sudo ./setup-node.sh --host-baseline"
    fi
    setup_release_lock
    return 0
}

# setup_host_baseline_only -- setup-node.sh --host-baseline on a host whose node is
# already installed: make the host baseline (again) and change nothing else. rc of
# tn_host_baseline_install.
setup_host_baseline_only() {
    local rc=0
    check_root
    print_header "Host baseline -- auditd watches and an AIDE baseline"
    print_info "A node is installed here, so --host-baseline makes the host baseline and changes nothing else. To run the whole setup again, leave --host-baseline out."
    setup_take_lock
    tn_host_baseline_install setup_progress || rc=$?
    setup_release_lock
    if [[ $rc -eq 0 ]]; then
        print_ok "Host baseline in place (HOST_BASELINE=true in .node-meta)."
    else
        print_error "The host baseline was not made (see above). Nothing else on this host was changed."
    fi
    return "$rc"
}

step_final_summary() {
    # The P2P ports node-info.yaml advertises (keytool wrote them at keygen, one per
    # worker), or the configured ports when the file cannot be read.
    local ni="${DATA_DIR}/node-info.yaml" p2p_port ports workers="" p worker_label="P2P worker port" o b
    p2p_port="$(tn_node_info_field "$ni" primary_port 2>/dev/null)" || p2p_port="$P2P_PORT"
    ports="$(tn_node_info_worker_ports "$ni" 2>/dev/null)" || ports=""
    for p in $ports; do
        workers="${workers:+${workers}, }${p}"
    done
    if [[ -z "$workers" ]]; then
        workers="$WORKER_PORT"
    elif [[ "$workers" == *,* ]]; then
        worker_label="P2P worker ports"
    fi
    # Every P2P port for the firewall reminder: "41000 and 41004", or with more workers
    # "41000, 41004 and 41008".
    local udp_all="${p2p_port}, ${workers}" udp_list
    udp_list="${udp_all%, *} and ${udp_all##*, }"
    # The node flags, when any are in use.
    local node_flags=()
    if [[ -n "$BOOTSTRAP_PEERS_SRC" ]]; then
        node_flags+=("Bootstrap peers=${BOOTSTRAP_PEERS_SRC}")
    fi
    case "${STATE_EXPORT:-off}" in
        off) ;;
        unlimited) node_flags+=("State export=every epoch, none deleted") ;;
        *) node_flags+=("State export=every epoch, newest ${STATE_EXPORT} kept") ;;
    esac
    if [[ -n "$ADMISSION_MODE" ]]; then
        node_flags+=("Admission=${ADMISSION_MODE}")
    fi
    # The trusted nodes map setup_trusted_nodes_merge installed, and where its entries
    # came from; none when the node trusts no node. A run with no admission mode merges
    # nothing and says nothing.
    case "$SETUP_TRUSTED_MAP" in
        "") ;;
        none) node_flags+=("Trusted nodes=none") ;;
        *)
            read -r o p b <<<"$SETUP_TRUSTED_COUNTS"
            node_flags+=("Trusted nodes=${SETUP_TRUSTED_MAP} (${o} yours, ${p} published, ${b} bootstrap servers)")
            ;;
    esac

    print_summary "Node Setup Complete" \
        "Network=${NETWORK} (Chain ID: ${CHAIN_ID})" \
        "Role=decided on-chain (full node until you stake + activate)" \
        "Binary=${BINARY_PATH}" \
        "Data directory=${DATA_DIR}" \
        "Config directory=${CONFIG_DIR}" \
        "Log directory=${LOG_DIR}" \
        "P2P primary port=${p2p_port}" \
        "${worker_label}=${workers}" \
        "RPC port=${RPC_PORT}" \
        "Metrics port=${METRICS_PORT}" \
        "Systemd service=${SERVICE_NAME}" \
        "Explorer=${EXPLORER_URL}" \
        ${node_flags[@]+"${node_flags[@]}"}

    if [[ "$PASSPHRASE_METHOD" == "credential" ]]; then
        print_info "BLS passphrase kept as an encrypted systemd credential (${CONFIG_DIR}/bls-passphrase.cred, ${CREDENTIAL_KEY:-host})."
    else
        print_info "BLS passphrase kept in the root-only file ${CONFIG_DIR}/bls-passphrase (systemd LoadCredential)."
    fi

    # Public RPC (only when a domain was chosen): the endpoints, and either the enabled +
    # advertised state or the one command that finishes the job. A node whose public RPC
    # is its worker gateway's gets what node-info.yaml advertises for the gateway instead:
    # no Caddy site, no wss, no rpc-enable.
    local gw_http="" own_site=false
    # A mainnet node that is not a validator kept the gateway's record over its
    # --rpc-domain (public_rpc_gateway_note): it is shown the way to its own site here.
    if [[ "$NETWORK" == "mainnet" && "$RPC_VIA_GATEWAY" != "true" && -n "$PUBLIC_RPC_DOMAIN" ]]; then
        own_site=true
    fi
    if setup_rpc_via_gateway; then
        gw_http="$(tn_node_info_rpc "$ni" 2>/dev/null)" || gw_http=""
        gw_http="${gw_http%% *}"
        echo ""
        echo "  Public RPC (served by your worker gateway, not by this host):"
        if setup_rpc_gateway_owned && [[ -n "$gw_http" && "$gw_http" != "none" ]]; then
            echo "    ${gw_http}"
            print_ok "Advertised in node-info.yaml (worker 0, no WebSocket URL) for your worker gateway (RPC_ADVERTISED_VIA=gateway in .node-meta)."
            print_info "It answers once its A record points at the gateway's static public IP and the gateway runs with --domain for it (OPERATOR.md 4.15)."
        elif [[ "$own_site" != "true" ]]; then
            print_warn "node-info.yaml advertises no RPC URL for your worker gateway yet. To advertise its name, run:"
            echo "    $(setup_rpc_advertise_cmd "${PUBLIC_RPC_DOMAIN:-<name>}")"
        fi
        if [[ "$own_site" == "true" && "$gw_http" != "https://${PUBLIC_RPC_DOMAIN}/" ]]; then
            print_info "To serve https://${PUBLIC_RPC_DOMAIN}/ from this host instead, run:"
            echo "    $(setup_rpc_unadvertise_cmd)"
            echo "    $(public_rpc_cmd rpc-enable)"
        fi
    elif [[ -n "$PUBLIC_RPC_DOMAIN" ]]; then
        echo ""
        echo "  Public RPC endpoints:"
        echo "    https://${PUBLIC_RPC_DOMAIN}/"
        echo "    wss://${PUBLIC_RPC_DOMAIN}/"
        if [[ "$PUBLIC_RPC_STATE" == "enabled" ]]; then
            print_ok "Enabled via Caddy and advertised in node-info.yaml (worker.rpc)."
        else
            print_warn "Not enabled yet: ${PUBLIC_RPC_REASON:-setup did not reach the public RPC step.}"
            print_info "Once that is fixed (usually: the A record points at this server), run:"
            echo "    $(public_rpc_cmd rpc-enable)"
            print_info "To check DNS first (no changes made):"
            echo "    $(public_rpc_cmd rpc-check-dns)"
            if [[ -z "$RPC_INBOUND_IP" ]]; then
                print_info "Behind NAT or on a multi-IP server? Add --public-ip <inbound-ip>."
            fi
        fi
        print_info "Keep inbound TCP 80 + 443 open to this server (cloud firewall too): Caddy"
        print_info "uses them to obtain and renew the TLS certificate."
    fi
    # Private alerts, when they were asked for (prompt_alerts) or are already on.
    case "${ENABLE_ALERTS:-false}" in
        true)
            echo ""
            print_ok "Private alerts: on"
            ;;
        pending)
            echo ""
            print_warn "Private alerts: pending. To finish: sudo bash setup-alerts.sh"
            ;;
    esac
    echo ""
    echo "  Useful commands:"
    echo ""
    echo "  View logs:"
    echo "    journalctl -u ${SERVICE_NAME} -f"
    echo ""
    echo "  Check RPC:"
    echo "    curl -s -X POST -H 'Content-Type: application/json' \\"
    echo "      --data '{\"jsonrpc\":\"2.0\",\"method\":\"eth_chainId\",\"params\":[],\"id\":1}' \\"
    echo "      http://127.0.0.1:${RPC_PORT}"
    echo ""
    echo "  Stop / restart:"
    echo "    systemctl stop ${SERVICE_NAME}"
    echo "    systemctl restart ${SERVICE_NAME}"
    echo ""
    print_sep
    echo ""
    print_info "Your node is set up and will follow consensus as a full node."
    print_info "Make sure inbound UDP ${udp_list} are open (run firewall-setup.sh)."
    echo ""
    print_info "Becoming a validator is optional. To validate:"
    echo "  1. Get governance approval from the Telcoin Association (GSMA-approved MNOs)"
    echo "  2. Once approved and your NFT is minted, stake TEL via the ConsensusRegistry contract"
    echo "  3. After your node syncs, call activate()"
    echo "  The dashboard switches to the validator view automatically once activation is on-chain."
    echo ""
    print_info "Health check:     bash check-node.sh --address ${VALIDATOR_ADDRESS}"
    print_info "Operator runbook: ${TN_OPERATOR_GUIDE_URL}"
    print_info "Staking guide:    https://docs.telcoin.network/telcoin-network/staking/how-to-stake"
    echo ""
}

# =============================================================================
# JSON / NON-INTERACTIVE MODE  (phased, driven by the Node Manager UI)
#
# Reached only via `--json` (the interactive default is completely unaffected).
# Two phases, mirroring the UI's forced key-backup gate:
#   --json --phase=keygen   -> preflight + infrastructure + key generation only;
#                              writes NO unit and starts NOTHING. Emits the full
#                              node-info.yaml so the operator can back it up.
#   --json --phase=finalize -> write config + create service + start + verify.
#                              The install method and the docker image or binary
#                              path come from its flags or, when a flag is left
#                              out, from what keygen recorded in .node-meta.
#                              Before it writes, it checks the network keygen
#                              recorded, the keys keygen made, that the stored
#                              passphrase opens the BLS key (keytool verify, when
#                              the release has it) and, on mainnet, that an
#                              existing binary is a mainnet build. It gets the
#                              pinned chain configs, or takes --genesis-dir. It
#                              reports done only once the unit is active and its
#                              RPC answers (TN_CRED_HEALTH_SECS, default 300 s).
#
# fd handling mirrors update-node.sh: stdout -> fd3 (newline-delimited JSON),
# real stdout -> stderr. main finds --json and swaps the fds before it parses
# anything, and installs json_on_exit, so every --json run prints only JSON on
# stdout and ends with exactly one done event, however it stops. The BLS passphrase
# arrives on standard input (--passphrase-stdin) or in TN_BLS_PASSPHRASE, which the
# top of this file moves into TN_SETUP_PASS, a shell variable that is never exported.
#
# Note: on-chain validator registration (governance approval, staking,
# activate()) is intentionally NOT performed here -- the UI surfaces the
# next-step guidance the interactive summary prints.
# =============================================================================

JSON_MODE=false
JSON_PHASE=""
JSON_BUILD_REF=""
JSON_NETWORK_INPUT="testnet"
JSON_DONE_EMITTED=false
JSON_LAST_ERROR=""   # the last error event's message; json_on_exit reuses it for done
SETUP_SIGNAL=""      # TERM, INT or HUP when a signal ended the run (json_on_exit names it)
# Optional override (--genesis-dir): dir holding genesis.yaml/committee.yaml/
# parameters.yaml. ensure_chain_configs_available uses it as given (checked against
# the pins, with no git and no prompt), and step_write_config searches it first.
# Preserve any env value; default empty so `set -u` never trips and the
# ${TN_GENESIS_DIR:+...} expansion is a no-op.
TN_GENESIS_DIR="${TN_GENESIS_DIR:-}"

json_mode() { [[ "$JSON_MODE" == "true" ]]; }

json_setup_fds() {
    exec 3>&1   # fd3 = original stdout: JSON is written here
    exec 1>&2   # stdout now aliases stderr: print_*/build output is benign noise
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/ }"; s="${s//$'\t'/ }"
    printf '%s' "$s"
}

json_emit() { printf '%s\n' "$1" >&3; }
json_event() {
    if [[ "$1" == "error" ]]; then
        JSON_LAST_ERROR="${2:-}"
    fi
    json_emit "{\"event\":\"${1}\",\"msg\":\"$(json_escape "${2:-}")\"}"
}
json_done() { JSON_DONE_EMITTED=true; json_emit "$1"; }

# A JSON string for VALUE, or null when VALUE is empty.
json_str_or_null() {
    if [[ -n "${1:-}" ]]; then
        printf '"%s"' "$(json_escape "$1")"
    else
        printf 'null'
    fi
}

# Run a command, streaming each combined-output line to the UI as a JSON `log`
# event (JSON mode only) so the long, otherwise-silent steps -- the git clone and
# the 20-40 min cargo build -- show live progress instead of looking frozen. In
# interactive mode the command just runs normally. Returns the command's status.
run_streamed() {
    if json_mode; then
        "$@" 2>&1 | while IFS= read -r _line; do
            json_emit "{\"event\":\"log\",\"msg\":\"$(json_escape "$_line")\"}"
        done
        return "${PIPESTATUS[0]}"
    fi
    "$@"
}

# The EXIT trap, installed by main before it parses anything. It removes the temp files
# and directories this run has not removed yet (tn_remove_inflight_tmp, and those of
# setup_trusted_nodes_merge) and releases the update lock when this run still holds it
# (both modes). In --json mode it then sends
# {"event":"done","ok":false,...} when the run is ending without its done event, with
# the last error event's message, or a pointer to stderr when there was none.
json_on_exit() {
    local rc=$? msg
    # The cleanup must finish: no second signal interrupts it.
    trap '' TERM INT HUP
    tn_remove_inflight_tmp
    # What setup_trusted_nodes_merge has made and not removed yet: its copies of the
    # published files and the temp file it merges the map into.
    setup_merge_copies_rm 2>/dev/null || true
    [[ -z "$SETUP_MERGE_TMP" ]] || rm -f -- "$SETUP_MERGE_TMP" 2>/dev/null || true
    setup_release_lock
    if json_mode && [[ "$JSON_DONE_EMITTED" != "true" ]]; then
        if [[ -n "$SETUP_SIGNAL" ]]; then
            msg="setup stopped by SIG${SETUP_SIGNAL} (rc=${rc})${JSON_LAST_ERROR:+; the last error was: ${JSON_LAST_ERROR}}"
        else
            msg="${JSON_LAST_ERROR:-setup exited early (rc=${rc}) -- see server logs / journalctl}"
        fi
        json_done "{\"event\":\"done\",\"ok\":false,\"msg\":\"$(json_escape "$msg")\"}" 2>/dev/null || true
    fi
    return "$rc"
}

# setup_mainnet_keygen_only -- rc 0 when this run is the one mainnet path a release
# that does not offer mainnet yet still takes: --json --phase=keygen --network mainnet
# with tn_mainnet_enabled saying no and tn_mainnet_keygen_enabled saying yes. It runs
# the node binary the operator names (--install-method existing --binary-path, a
# mainnet build: check_binary_mainnet), generates the keys and the proof of
# possession for the --address it is given, skips the chain configs (none exist
# before genesis) and stops. Finalize stays refused until mainnet is enabled.
setup_mainnet_keygen_only() {
    json_mode && [[ "$JSON_PHASE" == "keygen" && "$JSON_NETWORK_INPUT" == "mainnet" ]] \
        && ! tn_mainnet_enabled && tn_mainnet_keygen_enabled
}

# setup_keys_network_check -- stop setup when the keys on this host were generated for
# mainnet and this run is for another network (tn_keys_network_ok on the NETWORK that
# step_create_infrastructure records before it makes keys). A finalize or a keygen asks
# it as soon as it runs as root, before anything on the host changes; an interactive
# install, once the network is chosen. A --json run without --network is a testnet run.
setup_keys_network_check() {
    local why="" rc=0
    why="$(tn_keys_network_ok "$NETWORK" "${CONFIG_DIR}/.node-meta" 2>&1 >/dev/null)" || rc=$?
    [[ $rc -ne 0 ]] || return 0
    if json_mode; then
        [[ "$NETWORK" != "testnet" ]] || why="${why} A --json run without --network is a testnet run."
        why="${why} Nothing on this host was changed."
    fi
    setup_fail "$why"
}

# setup_mainnet_keygen_next INFO -- what the operator does with the keys a
# setup_mainnet_keygen_only run made: send INFO (node-info.yaml), never the keys or
# the passphrase, and finalize once the mainnet release and genesis are out. On
# stderr and, in --json mode, as log events.
setup_mainnet_keygen_next() {
    local line
    for line in \
        "Send ${1} to the genesis ceremony: it is public and holds this node's public keys, its addresses, the execution address ${VALIDATOR_ADDRESS} and the proof of possession signed for it." \
        "Never send or copy anywhere ${DATA_DIR}/node-keys/ (bls.kw is the BLS private key) or the BLS passphrase. Back both up offline now: the genesis registers this identity, and losing either one loses it." \
        "Mainnet is not finalized here. Once the mainnet release and genesis are published, update these scripts to the release that enables mainnet and run setup-node.sh --json --phase=finalize on this host; it uses these keys as they are."; do
        print_info "$line"
        if json_mode; then
            json_event log "$line"
        fi
    done
    return 0
}

json_set_network() {
    case "${1:-testnet}" in
        testnet|adiri)  # network-gated: adiri is read as testnet
            NETWORK="testnet"; CHAIN_ID="$TESTNET_CHAIN_ID"; CHAIN_NAME="$TESTNET_CHAIN_NAME"
            RPC_URL="${TESTNET_RPC_URL:-}"; EXPLORER_URL="${TESTNET_EXPLORER:-}" ;;
        mainnet)
            # Refused while this release does not offer mainnet (tn_mainnet_enabled),
            # except for the key generation ahead of it (setup_mainnet_keygen_only);
            # run_json_mode calls this first, before anything touches the box.
            tn_mainnet_enabled || setup_mainnet_keygen_only \
                || setup_fail "Mainnet is not enabled in this script release (lib/common.sh TN_MAINNET_ENABLED); nothing on this host was changed."
            NETWORK="mainnet"; CHAIN_ID="$MAINNET_CHAIN_ID"; CHAIN_NAME="$MAINNET_CHAIN_NAME"
            RPC_URL="${MAINNET_RPC_URL:-}"; EXPLORER_URL="${MAINNET_EXPLORER:-}" ;;
        devnet)
            NETWORK="devnet"; CHAIN_ID="$DEVNET_CHAIN_ID"; CHAIN_NAME="$DEVNET_CHAIN_NAME"
            RPC_URL="${DEVNET_RPC_URL:-}"; EXPLORER_URL="${DEVNET_EXPLORER:-}" ;;
        *) setup_fail "unsupported network: ${1} (expected testnet, mainnet or devnet)" ;;
    esac
}

# json_refuse_installed PHASE -- a --json keygen or finalize never runs over an
# installed node (its unit exists): nothing is written, the run stops. run_json_mode
# asks before it takes the lock, and the phase asks again under the lock.
json_refuse_installed() {
    local unit="${TN_ROOT_PREFIX:-}/etc/systemd/system/${SERVICE_NAME}.service"
    if [[ -e "$unit" || -L "$unit" ]]; then
        setup_fail "A node is already installed (${unit} exists), so --phase=${1} does not run. Use edit-config.sh to change it, or remove-node.sh first."
    fi
    return 0
}

json_phase_keygen() {
    json_refuse_installed keygen
    json_event step "Running preflight checks and installing dependencies"
    step_preflight
    json_event step "Applying node configuration"
    step_config
    json_event step "Creating system infrastructure"
    step_create_infrastructure
    json_event step "Generating node keys"
    step_generate_keys

    local info="${DATA_DIR}/node-info.yaml" info_content="" done_msg="keys generated -- BACK THEM UP before finalizing" adv="" dflt=false
    # Success, and the file to send, only with the key, node-info.yaml and the stored
    # passphrase all in place.
    if [[ ! -f "${DATA_DIR}/node-keys/bls.kw" || ! -f "$info" || "$SETUP_PASS_STORED" != "true" ]]; then
        setup_fail "Keygen did not leave the key, ${info} and the stored passphrase all in place, so it does not report success. $(setup_keys_found "$DATA_DIR")"
    fi
    [[ -f "$info" ]] && info_content="$(json_escape "$(cat "$info")")"
    if setup_mainnet_keygen_only; then
        setup_mainnet_keygen_next "$info"
        done_msg="mainnet keys generated -- BACK THEM UP; send ${info} only, never the keys or the passphrase; finalize once the mainnet release and genesis are published"
    fi
    # The URL recorded for the worker gateway (setup_rpc_advertise_record), when there is
    # one; a done event without it is the one of before.
    if [[ -n "$RPC_GATEWAY_URL" ]]; then
        [[ -z "$RPC_DEFAULT_HOST" ]] || dflt=true
        adv="\"advertised_rpc\":{\"http\":\"$(json_escape "$RPC_GATEWAY_URL")\",\"via\":\"gateway\",\"default\":${dflt}},"
    fi
    json_done "{\"event\":\"done\",\"ok\":true,\"phase\":\"keygen\",\"node_type\":\"observer\",\"node_info_path\":\"$(json_escape "$info")\",\"keys_dir\":\"$(json_escape "${DATA_DIR}/node-keys")\",\"node_info\":\"${info_content}\",${adv}\"msg\":\"$(json_escape "$done_msg")\"}"
}

# finalize_same_as_keygen FLAG VALUE RECORDED -- stop when a finalize flag and the
# value keygen recorded in .node-meta are both set and differ: the keys, the image or
# binary and the data dir keygen used are the ones finalize must run.
finalize_same_as_keygen() {
    if [[ -n "$2" && -n "$3" && "$2" != "$3" ]]; then
        setup_fail "--${1} ${2} differs from ${3}, which keygen recorded in ${CONFIG_DIR}/.node-meta; finalize with the keygen value (or leave the flag out), or run keygen again. Nothing was changed."
    fi
}

# finalize_network_check -- stop a finalize whose network is not the NETWORK keygen
# recorded in .node-meta: the keys on this host were made for that network.
# run_json_mode asks it before the lock. A mainnet record against another network
# is refused first, by setup_keys_network_check. No record: nothing to compare.
finalize_network_check() {
    local meta="${CONFIG_DIR}/.node-meta" rec="" msg
    setup_meta_read rec NETWORK "$meta"
    if [[ -n "$rec" && "$rec" != "$NETWORK" ]]; then
        msg="--network ${NETWORK} differs from NETWORK=${rec}, which keygen recorded in ${meta}: the keys on this host were made for ${rec}. Finalize with --network ${rec}, or run keygen again on another host."
        [[ "$NETWORK" != "testnet" ]] || msg="${msg} A --json run without --network is a testnet run."
        setup_fail "${msg} Nothing on this host was changed."
    fi
    return 0
}

# finalize_keys_ready -- before finalize writes anything, prove that the keys keygen
# made are in DATA_DIR and that the stored passphrase opens the BLS key, with keytool
# verify of the release finalize runs, when that release has it (tn_keytool_has).
# The passphrase is read from the stored credential (systemd-creds decrypt) or the
# root-only file into TN_KEYTOOL_PASS, a plain shell variable that reaches keytool
# only on its standard input. It is cleared on every path. Only the first line of
# keytool's output is shown, and not even that when it holds the passphrase. Stops
# setup when a key file is missing, the stored passphrase cannot be read, or keytool
# verify ran and failed. Goes on with a log line or a warning when no check can be
# made.
finalize_keys_ready() {
    local f spec out first rc=0 cr=$'\r'
    local cred="${CONFIG_DIR}/bls-passphrase.cred" plain="${CONFIG_DIR}/bls-passphrase"
    for f in "${DATA_DIR}/node-keys/bls.kw" "${DATA_DIR}/node-info.yaml"; do
        if [[ -f "$f" && ! -L "$f" ]]; then
            continue
        fi
        if [[ -e "${DATA_DIR}/node-keys" ]]; then
            setup_fail "finalize needs the keys keygen made, and ${f} is missing. $(setup_keys_found "$DATA_DIR")"
        fi
        setup_fail "finalize needs the keys keygen made, and ${f} is missing: run --phase=keygen first."
    done
    # A plain shell variable (an inherited exported one is dropped first), so
    # tn_keytool accepts it.
    unset TN_KEYTOOL_PASS
    TN_KEYTOOL_PASS=""
    case "$PASSPHRASE_METHOD" in
        credential)
            TN_KEYTOOL_PASS="$(systemd-creds decrypt "--name=${TN_CRED_NAME}" "$cred" - 2>/dev/null)" || TN_KEYTOOL_PASS=""
            if [[ -z "$TN_KEYTOOL_PASS" ]]; then
                unset TN_KEYTOOL_PASS
                setup_fail "The stored passphrase credential ${cred} does not decrypt on this host, so the node could not read its key: a credential bound to TPM PCRs stops opening after a firmware or kernel update, and a credential restored from another host never opens here. Store the passphrase again (OPERATOR.md section 2.12 shows the systemd-creds encrypt command) and run finalize again. Nothing was written."
            fi
            ;;
        stdin)
            if ! _tn_cred_plain_ok "$plain" || ! _tn_passfile_trim_safe "$plain"; then
                unset TN_KEYTOOL_PASS
                setup_fail "The stored passphrase file ${plain} must be a root-owned regular file of one line with no whitespace at its end, so the node could not read its key. Store the passphrase again and run finalize again. Nothing was written."
            fi
            IFS= read -r TN_KEYTOOL_PASS < "$plain" || true
            TN_KEYTOOL_PASS="${TN_KEYTOOL_PASS%"$cr"}"
            ;;
        *)
            unset TN_KEYTOOL_PASS
            setup_fail "No stored BLS passphrase recorded in ${CONFIG_DIR}/.node-meta (PASSPHRASE_METHOD): run --phase=keygen first."
            ;;
    esac
    # What keygen ran: the image, or the binary. A release or source install whose
    # keygen predates the BINARY_PATH record runs INSTALL_DIR/telcoin-network, as
    # step_create_service derives it.
    spec="$(node_runner_spec)"
    if [[ "$spec" == "binary:" ]]; then
        spec="binary:${INSTALL_DIR}/telcoin-network"
    fi
    tn_keytool_has "$spec" verify || rc=$?
    case "$rc" in
        0) ;;
        1)
            unset TN_KEYTOOL_PASS
            setup_progress log "keytool verify is not in this release; the stored passphrase is not checked against the key before the start."
            return 0
            ;;
        *)
            unset TN_KEYTOOL_PASS
            setup_progress warn "Could not run the node binary of ${spec} to see whether it has keytool verify; the stored passphrase is not checked against the key before the start."
            return 0
            ;;
    esac
    rc=0
    out="$(tn_keytool "$spec" "$DATA_DIR" verify 2>&1)" || rc=$?
    # Only the first line of keytool's output is ever shown, and not even that
    # when it holds the passphrase.
    first="$(printf '%s\n' "$out" | awk 'NF { print; exit }')"
    [[ "$first" != *"$TN_KEYTOOL_PASS"* ]] || first=""
    out=""
    unset TN_KEYTOOL_PASS
    case "$rc" in
        0)
            setup_progress log "keytool verify: the stored passphrase opens the BLS key in ${DATA_DIR}"
            ;;
        4|125|126|127)
            # tn_keytool or docker could not start it.
            setup_fail "keytool verify could not run (exit ${rc}${first:+: ${first}}); nothing was written."
            ;;
        *)
            setup_fail "The stored passphrase does not open the BLS key in ${DATA_DIR} (keytool verify, exit ${rc}). The key and the stored passphrase drifted apart since keygen (a restored backup, a re-stored passphrase). Nothing was written."
            ;;
    esac
    return 0
}

# finalize_chain_configs -- get the pinned chain configs of NETWORK before
# step_write_config looks for them, as keygen does in step_create_infrastructure: a
# keygen ahead of genesis has none. With --genesis-dir nothing is fetched
# (step_write_config checks that directory against the pins). A network without a
# pinned tag (devnet) is searched for as before. It runs under the lock with
# TN_ASSUME_YES=true, so the clone asks nothing.
finalize_chain_configs() {
    local tag="" cc_rc=0 alt
    if [[ -n "$TN_GENESIS_DIR" ]]; then
        setup_progress info "Chain configs come from --genesis-dir ${TN_GENESIS_DIR}; nothing is fetched."
        return 0
    fi
    tag="$(tn_chain_configs_tag "$NETWORK")"
    [[ -n "$tag" ]] || return 0
    json_event step "Getting the ${NETWORK} chain configs at ${tag}"
    ensure_chain_configs_available "$NETWORK" setup_progress || cc_rc=$?
    alt="Finalize can also take --genesis-dir <dir>, a directory that holds genesis.yaml, committee.yaml and parameters.yaml at ${tag}."
    case "$cc_rc" in
        0) ;;
        1) setup_fail "The ${NETWORK} chain configs were refused (see above); nothing was copied. ${alt}" ;;
        *) setup_fail "Could not get the ${NETWORK} chain configs (see above). ${alt}" ;;
    esac
    return 0
}

# setup_confirm_started SVC URL -- rc 0 once SVC is active and its RPC at URL
# answers eth_chainId: the node read its key. It asks every 3 s for up to
# TN_CRED_HEALTH_SECS (default 300). rc 1 at once when the unit is no longer active,
# or when the limit passes with no answer; SETUP_START_WHY says which.
SETUP_START_WHY=""
setup_confirm_started() {
    local svc="$1" url="$2" limit waited=0
    SETUP_START_WHY=""
    limit="${TN_CRED_HEALTH_SECS:-300}"
    [[ "$limit" =~ ^[0-9]{1,4}$ ]] || limit=300
    while :; do
        if ! systemctl is-active --quiet "$svc" 2>/dev/null; then
            SETUP_START_WHY="stopped"
            return 1
        fi
        if tn_rpc_call "$url" eth_chainId '[]' 5 >/dev/null 2>&1; then
            setup_progress log "${svc} is running and answering RPC: it read its key."
            return 0
        fi
        (( waited < limit )) || break
        sleep 3
        waited=$(( waited + 3 ))
    done
    SETUP_START_WHY="no RPC within ${limit} s"
    return 1
}

# Finalize is a new process. The install method, the data dir and the docker image or
# binary come from its flags or, for any the flags leave out, from what keygen recorded
# in .node-meta; a flag that differs from the recorded value stops it. --data-dir is
# compared only when it is not the default, which is what an absent flag leaves.
# Stops when the node would have nothing to run, before anything is written. The
# docker image meets the rules keygen's preflight applied before any container of
# it starts: a repository a new pull for the network takes (tn_docker_pull_repo_ok)
# and a binary built for the network (tn_docker_image_network_ok, on the image
# keygen pulled; it never pulls). A --release-tag, or a --docker-image that names
# another image than the recorded one, replaces it (finalize_docker_override), so a
# recorded image that fails those rules can be corrected without a new keygen; the
# refusals say which of the two flags does that on the network
# (_finalize_image_way_out). An existing binary on mainnet also gets
# check_binary_mainnet: it must be a mainnet build. A recorded PASSPHRASE_METHOD=stdin
# is refused on a network other than testnet and devnet: the plaintext passphrase
# file is not taken there.
finalize_install_inputs() {
    local meta="${CONFIG_DIR}/.node-meta" rec="" repo way
    # The passphrase form keygen recorded wins over a flag: the stored file is that one.
    local pm=""
    setup_meta_read pm PASSPHRASE_METHOD "$meta"
    [[ "$pm" == "loadcredential" ]] && pm=stdin
    PASSPHRASE_METHOD="${pm:-$PASSPHRASE_METHOD}"
    if [[ "$PASSPHRASE_METHOD" == "stdin" && "$NETWORK" != "testnet" && "$NETWORK" != "devnet" ]]; then
        setup_fail "PASSPHRASE_METHOD=stdin is recorded in ${meta}, and a plaintext passphrase file is not taken on ${NETWORK}: the passphrase is kept only as an encrypted credential there. Store it as one (OPERATOR.md section 2.12 shows the systemd-creds encrypt command and the .node-meta lines), then run finalize again. Nothing was changed."
    fi
    local why=""
    case "$PASSPHRASE_METHOD" in
        credential) [[ -f "${CONFIG_DIR}/bls-passphrase.cred" ]] || why="PASSPHRASE_METHOD=credential but ${CONFIG_DIR}/bls-passphrase.cred is missing" ;;
        stdin) [[ -f "${CONFIG_DIR}/bls-passphrase" ]] || why="PASSPHRASE_METHOD=stdin but ${CONFIG_DIR}/bls-passphrase is missing" ;;
        *) why="No stored BLS passphrase recorded in ${meta} (PASSPHRASE_METHOD)" ;;
    esac
    # Over keys an earlier keygen left, say what it left and the way out
    # (setup_keys_found): another keygen would refuse them.
    if [[ -n "$why" ]]; then
        setup_meta_read rec DATA_DIR "$meta"
        rec="${rec:-$DATA_DIR}"
        if [[ -e "${rec}/node-keys" ]]; then
            setup_fail "${why}. $(setup_keys_found "$rec")"
        fi
        setup_fail "${why}: run --phase=keygen first."
    fi
    setup_meta_read rec INSTALL_METHOD "$meta"
    finalize_same_as_keygen install-method "$INSTALL_METHOD" "$rec"
    INSTALL_METHOD="${INSTALL_METHOD:-$rec}"
    setup_meta_read rec DATA_DIR "$meta"
    if [[ "$DATA_DIR" != "$DEFAULT_DATA_DIR" ]]; then
        finalize_same_as_keygen data-dir "$DATA_DIR" "$rec"
    fi
    DATA_DIR="${rec:-$DATA_DIR}"
    if ! validate_setup_path "$DATA_DIR"; then
        setup_fail "DATA_DIR=${DATA_DIR} in ${meta} is not an absolute path of letters, digits and . _ / - only."
    fi
    # Values read back from .node-meta get the checks the flags got: the image and the
    # binary path go into the root-run start wrapper.
    case "$INSTALL_METHOD" in
        ""|source|docker|existing|release) ;;
        *) setup_fail "INSTALL_METHOD=${INSTALL_METHOD} in ${meta} is not source, release, docker or existing." ;;
    esac
    if [[ "$INSTALL_METHOD" == "docker" ]]; then
        setup_meta_read rec DOCKER_IMAGE "$meta"
        repo="$(tn_docker_repo_for "$NETWORK")" \
            || setup_fail "No ${NETWORK} image repository is set (see above), so a Docker install is refused on ${NETWORK}."
        # --release-tag names the release whose image runs (never given together
        # with --docker-image: json_check_install_flags refuses that).
        if [[ -n "$RELEASE_TAG" ]]; then
            finalize_docker_override "$rec" --release-tag "$RELEASE_TAG"
            return 0
        fi
        if [[ -n "$DOCKER_IMAGE" && "$DOCKER_IMAGE" != "$rec" ]]; then
            finalize_docker_override "$rec" --docker-image "$DOCKER_IMAGE"
            return 0
        fi
        DOCKER_IMAGE="$rec"
        if [[ -z "$DOCKER_IMAGE" ]]; then
            setup_fail "No docker image to run: pass --docker-image, or run --phase=keygen first (it records the image in ${meta})."
        fi
        if ! validate_docker_image "$DOCKER_IMAGE"; then
            setup_fail "DOCKER_IMAGE=${DOCKER_IMAGE} in ${meta} is not an image reference such as $(_setup_image_example); pass --docker-image."
        fi
        way="$(_finalize_image_way_out "$repo")"
        if ! tn_docker_pull_repo_ok "$NETWORK" "${DOCKER_IMAGE%%@*}"; then
            setup_fail "Refusing the image ${DOCKER_IMAGE}: setup runs only ${repo}@sha256:<digest>. No container was started; to replace it, ${way}."
        fi
        if ! tn_docker_image_network_ok "$NETWORK" "$DOCKER_IMAGE" setup_progress; then
            setup_fail "Refusing the image ${DOCKER_IMAGE}: it is not a ${NETWORK} image (see above). No container was started; to replace it, ${way}."
        fi
        return 0
    fi
    setup_meta_read rec BINARY_PATH "$meta"
    finalize_same_as_keygen binary-path "$BINARY_PATH" "$rec"
    BINARY_PATH="${BINARY_PATH:-$rec}"
    if [[ -n "$BINARY_PATH" ]] && ! validate_setup_path "$BINARY_PATH"; then
        setup_fail "BINARY_PATH=${BINARY_PATH} in ${meta} may hold only letters, digits and . _ / -, because the start wrapper runs it; pass --binary-path."
    fi
    if [[ "$INSTALL_METHOD" == "existing" ]]; then
        if [[ -z "$BINARY_PATH" ]]; then
            setup_fail "No node binary to run: pass --binary-path PATH, or run --phase=keygen first (it records the binary in ${meta})."
        fi
        check_binary_path
        if [[ "$NETWORK" == "mainnet" ]]; then
            check_binary_mainnet
        fi
    fi
    return 0
}

# _finalize_image_way_out REPO -- the advice that ends a finalize refusal of the
# recorded image: the finalize flags that replace it on NETWORK. Mainnet takes a new
# image by release tag only (a digest alone passes only for a release this node
# recorded), devnet by digest only (it has no signed releases), testnet by either.
_finalize_image_way_out() {
    case "$NETWORK" in
        mainnet) printf 'run finalize again with --release-tag <tag> (a mainnet release, such as %s)' "$(_setup_tag_example)" ;;
        devnet) printf 'run finalize again with --docker-image %s@sha256:<digest> (a devnet image)' "$1" ;;
        *) printf 'run finalize again with --docker-image %s@sha256:<digest> or --release-tag <tag> (a %s image or release)' "$1" "$NETWORK" ;;
    esac
}

# finalize_docker_override RECORDED FLAG REF -- finalize's --release-tag REF (FLAG),
# or its --docker-image REF naming another image than RECORDED (the one keygen wrote
# to .node-meta), replaces RECORDED: REF goes through keygen's preflight
# (tn_docker_resolve_ref: the pull rule, a release tag resolved to the digest its
# signed release names, and on mainnet the digest rule; for a digest given alone
# its release, as keygen looks it up; the oldest supported release; the pull by
# digest and its digest check; the build-feature check), then the image is recorded
# in .node-meta, so the config, the unit and the container use it: RELEASE_TAG
# removed, DOCKER_IMAGE and DOCKER_IMAGE_DIGEST written, then RELEASE_TAG written
# when a release names the image. A refusal at any step stops before .node-meta is
# written.
finalize_docker_override() {
    local rec="${1:-}" flag="${2:-}" ref="${3:-}" meta="${CONFIG_DIR}/.node-meta" what out img tag
    what="the image ${ref}"
    [[ "$flag" != "--release-tag" ]] || what="the image of release ${ref}"
    setup_progress step "Replacing the recorded image ${rec:-(none)} with ${what}"
    out="$(tn_docker_resolve_ref "$NETWORK" "$ref" setup_progress)" \
        || setup_fail "Refusing ${what} given with ${flag} (see above). No container was started and .node-meta was not changed."
    img="${out%% *}"
    tag="${out#* }"
    # A digest given alone: the release it belongs to, looked up as keygen's
    # preflight does (.node-meta's record, else the registry's release tags), so
    # the oldest supported release holds for it and RELEASE_TAG names it.
    if [[ -z "$tag" ]]; then
        tag="$(tn_docker_release_tag_for "$NETWORK" "$img" 2>/dev/null)" || tag=""
        [[ -z "$tag" ]] || setup_progress info "The registry names ${img} as the image of release ${tag}."
    fi
    check_release_floor "${tag:-$img}"
    print_step "Pulling Docker image: ${img}..."
    if ! docker pull "$img" 9>&-; then
        setup_fail "Failed to pull Docker image: ${img}. No container was started and .node-meta was not changed."
    fi
    if ! tn_docker_holds_digest "$img"; then
        setup_fail "Docker does not hold ${img} under that digest after the pull (digest mismatch); the image was not used and .node-meta was not changed."
    fi
    if ! tn_docker_image_network_ok "$NETWORK" "$img" setup_progress; then
        setup_fail "Refusing the image ${img}: it is not a ${NETWORK} image (see above). No container was started and .node-meta was not changed."
    fi
    DOCKER_IMAGE="$img"
    RELEASE_TAG="$tag"
    # The old release goes first and the new one last: a run stopped between these
    # writes leaves the new digest with no release (unknown), never with the
    # release of the image it replaces.
    meta_unset RELEASE_TAG "$meta" || setup_fail "Could not remove RELEASE_TAG from ${meta}."
    write_node_meta "DOCKER_IMAGE=${img}" "DOCKER_IMAGE_DIGEST=${img##*@}"
    [[ -z "$tag" ]] || write_node_meta "RELEASE_TAG=${tag}"
    setup_progress info "Recorded ${img} in ${meta}; finalize runs it."
    return 0
}

json_phase_finalize() {
    local v hb=false
    json_refuse_installed finalize
    # The node binds to these; an empty one would start a node with no listener.
    for v in "$PRIMARY_LISTENER_MULTIADDR" "$WORKER_LISTENER_MULTIADDR"; do
        if [[ -z "$v" ]] || ! validate_multiaddr "$v"; then
            setup_fail "finalize needs --listener-primary and --listener-worker, each a /ip4/<addr>/udp/<port>/quic-v1 (or /ip6/...) multiaddr; got '${v}'."
        fi
    done
    finalize_node_extra_flags
    # The admission mode is final now (read back from .node-meta when no flag gave it).
    setup_rpc_gateway_posture
    # Last before the config: a finalize image override (finalize_docker_override)
    # pulls and rewrites .node-meta, so every other input check refuses first and
    # leaves .node-meta as keygen wrote it.
    finalize_install_inputs
    # The keys and the stored passphrase keygen left must open the key before
    # anything is written; then the pinned chain configs.
    finalize_keys_ready
    finalize_chain_configs
    json_event step "Writing configuration"
    step_write_config
    json_event step "Creating service and starting node"
    step_create_service
    # install-caddy.sh (step_public_rpc) takes the lock itself.
    setup_release_lock
    if [[ -n "$PUBLIC_RPC_DOMAIN" ]]; then
        # The worker gateway's RPC enables nothing here; step_public_rpc says so.
        if ! setup_rpc_via_gateway; then
            json_event step "Enabling public RPC for ${PUBLIC_RPC_DOMAIN}"
        fi
        step_public_rpc
    fi
    step_host_baseline
    if [[ "$HOST_BASELINE_STATE" == "installed" ]]; then
        hb=true
    fi
    json_done "{\"event\":\"done\",\"ok\":true,\"phase\":\"finalize\",\"node_type\":\"observer\",\"service\":\"${SERVICE_NAME}\",\"rpc_port\":\"${RPC_PORT}\",\"operator_guide\":\"$(json_escape "$TN_OPERATOR_GUIDE_URL")\",\"public_rpc\":$(public_rpc_json),\"host_baseline\":${hb},\"msg\":\"${SERVICE_NAME} finalized and started -- following consensus as a full node; staking to validate is optional (see docs)\"}"
}

# The public RPC this run set up, as finalize's done event carries it: "enabled" is
# true only when step_public_rpc finished the enable (Caddy serves the domain and
# node-info.yaml advertises it); domain, http and ws are the configured values
# (.node-meta PUBLIC_RPC_DOMAIN, PUBLIC_RPC_URL, PUBLIC_WS_URL), null when unset.
public_rpc_json() {
    local enabled=false
    if [[ "$PUBLIC_RPC_STATE" == "enabled" ]]; then
        enabled=true
    fi
    printf '{"enabled":%s,"domain":%s,"http":%s,"ws":%s}' "$enabled" \
        "$(json_str_or_null "$PUBLIC_RPC_DOMAIN")" \
        "$(json_str_or_null "$PUBLIC_RPC_URL")" \
        "$(json_str_or_null "$PUBLIC_WS_URL")"
}

# The install inputs, checked before check_root so a bad one stops the run before it
# touches the box: the install method (keygen needs one; finalize can read keygen's
# back from .node-meta), --build-ref (keygen of a source install needs one) and
# --docker-image, both held to the network's oldest supported release.
json_check_install_flags() {
    case "$INSTALL_METHOD" in
        ""|source|release|docker|existing) ;;
        *) setup_fail "unknown --install-method ${INSTALL_METHOD} (expected source, release, docker or existing)" ;;
    esac
    # Mainnet keys ahead of mainnet (setup_mainnet_keygen_only): no mainnet release,
    # image or source tag can be verified before genesis, so the node binary is the
    # operator's own, named by path, and a mainnet build (check_binary_mainnet, which
    # run_json_mode calls once every other input passed).
    if setup_mainnet_keygen_only; then
        local why="--install-method ${INSTALL_METHOD} cannot install a mainnet node yet"
        case "$INSTALL_METHOD" in
            "") why="--install-method is missing" ;;
            existing) why="--install-method existing needs --binary-path PATH here" ;;
        esac
        if [[ "$INSTALL_METHOD" != "existing" || -z "$BINARY_PATH" ]]; then
            setup_fail "${why}: before genesis no mainnet release, image or source tag can be verified. Generate the mainnet keys with --phase=keygen --install-method existing --binary-path <a telcoin-network binary built with no build features>; the rest of a mainnet install waits for the script release that enables mainnet (lib/common.sh TN_MAINNET_ENABLED). Nothing on this host was changed."
        fi
    fi
    if [[ "$JSON_PHASE" == "keygen" && -z "$INSTALL_METHOD" ]]; then
        setup_fail "--install-method is missing (expected source, release, docker or existing)"
    fi
    # Devnet has no signed releases, so nothing there is installed from a release
    # tag: --release-tag is refused outright, and so are the source and release
    # installs that need one. A devnet node runs its image by digest (--docker-image
    # <repository>@sha256:<digest>) or an existing binary. All refused here, before
    # anything touches the box (Docker's apt repository included).
    if [[ "$NETWORK" == "devnet" ]]; then
        if [[ -n "$RELEASE_TAG" ]]; then
            setup_fail "--release-tag ${RELEASE_TAG} is refused on devnet: devnet has no signed releases. Run the devnet image by digest instead: --install-method docker --docker-image $(_setup_image_example). Nothing on this host was changed."
        fi
        if [[ "$JSON_PHASE" == "keygen" ]] && [[ "$INSTALL_METHOD" == "source" || "$INSTALL_METHOD" == "release" ]]; then
            setup_fail "--install-method ${INSTALL_METHOD} is refused on devnet: it needs a signed release, and devnet has none. Use --install-method docker --docker-image $(_setup_image_example), or --install-method existing. Nothing on this host was changed."
        fi
        if [[ "$JSON_PHASE" == "keygen" && "$INSTALL_METHOD" == "docker" && -z "$DOCKER_IMAGE" ]]; then
            setup_fail "A devnet Docker install needs --docker-image $(_setup_image_example): devnet has no signed release to take the newest image from. Nothing on this host was changed."
        fi
    fi
    if [[ "$JSON_PHASE" == "keygen" && -z "$RELEASE_TAG" ]] && [[ "$INSTALL_METHOD" == "source" || "$INSTALL_METHOD" == "release" ]]; then
        setup_fail "No --release-tag (or --build-ref) supplied for a ${INSTALL_METHOD} install."
    fi
    # Source builds and release installs take a release tag of the network only: no
    # branch, no commit id (tn_release_tag_ok).
    if [[ -n "$RELEASE_TAG" ]]; then
        if ! tn_release_tag_ok "$NETWORK" "$RELEASE_TAG"; then
            setup_fail "${RELEASE_TAG} is not a ${NETWORK} release tag ($(tn_release_tag_grammar)); branches and commit ids are refused."
        fi
        check_release_floor "$RELEASE_TAG"
    fi
    # Docker on a network with no image repository, or on mainnet before a mainnet
    # release can be verified, is refused here, before anything touches the box.
    if [[ "$INSTALL_METHOD" == "docker" ]] && ! tn_docker_network_ok "$NETWORK"; then
        setup_fail "A Docker install is refused on ${NETWORK} (see above); nothing on this host was changed."
    fi
    if [[ -n "$DOCKER_IMAGE" ]]; then
        if [[ -n "$RELEASE_TAG" ]]; then
            setup_fail "Give --docker-image or --release-tag, not both."
        fi
        if ! validate_docker_image "$DOCKER_IMAGE" "$NETWORK" \
            || ! tn_docker_pull_repo_ok "$NETWORK" "${DOCKER_IMAGE%%@*}"; then
            if [[ "$NETWORK" == "devnet" ]]; then
                setup_fail "invalid --docker-image ${DOCKER_IMAGE} -- give a devnet image by digest (<repository>@sha256:<digest>, the repository one of: $(tn_docker_pull_repos_for devnet 2>/dev/null)), such as $(_setup_image_example)"
            fi
            setup_fail "invalid --docker-image ${DOCKER_IMAGE} -- give this network's image by digest (<repository>@sha256:<digest>), such as $(_setup_image_example), or its release tag with --release-tag"
        fi
    fi
    return 0
}

# check_root for a --json run, which must say why it stops: check_root exits 1 with
# only an [ERROR] line on stderr, which would leave the UI a bare "setup exited early".
# So ask it in a subshell first, and when it says no (exit 1), send the reason as an
# error event before the done, as edit-config's edit_require_root does. Then the real
# check_root.
json_require_root() {
    local rc=0
    (check_root) >/dev/null 2>&1 || rc=$?
    if [[ "$rc" -eq 1 ]]; then
        setup_fail "setup-node.sh must run as root"
    fi
    check_root
}

# What a keygen needs and would otherwise find missing only in step_generate_keys, after
# the preflight (for a source install, a 20-40 minute build): the execution address, the
# four multiaddrs and the BLS passphrase (TN_SETUP_PASS, from --passphrase-stdin or
# TN_BLS_PASSPHRASE), which must pass tn_passphrase_ok for the network. The form of the
# others is checked in init_node_inputs; step_generate_keys keeps its own checks as a
# safety net. Finalize needs none of them. --passphrase-method stdin is refused on a
# network other than testnet and devnet in both phases.
json_check_keygen_inputs() {
    local pair flag var
    if [[ "$PASSPHRASE_METHOD" == "stdin" && "$NETWORK" != "testnet" && "$NETWORK" != "devnet" ]]; then
        setup_fail "--passphrase-method stdin is not taken on ${NETWORK}: the passphrase is kept only as an encrypted credential there."
    fi
    [[ "$JSON_PHASE" == "keygen" ]] || return 0
    if [[ -z "$VALIDATOR_ADDRESS" ]]; then
        setup_fail "--address is missing: keygen needs the node's execution address (0x followed by 40 hex digits)."
    fi
    if [[ "$VALIDATOR_ADDRESS" =~ ^0[xX]0{40}$ ]]; then
        setup_fail "--address is the zero address: the proof of possession is signed over the node's execution address, which receives its rewards; give that address."
    fi
    for pair in --external-primary:PRIMARY_MULTIADDR --external-worker:WORKER_MULTIADDR \
                --listener-primary:PRIMARY_LISTENER_MULTIADDR --listener-worker:WORKER_LISTENER_MULTIADDR; do
        flag="${pair%%:*}"
        var="${pair#*:}"
        if [[ -z "${!var}" ]]; then
            setup_fail "${flag} is missing: keygen needs all four multiaddrs (--external-primary, --external-worker, --listener-primary, --listener-worker)."
        fi
    done
    if [[ -z "$TN_SETUP_PASS" ]]; then
        setup_fail "No BLS key passphrase: keygen takes it on standard input with --passphrase-stdin, or from TN_BLS_PASSPHRASE."
    fi
    if ! tn_passphrase_ok "$TN_SETUP_PASS" "$NETWORK"; then
        setup_fail "$(setup_passphrase_rule "$NETWORK")"
    fi
    return 0
}

# Every input is checked before check_root, so a bad phase, network or release ref, or
# a keygen input left out, stops the run before it touches the box.
run_json_mode() {
    case "$JSON_PHASE" in
        keygen|finalize) ;;
        *) setup_fail "unknown or missing --phase (expected keygen|finalize)" ;;
    esac
    json_set_network "$JSON_NETWORK_INPUT"
    json_check_install_flags
    json_check_keygen_inputs
    # The operator's own binary runs (--version) only once every other input passed,
    # and only after its ownership and mode check.
    if setup_mainnet_keygen_only; then
        check_binary_mainnet
    fi
    json_require_root
    setup_keys_network_check
    # A finalize runs on the network keygen recorded.
    if [[ "$JSON_PHASE" == "finalize" ]]; then
        finalize_network_check
    fi
    # An installed node is refused before the lock, whose layout migration would
    # otherwise change an older install first; the phase checks again under the lock.
    json_refuse_installed "$JSON_PHASE"
    # So are a keygen's existing keys, which step_generate_keys would refuse only
    # after step_create_infrastructure rewrote .node-meta (NETWORK among it).
    if [[ "$JSON_PHASE" == "keygen" ]]; then
        setup_keygen_keys_refuse
    fi
    setup_take_lock
    export TN_ASSUME_YES=true   # non-interactive: auto-accept confirms (no stdin)
    case "$JSON_PHASE" in
        keygen)   json_phase_keygen ;;
        finalize) json_phase_finalize ;;
    esac
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    # TN_SETUP_PASS holds TN_BLS_PASSPHRASE's value, moved out of the environment
    # at the top of this file before any command ran.
    local arg
    # --json is found before anything prints: from here on stdout carries JSON
    # events only, and json_on_exit ends the run with a done event when nothing
    # else did (a missing value, a bad flag, not root, a failed step).
    for arg in "$@"; do
        if [[ "$arg" == "--json" ]]; then
            JSON_MODE=true
        fi
    done
    if json_mode; then
        json_setup_fds
    fi
    # json_on_exit owns the EXIT trap and releases the update lock (setup_take_lock).
    TN_EXIT_TRAP_OWNED=1
    trap json_on_exit EXIT
    # A signal ends the run through the EXIT trap with the usual status (128 +
    # the signal number), and a --json run's done event names the signal. A
    # trap runs once the current command returns.
    trap 'SETUP_SIGNAL=TERM; exit 143' TERM
    trap 'SETUP_SIGNAL=INT; exit 130' INT
    trap 'SETUP_SIGNAL=HUP; exit 129' HUP

    while [[ $# -gt 0 ]]; do
        # Every option below that ends in `shift 2` needs a value. As the last argument it
        # has none and `shift 2` fails (a silent exit under the inherited `set -e`), so
        # stop here with a clear message instead. No value of these starts with "-", so
        # such a word is the next option, not a value. (--rpc-public may stand alone.)
        case "$1" in
            --phase|--network|--install-method|--passphrase-method|--address|--build-ref|\
            --docker-image|--binary-path|--external-primary|--external-worker|--release-tag|\
            --listener-primary|--listener-worker|--public-ip|--public-rpc-url|\
            --public-ws-url|--rpc-http|--rpc-ws|--rpc-domain|--advertised-name|--data-dir|\
            --service-user|--service-group|--genesis-dir|--log-target|--bind-pcrs)
                if [[ $# -lt 2 || "$2" == -* ]]; then
                    setup_fail "$1 requires a value"
                fi
                ;;
            # An empty value is a mistake here too, not a way of saying "none".
            --bootstrap-peers|--state-export-keep|--admission|--trusted-nodes)
                if [[ $# -lt 2 || -z "$2" || "$2" == -* ]]; then
                    setup_fail "$1 requires a value"
                fi
                ;;
        esac
        case "$1" in
            --json)                shift ;;   # found by the scan above
            --phase)               JSON_PHASE="${2:-}"; shift 2 ;;
            --phase=*)             JSON_PHASE="${1#*=}"; shift ;;
            --network)             JSON_NETWORK_INPUT="${2:-}"; shift 2 ;;
            --install-method)      INSTALL_METHOD="${2:-}"; shift 2 ;;
            --passphrase-method)   PASSPHRASE_METHOD="${2:-}"; shift 2 ;;
            --address)             VALIDATOR_ADDRESS="${2:-}"; shift 2 ;;
            --build-ref)           JSON_BUILD_REF="${2:-}"; shift 2 ;;
            --release-tag)         RELEASE_TAG="${2:-}"; shift 2 ;;
            --allow-dirty)         ALLOW_DIRTY=true; shift ;;
            --docker-image)        DOCKER_IMAGE="${2:-}"; shift 2 ;;
            # The node binary for --install-method existing: an absolute path to an
            # executable file. Skips the search and the prompt in _preflight_existing.
            --binary-path)         BINARY_PATH="${2:-}"; shift 2 ;;
            --external-primary)    PRIMARY_MULTIADDR="${2:-}"; shift 2 ;;
            --external-worker)     WORKER_MULTIADDR="${2:-}"; shift 2 ;;
            --listener-primary)    PRIMARY_LISTENER_MULTIADDR="${2:-}"; shift 2 ;;
            --listener-worker)     WORKER_LISTENER_MULTIADDR="${2:-}"; shift 2 ;;
            # Public IP: the P2P multiaddr IP in --json mode (as before) and, for public RPC,
            # the inbound IP the A record points at (passed to install-caddy.sh --public-ip).
            --public-ip)           PUBLIC_IP="${2:-}"; RPC_INBOUND_IP="${2:-}"; shift 2 ;;
            # Public RPC via Caddy (see the header). --rpc-public keeps the value form that Node
            # Manager UI releases before 1.9.0 send (`--rpc-public true|false`, any case); a
            # bare --rpc-public means true. Only true asks for public RPC, which needs
            # --rpc-domain (without one: a warning, RPC stays private) -- false is a no-op,
            # exactly as before.
            --rpc-public)
                case "$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')" in
                    true|yes|1)  RPC_PUBLIC_REQUESTED=true; shift 2 ;;
                    false|no|0)  shift 2 ;;
                    *)           RPC_PUBLIC_REQUESTED=true; shift ;;
                esac ;;
            --public-rpc-url)      PUBLIC_RPC_URL="${2:-}"; shift 2 ;;
            --public-ws-url)       PUBLIC_WS_URL="${2:-}"; shift 2 ;;
            --rpc-http)            ADVERTISE_RPC_HTTP="${2:-}"; shift 2 ;;
            --rpc-ws)              ADVERTISE_RPC_WS="${2:-}"; shift 2 ;;
            --rpc-domain)          PUBLIC_RPC_DOMAIN="$(normalize_rpc_domain "${2:-}")"; RPC_DOMAIN_GIVEN=true; shift 2 ;;
            --rpc-domain=*)        PUBLIC_RPC_DOMAIN="$(normalize_rpc_domain "${1#*=}")"; RPC_DOMAIN_GIVEN=true; shift ;;
            --no-public-rpc)       NO_PUBLIC_RPC=true; shift ;;
            --advertised-name)     ADVERTISED_NAME="${2:-}"; shift 2 ;;
            --data-dir)            DATA_DIR="${2:-$DATA_DIR}"; shift 2 ;;
            --service-user)        SERVICE_USER="${2:-}"; shift 2 ;;
            --service-group)       SERVICE_GROUP="${2:-}"; shift 2 ;;
            --genesis-dir)         TN_GENESIS_DIR="${2:-}"; shift 2 ;;
            # Opt in to the healthcheck TCP listener (bakes --healthcheck into the launch
            # command via tn_node_launch_flags). Overrides the ENABLE_HEALTHCHECK_MONITOR
            # default; needed in --json/finalize where prompt_testnet_addons is skipped.
            --enable-healthcheck-monitor) ENABLE_HEALTHCHECK_MONITOR=true; shift ;;
            # Optional node flags, checked by init_node_extra_flags (NODE FLAGS in the header).
            --bootstrap-peers)     BOOTSTRAP_PEERS_SRC="${2:-}"; shift 2 ;;
            --enable-state-export) STATE_EXPORT_ENABLE=true; shift ;;
            --state-export-keep)   STATE_EXPORT_KEEP="${2:-}"; shift 2 ;;
            # The node admission settings, checked by init_node_extra_flags too.
            --admission)           ADMISSION_MODE="${2:-}"; shift 2 ;;
            --trusted-nodes)       TRUSTED_NODES_SRC="${2:-}"; shift 2 ;;
            --passphrase-stdin)    PASSPHRASE_STDIN=true; shift ;;
            --log-target)          LOG_TARGET="${2:-}"; shift 2 ;;
            --allow-quorum-risk)   TN_ALLOW_QUORUM_RISK=1; shift ;;
            --allow-no-tpm)        ALLOW_NO_TPM=true; shift ;;
            --bind-pcrs)           BIND_PCRS="${2:-}"; shift 2 ;;
            --audit)               AUDIT_ONLY=true; shift ;;
            --host-baseline)       HOST_BASELINE=true; shift ;;
            -h|--help)
                # The header block only: everything up to its closing rule, without
                # the network-gated: marker lines (tools/check-network-hits.sh).
                awk 'NR == 1 { next } /^# =+$/ { if (++rules == 2) exit; next } /^#[ \t]*network-gated:/ { next } { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
                if json_mode; then
                    json_done '{"event":"done","ok":true,"msg":"usage printed on stderr"}'
                fi
                exit 0
                ;;
            # Ignored, with a warning on stderr (so a --json stdout stays pure JSON).
            *) print_warn "Unknown argument: $1" >&2; shift ;;
        esac
    done

    if [[ "$AUDIT_ONLY" == "true" ]]; then
        TN_SETUP_PASS=""
        tn_host_audit
        exit $?
    fi
    # --host-baseline over an installed node: the baseline alone, nothing else.
    if [[ "$HOST_BASELINE" == "true" ]] && ! json_mode && tn_resolve_service >/dev/null 2>&1; then
        TN_SETUP_PASS=""
        setup_host_baseline_only
        exit $?
    fi
    case "${LOG_TARGET:-}" in
        ""|journal|file) ;;
        *) setup_fail "--log-target takes journal or file, not ${LOG_TARGET}." ;;
    esac

    setup_read_passphrase       # --passphrase-stdin is read here, once
    init_public_rpc_flags       # bad public-RPC flags or URLs stop here, before any work
    init_install_flags
    init_node_inputs
    init_node_extra_flags

    if json_mode; then
        run_json_mode
        exit $?
    fi

    step_welcome
    step_preflight
    step_config
    step_create_infrastructure
    step_generate_keys
    step_write_config
    step_create_service
    # Public RPC and the add-ons run their own scripts, which take the lock themselves.
    setup_release_lock
    setup_committee_resync
    step_public_rpc
    step_testnet_addons
    step_alerts
    step_host_baseline
    step_final_summary
}

main "$@"
