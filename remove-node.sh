#!/usr/bin/env bash
# =============================================================================
# remove-node.sh -- Telcoin Network Node Removal
#
# Safely removes a Telcoin Network node installation from this server.
# Detects the install method (binary/source or Docker) and cleans up
# all associated files, services, containers and users.
#
# USAGE:
#   sudo bash remove-node.sh
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/common.sh"
# The library must be the one shipped with this script (a partial update leaves
# an older one, which lacks helpers this script calls): COMMON_VERSION 2.0.0 or
# newer, then the helpers this script calls. Refuse up front with one message.
if ! version_gte "${COMMON_VERSION:-0}" 2.0.0 || ! declare -F tn_require_fns >/dev/null 2>&1 \
    || ! tn_require_fns tn_acquire_update_lock tn_testnet_addons_present tn_start_script_path \
        tn_as_service_user >/dev/null; then
    _tn_old="lib/common.sh ${COMMON_VERSION:-unknown} is older than this remove-node.sh: run update-scripts.sh and try again."
    case " $* " in
        *" --json "*) printf '{"event":"error","msg":"%s"}\n{"event":"done","ok":false,"msg":"%s"}\n' "$_tn_old" "$_tn_old" ;;
        *) printf '[ERROR] %s\n' "$_tn_old" >&2 ;;
    esac
    exit 1
fi
unset _tn_old

readonly SCRIPT_VERSION="2.3.0"

# Root prepended to the systemd unit directory and to the host files removed
# beside the node (unit backups and drop-ins, start scripts, node.env, backups,
# logrotate and journald files). It is the same root the
# resolvers in lib/fallback.sh probe: empty in production, a fixture tree in
# tools/tests/remove_test.sh. The older shared paths (/opt/telcoin,
# /opt/telcoin-source, /var/log/telcoin) are prefixed only in remove_leftovers;
# remove_shared_components and the scan use them as they are.
TN_RM_ROOT="${TN_ROOT_PREFIX:-}"

# RM_JSON -- true in a --json run (run_json_mode), so rm_baseline_say sends events.
RM_JSON=false

# rm_take_lock -- take the update lock (tn_acquire_update_lock) right before the
# first change, once per run, so no update or other node operation runs while
# this removal changes the host. The EXIT trap the library sets when it takes
# the lock releases it. Under a fixture root (TN_RM_ROOT) the lock file lives in
# that root too, as every other path here does. rc 0 held; 1 another run holds
# it (said on stderr).
rm_take_lock() {
    [[ -z "${TN_UPDATE_LOCK_KIND:-}" ]] || return 0
    if [[ -n "$TN_RM_ROOT" && -z "${TN_UPDATE_LOCK_FILE:-}" ]]; then
        TN_UPDATE_LOCK_FILE="${TN_RM_ROOT}/run/telcoin/update.lock"
    fi
    if ! tn_acquire_update_lock >/dev/null 2>&1; then
        print_error "Another node operation holds the update lock${TN_UPDATE_LOCK_HOLDER:+ (PID ${TN_UPDATE_LOCK_HOLDER})}; run this again when it has finished. Nothing was removed."
        return 1
    fi
    return 0
}

# =============================================================================
# HELPERS
# =============================================================================

# Echo the config dir for a discovered unit. The resolvers (fallback.sh) already
# pick /etc/telcoin for the unified install and /etc/telcoin/<role> for a legacy
# install -- this thin wrapper just keeps the call sites readable. The unit name
# is accepted for symmetry with the rest of the per-unit teardown; the resolver
# keys off the on-disk .node-meta layout (there is one node per VM).
config_dir_for_unit() {
    tn_resolve_config_dir
}

# rm_meta_get KEY META -- print KEY's value from the .node-meta file META (nothing
# when KEY is absent; rc 0 either way). A key set more than once has no single
# value: print an error naming KEY and return 2, so the caller stops instead of
# guessing which account or directory to delete.
rm_meta_get() {
    local v rc=0
    v="$(meta_get "$1" "$2" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        print_error "${1} is set more than once in ${2}; keep one line and run this again. This node is not removed."
        return 2
    fi
    printf '%s\n' "$v"
}

# Resolve a node's data dir from its .node-meta (DATA_DIR=), falling back to the
# resolver's path (/var/lib/telcoin for the unified install, /var/lib/telcoin/<role>
# for a legacy install). Mirrors check-node.sh so all scripts agree on the path.
# Echoes a path and returns 0, except when DATA_DIR is set more than once in
# .node-meta: then it prints the error, echoes nothing and returns 2, and the
# caller removes nothing.
detect_data_dir() {
    local meta dd
    meta="$(tn_resolve_config_dir)/.node-meta"
    if [[ -f "$meta" ]]; then
        dd="$(rm_meta_get DATA_DIR "$meta")" || return 2
        if [[ -n "$dd" ]] && [[ -d "$dd" ]]; then
            printf '%s\n' "$dd"
            return 0
        fi
    fi
    tn_resolve_data_dir
}

# Stop a unit and wait for it to actually finish exiting before returning.
# systemctl stop normally blocks until the unit reaches inactive, but on some
# configurations (Type=simple with no ExecStop, or container teardown) the
# process can outlive the systemctl call by a few seconds. Poll explicitly
# so the caller can safely delete the chain DB without racing the process.
wait_for_service_stopped() {
    local unit="$1"
    local timeout="${2:-30}"
    local waited=0
    systemctl stop "$unit" 2>/dev/null || true
    while systemctl is-active --quiet "$unit" 2>/dev/null; do
        if (( waited >= timeout )); then
            print_warn "${unit} did not stop within ${timeout}s -- forcing kill"
            systemctl kill -s SIGKILL "$unit" 2>/dev/null || true
            sleep 2
            return
        fi
        sleep 1
        (( ++waited ))
    done
}

# Echo every installed node unit file EXCEPT the one named by $1 (its base name).
# The candidate base names come from tn_all_node_services (telcoin + legacy), so
# a teardown of one node can check whether any sibling unit still present here
# references a shared image/user before removing it. One line per unit file.
other_node_unit_files() {
    local self="$1" name unit
    while IFS= read -r name; do
        [[ -z "$name" || "$name" == "$self" ]] && continue
        unit="${TN_RM_ROOT}/etc/systemd/system/${name}.service"
        [[ -f "$unit" ]] && printf '%s\n' "$unit"
    done < <(tn_all_node_services)
}

# True if a sibling node's service file references the given Docker image.
image_used_by_other_node() {
    local image="$1"
    local self="$2"   # the unit base name being removed
    local other_unit
    while IFS= read -r other_unit; do
        [[ -z "$other_unit" ]] && continue
        grep -qF "$image" "$other_unit" && return 0
    done < <(other_node_unit_files "$self")
    return 1
}

# True if a sibling node's service file uses the given service user.
user_used_by_other_node() {
    local user="$1"
    local self="$2"   # the unit base name being removed
    local other_unit
    while IFS= read -r other_unit; do
        [[ -z "$other_unit" ]] && continue
        if grep -qE "^(User|--user)[ =]${user}([:[:space:]]|$)" "$other_unit" || \
           grep -qE "^User=${user}$" "$other_unit"; then
            return 0
        fi
    done < <(other_node_unit_files "$self")
    return 1
}

# =============================================================================
# DETECTION
# =============================================================================

# Per-unit detection state. INSTALLED_UNITS lists the unit BASE names found present
# (the new "telcoin" unit or, for a legacy install, one of the legacy unit names
# from tn_all_node_services). The three arrays beside it hold, at the same index,
# that unit's install method (true for docker), service user and service group.
# They are plain indexed arrays kept in step, not associative arrays, so the script
# runs under macOS /bin/bash 3.2. Operators run one node per VM, so this is normally
# a single entry -- but a stray legacy unit alongside the new one is still torn down.
declare -a INSTALLED_UNITS=()
declare -a UNIT_DOCKER=()
declare -a UNIT_USER=()
declare -a UNIT_GROUP=()
# Units whose .node-meta sets HOST_SERVICE_USER, HOST_SERVICE_GROUP,
# INSTALL_METHOD or DATA_DIR more than once. They stay in INSTALLED_UNITS (so a
# sibling's teardown keeps the shared components) but are never removed.
declare -a BLOCKED_UNITS=()

# unit_blocked UNIT -- 0 when UNIT is in BLOCKED_UNITS.
unit_blocked() {
    local want="$1" u
    for u in ${BLOCKED_UNITS[@]+"${BLOCKED_UNITS[@]}"}; do
        [[ "$u" == "$want" ]] && return 0
    done
    return 1
}

# unit_index UNIT -- print UNIT's index in INSTALLED_UNITS (and so in UNIT_DOCKER,
# UNIT_USER and UNIT_GROUP). Returns 1 and prints nothing when UNIT is not there.
unit_index() {
    local want="$1" i=0 u
    for u in ${INSTALLED_UNITS[@]+"${INSTALLED_UNITS[@]}"}; do
        if [[ "$u" == "$want" ]]; then
            printf '%s\n' "$i"
            return 0
        fi
        i=$((i + 1))
    done
    return 1
}

# forget_unit UNIT -- drop UNIT from INSTALLED_UNITS and from the same index of the
# three arrays beside it, so every remaining unit keeps its own method/user/group.
forget_unit() {
    local gone="$1" i=0 n
    local -a units=() dockers=() users=() groups=()
    n=${#INSTALLED_UNITS[@]}
    while [[ $i -lt $n ]]; do
        if [[ "${INSTALLED_UNITS[$i]}" != "$gone" ]]; then
            units+=("${INSTALLED_UNITS[$i]}")
            dockers+=("${UNIT_DOCKER[$i]:-false}")
            users+=("${UNIT_USER[$i]:-}")
            groups+=("${UNIT_GROUP[$i]:-}")
        fi
        i=$((i + 1))
    done
    INSTALLED_UNITS=(${units[@]+"${units[@]}"})
    UNIT_DOCKER=(${dockers[@]+"${dockers[@]}"})
    UNIT_USER=(${users[@]+"${users[@]}"})
    UNIT_GROUP=(${groups[@]+"${groups[@]}"})
}

# Populate the per-unit state above by enumerating every candidate unit name from
# tn_all_node_services (telcoin + the legacy names) and inspecting the ones that
# are actually installed. .node-meta is authoritative; the unit's User=/Group= is
# the fallback. The config dir comes from the resolvers. No role is recorded:
# the role is decided on-chain each epoch, not by anything on this server. A key
# set more than once in .node-meta puts the unit in BLOCKED_UNITS.
detect_node_installs() {
    set +e  # grep returning no match is fine here
    INSTALLED_UNITS=()
    UNIT_DOCKER=(); UNIT_USER=(); UNIT_GROUP=()
    BLOCKED_UNITS=()

    local unit_name unit_file meta method is_docker svc_user svc_group dup
    while IFS= read -r unit_name; do
        [[ -z "$unit_name" ]] && continue
        unit_file="${TN_RM_ROOT}/etc/systemd/system/${unit_name}.service"
        [[ -f "$unit_file" ]] || continue

        is_docker=false
        svc_user=""
        svc_group=""

        # Config dir resolves from the on-disk layout (one node per VM).
        meta="$(config_dir_for_unit "$unit_name")/.node-meta"

        # Read from metadata file first (most reliable, set during setup).
        if [[ -f "$meta" ]]; then
            dup=false
            svc_user="$(rm_meta_get HOST_SERVICE_USER "$meta")" || dup=true
            svc_group="$(rm_meta_get HOST_SERVICE_GROUP "$meta")" || dup=true
            method="$(rm_meta_get INSTALL_METHOD "$meta")" || dup=true
            rm_meta_get DATA_DIR "$meta" >/dev/null || dup=true
            [[ "$method" == "docker" ]] && is_docker=true
            [[ "$dup" == "true" ]] && BLOCKED_UNITS+=("$unit_name")
        else
            # Fall back to reading the service file.
            svc_user=$(grep "^User=" "$unit_file" | cut -d= -f2 || echo "")
            svc_group=$(grep "^Group=" "$unit_file" | cut -d= -f2 || echo "")
            if grep -q "docker" "$unit_file" 2>/dev/null; then
                is_docker=true
            fi
        fi

        # Append to all four together so the indexes stay aligned.
        INSTALLED_UNITS+=("$unit_name")
        UNIT_DOCKER+=("$is_docker")
        UNIT_USER+=("$svc_user")
        UNIT_GROUP+=("$svc_group")
    done < <(tn_all_node_services)
    set -e
}

show_detected() {
    # errexit is off while the report runs and restored to the caller's setting
    # at the end, so it no longer leaks into the menu.
    local errexit_was_on=false
    [[ "$-" == *e* ]] && errexit_was_on=true
    set +e
    print_header "Detected Node Installations"

    if [[ ${#INSTALLED_UNITS[@]} -eq 0 ]]; then
        # No node unit: offer to finish what an earlier removal left behind.
        local lrc=0
        remove_leftovers || lrc=$?
        if [[ $lrc -eq 3 ]]; then
            print_warn "No standard Telcoin node installation detected on this server."
            if rm_gateway_present; then
                rm_gateway_pointer
            fi
        else
            report_orphaned_groups
        fi

        # A node may still be present via a non-standard install (manual / dev /
        # docker elsewhere) -- offer the scan before giving up.
        echo ""
        if confirm "Scan for non-standard / custom Telcoin installs (manual / dev / docker)?"; then
            scan_custom_installs
        fi
        echo ""
        print_info "Nothing more to do."
        exit 0
    fi

    local i=0 unit install_type status
    while [[ $i -lt ${#INSTALLED_UNITS[@]} ]]; do
        unit="${INSTALLED_UNITS[$i]}"
        install_type="binary/source"
        [[ "${UNIT_DOCKER[$i]:-false}" == "true" ]] && install_type="Docker"
        print_ok "Node detected (${unit})"
        print_info "  Install type:  ${install_type}"
        print_info "  Service user:  ${UNIT_USER[$i]:-unknown}"
        print_info "  Service group: ${UNIT_GROUP[$i]:-(none)}"
        status=$(systemctl is-active "$unit" 2>/dev/null || echo "inactive")
        print_info "  Status:        ${status}"
        if unit_blocked "$unit"; then
            print_warn "  Removal blocked: .node-meta sets a key more than once (see the error above)."
        fi
        echo ""
        i=$((i + 1))
    done
    if [[ "$errexit_was_on" == "true" ]]; then
        set -e
    fi
}

# =============================================================================
# REMOVAL FUNCTIONS
# =============================================================================

_RM_SHRED_NOTED=false

# _rm_shred_note -- print, once per run, that the overwrite is best effort and
# that it does not decommission a host that held a key.
_rm_shred_note() {
    if [[ "$_RM_SHRED_NOTED" != "true" ]]; then
        _RM_SHRED_NOTED=true
        print_info "Overwriting files with shred before deleting them is best effort on SSDs, copy-on-write and cloud disks."
        print_info "Decommissioning a host that held a validator key means destroying or crypto-erasing its disk and deleting every snapshot and image taken from it; shred alone does not do that."
    fi
}

# _rm_private DIR [all] -- rc 0 when no other account can change what DIR holds
# while this script works in it: DIR and its parent (with "all", also every
# directory below DIR on the same file system) are owned by the account running
# this script, writable by no other account, and group-writable only for this
# account's own primary group. Only then is a file in there overwritten by path
# as this account. Reads only.
_rm_private() {
    local d="$1" up me mygid bad
    me="$(id -u)"
    mygid="$(id -g)"
    up="${d%/*}"
    [[ -n "$up" ]] || up=/
    bad="$(find "$up" -maxdepth 0 \( ! -user "$me" -o -perm -0002 -o \( -perm -0020 ! -group "$mygid" \) \) -print 2>/dev/null)"
    [[ -z "$bad" ]] || return 1
    if [[ "${2:-}" == "all" ]]; then
        bad="$(find "$d" -xdev -type d \( ! -user "$me" -o -perm -0002 -o \( -perm -0020 ! -group "$mygid" \) \) -print 2>/dev/null)"
    else
        bad="$(find "$d" -maxdepth 0 \( ! -user "$me" -o -perm -0002 -o \( -perm -0020 ! -group "$mygid" \) \) -print 2>/dev/null)"
    fi
    [[ -z "$bad" ]]
}

# _rm_shred FILE... -- delete each FILE. A regular file is overwritten first with
# `shred -u` when shred is installed and its directory is private to this
# account (_rm_private); `rm -f` always follows, so a missing or failing shred
# still deletes it. A symlink is unlinked itself and never followed; a directory
# or an absent path is left alone. Always returns 0.
_rm_shred() {
    local f
    for f in "$@"; do
        if [[ -L "$f" ]]; then
            rm -f -- "$f" 2>/dev/null || true
        elif [[ -f "$f" ]]; then
            if command -v shred >/dev/null 2>&1 && _rm_private "${f%/*}"; then
                _rm_shred_note
                shred -u -- "$f" >/dev/null 2>&1 || true
            fi
            rm -f -- "$f" 2>/dev/null || true
        fi
    done
    return 0
}

# _rm_shred_tree DIR [USER GROUP [FIND_TEST...]] -- overwrite and delete, with
# `shred -u`, every regular file under DIR (only those that also match the find
# tests FIND_TEST..., such as -path '*/node-keys/*'). find hands each file to
# shred itself, so no name is ever split or re-read, and it never follows a
# symlink or leaves DIR's file system. Who runs it:
#   - DIR is private to this account (_rm_private DIR all): this account (root
#     in production; /etc/telcoin and /var/backups/telcoin are root's);
#   - otherwise USER, an existing account other than root: find and shred run as
#     USER:GROUP (tn_as_service_user), so they can only touch what USER can
#     already write (the data dir and its node-keys belong to the service user);
#   - otherwise (no USER, the account is gone, or no setpriv/runuser) nothing is
#     overwritten and a note says so.
# Nothing is done when DIR is a symlink or not a directory, and nothing is
# overwritten when shred is not installed. DIR and the files left are for the
# caller to remove (rm -rf as root never follows a symlink). Always returns 0.
_rm_shred_tree() {
    local dir="${1:-}" user="${2:-}" group="${3:-}" uid rc=0
    if [[ $# -ge 3 ]]; then shift 3; else set --; fi
    [[ -d "$dir" && ! -L "$dir" ]] || return 0
    command -v shred >/dev/null 2>&1 || return 0
    _rm_shred_note
    if _rm_private "$dir" all; then
        find "$dir" -xdev -type f ${1+"$@"} -exec shred -u -- {} \; >/dev/null 2>&1 || true
        return 0
    fi
    uid=""
    if [[ -n "$user" ]]; then
        uid="$(id -u "$user" 2>/dev/null)" || uid=""
    fi
    if [[ "$uid" =~ ^[0-9]+$ && ! "$uid" =~ ^0+$ ]]; then
        if [[ -n "$group" ]] && ! getent group "$group" >/dev/null 2>&1; then
            group=""
        fi
        ( SERVICE_USER="$user"; SERVICE_GROUP="$group"
          tn_as_service_user find "$dir" -xdev -type f ${1+"$@"} -exec shred -u -- {} \; ) >/dev/null 2>&1 || rc=$?
        [[ $rc -eq 126 ]] || return 0
    fi
    print_info "The files under ${dir#"$TN_RM_ROOT"} are deleted without being overwritten first: the directory belongs to an account that is gone or cannot be switched to."
    return 0
}

# _rm_dir DIR -- rm -rf the real directory DIR; a symlink named DIR is unlinked
# and its target left alone. Always returns 0.
_rm_dir() {
    if [[ -L "$1" ]]; then
        rm -f -- "$1" 2>/dev/null || true
    elif [[ -d "$1" ]]; then
        rm -rf -- "$1" 2>/dev/null || true
    fi
    return 0
}

# _rm_chain_data DIR -- remove the chain data: every entry of the real directory
# DIR except node-keys, then DIR itself when nothing is left in it. The keys go
# only with the typed DELETE of remove_keys or with --scope keys, never here. A
# symlink named DIR is unlinked and its target left alone. Always returns 0.
_rm_chain_data() {
    if [[ -L "$1" ]]; then
        rm -f -- "$1" 2>/dev/null || true
    elif [[ -d "$1" ]]; then
        find "$1" -mindepth 1 -maxdepth 1 ! -name node-keys -exec rm -rf -- {} + 2>/dev/null || true
        rmdir -- "$1" 2>/dev/null || true
    fi
    return 0
}

# remove_unit_leftovers UNIT [check] -- remove what older releases and an
# interrupted removal leave beside the node unit files, for UNIT and for every
# other node unit name (tn_all_node_services) whose unit file is gone: the
# NAME.bak, NAME.bak.*, NAME.service.bak and NAME.service.bak.* copies
# (shredded: they can hold the passphrase) and the drop-in directory
# NAME.service.d. A node unit still installed keeps its own. UNIT may be empty
# (no unit file is left). With "check", nothing is removed: rc 0 when there is
# something to remove, else 1.
remove_unit_leftovers() {
    local unit="${1:-}" check="${2:-}" sd n f
    sd="${TN_RM_ROOT}/etc/systemd/system"
    while IFS= read -r n; do
        [[ -n "$n" ]] || continue
        if [[ "$n" != "$unit" && -f "${sd}/${n}.service" ]]; then
            continue
        fi
        for f in "${sd}/${n}.bak" "${sd}/${n}.bak."* "${sd}/${n}.service.bak" "${sd}/${n}.service.bak."* \
                 "${sd}/${n}.service.d"; do
            if [[ ! -e "$f" && ! -L "$f" ]]; then
                continue
            fi
            if [[ "$check" == "check" ]]; then
                return 0
            fi
            if [[ "$f" == "${sd}/${n}.service.d" ]]; then
                _rm_dir "$f"
            else
                _rm_shred "$f"
            fi
        done
    done < <(tn_all_node_services)
    [[ "$check" != "check" ]]
}

# rm_baseline_say step|log|warn MSG -- the printer for tn_host_baseline_remove,
# remove_alerts and remove_gateway: a JSON event of the same name in a --json
# run, a print_* line otherwise.
rm_baseline_say() {
    if [[ "$RM_JSON" == "true" ]]; then
        json_event "${1:-log}" "${2:-}"
    else
        case "${1:-}" in
            step) print_step "${2:-}" ;;
            warn) print_warn "${2:-}" ;;
            *)    print_info "${2:-}" ;;
        esac
    fi
    return 0
}

# stop_and_disable_service UNIT -- stop and disable UNIT, remove its unit file
# and what lies beside it (remove_unit_leftovers), and reload systemd. An empty
# UNIT means no node unit file is left (an earlier removal stopped part way):
# every node unit name is stopped and disabled in case systemd still has it
# loaded, and the leftovers of all of them are removed.
stop_and_disable_service() {
    local service_name="${1:-}" n
    # The host baseline (auditd rules, AIDE baseline) goes with the last node
    # unit, before the directories do; while another node unit remains here it
    # stays for that node. Nothing happens on a host without one.
    if declare -F tn_host_baseline_remove >/dev/null 2>&1; then
        if [[ -z "$(other_node_unit_files "$service_name")" ]]; then
            tn_host_baseline_remove rm_baseline_say
        elif declare -F tn_host_baseline_present >/dev/null 2>&1 && tn_host_baseline_present; then
            rm_baseline_say log "Host baseline kept: another node unit remains here"
        fi
    fi
    if [[ -z "$service_name" ]]; then
        print_step "Stopping any node unit systemd still has loaded..."
        while IFS= read -r n; do
            [[ -n "$n" ]] || continue
            systemctl stop "$n" 2>/dev/null || true
            systemctl disable "$n" 2>/dev/null || true
        done < <(tn_all_node_services)
        remove_unit_leftovers ""
        systemctl daemon-reload 2>/dev/null || true
        return 0
    fi
    print_step "Stopping and disabling ${service_name}..."
    systemctl stop "$service_name" 2>/dev/null || true
    systemctl disable "$service_name" 2>/dev/null || true
    rm -f "${TN_RM_ROOT}/etc/systemd/system/${service_name}.service"
    remove_unit_leftovers "$service_name"
    systemctl daemon-reload
    print_ok "Service ${service_name} removed"
}

remove_docker_container() {
    local container_name="$1"
    local self_unit="${2:-}"  # unit base name being removed ("" skips sibling check)
    print_step "Removing Docker container: ${container_name}..."

    # Capture the image BEFORE removing the container, since docker inspect
    # cannot read it after rm.
    local image=""
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -q "^${container_name}$"; then
        image=$(docker inspect --format='{{.Config.Image}}' "$container_name" 2>/dev/null || echo "")
        docker stop "$container_name" 2>/dev/null || true
        docker rm "$container_name" 2>/dev/null || true
        print_ok "Container ${container_name} removed"
    else
        print_info "Container ${container_name} not found -- may already be removed"
    fi

    if [[ -n "$image" ]]; then
        # If a sibling node's unit references the same image, skip removal
        # so we don't break it.
        if [[ -n "$self_unit" ]] && image_used_by_other_node "$image" "$self_unit"; then
            print_info "Image '${image}' is also used by the other Telcoin node -- keeping it."
            return
        fi
        echo ""
        if confirm "Also remove Docker image '${image}'? (frees disk space)"; then
            docker rmi "$image" 2>/dev/null || true
            print_ok "Image removed"
        fi
    fi
}

# remove_chain_data [USER GROUP] -- ask, then remove the data dir; the node keys
# in it are shredded first as USER:GROUP (the service account, which owns the
# data dir; default SERVICE_USER and SERVICE_GROUP), see _rm_shred_tree.
# remove_chain_data [USER GROUP] -- ask, then remove the chain data: everything
# under the data dir except node-keys (_rm_chain_data). The keys stay for
# remove_keys and its typed DELETE, so a yes here (or TN_ASSUME_YES) never takes
# them. USER and GROUP are accepted for the callers that still pass the account
# the keys are shredded as; nothing is shredded here.
remove_chain_data() {
    local data_dir
    if ! data_dir="$(detect_data_dir)" || [[ -z "$data_dir" ]]; then
        print_error "Chain data not removed: the data directory is unknown."
        return 1
    fi

    if [[ -d "$data_dir" ]]; then
        local size
        size=$(du -sh "$data_dir" 2>/dev/null | cut -f1)
        print_info "Chain data at ${data_dir} (${size})"
        if confirm "Remove chain data? (the node keys stay; the node will need to resync if reinstalled)"; then
            _rm_chain_data "$data_dir"
            print_ok "Chain data removed"
            if [[ -d "${data_dir}/node-keys" ]]; then
                print_info "Node keys kept at ${data_dir}/node-keys (the key removal asks for them separately)"
            fi
        else
            print_info "Chain data kept at ${data_dir}"
        fi
    fi
}

# shred_key_files KEYS_DIR CONFIG_DIR [USER GROUP] -- shred every file under
# KEYS_DIR (as USER:GROUP, the service account that owns the data dir; see
# _rm_shred_tree) and remove it, then shred every file under CONFIG_DIR (the
# passphrase files, .node-meta and any temp copy beside them), and in
# /etc/telcoin the encrypted credential bls-passphrase.cred, the plaintext
# bls-passphrase and the TPM-sealed bls-tpm.pub / bls-tpm.priv of very old
# installs. The caller removes CONFIG_DIR.
shred_key_files() {
    local keys_dir="$1" config_dir="$2" keep="${5:-}" d
    local user="${3:-${SERVICE_USER:-telcoin}}" group="${4:-${SERVICE_GROUP:-telcoin}}"
    # KEEP (optional): a file under CONFIG_DIR left alone (_rm_p2p_keep).
    local -a skip=()
    if [[ -n "$keep" ]]; then
        skip=(! -path "$keep")
    fi
    _rm_shred_tree "$keys_dir" "$user" "$group"
    _rm_dir "$keys_dir"
    if [[ ! -L "$config_dir" ]]; then
        _rm_shred_tree "$config_dir" "$user" "$group" ${skip[@]+"${skip[@]}"}
    fi
    d="${TN_RM_ROOT}/etc/telcoin"
    _rm_shred "${d}/bls-passphrase.cred" "${d}/bls-passphrase" "${d}/bls-tpm.pub" "${d}/bls-tpm.priv"
}

# remove_keys [USER GROUP [UNIT]] -- ask (typed DELETE), then turn off the
# encrypted key backup that reads them (remove_key_backup keys; with the keys
# kept, remove_key_backup kept), shred and remove the node
# keys (as USER:GROUP, see shred_key_files) and the config dir; while a node unit
# other than UNIT remains, the P2P new-flow limit's ruleset in it stays
# (_rm_p2p_keep), so that node keeps the limit at the next boot. The warning is
# the same for every node: the role is decided on-chain, so nothing on this
# server says whether these keys are staked to validate.
remove_keys() {
    local user="${1:-${SERVICE_USER:-telcoin}}" group="${2:-${SERVICE_GROUP:-telcoin}}" self="${3:-}"
    local data_dir keys_dir config_dir keep
    if ! data_dir="$(detect_data_dir)" || [[ -z "$data_dir" ]]; then
        print_error "Keys not removed: the data directory is unknown."
        return 1
    fi
    keys_dir="${data_dir}/node-keys"
    config_dir="$(tn_resolve_config_dir)"

    if [[ -d "$keys_dir" ]] || [[ -d "$config_dir" ]]; then
        echo ""
        print_warn "================================================================"
        print_warn "  KEY DELETION WARNING"
        print_warn "================================================================"
        print_warn "This will permanently delete your node keys and passphrase."
        print_warn "Node keys CANNOT be recovered without the passphrase."
        print_warn "If these keys are staked to validate, you will need to"
        print_warn "re-register with the Telcoin Association and generate new"
        print_warn "keys if you reinstall."
        print_warn "================================================================"
        echo ""
        print_info "Keys location:      ${keys_dir}"
        print_info "Passphrase location: ${config_dir}/bls-passphrase"
        if [[ -f "${config_dir}/backup/rclone.conf" ]]; then
            print_info "Backup remote file: ${config_dir}/backup/rclone.conf (it goes too)"
        fi
        echo ""
        print_warn "Back up your keys before proceeding if you may need them again."
        echo ""

        local confirm_text
        read -r -p "  Type DELETE to confirm permanent key removal, or Enter to skip: " confirm_text
        if [[ "$confirm_text" == "DELETE" ]]; then
            keep="$(_rm_p2p_keep "$config_dir" "$self")"
            if [[ -n "$keep" ]]; then
                print_info "Keeping ${keep#"$TN_RM_ROOT"}: another node unit remains here, and the P2P new-flow limit stays whole for it"
            fi
            remove_key_backup keys "$self" "$data_dir"
            shred_key_files "$keys_dir" "$config_dir" "$user" "$group" "$keep"
            _rm_config_dir "$config_dir" "$keep"
            # The data dir goes with the keys when they were the last thing in
            # it (the chain data went first); with the chain data kept it stays.
            rmdir -- "$data_dir" 2>/dev/null || true
            print_ok "Keys and passphrase removed"
        else
            print_info "Keys kept -- skipping key removal"
            remove_key_backup kept "$self" "$data_dir"
        fi
    fi
}

# _rm_build_account -- remove the source-build account tn-build when it exists. Its
# processes are stopped first (userdel refuses an account that runs one); OK is
# printed only when userdel succeeds, a warning with the manual step otherwise.
_rm_build_account() {
    id -u tn-build >/dev/null 2>&1 || return 0
    if declare -F _tn_build_user_reap >/dev/null 2>&1; then
        _tn_build_user_reap "$(id -u tn-build)" "$(id -g tn-build)" || true
    fi
    if userdel tn-build >/dev/null 2>&1; then
        print_ok "Removed the tn-build account"
    else
        print_warn "Could not remove the tn-build account (userdel failed; a process of it may still run). Remove it by hand: sudo userdel tn-build"
    fi
    return 0
}

# _rm_p2p_keep CONFIG_DIR SELF -- print CONFIG_DIR/p2p-limit.nft, the ruleset of
# firewall-setup.sh's P2P new-flow limit, when it is there and a node unit other
# than SELF remains: that node keeps the limit (its boot unit loads the file), so
# a removal of SELF's keys and config leaves the file. Nothing otherwise.
_rm_p2p_keep() {
    local f="${1%/}/p2p-limit.nft"
    [[ -f "$f" && ! -L "$f" ]] || return 0
    [[ -n "$(other_node_unit_files "$2")" ]] || return 0
    printf '%s\n' "$f"
}

# _rm_config_dir CONFIG_DIR [KEEP] -- remove CONFIG_DIR, or, when KEEP names a file
# in it, everything in it but KEEP (the directory stays, holding KEEP).
_rm_config_dir() {
    local dir="$1" keep="${2:-}"
    if [[ -z "$keep" ]]; then
        rm -rf "$dir" 2>/dev/null || true
        return 0
    fi
    find "$dir" -mindepth 1 -maxdepth 1 ! -path "$keep" -exec rm -rf -- {} + 2>/dev/null || true
    return 0
}

# _rm_p2p_limit -- remove firewall-setup.sh's per-source limit on new P2P flows:
# disable and stop telcoin-p2p-limit.service, remove it and
# /etc/telcoin/p2p-limit.nft, and delete the nftables table inet tn_p2p when nft
# is installed and the table is there. Never fails.
_rm_p2p_limit() {
    local r="$TN_RM_ROOT" unit=/etc/systemd/system/telcoin-p2p-limit.service f=/etc/telcoin/p2p-limit.nft tables
    if [[ -e "${r}${unit}" || -L "${r}${unit}" ]]; then
        systemctl disable --now telcoin-p2p-limit.service >/dev/null 2>&1 || true
        rm -f -- "${r}${unit}" 2>/dev/null || true
        systemctl daemon-reload >/dev/null 2>&1 || true
        print_ok "Removed ${unit}"
    fi
    if [[ -e "${r}${f}" || -L "${r}${f}" ]]; then
        rm -f -- "${r}${f}" 2>/dev/null || true
        print_ok "Removed ${f}"
    fi
    command -v nft >/dev/null 2>&1 || return 0
    tables="$(nft list tables 2>/dev/null)" || return 0
    grep -qx 'table inet tn_p2p' <<< "$tables" || return 0
    if nft -f - >/dev/null 2>&1 <<< $'table inet tn_p2p\ndelete table inet tn_p2p'; then
        print_ok "Deleted the P2P new-flow limit (nftables table inet tn_p2p)"
    else
        print_warn "Could not delete the nftables table inet tn_p2p; remove it with: sudo nft delete table inet tn_p2p"
    fi
    return 0
}

# _rm_p2p_allow -- remove firewall-setup.sh's P2P committee allowlist, at its
# fixed paths and without running firewall-setup.sh or the tool: stop
# telcoin-p2p-allow-sync.timer, telcoin-p2p-allow-sync.service and
# telcoin-p2p-allow.service (the timer first, so no sync starts) and remove
# their unit files. Then, in a real state directory /var/lib/telcoin-p2p-allow,
# take the tool's own lock as firewall-setup.sh --p2p-committee off does (its
# lock file on fd 8, created 0600 when missing, opened only when missing or a
# regular file, never through a symlink; flock -w 30), so a run in progress ends
# first and none loads the table again after the delete. Holding it: delete the
# nftables table inet tn_p2p_allow when nft lists it, or, when the listing
# fails, when a unit, the state dir or the binary was found (with none of them
# there is no sign of a table, and the delete would only print a result that
# says nothing); remove the tool binary
# /usr/local/libexec/telcoin/tn-p2p-allow-sync (never through a symlinked
# libexec dir), and last the state directory. That directory goes only when it
# is a real directory, and it stays when nft refused the delete, so the leftover
# check finds it and a later run tries again. When the lock cannot be taken (a
# run held it for 30 seconds, it cannot be opened, or flock is missing), the
# table and the state directory stay the same way, said, and the binary still
# goes, as off removes it. With no state directory, or a symlink there, there is
# no lock to take and the table is deleted without it. The units of
# --p2p-committee auto (telcoin-p2p-committee.timer, stopped first, and
# telcoin-p2p-committee.service), its runner
# /usr/local/libexec/telcoin/tn-p2p-committee-auto and its engine copy
# /usr/local/libexec/telcoin/tn-p2p-committee-engine (a real directory; neither
# through a symlinked libexec dir) and its record directory
# /var/lib/telcoin-p2p-committee (a real directory only) go the same way, with
# no lock to take. Never fails.
_rm_p2p_allow() {
    local r="$TN_RM_ROOT" u f any=false tables keep=false try=false held=false old_umask
    local dir=/var/lib/telcoin-p2p-allow bin=/usr/local/libexec/telcoin/tn-p2p-allow-sync
    local adir=/var/lib/telcoin-p2p-committee abin=/usr/local/libexec/telcoin/tn-p2p-committee-auto
    local edir=/usr/local/libexec/telcoin/tn-p2p-committee-engine
    for u in telcoin-p2p-committee.timer telcoin-p2p-committee.service telcoin-p2p-allow-sync.timer telcoin-p2p-allow-sync.service telcoin-p2p-allow.service; do
        f="/etc/systemd/system/${u}"
        [[ -e "${r}${f}" || -L "${r}${f}" ]] || continue
        any=true
        # the sync service and the auto service have no [Install] section, so
        # they are only stopped
        if [[ "$u" == telcoin-p2p-allow-sync.service || "$u" == telcoin-p2p-committee.service ]]; then
            systemctl stop "$u" >/dev/null 2>&1 || true
        else
            systemctl disable --now "$u" >/dev/null 2>&1 || true
        fi
        rm -f -- "${r}${f}" 2>/dev/null || true
        print_ok "Removed ${f}"
    done
    if [[ "$any" == "true" ]]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    # keep: the table and the state dir stay, for a later removal to try again
    if [[ -d "${r}${dir}" && ! -L "${r}${dir}" ]]; then
        keep=true
        if ! command -v flock >/dev/null 2>&1; then
            print_warn "flock is not installed, so ${dir}/lock cannot be taken: the nftables table inet tn_p2p_allow and ${dir} stay for a later removal to try again; install util-linux, then run this again."
        else
            # umask 077 creates a missing lock 0600, as the tool creates it.
            # Only a missing lock or a regular file is opened: a FIFO would
            # block the open, and a failed exec redirection prints a raw shell
            # error (and ends the script in POSIX mode).
            old_umask="$(umask)"
            umask 077
            if [[ -L "${r}${dir}/lock" ]] || { [[ -e "${r}${dir}/lock" ]] && [[ ! -f "${r}${dir}/lock" ]]; } \
                || ! { exec 8>>"${r}${dir}/lock"; } 2>/dev/null; then
                umask "$old_umask"
                print_warn "${dir}/lock cannot be opened, so the nftables table inet tn_p2p_allow and ${dir} stay for a later removal to try again; check what ${dir}/lock is, then run this again."
            else
                umask "$old_umask"
                if flock -w 30 8; then
                    held=true
                    keep=false
                else
                    exec 8>&-
                    print_warn "A tn-p2p-allow-sync run held ${dir}/lock for 30 seconds, so the nftables table inet tn_p2p_allow and ${dir} stay for a later removal to try again; run this again when it has finished."
                fi
            fi
        fi
    fi
    if [[ "$keep" != "true" ]] && command -v nft >/dev/null 2>&1; then
        if tables="$(nft list tables 2>/dev/null)"; then
            if grep -qx 'table inet tn_p2p_allow' <<< "$tables"; then
                try=true
            fi
        elif [[ "$any" == "true" || -e "${r}${dir}" || -L "${r}${dir}" || -e "${r}${bin}" || -L "${r}${bin}" ]]; then
            # a listing that fails says nothing about the table, so the delete is
            # tried where the allowlist left something else behind
            try=true
        fi
        if [[ "$try" == "true" ]]; then
            if nft -f - >/dev/null 2>&1 <<< $'table inet tn_p2p_allow\ndelete table inet tn_p2p_allow'; then
                print_ok "Deleted the P2P committee allowlist (nftables table inet tn_p2p_allow)"
            else
                keep=true
                print_warn "Could not delete the nftables table inet tn_p2p_allow, so ${dir} stays for a later removal to try again; remove the table with: sudo nft delete table inet tn_p2p_allow"
            fi
        fi
    fi
    if [[ ! -L "${r}/usr/local/libexec/telcoin" ]] && [[ -e "${r}${bin}" || -L "${r}${bin}" ]]; then
        rm -f -- "${r}${bin}" 2>/dev/null || true
        print_ok "Removed ${bin}"
    fi
    if [[ ! -L "${r}/usr/local/libexec/telcoin" ]] && [[ -e "${r}${abin}" || -L "${r}${abin}" ]]; then
        rm -f -- "${r}${abin}" 2>/dev/null || true
        print_ok "Removed ${abin}"
    fi
    if [[ ! -L "${r}/usr/local/libexec/telcoin" && -d "${r}${edir}" && ! -L "${r}${edir}" ]]; then
        rm -rf -- "${r}${edir}" 2>/dev/null || true
        print_ok "Removed ${edir}"
    fi
    if [[ -L "${r}${adir}" ]]; then
        print_warn "${adir} is a symlink: it is left in place. Check where it points and remove it by hand."
    elif [[ -d "${r}${adir}" ]]; then
        rm -rf -- "${r}${adir}" 2>/dev/null || true
        print_ok "Removed ${adir}"
    fi
    if [[ -L "${r}${dir}" ]]; then
        print_warn "${dir} is a symlink: it is left in place. Check where it points and remove it by hand."
    elif [[ -d "${r}${dir}" && "$keep" != "true" ]]; then
        rm -rf -- "${r}${dir}" 2>/dev/null || true
        print_ok "Removed ${dir}"
    fi
    if [[ "$held" == "true" ]]; then
        flock -u 8 >/dev/null 2>&1 || true
        exec 8>&-
    fi
    return 0
}

# remove_node_host_files -- remove the host files every node install shares:
# the start scripts in /usr/local/libexec/telcoin (and that directory when it is
# empty; a symlink there is left alone with a warning, nothing is removed
# through it), /etc/telcoin/node.env (and /etc/telcoin when that leaves it
# empty), the backups in /var/backups/telcoin (shredded: they can hold unit,
# launch-file and passphrase copies), the logrotate file (TN_LOGROTATE_FILE),
# the journald drop-in 50-telcoin.conf, the needrestart rule 50-telcoin.conf,
# the apt rule 52telcoin-no-reboot, the release staging directory
# /var/lib/telcoin-staging, the source-build account tn-build (its processes
# stopped first; a failed userdel is a warning) with its home /var/lib/tn-build,
# and firewall-setup.sh's P2P new-flow limit and P2P committee allowlist
# (_rm_p2p_limit, _rm_p2p_allow). /run/telcoin stays: it holds the update lock
# every node operation takes, and /run is emptied at reboot. The caller runs it
# only when no other node install remains. Every path is under TN_RM_ROOT (see
# the top of this file).
# A directory removed here, or anywhere in this file, joins bk_dest_tree's list in lib/backup.sh.
remove_node_host_files() {
    local r="$TN_RM_ROOT" lx m f
    local -a files=()
    lx="${r}/usr/local/libexec/telcoin"
    if [[ -L "$lx" ]]; then
        print_warn "/usr/local/libexec/telcoin is a symlink: the start scripts behind it are left in place. Check where it points and remove it by hand."
    else
        for m in source docker; do
            f="$(tn_start_script_path "$m")" || continue
            files+=("${r}${f}")
        done
    fi
    files+=("${r}/etc/telcoin/node.env"
            "${TN_LOGROTATE_FILE:-${r}/etc/logrotate.d/telcoin}"
            "${r}/etc/systemd/journald.conf.d/50-telcoin.conf"
            "${r}/etc/needrestart/conf.d/50-telcoin.conf"
            "${r}/etc/apt/apt.conf.d/52telcoin-no-reboot")
    for f in "${files[@]}"; do
        if [[ -L "$f" || -f "$f" ]]; then
            rm -f -- "$f" 2>/dev/null || true
            print_ok "Removed ${f#"$r"}"
        fi
    done
    # The P2P new-flow limit firewall-setup.sh keeps for this node, and its boot unit.
    _rm_p2p_limit
    # The P2P committee allowlist: its units, table, tool binary and state.
    _rm_p2p_allow
    if [[ ! -L "$lx" ]]; then
        rmdir "$lx" 2>/dev/null || true
    fi
    rmdir "${r}/etc/telcoin" 2>/dev/null || true
    if [[ -L "${r}/var/backups/telcoin" || -d "${r}/var/backups/telcoin" ]]; then
        _rm_shred_tree "${r}/var/backups/telcoin"
        _rm_dir "${r}/var/backups/telcoin"
        print_ok "Removed /var/backups/telcoin"
    fi
    if [[ -L "${r}/run/telcoin" || -d "${r}/run/telcoin" ]]; then
        print_info "/run/telcoin stays: it holds the update lock, and /run is emptied at reboot."
    fi
    # Release staging (downloads and build logs) and the source-build account with
    # its home (toolchain, cargo cache, build output). lib/release-keys stays: it is
    # part of the operator's scripts tree.
    if [[ -L "${r}/var/lib/telcoin-staging" || -d "${r}/var/lib/telcoin-staging" ]]; then
        _rm_dir "${r}/var/lib/telcoin-staging"
        print_ok "Removed /var/lib/telcoin-staging"
    fi
    if [[ -z "$r" ]]; then
        _rm_build_account
    fi
    if [[ -L "${r}/var/lib/tn-build" || -d "${r}/var/lib/tn-build" ]]; then
        _rm_dir "${r}/var/lib/tn-build"
        print_ok "Removed /var/lib/tn-build"
    fi
    return 0
}

# rm_leftovers_present -- rc 0 when files a node install leaves behind are still
# here: /etc/telcoin (.node-meta and the config), the backups in
# /var/backups/telcoin, the data dir /var/lib/telcoin, the start scripts in a
# real /usr/local/libexec/telcoin directory, or unit backups and drop-ins of a
# node unit whose unit file is gone. rc 1 when none of them is.
# The boot unit of the P2P new-flow limit (telcoin-p2p-limit.service) and the
# private alerts timer (telcoin-heartbeat.timer) count too.
# The worker gateway alone is not a node's leftover (a host can run one without
# a node; setup-gateway.sh --remove removes it): /etc/telcoin counts only when
# it holds more than the gateway's directory (rm_etc_telcoin_leftover), and
# /var/backups/telcoin, where the gateway's installer keeps its backups, does
# not count while a gateway is installed (rm_gateway_present).
rm_leftovers_present() {
    local r="$TN_RM_ROOT" p m f
    if rm_etc_telcoin_leftover; then
        return 0
    fi
    if ! rm_gateway_present && [[ -e "${r}/var/backups/telcoin" || -L "${r}/var/backups/telcoin" ]]; then
        return 0
    fi
    for p in "${r}/var/lib/telcoin" \
             "${r}/etc/systemd/system/telcoin-p2p-limit.service" \
             "${r}/etc/systemd/system/telcoin-heartbeat.timer"; do
        if [[ -e "$p" || -L "$p" ]]; then
            return 0
        fi
    done
    # the P2P committee allowlist's timer and its state directory count too, the
    # directory only when it is a real one (a symlink there is never removed)
    if [[ -e "${r}/etc/systemd/system/telcoin-p2p-allow-sync.timer" || -L "${r}/etc/systemd/system/telcoin-p2p-allow-sync.timer" ]] \
        || [[ -d "${r}/var/lib/telcoin-p2p-allow" && ! -L "${r}/var/lib/telcoin-p2p-allow" ]]; then
        return 0
    fi
    # so do the auto timer of --p2p-committee auto, its runner and its engine
    # copy (under a real libexec dir) and its record directory (a real one)
    if [[ -e "${r}/etc/systemd/system/telcoin-p2p-committee.timer" || -L "${r}/etc/systemd/system/telcoin-p2p-committee.timer" ]] \
        || [[ -d "${r}/var/lib/telcoin-p2p-committee" && ! -L "${r}/var/lib/telcoin-p2p-committee" ]]; then
        return 0
    fi
    if [[ -d "${r}/usr/local/libexec/telcoin" && ! -L "${r}/usr/local/libexec/telcoin" ]] \
        && [[ -e "${r}/usr/local/libexec/telcoin/tn-p2p-committee-auto" || -L "${r}/usr/local/libexec/telcoin/tn-p2p-committee-auto" ]]; then
        return 0
    fi
    if [[ -d "${r}/usr/local/libexec/telcoin" && ! -L "${r}/usr/local/libexec/telcoin" ]] \
        && [[ -d "${r}/usr/local/libexec/telcoin/tn-p2p-committee-engine" && ! -L "${r}/usr/local/libexec/telcoin/tn-p2p-committee-engine" ]]; then
        return 0
    fi
    if [[ -d "${r}/usr/local/libexec/telcoin" && ! -L "${r}/usr/local/libexec/telcoin" ]]; then
        for m in source docker; do
            f="$(tn_start_script_path "$m")" || continue
            if [[ -e "${r}${f}" || -L "${r}${f}" ]]; then
                return 0
            fi
        done
    fi
    remove_unit_leftovers "" check
}

# remove_leftovers -- the menu with no node unit installed: list what a node
# install left behind (an earlier removal stopped part way, or kept the keys or
# the data), ask once, then remove it all. The private alerts, the encrypted key
# backup (when it reads these data dirs) and the worker gateway go first
# (remove_alerts, remove_key_backup, remove_gateway): the gateway is listed and
# removed only beside a node's leftovers; a host whose only files are the
# gateway's gets rc 3 (show_detected then points at setup-gateway.sh --remove).
# The node keys under the data dirs are shredded as the
# service account (.node-meta HOST_SERVICE_USER, else the default), the config
# tree /etc/telcoin is shredded, and the shared host files go through
# remove_node_host_files. A DATA_DIR that .node-meta records outside
# /var/lib/telcoin is listed and removed too. rc 0 done or kept at the
# operator's word; 1 refused before any change (a key set more than once in
# .node-meta, or another run holds the update lock); 3 nothing found.
remove_leftovers() {
    local r="$TN_RM_ROOT" meta dd="" user="" group="" item m f kb
    local -a dirs=() shown=()
    meta="$(tn_resolve_config_dir)/.node-meta"
    if [[ -f "$meta" ]]; then
        dd="$(rm_meta_get DATA_DIR "$meta")" || return 1
        user="$(rm_meta_get HOST_SERVICE_USER "$meta")" || return 1
        group="$(rm_meta_get HOST_SERVICE_GROUP "$meta")" || return 1
    fi
    [[ -n "$user" && "$user" != "root" ]] || user="${SERVICE_USER:-telcoin}"
    [[ -n "$group" && "$group" != "root" ]] || group="${SERVICE_GROUP:-telcoin}"
    case "$dd" in
        /?*) ;;
        *) dd="" ;;
    esac
    case "$dd" in
        "${r}/var/lib/telcoin"|"${r}/var/lib/telcoin/"*) dd="" ;;
    esac
    # A directory added to this list joins bk_dest_tree's list in lib/backup.sh.
    for item in "${r}/var/lib/telcoin" "$dd" "${r}/opt/telcoin" "${r}/opt/telcoin-source" \
                "${r}/etc/telcoin" "${r}/var/log/telcoin"; do
        if [[ -n "$item" ]] && [[ -e "$item" || -L "$item" ]]; then
            dirs+=("$item")
        fi
    done
    for m in source docker; do
        f="$(tn_start_script_path "$m")" || continue
        if [[ -e "${r}${f}" || -L "${r}${f}" ]]; then
            shown+=("$f")
        fi
    done
    if [[ -e "${r}/var/backups/telcoin" || -L "${r}/var/backups/telcoin" ]]; then
        shown+=("/var/backups/telcoin")
    fi
    if [[ -e "${r}/etc/systemd/system/telcoin-p2p-allow-sync.timer" || -L "${r}/etc/systemd/system/telcoin-p2p-allow-sync.timer" ]]; then
        shown+=("/etc/systemd/system/telcoin-p2p-allow-sync.timer (the P2P committee allowlist, its units and its nftables table)")
    fi
    if [[ -d "${r}/var/lib/telcoin-p2p-allow" && ! -L "${r}/var/lib/telcoin-p2p-allow" ]]; then
        shown+=("/var/lib/telcoin-p2p-allow (the P2P committee allowlist's state)")
    fi
    if [[ -e "${r}/etc/systemd/system/telcoin-p2p-committee.timer" || -L "${r}/etc/systemd/system/telcoin-p2p-committee.timer" ]]; then
        shown+=("/etc/systemd/system/telcoin-p2p-committee.timer (--p2p-committee auto, its service and its runner)")
    fi
    if [[ -d "${r}/usr/local/libexec/telcoin" && ! -L "${r}/usr/local/libexec/telcoin" ]] \
        && [[ -e "${r}/usr/local/libexec/telcoin/tn-p2p-committee-auto" || -L "${r}/usr/local/libexec/telcoin/tn-p2p-committee-auto" ]]; then
        shown+=("/usr/local/libexec/telcoin/tn-p2p-committee-auto (the runner of --p2p-committee auto)")
    fi
    if [[ -d "${r}/usr/local/libexec/telcoin" && ! -L "${r}/usr/local/libexec/telcoin" ]] \
        && [[ -d "${r}/usr/local/libexec/telcoin/tn-p2p-committee-engine" && ! -L "${r}/usr/local/libexec/telcoin/tn-p2p-committee-engine" ]]; then
        shown+=("/usr/local/libexec/telcoin/tn-p2p-committee-engine (the root-owned engine copy of --p2p-committee auto)")
    fi
    if [[ -d "${r}/var/lib/telcoin-p2p-committee" && ! -L "${r}/var/lib/telcoin-p2p-committee" ]]; then
        shown+=("/var/lib/telcoin-p2p-committee (the last-run record of --p2p-committee auto)")
    fi
    if [[ -e "${r}/etc/systemd/system/telcoin-p2p-limit.service" || -L "${r}/etc/systemd/system/telcoin-p2p-limit.service" ]]; then
        shown+=("/etc/systemd/system/telcoin-p2p-limit.service (the P2P new-flow limit, and its nftables table)")
    fi
    if [[ -e "${r}/etc/systemd/system/telcoin-heartbeat.timer" || -L "${r}/etc/systemd/system/telcoin-heartbeat.timer" ]]; then
        shown+=("/etc/systemd/system/telcoin-heartbeat.timer (private alerts)")
    fi
    if remove_unit_leftovers "" check; then
        shown+=("unit backups and drop-ins in /etc/systemd/system")
    fi
    # With a worker gateway here, /etc/telcoin holding only its directory and
    # the backups dir its installer writes are the gateway's, not a node's: when
    # nothing else is listed, this host has a gateway and no node (rc 3).
    if rm_gateway_present; then
        local only_gw=true
        for item in ${dirs[@]+"${dirs[@]}"}; do
            if [[ "$item" != "${r}/etc/telcoin" ]] || rm_etc_telcoin_leftover; then
                only_gw=false
            fi
        done
        for item in ${shown[@]+"${shown[@]}"}; do
            [[ "$item" == "/var/backups/telcoin" ]] || only_gw=false
        done
        if [[ "$only_gw" == "true" ]]; then
            return 3
        fi
        # A gateway that runs on its own (gateway.meta MODE is not same-host, or
        # cannot be read) is never this script's to remove, and the leftovers stay
        # with it: removing /etc/telcoin would take the gateway's files too.
        if ! rm_gateway_same_host; then
            print_warn "Leftover files of a node are here, next to a worker gateway that runs on its own. They are kept, because removing them would take the gateway's files too:"
            for item in ${dirs[@]+"${dirs[@]}"}; do
                print_info "  ${item#"$r"}"
            done
            for item in ${shown[@]+"${shown[@]}"}; do
                print_info "  ${item}"
            done
            print_info "Remove the gateway first (see below), then run this script again for the leftovers."
            return 3
        fi
        shown+=("/etc/systemd/system/telcoin-gateway.service, its container and /etc/telcoin/gateway (worker gateway; its image is kept)")
    fi
    if [[ ${#dirs[@]} -eq 0 && ${#shown[@]} -eq 0 ]]; then
        return 3
    fi
    # The key backup alone is no node's leftover; beside them it goes when it
    # reads their files, or when backup.env does not say what it reads and no
    # node unit is installed (remove_key_backup).
    if rm_key_backup_present; then
        kb=0
        rm_key_backup_ours "${r}/var/lib/telcoin" "$dd" || kb=$?
        if [[ $kb -eq 0 ]] || [[ $kb -eq 2 && -z "$(other_node_unit_files "")" ]]; then
            shown+=("/etc/systemd/system/telcoin-key-backup.timer (encrypted key backups: their units, runner and tools; uploaded archives are not touched)")
        fi
    fi

    print_warn "No complete node installation found, but leftover files detected:"
    for item in ${dirs[@]+"${dirs[@]}"}; do
        print_info "  ${item#"$r"}"
    done
    for item in ${shown[@]+"${shown[@]}"}; do
        print_info "  ${item}"
    done
    echo ""
    if ! confirm "Remove these leftover files and directories?"; then
        print_info "Leftover files kept."
        return 0
    fi
    rm_take_lock || return 1
    remove_alerts
    remove_key_backup gateway ""
    remove_key_backup keys "" "${r}/var/lib/telcoin" "$dd"
    remove_gateway

    # The keys first: every file under a node-keys dir in the data dirs (as the
    # service account that owns them), then the whole config tree.
    for item in "${r}/var/lib/telcoin" "$dd"; do
        [[ -n "$item" ]] || continue
        _rm_shred_tree "$item" "$user" "$group" -path '*/node-keys/*'
    done
    _rm_shred_tree "${r}/etc/telcoin" "$user" "$group"
    stop_and_disable_service ""
    remove_node_host_files
    for item in ${dirs[@]+"${dirs[@]}"}; do
        _rm_dir "$item"
        print_ok "Removed: ${item#"$r"}"
    done
    rm_key_backup_lost
    return 0
}

remove_shared_components() {
    local remove_binary=false
    local remove_source=false
    local remove_user=false

    # Only remove shared components if no other nodes remain. INSTALLED_UNITS is
    # refreshed by detect_node_installs and pruned as each unit is torn down.
    local remaining_nodes=${#INSTALLED_UNITS[@]}

    # If we're removing all nodes, offer to clean shared components
    if [[ $remaining_nodes -le 1 ]]; then
        echo ""
        print_step "Shared components..."

        if [[ -f /opt/telcoin/telcoin-network ]]; then
            if confirm "Remove binary at /opt/telcoin/telcoin-network?"; then
                rm -rf /opt/telcoin
                print_ok "Binary removed"
            fi
        fi

        if [[ -d /opt/telcoin-source ]]; then
            local size
            size=$(du -sh /opt/telcoin-source 2>/dev/null | cut -f1)
            if confirm "Remove source code at /opt/telcoin-source (${size})?"; then
                rm -rf /opt/telcoin-source
                print_ok "Source code removed"
            fi
        fi

        if [[ -d /var/log/telcoin ]]; then
            if confirm "Remove log directory at /var/log/telcoin?"; then
                rm -rf /var/log/telcoin
                print_ok "Logs removed"
            fi
        fi

        remove_node_host_files
    fi
}

# Service groups left in place on purpose during this run: the operator declined
# to remove them, or a sibling node still uses the account. report_orphaned_groups
# lists these as kept rather than as possibly orphaned.
declare -a KEPT_GROUPS=()

remove_service_user() {
    local service_user="$1"
    local service_group="$2"
    local self_unit="${3:-}"  # unit base name being removed ("" skips sibling check)

    # Fallback when .node-meta and the unit were both missing/unreadable (or the
    # unit ran as root, e.g. docker): recover the service account from the
    # configured/default service names so the group isn't silently orphaned.
    [[ -z "$service_user"  || "$service_user" == "root" ]]  && service_user="${SERVICE_USER:-telcoin}"
    [[ -z "$service_group" || "$service_group" == "root" ]] && service_group="${SERVICE_GROUP:-telcoin}"

    # Never touch root / non-telcoin system accounts.
    if [[ "$service_user" == "root" || "$service_group" == "root" ]]; then
        return
    fi

    # If a sibling node's unit still references this user, deleting would
    # leave it broken. Refuse and tell the operator.
    if [[ -n "$self_unit" ]] && user_used_by_other_node "$service_user" "$self_unit"; then
        print_info "User '${service_user}' is still in use by the other Telcoin node -- keeping it."
        [[ -n "$service_group" ]] && KEPT_GROUPS+=("$service_group")
        remove_log_group "$service_user" "$self_unit"
        return
    fi

    echo ""
    if id "$service_user" &>/dev/null; then
        if confirm "Remove service user '${service_user}'?"; then
            # Remove home directory cache
            rm -rf "/home/${service_user}" 2>/dev/null || true
            userdel "$service_user" 2>/dev/null || true
            print_ok "User '${service_user}' removed"
        fi
    fi

    if [[ -n "$service_group" ]] && getent group "$service_group" &>/dev/null; then
        if confirm "Remove service group '${service_group}'?"; then
            if groupdel "$service_group" 2>/dev/null; then
                print_ok "Group '${service_group}' removed"
            else
                print_warn "Could not remove group '${service_group}' (still in use?). Remove manually:"
                print_info "  sudo groupdel ${service_group}"
            fi
        else
            KEPT_GROUPS+=("$service_group")
        fi
    fi

    # The service account is kept (declined, or its removal failed) and may
    # still need the log-reader group: ask before removing that group.
    local log_group="${TN_LOG_GROUP:-telcoin-log}"
    if id "$service_user" &>/dev/null && getent group "$log_group" &>/dev/null; then
        if ! confirm "Also remove the log-reader group '${log_group}'? The service user '${service_user}' is kept and may still need it to read the node logs."; then
            print_info "Group '${log_group}' kept."
            KEPT_GROUPS+=("$log_group")
            return 0
        fi
    fi
    remove_log_group "$service_user" "$self_unit"
}

# remove_log_group SERVICE_USER SELF_UNIT -- remove the log-reader group
# (TN_LOG_GROUP, telcoin-log) when no other node unit than SELF_UNIT is installed
# and getent lists no member in it but SERVICE_USER. Otherwise the group is kept
# and recorded in KEPT_GROUPS. RM_LOG_GROUP_MSG holds the outcome line (empty
# when the group does not exist) for the JSON path.
RM_LOG_GROUP_MSG=""
remove_log_group() {
    local svc_user="${1:-}" self_unit="${2:-}" g line m
    local -a list=() others=()
    g="${TN_LOG_GROUP:-telcoin-log}"
    RM_LOG_GROUP_MSG=""
    line="$(getent group "$g" 2>/dev/null)" || return 0
    [[ -n "$line" ]] || return 0
    if [[ -n "$(other_node_unit_files "$self_unit")" ]]; then
        RM_LOG_GROUP_MSG="Group ${g} is still used by the other Telcoin node -- keeping it."
        print_info "$RM_LOG_GROUP_MSG"
        KEPT_GROUPS+=("$g")
        return 0
    fi
    IFS=',' read -r -a list <<< "${line##*:}"
    for m in ${list[@]+"${list[@]}"}; do
        if [[ -n "$m" && "$m" != "$svc_user" ]]; then
            others+=("$m")
        fi
    done
    if [[ ${#others[@]} -gt 0 ]]; then
        RM_LOG_GROUP_MSG="Group ${g} still has other members (${others[*]}) -- keeping it."
        print_info "$RM_LOG_GROUP_MSG"
        KEPT_GROUPS+=("$g")
        return 0
    fi
    if groupdel "$g" 2>/dev/null; then
        RM_LOG_GROUP_MSG="Group ${g} removed"
        print_ok "$RM_LOG_GROUP_MSG"
    else
        RM_LOG_GROUP_MSG="Could not remove group ${g} (still in use?) -- run: groupdel ${g}"
        print_warn "Could not remove group '${g}' (still in use?). Remove manually:"
        print_info "  sudo groupdel ${g}"
    fi
    return 0
}

# 0 when GROUP was kept on purpose during this run (see KEPT_GROUPS).
group_was_kept() {
    local want="$1" g
    for g in ${KEPT_GROUPS[@]+"${KEPT_GROUPS[@]}"}; do
        [[ "$g" == "$want" ]] && return 0
    done
    return 1
}

# Report Telcoin-related groups still present after removal. A group kept on
# purpose (declined at the prompt, or still used by a sibling node) is listed as
# kept; any other may be orphaned (e.g. by an earlier crash where .node-meta + the
# unit were both gone). Matches the operator's quick check:
# getent group | grep -v telcoin-ui | grep telcoin.
report_orphaned_groups() {
    local groups g
    local -a kept=() orphaned=()
    groups=$(getent group | grep -v "telcoin-ui" | grep "telcoin" | cut -d: -f1 || true)
    [[ -z "$groups" ]] && return 0
    while IFS= read -r g; do
        [[ -z "$g" ]] && continue
        if group_was_kept "$g"; then
            kept+=("$g")
        else
            orphaned+=("$g")
        fi
    done <<< "$groups"
    if [[ ${#kept[@]} -gt 0 ]]; then
        echo ""
        print_info "Telcoin service group(s) kept:"
        for g in "${kept[@]}"; do
            print_info "  ${g}  ->  remove later with:  sudo groupdel ${g}"
        done
    fi
    if [[ ${#orphaned[@]} -gt 0 ]]; then
        echo ""
        print_warn "Possible orphaned Telcoin service group(s) still present:"
        for g in "${orphaned[@]}"; do
            print_info "  ${g}  ->  remove with:  sudo groupdel ${g}"
        done
    fi
}

# =============================================================================
# REMOVE NODE MANAGER UI
# =============================================================================

# Uninstall the Telcoin Node Manager UI (service, app, venv, helper + update
# engine, sudoers, access token, state dir, and the service user). The sudoers
# file goes first, so the UI account loses its grants before anything else
# changes. The helper's audit log (/var/log/telcoin-ui) stays as a record. Safe
# to call when the UI is absent / partial.
remove_ui_components() {
    print_step "Removing Telcoin Node Manager UI..."
    rm -f /etc/sudoers.d/telcoin-ui
    # An interrupted install-ui.sh run can leave its sudoers candidate (inert:
    # sudo skips names with a dot).
    rm -f /etc/sudoers.d/.telcoin-ui.*
    systemctl stop telcoin-ui 2>/dev/null || true
    systemctl disable telcoin-ui 2>/dev/null || true
    rm -f /etc/systemd/system/telcoin-ui.service
    systemctl daemon-reload 2>/dev/null || true
    rm -rf /opt/telcoin-ui /opt/telcoin-ui-venv /opt/telcoin-ui-update
    # Temp trees an interrupted install-ui.sh run can leave beside them.
    rm -rf /opt/.telcoin-ui.* /opt/.telcoin-ui-venv.* /opt/.telcoin-ui-update.*
    rm -f /usr/local/sbin/telcoin-ui-helper /usr/local/sbin/telcoin-ui-helper.new
    rm -rf /etc/telcoin-ui /var/lib/telcoin-ui
    if id telcoin-ui &>/dev/null; then
        userdel telcoin-ui 2>/dev/null || true
    fi
    print_ok "Telcoin Node Manager UI removed"
    if [[ -d /var/log/telcoin-ui ]]; then
        print_info "The UI audit log stays in /var/log/telcoin-ui (remove it by hand when no longer needed)."
    fi
}

# Interactive: offer to also remove the web UI. $1 is the unit base name just
# removed; if any SIBLING node unit is still present we warn (the UI manages it
# too). The sibling list comes from tn_all_node_services via other_node_unit_files.
offer_ui_removal() {
    local self_unit="$1"
    [[ -d /opt/telcoin-ui || -f /etc/systemd/system/telcoin-ui.service ]] || return 0
    echo ""
    if [[ -n "$(other_node_unit_files "$self_unit")" ]]; then
        print_warn "The Node Manager UI also manages the other Telcoin node still installed here."
    fi
    if confirm "Also remove the Telcoin Node Manager UI (web dashboard)?"; then
        remove_ui_components
    fi
}

# =============================================================================
# REMOVE TESTNET ADD-ONS (Alloy log shipper + WireGuard admin overlay)
# =============================================================================

# Idempotent host-wide teardown of the opt-in add-ons. Safe to call even if none
# were enabled (each step guards on the component existing or is a no-op).
# Called from the node full-removal flow. The VPN files, the tnadmin sudoers file,
# the account and the overlay SSH rules go whether or not wg0 is still up or
# configured, so a half-removed VPN is cleared too. TN_ROOT_PREFIX (empty in
# production) roots the file paths for the fixture test.
remove_testnet_addons() {
    local found p="${TN_ROOT_PREFIX:-}" f left=false reload=false sp cidr
    local -a vpn_files=(/etc/wireguard/wg0.conf /etc/wireguard/wg0-private.key
        /etc/systemd/system/tn-nftables.service /etc/wgvpn/nftables-node.nft
        /usr/local/sbin/tn-node-ssh-lockdown
        /etc/wgvpn/tnadmin.keys /etc/wgvpn/tnadmin.revoked /etc/wgvpn/tnadmin.authorized_keys
        /etc/sudoers.d/90-tnadmin)
    local dropin=/etc/ssh/sshd_config.d/15-tnadmin-overlay.conf
    found="$(tn_testnet_addons_present 2>/dev/null || true)"
    if [[ -n "$found" ]]; then
        print_info "Testnet add-ons found on this host: ${found}."
    fi
    # --- Alloy log shipper -----------------------------------------------------
    if [[ -f "${p}/etc/systemd/system/telcoin-alloy.service" ]] || systemctl list-unit-files 2>/dev/null | grep -q '^telcoin-alloy.service'; then
        print_info "Removing Alloy log shipper (telcoin-alloy)..."
        systemctl disable --now telcoin-alloy.service >/dev/null 2>&1 || true
        docker rm -f telcoin-alloy >/dev/null 2>&1 || true
        docker rmi "${TN_ALLOY_IMAGE:-grafana/alloy:v1.5.1}" >/dev/null 2>&1 || true
        rm -f "${p}/etc/systemd/system/telcoin-alloy.service"
        rm -f "${p}/usr/local/bin/alloy"   # native tarball install path (no-op for apt/docker installs)
        systemctl daemon-reload 2>/dev/null || true
    fi
    # The ingest token file, and an env file from before it that may still hold the token.
    _rm_shred "${p}/etc/telcoin/alloy/ingest-token" "${p}/etc/telcoin/alloy/telcoin-alloy.env"
    rm -rf "${p}/etc/telcoin/alloy" "${p}/var/lib/telcoin-alloy"
    if id -u telcoin-alloy >/dev/null 2>&1; then
        userdel telcoin-alloy >/dev/null 2>&1 || true
    fi

    # --- VPN self-heal ----------------------------------------------------------
    # Stopped and removed first: its path unit watches the sshd drop-in removed
    # below, and would otherwise run the helper again and put the drop-in back.
    if [[ -e "${p}/etc/systemd/system/tn-vpn-selfheal.path" || -e "${p}/etc/systemd/system/tn-vpn-selfheal.service" \
          || -e "${p}/usr/local/sbin/tn-vpn-selfheal" ]]; then
        print_info "Removing the VPN self-heal units and helper..."
        systemctl disable --now tn-vpn-selfheal.path tn-vpn-selfheal.service >/dev/null 2>&1 || true
        rm -f "${p}/etc/systemd/system/tn-vpn-selfheal.path" "${p}/etc/systemd/system/tn-vpn-selfheal.service" \
              "${p}/usr/local/sbin/tn-vpn-selfheal"
        systemctl daemon-reload 2>/dev/null || true
    fi

    # --- WireGuard admin overlay: the link -------------------------------------
    if [[ -f "${p}/etc/wireguard/wg0.conf" ]] || ip link show wg0 >/dev/null 2>&1; then
        print_info "Removing WireGuard admin overlay (wg0)..."
        wg-quick down wg0 >/dev/null 2>&1 || true
        systemctl disable wg-quick@wg0.service >/dev/null 2>&1 || true
        print_info "Note: ask the Telcoin Association to de-enroll this node's overlay peer."
    fi

    # --- VPN files, sudoers, account and firewall rules ------------------------
    for f in "${vpn_files[@]}" "$dropin"; do
        if [[ -e "${p}${f}" || -L "${p}${f}" ]]; then
            left=true
        fi
    done
    if [[ "$left" == "true" ]] || id -u tnadmin >/dev/null 2>&1; then
        print_info "Removing the admin overlay files, the tnadmin account and its sudo rules..."
    fi
    if [[ -e "${p}/etc/systemd/system/tn-nftables.service" ]]; then
        systemctl disable --now tn-nftables.service >/dev/null 2>&1 || true
        reload=true
    fi
    if [[ -e "${p}${dropin}" || -L "${p}${dropin}" ]]; then
        rm -f "${p}${dropin}"
        if sshd -t >/dev/null 2>&1; then systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true; fi
    fi
    for f in "${vpn_files[@]}"; do
        rm -f "${p}${f}"
    done
    rmdir "${p}/etc/wgvpn" 2>/dev/null || true
    if [[ "$reload" == "true" ]]; then
        systemctl daemon-reload 2>/dev/null || true
    fi
    # The overlay SSH rules (mirrors setup-vpn.sh --disable): the maintainers' admin
    # range and the whole-overlay rule older releases added. ufw edits its rule
    # files when inactive too, and deleting a rule that is not there is a no-op.
    if ufw_installed; then
        sp="$(get_ssh_port)"; [[ -n "$sp" ]] || sp=22
        for cidr in "${TN_OVERLAY_ADMIN_CIDR:-}" "${TN_OVERLAY_CIDR:-}"; do
            [[ -n "$cidr" ]] || continue
            ufw delete allow from "$cidr" to any port "${sp}" proto tcp &>/dev/null || true
        done
    fi
    if id -u tnadmin >/dev/null 2>&1; then
        userdel -r tnadmin >/dev/null 2>&1 || true
    fi
}

# =============================================================================
# REMOVE PRIVATE ALERTS (the heartbeat timer of setup-alerts.sh)
# =============================================================================

# rm_alerts_present -- rc 0 when a file of the private alerts is on this host:
# the heartbeat timer or service unit, the installed runner, the config dir
# /etc/telcoin/alerts, the runner's state dir or the service-state file
# /run/telcoin/heartbeat-service; rc 1 when none is. Reads only.
rm_alerts_present() {
    local r="$TN_RM_ROOT" p
    for p in /etc/systemd/system/telcoin-heartbeat.timer /etc/systemd/system/telcoin-heartbeat.service \
             /usr/local/libexec/telcoin/tn-heartbeat /etc/telcoin/alerts \
             /var/lib/private/telcoin-heartbeat /var/lib/telcoin-heartbeat \
             /run/telcoin/heartbeat-service; do
        if [[ -e "${r}${p}" || -L "${r}${p}" ]]; then
            return 0
        fi
    done
    return 1
}

# remove_alerts -- tear down the private alerts setup-alerts.sh installs, the
# way setup-alerts.sh --disable does: the timer disabled and stopped, the
# service stopped, its state cleaned (systemctl clean, then the state dir and
# its link removed when they are still there), the targets file shredded (it
# holds the push URLs, as does a writer's .tn.* temp copy), the env file, the
# config dir, both units, the runner and the service-state file the unit's
# ExecStartPre= writes in /run/telcoin removed (never /run/telcoin itself, which
# holds the update lock), systemd reloaded, and
# ENABLE_ALERTS=false written to .node-meta while that file is still here (best
# effort). It ends with the hint to pause the monitor. The callers run it before
# the node stops, so the heartbeat never pushes the planned stop as a failure.
# Fixed paths under TN_RM_ROOT and no lib/alerts.sh call: it works on a host
# whose updater installed this script and not that library. Says and does
# nothing when no alerts file is here (rm_alerts_present). Always returns 0.
remove_alerts() {
    local r="$TN_RM_ROOT" sd ad meta
    rm_alerts_present || return 0
    sd="${r}/etc/systemd/system"
    ad="${r}/etc/telcoin/alerts"
    rm_baseline_say step "Removing private alerts (telcoin-heartbeat)"
    systemctl disable --now telcoin-heartbeat.timer >/dev/null 2>&1 || true
    systemctl stop telcoin-heartbeat.service >/dev/null 2>&1 || true
    systemctl clean --what=state telcoin-heartbeat.service >/dev/null 2>&1 || true
    _rm_dir "${r}/var/lib/private/telcoin-heartbeat"
    _rm_dir "${r}/var/lib/telcoin-heartbeat"
    if [[ -d "$ad" && ! -L "$ad" ]]; then
        _rm_shred "${ad}/targets" "${ad}/".tn.*
        rm -f -- "${ad}/alerts.env" 2>/dev/null || true
        rmdir -- "$ad" 2>/dev/null || true
    elif [[ -L "$ad" ]]; then
        rm -f -- "$ad" 2>/dev/null || true
    fi
    rm -f -- "${sd}/telcoin-heartbeat.timer" "${sd}/telcoin-heartbeat.service" \
             "${r}/usr/local/libexec/telcoin/tn-heartbeat" \
             "${r}/run/telcoin/heartbeat-service" "${r}/run/telcoin/heartbeat-service.tmp" 2>/dev/null || true
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl reset-failed telcoin-heartbeat.service >/dev/null 2>&1 || true
    meta="$(tn_resolve_config_dir 2>/dev/null)" || meta=""
    meta="${meta:+${meta}/.node-meta}"
    if [[ -n "$meta" && -f "$meta" && ! -L "$meta" ]]; then
        meta_set ENABLE_ALERTS false "$meta" >/dev/null 2>&1 || true
    fi
    rm_baseline_say log "Pause or delete this node's monitor: a push monitor alerts on silence."
    return 0
}

# =============================================================================
# REMOVE THE ENCRYPTED KEY BACKUP (telcoin-key-backup of setup-backup.sh)
# =============================================================================

# rm_key_backup_present -- rc 0 when a unit of the encrypted key backup
# (telcoin-key-backup.service, .path or .timer) is installed here; rc 1 when
# none is. Reads only.
rm_key_backup_present() {
    local u f
    for u in service path timer; do
        f="${TN_RM_ROOT}/etc/systemd/system/telcoin-key-backup.${u}"
        if [[ -e "$f" || -L "$f" ]]; then
            return 0
        fi
    done
    return 1
}

# rm_key_backup_ours DIR... -- rc 0 when the key backup reads files this removal
# takes: /etc/telcoin/backup/backup.env says ROLE validator or observer and its
# DATA_DIR (default /var/lib/telcoin) is one of the data dirs DIR... or lies
# under one, or ROLE gateway while a worker gateway is installed (remove_gateway
# takes it with the node). rc 1 otherwise, with RM_KB_KEPT set to the reason.
# rc 2 when backup.env does not say: it is missing, a symlink, without exactly
# one known ROLE, or sets DATA_DIR more than once (the backup cannot run without
# it either). RM_KB_ROLE is the ROLE read ("" with rc 2). Reads only.
RM_KB_KEPT=""
RM_KB_ROLE=""
rm_key_backup_ours() {
    local env role dir d rc=0
    RM_KB_KEPT=""
    RM_KB_ROLE=""
    env="${TN_RM_ROOT}/etc/telcoin/backup/backup.env"
    [[ -f "$env" && ! -L "$env" ]] || return 2
    role="$(meta_get ROLE "$env" 2>/dev/null)" || return 2
    case "$role" in
        validator|observer) RM_KB_ROLE="$role" ;;
        gateway)
            RM_KB_ROLE=gateway
            rm_gateway_present && return 0
            RM_KB_KEPT="it backs up a worker gateway (role gateway), and none is installed here"
            return 1
            ;;
        *) return 2 ;;
    esac
    dir="$(meta_get DATA_DIR "$env" 2>/dev/null)" || rc=$?
    [[ $rc -ne 2 ]] || return 2
    [[ -n "$dir" ]] || dir=/var/lib/telcoin
    dir="${dir%/}"
    for d in "$@"; do
        d="${d%/}"
        [[ -n "$d" ]] || continue
        case "${TN_RM_ROOT}${dir}" in
            "$d"|"$d"/*) return 0 ;;
        esac
    done
    RM_KB_KEPT="it backs up ${dir} (role ${role}), not this node's data dir"
    return 1
}

# remove_key_backup WHAT SELF DIR... -- turn off the encrypted key backup
# setup-backup.sh installs where this run removes the files it reads, before
# they go: what setup-backup.sh disable does (its bk_disable, from lib/backup.sh
# beside this script, in a subshell; setup-backup.sh itself would wait for the
# update lock this run holds). Uploaded archives are not touched, and
# rclone.conf stays as disable leaves it (the key removal takes it with
# /etc/telcoin). A removal calls it twice. WHAT "gateway", before remove_gateway,
# acts on a backup of the worker gateway (ROLE gateway) and resets RM_KB_STAYS.
# WHAT "keys", right before the node keys under the data dirs DIR... go, or
# "kept" where they stay, acts on every other backup: it goes only with "keys".
# SELF is the node unit removed in this run ("" for none). Nothing is said or
# done without a backup unit (rm_key_backup_present). The backup stays, said,
# when it reads other files (rm_key_backup_ours), with "kept" when it reads
# these keys (they stay, and it goes on backing them up), or with "keys" when
# backup.env does not say what it reads while a node unit other than SELF
# remains; RM_KB_STAYS is then true (rm_key_backup_lost). With "kept" and a
# backup.env that does not say, it stays and nothing is said. Without
# setup-backup.sh or its library here, or when bk_disable fails or ends any
# other way (a signal, an error in the library), the output gives the command.
# Always returns 0.
RM_KB_STAYS=false
remove_key_backup() {
    local what="${1:-}" self="${2:-}" lib="${SCRIPT_DIR}/lib" rc=0
    [[ $# -gt 0 ]] && shift
    [[ $# -gt 0 ]] && shift
    [[ "$what" != "gateway" ]] || RM_KB_STAYS=false
    rm_key_backup_present || return 0
    rm_key_backup_ours "$@" || rc=$?
    if [[ "$what" == "gateway" ]]; then
        [[ "$RM_KB_ROLE" == "gateway" ]] || return 0
    elif [[ "$RM_KB_ROLE" == "gateway" ]]; then
        return 0
    fi
    if [[ $rc -eq 1 ]]; then
        rm_baseline_say log "Encrypted key backup kept: ${RM_KB_KEPT}"
        RM_KB_STAYS=true
        return 0
    fi
    if [[ "$what" == "kept" ]]; then
        if [[ $rc -eq 0 ]]; then
            rm_baseline_say log "Encrypted key backup kept: the node keys stay and it goes on backing them up; turn it off with: sudo bash setup-backup.sh disable --yes"
            RM_KB_STAYS=true
        fi
        return 0
    fi
    if [[ $rc -eq 2 && -n "$(other_node_unit_files "$self")" ]]; then
        rm_baseline_say log "Encrypted key backup kept: another node unit remains here, and /etc/telcoin/backup/backup.env does not say which node it backs up"
        RM_KB_STAYS=true
        return 0
    fi
    rc=0
    if [[ -f "${SCRIPT_DIR}/setup-backup.sh" && -f "${lib}/backup.sh" && -f "${lib}/tn-key-backup.sh" ]]; then
        if [[ "$RM_JSON" == "true" ]]; then
            json_event step "Removing the encrypted key backup (telcoin-key-backup)"
        fi
        # shellcheck source=lib/backup.sh
        ( source "${lib}/backup.sh" && declare -F bk_disable >/dev/null 2>&1 || exit 3
          kb_rc=0
          bk_disable || kb_rc=$?
          # bk_disable printed the warning of a directory it kept because
          # something it did not install is in it, the archives among them;
          # with --json its output goes to stderr.
          if [[ -n "${BK_KEPT:-}" && "$RM_JSON" == "true" ]]; then
              json_event warn "$BK_KEPT"
          fi
          [[ $kb_rc -ne 0 ]] || exit 0
          rm_baseline_say warn "The encrypted key backup was not removed completely (${BK_ERR}); finish with: sudo bash setup-backup.sh disable --yes"
          exit 2 ) || rc=$?
    else
        rc=3
    fi
    if [[ $rc -eq 3 ]]; then
        rm_baseline_say warn "setup-backup.sh or its library is not beside this script, so the encrypted key backup stays on and fails on every run once this node's keys are gone; run update-scripts.sh, then: sudo bash setup-backup.sh disable --yes"
    elif [[ $rc -eq 0 && "$RM_JSON" == "true" ]]; then
        json_event log "Encrypted key backup removed; the uploaded archives are not touched"
    elif [[ $rc -ne 0 && $rc -ne 2 ]]; then
        # Ended without its own word: a signal, or an error in the library.
        rm_baseline_say warn "The encrypted key backup was not removed completely (exit ${rc}); finish with: sudo bash setup-backup.sh disable --yes"
    fi
    return 0
}

# rm_key_backup_lost -- at the end of a removal: when remove_key_backup kept the
# backup on (RM_KB_STAYS) and its units remain but backup.env is gone (the key
# removal took /etc/telcoin), say that every run fails and give the command that
# sets it up again. Says nothing otherwise. Always returns 0.
rm_key_backup_lost() {
    local env="${TN_RM_ROOT}/etc/telcoin/backup/backup.env"
    [[ "$RM_KB_STAYS" == "true" ]] || return 0
    rm_key_backup_present || return 0
    [[ ! -e "$env" && ! -L "$env" ]] || return 0
    rm_baseline_say warn "The encrypted key backup stays on, but its settings in /etc/telcoin/backup (backup.env, recipients, rclone.conf) went with /etc/telcoin, so each run fails; set it up again with the options it had: sudo bash setup-backup.sh enable ... --yes"
    return 0
}

# =============================================================================
# REMOVE THE WORKER GATEWAY (telcoin-gateway.service of setup-gateway.sh)
# =============================================================================

# rm_gateway_present -- rc 0 when a file of the worker gateway is on this host:
# its unit /etc/systemd/system/telcoin-gateway.service or its directory
# /etc/telcoin/gateway (gateway.meta); rc 1 when neither is. Reads only.
rm_gateway_present() {
    local r="$TN_RM_ROOT" p
    for p in /etc/systemd/system/telcoin-gateway.service /etc/telcoin/gateway; do
        if [[ -e "${r}${p}" || -L "${r}${p}" ]]; then
            return 0
        fi
    done
    return 1
}

# rm_etc_telcoin_leftover -- rc 0 when /etc/telcoin is here and is a node's: a
# symlink or a file there, an empty directory, or a directory holding any entry
# other than gateway (the worker gateway's own directory, which a host without
# a node has too); rc 1 when it is absent or holds only gateway. Reads only.
rm_etc_telcoin_leftover() {
    local d="${TN_RM_ROOT}/etc/telcoin" e
    [[ -e "$d" || -L "$d" ]] || return 1
    [[ -d "$d" && ! -L "$d" ]] || return 0
    for e in "$d"/* "$d"/.[!.]* "$d"/..?*; do
        [[ -e "$e" || -L "$e" ]] || continue
        [[ "${e##*/}" != "gateway" ]] || continue
        return 0
    done
    [[ ! -e "${d}/gateway" && ! -L "${d}/gateway" ]]
}

# rm_gateway_pointer -- the line for a host with a worker gateway and no node:
# this script removes the gateway only with a node, setup-gateway.sh removes it
# on its own.
rm_gateway_pointer() {
    rm_baseline_say log "A worker gateway is installed here and this script leaves it in place; remove it with: sudo bash setup-gateway.sh --remove"
}

# rm_gateway_same_host -- rc 0 when /etc/telcoin/gateway/gateway.meta says, on
# exactly one line, MODE=same-host (the gateway fronts a node of this host); rc 1
# for MODE=standalone, a meta that cannot be read, or no MODE line. Reads only.
rm_gateway_same_host() {
    local f="${TN_RM_ROOT}/etc/telcoin/gateway/gateway.meta" line mode="" n=0
    [[ -f "$f" && -r "$f" && ! -L "$f" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            MODE=*) mode="${line#MODE=}"; n=$((n + 1)) ;;
        esac
    done < "$f"
    [[ "$n" -eq 1 && "$mode" == "same-host" ]]
}

# remove_gateway -- tear down the worker gateway setup-gateway.sh installs, the
# way setup-gateway.sh --remove does except for its Caddy step: the unit
# telcoin-gateway.service disabled and stopped, its unit file removed, the
# container telcoin-gateway removed when docker is installed, /etc/telcoin/gateway
# removed, systemd reloaded and the unit's failed state reset. The image stays
# (the output names it, from gateway.meta IMAGE). The Caddy site is not changed:
# when /etc/caddy/Caddyfile still holds the gateway block, the output gives the
# install-caddy.sh command that removes it. The callers run it next to
# remove_alerts, before the node (the gateway's upstream) stops.
# Fixed paths under TN_RM_ROOT and no lib/gateway.sh call: it works on a host
# whose updater installed this script and not that library. Says and does
# nothing when no gateway file is here (rm_gateway_present). With "node" (a node
# unit is removed in this run) it removes any gateway; without it, only one whose
# gateway.meta says MODE=same-host (rm_gateway_same_host): a gateway that runs
# on its own, or whose MODE cannot be read, is left whole and the output points
# at setup-gateway.sh --remove. When .node-meta says RPC_ADVERTISED_VIA=gateway,
# the output says that node-info.yaml still advertises the gateway (the keys are
# kept: they still match the record). Always returns 0.
remove_gateway() {
    local r="$TN_RM_ROOT" gd unit cf img="" line nm via="" url=""
    rm_gateway_present || return 0
    if [[ "${1:-}" != "node" ]] && ! rm_gateway_same_host; then
        rm_gateway_pointer
        return 0
    fi
    gd="${r}/etc/telcoin/gateway"
    unit="${r}/etc/systemd/system/telcoin-gateway.service"
    cf="${r}/etc/caddy/Caddyfile"
    if [[ -f "${gd}/gateway.meta" && -r "${gd}/gateway.meta" && ! -L "${gd}/gateway.meta" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            case "$line" in
                IMAGE=*) img="${line#IMAGE=}"; break ;;
            esac
        done < "${gd}/gateway.meta"
    fi
    rm_baseline_say step "Removing the worker gateway (telcoin-gateway)"
    systemctl disable --now telcoin-gateway.service >/dev/null 2>&1 || true
    systemctl stop telcoin-gateway.service >/dev/null 2>&1 || true
    rm -f -- "$unit" 2>/dev/null || true
    if command -v docker >/dev/null 2>&1; then
        docker rm -f telcoin-gateway >/dev/null 2>&1 || true
    fi
    _rm_dir "$gd"
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl reset-failed telcoin-gateway.service >/dev/null 2>&1 || true
    if [[ -n "$img" ]]; then
        rm_baseline_say log "The worker gateway image is kept: ${img} (remove it with: docker image rm ${img})"
    else
        rm_baseline_say log "The worker gateway image is kept (docker image ls lists it)"
    fi
    if [[ -f "$cf" ]] && grep -qF '# >>> tn-gateway >>>' "$cf" 2>/dev/null; then
        rm_baseline_say warn "The Caddyfile still holds the worker gateway's site; remove it with: sudo bash install-caddy.sh --phase gateway-disable"
    fi
    nm="$(tn_resolve_config_dir)/.node-meta"
    if [[ -f "$nm" ]]; then
        via="$(rm_meta_get RPC_ADVERTISED_VIA "$nm" 2>/dev/null)" || via=""
        url="$(rm_meta_get PUBLIC_RPC_URL "$nm" 2>/dev/null)" || url=""
    fi
    if [[ "$via" == "gateway" ]]; then
        rm_baseline_say warn "node-info.yaml still advertises ${url:-the gateway URL} as this node's RPC; once the node runs again, clear it with: sudo bash install-caddy.sh --phase rpc-unadvertise (or enable a gateway at that URL again)"
    fi
    return 0
}

# =============================================================================
# REMOVE A NODE  (drives the unit/container/dir teardown from the resolvers)
# =============================================================================

# Tear down a SINGLE installed node unit and everything tied to it: the private
# alerts, the encrypted key backup (when it reads files this run removes) and the worker gateway
# (before the node stops; the gateway's image is kept), the systemd unit, the docker container (when
# the install method is docker), chain data, keys/config, the host-wide testnet
# add-ons, shared components, and the service user. $1 is the unit base name
# (the new "telcoin" unit or a legacy unit name) discovered by
# detect_node_installs; its dirs come from the resolvers.
# Prunes the unit from INSTALLED_UNITS so a follow-on remove_shared_components
# sees the correct remaining count.
remove_node_unit() {
    local unit="$1"
    local idx is_docker svc_user svc_group
    if unit_blocked "$unit"; then
        print_error "Not removing ${unit}: its .node-meta sets a key more than once (see above). Nothing was changed."
        return 1
    fi
    is_docker=false
    svc_user=""
    svc_group=""
    if idx="$(unit_index "$unit")"; then
        is_docker="${UNIT_DOCKER[$idx]:-false}"
        svc_user="${UNIT_USER[$idx]:-}"
        svc_group="${UNIT_GROUP[$idx]:-}"
    fi
    # The account the node keys are shredded as: the unit's service account, or
    # the configured default when none is recorded or the unit runs as root.
    local key_user="$svc_user" key_group="$svc_group"
    [[ -n "$key_user" && "$key_user" != "root" ]] || key_user="${SERVICE_USER:-telcoin}"
    [[ -n "$key_group" && "$key_group" != "root" ]] || key_group="${SERVICE_GROUP:-telcoin}"

    # The private alerts go before the node stops, so the heartbeat does not
    # push the stop as a failure; the worker gateway goes with them, before its
    # upstream stops. The encrypted key backup goes before the files it reads,
    # so no run of it starts on their removal: a backup of the gateway here, a
    # backup of the node keys in remove_keys once DELETE is typed.
    remove_alerts
    remove_key_backup gateway "$unit"
    remove_gateway node

    # Stop service
    stop_and_disable_service "$unit"

    # Docker container if applicable. The container shares the unit's base name
    # (new install: telcoin; legacy: telcoin-<role>); confirm via the resolver,
    # then attempt removal by that name and guard the shared image.
    if [[ "$is_docker" == "true" ]]; then
        local ctr
        ctr="$(tn_resolve_container 2>/dev/null || echo "$unit")"
        remove_docker_container "$ctr" "$unit"
    fi

    # Chain data, then the keys (separate explicit confirmation). Both run before
    # the service account is removed: the node keys are shredded as that account.
    remove_chain_data "$key_user" "$key_group"
    remove_keys "$key_user" "$key_group" "$unit"

    # Testnet add-ons (Alloy log shipper + WireGuard admin overlay)
    remove_testnet_addons

    # Shared components
    remove_shared_components

    # Service user
    remove_service_user "$svc_user" "$svc_group" "$unit"
    rm_key_backup_lost

    echo ""
    print_ok "Node removal complete (${unit})"

    # Prune from the installed set so remaining-node accounting stays correct.
    forget_unit "$unit"

    report_orphaned_groups

    # Offer to also remove the web UI (warn if a sibling node still uses it).
    offer_ui_removal "$unit"
}

# Interactive entry point: confirm, then tear down every installed node unit
# (the new telcoin unit AND any legacy unit still present). Iterates a snapshot
# of INSTALLED_UNITS so the prune inside remove_node_unit doesn't disturb the loop.
remove_all_nodes() {
    print_header "Remove Telcoin Node"

    print_warn "This will remove the Telcoin node(s) from this server."
    echo ""

    if ! confirm "Proceed with node removal?"; then
        print_info "Cancelled -- no changes made."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    if ! rm_take_lock; then
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    echo ""

    local -a targets=(${INSTALLED_UNITS[@]+"${INSTALLED_UNITS[@]}"})
    local unit
    for unit in ${targets[@]+"${targets[@]}"}; do
        remove_node_unit "$unit"
    done

    echo ""
    read -r -p "  Press Enter to return to menu..."
}

# =============================================================================
# WIPE CHAIN DATA ONLY
# =============================================================================

wipe_chain_data_only() {
    print_header "Wipe Chain Data Only"

    print_info "This removes chain database only -- keeps keys, config and service."
    print_info "The node will resync from scratch when restarted."
    echo ""

    # One node per VM is the norm, but a legacy unit may coexist -- offer each
    # installed unit individually so the operator confirms per node. Units come
    # from detect_node_installs (driven by tn_all_node_services).
    local unit ddir
    for unit in ${INSTALLED_UNITS[@]+"${INSTALLED_UNITS[@]}"}; do
        print_warn "This will wipe all chain data (${unit}). The node will resync."
        if confirm "Wipe chain data for ${unit}?"; then
            if ! ddir="$(detect_data_dir)" || [[ -z "$ddir" ]]; then
                print_error "Chain data for ${unit} not wiped: the data directory is unknown."
                continue
            fi
            rm_take_lock || break
            wait_for_service_stopped "$unit"
            rm -rf "${ddir}/db"
            systemctl start "$unit" 2>/dev/null || true
            print_ok "Chain data wiped -- node restarted (${unit})"
        fi
        echo ""
    done

    read -r -p "  Press Enter to return to menu..."
}

# =============================================================================
# MAIN MENU
# =============================================================================

# =============================================================================
# CUSTOM / NON-STANDARD INSTALL SCAN
#
# Finds Telcoin nodes NOT installed by these scripts (manual installs, dev
# deployments, docker containers in other locations). Read-only by default;
# offers removal ONLY for the well-identified, reversible items (custom systemd
# services + docker containers). Data dirs / binaries / processes are REPORTED
# with the exact manual command -- never auto-deleted, never killed -- because
# name-matching is too loose to safely rm -rf and killing a node mid-write
# corrupts the DB. Everything is timeout-guarded so it can't hang on a bad mount.
# =============================================================================

# 0 (true) if a path belongs to the standard install or the deployment tooling
# itself (these scripts, the UI, the updater) -- i.e. NOT a custom item.
custom_is_excluded_path() {
    local p="$1"
    case "$p" in
        /opt/telcoin|/opt/telcoin/*|/opt/telcoin-source|/opt/telcoin-source/*) return 0 ;;
        /var/lib/telcoin|/var/lib/telcoin/*) return 0 ;;
        /etc/telcoin|/etc/telcoin/*) return 0 ;;
        /var/log/telcoin|/var/log/telcoin/*) return 0 ;;
        /opt/telcoin-ui|/opt/telcoin-ui/*|/opt/telcoin-ui-update|/opt/telcoin-ui-update/*) return 0 ;;
        *telcoin-node-scripts*|*tn-node-deployment*) return 0 ;;   # the scripts themselves
        "${SCRIPT_DIR}"|"${SCRIPT_DIR}"/*) return 0 ;;
    esac
    # Exclude the installed node's own data dir (standard, even if on a custom
    # drive). The resolver yields the single unified/legacy dir for this VM.
    local dd
    dd="$(detect_data_dir 2>/dev/null)" || dd=""
    if [[ -n "$dd" ]] && [[ "$p" == "$dd" || "$p" == "$dd"/* ]]; then
        return 0
    fi
    return 1
}

# 0 (true) if a unit/container BASE name belongs to a node this tooling manages
# (the new telcoin unit, either legacy unit, or the Node Manager UI) and so must
# not be reported as a "custom" install. The node names come from
# tn_all_node_services so no legacy literal is hardcoded here.
# custom_container_lines -- every container (name, image, status; tab separated)
# that runs a node image of the testnet repositories, the legacy testnet image,
# the ghcr.io packages the mainnet and testnet releases are published to
# (tn-mainnet, tn-testnet), the dev package devnet nodes run from (tn-dev) or the
# old single ghcr.io package, whatever its name; scan_custom_installs offers each
# one for removal and asks first.
custom_container_lines() {
    timeout -k 2 5 docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null \
        | grep -E 'telcoin-network/tn-public|/tn-public/|-adiri|ghcr\.io/telcoin-association/(telcoin-network|tn-mainnet|tn-testnet|tn-dev)' || true  # network-gated: image repositories of every network; the scan reads only and each removal asks first
}

custom_is_managed_name() {
    local name="$1" n
    [[ "$name" == "telcoin-ui" ]] && return 0
    # the worker gateway (unit and container telcoin-gateway): setup-gateway.sh
    # manages it, and its image is a tn-public one the scan would match
    [[ "$name" == "telcoin-gateway" ]] && return 0
    while IFS= read -r n; do
        [[ -z "$n" ]] && continue
        [[ "$name" == "$n" ]] && return 0
    done < <(tn_all_node_services)
    return 1
}

scan_custom_installs() {
    print_header "Scan for non-standard / custom installs"
    print_info "Read-only scan for Telcoin nodes NOT installed by these scripts"
    print_info "(manual installs, dev deployments, docker containers elsewhere)."
    echo ""
    local found=false

    # --- Custom systemd services (offer removal) ---------------------------
    # Collect first, THEN prompt. A `confirm` inside `while read < <(...)` reads
    # from the process-substitution stream (not the terminal), so the prompt is
    # skipped at EOF -- the matches go into an array and we iterate that instead.
    local svc svcname
    local -a custom_svcs=()
    while IFS= read -r svc; do
        [[ -z "$svc" ]] && continue
        svcname=$(basename "$svc")
        # Skip the units this tooling manages (telcoin / legacy / UI).
        custom_is_managed_name "${svcname%.service}" && continue
        custom_svcs+=("$svc")
    done < <(grep -rlE 'telcoin-network|/tn-public' /etc/systemd/system/*.service 2>/dev/null || true)
    for svc in ${custom_svcs[@]+"${custom_svcs[@]}"}; do
        svcname=$(basename "$svc")
        found=true
        print_warn "[CUSTOM] Service: ${svcname}  (${svc})"
        if confirm "  Stop, disable and remove ${svcname}?"; then
            systemctl stop "$svcname" 2>/dev/null || true
            systemctl disable "$svcname" 2>/dev/null || true
            rm -f "$svc"
            systemctl daemon-reload
            print_ok "  Removed ${svcname}"
        fi
    done

    # --- Custom docker containers (offer removal) --------------------------
    if command -v docker >/dev/null 2>&1; then
        local cline cname cimage cstatus
        local -a custom_ctrs=()
        while IFS= read -r cline; do
            [[ -z "$cline" ]] && continue
            cname=${cline%%$'\t'*}
            # Skip the containers this tooling manages (telcoin / legacy names).
            custom_is_managed_name "$cname" && continue
            custom_ctrs+=("$cline")
        done < <(custom_container_lines)
        for cline in ${custom_ctrs[@]+"${custom_ctrs[@]}"}; do
            IFS=$'\t' read -r cname cimage cstatus <<< "$cline"
            found=true
            print_warn "[CUSTOM] Docker container: ${cname}  (image: ${cimage}; ${cstatus})"
            if confirm "  Stop and remove container ${cname}?"; then
                docker stop "$cname" >/dev/null 2>&1 || true
                docker rm "$cname" >/dev/null 2>&1 || true
                print_ok "  Removed container ${cname}"
            fi
        done
    fi

    # --- Custom data directories (REPORT ONLY) -----------------------------
    # Name-match telcoin* dirs, but only flag ones that actually look like node
    # data (a node-info.yaml / db / genesis / node-keys inside) -- so a service
    # user's home dir (e.g. /home/telcoin1) isn't mis-reported as chain data.
    local d
    while IFS= read -r d; do
        [[ -z "$d" ]] && continue
        custom_is_excluded_path "$d" && continue
        [[ -f "${d}/node-info.yaml" || -d "${d}/db" || -d "${d}/genesis" || -d "${d}/node-keys" ]] || continue
        found=true
        print_warn "[CUSTOM] Data directory: ${d}"
        print_info  "  Remove manually if unwanted:  sudo rm -rf '${d}'"
    done < <(timeout -k 2 8 find /mnt /opt /data /srv /home -maxdepth 4 \
                  -type d -name 'telcoin*' -prune -print 2>/dev/null || true)

    # --- Custom binaries (REPORT ONLY) -------------------------------------
    local b
    while IFS= read -r b; do
        [[ -z "$b" ]] && continue
        custom_is_excluded_path "$b" && continue
        found=true
        print_warn "[CUSTOM] Binary: ${b}"
        print_info  "  Remove manually if unwanted:  sudo rm -f '${b}'"
    done < <(timeout -k 2 8 find /usr/local/bin /usr/bin /opt /srv /home -maxdepth 5 \
                  -type f -name 'telcoin-network' 2>/dev/null || true)

    # --- Unmanaged processes (REPORT ONLY -- never killed) -----------------
    local pid cmd cg n managed
    while read -r pid cmd; do
        [[ -z "$pid" ]] && continue
        # Skip anything owned by a known systemd unit or by docker/containerd
        # (a managed docker node's process lives under docker's cgroup, and is
        # already covered by the container scan above).
        cg=$(cat "/proc/${pid}/cgroup" 2>/dev/null || true)
        case "$cg" in
            *docker*|*containerd*) continue ;;
        esac
        # Skip cgroups owned by a unit this tooling manages (telcoin / legacy).
        managed=false
        while IFS= read -r n; do
            [[ -z "$n" ]] && continue
            [[ "$cg" == *"$n"* ]] && { managed=true; break; }
        done < <(tn_all_node_services)
        [[ "$managed" == "true" ]] && continue
        found=true
        print_warn "[CUSTOM] Unmanaged process: PID ${pid}"
        print_info  "  ${cmd}"
        print_info  "  Stop it via its own service/container -- do not kill a node mid-write."
    done < <(pgrep -a telcoin-network 2>/dev/null || true)

    echo ""
    if [[ "$found" == "false" ]]; then
        print_ok "No non-standard / custom Telcoin installs found."
    else
        print_info "Services and containers above could be removed here; data dirs,"
        print_info "binaries and processes were reported only -- act on them deliberately"
        print_info "with the commands shown."
    fi
    echo ""
    read -r -p "  Press Enter to continue..."
}

main_menu() {
    while true; do
        # Cosmetic: with TERM unset or unusable `clear` fails, which must not end
        # the run under set -e.
        clear 2>/dev/null || true
        detect_node_installs
        print_header "Telcoin Network -- Node Removal  v${SCRIPT_VERSION}"
        show_detected

        # One node per VM is the norm, so a single set of actions covers it. If a
        # legacy unit happens to coexist with the new one, "Remove node" tears down
        # every installed unit (remove_all_nodes iterates them all).
        if [[ ${#INSTALLED_UNITS[@]} -eq 0 ]]; then
            exit 0
        fi

        echo "  What would you like to do?"
        echo ""
        if [[ ${#INSTALLED_UNITS[@]} -gt 1 ]]; then
            echo "  1) Remove all detected Telcoin nodes"
        else
            echo "  1) Remove the Telcoin node"
        fi
        echo "  2) Wipe chain data only (keeps keys and config)"
        echo "  s) Scan for non-standard / custom installs"
        echo "  3) Exit"
        echo ""
        local choice
        if ! read -r -p "  Enter choice [1-3 or s]: " choice; then
            # stdin is closed: no answer can come, so leave instead of looping.
            echo ""
            exit 0
        fi
        # The actions are best effort: a step that fails is reported and the rest
        # of the teardown still runs. errexit is off while an action runs and back
        # on for the menu.
        case "$choice" in
            1) set +e; remove_all_nodes; set -e ;;
            2) set +e; wipe_chain_data_only; set -e ;;
            s|S) set +e; scan_custom_installs; set -e ;;
            3) echo ""; print_info "Exiting."; exit 0 ;;
            *) print_warn "Please enter 1-3 or s." ;;
        esac
    done
}

# =============================================================================
# MAIN
# =============================================================================

# =============================================================================
# JSON / NON-INTERACTIVE MODE
#
# Reached only via `--json` (the interactive default is completely unaffected).
# Used by the Telcoin Node Manager UI through the root-owned telcoin-ui-helper.
# DESTRUCTIVE: requires --yes, and the server gates it behind a typed "DELETE"
# confirmation. Scope is cumulative:
#   service -> remove the private alerts, the encrypted key backup of the
#              worker gateway and the
#              worker gateway (remove_alerts, remove_key_backup,
#              remove_gateway, before the node stops; the gateway image is
#              kept), then stop+disable+rm unit, its old backups (shredded) and
#              drop-in dir (+ docker container); a key backup of this node's
#              keys stays, said
#   data    -> service + remove the chain data: everything under the data dir
#              except node-keys, which stays
#   keys    -> data + the encrypted key backup of this node's keys first, then
#              shred the node keys and passphrase files, remove the data
#              dir, config/.node-meta,
#              the service account, the log-reader group and, when no other
#              node unit is installed, the shared host files
#              (remove_node_host_files)
# A key set more than once in .node-meta stops every scope before any change.
# When the unit file is already gone (an earlier run stopped part way, or ran
# with a smaller scope), a run continues as long as the node left files behind
# (rm_leftovers_present), does what its scope still needs and ends with the
# usual "done" event; with nothing left it reports "no node installed". A host
# with a worker gateway and no node gets a "log" event pointing at
# setup-gateway.sh --remove before that error, and nothing is removed.
#
#   remove-node.sh --json --remove <observer|validator> --scope <service|data|keys> --yes
#
# <observer|validator> is the Node Manager UI's slot name, not a role. Either
# value removes the single installed node; the role is decided on-chain.
# =============================================================================

JSON_REMOVE_TYPE=""
JSON_REMOVE_SCOPE=""
JSON_YES=false
JSON_REMOVE_UI=false

json_setup_fds() {
    exec 3>&1   # fd3 = original stdout: JSON is written here
    exec 1>&2   # stdout now aliases stderr: print_* output is benign noise
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/ }"; s="${s//$'\r'/ }"; s="${s//$'\t'/ }"
    printf '%s' "$s"
}

json_emit() { printf '%s\n' "$1" >&3; }
json_event() { json_emit "{\"event\":\"${1}\",\"msg\":\"$(json_escape "${2:-}")\"}"; }

json_remove() {
    local slot="$1" scope="$2"
    # The token is the UI slot name, not a role. It is still validated so a typo
    # fails loudly, but it is never compared with the .node-meta NODE_TYPE: that
    # value is only a default-view hint, and the role is decided on-chain.
    case "$slot" in observer|validator) ;; *) json_event error "invalid node slot: ${slot}"; return 1 ;; esac
    case "$scope" in service|data|keys) ;; *) json_event error "invalid scope: ${scope}"; return 1 ;; esac

    # Resolve the actually-installed node (unified telcoin unit, or a legacy unit)
    # instead of assuming telcoin-<slot>. One node per VM, so whichever slot the
    # UI sends, this is the node to remove.
    # With no unit file left (an earlier removal stopped part way, or ran with a
    # smaller scope), the removal continues as long as the node left files
    # behind (rm_leftovers_present); svc is then empty.
    local svc="" unit=""
    if svc="$(tn_resolve_service)"; then
        unit="${TN_RM_ROOT}/etc/systemd/system/${svc}.service"
    else
        svc=""
        # A gateway that runs on its own is never removed here, and the node's
        # leftovers stay with it (removing them would take its files too).
        if rm_gateway_present && ! rm_gateway_same_host; then
            rm_gateway_pointer
            if rm_leftovers_present; then
                json_event error "no node installed (the files a node left here are kept while a worker gateway that runs on its own is installed: remove the gateway first, then run this again)"
            else
                json_event error "no node installed"
            fi
            return 1
        fi
        if ! rm_leftovers_present; then
            if rm_gateway_present; then
                rm_gateway_pointer
            fi
            json_event error "no node installed"
            return 1
        fi
    fi

    # Read .node-meta BEFORE anything is removed. It is authoritative for the
    # install method, the service user/group and the data dir; a key set more
    # than once stops the removal here, with nothing changed.
    local meta method="" svc_user="" svc_group="" dup=""
    meta="$(tn_resolve_config_dir)/.node-meta"
    if [[ -f "$meta" ]]; then
        method="$(rm_meta_get INSTALL_METHOD "$meta")" || dup=INSTALL_METHOD
        svc_user="$(rm_meta_get HOST_SERVICE_USER "$meta")" || dup=HOST_SERVICE_USER
        svc_group="$(rm_meta_get HOST_SERVICE_GROUP "$meta")" || dup=HOST_SERVICE_GROUP
        rm_meta_get DATA_DIR "$meta" >/dev/null || dup=DATA_DIR
    fi
    if [[ -n "$dup" ]]; then
        json_event error "${dup} is set more than once in ${meta}; keep one line and run this again (nothing was removed)"
        return 1
    fi

    # Docker when .node-meta says so; fall back to the legacy inline `docker run`
    # in the unit.
    local is_docker=false
    if [[ "$method" == "docker" ]] || grep -q "docker run" "$unit" 2>/dev/null; then
        is_docker=true
    fi

    # The service user/group, so a 'keys' (full) removal can clean up the account
    # instead of orphaning it. The unit's User=/Group= is the fallback (but docker
    # units run as root, so ignore root and use the default service name).
    [[ -z "$svc_user" ]]  && svc_user=$(grep '^User=' "$unit" 2>/dev/null | cut -d= -f2- || true)
    [[ -z "$svc_group" ]] && svc_group=$(grep '^Group=' "$unit" 2>/dev/null | cut -d= -f2- || true)
    [[ -z "$svc_user"  || "$svc_user"  == "root" ]] && svc_user="${SERVICE_USER:-telcoin}"
    [[ -z "$svc_group" || "$svc_group" == "root" ]] && svc_group="${SERVICE_GROUP:-telcoin}"

    # Resolve the data dir from .node-meta BEFORE it (and the meta) get removed,
    # so a custom data drive is cleaned up instead of orphaned.
    local data_dir
    if ! data_dir="$(detect_data_dir)" || [[ -z "$data_dir" ]]; then
        json_event error "the data directory is unknown (nothing was removed)"
        return 1
    fi

    # No update or other node operation may run while this one changes the host.
    if ! rm_take_lock 2>/dev/null; then
        json_event error "another node operation holds the update lock${TN_UPDATE_LOCK_HOLDER:+ (PID ${TN_UPDATE_LOCK_HOLDER})}; run this again when it has finished (nothing was removed)"
        return 1
    fi

    # The private alerts, the encrypted key backup and the worker gateway first,
    # before the node stops (every scope; with no node unit left, only a
    # same-host gateway). A backup of the node keys goes only with them
    # (--scope keys); with service and data it stays, said.
    remove_alerts
    remove_key_backup gateway "$svc"
    if [[ "$scope" == "keys" ]]; then
        remove_key_backup keys "$svc" "$data_dir"
    else
        remove_key_backup kept "$svc" "$data_dir"
    fi
    remove_gateway ${svc:+node}


    # The unit, its old backups (shredded) and its drop-in directory.
    if [[ -n "$svc" ]]; then
        json_event step "Stopping and disabling ${svc}"
    else
        json_event step "No node unit is left: finishing the removal of the files the node left behind"
    fi
    stop_and_disable_service "$svc"

    if [[ "$is_docker" == "true" ]] && command -v docker >/dev/null 2>&1; then
        local ctr
        ctr="$(tn_resolve_container 2>/dev/null || echo "${svc:-$TN_CONTAINER_NEW}")"
        json_event step "Removing docker container ${ctr}"
        docker stop "$ctr" 2>/dev/null || true
        docker rm "$ctr" 2>/dev/null || true
    fi

    if [[ "$scope" == "data" || "$scope" == "keys" ]]; then
        if [[ -d "$data_dir" ]]; then
            # Everything under the data dir except node-keys: the keys go only
            # with --scope keys, below (shredded as the service account, before
            # that account is removed).
            if [[ "$scope" == "data" ]]; then
                json_event step "Removing chain data ${data_dir} (the node keys under it stay)"
            else
                json_event step "Removing chain data ${data_dir}"
            fi
            _rm_chain_data "$data_dir"
        fi
    fi

    if [[ "$scope" == "keys" ]]; then
        local config_dir keep
        config_dir="$(tn_resolve_config_dir)"
        json_event step "Removing keys and config ${config_dir} (key and passphrase files are shredded)"
        keep="$(_rm_p2p_keep "$config_dir" "$svc")"
        if [[ -n "$keep" ]]; then
            json_event step "Keeping ${keep#"$TN_RM_ROOT"}: another node unit remains here, and the P2P new-flow limit stays whole for it"
        fi
        shred_key_files "${data_dir}/node-keys" "$config_dir" "$svc_user" "$svc_group" "$keep"
        _rm_config_dir "$config_dir" "$keep"
        # The data dir goes with the keys: the chain data went above.
        rmdir -- "$data_dir" 2>/dev/null || true

        # Full removal: tear down the testnet add-ons too -- the Alloy log shipper holds
        # the ingest token file (0640), and the WireGuard overlay leaves a sudo tnadmin user
        # + maintainer keys behind. Under --json, remove_testnet_addons' print_* output
        # goes to stderr (benign); it never writes to the JSON fd.
        if declare -f remove_testnet_addons >/dev/null 2>&1; then
            json_event step "Removing testnet add-ons (Alloy log shipper, VPN admin overlay)"
            remove_testnet_addons || true
        fi

        # Full removal: also drop the service user/group (skip root; keep if a
        # sibling node still uses the account).
        if [[ "$svc_user" != "root" ]] && id "$svc_user" &>/dev/null \
           && ! user_used_by_other_node "$svc_user" "$svc"; then
            json_event step "Removing service user ${svc_user}"
            rm -rf "/home/${svc_user}" 2>/dev/null || true
            userdel "$svc_user" 2>/dev/null || true
        fi
        if [[ "$svc_group" != "root" ]] && getent group "$svc_group" &>/dev/null; then
            json_event step "Removing service group ${svc_group}"
            groupdel "$svc_group" 2>/dev/null \
                || json_event step "Could not remove group ${svc_group} (still in use) -- run: groupdel ${svc_group}"
        fi

        # The log-reader group and the host files every node install shares, when
        # no other node unit is installed here.
        remove_log_group "$svc_user" "$svc"
        if [[ -n "$RM_LOG_GROUP_MSG" ]]; then
            json_event step "$RM_LOG_GROUP_MSG"
        fi
        if [[ -z "$(other_node_unit_files "$svc")" ]]; then
            json_event step "Removing start scripts, node.env, backups, logrotate and journald files"
            remove_node_host_files
        fi

        # Warn about any Telcoin-related groups that remain orphaned.
        local orphans og
        orphans=$(getent group | grep -v "telcoin-ui" | grep "telcoin" | cut -d: -f1 || true)
        while IFS= read -r og; do
            [[ -z "$og" ]] && continue
            json_event step "Orphaned group remains: ${og} -- remove with: groupdel ${og}"
        done <<< "$orphans"
    fi

    # Optional: also remove the Node Manager UI. This is requested FROM the UI,
    # so we must not uninstall it inline -- stopping telcoin-ui would kill this
    # very process (same cgroup) mid-removal. Instead schedule a detached,
    # transient systemd unit (its own cgroup, survives the stop). The short sleep
    # lets the 'done' event below flush and the SSE close before the UI goes down.
    local ui_scheduled=false
    if [[ "$JSON_REMOVE_UI" == "true" ]]; then
        if command -v systemd-run >/dev/null 2>&1; then
            json_event step "Scheduling Node Manager UI removal -- this web interface will go offline shortly"
            systemd-run --quiet --collect --unit="telcoin-ui-uninstall" bash -c '
                sleep 2
                systemctl stop telcoin-ui 2>/dev/null || true
                systemctl disable telcoin-ui 2>/dev/null || true
                rm -f /etc/systemd/system/telcoin-ui.service
                systemctl daemon-reload 2>/dev/null || true
                rm -rf /opt/telcoin-ui /opt/telcoin-ui-update
                rm -f /usr/local/sbin/telcoin-ui-helper
                rm -f /etc/sudoers.d/telcoin-ui
                id telcoin-ui >/dev/null 2>&1 && userdel telcoin-ui 2>/dev/null || true
            ' >/dev/null 2>&1 && ui_scheduled=true || true
        fi
        [[ "$ui_scheduled" == "true" ]] || json_event step "Could not schedule UI removal -- run remove-node.sh on the server to remove the UI"
    fi
    rm_key_backup_lost

    # "node_type" echoes the UI slot name; the key is kept for existing UI clients.
    json_emit "{\"event\":\"done\",\"ok\":true,\"node_type\":\"$(json_escape "$slot")\",\"scope\":\"$(json_escape "$scope")\",\"ui_removed\":${ui_scheduled},\"msg\":\"${svc:-the node} removed (scope: ${scope})\"}"
}

run_json_mode() {
    json_setup_fds
    RM_JSON=true
    check_root
    if [[ "$JSON_YES" != "true" ]]; then
        json_event error "refusing destructive removal without --yes"
        return 1
    fi
    json_remove "$JSON_REMOVE_TYPE" "$JSON_REMOVE_SCOPE"
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    local json_mode=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json)   json_mode=true; shift ;;
            --remove) JSON_REMOVE_TYPE="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --scope)  JSON_REMOVE_SCOPE="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --yes)    JSON_YES=true; shift ;;
            --remove-ui) JSON_REMOVE_UI=true; shift ;;
            *) shift ;;
        esac
    done

    if [[ "$json_mode" == "true" ]]; then
        run_json_mode
        exit $?
    fi

    check_root
    main_menu
}

main "$@"
