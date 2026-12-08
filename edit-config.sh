#!/usr/bin/env bash
# =============================================================================
# edit-config.sh -- Telcoin Network Node Configuration Editor
#
# Edit the configuration of the node installed on this server (the single
# resolved systemd service) without manually editing systemd service files.
# Changes take effect on the next restart. There is no role to pick: the
# node's role is decided on-chain each epoch, so every node is configured the
# same way.
#
# An edit is refused while update-node.sh is applying an update (the two share
# the update lock). Before restarting a node that votes in the current
# committee, the script waits for the epoch to close and settle when the
# boundary is within the restart margin (five minutes for the six-hour epochs of
# mainnet and testnet; derived from the epoch length, up to 15 minutes), at most
# TN_EPOCH_WAIT_MAX (30 minutes by default). A rollback restart never waits.
#
# USAGE:
#   sudo bash edit-config.sh                          # interactive menu
#   sudo bash edit-config.sh --set <field>=<value>    # one edit, then restart
#   sudo bash edit-config.sh --json --set <field>=<value>
#                                                     # the same, as JSON events
#   --no-epoch-wait                                   # restart without the epoch wait
#   --allow-quorum-risk                               # restart even when the committee
#                                                     # check says too many are down
#   --allow-port-mismatch                             # a listener port other than the
#                                                     # advertised external port (NAT
#                                                     # or port forward maps it)
#   --allow-public-metrics                            # metrics on an address other
#                                                     # than 127.0.0.1 (root only)
#   sudo bash edit-config.sh --migrate-credential     # move the BLS passphrase to an
#                                                     # encrypted systemd credential
#                                                     # (also moves a unit that holds
#                                                     # it, or runs docker inline, to
#                                                     # the current start script)
#   sudo bash edit-config.sh --reseal                 # encrypt the credential again
#                                                     # with this host's TPM/PCR state
#   --allow-no-tpm                                    # with the two above, on mainnet:
#                                                     # accept the host key alone
#   --bind-pcrs <list>|none                           # with the two above: bind to
#                                                     # these TPM PCRs (e.g. 7)
#
# A node whose unit still holds the BLS passphrase (or runs the docker command
# inline, or used the old TPM method) refuses every other edit until
# --migrate-credential has run.
#
# TN_SKIP_EPOCH_WAIT=1 skips the epoch wait the same way as --no-epoch-wait.
#
# --set restarts the node after the edit and checks that it stays up. If it
# does not, every file the edit changed is put back and the node restarted.
# When the value is already in place nothing is written and the node is not
# restarted; an admission edit may still add a key .node-meta lacks, which
# needs no restart either. The menu puts an edit back the same way when the
# node does not come back from the restart it offers.
#
# An edit that writes network-config (admission, trusted_nodes, and
# bootstrap_peers with an admission mode set) is watched longer, because the
# node reads that file only once it has started: for TN_EDIT_VERIFY_TIMEOUT
# seconds (default 60) after the restart the service must stay active without
# restarting by itself (systemd's NRestarts), checked every 5 seconds.
#
# Fields for --set:
#   primary_listener=<multiaddr>      /ip4/<addr>/udp/<port>/quic-v1 or /ip6/...
#   worker_listener=<multiaddr>
#   metrics=<IPv4:PORT>|off           add, change or remove --metrics
#   verbosity=-v|-vv|-vvv|-vvvv|-vvvvv
#   docker_image=<release tag>|<repository>@sha256:<digest>
#                                     Docker installs only: a release tag of the
#                                     node's network (resolved to that release's
#                                     image digest) or the image by digest; never
#                                     a tag in the start script, never latest.
#                                     Pulled and checked first
#   bootstrap_peers=<path>|none       peers the node dials at start instead of
#                                     the bootstrap servers in its genesis: an
#                                     absolute path to a YAML or JSON map keyed
#                                     by BLS public key, at most 64 KiB, every
#                                     network_address an IP address (/ip4 or
#                                     /ip6, UDP, QUIC v1): the node does not
#                                     resolve DNS names. The node binary
#                                     checks it, then it is installed as
#                                     /etc/telcoin/bootstrap-peers.yaml.
# network-gated: release named in the testnet tag form; edit_need_flag asks the installed release on any network
#                                     Needs v0.15.0-adiri or later and a start
#                                     wrapper (a node started straight from its
#                                     systemd unit is refused). none removes
#                                     the flag and the file.
#   state_export=off|unlimited|N      write the execution state at each epoch
#                                     boundary (--enable-state-export,
# network-gated: release named in the testnet tag form; edit_need_flag asks the installed release on any network
#                                     v0.13.0-adiri or later); N keeps only the
#                                     last N epochs (1 to 999999,
# network-gated: release named in the testnet tag form; edit_need_flag asks the installed release on any network
#                                     --state-export-keep, v0.15.0-adiri or later)
#   allow_private_forward_targets=true|false
#                                     parameters.yaml: whether the node may
#                                     forward transactions to committee RPC
#                                     endpoints on private addresses. true is
#                                     refused on testnet and mainnet.
#   admission=open|grace|closed       the node's connection admission mode,
#                                     written into <data dir>/network-config
#                                     (admission.mode Open, Grace or Closed)
#                                     with the trusted nodes below and the
#                                     installed bootstrap peers map as
#                                     committee_peers when it lists every
#                                     genesis validator and its entry for this
#                                     node holds this node's network keys (any
#                                     other map would stop the node at start,
#                                     so it is left out with a warning). Closed
#                                     admits only the previous, current and next
#                                     committees, the trusted nodes and the
#                                     bootstrap peers; Grace enforces nothing
#                                     beyond Open and differs only in the
#                                     status the node reports. Needs node
#                                     release 0.17.0 or later.
#   trusted_nodes=<path>|default|none your trusted hubs, with an admission mode
#                                     set: an absolute path to a YAML map keyed
#                                     by BLS public key, each entry the hub's
#                                     primary {network_address, network_key}
#                                     and its workers by id, at most 64 KiB,
#                                     every network_address an IP address
#                                     (/ip4 or /ip6, UDP, QUIC v1): the node
#                                     does not resolve DNS names. An entry
#                                     pasted from node-info.yaml, which lists
#                                     its workers, is refused.
#                                     The node has no check for this map, so
#                                     its shape is checked here and a node
#                                     that does not come back healthy is
#                                     rolled back. Your map is kept as
#                                     /etc/telcoin/trusted-nodes.local.yaml.
#                                     In mode closed the nodes the network
#                                     publishes (trusted_nodes.yaml and
#                                     bootstrap_servers.yaml of its pinned
#                                     chain configs) are added to yours. The
#                                     merged map, without this node's own
#                                     key, is installed as
#                                     /etc/telcoin/trusted-nodes.yaml and
#                                     written into network-config under
#                                     trusted_nodes. An admission edit, a
#                                     bootstrap_peers edit with a mode set and
#                                     the chain-config refresh of the menu
#                                     merge it again. default drops your map
#                                     and keeps the published nodes; none
#                                     trusts no node at all and removes both
#                                     maps.
#   gateway_upstream=<IPv4>[,<IPv4>...]|off
#                                     worker gateways on the hosts listed
#                                     reach this node's RPC and health check:
#                                     --http.addr 0.0.0.0 and --healthcheck
#                                     0.0.0.0:<health port>, recorded in
#                                     .node-meta. Refused unless ufw is active,
#                                     lets every address listed in to both
#                                     ports (firewall-setup.sh --enable
#                                     --gateway-from <list>) and keeps every
#                                     other address out (default deny, no
#                                     allow from Anywhere to either port),
#                                     which is the guard on every network.
#                                     Refused too when the RPC is already
#                                     public (made so with the RPC access
#                                     item), and on mainnet when this host
#                                     serves the public RPC site
#                                     (install-caddy.sh rpc-enable; run
#                                     --phase=rpc-disable first). off is
#                                     never refused for that. The list must
#                                     name the --gateway-from entries as
#                                     written (a CIDR there does not cover
#                                     an address here). Not the public
#                                     RPC: no RPC limits, no --http.api, and
#                                     the WebSocket bind is left alone. off
#                                     puts --http.addr back on 127.0.0.1 and
#                                     --healthcheck back as it was. A node
#                                     that is stopped (inactive or failed)
#                                     stays stopped: the files are edited and
#                                     nothing is started. A node that is
#                                     starting or restarting (a crashed node
#                                     waiting for its automatic restart
#                                     included) is refused: run it again once
#                                     the node is active, or stopped.
# =============================================================================
# --help prints the block above only. Not advertised there: --observer and
# --validator are still accepted and ignored, because the node's role is
# decided on-chain and older copies of the UI helper pass one of them on every
# --json call.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/common.sh"
# The library must be the one shipped with this script (a partial update leaves
# an older one, which lacks helpers this script calls): COMMON_VERSION 2.0.0 or
# newer, then the helpers this script calls. Refuse up front with one message.
if ! version_gte "${COMMON_VERSION:-0}" 2.0.0 || ! declare -F tn_require_fns >/dev/null 2>&1 \
    || ! tn_require_fns tn_migrate_ownership tn_update_lock_path tn_write_start_script \
        tn_write_node_env tn_rerender_node_launch tn_committee_down_guard tn_backup_file \
        tn_restore_backup tn_migrate_credential _tn_cred_switch _tn_multiaddr_udp_port \
        tn_launch_runner tn_keytool_has tn_keytool _tn_cred_plain_ok _tn_passfile_trim_safe \
        tn_docker_resolve_ref tn_docker_network_ok _tn_guard_network tn_docker_image_network_ok \
        tn_network_config_render tn_node_supports_admission tn_committee_peers_check tn_gateway_from_rules_ok \
        tn_tpm2_libs_missing tn_tpm_libs_text tn_trusted_nodes_shape_ok tn_map_addr_check tn_trusted_nodes_node_check tn_local_worker_count \
        tn_trusted_nodes_merge tn_genesis_authority tn_privileged_peers_check tn_committee_peers_pin \
        tn_chain_config_extra_pin tn_chain_config_extra_check tn_chain_config_extras_check \
        tn_chain_configs_tag tn_chain_configs_dir tn_chain_configs_from_tag \
        _tn_chain_configs_clone tn_chain_config_pin tn_chain_config_pin_ok _tn_chain_configs_dest_ok \
        _tn_chain_configs_clone_target _tn_chain_configs_in_place >/dev/null; then
    _tn_old="lib/common.sh ${COMMON_VERSION:-unknown} is older than this edit-config.sh: run update-scripts.sh and try again."
    case " $* " in
        *" --json "*) printf '{"event":"error","msg":"%s"}\n{"event":"done","ok":false,"msg":"%s"}\n' "$_tn_old" "$_tn_old" ;;
        *) printf '[ERROR] %s\n' "$_tn_old" >&2 ;;
    esac
    exit 1
fi
unset _tn_old

readonly SCRIPT_VERSION="2.2.7"

# The largest bootstrap peers file accepted. A map of a few dozen peers is a
# few KiB, and the whole map travels as one command-line argument.
readonly PEERS_MAX_BYTES=65536

# Build the systemd unit file path from a unit BASE name (e.g. "telcoin"). The
# path is rooted at TN_ROOT_PREFIX like the lib/fallback.sh resolvers (empty
# in production, a fixture tree under test).
service_file_for() {
    printf '%s/etc/systemd/system/%s.service' "${TN_ROOT_PREFIX:-}" "$1"
}

# Resolve the selected node's data dir from .node-meta (DATA_DIR=, read with
# meta_get: CRLF-safe), falling back to the resolved data dir (unified
# /var/lib/telcoin, or legacy role dir) for older installs. Mirrors check-node.sh
# so all scripts agree on the path. A DATA_DIR listed more than once prints
# nothing and returns 2 (meta_get names the key on stderr): neither line is
# trusted and the default is not guessed.
detect_data_dir() {
    local meta dd rc=0
    meta="$(node_meta_path 2>/dev/null)" || meta=""
    if [[ -n "$meta" ]]; then
        dd="$(meta_get DATA_DIR "$meta")" || rc=$?
        if [[ "$rc" -eq 2 ]]; then
            return 2
        fi
        if [[ "$rc" -eq 0 && -n "$dd" && -d "$dd" ]]; then
            printf '%s\n' "$dd"
            return 0
        fi
    fi
    tn_resolve_data_dir
    return 0
}

TARGET_SERVICE=""
TARGET_SERVICE_FILE=""
# The file that actually carries the node-launch line (image, flags, listener
# values): the start wrapper on current installs, the unit only on legacy
# installs that still inline the command in ExecStart. Same resolution as
# update-node.sh (tn_node_launch_target, the 7b10e97 pattern) -- editing the
# unit on a wrapper install silently changes nothing the service reads.
TARGET_LAUNCH_FILE=""

# --no-epoch-wait: restart without waiting for the epoch boundary. It also sets
# TN_SKIP_EPOCH_WAIT=1 (not exported), which the library's passphrase moves
# (_tn_cred_switch) read.
NO_EPOCH_WAIT=false
# --allow-public-metrics: a metrics address other than 127.0.0.1 (never in --json).
ALLOW_PUBLIC_METRICS=false
# --migrate-credential / --reseal: the one passphrase action to run without the menu.
EDIT_ACTION=""
# --allow-no-tpm: on mainnet, a credential on the host key alone. --bind-pcrs LIST|none.
EDIT_ALLOW_NO_TPM=false
EDIT_BIND_PCRS=""
# True while a passphrase move runs: edit_lock then lets a node through whose unit
# still holds the passphrase (every other edit is refused on such a node).
EDIT_LEGACY_OK=false
# The passphrase during a move: a plain shell variable, never exported.
TN_CRED_PASS=""

# --json: stdout carries JSON events only (see json_setup_fds). --set runs one
# edit without the menu, in either mode.
JSON_MODE=false
EDIT_SET_GIVEN=false
EDIT_SET_PAIR=""
# The field of the --set pair, for the done event edit_on_exit may have to send.
EDIT_SET_FIELD=""
# --observer / --validator as passed (the last one wins). Both are retired and
# ignored: the node's role is decided on-chain. Older copies of the UI helper
# still pass one on every --json call, so they must keep parsing cleanly.
LEGACY_ROLE_FLAG=""
# Set once the run has sent its done event, so edit_on_exit never adds another.
JSON_DONE_SENT=false
# The last error reported; the done event repeats it.
EDIT_LAST_ERROR=""

# Whether this run holds the update lock (edit_lock). lib/common.sh tracks its
# kind (TN_UPDATE_LOCK_KIND) and releases it (tn_release_update_lock).
EDIT_LOCK_HELD=false

# Files the current edit changed, each with its backup (edit_backup) in the
# root-only backup directory, the backup's sha256, and the file's mode and
# group ("<mode> <group>"). An empty backup means the file did not exist
# before, so a restore removes it.
EDIT_BK_FILES=()
EDIT_BK_COPIES=()
EDIT_BK_SUMS=()
EDIT_BK_MODES=()

# True from the first edit_backup of an edit until the restart that applies it
# is issued (or, in the menu, the operator chooses to restart later). A run that
# ends in between puts the files back on its way out (edit_on_exit).
EDIT_PENDING=false
# True once a --set run has issued its restart.
EDIT_RESTARTED=false
# The signal that ended the run (TERM, INT or HUP), for the messages.
EDIT_SIGNAL=""
# A staged peers file, trusted nodes copy or parameters.yaml not yet moved into
# place; edit_on_exit removes it.
EDIT_TMP=""
# true or false once the run has tried to put an edit back on its way out.
EDIT_ROLLED_BACK=""

# Output of edit_launch_spec: the runner spec of the node command.
EDIT_SPEC=""
# Output of edit_admission_recorded, as .node-meta records them (empty when
# absent): ADMISSION_MODE; the operator's trusted nodes map, TRUSTED_NODES_LOCAL_FILE
# (the copy <config dir>/trusted-nodes.local.yaml, none, or empty for no entries of
# the operator's); whether that came from TRUSTED_NODES_FILE instead, on a host set
# up by an older release, which has no TRUSTED_NODES_LOCAL_FILE (EDIT_ADM_LEGACY);
# and the trusted nodes map the node runs with, TRUSTED_NODES_FILE (the installed
# map or empty), which edit_trusted_merge sets when it installs one.
EDIT_ADM_MODE=""
EDIT_ADM_LOCAL=""
EDIT_ADM_LEGACY=false
EDIT_ADM_TRUSTED=""
# True once menu 13 has copied the chain configs (refresh_chain_configs), until the
# next edit starts (edit_reset_backups): apply_changes and edit_committee_resync then
# treat the edit as a refresh, whose copied files have no backup, whatever backups
# the trusted nodes merge recorded beside them, and edit_backup leaves it no longer
# pending (EDIT_PENDING), so a stop before the restart puts none of it back.
EDIT_CC_REFRESHED=false
# Output of edit_only_meta_changed: the records an edit changed when the node reads
# none of them, for the message.
EDIT_RECORDS_CHANGED=""

# =============================================================================
# HELPERS
# =============================================================================

# Back up the systemd unit file into the root-only backup directory
# (tn_backup_file: /var/backups/telcoin, never beside the live file). Must
# succeed before any in-place edit. Echoes "<backup path> <sha256>" so the
# caller can show it or restore it with tn_restore_backup.
backup_service_file() {
    local file="$1" out
    if ! out="$(tn_backup_file "$file")"; then
        print_error "Could not create backup of ${file}" >&2
        return 1
    fi
    # Info to stderr so callers capturing the record via $(...) still show it
    # to the operator.
    print_info "Backup written: ${out% *}" >&2
    printf '%s\n' "$out"
}

# Read a value from the service file Environment= lines
read_env_var() {
    local var_name="$1"
    local service_file="$2"
    grep "Environment=\"${var_name}=" "$service_file" 2>/dev/null | \
        sed "s/.*Environment=\"${var_name}=//;s/\"//"
}

# Read the ExecStart line from the service file
read_exec_start() {
    local service_file="$1"
    grep "^ExecStart=" "$service_file" 2>/dev/null | sed 's/^ExecStart=//'
}

# Resolve TARGET_LAUNCH_FILE for the detected service. Falls back to the unit
# file when tn_node_launch_target cannot resolve (or names a missing wrapper,
# e.g. a legacy install), which restores the old behaviour exactly.
resolve_launch_file() {
    local line
    line="$(tn_node_launch_target 2>/dev/null || true)"
    TARGET_LAUNCH_FILE="${line##* }"   # last field; install paths never contain spaces
    [[ -n "$TARGET_LAUNCH_FILE" && -f "$TARGET_LAUNCH_FILE" ]] || TARGET_LAUNCH_FILE="$TARGET_SERVICE_FILE"
}

# Effective node-launch text for image and listener inspection. Wrapper files
# carry the command across backslash-continued lines; join them so the readers
# see one logical line. Unit files keep the old ExecStart read.
read_launch_line() {
    local file="$1"
    if [[ "$file" == *.service ]]; then
        read_exec_start "$file"
    else
        sed -e 's/[[:space:]]*\\$//' "$file" 2>/dev/null | tr '\n' ' '
    fi
}

# launch_node_commands FILE -- the number of live commands in launch file FILE
# that run `node` with --http, which is what lib/common.sh takes as the node
# command. The file is read the same way: backslash-continued lines joined;
# # lines, and ; lines in a unit, skipped; in a shell wrapper a comment line
# ends a continued command. Words are split on blanks only, enough to count.
launch_node_commands() {
    local unit=0
    if [[ "$1" == *.service ]]; then
        unit=1
    fi
    awk -v u="$unit" '
        function flush(    n, i, w, seen) {
            n = split(cmd, w, /[ \t]+/)
            seen = 0
            for (i = 1; i <= n; i++) {
                if (w[i] == "node") seen = 1
                else if (seen && w[i] == "--http") { count++; break }
            }
            cmd = ""
        }
        /^[ \t]*#/ || (u == 1 && /^[ \t]*;/) {
            if (u != 1) flush()
            next
        }
        {
            line = $0
            more = sub(/\\$/, "", line)
            cmd = cmd " " line
            if (!more) flush()
        }
        END { flush(); print count + 0 }
    ' "$1" 2>/dev/null
}

# True when the resolved launch config runs the node via docker.
is_docker_install() {
    read_launch_line "$TARGET_LAUNCH_FILE" | grep -qF "docker run"
}

# Read VAR=value out of the launch text. Handles all three carrier forms:
# docker -e "VAR=..." (wrapper), export VAR="..." (binary wrapper), and the
# unquoted legacy inline-unit form. Strips the quotes the wrapper forms carry.
read_listener_from_launch() {
    local varname="$1" envf
    envf="$(node_env_file)"
    if [[ -f "$envf" ]]; then
        grep -E "^${varname}=" "$envf" 2>/dev/null | head -1 | cut -d= -f2-
        return 0
    fi
    read_launch_line "$TARGET_LAUNCH_FILE" | \
        grep -oE "${varname}=\"?[^ \"]+" | head -1 | cut -d= -f2- | tr -d '"'
}

# node_env_file -- this install's node.env (listener addresses, root 0644).
node_env_file() {
    printf '%s%s/node.env\n' "${TN_ROOT_PREFIX:-}" "$DEFAULT_CONFIG_DIR"
}

# launch_current_form -- make sure the node runs from a current start script
# (passphrase on stdin, listeners in node.env): an install from before is moved
# first with tn_rerender_node_launch, which rewrites the start script and unit
# and writes node.env from the addresses its old files carry. The launch file,
# the unit, node.env and both current start-script paths are backed up first
# (edit_backup; a path that does not exist yet is recorded as new), so a failed
# or abandoned edit puts every one back and removes a start script the move
# created. rc 1 when the move is refused (reported).
launch_current_form() {
    local m
    if [[ -f "$(node_env_file)" ]] \
        && [[ "$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --bls-passphrase-source 2>/dev/null)" == "stdin" ]]; then
        return 0
    fi
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    edit_backup "$TARGET_SERVICE_FILE" || return 1
    edit_backup "$(node_env_file)" || return 1
    for m in source docker; do
        edit_backup "${TN_ROOT_PREFIX:-}$(tn_start_script_path "$m")" || return 1
    done
    if ! tn_rerender_node_launch "" edit_wait_say; then
        edit_error "${TARGET_LAUNCH_FILE} could not be moved to the current start script (see above); nothing was changed by this edit"
        return 1
    fi
    resolve_launch_file
    return 0
}

# set_listener_var VAR VALUE -- set one listener address. The addresses live in
# node.env, which is rewritten whole through tn_write_node_env (no sed or perl
# ever sees the value); node.env is backed up first. rc 1 refused or failed.
set_listener_var() {
    local varname="$1" value="$2" envf p w a
    if ! validate_multiaddr "$value"; then
        edit_error "invalid multiaddr: ${value}"
        return 1
    fi
    envf="$(node_env_file)"
    edit_backup "$envf" || return 1
    launch_current_form || return 1
    p="$(grep -E '^PRIMARY_LISTENER_MULTIADDR=' "$envf" | head -1 | cut -d= -f2-)"
    w="$(grep -E '^WORKER_LISTENER_MULTIADDR=' "$envf" | head -1 | cut -d= -f2-)"
    a="$(grep -E '^TN_RPC_ADDR=' "$envf" | head -1 | cut -d= -f2-)"
    case "$varname" in
        PRIMARY_LISTENER_MULTIADDR) p="$value" ;;
        WORKER_LISTENER_MULTIADDR)  w="$value" ;;
        *) edit_error "unknown listener ${varname}"; return 1 ;;
    esac
    if ! CONFIG_DIR="$DEFAULT_CONFIG_DIR" tn_write_node_env "$p" "$w" "${a:-127.0.0.1}"; then
        edit_error "could not write ${envf}"
        return 1
    fi
    return 0
}

# Back up every file an edit can touch: the launch file, plus the unit when
# they differ (listener edits keep both in sync). Must succeed before any edit.
# The backups are recorded (edit_backup), so a run stopped before the restart
# puts them back. Menu only: a launch file with more than one node command is
# refused here. Callers return 0 when it fails: the menu runs under errexit, so
# a non-zero return from an edit function would end the script.
backup_edit_targets() {
    if ! edit_launch_unambiguous; then
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 1
    fi
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    if [[ "$TARGET_LAUNCH_FILE" != "$TARGET_SERVICE_FILE" ]]; then
        edit_backup "$TARGET_SERVICE_FILE" || return 1
    fi
    edit_report_backups
}

# set_verbosity NEW [FILE] -- set the node's verbosity word (-v .. -vvvvv). The
# start script is rewritten whole by tn_write_start_script with the same runner
# and arguments and only that word changed (added when there was none); an
# older launch file is moved to the current form first. No value reaches sed or
# perl. rc 1 refused or failed.
set_verbosity() {
    local new="$1" runner args method kind rc=0
    if [[ ! "$new" =~ ^-v{1,5}$ ]]; then
        edit_error "verbosity must be -v .. -vvvvv"
        return 1
    fi
    launch_current_form || return 1
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    runner="$(_tn_launch_awk runner "$TARGET_LAUNCH_FILE" 2>/dev/null)" || rc=$?
    [[ $rc -eq 10 ]] || { edit_error "cannot read the node command in ${TARGET_LAUNCH_FILE}"; return 1; }
    rc=0
    args="$(_tn_launch_awk args "$TARGET_LAUNCH_FILE" 2>/dev/null)" || rc=$?
    [[ $rc -eq 10 ]] || { edit_error "cannot read the node arguments in ${TARGET_LAUNCH_FILE}"; return 1; }
    args="$(printf '%s\n' "$args" | TN_V="$new" awk '{ out = ""; found = 0
        for (i = 1; i <= NF; i++) {
            if ($i == "--bls-passphrase-source") { i++; continue }
            if ($i ~ /^-v+$/ && !found) { $i = ENVIRON["TN_V"]; found = 1 }
            out = out (out == "" ? "" : " ") $i
        }
        if (!found) out = out " " ENVIRON["TN_V"]
        print out }')"
    kind="${runner%% *}"
    method="docker"
    if [[ "$kind" != "docker" ]]; then
        method="$(meta_get INSTALL_METHOD 2>/dev/null || true)"
        case "$method" in source|release|existing|binary) ;; *) method="source" ;; esac
    fi
    if ! tn_write_start_script "$method" "${runner#* }" "$args"; then
        edit_error "could not rewrite ${TARGET_LAUNCH_FILE} (see above)"
        return 1
    fi
    return 0
}

# swap_docker_image NEW -- run NEW, an image by digest (<repo>@sha256:<digest> of
# this network's repository), in the docker start script by rendering the start
# script and unit again (tn_rerender_node_launch); no text substitution on either
# file, and never a tag. An older launch file moves to the current form first
# (launch_current_form). The start script, unit and node.env are backed up
# (edit_backup) before the first write. rc 1 refused or failed (reported).
swap_docker_image() {
    local new="${1:-}" cur rc=0
    if [[ "$new" != *@sha256:* ]] || ! TN_DOCKER_REQUIRE_DIGEST=1 validate_docker_image "$new"; then
        edit_error "refusing ${new:-an empty image}: the start script runs this network's image by digest only"
        return 1
    fi
    launch_current_form || return 1
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    edit_backup "$TARGET_SERVICE_FILE" || return 1
    if ! tn_rerender_node_launch "$new" edit_wait_say; then
        edit_error "the start script could not be written for ${new} (see above)"
        return 1
    fi
    resolve_launch_file
    cur="$(_tn_launch_awk runner "$TARGET_LAUNCH_FILE" 2>/dev/null)" || rc=$?
    if [[ $rc -ne 10 || "$cur" != "docker ${new}" ]]; then
        edit_error "${TARGET_LAUNCH_FILE} does not run ${new} after the rewrite"
        return 1
    fi
    return 0
}

# The image a docker launch line runs: the first registry-looking word, else
# the last word with a tag. Empty when there is none.
launch_docker_image() {
    local exec_start="$1" image
    image="$(grep -oE 'us-docker[^ ]+|gcr\.io[^ ]+|ghcr\.io[^ ]+' <<<"$exec_start" | head -1 || true)"
    if [[ -z "$image" ]]; then
        image="$(awk '{for(i=1;i<=NF;i++) if($i ~ /:[a-z0-9]/) print $i}' <<<"$exec_start" | tail -1 || true)"
    fi
    printf '%s' "$image"
}

# =============================================================================
# JSON OUTPUT AND REPORTING
#
# fd handling mirrors update-node.sh: json_setup_fds dups the real stdout to
# fd 3 and points stdout at stderr, so every print_* line is harmless noise on
# stderr while fd 3 carries newline-delimited JSON the caller streams and
# parses. main does this, and installs edit_on_exit, before it parses the
# arguments, so a --json run that stops early (a bad argument, not root, no
# node, the lock held) still prints JSON only and ends with one done event.
# =============================================================================

json_setup_fds() {
    exec 3>&1   # fd3 = original stdout: JSON is written here
    exec 1>&2   # stdout now aliases stderr: print_*/build output is benign noise
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/ }"
    s="${s//$'\r'/ }"
    s="${s//$'\t'/ }"
    printf '%s' "$s"
}

# json_emit <json> -- write one JSON line to fd 3. A done event is recorded so
# edit_on_exit does not send a second one.
json_emit() {
    case "$1" in
        '{"event":"done"'*) JSON_DONE_SENT=true ;;
    esac
    printf '%s\n' "$1" >&3
}

json_event() {
    # json_event <event> <msg>
    json_emit "{\"event\":\"${1}\",\"msg\":\"$(json_escape "${2:-}")\"}"
}

# Reporting for code the menu and --set share: a JSON event in --json mode, a
# print_* line otherwise. edit_error also keeps the message for the done event.
edit_step() {
    if [[ "$JSON_MODE" == "true" ]]; then json_event step "$1"; else print_step "$1"; fi
}
edit_log() {
    if [[ "$JSON_MODE" == "true" ]]; then json_event log "$1"; else print_info "$1"; fi
}
edit_ok() {
    if [[ "$JSON_MODE" == "true" ]]; then json_event log "$1"; else print_ok "$1"; fi
}
edit_warn() {
    if [[ "$JSON_MODE" == "true" ]]; then json_event warn "$1"; else print_warn "$1"; fi
}
edit_error() {
    EDIT_LAST_ERROR="$1"
    if [[ "$JSON_MODE" == "true" ]]; then json_event error "$1"; else print_error "$1"; fi
}

# edit_done <ok> <field> <value> <msg> [rolled_back] -- the result of a --set
# run: the done event in --json mode (value only when ok), a final [OK] or
# [ERROR] line otherwise.
edit_done() {
    local ok="$1" field="$2" value="$3" msg="$4" rb="${5:-}" rbpart="" valpart=""
    if [[ "$JSON_MODE" != "true" ]]; then
        if [[ "$ok" == "true" ]]; then print_ok "$msg"; else print_error "$msg"; fi
        return 0
    fi
    if [[ -n "$rb" ]]; then
        rbpart=",\"rolled_back\":${rb}"
    fi
    if [[ "$ok" == "true" ]]; then
        valpart=",\"value\":\"$(json_escape "$value")\""
    fi
    json_emit "{\"event\":\"done\",\"ok\":${ok}${rbpart},\"field\":\"$(json_escape "$field")\"${valpart},\"msg\":\"$(json_escape "$msg")\"}"
}

# edit_on_exit -- the EXIT trap, installed by main before it parses anything.
# When an edit was written and the restart that applies it was not issued (the
# run was stopped during the epoch wait, say), it first puts every changed file
# back (edit_abort_pending): left on disk, the edit would load at the next
# restart or reboot with no health check and no rollback. Then it removes a
# staged file, releases the update lock and, in --json mode, sends
#   {"event":"done","ok":false[,"rolled_back":...],"field":...,"msg":...}
# when the run is ending without having sent its done event, so every --json
# run ends with exactly one done whichever way it stopped. The message is the
# last error's, else the signal's, else a pointer to stderr.
edit_on_exit() {
    local rc=$?
    local msg field="" rb=""
    # The cleanup must finish: no errexit, no second signal, and a write to a
    # closed pipe fails instead of ending the run.
    set +e
    trap '' TERM INT HUP PIPE
    if [[ "$EDIT_PENDING" == "true" ]]; then
        edit_abort_pending "$rc"
    fi
    if [[ -n "$EDIT_TMP" ]]; then
        rm -f "$EDIT_TMP" 2>/dev/null
        EDIT_TMP=""
    fi
    # This also finishes or undoes a passphrase move the run was stopped in, and
    # TN_CRED_EXIT_MSG then says which.
    TN_CRED_EXIT_MSG=""
    tn_remove_inflight_tmp
    if [[ -n "${TN_CRED_EXIT_MSG:-}" ]]; then
        TN_CRED_EXIT_MSG="${EDIT_SIGNAL:+SIG${EDIT_SIGNAL}: }${TN_CRED_EXIT_MSG}"
        [[ "$JSON_MODE" == "true" ]] || print_warn "$TN_CRED_EXIT_MSG" >&2
    fi
    edit_release_lock
    EDIT_LOCK_HELD=false
    if [[ "$JSON_MODE" == "true" && "$JSON_DONE_SENT" != "true" ]]; then
        msg="${TN_CRED_EXIT_MSG:-$EDIT_LAST_ERROR}"
        if [[ -z "$msg" && -n "$EDIT_SIGNAL" ]]; then
            if [[ "$EDIT_RESTARTED" == "true" ]]; then
                msg="stopped by SIG${EDIT_SIGNAL} after the restart was issued; the edit stays in place"
            else
                msg="stopped by SIG${EDIT_SIGNAL}; nothing was changed"
            fi
        fi
        msg="${msg:-edit-config.sh stopped before reporting a result; the reason is on its stderr}"
        if [[ -n "$EDIT_ROLLED_BACK" ]]; then
            rb=",\"rolled_back\":${EDIT_ROLLED_BACK}"
        fi
        if [[ -n "$EDIT_SET_FIELD" ]]; then
            field=",\"field\":\"$(json_escape "$EDIT_SET_FIELD")\""
        fi
        json_emit "{\"event\":\"done\",\"ok\":false${rb}${field},\"msg\":\"$(json_escape "$msg")\"}" 2>/dev/null
    fi
    return "$rc"
}

# edit_abort_pending RC -- the run is ending (status RC) after an edit was
# written and before the restart that applies it was issued. Put every file the
# edit changed back, and say so: an error event in --json mode, an [ERROR] line
# otherwise.
edit_abort_pending() {
    local why
    if [[ -n "$EDIT_SIGNAL" ]]; then
        why="Stopped by SIG${EDIT_SIGNAL} before the restart"
    else
        why="Stopped (exit status ${1}) before the restart"
    fi
    if edit_restore_backups; then
        EDIT_ROLLED_BACK=true
        edit_error "${why}, so the edit was rolled back: every file it changed is as it was before this run."
    else
        EDIT_ROLLED_BACK=false
        edit_error "${why}, and putting the files back failed (see the errors above): put each backup named above back over its file by hand, after checking its sha256."
    fi
}

# edit_require_root -- check_root, except that a --json run reports the
# refusal as an error event first (check_root itself only prints).
edit_require_root() {
    if [[ "$JSON_MODE" == "true" ]] && ! (check_root) >/dev/null 2>&1; then
        edit_error "edit-config.sh must run as root"
        exit 1
    fi
    check_root
}

# =============================================================================
# UPDATE LOCK, BACKUPS AND EPOCH WAIT
# =============================================================================

# edit_lock -- take the update lock (tn_acquire_update_lock) before an apply
# path changes anything. update-node.sh holds it while it applies an update: it
# backs up the launch file before its epoch wait and puts that copy back on a
# rollback, which would silently undo an edit saved in between. The lock is
# released by edit_unlock between menu edits and by edit_on_exit at the end of
# the run. Returns 0 at once when this run holds it already.
edit_lock() {
    if [[ "$EDIT_LOCK_HELD" == "true" ]]; then
        return 0
    fi
    TN_EXIT_TRAP_OWNED=1
    if ! tn_acquire_update_lock >/dev/null 2>&1; then
        edit_error "an update is in progress${TN_UPDATE_LOCK_HOLDER:+ (PID ${TN_UPDATE_LOCK_HOLDER})}; try again when it has finished"
        return 1
    fi
    EDIT_LOCK_HELD=true
    # The legacy check reads only, and runs before the ownership migration, so a
    # refused legacy host is left exactly as it was.
    local reason
    if [[ "$EDIT_LEGACY_OK" != "true" ]] && reason="$(edit_legacy_reason)"; then
        edit_error "${reason}; move it to the current unit and start script first: sudo ./edit-config.sh --migrate-credential (nothing was changed)"
        edit_release_lock
        EDIT_LOCK_HELD=false
        return 1
    fi
    if ! edit_migrate_ownership; then
        edit_release_lock
        EDIT_LOCK_HELD=false
        return 1
    fi
    return 0
}

# Set once edit_migrate_ownership has brought the install to the root-owned
# layout in this run.
EDIT_OWNERSHIP_DONE=false

# edit_migrate_ownership -- with the update lock held and before the first
# write of the run, bring an existing install to the root-owned file layout
# with tn_migrate_ownership (idempotent; it never restarts the node). Every
# write path takes the lock through edit_lock, so this is the one call site;
# it runs once per run. rc 1, with the reason reported, when the migration
# refuses: a symlink or an unexpected owner under the install trees, or a
# mainnet node that needs a fresh install.
edit_migrate_ownership() {
    local rc=0
    if [[ "$EDIT_OWNERSHIP_DONE" == "true" ]]; then
        return 0
    fi
    tn_migrate_ownership edit_wait_say || rc=$?
    case "$rc" in
        0)
            EDIT_OWNERSHIP_DONE=true
            return 0
            ;;
        3) edit_error "this mainnet node still has the old file ownership layout and must be installed fresh; it is not migrated in place. Nothing was changed." ;;
        *) edit_error "the file ownership migration stopped (see the list above); review those paths, then try again. Nothing was changed." ;;
    esac
    return 1
}

# edit_release_lock -- release the update lock this process holds, the same
# shared lock update-node.sh takes: tn_release_update_lock (lib/common.sh,
# present since 1.5.0; the guard at the top requires 1.6.0) unlocks it and is
# a no-op when nothing is held. This script never builds a lock path of its
# own.
edit_release_lock() {
    tn_release_update_lock
    return 0
}

# edit_unlock -- release the update lock after a menu edit, so a menu left open
# does not hold up update-node.sh.
edit_unlock() {
    if [[ "$EDIT_LOCK_HELD" != "true" ]]; then
        return 0
    fi
    edit_release_lock
    EDIT_LOCK_HELD=false
    return 0
}

# menu_lock -- edit_lock for the menu: on refusal, hold the message on screen.
menu_lock() {
    if edit_lock; then
        return 0
    fi
    echo ""
    read -r -p "  Press Enter to return to menu..." || true
    return 1
}

# edit_reset_backups -- start a new edit with no files recorded, and not a
# chain-config refresh (EDIT_CC_REFRESHED).
edit_reset_backups() {
    EDIT_BK_FILES=()
    EDIT_BK_COPIES=()
    EDIT_BK_SUMS=()
    EDIT_BK_MODES=()
    EDIT_PENDING=false
    EDIT_CC_REFRESHED=false
}

# edit_in_data_dir FILE -- rc 0 when FILE lies inside the node's data dir,
# which belongs to the service user: such a file is read and written by a
# process running as that user (tn_as_service_user), never by root.
edit_in_data_dir() {
    local dd
    dd="$(detect_data_dir)" || return 1
    [[ -n "$dd" && "${1:-}" == "${dd%/}/"* ]]
}

# _uc_service_user_write DEST MODE -- write stdin to DEST as the service user:
# a mktemp file beside DEST, chmod MODE, then one rename over DEST (mv -fT),
# each step run through tn_as_service_user, so a link planted in the data dir
# gains nothing beyond that user's own rights. rc 2 on any failure, the temp
# file removed and DEST untouched.
_uc_service_user_write() {
    local dest="${1:-}" mode="${2:-}" tmp
    if [[ "$dest" != /* || ! "$mode" =~ ^[0-7]{3,4}$ ]]; then
        return 2
    fi
    tmp="$(tn_as_service_user mktemp "${dest%/*}/.tn.XXXXXX")" || tmp=""
    [[ -n "$tmp" ]] || return 2
    # shellcheck disable=SC2016  # $1 expands in the child shell
    if ! tn_as_service_user sh -c 'cat > "$1"' sh "$tmp" \
        || ! tn_as_service_user chmod -- "$mode" "$tmp" \
        || ! tn_as_service_user mv -f -T -- "$tmp" "$dest"; then
        tn_as_service_user rm -f -- "$tmp" 2>/dev/null || true
        return 2
    fi
    return 0
}

# edit_backup_copy FILE -- print "<backup path> <sha256>" for a new backup of
# FILE in the root-only backup directory (tn_backup_file). A file in the data
# dir is read by the service user into a root-only temp file first, so root
# never opens a path that user controls.
edit_backup_copy() {
    local file="$1" tmp rc=0 out
    if ! edit_in_data_dir "$file"; then
        tn_backup_file "$file"
        return
    fi
    tmp="$(mktemp "${TMPDIR:-/tmp}/tn-edit.XXXXXX")" || return 2
    if tn_as_service_user cat -- "$file" > "$tmp"; then
        out="$(tn_backup_file "$tmp" "${file##*/}")" || rc=$?
    else
        rc=2
    fi
    rm -f -- "$tmp"
    [[ "$rc" -eq 0 ]] || return "$rc"
    printf '%s\n' "$out"
}

# edit_restore_one FILE BACKUP SHA256 "MODE GROUP" -- put FILE back from its
# backup, refusing (rc 1, FILE unchanged) a backup whose sha256 changed. A file
# outside the data dir goes through tn_restore_backup (root-owned, temp file
# and rename); one inside it is written by the service user.
edit_restore_one() {
    local file="$1" copy="$2" sum="$3" mg="$4" got
    if ! edit_in_data_dir "$file"; then
        tn_restore_backup "$copy" "$sum" "$file" "${mg%% *}" "${mg##* }"
        # The status explicitly: a bare return run from the EXIT trap would give
        # the status from before the trap (143 after a TERM), not the restore's.
        return $?
    fi
    if [[ -L "$copy" || ! -f "$copy" ]]; then
        return 1
    fi
    got="$(sha256sum < "$copy" 2>/dev/null)" || got=""
    if [[ "${got%% *}" != "$sum" ]]; then
        print_warn "Refusing ${copy}: its sha256 does not match; ${file} is unchanged" >&2
        return 1
    fi
    _uc_service_user_write "$file" "${mg%% *}" < "$copy"
}

# edit_backup FILE -- before the first change to FILE in this edit, copy it
# into the root-only backup directory (edit_backup_copy) and record the file,
# the copy, its sha256 and FILE's mode and group for edit_restore_backups. A
# FILE that does not exist yet is recorded as new, so the restore removes it.
# A symlink is refused. From here until the restart is issued the edit is
# pending (EDIT_PENDING), unless it is a chain-config refresh whose files are
# already copied (EDIT_CC_REFRESHED). rc 1, with an error reported, when the copy
# fails.
edit_backup() {
    local file="$1" i copy sum mg out
    i=0
    while [[ "$i" -lt "${#EDIT_BK_FILES[@]}" ]]; do
        if [[ "${EDIT_BK_FILES[$i]}" == "$file" ]]; then
            return 0
        fi
        i=$((i + 1))
    done
    copy=""
    sum=""
    mg=""
    if [[ -e "$file" || -L "$file" ]]; then
        mg="$(stat -c '%a %G' -- "$file" 2>/dev/null)" || mg=""
        if [[ -L "$file" || -z "$mg" ]] || ! out="$(edit_backup_copy "$file")"; then
            edit_error "could not back up ${file}"
            return 1
        fi
        copy="${out% *}"
        sum="${out##* }"
    fi
    EDIT_BK_FILES+=("$file")
    EDIT_BK_COPIES+=("$copy")
    EDIT_BK_SUMS+=("$sum")
    EDIT_BK_MODES+=("$mg")
    # A refresh whose chain configs are copied is never put back (refresh_chain_configs).
    [[ "$EDIT_CC_REFRESHED" == true ]] || EDIT_PENDING=true
    return 0
}

# edit_bk_changed I -- rc 0 when the I-th file recorded by edit_backup now
# differs from its backup, is new and now exists, or is gone.
edit_bk_changed() {
    local file="${EDIT_BK_FILES[$1]}" copy="${EDIT_BK_COPIES[$1]}"
    if [[ -z "$copy" ]]; then
        [[ -e "$file" ]]
        return
    fi
    [[ ! -e "$file" ]] || ! cmp -s "$copy" "$file"
}

# edit_any_changed -- rc 0 when a file recorded by edit_backup changed
# (edit_bk_changed).
edit_any_changed() {
    local i=0
    while [[ "$i" -lt "${#EDIT_BK_FILES[@]}" ]]; do
        if edit_bk_changed "$i"; then
            return 0
        fi
        i=$((i + 1))
    done
    return 1
}

# edit_only_meta_changed -- rc 0 when .node-meta, the operator's copy of the
# trusted nodes map (<config dir>/trusted-nodes.local.yaml) or both changed and
# no other recorded file did. Both are records these scripts keep and the node
# never reads (it runs with the map merged from the copy, trusted-nodes.yaml,
# through network-config), so such an edit is in place without a restart: an
# admission edit that finds the node already set that way and only fills in a
# key setup-node writes, or the first edit on a host set up by an older release,
# which keeps the map the node already runs with as the copy and records it.
# EDIT_RECORDS_CHANGED then names them for the message ("record in .node-meta",
# "records in .node-meta and trusted-nodes.local.yaml").
edit_only_meta_changed() {
    local i=0 meta copy m=false c=false
    EDIT_RECORDS_CHANGED=""
    meta="$(node_meta_path 2>/dev/null)" || return 1
    copy="$(tn_resolve_config_dir)/trusted-nodes.local.yaml"
    while [[ "$i" -lt "${#EDIT_BK_FILES[@]}" ]]; do
        if edit_bk_changed "$i"; then
            case "${EDIT_BK_FILES[$i]}" in
                "$meta") m=true ;;
                "$copy") c=true ;;
                *) return 1 ;;
            esac
        fi
        i=$((i + 1))
    done
    if [[ "$m" == true && "$c" == true ]]; then
        EDIT_RECORDS_CHANGED="records in .node-meta and ${copy##*/}"
    elif [[ "$c" == true ]]; then
        EDIT_RECORDS_CHANGED="record in ${copy##*/}"
    elif [[ "$m" == true ]]; then
        EDIT_RECORDS_CHANGED="record in .node-meta"
    else
        return 1
    fi
    return 0
}

# edit_restore_backups -- undo the current edit: put back every file
# edit_backup recorded (a file that was new is removed), then reload systemd.
# A backup whose sha256 no longer matches is not used. Each file that cannot
# be restored is reported; rc 1 if there was one.
edit_restore_backups() {
    local i file copy bad=0 rc
    EDIT_PENDING=false
    i=0
    while [[ "$i" -lt "${#EDIT_BK_FILES[@]}" ]]; do
        file="${EDIT_BK_FILES[$i]}"
        copy="${EDIT_BK_COPIES[$i]}"
        if [[ -z "$copy" ]]; then
            rc=0
            if edit_in_data_dir "$file"; then
                tn_as_service_user rm -f -- "$file" 2>/dev/null || rc=$?
            else
                rm -f -- "$file" 2>/dev/null || rc=$?
            fi
            if [[ "$rc" -ne 0 ]]; then
                edit_error "could not remove ${file}"
                bad=1
            fi
        elif ! edit_restore_one "$file" "$copy" "${EDIT_BK_SUMS[$i]}" "${EDIT_BK_MODES[$i]}"; then
            edit_error "could not restore ${file} from ${copy}"
            bad=1
        fi
        i=$((i + 1))
    done
    systemctl daemon-reload >/dev/null 2>&1 || true
    return "$bad"
}

# edit_drop_backups -- delete the backups of an edit that changed nothing.
edit_drop_backups() {
    local c
    for c in ${EDIT_BK_COPIES[@]+"${EDIT_BK_COPIES[@]}"}; do
        if [[ -n "$c" ]]; then
            rm -f "$c" 2>/dev/null || true
        fi
    done
    edit_reset_backups
    return 0
}

# edit_report_backups -- name the backups of an edit that changed something,
# each with the file it belongs to and its sha256.
edit_report_backups() {
    local i
    i=0
    while [[ "$i" -lt "${#EDIT_BK_FILES[@]}" ]]; do
        if [[ -n "${EDIT_BK_COPIES[$i]}" ]]; then
            edit_log "Backup of ${EDIT_BK_FILES[$i]} written: ${EDIT_BK_COPIES[$i]} (sha256 ${EDIT_BK_SUMS[$i]})"
        fi
        i=$((i + 1))
    done
    return 0
}

# edit_wait_say <step|log|warn> <msg> -- progress printer for
# tn_wait_restart_window: a JSON event of the same name in --json mode, a
# print_* line otherwise.
edit_wait_say() {
    case "${1:-}" in
        step) edit_step "${2:-}" ;;
        warn) edit_warn "${2:-}" ;;
        *)    edit_log "${2:-}" ;;
    esac
    return 0
}

# edit_baseline_refresh -- after an edit the restarted node runs with: make the
# host baseline again (tn_host_baseline_refresh, a no-op without HOST_BASELINE=true
# in .node-meta or with a lib/common.sh that lacks it). Its warnings are events in
# --json mode, before the done event. Never fails.
edit_baseline_refresh() {
    if declare -F tn_host_baseline_refresh >/dev/null 2>&1; then
        tn_host_baseline_refresh edit_wait_say
    fi
    return 0
}

# edit_committee_resync -- after an edit the restarted node runs with: bring the
# P2P committee allowlist in step with it when the edit changed one of its inputs
# (node.env, which holds the P2P listener addresses, or bootstrap-peers.yaml or
# trusted-nodes.yaml, which feed its floor) or was the chain-config refresh, which
# replaces the genesis committee.yaml that feeds the floor too (EDIT_CC_REFRESHED,
# whatever its trusted nodes merge recorded, or an edit that recorded no backup at
# all), and P2P_COMMITTEE is on in .node-meta.
# The sync is firewall-setup.sh --p2p-committee sync, run once this run has
# released the update lock, because that run takes the lock itself. A no-op while
# P2P_COMMITTEE is off. A failure is a warning, before the done event, naming the
# command to run: --accept-floor-shrink when the sync kept the saved floor (exit
# 4), the rerun of off when an off did not finish (exit 5), else the sync. Never
# fails.
edit_committee_resync() {
    local f mode rc=0 hit=false
    local -a drop=()
    [[ ${#EDIT_BK_FILES[@]} -gt 0 && "$EDIT_CC_REFRESHED" != true ]] || hit=true
    for f in ${EDIT_BK_FILES[@]+"${EDIT_BK_FILES[@]}"}; do
        case "${f##*/}" in
            node.env|bootstrap-peers.yaml|trusted-nodes.yaml) hit=true ;;
        esac
    done
    [[ "$hit" == "true" ]] || return 0
    mode="$(meta_get P2P_COMMITTEE 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 2 ]]; then
        edit_warn "P2P_COMMITTEE is set more than once in .node-meta, so the P2P committee allowlist was not synced with this edit; remove the extra lines, then run: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee sync"
        return 0
    fi
    [[ "$mode" == "on" ]] || return 0
    edit_unlock
    edit_step "Syncing the P2P committee allowlist with the edit"
    rc=0
    # An edit that replaced trusted-nodes.yaml lets the sync drop the addresses that edit
    # took out of the floor, and only those (--drop-floor-from, the old file's copy).
    for f in ${EDIT_BK_FILES[@]+"${!EDIT_BK_FILES[@]}"}; do
        if [[ "${EDIT_BK_FILES[$f]##*/}" == "trusted-nodes.yaml" && -n "${EDIT_BK_COPIES[$f]}" \
              && -f "${EDIT_BK_COPIES[$f]}" && ! -L "${EDIT_BK_COPIES[$f]}" ]]; then
            drop+=(--drop-floor-from "${EDIT_BK_COPIES[$f]}")
        fi
    done
    bash "${SCRIPT_DIR}/firewall-setup.sh" --p2p-committee sync ${drop[@]+"${drop[@]}"} < /dev/null 3>&- || rc=$?
    case "$rc" in
        0) ;;
        3) edit_warn "The P2P committee allowlist keeps its last-good set for now (the node may not answer yet after its restart); telcoin-p2p-allow-sync.timer syncs it again within 5 minutes." ;;
        4) edit_warn "The P2P committee allowlist floor keeps addresses that the bootstrap peers map, the trusted nodes map and the genesis committee.yaml no longer hold (firewall-setup.sh exit 4, which names them), so they stay allowed; if they were taken out on purpose, drop them with: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee sync --accept-floor-shrink" ;;
        5) edit_warn "The P2P committee allowlist was not synced with this edit: a --p2p-committee off did not finish (firewall-setup.sh exit 5); finish it with: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee off" ;;
        *) edit_warn "The P2P committee allowlist was not synced with this edit (firewall-setup.sh exit ${rc}); run: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee sync" ;;
    esac
    return 0
}

# edit_epoch_wait -- called just before the node restarts (before it stops, for
# the BLS passphrase), after the lock is held, and never before a rollback
# restart. When the node votes in the current committee and the epoch boundary
# is close, tn_wait_restart_window (lib/common.sh) holds the restart until the
# epoch has closed and settled, at most TN_EPOCH_WAIT_MAX seconds.
# --no-epoch-wait or TN_SKIP_EPOCH_WAIT=1 skips the wait, never the committee
# quorum check before it (tn_committee_down_guard; --allow-quorum-risk
# overrides), which runs again after the wait, right before the restart. A
# refusal by either is the only way it returns 1: nothing is stopped.
edit_quorum_guard() {
    if declare -F tn_committee_down_guard >/dev/null 2>&1 \
        && ! tn_committee_down_guard "$(tn_local_rpc_url)" edit_wait_say; then
        edit_wait_say warn "Not restarting ${TARGET_SERVICE}: the committee check refused it. Run again later, or with --allow-quorum-risk for a coordinated restart."
        return 1
    fi
    return 0
}
edit_epoch_wait() {
    edit_quorum_guard || return 1
    if [[ "$NO_EPOCH_WAIT" == "true" ]]; then
        edit_wait_say log "Not waiting for the epoch boundary (--no-epoch-wait)."
        return 0
    fi
    if [[ "${TN_SKIP_EPOCH_WAIT:-}" == "1" ]]; then
        edit_wait_say log "Not waiting for the epoch boundary (TN_SKIP_EPOCH_WAIT=1)."
        return 0
    fi
    tn_wait_restart_window "$(tn_local_rpc_url)" edit_wait_say
    edit_quorum_guard || return 1
    return 0
}

# =============================================================================
# FIELD SETTERS
#
# One function per field that edits a launch flag or parameters.yaml, shared by
# the menu and --set. Each validates its value, records every file it is about
# to change with edit_backup, and makes the change. rc 0 saved (possibly
# nothing differed; the caller checks with edit_any_changed), rc 1 refused or
# failed, with the reason reported and the caller restoring the backups. The
# lock is held and the restart is left to the caller.
# =============================================================================

# edit_launch_unambiguous -- rc 0 unless TARGET_LAUNCH_FILE holds more than one
# node command with --http. Then it is not clear which one starts the node, and
# the tn_launch_flag_* helpers would edit only the first and leave the other
# stale, so every edit of the launch file is refused with the reason.
edit_launch_unambiguous() {
    local n
    n="$(launch_node_commands "$TARGET_LAUNCH_FILE")"
    if [[ "$n" =~ ^[0-9]+$ ]] && [[ "$n" -gt 1 ]]; then
        edit_error "${TARGET_LAUNCH_FILE} has ${n} node commands with --http, so it is not clear which one starts the node. edit-config changes a launch file only when it has exactly one; remove or comment out the others and try again."
        return 1
    fi
    return 0
}

# edit_launch_spec -- set EDIT_SPEC to the runner spec (docker:<image> or
# binary:<path>) of the node command in TARGET_LAUNCH_FILE (tn_launch_runner).
# Every launch-flag edit starts here, so a launch file the parser cannot read,
# or one with more than one node command, is never edited.
edit_launch_spec() {
    local rc=0
    edit_launch_unambiguous || return 1
    EDIT_SPEC="$(tn_launch_runner "$TARGET_LAUNCH_FILE" 2>/dev/null)" || rc=$?
    case "$rc" in
        0) return 0 ;;
        1) edit_error "${TARGET_LAUNCH_FILE} starts the node with neither a docker image nor a node binary this script recognises; edit it by hand" ;;
        2) edit_error "${TARGET_LAUNCH_FILE} has no node command with --http; edit it by hand" ;;
        3) edit_error "the node command in ${TARGET_LAUNCH_FILE} cannot be parsed; edit it by hand" ;;
        *) edit_error "cannot read ${TARGET_LAUNCH_FILE}" ;;
    esac
    return 1
}

# edit_need_flag SPEC FLAG -- rc 0 when `node --help` of the installed release
# lists FLAG (tn_node_has_flag); otherwise report why and return 1.
edit_need_flag() {
    local rc=0
    tn_node_has_flag "$1" "$2" || rc=$?
    case "$rc" in
        0) return 0 ;;
        1) edit_error "the installed release has no $2; update the node first" ;;
        *) edit_error "could not run the node binary (${1}) to check for $2" ;;
    esac
    return 1
}

# edit_flag_change set|unset FLAG [VALUE] -- one tn_launch_flag_set or
# tn_launch_flag_unset on TARGET_LAUNCH_FILE. rc 0 when the flag is now as
# asked (the helper's "no change needed" included); 1, reported, when the
# helper refused or failed, in which case it left the file untouched.
edit_flag_change() {
    local op="$1" flag="$2" rc=0
    if [[ "$op" == "set" && $# -ge 3 ]]; then
        tn_launch_flag_set "$TARGET_LAUNCH_FILE" "$flag" "$3" || rc=$?
    elif [[ "$op" == "set" ]]; then
        tn_launch_flag_set "$TARGET_LAUNCH_FILE" "$flag" || rc=$?
    else
        tn_launch_flag_unset "$TARGET_LAUNCH_FILE" "$flag" || rc=$?
    fi
    case "$rc" in
        0|1) return 0 ;;
        2) edit_error "${TARGET_LAUNCH_FILE} has no node command with --http, so ${flag} cannot be changed there; edit it by hand" ;;
        3) edit_error "${TARGET_LAUNCH_FILE} cannot be edited automatically (the node command ends in a comment or cannot be parsed); change ${flag} by hand" ;;
        *) edit_error "could not write ${TARGET_LAUNCH_FILE}" ;;
    esac
    return 1
}

# set_metrics VALUE -- IPv4:PORT adds --metrics to the node command or changes
# it; off removes it.
set_metrics() {
    local value="$1"
    if [[ "$value" != "off" ]] && ! validate_ip_port "$value"; then
        edit_error "invalid metrics address (want IPv4:PORT or off): ${value}"
        return 1
    fi
    # Metrics stay on loopback unless a root operator says otherwise at the
    # console; the UI (--json) never can.
    if [[ "$value" != "off" && "$value" != 127.0.0.1:* ]] \
        && { [[ "$ALLOW_PUBLIC_METRICS" != "true" ]] || [[ "$JSON_MODE" == "true" ]]; }; then
        edit_error "metrics bind to 127.0.0.1 only (got ${value}); a root operator can pass --allow-public-metrics outside --json mode"
        return 1
    fi
    edit_launch_spec || return 1
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    if [[ "$value" == "off" ]]; then
        edit_flag_change unset --metrics || return 1
    else
        edit_flag_change set --metrics "$value" || return 1
    fi
    return 0
}

# peers_file_ok FILE -- rc 0 when FILE can be a bootstrap peers file: a
# readable, non-empty regular file of at most 64 KiB that its group and other
# users can read too. The read bits matter because the map does not stay
# private anyway: the installed copy is 0644, and the check passes the map on
# the command line of the node binary, where other local users can see it.
# Otherwise rc 1, with the reason on stdout. Mirrors setup-node.sh.
peers_file_ok() {
    _edit_map_file_ok "$1" peers "bootstrap peers" "the installed copy is world-readable (0644) and the check passes the map on the command line of the node binary, where other users can see it"
}

# trusted_nodes_file_ok FILE -- rc 0 when FILE can be a trusted nodes map, by the
# rules of a peers file: the map never reaches a command line, but it does not
# stay private either (the installed copy is 0644, so the service user can read
# it), and a list of hubs never comes near 64 KiB. Otherwise rc 1, with the
# reason on stdout. Mirrors setup-node.sh.
trusted_nodes_file_ok() {
    _edit_map_file_ok "$1" "trusted nodes" "trusted nodes" "the installed copy is world-readable (0644)"
}

# _edit_map_file_ok FILE KIND NAME WHY -- the checks of peers_file_ok and
# trusted_nodes_file_ok. KIND names the file in the refusal of one that other
# users cannot read, WHY ends that refusal; NAME names it in the size refusal.
_edit_map_file_ok() {
    local f="$1" kind="$2" name="$3" why="$4" mode size
    if [[ ! -f "$f" || ! -r "$f" ]]; then
        printf '%s is not a readable regular file' "$f"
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
        printf '%s is mode %s: other users cannot read it. edit-config accepts only a %s file that others can already read, because %s. Run chmod 644 %s first' "$f" "$mode" "$kind" "$why" "$f"
        return 1
    fi
    size="$(wc -c < "$f" 2>/dev/null | tr -d '[:space:]')"
    if [[ ! "$size" =~ ^[0-9]+$ ]]; then
        printf 'could not read the size of %s' "$f"
        return 1
    fi
    if [[ "$size" -eq 0 ]]; then
        printf '%s is empty' "$f"
        return 1
    fi
    if [[ "$size" -gt "$PEERS_MAX_BYTES" ]]; then
        printf '%s is %s bytes; a %s file can be at most 64 KiB' "$f" "$size" "$name"
        return 1
    fi
    return 0
}

# set_bootstrap_peers VALUE -- VALUE is an absolute path to a YAML or JSON map
# of peers keyed by BLS public key, which the node dials at start instead of
# the bootstrap servers in its genesis; or none. Every network_address in it
# must be one the node can dial (tn_map_addr_check: an IP address, UDP, QUIC
# v1), the installed release checks the map itself (tn_node_parse_check), which
# accepts a DNS name the node never resolves, the file is installed as
# <config dir>/bootstrap-peers.yaml (0644, root), and the node command gets
# --bootstrap-peers "$(cat <that file>)", which the start wrapper expands at
# each start. A systemd unit cannot run that $(cat ...), so a node started
# straight from its unit is refused. none removes the flag and the file. The
# parse check is the only time a run hands the map to a node binary, and it
# comes after every check on the file. With an admission mode recorded, the
# committee_peers entry of network-config follows the new map
# (edit_admission_follow_peers).
set_bootstrap_peers() {
    local value="$1" peers spec tmp msg rc
    peers="$(tn_resolve_config_dir)/bootstrap-peers.yaml"
    edit_launch_spec || return 1
    spec="$EDIT_SPEC"
    if [[ "$value" == "none" ]]; then
        edit_backup "$TARGET_LAUNCH_FILE" || return 1
        edit_flag_change unset --bootstrap-peers || return 1
        if [[ -e "$peers" ]]; then
            edit_backup "$peers" || return 1
            if ! rm -f "$peers"; then
                edit_error "could not remove ${peers}"
                return 1
            fi
        fi
        edit_admission_follow_peers || return 1
        return 0
    fi
    if [[ "$TARGET_LAUNCH_FILE" == *.service ]]; then
        edit_error "bootstrap_peers needs a start wrapper: this node starts from the systemd unit ${TARGET_LAUNCH_FILE}, and systemd cannot run the \$(cat ...) that loads the peers file at each start. Convert the unit to a start wrapper first."
        return 1
    fi
    if [[ "$value" != /* ]]; then
        edit_error "bootstrap_peers takes an absolute path or none, not ${value}"
        return 1
    fi
    if ! msg="$(peers_file_ok "$value")"; then
        edit_error "${msg}."
        return 1
    fi
    edit_need_flag "$spec" --bootstrap-peers || return 1

    # Check the staged copy, so what gets installed is exactly what the node
    # accepted. cp -p gives the copy the mode of the file it actually read, so
    # a path swapped since the check above is caught before the map reaches a
    # process list. $(cat) drops trailing newlines here as it does in the
    # wrapper.
    tmp="${peers}.new.$$"
    EDIT_TMP="$tmp"
    if ! cp -p "$value" "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        edit_error "could not copy ${value} to ${tmp}"
        return 1
    fi
    if ! peers_file_ok "$tmp" >/dev/null; then
        rm -f "$tmp"
        edit_error "${value} changed while it was being copied. Check the file and try again."
        return 1
    fi
    # The parse check below takes an address the node never dials (a DNS name,
    # TCP), so the addresses are checked first.
    if ! msg="$(tn_map_addr_check "$tmp")"; then
        rm -f "$tmp"
        edit_error "${value} is not a bootstrap peers map the node can use: ${msg}."
        return 1
    fi
    edit_log "Checking ${value} with the node binary (${spec})"
    rc=0
    msg="$(tn_node_parse_check "$spec" --bootstrap-peers "$(cat "$tmp")")" || rc=$?
    msg="${msg#error: }"
    if [[ "$rc" -ne 0 ]]; then
        rm -f "$tmp"
        if [[ "$rc" -eq 1 ]]; then
            edit_error "the node rejects ${value} as a --bootstrap-peers map (${msg}). Each key must be a node's BLS public key and each value the primary and workers entries from that node's node-info.yaml."
        else
            edit_error "could not check ${value} with the node binary: ${msg}"
        fi
        return 1
    fi
    if [[ -f "$peers" ]] && cmp -s "$tmp" "$peers"; then
        rm -f "$tmp"
    else
        if ! chmod 0644 "$tmp" || ! chown 0:0 "$tmp"; then
            rm -f "$tmp"
            edit_error "could not give ${tmp} mode 0644 and owner root"
            return 1
        fi
        if ! edit_backup "$peers"; then
            rm -f "$tmp"
            return 1
        fi
        if ! mv -f "$tmp" "$peers"; then
            rm -f "$tmp"
            edit_error "could not install ${peers}"
            return 1
        fi
    fi
    EDIT_TMP=""
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    edit_flag_change set --bootstrap-peers "\"\$(cat ${peers})\"" || return 1
    edit_admission_follow_peers || return 1
    return 0
}

# set_state_export VALUE -- off removes --enable-state-export and
# --state-export-keep; unlimited sets the first (the node writes the execution
# state at every epoch boundary and keeps every export) and removes the second;
# N sets both, so only the last N epochs are kept. The installed release must
# list each flag it gets.
set_state_export() {
    local value="$1" spec
    case "$value" in
        off|unlimited) ;;
        *)
            if [[ ! "$value" =~ ^[1-9][0-9]{0,5}$ ]]; then
                edit_error "state_export takes off, unlimited or a number of epochs from 1 to 999999, not ${value}"
                return 1
            fi
            ;;
    esac
    edit_launch_spec || return 1
    spec="$EDIT_SPEC"
    if [[ "$value" != "off" ]]; then
        edit_need_flag "$spec" --enable-state-export || return 1
        if [[ "$value" != "unlimited" ]]; then
            edit_need_flag "$spec" --state-export-keep || return 1
        fi
    fi
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    case "$value" in
        off)
            edit_flag_change unset --state-export-keep || return 1
            edit_flag_change unset --enable-state-export || return 1
            ;;
        unlimited)
            edit_flag_change set --enable-state-export || return 1
            edit_flag_change unset --state-export-keep || return 1
            ;;
        *)
            edit_flag_change set --enable-state-export || return 1
            edit_flag_change set --state-export-keep "$value" || return 1
            ;;
    esac
    return 0
}

# The node reads its admission settings from three top-level entries of
# <data dir>/network-config (admission, trusted_nodes, committee_peers); no flag
# carries them. tn_network_config_render writes the three together, so each edit
# below renders the whole set again from what .node-meta records (ADMISSION_MODE,
# TRUSTED_NODES_LOCAL_FILE) and the bootstrap peers map the node command loads.
# The trusted nodes map it writes is merged first (edit_trusted_merge), as setup-node
# merges it: the operator's map, kept as <config dir>/trusted-nodes.local.yaml, and in
# mode closed the nodes the network publishes. network-config, both maps and
# .node-meta are recorded with edit_backup before they change: a node that does not
# come back healthy, a refused restart or a stopped run puts them back byte for
# byte, network-config read and written by the service user (edit_backup_copy,
# edit_restore_one).

# edit_admission_recorded -- set EDIT_ADM_MODE, EDIT_ADM_LOCAL, EDIT_ADM_LEGACY and
# EDIT_ADM_TRUSTED from ADMISSION_MODE, TRUSTED_NODES_LOCAL_FILE and TRUSTED_NODES_FILE
# in .node-meta, as setup-node writes them (empty when absent). A host set up by an
# older release has no TRUSTED_NODES_LOCAL_FILE: there TRUSTED_NODES_FILE named the
# operator's map as it was installed, so it is the operator's map (EDIT_ADM_LEGACY
# true), which edit_trusted_merge keeps as the copy before it merges. rc 1, reported,
# when a key is set more than once.
edit_admission_recorded() {
    local key v rc
    EDIT_ADM_MODE=""
    EDIT_ADM_LOCAL=""
    EDIT_ADM_LEGACY=false
    EDIT_ADM_TRUSTED=""
    for key in ADMISSION_MODE TRUSTED_NODES_LOCAL_FILE TRUSTED_NODES_FILE; do
        rc=0
        v="$(meta_get "$key" 2>/dev/null)" || rc=$?
        if [[ $rc -eq 2 ]]; then
            edit_error "${key} is set more than once in .node-meta; remove the extra lines first"
            return 1
        fi
        if [[ $rc -ne 0 ]]; then
            [[ "$key" != TRUSTED_NODES_LOCAL_FILE ]] || EDIT_ADM_LEGACY=true
            v=""
        fi
        case "$key" in
            ADMISSION_MODE) EDIT_ADM_MODE="$v" ;;
            TRUSTED_NODES_LOCAL_FILE) EDIT_ADM_LOCAL="$v" ;;
            *)
                EDIT_ADM_TRUSTED="$v"
                [[ "$EDIT_ADM_LEGACY" != true ]] || EDIT_ADM_LOCAL="$v"
                ;;
        esac
    done
    return 0
}

# edit_recorded_mode_ok -- rc 0 when EDIT_ADM_MODE is empty or open, grace or
# closed; otherwise rc 1, reported.
edit_recorded_mode_ok() {
    case "$EDIT_ADM_MODE" in
        ""|open|grace|closed) return 0 ;;
    esac
    edit_error "ADMISSION_MODE=${EDIT_ADM_MODE} in .node-meta is not open, grace or closed; set admission first"
    return 1
}

# edit_node_release -- the release the node command runs, as
# tn_node_supports_admission judges it, from EDIT_SPEC: for a binary the first
# line of the version marker beside it (telcoin-network.version, written by
# setup-node and update-node), for a docker image the release .node-meta records
# for its digest (tn_docker_recorded_tag), else the image itself. Empty when
# neither is known.
edit_node_release() {
    local img bin marker v=""
    case "$EDIT_SPEC" in
        docker:*)
            img="${EDIT_SPEC#docker:}"
            v="$(tn_docker_recorded_tag "$img" 2>/dev/null)" || v="$img"
            ;;
        binary:*)
            bin="${EDIT_SPEC#binary:}"
            marker="${bin%/*}/telcoin-network.version"
            if [[ -f "$marker" && ! -L "$marker" ]]; then
                v="$(head -n 1 -- "$marker" 2>/dev/null)" || v=""
            fi
            ;;
    esac
    printf '%s\n' "$v"
}

# edit_admission_release_ok -- rc 0 when the installed release reads the
# admission settings (tn_node_supports_admission: MIN_ADMISSION_VERSION or
# later). An older one ignores them, so the host would look configured while the
# node admits as it always did: rc 1, reported. A release that cannot be told (a
# digest no release names, no version marker, a build of a branch) gets a
# warning and passes, as in setup-node.
edit_admission_release_ok() {
    local ver rc=0
    edit_launch_spec || return 1
    ver="$(edit_node_release)"
    tn_node_supports_admission "$ver" || rc=$?
    case "$rc" in
        0) ;;
        1)
            edit_error "the admission settings need node release ${MIN_ADMISSION_VERSION} or later, and this node runs ${ver}, which ignores them; update the node first"
            return 1
            ;;
        *) edit_warn "could not tell whether the installed release (${ver:-unknown}) is ${MIN_ADMISSION_VERSION} or later, which the admission settings need (an older one ignores them); writing them anyway" ;;
    esac
    return 0
}

# edit_admission_render MODE TRUSTED -- write the admission settings into
# network-config with tn_network_config_render (run as the service user): MODE,
# TRUSTED (the installed trusted nodes map, or none) and, as committee_peers, the
# installed bootstrap peers map when the node command loads one and it lists every
# validator of the data dir's genesis committee.yaml (tn_committee_peers_check: a
# node whose committee_peers misses one does not start at epoch 0), else none; a
# map left out is warned about (said in one ordinary line instead when it is the
# network's pinned bootstrap_servers.yaml, edit_peers_servers) and stays installed
# and on the launch line. The file is recorded with edit_backup first. The renderer
# leaves the file as it was when it refuses or fails, and its reason becomes the
# edit's error.
edit_admission_render() {
    local mode="$1" trusted="$2" committee=none dd nc out line reason="" rc=0 msg=""
    dd="$(detect_data_dir)" || dd=""
    dd="${dd%/}"
    if [[ -z "$dd" || ! -d "$dd" ]]; then
        edit_error "cannot find the node's data dir, which holds network-config"
        return 1
    fi
    nc="${dd}/network-config"
    if tn_launch_flag_get "$TARGET_LAUNCH_FILE" --bootstrap-peers >/dev/null 2>&1; then
        committee="$(tn_resolve_config_dir)/bootstrap-peers.yaml"
    fi
    if [[ "$committee" != none ]] && ! msg="$(tn_committee_peers_check "$dd" "$committee")"; then
        # The published bootstrap servers lack the genesis validators by design: that
        # is the map of every node outside the genesis committee, said in one line.
        if edit_peers_servers; then
            edit_log "committee_peers is not written: the bootstrap peers are the published bootstrap servers, not the genesis validators."
        else
            edit_warn "$msg"
        fi
        committee=none
    fi
    edit_backup "$nc" || return 1
    out="$(tn_network_config_render "$dd" "$mode" "$trusted" "$committee" 2>&1)" || rc=$?
    if [[ $rc -ne 0 ]]; then
        # the renderer's own [ERROR] line says why
        while IFS= read -r line; do
            case "$line" in
                *"[ERROR]"*) reason="${line#*\[ERROR\]}" ;;
            esac
        done <<< "$out"
        reason="${reason#"$RESET"}"
        reason="${reason# }"
        edit_error "${reason:-the admission settings could not be written to ${nc}}"
        return 1
    fi
    edit_log "Admission settings written to ${nc}: mode ${mode}, trusted nodes ${trusted}, committee peers ${committee}"
    return 0
}

# edit_admission_meta KEY VALUE -- record KEY=VALUE in .node-meta (meta_set)
# after edit_backup has recorded the file, so a rollback puts the record back
# with network-config. A value already recorded is left alone, because meta_set
# moves the line it writes to the end; an absent key is written, an empty value
# too, so .node-meta names the key as setup-node writes it.
edit_admission_meta() {
    local key="$1" val="$2" meta cur rc=0
    cur="$(meta_get "$key" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 0 && "$cur" == "$val" ]]; then
        return 0
    fi
    meta="$(node_meta_path 2>/dev/null)" || meta=""
    if [[ -z "$meta" ]]; then
        edit_error "no .node-meta to record ${key} in"
        return 1
    fi
    edit_backup "$meta" || return 1
    if ! meta_set "$key" "$val" "$meta"; then
        edit_error "could not record ${key}=${val} in ${meta}"
        return 1
    fi
    return 0
}

# edit_admission_record MODE LOCAL TRUSTED -- record ADMISSION_MODE=MODE,
# TRUSTED_NODES_LOCAL_FILE=LOCAL and TRUSTED_NODES_FILE=TRUSTED
# (edit_admission_meta), all three keys, as setup-node writes them.
edit_admission_record() {
    edit_admission_meta ADMISSION_MODE "$1" || return 1
    edit_admission_meta TRUSTED_NODES_LOCAL_FILE "$2" || return 1
    edit_admission_meta TRUSTED_NODES_FILE "$3"
}

# edit_remove FILE -- remove FILE, recorded with edit_backup first, when it exists.
# rc 1, reported, when it cannot be.
edit_remove() {
    [[ -e "$1" || -L "$1" ]] || return 0
    edit_backup "$1" || return 1
    if ! rm -f -- "$1"; then
        edit_error "could not remove ${1}"
        return 1
    fi
    return 0
}

# edit_peers_committee NETWORK -- rc 0 when the node command loads the installed
# bootstrap peers map (<config dir>/bootstrap-peers.yaml) and that map is NETWORK's
# pinned committee_peers.yaml (its sha256 is tn_committee_peers_pin's), whichever run
# installed it: the genesis validators' peer map a genesis validator dials at start.
edit_peers_committee() {
    local pin got
    pin="$(tn_committee_peers_pin "${1:-}" 2>/dev/null)" || pin=""
    [[ -n "$pin" ]] || return 1
    tn_launch_flag_get "$TARGET_LAUNCH_FILE" --bootstrap-peers >/dev/null 2>&1 || return 1
    got="$(sha256sum < "$(tn_resolve_config_dir)/bootstrap-peers.yaml" 2>/dev/null)" || got=""
    [[ "${got%% *}" == "$pin" ]]
}

# edit_peers_servers -- rc 0 when the installed bootstrap peers map
# (<config dir>/bootstrap-peers.yaml) is the network's pinned bootstrap_servers.yaml
# (its sha256 is tn_chain_config_extra_pin's for that file).
edit_peers_servers() {
    local pin got
    pin="$(tn_chain_config_extra_pin "$(tn_detect_network 2>/dev/null)" bootstrap_servers.yaml 2>/dev/null)" || pin=""
    [[ -n "$pin" ]] || return 1
    got="$(sha256sum < "$(tn_resolve_config_dir)/bootstrap-peers.yaml" 2>/dev/null)" || got=""
    [[ "${got%% *}" == "$pin" ]]
}

# edit_trusted_keep SRC [installed] -- check the operator's trusted nodes map SRC and
# install it as the operator's copy, <config dir>/trusted-nodes.local.yaml
# (edit_trusted_install, on a root-only temp file), then name the copy in
# EDIT_ADM_LOCAL. "installed" says SRC is the map the node already runs with (an
# older host's TRUSTED_NODES_FILE): a node binary that cannot be run to check it is
# then warned about, as the merged map's check is, instead of refusing the edit.
# rc 1, reported, otherwise.
edit_trusted_keep() {
    local src="$1" copy tmp rc=0
    copy="$(tn_resolve_config_dir)/trusted-nodes.local.yaml"
    tmp="$(mktemp "${TMPDIR:-/tmp}/tn-trusted.XXXXXX" 2>/dev/null)" || tmp=""
    if [[ -z "$tmp" ]]; then
        edit_error "could not make a temp file to check ${src} in"
        return 1
    fi
    EDIT_TMP="$tmp"
    edit_trusted_install "$src" "$tmp" "$copy" "${2:-}" || rc=$?
    rm -f -- "$tmp"
    EDIT_TMP=""
    [[ $rc -eq 0 ]] || return 1
    EDIT_ADM_LOCAL="$copy"
    EDIT_ADM_LEGACY=false
    return 0
}

# edit_trusted_merge MODE [DIR] -- install the trusted nodes map the node runs with,
# <config dir>/trusted-nodes.yaml, as setup-node's setup_trusted_nodes_merge does
# (this repository's #105), for edit_admission_write to put into network-config. The
# operator's map is EDIT_ADM_LOCAL (edit_admission_recorded): the copy, none (no
# trusted node at all: nothing is merged and the installed map goes) or empty (no
# entries of the operator's). On a host set up by an older release (EDIT_ADM_LEGACY)
# the map TRUSTED_NODES_FILE names is checked and kept as the copy first
# (edit_trusted_keep; a node binary that cannot be run to check the map the node
# already runs with warns, as for the merged map), and TRUSTED_NODES_LOCAL_FILE is
# recorded at once (edit_admission_meta), so no later stop leaves the merged map
# where .node-meta still names the operator's; a copy already there with other
# bytes is refused, naming both files. In mode closed, the network's
# pinned trusted_nodes.yaml and bootstrap_servers.yaml in DIR (default
# tn_chain_configs_dir NETWORK, where menu 13 puts them) are merged in, each
# checked against its pin first. tn_trusted_nodes_merge
# makes the map: the operator's entries, then the published ones they do not name,
# never this node's own key; the bootstrap peers map is compared too when it is the
# pinned committee_peers.yaml (edit_peers_committee), never merged. Open and grace,
# and a network that pins neither file, get the operator's map alone, byte for byte.
# A non-empty map is checked as the operator's is (trusted_nodes_file_ok,
# tn_trusted_nodes_shape_ok with the workers of the data dir, then the installed
# release EDIT_SPEC: tn_trusted_nodes_node_check) and installed root 0644 through
# tn_write_root_file after edit_backup, unless the file already holds those bytes; an
# empty one removes the file. Sets EDIT_ADM_TRUSTED (the map, or empty) and says what
# went in. rc 1, reported, when the recorded copy is missing, a pinned file is missing
# or changed in DIR (named, with menu 13 when DIR is the default), or the merge or a
# check refuses; nothing has been written then except the copy of an older host's map
# and its record, which the caller's rollback puts back.
edit_trusted_merge() {
    local mode="$1" dir="${2:-}" hint="" net cfg dest key f tmp out msg dd rc=0 n
    local mine=none published=none servers=none peers=none o=0 p=0 b=0 merged_from="" list="" tag copy
    cfg="$(tn_resolve_config_dir)"
    dest="${cfg}/trusted-nodes.yaml"
    EDIT_ADM_TRUSTED=""
    if [[ "$EDIT_ADM_LOCAL" == none ]]; then
        edit_remove "$dest" || return 1
        return 0
    fi
    net="$(tn_detect_network 2>/dev/null)" || net=""
    if [[ -z "$dir" ]]; then
        dir="$(tn_chain_configs_dir "$net")"
        hint="; run menu 13 (Refresh Chain Configs) first"
    fi
    if [[ -n "$EDIT_ADM_LOCAL" && ! -f "$EDIT_ADM_LOCAL" ]]; then
        key=TRUSTED_NODES_LOCAL_FILE
        [[ "$EDIT_ADM_LEGACY" != true ]] || key=TRUSTED_NODES_FILE
        edit_error "${key} in .node-meta names ${EDIT_ADM_LOCAL}, which is missing; set trusted_nodes to the map again, or to none, first"
        return 1
    fi
    if [[ "$mode" == closed ]]; then
        for f in trusted_nodes.yaml bootstrap_servers.yaml; do
            [[ -n "$(tn_chain_config_extra_pin "$net" "$f" 2>/dev/null)" ]] || continue
            if ! tn_chain_config_extra_check "$dir" "$net" "$f" edit_wait_say; then
                edit_error "the pinned ${f} is missing or changed in ${dir}${hint}"
                return 1
            fi
            if [[ "$f" == trusted_nodes.yaml ]]; then
                published="${dir}/${f}"
            else
                servers="${dir}/${f}"
            fi
        done
    fi
    dd="$(detect_data_dir 2>/dev/null)" || dd=""
    dd="${dd%/}"
    if [[ -z "$dd" || ! -d "$dd" ]]; then
        edit_error "cannot find the node's data dir, which holds node-info.yaml"
        return 1
    fi
    edit_launch_spec || return 1
    if [[ "$EDIT_ADM_LEGACY" == true && -n "$EDIT_ADM_LOCAL" ]]; then
        # A copy with other bytes is what a run stopped before the record below
        # leaves: the merged map in TRUSTED_NODES_FILE's file, the operator's in the
        # copy. Neither is taken as the operator's.
        copy="${cfg}/trusted-nodes.local.yaml"
        if [[ -e "$copy" || -L "$copy" ]] && ! cmp -s "$EDIT_ADM_LOCAL" "$copy"; then
            edit_error "TRUSTED_NODES_FILE in .node-meta names ${EDIT_ADM_LOCAL} as your trusted nodes map (a host set up by an older release), but ${copy} already exists and differs from it: an edit stopped after it merged the published nodes into ${EDIT_ADM_LOCAL} leaves them that way, so neither is taken as yours. Check ${copy}, then set trusted_nodes to your map again (${copy} itself, if it is yours), or to default or none"
            return 1
        fi
        edit_trusted_keep "$EDIT_ADM_LOCAL" installed || return 1
        # Recorded now, while the edit is pending and before the merged map replaces
        # the operator's: menu 13 stops being pending once the chain configs are
        # copied, before edit_admission_write records the keys.
        edit_admission_meta TRUSTED_NODES_LOCAL_FILE "$EDIT_ADM_LOCAL" || return 1
    fi
    EDIT_ADM_LEGACY=false
    [[ -z "$EDIT_ADM_LOCAL" ]] || mine="$EDIT_ADM_LOCAL"
    if edit_peers_committee "$net"; then
        peers="${cfg}/bootstrap-peers.yaml"
    fi
    for f in "$mine" "$published" "$servers"; do
        [[ "$f" == none ]] || merged_from="${merged_from:+${merged_from}, }${f}"
    done
    tmp="$(mktemp "${TMPDIR:-/tmp}/tn-trusted.XXXXXX" 2>/dev/null)" || tmp=""
    if [[ -z "$tmp" ]]; then
        edit_error "could not make a temp file to merge the trusted nodes map in"
        return 1
    fi
    EDIT_TMP="$tmp"
    out="$(tn_trusted_nodes_merge "$tmp" "$dd" "$mine" "$published" "$servers" "$peers" edit_wait_say)" || rc=$?
    if [[ $rc -ne 0 ]]; then
        rm -f -- "$tmp"
        EDIT_TMP=""
        out="${out%.}"
        edit_error "${out:-the trusted nodes map could not be merged}."
        return 1
    fi
    read -r o p b <<<"$out"
    n=$(( o + p + b ))
    # Empty: a union with no entry. A byte copy of the operator's map is never taken
    # for empty, whatever the count: the checks below judge it.
    if [[ ! -s "$tmp" ]]; then
        rm -f -- "$tmp"
        EDIT_TMP=""
        if [[ -e "$dest" || -L "$dest" ]]; then
            edit_remove "$dest" || return 1
            edit_ok "Trusted nodes: none; ${dest} removed"
        fi
        return 0
    fi
    msg=""
    if ! chmod 0644 "$tmp" 2>/dev/null || ! msg="$(trusted_nodes_file_ok "$tmp")" \
        || ! msg="$(tn_trusted_nodes_shape_ok "$tmp" "$(tn_local_worker_count "$dd")")"; then
        rm -f -- "$tmp"
        EDIT_TMP=""
        edit_error "the trusted nodes map merged from ${merged_from}: ${msg:-its temp file ${tmp} could not be made readable}; it was not installed"
        return 1
    fi
    rc=0
    msg="$(tn_trusted_nodes_node_check "$EDIT_SPEC" "$tmp")" || rc=$?
    case "$rc" in
        0) ;;
        1)
            rm -f -- "$tmp"
            EDIT_TMP=""
            edit_error "the node rejects the trusted nodes map merged from ${merged_from} (${msg}); it was not installed. Each network_key and network_address (its IP address and /p2p peer id) must be the node's own, as in its node-info.yaml."
            return 1
            ;;
        *) edit_warn "could not check the trusted nodes map merged from ${merged_from} with the node binary (${msg}); installing it unchecked" ;;
    esac
    # The same bytes are not written again, so an edit that changes nothing here
    # leaves the file as it was.
    if [[ -L "$dest" || ! -f "$dest" ]] || ! cmp -s "$tmp" "$dest"; then
        rc=0
        if ! edit_backup "$dest"; then
            rc=1
        elif ! tn_write_root_file "$dest" 0644 < "$tmp"; then
            edit_error "could not install ${dest}"
            rc=1
        fi
        if [[ $rc -ne 0 ]]; then
            rm -f -- "$tmp"
            EDIT_TMP=""
            return 1
        fi
    fi
    rm -f -- "$tmp"
    EDIT_TMP=""
    EDIT_ADM_TRUSTED="$dest"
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
        tag="$(tn_chain_configs_tag "$net" 2>/dev/null)" || tag=""
        [[ -z "$tag" ]] || list="${list} at ${tag}"
    fi
    edit_ok "Trusted nodes: ${n} installed in ${dest}: ${list}"
    return 0
}

# edit_admission_write MODE -- after edit_trusted_merge: network-config again with
# MODE and the merged map (edit_admission_render), the three records
# (edit_admission_record), then the notes on a closed node
# (edit_admission_closed_warn). rc 1, reported, when the render or a record fails.
edit_admission_write() {
    edit_admission_render "$1" "${EDIT_ADM_TRUSTED:-none}" || return 1
    edit_admission_record "$1" "$EDIT_ADM_LOCAL" "$EDIT_ADM_TRUSTED" || return 1
    edit_admission_closed_warn "$1" "${EDIT_ADM_TRUSTED:-none}"
}

# edit_admission_follow_peers -- after a bootstrap_peers edit, with an admission
# mode recorded: merge the trusted nodes map again (edit_trusted_merge, which compares
# a genesis validator's committee_peers.yaml with it) and write network-config again
# (edit_admission_write), so committee_peers holds the map the node command now
# loads, or nothing (also when that map does not list the whole genesis committee).
# Without a mode nothing is merged or written. A record that cannot be used refuses
# the edit, since network-config would keep the old committee peers.
edit_admission_follow_peers() {
    edit_admission_recorded || return 1
    edit_recorded_mode_ok || return 1
    [[ -n "$EDIT_ADM_MODE" ]] || return 0
    edit_trusted_merge "$EDIT_ADM_MODE" || return 1
    edit_admission_write "$EDIT_ADM_MODE"
}

# edit_admission_closed_warn MODE TRUSTED -- the notes on an edit that leaves the
# node in mode closed with the trusted nodes map TRUSTED (a path, or none), as
# setup-node gives them after its merge: the number of privileged peers when it is
# past the node's reserve (tn_privileged_peers_check: an ordinary line, a warning
# past the connections a swarm holds, and a warning with the reason when the count
# cannot be made), and on mainnet, with no trusted node at all, the warning that
# the node then admits only the committees and the bootstrap peers while mainnet
# validators are expected to trust the published nodes. Always rc 0.
edit_admission_closed_warn() {
    local dd msg rc=0
    [[ "$1" == closed ]] || return 0
    dd="$(detect_data_dir 2>/dev/null)" || dd=""
    msg="$(tn_privileged_peers_check "${dd%/}" "$2")" || rc=$?
    # rc 2: past the connections a swarm holds; rc 4: the count could not be made
    case "$rc" in
        0) ;;
        2|4) edit_warn "$msg" ;;
        *) edit_log "$msg" ;;
    esac
    [[ "$2" == none ]] || return 0
    [[ "$(tn_detect_network 2>/dev/null)" == mainnet ]] || return 0
    edit_warn "Admission closed with no trusted nodes: the node admits only the previous, current and next committees and the bootstrap peers. Mainnet validators are expected to trust the published trusted nodes and bootstrap servers: run with --set trusted_nodes=default, or --set trusted_nodes=<hubs>."
    return 0
}

# edit_admission_genesis_hint -- after admission=closed: on a network that pins
# committee_peers.yaml, a genesis validator (its bls_public_key a validator of the
# data dir's genesis committee.yaml, tn_genesis_authority) whose node command does
# not load that map (edit_peers_committee) is told how to dial the other validators
# at start and have them written as committee_peers. The launch line is changed only
# by a bootstrap_peers edit, so nothing else is. Always rc 0.
edit_admission_genesis_hint() {
    local net dd own
    net="$(tn_detect_network 2>/dev/null)" || return 0
    [[ -n "$(tn_committee_peers_pin "$net" 2>/dev/null)" ]] || return 0
    dd="$(detect_data_dir 2>/dev/null)" || return 0
    dd="${dd%/}"
    own="$(tn_node_info_field "${dd}/node-info.yaml" bls_public_key 2>/dev/null)" || return 0
    tn_genesis_authority "${dd}/genesis/committee.yaml" "$own" || return 0
    if edit_peers_committee "$net"; then
        return 0
    fi
    edit_log "This node is a genesis validator: to dial the other validators at start and write committee_peers, run edit-config.sh --set bootstrap_peers=$(tn_chain_configs_dir "$net")/committee_peers.yaml."
    return 0
}

# set_admission VALUE -- open, grace or closed (the node's Open, Grace and Closed
# are taken too): the admission mode in network-config, with the trusted nodes map
# merged again (edit_trusted_merge: in mode closed the published nodes join the
# operator's, in open and grace they leave) and the bootstrap peers map written
# beside it, and ADMISSION_MODE in .node-meta, in lower case as setup-node writes it,
# with TRUSTED_NODES_LOCAL_FILE and TRUSTED_NODES_FILE beside it
# (edit_admission_write). The installed release must read the settings
# (edit_admission_release_ok). Mode closed gets the notes of
# edit_admission_closed_warn, and a genesis validator the hint of
# edit_admission_genesis_hint.
set_admission() {
    local value="$1" mode
    case "$value" in
        open|Open) mode=open ;;
        grace|Grace) mode=grace ;;
        closed|Closed) mode=closed ;;
        *)
            edit_error "admission takes open, grace or closed, not ${value}"
            return 1
            ;;
    esac
    edit_admission_recorded || return 1
    edit_admission_release_ok || return 1
    edit_trusted_merge "$mode" || return 1
    edit_admission_write "$mode" || return 1
    [[ "$mode" != closed ]] || edit_admission_genesis_hint
    return 0
}

# edit_trusted_install SRC TMP DEST [installed] -- copy SRC into the root-only temp
# file TMP, check the copy (its size, then tn_trusted_nodes_shape_ok with the workers
# of the node's data dir and tn_trusted_nodes_node_check with the installed release
# EDIT_SPEC, both of which setup-node runs on the operator's file too) and install it
# as DEST, root 0644, through tn_write_root_file after edit_backup, unless DEST
# already holds the same bytes. What is installed is what passed, and nothing is
# written before it has, except that with "installed" (SRC is the map the node
# already runs with) a node check that cannot run is a warning, and the copy is
# installed unchecked. rc 1, reported, otherwise.
edit_trusted_install() {
    local src="$1" tmp="$2" dest="$3" installed="${4:-}" size="" msg dd rc=0
    if cat -- "$src" > "$tmp" 2>/dev/null; then
        size="$(wc -c < "$tmp" 2>/dev/null | tr -d '[:space:]')"
    fi
    if [[ ! "$size" =~ ^[0-9]+$ ]] || [[ "$size" -eq 0 || "$size" -gt "$PEERS_MAX_BYTES" ]]; then
        edit_error "${src} could not be read, or changed while it was being read. Check the file and try again."
        return 1
    fi
    dd="$(detect_data_dir 2>/dev/null)" || dd=""
    if ! msg="$(tn_trusted_nodes_shape_ok "$tmp" "$(tn_local_worker_count "$dd")")"; then
        edit_error "${src} is not a trusted nodes map: ${msg}. Each key is a hub's BLS public key, and each entry the hub's primary (network_address, network_key) and its workers keyed by worker id, with the addresses and keys from its node-info.yaml."
        return 1
    fi
    edit_log "Checking ${src} with the node binary (${EDIT_SPEC})"
    msg="$(tn_trusted_nodes_node_check "$EDIT_SPEC" "$tmp")" || rc=$?
    if [[ $rc -eq 1 ]]; then
        edit_error "the node rejects ${src} as a trusted nodes map (${msg}; the line and column count in that file). Each network_key and network_address (its IP address and /p2p peer id) must be the hub's own, as in its node-info.yaml, and no field may appear twice."
        return 1
    elif [[ $rc -ne 0 && "$installed" == installed ]]; then
        edit_warn "could not check ${src} with the node binary (${msg}); the node already runs with it, so it is kept as ${dest} unchecked"
    elif [[ $rc -ne 0 ]]; then
        edit_error "could not check ${src} with the node binary: ${msg}"
        return 1
    fi
    if [[ -f "$dest" && ! -L "$dest" ]] && cmp -s "$tmp" "$dest"; then
        return 0
    fi
    edit_backup "$dest" || return 1
    if ! tn_write_root_file "$dest" 0644 < "$tmp"; then
        edit_error "could not install ${dest}"
        return 1
    fi
    return 0
}

# set_trusted_nodes VALUE -- the operator's trusted hubs: an absolute path to a map,
# default or none. A map needs an admission mode (set_admission first) and passes
# the checks of a peers file (trusted_nodes_file_ok) and the shape check on a
# root-only copy (edit_trusted_install), which is kept as the operator's copy,
# <config dir>/trusted-nodes.local.yaml, named by TRUSTED_NODES_LOCAL_FILE. default
# needs a mode too: it removes the copy and records TRUSTED_NODES_LOCAL_FILE empty, so
# only the nodes the network publishes are trusted (in mode closed). Either way the
# trusted nodes map is then merged (edit_trusted_merge) into
# <config dir>/trusted-nodes.yaml, network-config is written again with it under
# trusted_nodes, and TRUSTED_NODES_FILE names it (edit_admission_write). none trusts no
# node at all, the published ones included: both maps go, network-config is written
# without trusted_nodes, TRUSTED_NODES_LOCAL_FILE is none and TRUSTED_NODES_FILE
# empty; with no mode recorded these scripts never wrote network-config, so only the
# maps and their records go. Either way .node-meta holds the three admission keys
# afterwards (edit_admission_record). Mode closed gets the notes of
# edit_admission_closed_warn.
set_trusted_nodes() {
    local value="$1" cfg msg
    cfg="$(tn_resolve_config_dir)"
    case "$value" in
        none|default|/*) ;;
        *)
            edit_error "trusted_nodes takes an absolute path, default or none, not ${value}"
            return 1
            ;;
    esac
    edit_admission_recorded || return 1
    edit_recorded_mode_ok || return 1
    if [[ "$value" != none && -z "$EDIT_ADM_MODE" ]]; then
        edit_error "trusted_nodes needs an admission mode, which goes into network-config with it: set admission to open, grace or closed first"
        return 1
    fi
    if [[ "$value" == /* ]] && ! msg="$(trusted_nodes_file_ok "$value")"; then
        edit_error "${msg}."
        return 1
    fi
    [[ "$value" == none ]] || edit_admission_release_ok || return 1
    EDIT_ADM_LEGACY=false
    case "$value" in
        none|default)
            EDIT_ADM_LOCAL=""
            [[ "$value" != none ]] || EDIT_ADM_LOCAL=none
            edit_remove "${cfg}/trusted-nodes.local.yaml" || return 1
            ;;
        *)
            edit_trusted_keep "$value" || return 1
            ;;
    esac
    if [[ -z "$EDIT_ADM_MODE" ]]; then
        edit_remove "${cfg}/trusted-nodes.yaml" || return 1
        edit_admission_record "" none ""
        return
    fi
    edit_trusted_merge "$EDIT_ADM_MODE" || return 1
    edit_admission_write "$EDIT_ADM_MODE"
}

# params_forward_value FILE -- the value of the top-level key
# allow_private_forward_targets in parameters.yaml FILE, lowercased, with
# quotes and any trailing comment removed. Nothing when the key is absent.
params_forward_value() {
    awk -v sq="'" '
        /^"?allow_private_forward_targets"?[ \t]*:/ {
            v = $0
            sub(/^[^:]*:[ \t]*/, "", v)
            sub(/[ \t]*#.*$/, "", v)
            gsub(/"/, "", v)
            gsub(sq, "", v)
            sub(/[ \t]+$/, "", v)
            print tolower(v)
            exit
        }' "$1" 2>/dev/null || true
}

# params_with_forward FILE VALUE -- print parameters.yaml FILE with the
# top-level key allow_private_forward_targets set to VALUE. The first
# occurrence is rewritten where it stands (with any indented lines under it),
# a repeat is dropped, and a missing key is added at the end. Every other line
# is copied unchanged.
params_with_forward() {
    awk -v val="$2" '
        skip && /^[ \t]+[^ \t]/ { next }
        { skip = 0 }
        /^"?allow_private_forward_targets"?[ \t]*:/ {
            if (!done) print "allow_private_forward_targets: " val
            done = 1
            skip = 1
            next
        }
        { print }
        END { if (!done) print "allow_private_forward_targets: " val }
    ' "$1"
}

# set_private_forward_targets VALUE -- true or false for the top-level key
# allow_private_forward_targets in <data dir>/parameters.yaml, which the node
# reads at start (there is no flag for it). A node outside the committee
# forwards the transactions it receives to the RPC endpoint a committee member
# advertises. With false (the default) it refuses endpoints on loopback,
# private and link-local addresses, so a committee member cannot aim this
# node's HTTP requests at hosts inside its network. true suits only a network
# where one operator runs every committee node, so it is refused unless the
# node's genesis declares a chain id, and refused on testnet and mainnet, whose
# committees have independent operators. tn_is_public_chain_id names the
# Association's networks; devnet is one of them, but its chain id (32285) is
# allowed here like any private chain.
set_private_forward_targets() {
    local value="$1" data_dir params genesis id name cur tmp
    case "$value" in
        true|false) ;;
        *)
            edit_error "allow_private_forward_targets takes true or false, not ${value}"
            return 1
            ;;
    esac
    data_dir="$(detect_data_dir)"
    params="${data_dir}/parameters.yaml"
    if [[ ! -f "$params" || ! -r "$params" ]]; then
        edit_error "${params} is missing or unreadable; the setting lives there"
        return 1
    fi
    if [[ "$value" == "true" ]]; then
        genesis="${data_dir}/genesis/genesis.yaml"
        if ! id="$(tn_genesis_chain_id "$genesis")"; then
            edit_error "cannot read the chain id from ${genesis}; allow_private_forward_targets=true is only for a private network, so it stays off"
            return 1
        fi
        if tn_is_public_chain_id "$id" && [[ "$id" != "$DEVNET_CHAIN_ID" ]]; then
            name="mainnet"
            if [[ "$id" == "$TESTNET_CHAIN_ID" ]]; then
                name="testnet"
            fi
            edit_error "this node runs chain ${id} (${name}), a public network; allow_private_forward_targets=true is only for a network where one operator runs every committee node"
            return 1
        fi
    fi
    # An absent key reads as false, the node's default, so false is then a no-op.
    cur="$(params_forward_value "$params")"
    if [[ "${cur:-false}" == "$value" ]]; then
        return 0
    fi
    edit_backup "$params" || return 1
    tmp="${params}.new.$$"
    EDIT_TMP="$tmp"
    if ! params_with_forward "$params" "$value" > "$tmp" 2>/dev/null \
        || [[ ! -s "$tmp" ]] \
        || [[ "$(params_forward_value "$tmp")" != "$value" ]]; then
        rm -f "$tmp"
        edit_error "could not prepare the new ${params}"
        return 1
    fi
    # cat > keeps the owner and mode of the file the node reads.
    if ! cat "$tmp" > "$params"; then
        rm -f "$tmp"
        edit_error "could not write ${params}"
        return 1
    fi
    rm -f "$tmp"
    EDIT_TMP=""
    if [[ "$(params_forward_value "$params")" != "$value" ]]; then
        edit_error "${params} does not read back allow_private_forward_targets: ${value}"
        return 1
    fi
    return 0
}

# edit_floor_check ARG NETWORK -- hold an image change to the oldest release these
# scripts support on NETWORK (tn_ref_min_check), before the image is resolved or
# pulled: a release tag, alone or as <repo>:<tag>, as given; a digest given alone
# by the release .node-meta records for it (tn_docker_recorded_tag). Anything else
# is not checked here: tn_docker_resolve_ref refuses what is not a release tag of
# NETWORK, and warns that the check cannot be applied to a digest with no recorded
# release. rc 1, with the reason (edit_error), when the release is older; a
# warning when tn_ref_min_check cannot tell; rc 0 otherwise.
edit_floor_check() {
    local ref="${1:-}" msg="" rc=0
    if [[ "$ref" == *@sha256:* ]]; then
        ref="$(tn_docker_recorded_tag "$ref" 2>/dev/null)" || return 0
    fi
    tn_release_tag_ok "${2:-}" "${ref##*:}" || return 0
    msg="$(tn_ref_min_check "$ref" "${2:-}")" || rc=$?
    case "$rc" in
        0) ;;
        1) edit_error "${msg} The image is not changed."; return 1 ;;
        *) edit_warn "$msg" ;;
    esac
    return 0
}

# set_docker_image IMAGE -- pull IMAGE and swap it into the launch file (Docker
# installs only). Mirrors edit_docker_image. The same image is a no-op. The network
# is _tn_guard_network's, so a devnet node (NETWORK=devnet in .node-meta) changes
# its image too, by digest only.
set_docker_image() {
    local value="$1" net out new_image new_tag exec_start current_image
    net="$(_tn_guard_network)"
    if [[ -z "$net" ]]; then
        edit_error "cannot tell which network this node runs, so its image repository is unknown"
        return 1
    fi
    # A release tag resolves to the release's digest; a digest reference must be
    # this network's repository. Tags are never written into the start script.
    edit_floor_check "$value" "$net" || return 1
    if ! out="$(tn_docker_resolve_ref "$net" "$value" edit_wait_say)"; then
        if [[ "$net" == "devnet" ]]; then
            edit_error "image refused: ${value} (give a devnet image by digest: <repository>@sha256:<digest>; devnet has no signed releases)"
        elif [[ "$net" == "mainnet" ]]; then
            edit_error "image refused: ${value} (give a mainnet release tag; a digest alone is taken only for a mainnet release this node has installed)"
        else
            edit_error "image refused: ${value} (give a ${net} release tag, or this network's image by digest: <repository>@sha256:<digest>)"
        fi
        return 1
    fi
    new_image="${out%% *}"
    new_tag="${out#* }"
    exec_start="$(read_launch_line "$TARGET_LAUNCH_FILE")"
    if ! grep -qF "docker run" <<<"$exec_start"; then
        edit_error "node is not a docker install"
        return 1
    fi
    current_image="$(launch_docker_image "$exec_start")"
    if [[ -z "$current_image" ]]; then
        edit_error "could not determine current docker image"
        return 1
    fi
    if [[ "$current_image" == "$new_image" ]]; then
        return 0
    fi
    edit_launch_unambiguous || return 1
    edit_step "Pulling image ${new_image}"
    if ! docker pull "$new_image" >&2; then
        edit_error "failed to pull image: ${new_image}"
        return 1
    fi
    if ! tn_docker_holds_digest "$new_image"; then
        edit_error "Docker does not hold ${new_image} under that digest after the pull (digest mismatch)"
        return 1
    fi
    # Built for this network (its Build Features line) before the start script
    # names it, the node restarts on it or .node-meta records it.
    if ! tn_docker_image_network_ok "$net" "$new_image" edit_wait_say; then
        edit_error "refusing ${new_image}: it is not a ${net} image (see above); the image is not changed"
        return 1
    fi
    swap_docker_image "$new_image" || return 1
    edit_record_image "$new_image" "$new_tag"
}

# edit_record_image IMAGE TAG -- after the start script runs IMAGE: .node-meta
# DOCKER_IMAGE and DOCKER_IMAGE_DIGEST name it, RELEASE_TAG names TAG (none when
# TAG is empty: an image given by digest alone). The old RELEASE_TAG goes first and
# TAG last, each write only once the one before it succeeded, so a failed or
# interrupted write leaves the digest with no release (unknown), never with the
# release of another image. A failed write warns. Only informational: the start
# script stays what runs, and readers of RELEASE_TAG check DOCKER_IMAGE_DIGEST
# against it first.
edit_record_image() {
    local ok=true
    meta_unset RELEASE_TAG >/dev/null 2>&1 \
        && meta_set DOCKER_IMAGE "${1:-}" >/dev/null 2>&1 \
        && meta_set DOCKER_IMAGE_DIGEST "${1##*@}" >/dev/null 2>&1 \
        && { [[ -z "${2:-}" ]] || meta_set RELEASE_TAG "$2" >/dev/null 2>&1; } \
        || ok=false
    if [[ "$ok" != "true" ]]; then
        edit_wait_say warn "Could not record the image in .node-meta (DOCKER_IMAGE, DOCKER_IMAGE_DIGEST, RELEASE_TAG)."
    fi
    return 0
}

# The fields --set accepts.
edit_field_known() {
    case "$1" in
        primary_listener|worker_listener|metrics|verbosity|docker_image) return 0 ;;
        bootstrap_peers|state_export|allow_private_forward_targets) return 0 ;;
        admission|trusted_nodes|gateway_upstream) return 0 ;;
    esac
    return 1
}

# listener_port_advertised FIELD VALUE -- rc 0 when VALUE's UDP port is the port
# of the external address .node-meta records for that listener
# (EXTERNAL_PRIMARY_ADDR or EXTERNAL_WORKER_ADDR: the address peers dial), or when
# none is recorded (an older install). rc 1 with the reason reported otherwise,
# a recorded address without a UDP port or set more than once included. A
# different port is accepted, with a warning, under --allow-port-mismatch
# (TN_ALLOW_PORT_MISMATCH=1): a NAT or port forward may map the advertised
# external port to another local port.
listener_port_advertised() {
    local field="$1" value="$2" key label ext rc=0 want got
    case "$field" in
        primary_listener) key=EXTERNAL_PRIMARY_ADDR; label="primary" ;;
        *) key=EXTERNAL_WORKER_ADDR; label="worker" ;;
    esac
    ext="$(meta_get "$key" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        edit_error "${key} is set more than once in .node-meta; remove the extra lines first"
        return 1
    fi
    [[ -n "$ext" ]] || return 0
    if ! want="$(_tn_multiaddr_udp_port "$ext")"; then
        edit_error "${key} in .node-meta (${ext}) has no UDP port to compare the ${label} listener with"
        return 1
    fi
    got="$(_tn_multiaddr_udp_port "$value")" || got=""
    if [[ "$got" != "$want" ]]; then
        if [[ -n "$got" && "${TN_ALLOW_PORT_MISMATCH:-}" == "1" ]]; then
            edit_warn "the ${label} listener port ${got} differs from the advertised external port ${want} (${key} in .node-meta), which is the port peers dial; kept because the mismatch was allowed: the NAT or port forward must map external UDP ${want} to this host's UDP ${got}"
            return 0
        fi
        edit_error "the ${label} listener port ${got:-?} must match the advertised external port ${want} (${key} in .node-meta), which is the port peers dial. If a NAT or port forward maps external UDP ${want} to local UDP ${got:-?}, allow the mismatch: edit-config.sh --allow-port-mismatch (TN_ALLOW_PORT_MISMATCH=1), or confirm it in the Node Manager"
        return 1
    fi
    return 0
}

# set_field FIELD VALUE -- validate and save one --set field (rc as for the
# setters above). A listener keeps the advertised external port
# (listener_port_advertised).
set_field() {
    local field="$1" value="$2"
    case "$field" in
        primary_listener|worker_listener)
            if ! validate_multiaddr "$value"; then
                edit_error "invalid multiaddr: ${value}"
                return 1
            fi
            listener_port_advertised "$field" "$value" || return 1
            edit_launch_unambiguous || return 1
            edit_backup "$TARGET_LAUNCH_FILE" || return 1
            edit_backup "$TARGET_SERVICE_FILE" || return 1
            if [[ "$field" == "primary_listener" ]]; then
                set_listener_var "PRIMARY_LISTENER_MULTIADDR" "$value"
            else
                set_listener_var "WORKER_LISTENER_MULTIADDR" "$value"
            fi
            ;;
        metrics)
            set_metrics "$value" ;;
        verbosity)
            if [[ ! "$value" =~ ^-v{1,5}$ ]]; then
                edit_error "verbosity must be -v .. -vvvvv"
                return 1
            fi
            if [[ "$JSON_MODE" == "true" && ! "$value" =~ ^-v{1,3}$ ]]; then
                edit_error "verbosity from --json is at most -vvv"
                return 1
            fi
            edit_launch_unambiguous || return 1
            edit_backup "$TARGET_LAUNCH_FILE" || return 1
            set_verbosity "$value" "$TARGET_LAUNCH_FILE"
            ;;
        docker_image)
            set_docker_image "$value" ;;
        bootstrap_peers)
            set_bootstrap_peers "$value" ;;
        state_export)
            set_state_export "$value" ;;
        allow_private_forward_targets)
            set_private_forward_targets "$value" ;;
        admission)
            set_admission "$value" ;;
        trusted_nodes)
            set_trusted_nodes "$value" ;;
        gateway_upstream)
            set_gateway_upstream "$value" ;;
        *)
            edit_error "field not editable: ${field}"
            return 1
            ;;
    esac
}

# =============================================================================
# APPLY CHANGES
# =============================================================================

# Apply changes from the menu: reload systemd and optionally restart. The epoch
# wait runs only when the operator chose to restart. Releases the update lock.
# The edit stops being pending (EDIT_PENDING) when the restart is issued or the
# operator chooses to restart later; a run stopped before either, at the
# prompt or during the wait, puts the files back (edit_on_exit), and so does a
# refusal by the committee check. A node that does not come back from the
# restart (edit_verify_up) has the edit put back and is restarted once more
# without the wait (edit_rollback_restart), as --set does.
apply_changes() {
    set +e  # Restart failure should not exit the script
    print_step "Applying changes..."
    systemctl daemon-reload
    print_ok "systemd reloaded"

    echo ""
    if ! confirm "Restart the node now to apply changes?"; then
        EDIT_PENDING=false
        print_info "Changes saved. Restart the node when ready:"
        print_info "  sudo systemctl restart ${TARGET_SERVICE}"
    elif ! edit_epoch_wait; then
        # The committee check refused the restart. An edit with recorded backups
        # is put back (as --set does), so it cannot load at a later restart with
        # no health check; a chain-config refresh, whose copied files have no
        # backup, stays saved, the trusted nodes map merged with it included.
        if [[ ${#EDIT_BK_FILES[@]} -eq 0 || "$EDIT_CC_REFRESHED" == true ]]; then
            EDIT_PENDING=false
            print_info "Changes saved, not applied. Restart the node once the committee check allows it"
            print_info "(edit-config.sh menu: Restart node)."
        elif edit_restore_backups; then
            print_info "The edit was put back; nothing was changed. Make it again once the committee"
            print_info "check allows the restart (or start edit-config.sh with --allow-quorum-risk for"
            print_info "a coordinated restart)."
        else
            print_error "The committee check refused the restart, and some files could not be put back (see the errors above)."
        fi
    else
        EDIT_PENDING=false
        print_step "Restarting ${TARGET_SERVICE}..."
        systemctl restart "$TARGET_SERVICE" || true
        if edit_verify_up; then
            print_ok "Node restarted successfully"
            edit_baseline_refresh
            edit_committee_resync
        else
            # An edit with recorded backups is put back, as --set does, so the
            # node is not left failing on it; a chain-config refresh has no
            # backup of the files it copied, so nothing of it is put back.
            if [[ ${#EDIT_BK_FILES[@]} -eq 0 || "$EDIT_CC_REFRESHED" == true ]]; then
                print_error "Node failed to restart. Check logs:"
            elif edit_rollback_restart; then
                print_error "Node failed to restart with the edit, so the edit was put back and the node runs the previous configuration again. The logs say why:"
            else
                print_error "Node failed to restart, and again after the edit was put back. Check logs:"
            fi
            print_info "  sudo tail -30 /var/log/telcoin/${TARGET_SERVICE}.log"
            print_info "  journalctl -u ${TARGET_SERVICE} --no-pager -n 30"
        fi
    fi
    edit_unlock
    echo ""
    read -r -p "  Press Enter to return to menu..."
    set -e
}

# menu_apply FN VALUE LABEL -- save one edit from the menu with a field setter:
# take the update lock, run FN VALUE, then offer the restart (apply_changes).
# A failed setter has its partial changes put back; an edit that changed
# nothing, or only records the node does not read (.node-meta, the operator's
# copy of the trusted nodes map: edit_only_meta_changed), is not offered a restart.
menu_apply() {
    local fn="$1" value="$2" label="$3" rc=0
    menu_lock || return 0
    edit_reset_backups
    "$fn" "$value" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        edit_restore_backups || true
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    if ! edit_any_changed; then
        edit_drop_backups
        edit_unlock
        print_info "${label} is already set that way; nothing changed."
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    if edit_only_meta_changed; then
        edit_drop_backups
        edit_unlock
        print_ok "${label} is already set that way for the node; only its ${EDIT_RECORDS_CHANGED} changed, which the node does not read, so no restart is needed."
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    edit_report_backups
    print_ok "${label} saved"
    apply_changes
}

# edit_watch_secs -- how long edit_verify_up watches the node after its first
# check: TN_EDIT_VERIFY_TIMEOUT seconds (a whole number; default 60) when the
# edit recorded network-config, else 0. The node reads and checks that file only
# once it has started (after its databases, the epoch state and the catch-up),
# so a value it refuses stops it well after the first check.
edit_watch_secs() {
    local f secs=60
    for f in ${EDIT_BK_FILES[@]+"${EDIT_BK_FILES[@]}"}; do
        if [[ "${f##*/}" == network-config ]]; then
            if [[ "${TN_EDIT_VERIFY_TIMEOUT:-}" =~ ^[0-9]+$ ]]; then
                # 10#: a leading zero would otherwise be read as octal
                secs="$(( 10#${TN_EDIT_VERIFY_TIMEOUT} ))"
            fi
            printf '%s\n' "$secs"
            return 0
        fi
    done
    printf '0\n'
}

# edit_nrestarts -- the restarts systemd has made of the service on its own
# (NRestarts, counted from its last start by hand), or nothing when systemd does
# not report a number.
edit_nrestarts() {
    local n
    n="$(systemctl show -p NRestarts --value "$TARGET_SERVICE" 2>/dev/null)" || n=""
    [[ "$n" =~ ^[0-9]+$ ]] || n=""
    printf '%s\n' "$n"
}

# edit_verify_up -- called right after the restart that applies an edit: rc 0
# when the service is active 3 seconds later and then, for edit_watch_secs
# seconds, checked every 5 seconds, stays active without restarting by itself
# (NRestarts no higher than just after the restart). rc 1, with a warning, at
# the first check that fails. The unit restarts a node that exits, so a node
# that refuses its configuration shows as inactive between two attempts or as a
# higher NRestarts; without a number from systemd the state alone is checked.
edit_verify_up() {
    local window left step n0 n
    window="$(edit_watch_secs)"
    n0="$(edit_nrestarts)"
    sleep 3
    if ! systemctl is-active --quiet "$TARGET_SERVICE"; then
        edit_warn "${TARGET_SERVICE} is not active 3s after the restart"
        return 1
    fi
    [[ "$window" -gt 0 ]] || return 0
    edit_step "Watching ${TARGET_SERVICE} for ${window}s: the node reads network-config only once it has started"
    left="$window"
    while [[ "$left" -gt 0 ]]; do
        step=5
        [[ "$left" -ge "$step" ]] || step="$left"
        sleep "$step"
        left=$((left - step))
        if ! systemctl is-active --quiet "$TARGET_SERVICE"; then
            edit_warn "${TARGET_SERVICE} is not active $((3 + window - left))s after the restart"
            return 1
        fi
        n="$(edit_nrestarts)"
        if [[ -n "$n0" && -n "$n" && "$n" -gt "$n0" ]]; then
            edit_warn "${TARGET_SERVICE} restarted by itself within $((3 + window - left))s of the restart (NRestarts ${n0} to ${n}): it exited"
            return 1
        fi
    done
    return 0
}

# edit_rollback_restart -- the node did not come back from the restart that
# applied the edit: put every file back (edit_restore_backups) and restart once
# more, with no committee check and no epoch wait, since the node is already
# down or failing. rc 0 when the service is active 3 seconds later.
edit_rollback_restart() {
    edit_step "Service did not come back healthy -- rolling back"
    edit_restore_backups || true
    systemctl restart "$TARGET_SERVICE" >&2 2>&1 || true
    sleep 3
    systemctl is-active --quiet "$TARGET_SERVICE"
}

# edit_restart -- the --set restart: reload systemd, wait for the epoch
# boundary, restart, and report whether the node came back (edit_verify_up).
# The edit stops being pending just before the restart is issued: a run stopped
# during the wait puts the files back, one stopped during a slow restart keeps
# the edit the restart is already applying.
edit_restart() {
    edit_step "Reloading systemd"
    if ! systemctl daemon-reload >&2 2>&1; then
        edit_warn "systemctl daemon-reload failed; restarting anyway"
    fi
    edit_epoch_wait || return 2
    EDIT_PENDING=false
    EDIT_RESTARTED=true
    edit_step "Restarting ${TARGET_SERVICE}"
    systemctl restart "$TARGET_SERVICE" >&2 2>&1 || true
    edit_verify_up
}

# =============================================================================
# NODE DETECTION
# =============================================================================

detect_node() {
    # Operators run one node per VM; resolve the single installed unit.
    if ! TARGET_SERVICE="$(tn_resolve_service)"; then
        print_error "No Telcoin node installation found."
        print_info "Run setup-node.sh first."
        exit 1
    fi
    TARGET_SERVICE_FILE="$(service_file_for "$TARGET_SERVICE")"
    resolve_launch_file
    print_ok "Detected node service: ${TARGET_SERVICE}"
}

# resolve_target -- TARGET_SERVICE, TARGET_SERVICE_FILE and TARGET_LAUNCH_FILE
# for --set. Reports and returns 1 when no node is installed.
resolve_target() {
    if ! TARGET_SERVICE="$(tn_resolve_service)"; then
        edit_error "no node installed"
        return 1
    fi
    TARGET_SERVICE_FILE="$(service_file_for "$TARGET_SERVICE")"
    if [[ ! -f "$TARGET_SERVICE_FILE" ]]; then
        edit_error "node not installed: ${TARGET_SERVICE}"
        return 1
    fi
    resolve_launch_file
}

# =============================================================================
# DISPLAY CURRENT CONFIG
# =============================================================================

# admission_mode_text -- the admission mode network-config holds, for the
# configuration screen and the menu: the mode line of its top-level admission
# entry, read as the service user. "not set (the node default, Open)" when the
# file or the entry is absent, "unknown (...)" when the file cannot be read.
admission_mode_text() {
    local dd nc text mode
    dd="$(detect_data_dir 2>/dev/null)" || dd=""
    nc="${dd%/}/network-config"
    if [[ ! -e "$nc" ]]; then
        printf 'not set (the node default, Open)\n'
        return 0
    fi
    if ! text="$(tn_as_service_user cat -- "$nc" 2>/dev/null)"; then
        printf 'unknown (cannot read %s)\n' "$nc"
        return 0
    fi
    mode="$(awk -v sq="'" '
        /^[^ \t#-]/ { inb = ($0 ~ /^admission:[ \t]*(#.*)?$/); next }
        inb && /^[ \t]+mode[ \t]*:/ {
            v = $0
            sub(/^[^:]*:[ \t]*/, "", v)
            sub(/[ \t]+#.*$/, "", v)
            sub(/[ \t]+$/, "", v)
            gsub(/"/, "", v)
            gsub(sq, "", v)
            print v
            exit
        }' <<< "$text" 2>/dev/null)" || mode=""
    printf '%s\n' "${mode:-not set (the node default, Open)}"
}


show_current_config() {
    set +e  # Disable exit-on-error for config reading -- grep returning no match is fine
    print_header "Current Configuration -- ${TARGET_SERVICE}"

    # Inspect the file that actually launches the node (wrapper on current
    # installs) -- the unit's ExecStart is just the wrapper path there and
    # carries none of the flags below.
    local exec_start
    exec_start=$(read_launch_line "$TARGET_LAUNCH_FILE")

    local primary_multiaddr worker_multiaddr metrics verbosity rpc_enabled bls_pass_set
    local is_docker=false
    local docker_image=""

    # Detect if this is a Docker install
    if echo "$exec_start" | grep -qF "docker run"; then
        is_docker=true
        docker_image="$(launch_docker_image "$exec_start")"
    fi

    primary_multiaddr=$(read_env_var "PRIMARY_LISTENER_MULTIADDR" "$TARGET_SERVICE_FILE" || true)
    # No unit Environment= line (docker installs): value lives in the launch file
    if [[ -z "$primary_multiaddr" ]]; then
        primary_multiaddr=$(read_listener_from_launch "PRIMARY_LISTENER_MULTIADDR" || true)
    fi

    worker_multiaddr=$(read_env_var "WORKER_LISTENER_MULTIADDR" "$TARGET_SERVICE_FILE" || true)
    if [[ -z "$worker_multiaddr" ]]; then
        worker_multiaddr=$(read_listener_from_launch "WORKER_LISTENER_MULTIADDR" || true)
    fi

    metrics="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --metrics 2>/dev/null)" || metrics="off"
    bls_pass_set="(set)"

    # Service user/group
    local svc_user svc_group
    svc_user=$(grep "^User=" "$TARGET_SERVICE_FILE" 2>/dev/null | cut -d= -f2)
    svc_group=$(grep "^Group=" "$TARGET_SERVICE_FILE" 2>/dev/null | cut -d= -f2)

    # Detect verbosity
    if echo "$exec_start" | grep -q "\-vvvvv"; then      verbosity="TRACE (-vvvvv)"
    elif echo "$exec_start" | grep -q "\-vvvv"; then     verbosity="DEBUG (-vvvv)"
    elif echo "$exec_start" | grep -q "\-vvv"; then      verbosity="INFO  (-vvv)"
    elif echo "$exec_start" | grep -q "\-vv"; then       verbosity="WARN  (-vv)"
    elif echo "$exec_start" | grep -q "\-v[^v]"; then    verbosity="ERROR (-v)"
    else                                                  verbosity="unknown"
    fi || true

    # RPC status: tn_launch_flag_get returns 2 when no live node line has --http.
    local rpc_addr rpc_rc=0
    rpc_addr="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --http.addr 2>/dev/null)" || rpc_rc=$?
    case "$rpc_rc" in
        0|1)
            if [[ -z "$rpc_addr" ]] || [[ "$rpc_addr" == "127.0.0.1" ]]; then
                rpc_enabled="Enabled (private -- localhost only)"
            else
                rpc_enabled="Enabled (public -- ${rpc_addr})"
            fi
            ;;
        2) rpc_enabled="Disabled" ;;
        *) rpc_enabled="unknown" ;;
    esac

    # Bootstrap peers, state export and private forward targets.
    local peers_val peers_txt keep_val export_txt params fwd_txt
    if peers_val="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --bootstrap-peers 2>/dev/null)"; then
        peers_txt="set: ${peers_val}"
    else
        peers_txt="none (the genesis bootstrap servers)"
    fi
    if tn_launch_flag_get "$TARGET_LAUNCH_FILE" --enable-state-export >/dev/null 2>&1; then
        if keep_val="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --state-export-keep 2>/dev/null)"; then
            export_txt="on, keep the last ${keep_val} epochs"
        else
            export_txt="on, keep every epoch"
        fi
    else
        export_txt="off"
    fi
    params="$(detect_data_dir)/parameters.yaml"
    if [[ -r "$params" ]]; then
        fwd_txt="$(params_forward_value "$params")"
        fwd_txt="${fwd_txt:-false (default)}"
    else
        fwd_txt="unknown (no ${params})"
    fi
    # The admission mode as network-config holds it; the trusted nodes map the
    # node runs with and the operator's own, as .node-meta records them.
    local adm_txt trusted_txt local_txt
    adm_txt="$(admission_mode_text)"
    trusted_txt="$(meta_get TRUSTED_NODES_FILE 2>/dev/null)" || trusted_txt=""
    local_txt="$(edit_trusted_local_text)"

    # Service status
    local status
    if systemctl is-active --quiet "$TARGET_SERVICE" 2>/dev/null; then
        status="Running"
    else
        status="Stopped"
    fi

    echo ""
    printf "  %-28s %s\n" "Service status:"        "$status"
    printf "  %-28s %s\n" "Service name:"          "$TARGET_SERVICE"
    local install_method_label="Binary"
    [[ "$is_docker" == "true" ]] && install_method_label="Docker"
    printf "  %-28s %s\n" "Install method:"        "$install_method_label"
    [[ "$is_docker" == "true" ]] && printf "  %-28s %s\n" "Docker image:" "${docker_image:-unknown}" || true
    printf "  %-28s %s\n" "Service user:"          "${svc_user:-unknown}"
    printf "  %-28s %s\n" "Service group:"         "${svc_group:-unknown}"
    printf "  %-28s %s\n" "Metrics address:"       "${metrics:-unknown}"
    printf "  %-28s %s\n" "Primary listener:"      "${primary_multiaddr:-unknown}"
    printf "  %-28s %s\n" "Worker listener:"       "${worker_multiaddr:-unknown}"
    printf "  %-28s %s\n" "Log verbosity:"         "$verbosity"
    printf "  %-28s %s\n" "RPC:"                   "$rpc_enabled"
    printf "  %-28s %s\n" "BLS passphrase:"        "$bls_pass_set"
    printf "  %-28s %s\n" "Bootstrap peers:"       "$peers_txt"
    printf "  %-28s %s\n" "State export:"          "$export_txt"
    printf "  %-28s %s\n" "Private forward targets:" "$fwd_txt"
    printf "  %-28s %s\n" "Admission mode:"        "$adm_txt"
    printf "  %-28s %s\n" "Trusted nodes:"         "${trusted_txt:-none}"
    printf "  %-28s %s\n" "Your trusted nodes:"    "$local_txt"
    echo ""
    set -e  # Restore exit-on-error
}

# =============================================================================
# EDIT FUNCTIONS
# =============================================================================

edit_listener_addresses() {
    set +e
    print_header "Edit Listener Addresses"

    local current_primary current_worker
    current_primary=$(read_env_var "PRIMARY_LISTENER_MULTIADDR" "$TARGET_SERVICE_FILE" || true)
    if [[ -z "$current_primary" ]]; then
        current_primary=$(read_listener_from_launch "PRIMARY_LISTENER_MULTIADDR" || true)
    fi
    current_worker=$(read_env_var "WORKER_LISTENER_MULTIADDR" "$TARGET_SERVICE_FILE" || true)
    if [[ -z "$current_worker" ]]; then
        current_worker=$(read_listener_from_launch "WORKER_LISTENER_MULTIADDR" || true)
    fi

    print_info "Current primary: ${current_primary:-unknown}"
    print_info "Current worker:  ${current_worker:-unknown}"
    echo ""
    print_info "Choose new binding:"
    echo ""
    echo "  1) IPv6   -- listen on all IPv6 interfaces (NAT-free, recommended for cloud)"
    echo "  2) IPv4   -- listen on IPv4 (home/NAT or dedicated server)"
    echo "  3) Custom -- enter multiaddrs manually"
    echo ""

    local new_primary new_worker
    local choice
    while true; do
        read -r -p "  Enter choice [1/2/3]: " choice
        case "$choice" in
            1)
                new_primary="/ip6/::/udp/${DEFAULT_P2P_PORT}/quic-v1"
                new_worker="/ip6/::/udp/${DEFAULT_WORKER_PORT}/quic-v1"
                print_ok "Binding: IPv6"
                break
                ;;
            2)
                new_primary="/ip4/0.0.0.0/udp/${DEFAULT_P2P_PORT}/quic-v1"
                new_worker="/ip4/0.0.0.0/udp/${DEFAULT_WORKER_PORT}/quic-v1"
                print_ok "Binding: IPv4 all interfaces (0.0.0.0)"
                print_info "Node will accept connections on all IPv4 interfaces."
                break
                ;;
            3)
                print_info "Expected form: /ip4/<addr>/udp/<port>/quic-v1 or /ip6/<addr>/udp/<port>/quic-v1"
                prompt_with_validation "Primary listener multiaddr" validate_multiaddr new_primary || { set -e; return; }
                prompt_with_validation "Worker listener multiaddr " validate_multiaddr new_worker || { set -e; return; }
                break
                ;;
            *) print_warn "Please enter 1, 2, or 3." ;;
        esac
    done

    menu_lock || { set -e; return; }
    backup_edit_targets || { set -e; return 0; }

    # The addresses go to node.env (an older install is moved to it first).
    if ! { set_listener_var "PRIMARY_LISTENER_MULTIADDR" "$new_primary" \
        && set_listener_var "WORKER_LISTENER_MULTIADDR" "$new_worker"; }; then
        edit_restore_backups || true
        edit_unlock
        set -e
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    print_ok "Listener addresses updated"
    print_info "Primary: ${new_primary}"
    print_info "Worker:  ${new_worker}"
    set -e
    apply_changes
}

edit_metrics() {
    print_header "Edit Metrics Address"

    local current_metrics input new_metrics
    current_metrics="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --metrics 2>/dev/null || true)"

    print_info "Current metrics address: ${current_metrics:-none (metrics off)}"
    print_info "Format: IP:PORT (e.g. 127.0.0.1:${DEFAULT_METRICS_PORT}), or off to remove the flag"
    echo ""

    read -r -p "  New metrics address [${current_metrics:-off}]: " input || true
    new_metrics="${input:-${current_metrics:-off}}"
    menu_apply set_metrics "$new_metrics" "Metrics address"
}

edit_verbosity() {
    print_header "Edit Log Verbosity"

    print_info "Higher verbosity means more log output."
    print_info "Use INFO for normal operation, DEBUG for troubleshooting."
    echo ""
    echo "  1) ERROR  (-v)      -- errors only"
    echo "  2) WARN   (-vv)     -- warnings and errors"
    echo "  3) INFO   (-vvv)    -- recommended for production"
    echo "  4) DEBUG  (-vvvv)   -- detailed output for troubleshooting"
    echo "  5) TRACE  (-vvvvv)  -- very verbose, use sparingly"
    echo ""

    local choice
    while true; do
        read -r -p "  Enter choice [1-5]: " choice
        case "$choice" in
            1) local new_verbosity="-v";     break ;;
            2) local new_verbosity="-vv";    break ;;
            3) local new_verbosity="-vvv";   break ;;
            4) local new_verbosity="-vvvv";  break ;;
            5) local new_verbosity="-vvvvv"; break ;;
            *) print_warn "Please enter 1-5." ;;
        esac
    done

    menu_lock || return 0
    backup_edit_targets || return 0

    if ! set_verbosity "$new_verbosity" "$TARGET_LAUNCH_FILE"; then
        edit_restore_backups || true
        edit_unlock
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    print_ok "Log verbosity updated to: ${new_verbosity}"
    apply_changes
}

edit_rpc() {
    print_header "Edit RPC Access"

    echo "  1) Private (recommended) -- RPC on 127.0.0.1, reachable from this server"
    echo "              only (and through Caddy when public RPC is enabled with"
    echo "              install-caddy.sh). No firewall changes needed."
    echo ""
    echo "  2) Public                -- RPC bound to 0.0.0.0. Put a TLS proxy with rate"
    echo "              limits in front of it; the node gets the public RPC limits."
    echo "              Not offered on mainnet."
    echo ""
    echo "  The local RPC stays on in every case: the deployment scripts read it."
    echo ""

    local choice
    while true; do
        read -r -p "  Enter choice [1/2]: " choice
        case "$choice" in
            1|2) break ;;
            *) print_warn "Please enter 1 or 2." ;;
        esac
    done
    if [[ "$choice" == "1" ]]; then
        menu_apply set_rpc_addr 127.0.0.1 "RPC bind address"
    else
        menu_apply set_rpc_addr 0.0.0.0 "RPC bind address"
    fi
}

# set_rpc_addr ADDR -- the node's RPC bind address: --http.addr and --ws.addr on
# the launch line through the launch editor (edit_flag_change), and TN_RPC_ADDR
# in node.env when there is one. ADDR is 127.0.0.1, or 0.0.0.0 off mainnet, which
# also sets the public RPC limits. Anything else is refused before a file
# changes; no value reaches sed or perl. rc as for the other setters.
set_rpc_addr() {
    local addr="$1" pair
    case "$addr" in
        127.0.0.1) ;;
        0.0.0.0)
            if [[ "$(meta_get NETWORK 2>/dev/null || true)" == "mainnet" ]]; then
                edit_error "a mainnet node keeps its RPC on 127.0.0.1. A mainnet validator's public RPC is its worker gateway: run setup-gateway.sh on a separate host, then on this host sudo bash ${SCRIPT_DIR}/firewall-setup.sh --enable --gateway-from <gateway IP> (gateway_upstream is refused until ufw lets the gateway host in) and then sudo bash ${SCRIPT_DIR}/edit-config.sh --set gateway_upstream=<gateway IP>. install-caddy.sh serves a public RPC site only for a node that is not a validator"
                return 1
            fi
            ;;
        *)
            edit_error "the RPC bind address is 127.0.0.1 or 0.0.0.0, not ${addr}"
            return 1
            ;;
    esac
    edit_launch_spec || return 1
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    edit_flag_change set --http.addr "$addr" || return 1
    edit_flag_change set --ws.addr "$addr" || return 1
    if [[ "$addr" == "0.0.0.0" ]]; then
        for pair in "--rpc.max-blocks-per-filter 10000" "--rpc.max-logs-per-response 10000" \
            "--rpc.max-subscriptions-per-connection 100" "--rpc.max-request-size 2" \
            "--http.api eth,net,web3,tn"; do
            edit_flag_change set "${pair%% *}" "${pair#* }" || return 1
        done
    fi
    edit_rpc_addr_env "$addr"
}

# edit_rpc_addr_env ADDR -- TN_RPC_ADDR=ADDR in node.env when there is one,
# rewritten whole through tn_write_node_env with the listeners it holds, after
# edit_backup has recorded it. rc 0 done (or no node.env), 1 reported.
edit_rpc_addr_env() {
    local addr="$1" envf p w
    envf="$(node_env_file)"
    [[ -f "$envf" ]] || return 0
    edit_backup "$envf" || return 1
    p="$(grep -E '^PRIMARY_LISTENER_MULTIADDR=' "$envf" | head -1 | cut -d= -f2-)"
    w="$(grep -E '^WORKER_LISTENER_MULTIADDR=' "$envf" | head -1 | cut -d= -f2-)"
    if ! CONFIG_DIR="$DEFAULT_CONFIG_DIR" tn_write_node_env "$p" "$w" "$addr"; then
        edit_error "could not write ${envf}"
        return 1
    fi
    return 0
}

# set_gateway_upstream LIST|off -- open the node's RPC and health check to the
# worker gateways at LIST (comma-separated IPv4 addresses) on other hosts:
# --http.addr 0.0.0.0 and --healthcheck 0.0.0.0:<health port> on the launch
# line, TN_RPC_ADDR in node.env (edit_rpc_addr_env), GATEWAY_UPSTREAM=LIST in
# .node-meta and, when not recorded yet, GATEWAY_PREV_HEALTHCHECK (the
# --healthcheck value the launch line had, as written there, or none; nothing
# when the key is already set, since the line then holds the gateway's value).
# Refused before a file changes unless ufw is active and lets every address of
# LIST in to the RPC port (as tn_local_rpc_url has it) and the health port
# (TN_KUMA_PORT), tn_gateway_from_rules_ok, and keeps every other address out
# (default deny or reject, no allow from Anywhere to either port),
# tn_gateway_ports_private: the guard on every network, mainnet included. Also
# refused when the RPC is already public (--http.addr a wildcard with no
# GATEWAY_UPSTREAM), which off would take away, on mainnet when this host
# serves the public RPC site (the tn-rpc block in /etc/caddy/Caddyfile), and when
# NETWORK is set more than once in .node-meta. Unlike
# the public RPC bind (set_rpc_addr) it sets no RPC limits and
# no --http.api, and leaves --ws.addr alone. off: --http.addr 127.0.0.1,
# --healthcheck back to GATEWAY_PREV_HEALTHCHECK (removed for none), both keys
# unset; off on a node with no GATEWAY_UPSTREAM changes nothing. run_set leaves
# a node that was stopped stopped. rc as for the other setters.
set_gateway_upstream() {
    local value="$1" meta up prev cur ip rest url rport hport miss net rc=0
    meta="$(node_meta_path 2>/dev/null)" || meta=""
    if [[ -z "$meta" ]]; then
        edit_error "no .node-meta to record GATEWAY_UPSTREAM in"
        return 1
    fi
    up="$(meta_get GATEWAY_UPSTREAM 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        edit_error "GATEWAY_UPSTREAM is set more than once in .node-meta; remove the extra lines first"
        return 1
    fi
    rc=0
    prev="$(meta_get GATEWAY_PREV_HEALTHCHECK 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        edit_error "GATEWAY_PREV_HEALTHCHECK is set more than once in .node-meta; remove the extra lines first"
        return 1
    fi

    if [[ "$value" == "off" ]]; then
        [[ -n "$up" ]] || return 0
        edit_launch_spec || return 1
        edit_backup "$TARGET_LAUNCH_FILE" || return 1
        edit_flag_change set --http.addr 127.0.0.1 || return 1
        case "$prev" in
            none) edit_flag_change unset --healthcheck || return 1 ;;
            "")   edit_warn "GATEWAY_PREV_HEALTHCHECK is not recorded in .node-meta, so --healthcheck is left as it is" ;;
            *)    edit_flag_change set --healthcheck "$prev" || return 1 ;;
        esac
        edit_rpc_addr_env 127.0.0.1 || return 1
        edit_backup "$meta" || return 1
        if ! meta_unset GATEWAY_UPSTREAM "$meta" || ! meta_unset GATEWAY_PREV_HEALTHCHECK "$meta"; then
            edit_error "could not remove GATEWAY_UPSTREAM and GATEWAY_PREV_HEALTHCHECK from ${meta}"
            return 1
        fi
        return 0
    fi

    rest="${value},"
    while [[ -n "$rest" ]]; do
        ip="${rest%%,*}"
        rest="${rest#*,}"
        # no leading zero: the address is compared as text with the ufw rules
        if [[ "$ip" =~ (^|\.)0[0-9] || "$ip" == "0.0.0.0" ]] || ! validate_ipv4 "$ip"; then
            edit_error "gateway_upstream is off or a comma-separated list of IPv4 addresses, not ${value}"
            return 1
        fi
    done
    # On mainnet a node is fronted by this host's public RPC site or by a worker
    # gateway, never both. The site's block is found as install-caddy.sh and
    # check-node.sh find it, and a NETWORK with no single value is refused rather
    # than read as another network.
    rc=0
    net="$(meta_get NETWORK 2>/dev/null)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        edit_error "NETWORK is set more than once in .node-meta; remove the extra lines first"
        return 1
    fi
    if [[ "$net" == "mainnet" ]] \
        && grep -qF "# >>> tn-rpc >>>" "${TN_ROOT_PREFIX:-}/etc/caddy/Caddyfile" 2>/dev/null; then
        edit_error "this host serves the public RPC site (install-caddy.sh rpc-enable), and on mainnet a node is fronted by that site or by a worker gateway, not both: run sudo bash ${SCRIPT_DIR}/install-caddy.sh --phase=rpc-disable first"
        return 1
    fi
    url="$(tn_local_rpc_url 2>/dev/null)" || url=""
    rport="${url##*:}"
    rport="${rport%%/*}"
    hport="${TN_KUMA_PORT:-}"
    if [[ ! "$rport" =~ ^[0-9]{1,5}$ || ! "$hport" =~ ^[0-9]{1,5}$ ]]; then
        edit_error "could not tell the node's RPC port (${rport:-none}) and health port (${hport:-none})"
        return 1
    fi
    if ! tn_gateway_from_rules_ok "$value" "$rport" "$hport"; then
        miss="${TN_GATEWAY_FROM_MISSING:-}"
        case "$miss" in
            ufw-inactive) miss="ufw is not active" ;;
            *" "*)        miss="ufw has no rule letting ${miss%% *} in to port ${miss##* }" ;;
            *)            miss="ufw does not let every address in to ports ${rport} and ${hport}" ;;
        esac
        edit_error "${miss}, so the gateways cannot reach the RPC and health check; open them first: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --enable --gateway-from ${value}"
        return 1
    fi
    # ...and nobody else gets in once the ports listen on every interface.
    if ! tn_gateway_ports_private "$rport" "$hport"; then
        miss="${TN_GATEWAY_OPEN_FOUND:-}"
        case "$miss" in
            ufw-inactive)   miss="ufw is not active" ;;
            policy-unknown) miss="ufw status verbose shows no default policy for incoming traffic" ;;
            policy-*)       miss="ufw's default policy for incoming traffic is ${miss#policy-}, not deny or reject" ;;
            Anywhere" "*)   miss="ufw has a rule letting any address (Anywhere) in to port ${miss#Anywhere }; delete it first (sudo ufw status numbered, then sudo ufw delete <number>)" ;;
            *)              miss="ufw does not keep other addresses out of ports ${rport} and ${hport}" ;;
        esac
        edit_error "${miss}, so binding the RPC and health check to 0.0.0.0 would open them to more than the gateways; firewall-setup.sh --enable sets the default deny: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --enable --gateway-from ${value}"
        return 1
    fi

    edit_launch_spec || return 1
    # A gateway upstream is for a node whose RPC is private; off puts it back on
    # 127.0.0.1, so an RPC already public (no GATEWAY_UPSTREAM) is refused.
    rc=0
    cur="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --http.addr 2>/dev/null)" || rc=$?
    if [[ -z "$up" && $rc -eq 0 ]]; then
        case "$cur" in
            0.0.0.0|::|"[::]")
                edit_error "the node's RPC already listens on every interface (--http.addr ${cur}): it is public, and a gateway upstream is for a node whose RPC is private (gateway_upstream=off would put it on 127.0.0.1). Make it private first: run sudo bash ${SCRIPT_DIR}/edit-config.sh, choose 'RPC access', then '1) Private (recommended) -- RPC on 127.0.0.1'"
                return 1 ;;
        esac
    fi
    rc=0
    cur="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --healthcheck 2>/dev/null)" || rc=$?
    case "$rc" in
        0) ;;
        1) cur=none ;;
        *) edit_error "cannot read --healthcheck from ${TARGET_LAUNCH_FILE}"; return 1 ;;
    esac
    edit_backup "$TARGET_LAUNCH_FILE" || return 1
    edit_flag_change set --http.addr 0.0.0.0 || return 1
    edit_flag_change set --healthcheck "0.0.0.0:${hport}" || return 1
    edit_rpc_addr_env 0.0.0.0 || return 1
    edit_admission_meta GATEWAY_UPSTREAM "$value" || return 1
    if [[ -z "$prev" && -z "$up" ]]; then
        edit_admission_meta GATEWAY_PREV_HEALTHCHECK "$cur" || return 1
    elif [[ -z "$prev" ]]; then
        # Already set, record lost: the launch line holds the gateway's own
        # wildcard, not the value from before, so nothing is recorded.
        edit_warn "GATEWAY_PREV_HEALTHCHECK is not recorded in .node-meta and --healthcheck is already the gateway's, so the value from before is unknown; gateway_upstream=off will leave --healthcheck as it is"
    fi
    return 0
}

# edit_legacy_reason -- print why this node must move to the current unit, start
# script and passphrase delivery before anything else is edited: its unit holds
# the BLS passphrase, its passphrase is sealed with the old TPM method, or its
# unit runs the node command inline. Prints nothing (rc 1) when none applies.
edit_legacy_reason() {
    if tn_has_embedded_passphrase "$TARGET_SERVICE_FILE"; then
        printf '%s\n' "${TARGET_SERVICE_FILE} holds the BLS passphrase"
    elif [[ "$(meta_get PASSPHRASE_METHOD 2>/dev/null || true)" == "tpm" ]]; then
        printf '%s\n' "the BLS passphrase is sealed with the old TPM method"
    elif _tn_unit_runs_node_inline "$TARGET_SERVICE_FILE"; then
        printf '%s\n' "${TARGET_SERVICE_FILE} runs the node command inline"
    else
        return 1
    fi
}

# edit_cred_type_pass -- ask for the node's current BLS passphrase twice, without
# echo, into TN_CRED_PASS (a plain shell variable, never exported), for a move whose
# stored value cannot be read: an old TPM install, or a unit value systemd would
# have changed on the way. Without a terminal one line is read from stdin. rc 1
# when the two differ or the value is empty, holds a line break, or starts or ends
# with whitespace.
edit_cred_type_pass() {
    local again="" cr=$'\r'
    TN_CRED_PASS=""
    if [[ -t 0 ]]; then
        IFS= read -r -s -p "  Enter the node's current BLS passphrase: " TN_CRED_PASS || TN_CRED_PASS=""
        echo "" >&2
        IFS= read -r -s -p "  Confirm it: " again || again=""
        echo "" >&2
    else
        IFS= read -r TN_CRED_PASS || true
        again="$TN_CRED_PASS"
    fi
    TN_CRED_PASS="${TN_CRED_PASS%"$cr"}"
    again="${again%"$cr"}"
    if [[ "$TN_CRED_PASS" != "$again" ]] || ! tn_passphrase_ok "$TN_CRED_PASS"; then
        again=""
        TN_CRED_PASS=""
        edit_error "the two entries differ, or the passphrase is empty, holds a line break, or starts or ends with whitespace; nothing was changed"
        return 1
    fi
    again=""
    return 0
}

# edit_cred_report RC WHAT -- report how a passphrase move (_tn_cred_switch and the
# migrations) ended. rc 0 rewrote the unit, the start script and .node-meta, so the
# host baseline is made again (edit_baseline_refresh, a no-op without the marker).
edit_cred_report() {
    case "${1:-}" in
        0) edit_ok "${2:-done}"; edit_baseline_refresh ;;
        1) edit_error "nothing was changed (see above)" ;;
        2) edit_error "${TARGET_SERVICE} did not come back with the new passphrase delivery; its previous files are back and it runs on them" ;;
        *) edit_error "${TARGET_SERVICE} did not come back on its previous files either; see the backups named above and journalctl -u ${TARGET_SERVICE}" ;;
    esac
}

# edit_cred_pcrs KEY -- the PCR list for a new credential: --bind-pcrs when given
# (none clears it), else the one .node-meta records, kept only with a TPM.
edit_cred_pcrs() {
    local key="${1:-}" pcrs
    if [[ -n "$EDIT_BIND_PCRS" ]]; then
        [[ "$EDIT_BIND_PCRS" == "none" ]] || printf '%s\n' "$EDIT_BIND_PCRS"
        return 0
    fi
    pcrs="$(meta_get CREDENTIAL_PCRS 2>/dev/null || true)"
    if [[ -n "$pcrs" && "$key" == "host+tpm2" ]] && tn_pcrs_ok "$pcrs"; then
        printf '%s\n' "$pcrs"
    fi
    return 0
}

# edit_keytool_verify_run SPEC DATA_DIR -- the keytool verify command line, kept
# in this one place because its shape is not final upstream (telcoin-network
# #1730). tn_keytool runs it as the service user, adds the global --datadir and
# --bls-passphrase-source stdin, and writes TN_KEYTOOL_PASS to its standard input.
edit_keytool_verify_run() {
    tn_keytool "$1" "$2" verify
}

# edit_keytool_verify WHAT [FILE] -- before a credential action writes anything,
# prove that the passphrase it is about to keep opens the node's BLS key, with
# keytool verify of the release that starts the node, when that release has it
# (tn_keytool_has). The passphrase is TN_CRED_PASS or, with FILE, the one line of
# that root-only plaintext file (what a migration reads; a file the migration
# would refuse is left to it). It reaches keytool only on its standard input.
# WHAT names it in the refusal ("The new passphrase"). rc 0 when the key opens,
# or when no check can be made: keytool verify is not in this release (a log
# line), or the release cannot be told or probed (a warning). rc 1 when keytool
# verify ran and did not succeed: the reason is reported (never the passphrase),
# TN_CRED_PASS is cleared and the caller writes nothing.
edit_keytool_verify() {
    local what="${1:-The passphrase}" file="${2:-}" spec dd out first rc=0 cr=$'\r'
    spec="$(tn_launch_runner "$TARGET_LAUNCH_FILE" 2>/dev/null)" || spec=""
    if [[ -z "$spec" ]]; then
        edit_warn "Cannot tell which node release starts ${TARGET_SERVICE} from ${TARGET_LAUNCH_FILE:-its launch file}; keytool verify skipped"
        return 0
    fi
    tn_keytool_has "$spec" verify || rc=$?
    case "$rc" in
        0) ;;
        1)
            edit_log "keytool verify is not in this release; skipped"
            return 0
            ;;
        *)
            edit_warn "Could not run the node binary of ${spec} to see whether it has keytool verify; skipped"
            return 0
            ;;
    esac
    # A plain shell variable (an inherited exported one is dropped first), so
    # tn_keytool accepts it.
    unset TN_KEYTOOL_PASS
    if [[ -n "$file" ]]; then
        if ! _tn_cred_plain_ok "$file" || ! _tn_passfile_trim_safe "$file"; then
            return 0
        fi
        TN_KEYTOOL_PASS=""
        IFS= read -r TN_KEYTOOL_PASS < "$file" || true
        TN_KEYTOOL_PASS="${TN_KEYTOOL_PASS%"$cr"}"
    else
        TN_KEYTOOL_PASS="${TN_CRED_PASS:-}"
    fi
    if [[ -z "$TN_KEYTOOL_PASS" ]]; then
        unset TN_KEYTOOL_PASS
        return 0
    fi
    if ! dd="$(detect_data_dir)" || [[ -z "$dd" ]]; then
        unset TN_KEYTOOL_PASS
        TN_CRED_PASS=""
        edit_error "keytool verify cannot run: the node data dir cannot be read from .node-meta (see above); nothing was changed"
        return 1
    fi
    rc=0
    out="$(edit_keytool_verify_run "$spec" "$dd" 2>&1)" || rc=$?
    # Only the first line of keytool's output is ever shown, and not even that
    # when it holds the passphrase.
    first="$(printf '%s\n' "$out" | awk 'NF { print; exit }')"
    [[ "$first" != *"$TN_KEYTOOL_PASS"* ]] || first=""
    out=""
    unset TN_KEYTOOL_PASS
    case "$rc" in
        0)
            edit_log "keytool verify: the passphrase opens the BLS key in ${dd}"
            return 0
            ;;
        4|125|126|127)
            # tn_keytool or docker could not start it.
            TN_CRED_PASS=""
            edit_error "keytool verify could not run (exit ${rc}${first:+: ${first}}); nothing was changed. Fix the cause and try again."
            return 1
            ;;
        *)
            TN_CRED_PASS=""
            edit_error "${what} does not open the BLS key in ${dd} (keytool verify, exit ${rc}); nothing was changed. Use the passphrase the key was created with."
            return 1
            ;;
    esac
}

# edit_migrate_credential -- --migrate-credential and the menu: move the node to the
# current unit and start script with its passphrase in the encrypted credential
# (tn_migrate_credential), read from the root-only file or from a unit that holds
# it (tn_migrate_embedded_passphrase); the passphrase is asked for when neither can
# be read. Below systemd 250 a unit that holds it moves to the root-only file
# (testnet only). keytool verify checks the passphrase against the key first
# (edit_keytool_verify). Old copies are shredded once the node is back. rc as the
# helpers.
edit_migrate_credential() {
    local conf rc=0
    conf="$(tn_resolve_config_dir)"
    EDIT_LEGACY_OK=true
    edit_lock || return 1
    TN_CRED_PASS=""
    if tn_has_embedded_passphrase "$TARGET_SERVICE_FILE"; then
        if ! _tn_unit_pass_read "$TARGET_SERVICE_FILE"; then
            edit_warn "the passphrase in ${TARGET_SERVICE_FILE} cannot be read back as one plain value; type it instead"
            edit_cred_type_pass || return 1
        fi
        edit_keytool_verify "The passphrase" || return 1
        tn_migrate_embedded_passphrase "$TARGET_SERVICE_FILE" edit_wait_say || rc=$?
    else
        if [[ ! -f "${conf}/bls-passphrase" ]] \
            && ! [[ "$(meta_get PASSPHRASE_METHOD 2>/dev/null || true)" == "credential" && -f "${conf}/bls-passphrase.cred" ]]; then
            edit_warn "no stored passphrase to move (${conf}/bls-passphrase is missing); type it instead"
            edit_cred_type_pass || return 1
        fi
        # A typed passphrase, else the file the migration reads. With neither,
        # the node already reads the encrypted credential and nothing is written.
        if [[ -n "$TN_CRED_PASS" ]]; then
            edit_keytool_verify "The passphrase" || return 1
        elif [[ -f "${conf}/bls-passphrase" ]]; then
            edit_keytool_verify "The passphrase in ${conf}/bls-passphrase" "${conf}/bls-passphrase" || return 1
        fi
        tn_migrate_credential edit_wait_say || rc=$?
    fi
    TN_CRED_PASS=""
    resolve_launch_file 2>/dev/null || true
    edit_cred_report "$rc" "${TARGET_SERVICE} now runs from the current unit and start script with its passphrase stored as $(meta_get PASSPHRASE_METHOD 2>/dev/null || echo unknown)"
    return "$rc"
}

# edit_reseal -- --reseal and the menu: encrypt the credential again with this host's
# key as it is now (the TPM when there is a usable one) and the PCR choice
# (--bind-pcrs LIST, --bind-pcrs none, else the recorded one): after a TPM change, a
# PCR policy change, or a move between host and host+tpm2. The value is decrypted
# into a pipe, never a file; when it no longer decrypts here it is asked for, and
# keytool verify checks it against the key (edit_keytool_verify). Then the restart
# steps of a migration, with the old credential put back if the node does not come
# up. rc as _tn_cred_switch.
edit_reseal() {
    local cred net key pcrs rc=0 restart=yes
    cred="$(tn_resolve_config_dir)/bls-passphrase.cred"
    if [[ "$(meta_get PASSPHRASE_METHOD 2>/dev/null || true)" != "credential" || ! -f "$cred" ]]; then
        edit_error "this node does not keep its passphrase as an encrypted credential; run sudo ./edit-config.sh --migrate-credential first"
        return 1
    fi
    if ! tn_creds_supported; then
        edit_error "systemd-creds is not available on this host"
        return 1
    fi
    edit_lock || return 1
    TN_CRED_PASS="$(systemd-creds decrypt "--name=${TN_CRED_NAME}" "$cred" - 2>/dev/null)" || TN_CRED_PASS=""
    if [[ -z "$TN_CRED_PASS" ]]; then
        edit_warn "${cred} does not decrypt on this host any more; type the passphrase to seal it again"
        edit_cred_type_pass || return 1
    fi
    net="$(tn_detect_network 2>/dev/null)" || net=""
    if [[ "$EDIT_ALLOW_NO_TPM" == "true" ]]; then
        TN_ALLOW_NO_TPM=1
    fi
    if ! key="$(tn_credential_key "$net")"; then
        TN_CRED_PASS=""
        if tn_tpm2_libs_missing; then edit_error "$(tn_tpm_libs_text)"
        else edit_error "no usable TPM2 here; pass --allow-no-tpm to seal it with the host key alone"; fi
        return 1
    fi
    pcrs="$(edit_cred_pcrs "$key")"
    edit_keytool_verify "The passphrase" || return 1
    systemctl is-active --quiet "$TARGET_SERVICE" 2>/dev/null || restart=no
    _tn_cred_switch credential "$key" "$pcrs" edit_wait_say "$restart" || rc=$?
    TN_CRED_PASS=""
    edit_cred_report "$rc" "the credential is sealed again (${key}${pcrs:+, PCRs ${pcrs}})"
    return "$rc"
}

# edit_pause -- hold the result on screen in the menu.
edit_pause() {
    edit_unlock
    echo ""
    read -r -p "  Press Enter to return to menu..." || true
}

# edit_bls_passphrase -- menu 5: change the stored passphrase, seal the credential
# again, or move the node to the encrypted credential. A node whose unit still
# holds the passphrase (or runs docker inline, or used the old TPM method) is
# offered the move only.
edit_bls_passphrase() {
    print_header "Edit BLS Passphrase"
    local reason method choice
    if reason="$(edit_legacy_reason)"; then
        print_warn "This node must move to the current unit and start script first: ${reason}."
        print_info "The move stores the passphrase as an encrypted credential (or, below systemd ${TN_CRED_MIN_SYSTEMD}, in a root-only file) and shreds the old copies."
        if confirm "Move it now?"; then
            edit_migrate_credential || true
        fi
        edit_pause
        return 0
    fi
    method="$(meta_get PASSPHRASE_METHOD 2>/dev/null || true)"
    case "$method" in
        credential) print_info "Stored as an encrypted credential ($(meta_get CREDENTIAL_KEY 2>/dev/null || echo host))." ;;
        *) print_info "Stored in the root-only file $(tn_resolve_config_dir)/bls-passphrase." ;;
    esac
    echo ""
    echo "  1) Change the stored passphrase"
    if [[ "$method" == "credential" ]]; then
        echo "  2) Seal the credential again (TPM or PCR change)"
    elif tn_creds_supported; then
        echo "  2) Move it to an encrypted credential"
    fi
    echo "  3) Back"
    read -r -p "  Enter choice [1-3]: " choice || choice=3
    case "$choice" in
        1) edit_change_passphrase ;;
        2)
            if [[ "$method" == "credential" ]]; then
                edit_reseal || true
            elif tn_creds_supported; then
                edit_migrate_credential || true
            fi
            edit_pause
            ;;
        *) return 0 ;;
    esac
}

# edit_change_passphrase -- store a new passphrase (asked twice, no echo; the rules of
# tn_passphrase_ok for this network, mainnet rules when it cannot be told) as the
# encrypted credential where systemd-creds works, else in the root-only file, then
# restart through the committee guard and the epoch wait; the old files come back if
# the node does not unlock its key. Keys are not re-encrypted: they must already be
# wrapped with the new passphrase, which keytool verify checks before anything is
# written (edit_keytool_verify).
edit_change_passphrase() {
    print_warn "Changing the BLS passphrase updates the stored passphrase used"
    print_warn "to decrypt your keys at startup. This does NOT re-encrypt your"
    print_warn "key files -- your keys must have been generated with this passphrase."
    print_warn "Only use this if you know your keys match the new passphrase."
    echo ""
    if ! confirm "Are you sure you want to change the stored passphrase?"; then
        print_info "Passphrase unchanged."
        return 0
    fi
    local network new_pass="" new_confirm="" cr=$'\r' target=stdin key="" pcrs="" restart=yes rc=0
    network="$(tn_detect_network 2>/dev/null)" || network="mainnet"
    while true; do
        IFS= read -r -s -p "  Enter new BLS passphrase: " new_pass || new_pass=""
        echo ""
        IFS= read -r -s -p "  Confirm new BLS passphrase: " new_confirm || new_confirm=""
        echo ""
        new_pass="${new_pass%"$cr"}"
        new_confirm="${new_confirm%"$cr"}"
        [[ "$new_pass" == "$new_confirm" ]] && break
        print_warn "Passphrases do not match -- try again."
    done
    new_confirm=""
    if ! tn_passphrase_ok "$new_pass" "$network"; then
        new_pass=""
        print_error "Passphrase refused: it must not be empty, must not start or end with a space or tab, and must not contain a line break."
        if [[ "$network" == "mainnet" ]]; then
            print_info "On mainnet it must also be at least 16 bytes long."
        fi
        print_info "Passphrase unchanged."
        edit_pause
        return 0
    fi
    if ! menu_lock; then
        new_pass=""
        return 0
    fi
    TN_CRED_PASS="$new_pass"
    new_pass=""
    if tn_creds_supported; then
        target=credential
        [[ "$EDIT_ALLOW_NO_TPM" == "true" ]] && TN_ALLOW_NO_TPM=1
        if ! key="$(tn_credential_key "$network")"; then
            TN_CRED_PASS=""
            if tn_tpm2_libs_missing; then print_error "$(tn_tpm_libs_text) Passphrase unchanged."
            else print_error "No usable TPM2 here: pass --allow-no-tpm to keep the passphrase encrypted with the host key alone. Passphrase unchanged."; fi
            edit_pause
            return 0
        fi
        pcrs="$(edit_cred_pcrs "$key")"
    fi
    # The key files are not re-encrypted, so the key must already open with the
    # new passphrase; if it does not, the node cannot open its key at its next start.
    if ! edit_keytool_verify "The new passphrase"; then
        print_info "Passphrase unchanged."
        edit_pause
        return 0
    fi
    systemctl is-active --quiet "$TARGET_SERVICE" 2>/dev/null || restart=no
    _tn_cred_switch "$target" "$key" "$pcrs" edit_wait_say "$restart" || rc=$?
    TN_CRED_PASS=""
    edit_cred_report "$rc" "the new passphrase is stored ($( [[ "$target" == credential ]] && echo "encrypted credential, ${key}" || echo "root-only file" ))"
    edit_pause
    return 0
}

edit_p2p_ports() {
    print_header "Edit P2P Ports"

    # if/fi (not `[[ ]] &&`): this function runs under errexit, and the &&
    # form returns 1 when the first read already found a value.
    local current_primary current_worker
    current_primary=$(read_env_var "PRIMARY_LISTENER_MULTIADDR" "$TARGET_SERVICE_FILE" || true)
    if [[ -z "$current_primary" ]]; then
        current_primary=$(read_listener_from_launch "PRIMARY_LISTENER_MULTIADDR" || true)
    fi
    current_worker=$(read_env_var "WORKER_LISTENER_MULTIADDR" "$TARGET_SERVICE_FILE" || true)
    if [[ -z "$current_worker" ]]; then
        current_worker=$(read_listener_from_launch "WORKER_LISTENER_MULTIADDR" || true)
    fi

    print_info "Current primary listener: ${current_primary:-unknown}"
    print_info "Current worker listener:  ${current_worker:-unknown}"
    echo ""
    print_info "Default ports are 49590 (primary) and 49594 (worker)."
    print_info "Only change these if you have a port conflict."
    echo ""

    local new_primary_port new_worker_port
    read -r -p "  Primary P2P port [49590]: " input
    new_primary_port="${input:-49590}"
    read -r -p "  Worker P2P port  [49594]: " input
    new_worker_port="${input:-49594}"

    if ! validate_port "$new_primary_port"; then
        print_error "Invalid primary port: ${new_primary_port}. Must be 1-65535."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    if ! validate_port "$new_worker_port"; then
        print_error "Invalid worker port: ${new_worker_port}. Must be 1-65535."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    if [[ "$new_primary_port" == "$new_worker_port" ]]; then
        print_error "Primary and worker ports cannot be the same."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    menu_lock || return 0
    backup_edit_targets || return 0

    # Rebuild multiaddrs with new ports keeping same IP/protocol
    local new_primary new_worker
    if [[ -n "$current_primary" ]]; then
        new_primary=$(echo "$current_primary" | sed "s|/udp/[0-9]*/|/udp/${new_primary_port}/|")
        new_worker=$(echo "$current_worker" | sed "s|/udp/[0-9]*/|/udp/${new_worker_port}/|")
    else
        new_primary="/ip4/0.0.0.0/udp/${new_primary_port}/quic-v1"
        new_worker="/ip4/0.0.0.0/udp/${new_worker_port}/quic-v1"
    fi

    if ! { set_listener_var "PRIMARY_LISTENER_MULTIADDR" "$new_primary" \
        && set_listener_var "WORKER_LISTENER_MULTIADDR" "$new_worker"; }; then
        edit_restore_backups || true
        edit_unlock
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    print_ok "P2P ports updated"
    print_info "Primary: ${new_primary}"
    print_info "Worker:  ${new_worker}"
    apply_changes
}

edit_docker_image() {
    print_header "Update Docker Image"

    local exec_start
    exec_start=$(read_launch_line "$TARGET_LAUNCH_FILE")

    if ! echo "$exec_start" | grep -qF "docker run"; then
        print_warn "This node is not running via Docker."
        print_info "Docker image updates only apply to Docker installs."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    local current_image
    current_image="$(launch_docker_image "$exec_start")"

    local net repo
    net="$(_tn_guard_network)"
    if [[ -z "$net" ]]; then
        print_error "Cannot tell this node's network, so its image repository is unknown; the image is not changed."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    # tn_docker_network_ok says why (mainnet has no release that verifies yet).
    if ! tn_docker_network_ok "$net" || ! repo="$(tn_docker_repo_for "$net")"; then
        print_error "No ${net} image can be used yet; the image is not changed."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    print_info "Current image: ${current_image:-unknown}"
    echo ""
    if [[ "$net" == "devnet" ]]; then
        # Devnet has no signed releases: an image is named by digest only.
        print_info "Enter the devnet image by digest, such as ${repo}@sha256:<digest>"
        print_info "(devnet has no signed releases, so no release tag names an image)."
    elif [[ "$net" == "mainnet" ]]; then
        print_info "Enter a mainnet release tag (such as v1.0.0) to run that release's image by"
        print_info "digest. A digest alone is taken only for a mainnet release this node has installed."
    else
        print_info "Enter a ${net} release tag (such as ${DEFAULT_DOCKER_TAG}) to run that release's"
        print_info "image by digest, or the image itself as ${repo}@sha256:<digest>."
    fi
    print_info "The node never runs an image by tag. Enter keeps the current image."
    echo ""

    local input out new_image new_tag
    read -r -p "  Release tag or image: " input
    if [[ -z "$input" || "$input" == "$current_image" ]]; then
        print_info "Image unchanged."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    if ! edit_floor_check "$input" "$net"; then
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    if ! out="$(tn_docker_resolve_ref "$net" "$input")"; then
        print_error "Image refused: ${input}"
        if [[ "$net" == "devnet" ]]; then
            print_info "Give the devnet image by digest: ${repo}@sha256:<digest>."
        elif [[ "$net" == "mainnet" ]]; then
            print_info "Give a mainnet release tag; a digest alone is taken only for a mainnet release this node has installed."
        else
            print_info "Give a ${net} release tag, or ${repo}@sha256:<digest>."
        fi
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    new_image="${out%% *}"
    new_tag="${out#* }"
    if [[ "$new_image" == "$current_image" ]]; then
        print_info "The node already runs ${new_image}."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    print_step "Pulling new image: ${new_image}..."
    if ! docker pull "$new_image" || ! tn_docker_holds_digest "$new_image"; then
        print_error "Failed to pull ${new_image}, or Docker does not hold it under that digest."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    print_ok "Image pulled successfully"
    if ! tn_docker_image_network_ok "$net" "$new_image"; then
        print_error "Refusing ${new_image}: it is not a ${net} image (see above). The image is not changed."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    menu_lock || return 0
    backup_edit_targets || return 0

    # The start script and unit are rendered again with the new image.
    if ! swap_docker_image "$new_image"; then
        edit_restore_backups || true
        edit_unlock
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    edit_record_image "$new_image" "$new_tag"
    print_ok "Launch config updated to use: ${new_image}${new_tag:+ (${new_tag})}"
    apply_changes

}

edit_bootstrap_peers() {
    print_header "Edit Bootstrap Peers"

    local peers current input
    peers="$(tn_resolve_config_dir)/bootstrap-peers.yaml"
    if current="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --bootstrap-peers 2>/dev/null)"; then
        print_info "Current: --bootstrap-peers ${current}"
    else
        print_info "Current: none (the node dials the bootstrap servers in its genesis)"
    fi
    echo ""
    print_info "A bootstrap peers file is a YAML or JSON map of peers keyed by BLS public"
    print_info "key, at most 64 KiB. The node dials them at start instead of the genesis"
    print_info "bootstrap servers. The node binary checks the file, then it is installed"
    # network-gated: release named in the testnet tag form, shown on every network; edit_need_flag asks the installed release
    print_info "as ${peers}. Needs v0.15.0-adiri or later."
    echo ""

    read -r -p "  Absolute path to the peers file, or none to remove (Enter to cancel): " input || true
    if [[ -z "$input" ]]; then
        print_info "Unchanged."
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    menu_apply set_bootstrap_peers "$input" "Bootstrap peers"
}

edit_state_export() {
    print_header "Edit State Export"

    local current="off" keep choice value input
    if tn_launch_flag_get "$TARGET_LAUNCH_FILE" --enable-state-export >/dev/null 2>&1; then
        current="on, keep every epoch"
        if keep="$(tn_launch_flag_get "$TARGET_LAUNCH_FILE" --state-export-keep 2>/dev/null)"; then
            current="on, keep the last ${keep} epochs"
        fi
    fi
    print_info "Current: ${current}"
    echo ""
    print_info "With state export on, the node writes the execution state at each epoch"
    print_info "boundary to <data dir>/consensus-db/state_exports/epoch-N/."
    echo ""
    echo "  1) Off"
    # network-gated: release named in the testnet tag form, shown on every network
    echo "  2) On, keep every epoch's export     (v0.13.0-adiri or later)"
    # network-gated: release named in the testnet tag form, shown on every network
    echo "  3) On, keep only the last N epochs   (v0.15.0-adiri or later)"
    echo ""

    while true; do
        read -r -p "  Enter choice [1/2/3]: " choice || true
        case "$choice" in
            1) value="off"; break ;;
            2) value="unlimited"; break ;;
            3)
                read -r -p "  Number of epochs to keep [1-999999]: " input || true
                if [[ ! "$input" =~ ^[1-9][0-9]{0,5}$ ]]; then
                    print_error "Enter a whole number from 1 to 999999."
                    echo ""
                    read -r -p "  Press Enter to return to menu..." || true
                    return 0
                fi
                value="$input"
                break
                ;;
            "") print_info "Unchanged."; return 0 ;;
            *) print_warn "Please enter 1, 2, or 3." ;;
        esac
    done
    menu_apply set_state_export "$value" "State export"
}

edit_private_forward_targets() {
    print_header "Edit Private Forward Targets"

    local params current choice value
    params="$(detect_data_dir)/parameters.yaml"
    current="$(params_forward_value "$params")"
    print_info "Current: allow_private_forward_targets: ${current:-false (default)}"
    echo ""
    print_info "A node outside the committee forwards the transactions it receives to the"
    print_info "RPC endpoint a committee member advertises. With false (the default) it"
    print_info "refuses endpoints on loopback, private and link-local addresses. Set true"
    print_info "only on a network where you run every committee node; it is refused on"
    print_info "testnet and mainnet. The setting lives in ${params}."
    echo ""
    echo "  1) false  (default)"
    echo "  2) true   (private networks only)"
    echo ""

    while true; do
        read -r -p "  Enter choice [1/2]: " choice || true
        case "$choice" in
            1) value="false"; break ;;
            2) value="true"; break ;;
            "") print_info "Unchanged."; return 0 ;;
            *) print_warn "Please enter 1 or 2." ;;
        esac
    done
    menu_apply set_private_forward_targets "$value" "allow_private_forward_targets"
}

edit_admission() {
    print_header "Edit Admission Mode"

    local choice value
    print_info "Current: $(admission_mode_text)"
    echo ""
    print_info "The admission mode decides which peers the node takes connections from."
    print_info "Closed admits only the previous, current and next committees, the trusted"
    print_info "nodes and the bootstrap peers. Grace enforces nothing beyond Open and differs"
    print_info "only in the status the node reports, for a rollout towards Closed. The"
    print_info "setting lives in network-config and needs node release ${MIN_ADMISSION_VERSION} or later."
    echo ""
    echo "  1) Open"
    echo "  2) Grace"
    echo "  3) Closed"
    echo ""

    while true; do
        read -r -p "  Enter choice [1/2/3]: " choice || true
        case "$choice" in
            1) value="open"; break ;;
            2) value="grace"; break ;;
            3) value="closed"; break ;;
            "") print_info "Unchanged."; return 0 ;;
            *) print_warn "Please enter 1, 2, or 3." ;;
        esac
    done
    menu_apply set_admission "$value" "Admission mode"
}

# edit_trusted_local_text -- the operator's trusted nodes map as .node-meta records
# it, for the config display and the menu: the copy (TRUSTED_NODES_LOCAL_FILE), none
# when there are no entries of the operator's, or the opt-out of trusted_nodes=none.
# A host set up by an older release, which has no TRUSTED_NODES_LOCAL_FILE, shows the
# map TRUSTED_NODES_FILE names, which was the operator's there.
edit_trusted_local_text() {
    local v rc=0
    v="$(meta_get TRUSTED_NODES_LOCAL_FILE 2>/dev/null)" || rc=$?
    case "$rc" in
        0) ;;
        1) v="$(meta_get TRUSTED_NODES_FILE 2>/dev/null)" || v="" ;;
        *)
            printf 'unknown (TRUSTED_NODES_LOCAL_FILE is set more than once in .node-meta)\n'
            return 0
            ;;
    esac
    case "$v" in
        "") printf 'none\n' ;;
        none) printf 'none, and not the published ones either (trusted_nodes=none)\n' ;;
        *) printf '%s\n' "$v" ;;
    esac
}

edit_trusted_nodes() {
    print_header "Edit Trusted Nodes"

    local cfg current input
    cfg="$(tn_resolve_config_dir)"
    current="$(meta_get TRUSTED_NODES_FILE 2>/dev/null)" || current=""
    print_info "Yours: $(edit_trusted_local_text)"
    print_info "Installed: ${current:-none}"
    echo ""
    print_info "A trusted nodes file is a YAML map keyed by BLS public key, each entry a"
    print_info "hub's primary (network_address, network_key) and its workers, at most 64 KiB."
    print_info "Its shape is checked, then it is kept as ${cfg}/trusted-nodes.local.yaml."
    print_info "In mode closed the nodes the network publishes are added to it; the result"
    print_info "is installed as ${cfg}/trusted-nodes.yaml and written into"
    print_info "network-config. default drops your map and keeps the published nodes; none"
    print_info "trusts no node at all. Set the admission mode first."
    echo ""

    read -r -p "  Absolute path to your trusted nodes file, default, or none (Enter to cancel): " input || true
    if [[ -z "$input" ]]; then
        print_info "Unchanged."
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    menu_apply set_trusted_nodes "$input" "Trusted nodes"
}

# Chain-config directory under the source checkout for a .node-meta NETWORK
# value; nothing for an unknown value.
chain_config_subdir() {
    case "$1" in
        testnet) printf 'testnet' ;;
        mainnet) printf 'mainnet' ;;
        devnet)  printf 'devnet' ;;
    esac
}

# refresh_copy_configs SRC_DIR DATA_DIR -- copy genesis.yaml, committee.yaml
# and parameters.yaml from SRC_DIR into DATA_DIR (the first two under
# genesis/) as the service user: each is copied to a mktemp name beside its
# destination and made 0644, and only when all three are staged are they
# renamed into place. Every step runs through tn_as_service_user, so nothing
# in the data dir is written or re-owned by root. rc 1 when staging failed
# (nothing changed, the staged copies removed); rc 2 when a rename failed
# after an earlier one succeeded.
refresh_copy_configs() {
    local src="$1" dd="$2" i tmp ok=true
    local -a from to tmps
    from=("${src}/genesis.yaml" "${src}/committee.yaml" "${src}/parameters.yaml")
    to=("${dd}/genesis/genesis.yaml" "${dd}/genesis/committee.yaml" "${dd}/parameters.yaml")
    tmps=()
    tn_as_service_user mkdir -p -- "${dd}/genesis" || return 1
    for i in 0 1 2; do
        tmp="$(tn_as_service_user mktemp "${to[$i]%/*}/.tn.XXXXXX")" || tmp=""
        if [[ -z "$tmp" ]]; then
            ok=false
            break
        fi
        tmps+=("$tmp")
        if ! tn_as_service_user cp -- "${from[$i]}" "$tmp" \
            || ! tn_as_service_user chmod -- 0644 "$tmp"; then
            ok=false
            break
        fi
    done
    if [[ "$ok" != "true" ]]; then
        for tmp in ${tmps[@]+"${tmps[@]}"}; do
            tn_as_service_user rm -f -- "$tmp" 2>/dev/null || true
        done
        return 1
    fi
    for i in 0 1 2; do
        if ! tn_as_service_user mv -f -T -- "${tmps[$i]}" "${to[$i]}"; then
            for tmp in ${tmps[@]+"${tmps[@]}"}; do
                tn_as_service_user rm -f -- "$tmp" 2>/dev/null || true
            done
            [[ "$i" -eq 0 ]] && return 1
            return 2
        fi
    done
    return 0
}

# refresh_chain_configs -- menu 13: put this network's chain configs into the
# node's data dir and restart the node. A network with a pinned tag
# (tn_chain_configs_tag: testnet) gets the three files of that tag, the ones
# this script release pins: tn_chain_configs_from_tag reads them into the
# root-owned pinned directory (tn_chain_configs_dir) without pulling or moving
# the checkout, and they are copied from there. A git worktree counts as a
# checkout (its .git is a file), as it does for the library. With no checkout
# and the pinned files not in place, the menu decides as
# ensure_chain_configs_available does, with the same library helpers in the
# same order: a pinned directory no install could use
# (_tn_chain_configs_dest_ok) or a source path that is in the way
# (_tn_chain_configs_clone_target) is refused with the library's reason;
# otherwise it offers to clone the repository at the tag first
# (_tn_chain_configs_clone, the clone setup makes), or says how to get the
# files by hand. The host baseline is made again whenever the helper wrote
# under the config dir, that is unless the pinned files were in place before
# it ran (their contents, owner and modes). A node whose data dir already
# holds the pinned files (hashed by the service user, whose data dir it is) is
# told so and left alone: no prompt, no lock, no restart. A network with
# neither a tag nor pins (mainnet until the genesis ceremony) is refused up
# front: no prompt, no lock, no git.
# One with pins but no tag copies the checkout's files as published (no pull).
# devnet pulls the checkout and copies its files. Before anything is copied:
# the three files present, the pins (tn_chain_configs_check), the same chain id
# as the node's genesis, and, on a network that pins trusted_nodes.yaml or
# bootstrap_servers.yaml, with an admission mode recorded, the trusted nodes map
# merged again from the operator's copy and those pinned files of the copy source
# (edit_trusted_merge), so a merge that is refused leaves the chain configs
# unchanged; network-config and .node-meta follow the copy (edit_admission_write),
# which brings the genesis committee.yaml committee_peers is checked against. On a
# network that pins neither, the admission records, the launch file and
# node-info.yaml are not read and nothing of the admission settings is written.
# The pinned directory's extra files (tn_chain_config_extras_check) count for
# "already holds" and for the clone offer too: a new pin for one of them alone
# leaves the data dir's three files as they are, but changes what a closed node
# trusts. The restart that follows treats the edit as a refresh
# (EDIT_CC_REFRESHED): nothing is put back, neither then nor by a run stopped
# after the copy, and the P2P committee allowlist is synced. Once the update lock
# is taken, every way back to the menu releases it before the "Press Enter"
# prompt.
refresh_chain_configs() {
    print_header "Refresh Chain Configs"

    local source_dir="${TN_ROOT_PREFIX:-}${TN_SOURCE_DIR}"
    local node_data_dir network subdir chain_config_src node_genesis node_id src_id rc
    local tag was_in_place current f got pin_dir clone merge
    if ! node_data_dir="$(detect_data_dir)"; then
        print_error "Cannot tell the node's data dir: DATA_DIR is set more than once in .node-meta. Chain configs unchanged."
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # The network comes from .node-meta. Copying another network's files would
    # move the node to that chain, so an unknown network is refused.
    rc=0
    network="$(meta_get NETWORK)" || rc=$?
    subdir="$(chain_config_subdir "$network")"
    if [[ -z "$subdir" ]]; then
        if [[ "$rc" -eq 2 ]]; then
            print_error "Cannot tell which network this node runs: NETWORK is set more than once in .node-meta. Chain configs unchanged."
        elif [[ -z "$network" ]]; then
            print_error "Cannot tell which network this node runs: .node-meta has no NETWORK. Chain configs unchanged."
        else
            print_error "Cannot refresh chain configs for NETWORK=${network} (.node-meta); expected testnet, mainnet or devnet."
        fi
        print_info "Set NETWORK=testnet (or mainnet) in $(node_meta_path 2>/dev/null || echo .node-meta) and try again."
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # Neither a tag nor pins (mainnet until the genesis ceremony): there is
    # nothing this release could install, so refuse before the prompt, the lock
    # or any git.
    tag="$(tn_chain_configs_tag "$network")"
    if [[ -z "$tag" && "$network" != "devnet" && -z "$(tn_chain_config_pin "$network" genesis.yaml)" ]]; then
        print_error "This script release pins no ${network} chain configs yet, so there is nothing to install. Chain configs unchanged."
        print_info "They come with a signed scripts release (update-scripts.sh); run this again after one."
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # A network with a pinned tag: first, is there anything to do? The node
    # already has the pinned files when the three in its data dir (where
    # refresh_copy_configs puts them) are regular files, not symlinks, with the
    # pinned sha256. The service user tests and reads them: root never opens a
    # path that user controls.
    if [[ -n "$tag" ]]; then
        current=true
        for f in genesis/genesis.yaml genesis/committee.yaml parameters.yaml; do
            # shellcheck disable=SC2016  # $1 expands in the child shell
            got="$(tn_as_service_user sh -c '[ -f "$1" ] && [ ! -L "$1" ] && exec sha256sum < "$1"' \
                sh "${node_data_dir}/${f}" 2>/dev/null)" || got=""
            got="${got%% *}"
            tn_chain_config_pin_ok "$network" "${f##*/}" "$got" || current=false
        done
        # The extra files are read from the pinned directory (root's), not from
        # the data dir: a closed node's trusted nodes map is merged from there.
        tn_chain_config_extras_check "$(tn_chain_configs_dir "$network")" "$network" >/dev/null 2>&1 \
            || current=false
        if [[ "$current" == "true" ]]; then
            print_ok "Nothing to refresh: the node's data dir already holds the ${network} chain configs this script release pins (${tag}), so ${TARGET_SERVICE} was not restarted."
            print_info "If ${TARGET_SERVICE} has not been restarted since these files were copied, use 14) Restart node."
            print_info "New pins come with a signed scripts release (update-scripts.sh); run this again after one."
            echo ""
            read -r -p "  Press Enter to return to menu..." || true
            return 0
        fi
        print_info "This installs the ${network} chain configs this script release pins (genesis,"
        print_info "committee and parameters at ${tag}) in your node data directory. They are"
        print_info "read from that tag; the repository checkout is not pulled or moved."
        print_info "New pins come with a signed scripts release (update-scripts.sh)."
    elif [[ "$network" == "devnet" ]]; then
        print_info "This pulls the latest ${network} chain configs from the repository and"
        print_info "copies them to your node data directory."
        print_info "Use this when the network restarts with new genesis/committee/parameters."
    else
        print_info "This copies the ${network} chain configs from the repository checkout, as"
        print_info "published (no pull), to your node data directory if they match the pins of this script release."
    fi
    echo ""
    print_warn "The node will be restarted to apply the new configs."
    echo ""

    if ! confirm "Refresh chain configs for ${TARGET_SERVICE}?"; then
        print_info "Cancelled."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    # Nothing to read the pinned files from (no checkout; a git worktree, its
    # .git a file, is one) and the pinned directory does not hold them: offer
    # the clone setup makes, at the tag, over https, without submodules. First
    # the library's own checks, in the order ensure_chain_configs_available
    # runs them: a pinned directory no install could use and a source path
    # that is in the way are refused, with the library's reason, before the
    # question, so no clone is offered or made for nothing. The question waits
    # with the update lock free; the lock is taken for the clone, since
    # update-node.sh fetches in the same checkout, and kept for the rest of the
    # refresh.
    if [[ -n "$tag" && ! -e "${source_dir}/.git" ]] \
        && ! { tn_chain_configs_check "$(tn_chain_configs_dir "$network")" "$network" \
            && tn_chain_config_extras_check "$(tn_chain_configs_dir "$network")" "$network"; } >/dev/null 2>&1; then
        pin_dir="$(tn_chain_configs_dir "$network")"
        rc=0
        _tn_chain_configs_dest_ok "$pin_dir" edit_wait_say || rc=$?
        [[ "$rc" -ne 0 ]] || _tn_chain_configs_clone_target "$source_dir" edit_wait_say || rc=1
        if [[ "$rc" -ne 0 ]]; then
            if [[ "$rc" -eq 1 ]]; then
                print_error "The pinned ${network} chain configs (${tag}) were not installed (see above). Chain configs unchanged."
            else
                print_error "The pinned ${network} chain configs (${tag}) could not be installed (see above). Chain configs unchanged."
            fi
            echo ""
            read -r -p "  Press Enter to return to menu..." || true
            return 0
        fi
        print_warn "There is no repository checkout at ${source_dir} to read the pinned ${network} chain configs (${tag}) from, and ${pin_dir} does not hold them."
        print_info "They can be read from a clone of the repository at that tag, the one setup makes:"
        print_info "Tag: ${tag}"
        print_info "Repository: ${TN_REPO}"
        print_info "Clone destination: ${source_dir}"
        clone=declined
        if confirm "Clone the repository at ${tag} into ${source_dir} now?"; then
            menu_lock || return 0
            clone=failed
            if [[ -e "${source_dir}/.git" ]] || _tn_chain_configs_clone "$source_dir" "$tag"; then
                clone=cloned
            fi
        fi
        if [[ "$clone" != "cloned" ]]; then
            edit_unlock
            if [[ "$clone" == "failed" ]]; then
                print_error "Could not clone the repository into ${source_dir} (see above). Chain configs unchanged."
            else
                print_info "Not cloned. Chain configs unchanged."
            fi
            print_info "Clone the repository at that tag (as root), then run this again:"
            print_info "  sudo git clone --branch ${tag} ${TN_REPO} ${source_dir}"
            print_info "or put the three files of that tag into ${pin_dir} (root, 0644):"
            for f in genesis.yaml committee.yaml parameters.yaml; do
                print_info "  https://raw.githubusercontent.com/Telcoin-Association/telcoin-network/${tag}/chain-configs/${network}/${f}"
            done
            echo ""
            read -r -p "  Press Enter to return to menu..." || true
            return 0
        fi
    fi

    # update-node.sh fetches and builds in the same checkout, so this waits for
    # it too (a no-op when the clone above took the lock).
    menu_lock || return 0

    chain_config_src="${source_dir}/chain-configs/${subdir}"
    if [[ -n "$tag" ]]; then
        # The files at the pinned tag, into the pinned directory: no pull and no
        # submodule command, so the checkout (a source install's build tree)
        # stays where it is.
        chain_config_src="$(tn_chain_configs_dir "$network")"
        # The helper writes nothing only when the pinned files are already in
        # place: the pinned contents and the owner and modes its install sets,
        # the test it makes itself. Anything else (an install, or a reinstall
        # of the right files with the wrong owner or modes) rewrites files
        # under the config dir.
        was_in_place=false
        if tn_chain_configs_check "$chain_config_src" "$network" >/dev/null 2>&1 \
            && tn_chain_config_extras_check "$chain_config_src" "$network" >/dev/null 2>&1 \
            && _tn_chain_configs_in_place "$chain_config_src"; then
            was_in_place=true
        fi
        rc=0
        tn_chain_configs_from_tag "$source_dir" "$network" edit_wait_say || rc=$?
        if [[ "$rc" -ne 0 ]]; then
            if [[ "$rc" -eq 1 ]]; then
                print_error "The pinned ${network} chain configs (${tag}) were not installed (see above). Chain configs unchanged."
            else
                # The helper's warning above names the cause. A clone is
                # offered on the next run only while there is no checkout and
                # the pinned directory does not hold the files.
                print_error "The pinned ${network} chain configs (${tag}) could not be installed (see above). Chain configs unchanged."
                if [[ ! -e "${source_dir}/.git" ]] \
                    && ! { tn_chain_configs_check "$chain_config_src" "$network" \
                        && tn_chain_config_extras_check "$chain_config_src" "$network"; } >/dev/null 2>&1; then
                    print_info "Run this again to be offered a clone of the repository at ${tag}."
                fi
            fi
            edit_unlock
            echo ""
            read -r -p "  Press Enter to return to menu..." || true
            return 0
        fi
        # The pinned directory lies in the config dir, which the host baseline
        # covers: files the helper just wrote there are taken into it now,
        # whatever the rest of the refresh does.
        [[ "$was_in_place" == "true" ]] || edit_baseline_refresh
    elif [[ -e "${source_dir}/.git" && "$network" == "mainnet" ]]; then
        # Pins but no tag: nothing is fetched or pulled; the files as
        # published meet the pins below.
        print_info "Mainnet chain configs are used as published (no pull)."
    elif [[ -e "${source_dir}/.git" ]]; then
        # devnet has no pins: the checkout's default branch, pulled.
        print_step "Pulling latest chain configs..."
        if ! git -C "$source_dir" pull; then
            print_error "git pull failed in ${source_dir}. Chain configs unchanged."
            edit_unlock
            echo ""
            read -r -p "  Press Enter to return to menu..." || true
            return 0
        fi
        print_ok "Repository updated"
        # Warn-only: chain configs live in the superproject; keep submodules in
        # step anyway so a later source build starts from a consistent tree.
        tn_sync_submodules "$source_dir" || \
            print_warn "submodule sync reported an issue -- chain configs are unaffected"
    else
        print_warn "Source directory not found at ${source_dir}"
        print_info "Cannot refresh chain configs without the cloned repository."
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # Copy updated configs
    if [[ ! -d "$chain_config_src" ]]; then
        print_warn "Chain config directory not found at ${chain_config_src}"
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # Verify source files exist before any copy so we never wipe live state
    # with empty/missing sources.
    local missing=()
    [[ -f "${chain_config_src}/genesis.yaml"    ]] || missing+=("genesis.yaml")
    [[ -f "${chain_config_src}/committee.yaml"  ]] || missing+=("committee.yaml")
    [[ -f "${chain_config_src}/parameters.yaml" ]] || missing+=("parameters.yaml")
    if (( ${#missing[@]} > 0 )); then
        print_error "Missing chain config files at ${chain_config_src}:"
        for f in "${missing[@]}"; do print_info "  ${f}"; done
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # The pinned hashes (tn_chain_configs_check), before anything is copied.
    if ! tn_chain_configs_check "$chain_config_src" "$network" edit_wait_say; then
        print_error "The chain configs in ${chain_config_src} do not match the ${network} pins (see above). Chain configs unchanged."
        print_info "New pins come with a signed scripts release (update-scripts.sh)."
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # Same chain or nothing: the node's current genesis and the new one must
    # both declare a chain id, and the same one.

    node_genesis="${node_data_dir}/genesis/genesis.yaml"
    node_id="$(tn_genesis_chain_id "$node_genesis" 2>/dev/null || true)"
    src_id="$(tn_genesis_chain_id "${chain_config_src}/genesis.yaml" 2>/dev/null || true)"
    if [[ -z "$node_id" || -z "$src_id" || "$node_id" != "$src_id" ]]; then
        print_error "Not refreshing: the node's genesis (${node_genesis}) is chain ${node_id:-unknown} and ${chain_config_src}/genesis.yaml is chain ${src_id:-unknown}. Both must be known and equal. Chain configs unchanged."
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    print_ok "Chain id ${src_id} matches the node's genesis"

    # On a network that pins trusted_nodes.yaml or bootstrap_servers.yaml, with an
    # admission mode recorded, the trusted nodes map is merged again from the
    # operator's copy and the published files of the copy source, as setup-node
    # merges it, before anything is copied: a refusal (a pinned file missing or
    # changed, a contradiction the node would refuse at start) leaves the chain
    # configs as they were, and whatever the merge wrote is put back. A network
    # that pins neither has nothing published to merge: the refresh then reads no
    # admission record, launch file or node-info.yaml for it, and leaves the map,
    # network-config and .node-meta alone.
    merge=false
    rc=0
    for f in trusted_nodes.yaml bootstrap_servers.yaml; do
        [[ -z "$(tn_chain_config_extra_pin "$network" "$f" 2>/dev/null)" ]] || merge=true
    done
    if [[ "$merge" == true ]]; then
        edit_admission_recorded || rc=1
        [[ "$rc" -ne 0 ]] || edit_recorded_mode_ok || rc=1
        [[ "$rc" -eq 0 && -n "$EDIT_ADM_MODE" ]] || merge=false
    fi
    if [[ "$merge" == true ]]; then
        edit_step "Merging the trusted nodes map again"
        edit_trusted_merge "$EDIT_ADM_MODE" "$chain_config_src" || rc=1
    fi
    if [[ "$rc" -ne 0 ]]; then
        [[ ${#EDIT_BK_FILES[@]} -eq 0 ]] || edit_restore_backups || true
        print_error "The trusted nodes map was not merged again (see above). Chain configs unchanged."
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    # The data dir belongs to the service user, so the copy runs as that user
    # (no root cp, no chown -R of the data dir).
    print_step "Copying chain configs to ${node_data_dir} as ${SERVICE_USER}..."
    rc=0
    refresh_copy_configs "$chain_config_src" "$node_data_dir" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        # the merged trusted nodes map goes back with the chain configs
        [[ ${#EDIT_BK_FILES[@]} -eq 0 ]] || edit_restore_backups || true
        if [[ "$rc" -eq 1 ]]; then
            print_error "Could not copy the chain configs into ${node_data_dir} as ${SERVICE_USER}. Chain configs unchanged."
        else
            print_error "Copying the chain configs into ${node_data_dir} stopped part way: some files are new and some are not. Run this again before restarting the node."
        fi
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi
    print_ok "Chain configs updated"
    # The copied chain configs have no backup, so the refresh is done from here: a
    # run stopped before the restart puts nothing back, and does not say it did
    # (edit_on_exit rolls back only while EDIT_PENDING is true, and edit_backup
    # leaves it false for a refresh), as apply_changes keeps a refresh whose restart
    # is refused or fails.
    EDIT_CC_REFRESHED=true
    EDIT_PENDING=false

    # network-config and the records follow the merged map, now that the genesis
    # committee.yaml committee_peers is checked against is in place. A render that
    # fails puts the merged map back; the chain configs stay copied.
    if [[ "$merge" == true ]] && ! edit_admission_write "$EDIT_ADM_MODE"; then
        [[ ${#EDIT_BK_FILES[@]} -eq 0 ]] || edit_restore_backups || true
        print_error "The chain configs were copied into ${node_data_dir}, but the admission settings could not be written to network-config (see above), so the trusted nodes map was put back. Fix that, then set the admission mode again (11) Admission mode) and restart the node."
        edit_unlock
        echo ""
        read -r -p "  Press Enter to return to menu..." || true
        return 0
    fi

    apply_changes
}

restart_node() {
    print_header "Restart Node"

    local status
    if systemctl is-active --quiet "$TARGET_SERVICE" 2>/dev/null; then
        status="running"
    else
        status="stopped"
    fi

    print_info "Service: ${TARGET_SERVICE} (${status})"
    echo ""

    if confirm "Restart ${TARGET_SERVICE} now?"; then
        menu_lock || return 0
        if ! edit_epoch_wait; then
            edit_unlock
            echo ""
            read -r -p "  Press Enter to return to menu..." || true
            return 0
        fi
        print_step "Restarting ${TARGET_SERVICE}..."
        systemctl restart "$TARGET_SERVICE" || true
        sleep 3
        if systemctl is-active --quiet "$TARGET_SERVICE"; then
            print_ok "Node restarted successfully"
            edit_baseline_refresh
            # an edit saved with "restart later" reaches the node only now
            edit_committee_resync
        else
            print_error "Node failed to restart. Check logs:"
            print_info "  journalctl -u ${TARGET_SERVICE} --no-pager -n 30"
        fi
        edit_unlock
    else
        print_info "Cancelled."
    fi

    echo ""
    read -r -p "  Press Enter to return to menu..."
}

# =============================================================================
# MAIN MENU
# =============================================================================

main_menu() {
    while true; do
        # Every edit releases the lock when it is done; this covers any early
        # return. A finished edit is no longer one to put back on exit.
        edit_unlock
        edit_reset_backups
        show_current_config

        echo "  What would you like to change?"
        echo ""
        echo "  1) Listener addresses      (PRIMARY/WORKER_LISTENER_MULTIADDR)"
        echo "  2) Metrics address"
        echo "  3) Log verbosity"
        echo "  4) RPC access              (private / public)"
        echo "  5) BLS passphrase"
        echo "  6) P2P ports               (49590/49594)"
        echo "  7) Docker image            (Docker installs only)"
        echo "  8) Bootstrap peers         (a peers file instead of the genesis list)"
        echo "  9) State export            (off / every epoch / the last N epochs)"
        echo " 10) Private forward targets (private networks only)"
        echo " 11) Admission mode          (open / grace / closed)"
        echo " 12) Trusted nodes           (the hubs a closed node admits)"
        echo " 13) Refresh chain configs   (pinned genesis/committee/parameters)"
        echo " 14) Restart node"
        echo " 15) Exit"
        echo ""

        local choice
        read -r -p "  Enter choice [1-15]: " choice
        case "$choice" in
            1)  edit_listener_addresses      ;;
            2)  edit_metrics                 ;;
            3)  edit_verbosity               ;;
            4)  edit_rpc                     ;;
            5)  edit_bls_passphrase          ;;
            6)  edit_p2p_ports               ;;
            7)  edit_docker_image            ;;
            8)  edit_bootstrap_peers         ;;
            9)  edit_state_export            ;;
            10) edit_private_forward_targets ;;
            11) edit_admission               ;;
            12) edit_trusted_nodes           ;;
            13) refresh_chain_configs        ;;
            14) restart_node                 ;;
            15) echo ""; print_info "Exiting."; exit 0 ;;
            *) print_warn "Please enter 1-15." ;;
        esac
    done
}

# =============================================================================
# --set: ONE EDIT WITHOUT THE MENU
#
# Used by the Telcoin Node Manager UI through the root-owned telcoin-ui-helper,
# which calls:  edit-config.sh --json --set <field>=<value>
# Without --json the same steps print human-readable lines.
#
# --json events on stdout:
#   {"event":"step|log|warn|error","msg":"..."}
#   {"event":"done","ok":true|false[,"rolled_back":true|false],"field":"..."[,"value":"..."],"msg":"..."}
#
# Fields (the header lists their values): primary_listener worker_listener
# metrics verbosity docker_image bootstrap_peers state_export
# allow_private_forward_targets admission trusted_nodes gateway_upstream. Each
# value is validated here with the same validators the menu uses
# (gateway_upstream has no menu entry).
# =============================================================================

# run_set -- validate, take the update lock, save the edit, wait for the epoch
# boundary when the node is in the committee, restart, and check that the
# service stays up. A failed restart puts every changed file back and restarts
# once more, without waiting. An edit that changes nothing ends there, with no
# restart, and so does one that changes only records the node does not read
# (.node-meta, the operator's copy of the trusted nodes map: edit_only_meta_changed).
# A gateway_upstream edit of a node whose unit was inactive or failed when the
# run began ends after the files are written: systemd reloads, nothing starts.
# One whose unit was activating (a crashed node waiting for its automatic
# restart included), deactivating or reloading is refused before any change.
run_set() {
    local field value rc err ustate stopped=false
    edit_require_root
    if [[ "$EDIT_SET_PAIR" != *=* || -z "${EDIT_SET_PAIR%%=*}" ]]; then
        edit_error "--set needs field=value, for example --set state_export=unlimited"
        return 1
    fi
    field="${EDIT_SET_PAIR%%=*}"
    value="${EDIT_SET_PAIR#*=}"
    EDIT_SET_FIELD="$field"
    if ! edit_field_known "$field"; then
        edit_error "field not editable: ${field}"
        return 1
    fi
    if [[ -z "$value" ]]; then
        edit_error "--set ${field}= has no value"
        return 1
    fi
    resolve_target || return 1
    edit_lock || return 1
    edit_reset_backups
    # gateway_upstream only: a node that systemd will not start on its own
    # (inactive, failed) stays stopped. One that is starting, reloading or
    # stopping, or a crashed one waiting for its automatic restart (activating),
    # would pick up the edit without the guarded restart: refused.
    if [[ "$field" == "gateway_upstream" ]]; then
        ustate="$(systemctl is-active "$TARGET_SERVICE" 2>/dev/null)" || true
        case "$ustate" in
            active) ;;
            inactive|failed) stopped=true ;;
            *)
                err="${TARGET_SERVICE} is ${ustate:-in a state systemctl did not report}: the node is starting or restarting (or stopping), neither active nor stopped; wait until it is active, or stop it (sudo systemctl stop ${TARGET_SERVICE}), and run this again"
                edit_error "$err"
                edit_done false "$field" "" "${err}; nothing was changed"
                return 1 ;;
        esac
    fi

    edit_step "Setting ${field}=${value}"
    rc=0
    set_field "$field" "$value" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        err="${EDIT_LAST_ERROR:-edit rejected}"
        err="${err%.}"
        if edit_restore_backups; then
            edit_done false "$field" "" "${err}; nothing was changed"
        else
            edit_done false "$field" "" "${err}; some files could not be restored, see the errors above"
        fi
        return 1
    fi
    if ! edit_any_changed; then
        edit_drop_backups
        edit_done true "$field" "$value" "${field} is already ${value}; nothing changed and ${TARGET_SERVICE} was not restarted"
        return 0
    fi
    if edit_only_meta_changed; then
        edit_drop_backups
        edit_done true "$field" "$value" "${field} is already ${value} for the node; only its ${EDIT_RECORDS_CHANGED} changed, which the node does not read, so ${TARGET_SERVICE} was not restarted"
        return 0
    fi
    edit_report_backups
    if [[ "$stopped" == "true" ]]; then
        # Nothing is started: systemd only reloads, so a changed unit is the
        # one the node's next start runs. The edit is in place, no longer pending.
        if ! systemctl daemon-reload >&2 2>&1; then
            edit_warn "systemctl daemon-reload failed; run it before starting ${TARGET_SERVICE}"
        fi
        EDIT_PENDING=false
        edit_baseline_refresh
        edit_done true "$field" "$value" "applied; ${TARGET_SERVICE} was stopped and stays stopped (not started or restarted), so the change takes effect at its next start"
        return 0
    fi

    rc=0
    edit_restart || rc=$?
    if [[ $rc -eq 0 ]]; then
        edit_baseline_refresh
        edit_committee_resync
        edit_done true "$field" "$value" "applied and ${TARGET_SERVICE} healthy"
        return 0
    fi
    if [[ $rc -eq 2 ]]; then
        # The committee check refused the restart: the node never stopped.
        if edit_restore_backups; then
            edit_done false "$field" "" "the committee quorum check refused the restart; nothing was changed (--allow-quorum-risk overrides for a coordinated restart)" true
        else
            edit_done false "$field" "" "the committee quorum check refused the restart, and some files could not be restored; see the errors above"
        fi
        return 1
    fi

    if edit_rollback_restart; then
        edit_done false "$field" "" "restart failed; rolled back to the previous configuration" true
    else
        edit_done false "$field" "" "restart and rollback failed; inspect journalctl -u ${TARGET_SERVICE}" false
    fi
    return 1
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    local arg
    # --json is found before anything prints: from here on stdout carries JSON
    # events only. The trap releases the update lock on every exit and closes a
    # --json run with a done event when nothing else did.
    for arg in "$@"; do
        if [[ "$arg" == "--json" ]]; then
            JSON_MODE=true
        fi
    done
    if [[ "$JSON_MODE" == "true" ]]; then
        json_setup_fds
    fi
    trap edit_on_exit EXIT
    # A signal ends the run through the EXIT trap with the usual status (128 +
    # the signal number), so a pending edit is put back and --json still ends
    # with a done. The UI sends TERM when its page goes away. A trap runs once
    # the command in progress returns, so during the epoch wait that can take
    # up to one poll interval.
    trap 'EDIT_SIGNAL=TERM; exit 143' TERM
    trap 'EDIT_SIGNAL=INT; exit 130' INT
    trap 'EDIT_SIGNAL=HUP; exit 129' HUP

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json)      JSON_MODE=true; shift ;;
            # Legacy Node Manager UI helpers pass a role flag on every call. The
            # role is decided on-chain, so the flag is accepted and ignored.
            --observer|--validator) LEGACY_ROLE_FLAG="$1"; shift ;;
            --set)
                # A field=value pair starts with the field name, so a word
                # starting with "-" is the next flag: --set has no value.
                if [[ $# -lt 2 || "$2" == -* ]]; then
                    edit_error "--set needs field=value, for example --set state_export=unlimited"
                    exit 1
                fi
                EDIT_SET_GIVEN=true
                EDIT_SET_PAIR="$2"
                shift 2
                ;;
            --no-epoch-wait) NO_EPOCH_WAIT=true; TN_SKIP_EPOCH_WAIT=1; shift ;;
            --allow-quorum-risk) TN_ALLOW_QUORUM_RISK=1; shift ;;
            --allow-port-mismatch) TN_ALLOW_PORT_MISMATCH=1; shift ;;
            --allow-public-metrics) ALLOW_PUBLIC_METRICS=true; shift ;;
            --migrate-credential) EDIT_ACTION=migrate; shift ;;
            --reseal) EDIT_ACTION=reseal; shift ;;
            --allow-no-tpm) EDIT_ALLOW_NO_TPM=true; TN_ALLOW_NO_TPM=1; shift ;;
            --bind-pcrs)
                if [[ $# -lt 2 || "$2" == -* ]]; then
                    edit_error "--bind-pcrs needs a PCR list (for example 7 or 0+7) or none"
                    exit 1
                fi
                EDIT_BIND_PCRS="$2"
                shift 2
                ;;
            -h|--help)
                # The header block only: everything up to its closing rule, without
                # the network-gated: marker lines (tools/check-network-hits.sh). Read
                # from this file, not "$0", which names the caller when sourced.
                awk 'NR == 1 { next } /^# =+$/ { if (++rules == 2) exit; next } /^#[ \t]*network-gated:/ { next } { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
                if [[ "$JSON_MODE" == "true" ]]; then
                    json_emit '{"event":"done","ok":true,"msg":"usage printed on stderr"}'
                fi
                exit 0
                ;;
            *) print_warn "Unknown argument: $1" >&2; shift ;;
        esac
    done

    # The role flags are accepted for old callers and ignored. One stderr line
    # in human mode; nothing in --json mode, whose stdout stays pure JSON.
    if [[ -n "$LEGACY_ROLE_FLAG" && "$JSON_MODE" != "true" ]]; then
        print_info "Ignoring ${LEGACY_ROLE_FLAG}: the node's role is decided on-chain, not by a flag." >&2
    fi

    if [[ -n "$EDIT_BIND_PCRS" && "$EDIT_BIND_PCRS" != "none" ]] && ! tn_pcrs_ok "$EDIT_BIND_PCRS"; then
        edit_error "--bind-pcrs takes TPM PCR indexes 0-23 joined by + (for example 7 or 0+7), or none"
        exit 1
    fi
    if [[ -n "$EDIT_ACTION" ]]; then
        edit_require_root
        resolve_target || exit 1
        local action_rc=0
        if [[ "$EDIT_ACTION" == "migrate" ]]; then
            edit_migrate_credential || action_rc=$?
        else
            edit_reseal || action_rc=$?
        fi
        if [[ "$JSON_MODE" == "true" ]]; then
            if [[ $action_rc -eq 0 ]]; then
                edit_done true passphrase "$EDIT_ACTION" "passphrase ${EDIT_ACTION} done"
            else
                edit_done false passphrase "$EDIT_ACTION" "passphrase ${EDIT_ACTION} failed (rc ${action_rc})" "$([[ $action_rc -eq 2 ]] && echo true || echo false)"
            fi

        fi
        exit "$action_rc"
    fi
    if [[ "$JSON_MODE" == "true" || "$EDIT_SET_GIVEN" == "true" ]]; then
        run_set
        exit $?
    fi


    clear 2>/dev/null || true
    print_header "Telcoin Network Node Configuration Editor  v${SCRIPT_VERSION}"
    check_root
    detect_node
    main_menu
}

main "$@"
