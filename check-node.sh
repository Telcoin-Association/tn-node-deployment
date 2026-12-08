#!/usr/bin/env bash
# =============================================================================
# check-node.sh -- Telcoin Network Node Health Check
#
# Queries the Telcoin Network consensus RPC for ground truth and compares
# the local node state against it. Every node is checked the same way: the
# role is decided on-chain each epoch, so there is no validator/observer
# switch. Committee membership of the current epoch (on-chain, from the
# network RPC) decides whether absence from the consensus headers is an
# error. The network RPC is the public RPC of the network recorded in
# .node-meta. Falls back gracefully if the local RPC is unreachable -- the
# network's view of your node is still reported. Runs on Linux and macOS.
# Private alerts (setup-alerts.sh), when this host has them, are checked too:
# the timer, the last heartbeat and its pushes, the files' owners and modes.
#
# USAGE:
#   bash check-node.sh                              # check the installed node
#   bash check-node.sh --address 0xYOUR_ADDRESS     # include on-chain status
#   bash check-node.sh --authority-id <BASE58>      # id to use when tn_info is unavailable
#   bash check-node.sh --rpc <URL>                  # custom local RPC
#   bash check-node.sh --network-rpc <URL>          # custom network RPC
#   bash check-node.sh --no-network                 # skip network query
#   bash check-node.sh --service <name>             # custom service name
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/common.sh"

# common.sh enables `set -euo pipefail`. check-node.sh is a read-only
# diagnostic that MUST run to completion and print a full report even when
# individual probes fail -- it uses graceful-degradation patterns throughout
# (`... || echo ""`, and helpers that return non-zero to mean "not found").
# Leaving `-e` active repeatedly caused silent early exits where a helper
# returning non-zero inside a command substitution killed the script
# mid-report (e.g. read_prev_block_state before the state file exists). So we
# explicitly DISABLE -e here while keeping -u (unset-var detection) and
# pipefail. The summary at the end is the authoritative pass/fail; nothing
# else should abort the run.
set +e

readonly SCRIPT_VERSION="2.4.1"
readonly STALE_THRESHOLD_SECONDS=60
# WorkerConfigs system contract: numWorkers() is the number of workers every
# committee member must run.
readonly WORKER_CONFIGS="0xFee0FEe0fee0fEE0FEe0fee0FEE0fEe0feE0FEe0"
readonly NUM_WORKERS_SELECTOR="0x57eb3b30"
# EVM execution lag (network block - local block) above which the node is
# considered "catching up" rather than caught up. The execution-layer lag is
# the authoritative sync signal on Telcoin -- the consensus "tip" comparison
# only confirms the node sees the same tip, NOT that it has processed up to it,
# and eth_syncing returns false even mid-catch-up. See v1.1.43 changelog.
readonly EVM_SYNC_THRESHOLD=50

# Defaults that get overridden by auto-detection or explicit flags.
RPC_URL=""
SERVICE_NAME=""
VALIDATOR_ADDRESS=""
VALIDATOR_ADDRESS_SRC="--address"
AUTHORITY_ID=""
NETWORK_RPC=""
QUERY_NETWORK=true
RUN_AUDIT=false
# True on a host with a worker gateway (setup-gateway.sh) and no node: set by
# detect_node; the header says so once, and only the host sections (disk, memory,
# script release) and the worker-gateway section run.
CN_GATEWAY_ONLY=false

# The network this node belongs to, set by resolve_network: NODE_NETWORK is
# testnet, mainnet or devnet ("" when unknown), NETWORK_SRC says where that came
# from and EXPECTED_CHAIN_ID is its chain id ("" accepts any Telcoin chain id).
NODE_NETWORK=""
NETWORK_SRC=""
NETWORK_NOTE=""
EXPECTED_CHAIN_ID=""
# Also set by resolve_network: NETWORK_RPC_LABEL is the report header's network
# RPC line ("" with --no-network); NETWORK_SKIP_WHY says why the network RPC is
# not queried when QUERY_NETWORK is false.
NETWORK_RPC_LABEL=""
NETWORK_SKIP_WHY="--no-network"

# The node's own identity, set by resolve_identity: the authority id that
# consensus headers carry as author, and the execution address that committees
# list. The _SRC variables say where each value came from; AUTH_WHY says why
# tn_info gave no authority id; DISK_EXEC_ADDR is node-info.yaml's address.
AUTH_ID=""
AUTH_SRC=""
AUTH_WHY=""
EXEC_ADDR=""
EXEC_SRC=""
DISK_EXEC_ADDR=""

# Set by the epoch section (§5.5). IN_COMMITTEE is yes or no only when the
# committee was read on-chain through the network RPC; otherwise it stays
# unknown and COMMITTEE_WHY says why. LOCAL_NODE_MODE is the local tn_nodeMode
# answer (§4), empty when it could not be read.
EPOCH_E=""
IN_COMMITTEE="unknown"
COMMITTEE_WHY=""
LOCAL_NODE_MODE=""

# On-chain stake status, read once per run from the ConsensusRegistry through
# the network RPC by probe_onchain_validator_status. ONCHAIN_STAKE_LINE /
# ONCHAIN_STAKE_RC hold the raw node_stake_status result that §5.5 (activation
# epoch) and §7 render, so the status is decided and printed from one round trip.
ONCHAIN_STAKE_LINE=""
ONCHAIN_STAKE_RC=""

# Fill in what the flags left empty, from the installed node. RPC_URL comes from
# RPC_PORT in .node-meta (default DEFAULT_RPC_PORT) and is set only when --rpc
# did not set it. SERVICE_NAME comes from tn_resolve_service (the unified telcoin
# unit, or a legacy role-suffixed unit) unless --service set it; with no node
# installed it falls back to telcoin so the report still renders.
detect_node() {
    local rpc_port svc
    if [[ -z "$RPC_URL" ]]; then
        rpc_port="$(meta_get RPC_PORT 2>/dev/null || true)"
        [[ "$rpc_port" =~ ^[0-9]+$ ]] || rpc_port="$DEFAULT_RPC_PORT"
        RPC_URL="http://127.0.0.1:${rpc_port}"
    fi
    [[ -z "$SERVICE_NAME" ]] || return 0
    if svc="$(tn_resolve_service 2>/dev/null)" && [[ -n "$svc" ]]; then
        SERVICE_NAME="$svc"
    else
        SERVICE_NAME="telcoin"
        if declare -F tn_gateway_installed >/dev/null 2>&1 && tn_gateway_installed; then
            CN_GATEWAY_ONLY=true
        else
            print_warn "No Telcoin node detected on this server -- checking service '${SERVICE_NAME}'."
        fi
    fi
    return 0
}

# Read the on-chain stake status ONCE per run (node_stake_status in lib/common.sh,
# a single eth_call against the network RPC) and cache the result line for §5.5
# and §7: "<status> <activation_epoch> <is_retired> <exit_epoch>", "none" (no
# ConsensusNFT) or "unknown ..." (rc 1 bad address, rc 2 unreadable). No-op unless
# VALIDATOR_ADDRESS is set and the network RPC is usable (NETWORK_OK), so it is
# called after section 3 resolves NETWORK_OK.
probe_onchain_validator_status() {
    local line rc
    [[ -n "$VALIDATOR_ADDRESS" ]] || return 0
    [[ "$NETWORK_OK" == "true" ]] || return 0
    rc=0
    line="$(node_stake_status "$VALIDATOR_ADDRESS" "$NETWORK_RPC" 2>/dev/null)" || rc=$?
    ONCHAIN_STAKE_LINE="$line"
    ONCHAIN_STAKE_RC="$rc"
    return 0
}

# Render the cached probe result (§7). print_validator_onchain_status owns the
# status labels and the "Next step" text; given the current epoch it also tells
# an Exited validator whether unstake() is eligible now. An unreadable status is
# a warning only and never a health issue.
report_onchain_validator_status() {
    local reason cur_epoch
    print_step "Checking validator on-chain status..."
    print_info "Address:  ${VALIDATOR_ADDRESS}"
    print_info "Contract: ${CONSENSUS_REGISTRY}"
    echo ""
    cur_epoch="${EPOCH_E:-${NET_EPOCH:-}}"
    case "$ONCHAIN_STAKE_RC" in
        0) print_validator_onchain_status "$VALIDATOR_ADDRESS" "$ONCHAIN_STAKE_LINE" "" "$cur_epoch" || true ;;
        1) print_warn "Invalid validator address ${VALIDATOR_ADDRESS} -- skipping the on-chain check." ;;
        *)
            # "unknown <kind> <detail>"; an older library prints a bare "unknown".
            reason="${ONCHAIN_STAKE_LINE#unknown}"
            reason="${reason# }"
            print_warn "Could not read the on-chain stake status from ${NETWORK_RPC}${reason:+ (${reason})} -- validator-only checks are skipped this run."
            ;;
    esac
    return 0
}

# --json output: the report goes to stderr and one JSON object goes to stdout
# at the end. The helpers mirror prepare-stake.sh's ps_json_* set.

# cn_json_str -- one JSON string literal from "$1" (backslash, quote and the
# control characters escaped).
cn_json_str() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '"%s"' "$s"
}

# cn_jf KEY VALUE TYPE -- one "key":value field. TYPE s = string (empty is
# null), n = number (empty or not a number is null), b = boolean (the word
# true is true, anything else is false).
cn_jf() {
    local key="$1" val="$2" type="${3:-s}"
    printf '"%s":' "$key"
    case "$type" in
        n)
            if [[ "$val" =~ ^-?[0-9]+$ ]]; then printf '%s' "$val"; else printf 'null'; fi
            ;;
        b)
            if [[ "$val" == "true" ]]; then printf 'true'; else printf 'false'; fi
            ;;
        *)
            if [[ -n "$val" ]]; then cn_json_str "$val"; else printf 'null'; fi
            ;;
    esac
}

# cn_json_object -- the one JSON object a --json run prints on stdout. Block
# numbers and lags are strings (they can exceed a JSON number). Every field
# is present; a value the run did not reach is null.
cn_json_object() {
    local ok=false lc="${LOCAL_CHAIN_ID:-}"
    [[ "${CN_EXIT:-0}" -ne 0 ]] || ok=true
    [[ "$lc" != 0x* ]] || lc="$(hex_to_dec "$lc")"
    printf '{'
    cn_jf event done; printf ','
    cn_jf ok "$ok" b; printf ','
    cn_jf exit "${CN_EXIT:-0}" n; printf ','
    cn_jf verdict "${CN_VERDICT:-}"; printf ','
    cn_jf health_issues "${HEALTH_ISSUES:-0}" n; printf ','
    cn_jf script_version "${SCRIPT_VERSION:-}"; printf ','
    cn_jf network "${NODE_NETWORK:-}"; printf ','
    cn_jf expected_chain_id "${EXPECTED_CHAIN_ID:-}" n; printf ','
    cn_jf network_queried "${QUERY_NETWORK:-}" b; printf ','
    cn_jf network_rpc "${NETWORK_RPC:-}"; printf ','
    cn_jf network_chain_id "${NET_CHAIN_DEC:-}" n; printf ','
    cn_jf network_wrong_chain "${NETWORK_WRONG_CHAIN:-}" b; printf ','
    cn_jf network_probe_failed "${NETWORK_PROBE_FAILED:-}" b; printf ','
    cn_jf service "${SERVICE_NAME:-}"; printf ','
    cn_jf service_active "${CN_SERVICE_ACTIVE:-}" b; printf ','
    cn_jf restarts "${CN_RESTARTS:-}" n; printf ','
    cn_jf local_rpc "${RPC_URL:-}"; printf ','
    cn_jf local_rpc_mode "${LOCAL_RPC_MODE:-}"; printf ','
    cn_jf local_chain_id "$lc" n; printf ','
    cn_jf consensus_block "${LOC_BLOCK:-}"; printf ','
    cn_jf consensus_tip_age "${CN_TIP_AGE:-}" n; printf ','
    cn_jf consensus_tip_stale "${CN_TIP_STALE:-}" b; printf ','
    cn_jf evm_lag "${EVM_LAG:-}"; printf ','
    cn_jf catching_up "${CATCHING_UP:-}" b; printf ','
    cn_jf gateway_only "${CN_GATEWAY_ONLY:-}" b; printf ','
    cn_jf address "${VALIDATOR_ADDRESS:-}"; printf ','
    printf '"skipped_checks":['
    printf '%s' "${CN_SKIPPED_CHECKS:-}" | awk -v RS=',' '{ gsub(/^[ \t\n]+|[ \t\n]+$/, ""); if ($0 != "") { printf "%s\"%s\"", (n++ ? "," : ""), $0 } }'
    printf ']}\n'
}

# cn_json_on_exit -- with --json, a run that ends before the verdict (no node
# found, a refused probe) still prints the object: verdict "aborted" with the
# exit status the run ends with.
cn_json_on_exit() {
    local rc=$?
    [[ "${CN_JSON:-false}" == "true" ]] || return 0
    [[ -z "${CN_VERDICT:-}" ]] || return 0
    CN_EXIT="$rc"
    CN_VERDICT="aborted"
    cn_json_object >&3
    return 0
}

CN_JSON=false
while [[ $# -gt 0 ]]; do
    # A value-taking flag given last, or followed by another --flag, has no value.
    # Say so on stderr and stop before set -u turns the missing "$2" into an
    # "unbound variable" crash. Exit 0, like --help and every other way out.
    case "$1" in
        --rpc|--service|--address|--authority-id|--network-rpc)
            if [[ $# -lt 2 || "$2" == --* ]]; then
                echo "error: $1 needs a value (see $0 --help)" >&2
                exit 0
            fi
            ;;
    esac
    case "$1" in
        --validator|--observer)
            # Role flags are gone: the role is decided on-chain each epoch.
            echo "note: $1 is ignored; the role is decided on-chain each epoch" >&2
            shift ;;
        --rpc)          RPC_URL="$2";           shift 2 ;;
        --service)      SERVICE_NAME="$2";      shift 2 ;;
        --address)      VALIDATOR_ADDRESS="$2"; shift 2 ;;
        --authority-id) AUTHORITY_ID="$2";      shift 2 ;;
        --network-rpc)  NETWORK_RPC="$2";       shift 2 ;;
        --no-network)   QUERY_NETWORK=false;    shift ;;
        --audit)        RUN_AUDIT=true;         shift ;;
        --json)         CN_JSON=true;           shift ;;
        -h|--help)
            cat <<EOF

Usage: $0 [OPTIONS]

  (no flag)                Check the installed node (service and RPC port auto-detected)
  --rpc <URL>              Local RPC endpoint (default: http://127.0.0.1:<RPC_PORT from .node-meta, or ${DEFAULT_RPC_PORT}>)
  --network-rpc <URL>      Network RPC for ground truth (default: the public RPC of the network in
                           .node-meta: testnet ${TESTNET_RPC_URL}, devnet ${DEVNET_RPC_URL},
                           mainnet ${MAINNET_RPC_URL}; none when the network is unknown)
  --no-network             Skip the network RPC query (local-only mode)
  --audit                  Only audit this host's node security settings (systemd floor,
                           passphrase delivery, credential, unit) and exit 1 on any warning
  --json                   Print the report on stderr and one JSON object on stdout at the
                           end (not with --audit)
  --service <name>         systemd service name override
  --address <0x...>        Validator address for on-chain status check
  --authority-id <BASE58>  Authority ID to look for in the consensus headers when the local
                           node does not answer tn_info (the node's own answer wins)

EOF
            exit 0
            ;;
        *) print_warn "Unknown argument: $1"; shift ;;
    esac
done

# --json: keep the original stdout on fd 3 for the object and send the report
# to stderr. --audit has its own report and status, so --json is ignored there.
if [[ "$CN_JSON" == "true" ]]; then
    if [[ "$RUN_AUDIT" == "true" ]]; then
        echo "note: --json does not apply to --audit" >&2
        CN_JSON=false
    else
        exec 3>&1 1>&2
        trap cn_json_on_exit EXIT
    fi
fi

# Fill in the service name and local RPC URL from the installed node.
detect_node

# VALIDATOR_ADDRESS is recorded in .node-meta for ALL nodes (every node is
# provisioned validator-capable; the on-chain registry decides the role). Load
# it from meta unless --address already supplied one, so the on-chain status
# checks run automatically.
if [[ -z "$VALIDATOR_ADDRESS" ]]; then
    VALIDATOR_ADDRESS="$(meta_get VALIDATOR_ADDRESS 2>/dev/null || true)"
    VALIDATOR_ADDRESS_SRC=".node-meta"
fi

HEALTH_ISSUES=0
# EVM execution lag (network - local) and catch-up flag. Set in section 5,
# read by the summary in section 10. The execution lag -- not the consensus
# tip match -- is the real "am I synced" signal.
EVM_LAG=""
CATCHING_UP=false
# Set true if the §3 network RPC probe fails while --no-network was NOT passed.
# When this is true, §4 / §6 / §7 are silently skipped, so the §10 summary
# surfaces an explicit banner naming which sections did not run -- otherwise an
# operator sees a half-empty report and may misread it as "everything passed".
NETWORK_PROBE_FAILED=false
# Set true when the network RPC answers for a different chain than this node's
# network (§3). The comparison is refused the same way. The endpoint is wrong,
# not the node, but a report that could not compare the node with its network
# cannot call it healthy, so §10 counts it as an issue. NET_CHAIN_DEC is the
# chain id the endpoint reported.
NETWORK_WRONG_CHAIN=false
NET_CHAIN_DEC=""
# Values the --json object reports, set where each section computes them, and
# the verdict cn_verdict decides (CN_VERDICT: healthy, catching-up, issues;
# CN_EXIT: the exit status).
CN_SERVICE_ACTIVE=false
CN_RESTARTS=""
CN_TIP_AGE=""
CN_TIP_STALE=false
CN_VERDICT=""
CN_EXIT=0
# Where §6 found the consensus headers it checks: "network", "local node" (the
# network RPC was unavailable) or "" (§6 did not run).
PARTICIPATION_SRC=""

# =============================================================================
# HELPERS
# =============================================================================

# Detect this node's data directory from .node-meta so disk checks land on
# the actual chain-data mount, not just /var/lib/telcoin: DATA_DIR (meta_get)
# when it names an existing directory, else tn_resolve_data_dir's answer. When
# .node-meta sets DATA_DIR more than once there is no single data dir: nothing
# is printed and rc is 2 (the disk section reports it). Otherwise rc 0.
detect_data_dir() {
    local meta default data_dir="" rc=0
    meta="$(node_meta_path || true)"
    if [[ -n "$meta" ]] && [[ -f "$meta" ]]; then
        data_dir="$(meta_get DATA_DIR "$meta" 2>/dev/null)" || rc=$?
        [[ $rc -ne 2 ]] || return 2
        if [[ -n "$data_dir" ]] && [[ -d "$data_dir" ]]; then
            echo "$data_dir"
            return 0
        fi
    fi
    default="$(tn_resolve_data_dir 2>/dev/null)" || return 2
    echo "$default"
    return 0
}

# meta_flag KEY META -- an ENABLE_* value from .node-meta, false when absent. A key
# set more than once warns and reads as unknown, so neither copy is trusted.
meta_flag() {
    local v rc=0
    v="$(meta_get "$1" "$2" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_warn "$1 is set more than once in $2; not checked until the extra lines are removed" >&2
        printf 'unknown\n'
        return 0
    fi
    printf '%s\n' "${v:-false}"
}

# have_fns <name>... -- rc 0 when lib/common.sh defines every named function.
# The checks added in v1.2.0 call helpers from lib/common.sh 1.6.0; with an older
# library (check-node.sh updated, lib/ not) they are skipped instead of dying on
# "command not found". The report header warns once when the library is older.
have_fns() {
    local f
    for f in "$@"; do
        declare -F "$f" >/dev/null 2>&1 || return 1
    done
    return 0
}

# --audit: the host audit alone (tn_host_audit), its rc as the exit status.
if [[ "$RUN_AUDIT" == "true" ]]; then
    if have_fns tn_host_audit; then
        tn_host_audit
        exit $?
    fi
    echo "error: --audit needs a newer lib/common.sh (no tn_host_audit); run update-scripts.sh" >&2
    exit 2
fi

# lower <text> -- the text in lower case (bash 3.2 has no ${v,,}).
lower() {
    printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'
}

# Network name <-> chain id <-> public RPC, from the lib/common.sh constants.
# Testnet is matched first: an older library gives mainnet the testnet chain id.
network_chain_id() {
    case "$1" in
        testnet) printf '%s\n' "$TESTNET_CHAIN_ID" ;;
        mainnet) printf '%s\n' "$MAINNET_CHAIN_ID" ;;
        devnet)  printf '%s\n' "$DEVNET_CHAIN_ID" ;;
    esac
}
network_rpc_url() {
    case "$1" in
        testnet) printf '%s\n' "$TESTNET_RPC_URL" ;;
        mainnet) printf '%s\n' "$MAINNET_RPC_URL" ;;
        devnet)  printf '%s\n' "$DEVNET_RPC_URL" ;;
    esac
}
chain_network() {
    case "$1" in
        "$TESTNET_CHAIN_ID") printf 'testnet\n' ;;
        "$MAINNET_CHAIN_ID") printf 'mainnet\n' ;;
        "$DEVNET_CHAIN_ID")  printf 'devnet\n' ;;
    esac
}

# resolve_network -- decide which network this node is on and which RPC it is
# compared with. NETWORK in .node-meta decides. When it is missing or the file
# cannot be read (a run without sudo), a Telcoin chain id from the local RPC
# (LOCAL_CHAIN_ID, probed before the report starts) stands in for it. With
# neither, EXPECTED_CHAIN_ID stays empty and any Telcoin chain id is accepted.
# NETWORK_RPC keeps a --network-rpc value; otherwise it becomes the public RPC of
# that network. When the network is unknown and no --network-rpc was given there
# is no RPC to compare with (another network's would be the wrong yardstick):
# QUERY_NETWORK becomes false and NETWORK_SKIP_WHY says why.
resolve_network() {
    local meta net chain_dec
    meta="$(node_meta_path 2>/dev/null || true)"
    net=""
    if [[ -n "$meta" && -f "$meta" ]]; then
        if [[ -r "$meta" ]]; then
            net="$(meta_get NETWORK "$meta" 2>/dev/null || true)"
            [[ -n "$net" ]] || NETWORK_NOTE="no NETWORK in .node-meta"
        else
            NETWORK_NOTE=".node-meta not readable (run with sudo)"
        fi
    else
        NETWORK_NOTE="no .node-meta"
    fi
    case "$net" in
        testnet|mainnet|devnet)
            NODE_NETWORK="$net"
            NETWORK_SRC=".node-meta"
            ;;
        "") ;;
        *) NETWORK_NOTE="NETWORK=${net} in .node-meta is not testnet, mainnet or devnet" ;;
    esac
    if [[ -z "$NODE_NETWORK" && -n "$LOCAL_CHAIN_ID" ]]; then
        chain_dec="$(hex_to_dec "$LOCAL_CHAIN_ID")"
        NODE_NETWORK="$(chain_network "$chain_dec")"
        [[ -z "$NODE_NETWORK" ]] || NETWORK_SRC="the local chain id"
    fi
    EXPECTED_CHAIN_ID="$(network_chain_id "$NODE_NETWORK")"
    if [[ -n "$NETWORK_RPC" ]]; then
        NETWORK_RPC_LABEL="${NETWORK_RPC} (--network-rpc, for ${NODE_NETWORK:-an unknown network})"
    else
        NETWORK_RPC="$(network_rpc_url "$NODE_NETWORK")"
        NETWORK_RPC_LABEL="${NETWORK_RPC} (${NODE_NETWORK} public RPC)"
    fi
    if [[ "$QUERY_NETWORK" != "true" ]]; then
        NETWORK_RPC_LABEL=""
    elif [[ -z "$NETWORK_RPC" ]]; then
        QUERY_NETWORK=false
        NETWORK_SKIP_WHY="network unknown; give --network-rpc URL to compare"
        NETWORK_RPC_LABEL="none (${NETWORK_SKIP_WHY})"
    fi
    return 0
}

# resolve_identity -- the node's own identity, from tn_info on the local RPC:
# authority_id (consensus headers carry it as author, in the same base58 form)
# and execution_address (committees list it). --authority-id is the fallback
# when the local node does not answer; AUTH_WHY says why tn_info gave no id. The
# execution address falls back to node-info.yaml (DISK_EXEC_ADDR, read either
# way), then to VALIDATOR_ADDRESS. Earlier versions read primary_network_key
# from node-info.yaml, which is the libp2p key, not the authority id, so the
# header check never matched. Always returns 0.
resolve_identity() {
    local out rc v node_info
    if ! have_fns tn_rpc_call tn_json_field; then
        AUTH_WHY="tn_info not asked: lib/common.sh ${COMMON_VERSION:-unknown} is too old"
    elif [[ "$LOCAL_RPC_MODE" != "HEALTHY" && "$LOCAL_RPC_MODE" != "SLOW" ]]; then
        AUTH_WHY="tn_info not asked: the local RPC is ${LOCAL_RPC_MODE}"
    else
        rc=0
        out="$(tn_rpc_call "$RPC_URL" tn_info '[]' 8)" || rc=$?
        if [[ "$rc" -eq 0 ]]; then
            AUTH_WHY="tn_info has no authority_id"
            v="$(tn_json_field "$out" authority_id || true)"
            if [[ "$v" =~ ^[1-9A-HJ-NP-Za-km-z]{20,64}$ ]]; then
                AUTH_ID="$v"
                AUTH_SRC="tn_info on the local node"
            fi
            v="$(tn_json_field "$out" execution_address || true)"
            if [[ "$v" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
                EXEC_ADDR="$(lower "$v")"
                EXEC_SRC="tn_info"
            fi
        else
            AUTH_WHY="no tn_info answer: ${out}"
        fi
    fi
    if [[ -z "$AUTH_ID" && -n "$AUTHORITY_ID" ]]; then
        AUTH_ID="$AUTHORITY_ID"
        AUTH_SRC="--authority-id"
    fi
    if have_fns tn_node_info_field; then
        node_info="$(detect_data_dir)/node-info.yaml"
        v="$(tn_node_info_field "$node_info" execution_address 2>/dev/null || true)"
        [[ ! "$v" =~ ^0x[0-9a-fA-F]{40}$ ]] || DISK_EXEC_ADDR="$(lower "$v")"
    fi
    if [[ -z "$EXEC_ADDR" && -n "$DISK_EXEC_ADDR" ]]; then
        EXEC_ADDR="$DISK_EXEC_ADDR"
        EXEC_SRC="node-info.yaml"
    fi
    if [[ -z "$EXEC_ADDR" && "$VALIDATOR_ADDRESS" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
        EXEC_ADDR="$(lower "$VALIDATOR_ADDRESS")"
        EXEC_SRC="$VALIDATOR_ADDRESS_SRC"
    fi
    return 0
}

# report_address_mismatch -- warn when VALIDATOR_ADDRESS in .node-meta is not the
# node's own execution address (tn_info, else node-info.yaml on disk). The stake
# status in §5.5 and §7 is read for the .node-meta address; §6 judges the node by
# its own address. Runs right after resolve_identity, so it also fires with
# --no-network or the local RPC down. Silent for --address (the operator chose
# that address) and when either address is unknown.
report_address_mismatch() {
    local meta_addr
    [[ "$VALIDATOR_ADDRESS_SRC" == ".node-meta" ]] || return 0
    [[ "$VALIDATOR_ADDRESS" =~ ^0x[0-9a-fA-F]{40}$ ]] || return 0
    case "$EXEC_SRC" in
        tn_info|node-info.yaml) ;;
        *) return 0 ;;
    esac
    meta_addr="$(lower "$VALIDATOR_ADDRESS")"
    [[ "$meta_addr" != "$EXEC_ADDR" ]] || return 0
    print_warn "VALIDATOR_ADDRESS in .node-meta (${VALIDATOR_ADDRESS}) is not the node's execution address (${EXEC_ADDR}, from ${EXEC_SRC}); the on-chain status report is for the .node-meta address"
    if [[ "$EXEC_SRC" == "tn_info" && "$DISK_EXEC_ADDR" == "$meta_addr" ]]; then
        print_info "  node-info.yaml already has the .node-meta address, so restart the node (sudo systemctl restart ${SERVICE_NAME}) to run with it, as after prepare-stake.sh --rotate-address --no-restart."
    else
        print_info "  If you rotated the address with --no-restart, restart the node; otherwise set VALIDATOR_ADDRESS in .node-meta to ${EXEC_ADDR}."
    fi
    return 0
}

# fmt_secs <n> -- a non-negative duration as "5h 43m", "4m 10s" or "45s".
fmt_secs() {
    local s="${1:-0}" h m
    [[ "$s" =~ ^[0-9]+$ ]] || s=0
    s=$(( 10#$s ))
    h=$(( s / 3600 ))
    m=$(( (s % 3600) / 60 ))
    s=$(( s % 60 ))
    if (( h > 0 )); then
        echo "${h}h ${m}m"
    elif (( m > 0 )); then
        echo "${m}m ${s}s"
    else
        echo "${s}s"
    fi
}

# utc_time <unix-seconds> -- "YYYY-MM-DD HH:MM:SS UTC". GNU date takes -d @N;
# BSD and macOS date reject -d and take -r N instead.
utc_time() {
    date -u -d "@$1" '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null \
        || date -u -r "$1" '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null \
        || echo "?"
}

# df_line <path> -- "<total_kb> <used_kb> <avail_kb> <percent> <mount point>" for
# the filesystem holding <path>, parsed from POSIX `df -Pk` output, which GNU and
# BSD/macOS df both print. The capacity column is found by its % sign, so a
# filesystem name with spaces does not shift the columns. Nothing when df fails.
df_line() {
    df -Pk "$1" 2>/dev/null | awk '
        NR == 1 { next }
        {
            for (i = 5; i <= NF; i++)
                if ($i ~ /^[0-9]+%$/ && $(i-1) ~ /^[0-9]+$/ && $(i-2) ~ /^[0-9]+$/ && $(i-3) ~ /^[0-9]+$/) break
            if (i > NF) next
            m = $(i + 1)
            for (j = i + 2; j <= NF; j++) m = m " " $j
            p = $i; sub(/%$/, "", p)
            print $(i-3), $(i-2), $(i-1), p, m
            exit
        }'
}

# ws_upgrade_status <url> [curl options...] -- the status line a WebSocket
# upgrade request to <url> gets ("HTTP/1.1 101 Switching Protocols"), or an empty
# line when nothing answered. A successful upgrade keeps the connection open, so
# curl runs in the background, writing the response headers to a temp file
# (curl flushes each header line as it arrives); the loop reads the status line
# as soon as it is there (about 0.1 s for a 101), then stops curl. It gives up
# after about 1.5 s. The temp file goes in this run's temp directory, so an
# interrupted probe leaves nothing behind.
ws_upgrade_status() {
    local url="$1" tmp pid i line
    shift
    tmp="$(mktemp "${CN_TMP_DIR:-${TMPDIR:-/tmp}}/check-node.ws.XXXXXX" 2>/dev/null)" || { echo ""; return 0; }
    curl -s --http1.1 --max-time 8 "$@" \
        -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
        -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
        -D "$tmp" -o /dev/null "$url" >/dev/null 2>&1 &
    pid=$!
    i=0
    while (( i < 15 )); do
        line="$(head -n 1 "$tmp" 2>/dev/null)"
        [[ "$line" == *$'\r' ]] && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
        i=$(( i + 1 ))
    done
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    line="$(head -n 1 "$tmp" 2>/dev/null)"
    rm -f "$tmp"
    echo "${line%$'\r'}"
    return 0
}

# Probe local RPC and classify the mode.
# Echoes "<MODE> [<chain_id_hex>]" on stdout. MODE is one of HEALTHY | SLOW |
# DOWN | DISABLED; the chain_id is present only on HEALTHY (parsed from the
# eth_chainId result we already fetched), empty otherwise. Caller uses
# `read -r MODE CHAIN_ID <<< "$(probe_local_rpc ...)"` to split.
# The response body goes to RPC_BODY_TMP, a file in this run's temp directory
# (see check_node_cleanup), emptied first so a failed call never reads an old
# body. Without it (mktemp -d failed in TMPDIR and /tmp) the body is lost and the
# mode reads DISABLED, as the old fixed /tmp path did when /tmp was not writable.
probe_local_rpc() {
    local url="$1"
    local body
    local http_code
    [[ -z "${RPC_BODY_TMP:-}" ]] || : > "$RPC_BODY_TMP"
    # Use --connect-timeout separate from --max-time so we can distinguish
    # "refused" (down) from "took too long" (slow).
    body=$(curl -sS --connect-timeout 3 --max-time 6 \
        -o "${RPC_BODY_TMP:-/dev/null}" -w "%{http_code}" \
        -X POST -H 'Content-Type: application/json' \
        --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}' \
        "$url" 2>/dev/null)
    http_code="$body"
    local resp=""
    [[ -n "${RPC_BODY_TMP:-}" && -f "$RPC_BODY_TMP" ]] && resp=$(cat "$RPC_BODY_TMP" 2>/dev/null)

    case "$http_code" in
        "")          echo "DOWN" ;;          # curl failed entirely
        000)         echo "DOWN" ;;          # connection refused / timeout
        200)
            if grep -q '"result"' <<< "$resp"; then
                # Parse the chain ID hex out of "result":"0x...". Empty string
                # if anything goes wrong -- the caller treats absent chain ID
                # as "skip the sanity check".
                local chain_id
                chain_id=$(echo "$resp" | grep -oE '"result"[[:space:]]*:[[:space:]]*"[^"]*"' | \
                    sed -E 's/.*"([^"]*)"$/\1/')
                echo "HEALTHY ${chain_id}"
            elif grep -q '"-32601"' <<< "$resp"; then
                echo "DISABLED"
            else
                echo "DISABLED"
            fi
            ;;
        *)           echo "DOWN" ;;
    esac
}

# check_node_cleanup -- the EXIT trap: remove this run's temp directory
# (CN_TMP_DIR, made by mktemp -d), then run the EXIT trap that was set before
# ours (CN_PREV_EXIT_TRAP), if there was one. Only the trap calls it; the
# directive below tells the linter so.
# shellcheck disable=SC2329
check_node_cleanup() {
    [[ -z "${CN_TMP_DIR:-}" || ! -d "$CN_TMP_DIR" ]] || rm -rf "$CN_TMP_DIR"
    [[ -z "${CN_PREV_EXIT_TRAP:-}" ]] || eval "$CN_PREV_EXIT_TRAP"
}

# Call tn_latestConsensusHeader and parse out the fields we need.
# Sets shell variables when successful:
#   CH_BLOCK, CH_TS, CH_EPOCH, CH_AUTHORS (space-sep), CH_REPS (k=v pairs space-sep)
# Returns 0 on success, 1 on RPC failure, 2 on parse failure.
fetch_consensus_header() {
    local url="$1"
    local timeout="${2:-10}"
    local resp
    resp=$(curl -sS --connect-timeout 5 --max-time "$timeout" \
        -X POST -H 'Content-Type: application/json' \
        --data '{"jsonrpc":"2.0","method":"tn_latestConsensusHeader","params":[],"id":1}' \
        "$url" 2>/dev/null) || return 1

    [[ -z "$resp" ]] && return 1

    # Parse JSON with python3. Outputs shell variable assignments on stdout.
    # Errors go to stderr and are captured into CH_ERROR by the caller.
    # Response is passed via environment so the heredoc can be single-quoted
    # (no quote-escaping required inside the Python script).
    # The assignments are eval'd, and the answer comes from an RPC (any URL
    # --network-rpc names), so only plain integers and base58 ids get through:
    # a header field holding $(...) must never reach the shell.
    local parsed
    parsed=$(RESP="$resp" python3 <<'PYEOF' 2>&1
import os, json, re, sys
raw = os.environ.get('RESP', '')
try:
    d = json.loads(raw)
except Exception as e:
    sys.stderr.write('parse_error=' + str(e))
    sys.exit(2)
if isinstance(d, dict) and d.get('error'):
    err = d.get('error')
    msg = err.get('message', 'unknown') if isinstance(err, dict) else str(err)
    sys.stderr.write('rpc_error=' + str(msg)[:200])
    sys.exit(3)
B58 = re.compile(r'^[1-9A-HJ-NP-Za-km-z]{1,128}$')
def num(v):
    return v if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else 0
def is_id(v):
    return isinstance(v, str) and B58.match(v) is not None
def obj(v):
    return v if isinstance(v, dict) else {}
r = obj(d.get('result') if isinstance(d, dict) else None)
sd = obj(r.get('sub_dag'))
hdrs = [h for h in (sd.get('headers') or []) if isinstance(h, dict)]
# Nodes report sub_dag.reputation_scores {scores_per_authority, final_of_schedule};
# the singular reputation_score is kept as a fallback.
rs = obj(sd.get('reputation_scores') or sd.get('reputation_score'))
reps = obj(rs.get('scores_per_authority'))
block = num(r.get('number', 0))
ts = num(sd.get('commit_timestamp', 0))
epoch = num(hdrs[0].get('epoch', 0)) if hdrs else 0
authors = sorted({h.get('author') for h in hdrs if is_id(h.get('author'))})
# Highest execution block referenced by any header in this commit -- gives
# the network's view of the latest EVM block without a second RPC call.
exec_blocks = [num(obj(h.get('latest_execution_block')).get('number', 0)) for h in hdrs]
max_exec = max(exec_blocks) if exec_blocks else 0
print('CH_BLOCK=%d' % block)
print('CH_TS=%d' % ts)
print('CH_EPOCH=%d' % epoch)
print('CH_EXEC_BLOCK=%d' % max_exec)
print('CH_AUTHORS="' + ' '.join(authors) + '"')
print('CH_REPS="' + ' '.join('%s=%d' % (k, num(v)) for k, v in sorted(reps.items()) if is_id(k)) + '"')
PYEOF
)
    local rc=$?
    if [[ $rc -ne 0 ]]; then
        # parsed contains the error message; expose via global for caller
        CH_ERROR="$parsed"
        return 2
    fi
    eval "$parsed"
    return 0
}

# Render a human-readable "X ago" string from elapsed seconds.
fmt_age() {
    local s="$1"
    if (( s < 0 ));      then echo "in the future (${s}s -- clock skew?)"
    elif (( s < 60 ));   then echo "${s}s ago"
    elif (( s < 3600 )); then echo "$(( s / 60 ))m ago"
    else                       echo "$(( s / 3600 ))h ago"
    fi
}

# Convert a JSON-RPC hex string ("0x1234") to decimal. Echoes 0 on error.
hex_to_dec() {
    local h="${1:-0x0}"
    h="${h#0x}"
    [[ -z "$h" ]] && { echo 0; return; }
    [[ "$h" =~ ^[0-9a-fA-F]+$ ]] || { echo 0; return; }
    printf '%d\n' "0x${h}" 2>/dev/null || echo 0
}

# Call eth_blockNumber on the given RPC URL (local OR network). Echoes the
# decoded decimal block number on success, or empty string on failure.
# Caller uses exit code: 0 = ok (value echoed), 1 = failure (empty).
# Side-effect-free: returns the value via stdout so it works in command
# substitution (a side-effect via global would not propagate out of $( )).
fetch_exec_block() {
    local url="$1"
    local resp
    resp=$(curl -sS --connect-timeout 3 --max-time 6 \
        -X POST -H 'Content-Type: application/json' \
        --data '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
        "$url" 2>/dev/null) || { echo ""; return 1; }
    local hex
    hex=$(echo "$resp" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    r = d.get("result")
    print(r if isinstance(r, str) else "")
except Exception:
    print("")
' 2>/dev/null)
    if [[ -z "$hex" ]]; then
        echo ""
        return 1
    fi
    hex_to_dec "$hex"
    return 0
}

# fetch_node_mode <url> -- print the node's consensus role from tn_nodeMode:
# CvvActive (voting in the current committee), CvvInactive (in the committee but
# catching up) or Observer (following consensus, not in the committee). The role
# is decided on-chain each epoch, so this is the live answer, not a setting.
# The answer is kept in LOCAL_NODE_MODE for §5.5 and §6. Best-effort: a failed
# call, a JSON-RPC error (older binaries lack the method) or any other result
# prints nothing. Always returns 0.
fetch_node_mode() {
    local url="$1" resp mode re
    if have_fns tn_node_mode; then
        mode="$(tn_node_mode "$url" 2>/dev/null)" || return 0
    else
        re='"result"[[:space:]]*:[[:space:]]*"([A-Za-z]+)"'
        resp=$(curl -s --max-time 5 -X POST -H 'Content-Type: application/json' \
            --data '{"jsonrpc":"2.0","method":"tn_nodeMode","params":[],"id":1}' \
            "$url" 2>/dev/null) || return 0
        [[ "$resp" =~ $re ]] || return 0
        mode="${BASH_REMATCH[1]}"
    fi
    case "$mode" in
        CvvActive|CvvInactive|Observer) LOCAL_NODE_MODE="$mode" ;;
    esac
    case "$mode" in
        CvvActive)   print_info "Consensus role: CvvActive (voting in the current committee)" ;;
        CvvInactive) print_info "Consensus role: CvvInactive (in the committee, catching up)" ;;
        Observer)    print_info "Consensus role: Observer (following consensus; not in the current committee)" ;;
    esac
    return 0
}

# report_legacy_observer_flag -- warn when the node launch file (start wrapper, or
# network-gated: release history of --observer; no endpoint
# the unit of a legacy docker install) still passes --observer. v0.15.0-adiri
# ignores the flag, but later releases reject it, so the node would not start
# after a binary/image update. Warn-only: never touches HEALTH_ISSUES, and silent
# when there is no node or the launch file is missing or unreadable (e.g. run
# without sudo).
report_legacy_observer_flag() {
    local target svc file
    target="$(tn_node_launch_target 2>/dev/null)" || return 0
    read -r svc _ file <<<"$target"
    [[ -n "$file" && -r "$file" ]] || return 0
    tn_node_has_observer_flag "$file" || return 0
    # network-gated: warns about the retired --observer, which only installs of older script releases carry; names a testnet tag
    print_warn "Launch file ${file} still passes --observer; releases after v0.15.0-adiri reject it and the node will not start after an update."
    print_info "Fix: bash ${SCRIPT_DIR}/update-scripts.sh && sudo bash ${SCRIPT_DIR}/update-node.sh (strips the flag),"
    print_info "     or delete the --observer token from ${file} and restart ${svc}."
    return 0
}

# report_node_config -- what the node launch file and node-info.yaml say about
# this node: the docker image or binary the launch file runs, the bootstrap
# peers and state export flags when set, the P2P ports and the RPC endpoint
# advertised to the network. Info only; each line is left out when its source
# cannot be read (no node, a run without sudo, or an older lib/common.sh).
report_node_config() {
    local target file runner v keep node_info primary ports p n line adv
    file=""
    if have_fns tn_launch_runner tn_launch_flag_get \
        && target="$(tn_node_launch_target 2>/dev/null)"; then
        read -r _ _ file <<<"$target"
    fi
    if [[ -n "$file" && -r "$file" ]]; then
        if runner="$(tn_launch_runner "$file" 2>/dev/null)"; then
            case "$runner" in
                docker:*) print_info "Runs:             docker image ${runner#docker:}" ;;
                binary:*) print_info "Runs:             binary ${runner#binary:}" ;;
            esac
        fi
        if v="$(tn_launch_flag_get "$file" --bootstrap-peers 2>/dev/null)"; then
            (( ${#v} <= 80 )) || v="${v:0:77}..."
            print_info "Bootstrap peers:  ${v:-set (no value)}"
        fi
        if tn_launch_flag_get "$file" --enable-state-export >/dev/null 2>&1; then
            keep="$(tn_launch_flag_get "$file" --state-export-keep 2>/dev/null || true)"
            if [[ -n "$keep" ]]; then
                print_info "State export:     on, keeps the last ${keep} epochs"
            else
                print_info "State export:     on, keeps every epoch"
            fi
        fi
    fi
    node_info="$(detect_data_dir)/node-info.yaml"
    [[ -r "$node_info" ]] || return 0
    if have_fns tn_node_info_field tn_node_info_worker_ports; then
        primary="$(tn_node_info_field "$node_info" primary_port 2>/dev/null || true)"
        ports="$(tn_node_info_worker_ports "$node_info" 2>/dev/null || true)"
        line="${primary:+primary ${primary}}"
        n=0
        for p in $ports; do
            line="${line:+${line}, }worker ${n} ${p}"
            n=$(( n + 1 ))
        done
        [[ -z "$line" ]] || print_info "P2P ports (UDP):  ${line}"
    fi
    adv="$(advertised_rpc "$node_info")"
    print_info "Advertised RPC:   http=${adv%% *} ws=${adv#* }"
    return 0
}

# Cross-run state file for tracking whether the local execution block is
# actually advancing between checks. One file per host (check-node.state).
# Format: "<local_evm> <unix_ts> <consensus_height> <network_evm>". Trailing
# fields default to empty when absent (so an older two-field state file from
# v1.1.48 still reads cleanly). Write failures are tolerated.
state_file_path() {
    echo "${TMPDIR:-/tmp}/check-node.state"
}

read_prev_block_state() {
    local f
    f=$(state_file_path)
    # Always return 0 -- "no state file yet" is normal, not an error. (Returning
    # non-zero here previously tripped the inherited set -e and aborted the run.)
    if [[ -f "$f" ]]; then
        cat "$f" 2>/dev/null
    fi
    return 0
}

write_block_state() {
    local block="$1" ts="$2" cons_height="${3:-}" net_evm="${4:-}" f
    f=$(state_file_path)
    echo "${block} ${ts} ${cons_height} ${net_evm}" > "$f" 2>/dev/null || true
}

# Note: an earlier `fetch_local_sync_state` (eth_syncing) helper was removed
# in v1.1.47. On Telcoin, eth_syncing stays `false` during consensus-layer
# backfill, so it can't be trusted as a sync guarantee; and when it does
# report "syncing" it added no signal beyond what EVM_LAG already shows
# (and could spuriously flip the global CATCHING_UP flag with a small lag).
# The EVM-lag + block-advancement signals together cover the same question.

# Resolve the node's log file path. The setup scripts write the systemd unit
# with `StandardOutput=append:${LOG_DIR}/${SERVICE_NAME}.log`, where LOG_DIR
# defaults to /var/log/telcoin but is operator-configurable. Try the default
# first, then parse the unit. Echoes the path or empty string; always returns 0
# (so use the echo to drive control flow, not the exit code).
locate_node_log() {
    local default="/var/log/telcoin/${SERVICE_NAME}.log"
    if [[ -r "$default" ]]; then echo "$default"; return 0; fi
    local unit="/etc/systemd/system/${SERVICE_NAME}.service"
    if [[ -f "$unit" ]]; then
        local path
        path=$(grep -oE '^StandardOutput=append:[^[:space:]]+' "$unit" 2>/dev/null | head -1 | cut -d: -f2-)
        if [[ -n "$path" ]] && [[ -r "$path" ]]; then echo "$path"; return 0; fi
    fi
    echo ""
    return 0
}

# Read the most recent state-sync progress signal from the node log.
#
# State-sync emits a recurring warning every ~60s when the node is still
# catching up to the consensus tip:
#
#   level=warn target=state-sync message="could not catch up to consensus
#   target after retries, waiting for next gossip update"
#   epoch=N last_consensus_height=H target=T
#
# The `epoch=N` field is the *target's* epoch (it advances as the network
# advances) -- it is NOT a "missing pack" indicator, despite an earlier
# misreading. We deliberately do not surface it here; the height/target/age
# fields are the actionable data and they speak for themselves.
#
# On hit, sets SS_HEIGHT / SS_TARGET / SS_AGE_S and returns 0. Only fires
# when the most recent warning is within 120 seconds (two emit intervals +
# slack), so a node that has since caught up won't trigger.
read_sync_progress() {
    local log
    log=$(locate_node_log)
    [[ -z "$log" ]] && return 1
    local recent
    recent=$(tail -c 200000 "$log" 2>/dev/null | \
        grep -F "could not catch up to consensus target" | \
        tail -1)
    [[ -z "$recent" ]] && return 1
    SS_HEIGHT=$(echo "$recent" | grep -oE 'last_consensus_height=[0-9]+' | cut -d= -f2)
    SS_TARGET=$(echo "$recent" | grep -oE 'target=[0-9]+' | cut -d= -f2)
    [[ -z "$SS_HEIGHT" ]] && return 1
    local ts_iso
    ts_iso=$(echo "$recent" | grep -oE '^ts=[^ ]+' | cut -d= -f2)
    if [[ -n "$ts_iso" ]]; then
        local ts_epoch now
        ts_epoch=$(date -d "$ts_iso" +%s 2>/dev/null || echo 0)
        now=$(date +%s)
        SS_AGE_S=$(( now - ts_epoch ))
        (( SS_AGE_S > 120 )) && return 1
    else
        SS_AGE_S="?"
    fi
    return 0
}

# report_testnet_addons -- supplementary status for the opt-in add-ons (only on a
# testnet node). -e-safe: every probe is guarded.
report_testnet_addons() {
    local meta net
    meta="$(node_meta_path 2>/dev/null || true)"
    [[ -n "$meta" ]] || return 0
    net="$(meta_get NETWORK "$meta" 2>/dev/null || true)"
    [[ "$net" == "testnet" ]] || return 0

    echo ""
    print_step "Checking testnet add-ons..."

    # Centralized logging (Alloy) -- reuse the shared status helper if present.
    if declare -F obs_status >/dev/null 2>&1; then
        obs_status || true
    fi

    # Health-monitor endpoint.
    local hc
    hc="$(meta_flag ENABLE_HEALTHCHECK_MONITOR "$meta")"
    if [[ "$hc" == "true" ]]; then
        if curl -fsS "http://127.0.0.1:${TN_KUMA_PORT}" >/dev/null 2>&1; then
            print_ok "Health endpoint responds on 127.0.0.1:${TN_KUMA_PORT}"
        else
            print_warn "Health endpoint not responding on 127.0.0.1:${TN_KUMA_PORT} (node down, or flag not yet applied)"
        fi
    fi

    # WireGuard admin overlay.
    local vpn
    vpn="$(meta_flag ENABLE_VPN "$meta")"
    if [[ "$vpn" == "true" || "$vpn" == "pending" ]]; then
        if ip link show wg0 >/dev/null 2>&1; then
            if command -v wg >/dev/null 2>&1 && wg show wg0 2>/dev/null | grep -qE 'latest handshake'; then
                print_ok "VPN overlay wg0 up, hub handshake present"
            else
                print_warn "VPN overlay wg0 up but no hub handshake yet (overlay enrollment pending?)"
            fi
        else
            print_warn "VPN recorded as '${vpn}' in .node-meta but wg0 is not up -- run setup-vpn.sh"
        fi
    fi
}

# ymd_days YYYY-MM-DD -- print the day number (days since 1970-01-01) of a real
# calendar date from 1970 on; rc 1 for anything else. Pure bash: busybox and
# macOS date cannot parse a date, and the same text runs in every script that
# reads a MANIFEST date (tools/tests/release_scripts_test.sh checks the copies).
# The digits are listed one by one: in a UTF-8 locale [0-9] can match other
# digits, such as full-width ones, that bash arithmetic cannot read.
ymd_days() {
    local y m d n
    [[ "$1" =~ ^([0123456789]{4})-([0123456789]{2})-([0123456789]{2})$ ]] || return 1
    y=$((10#${BASH_REMATCH[1]}))
    m=$((10#${BASH_REMATCH[2]}))
    d=$((10#${BASH_REMATCH[3]}))
    n=31
    if [[ $m -eq 4 || $m -eq 6 || $m -eq 9 || $m -eq 11 ]]; then
        n=30
    elif [[ $m -eq 2 ]]; then
        n=28
        if (( y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) )); then n=29; fi
    fi
    if (( y < 1970 || m < 1 || m > 12 || d < 1 || d > n )); then return 1; fi
    # Days from the civil date (H. Hinnant's algorithm), the year starting in March.
    if (( m <= 2 )); then y=$((y - 1)); m=$((m + 9)); else m=$((m - 3)); fi
    printf '%s\n' "$(( (y / 400) * 146097 + (y % 400) * 365 + (y % 400) / 4 - (y % 400) / 100 \
        + (153 * m + 2) / 5 + d - 1 - 719468 ))"
}

# cn_days N -- "1 day" or "N days".
cn_days() {
    if [[ "$1" == "1" ]]; then echo "1 day"; else echo "$1 days"; fi
}

# cn_manifest_key FILE KEY -- the value of the first KEY= line in FILE, or "".
cn_manifest_key() {
    awk -F= -v k="$2" '$1 == k {sub(/^[^=]*=/, ""); print; exit}' "$1" 2>/dev/null
}

# report_scripts_release -- the signed script release these scripts came from,
# read from the MANIFEST record that update-scripts.sh and install.sh keep in
# the scripts directory: tag, serial, release date and age, and the expiry
# date. Reads the record only: no signature check and no network
# (update-scripts.sh --check does both). An expired release and a tree with no
# record are warnings, not health issues.
report_scripts_release() {
    local m="${SCRIPT_DIR}/MANIFEST" rel serial rdate expires today day age
    echo ""
    print_step "Checking the script release..."
    if [[ ! -f "$m" ]]; then
        print_warn "No signed release installed: ${SCRIPT_DIR} has no MANIFEST record."
        print_info "  Bring the scripts to the latest signed release: bash ${SCRIPT_DIR}/update-scripts.sh"
        return 0
    fi
    rel="$(cn_manifest_key "$m" release)"
    serial="$(cn_manifest_key "$m" serial)"
    rdate="$(cn_manifest_key "$m" date)"
    expires="$(cn_manifest_key "$m" expires)"
    if [[ ! "$rel" =~ ^scripts-v[0-9]+\.[0-9]+\.[0-9]+$ || ! "$serial" =~ ^[1-9][0-9]{0,8}$ ]]; then
        print_warn "The release record ${m} lacks a valid release= or serial= line."
        print_info "  Check it: bash ${SCRIPT_DIR}/update-scripts.sh --check"
        return 0
    fi
    today="$(ymd_days "$(date -u +%Y-%m-%d)")" || today=""
    if [[ -n "$today" ]] && day="$(ymd_days "$rdate")"; then
        age=$((today - day))
        if (( age < 0 )); then
            age="dated ahead of this host's clock"
        elif (( age == 0 )); then
            age="today"
        else
            age="$(cn_days "$age") ago"
        fi
        print_info "Scripts release: ${rel} (serial ${serial}), released ${rdate}, ${age}"
    else
        print_info "Scripts release: ${rel} (serial ${serial}), release date not recorded"
    fi
    if [[ -z "$expires" ]]; then
        print_info "  The release carries no expiry date."
    elif [[ -z "$today" ]] || ! day="$(ymd_days "$expires")"; then
        print_warn "The release record has an unreadable expiry date: expires=${expires}"
    elif (( day > today )); then
        print_ok "Scripts release expires ${expires} (in $(cn_days $((day - today))))"
    else
        if (( day == today )); then
            age="today"
        else
            age="$(cn_days $((today - day))) ago"
        fi
        print_warn "Scripts release ${rel} expired ${age} (on ${expires}): a newer signed release is overdue."
        print_info "  Check for it: bash ${SCRIPT_DIR}/update-scripts.sh --check"
    fi
}

# read_advertised_rpc <node-info.yaml> -- echo "<http> <ws>": the worker RPC
# endpoint advertised in node-info.yaml (p2p_info -> worker 0 -> rpc -> http/ws),
# "none" for a field that is absent or null. Plain awk text parsing (no
# python3/PyYAML needed). Handles both on-disk shapes:
# the current `workers:` list (first entry = worker 0) and the legacy single
# `worker:` mapping; primary.rpc is never read. Always returns 0 ("none none"
# when the file is missing or unparsable).
read_advertised_rpc() {
    local node_info="$1" parsed="" http="none" ws="none"
    if [[ -r "$node_info" ]]; then
        parsed=$(awk -v q="'" '
            function ind(s) { match(s, /^ */); return RLENGTH }
            function val(s,   c) {
                sub(/^[^:]*:[ \t]*/, "", s); sub(/[ \t]+#.*$/, "", s); sub(/[ \t]+$/, "", s)
                c = substr(s, 1, 1)
                if ((c == "\"" || c == q) && length(s) >= 2 && substr(s, length(s), 1) == c)
                    s = substr(s, 2, length(s) - 2)
                if (s == "~" || s == "null" || s == "Null" || s == "NULL") s = ""
                return s
            }
            BEGIN { st = 0; items = 0; h = ""; w = "" }
            {
                sub(/\r$/, "")
                if ($0 ~ /^[ \t]*(#|$)/) next
                i = ind($0); s = substr($0, i + 1)
                if (st == 0) { if (i == 0 && s ~ /^p2p_info:/) st = 1; next }
                if (st == 1) {
                    if (i == 0) exit
                    if (s ~ /^workers?:/) { wi = i; st = 2 }
                    next
                }
                # Inside worker(s): stop at the next sibling of worker(s)/p2p_info.
                if (i < wi || (i == wi && s !~ /^- /)) exit
                if (s ~ /^- /) {                    # sequence item = one worker
                    if (++items > 1) exit           # worker 0 only
                    s = substr(s, 3); i += 2
                    while (substr(s, 1, 1) == " ") { s = substr(s, 2); i++ }
                }
                if (st == 3 && i <= ri) st = 2      # left the rpc: mapping
                if (st == 3) {
                    if (s ~ /^http:/) h = val(s)
                    else if (s ~ /^ws:/) w = val(s)
                    next
                }
                if (s ~ /^rpc:/) {
                    ri = i; v = val(s)
                    if (v == "") { st = 3; next }
                    if (v ~ /^[{]/) {               # flow style {http: X, ws: Y}
                        gsub(/^[{][ \t]*|[ \t]*[}]$/, "", v)
                        n = split(v, kv, /,[ \t]*/)
                        for (k = 1; k <= n; k++) {
                            if (kv[k] ~ /^http:/) h = val(kv[k])
                            else if (kv[k] ~ /^ws:/) w = val(kv[k])
                        }
                    }
                }
            }
            END { print (h == "" ? "none" : h) " " (w == "" ? "none" : w) }
        ' "$node_info" 2>/dev/null || true)
    fi
    [[ -n "$parsed" ]] && read -r http ws <<<"$parsed"
    echo "${http:-none} ${ws:-none}"
    return 0
}

# advertised_rpc <node-info.yaml> -- "<http> <ws>" that worker 0 advertises,
# "none" for a field that is not set. Uses tn_node_info_rpc from lib/common.sh;
# read_advertised_rpc above stays as the fallback for an older library and for
# a flow-style rpc map, which the library reader does not parse.
advertised_rpc() {
    local out
    if have_fns tn_node_info_rpc && out="$(tn_node_info_rpc "$1" 2>/dev/null)" && [[ -n "$out" ]]; then
        echo "$out"
        return 0
    fi
    read_advertised_rpc "$1"
}

# rpc_block_check <caddyfile> -- is the Caddy tn-rpc block older than block v2
# (case-insensitive WebSocket match, 2 MB request cap, browser page)? Sets
# RPC_BLOCK_STALE to true, false or "" (unknown) and RPC_BLOCK_OLD_TOOL to true
# when install-caddy.sh is too old to write block v2. install-caddy.sh decides
# first (rpc-status JSON, "block_stale"), so the rule lives in one place. When
# that script is missing, fails, reports a different Caddyfile or predates the
# key, the block itself is searched for the "tn-rpc block v2" stamp that
# install-caddy.sh 1.4.0 and later write.
RPC_BLOCK_STALE=""
RPC_BLOCK_OLD_TOOL=false
rpc_block_check() {
    local caddyfile="$1" tool="${SCRIPT_DIR}/install-caddy.sh" json=""
    RPC_BLOCK_STALE=""
    RPC_BLOCK_OLD_TOOL=false
    if [[ -r "$tool" ]]; then
        if command -v timeout >/dev/null 2>&1; then
            json="$(timeout 20 bash "$tool" --json --phase=rpc-status 2>/dev/null | tail -n 1)"
        else
            json="$(bash "$tool" --json --phase=rpc-status 2>/dev/null | tail -n 1)"
        fi
    fi
    json="${json// /}"
    case "$json" in
        *'"enabled":true'*'"block_stale":true'*|*'"block_stale":true'*'"enabled":true'*)
            RPC_BLOCK_STALE=true; return 0 ;;
        *'"enabled":true'*'"block_stale":false'*|*'"block_stale":false'*'"enabled":true'*)
            RPC_BLOCK_STALE=false; return 0 ;;
        *'"enabled":true'*)
            RPC_BLOCK_OLD_TOOL=true ;;
    esac
    [[ -r "$caddyfile" ]] || return 0
    if awk -v b="# >>> tn-rpc >>>" -v e="# <<< tn-rpc <<<" '
        $0 == b { inb = 1; next }
        $0 == e { inb = 0; next }
        inb && index($0, "tn-rpc block v2") { found = 1 }
        END { exit !found }' "$caddyfile" 2>/dev/null; then
        RPC_BLOCK_STALE=false
    else
        RPC_BLOCK_STALE=true
    fi
    return 0
}

# risky_api_modules <launch-file> <flag> -- print the namespaces among debug,
# trace and admin that <flag> (--http.api or --ws.api) enables on the node
# command, comma-separated; rc 1 when there are none or the flag is absent.
# `all` is not one of them: the node (v0.15.0 `node --help`) reads it as eth,
# net, web3 and rpc, and reads a list starting with `all` as plain `all`, so a
# module named after it is not enabled.
risky_api_modules() {
    local v m out=""
    v="$(tn_launch_flag_get "$1" "$2" 2>/dev/null)" || return 1
    v="$(lower "$v" | tr ' ' ',')"
    [[ "${v%%,*}" != "all" ]] || return 1
    v=",${v},"
    for m in debug trace admin; do
        case "$v" in
            *",${m},"*) out="${out:+${out}, }${m}" ;;
        esac
    done
    [[ -n "$out" ]] || return 1
    echo "$out"
}

# report_public_rpc_gateway <domain> -- the public RPC of a node whose
# advertisement belongs to a worker gateway (RPC_ADVERTISED_VIA=gateway in
# .node-meta): the gateway serves https://<domain>/ from its own host, so there is
# no Caddy site or wss route here to probe. Compares worker 0 in node-info.yaml
# with https://<domain>/ and no ws URL, then asks GET https://<domain>/health from
# this host with the options of install-caddy.sh's caddy_gateway_url_check, so
# both scripts judge the gateway's name alike. A name that does not resolve and is
# this node's default (tn_rpc_default_host of its BLS key) waits for the A record
# the Telcoin Association creates. Warn-only, like report_public_rpc.
report_public_rpc_gateway() {
    local domain="$1" node_info adv_http adv_ws want_http adv_ok=true
    local url code crc got ni_key def=""
    print_step "Checking public RPC..."
    node_info="$(detect_data_dir)/node-info.yaml"
    read -r adv_http adv_ws <<<"$(advertised_rpc "$node_info")"
    if [[ -z "$domain" ]]; then
        print_info "public RPC: advertised by the worker gateway (RPC_ADVERTISED_VIA=gateway; no Caddy site on this host), but .node-meta has no PUBLIC_RPC_DOMAIN, so the gateway's name was not probed"
        print_info "advertised: http=${adv_http} ws=${adv_ws}"
        return 0
    fi
    print_info "public RPC: https://${domain}/ (the worker gateway's, RPC_ADVERTISED_VIA=gateway; no Caddy site on this host)"
    if [[ -f "$node_info" ]]; then
        print_info "advertised: http=${adv_http} ws=${adv_ws}"
    else
        print_info "advertised: http=${adv_http} ws=${adv_ws} (${node_info} not found)"
    fi
    want_http="https://${domain}/"
    if [[ "$adv_http" != "$want_http" || "$adv_ws" != "none" ]]; then
        adv_ok=false
        print_warn "public RPC: WARN -- node-info.yaml advertises http=${adv_http} ws=${adv_ws}; behind the worker gateway it should advertise ${want_http} and no ws URL"
        print_info "fix: sudo bash ${SCRIPT_DIR}/install-caddy.sh --phase=rpc-advertise --rpc-domain ${domain}"
    fi

    url="https://${domain}/health"
    crc=0
    code="$(curl -q -sS -o /dev/null -w '%{http_code}' --proto '=https' --max-redirs 0 \
        --connect-timeout 3 --max-time 5 "$url" 2>/dev/null)" || crc=$?
    if [[ "$crc" -eq 0 && "$code" == "200" ]]; then
        if [[ "$adv_ok" == "true" ]]; then
            print_ok "public RPC: OK (GET ${url} answered 200)"
        else
            print_info "GET ${url} answered 200"
        fi
        return 0
    fi
    if [[ "$crc" -eq 6 ]]; then
        if have_fns tn_rpc_default_host tn_node_info_field \
            && ni_key="$(tn_node_info_field "$node_info" bls_public_key 2>/dev/null)"; then
            def="$(tn_rpc_default_host "$ni_key" 2>/dev/null)" || def=""
        fi
        if [[ -n "$def" && "$(lower "$domain")" == "$def" ]]; then
            print_warn "public RPC: WARN -- ${domain} does not resolve from this host. It is this node's default name, and its A record is created by the Telcoin Association (TAO)."
            print_info "send ${domain} and the static public IP of your worker gateway host to the TAO, which creates the A record; then run the gateway with --domain ${domain} (OPERATOR.md 4.15)"
            print_info "or use a name of your own: create its A record for the worker gateway's static IP, then run: sudo bash ${SCRIPT_DIR}/install-caddy.sh --phase=rpc-advertise --rpc-domain <name>"
        else
            print_warn "public RPC: WARN -- ${domain} does not resolve from this host"
            print_info "fix: point the A record of ${domain} at your worker gateway's static IP"
        fi
        return 0
    fi
    case "$crc" in
        0)  got="HTTP ${code:-000}" ;;
        7)  got="the connection was refused" ;;
        28) got="no answer within 5 s" ;;
        35|51|53|54|58|59|60|64|66|77|80|82|83|90|91)
            got="a TLS or certificate error (curl exit ${crc}): the certificate must be valid for ${domain}" ;;
        *)  got="curl exit ${crc}" ;;
    esac
    print_warn "public RPC: WARN -- GET ${url} got ${got} instead of 200"
    print_info "fix: on the worker gateway host, run: bash setup-gateway.sh --status"
    return 0
}

# report_public_rpc -- status of the operator's public RPC endpoint (Caddy vhost
# "tn-rpc" written by install-caddy.sh, hostname persisted by setup-node.sh as
# PUBLIC_RPC_DOMAIN in .node-meta). Probes https + wss through Caddy on loopback
# (--resolve, real certificate) and compares worker.rpc in node-info.yaml with the
# served hostname. An advertisement that belongs to a worker gateway
# (RPC_ADVERTISED_VIA=gateway) is checked by report_public_rpc_gateway instead.
# Warn-only: never touches HEALTH_ISSUES and every probe is guarded, so it cannot
# change the exit code or abort the report.
report_public_rpc() {
    local caddyfile="${TN_ROOT_PREFIX:-}/etc/caddy/Caddyfile"
    local rpc_begin="# >>> tn-rpc >>>" rpc_end="# <<< tn-rpc <<<"
    local meta domain="" caddy_domain="" have_block=false src=""
    meta="$(node_meta_path 2>/dev/null || true)"
    # .node-meta is root-owned 0600: without sudo it exists but cannot be read, so
    # an empty PUBLIC_RPC_DOMAIN would be a false "private node". Say so instead.
    if [[ -n "$meta" && -f "$meta" && ! -r "$meta" ]]; then
        print_info "public RPC: unknown (.node-meta not readable — run with sudo)"
        return 0
    fi
    domain="$(meta_get PUBLIC_RPC_DOMAIN "$meta" 2>/dev/null || true)"
    if [[ "$(meta_get RPC_ADVERTISED_VIA "$meta" 2>/dev/null || true)" == "gateway" ]]; then
        report_public_rpc_gateway "$domain"
        return 0
    fi
    if [[ -f "$caddyfile" ]] && grep -qF "$rpc_begin" "$caddyfile" 2>/dev/null; then
        have_block=true
        # Site address = first "<host> {" line inside the fenced block (same rule
        # as install-caddy.sh do_rpc_status).
        caddy_domain=$(awk -v b="$rpc_begin" -v e="$rpc_end" '
            $0 == b { inb = 1; next }
            $0 == e { inb = 0; next }
            inb && /^[A-Za-z0-9].*[{][ \t]*$/ { sub(/[ \t]*[{].*$/, ""); gsub(/ /, ""); print; exit }
        ' "$caddyfile" 2>/dev/null || true)
    fi

    if [[ -z "$domain" && "$have_block" != "true" ]]; then
        print_info "public RPC: not configured (private node)"
        return 0
    fi

    print_step "Checking public RPC..."
    local fix_cmd="sudo bash ${SCRIPT_DIR}/install-caddy.sh --phase=rpc-enable --rpc-domain"
    if [[ -n "$domain" ]]; then
        src=".node-meta"
    else
        domain="$caddy_domain"; src="Caddyfile tn-rpc block; PUBLIC_RPC_DOMAIN not set in .node-meta"
    fi
    if [[ -z "$domain" ]]; then
        print_warn "public RPC: WARN -- tn-rpc block in ${caddyfile} has no parsable site address"
        print_info "fix: ${fix_cmd} <your-rpc-hostname>"
        return 0
    fi
    print_info "public RPC: ${domain} (from ${src})"

    local issues=""
    if [[ "$have_block" != "true" ]]; then
        issues="${issues}; no tn-rpc vhost in ${caddyfile}"
    elif [[ -n "$caddy_domain" && "$caddy_domain" != "$domain" ]]; then
        issues="${issues}; Caddyfile tn-rpc vhost serves ${caddy_domain}, not ${domain}"
    fi

    # Caddy service.
    local caddy_state="not installed"
    if command -v caddy >/dev/null 2>&1; then
        if systemctl is-active --quiet caddy 2>/dev/null; then caddy_state="active"; else caddy_state="inactive"; fi
    fi
    print_info "caddy: ${caddy_state}"
    [[ "$caddy_state" == "active" ]] || issues="${issues}; caddy ${caddy_state}"

    # HTTPS JSON-RPC through Caddy on loopback, real certificate (no -k).
    local body="" https_ok=false
    body=$(curl -s --max-time 8 --resolve "${domain}:443:127.0.0.1" \
        -X POST -H 'Content-Type: application/json' \
        --data '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
        "https://${domain}/" 2>/dev/null || true)
    [[ "$body" == *'"result"'* ]] && https_ok=true
    if [[ "$https_ok" == "true" ]]; then
        print_info "https: ok"
    else
        print_info "https: FAIL"
        issues="${issues}; https probe failed"
    fi

    # RFC-6455 WebSocket handshake through Caddy, judged by the status line (a
    # successful upgrade leaves the connection open; ws_upgrade_status stops curl
    # as soon as the line arrives).
    local ws_status="" wss_ok=false
    ws_status="$(ws_upgrade_status "https://${domain}/" --resolve "${domain}:443:127.0.0.1")"
    [[ "$ws_status" =~ ^HTTP/[0-9.]+\ 101 ]] && wss_ok=true
    if [[ "$wss_ok" == "true" ]]; then
        print_info "wss: ok (101)"
    else
        print_info "wss: FAIL (${ws_status:-no response})"
        issues="${issues}; wss handshake failed"
    fi

    # reth WebSocket listener behind the wss route.
    local ws_port ws_listen="unknown (ss not found)"
    ws_port="$(meta_get WS_PORT "$meta" 2>/dev/null || true)"
    [[ "$ws_port" =~ ^[0-9]+$ ]] || ws_port=8546
    if command -v ss >/dev/null 2>&1; then
        if ss -ltn 2>/dev/null | awk -v p=":${ws_port}" '
            NR > 1 && length($4) >= length(p) && substr($4, length($4) - length(p) + 1) == p { f = 1 }
            END { exit !f }'; then
            ws_listen="listening"
        else
            ws_listen="not listening"
            issues="${issues}; WS port ${ws_port} not listening (node started without --ws?)"
        fi
    fi
    print_info "ws port: ${ws_port} ${ws_listen}"

    # On-network advertisement (worker.rpc in node-info.yaml).
    local node_info adv adv_http adv_ws want_http want_ws
    node_info="$(detect_data_dir)/node-info.yaml"
    adv="$(advertised_rpc "$node_info")"
    read -r adv_http adv_ws <<<"$adv"
    want_http="https://${domain}/"; want_ws="wss://${domain}/"
    if [[ -f "$node_info" ]]; then
        print_info "advertised: http=${adv_http} ws=${adv_ws}"
    else
        print_info "advertised: http=${adv_http} ws=${adv_ws} (${node_info} not found)"
    fi
    [[ "$adv_http" == "$want_http" ]] || issues="${issues}; advertised http=${adv_http}, want ${want_http}"
    [[ "$adv_ws" == "$want_ws" ]]     || issues="${issues}; advertised ws=${adv_ws}, want ${want_ws}"

    # Verdict: OK needs https + wss + both advertised URLs matching; the other
    # findings above are listed to explain a WARN.
    if [[ "$https_ok" == "true" && "$wss_ok" == "true" \
          && "$adv_http" == "$want_http" && "$adv_ws" == "$want_ws" ]]; then
        print_ok "public RPC: OK"
    else
        print_warn "public RPC: WARN -- ${issues#; }"
        print_info "fix: ${fix_cmd} ${domain}"
    fi

    # Caddy block written before block v2: running rpc-enable again with the same
    # hostname rewrites it, which needs install-caddy.sh 1.4.0 or later.
    if [[ "$have_block" == "true" ]]; then
        rpc_block_check "$caddyfile"
        if [[ "$RPC_BLOCK_STALE" == "true" ]]; then
            print_warn "public RPC: the Caddy tn-rpc block predates block v2 (WebSocket upgrades from proxies that send 'Connection: upgrade' get 405; no 2 MB request cap)"
            if [[ "$RPC_BLOCK_OLD_TOOL" == "true" ]]; then
                print_info "refresh: bash ${SCRIPT_DIR}/update-scripts.sh, then ${fix_cmd} ${domain}"
            else
                print_info "refresh: ${fix_cmd} ${domain} (same hostname; rewrites the block and reloads Caddy)"
            fi
        fi
    fi

    # Namespaces a public endpoint should not serve: Caddy forwards every method
    # the node serves on --http / --ws to anyone who reaches the hostname.
    local target svc file flag mods
    if have_fns tn_launch_flag_get && target="$(tn_node_launch_target 2>/dev/null)"; then
        read -r svc _ file <<<"$target"
        if [[ -n "$file" && -r "$file" ]]; then
            for flag in --http.api --ws.api; do
                mods="$(risky_api_modules "$file" "$flag")" || continue
                print_warn "public RPC: ${flag} on the node command names ${mods}; Caddy serves those methods to anyone who reaches ${domain}"
                print_info "fix: remove ${mods} from ${flag} in ${file}, then restart ${svc}"
            done
        fi
    fi
    return 0
}

# check_network_chain -- read the network RPC's own eth_chainId (§3). When it is
# not the chain this node's network uses, the endpoint is the wrong yardstick
# (today https://rpc.telcoin.network, the planned mainnet RPC, still serves the
# testnet, chain 2017): refuse the comparison with an error, set
# NETWORK_WRONG_CHAIN and let §3 skip it instead of blaming the node. §10 counts
# the comparison that did not run as an issue. Says nothing when the chain id
# cannot be read; the consensus probe that follows reports an endpoint that is
# down.
check_network_chain() {
    local out rc hex net
    [[ -n "$EXPECTED_CHAIN_ID" ]] || return 0
    have_fns tn_rpc_call tn_json_field || return 0
    rc=0
    out="$(tn_rpc_call "$NETWORK_RPC" eth_chainId '[]' 10)" || rc=$?
    [[ "$rc" -eq 0 ]] || return 0
    hex="$(tn_json_field "$out" result)" || return 0
    NET_CHAIN_DEC="$(hex_to_dec "$hex")"
    if [[ ! "$NET_CHAIN_DEC" =~ ^[1-9][0-9]*$ ]]; then
        NET_CHAIN_DEC=""
        return 0
    fi
    [[ "$NET_CHAIN_DEC" != "$EXPECTED_CHAIN_ID" ]] || return 0
    NETWORK_WRONG_CHAIN=true
    net="$(chain_network "$NET_CHAIN_DEC")"
    print_error "${NETWORK_RPC} serves chain ${NET_CHAIN_DEC}${net:+ (${net})}, not chain ${EXPECTED_CHAIN_ID} (${NODE_NETWORK}) -- the network comparison is refused"
    print_info "Pass --network-rpc <URL> with an RPC for chain ${EXPECTED_CHAIN_ID} to compare this node with its network, or --no-network for a local-only check."
    return 0
}

# stake_label <status> -- a short name for a node_stake_status first field.
stake_label() {
    case "$1" in
        none) echo "no validator record" ;;
        0) echo "Undefined" ;;
        1) echo "Staked" ;;
        2) echo "Pending Activation" ;;
        3) echo "Active" ;;
        4) echo "Pending Exit" ;;
        5) echo "Exited" ;;
        6) echo "Retired" ;;
        *) echo "status $1" ;;
    esac
}

# epochs_away <n> -- "next epoch" for 1, "in N epochs" above that, "reached" at 0 or below.
epochs_away() {
    if (( $1 <= 0 )); then
        echo "reached"
    elif (( $1 == 1 )); then
        echo "next epoch"
    else
        echo "in $1 epochs"
    fi
}

# probe_worker_rpcs <count> -- probe the JSON-RPC of workers 1 .. count-1 with
# eth_chainId, and their WebSocket ports with an upgrade request. Worker N
# serves HTTP on the node's RPC port minus 200*N and WebSocket on its WS port
# plus 400*N. WebSocket ports are probed only when worker 0 answers an upgrade,
# so a node started without --ws stays quiet. Warn-only.
probe_worker_rpcs() {
    local count="$1" re base port ws_port ws0 n hp wp out rc st
    re='^(https?://[^/]+):([0-9]+)/?$'
    [[ "$RPC_URL" =~ $re ]] || return 0
    base="${BASH_REMATCH[1]}"
    port="${BASH_REMATCH[2]}"
    ws_port="$(meta_get WS_PORT 2>/dev/null || true)"
    [[ "$ws_port" =~ ^[0-9]+$ ]] || ws_port=8546
    ws0="$(ws_upgrade_status "${base}:${ws_port}/")"
    n=1
    while (( n < count )); do
        hp=$(( port - 200 * n ))
        wp=$(( ws_port + 400 * n ))
        rc=0
        out="$(tn_rpc_call "${base}:${hp}" eth_chainId '[]' 4)" || rc=$?
        if [[ "$rc" -eq 0 ]]; then
            print_info "Worker ${n} RPC ${base}:${hp}: answers"
        else
            print_warn "Worker ${n} RPC ${base}:${hp}: no answer (${out})"
        fi
        if [[ "$ws0" =~ ^HTTP/[0-9.]+\ 101 ]]; then
            st="$(ws_upgrade_status "${base}:${wp}/")"
            if [[ "$st" =~ ^HTTP/[0-9.]+\ 101 ]]; then
                print_info "Worker ${n} WebSocket ${base}:${wp}: answers"
            else
                print_warn "Worker ${n} WebSocket ${base}:${wp}: no upgrade (${st:-no response})"
            fi
        fi
        n=$(( n + 1 ))
    done
    return 0
}

# report_worker_count <rpc-url> <source> -- compare WorkerConfigs.numWorkers(),
# the number of workers every committee member must run, with the workers in
# node-info.yaml. More required than configured is a health issue. Says nothing
# when either count cannot be read. With more than one local worker it also
# probes the extra workers' RPC ports.
report_worker_count() {
    local url="$1" src="$2" node_info ports local_n out rc hex need re
    have_fns tn_node_info_worker_ports tn_rpc_call tn_json_field || return 0
    node_info="$(detect_data_dir)/node-info.yaml"
    ports="$(tn_node_info_worker_ports "$node_info" 2>/dev/null)" || return 0
    local_n="$(printf '%s\n' "$ports" | grep -c '[0-9]')"
    [[ "$local_n" =~ ^[0-9]+$ ]] || return 0
    rc=0
    out="$(tn_rpc_call "$url" eth_call "[{\"to\":\"${WORKER_CONFIGS}\",\"data\":\"${NUM_WORKERS_SELECTOR}\"},\"latest\"]" 10)" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        hex="$(tn_json_field "$out" result || true)"
        re='^0x0{56}([0-9a-fA-F]{8})$'
        if [[ "$hex" =~ $re ]]; then
            need=$(( 16#${BASH_REMATCH[1]} ))
            if (( need > local_n )); then
                print_error "Workers: the network requires ${need} per node (WorkerConfigs.numWorkers(), ${src}) but node-info.yaml lists ${local_n}"
                print_info "  The node cannot join a committee that expects ${need} workers."
                print_info "  Workers are fixed when the node keys are generated and no script here adds one, so email support@telcoin.org before this node is due for a committee seat."
                (( ++HEALTH_ISSUES ))
            else
                print_info "Workers: ${local_n} configured, ${need} required on-chain"
            fi
        fi
    fi
    if (( local_n > 1 )); then
        probe_worker_rpcs "$local_n"
    fi
    return 0
}

# network_gap_reason -- why the network RPC is not being used this run.
network_gap_reason() {
    if [[ "$QUERY_NETWORK" != "true" ]]; then
        echo "$NETWORK_SKIP_WHY"
    elif [[ "$NETWORK_WRONG_CHAIN" == "true" ]]; then
        echo "the network RPC serves another chain"
    else
        echo "the network RPC is unavailable"
    fi
}

# report_epoch_committee -- §5.5: the current epoch and when it ends, this node's
# committee membership for the current and the next two epochs (nodes answer
# tn_getEpochInfo up to current+2), a staked validator's activation epoch and
# earliest committee seat (activationEpoch + 2), and the worker count. Reads
# through the network RPC when it is usable, else through the local node
# (labelled; its view lags while it catches up). Only a committee read through
# the network RPC sets IN_COMMITTEE, which §6 relies on.
report_epoch_committee() {
    local url src info rc e committee line secs boundary d m st act seat
    if [[ "$NETWORK_OK" == "true" ]]; then
        url="$NETWORK_RPC"
        src="network"
    elif [[ "$LOCAL_RPC_MODE" == "HEALTHY" || "$LOCAL_RPC_MODE" == "SLOW" ]]; then
        url="$RPC_URL"
        src="local node"
        COMMITTEE_WHY="$(network_gap_reason)"
    else
        COMMITTEE_WHY="no RPC answered"
        return 0
    fi
    print_step "Checking epoch and committee..."
    if ! have_fns tn_epoch_info tn_epoch_secs_left tn_rpc_call tn_json_field; then
        print_info "Skipped: this check needs lib/common.sh 1.6.0 (run update-scripts.sh)."
        COMMITTEE_WHY="lib/common.sh is older than 1.6.0"
        return 0
    fi

    rc=0
    info="$(tn_epoch_info "$url")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        print_warn "Could not read the current epoch from the ${src} RPC (${info})"
        [[ "$src" != "network" ]] || COMMITTEE_WHY="tn_getCurrentEpochInfo failed: ${info}"
        report_worker_count "$url" "$src"
        return 0
    fi
    read -r e _ _ _ committee <<<"$info"
    EPOCH_E="$e"

    # Time to the boundary: timestamp of the epoch's parent block + duration.
    rc=0
    line="$(tn_epoch_secs_left "$url")" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        read -r secs _ boundary _ <<<"$line"
        if (( secs > 0 )); then
            print_info "Epoch ${e} (${src}): next boundary in $(fmt_secs "$secs"), at $(utc_time "$boundary")"
        else
            print_info "Epoch ${e} (${src}): the boundary passed $(fmt_secs $(( -secs ))) ago, at $(utc_time "$boundary"); the epoch closes at the next commit"
        fi
    else
        print_info "Epoch ${e} (${src}): end time not available (${line})"
    fi
    # The committee size from the chain (§3 counts only the latest commit's authors).
    if [[ "$committee" != "-" ]]; then
        print_info "Committee of epoch ${e}: $(printf '%s\n' "$committee" | tr ',' '\n' | grep -c '^0x') members (on-chain)"
    fi

    # Membership of E, E+1 and E+2, by execution address (lists are lowercase).
    if [[ -z "$EXEC_ADDR" ]]; then
        print_info "Committee membership not checked: execution address unknown"
        [[ "$src" != "network" ]] || COMMITTEE_WHY="the execution address is unknown"
    else
        if [[ ",${committee}," == *",${EXEC_ADDR},"* ]]; then
            m="member"
        else
            m="not a member"
        fi
        if [[ "$src" == "network" ]]; then
            if [[ "$m" == "member" ]]; then IN_COMMITTEE=yes; else IN_COMMITTEE=no; fi
        fi
        line="epoch ${e}: ${m}"
        for d in 1 2; do
            rc=0
            info="$(tn_epoch_info "$url" "$(( e + d ))")" || rc=$?
            m="unknown"
            if [[ "$rc" -eq 0 ]]; then
                read -r _ _ _ _ committee <<<"$info"
                if [[ ",${committee}," == *",${EXEC_ADDR},"* ]]; then
                    m="member"
                else
                    m="not a member"
                fi
            fi
            line="${line} · $(( e + d )): ${m}"
        done
        print_info "Committee membership of ${EXEC_ADDR} (from ${EXEC_SRC}):"
        print_info "  ${line}"
        if [[ "$IN_COMMITTEE" == "yes" && "$LOCAL_NODE_MODE" == "Observer" ]]; then
            print_warn "In the committee for epoch ${e}, but the node reports Observer: it is not taking part in consensus"
            if [[ -n "${LOC_EPOCH:-}" && "${LOC_EPOCH:-}" != "$e" ]]; then
                print_info "  The node is at epoch ${LOC_EPOCH}: let it catch up, and it joins once it reaches epoch ${e}."
            else
                print_info "  Look in the node log (journalctl -u ${SERVICE_NAME} -n 200) for why it does not join the committee."
            fi
        fi
    fi

    # Activation epoch of a staked validator (status read in §3's probe).
    if [[ "$ONCHAIN_STAKE_RC" == "0" ]]; then
        read -r st act _ <<<"$ONCHAIN_STAKE_LINE"
        case "$st" in
            1)
                print_info "Staked, not activated: activate() now gives activation epoch $(( e + 1 )) and an earliest committee seat of epoch $(( e + 3 ))"
                ;;
            2|3|4)
                if [[ "$act" == "0" && "$st" != "2" ]]; then
                    print_info "Activation epoch: 0 (genesis validator)"
                elif [[ "$act" =~ ^[0-9]+$ ]]; then
                    seat=$(( act + 2 ))
                    print_info "Activation epoch: ${act}; earliest committee seat: epoch ${seat} ($(epochs_away $(( seat - e ))))"
                fi
                ;;
        esac
    fi

    report_worker_count "$url" "$src"
    return 0
}

# stake_status_for_rule -- the stake status (node_stake_status first field) of
# the node's own execution address, which §6 uses when committee membership is
# unknown. Only an address from tn_info or node-info.yaml counts, never the
# .node-meta one: when the two differ, the .node-meta address may be another
# validator's. §3's network read is reused when it was for the same address;
# otherwise one read through the network RPC, or through the local node (its
# state lags while it catches up) when the network RPC is not in use. Prints an
# empty line when the status cannot be read.
stake_status_for_rule() {
    local line rc url
    case "$EXEC_SRC" in
        tn_info|node-info.yaml) ;;
        *) echo ""; return 0 ;;
    esac
    if [[ "$ONCHAIN_STAKE_RC" == "0" && "$(lower "$VALIDATOR_ADDRESS")" == "$EXEC_ADDR" ]]; then
        echo "${ONCHAIN_STAKE_LINE%% *}"
        return 0
    fi
    if [[ "$NETWORK_OK" == "true" ]]; then
        url="$NETWORK_RPC"
    elif [[ "$LOCAL_RPC_MODE" == "HEALTHY" || "$LOCAL_RPC_MODE" == "SLOW" ]]; then
        url="$RPC_URL"
    else
        echo ""
        return 0
    fi
    rc=0
    line="$(node_stake_status "$EXEC_ADDR" "$url" 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        echo "${line%% *}"
        return 0
    fi
    echo ""
}

# network_config_admission_mode <file> -- admission.mode in the node's
# network-config (Open, Grace or Closed, as written), quotes and a trailing
# comment removed; nothing when the file has no such entry or cannot be read.
network_config_admission_mode() {
    awk -v q="'" '
        /^admission:([ \t]|$)/ { inb = 1; next }
        inb && /^[^ \t#]/ { inb = 0 }
        inb && /^[ \t]+mode:/ {
            v = $0
            sub(/^[ \t]+mode:[ \t]*/, "", v)
            sub(/[ \t]+#.*$/, "", v)
            gsub(/"/, "", v)
            gsub(q, "", v)
            sub(/[ \t\r]+$/, "", v)
            print v
            exit
        }' "$1" 2>/dev/null
}

# check_admission_mainnet -- mainnet validators run Closed admission: they admit
# only the committees, their trusted hubs and the bootstrap peers. A warning,
# never an issue, when the node's own stake status (stake_status_for_rule) is
# Staked, Pending Activation, Active or Pending Exit and its admission mode is
# not closed. The mode is ADMISSION_MODE in .node-meta (setup-node.sh
# --admission, edit-config.sh --set admission), else admission.mode in the
# node's network-config, else unset, which the node runs as Open. Silent off
# mainnet, for any other stake status and when the status cannot be read.
check_admission_mainnet() {
    local st meta mode="" src="" rc=0 dd nc fix
    have_fns tn_detect_network node_stake_status || return 0
    [[ "$(tn_detect_network 2>/dev/null || true)" == "mainnet" ]] || return 0
    st="$(stake_status_for_rule)"
    case "$st" in
        1|2|3|4) ;;
        *) return 0 ;;
    esac
    print_step "Checking admission (mainnet validator)..."
    meta="$(node_meta_path 2>/dev/null || true)"
    if [[ -n "$meta" && -f "$meta" && ! -r "$meta" ]]; then
        print_info "Admission mode: not checked (.node-meta is not readable; run with sudo)"
        return 0
    fi
    mode="$(meta_get ADMISSION_MODE 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_warn "ADMISSION_MODE is set more than once in .node-meta, so the admission mode was not checked; remove the extra lines"
        return 0
    fi
    if [[ -n "$mode" ]]; then
        src=".node-meta"
    else
        if ! dd="$(detect_data_dir 2>/dev/null)"; then
            print_info "Admission mode: not checked (the node's data dir is not known; the disk section says why)"
            return 0
        fi
        nc="${dd}/network-config"
        # Without root a data dir it cannot search hides network-config.
        if [[ -e "$nc" && ! -r "$nc" ]] || [[ ! -e "$nc" && "$(id -u 2>/dev/null)" != "0" && ! -x "$dd" ]]; then
            print_info "Admission mode: not checked (${nc} is not readable; run with sudo)"
            return 0
        fi
        mode="$(network_config_admission_mode "$nc")"
        [[ -z "$mode" ]] || src="network-config"
    fi
    mode="$(lower "$mode")"
    if [[ "$mode" == "closed" ]]; then
        print_ok "Admission mode closed (from ${src}), as mainnet validators run"
        return 0
    fi
    fix="sudo bash edit-config.sh --set admission=closed"
    if [[ -z "$(meta_get TRUSTED_NODES_FILE 2>/dev/null || true)" ]]; then
        fix="${fix}, then sudo bash edit-config.sh --set trusted_nodes=<hubs file>"
    fi
    if [[ -n "$mode" ]]; then
        print_warn "This node is $(stake_label "$st") on mainnet, but its admission mode is ${mode} (from ${src}); mainnet validators run Closed admission with their trusted hubs. Run: ${fix}"
    else
        print_warn "This node is $(stake_label "$st") on mainnet, but no admission mode is set, so it runs Open; mainnet validators run Closed admission with their trusted hubs. Run: ${fix}"
    fi
    return 0
}

# report_participation <authors> <reputation pairs> -- §6. Is this node's
# authority among the authors of the latest commit, and what does absence mean?
#   in the committee (on-chain, §5.5)  -> error, a health issue
#   not in the committee               -> expected, info
#   membership unknown                 -> error only for an Active or Pending Exit
#                                         validator whose node does not report
#                                         Observer; info for a node whose stake
#                                         status rules out a seat; else a warning
#                                         that the check could not run
report_participation() {
    local authors="$1" reps="$2" st mode_text kv k v own_rep committee_total committee_count avg
    print_step "Checking your participation in network consensus..."
    if [[ -n "$AUTH_ID" ]]; then
        print_info "Authority ID: ${AUTH_ID} (from ${AUTH_SRC})"
        if [[ -n "$AUTHORITY_ID" && "$AUTHORITY_ID" != "$AUTH_ID" ]]; then
            print_info "  --authority-id ${AUTHORITY_ID} is not this node's id and was not used"
        fi
    fi
    if [[ "$PARTICIPATION_SRC" == "local node" ]]; then
        print_info "Headers: the latest commit the local node has seen ($(network_gap_reason))"
    fi
    case "$IN_COMMITTEE" in
        yes) print_info "Committee: member of epoch ${EPOCH_E} (on-chain)" ;;
        no)  print_info "Committee: not a member of epoch ${EPOCH_E} (on-chain)" ;;
        *)   print_info "Committee: unknown (${COMMITTEE_WHY:-not read})" ;;
    esac

    if [[ -z "$AUTH_ID" ]]; then
        if [[ "$IN_COMMITTEE" == "yes" ]]; then
            print_warn "In the committee for epoch ${EPOCH_E}, but the authority id is unknown (${AUTH_WHY:-not read}), so header presence was not checked"
            print_info "  Pass --authority-id <BASE58> to check it."
        else
            print_info "Authority ID unknown (${AUTH_WHY:-not read}). Pass --authority-id <BASE58> to check header presence."
        fi
        return 0
    fi

    if [[ " ${authors} " == *" ${AUTH_ID} "* ]]; then
        print_ok "Your authority appears as an author in recent headers -- participating"
    else
        case "$IN_COMMITTEE" in
            yes)
                print_error "In the committee for epoch ${EPOCH_E} but NOT in recent headers -- node may be running but silent"
                print_info "  (authors in the latest commit: ${authors:-none})"
                (( ++HEALTH_ISSUES ))
                ;;
            no)
                print_info "Not in recent headers -- expected: this node is not in the committee for epoch ${EPOCH_E}"
                ;;
            *)
                st="$(stake_status_for_rule)"
                mode_text="reports ${LOCAL_NODE_MODE}"
                [[ -n "$LOCAL_NODE_MODE" ]] || mode_text="did not report a mode"
                case "$st" in
                    3|4)
                        if [[ "$LOCAL_NODE_MODE" != "Observer" ]]; then
                            print_error "NOT in recent headers, and committee membership is unknown (${COMMITTEE_WHY:-not read}); the registry has this node as $(stake_label "$st") and the node ${mode_text}"
                            print_info "  An active validator that is not authoring headers may be running but silent."
                            (( ++HEALTH_ISSUES ))
                        else
                            print_warn "Not in recent headers; committee membership is unknown (${COMMITTEE_WHY:-not read}) and the node reports Observer, so participation could not be checked"
                        fi
                        ;;
                    "")
                        print_warn "Not in recent headers; committee membership (${COMMITTEE_WHY:-not read}) and stake status are unknown, so participation could not be checked"
                        ;;
                    *)
                        print_info "Not in recent headers -- expected: the registry has this node as $(stake_label "$st"), which holds no committee seat"
                        ;;
                esac
                ;;
        esac
    fi

    # Reputation: this node's score against the committee average.
    own_rep=""
    committee_total=0
    committee_count=0
    for kv in $reps; do
        k="${kv%=*}"
        v="${kv#*=}"
        [[ "$v" =~ ^[0-9]+$ ]] || continue
        [[ "$k" == "$AUTH_ID" ]] && own_rep="$v"
        committee_total=$(( committee_total + v ))
        (( ++committee_count ))
    done
    if [[ -n "$own_rep" ]] && (( committee_count > 0 )); then
        avg=$(( committee_total / committee_count ))
        if (( own_rep < avg / 2 )); then
            print_warn "Your reputation score: ${own_rep} (committee avg: ${avg}) -- well below average"
        elif (( own_rep < avg )); then
            print_info "Your reputation score: ${own_rep} (committee avg: ${avg})"
        else
            print_ok "Your reputation score: ${own_rep} (committee avg: ${avg})"
        fi
    elif [[ "$IN_COMMITTEE" == "yes" ]] && (( committee_count > 0 )); then
        print_info "Your authority is not in the reputation map of the latest commit"
    fi
    return 0
}

# =============================================================================
# HARDENING CHECKS: BLS KEY FILES, UPDATE LOCK, OWNERSHIP LAYOUT
# =============================================================================
# Called from the service section through have_fns. Each prints its own lines
# and counts a failure in HEALTH_ISSUES; what this account cannot read is
# reported as not checked (run with sudo). Paths honour TN_ROOT_PREFIX (fixture
# tests). tn_update_lock_path and tn_start_script_path arrive with lib/common.sh
# 2.0.0: with an older library the checks that need them are skipped, and
# cn_report_skipped says so once.

# A check whose helpers the library lacks adds its name to CN_SKIPPED_CHECKS and
# returns without a line; cn_report_skipped then prints one warning for all.
CN_SKIPPED_CHECKS=""

# cn_report_skipped -- one warning naming the checks an older lib/common.sh
# turned off, when there are any.
cn_report_skipped() {
    [[ -n "${CN_SKIPPED_CHECKS:-}" ]] || return 0
    print_warn "lib/common.sh ${COMMON_VERSION:-unknown} is older than this check-node.sh, so these checks were skipped:${CN_SKIPPED_CHECKS}. Run update-scripts.sh."
    return 0
}

# check_bls_cleartext -- the BLS key on disk: a failure when node-keys/bls.key
# (the key in the clear) exists without bls.kw (the passphrase-wrapped key), a
# warning when both exist, OK with bls.kw alone.
check_bls_cleartext() {
    local dd keys has_key=0 has_kw=0
    dd="$(detect_data_dir)" || return 0
    keys="${dd}/node-keys"
    if { [[ -d "$dd" ]] && [[ ! -x "$dd" ]]; } || { [[ -d "$keys" ]] && { [[ ! -r "$keys" ]] || [[ ! -x "$keys" ]]; }; }; then
        print_info "BLS key files not checked: ${keys} is not readable by this account (run with sudo)."
        return 0
    fi
    [[ -d "$keys" ]] || return 0
    if [[ -e "${keys}/bls.key" || -L "${keys}/bls.key" ]]; then
        has_key=1
    fi
    if [[ -e "${keys}/bls.kw" || -L "${keys}/bls.kw" ]]; then
        has_kw=1
    fi
    if [[ $has_key == 1 && $has_kw == 0 ]]; then
        print_error "BLS key stored in the clear: ${keys}/bls.key exists and there is no bls.kw, so the key has no passphrase."
        print_info "  Anyone who can read the data dir can read the key. setup-node.sh now generates keys with a passphrase only."
        (( ++HEALTH_ISSUES ))
    elif [[ $has_key == 1 ]]; then
        print_warn "A cleartext copy of the BLS key (${keys}/bls.key) sits beside the wrapped key bls.kw. Keep it in offline storage and delete it from this host."
    elif [[ $has_kw == 1 ]]; then
        print_ok "BLS key is passphrase-wrapped (node-keys/bls.kw, no cleartext bls.key)"
    fi
    return 0
}

# check_update_lock -- the update lock every setup, update and edit takes
# (tn_update_lock_path): its directory must be root-owned and writable by root
# only, the lock file a regular root-owned file, mode 0600 (any account that can
# open it can hold the lock; the next setup, update or edit repairs the mode, so
# a looser mode warns). Reports the mode, and the holder's PID (the number the
# holder wrote into the file) while the lock is held; held means a flock on the
# file in /proc/locks, or the mkdir fallback's <lock>.d.
check_update_lock() {
    local path dir owner mode="" ino held="" holder="" cmd="" note=""
    if ! have_fns tn_update_lock_path tn_root_dir_ok; then
        CN_SKIPPED_CHECKS="${CN_SKIPPED_CHECKS:-} check_update_lock"
        return 0
    fi
    path="$(tn_update_lock_path)"
    dir="${path%/*}"
    [[ -n "$dir" ]] || dir=/
    if [[ -n "${TN_UPDATE_LOCK_FILE:-}" ]]; then
        note=" (TN_UPDATE_LOCK_FILE override; ownership not checked)"
    elif [[ ! -e "$dir" && ! -L "$dir" ]]; then
        print_info "Update lock: ${path} not created yet; the next setup, update or edit creates it."
        return 0
    elif ! tn_root_dir_ok "$dir"; then
        print_error "Update lock directory ${dir} is not a root-owned directory writable by root only (or a parent is a symlink): another account could hold or replace the lock."
        print_info "  Fix: sudo rm -rf -- ${dir}  (the next setup, update or edit makes it again, root 0755)"
        (( ++HEALTH_ISSUES ))
        return 0
    elif [[ -L "$path" ]] || { [[ -e "$path" ]] && [[ ! -f "$path" ]]; }; then
        print_error "Update lock ${path} is a symlink or not a regular file; every update refuses it."
        (( ++HEALTH_ISSUES ))
        return 0
    elif [[ -e "$path" ]]; then
        owner="$(stat -c '%u' -- "$path" 2>/dev/null || true)"
        if [[ "$owner" != 0 ]]; then
            print_error "Update lock ${path} is not owned by root; every update refuses it."
            (( ++HEALTH_ISSUES ))
            return 0
        fi
    fi
    if [[ -f "$path" && ! -L "$path" ]]; then
        mode="$(stat -c '%a' -- "$path" 2>/dev/null || true)"
        if [[ -z "$note" && -n "$mode" && "$mode" != 600 ]]; then
            print_warn "Update lock ${path} is mode ${mode}, not 0600: any account that can read it can hold the lock and block updates."
            print_info "  The next setup, update or edit sets it to 0600 (or now: sudo chmod 0600 ${path})"
        fi
        [[ -z "$mode" ]] || note="${note} (mode ${mode})"
    fi
    if [[ -f "$path" && ! -L "$path" && -r /proc/locks ]]; then
        ino="$(stat -c '%i' -- "$path" 2>/dev/null || true)"
        if [[ "$ino" =~ ^[0-9]+$ ]] && awk -v ino="$ino" '
            $2 == "FLOCK" { n = split($6, a, ":"); if (a[n] == ino) f = 1 }
            END { exit !f }' /proc/locks 2>/dev/null; then
            held=1
            holder="$(head -n 1 -- "$path" 2>/dev/null || true)"
        fi
    fi
    if [[ -d "${path}.d" && ! -L "${path}.d" ]]; then
        held=1
        holder="$(head -n 1 -- "${path}.d/pid" 2>/dev/null || true)"
    fi
    [[ "$holder" =~ ^[0-9]+$ ]] || holder=""
    if [[ -z "$held" ]]; then
        print_ok "Update lock: ${path} is free${note}"
    elif [[ -n "$holder" && -d "/proc/${holder}" ]]; then
        cmd="$(ps -o args= -p "$holder" 2>/dev/null | cut -c1-80 || true)"
        print_info "Update lock: held by PID ${holder}${cmd:+ (${cmd})}: a setup, update or edit is running${note}"
    else
        print_warn "Update lock: held, but the PID it names (${holder:-none}) is not running: a leftover child process keeps it.${note}"
        print_info "  See who holds it: sudo fuser -v ${path}"
    fi
    return 0
}

# _cn_own PATH OWNER GROUP MODE -- add a line to CN_OWN_BAD when PATH is a
# symlink or is not exactly OWNER:GROUP with MODE (octal, as stat prints it).
CN_OWN_BAD=""
_cn_own() {
    local got want="${2}:${3} ${4#0}"
    if [[ -L "$1" ]]; then
        CN_OWN_BAD="${CN_OWN_BAD}  ${1}: a symlink"$'\n'
        return 0
    fi
    got="$(stat -c '%U:%G %a' -- "$1" 2>/dev/null || echo unreadable)"
    if [[ "$got" != "$want" ]]; then
        CN_OWN_BAD="${CN_OWN_BAD}  ${1}: ${got}, expected ${want}"$'\n'
    fi
    return 0
}

# check_ownership_layout -- OWNERSHIP_LAYOUT=2 in .node-meta (the root-owned
# layout setup-node.sh writes and tn_migrate_ownership moves an older install
# to), then the owners and modes of that layout: install, config and start
# script paths root's, .node-meta and the passphrase file root 0600, backups
# root 0700, the data dir the service account's 0700, the log dir
# root:telcoin-log 0750, the node log dir (NODE_LOG_DIR, when it exists) the
# service account's with group telcoin-log 2750 (setgid), the private alerts
# files root's when they exist (the heartbeat runner 0755, /etc/telcoin/alerts
# 0755, its targets file 0600, alerts.env 0644), nothing under the install,
# config and start-script trees owned by another account. The old layout
# warns (on mainnet it fails: a mainnet host is installed fresh); a drifted
# layout 2 fails.
check_ownership_layout() {
    local pre="${TN_ROOT_PREFIX:-}" meta layout rc=0 net v suser sgroup method
    local inst etc libexec start dd logd d extra hb
    if ! have_fns tn_root_dir_ok tn_start_script_path tn_detect_network; then
        CN_SKIPPED_CHECKS="${CN_SKIPPED_CHECKS:-} check_ownership_layout"
        return 0
    fi
    meta="$(node_meta_path 2>/dev/null || true)"
    [[ -n "$meta" && -f "$meta" ]] || return 0
    if [[ "$meta" != "${pre}${DEFAULT_CONFIG_DIR}/.node-meta" ]]; then
        print_info "Ownership layout not checked: legacy per-role install (migrate-node-naming.sh moves it to the unified layout first)."
        return 0
    fi
    if [[ ! -r "$meta" ]]; then
        print_info "Ownership layout not checked: ${meta} is readable by root only (run with sudo)."
        return 0
    fi
    layout="$(meta_get OWNERSHIP_LAYOUT "$meta" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_error "OWNERSHIP_LAYOUT is set more than once in ${meta}; remove the extra lines."
        (( ++HEALTH_ISSUES ))
        return 0
    fi
    if [[ "$layout" != "2" ]]; then
        net="$(tn_detect_network "$meta" 2>/dev/null || true)"
        if [[ "$net" == "mainnet" ]]; then
            print_error "Old file ownership layout: the service account owns the install and config trees. A mainnet host is not migrated in place; install it fresh with this release."
            (( ++HEALTH_ISSUES ))
        else
            print_warn "Old file ownership layout: the service account owns the install and config trees. The next update-node.sh or edit-config.sh run moves them to root ownership."
        fi
        return 0
    fi

    suser="${SERVICE_USER:-telcoin}"
    v="$(meta_get HOST_SERVICE_USER "$meta" 2>/dev/null || true)"
    [[ -z "$v" ]] || suser="$v"
    sgroup="$(meta_get HOST_SERVICE_GROUP "$meta" 2>/dev/null || true)"
    [[ -n "$sgroup" ]] || sgroup="$(id -gn "$suser" 2>/dev/null || echo "$suser")"
    method="$(meta_get INSTALL_METHOD "$meta" 2>/dev/null || true)"
    inst="${pre}${DEFAULT_INSTALL_DIR}"
    etc="${pre}${DEFAULT_CONFIG_DIR}"
    logd="${pre}${DEFAULT_LOG_DIR}"
    if [[ "$method" == "docker" ]]; then
        start="${pre}$(tn_start_script_path docker)"
    else
        start="${pre}$(tn_start_script_path source)"
    fi
    libexec="${start%/*}"

    CN_OWN_BAD=""
    for d in "$inst" "$etc" "$libexec"; do
        if [[ -e "$d" || -L "$d" ]] && ! tn_root_dir_ok "$d"; then
            CN_OWN_BAD="${CN_OWN_BAD}  ${d}: not a root-owned directory writable by root only (or a parent is a symlink)"$'\n'
        fi
    done
    [[ ! -e "$inst" ]] || _cn_own "$inst" root root 0755
    [[ ! -e "$etc" ]] || _cn_own "$etc" root root 0755
    [[ ! -e "$libexec" ]] || _cn_own "$libexec" root root 0755
    if [[ -e "$start" || -L "$start" ]]; then
        # Both forms are root 0755: neither holds a secret.
        _cn_own "$start" root root 0755
    else
        CN_OWN_BAD="${CN_OWN_BAD}  ${start}: missing (the unit starts the node through it)"$'\n'
    fi
    if [[ "$method" != "docker" ]]; then
        v="$(meta_get BINARY_PATH "$meta" 2>/dev/null || true)"
        [[ -n "$v" ]] || v="${DEFAULT_INSTALL_DIR}/telcoin-network"
        [[ ! -e "${pre}${v}" && ! -L "${pre}${v}" ]] || _cn_own "${pre}${v}" root root 0755
    fi
    [[ ! -e "${inst}/telcoin-network.version" ]] || _cn_own "${inst}/telcoin-network.version" root root 0644
    _cn_own "$meta" root root 0600
    [[ ! -e "${etc}/.pending-update" && ! -L "${etc}/.pending-update" ]] || _cn_own "${etc}/.pending-update" root root 0600
    [[ ! -e "${etc}/node.env" && ! -L "${etc}/node.env" ]] || _cn_own "${etc}/node.env" root root 0644
    [[ ! -e "${etc}/bls-passphrase" && ! -L "${etc}/bls-passphrase" ]] || _cn_own "${etc}/bls-passphrase" root root 0600
    [[ ! -e "${etc}/bls-passphrase.cred" && ! -L "${etc}/bls-passphrase.cred" ]] || _cn_own "${etc}/bls-passphrase.cred" root root 0600
    # Private alerts (setup-alerts.sh): the runner and its config. The targets file
    # holds the monitor URLs, which are secrets. The runner's own state lives in its
    # systemd StateDirectory, outside this table.
    hb="${pre}/usr/local/libexec/telcoin/tn-heartbeat"
    [[ ! -e "$hb" && ! -L "$hb" ]] || _cn_own "$hb" root root 0755
    [[ ! -e "${etc}/alerts" && ! -L "${etc}/alerts" ]] || _cn_own "${etc}/alerts" root root 0755
    [[ ! -e "${etc}/alerts/targets" && ! -L "${etc}/alerts/targets" ]] || _cn_own "${etc}/alerts/targets" root root 0600
    [[ ! -e "${etc}/alerts/alerts.env" && ! -L "${etc}/alerts/alerts.env" ]] || _cn_own "${etc}/alerts/alerts.env" root root 0644
    [[ ! -e "${pre}/var/backups/telcoin" ]] || _cn_own "${pre}/var/backups/telcoin" root root 0700
    if dd="$(detect_data_dir)" && [[ -e "$dd" || -L "$dd" ]]; then
        _cn_own "$dd" "$suser" "$sgroup" 0700
    fi
    [[ ! -e "$logd" && ! -L "$logd" ]] || _cn_own "$logd" root "${TN_LOG_GROUP:-telcoin-log}" 0750
    v="$(meta_get NODE_LOG_DIR "$meta" 2>/dev/null || true)"
    if [[ -n "$v" ]] && [[ -e "${pre}${v}" || -L "${pre}${v}" ]]; then
        _cn_own "${pre}${v}" "$suser" "${TN_LOG_GROUP:-telcoin-log}" 2750
    fi
    while IFS= read -r extra; do
        [[ -z "$extra" ]] || CN_OWN_BAD="${CN_OWN_BAD}  ${extra}: not owned by root"$'\n'
    done < <(find -P "$inst" "$etc" "$libexec" -xdev ! -user 0 -print 2>/dev/null | head -n 10)

    if [[ -z "$CN_OWN_BAD" ]]; then
        print_ok "Ownership layout 2: install, config and start-script paths are root's; the data dir is ${suser}'s"
        return 0
    fi
    print_error "Ownership layout 2 is recorded, but these paths differ from it (a hand edit, or a change to review):"
    printf '%s' "$CN_OWN_BAD"
    print_info "  update-node.sh, edit-config.sh and setup-node.sh refuse root writes into paths like these."
    (( ++HEALTH_ISSUES ))
    return 0
}

# _cn_launch_file -- the installed node's launch file (tn_node_launch_target), or
# nothing.
_cn_launch_file() {
    local line
    line="$(tn_node_launch_target 2>/dev/null)" || return 1
    printf '%s\n' "${line##* }"
}

# check_unit_environ -- how the BLS passphrase reaches the node, read from the
# unit and the start script (never from /proc/<pid>/environ: the node's own scrub
# leaves the variable's name there). A failure when the unit's environment or an
# EnvironmentFile= carries TN_BLS_PASSPHRASE, or when the start script exports
# it or hands it to docker with -e; OK when the node line reads it from stdin or
# a systemd credential.
check_unit_environ() {
    local unit envs="" files="" f launch src="" bad=0
    if ! have_fns tn_node_launch_target tn_launch_flag_get; then
        CN_SKIPPED_CHECKS="${CN_SKIPPED_CHECKS:-} check_unit_environ"
        return 0
    fi
    unit="${TN_ROOT_PREFIX:-}/etc/systemd/system/${SERVICE_NAME}.service"
    [[ -f "$unit" ]] || return 0
    if [[ -z "${TN_ROOT_PREFIX:-}" ]] && command -v systemctl >/dev/null 2>&1; then
        envs="$(systemctl show -p Environment --value "$SERVICE_NAME" 2>/dev/null || true)"
        files="$(systemctl show -p EnvironmentFiles --value "$SERVICE_NAME" 2>/dev/null | awk '{print $1}' || true)"
    else
        envs="$(grep -E '^Environment=' "$unit" 2>/dev/null || true)"
        files="$(sed -n 's/^EnvironmentFile=-\{0,1\}//p' "$unit" 2>/dev/null)"
    fi
    if grep -q 'TN_BLS_PASSPHRASE=' <<< "$envs"; then
        print_error "The unit ${SERVICE_NAME}.service sets TN_BLS_PASSPHRASE in its environment: the passphrase is readable with systemctl show."
        print_info "  Run update-node.sh or edit-config.sh to move it to a systemd credential."
        bad=1
    fi
    for f in $files; do
        f="${TN_ROOT_PREFIX:-}${f}"
        if [[ -r "$f" ]] && grep -q 'TN_BLS_PASSPHRASE=' "$f" 2>/dev/null; then
            print_error "${f} (an EnvironmentFile= of the unit) holds TN_BLS_PASSPHRASE."
            bad=1
        fi
    done
    launch="$(_cn_launch_file)" || launch=""
    if [[ -n "$launch" && -r "$launch" ]]; then
        if grep -qE '(^|[[:space:]])(export[[:space:]]+TN_BLS_PASSPHRASE|-e[[:space:]]+"?TN_BLS_PASSPHRASE)' "$launch"; then
            print_error "The start script ${launch} passes the passphrase through the environment (it stays in the node's process environment)."
            print_info "  update-node.sh and edit-config.sh rewrite it to hand the passphrase to the node on stdin."
            bad=1
        fi
        src="$(tn_launch_flag_get "$launch" --bls-passphrase-source 2>/dev/null || true)"
    fi
    if [[ $bad -ne 0 ]]; then
        (( ++HEALTH_ISSUES ))
    elif [[ "$src" == "stdin" || "$src" == "credential" ]]; then
        print_ok "BLS passphrase reaches the node on ${src}, not through its environment"
    else
        print_info "BLS passphrase delivery not confirmed (no --bls-passphrase-source on the node line of ${launch:-the launch file})."
    fi
    return 0
}

# check_unit_sandbox -- the confinement of the node. A binary install's unit
# must carry the sandbox directives tn_write_node_unit writes; a Docker install's
# start script the container hardening flags. Missing ones are warnings (the
# node runs, with a larger blast radius).
check_unit_sandbox() {
    local unit text d missing="" launch method
    unit="${TN_ROOT_PREFIX:-}/etc/systemd/system/${SERVICE_NAME}.service"
    [[ -r "$unit" ]] || return 0
    method="$(meta_get INSTALL_METHOD 2>/dev/null || true)"
    if [[ "$method" == "docker" ]]; then
        launch="$(_cn_launch_file 2>/dev/null)" || launch=""
        [[ -n "$launch" && -r "$launch" ]] || return 0
        text="$(tr '\n' ' ' < "$launch")"
        for d in "--cap-drop ALL" "--security-opt no-new-privileges" "--read-only" "--pids-limit" \
            "--log-opt max-size=" "--pull=never"; do
            [[ "$text" == *" ${d}"* ]] || missing="${missing} ${d}"
        done
        if [[ -n "$missing" ]]; then
            print_warn "The Docker start script lacks container hardening:${missing} (update-node.sh rewrites it)."
        else
            print_ok "Docker container runs with dropped capabilities, no-new-privileges and a read-only root"
        fi
        return 0
    fi
    text="$(cat "$unit")"
    for d in NoNewPrivileges=yes ProtectSystem=strict ProtectHome=yes PrivateTmp=yes PrivateDevices=yes \
        ProtectKernelTunables=yes ProtectKernelModules=yes ProtectControlGroups=yes RestrictSUIDSGID=yes \
        LockPersonality=yes RestrictNamespaces=yes LimitCORE=0 CapabilityBoundingSet=; do
        grep -qxF -- "$d" <<< "$text" || missing="${missing} ${d}"
    done
    # 0027 since the node's JSON logs are group-readable; an older render has 0077.
    grep -qxE -- 'UMask=00[27]7' <<< "$text" || missing="${missing} UMask=0027"
    if [[ -n "$missing" ]]; then
        print_warn "The unit ${SERVICE_NAME}.service lacks sandbox settings:${missing} (update-node.sh rewrites it)."
    else
        print_ok "Node unit sandbox in place (ProtectSystem=strict, no capabilities, no core dumps)"
    fi
    return 0
}

# check_health_score -- systemd's exposure score of a binary install's unit
# (systemd-analyze security): a warning above 3.0. Docker units run the docker
# client as root and are not scored.
check_health_score() {
    local unit score
    [[ -z "${TN_ROOT_PREFIX:-}" ]] || return 0
    command -v systemd-analyze >/dev/null 2>&1 || return 0
    [[ "$(meta_get INSTALL_METHOD 2>/dev/null || true)" != "docker" ]] || return 0
    unit="/etc/systemd/system/${SERVICE_NAME}.service"
    [[ -r "$unit" ]] || return 0
    score="$(systemd-analyze security --no-pager "${SERVICE_NAME}.service" 2>/dev/null \
        | grep -o 'Overall exposure level for [^:]*: [0-9.]*' | awk '{print $NF}')"
    if [[ ! "$score" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        print_info "Unit exposure score not available (systemd-analyze security gave none)."
    elif awk -v s="$score" 'BEGIN { exit !(s + 0 <= 3.0) }'; then
        print_ok "Unit exposure score ${score} (3.0 or lower)"
    else
        print_warn "Unit exposure score ${score} is above 3.0: the node's sandbox is weaker than the deployment scripts write (update-node.sh rewrites the unit)."
    fi
    return 0
}

# check_healthcheck_on_mainnet -- the testnet health monitor never runs on a
# mainnet node: a failure when .node-meta has ENABLE_HEALTHCHECK_MONITOR=true
# there, or when the node line has --healthcheck and .node-meta no
# GATEWAY_UPSTREAM. With GATEWAY_UPSTREAM (edit-config.sh --set gateway_upstream)
# the flag is the worker gateway's readiness port, which the node must keep;
# whether it is bound for the gateway is check_gateway_upstream's to say.
check_healthcheck_on_mainnet() {
    local launch v="" flag="" hc="" up="" urc=0
    if ! have_fns tn_detect_network tn_launch_flag_get; then
        CN_SKIPPED_CHECKS="${CN_SKIPPED_CHECKS:-} check_healthcheck_on_mainnet"
        return 0
    fi
    [[ "$(tn_detect_network 2>/dev/null || true)" == "mainnet" ]] || return 0
    launch="$(_cn_launch_file 2>/dev/null)" || launch=""
    if [[ -n "$launch" && -r "$launch" ]] && hc="$(tn_launch_flag_get "$launch" --healthcheck 2>/dev/null)"; then
        flag="yes"
    fi
    v="$(meta_get ENABLE_HEALTHCHECK_MONITOR 2>/dev/null || true)"
    up="$(meta_get GATEWAY_UPSTREAM 2>/dev/null)" || urc=$?
    if [[ $urc -eq 2 ]]; then
        # check_gateway_upstream counts the duplicate; whether a gateway reads
        # --healthcheck is unknown until one line is left. The monitor line is
        # an error with a gateway or without one.
        if [[ "$v" == "true" ]]; then
            print_error "The testnet health monitor is on for this mainnet node (ENABLE_HEALTHCHECK_MONITOR=true in .node-meta); remove that line."
            (( ++HEALTH_ISSUES ))
        fi
        print_warn "GATEWAY_UPSTREAM is set more than once in .node-meta, so whether --healthcheck on the node line serves a gateway was not checked; remove the extra lines"
        return 0
    fi
    if [[ -n "$up" ]]; then
        if [[ "$v" == "true" ]]; then
            print_error "The testnet health monitor is on for this mainnet node (ENABLE_HEALTHCHECK_MONITOR=true in .node-meta); remove that line. Keep --healthcheck on the node line: the worker gateway at ${up} reads it."
            (( ++HEALTH_ISSUES ))
        elif [[ -n "$flag" ]]; then
            print_ok "--healthcheck ${hc} on the node line serves the worker gateway at ${up} (GATEWAY_UPSTREAM), not the testnet health monitor"
        else
            print_ok "No testnet health monitor on this mainnet node"
        fi
        return 0
    fi
    if [[ -n "$flag" || "$v" == "true" ]]; then
        print_error "The testnet health monitor is on for this mainnet node (--healthcheck on the node line or ENABLE_HEALTHCHECK_MONITOR=true); remove it."
        (( ++HEALTH_ISSUES ))
    else
        print_ok "No testnet health monitor on this mainnet node"
    fi
    return 0
}

# check_alerts -- private alerts (setup-alerts.sh, every network). alerts_status
# (lib/alerts.sh) prints its own lines and returns the number of issues it found
# (the timer off while alerts are on, a stale last run, every push failing, a
# loose targets file, an outdated runner); they count in HEALTH_ISSUES. Without
# lib/alerts.sh the check is skipped, and named in the skipped-checks warning only
# when this host has private alerts (the timer unit exists, or .node-meta says
# ENABLE_ALERTS=true or pending).
check_alerts() {
    local n=0 v=""
    if ! have_fns alerts_status; then
        v="$(meta_get ENABLE_ALERTS 2>/dev/null || true)"
        if [[ -e "${TN_ROOT_PREFIX:-}/etc/systemd/system/telcoin-heartbeat.timer" || "$v" == "true" || "$v" == "pending" ]]; then
            CN_SKIPPED_CHECKS="${CN_SKIPPED_CHECKS:-} check_alerts"
        fi
        return 0
    fi
    alerts_status || n=$?
    HEALTH_ISSUES=$(( HEALTH_ISSUES + n ))
    return 0
}

# _cn_gw_listener NAME HOST:PORT SS_OUTPUT -- is the gateway's NAME listener bound
# at HOST:PORT (gateway.meta's address, as gw_status reports it) in `ss -ltn`
# output? rc 0 with an OK line; rc 1 with an error line saying what is bound on
# that port instead, or that nothing is.
_cn_gw_listener() {
    local name="$1" want="$2" port bound
    if [[ "$want" != *:* ]]; then
        print_info "Gateway ${name} listener: not checked (no address from gateway.meta)"
        return 0
    fi
    port="${want##*:}"
    bound="$(awk -v p=":${port}" '
        NR > 1 && length($4) > length(p) && substr($4, length($4) - length(p) + 1) == p { printf "%s ", $4 }' <<< "$3")"
    bound="${bound% }"
    case " ${bound} " in
        *" ${want} "*) print_ok "Gateway ${name} listener on ${want}"; return 0 ;;
    esac
    # A wildcard listener: ss shows 0.0.0.0:P, *:P or, dual-stack, [::]:P.
    if [[ "${want%:*}" == "0.0.0.0" ]]; then
        case " ${bound} " in
            *" *:${port} "*|*" [::]:${port} "*)
                print_ok "Gateway ${name} listener on ${want}"
                return 0 ;;
        esac
    fi
    if [[ -z "$bound" ]]; then
        print_error "Gateway ${name} listener: nothing listens on ${want}, the address in gateway.meta"
    else
        print_error "Gateway ${name} listener is bound at ${bound}, not at ${want} as gateway.meta says; run: sudo bash setup-gateway.sh --refresh"
    fi
    return 1
}

# check_gateway -- the worker gateway on this host (setup-gateway.sh, every
# network), run when tn_gateway_installed. gw_status (lib/gateway.sh) prints its
# own lines and returns the number of issues it found (the unit missing, differing
# from gateway.meta, not enabled or not active, the image not held, GET /health on
# the probe listener not answering 200, no Caddy gateway block with FRONT=caddy);
# they count in HEALTH_ISSUES. It also says when /ready is not 200 (information:
# the node may be down or syncing) and, without root, reads the unit file instead
# of gateway.meta. This adds what gw_status does not check, from its GW_ST_*
# values (so it needs no root either): each listener bound where gw_status says
# while the gateway runs and, in same-host mode, a --healthcheck on the node's
# launch line at the port of the gateway's readiness URL. With an older
# lib/common.sh or lib/gateway.sh the section is skipped with one line, and only
# when this host has a gateway.
check_gateway() {
    local n=0 hport bind rc=0 ss_out pair
    if ! have_fns tn_gateway_installed tn_node_health_bind gw_status; then
        if have_fns tn_gateway_installed; then
            tn_gateway_installed || return 0
        else
            [[ -f "${TN_ROOT_PREFIX:-}/etc/telcoin/gateway/gateway.meta" ]] || return 0
        fi
        echo ""
        print_warn "This host has a worker gateway, but this check-node.sh needs a newer lib/common.sh (${COMMON_VERSION:-unknown}) or lib/gateway.sh (${GATEWAY_VERSION:-not installed}), so the gateway checks were skipped. Run update-scripts.sh."
        return 0
    fi
    tn_gateway_installed || return 0
    echo ""
    print_step "Checking the worker gateway..."
    gw_status || n=$?
    HEALTH_ISSUES=$(( HEALTH_ISSUES + n ))

    if [[ "${GW_ST_ACTIVE:-}" != "true" ]]; then
        print_info "Gateway listeners: not checked (the gateway is not running)"
    elif ! command -v ss >/dev/null 2>&1; then
        print_info "Gateway listeners: not checked (ss not found)"
    else
        ss_out="$(ss -ltn 2>/dev/null)"
        for pair in "listen ${GW_ST_LISTEN:-}" "probe ${GW_ST_PROBE:-}" "metrics ${GW_ST_METRICS:-}"; do
            _cn_gw_listener "${pair%% *}" "${pair#* }" "$ss_out" || (( ++HEALTH_ISSUES ))
        done
    fi

    [[ "${GW_ST_MODE:-}" == "same-host" ]] || return 0
    # The health port of http://H:K/health/workers, the gateway's readiness URL.
    hport="${GW_ST_UPSTREAM_READINESS:-}"
    hport="${hport##*:}"
    hport="${hport%%/*}"
    bind="$(tn_node_health_bind 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_error "Same-host gateway, but no node launch file was found to read --healthcheck from"
        (( ++HEALTH_ISSUES ))
    elif [[ $rc -ne 0 ]]; then
        print_error "Same-host gateway, but the node's launch line has no --healthcheck${hport:+ ${hport}}: the gateway cannot tell when worker 0 is ready"
        (( ++HEALTH_ISSUES ))
    elif [[ -n "$hport" && "${bind##*:}" != "$hport" ]]; then
        print_error "The node's --healthcheck is on ${bind}, but the gateway's readiness URL uses port ${hport} (${GW_ST_UPSTREAM_READINESS}); re-run setup-gateway.sh --enable so it reads the node's port"
        (( ++HEALTH_ISSUES ))
    else
        print_ok "Node launch line has --healthcheck ${bind} for the gateway's readiness URL"
    fi
    return 0
}

# check_gateway_edge -- the public side of a worker gateway that Caddy fronts
# (FRONT=caddy), run after check_gateway from the GW_ST_* values its gw_status
# left; silent for any other gateway, and when gw_status did not run.
#   /ready  not 200 while the gateway runs: a warning, and an issue on a host
#           with no node, whose only job is to take transactions to the
#           validator
#   DNS     install-caddy.sh --json --phase=gateway-check-dns, which decides
#           whether the name reaches this host: a name that does not resolve is
#           an issue, one that resolves elsewhere a warning (NAT or a proxy can
#           make that right)
#   https   GET https://<domain>/health through Caddy on this host (curl
#           --resolve <domain>:443:127.0.0.1) must answer 200 over a verified
#           certificate, else an issue; a warning when that certificate expires
#           within 14 days (openssl, when the host has it)
#   ufw     active, allowing 80/tcp and 443/tcp from anywhere, which Caddy
#           needs for https://<domain>/ and its certificate; reading ufw needs
#           root
# A cloud firewall cannot be seen from the host; one information line says so.
check_gateway_edge() {
    local dom json="" tool="${SCRIPT_DIR}/install-caddy.sh" re resolved="" pub=""
    local url code crc=0 got fix cert="" end="" missing="" ufw_out p
    [[ "${GW_ST_INSTALLED:-}" == "true" && "${GW_ST_FRONT:-}" == "caddy" ]] || return 0
    dom="${GW_ST_DOMAIN:-}"
    echo ""
    print_step "Checking the worker gateway's public edge (Caddy)..."

    if [[ "${GW_ST_ACTIVE:-}" == "true" && "${GW_ST_HEALTH:-}" == "true" && "${GW_ST_READY:-}" != "true" ]]; then
        if [[ "$CN_GATEWAY_ONLY" == "true" ]]; then
            print_error "The gateway's /ready is not 200, so it refuses transactions (503): the validator at ${GW_ST_UPSTREAM_READINESS:-its upstream} is down, catching up or not reachable from this host. Run bash check-node.sh on the validator host."
            (( ++HEALTH_ISSUES ))
        else
            print_warn "The gateway's /ready is not 200, so it refuses transactions (503) until the node at ${GW_ST_UPSTREAM_READINESS:-its upstream} is ready"
        fi
    fi

    if [[ -z "$dom" ]]; then
        if [[ "$(id -u 2>/dev/null)" != "0" ]]; then
            print_info "Gateway name, DNS and certificate: not checked (the name is in gateway.meta, which needs sudo to read)"
        else
            print_info "Gateway name, DNS and certificate: not checked (gateway.meta names no DOMAIN)"
        fi
    else
        if [[ -r "$tool" ]]; then
            if command -v timeout >/dev/null 2>&1; then
                json="$(timeout 20 bash "$tool" --json --phase=gateway-check-dns --gateway-domain "$dom" 2>/dev/null | tail -n 1)"
            else
                json="$(bash "$tool" --json --phase=gateway-check-dns --gateway-domain "$dom" 2>/dev/null | tail -n 1)"
            fi
        fi
        json="${json// /}"
        re='"resolved_ip":"([0-9.]*)"'
        [[ ! "$json" =~ $re ]] || resolved="${BASH_REMATCH[1]}"
        re='"public_ip":"([0-9.]*)"'
        [[ ! "$json" =~ $re ]] || pub="${BASH_REMATCH[1]}"
        case "$json" in
            *'"error":'*|"")
                print_info "DNS of ${dom}: not checked (install-caddy.sh --json --phase=gateway-check-dns gave no answer)" ;;
            *'"propagated":true'*)
                print_ok "DNS: ${dom} resolves to ${resolved}, an address that reaches this host" ;;
            *'"propagated":false'*)
                if [[ -z "$resolved" ]]; then
                    print_error "DNS: ${dom} does not resolve, so nobody reaches the gateway by its name; its A record must point at this host's static public IP${pub:+ (${pub} as seen from here)}"
                    (( ++HEALTH_ISSUES ))
                else
                    print_warn "DNS: ${dom} resolves to ${resolved}, which is neither this host's public IP${pub:+ (${pub} as seen from here)} nor a local address; behind NAT or a proxy that can be right, otherwise point the A record at this host's static public IP"
                fi
                ;;
            *)
                print_info "DNS of ${dom}: not checked (install-caddy.sh --json --phase=gateway-check-dns gave no answer)" ;;
        esac

        url="https://${dom}/health"
        code="$(curl -q -sS -o /dev/null -w '%{http_code}' --proto '=https' --max-redirs 0 \
            --connect-timeout 3 --max-time 5 --resolve "${dom}:443:127.0.0.1" "$url" 2>/dev/null)" || crc=$?
        if [[ "$crc" -eq 0 && "$code" == "200" ]]; then
            print_ok "GET ${url} through Caddy on this host answered 200 over a verified certificate"
            if ! command -v openssl >/dev/null 2>&1; then
                print_info "Certificate expiry: not checked (openssl not found)"
            else
                if command -v timeout >/dev/null 2>&1; then
                    cert="$(timeout 10 openssl s_client -connect 127.0.0.1:443 -servername "$dom" < /dev/null 2>/dev/null)"
                else
                    cert="$(openssl s_client -connect 127.0.0.1:443 -servername "$dom" < /dev/null 2>/dev/null)"
                fi
                end="$(printf '%s\n' "$cert" | openssl x509 -noout -enddate 2>/dev/null)"
                end="${end#notAfter=}"
                if [[ -z "$end" ]]; then
                    print_info "Certificate expiry: not checked (openssl could not read the certificate Caddy serves for ${dom})"
                elif printf '%s\n' "$cert" | openssl x509 -noout -checkend 1209600 >/dev/null 2>&1; then
                    print_ok "The certificate for ${dom} is valid until ${end}"
                else
                    print_warn "The certificate for ${dom} expires ${end}, within 14 days. Caddy renews it on its own, so renewal is failing: see journalctl -u caddy"
                fi
            fi
        elif [[ "$crc" -eq 0 && "${GW_ST_HEALTH:-}" != "true" ]]; then
            # Caddy answered over a verified certificate; the gateway behind it is
            # down, which gw_status has counted already.
            print_info "GET ${url} through Caddy on this host got HTTP ${code:-000}: the gateway behind Caddy does not answer (see above)"
        else
            fix="fix: bash setup-gateway.sh --status, and journalctl -u caddy"
            case "$crc" in
                0)  got="HTTP ${code:-000}" ;;
                7)  got="the connection was refused"
                    fix="fix: check that Caddy runs: systemctl status caddy" ;;
                28) got="no answer within 5 s" ;;
                35|51|53|54|58|59|60|64|66|77|80|82|83|90|91)
                    got="a TLS or certificate error (curl exit ${crc}), so Caddy has no valid certificate for ${dom}"
                    fix="Caddy gets one once the A record of ${dom} points at this host and TCP 80 and 443 reach it from anywhere; see journalctl -u caddy" ;;
                *)  got="curl exit ${crc}" ;;
            esac
            print_error "GET ${url} through Caddy on this host got ${got} instead of 200"
            print_info "$fix"
            (( ++HEALTH_ISSUES ))
        fi
    fi

    if [[ "$(id -u 2>/dev/null)" != "0" ]]; then
        print_info "Gateway firewall (ufw): not checked (reading ufw needs sudo)"
    elif ! have_fns ufw_installed ufw_active; then
        print_info "Gateway firewall (ufw): not checked (lib/common.sh ${COMMON_VERSION:-unknown} is older than this check-node.sh; run update-scripts.sh)"
    elif ! ufw_installed; then
        print_error "ufw is not installed, so this host has no firewall of its own; install it (sudo apt-get install ufw), then run: sudo bash firewall-setup.sh --enable"
        (( ++HEALTH_ISSUES ))
    elif ! ufw_active; then
        print_error "ufw is not active, so this host has no firewall rules in force; run: sudo bash firewall-setup.sh --enable (it keeps 80/tcp and 443/tcp open for Caddy)"
        (( ++HEALTH_ISSUES ))
    else
        # From Anywhere (the IPv4 rule): a rule for some sources only keeps the
        # public and the certificate authority out.
        ufw_out="$(ufw status 2>/dev/null)" || ufw_out=""
        for p in 80 443; do
            grep -qE "^${p}/tcp[[:space:]]+ALLOW([[:space:]]+IN)?[[:space:]]+Anywhere([[:space:]]|\$)" <<< "$ufw_out" \
                || missing="${missing:+${missing} and }${p}/tcp"
        done
        if [[ -z "$missing" ]]; then
            print_ok "ufw is active and allows 80/tcp and 443/tcp for Caddy"
        else
            print_error "ufw does not allow ${missing} from anywhere; Caddy needs TCP 80 and 443 open from anywhere to serve https://${dom:-<gateway name>}/ and renew its certificate; run: sudo bash firewall-setup.sh --enable"
            (( ++HEALTH_ISSUES ))
        fi
    fi
    print_info "Cloud firewall rules (security groups, firewall rules, NSGs) cannot be seen from this host: check that they let TCP 80 and 443 in from anywhere"
    return 0
}

# check_gateway_upstream -- the validator side of a worker gateway, run when
# .node-meta has GATEWAY_ALLOW_FROM (firewall-setup.sh --gateway-from) or
# GATEWAY_UPSTREAM (edit-config.sh --set gateway_upstream). ufw must let every
# listed source reach the RPC and health ports (tn_gateway_from_rules_ok; reading
# ufw needs root; the RPC port as tn_local_rpc_url has it) and, with
# GATEWAY_UPSTREAM set, keep every other address out (tn_gateway_ports_private:
# default deny, no allow from Anywhere). The RPC bind (--http.addr) and the --healthcheck bind must be
# 0.0.0.0 exactly when GATEWAY_UPSTREAM is set; without it a wildcard RPC bind is
# fine only behind the public-RPC Caddy block. node-info.yaml advertising an https
# RPC URL and no ws URL is reported; any other advertisement is information, and
# an issue on mainnet with GATEWAY_UPSTREAM set. Failures count in
# HEALTH_ISSUES; an older lib/common.sh skips the section with one line.
check_gateway_upstream() {
    local from="" up="" frc=0 urc=0 list rest s rpc_port launch rpc_bind="" brc=0 bind="" hb_port="" hrc=0 ni http ws open
    if ! have_fns tn_gateway_from_list tn_gateway_from_rules_ok tn_gateway_ports_private tn_node_health_bind \
            tn_node_launch_target tn_launch_flag_get tn_local_rpc_url; then
        from="$(meta_get GATEWAY_ALLOW_FROM 2>/dev/null || true)"
        up="$(meta_get GATEWAY_UPSTREAM 2>/dev/null || true)"
        [[ -n "${from}${up}" ]] || return 0
        echo ""
        print_warn "This node has gateway settings in .node-meta, but lib/common.sh ${COMMON_VERSION:-unknown} is older than this check-node.sh, so the gateway upstream checks were skipped. Run update-scripts.sh."
        return 0
    fi
    from="$(tn_gateway_from_list 2>/dev/null)" || frc=$?
    up="$(meta_get GATEWAY_UPSTREAM 2>/dev/null)" || urc=$?
    [[ $frc -eq 2 || $urc -eq 2 || -n "$from" || -n "$up" ]] || return 0
    echo ""
    print_step "Checking the gateway upstream (validator side)..."
    if [[ $frc -eq 2 || $urc -eq 2 ]]; then
        print_error "GATEWAY_ALLOW_FROM or GATEWAY_UPSTREAM is set more than once in .node-meta, so the gateway upstream was not checked. Remove the extra lines."
        (( ++HEALTH_ISSUES ))
        return 0
    fi

    # Firewall: every source in GATEWAY_ALLOW_FROM and GATEWAY_UPSTREAM (split
    # without globbing: the value may be hand-edited).
    list="$from"
    rest="${up},"
    while [[ -n "$rest" ]]; do
        s="${rest%%,*}"
        rest="${rest#*,}"
        [[ -n "$s" ]] || continue
        case ",${list}," in
            *",${s},"*) ;;
            *) list="${list:+${list},}${s}" ;;
        esac
    done
    # The RPC port as edit-config.sh and firewall-setup.sh read it.
    rpc_port="$(tn_local_rpc_url 2>/dev/null)" || rpc_port=""
    rpc_port="${rpc_port##*:}"
    rpc_port="${rpc_port%%/*}"
    if [[ "$(id -u 2>/dev/null)" != "0" ]]; then
        print_info "Gateway firewall rules: not checked (reading ufw needs sudo)"
    elif [[ ! "$rpc_port" =~ ^[0-9]+$ ]]; then
        print_error "Could not tell the node's RPC port (is RPC_PORT set more than once in .node-meta?), so the gateway firewall rules were not checked"
        (( ++HEALTH_ISSUES ))
    elif tn_gateway_from_rules_ok "$list" "$rpc_port" "$TN_KUMA_PORT"; then
        print_ok "ufw lets ${list} reach the RPC port ${rpc_port} and the health port ${TN_KUMA_PORT}"
    elif [[ "${TN_GATEWAY_FROM_MISSING:-}" == "ufw-inactive" ]]; then
        print_error "ufw is not active, so the gateway's rules are not in force; run: sudo bash firewall-setup.sh --enable --gateway-from ${list}"
        (( ++HEALTH_ISSUES ))
    else
        print_error "ufw has no rule 'allow from ${TN_GATEWAY_FROM_MISSING%% *} to any port ${TN_GATEWAY_FROM_MISSING##* } proto tcp'; run: sudo bash firewall-setup.sh --enable --gateway-from ${list}"
        (( ++HEALTH_ISSUES ))
    fi
    # With the binds on 0.0.0.0, nobody but the gateways may get in (the same
    # check edit-config.sh makes before it binds). ufw inactive is reported above.
    if [[ -n "$up" && "$(id -u 2>/dev/null)" == "0" && "$rpc_port" =~ ^[0-9]+$ ]] \
            && ! tn_gateway_ports_private "$rpc_port" "$TN_KUMA_PORT" \
            && [[ "${TN_GATEWAY_OPEN_FOUND:-}" != "ufw-inactive" ]]; then
        open="${TN_GATEWAY_OPEN_FOUND:-}"
        case "$open" in
            policy-*)     open="ufw's default policy for incoming traffic is ${open#policy-}, not deny or reject" ;;
            Anywhere" "*) open="ufw has a rule letting any address (Anywhere) in to port ${open#Anywhere }" ;;
        esac
        print_error "GATEWAY_UPSTREAM is ${up} and the RPC and health check listen on 0.0.0.0, but ${open}: more than the gateways can reach them; delete the open rule (sudo ufw status numbered, then sudo ufw delete <number>) or run: sudo bash firewall-setup.sh --enable --gateway-from ${list}"
        (( ++HEALTH_ISSUES ))
    fi

    # Binds: 0.0.0.0 exactly when GATEWAY_UPSTREAM is set. An absent --http.addr is
    # the node's default, 127.0.0.1.
    launch="$(_cn_launch_file 2>/dev/null)" || launch=""
    if [[ -z "$launch" || ! -r "$launch" ]]; then
        print_info "The node launch file is not readable, so the RPC and --healthcheck binds were not checked${launch:+ (run with sudo)}"
    else
        rpc_bind="$(tn_launch_flag_get "$launch" --http.addr 2>/dev/null)" || brc=$?
        case $brc in
            0) ;;
            1) rpc_bind="127.0.0.1" ;;
            *) rpc_bind="unknown" ;;
        esac
        bind="$(tn_node_health_bind 2>/dev/null)" || hrc=$?
        case $hrc in
            0) hb_port="${bind##*:}"; bind="${bind%:*}" ;;
            1) bind="none" ;;
            *) bind="unknown" ;;
        esac
        if [[ -n "$up" ]]; then
            if [[ "$rpc_bind" == "0.0.0.0" && "$bind" == "0.0.0.0" ]]; then
                print_ok "RPC and --healthcheck listen on 0.0.0.0 for the gateway at ${up}"
            else
                print_error "GATEWAY_UPSTREAM is ${up}, but the node's RPC listens on ${rpc_bind} and its --healthcheck on ${bind} (both must be 0.0.0.0); run: sudo bash edit-config.sh --set gateway_upstream=${up}"
                (( ++HEALTH_ISSUES ))
            fi
        else
            case "$rpc_bind" in
                0.0.0.0|::|"[::]")
                    if grep -qxF "# >>> tn-rpc >>>" "${TN_ROOT_PREFIX:-}/etc/caddy/Caddyfile" 2>/dev/null; then
                        print_info "RPC listens on ${rpc_bind}; the public-RPC Caddy block fronts it"
                    else
                        print_error "The node's RPC listens on ${rpc_bind} with no GATEWAY_UPSTREAM and no public-RPC Caddy block; make it private: run sudo bash edit-config.sh, choose 'RPC access', then '1) Private' (RPC on 127.0.0.1)"
                        (( ++HEALTH_ISSUES ))
                    fi
                    ;;
            esac
            if [[ "$bind" == "0.0.0.0" || "$bind" == "::" || "$bind" == "[::]" ]]; then
                print_error "The node's --healthcheck listens on ${bind} with no GATEWAY_UPSTREAM, and no edit-config.sh item changes it: set --healthcheck 127.0.0.1:${hb_port} on the node command in ${launch}, then restart the node"
                (( ++HEALTH_ISSUES ))
            elif [[ "$rpc_bind" != "0.0.0.0" && "$rpc_bind" != "::" && "$rpc_bind" != "[::]" ]]; then
                print_ok "RPC (${rpc_bind}) and --healthcheck (${bind}) are not on 0.0.0.0 (no GATEWAY_UPSTREAM)"
            fi
        fi
    fi

    # Advertisement: behind a gateway, worker 0 advertises the gateway's https URL
    # and no ws URL (install-caddy.sh --phase rpc-advertise writes exactly that).
    # On mainnet any other record breaks the forwarding of transactions to this
    # validator, so there it is an issue.
    ni="$(detect_data_dir 2>/dev/null)/node-info.yaml"
    if [[ ! -r "$ni" ]]; then
        print_info "node-info.yaml is not readable, so the advertised RPC URL was not checked"
    else
        read -r http ws <<< "$(advertised_rpc "$ni")"
        if [[ "$http" == https://* && "$ws" == "none" ]]; then
            print_ok "node-info.yaml advertises ${http} and no ws URL"
        elif [[ -n "$up" ]] && have_fns tn_detect_network \
                && [[ "$(tn_detect_network 2>/dev/null || true)" == "mainnet" ]]; then
            print_error "node-info.yaml advertises RPC ${http:-none}, ws ${ws:-none}; a mainnet validator behind a worker gateway must advertise the gateway's https URL and no ws URL, or transactions forwarded to it fail: run sudo bash install-caddy.sh --phase rpc-advertise --rpc-domain <gateway host>"
            (( ++HEALTH_ISSUES ))
        else
            print_info "node-info.yaml advertises RPC ${http:-none}, ws ${ws:-none}; behind a gateway it should advertise the gateway's https URL and no ws URL: run sudo bash install-caddy.sh --phase rpc-advertise --rpc-domain <gateway host>"
        fi
    fi
    return 0
}

# The P2P committee allowlist (firewall-setup.sh --p2p-committee): the state dir
# of tn-p2p-allow-sync (root 0700: config, status, the last-good program) and the
# timer that runs one sync every 5 minutes. check_p2p_committee reads its files
# key by key and never sources them.

# _cn_allow_kv KEY TEXT [config] -- print the value of the first KEY=VALUE line of
# TEXT when it matches the value grammar of tn-p2p-allow-sync's status file,
# [A-Za-z0-9._:-]* (as fw_allow_kv in firewall-setup.sh reads it), or with
# "config" that of its config file, which adds the commas and slashes of the port
# and source lists. rc 1 when there is no such line.
_cn_allow_kv() {
    local line re='^[A-Za-z0-9._:-]*$'
    [[ "${3:-}" != "config" ]] || re='^[A-Za-z0-9._:/,-]*$'
    while IFS= read -r line; do
        case "$line" in
            "$1"=*)
                line="${line#*=}"
                [[ "$line" =~ $re ]] || return 1
                printf '%s\n' "$line"
                return 0 ;;
        esac
    done <<< "${2:-}"
    return 1
}

# _cn_pos_int VALUE -- rc 0 when VALUE is a decimal number above 0 (at most 12
# digits, a unix time or a duration in seconds, so arithmetic on it cannot
# overflow).
_cn_pos_int() {
    [[ "${1:-}" =~ ^[0-9]{1,12}$ ]] && (( 10#$1 > 0 ))
}

# _cn_allow_run DIR ARG... -- TN_P2P_ALLOW_BIN --state-dir DIR ARG..., as
# fw_allow_run in firewall-setup.sh runs it: stdin closed, no file descriptor
# above 2, no TN_BLS_PASSPHRASE. Its stdout and stderr (the log lines) both go to
# stdout. rc is the tool's.
_cn_allow_run() {
    local dir="$1"
    shift
    (
        unset TN_BLS_PASSPHRASE 2>/dev/null || true
        _tn_exec_closed "$TN_P2P_ALLOW_BIN" --state-dir "$dir" "$@"
    ) < /dev/null 2>&1
}

# _cn_fw_p2p_ports -- the node's P2P ports, comma-joined in order, as
# firewall-setup.sh lists them ("p2p_ports" of --json --status, which is
# fw_p2p_ports): the P2P_PORTS value fw_allow_write_config writes. Asking the
# script keeps one rule for the ports the node binds. rc 1 when it is missing,
# fails or lists none.
_cn_fw_p2p_ports() {
    local tool="${SCRIPT_DIR}/firewall-setup.sh" json="" inner list=""
    local re='"p2p_ports":[[]([^]]*)[]]' port_re='"port":([0-9]+)'
    [[ -r "$tool" ]] || return 1
    if command -v timeout >/dev/null 2>&1; then
        json="$(timeout 20 bash "$tool" --json --status < /dev/null 2>/dev/null | tail -n 1)" || true
    else
        json="$(bash "$tool" --json --status < /dev/null 2>/dev/null | tail -n 1)" || true
    fi
    [[ "$json" =~ $re ]] || return 1
    inner="${BASH_REMATCH[1]}"
    while [[ "$inner" =~ $port_re ]]; do
        list="${list:+${list},}${BASH_REMATCH[1]}"
        inner="${inner#*"${BASH_REMATCH[0]}"}"
    done
    [[ -n "$list" ]] || return 1
    printf '%s\n' "$list"
}

# _cn_src_join LIST -- P2P_ALLOW_FROM as .node-meta holds it, written the way
# fw_allow_write_config writes it to the config: split at commas, blanks
# dropped, joined with commas.
_cn_src_join() {
    local s out=""
    local -a parts=()
    IFS=, read -r -a parts <<< "${1:-}" || true
    for s in ${parts[@]+"${parts[@]}"}; do
        s="${s//[[:space:]]/}"
        [[ -z "$s" ]] || out="${out:+${out},}${s}"
    done
    printf '%s\n' "$out"
}

# check_p2p_committee -- the P2P committee allowlist, when P2P_COMMITTEE=on in
# .node-meta; silent when it is off and when all is well. One failure, naming the
# rerun of --p2p-committee off, and nothing else checked, when the sync timer's
# unit file is gone (an off that did not finish). A failure when
# tn-p2p-allow-sync is missing, when nftables has no table inet tn_p2p_allow (P2P
# is then open to every source), when `tn-p2p-allow-sync check` finds an address
# of the current committee missing from the allow sets (at most five named), and
# when that check fails (its reason named). A warning when the sync timer is not
# enabled and active; when the new-flow limit table inet tn_p2p is loaded as well;
# at once when the last run in the status file failed (RESULT=error, its
# STALE_REASON named) and when systemd's last run of the sync unit failed (a
# Result other than success); at once for a STALE_REASON that needs the
# operator (rpc-method-missing, snapshot-version-*, state-invalid) and for
# epoch-regressed, which clears by itself once the node catches up; for any other
# STALE_REASON when the last good sync is older than 2 epochs (the epoch duration
# from the node's tn_getCurrentEpochInfo, else EPOCH_DURATION in the status file,
# else 21600 s), with STALE_SINCE; for committee keys whose records list other
# addresses than their multiaddrs (at most five named); and when the tool's config no longer matches RPC_PORT in
# .node-meta, the node's P2P ports or P2P_ALLOW_FROM. An info line when the check
# cannot judge (exit 3). Only the failures count in HEALTH_ISSUES; the warnings,
# the at-once ones included, never do, like check-node's other warn-only lines, so
# a node whose every sync fails can still end with "All checks passed" below its
# warning (the allowlist keeps its last-good set, and a committee address it then
# lacks is the failure).
check_p2p_committee() {
    local dir meta mode rc=0 fix bin_ok=1 tables="" loaded=unknown st="" cfg=""
    local result reason since base dur line now age out crc res w verdict mtotal xtotal
    local ushow ures ustat why unit left kept
    local miss="" mism="" nmiss=0 nmism=0 named_miss=0 named_mism=0 tok="" l v have want drift=""
    local reason_re=' reason=([A-Za-z0-9._:-]+) '
    local -a words=()
    dir="${TN_ROOT_PREFIX:-}/var/lib/telcoin-p2p-allow"
    fix="sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee sync"
    meta="$(node_meta_path 2>/dev/null || true)"
    if [[ -n "$meta" && -f "$meta" && ! -r "$meta" ]]; then
        [[ ! -d "$dir" ]] || print_info "P2P committee allowlist not checked: ${meta} is readable by root only (run with sudo)."
        return 0
    fi
    mode="$(meta_get P2P_COMMITTEE 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_warn "P2P_COMMITTEE is set more than once in ${meta}; the P2P committee allowlist was not checked (remove the extra lines)."
        return 0
    fi
    [[ "$mode" == "on" ]] || return 0
    if ! have_fns _tn_exec_closed tn_local_rpc_url || [[ -z "${TN_P2P_ALLOW_BIN:-}" ]]; then
        CN_SKIPPED_CHECKS="${CN_SKIPPED_CHECKS:-} check_p2p_committee"
        return 0
    fi
    if [[ -e "$dir" ]] && { [[ ! -r "$dir" ]] || [[ ! -x "$dir" ]]; }; then
        print_info "P2P committee allowlist not checked: ${dir} is readable by root only (run with sudo)."
        return 0
    fi

    # on writes the timer unit before it records P2P_COMMITTEE=on and off removes
    # it first, so the mode on without it is an off that did not finish: only a
    # rerun of off finishes it, and a sync refuses.
    unit="${TN_ROOT_PREFIX:-}/etc/systemd/system/telcoin-p2p-allow-sync.timer"
    if [[ ! -e "$unit" && ! -L "$unit" ]]; then
        left="nft could not list the tables, so whether table inet tn_p2p_allow is still loaded was not checked"
        if command -v nft >/dev/null 2>&1 && tables="$(nft list tables < /dev/null 2>/dev/null)"; then
            if grep -qx 'table inet tn_p2p_allow' <<< "$tables"; then
                left="table inet tn_p2p_allow is still loaded, so the P2P ports drop every source it does not list"
            else
                left="the table is gone, so the P2P ports take what ufw admits"
            fi
        fi
        print_error "P2P committee mode is on in .node-meta, but a --p2p-committee off did not finish (the allowlist timer is gone; ${left})."
        print_info "  Fix: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee off  (finishes the off)"
        (( ++HEALTH_ISSUES ))
        return 0
    fi

    if [[ ! -f "$TN_P2P_ALLOW_BIN" || ! -x "$TN_P2P_ALLOW_BIN" ]]; then
        print_error "P2P committee mode is on, but its sync tool ${TN_P2P_ALLOW_BIN} is missing, so nothing keeps the allowlist in step with the committee."
        print_info "  Fix: ${fix}  (reinstalls the pinned tn-p2p-allow-sync)"
        (( ++HEALTH_ISSUES ))
        bin_ok=0
    fi

    rc=0
    if command -v nft >/dev/null 2>&1; then
        tables="$(nft list tables < /dev/null 2>/dev/null)" || rc=$?
    else
        rc=127
    fi
    if [[ $rc -ne 0 ]]; then
        print_warn "P2P committee allowlist: nft could not list the nftables tables (exit ${rc}), so table inet tn_p2p_allow was not checked."
    elif grep -qx 'table inet tn_p2p_allow' <<< "$tables"; then
        loaded=yes
    else
        loaded=no
        print_error "P2P committee mode is on, but nftables has no table inet tn_p2p_allow: P2P is open to every source."
        print_info "  Fix: ${fix}  (loads the allowlist again)"
        (( ++HEALTH_ISSUES ))
    fi
    if [[ $rc -eq 0 ]] && grep -qx 'table inet tn_p2p' <<< "$tables"; then
        print_warn "P2P committee mode is on, but the new-flow limit table inet tn_p2p is loaded as well: committee mode removes it, since a source the allowlist accepts still passes through the limit chain."
        print_info "  Fix: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --enable  (in committee mode it removes the limit and its boot copy)"
    fi

    if ! systemctl is-enabled telcoin-p2p-allow-sync.timer >/dev/null 2>&1 \
        || ! systemctl is-active telcoin-p2p-allow-sync.timer >/dev/null 2>&1; then
        print_warn "P2P committee allowlist: telcoin-p2p-allow-sync.timer is not enabled and active, so the allowlist no longer follows the committee."
        print_info "  Fix: ${fix}"
    fi

    # The last run, from the status file the tool writes after every run that
    # reached a decision: a reason that needs the operator is said at once, a
    # failed run (RESULT=error) at once with its reason, and any other stale run
    # once the last good sync is older than 2 epochs.
    if [[ -f "${dir}/status" && ! -L "${dir}/status" ]]; then
        st="$(cat -- "${dir}/status" 2>/dev/null)" || st=""
    fi
    result="$(_cn_allow_kv RESULT "$st")" || result=""
    reason="$(_cn_allow_kv STALE_REASON "$st")" || reason=""
    since="$(_cn_allow_kv STALE_SINCE "$st")" || since=""
    _cn_pos_int "$since" || since=""
    case "${result}/${reason}" in
        */rpc-method-missing)
            print_warn "P2P committee allowlist (rpc-method-missing): this node release lacks tn_admissionSnapshot, or tn is not in its --http.api; update the node or add tn to --http.api. Until then the allowlist keeps its last-good set."
            print_info "  Fix: sudo bash ${SCRIPT_DIR}/update-node.sh  (a release that serves it), or put tn back in the node's --http.api; the next timer sync then clears it" ;;
        */snapshot-version-*)
            print_warn "P2P committee allowlist: the node serves admission snapshot version ${reason#snapshot-version-}, which the installed tn-p2p-allow-sync does not read, so the allowlist keeps its last-good set; that does not clear on its own."
            print_info "  Fix: bash ${SCRIPT_DIR}/update-scripts.sh, then ${fix}  (installs the tool the new scripts pin)" ;;
        */epoch-regressed)
            print_warn "P2P committee allowlist: the node reports an epoch below the one the allowlist was built from (epoch-regressed${since:+, stale since $(utc_time "$since")}), so the allowlist keeps its last-good set. It clears by itself once the node's tracked epoch is back at or above the applied one (after a startup record-sync replay)."
            print_info "  If it persists past 2 epochs: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee off, then --p2p-committee on  (the allowlist starts again from the node's snapshot)" ;;
        */state-invalid)
            print_warn "P2P committee allowlist: tn-p2p-allow-sync cannot read its own state.json (state-invalid), so every sync fails and the loaded allowlist no longer follows the committee; that does not clear on its own."
            print_info "  Fix: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee off, then --p2p-committee on  (the allowlist starts again from the node's snapshot)" ;;
        error/*)
            why="$reason"
            [[ -z "$since" ]] || why="${why:+${why}, }failing since $(utc_time "$since")"
            print_warn "P2P committee allowlist: its last sync failed${why:+ (${why})}, so it keeps its last-good set until a sync succeeds."
            case "$reason" in
                config-invalid) print_info "  Fix: ${fix}  (rewrites its config)" ;;
                *) print_info "  Why: journalctl -u telcoin-p2p-allow-sync.service -n 20; sync now: ${fix}" ;;
            esac ;;
        *)
            base="$(_cn_allow_kv LAST_GOOD "$st")" || base=""
            _cn_pos_int "$base" || base="$since"
            if [[ -n "$base" ]]; then
                dur=""
                if have_fns tn_epoch_info && [[ "${LOCAL_RPC_MODE:-}" != "DOWN" ]] \
                    && line="$(tn_epoch_info "${RPC_URL:-}" "" 5 2>/dev/null)"; then
                    read -r _ _ dur _ <<< "$line"
                fi
                _cn_pos_int "$dur" || dur="$(_cn_allow_kv EPOCH_DURATION "$st")" || dur=""
                _cn_pos_int "$dur" || dur=21600
                now="$(date +%s)"
                age=$(( now - 10#$base ))
                (( age > 0 )) || age=0
                if (( age > 2 * 10#$dur )); then
                    print_warn "P2P committee allowlist is stale: no good sync for $(fmt_secs "$age"), more than 2 epochs of $(fmt_secs "$((10#$dur))")${since:+; failing since $(utc_time "$since")}${reason:+ (${reason})}. It keeps its last-good set, so it no longer follows the committee."
                    print_info "  Why: journalctl -t tn-p2p-allow -n 20; sync now: ${fix}"
                fi
            fi ;;
    esac

    # A floor the last capture kept (firewall-setup.sh writes floor-notes): addresses
    # that none of the floor's source files names now stay allowed until the operator
    # drops them, so a validator or hub that left is said every time, not only by the
    # resync that kept it.
    if [[ -f "${dir}/floor-notes" && ! -L "${dir}/floor-notes" ]]; then
        kept="$(_cn_allow_kv KEPT "$(cat -- "${dir}/floor-notes" 2>/dev/null)" config)" || kept=""
        [[ "$kept" =~ ^[A-Za-z0-9._:,-]*$ ]] || kept=""
        if [[ -n "$kept" ]]; then
            print_warn "P2P committee allowlist: the floor keeps ${kept//,/ }, which none of its source files (bootstrap-peers.yaml, the genesis committee.yaml, trusted-nodes.yaml) names now, so they stay allowed."
            print_info "  If they left on purpose: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee sync --accept-floor-shrink  (after removing them from the peers and trusted nodes maps); if a data dir is not mounted, mount it and run: ${fix}"
        fi
    fi

    # The sync unit's last run, as systemd saw it. A timer run can fail without
    # a status to show for it (in the unit's sandbox before the tool starts, on
    # an unsafe state dir, without nft); exit 3 and 4 are the unit's
    # SuccessExitStatus, so systemd counts them as success. A failed run the
    # status file names (RESULT=error) was said above.
    if [[ "$result" != "error" ]]; then
        ushow="$(systemctl show -p Result -p ExecMainStatus telcoin-p2p-allow-sync.service < /dev/null 2>/dev/null)" || ushow=""
        ures="$(_cn_allow_kv Result "$ushow")" || ures=""
        ustat="$(_cn_allow_kv ExecMainStatus "$ushow")" || ustat=""
        case "${ures}:${ustat}" in
            :*|success:*|exit-code:0|exit-code:3|exit-code:4) ;;
            *)
                case "$ures" in
                    exit-code) why="it exited with status ${ustat:-unknown}" ;;
                    signal|core-dump) why="it was killed by signal ${ustat:-unknown}" ;;
                    *) why="systemd result ${ures}" ;;
                esac
                print_warn "P2P committee allowlist: the last run of telcoin-p2p-allow-sync.service failed (${why}), so the allowlist keeps its last-good set until a sync succeeds."
                print_info "  Why: journalctl -u telcoin-p2p-allow-sync.service -n 20; sync now: ${fix}" ;;
        esac
    fi

    # Consistency: every current committee address of the node's snapshot in the
    # live allow sets. Without the binary or the table the lines above said it.
    if [[ $bin_ok -eq 1 && "$loaded" == "yes" ]]; then
        crc=0
        out="$(_cn_allow_run "$dir" check)" || crc=$?
        res=""
        while IFS= read -r l; do
            l="${l#<[0-9]>}"
            case "$l" in
                "missing "*)
                    # at most five named, however many lines the tool prints
                    v="${l#missing }"
                    if [[ "$v" =~ ^[0-9A-Fa-f.:]{2,45}$ ]]; then
                        if (( named_miss < 5 )); then
                            miss="${miss:+${miss}, }${v}"
                            named_miss=$(( named_miss + 1 ))
                        fi
                        nmiss=$(( nmiss + 1 ))
                    fi ;;
                "mismatch 0x"*)
                    v="${l#mismatch }"
                    if [[ "$v" =~ ^0x[0-9a-f]{16}$ ]]; then
                        if (( named_mism < 5 )); then
                            mism="${mism:+${mism}, }${v}"
                            named_mism=$(( named_mism + 1 ))
                        fi
                        nmism=$(( nmism + 1 ))
                    fi ;;
                result=*)
                    res="$l" ;;
                "error "*"reason="*|"stale "*"reason="*)
                    if [[ -z "$tok" && " ${l} " =~ $reason_re ]]; then
                        tok="${BASH_REMATCH[1]}"
                    fi ;;
            esac
        done <<< "$out"
        verdict="" mtotal="" xtotal=""
        read -r -a words <<< "$res" || true
        for w in ${words[@]+"${words[@]}"}; do
            case "$w" in
                result=*) verdict="${w#result=}" ;;
                missing_total=*) mtotal="${w#missing_total=}" ;;
                mismatch_total=*) xtotal="${w#mismatch_total=}" ;;
            esac
        done
        [[ "$mtotal" =~ ^[0-9]{1,9}$ ]] || mtotal="$nmiss"
        [[ "$xtotal" =~ ^[0-9]{1,9}$ ]] || xtotal="$nmism"
        case "${crc}:${verdict}" in
            0:ok) ;;
            1:missing)
                (( 10#$mtotal <= named_miss )) || miss="${miss}, and $(( 10#$mtotal - named_miss )) more"
                print_error "P2P committee allowlist lacks ${mtotal} address(es) of the current committee (${miss:-none named}): P2P packets from them are dropped."
                print_info "  Fix: ${fix}"
                (( ++HEALTH_ISSUES )) ;;
            1:absent)
                print_error "P2P committee mode is on, but tn-p2p-allow-sync check finds no table inet tn_p2p_allow: P2P is open to every source."
                print_info "  Fix: ${fix}  (loads the allowlist again)"
                (( ++HEALTH_ISSUES )) ;;
            1:dormant)
                # `flags dormant` set on the table by hand; a sync re-applies
                # the program, which declares the table without flags.
                print_error "P2P committee mode is on, but tn-p2p-allow-sync check finds table inet tn_p2p_allow dormant (set by hand): it enforces nothing, and P2P is open to every source until a sync applies it again."
                if (( 10#$mtotal > 0 )); then
                    (( 10#$mtotal <= named_miss )) || miss="${miss}, and $(( 10#$mtotal - named_miss )) more"
                    print_info "  It also lacks ${mtotal} address(es) of the current committee (${miss:-none named}), which the sync adds back."
                fi
                print_info "  Fix: ${fix}  (applies the allowlist again, which wakes the table)"
                (( ++HEALTH_ISSUES )) ;;
            3:behind)
                print_info "P2P committee allowlist not compared with the committee: the last sync is behind the snapshot (a newer epoch, or an address it never held), which the next sync catches up." ;;
            3:*)
                print_info "P2P committee allowlist not compared with the committee: the node's admission snapshot cannot be used now${tok:+ (${tok})}." ;;
            *)
                tok="${tok:+reason ${tok}}"
                [[ -n "$tok" ]] || tok="exit ${crc}"
                print_error "P2P committee allowlist consistency check failed: tn-p2p-allow-sync check ended with ${tok}."
                print_info "  Fix: ${fix}  (rewrites its config and state dir); details: journalctl -t tn-p2p-allow -n 20"
                (( ++HEALTH_ISSUES )) ;;
        esac
        if [[ -n "$mism" && ( $crc -eq 0 || $crc -eq 1 ) ]]; then
            (( 10#$xtotal <= named_mism )) || mism="${mism}, and $(( 10#$xtotal - named_mism )) more"
            print_warn "P2P committee allowlist: ${xtotal} committee key(s) have node records that list other addresses than the ones this node knows them by (${mism}); the allowlist admits both."
        fi
    fi

    # Drift: the config the tool reads against what the scripts would write now.
    if [[ -f "${dir}/config" && ! -L "${dir}/config" ]]; then
        cfg="$(cat -- "${dir}/config" 2>/dev/null)" || cfg=""
    fi
    [[ -n "$cfg" ]] || return 0
    if want="$(tn_local_rpc_url)"; then
        want="${want##*:}"
        have="$(_cn_allow_kv RPC_PORT "$cfg" config)" || have="(none)"
        [[ "$have" == "$want" ]] || drift="${drift}  RPC_PORT: ${have} in the config, ${want} in .node-meta"$'\n'
    fi
    if want="$(_cn_fw_p2p_ports)"; then
        have="$(_cn_allow_kv P2P_PORTS "$cfg" config)" || have="(none)"
        [[ "$have" == "$want" ]] || drift="${drift}  P2P_PORTS: ${have} in the config, ${want} on the node"$'\n'
    else
        print_info "P2P committee allowlist: its P2P ports were not compared with the node's (firewall-setup.sh --json --status listed none)."
    fi
    rc=0
    v="$(meta_get P2P_ALLOW_FROM)" || rc=$?
    if [[ $rc -ne 2 ]]; then
        want="$(_cn_src_join "$v")"
        have="$(_cn_allow_kv P2P_ALLOW_FROM "$cfg" config)" || have="(none)"
        [[ "$have" == "$want" ]] || drift="${drift}  P2P_ALLOW_FROM: ${have:-empty} in the config, ${want:-empty} in .node-meta"$'\n'
    fi
    if [[ -n "$drift" ]]; then
        print_warn "The P2P committee allowlist config no longer matches this node (a change that skipped its resync):"
        printf '%s' "$drift"
        print_info "  Fix: ${fix}  (rewrites the config)"
    fi
    return 0
}

# =============================================================================
# REPORT HEADER
# =============================================================================

# This run's private temp directory, made once with mktemp -d so two concurrent
# runs never share a file, and removed on exit (signals included) by
# check_node_cleanup. It holds the local RPC probe's response body and the wss
# probe's header files. A directory rather than a file: a probe still running
# after a signal cannot recreate anything once the directory is gone. /tmp is
# the fallback when TMPDIR names a missing or read-only directory. An EXIT trap
# set before this point keeps running after ours; sourcing lib/common.sh sets
# none today.
CN_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/check-node.XXXXXX" 2>/dev/null \
    || mktemp -d /tmp/check-node.XXXXXX 2>/dev/null || true)"
RPC_BODY_TMP=""
[[ -z "$CN_TMP_DIR" ]] || RPC_BODY_TMP="${CN_TMP_DIR}/rpc-body"
CN_PREV_EXIT_TRAP=""
if [[ -n "$(trap -p EXIT)" ]]; then
    eval "set -- $(trap -p EXIT)"
    CN_PREV_EXIT_TRAP="${3:-}"
fi
trap check_node_cleanup EXIT

# The local RPC is probed before the header: when .node-meta does not say which
# network this node is on, its chain id decides which network RPC to compare with.
LOCAL_CHAIN_ID=""
LOCAL_RPC_MODE=""
if [[ "$CN_GATEWAY_ONLY" != "true" ]]; then
    read -r LOCAL_RPC_MODE LOCAL_CHAIN_ID <<< "$(probe_local_rpc "$RPC_URL")"
    resolve_network
fi

print_header "Telcoin Network Node Health Check  v${SCRIPT_VERSION}"
if [[ "$CN_GATEWAY_ONLY" == "true" ]]; then
    print_info "No Telcoin node on this server, only a worker gateway: the node sections are skipped."
else
    print_info "Service:      ${SERVICE_NAME}"
    print_info "Local RPC:    ${RPC_URL}"
    if [[ -n "$NODE_NETWORK" ]]; then
        print_info "Network:      ${NODE_NETWORK} (chain ${EXPECTED_CHAIN_ID}, from ${NETWORK_SRC}${NETWORK_NOTE:+; ${NETWORK_NOTE}})"
    else
        print_info "Network:      unknown (${NETWORK_NOTE:-not recorded}; any Telcoin chain id is accepted)"
    fi
    [[ -z "$NETWORK_RPC_LABEL" ]] || print_info "Network RPC:  ${NETWORK_RPC_LABEL}"
fi
print_info "Time:        $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
if ! version_gte "${COMMON_VERSION:-0}" "2.0.0"; then
    print_warn "lib/common.sh ${COMMON_VERSION:-unknown} is older than 2.0.0: checks that need its newer helpers are skipped. Run update-scripts.sh."
fi
echo ""

# Sections 1-7 check the node. A host with only a worker gateway skips them
# without a line each (the header said so once); the fi before section 8 ends it.
if [[ "$CN_GATEWAY_ONLY" != "true" ]]; then
# =============================================================================
# 1. SERVICE STATUS
# =============================================================================
print_step "Checking systemd service..."
if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
    print_ok "Service '${SERVICE_NAME}' is running"
    CN_SERVICE_ACTIVE=true
    uptime_line=$(systemctl show "$SERVICE_NAME" --property=ActiveEnterTimestamp 2>/dev/null | cut -d= -f2-)
    [[ -n "$uptime_line" ]] && print_info "Running since: ${uptime_line}"
    # Restart-loop check: more than 5 restarts is an issue, not a note.
    n_restarts=$(systemctl show "$SERVICE_NAME" --property=NRestarts 2>/dev/null | cut -d= -f2)
    CN_RESTARTS="$n_restarts"
    if [[ -n "$n_restarts" ]] && (( n_restarts > 5 )); then
        print_warn "Service has restarted ${n_restarts} times -- check logs for crash loop"
        (( ++HEALTH_ISSUES ))
    fi
else
    print_error "Service '${SERVICE_NAME}' is NOT running"
    print_info "  Start it: systemctl start ${SERVICE_NAME}"
    print_info "  Logs:     journalctl -u ${SERVICE_NAME} --no-pager -n 30"
    (( ++HEALTH_ISSUES ))
fi
report_legacy_observer_flag
report_node_config
# The node's own authority id and execution address (tn_info, else node-info.yaml),
# checked against VALIDATOR_ADDRESS in .node-meta before anything relies on either.
resolve_identity
report_address_mismatch
# Hardening checks. Each function lands with its own package; a missing one is skipped.
for _hc in check_bls_cleartext check_update_lock check_ownership_layout check_unit_environ \
           check_unit_sandbox check_health_score check_healthcheck_on_mainnet check_p2p_committee check_alerts; do
    have_fns "$_hc" && "$_hc"
done
unset _hc
cn_report_skipped

# =============================================================================
# 2. LOCAL RPC PROBE (probed before the report header; rendered here)
# =============================================================================
print_step "Probing local RPC..."
case "$LOCAL_RPC_MODE" in
    HEALTHY)
        print_ok "Local RPC responds to eth_chainId"
        # Sanity-check the chain ID against the network in .node-meta. A node
        # configured for a different network (wrong genesis, copy-pasted
        # config) would otherwise pass every downstream check while comparing
        # against the wrong network. Without a recorded network any Telcoin
        # chain id passes: testnet 2017, mainnet 731, devnet 32285.
        if [[ -n "$LOCAL_CHAIN_ID" ]]; then
            chain_dec=$(hex_to_dec "$LOCAL_CHAIN_ID")
            chain_net="$(chain_network "$chain_dec")"
            if [[ "$NETWORK_SRC" == ".node-meta" ]]; then
                if [[ "$chain_dec" == "$EXPECTED_CHAIN_ID" ]]; then
                    print_info "  Chain ID:        ${LOCAL_CHAIN_ID} (${chain_dec} -- ${NODE_NETWORK})"
                else
                    print_error "Chain ID mismatch: ${LOCAL_CHAIN_ID} (${chain_dec}${chain_net:+ -- ${chain_net}}) -- .node-meta says ${NODE_NETWORK} (chain ${EXPECTED_CHAIN_ID})"
                    print_info "  Node may be configured for the wrong network."
                    (( ++HEALTH_ISSUES ))
                fi
            elif [[ -n "$chain_net" ]]; then
                print_info "  Chain ID:        ${LOCAL_CHAIN_ID} (${chain_dec} -- ${chain_net})"
                print_info "  Any Telcoin chain id is accepted: ${NETWORK_NOTE:-no network recorded}."
            else
                print_error "Chain ID ${LOCAL_CHAIN_ID} (${chain_dec}) is not a Telcoin network (testnet ${TESTNET_CHAIN_ID}, mainnet ${MAINNET_CHAIN_ID}, devnet ${DEVNET_CHAIN_ID})"
                print_info "  Node may be configured for the wrong network."
                (( ++HEALTH_ISSUES ))
            fi
        fi
        ;;
    SLOW)
        print_warn "Local RPC is responding but slow (>6s) -- node may be under load"
        ;;
    DISABLED)
        # An unreadable local RPC is an issue: the execution checks below
        # cannot run, so the report cannot call the node healthy.
        print_warn "Local RPC reachable but eth_chainId is disabled or filtered"
        print_info "(This is normal if --http is off, or nginx is filtering methods)"
        (( ++HEALTH_ISSUES ))
        ;;
    DOWN)
        print_warn "Local RPC not reachable at ${RPC_URL}"
        print_info "(Expected if the node runs without --http; pass --rpc <URL> if it listens elsewhere)"
        (( ++HEALTH_ISSUES ))
        ;;
esac

# =============================================================================
# 3. NETWORK STATE (ground truth)
# =============================================================================
NETWORK_OK=false
if [[ "$QUERY_NETWORK" == "true" ]]; then
    print_step "Querying network consensus state (${NETWORK_RPC})..."
    CH_ERROR=""
    # An endpoint serving another chain is warned about by check_network_chain
    # and not compared with; that is the endpoint's problem, not the node's.
    check_network_chain
    if [[ "$NETWORK_WRONG_CHAIN" == "true" ]]; then
        :
    elif fetch_consensus_header "$NETWORK_RPC" 15; then
        NETWORK_OK=true
        NET_BLOCK="$CH_BLOCK"
        NET_TS="$CH_TS"
        NET_EPOCH="$CH_EPOCH"
        NET_AUTHORS="$CH_AUTHORS"
        NET_REPS="$CH_REPS"
        NOW=$(date +%s)
        NET_AGE=$(( NOW - NET_TS ))
        print_ok "Network consensus current"
        # Distinct authors of the latest commit's headers, not the committee size
        # (§5.5 prints that from the chain).
        commit_authors=$(echo "$NET_AUTHORS" | wc -w | tr -d ' ')
        print_info "Network: block ${NET_BLOCK} · epoch ${NET_EPOCH} · ${commit_authors} authors in the latest commit · commit $(fmt_age "$NET_AGE")"
        if (( NET_AGE > STALE_THRESHOLD_SECONDS )); then
            print_warn "Network commit is older than ${STALE_THRESHOLD_SECONDS}s -- network may be quiet"
        fi
    else
        print_warn "Could not reach network RPC: ${CH_ERROR:-no response}"
        print_info "Skipping network-comparison checks. Use --no-network to silence this."
        # An unreachable network RPC is a real issue on a node that should be
        # comparing itself to the network -- otherwise §4/§6/§7 silently skip
        # and the §10 verdict no longer has the ground truth it needs.
        NETWORK_PROBE_FAILED=true
        (( ++HEALTH_ISSUES ))
    fi
else
    print_info "Network query skipped (${NETWORK_SKIP_WHY})"
fi

# =============================================================================
# 4. LOCAL CONSENSUS STATE (if local RPC is up)
# =============================================================================
LOCAL_CONSENSUS_OK=false
# Authors and reputation of the latest commit the local node has seen; §6 uses
# them when the network RPC is unavailable.
LOC_AUTHORS=""
LOC_REPS=""
if [[ "$LOCAL_RPC_MODE" == "HEALTHY" ]] || [[ "$LOCAL_RPC_MODE" == "SLOW" ]]; then
    print_step "Querying local consensus state..."
    CH_ERROR=""
    if fetch_consensus_header "$RPC_URL" 8; then
        LOCAL_CONSENSUS_OK=true
        LOC_BLOCK="$CH_BLOCK"
        LOC_TS="$CH_TS"
        LOC_EPOCH="$CH_EPOCH"
        LOC_AUTHORS="$CH_AUTHORS"
        LOC_REPS="$CH_REPS"
        NOW=$(date +%s)
        LOC_AGE=$(( NOW - LOC_TS ))

        # block==0 -> fully stalled; stale commit timestamp -> not tracking tip.
        # NOTE: this section confirms the node is TRACKING the latest consensus
        # tip -- it does NOT prove the node has PROCESSED up to that tip. The
        # node can track a fresh tip (so this looks "current") while its
        # execution layer is thousands of blocks behind. The authoritative
        # sync signal is the EVM execution lag in section 5, not this.
        CN_TIP_AGE="$LOC_AGE"
        if (( LOC_BLOCK == 0 )); then
            print_error "Local consensus block is 0 -- node is FULLY STALLED"
            (( ++HEALTH_ISSUES ))
        elif (( LOC_AGE > STALE_THRESHOLD_SECONDS )); then
            # Local consensus tip is older than the threshold. A node that is
            # state-syncing lags the live tip too, so the operator reads this
            # with the §5 state-sync data, but a stale tip is an issue: the
            # node is not following its network right now.
            CN_TIP_STALE=true
            print_warn "Consensus tip: block ${LOC_BLOCK} ($(fmt_age "$LOC_AGE")) -- older than ${STALE_THRESHOLD_SECONDS}s threshold"
            (( ++HEALTH_ISSUES ))
        else
            print_ok "Consensus tip tracked: block ${LOC_BLOCK} ($(fmt_age "$LOC_AGE"))"
        fi
        print_info "  Local epoch:     ${LOC_EPOCH}"

        # Tip match vs network. This only confirms the node sees the same tip
        # as the network -- it is NOT a measure of catch-up progress.
        if [[ "$NETWORK_OK" == "true" ]]; then
            lag=$(( NET_BLOCK - LOC_BLOCK ))
            # This is the CONSENSUS tip delta only -- it doesn't reflect EVM
            # catch-up progress (the authoritative signal is §5's EVM lag). So
            # all branches are info-only; the §10 verdict reads HEALTH_ISSUES
            # and CATCHING_UP, neither of which this section sets.
            if (( lag < -5 )); then
                print_info "  Tip vs network:  local tip ahead by $(( -lag )) (clock/routing skew)"
            elif (( lag > 100 )); then
                print_info "  Tip vs network:  ${lag} blocks behind on the tracked tip (see EVM state below for catch-up)"
            else
                print_ok "  Tip vs network:  matched (delta ${lag}) -- tracking the network tip"
            fi
            if [[ "$LOC_EPOCH" != "$NET_EPOCH" ]]; then
                print_warn "  Epoch mismatch:  local=${LOC_EPOCH} network=${NET_EPOCH}"
            fi
        fi
    else
        print_warn "Could not query local consensus: ${CH_ERROR:-no response}"
        if [[ "$LOCAL_RPC_MODE" == "HEALTHY" ]]; then
            print_info "  eth_chainId works but tn_latestConsensusHeader does not"
            print_info "  -- this node may be running an older binary"
        fi
    fi
    # Live consensus role (tn_nodeMode), kept in LOCAL_NODE_MODE: §5.5 warns when a
    # committee member reports Observer, and §6 reads it when membership is unknown.
    fetch_node_mode "$RPC_URL"
else
    print_info "Skipping local consensus query (local RPC ${LOCAL_RPC_MODE})"
fi

# =============================================================================
# 5. EVM EXECUTION STATE (block + advancement + sync)
# The execution lag is the AUTHORITATIVE sync signal (per Telcoin dev guidance).
# Network execution block is read by calling eth_blockNumber DIRECTLY on the
# network RPC -- NOT derived from latest_execution_block in consensus headers,
# which could differ from the network's real execution tip.
# Also tracks whether the LOCAL block advanced since the previous run, to
# distinguish "caught up" / "catching up" / "stuck".
# =============================================================================
LOCAL_EXEC_BLOCK=""
NET_EXEC_BLOCK=""

# Network execution tip via direct eth_blockNumber on the network RPC (not from
# an endpoint that serves another chain).
if [[ "$QUERY_NETWORK" == "true" && "$NETWORK_WRONG_CHAIN" != "true" ]]; then
    NET_EXEC_BLOCK=$(fetch_exec_block "$NETWORK_RPC" || echo "")
fi

if [[ "$LOCAL_RPC_MODE" == "HEALTHY" ]] || [[ "$LOCAL_RPC_MODE" == "SLOW" ]]; then
    print_step "Querying EVM execution state..."
    if ! LOCAL_EXEC_BLOCK=$(fetch_exec_block "$RPC_URL"); then
        print_warn "Could not query local eth_blockNumber"
        LOCAL_EXEC_BLOCK=""
    fi

    # --- Advancement since the previous run ---
    # Read prior state before writing the new one. State format:
    #   "<local_evm> <unix_ts> <consensus_height> <network_evm>"
    local_now_ts=$(date +%s)
    prev_state=$(read_prev_block_state)
    prev_block=""; prev_ts=""; prev_net_evm=""
    if [[ -n "$prev_state" ]]; then
        prev_block=$(echo "$prev_state" | awk '{print $1}')
        prev_ts=$(echo "$prev_state" | awk '{print $2}')
        prev_net_evm=$(echo "$prev_state" | awk '{print $4}')
    fi
    if [[ -n "$LOCAL_EXEC_BLOCK" ]]; then
        write_block_state "$LOCAL_EXEC_BLOCK" "$local_now_ts" "${LOC_BLOCK:-}" "${NET_EXEC_BLOCK:-}"
    fi

    # Compute local delta + elapsed for the consolidated EVM line.
    local_delta=""
    local_elapsed=""
    if [[ -n "$LOCAL_EXEC_BLOCK" ]] \
        && [[ -n "$prev_block" ]] && [[ "$prev_block" =~ ^[0-9]+$ ]] \
        && [[ -n "$prev_ts" ]]    && [[ "$prev_ts" =~ ^[0-9]+$ ]]; then
        local_delta=$(( LOCAL_EXEC_BLOCK - prev_block ))
        local_elapsed=$(( local_now_ts - prev_ts ))
    fi

    # --- Lag vs network (single consolidated line) ---
    if [[ -n "$NET_EXEC_BLOCK" ]] && [[ "$NET_EXEC_BLOCK" != "0" ]] && [[ -n "$LOCAL_EXEC_BLOCK" ]]; then
        EVM_LAG=$(( NET_EXEC_BLOCK - LOCAL_EXEC_BLOCK ))
        advance_note=""
        if [[ -n "$local_delta" ]]; then
            advance_note=", advancing +${local_delta} since last check"
        fi
        if (( EVM_LAG > EVM_SYNC_THRESHOLD )); then
            CATCHING_UP=true
            print_warn "EVM: local ${LOCAL_EXEC_BLOCK} / network ${NET_EXEC_BLOCK} (lag ${EVM_LAG}${advance_note})"
        elif (( EVM_LAG < -5 )); then
            print_info "EVM: local ${LOCAL_EXEC_BLOCK} / network ${NET_EXEC_BLOCK} (local ahead by $(( -EVM_LAG ))${advance_note})"
        else
            print_ok "EVM: local ${LOCAL_EXEC_BLOCK} / network ${NET_EXEC_BLOCK} (lag ${EVM_LAG}${advance_note})"
        fi
    elif [[ -n "$LOCAL_EXEC_BLOCK" ]]; then
        print_info "EVM: local ${LOCAL_EXEC_BLOCK} (network EVM unavailable)"
        [[ "$QUERY_NETWORK" == "true" && "$NETWORK_WRONG_CHAIN" != "true" ]] \
            && [[ -z "$NET_EXEC_BLOCK" || "$NET_EXEC_BLOCK" == "0" ]] && \
            print_warn "Could not read network eth_blockNumber from ${NETWORK_RPC}"
    elif [[ -n "$NET_EXEC_BLOCK" ]] && [[ "$NET_EXEC_BLOCK" != "0" ]]; then
        print_info "EVM: network ${NET_EXEC_BLOCK} (local unavailable)"
    fi

    # --- Advancement narrative (info-only; never increments HEALTH_ISSUES) ---
    if [[ -n "$LOCAL_EXEC_BLOCK" ]]; then
        if [[ -n "$local_delta" ]]; then
            if (( local_delta < 0 )); then
                print_warn "Block went backwards: ${local_delta} since last check -- unusual (reorg or DB reset?)"
            elif (( local_delta == 0 )) && (( local_elapsed >= 60 )); then
                # Local EVM unchanged over a meaningful window. Cross-reference
                # network EVM to distinguish "we're frozen, network's moving"
                # from "everyone is quiet". Both branches are info-only -- the
                # script reports facts; operators interpret.
                net_delta=""
                if [[ -n "$NET_EXEC_BLOCK" ]] && [[ -n "$prev_net_evm" ]] \
                    && [[ "$NET_EXEC_BLOCK" =~ ^[0-9]+$ ]] && [[ "$prev_net_evm" =~ ^[0-9]+$ ]]; then
                    net_delta=$(( NET_EXEC_BLOCK - prev_net_evm ))
                fi
                if [[ -n "$net_delta" ]] && (( net_delta > 0 )); then
                    print_info "Local EVM unchanged for ${local_elapsed}s -- network advanced +${net_delta} in same window"
                elif [[ -n "$net_delta" ]]; then
                    print_info "Local EVM unchanged for ${local_elapsed}s -- network also quiet (no new blocks)"
                else
                    print_info "Local EVM unchanged for ${local_elapsed}s (no prior network reading to compare)"
                fi
            fi
        else
            print_info "No prior reading -- run check-node.sh again to measure block advancement"
        fi
    fi

elif [[ -n "$NET_EXEC_BLOCK" ]] && [[ "$NET_EXEC_BLOCK" != "0" ]]; then
    print_step "EVM execution state (network only -- local RPC unreachable)..."
    print_info "EVM: network ${NET_EXEC_BLOCK} (local unavailable, RPC ${LOCAL_RPC_MODE})"
fi

# State-sync progress (info-only). Reads the node log directly, so it runs
# regardless of LOCAL_RPC_MODE. Pure measurement -- no verdict, no
# HEALTH_ISSUES++. The §10 "CATCHING UP" line plus the data here is what an
# operator needs to decide if action is warranted.
if read_sync_progress; then
    ss_gap=$(( SS_TARGET - SS_HEIGHT ))
    print_info "State-sync activity:  height ${SS_HEIGHT}, target ${SS_TARGET} (gap ${ss_gap}), last warning ${SS_AGE_S}s ago"
    if [[ -n "${LOC_BLOCK:-}" ]] && [[ -n "${prev_state:-}" ]]; then
        prev_cons=$(echo "$prev_state" | awk '{print $3}')
        if [[ -n "$prev_cons" ]] && [[ "$prev_cons" =~ ^[0-9]+$ ]] && [[ "$LOC_BLOCK" =~ ^[0-9]+$ ]] && [[ -n "${local_elapsed:-}" ]]; then
            cons_delta=$(( LOC_BLOCK - prev_cons ))
            print_info "                      consensus height advanced +${cons_delta} since last check (${local_elapsed}s ago)"
        fi
    fi
fi

# The on-chain stake status of VALIDATOR_ADDRESS: §5.5 shows the activation epoch
# from it and §7 renders it. Without --address or a readable .node-meta, the
# node's own execution address (resolved in §1) is the one checked.
if [[ -z "$VALIDATOR_ADDRESS" && -n "$EXEC_ADDR" ]]; then
    VALIDATOR_ADDRESS="$EXEC_ADDR"
    VALIDATOR_ADDRESS_SRC="$EXEC_SRC"
fi
probe_onchain_validator_status

# =============================================================================
# 5.5 EPOCH AND COMMITTEE (epoch timing, committee seats, workers)
# The admission rule for a staked mainnet validator follows: the stake status is
# known from here on.
# =============================================================================
report_epoch_committee
check_admission_mainnet

# =============================================================================
# 6. AUTHORITY-SPECIFIC CHECKS (author presence + own reputation)
# Uses the NETWORK's latest commit, so it still works if the local RPC is
# closed; when the network RPC is unavailable, the latest commit the local node
# has seen stands in. Committee membership (§5.5) decides what absence means.
# =============================================================================
if [[ "$NETWORK_OK" == "true" ]]; then
    PARTICIPATION_SRC="network"
    report_participation "$NET_AUTHORS" "$NET_REPS"
elif [[ "$LOCAL_CONSENSUS_OK" == "true" ]]; then
    PARTICIPATION_SRC="local node"
    report_participation "$LOC_AUTHORS" "$LOC_REPS"
fi

# =============================================================================
# 7. ON-CHAIN VALIDATOR STATUS
# VALIDATOR_ADDRESS is populated for ALL nodes (--address, .node-meta, or the
# node's own execution address), so we always report on-chain status when we
# have an address -- the registry is the authority for validator-ness. The chain
# was already probed once above; render that cached result line rather than
# calling out again.
# =============================================================================
if [[ -n "$VALIDATOR_ADDRESS" ]]; then
    echo ""
    if [[ "$NETWORK_OK" == "true" ]]; then
        # Render the cached probe result (single on-chain round-trip per run).
        report_onchain_validator_status
    else
        # Without the network RPC there is no stake status to show, and a
        # "No validator record found" here would mislead. The §10 banner
        # enumerates the skip.
        print_info "Skipping on-chain validator status ($(network_gap_reason))"
    fi
else
    echo ""
    print_info "Tip: run with --address 0xYOUR_ADDRESS to check on-chain validator status."
fi
fi  # end of the node sections 1-7 (skipped on a gateway-only host)

# =============================================================================
# 8. DISK
# =============================================================================
print_step "Checking disk space..."
if ! DATA_DIR="$(detect_data_dir)"; then
    print_error "DATA_DIR is set more than once in .node-meta, so there is no single data dir to check. Remove the extra lines."
    (( ++HEALTH_ISSUES ))
    DATA_DIR=""
fi
# Find the mount point that contains the data dir. df_line parses POSIX
# `df -Pk`, so this works with GNU df (Linux) and BSD df (macOS) alike.
DATA_MOUNT=""
data_df="$(df_line "$DATA_DIR")"
[[ -n "$data_df" ]] && read -r _ _ _ _ DATA_MOUNT <<<"$data_df"
mounts_to_check=("/" "$DATA_MOUNT")
# De-duplicate
seen=""
for mount_path in "${mounts_to_check[@]}"; do
    [[ -z "$mount_path" ]] && continue
    [[ " $seen " == *" $mount_path "* ]] && continue
    seen="$seen $mount_path"
    [[ -d "$mount_path" ]] || continue
    disk_info=""
    usage_pct=""
    disk_line="$(df_line "$mount_path")"
    if [[ -n "$disk_line" ]]; then
        read -r disk_total disk_used _ usage_pct _ <<<"$disk_line"
        # Whole GiB, rounded up like `df -BG`.
        disk_info="$(( (disk_used + 1048575) / 1048576 ))G used / $(( (disk_total + 1048575) / 1048576 ))G total (${usage_pct}% full)"
    fi
    # Annotate the data-mount line with the resolved data dir so the operator
    # can verify detect_data_dir landed on the right path -- replaces the old
    # trailing "Data dir checked:" line.
    label="$mount_path"
    [[ "$mount_path" == "$DATA_MOUNT" ]] && label="${mount_path} (data: ${DATA_DIR})"
    if [[ -n "$disk_info" ]] && [[ -n "$usage_pct" ]]; then
        if (( usage_pct >= 90 )); then
            print_error "Disk at ${label}: ${disk_info} -- CRITICAL"
            (( ++HEALTH_ISSUES ))
        elif (( usage_pct >= 75 )); then
            print_warn "Disk at ${label}: ${disk_info} -- getting full"
        else
            print_ok "Disk at ${label}: ${disk_info}"
        fi
    fi
done

# =============================================================================
# 9. MEMORY AND CPU
# Memory comes from /proc/meminfo (Linux; TN_PROC_MEMINFO points a test at a
# fixture). Elsewhere, macOS included, the memory check is skipped with a note.
# =============================================================================
print_step "Checking memory and CPU..."
MEMINFO="${TN_PROC_MEMINFO:-/proc/meminfo}"
MEM_TOTAL=""
MEM_AVAIL=""
if [[ -r "$MEMINFO" ]]; then
    MEM_TOTAL=$(awk '/^MemTotal:/ { print $2; exit }' "$MEMINFO" 2>/dev/null)
    MEM_AVAIL=$(awk '/^MemAvailable:/ { print $2; exit }' "$MEMINFO" 2>/dev/null)
fi
if [[ ! -r "$MEMINFO" ]]; then
    print_info "Memory: not checked -- the memory check needs /proc/meminfo"
elif [[ ! "$MEM_TOTAL" =~ ^[1-9][0-9]*$ || ! "$MEM_AVAIL" =~ ^[0-9]+$ ]]; then
    print_info "Memory: not checked -- no MemTotal/MemAvailable in ${MEMINFO}"
else
    MEM_USED=$(( MEM_TOTAL - MEM_AVAIL ))
    MEM_PCT=$(( MEM_USED * 100 / MEM_TOTAL ))
    MEM_USED_GB=$(( MEM_USED / 1024 / 1024 ))
    MEM_TOTAL_GB=$(( MEM_TOTAL / 1024 / 1024 ))

    if (( MEM_PCT >= 95 )); then
        print_error "Memory: ${MEM_USED_GB}GB / ${MEM_TOTAL_GB}GB (${MEM_PCT}%) -- CRITICAL"
        (( ++HEALTH_ISSUES ))
    elif (( MEM_PCT >= 85 )); then
        print_warn "Memory: ${MEM_USED_GB}GB / ${MEM_TOTAL_GB}GB (${MEM_PCT}%) -- high"
    else
        print_ok "Memory: ${MEM_USED_GB}GB / ${MEM_TOTAL_GB}GB (${MEM_PCT}%)"
    fi
fi
# CPU count for reference: physical cores where the system reports them (lscpu,
# /proc/cpuinfo or sysctl), else logical CPUs. Needs lib/common.sh 1.6.0.
if have_fns tn_physical_cores && cpu_count="$(tn_physical_cores 2>/dev/null)"; then
    case "$cpu_count" in
        *" physical") print_info "CPU: ${cpu_count% physical} physical cores" ;;
        *" logical")  print_info "CPU: ${cpu_count% logical} logical CPUs (physical cores not reported)" ;;
    esac
fi

# =============================================================================
# 9.5 TESTNET ADD-ONS (Alloy / health endpoint / VPN overlay)
# =============================================================================
report_testnet_addons

# =============================================================================
# 9.6 PUBLIC RPC (Caddy tn-rpc vhost / https + wss probes / worker.rpc advert)
# =============================================================================
[[ "$CN_GATEWAY_ONLY" == "true" ]] || report_public_rpc

# =============================================================================
# 9.7 SCRIPT RELEASE (the installed signed release and its expiry)
# =============================================================================
report_scripts_release

# =============================================================================
# 9.8 WORKER GATEWAY (setup-gateway.sh on this host, its Caddy edge; the
# validator side of one)
# =============================================================================
check_gateway
check_gateway_edge
check_gateway_upstream

# =============================================================================
# 10. SUMMARY
# =============================================================================
echo ""
print_sep
echo ""

# Surface skipped sections explicitly. Without this, a network probe failure
# in §3 buries a single yellow warning and the operator gets a report missing
# §4/§6/§7 with no clear "you are missing data" signal. §6 still runs on the
# local node's view of the latest commit when the local RPC answers.
if [[ "$NETWORK_PROBE_FAILED" == "true" || "$NETWORK_WRONG_CHAIN" == "true" ]]; then
    if [[ "$NETWORK_WRONG_CHAIN" == "true" ]]; then
        print_error "Network RPC serves chain ${NET_CHAIN_DEC}, not ${EXPECTED_CHAIN_ID} -- the network comparison did not run; these sections were SKIPPED:"
    else
        print_error "Network probe failed -- the network comparison did not run; these sections were SKIPPED:"
    fi
    print_info "  - Consensus tip and EVM lag comparison (§4, §5 cross-network)"
    [[ -n "$PARTICIPATION_SRC" ]] || print_info "  - Author presence and reputation (§6)"
    print_info "  - On-chain validator status (§7)"
    if [[ "$NETWORK_WRONG_CHAIN" == "true" ]]; then
        print_info "Pass --network-rpc <URL> with an RPC for chain ${EXPECTED_CHAIN_ID}, or --no-network for a local-only check."
    else
        print_info "Re-run when network connectivity is restored, or pass --no-network for a local-only check."
    fi
    # A comparison that did not run is an issue: the report cannot say the
    # node follows its network. --no-network is the way to go local-only on
    # purpose, and it never reaches this block.
    (( ++HEALTH_ISSUES ))
    echo ""
fi

# cn_verdict -- print the verdict and set CN_VERDICT and CN_EXIT. The verdict
# prioritises the EVM execution lag as the real sync signal: a node can pass
# every other check (service up, RPC healthy, consensus tip tracked) while
# still being thousands of execution blocks behind, so "catching up" is
# reported distinctly from "healthy". The exit status follows HEALTH_ISSUES:
# 0 when nothing was found (healthy, or catching up with no issue), 1 when
# the count is above 0, so a cron job or a runbook can key on it.
cn_verdict() {
    if [[ "$CATCHING_UP" == "true" ]]; then
        CN_VERDICT="catching-up"
        if [[ -n "$EVM_LAG" ]]; then
            print_warn "CATCHING UP: ${EVM_LAG} execution blocks behind"
        else
            print_warn "CATCHING UP: execution layer is behind the network"
        fi
        (( HEALTH_ISSUES == 0 )) || print_warn "${HEALTH_ISSUES} issue(s) found -- review warnings/errors above"
    elif (( HEALTH_ISSUES == 0 )); then
        CN_VERDICT="healthy"
        if [[ "$CN_GATEWAY_ONLY" == "true" ]]; then
            print_ok "All checks passed -- the worker gateway appears healthy"
        elif [[ -n "$EVM_LAG" ]]; then
            print_ok "All checks passed -- node is healthy and caught up (EVM lag ${EVM_LAG})"
        else
            print_ok "All checks passed -- node appears healthy"
            [[ "$LOCAL_RPC_MODE" != "HEALTHY" ]] && [[ "$LOCAL_RPC_MODE" != "SLOW" ]] && \
                print_info "Note: local RPC was ${LOCAL_RPC_MODE} -- execution sync could not be verified directly."
        fi
    else
        CN_VERDICT="issues"
        print_warn "${HEALTH_ISSUES} issue(s) found -- review warnings/errors above"
    fi
    if (( HEALTH_ISSUES == 0 )); then CN_EXIT=0; else CN_EXIT=1; fi
    return 0
}

cn_verdict
echo ""
# A diagnostic: the report above is the result. The exit status is 0 when no
# issue was found and 1 when the count is above 0 (cn_verdict). With --json
# the object goes to the original stdout kept on fd 3.
[[ "$CN_JSON" != "true" ]] || cn_json_object >&3
exit "$CN_EXIT"
