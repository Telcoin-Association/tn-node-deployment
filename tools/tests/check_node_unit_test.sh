#!/usr/bin/env bash
# tools/tests/check_node_unit_test.sh -- check-node.sh's passphrase-delivery,
# sandbox and mainnet health-monitor checks (check_unit_environ,
# check_unit_sandbox, check_healthcheck_on_mainnet) on fixture trees, as a
# normal user: a current start script and unit pass; an older script that
# exports the passphrase, a unit that sets it, and a mainnet node with the
# health monitor fail; a --healthcheck that a worker gateway reads
# (GATEWAY_UPSTREAM) passes; a unit without the sandbox warns. The functions are cut
# from check-node.sh. Maintainer tooling (not updater-tracked). bash 3.2 safe.
set -u
# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
T="$TN_TEST_TMP"
CN="$TN_TEST_REPO/check-node.sh"
{
    sed -n '/^have_fns() {/,/^}/p' "$CN"
    sed -n '/^detect_data_dir() {/,/^}/p' "$CN"
    sed -n '/^cn_json_str() {/,/^}/p' "$CN"
    sed -n '/^cn_jf() {/,/^}/p' "$CN"
    sed -n '/^cn_json_object() {/,/^}/p' "$CN"
    sed -n '/^cn_verdict() {/,/^}/p' "$CN"
    awk '/^# HARDENING CHECKS/ { f = 1 } /^# REPORT HEADER/ { f = 0 } f' "$CN"
} > "$T/fns.sh"
TN_ROOT_PREFIX="$T/fx"
mkdir -p "$T/fx/etc/telcoin" "$T/fx/etc/systemd/system" "$T/fx/usr/local/libexec/telcoin"
eval "$(tn_test_source_common)"
# shellcheck source=/dev/null
. "$T/fns.sh"
# The fixture tree is not root-owned; the launch target is the fixture script.
tn_node_launch_target() { printf 'telcoin source %s\n' "$T/fx/usr/local/libexec/telcoin/tn-start"; }
SERVICE_NAME=telcoin
NETWORK=testnet DATA_DIR=/var/lib/telcoin PASSPHRASE_METHOD=stdin LOG_TARGET=file
printf 'NETWORK=testnet\nINSTALL_METHOD=source\n' > "$T/fx/etc/telcoin/.node-meta"
UNIT="$T/fx/etc/systemd/system/telcoin.service"
SCRIPT="$T/fx/usr/local/libexec/telcoin/tn-start"
ARGS="--datadir /var/lib/telcoin -vvv --http --http.addr 127.0.0.1"

runc() {  # runc FN -> OUT, ISSUES
    HEALTH_ISSUES=0
    OUT="$("$1" 2>&1; printf '\nissues=%s' "$HEALTH_ISSUES")"
}
current() {
    _tn_node_unit_text source > "$UNIT"
    _tn_start_script_text source /opt/telcoin/telcoin-network "$ARGS" > "$SCRIPT"
}

current
runc check_unit_environ
check_has "current form: no issue" "issues=0" "$OUT"
check_has "current form: stdin reported" "yes" "$(printf '%s' "$OUT" | grep -q 'on stdin' && echo yes)"
runc check_unit_sandbox
check_has "current unit: sandbox in place" "yes" "$(printf '%s' "$OUT" | grep -q 'sandbox in place' && echo yes)"
sed 's/^UMask=0027$/UMask=0077/' "$UNIT" > "$T/u77" && cp "$T/u77" "$UNIT"
runc check_unit_sandbox
check_has "older UMask=0077 unit: sandbox in place" "yes" "$(printf '%s' "$OUT" | grep -q 'sandbox in place' && echo yes)"
sed 's/^UMask=0077$/UMask=0022/' "$UNIT" > "$T/u77" && cp "$T/u77" "$UNIT"
runc check_unit_sandbox
check_has "UMask=0022: sandbox warning" "yes" "$(printf '%s' "$OUT" | grep -q 'lacks sandbox settings: UMask=0027' && echo yes)"
current

printf '#!/bin/bash\nexport TN_BLS_PASSPHRASE=$(cat "$CREDENTIALS_DIRECTORY/bls-passphrase")\nexec /opt/telcoin/telcoin-network node %s\n' "$ARGS" > "$SCRIPT"
runc check_unit_environ
check_has "exporting script: an issue" "issues=1" "$OUT"
current
printf 'Environment="TN_BLS_PASSPHRASE=hunter2"\n' >> "$UNIT"
runc check_unit_environ
check_has "unit Environment= with the passphrase: an issue" "issues=1" "$OUT"
check_lacks "the value is never printed" "hunter2" "$OUT"
current
printf 'TN_BLS_PASSPHRASE=x\n' > "$T/fx/etc/telcoin/node.env"
runc check_unit_environ
check_has "EnvironmentFile with the passphrase: an issue" "issues=1" "$OUT"
rm -f "$T/fx/etc/telcoin/node.env"

printf '[Service]\nUser=telcoin\nExecStart=/usr/local/libexec/telcoin/tn-start\n' > "$UNIT"
runc check_unit_sandbox
check_has "bare unit: sandbox warning" "yes" "$(printf '%s' "$OUT" | grep -q 'lacks sandbox settings' && echo yes)"
check_has "bare unit: a warning, not an issue" "issues=0" "$OUT"

printf 'NETWORK=mainnet\nINSTALL_METHOD=source\n' > "$T/fx/etc/telcoin/.node-meta"
current
runc check_healthcheck_on_mainnet
check_has "mainnet without the monitor: ok" "issues=0" "$OUT"
_tn_start_script_text source /opt/telcoin/telcoin-network "$ARGS --healthcheck 9090" > "$SCRIPT"
runc check_healthcheck_on_mainnet
check_has "mainnet with --healthcheck: an issue" "issues=1" "$OUT"
current
printf 'NETWORK=mainnet\nENABLE_HEALTHCHECK_MONITOR=true\n' > "$T/fx/etc/telcoin/.node-meta"
runc check_healthcheck_on_mainnet
check_has "mainnet with the monitor in .node-meta: an issue" "issues=1" "$OUT"
printf 'NETWORK=testnet\nENABLE_HEALTHCHECK_MONITOR=true\n' > "$T/fx/etc/telcoin/.node-meta"
runc check_healthcheck_on_mainnet
check "testnet: not checked" "issues=0" "$(printf '%s' "$OUT" | tail -n 1)"

# Behind a worker gateway (GATEWAY_UPSTREAM) --healthcheck is the gateway's
# readiness port, not the monitor; ENABLE_HEALTHCHECK_MONITOR=true still fails.
printf 'NETWORK=mainnet\nINSTALL_METHOD=source\nGATEWAY_UPSTREAM=10.0.0.5\n' > "$T/fx/etc/telcoin/.node-meta"
_tn_start_script_text source /opt/telcoin/telcoin-network "$ARGS --healthcheck 0.0.0.0:43174" > "$SCRIPT"
runc check_healthcheck_on_mainnet
check_has "mainnet behind a gateway with --healthcheck: no issue" "issues=0" "$OUT"
check_has "mainnet behind a gateway: the flag serves the gateway" "yes" \
    "$(printf '%s' "$OUT" | grep -qF -- '--healthcheck 0.0.0.0:43174 on the node line serves the worker gateway at 10.0.0.5' && echo yes)"
check_lacks "mainnet behind a gateway: not told to remove the flag" "remove" "$OUT"
printf 'NETWORK=mainnet\nINSTALL_METHOD=source\nGATEWAY_UPSTREAM=10.0.0.5\nENABLE_HEALTHCHECK_MONITOR=true\n' > "$T/fx/etc/telcoin/.node-meta"
runc check_healthcheck_on_mainnet
check_has "mainnet behind a gateway, monitor in .node-meta: an issue" "issues=1" "$OUT"
check_has "monitor behind a gateway: names the .node-meta line, keeps --healthcheck" "yes" \
    "$(printf '%s' "$OUT" | grep -F 'ENABLE_HEALTHCHECK_MONITOR=true in .node-meta' | grep -qF 'Keep --healthcheck on the node line' && echo yes)"
current
printf 'NETWORK=mainnet\nINSTALL_METHOD=source\nGATEWAY_UPSTREAM=10.0.0.5\n' > "$T/fx/etc/telcoin/.node-meta"
runc check_healthcheck_on_mainnet
check_has "mainnet behind a gateway without --healthcheck: no issue here" "issues=0" "$OUT"
check_has "mainnet behind a gateway without --healthcheck: no monitor" "yes" \
    "$(printf '%s' "$OUT" | grep -qF 'No testnet health monitor on this mainnet node' && echo yes)"
# GATEWAY_UPSTREAM twice: which gateway, if any, reads --healthcheck is unknown.
printf 'NETWORK=mainnet\nINSTALL_METHOD=source\nGATEWAY_UPSTREAM=10.0.0.5\nGATEWAY_UPSTREAM=10.0.0.6\n' > "$T/fx/etc/telcoin/.node-meta"
_tn_start_script_text source /opt/telcoin/telcoin-network "$ARGS --healthcheck 0.0.0.0:43174" > "$SCRIPT"
runc check_healthcheck_on_mainnet
check_has "GATEWAY_UPSTREAM twice: no issue here (the gateway check counts it)" "issues=0" "$OUT"
check_has "GATEWAY_UPSTREAM twice: names the duplicate" "yes" \
    "$(printf '%s' "$OUT" | grep -qF 'GATEWAY_UPSTREAM is set more than once in .node-meta, so whether --healthcheck on the node line serves a gateway was not checked; remove the extra lines' && echo yes)"
check_lacks "GATEWAY_UPSTREAM twice: not told to remove --healthcheck" "remove it" "$OUT"
check_lacks "GATEWAY_UPSTREAM twice: no monitor claim" "health monitor is on" "$OUT"
# ENABLE_HEALTHCHECK_MONITOR=true is an issue with a gateway or without one, so
# the duplicate does not hide it.
printf 'NETWORK=mainnet\nINSTALL_METHOD=source\nGATEWAY_UPSTREAM=10.0.0.5\nGATEWAY_UPSTREAM=10.0.0.6\nENABLE_HEALTHCHECK_MONITOR=true\n' > "$T/fx/etc/telcoin/.node-meta"
runc check_healthcheck_on_mainnet
check_has "GATEWAY_UPSTREAM twice, monitor in .node-meta: an issue" "issues=1" "$OUT"
check_has "GATEWAY_UPSTREAM twice, monitor in .node-meta: names the line" "yes" \
    "$(printf '%s' "$OUT" | grep -qF 'The testnet health monitor is on for this mainnet node (ENABLE_HEALTHCHECK_MONITOR=true in .node-meta); remove that line.' && echo yes)"
check_has "GATEWAY_UPSTREAM twice, monitor in .node-meta: names the duplicate too" "yes" \
    "$(printf '%s' "$OUT" | grep -qF 'GATEWAY_UPSTREAM is set more than once in .node-meta' && echo yes)"
current

# ---- LIB-B: resolve_network picks the network's own RPC, never another's -------------
# resolve_network and the helpers it calls, cut from check-node.sh, over the
# fixture .node-meta; LOCAL_CHAIN_ID stands in for the local RPC's chain id.
{
    for f in network_chain_id network_rpc_url chain_network hex_to_dec resolve_network network_gap_reason; do
        sed -n "/^${f}() {/,/^}/p" "$CN"
    done
} > "$T/net.sh"
# shellcheck source=/dev/null
. "$T/net.sh"
NWMETA="$T/fx/etc/telcoin/.node-meta"
# resolve META-LINE NETWORK-RPC QUERY -- one resolve_network from a clean state.
resolve() {
    if [[ -n "$1" ]]; then printf '%s\n' "$1" > "$NWMETA"; else rm -f "$NWMETA"; fi
    NODE_NETWORK="" NETWORK_SRC="" NETWORK_NOTE="" EXPECTED_CHAIN_ID=""
    NETWORK_RPC="$2" QUERY_NETWORK="$3" NETWORK_RPC_LABEL="" NETWORK_SKIP_WHY="--no-network"
    NETWORK_WRONG_CHAIN=""
    LOCAL_CHAIN_ID=""
    resolve_network
}
resolve "NETWORK=mainnet" "" true
check "mainnet: its own public RPC" "$MAINNET_RPC_URL" "$NETWORK_RPC"
check "mainnet: the header line names the network" "$MAINNET_RPC_URL (mainnet public RPC)" "$NETWORK_RPC_LABEL"
check "mainnet: the network is queried" true "$QUERY_NETWORK"
resolve "NETWORK=testnet" "" true
check "testnet: its own public RPC" "$TESTNET_RPC_URL" "$NETWORK_RPC"
resolve "NETWORK=devnet" "" true
check "devnet: its own public RPC" "$DEVNET_RPC_URL" "$NETWORK_RPC"
resolve "" "" true
check "unknown network: no network RPC" "" "$NETWORK_RPC"
check "unknown network: not queried" false "$QUERY_NETWORK"
check "unknown network: the skip note" "network unknown; give --network-rpc URL to compare" "$NETWORK_SKIP_WHY"
check "unknown network: the reason other sections give" "network unknown; give --network-rpc URL to compare" "$(network_gap_reason)"
check "unknown network: the header line says none" "none (network unknown; give --network-rpc URL to compare)" "$NETWORK_RPC_LABEL"
resolve "NETWORK=adiri" "" true
check "NETWORK not a known name: no network RPC" "" "$NETWORK_RPC"
check_lacks "NETWORK not a known name: never the testnet RPC" "adiri.tel" "$NETWORK_RPC $NETWORK_RPC_LABEL"
resolve "" "https://rpc.example.org" true
check "unknown network, --network-rpc: used" "https://rpc.example.org" "$NETWORK_RPC"
check "unknown network, --network-rpc: queried" true "$QUERY_NETWORK"
check "unknown network, --network-rpc: the header line" "https://rpc.example.org (--network-rpc, for an unknown network)" "$NETWORK_RPC_LABEL"
resolve "NETWORK=mainnet" "https://rpc.example.org" true
check "mainnet, --network-rpc wins" "https://rpc.example.org" "$NETWORK_RPC"
check "mainnet, --network-rpc: the header line" "https://rpc.example.org (--network-rpc, for mainnet)" "$NETWORK_RPC_LABEL"
resolve "" "" false
check "--no-network, unknown network: no header line" "" "$NETWORK_RPC_LABEL"
check "--no-network: the reason stays --no-network" "--no-network" "$(network_gap_reason)"
rm -f "$NWMETA"
NODE_NETWORK="" NETWORK_RPC="" QUERY_NETWORK=true LOCAL_CHAIN_ID="0x$(printf '%x' "$MAINNET_CHAIN_ID")"
resolve_network
check "no .node-meta, a mainnet chain id: the mainnet RPC" "$MAINNET_RPC_URL" "$NETWORK_RPC"
# The mainnet chain id is 731; 487, the old one, is a devnet genesis id upstream now.
check "chain_network: 731 is mainnet, 487 is no Telcoin network" "mainnet|" "$(chain_network 731)|$(chain_network 487)"
NODE_NETWORK="" NETWORK_SRC="" NETWORK_RPC="" QUERY_NETWORK=true LOCAL_CHAIN_ID="0x2db"
resolve_network
check "no .node-meta, local chain 0x2db: mainnet from the local chain id" "mainnet|the local chain id" "${NODE_NETWORK}|${NETWORK_SRC}"
NODE_NETWORK="" NETWORK_SRC="" NETWORK_RPC="" QUERY_NETWORK=true LOCAL_CHAIN_ID="0x1e7"
resolve_network
check "no .node-meta, local chain 0x1e7 (487): network unknown, not queried" "|false" "${NODE_NETWORK}|${QUERY_NETWORK}"
# The report prints the header line and the section 3 skip from these variables.
check "the report header prints NETWORK_RPC_LABEL" 1 "$(grep -c 'print_info "Network RPC:  ${NETWORK_RPC_LABEL}"' "$CN")"
check "the section 3 skip prints NETWORK_SKIP_WHY" 1 "$(grep -c 'print_info "Network query skipped (${NETWORK_SKIP_WHY})"' "$CN")"
# ---- REL: the script release block (report_scripts_release) ----------------------------
# report_scripts_release and its helpers, cut from check-node.sh, over a fixture
# scripts dir; a date shim on PATH answers `date -u +%Y-%m-%d` with TODAY.
{
    for f in ymd_days cn_days cn_manifest_key report_scripts_release; do
        sed -n "/^${f}() {/,/^}/p" "$CN"
    done
} > "$T/rel.sh"
# shellcheck source=/dev/null
. "$T/rel.sh"
mkdir -p "$T/relbin" "$T/scripts"
REAL_DATE="$(type -P date)"
cat > "$T/relbin/date" <<EOF
#!/bin/sh
if [ -n "\${TODAY:-}" ] && [ "\$*" = "-u +%Y-%m-%d" ]; then echo "\$TODAY"; exit 0; fi
exec $REAL_DATE "\$@"
EOF
chmod +x "$T/relbin/date"
PATH="$T/relbin:$PATH"
export TODAY=""
ESC="$(printf '\033')"
# shellcheck disable=SC2034  # read by report_scripts_release
SCRIPT_DIR="$T/scripts"
# relrep -- run the block: OUT gets its text without colour escapes.
relrep() {
    OUT="$(report_scripts_release 2>&1 | sed "s/${ESC}\[[0-9;]*m//g")"
}
# record LINE... -- the fixture MANIFEST record: the LINEs, then one hash line.
record() {
    printf '%s\n' "$@" "sha256  $(printf '%064d' 0)  update-scripts.sh" > "$T/scripts/MANIFEST"
}

record format=1 release=scripts-v2.1.0 serial=2 min_updater=2.0.0 date=2026-11-10 expires=2027-02-08
TODAY=2026-11-22 relrep
check_has "scripts: the step" ">>> Checking the script release..." "$OUT"
check_has "scripts: tag, serial, date and age" "  ->  Scripts release: scripts-v2.1.0 (serial 2), released 2026-11-10, 12 days ago" "$OUT"
check_has "scripts: expiry ahead" "  [OK]  Scripts release expires 2027-02-08 (in 78 days)" "$OUT"
TODAY=2026-11-10 relrep
check_has "scripts: released today" "  ->  Scripts release: scripts-v2.1.0 (serial 2), released 2026-11-10, today" "$OUT"
TODAY=2026-11-11 relrep
check_has "scripts: released 1 day ago" "  ->  Scripts release: scripts-v2.1.0 (serial 2), released 2026-11-10, 1 day ago" "$OUT"
TODAY=2027-02-07 relrep
check_has "scripts: expires tomorrow" "  [OK]  Scripts release expires 2027-02-08 (in 1 day)" "$OUT"
TODAY=2027-02-11 relrep
check_has "scripts, expired: warns" "  [WARN] Scripts release scripts-v2.1.0 expired 3 days ago (on 2027-02-08): a newer signed release is overdue." "$OUT"
check_has "scripts, expired: what to run" "  ->    Check for it: bash $T/scripts/update-scripts.sh --check" "$OUT"
TODAY=2027-02-08 relrep
check_has "scripts, expires today: expired today" "  [WARN] Scripts release scripts-v2.1.0 expired today (on 2027-02-08): a newer signed release is overdue." "$OUT"
TODAY=2027-02-09 relrep
check_has "scripts, expired yesterday: 1 day ago" "  [WARN] Scripts release scripts-v2.1.0 expired 1 day ago (on 2027-02-08): a newer signed release is overdue." "$OUT"

record format=1 release=scripts-v2.0.0 serial=1 min_updater=2.0.0
TODAY=2026-11-22 relrep
check_has "scripts, 2.0.0 record: no date" "  ->  Scripts release: scripts-v2.0.0 (serial 1), release date not recorded" "$OUT"
check_has "scripts, 2.0.0 record: no expiry" "  ->    The release carries no expiry date." "$OUT"
check_lacks "scripts, 2.0.0 record: no warning" "[WARN]" "$OUT"

record format=1 release=scripts-v2.1.0 serial=2 min_updater=2.0.0 date=2026-11-10 expires=2027-02-30
TODAY=2026-11-22 relrep
check_has "scripts, bad expires: warns" "  [WARN] The release record has an unreadable expiry date: expires=2027-02-30" "$OUT"
record format=1 serial=2
relrep
check_has "scripts, no release= line: warns" "  [WARN] The release record $T/scripts/MANIFEST lacks a valid release= or serial= line." "$OUT"

rm -f "$T/scripts/MANIFEST"
relrep
check_has "scripts, no record: warns" "  [WARN] No signed release installed: $T/scripts has no MANIFEST record." "$OUT"
check_has "scripts, no record: what to run" "  ->    Bring the scripts to the latest signed release: bash $T/scripts/update-scripts.sh" "$OUT"

# The real date of this host (GNU, busybox or macOS), far-off dates either way.
record format=1 release=scripts-v2.1.0 serial=2 min_updater=2.0.0 date=2019-10-01 expires=2019-12-31
relrep
check "scripts, real date: expired 2019-12-31" "yes" \
    "$(printf '%s\n' "$OUT" | grep -qE '^  \[WARN\] Scripts release scripts-v2\.1\.0 expired [0-9]+ days ago \(on 2019-12-31\)' && echo yes || echo no)"
record format=1 release=scripts-v2.1.0 serial=2 min_updater=2.0.0 date=2019-10-01 expires=2999-12-31
relrep
check "scripts, real date: expires 2999-12-31" "yes" \
    "$(printf '%s\n' "$OUT" | grep -qE '^  \[OK\]  Scripts release expires 2999-12-31 \(in [0-9]+ days\)$' && echo yes || echo no)"
TODAY=""
check "the report runs the scripts block" 1 "$(grep -c '^report_scripts_release$' "$CN")"
check_lacks "the scripts block warns and never counts a health issue" "HEALTH_ISSUES" "$(sed -n '/^report_scripts_release() {/,/^}/p' "$CN")"

# ---- ADM: a staked mainnet validator runs Closed admission (check_admission_mainnet) ----
# The rule and its helpers, cut from check-node.sh, over the fixture .node-meta
# and network-config. The stake status is §3's cached read for the node's own
# address; no RPC answers, so nothing else can be read.
{
    for f in lower stake_label stake_status_for_rule network_config_admission_mode check_admission_mainnet; do
        sed -n "/^${f}() {/,/^}/p" "$CN"
    done
} > "$T/adm.sh"
# shellcheck source=/dev/null
. "$T/adm.sh"
ADD="$T/fx/var/lib/telcoin"
NC="$ADD/network-config"
mkdir -p "$ADD"
A1=0x00000000000000000000000000000000000000a1
# shellcheck disable=SC2034  # read by stake_status_for_rule
EXEC_SRC=node-info.yaml EXEC_ADDR="$A1" VALIDATOR_ADDRESS="$A1" NETWORK_OK=false LOCAL_RPC_MODE=DOWN
admeta() { printf '%s\n' "DATA_DIR=$ADD" "$@" > "$NWMETA"; }
adm() {  # adm RC LINE -- the cached stake read, then the rule: OUT without colour escapes, then issues=N
    # shellcheck disable=SC2034  # read by stake_status_for_rule
    ONCHAIN_STAKE_RC="$1" ONCHAIN_STAKE_LINE="$2"
    HEALTH_ISSUES=0
    OUT="$(check_admission_mainnet 2>&1; printf '\nissues=%s' "$HEALTH_ISSUES")"
    OUT="$(printf '%s\n' "$OUT" | sed "s/${ESC}\[[0-9;]*m//g")"
}
silent() { sed '/^$/d' <<< "$OUT"; }
FIX="Run: sudo bash edit-config.sh --set admission=closed"
DEFAULT=", then sudo bash edit-config.sh --set trusted_nodes=default"
REFRESH="Run: sudo bash edit-config.sh and choose 13) Refresh chain configs, then sudo bash edit-config.sh --set admission=closed"
OPEN="  [WARN] This node is Active on mainnet, but its admission mode is open (from .node-meta); mainnet validators run Closed admission with their trusted hubs."
UNSET="  [WARN] This node is Active on mainnet, but no admission mode is set, so it runs Open; mainnet validators run Closed admission with their trusted hubs."
# The pinned directory edit-config.sh merges the published trusted nodes and
# bootstrap servers from, with the files at the mainnet tag (their sha256 are the pins).
CCD="$T/fx/etc/telcoin/chain-configs/mainnet"
pinned() {
    rm -rf "$CCD"
    mkdir -p "$CCD"
    cp "$TN_TEST_DIR/trusted.d/mainnet/trusted_nodes.yaml" "$TN_TEST_DIR/trusted.d/mainnet/bootstrap_servers.yaml" "$CCD/"
}
pinned

admeta NETWORK=mainnet ADMISSION_MODE=closed
adm 0 "3 12 0 0"
check_has "active, closed in .node-meta: ok" "  [OK]  Admission mode closed (from .node-meta), as mainnet validators run" "$OUT"
check_has "active, closed: no issue" "issues=0" "$OUT"
admeta NETWORK=mainnet ADMISSION_MODE=open
adm 0 "3 12 0 0"
check_has "active, open, no trusted nodes recorded: closed admission merges the published nodes, so only the setter" \
    "${OPEN} ${FIX}" "$OUT"
check_has "active, open: never an issue" "issues=0" "$OUT"
admeta NETWORK=mainnet ADMISSION_MODE=open "TRUSTED_NODES_LOCAL_FILE=" "TRUSTED_NODES_FILE="
adm 0 "3 12 0 0"
check_has "active, open, the published nodes chosen (no map of the operator's): only the setter" "${OPEN} ${FIX}" "$OUT"
admeta NETWORK=mainnet "ADMISSION_MODE=" "TRUSTED_NODES_LOCAL_FILE="
adm 0 "3 12 0 0"
check_has "active, no mode, the published nodes chosen: only the setter" "${UNSET} ${FIX}" "$OUT"
admeta NETWORK=mainnet ADMISSION_MODE=open "TRUSTED_NODES_LOCAL_FILE=$T/fx/etc/telcoin/trusted-nodes.local.yaml" \
    "TRUSTED_NODES_FILE=$T/fx/etc/telcoin/trusted-nodes.yaml"
adm 0 "3 12 0 0"
check_has "active, open, a map of the operator's: only the setter" "${OPEN} ${FIX}" "$OUT"
admeta NETWORK=mainnet ADMISSION_MODE=open "TRUSTED_NODES_FILE="
adm 0 "3 12 0 0"
check_has "active, open, a host set up by an older release with no map: only the setter" "${OPEN} ${FIX}" "$OUT"
admeta NETWORK=mainnet ADMISSION_MODE=grace TRUSTED_NODES_LOCAL_FILE=none "TRUSTED_NODES_FILE="
adm 0 "4 12 0 4294967295"
check_has "pending exit, grace, trusted nodes none: the setter, then trusted_nodes=default" \
    "  [WARN] This node is Pending Exit on mainnet, but its admission mode is grace (from .node-meta); mainnet validators run Closed admission with their trusted hubs. ${FIX}${DEFAULT}" "$OUT"
admeta NETWORK=mainnet "ADMISSION_MODE=" TRUSTED_NODES_LOCAL_FILE=none
adm 0 "3 12 0 0"
check_has "active, no mode, trusted nodes none: the setter, then trusted_nodes=default" "${UNSET} ${FIX}${DEFAULT}" "$OUT"
admeta NETWORK=mainnet ADMISSION_MODE=grace TRUSTED_NODES_FILE=/etc/telcoin/trusted-nodes.yaml
adm 0 "4 12 0 4294967295"
check_has "pending exit, grace with hubs recorded: only the admission setter" \
    "  [WARN] This node is Pending Exit on mainnet, but its admission mode is grace (from .node-meta); mainnet validators run Closed admission with their trusted hubs. ${FIX}" "$OUT"
# A host set up before trusted_nodes.yaml was pinned has no copy of it: the merge
# refuses until menu 13 puts the tag's files there.
admeta NETWORK=mainnet ADMISSION_MODE=open "TRUSTED_NODES_FILE="
rm -f "$CCD/trusted_nodes.yaml"
adm 0 "3 12 0 0"
check_has "active, open, the pinned trusted_nodes.yaml missing: menu 13 first, then the setter" "${OPEN} ${REFRESH}" "$OUT"
check_lacks "the pinned file missing: the library's own line is not printed" "is missing or not a regular file" "$OUT"
admeta NETWORK=mainnet ADMISSION_MODE=open TRUSTED_NODES_LOCAL_FILE=none "TRUSTED_NODES_FILE="
adm 0 "3 12 0 0"
check_has "active, open, trusted nodes none, the pinned file missing: menu 13, the setter, then default" \
    "${OPEN} ${REFRESH}${DEFAULT}" "$OUT"
pinned
printf '# another tag\n' >> "$CCD/bootstrap_servers.yaml"
admeta NETWORK=mainnet ADMISSION_MODE=open "TRUSTED_NODES_FILE="
adm 0 "3 12 0 0"
check_has "active, open, the pinned bootstrap_servers.yaml changed: menu 13 first, then the setter" "${OPEN} ${REFRESH}" "$OUT"
pinned
admeta NETWORK=mainnet
printf '%s\n' 'hostname: "v1"' 'peers:' '  mode: Closed' 'admission:' '  snapshot_max_age_secs: 300' '  mode: Grace   # by hand' 'trusted_nodes: {}' > "$NC"
adm 0 "1 0 0 0"
check_has "staked, no ADMISSION_MODE: network-config's admission.mode" \
    "  [WARN] This node is Staked on mainnet, but its admission mode is grace (from network-config); mainnet validators run Closed admission with their trusted hubs. ${FIX}" "$OUT"
printf '%s\n' 'hostname: "v1"' 'admission:' '  mode: "Closed"' > "$NC"
adm 0 "2 13 0 0"
check_has "pending activation, network-config Closed (quoted): ok" "  [OK]  Admission mode closed (from network-config), as mainnet validators run" "$OUT"
rm -f "$NC"
adm 0 "3 12 0 0"
check_has "active, no mode anywhere: runs Open" "${UNSET} ${FIX}" "$OUT"
check_has "active, no mode: never an issue" "issues=0" "$OUT"
adm 0 "5 12 0 20"
check "exited: silent" "issues=0" "$(silent)"
adm 0 "none"
check "no validator record: silent" "issues=0" "$(silent)"
adm 2 "unknown transport timeout"
check "stake status unreadable: silent" "issues=0" "$(silent)"
admeta NETWORK=testnet ADMISSION_MODE=open
adm 0 "3 12 0 0"
check "testnet: silent" "issues=0" "$(silent)"
admeta NETWORK=mainnet ADMISSION_MODE=open ADMISSION_MODE=closed
adm 0 "3 12 0 0"
check_has "ADMISSION_MODE twice: not judged" \
    "  [WARN] ADMISSION_MODE is set more than once in .node-meta, so the admission mode was not checked; remove the extra lines" "$OUT"
# The data dir unknown or unreadable: network-config cannot be read, so the
# mode is unknown, not unset.
admeta NETWORK=mainnet "DATA_DIR=$T/fx/elsewhere"
adm 0 "3 12 0 0"
check_has "DATA_DIR twice: not checked" "  ->  Admission mode: not checked (the node's data dir is not known; the disk section says why)" "$OUT"
check_lacks "DATA_DIR twice: no claim that it runs Open" "runs Open" "$OUT"
admeta NETWORK=mainnet
printf '%s\n' 'admission:' '  mode: Closed' > "$NC"
if [ "$(id -u)" = 0 ]; then
    skip "data dir not readable: not checked" "root reads every directory"
else
    chmod 0 "$ADD"
    adm 0 "3 12 0 0"
    chmod 0755 "$ADD"
    check_has "data dir not readable: not checked" "  ->  Admission mode: not checked (${NC} is not readable; run with sudo)" "$OUT"
    check_lacks "data dir not readable: no claim that it runs Open" "runs Open" "$OUT"
fi
rm -f "$NC"
check "the report runs the rule right after the epoch section" "report_epoch_committee check_admission_mainnet" \
    "$(grep -A1 -x 'report_epoch_committee' "$CN" | tr '\n' ' ' | sed 's/ $//')"
check_lacks "the admission rule never counts a health issue" "HEALTH_ISSUES" "$(sed -n '/^check_admission_mainnet() {/,/^}/p' "$CN")"
# cn_verdict and cn_json_object (#95): the exit status follows HEALTH_ISSUES,
# the catching-up verdict still names the issues, and the JSON object carries
# the verdict, the exit status and the refused network comparison.
verdict() {  # verdict -> OUT with the printed lines and exit=N
    OUT="$(cn_verdict 2>&1; printf '\nexit=%s' "$CN_EXIT")"
}
has() {  # has NEEDLE TEXT -> yes when the text holds the needle anywhere
    printf '%s\n' "$2" | grep -qF -- "$1" && echo yes || echo no
}
CATCHING_UP=false; EVM_LAG=""; CN_GATEWAY_ONLY=false; LOCAL_RPC_MODE=HEALTHY
HEALTH_ISSUES=0; verdict
check "verdict: no issue says all checks passed" yes "$(has "All checks passed" "$OUT")"
check "verdict: no issue exits 0" yes "$(has "exit=0" "$OUT")"
HEALTH_ISSUES=2; verdict
check "verdict: two issues are counted" yes "$(has "2 issue(s) found" "$OUT")"
check "verdict: issues exit 1" yes "$(has "exit=1" "$OUT")"
check "verdict: issues never say all checks passed" no "$(has "All checks passed" "$OUT")"
CATCHING_UP=true; HEALTH_ISSUES=1; verdict
check "verdict: catching up prints the catch-up line" yes "$(has "CATCHING UP" "$OUT")"
check "verdict: catching up still counts the issue" yes "$(has "1 issue(s) found" "$OUT")"
check "verdict: catching up with an issue exits 1" yes "$(has "exit=1" "$OUT")"
HEALTH_ISSUES=0; verdict
check "verdict: catching up with no issue exits 0" yes "$(has "exit=0" "$OUT")"
CATCHING_UP=false
HEALTH_ISSUES=2; NETWORK_WRONG_CHAIN=true; NET_CHAIN_DEC=2017; EXPECTED_CHAIN_ID=731
CN_SKIPPED_CHECKS=" bls cleartext, unit floor"; LOCAL_CHAIN_ID=0x2db
cn_verdict >/dev/null 2>&1
J="$(cn_json_object)"
check "json: verdict issues" yes "$(has '"verdict":"issues"' "$J")"
check "json: exit 1" yes "$(has '"exit":1' "$J")"
check "json: ok false" yes "$(has '"ok":false' "$J")"
check "json: wrong chain" yes "$(has '"network_wrong_chain":true' "$J")"
check "json: network chain id" yes "$(has '"network_chain_id":2017' "$J")"
check "json: local chain id decoded" yes "$(has '"local_chain_id":731' "$J")"
check "json: skipped checks array" yes "$(has '"skipped_checks":["bls cleartext","unit floor"]' "$J")"
check "json: unset value is null" yes "$(has '"evm_lag":null' "$J")"
if command -v python3 >/dev/null 2>&1; then
    check "json: parses" "ok" "$(printf '%s' "$J" | python3 -c 'import json,sys; json.load(sys.stdin); print("ok")' 2>/dev/null || echo bad)"
else
    skip "json: parses" "no python3 on this host"
fi
check "the wrong-chain path refuses with an error" 1 "$(sed -n '/^check_network_chain() {/,/^}/p' "$CN" | grep -c 'print_error')"
check "the skipped-comparison block counts an issue" 1 "$(sed -n '/^if \[\[ "\$NETWORK_PROBE_FAILED" == "true" || "\$NETWORK_WRONG_CHAIN" == "true" \]\]; then$/,/^fi$/p' "$CN" | grep -c '++HEALTH_ISSUES')"
check "the full check exits with CN_EXIT" 1 "$(grep -c '^exit "\$CN_EXIT"$' "$CN")"
finish
