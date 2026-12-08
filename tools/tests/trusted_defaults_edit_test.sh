#!/usr/bin/env bash
# =============================================================================
# tools/tests/trusted_defaults_edit_test.sh -- edit-config.sh on a network that
# pins the published trusted nodes, bootstrap servers and genesis validators'
# peer map (the mainnet fixtures of tools/tests/trusted.d/mainnet):
#
#   admission      admission=closed merges the seven published trusted nodes and
#                  the ten bootstrap servers into trusted-nodes.yaml and
#                  network-config, records the three keys and gives the 27
#                  privileged peers of a node outside the committee as an
#                  ordinary line; closed again changes nothing; open takes the
#                  defaults out and closed puts them back;
#   trusted_nodes  a FILE is kept as the operator's copy, byte for byte, and
#                  merged first: an entry that names a published key with the
#                  same network keys is one entry, one that names it with
#                  another network key is refused with nothing written, and so
#                  is a hub with this node's own network key or one network key
#                  under two hubs; default (also from the menu) drops the copy
#                  and keeps the defaults; none removes both maps and warns on
#                  mainnet, and a later admission edit keeps it;
#   genesis        a genesis validator set to closed is told how to dial the
#                  other validators, and open or grace is not;
#                  bootstrap_peers=<the pinned committee_peers.yaml> merges
#                  again, compared with the trusted nodes, and writes
#                  committee_peers; an operator's entry that contradicts a
#                  validator's is refused while that map is the bootstrap map,
#                  whichever edit comes second, and merged once it is not;
#   servers        the pinned bootstrap_servers.yaml as the bootstrap peers map is
#                  not written as committee_peers, which one ordinary line says; a
#                  map of the operator's without the genesis validators is warned
#                  about;
#   missing pins   a published file missing or changed in the pinned directory
#                  refuses a closed edit, naming menu 13, with nothing written;
#                  an open edit does not read it;
#   legacy         a host set up by an older release (TRUSTED_NODES_FILE alone)
#                  has that map taken as the operator's copy, then merged, and
#                  the next edit changes nothing; a missing one is refused;
#   the restart    a node that does not come back has both maps, network-config
#                  and .node-meta put back byte for byte;
#   menu 13        after a pin move the map is merged again from the tag's files
#                  before the chain configs are copied, then the node restarts
#                  and the P2P committee allowlist is synced, also when the merge
#                  changed nothing; a merge the new pins refuse leaves the chain
#                  configs and every file as they were;
#   stopped        menu 13 on a host set up by an older release, stopped by
#                  SIGTERM once the chain configs are copied, leaves .node-meta
#                  naming the operator's copy, and the next edit counts the
#                  published nodes as published; a host left with the merged
#                  map in TRUSTED_NODES_FILE's file and another copy is refused,
#                  naming both, until trusted_nodes names the copy again;
#   the budget     past 64 privileged peers the count is a warning, and every
#                  entry is kept;
#   no count       a count that cannot be made (a genesis committee.yaml that
#                  names no validator, a node-info.yaml without bls_public_key)
#                  is a warning with its reason, and the edit goes on.
#
#   bash tools/tests/trusted_defaults_edit_test.sh
#   docker run --rm -v "$PWD:/w" -w /w bash:3.2 bash tools/tests/run.sh tools/tests/trusted_defaults_edit_test.sh
#
# The driver of edit_config_admission_test.sh: a copy of edit-config.sh without
# its last line (main "$@") is sourced by a driver that runs one case per call.
# The root writers (tn_write_root_file, tn_backup_file, tn_restore_backup) are
# stand-ins that write as the current user and log what they were given;
# systemctl, the committee guard, the epoch wait, the lock, tn_launch_runner and
# the node's parse check are stand-ins too, and tn_as_service_user runs through
# the setpriv, id and getent PATH stubs of that test. tn_network_config_render is
# the library's own behind a wrapper that logs its arguments (and, for the case
# refresh-term, which installs main's EXIT and TERM traps first, sends the run
# SIGTERM as the render ends). The pins are the
# stand-ins of trusted_defaults_setup_test.sh: on mainnet tn_chain_config_pin,
# tn_bootstrap_servers_pin, tn_trusted_nodes_pin and tn_committee_peers_pin
# print the sha256 of the file of that name under pins/mainnet, and
# tn_chain_configs_tag prints pins/mainnet/TAG. The pinned directory
# (tn_chain_configs_dir mainnet), where edit-config reads the published files,
# holds the six files of that tag; menu 13's tn_chain_configs_from_tag is a
# stand-in that copies the files at the tag (tag/) there. Maintainer tooling (not
# updater-tracked). bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$TN_TEST_TMP"
MF="$TN_TEST_DIR/trusted.d/mainnet"
ORIG_PATH="$PATH"
export ECA_DIR="$T"
FX="$T/fx"
CFG="$FX/etc/telcoin"
DD="$FX/var/lib/telcoin"
NC="$DD/network-config"
META="$CFG/.node-meta"
DEST="$CFG/trusted-nodes.yaml"
LOCAL="$CFG/trusted-nodes.local.yaml"
PEERS="$CFG/bootstrap-peers.yaml"
LAUNCH="$FX/usr/local/libexec/telcoin/tn-start"
MARKER="$FX/opt/telcoin/telcoin-network.version"
# the pinned directory, the files the pins describe, and the files at the tag
PINDIR="$CFG/chain-configs/mainnet"
PIN="$T/pins/mainnet"
TAGF="$T/tag"

has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}
# macOS has shasum and no sha256sum; edit_restore_one hashes with sha256sum
if ! command -v sha256sum >/dev/null 2>&1; then
    # shellcheck disable=SC2329  # exported for the driver, which calls it
    sha256sum() { shasum -a 256 "$@"; }
    export -f sha256sum
fi

# ---- the copy of edit-config.sh, the driver and the stubs ---------------------
mkdir -p "$T/ec" "$T/bin" "$T/bk" "$T/in" "$T/snap" "$CFG" "$DD" "$FX/opt/telcoin" \
    "$FX/usr/local/libexec/telcoin" "$FX/etc/systemd/system"
grep -v '^main "\$@"$' "$TN_TEST_REPO/edit-config.sh" > "$T/ec/edit-config.sh"
ln -s "$TN_TEST_REPO/lib" "$T/ec/lib"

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
# log the account options and the command, then run the command as the current
# user; mv loses -T, which busybox and macOS mv lack
opts=""
while [ $# -gt 0 ] && [ "$1" != -- ]; do opts="$opts $1"; shift; done
[ $# -gt 0 ] && shift
printf 'setpriv%s -- %s\n' "$opts" "${1:-}" >> "$TN_NC_CALLS"
if [ "${1:-}" = mv ]; then
    for a in "$@"; do
        shift
        [ "$a" = -T ] || set -- "$@" "$a"
    done
fi
exec "$@"
STUB
chmod 0755 "$T/bin/id" "$T/bin/getent" "$T/bin/setpriv"
# firewall-setup.sh beside the copy logs its calls with the restarts
cat > "$T/ec/firewall-setup.sh" <<'FWS'
#!/bin/sh
printf 'firewall-setup %s\n' "$*" >> "$ECA_DIR/calls.log"
FWS

cat > "$T/ec/drv.sh" <<'DRV'
# drv.sh CASE [ARG...] -- source the copy of edit-config.sh, then run one case.
TN_ROOT_PREFIX="$ECA_DIR/fx"
source "$ECA_DIR/ec/edit-config.sh"
set +e
SERVICE_USER=telcoin
SERVICE_GROUP=telcoin
JSON_MODE="${ECA_JSON:-false}"
exec 3>>"$ECA_DIR/events"
rec() { printf '%s\n' "$*" >> "$ECA_DIR/calls.log"; }
tn_write_root_file() {
    local how=file
    if [ -p /dev/stdin ]; then how=pipe; fi
    printf '%s %s %s %s\n' "$1" "$2" "${3:-root}" "$how" >> "$ECA_DIR/rootw.log"
    cat > "$1" && chmod "$2" "$1"
}
tn_backup_file() {
    local copy
    copy="$(mktemp "$ECA_DIR/bk/${2:-${1##*/}}.XXXXXX")" || return 2
    cat -- "$1" > "$copy" || return 2
    printf '%s %s\n' "$copy" "$(sha256sum < "$copy" | cut -d' ' -f1)"
}
tn_restore_backup() {
    [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$2" ] || return 1
    tn_write_root_file "$3" "$4" "${5:-root}" < "$1"
}
# seq_next FILE -- print the first word of FILE and drop it from the file
seq_next() {
    local seq first
    seq="$(cat "$1")"
    first="${seq%% *}"
    if [ "$seq" = "$first" ]; then : > "$1"; else printf '%s' "${seq#* }" > "$1"; fi
    printf '%s\n' "$first"
}
# is-active answers with the next word of active.seq (then 0)
systemctl() {
    local rc=0
    rec "systemctl $*"
    if [ "$1" = is-active ] && [ -s "$ECA_DIR/active.seq" ]; then
        rc="$(seq_next "$ECA_DIR/active.seq")"
    fi
    return "$rc"
}
sleep() { rec "sleep $*"; }
chown() { :; }
tn_committee_down_guard() { rec guard; return 0; }
tn_wait_restart_window() { rec wait; return 0; }
tn_host_baseline_refresh() { :; }
tn_local_rpc_url() { printf 'http://127.0.0.1:8545\n'; }
tn_launch_runner() { printf '%s\n' "binary:$ECA_DIR/fx/opt/telcoin/telcoin-network"; }
tn_node_has_flag() { return 0; }
tn_node_parse_check() { return 0; }
edit_require_root() { :; }
edit_lock() { EDIT_LOCK_HELD=true; return 0; }
resolve_target() {
    TARGET_SERVICE=telcoin
    TARGET_SERVICE_FILE="$ECA_DIR/fx/etc/systemd/system/telcoin.service"
    TARGET_LAUNCH_FILE="$ECA_DIR/fx/usr/local/libexec/telcoin/tn-start"
}
eval "real_render() $(declare -f tn_network_config_render | sed 1d)"
# ECA_STOP=render: the run (the driver's shell, $$) is sent SIGTERM as the render
# ends; the render itself runs in a command substitution
tn_network_config_render() {
    local rc=0
    rec "render $*"
    real_render "$@" || rc=$?
    if [ "${ECA_STOP:-}" = render ]; then kill -TERM $$; fi
    return "$rc"
}
# the pins: on mainnet the sha256 of pins/mainnet/<file>, nothing when it is absent,
# and the tag in pins/mainnet/TAG; on any other network the library's own
eval "real_chain_config_pin() $(declare -f tn_chain_config_pin | sed 1d)"
eval "real_bootstrap_servers_pin() $(declare -f tn_bootstrap_servers_pin | sed 1d)"
eval "real_trusted_nodes_pin() $(declare -f tn_trusted_nodes_pin | sed 1d)"
eval "real_committee_peers_pin() $(declare -f tn_committee_peers_pin | sed 1d)"
eval "real_chain_configs_tag() $(declare -f tn_chain_configs_tag | sed 1d)"
mainnet_pin() {
    [ -f "$ECA_DIR/pins/mainnet/$1" ] || return 0
    sha256sum < "$ECA_DIR/pins/mainnet/$1" | cut -d' ' -f1
}
tn_chain_config_pin() {
    if [ "${1:-}" = mainnet ]; then mainnet_pin "${2:-}"; return 0; fi
    real_chain_config_pin "$@"
}
tn_bootstrap_servers_pin() {
    if [ "${1:-}" = mainnet ]; then mainnet_pin bootstrap_servers.yaml; return 0; fi
    real_bootstrap_servers_pin "$@"
}
tn_trusted_nodes_pin() {
    if [ "${1:-}" = mainnet ]; then mainnet_pin trusted_nodes.yaml; return 0; fi
    real_trusted_nodes_pin "$@"
}
tn_committee_peers_pin() {
    if [ "${1:-}" = mainnet ]; then mainnet_pin committee_peers.yaml; return 0; fi
    real_committee_peers_pin "$@"
}
tn_chain_configs_tag() {
    if [ "${1:-}" = mainnet ]; then cat "$ECA_DIR/pins/mainnet/TAG"; return 0; fi
    real_chain_configs_tag "$@"
}
# menu 13's helper: the files at the tag into the pinned directory, logged
tn_chain_configs_from_tag() {
    rec "from_tag $2"
    cp "$ECA_DIR/tag/"* "$(tn_chain_configs_dir "$2")/"
}
NO_EPOCH_WAIT="${ECA_NO_WAIT:-false}"
resolve_target
case "$1" in
    set) EDIT_SET_PAIR="$2"; run_set ;;
    show) show_current_config ;;
    menu-trusted) edit_trusted_nodes ;;
    # a repository checkout, so menu 13 offers no clone
    refresh) mkdir -p "${TN_ROOT_PREFIX}${TN_SOURCE_DIR}/.git"; refresh_chain_configs ;;
    # menu 13 under the EXIT and TERM traps main installs, sent SIGTERM as the
    # render ends
    refresh-term)
        trap edit_on_exit EXIT
        trap 'EDIT_SIGNAL=TERM; exit 143' TERM
        ECA_STOP=render
        mkdir -p "${TN_ROOT_PREFIX}${TN_SOURCE_DIR}/.git"
        refresh_chain_configs
        ;;
esac
DRV

# drv CASE [ARG...] -- run the driver with the stubs first on PATH; OUT (stdout
# and stderr together) and RC; the logs start empty.
drv() {
    rm -f "$T/rootw.log" "$T/events"
    : > "$T/calls.log"
    RC=0
    OUT="$(PATH="$T/bin:$ORIG_PATH" bash "$T/ec/drv.sh" "$@" 2>&1 < "${DRV_IN:-/dev/null}")" || RC=$?
}
logf() { if [[ -f "$1" ]]; then cat "$1"; fi; }
calls() { grep -E '^(guard|wait|render|systemctl restart)' "$T/calls.log" | tr '\n' ';'; }
fwcalls() { grep -E '^(systemctl restart|firewall-setup)' "$T/calls.log" | tr '\n' ';'; }
metakey() { grep "^$1=" "$META" 2>/dev/null || true; }
records() { printf '%s %s %s\n' "$(metakey ADMISSION_MODE)" "$(metakey TRUSTED_NODES_LOCAL_FILE)" "$(metakey TRUSTED_NODES_FILE)"; }
same() { if cmp -s "$1" "$2"; then echo same; else echo differ; fi; }
exists() { if [[ -e "$1" ]]; then echo yes; else echo no; fi; }
# map_keys FILE -- the keys at the first level of a map file, in file order
map_keys() { awk '/^[A-Za-z0-9]+:[ \t]*$/ { print substr($0, 1, index($0, ":") - 1) }' "$1" 2>/dev/null; }
nkeys() { map_keys "$1" | wc -l | tr -d ' '; }
# nc_keys SECTION -- the keys of network-config's SECTION, in file order
nc_keys() {
    awk -v s="$1:" '
        $0 == s { f = 1; next }
        /^[^ ]/ { f = 0 }
        f && /^  [A-Za-z0-9]+:[ \t]*$/ { k = $1; print substr(k, 1, length(k) - 1) }' "$NC" 2>/dev/null
}
nc_mode() { sed -n 's/^  mode: //p' "$NC"; }
# entry FILE KEY -- KEY's entry in the map FILE, as written
entry() { awk -v k="${2}:" '$0 == k { f = 1; print; next } f && /^[^ ]/ { exit } f { print }' "$1"; }
rootw() { grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null | tr '\n' '|' | sed 's/|$//'; }
# snap -- keep the files an edit that is refused or put back must leave
# byte-identical; changed says which of them differ from the kept ones (nothing
# when none does)
SNAP_FILES="$NC $DEST $LOCAL $META $PEERS $LAUNCH"
snap() {
    local f
    rm -f "$T/snap/"*
    for f in $SNAP_FILES; do
        if [[ -e "$f" ]]; then cp "$f" "$T/snap/${f##*/}"; fi
    done
}
changed() {
    local f out=""
    for f in $SNAP_FILES; do
        if [[ -e "$f" || -e "$T/snap/${f##*/}" ]]; then
            cmp -s "$f" "$T/snap/${f##*/}" 2>/dev/null || out="${out:+${out} }${f##*/}"
        fi
    done
    printf '%s\n' "$out"
}
launch() {  # launch [peers]
    if [[ "${1:-}" == peers ]]; then
        # shellcheck disable=SC2016  # the $(cat ...) belongs in the launch file as text
        printf '#!/bin/bash\nexec /opt/telcoin/telcoin-network node --datadir /var/lib/telcoin --bootstrap-peers "$(cat /etc/telcoin/bootstrap-peers.yaml)" --http -vvv\n' > "$LAUNCH"
    else
        printf '#!/bin/bash\nexec /opt/telcoin/telcoin-network node --datadir /var/lib/telcoin --http -vvv\n' > "$LAUNCH"
    fi
}

# ---- inputs -------------------------------------------------------------------
# fx_entry FILE N -- the Nth entry of a published map: its key, then the primary's
# network_address and network_key, then worker 0's
fx_entry() {
    awk -v want="$2" '
        /^[A-Za-z0-9]+:[ \t]*$/ { n++; if (n == want) k = substr($0, 1, index($0, ":") - 1); next }
        n == want && /network_address:/ { a[++na] = $NF }
        n == want && /network_key:/ { b[++nb] = $NF }
        END { print k, a[1], b[1], a[2], b[2] }' "$1"
}
# shellcheck disable=SC2046  # five words, split on purpose
set -- $(fx_entry "$MF/committee_peers.yaml" 1)
V1_KEY="$1" V1_PA="$2" V1_PK="$3" V1_WA="$4" V1_WK="$5"
# shellcheck disable=SC2046  # five words, split on purpose
set -- $(fx_entry "$MF/committee_peers.yaml" 2)
V2_KEY="$1" V2_PA="$2" V2_PK="$3" V2_WA="$4" V2_WK="$5"
# shellcheck disable=SC2046  # five words, split on purpose
set -- $(fx_entry "$MF/bootstrap_servers.yaml" 1)
S1_KEY="$1" S1_PA="$2" S1_PK="$3" S1_WA="$4" S1_WK="$5"
S10_KEY="$(map_keys "$MF/bootstrap_servers.yaml" | tail -n 1)"
set --
# ni KEY PRIMARY-ADDRESS PRIMARY-KEY WORKER-ADDRESS WORKER-KEY -- this node's
# node-info.yaml, one worker
ni() {
    printf 'bls_public_key: %s\np2p_info:\n  primary:\n    network_address: %s\n    network_key: %s\n  workers:\n    - network_address: %s\n      network_key: %s\n' \
        "$@" > "$DD/node-info.yaml"
}
# a genesis validator: the first of committee_peers.yaml; a node in no published map
ni_validator() { ni "$V1_KEY" "$V1_PA" "$V1_PK" "$V1_WA" "$V1_WK"; }
OWNK="own$(printf '%0128d' 0 | tr 0 x)"
ni_observer() { ni "$OWNK" /ip4/198.51.100.99/udp/49590/quic-v1 4XTTMownp /ip4/198.51.100.99/udp/49594/quic-v1 4XTTMownw; }

# hubs N -- N operator's hubs in block YAML, keyed hubAA..., hubAB... (131
# characters), each with its own network keys and address
hubs() {
    awk -v n="$1" 'BEGIN {
        al = "ABCDEFGHJKLMNPQRSTUVWXYZ"
        pad = sprintf("%126s", ""); gsub(/ /, "a", pad)
        for (i = 0; i < n; i++) {
            id = substr(al, int(i / 24) + 1, 1) substr(al, i % 24 + 1, 1)
            printf "hub%s%s:\n", id, pad
            printf "  primary:\n    network_address: /ip4/203.0.113.%d/udp/49590/quic-v1/p2p/12D3KooWHub%sP\n    network_key: 4XTTMhub%sp\n", i + 10, id, id
            printf "  workers:\n    0:\n      network_address: /ip4/203.0.113.%d/udp/49594/quic-v1/p2p/12D3KooWHub%sW\n      network_key: 4XTTMhub%sw\n", i + 10, id, id
        }
    }'
}
# block KEY PRIMARY-ADDRESS PRIMARY-KEY WORKER-ADDRESS WORKER-KEY -- one entry as an
# operator writes it, and as the merge writes a published one: worker ids, no rpc
block() {
    printf '%s:\n  primary:\n    network_address: %s\n    network_key: %s\n  workers:\n    0:\n      network_address: %s\n      network_key: %s\n' "$@"
}
# server1 PRIMARY-KEY -- the first bootstrap server, with that primary network key
server1() { block "$S1_KEY" "$S1_PA" "$1" "$S1_WA" "$S1_WK"; }
{ echo "# the operator's two hubs"; hubs 2; } > "$T/in/hubs.yaml"
{ cat "$T/in/hubs.yaml"; server1 "$S1_PK"; } > "$T/in/hubs-server.yaml"
{ cat "$T/in/hubs.yaml"; server1 4XTTMconflictingprimary; } > "$T/in/hubs-conflict.yaml"
# the second genesis validator under another primary network key
{ cat "$T/in/hubs.yaml"; block "$V2_KEY" "$V2_PA" 4XTTMconflictingprimary "$V2_WA" "$V2_WK"; } > "$T/in/hubs-validator.yaml"
sed 's/ 4XTTMhubABp$/ 4XTTMownp/' "$T/in/hubs.yaml" > "$T/in/hubs-ownkey.yaml"
sed 's/ 4XTTMhubABp$/ 4XTTMhubAAp/' "$T/in/hubs.yaml" > "$T/in/hubs-twice.yaml"
hubs 50 > "$T/in/hubs-50.yaml"
# the bootstrap servers at later tags: the last one gone; the first one under a new
# primary network key
awk '/^[A-Za-z0-9]+:[ \t]*$/ { n++ } n < 10 { print }' "$MF/bootstrap_servers.yaml" > "$T/in/servers-9.yaml"
sed "s/ ${S1_PK}\$/ 4XTTMrotatedprimary/" "$MF/bootstrap_servers.yaml" > "$T/in/servers-rotated.yaml"
printf 'genesis:\n  chainId: 8991\n# the mainnet fixture\n' > "$T/in/genesis.yaml"
printf 'parameters: the mainnet fixture\n' > "$T/in/parameters.yaml"
printf 'parameters: the mainnet fixture, a later tag\n' > "$T/in/parameters-2.yaml"
# the node's default network-config
printf 'hostname: '"''"'\nadmission:\n  mode: Open\n  snapshot_max_age_secs: 300\npeer_readiness_timeout:\n  secs: 120\n  nanos: 0\nbootstrap_peers: {}\ntrusted_nodes: {}\ncommittee_peers: {}\n' > "$T/in/default.yaml"
chmod 0644 "$T/in/"*

# chain_configs TAG -- the six mainnet files at TAG: the files at the tag, the pins
# that describe them, the pinned directory, and the data dir's three
chain_configs() {
    rm -rf "$TAGF" "$PIN" "$PINDIR"
    mkdir -p "$TAGF" "$PIN" "$PINDIR" "$DD/genesis"
    cp "$T/in/genesis.yaml" "$T/in/parameters.yaml" "$MF/committee.yaml" "$MF/bootstrap_servers.yaml" \
        "$MF/trusted_nodes.yaml" "$MF/committee_peers.yaml" "$TAGF/"
    chmod 0644 "$TAGF"/*
    cp "$TAGF"/* "$PIN/"
    cp "$TAGF"/* "$PINDIR/"
    printf '%s\n' "$1" > "$PIN/TAG"
    cp "$TAGF/genesis.yaml" "$TAGF/committee.yaml" "$DD/genesis/"
    cp "$TAGF/parameters.yaml" "$DD/parameters.yaml"
}
# pin_move TAG FILE SRC -- the pins move to TAG, where FILE is SRC; the pinned
# directory and the data dir keep what they hold until menu 13
pin_move() {
    cp "$3" "$TAGF/$2"
    cp "$3" "$PIN/$2"
    printf '%s\n' "$1" > "$PIN/TAG"
}
# reset [META LINE...] -- a mainnet node outside the committee: the node's default
# network-config, no map, no peers, release v0.17.0, the chain configs at v1.0.0,
# a .node-meta holding DATA_DIR, NETWORK=mainnet and the lines given
reset() {
    local l
    cp "$T/in/default.yaml" "$NC"
    rm -f "$DEST" "$LOCAL" "$PEERS" "$T/active.seq"
    launch
    printf 'v0.17.0\n' > "$MARKER"
    printf 'DATA_DIR=%s\nNETWORK=mainnet\n' "$DD" > "$META"
    for l in "$@"; do printf '%s\n' "$l" >> "$META"; done
    chmod 0600 "$META"
    chain_configs v1.0.0
    ni_observer
    DRV_IN=""
    unset ECA_JSON ECA_NO_WAIT
}

W_CLOSED="Admission closed with no trusted nodes: the node admits only the previous, current and next committees and the bootstrap peers. Mainnet validators are expected to trust the published trusted nodes and bootstrap servers: run with --set trusted_nodes=default, or --set trusted_nodes=<hubs>."
H_GENESIS="This node is a genesis validator: to dial the other validators at start and write committee_peers, run edit-config.sh --set bootstrap_peers=${PINDIR}/committee_peers.yaml."
# priv P V T D -- the privileged peer count past the node's reserve; priv_over the
# same past the 128 connections of a swarm
priv() {
    printf '%s privileged peers on each swarm: %s genesis validators besides this node and %s trusted nodes (%s of them validators too). The node reserves 50 connections per swarm for privileged peers, sized for 25 at two connections each; past that they also use the connections public peers share, up to 128 in all. Every entry is kept.' "$@"
}
priv_over() {
    printf '%s privileged peers on each swarm: %s genesis validators besides this node and %s trusted nodes (%s of them validators too). At two connections each that is more than the 128 connections a swarm holds, so the node cannot keep all of them connected at once. Every entry is kept; consider removing some of your own trusted nodes.' "$@"
}
DEFAULTS="$(map_keys "$MF/trusted_nodes.yaml"; map_keys "$MF/bootstrap_servers.yaml")"
HUBS="$(map_keys "$T/in/hubs.yaml")"
VALIDATORS="$(map_keys "$MF/committee_peers.yaml")"
RESTART="guard;wait;guard;systemctl restart telcoin;"

# -----------------------------------------------------------------------------
# admission: closed merges the defaults in, open takes them out
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=open "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
drv set admission=closed
check "admission=closed: an open mainnet node outside the committee: rc 0, mode Closed" "0 Closed" "$RC $(nc_mode)"
check "admission=closed: 17 trusted nodes, the published trusted nodes first, then the bootstrap servers" "$DEFAULTS" "$(map_keys "$DEST")"
check "admission=closed: network-config trusts the merged map" "$DEFAULTS" "$(nc_keys trusted_nodes)"
check "admission=closed: a bootstrap server's entry is written with worker ids and without rpc: ~" "$(server1 "$S1_PK")" "$(entry "$DEST" "$S1_KEY")"
check "admission=closed: the merged map installed root 0644 from a file, no operator's copy" "${DEST} 0644 root file no" "$(rootw) $(exists "$LOCAL")"
check "admission=closed: rendered with the merged map, then restarted" "render ${DD} closed ${DEST} none;${RESTART}" "$(calls)"
check_has "admission=closed: the merge's line" "  [OK]  Trusted nodes: 17 installed in ${DEST}: 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
check "admission=closed: the three records" "ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE= TRUSTED_NODES_FILE=${DEST}" "$(records)"
check_has "admission=closed: 27 privileged peers, an ordinary line" "  ->  $(priv 27 10 17 0)" "$OUT"
check "admission=closed: the count is not a warning; no closed warning, no genesis hint" "no no no" \
    "$(has "$OUT" "[WARN] 27 privileged") $(has "$OUT" "Admission closed with no") $(has "$OUT" "genesis validator:")"
snap
drv set admission=closed
check "admission=closed again: nothing changed, no restart, every file byte-identical" "0 yes||" \
    "$RC $(has "$OUT" "admission is already closed; nothing changed")|$(calls | sed 's/^render[^;]*;//')|$(changed)"
drv set admission=open
check_has "admission=open: the defaults merged out, the map removed, with the line" "  [OK]  Trusted nodes: none; ${DEST} removed" "$OUT"
check "admission=open: rc 0, no map, network-config Open without trusted nodes" "0 no Open " "$RC $(exists "$DEST") $(nc_mode) $(nc_keys trusted_nodes)"
check "admission=open: rendered with no map, then restarted" "render ${DD} open none none;${RESTART}" "$(calls)"
check "admission=open: the records, no count" "ADMISSION_MODE=open TRUSTED_NODES_LOCAL_FILE= TRUSTED_NODES_FILE= no" "$(records) $(has "$OUT" "privileged peers")"
drv set admission=closed
check "admission=closed once more: the defaults merged in again" "0 ${DEFAULTS} ${DEST}" "$RC $(map_keys "$DEST") $(metakey TRUSTED_NODES_FILE | cut -d= -f2)"

# -----------------------------------------------------------------------------
# trusted_nodes: FILE, default and none on a closed mainnet node
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
drv set "trusted_nodes=$T/in/hubs-server.yaml"
check "trusted_nodes=FILE: two hubs and a bootstrap server's key with the same keys: rc 0, the copy holds the file's bytes" "0 same" \
    "$RC $(same "$T/in/hubs-server.yaml" "$LOCAL")"
check "trusted_nodes=FILE: the copy, then the merged map, root 0644 from a file" "${LOCAL} 0644 root file|${DEST} 0644 root file" "$(rootw)"
check "trusted_nodes=FILE: the map holds 19 entries: the operator's three, then the published ones they do not name" \
    "$(map_keys "$T/in/hubs-server.yaml"; map_keys "$MF/trusted_nodes.yaml"; map_keys "$MF/bootstrap_servers.yaml" | grep -vx "$S1_KEY")" \
    "$(map_keys "$DEST")"
check "trusted_nodes=FILE: network-config trusts the merged map" "$(map_keys "$DEST")" "$(nc_keys trusted_nodes)"
check_has "trusted_nodes=FILE: the merge's line" \
    "  [OK]  Trusted nodes: 19 installed in ${DEST}: 3 from ${LOCAL}, 7 from trusted_nodes.yaml and 9 bootstrap servers at v1.0.0" "$OUT"
check "trusted_nodes=FILE: the three records" "ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE=${LOCAL} TRUSTED_NODES_FILE=${DEST}" "$(records)"
check_has "trusted_nodes=FILE: 29 privileged peers" "  ->  $(priv 29 10 19 0)" "$OUT"
drv show
check "show: the merged map and the operator's copy" "yes yes" \
    "$(has "$OUT" "Trusted nodes:               ${DEST}") $(has "$OUT" "Your trusted nodes:          ${LOCAL}")"
snap
drv set "trusted_nodes=$T/in/hubs-conflict.yaml"
check "trusted_nodes=FILE: a bootstrap server's key with another network_key: refused, naming the key, both files and the swarm" "1 yes" \
    "$RC $(has "$OUT" "Trusted nodes: ${S1_KEY:0:16}… has network key 4XTTMconflicting… for its primary in ${LOCAL} and ${S1_PK:0:16}… in ${PINDIR}/bootstrap_servers.yaml; the node refuses to start with both. Correct or remove the entry in ${LOCAL}.")"
check "trusted_nodes=FILE: refused: nothing rendered or restarted, every file put back byte for byte" "|" "$(calls)|$(changed)"
# the network keys the node refuses at start within the operator's map: one of this
# node's own, and one under two keys
drv set "trusted_nodes=$T/in/hubs-ownkey.yaml"
check "trusted_nodes=FILE: a hub with this node's own network key: refused, naming the entry and node-info.yaml, nothing changed" "1 yes " \
    "$RC $(has "$OUT" "for its primary in ${LOCAL}, which is one of this node's own network keys (${DD}/node-info.yaml); the node refuses to start with it. Correct or remove the entry in ${LOCAL}.") $(changed)"
drv set "trusted_nodes=$T/in/hubs-twice.yaml"
check "trusted_nodes=FILE: one network key under two hubs: refused, nothing changed" "1 yes " \
    "$RC $(has "$OUT" "Trusted nodes: network key 4XTTMhubAAp… is the primary network key of hubAAaaaaaaaaaaa… in ${LOCAL} and the primary network key of hubABaaaaaaaaaaa… in ${LOCAL}; the node refuses to start with both. Correct or remove the entry in ${LOCAL}.") $(changed)"
drv set trusted_nodes=default
check "trusted_nodes=default: rc 0, the copy removed, 17 entries" "0 no ${DEFAULTS}" "$RC $(exists "$LOCAL") $(map_keys "$DEST")"
check "trusted_nodes=default: network-config trusts the defaults" "$DEFAULTS" "$(nc_keys trusted_nodes)"
check_has "trusted_nodes=default: the merge's line" "  [OK]  Trusted nodes: 17 installed in ${DEST}: 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
check "trusted_nodes=default: TRUSTED_NODES_LOCAL_FILE empty, the mode kept" "ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE= TRUSTED_NODES_FILE=${DEST}" "$(records)"
check "trusted_nodes=default: restarted" "render ${DD} closed ${DEST} none;${RESTART}" "$(calls)"
drv set trusted_nodes=none
check "trusted_nodes=none: rc 0, both maps removed, network-config without trusted nodes" "0 no no Closed " \
    "$RC $(exists "$DEST") $(exists "$LOCAL") $(nc_mode) $(nc_keys trusted_nodes)"
check "trusted_nodes=none: rendered with no map; TRUSTED_NODES_LOCAL_FILE none, TRUSTED_NODES_FILE empty" \
    "render ${DD} closed none none;${RESTART} ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE=none TRUSTED_NODES_FILE=" "$(calls) $(records)"
check_has "trusted_nodes=none: the closed warning" "  [WARN] ${W_CLOSED}" "$OUT"
check "trusted_nodes=none: no count" no "$(has "$OUT" "privileged peers")"
snap
drv set admission=closed
check "trusted_nodes=none, then admission=closed: none kept, nothing changed, the warning again" "0 yes yes " \
    "$RC $(has "$OUT" "nothing changed") $(has "$OUT" "[WARN] ${W_CLOSED}") $(changed)"
drv show
check "show: no map, and none of the published ones either" "yes yes" \
    "$(has "$OUT" "Trusted nodes:               none") $(has "$OUT" "Your trusted nodes:          none, and not the published ones either (trusted_nodes=none)")"
drv set trusted_nodes=default
check "trusted_nodes=default after none: the defaults back" "0 ${DEFAULTS} TRUSTED_NODES_LOCAL_FILE=" "$RC $(map_keys "$DEST") $(metakey TRUSTED_NODES_LOCAL_FILE)"
# the menu offers default too
drv set "trusted_nodes=$T/in/hubs.yaml"
DRV_IN="$T/in/menu.txt"
printf 'default\ny\n\n' > "$DRV_IN"
drv menu-trusted
DRV_IN=""
check "menu: default over the operator's copy: the copy removed, 17 entries, restarted" "no ${DEFAULTS} yes" \
    "$(exists "$LOCAL") $(map_keys "$DEST") $(has "$(calls)" "systemctl restart telcoin")"

# -----------------------------------------------------------------------------
# genesis: a genesis validator's hint, and the committee peers map compared
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=open "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
ni_validator
drv set admission=grace
check "genesis: admission=grace on a genesis validator: no hint, no count" "0 no no" \
    "$RC $(has "$OUT" "genesis validator:") $(has "$OUT" "privileged peers")"
drv set admission=closed
check "genesis: admission=closed: 17 trusted nodes, no committee_peers" "0 ${DEFAULTS} " "$RC $(map_keys "$DEST") $(nc_keys committee_peers)"
check_has "genesis: 26 privileged peers, an ordinary line" "  ->  $(priv 26 9 17 0)" "$OUT"
check_has "genesis: the hint names the pinned committee_peers.yaml" "  ->  ${H_GENESIS}" "$OUT"
check "genesis: the hint changes nothing else: no bootstrap map, the launch line as it was" "no 0" \
    "$(exists "$PEERS") $(grep -c -- '--bootstrap-peers' "$LAUNCH")"
ECA_JSON=true drv set admission=open
ECA_JSON=true drv set admission=closed
check "genesis: in --json the hint is a log event" "0 yes" "$RC $(has "$(logf "$T/events")" "{\"event\":\"log\",\"msg\":\"${H_GENESIS}\"}")"
drv set "bootstrap_peers=${PINDIR}/committee_peers.yaml"
check "genesis: bootstrap_peers=<the pinned committee_peers.yaml>: installed byte for byte, on the launch line" "0 same yes" \
    "$RC $(same "$MF/committee_peers.yaml" "$PEERS") $(has "$(cat "$LAUNCH")" "--bootstrap-peers \"\$(cat ${PEERS})\"")"
check_has "genesis: merged again, compared with the trusted nodes: the 17 kept" \
    "  [OK]  Trusted nodes: 17 installed in ${DEST}: 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
check "genesis: rendered with the merged map and the peers map" yes "$(has "$(calls)" "render ${DD} closed ${DEST} ${PEERS}")"
check "genesis: committee_peers is every genesis validator, the trusted nodes the defaults" "${VALIDATORS}|${DEFAULTS}" \
    "$(nc_keys committee_peers)|$(nc_keys trusted_nodes)"
check_has "genesis: 26 privileged peers again" "  ->  $(priv 26 9 17 0)" "$OUT"
snap
drv set admission=closed
check "genesis: admission=closed again: nothing changed, no hint" "0 yes no " \
    "$RC $(has "$OUT" "nothing changed") $(has "$OUT" "genesis validator:") $(changed)"
ECA_JSON=true drv set admission=open
ECA_JSON=true drv set admission=closed
check "genesis: no hint once the committee peers map is the bootstrap map, --json too" "0 no" "$RC $(has "$(logf "$T/events")" "genesis validator:")"
# the second validator under another network key in the operator's map: refused
# while the bootstrap map is committee_peers.yaml, whichever edit comes second
snap
drv set "trusted_nodes=$T/in/hubs-validator.yaml"
check "genesis: a validator's key with another network_key in the operator's map: refused against the bootstrap map" "1 yes" \
    "$RC $(has "$OUT" "Trusted nodes: ${V2_KEY:0:16}… has network key 4XTTMconflicting… for its primary in ${LOCAL} and ${V2_PK:0:16}… in ${PEERS}; the node refuses to start with both. Correct or remove the entry in ${LOCAL}.")"
check "genesis: refused: nothing rendered or restarted, every file put back byte for byte" "|" "$(calls)|$(changed)"
drv set bootstrap_peers=none
check "genesis: bootstrap_peers=none: off the launch line, committee_peers gone, merged again: the 17 kept" "0 0  ${DEFAULTS}" \
    "$RC $(grep -c -- '--bootstrap-peers' "$LAUNCH") $(nc_keys committee_peers) $(map_keys "$DEST")"
check_has "genesis: bootstrap_peers=none: the merge's line" \
    "  [OK]  Trusted nodes: 17 installed in ${DEST}: 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
drv set "trusted_nodes=$T/in/hubs-validator.yaml"
check "genesis: the same map with no committee peers map to compare: merged, 20 entries" "0 20" "$RC $(nkeys "$DEST")"
check_has "genesis: the trusted validator counts once" "  ->  $(priv 28 9 20 1)" "$OUT"
snap
drv set "bootstrap_peers=${PINDIR}/committee_peers.yaml"
check "genesis: then bootstrap_peers=<the pinned committee_peers.yaml>: refused, naming the operator's copy and the bootstrap map" "1 yes" \
    "$RC $(has "$OUT" "Trusted nodes: ${V2_KEY:0:16}… has network key 4XTTMconflicting… for its primary in ${LOCAL} and ${V2_PK:0:16}… in ${PEERS}; the node refuses to start with both. Correct or remove the entry in ${LOCAL}.")"
check "genesis: refused: nothing restarted, the launch line, the maps and network-config put back" "|" \
    "$(calls | sed 's/^render[^;]*;//')|$(changed)"

# -----------------------------------------------------------------------------
# the published bootstrap servers as the bootstrap peers map: they are not the
# genesis validators, which is said in one ordinary line; a map of the operator's
# without them is warned about
# -----------------------------------------------------------------------------
CP_SERVERS="committee_peers is not written: the bootstrap peers are the published bootstrap servers, not the genesis validators."
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
drv set "bootstrap_peers=${PINDIR}/bootstrap_servers.yaml"
check "servers: bootstrap_peers=<the pinned bootstrap_servers.yaml>: installed byte for byte, on the launch line, no committee_peers" "0 same yes " \
    "$RC $(same "$MF/bootstrap_servers.yaml" "$PEERS") $(has "$(cat "$LAUNCH")" "--bootstrap-peers \"\$(cat ${PEERS})\"") $(nc_keys committee_peers)"
check_has "servers: one ordinary line says why" "  ->  ${CP_SERVERS}" "$OUT"
check "servers: no warning that the map lacks the genesis validators" no "$(has "$OUT" "lacks 10 of the 10 validators")"
ECA_JSON=true drv set admission=grace
check "servers: the next render, --json: the line as a log event, no warning" "0 yes no" \
    "$RC $(has "$(logf "$T/events")" "{\"event\":\"log\",\"msg\":\"${CP_SERVERS}\"}") $(has "$(logf "$T/events")" "lacks 10 of the 10 validators")"
# the same servers with a line of the operator's: a map of the operator's
{ cat "$MF/bootstrap_servers.yaml"; printf '# my servers\n'; } > "$T/in/servers-mine.yaml"
chmod 0644 "$T/in/servers-mine.yaml"
drv set "bootstrap_peers=$T/in/servers-mine.yaml"
check "servers: an operator's map without the genesis validators: warned, not the ordinary line" "0 yes no" \
    "$RC $(has "$OUT" "[WARN] ${PEERS} lacks 10 of the 10 validators") $(has "$OUT" "$CP_SERVERS")"

# -----------------------------------------------------------------------------
# a published file missing or changed in the pinned directory
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
drv set admission=closed
rm -f "$PINDIR/bootstrap_servers.yaml"
snap
drv set admission=closed
check "missing: bootstrap_servers.yaml missing: refused, naming the file and menu 13" "1 yes yes" \
    "$RC $(has "$OUT" "[WARN] ${PINDIR}/bootstrap_servers.yaml is missing or not a regular file.") $(has "$OUT" "[ERROR] the pinned bootstrap_servers.yaml is missing or changed in ${PINDIR}; run menu 13 (Refresh Chain Configs) first")"
check "missing: nothing rendered or restarted, every file byte-identical" "|" "$(calls)|$(changed)"
drv set "trusted_nodes=$T/in/hubs.yaml"
check "missing: trusted_nodes=FILE refused the same way, every file byte-identical" "1 yes " \
    "$RC $(has "$OUT" "[ERROR] the pinned bootstrap_servers.yaml is missing or changed in ${PINDIR}; run menu 13 (Refresh Chain Configs) first") $(changed)"
cp "$MF/bootstrap_servers.yaml" "$PINDIR/"
printf '# changed\n' >> "$PINDIR/trusted_nodes.yaml"
drv set admission=closed
check "missing: a changed trusted_nodes.yaml: refused, naming its sha256 and menu 13" "1 yes yes " \
    "$RC $(has "$OUT" "[WARN] ${PINDIR}/trusted_nodes.yaml: sha256 ") $(has "$OUT" "[ERROR] the pinned trusted_nodes.yaml is missing or changed in ${PINDIR}; run menu 13 (Refresh Chain Configs) first") $(changed)"
rm -f "$PINDIR/bootstrap_servers.yaml"
drv set admission=open
check "missing: admission=open does not read them: the defaults merged out" "0 no ADMISSION_MODE=open" "$RC $(exists "$DEST") $(metakey ADMISSION_MODE)"

# -----------------------------------------------------------------------------
# legacy: a host set up by an older release
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=closed "TRUSTED_NODES_FILE=${DEST}"
cp "$T/in/hubs.yaml" "$DEST"
drv show
check "legacy: show names TRUSTED_NODES_FILE's map as the operator's" yes "$(has "$OUT" "Your trusted nodes:          ${DEST}")"
drv set admission=closed
check "legacy: TRUSTED_NODES_FILE alone: rc 0, its map becomes the operator's copy, byte for byte" "0 same" "$RC $(same "$T/in/hubs.yaml" "$LOCAL")"
check "legacy: then merged: the operator's entries first, then the defaults" "$(printf '%s\n%s' "$HUBS" "$DEFAULTS")" "$(map_keys "$DEST")"
check_has "legacy: the merge's line" \
    "  [OK]  Trusted nodes: 19 installed in ${DEST}: 2 from ${LOCAL}, 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
check "legacy: TRUSTED_NODES_LOCAL_FILE names the copy, TRUSTED_NODES_FILE the merged map" \
    "ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE=${LOCAL} TRUSTED_NODES_FILE=${DEST}" "$(records)"
check "legacy: rendered with the merged map, then restarted" "render ${DD} closed ${DEST} none;${RESTART}" "$(calls)"
snap
drv set admission=closed
check "legacy: the next edit changes nothing" "0 yes " "$RC $(has "$OUT" "nothing changed") $(changed)"
reset ADMISSION_MODE=closed "TRUSTED_NODES_FILE=$T/gone.yaml"
snap
drv set admission=closed
check "legacy: a recorded map that is missing: refused, naming the record" "1 yes" \
    "$RC $(has "$OUT" "TRUSTED_NODES_FILE in .node-meta names $T/gone.yaml, which is missing; set trusted_nodes to the map again, or to none, first")"
check "legacy: refused: nothing rendered or restarted, every file byte-identical" "|" "$(calls)|$(changed)"

# -----------------------------------------------------------------------------
# before the pins: a closed host set up by the release that pinned the mainnet chain
# configs and bootstrap servers but not trusted_nodes.yaml or committee_peers.yaml.
# Its pinned directory lacks those two, its bootstrap peers map is the bootstrap
# servers, it trusts no node and records no TRUSTED_NODES_LOCAL_FILE.
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=closed "TRUSTED_NODES_FILE=" "BOOTSTRAP_PEERS_FILE=${PEERS}" P2P_COMMITTEE=on
ni_validator
cp "$MF/bootstrap_servers.yaml" "$PEERS"
chmod 0644 "$PEERS"
launch peers
rm -f "$PINDIR/trusted_nodes.yaml" "$PINDIR/committee_peers.yaml"
snap
drv set admission=closed
check "before the pins: an edit that merges is refused, naming trusted_nodes.yaml and menu 13, every file byte-identical" "1 yes " \
    "$RC $(has "$OUT" "[ERROR] the pinned trusted_nodes.yaml is missing or changed in ${PINDIR}; run menu 13 (Refresh Chain Configs) first") $(changed)"
DRV_IN="$T/in/menu.txt"
printf 'y\ny\n\n' > "$DRV_IN"
drv refresh
DRV_IN=""
check "before the pins: menu 13 fetches the tag's files and merges the 17 published nodes in" "0 yes same same ${DEFAULTS}" \
    "$RC $(has "$(logf "$T/calls.log")" "from_tag mainnet") $(same "$MF/trusted_nodes.yaml" "$PINDIR/trusted_nodes.yaml") $(same "$MF/committee_peers.yaml" "$PINDIR/committee_peers.yaml") $(map_keys "$DEST")"
check "before the pins: the bootstrap peers map it recorded is kept, on the launch line" "same 1 BOOTSTRAP_PEERS_FILE=${PEERS}" \
    "$(same "$MF/bootstrap_servers.yaml" "$PEERS") $(grep -c -- '--bootstrap-peers' "$LAUNCH") $(metakey BOOTSTRAP_PEERS_FILE)"
check "before the pins: the records" "ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE= TRUSTED_NODES_FILE=${DEST}" "$(records)"
drv set admission=closed
check_has "before the pins: then admission=closed tells this genesis validator how to take committee_peers.yaml" "  ->  ${H_GENESIS}" "$OUT"

# -----------------------------------------------------------------------------
# the restart: a node that does not come back has the edit put back
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
drv set "trusted_nodes=$T/in/hubs.yaml"
snap
export ECA_JSON=true ECA_NO_WAIT=true
printf '1 0' > "$T/active.seq"
drv set trusted_nodes=default
check "restart: trusted_nodes=default, the node does not come back: rc 1, the restart, then the rollback restart" \
    "1 render ${DD} closed ${DEST} none;guard;systemctl restart telcoin;systemctl restart telcoin;" "$RC $(calls)"
check "restart: the operator's copy, the merged map, network-config and .node-meta put back byte for byte" "" "$(changed)"
check "restart: the done event" yes \
    "$(has "$(logf "$T/events")" '"event":"done","ok":false,"rolled_back":true,"field":"trusted_nodes"')"
printf '1 0' > "$T/active.seq"
drv set admission=open
check "restart: admission=open, the node does not come back: the defaults and every file put back" "1 " "$RC $(changed)"
unset ECA_JSON ECA_NO_WAIT

# -----------------------------------------------------------------------------
# menu 13: the chain-config refresh merges again
# -----------------------------------------------------------------------------
# a closed node with the operator's two hubs and P2P_COMMITTEE on; the pins move to
# a tag whose bootstrap servers lack the last one
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE=" P2P_COMMITTEE=on
drv set "trusted_nodes=$T/in/hubs.yaml"
pin_move v1.0.1 bootstrap_servers.yaml "$T/in/servers-9.yaml"
DRV_IN="$T/in/menu.txt"
printf 'y\ny\n\n' > "$DRV_IN"
drv refresh
check "menu 13: after a pin move of bootstrap_servers.yaml alone: rc 0, not taken as current, the tag's files read" "0 no yes same" \
    "$RC $(has "$OUT" "Nothing to refresh") $(has "$(logf "$T/calls.log")" "from_tag mainnet") $(same "$T/in/servers-9.yaml" "$PINDIR/bootstrap_servers.yaml")"
check "menu 13: merged before the copy" "Merging the trusted nodes map again|Copying chain configs" \
    "$(grep -o -E 'Merging the trusted nodes map again|Copying chain configs' <<< "$OUT" | tr '\n' '|' | sed 's/|$//')"
check "menu 13: the map follows the new servers and keeps the operator's entries" \
    "$(printf '%s\n' "$HUBS"; map_keys "$MF/trusted_nodes.yaml"; map_keys "$T/in/servers-9.yaml")" "$(map_keys "$DEST")"
check "menu 13: the server the tag dropped is gone, from network-config too" "0 0" \
    "$(map_keys "$DEST" | grep -cx "$S10_KEY") $(nc_keys trusted_nodes | grep -cx "$S10_KEY")"
check_has "menu 13: the merge's line" \
    "  [OK]  Trusted nodes: 18 installed in ${DEST}: 2 from ${LOCAL}, 7 from trusted_nodes.yaml and 9 bootstrap servers at v1.0.1" "$OUT"
check_has "menu 13: 28 privileged peers" "  ->  $(priv 28 10 18 0)" "$OUT"
check "menu 13: the copy and the records stay" "same ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE=${LOCAL} TRUSTED_NODES_FILE=${DEST}" \
    "$(same "$T/in/hubs.yaml" "$LOCAL") $(records)"
check "menu 13: restarted, then the P2P committee allowlist synced" "systemctl restart telcoin;firewall-setup --p2p-committee sync;" "$(fwcalls | sed "s# --drop-floor-from [^;]*##")"
# the pins move to a tag with new parameters alone: the map is the same, nothing of
# it is written, and the floor is synced all the same
pin_move v1.0.2 parameters.yaml "$T/in/parameters-2.yaml"
snap
printf 'y\ny\n\n' > "$DRV_IN"
drv refresh
check "menu 13: new parameters alone: copied into the data dir, the merged map unchanged" "0 same same" \
    "$RC $(same "$T/in/parameters-2.yaml" "$DD/parameters.yaml") $(same "$T/snap/trusted-nodes.yaml" "$DEST")"
check_has "menu 13: new parameters alone: the merge's line" \
    "  [OK]  Trusted nodes: 18 installed in ${DEST}: 2 from ${LOCAL}, 7 from trusted_nodes.yaml and 9 bootstrap servers at v1.0.2" "$OUT"
check "menu 13: new parameters alone: restarted, then the P2P committee allowlist synced" "systemctl restart telcoin;firewall-setup --p2p-committee sync;" "$(fwcalls)"
# the operator's map lists the first bootstrap server with its keys at v1.0.0; at
# the next tag that server has a new primary network key, and its parameters change
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE=" P2P_COMMITTEE=on
drv set "trusted_nodes=$T/in/hubs-server.yaml"
check "menu 13: the operator's map names the first bootstrap server as published: 19 entries" "0 19" "$RC $(nkeys "$DEST")"
pin_move v1.0.3 bootstrap_servers.yaml "$T/in/servers-rotated.yaml"
pin_move v1.0.3 parameters.yaml "$T/in/parameters-2.yaml"
snap
DRV_IN="$T/in/menu.txt"
printf 'y\ny\n\n' > "$DRV_IN"
drv refresh
check "menu 13: the server's new network key contradicts the operator's entry: refused, naming both files" "0 yes" \
    "$RC $(has "$OUT" "Trusted nodes: ${S1_KEY:0:16}… has network key ${S1_PK:0:16}… for its primary in ${LOCAL} and 4XTTMrotatedprim… in ${PINDIR}/bootstrap_servers.yaml; the node refuses to start with both. Correct or remove the entry in ${LOCAL}.")"
check_has "menu 13: refused: then Chain configs unchanged." "  [ERROR] The trusted nodes map was not merged again (see above). Chain configs unchanged." "$OUT"
check "menu 13: refused: the data dir keeps its chain configs, every file byte-identical" "same " \
    "$(same "$T/in/parameters.yaml" "$DD/parameters.yaml") $(changed)"
check "menu 13: refused: nothing rendered, restarted or synced" "|" "$(calls)|$(fwcalls)"
DRV_IN=""

# -----------------------------------------------------------------------------
# legacy, stopped: menu 13 on a host set up by an older release, stopped by SIGTERM
# once the chain configs are copied, as network-config is written
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=closed "TRUSTED_NODES_FILE=${DEST}"
cp "$T/in/hubs.yaml" "$DEST"
pin_move v1.0.1 bootstrap_servers.yaml "$T/in/servers-9.yaml"
DRV_IN="$T/in/menu.txt"
printf 'y\ny\n\n' > "$DRV_IN"
drv refresh-term
DRV_IN=""
check "legacy, stopped: rc 143, nothing put back: the operator's copy and the merged map stay, network-config rendered" "143 no same 18 render ${DD} closed ${DEST} none;" \
    "$RC $(has "$OUT" "rolled back") $(same "$T/in/hubs.yaml" "$LOCAL") $(nkeys "$DEST") $(calls)"
check "legacy, stopped: .node-meta names the operator's copy already" \
    "ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE=${LOCAL} TRUSTED_NODES_FILE=${DEST}" "$(records)"
drv set admission=closed
check "legacy, stopped: the next edit keeps the operator's two hubs as the copy" "0 same" "$RC $(same "$T/in/hubs.yaml" "$LOCAL")"
check_has "legacy, stopped: the next edit counts the published nodes as published" \
    "  [OK]  Trusted nodes: 18 installed in ${DEST}: 2 from ${LOCAL}, 7 from trusted_nodes.yaml and 9 bootstrap servers at v1.0.1" "$OUT"
# a host a run without that record left behind: the merged map in trusted-nodes.yaml,
# the operator's in the copy, and .node-meta without TRUSTED_NODES_LOCAL_FILE
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
drv set "trusted_nodes=$T/in/hubs.yaml"
grep -v '^TRUSTED_NODES_LOCAL_FILE=' "$META" > "$T/meta.tmp"
cat "$T/meta.tmp" > "$META"
snap
drv set admission=closed
check "legacy, left behind: the next edit is refused, naming both maps, every file byte-identical" "1 yes " \
    "$RC $(has "$OUT" "TRUSTED_NODES_FILE in .node-meta names ${DEST} as your trusted nodes map (a host set up by an older release), but ${LOCAL} already exists and differs from it: an edit stopped after it merged the published nodes into ${DEST} leaves them that way, so neither is taken as yours. Check ${LOCAL}, then set trusted_nodes to your map again (${LOCAL} itself, if it is yours), or to default or none") $(changed)"
check "legacy, left behind: refused: nothing rendered or restarted" "" "$(calls)"
drv set "trusted_nodes=${LOCAL}"
check "legacy, left behind: trusted_nodes=<the copy> takes it as the operator's map again" \
    "0 same ADMISSION_MODE=closed TRUSTED_NODES_LOCAL_FILE=${LOCAL} TRUSTED_NODES_FILE=${DEST}" "$RC $(same "$T/in/hubs.yaml" "$LOCAL") $(records)"
check_has "legacy, left behind: then the published nodes count as published" \
    "  [OK]  Trusted nodes: 19 installed in ${DEST}: 2 from ${LOCAL}, 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"

# -----------------------------------------------------------------------------
# the budget: past 64 privileged peers the count is a warning
# -----------------------------------------------------------------------------
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
drv set "trusted_nodes=$T/in/hubs-50.yaml"
check "budget: 50 hubs of the operator's and the 17 defaults: installed, every entry kept" "0 67 67" \
    "$RC $(nkeys "$DEST") $(nc_keys trusted_nodes | wc -l | tr -d ' ')"
check_has "budget: 77 privileged peers is a warning" "  [WARN] $(priv_over 77 10 67 0)" "$OUT"

# -----------------------------------------------------------------------------
# no count: a count that cannot be made is a warning, and the edit goes on
# -----------------------------------------------------------------------------
# the data dir's genesis committee.yaml names no validator
reset ADMISSION_MODE=open "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
printf -- '---\nauthorities: {}\n' > "$DD/genesis/committee.yaml"
drv set admission=closed
check "no count: admission=closed with a genesis committee.yaml that names no validator: rc 0, mode Closed, the defaults merged" \
    "0 Closed ${DEFAULTS}" "$RC $(nc_mode) $(map_keys "$DEST")"
check_has "no count: the reason is a warning" \
    "  [WARN] cannot count the privileged peers: ${DD}/genesis/committee.yaml names no validator under authorities" "$OUT"
check "no count: and not an ordinary line" no "$(has "$OUT" "  ->  cannot count the privileged peers")"
# node-info.yaml has no bls_public_key; with no trusted node, since the merge of
# any map reads that key first and refuses
reset ADMISSION_MODE=closed "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
grep -v '^bls_public_key:' "$DD/node-info.yaml" > "$T/ni.tmp"
cat "$T/ni.tmp" > "$DD/node-info.yaml"
drv set trusted_nodes=none
check "no count: trusted_nodes=none with no bls_public_key in node-info.yaml: rc 0, no map, mode Closed" "0 no Closed" \
    "$RC $(exists "$DEST") $(nc_mode)"
check_has "no count: no BLS key: the reason is a warning" \
    "  [WARN] cannot count the privileged peers: cannot read this node's BLS key from ${DD}/node-info.yaml" "$OUT"
check "no count: no BLS key: and not an ordinary line" no "$(has "$OUT" "  ->  cannot count the privileged peers")"

finish
