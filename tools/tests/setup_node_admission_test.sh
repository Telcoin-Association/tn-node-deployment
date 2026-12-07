#!/usr/bin/env bash
# =============================================================================
# tools/tests/setup_node_admission_test.sh -- setup-node.sh --admission and
# --trusted-nodes, the node admission settings of network-config:
#
#   the flags      main's option loop takes both, and refuses an empty or
#                  missing value; init_node_extra_flags keeps the mode in lower
#                  case, refuses another word, checks the trusted nodes file as
#                  a peers file is checked (the peers refusals are unchanged)
#                  and its shape with edit-config's check, so a shape of
#                  trusted_shapes.sh the node cannot use (the table
#                  edit_config_admission_test.sh runs too) and a peers map
#                  with a DNS name stop the run in the preflight with nothing
#                  written, also over a recorded map and in a --json keygen;
#                  it refuses --trusted-nodes FILE or default without --admission
#                  in a --json keygen (elsewhere the read-back checks the pair)
#                  and refuses a --release-tag below the floor before anything
#                  else; none and default name no file;
#   the read-back  admission_read_back fills a flag left out from .node-meta
#                  (ADMISSION_MODE, TRUSTED_NODES_LOCAL_FILE, or on a host set
#                  up by an older release TRUSTED_NODES_FILE, and with a mode
#                  BOOTSTRAP_PEERS_FILE) and stops on a bad mode, a missing file,
#                  a key set twice or a map or default with no mode;
#   the release    prepare_node_extra_flags asks tn_node_supports_admission:
#                  below MIN_ADMISSION_VERSION setup stops, naming the floor,
#                  before anything is installed or recorded; a release it cannot
#                  tell warns and goes on;
#   the install    the operator's trusted nodes map goes to
#                  CONFIG_DIR/trusted-nodes.local.yaml through tn_write_root_file,
#                  mode 0644, group root, fed from a file; .node-meta records
#                  ADMISSION_MODE and TRUSTED_NODES_LOCAL_FILE beside
#                  BOOTSTRAP_PEERS_FILE; none and default remove the copy;
#   the render     setup_admission_config merges the copy into
#                  CONFIG_DIR/trusted-nodes.yaml (setup_trusted_nodes_merge; on a
#                  network that pins no trusted_nodes.yaml or
#                  bootstrap_servers.yaml, as testnet here, a byte copy), records
#                  TRUSTED_NODES_FILE, then calls tn_network_config_render with the
#                  data dir, the mode and the installed maps (or none), and the
#                  real renderer writes the three entries; without a mode nothing
#                  is merged or called and network-config keeps its bytes; a
#                  refused map stops setup; closed with no trusted nodes warns on
#                  mainnet, at the render; step_create_service renders right
#                  after prepare_node_extra_flags;
#   the runs       keygen then finalize, and an interactive run then a re-run
#                  with no flags: the re-run leaves network-config (its
#                  committee_peers too), both trusted nodes maps and .node-meta
#                  byte-identical; --trusted-nodes alone over a recorded mode;
#   the allowlist  every run that completes resyncs the P2P committee
#                  allowlist (setup_committee_resync, through a firewall-setup.sh
#                  stub) when P2P_COMMITTEE is on, once the update lock is
#                  released after step_create_service, whether or not it changed
#                  a map, so a run that installed a map and then failed is
#                  followed by a resync at the next run; committee mode off does
#                  not, and a failed resync warns with the command;
#   the library    a lib/common.sh without the renderer is refused up front;
#                  --help names both flags and the mainnet default.
# The data dir holds a node-info.yaml of this node from the start (keygen writes it
# before any render, and the merge reads its key), whose key is in no map here.
#
#   bash tools/tests/setup_node_admission_test.sh
#   docker run --rm -v "$PWD:/w" -w /w bash:3.2 bash tools/tests/setup_node_admission_test.sh
#   docker run --rm -v "$PWD:/w" -w /w ubuntu:24.04 bash tools/tests/setup_node_admission_test.sh
#
# A copy of setup-node.sh without its last line (main "$@") is sourced by a
# driver that runs one case per call. tn_write_root_file is a stand-in that logs
# its destination, mode, group and whether stdin is a pipe, then writes the file
# as the current user; tn_node_has_flag, tn_node_parse_check and
# tn_docker_release_tag_for are stand-ins; tn_network_config_render is the
# library's own, behind a wrapper that logs its arguments. It edits as the
# service user through the library's tn_as_service_user, with the setpriv, id
# and getent PATH stubs of network_config_test.sh (telcoin is uid and gid 991,
# and setpriv runs the command as the current user). Maintainer tooling (not
# updater-tracked). bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$TN_TEST_TMP"
SN="$TN_TEST_REPO/setup-node.sh"
ORIG_PATH="$PATH"
export SNM_DIR="$T"
CFG="$T/fx/etc/telcoin"
DD="$T/fx/var/lib/telcoin"
NC="$DD/network-config"
META="$CFG/.node-meta"

has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}

# ---- the copy of setup-node.sh, the driver and the stubs ----------------------
mkdir -p "$T/sn" "$T/bin" "$T/root" "$CFG" "$DD" "$T/fx/opt" "$T/in"
grep -v '^main "\$@"$' "$SN" > "$T/sn/setup-node.sh"
ln -s "$TN_TEST_REPO/lib" "$T/sn/lib"
# main's option loop, cut out as a function
{
    echo 'parse_fn() {'
    awk '/^    while \[\[ \$# -gt 0 \]\]; do$/ { f = 1 } f { print } f && /^    done$/ { exit }' "$SN"
    echo '}'
} > "$T/sn/parse.sh"

TN_NC_CALLS="$T/calls.log"
TN_NC_REAL_ID="$(command -v id)"
export TN_NC_CALLS TN_NC_REAL_ID
cat > "$T/bin/id" <<'STUB'
#!/bin/sh
# the service account telcoin is uid 991 in group telcoin; any other question
# goes to the real id
if [ "$*" = "-u telcoin" ]; then echo 991; exit 0; fi
if [ "$*" = "-gn telcoin" ]; then echo telcoin; exit 0; fi
exec "$TN_NC_REAL_ID" "$@"
STUB
cat > "$T/bin/getent" <<'STUB'
#!/bin/sh
# one group: telcoin, gid 991
if [ "$1" = group ] && [ "$2" = telcoin ]; then echo 'telcoin:x:991:'; exit 0; fi
exit 2
STUB
cat > "$T/bin/setpriv" <<'STUB'
#!/bin/sh
# log the account options, then run the command as the current user
opts=""
while [ $# -gt 0 ] && [ "$1" != -- ]; do opts="$opts $1"; shift; done
[ $# -gt 0 ] && shift
printf 'setpriv%s -- %s\n' "$opts" "${1:-}" >> "$TN_NC_CALLS"
exec "$@"
STUB
chmod 0755 "$T/bin/id" "$T/bin/getent" "$T/bin/setpriv"

cat > "$T/sn/drv.sh" <<'DRV'
# drv.sh CASE [ARG...] -- source the copy of setup-node.sh, then run one case.
TN_ROOT_PREFIX="$SNM_DIR/root"
source "$SNM_DIR/sn/setup-node.sh"
source "$SNM_DIR/sn/parse.sh"
set +e
CONFIG_DIR="$SNM_DIR/fx/etc/telcoin"
DATA_DIR="$SNM_DIR/fx/var/lib/telcoin"
NETWORK="${SNM_NETWORK:-testnet}"
JSON_MODE="${SNM_JSON:-false}"
JSON_PHASE="${SNM_PHASE:-}"
ADMISSION_MODE="${SNM_MODE:-}"
TRUSTED_NODES_SRC="${SNM_TRUSTED:-}"
BOOTSTRAP_PEERS_SRC="${SNM_PEERS:-}"
RELEASE_TAG="${SNM_RELEASE_TAG:-}"
INSTALL_METHOD="${SNM_INSTALL:-existing}"
BINARY_PATH="$SNM_DIR/fx/opt/telcoin-network"
DOCKER_IMAGE="${SNM_IMAGE:-}"
# the chain-config directory step_write_config found, where a closed install reads
# the published files it merges (none here unless a case names one)
SETUP_CHAIN_CONFIGS_DIR="${SNM_CC_DIR:-}"
SERVICE_USER=telcoin
SERVICE_GROUP=telcoin
exec 3>>"$SNM_DIR/events"
tn_write_root_file() {
    local how=file
    if [ -p /dev/stdin ]; then how=pipe; fi
    printf '%s %s %s %s\n' "$1" "$2" "${3:-root}" "$how" >> "$SNM_DIR/rootw.log"
    cat > "$1" && chmod "$2" "$1"
}
tn_node_has_flag() { return 0; }
# the node's parse check: the map it is given goes to parse.map; SNM_PARSE_ERR
# makes it refuse with that reason, as clap words it
tn_node_parse_check() {
    printf '%s\n' "$3" > "$SNM_DIR/parse.map"
    [ -z "${SNM_PARSE_ERR:-}" ] && return 0
    printf "error: invalid value '…' for '--bootstrap-peers <MAP>': %s\n" "$SNM_PARSE_ERR"
    return 1
}
# the peers map's own installer chowns to root; here it copies (the real one
# goes through a temp file, so the installed map given again stays)
install_bootstrap_peers() {
    printf '%s %s\n' "$2" "$3" >> "$SNM_DIR/peers.log"
    [ "$2" = "$3" ] && return 0
    cp "$2" "$3" && chmod 0644 "$3"
}
tn_docker_release_tag_for() {
    [ -n "${SNM_DOCKER_TAG:-}" ] || return 1
    printf '%s\n' "$SNM_DOCKER_TAG"
}
eval "real_render() $(declare -f tn_network_config_render | sed 1d)"
tn_network_config_render() {
    printf '%s\n' "$*" >> "$SNM_DIR/render.log"
    real_render "$@"
}
vars() {
    echo "ADMISSION_MODE=${ADMISSION_MODE} TRUSTED_NODES_SRC=${TRUSTED_NODES_SRC}"
}
case "$1" in
    parse) shift; parse_fn "$@"; vars ;;
    init) init_node_extra_flags; vars ;;
    readback) admission_read_back; vars ;;
    readback-peers) admission_read_back; echo "BOOTSTRAP_PEERS_SRC=${BOOTSTRAP_PEERS_SRC}" ;;
    finalize-flags) finalize_node_extra_flags; vars ;;
    prepare) prepare_node_extra_flags; vars ;;
    render) setup_admission_config; echo "render rc $?" ;;
    keygen) init_node_extra_flags; prepare_node_extra_flags; vars ;;
    finalize) init_node_extra_flags; finalize_node_extra_flags; prepare_node_extra_flags; setup_admission_config; vars ;;
    interactive) init_node_extra_flags; prepare_node_extra_flags; setup_admission_config; vars ;;
    resync) init_node_extra_flags; prepare_node_extra_flags; setup_admission_config; setup_committee_resync; vars ;;
    failafter) init_node_extra_flags; prepare_node_extra_flags; setup_admission_config; setup_fail "simulated: a later step failed"; vars ;;
    summary) set +u; PASSPHRASE_METHOD=credential; setup_admission_config; step_final_summary ;;
esac
DRV

# drv CASE [ARG...] -- run the driver with the stubs first on PATH; OUT (stdout
# and stderr together) and RC; the logs start empty.
drv() {
    rm -f "$T/rootw.log" "$T/render.log" "$T/events"
    : > "$T/calls.log"
    RC=0
    OUT="$(PATH="$T/bin:$ORIG_PATH" bash "$T/sn/drv.sh" "$@" 2>&1 < /dev/null)" || RC=$?
}
last() { printf '%s\n' "$OUT" | tail -n 1; }
logf() { if [[ -f "$1" ]]; then cat "$1"; fi; }
# reset -- no .node-meta, no installed maps, no network-config, no marker
reset() {
    rm -f "$META" "$CFG/trusted-nodes.yaml" "$CFG/trusted-nodes.local.yaml" "$CFG/bootstrap-peers.yaml" "$NC" "$T/fx/opt/telcoin-network.version"
}
# ni_own -- this node's node-info.yaml in the data dir: one worker, a key and network
# keys that no map of this test names
OWNK="own$(printf '%0128d' 0 | tr 0 x)"
ni_own() {
    printf 'bls_public_key: %s\np2p_info:\n  primary:\n    network_address: /ip4/198.51.100.99/udp/49590/quic-v1\n    network_key: 4XTTMownp\n  workers:\n    - network_address: /ip4/198.51.100.99/udp/49594/quic-v1\n      network_key: 4XTTMownw\n' "$OWNK" > "$DD/node-info.yaml"
}
ni_own
marker() { printf '%s\n' "$1" > "$T/fx/opt/telcoin-network.version"; }
meta() {
    local l
    : > "$META"
    for l in "$@"; do
        printf '%s\n' "$l" >> "$META"
    done
}
metakey() { grep "^$1=" "$META" 2>/dev/null || true; }

# ---- inputs -------------------------------------------------------------------
cat > "$T/in/trusted.yaml" <<'TRU'
# hubs for the closed validator
pDmpE29YEhr93MPVPCGkWx3BsCcow4oExmxv5viJz2GTjsaXwc3YwKxE1CFdVuTVSudsFDutFSVmtgF98Abs56JZPfGQs6GzbqXDFkGA1eZx2edkwfP2Q6eRLo8coLhvTNj:
  primary:
    network_address: /ip4/203.0.113.10/udp/49590/quic-v1/p2p/12D3KooWHubPrimary
    network_key: 4XTTMhubprimary
  workers:
    0:
      network_address: /ip4/203.0.113.10/udp/49594/quic-v1/p2p/12D3KooWHubWorker
      network_key: 4XTTMhubworker
TRU
cat > "$T/in/peers.yaml" <<'PEE'
PeerBLSkey1:
  primary:
    network_address: /ip4/198.51.100.21/udp/49590/quic-v1/p2p/12D3KooWPeer1P
    network_key: 4XTTMpeer1p
  workers:
    - network_address: /ip4/198.51.100.21/udp/49594/quic-v1/p2p/12D3KooWPeer1W
      network_key: 4XTTMpeer1w
PEE
printf 'just a scalar\n' > "$T/in/scalar.yaml"
cp "$T/in/trusted.yaml" "$T/in/private.yaml"
awk 'BEGIN { for (i = 0; i < 1100; i++) printf("k%04d: 0123456789012345678901234567890123456789012345678901234567890\n", i) }' > "$T/in/big.yaml"
chmod 0644 "$T/in/trusted.yaml" "$T/in/peers.yaml" "$T/in/scalar.yaml" "$T/in/big.yaml"
chmod 0600 "$T/in/private.yaml"
TRUSTED="$T/in/trusted.yaml"
Z64=0000000000000000000000000000000000000000000000000000000000000000
PEERS="$T/in/peers.yaml"
# the genesis committee.yaml step_write_config copies into the data dir before
# the render: here the one validator of the peers map above, so that map is the
# whole committee
mkdir -p "$DD/genesis"
printf -- '---\nauthorities:\n  PeerBLSkey1:\n    protocol_key: PeerBLSkey1\n    execution_address: "0x0000000000000000000000000000000000000001"\nepoch: 0\nbootstrap_servers: {}\n' > "$T/in/committee1.yaml"
cp "$T/in/committee1.yaml" "$DD/genesis/committee.yaml"
# the network-config setup-node finds before the render: the advertised name
printf 'hostname: "validator-1"\n' > "$T/in/nc-before"
# what the render makes of it with the trusted nodes and the peers, mode closed
cat > "$T/in/nc-closed" <<'WNT'
hostname: "validator-1"
admission:
  mode: Closed
trusted_nodes:
  # hubs for the closed validator
  pDmpE29YEhr93MPVPCGkWx3BsCcow4oExmxv5viJz2GTjsaXwc3YwKxE1CFdVuTVSudsFDutFSVmtgF98Abs56JZPfGQs6GzbqXDFkGA1eZx2edkwfP2Q6eRLo8coLhvTNj:
    primary:
      network_address: /ip4/203.0.113.10/udp/49590/quic-v1/p2p/12D3KooWHubPrimary
      network_key: 4XTTMhubprimary
    workers:
      0:
        network_address: /ip4/203.0.113.10/udp/49594/quic-v1/p2p/12D3KooWHubWorker
        network_key: 4XTTMhubworker
committee_peers:
  PeerBLSkey1:
    primary:
      network_address: /ip4/198.51.100.21/udp/49590/quic-v1/p2p/12D3KooWPeer1P
      network_key: 4XTTMpeer1p
    workers:
      - network_address: /ip4/198.51.100.21/udp/49594/quic-v1/p2p/12D3KooWPeer1W
        network_key: 4XTTMpeer1w
WNT

# -----------------------------------------------------------------------------
# the flags: main's option loop
# -----------------------------------------------------------------------------
drv parse --admission closed --trusted-nodes "$TRUSTED"
check "parse: both flags taken" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
for f in --admission --trusted-nodes; do
    drv parse "$f"
    check "parse: ${f} last, with no value, stops" "1 yes" "$RC $(has "$OUT" "${f} requires a value")"
    drv parse "$f" ""
    check "parse: ${f} with an empty value stops" "1 yes" "$RC $(has "$OUT" "${f} requires a value")"
    drv parse "$f" --json
    check "parse: ${f} followed by an option stops" "1 yes" "$RC $(has "$OUT" "${f} requires a value")"
done

# -----------------------------------------------------------------------------
# the flags: init_node_extra_flags
# -----------------------------------------------------------------------------
reset
for m in open grace closed Open Grace Closed; do
    SNM_MODE="$m" drv init
    lc="$(printf '%s' "$m" | tr '[:upper:]' '[:lower:]')"
    check "init: --admission ${m} is kept as ${lc}" "0 ADMISSION_MODE=${lc} TRUSTED_NODES_SRC=" "$RC $(last)"
done
SNM_MODE=CLOSED drv init
check "init: another word stops" "1 yes" "$RC $(has "$OUT" "--admission takes open, grace or closed, not CLOSED.")"
SNM_MODE=grace SNM_TRUSTED="$TRUSTED" drv init
check "init: a readable trusted nodes file is taken" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
SNM_TRUSTED="$TRUSTED" drv init
check "init: --trusted-nodes without --admission is left to an interactive run's read-back" \
    "0 ADMISSION_MODE= TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
SNM_TRUSTED="$TRUSTED" SNM_JSON=true SNM_PHASE=keygen drv init
check "init: --trusted-nodes without --admission stops a --json keygen" "1 yes" \
    "$RC $(has "$OUT" "--trusted-nodes needs --admission open, grace or closed: the trusted nodes go into network-config together with the admission mode.")"
# none and default name no file; default needs a mode as a file does, none does not
for w in none default; do
    SNM_MODE=closed SNM_TRUSTED="$w" drv init
    check "init: --trusted-nodes ${w} is taken as the word" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${w}" "$RC $(last)"
done
SNM_TRUSTED=default SNM_JSON=true SNM_PHASE=keygen drv init
check "init: --trusted-nodes default without --admission stops a --json keygen" "1 yes" \
    "$RC $(has "$OUT" "--trusted-nodes needs --admission open, grace or closed")"
SNM_TRUSTED=none SNM_JSON=true SNM_PHASE=keygen drv init
check "init: --trusted-nodes none without --admission passes a --json keygen" "0 ADMISSION_MODE= TRUSTED_NODES_SRC=none" "$RC $(last)"
# a --release-tag is judged in the preflight, before a build or a download
SNM_MODE=closed SNM_RELEASE_TAG=v0.16.0 drv init
check "init: --admission with a --release-tag below the floor stops" "1 yes" \
    "$RC $(has "$OUT" "--admission needs node release 0.17.0 or later, and this run installs v0.16.0, which ignores the admission settings of network-config. Pick a newer release, or leave --admission and --trusted-nodes out.")"
SNM_MODE=closed SNM_RELEASE_TAG=v0.16.0 SNM_JSON=true SNM_PHASE=keygen drv init
check "init: the same in a --json keygen" "1 yes" "$RC $(has "$OUT" "this run installs v0.16.0, which ignores")"
SNM_MODE=grace SNM_RELEASE_TAG=v0.17.0 drv init
check "init: a --release-tag at the floor passes" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=" "$RC $(last)"
SNM_MODE=grace SNM_RELEASE_TAG=main drv init
check "init: a --release-tag that cannot be told is left to prepare_node_extra_flags" "0 no" "$RC $(has "$OUT" "Could not tell")"
SNM_RELEASE_TAG=v0.16.0 drv init
check "init: no --admission, no floor" "0 ADMISSION_MODE= TRUSTED_NODES_SRC=" "$RC $(last)"
SNM_TRUSTED="$TRUSTED" SNM_JSON=true SNM_PHASE=finalize drv init
check "init: a --json finalize may leave the mode to keygen's record" "0 ADMISSION_MODE= TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
SNM_MODE=closed SNM_TRUSTED="$T/in/absent.yaml" drv init
check "init: a missing trusted nodes file stops" "1 yes" "$RC $(has "$OUT" "--trusted-nodes: ${T}/in/absent.yaml does not exist.")"
SNM_MODE=closed SNM_TRUSTED="$T/in" drv init
check "init: a directory stops" "1 yes" "$RC $(has "$OUT" "--trusted-nodes: ${T}/in is not a regular file.")"
SNM_MODE=closed SNM_TRUSTED="$T/in/private.yaml" drv init
check "init: a trusted nodes file others cannot read stops" "1 yes" \
    "$RC $(has "$OUT" "--trusted-nodes: ${T}/in/private.yaml is mode 600: other users cannot read it. Setup accepts only a trusted nodes file that others can already read, because the installed copy is world-readable (0644). Run chmod 644 ${T}/in/private.yaml first.")"
SNM_MODE=closed SNM_TRUSTED="$T/in/big.yaml" drv init
check "init: a trusted nodes file over 64 KiB stops" "1 yes" "$RC $(has "$OUT" "a trusted nodes map may have at most 65536 (64 KiB)")"
# the peers refusals read as before
SNM_PEERS="$T/in/private.yaml" drv init
check "init: the peers mode refusal is unchanged" "1 yes" \
    "$RC $(has "$OUT" "--bootstrap-peers: ${T}/in/private.yaml is mode 600: other users cannot read it. Setup accepts only a peers file that others can already read, because the installed copy is world-readable (0644) and the check passes the map on the command line of the node binary, where other users can see it. Run chmod 644 ${T}/in/private.yaml first.")"
SNM_PEERS="$T/in/big.yaml" drv init
check "init: the peers size refusal is unchanged" "1 yes" "$RC $(has "$OUT" "is $(wc -c < "$T/in/big.yaml" | tr -d ' ') bytes; a peers map may have at most 65536 (64 KiB).")"

# -----------------------------------------------------------------------------
# the read-back
# -----------------------------------------------------------------------------
reset
drv readback
check "read-back: no .node-meta, nothing" "0 ADMISSION_MODE= TRUSTED_NODES_SRC=" "$RC $(last)"
meta "NETWORK=testnet" "ADMISSION_MODE=grace" "TRUSTED_NODES_LOCAL_FILE=${TRUSTED}"
drv readback
check "read-back: both keys" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
SNM_MODE=closed drv readback
check "read-back: a flag given wins over the record" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
SNM_TRUSTED="$PEERS" drv readback
check "read-back: a map given wins over the record" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=${PEERS}" "$RC $(last)"
SNM_TRUSTED=default drv readback
check "read-back: default given wins over the record" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=default" "$RC $(last)"
meta "ADMISSION_MODE=" "TRUSTED_NODES_LOCAL_FILE="
drv readback
check "read-back: empty keys are none" "0 ADMISSION_MODE= TRUSTED_NODES_SRC=" "$RC $(last)"
# a host set up by an older release recorded the operator's map as TRUSTED_NODES_FILE
meta "ADMISSION_MODE=grace" "TRUSTED_NODES_FILE=${TRUSTED}"
drv readback
check "read-back: no TRUSTED_NODES_LOCAL_FILE, an older TRUSTED_NODES_FILE is the operator's map" \
    "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
meta "ADMISSION_MODE=grace" "TRUSTED_NODES_FILE="
drv readback
check "read-back: an older empty TRUSTED_NODES_FILE is no entries" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=" "$RC $(last)"
meta "ADMISSION_MODE=grace" "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml"
drv readback
check "read-back: an empty TRUSTED_NODES_LOCAL_FILE wins over TRUSTED_NODES_FILE, the merged map" \
    "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=" "$RC $(last)"
meta "ADMISSION_MODE=closed" "TRUSTED_NODES_LOCAL_FILE=none"
drv readback
check "read-back: none" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=none" "$RC $(last)"
meta "TRUSTED_NODES_LOCAL_FILE=none"
drv readback
check "read-back: none needs no mode" "0 ADMISSION_MODE= TRUSTED_NODES_SRC=none" "$RC $(last)"
meta "ADMISSION_MODE=closed" "TRUSTED_NODES_LOCAL_FILE=${TRUSTED}" "TRUSTED_NODES_LOCAL_FILE=none"
drv readback
check "read-back: TRUSTED_NODES_LOCAL_FILE set twice stops" "1 yes" \
    "$RC $(has "$OUT" "TRUSTED_NODES_LOCAL_FILE is set more than once in ${META}; remove the extra lines and run setup again.")"
meta "ADMISSION_MODE=closed" "TRUSTED_NODES_LOCAL_FILE=${T}/in/absent.yaml"
drv readback
check "read-back: a recorded copy that is gone stops" "1 yes" \
    "$RC $(has "$OUT" "TRUSTED_NODES_LOCAL_FILE in ${META}: ${T}/in/absent.yaml does not exist. Put the file back, or pass --trusted-nodes FILE, default or none.")"
rm -f "$META"
SNM_TRUSTED=default drv readback
check "read-back: default with no mode stops" "1 yes" \
    "$RC $(has "$OUT" "--trusted-nodes default but no admission mode: pass --admission open, grace or closed.")"
meta "ADMISSION_MODE=Closed"
drv readback
check "read-back: a recorded mode that is not open, grace or closed stops" "1 yes" \
    "$RC $(has "$OUT" "ADMISSION_MODE=Closed in ${META} is not open, grace or closed. Fix the line, or pass --admission.")"
meta "ADMISSION_MODE=closed" "TRUSTED_NODES_FILE=${T}/in/absent.yaml"
drv readback
check "read-back: an older recorded map that is gone stops" "1 yes" \
    "$RC $(has "$OUT" "TRUSTED_NODES_FILE in ${META}: ${T}/in/absent.yaml does not exist. Put the file back, or pass --trusted-nodes FILE, default or none.")"
meta "ADMISSION_MODE=closed" "ADMISSION_MODE=open"
drv readback
check "read-back: a key set twice stops" "1 yes" "$RC $(has "$OUT" "ADMISSION_MODE is set more than once in ${META}")"
meta "TRUSTED_NODES_LOCAL_FILE=${TRUSTED}"
drv readback
check "read-back: a recorded map with no mode stops" "1 yes" \
    "$RC $(has "$OUT" "A trusted nodes map (${TRUSTED}) but no admission mode: pass --admission open, grace or closed.")"
meta "TRUSTED_NODES_FILE=${TRUSTED}"
drv readback
check "read-back: an older recorded map with no mode stops" "1 yes" \
    "$RC $(has "$OUT" "A trusted nodes map (${TRUSTED}) but no admission mode: pass --admission open, grace or closed.")"
meta "ADMISSION_MODE=closed" "TRUSTED_NODES_LOCAL_FILE=${TRUSTED}" "STATE_EXPORT=4"
SNM_JSON=true SNM_PHASE=finalize drv finalize-flags
check "read-back: finalize_node_extra_flags reads both" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${TRUSTED}" "$RC $(last)"
# committee_peers comes from the bootstrap peers map, so a mode brings it back
meta "ADMISSION_MODE=closed" "BOOTSTRAP_PEERS_FILE=${PEERS}"
drv readback-peers
check "read-back: with a mode, the recorded peers map too" "0 BOOTSTRAP_PEERS_SRC=${PEERS}" "$RC $(last)"
SNM_MODE=open drv readback-peers
check "read-back: with a mode given, the recorded peers map too" "0 BOOTSTRAP_PEERS_SRC=${PEERS}" "$RC $(last)"
SNM_PEERS="$TRUSTED" drv readback-peers
check "read-back: a peers map given wins over the record" "0 BOOTSTRAP_PEERS_SRC=${TRUSTED}" "$RC $(last)"
meta "BOOTSTRAP_PEERS_FILE=${PEERS}"
drv readback-peers
check "read-back: no mode, the peers map is not read back here" "0 BOOTSTRAP_PEERS_SRC=" "$RC $(last)"
meta "ADMISSION_MODE=grace" "BOOTSTRAP_PEERS_FILE=${T}/in/absent.yaml"
drv readback-peers
check "read-back: a recorded peers map that is gone stops" "1 yes" \
    "$RC $(has "$OUT" "BOOTSTRAP_PEERS_FILE in ${META}: ${T}/in/absent.yaml does not exist. Put the file back, or pass --bootstrap-peers FILE.")"

# -----------------------------------------------------------------------------
# the release, the install and .node-meta: prepare_node_extra_flags
# -----------------------------------------------------------------------------
reset
marker v0.16.0-adiri
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" drv prepare
check "release: below the floor stops, naming it" "1 yes" \
    "$RC $(has "$OUT" "--admission needs node release 0.17.0 or later, and this run installs v0.16.0-adiri, which ignores the admission settings of network-config. Pick a newer release, or leave --admission and --trusted-nodes out.")"
check "release: below the floor installs nothing" "no|" "$([[ -e "$CFG/trusted-nodes.local.yaml" || -e "$CFG/trusted-nodes.yaml" ]] && echo yes || echo no)|$(logf "$T/rootw.log")"
check "release: below the floor records nothing" "" "$(logf "$META")"
SNM_RELEASE_TAG=v0.16.0 SNM_INSTALL=release SNM_MODE=open drv prepare
check "release: RELEASE_TAG is the one asked" "1 yes" "$RC $(has "$OUT" "this run installs v0.16.0, which ignores")"
SNM_INSTALL=docker SNM_IMAGE="ghcr.io/example/tn@sha256:${Z64}" SNM_DOCKER_TAG=v0.16.2 SNM_MODE=grace drv prepare
check "release: a Docker image goes by the release that names it" "1 yes" "$RC $(has "$OUT" "this run installs v0.16.2, which ignores")"
SNM_INSTALL=docker SNM_IMAGE="ghcr.io/example/tn@sha256:${Z64}" SNM_DOCKER_TAG=v0.17.0 SNM_MODE=grace drv prepare
check "release: a Docker image of a release at the floor passes" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=" "$RC $(last)"
reset
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" drv prepare
check "release: a binary that cannot be told warns and goes on" "0 yes" \
    "$RC $(has "$OUT" "Could not tell whether the node binary at ${T}/fx/opt/telcoin-network is release 0.17.0 or later, which --admission needs (an older release ignores the admission settings); writing them anyway.")"
reset
marker v0.17.0-adiri
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" drv prepare
check "install: at the floor, the operator's map is installed as the copy" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${CFG}/trusted-nodes.local.yaml" "$RC $(last)"
check "install: through tn_write_root_file, 0644, group root, from a file, the copy alone" "${CFG}/trusted-nodes.local.yaml 0644 root file" \
    "$(grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null || true)"
check "install: the bytes of the map" same "$(cmp -s "$TRUSTED" "$CFG/trusted-nodes.local.yaml" && echo same || echo differ)"
check "install: mode 0644" 644 "$(stat -c '%a' "$CFG/trusted-nodes.local.yaml" 2>/dev/null)"
check "install: the ok line" yes "$(has "$OUT" "Your trusted nodes map installed: ${CFG}/trusted-nodes.local.yaml")"
check "meta: ADMISSION_MODE recorded" "ADMISSION_MODE=closed" "$(metakey ADMISSION_MODE)"
check "meta: TRUSTED_NODES_LOCAL_FILE names the copy, TRUSTED_NODES_FILE is left to the merge" \
    "TRUSTED_NODES_LOCAL_FILE=${CFG}/trusted-nodes.local.yaml|" "$(metakey TRUSTED_NODES_LOCAL_FILE)|$(metakey TRUSTED_NODES_FILE)"
check "meta: beside the other node flag keys" "BOOTSTRAP_PEERS_FILE= STATE_EXPORT=off" "$(metakey BOOTSTRAP_PEERS_FILE) $(metakey STATE_EXPORT)"
check "render: prepare_node_extra_flags renders nothing itself" "" "$(logf "$T/render.log")"
check "install: prepare_node_extra_flags merges nothing itself" no "$([[ -e "$CFG/trusted-nodes.yaml" ]] && echo yes || echo no)"
# the second write: the render merges the copy into the map the node runs with, here
# (testnet, nothing pinned) the copy's bytes alone
SNM_MODE=closed SNM_TRUSTED="$CFG/trusted-nodes.local.yaml" drv render
check "install: the render installs the merged map through tn_write_root_file, from a file" \
    "0 ${CFG}/trusted-nodes.yaml 0644 root file" "$RC $(grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null || true)"
check "install: the merged map is the operator's, byte for byte" same "$(cmp -s "$TRUSTED" "$CFG/trusted-nodes.yaml" && echo same || echo differ)"
check "install: the merge's ok line" yes "$(has "$OUT" "Trusted nodes: 1 installed in ${CFG}/trusted-nodes.yaml: 1 from ${CFG}/trusted-nodes.local.yaml")"
check "meta: TRUSTED_NODES_FILE names the merged map" "TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml" "$(metakey TRUSTED_NODES_FILE)"
reset
marker v0.17.0
drv prepare
check "meta: no --admission records the mode and the copy empty, and no TRUSTED_NODES_FILE" "0 ADMISSION_MODE= TRUSTED_NODES_LOCAL_FILE=|" \
    "$RC $(metakey ADMISSION_MODE) $(metakey TRUSTED_NODES_LOCAL_FILE)|$(metakey TRUSTED_NODES_FILE)"
check "release: no --admission asks nothing" "no" "$(has "$OUT" "--admission needs")"
check "install: no --trusted-nodes installs nothing" "no|" "$([[ -e "$CFG/trusted-nodes.local.yaml" || -e "$CFG/trusted-nodes.yaml" ]] && echo yes || echo no)|$(grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null || true)"
# none and default remove a copy an earlier run kept; none is recorded as such
for w in none default; do
    reset
    marker v0.17.0
    cp "$TRUSTED" "$CFG/trusted-nodes.local.yaml"
    meta "ADMISSION_MODE=closed" "TRUSTED_NODES_LOCAL_FILE=${CFG}/trusted-nodes.local.yaml"
    SNM_TRUSTED="$w" drv prepare
    rec=""
    [[ "$w" == default ]] || rec=none
    check "install: --trusted-nodes ${w} removes the copy and records ${rec:-an empty TRUSTED_NODES_LOCAL_FILE}" "0 no TRUSTED_NODES_LOCAL_FILE=${rec}" \
        "$RC $([[ -e "$CFG/trusted-nodes.local.yaml" ]] && echo yes || echo no) $(metakey TRUSTED_NODES_LOCAL_FILE)"
done
reset
marker v0.17.0
# an interactive run reads the record back; a --json keygen does not
meta "ADMISSION_MODE=grace"
drv prepare
check "prepare: an interactive run keeps the recorded mode" "0 ADMISSION_MODE=grace TRUSTED_NODES_SRC=" "$RC $(last)"
meta "ADMISSION_MODE=grace"
SNM_JSON=true SNM_PHASE=keygen drv prepare
check "prepare: a --json keygen starts from its flags" "0 ADMISSION_MODE=" "$RC $(metakey ADMISSION_MODE)"

# -----------------------------------------------------------------------------
# the render: setup_admission_config
# -----------------------------------------------------------------------------
reset
cp "$T/in/nc-before" "$NC"
cp "$TRUSTED" "$CFG/trusted-nodes.local.yaml"
cp "$PEERS" "$CFG/bootstrap-peers.yaml"
SNM_MODE=closed SNM_TRUSTED="$CFG/trusted-nodes.local.yaml" SNM_PEERS="$CFG/bootstrap-peers.yaml" drv render
check "render: the arguments, the merged map" "0 ${DD} closed ${CFG}/trusted-nodes.yaml ${CFG}/bootstrap-peers.yaml" "$RC $(logf "$T/render.log")"
check "render: network-config holds the three entries" "$(cat "$T/in/nc-closed")" "$(cat "$NC")"
check "render: as the service user" yes "$(has "$(logf "$T/calls.log")" "setpriv --reuid 991 --regid 991 --clear-groups --no-new-privs -- sh")"
check "render: the ok line" yes "$(has "$OUT" "Admission settings written to ${NC} (mode Closed)")"
cp "$NC" "$T/nc-first"
SNM_MODE=closed SNM_TRUSTED="$CFG/trusted-nodes.local.yaml" SNM_PEERS="$CFG/bootstrap-peers.yaml" drv render
check "render: a second render leaves network-config byte-identical" "0 same" "$RC $(cmp -s "$T/nc-first" "$NC" && echo same || echo differ)"
check "render: a second render does not write the same merged map again" "" "$(grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null || true)"
SNM_MODE=grace drv render
check "render: no maps, both none" "0 ${DD} grace none none" "$RC $(logf "$T/render.log")"
check "render: none drops the two entries" "$(printf 'hostname: "validator-1"\nadmission:\n  mode: Grace')" "$(cat "$NC")"
check "render: no operator's map, nothing published: the merged map goes, TRUSTED_NODES_FILE empty" "no|TRUSTED_NODES_FILE=|yes" \
    "$([[ -e "$CFG/trusted-nodes.yaml" ]] && echo yes || echo no)|$(metakey TRUSTED_NODES_FILE)|$(has "$OUT" "Trusted nodes: none; ${CFG}/trusted-nodes.yaml removed")"
SNM_MODE=grace SNM_JSON=true drv render
check "render: --json logs the settings" yes "$(has "$(logf "$T/events")" '"msg":"admission: grace, trusted nodes none, committee peers none"')"
cp "$T/in/nc-closed" "$NC"
drv render
check "render: no mode calls nothing" "0||" "$RC|$(logf "$T/render.log")|$(logf "$T/calls.log")"
check "render: no mode leaves network-config as it was" same "$(cmp -s "$T/in/nc-closed" "$NC" && echo same || echo differ)"
# a map that is not one: the merged map is checked as the operator's is, so setup
# stops before the render
cp "$T/in/scalar.yaml" "$CFG/trusted-nodes.local.yaml"
SNM_MODE=closed SNM_TRUSTED="$CFG/trusted-nodes.local.yaml" drv render
check "render: a refused map stops setup before the render" "1 yes|" \
    "$RC $(has "$OUT" "The trusted nodes map merged from ${CFG}/trusted-nodes.local.yaml: ")|$(logf "$T/render.log")"
check "render: the check says why" yes "$(has "$OUT" "line 1 is not a BLS public key and a colon, with the entry indented below it; it was not installed.")"
check "render: a refused map leaves network-config as it was, and installs nothing" "same|no" \
    "$(cmp -s "$T/in/nc-closed" "$NC" && echo same || echo differ)|$([[ -e "$CFG/trusted-nodes.yaml" ]] && echo yes || echo no)"
# step_create_service: right after prepare_node_extra_flags, before anything it writes
check "order: step_create_service renders right after prepare_node_extra_flags" \
    "prepare_node_extra_flags setup_admission_config" \
    "$(sed -n '/^step_create_service() {/,/^}/p' "$SN" | grep -E '^    [a-z_]+$' | grep -A1 -x '    prepare_node_extra_flags' | tr -d ' ' | tr '\n' ' ' | sed 's/ $//')"
check "order: step_write_config does not render" 0 \
    "$(sed -n '/^step_write_config() {/,/^}/p' "$SN" | grep -c 'setup_admission_config\|tn_network_config_render')"

# -----------------------------------------------------------------------------
# the runs: keygen then finalize; an interactive run, then a re-run
# -----------------------------------------------------------------------------
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$PEERS" drv keygen
check "keygen: records the mode and the copy, no TRUSTED_NODES_FILE, and renders nothing" \
    "0 ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE=${CFG}/trusted-nodes.local.yaml||" \
    "$RC $(metakey ADMISSION_MODE) $(metakey TRUSTED_NODES_LOCAL_FILE)|$(metakey TRUSTED_NODES_FILE)|$(logf "$T/render.log")"
check "keygen: network-config untouched, nothing merged" "same|no" \
    "$(cmp -s "$T/in/nc-before" "$NC" && echo same || echo differ)|$([[ -e "$CFG/trusted-nodes.yaml" ]] && echo yes || echo no)"
SNM_JSON=true SNM_PHASE=finalize drv finalize
check "finalize: keygen's choice, read back" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${CFG}/trusted-nodes.local.yaml" "$RC $(last)"
check "finalize: rendered with the merged map and the installed peers map" "${DD} closed ${CFG}/trusted-nodes.yaml ${CFG}/bootstrap-peers.yaml" "$(logf "$T/render.log")"
check "finalize: the copy is not written again; the merged map is written once" "${CFG}/trusted-nodes.yaml 0644 root file" \
    "$(grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null || true)"
check "finalize: TRUSTED_NODES_FILE names the merged map" "TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml" "$(metakey TRUSTED_NODES_FILE)"
check "finalize: the merge's line is a log event" yes \
    "$(has "$(logf "$T/events")" "\"msg\":\"Trusted nodes: 1 installed in ${CFG}/trusted-nodes.yaml: 1 from ${CFG}/trusted-nodes.local.yaml\"")"
check "finalize: network-config" "$(cat "$T/in/nc-closed")" "$(cat "$NC")"
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$PEERS" drv interactive
check "interactive: rendered" "0 $(cat "$T/in/nc-closed")" "$RC $(cat "$NC")"
check "interactive: two writes, the copy and then the merged map" \
    "${CFG}/trusted-nodes.local.yaml 0644 root file|${CFG}/trusted-nodes.yaml 0644 root file" \
    "$(grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null | tr '\n' '|' | sed 's/|$//')"
cp "$NC" "$T/nc-run1"
cp "$META" "$T/meta-run1"
cp "$CFG/trusted-nodes.yaml" "$T/trusted-run1"
cp "$CFG/trusted-nodes.local.yaml" "$T/trusted-local-run1"
drv interactive
check "re-run: the recorded settings, read back" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${CFG}/trusted-nodes.local.yaml" "$RC $(last)"
check "re-run: rendered with the recorded peers map" "${DD} closed ${CFG}/trusted-nodes.yaml ${CFG}/bootstrap-peers.yaml" "$(logf "$T/render.log")"
check "re-run: network-config byte-identical, committee_peers kept" same "$(cmp -s "$T/nc-run1" "$NC" && echo same || echo differ)"
check "re-run: .node-meta byte-identical" same "$(cmp -s "$T/meta-run1" "$META" && echo same || echo differ)"
check "re-run: both trusted nodes maps byte-identical and not rewritten" "same same|" \
    "$(cmp -s "$T/trusted-run1" "$CFG/trusted-nodes.yaml" && echo same || echo differ) $(cmp -s "$T/trusted-local-run1" "$CFG/trusted-nodes.local.yaml" && echo same || echo differ)|$(grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null || true)"
# --trusted-nodes alone over the recorded mode: the mode is kept, the new map goes in
sed 's/^# hubs for the closed validator$/# the second hub list/' "$TRUSTED" > "$T/in/trusted-b.yaml"
chmod 0644 "$T/in/trusted-b.yaml"
SNM_TRUSTED="$T/in/trusted-b.yaml" drv interactive
check "re-run: --trusted-nodes alone keeps the recorded mode" "0 ADMISSION_MODE=closed TRUSTED_NODES_SRC=${CFG}/trusted-nodes.local.yaml" "$RC $(last)"
check "re-run: --trusted-nodes alone installs the new map, as the copy and merged" "same same" \
    "$(cmp -s "$T/in/trusted-b.yaml" "$CFG/trusted-nodes.local.yaml" && echo same || echo differ) $(cmp -s "$T/in/trusted-b.yaml" "$CFG/trusted-nodes.yaml" && echo same || echo differ)"
check_has "re-run: --trusted-nodes alone renders the new map" "  # the second hub list" "$(cat "$NC")"
# --trusted-nodes alone, nothing recorded: the read-back's pair check stops it
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_TRUSTED="$TRUSTED" drv interactive
check "interactive: --trusted-nodes alone with no recorded mode stops" "1 yes" \
    "$RC $(has "$OUT" "A trusted nodes map (${TRUSTED}) but no admission mode: pass --admission open, grace or closed.")"
check "interactive: --trusted-nodes alone with no recorded mode writes nothing" "||same" \
    "$(logf "$T/rootw.log")|$(logf "$T/render.log")|$(cmp -s "$T/in/nc-before" "$NC" && echo same || echo differ)"
# without a mode, an interactive run keeps its old peers behaviour: only the flag counts
reset
marker v0.17.0
cp "$PEERS" "$CFG/bootstrap-peers.yaml"
meta "BOOTSTRAP_PEERS_FILE=${CFG}/bootstrap-peers.yaml"
drv prepare
check "interactive: no mode, a recorded peers map is not read back" "0 BOOTSTRAP_PEERS_FILE=" "$RC $(metakey BOOTSTRAP_PEERS_FILE)"
cp "$TRUSTED" "$CFG/trusted-nodes.local.yaml"
SNM_MODE=closed SNM_TRUSTED="$CFG/trusted-nodes.local.yaml" drv summary
check_has "summary: the admission mode" "$(printf '  %-22s %s' Admission: closed)" "$OUT"
check_has "summary: the merged map, and where its entries came from" \
    "$(printf '  %-22s %s' 'Trusted nodes:' "${CFG}/trusted-nodes.yaml (1 yours, 0 published, 0 bootstrap servers)")" "$OUT"
SNM_MODE=closed SNM_TRUSTED=none drv summary
check_has "summary: none" "$(printf '  %-22s %s' 'Trusted nodes:' none)" "$OUT"
drv summary
check "summary: no mode, no trusted nodes line" no "$(has "$OUT" "Trusted nodes:")"
# a mainnet validator without --admission: nothing written, nothing recorded
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_NETWORK=mainnet drv interactive
check "mainnet: no --admission, no admission settings" "0 ADMISSION_MODE= TRUSTED_NODES_SRC=||same" \
    "$RC $(last)|$(logf "$T/render.log")|$(cmp -s "$T/in/nc-before" "$NC" && echo same || echo differ)"
# closed with no trusted nodes at all: a warning on mainnet, where validators are
# expected to trust the published trusted nodes and bootstrap servers. It comes with
# the render, after the merge, when the merged map is empty. Mainnet pins
# trusted_nodes.yaml and bootstrap_servers.yaml at v1.0.0, and the published files of
# tools/tests/trusted.d/mainnet (the files at that tag) are the chain configs of these
# runs, so a closed mainnet install trusts the 17 published nodes unless it is given
# none.
TD="$TN_TEST_DIR/trusted.d/mainnet"
W_CLOSED="Admission closed with no trusted nodes: the node admits only the previous, current and next committees and the bootstrap peers. Mainnet validators are expected to trust the published trusted nodes and bootstrap servers: run with --trusted-nodes default, or --trusted-nodes <hubs>."
for c in "mainnet closed none no" "mainnet closed trusted no" "mainnet closed word-none yes" "mainnet closed word-default no" \
    "mainnet grace none no" "testnet closed none no"; do
    # shellcheck disable=SC2086  # the case is four words, split on purpose
    set -- $c
    reset
    marker v0.17.0
    cp "$T/in/nc-before" "$NC"
    case "$3" in
        none) tr="" ;;
        trusted) tr="$TRUSTED" ;;
        *) tr="${3#word-}" ;;
    esac
    SNM_NETWORK="$1" SNM_MODE="$2" SNM_TRUSTED="$tr" SNM_CC_DIR="$TD" drv interactive
    check "warning: ${1}, ${2}, trusted map ${3}: warned ${4}" "0 ${4}" "$RC $(has "$OUT" "$W_CLOSED")"
done
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_NETWORK=mainnet SNM_MODE=closed SNM_CC_DIR="$TD" drv interactive
check "warning: mainnet, closed, no map of the operator's: the 17 published nodes trusted, no warning" "0 17 no" \
    "$RC $(grep -c '^[A-Za-z0-9]' "$CFG/trusted-nodes.yaml" 2>/dev/null) $(has "$OUT" "$W_CLOSED")"
reset
marker v0.17.0
SNM_NETWORK=mainnet SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed drv keygen
check "warning: a mainnet --json keygen no longer warns: it cannot know the defaults" "0 no no" \
    "$RC $(has "$OUT" "$W_CLOSED") $(has "$(logf "$T/events")" "$W_CLOSED")"
SNM_NETWORK=mainnet SNM_JSON=true SNM_PHASE=finalize SNM_CC_DIR="$TD" drv finalize
check "warning: the mainnet --json finalize after it trusts the published nodes: no warning" "0 no" \
    "$RC $(has "$(logf "$T/events")" "$W_CLOSED")"
reset
marker v0.17.0
SNM_NETWORK=mainnet SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed SNM_TRUSTED=none drv keygen
SNM_NETWORK=mainnet SNM_JSON=true SNM_PHASE=finalize SNM_CC_DIR="$TD" drv finalize
check "warning: the mainnet --json finalize after a keygen with --trusted-nodes none warns, as a log event" "0 yes" \
    "$RC $(has "$(logf "$T/events")" "\"msg\":\"WARNING: ${W_CLOSED}\"")"

# -----------------------------------------------------------------------------
# the allowlist: every run that completes resyncs it, a map changed or not
# -----------------------------------------------------------------------------
cat > "$T/sn/firewall-setup.sh" <<'FWS'
#!/bin/sh
printf 'firewall-setup %s stdin=%s\n' "$*" "$(cat | wc -c | tr -d ' ')" >> "$SNM_DIR/fw.log"
exit "${SNM_FW_RC:-0}"
FWS
fwlog() { logf "$T/fw.log"; }
FW_SYNC="firewall-setup --p2p-committee sync stdin=0"
FW_FIX="run: sudo bash ${T}/sn/firewall-setup.sh --p2p-committee sync"
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
meta "P2P_COMMITTEE=on"
rm -f "$T/fw.log"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" drv resync
check "allowlist: a new trusted nodes map, committee on: one sync" "0|$FW_SYNC" "$RC|$(fwlog)"
rm -f "$T/fw.log"
drv resync
check "allowlist: a re-run that changes no map: one sync all the same" "0|$FW_SYNC" "$RC|$(fwlog)"
rm -f "$T/fw.log"
SNM_TRUSTED="$T/in/trusted-b.yaml" drv resync
check "allowlist: another trusted nodes map: one sync" "0|$FW_SYNC" "$RC|$(fwlog)"
rm -f "$T/fw.log"
SNM_PEERS="$PEERS" drv resync
check "allowlist: a new bootstrap peers map: one sync" "0|$FW_SYNC" "$RC|$(fwlog)"
rm -f "$T/fw.log"
SNM_FW_RC=2 SNM_TRUSTED="$TRUSTED" drv resync
check "allowlist: a failed sync warns with the command, setup goes on" "0|$FW_SYNC|yes" \
    "$RC|$(fwlog)|$(has "$OUT" "not synced with the node's settings (firewall-setup.sh exit 2); ${FW_FIX}")"
rm -f "$T/fw.log"
SNM_FW_RC=4 SNM_TRUSTED="$TRUSTED" drv resync
check "allowlist: a kept floor (exit 4) names --accept-floor-shrink, not a plain sync" "0|yes|no" \
    "$RC|$(has "$OUT" "floor keeps addresses that the bootstrap peers map, the trusted nodes map and the genesis committee.yaml no longer hold (firewall-setup.sh exit 4, which names them), so they stay allowed; if they were taken out on purpose, drop them with: sudo bash ${T}/sn/firewall-setup.sh --p2p-committee sync --accept-floor-shrink")|$(has "$OUT" "${FW_FIX}")"
rm -f "$T/fw.log"
SNM_FW_RC=5 SNM_TRUSTED="$TRUSTED" drv resync
check "allowlist: an unfinished off (exit 5) names the rerun of off, not sync" "0|yes|no" \
    "$RC|$(has "$OUT" "not synced with the node's settings: a --p2p-committee off did not finish (firewall-setup.sh exit 5); finish it with: sudo bash ${T}/sn/firewall-setup.sh --p2p-committee off")|$(has "$OUT" "${FW_FIX}")"
rm -f "$T/fw.log"
sed 's/^P2P_COMMITTEE=on$/P2P_COMMITTEE=off/' "$META" > "$T/meta.off" && mv "$T/meta.off" "$META"
SNM_TRUSTED="$T/in/trusted-b.yaml" drv resync
check "allowlist: committee off: no sync" "0|" "$RC|$(fwlog)"
printf 'P2P_COMMITTEE=on\nP2P_COMMITTEE=on\n' >> "$META"
SNM_TRUSTED="$TRUSTED" drv resync
check "allowlist: P2P_COMMITTEE twice: no sync, says why" "0||yes" \
    "$RC|$(fwlog)|$(has "$OUT" "P2P_COMMITTEE is set more than once in .node-meta, so the P2P committee allowlist was not synced")"
# a run that installed a new map and then failed before the resync: the next run
# sees the same bytes and still resyncs, since the node it restarts runs that map
for m in trusted peers; do
    reset
    marker v0.17.0
    cp "$T/in/nc-before" "$NC"
    meta "P2P_COMMITTEE=on"
    rm -f "$T/fw.log"
    if [[ "$m" == "trusted" ]]; then
        SNM_MODE=closed SNM_TRUSTED="$TRUSTED" drv failafter
        r1="$RC|$(cmp -s "$TRUSTED" "$CFG/trusted-nodes.yaml" && echo installed)|$(fwlog)"
        SNM_MODE=closed SNM_TRUSTED="$TRUSTED" drv resync
    else
        SNM_PEERS="$PEERS" drv failafter
        r1="$RC|$(cmp -s "$PEERS" "$CFG/bootstrap-peers.yaml" && echo installed)|$(fwlog)"
        SNM_PEERS="$PEERS" drv resync
    fi
    check "allowlist: ${m} map installed by a run that failed later, no sync; the next run with it resyncs" \
        "1|installed||0|$FW_SYNC" "$r1|$RC|$(fwlog)"
done
rm -f "$T/sn/firewall-setup.sh" "$T/fw.log"
check "order: main resyncs right after it releases the lock that step_create_service held" \
    "step_create_service setup_release_lock setup_committee_resync" \
    "$(sed -n '/^main() {/,/^}/p' "$SN" | grep -E '^    [a-z_]+$' | grep -A2 -x '    step_create_service' | tr -d ' ' | tr '\n' ' ' | sed 's/ $//')"

# -----------------------------------------------------------------------------
# the genesis committee: committee_peers only from a map that lists all of it
# -----------------------------------------------------------------------------
# ten validators, as on mainnet; this node is GenesisVal0
{
    printf -- '---\nauthorities:\n'
    for i in 0 1 2 3 4 5 6 7 8 9; do
        printf '  GenesisVal%s:\n    protocol_key: GenesisVal%s\n    execution_address: "0x000000000000000000000000000000000000000%s"\n' "$i" "$i" "$i"
    done
    printf 'epoch: 0\nbootstrap_servers: {}\nnum_workers: 1\n'
} > "$T/in/committee10.yaml"
# peer KEY OCTET -- one bootstrap peers entry
peer() {
    printf '%s:\n  primary:\n    network_address: /ip4/198.51.100.%s/udp/49590/quic-v1/p2p/12D3KooWV%sP\n    network_key: 4XTTMv%sp\n  workers:\n    - network_address: /ip4/198.51.100.%s/udp/49594/quic-v1/p2p/12D3KooWV%sW\n      network_key: 4XTTMv%sw\n' \
        "$1" "$2" "$2" "$2" "$2" "$2" "$2"
}
# peers FILE N... -- a map of GenesisVal<N> for each N given, then the hub
peers() {
    local f="$1" i
    shift
    : > "$f"
    for i in "$@"; do
        peer "GenesisVal${i}" "3${i}" >> "$f"
    done
    peer HubBLSkey1 40 >> "$f"
    chmod 0644 "$f"
}
peers "$T/in/peers-all.yaml" 0 1 2 3 4 5 6 7 8 9
peers "$T/in/peers-hubs.yaml"
peers "$T/in/peers-nine.yaml" 0 1 2 3 4 6 7 8 9
peers "$T/in/peers-noself.yaml" 1 2 3 4 5 6 7 8 9
cp "$T/in/committee10.yaml" "$DD/genesis/committee.yaml"
# what the render makes of nc-before with the trusted nodes, mode closed, and no
# committee_peers
sed '/^committee_peers:/,$d' "$T/in/nc-closed" > "$T/in/nc-closed-nopeers"
CP_FLAGS="Node flags: --bootstrap-peers \"\$(cat ${CFG}/bootstrap-peers.yaml)\""
CP_LEFT="so it is not written to network-config as committee_peers: a node whose committee_peers misses a genesis validator refuses to start while its chain is at epoch 0"
# the whole committee and a hub: written as the map is, as before
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-all.yaml" drv interactive
check "committee: ten of ten and a hub, rendered with the map" "0 ${DD} closed ${CFG}/trusted-nodes.yaml ${CFG}/bootstrap-peers.yaml" \
    "$RC $(logf "$T/render.log")"
check "committee: ten of ten and a hub, network-config as before" \
    "$(cat "$T/in/nc-closed-nopeers"; echo 'committee_peers:'; sed 's/^/  /' "$T/in/peers-all.yaml")" "$(cat "$NC")"
check "committee: ten of ten and a hub, no warning" no "$(has "$OUT" "committee_peers misses")"
# a hubs-only map, nine of ten, and the nine others without this node
for c in "hubs 10 GenesisVal0…, GenesisVal1…, GenesisVal2… and 7 more" "nine 1 GenesisVal5…" "noself 1 GenesisVal0…"; do
    m="${c%% *}"; c="${c#* }"
    n="${c%% *}"; list="${c#* }"
    reset
    marker v0.17.0
    cp "$T/in/nc-before" "$NC"
    SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-${m}.yaml" drv interactive
    check "committee: ${m}, setup goes on and renders without committee_peers" \
        "0 ${DD} closed ${CFG}/trusted-nodes.yaml none" "$RC $(logf "$T/render.log")"
    check "committee: ${m}, network-config has no committee_peers" "$(cat "$T/in/nc-closed-nopeers")" "$(cat "$NC")"
    check "committee: ${m}, the warning names the gap" yes \
        "$(has "$OUT" "[WARN] ${CFG}/bootstrap-peers.yaml lacks ${n} of the 10 validators of the genesis committee in ${DD}/genesis/committee.yaml (${list}), ${CP_LEFT}")"
    check "committee: ${m}, the map is installed, recorded and on the launch line" "same|BOOTSTRAP_PEERS_FILE=${CFG}/bootstrap-peers.yaml|yes" \
        "$(cmp -s "$T/in/peers-${m}.yaml" "$CFG/bootstrap-peers.yaml" && echo same)|$(metakey BOOTSTRAP_PEERS_FILE)|$(has "$OUT" "$CP_FLAGS")"
done
# a re-run with no flags: the recorded map is read back and left out again
cp "$NC" "$T/nc-noself"
drv interactive
check "committee: a re-run reads the map back and leaves it out again" "0 ${DD} closed ${CFG}/trusted-nodes.yaml none same yes" \
    "$RC $(logf "$T/render.log") $(cmp -s "$T/nc-noself" "$NC" && echo same) $(has "$OUT" "lacks 1 of the 10 validators")"
# a re-run that brings the whole committee writes it
SNM_PEERS="$T/in/peers-all.yaml" drv interactive
check "committee: a re-run with the whole committee writes committee_peers" "0 ${DD} closed ${CFG}/trusted-nodes.yaml ${CFG}/bootstrap-peers.yaml 1" \
    "$RC $(logf "$T/render.log") $(grep -c '^committee_peers:' "$NC")"
# the map as the node reads it: GenesisVal9's block indented under GenesisVal8 is
# a field of that entry, not a validator of the map
awk '/^GenesisVal9:/ { n = 1 } /^HubBLSkey1:/ { n = 0 } { print (n ? "  " : "") $0 }' "$T/in/peers-all.yaml" > "$T/in/peers-nested.yaml"
chmod 0644 "$T/in/peers-nested.yaml"
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-nested.yaml" drv interactive
check "committee: a validator's block indented under another, left out with the gap named" "0 ${DD} closed ${CFG}/trusted-nodes.yaml none yes" \
    "$RC $(logf "$T/render.log") $(has "$OUT" "[WARN] ${CFG}/bootstrap-peers.yaml lacks 1 of the 10 validators of the genesis committee in ${DD}/genesis/committee.yaml (GenesisVal9…), ${CP_LEFT}")"
check "committee: the indented map installed as given, network-config without committee_peers" "same|$(cat "$T/in/nc-closed-nopeers")" \
    "$(cmp -s "$T/in/peers-nested.yaml" "$CFG/bootstrap-peers.yaml" && echo same)|$(cat "$NC")"
# a validator listed twice: the node takes the map on its launch line, but stops at
# every start on a committee_peers that holds it, so it is left out with the key named
{ cat "$T/in/peers-all.yaml"; peer GenesisVal3 53; } > "$T/in/peers-dup.yaml"
chmod 0644 "$T/in/peers-dup.yaml"
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-dup.yaml" drv interactive
check "committee: a validator listed twice, left out with the key named" "0 ${DD} closed ${CFG}/trusted-nodes.yaml none yes" \
    "$RC $(logf "$T/render.log") $(has "$OUT" "[WARN] ${CFG}/bootstrap-peers.yaml lists GenesisVal3… more than once at its first level, so it is not written to network-config as committee_peers: a node whose committee_peers names a key twice cannot read its network-config and refuses to start, at every epoch")"
check "committee: the map with a validator twice installed and on the launch line, network-config without committee_peers" "same|yes|$(cat "$T/in/nc-closed-nopeers")" \
    "$(cmp -s "$T/in/peers-dup.yaml" "$CFG/bootstrap-peers.yaml" && echo same)|$(has "$OUT" "$CP_FLAGS")|$(cat "$NC")"
# this node is GenesisVal0: its entry must carry the network keys of its
# node-info.yaml, at every epoch
ni0() {
    printf 'bls_public_key: GenesisVal0\np2p_info:\n  primary:\n    network_address: /ip4/198.51.100.30/udp/49590/quic-v1\n    network_key: %s\n  workers:\n    - network_address: /ip4/198.51.100.30/udp/49594/quic-v1\n      network_key: %s\n' "$1" "$2" > "$DD/node-info.yaml"
}
ni0 4XTTMv30p 4XTTMnew30w
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-all.yaml" drv interactive
check "committee: this node's entry with a worker key not its own, left out with the entry named" "0 ${DD} closed ${CFG}/trusted-nodes.yaml none yes" \
    "$RC $(logf "$T/render.log") $(has "$OUT" "[WARN] ${CFG}/bootstrap-peers.yaml has an entry for this node, GenesisVal0…, whose network keys are not this node's own (the primary and worker network_key in ${DD}/node-info.yaml), so it is not written to network-config as committee_peers: a node whose committee_peers entry for itself names other network keys than its node-info.yaml refuses to start, at every epoch.")"
check "committee: the stale entry installed and on the launch line, network-config without committee_peers" "same|yes|$(cat "$T/in/nc-closed-nopeers")" \
    "$(cmp -s "$T/in/peers-all.yaml" "$CFG/bootstrap-peers.yaml" && echo same)|$(has "$OUT" "$CP_FLAGS")|$(cat "$NC")"
ni0 4XTTMv30p 4XTTMv30w
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-all.yaml" drv interactive
check "committee: this node's entry with its own keys, rendered with the map as before" \
    "0 ${DD} closed ${CFG}/trusted-nodes.yaml ${CFG}/bootstrap-peers.yaml|$(cat "$T/in/nc-closed-nopeers"; echo 'committee_peers:'; sed 's/^/  /' "$T/in/peers-all.yaml")" \
    "$RC $(logf "$T/render.log")|$(cat "$NC")"
ni_own
# keygen, then finalize: the warning is a log event of the finalize
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-hubs.yaml" drv keygen
SNM_JSON=true SNM_PHASE=finalize drv finalize
check "committee: a --json finalize warns in a log event and writes no committee_peers" "0 yes yes 0" \
    "$RC $(has "$(logf "$T/events")" "\"msg\":\"WARNING: ${CFG}/bootstrap-peers.yaml lacks 10 of the 10 validators") $(has "$(logf "$T/events")" "\"msg\":\"admission: closed, trusted nodes ${CFG}/trusted-nodes.yaml, committee peers none\"") $(grep -c '^committee_peers' "$NC")"
# the floor: the map left out of committee_peers still feeds the allowlist
cat > "$T/sn/firewall-setup.sh" <<'FWS'
#!/bin/sh
printf 'firewall-setup %s floor-file=%s\n' "$*" "$(cat "$SNM_DIR/fx/etc/telcoin/bootstrap-peers.yaml" | wc -l | tr -d ' ')" >> "$SNM_DIR/fw.log"
FWS
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
meta "P2P_COMMITTEE=on"
rm -f "$T/fw.log"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-hubs.yaml" drv resync
check "committee: committee mode on, a hubs-only map: resynced with the installed map in place" \
    "0|firewall-setup --p2p-committee sync floor-file=$(wc -l < "$T/in/peers-hubs.yaml" | tr -d ' ')|0" \
    "$RC|$(logf "$T/fw.log")|$(grep -c '^committee_peers' "$NC")"
rm -f "$T/sn/firewall-setup.sh" "$T/fw.log"
# no committee file to check against: left out, with the reason
rm -f "$DD/genesis/committee.yaml"
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_MODE=closed SNM_TRUSTED="$TRUSTED" SNM_PEERS="$T/in/peers-all.yaml" drv interactive
check "committee: no genesis committee.yaml, the map is left out and setup goes on" "0 ${DD} closed ${CFG}/trusted-nodes.yaml none yes" \
    "$RC $(logf "$T/render.log") $(has "$OUT" "${DD}/genesis/committee.yaml cannot be read, so ${CFG}/bootstrap-peers.yaml was not checked against the genesis committee")"
# every run copies the committee file (step_write_config) before the render
check "order: step_write_config runs right before step_create_service in every run" "2 2" \
    "$(grep -c '^    step_create_service$' "$SN") $(awk '/^    step_write_config$/ { w = NR } /^    step_create_service$/ && w && NR - w <= 2 { n++ } END { print n + 0 }' "$SN")"
cp "$T/in/committee1.yaml" "$DD/genesis/committee.yaml"

# -----------------------------------------------------------------------------
# the shapes: the table of trusted_shapes.sh, which edit_config_admission_test.sh
# runs too. A map the node cannot use stops the run in the preflight, naming the
# line, the entry and the reason, with nothing installed, recorded or rendered;
# one the node binary refuses stops it at the install, the same way.
# -----------------------------------------------------------------------------
# shellcheck source=tools/tests/trusted_shapes.sh
. "$(dirname "${BASH_SOURCE[0]}")/trusted_shapes.sh"
SK1=pDmpE29YEhr93MPVPCGkWx3BsCcow4oExmxv5viJz2GTjsaXwc3YwKxE1CFdVuTVSudsFDutFSVmtgF98Abs56JZPfGQs6GzbqXDFkGA1eZx2edkwfP2Q6eRLo8coLhvTNj
SK2=rZdhyVGJAtz7kyFtFARWVVcw5DB3o9E4GvPN6zuKfUhUBGFRvEK2PgEV44CJt9wu9GMyssFQBFXRknrenuhJixo9KCADrZzHdtcvAwAYDmcLc7Ugh9epGc5LRZC5TK2hnYA
mkdir -p "$T/shapes"
# untouched -- nothing installed, recorded or rendered, network-config as before
untouched() {
    printf '%s|%s|%s' "$(logf "$T/rootw.log")$(logf "$T/render.log")" \
        "$([[ -e "$META" ]] && echo meta)$([[ -e "$CFG/trusted-nodes.yaml" || -e "$CFG/trusted-nodes.local.yaml" ]] && echo map)" \
        "$(cmp -s "$T/in/nc-before" "$NC" && echo same)"
}
while read -r class name reason; do
    shape_map "$name" "$SK1" "$SK2" > "$T/shapes/${name}.yaml"
    chmod 0644 "$T/shapes/${name}.yaml"
    reset
    marker v0.17.0
    cp "$T/in/nc-before" "$NC"
    if [[ "$class" == node ]]; then
        SNM_PARSE_ERR="$reason" SNM_MODE=closed SNM_TRUSTED="$T/shapes/${name}.yaml" drv interactive
        check "shape ${name}, ${class}: refused at the install" "1 yes" \
            "$RC $(has "$OUT" "--trusted-nodes: the node binary at ${T}/fx/opt/telcoin-network (v0.17.0) does not read ${T}/shapes/${name}.yaml (${reason}")"
        check "shape ${name}, ${class}: nothing written" "||same" "$(untouched)"
        continue
    fi
    SNM_MODE=closed SNM_TRUSTED="$T/shapes/${name}.yaml" drv interactive
    if [[ "$class" == kept || "$class" == start ]]; then
        # the copy holds the map as given, and with nothing pinned the merged map is
        # the same bytes
        check "shape ${name}, ${class}: installed, merged and rendered" "0 yes yes yes" \
            "$RC $(cmp -s "$T/shapes/${name}.yaml" "$CFG/trusted-nodes.local.yaml" && echo yes) $(cmp -s "$T/shapes/${name}.yaml" "$CFG/trusted-nodes.yaml" && echo yes) $(has "$(logf "$T/render.log")" "closed ${CFG}/trusted-nodes.yaml none")"
        continue
    fi
    check "shape ${name}, ${class}: refused in the preflight" "1 yes yes" "$RC $(has "$OUT" "--trusted-nodes: ") $(has "$OUT" "$reason")"
    check "shape ${name}, ${class}: nothing written" "||same" "$(untouched)"
    if [[ "$class" == new ]]; then
        check "shape ${name}: the refusal names the entry" yes "$(has "$OUT" "of ${SK1:0:16}...")"
    fi
done <<ROWS
$(shape_rows)
ROWS
# a --json keygen stops before the key generation; a recorded map is held to the
# same check on a re-run
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed SNM_TRUSTED="$T/shapes/dns4.yaml" drv keygen
check "shapes: a --json keygen with a DNS name stops, nothing written" "1 yes ||same" \
    "$RC $(has "$OUT" "is a DNS name (/dns4/hub.example.org") $(untouched)"
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
meta ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=$T/shapes/workers-list.yaml"
drv interactive
check "shapes: a recorded map the node cannot read stops a re-run, nothing rendered" "1 yes yes" \
    "$RC $(has "$OUT" "TRUSTED_NODES_LOCAL_FILE in ${META}: line ") $([[ ! -s "$T/render.log" ]] && cmp -s "$T/in/nc-before" "$NC" && echo yes)"
# the node binary reads the map before network-config is written, and so before
# a re-run restarts a running node: a recorded map it refuses stops the re-run
reset
marker v0.17.0
cp "$T/in/nc-before" "$NC"
meta ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=$T/shapes/well.yaml"
SNM_PARSE_ERR="data did not match any variant of untagged enum PrimaryWorkersRepr at line 1 column 132" drv interactive
check "shapes: a recorded map the node binary refuses stops a re-run, nothing rendered" "1 yes yes" \
    "$RC $(has "$OUT" "does not read ${T}/shapes/well.yaml (data did not match any variant") $([[ ! -s "$T/render.log" ]] && cmp -s "$T/in/nc-before" "$NC" && echo yes)"
# what the node binary is given: the map line for line, its workers a list,
# without a byte order mark or CRLF line ends
for name in well bom crlf; do
    reset
    marker v0.17.0
    SNM_MODE=closed SNM_TRUSTED="$T/shapes/${name}.yaml" drv interactive
    check "shapes: ${name} goes to the node binary with its workers as a list" "0 yes" \
        "$RC $(shape_map well "$SK1" "$SK2" | sed 's/^    0:$/    -/' | { if [[ "$name" == crlf ]]; then head -n 8; else cat; fi; } | cmp -s - "$T/parse.map" && echo yes)"
done
# the worker ids are those of the workers the data dir's node-info.yaml lists
printf 'p2p_info:\n  primary:\n    network_address: /ip4/127.0.0.1/udp/49590/quic-v1\n    network_key: k\n  workers:\n    - network_address: /ip4/127.0.0.1/udp/49594/quic-v1\n      network_key: k0\n    - network_address: /ip4/127.0.0.1/udp/49595/quic-v1\n      network_key: k1\n' > "$DD/node-info.yaml"
reset
SNM_MODE=closed SNM_TRUSTED="$T/shapes/well.yaml" drv init
check "shapes: worker 0 alone, the data dir's node runs two: refused in the preflight" "1 yes" \
    "$RC $(has "$OUT" "--trusted-nodes: the workers of ${SK1:0:16}... name 1 of the 2 workers this node runs: each entry holds workers 0 to 1")"
SNM_MODE=closed SNM_TRUSTED="$T/shapes/workers-three.yaml" drv init
check "shapes: workers 0, 1 and 2, the data dir's node runs two: refused, naming worker 2" "1 yes" \
    "$RC $(has "$OUT" "worker 2 of ${SK1:0:16}... is not one this node runs: it runs 2 workers, so each entry holds workers 0 to 1")"
ni_own
# the same address rule for the bootstrap peers map, which the node's own parse
# check lets through
sed 's|/ip4/198.51.100.21/udp/49590|/dns4/peer.example.org/udp/49590|' "$PEERS" > "$T/in/peers-dns.yaml"
chmod 0644 "$T/in/peers-dns.yaml"
reset
SNM_PEERS="$T/in/peers-dns.yaml" drv init
check "shapes: --bootstrap-peers with a DNS name stops in the preflight" "1 yes" \
    "$RC $(has "$OUT" "--bootstrap-peers: line 3: the network_address of PeerBLSkey1 is a DNS name (/dns4/peer.example.org")"
awk 'NR == 3 { sub(/network_address: /, "network_address:\n      ") } { print }' "$T/in/peers-dns.yaml" > "$T/in/peers-dns-next.yaml"
chmod 0644 "$T/in/peers-dns-next.yaml"
reset
SNM_PEERS="$T/in/peers-dns-next.yaml" drv init
check "shapes: --bootstrap-peers with a DNS name on the line after its key stops in the preflight" "1 yes" \
    "$RC $(has "$OUT" "--bootstrap-peers: line 4: the network_address of PeerBLSkey1 is a DNS name (/dns4/peer.example.org")"

# -----------------------------------------------------------------------------
# the library gate and --help
# -----------------------------------------------------------------------------
mkdir -p "$T/old"
cp "$SN" "$T/old/setup-node.sh"
cp -R "$TN_TEST_REPO/lib" "$T/old/lib"
printf '%s\n' 'unset -f tn_network_config_render' >> "$T/old/lib/common.sh"
RC=0
OUT="$(bash "$T/old/setup-node.sh" --help 2>&1)" || RC=$?
check "library: one without the renderer is refused" "1 yes" "$RC $(has "$OUT" "is older than this setup-node.sh: run update-scripts.sh and try again.")"
RC=0
OUT="$(bash "$SN" --help 2>&1)" || RC=$?
check "--help: both flags" "0 yes yes" "$RC $(has "$OUT" "--admission open|grace|closed") $(has "$OUT" "--trusted-nodes <file>")"
check "--help: the mainnet default and expectation" "yes yes" \
    "$(has "$OUT" "network-config alone on every network, mainnet validators") $(has "$OUT" "Mainnet validators are expected to run")"
check "--help: the read-back keys" "yes yes" "$(has "$OUT" "ADMISSION_MODE for --admission") $(has "$OUT" "TRUSTED_NODES_LOCAL_FILE for")"
check "--help: default and none" "yes yes" "$(has "$OUT" "--trusted-nodes <file>|default|none") $(has "$OUT" "none trusts no node")"

finish
