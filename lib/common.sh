#!/usr/bin/env bash
# =============================================================================
# lib/common.sh — Shared helper functions for Telcoin node setup scripts
# =============================================================================

set -euo pipefail

# Legacy-install compatibility resolvers. Sourced near the top so every script
# that sources common.sh gets tn_resolve_service / tn_resolve_config_dir /
# tn_resolve_data_dir / ... for free. fallback.sh is the only module that
# knows the old telcoin-{observer,validator} names + per-role dir layout.
# shellcheck source=lib/fallback.sh
source "${BASH_SOURCE[0]%/*}/fallback.sh"

# -----------------------------------------------------------------------------
# CONSTANTS
# -----------------------------------------------------------------------------

readonly TESTNET_CHAIN_ID="2017"
readonly TESTNET_CHAIN_NAME="adiri"  # network-gated: testnet constant, selected by NETWORK
readonly TESTNET_RPC_URL="https://rpc.adiri.tel"  # network-gated: testnet constant, selected by NETWORK
readonly TESTNET_EXPLORER="https://adiri.telscan.xyz"  # network-gated: testnet constant, selected by NETWORK

# Mainnet is live. The chain id matches chain-configs/mainnet/genesis.yaml at
# MAINNET_CHAIN_CONFIGS_TAG and MAINNET_CHAIN_ID in telcoin-network's
# crates/types/src/genesis.rs since #1716 (it was 487 before; upstream devnet
# genesis files use 487 now). The RPC URL is the public endpoint.
readonly MAINNET_CHAIN_ID="731"
readonly MAINNET_CHAIN_NAME="telcoin"
readonly MAINNET_RPC_URL="https://rpc.telcoin.network"
readonly MAINNET_EXPLORER="https://telscan.xyz"

# Mainnet is offered only when this is 1: option 2 of the interactive network
# menu (select_network), --network mainnet in a setup-node --json run, and a
# Node Manager UI setup on mainnet (the UI helper asks tn_mainnet_enabled). At
# 0 each of them refuses before anything on the host changes. It was flipped to 1
# for the launch, in the same change that pins the mainnet chain configs
# (tn_chain_config_pin), the mainnet bootstrap servers
# (MAINNET_BOOTSTRAP_SERVERS_SHA256), the trusted nodes
# (MAINNET_TRUSTED_NODES_SHA256), the genesis validators' peer map
# (MAINNET_COMMITTEE_PEERS_SHA256) and the worker gateway (lib/gateway.sh
# GW_MAINNET_IMAGE_PIN with GW_MAINNET_PIN_RELEASE), and sets
# MIN_SOURCE_VERSION_MAINNET, all from telcoin-network v1.0.0.
# ui/test_mainnet_flag.py fails when this is 1 and any of them is empty.
readonly TN_MAINNET_ENABLED=1

# tn_mainnet_enabled -- rc 0 when this script release offers mainnet
# (TN_MAINNET_ENABLED is 1), rc 1 otherwise.
tn_mainnet_enabled() {
    [[ "$TN_MAINNET_ENABLED" == "1" ]]
}

# While TN_MAINNET_ENABLED is 0, this opens one mainnet path and nothing else:
# setup-node --json --phase=keygen --network mainnet with the operator's own node
# binary (--install-method existing --binary-path), so validators can generate
# their keys and proofs of possession before the mainnet genesis, its chain
# configs or a signed mainnet release exist. That run needs no chain configs and
# never starts the node. Finalize, a full install, the gateway and the Node
# Manager UI stay refused by TN_MAINNET_ENABLED; at 0 this keygen is refused too.
readonly TN_MAINNET_KEYGEN_ENABLED=1

# tn_mainnet_keygen_enabled -- rc 0 when this script release offers mainnet key
# generation ahead of mainnet (TN_MAINNET_KEYGEN_ENABLED is 1), rc 1 otherwise.
tn_mainnet_keygen_enabled() {
    [[ "$TN_MAINNET_KEYGEN_ENABLED" == "1" ]]
}

# tn_keys_network_ok WANTED [META] -- rc 0 when a node may be set up for WANTED from
# the keys on this host, judged by the network .node-meta records for them (NETWORK
# in META, default node_meta_path; setup-node writes it before it makes keys): none
# recorded (a host keyed by an older release, which recorded it only at finalize),
# a network other than mainnet, or WANTED itself. rc 1 when the host is recorded for
# mainnet and WANTED is another network, rc 2 when NETWORK is set more than once;
# the reason goes to stderr, and it names the record, not the keys, since a mainnet
# keygen that failed or was stopped keeps the record without keys. Mainnet BLS keys
# never sign on another network. Reads META only.
tn_keys_network_ok() {
    local want="${1:-}" meta="${2:-}" rec="" rc=0
    if [[ -z "$meta" ]]; then
        meta="$(node_meta_path 2>/dev/null)" || return 0
    fi
    rec="$(meta_get NETWORK "$meta" 2>/dev/null)" || rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        *)
            printf 'NETWORK is set more than once in %s, so the network of the keys on this host cannot be told; remove the extra lines and run again.\n' "$meta" >&2
            return 2
            ;;
    esac
    if [[ "$rec" != "mainnet" || "$want" == "mainnet" ]]; then
        return 0
    fi
    printf 'This host is recorded for mainnet (NETWORK=mainnet in %s, written before keygen makes mainnet keys), and a mainnet BLS key must never be used on another network, so a %s node is refused here. Set up the %s node on another host; this one runs mainnet only.\n' \
        "$meta" "${want:-(none)}" "${want:-other}" >&2
    return 1
}

readonly DEVNET_CHAIN_ID="32285"
readonly DEVNET_CHAIN_NAME="devnet"
# Devnet now has a global load balancer in front of all five nodes, so it has a
# canonical RPC URL exactly like testnet. Previously empty, which left setup-node.sh
# printing a blank "RPC" line to devnet operators. Still env-overridable.
readonly DEVNET_RPC_URL="${DEVNET_RPC_URL:-https://rpc.devnet.telcoin.network}"
readonly DEVNET_EXPLORER="${DEVNET_EXPLORER:-}"

# Epoch length in seconds per network, for when a node's own epoch timing cannot
# be read (the blind wait of tn_wait_restart_window). Mainnet's equals
# MAINNET_EPOCH_DURATION_SECS in telcoin-network; testnet runs 6-hour epochs
# today. Devnet's is not known: no devnet genesis is kept in this repository.
readonly MAINNET_EPOCH_DURATION="21600"
readonly TESTNET_EPOCH_DURATION="21600"
readonly DEVNET_EPOCH_DURATION=""

# tn_network_epoch_duration NETWORK -- the epoch length in seconds this release
# knows for NETWORK (mainnet, testnet or devnet), or nothing when it knows none
# (devnet, any other name, or no name). Always rc 0.
tn_network_epoch_duration() {
    local dur=""
    case "${1:-}" in
        mainnet) dur="$MAINNET_EPOCH_DURATION" ;;
        testnet) dur="$TESTNET_EPOCH_DURATION" ;;
        devnet)  dur="$DEVNET_EPOCH_DURATION" ;;
    esac
    [[ -z "$dur" ]] || printf '%s\n' "$dur"
    return 0
}

readonly DEFAULT_P2P_PORT="49590"
readonly DEFAULT_WORKER_PORT="49594"
readonly DEFAULT_RPC_PORT="8545"
# network-gated: the comment names the testnet fleet; 9101 is the default on every network
readonly DEFAULT_METRICS_PORT="9101"   # node loopback Prometheus endpoint (matches the adiri fleet)
readonly COMMON_VERSION="2.2.16"

# The operator runbook, for any message that should point operators at it.
readonly TN_OPERATOR_GUIDE_URL="https://github.com/Telcoin-Association/tn-node-deployment/blob/main/OPERATOR.md"

# Per-role hardware tiers, one set per network; check_hardware picks the set (devnet uses
# the testnet one). CPU is physical cores: a cloud vCPU is usually one hyperthread, so
# 8 vCPU is about 4 cores. Disk is decimal GB, as disks are sold.
#   testnet: the deployed testnet validators, Google Cloud c3-highcpu-8 machines
#            (4 cores (8 vCPU), 16 GB) with a 350 GB pd-ssd each.
#   mainnet: the hardware requirements page of the telcoin-network documentation
#            (docs/src/getting-started/hardware-requirements.md), plus Telcoin's published
#            benchmarks (benchmark.telcoin.network) for the validator storage.
# ui/server.py mirrors these in HW_TIERS and HW_VALIDATOR_RECOMMENDED; keep one
# `readonly NAME=value` per statement, which is how the UI's mirror test reads them.
readonly HW_TESTNET_NODE_MIN_CPU=2;  readonly HW_TESTNET_NODE_MIN_RAM_GB=8;  readonly HW_TESTNET_NODE_MIN_DISK_GB=350   # observer (follower)
readonly HW_TESTNET_RPC_MIN_CPU=4;   readonly HW_TESTNET_RPC_MIN_RAM_GB=16;  readonly HW_TESTNET_RPC_MIN_DISK_GB=350   # observer serving public RPC
readonly HW_TESTNET_VAL_MIN_CPU=3;   readonly HW_TESTNET_VAL_MIN_RAM_GB=16;  readonly HW_TESTNET_VAL_MIN_DISK_GB=350   # validator minimum
readonly HW_TESTNET_VAL_REC_CPU=4;   readonly HW_TESTNET_VAL_REC_RAM_GB=16;  readonly HW_TESTNET_VAL_REC_DISK_GB=500   # validator recommended (NVMe)
readonly HW_MAINNET_NODE_MIN_CPU=2;  readonly HW_MAINNET_NODE_MIN_RAM_GB=8;  readonly HW_MAINNET_NODE_MIN_DISK_GB=2000  # observer (follower)
readonly HW_MAINNET_RPC_MIN_CPU=4;   readonly HW_MAINNET_RPC_MIN_RAM_GB=16;  readonly HW_MAINNET_RPC_MIN_DISK_GB=2000  # observer serving public RPC
readonly HW_MAINNET_VAL_MIN_CPU=8;   readonly HW_MAINNET_VAL_MIN_RAM_GB=32;  readonly HW_MAINNET_VAL_MIN_DISK_GB=2000  # validator minimum (ECC, NVMe)
readonly HW_MAINNET_VAL_REC_CPU=16;  readonly HW_MAINNET_VAL_REC_RAM_GB=64;  readonly HW_MAINNET_VAL_REC_DISK_GB=4000  # validator recommended (ECC, NVMe)

# Set by check_hardware for callers that embed them in JSON log lines (plain ASCII).
TN_HW_SUMMARY=""
TN_HW_GAPS=""

readonly DEFAULT_INSTALL_DIR="/opt/telcoin"
readonly DEFAULT_DATA_DIR="/var/lib/telcoin"
readonly DEFAULT_LOG_DIR="/var/log/telcoin"
readonly DEFAULT_CONFIG_DIR="/etc/telcoin"
SERVICE_USER="telcoin"
SERVICE_GROUP="telcoin"

readonly TN_REPO="https://github.com/Telcoin-Association/telcoin-network.git"
readonly TN_SOURCE_DIR="/opt/telcoin-source"
readonly MIN_RUST_VERSION="1.75.0"

# network-gated: the testnet tag form, documented beside the mainnet one
# The suffix of each network's release tags: testnet vX.Y.Z-adiri, mainnet
# vX.Y.Z with none. tn_release_tag_ok is the rule these scripts apply; these two
# stay for scripts of an earlier release that read them.
readonly NETWORK_TAG_SUFFIX_TESTNET="-adiri"  # network-gated: testnet constant; nothing in this release reads it
readonly NETWORK_TAG_SUFFIX_MAINNET=""

# Oldest release the source-build picker offers and tn_ref_min_check accepts.
# Older tags exist upstream but lack features these scripts rely on:
# network-gated: testnet release history behind MIN_SOURCE_VERSION_TESTNET; no endpoint
# `keytool set-rpc` and `keytool generate pop` arrived in v0.12.0-adiri and
# network-gated: testnet release history; no endpoint
# `--enable-state-export` in v0.13.0-adiri, so 0.13.0 is the first release with
# all three. main and custom refs stay available in the picker.
# Bump this when the Telcoin team retires a baseline.
readonly MIN_SOURCE_VERSION_TESTNET="0.13.0"
readonly MIN_SOURCE_VERSION_MAINNET="1.0.0"  # v1.0.0, the first mainnet release

# -----------------------------------------------------------------------------
# COLOURS
# -----------------------------------------------------------------------------

RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
BLUE=$'\033[0;34m'
CYAN=$'\033[0;36m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

# Disable colours if not outputting to a terminal (e.g. piped to a file)
if [[ ! -t 1 ]]; then
    RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; BOLD=''; RESET=''
fi

# -----------------------------------------------------------------------------
# PRINT HELPERS
# -----------------------------------------------------------------------------

print_header() {
    echo ""
    echo "${BLUE}${BOLD}================================================================${RESET}"
    echo "${BLUE}${BOLD}  $1${RESET}"
    echo "${BLUE}${BOLD}================================================================${RESET}"
    echo ""
}

print_step() {
    echo ""
    echo "${CYAN}${BOLD}>>> $1${RESET}"
}

print_ok() {
    echo "  ${GREEN}[OK]${RESET}  $1"
}

print_warn() {
    echo "  ${YELLOW}[WARN]${RESET} $1"
}

print_error() {
    echo ""
    echo "  ${RED}${BOLD}[ERROR]${RESET} $1" >&2
    echo ""
}

print_info() {
    echo "  ->  $1"
}

print_sep() {
    echo "${BLUE}----------------------------------------------------------------${RESET}"
}

confirm() {
    local prompt="$1"
    # Non-interactive callers (e.g. the UI's --json setup) set TN_ASSUME_YES so
    # prompts auto-accept instead of blocking on a read with no stdin -- which,
    # under `set -e`, would otherwise silently skip the action (or exit).
    if [[ "${TN_ASSUME_YES:-false}" == "true" ]]; then
        return 0
    fi
    local response=""
    echo ""
    read -r -p "  ?  $prompt [y/N]: " response
    echo ""
    # Lowercase with tr: bash 4 case conversion breaks macOS /bin/bash 3.2.
    response="$(printf '%s' "$response" | tr '[:upper:]' '[:lower:]')"
    [[ "$response" =~ ^y ]]
}

# -----------------------------------------------------------------------------
# SYSTEM CHECKS
# -----------------------------------------------------------------------------

check_root() {
    if [[ $EUID -ne 0 ]]; then
        print_error "This script must be run as root. Try: sudo $0"
        exit 1
    fi
    print_ok "Running as root"
}

# tn_acquire_update_lock -- one node-mutating update at a time.
#
# A UI-triggered `update-node.sh --json --apply` and a CLI run of the same
# script used to be able to run concurrently: double service stop, racing
# truncate-writes to .pending-update, and two binary/image swaps interleaving.
# Callers acquire this lock before any mutating mode (prepare/apply/discard,
# or the interactive menu) and simply exit on failure; read-only --check runs
# never take it.
#
# Primary path is flock(1) on /run/telcoin/update.lock. /run/telcoin is created
# root 0755 when absent and must pass tn_root_dir_ok; the lock file must be a
# regular file owned by root (never a symlink), created 0600 (an existing
# root-owned file with another mode is set to 0600). flock needs only a read
# descriptor, so only root may open the file at all: no other account can hold
# the lock, replace it or point it elsewhere. fd 9 is held open for the life of
# the process and the kernel drops the lock when the last copy of that
# descriptor closes, so a crash, SIGKILL or reboot leaves nothing to clean up
# (but see the next paragraph about children). Where flock is missing, or /run
# does not exist (stock macOS), fall back to an atomic mkdir lock (mkdir fails
# on anything that already exists, symlinks included) with a PID-staleness
# takeover: <lock file>.d when the lock directory is usable, else
# ${TMPDIR:-/tmp}/telcoin-update.lock.d. On failure,
# TN_UPDATE_LOCK_HOLDER carries the holder's PID ("" if unknown) so JSON-mode
# callers can report it. TN_UPDATE_LOCK_FILE overrides the path for tests; the
# root-owner and mode checks then do not apply (the symlink check still does,
# and a missing file is still created 0600).
#
# Every child the holder starts inherits fd 9, and the kernel frees a flock only
# when the last descriptor of the open file goes. A child that outlives the holder
# (a sleep after a SIGTERM during the epoch wait, an orphaned cargo build or
# docker pull) would keep the lock, and the next run would be refused with the
# dead holder's PID. tn_release_update_lock therefore unlocks explicitly.
#
# The lock is released by an EXIT trap set here (on either path). A caller that
# owns its own EXIT trap (one that emits the final JSON "done" event, say) sets
# TN_EXIT_TRAP_OWNED=1 before calling, so the lock never replaces that trap; it
# then calls tn_release_update_lock from its own trap. TN_UPDATE_LOCK_KIND is
# flock or mkdir while this process holds the lock ("" otherwise), and
# TN_UPDATE_LOCK_DIR names the mkdir lock while it is held.
TN_UPDATE_LOCK_HOLDER=""
TN_UPDATE_LOCK_DIR=""
TN_UPDATE_LOCK_KIND=""
readonly TN_UPDATE_LOCK_DEFAULT="/run/telcoin/update.lock"

# tn_update_lock_path -- print the lock file path (TN_UPDATE_LOCK_FILE or the
# default). check-node reports on the same path.
tn_update_lock_path() {
    printf '%s\n' "${TN_UPDATE_LOCK_FILE:-$TN_UPDATE_LOCK_DEFAULT}"
}

# _tn_lock_parent_ready DIR STRICT -- rc 0 when DIR can hold the flock lock: it
# exists (created root 0755 here when absent and STRICT is set) and, when STRICT
# is set, passes tn_root_dir_ok. rc 1 refused (DIR is present but unsafe, or
# cannot be created although its parent exists); rc 3 DIR's parent is absent
# (no /run: the caller may use the mkdir fallback).
_tn_lock_parent_ready() {
    local dir="$1" strict="$2" up
    if [[ -z "$strict" ]]; then
        [[ -d "$dir" && ! -L "$dir" ]] && return 0
        return 3
    fi
    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
        up="${dir%/*}"
        [[ -n "$up" ]] || up=/
        [[ -d "$up" ]] || return 3
        if ! install -d -o root -g root -m 0755 -- "$dir" 2>/dev/null; then
            print_error "Cannot create the lock directory ${dir} (are you root?)"
            return 1
        fi
    fi
    if ! tn_root_dir_ok "$dir"; then
        print_error "Refusing the lock directory ${dir}: it or a parent is a symlink, not owned by root, or writable by others."
        return 1
    fi
    return 0
}

tn_acquire_update_lock() {
    TN_UPDATE_LOCK_HOLDER=""
    TN_UPDATE_LOCK_DIR=""
    TN_UPDATE_LOCK_KIND=""
    local lock_file lock_parent strict="" lock_dir prc=0 owner mode old_umask
    lock_file="$(tn_update_lock_path)"
    lock_parent="${lock_file%/*}"
    [[ -n "$lock_parent" ]] || lock_parent=/
    [[ -n "${TN_UPDATE_LOCK_FILE:-}" ]] || strict=1

    _tn_lock_parent_ready "$lock_parent" "$strict" || prc=$?
    if [[ $prc -eq 1 ]]; then
        return 1
    fi
    if [[ $prc -eq 0 ]]; then
        if [[ -L "$lock_file" ]] || { [[ -e "$lock_file" ]] && [[ ! -f "$lock_file" ]]; }; then
            print_error "Refusing the lock file ${lock_file}: it is a symlink or not a regular file."
            return 1
        fi
        if [[ -n "$strict" && -e "$lock_file" ]]; then
            owner="$(stat -c %u -- "$lock_file" 2>/dev/null || true)"
            if [[ "$owner" != 0 ]]; then
                print_error "Refusing the lock file ${lock_file}: it is not owned by root."
                return 1
            fi
            # flock needs only a read descriptor, so a lock file others can
            # read lets any account hold the lock. Repair a root-owned file
            # left with a looser mode by an earlier run.
            mode="$(stat -c %a -- "$lock_file" 2>/dev/null || true)"
            if [[ "$mode" != 600 ]] && ! chmod 0600 -- "$lock_file" 2>/dev/null; then
                print_error "Refusing the lock file ${lock_file}: mode ${mode:-unknown}, and it cannot be set to 0600."
                return 1
            fi
        fi
    fi

    if [[ $prc -eq 0 ]] && command -v flock >/dev/null 2>&1; then
        # Append-mode open: must not truncate the PID a current holder wrote.
        # umask 077 creates a missing lock file 0600, readable by root only.
        old_umask="$(umask)"
        umask 077
        if ! exec 9>>"$lock_file"; then
            umask "$old_umask"
            print_error "Cannot open lock file ${lock_file} (are you root?)"
            return 1
        fi
        umask "$old_umask"
        if ! flock -n 9; then
            TN_UPDATE_LOCK_HOLDER="$(cat "$lock_file" 2>/dev/null || true)"
            print_error "Another update is already running${TN_UPDATE_LOCK_HOLDER:+ (PID ${TN_UPDATE_LOCK_HOLDER})}."
            print_info "Wait for it to finish, or verify with: ps -fp ${TN_UPDATE_LOCK_HOLDER:-<pid>}"
            return 1
        fi
        printf '%s\n' "$$" > "$lock_file" 2>/dev/null || true
        TN_UPDATE_LOCK_KIND="flock"
        if [[ -z "${TN_EXIT_TRAP_OWNED:-}" ]]; then
            trap tn_release_update_lock EXIT
        fi
        return 0
    fi

    # mkdir fallback (no flock, or no /run). PID-staleness check replaces the
    # kernel's automatic release; the dir is removed on normal exit.
    if [[ $prc -eq 0 ]]; then
        lock_dir="${lock_file}.d"
    else
        lock_dir="${TMPDIR:-/tmp}/telcoin-update.lock.d"
    fi
    if mkdir "$lock_dir" 2>/dev/null; then
        printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
        TN_UPDATE_LOCK_DIR="$lock_dir"
        TN_UPDATE_LOCK_KIND="mkdir"
        if [[ -z "${TN_EXIT_TRAP_OWNED:-}" ]]; then
            # Expand lock_dir now, not at exit time (intentional).
            # shellcheck disable=SC2064
            trap "rm -rf '${lock_dir}'" EXIT
        fi
        return 0
    fi
    TN_UPDATE_LOCK_HOLDER="$(cat "${lock_dir}/pid" 2>/dev/null || true)"
    if [[ -n "$TN_UPDATE_LOCK_HOLDER" ]] && ! kill -0 "$TN_UPDATE_LOCK_HOLDER" 2>/dev/null; then
        rm -rf "$lock_dir" 2>/dev/null
        if mkdir "$lock_dir" 2>/dev/null; then
            TN_UPDATE_LOCK_HOLDER=""
            printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
            TN_UPDATE_LOCK_DIR="$lock_dir"
            TN_UPDATE_LOCK_KIND="mkdir"
            if [[ -z "${TN_EXIT_TRAP_OWNED:-}" ]]; then
                # Expand lock_dir now, not at exit time (intentional).
                # shellcheck disable=SC2064
                trap "rm -rf '${lock_dir}'" EXIT
            fi
            return 0
        fi
    fi
    print_error "Another update is already running${TN_UPDATE_LOCK_HOLDER:+ (PID ${TN_UPDATE_LOCK_HOLDER})}."
    print_info "Wait for it to finish. Stale lock cleanup: rm -rf ${lock_dir}"
    return 1
}

# tn_release_update_lock — release the lock this process holds: on the flock path
# `flock -u 9`, which frees the lock even while children that inherited fd 9 still
# run, then close fd 9; on the mkdir path remove the lock dir. A no-op when no
# lock is held. Callers that set TN_EXIT_TRAP_OWNED call it from their own EXIT
# trap. Never fails.
tn_release_update_lock() {
    local dir="${TN_UPDATE_LOCK_DIR:-}" holder
    if [[ "${TN_UPDATE_LOCK_KIND:-}" == "flock" ]]; then
        flock -u 9 2>/dev/null || true
        exec 9>&-
        TN_UPDATE_LOCK_KIND=""
        return 0
    fi
    TN_UPDATE_LOCK_KIND=""
    [[ -n "$dir" && -d "$dir" ]] || return 0
    holder="$(cat "${dir}/pid" 2>/dev/null || true)"
    if [[ -z "$holder" || "$holder" == "$$" ]]; then
        rm -rf "$dir" 2>/dev/null || true
    fi
    TN_UPDATE_LOCK_DIR=""
    return 0
}

detect_distro() {
    print_step "Detecting operating system..."
    if [[ -f /etc/os-release ]]; then
        # shellcheck source=/dev/null
        source /etc/os-release
        DISTRO="${ID:-unknown}"
        DISTRO_VERSION="${VERSION_ID:-unknown}"
    else
        DISTRO="unknown"
        DISTRO_VERSION="unknown"
    fi

    if command -v apt-get &>/dev/null;   then PKG_MANAGER="apt"
    elif command -v dnf &>/dev/null;     then PKG_MANAGER="dnf"
    elif command -v yum &>/dev/null;     then PKG_MANAGER="yum"
    elif command -v pacman &>/dev/null;  then PKG_MANAGER="pacman"
    else                                      PKG_MANAGER="unknown"
    fi

    print_ok "OS: ${DISTRO} ${DISTRO_VERSION} (package manager: ${PKG_MANAGER})"
}

check_cve_2026_31431() {
    print_step "Checking CVE-2026-31431 (Copy Fail) mitigation..."

    local is_loaded is_blocked

    # Check if module is currently loaded
    if grep -qE '^algif_aead ' /proc/modules 2>/dev/null; then
        is_loaded="yes"
    else
        is_loaded="no"
    fi

    # Check if module is blocked -- search all modprobe config files directly
    if grep -rq "install algif_aead /bin/false" \
        /etc/modprobe.d/ \
        /lib/modprobe.d/ \
        /run/modprobe.d/ 2>/dev/null; then
        is_blocked="yes"
    else
        is_blocked="no"
    fi

    if [[ "$is_loaded" == "yes" ]] || [[ "$is_blocked" == "no" ]]; then
        echo ""
        print_error "CVE-2026-31431 (Copy Fail) -- setup cannot continue"
        print_error "The algif_aead kernel module is not mitigated on this system."
        echo ""
        print_info "This is a HIGH severity local privilege escalation vulnerability"
        print_info "affecting all Linux kernels since 2017. Any local user can"
        print_info "escalate to root privileges."
        echo ""
        print_info "Please review and apply the mitigation before proceeding:"
        print_info "  https://copy.fail"
        echo ""
        print_info "Once mitigated, re-run this script."
        echo ""
        exit 1
    fi

    print_ok "CVE-2026-31431 mitigated -- algif_aead is blocked"
}

install_package() {
    local pkg="$1"
    print_info "Installing ${pkg}..."
    case "$PKG_MANAGER" in
        apt)    apt-get install -y "$pkg" &>/dev/null ;;
        dnf)    dnf install -y "$pkg" &>/dev/null ;;
        yum)    yum install -y "$pkg" &>/dev/null ;;
        pacman) pacman -S --noconfirm "$pkg" &>/dev/null ;;
        *)      print_warn "Cannot auto-install ${pkg} -- please install it manually."; return 1 ;;
    esac
    print_ok "${pkg} installed"
}

update_package_index() {
    print_step "Updating package index..."
    case "$PKG_MANAGER" in
        apt)     apt-get update -qq ;;
        dnf|yum) "$PKG_MANAGER" check-update -q || true ;;
        pacman)  pacman -Sy --noconfirm &>/dev/null ;;
    esac
    print_ok "Package index updated"
}

command_exists() {
    command -v "$1" &>/dev/null
}

# -----------------------------------------------------------------------------
# ROOT-OWNED WRITES
# -----------------------------------------------------------------------------
#
# Primitives for files root writes in places no other account can redirect.
# Return codes: 0 done; 1 refused, nothing changed; 2 an I/O or runtime
# failure, nothing changed (the destination untouched, no temp file left).
# Messages go to stderr and never carry file contents. They assume GNU
# coreutils and util-linux (the Linux node); where a tool lacks an option used
# here (busybox has no `cp --no-preserve`), the helper fails closed.

# tn_root_dir_ok DIR -- rc 0 when DIR is an absolute path and DIR and every
# parent up to / is a real directory (not a symlink), owned by uid 0 and not
# other-writable. Group write is refused in the directories these scripts own
# and everything below them (/var/log/telcoin, /etc/telcoin, /opt/telcoin,
# /usr/local/libexec/telcoin, /var/backups/telcoin, /var/lib/telcoin-staging,
# /var/lib/telcoin-p2p-allow, /run/telcoin, also under TN_ROOT_PREFIX). Above
# them, and in system paths the scripts do not own, a group-writable directory
# passes only when its group is a system group (gid below 1000): stock Ubuntu
# ships /var/log root:syslog 0775. A path with a "." or ".." component is
# refused. Reads only; prints nothing.
# (Copied into the VPN self-heal helper with declare -f: keep it self-contained.)
tn_root_dir_ok() {
    local d="${1:-}" st uid gid mode rel
    [[ "$d" == /* ]] || return 1
    case "/${d}/" in
        */./*|*/../*) return 1 ;;
    esac
    while :; do
        while [[ "$d" == */ && "$d" != / ]]; do
            d="${d%/}"
        done
        [[ -L "$d" ]] && return 1
        [[ -d "$d" ]] || return 1
        st="$(stat -c '%u %g %a' -- "$d" 2>/dev/null)" || return 1
        uid="${st%% *}"
        mode="${st##* }"
        gid="${st#* }"
        gid="${gid%% *}"
        [[ "$uid" == 0 && "$gid" =~ ^[0-9]+$ && "$mode" =~ ^[0-7]+$ ]] || return 1
        # The last two octal digits are group and other; 2, 3, 6 and 7 carry w.
        case "$mode" in
            *[2367]) return 1 ;;
            *[2367]?)
                rel="$d"
                if [[ -n "${TN_ROOT_PREFIX:-}" && "$rel" == "${TN_ROOT_PREFIX}"/* ]]; then
                    rel="${rel#"$TN_ROOT_PREFIX"}"
                fi
                case "${rel}/" in
                    /var/log/telcoin/*|/etc/telcoin/*|/opt/telcoin/*|/usr/local/libexec/telcoin/*|\
                    /var/backups/telcoin/*|/var/lib/telcoin-staging/*|/var/lib/telcoin-p2p-allow/*|/run/telcoin/*)
                        return 1 ;;
                esac
                (( 10#$gid < 1000 )) || return 1
                ;;
        esac
        [[ "$d" == / ]] && return 0
        d="${d%/*}"
        [[ -n "$d" ]] || d=/
    done
}

# TN_INFLIGHT_TMP -- the temp file tn_write_root_file or tn_install_root_binary
# is filling right now ("" otherwise). The EXIT traps of setup-node, update-node
# and edit-config call tn_remove_inflight_tmp, so a signal that ends the run
# between the temp file and its rename leaves no root-owned temp file behind.
TN_INFLIGHT_TMP=""

# TN_INFLIGHT_CRED -- the credential tn_store_credential has written and not yet
# moved into place (<dest>.new), "" otherwise.
TN_INFLIGHT_CRED=""

# tn_remove_inflight_tmp -- remove TN_INFLIGHT_TMP and TN_INFLIGHT_CRED when set,
# finish or undo a passphrase move (_tn_cred_switch) the run was stopped in
# (_tn_cred_on_exit; TN_CRED_EXIT_MSG then says what it did), and remove the
# release staging directories this run made (tn_staging_sweep). Never fails.
tn_remove_inflight_tmp() {
    if [[ -n "${TN_INFLIGHT_TMP:-}" ]]; then
        rm -f -- "$TN_INFLIGHT_TMP" 2>/dev/null || true
        TN_INFLIGHT_TMP=""
    fi
    if [[ -n "${TN_INFLIGHT_CRED:-}" ]]; then
        rm -f -- "$TN_INFLIGHT_CRED" 2>/dev/null || true
        TN_INFLIGHT_CRED=""
    fi
    if [[ -n "${_TN_CS_STATE:-}" ]] && declare -F _tn_cred_on_exit >/dev/null 2>&1; then
        _tn_cred_on_exit || true
    fi
    tn_staging_sweep || true
    return 0
}

# tn_write_root_file DEST MODE [GROUP] -- write stdin to DEST, owned
# root:GROUP (default root) with MODE. The content goes to a temp file in
# DEST's directory (mktemp: 0600 root while it is written), which gets its owner
# and mode and then replaces DEST in one rename (mv -fT). Readers see the old
# file or the new one, never a partial one, and rename(2) replaces the name
# without following it. Refused (rc 1): DEST not an absolute file path, DEST a
# directory or a symlink, MODE not 3 or 4 octal digits, GROUP not a plain group
# name, DEST's directory failing tn_root_dir_ok. rc 2: mktemp, the write, chown,
# chmod or the rename failed; DEST is untouched and the temp file removed. The
# temp file's path is in TN_INFLIGHT_TMP until the rename. Feed stdin from a
# here-string, a here-document or a file, not a pipe: the right-hand side of a
# pipe runs in a subshell that can outlive the caller.
tn_write_root_file() {
    local dest="${1:-}" mode="${2:-}" group="${3:-root}" dir tmp
    if [[ "$dest" != /* || "$dest" == */ ]]; then
        print_warn "tn_write_root_file: refusing '${dest}': not an absolute file path" >&2
        return 1
    fi
    if [[ ! "$mode" =~ ^[0-7]{3,4}$ ]]; then
        print_warn "tn_write_root_file: refusing mode '${mode}' for ${dest}" >&2
        return 1
    fi
    if [[ ! "$group" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
        print_warn "tn_write_root_file: refusing group '${group}' for ${dest}" >&2
        return 1
    fi
    if [[ -L "$dest" || -d "$dest" ]]; then
        print_warn "tn_write_root_file: refusing ${dest}: it is a symlink or a directory" >&2
        return 1
    fi
    dir="${dest%/*}"
    [[ -n "$dir" ]] || dir=/
    if ! tn_root_dir_ok "$dir"; then
        print_warn "tn_write_root_file: refusing ${dest}: ${dir} or a parent is not a root-owned, root-only-writable directory" >&2
        return 1
    fi
    tmp="$(mktemp "${dir}/.tn.XXXXXX" 2>/dev/null)" || tmp=""
    if [[ -z "$tmp" || ! -f "$tmp" ]]; then
        print_warn "tn_write_root_file: cannot create a temp file in ${dir}" >&2
        return 2
    fi
    TN_INFLIGHT_TMP="$tmp"
    if ! cat > "$tmp" \
        || ! chown -- "root:${group}" "$tmp" \
        || ! chmod -- "$mode" "$tmp" \
        || ! mv -f -T -- "$tmp" "$dest"; then
        rm -f -- "$tmp"
        TN_INFLIGHT_TMP=""
        print_warn "tn_write_root_file: writing ${dest} failed; it is unchanged" >&2
        return 2
    fi
    TN_INFLIGHT_TMP=""
    return 0
}

# tn_backup_file SRC [NAME] -- copy SRC into the root-only backup directory and
# print "<backup-path> <sha256>" on stdout (split it with ${out% *} and
# ${out##* }). The directory is TN_BACKUP_DIR (default /var/backups/telcoin),
# created 0700 when absent. The copy is a new 0600 root file made with
# `cp --no-preserve=all` under umask 077, so SRC's owner, mode and timestamps
# are not carried over. NAME (default SRC's file name) starts the backup's file
# name; every character outside A-Z a-z 0-9 . _ - (a "/" included) becomes "_".
# Refused (rc 1): SRC a symlink or not a regular file; the backup directory not
# absolute, a symlink, not owned by root, not mode 0700, or failing
# tn_root_dir_ok. rc 2: creating the directory, the copy or the hash failed
# (no partial backup is left).
tn_backup_file() {
    local src="${1:-}" name="${2:-}" bdir="${TN_BACKUP_DIR:-/var/backups/telcoin}" st tmp sum up d made=""
    if [[ -L "$src" || ! -f "$src" ]]; then
        print_warn "tn_backup_file: refusing '${src}': not a regular file (or a symlink)" >&2
        return 1
    fi
    [[ -n "$name" ]] || name="${src##*/}"
    name="${name//[^A-Za-z0-9._-]/_}"
    while [[ "$bdir" == */ && "$bdir" != / ]]; do
        bdir="${bdir%/}"
    done
    if [[ "$bdir" != /* || -L "$bdir" ]]; then
        print_warn "tn_backup_file: refusing backup directory '${bdir}': not absolute, or a symlink" >&2
        return 1
    fi
    if [[ ! -e "$bdir" ]]; then
        # Decide before creating anything: the nearest existing parent must pass
        # tn_root_dir_ok, so a refusal leaves no directory behind.
        up="${bdir%/*}"
        while [[ -n "$up" && ! -e "$up" && ! -L "$up" ]]; do
            up="${up%/*}"
        done
        [[ -n "$up" ]] || up=/
        if ! tn_root_dir_ok "$up"; then
            print_warn "tn_backup_file: refusing backup directory ${bdir}: ${up} or a parent is not a root-owned, root-only-writable directory" >&2
            return 1
        fi
        # umask 077 covers the parents -p creates; -m sets the leaf.
        # shellcheck disable=SC2174
        if ! ( umask 077; mkdir -p -m 0700 -- "$bdir" ); then
            print_warn "tn_backup_file: cannot create ${bdir}" >&2
            return 2
        fi
        made="$up"
    fi
    st="$(stat -c '%u %a' -- "$bdir" 2>/dev/null)" || st=""
    if [[ "$st" != "0 700" ]] || ! tn_root_dir_ok "$bdir"; then
        # Remove the (empty) directories this call just made, leaf first.
        d="$bdir"
        while [[ -n "$made" && "$d" != "$made" && "$d" == "${made%/}"/* ]]; do
            rmdir -- "$d" 2>/dev/null || break
            d="${d%/*}"
        done
        print_warn "tn_backup_file: refusing backup directory ${bdir}: it must be a root-owned 0700 directory under root-owned parents" >&2
        return 1
    fi
    tmp="$(mktemp "${bdir}/${name}.XXXXXX" 2>/dev/null)" || tmp=""
    if [[ -z "$tmp" || ! -f "$tmp" ]]; then
        print_warn "tn_backup_file: cannot create a backup file in ${bdir}" >&2
        return 2
    fi
    if ! ( umask 077; cp --no-preserve=all -- "$src" "$tmp" ); then
        rm -f -- "$tmp"
        print_warn "tn_backup_file: copying ${src} failed; no backup was made" >&2
        return 2
    fi
    sum="$(sha256sum < "$tmp" 2>/dev/null)" || sum=""
    sum="${sum%% *}"
    if [[ ! "$sum" =~ ^[0-9a-f]{64}$ ]]; then
        rm -f -- "$tmp"
        print_warn "tn_backup_file: hashing the copy of ${src} failed; no backup was made" >&2
        return 2
    fi
    printf '%s %s\n' "$tmp" "$sum"
}

# tn_restore_backup BACKUP SHA256 DEST MODE [GROUP] -- put a backup made by
# tn_backup_file back: when BACKUP still hashes to SHA256, write it to DEST via
# tn_write_root_file (same MODE, GROUP and return codes). Refused (rc 1): a hash
# mismatch, SHA256 not 64 lowercase hex digits, BACKUP a symlink or not a
# regular file, or BACKUP's directory failing tn_root_dir_ok (so nobody can swap
# the file between the hash and the write). DEST is untouched on refusal.
tn_restore_backup() {
    local backup="${1:-}" want="${2:-}" dest="${3:-}" mode="${4:-}" group="${5:-root}" bdir got
    if [[ -L "$backup" || ! -f "$backup" ]]; then
        print_warn "tn_restore_backup: refusing '${backup}': not a regular file (or a symlink)" >&2
        return 1
    fi
    if [[ ! "$want" =~ ^[0-9a-f]{64}$ ]]; then
        print_warn "tn_restore_backup: refusing ${backup}: the expected sha256 is malformed" >&2
        return 1
    fi
    bdir="${backup%/*}"
    [[ -n "$bdir" ]] || bdir=/
    if [[ "$backup" != /* ]] || ! tn_root_dir_ok "$bdir"; then
        print_warn "tn_restore_backup: refusing ${backup}: its directory is not root-owned and root-only-writable" >&2
        return 1
    fi
    got="$(sha256sum < "$backup" 2>/dev/null)" || got=""
    got="${got%% *}"
    if [[ "$got" != "$want" ]]; then
        print_warn "tn_restore_backup: refusing ${backup}: its sha256 does not match; ${dest} is unchanged" >&2
        return 1
    fi
    tn_write_root_file "$dest" "$mode" "$group" < "$backup"
}

# tn_install_root_binary SRC DEST -- install SRC as DEST, root:root 0755:
# `install` to DEST.new.<pid> in DEST's directory, then one rename over DEST
# (mv -fT). Refused (rc 1): SRC a symlink or not a regular file, DEST not an
# absolute file path, DEST a symlink or a directory, or DEST's directory failing
# tn_root_dir_ok. rc 2: install or the rename failed; DEST is untouched and the
# .new file removed. The .new file's path is in TN_INFLIGHT_TMP until the
# rename, and a DEST.new.<pid> an earlier run left (killed mid-install) is
# removed first: only root can create it in that directory.
tn_install_root_binary() {
    local src="${1:-}" dest="${2:-}" dir new stale
    if [[ -L "$src" || ! -f "$src" ]]; then
        print_warn "tn_install_root_binary: refusing '${src}': not a regular file (or a symlink)" >&2
        return 1
    fi
    if [[ "$dest" != /* || "$dest" == */ || -L "$dest" || -d "$dest" ]]; then
        print_warn "tn_install_root_binary: refusing '${dest}': not an absolute file path, or a symlink or directory" >&2
        return 1
    fi
    dir="${dest%/*}"
    [[ -n "$dir" ]] || dir=/
    if ! tn_root_dir_ok "$dir"; then
        print_warn "tn_install_root_binary: refusing ${dest}: ${dir} or a parent is not a root-owned, root-only-writable directory" >&2
        return 1
    fi
    for stale in "${dest}".new.[0-9]*; do
        if [[ -f "$stale" || -L "$stale" ]]; then
            rm -f -- "$stale"
        fi
    done
    new="${dest}.new.$$"
    rm -f -- "$new"
    TN_INFLIGHT_TMP="$new"
    if ! install -o root -g root -m 0755 -- "$src" "$new" \
        || ! mv -f -T -- "$new" "$dest"; then
        rm -f -- "$new"
        TN_INFLIGHT_TMP=""
        print_warn "tn_install_root_binary: installing ${dest} failed; it is unchanged" >&2
        return 2
    fi
    TN_INFLIGHT_TMP=""
    return 0
}

# tn_as_service_user CMD [ARG...] -- run CMD as SERVICE_USER:SERVICE_GROUP with
# no supplementary groups and no_new_privs set, without TN_BLS_PASSPHRASE in its
# environment and without fd 9 (the update lock), and return its exit code. Uses `setpriv --reuid --regid
# --clear-groups --no-new-privs`, or `runuser -u -g` where setpriv is missing
# (runuser does not set no_new_privs). The arguments pass through as separate
# words; nothing re-joins them into a shell string. rc 126 without running
# anything: no CMD, SERVICE_USER empty, unknown, malformed or uid 0, the group
# unknown or gid 0, or neither tool installed. SERVICE_GROUP defaults to the
# user's primary group.
tn_as_service_user() {
    local u="${SERVICE_USER:-}" g="${SERVICE_GROUP:-}" uid gid
    if [[ $# -eq 0 ]]; then
        print_warn "tn_as_service_user: no command given" >&2
        return 126
    fi
    if [[ ! "$u" =~ ^[A-Za-z_][A-Za-z0-9_.-]*[$]?$ ]]; then
        print_warn "tn_as_service_user: refusing service user '${u}'" >&2
        return 126
    fi
    uid="$(id -u "$u" 2>/dev/null)" || uid=""
    if [[ ! "$uid" =~ ^[0-9]+$ || "$uid" =~ ^0+$ ]]; then
        print_warn "tn_as_service_user: refusing service user '${u}': unknown or root" >&2
        return 126
    fi
    [[ -n "$g" ]] || g="$(id -gn "$u" 2>/dev/null)" || g=""
    if [[ "$g" =~ ^[0-9]+$ ]]; then
        gid="$g"
    elif [[ "$g" =~ ^[A-Za-z_][A-Za-z0-9_.-]*[$]?$ ]]; then
        gid="$(getent group "$g" 2>/dev/null | cut -d: -f3)" || gid=""
    else
        gid=""
    fi
    if [[ ! "$gid" =~ ^[0-9]+$ || "$gid" =~ ^0+$ ]]; then
        print_warn "tn_as_service_user: refusing service group '${g}': unknown or root" >&2
        return 126
    fi
    # 9>&- keeps the update lock's descriptor away from the child (on the
    # command itself: bash 3.2 leaks a descriptor closed on a function call).
    if command -v setpriv >/dev/null 2>&1; then
        env -u TN_BLS_PASSPHRASE setpriv --reuid "$uid" --regid "$gid" --clear-groups --no-new-privs -- "$@" 9>&-
        return
    fi
    if command -v runuser >/dev/null 2>&1; then
        runuser -u "$u" -g "$g" -- env -u TN_BLS_PASSPHRASE "$@" 9>&-
        return
    fi
    print_warn "tn_as_service_user: neither setpriv nor runuser is installed" >&2
    return 126
}

# -----------------------------------------------------------------------------
# CORE-1a: OWNERSHIP MIGRATION AND LOGS
# -----------------------------------------------------------------------------
#
# Layout (setup since COMMON_VERSION 2.0.0; older hosts via tn_migrate_ownership):
# only the data dir belongs to the service user. Install and config trees and the
# start scripts are root-owned; the log dir is root:telcoin-log 0750 with the two
# node log files pre-created root:telcoin-log 0640 (systemd opens them for the
# node, so the node needs no write access to the directory).

readonly TN_LOG_GROUP="telcoin-log"

# _tn_strip_gw MODE -- print octal MODE without the group and other write bits.
_tn_strip_gw() {
    printf '%04o\n' "$(( 8#${1:-0} & ~8#022 ))"
}

# _tn_parent_ready DIR -- rc 0 when DIR's parent passes tn_root_dir_ok, creating
# a missing parent chain root 0755 first. rc 1 refused, 2 mkdir failed.
_tn_parent_ready() {
    local parent="${1%/*}"
    [[ -n "$parent" ]] || parent=/
    if [[ ! -e "$parent" && ! -L "$parent" ]]; then
        ( umask 022; mkdir -p -- "$parent" ) || return 2
    fi
    if ! tn_root_dir_ok "$parent"; then
        print_error "Refusing ${1}: ${parent} or a parent is not a root-owned, root-only-writable directory."
        return 1
    fi
    return 0
}

# _tn_root_layout_dir DIR GROUP MODE -- make DIR a root:GROUP directory with MODE.
# Absent: created with install -d. Present: must be a real directory (not a
# symlink); only DIR itself gets the owner and mode, never its contents. rc 0, 1
# refused (DIR a symlink or not a directory, its parent not root-owned), 2 failed.
# A numeric MODE ends up exactly MODE: GNU chmod and install keep a directory's
# setuid and setgid bits for a numeric mode of fewer than five digits (an
# inherited g+s turns 0700 into 02700, which tn-p2p-allow-sync refuses), so it is
# padded to five digits (00700), which they apply to all twelve bits; BSD and
# busybox read 00700 as 0700.
_tn_root_layout_dir() {
    local dir="$1" group="$2" mode="$3" rc=0
    while [[ "$mode" =~ ^[01234567]{1,4}$ ]]; do mode="0${mode}"; done
    while [[ "$dir" == */ && "$dir" != / ]]; do dir="${dir%/}"; done
    if [[ "$dir" != /* ]]; then
        print_error "Refusing '${dir}': not an absolute path."
        return 1
    fi
    _tn_parent_ready "$dir" || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    if [[ -L "$dir" ]] || { [[ -e "$dir" ]] && [[ ! -d "$dir" ]]; }; then
        print_error "Refusing ${dir}: it is a symlink or not a directory."
        return 1
    fi
    if [[ ! -d "$dir" ]]; then
        install -d -o root -g "$group" -m "$mode" -- "$dir" || return 2
        return 0
    fi
    chown -h -- "root:${group}" "$dir" || return 2
    chmod -- "$mode" "$dir" || return 2
}

# _tn_data_layout_dir DIR -- make DIR the service user's data dir,
# SERVICE_USER:SERVICE_GROUP 0700. Absent: created with install -d. Present: it
# must be a real directory owned by the service user (its mode is set to 0700),
# or an empty root-owned directory (a fresh mount point; lost+found allowed),
# which is handed to the service user. Contents are never re-owned. rc 0, 1
# refused, 2 failed.
_tn_data_layout_dir() {
    local dir="$1" rc=0 suid owner entries
    while [[ "$dir" == */ && "$dir" != / ]]; do dir="${dir%/}"; done
    if [[ "$dir" != /* || "$dir" == / ]]; then
        print_error "Refusing data dir '${dir}': not an absolute path."
        return 1
    fi
    suid="$(id -u "${SERVICE_USER:-}" 2>/dev/null)" || suid=""
    if [[ ! "$suid" =~ ^[0-9]+$ || "$suid" =~ ^0+$ ]]; then
        print_error "Refusing data dir ${dir}: service user '${SERVICE_USER:-}' is unknown or root."
        return 1
    fi
    _tn_parent_ready "$dir" || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    if [[ -L "$dir" ]] || { [[ -e "$dir" ]] && [[ ! -d "$dir" ]]; }; then
        print_error "Refusing data dir ${dir}: it is a symlink or not a directory."
        return 1
    fi
    if [[ ! -d "$dir" ]]; then
        install -d -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m 0700 -- "$dir" || return 2
        return 0
    fi
    owner="$(stat -c %u -- "$dir" 2>/dev/null)" || owner=""
    if [[ "$owner" == "$suid" ]]; then
        chmod -- 0700 "$dir" || return 2
        return 0
    fi
    entries="$(ls -A -- "$dir" 2>/dev/null)" || entries="?"
    if [[ "$owner" == 0 ]] && [[ -z "$entries" || "$entries" == "lost+found" ]]; then
        chown -h -- "${SERVICE_USER}:${SERVICE_GROUP}" "$dir" || return 2
        chmod -- 0700 "$dir" || return 2
        return 0
    fi
    print_error "Refusing data dir ${dir}: it exists, is not empty and is owned by uid ${owner:-?}, not ${SERVICE_USER}."
    return 1
}

# tn_precreate_log_files LOG_DIR [SERVICE] -- make LOG_DIR/<SERVICE>.log and
# LOG_DIR/<SERVICE>-error.log (SERVICE defaults to SERVICE_NAME, then telcoin)
# root:telcoin-log 0640 regular files with one link. An existing such file
# keeps its content. A symlink, a file with other hard links or any other
# non-regular entry at either path is reported on stderr and replaced by an
# empty file (a directory there is refused). LOG_DIR must already pass
# tn_root_dir_ok. rc 0, 1 refused, 2 failed.
tn_precreate_log_files() {
    local dir="${1:-}" svc="${2:-${SERVICE_NAME:-telcoin}}" f path links
    if ! tn_root_dir_ok "$dir"; then
        print_error "Refusing to create log files in ${dir}: not a root-owned, root-only-writable directory."
        return 1
    fi
    for f in "${svc}.log" "${svc}-error.log"; do
        path="${dir}/${f}"
        if [[ -d "$path" && ! -L "$path" ]]; then
            print_error "Refusing ${path}: it is a directory."
            return 1
        fi
        if [[ -L "$path" ]] || { [[ -e "$path" ]] && [[ ! -f "$path" ]]; }; then
            print_warn "Replacing ${path}: it was a symlink or not a regular file." >&2
            rm -f -- "$path" || return 2
        elif [[ -f "$path" ]]; then
            links="$(stat -c %h -- "$path" 2>/dev/null)" || links=""
            if [[ "$links" != 1 ]]; then
                print_warn "Replacing ${path}: it had other hard links." >&2
                rm -f -- "$path" || return 2
            fi
        fi
        if [[ -f "$path" ]]; then
            chown -h -- "root:${TN_LOG_GROUP}" "$path" || return 2
            chmod -- 0640 "$path" || return 2
        else
            install -m 0640 -o root -g "$TN_LOG_GROUP" /dev/null "$path" || return 2
        fi
    done
    return 0
}

# _tn_logrotate_text SIZE -- the node-log logrotate config, rotating at SIZE.
# copytruncate: the node holds the file open (systemd appends to it), so the log
# is copied and truncated in place rather than renamed.
_tn_logrotate_text() {
    cat <<EOF
# Managed by tn-node-deployment (tn_install_logrotate). Node logs rotate when they reach 'size'.
${DEFAULT_LOG_DIR}/*.log {
    su root ${TN_LOG_GROUP}
    size ${1}
    maxsize 1G
    rotate 5
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
}
EOF
}

# tn_install_logrotate [SIZE] -- write the node-log rotation config
# (TN_LOGROTATE_FILE, default /etc/logrotate.d/telcoin) root 0644 through
# tn_write_root_file. Without SIZE an existing regular file is kept, so a size set
# from the UI survives, and a missing one gets the 100M template. With SIZE
# (^[0-9]+[KMG]$) the file is rewritten at that size. rc 0 written or kept; 1
# refused (bad SIZE, group telcoin-log missing, or the write refused); 2 the
# write failed.
tn_install_logrotate() {
    local size="${1:-}" dest="${TN_LOGROTATE_FILE:-/etc/logrotate.d/telcoin}" text
    if [[ -n "$size" && ! "$size" =~ ^[0-9]+[KMG]$ ]]; then
        print_warn "tn_install_logrotate: invalid size '${size}' (e.g. 100M, 1G)" >&2
        return 1
    fi
    if ! getent group "$TN_LOG_GROUP" >/dev/null 2>&1; then
        print_warn "tn_install_logrotate: group ${TN_LOG_GROUP} does not exist" >&2
        return 1
    fi
    if [[ -z "$size" ]]; then
        if [[ -f "$dest" && ! -L "$dest" ]]; then
            return 0
        fi
        size="100M"
    fi
    text="$(_tn_logrotate_text "$size")" || return 2
    tn_write_root_file "$dest" 0644 <<< "$text"
}

# _tn_root_binary_ok PATH -- rc 0 when PATH leads to a regular file owned by
# root and not group- or other-writable, and every step on the way is root's:
# PATH is resolved one component at a time, each directory entered must pass
# tn_root_dir_ok, and each symlink met (file or directory, at most 16) must be
# owned by root in a directory that passes tn_root_dir_ok; its target is then
# followed in turn, readlink by readlink. ".." leaves a directory that was
# already checked, so it is resolved by name. So root never runs a binary that
# another account could have placed or redirected. On rc 0, TN_ROOT_BINARY_REAL
# holds the file's resolved path: run that, not PATH.
TN_ROOT_BINARY_REAL=""
_tn_root_binary_ok() {
    local p="${1:-}" cur=/ rest comp next link st n=0
    TN_ROOT_BINARY_REAL=""
    [[ "$p" == /* ]] || return 1
    rest="${p#/}"
    while [[ -n "$rest" ]]; do
        if [[ "$rest" == */* ]]; then
            comp="${rest%%/*}"
            rest="${rest#*/}"
        else
            comp="$rest"
            rest=""
        fi
        case "$comp" in
            ""|.) continue ;;
            ..)
                cur="${cur%/*}"
                [[ -n "$cur" ]] || cur=/
                continue
                ;;
        esac
        next="${cur%/}/${comp}"
        if [[ -L "$next" ]]; then
            n=$((n + 1))
            [[ $n -le 16 ]] || return 1
            tn_root_dir_ok "$cur" || return 1
            # stat without -L reports the link itself.
            st="$(stat -c '%u' -- "$next" 2>/dev/null)" || return 1
            [[ "$st" == 0 ]] || return 1
            link="$(readlink -- "$next" 2>/dev/null)" || return 1
            [[ -n "$link" ]] || return 1
            if [[ "$link" == /* ]]; then
                cur=/
                link="${link#/}"
            fi
            if [[ -n "$rest" ]]; then
                rest="${link}/${rest}"
            else
                rest="$link"
            fi
            continue
        fi
        if [[ -n "$rest" ]]; then
            [[ -d "$next" ]] || return 1
            tn_root_dir_ok "$next" || return 1
            cur="$next"
            continue
        fi
        # The last component: the file itself.
        tn_root_dir_ok "$cur" || return 1
        [[ -f "$next" ]] || return 1
        st="$(stat -c '%u %a' -- "$next" 2>/dev/null)" || return 1
        [[ "${st%% *}" == 0 ]] || return 1
        case "${st##* }" in
            *[2367]?|*[2367]) return 1 ;;
        esac
        TN_ROOT_BINARY_REAL="$next"
        return 0
    done
    return 1
}

# tn_service_user_can_run FILE -- rc 0 when the service account (SERVICE_USER) can
# read and execute FILE. Asked as that account (tn_as_service_user) when it exists;
# before setup creates it, from the permission bits: FILE other-readable and
# other-executable, every directory above it other-searchable. rc 1 otherwise.
tn_service_user_can_run() {
    local f="${1:-}" d m
    [[ "$f" == /* && -f "$f" ]] || return 1
    if id -u "${SERVICE_USER:-}" >/dev/null 2>&1; then
        tn_as_service_user test -r "$f" 2>/dev/null || return 1
        tn_as_service_user test -x "$f" 2>/dev/null || return 1
        return 0
    fi
    m="$(stat -c %a -- "$f" 2>/dev/null)" || return 1
    [[ "$m" =~ ^[0-7]+$ ]] && (( (8#$m & 5) == 5 )) || return 1
    d="${f%/*}"
    while [[ -n "$d" ]]; do
        m="$(stat -c %a -- "$d" 2>/dev/null)" || return 1
        [[ "$m" =~ ^[0-7]+$ ]] && (( (8#$m & 1) == 1 )) || return 1
        d="${d%/*}"
    done
    return 0
}

# _tn_own_scan TREE SUID -- print "<reason>: <path>" for every entry under TREE
# (not TREE itself) that is a symlink, neither a regular file nor a directory, a
# regular file with more than one hard link, or owned by neither root nor uid
# SUID. Symlinks are never followed. rc 1 when anything was printed.
_tn_own_scan() {
    local tree="$1" suid="$2" p st found=0
    [[ -d "$tree" ]] || return 0
    while IFS= read -r -d '' p; do
        if [[ -L "$p" ]]; then
            printf 'symlink: %s\n' "$p"; found=1; continue
        fi
        if [[ ! -f "$p" && ! -d "$p" ]]; then
            printf 'not a file or directory: %s\n' "$p"; found=1; continue
        fi
        st="$(stat -c '%u %h' -- "$p" 2>/dev/null)" || st="? ?"
        if [[ "${st%% *}" != 0 && "${st%% *}" != "$suid" ]]; then
            printf 'owned by uid %s: %s\n' "${st%% *}" "$p"; found=1; continue
        fi
        if [[ -f "$p" && "${st##* }" != 1 ]]; then
            printf 'more than one hard link: %s\n' "$p"; found=1
        fi
    done < <(find -P "$tree" -mindepth 1 -print0 2>/dev/null)
    return "$found"
}

# _tn_own_mode PATH CUR -- "<group> <mode>" for an entry being re-owned by
# tn_migrate_ownership: the layout table for the files it names, else root and
# CUR without group and other write. bls-tpm.* stays readable by the service
# group, because the start script that unseals it runs as the service user.
_tn_own_mode() {
    local name="${1##*/}" cur="$2"
    case "$name" in
        .node-meta|.pending-update|bls-passphrase) printf 'root 0600\n' ;;
        node.env|bootstrap-peers.yaml|telcoin-network.version) printf 'root 0644\n' ;;
        telcoin-network|start-*.sh) printf 'root 0755\n' ;;
        bls-tpm.pub|bls-tpm.priv) printf '%s 0640\n' "${SERVICE_GROUP:-root}" ;;
        *) printf 'root %s\n' "$(_tn_strip_gw "$cur")" ;;
    esac
}

# _tn_own_apply TREE -- re-own every entry under TREE root (chown -h) with the
# mode from _tn_own_mode, parents before children. Each entry is checked again
# right before it is changed, when its directory is already root-owned. Prints
# "<reason>: <path>" and returns 1 for an entry that is now a symlink or not a
# file or directory; 2 when chown or chmod failed.
_tn_own_apply() {
    local tree="$1" p cur gm rc=0
    [[ -d "$tree" ]] || return 0
    while IFS= read -r -d '' p; do
        if [[ -L "$p" ]] || [[ ! -f "$p" && ! -d "$p" ]]; then
            printf 'symlink or special file: %s\n' "$p"
            rc=1
            continue
        fi
        cur="$(stat -c '%a' -- "$p" 2>/dev/null)" || { rc=2; continue; }
        if [[ -d "$p" ]]; then
            gm="root $(_tn_strip_gw "$cur")"
        else
            gm="$(_tn_own_mode "$p" "$cur")"
        fi
        if ! chown -h -- "root:${gm%% *}" "$p" || ! chmod -- "${gm##* }" "$p"; then
            rc=2
        fi
    done < <(find -P "$tree" -mindepth 1 -print0 2>/dev/null)
    return "$rc"
}

# _tn_own_move_start PRE SVC METHOD FN -- move the start wrapper an older release
# kept at <install>/start-<svc>.sh to tn_start_script_path METHOD (root 0755;
# docker alike), point the unit's references at the new path,
# reload systemd and remove the old file. Without a reload (no systemctl, or a
# TN_ROOT_PREFIX fixture tree) the old file is removed only under a fixture tree.
# rc 0 moved or nothing to move, 1 refused, 2 failed (the old file stays in use).
_tn_own_move_start() {
    local pre="$1" svc="$2" method="$3" fn="$4" old_real old new_real new unit body mode group rc=0
    old_real="${DEFAULT_INSTALL_DIR}/start-${svc}.sh"
    old="${pre}${old_real}"
    [[ -f "$old" && ! -L "$old" ]] || return 0
    # Both forms root 0755: neither holds a secret, and the UI reads the launch line.
    mode=0755
    group=root
    if [[ "$method" == "docker" ]]; then
        new_real="$(tn_start_script_path docker)" || return 1
    else
        new_real="$(tn_start_script_path source)" || return 1
    fi
    new="${pre}${new_real}"
    _tn_root_layout_dir "${new%/*}" root 0755 || return $?
    tn_write_root_file "$new" "$mode" "$group" < "$old" || return $?
    unit="${pre}/etc/systemd/system/${svc}.service"
    if [[ ! -f "$unit" || -L "$unit" ]] || ! grep -qF -- "$old_real" "$unit"; then
        "$fn" warn "The unit ${unit} does not name ${old_real}; the new start script ${new_real} is in place but unused until the unit is rewritten." || true
        return 0
    fi
    body="$(TN_OLD="$old_real" TN_NEW="$new_real" awk '
        { out = ""; line = $0
          while ((i = index(line, ENVIRON["TN_OLD"])) > 0) {
              out = out substr(line, 1, i - 1) ENVIRON["TN_NEW"]
              line = substr(line, i + length(ENVIRON["TN_OLD"]))
          }
          print out line }' "$unit")" || return 2
    tn_write_root_file "$unit" 0644 <<< "$body" || return $?
    if [[ -n "$pre" ]]; then
        rm -f -- "$old"
    elif command -v systemctl >/dev/null 2>&1 && systemctl daemon-reload; then
        rm -f -- "$old"
    else
        "$fn" warn "systemd was not reloaded; ${old_real} stays until the next daemon-reload." || true
        rc=0
    fi
    "$fn" log "Start script moved to ${new_real}; the unit uses it from the next restart." || true
    return "$rc"
}

# tn_migrate_ownership [progress-fn] -- move a host set up by an older release
# (the service user owning the install, config and log trees) to the root-owned
# layout. The caller holds the update lock. Never stops or restarts the node; a
# moved start script takes effect at the caller's next restart.
#   0. OWNERSHIP_LAYOUT=2 already in .node-meta (or no .node-meta): rc 0 at once.
#      Mainnet: rc 3 and nothing changed (a mainnet host is installed fresh).
#      Network not known (and not devnet): rc 1.
#   1. The install and config dirs themselves become root:root 0755, so the
#      service user can no longer add or rename entries in them.
#   2. Both trees (and /usr/local/libexec/telcoin) are scanned: a symlink, a
#      special file, a file with other hard links or an entry owned by neither
#      root nor the service user stops the migration with the list on stderr,
#      rc 1, nothing changed beyond step 1.
#   3. Every entry becomes root-owned (chown -h, never recursive, parents first)
#      with the layout table's mode (others keep theirs minus group and other
#      write); bls-tpm.* root:SERVICE_GROUP 0640.
#   4. The log dir becomes root:telcoin-log 0750, its two log files are made
#      root:telcoin-log 0640, a symlink there replaced (tn_precreate_log_files).
#   5. The start script moves to /usr/local/libexec/telcoin (_tn_own_move_start).
#      A binary node whose JSON logs (--log.file.directory) went into the log dir
#      gets them moved to NODE_LOG_DIR (tn_move_node_log_dir), and its start script
#      and unit are re-rendered (tn_rerender_node_launch) and systemd reloaded, so
#      the next start can reach that directory.
#   6. OWNERSHIP_LAYOUT=2 is recorded, and a warning says the node binary was
#      writable by the service user and should be reinstalled from a release.
# progress-fn is called as `fn step|log|warn MESSAGE` (default: stderr). Paths
# honour TN_ROOT_PREFIX. SERVICE_USER/SERVICE_GROUP default to .node-meta's
# HOST_SERVICE_USER/HOST_SERVICE_GROUP. rc 0 done or already, 1 refused (list
# printed), 2 a step failed (entries already re-owned stay root-owned), 3 mainnet.
tn_migrate_ownership() {
    local fn="${1:-}" pre="${TN_ROOT_PREFIX:-}" meta layout rc=0 net raw suid svc method
    local inst etc logd libexec list d nl
    nl=$'\n'
    if [[ -z "$fn" ]] || ! declare -F "$fn" >/dev/null 2>&1; then
        fn="_tn_wait_say"
    fi
    meta="${pre}${DEFAULT_CONFIG_DIR}/.node-meta"
    if [[ ! -e "$meta" && ! -L "$meta" ]]; then
        "$fn" log "No ${meta}; no installed node layout to migrate." || true
        return 0
    fi
    layout="$(meta_get OWNERSHIP_LAYOUT "$meta" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        "$fn" warn "OWNERSHIP_LAYOUT is set more than once in ${meta}; fix the file first." || true
        return 1
    fi
    if [[ "$layout" == "2" ]]; then
        return 0
    fi
    rc=0
    net="$(tn_detect_network "$meta" 2>/dev/null)" || net=""
    if [[ -z "$net" ]]; then
        raw="$(meta_get NETWORK "$meta" 2>/dev/null)" || raw=""
        [[ "$raw" == "devnet" ]] && net="devnet"
    fi
    if [[ "$net" == "mainnet" ]]; then
        "$fn" warn "This mainnet host was set up with service-user-owned install and config directories. It is not migrated in place: install it fresh with this release." || true
        return 3
    fi
    if [[ -z "$net" ]]; then
        "$fn" warn "Cannot tell this node's network from ${meta}; not migrating the ownership layout." || true
        return 1
    fi
    raw="$(meta_get HOST_SERVICE_USER "$meta" 2>/dev/null)" || raw=""
    [[ -n "$raw" ]] && SERVICE_USER="$raw"
    raw="$(meta_get HOST_SERVICE_GROUP "$meta" 2>/dev/null)" || raw=""
    [[ -n "$raw" ]] && SERVICE_GROUP="$raw"
    suid="$(id -u "${SERVICE_USER:-}" 2>/dev/null)" || suid=""
    if [[ ! "$suid" =~ ^[0-9]+$ || "$suid" =~ ^0+$ ]]; then
        "$fn" warn "The service user '${SERVICE_USER:-}' is unknown or root; not migrating." || true
        return 1
    fi
    rc=0
    method="$(meta_get INSTALL_METHOD "$meta" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        "$fn" warn "INSTALL_METHOD is set more than once in ${meta}; fix the file first." || true
        return 1
    fi
    svc="$(tn_resolve_service 2>/dev/null)" || svc="${SERVICE_NAME:-telcoin}"
    inst="${pre}${DEFAULT_INSTALL_DIR}"
    etc="${pre}${DEFAULT_CONFIG_DIR}"
    logd="${pre}${DEFAULT_LOG_DIR}"
    libexec="${pre}$(tn_start_script_path source)"
    libexec="${libexec%/*}"

    # The log dir (step 4) becomes root:telcoin-log: the group must exist before
    # step 1, so a missing group that cannot be created changes nothing.
    if [[ -e "$logd" || -L "$logd" ]] && ! _tn_log_group_ensure; then
        "$fn" warn "The log-reader group ${TN_LOG_GROUP} is missing and could not be created (groupadd --system ${TN_LOG_GROUP}); nothing was changed." || true
        return 1
    fi
    "$fn" step "Moving the install and config directories to root ownership..." || true
    # Step 1: the two top directories only.
    for d in "$inst" "$etc"; do
        [[ -e "$d" || -L "$d" ]] || continue
        rc=0
        _tn_root_layout_dir "$d" root 0755 || rc=$?
        [[ $rc -eq 0 ]] || return "$rc"
    done
    # Step 2: nothing is changed below the top directories if anything is off.
    list="$(_tn_own_scan "$inst" "$suid"; _tn_own_scan "$etc" "$suid"; _tn_own_scan "$libexec" "$suid")"
    if [[ -d "$libexec" ]] && ! tn_root_dir_ok "$libexec"; then
        [[ -z "$list" ]] || list="${list}${nl}"
        list="${list}not a root-owned directory: ${libexec}"
    fi
    if [[ -n "$list" ]]; then
        "$fn" warn "Found entries that need a review before the ownership migration (nothing below the top directories was changed):" || true
        printf '%s\n' "$list" >&2
        return 1
    fi
    # Step 3.
    for d in "$inst" "$etc"; do
        rc=0
        list="$(_tn_own_apply "$d")" || rc=$?
        if [[ $rc -ne 0 ]]; then
            [[ -z "$list" ]] || printf '%s\n' "$list" >&2
            "$fn" warn "Re-owning ${d} did not finish (rc ${rc}); entries already changed stay root-owned." || true
            return "$rc"
        fi
    done
    # Step 4: the log dir (P0-9) and its two files.
    if [[ -e "$logd" || -L "$logd" ]]; then
        rc=0
        _tn_root_layout_dir "$logd" "$TN_LOG_GROUP" 0750 || rc=$?
        [[ $rc -eq 0 ]] || return "$rc"
        tn_precreate_log_files "$logd" "$svc" || return $?
    fi
    # Step 5.
    rc=0
    _tn_own_move_start "$pre" "$svc" "${method:-binary}" "$fn" || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    rc=0
    tn_move_node_log_dir "$fn" || rc=$?
    if [[ $rc -eq 0 ]]; then
        rc=0
        tn_rerender_node_launch "" "$fn" || rc=$?
        if [[ $rc -ne 0 ]]; then
            "$fn" warn "The unit was not rewritten for the node log dir ${NODE_LOG_DIR:-}; the node cannot write its JSON logs after its next restart until it is (run sudo ./update-node.sh or sudo ./edit-config.sh --migrate-credential)." || true
        elif [[ -z "$pre" ]]; then
            systemctl daemon-reload 9>&- || "$fn" warn "systemctl daemon-reload failed; run it before the next node restart." || true
        fi
    fi
    rc=0
    # Re-check: nothing under the trees may be left service-user-owned or linked.
    list="$(_tn_own_scan "$inst" 0; _tn_own_scan "$etc" 0; _tn_own_scan "$libexec" 0)"
    if [[ -n "$list" ]]; then
        "$fn" warn "Entries appeared or changed during the migration; review them and run it again:" || true
        printf '%s\n' "$list" >&2
        return 1
    fi
    # Step 6.
    rc=0
    meta_set OWNERSHIP_LAYOUT 2 "$meta" || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    "$fn" log "Install, config and log directories are root-owned (OWNERSHIP_LAYOUT=2)." || true
    if [[ "${method:-binary}" != "docker" ]]; then
        "$fn" warn "The node binary was writable by the service user before this migration. Reinstall it from a verified release to be sure it was not replaced." || true
    fi
    return 0
}

# tn_node_log_dir_prepare DIR [USER] -- create the node's JSON log dir DIR (an
# existing one gets the same owner and mode) USER:telcoin-log 2750 with install
# -d, never recursively. The setgid bit gives what the node writes there the
# group telcoin-log; with the unit's UMask=0027 the log shipper (a telcoin-log
# member) can read it. USER defaults to SERVICE_USER. rc 0 done; 1 refused (a
# path that is not absolute, holds .., or is a symlink, a parent that fails
# tn_root_dir_ok, no telcoin-log group); 2 install failed.
tn_node_log_dir_prepare() {
    local d="${1:-}" user="${2:-${SERVICE_USER:-}}"
    [[ "$d" == /?* && "$d" != *..* && ! -L "$d" && -n "$user" ]] || return 1
    tn_root_dir_ok "${d%/*}" || return 1
    getent group "$TN_LOG_GROUP" >/dev/null 2>&1 || return 1
    install -d -o "$user" -g "$TN_LOG_GROUP" -m 2750 -- "$d" || return 2
}

# tn_move_node_log_dir [progress-fn] -- a binary node whose launch line writes
# its JSON logs (--log.file.directory) into the log dir or below it, other than
# into NODE_LOG_DIR, cannot reach that path in the root-owned layout (the log dir
# is root:telcoin-log 0750). Prepare NODE_LOG_DIR (.node-meta, default <log
# dir>/node; tn_node_log_dir_prepare as HOST_SERVICE_USER or SERVICE_USER), point
# the flag there, record the key and set the global NODE_LOG_DIR. Never restarts:
# the caller re-renders the unit (its ReadWritePaths= and log group follow
# NODE_LOG_DIR) and reloads systemd. rc 0 moved; 1 nothing to move (no binary
# launch line, no such flag, already in place); 2 failed (said; the flag is
# unchanged).
tn_move_node_log_dir() {
    local fn="${1:-}" line file cur want user logd rc=0
    if [[ -z "$fn" ]] || ! declare -F "$fn" >/dev/null 2>&1; then
        fn="_tn_wait_say"
    fi
    line="$(tn_node_launch_target 2>/dev/null)" || return 1
    file="${line##* }"
    [[ "$(_tn_launch_awk runner "$file" 2>/dev/null)" == binary\ * ]] || return 1
    cur="$(tn_launch_flag_get "$file" --log.file.directory 2>/dev/null)" || return 1
    cur="${cur%/}"
    logd="${DEFAULT_LOG_DIR%/}"
    [[ "$cur" == "$logd" || "$cur" == "$logd"/* ]] || return 1
    want="$(meta_get NODE_LOG_DIR 2>/dev/null || true)"
    [[ -n "$want" ]] || want="${logd}/node"
    want="${want%/}"
    [[ "$cur" != "$want" ]] || return 1
    user="$(meta_get HOST_SERVICE_USER 2>/dev/null || true)"
    user="${user:-$SERVICE_USER}"
    if ! tn_node_log_dir_prepare "${TN_ROOT_PREFIX:-}${want}" "$user"; then
        "$fn" warn "Could not prepare the node log dir ${want}; the node's JSON logs stay pointed at ${cur}, which it cannot reach in the root-owned layout. Turn log shipping off and on again (setup-observability.sh) to fix it." || true
        return 2
    fi
    tn_launch_flag_set "$file" --log.file.directory "$want" >/dev/null 2>&1 || rc=$?
    if [[ $rc -gt 1 ]]; then
        "$fn" warn "Could not point --log.file.directory at ${want} in ${file}; set it by hand." || true
        return 2
    fi
    NODE_LOG_DIR="$want"
    meta_set NODE_LOG_DIR "$want" >/dev/null 2>&1 \
        || "$fn" warn "Could not record NODE_LOG_DIR=${want} in .node-meta." || true
    "$fn" log "The node's JSON logs now go to ${want}." || true
    return 0
}

# -----------------------------------------------------------------------------
# INPUT VALIDATION HELPERS
# -----------------------------------------------------------------------------

# Validate IPv4 dotted-quad. Returns 0 if valid. The digits are listed one by
# one: in a UTF-8 locale [0-9] can match other digits, such as full-width ones,
# that bash arithmetic cannot read.
validate_ipv4() {
    local ip="$1" d='[0123456789]{1,3}'
    [[ "$ip" =~ ^(${d})\.(${d})\.(${d})\.(${d})$ ]] || return 1
    local IFS=.
    local -a octets=($ip)
    for octet in "${octets[@]}"; do
        (( octet >= 0 && octet <= 255 )) || return 1
    done
    return 0
}

# validate_ipv6 ADDR -- 0 when ADDR is an IPv6 address in the grammar of Rust's
# Ipv6Addr::from_str, which tn-p2p-allow-sync and libp2p parse with: groups of 1-4
# hex digits separated by ':', exactly 8 of them, or at most 7 around one '::'
# that stands for one or more zero groups. The last two groups may be written as
# a dotted IPv4 address (::ffff:192.0.2.1, 64:ff9b::192.0.2.1) whose octets are
# 0-255 without a leading zero. No zone (fe80::1%eth0), brackets, prefix or
# spaces; a single ':' never starts or ends it; at most 45 characters, the
# longest form (ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.255), so a long input
# costs no time. Pure bash, no process. The classes list their characters one by
# one: in a UTF-8 locale such as en_US.UTF-8, [0-9] and [a-f] also match other
# characters (full-width digits, Arabic-Indic digits, é) that the tool refuses.
validate_ipv6() {
    local ip="${1:-}" v4 part colons n=0 h='[0123456789ABCDEFabcdef]{1,4}'
    local q='(25[012345]|2[01234][0123456789]|1[0123456789][0123456789]|[123456789]?[0123456789])'
    local re_v4="^${q}\\.${q}\\.${q}\\.${q}\$" re_part="^${h}(:${h})*\$" re_full="^${h}(:${h}){7}\$"
    [[ ${#ip} -le 45 && "$ip" == *:* ]] || return 1
    # A dotted IPv4 tail is the last two groups: check it, then count it as 0:0.
    if [[ "$ip" == *.* ]]; then
        v4="${ip##*:}"
        [[ "$v4" =~ $re_v4 ]] || return 1
        ip="${ip%"$v4"}0:0"
    fi
    if [[ "$ip" != *::* ]]; then
        [[ "$ip" =~ $re_full ]]
        return
    fi
    [[ "$ip" != *:::* && "$ip" != *::*::* ]] || return 1
    # The groups before and after the one '::', each part empty or 1-4 hex digit
    # groups joined by single colons, at most 7 in all.
    for part in "${ip%%::*}" "${ip#*::}"; do
        [[ -n "$part" ]] || continue
        [[ "$part" =~ $re_part ]] || return 1
        colons="${part//[!:]/}"
        n=$((n + ${#colons} + 1))
    done
    [[ $n -le 7 ]]
}

# Validate a public-facing IP (IPv4 or IPv6).
validate_public_ip() {
    local ip="$1"
    validate_ipv4 "$ip" || validate_ipv6 "$ip"
}

# Validate a TCP/UDP port (1-65535).
validate_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] || return 1
    (( port >= 1 && port <= 65535 )) || return 1
    return 0
}

# Validate an IP:PORT pair (used for metrics address).
validate_ip_port() {
    local val="$1"
    local ip="${val%:*}"
    local port="${val##*:}"
    [[ "$ip" != "$val" ]] || return 1
    validate_ipv4 "$ip" || return 1
    validate_port "$port" || return 1
    return 0
}

# Validate a libp2p multiaddr in the shapes this suite uses:
#   /ip4/<ipv4>/udp/<port>/quic-v1
#   /ip6/<ipv6>/udp/<port>/quic-v1
validate_multiaddr() {
    local addr="$1"
    if [[ "$addr" =~ ^/ip4/([^/]+)/udp/([0-9]+)/quic-v1$ ]]; then
        local ip="${BASH_REMATCH[1]}"
        local port="${BASH_REMATCH[2]}"
        # Accept 0.0.0.0 as a valid wildcard binding.
        [[ "$ip" == "0.0.0.0" ]] || validate_ipv4 "$ip" || return 1
        validate_port "$port" || return 1
        return 0
    fi
    if [[ "$addr" =~ ^/ip6/([^/]+)/udp/([0-9]+)/quic-v1$ ]]; then
        local ip="${BASH_REMATCH[1]}"
        local port="${BASH_REMATCH[2]}"
        [[ "$ip" == "::" ]] || validate_ipv6 "$ip" || return 1
        validate_port "$port" || return 1
        return 0
    fi
    return 1
}

# Image repositories. Each network has its own package, and the channel is a
# function of the release tag: the release pipeline publishes a vX.Y.Z release to
# TN_MAINNET_IMAGE_REPO and a testnet release (tn_release_tag_ok) to
# TN_TESTNET_IMAGE_REPO. Every stage derives the network's package again from the
# network (tn_docker_repo_for), so a mainnet path never names the testnet package
# and the reverse.
readonly TN_MAINNET_IMAGE_REPO="ghcr.io/telcoin-association/tn-mainnet"
readonly TN_TESTNET_IMAGE_REPO="ghcr.io/telcoin-association/tn-testnet"
# The single package earlier script releases named for both networks. No release
# was ever published there. It stays in the testnet and devnet lists
# (TN_TESTNET_IMAGE_REPOS, TN_DEVNET_IMAGE_REPOS) only so that a container already
# running from it is recognised (remove-node, the status screens); a new pull never
# takes it (tn_docker_pull_repo_ok), and mainnet never accepts it.
readonly TN_GHCR_LEGACY_IMAGE_REPO="ghcr.io/telcoin-association/telcoin-network"
# The package the node team's dev images (devnet among them) are pushed to. Devnet
# only, by digest: TN_DEVNET_IMAGE_REPOS lists it for a running container and for
# a new pull; testnet and mainnet never accept it.
readonly TN_DEV_IMAGE_REPO="ghcr.io/telcoin-association/tn-dev"
# network-gated: documents the legacy testnet repository; tn_docker_repos_for never gives it to mainnet
# The testnet images of the releases made before signed releases, v0.16.0-adiri among them,
# network-gated: names the legacy testnet repository; no mainnet path takes it
# are in the Artifact Registry adiri repository (TN_TESTNET_LEGACY_IMAGE_REPO;
# GAR_IMAGE_BASE is its older name, kept for the scripts and tests that read it).
# The legacy repository is read only while the testnet channel has no release on
# GitHub, and for images recorded from it.
# network-gated: legacy testnet repository; tn_docker_repos_for lists it for testnet and devnet, never mainnet
readonly TN_TESTNET_LEGACY_IMAGE_REPO="us-docker.pkg.dev/telcoin-network/tn-public/adiri"
readonly GAR_IMAGE_BASE="$TN_TESTNET_LEGACY_IMAGE_REPO"
# network-gated: tag list of the legacy testnet repository; nothing in this release reads it
readonly GAR_TAGS_URL="https://us-docker.pkg.dev/v2/telcoin-network/tn-public/adiri/tags/list"
# Fallback only while testnet has no signed release, or neither GitHub nor the
# network-gated: the testnet fallback image (latest_docker_image, testnet only)
# registry answers: v0.16.0-adiri by digest (the Docker-Content-Digest the legacy
# registry served for that tag on 2026-10-15).
# network-gated: testnet fallback tag, used only on testnet paths (latest_docker_image, tn_docker_release_tag_for, _setup_tag_example, edit_docker_image)
readonly DEFAULT_DOCKER_TAG="v0.16.0-adiri"
readonly DEFAULT_DOCKER_IMAGE="${GAR_IMAGE_BASE}@sha256:b905b0982e87d5ca608e2f29192d0c5582793ae0043630074cddb9be1162ffea"

# The GitHub Releases API of telcoin-network: the source of each channel's newest release.
readonly TN_RELEASES_API_URL="https://api.github.com/repos/Telcoin-Association/telcoin-network/releases?per_page=100"

# latest_docker_image [NETWORK] -- the newest release image of NETWORK (default:
# the NETWORK global, else testnet) by digest, <repo>@sha256:<hex>. The release
# is the newest final the channel has on GitHub (tn_release_newest_tag), and its
# image is the one its signed IMAGE_DIGEST names (tn_fetch_release_image), never
# the registry's digest. When that release fails a check (a bad signature, a hash
# that differs, a repository the scripts do not accept) nothing is offered: rc 1
# on both networks, with the reason on stderr. When its signed files cannot be
# downloaded or checked (not published yet, network, gpg or a key file missing),
# testnet takes DEFAULT_DOCKER_IMAGE with a warning that gives the reason, and
# mainnet gets rc 1. Never a tag, a release candidate, latest, hot-patch or
# devnet tags.
# Mirrors the UI's latest_docker_image. On testnet only, while the channel has no
# release (or the Releases API cannot be read), the newest final tag of the
# legacy repository (TN_TESTNET_LEGACY_IMAGE_REPO) by its registry digest, else
# DEFAULT_DOCKER_IMAGE, each with a warning on stderr. Mainnet never falls back.
# rc 1 and nothing on stdout for devnet (it has no releases: its images are
# named by digest), a network without a repository, or when nothing can be
# resolved.
latest_docker_image() {
    local net="${1:-${NETWORK:-testnet}}" repo tag best="" digest img why rc=0
    tn_docker_repo_for "$net" >/dev/null || return 1
    if tag="$(tn_release_newest_tag "$net")"; then
        img="$(tn_fetch_release_image "$tag" "$net")" || rc=$?
        if [[ $rc -eq 0 ]]; then
            printf '%s\n' "$img"
            return 0
        fi
        if [[ $rc -ne 2 ]]; then
            print_warn "Release ${tag} did not verify (see above); no image is offered until it does. A release whose files fail a check is never replaced by the registry's answer or by the pinned default." >&2
            return 1
        fi
        why="its signed files could not be downloaded or checked (see above)"
        if [[ "$net" != "testnet" ]]; then
            print_warn "Release ${tag} gave no verified image digest: ${why}. A ${net} image is taken only from a signed release." >&2
            return 1
        fi
        print_warn "Release ${tag} gave no verified image digest: ${why}. The registry is not asked for a published release; offering ${DEFAULT_DOCKER_TAG} (${DEFAULT_DOCKER_IMAGE}) instead (testnet only)." >&2
        printf '%s\n' "$DEFAULT_DOCKER_IMAGE"
        return 0
    fi
    [[ "$net" == "testnet" ]] || return 1
    repo="$TN_TESTNET_LEGACY_IMAGE_REPO"
    best="$(tn_registry_tags "$repo" \
        | while IFS= read -r tag; do if tn_release_tag_final "$net" "$tag"; then printf '%s\n' "$tag"; fi; done \
        | tn_release_tags_sort | tail -n 1)" || best=""
    if [[ -n "$best" ]]; then
        if digest="$(tn_registry_digest "$repo" "$best")"; then
            print_warn "Taking ${repo}:${best}, the newest image of the legacy repository, by the digest the registry serves; no signed release confirms it (testnet only)." >&2
            printf '%s@%s\n' "$repo" "$digest"
            return 0
        fi
        print_warn "The registry lists ${repo}:${best} but gave no digest for it." >&2
    fi
    print_warn "Could not read the newest image from ${repo}; offering ${DEFAULT_DOCKER_TAG} (${DEFAULT_DOCKER_IMAGE})." >&2
    printf '%s\n' "$DEFAULT_DOCKER_IMAGE"
    return 0
}

# tn_release_newest_tag NETWORK -- print the newest final release tag NETWORK has
# on GitHub, from the first 100 releases of TN_RELEASES_API_URL: drafts are
# network-gated: every testnet release is a prerelease; mainnet skips prereleases
# skipped; prereleases count on testnet (every Adiri release is one) and are
# skipped on mainnet; the tag must pass tn_release_tag_final (no release
# candidate), and the newest is the highest by tn_release_tag_key. rc 1 and
# nothing on stdout when no release matches ("no ... release is published" on
# stderr) or the API cannot be read ("cannot read" on stderr), and for a network
# without releases.
tn_release_newest_tag() {
    local net="${1:-}" json best
    case "$net" in
        testnet|mainnet) ;;
        *) return 1 ;;
    esac
    if ! json="$(curl --proto '=https' --tlsv1.2 -sf --max-time 10 \
        -H 'Accept: application/vnd.github+json' -A 'telcoin-node-scripts' \
        --url "$TN_RELEASES_API_URL" 2>/dev/null)" || [[ "$json" != *"["* ]]; then
        print_warn "Cannot read the telcoin-network releases from GitHub (${TN_RELEASES_API_URL%%\?*}), so the newest ${net} release is unknown." >&2
        return 1
    fi
    # The three fields each release object has, in document order. A string value
    # never matches here: its quotes are escaped inside JSON text.
    best="$(printf '%s' "$json" \
        | grep -oE '"(tag_name|draft|prerelease)"[[:space:]]*:[[:space:]]*("[^"\\]*"|true|false)' \
        | awk -v net="$net" '
            {
                k = $0; sub(/^"/, "", k); sub(/".*/, "", k)
                v = $0; sub(/^[^:]*:[[:space:]]*/, "", v); gsub(/"/, "", v)
                f[k] = v; n++
                if (n == 3) {
                    if (f["draft"] == "false" && (net == "testnet" || f["prerelease"] == "false")) print f["tag_name"]
                    n = 0; split("", f)
                }
            }' \
        | while IFS= read -r t; do if tn_release_tag_final "$net" "$t"; then printf '%s\n' "$t"; fi; done \
        | tn_release_tags_sort | tail -n 1)" || best=""
    if [[ -z "$best" ]]; then
        print_warn "No ${net} release is published on GitHub yet." >&2
        return 1
    fi
    printf '%s\n' "$best"
}

# tn_docker_ref_ok IMAGE -- rc 0 when IMAGE has the shape of an image reference
# (registry/path:tag or registry/path@sha256:digest): no whitespace, no leading -,
# only letters, digits and . _ / : @ -. Shape only; which images may run is
# tn_docker_image_allowed's call (validate_docker_image applies both).
tn_docker_ref_ok() {
    local img="${1:-}"
    [[ -n "$img" && "$img" != -* ]] || return 1
    [[ "$img" =~ [[:space:]] ]] && return 1
    [[ "$img" == *:* ]] || return 1
    [[ "$img" =~ ^[A-Za-z0-9._/:@-]+$ ]] || return 1
    return 0
}

# validate_docker_image IMAGE [NETWORK] -- rc 0 when IMAGE has the shape of an
# image reference and tn_docker_image_allowed accepts it for NETWORK: this
# network's repository by digest, or by a release tag until digests are required.
validate_docker_image() {
    tn_docker_ref_ok "${1:-}" || return 1
    tn_docker_image_allowed "${1:-}" "${2:-}"
}

# tn_passphrase_ok VALUE [NETWORK] -- rc 0 when VALUE can be a BLS key
# passphrase: not empty, no CR or LF anywhere, and no whitespace at either end.
# Whitespace here is the six ASCII characters space, tab, LF, VT, FF and CR
# (the C locale's [[:space:]]); the node's stdin reader trims trailing
# whitespace, so such a value would not round-trip. With NETWORK mainnet the
# value must also be at least 16 bytes long: bytes, not characters (counted
# with LC_ALL=C wc -c), so a multibyte character counts once per byte. Any
# other NETWORK gets the base rules only. Prints nothing; the value stays in
# builtins and never reaches a command line.
tn_passphrase_ok() {
    local v="${1-}" net="${2:-}" ws n
    ws=$' \t\n\v\f\r'
    [[ -n "$v" ]] || return 1
    case "$v" in
        *$'\n'*|*$'\r'*) return 1 ;;
        ["$ws"]*|*["$ws"]) return 1 ;;
    esac
    if [[ "$net" == mainnet ]]; then
        n="$(printf '%s' "$v" | LC_ALL=C wc -c)" || return 1
        n="${n//[!0-9]/}"
        [[ -n "$n" ]] || return 1
        (( n >= 16 )) || return 1
    fi
    return 0
}

# tn_release_tag_ok NETWORK TAG -- rc 0 when TAG is a release tag of NETWORK:
# network-gated: the testnet tag form, documented beside the mainnet one
# testnet vX.Y.Z-adiri, or its release candidate vX.Y.Z-adiri-rcN (N from 1, no
# leading zero); mainnet vX.Y.Z, finals only (X, Y and Z are 0 or digits that
# do not start with 0, as the release pipeline's TAG_RE has them; nothing
# before or after); devnet a name of letters, digits and . _ - that starts with
# a letter or digit and ends in -devnet (v0.2.0-devnet). Any other NETWORK is
# rc 1. The one place that says which tags the source picker, the updater and
# the Docker tag filter accept when a tag is named. A pick of the newest release
# takes finals only (tn_release_tag_final), so a release candidate runs only
# when it is named. A devnet tag only names a devnet build: devnet has no signed
# releases, so its images run by digest and no devnet tag resolves to an image
# (tn_docker_image_for_tag) or is ever picked.
tn_release_tag_ok() {
    local net="${1:-}" tag="${2:-}" n re an
    n='(0|[1-9][0-9]*)'
    # The ASCII letters and digits spelled out: a range such as A-Z also matches
    # accented letters in some locales.
    an='abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'
    case "$net" in
        # network-gated: testnet tag form, in the testnet arm of the network case
        testnet) re="^v${n}\.${n}\.${n}-adiri(-rc[1-9][0-9]*)?$" ;;
        mainnet) re="^v${n}\.${n}\.${n}$" ;;
        devnet) re="^[${an}][${an}._-]*-devnet$" ;;
        *) return 1 ;;
    esac
    [[ "$tag" =~ $re ]]
}

# tn_release_tag_final NETWORK TAG -- rc 0 when TAG passes tn_release_tag_ok and
# is a final release, not a release candidate: what a newest-release pick may
# offer (latest_docker_image, tn_release_newest_tag, the pickers, --check).
# Always rc 1 on devnet, so no newest-release pick turns on there (its tags have
# no release order, tn_release_tag_key, and no signed release).
tn_release_tag_final() {
    [[ "${1:-}" != "devnet" ]] || return 1
    tn_release_tag_ok "${1:-}" "${2:-}" || return 1
    [[ "${2:-}" != *-rc[0-9]* ]]
}

# tn_release_tag_grammar -- the release tag forms, for messages.
tn_release_tag_grammar() {
    # network-gated: message that lists the tag form of every network
    printf '%s\n' "testnet vX.Y.Z-adiri or the release candidate vX.Y.Z-adiri-rcN, mainnet vX.Y.Z, devnet <name>-devnet; release candidates are testnet only"
}

# _tn_release_tag_key TAG -- set TN_RELEASE_TAG_KEY to TAG's sort key (see
# tn_release_tag_key) without a subshell; rc 1 and an empty key otherwise.
_tn_release_tag_key() {
    local re x y z r
    TN_RELEASE_TAG_KEY=""
    # network-gated: accepts the testnet suffix to order tags; tn_release_tag_ok judges the network
    re='^v([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})(-adiri)?(-rc([1-9][0-9]{0,7}))?$'
    [[ "${1:-}" =~ $re ]] || return 1
    x=$((10#${BASH_REMATCH[1]}))
    y=$((10#${BASH_REMATCH[2]}))
    z=$((10#${BASH_REMATCH[3]}))
    r="${BASH_REMATCH[6]}"
    [[ -n "$r" ]] || r=999999999
    printf -v TN_RELEASE_TAG_KEY '%09d %09d %09d %09d' "$x" "$y" "$z" "$r"
}

# tn_release_tag_key TAG -- print TAG's sort key "X Y Z R", each field nine
# digits, zero-padded, so keys order the same as text (LC_ALL=C sort) and as
# numbers: R is N for the release candidate -rcN and 999999999 for a final, so
# rc1 < rc2 < the final of the same X.Y.Z < any rc of a higher X.Y.Z.
# network-gated: the testnet suffix tn_release_tag_key orders; the network is judged elsewhere
# TAG is vX.Y.Z with an optional -adiri and an optional -rcN (the network is
# not judged here: that is tn_release_tag_ok). rc 1 and nothing for anything else.
tn_release_tag_key() {
    _tn_release_tag_key "${1:-}" || return 1
    printf '%s\n' "$TN_RELEASE_TAG_KEY"
}

# tn_release_tag_newer A B -- rc 0 when release tag A is newer than release tag
# B by tn_release_tag_key (rc2 over rc1 and a final over its rc are newer; an rc
# over its final is older). rc 1 when A is the same or older, 2 when either is
# not a release tag form.
tn_release_tag_newer() {
    local a b
    _tn_release_tag_key "${1:-}" || return 2
    a="$TN_RELEASE_TAG_KEY"
    _tn_release_tag_key "${2:-}" || return 2
    b="$TN_RELEASE_TAG_KEY"
    [[ "$a" != "$b" ]] || return 1
    [[ "$(printf '%s\n%s\n' "$a" "$b" | LC_ALL=C sort | tail -n 1)" == "$a" ]]
}

# tn_release_tags_sort -- read release tags on stdin, one per line, and print
# them oldest first by tn_release_tag_key, each once. Lines that are not a
# release tag form are dropped.
tn_release_tags_sort() {
    local t
    while IFS= read -r t; do
        _tn_release_tag_key "$t" || continue
        printf '%s %s\n' "$TN_RELEASE_TAG_KEY" "$t"
    done | LC_ALL=C sort -u | awk '{ print $5 }'
}

# -----------------------------------------------------------------------------
# RPC URL, RELEASE FLOOR AND CHAIN ID CHECKS
# -----------------------------------------------------------------------------

# _tn_ipv4_strict <a.b.c.d> — rc 0 for a dotted quad with every octet 0-255 and
# no leading zeros (010.0.0.1 is ambiguous: some resolvers read it as octal).
_tn_ipv4_strict() {
    local ip="${1:-}" a="" b="" c="" d="" o
    [[ "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || return 1
    IFS=. read -r a b c d <<<"$ip"
    for o in "$a" "$b" "$c" "$d"; do
        [[ "$o" =~ ^(0|[1-9][0-9]{0,2})$ ]] || return 1
        (( 10#$o <= 255 )) || return 1
    done
    return 0
}

# _tn_ipv6_strict <addr> — rc 0 for an IPv6 address in full or compressed form,
# with an optional IPv4 tail (::ffff:10.0.0.1). Zone ids (%eth0) are refused.
_tn_ipv6_strict() {
    local ip="${1:-}" tail g n compressed
    local -a groups=()
    [[ -n "$ip" && "$ip" =~ ^[0-9A-Fa-f:.]+$ && "$ip" == *:* ]] || return 1
    if [[ "$ip" == *.* ]]; then
        # An IPv4 tail stands in for the last two groups.
        tail="${ip##*:}"
        _tn_ipv4_strict "$tail" || return 1
        ip="${ip%"$tail"}0:0"
    fi
    [[ "$ip" != *:::* ]] || return 1
    compressed=0
    if [[ "$ip" == *::* ]]; then
        [[ "${ip/::/}" != *::* ]] || return 1
        compressed=1
    else
        # Without "::" the address can neither start nor end with a colon.
        [[ "$ip" != :* && "$ip" != *: ]] || return 1
    fi
    IFS=: read -r -a groups <<<"$ip"
    n=0
    for g in ${groups[@]+"${groups[@]}"}; do
        [[ -n "$g" ]] || continue
        [[ "$g" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
        n=$(( n + 1 ))
    done
    if [[ "$compressed" == "1" ]]; then
        (( n <= 7 )) || return 1
    else
        (( n == 8 )) || return 1
    fi
    return 0
}

# _tn_url_split <url> — print "<scheme> <host> <port|->" for a URL of the shape
# validate_rpc_url accepts: http, https, ws or wss (lowercase); no userinfo; a
# path and query drawn from letters, digits and . _ ~ % / : @ + , ; = & ? -; no
# fragment. An IPv6 host keeps its brackets. rc 1 when the shape is wrong; the
# host and port values themselves are checked by the caller.
_tn_url_split() {
    local url="${1:-}" url_re v6_re name_re scheme auth host colon port
    url_re='^(https?|wss?)://([^/?#@]+)(/[A-Za-z0-9._~%/:@+,;=&-]*)?([?][A-Za-z0-9._~%/:@+,;=&?-]*)?$'
    v6_re='^(\[[0-9A-Fa-f:.]+\])(:([0-9]*))?$'
    name_re='^([A-Za-z0-9.-]+)(:([0-9]*))?$'
    [[ "$url" =~ $url_re ]] || return 1
    scheme="${BASH_REMATCH[1]}"
    auth="${BASH_REMATCH[2]}"
    if [[ "$auth" =~ $v6_re ]] || [[ "$auth" =~ $name_re ]]; then
        host="${BASH_REMATCH[1]}"
        colon="${BASH_REMATCH[2]}"
        port="${BASH_REMATCH[3]}"
    else
        return 1
    fi
    # "host:" with no port number is malformed.
    [[ -z "$colon" || -n "$port" ]] || return 1
    printf '%s %s %s\n' "$scheme" "$host" "${port:--}"
}

# _tn_host_ok <host> — rc 0 for "[IPv6]", a strict IPv4 dotted quad, or a DNS
# name: dot-separated labels of up to 63 letters, digits and inner hyphens,
# 253 characters at most, and a last label that is not all digits.
_tn_host_ok() {
    local host="${1:-}" label=""
    local -a labels=()
    if [[ "$host" == \[*\] ]]; then
        host="${host#\[}"
        host="${host%\]}"
        if _tn_ipv6_strict "$host"; then return 0; fi
        return 1
    fi
    [[ -n "$host" && ${#host} -le 253 ]] || return 1
    if [[ "$host" =~ ^[0-9.]+$ ]]; then
        if _tn_ipv4_strict "$host"; then return 0; fi
        return 1
    fi
    [[ "$host" != .* && "$host" != *. && "$host" != *..* ]] || return 1
    IFS=. read -r -a labels <<<"$host"
    for label in ${labels[@]+"${labels[@]}"}; do
        [[ "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || return 1
    done
    [[ ! "$label" =~ ^[0-9]+$ ]] || return 1
    return 0
}

# validate_rpc_url <url> [http|ws|any] — rc 0 when <url> is a usable RPC
# endpoint: http:// or https:// (mode http), ws:// or wss:// (mode ws), or any
# of the four (mode any, the default); a DNS name, IPv4 address or [IPv6] host;
# an optional port 1-65535; an optional path and query. Refused: userinfo
# (user@host), whitespace, quotes, backticks, control characters, a fragment,
# an uppercase scheme, and anything over 512 characters. No output.
validate_rpc_url() {
    local url="${1:-}" mode="${2:-any}" parts scheme="" host="" port=""
    [[ -n "$url" && ${#url} -le 512 ]] || return 1
    case "$url" in
        *[[:space:][:cntrl:]]*|*\"*|*\'*|*\`*) return 1 ;;
    esac
    parts="$(_tn_url_split "$url")" || return 1
    read -r scheme host port <<<"$parts"
    case "$mode" in
        http) [[ "$scheme" == "http" || "$scheme" == "https" ]] || return 1 ;;
        ws)   [[ "$scheme" == "ws" || "$scheme" == "wss" ]] || return 1 ;;
        any)  ;;
        *)    return 1 ;;
    esac
    if [[ "$port" != "-" ]]; then
        [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
        (( 10#$port >= 1 && 10#$port <= 65535 )) || return 1
    fi
    if _tn_host_ok "$host"; then return 0; fi
    return 1
}

# _tn_ipv4_is_private <a.b.c.d> — rc 0 for 0/8, 10/8, 100.64/10, 127/8,
# 169.254/16, 172.16/12 and 192.168/16. The address must already be valid.
_tn_ipv4_is_private() {
    local a="" b=""
    IFS=. read -r a b _ <<<"${1:-}"
    [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]] || return 1
    a=$(( 10#$a ))
    b=$(( 10#$b ))
    case "$a" in
        0|10|127) return 0 ;;
    esac
    if (( a == 100 && b >= 64 && b <= 127 )); then return 0; fi
    if (( a == 169 && b == 254 )); then return 0; fi
    if (( a == 172 && b >= 16 && b <= 31 )); then return 0; fi
    if (( a == 192 && b == 168 )); then return 0; fi
    return 1
}

# _tn_ipv6_is_private <addr> — rc 0 for :: and ::1, link-local fe80::/10, unique
# local fc00::/7, and an IPv4-mapped (::ffff:a.b.c.d) private address. Takes a
# valid, lowercase address without brackets.
_tn_ipv6_is_private() {
    local h="${1:-}" first tail
    if [[ "$h" == *.* ]]; then
        tail="${h##*:}"
        if [[ "${h%"$tail"}" =~ ^[0:]*ffff:$ ]] && _tn_ipv4_is_private "$tail"; then
            return 0
        fi
        return 1
    fi
    # Unspecified (all zero) or loopback (all zero, last group 1).
    if [[ "$h" =~ ^[0:]+$ ]]; then return 0; fi
    if [[ "${h%:*}" =~ ^[0:]*$ && "${h##*:}" =~ ^0{0,3}1$ ]]; then return 0; fi
    first="${h%%:*}"
    [[ -n "$first" ]] || return 1
    first="0000${first}"
    first="${first:${#first}-4}"
    case "$first" in
        fc*|fd*|fe8*|fe9*|fea*|feb*) return 0 ;;
    esac
    return 1
}

# rpc_url_is_private <url> — rc 0 when the URL points somewhere only this host or
# its private network can reach: loopback, RFC 1918, link-local, 100.64.0.0/10
# (carrier-grade NAT), IPv6 unique-local, localhost, a single-label name, or a
# name under .local, .localhost or .internal. rc 1 for a public host and for a
# URL that validate_rpc_url refuses. No output.
rpc_url_is_private() {
    local url="${1:-}" parts scheme="" host="" port=""
    validate_rpc_url "$url" any || return 1
    parts="$(_tn_url_split "$url")" || return 1
    read -r scheme host port <<<"$parts"
    host="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"
    if [[ "$host" == \[*\] ]]; then
        host="${host#\[}"
        host="${host%\]}"
        if _tn_ipv6_is_private "$host"; then return 0; fi
        return 1
    fi
    if [[ "$host" =~ ^[0-9.]+$ ]]; then
        if _tn_ipv4_is_private "$host"; then return 0; fi
        return 1
    fi
    case "$host" in
        localhost|*.localhost|*.local|*.internal) return 0 ;;
        *.*) return 1 ;;
    esac
    # A single-label name only resolves through a local search domain.
    return 0
}

# tn_ref_min_check <ref> <network> — check a release ref against the network's
# oldest supported release (MIN_SOURCE_VERSION_*).
# network-gated: example refs in the testnet form; no endpoint
# <ref> is a git ref (v0.13.0-adiri, main, a commit) or a docker image (…/adiri:v0.15.0-adiri),
# which is judged on the part after its last ":". Prints one message on stdout
# when rc is not 0:
#   rc 0  allowed: a release tag at or above the floor, or no floor for <network>
#   rc 1  refused: an empty ref, or a version below the floor whatever its suffix
#   rc 2  allowed with a warning: not a release tag (main, a commit, a digest, or
#         a pre-release such as v0.13.0-rc1 on mainnet), so the version is unknown
# A release tag is one tn_release_tag_ok accepts for <network>.
# network-gated: the testnet tag forms, beside the mainnet one
# Those are testnet vX.Y.Z-adiri and vX.Y.Z-adiri-rcN, mainnet vX.Y.Z.
# network-gated: adiri is read as testnet
# <network> is testnet (or adiri), mainnet or devnet; devnet, and an empty or
# unknown network, have no floor.
tn_ref_min_check() {
    local ref="${1:-}" network="${2:-}" floor example tag ver tag_re
    if [[ -z "$ref" ]]; then
        printf '%s\n' "empty ref: no source ref or docker image was given."
        return 1
    fi
    case "$network" in
        # network-gated: adiri is read as testnet; the example is the testnet tag form
        testnet|adiri) network=testnet; floor="$MIN_SOURCE_VERSION_TESTNET"; example="v${floor}-adiri" ;;
        mainnet)       floor="$MIN_SOURCE_VERSION_MAINNET"; example="v${floor}" ;;
        *)             floor="" ;;
    esac
    [[ -n "$floor" ]] || return 0
    tag="$ref"
    if [[ "$tag" == *:* ]]; then
        tag="${tag##*:}"
    fi
    tag_re='^v?([0-9]+\.[0-9]+\.[0-9]+)(-[A-Za-z0-9][A-Za-z0-9.-]*)?$'
    if [[ "$tag" =~ $tag_re ]]; then
        ver="${BASH_REMATCH[1]}"
        if ! version_gte "$ver" "$floor"; then
            printf '%s\n' "${ref} is older than v${floor}, the oldest ${network} release these scripts support (v${floor} is the first release that has all of keytool set-rpc, proof-of-possession signing and state export together). Pick v${floor} or a newer release."
            return 1
        fi
        if tn_release_tag_ok "$network" "$tag"; then
            return 0
        fi
        printf '%s\n' "${ref} is not a release tag (release tags look like ${example}), so it cannot be checked against the v${floor} minimum for ${network}. Make sure it is a release at v${floor} or newer."
        return 2
    fi
    printf '%s\n' "${ref} is not a release tag, so it cannot be checked against the v${floor} minimum for ${network}. Make sure it is v${floor} or newer."
    return 2
}

# tn_genesis_chain_id <genesis-file> — print the chain id a genesis file declares
# (the first chainId or chain_id key, decimal or 0x-hex, quoted or not) as plain
# decimal. The key may sit anywhere on a line, so YAML, pretty JSON and one-line
# JSON all work; YAML comment lines are skipped, and a longer key that merely ends
# in chain_id does not count. rc 1 when the file is unreadable or holds no such key.
tn_genesis_chain_id() {
    local file="${1:-}" live line id_re
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 1
    id_re='(^|[^A-Za-z0-9_])"?(chainId|chain_id)"?[[:space:]]*:[[:space:]]*"?(0[xX][0-9A-Fa-f]+|[0-9]+)"?([^A-Za-z0-9_.]|$)'
    live="$(grep -v -E '^[[:space:]]*#' "$file" 2>/dev/null || true)"
    line="$(grep -m1 -E -- "$id_re" <<<"$live" 2>/dev/null || true)"
    [[ -n "$line" && "$line" =~ $id_re ]] || return 1
    _tn_uint "${BASH_REMATCH[3]}"
}

# tn_is_public_chain_id <id> — rc 0 when <id> (decimal or 0x-hex) is one of the
# Association's networks: testnet, devnet or mainnet. No output.
tn_is_public_chain_id() {
    local id
    id="$(_tn_uint "${1:-}")" || return 1
    case "$id" in
        "$TESTNET_CHAIN_ID"|"$DEVNET_CHAIN_ID"|"$MAINNET_CHAIN_ID") return 0 ;;
    esac
    return 1
}

# Prompt for input, validate with a function, retry up to 3 times.
# Usage: prompt_with_validation <prompt-text> <validator-fn> <out-var>
# Returns 0 on success (out-var set), 1 if user exhausts retries.
prompt_with_validation() {
    local prompt_text="$1"
    local validator_fn="$2"
    local out_var="$3"
    local attempts=0
    local input
    while (( attempts < 3 )); do
        read -r -p "  ${prompt_text}: " input
        if "$validator_fn" "$input"; then
            printf -v "$out_var" '%s' "$input"
            return 0
        fi
        (( ++attempts ))
        if (( attempts < 3 )); then
            print_warn "Invalid input. ($((3 - attempts)) attempt(s) remaining)"
        fi
    done
    print_error "Too many invalid attempts. Aborting this step."
    return 1
}

# _tn_hw_disk_label <gb> — "2 TB" for whole thousands of GB, else "<gb> GB".
_tn_hw_disk_label() {
    local gb="${1:-0}"
    if [[ "$gb" -ge 1000 ]] && [[ $(( gb % 1000 )) -eq 0 ]]; then
        printf '%s TB' "$(( gb / 1000 ))"
    else
        printf '%s GB' "$gb"
    fi
}

# _tn_hw_cores_label <n> — "<n> cores (<2n> vCPU)", e.g. "3 cores (6 vCPU)": a tier's
# physical cores with the cloud vCPU count (two hyperthreads per core) that matches.
_tn_hw_cores_label() {
    local n="${1:-0}"
    printf '%s cores (%s vCPU)' "$n" "$(( n * 2 ))"
}

# tn_physical_cores — print "<n> physical" with the number of physical CPU cores,
# or "<n> logical" when only the logical CPU count (every hyperthread counted) can
# be read. Sources, first answer wins:
#   1. `lscpu --parse=CORE,SOCKET`, one line per online logical CPU: the unique
#      (core, socket) pairs are the physical cores. A line without a core id is
#      skipped; an empty socket id counts as one socket. ui/server.py
#      (physical_cores) follows the same rules.
#   2. ${TN_PROC_CPUINFO:-/proc/cpuinfo}: unique (physical id, core id) pairs. x86
#      kernels print both; ARM kernels print neither and fall through.
#   3. `sysctl -n hw.physicalcpu` (macOS).
#   4. The logical count: nproc, then getconf _NPROCESSORS_ONLN.
# rc 1 with no output when none of them answers.
tn_physical_cores() {
    local out n cpuinfo
    if command -v lscpu >/dev/null 2>&1; then
        out="$(lscpu --parse=CORE,SOCKET 2>/dev/null || true)"
        n="$(awk -F, '
            /^[ \t]*#/ || NF == 0 { next }
            { core = $1; sock = $2; gsub(/[ \t]/, "", core); gsub(/[ \t]/, "", sock) }
            core == "" { next }
            !((core, sock) in seen) { seen[core, sock] = 1; c++ }
            END { print c + 0 }
        ' <<<"$out" 2>/dev/null || true)"
        if [[ "$n" =~ ^[1-9][0-9]*$ ]]; then
            printf '%s physical\n' "$n"
            return 0
        fi
    fi
    cpuinfo="${TN_PROC_CPUINFO:-/proc/cpuinfo}"
    if [[ -r "$cpuinfo" ]]; then
        n="$(awk '
            function add_pair() {
                if (p != "" && c != "" && !((p, c) in seen)) { seen[p, c] = 1; k++ }
                p = ""; c = ""
            }
            /^processor[ \t]*:/ { add_pair() }
            /^physical id[ \t]*:/ { p = $0; sub(/^[^:]*:[ \t]*/, "", p) }
            /^core id[ \t]*:/ { c = $0; sub(/^[^:]*:[ \t]*/, "", c) }
            END { add_pair(); print k + 0 }
        ' "$cpuinfo" 2>/dev/null || true)"
        if [[ "$n" =~ ^[1-9][0-9]*$ ]]; then
            printf '%s physical\n' "$n"
            return 0
        fi
    fi
    if command -v sysctl >/dev/null 2>&1; then
        n="$(sysctl -n hw.physicalcpu 2>/dev/null || true)"
        if [[ "$n" =~ ^[1-9][0-9]*$ ]]; then
            printf '%s physical\n' "$n"
            return 0
        fi
    fi
    n=""
    if command -v nproc >/dev/null 2>&1; then
        n="$(nproc 2>/dev/null || true)"
    fi
    if [[ ! "$n" =~ ^[1-9][0-9]*$ ]] && command -v getconf >/dev/null 2>&1; then
        n="$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)"
    fi
    if [[ "$n" =~ ^[1-9][0-9]*$ ]]; then
        printf '%s logical\n' "$n"
        return 0
    fi
    return 1
}

# _tn_hw_cpu_text <n> <physical|logical> — "4 physical cores", "1 logical CPU".
_tn_hw_cpu_text() {
    local n="$1" what
    if [[ "${2:-}" == "physical" ]]; then what="physical core"; else what="logical CPU"; fi
    if [[ "$n" == "1" ]]; then
        printf '%s %s' "$n" "$what"
    else
        printf '%s %ss' "$n" "$what"
    fi
}

# _tn_hw_role <label> <min_cpu> <min_ram_gb> <min_disk_gb> <cpu> <ram_kb> <disk_kb>
# [cpu_kind] — print one line for a role tier. Empty cpu/ram_kb/disk_kb mean "could
# not measure" and never count as a shortfall. cpu_kind (physical or logical, from
# tn_physical_cores) only words the count. The tier's CPU is written as
# _tn_hw_cores_label words it ("3 cores (6 vCPU)"). rc 1 when a measured value is
# below the tier, else 0. RAM and disk get 5 % slack: a "16 GB" box reports ~15.6 GiB
# and a formatted "2 TB" disk a little under 2000 GB.
_tn_hw_role() {
    local label="$1" min_cpu="$2" min_ram="$3" min_disk="$4" cpu="$5" ram_kb="$6" disk_kb="$7"
    local cpu_kind="${8:-logical}" spec need have unknown
    spec="$(_tn_hw_cores_label "$min_cpu") / ${min_ram} GB / $(_tn_hw_disk_label "$min_disk")"
    need=""
    have=""
    unknown=""
    if [[ -z "$cpu" ]]; then
        unknown="CPU"
    elif [[ "$cpu" -lt "$min_cpu" ]]; then
        need="$(_tn_hw_cores_label "$min_cpu")"
        have="$(_tn_hw_cpu_text "$cpu" "$cpu_kind")"
    fi
    if [[ -z "$ram_kb" ]]; then
        unknown="${unknown:+${unknown}, }RAM"
    elif [[ "$ram_kb" -lt $(( min_ram * 1024 * 1024 * 95 / 100 )) ]]; then
        need="${need:+${need}, }${min_ram} GB RAM"
        have="${have:+${have}, }$(( (ram_kb + 524288) / 1048576 )) GB RAM"
    fi
    if [[ -z "$disk_kb" ]]; then
        unknown="${unknown:+${unknown}, }disk"
    elif [[ "$disk_kb" -lt $(( min_disk * 1000000000 * 95 / 100 / 1024 )) ]]; then
        need="${need:+${need}, }$(_tn_hw_disk_label "$min_disk") disk"
        have="${have:+${have}, }$(( (disk_kb * 1024 + 500000000) / 1000000000 )) GB disk"
    fi
    if [[ -n "$need" ]]; then
        print_warn "${label}: below minimum — needs ≥ ${need} (have ${have})"
        if [[ -n "$unknown" ]]; then
            print_info "${label}: could not check ${unknown}; minimum is ${spec}"
        fi
        return 1
    fi
    if [[ -n "$unknown" ]]; then
        print_info "${label}: could not check ${unknown}; minimum is ${spec}"
    else
        print_ok "${label}: meets minimum (${spec})"
    fi
    return 0
}

# check_hardware [unused] [data_dir] [network] — informational hardware report against
# the per-role tiers above. It never blocks setup and ALWAYS returns 0: every node is
# provisioned validator-capable, but the role is decided on-chain each epoch and a
# node below the validator tier still runs fine as a follower. $1 (the old
# node_type) is accepted for call-site compatibility and ignored. data_dir (default
# /) picks the filesystem to measure; it may not exist yet (created later in
# setup), so the nearest existing parent is used. network picks the tier set:
# testnet and devnet compare with the HW_TESTNET_* tiers; mainnet, an empty value
# or anything else with the HW_MAINNET_* tiers, so a caller that passes only two
# arguments keeps the mainnet verdicts. A line before the role lines names the set.
#   * CPU: tn_physical_cores. The tiers are physical cores; when only the logical
#     count can be read (every hyperthread counted, so up to twice the cores), the
#     tiers are compared with that and the report says so.
#   * RAM: MemTotal from ${TN_PROC_MEMINFO:-/proc/meminfo} (a harness can point it
#     at a fixture), shown rounded to whole GiB.
#   * Disk: TOTAL size of that filesystem (not free space) from POSIX `df -Pk`, in
#     decimal GB as disks are sold. Free space is reported too, with a warning at
#     90 % used or more.
# Sets TN_HW_SUMMARY (the "Detected" text) and TN_HW_GAPS (comma-separated roles
# below minimum, from node, rpc, validator; empty when all pass), both plain ASCII.
check_hardware() {
    local data_dir="${2:-/}" network="${3:-}"
    local meminfo cpu cpu_kind cores ram_kb ram_gb check_path df_line disk_kb disk_avail_kb disk_pct
    local mount_point disk_gb disk_free_gb cpu_txt ram_txt disk_txt gaps
    local tier_net tier_why rec_ecc rec_unchecked
    local -a tier_node tier_rpc tier_val tier_rec
    TN_HW_SUMMARY=""
    TN_HW_GAPS=""
    print_step "Checking hardware..."

    # The tier set: each array is (cpu, ram_gb, disk_gb).
    case "$network" in
        testnet) tier_net="testnet"; tier_why="" ;;
        devnet)  tier_net="testnet"; tier_why=" (devnet uses them)" ;;
        mainnet) tier_net="mainnet"; tier_why="" ;;
        *)       tier_net="mainnet"; tier_why=" (no network given)" ;;
    esac
    if [[ "$tier_net" == "testnet" ]]; then
        tier_node=("$HW_TESTNET_NODE_MIN_CPU" "$HW_TESTNET_NODE_MIN_RAM_GB" "$HW_TESTNET_NODE_MIN_DISK_GB")
        tier_rpc=("$HW_TESTNET_RPC_MIN_CPU" "$HW_TESTNET_RPC_MIN_RAM_GB" "$HW_TESTNET_RPC_MIN_DISK_GB")
        tier_val=("$HW_TESTNET_VAL_MIN_CPU" "$HW_TESTNET_VAL_MIN_RAM_GB" "$HW_TESTNET_VAL_MIN_DISK_GB")
        tier_rec=("$HW_TESTNET_VAL_REC_CPU" "$HW_TESTNET_VAL_REC_RAM_GB" "$HW_TESTNET_VAL_REC_DISK_GB")
        rec_ecc=""
        rec_unchecked="NVMe is"
    else
        tier_node=("$HW_MAINNET_NODE_MIN_CPU" "$HW_MAINNET_NODE_MIN_RAM_GB" "$HW_MAINNET_NODE_MIN_DISK_GB")
        tier_rpc=("$HW_MAINNET_RPC_MIN_CPU" "$HW_MAINNET_RPC_MIN_RAM_GB" "$HW_MAINNET_RPC_MIN_DISK_GB")
        tier_val=("$HW_MAINNET_VAL_MIN_CPU" "$HW_MAINNET_VAL_MIN_RAM_GB" "$HW_MAINNET_VAL_MIN_DISK_GB")
        tier_rec=("$HW_MAINNET_VAL_REC_CPU" "$HW_MAINNET_VAL_REC_RAM_GB" "$HW_MAINNET_VAL_REC_DISK_GB")
        rec_ecc=" ECC"
        rec_unchecked="ECC and NVMe are"
    fi

    cpu=""
    cpu_kind=""
    cores="$(tn_physical_cores 2>/dev/null || true)"
    read -r cpu cpu_kind _ <<<"$cores" || true
    if [[ ! "$cpu" =~ ^[1-9][0-9]*$ ]] || [[ "$cpu_kind" != "physical" && "$cpu_kind" != "logical" ]]; then
        cpu=""
        cpu_kind=""
    fi

    meminfo="${TN_PROC_MEMINFO:-/proc/meminfo}"
    ram_kb=""
    if [[ -r "$meminfo" ]]; then
        ram_kb="$(awk '$1 == "MemTotal:" { print $2; exit }' "$meminfo" 2>/dev/null || true)"
    fi
    [[ "$ram_kb" =~ ^[1-9][0-9]*$ ]] || ram_kb=""
    ram_gb=""
    if [[ -n "$ram_kb" ]]; then
        ram_gb=$(( (ram_kb + 524288) / 1048576 ))
    fi

    check_path="$data_dir"
    while [[ -n "$check_path" && ! -e "$check_path" && "$check_path" != "/" ]]; do
        check_path="$(dirname "$check_path" 2>/dev/null || echo /)"
    done
    [[ -e "$check_path" ]] || check_path="/"

    # df -Pk line 2: filesystem, total kB, used, available kB, capacity%, mount point.
    # Fields are located from the capacity column so spaces in the device or mount
    # name cannot shift them.
    df_line=""
    if command -v df >/dev/null 2>&1; then
        df_line="$(df -Pk "$check_path" 2>/dev/null | awk 'NR == 2 {
            for (i = 5; i <= NF; i++) if ($i ~ /^[0-9]+%$/) break
            if (i > NF) exit
            m = $(i + 1)
            for (j = i + 2; j <= NF; j++) m = m " " $j
            print $(i - 3), $(i - 1), $i + 0, m
        }' 2>/dev/null || true)"
    fi
    disk_kb=""
    disk_avail_kb=""
    disk_pct=""
    mount_point=""
    if [[ -n "$df_line" ]]; then
        read -r disk_kb disk_avail_kb disk_pct mount_point <<<"$df_line" || true
    fi
    [[ "$disk_kb" =~ ^[1-9][0-9]*$ ]] || disk_kb=""
    [[ "$disk_avail_kb" =~ ^[0-9]+$ ]] || disk_avail_kb=""
    [[ "$disk_pct" =~ ^[0-9]+$ ]] || disk_pct=""
    [[ -n "$mount_point" ]] || mount_point="$check_path"
    # These strings end up inside JSON log lines: drop quotes, backslashes, controls.
    mount_point="${mount_point//[\"\\[:cntrl:]]/}"
    disk_gb=""
    disk_free_gb=""
    if [[ -n "$disk_kb" ]]; then
        disk_gb=$(( (disk_kb * 1024 + 500000000) / 1000000000 ))
    fi
    if [[ -n "$disk_avail_kb" ]]; then
        disk_free_gb=$(( (disk_avail_kb * 1024 + 500000000) / 1000000000 ))
    fi

    if [[ -n "$cpu" ]]; then cpu_txt="$(_tn_hw_cpu_text "$cpu" "$cpu_kind")"; else cpu_txt="unknown CPUs"; fi
    if [[ -n "$ram_gb" ]]; then ram_txt="${ram_gb} GB RAM"; else ram_txt="unknown RAM"; fi
    if [[ -n "$disk_gb" ]]; then
        disk_txt="${disk_gb} GB disk on ${mount_point}"
        if [[ -n "$disk_free_gb" ]]; then
            disk_txt="${disk_txt} (${disk_free_gb} GB free)"
        fi
    else
        disk_txt="unknown disk on ${mount_point}"
    fi
    TN_HW_SUMMARY="${cpu_txt}, ${ram_txt}, ${disk_txt}"
    print_info "Detected: ${TN_HW_SUMMARY}"
    if [[ "$cpu_kind" == "logical" ]]; then
        print_info "Physical cores could not be counted, so the tiers below are compared with logical CPUs; with hyperthreading that is up to twice the physical cores."
    fi
    print_info "Comparing with the ${tier_net} hardware tiers${tier_why}."
    if [[ -n "$disk_pct" ]] && [[ "$disk_pct" -ge 90 ]]; then
        print_warn "Disk ${mount_point} is ${disk_pct}% used (${disk_free_gb:-?} GB free)."
    fi

    gaps=""
    if ! _tn_hw_role "Full node (follower)" "${tier_node[@]}" "$cpu" "$ram_kb" "$disk_kb" "$cpu_kind"; then
        gaps="node"
    fi
    if ! _tn_hw_role "Public RPC node" "${tier_rpc[@]}" "$cpu" "$ram_kb" "$disk_kb" "$cpu_kind"; then
        gaps="${gaps:+${gaps},}rpc"
    fi
    if ! _tn_hw_role "Validator (minimum)" "${tier_val[@]}" "$cpu" "$ram_kb" "$disk_kb" "$cpu_kind"; then
        gaps="${gaps:+${gaps},}validator"
    fi
    TN_HW_GAPS="$gaps"
    print_info "Validator (recommended): $(_tn_hw_cores_label "${tier_rec[0]}") / ${tier_rec[1]} GB${rec_ecc} / $(_tn_hw_disk_label "${tier_rec[2]}") NVMe — ${rec_unchecked} not checked here."
    print_info "Prioritise single-core performance: EVM execution is single-threaded, so a high clock speed matters more than extra cores."
    print_info "Hardware checks never block setup; the node role is decided on-chain each epoch."
    return 0
}

# Check whether ports are free, protocol-aware. Each arg is "port[/proto][:label]"
# (proto defaults to tcp). UDP ports (e.g. the QUIC P2P ports) are checked against
# the UDP socket table -- the old version used `ss -tln` for everything, so UDP
# ports were never actually checked. Informational only (warns, never fails).
check_ports() {
    print_step "Checking required ports are available..."
    local spec pp port proto label flag
    for spec in "$@"; do
        label="${spec#*:}"; [[ "$label" == "$spec" ]] && label=""   # text after ':' (if any)
        pp="${spec%%:*}"                                             # port[/proto]
        port="${pp%%/*}"
        proto="${pp#*/}"; [[ "$proto" == "$pp" ]] && proto="tcp"    # no '/' -> tcp
        case "$proto" in
            udp) flag="-uln" ;;
            *)   flag="-tln"; proto="tcp" ;;
        esac
        local desc="${port}/${proto}"
        [[ -n "$label" ]] && desc="${desc} (${label})"
        # ':<port>' anchored so e.g. :9000 doesn't match :49000; trailing space is
        # the column boundary after the local address in ss output.
        if ss "$flag" 2>/dev/null | grep -qE ":${port}[[:space:]]"; then
            print_warn "Port ${desc} is already in use."
        else
            print_ok "Port ${desc} is available"
        fi
    done
}

# check_internet -- reach the public RPC of the node's network (NETWORK: testnet,
# mainnet or devnet), else https://1.1.1.1; exit 1 when neither answers. An empty
# or unknown NETWORK exits 1 before anything is contacted: no network's RPC is
# guessed, so a mainnet setup never probes the testnet endpoint.
check_internet() {
    local rpc=""
    print_step "Checking internet connectivity..."
    case "${NETWORK:-}" in
        testnet) rpc="$TESTNET_RPC_URL" ;;
        mainnet) rpc="$MAINNET_RPC_URL" ;;
        devnet)  rpc="$DEVNET_RPC_URL" ;;
        *)
            print_error "Cannot check internet connectivity: NETWORK must be testnet, mainnet or devnet (it is ${NETWORK:-empty}), so no network RPC was probed."
            exit 1
            ;;
    esac
    if curl -s --max-time 10 "$rpc" &>/dev/null || \
       curl -s --max-time 10 "https://1.1.1.1" &>/dev/null; then
        print_ok "Internet connectivity confirmed"
    else
        print_error "No internet connection detected."
        exit 1
    fi
}

version_gte() {
    [[ "$(printf '%s\n' "$1" "$2" | sort -V | head -n1)" == "$2" ]]
}

# tn_require_fns NAME... -- rc 0 when every NAME is a defined function; rc 1
# otherwise, with the missing names on stdout (one line, space separated). The
# scripts call it right after sourcing this file, behind their COMMON_VERSION
# gate, with the helpers they call themselves.
tn_require_fns() {
    local fn missing=""
    for fn in "$@"; do
        declare -F "$fn" >/dev/null 2>&1 || missing="${missing} ${fn}"
    done
    [[ -z "$missing" ]] && return 0
    printf '%s\n' "${missing# }"
    return 1
}

check_rust() {
    print_step "Checking Rust installation..."
    if ! command_exists rustc; then
        print_info "Rust is not installed."
        return 1
    fi
    local rust_version
    rust_version=$(rustc --version | awk '{print $2}')
    if version_gte "$rust_version" "$MIN_RUST_VERSION"; then
        print_ok "Rust ${rust_version} detected"
        return 0
    else
        print_warn "Rust ${rust_version} found but ${MIN_RUST_VERSION}+ required."
        return 1
    fi
}

check_docker() {
    print_step "Checking Docker..."
    if ! command_exists docker; then
        print_info "Docker is not installed."
        return 1
    fi
    if ! docker info &>/dev/null; then
        print_warn "Docker installed but daemon is not running."
        return 1
    fi
    local v
    v=$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo "unknown")
    print_ok "Docker ${v} running"
    return 0
}

verify_binary() {
    local binary_path="$1"

    # Skip binary verification for Docker installs
    if [[ "${INSTALL_METHOD:-}" == "docker" ]]; then
        print_step "Docker install -- skipping binary verification"
        print_ok "Using Docker image: ${DOCKER_IMAGE:-unknown}"
        return 0
    fi

    print_step "Verifying binary at: ${binary_path}"
    if [[ ! -f "$binary_path" ]]; then
        print_error "Binary not found at: ${binary_path}"
        return 1
    fi
    if [[ ! -x "$binary_path" ]]; then
        print_error "File not executable: ${binary_path}"
        return 1
    fi
    local v
    if v=$("$binary_path" --version 2>&1); then
        print_ok "Binary valid: ${v}"
    else
        print_warn "Binary found but --version returned an error. May still work."
    fi
    return 0
}

check_rpc_alive() {
    local rpc_url="$1"
    local max_attempts="${2:-10}"
    local wait_seconds="${3:-5}"
    print_step "Waiting for RPC at ${rpc_url}..."
    local attempt=1
    while [[ $attempt -le $max_attempts ]]; do
        local response
        response=$(curl -s --max-time 5 -X POST \
            -H "Content-Type: application/json" \
            --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}' \
            "$rpc_url" 2>/dev/null || true)
        if grep -q '"result"' <<< "$response"; then
            local chain_id
            chain_id=$(echo "$response" | grep -o '"result":"[^"]*"' | cut -d'"' -f4)
            print_ok "RPC responding. Chain ID: ${chain_id}"
            return 0
        fi
        print_info "Attempt ${attempt}/${max_attempts} -- waiting ${wait_seconds}s..."
        sleep "$wait_seconds"
        (( ++attempt ))
    done
    print_error "RPC did not respond after ${max_attempts} attempts."
    return 1
}

check_peer_count() {
    local rpc_url="$1"
    local min_peers="${2:-1}"
    print_step "Checking peer connections..."
    local response
    response=$(curl -s --max-time 5 -X POST \
        -H "Content-Type: application/json" \
        --data '{"jsonrpc":"2.0","method":"net_peerCount","params":[],"id":1}' \
        "$rpc_url" 2>/dev/null || echo "")
    if grep -q '"result"' <<< "$response"; then
        local peer_hex peer_count
        peer_hex=$(echo "$response" | grep -o '"result":"[^"]*"' | cut -d'"' -f4)
        peer_count=$(( 16#${peer_hex#0x} ))
        if [[ $peer_count -ge $min_peers ]]; then
            print_ok "Connected to ${peer_count} peer(s)"
            return 0
        else
            print_warn "Only ${peer_count} peer(s) connected."
            return 1
        fi
    else
        print_warn "Could not retrieve peer count."
        return 1
    fi
}

# -----------------------------------------------------------------------------
# SYSTEM SETUP
# -----------------------------------------------------------------------------

create_service_user() {
    # Create group first if it doesn't exist
    print_step "Creating service group: ${SERVICE_GROUP}..."
    if getent group "$SERVICE_GROUP" &>/dev/null; then
        print_ok "Group '${SERVICE_GROUP}' already exists"
    else
        groupadd --system "$SERVICE_GROUP"
        print_ok "Created system group '${SERVICE_GROUP}'"
    fi

    # Create the user if it does not exist: a system account (UID below 1000)
    # with no login shell, for every install method. A Docker install runs the
    # container as this account's uid:gid (--user in the start script), so no
    # fixed UID is needed.
    print_step "Creating service user: ${SERVICE_USER}..."
    if id "$SERVICE_USER" &>/dev/null; then
        print_ok "User '${SERVICE_USER}' already exists"
        usermod -aG "$SERVICE_GROUP" "$SERVICE_USER" 2>/dev/null || true
    else
        useradd --system --no-create-home --shell /bin/false \
                --gid "$SERVICE_GROUP" \
                --comment "Telcoin Network node service account" "$SERVICE_USER"
        print_ok "Created system user '${SERVICE_USER}' in group '${SERVICE_GROUP}'"
    fi
    # Log readers (the node's log files are root:telcoin-log 0640). The service
    # user is not a member: systemd opens the log files and hands the node the
    # descriptors.
    if getent group "$TN_LOG_GROUP" &>/dev/null; then
        print_ok "Group '${TN_LOG_GROUP}' already exists"
    elif _tn_log_group_ensure; then
        print_ok "Created system group '${TN_LOG_GROUP}' (log readers)"
    else
        print_error "Could not create the system group '${TN_LOG_GROUP}' (groupadd)."
        return 1
    fi
}

# _tn_log_group_ensure -- the log-reader group TN_LOG_GROUP exists, or is created
# now as a system group (groupadd --system). rc 1 when it cannot be created.
_tn_log_group_ensure() {
    getent group "$TN_LOG_GROUP" >/dev/null 2>&1 && return 0
    groupadd --system "$TN_LOG_GROUP" >/dev/null 2>&1
}

# create_directories [INSTALL_DIR] [DATA_DIR] [LOG_DIR] [CONFIG_DIR] -- the
# on-disk layout. Only the data dir belongs to the service user:
#   INSTALL_DIR, CONFIG_DIR   root:root 0755
#   LOG_DIR                   root:telcoin-log 0750, telcoin.log and
#                             telcoin-error.log pre-created root:telcoin-log 0640
#   DATA_DIR                  SERVICE_USER:SERVICE_GROUP 0700
# A missing directory is created with `install -d`. An existing one is never
# re-owned recursively: a root-owned one gets its own owner and mode set, a
# symlink is refused, and an existing data dir must already belong to the
# service user (or be an empty root-owned directory such as a fresh mount
# point). rc 0 done; 1 refused (a message says which path and why; run
# tn_migrate_ownership for a host laid out by an older release); 2 a command
# failed.
create_directories() {
    local install_dir="${1:-$DEFAULT_INSTALL_DIR}"
    local data_dir="${2:-$DEFAULT_DATA_DIR}"
    local log_dir="${3:-$DEFAULT_LOG_DIR}"
    local config_dir="${4:-$DEFAULT_CONFIG_DIR}"
    local dir rc
    print_step "Creating directory structure..."
    for dir in "$install_dir" "$config_dir"; do
        rc=0
        _tn_root_layout_dir "$dir" root 0755 || rc=$?
        [[ $rc -eq 0 ]] || return "$rc"
        print_ok "Directory: ${dir} (root:root 0755)"
    done
    rc=0
    _tn_root_layout_dir "$log_dir" "$TN_LOG_GROUP" 0750 || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    rc=0
    tn_precreate_log_files "$log_dir" || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    print_ok "Directory: ${log_dir} (root:${TN_LOG_GROUP} 0750)"
    rc=0
    _tn_data_layout_dir "$data_dir" || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    print_ok "Directory: ${data_dir} (${SERVICE_USER}:${SERVICE_GROUP} 0700)"
}

# -----------------------------------------------------------------------------
# NETWORK AND INSTALL METHOD SELECTION
# -----------------------------------------------------------------------------

# Write the optional advertised node name (hostname) into the data dir's
# network-config. Mirrors telcoin-ui-helper's set-hostname so a name chosen at
# setup time matches what the UI Config tab writes later. No-op when empty; a
# bad name warns and is skipped (the operator can set it later in the dashboard).
# The file is edited by the service user (tn_as_service_user), never by root,
# because it lives in the service user's data dir. rc is the edit's own.
# Args: <data_dir> <name> (a third argument, once the owner to chown to, is ignored)
write_advertised_name() {
    local data_dir="$1" name="$2"
    [[ -z "$name" ]] && return 0
    if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]]; then
        print_warn "Invalid advertised name '${name}' -- skipping (set it later in the dashboard)."
        return 0
    fi
    local nc="${data_dir}/network-config"
    # The name passed the regex above, so it is safe inside the sed expression.
    # shellcheck disable=SC2016
    if ! tn_as_service_user sh -c '
        nc="$1"; name="$2"
        if [ -f "$nc" ] && grep -qE "^hostname:" "$nc"; then
            sed -i -E "s#^hostname:.*#hostname: \"${name}\"#" "$nc"
        elif [ -f "$nc" ]; then
            printf "hostname: \"%s\"\n" "$name" >> "$nc"
        else
            printf "hostname: \"%s\"\n" "$name" > "$nc"
        fi' sh "$nc" "$name"; then
        print_warn "Could not write the advertised name into ${nc}."
        return 1
    fi
    print_ok "Advertised node name set: ${name}"
}

# -----------------------------------------------------------------------------
# Node admission settings in network-config (admission, trusted_nodes and
# committee_peers) and the first node release that reads them
# -----------------------------------------------------------------------------

# The first node release whose network-config reads admission, trusted_nodes and
# committee_peers. telcoin-network #1534 brought the three keys to main through
# #1701 (5ccb88e86, 2026-10-16). No release tag contained that merge when this
# floor was set; the newest, v0.16.0, ignores the keys, so the floor is the next
# minor release. A floor too low would pass a release that drops the keys without
# a word while the host looks configured; one too high only refuses a release
# that would have worked.
# TODO(node team): confirm
readonly MIN_ADMISSION_VERSION="0.17.0"

# tn_node_supports_admission VERSION -- whether the node release VERSION reads
# the admission keys of network-config, that is MIN_ADMISSION_VERSION or later
# (version_gte). VERSION is a release version or tag (0.17.0, v0.17.0, or either
# with a suffix such as -rc1) or a docker image, judged on the part after its
# last ":". Prints nothing.
#   rc 0  a release at or above the floor
#   rc 1  a release below the floor: it ignores the keys
#   rc 2  not a release version (empty, main, a commit id, git describe output
#         past a tag, a dirty tree): the answer is unknown, which is not a no
tn_node_supports_admission() {
    local v="${1:-}" ver
    local re='^v?([0-9]+[.][0-9]+[.][0-9]+)(-[A-Za-z0-9][A-Za-z0-9.-]*)?$'
    local past_re='-[0-9]+-g[0-9a-f]+(-dirty)?$'
    if [[ "$v" == *:* ]]; then
        v="${v##*:}"
    fi
    [[ "$v" =~ $re ]] || return 2
    ver="${BASH_REMATCH[1]}"
    if [[ "$v" =~ $past_re || "$v" == *-dirty ]]; then
        return 2
    fi
    version_gte "$ver" "$MIN_ADMISSION_VERSION" || return 1
}

# tn_network_config_render DATA_DIR MODE TRUSTED_FILE COMMITTEE_FILE -- write
# the node admission settings into DATA_DIR/network-config as three top-level
# entries, editing the file as the service user (tn_as_service_user) the way
# write_advertised_name does:
#   admission        mode: MODE, one of Open, Grace or Closed (open, grace and
#                    closed mean the same); a snapshot_max_age_secs that the old
#                    admission entry holds is written again
#   trusted_nodes    the map in TRUSTED_FILE: BLS public key to {primary:
#                    {network_address, network_key}, workers: {<id>: {...}}}
#   committee_peers  the map in COMMITTEE_FILE, in the bootstrap-peers.yaml shape
# TRUSTED_FILE and COMMITTEE_FILE are absolute paths the service user can read
# (the installed copies in the config dir are root 0644), or none, which leaves
# that entry out of the file. A file's lines go under its key two spaces deeper,
# without its blank lines and a leading "---" line, and without a byte order
# mark or CRLF line ends, which a map saved on Windows may carry and which would
# otherwise end up inside its first key and every value. A file that holds no
# map, or a second YAML document, is refused: a key with nothing under it is a
# null the node will not start with.
#
# The entries are replaced, never appended: the node writes a full default
# network-config on its first start, which holds all three already, and a key
# that appears twice stops the node. Block-boundary rule: a top-level key is a
# line that starts at column 0 with a plain key (a letter, digit or "_", then
# letters, digits, "_", "." or "-") followed by ":" and then the end of the
# line, a space or a tab, so both `admission:` and `trusted_nodes: {}` start an
# entry. An entry runs from its key line to the line before the next top-level
# key, except that the blank lines and column-0 comments right before that next
# key stay in the file, as everything outside the three entries does, line for
# line (a last line without a newline gets one). Each entry is written where
# its first occurrence was and any later occurrence is dropped; an entry the
# file did not have goes at the end, in the order above. A file with a
# column-0 line that is not a top-level key, a comment, a blank line or a line
# starting with "-" (a flow document "{...}", a quoted or complex key, a
# directive) is refused, because the rule cannot tell where its entries end; so
# is a file with an indented line before its first key (a whole document
# indented, say; a leading "---" is fine), a document marker ("---" or "...")
# after it, which would make two documents of one, and a top-level key inside a
# flow value ({...} or [...]) that an earlier line leaves open. network-config
# itself is kept line for line, so a byte order mark or CRLF line ends there are
# refused, named, rather than rewritten. A comment is not read as a lease: the
# snapshot_max_age_secs kept is the one outside a "#" comment.
#
# The new text goes to network-config.tn-new, which one rename puts in place,
# as _hn_write in ui/telcoin-ui-helper.sh does. A missing network-config is
# created with the three entries alone; the node takes its defaults for the
# rest. rc 0 written; rc 1 refused before anything was written (an argument, a
# file the rules above refuse, or a snapshot_max_age_secs that is not a whole
# number), with the reason on stderr; rc 2 the edit could not run or its write
# failed. network-config is unchanged on rc 1 and rc 2.
tn_network_config_render() {
    local data_dir="${1:-}" mode="${2:-}" trusted="${3:-}" committee="${4:-}"
    local f nc prog out rc=0
    if [[ $# -ne 4 ]]; then
        print_error "tn_network_config_render: expected DATA_DIR MODE TRUSTED_FILE COMMITTEE_FILE."
        return 1
    fi
    case "$mode" in
        Open|open) mode=Open ;;
        Grace|grace) mode=Grace ;;
        Closed|closed) mode=Closed ;;
        *)
            print_error "Admission mode '${mode}' is not one of open, grace or closed."
            return 1
            ;;
    esac
    if [[ "$data_dir" != /* || ! -d "$data_dir" || -L "$data_dir" ]]; then
        print_error "The data dir '${data_dir}' is not a directory."
        return 1
    fi
    for f in "$trusted" "$committee"; do
        if [[ "$f" != none && "$f" != /* ]]; then
            print_error "'${f}' is neither an absolute path nor none."
            return 1
        fi
    done
    nc="${data_dir}/network-config"
    # the YAML surgery: awk alone (no python3 or yq on a node), run by the
    # service user on its own file; exit 3 means refused, with the reason on
    # stderr. The awk text holds no single quote.
    # shellcheck disable=SC2016
    prog='
        function fail(msg) {
            printf("network-config: %s\n", msg) > "/dev/stderr"
            failed = 1
            exit 3
        }
        # nest(key, path): key followed by the map in path, two spaces deeper
        function nest(key, path,    out, s, rc, seen, ended, ln) {
            out = key ":"
            seen = 0
            ended = 0
            ln = 0
            while ((rc = (getline s < path)) > 0) {
                # network-config gets neither: a mark would start the first
                # key, a carriage return would end every value
                if (++ln == 1 && index(s, bom) == 1) s = substr(s, length(bom) + 1)
                sub(/\r$/, "", s)
                if (s ~ /^(---|[.][.][.])[ \t]*$/) {
                    if (seen) ended = 1
                    continue
                }
                if (s ~ /^[ \t]*$/) continue
                if (s !~ /^[ \t]*#/) {
                    if (ended) fail(path " holds more than one YAML document")
                    if (!seen && s !~ /^[{]/ && s !~ /^[^ \t#{-].*:$/ && s !~ /^[^ \t#{-].*:[ \t]/)
                        fail(path " does not start with a map keyed by BLS public key")
                    seen = 1
                }
                out = out "\n  " s
            }
            if (rc < 0) fail("cannot read " path)
            close(path)
            if (!seen) fail(path " holds no map")
            return out
        }
        # flow(s, d): how many flow collections ({...} or [...]) are open after
        # line s, d of them being open before it. Quoted scalars and a comment
        # do not count; outside a flow one starts only where a value does (at
        # the indent, after "- " or after ": "), so a plain scalar such as a{b
        # opens nothing.
        function flow(s, d,    t, r) {
            t = s
            gsub(/"([^"\\]|\\.)*"/, "", t)
            gsub(sq "[^" sq "]*" sq, "", t)
            sub(/(^|[ \t])#.*/, "", t)
            if (d == 0) {
                if (match(t, /^[ \t]*(-[ \t]+)*[{[]/) || match(t, /:[ \t]+[{[]/))
                    t = substr(t, RSTART + RLENGTH - 1)
                else
                    return 0
            }
            r = d + gsub(/[{[]/, "", t)
            r -= gsub(/[]}]/, "", t)
            return r > 0 ? r : 0
        }
        function emit(k) {
            if (k == "admission") {
                print "admission:"
                print "  mode: " mode
                if (age != "") print "  snapshot_max_age_secs: " age
            } else if (k in body) {
                print body[k]
            }
        }
        BEGIN {
            mode = ENVIRON["TN_NC_MODE"]
            bom = "\357\273\277"
            sq = "\047"
            order[1] = "admission"; order[2] = "trusted_nodes"; order[3] = "committee_peers"
            target["admission"] = 1; target["trusted_nodes"] = 1; target["committee_peers"] = 1
            if (ENVIRON["TN_NC_TRUSTED"] != "none")
                body["trusted_nodes"] = nest("trusted_nodes", ENVIRON["TN_NC_TRUSTED"])
            if (ENVIRON["TN_NC_COMMITTEE"] != "none")
                body["committee_peers"] = nest("committee_peers", ENVIRON["TN_NC_COMMITTEE"])
        }
        { L[++n] = $0 }
        END {
            if (failed) exit 3
            # which entry each line belongs to; "" is outside every entry
            cur = ""
            marked = 0
            open = 0
            for (i = 1; i <= n; i++) {
                s = L[i]
                if (i == 1 && index(s, bom) == 1)
                    fail("the file starts with a byte order mark; save it as UTF-8 without one")
                if (s ~ /\r$/)
                    fail("line " i " ends in a carriage return (CRLF line ends); save the file with LF line ends")
                if (s ~ /^[A-Za-z0-9_][A-Za-z0-9_.-]*:$/ || s ~ /^[A-Za-z0-9_][A-Za-z0-9_.-]*:[ \t]/) {
                    if (open > 0)
                        fail("line " i " starts a top-level key inside the flow value that line " opened " leaves open, so its entries cannot be told apart")
                    cur = s
                    sub(/:.*/, "", cur)
                    kind[i] = "key"
                } else if (s ~ /^[ \t]*$/ || s ~ /^#/) {
                    kind[i] = "gap"
                } else if (s ~ /^(---|[.][.][.])([ \t]|$)/) {
                    if (cur != "" || marked)
                        fail("line " i " is a document marker (--- or ...) after the document has started: network-config must hold one YAML document")
                    if (s !~ /^---[ \t]*(#.*)?$/)
                        fail("line " i " starts at column 0 but is not a plain key, so its entries cannot be told apart")
                    marked = 1
                    kind[i] = "gap"
                } else if (s ~ /^[ \t-]/) {
                    if (cur == "")
                        fail("line " i " comes before the first top-level key, so its entries cannot be told apart")
                    kind[i] = "body"
                } else {
                    fail("line " i " starts at column 0 but is not a plain key, so its entries cannot be told apart")
                }
                owner[i] = cur
                if (kind[i] != "gap" || open > 0) {
                    d = flow(s, open)
                    if (open == 0 && d > 0) opened = i
                    open = d
                }
            }
            if (open > 0)
                fail("the flow value that line " opened " opens is never closed")
            # blank lines and column-0 comments just before a key, or at the
            # end, sit between entries and stay
            between = 1
            for (i = n; i >= 1; i--) {
                if (kind[i] != "gap") between = (kind[i] == "key")
                else if (between) owner[i] = ""
            }
            age = ""
            for (i = 1; i <= n && age == ""; i++) {
                s = L[i]
                if (owner[i] != "admission" || kind[i] == "gap" || s ~ /^[ \t]*#/) continue
                sub(/[ \t]#.*/, "", s)
                if (match(s, /[{, \t]snapshot_max_age_secs[ \t]*:/)) {
                    age = substr(s, RSTART + RLENGTH)
                    sub(/^[ \t]+/, "", age)
                    if (match(age, /[ \t,}#]/)) age = substr(age, 1, RSTART - 1)
                    if (age !~ /^[0-9]+$/)
                        fail("snapshot_max_age_secs of the admission entry is not a whole number: " age)
                }
            }
            for (i = 1; i <= n; i++) {
                k = owner[i]
                if (k in target) {
                    if (kind[i] == "key" && !(k in done)) {
                        done[k] = 1
                        emit(k)
                    }
                    continue
                }
                print L[i]
            }
            for (j = 1; j <= 3; j++) {
                if (!(order[j] in done)) emit(order[j])
            }
        }'
    # shellcheck disable=SC2016
    out="$(tn_as_service_user sh -c '
        nc="$1"; new="$1.tn-new"; src="$1"
        if [ -e "$nc" ] && [ ! -f "$nc" ]; then
            printf "network-config: %s is not a regular file\n" "$nc" >&2
            exit 3
        fi
        [ -e "$nc" ] || src=/dev/null
        for f in "$4" "$5"; do
            if [ "$f" != none ] && { [ ! -f "$f" ] || [ ! -r "$f" ]; }; then
                printf "network-config: cannot read %s\n" "$f" >&2
                exit 3
            fi
        done
        rm -f -- "$new" || exit 2
        TN_NC_MODE="$3" TN_NC_TRUSTED="$4" TN_NC_COMMITTEE="$5" awk "$2" "$src" > "$new"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            rm -f -- "$new"
            [ "$rc" -eq 3 ] && exit 3
            exit 2
        fi
        mv -f -- "$new" "$nc" || { rm -f -- "$new"; exit 2; }' \
        sh "$nc" "$prog" "$mode" "$trusted" "$committee" 2>&1)" || rc=$?
    case "$rc" in
        0) ;;
        3)
            print_error "The admission settings were not written to ${nc}: ${out#network-config: }"
            return 1
            ;;
        *)
            print_error "Could not write the admission settings to ${nc}${out:+: ${out}}"
            return 2
            ;;
    esac
    print_ok "Admission settings written to ${nc} (mode ${mode})"
}

# tn_committee_peers_check DATA_DIR MAP -- whether the peers map MAP (the installed
# bootstrap-peers.yaml) may go into DATA_DIR/network-config as committee_peers: only
# when every validator of the genesis committee, DATA_DIR/genesis/committee.yaml, is a
# key of MAP, this node's own key included, no key is listed twice at MAP's first
# level, and MAP's entry for this node, when it has one, names the network keys of
# DATA_DIR/node-info.yaml. A node whose committee_peers is not empty and misses one refuses to start while its chain is at epoch 0
# ("committee_peers: missing validator <key>"), in every admission mode, and a new
# data dir always starts at epoch 0; a key outside the committee, a hub's, does not
# stop it. A node whose own entry there names another primary network_key, or another
# network_key for a worker it runs, refuses to start at every epoch ("network key
# does not match node configuration"). One whose committee_peers names a key twice
# cannot read network-config and refuses to start at every epoch ("bad yaml data"),
# although the node takes the same map on its launch line (the last entry for the
# key wins). The files are read as the service user (tn_as_service_user), because
# they sit in the data dir that user writes. MAP is read
# as YAML in block or flow style, JSON included, and its keys are those of its
# top-level map, as the node reads them: a key indented under another entry, inside a
# flow value or inside a quoted value is none. Anchors, tags, block scalars, explicit
# keys and scalars over several lines are not read, and fail the check. The
# validators are the keys one level under the committee file's top-level
# "authorities:" entry. A data dir without node-info.yaml (keygen writes it before
# any render) has no own entry to compare.
#   rc 0  MAP holds every validator and this node's own keys; prints nothing
#   rc 1  MAP misses at least one, lists a key twice, its entry for this node names
#         other network keys, a file cannot be read, the committee file names no
#         validator, or the check could not run: one line on stdout says which, that MAP is left out of
#         committee_peers but stays installed and in use, and how to have it written
tn_committee_peers_check() {
    local dd="${1:-}" map="${2:-}" cf ni nf prog out rc=0 nmiss="" ntotal="" k1="" k2="" k3=""
    local k list="" why tail=""
    cf="${dd}/genesis/committee.yaml"
    ni="${dd}/node-info.yaml"
    nf="$ni"
    [[ -e "$ni" ]] || nf=-
    # The awk text holds no single quote. exit 3: the committee file cannot be
    # read, 4: it names no validator, 5: MAP cannot be read, 6: node-info.yaml
    # cannot be read, 7: MAP holds YAML the reader does not read (its line on
    # stdout), 9: MAP lists a key twice at its first level (the key on stdout), 1:
    # the gaps, as "MISSING TOTAL KEY KEY KEY" (the first three), 8: the entry of
    # this node names other network keys (its key on stdout).
    # shellcheck disable=SC2016
    prog='
        function die() { bad = 1; return "" }
        # The YAML reader. Frame i of the stack is a map (T[i] "m") or a list
        # ("s"), in flow style (F[i] 1) or in block style at column C[i]; K[i] is
        # its key or item number now, and P[i] what it waits for. Block: 1 the
        # value of K[i] on the lines below, 2 a value given. Flow map: 0 a key,
        # 1 a ":", 2 a value, 3 a "," or the end; flow list: 0 an item, 1 a ",".
        function push(t, f, c) {
            d++; T[d] = t; F[d] = f; C[d] = c; P[d] = 0
            K[d] = (t == "s") ? (f ? 0 : -1) : ""
        }
        # a key of the top-level map: MAP lists it; the first one it lists twice
        # is kept in dup
        function top(k) {
            if (!rdmap || d != 1) return
            if ((k in have) && dup == "") dup = k
            have[k] = 1
        }
        # a scalar at the path K[1], K[2] ...: node-info.yaml keeps it; in MAP the
        # network keys of the entry of this node are compared with it
        function val(v,    p, i) {
            if (!rdmap) {
                p = K[1]
                for (i = 2; i <= d; i++) p = p SUBSEP K[i]
                ni[p] = v
                return
            }
            if (own == "" || K[1] != own) return
            if (d == 3 && K[3] == "network_key") {
                if (K[2] == "primary") { sp = 1; if (v != np) wrong = 1 }
                if (K[2] == "worker") { s0 = 1; if ((0 in nw) && v != nw[0]) wrong = 1 }
            }
            if (d == 4 && K[2] == "workers" && K[4] == "network_key") {
                if (K[3] == 0) s0 = 1
                if ((K[3] in nw) && v != nw[K[3]]) wrong = 1
            }
        }
        # ys(t, fl): the scalar t starts with, without its quotes; YR gets what
        # follows it. A plain one ends at a " #" comment and, in a flow (fl 1), at
        # a flow indicator or a ":" before a blank or one. A quote left open fails.
        function ys(t, fl,    c, j, n, v) {
            c = substr(t, 1, 1)
            n = length(t)
            if (c == "\"" || c == sq) {
                for (j = 2; j <= n; j++) {
                    v = substr(t, j, 1)
                    if (c == "\"" && v == "\\") { j++; continue }
                    if (v != c) continue
                    if (c == sq && substr(t, j + 1, 1) == sq) { j++; continue }
                    YR = substr(t, j + 1)
                    return substr(t, 2, j - 2)
                }
                YR = ""
                return die()
            }
            for (j = 1; j <= n; j++) {
                v = substr(t, j, 1)
                if (v == "#" && j > 1 && index(" \t", substr(t, j - 1, 1))) break
                if (fl && index(",[]{}", v)) break
                if (fl && v == ":" && (j == n || index(" \t,[]{}", substr(t, j + 1, 1)))) break
            }
            YR = substr(t, j)
            v = substr(t, 1, j - 1)
            sub(/[ \t]+$/, "", v)
            return v
        }
        # kv(c): whether block line text c is a "key:" pair; KK the key, KV what
        # follows the ":"
        function kv(c,    k) {
            k = substr(c, 1, 1)
            if (k == "\"" || k == sq) {
                k = ys(c, 1)
                if (bad || !match(YR, /^[ \t]*:([ \t]|$)/)) return 0
                KK = k
                KV = substr(YR, RLENGTH + 1)
                return 1
            }
            if (index("-?:,[]{}#&*!|>%@`", k) || !match(c, /:([ \t]|$)/)) return 0
            KK = substr(c, 1, RSTART - 1)
            sub(/[ \t]+$/, "", KK)
            KV = substr(c, RSTART + RLENGTH)
            return 1
        }
        # fl(t): the flow collections open on top of the stack, read through t;
        # returns what follows once they are all closed
        function fl(t,    c, v) {
            while (!bad && d > 0 && F[d]) {
                sub(/^[ \t]+/, "", t)
                c = substr(t, 1, 1)
                if (c == "" || c == "#") return ""
                t = substr(t, 2)
                if (c == "{" || c == "[") {
                    if (T[d] == "m" && P[d] != 2) return die()
                    if (T[d] == "s" && P[d] != 0) return die()
                    P[d] = (T[d] == "m") ? 3 : 1
                    push((c == "{") ? "m" : "s", 1, 0)
                } else if (c == "}" || c == "]") {
                    if ((c == "}") != (T[d] == "m")) return die()
                    d--
                } else if (c == ",") {
                    if (P[d] == 0) return die()
                    if (T[d] == "s") K[d]++
                    P[d] = 0
                } else if (c == ":") {
                    if (T[d] != "m" || P[d] != 1) return die()
                    P[d] = 2
                    top(K[d])
                } else if (index("&*!|>%@`?", c)) {
                    return die()
                } else {
                    v = ys(c t, 1)
                    t = YR
                    if (bad) return ""
                    if (T[d] == "s" && P[d] == 0) { P[d] = 1; val(v) }
                    else if (T[d] == "m" && P[d] == 0) { K[d] = v; P[d] = 1 }
                    else if (T[d] == "m" && P[d] == 2) { P[d] = 3; val(v) }
                    else return die()
                }
            }
            return t
        }
        # value(v): what follows "key:" or "- " on a block line, for frame d
        function value(v,    c) {
            sub(/^[ \t]+/, "", v)
            c = substr(v, 1, 1)
            if (c == "" || c == "#") { P[d] = 1; return "" }
            P[d] = 2
            if (c == "{" || c == "[") {
                push((c == "{") ? "m" : "s", 1, 0)
                return fl(substr(v, 2))
            }
            if (index("&*!|>%@`?,]}", c)) return die()
            c = ys(v, 0)
            if (!bad) val(c)
            return YR
        }
        function pair(c) {
            if (!kv(c)) return die()
            K[d] = KK
            top(KK)
            return value(KV)
        }
        # item(c, n): a "- " line of the block list on frame d, at column n
        function item(c, n,    r) {
            K[d]++
            r = substr(c, 2)
            n++
            while (r ~ /^[ \t]/) { r = substr(r, 2); n++ }
            if (r ~ /^-([ \t]|$)/) { P[d] = 2; push("s", 0, n); return item(r, n) }
            if (kv(r)) { P[d] = 2; push("m", 0, n); return pair(r) }
            if (bad) return ""
            return value(r)
        }
        # bl(s): a line in block context: close the frames it is not in, then
        # read it in the one it is in
        function bl(s,    n, c) {
            match(s, /^ */)
            n = RLENGTH
            c = substr(s, n + 1)
            if (substr(c, 1, 1) == "\t") return die()
            while (d > 0) {
                if (n > C[d]) {
                    if (P[d] == 1) break
                    return die()
                }
                if (n == C[d] && P[d] == 1 && T[d] == "m" && c ~ /^-([ \t]|$)/) break
                if (n == C[d] && (T[d] == "m" || c ~ /^-([ \t]|$)/)) { P[d] = 0; break }
                d--
            }
            if (d == 0) {
                if (seen || n > 0) return die()
                seen = 1
                if (substr(c, 1, 1) == "{") { push("m", 1, 0); return fl(substr(c, 2)) }
                push("m", 0, 0)
                return pair(c)
            }
            if (P[d] == 1) {
                P[d] = 2
                if (c ~ /^-([ \t]|$)/) { push("s", 0, n); return item(c, n) }
                if (kv(c)) { push("m", 0, n); return pair(c) }
                if (bad) return ""
                return value(c)
            }
            if (T[d] == "s") return item(c, n)
            return pair(c)
        }
        # rd(f): read file f into the reader; returns what getline last did, and
        # sets bad (and bln, the line) when f holds YAML it does not read
        function rd(f,    s, rc, ln, r, ended) {
            d = 0; seen = 0; bad = 0; ln = 0; ended = 0
            while ((rc = (getline s < f)) > 0) {
                if (++ln == 1 && index(s, bom) == 1) s = substr(s, length(bom) + 1)
                sub(/\r$/, "", s)
                if (s ~ /^(---|[.][.][.])([ \t]|$)/) {
                    if ((d > 0 && F[d]) || s !~ /^(---|[.][.][.])[ \t]*(#.*)?$/) die()
                    else if (seen) ended = 1
                } else if (s !~ /^[ \t]*(#|$)/) {
                    if (ended) die()
                    else {
                        if (d > 0 && F[d]) r = fl(s)
                        else r = bl(s)
                        if (!bad && r !~ /^[ \t]*(#.*)?$/) die()
                    }
                }
                if (bad) break
            }
            if (rc >= 0 && !bad && d > 0 && F[d]) die()
            bln = ln
            close(f)
            return rc
        }
        BEGIN {
            bom = "\357\273\277"
            q = "[\"\047]"
            sq = "\047"
            # every character listed: in a UTF-8 locale a range matches more
            an = "[0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz]"
            cf = ARGV[1]
            mf = ARGV[2]
            nf = ARGV[3]
            auth = 0
            base = -1
            m = 0
            ln = 0
            while ((rc = (getline s < cf)) > 0) {
                if (++ln == 1 && index(s, bom) == 1) s = substr(s, length(bom) + 1)
                sub(/\r$/, "", s)
                if (s ~ /^[ \t]*(#|$)/) continue
                if (s !~ /^[ \t]/) {
                    auth = (s ~ /^authorities[ \t]*:[ \t]*(#.*)?$/)
                    continue
                }
                if (!auth) continue
                match(s, /^[ \t]+/)
                if (base < 0) base = RLENGTH
                if (RLENGTH != base) continue
                k = substr(s, RLENGTH + 1)
                sub(/[ \t]*:.*$/, "", k)
                gsub(q, "", k)
                if (k ~ ("^" an "+$") && !(k in want)) {
                    want[k] = 1
                    order[++m] = k
                }
            }
            if (rc < 0) exit 3
            close(cf)
            if (m == 0) exit 4
            # this node: its BLS key and the network keys of its primary and of
            # each worker it runs (a list, or the single worker of old files)
            own = ""
            if (nf != "-") {
                if (rd(nf) < 0 || bad) exit 6
                own = ni["bls_public_key"]
                np = ni["p2p_info" SUBSEP "primary" SUBSEP "network_key"]
                for (i = 0; ("p2p_info" SUBSEP "workers" SUBSEP i SUBSEP "network_key") in ni; i++)
                    nw[i] = ni["p2p_info" SUBSEP "workers" SUBSEP i SUBSEP "network_key"]
                if (!(0 in nw) && (("p2p_info" SUBSEP "worker" SUBSEP "network_key") in ni))
                    nw[0] = ni["p2p_info" SUBSEP "worker" SUBSEP "network_key"]
            }
            rdmap = 1
            dup = ""
            if (rd(mf) < 0) exit 5
            if (bad) { print bln; exit 7 }
            if (dup != "") { print dup; exit 9 }
            n = 0
            for (i = 1; i <= m; i++)
                if (!(order[i] in have)) miss[++n] = order[i]
            if (n > 0) {
                printf("%d %d", n, m)
                for (i = 1; i <= n && i <= 3; i++) printf(" %s", miss[i])
                printf("\n")
                exit 1
            }
            # the entry of this node: its primary key, and worker 0 at least,
            # read and equal to the node, and no other worker it runs different
            if (own != "" && (own in have) && (wrong || !sp || ((0 in nw) && !s0))) {
                print own
                exit 8
            }
            exit 0
        }'
    out="$(tn_as_service_user awk "$prog" "$cf" "$map" "$nf" 2>/dev/null)" || rc=$?
    case "$rc" in
        0) return 0 ;;
        1)
            read -r nmiss ntotal k1 k2 k3 <<< "$out"
            if [[ "$nmiss" =~ ^[0123456789]+$ && "$ntotal" =~ ^[0123456789]+$ ]]; then
                for k in "$k1" "$k2" "$k3"; do
                    [[ -n "$k" ]] || continue
                    list="${list:+${list}, }${k:0:16}…"
                done
                if [[ "$nmiss" -gt 3 ]]; then
                    list="${list} and $((nmiss - 3)) more"
                fi
                why="${map} lacks ${nmiss} of the ${ntotal} validators of the genesis committee in ${cf} (${list}), so it is not written to network-config as committee_peers"
            else
                why="${map} could not be checked against the genesis committee in ${cf}, so it is not written to network-config as committee_peers"
            fi
            ;;
        3) why="${cf} cannot be read, so ${map} was not checked against the genesis committee and is not written to network-config as committee_peers" ;;
        4) why="${cf} names no validator under authorities, so ${map} was not checked against the genesis committee and is not written to network-config as committee_peers" ;;
        6) why="${ni} cannot be read, so ${map} was not checked against this node's own network keys and is not written to network-config as committee_peers" ;;
        7)
            [[ "$out" =~ ^[0123456789]+$ ]] || out="?"
            why="${map} holds YAML this check does not read at line ${out} (an anchor, a tag, a block scalar, an explicit key or a value over several lines), so it is not written to network-config as committee_peers"
            ;;
        9)
            why="${map} lists ${out:0:16}… more than once at its first level, so it is not written to network-config as committee_peers"
            tail="a node whose committee_peers names a key twice cannot read its network-config and refuses to start, at every epoch, while the map on its launch line keeps the last entry for that key. The map stays installed and in use: the node still dials its peers at start, keeps its trusted hubs and finds the other validators through peer discovery, and the P2P committee allowlist keeps the map in its floor. To have it written as committee_peers, keep one entry per key (check that the one kept has that validator's addresses) and install it again with edit-config.sh --set bootstrap_peers=FILE."
            ;;
        8)
            why="${map} has an entry for this node, ${out:0:16}…, whose network keys are not this node's own (the primary and worker network_key in ${ni}), so it is not written to network-config as committee_peers"
            tail="a node whose committee_peers entry for itself names other network keys than its node-info.yaml refuses to start, at every epoch. The map stays installed and in use: the node still dials its peers at start, keeps its trusted hubs and finds the other validators through peer discovery, and the P2P committee allowlist keeps the map in its floor. To have it written as committee_peers, give that entry the network keys of ${ni} (keys made again after the map was shared leave it stale) and install it again with edit-config.sh --set bootstrap_peers=FILE."
            ;;
        *) why="${map} could not be checked against the genesis committee in ${cf}, so it is not written to network-config as committee_peers" ;;
    esac
    printf '%s: %s\n' "$why" "${tail:-a node whose committee_peers misses a genesis validator refuses to start while its chain is at epoch 0, where every new data dir starts. The map stays installed and in use: the node still dials its peers at start, keeps its trusted hubs and finds the other validators through peer discovery, and the P2P committee allowlist keeps the map in its floor. To have it written as committee_peers, list every genesis validator in it (this node too, when it is one; hubs may stay beside them) and install it again with edit-config.sh --set bootstrap_peers=FILE.}"
    return 1
}

# tn_trusted_nodes_shape_ok FILE [WORKERS] -- rc 0 when FILE has the shape of the
# node's trusted nodes map in block YAML: top-level keys that are BLS public keys
# (base58 of the 96-byte key, 131 or 132 characters, as node-info.yaml writes
# them), each named once and holding primary and workers and nothing else (the
# node refuses unknown fields there; a field name may be quoted). primary has a
# network_address and a network_key that are not empty; workers holds the worker
# ids 0 to WORKERS-1 and no others (WORKERS, default 1, is how many workers this
# node runs, tn_local_worker_count: the node stops at start on any other set), each
# id a plain number named once and a block with a network_address and a
# network_key of its own. So an entry copied whole from a node-info.yaml, whose
# workers are a list, is refused. Every network_address is one the node can
# dial (tn_map_addr_check). Comments, blank lines and a leading "---" may
# appear, and a byte order mark and CRLF line ends are read past, as the
# renderer drops them. The node has no check flag for this map, so setup-node and
# edit-config run this, then tn_trusted_nodes_node_check, before they install
# one; a map that passes both and is still wrong stops the node at start.
# Otherwise rc 1, with the reason on stdout.
tn_trusted_nodes_shape_ok() {
    local out rc=0 nwk="${2:-1}"
    [[ "$nwk" =~ ^[1-9][0-9]{0,4}$ ]] || nwk=1
    # the awk text holds no single quote; sq carries one
    out="$(awk -v sq="'" -v nwk="$nwk" '
        function short(k) { return (length(k) > 16) ? substr(k, 1, 16) "..." : k }
        function fail(msg) { reason = msg; failed = 1; exit }
        # what the current worker still lacks once it ends
        function wlacks() {
            if (wid == "") return ""
            if (!waddr) return "worker " wid " of " short(key) " has no network_address"
            if (!wnkey) return "worker " wid " of " short(key) " has no network_key"
            return ""
        }
        # what the current entry still lacks once it ends
        function lacks() {
            if (key == "") return ""
            w = wlacks()
            if (w != "") return w
            if (!prim) return "the entry " short(key) " has no primary"
            if (!addr) return "the primary of " short(key) " has no network_address"
            if (!nkey) return "the primary of " short(key) " has no network_key"
            if (!work) return "the entry " short(key) " has no workers"
            if (!nw) return "the workers of " short(key) " name no worker id"
            if (nw < nwk) return "the workers of " short(key) " name " nw " of the " nwk " workers this node runs: each entry holds " wl
            return ""
        }
        # whether the value after the first colon is something other than null
        function has_value(s) {
            sub(/^[^:]*:[ \t]*/, "", s)
            sub(/[ \t]+#.*$/, "", s)
            sub(/[ \t]+$/, "", s)
            return !(s == "" || s == "~" || s == "null" || s == "\"\"" || s == sq sq)
        }
        BEGIN {
            bom = "\357\273\277"
            nwk += 0
            wl = (nwk == 1) ? "worker 0 alone" : "workers 0 to " (nwk - 1)
        }
        {
            s = $0
            # read as tn_network_config_render reads the map: a byte order mark and
            # CRLF line ends, which a file saved on Windows may carry, are not in it
            if (NR == 1 && index(s, bom) == 1) s = substr(s, length(bom) + 1)
            sub(/\r$/, "", s)
            if (s ~ /^[ \t]*$/ || s ~ /^[ \t]*#/) next
            if (s ~ /^(---|[.][.][.])[ \t]*$/) {
                if (seen) ended = 1
                next
            }
            if (ended) fail("line " NR " starts a second YAML document; the file holds one map")
            seen = 1
            if (s ~ /^ *\t/) fail("line " NR " is indented with a tab; YAML indents with spaces")
            match(s, /^ */)
            ind = RLENGTH
            # a quoted field name ("primary":) is the same field to the node
            if (ind > 0 && match(s, "^ *[\"" sq "][a-z_]+[\"" sq "]"))
                s = substr(s, 1, ind) substr(s, ind + 2, RLENGTH - ind - 2) substr(s, RLENGTH + 1)
            if (ind == 0) {
                m = lacks()
                if (m != "") fail(m)
                k = s
                sub(/[ \t]+#.*$/, "", k)
                sub(/[ \t]+$/, "", k)
                if (k !~ /:$/) fail("line " NR " is not a BLS public key and a colon, with the entry indented below it")
                k = substr(k, 1, length(k) - 1)
                q = substr(k, 1, 1)
                if ((q == "\"" || q == sq) && length(k) > 2 && substr(k, length(k), 1) == q)
                    k = substr(k, 2, length(k) - 2)
                if (k !~ /^[1-9A-HJ-NP-Za-km-z]+$/)
                    fail("line " NR ": " short(k) " is not a BLS public key (base58, as in node-info.yaml)")
                if (length(k) < 131 || length(k) > 132)
                    fail("line " NR ": " short(k) " is not a BLS public key: it is " length(k) " characters long, and a key is 131 or 132 (96 bytes in base58, as in node-info.yaml)")
                if (k in keys) fail("line " NR ": the BLS key " short(k) " is in the map twice")
                keys[k] = 1
                n++
                key = k
                fld = 0; pfld = 0; prim = 0; addr = 0; nkey = 0; work = 0; inprim = 0
                inwork = 0; wfld = 0; nw = 0; wid = ""; split("", wids)
                next
            }
            if (key == "") fail("line " NR " is indented, but no BLS public key comes before it")
            if (fld == 0) fld = ind
            if (ind < fld) fail("line " NR " is indented less than the lines above it in the entry " short(key))
            if (ind == fld) {
                m = wlacks()
                if (m != "") fail(m)
                wid = ""
                c = substr(s, ind + 1)
                f = c
                sub(/[ \t]*:.*$/, "", f)
                inprim = 0
                inwork = 0
                if (f == "primary") {
                    if (prim) fail("line " NR ": the entry " short(key) " has primary twice")
                    if (c !~ /^primary:[ \t]*(#.*)?$/)
                        fail("line " NR ": write primary as a block, with network_address and network_key on their own lines below it")
                    prim = 1
                    inprim = 1
                    pfld = 0
                } else if (f == "workers") {
                    if (work) fail("line " NR ": the entry " short(key) " has workers twice")
                    if (c !~ /^workers:[ \t]*(#.*)?$/)
                        fail("line " NR ": write workers as a block: each worker id on its own line below it, holding network_address and network_key")
                    work = 1
                    inwork = 1
                } else {
                    fail("line " NR ": " short(f) " is not a field of a trusted node; an entry holds primary and workers")
                }
                next
            }
            if (inprim) {
                if (pfld == 0) pfld = ind
                if (ind == pfld) {
                    c = substr(s, ind + 1)
                    if (c ~ /^network_address[ \t]*:/) {
                        if (!has_value(c)) fail("line " NR ": the network_address of " short(key) " is empty")
                        addr = 1
                    } else if (c ~ /^network_key[ \t]*:/) {
                        if (!has_value(c)) fail("line " NR ": the network_key of " short(key) " is empty")
                        nkey = 1
                    }
                }
            } else if (inwork) {
                if (wfld == 0) wfld = ind
                if (ind < wfld) fail("line " NR " is indented less than the worker ids above it in the entry " short(key))
                if (ind == wfld) {
                    m = wlacks()
                    if (m != "") fail(m)
                    c = substr(s, ind + 1)
                    id = c
                    sub(/[ \t]*:.*$/, "", id)
                    if (id !~ /^(0|[1-9][0-9]*)$/)
                        fail("line " NR ": " short(id) " is not a worker id; the workers of " short(key) " are keyed by plain numbers from 0, as 0, 1, 2")
                    if (id + 0 >= nwk)
                        fail("line " NR ": worker " id " of " short(key) " is not one this node runs: it runs " nwk " worker" (nwk == 1 ? "" : "s") ", so each entry holds " wl " (the node stops at start on any other worker id)")
                    if (c !~ /^[0-9]+[ \t]*:[ \t]*(#.*)?$/)
                        fail("line " NR ": write worker " id " of " short(key) " as a block, with network_address and network_key on their own lines below it")
                    if ((id + 0) in wids) fail("line " NR ": the entry " short(key) " has worker " id " twice")
                    wids[id + 0] = 1
                    nw++
                    wid = id; wefld = 0; waddr = 0; wnkey = 0
                    next
                }
                if (wefld == 0) wefld = ind
                if (ind == wefld) {
                    c = substr(s, ind + 1)
                    if (c ~ /^network_address[ \t]*:/) {
                        if (!has_value(c)) fail("line " NR ": the network_address of worker " wid " of " short(key) " is empty")
                        waddr = 1
                    } else if (c ~ /^network_key[ \t]*:/) {
                        if (!has_value(c)) fail("line " NR ": the network_key of worker " wid " of " short(key) " is empty")
                        wnkey = 1
                    }
                }
            }
        }
        END {
            if (!failed) {
                reason = lacks()
                if (reason != "") failed = 1
                else if (n == 0) { reason = "it holds no BLS public key entries"; failed = 1 }
            }
            if (failed) {
                print reason
                exit 1
            }
        }' "$1" 2>&1)" || rc=$?
    if [[ $rc -ne 0 ]]; then
        printf '%s' "${out:-could not read ${1}}"
        return 1
    fi
    tn_map_addr_check "$1"
}

# tn_trusted_nodes_node_check SPEC FILE -- rc 0 when the node binary of runner SPEC
# reads every entry of FILE, a trusted nodes map tn_trusted_nodes_shape_ok passed.
# The node has no check flag for this map, but its entries and those of a
# --bootstrap-peers map are one entry type (a primary and workers, each a
# network_address and a network_key), so FILE goes to tn_node_parse_check as a
# --bootstrap-peers map: line for line, read as the shape check reads it, with each
# worker id turned into a list item ("0:" becomes "-"). The node then parses every
# BLS key, network_key and network_address (its IP literal and /p2p peer id) and
# every YAML line as it does at start, and a refusal names a line of FILE. It
# cannot see what the node checks only at start: the worker ids (the shape check
# holds them to 0, 1, ...), whether a /p2p peer id is the one of its network_key,
# and whether a network key is this node's or another hub's. rc 1 refused, with the
# node's reason on stdout; rc 4 the check could not run.
tn_trusted_nodes_node_check() {
    local map out rc=0
    # the awk text holds no single quote; sq carries one
    map="$(awk -v sq="'" '
        BEGIN { bom = "\357\273\277"; wk = -1 }
        {
            s = $0
            if (NR == 1 && index(s, bom) == 1) s = substr(s, length(bom) + 1)
            sub(/\r$/, "", s)
            match(s, /^ */)
            ind = RLENGTH
            t = substr(s, ind + 1)
            if (t != "" && t !~ /^[ \t]*#/) {
                if (wk >= 0 && ind <= wk) wk = -1
                if (wk >= 0 && wi < 0) wi = ind
                if (wk >= 0 && ind == wi) s = substr(s, 1, ind) "-"
                else if (ind > 0 && t ~ ("^[\"" sq "]?workers[\"" sq "]?[ \t]*:")) { wk = ind; wi = -1 }
            }
            print s
        }' "$2" 2>/dev/null)" || { printf 'could not read %s\n' "$2"; return 4; }
    out="$(tn_node_parse_check "$1" --bootstrap-peers "$map")" || rc=$?
    # the reason, without the flag the map went in through
    out="${out#error: }"
    printf '%s\n' "${out#"invalid value '…' for '--bootstrap-peers <MAP>': "}"
    return "$rc"
}

# tn_local_worker_count DATA_DIR -- how many workers the node of DATA_DIR runs: the
# workers its node-info.yaml lists (tn_node_info_worker_ports), or 1 before there is
# one, as setup-node generates the keys of one worker.
tn_local_worker_count() {
    local ports
    ports="$(tn_node_info_worker_ports "${1%/}/node-info.yaml" 2>/dev/null)" || ports=""
    if [[ -z "$ports" ]]; then
        printf '1\n'
        return 0
    fi
    printf '%s\n' "$ports" | awk 'END { print NR }'
}

# tn_trusted_nodes_merge DEST DATA_DIR LOCAL TRUSTED SERVERS PEERS [progress-fn] --
# write to DEST the trusted nodes map of a closed install (this repository's #105):
# the entries of LOCAL, the operator's map, then those of TRUSTED, the network's
# pinned trusted_nodes.yaml, then those of SERVERS, its pinned
# bootstrap_servers.yaml. Each is an absolute path or none. A BLS key keeps the
# entry of the first source that names it, so the operator's entry wins over a
# published one, and this node's own key (bls_public_key of
# DATA_DIR/node-info.yaml) is left out of every source, with an info line. N is
# the number of workers this node runs (tn_local_worker_count DATA_DIR): a
# published entry that lists more keeps workers 0 to N-1, with an info line, and
# one that lacks any of them is left out with a warning, because the node refuses
# a trusted entry without every worker id it runs. The operator's entries are
# never trimmed or left out for their workers, whether DEST is a copy of LOCAL
# or not: tn_trusted_nodes_shape_ok, which the callers run on DEST, holds them
# to 0 to N-1. PEERS, the bootstrap map when it is the pinned
# committee_peers.yaml, is compared and never merged. The sources are refused as
# the node refuses them at start: one BLS key with two network keys for one swarm
# (the primary or a worker id), one network key under two BLS keys, or a key
# other than this node's with one of this node's network keys (node-info.yaml;
# not checked against PEERS, as the node does not check its bootstrap map against
# its own keys). An entry left out because an earlier source names its key is
# compared too, so a published entry that contradicts the operator's stops the
# merge instead of being dropped unseen; an entry left out as this node's own key,
# or for lacking a worker id this node runs, is not, as the node never reads it.
# When the operator's file is one of the two, the refusal says to correct the entry
# there; when both are published files, it says neither can be corrected and names
# none (no trusted nodes) as the way through. Each file is read as
# _tn_node_info_flat reads block YAML, so a list of workers and a map of worker ids
# read alike and comments, "---", a byte order mark and CRLF line ends are read
# past. Each entry, the operator's too (without its comments), is written in block
# YAML: the key, then primary and workers by id, each with its network_address and
# network_key and an rpc only when it is not null (one value quoted as needed, a
# flow map as written), so a published entry with rpc: ~ and one without rpc give
# the same text. When no published entry is added and no operator entry is left
# out, DEST is a byte copy of LOCAL (empty when LOCAL is none). Info and warning
# lines go to progress-fn (_tn_c4_say, kinds log and warn), with its stdout sent
# to stderr, or to stderr without one, so a caller that captures the result with
# $(...) reads the counts line alone.
#   rc 0  DEST written; prints "<o> <p> <b>", the entries kept from LOCAL, TRUSTED
#         and SERVERS
#   rc 1  refused: a contradiction above, or a source that is not a map keyed by
#         BLS public key or is indented with a tab; the reason on stdout
#   rc 4  a file cannot be read (a node-info.yaml without bls_public_key
#         included), an argument is not one of the above, or DEST cannot be
#         written; the reason on stdout
tn_trusted_nodes_merge() {
    local dest="${1:-}" dd="${2:-}" fn="${7:-}" tab=$'\t' ni nwk name f flat rc stream="" prog out line counts=""
    if [[ $# -lt 6 || "$dest" != /* || -z "$dd" ]]; then
        printf 'tn_trusted_nodes_merge: expected DEST DATA_DIR LOCAL TRUSTED SERVERS PEERS [progress-fn], DEST an absolute path.\n'
        return 4
    fi
    ni="${dd%/}/node-info.yaml"
    # one stream for one awk: per input a "#src<TAB>NAME<TAB>PATH" line, then the
    # file flattened (node-info.yaml first, then the sources in merge order)
    for name in node LOCAL TRUSTED SERVERS PEERS; do
        case "$name" in
            node) f="$ni" ;;
            LOCAL) f="$3" ;;
            TRUSTED) f="$4" ;;
            SERVERS) f="$5" ;;
            *) f="$6" ;;
        esac
        if [[ "$name" != node ]]; then
            [[ "$f" != none ]] || continue
            if [[ "$f" != /* ]]; then
                printf "Trusted nodes: '%s' is neither an absolute path nor none, so the trusted nodes map was not merged.\n" "$f"
                return 4
            fi
        fi
        rc=0
        if [[ -f "$f" && -r "$f" ]]; then
            flat="$(_tn_node_info_flat "$f")" || rc=$?
        else
            rc=2
        fi
        if [[ "$name" == node && "$rc" -ne 0 ]]; then
            printf "cannot read this node's BLS key from %s, so the trusted nodes map was not merged\n" "$ni"
            return 4
        elif [[ "$rc" -eq 3 ]]; then
            printf 'Trusted nodes: %s is indented with a tab, which YAML forbids, so the trusted nodes map was not merged.\n' "$f"
            return 1
        elif [[ "$rc" -ne 0 ]]; then
            printf 'Trusted nodes: cannot read %s, so the trusted nodes map was not merged.\n' "$f"
            return 4
        fi
        stream="${stream}#src${tab}${name}${tab}${f}"$'\n'"${flat}"$'\n'
    done
    nwk="$(tn_local_worker_count "$dd")" || nwk=1
    [[ "$nwk" =~ ^[1-9][0-9]*$ ]] || nwk=1
    # The awk text holds no single quote; sq carries one. Its tables are keyed by
    # source (LOCAL, TRUSTED, SERVERS, PEERS), BLS key and swarm: "p" the primary,
    # "w<id>" a worker. It prints, on success, "copy" (DEST is LOCAL byte for
    # byte) or the map as "map<TAB><line>", then the info and warning lines as
    # "<kind><TAB><text>" and "count<TAB><o> <p> <b>"; a refusal is its reason
    # alone and exit 1; exit 4 is a node-info.yaml without bls_public_key.
    # shellcheck disable=SC2016
    prog='
        function short(k) { return substr(k, 1, 16) "…" }
        function swarm(sw) { return (sw == "p") ? "primary" : "worker " substr(sw, 2) }
        function refuse(m) { print m; exit 1 }
        function say(kind, m) { MS[++nm] = kind "\t" m }
        function bls(k) { return k ~ ("^" b58 "+$") && length(k) >= 131 && length(k) <= 132 }
        # a scalar as YAML: plain when it is plainly safe, else single-quoted
        function yv(v) {
            if (v ~ /^[A-Za-z0-9\/][-A-Za-z0-9\/:._~%+=@]*$/) return v
            gsub(sq, sq sq, v)
            return sq v sq
        }
        # fix(s0, f0): the end of a refusal whose first entry is in source s0, file
        # f0, and whose second is in a later source: the operator can correct
        # their own file, never a published one
        function fix(s0, f0) {
            if (s0 == "LOCAL") return "Correct or remove the entry in " f0 "."
            return "Both files are published with the network" sq "s chain configs, so neither can be corrected here; set the trusted nodes to none to install without the published nodes, and report it."
        }
        # bind(s, k, sw): the network key of swarm sw of entry k of source s,
        # against this node, the keys bound so far and their owners
        function bind(s, k, sw,    nk) {
            nk = N[s, k, sw]
            if (nk == "") return
            if (s != "PEERS" && (nk in MINE))
                refuse("Trusted nodes: " short(k) " has network key " short(nk) " for its " swarm(sw) " in " F[s] ", which is one of this node" sq "s own network keys (" F["node"] "); the node refuses to start with it. Correct or remove the entry in " F[s] ".")
            if (((sw, k) in BK) && BK[sw, k] != nk)
                refuse("Trusted nodes: " short(k) " has network key " short(BK[sw, k]) " for its " swarm(sw) " in " BF[sw, k] " and " short(nk) " in " F[s] "; the node refuses to start with both. " fix(BS[sw, k], BF[sw, k]))
            if ((nk in PK) && PK[nk] != k)
                refuse("Trusted nodes: network key " short(nk) " is the " swarm(PS[nk]) " network key of " short(PK[nk]) " in " PF[nk] " and the " swarm(sw) " network key of " short(k) " in " F[s] "; the node refuses to start with both. " fix(PN[nk], PF[nk]))
            if (!((sw, k) in BK)) { BK[sw, k] = nk; BF[sw, k] = F[s]; BS[sw, k] = s }
            if (!(nk in PK)) { PK[nk] = k; PF[nk] = F[s]; PS[nk] = sw; PN[nk] = s }
        }
        # endpoint(s, k, sw, ind): the lines of one endpoint, indented by ind; an
        # rpc given as one value is written through yv, unless it is a flow map
        # or list, which is written as its raw text
        function endpoint(s, k, sw, ind,    j, r) {
            if (A[s, k, sw] != "") ML[++nl] = ind "network_address: " yv(A[s, k, sw])
            if (N[s, k, sw] != "") ML[++nl] = ind "network_key: " yv(N[s, k, sw])
            r = R[s, k, sw]
            if (r != "") {
                j = substr(r, 1, 1) substr(r, length(r), 1)
                ML[++nl] = ind "rpc: " ((j == "{}" || j == "[]") ? r : yv(r))
                return
            }
            r = 0
            for (j = 1; j <= RN[s, k, sw]; j++) {
                if (RV[s, k, sw, j] == "" || index(RK[s, k, sw, j], ".")) continue
                if (!r++) ML[++nl] = ind "rpc:"
                ML[++nl] = ind "  " RK[s, k, sw, j] ": " yv(RV[s, k, sw, j])
            }
        }
        BEGIN {
            FS = "\t"
            # every character listed: in a UTF-8 locale a range matches more
            b58 = "[123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz]"
            nwk += 0
        }
        $0 == "" { next }
        $1 == "#src" { s = $2; F[s] = $3; next }
        {
            p = $1
            v = substr($0, length(p) + 2)
            if (s == "node") { NI[p] = v; next }
            k = p
            r = ""
            if ((i = index(p, ".")) > 0) { k = substr(p, 1, i - 1); r = substr(p, i + 1) }
            if (!((s, k) in E)) { E[s, k] = 1; O[s, ++NE[s]] = k }
            if (index(r, "primary.") == 1) {
                sw = "p"
                f = substr(r, 9)
            } else if (index(r, "workers.") == 1) {
                r = substr(r, 9)
                f = ""
                if ((i = index(r, ".")) > 0) { f = substr(r, i + 1); r = substr(r, 1, i - 1) }
                if (r !~ /^[0-9]+$/) next
                id = r + 0
                if (!((s, k, id) in W)) { W[s, k, id] = 1; WO[s, k, ++WC[s, k]] = id; if (id + 1 > WM[s, k]) WM[s, k] = id + 1 }
                sw = "w" id
            } else next
            if (f == "network_address") A[s, k, sw] = v
            else if (f == "network_key") N[s, k, sw] = v
            else if (f == "rpc") R[s, k, sw] = v
            else if (index(f, "rpc.") == 1) { j = ++RN[s, k, sw]; RK[s, k, sw, j] = substr(f, 5); RV[s, k, sw, j] = v }
        }
        END {
            own = NI["bls_public_key"]
            if (own == "") exit 4
            # this node: its primary and every worker it runs (or the single worker
            # of an old node-info.yaml)
            if (NI["p2p_info.primary.network_key"] != "") MINE[NI["p2p_info.primary.network_key"]] = 1
            for (i = 0; ("p2p_info.workers." i ".network_key") in NI; i++)
                if (NI["p2p_info.workers." i ".network_key"] != "") MINE[NI["p2p_info.workers." i ".network_key"]] = 1
            if (NI["p2p_info.worker.network_key"] != "") MINE[NI["p2p_info.worker.network_key"]] = 1
            split("LOCAL TRUSTED SERVERS PEERS", SRC, " ")
            for (si = 1; si <= 4; si++) {
                s = SRC[si]
                if (!(s in F)) continue
                for (e = 1; e <= NE[s]; e++) {
                    k = O[s, e]
                    if (!bls(k))
                        refuse("Trusted nodes: " F[s] " is not a map keyed by BLS public key (" short(k) " is not one), so the trusted nodes map was not merged.")
                    if (k == own) {
                        if (s != "PEERS") say("log", "Trusted nodes: " short(k) " left out of " F[s] ": it is this node" sq "s own key.")
                        if (s == "LOCAL") lout = 1
                        continue
                    }
                    full = 1
                    for (i = 0; i < nwk; i++) if (!((s, k, i) in W)) full = 0
                    if (s != "LOCAL" && s != "PEERS" && !full) {
                        say("warn", "Trusted nodes: " short(k) " of " F[s] " runs " (WC[s, k] + 0) " worker(s) and this node runs " nwk "; the node refuses a trusted entry without every worker id it runs, so this entry is left out.")
                        continue
                    }
                    # the swarms the node compares: those of an entry it trusts,
                    # and every worker of an entry of its bootstrap map
                    top = (s == "PEERS") ? WM[s, k] + 0 : nwk
                    bind(s, k, "p")
                    for (i = 0; i < top; i++) if ((s, k, i) in W) bind(s, k, "w" i)
                    if (s == "PEERS" || (k in OUT)) continue
                    OUT[k] = 1
                    C[s]++
                    if (s != "LOCAL") {
                        added = 1
                        if (WC[s, k] > nwk)
                            say("log", "Trusted nodes: " short(k) " of " F[s] " runs " WC[s, k] " workers and this node runs " nwk ", so its entry keeps " (nwk == 1 ? "worker 0 alone." : "workers 0 to " (nwk - 1) "."))
                    }
                    ML[++nl] = k ":"
                    ML[++nl] = "  primary:"
                    endpoint(s, k, "p", "    ")
                    ML[++nl] = "  workers:"
                    for (i = 0; i < nwk; i++) {
                        if (!((s, k, i) in W)) continue
                        ML[++nl] = "    " i ":"
                        endpoint(s, k, "w" i, "      ")
                    }
                    # an entry of LOCAL keeps its other worker ids too, in the
                    # order written: the shape check of the callers refuses them
                    # in DEST as it does in a byte copy of LOCAL
                    if (s == "LOCAL")
                        for (j = 1; j <= WC[s, k]; j++) {
                            i = WO[s, k, j] + 0
                            if (i < nwk) continue
                            ML[++nl] = "    " i ":"
                            endpoint(s, k, "w" i, "      ")
                        }
                }
            }
            if (!added && !lout) print "copy"
            else for (i = 1; i <= nl; i++) print "map\t" ML[i]
            for (i = 1; i <= nm; i++) print MS[i]
            print "count\t" (C["LOCAL"] + 0) " " (C["TRUSTED"] + 0) " " (C["SERVERS"] + 0)
        }'
    rc=0
    out="$(awk -v nwk="$nwk" -v sq="'" "$prog" <<<"$stream" 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 4 ]]; then
        printf "cannot read this node's BLS key from %s, so the trusted nodes map was not merged\n" "$ni"
        return 4
    elif [[ "$rc" -eq 1 && -n "$out" ]]; then
        printf '%s\n' "$out"
        return 1
    elif [[ "$rc" -ne 0 ]]; then
        printf 'Trusted nodes: the merge could not run, so the trusted nodes map was not merged.\n'
        return 4
    fi
    if [[ "${out%%$'\n'*}" == copy ]]; then
        if [[ "$3" == none ]]; then
            { : > "$dest"; } 2>/dev/null || rc=$?
        else
            { cat -- "$3" > "$dest"; } 2>/dev/null || rc=$?
        fi
    else
        { awk -F '\t' '$1 == "map" { print substr($0, 5) }' <<<"$out" > "$dest"; } 2>/dev/null || rc=$?
    fi
    if [[ "$rc" -ne 0 ]]; then
        printf 'Trusted nodes: cannot write %s, so the trusted nodes map was not merged.\n' "$dest"
        return 4
    fi
    while IFS= read -r line; do
        case "${line%%"$tab"*}" in
            log|warn) _tn_c4_say "${line%%"$tab"*}" "${line#*"$tab"}" "$fn" ;;
            count) counts="${line#*"$tab"}" ;;
        esac
    done <<<"$out"
    printf '%s\n' "$counts"
}

# tn_genesis_authority COMMITTEE_FILE BLS -- whether BLS, a BLS public key as
# node-info.yaml writes it, is a validator of the genesis committee in
# COMMITTEE_FILE: a key one level under its top-level "authorities:" entry. The file
# is read as _tn_node_info_flat reads block YAML (its paths authorities.<key>...),
# so comments, a leading "---", a byte order mark and CRLF line ends are read past.
# Prints nothing.
#   rc 0  BLS is one of the validators
#   rc 1  it is not (an empty BLS is none)
#   rc 3  COMMITTEE_FILE cannot be read, or is indented with a tab
#   rc 4  COMMITTEE_FILE names no validator under authorities
tn_genesis_authority() {
    local cf="${1:-}" flat rc=0
    [[ -n "$cf" && -f "$cf" && -r "$cf" ]] || return 3
    flat="$(_tn_node_info_flat "$cf")" || rc=$?
    [[ "$rc" -eq 0 ]] || return 3
    TN_GA_BLS="${2:-}" awk -F '\t' '
        index($1, "authorities.") == 1 {
            k = substr($1, 13)
            sub(/[.].*$/, "", k)
            if (k == "") next
            n++
            if (k == ENVIRON["TN_GA_BLS"]) found = 1
        }
        END { exit(n == 0 ? 4 : (found ? 0 : 1)) }
    ' <<<"$flat" 2>/dev/null
}

# The node keeps established connections for its privileged peers (the committee,
# its trusted nodes and Closed admission grants) on each swarm: a reserve of 50 that
# peers without privilege never take, sized for 25 at two connections each (one
# inbound, one outbound), within the 128 a swarm holds in all, which is 64 such
# peers (PRIVILEGED_ESTABLISHED_CONNECTION_RESERVE and MAX_ESTABLISHED_CONNECTIONS
# in telcoin-network crates/network-libp2p/src/consensus.rs). Past 25 privileged
# peers share the public connections too; past 64 they cannot all be connected at
# once. tn_privileged_peers_check counts them against both.
readonly TN_PRIVILEGED_PEERS_SIZED=25
readonly TN_PRIVILEGED_PEERS_MAX=64

# tn_privileged_peers_check DATA_DIR MAP -- count P, the privileged peers the node
# of DATA_DIR keeps on each swarm, as far as they are known before it starts: the
# distinct keys that are validators of the genesis committee other than this node
# (the authorities of DATA_DIR/genesis/committee.yaml, besides the bls_public_key
# of DATA_DIR/node-info.yaml) or keys of the trusted nodes map MAP (a path, or none
# for no trusted node). This node's own key never counts, and a trusted key that
# is also a validator counts once. Both files are read as _tn_node_info_flat reads
# block YAML. Nothing is dropped or refused for the count: the caller prints the
# line and keeps every entry.
#   rc 0  P is at most TN_PRIVILEGED_PEERS_SIZED; prints nothing
#   rc 1  P is above it and at most TN_PRIVILEGED_PEERS_MAX; prints the line that
#         setup-node and edit-config show as an ordinary progress line
#   rc 2  P is above TN_PRIVILEGED_PEERS_MAX; prints the line they show as a
#         warning
#   rc 4  the count could not be made (a file cannot be read, node-info.yaml has
#         no bls_public_key, the committee file names no validator); the reason
#         on stdout
tn_privileged_peers_check() {
    local dd="${1:-}" map="${2:-}" cf ni own flat rc=0 stream counts v t d p head
    cf="${dd%/}/genesis/committee.yaml"
    ni="${dd%/}/node-info.yaml"
    if [[ -z "$dd" || -z "$map" ]]; then
        printf 'tn_privileged_peers_check: expected DATA_DIR MAP.\n'
        return 4
    fi
    own="$(tn_node_info_field "$ni" bls_public_key)" || {
        printf "cannot count the privileged peers: cannot read this node's BLS key from %s\n" "$ni"
        return 4
    }
    if [[ -f "$cf" && -r "$cf" ]]; then
        flat="$(_tn_node_info_flat "$cf")" || rc=$?
    else
        rc=4
    fi
    if [[ "$rc" -ne 0 ]]; then
        printf 'cannot count the privileged peers: cannot read %s\n' "$cf"
        return 4
    fi
    stream="#committee"$'\n'"${flat}"$'\n'
    if [[ "$map" != none ]]; then
        if [[ -f "$map" && -r "$map" ]]; then
            flat="$(_tn_node_info_flat "$map")" || rc=$?
        else
            rc=4
        fi
        if [[ "$rc" -ne 0 ]]; then
            printf 'cannot count the privileged peers: cannot read %s\n' "$map"
            return 4
        fi
        stream="${stream}#map"$'\n'"${flat}"$'\n'
    fi
    # "<v> <t> <d>": the validators besides this node, the trusted keys besides
    # it, and the trusted keys that are validators; exit 4 for no validator
    counts="$(TN_PP_OWN="$own" awk -F '\t' '
        $0 == "#committee" || $0 == "#map" { s = $0; next }
        $0 == "" { next }
        s == "#committee" {
            if (index($1, "authorities.") != 1) next
            k = substr($1, 13)
            sub(/[.].*$/, "", k)
            if (k != "") V[k] = 1
            next
        }
        {
            k = $1
            sub(/[.].*$/, "", k)
            if (k != "") M[k] = 1
        }
        END {
            own = ENVIRON["TN_PP_OWN"]
            for (k in V) { nv++; if (k != own) v++ }
            if (!nv) exit 4
            for (k in M) if (k != own) { t++; if (k in V) d++ }
            print v + 0, t + 0, d + 0
        }' <<<"$stream" 2>/dev/null)" || {
        printf 'cannot count the privileged peers: %s names no validator under authorities\n' "$cf"
        return 4
    }
    read -r v t d <<<"$counts"
    p=$((v + t - d))
    (( p > TN_PRIVILEGED_PEERS_SIZED )) || return 0
    head="${p} privileged peers on each swarm: ${v} genesis validators besides this node and ${t} trusted nodes (${d} of them validators too)."
    if (( p <= TN_PRIVILEGED_PEERS_MAX )); then
        printf '%s The node reserves %s connections per swarm for privileged peers, sized for %s at two connections each; past that they also use the connections public peers share, up to %s in all. Every entry is kept.\n' \
            "$head" "$((TN_PRIVILEGED_PEERS_SIZED * 2))" "$TN_PRIVILEGED_PEERS_SIZED" "$((TN_PRIVILEGED_PEERS_MAX * 2))"
        return 1
    fi
    printf '%s At two connections each that is more than the %s connections a swarm holds, so the node cannot keep all of them connected at once. Every entry is kept; consider removing some of your own trusted nodes.\n' \
        "$head" "$((TN_PRIVILEGED_PEERS_MAX * 2))"
    return 2
}

# tn_map_addr_check FILE -- rc 0 when every network_address in the trusted nodes
# or bootstrap peers map FILE is one the node can dial:
# /ip4/<address>/udp/<port>/quic-v1 or /ip6/<address>/udp/<port>/quic-v1,
# optionally followed by /p2p/<peer id>, as node-info.yaml writes them. The
# node's P2P transport is QUIC over IP and nothing else. It starts with an
# address that names a host (/dns, /dns4, /dns6, /dnsaddr), another transport
# (/tcp) or UDP port 0 and keeps it, but never dials it and says so only at
# debug log level, and the P2P committee allowlist takes no address from a host
# name. A value that is no multiaddr, or a peer id with a character outside
# letters and digits, stops the node at start. The node's own parse check of a
# peers map (node --bootstrap-peers MAP --help) accepts the first three. The map
# is read line by line, block or flow YAML: a value may be quoted or on the line
# after its key, a "#" comment is not read, and the entry a refusal names is the
# last key at column 0 above the address. Otherwise rc 1, with the first
# refusal on stdout: its line, the entry's BLS key and the address (both
# shortened) and what the node takes instead.
tn_map_addr_check() {
    local out rc=0
    # the awk text holds no single quote; sq carries one
    out="$(awk -v sq="'" '
        function short(s, n) { return (length(s) > n) ? substr(s, 1, n) "..." : s }
        function ip4(a,    n, p, i) {
            n = split(a, p, ".")
            if (n != 4) return 0
            for (i = 1; i <= 4; i++)
                if (p[i] !~ /^[0-9]+$/ || length(p[i]) > 3 || p[i] + 0 > 255) return 0
            return 1
        }
        # whether A is IP, then UDP and QUIC v1, then an optional peer id
        function dialable(a,    n, p) {
            n = split(a, p, "/")
            if ((n != 6 && n != 8) || p[1] != "") return 0
            if (p[2] == "ip4") {
                if (!ip4(p[3])) return 0
            } else if (p[2] == "ip6") {
                if (p[3] !~ /^[0-9A-Fa-f:.]+$/ || p[3] !~ /:/) return 0
            } else return 0
            if (p[4] != "udp" || p[5] !~ /^[0-9]+$/ || length(p[5]) > 5 || p[5] + 0 > 65535 || p[5] + 0 == 0) return 0
            if (p[6] != "quic-v1") return 0
            if (n == 8 && (p[7] != "p2p" || p[8] !~ /^[0-9A-Za-z]+$/)) return 0
            return 1
        }
        {
            s = $0
            sub(/\r$/, "", s)
            sub(/(^|[ \t])#.*$/, "", s)
            gsub(sq, "\"", s)
            if (s ~ /^"?[0-9A-Za-z]/) {
                key = s
                sub(/"?[ \t]*:.*$/, "", key)
                sub(/^"/, "", key)
            }
            # a value on the line after "network_address:" is that address
            if (pend && s ~ /[^ \t]/) { pend = 0; sub(/^[ \t]*/, "network_address: ", s) }
            t = s
            while (match(t, /network_address"?[ \t]*:[ \t]*/)) {
                t = substr(t, RSTART + RLENGTH)
                pend = (t == "")
                v = t
                if (substr(v, 1, 1) == "\"") {
                    v = substr(v, 2)
                    sub(/".*$/, "", v)
                } else {
                    sub(/[ \t]*[],}].*$/, "", v)
                    sub(/[ \t]+$/, "", v)
                }
                if (v == "" || dialable(v)) continue
                if (v ~ /^\/dns(4|6|addr)?\//)
                    why = "is a DNS name (" short(v, 40) "): the node does not resolve names, so it would never dial it. Give the IP address instead"
                else
                    why = "(" short(v, 40) ") is not an address the node can dial"
                of = (key == "") ? "" : " of " short(key, 16)
                print "line " NR ": the network_address" of " " why "; the node takes /ip4/<address>/udp/<port>/quic-v1/p2p/<peer id> (or /ip6/...), as node-info.yaml writes it"
                bad = 1
                exit 1
            }
        }
        END { if (bad) exit 1 }' "$1" 2>&1)" || rc=$?
    if [[ $rc -ne 0 ]]; then
        printf '%s' "${out:-could not read ${1}}"
        return 1
    fi
    return 0
}

# Record the ref of the source binary that was just installed, in a marker next
# to the binary (<install_dir>/telcoin-network.version). The UI reads this to show
# the version of the RUNNING binary instead of `git describe` of the source
# checkout -- which diverges after a prepare or a rolled-back apply (the checkout
# moves, the installed binary does not). Written only on a successful install /
# verified apply, so after a rollback the marker still names the running binary.
# Args: <install_dir> [<source_dir>] [<fallback_ref>]
write_source_version_marker() {
    local install_dir="$1" source_dir="${2:-$TN_SOURCE_DIR}" fallback="${3:-}"
    local marker="${install_dir}/telcoin-network.version" desc=""
    if [[ -d "${source_dir}/.git" ]]; then
        desc=$(git -C "$source_dir" describe --tags --always --dirty 2>/dev/null || true)
    fi
    [[ -z "$desc" ]] && desc="$fallback"
    [[ -z "$desc" ]] && return 0
    # Root-owned 0644 through a temp file and a rename. A refusal (the install
    # dir not yet root-owned) only costs the UI its version label, so warn and
    # go on rather than fail the install or apply that called this.
    if ! tn_write_root_file "$marker" 0644 <<< "$desc"; then
        print_warn "Could not record the installed version in ${marker}." >&2
    fi
    return 0
}

select_network() {
    print_header "Network Selection"
    echo "  Which network do you want to connect to?"
    echo ""
    # network-gated: the testnet choice of the network menu
    echo "  1) Adiri Testnet  (Chain ID: ${TESTNET_CHAIN_ID})  -- for testing"
    if tn_mainnet_enabled; then
        echo "  2) Mainnet        (Chain ID: ${MAINNET_CHAIN_ID})  -- for production"
    else
        echo "  2) Mainnet        (Chain ID: ${MAINNET_CHAIN_ID})  -- for production (coming soon)"
    fi
    echo ""

    local choice
    while true; do
        read -r -p "  Enter choice [1/2]: " choice
        case "$choice" in
            1)
                NETWORK="testnet"
                CHAIN_ID="$TESTNET_CHAIN_ID"
                CHAIN_NAME="$TESTNET_CHAIN_NAME"
                RPC_URL="$TESTNET_RPC_URL"
                EXPLORER_URL="$TESTNET_EXPLORER"
                break
                ;;
            2)
                if tn_mainnet_enabled; then
                    NETWORK="mainnet"
                    CHAIN_ID="$MAINNET_CHAIN_ID"
                    CHAIN_NAME="$MAINNET_CHAIN_NAME"
                    RPC_URL="$MAINNET_RPC_URL"
                    EXPLORER_URL="$MAINNET_EXPLORER"
                    break
                fi
                echo ""
                print_warn "Mainnet has not launched yet."
                print_info "Mainnet configuration will be available once the network goes live."
                # network-gated: shown only while mainnet is disabled: points at the testnet choice
                print_info "Please select Adiri Testnet for now."
                echo ""
                read -r -p "  Press Enter to return to network selection..."
                echo ""
                ;;
            *)
                print_warn "Please enter 1 or 2."
                ;;
        esac
    done
    print_ok "Network: ${NETWORK} (Chain ID: ${CHAIN_ID})"
}

select_install_method() {
    print_header "Binary Installation Method"
    echo "  How would you like to obtain the telcoin binary?"
    echo ""
    echo "  1) Build from source  -- builds a signed release tag (~30 min, as the tn-build account)"
    echo "  2) Signed release     -- downloads a release binary and checks its signature"
    echo "  3) Docker             -- runs the network's release image, pinned by digest"
    echo "  4) I already have it  -- specify path to existing binary"
    echo ""

    local choice
    while true; do
        read -r -p "  Enter choice [1/2/3/4]: " choice
        case "$choice" in
            1) INSTALL_METHOD="source";   break ;;
            2) INSTALL_METHOD="release";  break ;;
            3) INSTALL_METHOD="docker";   break ;;
            4) INSTALL_METHOD="existing"; break ;;
            *) print_warn "Please enter 1, 2, 3, or 4." ;;
        esac
    done
    print_ok "Install method: ${INSTALL_METHOD}"
}

# tn_cargo_features_for NETWORK -- print the cargo feature flags a source build
# network-gated: the testnet build feature, for NETWORK=testnet only
# for NETWORK needs: "--features adiri" for testnet, nothing for mainnet (rc 0).
# rc 1 and no output for anything else, devnet and an empty value included, so
# a caller never falls into a default build.
tn_cargo_features_for() {
    case "${1:-}" in
        testnet) printf '%s\n' "--features adiri" ;;  # network-gated: testnet arm: the feature of a testnet build
        mainnet) return 0 ;;
        *) return 1 ;;
    esac
}

# tn_detect_network [META] -- print testnet or mainnet for this node.
# NETWORK in META (default: node_meta_path) decides when the key is present:
# testnet and mainnet print; any other value (devnet, empty, a typo) is rc 1; a
# key listed more than once (meta_get rc 2) is rc 1 with no fallback. Without
# the key, the chain id in <data-dir>/genesis/genesis.yaml decides: 731
# mainnet, 2017 testnet, anything else or no readable genesis rc 1. The data
# dir is META's DATA_DIR when that directory exists (honouring TN_ROOT_PREFIX),
# else tn_resolve_data_dir; no caller global is read. Reads files only, builds
# and runs nothing. A reason goes to stderr on rc 1.
tn_detect_network() {
    local meta="${1:-}" net rc dd id
    if [[ -z "$meta" ]]; then
        meta="$(node_meta_path 2>/dev/null)" || meta=""
    fi
    if [[ -n "$meta" ]]; then
        rc=0
        net="$(meta_get NETWORK "$meta")" || rc=$?
        case "$rc" in
            0)
                case "$net" in
                    testnet|mainnet) printf '%s\n' "$net"; return 0 ;;
                esac
                print_warn "tn_detect_network: NETWORK='${net}' in ${meta} is neither testnet nor mainnet" >&2
                return 1
                ;;
            1) ;;
            *) return 1 ;;
        esac
    fi
    dd=""
    if [[ -n "$meta" ]]; then
        dd="$(_tn_meta_data_dir "$meta")" || dd=""
    fi
    [[ -n "$dd" ]] || dd="$(tn_resolve_data_dir)"
    id="$(tn_genesis_chain_id "${dd}/genesis/genesis.yaml")" || id=""
    case "$id" in
        "$MAINNET_CHAIN_ID") printf 'mainnet\n'; return 0 ;;
        "$TESTNET_CHAIN_ID") printf 'testnet\n'; return 0 ;;
    esac
    print_warn "tn_detect_network: no NETWORK in .node-meta, and the chain id of ${dd}/genesis/genesis.yaml (${id:-unreadable}) is neither ${MAINNET_CHAIN_ID} nor ${TESTNET_CHAIN_ID}" >&2
    return 1
}

# -----------------------------------------------------------------------------
# CHAIN CONFIG FILES
# -----------------------------------------------------------------------------

# tn_sync_submodules <repo_dir> — pin submodules to the checked-out ref.
#
# `git checkout <tag>` + `git pull` move the superproject but NOT its
# submodules, so a source tree can sit on a ref whose submodule pointer was
# advanced while the working copy still holds the old submodule content. That
# network-gated: testnet release history; no endpoint
# is exactly what broke v0.12.0-adiri source updates: tn-contracts gained
# deployments/*.json that genesis.rs include_str!'s, and every node updated via
# update-node.sh (which never synced submodules) died in cargo with a missing-
# file error. `submodule sync` first, so URL changes in .gitmodules are honored
# before fetching; then `update --init --recursive --force` to pin content to
# the superproject's recorded shas. Submodules are fetched over https only
# (GIT_ALLOW_PROTOCOL), and afterwards every submodule must sit at the commit
# the superproject records (no +, - or U in `git submodule status`). Returns
# non-zero when the update fails (e.g. submodule remote unreachable) or a
# submodule is elsewhere; callers decide hard-fail vs warn. No-op (returns 0)
# when the directory is not a git checkout.
tn_sync_submodules() {
    local repo_dir="$1" st
    [[ -d "${repo_dir}/.git" ]] || return 0
    GIT_ALLOW_PROTOCOL=https git -C "$repo_dir" submodule sync --recursive >/dev/null 2>&1 || true
    GIT_ALLOW_PROTOCOL=https git -C "$repo_dir" submodule update --init --recursive --force || return 1
    st="$(git -C "$repo_dir" submodule status --recursive 2>/dev/null)" || return 1
    if grep -q '^[-+U]' <<< "$st"; then
        print_warn "A submodule of ${repo_dir} is not at the commit the checkout records." >&2
        return 1
    fi
    return 0
}

# _tn_chain_configs_consent DIR -- say why the chain configs need the
# telcoin-network repository and ask before cloning it into DIR. rc 0 agreed; 1
# declined (a warning says the files are asked for later).
_tn_chain_configs_consent() {
    echo ""
    print_info "The chain-config YAML files (genesis.yaml, committee.yaml, parameters.yaml)"
    print_info "are required to run a node. They live in the Telcoin Network GitHub repo."
    print_info "Repository: ${TN_REPO}"
    print_info "Clone destination: ${1:-}"
    echo ""
    if confirm "Clone the repository now to get the chain-config files?"; then
        return 0
    fi
    print_warn "Skipped. You will need to provide chain-config files manually in the next step."
    return 1
}

# _tn_chain_configs_clone_target DIR [progress-fn] -- rc 0 when DIR can be
# cloned into: it does not exist, or it is an empty directory (not a symlink).
# Anything else at DIR (a non-empty directory without a usable .git, a file, a
# symlink) is in the way: a warning says so and rc 1, so the operator is not
# asked to clone into it.
_tn_chain_configs_clone_target() {
    local dir="${1:-}" fn="${2:-}"
    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
        return 0
    fi
    if [[ -d "$dir" && ! -L "$dir" && -z "$(ls -A -- "$dir" 2>/dev/null)" ]]; then
        return 0
    fi
    _tn_guard_say warn "${dir} exists but is not a git checkout; move it aside first." "$fn"
    return 1
}

# _tn_chain_configs_clone DIR [TAG] [progress-fn] -- clone TN_REPO into DIR for
# the chain configs, after the operator agreed. With TAG: over https only, at
# TAG, without submodules (the chain configs are plain files of the
# superproject), through _tn_chain_configs_git. Without (devnet): the default
# branch with its submodules. rc 0 cloned, 2 the clone failed: the message and
# the command to clone by hand go to progress-fn as warnings when one is given
# (so a --json run shows them), else they are printed.
_tn_chain_configs_clone() {
    local dir="${1:-}" tag="${2:-}" fn="${3:-}" ok=0 manual
    print_step "Cloning repository..."
    if [[ -n "$tag" ]]; then
        _tn_chain_configs_git "" clone --quiet --branch "$tag" -- "$TN_REPO" "$dir" || ok=1
        manual="Manual clone: git clone --branch ${tag} ${TN_REPO} ${dir}"
    else
        git clone --recurse-submodules -- "$TN_REPO" "$dir" 9>&- || ok=1
        manual="Manual clone: git clone ${TN_REPO} ${dir}"
    fi
    if [[ $ok -eq 0 ]]; then
        print_ok "Repository cloned to: ${dir}"
        return 0
    fi
    if [[ -n "$fn" ]] && declare -F "$fn" >/dev/null 2>&1; then
        _tn_guard_say warn "Clone failed. Check your internet connection." "$fn"
        _tn_guard_say warn "$manual" "$fn"
    else
        print_error "Clone failed. Check your internet connection."
        print_info "$manual"
    fi
    return 2
}

# ensure_chain_configs_available [NETWORK] [progress-fn] -- make the chain
# configs setup copies available and compare them with the network's pins
# (tn_chain_configs_check) before anything is copied. TN_GENESIS_DIR, when set,
# is used as given: no git, no prompt. A network with a pinned tag (testnet;
# mainnet once it has one) gets the files at that tag into
# tn_chain_configs_dir NETWORK through tn_chain_configs_from_tag, which never
# moves the checkout: no git runs when they are already there; otherwise the
# telcoin-network checkout (TN_SOURCE_DIR under TN_ROOT_PREFIX; a git worktree
# counts, its .git a file) is read, and cloned at the tag first, with the
# operator's consent, when it is missing. Before that question, a destination
# that cannot be installed into (_tn_chain_configs_dest_ok) and a source path
# that is in the way (_tn_chain_configs_clone_target) are refused, so the
# operator is not asked to clone for nothing. Mainnet without a tag runs no git
# and checks the checkout's files as published (it refuses while the pins are
# empty). Devnet pulls the checkout (--ff-only) or clones it, and its files are
# used unchecked. NETWORK defaults to the NETWORK global; progress-fn receives
# the messages of the helpers. rc 0 ready (or skipped by the operator: setup
# asks for the files later); 1 refused: an unknown network, files that do not
# match their pins, a network without pins, a checkout that is a symlink,
# another account's or one git cannot read, a source path in the way, a
# destination that is a symlink; 2 failed: the clone, the fetch or the install
# did not work, or an entry in the destination is in the way.
ensure_chain_configs_available() {
    local net="${1:-${NETWORK:-}}" fn="${2:-}" source_dir="${TN_ROOT_PREFIX:-}${TN_SOURCE_DIR}" dir tag rc=0

    print_step "Ensuring chain-config files are available..."
    case "$net" in
        testnet|mainnet|devnet) ;;
        *)
            print_error "no chain configs for network '${net}' (expected testnet, mainnet or devnet)."
            return 1
            ;;
    esac

    tag="$(tn_chain_configs_tag "$net")"
    if [[ -n "${TN_GENESIS_DIR:-}" ]]; then
        dir="$TN_GENESIS_DIR"
    elif [[ -n "$tag" ]]; then
        dir="$(tn_chain_configs_dir "$net")"
        if [[ ! -e "${source_dir}/.git" ]] \
            && ! { tn_chain_configs_check "$dir" "$net" && tn_chain_config_extras_check "$dir" "$net"; } 2>/dev/null; then
            _tn_chain_configs_dest_ok "$dir" "$fn" || return $?
            _tn_chain_configs_clone_target "$source_dir" "$fn" || return 1
            _tn_chain_configs_consent "$source_dir" || return 0
            _tn_chain_configs_clone "$source_dir" "$tag" "$fn" || return 2
        fi
        tn_chain_configs_from_tag "$source_dir" "$net" "$fn" || return $?
        print_ok "Chain configs in ${dir} match the ${net} pins"
        return 0
    elif [[ "$net" == "devnet" ]]; then
        dir="${source_dir}/chain-configs/${net}"
        if [[ -e "${source_dir}/.git" ]]; then
            print_info "Repository already present -- pulling latest..."
            if git -C "$source_dir" pull --ff-only 2>/dev/null 9>&-; then
                print_ok "Repository up to date"
            else
                print_warn "Could not pull latest. Using existing files."
            fi
            # Warn-only: chain configs are plain files in the superproject, so a
            # submodule failure must not block them; it only matters for builds.
            tn_sync_submodules "$source_dir" || \
                print_warn "submodule sync reported an issue -- chain configs are unaffected"
        else
            _tn_chain_configs_clone_target "$source_dir" "$fn" || return 1
            _tn_chain_configs_consent "$source_dir" || return 0
            _tn_chain_configs_clone "$source_dir" "" "$fn" || return 2
        fi
    else
        dir="${source_dir}/chain-configs/${net}"
        [[ ! -e "${source_dir}/.git" ]] || \
            print_info "Repository present; ${net} chain configs are used as published (no pull)."
    fi

    tn_chain_configs_check "$dir" "$net" "$fn" || rc=$?
    if [[ $rc -ne 0 ]]; then
        print_error "The chain configs in ${dir} do not match the ${net} pins (see above); nothing was copied."
        return 1
    fi
    [[ "$net" == "devnet" ]] || print_ok "Chain configs in ${dir} match the ${net} pins"
    return 0
}

# -----------------------------------------------------------------------------
# SYSTEMD SERVICE
# -----------------------------------------------------------------------------

# tn_start_script_path METHOD -- print the root-owned start script the node unit
# runs for an install METHOD: /usr/local/libexec/telcoin/tn-start for source and
# release installs, /usr/local/libexec/telcoin/tn-start-docker for docker. rc 1
# and no output for any other method.
tn_start_script_path() {
    case "${1:-}" in
        source|release) printf '%s\n' "/usr/local/libexec/telcoin/tn-start" ;;
        docker)         printf '%s\n' "/usr/local/libexec/telcoin/tn-start-docker" ;;
        *) return 1 ;;
    esac
}

# Detect the internal/private IP of this machine.
# On cloud/data centre servers this is the VM's internal NIC address (e.g. 10.x.x.x)
# which is different from the public IP that peers connect to externally.
# On home/bare metal servers this is usually the LAN IP (e.g. 192.168.x.x).
detect_internal_ip() {
    local detected_ip
    detected_ip=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "")

    if [[ -z "$detected_ip" ]]; then
        # Fallback: try to get IP from the default route interface
        detected_ip=$(ip route get 1.1.1.1 2>/dev/null | awk '{print $7; exit}' || echo "")
    fi

    echo "$detected_ip"
}

# Ask the operator to confirm or enter the listener IP address.
# Sets the global variable: LISTENER_IP
select_ipv4_binding() {
    # Sets BIND_IP (for listening) and ADVERTISE_IP (for advertising to peers)
    # These may differ when behind NAT or on a cloud VM

    # Detect internal IP
    local internal_ip
    internal_ip=$(ip route get 8.8.8.8 2>/dev/null | grep -oE 'src [0-9.]+' | awk '{print $2}' || echo "")
    [[ -z "$internal_ip" ]] && internal_ip=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "")

    print_info "Detected internal IP: ${internal_ip:-unknown}"
    echo ""
    echo "  Is this server behind NAT or does it have a separate public/external IP?"
    echo "  (e.g. home router, cloud VM with external IP assigned separately)"
    echo ""
    echo "  1) Yes -- I am behind NAT or have a separate public IP"
    echo "  2) No  -- my public IP is directly on this machine"
    echo ""

    local nat_choice
    while true; do
        read -r -p "  Enter choice [1/2]: " nat_choice
        case "$nat_choice" in
            1|2) break ;;
            *) print_warn "Please enter 1 or 2." ;;
        esac
    done

    BIND_IP="$internal_ip"

    if [[ "$nat_choice" == "1" ]]; then
        # Behind NAT -- detect and ask for public IP
        local detected_public
        detected_public=$(curl -s --max-time 5 https://api.ipify.org 2>/dev/null || \
                         curl -s --max-time 5 https://ifconfig.me 2>/dev/null || \
                         echo "")
        echo ""
        if [[ -n "$detected_public" ]]; then
            print_info "Detected public IP: ${detected_public}"
            read -r -p "  Public IP to advertise to peers [${detected_public}]: " input
            ADVERTISE_IP="${input:-$detected_public}"
        else
            print_warn "Could not auto-detect public IP"
            read -r -p "  Enter your public IP address: " ADVERTISE_IP
        fi
        echo ""
        print_info "Node will listen on ${BIND_IP} and advertise ${ADVERTISE_IP} to peers"
        print_info "Ensure UDP ports are forwarded from your router/firewall to ${BIND_IP}"
    else
        ADVERTISE_IP="$internal_ip"
        print_info "Using ${ADVERTISE_IP} for both binding and advertising"
    fi

    LISTENER_IP="$ADVERTISE_IP"
}

select_listener_ip() {
    local detected_ip
    detected_ip=$(detect_internal_ip)

    echo ""
    print_info "The node needs to know which IP address to bind its P2P listener to."
    print_info "On cloud/data centre servers this is your VM internal IP (e.g. 10.x.x.x)."
    print_info "On home/bare metal servers this is your LAN IP (e.g. 192.168.x.x)."
    print_info "This is NOT the same as your public IP -- peers reach you via your"
    print_info "public IP, but the node listens on the internal/private interface."
    echo ""

    if [[ -n "$detected_ip" ]]; then
        print_info "Detected internal IP: ${detected_ip}"
        if confirm "Use this IP address for the listener?"; then
            LISTENER_IP="$detected_ip"
        else
            read -r -p "  Enter the correct internal IP address: " LISTENER_IP
        fi
    else
        print_warn "Could not auto-detect internal IP."
        read -r -p "  Enter your internal IP address: " LISTENER_IP
    fi

    print_ok "Listener IP: ${LISTENER_IP}"
}

# -----------------------------------------------------------------------------
# CORE-2: SERVICE USER, NODE ENV, START SCRIPT, UNIT
# -----------------------------------------------------------------------------
#
# One writer for each file that starts the node, shared by setup-node,
# update-node, edit-config and migrate-node-naming:
#   tn_write_node_env      <config dir>/node.env (listener addresses, root 0644)
#   tn_write_start_script  /usr/local/libexec/telcoin/tn-start[-docker] (root 0755)
#   tn_write_node_unit     /etc/systemd/system/<service>.service (root 0644)
# Each renders its text with a _tn_*_text function (pure: the fixture tests call
# it without root) and writes it through tn_write_root_file. Written paths honour
# TN_ROOT_PREFIX; the text always names the real paths. A global the caller leaves
# unset comes from .node-meta (_tn_gen_value), and a key set there twice refuses.
# The BLS passphrase is never in any of these files: the unit loads it as a
# systemd credential and the start script hands that file to the node on stdin
# (--bls-passphrase-source stdin), so it is never on a command line or in an
# environment. None of the writers reloads systemd or restarts the node.

# MemoryDenyWriteExecute= and SystemCallFilter= in the unit of a binary install:
# 1 (default) emits them with SystemCallErrorNumber=EPERM; audit emits them
# without it, so a denied call stops the node and the kernel audit log names the
# syscall (the soak setting); 0 leaves all of them out.
TN_UNIT_STRICT_SANDBOX="${TN_UNIT_STRICT_SANDBOX:-1}"

# _tn_gen_value NAME KEY [DEFAULT] -- print the global NAME when it is set and not
# empty, else KEY from .node-meta, else DEFAULT. rc 1 and nothing printed when
# KEY is set more than once in .node-meta.
_tn_gen_value() {
    local name="$1" key="$2" def="${3:-}" v="" rc=0
    v="${!name:-}"
    if [[ -z "$v" ]]; then
        v="$(meta_get "$key" 2>/dev/null)" || rc=$?
        if [[ $rc -eq 2 ]]; then
            print_warn "${key} is set more than once in .node-meta; remove the extra lines first" >&2
            return 1
        fi
    fi
    printf '%s\n' "${v:-$def}"
}

# _tn_gen_meta_first KEY NAME -- KEY from .node-meta when it is there, else the
# global NAME (may print an empty line). rc 1 when KEY is set more than once.
_tn_gen_meta_first() {
    local key="$1" name="$2" v="" rc=0
    v="$(meta_get "$key" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_warn "${key} is set more than once in .node-meta; remove the extra lines first" >&2
        return 1
    fi
    printf '%s\n' "${v:-${!name:-}}"
}

# _tn_safe_path PATH -- rc 0 for an absolute path made of letters, digits and
# . _ / + - with no empty, . or .. component (it lands unquoted in the unit and
# the start script).
_tn_safe_path() {
    local p="${1:-}" re='^/[A-Za-z0-9._/+-]+$'
    [[ "$p" =~ $re ]] || return 1
    case "${p}/" in
        *//*|*/./*|*/../*) return 1 ;;
    esac
    return 0
}

# _tn_launch_form METHOD -- binary for source, release, binary and existing
# installs, docker for docker; rc 1 otherwise.
_tn_launch_form() {
    case "${1:-}" in
        source|release|binary|existing) printf 'binary\n' ;;
        docker) printf 'docker\n' ;;
        *) return 1 ;;
    esac
}

# _tn_gen_settings METHOD -- resolve what the three renderers need into TN_G_*
# globals: FORM, SVC, USER, GROUP, DATA, LOGDIR, NODELOG, CONF, PASS (passphrase
# method), LOGT (journal|file), NET, CHAIN, SCRIPT (start script path). rc 1
# with a message on stderr when something is missing or unusable.
_tn_gen_settings() {
    local method="${1:-}" v
    TN_G_FORM="$(_tn_launch_form "$method")" || {
        print_warn "unknown install method '${method}' (expected source, release, binary, existing or docker)" >&2
        return 1
    }
    TN_G_SVC="${SERVICE_NAME:-}"
    if [[ -z "$TN_G_SVC" ]]; then
        TN_G_SVC="$(tn_resolve_service 2>/dev/null || true)"
    fi
    TN_G_SVC="${TN_G_SVC:-telcoin}"
    [[ "$TN_G_SVC" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || { print_warn "unusable service name '${TN_G_SVC}'" >&2; return 1; }
    # The account comes from .node-meta first: the library presets SERVICE_USER
    # and SERVICE_GROUP to telcoin, so a global says nothing about this host.
    TN_G_USER="$(_tn_gen_meta_first HOST_SERVICE_USER SERVICE_USER)" || return 1
    TN_G_GROUP="$(_tn_gen_meta_first HOST_SERVICE_GROUP SERVICE_GROUP)" || return 1
    TN_G_USER="${TN_G_USER:-telcoin}"
    TN_G_GROUP="${TN_G_GROUP:-$TN_G_USER}"
    case "$TN_G_USER:$TN_G_GROUP" in
        root:*|*:root) print_warn "the node never runs as root (service account ${TN_G_USER}:${TN_G_GROUP})" >&2; return 1 ;;
    esac
    [[ "$TN_G_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$TN_G_GROUP" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || {
        print_warn "unusable service account '${TN_G_USER}:${TN_G_GROUP}'" >&2; return 1; }
    TN_G_DATA="$(_tn_gen_value DATA_DIR DATA_DIR "$DEFAULT_DATA_DIR")" || return 1
    TN_G_LOGDIR="${LOG_DIR:-$DEFAULT_LOG_DIR}"
    TN_G_CONF="${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}"
    TN_G_NODELOG="$(_tn_gen_value NODE_LOG_DIR NODE_LOG_DIR "")" || return 1
    for v in "$TN_G_DATA" "$TN_G_LOGDIR" "$TN_G_CONF" ${TN_G_NODELOG:+"$TN_G_NODELOG"}; do
        _tn_safe_path "$v" || { print_warn "unusable path '${v}' (absolute; letters, digits and . _ / + - only)" >&2; return 1; }
    done
    # ProtectHome=yes hides these trees from the node.
    case "${TN_G_DATA}/" in
        /home/*|/root/*|/run/user/*) print_warn "the data dir ${TN_G_DATA} is under /home, /root or /run/user, which the node unit hides" >&2; return 1 ;;
    esac
    TN_G_PASS="$(_tn_gen_value PASSPHRASE_METHOD PASSPHRASE_METHOD stdin)" || return 1
    # loadcredential is the name older releases recorded for the stdin delivery.
    case "$TN_G_PASS" in
        stdin|credential) ;;
        loadcredential) TN_G_PASS=stdin ;;
        tpm) print_warn "the passphrase is sealed to the TPM, which these scripts no longer use; move it to an encrypted credential first: sudo ./edit-config.sh --migrate-credential" >&2; return 1 ;;
        *) print_warn "unknown passphrase method '${TN_G_PASS}' (expected credential or stdin)" >&2; return 1 ;;
    esac
    TN_G_NET="$(_tn_gen_value NETWORK NETWORK "")" || return 1
    TN_G_LOGT="$(_tn_gen_value LOG_TARGET LOG_TARGET "")" || return 1
    if [[ -z "$TN_G_LOGT" ]]; then
        TN_G_LOGT="file"
        [[ "$TN_G_NET" == "mainnet" ]] && TN_G_LOGT=journal
    fi
    case "$TN_G_LOGT" in
        journal|file) ;;
        *) print_warn "unknown log target '${TN_G_LOGT}' (expected journal or file)" >&2; return 1 ;;
    esac
    case "$TN_G_NET" in
        testnet) TN_G_CHAIN="$TESTNET_CHAIN_NAME" ;;
        mainnet) TN_G_CHAIN="$MAINNET_CHAIN_NAME" ;;
        devnet)  TN_G_CHAIN="$DEVNET_CHAIN_NAME" ;;
        *)       TN_G_CHAIN="${CHAIN_NAME:-node}" ;;
    esac
    if [[ "$TN_G_FORM" == "docker" ]]; then
        TN_G_SCRIPT="$(tn_start_script_path docker)"
    else
        TN_G_SCRIPT="$(tn_start_script_path source)"
    fi
    return 0
}

# _tn_node_args_ok ARGS -- rc 0 when ARGS, the words after `node` on the launch
# line, are plain words: flags (-v..., --name, --name=value) and values made of
# letters, digits and . _ , : / @ + = -, plus the one quoted form the scripts use
# for the bootstrap peers map: --bootstrap-peers "$(cat <config dir>/bootstrap-peers.yaml)"
# (CONFIG_DIR, default /etc/telcoin), accepted after that flag and for that file
# only. ARGS must hold --http and never --bls-passphrase-source (the start script
# sets it), --observer or --validator.
_tn_node_args_ok() {
    local args="${1:-}" w prev="" http=0 IFS=' '
    local re_cs='^[A-Za-z0-9._,:/@+= "$()-]*$' re_word='^[A-Za-z0-9._,:/@+=-]+$'
    local re_v='^-v+$' peers="${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}/bootstrap-peers.yaml"
    [[ "$args" =~ $re_cs ]] || return 1
    for w in $args; do
        if [[ "$prev" == '"$(cat' ]]; then
            [[ "$w" == "${peers})\"" ]] || return 1
            prev="$w"
            continue
        fi
        case "$w" in
            '"$(cat')
                [[ "$prev" == "--bootstrap-peers" ]] || return 1
                prev="$w"
                continue
                ;;
            --http) http=1 ;;
            --bls-passphrase-source|--bls-passphrase-source=*|--observer|--observer=*|--validator|--validator=*) return 1 ;;
        esac
        [[ "$w" =~ $re_word ]] || return 1
        if [[ "$w" == -* ]]; then
            [[ "$w" =~ $re_v ]] || _tn_launch_flag_ok "${w%%=*}" || return 1
        fi
        prev="$w"
    done
    [[ "$prev" != '"$(cat' && $http -eq 1 ]]
}

# _tn_docker_ids -- print uid:gid for the container's --user: the service
# account's ids (TN_DOCKER_IDS overrides, for fixture tests). rc 1 when either is
# missing or 0.
_tn_docker_ids() {
    local u g re='^[1-9][0-9]*:[1-9][0-9]*$' ids
    if [[ -n "${TN_DOCKER_IDS:-}" ]]; then
        ids="$TN_DOCKER_IDS"
    else
        u="$(id -u "$TN_G_USER" 2>/dev/null || true)"
        g="$(getent group "$TN_G_GROUP" 2>/dev/null | cut -d: -f3)"
        ids="${u}:${g}"
    fi
    [[ "$ids" =~ $re ]] || return 1
    printf '%s\n' "$ids"
}

# _tn_docker_memory -- the container memory cap for --memory: TN_DOCKER_MEMORY
# when it is set (1 to 9 digits with an optional unit b, k, m or g in either
# case, printed in lower case; at least 6m, docker's floor), else 90% of the
# host's RAM in MiB (MemTotal from TN_MEMINFO, a fixture override, default
# /proc/meminfo). rc 1 with a message for a TN_DOCKER_MEMORY docker cannot use.
# When the host's RAM cannot be read or is under 1 GiB it prints nothing (no
# cap is written) and warns on stderr.
_tn_docker_memory() {
    local kb v n u bytes
    if [[ -n "${TN_DOCKER_MEMORY:-}" ]]; then
        v="$(printf '%s' "$TN_DOCKER_MEMORY" | tr 'BKMG' 'bkmg')"
        if [[ ! "$v" =~ ^([1-9][0-9]{0,8})([bkmg]?)$ ]]; then
            print_warn "TN_DOCKER_MEMORY=${TN_DOCKER_MEMORY} is not a memory size such as 8g or 8192m (digits and one of b, k, m, g)" >&2
            return 1
        fi
        n="${BASH_REMATCH[1]}"
        u="${BASH_REMATCH[2]}"
        case "$u" in
            k) bytes=$(( n * 1024 )) ;;
            m) bytes=$(( n * 1048576 )) ;;
            g) bytes=$(( n * 1073741824 )) ;;
            *) bytes="$n" ;;
        esac
        if (( bytes < 6291456 )); then
            print_warn "TN_DOCKER_MEMORY=${TN_DOCKER_MEMORY} is below docker's 6m floor for --memory" >&2
            return 1
        fi
        printf '%s\n' "$v"
        return 0
    fi
    kb="$(awk '$1 == "MemTotal:" { print $2; exit }' "${TN_MEMINFO:-/proc/meminfo}" 2>/dev/null || true)"
    if [[ ! "$kb" =~ ^[0-9]{1,15}$ ]] || (( kb < 1048576 )); then
        print_warn "no container memory cap written: the host's memory is under 1 GiB or could not be read; set TN_DOCKER_MEMORY (such as 768m) to cap it" >&2
        return 0
    fi
    printf '%sm\n' "$(( kb * 9 / 10 / 1024 ))"
}

# _tn_docker_bin -- the absolute path of the docker client (/usr/bin/docker
# when it is not on PATH).
_tn_docker_bin() {
    local d
    d="$(command -v docker 2>/dev/null || true)"
    _tn_safe_path "$d" || d=/usr/bin/docker
    printf '%s\n' "$d"
}

# _tn_node_env_text PRIMARY WORKER [RPC_ADDR] -- node.env: the two listener
# multiaddrs (both required; validate_multiaddr) and the RPC bind address
# (default 127.0.0.1). rc 1 with a message on stderr otherwise.
_tn_node_env_text() {
    local p="${1:-}" w="${2:-}" a="${3:-127.0.0.1}"
    if [[ -z "$p" || -z "$w" ]]; then
        print_warn "node.env needs both listener addresses (primary and worker); one is empty" >&2
        return 1
    fi
    validate_multiaddr "$p" || { print_warn "not a listener multiaddr: ${p}" >&2; return 1; }
    validate_multiaddr "$w" || { print_warn "not a listener multiaddr: ${w}" >&2; return 1; }
    if ! { [[ "$a" == "0.0.0.0" || "$a" == "::" ]] || _tn_ipv4_strict "$a" || _tn_ipv6_strict "$a"; }; then
        print_warn "not an IP address for the RPC bind: ${a}" >&2
        return 1
    fi
    printf '%s\n' \
        "# Node listener addresses, read by the node start script. Written by the" \
        "# deployment scripts (tn_write_node_env); edit with edit-config.sh." \
        "PRIMARY_LISTENER_MULTIADDR=${p}" \
        "WORKER_LISTENER_MULTIADDR=${w}" \
        "TN_RPC_ADDR=${a}"
}

# tn_write_node_env PRIMARY WORKER [RPC_ADDR] -- write <config dir>/node.env root
# 0644 (CONFIG_DIR, default /etc/telcoin; TN_ROOT_PREFIX honoured). rc 0 written,
# 1 refused (nothing changed), 2 write failed.
tn_write_node_env() {
    local text conf
    text="$(_tn_node_env_text "${1:-}" "${2:-}" "${3:-}")" || return 1
    conf="${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}"
    _tn_safe_path "$conf" || return 1
    tn_write_root_file "${TN_ROOT_PREFIX:-}${conf}/node.env" 0644 <<< "$text"
}

# _tn_start_script_text METHOD RUNNER NODE_ARGS -- the start script for METHOD
# (see _tn_gen_settings for the globals it reads). RUNNER is the node binary
# (absolute path) or, for docker, the image, which must pass
# tn_docker_image_allowed. NODE_ARGS must pass _tn_node_args_ok. The script reads
# the three node.env keys (never sources the file), opens the credential as its
# stdin and execs the node with --bls-passphrase-source stdin; the docker form
# runs the container with -i and the hardening flags. Both passphrase methods
# (credential, stdin) hand the node the same $CREDENTIALS_DIRECTORY file.
_tn_start_script_text() {
    local method="${1:-}" runner="${2:-}" args="${3:-}" ids mem dbin envf
    _tn_gen_settings "$method" || return 1
    if ! _tn_node_args_ok "$args"; then
        print_warn "node arguments refused: they must be plain words with --http, and never --bls-passphrase-source, --observer or --validator" >&2
        return 1
    fi
    envf="${TN_G_CONF}/node.env"
    if [[ "$TN_G_FORM" == "docker" ]]; then
        if [[ "$runner" == -* ]] || ! tn_docker_image_allowed "$runner" "$TN_G_NET"; then
            print_warn "image refused: ${runner} (it must be this network's repository by digest or by a release tag)" >&2
            return 1
        fi
        ids="$(_tn_docker_ids)" || { print_warn "no uid:gid for ${TN_G_USER}:${TN_G_GROUP} (the account must exist and not be root)" >&2; return 1; }
        mem="$(_tn_docker_memory)" || return 1
        dbin="$(_tn_docker_bin)"
    else
        _tn_safe_path "$runner" || { print_warn "node binary path refused: ${runner}" >&2; return 1; }
    fi
    cat <<EOS
#!/bin/bash
# Telcoin Network node start script. Written by the deployment scripts
# (tn_write_start_script); a rewrite replaces any hand edit. The BLS passphrase
# reaches the node on stdin: it is never in this file, on a command line or in
# an environment.
set -euo pipefail
while IFS= read -r tn_line || [[ -n "\$tn_line" ]]; do
    case "\$tn_line" in
        PRIMARY_LISTENER_MULTIADDR=*|WORKER_LISTENER_MULTIADDR=*|TN_RPC_ADDR=*) export "\$tn_line" ;;
    esac
done < ${envf}
: "\${PRIMARY_LISTENER_MULTIADDR:?missing from ${envf}}"
: "\${WORKER_LISTENER_MULTIADDR:?missing from ${envf}}"
exec < "\${CREDENTIALS_DIRECTORY:?not set: start the node with systemctl}/bls-passphrase"
EOS
    if [[ "$TN_G_FORM" == "docker" ]]; then
        printf 'exec %s run -i --rm --name %s --user %s -e HOME=/home/nonroot -e PRIMARY_LISTENER_MULTIADDR -e WORKER_LISTENER_MULTIADDR --network=host --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:rw,noexec,nosuid,size=64m --pids-limit 4096 %s--ulimit nofile=65536:65536 --ulimit core=0 --log-driver json-file --log-opt max-size=50m --log-opt max-file=3 --stop-timeout 80 --pull=never -v %s:/home/nonroot %s telcoin node --bls-passphrase-source stdin %s\n' \
            "$dbin" "$TN_G_SVC" "$ids" "${mem:+--memory ${mem} }" "$TN_G_DATA" "$runner" "$args"
    else
        printf 'exec %s node --bls-passphrase-source stdin %s\n' "$runner" "$args"
    fi
}

# tn_write_start_script METHOD RUNNER NODE_ARGS -- write the start script
# (tn_start_script_path) root:root 0755 through tn_write_root_file, after the
# rendered text passes bash -n and the launch-file parser finds its node line
# (so the flag editors can work on it). A binary RUNNER must be a root-owned file
# in root-owned directories (_tn_root_binary_ok). Neither file holds a secret,
# so both forms are world-readable (the UI reads the launch line). rc 0 written,
# 1 refused (nothing changed), 2 write failed.
tn_write_start_script() {
    local method="${1:-}" runner="${2:-}" args="${3:-}" text dest
    # Settings in this shell too: the text is rendered in a subshell.
    _tn_gen_settings "$method" || return 1
    text="$(_tn_start_script_checked "$method" "$runner" "$args")" || return 1
    dest="${TN_ROOT_PREFIX:-}${TN_G_SCRIPT}"
    _tn_root_layout_dir "${dest%/*}" root 0755 || return $?
    tn_write_root_file "$dest" 0755 <<< "$text"
}

# _tn_start_script_checked METHOD RUNNER NODE_ARGS -- print the start script
# text after every check tn_write_start_script makes: a binary RUNNER must pass
# _tn_root_binary_ok, the text must pass bash -n and hold a node line the launch
# editors can read. rc 1 refused (reported on stderr), nothing printed.
_tn_start_script_checked() {
    local method="${1:-}" runner="${2:-}" args="${3:-}" text rc=0
    _tn_gen_settings "$method" || return 1
    text="$(_tn_start_script_text "$method" "$runner" "$args")" || return 1
    if [[ "$TN_G_FORM" == "binary" ]] && ! _tn_root_binary_ok "${TN_ROOT_PREFIX:-}${runner}"; then
        print_warn "refusing ${runner}: the node binary must be a root-owned file, not group- or other-writable, in root-owned directories" >&2
        return 1
    fi
    if ! printf '%s\n' "$text" | bash -n 2>/dev/null; then
        print_warn "the rendered start script does not parse; nothing written" >&2
        return 1
    fi
    printf '%s\n' "$text" | _tn_launch_awk target /dev/stdin "" "" "" "" 0 >/dev/null 2>&1 || rc=$?
    if [[ $rc -ne 10 ]]; then
        print_warn "the rendered start script has no node line the launch editors can read; nothing written" >&2
        return 1
    fi
    printf '%s\n' "$text"
}

# _tn_node_unit_text METHOD -- the systemd unit for METHOD (globals as in
# _tn_gen_settings). The binary form runs the start script as the service
# account inside the sandbox below; the docker form runs it as root (the docker
# client) and leaves the confinement to the container flags. The passphrase
# method picks the credential line: LoadCredential= of <config dir>/bls-passphrase
# (stdin), LoadCredentialEncrypted= of bls-passphrase.cred (credential). The log
# target picks journal or append: to the two
# pre-created files in the log dir (which the node never needs to write).
# With NODE_LOG_DIR set (observability's JSON logs) the binary form joins the
# log-reader group, which lets the node through the root:telcoin-log log dir
# into its setgid node log dir; UMask=0027 then leaves the files it writes
# there group-readable for the log shipper.
# On a start-limit hit (five failed starts in 60 s) or any other failed stop,
# OnFailure= starts telcoin-heartbeat.service, the private alerts add-on's
# runner, which pushes the node's state and the unit's Result to the operator's
# monitors at once. When the add-on is not enabled that unit does not exist;
# systemd logs one "Failed to enqueue OnFailure= job" line per failure and
# nothing else happens.
_tn_node_unit_text() {
    local method="${1:-}" cred="" out err rw dbin
    _tn_gen_settings "$method" || return 1
    case "$TN_G_PASS" in
        stdin) cred="LoadCredential=bls-passphrase:${TN_G_CONF}/bls-passphrase" ;;
        credential) cred="LoadCredentialEncrypted=bls-passphrase:${TN_G_CONF}/bls-passphrase.cred" ;;
    esac
    if [[ "$TN_G_LOGT" == "journal" ]]; then
        out="journal"
        err="journal"
    else
        out="append:${TN_G_LOGDIR}/${TN_G_SVC}.log"
        err="append:${TN_G_LOGDIR}/${TN_G_SVC}-error.log"
    fi
    if [[ "$TN_G_FORM" == "docker" ]]; then
        dbin="$(_tn_docker_bin)"
        cat <<EOU
[Unit]
Description=Telcoin Network Node (${TN_G_CHAIN}) [Docker]
After=network-online.target docker.service
Wants=network-online.target docker.service
StartLimitIntervalSec=60
StartLimitBurst=5
OnFailure=telcoin-heartbeat.service

[Service]
Type=simple
User=root
${cred:+${cred}
}EnvironmentFile=-${TN_G_CONF}/node.env
UnsetEnvironment=TN_BLS_PASSPHRASE
ExecStartPre=-${dbin} stop -t 80 ${TN_G_SVC}
ExecStartPre=-${dbin} rm -f ${TN_G_SVC}
ExecStart=${TN_G_SCRIPT}
ExecStop=${dbin} stop -t 80 ${TN_G_SVC}
TimeoutStopSec=100
Restart=on-failure
RestartSec=10
LimitCORE=0
StandardOutput=${out}
StandardError=${err}
SyslogIdentifier=${TN_G_SVC}
NoNewPrivileges=yes
PrivateTmp=yes
UMask=0077

[Install]
WantedBy=multi-user.target
EOU
        return 0
    fi
    rw="$TN_G_DATA${TN_G_NODELOG:+ ${TN_G_NODELOG}}"
    cat <<EOU
[Unit]
Description=Telcoin Network Node (${TN_G_CHAIN})
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=5
OnFailure=telcoin-heartbeat.service

[Service]
Type=simple
User=${TN_G_USER}
Group=${TN_G_GROUP}
${TN_G_NODELOG:+SupplementaryGroups=${TN_LOG_GROUP}
}${cred:+${cred}
}EnvironmentFile=-${TN_G_CONF}/node.env
UnsetEnvironment=TN_BLS_PASSPHRASE
Environment=HOME=${TN_G_DATA}
ExecStart=${TN_G_SCRIPT}
Restart=on-failure
RestartSec=10
TimeoutStopSec=120
LimitNOFILE=65536
LimitCORE=0
StandardOutput=${out}
StandardError=${err}
SyslogIdentifier=${TN_G_SVC}
ProtectSystem=strict
ReadWritePaths=${rw}
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
UMask=0027
NoNewPrivileges=yes
CapabilityBoundingSet=
AmbientCapabilities=
RestrictSUIDSGID=yes
LockPersonality=yes
RestrictRealtime=yes
RestrictNamespaces=yes
RemoveIPC=yes
KeyringMode=private
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
ProtectProc=invisible
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
SystemCallArchitectures=native
EOU
    case "${TN_UNIT_STRICT_SANDBOX:-1}" in
        0) ;;
        audit)
            printf '%s\n' "MemoryDenyWriteExecute=yes" "SystemCallFilter=@system-service" "SystemCallFilter=~@privileged"
            ;;
        *)
            printf '%s\n' "MemoryDenyWriteExecute=yes" "SystemCallFilter=@system-service" "SystemCallFilter=~@privileged" "SystemCallErrorNumber=EPERM"
            ;;
    esac
    printf '\n%s\n%s\n' "[Install]" "WantedBy=multi-user.target"
}

# tn_write_node_unit METHOD -- write /etc/systemd/system/<service>.service root
# 0644 (TN_ROOT_PREFIX honoured). Does not reload systemd. rc 0 written, 1
# refused (nothing changed), 2 write failed.
tn_write_node_unit() {
    local text
    _tn_gen_settings "${1:-}" || return 1
    text="$(_tn_node_unit_text "${1:-}")" || return 1
    tn_write_root_file "${TN_ROOT_PREFIX:-}/etc/systemd/system/${TN_G_SVC}.service" 0644 <<< "$text"
}

# _tn_launch_listener NAME FILE... -- the first NAME=<multiaddr> written in FILEs
# (an older start script exports the listeners, an older Docker script passes
# them with -e, an older unit sets them with Environment=). rc 1 when none passes
# validate_multiaddr.
_tn_launch_listener() {
    local name="$1" v
    shift
    v="$(grep -hoE -- "${name}=[\"']?[^\"'[:space:]\\\\]*" "$@" 2>/dev/null | head -n 1)"
    v="${v#*=}"
    v="${v#[\"\']}"
    validate_multiaddr "$v" || return 1
    printf '%s\n' "$v"
}

# _tn_passfile_trim_safe FILE -- rc 0 when FILE (a stored passphrase, read by
# root) is a regular file of one line that does not end in whitespace before its
# newline, so the node's stdin source reads the same value. The value is never
# printed or held in a shell variable.
_tn_passfile_trim_safe() {
    local f="${1:-}"
    [[ -f "$f" && ! -L "$f" ]] || return 1
    LC_ALL=C awk 'NR > 1 { bad = 1 } { last = $0 } END { if (NR != 1 || bad || last == "" || last ~ /[[:space:]]$/) exit 1 }' "$f" 2>/dev/null
}

# tn_rerender_node_launch [RUNNER] [progress-fn] -- rewrite the installed node's
# start script and unit in the current form (tn_write_start_script,
# tn_write_node_unit), keeping the node arguments of its launch line, and write
# node.env from the listener addresses the old files carry when node.env is
# missing. RUNNER replaces the binary or image the script runs (empty: keep it).
# The caller holds the update lock, owns any backup, and reloads systemd and
# restarts. rc 0 rewritten, 1 refused with nothing changed (an old unit with the
# node command inline, `docker run ...` or `<binary> node ...`, or a passphrase
# written in the unit: those move with tn_migrate_embedded_passphrase /
# tn_migrate_credential, which set _TN_RERENDER_LEGACY=1 to rewrite them here,
# node.env coming from the unit's Environment= or -e listener lines; arguments
# or listeners that cannot be read, where legacy mode prints the steps to move the
# unit by hand), 2 a write failed (files written before it stay; each one is
# complete). In that legacy mode --observer and --validator are dropped from the
# arguments.
tn_rerender_node_launch() {
    local runner="${1:-}" fn="${2:-}" line svc method file cur kind args unit envf p w rc=0 legacy="${_TN_RERENDER_LEGACY:-0}"
    local conv_tag="" converted=0 net
    line="$(tn_node_launch_target)" || return 1
    read -r svc method file <<< "$line"
    unit="/etc/systemd/system/${svc}.service"
    if [[ "$legacy" != "1" ]] && _tn_launch_is_unit "$file"; then
        _tn_guard_say warn "${svc}: the node command is inline in ${file}; that unit moves with sudo ./edit-config.sh --migrate-credential, not here." "$fn"
        return 1
    fi
    if [[ "$legacy" != "1" ]] && tn_has_embedded_passphrase "${TN_ROOT_PREFIX:-}${unit}"; then
        _tn_guard_say warn "${svc}: a passphrase is written in the unit; it moves with sudo ./edit-config.sh --migrate-credential, not here." "$fn"
        return 1
    fi
    cur="$(_tn_launch_awk runner "$file" 2>/dev/null)" || rc=$?
    [[ $rc -eq 10 ]] && { rc=0; args="$(_tn_launch_awk args "$file" 2>/dev/null)" || rc=$?; }
    if [[ $rc -ne 10 ]]; then
        if [[ "$legacy" == "1" ]] && _tn_launch_is_unit "$file"; then
            _tn_guard_say warn "${svc}: the node command in ${file} cannot be read (one ExecStart= line of the form <binary> node ... --http, or docker run ... node ... --http, with no shell operators, is needed). Move it by hand: edit ${file} to that form, run sudo systemctl daemon-reload, then run sudo ./edit-config.sh --migrate-credential again. Nothing was changed." "$fn"
        else
            _tn_guard_say warn "${svc}: no node command to read in ${file}." "$fn"
        fi
        return 1
    fi
    args="$(printf '%s\n' "$args" | TN_RR_LEGACY="$legacy" awk '{ out = ""
        for (i = 1; i <= NF; i++) {
            if ($i == "--bls-passphrase-source") { i++; continue }
            if (index($i, "--bls-passphrase-source=") == 1) continue
            if (ENVIRON["TN_RR_LEGACY"] == "1" && ($i ~ /^--(observer|validator)(=.*)?$/)) continue
            out = out (out == "" ? "" : " ") $i
        }
        print out }')"
    kind="${cur%% *}"
    [[ -n "$runner" ]] || runner="${cur#* }"
    # Images run by digest: an older start script that names a tag keeps the
    # image Docker already holds under that tag, by its digest (recorded in
    # .node-meta below, with the tag when it is a release tag).
    if [[ "$kind" == "docker" && "$runner" != *@sha256:* ]]; then
        [[ "${runner##*/}" != *:* ]] || conv_tag="${runner##*:}"
        if ! runner="$(tn_docker_local_digest "$runner")"; then
            _tn_guard_say warn "${svc}: ${file} runs the image by tag and Docker holds no digest for it; pull a release by digest with update-node.sh first." "$fn"
            return 1
        fi
        converted=1
    fi
    if [[ "$kind" == "docker" ]]; then
        method="docker"
    else
        case "$method" in
            source|release|existing|binary) ;;
            *) method="source" ;;
        esac
    fi
    envf="${TN_ROOT_PREFIX:-}${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}/node.env"
    if [[ ! -f "$envf" ]]; then
        p="$(_tn_launch_listener PRIMARY_LISTENER_MULTIADDR "$file" "${TN_ROOT_PREFIX:-}${unit}")" || p=""
        w="$(_tn_launch_listener WORKER_LISTENER_MULTIADDR "$file" "${TN_ROOT_PREFIX:-}${unit}")" || w=""
        if [[ -z "$p" || -z "$w" ]]; then
            _tn_guard_say warn "${svc}: the listener addresses are not in ${file} or the unit; set them with edit-config.sh first." "$fn"
            return 1
        fi
    fi
    _tn_gen_settings "$method" || return 1
    # The stdin source trims trailing whitespace, which the old environment delivery
    # kept: a passphrase ending in whitespace stays on the old delivery until it is
    # rotated. (_tn_gen_settings refuses a TPM install: it moves with the
    # credential migration.)
    case "$TN_G_PASS" in
        stdin)
            if ! _tn_passfile_trim_safe "${TN_ROOT_PREFIX:-}${TN_G_CONF}/bls-passphrase"; then
                _tn_guard_say warn "${svc}: the stored passphrase is missing, has more than one line, or ends in whitespace, which the stdin delivery would cut; the old delivery stays until the passphrase is changed with edit-config.sh." "$fn"
                return 1
            fi
            ;;
    esac
    _tn_node_args_ok "$args" || { _tn_guard_say warn "${svc}: the node arguments in ${file} are not plain words; not rewritten." "$fn"; return 1; }
    # The three texts render and pass their checks (the runner or image included)
    # before the first write, so a refusal (rc 1) changes nothing.
    if [[ ! -f "$envf" ]]; then
        _tn_node_env_text "$p" "$w" >/dev/null || return 1
    fi
    _tn_start_script_checked "$method" "$runner" "$args" >/dev/null || return 1
    _tn_node_unit_text "$method" >/dev/null || return 1
    # Now the writes, node.env first.
    if [[ ! -f "$envf" ]]; then
        tn_write_node_env "$p" "$w" || return $?
    fi
    tn_write_start_script "$method" "$runner" "$args" || return $?
    tn_write_node_unit "$method" || return $?
    _tn_guard_say log "${svc}: start script and unit rewritten in the current form." "$fn"
    if [[ $converted -eq 1 ]]; then
        meta_set DOCKER_IMAGE "$runner" >/dev/null 2>&1 || true
        meta_set DOCKER_IMAGE_DIGEST "${runner##*@}" >/dev/null 2>&1 || true
        net="$(tn_detect_network 2>/dev/null)" || net=""
        if [[ -n "$conv_tag" && -n "$net" ]] && tn_release_tag_ok "$net" "$conv_tag"; then
            meta_set RELEASE_TAG "$conv_tag" >/dev/null 2>&1 || true
        fi
    fi
    return 0
}

# tn_install_journald_dropin -- cap the journal for a node that logs to it:
# /etc/systemd/journald.conf.d/50-telcoin.conf root 0644 (SystemMaxUse=4G,
# SystemKeepFree=2G). An existing file is kept. The caller restarts journald
# (systemctl restart systemd-journald) if it wants the cap now. rc as
# tn_write_root_file.
tn_install_journald_dropin() {
    local dir="${TN_ROOT_PREFIX:-}/etc/systemd/journald.conf.d"
    [[ -f "${dir}/50-telcoin.conf" ]] && return 0
    _tn_root_layout_dir "$dir" root 0755 || return $?
    tn_write_root_file "${dir}/50-telcoin.conf" 0644 <<'EOF'
# Written by the Telcoin Network deployment scripts.
[Journal]
SystemMaxUse=4G
SystemKeepFree=2G
EOF
}

# tn_service_user_ok USER [GROUP] -- rc 0 when USER (and GROUP, when given) may
# run the node: a name matching ^[a-z_][a-z0-9_-]{0,31}$, never root or
# telcoin-ui (a GROUP also never sudo, adm, docker or wheel); an existing USER
# must have a UID from 1 to 999 and belong to none of sudo, adm, docker, wheel;
# an existing GROUP must not be GID 0. A USER that does not exist yet passes
# (setup creates it as a system account). rc 1 with the reason on stderr.
# One exception to the UID range: setup used to create the account of a Docker
# install with UID 1101, so an existing USER with UID 1101 passes when it has no
# login shell (false or nologin) and, like any other, no admin group; re-running
# setup on such a host keeps working.
tn_service_user_ok() {
    local u="${1:-}" g="${2:-}" re='^[a-z_][a-z0-9_-]{0,31}$' uid gid grp sh IFS=' '
    if [[ ! "$u" =~ $re ]]; then
        print_warn "service user '${u}' is not a plain lowercase account name" >&2; return 1
    fi
    case "$u" in
        root|telcoin-ui) print_warn "the node never runs as ${u}" >&2; return 1 ;;
    esac
    if [[ -n "$g" ]]; then
        if [[ ! "$g" =~ $re ]]; then
            print_warn "service group '${g}' is not a plain lowercase group name" >&2; return 1
        fi
        case "$g" in
            root|telcoin-ui|sudo|adm|docker|wheel) print_warn "the node's group cannot be ${g}" >&2; return 1 ;;
        esac
        gid="$(getent group "$g" 2>/dev/null | cut -d: -f3)"
        if [[ "$gid" == "0" ]]; then
            print_warn "service group ${g} has GID 0" >&2; return 1
        fi
    fi
    uid="$(id -u "$u" 2>/dev/null)" || return 0
    if [[ "$uid" == "1101" ]]; then
        sh="$(getent passwd "$u" 2>/dev/null | cut -d: -f7)"
        case "$sh" in
            /bin/false|/usr/bin/false|/sbin/nologin|/usr/sbin/nologin|/bin/nologin|/usr/bin/nologin) ;;
            *) print_warn "service user ${u} (UID 1101) has a login shell (${sh:-unknown}); pick another name" >&2; return 1 ;;
        esac
    elif [[ ! "$uid" =~ ^[0-9]+$ ]] || (( uid < 1 || uid > 999 )); then
        print_warn "service user ${u} is not a system account (UID ${uid}); pick another name" >&2; return 1
    fi
    for grp in $(id -nG "$u" 2>/dev/null); do
        case "$grp" in
            sudo|adm|docker|wheel) print_warn "service user ${u} belongs to ${grp}; pick an account without admin groups" >&2; return 1 ;;
        esac
    done
    return 0
}

# tn_docker_image_allowed IMAGE [NETWORK] -- rc 0 when IMAGE is an image of
# NETWORK by digest, <repo>@sha256:<64 hex>, with <repo> one NETWORK's images may
# come from (tn_docker_repo_ok: TN_TESTNET_IMAGE_REPOS on testnet,
# TN_DEVNET_IMAGE_REPOS on devnet, the mainnet repository on mainnet). A tag that
# passes tn_release_tag_ok is accepted only with TN_DOCKER_REQUIRE_DIGEST=0 (the
# default, 1, refuses tags). NETWORK defaults to the NETWORK global, then this
# host's network (_tn_guard_network: tn_detect_network, or NETWORK=devnet in
# .node-meta). Refuses a leading -, any whitespace, other repositories and
# networks without one. Prints nothing.
tn_docker_image_allowed() {
    local img="${1:-}" net="${2:-}" repo rest
    [[ -n "$img" && "$img" != -* ]] || return 1
    [[ ! "$img" =~ [[:space:]] ]] || return 1
    [[ -n "$net" ]] || net="${NETWORK:-}"
    [[ -n "$net" ]] || net="$(_tn_guard_network)"
    [[ -n "$net" ]] || return 1
    case "$img" in
        *@sha256:*)
            repo="${img%%@*}"
            rest="${img#*@sha256:}"
            [[ "$rest" =~ ^[0-9a-f]{64}$ ]] || return 1
            ;;
        */*:*)
            [[ "${TN_DOCKER_REQUIRE_DIGEST:-1}" == "0" ]] || return 1
            repo="${img%:*}"
            rest="${img##*:}"
            [[ "$repo" != *@* ]] || return 1
            tn_release_tag_ok "$net" "$rest" || return 1
            ;;
        *) return 1 ;;
    esac
    tn_docker_repo_ok "$net" "$repo"
}

# _tn_guard_say KIND MESSAGE [progress-fn] -- hand MESSAGE to progress-fn, or
# print it on stderr.
_tn_guard_say() {
    if [[ -n "${3:-}" ]] && declare -F "$3" >/dev/null 2>&1; then
        "$3" "$1" "$2" || true
    else
        printf '%s\n' "$2" >&2
    fi
}

# _tn_guard_network -- testnet, mainnet or devnet for this host (tn_detect_network,
# or NETWORK=devnet in .node-meta); an empty line when not known.
_tn_guard_network() {
    local net=""
    net="$(tn_detect_network 2>/dev/null)" || net=""
    if [[ -z "$net" && "$(meta_get NETWORK 2>/dev/null || true)" == "devnet" ]]; then
        net="devnet"
    fi
    printf '%s\n' "$net"
}

# _tn_commit_authors JSON -- from a tn_latestConsensusHeader answer print
# "<distinct authors> <commit timestamp> <epoch|->". rc 1 when the answer has no
# commit timestamp or no author.
_tn_commit_authors() {
    local json="$1" rest a list="" n ts ep="-"
    local a_re='"author"[[:space:]]*:[[:space:]]*"([1-9A-HJ-NP-Za-km-z]{1,128})"'
    local ts_re='"commit_timestamp"[[:space:]]*:[[:space:]]*([0-9]{1,15})'
    local ep_re='"epoch"[[:space:]]*:[[:space:]]*([0-9]{1,10})'
    [[ "$json" =~ $ts_re ]] || return 1
    ts="${BASH_REMATCH[1]}"
    [[ "$json" =~ $ep_re ]] && ep="${BASH_REMATCH[1]}"
    rest="$json"
    while [[ "$rest" =~ $a_re ]]; do
        a="${BASH_REMATCH[1]}"
        list="${list}${a}"$'\n'
        rest="${rest#*"${BASH_REMATCH[0]}"}"
    done
    n="$(printf '%s' "$list" | sort -u | grep -c . || true)"
    [[ "$n" =~ ^[0-9]+$ ]] && (( n > 0 )) || return 1
    printf '%s %s %s\n' "$n" "$((10#$ts))" "$ep"
}

# _tn_commit_has_author JSON ID -- rc 0 when the tn_latestConsensusHeader answer
# JSON names ID as the author of a header; rc 1 when it does not; rc 2 when ID is
# not a base58 id (JSON is then not searched). The closing quote in the pattern
# keeps ID from matching the start of a longer author.
_tn_commit_has_author() {
    local json="${1:-}" id="${2:-}" re
    [[ "$id" =~ ^[1-9A-HJ-NP-Za-km-z]{1,128}$ ]] || return 2
    # Base58 has no regex metacharacters, so the id goes into the pattern as is.
    re='"author"[[:space:]]*:[[:space:]]*"'"${id}"'"'
    [[ "$json" =~ $re ]] || return 1
    return 0
}

# _tn_rpc_chain_is URL ID -- rc 0 when URL answers eth_chainId with chain ID
# (decimal). A public RPC is used for the committee, the commit or the stake
# only after this: before a launch it may serve another network.
_tn_rpc_chain_is() {
    local out hex
    out="$(tn_rpc_call "$1" eth_chainId '[]' 5 2>/dev/null)" || return 1
    hex="$(tn_json_field "$out" result 2>/dev/null)" || return 1
    [[ "$hex" =~ ^0x[0-9a-fA-F]{1,15}$ ]] || return 1
    [[ "$((16#${hex#0x}))" == "${2:-}" ]]
}

# _tn_guard_unreadable WHY MODE [progress-fn] -- the committee could not be
# counted. rc 0 (a warning) on testnet and devnet and on a mainnet node whose
# VALIDATOR_ADDRESS the registry reports as not staked; rc 2 on a staked or
# voting mainnet node, when the network or the stake is unknown, or when no
# VALIDATOR_ADDRESS is recorded to ask about. TN_ALLOW_QUORUM_RISK=1 turns rc 2
# into a warning.
_tn_guard_unreadable() {
    local why="$1" mode="$2" fn="${3:-}" net="" addr="" pub="" rc=0 st=0 hint=""
    net="$(_tn_guard_network)"
    case "$net" in
        testnet|devnet)
            _tn_guard_say warn "could not count the committee members that are down (${why}); going ahead on ${net}." "$fn"
            return 0
            ;;
        mainnet) pub="$MAINNET_RPC_URL" ;;
        *) net="" ;;
    esac
    if [[ "$net" == "mainnet" && "$mode" != "CvvActive" ]]; then
        addr="$(meta_get VALIDATOR_ADDRESS 2>/dev/null)" || rc=$?
        if [[ $rc -eq 0 && -n "$addr" && -n "$pub" ]] && ! _tn_rpc_chain_is "$pub" "$MAINNET_CHAIN_ID"; then
            st=2
            hint="; ${pub} does not answer with chain ${MAINNET_CHAIN_ID}, so the stake was not read there"
        elif [[ $rc -eq 0 && -n "$addr" && -n "$pub" ]]; then
            node_is_staked_validator "$addr" "$pub" >/dev/null 2>&1 || st=$?
        else
            st=2
            [[ -n "$addr" ]] || hint="; no VALIDATOR_ADDRESS in .node-meta to check the stake"
        fi
        if [[ $st -eq 1 ]]; then
            _tn_guard_say warn "could not count the committee members that are down (${why}); this node is not staked, going ahead." "$fn"
            return 0
        fi
    fi
    if [[ "${TN_ALLOW_QUORUM_RISK:-0}" == "1" ]]; then
        _tn_guard_say warn "could not count the committee members that are down (${why}); going ahead because the quorum-risk override is set." "$fn"
        return 0
    fi
    _tn_guard_say warn "could not count the committee members that are down (${why}${hint}). Stopping a ${net:-node of an unknown network} committee member blind is refused; once the fleet coordinator confirms the other members are up, run again with --allow-quorum-risk." "$fn"
    return 2
}

# _tn_guard_src_ok SRC -- for tn_committee_down_guard (its locals url, pub, want,
# pub_state and pub_note, by dynamic scope): rc 0 for the node's own URL, and for
# the public RPC once it has answered eth_chainId with the network's chain id
# (asked once); otherwise rc 1 and pub_note says why.
_tn_guard_src_ok() {
    [[ "$1" == "$pub" && "$1" != "$url" ]] || return 0
    if [[ -z "$pub_state" ]]; then
        pub_state=bad
        if [[ -n "$want" ]] && _tn_rpc_chain_is "$pub" "$want"; then
            pub_state=ok
        else
            pub_note="; ${pub} does not answer with chain ${want:-of this network}"
        fi
    fi
    [[ "$pub_state" == ok ]]
}

# tn_committee_down_guard [URL] [progress-fn] -- may this node stop now without
# putting the committee at risk? Reads the node's mode (tn_node_mode), the
# current committee (tn_epoch_info) and the authors of the latest consensus
# commit (tn_latestConsensusHeader) from URL (default tn_local_rpc_url); the
# committee and the commit come from the network's public RPC when URL cannot
# give them, and only after that RPC answers eth_chainId with the network's chain
# id (otherwise the count cannot be made). n is the committee size, f = floor((n-1)/3), and down counts the
# members that authored no header in that commit (an estimate until the node
# reports peer liveness: a slow member counts as down). This node adds one to
# down when it stops (down + self). When its own mode cannot be read it is still
# counted as voting, unless tn_info on its own URL (never the public RPC) gives
# an authority id that authored nothing in the counted commit: then it is
# already among the down and adds none. Each call is bounded: 10 s for the mode,
# 5 s for the committee and the commit (per source), 3 s for tn_info. rc 0 when
# the node is readable and not CvvActive, or when down + self < f + 1; rc 1 when
# stopping it would leave f + 1 members down; rc 2 when the count cannot be
# made (no committee, no commit, a commit more than 120 s old or from another
# epoch) on a mainnet node not known to be unstaked or an unknown network
# (testnet, devnet and a mainnet node the registry reports unstaked warn and
# get rc 0; see _tn_guard_unreadable). TN_ALLOW_QUORUM_RISK=1 turns rc 1 and rc 2
# into a warning and rc 0 (coordinated restarts). Never sleeps; messages go to
# progress-fn (`fn log|warn MSG`) or stderr.
tn_committee_down_guard() {
    local url="${1:-}" fn="${2:-}" mode="" rc=0 net pub="" src info committee n hdr counted live ts ep age f down now self=1 note=""
    local want="" pub_state="" pub_note="" aid="" hrc=0
    [[ -n "$url" ]] || url="$(tn_local_rpc_url 2>/dev/null || true)"
    mode="$(tn_node_mode "$url" 2>/dev/null)" || mode=""
    case "$mode" in
        CvvInactive|Observer)
            _tn_guard_say log "this node is ${mode}: stopping it does not change the committee's quorum." "$fn"
            return 0
            ;;
        CvvActive) ;;
        *) mode="" ;;
    esac
    net="$(_tn_guard_network)"
    case "$net" in
        mainnet) pub="$MAINNET_RPC_URL"; want="$MAINNET_CHAIN_ID" ;;
        testnet) pub="$TESTNET_RPC_URL"; want="$TESTNET_CHAIN_ID" ;;
        devnet)  pub="$DEVNET_RPC_URL"; want="$DEVNET_CHAIN_ID" ;;
    esac
    info=""
    for src in "$url" "$pub"; do
        [[ -n "$src" ]] || continue
        _tn_guard_src_ok "$src" || continue
        info="$(tn_epoch_info "$src" "" 5 2>/dev/null)" && break
        info=""
    done
    committee="$(printf '%s' "$info" | awk '{print $5}')"
    if [[ -z "$info" || -z "$committee" || "$committee" == "-" ]]; then
        _tn_guard_unreadable "the committee could not be read${pub_note}" "$mode" "$fn" || return $?
        return 0
    fi
    n="$(printf '%s\n' "$committee" | tr ',' '\n' | grep -c .)"
    counted=""
    for src in "$url" "$pub"; do
        [[ -n "$src" ]] || continue
        _tn_guard_src_ok "$src" || continue
        hdr="$(tn_rpc_call "$src" tn_latestConsensusHeader '[]' 5 2>/dev/null)" || continue
        counted="$(_tn_commit_authors "$hdr")" && break
        counted=""
    done
    if [[ -z "$counted" ]]; then
        _tn_guard_unreadable "the latest consensus commit could not be read${pub_note}" "$mode" "$fn" || return $?
        return 0
    fi
    read -r live ts ep <<< "$counted"
    now="$(_tn_now)"
    age=$(( now - ts ))
    if (( age > 120 )); then
        _tn_guard_unreadable "the latest consensus commit is ${age} s old" "$mode" "$fn" || return $?
        return 0
    fi
    if [[ "$ep" != "-" && "$ep" != "${info%% *}" ]]; then
        _tn_guard_unreadable "the latest commit is from epoch ${ep}, the committee from epoch ${info%% *}" "$mode" "$fn" || return $?
        return 0
    fi
    (( live <= n )) || live="$n"
    f=$(( (n - 1) / 3 ))
    down=$(( n - live ))
    if [[ -z "$mode" ]]; then
        # The mode was not read, which does not show that the node stopped
        # voting: it stays counted (self=1) unless tn_info on its own URL gives an
        # id that authored nothing in the commit counted above (hdr is that answer).
        note=" (this node did not report its mode: counted as still voting)"
        aid="$(tn_node_authority_id "$url" 3 2>/dev/null)" || aid=""
        if [[ -n "$aid" ]]; then
            hrc=0
            _tn_commit_has_author "$hdr" "$aid" || hrc=$?
            if [[ "$hrc" -eq 0 ]]; then
                note=" (this node did not report its mode but authored in the latest commit: still voting)"
            elif [[ "$hrc" -eq 1 ]]; then
                self=0
                note=" (this node did not report its mode and authored nothing in the latest commit: counted among them)"
            fi
        fi
    fi
    if (( down + self < f + 1 )); then
        _tn_guard_say log "committee of ${n}: ${down} member(s) down${note}; stopping this node leaves $((down + self)), below the $((f + 1)) that halts consensus." "$fn"
        return 0
    fi
    if [[ "${TN_ALLOW_QUORUM_RISK:-0}" == "1" ]]; then
        _tn_guard_say warn "committee of ${n}: ${down} member(s) down${note}; stopping this node makes $((down + self)) of the $((f + 1)) that halt consensus. Going ahead because the quorum-risk override is set." "$fn"
        return 0
    fi
    _tn_guard_say warn "committee of ${n}: ${down} member(s) down${note}; stopping this node makes $((down + self)) of the $((f + 1)) that halt consensus. Refused: wait until the others are back, or, for a coordinated restart, run again with --allow-quorum-risk." "$fn"
    return 1
}

# =============================================================================
# JSON-RPC, EPOCH AND RESTART-WINDOW HELPERS
# =============================================================================
#
# Contract shared by the RPC helpers below: rc 0 puts the value on stdout. Any
# other rc puts ONE line "<kind> <detail>" on stdout, where kind is
#   transport   curl could not finish the request: dns, connect, timeout, tls, ...
#   http        the server answered with a non-2xx status, e.g. "http 429"
#   rpc-error   a JSON-RPC error object: "rpc-error <code> <message>"
#   malformed   the answer (or an argument) is not the expected shape
# Capture with: out="$(fn ...)" || rc=$?
# They print nothing else and never call exit. Numbers that can exceed 64 bits
# (wei amounts) are kept as strings; see tn_hex_to_dec and tn_wei_to_tel.

# _tn_uint <value> — print a non-negative integer given in decimal or 0x-hex as
# plain decimal. Only values bash arithmetic can hold are accepted (up to 18
# decimal digits or 15 hex digits); rc 1 for anything else.
_tn_uint() {
    local v="${1:-}"
    if [[ "$v" =~ ^[0-9]{1,18}$ ]]; then
        printf '%s\n' "$(( 10#$v ))"
        return 0
    fi
    if [[ "$v" =~ ^0[xX][0-9A-Fa-f]{1,15}$ ]]; then
        printf '%s\n' "$(( 16#${v:2} ))"
        return 0
    fi
    return 1
}

# _tn_now — the current Unix time in seconds, or 0 when date fails. A function so
# tests can replace the clock.
_tn_now() {
    local t
    t="$(date +%s 2>/dev/null || true)"
    [[ "$t" =~ ^[0-9]+$ ]] || t=0
    printf '%s\n' "$t"
}

# _tn_curl_reason <curl-exit-code> — a one-word transport failure reason.
_tn_curl_reason() {
    case "${1:-}" in
        3)    printf 'bad-url' ;;
        5|6)  printf 'dns' ;;
        7)    printf 'connect' ;;
        28)   printf 'timeout' ;;
        35|51|53|54|58|59|60|64|66|77|80|82|83|90|91) printf 'tls' ;;
        52)   printf 'empty-reply' ;;
        55|56) printf 'connection-reset' ;;
        127)  printf 'curl-missing' ;;
        *)    printf 'curl-exit-%s' "${1:-unknown}" ;;
    esac
}

# tn_rpc_call <url> <method> [params-json] [max-time] — one JSON-RPC POST.
# params-json defaults to [] and is inserted verbatim; max-time (seconds, default
# 10) bounds the whole request. rc 0 prints the response body on one line. On
# failure (rc 1) the checks run in this order: transport, HTTP status not 2xx,
# an "error" object (rpc-error <code> <message>), no "result" key (malformed).
# A "result" of null counts as present; callers check the fields they need.
tn_rpc_call() {
    local url="${1:-}" method="${2:-}" params="${3:-[]}" max_time="${4:-10}"
    local body raw rc code resp nl err_re code_re msg_re res_re rest ecode emsg
    nl=$'\n'
    if [[ ! "$max_time" =~ ^[0-9]{1,3}$ ]] || (( 10#$max_time == 0 )); then
        max_time=10
    fi
    if [[ ! "$method" =~ ^[A-Za-z0-9_]+$ ]]; then
        printf 'malformed bad-method\n'
        return 1
    fi
    body="{\"jsonrpc\":\"2.0\",\"method\":\"${method}\",\"params\":${params},\"id\":1}"
    rc=0
    # --url keeps a URL that starts with - from being read as a curl option.
    raw="$(curl -sS --max-time "$((10#$max_time))" -X POST \
        -H 'Content-Type: application/json' \
        --data "$body" -w '\n%{http_code}' --url "$url" 2>/dev/null)" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf 'transport %s\n' "$(_tn_curl_reason "$rc")"
        return 1
    fi
    code="${raw##*"$nl"}"
    resp=""
    if [[ "$raw" == *"$nl"* ]]; then
        resp="${raw%"$nl"*}"
    fi
    if [[ ! "$code" =~ ^2[0-9][0-9]$ ]]; then
        code="$(printf '%s' "$code" | tr -cd '0-9')"
        printf 'http %s\n' "${code:-000}"
        return 1
    fi
    # JSON never holds a raw line break inside a string, so folding them is safe.
    resp="$(printf '%s' "$resp" | tr '\r\n' '  ')"
    resp="${resp#"${resp%%[![:space:]]*}"}"
    if [[ -z "$resp" ]]; then
        printf 'malformed empty-body\n'
        return 1
    fi
    if [[ "$resp" != \{* ]]; then
        printf 'malformed not-json\n'
        return 1
    fi
    err_re='"error"[[:space:]]*:[[:space:]]*[{]'
    if [[ "$resp" =~ $err_re ]]; then
        rest="${resp#*\"error\"}"
        code_re='"code"[[:space:]]*:[[:space:]]*(-?[0-9]+)'
        msg_re='"message"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"'
        ecode="?"
        emsg=""
        if [[ "$rest" =~ $code_re ]]; then
            ecode="${BASH_REMATCH[1]}"
        fi
        if [[ "$rest" =~ $msg_re ]]; then
            emsg="${BASH_REMATCH[1]}"
        fi
        emsg="$(printf '%s' "$emsg" | tr -d '\000-\037')"
        if [[ -n "$emsg" ]]; then
            printf 'rpc-error %s %s\n' "$ecode" "${emsg:0:200}"
        else
            printf 'rpc-error %s\n' "$ecode"
        fi
        return 1
    fi
    res_re='"result"[[:space:]]*:'
    if [[ ! "$resp" =~ $res_re ]]; then
        printf 'malformed no-result\n'
        return 1
    fi
    printf '%s\n' "$resp"
    return 0
}

# tn_json_field <json> <key> — print the value of the first "<key>": that holds a
# scalar: a string (printed without its quotes, with \" and \\ unescaped and any
# other escape left as written), a number or a boolean. rc 1 when the key is
# missing or its value is null, an object or an array. A plain text matcher, not
# a JSON parser: it is meant for the flat JSON-RPC answers these scripts read.
tn_json_field() {
    local json="${1:-}" key="${2:-}" re val str out c
    [[ "$key" =~ ^[A-Za-z0-9_]+$ ]] || return 1
    re='"'"${key}"'"[[:space:]]*:[[:space:]]*("(([^"\\]|\\.)*)"|[-+.0-9A-Za-z]+|[[{])'
    [[ "$json" =~ $re ]] || return 1
    val="${BASH_REMATCH[1]}"
    str="${BASH_REMATCH[2]}"
    case "$val" in
        \"*)
            out=""
            while [[ "$str" == *\\* ]]; do
                out="${out}${str%%\\*}"
                str="${str#*\\}"
                c="${str:0:1}"
                if [[ "$c" == "\"" || "$c" == "\\" ]]; then
                    out="${out}${c}"
                    str="${str:1}"
                else
                    out="${out}\\"
                fi
            done
            printf '%s\n' "${out}${str}"
            return 0
            ;;
        "["|"{"|null)
            return 1
            ;;
    esac
    printf '%s\n' "$val"
    return 0
}

# _tn_json_uint <json> <key> — tn_json_field, then _tn_uint (decimal or 0x-hex in,
# decimal out). rc 1 when the field is missing or not such a number.
_tn_json_uint() {
    local v
    v="$(tn_json_field "${1:-}" "${2:-}")" || return 1
    _tn_uint "$v"
}

# tn_local_rpc_url — the local node's HTTP RPC: http://127.0.0.1:<port>, where the
# port is RPC_PORT from .node-meta, else the RPC_PORT variable, else 8545. When
# .node-meta sets RPC_PORT more than once there is no single port: nothing is
# printed, a warning goes to stderr and rc is 2 (no guess at the default).
tn_local_rpc_url() {
    local port="" rc=0 meta
    meta="$(node_meta_path 2>/dev/null || true)"
    port="$(meta_get RPC_PORT "$meta" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_warn "RPC_PORT is set more than once in ${meta}; remove the extra lines (no RPC port assumed)" >&2
        return 2
    fi
    if ! validate_port "$port" 2>/dev/null; then
        port="${RPC_PORT:-}"
        if ! validate_port "$port" 2>/dev/null; then
            port="$DEFAULT_RPC_PORT"
        fi
    fi
    printf 'http://127.0.0.1:%s\n' "$((10#$port))"
}

# tn_node_mode [url] [max_time] — the node's consensus mode from tn_nodeMode:
# CvvActive (in the committee and voting), CvvInactive (in the committee,
# catching up) or Observer. url defaults to tn_local_rpc_url; max_time bounds
# the call in seconds (tn_rpc_call's default 10 when empty). Any other answer is
# malformed.
tn_node_mode() {
    local url="${1:-}" max_time="${2:-10}" out rc mode
    [[ -n "$url" ]] || url="$(tn_local_rpc_url)"
    rc=0
    out="$(tn_rpc_call "$url" tn_nodeMode '[]' "$max_time")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$out"
        return 1
    fi
    mode="$(tn_json_field "$out" result || true)"
    case "$mode" in
        CvvActive|CvvInactive|Observer)
            printf '%s\n' "$mode"
            return 0
            ;;
    esac
    mode="$(printf '%s' "$mode" | tr -cd 'A-Za-z0-9_-')"
    mode="${mode:0:40}"
    printf 'malformed node-mode %s\n' "${mode:-none}"
    return 1
}

# tn_node_authority_id [url] [max_time] — the node's consensus authority id from
# tn_info (consensus headers carry it as author, in the same base58 form). url
# defaults to tn_local_rpc_url; max_time bounds the call in seconds (tn_rpc_call's
# default 10 when empty). An id that is not 20 to 64 base58 characters is
# malformed.
tn_node_authority_id() {
    local url="${1:-}" max_time="${2:-10}" out rc aid
    [[ -n "$url" ]] || url="$(tn_local_rpc_url)"
    rc=0
    out="$(tn_rpc_call "$url" tn_info '[]' "$max_time")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$out"
        return 1
    fi
    aid="$(tn_json_field "$out" authority_id || true)"
    if [[ "$aid" =~ ^[1-9A-HJ-NP-Za-km-z]{20,64}$ ]]; then
        printf '%s\n' "$aid"
        return 0
    fi
    aid="$(printf '%s' "$aid" | tr -cd 'A-Za-z0-9_-')"
    aid="${aid:0:40}"
    printf 'malformed authority-id %s\n' "${aid:-none}"
    return 1
}

# tn_epoch_info [url] [epoch] [max_time] — one line from tn_getCurrentEpochInfo,
# or from tn_getEpochInfo when a decimal epoch is given (nodes answer for
# current-3 up to current+2):
#   <epoch_id> <block_height> <epoch_duration> <stake_version> <committee_csv|->
# The committee is the comma-separated lowercase list of member addresses, or
# "-" when empty. block_height is the first block of the epoch and
# epoch_duration is in seconds. epochIssuance is never decoded. max_time bounds
# the call in seconds (tn_rpc_call's default 10 when empty).
tn_epoch_info() {
    local url="${1:-}" epoch="${2:-}" max_time="${3:-10}" out rc id height dur ver inner addr list committee_re addr_re
    [[ -n "$url" ]] || url="$(tn_local_rpc_url)"
    rc=0
    if [[ -n "$epoch" ]]; then
        if [[ ! "$epoch" =~ ^[0-9]{1,10}$ ]]; then
            printf 'malformed bad-epoch\n'
            return 1
        fi
        out="$(tn_rpc_call "$url" tn_getEpochInfo "[$((10#$epoch))]" "$max_time")" || rc=$?
    else
        out="$(tn_rpc_call "$url" tn_getCurrentEpochInfo '[]' "$max_time")" || rc=$?
    fi
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$out"
        return 1
    fi
    id="$(_tn_json_uint "$out" epochId)" || { printf 'malformed no-epochId\n'; return 1; }
    height="$(_tn_json_uint "$out" blockHeight)" || { printf 'malformed no-blockHeight\n'; return 1; }
    dur="$(_tn_json_uint "$out" epochDuration)" || { printf 'malformed no-epochDuration\n'; return 1; }
    ver="$(_tn_json_uint "$out" stakeVersion)" || { printf 'malformed no-stakeVersion\n'; return 1; }
    committee_re='"committee"[[:space:]]*:[[:space:]]*[[]([^]]*)[]]'
    addr_re='(0x[0-9a-fA-F]{40})'
    list=""
    if [[ "$out" =~ $committee_re ]]; then
        inner="${BASH_REMATCH[1]}"
        while [[ "$inner" =~ $addr_re ]]; do
            addr="${BASH_REMATCH[1]}"
            list="${list:+${list},}${addr}"
            inner="${inner#*"$addr"}"
        done
    fi
    list="$(printf '%s' "$list" | tr '[:upper:]' '[:lower:]')"
    printf '%s %s %s %s %s\n' "$id" "$height" "$dur" "$ver" "${list:--}"
}

# tn_epoch_secs_left [url] — time to the end of the current epoch:
#   <secs_left> <epoch_id> <boundary_unix> <epoch_duration>
# The boundary is timestamp(block[blockHeight-1]) + epochDuration, the block
# being the last one of the previous epoch. secs_left is negative once the
# boundary has passed: the epoch then closes at the first commit after it, and
# the epoch votes go round for another 60 to 75 seconds.
tn_epoch_secs_left() {
    local url="${1:-}" info rc id height dur n blk ts now boundary
    [[ -n "$url" ]] || url="$(tn_local_rpc_url)"
    rc=0
    info="$(tn_epoch_info "$url")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$info"
        return 1
    fi
    id=""
    height=""
    dur=""
    read -r id height dur _ <<<"$info"
    n=0
    if (( height > 0 )); then
        n=$(( height - 1 ))
    fi
    rc=0
    blk="$(tn_rpc_call "$url" eth_getBlockByNumber "[\"$(printf '0x%x' "$n")\",false]")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$blk"
        return 1
    fi
    ts="$(_tn_json_uint "$blk" timestamp)" || { printf 'malformed no-block-timestamp\n'; return 1; }
    now="$(_tn_now)"
    if [[ "$now" == "0" ]]; then
        printf 'malformed no-clock\n'
        return 1
    fi
    boundary=$(( ts + dur ))
    printf '%s %s %s %s\n' "$(( boundary - now ))" "$id" "$boundary" "$dur"
}

# _tn_env_uint <name> <default> — the environment variable <name> when it is a
# plain non-negative integer (at most 9 digits), else <default>.
_tn_env_uint() {
    local v="${!1:-}"
    if [[ "$v" =~ ^[0-9]{1,9}$ ]]; then
        printf '%s\n' "$(( 10#$v ))"
    else
        printf '%s\n' "${2:-0}"
    fi
}

# _tn_fmt_secs <n> — "1h 5m", "4m 10s" or "45s" for a non-negative count.
_tn_fmt_secs() {
    local s="${1:-0}" h m
    [[ "$s" =~ ^[0-9]+$ ]] || s=0
    s=$(( 10#$s ))
    h=$(( s / 3600 ))
    m=$(( (s % 3600) / 60 ))
    s=$(( s % 60 ))
    if (( h > 0 )); then
        printf '%dh %dm' "$h" "$m"
    elif (( m > 0 )); then
        printf '%dm %ds' "$m" "$s"
    else
        printf '%ds' "$s"
    fi
}

# _tn_due_text <secs-left> — "due in 4m 10s", "due now" or "passed 30s ago ...".
_tn_due_text() {
    local s="${1:-0}"
    [[ "$s" =~ ^-?[0-9]+$ ]] || s=0
    if (( s > 0 )); then
        printf 'due in %s' "$(_tn_fmt_secs "$s")"
    elif (( s == 0 )); then
        printf 'due now'
    else
        printf 'passed %s ago (the epoch closes at the next commit)' "$(_tn_fmt_secs "$(( -s ))")"
    fi
}

# _tn_nap <seconds> — one sleep of tn_wait_restart_window that does not hold up
# the caller's traps. bash runs a TERM, INT or HUP trap only after a foreground
# command ends, so a plain `sleep 20` would delay it by up to 20 s; here the sleep
# runs in the background and the shell waits for it, and a trapped signal ends the
# wait at once. The sleep never gets fd 9, the update lock, so a sleep left behind
# when a trap exits the script cannot keep the lock. rc 0 when the time ran out;
# 128+N when signal N cut the wait short, and the sleep is then killed. A sleep
# that is a shell function (a test's fake clock) runs in the foreground, since a
# copy in the background could not move the caller's clock.
_tn_nap() {
    local pid rc=0
    if declare -F sleep >/dev/null 2>&1; then
        sleep "${1:-0}" 9>&- || true
        return 0
    fi
    sleep "${1:-0}" 9>&- &
    pid=$!
    wait "$pid" || rc=$?
    if (( rc > 128 )); then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    return "$rc"
}

# _tn_wait_say <step|log|warn> <message> — the default progress printer for
# tn_wait_restart_window. Writes to stderr, so a caller that prints JSON on
# stdout keeps it clean even when it passes no printer of its own.
_tn_wait_say() {
    case "${1:-}" in
        step) print_step "${2:-}" >&2 ;;
        warn) print_warn "${2:-}" >&2 ;;
        *)    print_info "${2:-}" >&2 ;;
    esac
    return 0
}

# tn_wait_restart_window [url] [progress-fn] — before a committee node is stopped,
# wait for the current epoch to close so the restart does not land on the epoch
# change, when the node's vote matters most. Always rc 0 and never exits: on any
# doubt it reports and returns, so the caller carries on. progress-fn (default
# _tn_wait_say, on stderr) is called as `fn step|log|warn MESSAGE`; JSON-mode
# callers pass one that emits events. url defaults to tn_local_rpc_url.
#
# Environment: TN_SKIP_EPOCH_WAIT=1 skips the wait; TN_EPOCH_MARGIN is how close
# the boundary must be before waiting; TN_EPOCH_SETTLE is the pause after the
# epoch changes. Left unset, both follow the epoch length once an epoch read
# gives it (_tn_epoch_timing): margin epochDuration/72 clamped to 300-900 s plus
# the stop-and-start allowance, settle epochDuration/240 clamped to 90-300 s,
# which is 480 and 90 for a 6 h epoch and 1080 and 300 for a 7-day one; a whole
# number of seconds set in the environment is used as given.
# TN_EPOCH_STOP_ALLOWANCE (180, 0 off) is that allowance: the margin must also
# cover the stop itself (TimeoutStopSec up to 120 s), the post-stop backup and
# re-render, and the data dir open, so a derived or default margin gets it and a
# TN_EPOCH_MARGIN from the environment does not (_tn_epoch_stop_allowance).
# When no epoch read gives the length (the blind wait) they follow the network's
# epoch constant the same way (tn_network_epoch_duration: 21600 s on mainnet and
# testnet, so 480 and 90), and are 480 and 90 on a network without one.
# TN_EPOCH_WAIT_MAX (1800) caps the whole wait as set, settle included, and 0
# turns the wait off; once the epoch length is known, a cap shorter than
# margin + settle + two polls is kept and warned about, since the wait may then
# end before the epoch has settled.
# TN_EPOCH_POLL (15, clamped to 5-20) is the poll and heartbeat interval. Each
# epoch read while waiting may take at most 30 - poll seconds, so two heartbeats
# are never more than 30 s apart.
# TN_EPOCH_JITTER_MAX (30, 0 off) bounds a random pause after the settle, so
# nodes that waited for the same boundary do not stop on the same second.
# Callers run the committee guard again after this returns: the wait can be long.
#
# Policy:
#   1. Skipped (TN_SKIP_EPOCH_WAIT=1 or TN_EPOCH_WAIT_MAX=0), or mode not
#      CvvActive: log and return. Node mode unreadable: when this node is a
#      staked validator (or, on mainnet or an unknown network, its stake cannot
#      be read either), go on as for CvvActive with the epoch timing read from
#      the network's public RPC (_tn_mode_unknown_wait_url), then from url when
#      the public RPC does not answer; otherwise log and return.
#   2. Time to the boundary unreadable: warn and return; but for a node whose
#      mode was unreadable (step 1), warn and wait TN_EPOCH_MARGIN +
#      TN_EPOCH_SETTLE seconds (unless set, derived from the network's epoch
#      constant: 480 + 90 on mainnet and testnet), at most TN_EPOCH_WAIT_MAX
#      as set (_tn_wait_blind). Otherwise margin and settle follow the epoch length
#      read with the boundary, and the cap is checked against them. More than
#      the margin away: log and return. Passed more than the margin ago
#      with the epoch still open (stalled, or this node far behind): warn once
#      and return.
#   3. Otherwise one step message, then poll until the epoch id rises, with a log
#      heartbeat every poll. Two failed reads in a row, or the cap: warn, return.
#   4. Settle for the settle time with heartbeats, inside the cap, then
#      pause a random 0 to TN_EPOCH_JITTER_MAX seconds, also inside the cap.
# A signal the caller traps (TERM, INT, HUP) runs its trap at once, not after the
# current sleep (_tn_nap); when that trap returns instead of exiting, the wait
# stops there with a warning, still rc 0.
# Callers wait before stopping or editing anything, and never before the restart
# that rolls back a failed change.
# _tn_mode_unknown_wait_url FN URL — the node mode could not be read from URL.
# rc 0 and print the RPC URL to read the epoch timing from when the wait must go
# on: VALIDATOR_ADDRESS (.node-meta) is a staked validator on the network's
# public RPC, or its stake status cannot be read (duplicated key, RPC down) and
# the network is mainnet or cannot be told (rc 3 then). The URL printed is the
# public RPC of the network, or URL when the network is unknown. rc 1: no wait
# (no validator address, a definite non-validator, or testnet with an unreadable
# stake). Prints nothing else, so the caller's progress function stays in charge.
_tn_mode_unknown_wait_url() {
    local url="$1" net pub="" addr rc=0 src=0
    net="$(tn_detect_network 2>/dev/null)" || net=""
    case "$net" in
        mainnet) pub="$MAINNET_RPC_URL" ;;
        testnet) pub="$TESTNET_RPC_URL" ;;
    esac
    addr="$(meta_get VALIDATOR_ADDRESS 2>/dev/null)" || rc=$?
    if [[ $rc -eq 1 || ( $rc -eq 0 && -z "$addr" ) ]]; then
        return 1
    fi
    # A public RPC that does not serve this network's chain is not asked.
    case "$net" in
        mainnet) [[ -z "$pub" ]] || _tn_rpc_chain_is "$pub" "$MAINNET_CHAIN_ID" || pub="" ;;
        testnet) [[ -z "$pub" ]] || _tn_rpc_chain_is "$pub" "$TESTNET_CHAIN_ID" || pub="" ;;
    esac
    if [[ $rc -ne 0 || -z "$pub" ]]; then
        src=2
    else
        node_is_staked_validator "$addr" "$pub" || src=$?
    fi
    case "$src" in
        0) rc=0 ;;
        2)
            [[ "$net" == "testnet" ]] && return 1
            rc=3
            ;;
        *) return 1 ;;
    esac
    printf '%s\n' "${pub:-$url}"
    return "$rc"
}

# _tn_wait_blind FN MARGIN SETTLE CAP POLL WHY [TIMING] -- the epoch timing of a
# node that must wait could not be read anywhere: warn, then wait MARGIN + SETTLE
# seconds (at most CAP) in naps of POLL seconds with a heartbeat each, so the
# restart does not land on a boundary that could not be seen. TIMING, the
# sentence saying where MARGIN and SETTLE came from (_tn_blind_timing_text),
# ends the warning. A signal the caller traps and returns from ends the wait
# with a warning. Always rc 0.
_tn_wait_blind() {
    local fn="$1" margin="$2" settle="$3" cap="$4" poll="$5" why="$6" timing="${7:-}" total slept=0 nap nrc
    total=$(( margin + settle ))
    if (( total > cap )); then total="$cap"; fi
    "$fn" warn "This node is in the committee, but the time to the next epoch boundary could not be read (${why}). Waiting ${total}s (TN_EPOCH_MARGIN + TN_EPOCH_SETTLE, at most TN_EPOCH_WAIT_MAX) so the restart does not land on it; set TN_SKIP_EPOCH_WAIT=1 to skip.${timing:+ ${timing}}" || true
    while (( slept < total )); do
        nap="$poll"
        if (( nap > total - slept )); then nap=$(( total - slept )); fi
        nrc=0
        _tn_nap "$nap" || nrc=$?
        if (( nrc > 128 )); then
            "$fn" warn "Stopped waiting after ${slept}s: a signal interrupted the wait. Continuing." || true
            return 0
        fi
        slept=$(( slept + nap ))
        "$fn" log "Waited ${slept}s of ${total}s for an epoch boundary that could not be read." || true
    done
    return 0
}

# _tn_epoch_stop_allowance -- the seconds a derived or default restart margin
# adds for the restart itself: TN_EPOCH_STOP_ALLOWANCE when it is a whole number
# of seconds, else 180. The margin must also cover the stop itself
# (TimeoutStopSec up to 120 s), the post-stop backup and re-render, and the data
# dir open, so the derived or default margin gets this allowance; a
# TN_EPOCH_MARGIN from the environment is used as given and gets none.
_tn_epoch_stop_allowance() {
    if [[ "${TN_EPOCH_STOP_ALLOWANCE:-}" =~ ^[0-9]{1,9}$ ]]; then
        printf '%s\n' "$(( 10#$TN_EPOCH_STOP_ALLOWANCE ))"
        return 0
    fi
    printf '%s\n' 180
}

# _tn_epoch_timing DUR -- the margin and settle of tn_wait_restart_window for an
# epoch of DUR seconds (0 when the length is not known), printed as
#   <margin> <margin-source> <settle> <settle-source>
# A TN_EPOCH_MARGIN or TN_EPOCH_SETTLE that is a whole number of seconds is used
# as given, never clamped (source "env"). Otherwise margin is DUR/72 clamped to
# 300-900 and settle DUR/240 clamped to 90-300 (source "derived"); with DUR 0 the
# fixed 300 and 90 apply (source "default"). A derived or default margin then
# gets the stop-and-start allowance on top (_tn_epoch_stop_allowance, 180 s by
# default), so a 6 h epoch gives 480.
_tn_epoch_timing() {
    local dur="${1:-0}" margin settle msrc ssrc
    [[ "$dur" =~ ^[0-9]{1,18}$ ]] || dur=0
    dur=$(( 10#$dur ))
    msrc="derived"
    ssrc="derived"
    if (( dur == 0 )); then
        msrc="default"
        ssrc="default"
    fi
    margin=$(( dur / 72 ))
    if (( margin < 300 )); then margin=300; fi
    if (( margin > 900 )); then margin=900; fi
    settle=$(( dur / 240 ))
    if (( settle < 90 )); then settle=90; fi
    if (( settle > 300 )); then settle=300; fi
    if [[ "${TN_EPOCH_MARGIN:-}" =~ ^[0-9]{1,9}$ ]]; then
        margin=$(( 10#$TN_EPOCH_MARGIN ))
        msrc="env"
    fi
    # A derived or default margin also covers the stop and start themselves.
    if [[ "$msrc" != "env" ]]; then
        margin=$(( margin + $(_tn_epoch_stop_allowance) ))
    fi
    if [[ "${TN_EPOCH_SETTLE:-}" =~ ^[0-9]{1,9}$ ]]; then
        settle=$(( 10#$TN_EPOCH_SETTLE ))
        ssrc="env"
    fi
    printf '%s %s %s %s\n' "$margin" "$msrc" "$settle" "$ssrc"
}

# _tn_epoch_timing_text MARGIN MSRC SETTLE SSRC DUR -- one sentence for the wait's
# messages saying which margin and settle are in effect and where they came from,
# then the allowance sentence of _tn_epoch_allowance_text.
_tn_epoch_timing_text() {
    local margin="$1" msrc="$2" settle="$3" ssrc="$4" dur="$5"
    if [[ "$msrc" == "derived" && "$ssrc" == "derived" ]]; then
        printf 'Margin %ss and settle %ss, derived from a %s s epoch.' "$margin" "$settle" "$dur"
        _tn_epoch_allowance_text "$msrc"
        return 0
    fi
    printf 'Margin %s; settle %s.' \
        "$(_tn_epoch_source_text "$margin" "$msrc" TN_EPOCH_MARGIN "$dur")" \
        "$(_tn_epoch_source_text "$settle" "$ssrc" TN_EPOCH_SETTLE "$dur")"
    _tn_epoch_allowance_text "$msrc"
}

# _tn_epoch_allowance_text MSRC -- " The margin includes the <N>s stop-and-start
# allowance (TN_EPOCH_STOP_ALLOWANCE).", with its leading space, when the margin
# source MSRC is not env and the allowance is above 0; else nothing, so the
# timing texts with TN_EPOCH_STOP_ALLOWANCE=0 read as they did before it. Always
# rc 0.
_tn_epoch_allowance_text() {
    local allow
    if [[ "${1:-}" == "env" ]]; then
        return 0
    fi
    allow="$(_tn_epoch_stop_allowance)"
    if (( allow > 0 )); then
        printf ' The margin includes the %ss stop-and-start allowance (TN_EPOCH_STOP_ALLOWANCE).' "$allow"
    fi
    return 0
}

# _tn_epoch_source_text VALUE SOURCE NAME DUR -- "300s from TN_EPOCH_MARGIN",
# "900s derived from a 604800 s epoch" or "300s by default".
_tn_epoch_source_text() {
    case "$2" in
        env)     printf '%ss from %s' "$1" "$3" ;;
        derived) printf '%ss derived from a %s s epoch' "$1" "$4" ;;
        *)       printf '%ss by default' "$1" ;;
    esac
}

# _tn_blind_timing_text MARGIN MSRC SETTLE SSRC DUR -- the blind wait's sentence
# naming the margin and settle in effect and where each came from: the network's
# epoch constant DUR (tn_network_epoch_duration, source "derived"),
# TN_EPOCH_MARGIN or TN_EPOCH_SETTLE ("env"), or the fixed default when the
# network has no constant ("default"). "Margin 480s and settle 90s (network
# default: epoch 21600 s)." or "Margin 120s (TN_EPOCH_MARGIN) and settle 90s
# (network default: epoch 21600 s).", then the allowance sentence of
# _tn_epoch_allowance_text. The blind wait prints only this text, so the
# allowance is named once.
_tn_blind_timing_text() {
    local margin="$1" msrc="$2" settle="$3" ssrc="$4" dur="$5" m="default" s="default"
    case "$msrc" in
        env)     m="TN_EPOCH_MARGIN" ;;
        derived) m="network default: epoch ${dur} s" ;;
    esac
    case "$ssrc" in
        env)     s="TN_EPOCH_SETTLE" ;;
        derived) s="network default: epoch ${dur} s" ;;
    esac
    if [[ "$m" == "$s" ]]; then
        printf 'Margin %ss and settle %ss (%s).' "$margin" "$settle" "$m"
    elif [[ "$msrc" == "env" && "$ssrc" == "env" ]]; then
        printf 'Margin %ss and settle %ss (%s, %s).' "$margin" "$settle" "$m" "$s"
    else
        printf 'Margin %ss (%s) and settle %ss (%s).' "$margin" "$m" "$settle" "$s"
    fi
    _tn_epoch_allowance_text "$msrc"
}

tn_wait_restart_window() {
    local url="${1:-}" fn="${2:-}"
    local margin settle cap poll mode out rc secs epoch boundary dur
    local start now waited slept remaining nap nrc due fails cur info note settle_left
    local fallback="" must_wait="" msrc ssrc need timing net
    [[ -n "$url" ]] || url="$(tn_local_rpc_url)" || url="http://127.0.0.1:0"
    if [[ -z "$fn" ]] || ! declare -F "$fn" >/dev/null 2>&1; then
        fn="_tn_wait_say"
    fi
    cap="$(_tn_env_uint TN_EPOCH_WAIT_MAX 1800)"
    poll="$(_tn_env_uint TN_EPOCH_POLL 15)"
    if (( poll < 5 )); then poll=5; fi
    if (( poll > 20 )); then poll=20; fi

    if [[ "${TN_SKIP_EPOCH_WAIT:-}" == "1" ]]; then
        "$fn" log "Not waiting for the epoch boundary (TN_SKIP_EPOCH_WAIT=1)." || true
        return 0
    fi
    if (( cap == 0 )); then
        "$fn" log "Not waiting for the epoch boundary: epoch wait disabled by TN_EPOCH_WAIT_MAX=0." || true
        return 0
    fi
    rc=0
    mode="$(tn_node_mode "$url")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        rc=0
        out="$(_tn_mode_unknown_wait_url "$url")" || rc=$?
        if [[ "$rc" -ne 0 && "$rc" -ne 3 ]]; then
            "$fn" log "Could not read the node mode from ${url} (${mode}); not waiting for the epoch boundary." || true
            return 0
        fi
        if [[ "$rc" -eq 3 ]]; then
            "$fn" warn "Could not read the node mode from ${url} (${mode}) nor this node's stake status; waiting as for a committee member, with the epoch timing from ${out}." || true
        else
            "$fn" log "Could not read the node mode from ${url} (${mode}); this node is a staked validator, so the epoch timing is read from ${out} instead." || true
        fi
        # This node must wait: when the public RPC does not answer, the local
        # one may still give the epoch timing; when neither does, wait blind.
        fallback="$url"
        must_wait=1
        url="$out"
        mode="CvvActive"
    fi
    if [[ "$mode" != "CvvActive" ]]; then
        "$fn" log "Node mode is ${mode}, so this node is not voting in the current committee; no need to wait for the epoch boundary." || true
        return 0
    fi
    rc=0
    out="$(tn_epoch_secs_left "$url")" || rc=$?
    if [[ "$rc" -ne 0 && -n "$fallback" && "$fallback" != "$url" ]]; then
        note="$out"
        rc=0
        out="$(tn_epoch_secs_left "$fallback")" || rc=$?
        if [[ "$rc" -eq 0 ]]; then
            "$fn" log "The epoch timing could not be read from ${url} (${note}); it is read from ${fallback} instead." || true
            url="$fallback"
        else
            out="${url}: ${note}; ${fallback}: ${out}"
        fi
        note=""
    fi
    if [[ "$rc" -ne 0 ]]; then
        if [[ -n "$must_wait" ]]; then
            # No epoch read gave the length: margin and settle follow the
            # network's epoch constant, unless set, as they would a read one.
            net="$(tn_detect_network 2>/dev/null)" || net=""
            dur="$(tn_network_epoch_duration "$net")"
            read -r margin msrc settle ssrc <<<"$(_tn_epoch_timing "$dur")"
            timing="$(_tn_blind_timing_text "$margin" "$msrc" "$settle" "$ssrc" "$dur")"
            _tn_wait_blind "$fn" "$margin" "$settle" "$cap" "$poll" "$out" "$timing"
            return 0
        fi
        "$fn" warn "This node is in the committee, but the time to the next epoch boundary could not be read (${out}). Continuing without waiting." || true
        return 0
    fi
    secs=0
    epoch=""
    boundary=0
    dur=0
    read -r secs epoch boundary dur <<<"$out"
    if [[ ! "$secs" =~ ^-?[0-9]+$ || ! "$epoch" =~ ^[0-9]+$ || ! "$boundary" =~ ^[0-9]+$ ]]; then
        "$fn" warn "This node is in the committee, but the epoch timing answer was not understood (${out}). Continuing without waiting." || true
        return 0
    fi
    # The epoch length is known now: margin and settle follow it unless set.
    [[ "$dur" =~ ^[0-9]{1,18}$ ]] || dur=0
    read -r margin msrc settle ssrc <<<"$(_tn_epoch_timing "$dur")"
    timing="$(_tn_epoch_timing_text "$margin" "$msrc" "$settle" "$ssrc" "$dur")"
    need=$(( margin + settle + 2 * poll ))
    if (( cap < need )); then
        "$fn" warn "TN_EPOCH_WAIT_MAX ${cap} is shorter than margin ${margin} + settle ${settle} + two polls; the restart may land before the epoch has settled. Set it to at least ${need}, or TN_SKIP_EPOCH_WAIT=1 to skip the wait on purpose." || true
    fi
    if (( secs > margin )); then
        "$fn" log "Epoch ${epoch} ends in $(_tn_fmt_secs "$secs"), outside the ${margin}s margin; no need to wait. ${timing}" || true
        return 0
    fi
    # The boundary passed longer ago than the margin and the epoch is still open:
    # it is stalled or this node is far behind, and waiting cannot help either.
    if (( secs < -margin )); then
        "$fn" warn "Epoch ${epoch} should have ended $(_tn_fmt_secs "$(( -secs ))") ago and has not; not waiting. ${timing}" || true
        return 0
    fi

    "$fn" step "Waiting for epoch ${epoch} to close before restarting: this node is in the committee and the boundary is $(_tn_due_text "$secs"). Waiting at most ${cap}s (TN_EPOCH_WAIT_MAX); set TN_SKIP_EPOCH_WAIT=1 to skip. ${timing}" || true
    start="$(_tn_now)"
    slept=0
    fails=0
    cur=""
    info=""
    note=""
    while :; do
        # Elapsed time is the clock or the sum of the naps, whichever is larger,
        # so the cap holds even when the clock does not move.
        now="$(_tn_now)"
        waited=$(( now - start ))
        if (( slept > waited )); then waited="$slept"; fi
        remaining=$(( cap - waited ))
        if (( remaining <= 0 )); then
            "$fn" warn "Epoch ${epoch} has not closed after ${waited}s (limit ${cap}s, TN_EPOCH_WAIT_MAX). Continuing anyway." || true
            return 0
        fi
        nap="$poll"
        if (( nap > remaining )); then nap="$remaining"; fi
        nrc=0
        _tn_nap "$nap" || nrc=$?
        if (( nrc > 128 )); then
            "$fn" warn "Stopped waiting for epoch ${epoch} to close: a signal interrupted the wait. Continuing." || true
            return 0
        fi
        slept=$(( slept + nap ))
        now="$(_tn_now)"
        waited=$(( now - start ))
        if (( slept > waited )); then waited="$slept"; fi
        due=$(( boundary - now ))
        # Heartbeat before the read, so a slow read never stretches the gap.
        "$fn" log "Still waiting for epoch ${epoch} to close: ${waited}s so far, boundary $(_tn_due_text "$due").${note}" || true
        note=""
        rc=0
        info="$(tn_epoch_info "$url" "" "$(( 30 - poll ))")" || rc=$?
        if [[ "$rc" -ne 0 ]]; then
            fails=$(( fails + 1 ))
            if (( fails >= 2 )); then
                "$fn" warn "Could not read the epoch twice in a row (${info}). Continuing without waiting further." || true
                return 0
            fi
            note=" The last epoch read failed (${info}); retrying."
            continue
        fi
        fails=0
        cur="${info%% *}"
        if [[ "$cur" =~ ^[0-9]+$ ]] && (( 10#$cur > 10#$epoch )); then
            break
        fi
    done

    now="$(_tn_now)"
    waited=$(( now - start ))
    if (( slept > waited )); then waited="$slept"; fi
    settle_left="$settle"
    if (( settle_left > cap - waited )); then settle_left=$(( cap - waited )); fi
    if (( settle_left <= 0 )); then
        if (( settle > 0 )); then
            "$fn" log "Epoch ${epoch} closed (now epoch ${cur}); the wait limit leaves no time to settle. Continuing." || true
        else
            "$fn" log "Epoch ${epoch} closed (now epoch ${cur}). Continuing." || true
        fi
        return 0
    fi
    "$fn" log "Epoch ${epoch} closed (now epoch ${cur}). Giving the new committee ${settle_left}s to settle." || true
    remaining=$(( cap - waited - settle_left ))
    while (( settle_left > 0 )); do
        nap="$poll"
        if (( nap > settle_left )); then nap="$settle_left"; fi
        nrc=0
        _tn_nap "$nap" || nrc=$?
        if (( nrc > 128 )); then
            "$fn" warn "Stopped the settle pause after epoch ${epoch} closed: a signal interrupted it. Continuing." || true
            return 0
        fi
        settle_left=$(( settle_left - nap ))
        if (( settle_left > 0 )); then
            "$fn" log "Settling: ${settle_left}s left." || true
        fi
    done
    _tn_restart_jitter "$fn" "$remaining"
    "$fn" log "Epoch ${cur} is under way; continuing." || true
    return 0
}

# _tn_restart_jitter FN LEFT -- after the settle, pause a random 0 to
# TN_EPOCH_JITTER_MAX seconds (default 30; 0 turns it off), at most LEFT (what
# the TN_EPOCH_WAIT_MAX cap leaves), so committee nodes that waited for the same
# epoch boundary do not all stop within the same poll. A signal the caller traps
# and returns from ends the pause with a warning. Always rc 0.
_tn_restart_jitter() {
    local fn="$1" left="${2:-0}" max j nrc=0
    max="$(_tn_env_uint TN_EPOCH_JITTER_MAX 30)"
    (( max > left )) && max="$left"
    (( max > 0 )) || return 0
    j=$(( RANDOM % (max + 1) ))
    (( j > 0 )) || return 0
    "$fn" log "Pausing ${j}s more (random, at most ${max}s, TN_EPOCH_JITTER_MAX) so nodes that waited for the same boundary do not restart together." || true
    _tn_nap "$j" || nrc=$?
    if (( nrc > 128 )); then
        "$fn" warn "Stopped the pause after the settle: a signal interrupted it. Continuing." || true
    fi
    return 0
}

# tn_hex_to_dec <hex> — print an unsigned hex number of any length (0x optional,
# up to 64 digits for a 256-bit word) in decimal. Long arithmetic in base-1e9
# limbs, so a 256-bit wei amount never touches 64-bit bash arithmetic and no
# python3 is needed. rc 1 when <hex> is empty or not hex.
tn_hex_to_dec() {
    local hex="${1:-}" i d j n v carry out
    local -a limbs=()
    hex="${hex#0x}"
    hex="${hex#0X}"
    [[ -n "$hex" && ${#hex} -le 64 && "$hex" =~ ^[0-9A-Fa-f]+$ ]] || return 1
    limbs=(0)
    i=0
    while (( i < ${#hex} )); do
        d=$(( 16#${hex:i:1} ))
        carry="$d"
        n=${#limbs[@]}
        j=0
        while (( j < n )); do
            v=$(( limbs[j] * 16 + carry ))
            limbs[j]=$(( v % 1000000000 ))
            carry=$(( v / 1000000000 ))
            j=$(( j + 1 ))
        done
        if (( carry > 0 )); then
            limbs[n]="$carry"
        fi
        i=$(( i + 1 ))
    done
    n=${#limbs[@]}
    out="${limbs[n-1]}"
    j=$(( n - 2 ))
    while (( j >= 0 )); do
        out="${out}$(printf '%09d' "${limbs[j]}")"
        j=$(( j - 1 ))
    done
    printf '%s\n' "$out"
}

# tn_wei_to_tel <wei-decimal> — format a wei amount (a decimal string of any
# length) as TEL, 18 decimals: "1,000,000" or "0.5". String handling only.
tn_wei_to_tel() {
    local wei="${1:-}" int frac out
    [[ "$wei" =~ ^[0-9]+$ ]] || return 1
    wei="${wei#"${wei%%[!0]*}"}"
    [[ -n "$wei" ]] || wei="0"
    if (( ${#wei} > 18 )); then
        int="${wei:0:${#wei}-18}"
        frac="${wei:${#wei}-18}"
    else
        int="0"
        frac="000000000000000000${wei}"
        frac="${frac:${#frac}-18}"
    fi
    # Drop the trailing zeros of the fraction.
    frac="${frac%"${frac##*[!0]}"}"
    out=""
    while (( ${#int} > 3 )); do
        out=",${int:${#int}-3}${out}"
        int="${int:0:${#int}-3}"
    done
    out="${int}${out}"
    if [[ -n "$frac" ]]; then
        out="${out}.${frac}"
    fi
    printf '%s\n' "$out"
}

# =============================================================================
# VALIDATOR ON-CHAIN STATUS CHECK
# =============================================================================
#
# Calls getValidator(address) on the ConsensusRegistry contract and decodes
# the ValidatorStatus from the response. Uses the local node RPC — no wallet
# or external dependencies needed, it is a read-only eth_call.
#
# ValidatorStatus enum from the contract:
#   0 = Undefined  (NFT exists but never staked)
#   1 = Staked     (staked, waiting to call activate())
#   2 = PendingActivation (activate() called, waiting for next epoch)
#   3 = Active     (fully active in consensus)
#   4 = PendingExit
#   5 = Exited
#   6 = Any        (sentinel for status queries, not a lifecycle stage; the
#                   contract parks a retired validator's record here)
#
# Retirement itself is the separate isRetired bool (struct word 4). A retired
# record is a tombstone: getValidator still answers for it after the NFT is
# burned, and the address can never stake again.
#
# ConsensusRegistry address (from tn-contracts/deployments/deployments.json):
readonly CONSENSUS_REGISTRY="0x07e17e17e17e17e17e17e17e17e17e17e17e17e1"
#
# Function selectors (first 4 bytes of keccak256 of the signature):
#   getValidator(address)     0x1904bb2e
#   getCurrentStakeVersion()  0x67398331
#   stakeConfig(uint8)        0xa71954ec
readonly GET_VALIDATOR_SELECTOR="0x1904bb2e"
readonly GET_CURRENT_STAKE_VERSION_SELECTOR="0x67398331"
readonly STAKE_CONFIG_SELECTOR="0xa71954ec"

# _tn_word_fits <64-hex-word> <bits> — rc 0 when the word is 64 hex characters and
# every bit above the low <bits> is zero: a valid ABI encoding of a uint<bits>
# (160 for an address, 8 for a bool or an enum).
_tn_word_fits() {
    local word="${1:-}" bits="${2:-256}" lead
    [[ ${#word} -eq 64 && "$word" =~ ^[0-9a-fA-F]+$ ]] || return 1
    lead="${word:0:$(( 64 - bits / 4 ))}"
    [[ "$lead" =~ ^0*$ ]]
}

# node_stake_status <address> [rpc_url] — the single getValidator(address) probe.
# Prints exactly ONE line on stdout and nothing else (no print_* output):
#   "<status> <activation_epoch> <is_retired> <exit_epoch>"  rc 0  e.g. "3 12 0 0"
#   "none"                       rc 0  the call reverted: no ConsensusNFT
#   "unknown bad-address"        rc 1  address empty or malformed
#   "unknown <kind> <detail>"    rc 2  the status could not be read; kind and detail
#                                      come from tn_rpc_call (transport ..., http 429,
#                                      rpc-error ..., malformed ...)
# status is the ValidatorStatus enum above in decimal; is_retired is 0 or 1;
# exit_epoch is 0 until an exit starts and 4294967295 while it is pending. The
# first three fields keep their old order, so a reader written for the older
# three-field line keeps working as long as it reads a spare last variable
# (read -r status epoch retired _). rpc_url defaults to tn_local_rpc_url.
#
# The ValidatorInfo struct is ABI-encoded INLINE in the response: seven 32-byte
# words (64 hex characters each, word N at hex offset 64*N), no offset pointer:
#   word 0 validatorAddress  address
#   word 1 activationEpoch   uint32
#   word 2 exitEpoch         uint32
#   word 3 currentStatus     uint8 enum, 0-6
#   word 4 isRetired         bool
#   word 5 stakeVersion      uint8
#   word 6 region            uint8
# The layout is IConsensusRegistry.ValidatorInfo in tn-contracts 10cc12b7.
# network-gated: the tn-contracts commit the testnet releases pin; no endpoint
# v0.16.0-adiri pins that commit, as v0.15.0-adiri did. The decode is strict: exactly
# seven words, each zero above its type, isRetired 0 or 1, status within the
# enum, and status 6 (Any) only with isRetired set: retiring a validator writes
# Any plus isRetired, the record kept as a tombstone, and nothing writes Any
# alone. Anything else is "unknown malformed ...", never a guessed status. Only
# the low bits are decoded, so bash arithmetic never sees a 256-bit value.
node_stake_status() {
    local address="${1:-}" rpc_url="${2:-}"
    local call_data out rc kind rest ecode emsg result_re hex bits i
    local status activation exit_epoch retired
    if [[ -z "$address" ]] || [[ ! "$address" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
        printf '%s\n' "unknown bad-address"
        return 1
    fi
    [[ -n "$rpc_url" ]] || rpc_url="$(tn_local_rpc_url)"

    # ABI-encode the call: selector + address left-padded to a 32-byte word.
    call_data="${GET_VALIDATOR_SELECTOR}000000000000000000000000${address:2}"
    rc=0
    out="$(tn_rpc_call "$rpc_url" eth_call "[{\"to\":\"${CONSENSUS_REGISTRY}\",\"data\":\"${call_data}\"},\"latest\"]")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        # getValidator reverts with InvalidTokenId(uint256) (data 0xed15e6cf...) for
        # an address that holds no ConsensusNFT, and reth reports a revert as error
        # code 3 ("execution reverted"). Any other error (rate limit, method not
        # found, ...) says nothing about the address.
        kind="${out%% *}"
        if [[ "$kind" == "rpc-error" ]]; then
            rest="${out#rpc-error }"
            ecode="${rest%% *}"
            emsg=""
            if [[ "$rest" == *" "* ]]; then
                emsg="${rest#* }"
            fi
            if [[ "$ecode" == "3" || "$emsg" =~ [Rr]evert ]]; then
                printf '%s\n' "none"
                return 0
            fi
        fi
        printf 'unknown %s\n' "$out"
        return 2
    fi

    result_re='"result"[[:space:]]*:[[:space:]]*"0x([0-9a-fA-F]*)"'
    if [[ ! "$out" =~ $result_re ]]; then
        printf '%s\n' "unknown malformed result-not-hex"
        return 2
    fi
    hex="${BASH_REMATCH[1]}"
    if [[ ${#hex} -ne 448 ]]; then
        printf 'unknown malformed result-length %s\n' "${#hex}"
        return 2
    fi
    # Bits each word may use: address, uint32, uint32, uint8, bool, uint8, uint8.
    i=0
    for bits in 160 32 32 8 8 8 8; do
        if ! _tn_word_fits "${hex:$(( i * 64 )):64}" "$bits"; then
            printf 'unknown malformed word-%s\n' "$i"
            return 2
        fi
        i=$(( i + 1 ))
    done
    activation=$(( 16#${hex:120:8} ))
    exit_epoch=$(( 16#${hex:184:8} ))
    status=$(( 16#${hex:254:2} ))
    retired=$(( 16#${hex:318:2} ))
    if (( status > 6 )); then
        printf '%s\n' "unknown malformed word-3"
        return 2
    fi
    if (( retired > 1 )); then
        printf '%s\n' "unknown malformed word-4"
        return 2
    fi
    if (( status == 6 && retired == 0 )); then
        printf '%s\n' "unknown malformed status-6-not-retired"
        return 2
    fi
    printf '%s %s %s %s\n' "$status" "$activation" "$retired" "$exit_epoch"
    return 0
}

# tn_stake_amount_wei [rpc_url] [max_time] — the stake the registry asks for now:
#   "<wei> <stake_version>"  rc 0, wei as a decimal string (1e24, 1,000,000 TEL,
#                            on testnet today)
# Reads getCurrentStakeVersion(), then word 0 (stakeAmount) of the four-word
# stakeConfig(version). Failures follow the RPC helper contract: rc 1 and one
# "<kind> <detail>" line. rpc_url defaults to tn_local_rpc_url; max_time (per
# call, seconds) to 10. Format the amount with tn_wei_to_tel.
tn_stake_amount_wei() {
    local rpc_url="${1:-}" max_time="${2:-10}" out rc result_re hex ver wei
    [[ -n "$rpc_url" ]] || rpc_url="$(tn_local_rpc_url)"
    result_re='"result"[[:space:]]*:[[:space:]]*"0x([0-9a-fA-F]*)"'
    rc=0
    out="$(tn_rpc_call "$rpc_url" eth_call "[{\"to\":\"${CONSENSUS_REGISTRY}\",\"data\":\"${GET_CURRENT_STAKE_VERSION_SELECTOR}\"},\"latest\"]" "$max_time")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$out"
        return 1
    fi
    hex=""
    if [[ "$out" =~ $result_re ]]; then
        hex="${BASH_REMATCH[1]}"
    fi
    if ! _tn_word_fits "$hex" 8; then
        printf '%s\n' "malformed stake-version"
        return 1
    fi
    ver=$(( 16#${hex:62:2} ))
    rc=0
    out="$(tn_rpc_call "$rpc_url" eth_call "[{\"to\":\"${CONSENSUS_REGISTRY}\",\"data\":\"${STAKE_CONFIG_SELECTOR}$(printf '%064x' "$ver")\"},\"latest\"]" "$max_time")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$out"
        return 1
    fi
    hex=""
    if [[ "$out" =~ $result_re ]]; then
        hex="${BASH_REMATCH[1]}"
    fi
    if [[ ${#hex} -ne 256 ]]; then
        printf 'malformed stake-config-length %s\n' "${#hex}"
        return 1
    fi
    wei="$(tn_hex_to_dec "${hex:0:64}")" || { printf '%s\n' "malformed stake-amount"; return 1; }
    printf '%s %s\n' "$wei" "$ver"
}

# node_is_staked_validator <address> [rpc_url] — no output. rc 0 when the registry
# reports a registered validator (status 1-4: Staked, PendingActivation, Active,
# PendingExit); rc 1 for a definite non-validator (status 0, 5 or 6, or no NFT
# record); rc 2 when the status could not be read (see node_stake_status).
node_is_staked_validator() {
    local out status rc
    rc=0
    out="$(node_stake_status "${1:-}" "${2:-}")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        return 2
    fi
    status="${out%% *}"
    case "$status" in
        1|2|3|4) return 0 ;;
    esac
    return 1
}

# print_validator_onchain_status <address> <result-line> [is_retired 0|1]
#   [current_epoch] — render the operator-facing report for a node_stake_status
# result line ("<status> <activation_epoch> <is_retired> <exit_epoch>", the older
# three-field form without exit_epoch, or "none"). This is the single copy of the
# status label table and the "Next step" text. The optional third argument
# overrides the is_retired field of the line (pass "" to keep it). The optional
# fourth argument is the network's current epoch; for an Exited validator it
# says whether unstake() is eligible now. Callers (check-node.sh,
# update-node.sh) grep the "Status: <label>" and "No validator record found"
# strings, so keep those labels stable. Returns 1 (after a warning) when the
# line is not a decoded result.
print_validator_onchain_status() {
    local validator_address="${1:-}" line="${2:-}" retired_arg="${3:-}" cur_epoch="${4:-}"
    local status epoch retired exit_epoch status_label next_step eligible
    status=""
    epoch=""
    retired=""
    exit_epoch=""
    read -r status epoch retired exit_epoch _ <<<"$line" || true

    if [[ "$status" == "none" ]]; then
        print_warn "No validator record found for ${validator_address}"
        print_info "This means no ConsensusNFT has been minted for this address yet."
        echo ""
        print_info "Next step:"
        echo "    Submit your ECDSA validator address to the Telcoin Association"
        echo "    for governance approval: ${validator_address}"
        echo "    Once approved, governance will mint a ConsensusNFT to your address."
        return 0
    fi

    if [[ ! "$status" =~ ^[0-9]+$ ]]; then
        print_warn "Empty response from contract -- node may still be syncing or NFT not yet minted."
        return 1
    fi
    [[ "$epoch" =~ ^[0-9]+$ ]] || epoch="?"
    if [[ -n "$retired_arg" ]]; then
        retired="$retired_arg"
    fi
    [[ "$retired" == "1" ]] || retired="0"
    # exitEpoch is 0 before an exit starts and type(uint32).max while it is pending;
    # neither is an epoch the validator exited at.
    if [[ "$exit_epoch" =~ ^[0-9]{1,10}$ ]]; then
        exit_epoch=$(( 10#$exit_epoch ))
        if [[ "$exit_epoch" == "0" || "$exit_epoch" == "4294967295" ]]; then
            exit_epoch=""
        fi
    else
        exit_epoch=""
    fi
    [[ "$cur_epoch" =~ ^[0-9]{1,10}$ ]] || cur_epoch=""

    case "$status" in
        0)
            status_label="Undefined (NFT minted, not yet staked)"
            next_step="You have a ConsensusNFT. Next: stake your TEL by calling stake() on the ConsensusRegistry contract with your BLS public key."
            ;;
        1)
            status_label="Staked (waiting for activation)"
            next_step="You have staked. Next: call activate() on the ConsensusRegistry contract to enter the activation queue."
            ;;
        2)
            status_label="Pending Activation (activating at next epoch)"
            next_step="Activation is in progress. You will become Active at epoch ${epoch}. No action needed."
            ;;
        3)
            status_label="Active (participating in consensus)"
            next_step="Your validator is fully active. No action needed."
            ;;
        4)
            status_label="Pending Exit"
            next_step="Your validator is exiting. It will be removed from the committee at the next eligible epoch."
            ;;
        5)
            status_label="Exited"
            # unstake() is eligible from the epoch after the exit epoch.
            if [[ -n "$exit_epoch" ]]; then
                eligible=$(( 10#$exit_epoch + 1 ))
                next_step="Your validator exited at epoch ${exit_epoch}; unstake() becomes eligible at epoch ${eligible}."
                if [[ -z "$cur_epoch" ]]; then
                    next_step="${next_step} The current epoch was not read, so check it before calling unstake() to reclaim your TEL stake."
                elif (( 10#$cur_epoch >= eligible )); then
                    next_step="${next_step} That is now: the network is at epoch ${cur_epoch}, so you can call unstake() to reclaim your TEL stake."
                else
                    next_step="${next_step} That is not yet: the network is at epoch ${cur_epoch}, $(( eligible - 10#$cur_epoch )) epoch(s) to go."
                fi
            else
                next_step="Your validator has exited. unstake() becomes eligible from the epoch after its exit epoch; call it then to reclaim your TEL stake."
            fi
            ;;
        6)
            # Retiring moves the record to Any and sets isRetired, so Any + retired is
            # the normal retired tombstone and keeps the plain "Retired" label.
            if [[ "$retired" == "1" ]]; then
                status_label="Retired"
                next_step="This validator has been permanently retired."
            else
                status_label="Any (reserved status sentinel)"
                next_step="Contact the Telcoin Association for assistance."
            fi
            ;;
        *)
            status_label="Unknown (status code: ${status})"
            next_step="Contact the Telcoin Association for assistance."
            ;;
    esac
    if [[ "$retired" == "1" ]] && [[ "$status" != "6" ]]; then
        status_label="${status_label} (Retired)"
    fi

    # Display results
    if [[ "$status" -eq 3 ]]; then
        print_ok "ConsensusNFT: Found"
        print_ok "Status: ${status_label}"
    elif [[ "$status" -eq 0 ]] || [[ "$status" -eq 1 ]] || [[ "$status" -eq 2 ]]; then
        print_ok "ConsensusNFT: Found"
        print_warn "Status: ${status_label}"
    else
        print_warn "Status: ${status_label}"
    fi
    if [[ "$retired" == "1" ]]; then
        print_info "This validator is retired (isRetired is set on-chain): the address can never rejoin."
        print_info "Onboarding again needs new keys and a new ConsensusNFT."
    fi

    echo ""
    print_info "Next step:"
    echo "    ${next_step}"
    echo ""
    return 0
}

# check_validator_onchain_status <address> [rpc_url] — print the on-chain status
# report for an address. When the status cannot be read it says why, with one
# hint for each kind of failure: no answer (transport), rate limiting (HTTP 429),
# or an answer that did not decode (malformed). For an Exited validator it also
# reads the current epoch so the report can say whether unstake() is eligible.
# Returns 1 for a malformed address or an unreadable status, 0 when a report
# (including "No validator record found") was printed. rpc_url defaults to
# tn_local_rpc_url.
check_validator_onchain_status() {
    local validator_address="${1:-}" rpc_url="${2:-}"
    local out rc detail info cur_epoch

    [[ -n "$rpc_url" ]] || rpc_url="$(tn_local_rpc_url)"
    print_step "Checking validator on-chain status..."
    print_info "Address:  ${validator_address}"
    print_info "Contract: ${CONSENSUS_REGISTRY}"
    echo ""

    if [[ -z "$validator_address" ]] || [[ ! "$validator_address" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
        print_warn "Invalid validator address -- skipping on-chain check."
        return 1
    fi

    rc=0
    out="$(node_stake_status "$validator_address" "$rpc_url")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        detail="${out#unknown }"
        print_warn "Could not read the on-chain stake status from ${rpc_url} (${detail})."
        case "$detail" in
            transport*)
                print_info "Nothing answered. Check that the node is running and its RPC listens on that address, then run the check again."
                ;;
            "http 429"*)
                print_info "The RPC is rate limiting requests (HTTP 429). Wait a minute and try again, or query your own node instead."
                ;;
            "http 502"*|"http 503"*|"http 504"*)
                print_info "The RPC endpoint is unavailable (HTTP ${detail#http }); try again in a minute."
                ;;
            malformed*)
                print_info "The RPC answered, but not with a getValidator result. The node may still be syncing, or the URL is not a Telcoin Network RPC."
                ;;
            *)
                print_info "The RPC refused the call. Check the URL, then run the check again."
                ;;
        esac
        return 1
    fi
    cur_epoch=""
    if [[ "${out%% *}" == "5" ]]; then
        info="$(tn_epoch_info "$rpc_url" || true)"
        cur_epoch="${info%% *}"
        [[ "$cur_epoch" =~ ^[0-9]+$ ]] || cur_epoch=""
    fi
    print_validator_onchain_status "$validator_address" "$out" "" "$cur_epoch" || true
    return 0
}

# display_node_info <data_dir> <validator_address> — show node-info.yaml after key
# generation and the steps to become a validator. Step 3 reads the stake amount
# live (getCurrentStakeVersion, then stakeConfig) from the network RPC in
# RPC_URL, which select_network sets; with RPC_URL empty, or when the read
# fails, it prints the cast commands instead. The steps end with a pointer to
# prepare-stake.sh, which runs the checks once the node has synced.
display_node_info() {
    local data_dir="$1"
    local validator_address="$2"
    local node_info_file="${data_dir}/node-info.yaml"
    local export_cmd node_info_arg stake_rpc stake_out stake_rc stake_wei stake_ver stake_tel value_arg

    echo ""
    print_step "Node Identity Information"

    if [[ ! -f "$node_info_file" ]]; then
        print_warn "node-info.yaml not found at: ${node_info_file}"
        print_info "Key generation may not have completed successfully."
        return 1
    fi

    echo ""
    echo "  Your node-info.yaml has been generated at:"
    echo "    ${node_info_file}"
    echo ""
    echo "  Contents:"
    print_sep
    cat "$node_info_file"
    print_sep
    echo ""
    print_warn "BACK UP your node-info.yaml and node-keys/ directory now."
    print_warn "Lost keys cannot be recovered without the passphrase."
    echo ""
    print_info "Next steps to become an active validator:"
    echo ""
    echo "  Step 1: Request Governance Approval"
    echo "    Submit your ECDSA validator address to the Telcoin Association:"
    echo "    Address: ${validator_address}"
    echo "    Governance will verify off-chain and mint a ConsensusNFT to your address."
    echo ""
    echo "  Step 2: Verify you have received your ConsensusNFT"
    echo "    cast call ${CONSENSUS_REGISTRY} \\"
    echo "      \"balanceOf(address)(uint256)\" \\"
    echo "      ${validator_address} \\"
    echo "      --rpc-url <RPC_URL>"
    echo "    (Returns 1 if whitelisted, 0 if not)"
    echo ""
    echo "  Step 3: Check required stake amount"
    stake_rpc="${RPC_URL:-}"
    value_arg="<STAKE_AMOUNT_FROM_STEP_3>"
    stake_out="RPC_URL is not set"
    stake_rc=1
    if [[ -n "$stake_rpc" ]]; then
        stake_rc=0
        stake_out="$(tn_stake_amount_wei "$stake_rpc" 5)" || stake_rc=$?
    fi
    stake_wei=""
    stake_ver=""
    stake_tel=""
    if [[ "$stake_rc" -eq 0 ]]; then
        read -r stake_wei stake_ver _ <<<"$stake_out"
        stake_tel="$(tn_wei_to_tel "$stake_wei" || true)"
    fi
    if [[ -n "$stake_tel" ]]; then
        echo "    Required stake: ${stake_tel} TEL (${stake_wei} wei, stake version ${stake_ver}),"
        echo "    read from ${stake_rpc}."
        value_arg="$stake_wei"
    else
        echo "    Could not read the stake amount (${stake_out}). Read it with:"
        echo "    cast call ${CONSENSUS_REGISTRY} \\"
        echo "      \"getCurrentStakeVersion()(uint8)\" --rpc-url <RPC_URL>"
        echo "    cast call ${CONSENSUS_REGISTRY} \\"
        echo "      \"stakeConfig(uint8)(uint256,uint256,uint256,uint32)\" <VERSION> --rpc-url <RPC_URL>"
        echo "    (The first value stakeConfig returns is the stake amount in wei.)"
    fi
    echo ""
    echo "  Step 4: On this node, export the stake(bytes,(bytes)) calldata (reads only node-info.yaml)"
    # keytool asks for a passphrase source even though this export never reads the
    # key, and -q keeps its log line out of the output; both go before `keytool`.
    if [[ "${INSTALL_METHOD:-}" == "docker" ]]; then
        # As the node's container runs: the service account's uid:gid, never root.
        local ids
        ids="$(id -u "${SERVICE_USER:-telcoin}" 2>/dev/null):$(getent group "${SERVICE_GROUP:-telcoin}" 2>/dev/null | cut -d: -f3)"
        [[ "$ids" =~ ^[1-9][0-9]*:[1-9][0-9]*$ ]] || ids="<UID>:<GID>"
        export_cmd="docker run --rm --user ${ids} -v ${data_dir}:/home/nonroot/data:ro ${DOCKER_IMAGE:-<IMAGE>} telcoin -q --bls-passphrase-source no-passphrase keytool"; node_info_arg="/home/nonroot/data/node-info.yaml"
    else
        export_cmd="${BINARY_PATH:-telcoin-network} -q --bls-passphrase-source no-passphrase keytool"; node_info_arg="$node_info_file"
    fi
    echo "    ${export_cmd} export-staking-args \\"
    echo "      --node-info ${node_info_arg} --calldata"
    echo ""
    echo "  Step 5: From the machine holding your validator wallet, submit the stake"
    echo "    cast send ${CONSENSUS_REGISTRY} <CALLDATA_FROM_STEP_4> \\"
    echo "      --value ${value_arg} --from ${validator_address} \\"
    echo "      --ledger --rpc-url <RPC_URL>"
    echo "    (Use --trezor or --interactive instead of --ledger to match your wallet.)"
    echo ""
    echo "  Step 6: Wait for node to sync, then activate"
    echo "    cast send ${CONSENSUS_REGISTRY} \"activate()\" \\"
    echo "      --from ${validator_address} --ledger --rpc-url <RPC_URL>"
    echo ""
    echo "  Once the node has synced, prepare-stake.sh does Steps 2 to 4 for you: it checks"
    echo "  the whitelist, the stake amount and your balance, simulates the stake, and prints"
    echo "  the exact commands for Steps 5 and 6:"
    echo "    sudo bash prepare-stake.sh"
    echo ""
    echo "  Full staking guide: https://docs.telcoin.network/ (Staking section)"
    echo ""
}




# -----------------------------------------------------------------------------
# CORE-3: CREDENTIALS AND GENESIS HASH
# -----------------------------------------------------------------------------
#
# The BLS key passphrase reaches the node from a systemd credential. Two forms:
#   credential  <config dir>/bls-passphrase.cred, root 0600, encrypted with
#               systemd-creds (host key, plus the TPM when the host has one);
#               the unit loads it with LoadCredentialEncrypted=. Needs systemd
#               250 or later.
#   stdin       <config dir>/bls-passphrase, root 0600 plaintext, loaded with
#               LoadCredential= (older releases recorded this as loadcredential).
# Either way the start script feeds $CREDENTIALS_DIRECTORY/bls-passphrase to the
# node on stdin. The passphrase travels in TN_CRED_PASS, a plain shell variable
# that is never exported: printf (a builtin) writes it to systemd-creds' stdin.

readonly TN_CRED_NAME="bls-passphrase"
readonly TN_CRED_MIN_SYSTEMD=250      # systemd-creds, LoadCredentialEncrypted=
readonly TN_MAINNET_MIN_SYSTEMD=255   # the OS floor for a mainnet node (Ubuntu 24.04 or later; Ubuntu 26.04 recommended)
readonly TN_STDIN_MIN_SYSTEMD=247     # LoadCredential= (the stdin form)

# tn_systemd_version -- the running systemd's major version (systemctl --version).
# rc 1 and nothing printed when it cannot be read.
tn_systemd_version() {
    local v
    v="$(systemctl --version 2>/dev/null | awk 'NR == 1 { print $2; exit }')"
    v="${v%%[!0-9]*}"
    [[ "$v" =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "$((10#$v))"
}

# tn_creds_supported -- rc 0 when this host can hold an encrypted credential:
# systemd 250 or later and systemd-creds on PATH.
tn_creds_supported() {
    local v
    v="$(tn_systemd_version)" || return 1
    (( v >= TN_CRED_MIN_SYSTEMD )) || return 1
    command -v systemd-creds >/dev/null 2>&1
}

# tn_os_floor_check NETWORK [progress-fn] -- the systemd floor for a node. Every
# network needs 247 (LoadCredential=); mainnet needs TN_MAINNET_MIN_SYSTEMD
# (Ubuntu 24.04 ships 255) for the encrypted credential. Below 250 elsewhere it
# warns: the passphrase then stays in a root-only file. rc 0 ok, 1 refused.
tn_os_floor_check() {
    local net="${1:-}" fn="${2:-}" v
    if ! v="$(tn_systemd_version)"; then
        _tn_guard_say warn "Cannot read the systemd version (systemctl --version); the node needs systemd ${TN_STDIN_MIN_SYSTEMD} or later." "$fn"
        return 1
    fi
    if (( v < TN_STDIN_MIN_SYSTEMD )); then
        _tn_guard_say warn "systemd ${v} is too old: the node needs ${TN_STDIN_MIN_SYSTEMD} or later (Ubuntu 22.04 or later; Ubuntu 24.04 or later for mainnet; Ubuntu 26.04 recommended)." "$fn"
        return 1
    fi
    if [[ "$net" != "testnet" && "$net" != "devnet" ]] && (( v < TN_MAINNET_MIN_SYSTEMD )); then
        _tn_guard_say warn "systemd ${v} is below the mainnet floor (${TN_MAINNET_MIN_SYSTEMD}, Ubuntu 24.04 or later; Ubuntu 26.04 recommended): the BLS passphrase must be an encrypted credential there. Upgrade the OS and run setup again." "$fn"
        return 1
    fi
    if (( v < TN_CRED_MIN_SYSTEMD )); then
        _tn_guard_say warn "systemd ${v} cannot encrypt credentials (needs ${TN_CRED_MIN_SYSTEMD}; Ubuntu 24.04 ships 255): the BLS passphrase stays in a root-only file (${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}/bls-passphrase)." "$fn"
    fi
    return 0
}

# The three libraries systemd-creds loads to use a TPM2 (Ubuntu 24.04 and 26.04 package names).
# Without them `systemd-creds has-tpm2` answers partial and lists "-libraries".
TN_TPM_LIBS_PKGS="libtss2-esys-3.0.2-0t64 libtss2-rc0t64 libtss2-mu-4.0.1-0t64"

# tn_tpm2_libs_missing -- rc 0 when the TPM2 itself is there (no "-firmware" or "-driver")
# and only the libtss2 libraries are missing: has-tpm2's "-libraries" line, or, with no
# output, its exit status. That status is the bit mask of the missing parts (1 firmware,
# 2 driver, 4 system, 8 subsystem, 16 libraries), so it counts only with 16 set and 1 and 2
# clear. 126 (cannot execute), 127 (not found) and 128 or more (a signal) come from the
# shell, not from has-tpm2, and are not masks.
tn_tpm2_libs_missing() {
    local out="" rc=0
    command -v systemd-creds >/dev/null 2>&1 || return 1
    out="$(systemd-creds has-tpm2 2>/dev/null)" || rc=$?
    [[ $rc -ne 0 ]] || return 1
    case "$out" in
        *-firmware*|*-driver*) return 1 ;;
        *-libraries*) return 0 ;;
    esac
    [[ -z "$out" ]] && (( rc >= 16 && rc < 126 && (rc & 16) == 16 && (rc & 3) == 0 ))
}

# tn_tpm_libs_install -- install the three libraries with apt-get, quiet (the caller may sit
# inside $(...), so nothing goes to stdout), waiting for the apt and dpkg locks and retrying
# once after apt-get update. rc 1 when it cannot: not root, no apt-get, or a failed install.
# TN_TPM_LIBS_INSTALL=0 turns it off.
tn_tpm_libs_install() {
    [[ "${TN_TPM_LIBS_INSTALL:-1}" != "0" ]] || return 1
    command -v apt-get >/dev/null 2>&1 || return 1
    [[ "$(id -u 2>/dev/null)" == "0" ]] || return 1
    # shellcheck disable=SC2086
    if DEBIAN_FRONTEND=noninteractive apt-get install -y -q -o DPkg::Lock::Timeout=120 --no-install-recommends $TN_TPM_LIBS_PKGS >/dev/null 2>&1; then
        return 0
    fi
    apt-get update -q -o DPkg::Lock::Timeout=120 >/dev/null 2>&1 || true
    # shellcheck disable=SC2086
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q -o DPkg::Lock::Timeout=120 --no-install-recommends $TN_TPM_LIBS_PKGS >/dev/null 2>&1
}

# tn_tpm_libs_text -- the fix for a host with a TPM2 and no libraries.
tn_tpm_libs_text() {
    printf '%s' "systemd-creds cannot use this host's TPM2 because the libtss2 libraries are missing: install them with \"sudo apt-get install --no-install-recommends ${TN_TPM_LIBS_PKGS}\" and run this again. --allow-no-tpm is only for a host with no TPM2."
}

# tn_credential_key NETWORK -- the systemd-creds key for this host: host+tpm2 when
# `systemd-creds has-tpm2` reports a usable TPM, else host. When only the libtss2 libraries
# are missing it installs them first (tn_tpm_libs_install) and asks again. A host key alone
# is refused (rc 1) off testnet and devnet unless TN_ALLOW_NO_TPM=1 (--allow-no-tpm), and
# the refusal names the packages when they are the cause.
tn_credential_key() {
    local net="${1:-}" missing=0
    if systemd-creds has-tpm2 >/dev/null 2>&1; then
        printf 'host+tpm2\n'
        return 0
    fi
    if tn_tpm2_libs_missing; then
        missing=1
        print_info "TPM2 found but its libtss2 libraries are missing: installing ${TN_TPM_LIBS_PKGS}." >&2
        if tn_tpm_libs_install && systemd-creds has-tpm2 >/dev/null 2>&1; then
            printf 'host+tpm2\n'
            return 0
        fi
        print_warn "$(tn_tpm_libs_text)" >&2
    fi
    if [[ "$net" != "testnet" && "$net" != "devnet" && "${TN_ALLOW_NO_TPM:-0}" != "1" ]]; then
        [[ $missing -eq 1 ]] || print_warn "No usable TPM2 on this host: on mainnet the credential would rest on the host key alone. Pass --allow-no-tpm to accept that." >&2
        return 1
    fi
    printf 'host\n'
}

# tn_pcrs_ok LIST -- rc 0 for a PCR list systemd-creds takes: indexes 0-23
# joined by + or , (e.g. 7 or 0+7).
tn_pcrs_ok() {
    local list="${1:-}" p IFS='+,'
    [[ "$list" =~ ^[0-9]{1,2}([+,][0-9]{1,2})*$ ]] || return 1
    for p in $list; do
        (( 10#$p <= 23 )) || return 1
    done
    return 0
}

# _tn_cred_pass_plain -- rc 0 when TN_CRED_PASS is set, not empty and not
# exported; 1 when it is unset or empty; 2 (with a warning) when it is exported.
_tn_cred_pass_plain() {
    local decl
    decl="$(declare -p TN_CRED_PASS 2>/dev/null)" || return 1
    decl="${decl#declare -}"
    decl="${decl%% *}"
    if [[ "$decl" == *x* ]]; then
        print_warn "TN_CRED_PASS is exported; it must be a plain shell variable" >&2
        return 2
    fi
    [[ -n "${TN_CRED_PASS:-}" ]]
}

# _tn_cred_digest -- sha256 (hex) of TN_CRED_PASS plus a newline: what the
# credential must decrypt to.
_tn_cred_digest() {
    local d
    d="$(printf '%s\n' "$TN_CRED_PASS" | sha256sum)" || return 1  # passphrase-stdin-ok stdout is the sha256sum pipe
    printf '%s\n' "${d%% *}"
}

# tn_store_credential DEST KEY [PCRS] -- encrypt TN_CRED_PASS (plus a newline)
# with systemd-creds into DEST (root 0600): stdin to stdout into DEST.new through
# tn_write_root_file, decrypt it again and compare the sha256 digests, then rename
# it over DEST. KEY is host or host+tpm2; PCRS (host+tpm2 only) binds it to those
# PCRs. The value is never on a command line or in a file of its own: printf (a
# builtin) writes it into systemd-creds' stdin through a pipe, and the writer
# reads the ciphertext from a process substitution in this shell, so
# TN_INFLIGHT_TMP and TN_INFLIGHT_CRED (DEST.new) name what an EXIT trap must
# remove. DEST and DEST.new are checked before anything is encrypted. rc 0
# stored, 1 refused (nothing changed), 2 failed (DEST untouched, DEST.new gone).
tn_store_credential() {
    local dest="${1:-}" key="${2:-}" pcrs="${3:-}" new want got dir rc=0
    local -a opt
    _tn_cred_pass_plain 2>/dev/null || { print_warn "tn_store_credential: no passphrase to store (TN_CRED_PASS empty or exported)" >&2; return 1; }

    case "$key" in
        host|host+tpm2) ;;
        *) print_warn "tn_store_credential: unknown key '${key}' (host or host+tpm2)" >&2; return 1 ;;
    esac
    if [[ -n "$pcrs" ]] && { [[ "$key" != "host+tpm2" ]] || ! tn_pcrs_ok "$pcrs"; }; then
        print_warn "tn_store_credential: PCR binding '${pcrs}' needs a TPM and a list such as 7 or 0+7" >&2
        return 1
    fi
    [[ "$dest" == /* && "$dest" != */ ]] || { print_warn "tn_store_credential: '${dest}' is not an absolute file path" >&2; return 1; }
    new="${dest}.new"
    dir="${dest%/*}"
    [[ -n "$dir" ]] || dir=/
    if [[ -L "$dest" || -d "$dest" || -L "$new" || -d "$new" ]] || ! tn_root_dir_ok "$dir"; then
        print_warn "tn_store_credential: refusing ${dest}: it or ${new##*/} is a symlink or a directory, or ${dir} is not a root-owned, root-only-writable directory; nothing changed" >&2
        return 1
    fi
    command -v systemd-creds >/dev/null 2>&1 || { print_warn "tn_store_credential: systemd-creds is not installed" >&2; return 2; }
    opt=("--name=${TN_CRED_NAME}" "--with-key=${key}")
    [[ -n "$pcrs" ]] && opt+=("--tpm2-pcrs=${pcrs}")
    want="$(_tn_cred_digest)" || return 2
    TN_INFLIGHT_CRED="$new"
    # The substitution drops an inherited ERR trap: a caller running with errtrace
    # must not run its error handler in that subshell.
    tn_write_root_file "$new" 0600 < <(trap - ERR; printf '%s\n' "$TN_CRED_PASS" | systemd-creds encrypt "${opt[@]}" - - 2>/dev/null) || rc=$?  # passphrase-stdin-ok stdin of systemd-creds, a pipe
    if [[ $rc -ne 0 || ! -s "$new" ]]; then
        rm -f -- "$new" 2>/dev/null || true
        TN_INFLIGHT_CRED=""
        if [[ $rc -eq 1 ]]; then
            print_warn "tn_store_credential: writing ${new} was refused; nothing changed" >&2
            return 1
        fi
        print_warn "tn_store_credential: systemd-creds encrypt failed; nothing changed" >&2
        return 2
    fi
    got="$(systemd-creds decrypt "--name=${TN_CRED_NAME}" "$new" - 2>/dev/null | sha256sum)" || got=""
    got="${got%% *}"
    if [[ "$got" != "$want" ]]; then
        rm -f -- "$new" 2>/dev/null || true
        TN_INFLIGHT_CRED=""
        print_warn "tn_store_credential: the new credential does not decrypt to the passphrase; nothing changed" >&2
        return 2
    fi
    if ! mv -fT -- "$new" "$dest" 2>/dev/null; then
        rm -f -- "$new" 2>/dev/null || true
        TN_INFLIGHT_CRED=""
        print_warn "tn_store_credential: could not move the credential into place at ${dest}" >&2
        return 2
    fi
    TN_INFLIGHT_CRED=""
    return 0
}

# tn_has_embedded_passphrase UNIT -- rc 0 when UNIT writes the passphrase itself
# (an Environment= line or an inline docker -e holding TN_BLS_PASSPHRASE=), as
# units from before the start-script design did. Comment lines do not count.
tn_has_embedded_passphrase() {
    local unit="${1:-}"
    [[ -f "$unit" ]] || return 1
    TN_HEP_KEY="TN_BLS_PASSPHRASE=" awk '
        BEGIN { k = ENVIRON["TN_HEP_KEY"] }
        /^[ \t]*[#;]/ { next }
        index($0, k) { found = 1; exit }
        END { exit found ? 0 : 1 }' "$unit" 2>/dev/null
}

# _tn_unit_pass_read UNIT -- set TN_CRED_PASS (not exported) to the passphrase
# UNIT holds: Environment="TN_BLS_PASSPHRASE=..." (quoted or not) or an inline
# -e TN_BLS_PASSPHRASE=... . awk reads the unit and gets the key name from its
# environment; the value only ever crosses a pipe. A reference ($NAME) is not a
# value. rc 1 when there is no value, two different ones, or one holding a
# quote, backslash, $ or % (systemd would have changed it on the way).
_tn_unit_pass_read() {
    local unit="${1:-}" v
    [[ -f "$unit" && ! -L "$unit" ]] || return 1
    v="$(TN_UPR_KEY="TN_BLS_PASSPHRASE=" LC_ALL=C awk '
        BEGIN { k = ENVIRON["TN_UPR_KEY"]; n = 0; bad = 0; q = "\047"; dq = "\"" }
        /^[ \t]*[#;]/ { next }
        {
            line = $0
            while ((i = index(line, k)) > 0) {
                pre = (i > 1) ? substr(line, i - 1, 1) : ""
                rest = substr(line, i + length(k))
                if (pre == dq || pre == q) {
                    j = index(rest, pre)
                    if (j == 0) { bad = 1; break }
                    v = substr(rest, 1, j - 1)
                    line = substr(rest, j + 1)
                } else if (match(rest, /[ \t]/)) {
                    v = substr(rest, 1, RSTART - 1)
                    line = substr(rest, RSTART)
                } else {
                    v = rest
                    line = ""
                }
                if (substr(v, 1, 1) == "$") continue
                if (n == 0) { val = v; n = 1 } else if (v != val) { bad = 1 }
            }
        }
        END {
            if (bad || n == 0 || val == "" || val ~ /["\047\\$%]/) exit 1
            printf "%s", val
        }' "$unit" 2>/dev/null)" || return 1
    [[ -n "$v" ]] || return 1
    TN_CRED_PASS="$v"
    v=""
    return 0
}

# _tn_cred_plain_ok FILE -- rc 0 when FILE is a regular root-owned file (not a
# symlink): a stored plaintext passphrase this library may read.
_tn_cred_plain_ok() {
    [[ -f "${1:-}" && ! -L "${1:-}" && "$(stat -c %u -- "$1" 2>/dev/null)" == "0" ]]
}

# _tn_shred FILE... -- shred -u each regular FILE (best effort on SSDs, copy-on-
# write and cloud disks), then rm -f it; a symlink is unlinked, never followed.

_tn_shred() {
    local f
    for f in "$@"; do
        if [[ -L "$f" ]]; then
            rm -f -- "$f" 2>/dev/null || true
        elif [[ -f "$f" ]]; then
            if command -v shred >/dev/null 2>&1; then
                shred -u -- "$f" 2>/dev/null || true
            fi
            rm -f -- "$f" 2>/dev/null || true
        fi
    done
    return 0
}

# _tn_cred_old_copies SVC CONF [KEEP_PLAIN] -- print (one per line) the files that
# still hold the passphrase after a move: CONF/bls-passphrase (unless KEEP_PLAIN
# is 1: it is the new home), the TPM blobs, unit backups beside the unit or in
# the backup dir that contain TN_BLS_PASSPHRASE=, and passphrase-file backups in
# the backup dir.
_tn_cred_old_copies() {
    local svc="$1" conf="$2" keep="${3:-0}" udir bdir f
    udir="${TN_ROOT_PREFIX:-}/etc/systemd/system"
    bdir="${TN_BACKUP_DIR:-/var/backups/telcoin}"
    if [[ "$keep" != "1" ]]; then
        f="${TN_ROOT_PREFIX:-}${conf}/bls-passphrase"
        [[ -e "$f" || -L "$f" ]] && printf '%s\n' "$f"
    fi
    for f in "${TN_ROOT_PREFIX:-}${conf}/bls-tpm.pub" "${TN_ROOT_PREFIX:-}${conf}/bls-tpm.priv"; do
        [[ -e "$f" || -L "$f" ]] && printf '%s\n' "$f"
    done
    for f in "${udir}/${svc}".*bak* "${bdir}"/*; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        case "${f##*/}" in
            bls-passphrase*) printf '%s\n' "$f"; continue ;;
        esac
        grep -q 'TN_BLS_PASSPHRASE=' "$f" 2>/dev/null && printf '%s\n' "$f"
    done
    return 0
}

# _tn_cred_confirm SVC [progress-fn] -- rc 0 once SVC is active and its RPC
# answers (the node read its key), within TN_CRED_HEALTH_SECS (default 300).
_tn_cred_confirm() {
    local svc="$1" fn="${2:-}" url limit waited=0
    limit="${TN_CRED_HEALTH_SECS:-300}"
    [[ "$limit" =~ ^[0-9]{1,4}$ ]] || limit=300
    url="$(tn_local_rpc_url 2>/dev/null)" || url=""
    while :; do
        if systemctl is-active --quiet "$svc" 2>/dev/null && [[ -n "$url" ]] \
            && tn_rpc_call "$url" eth_chainId '[]' 5 >/dev/null 2>&1; then
            _tn_guard_say log "${svc} is running and answering RPC: it unlocked its key." "$fn"
            return 0
        fi
        (( waited < limit )) || break
        sleep 3
        waited=$(( waited + 3 ))
    done
    return 1
}

# _tn_meta_keep KEY -- print "1<value>" when KEY is in .node-meta, "0" when it is
# not (for _tn_meta_put). rc 2 when KEY is there more than once.
_tn_meta_keep() {
    local v rc=0
    v="$(meta_get "$1" 2>/dev/null)" || rc=$?
    case "$rc" in
        0) printf '1%s\n' "$v" ;;
        2) return 2 ;;
        *) printf '0\n' ;;
    esac
}

# _tn_meta_put KEY SAVED -- set KEY to the value _tn_meta_keep saved ("1<v>"), or
# remove it ("0").
_tn_meta_put() {
    local meta
    meta="$(node_meta_path 2>/dev/null)" || return 1
    if [[ "${2:0:1}" == "1" ]]; then
        meta_set "$1" "${2:1}" "$meta"
    else
        meta_unset "$1" "$meta"
    fi
}

# The files _tn_cred_switch may change, with their backups: path, backup ("-"
# when the file did not exist), sha256, mode, group. Filled by _tn_cred_save.
_TN_CS_PATH=()
_TN_CS_BAK=()
_TN_CS_SUM=()
_TN_CS_MODE=()
_TN_CS_GRP=()
# Where a passphrase move stands, for the EXIT traps (_tn_cred_on_exit): "" none;
# saving (backups being taken, nothing changed yet); written (files changed, no
# restart issued); restarting (the restart on the new files was issued);
# cleanup (the node came back; old copies are being shredded). With it: the
# service, config dir, whether the plaintext file stays (1), and the three
# .node-meta values to put back (_tn_meta_keep form).
_TN_CS_STATE=""
_TN_CS_SVC=""
_TN_CS_CONF=""
_TN_CS_KEEP=0
_TN_CS_META=()
# What _tn_cred_on_exit did, one sentence for the caller's last report.
TN_CRED_EXIT_MSG=""

# _tn_cred_save PATH -- record PATH for _tn_cred_restore, backing it up first
# when it exists (tn_backup_file). rc 1 when the backup failed.
_tn_cred_save() {
    local p="$1" out mg
    if [[ -f "$p" && ! -L "$p" ]]; then
        mg="$(stat -c '%a %G' -- "$p" 2>/dev/null)" || return 1
        out="$(tn_backup_file "$p" "${p##*/}")" || return 1
        _TN_CS_BAK+=("${out% *}")
        _TN_CS_SUM+=("${out##* }")
        _TN_CS_MODE+=("${mg% *}")
        _TN_CS_GRP+=("${mg#* }")
    elif [[ -e "$p" || -L "$p" ]]; then
        return 1
    else
        _TN_CS_BAK+=("-")
        _TN_CS_SUM+=("-")
        _TN_CS_MODE+=("-")
        _TN_CS_GRP+=("-")
    fi
    _TN_CS_PATH+=("$p")
}

# _tn_cred_restore -- put every saved file back (a file that did not exist is
# shredded); rc 1 when one could not be restored.
_tn_cred_restore() {
    local i rc=0
    for ((i = 0; i < ${#_TN_CS_PATH[@]}; i++)); do
        if [[ "${_TN_CS_BAK[$i]}" == "-" ]]; then
            _tn_shred "${_TN_CS_PATH[$i]}"
        else
            tn_restore_backup "${_TN_CS_BAK[$i]}" "${_TN_CS_SUM[$i]}" "${_TN_CS_PATH[$i]}" "${_TN_CS_MODE[$i]}" "${_TN_CS_GRP[$i]}" || rc=1
        fi
    done
    return "$rc"
}

# _tn_cred_drop_saved -- shred the backups _tn_cred_save made (they may hold the
# passphrase) and forget them.
_tn_cred_drop_saved() {
    local b
    for b in ${_TN_CS_BAK[@]+"${_TN_CS_BAK[@]}"}; do
        [[ "$b" == "-" ]] || _tn_shred "$b"
    done
    _TN_CS_PATH=(); _TN_CS_BAK=(); _TN_CS_SUM=(); _TN_CS_MODE=(); _TN_CS_GRP=()
}

# _tn_cred_meta_back -- put the three .node-meta keys back as _TN_CS_META saved them.
_tn_cred_meta_back() {
    _tn_meta_put PASSPHRASE_METHOD "${_TN_CS_META[0]:-0}" || true
    _tn_meta_put CREDENTIAL_KEY "${_TN_CS_META[1]:-0}" || true
    _tn_meta_put CREDENTIAL_PCRS "${_TN_CS_META[2]:-0}" || true
}

# _tn_cred_finish SVC CONF KEEP -- after the node came back on the new delivery:
# shred every old copy of the passphrase (_tn_cred_old_copies), the backups, and
# the start wrapper an older release ran (${DEFAULT_INSTALL_DIR}/start-SVC.sh,
# nothing runs it any more).
_tn_cred_finish() {
    local svc="$1" conf="$2" keep="${3:-0}" f
    while IFS= read -r f; do
        [[ -n "$f" ]] && _tn_shred "$f"
    done < <(_tn_cred_old_copies "$svc" "$conf" "$keep")
    _tn_cred_drop_saved
    f="${TN_ROOT_PREFIX:-}${DEFAULT_INSTALL_DIR:-/opt/telcoin}/start-${svc}.sh"
    if [[ -f "$f" || -L "$f" ]] \
        && ! grep -qF -- "start-${svc}.sh" "${TN_ROOT_PREFIX:-}/etc/systemd/system/${svc}.service" 2>/dev/null; then
        rm -f -- "$f" 2>/dev/null || true
    fi
    return 0
}

# _tn_cred_on_exit -- for the EXIT traps (tn_remove_inflight_tmp calls it): finish
# or undo the passphrase move _tn_cred_switch was in when the run was stopped, and
# set TN_CRED_EXIT_MSG to what was done. Before any write the backups are
# shredded; after the writes and before the restart every file and .node-meta key
# goes back (daemon-reload; no restart); after the restart was issued the new
# files stay and the backups are kept and named; after the node came back the
# old copies are shredded. Never fails.
_tn_cred_on_exit() {
    local st="${_TN_CS_STATE:-}"
    _TN_CS_STATE=""
    TN_CRED_EXIT_MSG=""
    case "$st" in
        saving)
            _tn_cred_drop_saved
            TN_CRED_EXIT_MSG="stopped before the passphrase move changed anything; nothing was changed"
            ;;
        written)
            _tn_cred_meta_back
            if _tn_cred_restore; then
                systemctl daemon-reload >/dev/null 2>&1 || true
                _tn_cred_drop_saved
                TN_CRED_EXIT_MSG="stopped during the passphrase move, before the restart: every file it changed and .node-meta are back as they were"
            else
                systemctl daemon-reload >/dev/null 2>&1 || true
                TN_CRED_EXIT_MSG="stopped during the passphrase move, before the restart, and putting the files back failed: restore them from the backups (root only): ${_TN_CS_BAK[*]}"
            fi
            ;;
        restarting)
            TN_CRED_EXIT_MSG="stopped after ${_TN_CS_SVC} was restarted on the new passphrase delivery, before it was confirmed: the new files stay; the previous ones are kept (root only): ${_TN_CS_BAK[*]}. Check journalctl -u ${_TN_CS_SVC}, then run sudo ./edit-config.sh --migrate-credential again to shred the old copies"
            ;;
        cleanup)
            _tn_cred_finish "$_TN_CS_SVC" "$_TN_CS_CONF" "$_TN_CS_KEEP"
            TN_CRED_EXIT_MSG="stopped after the passphrase move completed: ${_TN_CS_SVC} runs on the new delivery and the old copies were shredded"
            ;;
    esac
    return 0
}

# _tn_cred_switch TARGET KEY PCRS [progress-fn] [RESTART] -- move the installed node to the
# passphrase in TN_CRED_PASS: TARGET credential (encrypted with KEY, bound to PCRS
# when given) or stdin (a root 0600 file, for hosts below systemd 250). When the
# node will restart, the committee guard runs first, before anything is written.
# Backs up the unit, start script, node.env and both passphrase files; stores the
# passphrase; records PASSPHRASE_METHOD, CREDENTIAL_KEY and CREDENTIAL_PCRS;
# re-renders the unit and start script (old inline and embedded-passphrase units
# included, tn_rerender_node_launch); reloads systemd; waits for the restart
# window; restarts and confirms the node unlocked its key; then shreds every old
# copy of the passphrase, the backups and an older release's start wrapper. When
# the restart does not come up, every file and .node-meta key goes back and the
# node restarts on them (no window wait). RESTART no skips the guard, the wait
# and the restart: the new files take effect at the next start; the default
# (auto) is no for a node that is not running and yes otherwise. _TN_CS_STATE
# tracks the steps for the EXIT traps (_tn_cred_on_exit). The caller holds the
# update lock. rc 0 done, 1 refused (nothing changed), 2 failed and rolled back, 3
# the rollback restart failed too (the backups stay; their paths are printed).
_tn_cred_switch() {
    local target="$1" key="$2" pcrs="$3" fn="${4:-}" restart="${5:-auto}" svc conf form p="" rc=0 keep=0 plain
    # shellcheck disable=SC2034 # read by tn_rerender_node_launch (dynamic scope)
    local m_method m_key m_pcrs PASSPHRASE_METHOD="$1" _TN_RERENDER_LEGACY=1
    svc="$(tn_resolve_service 2>/dev/null)" || { _tn_guard_say warn "No node service found." "$fn"; return 1; }
    conf="${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}"
    if [[ "$restart" == "auto" ]]; then
        restart=no
        systemctl is-active --quiet "$svc" 2>/dev/null && restart=yes
    fi
    if [[ "$target" != "credential" && "$(tn_detect_network 2>/dev/null || true)" != "testnet" && "$(meta_get NETWORK 2>/dev/null || true)" != "devnet" ]]; then
        _tn_guard_say warn "Off testnet and devnet the passphrase is kept only as an encrypted credential (systemd ${TN_CRED_MIN_SYSTEMD} or later; Ubuntu 24.04 ships 255); nothing changed." "$fn"
        return 1
    fi
    m_method="$(_tn_meta_keep PASSPHRASE_METHOD)" || p=PASSPHRASE_METHOD
    m_key="$(_tn_meta_keep CREDENTIAL_KEY)" || p=CREDENTIAL_KEY
    m_pcrs="$(_tn_meta_keep CREDENTIAL_PCRS)" || p=CREDENTIAL_PCRS
    if [[ -n "$p" ]]; then
        _tn_guard_say warn "${p} is set more than once in .node-meta; remove the extra lines first." "$fn"
        return 1
    fi
    # The committee guard before the first write: a refusal changes nothing.
    if [[ "$restart" == "yes" ]] && ! tn_committee_down_guard "" "$fn"; then
        _tn_guard_say warn "Restarting ${svc} now would put the committee's quorum at risk; nothing was changed (TN_ALLOW_QUORUM_RISK=1 overrides)." "$fn"
        return 1
    fi
    form=source
    [[ "$(meta_get INSTALL_METHOD 2>/dev/null || true)" == "docker" ]] && form=docker
    [[ "$target" == "stdin" ]] && keep=1
    _tn_cred_drop_saved
    _TN_CS_SVC="$svc"
    _TN_CS_CONF="$conf"
    _TN_CS_KEEP="$keep"
    _TN_CS_META=("$m_method" "$m_key" "$m_pcrs")
    _TN_CS_STATE=saving
    for p in "/etc/systemd/system/${svc}.service" "$(tn_start_script_path "$form")" "${conf}/node.env" \
        "${conf}/bls-passphrase.cred" "${conf}/bls-passphrase"; do
        if ! _tn_cred_save "${TN_ROOT_PREFIX:-}${p}"; then
            _tn_cred_drop_saved
            _TN_CS_STATE=""
            _tn_guard_say warn "Could not back up ${p}; nothing changed." "$fn"
            return 1
        fi
    done
    # 1. The passphrase in its new form.
    _TN_CS_STATE=written
    if [[ "$target" == "credential" ]]; then
        tn_store_credential "${TN_ROOT_PREFIX:-}${conf}/bls-passphrase.cred" "$key" "$pcrs" || rc=$?
    else
        plain="${TN_ROOT_PREFIX:-}${conf}/bls-passphrase"
        tn_write_root_file "$plain" 0600 < <(trap - ERR; printf '%s\n' "$TN_CRED_PASS") || rc=$?  # passphrase-stdin-ok stdin of the root writer, a pipe
    fi
    if [[ $rc -ne 0 ]]; then
        _tn_cred_restore || true
        _tn_cred_drop_saved
        _TN_CS_STATE=""
        _tn_guard_say warn "Could not store the passphrase; nothing changed." "$fn"
        [[ $rc -eq 1 ]] && return 1
        return 2
    fi
    # 2. Record the method; render the unit and start script for it.
    if [[ "$target" == "credential" ]]; then
        _tn_meta_put PASSPHRASE_METHOD 1credential && _tn_meta_put CREDENTIAL_KEY "1${key}" \
            && _tn_meta_put CREDENTIAL_PCRS "$([[ -n "$pcrs" ]] && printf '1%s' "$pcrs" || printf 0)" || rc=2
    else
        _tn_meta_put PASSPHRASE_METHOD 1stdin && _tn_meta_put CREDENTIAL_KEY 0 && _tn_meta_put CREDENTIAL_PCRS 0 || rc=2
    fi
    [[ $rc -eq 0 ]] && { tn_rerender_node_launch "" "$fn" || rc=$?; }
    [[ $rc -eq 0 ]] && { systemctl daemon-reload >/dev/null 2>&1 || rc=2; }
    if [[ $rc -ne 0 ]]; then
        _tn_cred_meta_back
        _tn_cred_restore || true
        systemctl daemon-reload >/dev/null 2>&1 || true
        _tn_cred_drop_saved
        _TN_CS_STATE=""
        _tn_guard_say warn "The passphrase delivery of ${svc} was not changed." "$fn"
        [[ $rc -eq 1 ]] && return 1
        return 2
    fi
    # 3. A stopped node takes the new files at its next start.
    if [[ "$restart" == "no" ]]; then
        _TN_CS_STATE=cleanup
        _tn_cred_finish "$svc" "$conf" "$keep"
        _TN_CS_STATE=""
        _tn_guard_say log "${svc} is stopped: the new passphrase delivery takes effect when it starts." "$fn"
        return 0
    fi
    # 4. The restart window, the committee guard again (the wait can last up to
    # TN_EPOCH_WAIT_MAX), then the restart. A refusal now puts every file back.
    tn_wait_restart_window "$(tn_local_rpc_url 2>/dev/null || true)" "$fn" || true
    if ! tn_committee_down_guard "" "$fn"; then
        _tn_cred_meta_back
        _tn_cred_restore || true
        systemctl daemon-reload >/dev/null 2>&1 || true
        _tn_cred_drop_saved
        _TN_CS_STATE=""
        _tn_guard_say warn "Restarting ${svc} after the epoch wait would put the committee's quorum at risk; the passphrase delivery was not changed (TN_ALLOW_QUORUM_RISK=1 overrides)." "$fn"
        return 1
    fi
    _TN_CS_STATE=restarting
    if systemctl restart "$svc" >/dev/null 2>&1 && _tn_cred_confirm "$svc" "$fn"; then
        # 5. Done: every old copy of the passphrase goes, then the backups.
        _TN_CS_STATE=cleanup
        _tn_cred_finish "$svc" "$conf" "$keep"
        _TN_CS_STATE=""
        if id -nG "${SERVICE_USER:-telcoin}" 2>/dev/null | tr ' ' '\n' | grep -qx tss; then
            gpasswd -d "${SERVICE_USER:-telcoin}" tss >/dev/null 2>&1 || true
        fi
        if [[ "$target" == "credential" ]]; then
            _tn_guard_say log "${svc} reads its passphrase from the encrypted credential ${conf}/bls-passphrase.cred (${key}${pcrs:+, PCRs ${pcrs}}). Old copies were shredded (shred is best effort on SSDs, copy-on-write and cloud disks)." "$fn"
        else
            _tn_guard_say log "${svc} reads its passphrase from ${conf}/bls-passphrase (root only). Old copies were shredded (shred is best effort on SSDs, copy-on-write and cloud disks)." "$fn"
        fi
        return 0
    fi
    _tn_guard_say warn "${svc} did not come back with the new passphrase delivery; restoring its previous files." "$fn"
    _tn_cred_meta_back
    rc=0
    _tn_cred_restore || rc=3
    systemctl daemon-reload >/dev/null 2>&1 || true
    if [[ $rc -eq 0 ]] && systemctl restart "$svc" >/dev/null 2>&1 && _tn_cred_confirm "$svc" "$fn"; then
        _tn_cred_drop_saved
        _TN_CS_STATE=""
        return 2
    fi
    _TN_CS_STATE=""
    _tn_guard_say warn "${svc} did not come back on its previous files either. Backups (root only): ${_TN_CS_BAK[*]}" "$fn"
    return 3
}

# _tn_cred_mainnet_floor NETWORK [progress-fn] -- rc 1 (with the reason) when
# NETWORK is not testnet or devnet and systemd is below TN_MAINNET_MIN_SYSTEMD:
# a mainnet node keeps its credential on the OS floor setup requires.
_tn_cred_mainnet_floor() {
    local net="${1:-}" fn="${2:-}" v
    [[ "$net" == "testnet" || "$net" == "devnet" ]] && return 0
    v="$(tn_systemd_version 2>/dev/null)" || v=0
    (( v >= TN_MAINNET_MIN_SYSTEMD )) && return 0
    _tn_guard_say warn "systemd ${v} is below the mainnet floor (${TN_MAINNET_MIN_SYSTEMD}, Ubuntu 24.04 or later; Ubuntu 26.04 recommended); upgrade the OS first. Nothing changed." "$fn"
    return 1
}

# tn_migrate_credential [progress-fn] -- move the installed node's passphrase to
# the encrypted credential (_tn_cred_switch): from TN_CRED_PASS when the caller
# set it (a plain variable: an operator who typed it), else from a unit that
# embeds it (tn_migrate_embedded_passphrase), else from <config dir>/bls-passphrase.
# The key is tn_credential_key's choice (TN_ALLOW_NO_TPM=1 accepts host alone on
# mainnet); TN_BIND_PCRS binds it to PCRs. The caller holds the update lock. rc 0
# done (or already done), 1 refused (systemd below 250, or below
# TN_MAINNET_MIN_SYSTEMD off testnet and devnet, no systemd-creds, no stored
# passphrase, one with a line break or edge whitespace, no TPM on mainnet), 2
# failed and rolled back, 3 the rollback failed too.
tn_migrate_credential() {
    local fn="${1:-}" v svc conf unit plain method net key rc=0 cr=$'\r'
    if ! tn_creds_supported; then
        v="$(tn_systemd_version 2>/dev/null)" || v="unknown"
        _tn_guard_say warn "systemd ${v} cannot encrypt credentials (systemd ${TN_CRED_MIN_SYSTEMD} with systemd-creds, Ubuntu 24.04 or later, is needed); nothing changed." "$fn"
        return 1
    fi
    svc="$(tn_resolve_service 2>/dev/null)" || { _tn_guard_say warn "No node service found." "$fn"; return 1; }
    conf="${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}"
    unit="${TN_ROOT_PREFIX:-}/etc/systemd/system/${svc}.service"
    plain="${TN_ROOT_PREFIX:-}${conf}/bls-passphrase"
    net="$(tn_detect_network 2>/dev/null)" || net=""
    _tn_cred_mainnet_floor "$net" "$fn" || return 1
    if tn_has_embedded_passphrase "$unit"; then
        tn_migrate_embedded_passphrase "$unit" "$fn"
        return $?
    fi
    method="$(meta_get PASSPHRASE_METHOD 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        _tn_guard_say warn "PASSPHRASE_METHOD is set more than once in .node-meta; remove the extra lines first." "$fn"
        return 1
    fi
    if [[ "$method" == "credential" && -f "${TN_ROOT_PREFIX:-}${conf}/bls-passphrase.cred" && ! -e "$plain" ]]; then
        _tn_guard_say log "${svc} already reads its passphrase from the encrypted credential." "$fn"
        return 0
    fi
    rc=0
    _tn_cred_pass_plain || rc=$?
    [[ $rc -eq 2 ]] && return 1
    if [[ $rc -ne 0 ]]; then
        if ! _tn_cred_plain_ok "$plain"; then
            _tn_guard_say warn "No stored passphrase to move (${conf}/bls-passphrase is missing or not a root-owned file); type it instead: sudo ./edit-config.sh --migrate-credential" "$fn"
            return 1
        fi
        if ! _tn_passfile_trim_safe "$plain"; then
            _tn_guard_say warn "${conf}/bls-passphrase has more than one line or ends in whitespace; change the passphrase with edit-config.sh first." "$fn"
            return 1
        fi
        TN_CRED_PASS=""
        IFS= read -r TN_CRED_PASS < "$plain" || true
        TN_CRED_PASS="${TN_CRED_PASS%"$cr"}"
    fi
    if ! tn_passphrase_ok "$TN_CRED_PASS"; then
        TN_CRED_PASS=""
        _tn_guard_say warn "The passphrase is empty, holds a line break, or starts or ends with whitespace, which the credential cannot carry; change it with edit-config.sh first." "$fn"
        return 1
    fi
    if ! key="$(tn_credential_key "$net")"; then
        TN_CRED_PASS=""
        return 1
    fi
    rc=0
    _tn_cred_switch credential "$key" "${TN_BIND_PCRS:-}" "$fn" || rc=$?
    TN_CRED_PASS=""
    return "$rc"
}


# tn_migrate_embedded_passphrase UNIT [progress-fn] -- move a unit that embeds the
# passphrase (tn_has_embedded_passphrase) to the current unit and start script,
# with the value stored as the encrypted credential, or on hosts below systemd 250
# (testnet only) as a root 0600 file. The value is read by awk from the unit
# (_tn_unit_pass_read) unless the caller set TN_CRED_PASS; it never reaches a
# command line. Every unit backup holding TN_BLS_PASSPHRASE= is shredded after
# the node came back. rc as tn_migrate_credential; rc 0 also when UNIT embeds
# nothing.
tn_migrate_embedded_passphrase() {
    local unit="${1:-}" fn="${2:-}" net key="" target=stdin rc=0
    if ! tn_has_embedded_passphrase "$unit"; then
        _tn_guard_say log "${unit} does not hold a passphrase." "$fn"
        return 0
    fi
    _tn_cred_pass_plain || rc=$?
    [[ $rc -eq 2 ]] && return 1
    if [[ $rc -ne 0 ]] && ! _tn_unit_pass_read "$unit"; then
        _tn_guard_say warn "The passphrase in ${unit} cannot be read back as one plain value; type it instead: sudo ./edit-config.sh --migrate-credential" "$fn"
        return 1
    fi
    rc=0
    if ! tn_passphrase_ok "$TN_CRED_PASS"; then
        TN_CRED_PASS=""
        _tn_guard_say warn "The passphrase in ${unit} starts or ends with whitespace, which the new delivery would cut; change it with edit-config.sh option 5 after typing it: sudo ./edit-config.sh --migrate-credential" "$fn"
        return 1
    fi
    net="$(tn_detect_network 2>/dev/null)" || net=""
    if ! _tn_cred_mainnet_floor "$net" "$fn"; then
        TN_CRED_PASS=""
        return 1
    fi
    if tn_creds_supported; then
        target=credential
        if ! key="$(tn_credential_key "$net")"; then
            TN_CRED_PASS=""
            return 1
        fi
    fi
    _tn_cred_switch "$target" "$key" "${TN_BIND_PCRS:-}" "$fn" || rc=$?
    TN_CRED_PASS=""
    return "$rc"
}

# tn_host_audit -- print a summary of host hardening for the node, one
# "ok|warn|info  text" line per fact: systemd version against the floor, how the
# BLS passphrase is stored (method, key, files; never the value), TPM2 presence,
# a dm-crypt layer under the data and config dirs, core dumps (LimitCORE= of the
# unit, fs.suid_dumpable, kernel.core_pattern), kernel.yama.ptrace_scope and
# the host baseline (tn_host_baseline_status: auditd rules, AIDE baseline).
# rc 0 when nothing warned, 1 otherwise. Reads only.
tn_host_audit() {
    local warn=0 v meta method key svc unit conf data cred plain d src types s pat
    conf="${TN_ROOT_PREFIX:-}${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}"
    meta="$(node_meta_path 2>/dev/null)" || meta=""
    _tn_audit_say() {
        [[ "$1" == "warn" ]] && warn=1
        printf '%-5s %s\n' "$1" "$2"
    }
    if v="$(tn_systemd_version)"; then
        if (( v >= TN_CRED_MIN_SYSTEMD )); then
            _tn_audit_say ok "systemd ${v} (encrypted credentials supported)"
        else
            _tn_audit_say warn "systemd ${v}: below ${TN_CRED_MIN_SYSTEMD}, no encrypted credentials (mainnet needs Ubuntu 24.04 or later)"
        fi
    else
        _tn_audit_say warn "systemd version unknown"
    fi
    method="$(meta_get PASSPHRASE_METHOD "$meta" 2>/dev/null)" || method=""
    key="$(meta_get CREDENTIAL_KEY "$meta" 2>/dev/null)" || key=""
    cred="${conf}/bls-passphrase.cred"
    plain="${conf}/bls-passphrase"
    case "$method" in
        credential) _tn_audit_say ok "BLS passphrase: encrypted credential (${key:-key not recorded})" ;;
        stdin|loadcredential) _tn_audit_say warn "BLS passphrase: plaintext root-only file; encrypt it with edit-config.sh --migrate-credential" ;;
        tpm) _tn_audit_say warn "BLS passphrase: sealed with the old TPM method; move it with edit-config.sh --migrate-credential" ;;
        "") _tn_audit_say info "BLS passphrase: no PASSPHRASE_METHOD recorded (no node installed?)" ;;
        *) _tn_audit_say warn "BLS passphrase: unknown PASSPHRASE_METHOD" ;;
    esac
    if [[ -e "$cred" ]]; then
        s="$(stat -c '%U:%G %a' -- "$cred" 2>/dev/null || true)"
        if [[ "$s" == "root:root 600" && ! -L "$cred" ]]; then
            _tn_audit_say ok "${cred} root:root 600"
        else
            _tn_audit_say warn "${cred} is ${s:-unreadable} (expected root:root 600)"
        fi
    fi
    if [[ -e "$plain" && "$method" == "credential" ]]; then
        _tn_audit_say warn "${plain} still exists beside the credential; edit-config.sh --migrate-credential shreds it"
    fi
    if [[ -e "${conf}/bls-tpm.pub" || -e "${conf}/bls-tpm.priv" ]]; then
        _tn_audit_say warn "old TPM sealed blobs in ${conf}; edit-config.sh --migrate-credential removes them"
    fi
    svc="$(tn_resolve_service 2>/dev/null)" || svc=""
    unit="${TN_ROOT_PREFIX:-}/etc/systemd/system/${svc:-telcoin}.service"
    if [[ -n "$svc" ]] && tn_has_embedded_passphrase "$unit"; then
        _tn_audit_say warn "${unit} holds the passphrase; run edit-config.sh --migrate-credential"
    fi
    if command -v systemd-creds >/dev/null 2>&1 && systemd-creds has-tpm2 >/dev/null 2>&1; then
        _tn_audit_say ok "TPM2 usable by systemd-creds"
    else
        if tn_tpm2_libs_missing; then
            _tn_audit_say warn "TPM2 present but the libtss2 libraries are missing: sudo apt-get install --no-install-recommends ${TN_TPM_LIBS_PKGS}"
        else
            _tn_audit_say info "no usable TPM2 (credentials rest on the host key)"
        fi
    fi
    data="$(meta_get DATA_DIR "$meta" 2>/dev/null)" || data=""
    data="${data:-$DEFAULT_DATA_DIR}"
    for d in "$data" "${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}"; do
        [[ -d "$d" ]] || continue
        src="$(findmnt -n -o SOURCE --target "$d" 2>/dev/null | head -n 1)"
        types=""
        [[ "$src" == /dev/* ]] && types="$(lsblk -s -n -o TYPE -- "$src" 2>/dev/null | tr '\n' ' ')"
        case " $types " in
            *" crypt "*) _tn_audit_say ok "${d}: on an encrypted (dm-crypt) device" ;;
            *) _tn_audit_say info "${d}: no dm-crypt layer seen (${src:-unknown}); cloud disk encryption is not visible from the host" ;;
        esac
    done
    if [[ -n "$svc" ]]; then
        v="$(systemctl show -p LimitCORE --value "$svc" 2>/dev/null || true)"
        if [[ "$v" == "0" ]]; then
            _tn_audit_say ok "${svc}: core dumps off (LimitCORE=0)"
        else
            _tn_audit_say warn "${svc}: LimitCORE=${v:-unknown} (expected 0)"
        fi
    fi
    v="$(cat /proc/sys/fs/suid_dumpable 2>/dev/null || true)"
    if [[ "$v" == "0" ]]; then
        _tn_audit_say ok "fs.suid_dumpable = 0"
    else
        _tn_audit_say warn "fs.suid_dumpable = ${v:-unknown} (0 keeps setuid and credential-changing processes from dumping core)"
    fi
    pat="$(cat /proc/sys/kernel/core_pattern 2>/dev/null || true)"
    _tn_audit_say info "kernel.core_pattern = ${pat:-unknown}"
    v="$(cat /proc/sys/kernel/yama/ptrace_scope 2>/dev/null || true)"
    case "$v" in
        1|2|3) _tn_audit_say ok "kernel.yama.ptrace_scope = ${v}" ;;
        *) _tn_audit_say warn "kernel.yama.ptrace_scope = ${v:-unavailable} (1 or higher keeps processes from tracing the node)" ;;
    esac
    tn_host_baseline_status || warn=1
    unset -f _tn_audit_say
    return "$warn"
}

# -----------------------------------------------------------------------------
# Host baseline: auditd watches and an AIDE baseline (setup-node.sh --host-baseline)
# -----------------------------------------------------------------------------
# Opt-in. auditd watches the node keys (read, write, execute, attribute change),
# the config dir and the node unit (write, attribute change). AIDE keeps a
# baseline of the node's installed files in a config and a database of its own:
# the Debian AIDE config (/etc/aide/aide.conf, from aide-common) selects the
# whole file system, so a drop-in there could only add to a full scan. Neither
# file is in /etc/aide/aide.conf.d, so a system-wide AIDE setup never reads
# them. .node-meta HOST_BASELINE=true marks a host with all of it in place;
# update-node and edit-config make the baseline again after a successful apply,
# remove-node removes it. The paths are host paths; TN_ROOT_PREFIX is put in
# front only where a file is read or written.
readonly TN_HB_AUDIT_RULES="/etc/audit/rules.d/telcoin-node.rules"
readonly TN_HB_AIDE_CONF="/etc/aide/telcoin-node.conf"
readonly TN_HB_AIDE_DB="/var/lib/aide/telcoin-node.db"

# _tn_hb_say LEVEL MSG [FN] -- report a host-baseline step: FN LEVEL MSG when FN
# is a function (the scripts' step|log|warn printers), else print_step,
# print_warn or print_info. Never fails.
_tn_hb_say() {
    if [[ -n "${3:-}" ]] && declare -F "$3" >/dev/null 2>&1; then
        "$3" "$1" "$2" || true
        return 0
    fi
    case "$1" in
        step) print_step "$2" ;;
        warn) print_warn "$2" ;;
        *)    print_info "$2" ;;
    esac
    return 0
}

# _tn_hb_path_ok PATH -- rc 0 when PATH is absolute, holds only letters, digits
# and . _ / -, and has no "." or ".." component: the audit rules and the AIDE
# config are line based and AIDE reads its paths as regular expressions.
_tn_hb_path_ok() {
    [[ "${1:-}" =~ ^/[A-Za-z0-9._/-]*$ ]] || return 1
    case "/${1}/" in
        */./*|*/../*) return 1 ;;
    esac
    return 0
}

# _tn_hb_re PATH -- PATH as an AIDE regular expression (each "." escaped; the
# other characters _tn_hb_path_ok lets through stand for themselves).
_tn_hb_re() {
    printf '%s\n' "$1" | sed 's/\./\\./g'
}

# _tn_hb_rules_text DATA_DIR CONFIG_DIR UNIT -- the audit rules file.
_tn_hb_rules_text() {
    printf '%s\n' \
        "## Telcoin node host baseline (setup-node.sh --host-baseline); remove-node.sh removes this file." \
        "-w ${1}/node-keys -p rwxa -k telcoin-keys" \
        "-w ${2} -p wa -k telcoin-config" \
        "-w ${3} -p wa -k telcoin-unit"
}

# _tn_hb_aide_text UNIT [BINARY] -- the AIDE config: the install dir, the start
# scripts, the config dir and the unit (BINARY too, when the node binary lives
# outside the install dir). Left out: the passphrase file and credential, the
# Alloy ingest token (they change when rotated) and the temp files of the root
# writers. Rules are anchored, so /opt/telcoin does not take in /opt/telcoin-source.
_tn_hb_aide_text() {
    local inst conf libexec unit bin=""
    inst="$(_tn_hb_re "$DEFAULT_INSTALL_DIR")"
    conf="$(_tn_hb_re "$DEFAULT_CONFIG_DIR")"
    libexec="$(_tn_hb_re /usr/local/libexec/telcoin)"
    unit="$(_tn_hb_re "$1")"
    if [[ -n "${2:-}" ]]; then
        bin="$(_tn_hb_re "$2")"
    fi
    printf '%s\n' \
        "# Telcoin node host baseline (setup-node.sh --host-baseline); remove-node.sh removes this file." \
        "# Check the node's files against the baseline: sudo aide --config=${TN_HB_AIDE_CONF} --check" \
        "database_in=file:${TN_HB_AIDE_DB}" \
        "database_out=file:${TN_HB_AIDE_DB}.new" \
        "gzip_dbout=no" \
        "report_url=stdout" \
        "TnNode = p+u+g+ftype+n+s+l+sha256+sha512" \
        "${inst}(/|\$) TnNode" \
        "${libexec}(/|\$) TnNode" \
        "${conf}(/|\$) TnNode" \
        "!${conf}/(.*/)?bls-passphrase(\\.cred)?(\\.new)?\$" \
        "!${conf}/alloy/ingest-token\$" \
        "!${conf}/(.*/)?\\.tn\\.[^/]*\$" \
        "=${unit}\$ TnNode"
    if [[ -n "$bin" ]]; then
        printf '%s\n' "=${bin}\$ TnNode"
    fi
}

# _tn_hb_rules_loaded -- rc 0 when the kernel has the telcoin-keys watch loaded
# (auditctl -l; needs root).
_tn_hb_rules_loaded() {
    local out=""
    out="$(auditctl -l 2>/dev/null)" || return 1
    [[ "$out" == *telcoin-keys* ]]
}

# _tn_hb_db_dir_ok [FN] -- rc 0 when /var/lib/aide passes tn_root_dir_ok and the
# database and its .new file are each absent or a regular file owned by root (not
# a symlink): a directory another account owns (aide-common makes it _aide:root
# 0700) would let that account replace the baseline. rc 1 otherwise (said
# through FN). Reads only.
_tn_hb_db_dir_ok() {
    local fn="${1:-}" p="${TN_ROOT_PREFIX:-}" f uid
    if ! tn_root_dir_ok "${p}/var/lib/aide"; then
        _tn_hb_say warn "AIDE: /var/lib/aide is not a directory owned and writable by root alone (aide-common makes it _aide:root, so the _aide account could replace the baseline); the baseline was not made. Give it to root (sudo chown root:root /var/lib/aide) or purge aide-common, then run: sudo ./setup-node.sh --host-baseline" "$fn"
        return 1
    fi
    for f in "${p}${TN_HB_AIDE_DB}" "${p}${TN_HB_AIDE_DB}.new"; do
        [[ -e "$f" || -L "$f" ]] || continue
        uid="$(stat -c %u -- "$f" 2>/dev/null)" || uid=""
        if [[ -L "$f" || ! -f "$f" || "$uid" != "0" ]]; then
            _tn_hb_say warn "AIDE: ${f#"$p"} is a symlink, not a regular file, or not owned by root; the baseline was not made. Remove it, then try again." "$fn"
            return 1
        fi
    done
    return 0
}

# _tn_hb_aide_db init|update [FN] -- run aide --init or aide --update with the
# node config, then rename the new database over the old one, as AIDE's own
# workflow does (database_out, then database_in). aide --update exits 1 to 7
# when it found differences (bits: added, removed, changed) and still writes the
# new database; 14 and above are errors, after which a partial new database is
# removed, never renamed. The warning carries the last line aide wrote on
# stderr; the init warning names no command, since a failed install removes
# the config again. rc 0 done; 1 failed (said through FN).
_tn_hb_aide_db() {
    local mode="$1" fn="${2:-}" p="${TN_ROOT_PREFIX:-}" db new rc=0 err="" nl
    nl=$'\n'
    db="${p}${TN_HB_AIDE_DB}"
    new="${db}.new"
    _tn_hb_db_dir_ok "$fn" || return 1
    rm -f -- "$new" 2>/dev/null || true
    # Only stderr is kept (2>&1 first, then stdout to /dev/null): aide reports there.
    # shellcheck disable=SC2069
    err="$(aide --config="${p}${TN_HB_AIDE_CONF}" "--${mode}" 2>&1 >/dev/null)" || rc=$?
    if (( rc > 7 )) || [[ ! -f "$new" || -L "$new" ]]; then
        rm -f -- "$new" 2>/dev/null || true
        err="${err%"$nl"}"
        err="${err##*"$nl"}"
        err="${err#"${err%%[![:space:]]*}"}"
        if [[ "$mode" == "init" ]]; then
            _tn_hb_say warn "AIDE: aide --init failed (rc ${rc})${err:+: ${err}}" "$fn"
        else
            _tn_hb_say warn "AIDE: aide --${mode} failed (rc ${rc})${err:+: ${err}}; see: sudo aide --config=${TN_HB_AIDE_CONF} --${mode}" "$fn"
        fi
        return 1
    fi
    if ! mv -f -T -- "$new" "$db" 2>/dev/null; then
        rm -f -- "$new" 2>/dev/null || true
        _tn_hb_say warn "AIDE: could not move the new database into place as ${TN_HB_AIDE_DB}." "$fn"
        return 1
    fi
    return 0
}

# _tn_hb_apt_install -- install auditd and aide without recommended packages
# (aide's bring aide-common's daily whole-system check and a mail server). One
# retry after apt-get update. rc of the last apt-get install.
_tn_hb_apt_install() {
    if DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends auditd aide >/dev/null 2>&1; then
        return 0
    fi
    apt-get update -q >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends auditd aide >/dev/null 2>&1
}

# tn_host_baseline_install [FN] -- put the host baseline in place on a host with
# the node installed (FN: a step|log|warn printer, see _tn_hb_say). Installs
# auditd and aide with apt-get (no recommended packages) and checks what the
# writes need (/etc/audit/rules.d, /etc/aide and /var/lib/aide, made root 0755
# and 0700 when absent, and the owner of /var/lib/aide); then writes the AIDE
# config (TN_HB_AIDE_CONF, root 0600), records HOST_BASELINE=true in .node-meta
# and makes the AIDE database (TN_HB_AIDE_DB), so the baseline holds the marker;
# last, writes the audit rules (TN_HB_AUDIT_RULES, root 0640) and loads them
# with augenrules. Run as root under the update lock. Idempotent: a second run
# writes the same files and makes the baseline again. Rules that do not load
# now (no kernel audit, rules locked with -e 2) are a warning: auditd loads the
# file at the next boot. rc 0 in place; 1 not in place (said through FN): no
# apt-get, no node unit or node keys, a unit that holds the passphrase, a path
# these files cannot name, or a failed install, write or database. A failure
# after the AIDE config is written takes the whole baseline away again
# (_tn_hb_install_undo), one an earlier run made included: no rules, config,
# database or marker are left.
tn_host_baseline_install() {
    local fn="${1:-}" p="${TN_ROOT_PREFIX:-}" svc unit data bin="" conf="$DEFAULT_CONFIG_DIR" rc=0 v rules aidec
    if ! command -v apt-get >/dev/null 2>&1; then
        _tn_hb_say warn "The host baseline needs apt-get (Ubuntu or Debian); auditd and AIDE were not installed." "$fn"
        return 1
    fi
    if ! svc="$(tn_resolve_service 2>/dev/null)"; then
        _tn_hb_say warn "No node unit is installed, so the host baseline has nothing to watch; it was not made." "$fn"
        return 1
    fi
    unit="/etc/systemd/system/${svc}.service"
    if tn_has_embedded_passphrase "${p}${unit}"; then
        _tn_hb_say warn "${unit} holds the BLS passphrase, which the AIDE baseline would hash; move it first with: sudo ./edit-config.sh --migrate-credential. The host baseline was not made." "$fn"
        return 1
    fi
    data="$(meta_get DATA_DIR 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        _tn_hb_say warn "DATA_DIR is set more than once in .node-meta; keep one line, then try again. The host baseline was not made." "$fn"
        return 1
    fi
    [[ $rc -eq 0 && -n "$data" ]] || data="$DEFAULT_DATA_DIR"
    rc=0
    bin="$(meta_get BINARY_PATH 2>/dev/null)" || bin=""
    case "$bin" in
        "${DEFAULT_INSTALL_DIR}"/*) bin="" ;;
    esac
    if [[ -n "$bin" && ! -f "${p}${bin}" ]]; then
        bin=""
    fi
    for v in "$unit" "$data" "$conf" ${bin:+"$bin"}; do
        if ! _tn_hb_path_ok "$v"; then
            _tn_hb_say warn "${v} holds characters the audit rules and the AIDE config cannot name (letters, digits and . _ / - only); the host baseline was not made." "$fn"
            return 1
        fi
    done
    if [[ ! -d "${p}${data}/node-keys" ]]; then
        _tn_hb_say warn "No node keys at ${data}/node-keys; the host baseline was not made." "$fn"
        return 1
    fi
    # An AIDE directory another account owns is refused before anything is written.
    if [[ -e "${p}/var/lib/aide" || -L "${p}/var/lib/aide" ]] && ! _tn_hb_db_dir_ok "$fn"; then
        return 1
    fi

    _tn_hb_say step "Installing auditd and aide (no recommended packages)" "$fn"
    if ! _tn_hb_apt_install; then
        _tn_hb_say warn "apt-get could not install auditd and aide; the host baseline was not made. Try: sudo apt-get install --no-install-recommends auditd aide" "$fn"
        return 1
    fi
    for v in augenrules auditctl aide; do
        if ! command -v "$v" >/dev/null 2>&1; then
            _tn_hb_say warn "${v} is missing after the install of auditd and aide; the host baseline was not made." "$fn"
            return 1
        fi
    done

    # Every prerequisite that can be checked is checked before anything is
    # written: the audit rules directory, /etc/aide and /var/lib/aide (made when
    # absent) and the owner of /var/lib/aide.
    if [[ ! -d "${p}/etc/audit/rules.d" ]]; then
        _tn_hb_say warn "auditd is installed but /etc/audit/rules.d is missing; the host baseline was not made." "$fn"
        return 1
    fi
    if [[ ! -d "${p}/etc/aide" ]] && ! install -d -o root -g root -m 0755 -- "${p}/etc/aide" 2>/dev/null; then
        _tn_hb_say warn "Could not create /etc/aide; the host baseline was not made." "$fn"
        return 1
    fi
    if [[ ! -d "${p}/var/lib/aide" ]] && ! install -d -o root -g root -m 0700 -- "${p}/var/lib/aide" 2>/dev/null; then
        _tn_hb_say warn "Could not create /var/lib/aide; the host baseline was not made." "$fn"
        return 1
    fi
    _tn_hb_db_dir_ok "$fn" || return 1
    rules="$(_tn_hb_rules_text "$data" "$conf" "$unit")"
    aidec="$(_tn_hb_aide_text "$unit" "$bin")"

    # The AIDE config first: a refusal here leaves nothing of this run behind.
    _tn_hb_say step "Making the AIDE baseline of the node's files" "$fn"
    if ! tn_write_root_file "${p}${TN_HB_AIDE_CONF}" 0600 <<< "$aidec"; then
        _tn_hb_say warn "Could not write ${TN_HB_AIDE_CONF}; the host baseline was not made." "$fn"
        return 1
    fi
    # From here on a failure takes away everything this run put in place
    # (_tn_hb_install_undo). The audit rules come last, so a failed AIDE step
    # never changes the rules the kernel has loaded.
    if ! meta_set HOST_BASELINE true; then
        _tn_hb_say warn "Could not record HOST_BASELINE=true in .node-meta." "$fn"
        _tn_hb_install_undo "$fn"
        return 1
    fi
    if ! _tn_hb_aide_db init "$fn"; then
        _tn_hb_install_undo "$fn"
        return 1
    fi

    _tn_hb_say step "Writing the audit rules ${TN_HB_AUDIT_RULES}" "$fn"
    if ! tn_write_root_file "${p}${TN_HB_AUDIT_RULES}" 0640 <<< "$rules"; then
        _tn_hb_say warn "Could not write ${TN_HB_AUDIT_RULES}." "$fn"
        _tn_hb_install_undo "$fn"
        return 1
    fi
    if augenrules --load >/dev/null 2>&1 && _tn_hb_rules_loaded; then
        _tn_hb_say log "Audit rules loaded: watches telcoin-keys (${data}/node-keys), telcoin-config (${conf}), telcoin-unit (${unit})." "$fn"
    else
        _tn_hb_say warn "The audit rules in ${TN_HB_AUDIT_RULES} did not load now (no kernel audit on this host, or the loaded rules are locked with -e 2); auditd loads them at the next boot. Check with: sudo auditctl -l | grep telcoin" "$fn"
    fi
    _tn_hb_say log "AIDE baseline made: ${TN_HB_AIDE_DB}. Check the node's files against it with: sudo aide --config=${TN_HB_AIDE_CONF} --check" "$fn"
    return 0
}

# _tn_hb_install_undo [FN] -- after a failure in tn_host_baseline_install once it
# has written something: take the whole host baseline away again (_tn_hb_teardown:
# the audit rules and their watches, the AIDE config and database, every
# HOST_BASELINE line), so the host shows no baseline at all, and say so.
_tn_hb_install_undo() {
    _tn_hb_teardown "${1:-}"
    _tn_hb_say warn "The host baseline was not made. Its audit rules, AIDE config and database and the HOST_BASELINE line are removed, so no part of it is left; the auditd and aide packages stay installed." "${1:-}"
    return 0
}

# tn_host_baseline_refresh [FN] -- after an apply that changed the node's files
# (update-node, edit-config): when .node-meta has HOST_BASELINE=true and aide is
# installed, make the AIDE baseline again (aide --update, then the new database
# replaces the old one). Nothing to do without the marker. A failure is a
# warning through FN, never a failed apply: always returns 0.
tn_host_baseline_refresh() {
    local fn="${1:-}" mark="" rc=0
    mark="$(meta_get HOST_BASELINE 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        _tn_hb_say warn "HOST_BASELINE is set more than once in .node-meta, so the AIDE baseline was not made again; keep one HOST_BASELINE=true line, then run: sudo ./setup-node.sh --host-baseline" "$fn"
        return 0
    fi
    [[ $rc -eq 0 && "$mark" == "true" ]] || return 0
    if ! command -v aide >/dev/null 2>&1; then
        _tn_hb_say warn "HOST_BASELINE=true, but aide is not installed: the AIDE baseline was not made again. Put it back with: sudo ./setup-node.sh --host-baseline" "$fn"
        return 0
    fi
    if [[ ! -f "${TN_ROOT_PREFIX:-}${TN_HB_AIDE_CONF}" ]]; then
        _tn_hb_say warn "HOST_BASELINE=true, but ${TN_HB_AIDE_CONF} is missing: the AIDE baseline was not made again. Put it back with: sudo ./setup-node.sh --host-baseline" "$fn"
        return 0
    fi
    if _tn_hb_aide_db update "$fn"; then
        _tn_hb_say log "AIDE baseline made again after the change: ${TN_HB_AIDE_DB}" "$fn"
    else
        _tn_hb_say warn "The AIDE baseline still describes the files from before this change; the change itself is in place." "$fn"
    fi
    return 0
}

# _tn_hb_unwatch RULES -- drop each watch in RULES from the kernel with
# auditctl -W and the same fields (only these watches: auditctl -D would delete
# every rule on the host). rc 0 when auditctl is there and every -W worked.
_tn_hb_unwatch() {
    local line ok=0
    command -v auditctl >/dev/null 2>&1 || return 1
    while IFS= read -r line; do
        case "$line" in
            "-w "*)
                # The fields are split on purpose: the paths hold no spaces (_tn_hb_path_ok).
                # shellcheck disable=SC2086
                auditctl -W ${line#-w } >/dev/null 2>&1 || ok=1
                ;;
        esac
    done < "$1"
    return "$ok"
}

# _tn_hb_rules_drop [FN] -- remove the audit rules file and drop its watches
# from the kernel: augenrules --load after the removal (it loads rules.d without
# the file), or, without augenrules, auditctl -W for each watch in the file. A
# load or -W that fails is a warning through FN: the watches stay loaded until
# the next boot. Nothing when the file is not there. Always returns 0.
_tn_hb_rules_drop() {
    local fn="${1:-}" f="${TN_ROOT_PREFIX:-}${TN_HB_AUDIT_RULES}"
    [[ -e "$f" || -L "$f" ]] || return 0
    if command -v augenrules >/dev/null 2>&1; then
        rm -f -- "$f" 2>/dev/null || true
        if ! augenrules --load >/dev/null 2>&1; then
            _tn_hb_say warn "augenrules --load failed: the node's audit watches stay loaded until the next boot." "$fn"
        fi
    elif _tn_hb_unwatch "$f"; then
        rm -f -- "$f" 2>/dev/null || true
        _tn_hb_say log "augenrules is missing: the node's audit watches were dropped one by one with auditctl -W." "$fn"
    else
        rm -f -- "$f" 2>/dev/null || true
        _tn_hb_say warn "augenrules is missing and auditctl -W could not drop the node's audit watches: they stay loaded until the next boot." "$fn"
    fi
    return 0
}

# _tn_hb_teardown [FN] -- the removal tn_host_baseline_remove and a failed
# tn_host_baseline_install share: the audit rules and their watches
# (_tn_hb_rules_drop), the AIDE config and both database files, and every
# HOST_BASELINE line in .node-meta. A step that did not work is a warning
# through FN; always returns 0.
_tn_hb_teardown() {
    local fn="${1:-}" p="${TN_ROOT_PREFIX:-}" meta
    _tn_hb_rules_drop "$fn"
    rm -f -- "${p}${TN_HB_AIDE_CONF}" "${p}${TN_HB_AIDE_DB}" "${p}${TN_HB_AIDE_DB}.new" 2>/dev/null || true
    meta="$(node_meta_path 2>/dev/null)" || meta=""
    if [[ -n "$meta" ]] && grep -q '^HOST_BASELINE=' "$meta" 2>/dev/null \
        && ! meta_unset HOST_BASELINE >/dev/null 2>&1; then
        _tn_hb_say warn "Could not remove HOST_BASELINE from .node-meta." "$fn"
    fi
    return 0
}

# tn_host_baseline_present -- rc 0 when any piece of the host baseline is on
# this host: a HOST_BASELINE line in .node-meta, the audit rules file, the AIDE
# config or one of its database files; 1 when none is. Reads only.
tn_host_baseline_present() {
    local p="${TN_ROOT_PREFIX:-}" f meta
    meta="$(node_meta_path 2>/dev/null)" || meta=""
    if [[ -n "$meta" ]] && grep -q '^HOST_BASELINE=' "$meta" 2>/dev/null; then
        return 0
    fi
    for f in "${p}${TN_HB_AUDIT_RULES}" "${p}${TN_HB_AIDE_CONF}" "${p}${TN_HB_AIDE_DB}" "${p}${TN_HB_AIDE_DB}.new"; do
        if [[ -e "$f" || -L "$f" ]]; then
            return 0
        fi
    done
    return 1
}

# tn_host_baseline_remove [FN] -- take the host baseline away (_tn_hb_teardown):
# the audit rules file (then augenrules --load, which drops its watches), the
# AIDE config and the database files made with it, and every HOST_BASELINE line
# in .node-meta. Without augenrules, the watches are dropped with auditctl -W,
# else they stay loaded until the next boot (a warning). The auditd and aide
# packages, /etc/aide and /var/lib/aide stay. Prints nothing when none of it is
# there (tn_host_baseline_present). A step that did not work is a warning
# through FN; always returns 0.
tn_host_baseline_remove() {
    local fn="${1:-}"
    tn_host_baseline_present || return 0
    _tn_hb_say step "Removing the host baseline (audit rules and AIDE baseline)" "$fn"
    _tn_hb_teardown "$fn"
    _tn_hb_say log "Host baseline removed. The auditd and aide packages stay installed; remove them with: sudo apt-get purge auditd aide" "$fn"
    return 0
}

# tn_host_baseline_status -- the host-baseline lines of tn_host_audit, in its
# "ok|warn|info  text" form: the HOST_BASELINE marker, the audit rules file and
# whether the kernel has them loaded (auditctl -l lists telcoin-keys; root
# only), the AIDE config and the baseline database with its age (root only:
# /var/lib/aide is 0700). No marker: one info line, rc 0; a .node-meta this
# user cannot read: one "not checked" info line, rc 0; the marker on more than
# one line: one warning, rc 1. Marker set: a missing piece is a warning, and rc
# is 1 when anything warned. Reads only.
tn_host_baseline_status() {
    local p="${TN_ROOT_PREFIX:-}" mark="" warn=0 db mt now age fix meta rc=0
    fix="make it again: sudo ./setup-node.sh --host-baseline"
    meta="$(node_meta_path 2>/dev/null)" || meta=""
    if [[ -n "$meta" && -e "$meta" && ! -r "$meta" ]]; then
        printf '%-5s %s\n' info "host baseline: not checked (.node-meta is readable by root only)"
        return 0
    fi
    mark="$(meta_get HOST_BASELINE 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        printf '%-5s %s\n' warn "host baseline: HOST_BASELINE is set more than once in .node-meta; keep one HOST_BASELINE=true line, then run: sudo ./setup-node.sh --host-baseline"
        return 1
    fi
    if [[ $rc -ne 0 || "$mark" != "true" ]]; then
        printf '%-5s %s\n' info "host baseline: off (sudo ./setup-node.sh --host-baseline adds auditd watches and an AIDE baseline)"
        return 0
    fi
    printf '%-5s %s\n' ok "host baseline: HOST_BASELINE=true in .node-meta"
    if [[ -f "${p}${TN_HB_AUDIT_RULES}" ]]; then
        printf '%-5s %s\n' ok "audit rules: ${TN_HB_AUDIT_RULES}"
        if [[ "$(id -u 2>/dev/null || true)" != "0" ]]; then
            printf '%-5s %s\n' info "audit rules loaded: not checked (auditctl -l needs root)"
        elif _tn_hb_rules_loaded; then
            printf '%-5s %s\n' ok "audit rules loaded (auditctl -l lists telcoin-keys)"
        else
            printf '%-5s %s\n' warn "audit rules not loaded (auditctl -l lists no telcoin-keys): sudo augenrules --load, and check that auditd runs"
            warn=1
        fi
    else
        printf '%-5s %s\n' warn "audit rules: ${TN_HB_AUDIT_RULES} is missing; ${fix}"
        warn=1
    fi
    if ! command -v aide >/dev/null 2>&1; then
        printf '%-5s %s\n' warn "AIDE: aide is not installed; ${fix}"
        warn=1
    elif [[ ! -f "${p}${TN_HB_AIDE_CONF}" ]]; then
        printf '%-5s %s\n' warn "AIDE: ${TN_HB_AIDE_CONF} is missing; ${fix}"
        warn=1
    fi
    db="${p}${TN_HB_AIDE_DB}"
    if [[ -d "${p}/var/lib/aide" && ! -x "${p}/var/lib/aide" ]]; then
        printf '%-5s %s\n' info "AIDE baseline: not checked (/var/lib/aide is readable by root only)"
    elif [[ -f "$db" && ! -L "$db" ]]; then
        mt="$(stat -c %Y -- "$db" 2>/dev/null)" || mt=""
        now="$(date +%s 2>/dev/null)" || now=""
        if [[ "$mt" =~ ^[0-9]+$ && "$now" =~ ^[0-9]+$ ]] && (( now >= mt )); then
            age="$(( (now - mt) / 86400 ))"
            printf '%-5s %s\n' ok "AIDE baseline: ${TN_HB_AIDE_DB}, made ${age} day(s) ago (check: sudo aide --config=${TN_HB_AIDE_CONF} --check)"
        else
            printf '%-5s %s\n' ok "AIDE baseline: ${TN_HB_AIDE_DB} (check: sudo aide --config=${TN_HB_AIDE_CONF} --check)"
        fi
    else
        printf '%-5s %s\n' warn "AIDE baseline: ${TN_HB_AIDE_DB} is missing; ${fix}"
        warn=1
    fi
    return "$warn"
}

# Chain-config pins: the sha256 of genesis.yaml, committee.yaml and
# parameters.yaml each network runs, and the telcoin-network tag they are read
# from (<NET>_CHAIN_CONFIGS_TAG). tn_chain_configs_from_tag reads the three
# files at that tag into <config dir>/chain-configs/<network>; a branch is
# never read, because the default branch moves on and its files stop matching
# the pins. Testnet: chain-configs/testnet in the telcoin-network repository at
# TESTNET_CHAIN_CONFIGS_TAG (the release
# network-gated: testnet release history of the chain configs; no endpoint
# DEFAULT_DOCKER_IMAGE runs; the three files are the same since v0.15.0-adiri).
# A pin may list several hashes, space-separated, and any of them passes
# (tn_chain_config_pin_ok); the first is the file at the tag, which setup and
# edit-config's menu 13 install. TESTNET_COMMITTEE_SHA256 lists two files that
# name the same five validators:
# network-gated: testnet release history of committee.yaml; no endpoint
# the one at v0.16.0-adiri, which names the five bootstrap servers, and the one
# network-gated: testnet release history of committee.yaml; no endpoint
# at v0.18.0-adiri, whose bootstrap_servers is {} (telcoin-network #1848 moved
# the servers, unchanged, into the binary). A node these scripts start has no
# --chain, so it dials the servers its data dir's committee.yaml names: new
# installs keep the file at the tag.
# Mainnet: chain-configs/mainnet in the telcoin-network repository at
# MAINNET_CHAIN_CONFIGS_TAG, the tag of v1.0.0, the first mainnet release; one
# hash per file. An empty tag would fetch nothing, and an empty hash would make
# a mainnet install or refresh refuse (tn_chain_configs_check). Devnet has
# neither.
readonly TESTNET_CHAIN_CONFIGS_TAG="v0.16.0-adiri"  # network-gated: testnet constant: the tag of the testnet chain-config pins
readonly TESTNET_GENESIS_SHA256="670c94e3816686bd4da5aedbfa994d4f362452eaf2552b2757f05226608188c2"
readonly TESTNET_COMMITTEE_SHA256="009b6d7b568f7d04734b657080d55621eed70f68ecefe1284dd8cdd0f42f15ce 886f016b6ce8970f3019ec8f48c0847cf113950b6dc7a7d950e3be4aac50cd1f"
readonly TESTNET_PARAMETERS_SHA256="7c6a44712faef1dc47dbc5b4f21f62d1eeabf1f0d54d2cb600ad6c65d4eda091"
readonly MAINNET_CHAIN_CONFIGS_TAG="v1.0.0"
readonly MAINNET_GENESIS_SHA256="68a48905036da787ed2519216ee0eca564b939355ab4db60d07aa8e4a1289612"
readonly MAINNET_COMMITTEE_SHA256="9c23d791b924f99f451133521ebf90ed2596e472cfc574114c33256ba92049e7"
readonly MAINNET_PARAMETERS_SHA256="ef669af21abaf85ef0e91d966e8f6c8d88632d6f60a59ea31503a3067bc2595b"
# The bootstrap servers: chain-configs/<network>/bootstrap_servers.yaml at the
# network's chain-config tag. telcoin-network #1848 moved the servers out of
# committee.yaml (which keeps "bootstrap_servers: {}") into that file, which the
# node reads only when started with --chain; these scripts start it without, so
# a new install with no --bootstrap-peers map gets the file as its map
# (setup-node's setup_default_bootstrap_peers). Each pin says what its tag
# carries: a tag with the file and no pin, or a pin and a tag without the file,
# refuses the install (tn_chain_configs_from_tag).
# Testnet: empty while the tag carries no such file, as
# network-gated: testnet tag history; TESTNET_BOOTSTRAP_SERVERS_SHA256 is read on testnet only
# v0.16.0-adiri does (its committee.yaml still names the servers): then nothing
# is read and nothing changes. Moving the tag past #1848 sets it in the same
# change, from
#   git show <tag>:chain-configs/testnet/bootstrap_servers.yaml | sha256sum
# Mainnet: the file at MAINNET_CHAIN_CONFIGS_TAG, which carries it, from
#   git show <tag>:chain-configs/mainnet/bootstrap_servers.yaml | sha256sum
# A mainnet tag that carries the file while this pin is empty is refused.
readonly TESTNET_BOOTSTRAP_SERVERS_SHA256=""
readonly MAINNET_BOOTSTRAP_SERVERS_SHA256="0a91877fe8ab695e7143bfa0a15c3b4e21bdb2f757cc840e55b71e7e96e7c1bd"
# The trusted nodes: chain-configs/<network>/trusted_nodes.yaml at the
# network's chain-config tag, the nodes telcoin-network publishes for the
# network's nodes to trust. Pinned like bootstrap_servers.yaml: with a pin the
# file is read, checked and installed with the chain configs; a tag with the
# file and no pin, or a pin and a tag without the file, refuses the install
# (tn_chain_configs_from_tag).
# Testnet: empty while the tag carries no such file, as
# network-gated: testnet tag history; TESTNET_TRUSTED_NODES_SHA256 is read on testnet only
# v0.16.0-adiri does. A tag move that carries it sets the pin in the same
# change, from
#   git show <tag>:chain-configs/testnet/trusted_nodes.yaml | sha256sum
# Mainnet: the file at MAINNET_CHAIN_CONFIGS_TAG, which carries it, from
#   git show <tag>:chain-configs/mainnet/trusted_nodes.yaml | sha256sum
# A mainnet tag that carries the file while this pin is empty is refused.
readonly TESTNET_TRUSTED_NODES_SHA256=""
readonly MAINNET_TRUSTED_NODES_SHA256="4c0344aa4c6dc2ab407d329f77850e10408df8548d952828076e1607aab91959"
# The genesis validators' peer map: chain-configs/<network>/committee_peers.yaml
# at the network's chain-config tag, a peers map of the network addresses and
# keys of the genesis validators. Pinned like bootstrap_servers.yaml: with a pin
# the file is read, checked and installed with the chain configs; a tag with
# the file and no pin, or a pin and a tag without the file, refuses the install
# (tn_chain_configs_from_tag).
# Testnet: empty while the tag carries no such file, as
# network-gated: testnet tag history; TESTNET_COMMITTEE_PEERS_SHA256 is read on testnet only
# v0.16.0-adiri does. A tag move that carries it sets the pin in the same
# change, from
#   git show <tag>:chain-configs/testnet/committee_peers.yaml | sha256sum
# Mainnet: the file at MAINNET_CHAIN_CONFIGS_TAG, which carries it, from
#   git show <tag>:chain-configs/mainnet/committee_peers.yaml | sha256sum
# A mainnet tag that carries the file while this pin is empty is refused.
readonly TESTNET_COMMITTEE_PEERS_SHA256=""
readonly MAINNET_COMMITTEE_PEERS_SHA256="5e1115cce3927dbf6edaae14e722589b267cedba78945538912ef9733d606071"
# The optional files of a network's chain-config set, in set order: each is
# part of the set while the network pins it (tn_chain_config_extra_pin).
readonly TN_CHAIN_CONFIG_EXTRAS="bootstrap_servers.yaml trusted_nodes.yaml committee_peers.yaml"

# tn_chain_config_pin NETWORK FILE -- the pinned sha256 of FILE (genesis.yaml,
# committee.yaml or parameters.yaml) for NETWORK: one hash, or several
# space-separated, each accepted; prints nothing when there is none.
tn_chain_config_pin() {
    case "${1:-}:${2:-}" in
        testnet:genesis.yaml)    printf '%s\n' "$TESTNET_GENESIS_SHA256" ;;
        testnet:committee.yaml)  printf '%s\n' "$TESTNET_COMMITTEE_SHA256" ;;
        testnet:parameters.yaml) printf '%s\n' "$TESTNET_PARAMETERS_SHA256" ;;
        mainnet:genesis.yaml)    printf '%s\n' "$MAINNET_GENESIS_SHA256" ;;
        mainnet:committee.yaml)  printf '%s\n' "$MAINNET_COMMITTEE_SHA256" ;;
        mainnet:parameters.yaml) printf '%s\n' "$MAINNET_PARAMETERS_SHA256" ;;
    esac
    return 0
}

# tn_chain_config_pin_ok NETWORK FILE SHA256 -- rc 0 when SHA256 is one of the
# hashes NETWORK pins for FILE (tn_chain_config_pin); rc 1 otherwise, also for
# an empty SHA256 and for a FILE with no pin.
tn_chain_config_pin_ok() {
    local want
    want="$(tn_chain_config_pin "${1:-}" "${2:-}")"
    [[ -n "$want" && -n "${3:-}" && "${3}" != *" "* ]] || return 1
    case " ${want} " in
        *" ${3} "*) return 0 ;;
    esac
    return 1
}

# tn_bootstrap_servers_pin NETWORK -- the pinned sha256 of bootstrap_servers.yaml
# at NETWORK's chain-config tag (TESTNET_BOOTSTRAP_SERVERS_SHA256,
# MAINNET_BOOTSTRAP_SERVERS_SHA256). rc 0 on testnet and mainnet, printing the
# pin, or nothing while the network's tag carries no such file; rc 1 on devnet
# and any other network, whose bootstrap_servers.yaml is never read.
tn_bootstrap_servers_pin() {
    case "${1:-}" in
        testnet) [[ -z "$TESTNET_BOOTSTRAP_SERVERS_SHA256" ]] || printf '%s\n' "$TESTNET_BOOTSTRAP_SERVERS_SHA256" ;;
        mainnet) [[ -z "$MAINNET_BOOTSTRAP_SERVERS_SHA256" ]] || printf '%s\n' "$MAINNET_BOOTSTRAP_SERVERS_SHA256" ;;
        *) return 1 ;;
    esac
    return 0
}

# tn_trusted_nodes_pin NETWORK -- the pinned sha256 of trusted_nodes.yaml at
# NETWORK's chain-config tag (TESTNET_TRUSTED_NODES_SHA256,
# MAINNET_TRUSTED_NODES_SHA256), as tn_bootstrap_servers_pin gives its file's:
# rc 0 on testnet and mainnet, printing the pin, or nothing while the network's
# tag carries no such file; rc 1 on devnet and any other network, whose
# trusted_nodes.yaml is never read.
tn_trusted_nodes_pin() {
    case "${1:-}" in
        testnet) [[ -z "$TESTNET_TRUSTED_NODES_SHA256" ]] || printf '%s\n' "$TESTNET_TRUSTED_NODES_SHA256" ;;
        mainnet) [[ -z "$MAINNET_TRUSTED_NODES_SHA256" ]] || printf '%s\n' "$MAINNET_TRUSTED_NODES_SHA256" ;;
        *) return 1 ;;
    esac
    return 0
}

# tn_committee_peers_pin NETWORK -- the pinned sha256 of committee_peers.yaml at
# NETWORK's chain-config tag (TESTNET_COMMITTEE_PEERS_SHA256,
# MAINNET_COMMITTEE_PEERS_SHA256), as tn_bootstrap_servers_pin gives its file's:
# rc 0 on testnet and mainnet, printing the pin, or nothing while the network's
# tag carries no such file; rc 1 on devnet and any other network, whose
# committee_peers.yaml is never read.
tn_committee_peers_pin() {
    case "${1:-}" in
        testnet) [[ -z "$TESTNET_COMMITTEE_PEERS_SHA256" ]] || printf '%s\n' "$TESTNET_COMMITTEE_PEERS_SHA256" ;;
        mainnet) [[ -z "$MAINNET_COMMITTEE_PEERS_SHA256" ]] || printf '%s\n' "$MAINNET_COMMITTEE_PEERS_SHA256" ;;
        *) return 1 ;;
    esac
    return 0
}

# tn_chain_config_extra_pin NETWORK FILE -- the pin of FILE, one of
# TN_CHAIN_CONFIG_EXTRAS, for NETWORK, from the file's own pin function
# (tn_bootstrap_servers_pin, tn_trusted_nodes_pin, tn_committee_peers_pin),
# whose output and rc it passes on; every reader of the set goes through here,
# so a test that replaces one of those functions changes the whole set. rc 1
# for any other FILE.
tn_chain_config_extra_pin() {
    case "${2:-}" in
        bootstrap_servers.yaml) tn_bootstrap_servers_pin "${1:-}" ;;
        trusted_nodes.yaml)     tn_trusted_nodes_pin "${1:-}" ;;
        committee_peers.yaml)   tn_committee_peers_pin "${1:-}" ;;
        *) return 1 ;;
    esac
}

# tn_chain_config_extra_check DIR NETWORK FILE [progress-fn] [NAME-PREFIX [NAME-SUFFIX]]
# -- compare DIR/FILE, one of TN_CHAIN_CONFIG_EXTRAS, with NETWORK's pin for it
# (tn_chain_config_extra_pin) the way tn_chain_configs_check compares the other
# three, with the same messages and naming. rc 0 when NETWORK pins none for FILE
# (nothing to check) or the file is a regular file (not a symlink) with the
# pinned sha256; rc 1 otherwise.
tn_chain_config_extra_check() {
    local dir="${1:-}" net="${2:-}" f="${3:-}" fn="${4:-}" pre="${1:-}/" suf="" want got
    if [[ $# -ge 5 ]]; then
        pre="$5"
        suf="${6:-}"
    fi
    want="$(tn_chain_config_extra_pin "$net" "$f")" || return 0
    [[ -n "$want" ]] || return 0
    if [[ -L "${dir}/${f}" || ! -f "${dir}/${f}" ]]; then
        _tn_guard_say warn "${pre}${f}${suf} is missing or not a regular file." "$fn"
        return 1
    fi
    got="$(sha256sum < "${dir}/${f}" 2>/dev/null)" || got=""
    got="${got%% *}"
    if [[ "$got" != "$want" ]]; then
        _tn_guard_say warn "${pre}${f}${suf}: sha256 ${got:-unreadable}, expected ${want} (${net})." "$fn"
        return 1
    fi
    return 0
}

# tn_bootstrap_servers_check DIR NETWORK [progress-fn] [NAME-PREFIX [NAME-SUFFIX]]
# -- tn_chain_config_extra_check for DIR/bootstrap_servers.yaml: the same
# arguments after the file, the same messages and rc.
tn_bootstrap_servers_check() {
    tn_chain_config_extra_check "${1:-}" "${2:-}" bootstrap_servers.yaml "${@:3}"
}

# tn_chain_config_extras_check DIR NETWORK [progress-fn] [NAME-PREFIX [NAME-SUFFIX]]
# -- tn_chain_config_extra_check for each file of TN_CHAIN_CONFIG_EXTRAS, every
# one checked and each failure reported. rc 0 when all pass (a file NETWORK pins
# none for passes), 1 when any fails.
tn_chain_config_extras_check() {
    local f bad=0
    for f in $TN_CHAIN_CONFIG_EXTRAS; do
        tn_chain_config_extra_check "${1:-}" "${2:-}" "$f" "${@:3}" || bad=1
    done
    return "$bad"
}

# _tn_chain_configs_unpinned_extras NETWORK -- the files of TN_CHAIN_CONFIG_EXTRAS
# NETWORK pins no sha256 for (an empty pin, or none at all: devnet and any other
# network), one name a line, in set order. rc 0.
_tn_chain_configs_unpinned_extras() {
    local f
    for f in $TN_CHAIN_CONFIG_EXTRAS; do
        [[ -n "$(tn_chain_config_extra_pin "${1:-}" "$f" 2>/dev/null)" ]] || printf '%s\n' "$f"
    done
    return 0
}

# _tn_chain_configs_files NETWORK -- the files of NETWORK's pinned chain-config
# set, one name a line: genesis.yaml, committee.yaml and parameters.yaml, then
# each of TN_CHAIN_CONFIG_EXTRAS (bootstrap_servers.yaml, trusted_nodes.yaml,
# committee_peers.yaml, in that order) that NETWORK pins
# (tn_chain_config_extra_pin).
_tn_chain_configs_files() {
    local f
    printf '%s\n' genesis.yaml committee.yaml parameters.yaml
    for f in $TN_CHAIN_CONFIG_EXTRAS; do
        [[ -z "$(tn_chain_config_extra_pin "${1:-}" "$f" 2>/dev/null)" ]] || printf '%s\n' "$f"
    done
    return 0
}

# tn_chain_configs_check DIR NETWORK [progress-fn] [NAME-PREFIX [NAME-SUFFIX]]
# -- compare DIR/genesis.yaml, committee.yaml and parameters.yaml with
# NETWORK's pins, before anything copies them. Each must be a regular file (not
# a symlink) with a pinned sha256 (tn_chain_config_pin_ok); a mismatch names
# every accepted value and the actual one. The messages name each file DIR/<file>, or
# NAME-PREFIX<file>NAME-SUFFIX when NAME-PREFIX is given (DIR a staging
# directory that is gone when the operator reads them). devnet has no pins (a
# warning, rc 0). rc 0 all three match, 1 refused: a mismatch, a missing file,
# mainnet pins not published yet, or a network other than testnet, mainnet and
# devnet.
tn_chain_configs_check() {
    local dir="${1:-}" net="${2:-}" fn="${3:-}" pre="${1:-}/" suf="" name f want got bad=0
    if [[ $# -ge 4 ]]; then
        pre="$4"
        suf="${5:-}"
    fi
    case "$net" in
        testnet|mainnet) ;;
        devnet)
            _tn_guard_say warn "devnet chain configs have no pinned hashes; ${dir} is used as it is." "$fn"
            return 0
            ;;
        *)
            _tn_guard_say warn "no chain configs for network '${net}' (expected testnet, mainnet or devnet)." "$fn"
            return 1
            ;;
    esac
    for f in genesis.yaml committee.yaml parameters.yaml; do
        want="$(tn_chain_config_pin "$net" "$f")"
        if [[ -z "$want" ]]; then
            _tn_guard_say warn "${net} has no pinned sha256 for ${f} yet (it ships with the genesis ceremony); unpinned chain configs are not used." "$fn"
            return 1
        fi
        name="${pre}${f}${suf}"
        if [[ -L "${dir}/${f}" || ! -f "${dir}/${f}" ]]; then
            _tn_guard_say warn "${name} is missing or not a regular file." "$fn"
            bad=1
            continue
        fi
        got="$(sha256sum < "${dir}/${f}" 2>/dev/null)" || got=""
        got="${got%% *}"
        if ! tn_chain_config_pin_ok "$net" "$f" "$got"; then
            _tn_guard_say warn "${name}: sha256 ${got:-unreadable}, expected ${want// / or } (${net})." "$fn"
            bad=1
        fi
    done
    return "$bad"
}

# tn_chain_configs_tag NETWORK -- print the telcoin-network tag NETWORK's
# chain-config pins come from: TESTNET_CHAIN_CONFIGS_TAG on testnet,
# MAINNET_CHAIN_CONFIGS_TAG on mainnet.
# Prints nothing for an empty tag, devnet or any other network. rc 0.
tn_chain_configs_tag() {
    local tag=""
    case "${1:-}" in
        testnet) tag="$TESTNET_CHAIN_CONFIGS_TAG" ;;
        mainnet) tag="$MAINNET_CHAIN_CONFIGS_TAG" ;;
    esac
    [[ -z "$tag" ]] || printf '%s\n' "$tag"
    return 0
}

# tn_chain_configs_dir NETWORK -- print the root-owned directory that holds
# NETWORK's pinned chain configs once tn_chain_configs_from_tag has installed
# them: <config dir>/chain-configs/NETWORK (CONFIG_DIR, default
# DEFAULT_CONFIG_DIR, under TN_ROOT_PREFIX). rc 0.
tn_chain_configs_dir() {
    printf '%s\n' "${TN_ROOT_PREFIX:-}${CONFIG_DIR:-$DEFAULT_CONFIG_DIR}/chain-configs/${1:-}"
    return 0
}

# tn_chain_configs_from_tag DIR NETWORK [progress-fn] -- put NETWORK's three
# chain configs, as they are at NETWORK's pinned tag (tn_chain_configs_tag),
# into tn_chain_configs_dir NETWORK. DIR is a telcoin-network checkout (a git
# worktree counts: its .git is a file) owned by the account running this (root
# on a host), not a symlink. The destination is checked first
# (_tn_chain_configs_dest_ok): a symlink there is refused, an entry that no
# install could replace fails, before anything is fetched or written. When the
# destination already passes tn_chain_configs_check, no git runs and DIR need
# not exist; if its owner or modes are not the ones the install sets
# (_tn_chain_configs_in_place: made by hand, or under a restrictive umask), the
# files there are staged, checked and installed again. Otherwise the tag is
# fetched from origin into refs/tn-remote-tags/TAG, as tn_source_checkout_tag
# fetches it, and the files are read from there; when the fetch fails, from
# that ref of an earlier fetch, else from the checkout's own refs/tags/TAG (a
# warning names git's reason). A ref lookup that git cannot answer (it cannot
# read the repository: another account's .git, a broken gitfile) refuses. A
# local refs/tags/TAG is never moved. Every git command runs through
# _tn_chain_configs_git. The files go to a private staging directory
# (_tn_chain_configs_stage, removed on every path) and are checked against the
# pins before anything is installed: the two directories root:root 0755
# (_tn_root_layout_dir), each file root 0644 (tn_write_root_file), then the
# destination is checked again. HEAD, the index, the working tree and the
# submodules of DIR are never touched (no checkout, pull, reset or submodule
# command). Messages go through _tn_guard_say. Each of bootstrap_servers.yaml,
# trusted_nodes.yaml and committee_peers.yaml (TN_CHAIN_CONFIG_EXTRAS) that the
# network pins (tn_chain_config_extra_pin) is a file of the set
# (_tn_chain_configs_files), read, checked (tn_chain_config_extras_check) and
# installed with the three; a tag that carries one of them with no pin for it
# is refused, after one git ls-tree over every unpinned one. rc 0 the pinned
# files are in place; 1 refused: NETWORK has no tag, the destination or its
# parent is a symlink or not a directory, DIR is a symlink, owned by another
# account or not readable by git, the files do not match the pins, or the tag
# carries one of those three files these scripts pin no sha256 for (the
# destination is untouched); 2 failed: an entry in the destination is in the way, DIR is not a
# git checkout, the tag is neither on origin nor in the checkout, a file is
# missing at the tag or cannot be read (a partial clone's blob is not fetched
# for it), or the install failed.
tn_chain_configs_from_tag() {
    local dir="${1:-}" net="${2:-}" fn="${3:-}" tag dest ref="" stage f rc=0 out="" why="" grc fetched=0 unpinned bad
    local -a paths=()
    while [[ "$dir" == */ && "$dir" != / ]]; do dir="${dir%/}"; done
    tag="$(tn_chain_configs_tag "$net")"
    if [[ -z "$tag" ]]; then
        _tn_guard_say warn "${net} has no pinned chain-config tag; nothing was read." "$fn"
        return 1
    fi
    dest="$(tn_chain_configs_dir "$net")"
    _tn_chain_configs_dest_ok "$dest" "$fn" || return $?
    if tn_chain_configs_check "$dest" "$net" 2>/dev/null && tn_chain_config_extras_check "$dest" "$net" 2>/dev/null; then
        _tn_guard_say log "The pinned ${net} chain configs are already in ${dest}." "$fn"
        _tn_chain_configs_in_place "$dest" && return 0
        # The right files with another owner or mode: they are installed again
        # from where they are (ref stays empty), with no git and no network.
    else
        if [[ ! -e "${dir}/.git" ]]; then
            _tn_guard_say warn "${dir} is not a git checkout; the ${net} chain configs at ${tag} cannot be read from it." "$fn"
            return 2
        fi
        if [[ -L "$dir" || "$(stat -c '%u' -- "$dir" 2>/dev/null)" != "$(id -u)" ]]; then
            _tn_guard_say warn "${dir} must be a directory owned by $(id -un) (not a symlink); nothing was fetched." "$fn"
            return 1
        fi
        _tn_guard_say step "Fetching ${tag} from origin for the chain configs..." "$fn"
        out="$(_tn_chain_configs_git "$dir" fetch --quiet --no-tags origin \
            "+refs/tags/${tag}:refs/tn-remote-tags/${tag}" 2>&1 >/dev/null)" && fetched=1
        if [[ $fetched -eq 1 ]] \
            && _tn_chain_configs_git "$dir" rev-parse -q --verify "refs/tn-remote-tags/${tag}^{commit}" >/dev/null 2>&1; then
            ref="refs/tn-remote-tags/${tag}"
        else
            why="$(_tn_chain_configs_why "$out")"
            for f in "refs/tn-remote-tags/${tag}" "refs/tags/${tag}"; do
                grc=0
                out="$(_tn_chain_configs_git "$dir" rev-parse -q --verify "${f}^{commit}" 2>&1 >/dev/null)" || grc=$?
                if [[ $grc -eq 0 ]]; then
                    ref="$f"
                    break
                fi
                # rc 1 is "no such ref"; anything else means git could not read
                # the repository at all.
                if [[ $grc -ne 1 ]]; then
                    out="$(_tn_chain_configs_why "$out")"
                    _tn_guard_say warn "Git cannot read the repository in ${dir} (${out:-git exited ${grc}}); nothing was installed." "$fn"
                    return 1
                fi
            done
            if [[ -z "$ref" ]]; then
                _tn_guard_say warn "Could not fetch tag ${tag} from origin${why:+ (${why})}, and the checkout does not have it." "$fn"
                return 2
            fi
            _tn_guard_say warn "Could not fetch ${tag} from origin${why:+ (${why})}; reading the ${net} chain configs from the local copy of ${tag}." "$fn"
        fi
    fi
    if ! stage="$(_tn_chain_configs_stage)"; then
        _tn_guard_say warn "Could not make a staging directory for the ${net} chain configs." "$fn"
        return 2
    fi
    for f in $(_tn_chain_configs_files "$net"); do
        if [[ -n "$ref" ]]; then
            if ! out="$(_tn_chain_configs_git "$dir" cat-file blob "${ref}:chain-configs/${net}/${f}" 2>&1 > "${stage}/${f}")"; then
                # A path the tag's tree lists but git cannot read (a partial
                # clone's missing blob: no lazy fetch here) is not "missing".
                if [[ -n "$(_tn_chain_configs_git "$dir" ls-tree --name-only "$ref" -- "chain-configs/${net}/${f}" 2>/dev/null)" ]]; then
                    why="$(_tn_chain_configs_why "$out")"
                    _tn_guard_say warn "Could not read chain-configs/${net}/${f} at ${tag}${why:+ (${why})}; nothing was installed." "$fn"
                else
                    _tn_guard_say warn "${tag} has no chain-configs/${net}/${f}." "$fn"
                fi
                rc=2
                break
            fi
        elif ! cat -- "${dest}/${f}" > "${stage}/${f}" 2>/dev/null; then
            _tn_guard_say warn "Could not read ${dest}/${f}." "$fn"
            rc=2
            break
        fi
    done
    # A tag that carries one of the optional files (TN_CHAIN_CONFIG_EXTRAS) with
    # no pin for it, on any network (an empty pin, or none at all: rc 1), is
    # refused: each pin says what its tag carries. A tag that keeps its
    # bootstrap servers in a file no pin covers names none in committee.yaml, so
    # a node set up from it would dial no one; a forgotten trusted_nodes.yaml or
    # committee_peers.yaml pin would drop that file without a word. One ls-tree
    # lists every unpinned one the tag holds, and the first it prints is named;
    # none is run when every one is pinned.
    unpinned="$(_tn_chain_configs_unpinned_extras "$net")"
    if [[ $rc -eq 0 && -n "$ref" && -n "$unpinned" ]]; then
        for f in $unpinned; do
            paths+=("chain-configs/${net}/${f}")
        done
        out="$(_tn_chain_configs_git "$dir" ls-tree --name-only "$ref" -- "${paths[@]}" 2>/dev/null)" || true
        out="${out%%$'\n'*}"
        if [[ -n "$out" ]]; then
            _tn_guard_say warn "${tag} carries ${out}, but these scripts pin no sha256 for it; nothing was installed." "$fn"
            rc=1
        fi
    fi
    if [[ $rc -eq 0 && -n "$ref" ]]; then
        bad=0
        tn_chain_configs_check "$stage" "$net" "$fn" "chain-configs/${net}/" " at ${tag}" || bad=1
        tn_chain_config_extras_check "$stage" "$net" "$fn" "chain-configs/${net}/" " at ${tag}" || bad=1
        if [[ $bad -ne 0 ]]; then
            _tn_guard_say warn "The ${net} chain configs at ${tag} do not match the pins; nothing was installed." "$fn"
            rc=1
        elif ! _tn_chain_configs_install "$stage" "$dest" "$net" "$fn"; then
            _tn_guard_say warn "Could not install the ${net} chain configs from ${tag} into ${dest} (see above)." "$fn"
            rc=2
        else
            _tn_guard_say log "Installed the ${net} chain configs from ${tag} into ${dest}." "$fn"
        fi
    elif [[ $rc -eq 0 ]]; then
        if ! tn_chain_configs_check "$stage" "$net" "$fn" "${dest}/" \
            || ! tn_chain_config_extras_check "$stage" "$net" "$fn" "${dest}/"; then
            _tn_guard_say warn "The ${net} chain configs in ${dest} changed while they were read; nothing was installed." "$fn"
            rc=1
        elif ! _tn_chain_configs_install "$stage" "$dest" "$net" "$fn"; then
            _tn_guard_say warn "Could not reinstall the ${net} chain configs in ${dest} root-owned, directories 0755 and files 0644 (see above)." "$fn"
            rc=2
        else
            _tn_guard_say log "Reinstalled the ${net} chain configs in ${dest} root-owned, directories 0755 and files 0644: their owner or modes were not the ones the install sets." "$fn"
        fi
    fi
    rm -rf -- "$stage" 2>/dev/null || true
    return "$rc"
}

# _tn_chain_configs_install STAGE DEST NETWORK [progress-fn] -- install the
# chain configs in STAGE (NETWORK's set, _tn_chain_configs_files, already
# checked against NETWORK's pins) as DEST/<file>, root 0644 through
# tn_write_root_file fed from the staged file; DEST and its parent are made
# root:root 0755 first. DEST is checked against the pins again afterwards. rc 0,
# non-zero when a directory, a write or that check failed (a write that failed
# leaves its file as it was).
_tn_chain_configs_install() {
    local stage="${1:-}" dest="${2:-}" net="${3:-}" fn="${4:-}" f
    _tn_root_layout_dir "${dest%/*}" root 0755 || return 1
    _tn_root_layout_dir "$dest" root 0755 || return 1
    for f in $(_tn_chain_configs_files "$net"); do
        tn_write_root_file "${dest}/${f}" 0644 < "${stage}/${f}" || return 1
    done
    tn_chain_configs_check "$dest" "$net" "$fn" && tn_chain_config_extras_check "$dest" "$net" "$fn"
}

# _tn_chain_configs_dest_ok DEST [progress-fn] -- rc 0 when the chain configs
# can be installed as DEST/<file>: DEST and its parent are real directories or
# absent, and each file of the network's set (_tn_chain_configs_files; DEST is
# tn_chain_configs_dir NETWORK, so its last component names the network) is a
# regular file or absent. Checked before anything is fetched or written, so a
# refusal leaves DEST as it was. rc 1: DEST or its parent is a symlink or not a
# directory (nothing is installed or read through it); rc 2: one of those
# names is a symlink, a directory or another entry no install can replace. The
# warning names the entry and asks for it to be removed.
_tn_chain_configs_dest_ok() {
    local dest="${1:-}" fn="${2:-}" p f
    for p in "${dest%/*}" "$dest"; do
        if [[ -L "$p" ]] || { [[ -e "$p" ]] && [[ ! -d "$p" ]]; }; then
            _tn_guard_say warn "${p} must be a directory, not a symlink or a file; nothing was installed. Remove it and run again." "$fn"
            return 1
        fi
    done
    for f in $(_tn_chain_configs_files "${dest##*/}"); do
        p="${dest}/${f}"
        if [[ -L "$p" ]] || { [[ -e "$p" ]] && [[ ! -f "$p" ]]; }; then
            _tn_guard_say warn "${p} is a symlink or not a regular file; nothing was installed. Remove it and run again." "$fn"
            return 2
        fi
    done
    return 0
}

# _tn_chain_configs_in_place DEST -- rc 0 when DEST looks the way
# _tn_chain_configs_install leaves it: DEST and its parent real directories with
# mode 0755, the files of the network's set (_tn_chain_configs_files, the
# network the last component of DEST) regular with mode 0644, all owned by the
# account running this (root on a host; a fixture's own account elsewhere). The
# contents are tn_chain_configs_check's job. Reads only.
_tn_chain_configs_in_place() {
    local dest="${1:-}" me p f st
    me="$(id -u)"
    for p in "${dest%/*}" "$dest"; do
        [[ -d "$p" && ! -L "$p" ]] || return 1
        st="$(stat -c '%u %a' -- "$p" 2>/dev/null)" || return 1
        [[ "$st" == "${me} 755" ]] || return 1
    done
    for f in $(_tn_chain_configs_files "${dest##*/}"); do
        p="${dest}/${f}"
        [[ -f "$p" && ! -L "$p" ]] || return 1
        st="$(stat -c '%u %a' -- "$p" 2>/dev/null)" || return 1
        [[ "$st" == "${me} 644" ]] || return 1
    done
    return 0
}

# _tn_chain_configs_stage -- make a private staging directory for the chain
# configs and print its path. It goes under the release staging directory
# (tn_staging_dir) as tag.<pid>.XXXXXX, so tn_staging_sweep removes it when the
# run ends (the EXIT traps) or, after a kill, on the next run ("stale"); where
# that directory cannot be used (not root, or it fails its checks), and under
# TN_ROOT_PREFIX without TN_RELEASE_STAGING_DIR (nothing is made outside the
# prefix), mktemp -d. rc 1 when neither works.
_tn_chain_configs_stage() {
    local parent d=""
    if [[ -z "${TN_ROOT_PREFIX:-}" || -n "${TN_RELEASE_STAGING_DIR:-}" ]] \
        && parent="$(tn_staging_dir 2>/dev/null)"; then
        d="$(mktemp -d "${parent}/tag.$$.XXXXXX" 2>/dev/null)" || d=""
    fi
    if [[ -z "$d" ]]; then
        d="$(mktemp -d 2>/dev/null)" || d=""
    fi
    [[ -n "$d" && -d "$d" && ! -L "$d" ]] || return 1
    printf '%s\n' "$d"
}

# _tn_chain_configs_git DIR ARGS... -- git ARGS for the chain-config helpers,
# as git -C DIR when DIR is not empty: over https only (GIT_ALLOW_PROTOCOL),
# with fd 9 (the update lock a caller holds) closed, and without the caller's
# GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_COMMON_DIR and the other
# variables that locate a repository, so DIR is the repository git reads;
# GIT_CEILING_DIRECTORIES keeps git from taking a repository above DIR. Every
# command but fetch and clone also gets GIT_NO_LAZY_FETCH=1, so a partial clone
# cannot fetch a missing object behind the helper's back. The rc is git's.
_tn_chain_configs_git() {
    local dir="${1:-}"
    shift
    (
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
            GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES \
            GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_NO_LAZY_FETCH
        GIT_ALLOW_PROTOCOL=https
        export GIT_ALLOW_PROTOCOL
        case "${1:-}" in
            fetch|clone) ;;
            *)
                GIT_NO_LAZY_FETCH=1
                export GIT_NO_LAZY_FETCH
                ;;
        esac
        if [[ -z "$dir" ]]; then
            exec git "$@" 9>&-
        fi
        GIT_CEILING_DIRECTORIES="${dir%/*}"
        [[ -n "$GIT_CEILING_DIRECTORIES" ]] || GIT_CEILING_DIRECTORIES=/
        export GIT_CEILING_DIRECTORIES
        exec git -C "$dir" "$@" 9>&-
    )
}

# _tn_chain_configs_why TEXT -- git's reason in TEXT (what git printed on
# stderr): its first "fatal: " or "error: " line, else its last non-empty line;
# control characters are dropped and it is cut at 200 characters. Prints
# nothing for a TEXT without a non-empty line.
_tn_chain_configs_why() {
    local line first="" last=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line//[[:cntrl:]]/}"
        line="${line#"${line%%[![:space:]]*}"}"
        [[ -n "$line" ]] || continue
        case "$line" in
            "fatal: "*|"error: "*) [[ -n "$first" ]] || first="$line" ;;
        esac
        last="$line"
    done <<< "${1:-}"
    [[ -n "$first" ]] || first="$last"
    printf '%s' "${first:0:200}"
}

print_summary() {
    local title="$1"
    shift
    echo ""
    echo "${GREEN}${BOLD}================================================================${RESET}"
    echo "${GREEN}${BOLD}  ${title}${RESET}"
    echo "${GREEN}${BOLD}================================================================${RESET}"
    echo ""
    for item in "$@"; do
        local key="${item%%=*}"
        local value="${item#*=}"
        printf "  ${BOLD}%-22s${RESET} %s\n" "${key}:" "${value}"
    done
    echo ""
    echo "${GREEN}${BOLD}================================================================${RESET}"
    echo ""
}

# -----------------------------------------------------------------------------
# SOURCE VERSION PICKER
# Used by setup-{observer,validator}.sh and by update-node.sh.
# Echoes the chosen ref on stdout; informational output goes to stderr so the
# caller can capture the selection via $(...). Returns 0 on selection, 1 on
# cancel or error.
#
# network-gated: the testnet tag form; the picker offers the tags of its own NETWORK
# Telcoin's testnet release tags (-adiri) sit on a branch parallel to main and
# are the recommended default for testnet operators (per the dev team).
# Main is acceptable for testnet (and is the right default for devnet) but is
# not the recommended default for testnet operators.
#
# Usage: pick_source_version <network>
#   network = "testnet" | "mainnet" | "devnet" | ""  (empty -> show everything)
# -----------------------------------------------------------------------------
# pick_source_version NETWORK [DIR] -- ask which release tag to build (the menu
# goes to stderr, the answer to stdout). Offers the newest final release tag of
# NETWORK (tn_release_tag_final, ordered by tn_release_tag_key) in the checkout DIR
# (default TN_SOURCE_DIR), at or above the oldest release these scripts support,
# or another release tag typed in (a testnet release candidate only so). Never a
# branch, main or a commit id: source builds take release tags only. rc 1 on
# cancel, on a typed value that is not a release tag of NETWORK, and for a
# network without release tags (devnet).
pick_source_version() {
    local network="${1:-}" dir="${2:-$TN_SOURCE_DIR}" min_ver="" latest="" exact current label choice custom
    local i=1 tag_opt=0 custom_opt cancel_opt default_opt
    case "$network" in
        testnet) min_ver="$MIN_SOURCE_VERSION_TESTNET" ;;
        mainnet) min_ver="$MIN_SOURCE_VERSION_MAINNET" ;;
        *)
            print_error "No release tags are built from source for network '${network}'." >&2
            return 1
            ;;
    esac
    if [[ ! -d "${dir}/.git" ]]; then
        print_error "Source directory not found at ${dir}" >&2
        return 1
    fi

    print_step "Fetching release tags from origin..." >&2
    if ! GIT_ALLOW_PROTOCOL=https git -C "$dir" fetch --tags --quiet 9>&- 2>/dev/null; then
        print_warn "git fetch failed -- showing the tags this checkout already has" >&2
    fi
    latest="$(git -C "$dir" tag --list 'v*' 2>/dev/null | while IFS= read -r t; do
            tn_release_tag_final "$network" "$t" || continue
            v="${t#v}"
            v="${v%%-*}"
            if [[ -z "$min_ver" ]] || version_gte "$v" "$min_ver"; then
                printf '%s\n' "$t"
            fi
        done | tn_release_tags_sort | tail -n 1)" || latest=""
    exact="$(git -C "$dir" describe --tags --exact-match HEAD 2>/dev/null)" || exact=""
    current="${exact:-$(git -C "$dir" describe --tags --always 2>/dev/null || echo unknown)}"

    echo "" >&2
    print_info "Network:              ${network}" >&2
    print_info "Current source ref:   ${current}" >&2
    echo "" >&2
    print_info "Release tags to build (branches, main and commit ids are not built):" >&2
    if [[ -n "$latest" ]]; then
        label="${latest}  (latest ${network} release)"
        [[ "$exact" == "$latest" ]] && label="${latest}  <-- current"
        tag_opt=$i
        printf "  %2d) %s\n" "$tag_opt" "$label" >&2
        i=$((i + 1))
    else
        print_warn "No ${network} release tag${min_ver:+ at or above v${min_ver}} in ${dir}." >&2
    fi
    custom_opt=$i
    printf "  %2d) Another %s release tag\n" "$custom_opt" "$network" >&2
    i=$((i + 1))
    cancel_opt=$i
    printf "  %2d) Cancel\n" "$cancel_opt" >&2
    echo "" >&2
    default_opt=$custom_opt
    (( tag_opt > 0 )) && default_opt=$tag_opt

    read -r -p "  Select [1-${cancel_opt}] (default ${default_opt}): " choice >&2
    [[ -z "$choice" ]] && choice=$default_opt
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        print_warn "Invalid selection." >&2
        return 1
    fi
    if (( choice == cancel_opt )); then
        print_info "Cancelled." >&2
        return 1
    fi
    if (( choice == custom_opt )); then
        read -r -p "  ${network} release tag: " custom >&2
        [[ -z "$custom" ]] && { print_info "Cancelled." >&2; return 1; }
        if ! tn_release_tag_ok "$network" "$custom"; then
            print_warn "${custom} is not a ${network} release tag; branches, main and commit ids are not built." >&2
            return 1
        fi
        printf '%s\n' "$custom"
        return 0
    fi
    if (( tag_opt > 0 && choice == tag_opt )); then
        printf '%s\n' "$latest"
        return 0
    fi
    print_warn "Invalid selection." >&2
    return 1
}

# Ask the operator: prepare-only, prepare-and-apply, or cancel. Used by
# update-node.sh; lives in common.sh so it can be reused by future tooling.
# Echoes "prepare" | "prepare_and_apply" | "cancel".
pick_action() {
    echo "" >&2
    echo "  What would you like to do?" >&2
    echo "    1) Prepare only (build/pull now, apply later)" >&2
    echo "    2) Prepare AND apply (build/pull, then immediately apply)" >&2
    echo "    3) Cancel" >&2
    echo "" >&2
    local choice
    read -r -p "  Enter choice [1-3]: " choice >&2
    case "$choice" in
        1) echo "prepare" ;;
        2) echo "prepare_and_apply" ;;
        *) echo "cancel" ;;
    esac
}

# -----------------------------------------------------------------------------
# CORE-4: RELEASES AND IMAGE REPOSITORIES
# -----------------------------------------------------------------------------
#
# Signed releases: SHA256SUMS carries a detached GPG signature (SHA256SUMS.asc)
# that must come from a key in lib/release-keys/*.asc (see the README there).
# Source builds run as the unprivileged build account (TN_BUILD_USER) with its
# own toolchain from a rustup-init pinned by version and sha256; root only
# installs the result. Docker images come from the network's repositories
# (tn_docker_repos_for: TN_TESTNET_IMAGE_REPOS on testnet, TN_DEVNET_IMAGE_REPOS
# on devnet) and run by digest.

# Image repository per network: mainnet TN_MAINNET_IMAGE_REPO and testnet
# TN_TESTNET_IMAGE_REPO, the packages the release pipeline publishes to; devnet the
# Artifact Registry repository its fleet's images are pushed to
# (TN_TESTNET_LEGACY_IMAGE_REPO). Devnet has no signed releases: its images are
# named by digest only, from TN_DEVNET_IMAGE_REPOS (the dev package
# TN_DEV_IMAGE_REPO among them), and no newest-release pick runs there
# (tn_release_tag_final).
readonly TN_DEVNET_IMAGE_REPO="$TN_TESTNET_LEGACY_IMAGE_REPO"

# Every repository a testnet image may come from, space separated: the legacy
# Artifact Registry repository of the releases before signed releases (and of
# DEFAULT_DOCKER_IMAGE), the old single ghcr.io package (TN_GHCR_LEGACY_IMAGE_REPO,
# for recognising a container that runs from it, never for a new pull) and the
# testnet package, which tn_docker_repo_for prints. Mainnet takes only its own
# constant.
readonly TN_TESTNET_IMAGE_REPOS="${GAR_IMAGE_BASE} ${TN_GHCR_LEGACY_IMAGE_REPO} ${TN_TESTNET_IMAGE_REPO}"
# Every repository a devnet image may come from, space separated: the devnet
# repository (tn_docker_repo_for prints it), the old single ghcr.io package (for
# recognising a container that runs from it, never for a new pull) and the dev
# package TN_DEV_IMAGE_REPO. The allow-list for the digests the devnet fleet pins.
readonly TN_DEVNET_IMAGE_REPOS="${GAR_IMAGE_BASE} ${TN_GHCR_LEGACY_IMAGE_REPO} ${TN_DEV_IMAGE_REPO}"

# Release files live at <TN_RELEASE_BASE_URL>/<tag>/<file>.
readonly TN_RELEASE_BASE_URL="https://github.com/Telcoin-Association/telcoin-network/releases/download"

# The P2P committee allowlist sync tool (firewall-setup.sh --p2p-committee) comes
# from a signed release of its own repository, checked against the same keys as
# the node's (tn_p2p_allow_install): files at <TN_P2P_ALLOW_BASE_URL>/<tag>/<file>.
# These scripts pin the tag and the sha256 of its tarball, so a binary that runs
# as root on every validator changes only with a reviewed scripts release, never
# by fetching "latest".
readonly TN_P2P_ALLOW_BASE_URL="https://github.com/Telcoin-Association/tn-p2p-allow-sync/releases/download"
readonly TN_P2P_ALLOW_VERSION="v0.1.3"
# The sha256 of the TN_P2P_ALLOW_VERSION tarball, from the SHA256SUMS of its signed
# release; without a pin the install refuses.
readonly TN_P2P_ALLOW_TARBALL_SHA256="bb5e28e8e46f7b62ded70e10d02a90e6ac31e168d3b28ae45b6613efd6a15531"
# The installed binary (root 0755), and the config format firewall-setup.sh writes
# for it (CONFIG_VERSION=), which its --version must name as its config-version.
readonly TN_P2P_ALLOW_BIN="${TN_ROOT_PREFIX:-}/usr/local/libexec/telcoin/tn-p2p-allow-sync"
readonly TN_P2P_ALLOW_CONFIG_VERSION="1"

# The build account and its home (toolchain, cargo cache, target dir). Not under
# /home, no login shell, member of no other group. Overridable for tests only.
TN_BUILD_USER="${TN_BUILD_USER:-tn-build}"
TN_BUILD_HOME="${TN_BUILD_HOME:-/var/lib/tn-build}"

# rustup-init for the build account, pinned by version and sha256 (the values
# published at static.rust-lang.org/rustup/archive/<version>/<triple>/
# rustup-init.sha256, checked against the downloaded files on 2026-10-15), and
# the toolchain it installs: the channel the node's rust-toolchain.toml names.
readonly TN_RUSTUP_INIT_VERSION="1.29.1"
readonly TN_RUSTUP_INIT_SHA256_X86_64="dda7234360b7f578ca8b0ddcb80145646fa61a67c1720a5abc7051b35c9fcb71"
readonly TN_RUSTUP_INIT_SHA256_AARCH64="15f6e4ce9f583b929c996c91562bad6d4454f3281de858b02cdfdef615fac433"
readonly TN_RUST_TOOLCHAIN="1.94"

# tn_docker_repo_for NETWORK -- print NETWORK's image repository: its constant,
# TN_TESTNET_IMAGE_REPO, TN_MAINNET_IMAGE_REPO or TN_DEVNET_IMAGE_REPO. The
# testnet and mainnet ones are the packages the release pipeline publishes to.
# This is the repository messages and examples name; every repository NETWORK's
# images may come from is tn_docker_repos_for's. rc 1 with the reason on stderr
# when the constant is empty, and for any other NETWORK.
tn_docker_repo_for() {
    local net="${1:-}" repo=""
    case "$net" in
        testnet) repo="$TN_TESTNET_IMAGE_REPO" ;;
        mainnet) repo="$TN_MAINNET_IMAGE_REPO" ;;
        devnet) repo="$TN_DEVNET_IMAGE_REPO" ;;
        *)
            print_warn "No image repository for network '${net}' (testnet, mainnet or devnet)." >&2
            return 1
            ;;
    esac
    if [[ -z "$repo" ]]; then
        print_warn "No ${net} image repository is set, so Docker installs and updates are refused on ${net}." >&2
        return 1
    fi
    printf '%s\n' "$repo"
}

# tn_docker_repos_for NETWORK -- print every repository NETWORK's images may come
# from, space separated: TN_TESTNET_IMAGE_REPOS on testnet, TN_DEVNET_IMAGE_REPOS
# on devnet, tn_docker_repo_for's alone on mainnet. Each list holds
# tn_docker_repo_for's repository. rc 1, with the reason on stderr, for a network
# without a repository.
tn_docker_repos_for() {
    local net="${1:-}" def
    def="$(tn_docker_repo_for "$net")" || return 1
    case "$net" in
        testnet) printf '%s\n' "$TN_TESTNET_IMAGE_REPOS" ;;
        devnet) printf '%s\n' "$TN_DEVNET_IMAGE_REPOS" ;;
        *) printf '%s\n' "$def" ;;
    esac
}

# tn_docker_network_ok NETWORK -- rc 0 when a Docker install or image change may
# go ahead on NETWORK: it has an image repository (tn_docker_repo_for) and, on
# mainnet, these scripts pin its chain configs, without which no mainnet release
# verifies (_tn_release_fetch refuses it) and so no mainnet image resolves.
# Callers ask before anything on the host changes. rc 1 with the reason on stderr.
tn_docker_network_ok() {
    local net="${1:-}"
    tn_docker_repo_for "$net" >/dev/null || return 1
    if [[ "$net" == "mainnet" && -z "$(tn_chain_config_pin mainnet genesis.yaml 2>/dev/null)" ]]; then
        print_warn "No mainnet release can be verified yet: these scripts pin no mainnet chain configs, so Docker installs and image changes are refused on mainnet." >&2
        return 1
    fi
    return 0
}

# tn_docker_repo_ok NETWORK REPO -- rc 0 when REPO is one of the repositories
# NETWORK's images may come from (tn_docker_repos_for): on testnet any in
# TN_TESTNET_IMAGE_REPOS, on devnet any in TN_DEVNET_IMAGE_REPOS, on mainnet
# TN_MAINNET_IMAGE_REPO alone. An exact match: a REPO with whitespace in it is
# never one. This recognises what a node runs; a new pull asks
# tn_docker_pull_repo_ok. rc 1 otherwise, and for a network without one.
tn_docker_repo_ok() {
    local net="${1:-}" repo="${2:-}" repos
    [[ -n "$repo" && ! "$repo" =~ [[:space:]] ]] || return 1
    repos="$(tn_docker_repos_for "$net" 2>/dev/null)" || return 1
    case " ${repos} " in
        *" ${repo} "*) return 0 ;;
    esac
    return 1
}

# tn_docker_pull_repos_for NETWORK -- print every repository a new pull for
# NETWORK may take an image from, space separated: tn_docker_repos_for's list
# without TN_GHCR_LEGACY_IMAGE_REPO, which holds no release. rc 1, with the reason
# on stderr, for a network without a repository.
tn_docker_pull_repos_for() {
    local net="${1:-}" repos r out=""
    repos="$(tn_docker_repos_for "$net")" || return 1
    for r in $repos; do
        [[ "$r" != "$TN_GHCR_LEGACY_IMAGE_REPO" ]] || continue
        out="${out:+${out} }${r}"
    done
    printf '%s\n' "$out"
}

# tn_docker_pull_repo_ok NETWORK REPO -- rc 0 when a new install, update or image
# change on NETWORK may pull from REPO: tn_docker_repo_ok, and REPO is not
# TN_GHCR_LEGACY_IMAGE_REPO. An exact match. rc 1 otherwise. Prints nothing.
tn_docker_pull_repo_ok() {
    local net="${1:-}" repo="${2:-}"
    [[ "$repo" != "$TN_GHCR_LEGACY_IMAGE_REPO" ]] || return 1
    tn_docker_repo_ok "$net" "$repo"
}

# tn_registry_token REPO -- print the anonymous pull token REPO's registry wants:
# for ghcr.io/<path> the "token" field of https://ghcr.io/token?scope=
# repository:<path>:pull (ghcr asks for one even for a public package). Prints
# nothing, rc 0, for any other registry. rc 1 and nothing when ghcr gives none:
# a 401, 403 or 404 there means the package is not public or does not exist,
# and the registry counts as unreadable.
tn_registry_token() {
    local repo="${1:-}" host path json tok
    host="${repo%%/*}"
    path="${repo#*/}"
    [[ "$host" == "ghcr.io" ]] || return 0
    [[ "$path" =~ ^[a-z0-9][a-z0-9._/-]*$ ]] || return 1
    json="$(curl --proto '=https' --tlsv1.2 -sf --max-time 10 -A 'telcoin-node-scripts' \
        --url "https://ghcr.io/token?scope=repository:${path}:pull" 2>/dev/null)" || return 1
    tok="$(printf '%s' "$json" | tr -d '\r\n' | sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
    [[ -n "$tok" && "$tok" =~ ^[A-Za-z0-9._~+/=-]+$ ]] || return 1
    printf '%s\n' "$tok"
}

# _tn_registry_auth REPO -- set TN_REGISTRY_TOKEN to REPO's pull token
# (tn_registry_token; empty for a registry that wants none) without a subshell,
# so lookups share it: a token is kept for the last repository that gave one
# (_TN_REGISTRY_TOKEN_REPO, _TN_REGISTRY_TOKEN_KEPT) and reused for 120 seconds
# (_TN_REGISTRY_TOKEN_AT, by SECONDS), well inside a pull token's lifetime. A
# function that makes several lookups runs this first in its own shell, so the
# $(...) subshells of the lookups find the token kept. rc 1, TN_REGISTRY_TOKEN
# empty, when the registry gives no token; a failure is not kept.
_tn_registry_auth() {
    local repo="${1:-}" tok
    TN_REGISTRY_TOKEN=""
    if [[ -n "$repo" && "$repo" == "${_TN_REGISTRY_TOKEN_REPO:-}" ]] \
        && (( SECONDS - ${_TN_REGISTRY_TOKEN_AT:-0} < 120 )); then
        TN_REGISTRY_TOKEN="${_TN_REGISTRY_TOKEN_KEPT:-}"
        return 0
    fi
    tok="$(tn_registry_token "$repo")" || return 1
    TN_REGISTRY_TOKEN="$tok"
    if [[ -n "$tok" ]]; then
        _TN_REGISTRY_TOKEN_REPO="$repo"
        _TN_REGISTRY_TOKEN_KEPT="$tok"
        _TN_REGISTRY_TOKEN_AT="$SECONDS"
    fi
    return 0
}

# _tn_registry_get REPO SUBPATH [curl-args...] -- curl https://<host>/v2/<path>/SUBPATH
# of REPO with REPO's pull token (_tn_registry_auth) as a Bearer header when it
# has one. rc 1 when the token or the request fails.
_tn_registry_get() {
    local repo="${1:-}" sub="${2:-}" host path
    shift 2
    host="${repo%%/*}"
    path="${repo#*/}"
    _tn_registry_auth "$repo" || return 1
    if [[ -n "$TN_REGISTRY_TOKEN" ]]; then
        curl --proto '=https' --tlsv1.2 --max-time 10 -H "Authorization: Bearer ${TN_REGISTRY_TOKEN}" "$@" \
            --url "https://${host}/v2/${path}/${sub}" 2>/dev/null
    else
        curl --proto '=https' --tlsv1.2 --max-time 10 "$@" \
            --url "https://${host}/v2/${path}/${sub}" 2>/dev/null
    fi
}

# tn_registry_tags REPO -- print the v* tags the registry lists for REPO
# (tags/list, with REPO's pull token), one per line, unfiltered and unordered:
# callers keep the release tags they want (tn_release_tag_ok or _final) and
# order them with tn_release_tags_sort. rc 1 when the registry cannot be read.
tn_registry_tags() {
    local repo="${1:-}" json
    [[ "$repo" == */* ]] || return 1
    _tn_registry_auth "$repo" || return 1
    json="$(_tn_registry_get "$repo" tags/list -sf)" || return 1
    printf '%s' "$json" | grep -oE '"v[0-9]+[.][0-9]+[.][0-9]+[A-Za-z0-9._-]*"' | tr -d '"'
    return 0
}

# tn_registry_digest REPO TAG -- print the manifest digest (sha256:<64 hex>) the
# registry serves for REPO:TAG, from the Docker-Content-Digest header of a HEAD
# request (registry v2 API over https, with REPO's pull token). rc 1 when there
# is none.
tn_registry_digest() {
    local repo="${1:-}" tag="${2:-}" hdr d
    [[ "$repo" == */* && "$tag" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
    _tn_registry_auth "$repo" || return 1
    hdr="$(_tn_registry_get "$repo" "manifests/${tag}" -fsSI \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json')" || return 1
    hdr="$(tr -d '\r' <<< "$hdr")"
    d="$(awk 'tolower($1) == "docker-content-digest:" { print $2; exit }' <<< "$hdr")"
    [[ "$d" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "$d"
}

# tn_docker_local_digest IMAGE -- print IMAGE by digest: IMAGE itself when it is
# <repo>@sha256:<hex>; for <repo>:<tag>, the RepoDigests entry for <repo> of the
# image Docker already holds under that name (docker image inspect; nothing is
# pulled). rc 1 when Docker holds no such digest.
tn_docker_local_digest() {
    local img="${1:-}" repo d out
    [[ -n "$img" && "$img" != -* && ! "$img" =~ [[:space:]] ]] || return 1
    case "$img" in
        *@sha256:*)
            [[ "$img" =~ ^[^@]+@sha256:[0-9a-f]{64}$ ]] || return 1
            printf '%s\n' "$img"
            return 0
            ;;
    esac
    repo="${img%:*}"
    [[ -n "$repo" && "$repo" != "$img" ]] || return 1
    out="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$img" 2>/dev/null)" || out=""
    d="$(awk -v r="${repo}@" 'index($0, r) == 1 { print; exit }' <<< "$out")"
    [[ "$d" =~ ^[^@[:space:]]+@sha256:[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "$d"
}

# _tn_c4_say KIND MESSAGE [progress-fn] -- progress-fn, else stderr. The
# progress-fn's stdout goes to stderr too: the helpers that report progress print
# their result on stdout, and callers capture it with $(...).
_tn_c4_say() {
    _tn_guard_say "$@" >&2
}

# _tn_release_triple -- the release target triple of this host's architecture.
_tn_release_triple() {
    case "$(uname -m 2>/dev/null)" in
        x86_64|amd64) printf 'x86_64-unknown-linux-gnu\n' ;;
        aarch64|arm64) printf 'aarch64-unknown-linux-gnu\n' ;;
        *) return 1 ;;
    esac
}

# _tn_release_keys_dir -- lib/release-keys beside this file (TN_RELEASE_KEYS_DIR
# overrides it for tests).
_tn_release_keys_dir() {
    if [[ -n "${TN_RELEASE_KEYS_DIR:-}" ]]; then
        printf '%s\n' "$TN_RELEASE_KEYS_DIR"
        return 0
    fi
    printf '%s/release-keys\n' "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
}

# tn_staging_dir -- print the release staging directory, /var/lib/telcoin-staging,
# created root 0700 when missing. rc 1 when it is a symlink, not root-owned, or
# not exactly 0700 (or a parent fails tn_root_dir_ok), 2 when it cannot be
# created. TN_RELEASE_STAGING_DIR (tests) names an existing 0700 directory of
# the current user instead.
tn_staging_dir() {
    local d="${TN_RELEASE_STAGING_DIR:-}" st
    if [[ -n "$d" ]]; then
        [[ -d "$d" && ! -L "$d" ]] || return 1
        st="$(stat -c '%u %a' -- "$d" 2>/dev/null)" || return 1
        [[ "$st" == "$(id -u) 700" ]] || return 1
        printf '%s\n' "$d"
        return 0
    fi
    d="/var/lib/telcoin-staging"
    if [[ ! -e "$d" && ! -L "$d" ]]; then
        install -d -o root -g root -m 0700 -- "$d" 2>/dev/null || return 2
    fi
    tn_root_dir_ok "$d" || return 1
    st="$(stat -c '%a' -- "$d" 2>/dev/null)" || return 1
    [[ "$st" == "700" ]] || return 1
    printf '%s\n' "$d"
}

# _tn_release_cleanup DIR -- stop any gpg-agent started under DIR/gnupg and
# remove DIR.
_tn_release_cleanup() {
    [[ -n "${1:-}" && -d "$1" && ! -L "$1" ]] || return 0
    if [[ -d "$1/gnupg" ]] && command -v gpgconf >/dev/null 2>&1; then
        GNUPGHOME="$1/gnupg" gpgconf --kill all >/dev/null 2>&1 || true
    fi
    rm -rf -- "$1"
}

# _tn_release_get URL OUT MAX_BYTES MAX_SECONDS -- one https download. rc 2 on
# any failure (OUT removed).
_tn_release_get() {
    if ! curl --proto '=https' --tlsv1.2 -fsSL --max-time "$4" --max-filesize "$3" \
        -o "$2" --url "$1" 2>/dev/null; then
        rm -f -- "$2"
        return 2
    fi
    [[ -f "$2" && ! -L "$2" ]] || return 2
}

# _tn_release_keyring DIR -- dearmor every lib/release-keys/*.asc into
# DIR/keyring.gpg and write each key's primary fingerprint to DIR/allow (one per
# line). rc 1 when there is no key file, 2 when gpg fails.
_tn_release_keyring() {
    local d="$1" kdir k n=0 f
    kdir="$(_tn_release_keys_dir)"
    ( umask 077; mkdir -p -- "$d/gnupg" ) || return 2
    : > "$d/keyring.gpg" || return 2
    : > "$d/allow" || return 2
    for k in "$kdir"/*.asc; do
        [[ -f "$k" && ! -L "$k" ]] || continue
        GNUPGHOME="$d/gnupg" gpg --batch --no-tty --quiet --dearmor < "$k" >> "$d/keyring.gpg" 2>/dev/null || return 2
        f="$(GNUPGHOME="$d/gnupg" gpg --batch --no-tty --quiet --with-colons --import-options show-only --import < "$k" 2>/dev/null \
            | awk -F: '$1 == "pub" { want = 1; next } $1 == "fpr" && want { print $10; want = 0 }')" || return 2
        [[ -n "$f" ]] || return 2
        printf '%s\n' "$f" >> "$d/allow" || return 2
        n=$((n + 1))
    done
    (( n > 0 )) || return 1
    return 0
}

# _tn_gpg_status_verdict ALLOW -- judge the gpg status lines on stdin (gpgv
# --status-fd, or git verify-tag --raw) against ALLOW, a file of allowlisted
# primary key fingerprints, one per line. rc 0 when some GOODSIG is followed by
# a VALIDSIG whose primary key fingerprint (its last field) is in ALLOW, and no
# line says BADSIG (by any key), EXPKEYSIG, REVKEYSIG or EXPSIG. A signature by
# a key that is not in the keyring (NO_PUBKEY, or ERRSIG with code 9) refuses
# nothing by itself: such a signer is one whose key has not shipped here yet.
# Any other ERRSIG refuses. Prints one line, "<verdict> [<key id>...]": GOOD on
# rc 0; on rc 1 the refusing keyword, or NOSIG when no listed key made a good
# signature. The key ids are those of the signatures by keys not in the
# keyring, each once. The one parser for release files and release tags.
_tn_gpg_status_verdict() {
    local allow="$1" tag kw rest fpr id code x good=0 ok=0 bad="" unknown=""
    while read -r tag kw rest; do
        [[ "$tag" == "[GNUPG:]" ]] || continue
        case "$kw" in
            BADSIG|EXPKEYSIG|REVKEYSIG|EXPSIG)
                [[ -n "$bad" ]] || bad="$kw"
                ;;
            NO_PUBKEY|ERRSIG)
                # ERRSIG <keyid> <pkalgo> <hashalgo> <class> <time> <code> [<fpr>]
                read -r id x x x x code x <<< "$rest"
                [[ "$kw" == NO_PUBKEY ]] && code=9
                if [[ "$code" != 9 || ! "$id" =~ ^[0-9A-F]{16,40}$ ]]; then
                    [[ -n "$bad" ]] || bad="ERRSIG"
                else
                    case " ${unknown} " in
                        *" ${id} "*) ;;
                        *) unknown="${unknown:+${unknown} }${id}" ;;
                    esac
                fi
                ;;
            GOODSIG) good=1 ;;
            VALIDSIG)
                fpr="${rest##* }"
                if [[ "$good" -eq 1 && "$fpr" =~ ^[0-9A-F]{40}$ ]] && grep -qxF -- "$fpr" "$allow"; then
                    ok=1
                fi
                good=0
                ;;
        esac
    done
    if [[ -n "$bad" ]]; then
        printf '%s%s\n' "$bad" "${unknown:+ ${unknown}}"
        return 1
    fi
    if [[ "$ok" -ne 1 ]]; then
        printf 'NOSIG%s\n' "${unknown:+ ${unknown}}"
        return 1
    fi
    printf 'GOOD%s\n' "${unknown:+ ${unknown}}"
    return 0
}

# _tn_release_sig_ok DIR -- gpgv over DIR/SHA256SUMS with DIR/SHA256SUMS.asc and
# DIR/keyring.gpg (the keys of lib/release-keys), judged by
# _tn_gpg_status_verdict against DIR/allow: its rc and its one line.
_tn_release_sig_ok() {
    local d="$1" out
    out="$(GNUPGHOME="$d/gnupg" gpgv --status-fd 1 --keyring "$d/keyring.gpg" \
        "$d/SHA256SUMS.asc" "$d/SHA256SUMS" 2>/dev/null)" || true
    _tn_gpg_status_verdict "$d/allow" <<< "$out"
}

# _tn_release_sums_shape FILE PREFIX SUFFIX LABEL WHAT [NAME...] -- rc 0 when FILE
# (SHA256SUMS) has only "<64 hex>  <name>" lines, each name once, that name
# exactly the NAMEs and one tarball PREFIX<arch>SUFFIX (<arch> of a-z, 0-9 and _),
# so SHA256SUMS holds one line more than there are NAMEs. Prints the reason on
# rc 1: a name outside that set is "not part of a LABEL release", a list short of
# it "must name exactly WHAT".
_tn_release_sums_shape() {
    local f="$1" pre="$2" suf="$3" label="$4" what="$5" line name mid want known n=0 tars=0 seen=" " re
    shift 5
    re='^[0-9a-f]{64}  [A-Za-z0-9._/-]+$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ ! "$line" =~ $re ]]; then
            printf 'malformed line in SHA256SUMS\n'
            return 1
        fi
        name="${line#*  }"
        case "$seen" in
            *" ${name} "*) printf 'SHA256SUMS names %s twice\n' "$name"; return 1 ;;
        esac
        seen="${seen}${name} "
        known=false
        for want in "$@"; do
            if [[ "$name" == "$want" ]]; then
                known=true
            fi
        done
        if [[ "$known" != "true" ]]; then
            mid="${name#"$pre"}"
            mid="${mid%"$suf"}"
            if [[ "$name" == "$pre"*"$suf" && "$mid" =~ ^[a-z0-9_]+$ ]]; then
                tars=$((tars + 1))
            else
                printf 'SHA256SUMS names %s, which is not part of a %s release\n' "$name" "$label"
                return 1
            fi
        fi
        n=$((n + 1))
    done < "$f"
    if [[ "$n" -ne $(($# + 1)) || "$tars" -ne 1 ]]; then
        printf 'SHA256SUMS must name exactly %s\n' "$what"
        return 1
    fi
    return 0
}

# _tn_release_sums_names FILE TAG NETWORK -- rc 0 when FILE (SHA256SUMS) has only
# "<64 hex>  <name>" lines naming exactly IMAGE_DIGEST, one
# telcoin-network-TAG-<triple>.tar.gz and NETWORK's chain-configs/<dir>/
# committee.yaml, genesis.yaml and parameters.yaml, each once. Prints the reason
# on rc 1.
_tn_release_sums_names() {
    local f="$1" tag="$2" net="$3" cc
    case "$net" in
        testnet) cc="chain-configs/testnet" ;;
        mainnet) cc="chain-configs/mainnet" ;;
        *) printf 'no release channel for network %s\n' "$net"; return 1 ;;
    esac
    _tn_release_sums_shape "$f" "telcoin-network-${tag}-" "-unknown-linux-gnu.tar.gz" "$net" \
        "IMAGE_DIGEST, the tarball and the three ${cc} files" \
        IMAGE_DIGEST "${cc}/committee.yaml" "${cc}/genesis.yaml" "${cc}/parameters.yaml"
}

# _tn_release_sum FILE NAME -- the hash SHA256SUMS FILE gives NAME.
_tn_release_sum() {
    awk -v n="$2" 'substr($0, 67) == n { print substr($0, 1, 64); exit }' "$1"
}

# _tn_release_file_ok DIR NAME -- rc 0 when DIR/NAME is a regular file whose
# sha256 is the one DIR/SHA256SUMS gives it.
_tn_release_file_ok() {
    local want got
    want="$(_tn_release_sum "$1/SHA256SUMS" "$2")"
    [[ -n "$want" && -f "$1/$2" && ! -L "$1/$2" ]] || return 1
    got="$(sha256sum < "$1/$2" 2>/dev/null)" || return 1
    [[ "${got%% *}" == "$want" ]]
}

# _tn_release_tools_ok [progress-fn] -- rc 0 when curl, gpg, gpgv and sha256sum,
# which every release check needs, are installed; rc 2 naming the first missing.
_tn_release_tools_ok() {
    local f
    for f in curl gpg gpgv sha256sum; do
        if ! command -v "$f" >/dev/null 2>&1; then
            _tn_c4_say warn "${f} is not installed; a release cannot be checked without it." "${1:-}"
            return 2
        fi
    done
    return 0
}

# _tn_release_open TAG BASE_URL [progress-fn] -- the steps every signed release
# shares, whatever it holds: a new staging directory (rel.<pid>.XXXXXX under
# tn_staging_dir, printed on stdout), the keyring of lib/release-keys,
# SHA256SUMS and SHA256SUMS.asc from BASE_URL (1 MiB and 60 s each) and the
# signature over SHA256SUMS (_tn_release_sig_ok). TAG names the release in the
# messages. rc 1 refused, 2 network or I/O; the staging directory is removed on
# every failure.
_tn_release_open() {
    local tag="${1:-}" base="${2:-}" fn="${3:-}" parent stg why f sigrc unknown
    parent="$(tn_staging_dir)" || {
        _tn_c4_say warn "The staging directory is not a root-owned 0700 directory; nothing was downloaded." "$fn"
        return 1
    }
    stg="$(mktemp -d "${parent}/rel.$$.XXXXXX")" || return 2
    _tn_release_keyring "$stg" || {
        f=$?
        _tn_release_cleanup "$stg"
        if [[ "$f" -eq 1 ]]; then
            _tn_c4_say warn "No release signing key in $(_tn_release_keys_dir) (*.asc); a release cannot be checked without one." "$fn"
            return 1
        fi
        _tn_c4_say warn "Could not read the release signing keys in $(_tn_release_keys_dir)." "$fn"
        return 2
    }
    for f in SHA256SUMS SHA256SUMS.asc; do
        if ! _tn_release_get "${base}/${f}" "${stg}/${f}" 1048576 60; then
            _tn_c4_say warn "Could not download ${base}/${f}." "$fn"
            _tn_release_cleanup "$stg"
            return 2
        fi
    done
    sigrc=0
    why="$(_tn_release_sig_ok "$stg")" || sigrc=$?
    unknown=""
    case "$why" in
        *" "*) unknown="${why#* }" ;;
    esac
    why="${why%% *}"
    if [[ $sigrc -ne 0 ]]; then
        case "$why" in
            BADSIG) why="a signature does not match SHA256SUMS (BADSIG)" ;;
            EXPKEYSIG) why="a signature was made by an expired key (EXPKEYSIG)" ;;
            REVKEYSIG) why="a signature was made by a revoked key (REVKEYSIG)" ;;
            EXPSIG) why="a signature has expired (EXPSIG)" ;;
            ERRSIG) why="a signature could not be checked (ERRSIG)" ;;
            *)
                why="no good signature by a key in $(_tn_release_keys_dir)"
                [[ -z "$unknown" ]] || why="${why}; it is signed only by key ${unknown}, which is not there"
                ;;
        esac
        _tn_c4_say warn "Release ${tag}: SHA256SUMS is not verified: ${why}. Nothing from this release is used." "$fn"
        _tn_release_cleanup "$stg"
        return 1
    fi
    if [[ -n "$unknown" ]]; then
        _tn_c4_say warn "Release ${tag}: SHA256SUMS.asc also carries a signature by key ${unknown}, which is not in $(_tn_release_keys_dir), so that signature was not checked. The release is taken on the good signature by a listed key; update-scripts.sh brings newer keys." "$fn"
    fi
    printf '%s\n' "$stg"
}

# _tn_release_fetch_asset DIR BASE_URL TAG NAME WHAT MAX_BYTES MAX_SECONDS
# [progress-fn] -- download NAME, which the verified DIR/SHA256SUMS must list,
# from BASE_URL into DIR (at most MAX_BYTES in MAX_SECONDS) and check it against
# its line. WHAT names NAME when the list lacks it. rc 1 refused, 2 network or
# I/O; DIR stays for the caller to remove.
_tn_release_fetch_asset() {
    local stg="$1" base="$2" tag="$3" name="$4" what="$5" max="$6" secs="$7" fn="${8:-}"
    if [[ -z "$(_tn_release_sum "${stg}/SHA256SUMS" "$name")" ]]; then
        _tn_c4_say warn "Release ${tag} has no ${what}." "$fn"
        return 1
    fi
    if ! _tn_release_get "${base}/${name}" "${stg}/${name}" "$max" "$secs"; then
        _tn_c4_say warn "Could not download ${base}/${name}." "$fn"
        return 2
    fi
    if ! _tn_release_file_ok "$stg" "$name"; then
        _tn_c4_say warn "Release ${tag}: ${name} does not match its SHA256SUMS line." "$fn"
        return 1
    fi
    return 0
}

# _tn_release_fetch TAG NETWORK BASE_URL MODE [progress-fn] -- download and check
# a node release into a new staging directory (printed on stdout): SHA256SUMS and
# its signature first (_tn_release_open: gpgv against lib/release-keys), then the
# names it lists, the chain-config hashes against this script release's pins,
# IMAGE_DIGEST and, in MODE full, this host's tarball, each against its line. rc 1
# refused, 2 network or I/O, 3 TAG is not a NETWORK release tag or NETWORK is
# devnet, which has no signed releases (nothing is downloaded). The staging
# directory is removed on every failure.
_tn_release_fetch() {
    local tag="${1:-}" net="${2:-}" base="${3:-}" mode="${4:-full}" fn="${5:-}"
    local stg why f want got triple tarball cc img
    if [[ "$net" == "devnet" ]]; then
        _tn_c4_say warn "Devnet has no signed releases, so ${tag:-(empty)} names no release to fetch: devnet images run by digest." "$fn"
        return 3
    fi
    if ! tn_release_tag_ok "$net" "$tag"; then
        _tn_c4_say warn "${tag:-(empty)} is not a ${net:-(no network)} release tag ($(tn_release_tag_grammar))." "$fn"
        return 3
    fi
    [[ -n "$base" ]] || base="${TN_RELEASE_BASE_URL}/${tag}"
    base="${base%/}"
    _tn_release_tools_ok "$fn" || return 2
    triple="$(_tn_release_triple)" || triple=""
    if [[ "$mode" == "full" && -z "$triple" ]]; then
        _tn_c4_say warn "No release binary is published for this architecture ($(uname -m 2>/dev/null))." "$fn"
        return 1
    fi
    stg="$(_tn_release_open "$tag" "$base" "$fn")" || return $?
    if ! why="$(_tn_release_sums_names "${stg}/SHA256SUMS" "$tag" "$net")"; then
        _tn_c4_say warn "Release ${tag}: ${why}." "$fn"
        _tn_release_cleanup "$stg"
        return 1
    fi
    # The chain-config lines must carry the hashes this script release pins.
    cc="chain-configs/${net}"
    for f in committee.yaml genesis.yaml parameters.yaml; do
        want="$(tn_chain_config_pin "$net" "$f")"
        got="$(_tn_release_sum "${stg}/SHA256SUMS" "${cc}/${f}")"
        if [[ -z "$want" ]]; then
            _tn_c4_say warn "Release ${tag}: these scripts pin no sha256 for ${net} ${f} yet, so the release's chain configs cannot be checked." "$fn"
            _tn_release_cleanup "$stg"
            return 1
        fi
        if ! tn_chain_config_pin_ok "$net" "$f" "$got"; then
            _tn_c4_say warn "Release ${tag}: ${cc}/${f} has sha256 ${got}, but these scripts pin ${want// / or }. Update the scripts (update-scripts.sh) before using this release." "$fn"
            _tn_release_cleanup "$stg"
            return 1
        fi
    done
    if ! _tn_release_get "${base}/IMAGE_DIGEST" "${stg}/IMAGE_DIGEST" 4096 60; then
        _tn_c4_say warn "Could not download ${base}/IMAGE_DIGEST." "$fn"
        _tn_release_cleanup "$stg"
        return 2
    fi
    img="$(cat -- "${stg}/IMAGE_DIGEST" 2>/dev/null)" || img=""
    if ! _tn_release_file_ok "$stg" IMAGE_DIGEST \
        || [[ "$(awk 'END { print NR }' "${stg}/IMAGE_DIGEST")" != "1" ]] \
        || [[ ! "$img" =~ ^[a-z0-9][a-z0-9._/-]*@sha256:[0-9a-f]{64}$ ]]; then
        _tn_c4_say warn "Release ${tag}: IMAGE_DIGEST does not match SHA256SUMS or is not one <repository>@sha256:<digest> line." "$fn"
        _tn_release_cleanup "$stg"
        return 1
    fi
    if [[ "$mode" == "full" ]]; then
        tarball="telcoin-network-${tag}-${triple}.tar.gz"
        _tn_release_fetch_asset "$stg" "$base" "$tag" "$tarball" "${triple} tarball" 1073741824 1800 "$fn" || {
            f=$?
            _tn_release_cleanup "$stg"
            return $f
        }
    fi
    printf '%s\n' "$stg"
    return 0
}

# tn_fetch_verified_release TAG NETWORK [BASE_URL] [progress-fn] -- download
# SHA256SUMS, SHA256SUMS.asc, IMAGE_DIGEST and this host's tarball for release
# TAG into a new root-only directory under /var/lib/telcoin-staging, and check
# them: the signature with gpgv against the keys in lib/release-keys (a GOODSIG
# and VALIDSIG by a listed primary key; any BADSIG, EXPKEYSIG, REVKEYSIG or
# EXPSIG refuses; a further signature by a key that is not there, NO_PUBKEY or
# ERRSIG, is a warning that names its key id), the names SHA256SUMS lists, its
# chain-config hashes against this script release's pins, and each file's hash.
# BASE_URL defaults to the GitHub release of TAG. Prints the tarball path; the
# verified SHA256SUMS sits beside it (TN_RELEASE_SUMS is set to it when the
# function is not run in a subshell). The caller removes that directory when
# done. rc 1 verification failed, 2 network or I/O, 3 TAG is not a NETWORK
# release tag; nothing is left behind on failure.
tn_fetch_verified_release() {
    local tag="${1:-}" net="${2:-}" stg rc=0
    stg="$(_tn_release_fetch "$tag" "$net" "${3:-}" full "${4:-}")" || rc=$?
    [[ $rc -eq 0 ]] || return $rc
    TN_RELEASE_SUMS="${stg}/SHA256SUMS"
    printf '%s/telcoin-network-%s-%s.tar.gz\n' "$stg" "$tag" "$(_tn_release_triple)"
}

# tn_fetch_release_image TAG NETWORK [BASE_URL] [progress-fn] -- the release's
# image by digest: IMAGE_DIGEST from a release checked as in
# tn_fetch_verified_release (no tarball), which must name an image by digest of a
# repository a new pull for NETWORK takes (tn_docker_image_allowed and
# tn_docker_pull_repo_ok: on mainnet TN_MAINNET_IMAGE_REPO alone, on testnet
# TN_TESTNET_IMAGE_REPO or the legacy Artifact Registry repository, never
# TN_GHCR_LEGACY_IMAGE_REPO). Prints <repo>@sha256:<digest>; the staging
# directory is removed. rc as tn_fetch_verified_release; 1 also when the image is
# not NETWORK's, with a message that names it and the repository it must be from.
tn_fetch_release_image() {
    local tag="${1:-}" net="${2:-}" fn="${4:-}" stg img want rc=0
    stg="$(_tn_release_fetch "$tag" "$net" "${3:-}" image "$fn")" || rc=$?
    [[ $rc -eq 0 ]] || return $rc
    img="$(cat -- "${stg}/IMAGE_DIGEST")" || img=""
    _tn_release_cleanup "$stg"
    if ! TN_DOCKER_REQUIRE_DIGEST=1 tn_docker_image_allowed "$img" "$net" \
        || ! tn_docker_pull_repo_ok "$net" "${img%%@*}"; then
        want="$(tn_docker_pull_repos_for "$net" 2>/dev/null)" || want=""
        _tn_c4_say warn "Release ${tag}: IMAGE_DIGEST names ${img:-nothing}, but a ${net} release image is <repository>@sha256:<digest> from ${want// / or }. The release is refused and nothing was pulled; report it to the node team." "$fn"
        return 1
    fi
    printf '%s\n' "$img"
}

# tn_release_extract_binary TARBALL OUT [BINARY] -- write BINARY (default
# telcoin-network) from a verified release TARBALL (<project>-<tag>-<triple>.tar.gz)
# to OUT, mode 0755. The tarball must list exactly BINARY, LICENSE-APACHE,
# LICENSE-MIT and NOTICE under its top directory, the binary as a regular file;
# nothing else is extracted and no owner or mode is taken from the archive. rc 1
# refused, 2 I/O.
tn_release_extract_binary() {
    local tarball="${1:-}" out="${2:-}" bin="${3:-telcoin-network}" dir listing want kind
    [[ -f "$tarball" && ! -L "$tarball" && -n "$out" && ! -L "$out" ]] || return 1
    dir="${tarball##*/}"
    dir="${dir%.tar.gz}"
    listing="$(tar -tzf "$tarball" 2>/dev/null)" || return 2
    listing="$(printf '%s\n' "$listing" | awk -v d="${dir}/" '$0 != d' | LC_ALL=C sort)"
    want="$(printf '%s\n' "${dir}/LICENSE-APACHE" "${dir}/LICENSE-MIT" "${dir}/NOTICE" "${dir}/${bin}" | LC_ALL=C sort)"
    if [[ "$listing" != "$want" ]]; then
        print_warn "${tarball##*/} must hold exactly ${bin}, LICENSE-APACHE, LICENSE-MIT and NOTICE under ${dir}/." >&2
        return 1
    fi
    kind="$(tar -tvzf "$tarball" "${dir}/${bin}" 2>/dev/null | head -n 1)" || kind=""
    if [[ "${kind:0:1}" != "-" ]]; then
        print_warn "${dir}/${bin} in ${tarball##*/} is not a regular file." >&2
        return 1
    fi
    rm -f -- "$out"
    if ! ( umask 077; tar -xzOf "$tarball" "${dir}/${bin}" > "$out" ) 2>/dev/null; then
        rm -f -- "$out"
        return 2
    fi
    if [[ ! -s "$out" ]]; then
        rm -f -- "$out"
        return 1
    fi
    chmod 0755 -- "$out" || return 2
}

# tn_release_version_ok TEXT NETWORK REF -- rc 0 when TEXT, a node binary's
# --version output, fits NETWORK and REF: its "Version:" is REF's x.y.z (when
# REF carries one), it has exactly one "Build Features:" line, which is empty on
# network-gated: the testnet build features; a mainnet build must have none
# mainnet and on testnet lists adiri and nothing but adiri and faucet (the adiri
# feature turns faucet on). The reason goes to stderr on rc 1.
tn_release_version_ok() {
    # network-gated: has_adiri counts the testnet feature, checked in the testnet arm only
    local text="${1:-}" net="${2:-}" ref="${3:-}" want="" ver n feats f has_adiri=0 re
    local -a list
    re='([0-9]+[.][0-9]+[.][0-9]+)'
    if [[ "$ref" =~ $re ]]; then
        want="${BASH_REMATCH[1]}"
    fi
    ver="$(awk '{ for (i = 1; i < NF; i++) if ($i == "Version:") { print $(i + 1); exit } }' <<< "$text")" || ver=""
    if [[ -n "$want" && "$ver" != "$want" ]]; then
        print_warn "The binary reports version ${ver:-none}, not ${want} (${ref})." >&2
        return 1
    fi
    n="$(printf '%s\n' "$text" | grep -c '^Build Features:')" || n=0
    if [[ "$n" != "1" ]]; then
        print_warn "The binary's --version has ${n} Build Features lines; expected one." >&2
        return 1
    fi
    feats="$(printf '%s\n' "$text" | sed -n 's/^Build Features:[[:space:]]*//p' | tr -d '[:space:]')"
    case "$net" in
        mainnet)
            if [[ -n "$feats" ]]; then
                print_warn "This build has the features ${feats}; a mainnet build has none." >&2
                return 1
            fi
            ;;
        testnet)
            list=()
            [[ -z "$feats" ]] || IFS=',' read -r -a list <<< "$feats"
            for f in ${list[@]+"${list[@]}"}; do
                case "$f" in
                    adiri) has_adiri=1 ;;  # network-gated: testnet arm: the testnet build feature
                    faucet) ;;
                    *)
                        # network-gated: testnet arm: names the features a testnet build may have
                        print_warn "This build has the feature ${f}; a testnet build has adiri (and faucet) only." >&2
                        return 1
                        ;;
                esac
            done
            if [[ "$has_adiri" -ne 1 ]]; then  # network-gated: testnet arm: a testnet build needs the feature
                # network-gated: testnet arm: names the feature a testnet build lacks
                print_warn "This build lacks the adiri feature a testnet build needs (features: ${feats:-none})." >&2
                return 1
            fi
            ;;
        *)
            print_warn "No build rule for network '${net}'." >&2
            return 1
            ;;
    esac
    return 0
}

# _tn_exec_closed CMD [ARG...] -- exec CMD with every file descriptor above 2
# closed: the update lock (fd 9), the --json event channel (fd 3) and anything
# else this script holds open. Run it in a subshell; it replaces that shell.
_tn_exec_closed() {
    local p n fds=""
    for p in /proc/self/fd/*; do
        n="${p##*/}"
        if [[ "$n" =~ ^[0-9]+$ ]]; then
            fds="${fds} ${n}"
        fi
    done
    [[ -n "$fds" ]] || fds="3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20"
    for n in $fds; do
        if (( n > 2 )); then
            eval "exec ${n}>&-"
        fi
    done
    exec "$@"
}

# _tn_uid_procs_alive UID -- rc 0 when a process whose real uid is UID is alive
# (zombies, which can no longer run or fork, do not count).
_tn_uid_procs_alive() {
    local s k v rest state ruid
    for s in /proc/[0-9]*/status; do
        state=""
        ruid=""
        while read -r k v rest; do
            case "$k" in
                State:) state="$v" ;;
                Uid:) ruid="$v"; break ;;
            esac
        done 2>/dev/null < "$s"
        if [[ "$ruid" == "$1" && "$state" != "Z" && "$state" != "X" ]]; then
            return 0
        fi
    done
    return 1
}

# _tn_build_user_reap UID GID -- stop every process of the build account (UID): a
# kill -KILL -1 run as that account, a single kill(2) that reaches all of its
# processes at once, so none can fork away from it; repeated until /proc shows
# none left, for 5 s at most. Nothing is done when UID is the caller's own uid
# (a test run as the build account). rc 1 when a process is still alive.
_tn_build_user_reap() {
    local uid="$1" gid="$2" i=0
    [[ "$uid" =~ ^[0-9]+$ && ! "$uid" =~ ^0+$ && "$uid" != "$(id -u)" ]] || return 0
    while _tn_uid_procs_alive "$uid"; do
        if (( i >= 50 )); then
            return 1
        fi
        if (( i % 10 == 0 )); then
            # The shell checks it runs as UID before kill -1, so a setpriv that did
            # not switch accounts kills nothing.
            ( _tn_exec_closed setpriv --reuid "$uid" --regid "$gid" --clear-groups --no-new-privs -- \
                env -i PATH=/usr/bin:/bin sh -c '[ "$(id -u)" = "$1" ] && kill -KILL -1' sh "$uid" ) \
                >/dev/null 2>&1 || true
        fi
        sleep 0.1
        i=$((i + 1))
    done
    return 0
}

# tn_as_build_user CMD [ARG...] -- run CMD as TN_BUILD_USER with no
# supplementary groups and no_new_privs set (setpriv), in an environment that
# holds only HOME, USER, LOGNAME, PATH (the account's cargo bin, then
# /usr/local/bin:/usr/bin:/bin), CARGO_HOME, RUSTUP_HOME, CARGO_TARGET_DIR (all
# under TN_BUILD_HOME), LANG and TERM: nothing of the caller's environment, and
# no file descriptor above 2 (not the update lock, not the --json channel). When
# CMD returns, every process the account still runs is killed
# (_tn_build_user_reap), so nothing it started outlives the call. rc is CMD's;
# 125 when a process of the account could not be stopped; 126 without running
# anything when the account is unknown, malformed or uid/gid 0, or setpriv is
# missing.
tn_as_build_user() {
    local u="$TN_BUILD_USER" h="$TN_BUILD_HOME" uid gid rc=0
    if [[ $# -eq 0 ]]; then
        print_warn "tn_as_build_user: no command given" >&2
        return 126
    fi
    if [[ ! "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ || "$h" != /* ]]; then
        print_warn "tn_as_build_user: refusing build account '${u}' (home ${h})" >&2
        return 126
    fi
    uid="$(id -u "$u" 2>/dev/null)" || uid=""
    gid="$(id -g "$u" 2>/dev/null)" || gid=""
    if [[ ! "$uid" =~ ^[0-9]+$ || "$uid" =~ ^0+$ || ! "$gid" =~ ^[0-9]+$ || "$gid" =~ ^0+$ ]]; then
        print_warn "tn_as_build_user: refusing build account '${u}': unknown or root" >&2
        return 126
    fi
    if ! command -v setpriv >/dev/null 2>&1; then
        print_warn "tn_as_build_user: setpriv is not installed" >&2
        return 126
    fi
    ( _tn_exec_closed setpriv --reuid "$uid" --regid "$gid" --clear-groups --no-new-privs -- \
        env -i HOME="$h" USER="$u" LOGNAME="$u" \
        PATH="${h}/.cargo/bin:/usr/local/bin:/usr/bin:/bin" \
        CARGO_HOME="${h}/.cargo" RUSTUP_HOME="${h}/.rustup" CARGO_TARGET_DIR="${h}/target" \
        LANG=C.UTF-8 TERM=dumb "$@" ) || rc=$?
    if ! _tn_build_user_reap "$uid" "$gid"; then
        print_warn "tn_as_build_user: a process of ${u} is still running after its command and could not be stopped" >&2
        [[ $rc -ne 0 ]] || rc=125
    fi
    return $rc
}

# tn_build_user_ensure [progress-fn] -- make the build account ready: create it
# when missing (system account, own group, home TN_BUILD_HOME, no login shell),
# create its home 0700, and give it a git config that accepts the root-owned
# checkout (TN_SOURCE_DIR), whose commit the build reads. Refused (rc 1): an
# existing account that is uid 0, not a system account, or a member of sudo,
# adm, docker, wheel or the service group; a home that is a symlink or belongs
# to someone else. rc 2 when creating it failed.
tn_build_user_ensure() {
    local fn="${1:-}" u="$TN_BUILD_USER" h="$TN_BUILD_HOME" uid g st
    if [[ ! "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ || "$h" != /* ]]; then
        _tn_c4_say warn "Refusing build account '${u}' (home ${h})." "$fn"
        return 1
    fi
    if ! id -u "$u" >/dev/null 2>&1; then
        if ! useradd --system --user-group --home-dir "$h" --no-create-home \
            --shell /usr/sbin/nologin --comment "telcoin-network source builds" "$u" >/dev/null 2>&1; then
            _tn_c4_say warn "Could not create the build account ${u}." "$fn"
            return 2
        fi
    fi
    uid="$(id -u "$u" 2>/dev/null)" || uid=""
    if [[ ! "$uid" =~ ^[0-9]+$ || "$uid" =~ ^0+$ ]] || (( 10#$uid >= 1000 )); then
        _tn_c4_say warn "The build account ${u} exists with uid ${uid:-unknown}; it must be a system account (uid 1-999)." "$fn"
        return 1
    fi
    for g in $(id -nG "$u" 2>/dev/null); do
        case "$g" in
            sudo|adm|docker|wheel|"${SERVICE_GROUP:-telcoin}"|"$TN_LOG_GROUP")
                _tn_c4_say warn "The build account ${u} belongs to ${g}; remove it from that group (it needs none)." "$fn"
                return 1
                ;;
        esac
    done
    if [[ ! -e "$h" && ! -L "$h" ]]; then
        if ! install -d -o "$u" -g "$(id -g "$u")" -m 0700 -- "$h"; then
            _tn_c4_say warn "Could not create ${h}." "$fn"
            return 2
        fi
    fi
    st="$(stat -c '%u' -- "$h" 2>/dev/null)" || st=""
    if [[ -L "$h" || ! -d "$h" || "$st" != "$uid" ]]; then
        _tn_c4_say warn "${h} must be a directory owned by ${u} (not a symlink)." "$fn"
        return 1
    fi
    chmod 0700 -- "$h" || return 2
    if ! printf '[safe]\n\tdirectory = %s\n' "$TN_SOURCE_DIR" \
        | tn_as_build_user sh -c 'umask 077; cat > "$HOME/.gitconfig"'; then
        _tn_c4_say warn "Could not write ${h}/.gitconfig." "$fn"
        return 2
    fi
    return 0
}

# tn_rustup_ensure [progress-fn] -- give the build account a Rust toolchain when it
# has none: download rustup-init TN_RUSTUP_INIT_VERSION for this architecture over
# https into the staging directory, compare its sha256 with the pinned constant,
# then run that copy as the build account (tn_as_build_user) with the
# TN_RUST_TOOLCHAIN default and the minimal profile. Never runs anything as root.
# rc 0 ready, 1 refused (hash mismatch, unknown architecture), 2 failed.
tn_rustup_ensure() {
    local fn="${1:-}" triple want parent stg got rc=0
    if tn_as_build_user test -x "${TN_BUILD_HOME}/.cargo/bin/rustup" 2>/dev/null; then
        return 0
    fi
    triple="$(_tn_release_triple)" || triple=""
    case "$triple" in
        x86_64-unknown-linux-gnu) want="$TN_RUSTUP_INIT_SHA256_X86_64" ;;
        aarch64-unknown-linux-gnu) want="$TN_RUSTUP_INIT_SHA256_AARCH64" ;;
        *)
            _tn_c4_say warn "No pinned rustup-init for this architecture ($(uname -m 2>/dev/null))." "$fn"
            return 1
            ;;
    esac
    if ! parent="$(tn_staging_dir)"; then
        _tn_c4_say warn "The staging directory /var/lib/telcoin-staging is not a root-owned 0700 directory (or cannot be created); rustup-init was not downloaded." "$fn"
        return 1
    fi
    if ! stg="$(mktemp -d "${parent}/rustup.$$.XXXXXX")"; then
        _tn_c4_say warn "Could not create a directory in ${parent} for rustup-init." "$fn"
        return 2
    fi
    if ! _tn_release_get "https://static.rust-lang.org/rustup/archive/${TN_RUSTUP_INIT_VERSION}/${triple}/rustup-init" \
        "${stg}/rustup-init" 134217728 600; then
        _tn_c4_say warn "Could not download rustup-init ${TN_RUSTUP_INIT_VERSION} (${triple})." "$fn"
        rm -rf -- "$stg"
        return 2
    fi
    got="$(sha256sum < "${stg}/rustup-init" 2>/dev/null)" || got=""
    got="${got%% *}"
    if [[ "$got" != "$want" ]]; then
        _tn_c4_say warn "rustup-init ${TN_RUSTUP_INIT_VERSION} (${triple}) has sha256 ${got:-unreadable}, not the pinned ${want}; it was not run." "$fn"
        rm -rf -- "$stg"
        return 1
    fi
    if ! tn_as_build_user sh -c 'umask 077; cat > "$HOME/rustup-init" && chmod 0700 "$HOME/rustup-init"' \
        < "${stg}/rustup-init"; then
        rm -rf -- "$stg"
        return 2
    fi
    rm -rf -- "$stg"
    tn_as_build_user "${TN_BUILD_HOME}/rustup-init" -y --no-modify-path --profile minimal \
        --default-toolchain "$TN_RUST_TOOLCHAIN" || rc=2
    tn_as_build_user rm -f -- "${TN_BUILD_HOME}/rustup-init" || true
    if [[ $rc -ne 0 ]]; then
        _tn_c4_say warn "rustup-init failed for the build account." "$fn"
    fi
    return $rc
}

# tn_build_version BIN [NAME] -- print BIN --version, run as the build account (30 s
# at most) on a copy named NAME (default telcoin-network, a plain file name) in a
# fresh directory of the build account's home. BIN must be a regular file of the
# caller (root's staged copy, tn_stage_binary); anything else is refused (rc 1)
# and never run.
tn_build_version() {
    local bin="${1:-}" name="${2:-telcoin-network}" d out rc=0
    [[ -f "$bin" && ! -L "$bin" && "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
    [[ "$(stat -c '%u' -- "$bin" 2>/dev/null)" == "$(id -u)" ]] || return 1
    d="$(tn_as_build_user mktemp -d "${TN_BUILD_HOME}/probe.XXXXXX")" || return 2
    [[ "$d" == "${TN_BUILD_HOME}/probe."* && "$d" != *[[:space:]]* ]] || return 2
    if tn_as_build_user sh -c 'cat > "$1" && chmod 0700 "$1"' sh "${d}/${name}" < "$bin"; then
        out="$(tn_as_build_user timeout 30 "${d}/${name}" --version)" || rc=$?
    else
        rc=2
    fi
    tn_as_build_user rm -rf -- "$d" || true
    [[ $rc -eq 0 ]] || return $rc
    printf '%s\n' "$out"
}

# tn_built_binary_ok FILE [UID] -- rc 0 when the build output FILE is a regular
# file, not a symlink, owned by UID (default: the build account's uid). Read
# only after the build has returned. Prints nothing.
tn_built_binary_ok() {
    local f="${1:-}" want="${2:-}" uid
    if [[ -z "$want" ]]; then
        want="$(id -u "$TN_BUILD_USER" 2>/dev/null)" || return 1
    fi
    [[ -n "$f" && -f "$f" && ! -L "$f" ]] || return 1
    uid="$(stat -c '%u' -- "$f" 2>/dev/null)" || return 1
    [[ "$uid" == "$want" ]]
}

# _tn_release_keys_present -- rc 0 when lib/release-keys holds a key file (*.asc).
_tn_release_keys_present() {
    local k
    for k in "$(_tn_release_keys_dir)"/*.asc; do
        if [[ -f "$k" && ! -L "$k" ]]; then
            return 0
        fi
    done
    return 1
}

# tn_docker_image_for_tag NETWORK TAG [progress-fn] -- print NETWORK's release
# image TAG by digest, <repo>@sha256:<hex>, for a TAG that is named (--release-tag,
# --docker-image, a typed tag, an update ref). The digest comes from the signed
# release (tn_fetch_release_image). On testnet only, when no release signing key
# is installed, or the release publishes no signed files (a network rc 2), the
# digest the registry serves for the tag is used instead, with a warning: the
# network's repository first, then the legacy one (TN_TESTNET_LEGACY_IMAGE_REPO),
# each with its pull token. That fallback is the legacy case, a tag with no
# signed release such as the releases made before signed releases
# network-gated: legacy testnet tag; this fallback runs on testnet only
# (v0.16.0-adiri); the newest-release pick (latest_docker_image) never takes it.
# A release whose files fail verification is never replaced by the registry's
# answer. Devnet has no signed releases, so a devnet tag is refused (rc 1)
# before anything is downloaded: devnet images are named by digest. rc 1
# refused or not resolvable, 3 TAG is not a NETWORK release tag.
tn_docker_image_for_tag() {
    local net="${1:-}" tag="${2:-}" fn="${3:-}" repo img d r rc=0
    if ! tn_release_tag_ok "$net" "$tag"; then
        _tn_c4_say warn "${tag:-(empty)} is not a ${net:-(no network)} release tag ($(tn_release_tag_grammar))." "$fn"
        return 3
    fi
    repo="$(tn_docker_repo_for "$net")" || return 1
    if [[ "$net" == "devnet" ]]; then
        _tn_c4_say warn "Devnet has no signed releases, so ${tag} names no image: give the devnet image by digest, ${repo}@sha256:<digest>." "$fn"
        return 1
    fi
    if _tn_release_keys_present; then
        img="$(tn_fetch_release_image "$tag" "$net" "" "$fn")" || rc=$?
        if [[ $rc -eq 0 ]]; then
            printf '%s\n' "$img"
            return 0
        fi
        if [[ $rc -ne 2 || "$net" != "testnet" ]]; then
            return 1
        fi
        _tn_c4_say warn "Release ${tag} has no signed image digest to read; using the digest the registry serves for ${repo}:${tag} (testnet only)." "$fn"
    elif [[ "$net" != "testnet" ]]; then
        _tn_c4_say warn "No release signing key in $(_tn_release_keys_dir); a ${net} image is taken only from a signed release." "$fn"
        return 1
    else
        _tn_c4_say warn "No release signing key in $(_tn_release_keys_dir); using the digest the registry serves for ${repo}:${tag}, which no signed release confirms (testnet only)." "$fn"
    fi
    for r in "$repo" "$TN_TESTNET_LEGACY_IMAGE_REPO"; do
        if d="$(tn_registry_digest "$r" "$tag")"; then
            printf '%s@%s\n' "$r" "$d"
            return 0
        fi
    done
    _tn_c4_say warn "The registry gave no digest for ${tag} in ${repo} or ${TN_TESTNET_LEGACY_IMAGE_REPO}." "$fn"
    return 1
}

# tn_docker_resolve_ref NETWORK ARG [progress-fn] -- the image ARG names for a new
# pull, by digest: a release tag of NETWORK, alone or as <repo>:<tag> of a
# repository a new pull for NETWORK takes (tn_docker_pull_repo_ok), resolved with
# tn_docker_image_for_tag; or <repo>@sha256:<digest> of such a repository, taken
# as given. TN_GHCR_LEGACY_IMAGE_REPO holds no release and is refused on every
# network. Prints "<repo>@sha256:<digest> <tag>". For a digest given alone the
# tag is the release .node-meta records for that digest (tn_docker_recorded_tag),
# else empty, with a warning that the downgrade and oldest-release checks cannot
# be applied. On mainnet a digest given alone is refused unless .node-meta records
# a mainnet release tag for it: only the signed release says which digest is a
# mainnet release image, and the mainnet package may hold images no release names.
# rc 1, with the reason on stderr, for anything else: another repository, a tag
# that is not a release tag of NETWORK, latest, a leading "-". Nothing is pulled.
tn_docker_resolve_ref() {
    local net="${1:-}" arg="${2:-}" fn="${3:-}" repo tag="" img=""
    repo="$(tn_docker_repo_for "$net")" || return 1
    case "$arg" in
        "$TN_GHCR_LEGACY_IMAGE_REPO"@*|"$TN_GHCR_LEGACY_IMAGE_REPO":*)
            if [[ "$net" == "devnet" ]]; then
                print_warn "Image refused: ${arg}. No release was ever published to ${TN_GHCR_LEGACY_IMAGE_REPO}, so no image is pulled from it; give the devnet image by digest, <repository>@sha256:<digest>, from one of these repositories: $(tn_docker_pull_repos_for devnet 2>/dev/null)." >&2
            else
                print_warn "Image refused: ${arg}. No release was ever published to ${TN_GHCR_LEGACY_IMAGE_REPO}, so no image is pulled from it; ${net} images come from ${repo}. Give the ${net} release tag instead." >&2
            fi
            return 1
            ;;
    esac
    case "$arg" in
        ""|-*) ;;
        *@sha256:*) img="$arg" ;;
        */*:*)
            if [[ "${arg%:*}" != *@* ]] && tn_docker_pull_repo_ok "$net" "${arg%:*}"; then
                tag="${arg##*:}"
            fi
            ;;
        */*|*:*|*@*) ;;
        *) tag="$arg" ;;
    esac
    if [[ -n "$tag" ]]; then
        if ! tn_release_tag_ok "$net" "$tag"; then
            print_warn "${tag} is not a ${net} release tag ($(tn_release_tag_grammar))." >&2
            return 1
        fi
        img="$(tn_docker_image_for_tag "$net" "$tag" "$fn")" || return 1
    fi
    if [[ -z "$img" ]] || ! TN_DOCKER_REQUIRE_DIGEST=1 validate_docker_image "$img" "$net" \
        || ! tn_docker_pull_repo_ok "$net" "${img%%@*}"; then
        if [[ "$net" == "devnet" ]]; then
            print_warn "Image refused: ${arg:-(empty)}. A devnet node runs an image by digest, <repository>@sha256:<digest>, from one of these repositories: $(tn_docker_pull_repos_for devnet 2>/dev/null)." >&2
        else
            print_warn "Image refused: ${arg:-(empty)}. A node runs ${repo}@sha256:<digest>, or a ${net} release tag resolved to its digest." >&2
        fi
        return 1
    fi
    # A digest given alone: its release is the one .node-meta records for that
    # digest, if any; otherwise it is unknown, and so is whether it is older.
    # Every devnet image is given so (devnet has no signed releases).
    if [[ -z "$tag" ]]; then
        tag="$(tn_docker_recorded_tag "$img")" || tag=""
        tn_release_tag_ok "$net" "$tag" || tag=""
        if [[ -z "$tag" && "$net" == "mainnet" ]]; then
            print_warn "Image refused: on mainnet an image is named by its release tag, so the digest comes from the signed release; ${img##*@} is not the image of a mainnet release this node has installed. Give the mainnet release tag instead." >&2
            return 1
        fi
        if [[ -z "$tag" && "$net" == "devnet" ]]; then
            _tn_c4_say warn "${img} is given by digest alone, as every devnet image is, so the release it holds is unknown: the downgrade check cannot be applied to it." "$fn"
        elif [[ -z "$tag" ]]; then
            _tn_c4_say warn "${img} is given by digest alone, so the release it holds is unknown: the downgrade and oldest-release checks cannot be applied to it. Give its ${net} release tag instead to have them applied." "$fn"
        fi
    fi
    printf '%s %s\n' "$img" "$tag"
}

# tn_docker_recorded_tag IMAGE -- the release tag .node-meta records for IMAGE
# (<repo>@sha256:<digest>): RELEASE_TAG, when DOCKER_IMAGE_DIGEST there names
# IMAGE's digest. Prints nothing (rc 1) otherwise.
tn_docker_recorded_tag() {
    local img="${1:-}" re d t
    re='@(sha256:[0-9a-f]{64})$'
    [[ "$img" =~ $re ]] || return 1
    d="${BASH_REMATCH[1]}"
    [[ "$(meta_get DOCKER_IMAGE_DIGEST 2>/dev/null || true)" == "$d" ]] || return 1
    t="$(meta_get RELEASE_TAG 2>/dev/null)" || return 1
    [[ -n "$t" ]] || return 1
    printf '%s\n' "$t"
}

# tn_docker_release_tag_for NETWORK IMAGE -- the release tag of NETWORK whose
# image is IMAGE (<repo>@sha256:<digest>), to record beside the digest: the tag
# .node-meta records for it (tn_docker_recorded_tag), DEFAULT_DOCKER_TAG for
# DEFAULT_DOCKER_IMAGE, else the newest of the repository's release tags (the
# newest 15 by tn_release_tag_key, release candidates included: this names the
# image, it picks nothing) for which the registry serves IMAGE's digest
# (tn_registry_digest). On devnet only the .node-meta record is read: devnet tags
# have no release order, so the registry is not asked.
# Prints nothing, rc 1, when none matches or the registry cannot be read.
tn_docker_release_tag_for() {
    local net="${1:-}" img="${2:-}" repo tags t d
    [[ "$img" == *@sha256:* ]] || return 1
    if t="$(tn_docker_recorded_tag "$img" 2>/dev/null)"; then
        printf '%s\n' "$t"
        return 0
    fi
    [[ "$net" != "devnet" ]] || return 1
    if [[ "$img" == "$DEFAULT_DOCKER_IMAGE" ]] && tn_release_tag_ok "$net" "$DEFAULT_DOCKER_TAG"; then
        printf '%s\n' "$DEFAULT_DOCKER_TAG"
        return 0
    fi
    repo="${img%@*}"
    tn_docker_repo_ok "$net" "$repo" 2>/dev/null || return 1
    # One pull token for the listing and every manifest lookup below.
    _tn_registry_auth "$repo" || return 1
    tags="$(tn_registry_tags "$repo")" || return 1
    for t in $(printf '%s\n' "$tags" \
        | while IFS= read -r t; do if tn_release_tag_ok "$net" "$t"; then printf '%s\n' "$t"; fi; done \
        | tn_release_tags_sort | tail -n 15 | awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }'); do
        d="$(tn_registry_digest "$repo" "$t" 2>/dev/null)" || continue
        if [[ "$d" == "${img##*@}" ]]; then
            printf '%s\n' "$t"
            return 0
        fi
    done
    return 1
}

# tn_docker_holds_digest IMAGE -- rc 0 when Docker holds an image whose
# RepoDigests list IMAGE (<repo>@sha256:<digest>): what a pull by digest must leave.
tn_docker_holds_digest() {
    [[ "${1:-}" == *@sha256:* ]] || return 1
    local out
    out="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$1" 2>/dev/null)" || return 1
    grep -qxF -- "$1" <<< "$out"
}

# tn_docker_image_network_ok NETWORK IMAGE [progress-fn] -- rc 0 when the node
# binary in IMAGE (<repo>@sha256:<digest>, already pulled) was built for NETWORK.
# IMAGE's /usr/local/bin/telcoin (the binary the release pipeline checks) runs
# once with --version in a throwaway container with no network and no
# capabilities, 60 s at most where timeout exists, and its "Build Features:"
# line is judged as tn_release_version_ok judges a release binary's: exactly one
# such line, listing nothing on mainnet and on testnet the testnet feature
# (faucet allowed, nothing else). Devnet images are not checked: rc 0 with an
# info line. rc 1, with a message that names IMAGE, the features found and
# NETWORK, when the image does not run, does not finish in time, the line is
# missing or doubled, or the features are not NETWORK's. Callers run it after
# the pull and before any container starts or .node-meta names IMAGE, and stop
# on rc 1.
tn_docker_image_network_ok() {
    local net="${1:-}" img="${2:-}" fn="${3:-}" out n feats want name limit="" rc=0
    local -a tmo
    case "$net" in
        devnet)
            _tn_c4_say info "Devnet images are not checked for their build features: ${img} is used as given." "$fn"
            return 0
            ;;
        testnet|mainnet) ;;
        *)
            _tn_c4_say warn "No build-feature rule for network '${net}', so ${img:-the image} is not used." "$fn"
            return 1
            ;;
    esac
    if [[ "$img" != *@sha256:* || "$img" == -* || "$img" =~ [[:space:]] ]]; then
        _tn_c4_say warn "Image refused: ${img:-(empty)} is not an image by digest, so its build features are not read and it is not used." "$fn"
        return 1
    fi
    # The limit: timeout sends TERM at 60 s and KILL 5 s later. docker run passes
    # the TERM on to the container, where --init puts an init process in front of
    # the binary: a binary that is PID 1 itself ignores a TERM it has no handler
    # for. A client killed by the KILL leaves its container running, so a run cut
    # short (rc 124, or 137 after the KILL) removes the container by its name.
    # Where timeout is missing (macOS ships none; it comes with coreutils) the run
    # has no limit, and the check still runs.
    name="tn-feature-check-$$-${RANDOM}"
    tmo=()
    if command -v timeout >/dev/null 2>&1; then
        limit=60
        tmo=(timeout -k 5 "$limit")
    fi
    out="$(${tmo[@]+"${tmo[@]}"} docker run --rm --init --name "$name" --pull=never --network none \
        --cap-drop ALL --security-opt no-new-privileges --read-only --entrypoint /usr/local/bin/telcoin \
        "$img" --version </dev/null 2>/dev/null 9>&-)" || rc=$?
    if [[ -n "$limit" ]] && [[ $rc -eq 124 || $rc -eq 137 ]]; then
        timeout -k 5 30 docker rm -f "$name" >/dev/null 2>&1 9>&- || true
        _tn_c4_say warn "Image refused: ${img} did not finish --version within ${limit} seconds (docker run exited ${rc} under timeout), so its build features are not known. It is not used and nothing was changed; docker rm -f ${name} was run to remove its container. Check that Docker is running, then try again; if a ${net} release names this image, report it to the node team." "$fn"
        return 1
    fi
    if [[ $rc -ne 0 ]]; then
        _tn_c4_say warn "Could not run ${img} to read its build features (docker run exited ${rc}), so it is not used and nothing was changed. Check that Docker is running and holds the image, then try again." "$fn"
        return 1
    fi
    n="$(printf '%s\n' "$out" | grep -c '^Build Features:')" || n=0
    feats="$(printf '%s\n' "$out" | sed -n 's/^Build Features:[[:space:]]*//p' | tr -d '[:space:]')"
    if [[ "$n" != "1" ]]; then
        _tn_c4_say warn "Image refused: ${img} prints ${n} \"Build Features:\" lines with --version, not one, so whether it is a ${net} image cannot be told. It is not used and nothing was changed; if a ${net} release names this image, report it to the node team." "$fn"
        return 1
    fi
    if ! tn_release_version_ok "$out" "$net" "" >/dev/null 2>&1; then
        want="none"
        # network-gated: names the testnet build features in the testnet refusal only
        [[ "$net" != "testnet" ]] || want="adiri, and faucet at most"
        feats="${feats//,/, }"
        _tn_c4_say warn "Image refused: ${img} was built with the features ${feats:-none}, and a ${net} image has ${want}, so it is not a ${net} image. It is not used and nothing was changed; if a ${net} release names this image, report it to the node team." "$fn"
        return 1
    fi
    return 0
}

# _tn_tag_sig_check DIR TAG -- check the signature on release tag TAG in the git
# checkout DIR against the keys in lib/release-keys (git verify-tag with gpg, in
# a throwaway GNUPGHOME), judged by _tn_gpg_status_verdict as release files are.
# rc 0: a good signature by a listed primary key; 1: a bad, expired or revoked
# signature, or an ERRSIG other than a missing key; 4: it cannot be told (no
# gpg, no key file, an unsigned or lightweight tag, a signer whose key is not
# here: NO_PUBKEY, or ERRSIG for a missing key, named by its key id). The
# reason is printed on stdout when rc is not 0.
_tn_tag_sig_check() {
    local dir="${1:-}" tag="${2:-}" parent tmp k out verdict kw ids="" vrc=0
    if ! command -v gpg >/dev/null 2>&1; then
        printf 'gpg is not installed\n'
        return 4
    fi
    if ! _tn_release_keys_present; then
        printf 'no release signing key in %s\n' "$(_tn_release_keys_dir)"
        return 4
    fi
    parent="$(tn_staging_dir)" || { printf 'the staging directory is unusable\n'; return 4; }
    tmp="$(mktemp -d "${parent}/tag.$$.XXXXXX")" || { printf 'no temporary directory\n'; return 4; }
    if ! _tn_release_keyring "$tmp"; then
        _tn_release_cleanup "$tmp"
        printf 'the release signing keys cannot be read\n'
        return 4
    fi
    for k in "$(_tn_release_keys_dir)"/*.asc; do
        [[ -f "$k" && ! -L "$k" ]] || continue
        GNUPGHOME="$tmp/gnupg" gpg --batch --no-tty --quiet --import < "$k" >/dev/null 2>&1 || true
    done
    out="$(GNUPGHOME="$tmp/gnupg" git -C "$dir" -c gpg.format=openpgp -c gpg.program=gpg \
        verify-tag --raw "refs/tags/${tag}" 2>&1 >/dev/null 9>&-)" || true
    verdict="$(_tn_gpg_status_verdict "$tmp/allow" <<< "$out")" || vrc=$?
    _tn_release_cleanup "$tmp"
    [[ $vrc -ne 0 ]] || return 0
    kw="${verdict%% *}"
    [[ "$verdict" != *" "* ]] || ids="${verdict#* }"
    if [[ "$kw" != NOSIG ]]; then
        printf 'the tag signature is not good (%s)\n' "${kw:-no verdict}"
        return 1
    fi
    if [[ -n "$ids" ]]; then
        printf 'the tag is signed by key %s, which is not in %s\n' "$ids" "$(_tn_release_keys_dir)"
    else
        printf 'the tag carries no signature by a release key\n'
    fi
    return 4
}

# tn_source_checkout_tag DIR NETWORK TAG [ALLOW_DIRTY] [progress-fn] -- put the
# checkout DIR (cloned from TN_REPO over https when missing; it must belong to
# the account running this, root on a host) at release tag TAG, detached, with
# its submodules at the recorded commits. TAG must pass tn_release_tag_ok: no
# branch, no commit id. The tag is fetched from origin into refs/tn-remote-tags/
# and compared with a local tag of the same name, which is never moved: a
# difference refuses ("re-pointed upstream"). The tag's signature is checked
# against lib/release-keys (_tn_tag_sig_check): a bad one refuses everywhere;
# one that cannot be checked refuses on mainnet and warns on testnet. A tree
# with local changes or untracked files refuses unless ALLOW_DIRTY is true
# (testnet only), which discards them (reset --hard, clean -ffd). rc 0 checked
# out, 1 refused (nothing moved), 2 failed, 3 TAG is not a NETWORK release tag
# or NETWORK is devnet, which has no signed releases to build (nothing ran; a
# release candidate on mainnet is not a release tag).
tn_source_checkout_tag() {
    local dir="${1:-}" net="${2:-}" tag="${3:-}" dirty_ok="${4:-false}" fn="${5:-}"
    local remote="" have="" st why rc=0 n
    if [[ "$net" == "devnet" ]]; then
        _tn_c4_say warn "Devnet has no signed releases, so ${tag:-(empty)} is not built from source: devnet images run by digest." "$fn"
        return 3
    fi
    if ! tn_release_tag_ok "$net" "$tag"; then
        _tn_c4_say warn "${tag:-(empty)} is not a ${net:-(no network)} release tag ($(tn_release_tag_grammar)); branches and commit ids are not built." "$fn"
        return 3
    fi
    if [[ "$dirty_ok" == "true" && "$net" != "testnet" ]]; then
        _tn_c4_say warn "--allow-dirty is taken on testnet only." "$fn"
        return 1
    fi
    if [[ -z "$dir" || "$dir" != /* ]]; then
        _tn_c4_say warn "No source directory to build in." "$fn"
        return 1
    fi
    if [[ ! -d "${dir}/.git" ]]; then
        if [[ -e "$dir" || -L "$dir" ]]; then
            _tn_c4_say warn "${dir} exists but is not a git checkout; move it aside first." "$fn"
            return 1
        fi
        _tn_c4_say log "Cloning ${TN_REPO} into ${dir}..." "$fn"
        if ! GIT_ALLOW_PROTOCOL=https git clone --quiet -- "$TN_REPO" "$dir" 9>&-; then
            _tn_c4_say warn "Could not clone ${TN_REPO}." "$fn"
            return 2
        fi
    fi
    if [[ -L "$dir" || "$(stat -c '%u' -- "$dir" 2>/dev/null)" != "$(id -u)" ]]; then
        _tn_c4_say warn "${dir} must be a directory owned by $(id -un) (not a symlink); nothing was checked out." "$fn"
        return 1
    fi
    _tn_c4_say step "Fetching ${tag} from origin..." "$fn"
    if GIT_ALLOW_PROTOCOL=https git -C "$dir" fetch --quiet --no-tags origin \
        "+refs/tags/${tag}:refs/tn-remote-tags/${tag}" 9>&- 2>/dev/null; then
        remote="$(git -C "$dir" rev-parse -q --verify "refs/tn-remote-tags/${tag}" 2>/dev/null)" || remote=""
    fi
    have="$(git -C "$dir" rev-parse -q --verify "refs/tags/${tag}" 2>/dev/null)" || have=""
    if [[ -z "$remote" ]]; then
        if [[ -z "$have" ]]; then
            _tn_c4_say warn "Could not fetch tag ${tag} from origin, and the checkout does not have it." "$fn"
            return 2
        fi
        _tn_c4_say warn "Could not reach origin; using the local tag ${tag} (not compared with origin's)." "$fn"
    elif [[ -n "$have" && "$have" != "$remote" ]]; then
        _tn_c4_say warn "Tag ${tag} re-pointed upstream: origin has ${remote:0:12}, this checkout ${have:0:12}. Nothing was checked out; ask the release team which one is the release." "$fn"
        return 1
    elif [[ -z "$have" ]]; then
        git -C "$dir" update-ref "refs/tags/${tag}" "$remote" "" 2>/dev/null || return 2
    fi
    why="$(_tn_tag_sig_check "$dir" "$tag")" || rc=$?
    case "$rc" in
        0) _tn_c4_say log "Tag ${tag} carries a good signature by a release key." "$fn" ;;
        1)
            _tn_c4_say warn "Tag ${tag}: ${why}. Nothing was checked out." "$fn"
            return 1
            ;;
        *)
            if [[ "$net" != "testnet" ]]; then
                _tn_c4_say warn "Tag ${tag} cannot be verified: ${why}. A ${net} source build needs a tag signed by a release key; nothing was checked out." "$fn"
                return 1
            fi
            _tn_c4_say warn "Tag ${tag} is not verified (${why}); building it anyway because this is testnet." "$fn"
            ;;
    esac
    st="$(git -C "$dir" status --porcelain --untracked-files=all 2>/dev/null)" || {
        _tn_c4_say warn "git status failed in ${dir}." "$fn"
        return 2
    }
    if [[ -n "$st" ]]; then
        n="$(printf '%s\n' "$st" | awk 'END { print NR }')"
        if [[ "$dirty_ok" != "true" ]]; then
            _tn_c4_say warn "${dir} has ${n} changed or untracked paths (git -C ${dir} status --porcelain --untracked-files=all); nothing was checked out. Remove them, or on testnet pass --allow-dirty to discard them." "$fn"
            return 1
        fi
        _tn_c4_say warn "--allow-dirty: discarding ${n} changed or untracked paths in ${dir}." "$fn"
        if ! git -C "$dir" reset --quiet --hard 2>/dev/null || ! git -C "$dir" clean -ffdq 2>/dev/null; then
            _tn_c4_say warn "Could not discard the local changes in ${dir}." "$fn"
            return 2
        fi
    fi
    if ! git -C "$dir" -c advice.detachedHead=false checkout --quiet --detach "refs/tags/${tag}^{commit}" 2>/dev/null; then
        _tn_c4_say warn "Could not check out ${tag} in ${dir}." "$fn"
        return 2
    fi
    if ! tn_sync_submodules "$dir"; then
        _tn_c4_say warn "The submodules of ${dir} could not be put at the commits ${tag} records (git -C ${dir} submodule update --init --recursive --force)." "$fn"
        return 2
    fi
    return 0
}

# tn_source_build DIR NETWORK -- build telcoin-network in the checkout DIR as the
# build account (tn_as_build_user: env -i, its own toolchain, its own target
# dir): the toolchain rust-toolchain.toml names, then cargo build --release
# --locked -p telcoin-network --bin telcoin-network with the network's features
# (tn_cargo_features_for). Build output goes to stdout and stderr; the binary is
# left at TN_BUILD_HOME/target/release/telcoin-network. The account and its
# rustup must be ready (tn_build_user_ensure, tn_rustup_ensure). rc 1 refused
# (no build for NETWORK, an unusable toolchain name), 2 the build failed.
tn_source_build() {
    local dir="${1:-}" net="${2:-}" feats tc
    if ! feats="$(tn_cargo_features_for "$net")"; then
        print_warn "No source build is defined for network '${net}'." >&2
        return 1
    fi
    tc="$(sed -n 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "${dir}/rust-toolchain.toml" 2>/dev/null | head -n 1)" || tc=""
    if [[ -n "$tc" ]]; then
        if [[ ! "$tc" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
            print_warn "rust-toolchain.toml names a toolchain this script does not install: ${tc}" >&2
            return 1
        fi
        ( cd -- "$dir" && tn_as_build_user rustup toolchain install --profile minimal "$tc" ) || return 2
    fi
    # shellcheck disable=SC2086
    ( cd -- "$dir" && tn_as_build_user cargo build --release --locked -p telcoin-network --bin telcoin-network $feats ) || return 2
}

# tn_stage_binary SRC NETWORK [REF] [progress-fn] -- copy the node binary SRC
# into a new root-only directory under the staging directory, run the copy's
# --version as the build account (tn_build_version) and check it with
# tn_release_version_ok for NETWORK (and REF's version when REF is given; a
# source build leaves REF empty, since releases before the signed ones report
# the crate version). SRC outside the staging directory (the build output, in
# the build account's tree) is read as the build account, so root opens nothing
# there; the copy is written by this shell and is root's. SRC inside the staging
# directory (a release binary) is read directly. Prints the copy's path; its
# --version text is beside it in "version". The caller removes that directory
# when done. rc 1 refused, 2 failed; nothing is left behind on failure.
tn_stage_binary() {
    local src="${1:-}" net="${2:-}" ref="${3:-}" fn="${4:-}" parent stg ver ok=true
    [[ -f "$src" && ! -L "$src" ]] || return 1
    parent="$(tn_staging_dir)" || {
        _tn_c4_say warn "The staging directory is not a root-owned 0700 directory." "$fn"
        return 1
    }
    stg="$(mktemp -d "${parent}/bin.$$.XXXXXX")" || return 2
    case "$src" in
        "${parent}/"*)
            ( umask 077; cat -- "$src" > "${stg}/telcoin-network" ) 2>/dev/null || ok=false
            ;;
        *)
            ( umask 077; tn_as_build_user cat -- "$src" > "${stg}/telcoin-network" ) 2>/dev/null || ok=false
            ;;
    esac
    if [[ "$ok" != "true" ]] || ! chmod 0755 -- "${stg}/telcoin-network"; then
        _tn_c4_say warn "Could not copy ${src} into the staging directory (read as ${TN_BUILD_USER} unless it is already there)." "$fn"
        rm -rf -- "$stg"
        return 2
    fi
    if ! ver="$(tn_build_version "${stg}/telcoin-network" 2>/dev/null)" || [[ -z "$ver" ]]; then
        _tn_c4_say warn "The new binary did not answer --version (run as ${TN_BUILD_USER})." "$fn"
        rm -rf -- "$stg"
        return 1
    fi
    if ! tn_release_version_ok "$ver" "$net" "$ref"; then
        rm -rf -- "$stg"
        return 1
    fi
    if ! printf '%s\n' "$ver" > "${stg}/version"; then
        rm -rf -- "$stg"
        return 2
    fi
    printf '%s/telcoin-network\n' "$stg"
}

# tn_release_stage TAG NETWORK [BASE_URL] [progress-fn] -- fetch and verify
# release TAG (tn_fetch_verified_release), take its binary out of the tarball
# (tn_release_extract_binary) and stage it (tn_stage_binary: its --version must
# name TAG's version and fit NETWORK). Prints the staged binary's path; the
# download is removed. rc as tn_fetch_verified_release (1 refused, 2 network or
# I/O, 3 bad tag).
tn_release_stage() {
    local tag="${1:-}" net="${2:-}" base="${3:-}" fn="${4:-}" tarball rel out rc=0
    tarball="$(tn_fetch_verified_release "$tag" "$net" "$base" "$fn")" || return $?
    rel="$(dirname -- "$tarball")"
    tn_release_extract_binary "$tarball" "${rel}/telcoin-network.bin" || rc=$?
    if [[ $rc -eq 0 ]]; then
        out="$(tn_stage_binary "${rel}/telcoin-network.bin" "$net" "$tag" "$fn")" || rc=$?
    else
        _tn_c4_say warn "Release ${tag}: the binary could not be taken out of ${tarball##*/}." "$fn"
    fi
    _tn_release_cleanup "$rel"
    [[ $rc -eq 0 ]] || return $rc
    printf '%s\n' "$out"
}

# _tn_p2p_allow_triple -- the target triple of the tn-p2p-allow-sync release for
# this host's architecture: a static musl binary, published for x86_64 only. rc 1
# elsewhere.
_tn_p2p_allow_triple() {
    case "$(uname -m 2>/dev/null)" in
        x86_64|amd64) printf 'x86_64-unknown-linux-musl\n' ;;
        *) return 1 ;;
    esac
}

# _tn_p2p_allow_version_ok TEXT VERSION -- rc 0 when TEXT, a tn-p2p-allow-sync
# --version output, is the release these scripts pin and speaks their formats:
# its first line is "tn-p2p-allow-sync VERSION" (the tag without its v), it has
# one "config-version N" line with N the TN_P2P_ALLOW_CONFIG_VERSION that
# firewall-setup.sh writes, and one "snapshot-versions" line whose comma- or
# space-separated list holds 1, the tn_admissionSnapshot version nodes serve.
# The reason goes to stderr on rc 1.
_tn_p2p_allow_version_ok() {
    local text="${1:-}" ver="${2:-}" first n v
    first=""
    IFS= read -r first <<< "$text" || true
    if [[ "$first" != "tn-p2p-allow-sync ${ver}" ]]; then
        print_warn "The tn-p2p-allow-sync binary's --version starts with '${first}', not 'tn-p2p-allow-sync ${ver}'." >&2
        return 1
    fi
    n="$(grep -c '^config-version ' <<< "$text")" || n=0
    v="$(sed -n 's/^config-version //p' <<< "$text")"
    if [[ "$n" != "1" || "$v" != "$TN_P2P_ALLOW_CONFIG_VERSION" ]]; then
        print_warn "The tn-p2p-allow-sync binary does not read config version ${TN_P2P_ALLOW_CONFIG_VERSION}, the one these scripts write (its --version needs one 'config-version ${TN_P2P_ALLOW_CONFIG_VERSION}' line)." >&2
        return 1
    fi
    n="$(grep -c '^snapshot-versions ' <<< "$text")" || n=0
    v="$(sed -n 's/^snapshot-versions //p' <<< "$text")"
    if [[ "$n" != "1" || ! "$v" =~ ^[0-9]+([ ,][0-9]+)*$ ]]; then
        print_warn "The tn-p2p-allow-sync binary's --version needs one 'snapshot-versions' line listing the snapshot versions it reads." >&2
        return 1
    fi
    case ",${v// /,}," in
        *,1,*) ;;
        *)
            print_warn "The tn-p2p-allow-sync binary does not read snapshot version 1, the one nodes serve (it reads ${v})." >&2
            return 1
            ;;
    esac
    return 0
}

# _tn_p2p_allow_install_from DIR BASE_URL TAG PIN TRIPLE [progress-fn] -- the steps
# of _tn_p2p_allow_install after the signature, on the verified SHA256SUMS in DIR:
# it names exactly the tarball, whose line must carry PIN before the tarball is
# downloaded and checked against that line; the tarball holds the binary,
# LICENSE-APACHE, LICENSE-MIT and NOTICE and nothing else; the binary answers
# --version as the build account with TAG's version and the formats these
# scripts use; then it is installed. rc as _tn_p2p_allow_install; DIR stays for
# the caller to remove.
_tn_p2p_allow_install_from() {
    local stg="$1" base="$2" tag="$3" pin="$4" triple="$5" fn="${6:-}" name tarball why got ver rc=0
    name="tn-p2p-allow-sync ${tag}"
    tarball="tn-p2p-allow-sync-${tag}-${triple}.tar.gz"
    if ! why="$(_tn_release_sums_shape "${stg}/SHA256SUMS" "tn-p2p-allow-sync-${tag}-" "-unknown-linux-musl.tar.gz" \
        tn-p2p-allow-sync "the tarball")"; then
        _tn_c4_say warn "Release ${name}: ${why}." "$fn"
        return 1
    fi
    got="$(_tn_release_sum "${stg}/SHA256SUMS" "$tarball")"
    if [[ -n "$got" && "$got" != "$pin" ]]; then
        _tn_c4_say warn "Release ${name}: SHA256SUMS gives ${tarball} the sha256 ${got}, but these scripts pin ${pin}. Update the scripts (update-scripts.sh) before installing it." "$fn"
        return 1
    fi
    _tn_release_fetch_asset "$stg" "$base" "$name" "$tarball" "${triple} tarball" 67108864 600 "$fn" || return $?
    tn_release_extract_binary "${stg}/${tarball}" "${stg}/tn-p2p-allow-sync" tn-p2p-allow-sync || {
        rc=$?
        _tn_c4_say warn "Release ${name}: the binary could not be taken out of ${tarball}." "$fn"
        return $rc
    }
    tn_build_user_ensure "$fn" || return $?
    # stdin closed: an interactive caller's terminal is no input for the probe
    if ! ver="$(tn_build_version "${stg}/tn-p2p-allow-sync" tn-p2p-allow-sync 2>/dev/null < /dev/null)" || [[ -z "$ver" ]]; then
        _tn_c4_say warn "The tn-p2p-allow-sync binary of release ${name} did not answer --version (run as ${TN_BUILD_USER})." "$fn"
        return 1
    fi
    _tn_p2p_allow_version_ok "$ver" "${tag#v}" || return 1
    tn_install_root_binary "${stg}/tn-p2p-allow-sync" "$TN_P2P_ALLOW_BIN" || return $?
    return 0
}

# _tn_p2p_allow_install TAG PIN BASE_URL [progress-fn] -- install release TAG of
# the P2P committee allowlist sync tool as TN_P2P_ALLOW_BIN, root 0755, from its
# signed release at BASE_URL (default <TN_P2P_ALLOW_BASE_URL>/TAG), provided its
# tarball has sha256 PIN. Each step runs only once the one before it passed: TAG
# is a release tag and PIN is set; SHA256SUMS and its signature go into a new
# root-only staging directory and are checked like a node release's
# (_tn_release_open: the keys of lib/release-keys, the same gpgv status policy);
# then _tn_p2p_allow_install_from (the one tarball, its sha256 against its line
# and PIN, its member list, the binary's --version run as the build account,
# tn_install_root_binary). The staging directory is removed on return, and a
# failure at any step leaves an installed binary as it was. rc 0 installed; 1
# refused (a bad tag, no pin, an architecture without a release, a bad
# signature, a sums, pin, member or --version mismatch); 2 network or I/O.
_tn_p2p_allow_install() {
    local tag="${1:-}" pin="${2:-}" base="${3:-}" fn="${4:-}" name triple stg rc=0
    name="tn-p2p-allow-sync ${tag}"
    if [[ ! "$tag" =~ ^v[0-9]+[.][0-9]+[.][0-9]+(-rc[0-9]+)?$ ]]; then
        _tn_c4_say warn "'${tag}' is not a tn-p2p-allow-sync release tag (vX.Y.Z or vX.Y.Z-rcN); nothing was installed." "$fn"
        return 1
    fi
    if [[ -z "$pin" ]]; then
        _tn_c4_say warn "These scripts pin no sha256 for the ${name} tarball yet, so it cannot be installed; update the scripts (update-scripts.sh). Nothing was downloaded." "$fn"
        return 1
    fi
    if [[ ! "$pin" =~ ^[0-9a-f]{64}$ ]]; then
        _tn_c4_say warn "The sha256 these scripts pin for the ${name} tarball is not 64 lowercase hex digits; nothing was downloaded." "$fn"
        return 1
    fi
    if ! triple="$(_tn_p2p_allow_triple)"; then
        _tn_c4_say warn "No tn-p2p-allow-sync release is published for this architecture ($(uname -m 2>/dev/null)); there is one for x86_64 only." "$fn"
        return 1
    fi
    [[ -n "$base" ]] || base="${TN_P2P_ALLOW_BASE_URL}/${tag}"
    base="${base%/}"
    _tn_release_tools_ok "$fn" || return 2
    stg="$(_tn_release_open "$name" "$base" "$fn")" || return $?
    _tn_p2p_allow_install_from "$stg" "$base" "$tag" "$pin" "$triple" "$fn" || rc=$?
    _tn_release_cleanup "$stg"
    [[ $rc -eq 0 ]] || return $rc
    _tn_c4_say info "Installed ${name} as ${TN_P2P_ALLOW_BIN#"${TN_ROOT_PREFIX:-}"}." "$fn"
    return 0
}

# tn_p2p_allow_install [progress-fn] -- install the release these scripts pin,
# TN_P2P_ALLOW_VERSION with tarball sha256 TN_P2P_ALLOW_TARBALL_SHA256, from
# GitHub (_tn_p2p_allow_install). rc as _tn_p2p_allow_install.
tn_p2p_allow_install() {
    _tn_p2p_allow_install "$TN_P2P_ALLOW_VERSION" "$TN_P2P_ALLOW_TARBALL_SHA256" "" "${1:-}"
}

# tn_staged_cleanup PATH -- remove the staging directory that holds PATH (a path
# tn_stage_binary printed). Anything outside the staging directory is left alone.
tn_staged_cleanup() {
    local p="${1:-}" d parent
    [[ -n "$p" ]] || return 0
    d="${p%/*}"
    parent="${TN_RELEASE_STAGING_DIR:-/var/lib/telcoin-staging}"
    case "$d" in
        "${parent}"/bin.*) ;;
        *) return 0 ;;
    esac
    [[ -d "$d" && ! -L "$d" ]] || return 0
    rm -rf -- "$d"
}

# _tn_staging_pending_dir -- the staging directory of the staged binary the pending
# update names (BUILT_BINARY in <config dir>/.pending-update): it outlives the run
# that prepared it, until update-node applies or discards it.
_tn_staging_pending_dir() {
    local f b
    f="$(tn_resolve_config_dir 2>/dev/null)/.pending-update" || return 0
    [[ -f "$f" && ! -L "$f" ]] || return 0
    b="$(awk 'index($0, "BUILT_BINARY=") == 1 { print substr($0, 14); exit }' "$f" 2>/dev/null)" || b=""
    [[ -n "$b" ]] && printf '%s\n' "${b%/*}"
    return 0
}

# tn_staging_sweep [stale] -- remove release staging directories (rel., rustup.,
# tag., bin. and docker-apt. entries) under the staging directory. Each is named
# KIND.<pid>.XXXXXX with the PID ($$) of the script run that made it, also when a
# subshell made it. Without an argument, the ones of this run: the EXIT traps of
# setup-node, update-node and edit-config call this through
# tn_remove_inflight_tmp, so a signal mid-download or mid-install leaves none.
# With "stale", the ones of runs that are no longer alive, and those named
# without a PID (made by an earlier release of these scripts): setup-node and
# update-node call this once they hold the update lock. The staged binary of a
# pending update (_tn_staging_pending_dir) is always kept. Never fails.
tn_staging_sweep() {
    local mode="${1:-run}" parent keep e base rest pid
    parent="${TN_RELEASE_STAGING_DIR:-/var/lib/telcoin-staging}"
    [[ -d "$parent" && ! -L "$parent" ]] || return 0
    keep="$(_tn_staging_pending_dir)"
    for e in "$parent"/rel.* "$parent"/rustup.* "$parent"/tag.* "$parent"/bin.* "$parent"/docker-apt.*; do
        [[ -d "$e" && ! -L "$e" && "$e" != "$keep" ]] || continue
        base="${e##*/}"
        rest="${base#*.}"
        pid=""
        if [[ "$rest" == *.* && "${rest%%.*}" =~ ^[0-9]+$ ]]; then
            pid="${rest%%.*}"
        fi
        if [[ "$mode" == "stale" ]]; then
            [[ -z "$pid" ]] || [[ "$pid" != "$$" && ! -d "/proc/${pid}" ]] || continue
        else
            [[ "$pid" == "$$" ]] || continue
        fi
        _tn_release_cleanup "$e" 2>/dev/null || true
    done
    return 0
}

# =============================================================================
# TESTNET OPT-IN ADD-ONS — shared scaffolding (COMMON_VERSION >= 1.2.0)
#
# Three additive, testnet-only, opt-in capabilities for external operators:
#   * healthcheck monitoring   (--healthcheck + source-restricted ufw rule)
#   * centralized logging       (Alloy -> central Loki)        [lib/observability.sh]
#   * WireGuard admin SSH        (core-team overlay access)      [setup-vpn.sh]
# All OFF by default. See docs/testnet-addons.md for the trust model.
# =============================================================================

# Public constants (hub coords, Kuma source, obs URL, Alloy image). Sourced here so
# every script that sources common.sh gets them transitively. Guarded so an older
# checkout without the file still works.
__COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
if [[ -f "${__COMMON_DIR}/testnet-addons.env" ]]; then
    source "${__COMMON_DIR}/testnet-addons.env"
fi
# Safety-net defaults. lib/testnet-addons.env is the AUTHORITATIVE, editable home for
# these (edit there). This mirror only guarantees the constants are set so the helpers
# below — and the always-run status views — don't trip the inherited `set -u` if the
# env file is briefly missing mid-update. `:=` is a no-op when the var is already set.
# network-gated: default of the VPN hub endpoint; only setup-vpn reads it, behind require_testnet
: "${TN_WG_HUB_ENDPOINT:=34.20.198.253:51820}"
: "${TN_WG_HUB_PUBKEY:=hqIDskzaOS5t6DE91VX+V9Z4NJjKlNufl4kQr/KuF1k=}"
: "${TN_OVERLAY_CIDR:=10.100.0.0/16}"
: "${TN_OVERLAY_RESERVED_NETS:=0 1 2 9}"
: "${TN_OVERLAY_EXTERNAL_BAND_HINT:=10.100.20.0/24}"
# network-gated: default of the monitor source; apply_kuma_rule adds its rule only when is_testnet_like, else deletes it
: "${TN_KUMA_SRC:=104.155.184.201/32}"
: "${TN_KUMA_PORT:=43174}"
# Optional, comma-separated extra CIDRs allowed to TCP-probe the health port (TN_KUMA_PORT)
# at host-UFW enable time — e.g. the Google Cloud load-balancer health-check ranges when a
# node sits behind a GCP LB. Empty by default, so generic operators see NO change; the devnet
# deployment sets it (devnet-firewall.sh) to let LB backends pass. See apply_lb_hc_rule.
: "${TN_LB_HC_RANGES:=}"
# network-gated: default of the testnet log hub; obs_effective_push_url gives it only when NETWORK=testnet
: "${OBS_PUSH_URL_TESTNET:=https://obs.adiri.telcoin.network/loki/api/v1/push}"
: "${TN_ALLOY_IMAGE:=grafana/alloy:v1.5.1}"
: "${TN_ALLOY_NATIVE_VERSION:=1.5.1}"

# Worker gateway add-on (lib/gateway.sh, setup-gateway.sh; every network): the
# names the installer, firewall-setup.sh, edit-config.sh, install-caddy.sh,
# check-node.sh and remove-node.sh share. Plain values, not read from the
# environment. Paths are the real ones: a reader adds ${TN_ROOT_PREFIX:-}
# (tn_gateway_meta_path does). The two Caddy lines mark the gateway's block in a
# Caddyfile that install-caddy.sh writes.
# shellcheck disable=SC2034 # read by lib/gateway.sh and the scripts that source this file
{
    TN_GATEWAY_ETC_DIR="/etc/telcoin/gateway"
    TN_GATEWAY_META="/etc/telcoin/gateway/gateway.meta"
    TN_GATEWAY_UNIT="telcoin-gateway.service"
    TN_GATEWAY_CONTAINER="telcoin-gateway"
    TN_GATEWAY_LISTEN_PORT=8655
    TN_GATEWAY_PROBE_PORT=8656
    TN_GATEWAY_METRICS_PORT=9655
    TN_CADDY_GW_BEGIN="# >>> tn-gateway >>>"
    TN_CADDY_GW_END="# <<< tn-gateway <<<"
}

# -----------------------------------------------------------------------------
# Network gate
# -----------------------------------------------------------------------------

# is_testnet — soft check for use INSIDE the interactive setup flow (NETWORK is
# network-gated: documents is_testnet; no endpoint
# already set there). Returns 0 on the Adiri testnet.
is_testnet() { [[ "${NETWORK:-}" == "testnet" ]]; }

# network-gated: documents is_testnet_like; no endpoint
# is_testnet_like — soft check for the hard gate below. Returns 0 on the Adiri
# testnet OR on devnet. Devnet shares the same opt-in add-on surface as testnet
# (observability/health), so require_testnet treats it as allowed. The interactive
# add-on prompts keep using is_testnet (testnet-only) and are unaffected.
is_testnet_like() { [[ "${NETWORK:-}" == "testnet" || "${NETWORK:-}" == "devnet" ]]; }

# require_testnet — hard gate for STANDALONE scripts (setup-vpn.sh etc.). Exits if
# the node is not on testnet (or devnet). Callers must load NETWORK from .node-meta first.
require_testnet() {
    if ! is_testnet_like; then
        print_error "Testnet-only feature. This node's NETWORK is '${NETWORK:-unset}'."
        # network-gated: refusal message off testnet: says where the add-ons are offered
        print_info  "The VPN / observability / healthcheck add-ons are offered only on the Adiri testnet."
        exit 1
    fi
}

# -----------------------------------------------------------------------------
# ADD: ADD-ON GATES
# -----------------------------------------------------------------------------
# Maintainer overlay range admitted to sshd by allow_overlay_ssh and the VPN drop-in
# (the maintainers' /24, not the whole overlay). lib/testnet-addons.env is the
# editable home; this default only keeps set -u happy if that file is missing.
: "${TN_OVERLAY_ADMIN_CIDR:=10.100.9.0/24}"

# addon_meta_get <key> [default] — strict .node-meta read for the add-on scripts.
# Prints the value, or DEFAULT (may be empty) when the key or the file is absent;
# rc 0. A key written on more than one line has no single value: prints nothing,
# says so on stderr and returns 2, so the caller stops instead of acting on a
# default. Use as: v="$(addon_meta_get KEY dflt)" || exit 1
addon_meta_get() {
    local key="${1:-}" dflt="${2:-}" v rc
    rc=0
    v="$(meta_get "$key" 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 2 ]]; then
        print_error "${key} is set more than once in .node-meta; remove the extra lines and run this again." >&2
        return 2
    fi
    if [[ "$rc" -ne 0 ]]; then
        v="$dflt"
    fi
    printf '%s\n' "$v"
}

# addon_meta_lock — take the update lock unless this run holds it already, and
# nothing more: for a teardown or a read that must also work on a host laid out
# by an older release (no ownership migration; a .node-meta write there is then
# refused by meta_set, rc 1, and the caller warns). The caller's EXIT trap rules
# are those of addon_meta_write_begin. rc 0 held; 1 another run holds it (said).
addon_meta_lock() {
    [[ -n "${TN_UPDATE_LOCK_KIND:-}" ]] && return 0
    if ! tn_acquire_update_lock >/dev/null 2>&1; then
        print_error "Another node operation holds the update lock${TN_UPDATE_LOCK_HOLDER:+ (PID ${TN_UPDATE_LOCK_HOLDER})}; run this again when it has finished." >&2
        return 1
    fi
    return 0
}

# addon_meta_write_begin — run once before an add-on script's first .node-meta
# write on an existing install: take the update lock (tn_acquire_update_lock; a
# caller with its own EXIT trap sets TN_EXIT_TRAP_OWNED=1 first and releases the
# lock from that trap) and migrate an old ownership layout so meta_set can write.
# rc 0 ready (also on a repeat call in the same run); 1 the lock is held by another
# run or the migration refused or failed (message on stderr; nothing was written).
addon_meta_write_begin() {
    local rc
    if [[ "${_ADDON_META_READY:-0}" == "1" && -n "${TN_UPDATE_LOCK_KIND:-}" ]]; then
        return 0
    fi
    addon_meta_lock || return 1
    rc=0
    tn_migrate_ownership >&2 || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        print_error "The ownership migration stopped (rc ${rc}); .node-meta was not changed." >&2
        return 1
    fi
    _ADDON_META_READY=1
    return 0
}

# tn_testnet_addons_present — rc 0 when a testnet add-on or the Caddy edge is
# installed on this host, printing a comma list of what was found (vpn,
# observability, caddy); rc 1 and no output when none is. Reads files only, so it
# is safe before any install step. TN_ROOT_PREFIX points it at a fixture tree.
tn_testnet_addons_present() {
    local p="${TN_ROOT_PREFIX:-}" found="" f
    for f in /etc/wireguard/wg0.conf /etc/sudoers.d/90-tnadmin \
             /etc/systemd/system/tn-vpn-selfheal.service \
             /etc/systemd/system/tn-vpn-selfheal.path /usr/local/sbin/tn-vpn-selfheal; do
        if [[ -e "${p}${f}" || -L "${p}${f}" ]]; then
            found="vpn"
            break
        fi
    done
    if [[ -e "${p}/etc/systemd/system/telcoin-alloy.service" ]]; then
        found="${found:+${found},}observability"
    fi
    if [[ -f "${p}/etc/caddy/Caddyfile" ]] \
        && grep -qF "# Managed by the Telcoin Node Manager" "${p}/etc/caddy/Caddyfile" 2>/dev/null; then
        found="${found:+${found},}caddy"
    fi
    [[ -n "$found" ]] || return 1
    printf '%s\n' "$found"
}

# -----------------------------------------------------------------------------
# .node-meta persistence (single primitive for every opt-in's state)
# -----------------------------------------------------------------------------

# node_meta_path — echo the active .node-meta path. The unified install
# (/etc/telcoin/.node-meta) is checked first; legacy per-role installs are
# resolved by fallback.sh. Returns 1 if no node is installed.
node_meta_path() {
    local unified="${TN_ROOT_PREFIX:-}/etc/telcoin/.node-meta"
    [[ -f "$unified" ]] && { printf '%s\n' "$unified"; return 0; }
    tn_legacy_node_meta_path
}

# meta_get <key> [file] — echo KEY's value (everything after the first '='). Returns
# 1 (and echoes nothing) if the key/file is absent. Default file = node_meta_path.
# One trailing CR is dropped, so a .node-meta saved with CRLF line endings reads
# NETWORK=testnet, not "testnet\r". A key on more than one line has no single
# value: meta_get then prints nothing on stdout, warns on stderr naming the key
# and the file, and returns 2. Callers that treat any non-zero rc as "absent"
# get no value either way.
meta_get() {
    local key="${1:-}" file="${2:-}" line cr n
    cr=$'\r'
    [[ -n "$file" ]] || file="$(node_meta_path)" || return 1
    [[ -f "$file" ]] || return 1
    n="$(grep -c -E "^${key}=" "$file" 2>/dev/null)" || true
    case "$n" in
        ""|0) return 1 ;;
        1) ;;
        *)
            print_warn "meta_get: ${key} is set ${n} times in ${file}; using none of them (remove the extra lines)" >&2
            return 2
            ;;
    esac
    line="$(grep -m1 -E "^${key}=" "$file" 2>/dev/null)" || return 1
    [[ -n "$line" ]] || return 1
    line="${line%"$cr"}"
    printf '%s\n' "${line#*=}"
}

# meta_set <key> <value> [file] — idempotent upsert into .node-meta. The file
# is rewritten root:root 0600 through tn_write_root_file (a temp file in the same
# directory, then one rename), so its directory must pass tn_root_dir_ok and the
# file must not be a symlink. Values containing / + = are safe (no sed). Every
# other key in the file survives; a KEY= line ending in CR (a file saved with
# CRLF line endings) is replaced like any other, and the rewrite drops the
# trailing CR of every line. Refuses (rc 1, file untouched) a key that is not
# ^[A-Z][A-Z0-9_]*$, a value holding a CR or LF (which would otherwise smuggle a
# second KEY= line into the file), no .node-meta to write, or a write that
# tn_write_root_file refuses (a host laid out by an older release: run
# tn_migrate_ownership). rc 2 when the write failed. Warnings go to stderr so
# JSON-mode callers keep a clean stdout.
meta_set() {
    local key="${1:-}" val="${2:-}" file="${3:-}" nl cr body="" dir
    nl=$'\n'
    cr=$'\r'
    if [[ ! "$key" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
        print_warn "meta_set: refusing key '${key}' (expected A-Z, 0-9 and _ only, starting with a letter)" >&2
        return 1
    fi
    if [[ "$val" == *"$nl"* || "$val" == *"$cr"* ]]; then
        print_warn "meta_set: refusing a value for ${key} that contains a line break" >&2
        return 1
    fi
    [[ -n "$file" ]] || file="$(node_meta_path || true)"
    if [[ -z "$file" ]]; then
        print_warn "meta_set: no .node-meta found; cannot persist ${key}" >&2
        return 1
    fi
    dir="${file%/*}"
    if [[ -n "$dir" && ! -e "$dir" ]]; then
        install -d -o root -g root -m 0755 -- "$dir" || return 2
    fi
    if [[ -f "$file" && ! -L "$file" ]]; then
        body="$(_tn_meta_rewrite "$key" "$file")" || return 2
    fi
    _tn_meta_write "$file" "$body" "${key}=${val}"
}

# _tn_meta_write FILE BODY [LINE] — write BODY (and LINE, when given) to FILE
# root:root 0600 via tn_write_root_file; its return code. Each non-empty part
# ends with a newline; both empty writes an empty file. Fed by a here-string,
# not a pipe, so the write runs in the caller's shell.
_tn_meta_write() {
    local text="$2" nl=$'\n'
    if [[ -n "${3:-}" ]]; then
        if [[ -n "$text" ]]; then text="${text}${nl}"; fi
        text="${text}$3"
    fi
    if [[ -z "$text" ]]; then
        tn_write_root_file "$1" 0600 < /dev/null
    else
        tn_write_root_file "$1" 0600 <<< "$text"
    fi
}

# _tn_meta_rewrite <key> <file> — print FILE without its KEY= lines (CRLF lines
# included) and with one trailing CR dropped from every other line. The key is
# matched as a literal prefix. rc 1 only when FILE cannot be read.
_tn_meta_rewrite() {
    TN_META_KEY="$1" awk '
        { sub(/\r$/, "") }
        index($0, ENVIRON["TN_META_KEY"] "=") != 1 { print }
    ' "$2" 2>/dev/null
}

# meta_unset <key> [file] — remove every KEY= line from .node-meta (a line ending
# in CR included; the rewrite drops the trailing CR of every line). rc 0 when the
# key (or the file) is absent, and the file is then left untouched. Same key rule
# and the same root-owned 0600 write as meta_set (rc 1 refused, 2 failed); other
# keys survive.
meta_unset() {
    local key="${1:-}" file="${2:-}" body
    if [[ ! "$key" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
        print_warn "meta_unset: refusing key '${key}' (expected A-Z, 0-9 and _ only, starting with a letter)" >&2
        return 1
    fi
    [[ -n "$file" ]] || file="$(node_meta_path || true)"
    [[ -n "$file" && -f "$file" ]] || return 0
    grep -qE "^${key}=" "$file" 2>/dev/null || return 0
    if [[ -L "$file" ]]; then
        print_warn "meta_unset: refusing ${file}: it is a symlink" >&2
        return 1
    fi
    body="$(_tn_meta_rewrite "$key" "$file")" || return 2
    _tn_meta_write "$file" "$body"
}

# -----------------------------------------------------------------------------
# Overlay-IP / CIDR validation (WireGuard admin overlay)
# -----------------------------------------------------------------------------

# validate_cidr <a.b.c.d/N> — a syntactically valid IPv4 CIDR (mask 0..32).
validate_cidr() {
    local cidr="$1" ip mask
    [[ "$cidr" == */* ]] || return 1
    ip="${cidr%/*}"; mask="${cidr#*/}"
    [[ "$mask" =~ ^[0-9]+$ ]] && (( mask >= 0 && mask <= 32 )) || return 1
    validate_ipv4 "$ip"
}

# validate_overlay_ip <a.b.c.d> — an IPv4 inside 10.100.0.0/16, host octet 1..254,
# network-gated: names the reserved overlay net of the testnet core nodes; no endpoint
# NOT in a reserved /24 (hub/adiri/devnet/maintainers). The core team assigns one
# from the external band (10.100.20.0/24+); see lib/testnet-addons.env.
validate_overlay_ip() {
    local ip="$1" net idx r
    [[ "$ip" =~ ^10\.100\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    net="${BASH_REMATCH[1]}"; idx="${BASH_REMATCH[2]}"
    (( net >= 0 && net <= 255 )) || return 1
    (( idx >= 1 && idx <= 254 )) || return 1
    for r in ${TN_OVERLAY_RESERVED_NETS:-0 1 2 9}; do
        [[ "$net" == "$r" ]] && return 1
    done
    return 0
}

# -----------------------------------------------------------------------------
# ufw helpers (shared by firewall-setup.sh, setup-vpn.sh, setup-observability.sh)
# Historically defined in firewall-setup.sh; centralized here so the standalone
# add-on scripts can reuse them. firewall-setup.sh no longer redefines these four.
# -----------------------------------------------------------------------------

ufw_installed() { command -v ufw &>/dev/null; }

# ufw_active — 0 when ufw reports Status: active. The output is captured before it
# is searched: piped into `grep -q`, grep could stop reading at the match, ufw
# then dies of SIGPIPE, and under pipefail the check reads as false.
ufw_active() {
    local out
    out="$(ufw status 2>/dev/null)" || return 1
    grep -q "Status: active" <<<"$out"
}

# ufw_has_allow <port> <tcp|udp> — 0 if an ALLOW rule for that port/proto exists.
# Matches both regular and (v6) entries; protocol is matched explicitly. Captures
# the output first, as ufw_active does.
ufw_has_allow() {
    local port="${1:-}" proto="${2:-}" out
    out="$(ufw status 2>/dev/null)" || return 1
    grep -qE "^${port}/${proto}([[:space:]]+\(v6\))?[[:space:]]+ALLOW" <<<"$out"
}

# get_ssh_port — the sshd listen port (defaults to 22 when unset).
get_ssh_port() {
    grep -E "^Port " /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' || echo "22"
}

# validate_health_src <ip|cidr> — accept a bare IPv4/IPv6 OR a CIDR (v4 or v6).
# For a CIDR, split on '/', require a decimal mask without leading zeros, and
# dispatch by family: IPv4 with mask 8..32, or IPv6 with mask 8..128. For a bare
# address: IPv4 or IPv6. An IPv4 octet with a leading zero (010.0.0.1) is refused,
# as ufw refuses it. An IPv6 address is hex groups only (validate_ipv6, the
# grammar tn-p2p-allow-sync parses P2P_ALLOW_FROM with): a dotted IPv4 tail
# (::ffff:192.0.2.1) is refused, because firewall-setup.sh's fw_allow_src_dropped
# knows an IPv4-mapped host only in hex (::ffff:c000:201). A /0 mask or the
# unspecified address (0.0.0.0, ::) means "anywhere" and is refused, and so is
# any mask shorter than /8. Generalizes the IPv4-only validate_cidr for the
# operator-chosen health and SSH sources. Returns 0 if valid.
validate_health_src() {
    local src="${1:-}" ip mask
    # Never "anywhere": no /0 mask and no unspecified address.
    case "$src" in
        0.0.0.0|0.0.0.0/*|::|::/*) return 1 ;;
    esac
    ip="${src%%/*}"
    if validate_ipv4 "$ip"; then
        [[ ".${ip}" == *.0[0-9]* ]] && return 1
    elif [[ "$ip" == *.* ]] || ! validate_ipv6 "$ip"; then
        return 1
    fi
    [[ "$src" == */* ]] || return 0
    mask="${src#*/}"
    [[ "$mask" =~ ^[123456789][0123456789]{0,2}$ ]] || return 1
    (( mask >= 8 )) || return 1
    if validate_ipv4 "$ip"; then
        (( mask <= 32 ))
    else
        (( mask <= 128 ))
    fi
}

# kuma_extra_list — echo the space-separated operator-chosen health sources persisted
# in .node-meta (KUMA_EXTRA_SRC), or nothing. The single source of truth for the set.
# rc 2 (nothing printed, a message on stderr) when the key is on more than one line:
# the set is then unknown and callers must not rewrite or apply it.
kuma_extra_list() {
    local v rc
    rc=0
    v="$(meta_get KUMA_EXTRA_SRC 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 2 ]]; then
        print_warn "KUMA_EXTRA_SRC is set more than once in .node-meta; no extra health source is applied until the extra lines are removed." >&2
        return 2
    fi
    [[ -n "$v" ]] && printf '%s\n' "$v"
    return 0
}

# apply_kuma_extra_rules — (re)apply an `allow from <src>` rule for every operator-
# persisted health source so they survive a `ufw --force reset`. Idempotent (ufw
# dedups) and quiet (the operator gets a dedicated confirmation elsewhere). No-op when
# the list is empty. Every entry must pass validate_health_src (so never /0); an entry
# that does not is skipped with a warning. rc 1 when an entry was skipped, a rule
# failed or the list is unreadable (duplicated key), else 0.
apply_kuma_extra_rules() {
    local src list rc
    local -a srcs
    rc=0
    list="$(kuma_extra_list)" || return 1
    read -r -a srcs <<< "$list" || true
    for src in ${srcs[@]+"${srcs[@]}"}; do
        if ! validate_health_src "$src"; then
            print_warn "Skipping health source '${src}' from KUMA_EXTRA_SRC: not an address or a CIDR of /8 or narrower." >&2
            rc=1
            continue
        fi
        ufw allow from "$src" to any port "${TN_KUMA_PORT}" proto tcp >/dev/null 2>&1 || rc=1
    done
    return "$rc"
}

# kuma_extra_add <src> — validate, dedupe-append to KUMA_EXTRA_SRC, persist, then apply
# the single ufw allow rule. Returns non-zero WITHOUT persisting on invalid input.
kuma_extra_add() {
    local src="$1" cur s
    validate_health_src "$src" || return 1
    cur="$(kuma_extra_list)" || return 1
    for s in $cur; do
        # Already persisted: just (re)apply the rule idempotently and report success.
        if [[ "$s" == "$src" ]]; then
            ufw allow from "$src" to any port "${TN_KUMA_PORT}" proto tcp >/dev/null 2>&1 || true
            return 0
        fi
    done
    meta_set KUMA_EXTRA_SRC "${cur:+$cur }$src"
    ufw allow from "$src" to any port "${TN_KUMA_PORT}" proto tcp >/dev/null 2>&1 || true
}

# kuma_extra_remove <src> — drop <src> from KUMA_EXTRA_SRC, persist the trimmed list,
# then delete its ufw allow rule. Removing an entry that isn't present is harmless.
# The rule stays when a worker gateway source (GATEWAY_ALLOW_FROM) is the same ufw
# source (tn_gateway_src_canon), or when that list cannot be read (a duplicated key):
# the gateway needs the same health-port rule.
kuma_extra_remove() {
    local src="$1" cur new="" s gw="" rc=0
    cur="$(kuma_extra_list)" || return 1
    for s in $cur; do
        [[ "$s" == "$src" ]] && continue
        new="${new:+$new }$s"
    done
    meta_set KUMA_EXTRA_SRC "$new"
    gw="$(tn_gateway_from_list)" || rc=$?
    [[ $rc -ne 2 ]] || return 0
    gw="${gw},"
    while [[ -n "$gw" ]]; do
        s="${gw%%,*}"
        gw="${gw#*,}"
        [[ -n "$s" ]] || continue
        if [[ "$(tn_gateway_src_canon "$s")" == "$(tn_gateway_src_canon "$src")" ]]; then
            print_info "Kept the ufw rule for ${src} on port ${TN_KUMA_PORT}: the worker gateway list (GATEWAY_ALLOW_FROM) still admits it" >&2
            return 0
        fi
    done
    ufw delete allow from "$src" to any port "${TN_KUMA_PORT}" proto tcp >/dev/null 2>&1 || true
}

# apply_kuma_rule — source-restrict the health probe (port TN_KUMA_PORT) to the
# Association uptime monitor (TN_KUMA_SRC) as the always-on baseline, PLUS any
# operator-chosen sources persisted in KUMA_EXTRA_SRC (apply_kuma_extra_rules). First
# removes any pre-existing open-to-anywhere rule for the port: ufw does NOT replace
# rules, so a lingering "allow <port>/tcp" (Anywhere) would otherwise shadow the
# restriction and keep the port open to the whole internet. Because every call site
# routes through here, the operator's extras are restored automatically after a
# `ufw --force reset`. Idempotent (ufw dedups identical rules).
# Testnet and devnet only (is_testnet_like reads NETWORK, which the caller loads from
# .node-meta). On any other network, NETWORK unset included, the health port is
# never opened: the open rule, the monitor rule and the operator extras are deleted
# instead, and the function returns 1 with a warning on stderr; rc 2 (an error on
# stderr) when one of those deletes fails, so the caller stops instead of leaving
# the port open (ufw returns 0 for a rule that is not there).
apply_kuma_rule() {
    local rc src list
    local -a srcs
    rc=0
    if ! is_testnet_like; then
        list="$(meta_get KUMA_EXTRA_SRC 2>/dev/null)" || list=""
        read -r -a srcs <<< "$list" || true
        for src in "" "${TN_KUMA_SRC}" ${srcs[@]+"${srcs[@]}"}; do
            if [[ -z "$src" ]]; then
                ufw delete allow "${TN_KUMA_PORT}/tcp" >/dev/null 2>&1 && continue
            else
                ufw delete allow from "$src" to any port "${TN_KUMA_PORT}" proto tcp >/dev/null 2>&1 && continue
            fi
            print_error "Could not delete the health-port rule ${TN_KUMA_PORT}/tcp${src:+ from ${src}}; the port may still be open. Check: sudo ufw status numbered" >&2
            return 2
        done
        print_warn "Health port ${TN_KUMA_PORT}/tcp stays closed: health monitoring is a testnet-only add-on (NETWORK=${NETWORK:-unset})." >&2
        return 1
    fi
    # Drop a stale open-to-Anywhere rule (and its v6 twin) for the health port, if any.
    ufw delete allow "${TN_KUMA_PORT}/tcp" >/dev/null 2>&1 || true
    ufw allow from "${TN_KUMA_SRC}" to any port "${TN_KUMA_PORT}" proto tcp || rc=$?
    # Layer operator-chosen sources on top of the TA baseline.
    apply_kuma_extra_rules || rc=1
    return "$rc"
}

# apply_lb_hc_rule — admit the load-balancer health-check source ranges (TN_LB_HC_RANGES,
# comma-separated CIDRs) to the health port. No-op when TN_LB_HC_RANGES is empty (the
# default), so non-LB nodes are unaffected. Idempotent (ufw dedups). Distinct from the
# Kuma/operator sources so the LB ranges are obvious and not confused with monitor hosts.
# Called from apply_recommended_firewall (every enable re-stages it after a ufw reset).
apply_lb_hc_rule() {
    [[ -n "${TN_LB_HC_RANGES:-}" ]] || return 0
    local src
    # Split on commas; ufw rejects a comma-joined list, so add one rule per CIDR.
    IFS=',' read -ra _lb_hc_srcs <<< "${TN_LB_HC_RANGES}"
    for src in "${_lb_hc_srcs[@]}"; do
        src="${src//[[:space:]]/}"   # tolerate "a, b" spacing
        [[ -n "$src" ]] || continue
        ufw allow from "$src" to any port "${TN_KUMA_PORT}" proto tcp >/dev/null 2>&1 || true
    done
}

# allow_overlay_ssh — admit SSH from the maintainer overlay range
# (TN_OVERLAY_ADMIN_CIDR, not the whole overlay) so the core team can reach the node
# over the VPN even after public SSH is restricted. Deletes the older whole-overlay
# rule first. Testnet and devnet only: on any other network it deletes both rules
# and returns 1. Idempotent.
allow_overlay_ssh() {
    local port
    port="$(get_ssh_port | head -n1)"
    [[ "$port" =~ ^[0-9]+$ ]] || port=22
    if [[ "${TN_OVERLAY_CIDR}" != "${TN_OVERLAY_ADMIN_CIDR}" ]]; then
        ufw delete allow from "${TN_OVERLAY_CIDR}" to any port "${port}" proto tcp >/dev/null 2>&1 || true
    fi
    if ! is_testnet_like; then
        ufw delete allow from "${TN_OVERLAY_ADMIN_CIDR}" to any port "${port}" proto tcp >/dev/null 2>&1 || true
        print_warn "Overlay SSH is a testnet-only add-on (NETWORK=${NETWORK:-unset}); no overlay rule added." >&2
        return 1
    fi
    ufw allow from "${TN_OVERLAY_ADMIN_CIDR}" to any port "${port}" proto tcp
}

# -----------------------------------------------------------------------------
# Node-launch flag tail (healthcheck + JSON log shipping)
# -----------------------------------------------------------------------------

# tn_node_launch_flags <docker|binary> — the extra `telcoin node` flags implied by
# the opt-ins enabled for THIS setup run, as one space-joined string (emit on a
# single line to avoid dangling-backslash bugs when the tail is empty). Reads the
# ENABLE_* globals set by prompt_testnet_addons. obs flags come from
# obs_reth_log_flags / obs_metrics_reth_flags (lib/observability.sh); the log flags
# branch on install method because the reth log dir differs (container
# /home/nonroot/logs vs host /var/log/telcoin), while --metrics is a loopback addr.
# --metrics is gated here (not unconditional) so a metrics-off node runs reth's
# zero-overhead noop recorder — byte-identical to a node installed without these scripts.
tn_node_launch_flags() {
    local method="$1" flags=""
    # is_testnet_like (testnet OR devnet) — devnet shares the same opt-in add-on surface
    # (see is_testnet_like at the top of this file). Each feature below stays individually
    # gated by its own ENABLE_* (default off), so this only lets devnet REACH those gates;
    # it emits nothing extra unless an opt-in is explicitly turned on.
    is_testnet_like || { printf '%s' ""; return 0; }
    if [[ "${ENABLE_HEALTHCHECK_MONITOR:-false}" == "true" ]]; then
        flags+=" --healthcheck ${TN_KUMA_PORT}"
    fi
    if [[ "${ENABLE_METRICS:-false}" == "true" ]] && declare -F obs_metrics_reth_flags >/dev/null 2>&1; then
        flags+=" $(obs_metrics_reth_flags)"
    fi
    if [[ "${ENABLE_OBSERVABILITY:-false}" == "true" ]] && declare -F obs_reth_log_flags >/dev/null 2>&1; then
        flags+=" $(obs_reth_log_flags "$method")"
    fi
    printf '%s' "${flags# }"
}

# tn_node_launch_target — echo "<svc> <method> <file>" for the installed node, where
# file is the launch config to patch: the start script under
# /usr/local/libexec/telcoin (tn_start_script_path), else the start wrapper an older
# release wrote as ${DEFAULT_INSTALL_DIR}/start-<svc>.sh, else the systemd unit
# (old installs that run the node inline: `docker run ...` or
# `<binary> node ...` on the ExecStart= line). rc 1 no node service; 2 INSTALL_METHOD
# appears more than once in .node-meta; 3 refused: the file is a symlink, is not
# owned by root, or its directory fails tn_root_dir_ok (an older layout: run
# tn_migrate_ownership). A message on stderr explains rc 2 and 3.
tn_node_launch_target() {
    local svc method meta file rc=0 smethod new
    svc="$(tn_resolve_service)" || return 1
    meta="$(node_meta_path || true)"
    method="$(meta_get INSTALL_METHOD "$meta" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_warn "tn_node_launch_target: INSTALL_METHOD is set more than once in ${meta}; remove the extra lines first" >&2
        return 2
    fi
    [[ -n "$method" ]] || method="binary"
    smethod="source"
    [[ "$method" == "docker" ]] && smethod="docker"
    new="${TN_ROOT_PREFIX:-}$(tn_start_script_path "$smethod")"
    if [[ -e "$new" || -L "$new" ]]; then
        file="$new"
    elif [[ ! -e "${DEFAULT_INSTALL_DIR}/start-${svc}.sh" && ! -L "${DEFAULT_INSTALL_DIR}/start-${svc}.sh" ]]; then
        file="${TN_ROOT_PREFIX:-}/etc/systemd/system/${svc}.service"
    else
        file="${DEFAULT_INSTALL_DIR}/start-${svc}.sh"
    fi
    if ! _tn_root_file_ok "$file"; then
        print_warn "tn_node_launch_target: refusing ${file}: it is a symlink, not owned by root, or in a directory that is not root-owned (run the ownership migration)" >&2
        return 3
    fi
    printf '%s %s %s\n' "$svc" "$method" "$file"
}

# _tn_root_file_ok PATH — rc 0 when PATH does not exist or is a regular,
# root-owned file that is not a symlink, and its directory passes tn_root_dir_ok.
_tn_root_file_ok() {
    local p="${1:-}" dir owner
    [[ "$p" == /* && ! -L "$p" ]] || return 1
    dir="${p%/*}"
    [[ -n "$dir" ]] || dir=/
    tn_root_dir_ok "$dir" || return 1
    [[ -e "$p" ]] || return 0
    [[ -f "$p" ]] || return 1
    owner="$(stat -c %u -- "$p" 2>/dev/null)" || return 1
    [[ "$owner" == 0 ]]
}

# -----------------------------------------------------------------------------
# Node launch file: target line and flag edits (COMMON_VERSION >= 1.6.0)
# -----------------------------------------------------------------------------
#
# A launch file is the start wrapper setup-node.sh writes (its heredoc joins the
# command onto one `exec docker run ... telcoin node ...` or `exec <binary> node
# ...` line; hand edits may split it with trailing backslashes) or, on old docker
# installs, the systemd unit that holds the whole command on one ExecStart= line.
# Every helper below reads it the same way:
#   * a line whose first non-blank character is # is a comment (; too in a .service
#     file). In a shell wrapper a comment line ends a continued command, as bash
#     reads it; in a unit it is skipped and the command goes on (systemd.syntax).
#   * words are split as the shell splits them, so "$(cat /etc/telcoin/x.yaml)" is
#     one word, and a word starting with # begins a trailing comment. In a
#     wrapper an unquoted ; | & < > ( ) ends a word, and a node command holding
#     one (a pipe, &&, 2>&1, a trailing &) is not one simple command, so it is
#     neither read nor edited (rc 3). No shell reads a unit, so there those
#     characters are part of a word, and only a ; standing alone as a word
#     (systemd's separator between two commands) has that effect. New values
#     and flags must be single shell words in both kinds of file.
#   * the target line is the first non-comment line holding the word --http in a
#     command that has the word `node` before it. New flags go there, before a
#     trailing backslash, else at the end of the line.
#   * reads and edits of an existing flag look only at the words after `node` in
#     that command; FLAG=VALUE counts too. A value is the next word unless that
#     starts with -, so a flag followed by another flag is a boolean.
# Return codes shared by the edits: 0 changed, 1 no change needed, 2 no live node
# --http line, 3 refused (a trailing comment on a line that would change, a bad
# flag or value, a quote the parser cannot balance, or a staged copy that fails the
# checks), 4 I/O error. The file is untouched unless rc is 0. Edits are staged in a
# temp file and written back through tn_write_root_file (_tn_launch_write: owner
# root, group and mode kept, one rename; a refusal there is rc 3) only when
# the staged copy is non-empty, has as many --http lines as before, reads back as
# intended and, for a shell wrapper that passed bash -n, still passes it. The
# caller owns any backup, the daemon-reload of a unit and the restart.

# _tn_unit_runs_node_inline UNIT — rc 0 when the systemd unit UNIT itself holds the
# node command (`docker run ... node ... --http` or `<binary> node ... --http` on
# its ExecStart= line), as units from before the start scripts did. Reads only;
# the answer does not depend on who owns the install files.
_tn_unit_runs_node_inline() {
    local rc=0
    [[ -f "${1:-}" ]] || return 1
    _tn_launch_awk runner "$1" >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 10 ]]
}

# _tn_launch_is_unit FILE — rc 0 when FILE is a systemd unit (name ends in .service).
_tn_launch_is_unit() {
    [[ "${1:-}" == *.service ]]
}

# _tn_launch_awk MODE FILE [FLAG [VALUE [HASVAL [FLAGS [UNIT]]]]] — the launch-file
# parser. MODE is target (print the target line number), get, probe (print
# "<count> <boolean 0|1> <raw value>" of FLAG), runner (print "docker <image>" or
# "binary <path>"), args (print the words after `node`, as written, on one line),
# set, unset or inject (print the whole edited file). UNIT (1 or
# 0) says how to read FILE; it defaults to the name of FILE, and a staged temp copy
# passes the kind of the file it was made from. Inputs reach awk through the
# environment, so nothing is escape-processed. Exit 10 done, 11 no change needed or
# FLAG absent, 12 no target line, 13 refused, 14 VALUE (set) or FLAGS (inject) is
# not plain shell words; anything else is an awk failure.
_tn_launch_awk() {
    local unit="${7:-}"
    if [[ "$unit" != "0" && "$unit" != "1" ]]; then
        unit=0
        if _tn_launch_is_unit "$2"; then
            unit=1
        fi
    fi
    TN_LE_MODE="$1" TN_LE_FLAG="${3:-}" TN_LE_VALUE="${4:-}" TN_LE_HASVAL="${5:-0}" \
    TN_LE_FLAGS="${6:-}" TN_LE_UNIT="$unit" awk '
        function q_sq(s, i,    j) {
            j = index(substr(s, i), SQ)
            return j ? i + j - 1 : 0
        }
        function q_bq(s, i, n,    c) {
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == "\\") { i += 2; continue }
                if (c == "`") return i
                i++
            }
            return 0
        }
        function q_dq(s, i, n,    c) {
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == "\\") { i += 2; continue }
                if (c == "\"") return i
                if (c == "`") { i = q_bq(s, i + 1, n); if (!i) return 0; i++; continue }
                if (c == "$" && substr(s, i + 1, 1) == "(") { i = q_nest(s, i + 2, n, "(", ")"); if (!i) return 0; i++; continue }
                if (c == "$" && substr(s, i + 1, 1) == "{") { i = q_nest(s, i + 2, n, "{", "}"); if (!i) return 0; i++; continue }
                i++
            }
            return 0
        }
        function q_nest(s, i, n, op, cl,    c, d) {
            d = 1
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == "\\") { i += 2; continue }
                if (c == SQ) { i = q_sq(s, i + 1); if (!i) return 0; i++; continue }
                if (c == "\"") { i = q_dq(s, i + 1, n); if (!i) return 0; i++; continue }
                if (c == "`") { i = q_bq(s, i + 1, n); if (!i) return 0; i++; continue }
                if (c == op) d++
                else if (c == cl) { d--; if (!d) return i }
                i++
            }
            return 0
        }
        # Split s into words as the shell does. ln > 0 records them in the file
        # table (TT text, TL line, TS and TE first and last column); ln 0 records
        # them in W. Sets tk_n (words), tk_cont (ends in a continuation
        # backslash), tk_com (column of a trailing # comment, 0 for none),
        # tk_bad (a quote that does not close on this line), tk_meta (an
        # unquoted ; | & < > ( ) or line break: it ends a word, and the line is
        # more than one simple command or carries a redirection) and tk_glob
        # (an unquoted * ? [, which the shell would expand). With lit set (a
        # systemd unit line, which no shell reads) those characters are part of
        # a word, and only a ; standing alone as a word, the separator between
        # two commands in one ExecStart=, sets tk_meta.
        function tok(s, ln, lit,    n, i, c, st, j) {
            tk_n = 0; tk_cont = 0; tk_com = 0; tk_bad = 0; tk_meta = 0; tk_glob = 0
            n = length(s); i = 1
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == " " || c == "\t") { i++; continue }
                if (!lit && index(META, c)) { tk_meta = 1; i++; continue }
                if (c == "#") { tk_com = i; return }
                if (c == "\\" && substr(s, i + 1) ~ /^[ \t]*$/) { tk_cont = 1; return }
                st = i
                while (i <= n) {
                    c = substr(s, i, 1)
                    if (c == " " || c == "\t" || (!lit && index(META, c))) break
                    if (c == "\\") {
                        if (substr(s, i + 1) ~ /^[ \t]*$/) { tk_cont = 1; break }
                        i += 2; continue
                    }
                    if (index(GLOB, c)) tk_glob = 1
                    j = -1
                    if (c == SQ) j = q_sq(s, i + 1)
                    else if (c == "\"") j = q_dq(s, i + 1, n)
                    else if (c == "`") j = q_bq(s, i + 1, n)
                    else if (c == "$" && substr(s, i + 1, 1) == "(") j = q_nest(s, i + 2, n, "(", ")")
                    else if (c == "$" && substr(s, i + 1, 1) == "{") j = q_nest(s, i + 2, n, "{", "}")
                    if (j < 0) { i++; continue }
                    if (!j) { tk_bad = 1; return }
                    i = j + 1
                }
                tk_n++
                if (lit && substr(s, st, i - st) == ";") tk_meta = 1
                if (ln) { NT++; TT[NT] = substr(s, st, i - st); TL[NT] = ln; TS[NT] = st; TE[NT] = i - 1 }
                else W[tk_n] = substr(s, st, i - st)
                if (tk_cont) return
            }
        }
        # A word without its outer quotes, when one pair encloses all of it.
        function unq(t,    n, q) {
            n = length(t)
            if (n < 2) return t
            q = substr(t, 1, 1)
            if (q == SQ && q_sq(t, 2) == n) return substr(t, 2, n - 2)
            if (q == "\"" && q_dq(t, 2, n) == n) return substr(t, 2, n - 2)
            return t
        }
        # Line i rebuilt without the words in DEL and with the words in REP
        # replaced, keeping its indentation, the gaps between kept words and its
        # tail (a continuation backslash, say).
        function relin(i,    s, o, k, kept, tx) {
            s = L[i]; o = ""; kept = 0
            for (k = LT0[i]; k <= LT1[i]; k++) {
                if (k in DEL) continue
                tx = (k in REP) ? REP[k] : TT[k]
                if (kept) o = o substr(s, TE[k - 1] + 1, TS[k] - TE[k - 1] - 1) tx
                else o = substr(s, 1, TS[LT0[i]] - 1) tx
                kept = 1
            }
            if (!kept) o = substr(s, 1, TS[LT0[i]] - 1)
            return o substr(s, TE[LT1[i]] + 1)
        }
        # Apply DEL and REP to the node command. A line left with nothing but
        # blanks and a backslash is dropped; when that line ended the command,
        # the line before it loses its backslash. Returns 1 when a line that
        # would change has a trailing comment.
        function edit_cmd(    i, k, hit, s, last) {
            for (i = CF[tc]; i <= CL[tc]; i++) {
                if ((i in COM) || LT1[i] < LT0[i]) continue
                hit = 0
                for (k = LT0[i]; k <= LT1[i]; k++) if ((k in DEL) || (k in REP)) hit = 1
                if (!hit) continue
                if (LCOM[i]) return 1
                s = relin(i)
                if (s ~ /^[ \t]*(\\[ \t]*)?$/) DROP[i] = 1
                else NEWL[i] = s
            }
            last = CL[tc]
            if ((last in DROP) && !LCONT[last]) {
                for (i = last - 1; i >= CF[tc]; i--) {
                    if ((i in COM) || (i in DROP)) continue
                    s = (i in NEWL) ? NEWL[i] : L[i]
                    sub(/[ \t]*\\[ \t]*$/, "", s)
                    NEWL[i] = s
                    break
                }
            }
            return 0
        }
        # Line i with text added before a trailing backslash, else at the end.
        function ins_line(i, text,    s) {
            s = L[i]
            if (LCONT[i]) { sub(/[ \t]*\\[ \t]*$/, "", s); return s " " text " \\" }
            return s " " text
        }
        function emit(    i) {
            for (i = 1; i <= N; i++) {
                if (i in DROP) continue
                if (i in NEWL) print NEWL[i]
                else print L[i]
            }
        }
        BEGIN { SQ = sprintf("%c", 39); META = ";|&<>()\n\r"; GLOB = "*?[" }
        { L[NR] = $0 }
        END {
            N = NR
            mode = ENVIRON["TN_LE_MODE"]; unit = (ENVIRON["TN_LE_UNIT"] == "1")
            flag = ENVIRON["TN_LE_FLAG"]; val = ENVIRON["TN_LE_VALUE"]
            hasval = (ENVIRON["TN_LE_HASVAL"] == "1"); ins = ENVIRON["TN_LE_FLAGS"]
            # A new value must be one plain shell word and new flags plain
            # words: nothing the shell would split, redirect, run or expand.
            if (mode == "set" && hasval) {
                tok(val, 0)
                if (tk_n != 1 || tk_com || tk_bad || tk_cont || tk_meta || tk_glob || W[1] != val) exit 14
            }
            if (mode == "inject") {
                tok(ins, 0)
                if (tk_n < 1 || tk_com || tk_bad || tk_cont || tk_meta || tk_glob) exit 14
            }
            NT = 0; nc = 0; cont = 0
            for (i = 1; i <= N; i++) {
                s = L[i]
                if (s ~ /^[ \t]*#/ || (unit && s ~ /^[ \t]*;/)) {
                    COM[i] = 1
                    if (!unit) cont = 0
                    continue
                }
                if (!cont) { nc++; CF[nc] = i; CT0[nc] = NT + 1 }
                LT0[i] = NT + 1
                tok(s, i, unit)
                LT1[i] = NT; LCONT[i] = tk_cont; LCOM[i] = tk_com; LBAD[i] = tk_bad; LMETA[i] = tk_meta
                for (k = LT0[i]; k <= NT; k++) TC[k] = nc
                CL[nc] = i; CT1[nc] = NT
                cont = tk_cont && !tk_bad
            }
            tk = 0
            for (k = 1; k <= NT; k++) {
                if (TT[k] != "--http") continue
                c = TC[k]
                for (j = CT0[c]; j < k; j++) if (TT[j] == "node") break
                if (j < k) { tk = k; tn = j; tc = c; break }
            }
            if (!tk) exit 12
            tl = TL[tk]
            # A quote the parser could not close makes the command unreliable;
            # in a shell wrapper one anywhere before it does too. An operator or
            # redirection inside the node command (a pipe, &&, 2>&1, a trailing
            # &; in a unit a ; word between two commands) means it is not one
            # simple command, so it is not read or edited.
            for (i = (unit ? CF[tc] : 1); i <= CL[tc]; i++) if (LBAD[i]) exit 13
            for (i = CF[tc]; i <= CL[tc]; i++) if (LMETA[i]) exit 13
            if (mode == "target") { print tl; exit 10 }
            if (mode == "inject") {
                if (LCOM[tl]) exit 13
                NEWL[tl] = ins_line(tl, ins)
                emit(); exit 10
            }
            no = 0
            for (k = tn + 1; k <= CT1[tc]; k++) {
                t = TT[k]
                if (t == flag) {
                    no++; OF[no] = k; OV[no] = 0; OB[no] = 1; OR[no] = ""
                    if (k < CT1[tc] && substr(TT[k + 1], 1, 1) != "-") { OV[no] = k + 1; OB[no] = 0; OR[no] = TT[k + 1]; k++ }
                } else if (index(t, flag "=") == 1) {
                    no++; OF[no] = k; OV[no] = 0; OB[no] = 0; OR[no] = substr(t, length(flag) + 2)
                }
            }
            if (mode == "get") { if (!no) exit 11; print unq(OR[1]); exit 10 }
            if (mode == "probe") { printf "%d %d %s\n", no, (no ? OB[1] : 0), (no ? OR[1] : ""); exit 10 }
            if (mode == "args") { s = ""; for (k = tn + 1; k <= CT1[tc]; k++) s = s (s == "" ? "" : " ") TT[k]; print s; exit 10 }
            if (mode == "runner") {
                dk = 0; dr = 0
                for (k = CT0[tc]; k < tn; k++) {
                    t = unq(TT[k]); sub(/^ExecStart=[-@:+!]*/, "", t); b = t; sub(/^.*\//, "", b)
                    if (b == "docker") dk = k
                    else if (dk && TT[k] == "run") { dr = k; break }
                }
                if (dr) {
                    b = unq(TT[tn - 1]); sub(/^.*\//, "", b)
                    im = (b == "telcoin" || b == "telcoin-network") ? tn - 2 : tn - 1
                    if (im <= dr) exit 11
                    print "docker " unq(TT[im]); exit 10
                }
                if (tn <= CT0[tc]) exit 11
                t = unq(TT[tn - 1]); sub(/^ExecStart=[-@:+!]*/, "", t)
                print "binary " t; exit 10
            }
            if (mode == "unset") {
                if (!no) exit 11
                for (m = 1; m <= no; m++) { DEL[OF[m]] = 1; if (OV[m]) DEL[OV[m]] = 1 }
                if (edit_cmd()) exit 13
                emit(); exit 10
            }
            if (mode == "set") {
                nt = hasval ? flag " " val : flag
                if (no) {
                    if (no == 1 && (hasval ? (!OB[1] && OR[1] == val) : OB[1])) exit 11
                    REP[OF[1]] = nt; if (OV[1]) DEL[OV[1]] = 1
                    for (m = 2; m <= no; m++) { DEL[OF[m]] = 1; if (OV[m]) DEL[OV[m]] = 1 }
                    if (edit_cmd()) exit 13
                } else {
                    if (LCOM[tl]) exit 13
                    NEWL[tl] = ins_line(tl, nt)
                }
                emit(); exit 10
            }
            exit 13
        }
    ' "$2"
}

# _tn_launch_flag_ok FLAG — rc 0 for a long option name such as --state-export-keep.
_tn_launch_flag_ok() {
    local re='^--[A-Za-z0-9][A-Za-z0-9._-]*$'
    [[ "${1:-}" =~ $re ]]
}

# _tn_launch_http_count FILE — the number of lines holding the word --http, comment
# lines included (the same count tn_node_strip_observer_flag compares).
_tn_launch_http_count() {
    grep -cE -- '(^|[[:space:]])--http([[:space:]]|\\?$)' "$1" 2>/dev/null || true
}

# _tn_launch_live_lines FILE [UNIT] — the non-comment lines of FILE, read as a unit
# when UNIT is 1 (default: from the name of FILE).
_tn_launch_live_lines() {
    local unit="${2:-}"
    if [[ "$unit" != "0" && "$unit" != "1" ]]; then
        unit=0
        if _tn_launch_is_unit "$1"; then
            unit=1
        fi
    fi
    awk -v u="$unit" '/^[ \t]*#/ { next } u == 1 && /^[ \t]*;/ { next } { print }' "$1" 2>/dev/null
}

# _tn_launch_same_but OLD NEW LINE TEXT — rc 0 when NEW has as many lines as OLD
# and matches it everywhere except line LINE, which reads TEXT.
_tn_launch_same_but() {
    TN_LE_TEXT="$4" awk -v n="$3" '
        NR == FNR { b[FNR] = $0; nb = FNR; next }
        { nl = FNR
          if (FNR == n + 0) { if ($0 != ENVIRON["TN_LE_TEXT"]) bad = 1 }
          else if ($0 != b[FNR]) bad = 1 }
        END { exit (bad || nl != nb || n + 0 < 1) }
    ' "$1" "$2" 2>/dev/null
}

# _tn_launch_staged_ok OP FILE TMP FLAG VALUE HASVAL FLAGS MARKER — rc 0 when the
# staged copy TMP of FILE may be written: non-empty, as many --http lines, and the
# change reads back as intended (set: FLAG once, with VALUE or as a boolean; unset:
# FLAG gone; inject: only the target line changed, to that line plus FLAGS, and
# MARKER now on a live line). A shell wrapper that passed bash -n must still pass.
_tn_launch_staged_ok() {
    local op="$1" file="$2" tmp="$3" flag="$4" value="$5" hasval="$6" flags="$7" marker="$8"
    local unit=0 before after rc probe n b raw tl old want re live
    if _tn_launch_is_unit "$file"; then
        unit=1
    fi
    [[ -s "$tmp" ]] || return 1
    before="$(_tn_launch_http_count "$file")"
    after="$(_tn_launch_http_count "$tmp")"
    [[ -n "$before" && "$before" == "$after" ]] || return 1
    case "$op" in
        set|unset)
            rc=0
            probe="$(_tn_launch_awk probe "$tmp" "$flag" "" 0 "" "$unit")" || rc=$?
            [[ "$rc" -eq 10 ]] || return 1
            n=""
            b=""
            raw=""
            read -r n b raw <<<"$probe" || true
            if [[ "$op" == "unset" ]]; then
                [[ "$n" == "0" ]] || return 1
            elif [[ "$hasval" == "1" ]]; then
                [[ "$n" == "1" && "$b" == "0" && "$raw" == "$value" ]] || return 1
            else
                [[ "$n" == "1" && "$b" == "1" ]] || return 1
            fi
            ;;
        inject)
            rc=0
            tl="$(_tn_launch_awk target "$file")" || rc=$?
            [[ "$rc" -eq 10 && "$tl" =~ ^[0-9]+$ ]] || return 1
            old="$(sed -n "${tl}p" "$file")"
            re='[[:space:]]*\\[[:space:]]*$'
            if [[ "$old" =~ $re ]]; then
                want="${old%"${BASH_REMATCH[0]}"} ${flags} \\"
            else
                want="${old} ${flags}"
            fi
            _tn_launch_same_but "$file" "$tmp" "$tl" "$want" || return 1
            live="$(_tn_launch_live_lines "$tmp" "$unit")"
            grep -qE -- "$marker" <<<"$live" 2>/dev/null || return 1
            ;;
        *)
            return 1
            ;;
    esac
    if [[ "$unit" -eq 0 ]] && "${BASH:-bash}" -n "$file" 2>/dev/null \
        && ! "${BASH:-bash}" -n "$tmp" 2>/dev/null; then
        return 1
    fi
    return 0
}

# _tn_launch_write FILE TMP — replace FILE with the content of TMP through
# tn_write_root_file: owner root, FILE's group and mode kept (group and other
# write dropped), one rename, so FILE is never half-written. rc 0 written, 3
# refused (FILE a symlink, or its directory not root-owned), 4 I/O error.
_tn_launch_write() {
    local file="$1" tmp="$2" st mode group rc=0
    st="$(stat -c '%a %g' -- "$file" 2>/dev/null)" || return 4
    mode="$(_tn_strip_gw "${st%% *}")"
    group="${st##* }"
    tn_write_root_file "$file" "$mode" "$group" < "$tmp" || rc=$?
    case "$rc" in
        0) cmp -s "$tmp" "$file" || return 4 ;;
        1) return 3 ;;
        *) return 4 ;;
    esac
    return 0
}

# _tn_launch_edit OP FILE FLAG VALUE HASVAL FLAGS MARKER — stage one edit with the
# parser, check the staged copy and write it back. rc per the family table.
_tn_launch_edit() {
    local op="$1" file="$2" flag="$3" value="$4" hasval="$5" flags="$6" marker="$7" tmp rc
    tmp="$(mktemp 2>/dev/null || true)"
    [[ -n "$tmp" && -f "$tmp" ]] || return 4
    rc=0
    _tn_launch_awk "$op" "$file" "$flag" "$value" "$hasval" "$flags" > "$tmp" 2>/dev/null || rc=$?
    case "$rc" in
        10) rc=0 ;;
        11) rc=1 ;;
        12) rc=2 ;;
        13) rc=3 ;;
        14)
            rc=3
            if [[ "$op" == "set" ]]; then
                printf 'tn_launch_flag_set: the value for %s is not a single shell word (a space, an unquoted ; | & < > ( ) * ? [, a line break or an open quote)\n' "$flag" >&2
            else
                printf 'tn_node_inject_flags: FLAGS are not single shell words (an unquoted ; | & < > ( ) * ? [, a line break, an open quote or a # word)\n' >&2
            fi
            ;;
        *)  rc=4 ;;
    esac
    if [[ "$rc" -eq 0 ]]; then
        if ! _tn_launch_staged_ok "$op" "$file" "$tmp" "$flag" "$value" "$hasval" "$flags" "$marker"; then
            rc=3
        elif [[ ! -w "$file" ]]; then
            rc=4
        else
            _tn_launch_write "$file" "$tmp" || rc=$?
        fi
    fi
    rm -f "$tmp"
    return "$rc"
}

# tn_node_inject_flags FILE MARKER_ERE FLAGS — add FLAGS (one or more words, copied
# verbatim) to the target line of launch file FILE unless MARKER_ERE, an extended
# regex, already matches a non-comment line. FLAGS must contain what MARKER_ERE
# matches, so a second call changes nothing. rc per the family table: 1 when the
# marker is already on a live line; 3 when FLAGS is empty or not single shell words
# (an unquoted ; | & < > ( ) * ? [, a line break, an open quote or a # word; a
# line on stderr says so), carries $, % or a backtick into a .service file, or
# when MARKER_ERE is empty, invalid or still unmatched after the edit. Callers:
# setup-observability.sh (--healthcheck), lib/observability.sh (log and metrics
# flags), install-caddy.sh (--ws flags).
tn_node_inject_flags() {
    local file="${1:-}" marker="${2:-}" flags="${3:-}" live rc
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    [[ -n "$marker" && -n "$flags" ]] || return 3
    if _tn_launch_is_unit "$file"; then
        case "$flags" in
            *'$'*|*'%'*|*'`'*) return 3 ;;
        esac
    fi
    live="$(_tn_launch_live_lines "$file")"
    rc=0
    grep -qE -- "$marker" <<<"$live" 2>/dev/null || rc=$?
    case "$rc" in
        0) return 1 ;;
        1) ;;
        *) return 3 ;;
    esac
    _tn_launch_edit inject "$file" "" "" 0 "$flags" "$marker"
}

# tn_launch_flag_get FILE FLAG — print the value FLAG has in the node command of
# launch file FILE, outer quotes removed (an empty line for a boolean flag). The
# first occurrence wins. rc 0 found, 1 absent, 2 no live node --http line, 3 a bad
# FLAG or a command the parser cannot read, 4 FILE missing or unreadable.
tn_launch_flag_get() {
    local file="${1:-}" flag="${2:-}" out rc
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    _tn_launch_flag_ok "$flag" || return 3
    rc=0
    out="$(_tn_launch_awk get "$file" "$flag" 2>/dev/null)" || rc=$?
    case "$rc" in
        10) printf '%s\n' "$out"; return 0 ;;
        11) return 1 ;;
        12) return 2 ;;
        13) return 3 ;;
        *)  return 4 ;;
    esac
}

# tn_launch_flag_set FILE FLAG [VALUE] — make the node command of launch file FILE
# carry FLAG with VALUE (copied verbatim, quotes and all) or, with no VALUE, as a
# boolean. An existing FLAG is rewritten where it stands and any repeat removed; a
# missing one is added to the target line. rc per the family table: 1 when FLAG
# already reads VALUE exactly; 3 for an empty VALUE, one starting with - or #, one
# that is not a single shell word (a space, an unquoted ; | & < > ( ) * ? [, a line
# break or an open quote; a line on stderr says so; quote it, as in
# '"$(cat /etc/telcoin/x.yaml)"'), and, in a .service file, a VALUE with $, % or a
# backtick (systemd would expand them).
tn_launch_flag_set() {
    local file="${1:-}" flag="${2:-}" value="" hasval=0
    if [[ $# -ge 3 ]]; then
        value="$3"
        hasval=1
    fi
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    _tn_launch_flag_ok "$flag" || return 3
    if [[ "$hasval" -eq 1 ]]; then
        [[ -n "$value" ]] || return 3
        case "$value" in
            -*|'#'*) return 3 ;;
        esac
        if _tn_launch_is_unit "$file"; then
            case "$value" in
                *'$'*|*'%'*|*'`'*) return 3 ;;
            esac
        fi
    fi
    _tn_launch_edit set "$file" "$flag" "$value" "$hasval" "" ""
}

# tn_launch_flag_unset FILE FLAG — remove every occurrence of FLAG, with its value,
# from the node command of launch file FILE. A line left empty is dropped. rc per
# the family table (1 when FLAG is absent).
tn_launch_flag_unset() {
    local file="${1:-}" flag="${2:-}"
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    _tn_launch_flag_ok "$flag" || return 3
    _tn_launch_edit unset "$file" "$flag" "" 0 "" ""
}

# tn_launch_runner [FILE] — print the runner spec of the node command in launch
# file FILE (default: the file tn_node_launch_target names): "docker:<image>" when
# the command is `docker run ... <image> telcoin node ...`, else "binary:<path>"
# for `<path> node ...` (a bare name is looked up on PATH; <path> is printed with
# its symlinks resolved, the file that runs). Read from the launch file, which is
# what actually starts the node, not from .node-meta. rc 0 printed, 1 no runner
# recognised, 2 no live node --http line or no node service, 3 a command the
# parser cannot read, 4 FILE missing or unreadable, 5 the binary is refused: it,
# a link on the way to it, or a directory holding either is not root-owned or is
# writable by others (_tn_root_binary_ok), so root will not run it (a message
# says so).
tn_launch_runner() {
    local file="${1:-}" target out rc kind val image_re
    image_re='^[A-Za-z0-9][A-Za-z0-9._/:@-]*$'
    if [[ -z "$file" ]]; then
        target="$(tn_node_launch_target 2>/dev/null)" || return 2
        read -r _ _ file <<<"$target" || true
    fi
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    rc=0
    out="$(_tn_launch_awk runner "$file" 2>/dev/null)" || rc=$?
    case "$rc" in
        10) ;;
        11) return 1 ;;
        12) return 2 ;;
        13) return 3 ;;
        *)  return 4 ;;
    esac
    kind="${out%% *}"
    val="${out#* }"
    case "$kind" in
        docker)
            [[ "$val" =~ $image_re ]] || return 1
            printf 'docker:%s\n' "$val"
            ;;
        binary)
            if [[ "$val" != /* ]]; then
                val="$(command -v "$val" 2>/dev/null || true)"
            fi
            [[ "$val" == /* ]] || return 1
            case "$val" in
                *[[:space:]]*|*'$'*|*'`'*) return 1 ;;
            esac
            if ! _tn_root_binary_ok "$val"; then
                printf 'tn_launch_runner: refusing %s: the binary, a link to it or a directory holding either is not root-owned or is writable by others\n' "$val" >&2
                return 5
            fi
            # The checked file itself, symlinks resolved: that is what runs.
            printf 'binary:%s\n' "$TN_ROOT_BINARY_REAL"
            ;;
        *)
            return 1
            ;;
    esac
}

# -----------------------------------------------------------------------------
# Node binary: keytool and probes (COMMON_VERSION >= 1.6.0)
# -----------------------------------------------------------------------------
#
# SPEC is a runner spec from tn_launch_runner: docker:<image> runs `telcoin` in a
# throwaway container of that image, binary:<abs-path> runs that file. Probes ask
# the binary that actually starts the node, so a feature check follows the release
# installed rather than a version number (every release reports crate 0.1.0).

# _tn_runner_probe SPEC ARGS... — run the node binary of SPEC with ARGS for a help
# or parse probe: no data dir mounted, stdin from /dev/null. A binary runs as the
# service user (tn_as_service_user) and only when it passes _tn_root_binary_ok.
# rc is the binary's own, 126 when it cannot be run as the service user, or 127
# when SPEC is malformed, names no executable file or a binary that is refused.
_tn_runner_probe() {
    local spec="${1:-}" bin
    if [[ $# -gt 0 ]]; then
        shift
    fi
    case "$spec" in
        docker:?*)
            docker run --rm "${spec#docker:}" telcoin "$@" </dev/null
            ;;
        binary:/?*)
            bin="${spec#binary:}"
            [[ -f "$bin" && -x "$bin" ]] || return 127
            _tn_root_binary_ok "$bin" || return 127
            tn_as_service_user "$TN_ROOT_BINARY_REAL" "$@" </dev/null
            ;;
        *)
            return 127
            ;;
    esac
}

# _tn_help_lists WORD TEXT — rc 0 when clap help TEXT defines WORD on an option
# line ("  -h, --help", "      --http.addr <HTTP_ADDR>") or a subcommand line
# ("  set-rpc  Set or clear ..."). Description lines are indented deeper and never
# count, so a flag only mentioned in another flag's help is not taken as listed.
_tn_help_lists() {
    TN_HELP_WORD="$1" awk '
        { line = $0
          match(line, /^ */)
          if (RLENGTH > 6) next
          sub(/^ +/, "", line)
          if (line ~ /^-[A-Za-z0-9], /) line = substr(line, 5)
          sub(/[ ,=<].*$/, "", line)
          sub(/\[.*$/, "", line)
          sub(/\.\.\.$/, "", line)
          if (line != "" && line == ENVIRON["TN_HELP_WORD"]) { found = 1; exit } }
        END { exit(found ? 0 : 1) }
    ' <<<"$2" 2>/dev/null
}

# tn_node_has_flag SPEC FLAG — rc 0 when `node --help` of SPEC lists FLAG (say
# network-gated: testnet release history; no endpoint
# --bootstrap-peers, new in v0.15.0-adiri), 1 when it does not, 4 when the probe
# could not run (no such binary, docker failed).
tn_node_has_flag() {
    local spec="${1:-}" flag="${2:-}" out rc
    [[ -n "$flag" ]] || return 1
    rc=0
    out="$(_tn_runner_probe "$spec" node --help 2>&1)" || rc=$?
    case "$rc" in
        0) ;;
        1|2) return 1 ;;
        *) return 4 ;;
    esac
    _tn_help_lists "$flag" "$out"
}

# tn_keytool_has SPEC WORD [SUBCMD...] — rc 0 when `keytool SUBCMD... --help` of
# SPEC lists WORD, an option (--rpc-http) or a subcommand (set-rpc); 1 when it does
# not or the subcommand is unknown to this release; 4 when the probe could not run.
# A probe that exits 1 or 2 is the release's answer only when the output is clap's
# own (its help or an error, both with a "Usage:" line naming keytool); any other
# output, such as a privilege-drop wrapper or docker failing with 1, is rc 4: an
# unreadable answer is not a "no".
tn_keytool_has() {
    local spec="${1:-}" word="${2:-}" out rc
    [[ $# -ge 2 && -n "$word" ]] || return 1
    shift 2
    rc=0
    out="$(_tn_runner_probe "$spec" keytool "$@" --help 2>&1)" || rc=$?
    case "$rc" in
        0) ;;
        1|2)
            case "$out" in
                *Usage:*keytool*) return 1 ;;
            esac
            return 4
            ;;
        *) return 4 ;;
    esac
    _tn_help_lists "$word" "$out"
}

# _tn_parse_check_message — read clap's output on stdin and print its error as one
# line. The probe's ARGS are this function's arguments. For
# "invalid value '<value>' for '<arg>': <reason>" the value, which may span many
# lines and is often a whole file, becomes '…'; inside the reason every
# double-quoted string (serde quotes the input it rejects that way) becomes "…",
# and so does a backquoted word that occurs in ARGS. Other errors pass through
# as they are. Lines after the first are trimmed and joined with "; ", up to
# clap's Usage: or "For more information" footer. rc 1, no output, when there
# is no clap error line. Usage: _tn_parse_check_message ARGS... <clap-output. The
# ARGS reach awk through its environment, not an argument list, so they do not
# show in the process list.
_tn_parse_check_message() {
    (
        i=0
        for arg in "$@"; do
            i=$(( i + 1 ))
            export "TN_PC_A${i}=${arg}"
        done
        export TN_PC_N="$i"
        awk '
            function redact(s,    o, i, n, c, j, cc, inner, k, hit) {
                o = ""; n = length(s); i = 1
                while (i <= n) {
                    c = substr(s, i, 1)
                    if (c == "\"") {
                        j = i + 1
                        while (j <= n) {
                            cc = substr(s, j, 1)
                            if (cc == "\\") { j += 2; continue }
                            if (cc == "\"") break
                            j++
                        }
                        if (j > n) { o = o "\"" ELL; break }
                        o = o "\"" ELL "\""; i = j + 1; continue
                    }
                    if (c == "`") {
                        j = index(substr(s, i + 1), "`")
                        if (j) {
                            inner = substr(s, i + 1, j - 1); hit = 0
                            for (k = 1; k <= NA; k++) if (inner != "" && index(A[k], inner)) hit = 1
                            o = o "`" (hit ? ELL : inner) "`"; i += j + 1; continue
                        }
                    }
                    o = o c; i++
                }
                return o
            }
            BEGIN {
                SQ = sprintf("%c", 39); ESC = sprintf("%c", 27); ELL = "…"
                IV = "invalid value " SQ; FQ = SQ " for " SQ
                NA = ENVIRON["TN_PC_N"] + 0
                for (k = 1; k <= NA; k++) A[k] = ENVIRON["TN_PC_A" k]
            }
            { gsub(ESC "\\[[0-9;]*m", ""); all = (NR == 1) ? $0 : all "\n" $0 }
            END {
                if (substr(all, 1, 6) == "error:") p = 1
                else { p = index(all, "\nerror:"); if (p) p++ }
                if (!p) exit 1
                msg = substr(all, p)
                iv = (substr(msg, 1, 7 + length(IV)) == "error: " IV)
                if (iv) {
                    # The value is one of ARGS, so cut exactly that (the longest
                    # match, should one argument start another). When it cannot be
                    # found as given, cut up to the last quote-for-quote-dash.
                    best = 0; blen = -1
                    for (k = 1; k <= NA; k++) {
                        if (A[k] == "" || !index(msg, IV A[k] FQ)) continue
                        if (length(A[k]) > blen) { best = k; blen = length(A[k]) }
                    }
                    q = 8 + length(IV)
                    if (best) {
                        nd = IV A[best] FQ; r = index(msg, nd)
                        msg = substr(msg, 1, r - 1) IV ELL FQ substr(msg, r + length(nd))
                    } else {
                        r = 0; t = q
                        while ((k = index(substr(msg, t), FQ "-")) > 0) { r = t + k - 1; t = r + 1 }
                        if (r) msg = substr(msg, 1, q - 1) ELL substr(msg, r)
                        else msg = substr(msg, 1, q - 1) ELL SQ
                    }
                }
                m = split(msg, L, "\n"); line = ""
                for (j = 1; j <= m; j++) {
                    s = L[j]; sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s)
                    if (s ~ /^(Usage:|For more information)/) break
                    if (s != "") line = (line == "") ? s : line "; " s
                }
                if (iv) line = redact(line)
                print line
            }
        ' 2>/dev/null
    )
}

# tn_node_parse_check SPEC ARGS... — rc 0 when the node binary of SPEC accepts
# `node ARGS... --help`. clap parses every value before it prints the help, so this
# checks a value such as a --bootstrap-peers map without starting anything. rc 1
# when the arguments are rejected, with clap's error on stdout as ONE line
# (_tn_parse_check_message): the rejected value shows as '…' and input that the
# reason quotes as "…", so the message can be shown to someone who may not read
# the file the value came from. rc 4 when the probe could not run, with the reason
# on stdout. The value still goes to the node binary as an argument, which other
# local users can see in the process list while the probe runs.
tn_node_parse_check() {
    local spec="${1:-}" out rc line
    if [[ $# -gt 0 ]]; then
        shift
    fi
    rc=0
    out="$(_tn_runner_probe "$spec" node "$@" --help 2>&1)" || rc=$?
    case "$rc" in
        0)
            return 0
            ;;
        1|2)
            line="$(_tn_parse_check_message "$@" <<<"$out" || true)"
            printf '%s\n' "${line:-rejected (exit ${rc})}"
            return 1
            ;;
        *)
            printf 'could not run the node binary of %s (exit %s)\n' "$spec" "$rc"
            return 4
            ;;
    esac
}

# _tn_path_owner PATH — print "<uid> <gid>" of PATH (GNU stat, then BSD stat).
_tn_path_owner() {
    local out re='^[0-9]+ [0-9]+$'
    out="$(stat -c '%u %g' "$1" 2>/dev/null || true)"
    if [[ ! "$out" =~ $re ]]; then
        out="$(stat -f '%u %g' "$1" 2>/dev/null || true)"
    fi
    [[ "$out" =~ $re ]] || return 1
    printf '%s\n' "$out"
}

# tn_keytool SPEC DATA_DIR ARGS... — run `keytool ARGS...` of runner SPEC on node
# data dir DATA_DIR; keytool's output passes through. Every @DATADIR@ inside an
# argument becomes the data dir as keytool sees it: DATA_DIR for binary:, the mount
# point /home/nonroot for docker:.
#   * Global flags go before `keytool`: -q, so the tracing line keytool otherwise
#     prints on stdout cannot spoil a $(...) capture, unless ARGS already has it;
#     and --datadir, the data dir as keytool sees it. A --datadir X (or
#     --datadir=X) anywhere in ARGS is moved there, since keytool refuses it
#     after some subcommands.
#   * The passphrase comes from the shell variable TN_KEYTOOL_PASS, which must NOT
#     be exported (rc 4 when it is: it would be in every child's environment, so
#     set it with a plain assignment, not as a prefix of this call). A non-empty
#     value is written to keytool's standard input (printf, a builtin, so it is
#     in no argv) and keytool gets --bls-passphrase-source stdin; docker runs with
#     -i. TN_BLS_PASSPHRASE is never read and never reaches keytool. Without a
#     passphrase keytool's stdin is /dev/null, and when ARGS starts with
#     export-staking-args --bls-passphrase-source no-passphrase is added: that
#     command never reads the key yet refuses to run without a passphrase source.
#     Never for generate ..., which would then write or read the key in the clear.
#     A --bls-passphrase-source in ARGS together with TN_KEYTOOL_PASS is rc 4.
#   * keytool runs as the service user (SERVICE_USER, SERVICE_GROUP), never as
#     root: a binary through tn_as_service_user with HOME=DATA_DIR, docker with
#     --user <uid>:<gid>, HOME=/home/nonroot and DATA_DIR mounted there. keytool
#     opens its log file under $HOME/.cache, so HOME must be writable by the
#     service user (root's HOME is not). DATA_DIR must exist and be owned by the
#     service user.
# rc is keytool's own, 126 when it cannot be run as the service user, or 4 when it
# cannot be started (bad SPEC, no executable file, DATA_DIR missing or not the
# service user's, too few arguments, --datadir without a value, the passphrase
# rules above); docker's own failures come back as docker's rc (125 and up).
# _tn_feed_pass — write TN_KEYTOOL_PASS and a newline to stdout with the printf
# builtin (no argv). rc 0 even when the reader has already gone (SIGPIPE ignored),
# so under pipefail a keytool pipeline's status is keytool's own.
_tn_feed_pass() {
    ( trap '' PIPE; printf '%s\n' "$TN_KEYTOOL_PASS" ) 2>/dev/null || true  # passphrase-stdin-ok stdout is the keytool stdin pipe
}

tn_keytool() {
    local spec="${1:-}" data_dir="${2:-}" in_dir arg rest done_part first bin owner uid gid decl
    local dd_val="" has_q=0 has_src=0 has_pass=0 is_dd
    local -a args=() glob=() drun=()
    if [[ $# -lt 3 || -z "$data_dir" ]]; then
        printf 'tn_keytool: usage: tn_keytool SPEC DATA_DIR KEYTOOL-ARGS...\n' >&2
        return 4
    fi
    decl="$(declare -p TN_KEYTOOL_PASS 2>/dev/null)" || decl=""
    decl="${decl#declare -}"
    decl="${decl%% *}"
    if [[ "$decl" == *x* ]]; then
        printf 'tn_keytool: TN_KEYTOOL_PASS is exported; set it as a plain shell variable instead\n' >&2
        return 4
    fi
    shift 2
    case "$spec" in
        docker:?*) in_dir="/home/nonroot" ;;
        binary:/?*) in_dir="$data_dir" ;;
        *)
            printf 'tn_keytool: unknown runner spec: %s\n' "$spec" >&2
            return 4
            ;;
    esac
    dd_val="$in_dir"
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        is_dd=0
        case "$arg" in
            --datadir)
                if [[ $# -eq 0 ]]; then
                    printf 'tn_keytool: --datadir needs a value\n' >&2
                    return 4
                fi
                arg="$1"
                shift
                is_dd=1
                ;;
            --datadir=*)
                arg="${arg#--datadir=}"
                is_dd=1
                ;;
            -q|--quiet) has_q=1 ;;
            --bls-passphrase-source|--bls-passphrase-source=*) has_src=1 ;;
        esac
        rest="$arg"
        done_part=""
        while [[ "$rest" == *@DATADIR@* ]]; do
            done_part="${done_part}${rest%%@DATADIR@*}${in_dir}"
            rest="${rest#*@DATADIR@}"
        done
        if [[ "$is_dd" -eq 1 ]]; then
            dd_val="${done_part}${rest}"
        else
            args+=("${done_part}${rest}")
        fi
    done
    first="${args[0]:-}"
    if [[ -n "${TN_KEYTOOL_PASS:-}" ]]; then
        has_pass=1
    fi
    if [[ "$has_pass" -eq 1 && "$has_src" -eq 1 ]]; then
        printf 'tn_keytool: a --bls-passphrase-source argument cannot be combined with TN_KEYTOOL_PASS\n' >&2
        return 4
    fi
    if [[ "$has_q" -eq 0 ]]; then
        glob+=(-q)
    fi
    glob+=(--datadir "$dd_val")
    if [[ "$has_pass" -eq 1 ]]; then
        glob+=(--bls-passphrase-source stdin)
    elif [[ "$has_src" -eq 0 && "$first" == "export-staking-args" ]]; then
        glob+=(--bls-passphrase-source no-passphrase)
    fi
    if [[ ! -d "$data_dir" || -L "$data_dir" ]]; then
        printf 'tn_keytool: data dir %s does not exist\n' "$data_dir" >&2
        return 4
    fi
    owner="$(_tn_path_owner "$data_dir")" || {
        printf 'tn_keytool: cannot read the owner of %s\n' "$data_dir" >&2
        return 4
    }
    uid="$(id -u "${SERVICE_USER:-}" 2>/dev/null)" || uid=""
    gid="$(getent group "${SERVICE_GROUP:-}" 2>/dev/null | cut -d: -f3)" || gid=""
    [[ -n "$gid" ]] || gid="$(id -g "${SERVICE_USER:-}" 2>/dev/null)" || gid=""
    if [[ ! "$uid" =~ ^[0-9]+$ || "$uid" =~ ^0+$ || ! "$gid" =~ ^[0-9]+$ || "$gid" =~ ^0+$ ]]; then
        printf 'tn_keytool: service user %s:%s is unknown or root\n' "${SERVICE_USER:-}" "${SERVICE_GROUP:-}" >&2
        return 4
    fi
    if [[ "${owner%% *}" != "$uid" ]]; then
        printf 'tn_keytool: %s is not owned by the service user %s\n' "$data_dir" "${SERVICE_USER:-}" >&2
        return 4
    fi
    case "$spec" in
        binary:*)
            bin="${spec#binary:}"
            if [[ ! -f "$bin" || ! -x "$bin" ]]; then
                printf 'tn_keytool: %s is not an executable file\n' "$bin" >&2
                return 4
            fi
            if [[ "$has_pass" -eq 1 ]]; then
                _tn_feed_pass | tn_as_service_user env HOME="$data_dir" "$bin" ${glob[@]+"${glob[@]}"} keytool ${args[@]+"${args[@]}"}
            else
                tn_as_service_user env HOME="$data_dir" "$bin" ${glob[@]+"${glob[@]}"} keytool ${args[@]+"${args[@]}"} </dev/null
            fi
            ;;
        docker:*)
            drun=(run --rm)
            if [[ "$has_pass" -eq 1 ]]; then
                drun+=(-i)
            fi
            drun+=(--user "${uid}:${gid}" -e HOME=/home/nonroot -v "${data_dir}:/home/nonroot" "${spec#docker:}" telcoin)
            if [[ "$has_pass" -eq 1 ]]; then
                _tn_feed_pass | ( unset TN_BLS_PASSPHRASE; docker "${drun[@]}" ${glob[@]+"${glob[@]}"} keytool ${args[@]+"${args[@]}"} )
            else
                ( unset TN_BLS_PASSPHRASE; docker "${drun[@]}" ${glob[@]+"${glob[@]}"} keytool ${args[@]+"${args[@]}"} </dev/null )
            fi
            ;;
    esac
}

# -----------------------------------------------------------------------------
# node-info.yaml readers (COMMON_VERSION >= 1.6.0)
# -----------------------------------------------------------------------------
#
# network-gated: testnet release history; no endpoint
# keytool writes node-info.yaml beside the node keys. v0.15.0-adiri and later
# write p2p_info.workers as a list with one entry per worker; v0.14.0 and older
# write a single p2p_info.worker map. Both shapes are read, with awk only (no
# python3 or yq on a node). The readers return rc 0 with the value, 1 when the
# value is absent, null or unusable, and 4 when FILE is missing or unreadable.

# _tn_node_info_flat FILE — every scalar of a block-style YAML file as one
# "<dotted.path><TAB><value>" line, list items numbered from 0
# (p2p_info.workers.0.rpc.http). Quotes and trailing comments are removed; ~, null
# and an empty value come out empty. Any indent width works, and a list may sit at
# its key's own indent. Flow style ({...}, [...]) comes out as raw text. A byte
# order mark and CRLF line ends, which a file saved on Windows may carry, are read
# past, as tn_trusted_nodes_shape_ok reads past them. rc 3 for a tab in the
# indentation, which YAML forbids.
_tn_node_info_flat() {
    awk '
        function lead(s) { match(s, /^ */); return RLENGTH }
        function path(k,    i, p) { p = ""; for (i = 1; i <= D; i++) p = p FK[i] "."; return p k }
        function put(k, v) { printf "%s\t%s\n", path(k), v }
        # A scalar without its quotes or a trailing comment; nulls come out empty.
        function scalar(v,    q, j, n) {
            sub(/^[ \t]+/, "", v)
            q = substr(v, 1, 1); n = length(v)
            if (q == "\"") {
                for (j = 2; j <= n; j++) {
                    if (substr(v, j, 1) == "\\") { j++; continue }
                    if (substr(v, j, 1) == "\"") return substr(v, 2, j - 2)
                }
                return v
            }
            if (q == SQ) {
                for (j = 2; j <= n; j++) {
                    if (substr(v, j, 1) != SQ) continue
                    if (substr(v, j + 1, 1) == SQ) { j++; continue }
                    return substr(v, 2, j - 2)
                }
                return v
            }
            if (match(v, /[ \t]#/)) v = substr(v, 1, RSTART - 1)
            sub(/[ \t]+$/, "", v)
            if (v == "~" || v == "null" || v == "Null" || v == "NULL") v = ""
            return v
        }
        # A key with no value opens a block whose indent the next line sets.
        function opener(k, n) { D++; FK[D] = k; FP[D] = 1; FO[D] = n; FI[D] = -1; FQ[D] = 0; FC[D] = 0 }
        function frame(k, ind) { D++; FK[D] = k; FP[D] = 0; FO[D] = -1; FI[D] = ind; FQ[D] = 0; FC[D] = 0 }
        function pair(n, c,    k, v, q) {
            if (!match(c, /:([ \t]|$)/)) return
            k = substr(c, 1, RSTART - 1); v = substr(c, RSTART + 1)
            sub(/[ \t]+$/, "", k)
            q = substr(k, 1, 1)
            if ((q == "\"" || q == SQ) && length(k) >= 2 && substr(k, length(k), 1) == q) k = substr(k, 2, length(k) - 2)
            sub(/^[ \t]+/, "", v)
            if (v == "" || substr(v, 1, 1) == "#") { opener(k, n); return }
            put(k, scalar(v))
        }
        BEGIN { SQ = sprintf("%c", 39); D = 0; bom = "\357\273\277" }
        {
            s = $0
            # a byte order mark would otherwise start the first key
            if (NR == 1 && index(s, bom) == 1) s = substr(s, length(bom) + 1)
            sub(/\r$/, "", s)
            if (s ~ /^[ \t]*$/ || s ~ /^[ \t]*#/) next
            if (s ~ /^(---|\.\.\.)([ \t]|$)/) next
            if (s ~ /^ *\t/) { bad = 1; exit }
            n = lead(s); c = substr(s, n + 1)
            item = (c ~ /^-([ \t]|$)/)
            if (D > 0 && FP[D]) {
                if (n > FO[D] || (n == FO[D] && item)) { FP[D] = 0; FI[D] = n; FQ[D] = item; FC[D] = 0 }
                else { D--; put(FK[D + 1], "") }
            }
            while (D > 0 && (FI[D] > n || (FI[D] == n && FQ[D] && !item))) D--
            if (!item) { pair(n, c); next }
            if (!(D > 0 && FQ[D] && FI[D] == n)) next
            idx = FC[D]++
            r = substr(c, 2); col = n + 1
            while (r ~ /^[ \t]/) { r = substr(r, 2); col++ }
            if (r == "" || substr(r, 1, 1) == "#") { opener(idx, n); next }
            q = substr(r, 1, 1)
            if (q != "\"" && q != SQ && match(r, /:([ \t]|$)/)) { frame(idx, col); pair(col, r); next }
            put(idx, scalar(r))
        }
        END {
            if (bad) exit 3
            if (D > 0 && FP[D]) { D--; put(FK[D + 1], "") }
        }
    ' "$1" 2>/dev/null
}

# _tn_ni_pick FLAT PATH — print the value at PATH in FLAT; rc 1 when PATH is absent.
_tn_ni_pick() {
    TN_NI_PATH="$2" awk -F '\t' '
        $1 == ENVIRON["TN_NI_PATH"] { sub(/^[^\t]*\t/, ""); print; found = 1; exit }
        END { exit(found ? 0 : 1) }
    ' <<<"$1" 2>/dev/null
}

# _tn_multiaddr_udp_port MULTIADDR — print the UDP port of a multiaddr such as
# /ip4/203.0.113.7/udp/49590/quic-v1/p2p/12D3...; rc 1 when it has none.
_tn_multiaddr_udp_port() {
    local re='/udp/([0-9]{1,5})(/|$)' port
    [[ "${1:-}" =~ $re ]] || return 1
    port=$(( 10#${BASH_REMATCH[1]} ))
    (( port >= 1 && port <= 65535 )) || return 1
    printf '%s\n' "$port"
}

# tn_node_info_field FILE KEY — print one field of node-info.yaml. KEY is name,
# bls_public_key, execution_address, proof_of_possession, primary_address (the
# primary network_address multiaddr as written) or primary_port (its UDP port).
# An unknown KEY is rc 1.
tn_node_info_field() {
    local file="${1:-}" key="${2:-}" flat path v rc
    case "$key" in
        name|bls_public_key|execution_address|proof_of_possession) path="$key" ;;
        primary_address|primary_port) path="p2p_info.primary.network_address" ;;
        *) return 1 ;;
    esac
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    rc=0
    flat="$(_tn_node_info_flat "$file")" || rc=$?
    [[ "$rc" -eq 0 ]] || return 1
    v="$(_tn_ni_pick "$flat" "$path")" || return 1
    [[ -n "$v" ]] || return 1
    if [[ "$key" == "primary_port" ]]; then
        v="$(_tn_multiaddr_udp_port "$v")" || return 1
    fi
    printf '%s\n' "$v"
}

# tn_rpc_default_host KEY — print the default advertised RPC name for the base58
# BLS public KEY (the bls_public_key of node-info.yaml): v, then the first five
# characters of KEY lowercased, then .telcoin.network, so a key starting pDmpE
# gives vpdmpe.telcoin.network. rc 1, with nothing printed, when KEY is not 131
# characters long or 132 starting with 2, or holds a character outside the
# base58 alphabet.
tn_rpc_default_host() {
    local k="${1:-}" label
    case "${#k}" in
        131) ;;
        132) [[ "$k" == 2* ]] || return 1 ;;
        *) return 1 ;;
    esac
    # The alphabet is spelled out: a bracket range such as a-z follows the
    # locale's collation and can match letters outside ASCII.
    case "$k" in
        *[!123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz]*) return 1 ;;
    esac
    label="$(printf '%s' "${k:0:5}" | LC_ALL=C tr '[:upper:]' '[:lower:]')" || return 1
    printf 'v%s.telcoin.network\n' "$label"
}

# tn_node_info_worker_ports FILE — print the UDP port of each worker in
# node-info.yaml, one per line in worker order (p2p_info.workers), or the single
# port of a legacy p2p_info.worker map. rc 1, with nothing printed, when there is
# no worker or any worker address has no UDP port.
tn_node_info_worker_ports() {
    local file="${1:-}" flat rc count i v port out
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    rc=0
    flat="$(_tn_node_info_flat "$file")" || rc=$?
    [[ "$rc" -eq 0 ]] || return 1
    count="$(awk -F '\t' '
        index($1, "p2p_info.workers.") == 1 {
            s = substr($1, 18); sub(/\..*$/, "", s)
            if (s ~ /^[0-9]+$/ && s + 1 > m) m = s + 1
        }
        END { print m + 0 }
    ' <<<"$flat" 2>/dev/null || true)"
    [[ "$count" =~ ^[0-9]+$ ]] || count=0
    out=""
    if (( count > 0 )); then
        i=0
        while (( i < count )); do
            v="$(_tn_ni_pick "$flat" "p2p_info.workers.${i}.network_address")" || return 1
            port="$(_tn_multiaddr_udp_port "$v")" || return 1
            out="${out}${port}"$'\n'
            i=$(( i + 1 ))
        done
    else
        v="$(_tn_ni_pick "$flat" "p2p_info.worker.network_address")" || return 1
        port="$(_tn_multiaddr_udp_port "$v")" || return 1
        out="${port}"$'\n'
    fi
    printf '%s' "$out"
}

# tn_node_info_rpc FILE [IDX] — print "<http|none> <ws|none>", the JSON-RPC endpoints
# worker IDX (default 0) advertises in node-info.yaml (keytool set-rpc edits worker
# 0). A legacy p2p_info.worker map is worker 0. rc 1 when there is no such worker
# or its rpc is not a block map (flow style is not read).
tn_node_info_rpc() {
    local file="${1:-}" idx="${2:-0}" flat rc base v http ws
    [[ "$idx" =~ ^[0-9]+$ ]] || return 1
    idx=$(( 10#$idx ))
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 4
    rc=0
    flat="$(_tn_node_info_flat "$file")" || rc=$?
    [[ "$rc" -eq 0 ]] || return 1
    case "$flat" in
        *"p2p_info.workers."*)
            base="p2p_info.workers.${idx}"
            ;;
        *)
            [[ "$idx" -eq 0 ]] || return 1
            base="p2p_info.worker"
            ;;
    esac
    case "$flat" in
        *"${base}."*) ;;
        *) return 1 ;;
    esac
    if v="$(_tn_ni_pick "$flat" "${base}.rpc")" && [[ -n "$v" ]]; then
        return 1
    fi
    http="$(_tn_ni_pick "$flat" "${base}.rpc.http" || true)"
    ws="$(_tn_ni_pick "$flat" "${base}.rpc.ws" || true)"
    printf '%s %s\n' "${http:-none}" "${ws:-none}"
}

# tn_node_has_observer_flag <file> — rc 0 when a NON-comment line of <file> carries
# the `--observer` flag as a whole token: bounded by line start or whitespace on the
# left and by whitespace, end of line or a trailing line-continuation backslash on
# the right (so --observer-foo / --observer=x never match). Lines whose first
# non-blank character is `#` are comments and are ignored. rc 1 otherwise, or when
# <file> is missing or unreadable. No output.
tn_node_has_observer_flag() {
    local file="${1:-}"
    [[ -n "$file" && -f "$file" && -r "$file" ]] || return 1
    awk '
        /^[[:space:]]*#/ { next }
        /(^|[[:space:]])--observer([[:space:]]|\\?$)/ { found = 1; exit }
        END { exit(found ? 0 : 1) }
    ' "$file" 2>/dev/null
}

# tn_node_strip_observer_flag <file> — idempotently remove the `--observer` flag
# from a node launch file (start wrapper or legacy docker unit). Releases after
# network-gated: testnet release history of --observer; no endpoint
# v0.15.0-adiri reject the flag outright, so an old wrapper must lose it before the
# node is restarted on a new binary or image.
#   * flag absent (per tn_node_has_observer_flag): rc 0, file untouched;
#   * a line holding only the flag (plus optional `\`) is deleted. When that line
#     ended the command (no `\`), the trailing `\` is dropped from the line before
#     it so the continuation does not swallow the next command;
#   * on any other non-comment line the token and one adjacent run of whitespace
#     are removed; comment lines are never touched; --instance is never touched.
# The edit is staged in a temp file and only written back (_tn_launch_write: root
# owner, group and mode kept) when the temp copy is non-empty, no longer has the flag, and has
# the same number of whole-word --http lines. On any failed check the file is left
# as it was and rc is 1. The caller owns the backup, daemon-reload (docker unit)
# and restart, as with tn_node_inject_flags.
tn_node_strip_observer_flag() {
    local file="${1:-}" tmp http_before http_after http_re
    http_re='(^|[[:space:]])--http([[:space:]]|\\?$)'
    tn_node_has_observer_flag "$file" || return 0
    [[ -w "$file" ]] || return 1
    tmp="$(mktemp 2>/dev/null || true)"
    [[ -n "$tmp" && -f "$tmp" ]] || return 1
    if ! awk '
        function flush() { if (have) print prev; have = 0 }
        /^[[:space:]]*#/ { flush(); prev = $0; have = 1; prev_comment = 1; next }
        /^[[:space:]]*--observer[[:space:]]*(\\[[:space:]]*)?$/ {
            if ($0 !~ /\\[[:space:]]*$/ && have && !prev_comment) sub(/[[:space:]]*\\[[:space:]]*$/, "", prev)
            next
        }
        {
            line = $0
            while (match(line, /(^|[[:space:]])--observer([[:space:]]|\\?$)/)) {
                tstart = RSTART
                if (substr(line, RSTART, 1) != "-") tstart = RSTART + 1
                before = substr(line, 1, tstart - 1)
                after = substr(line, tstart + 10)
                if (before ~ /[^[:space:]]/) sub(/[[:space:]]+$/, "", before)
                else sub(/^[[:space:]]+/, "", after)
                line = before after
            }
            flush(); prev = line; have = 1; prev_comment = 0
        }
        END { flush() }
    ' "$file" > "$tmp" 2>/dev/null; then
        rm -f "$tmp"; return 1
    fi
    http_before="$(grep -cE -- "$http_re" "$file" 2>/dev/null || true)"
    http_after="$(grep -cE -- "$http_re" "$tmp" 2>/dev/null || true)"
    if [[ -s "$tmp" ]] && ! tn_node_has_observer_flag "$tmp" \
        && [[ -n "$http_before" && "$http_before" == "$http_after" ]]; then
        if _tn_launch_write "$file" "$tmp"; then
            rm -f "$tmp"; return 0
        fi
    fi
    rm -f "$tmp"; return 1
}

# tn_target_drops_observer <text...> — rc 0 when the release named by <text> no
# longer needs `--observer` in the launch line, so stripping it is safe. <text> is
# any tag / image / version string (all args joined with spaces), e.g.
# network-gated: example targets in the testnet form; no endpoint
# `v0.15.0-adiri`, `us-docker.pkg.dev/...:v0.14.0-adiri` or `main telcoin-network
# network-gated: testnet release history of --observer; no endpoint
# 0.16.0`. The FIRST x.y.z in it is compared against 0.15.0: v0.15.0-adiri still
# accepts `--observer` as a hidden no-op and the first release after it,
# network-gated: testnet release history of --observer; no endpoint
# v0.16.0-adiri, rejects it when it parses its arguments (`unexpected argument
# '--observer'`), so stripping from 0.15.0 upward is always safe. With no x.y.z
# at all (branch name, bare SHA, digest) the target is assumed to be the newest
# code and rc is 0.
tn_target_drops_observer() {
    local text found ver_re
    ver_re='([0-9]+\.[0-9]+\.[0-9]+)'
    text="$*"
    found=""
    if [[ "$text" =~ $ver_re ]]; then
        found="${BASH_REMATCH[1]}"
    fi
    [[ -n "$found" ]] || return 0
    version_gte "$found" "0.15.0"
}

# -----------------------------------------------------------------------------
# In-setup opt-in flow ("ask early, act late")
# -----------------------------------------------------------------------------

# prompt_testnet_addons — interactive opt-in prompts shown right after network
# selection (testnet only). Sets ENABLE_* / REGION globals so step_create_service
# can bake the right node-launch flags on the first pass. The side-effect installs
# happen later in step_testnet_addons. No-op in JSON/non-interactive mode.
prompt_testnet_addons() {
    is_testnet || return 0
    [[ "${TN_ASSUME_YES:-false}" == "true" ]] && return 0   # JSON/UI: leave defaults

    print_header "Testnet add-ons (optional)"
    print_info "These let the Telcoin Association help run the testnet. Every one is OFF"
    print_info "by default and purely additive — opting out changes nothing about your node."
    print_info "Full trust model: docs/testnet-addons.md"

    echo ""
    print_step "Health monitoring"
    print_info "Exposes a TCP health endpoint (port ${TN_KUMA_PORT:-43174}) probed by the"
    # network-gated: monitor address in the testnet add-on prompt (prompt_testnet_addons returns unless is_testnet)
    print_info "Association uptime monitor (${TN_KUMA_SRC:-104.155.184.201/32}) so we can alert you if your node drops."
    print_info "You can also allow your own monitoring hosts later: firewall-setup.sh -> Manage node ports."
    if ! ufw_installed || ! ufw_active; then
        # The health server listens on every interface; without an active firewall the
        # port would be open to the internet, so the option is not offered.
        print_warn "Not offered: ufw is not active, so the health port would be reachable from the internet."
        print_info "Run firewall-setup.sh first, then setup-observability.sh to enable health monitoring."
    elif confirm "Enable the health-monitor endpoint?"; then
        ENABLE_HEALTHCHECK_MONITOR="true"
    fi

    echo ""
    print_step "Centralized logging"
    print_info "Ships your node's logs to the Association's Loki so we can help you debug."
    print_info "Needs the hub's ingest token from the Association (you'll paste it, hidden, at the end of setup)."
    if confirm "Enable log shipping?"; then
        ENABLE_OBSERVABILITY="true"
    fi

    echo ""
    print_step "Metrics shipping"
    print_info "Ships your node's Prometheus metrics to the Association's central Prometheus"
    print_info "(block height, peer counts, resource use) — powers the shared node dashboards."
    print_info "Independent of logging, but reuses the SAME ingest token (one token covers both)."
    if confirm "Enable metrics shipping?"; then
        ENABLE_METRICS="true"
    fi

    # Region is a shared identity label for both telemetry pipelines — ask once if either on.
    if [[ "${ENABLE_OBSERVABILITY:-false}" == "true" || "${ENABLE_METRICS:-false}" == "true" ]]; then
        local input
        read -r -p "  Region label for your node (e.g. us-east, eu-west) [${REGION:-unknown}]: " input
        REGION="${input:-${REGION:-unknown}}"
    fi

    echo ""
    print_step "VPN admin SSH"
    print_info "Lets the Association SSH into your node over a private WireGuard overlay"
    print_info "(e.g. to help recover a stuck node) via a sudo-capable 'tnadmin' user."
    print_info "Reversible, and needs a core-team-assigned overlay IP — so it's completed"
    print_info "in a separate step (setup-vpn.sh) after this setup finishes."
    if confirm "Opt into VPN admin SSH (finish later via setup-vpn.sh)?"; then
        ENABLE_VPN="pending"
    fi
}

# step_testnet_addons — performs the side-effect installs for whatever was opted into
# in prompt_testnet_addons (ufw health rule, Alloy log shipper) and prints next-step
# guidance. Runs AFTER step_create_service (so launch flags are already baked) and
# before step_final_summary. No-op in JSON mode and on non-testnet.
step_testnet_addons() {
    json_mode 2>/dev/null && return 0
    is_testnet || return 0
    [[ "${ENABLE_HEALTHCHECK_MONITOR:-false}" == "true" || \
       "${ENABLE_OBSERVABILITY:-false}" == "true" || \
       "${ENABLE_METRICS:-false}" == "true" || \
       "${ENABLE_VPN:-false}" != "false" ]] || return 0

    print_header "Testnet add-ons — applying"

    if [[ "${ENABLE_HEALTHCHECK_MONITOR:-false}" == "true" ]]; then
        print_step "Health monitor"
        if ufw_installed && ufw_active; then
            if apply_kuma_rule; then
                print_ok "ufw: ${TN_KUMA_SRC} -> ${TN_KUMA_PORT}/tcp (Association monitor only)"
            else
                print_warn "Could not add the ufw rule; open it via firewall-setup.sh."
            fi
        elif ufw_installed; then
            # ufw installed but INACTIVE: --healthcheck binds ${TN_KUMA_PORT} on all
            # interfaces, so with no active firewall the port is reachable from the internet.
            apply_kuma_rule >/dev/null 2>&1 || true   # stage the restricted rule for when ufw is enabled
            print_warn "ufw is INACTIVE — once the node restarts, health port ${TN_KUMA_PORT} is reachable from the INTERNET."
            print_warn "Enable the firewall: run firewall-setup.sh (a source-restricted rule is already staged)."
        else
            print_warn "ufw is NOT installed — health port ${TN_KUMA_PORT} will be exposed to the internet once the node restarts."
            print_warn "Install ufw + run firewall-setup.sh, or otherwise block ${TN_KUMA_PORT}/tcp."
        fi
        print_info "Verify once the node is up: curl -s http://127.0.0.1:${TN_KUMA_PORT}  (expect OK)"
    fi

    if [[ "${ENABLE_OBSERVABILITY:-false}" == "true" || "${ENABLE_METRICS:-false}" == "true" ]]; then
        local what="logs + metrics"
        [[ "${ENABLE_METRICS:-false}" != "true" ]] && what="logs"
        [[ "${ENABLE_OBSERVABILITY:-false}" != "true" ]] && what="metrics"
        print_step "Centralized telemetry — ${what} (Alloy)"
        if declare -F obs_enable >/dev/null 2>&1; then
            local token=""
            print_info "Paste the obs ingest token from the Association (hidden input; leave blank to skip)."
            print_info "One token covers both logs and metrics."
            read -r -s -p "  Obs ingest token: " token; echo ""
            if [[ -n "$token" ]]; then
                if obs_enable "$token"; then
                    print_ok "Alloy telemetry shipper started (${what})."
                else
                    print_warn "Alloy setup did not complete; re-run setup-observability.sh."
                fi
            else
                print_warn "No token entered — telemetry not started. Run setup-observability.sh when you have one."
            fi
        else
            print_warn "lib/observability.sh missing — update scripts, then run setup-observability.sh."
        fi
    fi

    if [[ "${ENABLE_VPN:-false}" == "pending" ]]; then
        print_step "VPN admin SSH"
        print_info "Recorded as PENDING. To finish: ask the Telcoin Association for an overlay"
        print_info "IP, then run:  sudo bash setup-vpn.sh"
    fi

    echo ""
}

# -----------------------------------------------------------------------------
# Worker gateway add-on: shared helpers
# -----------------------------------------------------------------------------
# lib/gateway.sh installs and runs the gateway. These helpers live here so the
# scripts that only look at it (firewall-setup.sh, edit-config.sh, check-node.sh,
# remove-node.sh) work without that file. The TN_GATEWAY_* constants are with the
# other add-on constants above.

# tn_gateway_meta_path — print the gateway's meta file,
# ${TN_ROOT_PREFIX:-}${TN_GATEWAY_META}, whether it exists or not. rc 0.
tn_gateway_meta_path() {
    printf '%s\n' "${TN_ROOT_PREFIX:-}${TN_GATEWAY_META}"
}

# tn_gateway_installed — rc 0 when the gateway's meta file (tn_gateway_meta_path)
# is a regular file, else 1. Prints nothing.
tn_gateway_installed() {
    [[ -f "$(tn_gateway_meta_path)" ]]
}

# tn_gateway_meta_get <key> [default] — strict read of the gateway's meta file,
# with the contract of addon_meta_get: prints the value, or DEFAULT (may be
# empty) when the key or the file is absent; rc 0. A key written on more than one
# line has no single value: prints nothing, says so on stderr and returns 2, so
# the caller stops instead of acting on a default.
# Use as: v="$(tn_gateway_meta_get KEY dflt)" || exit 1
tn_gateway_meta_get() {
    local key="${1:-}" dflt="${2:-}" file v rc
    file="$(tn_gateway_meta_path)"
    rc=0
    v="$(meta_get "$key" "$file" 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 2 ]]; then
        print_error "${key} is set more than once in ${file}; remove the extra lines and run this again." >&2
        return 2
    fi
    if [[ "$rc" -ne 0 ]]; then
        v="$dflt"
    fi
    printf '%s\n' "$v"
}

# tn_gateway_from_list — print the gateway hosts a validator admits to its RPC
# and health ports: .node-meta GATEWAY_ALLOW_FROM, the comma list
# firewall-setup.sh --gateway-from stored, or nothing when the key is absent;
# rc 0. rc 1 (nothing printed) when no node is installed. rc 2 (nothing printed,
# a message on stderr) when the key is on more than one line: the set is then
# unknown and callers must not apply or rewrite it.
tn_gateway_from_list() {
    local meta v rc
    meta="$(node_meta_path)" || return 1
    rc=0
    v="$(meta_get GATEWAY_ALLOW_FROM "$meta" 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 2 ]]; then
        print_warn "GATEWAY_ALLOW_FROM is set more than once in ${meta}; no gateway source is applied until the extra lines are removed." >&2
        return 2
    fi
    [[ -n "$v" ]] && printf '%s\n' "$v"
    return 0
}

# tn_gateway_src_canon <src> — print a firewall source the way ufw stores it: an
# IPv4 host without /32, an IPv4 CIDR by its network address (10.0.0.5/24 is
# 10.0.0.0/24); anything else as given. rc 0. Two spellings name the same ufw
# rule exactly when their canonical forms are equal.
tn_gateway_src_canon() {
    local s="${1%/32}" a b c d mask n
    if [[ "$s" == */* ]] && validate_cidr "$s"; then
        IFS=. read -r a b c d <<<"${s%/*}"
        mask=$((10#${s#*/}))
        n=$(( ((10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d) & ((0xFFFFFFFF << (32 - mask)) & 0xFFFFFFFF) ))
        s="$((n >> 24 & 255)).$((n >> 16 & 255)).$((n >> 8 & 255)).$((n & 255))/${mask}"
    fi
    printf '%s\n' "$s"
}

# tn_gateway_from_rules_ok <list> <rpc-port> <health-port> — rc 0 when ufw is
# active and, for every source in LIST (comma-separated IPv4 hosts or CIDRs, as
# GATEWAY_ALLOW_FROM holds them; empty entries are skipped), `ufw status` shows
# both `allow from <src> to any port <rpc-port> proto tcp` and the same rule for
# <health-port>. A source matches as written, without a /32 (ufw shows a host
# that way) and, for a CIDR, by its network address (ufw stores it that way). A
# rule from Anywhere does not count. Else rc 1 with TN_GATEWAY_FROM_MISSING set
# to "<src> <port>" (the first rule not found) or to "ufw-inactive"; it is empty
# after rc 0. Prints nothing. Call it directly, not in $(...), to read
# TN_GATEWAY_FROM_MISSING.
# shellcheck disable=SC2034 # TN_GATEWAY_FROM_MISSING is the caller's to read
tn_gateway_from_rules_ok() {
    local list="${1:-}" rpc="${2:-}" health="${3:-}" out rest src want net port hit
    local to act from more
    TN_GATEWAY_FROM_MISSING=""
    if ! ufw_active; then
        TN_GATEWAY_FROM_MISSING="ufw-inactive"
        return 1
    fi
    out="$(ufw status 2>/dev/null)" || out=""
    rest="${list},"
    while [[ -n "$rest" ]]; do
        src="${rest%%,*}"
        rest="${rest#*,}"
        src="${src//[[:space:]]/}"
        [[ -n "$src" ]] || continue
        want="${src%/32}"
        net="$(tn_gateway_src_canon "$want")"
        for port in "$rpc" "$health"; do
            hit=1
            while read -r to act from more; do
                if [[ "$from" == "IN" ]]; then
                    from="${more%%[[:space:]]*}"
                fi
                [[ "$to" == "${port}/tcp" && "$act" == "ALLOW" ]] || continue
                if [[ "${from%/32}" == "$want" || "${from%/32}" == "$net" ]]; then
                    hit=0
                    break
                fi
            done <<<"$out"
            if [[ "$hit" -ne 0 ]]; then
                TN_GATEWAY_FROM_MISSING="${src} ${port}"
                return 1
            fi
        done
    done
    return 0
}

# tn_gateway_ports_private <rpc-port> <health-port> — the other half of the bind
# guard: tn_gateway_from_rules_ok checks that the gateways get in, this checks
# that nobody else does. rc 0 when `ufw status verbose` shows ufw active, a
# default policy of deny or reject for incoming traffic, and no ALLOW or LIMIT
# rule (incoming, v4 or v6) from Anywhere that covers either port: the port
# itself with /tcp or no protocol, a list or range holding it, or every port (a
# rule to Anywhere, or to an address with no port). A rule from a named source
# (the gateways, the monitor's addresses) is fine; an application-profile rule is
# not read. Else rc 1 with TN_GATEWAY_OPEN_FOUND set to "ufw-inactive",
# "policy-<word>" (the policy ufw shows; "policy-unknown" when it shows none) or
# "Anywhere <port>" (the first port a rule opens to every address); it is empty
# after rc 0. Prints nothing. Call it directly, not in $(...), to read
# TN_GATEWAY_OPEN_FOUND.
# shellcheck disable=SC2034 # TN_GATEWAY_OPEN_FOUND is the caller's to read
tn_gateway_ports_private() {
    local rpc="${1:-}" health="${2:-}" out line re pol i n to act port
    local -a w
    TN_GATEWAY_OPEN_FOUND=""
    out="$(ufw status verbose 2>/dev/null)" || out=""
    if ! grep -q "Status: active" <<<"$out"; then
        TN_GATEWAY_OPEN_FOUND="ufw-inactive"
        return 1
    fi
    re='Default: ([a-z]+) \(incoming\)'
    pol=unknown
    if [[ "$out" =~ $re ]]; then
        pol="${BASH_REMATCH[1]}"
    fi
    if [[ "$pol" != "deny" && "$pol" != "reject" ]]; then
        TN_GATEWAY_OPEN_FOUND="policy-${pol}"
        return 1
    fi
    while IFS= read -r line; do
        line="${line// (v6)/}"
        line="${line%%#*}"
        [[ -n "${line//[[:space:]]/}" ]] || continue
        read -r -a w <<<"$line"
        n=${#w[@]}
        # The To column ends at the action; keep its last word (the port spec),
        # skipping an "on <interface>".
        to=""
        i=0
        while (( i < n )); do
            case "${w[i]}" in
                ALLOW|DENY|REJECT|LIMIT) break ;;
                on) i=$((i + 2)); continue ;;
            esac
            to="${w[i]}"
            i=$((i + 1))
        done
        (( i < n )) || continue
        act="${w[i]}"
        i=$((i + 1))
        [[ "$act" == "ALLOW" || "$act" == "LIMIT" ]] || continue
        case "${w[i]:-}" in
            IN) i=$((i + 1)) ;;
            OUT|FWD) continue ;;
        esac
        case "${w[i]:-}" in
            Anywhere|0.0.0.0/0|::/0) ;;
            *) continue ;;
        esac
        for port in "$rpc" "$health"; do
            if _tn_gateway_spec_has_port "$to" "$port"; then
                TN_GATEWAY_OPEN_FOUND="Anywhere ${port}"
                return 1
            fi
        done
    done <<<"$out"
    return 0
}

# _tn_gateway_spec_has_port <to> <port> — rc 0 when a ufw To column word covers
# TCP <port>: Anywhere; <port>, <list> or <lo>:<hi> with /tcp or no protocol; an
# IPv4 or IPv6 address (every port). rc 1 for /udp and anything else.
_tn_gateway_spec_has_port() {
    local spec="${1:-}" port="${2:-}" rest item lo hi re
    [[ "$port" =~ ^[0-9]+$ ]] || return 1
    case "$spec" in
        Anywhere) return 0 ;;
        */udp) return 1 ;;
    esac
    spec="${spec%/tcp}"
    re='^[0-9]+([,:][0-9]+)*$'
    if ! [[ "$spec" =~ $re ]]; then
        re='^[0-9A-Fa-f.:]*[.:][0-9A-Fa-f.:]*(/[0-9]+)?$'
        [[ "$spec" =~ $re ]]
        return
    fi
    rest="${spec},"
    while [[ -n "$rest" ]]; do
        item="${rest%%,*}"
        rest="${rest#*,}"
        lo="${item%%:*}"
        hi="${item##*:}"
        if (( 10#$lo <= 10#$port && 10#$port <= 10#$hi )); then
            return 0
        fi
    done
    return 1
}

# tn_node_health_bind — print the address the node's health endpoint binds, from
# the --healthcheck value in its launch file (tn_node_launch_target +
# tn_launch_flag_get): a <host>:<port> value as it is, a bare port as
# 127.0.0.1:<port> (the node then binds loopback only). rc 0 printed; 1 the node
# command has no --healthcheck flag; 2 no launch file was found, or its node
# command or the flag's value cannot be read. Nothing is printed on rc 1 or 2;
# tn_node_launch_target explains its refusals on stderr.
tn_node_health_bind() {
    local target file v rc
    target="$(tn_node_launch_target)" || return 2
    file="${target#* }"
    file="${file#* }"
    rc=0
    v="$(tn_launch_flag_get "$file" --healthcheck)" || rc=$?
    case "$rc" in
        0) ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
    [[ -n "$v" ]] || return 2
    case "$v" in
        *[!0-9]*) ;;
        *) v="127.0.0.1:${v}" ;;
    esac
    printf '%s\n' "$v"
}

# Optional add-on libraries (function defs only; safe to source under set -e).
# Sourced at the END so the helpers above are already defined. Guarded for older
# checkouts that predate these files. MUST use if/fi (not `[[ ]] && source`): a
# trailing && that evaluates false would make `source lib/common.sh` itself return
# non-zero, which under the inherited `set -e` aborts every caller right here.
if [[ -f "${__COMMON_DIR}/observability.sh" ]]; then
    source "${__COMMON_DIR}/observability.sh"
fi
if [[ -f "${__COMMON_DIR}/alerts.sh" ]]; then
    source "${__COMMON_DIR}/alerts.sh"
fi
if [[ -f "${__COMMON_DIR}/gateway.sh" ]]; then
    source "${__COMMON_DIR}/gateway.sh"
fi
: # ensure common.sh always sources with status 0
