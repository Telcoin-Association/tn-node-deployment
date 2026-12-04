#!/usr/bin/env bash
# =============================================================================
# tools/tests/trusted_defaults_setup_test.sh -- setup-node.sh on a network that
# pins the published trusted nodes, bootstrap servers and genesis validators'
# peer map (the mainnet fixtures of tools/tests/trusted.d/mainnet):
#
#   genesis        a closed install whose node is a genesis validator, with no
#                  --bootstrap-peers, takes committee_peers.yaml as its bootstrap
#                  map (on the launch line and as committee_peers), trusts the
#                  seven published trusted nodes and the ten bootstrap servers,
#                  and gives its 26 privileged peers as an ordinary line;
#   observer       any other node takes bootstrap_servers.yaml, writes no
#                  committee_peers, trusts the same 17 nodes and gives 27;
#   operator       the operator's map is kept as the copy, byte for byte, and
#                  merged first: an entry that names a published key with the
#                  same network keys is one entry, and one that names it with
#                  another network key stops setup before the merged map or
#                  network-config is written, a genesis validator's key too when
#                  the bootstrap map is committee_peers.yaml; this node's own
#                  entry is left out with a line; the merged map is checked by
#                  the release and against the 64 KiB limit, a refusal naming
#                  its sources;
#   none, default  none trusts no node, the defaults included, removes both
#                  maps and warns on mainnet, now and at the next run; default
#                  drops the operator's copy and keeps the defaults;
#   the re-runs    a re-run with no flags leaves the maps, network-config and
#                  .node-meta byte-identical; after a pin move the map follows
#                  the new bootstrap servers and keeps the operator's entries; a
#                  host set up by an older release (TRUSTED_NODES_FILE alone) has
#                  that map taken as the operator's copy, then merged;
#   --json         keygen installs the copy and merges nothing; finalize merges,
#                  with its lines as log events; a finalize with no --genesis-dir
#                  fetches the pinned set, the published files with it, and ends
#                  with the maps and network-config of an interactive install;
#   open, grace    the operator's map alone, the bootstrap servers as the
#                  bootstrap map, no count; a switch to closed merges the
#                  defaults in and a switch back takes them out;
#   testnet        the library's own pins, none of them set: as on main;
#   stale keys     a genesis validator whose node-info.yaml names other network
#                  keys keeps committee_peers.yaml on its launch line, left out of
#                  network-config with the existing warning;
#   --bootstrap-peers  no genesis default, and the operator's peers map is not
#                  compared with the trusted nodes;
#   the copy       a genesis validator whose chain-config directory lacks the
#                  pinned committee_peers.yaml, holds another one or one others
#                  cannot read stops before anything is copied; an observer does
#                  not read it; a missing or changed trusted_nodes.yaml or
#                  bootstrap_servers.yaml stops a closed install there too, a
#                  first install, a --json finalize and a re-run after a pin move
#                  alike, and the refused run leaves the host's files as it found
#                  them; open, grace, none and a file pinned to nothing read
#                  neither; one replaced after that check is refused by the
#                  merge's check of its copy; with no chain configs found the
#                  hint names the pinned files a closed install reads;
#   the read-back  with no mode, a recorded bootstrap map is kept where only
#                  committee_peers.yaml is pinned;
#   the bound      a published file past 64 KiB, or one with no end, is read 65537
#                  bytes far at the merge and by the bootstrap map's installer, and
#                  the copy is refused and removed;
#   a signal       with main's traps, TERM while the merge's copies exist, or right
#                  after the merged map is installed, leaves neither the copies nor
#                  the merge's temp file;
#   the budget     past 64 privileged peers the count is a warning, and every
#                  entry is kept; a count that cannot be made (node-info.yaml
#                  with no bls_public_key, a committee with no validator) is a
#                  warning too, in --json a log event that starts WARNING:.
#
#   bash tools/tests/trusted_defaults_setup_test.sh
#   docker run --rm -v "$PWD:/w" -w /w bash:3.2 bash tools/tests/run.sh tools/tests/trusted_defaults_setup_test.sh
#
# The driver of setup_node_admission_test.sh: a copy of setup-node.sh without its
# last line (main "$@") is sourced by a driver that runs one case per call, the
# steps of an install in main's order (init_node_extra_flags,
# prepare_node_extra_flags, step_write_config from a --genesis-dir, then
# prepare_node_extra_flags and setup_admission_config as step_create_service runs
# them; a finalize runs finalize_node_extra_flags and finalize_chain_configs before
# step_write_config, as json_phase_finalize does). tn_write_root_file,
# tn_node_has_flag, tn_node_parse_check, install_bootstrap_peers and
# ensure_chain_configs_available (which copies the pinned set from pins/<network>
# into tn_chain_configs_dir) are stand-ins, with the setpriv, id and getent PATH stubs
# of that test; tn_network_config_render is the library's own behind a wrapper that
# logs its arguments, mktemp the real one behind a wrapper that can swap the
# bootstrap map's source first (SNM_GROW), and tn_chain_config_extra_check the real one
# behind a wrapper that can swap the file after it (SNM_SWAP). With SNM_TRAPS the driver sets main's own
# traps (its trap lines, from declare -f main), and SNM_KILL sends it TERM from the
# check of the merge's copy or the write of the merged map. The pins are stand-ins too: on mainnet tn_chain_config_pin,
# tn_bootstrap_servers_pin, tn_trusted_nodes_pin and tn_committee_peers_pin print
# the sha256 of the file of that name under pins/mainnet (nothing when it is
# absent), and tn_chain_configs_tag prints pins/mainnet/TAG; on testnet they are
# the library's own. Maintainer tooling (not updater-tracked). bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$TN_TEST_TMP"
SN="$TN_TEST_REPO/setup-node.sh"
FX="$TN_TEST_DIR/trusted.d/mainnet"
TFX="$TN_TEST_DIR/genesis.d/testnet"
ORIG_PATH="$PATH"
export SNM_DIR="$T"
CFG="$T/fx/etc/telcoin"
DD="$T/fx/var/lib/telcoin"
NC="$DD/network-config"
META="$CFG/.node-meta"
# the run's chain-config directory (--genesis-dir), and the files the mainnet pins
# describe
CC="$T/cc"
PIN="$T/pins/mainnet"
# where a finalize with no --genesis-dir has the pinned set fetched
# (tn_chain_configs_dir mainnet under the driver's TN_ROOT_PREFIX)
PCC="$T/root$CFG/chain-configs/mainnet"

has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}

# ---- the copy of setup-node.sh, the driver and the stubs ----------------------
mkdir -p "$T/sn" "$T/bin" "$T/root" "$CFG" "$DD" "$T/fx/opt" "$T/in" "$T/snap"
grep -v '^main "\$@"$' "$SN" > "$T/sn/setup-node.sh"
ln -s "$TN_TEST_REPO/lib" "$T/sn/lib"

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
# drv.sh CASE -- source the copy of setup-node.sh, then run one case; the
# variables the case ends with go to SNM_DIR/vars.
# SNM_FSIZE=KIB: the case's file-size limit, so a read with no end fails at it instead
# of filling the disk (and dumps no core)
if [ -n "${SNM_FSIZE:-}" ]; then ulimit -c 0; ulimit -f "$SNM_FSIZE"; fi
TN_ROOT_PREFIX="$SNM_DIR/root"
source "$SNM_DIR/sn/setup-node.sh"
set +e
CONFIG_DIR="$SNM_DIR/fx/etc/telcoin"
DATA_DIR="$SNM_DIR/fx/var/lib/telcoin"
NETWORK="${SNM_NETWORK:-mainnet}"
JSON_MODE="${SNM_JSON:-false}"
JSON_PHASE="${SNM_PHASE:-}"
ADMISSION_MODE="${SNM_MODE:-}"
TRUSTED_NODES_SRC="${SNM_TRUSTED:-}"
BOOTSTRAP_PEERS_SRC="${SNM_PEERS:-}"
TN_GENESIS_DIR="${SNM_GENESIS_DIR-$SNM_DIR/cc}"
INSTALL_METHOD=existing
BINARY_PATH="$SNM_DIR/fx/opt/telcoin-network"
SERVICE_USER=telcoin
SERVICE_GROUP=telcoin
exec 3>>"$SNM_DIR/events"
tn_write_root_file() {
    local how=file rc=0
    if [ -p /dev/stdin ]; then how=pipe; fi
    printf '%s %s %s %s\n' "$1" "$2" "${3:-root}" "$how" >> "$SNM_DIR/rootw.log"
    cat > "$1" && chmod "$2" "$1" || rc=$?
    # as the real one leaves it: its own temp file was named there until the rename
    TN_INFLIGHT_TMP=""
    # SNM_KILL=write: the run gets TERM as the merged map is installed
    if [ "${SNM_KILL:-}" = write ] && [ "$1" = "$CONFIG_DIR/trusted-nodes.yaml" ]; then kill -TERM $$; fi
    return "$rc"
}
tn_node_has_flag() { return 0; }
# the node's parse check: SNM_PARSE_ERR makes it refuse with that reason, as clap
# words it; each call logs the merge's temp file, which the exit trap removes on a
# signal (SETUP_MERGE_TMP), to inflight.log
tn_node_parse_check() {
    printf '%s\n' "${SETUP_MERGE_TMP:-}" >> "$SNM_DIR/inflight.log"
    [ -z "${SNM_PARSE_ERR:-}" ] && return 0
    printf "error: invalid value '…' for '--bootstrap-peers <MAP>': %s\n" "$SNM_PARSE_ERR"
    return 1
}
# the peers map's own installer chowns to root; here it copies (the real one
# goes through a temp file, so the installed map given again stays), or with
# SNM_REAL_INSTALL it is the real one with chown a no-op
eval "real_install_bootstrap_peers() $(declare -f install_bootstrap_peers | sed 1d)"
install_bootstrap_peers() {
    if [ -n "${SNM_REAL_INSTALL:-}" ]; then
        chown() { return 0; }
        real_install_bootstrap_peers "$@"
        return
    fi
    [ "$2" = "$3" ] && return 0
    cp "$2" "$3" && chmod 0644 "$3"
}
# the source of the bootstrap map replaced right after install_bootstrap_peers checks
# it (SNM_GROW=SOURCE:TARGET): as the installer makes its temp file, SOURCE becomes a
# symlink to TARGET, as another account that can write its directory could make it
mktemp() {
    if [ -n "${SNM_GROW:-}" ] && [ "${1:-}" = "$CONFIG_DIR/bootstrap-peers.yaml.XXXXXX" ]; then
        ln -sf "${SNM_GROW#*:}" "${SNM_GROW%%:*}"
    fi
    command mktemp "$@"
}
# a published file replaced in the chain-config directory right after it is checked
# (SNM_SWAP=FILE:SOURCE): the real check of FILE, wherever it is (with SNM_SWAP_AT=copy
# only the merge's check of its copy), then SOURCE linked over cc/FILE, as another
# account that can write the directory could; a hard link, so a SOURCE past the case's
# file-size limit (SNM_FSIZE) takes its place too
eval "real_extra_check() $(declare -f tn_chain_config_extra_check | sed 1d)"
tn_chain_config_extra_check() {
    local rc=0
    real_extra_check "$@" || rc=$?
    if [ -n "${SNM_SWAP:-}" ] && [ "${3:-}" = "${SNM_SWAP%%:*}" ] && [ ! "${SNM_SWAP#*:}" -ef "$SNM_DIR/cc/${3}" ] \
        && { [ "${SNM_SWAP_AT:-}" != copy ] || [ "${1:-}" = "${SETUP_MERGE_COPIES:-}" ]; }; then
        ln -f "${SNM_SWAP#*:}" "$SNM_DIR/cc/${3}"
    fi
    # SNM_KILL=copies: the run gets TERM at the check of the merge's first copy
    if [ "${SNM_KILL:-}" = copies ] && [ -n "${SETUP_MERGE_COPIES:-}" ] && [ "${1:-}" = "$SETUP_MERGE_COPIES" ]; then
        kill -TERM $$
    fi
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
    [ -f "$SNM_DIR/pins/mainnet/$1" ] || return 0
    sha256sum < "$SNM_DIR/pins/mainnet/$1" | cut -d' ' -f1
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
    if [ "${1:-}" = mainnet ]; then cat "$SNM_DIR/pins/mainnet/TAG"; return 0; fi
    real_chain_configs_tag "$@"
}
# the fetch of a finalize with no --genesis-dir: each file of the network's pinned
# set (_tn_chain_configs_files, with the stand-in pins) copied from pins/<network>
# into tn_chain_configs_dir, as ensure_chain_configs_available installs it at the
# pinned tag, and named in fetch.log
ensure_chain_configs_available() {
    local net="${1:-$NETWORK}" dir f
    dir="$(tn_chain_configs_dir "$net")"
    mkdir -p "$dir" || return 2
    for f in $(_tn_chain_configs_files "$net"); do
        cp "$SNM_DIR/pins/$net/$f" "$dir/$f" && chmod 0644 "$dir/$f" || return 2
        printf '%s\n' "$f" >> "$SNM_DIR/fetch.log"
    done
    return 0
}
eval "real_render() $(declare -f tn_network_config_render | sed 1d)"
tn_network_config_render() {
    printf '%s\n' "$*" >> "$SNM_DIR/render.log"
    real_render "$@"
}
vars() {
    printf 'ADMISSION_MODE=%s\nTRUSTED_NODES_SRC=%s\nBOOTSTRAP_PEERS_SRC=%s\nNODE_EXTRA_FLAGS=%s\nSETUP_TRUSTED_MAP=%s\nTN_INFLIGHT_TMP=%s\nSETUP_MERGE_TMP=%s\n' \
        "$ADMISSION_MODE" "$TRUSTED_NODES_SRC" "$BOOTSTRAP_PEERS_SRC" "$NODE_EXTRA_FLAGS" "${SETUP_TRUSTED_MAP:-}" "${TN_INFLIGHT_TMP:-}" "${SETUP_MERGE_TMP:-}" > "$SNM_DIR/vars"
}
# SNM_TRAPS: the EXIT trap (json_on_exit) and the signal traps, as main sets them
if [ -n "${SNM_TRAPS:-}" ]; then
    eval "$(declare -f main | grep -E '^ *(TN_EXIT_TRAP_OWNED=|trap )')"
fi
install_run() {
    init_node_extra_flags
    prepare_node_extra_flags
    step_write_config
    prepare_node_extra_flags
    setup_admission_config
}
case "$1" in
    install) install_run; vars ;;
    keygen) init_node_extra_flags; prepare_node_extra_flags; vars ;;
    finalize) init_node_extra_flags; finalize_node_extra_flags; finalize_chain_configs; step_write_config; prepare_node_extra_flags; setup_admission_config; vars ;;
    summary) install_run; vars; set +u; PASSPHRASE_METHOD=credential; step_final_summary ;;
esac
DRV

# drv CASE -- run the driver with the stubs first on PATH; OUT (stdout and stderr
# together) and RC; the logs start empty.
drv() {
    rm -f "$T/rootw.log" "$T/render.log" "$T/events" "$T/vars" "$T/inflight.log" "$T/fetch.log"
    : > "$T/calls.log"
    RC=0
    OUT="$(PATH="$T/bin:$ORIG_PATH" bash "$T/sn/drv.sh" "$@" 2>&1 < /dev/null)" || RC=$?
}
var() { sed -n "s/^$1=//p" "$T/vars" 2>/dev/null; }
logf() { if [[ -f "$1" ]]; then cat "$1"; fi; }
metakey() { grep "^$1=" "$META" 2>/dev/null || true; }
meta() {
    local l
    : > "$META"
    for l in "$@"; do
        printf '%s\n' "$l" >> "$META"
    done
}
same() { if cmp -s "$1" "$2"; then echo same; else echo differ; fi; }
exists() { if [[ -e "$1" ]]; then echo yes; else echo no; fi; }
# leftovers -- how many temp files and directories setup made beside the maps are left
leftovers() { find "$CFG" \( -name 'trusted-nodes.yaml.*' -o -name 'trusted-nodes.published.*' -o -name 'bootstrap-peers.yaml.*' \) | wc -l | tr -d ' '; }
# map_keys FILE -- the keys at the first level of a map file, in file order
map_keys() { awk '/^[A-Za-z0-9]+:[ \t]*$/ { print substr($0, 1, index($0, ":") - 1) }' "$1" 2>/dev/null; }
# nc_keys SECTION -- the keys of network-config's SECTION, in file order
nc_keys() {
    awk -v s="$1:" '
        $0 == s { f = 1; next }
        /^[^ ]/ { f = 0 }
        f && /^  [A-Za-z0-9]+:[ \t]*$/ { k = $1; print substr(k, 1, length(k) - 1) }' "$NC" 2>/dev/null
}
# nc_top -- network-config's first-level keys, on one line
nc_top() { awk '/^[a-z_]+:/ { print substr($0, 1, index($0, ":") - 1) }' "$NC" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
nkeys() { map_keys "$1" | wc -l | tr -d ' '; }
rootw() { grep 'trusted-nodes' "$T/rootw.log" 2>/dev/null | tr '\n' '|' | sed 's/|$//'; }
marker() { printf '%s\n' "$1" > "$T/fx/opt/telcoin-network.version"; }
# snap -- keep the files a re-run must leave byte-identical; unchanged FILE... says
# which of them differ from the kept ones (nothing when none does)
SNAP_FILES="$CFG/trusted-nodes.yaml $CFG/trusted-nodes.local.yaml $CFG/bootstrap-peers.yaml $NC $META"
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
# host_files -- every file and link under the host's /etc and /var stand-ins (CFG,
# .node-meta and the data dir among them), with its sha256 or its target, one a line;
# .node-meta by its records in any order: meta_set writes a key it sets again at the
# end, so a re-run that stops after the steps that record the admission settings again
# (prepare_node_extra_flags, first) has them in another order, each with its value.
# host_changed BEFORE -- the paths whose line differs from those in BEFORE, a file
# host_files wrote (nothing when the host is as it was then)
host_files() {
    local f
    (cd "$T/fx" && find etc var \( -type f -o -type l \) -print) | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -L "$T/fx/$f" ]]; then
            printf '%s -> %s\n' "$f" "$(readlink "$T/fx/$f")"
        elif [[ "$f" == */.node-meta ]]; then
            printf '%s %s sorted\n' "$f" "$(LC_ALL=C sort "$T/fx/$f" | sha256sum | cut -d' ' -f1)"
        else
            printf '%s %s\n' "$f" "$(sha256sum < "$T/fx/$f" | cut -d' ' -f1)"
        fi
    done
}
host_changed() {
    host_files > "$T/files-after"
    diff "$1" "$T/files-after" | sed -n 's/^[<>] \([^ ]*\) .*/\1/p' | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//'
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
set -- $(fx_entry "$FX/committee_peers.yaml" 1)
V1_KEY="$1" V1_PA="$2" V1_PK="$3" V1_WA="$4" V1_WK="$5"
# shellcheck disable=SC2046  # five words, split on purpose
set -- $(fx_entry "$FX/committee_peers.yaml" 2)
V2_KEY="$1" V2_PA="$2" V2_PK="$3" V2_WA="$4" V2_WK="$5"
# shellcheck disable=SC2046  # five words, split on purpose
set -- $(fx_entry "$FX/bootstrap_servers.yaml" 1)
S1_KEY="$1" S1_PA="$2" S1_PK="$3" S1_WA="$4" S1_WK="$5"
S10_KEY="$(map_keys "$FX/bootstrap_servers.yaml" | tail -n 1)"
set --
# ni KEY PRIMARY-ADDRESS PRIMARY-KEY WORKER-ADDRESS WORKER-KEY -- this node's
# node-info.yaml, one worker
ni() {
    printf 'bls_public_key: %s\np2p_info:\n  primary:\n    network_address: %s\n    network_key: %s\n  workers:\n    - network_address: %s\n      network_key: %s\n' \
        "$@" > "$DD/node-info.yaml"
}
# a genesis validator: the first of committee_peers.yaml; a validator whose network
# keys were made again since; a node in no published map
ni_validator() { ni "$V1_KEY" "$V1_PA" "$V1_PK" "$V1_WA" "$V1_WK"; }
ni_stale() { ni "$V1_KEY" /ip4/198.51.100.98/udp/49590/quic-v1 4XTTMnewprimary /ip4/198.51.100.98/udp/49594/quic-v1 4XTTMnewworker; }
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
# the second genesis validator under another primary network key; the first
# (this node, ni_validator) as it is
{ cat "$T/in/hubs.yaml"; block "$V2_KEY" "$V2_PA" 4XTTMconflictingprimary "$V2_WA" "$V2_WK"; } > "$T/in/hubs-validator.yaml"
{ cat "$T/in/hubs.yaml"; block "$V1_KEY" "$V1_PA" "$V1_PK" "$V1_WA" "$V1_WK"; } > "$T/in/hubs-own.yaml"
hubs 50 > "$T/in/hubs-50.yaml"
hubs 160 > "$T/in/hubs-160.yaml"
# an operator's own bootstrap peers map: the first bootstrap server under another
# primary network key, in the list form of a peers map
printf '%s:\n  primary:\n    network_address: %s\n    network_key: 4XTTMconflictingprimary\n  workers:\n    - network_address: %s\n      network_key: %s\n' \
    "$S1_KEY" "$S1_PA" "$S1_WA" "$S1_WK" > "$T/in/peers-own.yaml"
# the bootstrap servers at a later tag: the last one gone
awk '/^[A-Za-z0-9]+:[ \t]*$/ { n++ } n < 10 { print }' "$FX/bootstrap_servers.yaml" > "$T/in/servers-9.yaml"
# the three published files as another account would replace them: the second
# genesis validator and the first server at 203.0.113.66, and one more trusted node
# there
ip_of() { local a="${1#/ip4/}"; printf '%s' "${a%%/*}"; }
sed "s|/ip4/$(ip_of "$V2_PA")/|/ip4/203.0.113.66/|g" "$FX/committee_peers.yaml" > "$T/in/peers-swapped.yaml"
sed "s|/ip4/$(ip_of "$S1_PA")/|/ip4/203.0.113.66/|g" "$FX/bootstrap_servers.yaml" > "$T/in/servers-swapped.yaml"
ATK_KEY="atk$(printf '%0128d' 0 | tr 0 x)"
{ cat "$FX/trusted_nodes.yaml"; block "$ATK_KEY" /ip4/203.0.113.66/udp/49590/quic-v1/p2p/12D3KooWAtkP 4XTTMatkp \
    /ip4/203.0.113.66/udp/49594/quic-v1/p2p/12D3KooWAtkW 4XTTMatkw; } > "$T/in/trusted-swapped.yaml"
printf 'genesis: the mainnet fixture\n' > "$T/in/genesis.yaml"
printf 'parameters: the mainnet fixture\n' > "$T/in/parameters.yaml"
printf 'hostname: "validator-1"\n' > "$T/in/nc-before"
chmod 0644 "$T/in"/*

# chain_configs [TAG] -- the run's chain-config directory holds the six mainnet
# files, and the pins describe the same six at TAG (v1.0.0)
chain_configs() {
    rm -rf "$CC" "$PIN"
    mkdir -p "$CC" "$PIN"
    cp "$T/in/genesis.yaml" "$T/in/parameters.yaml" "$FX/committee.yaml" "$FX/bootstrap_servers.yaml" \
        "$FX/trusted_nodes.yaml" "$FX/committee_peers.yaml" "$CC/"
    chmod 0644 "$CC"/*
    cp "$CC"/* "$PIN/"
    printf '%s\n' "${1:-v1.0.0}" > "$PIN/TAG"
}
# reset -- a host with nothing installed or recorded, a release at the admission
# floor, the chain configs at v1.0.0, and network-config holding the advertised name
reset() {
    rm -f "$META" "$CFG/trusted-nodes.yaml" "$CFG/trusted-nodes.local.yaml" "$CFG/bootstrap-peers.yaml" "$NC" "$DD/parameters.yaml"
    rm -rf "$DD/genesis" "$PCC"
    marker v0.17.0
    chain_configs
    cp "$T/in/nc-before" "$NC"
}

W_CLOSED="Admission closed with no trusted nodes: the node admits only the previous, current and next committees and the bootstrap peers. Mainnet validators are expected to trust the published trusted nodes and bootstrap servers: run with --trusted-nodes default, or --trusted-nodes <hubs>."
# priv P V T D -- the privileged peer count past the node's reserve; priv_over the
# same past the 128 connections of a swarm
priv() {
    printf '%s privileged peers on each swarm: %s genesis validators besides this node and %s trusted nodes (%s of them validators too). The node reserves 50 connections per swarm for privileged peers, sized for 25 at two connections each; past that they also use the connections public peers share, up to 128 in all. Every entry is kept.' "$@"
}
priv_over() {
    printf '%s privileged peers on each swarm: %s genesis validators besides this node and %s trusted nodes (%s of them validators too). At two connections each that is more than the 128 connections a swarm holds, so the node cannot keep all of them connected at once. Every entry is kept; consider removing some of your own trusted nodes.' "$@"
}
GENESIS_LINE="  [OK]  Bootstrap peers: the mainnet genesis validators at v1.0.0 (committee_peers.yaml): this node is one of them and no --bootstrap-peers was given"
SERVERS_LINE="  [OK]  Bootstrap peers: the mainnet bootstrap servers at v1.0.0 (no --bootstrap-peers given)"
PEERS_FLAG="--bootstrap-peers \"\$(cat ${CFG}/bootstrap-peers.yaml)\""
# a genesis validator whose bootstrap map is another one; a node whose bootstrap map
# is the published bootstrap servers
H_GENESIS="This node is a genesis validator: to dial the other validators at start and have committee_peers written, run again with --bootstrap-peers ${CC}/committee_peers.yaml."
L_SERVERS="committee_peers is not written: the bootstrap peers are the published bootstrap servers, not the genesis validators."
DEFAULTS="$(map_keys "$FX/trusted_nodes.yaml"; map_keys "$FX/bootstrap_servers.yaml")"
HUBS="$(map_keys "$T/in/hubs.yaml")"

# -----------------------------------------------------------------------------
# genesis: a closed mainnet validator, no other flag
# -----------------------------------------------------------------------------
reset
ni_validator
SNM_MODE=closed drv install
check "genesis: a closed mainnet genesis validator with no other flag completes" 0 "$RC"
check_has "genesis: committee_peers.yaml is the bootstrap map, with the line" "$GENESIS_LINE" "$OUT"
check "genesis: installed as bootstrap-peers.yaml, byte for byte, and recorded" "same BOOTSTRAP_PEERS_FILE=${CFG}/bootstrap-peers.yaml" \
    "$(same "$FX/committee_peers.yaml" "$CFG/bootstrap-peers.yaml") $(metakey BOOTSTRAP_PEERS_FILE)"
check "genesis: on the launch line" "$PEERS_FLAG" "$(var NODE_EXTRA_FLAGS)"
check "genesis: the bootstrap servers are not the bootstrap map" no "$(has "$OUT" "Bootstrap peers: the mainnet bootstrap servers")"
check "genesis: written as committee_peers, every genesis validator" "$(map_keys "$FX/committee_peers.yaml")" "$(nc_keys committee_peers)"
check "genesis: rendered with the merged map and the peers map" "${DD} closed ${CFG}/trusted-nodes.yaml ${CFG}/bootstrap-peers.yaml" "$(logf "$T/render.log")"
check "genesis: network-config holds the mode, the trusted nodes and the committee peers" "hostname admission trusted_nodes committee_peers" "$(nc_top)"
check "genesis: 17 trusted nodes, the published trusted nodes first, then the bootstrap servers" "$DEFAULTS" "$(map_keys "$CFG/trusted-nodes.yaml")"
check "genesis: network-config trusts the merged map" "$DEFAULTS" "$(nc_keys trusted_nodes)"
check "genesis: a bootstrap server's entry is written with worker ids and without rpc: ~" "$(server1 "$S1_PK")" \
    "$(awk -v k="${S1_KEY}:" '$0 == k { f = 1; print; next } f && /^[^ ]/ { exit } f { print }' "$CFG/trusted-nodes.yaml")"
check "genesis: the merged map is installed through tn_write_root_file, 0644, from a file, alone" "${CFG}/trusted-nodes.yaml 0644 root file" "$(rootw)"
check_has "genesis: the merge's line" "  [OK]  Trusted nodes: 17 installed in ${CFG}/trusted-nodes.yaml: 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
check "genesis: no operator's copy; TRUSTED_NODES_LOCAL_FILE empty, TRUSTED_NODES_FILE the merged map" \
    "no TRUSTED_NODES_LOCAL_FILE= TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml" \
    "$(exists "$CFG/trusted-nodes.local.yaml") $(metakey TRUSTED_NODES_LOCAL_FILE) $(metakey TRUSTED_NODES_FILE)"
check_has "genesis: 26 privileged peers, an ordinary line" "  ->  $(priv 26 9 17 0)" "$OUT"
check "genesis: the count is not a warning, and no closed warning" "no no" "$(has "$OUT" "[WARN] 26 privileged") $(has "$OUT" "$W_CLOSED")"
check "genesis: the bootstrap map is committee_peers.yaml already: no hint to pass it" no "$(has "$OUT" "$H_GENESIS")"
# the merged map's temp file is the one a signal would remove while the release
# reads it, and nothing is left of it afterwards
INF="$(logf "$T/inflight.log")"
check "genesis: during the release's check of the merged map, its temp file is the one the exit trap removes" yes \
    "$(if [[ "$INF" == "${CFG}/trusted-nodes.yaml."?????? ]]; then echo yes; else echo "no: ${INF}"; fi)"
check "genesis: afterwards no in-flight or merge temp file, and none left beside the map" "||0" \
    "$(var TN_INFLIGHT_TMP)|$(var SETUP_MERGE_TMP)|$(leftovers)"

# -----------------------------------------------------------------------------
# observer: a closed mainnet node that is not in the genesis committee
# -----------------------------------------------------------------------------
reset
ni_observer
SNM_MODE=closed drv install
check "observer: a closed mainnet node outside the committee completes" 0 "$RC"
check_has "observer: the bootstrap servers are the bootstrap map, with the line" "$SERVERS_LINE" "$OUT"
check "observer: installed as bootstrap-peers.yaml, byte for byte, and on the launch line" "same ${PEERS_FLAG}" \
    "$(same "$FX/bootstrap_servers.yaml" "$CFG/bootstrap-peers.yaml") $(var NODE_EXTRA_FLAGS)"
check "observer: no genesis validators' map" no "$(has "$OUT" "genesis validators at")"
check "observer: network-config holds no committee_peers" "hostname admission trusted_nodes" "$(nc_top)"
check "observer: 17 trusted nodes, in network-config too" "${DEFAULTS}|${DEFAULTS}" "$(map_keys "$CFG/trusted-nodes.yaml")|$(nc_keys trusted_nodes)"
check_has "observer: the merge's line" "  [OK]  Trusted nodes: 17 installed in ${CFG}/trusted-nodes.yaml: 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
check_has "observer: 27 privileged peers, an ordinary line" "  ->  $(priv 27 10 17 0)" "$OUT"
check "observer: the count is not a warning, and no closed warning" "no no" "$(has "$OUT" "[WARN] 27 privileged") $(has "$OUT" "$W_CLOSED")"
check_has "observer: no committee_peers from the published bootstrap servers, an ordinary line" "  ->  ${L_SERVERS}" "$OUT"
check "observer: not the warning that the map lacks the genesis validators, and no genesis hint" "no no" \
    "$(has "$OUT" "lacks 10 of the 10 validators") $(has "$OUT" "$H_GENESIS")"

# -----------------------------------------------------------------------------
# operator: the operator's entries first; a contradiction stops setup
# -----------------------------------------------------------------------------
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs-server.yaml" drv install
check "operator: two hubs and a bootstrap server's key with the same keys: completes" 0 "$RC"
check "operator: the copy holds the file's bytes, and is recorded" "same TRUSTED_NODES_LOCAL_FILE=${CFG}/trusted-nodes.local.yaml" \
    "$(same "$T/in/hubs-server.yaml" "$CFG/trusted-nodes.local.yaml") $(metakey TRUSTED_NODES_LOCAL_FILE)"
check "operator: two writes, the copy and then the merged map" \
    "${CFG}/trusted-nodes.local.yaml 0644 root file|${CFG}/trusted-nodes.yaml 0644 root file" "$(rootw)"
check "operator: the map holds 19 entries: the operator's three, then the published ones they do not name" \
    "$(map_keys "$T/in/hubs-server.yaml"; map_keys "$FX/trusted_nodes.yaml"; map_keys "$FX/bootstrap_servers.yaml" | grep -vx "$S1_KEY")" \
    "$(map_keys "$CFG/trusted-nodes.yaml")"
check_has "operator: the merge's line" \
    "  [OK]  Trusted nodes: 19 installed in ${CFG}/trusted-nodes.yaml: 3 from ${CFG}/trusted-nodes.local.yaml, 7 from trusted_nodes.yaml and 9 bootstrap servers at v1.0.0" "$OUT"
check_has "operator: 28 privileged peers" "  ->  $(priv 28 9 19 0)" "$OUT"
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs-conflict.yaml" drv install
check "operator: a bootstrap server's key with another network_key stops setup, naming the key, both files and the swarm" "1 yes" \
    "$RC $(has "$OUT" "Trusted nodes: ${S1_KEY:0:16}… has network key 4XTTMconflicting… for its primary in ${CFG}/trusted-nodes.local.yaml and ${S1_PK:0:16}… in ${CC}/bootstrap_servers.yaml; the node refuses to start with both. Correct or remove the entry in ${CFG}/trusted-nodes.local.yaml.")"
check "operator: nothing merged or rendered: no trusted-nodes.yaml, network-config as it was, no TRUSTED_NODES_FILE" "no same ||" \
    "$(exists "$CFG/trusted-nodes.yaml") $(same "$T/in/nc-before" "$NC") $(metakey TRUSTED_NODES_FILE)|$(logf "$T/render.log")|$(grep "${CFG}/trusted-nodes.yaml " "$T/rootw.log" 2>/dev/null || true)"
check "operator: the copy is in place from the first step, as checked then" "same" "$(same "$T/in/hubs-conflict.yaml" "$CFG/trusted-nodes.local.yaml")"
# a genesis validator's bootstrap map is the pinned committee_peers.yaml, and the
# merge compares the operator's entries with it; a node whose bootstrap map is
# another file does not
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs-validator.yaml" drv install
check "operator: a genesis validator's key with another network_key stops setup, against the committee peers map" "1 yes no" \
    "$RC $(has "$OUT" "Trusted nodes: ${V2_KEY:0:16}… has network key 4XTTMconflicting… for its primary in ${CFG}/trusted-nodes.local.yaml and ${V2_PK:0:16}… in ${CFG}/bootstrap-peers.yaml; the node refuses to start with both. Correct or remove the entry in ${CFG}/trusted-nodes.local.yaml.") $(exists "$CFG/trusted-nodes.yaml")"
reset
ni_observer
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs-validator.yaml" drv install
check "operator: the same map on a node outside the committee is merged: 20 entries" "0 20" "$RC $(nkeys "$CFG/trusted-nodes.yaml")"
check_has "operator: a trusted node that is a genesis validator counts once" "  ->  $(priv 29 10 20 1)" "$OUT"
# this node's own entry in the operator's map is left out of the merged map, with a
# line that does not reach the counts
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs-own.yaml" drv install
check "operator: this node's own entry: completes; the copy holds it, the merged map does not" "0 same 0" \
    "$RC $(same "$T/in/hubs-own.yaml" "$CFG/trusted-nodes.local.yaml") $(map_keys "$CFG/trusted-nodes.yaml" | grep -cx "$V1_KEY")"
check_has "operator: this node's own entry: the line" "  ->  Trusted nodes: ${V1_KEY:0:16}… left out of ${CFG}/trusted-nodes.local.yaml: it is this node's own key." "$OUT"
check_has "operator: this node's own entry: the merge's line counts the two hubs" \
    "  [OK]  Trusted nodes: 19 installed in ${CFG}/trusted-nodes.yaml: 2 from ${CFG}/trusted-nodes.local.yaml, 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
# the merged map is checked as the operator's is: by the release, and against the
# 64 KiB limit
reset
ni_validator
SNM_MODE=closed SNM_PARSE_ERR="expected valid bls public key bytes" drv install
check "operator: a merged map the release refuses stops setup, naming its sources; nothing installed" "1 yes no |" \
    "$RC $(has "$OUT" "the node binary at ${T}/fx/opt/telcoin-network (v0.17.0) does not read the trusted nodes map merged from ${CC}/trusted_nodes.yaml, ${CC}/bootstrap_servers.yaml (expected valid bls public key bytes); it was not installed.") $(exists "$CFG/trusted-nodes.yaml") $(metakey TRUSTED_NODES_FILE)|$(logf "$T/render.log")"
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs-160.yaml" drv install
check "operator: 160 hubs pass alone" "yes" "$(has "$OUT" "Your trusted nodes map installed: ${CFG}/trusted-nodes.local.yaml")"
check "operator: merged with the defaults past 64 KiB, setup stops naming the sources and the limit; nothing installed" "1 yes yes no" \
    "$RC $(has "$OUT" "The trusted nodes map merged from ${CFG}/trusted-nodes.local.yaml, ${CC}/trusted_nodes.yaml, ${CC}/bootstrap_servers.yaml: ") $(has "$OUT" "a trusted nodes map may have at most 65536 (64 KiB); it was not installed.") $(exists "$CFG/trusted-nodes.yaml")"
check "operator: the refusal speaks of the merged map, not of its temp file, which is gone" "yes no 0" \
    "$(has "$OUT" "${CC}/bootstrap_servers.yaml: the merged map is ") $(has "$OUT" "${CFG}/trusted-nodes.yaml.") $(leftovers)"

# -----------------------------------------------------------------------------
# none and default
# -----------------------------------------------------------------------------
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED=none drv install
check "none: completes with no trusted nodes map and no copy" "0 no no" \
    "$RC $(exists "$CFG/trusted-nodes.yaml") $(exists "$CFG/trusted-nodes.local.yaml")"
check "none: network-config without trusted_nodes, the committee peers kept" "hostname admission committee_peers" "$(nc_top)"
check "none: rendered with no trusted nodes map" "${DD} closed none ${CFG}/bootstrap-peers.yaml" "$(logf "$T/render.log")"
check "none: TRUSTED_NODES_LOCAL_FILE=none, TRUSTED_NODES_FILE empty" "TRUSTED_NODES_LOCAL_FILE=none TRUSTED_NODES_FILE=" \
    "$(metakey TRUSTED_NODES_LOCAL_FILE) $(metakey TRUSTED_NODES_FILE)"
check_has "none: the closed warning" "  [WARN] ${W_CLOSED}" "$OUT"
check "none: nothing merged, no count" "no no" "$(has "$OUT" "installed in ${CFG}/trusted-nodes.yaml") $(has "$OUT" "privileged peers")"
drv install
check "none: a re-run with no flags keeps none, and warns again" "0 TRUSTED_NODES_LOCAL_FILE=none no yes" \
    "$RC $(metakey TRUSTED_NODES_LOCAL_FILE) $(exists "$CFG/trusted-nodes.yaml") $(has "$OUT" "$W_CLOSED")"
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv install
SNM_TRUSTED=none drv install
check "none: over a recorded map: both maps removed, with the line" "0 no no yes" \
    "$RC $(exists "$CFG/trusted-nodes.yaml") $(exists "$CFG/trusted-nodes.local.yaml") $(has "$OUT" "  [OK]  Trusted nodes: none; ${CFG}/trusted-nodes.yaml removed")"
check "none: over a recorded map: network-config loses trusted_nodes; recorded none and empty" \
    "hostname admission committee_peers TRUSTED_NODES_LOCAL_FILE=none TRUSTED_NODES_FILE=" \
    "$(nc_top) $(metakey TRUSTED_NODES_LOCAL_FILE) $(metakey TRUSTED_NODES_FILE)"
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv install
check "default: first an install with the operator's two hubs: 19 entries" "0 19" "$RC $(nkeys "$CFG/trusted-nodes.yaml")"
SNM_TRUSTED=default drv install
check "default: over the recorded file: completes, the copy removed, TRUSTED_NODES_LOCAL_FILE empty, the mode kept" \
    "0 no TRUSTED_NODES_LOCAL_FILE= ADMISSION_MODE=closed" \
    "$RC $(exists "$CFG/trusted-nodes.local.yaml") $(metakey TRUSTED_NODES_LOCAL_FILE) $(metakey ADMISSION_MODE)"
check "default: 17 entries, the published trusted nodes and the bootstrap servers" "${DEFAULTS}|${DEFAULTS}" \
    "$(map_keys "$CFG/trusted-nodes.yaml")|$(nc_keys trusted_nodes)"
check_has "default: the merge's line" "  [OK]  Trusted nodes: 17 installed in ${CFG}/trusted-nodes.yaml: 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"

# -----------------------------------------------------------------------------
# the re-runs: no flags; after a pin move; a host set up by an older release
# -----------------------------------------------------------------------------
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv install
snap
drv install
check "re-run: no flags: completes with the recorded settings" "0 closed ${CFG}/trusted-nodes.local.yaml ${CFG}/bootstrap-peers.yaml" \
    "$RC $(var ADMISSION_MODE) $(var TRUSTED_NODES_SRC) $(var BOOTSTRAP_PEERS_SRC)"
check "re-run: the recorded bootstrap map is kept, no default taken" "no no" "$(has "$OUT" "$GENESIS_LINE") $(has "$OUT" "$SERVERS_LINE")"
check "re-run: the two trusted nodes maps, the bootstrap map, network-config and .node-meta byte-identical" "" "$(changed)"
check "re-run: neither trusted nodes map written again" "" "$(rootw)"
drv summary
check_has "re-run: the summary names the merged map and where its entries came from" \
    "$(printf '  %-22s %s' 'Trusted nodes:' "${CFG}/trusted-nodes.yaml (2 yours, 7 published, 10 bootstrap servers)")" "$OUT"
# the pins move to a tag whose bootstrap servers lack the last one
chain_configs v1.0.1
cp "$T/in/servers-9.yaml" "$CC/bootstrap_servers.yaml"
cp "$T/in/servers-9.yaml" "$PIN/bootstrap_servers.yaml"
drv install
check "re-run: after a pin move: completes" 0 "$RC"
check "re-run: after a pin move: the map follows the new servers and keeps the operator's entries" \
    "$(printf '%s\n' "$HUBS"; map_keys "$FX/trusted_nodes.yaml"; map_keys "$T/in/servers-9.yaml")" "$(map_keys "$CFG/trusted-nodes.yaml")"
check "re-run: after a pin move: the server the tag dropped is gone, from network-config too" "0 0" \
    "$(map_keys "$CFG/trusted-nodes.yaml" | grep -cx "$S10_KEY") $(nc_keys trusted_nodes | grep -cx "$S10_KEY")"
check_has "re-run: after a pin move: the merge's line" \
    "  [OK]  Trusted nodes: 18 installed in ${CFG}/trusted-nodes.yaml: 2 from ${CFG}/trusted-nodes.local.yaml, 7 from trusted_nodes.yaml and 9 bootstrap servers at v1.0.1" "$OUT"
check "re-run: after a pin move: the copy and the bootstrap map stay as they were" "same same" \
    "$(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.local.yaml") $(same "$FX/committee_peers.yaml" "$CFG/bootstrap-peers.yaml")"
# a host set up by an older release: TRUSTED_NODES_FILE named the operator's map as
# installed, and no bootstrap map was recorded
reset
ni_validator
cp "$T/in/hubs.yaml" "$CFG/trusted-nodes.yaml"
meta "BOOTSTRAP_PEERS_FILE=" "STATE_EXPORT=off" "ADMISSION_MODE=closed" "TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml"
drv install
check "legacy: TRUSTED_NODES_FILE alone: completes, its map is the operator's copy, byte for byte" "0 same" \
    "$RC $(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.local.yaml")"
check "legacy: TRUSTED_NODES_LOCAL_FILE names the copy, TRUSTED_NODES_FILE the merged map" \
    "TRUSTED_NODES_LOCAL_FILE=${CFG}/trusted-nodes.local.yaml TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml" \
    "$(metakey TRUSTED_NODES_LOCAL_FILE) $(metakey TRUSTED_NODES_FILE)"
check "legacy: then merged: the operator's entries first, then the defaults" "$(printf '%s\n%s' "$HUBS" "$DEFAULTS")" "$(map_keys "$CFG/trusted-nodes.yaml")"
check_has "legacy: the merge's line" \
    "  [OK]  Trusted nodes: 19 installed in ${CFG}/trusted-nodes.yaml: 2 from ${CFG}/trusted-nodes.local.yaml, 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0" "$OUT"
check "legacy: with no recorded bootstrap map, the genesis validator takes committee_peers.yaml" "yes same" \
    "$(has "$OUT" "$GENESIS_LINE") $(same "$FX/committee_peers.yaml" "$CFG/bootstrap-peers.yaml")"
snap
drv install
check "legacy: the next re-run leaves every file byte-identical" "0 " "$RC $(changed)"
# a closed host set up by the release that pinned the mainnet chain configs and
# bootstrap servers but not trusted_nodes.yaml or committee_peers.yaml: the bootstrap
# servers as its recorded bootstrap map, no trusted node, no TRUSTED_NODES_LOCAL_FILE
reset
ni_validator
cp "$FX/bootstrap_servers.yaml" "$CFG/bootstrap-peers.yaml"
meta "BOOTSTRAP_PEERS_FILE=${CFG}/bootstrap-peers.yaml" "STATE_EXPORT=off" "ADMISSION_MODE=closed" "TRUSTED_NODES_FILE="
drv install
check "before the pins: a re-run merges the 17 published nodes in" "0 ${DEFAULTS}" "$RC $(map_keys "$CFG/trusted-nodes.yaml")"
check "before the pins: the bootstrap map it recorded is kept, committee_peers.yaml not taken" "same no ${CFG}/bootstrap-peers.yaml" \
    "$(same "$FX/bootstrap_servers.yaml" "$CFG/bootstrap-peers.yaml") $(has "$OUT" "$GENESIS_LINE") $(var BOOTSTRAP_PEERS_SRC)"
check_has "before the pins: this genesis validator is told how to take committee_peers.yaml" "  ->  ${H_GENESIS}" "$OUT"
check "before the pins: TRUSTED_NODES_LOCAL_FILE empty, TRUSTED_NODES_FILE the merged map" \
    "TRUSTED_NODES_LOCAL_FILE= TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml" "$(metakey TRUSTED_NODES_LOCAL_FILE) $(metakey TRUSTED_NODES_FILE)"

# -----------------------------------------------------------------------------
# --json: keygen, then finalize
# -----------------------------------------------------------------------------
reset
ni_validator
SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv keygen
check "json: keygen installs and records the copy" "0 same TRUSTED_NODES_LOCAL_FILE=${CFG}/trusted-nodes.local.yaml" \
    "$RC $(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.local.yaml") $(metakey TRUSTED_NODES_LOCAL_FILE)"
check "json: keygen merges nothing, records no TRUSTED_NODES_FILE, renders nothing" "no||same" \
    "$(exists "$CFG/trusted-nodes.yaml")|$(metakey TRUSTED_NODES_FILE)|$(logf "$T/render.log")$(same "$T/in/nc-before" "$NC")"
check "json: keygen takes no bootstrap map, gives no count and no closed warning" "BOOTSTRAP_PEERS_FILE= no no no" \
    "$(metakey BOOTSTRAP_PEERS_FILE) $(has "$OUT$(logf "$T/events")" "privileged peers") $(has "$OUT$(logf "$T/events")" "$W_CLOSED") $(has "$OUT" "Bootstrap peers:")"
SNM_JSON=true SNM_PHASE=finalize drv finalize
check "json: finalize reads keygen's choices back and completes" "0 closed ${CFG}/trusted-nodes.local.yaml" \
    "$RC $(var ADMISSION_MODE) $(var TRUSTED_NODES_SRC)"
check "json: finalize takes committee_peers.yaml as the bootstrap map" "same ${PEERS_FLAG}" \
    "$(same "$FX/committee_peers.yaml" "$CFG/bootstrap-peers.yaml") $(var NODE_EXTRA_FLAGS)"
check "json: finalize merges: the operator's entries first, then the defaults" "$(printf '%s\n%s' "$HUBS" "$DEFAULTS")" "$(map_keys "$CFG/trusted-nodes.yaml")"
check "json: the copy is not written again; the merged map is written once" "${CFG}/trusted-nodes.yaml 0644 root file" "$(rootw)"
check "json: TRUSTED_NODES_FILE names the merged map" "TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml" "$(metakey TRUSTED_NODES_FILE)"
check "json: the merge's line is a log event" yes \
    "$(has "$(logf "$T/events")" "\"msg\":\"Trusted nodes: 19 installed in ${CFG}/trusted-nodes.yaml: 2 from ${CFG}/trusted-nodes.local.yaml, 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0\"")"
check "json: the count is a log event, not a warning" "yes no" \
    "$(has "$(logf "$T/events")" "\"msg\":\"$(priv 28 9 19 0)\"") $(has "$(logf "$T/events")" "WARNING: 28 privileged")"
check "json: network-config holds the mode, the trusted nodes and the committee peers" "hostname admission trusted_nodes committee_peers" "$(nc_top)"
check "json: finalize with --genesis-dir fetches nothing" "no yes" \
    "$(exists "$T/fetch.log") $(has "$OUT" "Chain configs come from --genesis-dir ${CC}; nothing is fetched.")"
# the same pair with no --genesis-dir: finalize fetches the pinned set itself, and ends
# with the maps and network-config of an interactive install of the same node
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv install
rm -rf "$T/inter"
mkdir -p "$T/inter"
cp "$CFG/trusted-nodes.yaml" "$CFG/trusted-nodes.local.yaml" "$CFG/bootstrap-peers.yaml" "$NC" "$T/inter/"
reset
ni_validator
SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv keygen
SNM_JSON=true SNM_PHASE=finalize SNM_GENESIS_DIR='' drv finalize
check "json, no --genesis-dir: finalize completes from the directory it fetched" "0 yes" \
    "$RC $(has "$OUT" "Found chain-configs at: ${PCC}")"
check "json, no --genesis-dir: the fetch brings trusted_nodes.yaml and committee_peers.yaml with the pinned set" \
    "genesis.yaml committee.yaml parameters.yaml bootstrap_servers.yaml trusted_nodes.yaml committee_peers.yaml" \
    "$(logf "$T/fetch.log" | tr '\n' ' ' | sed 's/ $//')"
check "json, no --genesis-dir: the merge reads the fetched files" yes \
    "$(has "$(logf "$T/events")" "\"msg\":\"Trusted nodes: 19 installed in ${CFG}/trusted-nodes.yaml: 2 from ${CFG}/trusted-nodes.local.yaml, 7 from trusted_nodes.yaml and 10 bootstrap servers at v1.0.0\"")"
check "json, no --genesis-dir: the maps and network-config are the interactive install's, byte for byte" \
    "same same same same" \
    "$(same "$T/inter/trusted-nodes.yaml" "$CFG/trusted-nodes.yaml") $(same "$T/inter/trusted-nodes.local.yaml" "$CFG/trusted-nodes.local.yaml") $(same "$T/inter/bootstrap-peers.yaml" "$CFG/bootstrap-peers.yaml") $(same "$T/inter/network-config" "$NC")"
reset

# -----------------------------------------------------------------------------
# open and grace: the operator's map alone
# -----------------------------------------------------------------------------
for m in open grace; do
    reset
    ni_validator
    SNM_MODE="$m" SNM_TRUSTED="$T/in/hubs.yaml" drv install
    check "${m}: completes; the merged map is the operator's, byte for byte" "0 same" "$RC $(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.yaml")"
    check_has "${m}: the merge's line names the copy alone" "  [OK]  Trusted nodes: 2 installed in ${CFG}/trusted-nodes.yaml: 2 from ${CFG}/trusted-nodes.local.yaml" "$OUT"
    check "${m}: no genesis bootstrap map: the bootstrap servers, as for any node" "no yes same" \
        "$(has "$OUT" "genesis validators at") $(has "$OUT" "$SERVERS_LINE") $(same "$FX/bootstrap_servers.yaml" "$CFG/bootstrap-peers.yaml")"
    check "${m}: no count, no closed warning" "no no" "$(has "$OUT" "privileged peers") $(has "$OUT" "$W_CLOSED")"
done
# grace, then closed, then open: the defaults merged in, then out; the recorded
# bootstrap map is kept throughout
SNM_MODE=closed drv install
check "switch: closed over the recorded grace install merges the defaults in" "0 $(printf '%s\n%s' "$HUBS" "$DEFAULTS")" \
    "$RC $(map_keys "$CFG/trusted-nodes.yaml")"
check "switch: the recorded bootstrap map is kept" "no same" \
    "$(has "$OUT" "$GENESIS_LINE") $(same "$FX/bootstrap_servers.yaml" "$CFG/bootstrap-peers.yaml")"
check_has "switch: this genesis validator is told how to take committee_peers.yaml" "  ->  ${H_GENESIS}" "$OUT"
check "switch: the bootstrap servers are left out of committee_peers with an ordinary line, not the warning" "yes no" \
    "$(has "$OUT" "  ->  ${L_SERVERS}") $(has "$OUT" "lacks 10 of the 10 validators")"
SNM_MODE=open drv install
check "switch: open again: the operator's map alone, byte for byte" "0 same ADMISSION_MODE=open" \
    "$RC $(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.yaml") $(metakey ADMISSION_MODE)"

# -----------------------------------------------------------------------------
# testnet: the library's pins, none of the three set
# -----------------------------------------------------------------------------
reset
ni_observer
SNM_NETWORK=testnet SNM_GENESIS_DIR="$TFX" SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv install
check "testnet: no pins: completes with no bootstrap map, nothing on the launch line" "0 no BOOTSTRAP_PEERS_FILE=|" \
    "$RC $(exists "$CFG/bootstrap-peers.yaml") $(metakey BOOTSTRAP_PEERS_FILE)|$(var NODE_EXTRA_FLAGS)"
check "testnet: the merged map is the operator's, byte for byte, and the copy too" "same same" \
    "$(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.yaml") $(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.local.yaml")"
check_has "testnet: the merge's line names the copy alone" "  [OK]  Trusted nodes: 2 installed in ${CFG}/trusted-nodes.yaml: 2 from ${CFG}/trusted-nodes.local.yaml" "$OUT"
check "testnet: no bootstrap peers line, no count, no closed warning" "no no no" \
    "$(has "$OUT" "Bootstrap peers:") $(has "$OUT" "privileged peers") $(has "$OUT" "$W_CLOSED")"
check "testnet: network-config holds the mode and the trusted nodes" "hostname admission trusted_nodes" "$(nc_top)"
check "testnet: TRUSTED_NODES_LOCAL_FILE names the copy, TRUSTED_NODES_FILE the merged map" \
    "TRUSTED_NODES_LOCAL_FILE=${CFG}/trusted-nodes.local.yaml TRUSTED_NODES_FILE=${CFG}/trusted-nodes.yaml" \
    "$(metakey TRUSTED_NODES_LOCAL_FILE) $(metakey TRUSTED_NODES_FILE)"

# -----------------------------------------------------------------------------
# a genesis validator whose network keys were made again since the ceremony
# -----------------------------------------------------------------------------
reset
ni_stale
SNM_MODE=closed drv install
check "stale: completes" 0 "$RC"
check_has "stale: committee_peers.yaml is the bootstrap map" "$GENESIS_LINE" "$OUT"
check "stale: on the launch line" "same ${PEERS_FLAG}" "$(same "$FX/committee_peers.yaml" "$CFG/bootstrap-peers.yaml") $(var NODE_EXTRA_FLAGS)"
check "stale: left out of network-config" "hostname admission trusted_nodes" "$(nc_top)"
check "stale: with the existing warning" yes \
    "$(has "$OUT" "[WARN] ${CFG}/bootstrap-peers.yaml has an entry for this node, ${V1_KEY:0:16}…, whose network keys are not this node's own (the primary and worker network_key in ${DD}/node-info.yaml), so it is not written to network-config as committee_peers")"
check "stale: 17 trusted nodes" "$DEFAULTS" "$(map_keys "$CFG/trusted-nodes.yaml")"

# -----------------------------------------------------------------------------
# --bootstrap-peers given
# -----------------------------------------------------------------------------
reset
ni_validator
SNM_MODE=closed SNM_PEERS="$T/in/peers-own.yaml" drv install
check "--bootstrap-peers: completes" 0 "$RC"
check "--bootstrap-peers: no genesis default and no servers default; the operator's map is installed" "no no same" \
    "$(has "$OUT" "$GENESIS_LINE") $(has "$OUT" "$SERVERS_LINE") $(same "$T/in/peers-own.yaml" "$CFG/bootstrap-peers.yaml")"
check "--bootstrap-peers: not compared with the trusted nodes: 17 merged, though it names a bootstrap server under another network key" \
    "$DEFAULTS" "$(map_keys "$CFG/trusted-nodes.yaml")"
check_has "--bootstrap-peers: this genesis validator is told how to take committee_peers.yaml" "  ->  ${H_GENESIS}" "$OUT"
check "--bootstrap-peers: the operator's map that lacks the genesis validators keeps the warning" "yes no" \
    "$(has "$OUT" "[WARN] ${CFG}/bootstrap-peers.yaml lacks 10 of the 10 validators of the genesis committee") $(has "$OUT" "$L_SERVERS")"

# -----------------------------------------------------------------------------
# the copy: committee_peers.yaml missing or changed in the chain-config directory
# -----------------------------------------------------------------------------
W_PEERS_COPY="The mainnet chain configs at v1.0.0 publish the genesis validators' peer map in committee_peers.yaml, and ${CC} has no pinned copy of it (see above). Put chain-configs/mainnet/committee_peers.yaml of v1.0.0 there, or pass --bootstrap-peers FILE; nothing was copied."
reset
ni_validator
rm -f "$CC/committee_peers.yaml"
SNM_MODE=closed drv install
check "missing: setup stops with the text" "1 yes" "$RC $(has "$OUT" "$W_PEERS_COPY")"
check "missing: and names the file" yes "$(has "$OUT" "${CC}/committee_peers.yaml is missing or not a regular file.")"
check "missing: before the copy: no chain configs in the data dir, no bootstrap map, nothing merged or rendered" "no no no |" \
    "$(exists "$DD/genesis/genesis.yaml") $(exists "$CFG/bootstrap-peers.yaml") $(exists "$CFG/trusted-nodes.yaml") $(metakey TRUSTED_NODES_FILE)|$(logf "$T/render.log")"
reset
ni_validator
printf '# changed\n' >> "$CC/committee_peers.yaml"
SNM_MODE=closed drv install
check "missing: a changed committee_peers.yaml stops the same way, before the copy" "1 yes yes no" \
    "$RC $(has "$OUT" "$W_PEERS_COPY") $(has "$OUT" "${CC}/committee_peers.yaml: sha256 ") $(exists "$DD/genesis/genesis.yaml")"
reset
ni_validator
chmod 0600 "$CC/committee_peers.yaml"
SNM_MODE=closed drv install
check "missing: a committee_peers.yaml other users cannot read stops with the reason, before the copy" "1 yes yes no" \
    "$RC $(has "$OUT" "The mainnet genesis validators' peer map: ${CC}/committee_peers.yaml is mode 600: other users cannot read it.") $(has "$OUT" "Run chmod 644 ${CC}/committee_peers.yaml first; nothing was copied.") $(exists "$DD/genesis/genesis.yaml")"
reset
ni_observer
rm -f "$CC/committee_peers.yaml"
SNM_MODE=closed drv install
check "missing: a node outside the committee does not read it" "0 same" "$RC $(same "$FX/bootstrap_servers.yaml" "$CFG/bootstrap-peers.yaml")"
# The published trusted nodes and bootstrap servers, which the merge of a closed install
# reads from the same directory, are checked with the chain configs: a missing or
# changed one stops setup before anything is copied, so a refused run leaves every file
# of the host as it found it (host_files): a first install as the steps before the copy
# leave it (the driver's keygen case runs them alone), a --json finalize as keygen left
# it, a re-run after a pin move as the installed node was.
# w_early FILE [TAG] -- that stop, for FILE at TAG (v1.0.0)
w_early() {
    printf 'The mainnet chain configs at %s publish %s, whose nodes a closed install trusts, and %s has no pinned copy of it (see above). Put chain-configs/mainnet/%s of %s there and run setup again; nothing was copied.' \
        "${2:-v1.0.0}" "$1" "$CC" "$1" "${2:-v1.0.0}"
}
# a first install of a node outside the committee, no trusted_nodes.yaml
reset
ni_observer
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv keygen
host_files > "$T/files-before"
reset
ni_observer
rm -f "$CC/trusted_nodes.yaml"
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv install
check "early: no trusted_nodes.yaml: a closed first install stops at the chain-config check, naming the file" "1 yes yes" \
    "$RC $(has "$OUT" "${CC}/trusted_nodes.yaml is missing or not a regular file.") $(has "$OUT" "$(w_early trusted_nodes.yaml)")"
check "early: no trusted_nodes.yaml: the host's files are those the steps before the copy leave, byte for byte" "" \
    "$(host_changed "$T/files-before")"
check "early: no trusted_nodes.yaml: nothing merged, recorded or rendered" "no |" \
    "$(exists "$CFG/trusted-nodes.yaml") $(metakey TRUSTED_NODES_FILE)|$(logf "$T/render.log")"
# a first install of a genesis validator, whose bootstrap map is committee_peers.yaml:
# bootstrap_servers.yaml, which only the merge reads, does not carry the pin
reset
ni_validator
SNM_MODE=closed drv keygen
host_files > "$T/files-before"
reset
ni_validator
printf '# changed\n' >> "$CC/bootstrap_servers.yaml"
SNM_MODE=closed drv install
check "early: a changed bootstrap_servers.yaml: a closed genesis validator's first install stops at the chain-config check" "1 yes yes" \
    "$RC $(has "$OUT" "${CC}/bootstrap_servers.yaml: sha256 $(sha256sum < "$CC/bootstrap_servers.yaml" | cut -d' ' -f1), expected $(sha256sum < "$PIN/bootstrap_servers.yaml" | cut -d' ' -f1) (mainnet).") $(has "$OUT" "$(w_early bootstrap_servers.yaml)")"
check "early: a changed bootstrap_servers.yaml: the host's files are those the steps before the copy leave, byte for byte" "" \
    "$(host_changed "$T/files-before")"
# --json: keygen, then a finalize whose trusted_nodes.yaml does not carry the pin
reset
ni_observer
SNM_JSON=true SNM_PHASE=keygen SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv keygen
host_files > "$T/files-before"
printf '# changed\n' >> "$CC/trusted_nodes.yaml"
SNM_JSON=true SNM_PHASE=finalize drv finalize
check "early, --json: a changed trusted_nodes.yaml: finalize stops at the chain-config check, with the error event" "1 yes" \
    "$RC $(has "$(logf "$T/events")" "{\"event\":\"error\",\"msg\":\"$(w_early trusted_nodes.yaml)\"}")"
check "early, --json: a changed trusted_nodes.yaml: the host's files are those keygen left, byte for byte" "" \
    "$(host_changed "$T/files-before")"
# a re-run over an installed genesis validator after the pins move to a tag whose
# parameters.yaml differs: no trusted_nodes.yaml, then a changed bootstrap_servers.yaml
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs.yaml" drv install
check "early: re-run: first the install completes" 0 "$RC"
host_files > "$T/files-before"
chain_configs v1.0.1
printf 'parameters: the mainnet fixture at v1.0.1\n' > "$CC/parameters.yaml"
cp "$CC/parameters.yaml" "$PIN/parameters.yaml"
rm -f "$CC/trusted_nodes.yaml"
drv install
check "early: re-run after a pin move, no trusted_nodes.yaml: stops at the chain-config check" "1 yes" \
    "$RC $(has "$OUT" "$(w_early trusted_nodes.yaml v1.0.1)")"
check "early: re-run after a pin move, no trusted_nodes.yaml: every file of the installed node as it was, byte for byte (.node-meta: its records)" "" \
    "$(host_changed "$T/files-before")"
cp "$PIN/trusted_nodes.yaml" "$CC/trusted_nodes.yaml"
printf '# changed\n' >> "$CC/bootstrap_servers.yaml"
drv install
check "early: re-run after a pin move, a changed bootstrap_servers.yaml: stops at the chain-config check" "1 yes" \
    "$RC $(has "$OUT" "$(w_early bootstrap_servers.yaml v1.0.1)")"
check "early: re-run after a pin move, a changed bootstrap_servers.yaml: every file of the installed node as it was, byte for byte (.node-meta: its records)" "" \
    "$(host_changed "$T/files-before")"
# where the merge reads neither file the check does not either: open and grace (with
# --bootstrap-peers, so no bootstrap default reads bootstrap_servers.yaml), none, and a
# file the network pins nothing for (testnet, above, pins neither)
for m in open grace; do
    reset
    ni_validator
    rm -f "$CC/trusted_nodes.yaml" "$CC/bootstrap_servers.yaml"
    SNM_MODE="$m" SNM_TRUSTED="$T/in/hubs.yaml" SNM_PEERS="$T/in/peers-own.yaml" drv install
    check "early: ${m}, neither file in the directory: completes, the operator's map alone" "0 same" \
        "$RC $(same "$T/in/hubs.yaml" "$CFG/trusted-nodes.yaml")"
done
reset
ni_validator
rm -f "$CC/trusted_nodes.yaml" "$CC/bootstrap_servers.yaml"
SNM_MODE=closed SNM_TRUSTED=none drv install
check "early: closed with --trusted-nodes none, neither file in the directory: completes with no trusted nodes map" "0 no" \
    "$RC $(exists "$CFG/trusted-nodes.yaml")"
reset
ni_observer
rm -f "$CC/trusted_nodes.yaml" "$PIN/trusted_nodes.yaml"
SNM_MODE=closed drv install
check "early: closed, trusted_nodes.yaml pinned to nothing and absent: completes with the bootstrap servers alone" \
    "0 $(map_keys "$FX/bootstrap_servers.yaml" | tr '\n' ' ')" "$RC $(map_keys "$CFG/trusted-nodes.yaml" | tr '\n' ' ')"
# no chain-config directory at all: the hint names the pinned files a closed install
# reads (a --json run stops after it instead of asking)
H_CLOSED="With --admission closed, copy trusted_nodes.yaml and committee_peers.yaml from there too: the node's trusted nodes, and a genesis validator's bootstrap peers, come from them."
# with --bootstrap-peers the bootstrap peers come from that file, so the hint speaks
# of the trusted nodes alone
H_CLOSED_PEERS="With --admission closed, copy bootstrap_servers.yaml and trusted_nodes.yaml from there too: the node's trusted nodes come from them."
H_CLOSED_TRUSTED="With --admission closed, copy trusted_nodes.yaml from there too: the node's trusted nodes come from it."
if [[ -e "/opt/telcoin-source/chain-configs/mainnet" ]]; then
    skip "hint: no chain configs found" "this host has /opt/telcoin-source/chain-configs/mainnet"
else
    reset
    ni_validator
    SNM_JSON=true SNM_PHASE=finalize SNM_GENESIS_DIR="$T/nowhere" SNM_MODE=closed drv install
    check_has "hint: no chain configs found, closed: trusted_nodes.yaml and committee_peers.yaml" "  ->  ${H_CLOSED}" "$OUT"
    check "hint: and bootstrap_servers.yaml on its own line" "1 yes" \
        "$RC $(has "$OUT" "  ->  Without --bootstrap-peers, copy bootstrap_servers.yaml from there too: it holds the node's bootstrap servers.")"
    SNM_JSON=true SNM_PHASE=finalize SNM_GENESIS_DIR="$T/nowhere" SNM_MODE=closed SNM_PEERS="$T/in/peers-own.yaml" drv install
    check_has "hint: with --bootstrap-peers: bootstrap_servers.yaml and trusted_nodes.yaml" "  ->  ${H_CLOSED_PEERS}" "$OUT"
    SNM_JSON=true SNM_PHASE=finalize SNM_GENESIS_DIR="$T/nowhere" SNM_MODE=open drv install
    check "hint: open names no file for the trusted nodes" "1 no" "$RC $(has "$OUT" "With --admission closed")"
    # a network that pins no bootstrap_servers.yaml, with --bootstrap-peers
    rm -f "$PIN/bootstrap_servers.yaml"
    SNM_JSON=true SNM_PHASE=finalize SNM_GENESIS_DIR="$T/nowhere" SNM_MODE=closed SNM_PEERS="$T/in/peers-own.yaml" drv install
    check_has "hint: trusted_nodes.yaml alone: the trusted nodes, not the bootstrap peers" "  ->  ${H_CLOSED_TRUSTED}" "$OUT"
    check "hint: trusted_nodes.yaml alone: no bootstrap_servers.yaml line, no word of bootstrap peers in the hint" "1 no no" \
        "$RC $(has "$OUT" "Without --bootstrap-peers") $(has "$OUT" "a genesis validator's bootstrap peers")"
fi

# -----------------------------------------------------------------------------
# no mode: a recorded bootstrap map is read back when committee_peers.yaml alone is
# pinned
# -----------------------------------------------------------------------------
reset
ni_validator
rm -f "$CC/bootstrap_servers.yaml" "$PIN/bootstrap_servers.yaml"
cp "$T/in/peers-own.yaml" "$CFG/bootstrap-peers.yaml"
meta "BOOTSTRAP_PEERS_FILE=${CFG}/bootstrap-peers.yaml" "STATE_EXPORT=off" "ADMISSION_MODE=" "TRUSTED_NODES_LOCAL_FILE="
drv install
check "read-back: no mode, committee_peers.yaml alone pinned: the recorded bootstrap map is kept" \
    "0 BOOTSTRAP_PEERS_FILE=${CFG}/bootstrap-peers.yaml ${PEERS_FLAG}" "$RC $(metakey BOOTSTRAP_PEERS_FILE) $(var NODE_EXTRA_FLAGS)"
check "read-back: no mode: nothing merged or rendered" "no " "$(exists "$CFG/trusted-nodes.yaml") $(logf "$T/render.log")"

# -----------------------------------------------------------------------------
# the swap: a published file replaced in the chain-config directory right after its
# pin is checked (SNM_SWAP; SNM_SWAP_AT=copy: after the merge's check of its copy), or
# as the bootstrap map's installer makes its temp file, after every check (SNM_GROW).
# The merge reads a root-only copy whose pin it checked, so a file replaced after the
# chain-config check is refused there; the bootstrap map's copy must carry the pin when
# it is installed (the real installer, SNM_REAL_INSTALL).
# -----------------------------------------------------------------------------
reset
ni_observer
SNM_MODE=closed SNM_SWAP="trusted_nodes.yaml:$T/in/trusted-swapped.yaml" drv install
check "swap: trusted_nodes.yaml replaced after the chain-config check: the merge's check of its copy stops setup, naming the file" "1 yes yes no" \
    "$RC $(has "$OUT" "${CC}/trusted_nodes.yaml: sha256 $(sha256sum < "$T/in/trusted-swapped.yaml" | cut -d' ' -f1), expected $(sha256sum < "$PIN/trusted_nodes.yaml" | cut -d' ' -f1) (mainnet).") $(has "$OUT" "Put chain-configs/mainnet/trusted_nodes.yaml of v1.0.0 there and run setup again; the trusted nodes map was not merged.") $(exists "$CFG/trusted-nodes.yaml")"
reset
ni_observer
SNM_MODE=closed SNM_SWAP="trusted_nodes.yaml:$T/in/trusted-swapped.yaml" SNM_SWAP_AT=copy drv install
check "swap: trusted_nodes.yaml replaced after the merge's check of its copy: completes; the directory holds the other file now" "0 same" \
    "$RC $(same "$T/in/trusted-swapped.yaml" "$CC/trusted_nodes.yaml")"
check "swap: the merged map is the checked file's: the 17 defaults, no added node, in network-config too" "${DEFAULTS}|${DEFAULTS}|0" \
    "$(map_keys "$CFG/trusted-nodes.yaml")|$(nc_keys trusted_nodes)|$(grep -c '203\.0\.113\.66' "$CFG/trusted-nodes.yaml")"
check "swap: the merge's lines name the directory's files, and its copies are gone" "no 0" \
    "$(has "$OUT" "${CFG}/trusted-nodes.published.") $(leftovers)"
reset
ni_validator
SNM_MODE=closed SNM_SWAP="bootstrap_servers.yaml:$T/in/servers-swapped.yaml" SNM_SWAP_AT=copy drv install
check "swap: bootstrap_servers.yaml replaced after the merge's check of its copy: the merged map holds the checked servers" "0 ${S1_PA} 0" \
    "$RC $(awk -v k="${S1_KEY}:" '$0 == k { f = 1; next } f && /network_address:/ { print $2; exit }' "$CFG/trusted-nodes.yaml") $(grep -c '203\.0\.113\.66' "$CFG/trusted-nodes.yaml")"
reset
ni_validator
SNM_MODE=closed SNM_REAL_INSTALL=1 drv install
check "swap: nothing replaced, the real installer: committee_peers.yaml installed byte for byte, with committee_peers" "0 same $(map_keys "$FX/committee_peers.yaml" | tr '\n' ' ')" \
    "$RC $(same "$FX/committee_peers.yaml" "$CFG/bootstrap-peers.yaml") $(nc_keys committee_peers | tr '\n' ' ')"
reset
ni_validator
SNM_MODE=closed SNM_REAL_INSTALL=1 SNM_SWAP="committee_peers.yaml:$T/in/peers-swapped.yaml" drv install
check "swap: committee_peers.yaml replaced after its check: setup stops, naming the file and its pin" "1 yes" \
    "$RC $(has "$OUT" "${CC}/committee_peers.yaml changed after it was checked: sha256 $(sha256sum < "$T/in/peers-swapped.yaml" | cut -d' ' -f1), expected $(sha256sum < "$PIN/committee_peers.yaml" | cut -d' ' -f1) (the mainnet pin of committee_peers.yaml); the bootstrap peers map was not installed.")"
check "swap: committee_peers.yaml replaced: no bootstrap map installed or recorded, nothing merged or rendered, no temp file left" "no BOOTSTRAP_PEERS_FILE= no same |0" \
    "$(exists "$CFG/bootstrap-peers.yaml") $(metakey BOOTSTRAP_PEERS_FILE) $(exists "$CFG/trusted-nodes.yaml") $(same "$T/in/nc-before" "$NC") $(logf "$T/render.log")|$(leftovers)"
reset
ni_observer
SNM_MODE=closed SNM_REAL_INSTALL=1 SNM_GROW="$CC/bootstrap_servers.yaml:$T/in/servers-swapped.yaml" drv install
check "swap: bootstrap_servers.yaml replaced after its checks, as the installer makes its temp file: setup stops, naming the file and its pin; nothing installed" "1 yes no|" \
    "$RC $(has "$OUT" "${CC}/bootstrap_servers.yaml changed after it was checked: sha256 $(sha256sum < "$T/in/servers-swapped.yaml" | cut -d' ' -f1), expected $(sha256sum < "$PIN/bootstrap_servers.yaml" | cut -d' ' -f1) (the mainnet pin of bootstrap_servers.yaml); the bootstrap peers map was not installed.") $(exists "$CFG/bootstrap-peers.yaml")|$(logf "$T/render.log")"
# a published file past the 64 KiB cap, or one with no end (a sparse file of 1 GiB
# stands in for /dev/zero; SNM_FSIZE stops a read that does not stop at 4 MiB), in
# place after the chain-config check or the installer's: each read of the chain-config
# directory copies 65537 bytes, one past the cap, and the check of the copy refuses it
sparse() { rm -f "$1"; truncate -s "$2" "$1" 2>/dev/null || dd if=/dev/null of="$1" bs=1 count=0 seek="$2" 2>/dev/null; }
sparse "$T/in/endless" 1073741824
sparse "$T/in/zeros-65537" 65537
reset
ni_observer
SNM_MODE=closed SNM_FSIZE=4096 SNM_SWAP="trusted_nodes.yaml:$T/in/endless" drv install
check "bound: a trusted_nodes.yaml of 1 GiB after the chain-config check: the merge checks the pin of its first 65537 bytes, and setup stops" "1 yes yes" \
    "$RC $(has "$OUT" "${CC}/trusted_nodes.yaml: sha256 $(sha256sum < "$T/in/zeros-65537" | cut -d' ' -f1), expected $(sha256sum < "$PIN/trusted_nodes.yaml" | cut -d' ' -f1) (mainnet).") $(has "$OUT" "The mainnet chain configs at v1.0.0 publish trusted_nodes.yaml, whose nodes a closed install trusts, and ${CC} has no pinned copy of it (see above). Put chain-configs/mainnet/trusted_nodes.yaml of v1.0.0 there and run setup again; the trusted nodes map was not merged.")"
check "bound: the merge's copy is gone; nothing merged, recorded or rendered" "0 no |" \
    "$(leftovers) $(exists "$CFG/trusted-nodes.yaml") $(metakey TRUSTED_NODES_FILE)|$(logf "$T/render.log")"
reset
ni_observer
SNM_MODE=closed SNM_REAL_INSTALL=1 SNM_FSIZE=4096 SNM_GROW="$CC/bootstrap_servers.yaml:$T/in/endless" drv install
check "bound: bootstrap_servers.yaml made a link to 1 GiB after the installer's check: the copy is 65537 bytes and fails its check; setup stops" "1 yes yes" \
    "$RC $(has "$OUT" "--bootstrap-peers: the copy of ${CC}/bootstrap_servers.yaml failed its check: ${CFG}/bootstrap-peers.yaml.") $(has "$OUT" " is 65537 bytes; a peers map may have at most 65536 (64 KiB).")"
check "bound: the installer's temp file is gone; no bootstrap map installed, nothing rendered" "0 no|" \
    "$(leftovers) $(exists "$CFG/bootstrap-peers.yaml")|$(logf "$T/render.log")"

# -----------------------------------------------------------------------------
# a signal: with main's traps (SNM_TRAPS), TERM while the merge's copies exist
# (SNM_KILL=copies) or right after the merged map is installed (SNM_KILL=write),
# when tn_write_root_file has left TN_INFLIGHT_TMP empty and the merge's temp file
# is still there; the exit trap removes both, and changes nothing when there is
# nothing to remove
# -----------------------------------------------------------------------------
# unleft -- remove what an earlier case left beside the maps, so that each case
# counts only its own
unleft() { rm -rf "$CFG"/trusted-nodes.yaml.* "$CFG"/trusted-nodes.published.* "$CFG"/bootstrap-peers.yaml.*; }
reset
unleft
ni_observer
SNM_MODE=closed SNM_TRAPS=1 SNM_KILL=copies drv install
check "signal: TERM at the check of the merge's copy: rc 143, no copies directory left" "143 0" "$RC $(leftovers)"
reset
unleft
ni_observer
SNM_MODE=closed SNM_TRAPS=1 SNM_KILL=write drv install
check "signal: TERM as the merged map is installed: rc 143, the map in place, no temp file left beside it" "143 yes 0" \
    "$RC $(exists "$CFG/trusted-nodes.yaml") $(leftovers)"
reset
unleft
ni_observer
SNM_MODE=closed drv install
NOTRAP_OUT="$OUT"
reset
unleft
ni_observer
SNM_MODE=closed SNM_TRAPS=1 drv install
check "signal: no signal: with main's traps the run completes as without, the same output, nothing left" "0 same 0" \
    "$RC $(if [[ "$OUT" == "$NOTRAP_OUT" ]]; then echo same; else echo differ; fi) $(leftovers)"
reset
unleft
ni_observer
rm -f "$CC/trusted_nodes.yaml"
SNM_MODE=closed SNM_TRAPS=1 drv install
check "signal: a refusal in the merge with main's traps: rc 1, nothing left, no message from the exit trap" "1 0 no" \
    "$RC $(leftovers) $(has "$OUT" "rm: ")"

# -----------------------------------------------------------------------------
# the budget: past 64 privileged peers the count is a warning, and so is a count
# that cannot be made (tn_privileged_peers_check rc 4)
# -----------------------------------------------------------------------------
reset
ni_validator
SNM_MODE=closed SNM_TRUSTED="$T/in/hubs-50.yaml" drv install
check "budget: 50 hubs of the operator's and the 17 defaults: completes, every entry kept" "0 67" "$RC $(nkeys "$CFG/trusted-nodes.yaml")"
check_has "budget: 76 privileged peers is a warning" "  [WARN] $(priv_over 76 9 67 0)" "$OUT"
# node-info.yaml with no bls_public_key: the network keys of ni_observer alone. The
# merge reads that key for any map, so the run trusts no node (--trusted-nodes none).
ni_nokey() {
    ni_observer
    grep -v '^bls_public_key:' "$DD/node-info.yaml" > "$T/ni-nokey"
    mv "$T/ni-nokey" "$DD/node-info.yaml"
}
W_NOKEY="cannot count the privileged peers: cannot read this node's BLS key from ${DD}/node-info.yaml"
reset
ni_nokey
SNM_MODE=closed SNM_TRUSTED=none drv install
check "budget: no bls_public_key in node-info.yaml: completes; the count it cannot make is a warning, not an ordinary line" "0 yes no" \
    "$RC $(has "$OUT" "  [WARN] ${W_NOKEY}") $(has "$OUT" "  ->  cannot count")"
reset
ni_nokey
SNM_JSON=true SNM_PHASE=finalize SNM_MODE=closed SNM_TRUSTED=none drv install
check "budget: no bls_public_key, --json: a log event starting WARNING:, as the other warnings" "0 yes no" \
    "$RC $(has "$(logf "$T/events")" "{\"event\":\"log\",\"msg\":\"WARNING: ${W_NOKEY}\"}") $(has "$(logf "$T/events")" "\"msg\":\"cannot count")"
# a genesis committee.yaml (pinned, so copied) that names no validator under authorities
reset
ni_observer
printf 'epoch: 0\n' > "$CC/committee.yaml"
cp "$CC/committee.yaml" "$PIN/committee.yaml"
SNM_MODE=closed drv install
check "budget: a committee.yaml with no validator: completes with the 17 defaults; the count it cannot make is a warning" "0 17 yes" \
    "$RC $(nkeys "$CFG/trusted-nodes.yaml") $(has "$OUT" "  [WARN] cannot count the privileged peers: ${DD}/genesis/committee.yaml names no validator under authorities")"

finish
