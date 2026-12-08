#!/usr/bin/env bash
# =============================================================================
# firewall-setup.sh -- Telcoin Network Server Firewall Setup
#
# Interactive firewall management and hardening for Telcoin Network nodes.
# Can be run at any time to view current status or apply changes.
#
# USAGE:
#   sudo bash firewall-setup.sh
#   sudo bash firewall-setup.sh --p2p-committee on|off|auto|tick|sync|status
#       P2P committee allowlist: on lets only the sources the node's admission
#       snapshot lists (plus the bootstrap floor and P2P_ALLOW_FROM) reach the P2P
#       ports, and a timer keeps it in step with the committee; off is the kill
#       switch: the P2P ports open to every source behind the new-flow limit,
#       whatever P2P_ALLOW_FROM holds (--enable --p2p-from applies a list to ufw
#       again); auto reads the validator's status from the ConsensusRegistry
#       through the local node and turns the mode on or off to match, and
#       installs a timer that runs it again every 30 minutes (off removes that
#       timer; auto, not on, resumes the following); sync resyncs now; status
#       prints its state.
#   sudo bash firewall-setup.sh --p2p-committee sync --accept-floor-shrink
#       A resync never drops an address from the allowlist floor on its own:
#       one whose files no longer hold an address the floor has keeps the floor
#       it had, names the address and syncs with that floor (exit 4). This
#       resync captures the smaller floor (a hub removed on purpose).
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/common.sh"

readonly SCRIPT_VERSION="2.4.2"
readonly SSH_CONFIG="${TN_ROOT_PREFIX:-}/etc/ssh/sshd_config"

# Ports required for a fully working Telcoin node deployment.
# 43174/tcp is the Uptime Kuma health-monitoring endpoint used by the
# Telcoin Association across all nodes.
# The node P2P consensus ports (UDP; 49590 primary and 49594 worker unless the
# node was set up with others, see fw_p2p_ports) are opened on every install: the
# role is decided on-chain at each epoch, not by the firewall, and a node that
# stakes/activates behind a closed firewall would be unreachable for consensus.
readonly UPTIME_KUMA_PORT="43174"

# The Caddyfile install-caddy.sh writes. Rooted at TN_ROOT_PREFIX (empty in
# production, a temp tree under test), like the resolvers in lib/fallback.sh.
readonly FW_CADDYFILE="${TN_ROOT_PREFIX:-}/etc/caddy/Caddyfile"
# ufw keeps its rule files and enabled flag here; apply_recommended_firewall saves
# them before it changes anything and puts them back when a step fails.
readonly FW_UFW_DIR="${TN_ROOT_PREFIX:-}/etc/ufw"
readonly FW_UFW_DEFAULT="${TN_ROOT_PREFIX:-}/etc/default/ufw"
# The sshd hardening drop-in. The 00- prefix sorts before cloud-init's
# 50-cloud-init.conf, and sshd keeps the first value it reads for a keyword.
readonly FW_SSHD_DROPIN="${TN_ROOT_PREFIX:-}/etc/ssh/sshd_config.d/00-telcoin-hardening.conf"
# Google Cloud IAP TCP forwarding range: kept in the SSH source list on a GCE VM.
readonly FW_IAP_SSH_CIDR="35.235.240.0/20"
# The per-source limit on new P2P flows (nftables table inet tn_p2p, see
# fw_p2p_limit_text): packets of new, not yet answered UDP flows per minute from
# one IPv4 address or IPv6 /64, and the burst of them one source may send before
# that rate applies. TN_P2P_NEW_FLOW_RATE and TN_P2P_NEW_FLOW_BURST override them
# for a run.
readonly FW_P2P_RATE_DEFAULT="20"
readonly FW_P2P_BURST_DEFAULT="40"
# What brings the limit back at boot (fw_p2p_limit_persist): the nft program, and
# the oneshot unit that loads it after ufw.
readonly FW_P2P_LIMIT_FILE="${TN_ROOT_PREFIX:-}/etc/telcoin/p2p-limit.nft"
readonly FW_P2P_LIMIT_SVC="telcoin-p2p-limit.service"
readonly FW_P2P_LIMIT_UNIT="${TN_ROOT_PREFIX:-}/etc/systemd/system/${FW_P2P_LIMIT_SVC}"
# The state directory of the P2P committee allowlist (tn-p2p-allow-sync
# --state-dir), root 0700. It sits outside /etc/telcoin so that a sync every few
# minutes touches nothing auditd or AIDE watch. These scripts write its config;
# the tool writes everything else in it.
readonly FW_ALLOW_DIR="${TN_ROOT_PREFIX:-}/var/lib/telcoin-p2p-allow"
# The units of the P2P committee allowlist (fw_allow_units_write): the boot unit
# that loads the program tn-p2p-allow-sync last applied before the node starts,
# the service that runs one sync, and the timer that starts that service.
readonly FW_ALLOW_SVC="telcoin-p2p-allow.service"
readonly FW_ALLOW_SYNC_SVC="telcoin-p2p-allow-sync.service"
readonly FW_ALLOW_TIMER="telcoin-p2p-allow-sync.timer"
# The nft of the P2P committee allowlist: tn-p2p-allow-sync runs its --nft
# default, /usr/sbin/nft, because neither its units nor the verbs pass --nft,
# so `on` requires that path and the boot unit loads the table with it too.
readonly FW_ALLOW_NFT="/usr/sbin/nft"
# The units of --p2p-committee auto (fw_auto_units_install): the service that
# runs the root-owned runner, which checks one ownership rule over the engine
# copy FW_AUTO_ENGINE (a root-owned copy of this script and its library that
# auto installs, fw_auto_engine_install) and then runs that copy's
# `firewall-setup.sh --p2p-committee tick`, and the timer that starts that
# service. FW_AUTO_DIR holds "last", the record of the last auto or tick run
# (fw_auto_record), which --p2p-committee status prints, and "checkout", the
# scripts checkout auto last ran from (fw_auto_checkout_record).
readonly FW_AUTO_SVC="telcoin-p2p-committee.service"
readonly FW_AUTO_TIMER="telcoin-p2p-committee.timer"
readonly FW_AUTO_RUNNER_PATH="/usr/local/libexec/telcoin/tn-p2p-committee-auto"
readonly FW_AUTO_RUNNER="${TN_ROOT_PREFIX:-}${FW_AUTO_RUNNER_PATH}"
readonly FW_AUTO_DIR="${TN_ROOT_PREFIX:-}/var/lib/telcoin-p2p-committee"
readonly FW_AUTO_ENGINE_PATH="/usr/local/libexec/telcoin/tn-p2p-committee-engine"
readonly FW_AUTO_ENGINE="${TN_ROOT_PREFIX:-}${FW_AUTO_ENGINE_PATH}"

# fw_auto_checkout_ok PATH -- rc 0 when PATH may be recorded as the scripts
# checkout and printed in a command: an absolute path of ASCII letters, digits
# and . _ / @ + - only, at most 1024 characters (PATH_MAX on macOS; it also
# bounds what a damaged record puts in a message), with no empty, . or ..
# component, that is not the engine copy or a path under it. Else rc 1. The
# bracket lists every character it takes, with no range: in a UTF-8 locale on
# glibc a range such as A-Z also takes non-ASCII letters, and a list takes the
# same characters in every locale. So each character taken is one byte, and
# the bound counts bytes too.
fw_auto_checkout_ok() {
    local p="${1:-}" re='^/[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/@+-]*$'
    [[ ${#p} -le 1024 && "$p" =~ $re ]] || return 1
    case "${p}/" in
        *//* | */./* | */../*) return 1 ;;
    esac
    [[ "$p" != "$FW_AUTO_ENGINE" && "$p" != "${FW_AUTO_ENGINE}/"* ]]
}

# fw_auto_checkout_read -- print the checkout recorded in FW_AUTO_DIR/checkout,
# rc 0, when that file is a regular file (not a symlink) of exactly one line
# that fw_auto_checkout_ok accepts, and FW_AUTO_DIR passes tn_root_dir_ok: the
# test tn_write_root_file makes before it writes there, so the record is taken
# only where auto could have written it. Else rc 1 and nothing is printed. The
# line is read with read -r, at most 1025 characters of it (one more than the
# bound, so a longer line is refused without being read whole), and is only
# compared and printed: never sourced, evaluated or split.
fw_auto_checkout_read() {
    local f="${FW_AUTO_DIR}/checkout" p="" more=""
    [[ -f "$f" && ! -L "$f" ]] && tn_root_dir_ok "$FW_AUTO_DIR" || return 1
    { IFS= read -r -n 1025 p && ! IFS= read -r -n 1 more; } 2>/dev/null < "$f" || return 1
    fw_auto_checkout_ok "$p" || return 1
    printf '%s' "$p"
}

# FW_CMD_DIR is the directory named in the commands this script prints for the
# operator (sudo bash DIR/edit-config.sh and the like). It is for display only:
# nothing is run, sourced or read from it. From a scripts checkout it is
# SCRIPT_DIR. The timer runs the engine copy (SCRIPT_DIR is FW_AUTO_ENGINE),
# which the operator never runs by hand and which holds no edit-config.sh, so
# there it is the checkout auto recorded (fw_auto_checkout_read), or else the
# literal ~/telcoin-node-scripts, where the runbook puts the checkout. It is set
# here, not in main, because the tests source this script without running main.
FW_CMD_DIR="$SCRIPT_DIR"
if [[ "$SCRIPT_DIR" == "$FW_AUTO_ENGINE" ]]; then
    FW_CMD_DIR="$(fw_auto_checkout_read)" || FW_CMD_DIR=\~/telcoin-node-scripts
fi

# Source lists for this run: --ssh-from / --p2p-from (comma lists or a file), and
# --ssh-anywhere / --p2p-anywhere (drop a stored list). Empty = not given.
FW_SSH_FROM=""
FW_P2P_FROM=""
FW_SSH_ANYWHERE=false
FW_P2P_ANYWHERE=false
# --gateway-from of this run: the worker gateway source list (a comma list or a
# file), or FW_GW_NONE=true for `--gateway-from none` (drop the stored list and
# its rules). Empty / false = not given.
FW_GW_FROM=""
FW_GW_NONE=false
# Set by fw_load_network: true when no node is installed here (no .node-meta) but
# a worker gateway is (tn_gateway_installed); NETWORK then comes from gateway.meta.
FW_GW_ONLY=false
# The --p2p-committee verb of this run (on, off, auto, tick, sync or status); empty
# without one.
FW_COMMITTEE_VERB=""
# --accept-floor-shrink of this run: a resync may capture a floor without
# addresses the saved floor has (fw_allow_capture_floor keep).
FW_FLOOR_SHRINK=false
# --drop-floor-from FILE of this run: a copy of the trusted-nodes.yaml an edit
# replaced. A resync may then capture a floor that loses only addresses FILE named
# (fw_allow_floor_lost), a narrower leave than --accept-floor-shrink. Empty without it.
FW_FLOOR_DROP_FROM=""
# Set by fw_allow_capture_floor keep when it kept the saved floor because a new
# capture would drop addresses: those addresses, space-separated; else empty.
FW_FLOOR_KEPT=""
# Scratch copies of the floor's source files without the genesis validators that left
# (fw_floor_departed_srcs): their directory and paths.
FW_DEP_DIR=""
FW_DEP_SRCS=()
# Filled by fw_preflight: the validated sshd ports and SSH sources, and (lazily,
# fw_load_p2p_srcs) the P2P sources. An empty source array means "anywhere".
FW_SSH_PORTS=()
FW_SSH_SRCS=()
FW_P2P_SRCS=()
FW_P2P_LOADED=false
# Filled by fw_preflight: the worker gateway sources (fw_sources gw; empty = none)
# and the node RPC port their rules open, next to the health port.
FW_GW_SRCS=()
FW_GW_RPC_PORT=""
# Filled by fw_preflight (fw_p2p_limit_load): the new-flow rate and burst of this run.
FW_P2P_RATE=""
FW_P2P_BURST=""
# Set by fw_p2p_limit_sync while it changes the table and its boot copy: "write"
# (with FW_LIMIT_PROG, the program being loaded) or "delete". fw_on_exit finishes
# or reports a change the run was stopped in (fw_p2p_limit_on_exit).
FW_LIMIT_INFLIGHT=""
FW_LIMIT_PROG=""
# Set by fw_p2p_limit_sync: true when it wrote or deleted the table or its boot
# copy, false when nothing needed changing (so a refresh of what covers those
# files can be skipped).
FW_LIMIT_CHANGED=false
# Filled by fw_preflight: sources of the stored lists that this run's lists
# replace (fw_stale_sources); their per-source rules are deleted on --enable.
FW_SSH_STALE=()
FW_P2P_STALE=()
FW_GW_STALE=()
# Set by apply_recommended_firewall while it changes rules: the saved rule files
# (fw_snapshot), whether ufw was active before, and FW_APPLY_INFLIGHT=true until
# the new rules are complete or the old ones are back. fw_on_exit (the EXIT trap
# of every run; TERM, INT and HUP exit through it) puts the old rules back when
# the run ends while a step is in flight, and removes the saved files.
FW_SNAP=""
FW_WAS_ACTIVE=false
FW_APPLY_INFLIGHT=false
FW_STDERR_SAVED=false
# True while P2P committee mode is on for this run (P2P_COMMITTEE=on in
# .node-meta): the allowlist (nftables table inet tn_p2p_allow) then decides which
# sources reach the P2P ports. Set by the --p2p-committee verbs.
FW_COMMITTEE_ACTIVE=false
# Set by fw_committee_on and fw_committee_off while they change the mode: "on"
# from its first sync until P2P_COMMITTEE=on is recorded, "off" until
# P2P_COMMITTEE=off is. fw_on_exit then takes committee mode off again, or
# finishes taking it off (fw_allow_on_exit).
FW_ALLOW_INFLIGHT=""
# true while fw_auto_reconcile (auto or tick) runs fw_committee_on or
# fw_committee_off, so that an off from auto (or from the undo of an on that
# failed) keeps the auto timer and the engine copy; an operator's off removes
# them (fw_auto_units_remove), which sets FW_AUTO_UNITS_REMOVED=true when
# anything of auto was there, and FW_AUTO_COVERED_REMOVED=true when the runner
# or the engine copy was, the two pieces the host baseline covers.
# fw_auto_engine_install sets FW_AUTO_ENGINE_CHANGED and FW_AUTO_ENGINE_WORD,
# fw_auto_units_install sets FW_AUTO_RUNNER_CHANGED, fw_auto_reconcile sets
# FW_AUTO_NAME and FW_AUTO_MODE_WORD for the summary line, fw_auto_tool_mismatch
# sets FW_AUTO_TOOL_VERSION.
FW_AUTO_INFLIGHT=""
FW_AUTO_UNITS_REMOVED=false
FW_AUTO_COVERED_REMOVED=false
FW_AUTO_ENGINE_CHANGED=false
FW_AUTO_ENGINE_WORD=""
FW_AUTO_RUNNER_CHANGED=false
FW_AUTO_NAME=""
FW_AUTO_MODE_WORD=""
FW_AUTO_TOOL_VERSION=""
# Set by fw_p2p_open, the kill switch's P2P rules: the ports whose open rule
# ufw refused (space separated), and the per-source rules it could not delete
# (one `ufw delete ...` command per line).
FW_P2P_OPEN_FAILED=""
FW_P2P_OPEN_LEFT=""
# Set by fw_allow_bin_ensure: "new" when this run installed tn-p2p-allow-sync where
# there was none, "upgraded" when it replaced another version, else "".
FW_ALLOW_BIN_CHANGED=""
# Set by fw_allow_units_write: true when it wrote a unit file.
FW_ALLOW_UNITS_CHANGED=false

# =============================================================================
# HELPERS
# =============================================================================

# NOTE: get_ssh_port, ufw_active, ufw_has_allow and ufw_installed now live in
# lib/common.sh (COMMON_VERSION >= 1.2.0) so the standalone add-on scripts
# (setup-vpn.sh, setup-observability.sh) share one implementation. They are
# available here via the `source lib/common.sh` above.

# kuma_rule_state — classify the health-port (UPTIME_KUMA_PORT) ufw rule:
#   restricted  allowed only from specific source(s) (e.g. the Association monitor)
#   anywhere    open to any source IP
#   closed      no allow rule present
kuma_rule_state() {
    local allow
    # Only ALLOW rules count -- a lone DENY on the port means "closed" (blocked), not restricted.
    allow="$(ufw status 2>/dev/null | grep -E "^${UPTIME_KUMA_PORT}/tcp[[:space:]]" | grep -iE "[[:space:]]ALLOW[[:space:]]" || true)"
    [[ -n "$allow" ]] || { echo "closed"; return 0; }
    if echo "$allow" | grep -qiE "ALLOW[[:space:]]+Anywhere"; then
        echo "anywhere"
    else
        echo "restricted"
    fi
}

# kuma_restricted_desc — human description of the "restricted" health-port state. Notes
# any operator-chosen sources (kuma_extra_list) layered on top of the TA baseline so the
# status line stays accurate once the operator adds their own monitors.
kuma_restricted_desc() {
    local extras
    extras="$(kuma_extra_list)"
    if [[ -n "$extras" ]]; then
        local -a arr=($extras)
        printf 'restricted to TA (%s) + %d additional: %s' "${TN_KUMA_SRC}" "${#arr[@]}" "$extras"
    else
        printf 'open to the Association monitor only (%s)' "${TN_KUMA_SRC}"
    fi
}

# kuma_offer_anywhere_cleanup — if an open-to-Anywhere rule for the health port still
# exists it shadows the source restriction (ufw evaluates the broadest allow), so list
# the port's rules and offer to delete the offending one by number. No-op otherwise.
kuma_offer_anywhere_cleanup() {
    ufw status 2>/dev/null | grep -E "^${UPTIME_KUMA_PORT}/tcp[[:space:]]" | grep -qiE "ALLOW[[:space:]]+Anywhere" || return 0
    echo ""
    print_warn "An open-to-Anywhere rule for ${UPTIME_KUMA_PORT}/tcp still exists and overrides the restriction."
    print_info "Current ${UPTIME_KUMA_PORT}/tcp rules:"
    ufw status numbered 2>/dev/null | grep -E "${UPTIME_KUMA_PORT}/tcp" | while IFS= read -r line; do print_info "$line"; done
    local rnum
    read -r -p "  Enter the rule NUMBER of the Anywhere rule to delete (blank = skip): " rnum
    if [[ "$rnum" =~ ^[0-9]+$ ]]; then
        if confirm "Delete ufw rule ${rnum}?"; then
            ufw --force delete "$rnum" &>/dev/null
            print_ok "Rule ${rnum} removed (re-check numbers if there is also a (v6) duplicate)"
        fi
    fi
}

# fw_sshd_effective KEYWORD DEFAULT -- the value sshd uses for KEYWORD (lowercase):
# `sshd -T` when it runs, else the first KEYWORD line of sshd_config, else DEFAULT.
fw_sshd_effective() {
    local key="$1" dflt="$2" bin out v=""
    bin="$(fw_sshd_bin)"
    if [[ -n "$bin" ]] && out="$("$bin" -T 2>/dev/null)"; then
        v="$(awk -v k="$key" 'tolower($1) == k { print $2; exit }' <<< "$out")"
    fi
    if [[ -z "$v" ]]; then
        v="$(awk -v k="$key" 'tolower($1) == k { print $2; exit }' "$SSH_CONFIG" 2>/dev/null)" || v=""
    fi
    printf '%s\n' "${v:-$dflt}"
}

get_ssh_password_auth() { fw_sshd_effective passwordauthentication yes; }
get_ssh_root_login()    { fw_sshd_effective permitrootlogin yes; }

# fw_sshd_reload -- reload sshd (ssh.service on Debian/Ubuntu, sshd.service elsewhere).
fw_sshd_reload() {
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || service ssh reload 2>/dev/null
}

# fw_sshd_harden "Keyword value"... -- set each directive in the drop-in
# FW_SSHD_DROPIN (directives already there for other keywords stay), written
# through tn_write_root_file (root 0644). `sshd -t` checks the result: on a failure
# the previous drop-in is put back (or the new one removed), nothing is reloaded and
# rc is 1. Then sshd is reloaded and each keyword is read back with `sshd -T`; a
# value that did not take is a warning (rc 3), as is a sshd_config without an
# Include line for sshd_config.d. rc 2 when the drop-in could not be written.
fw_sshd_harden() {
    local f="$FW_SSHD_DROPIN" bin had=false prev="" content kv key want got rc=0
    bin="$(fw_sshd_bin)"
    if [[ -z "$bin" ]]; then
        print_error "sshd not found; nothing was changed."
        return 1
    fi
    if [[ -L "$f" ]]; then
        print_error "${f} is a symlink; nothing was changed."
        return 1
    fi
    if [[ -f "$f" ]]; then
        had=true
        prev="$(cat -- "$f")" || return 2
    fi
    content="$prev"
    for kv in "$@"; do
        key="${kv%% *}"
        content="$(printf '%s\n' "$content" | awk -v k="$key" 'tolower($1) != tolower(k) && $0 != ""')"
        content="${content:+${content}
}${kv}"
    done
    if [[ "$had" != "true" ]]; then
        content="# Managed by firewall-setup.sh (Telcoin node scripts): sshd hardening.
# 00- sorts before other drop-ins; sshd keeps the first value it reads.
${content}"
    fi
    if [[ ! -d "${f%/*}" ]]; then
        install -d -m 0755 -o root -g root "${f%/*}" || return 2
    fi
    if ! tn_write_root_file "$f" 0644 <<< "$content"; then
        print_error "Could not write ${f}; nothing was changed."
        return 2
    fi
    if ! "$bin" -t >/dev/null 2>&1; then
        print_error "sshd -t rejected the new configuration; putting the previous one back."
        if [[ "$had" == "true" ]]; then
            tn_write_root_file "$f" 0644 <<< "$prev" || print_error "Could not restore ${f}; fix it by hand before the next sshd restart."
        else
            rm -f -- "$f"
        fi
        return 1
    fi
    if ! grep -qiE '^[[:space:]]*Include[[:space:]].*sshd_config\.d' "$SSH_CONFIG" 2>/dev/null; then
        print_warn "${SSH_CONFIG} has no 'Include /etc/ssh/sshd_config.d/*.conf' line, so sshd ignores ${f}."
        rc=3
    fi
    fw_sshd_reload || print_warn "sshd reload failed; the new settings apply at the next sshd restart."
    for kv in "$@"; do
        key="${kv%% *}"
        want="${kv#* }"
        got="$(fw_sshd_effective "$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')" "")"
        if [[ "$(printf '%s' "$got" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$want" | tr '[:upper:]' '[:lower:]')" ]]; then
            print_warn "sshd still reports ${key} ${got:-unknown} (wanted ${want}); an earlier drop-in or a Match block sets it."
            rc=3
        fi
    done
    return "$rc"
}

get_current_ip() {
    local ssh_client="${SSH_CLIENT:-}"
    echo "${ssh_client%% *}"
}

detect_installed_nodes() {
    # A VM runs exactly one node. Print its systemd service ("telcoin.service", or
    # the unit of a legacy install), or "none". The shared resolver
    # tn_resolve_service (lib/fallback.sh) covers unified and legacy installs. A
    # node's role is decided on-chain each epoch, so there is no node type to show.
    local svc
    svc="$(tn_resolve_service 2>/dev/null)" || { echo "none"; return 0; }
    echo "${svc}.service"
}

# =============================================================================
# NODE P2P PORTS
# =============================================================================

# fw_listener_port VAR FILE... -- print the UDP port of the last VAR=<multiaddr>
# assignment on a live line of the FILEs, read in order so a later file wins. The
# forms setup-node.sh writes all match: `-e "VAR=..."` in a docker command,
# `export VAR="..."` in a start wrapper, `Environment="VAR=..."` in a unit. A line
# whose first non-blank character is # is a comment (; too in a .service file),
# and in a wrapper so is the rest of a line from an unquoted # word. rc 1 when no
# FILE gives VAR a multiaddr with a UDP port.
fw_listener_port() {
    local var="$1" f unit port="" p
    shift
    for f in "$@"; do
        [[ -n "$f" && -f "$f" && -r "$f" ]] || continue
        unit=0
        if [[ "$f" == *.service ]]; then
            unit=1
        fi
        p="$(awk -v var="$var" -v unit="$unit" '
            # The line up to an unquoted # word: the shell ignores the rest.
            function code(s,    i, c, q, n) {
                q = ""; n = length(s)
                for (i = 1; i <= n; i++) {
                    c = substr(s, i, 1)
                    if (q != "") { if (c == q) q = ""; continue }
                    if (c == "\\") { i++; continue }
                    if (c == DQ || c == SQ) { q = c; continue }
                    if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t]/)) return substr(s, 1, i - 1)
                }
                return s
            }
            BEGIN { SQ = sprintf("%c", 39); DQ = "\""; re = "[ \t" DQ SQ "=]" var "="; found = "" }
            /^[ \t]*#/ { next }
            unit == 1 && /^[ \t]*;/ { next }
            {
                s = " " (unit == 1 ? $0 : code($0))
                while (match(s, re)) {
                    s = substr(s, RSTART + RLENGTH)
                    v = s
                    if (substr(v, 1, 1) == DQ || substr(v, 1, 1) == SQ) v = substr(v, 2)
                    if (match(v, /[ \t\\"]/)) v = substr(v, 1, RSTART - 1)
                    i = index(v, SQ); if (i > 0) v = substr(v, 1, i - 1)
                    if (match(v, /\/udp\/[0-9]+/)) {
                        p = substr(v, RSTART + 5, RLENGTH - 5)
                        rest = substr(v, RSTART + RLENGTH, 1)
                        if ((rest == "" || rest == "/") && length(p) <= 5 && p + 0 >= 1 && p + 0 <= 65535) found = p + 0
                    }
                }
            }
            END { if (found != "") print found }
        ' "$f" 2>/dev/null)" || p=""
        if [[ -n "$p" ]]; then
            port="$p"
        fi
    done
    [[ -n "$port" ]] || return 1
    printf '%s\n' "$port"
}

# fw_p2p_ports -- print the node's inbound P2P ports (UDP), one "<port> <label>"
# line each: primary, worker-0, worker-1, ... in worker order. Primary and worker
# 0 come from the listener addresses the node is started with
# (PRIMARY_LISTENER_MULTIADDR, WORKER_LISTENER_MULTIADDR in the start wrapper, or
# in the unit when the wrapper does not set them), because that is the port the
# node binds; else from node-info.yaml; else 49590 and 49594. Workers 1 and up
# come from node-info.yaml only (worker N is line N+1 of
# tn_node_info_worker_ports). Always prints at least the primary and worker-0
# lines, so a box with no node, or with a lib/common.sh older than 1.6.0 (see
# fw_lib_check), gets the defaults.
fw_p2p_ports() {
    local target svc file unit ni primary="" w0="" workers="" p i
    if target="$(tn_node_launch_target 2>/dev/null)"; then
        read -r svc _ file <<< "$target"
        unit="${TN_ROOT_PREFIX:-}/etc/systemd/system/${svc}.service"
        primary="$(fw_listener_port PRIMARY_LISTENER_MULTIADDR "$unit" "${TN_ROOT_PREFIX:-}/etc/telcoin/node.env" "$file")" || primary=""
        w0="$(fw_listener_port WORKER_LISTENER_MULTIADDR "$unit" "${TN_ROOT_PREFIX:-}/etc/telcoin/node.env" "$file")" || w0=""
    fi
    ni="$(tn_resolve_data_dir 2>/dev/null || true)/node-info.yaml"
    if [[ -z "$primary" ]] && declare -F tn_node_info_field >/dev/null 2>&1; then
        primary="$(tn_node_info_field "$ni" primary_port 2>/dev/null)" || primary=""
    fi
    if declare -F tn_node_info_worker_ports >/dev/null 2>&1; then
        workers="$(tn_node_info_worker_ports "$ni" 2>/dev/null)" || workers=""
    fi
    if [[ -z "$w0" ]]; then
        w0="$(printf '%s\n' "$workers" | sed -n 1p)"
    fi
    printf '%s primary\n' "${primary:-$DEFAULT_P2P_PORT}"
    printf '%s worker-0\n' "${w0:-$DEFAULT_WORKER_PORT}"
    i=0
    while IFS= read -r p; do
        if (( i > 0 )) && [[ -n "$p" ]]; then
            printf '%s worker-%s\n' "$p" "$i"
        fi
        i=$((i + 1))
    done <<< "$workers"
}

# fw_p2p_what LABEL WORKERS -- the words for an fw_p2p_ports label in messages and
# rule labels: "primary", "worker" when the node has one worker, else "worker N".
fw_p2p_what() {
    case "$1" in
        primary)  printf 'primary' ;;
        worker-*) if [[ "${2:-1}" -gt 1 ]]; then printf 'worker %s' "${1#worker-}"; else printf 'worker'; fi ;;
        *)        printf '%s' "$1" ;;
    esac
}

# fw_p2p_port_text [/] -- the P2P port numbers as one phrase: "49590 and 49594"
# ("49590, 49594 and 49595" for three), or "49590/49594" with the / argument.
fw_p2p_port_text() {
    local style="${1:-and}" port label n i out=""
    local -a ports=()
    while read -r port label; do
        if [[ -n "$port" ]]; then
            ports+=("$port")
        fi
    done < <(fw_p2p_ports)
    n=${#ports[@]}
    i=0
    while (( i < n )); do
        if (( i > 0 )); then
            if [[ "$style" == "/" ]]; then
                out+="/"
            elif (( i == n - 1 )); then
                out+=" and "
            else
                out+=", "
            fi
        fi
        out+="${ports[$i]}"
        i=$((i + 1))
    done
    printf '%s' "$out"
}

# fw_p2p_all_open -- 0 when ufw has an ALLOW rule for every P2P port.
fw_p2p_all_open() {
    local port label
    while read -r port label; do
        [[ -n "$port" ]] || continue
        ufw_has_allow "$port" udp || return 1
    done < <(fw_p2p_ports)
    return 0
}

# fw_p2p_allow -- add an ALLOW rule for every P2P port (ufw skips existing ones).
# In P2P committee mode (FW_COMMITTEE_ACTIVE) that is the open rule of each port
# whatever the source list, and nothing is deleted: the allowlist (nftables table
# inet tn_p2p_allow, which holds the source list as static entries) drops every
# source it does not list, ufw's open rule admits the rest, and per-source rules
# already there stay until the kill switch (fw_p2p_open). Otherwise, with a P2P
# source list (--p2p-from, or P2P_ALLOW_FROM in .node-meta unless the kill
# switch set it aside, see fw_sources) it adds one rule per source and port and
# then deletes the open rule of that port (IPv4 and IPv6 together). The first
# ufw call that fails is reported (fw_try) and ends it with rc 1, so the caller
# stops there; an unreadable source list is rc 1 too.
fw_p2p_allow() {
    local port label s
    fw_load_p2p_srcs || return 1
    while read -r port label; do
        [[ -n "$port" ]] || continue
        if [[ "$FW_COMMITTEE_ACTIVE" == "true" ]]; then
            fw_try "ufw allow ${port}/udp" ufw allow "${port}/udp" || return 1
        elif [[ ${#FW_P2P_SRCS[@]} -gt 0 ]]; then
            for s in "${FW_P2P_SRCS[@]}"; do
                fw_try "ufw allow from ${s} to any port ${port} proto udp" ufw allow from "$s" to any port "$port" proto udp || return 1
            done
            fw_try "ufw delete allow ${port}/udp" ufw delete allow "${port}/udp" || return 1
        else
            fw_try "ufw allow ${port}/udp" ufw allow "${port}/udp" || return 1
        fi
    done < <(fw_p2p_ports)
    return 0
}

# fw_p2p_open -- the kill switch's P2P rules: every P2P port open to every
# source. First the open rule of every port (one ufw allow PORT/udp adds the
# IPv4 and the IPv6 rule), carrying on past one that fails (said, fw_try); only
# then, on each port whose open rule went in, the per-source rules of the
# stored list (P2P_ALLOW_FROM in .node-meta, whatever fw_sources says) are
# deleted, carrying on past a delete that fails, so no source that reached a
# port loses it in between. A port whose open rule failed keeps its per-source
# rules. Other rules on the P2P ports stay. For the caller's report,
# FW_P2P_OPEN_FAILED lists the ports whose open rule failed and FW_P2P_OPEN_LEFT
# the per-source rules left (one ufw delete command per line). rc 0; 1 a ufw
# call failed.
fw_p2p_open() {
    local port label s stored rc=0
    local -a srcs=() ports=() opened=()
    FW_P2P_OPEN_FAILED=""
    FW_P2P_OPEN_LEFT=""
    stored="$(addon_meta_get P2P_ALLOW_FROM 2>/dev/null)" || stored=""
    while IFS= read -r s; do
        s="${s//[[:space:]]/}"
        [[ -n "$s" ]] || continue
        fw_src_deletable "$s" && srcs+=("$s")
    done <<< "$(printf '%s\n' "$stored" | tr ',' '\n')"
    while read -r port label; do
        [[ -n "$port" ]] || continue
        ports+=("$port")
    done < <(fw_p2p_ports)
    for port in ${ports[@]+"${ports[@]}"}; do
        if fw_try "ufw allow ${port}/udp" ufw allow "${port}/udp"; then
            opened+=("$port")
        else
            FW_P2P_OPEN_FAILED="${FW_P2P_OPEN_FAILED:+${FW_P2P_OPEN_FAILED} }${port}"
            rc=1
        fi
    done
    for port in ${opened[@]+"${opened[@]}"}; do
        for s in ${srcs[@]+"${srcs[@]}"}; do
            if ! ufw delete allow from "$s" to any port "$port" proto udp > /dev/null 2>&1; then
                FW_P2P_OPEN_LEFT="${FW_P2P_OPEN_LEFT}ufw delete allow from ${s} to any port ${port} proto udp"$'\n'
                rc=1
            fi
        done
    done
    return "$rc"
}

# fw_p2p_set_aside -- record that the kill switch opened P2P: when
# P2P_ALLOW_FROM in .node-meta holds a list, write P2P_PER_SOURCE=off, so the
# runs after this one (--enable, --reset, "Manage node ports", the status) keep
# the P2P ports open to every source (fw_sources) while the list still feeds the
# committee allowlist, until --enable --p2p-from or --p2p-anywhere removes the
# key (fw_persist_sources). The run itself applies no P2P source list from here
# on (FW_P2P_SRCS empty). rc 0 written or nothing to write; 1 the write failed.
fw_p2p_set_aside() {
    local stored per
    FW_P2P_SRCS=()
    FW_P2P_LOADED=true
    stored="$(addon_meta_get P2P_ALLOW_FROM 2>/dev/null)" || stored="unreadable"
    [[ -n "$stored" ]] || return 0
    per="$(addon_meta_get P2P_PER_SOURCE on 2>/dev/null)" || per=""
    [[ "$per" == "off" ]] && return 0
    meta_set P2P_PER_SOURCE off
}

# fw_port_ok VALUE -- 0 when VALUE is a decimal port 1-65535 without leading zeros.
fw_port_ok() {
    [[ "${1:-}" =~ ^[1-9][0-9]{0,4}$ ]] && (( ${1} <= 65535 ))
}

# fw_src_list SPEC -- print the sources in SPEC one per line. SPEC is a comma list
# of addresses or CIDRs, or the path of a readable file holding them (one or more
# per line, comma separated; # starts a comment). Every entry must pass
# validate_health_src, which refuses the unspecified address, masks shorter than
# /8 and IPv4 octets with leading zeros, so ufw never meets a source it rejects
# halfway through the rules. rc 1 (message on stderr) on the first bad entry or
# an empty list.
fw_src_list() {
    local spec="${1:-}" raw s n=0
    if [[ -f "$spec" ]]; then
        raw="$(sed -e 's/#.*//' "$spec" | tr ',' '\n')" || return 1
    else
        raw="$(printf '%s\n' "$spec" | tr ',' '\n')"
    fi
    while IFS= read -r s; do
        s="${s//[[:space:]]/}"
        [[ -n "$s" ]] || continue
        if ! validate_health_src "$s"; then
            print_error "Not an address or a CIDR of /8 or narrower (no leading zeros): '${s}'" >&2
            return 1
        fi
        printf '%s\n' "$s"
        n=$((n + 1))
    done <<< "$raw"
    if [[ "$n" -eq 0 ]]; then
        print_error "The source list is empty." >&2
        return 1
    fi
    return 0
}

# fw_sources ssh|p2p|gw -- the effective source list, one per line: the
# --ssh-from / --p2p-from / --gateway-from value of this run, else SSH_ALLOW_FROM /
# P2P_ALLOW_FROM / GATEWAY_ALLOW_FROM in .node-meta, else nothing (anywhere for
# ssh and p2p, no gateway source for gw). --ssh-anywhere / --p2p-anywhere /
# --gateway-from none print nothing, and so does gw on a host with no node. So
# does p2p when the kill switch set the stored list aside (P2P_PER_SOURCE=off in
# .node-meta, fw_p2p_set_aside): the P2P ports stay open to every source, and
# P2P_ALLOW_FROM only feeds the committee allowlist, until a --p2p-from list is
# given again. On a host with a worker gateway and no node (FW_GW_ONLY) the
# stored SSH list is SSH_ALLOW_FROM in gateway.meta. rc 1 on an invalid entry or
# a key set more than once (message on stderr).
fw_sources() {
    local kind="$1" given anywhere key flag stored per rc=0 where=".node-meta"
    case "$kind" in
        ssh) given="$FW_SSH_FROM"; anywhere="$FW_SSH_ANYWHERE"; key="SSH_ALLOW_FROM"; flag="--ssh-from" ;;
        p2p) given="$FW_P2P_FROM"; anywhere="$FW_P2P_ANYWHERE"; key="P2P_ALLOW_FROM"; flag="--p2p-from" ;;
        *)   given="$FW_GW_FROM"; anywhere="$FW_GW_NONE"; key="GATEWAY_ALLOW_FROM"; flag="--gateway-from" ;;
    esac
    [[ "$anywhere" == "true" ]] && return 0
    if [[ -n "$given" ]]; then
        fw_src_list "$given"
        return
    fi
    if [[ "$kind" == "gw" ]]; then
        # rc 1: no node here, so no list; rc 2: the key is set more than once.
        stored="$(tn_gateway_from_list 2>/dev/null)" || rc=$?
        [[ "$rc" -eq 1 ]] && return 0
        if [[ "$rc" -ne 0 ]]; then
            print_error "${key} is set more than once in .node-meta; remove the extra lines or pass ${flag} again." >&2
            return 1
        fi
    elif [[ "$kind" == "ssh" && "$FW_GW_ONLY" == "true" ]]; then
        # No node here, only a worker gateway: its gateway.meta keeps the SSH list.
        where="the worker gateway's gateway.meta"
        stored="$(tn_gateway_meta_get "$key")" || return 1
    else
        if [[ "$kind" == "p2p" ]]; then
            per="$(addon_meta_get P2P_PER_SOURCE on)" || return 1
            [[ "$per" == "off" ]] && return 0
        fi
        stored="$(addon_meta_get "$key")" || return 1
    fi
    [[ -n "$stored" ]] || return 0
    if ! fw_src_list "$stored"; then
        print_error "${key} in ${where} holds an invalid entry; pass ${flag} again." >&2
        return 1
    fi
}

# fw_src_deletable SRC -- 0 when SRC is an address or CIDR ufw accepts as a source
# (no leading-zero octet, mask 1-32 or 1-128), so a delete of its rule can run.
fw_src_deletable() {
    local s="$1" ip mask max
    ip="${s%%/*}"
    if validate_ipv4 "$ip"; then
        [[ ".${ip}" == *.0[0-9]* ]] && return 1
        max=32
    elif validate_ipv6 "$ip"; then
        max=128
    else
        return 1
    fi
    [[ "$s" == */* ]] || return 0
    mask="${s#*/}"
    [[ "$mask" =~ ^[1-9][0-9]{0,2}$ ]] && (( mask <= max ))
}

# fw_src_canon SRC -- print SRC in the form ufw stores a rule source in, so two
# spellings of one source compare equal. ufw 0.36 (Ubuntu 24.04) adds, shows and
# deletes a source in that form: an IPv4 host without /32, an IPv4 CIDR by its
# network address (10.0.0.5/24 is 10.0.0.0/24), an IPv6 host without /128 and
# every IPv6 address compressed in lower case; the host bits of an IPv6 CIDR stay
# (ufw keeps them). A delete spelled either way removes the same rule. The IPv6
# form printed here is the expanded one (eight groups, no leading zeros): a key
# to compare, not ufw's text. Anything else prints as given. rc 0.
fw_src_canon() {
    local s="${1:-}" ip mask="" o1 o2 o3 o4 v head tail g out="" i k
    local -a hs=() ts=()
    ip="${s%%/*}"
    [[ "$s" == */* ]] && mask="${s#*/}"
    if [[ -n "$mask" && ! "$mask" =~ ^[0-9]{1,3}$ ]]; then
        printf '%s\n' "$s"
    elif validate_ipv4 "$ip" && (( 10#${mask:-32} <= 32 )); then
        IFS=. read -r o1 o2 o3 o4 <<< "$ip"
        v=$(( (10#$o1 << 24) | (10#$o2 << 16) | (10#$o3 << 8) | 10#$o4 ))
        mask=$(( 10#${mask:-32} ))
        v=$(( v & ((0xFFFFFFFF << (32 - mask)) & 0xFFFFFFFF) ))
        out="$(( (v >> 24) & 255 )).$(( (v >> 16) & 255 )).$(( (v >> 8) & 255 )).$(( v & 255 ))"
        [[ "$mask" -eq 32 ]] || out="${out}/${mask}"
        printf '%s\n' "$out"
    elif [[ "$ip" != *.* ]] && validate_ipv6 "$ip" && (( 10#${mask:-128} <= 128 )); then
        head="$ip" tail=""
        if [[ "$ip" == *::* ]]; then head="${ip%%::*}"; tail="${ip#*::}"; fi
        [[ -z "$head" ]] || IFS=: read -r -a hs <<< "$head"
        [[ -z "$tail" ]] || IFS=: read -r -a ts <<< "$tail"
        k=$(( 8 - ${#hs[@]} - ${#ts[@]} ))
        for g in ${hs[@]+"${hs[@]}"}; do out="${out}:$(printf '%x' "$(( 16#$g ))")"; done
        for (( i = 0; i < k; i++ )); do out="${out}:0"; done
        for g in ${ts[@]+"${ts[@]}"}; do out="${out}:$(printf '%x' "$(( 16#$g ))")"; done
        out="${out#:}"
        mask=$(( 10#${mask:-128} ))
        [[ "$mask" -eq 128 ]] || out="${out}/${mask}"
        printf '%s\n' "$out"
    else
        printf '%s\n' "$s"
    fi
}

# fw_src_in SRC ITEM... -- 0 when SRC is one of the ITEMs as ufw compares rule
# sources (fw_src_canon on both sides), so a stale-source delete never removes a
# rule a kept source still needs.
fw_src_in() {
    local c n
    c="$(fw_src_canon "${1:-}")"
    shift
    for n in "$@"; do
        [[ "$(fw_src_canon "$n")" == "$c" ]] && return 0
    done
    return 1
}

# fw_stale_sources ssh|p2p|gw -- print, one per line, the sources of the stored
# list (SSH_ALLOW_FROM / P2P_ALLOW_FROM / GATEWAY_ALLOW_FROM) that this run's
# --ssh-from / --p2p-from / --gateway-from list, or --ssh-anywhere /
# --p2p-anywhere / --gateway-from none, replaces and does not keep. Nothing when
# no new list is given or nothing is stored; a stored key set more than once is
# warned about and gives nothing. Run after FW_SSH_SRCS / FW_P2P_SRCS /
# FW_GW_SRCS are filled.
fw_stale_sources() {
    local kind="$1" given anywhere key stored s rc=0 where=".node-meta"
    local -a now=()
    case "$kind" in
        ssh)
            given="$FW_SSH_FROM"; anywhere="$FW_SSH_ANYWHERE"; key="SSH_ALLOW_FROM"
            now=(${FW_SSH_SRCS[@]+"${FW_SSH_SRCS[@]}"}) ;;
        p2p)
            given="$FW_P2P_FROM"; anywhere="$FW_P2P_ANYWHERE"; key="P2P_ALLOW_FROM"
            now=(${FW_P2P_SRCS[@]+"${FW_P2P_SRCS[@]}"}) ;;
        *)
            given="$FW_GW_FROM"; anywhere="$FW_GW_NONE"; key="GATEWAY_ALLOW_FROM"
            now=(${FW_GW_SRCS[@]+"${FW_GW_SRCS[@]}"}) ;;
    esac
    [[ -n "$given" || "$anywhere" == "true" ]] || return 0
    if [[ "$kind" == "gw" ]]; then
        stored="$(tn_gateway_from_list 2>/dev/null)" || rc=$?
        [[ "$rc" -eq 1 ]] && return 0
    elif [[ "$kind" == "ssh" && "$FW_GW_ONLY" == "true" ]]; then
        where="the worker gateway's gateway.meta"
        stored="$(tn_gateway_meta_get "$key" 2>/dev/null)" || rc=2
    elif ! stored="$(addon_meta_get "$key" 2>/dev/null)"; then
        rc=2
    fi
    if [[ "$rc" -ne 0 ]]; then
        print_warn "${key} is set more than once in ${where}, so the rules of the sources it held stay; check them with: sudo ufw status numbered" >&2
        return 0
    fi
    while IFS= read -r s; do
        s="${s//[[:space:]]/}"
        [[ -n "$s" ]] || continue
        fw_src_deletable "$s" || continue
        # The same source under another spelling (10.0.0.7 and 10.0.0.7/32) is
        # kept: ufw would delete the rule the new list just confirmed.
        fw_src_in "$s" ${now[@]+"${now[@]}"} || printf '%s\n' "$s"
    done <<< "$(printf '%s\n' "$stored" | tr ',' '\n')"
    return 0
}

# fw_load_p2p_srcs -- fill FW_P2P_SRCS from fw_sources p2p once per run.
fw_load_p2p_srcs() {
    local list s
    [[ "$FW_P2P_LOADED" == "true" ]] && return 0
    list="$(fw_sources p2p)" || return 1
    FW_P2P_SRCS=()
    while IFS= read -r s; do
        [[ -n "$s" ]] && FW_P2P_SRCS+=("$s")
    done <<< "$list"
    FW_P2P_LOADED=true
}

# fw_gw_rpc_port -- print the node RPC port a worker gateway reaches: the port of
# tn_local_rpc_url (RPC_PORT in .node-meta, else the RPC_PORT variable, else
# 8545). rc 1 when RPC_PORT is set more than once or the value is not a port.
fw_gw_rpc_port() {
    local url port
    url="$(tn_local_rpc_url 2>/dev/null)" || return 1
    port="${url##*:}"
    port="${port%%/*}"
    fw_port_ok "$port" || return 1
    printf '%s\n' "$port"
}

# fw_gw_rule_present SRC PORT -- 0 when ufw is active and lists `allow from SRC to
# any port PORT proto tcp`, matched as tn_gateway_from_rules_ok matches it (a host
# shown without /32, a CIDR shown by its network address), so the status screen
# and the expected rules agree with edit-config.sh's gateway_upstream check.
fw_gw_rule_present() {
    [[ -n "${1:-}" ]] || return 1
    tn_gateway_from_rules_ok "$1" "$2" "$2"
}

# fw_health_keeps SRC -- 0 when the health-port block (apply_kuma_rule,
# apply_lb_hc_rule) keeps a rule from SRC on this network: on testnet and devnet
# the monitor (TN_KUMA_SRC), KUMA_EXTRA_SRC and TN_LB_HC_RANGES. A worker gateway
# source that is also one of those keeps its health-port rule when it leaves
# GATEWAY_ALLOW_FROM. Compared as ufw compares sources (fw_src_in), so
# a monitor address written with /32 and a gateway source written without it
# are the same source.
fw_health_keeps() {
    local src="$1" k list
    is_testnet_like && [[ "$FW_GW_ONLY" != "true" ]] || return 1
    list="${TN_KUMA_SRC} $(kuma_extra_list 2>/dev/null || true) ${TN_LB_HC_RANGES:-}"
    for k in ${list//,/ }; do
        k="${k//[[:space:]]/}"
        [[ -n "$k" ]] || continue
        fw_src_in "$src" "$k" && return 0
    done
    return 1
}

# fw_count_ok VALUE -- 0 when VALUE is a whole number 1-100000 without leading
# zeros. The kernel refuses a limit whose burst is too large for its rate (one
# minute in nanoseconds over the rate, times the burst, must fit 64 bits); this
# range always fits.
fw_count_ok() {
    [[ "${1:-}" =~ ^[1-9][0-9]{0,5}$ ]] && (( ${1} <= 100000 ))
}

# fw_p2p_limit_load -- set FW_P2P_RATE and FW_P2P_BURST from TN_P2P_NEW_FLOW_RATE
# and TN_P2P_NEW_FLOW_BURST, or from the defaults (20 and 40) when they are unset
# or empty. rc 1 with an error (fw_error) when a value is not a whole number from
# 1 to 100000.
fw_p2p_limit_load() {
    local rate burst
    rate="${TN_P2P_NEW_FLOW_RATE:-$FW_P2P_RATE_DEFAULT}"
    burst="${TN_P2P_NEW_FLOW_BURST:-$FW_P2P_BURST_DEFAULT}"
    if ! fw_count_ok "$rate"; then
        fw_error "TN_P2P_NEW_FLOW_RATE is '${rate}', not a whole number from 1 to 100000 (packets of new, not yet answered P2P flows per minute from one IPv4 address or IPv6 /64); nothing was changed."
        return 1
    fi
    if ! fw_count_ok "$burst"; then
        fw_error "TN_P2P_NEW_FLOW_BURST is '${burst}', not a whole number from 1 to 100000 (packets of new, not yet answered P2P flows one source may send before the per-minute rate applies); nothing was changed."
        return 1
    fi
    FW_P2P_RATE="$rate"
    FW_P2P_BURST="$burst"
    return 0
}

# fw_p2p_limit_text RATE BURST -- print the nft program that replaces table inet
# tn_p2p in one transaction (nft -f applies a file as one batch: all of it or none
# of it). Its first line adds the table, a no-op when it exists, so the delete
# after it cannot fail; then the table comes back whole: one dynamic set per
# address family, keyed by the source address for IPv4 and by the source's /64
# for IPv6 (one host commonly holds a whole /64, so each of its addresses is the
# same entry), whose entries expire once a source has opened no new flow for the
# time an empty burst takes to refill (at least a minute, at most a day), and one
# input chain at priority -10, ahead of ufw's chains at 0. Its two rules match
# only packets of new UDP flows (ct state new) to the ports of fw_p2p_ports, and
# drop those of a source above RATE per minute once its burst of BURST is spent. Packets of established flows never
# match, and the chain accepts nothing itself: every packet it does not drop goes
# on to ufw's rules, which still decide what is let in.
fw_p2p_limit_text() {
    local rate="$1" burst="$2" port label dports="" t
    while read -r port label; do
        [[ -n "$port" ]] || continue
        dports="${dports:+${dports}, }${port}"
    done < <(fw_p2p_ports)
    t=$(( (burst * 60 + rate - 1) / rate ))
    if (( t < 60 )); then
        t=60
    elif (( t > 86400 )); then
        t=86400
    fi
    cat <<NFT
# firewall-setup.sh: the per-source limit on new P2P flows, replaced whole on each run.
table inet tn_p2p
delete table inet tn_p2p
table inet tn_p2p {
    set tn_p2p_src4 {
        type ipv4_addr
        size 65535
        flags dynamic,timeout
        timeout ${t}s
    }
    set tn_p2p_src6 {
        type ipv6_addr
        size 65535
        flags dynamic,timeout
        timeout ${t}s
    }
    chain input {
        type filter hook input priority -10; policy accept;
        ct state new udp dport { ${dports} } update @tn_p2p_src4 { ip saddr limit rate over ${rate}/minute burst ${burst} packets } drop
        ct state new udp dport { ${dports} } update @tn_p2p_src6 { ip6 saddr & ffff:ffff:ffff:ffff:: limit rate over ${rate}/minute burst ${burst} packets } drop
    }
}
NFT
}

# fw_p2p_limit_unit_text NFT -- the unit that loads FW_P2P_LIMIT_FILE at boot with
# the nft binary NFT (an absolute path): a oneshot after ufw that stays active, so
# stopping it deletes the table again (a missing table is not an error there).
fw_p2p_limit_unit_text() {
    cat <<UNIT
# Written by firewall-setup.sh: loads the per-source limit on new P2P flows
# (nftables table inet tn_p2p) at boot. firewall-setup.sh rewrites
# /etc/telcoin/p2p-limit.nft with the table and removes both files when the
# limit is not wanted.
[Unit]
Description=Telcoin Network per-source limit on new P2P flows (nftables table inet tn_p2p)
After=ufw.service network-pre.target
ConditionPathExists=/etc/telcoin/p2p-limit.nft

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=${1} -f /etc/telcoin/p2p-limit.nft
ExecStop=-${1} delete table inet tn_p2p

[Install]
WantedBy=multi-user.target
UNIT
}

# fw_p2p_limit_persist PROGRAM -- make the table come back at boot: PROGRAM (the
# text just loaded) to FW_P2P_LIMIT_FILE (root 0640) and the unit to
# FW_P2P_LIMIT_UNIT (root 0644), both through tn_write_root_file, with the nft
# that `command -v` finds now; then daemon-reload and enable the unit (not start:
# the table is loaded already). rc 1 with a warning when a step fails; the table
# loaded now is not affected.
fw_p2p_limit_persist() {
    local prog="$1" nft_bin why=""
    nft_bin="$(command -v nft 2>/dev/null)" || nft_bin=""
    if [[ "$nft_bin" != /* ]]; then
        why="nft is not at an absolute path (${nft_bin:-not found})"
    elif ! tn_write_root_file "$FW_P2P_LIMIT_FILE" 0640 <<< "$prog"; then
        why="${FW_P2P_LIMIT_FILE#"${TN_ROOT_PREFIX:-}"} could not be written"
    elif ! tn_write_root_file "$FW_P2P_LIMIT_UNIT" 0644 <<< "$(fw_p2p_limit_unit_text "$nft_bin")"; then
        why="${FW_P2P_LIMIT_UNIT#"${TN_ROOT_PREFIX:-}"} could not be written"
    elif ! systemctl daemon-reload >/dev/null 2>&1 || ! systemctl enable "$FW_P2P_LIMIT_SVC" >/dev/null 2>&1; then
        why="systemctl could not enable ${FW_P2P_LIMIT_SVC}"
    fi
    if [[ -n "$why" ]]; then
        print_warn "The P2P new-flow limit is loaded now but will not come back after a reboot: ${why}. Fix that and run --enable again."
        return 1
    fi
    print_info "${FW_P2P_LIMIT_SVC} loads it again at boot (from ${FW_P2P_LIMIT_FILE#"${TN_ROOT_PREFIX:-}"})."
    return 0
}

# fw_p2p_limit_unpersist -- the limit is not wanted: disable and stop
# FW_P2P_LIMIT_SVC (stopping it deletes the table) and remove the unit and
# FW_P2P_LIMIT_FILE. Nothing to do when neither file is there. Never fails.
fw_p2p_limit_unpersist() {
    local f
    if [[ -e "$FW_P2P_LIMIT_UNIT" || -L "$FW_P2P_LIMIT_UNIT" ]]; then
        FW_LIMIT_CHANGED=true
        systemctl disable --now "$FW_P2P_LIMIT_SVC" >/dev/null 2>&1 || true
        rm -f -- "$FW_P2P_LIMIT_UNIT"
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    f="$FW_P2P_LIMIT_FILE"
    if [[ -e "$f" || -L "$f" ]]; then
        FW_LIMIT_CHANGED=true
        rm -f -- "$f"
    fi
    return 0
}

# fw_p2p_limit_current PROGRAM -- rc 0 when nothing needs writing for PROGRAM: the
# loaded table has its rate, burst and ports (fw_p2p_limit_live), FW_P2P_LIMIT_FILE
# holds PROGRAM exactly, the unit file is what fw_p2p_limit_unit_text gives for
# the nft found now, and systemd reports the unit enabled. rc 1 otherwise.
fw_p2p_limit_current() {
    local prog="$1" want nft_bin
    want="$(fw_p2p_limit_params <<< "$prog")" || want=""
    [[ -n "$want" ]] || return 1
    [[ "$(fw_p2p_limit_live)" == "on ${want}" ]] || return 1
    [[ -f "$FW_P2P_LIMIT_FILE" && "$(cat -- "$FW_P2P_LIMIT_FILE" 2>/dev/null)" == "$prog" ]] || return 1
    nft_bin="$(command -v nft 2>/dev/null)" || return 1
    [[ -f "$FW_P2P_LIMIT_UNIT" && "$(cat -- "$FW_P2P_LIMIT_UNIT" 2>/dev/null)" == "$(fw_p2p_limit_unit_text "$nft_bin")" ]] || return 1
    systemctl is-enabled "$FW_P2P_LIMIT_SVC" >/dev/null 2>&1
}

# fw_p2p_limit_sync NODES [always] -- bring table inet tn_p2p in line with this run, once the
# ufw rules are complete: written (fw_p2p_limit_text, one `nft -f -` transaction)
# and kept for boot (fw_p2p_limit_persist) when a node is installed, no P2P
# source list is set and P2P committee mode is off (FW_COMMITTEE_ACTIVE), else
# deleted when it is there and its boot unit and file removed
# (fw_p2p_limit_unpersist; a source list replaces the limit, and so does the
# committee allowlist, whose accept at an earlier priority does not keep a
# packet from the limit chain; without a node there are no P2P ports). Without
# nft it warns when the limit is wanted and removes the boot unit, which could
# not run. A write or delete that nft refuses
# is a warning, and the table and its boot files stay as they were. When the
# table and its boot copy are already what this run would write
# (fw_p2p_limit_current), nothing is rewritten and it says so, unless the second
# argument is "always" (--reset). FW_LIMIT_CHANGED says whether anything changed.
# Always rc 0: the ufw rules are in place whatever happens here.
fw_p2p_limit_sync() {
    local nodes="$1" mode="${2:-}" prog err first rc
    FW_LIMIT_CHANGED=false
    if [[ "$nodes" != "none" && ${#FW_P2P_SRCS[@]} -eq 0 ]] && [[ $FW_COMMITTEE_ACTIVE != true ]]; then
        if ! command -v nft >/dev/null 2>&1; then
            print_warn "nftables (nft) is not installed, so the P2P new-flow limit is not applied; P2P stays open to every source"
            FW_LIMIT_INFLIGHT="delete"
            fw_p2p_limit_unpersist
            FW_LIMIT_INFLIGHT=""
            return 0
        fi
        prog="$(fw_p2p_limit_text "$FW_P2P_RATE" "$FW_P2P_BURST")"
        # Everything already as wanted: leave the table alone (rewriting it would
        # empty its sets, so every source's count and spent burst would start
        # over) and the boot copy too. MODE always (--reset) rewrites anyway.
        if [[ "$mode" != "always" ]] && fw_p2p_limit_current "$prog"; then
            print_info "P2P new-flow limit unchanged: UDP $(fw_p2p_port_text) already accept at most ${FW_P2P_RATE} packets of new, not yet answered flows per minute from one IPv4 address or IPv6 /64 after a burst of ${FW_P2P_BURST}, and its boot copy is current."
            return 0
        fi
        # From here until the boot copy is written, a stop is finished or reported
        # by fw_on_exit, so the table and its boot copy never silently disagree.
        FW_LIMIT_PROG="$prog"
        FW_LIMIT_INFLIGHT="write"
        rc=0
        err="$(nft -f - 2>&1 <<< "$prog")" || rc=$?
        if [[ "$rc" -ne 0 ]]; then
            FW_LIMIT_INFLIGHT=""
            first=""
            IFS= read -r first <<< "$err" || true
            print_warn "nft did not load the P2P new-flow limit (exit ${rc}: ${first}); table inet tn_p2p stays as it was. The ufw rules are applied."
            return 0
        fi
        FW_LIMIT_CHANGED=true
        print_info "P2P new-flow limit: UDP $(fw_p2p_port_text) accept at most ${FW_P2P_RATE} packets of new, not yet answered flows per minute from one IPv4 address or IPv6 /64 after a burst of ${FW_P2P_BURST} (nftables table inet tn_p2p)."
        fw_p2p_limit_persist "$prog" || true
        FW_LIMIT_INFLIGHT=""
        FW_LIMIT_PROG=""
        return 0
    fi
    FW_LIMIT_INFLIGHT="delete"
    fw_p2p_limit_drop
    FW_LIMIT_INFLIGHT=""
    return 0
}

# fw_p2p_limit_drop -- the limit is not wanted: its boot copy goes
# (fw_p2p_limit_unpersist), then the table when nft lists it. A delete nft refuses
# is a warning. Always rc 0; running it again changes nothing more.
fw_p2p_limit_drop() {
    local err first rc tables
    fw_p2p_limit_unpersist
    command -v nft >/dev/null 2>&1 || return 0
    tables="$(nft list tables 2>/dev/null)" || return 0
    grep -qx 'table inet tn_p2p' <<< "$tables" || return 0
    rc=0
    FW_LIMIT_CHANGED=true
    err="$(printf 'table inet tn_p2p\ndelete table inet tn_p2p\n' | nft -f - 2>&1)" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        first=""
        IFS= read -r first <<< "$err" || true
        print_warn "The P2P new-flow limit (nftables table inet tn_p2p) could not be removed (exit ${rc}: ${first}); remove it with: sudo nft delete table inet tn_p2p"
    fi
    return 0
}

# fw_p2p_limit_on_exit RC -- the run is ending (exit RC) while fw_p2p_limit_sync
# was changing the table and its boot copy. A delete is finished (its boot copy
# may be gone already). After a write, the boot copy is written when the table
# nft lists now is the one this run loaded (same rate, burst and ports), and both
# are left as they were when it is not (nft did not get to load it). Reported
# with fw_error either way.
fw_p2p_limit_on_exit() {
    local rc="$1" what="$FW_LIMIT_INFLIGHT" live want
    FW_LIMIT_INFLIGHT=""
    if [[ "$what" == "delete" ]]; then
        fw_p2p_limit_drop
        fw_error "Stopped (exit ${rc}) while the P2P new-flow limit was being removed; the removal was finished."
        return 0
    fi
    live="$(nft list table inet tn_p2p 2>/dev/null | fw_p2p_limit_params)" || live=""
    want="$(fw_p2p_limit_params <<< "$FW_LIMIT_PROG")" || want=""
    if [[ -n "$want" && "$live" == "$want" ]]; then
        if fw_p2p_limit_persist "$FW_LIMIT_PROG" >/dev/null 2>&1; then
            fw_error "Stopped (exit ${rc}) after the P2P new-flow limit was loaded; its boot copy was written too."
        else
            fw_error "Stopped (exit ${rc}) after the P2P new-flow limit was loaded, and its boot copy could not be written, so a reboot would not load it; run --enable again."
        fi
    else
        fw_error "Stopped (exit ${rc}) before the P2P new-flow limit was loaded; the previous limit and its boot copy stay as they were."
    fi
    FW_LIMIT_PROG=""
    return 0
}

# fw_p2p_limit_params -- read an nft program or listing of table inet tn_p2p on
# stdin and print "RATE BURST PORTS" of its tn_p2p_src4 rule, PORTS the P2P ports
# in ascending order joined with commas (nft lists one port without braces and
# sorts a set). Nothing when there is no such rule.
fw_p2p_limit_params() {
    awk 'match($0, /udp dport (\{ [0-9, ]+ \}|[0-9]+) update @tn_p2p_src4 \{ ip saddr limit rate over [0-9]+\/minute burst [0-9]+ packets/) {
             s = substr($0, RSTART, RLENGTH)
             p = s; sub(/^udp dport /, "", p); sub(/ update .*/, "", p); gsub(/[{} ]/, "", p)
             n = split(p, a, ",")
             for (i = 2; i <= n; i++) {
                 v = a[i]; j = i - 1
                 while (j >= 1 && a[j] + 0 > v + 0) { a[j + 1] = a[j]; j-- }
                 a[j + 1] = v
             }
             ports = a[1]
             for (i = 2; i <= n; i++) ports = ports "," a[i]
             r = s; sub(/.*limit rate over /, "", r); split(r, b, /[\/ ]/)
             print b[1], b[4], ports
             exit
         }'
}

# fw_p2p_limit_boot LIVE -- whether the limit comes back at boot as it is now,
# given LIVE (fw_p2p_limit_live): "yes" when FW_P2P_LIMIT_FILE is there, systemd
# reports FW_P2P_LIMIT_SVC enabled and, while the table is loaded, the file holds
# its rate, burst and ports; else "no REASON" with REASON boot-file-missing,
# unit-not-enabled or boot-copy-differs.
fw_p2p_limit_boot() {
    local live="${1:-}" have
    if [[ ! -f "$FW_P2P_LIMIT_FILE" ]]; then
        echo "no boot-file-missing"
        return 0
    fi
    if ! systemctl is-enabled "$FW_P2P_LIMIT_SVC" >/dev/null 2>&1; then
        echo "no unit-not-enabled"
        return 0
    fi
    if [[ "$live" == "on "* ]]; then
        have="$(fw_p2p_limit_params < "$FW_P2P_LIMIT_FILE")" || have=""
        if [[ "$have" != "${live#on }" ]]; then
            echo "no boot-copy-differs"
            return 0
        fi
    fi
    echo yes
    return 0
}

# fw_p2p_limit_live -- the state of the loaded limit: "on RATE BURST PORTS" when
# table inet tn_p2p holds it (fw_p2p_limit_params of what nft lists), else "off
# REASON": committee (P2P committee mode is on, P2P_COMMITTEE in .node-meta, and
# its allowlist replaces the limit), p2p-list (a P2P source list is set, which
# replaces the limit), nft-missing (nftables is not installed), not-applied (no
# table: no enable has written it, or a reboot dropped it), unreadable (nft
# cannot list the tables, the stored source list or P2P_COMMITTEE cannot be
# read, or the table holds no tn_p2p_src4 limit rule).
fw_p2p_limit_live() {
    local tables text vals mode listed=false lerr=false committee=false
    if fw_load_p2p_srcs 2>/dev/null; then
        if [[ ${#FW_P2P_SRCS[@]} -gt 0 ]]; then
            listed=true
        fi
    else
        lerr=true
    fi
    if ! mode="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)"; then
        lerr=true
    elif [[ "$mode" == "on" ]]; then
        committee=true
    fi
    if ! command -v nft >/dev/null 2>&1; then
        if [[ "$committee" == "true" ]]; then
            echo "off committee"
        elif [[ "$listed" == "true" ]]; then
            echo "off p2p-list"
        else
            echo "off nft-missing"
        fi
        return 0
    fi
    if ! tables="$(nft list tables 2>/dev/null)"; then
        echo "off unreadable"
        return 0
    fi
    if ! grep -qx 'table inet tn_p2p' <<< "$tables"; then
        if [[ "$committee" == "true" ]]; then
            echo "off committee"
        elif [[ "$listed" == "true" ]]; then
            echo "off p2p-list"
        elif [[ "$lerr" == "true" ]]; then
            echo "off unreadable"
        else
            echo "off not-applied"
        fi
        return 0
    fi
    text="$(nft list table inet tn_p2p 2>/dev/null)" || text=""
    vals="$(fw_p2p_limit_params <<< "$text")" || vals=""
    if [[ -n "$vals" ]]; then
        echo "on ${vals}"
    else
        echo "off unreadable"
    fi
    return 0
}

# fw_p2p_limit_report -- the status screen's lines for the P2P new-flow limit.
fw_p2p_limit_report() {
    local live boot what a b boot_ok why
    live="$(fw_p2p_limit_live)"
    boot="$(fw_p2p_limit_boot "$live")"
    read -r what a b _ <<< "$live"
    read -r boot_ok why <<< "$boot"
    case "${what} ${a}" in
        "on "*)
            print_ok "New-flow limit: at most ${a} packets of new, not yet answered P2P flows per minute from one IPv4 address or IPv6 /64 after a burst of ${b} (nftables table inet tn_p2p)"
            case "${boot_ok} ${why}" in
                "yes ")
                    print_ok "New-flow limit at boot: loaded by ${FW_P2P_LIMIT_SVC} (enabled)" ;;
                "no boot-copy-differs")
                    print_warn "New-flow limit at boot: ${FW_P2P_LIMIT_FILE#"${TN_ROOT_PREFIX:-}"} holds another rate, burst or port set than the loaded table, so a reboot would load that one; run Enable recommended defaults (or --enable) again" ;;
                "no boot-file-missing")
                    print_warn "New-flow limit at boot: not restored after a reboot (${FW_P2P_LIMIT_FILE#"${TN_ROOT_PREFIX:-}"} is missing); run Enable recommended defaults (or --enable) again" ;;
                *)
                    print_warn "New-flow limit at boot: not restored after a reboot (${FW_P2P_LIMIT_SVC} is not enabled); run Enable recommended defaults (or --enable) again" ;;
            esac ;;
        "off committee")
            print_info "New-flow limit: not used; P2P committee mode is on, and its allowlist (nftables table inet tn_p2p_allow) decides which sources reach the P2P ports" ;;
        "off p2p-list")
            print_info "New-flow limit: not used; the P2P ports take only the P2P source list (P2P_ALLOW_FROM)" ;;
        "off nft-missing")
            print_warn "New-flow limit: not applied; nftables (nft) is not installed, so P2P stays open to every source" ;;
        "off not-applied")
            print_warn "New-flow limit: not applied; run Enable recommended defaults (or --enable) to add it" ;;
        *)
            print_warn "New-flow limit: unknown; nft cannot list table inet tn_p2p, or P2P_ALLOW_FROM or P2P_COMMITTEE in .node-meta cannot be read" ;;
    esac
    if [[ "$what" == "off" && "$boot_ok" == "yes" ]]; then
        print_warn "New-flow limit at boot: ${FW_P2P_LIMIT_SVC} is enabled but the table is not loaded; check: systemctl status ${FW_P2P_LIMIT_SVC}"
    fi
}

# fw_allow_src_dropped ENTRY -- rc 0 when ENTRY, an entry fw_src_list passed, is a
# host that tn-p2p-allow-sync refuses in P2P_ALLOW_FROM as never a peer's source:
# an address, or a full-length prefix (/32, /128), that is unspecified, multicast
# (224.0.0.0/4, ff00::/8) or link-local (169.254.0.0/16, fe80::/10). An
# IPv4-mapped address written in hex (::ffff:a9fe:101) is judged as the IPv4
# address it maps to, as the tool judges it. A network is never refused here,
# whatever its range, because the tool takes it.
fw_allow_src_dropped() {
    local e="${1:-}" ip mask hi lo
    ip="${e%%/*}"
    if [[ "$e" == */* ]]; then
        mask="${e#*/}"
        if validate_ipv4 "$ip"; then
            [[ "$mask" == "32" ]] || return 1
        else
            [[ "$mask" == "128" ]] || return 1
        fi
    fi
    ip="$(tr 'A-F' 'a-f' <<< "$ip")"
    if [[ "$ip" =~ ^[0:]*:ffff:([0-9a-f]{1,4}):([0-9a-f]{1,4})$ ]]; then
        hi=$((16#${BASH_REMATCH[1]}))
        lo=$((16#${BASH_REMATCH[2]}))
        ip="$((hi >> 8)).$((hi & 255)).$((lo >> 8)).$((lo & 255))"
    fi
    if validate_ipv4 "$ip"; then
        [[ "$ip" == "0.0.0.0" || "$ip" == 169.254.* || "$ip" =~ ^(22[4-9]|23[0-9])\. ]]
        return
    fi
    # a first group of four digits: ff02:: is multicast, ff:: (00ff) is not
    [[ "$ip" =~ ^[0:]+$ || "$ip" =~ ^ff[0-9a-f]{2}: || "$ip" =~ ^fe[89ab][0-9a-f]: ]]
}

# fw_allow_write_config -- write FW_ALLOW_DIR/config, the one input file of
# tn-p2p-allow-sync, root 0600 (tn_write_root_file), from what the node runs with
# now, in the tool's KEY=VALUE grammar (no quotes, no spaces, every key once):
# CONFIG_VERSION (TN_P2P_ALLOW_CONFIG_VERSION), RPC_PORT (the port
# tn_local_rpc_url gives at each call, the node's own resolution: RPC_PORT from
# .node-meta, else the RPC_PORT variable, else 8545), P2P_PORTS (fw_p2p_ports,
# comma-joined in their order, a port listed twice written once, since the tool
# refuses a repeat) and P2P_ALLOW_FROM (from .node-meta, every entry checked by
# fw_src_list, comma-joined; empty without a list). rc 0 written; 1 RPC_PORT is
# set twice in .node-meta, a P2P port is not a port, an entry is not valid or is
# a host fw_allow_src_dropped names, or FW_ALLOW_DIR is missing or the write
# failed; the reason is on stderr and the old file stays.
fw_allow_write_config() {
    local url port portlist="" p label stored list="" s text
    if ! url="$(tn_local_rpc_url)"; then
        print_error "The RPC port in .node-meta cannot be read, so the P2P committee allowlist config was not written." >&2
        return 1
    fi
    port="${url##*:}"
    while read -r p label; do
        [[ -n "$p" ]] || continue
        if ! fw_port_ok "$p"; then
            print_error "The ${label} P2P port '${p}' is not a port number, so the P2P committee allowlist config was not written." >&2
            return 1
        fi
        case ",${portlist}," in
            *",${p},"*) continue ;;
        esac
        portlist="${portlist:+${portlist},}${p}"
    done < <(fw_p2p_ports)
    if [[ -z "$portlist" ]]; then
        print_error "No P2P port is known, so the P2P committee allowlist config was not written." >&2
        return 1
    fi
    stored="$(addon_meta_get P2P_ALLOW_FROM)" || return 1
    if [[ -n "$stored" ]]; then
        if ! s="$(fw_src_list "$stored")"; then
            print_error "P2P_ALLOW_FROM in .node-meta holds an invalid entry, so the P2P committee allowlist config was not written; pass --p2p-from again." >&2
            return 1
        fi
        while IFS= read -r p; do
            if fw_allow_src_dropped "$p"; then
                print_error "P2P_ALLOW_FROM in .node-meta lists ${p}, an unspecified, multicast or link-local address that is never a peer's source, so the P2P committee allowlist config was not written; pass --p2p-from again without it." >&2
                return 1
            fi
            list="${list:+${list},}${p}"
        done <<< "$s"
    fi
    text="# tn-p2p-allow-sync config, written by firewall-setup.sh
CONFIG_VERSION=${TN_P2P_ALLOW_CONFIG_VERSION}
RPC_PORT=${port}
P2P_PORTS=${portlist}
P2P_ALLOW_FROM=${list}"
    if ! tn_write_root_file "${FW_ALLOW_DIR}/config" 0600 <<< "$text"; then
        print_error "${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"}/config could not be written; the P2P committee allowlist keeps the config it had." >&2
        return 1
    fi
    return 0
}

# fw_allow_capture_floor -- have tn-p2p-allow-sync write FW_ALLOW_DIR/floor, the
# addresses the allowlist never drops: the union of every one of these files
# that exists, <config dir>/bootstrap-peers.yaml (the peers the node dials at
# start), the genesis committee.yaml in the data dir (setup-node copies it
# there) and <config dir>/trusted-nodes.yaml (the hubs, which TRUSTED_NODES_FILE
# names). capture-floor takes them all and unites their addresses, so a partial
# peers map no longer hides the committee file and a trusted hub stays when the
# node stops listing it. A missing file is skipped, but one of the first two
# must exist: trusted-nodes.yaml never stands in for the committee, so with
# neither (the data dir's disk not mounted, say) nothing is captured. One that
# exists must be a regular file, not a symlink (fw_allow_floor_src_refuse says
# what is there instead and how to repair it). A floor with no address is
# written and warns (fw_allow_floor_warn). With keep (a resync) the floor never
# loses an address without the operator's word: when the files no longer hold
# an address the saved floor has (fw_allow_floor_lost), nothing is captured, the
# saved floor stays as it is (FW_FLOOR_KEPT names those addresses) and a warning
# names them and --accept-floor-shrink, which lets the capture go ahead
# (FW_FLOOR_SHRINK); the resync then goes on with the saved floor. A floor that
# only grows is captured as before. TN_P2P_ALLOW_BIN runs here through
# fw_allow_run, outside the sync unit's sandbox (which keeps the tool out of
# /etc/telcoin and the data dir).
# rc 0 captured, or with keep the saved floor kept (FW_FLOOR_KEPT set); 1
# neither bootstrap-peers.yaml nor committee.yaml exists, one is not a regular
# file or the data dir cannot be resolved; else the tool's exit code (the floor
# it had stays); the reason is on stderr.
fw_allow_capture_floor() {
    local keep="${1:-}" cfg dd src list="" lost rc=0 committee=false old="" dropped="" a dep="" depdone=false
    local -a srcs=()
    FW_FLOOR_KEPT=""
    cfg="$(tn_resolve_config_dir)"
    if ! dd="$(tn_resolve_data_dir)"; then
        print_error "The data dir cannot be resolved, so the genesis committee cannot be read and the P2P committee allowlist floor was not captured." >&2
        return 1
    fi
    for src in "${cfg}/bootstrap-peers.yaml" "${dd}/genesis/committee.yaml" "${cfg}/trusted-nodes.yaml"; do
        [[ -e "$src" || -L "$src" ]] || continue
        if [[ -L "$src" || ! -f "$src" ]]; then
            fw_allow_floor_src_refuse "$src"
            return 1
        fi
        [[ "$src" == "${cfg}/trusted-nodes.yaml" ]] || committee=true
        srcs+=("$src")
        list="${list:+${list} }${src#"${TN_ROOT_PREFIX:-}"}"
    done
    if [[ "$committee" != "true" ]]; then
        print_error "${dd#"${TN_ROOT_PREFIX:-}"}/genesis/committee.yaml is missing and so is ${cfg#"${TN_ROOT_PREFIX:-}"}/bootstrap-peers.yaml, so the P2P committee allowlist floor was not captured: one of them must name the committee, and trusted-nodes.yaml does not stand in for it. If the data dir is on a disk of its own, it may not be mounted." >&2
        return 1
    fi
    if [[ "$keep" == "keep" && "$FW_FLOOR_SHRINK" != "true" ]]; then
        lost="$(fw_allow_floor_lost "$list" "${srcs[@]}")" || return $?
        if [[ -n "$lost" ]]; then
            FW_FLOOR_KEPT="$lost"
            print_warn "The P2P committee allowlist floor was not captured again, so it keeps ${lost}: none of the files it is taken from (${list}) holds them now. The sync goes on with the floor it had, so they stay allowed, and an address added to those files is not on the floor until it is captured again. Check those files first (a data dir on a disk that is not mounted loses the genesis committee.yaml). If the addresses were taken out on purpose, a hub removed from trusted-nodes.yaml say, drop them from the floor with: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync --accept-floor-shrink" >&2
            fw_floor_notes_sync
            return 0
        fi
    fi
    if [[ "$keep" == "keep" && -f "${FW_ALLOW_DIR}/floor" ]]; then
        old="$(grep -v -e '^#' -e '^$' "${FW_ALLOW_DIR}/floor" 2>/dev/null | tr '\n' ' ')" || old=""
    fi
    # Genesis validators that left the committee (registry status Exited or retired) are
    # filtered out of the committee.yaml and peers map the capture reads, so their
    # addresses leave the floor unless another file, a live validator's entry or a trusted
    # node, names them. Only when what remains still holds an address.
    if [[ -f "${dd}/genesis/committee.yaml" && ! -L "${dd}/genesis/committee.yaml" ]]; then
        dep="$(fw_floor_departed "${dd}/genesis/committee.yaml")"
        if [[ -n "$dep" ]] && fw_floor_departed_srcs "$dep" "${srcs[@]}"; then
            if [[ -d "$FW_DEP_DIR" ]] && mkdir -m 700 "${FW_DEP_DIR}/s" 2>/dev/null \
                && fw_allow_run_in "${FW_DEP_DIR}/s" capture-floor "${FW_DEP_SRCS[@]}" > /dev/null 2>&1 \
                && grep -q -v -e '^#' -e '^$' "${FW_DEP_DIR}/s/floor" 2>/dev/null; then
                fw_allow_run capture-floor "${FW_DEP_SRCS[@]}" || rc=$?
                depdone=true
            fi
            rm -rf -- "$FW_DEP_DIR"
        fi
    fi
    [[ "$depdone" == "true" ]] || fw_allow_run capture-floor "${srcs[@]}" || rc=$?
    if [[ $rc -ne 0 ]]; then
        print_error "tn-p2p-allow-sync capture-floor ${list} failed (exit ${rc}); the P2P committee allowlist keeps the floor it had." >&2
        return $rc
    fi
    fw_allow_floor_warn "$cfg"
    if [[ -n "$old" ]]; then
        for a in $old; do
            grep -q -x -F -e "$a" "${FW_ALLOW_DIR}/floor" 2>/dev/null || dropped="${dropped:+${dropped} }${a}"
        done
        if [[ -n "$dropped" ]]; then
            if [[ -n "$dep" ]]; then
                print_info "Dropped from the P2P committee allowlist floor: ${dropped} (genesis validators that left the committee, registry status Exited or retired: ${dep}; no live validator or trusted node names them)."
            elif [[ -n "$FW_FLOOR_DROP_FROM" ]]; then
                print_info "Dropped from the P2P committee allowlist floor: ${dropped} (taken out of trusted-nodes.yaml by this edit; no other file names them)."
            else
                print_info "Dropped from the P2P committee allowlist floor: ${dropped} (no file names them now; --accept-floor-shrink)."
            fi
        fi
    fi
    fw_floor_notes_sync
    return 0
}

# fw_floor_departed COMMITTEE_FILE -- print, space-separated, the BLS keys of the genesis
# validators (the authorities of COMMITTEE_FILE) whose ConsensusRegistry record says they
# left: status 5 (Exited) or 6 (Any, the parked record of a retired validator), read for
# the validator's execution_address with node_stake_status. A validator in status 1 to 4
# (a current member), one with no record, one whose status cannot be read (the node is
# down, the RPC fails) and this node's own validator are never listed, so a read that
# fails drops nothing. Prints nothing when none left. Never fails.
fw_floor_departed() {
    local cf="$1" flat path val k a st rc own dep=""
    declare -F _tn_node_info_flat >/dev/null 2>&1 && declare -F node_stake_status >/dev/null 2>&1 || return 0
    flat="$(_tn_node_info_flat "$cf" 2>/dev/null)" || return 0
    own="$(addon_meta_get VALIDATOR_ADDRESS 2>/dev/null)" || own=""
    own="$(printf '%s' "$own" | tr 'A-F' 'a-f')"
    while IFS=$'\t' read -r path val; do
        case "$path" in
            authorities.*.execution_address) ;;
            *) continue ;;
        esac
        k="${path#authorities.}"
        k="${k%.execution_address}"
        a="${val//\"/}"
        [[ "$a" =~ ^0x[0-9a-fA-F]{40}$ ]] || continue
        a="$(printf '%s' "$a" | tr 'A-F' 'a-f')"
        [[ "$a" != "$own" ]] || continue
        rc=0
        st="$(node_stake_status "$a" 2>/dev/null)" || rc=$?
        [[ $rc -eq 0 ]] || continue
        case "${st%% *}" in
            5|6) dep="${dep:+${dep} }${k}" ;;
        esac
    done <<< "$flat"
    printf '%s\n' "$dep"
    return 0
}

# fw_floor_filter KEYS IN OUT -- copy the block YAML IN to OUT without the entries
# keyed by KEYS (space-separated BLS keys): a "<key>:" line with nothing after the
# colon and every line under it that is indented deeper, at any depth, as in the
# authorities and bootstrap_servers of committee.yaml and in a peers map. A key in any
# other form (flow style, quoted, inline value) stays, so its addresses stay on the
# floor: filtering can only drop less than it should.
fw_floor_filter() {
    DEP_KEYS="$1" awk '
        BEGIN { n = split(ENVIRON["DEP_KEYS"], a, " "); for (i = 1; i <= n; i++) dep[a[i]] = 1; skip = 0 }
        {
            line = $0
            match(line, /^ */)
            ind = RLENGTH
            t = substr(line, ind + 1)
            if (skip) {
                if (t == "" || ind > skipind) next
                skip = 0
            }
            c = index(t, ":")
            if (c > 1) {
                k = substr(t, 1, c - 1)
                rest = substr(t, c + 1)
                if ((k in dep) && rest ~ /^[ \t\r]*$/) { skip = 1; skipind = ind; next }
            }
            print line
        }' "$2" > "$3"
}

# fw_floor_departed_srcs KEYS SRC... -- fill FW_DEP_DIR (a scratch dir under
# TN_FW_SNAP_PARENT) and FW_DEP_SRCS with copies of SRC... in which the committee.yaml
# and bootstrap-peers.yaml entries of KEYS are gone (fw_floor_filter) and the other
# files are as they are. rc 1, with no scratch dir left, when it cannot be made.
fw_floor_departed_srcs() {
    local keys="$1" src
    shift
    FW_DEP_SRCS=()
    FW_DEP_DIR="$(mktemp -d "${TN_FW_SNAP_PARENT:-/run}/tn-p2p-floor.XXXXXX")" || { FW_DEP_DIR=""; return 1; }
    chmod 700 "$FW_DEP_DIR" 2>/dev/null || true
    for src in "$@"; do
        case "${src##*/}" in
            committee.yaml|bootstrap-peers.yaml)
                fw_floor_filter "$keys" "$src" "${FW_DEP_DIR}/${src##*/}" || { rm -rf -- "$FW_DEP_DIR"; FW_DEP_DIR=""; return 1; } ;;
            *) cat -- "$src" > "${FW_DEP_DIR}/${src##*/}" || { rm -rf -- "$FW_DEP_DIR"; FW_DEP_DIR=""; return 1; } ;;
        esac
        FW_DEP_SRCS+=("${FW_DEP_DIR}/${src##*/}")
    done
    return 0
}

# fw_floor_notes_sync -- record in FW_ALLOW_DIR/floor-notes (root 0644) what the last
# capture left on the floor for no source file's sake: KEPT=<addresses, comma
# separated> when it kept the saved floor (FW_FLOOR_KEPT), else the file is removed.
# The sync unit's ExecStartPost, --p2p-committee status and check-node.sh read it, so
# a kept floor shows every time and not only in the run that kept it. Never fails.
fw_floor_notes_sync() {
    local f="${FW_ALLOW_DIR}/floor-notes"
    if [[ -n "$FW_FLOOR_KEPT" ]]; then
        tn_write_root_file "$f" 0644 <<< "KEPT=${FW_FLOOR_KEPT// /,}" 2>/dev/null || true
    else
        rm -f -- "$f" 2>/dev/null || true
    fi
    return 0
}

# fw_allow_floor_src_refuse SRC -- the refusal of a floor file SRC that exists but
# is a symlink or not a regular file: what is there and how to put a regular file
# back. It is a refusal, not a skip, because the capture runs as root outside the
# sync unit's sandbox and the tool follows symlinks: the genesis committee.yaml
# lives in the data dir the service user writes, so following a link there would
# have root open whatever path the node process chose (the rule edit-config's
# refresh keeps too); a directory, FIFO, socket or device holds nothing to read;
# and skipping the file would drop its addresses from the floor. The saved floor
# stays as it is until the file is repaired. Never fails.
fw_allow_floor_src_refuse() {
    local src="$1" shown="${1#"${TN_ROOT_PREFIX:-}"}" what fix
    if [[ -L "$src" ]]; then
        what="a symbolic link"
    elif [[ -d "$src" ]]; then
        what="a directory"
    elif [[ -p "$src" ]]; then
        what="a named pipe (FIFO)"
    elif [[ -S "$src" ]]; then
        what="a socket"
    elif [[ -b "$src" || -c "$src" ]]; then
        what="a device node"
    else
        what="not a regular file"
    fi
    case "${src##*/}" in
        committee.yaml)
            fix="remove it (sudo rm -r -- ${shown}) and put the network's copy back with 13) Refresh chain configs in: sudo bash ${FW_CMD_DIR}/edit-config.sh" ;;
        bootstrap-peers.yaml)
            fix="install the map again, or drop it: sudo bash ${FW_CMD_DIR}/edit-config.sh --set bootstrap_peers=FILE (or bootstrap_peers=none)" ;;
        *)
            fix="install the map again, or drop it: sudo bash ${FW_CMD_DIR}/edit-config.sh --set trusted_nodes=FILE (or trusted_nodes=none)" ;;
    esac
    print_error "${shown} is ${what}, where the P2P committee allowlist floor reads only a regular file, so the floor was not captured. To repair it, ${fix}; then run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync" >&2
    return 0
}

# fw_allow_floor_lost LIST FILE... -- print, space-separated, the addresses of
# FW_ALLOW_DIR/floor that a capture of FILE... would not hold (nothing when it
# holds them all, or when the saved floor is missing, not a regular file,
# unreadable or holds no address, since then there is nothing to keep). The
# tool captures FILE... into a scratch state dir of its own (mktemp -d under
# TN_FW_SNAP_PARENT, default /run, removed after), so the saved floor is never
# touched here and both floors are written by the same parser; their lines are
# canonical addresses (the floor file's grammar), so they compare as strings.
# rc 0 compared; 1 no scratch dir could be made; else the scratch capture's exit
# code; a failure is said on stderr, with LIST naming the files.
fw_allow_floor_lost() {
    local list="$1" old="${FW_ALLOW_DIR}/floor" tmp a lost="" rc=0
    shift
    [[ -f "$old" && ! -L "$old" ]] || return 0
    grep -q -v -e '^#' -e '^$' "$old" 2>/dev/null || return 0
    if ! tmp="$(mktemp -d "${TN_FW_SNAP_PARENT:-/run}/tn-p2p-floor.XXXXXX")"; then
        print_error "No scratch directory could be made to compare a new P2P committee allowlist floor with the saved one, so the floor was not captured; it keeps the floor it had." >&2
        return 1
    fi
    fw_allow_run_in "$tmp" capture-floor "$@" > /dev/null || rc=$?
    if [[ $rc -eq 0 ]]; then
        while IFS= read -r a; do
            case "$a" in
                ''|'#'*) continue ;;
            esac
            grep -q -x -F -e "$a" "${tmp}/floor" 2>/dev/null || lost="${lost:+${lost} }${a}"
        done < "$old"
        if [[ -n "$lost" && -n "$FW_FLOOR_DROP_FROM" ]]; then
            lost="$(fw_allow_floor_undropped "$tmp" "$lost")" || rc=$?
        fi
    fi
    rm -rf -- "$tmp"
    if [[ $rc -ne 0 ]]; then
        print_error "tn-p2p-allow-sync capture-floor ${list} failed (exit ${rc}); the P2P committee allowlist keeps the floor it had." >&2
        return $rc
    fi
    [[ -z "$lost" ]] || printf '%s\n' "$lost"
    return 0
}

# fw_allow_floor_undropped TMP LOST -- of the space-separated addresses LOST (which a
# capture into the scratch dir TMP would lose), print those that FW_FLOOR_DROP_FROM, the
# trusted-nodes.yaml an edit replaced, did not name: the ones that stay. When it named
# them all and the new floor in TMP still holds an address, nothing is printed and the
# capture may go ahead. A floor the capture would leave without an address never
# shrinks this way (the allowlist is never emptied), and neither does one that loses an
# address the edit did not remove, such as a genesis validator or a data dir that is
# not mounted. The file is read by the tool in a scratch dir of its own, so the saved
# floor and TMP stay as they are. rc 0 judged; else the tool's exit code (said).
fw_allow_floor_undropped() {
    local tmp="$1" lost="$2" t2 a keep="" rc=0
    if ! grep -q -v -e '^#' -e '^$' "${tmp}/floor" 2>/dev/null; then
        printf '%s\n' "$lost"
        return 0
    fi
    if ! t2="$(mktemp -d "${TN_FW_SNAP_PARENT:-/run}/tn-p2p-floor.XXXXXX")"; then
        printf '%s\n' "$lost"
        return 0
    fi
    fw_allow_run_in "$t2" capture-floor "$FW_FLOOR_DROP_FROM" > /dev/null || rc=$?
    if [[ $rc -eq 0 ]]; then
        for a in $lost; do
            grep -q -x -F -e "$a" "${t2}/floor" 2>/dev/null || keep="${keep:+${keep} }${a}"
        done
    else
        keep="$lost"
    fi
    rm -rf -- "$t2"
    [[ -z "$keep" ]] || printf '%s\n' "$keep"
    return 0
}

# fw_allow_floor_warn CONFIG_DIR -- after a capture, warn when FW_ALLOW_DIR/floor
# holds no address, only the header line the tool writes for an empty floor (a
# genesis committee.yaml may carry no multiaddr): a peer the node stops listing
# then has nothing to keep it. A floor file that is missing, not a regular file
# or unreadable is not judged. Never fails.
fw_allow_floor_warn() {
    local floor="${FW_ALLOW_DIR}/floor" cfg="${1#"${TN_ROOT_PREFIX:-}"}" rc=0
    [[ -f "$floor" && ! -L "$floor" ]] || return 0
    grep -q -v -e '^#' -e '^$' "$floor" 2>/dev/null || rc=$?
    [[ $rc -eq 1 ]] || return 0
    print_warn "The P2P committee allowlist floor holds no address: no /ip4 or /ip6 peer is listed in ${cfg}/bootstrap-peers.yaml, ${cfg}/trusted-nodes.yaml or the genesis committee.yaml. Nothing is protected if the node stops listing a peer: a committee member or trusted hub it leaves out is dropped on the second sync without it. Give the node a bootstrap peers map with the committee's addresses (sudo bash ${FW_CMD_DIR}/edit-config.sh --set bootstrap_peers=FILE) or a trusted nodes map (--set trusted_nodes=FILE)."
    return 0
}

# -----------------------------------------------------------------------------
# P2P committee allowlist (--p2p-committee on|off|auto|tick|sync|status)
# -----------------------------------------------------------------------------
# tn-p2p-allow-sync loads nftables table inet tn_p2p_allow from the node's
# tn_admissionSnapshot: listed sources go on to ufw's P2P rules, every other
# source is dropped. These functions own the verbs, the units, the ufw and
# new-flow-limit interplay and P2P_COMMITTEE in .node-meta; the tool owns every
# file in FW_ALLOW_DIR but config. Bash never holds the tool's lock
# (FW_ALLOW_DIR/lock) while the tool runs, because the tool would find it taken
# and skip its run as busy.

# fw_committee_require_lib -- rc 0 when lib/common.sh has what the verbs that run
# tn-p2p-allow-sync call, so an older library fails up front and still runs every
# other verb (--p2p-committee off too: it never runs the tool). Else one error
# (fw_error) naming update-scripts.sh, nothing changed, rc 2.
fw_committee_require_lib() {
    local fn missing=""
    for fn in _tn_exec_closed _tn_root_layout_dir _tn_p2p_allow_version_ok tn_local_rpc_url tn_p2p_allow_install; do
        declare -F "$fn" >/dev/null 2>&1 || missing="${missing:+${missing}, }${fn}"
    done
    [[ -n "${TN_P2P_ALLOW_BIN:-}" ]] || missing="${missing:+${missing}, }TN_P2P_ALLOW_BIN"
    [[ -n "${TN_P2P_ALLOW_VERSION:-}" ]] || missing="${missing:+${missing}, }TN_P2P_ALLOW_VERSION"
    [[ -n "${TN_P2P_ALLOW_CONFIG_VERSION:-}" ]] || missing="${missing:+${missing}, }TN_P2P_ALLOW_CONFIG_VERSION"
    [[ -z "$missing" ]] && return 0
    fw_error "lib/common.sh is older than this script (it lacks ${missing}): run update-scripts.sh, then this again. Nothing was changed."
    return 2
}

# fw_allow_run ARG... -- run TN_P2P_ALLOW_BIN --state-dir FW_ALLOW_DIR ARG... here,
# as root and outside the sync unit's sandbox, with stdin closed, no file
# descriptor above 2 (not the update lock, not the --json channel) and without
# TN_BLS_PASSPHRASE. rc is the tool's.
fw_allow_run() {
    fw_allow_run_in "$FW_ALLOW_DIR" "$@"
}

# fw_allow_run_in DIR ARG... -- fw_allow_run with --state-dir DIR, for a scratch
# state dir (fw_allow_floor_lost). rc is the tool's.
fw_allow_run_in() {
    local dir="$1"
    shift
    (
        unset TN_BLS_PASSPHRASE 2>/dev/null || true
        _tn_exec_closed "$TN_P2P_ALLOW_BIN" --state-dir "$dir" "$@"
    ) < /dev/null
}

# fw_allow_word LINE KEY -- print VALUE of the word KEY=VALUE in LINE (a
# tn-p2p-allow-sync stdout line: space-separated words). rc 1 when there is none.
fw_allow_word() {
    local w
    local -a words=()
    read -r -a words <<< "${1:-}" || true
    for w in ${words[@]+"${words[@]}"}; do
        case "$w" in
            "$2"=*) printf '%s\n' "${w#*=}"; return 0 ;;
        esac
    done
    return 1
}

# fw_allow_kv KEY TEXT -- print the value of the first KEY=VALUE line of TEXT (the
# tool's status file or `status` output) when it matches the value grammar of
# that file, [A-Za-z0-9._:-]*. rc 1 when there is no such line.
fw_allow_kv() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "$1"=*)
                line="${line#*=}"
                [[ "$line" =~ ^[A-Za-z0-9._:-]*$ ]] || return 1
                printf '%s\n' "$line"
                return 0 ;;
        esac
    done <<< "${2:-}"
    return 1
}

# fw_allow_bin_ensure [progress-fn] -- make TN_P2P_ALLOW_BIN the release these
# scripts pin: nothing to do when it is a regular executable whose --version
# (run with stdin closed, no descriptor above 2 and without TN_BLS_PASSPHRASE)
# passes the install's own check, _tn_p2p_allow_version_ok (the pinned version,
# the config version these scripts write, snapshot version 1), else
# tn_p2p_allow_install, which leaves an installed binary as it was when a step
# fails. FW_ALLOW_BIN_CHANGED says what happened. rc 0, else the install's (1
# refused, 2 network or I/O).
fw_allow_bin_ensure() {
    local fn="${1:-}" out had=false rc=0
    FW_ALLOW_BIN_CHANGED=""
    if [[ -e "$TN_P2P_ALLOW_BIN" || -L "$TN_P2P_ALLOW_BIN" ]]; then
        had=true
    fi
    if [[ -f "$TN_P2P_ALLOW_BIN" && ! -L "$TN_P2P_ALLOW_BIN" && -x "$TN_P2P_ALLOW_BIN" ]]; then
        out="$( (
            unset TN_BLS_PASSPHRASE 2>/dev/null || true
            _tn_exec_closed "$TN_P2P_ALLOW_BIN" --version
        ) < /dev/null 2>/dev/null )" || out=""
        if _tn_p2p_allow_version_ok "$out" "${TN_P2P_ALLOW_VERSION#v}" 2>/dev/null; then
            return 0
        fi
    fi
    tn_p2p_allow_install "$fn" || rc=$?
    [[ $rc -eq 0 ]] || return "$rc"
    if [[ "$had" == "true" ]]; then
        FW_ALLOW_BIN_CHANGED="upgraded"
    else
        FW_ALLOW_BIN_CHANGED="new"
    fi
    return 0
}

# fw_allow_unit_path NAME -- the unit file of NAME under /etc/systemd/system.
fw_allow_unit_path() {
    printf '%s/etc/systemd/system/%s\n' "${TN_ROOT_PREFIX:-}" "$1"
}

# fw_allow_nft_ok -- rc 0 when FW_ALLOW_NFT (under TN_ROOT_PREFIX) is an
# executable file.
fw_allow_nft_ok() {
    local f="${TN_ROOT_PREFIX:-}${FW_ALLOW_NFT}"
    [[ -f "$f" && -x "$f" ]]
}

# fw_allow_unit_boot_text NODE_UNIT -- telcoin-p2p-allow.service: after ufw and
# before NODE_UNIT, so the node never starts without the allowlist, it loads the
# program tn-p2p-allow-sync last applied (FW_ALLOW_DIR/current.nft) with
# FW_ALLOW_NFT, the nft the tool runs; without that file it does nothing, and
# stopping it deletes the table (a missing table is not an error there). It talks
# netlink only. ProtectKernelModules= stays off, because the first load after
# boot may need the kernel to load its nftables modules.
fw_allow_unit_boot_text() {
    local nft="$FW_ALLOW_NFT" node="$1" dir="${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"}"
    printf '%s\n' \
        '# Written by firewall-setup.sh: loads the P2P committee allowlist (nftables' \
        '# table inet tn_p2p_allow) at boot from the program tn-p2p-allow-sync last' \
        '# applied. firewall-setup.sh --p2p-committee off removes it.' \
        '[Unit]' \
        'Description=Telcoin Network P2P committee allowlist (nftables table inet tn_p2p_allow)' \
        'After=ufw.service network-pre.target' \
        "Before=${node}" \
        "RequiresMountsFor=${dir}" \
        "ConditionPathExists=${dir}/current.nft" \
        '' \
        '[Service]' \
        'Type=oneshot' \
        'RemainAfterExit=yes' \
        "ExecStart=${nft} -f ${dir}/current.nft" \
        "ExecStop=-${nft} delete table inet tn_p2p_allow" \
        'CapabilityBoundingSet=CAP_NET_ADMIN' \
        'RestrictAddressFamilies=AF_NETLINK AF_UNIX' \
        'IPAddressDeny=any' \
        'ProtectSystem=strict' \
        'ProtectHome=yes' \
        'PrivateTmp=yes' \
        'PrivateDevices=yes' \
        'NoNewPrivileges=yes' \
        'ProtectProc=invisible' \
        'ProtectKernelTunables=yes' \
        'ProtectKernelLogs=yes' \
        'ProtectControlGroups=yes' \
        'ProtectClock=yes' \
        'ProtectHostname=yes' \
        'RestrictNamespaces=yes' \
        'RestrictRealtime=yes' \
        'LockPersonality=yes' \
        'MemoryDenyWriteExecute=yes' \
        'SystemCallArchitectures=native' \
        'SystemCallFilter=@system-service' \
        'LimitCORE=0' \
        '' \
        '[Install]' \
        'WantedBy=multi-user.target'
}

# fw_allow_unit_sync_text NODE_UNIT DATA_DIR -- telcoin-p2p-allow-sync.service: one
# tn-p2p-allow-sync sync, after the node and the boot unit, started by the timer
# (no [Install]). A stale (3) or busy (4) run counts as a success, so no unit
# fails after a node restart. The tool keeps CAP_NET_ADMIN and nothing else,
# reaches the loopback RPC only, writes its state dir only and cannot change its
# own inputs (config, floor) there. It cannot see /etc/telcoin (.node-meta, and
# the BLS passphrase and its credential, which live in the config dir there),
# /var/lib/telcoin, or DATA_DIR, the data dir .node-meta records ("" for none),
# when that is elsewhere and can be written on a unit line (an absolute path of
# [A-Za-z0-9._/-], no . or .. component, not / and not a parent of the state dir).
fw_allow_unit_sync_text() {
    local node="$1" dd="$2" dir="${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"}" hidden
    hidden="/etc/telcoin -/var/lib/telcoin"
    while [[ "$dd" == */ && "$dd" != / ]]; do
        dd="${dd%/}"
    done
    if [[ ! "$dd" =~ ^/[A-Za-z0-9._/-]+$ ]] || [[ "/${dd}/" == */../* || "/${dd}/" == */./* ]]; then
        dd=""
    fi
    case "${dir}/" in
        "${dd}/"*) dd="" ;;
    esac
    if [[ -n "$dd" && "$dd" != /var/lib/telcoin && "$dd" != /var/lib/telcoin/* ]]; then
        hidden="${hidden} -${dd}"
    fi
    printf '%s\n' \
        '# Written by firewall-setup.sh: one tn-p2p-allow-sync run, which brings the' \
        '# P2P committee allowlist in line with the admission snapshot of the node.' \
        "# ${FW_ALLOW_TIMER} starts it; firewall-setup.sh --p2p-committee off" \
        '# removes it.' \
        '[Unit]' \
        'Description=Telcoin Network P2P committee allowlist sync (tn-p2p-allow-sync)' \
        "After=network-online.target ${node} ${FW_ALLOW_SVC}" \
        '' \
        '[Service]' \
        'Type=oneshot' \
        "ExecStart=${TN_P2P_ALLOW_BIN#"${TN_ROOT_PREFIX:-}"} sync" \
        "ExecStartPost=-/usr/bin/sed -n 's/^KEPT=/P2P floor keeps addresses that no source file names now: /p' ${dir}/floor-notes" \
        'SuccessExitStatus=3 4' \
        'UnsetEnvironment=TN_BLS_PASSPHRASE' \
        'UMask=0077' \
        'TimeoutStartSec=90' \
        'SyslogIdentifier=tn-p2p-allow' \
        'ProtectSystem=strict' \
        "ReadWritePaths=${dir}" \
        "ReadOnlyPaths=-${dir}/config -${dir}/floor" \
        "InaccessiblePaths=${hidden}" \
        'CapabilityBoundingSet=CAP_NET_ADMIN' \
        'AmbientCapabilities=CAP_NET_ADMIN' \
        'RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK' \
        'IPAddressDeny=any' \
        'IPAddressAllow=localhost' \
        'ProtectHome=yes' \
        'PrivateTmp=yes' \
        'PrivateDevices=yes' \
        'NoNewPrivileges=yes' \
        'ProtectProc=invisible' \
        'ProtectKernelTunables=yes' \
        'ProtectKernelModules=yes' \
        'ProtectKernelLogs=yes' \
        'ProtectControlGroups=yes' \
        'ProtectClock=yes' \
        'ProtectHostname=yes' \
        'RestrictNamespaces=yes' \
        'RestrictRealtime=yes' \
        'LockPersonality=yes' \
        'MemoryDenyWriteExecute=yes' \
        'SystemCallArchitectures=native' \
        'SystemCallFilter=@system-service' \
        'MemoryMax=128M' \
        'CPUQuota=20%' \
        'TasksMax=32' \
        'LimitCORE=0'
}

# fw_allow_unit_timer_text -- telcoin-p2p-allow-sync.timer: a sync two minutes
# after boot, then five minutes after each run, spread over half a minute.
fw_allow_unit_timer_text() {
    printf '%s\n' \
        "# Written by firewall-setup.sh: starts ${FW_ALLOW_SYNC_SVC} two minutes" \
        '# after boot, then five minutes after each run.' \
        '[Unit]' \
        'Description=Telcoin Network P2P committee allowlist sync timer' \
        '' \
        '[Timer]' \
        'OnBootSec=2min' \
        'OnUnitActiveSec=5min' \
        'AccuracySec=15s' \
        'RandomizedDelaySec=30s' \
        "Unit=${FW_ALLOW_SYNC_SVC}" \
        '' \
        '[Install]' \
        'WantedBy=timers.target'
}

# fw_allow_unit_put NAME TEXT -- write TEXT as the unit file of NAME, root 0644
# (tn_write_root_file), unless the file holds TEXT already; sets
# FW_ALLOW_UNITS_CHANGED=true when it wrote. rc 0; 2 the write failed (said).
fw_allow_unit_put() {
    local f
    f="$(fw_allow_unit_path "$1")"
    if [[ -f "$f" && ! -L "$f" && "$(cat -- "$f" 2>/dev/null)" == "$2" ]]; then
        return 0
    fi
    if ! tn_write_root_file "$f" 0644 <<< "$2"; then
        fw_error "${f#"${TN_ROOT_PREFIX:-}"} could not be written."
        return 2
    fi
    FW_ALLOW_UNITS_CHANGED=true
    return 0
}

# fw_allow_units_write -- bring the three unit files in line with this host: the
# node unit (tn_resolve_service) and DATA_DIR from .node-meta. Only a file whose
# text differs is written (fw_allow_unit_put), and daemon-reload runs when one was
# (FW_ALLOW_UNITS_CHANGED). Enables nothing. rc 0; 1 refused, nothing written
# (FW_ALLOW_NFT missing, no node unit, DATA_DIR set twice); 2 a write or the
# reload failed (said).
fw_allow_units_write() {
    local svc dd
    FW_ALLOW_UNITS_CHANGED=false
    if ! fw_allow_nft_ok; then
        fw_error "${FW_ALLOW_NFT} is missing or not executable (the path tn-p2p-allow-sync runs), so the P2P committee allowlist units were not written; install the nftables package (sudo apt-get install nftables)."
        return 1
    fi
    if ! svc="$(tn_resolve_service 2>/dev/null)"; then
        fw_error "No node unit is installed, so the P2P committee allowlist units were not written."
        return 1
    fi
    if ! dd="$(addon_meta_get DATA_DIR "")"; then
        return 1
    fi
    fw_allow_unit_put "$FW_ALLOW_SVC" "$(fw_allow_unit_boot_text "${svc}.service")" || return 2
    fw_allow_unit_put "$FW_ALLOW_SYNC_SVC" "$(fw_allow_unit_sync_text "${svc}.service" "$dd")" || return 2
    fw_allow_unit_put "$FW_ALLOW_TIMER" "$(fw_allow_unit_timer_text)" || return 2
    if [[ "$FW_ALLOW_UNITS_CHANGED" == "true" ]] && ! systemctl daemon-reload >/dev/null 2>&1; then
        fw_error "systemctl daemon-reload failed after the P2P committee allowlist units were written."
        return 2
    fi
    return 0
}

# fw_allow_units_enable -- enable the boot unit (not start it: the sync has loaded
# the table) and enable and start the timer. rc 0; 2 systemctl failed (said).
fw_allow_units_enable() {
    if ! systemctl enable "$FW_ALLOW_SVC" >/dev/null 2>&1; then
        fw_error "systemctl could not enable ${FW_ALLOW_SVC}."
        return 2
    fi
    if ! systemctl enable --now "$FW_ALLOW_TIMER" >/dev/null 2>&1; then
        fw_error "systemctl could not enable and start ${FW_ALLOW_TIMER}."
        return 2
    fi
    return 0
}

# fw_allow_units_remove -- for the timer, the sync service and the boot unit, in
# that order: stop it (disable --now; the sync service has no [Install], so it is
# stopped only) and remove its file, so no timer run starts once this returns
# (stopping the boot unit deletes the table too). daemon-reload when a file was
# there. Nothing to do when none is. Never fails.
fw_allow_units_remove() {
    local u f any=false
    for u in "$FW_ALLOW_TIMER" "$FW_ALLOW_SYNC_SVC" "$FW_ALLOW_SVC"; do
        f="$(fw_allow_unit_path "$u")"
        [[ -e "$f" || -L "$f" ]] || continue
        any=true
        if [[ "$u" == "$FW_ALLOW_SYNC_SVC" ]]; then
            systemctl stop "$u" >/dev/null 2>&1 || true
        else
            systemctl disable --now "$u" >/dev/null 2>&1 || true
        fi
        rm -f -- "$f" || true
    done
    if [[ "$any" == "true" ]]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    return 0
}

# fw_allow_table_delete -- delete table inet tn_p2p_allow unless nft lists the
# tables without it. rc 0 gone, never there, or no nft; 2 nft refused the delete
# (said, with the command to run).
fw_allow_table_delete() {
    local tables err first rc=0
    command -v nft >/dev/null 2>&1 || return 0
    if tables="$(nft list tables 2>/dev/null)" && ! grep -qx 'table inet tn_p2p_allow' <<< "$tables"; then
        return 0
    fi
    err="$(nft delete table inet tn_p2p_allow 2>&1)" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        first=""
        IFS= read -r first <<< "$err" || true
        fw_error "The P2P committee allowlist (nftables table inet tn_p2p_allow) could not be removed (exit ${rc}: ${first}); remove it with: sudo nft delete table inet tn_p2p_allow"
        return 2
    fi
    return 0
}

# fw_allow_leftovers -- rc 0 when anything of the P2P committee allowlist is on
# this host: a unit file, FW_ALLOW_DIR, the binary or the table.
fw_allow_leftovers() {
    local u f tables
    for u in "$FW_ALLOW_TIMER" "$FW_ALLOW_SYNC_SVC" "$FW_ALLOW_SVC"; do
        f="$(fw_allow_unit_path "$u")"
        [[ -e "$f" || -L "$f" ]] && return 0
    done
    [[ -e "$FW_ALLOW_DIR" || -L "$FW_ALLOW_DIR" ]] && return 0
    f="${TN_P2P_ALLOW_BIN:-${TN_ROOT_PREFIX:-}/usr/local/libexec/telcoin/tn-p2p-allow-sync}"
    [[ -e "$f" || -L "$f" ]] && return 0
    command -v nft >/dev/null 2>&1 || return 1
    tables="$(nft list tables 2>/dev/null)" || return 1
    grep -qx 'table inet tn_p2p_allow' <<< "$tables"
}

# fw_allow_off_unfinished -- rc 0 when P2P_COMMITTEE is on but its timer unit
# file is gone: on writes the units before it records P2P_COMMITTEE=on, and off
# removes the timer first and records P2P_COMMITTEE=off last, so that is an off
# that did not finish (stopped by KILL, .node-meta not writable, the tool's lock
# held). Only a rerun of off may act on it; nothing reinstalls the allowlist.
fw_allow_off_unfinished() {
    local mode f
    mode="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)" || return 1
    [[ "$mode" == "on" ]] || return 1
    f="$(fw_allow_unit_path "$FW_ALLOW_TIMER")"
    [[ ! -e "$f" && ! -L "$f" ]]
}

# fw_allow_off_unfinished_text -- the words for an unfinished off: whether the
# allowlist table is still loaded, is gone, or could not be checked (no nft, or
# nft could not list the tables), and the command that finishes the off.
fw_allow_off_unfinished_text() {
    local tables left="nft could not list the tables, so whether table inet tn_p2p_allow is still loaded was not checked"
    if command -v nft >/dev/null 2>&1 && tables="$(nft list tables 2>/dev/null)"; then
        if grep -qx 'table inet tn_p2p_allow' <<< "$tables"; then
            left="table inet tn_p2p_allow is still loaded, so the P2P ports drop every source it does not list"
        else
            left="the table is gone, so the P2P ports take what ufw admits"
        fi
    fi
    printf 'P2P committee mode is on in .node-meta, but a --p2p-committee off did not finish (the allowlist timer is gone; %s); finish it with: sudo bash %s/firewall-setup.sh --p2p-committee off' "$left" "$FW_CMD_DIR"
}

# fw_allow_discard -- undo what fw_committee_on did before its sync, which leaves
# no table and no unit: remove FW_ALLOW_DIR (a real directory, never a symlink)
# and the binary when this run installed it where there was none. A binary this
# run upgraded stays, so the host baseline is made again (fw_baseline_refresh).
# Never fails.
fw_allow_discard() {
    if [[ -d "$FW_ALLOW_DIR" && ! -L "$FW_ALLOW_DIR" ]]; then
        rm -rf -- "$FW_ALLOW_DIR" || true
    fi
    if [[ "$FW_ALLOW_BIN_CHANGED" == "new" ]] && rm -f -- "$TN_P2P_ALLOW_BIN"; then
        FW_ALLOW_BIN_CHANGED=""
    fi
    if [[ -n "$FW_ALLOW_BIN_CHANGED" ]]; then
        fw_baseline_refresh
    fi
    return 0
}

# fw_allow_uninstall [keep-binary] -- take the P2P committee allowlist off this
# host without running tn-p2p-allow-sync. The units go first
# (fw_allow_units_remove), so no timer run starts. Then, holding the tool's own
# lock (flock -w 30 on FW_ALLOW_DIR/lock, so a run in progress ends first), the
# table is deleted (absent is fine) and FW_ALLOW_DIR removed (a real directory,
# never a symlink); a table that cannot be deleted keeps FW_ALLOW_DIR, so the
# next run tries again. Without the lock (not free within 30 seconds, or a lock
# it cannot open) the table is deleted all the same and FW_ALLOW_DIR stays,
# so a held lock does not keep the allowlist loaded. Last
# TN_P2P_ALLOW_BIN, unless the argument is keep-binary. rc 0; 2 something stays
# (said): the lock was not free within 30 seconds, nft refused the delete,
# FW_ALLOW_DIR or its lock is a symlink, the lock is neither missing nor a
# regular file or cannot be opened, or a removal failed.
fw_allow_uninstall() {
    local keep="${1:-}" lock bin old_umask rc=0
    fw_allow_units_remove
    if [[ -L "$FW_ALLOW_DIR" ]]; then
        fw_error "${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"} is a symlink, so it was left in place; remove it by hand."
        fw_allow_table_delete || true
        rc=2
    elif [[ -d "$FW_ALLOW_DIR" ]]; then
        lock="${FW_ALLOW_DIR}/lock"
        # umask 077 creates a missing lock 0600, as the tool creates it. Only a
        # missing lock or a regular file is opened: a FIFO would block the open,
        # and a failed exec redirection prints a raw shell error (and ends the
        # script in POSIX mode).
        old_umask="$(umask)"
        umask 077
        if [[ -L "$lock" ]] || { [[ -e "$lock" ]] && [[ ! -f "$lock" ]]; } || ! { exec 8>>"$lock"; } 2>/dev/null; then
            umask "$old_umask"
            if fw_allow_table_delete; then
                fw_error "${lock#"${TN_ROOT_PREFIX:-}"} cannot be opened, so table inet tn_p2p_allow was deleted without the lock and ${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"} was left in place."
            else
                fw_error "${lock#"${TN_ROOT_PREFIX:-}"} cannot be opened, so ${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"} was left in place."
            fi
            rc=2
        else
            umask "$old_umask"
            if ! flock -w 30 8; then
                # The units are stopped already: the table goes without the lock,
                # so a held lock never leaves the allowlist dropping sources.
                if fw_allow_table_delete; then
                    fw_error "A tn-p2p-allow-sync run held ${lock#"${TN_ROOT_PREFIX:-}"} for 30 seconds, so table inet tn_p2p_allow was deleted without the lock and ${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"} was left in place; run this again once that run has ended."
                else
                    fw_error "A tn-p2p-allow-sync run held ${lock#"${TN_ROOT_PREFIX:-}"} for 30 seconds, so ${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"} was left in place; run this again once that run has ended."
                fi
                rc=2
            elif ! fw_allow_table_delete; then
                rc=2
            elif ! rm -rf -- "$FW_ALLOW_DIR"; then
                fw_error "${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"} could not be removed."
                rc=2
            fi
            flock -u 8 >/dev/null 2>&1 || true
            exec 8>&-
        fi
    else
        fw_allow_table_delete || rc=2
    fi
    if [[ "$keep" != "keep-binary" ]]; then
        bin="${TN_P2P_ALLOW_BIN:-${TN_ROOT_PREFIX:-}/usr/local/libexec/telcoin/tn-p2p-allow-sync}"
        if [[ -e "$bin" || -L "$bin" ]] && ! rm -f -- "$bin"; then
            fw_error "${bin#"${TN_ROOT_PREFIX:-}"} could not be removed."
            rc=2
        fi
    fi
    return "$rc"
}

# fw_committee_teardown NODES open|back [keep-binary] -- leave committee mode.
# The P2P ufw rules and the new-flow limit go to the non-committee path first
# (FW_COMMITTEE_ACTIVE=false), so P2P never goes without the filter that path
# uses: with open, the kill switch's way, every P2P port open to every source
# (fw_p2p_open, after fw_p2p_set_aside emptied this run's P2P source list); with
# back, the undo of an unfinished on, the rules from before it (fw_p2p_allow,
# which with a source list brings its per-source rules back and deletes the
# open rule); both only when a node is installed. Then fw_p2p_limit_sync, which
# without a source list brings the limit and its boot copy back, and
# fw_allow_uninstall. The allowlist goes even when a ufw rule failed: it only
# ever drops, so without it every port takes at least what it took with it. rc
# 0; 1 a ufw rule failed (said, with open by the caller from FW_P2P_OPEN_FAILED
# and FW_P2P_OPEN_LEFT; the allowlist is gone anyway, and P2P takes what ufw
# has); 2 fw_allow_uninstall left something (said).
fw_committee_teardown() {
    local nodes="$1" way="$2" keep="${3:-}" rc=0 urc=0
    FW_COMMITTEE_ACTIVE=false
    if [[ "$nodes" != "none" && "$way" == "open" ]]; then
        fw_p2p_open || rc=1
    elif [[ "$nodes" != "none" ]]; then
        fw_p2p_allow || rc=1
    fi
    fw_p2p_limit_sync "$nodes"
    fw_allow_uninstall "$keep" || urc=$?
    [[ "$urc" -eq 0 ]] || rc="$urc"
    return "$rc"
}

# fw_allow_undo_on NODES -- turn a committee mode that fw_committee_on did not
# finish off again (fw_committee_teardown back: the P2P rules from before the
# run), keeping a binary that was there before the run. rc as
# fw_committee_teardown.
fw_allow_undo_on() {
    local keep="keep-binary"
    if [[ "$FW_ALLOW_BIN_CHANGED" == "new" ]]; then
        keep=""
    fi
    fw_committee_teardown "$1" back "$keep"
}

# fw_allow_fresh LINE -- rc 0 when LINE, a tn-p2p-allow-sync sync line, says
# result=applied or result=unchanged, the two results of a run that loaded the
# allowlist; an exit 0 without one is a failed run, never a fresh one.
fw_allow_fresh() {
    local res
    res="$(fw_allow_word "${1:-}" result)" || return 1
    [[ "$res" == "applied" || "$res" == "unchanged" ]]
}

# fw_allow_summary LINE -- the words for a tn-p2p-allow-sync sync line
# (result=... epoch=N v4=N v6=N static=N floor=N keys=N ...): "epoch N: A IPv4
# and B IPv6 sources (K keys, F floor, S static)", the fields it lacks left out.
fw_allow_summary() {
    local line="$1" epoch v4 v6 st fl keys out
    epoch="$(fw_allow_word "$line" epoch)" || epoch=""
    v4="$(fw_allow_word "$line" v4)" || v4="?"
    v6="$(fw_allow_word "$line" v6)" || v6="?"
    st="$(fw_allow_word "$line" static)" || st="?"
    fl="$(fw_allow_word "$line" floor)" || fl="?"
    keys="$(fw_allow_word "$line" keys)" || keys="?"
    out="${v4} IPv4 and ${v6} IPv6 sources (${keys} keys, ${fl} floor, ${st} static)"
    if [[ -n "$epoch" ]]; then
        out="epoch ${epoch}: ${out}"
    fi
    printf '%s' "$out"
}

# fw_allow_reason_text TOKEN -- what a tn-p2p-allow-sync refusal or stale reason
# means for the operator.
fw_allow_reason_text() {
    case "${1:-}" in
        rpc-method-missing) printf 'this node release lacks tn_admissionSnapshot, or tn is not in its --http.api; update the node or add tn to --http.api' ;;
        empty-set) printf 'the snapshot lists no addresses beyond the floor and static list' ;;
        snapshot-version-*) printf 'the node serves a snapshot version this tool does not read (%s); update the scripts (update-scripts.sh)' "$1" ;;
        epoch-regressed) printf '%s' "the node reports an epoch below the one the allowlist was built from (epoch-regressed); it clears by itself once the node's tracked epoch is back at or above the applied one (after a startup record-sync replay); if it persists past 2 epochs, recover with --p2p-committee off, then --p2p-committee on" ;;
        state-invalid) printf 'tn-p2p-allow-sync cannot read its own state.json (state-invalid), so every sync fails; recover with --p2p-committee off, then --p2p-committee on' ;;
        rpc-unreachable) printf 'the node RPC does not answer on 127.0.0.1 (rpc-unreachable)' ;;
        "") printf 'the admission snapshot of the node is not authoritative' ;;
        *) printf 'the admission snapshot of the node is not authoritative (%s)' "$1" ;;
    esac
}

# fw_committee_on -- firewall-setup.sh --p2p-committee on. Refused with nothing
# changed (rc 1; 2 for an older library) unless a node is installed, ufw is
# active, FW_ALLOW_NFT (the nft the tool runs) is executable, nft is on PATH at
# an absolute path (the scripts' own nft calls), systemctl and flock are there,
# and the new-flow rate and burst and the P2P source list are valid; when
# P2P_COMMITTEE is on already it is a resync (fw_committee_sync; its rc, with a
# stale or busy sync or a kept floor 0 and an unfinished off 1). Under the update lock (fw_meta_lock): the pinned
# tn-p2p-allow-sync (fw_allow_bin_ensure), FW_ALLOW_DIR root 0700, its config
# and floor; then one
# `sync --require-authoritative --wait 30`, which loads the table and writes
# current.nft itself, or exits 1 and writes nothing (the snapshot is not
# authoritative; reason= on its stdout line says why), which is a refusal that
# removes FW_ALLOW_DIR and a binary this run installed again. An exit 0 must
# come with result=applied or result=unchanged on that line (fw_allow_fresh);
# without one the sync is a failed step, and a failed sync names the reason= the
# line gives.
# Then the units (written, the boot unit enabled, the timer enabled and started),
# FW_COMMITTEE_ACTIVE=true, the ufw P2P rules (fw_p2p_allow) and the new-flow
# limit (fw_p2p_limit_sync) for committee mode, P2P_COMMITTEE=on in .node-meta
# and the host baseline. A step after the sync that fails turns committee mode
# off again (fw_allow_undo_on), and from the sync until P2P_COMMITTEE=on is
# written a stop does the same (fw_allow_on_exit). Every return after the install
# makes the host baseline again when the binary this run installed or upgraded
# stays. rc 0 on; 1 refused, nothing changed; 2 a step failed and was undone; 3
# a step failed and undoing it did not finish (said, with the command that
# finishes it).
fw_committee_on() {
    local nodes nft_bin t mode out="" line="" l rc=0 why="" reason
    fw_committee_require_lib || return 2
    nodes="$(detect_installed_nodes)"
    if [[ "$nodes" == "none" ]]; then
        fw_error "No node is installed here, so P2P committee mode has nothing to protect; nothing was changed."
        return 1
    fi
    if ! ufw_active; then
        fw_error "ufw is not active; turn the firewall on first (sudo bash ${FW_CMD_DIR}/firewall-setup.sh --enable). Nothing was changed."
        return 1
    fi
    if ! fw_allow_nft_ok; then
        fw_error "The P2P committee allowlist needs ${FW_ALLOW_NFT} (the path tn-p2p-allow-sync runs); install the nftables package (sudo apt-get install nftables) and run this again. Nothing was changed."
        return 1
    fi
    nft_bin="$(command -v nft 2>/dev/null)" || nft_bin=""
    if [[ "$nft_bin" != /* ]]; then
        fw_error "nft is not on PATH (${nft_bin:-not found}), and firewall-setup.sh runs it from there; run this again with /usr/sbin on PATH. Nothing was changed."
        return 1
    fi
    for t in systemctl flock; do
        if ! command -v "$t" >/dev/null 2>&1; then
            fw_error "${t} is not installed, so P2P committee mode cannot be turned on; nothing was changed."
            return 1
        fi
    done
    fw_p2p_limit_load || return 1
    if ! fw_load_p2p_srcs; then
        fw_error "The P2P source list (P2P_ALLOW_FROM in .node-meta) is not usable; nothing was changed."
        return 1
    fi
    fw_meta_lock || return 1
    if ! mode="$(addon_meta_get P2P_COMMITTEE off)"; then
        return 1
    fi
    if [[ "$mode" == "on" ]]; then
        print_info "P2P committee mode is on already; syncing it."
        rc=0
        fw_committee_sync || rc=$?
        # a stale or busy sync, or one that kept the saved floor (said), keeps the
        # mode on; 3 is reserved for an undo that did not finish. An unfinished
        # off is a refusal (said, naming the rerun of off).
        case "$rc" in
            3|4) rc=0 ;;
            5) rc=1 ;;
        esac
        return "$rc"
    fi
    fw_allow_bin_ensure fw_baseline_say || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        fw_error "tn-p2p-allow-sync ${TN_P2P_ALLOW_VERSION} is not installed, so P2P committee mode was not turned on; nothing was changed."
        return "$rc"
    fi
    if ! _tn_root_layout_dir "$FW_ALLOW_DIR" root 0700; then
        fw_allow_discard
        fw_error "${FW_ALLOW_DIR#"${TN_ROOT_PREFIX:-}"} could not be made a root-only directory, so P2P committee mode was not turned on; nothing was changed."
        return 2
    fi
    if ! fw_allow_write_config || ! fw_allow_capture_floor; then
        fw_allow_discard
        fw_error "The P2P committee allowlist inputs could not be written, so P2P committee mode was not turned on; nothing was changed."
        return 2
    fi
    FW_ALLOW_INFLIGHT="on"
    out="$(fw_allow_run sync --require-authoritative --wait 30)" || rc=$?
    while IFS= read -r l; do
        case "$l" in
            result=*) line="$l" ;;
        esac
    done <<< "$out"
    reason="$(fw_allow_word "$line" reason)" || reason=""
    if [[ "$rc" -eq 1 ]]; then
        FW_ALLOW_INFLIGHT=""
        fw_allow_discard
        fw_error "P2P committee mode was not turned on: $(fw_allow_reason_text "$reason"). Nothing was changed."
        return 1
    fi
    if [[ "$rc" -ne 0 ]]; then
        why="tn-p2p-allow-sync sync failed (exit ${rc}${reason:+, reason=${reason}})"
    elif ! fw_allow_fresh "$line"; then
        why="tn-p2p-allow-sync sync exited 0 without a result=applied or result=unchanged line${reason:+ (reason=${reason})}"
    elif ! fw_allow_units_write || ! fw_allow_units_enable; then
        why="its units could not be set up"
    else
        FW_COMMITTEE_ACTIVE=true
        if ! fw_p2p_allow; then
            why="a ufw rule for the P2P ports could not be added"
        else
            fw_p2p_limit_sync "$nodes"
            if ! meta_set P2P_COMMITTEE on; then
                why="P2P_COMMITTEE=on could not be written to .node-meta"
            fi
        fi
    fi
    if [[ -n "$why" ]]; then
        # still in flight: a stop during the undo is undone again by fw_allow_on_exit.
        rc=0
        fw_allow_undo_on "$nodes" || rc=$?
        FW_ALLOW_INFLIGHT=""
        if [[ "$rc" -eq 0 ]]; then
            fw_error "P2P committee mode was not turned on: ${why}. It was turned off again; the P2P ufw rules and the new-flow limit are as they were."
            rc=2
        else
            fw_error "P2P committee mode was not turned on: ${why}, and turning it off again did not finish. Run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee off"
            rc=3
        fi
    else
        FW_ALLOW_INFLIGHT=""
        print_ok "P2P committee mode is on: only the sources the allowlist lists reach UDP $(fw_p2p_port_text) ($(fw_allow_summary "$line"))."
        print_info "${FW_ALLOW_TIMER} syncs it every 5 minutes; sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee off opens the P2P ports to every source again."
    fi
    fw_baseline_refresh
    return "$rc"
}

# fw_committee_sync [quiet] -- firewall-setup.sh --p2p-committee sync, and the
# resync hook of every writer of RPC_PORT, the P2P ports, P2P_ALLOW_FROM,
# bootstrap-peers.yaml or trusted-nodes.yaml. Under the update lock
# (fw_meta_lock; held already when a hook calls it): the pinned binary
# (fw_allow_bin_ensure: installed when it is missing or its --version differs; a
# failed install keeps the binary there is), FW_ALLOW_DIR root 0700 again, its
# config rewritten and the floor captured again, the units rewritten where their
# text differs (fw_allow_units_write)
# and enabled, then `sync --wait 30`, whose exit 0 counts only with
# result=applied or result=unchanged on its line (fw_allow_fresh). With quiet it
# is a no-op while P2P_COMMITTEE is off and says only what failed. While an off
# did not finish (fw_allow_off_unfinished) neither form installs or loads
# anything: that would bring back the allowlist the operator turned off, so it
# says what is left and that a rerun of off finishes it. After an
# install or upgrade of the binary the host baseline is made again on every
# return, whatever the steps after it did; with quiet the hook's caller makes it
# itself. A floor that would lose addresses is not captured (fw_allow_capture_floor
# keep): the sync goes on with the saved floor, and the run ends with rc 4 so the
# hooks can name --accept-floor-shrink. rc 0 fresh; 1 refused (off, the lock held
# elsewhere, P2P_COMMITTEE set twice); 2 a step failed (said, with the tool's
# reason= when it gave one); 3 the tool kept its last-good set (stale) or
# another run held its lock; 4 fresh, stale or busy with the saved floor kept
# (FW_FLOOR_KEPT; said); 5 refused because an off did not finish (said, naming
# the rerun of off).
fw_committee_sync() {
    local rc=0
    FW_ALLOW_BIN_CHANGED=""
    FW_FLOOR_KEPT=""
    fw_committee_sync_run "${1:-}" || rc=$?
    if [[ "${1:-}" != "quiet" && -n "$FW_ALLOW_BIN_CHANGED" ]]; then
        fw_baseline_refresh
    fi
    return "$rc"
}

# fw_committee_sync_run [quiet] -- the steps of fw_committee_sync, which makes the
# host baseline after them. rc as fw_committee_sync.
fw_committee_sync_run() {
    local quiet="${1:-}" mode out="" line="" l rc=0 reason
    if ! mode="$(addon_meta_get P2P_COMMITTEE off)"; then
        return 1
    fi
    if [[ "$mode" != "on" ]]; then
        if [[ "$quiet" == "quiet" ]]; then
            return 0
        fi
        fw_error "P2P committee mode is off; turn it on with: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee on"
        return 1
    fi
    fw_committee_require_lib || return 2
    fw_meta_lock || return 1
    if fw_allow_off_unfinished; then
        fw_error "The P2P committee allowlist was not installed or synced again: $(fw_allow_off_unfinished_text)"
        return 5
    fi
    fw_allow_bin_ensure fw_baseline_say || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        if [[ ! -x "$TN_P2P_ALLOW_BIN" ]]; then
            fw_error "tn-p2p-allow-sync is missing and could not be installed, so the P2P committee allowlist was not synced; the loaded table stays as it is."
            return 2
        fi
        print_warn "tn-p2p-allow-sync ${TN_P2P_ALLOW_VERSION} could not be installed; syncing with the installed binary."
    fi
    if ! _tn_root_layout_dir "$FW_ALLOW_DIR" root 0700 || ! fw_allow_write_config || ! fw_allow_capture_floor keep; then
        fw_error "The P2P committee allowlist inputs could not be written, so it was not synced; the loaded table stays as it is."
        return 2
    fi
    if ! fw_allow_units_write || ! fw_allow_units_enable; then
        fw_error "The P2P committee allowlist units could not be set up; the loaded table stays as it is."
        return 2
    fi
    rc=0
    out="$(fw_allow_run sync --wait 30)" || rc=$?
    while IFS= read -r l; do
        case "$l" in
            result=*) line="$l" ;;
        esac
    done <<< "$out"
    reason="$(fw_allow_word "$line" reason)" || reason=""
    case "$rc" in
        0)
            if ! fw_allow_fresh "$line"; then
                fw_error "tn-p2p-allow-sync sync exited 0 without a result=applied or result=unchanged line${reason:+ (reason=${reason})}; the P2P committee allowlist keeps the table it has loaded. See: journalctl -t tn-p2p-allow"
                return 2
            fi
            if [[ "$quiet" != "quiet" ]]; then
                print_ok "P2P committee allowlist $(fw_allow_word "$line" result): $(fw_allow_summary "$line")."
            fi
            [[ -z "$FW_FLOOR_KEPT" ]] || return 4
            return 0 ;;
        3)
            if [[ "$quiet" != "quiet" ]]; then
                print_warn "P2P committee allowlist kept its last-good set: $(fw_allow_reason_text "$reason")."
            fi
            [[ -z "$FW_FLOOR_KEPT" ]] || return 4
            return 3 ;;
        4)
            if [[ "$quiet" != "quiet" ]]; then
                print_warn "Another tn-p2p-allow-sync run held its lock for 30 seconds; ${FW_ALLOW_TIMER} syncs again within 5 minutes."
            fi
            [[ -z "$FW_FLOOR_KEPT" ]] || return 4
            return 3 ;;
    esac
    fw_error "tn-p2p-allow-sync sync failed (exit ${rc}${reason:+, reason=${reason}}); the P2P committee allowlist keeps the table it has loaded. See: journalctl -t tn-p2p-allow"
    return 2
}

# fw_committee_off -- firewall-setup.sh --p2p-committee off, the kill switch: the
# P2P ports open to every source, behind the new-flow limit, whatever the P2P
# source list holds, so a committee peer the allowlist admitted is never cut off
# (fw_p2p_set_aside records it as P2P_PER_SOURCE=off, which keeps the stored
# list out of ufw on later runs; fw_committee_teardown open: ufw and the
# new-flow limit first, then the units, the table, FW_ALLOW_DIR and the binary),
# then P2P_COMMITTEE=off in .node-meta and the host baseline. P2P_ALLOW_FROM
# stays for committee mode; --enable --p2p-from applies a list to ufw again. It
# never runs tn-p2p-allow-sync, so it also works with an older library. It
# removes the auto timer, its service, the runner, the engine copy and
# FW_AUTO_DIR with its two records (fw_auto_units_remove) unless auto itself
# runs it (FW_AUTO_INFLIGHT), so an operator's off holds until --p2p-committee
# auto is run again. Nothing to do when P2P_COMMITTEE is off and nothing of the
# allowlist is on the host.
# Until P2P_COMMITTEE=off is written a stop is finished by fw_allow_on_exit. A
# P2P_ALLOW_FROM it cannot use (an invalid entry, the key set twice) does not
# stop it, since it applies no list: the value stays as it is, and a warning
# says to correct it before a list or committee mode is asked for again. rc 0
# off; 1 refused, nothing changed (systemctl or flock missing, the new-flow rate
# or burst invalid, the update lock held elsewhere, P2P_COMMITTEE set twice); 3
# partly done (said; P2P_COMMITTEE stays as it was when the allowlist could not
# be removed or P2P_PER_SOURCE=off not written).
fw_committee_off() {
    local nodes mode t stored usable=true l left rc=0 arc=0
    for t in systemctl flock; do
        if ! command -v "$t" >/dev/null 2>&1; then
            fw_error "${t} is not installed, so P2P committee mode cannot be turned off here; nothing was changed."
            return 1
        fi
    done
    nodes="$(detect_installed_nodes)"
    fw_p2p_limit_load || return 1
    fw_meta_lock || return 1
    if ! mode="$(addon_meta_get P2P_COMMITTEE off)"; then
        return 1
    fi
    # An operator's off removes the auto timer, so the off holds until auto is
    # run again; auto's own off (FW_AUTO_INFLIGHT) keeps it.
    [[ "$FW_AUTO_INFLIGHT" == true ]] || fw_auto_units_remove
    if [[ "$mode" != "on" ]] && ! fw_allow_leftovers; then
        if [[ "$FW_AUTO_UNITS_REMOVED" == true ]]; then
            # The runner and the engine copy are in a directory the host
            # baseline covers, so the baseline is made again when one of them
            # went. The units and the record are not covered.
            if [[ "$FW_AUTO_COVERED_REMOVED" == true ]]; then
                fw_baseline_refresh
            fi
            print_info "P2P committee mode is off already; the auto timer was removed."
        else
            print_info "P2P committee mode is off already; nothing to do."
        fi
        return 0
    fi
    FW_ALLOW_INFLIGHT="off"
    # The stored P2P source list is set aside before any rule changes, so this
    # run and every later one keep the P2P ports open; a stop from here on is
    # finished by fw_allow_on_exit, which opens them too.
    fw_p2p_set_aside || arc=1
    fw_committee_teardown "$nodes" open || rc=$?
    # P2P_COMMITTEE=off only once the allowlist is gone and P2P_PER_SOURCE=off is
    # recorded, so a partial off still reads as on and the next run finishes it.
    if [[ "$rc" -ne 2 && "$arc" -ne 0 ]]; then
        rc=5
    elif [[ "$rc" -ne 2 ]] && ! meta_set P2P_COMMITTEE off; then
        rc=4
    fi
    FW_ALLOW_INFLIGHT=""
    fw_baseline_refresh
    if ! stored="$(addon_meta_get P2P_ALLOW_FROM 2>/dev/null)"; then
        stored=""
        usable=false
    elif [[ -n "$stored" ]] && ! fw_src_list "$stored" > /dev/null 2>&1; then
        usable=false
    fi
    case "$rc" in
        0)
            if [[ "$nodes" == "none" ]]; then
                print_ok "P2P committee mode is off."
                return 0
            fi
            print_ok "P2P committee mode is off: UDP $(fw_p2p_port_text) are open to every source."
            if [[ "$usable" != "true" ]]; then
                print_warn "P2P_ALLOW_FROM in .node-meta is not usable (an invalid entry, or the key set more than once). It stays as it is and no longer limits the P2P ports; per-source ufw rules of its entries can stay beside the open rules (sudo ufw status numbered). Correct it before you limit the P2P ports to a list or turn committee mode on again: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --enable --p2p-from <list>, or --enable --p2p-anywhere to drop it."
            elif [[ -n "$stored" ]]; then
                print_info "P2P_ALLOW_FROM (${stored}) stays in .node-meta for committee mode but is no longer applied to ufw, even where the P2P ports took only that list before committee mode was turned on. To limit them to a source list again, run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --enable --p2p-from ${stored}"
            else
                print_info "To limit them to a source list, run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --enable --p2p-from <list>"
            fi
            return 0 ;;
        1)
            if [[ -n "$FW_P2P_OPEN_FAILED" ]]; then
                fw_error "P2P committee mode is off and the allowlist is removed, but ufw allow failed for UDP ${FW_P2P_OPEN_FAILED// /, } (see above): such a port takes every source only if ufw had its open rule already (sudo ufw status), and it keeps the per-source rules of P2P_ALLOW_FROM. Fix ufw, then run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --enable"
            fi
            if [[ -n "$FW_P2P_OPEN_LEFT" ]]; then
                left=""
                while IFS= read -r l; do
                    [[ -n "$l" ]] || continue
                    left="${left:+${left}; }sudo ${l}"
                done <<< "$FW_P2P_OPEN_LEFT"
                fw_error "P2P committee mode is off and the allowlist is removed, but these per-source rules of P2P_ALLOW_FROM on ports open to every source could not be deleted; they admit no source the open rules do not. Delete them with: ${left}"
            fi
            if [[ -z "$FW_P2P_OPEN_FAILED$FW_P2P_OPEN_LEFT" ]]; then
                fw_error "P2P committee mode is off and the allowlist is removed, but a P2P ufw rule could not be changed (see above); run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --enable"
            fi ;;
        2)
            fw_error "P2P committee mode was only partly turned off (see above); P2P_COMMITTEE stays ${mode}. Fix that and run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee off" ;;
        5)
            fw_error "The P2P committee allowlist is removed and the P2P ports are open to every source, but P2P_PER_SOURCE=off could not be written to .node-meta, so P2P_COMMITTEE stays ${mode}; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee off" ;;
        *)
            fw_error "The P2P committee allowlist is removed, but P2P_COMMITTEE=off could not be written to .node-meta; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee off" ;;
    esac
    return 3
}

# fw_allow_unit_why SHOW -- SHOW is the output of `systemctl show -p Result -p
# ExecMainStatus` for FW_ALLOW_SYNC_SVC. When systemd's last run of the sync
# unit failed, print why in check-node.sh's words ("it exited with status <n>",
# "it was killed by signal <n>", "systemd result <r>"); rc 1 and nothing printed
# when it did not fail or systemd does not say. Exit 3 (stale) and 4 (busy) are
# the unit's SuccessExitStatus, so they count as success, as 0 does.
fw_allow_unit_why() {
    local ures ustat
    ures="$(fw_allow_kv Result "${1:-}")" || ures=""
    ustat="$(fw_allow_kv ExecMainStatus "${1:-}")" || ustat=""
    case "${ures}:${ustat}" in
        :*|success:*|exit-code:0|exit-code:3|exit-code:4) return 1 ;;
    esac
    case "$ures" in
        exit-code) printf 'it exited with status %s' "${ustat:-unknown}" ;;
        signal|core-dump) printf 'it was killed by signal %s' "${ustat:-unknown}" ;;
        *) printf 'systemd result %s' "$ures" ;;
    esac
}

# -----------------------------------------------------------------------------
# --p2p-committee auto: the mode follows the ConsensusRegistry
# -----------------------------------------------------------------------------
# fw_committee_auto reads the validator's status (node_stake_status on
# VALIDATOR_ADDRESS from .node-meta) and runs on or off to match
# (fw_auto_reconcile), then installs a root-owned copy of this script and its
# library, FW_AUTO_ENGINE (fw_auto_engine_install), the runner FW_AUTO_RUNNER
# and FW_AUTO_TIMER (fw_auto_units_install). The timer runs the runner as root;
# the runner checks one rule over the engine copy (real directories owned by
# uid 0 with no group or world write bit up to /, and nothing under it that is
# a symlink, owned by another uid or group- or world-writable) and runs that
# copy's `firewall-setup.sh --p2p-committee tick` (fw_committee_tick), which
# reconciles and records and never touches the copy, the runner or the units.
# The operator's checkout is never run as root, so its ownership does not matter.

# fw_auto_engine_files -- the files of this checkout the engine copy holds, one
# path per line relative to SCRIPT_DIR: this script, every lib/*.sh and
# lib/*.env it may source, and the release keys (lib/release-keys/*.asc) a tick
# needs to verify a tool download after an off removed the tool.
fw_auto_engine_files() {
    local f
    printf '%s\n' firewall-setup.sh
    for f in "${SCRIPT_DIR}"/lib/*.sh "${SCRIPT_DIR}"/lib/*.env "${SCRIPT_DIR}"/lib/release-keys/*.asc; do
        [[ -e "$f" ]] || continue
        printf '%s\n' "${f#"${SCRIPT_DIR}"/}"
    done
}

# fw_auto_tree_files DIR -- the regular files under DIR, relative to it, sorted.
fw_auto_tree_files() {
    local d="${1%/}" p
    find "$d" -type f -print 2>/dev/null | while IFS= read -r p; do printf '%s\n' "${p#"$d"/}"; done | sort
}

# fw_auto_tree_same A B -- rc 0 when the trees A and B hold the same file set
# with the same bytes (cmp), else 1 (also when one is missing).
fw_auto_tree_same() {
    local a="$1" b="$2" rel
    [[ -d "$a" && -d "$b" ]] || return 1
    [[ "$(fw_auto_tree_files "$a")" == "$(fw_auto_tree_files "$b")" ]] || return 1
    while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        cmp -s -- "${a}/${rel}" "${b}/${rel}" || return 1
    done <<< "$(fw_auto_tree_files "$a")"
    return 0
}

# fw_auto_engine_matches -- rc 0 when the engine copy holds exactly the files of
# fw_auto_engine_files with this checkout's bytes; else 1 (also when absent).
fw_auto_engine_matches() {
    local rel
    [[ -d "$FW_AUTO_ENGINE" && ! -L "$FW_AUTO_ENGINE" ]] || return 1
    [[ "$(fw_auto_engine_files | sort)" == "$(fw_auto_tree_files "$FW_AUTO_ENGINE")" ]] || return 1
    while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        cmp -s -- "${SCRIPT_DIR}/${rel}" "${FW_AUTO_ENGINE}/${rel}" || return 1
    done <<< "$(fw_auto_engine_files)"
    return 0
}

# fw_auto_engine_put SRC DEST MODE -- one file of the engine copy: install(1)
# as root, so the copy is root-owned with no chown. Tests stub it.
fw_auto_engine_put() {
    install -o root -g root -m "$3" -- "$1" "$2"
}

# fw_auto_engine_install -- build the engine copy in a temp tree beside
# FW_AUTO_ENGINE (mktemp -d under the libexec dir, which must pass
# tn_root_dir_ok; the same filesystem, as ui/install-ui.sh builds the UI) from
# the files of fw_auto_engine_files (regular files only, never a symlink), then
# move it over the old copy (the old tree aside, then removed). A byte-identical
# copy is left as it is. Sets FW_AUTO_ENGINE_CHANGED (true when a new copy went
# in) and FW_AUTO_ENGINE_WORD (installed, unchanged or "not installed"). rc 0;
# 2 refused or failed (said).
fw_auto_engine_install() {
    local dir="${FW_AUTO_ENGINE%/*}" rel src mode new old tmp
    FW_AUTO_ENGINE_CHANGED=false
    FW_AUTO_ENGINE_WORD="not installed"
    if [[ -L "$FW_AUTO_ENGINE" || ( -e "$FW_AUTO_ENGINE" && ! -d "$FW_AUTO_ENGINE" ) ]]; then
        fw_error "${FW_AUTO_ENGINE_PATH} is not a real directory, so the engine copy was not installed; remove it and run this again."
        return 2
    fi
    if [[ ! -d "$dir" || -L "$dir" ]] && ! _tn_root_layout_dir "$dir" root 0755 >/dev/null 2>&1; then
        fw_error "${FW_AUTO_ENGINE_PATH%/*} could not be made a root directory, so the engine copy was not installed."
        return 2
    fi
    if ! tn_root_dir_ok "$dir"; then
        fw_error "${FW_AUTO_ENGINE_PATH%/*} is not a root-owned directory with no group or world write bit, up to /, so the engine copy was not installed."
        return 2
    fi
    while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        src="${SCRIPT_DIR}/${rel}"
        if [[ ! -f "$src" || -L "$src" ]]; then
            fw_error "${src} is not a regular file, so the engine copy was not installed."
            return 2
        fi
    done <<< "$(fw_auto_engine_files)"
    for tmp in "${dir}"/.tn-p2p-committee-engine.*; do
        [[ -d "$tmp" && ! -L "$tmp" ]] || continue
        rm -rf -- "$tmp" 2>/dev/null || true
    done
    if ! new="$(mktemp -d "${dir}/.tn-p2p-committee-engine.XXXXXX" 2>/dev/null)"; then
        fw_error "A temporary directory could not be made under ${FW_AUTO_ENGINE_PATH%/*}, so the engine copy was not installed."
        return 2
    fi
    chmod 0755 -- "$new" 2>/dev/null || true
    while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        mode=0644
        [[ "$rel" != firewall-setup.sh ]] || mode=0755
        case "$rel" in
            */*) mkdir -p -m 0755 -- "${new}/${rel%/*}" 2>/dev/null || true ;;
        esac
        if ! fw_auto_engine_put "${SCRIPT_DIR}/${rel}" "${new}/${rel}" "$mode"; then
            rm -rf -- "$new" 2>/dev/null || true
            fw_error "${rel} could not be copied to ${FW_AUTO_ENGINE_PATH}, so the engine copy was not installed."
            return 2
        fi
    done <<< "$(fw_auto_engine_files)"
    if fw_auto_tree_same "$FW_AUTO_ENGINE" "$new"; then
        rm -rf -- "$new" 2>/dev/null || true
        FW_AUTO_ENGINE_WORD="unchanged"
        print_info "The engine copy ${FW_AUTO_ENGINE_PATH} is unchanged."
        return 0
    fi
    old="${dir}/.tn-p2p-committee-engine.old.$$"
    rm -rf -- "$old" 2>/dev/null || true
    if [[ -d "$FW_AUTO_ENGINE" ]] && ! mv -- "$FW_AUTO_ENGINE" "$old"; then
        rm -rf -- "$new" 2>/dev/null || true
        fw_error "The old engine copy ${FW_AUTO_ENGINE_PATH} could not be set aside, so the new one was not installed."
        return 2
    fi
    if ! mv -- "$new" "$FW_AUTO_ENGINE"; then
        [[ ! -d "$old" ]] || mv -- "$old" "$FW_AUTO_ENGINE" 2>/dev/null || true
        rm -rf -- "$new" 2>/dev/null || true
        fw_error "The engine copy could not be moved to ${FW_AUTO_ENGINE_PATH}, so it was not installed."
        return 2
    fi
    rm -rf -- "$old" 2>/dev/null || true
    FW_AUTO_ENGINE_CHANGED=true
    FW_AUTO_ENGINE_WORD="installed"
    print_ok "Engine copy installed: ${FW_AUTO_ENGINE_PATH}"
    return 0
}

# fw_auto_status_name STATUS -- one word for a ConsensusRegistry status
# (node_stake_status's first word): the record and the status line use it.
fw_auto_status_name() {
    case "${1:-}" in
        0) printf 'Undefined' ;;
        1) printf 'Staked' ;;
        2) printf 'PendingActivation' ;;
        3) printf 'Active' ;;
        4) printf 'PendingExit' ;;
        5) printf 'Exited' ;;
        6) printf 'Retired' ;;
        none) printf 'NoConsensusNFT' ;;
        *) printf '%s' "${1:-unknown}" ;;
    esac
}

# fw_auto_record NAME DID RC -- write one line "<utc time> NAME DID RC" to
# FW_AUTO_DIR/last (root 0644; FW_AUTO_DIR root 0755), the record
# --p2p-committee status prints. DID is on, off, none or tool-mismatch. A
# failure is a warning, never an error. rc 0.
fw_auto_record() {
    local line
    line="$(date -u +%Y-%m-%dT%H:%M:%SZ) ${1} ${2} ${3}"
    if [[ ! -d "$FW_AUTO_DIR" ]] && ! _tn_root_layout_dir "$FW_AUTO_DIR" root 0755 >/dev/null 2>&1; then
        print_warn "${FW_AUTO_DIR#"${TN_ROOT_PREFIX:-}"} could not be made, so this auto run was not recorded for --p2p-committee status."
        return 0
    fi
    if ! tn_write_root_file "${FW_AUTO_DIR}/last" 0644 <<< "$line"; then
        print_warn "${FW_AUTO_DIR#"${TN_ROOT_PREFIX:-}"}/last could not be written, so this auto run was not recorded for --p2p-committee status."
    fi
    return 0
}

# fw_auto_checkout_record -- write SCRIPT_DIR, the scripts checkout auto runs
# from, as one line to FW_AUTO_DIR/checkout (root 0644): a timer run of the
# engine copy reads it for the commands it prints (FW_CMD_DIR). Nothing is
# written from the engine copy itself, or when the file already holds this
# checkout. A checkout fw_auto_checkout_ok refuses is not recorded. Then, and
# when the record cannot be written, an older record is removed, so a timer run
# names ~/telcoin-node-scripts and not another checkout. When FW_AUTO_DIR
# cannot be made, it holds no record to remove. A failure is a warning, never
# an error. rc 0.
fw_auto_checkout_record() {
    local f="${FW_AUTO_DIR}/checkout"
    [[ "$SCRIPT_DIR" != "$FW_AUTO_ENGINE" ]] || return 0
    if ! fw_auto_checkout_ok "$SCRIPT_DIR"; then
        rm -f -- "$f" 2>/dev/null || true
        print_info "This checkout's path is not recorded for the timer's runs, so the commands they print name ~/telcoin-node-scripts instead. A recorded path holds only ASCII letters, digits and . _ / @ + -, at most 1024 characters."
        return 0
    fi
    [[ "$(fw_auto_checkout_read)" != "$SCRIPT_DIR" ]] || return 0
    if [[ ! -d "$FW_AUTO_DIR" ]] && ! _tn_root_layout_dir "$FW_AUTO_DIR" root 0755 >/dev/null 2>&1; then
        print_warn "${FW_AUTO_DIR#"${TN_ROOT_PREFIX:-}"} could not be made, so this checkout was not recorded for the commands the timer's runs print."
        return 0
    fi
    if ! tn_write_root_file "$f" 0644 <<< "$SCRIPT_DIR"; then
        rm -f -- "$f" 2>/dev/null || true
        print_warn "${FW_AUTO_DIR#"${TN_ROOT_PREFIX:-}"}/checkout could not be written, so this checkout was not recorded for the commands the timer's runs print."
    fi
    return 0
}

# fw_auto_runner_text -- FW_AUTO_RUNNER, the script FW_AUTO_SVC runs as root.
# It knows no checkout. It checks one rule over FW_AUTO_ENGINE_PATH: the
# directory and every parent up to / are real directories owned by uid 0 with
# no group or world write bit, and nothing under it is a symlink, owned by
# another uid, or group- or world-writable (the shape of vpn_check_node_cmd). A
# failure prints one line to stderr and exits 1. --check runs the rule alone
# (exit 0 or 1); with no argument a pass execs the copy's
# `firewall-setup.sh --p2p-committee tick`.
fw_auto_runner_text() {
    printf '%s\n' \
        '#!/bin/bash' \
        "# Written by firewall-setup.sh: ${FW_AUTO_SVC} runs this. It checks that the" \
        '# engine copy below is root-owned, with no group or world write bit and no' \
        '# symlink, up to /, then runs its firewall-setup.sh --p2p-committee tick.' \
        '# --check runs the check alone. A copy that fails the check is not run.' \
        'set -u' \
        "dir='${FW_AUTO_ENGINE_PATH}'" \
        'fix="run firewall-setup.sh --p2p-committee auto from the scripts checkout"' \
        'refuse() {' \
        '    echo "tn-p2p-committee-auto: $1, so --p2p-committee tick was not run; $fix" >&2' \
        '    return 1' \
        '}' \
        'check() {' \
        '    local p st bad' \
        '    p="$dir"' \
        '    while :; do' \
        '        if [ -L "$p" ] || [ ! -d "$p" ]; then refuse "$p is not a real directory"; return 1; fi' \
        '        st="$(stat -c '"'"'%u %a'"'"' -- "$p" 2>/dev/null)" || st=""' \
        '        case "$st" in' \
        '            "0 "*) ;;' \
        '            *) refuse "$p is not root-owned"; return 1 ;;' \
        '        esac' \
        '        case "${st##* }" in' \
        '            *[2367]?|*[2367]) refuse "$p is group- or world-writable"; return 1 ;;' \
        '        esac' \
        '        [ "$p" != / ] || break' \
        '        p="${p%/*}"' \
        '        [ -n "$p" ] || p=/' \
        '    done' \
        '    bad="$(find "$dir" -mindepth 1 \( -type l -o ! -uid 0 -o -perm /022 \) -print 2>/dev/null | head -n 1)"' \
        '    if [ -n "$bad" ]; then refuse "$bad is a symlink, not root-owned, or group- or world-writable"; return 1; fi' \
        '    return 0' \
        '}' \
        'if [ "${1:-}" = --check ]; then' \
        '    check' \
        '    exit $?' \
        'fi' \
        'check || exit 1' \
        'exec /bin/bash "$dir/firewall-setup.sh" --p2p-committee tick'
}

# fw_auto_runner_check -- the installed runner's --check; its one stderr line,
# when it refuses, is the output. rc as the runner. Tests stub it.
fw_auto_runner_check() {
    "$FW_AUTO_RUNNER" --check 2>&1 >/dev/null
}

# fw_auto_unit_service_text -- telcoin-p2p-committee.service: one run of the
# runner as root. No [Install]: the timer starts it.
fw_auto_unit_service_text() {
    printf '%s\n' \
        "# Written by firewall-setup.sh: runs ${FW_AUTO_RUNNER_PATH} once, which makes" \
        "# P2P committee mode follow the validator's ConsensusRegistry status." \
        '[Unit]' \
        'Description=Telcoin Network P2P committee mode follows the ConsensusRegistry' \
        'After=network-online.target' \
        'Wants=network-online.target' \
        '' \
        '[Service]' \
        'Type=oneshot' \
        '# Root-owned runner; it checks the ownership of the engine copy, then runs its firewall-setup.sh --p2p-committee tick.' \
        "ExecStart=${FW_AUTO_RUNNER_PATH}"
}

# fw_auto_unit_timer_text -- telcoin-p2p-committee.timer: a run five minutes
# after boot, then thirty minutes after each run, spread over two minutes. A
# registry status changes at an epoch boundary with hours of lead, so a short
# interval is not needed.
fw_auto_unit_timer_text() {
    printf '%s\n' \
        "# Written by firewall-setup.sh: starts ${FW_AUTO_SVC} five minutes after" \
        '# boot, then thirty minutes after each run.' \
        '[Unit]' \
        'Description=Telcoin Network P2P committee mode timer' \
        '' \
        '[Timer]' \
        'OnBootSec=5min' \
        'OnUnitActiveSec=30min' \
        'AccuracySec=1min' \
        'RandomizedDelaySec=2min' \
        "Unit=${FW_AUTO_SVC}" \
        '' \
        '[Install]' \
        'WantedBy=timers.target'
}

# fw_auto_units_install -- write the runner (root 0755, skipped when identical;
# FW_AUTO_RUNNER_CHANGED says when it was written), run its --check over the
# engine copy (fw_auto_runner_check), then the service and the timer
# (fw_allow_unit_put), daemon-reload when a unit was written, then enable and
# start the timer. rc 0; 2 a write, the check, the reload or systemctl failed
# (said).
fw_auto_units_install() {
    local dir="${FW_AUTO_RUNNER%/*}" text err=""
    FW_ALLOW_UNITS_CHANGED=false
    FW_AUTO_RUNNER_CHANGED=false
    if [[ ! -d "$dir" ]] && ! _tn_root_layout_dir "$dir" root 0755 >/dev/null 2>&1; then
        fw_error "${FW_AUTO_RUNNER_PATH%/*} could not be made a root directory, so the P2P committee auto timer was not installed."
        return 2
    fi
    text="$(fw_auto_runner_text)"
    if [[ ! -f "$FW_AUTO_RUNNER" || -L "$FW_AUTO_RUNNER" || "$(cat -- "$FW_AUTO_RUNNER" 2>/dev/null)" != "$text" ]]; then
        if ! tn_write_root_file "$FW_AUTO_RUNNER" 0755 <<< "$text"; then
            fw_error "${FW_AUTO_RUNNER_PATH} could not be written, so the P2P committee auto timer was not installed."
            return 2
        fi
        FW_AUTO_RUNNER_CHANGED=true
    fi
    if ! err="$(fw_auto_runner_check)"; then
        fw_error "${FW_AUTO_RUNNER_PATH} --check refused the engine copy${err:+ (${err})}, so the P2P committee auto timer was not installed."
        return 2
    fi
    fw_allow_unit_put "$FW_AUTO_SVC" "$(fw_auto_unit_service_text)" || return 2
    fw_allow_unit_put "$FW_AUTO_TIMER" "$(fw_auto_unit_timer_text)" || return 2
    if [[ "$FW_ALLOW_UNITS_CHANGED" == "true" ]] && ! systemctl daemon-reload >/dev/null 2>&1; then
        fw_error "systemctl daemon-reload failed after the P2P committee auto units were written."
        return 2
    fi
    if ! systemctl enable --now "$FW_AUTO_TIMER" >/dev/null 2>&1; then
        fw_error "systemctl could not enable and start ${FW_AUTO_TIMER}."
        return 2
    fi
    return 0
}

# fw_auto_units_remove -- stop the timer (disable --now) and the service (stop;
# it has no [Install]) and remove their unit files, daemon-reload when one was
# there, then remove the runner, the engine copy and FW_AUTO_DIR (real
# directories only). Sets FW_AUTO_UNITS_REMOVED=true when anything was removed,
# and FW_AUTO_COVERED_REMOVED=true when the runner or the engine copy was (they
# are in a directory the host baseline covers; the units and FW_AUTO_DIR are
# not). Never fails.
fw_auto_units_remove() {
    local u f any=false covered=false
    FW_AUTO_UNITS_REMOVED=false
    FW_AUTO_COVERED_REMOVED=false
    for u in "$FW_AUTO_TIMER" "$FW_AUTO_SVC"; do
        f="$(fw_allow_unit_path "$u")"
        [[ -e "$f" || -L "$f" ]] || continue
        any=true
        if [[ "$u" == "$FW_AUTO_SVC" ]]; then
            systemctl stop "$u" >/dev/null 2>&1 || true
        else
            systemctl disable --now "$u" >/dev/null 2>&1 || true
        fi
        rm -f -- "$f" || true
        print_ok "Removed ${f#"${TN_ROOT_PREFIX:-}"}"
    done
    if [[ "$any" == "true" ]]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    if [[ -e "$FW_AUTO_RUNNER" || -L "$FW_AUTO_RUNNER" ]]; then
        rm -f -- "$FW_AUTO_RUNNER" || true
        print_ok "Removed ${FW_AUTO_RUNNER_PATH}"
        any=true
        covered=true
    fi
    if [[ -d "$FW_AUTO_ENGINE" && ! -L "$FW_AUTO_ENGINE" ]]; then
        rm -rf -- "$FW_AUTO_ENGINE" || true
        print_ok "Removed ${FW_AUTO_ENGINE_PATH}"
        any=true
        covered=true
    fi
    if [[ -d "$FW_AUTO_DIR" && ! -L "$FW_AUTO_DIR" ]]; then
        rm -rf -- "$FW_AUTO_DIR" || true
        print_ok "Removed ${FW_AUTO_DIR#"${TN_ROOT_PREFIX:-}"}"
        any=true
    fi
    FW_AUTO_UNITS_REMOVED="$any"
    FW_AUTO_COVERED_REMOVED="$covered"
    return 0
}

# fw_auto_tool_mismatch -- rc 0 when the tool binary is installed and its
# --version is not the release lib/common.sh pins (FW_AUTO_TOOL_VERSION holds
# what it printed); 1 when it is absent or matches. A tick refuses to run on in
# that case: fw_allow_bin_ensure reinstalls the pin on any mismatch, so a stale
# engine copy would downgrade a tool upgraded by hand every thirty minutes. An
# auto run that leaves such a tool ends with rc 1 in place of 0
# (fw_committee_auto).
fw_auto_tool_mismatch() {
    local out
    FW_AUTO_TOOL_VERSION=""
    [[ -f "$TN_P2P_ALLOW_BIN" && ! -L "$TN_P2P_ALLOW_BIN" && -x "$TN_P2P_ALLOW_BIN" ]] || return 1
    out="$( (
        unset TN_BLS_PASSPHRASE 2>/dev/null || true
        _tn_exec_closed "$TN_P2P_ALLOW_BIN" --version
    ) < /dev/null 2>/dev/null )" || out=""
    if _tn_p2p_allow_version_ok "$out" "${TN_P2P_ALLOW_VERSION#v}" 2>/dev/null; then
        return 1
    fi
    # the first line only: a release prints its commit and target after it
    IFS= read -r FW_AUTO_TOOL_VERSION <<< "$out" || true
    FW_AUTO_TOOL_VERSION="${FW_AUTO_TOOL_VERSION:-no version}"
    return 0
}

# fw_auto_reconcile VERB -- the shared body of auto and tick (VERB names the
# verb in messages): read the validator's ConsensusRegistry status
# (node_stake_status on VALIDATOR_ADDRESS from .node-meta, over the local RPC)
# and run on (PendingActivation, Active, PendingExit) or off (Undefined, Staked,
# Exited, retired, no ConsensusNFT) to match; on is a resync when the mode is
# on, off does nothing when it is off. A status that cannot be read changes
# nothing, so the next run tries again. A tick that wants on while the
# installed tool is not the pin (fw_auto_tool_mismatch) changes nothing. Each
# run is recorded (fw_auto_record). Sets FW_AUTO_NAME (the record's status
# word; empty when refused before any read) and FW_AUTO_MODE_WORD (the mode
# after the run, or unchanged). rc 0 reconciled; 1 refused (no
# VALIDATOR_ADDRESS, or one that is not an address: nothing changed), the
# status unreadable, or the tool mismatch; 2 and 3 as on and off (2 also an
# older library).
fw_auto_reconcile() {
    local verb="${1:-auto}" addr line="" st name="" want="" did=none before="" after="" rc=0 arc=0 mrc=0
    FW_AUTO_NAME=""
    FW_AUTO_MODE_WORD="unchanged"
    addr="$(meta_get VALIDATOR_ADDRESS 2>/dev/null)" || mrc=$?
    if [[ "$mrc" -eq 2 ]]; then
        fw_error "VALIDATOR_ADDRESS is set more than once in .node-meta, so --p2p-committee ${verb} has nothing to follow; correct it, or use on or off by hand. Nothing was changed."
        return 1
    fi
    if [[ "$mrc" -ne 0 || -z "$addr" ]]; then
        fw_error "VALIDATOR_ADDRESS is not in .node-meta (prepare-stake.sh writes it), so --p2p-committee ${verb} has nothing to follow; use on or off by hand. Nothing was changed."
        return 1
    fi
    if ! declare -F node_stake_status >/dev/null 2>&1; then
        fw_error "lib/common.sh is older than this script (it lacks node_stake_status): run update-scripts.sh, then this again. Nothing was changed."
        return 2
    fi
    line="$(node_stake_status "$addr" 2>/dev/null)" || arc=$?
    st="${line%% *}"
    if [[ "$arc" -eq 0 ]]; then
        case "$st" in
            2|3|4) want=on ;;
            0|1|5|6|none) want=off ;;
        esac
    elif [[ "$arc" -eq 1 ]]; then
        fw_error "VALIDATOR_ADDRESS in .node-meta is not an address (${addr}), so --p2p-committee ${verb} has nothing to follow; correct it (prepare-stake.sh writes it), or use on or off by hand. Nothing was changed."
        return 1
    fi
    before="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)" || before=""
    if [[ -z "$want" ]]; then
        name="unreadable"
        fw_auto_record "$name" none 1
        fw_error "The validator's status could not be read from the ConsensusRegistry over the local RPC (${line:-no answer}); P2P committee mode stays as it is, and the next auto run tries again."
        rc=1
    elif [[ "$verb" == "tick" && "$want" == "on" ]] && fw_auto_tool_mismatch; then
        name="$(fw_auto_status_name "$st")"
        fw_auto_record "$name" tool-mismatch 1
        fw_error "The installed tn-p2p-allow-sync reports \"${FW_AUTO_TOOL_VERSION}\", not the pin ${TN_P2P_ALLOW_VERSION#v} of this engine copy, so this tick changed nothing; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee auto"
        rc=1
    else
        name="$(fw_auto_status_name "$st")"
        # set around on too: an on that fails undoes itself through off
        FW_AUTO_INFLIGHT=true
        if [[ "$want" == "on" ]]; then
            did=on
            fw_committee_on || rc=$?
        else
            did=off
            fw_committee_off || rc=$?
        fi
        FW_AUTO_INFLIGHT=""
        fw_auto_record "$name" "$did" "$rc"
    fi
    after="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)" || after=""
    if [[ "$before" != "$after" ]]; then
        FW_AUTO_MODE_WORD="$after"
    fi
    FW_AUTO_NAME="$name"
    return "$rc"
}

# fw_committee_tick -- firewall-setup.sh --p2p-committee tick, what the runner
# runs from the engine copy: fw_auto_reconcile and one summary line. It never
# installs the engine copy, the runner or the units. rc as fw_auto_reconcile.
fw_committee_tick() {
    local rc=0
    fw_auto_reconcile tick || rc=$?
    [[ -n "$FW_AUTO_NAME" ]] || return "$rc"
    if [[ "$rc" -eq 0 ]]; then
        print_ok "P2P committee tick: registry status ${FW_AUTO_NAME}; mode ${FW_AUTO_MODE_WORD}; exit ${rc}"
    else
        print_warn "P2P committee tick: registry status ${FW_AUTO_NAME}; mode ${FW_AUTO_MODE_WORD}; exit ${rc}"
    fi
    return "$rc"
}

# fw_committee_auto -- firewall-setup.sh --p2p-committee auto: fw_auto_reconcile,
# then the engine copy (fw_auto_engine_install), the record of this checkout
# for its messages (fw_auto_checkout_record), the runner, its --check and
# the units (fw_auto_units_install), which run tick every 30 minutes; the host
# baseline is refreshed when the copy or the runner changed. Then the installed
# tool is held to the pin (fw_auto_tool_mismatch), since a tick that wants on
# refuses any other version. One summary line ends the run. rc 0 reconciled,
# the copy and the timer installed; 1 refused (no VALIDATOR_ADDRESS, or one
# that is not an address: nothing changed), the status unreadable, the copy or
# the timer not installed, or the installed tool not the pin (said); 2 and 3 as
# on and off (2 also an older library), also when the tool is not the pin.
fw_committee_auto() {
    local rc=0 timer_word="not installed"
    FW_AUTO_ENGINE_WORD="not installed"
    FW_AUTO_ENGINE_CHANGED=false
    FW_AUTO_RUNNER_CHANGED=false
    fw_auto_reconcile auto || rc=$?
    [[ -n "$FW_AUTO_NAME" ]] || return "$rc"
    if fw_auto_engine_install && fw_auto_checkout_record && fw_auto_units_install; then
        timer_word="installed"
    else
        [[ "$rc" -ne 0 ]] || rc=1
    fi
    if [[ "$FW_AUTO_ENGINE_CHANGED" == "true" || "$FW_AUTO_RUNNER_CHANGED" == "true" ]]; then
        fw_baseline_refresh
    fi
    if fw_auto_tool_mismatch; then
        fw_error "The installed tn-p2p-allow-sync reports \"${FW_AUTO_TOOL_VERSION}\", not the pin ${TN_P2P_ALLOW_VERSION#v}, so the timer's runs will not turn P2P committee mode on or resync it until the tool is the pinned version; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee auto"
        [[ "$rc" -ne 0 ]] || rc=1
    fi
    if [[ "$rc" -eq 0 ]]; then
        print_ok "P2P committee auto: registry status ${FW_AUTO_NAME}; mode ${FW_AUTO_MODE_WORD}; engine ${FW_AUTO_ENGINE_WORD}; timer ${timer_word}; exit ${rc}"
    else
        print_warn "P2P committee auto: registry status ${FW_AUTO_NAME}; mode ${FW_AUTO_MODE_WORD}; engine ${FW_AUTO_ENGINE_WORD}; timer ${timer_word}; exit ${rc}"
    fi
    return "$rc"
}

# fw_auto_engine_report -- the status screen's engine line: whether the engine
# copy is there and matches this checkout (fw_auto_engine_matches); when not,
# the auto run that refreshes it. rc 0.
fw_auto_engine_report() {
    if [[ ! -d "$FW_AUTO_ENGINE" || -L "$FW_AUTO_ENGINE" ]]; then
        print_warn "Engine: ${FW_AUTO_ENGINE_PATH} is not installed; run sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee auto"
    elif fw_auto_engine_matches; then
        print_ok "Engine: ${FW_AUTO_ENGINE_PATH} matches this checkout"
    else
        print_warn "Engine: the copy ${FW_AUTO_ENGINE_PATH} differs from this checkout: run sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee auto"
    fi
    return 0
}

# fw_auto_report -- the status screen's auto lines: whether FW_AUTO_TIMER is
# installed and what the last run (FW_AUTO_DIR/last) read and did, then the
# engine line (fw_auto_engine_report). rc 0.
fw_auto_report() {
    local f rec="${FW_AUTO_DIR}/last" d="" n="" did="" rc=""
    f="$(fw_allow_unit_path "$FW_AUTO_TIMER")"
    if [[ ! -e "$f" && ! -L "$f" ]]; then
        print_info "Auto: not installed (sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee auto follows the ConsensusRegistry)"
        return 0
    fi
    if [[ -f "$rec" && ! -L "$rec" ]]; then
        read -r d n did rc < "$rec" 2>/dev/null || true
    fi
    if [[ -z "$d" || -z "$n" ]]; then
        print_info "Auto: ${FW_AUTO_TIMER} installed; no run recorded yet"
    else
        if [[ "$did" == "none" || -z "$did" ]]; then
            did="unchanged"
        fi
        if [[ "$rc" == "0" ]]; then
            print_ok "Auto: ${FW_AUTO_TIMER} installed; last run ${d}: registry status ${n}, mode ${did}, exit ${rc}"
        else
            print_warn "Auto: ${FW_AUTO_TIMER} installed; last run ${d}: registry status ${n}, mode ${did}, exit ${rc:-?}"
        fi
    fi
    fw_auto_engine_report
    return 0
}

# fw_committee_report -- firewall-setup.sh --p2p-committee status: the mode's
# lines (fw_committee_mode_report), then the auto line (fw_auto_report). rc 0.
fw_committee_report() {
    fw_committee_mode_report
    fw_auto_report
    return 0
}

# fw_floor_report -- the floor in the status screen: its addresses (the floor file the
# tool wrote, bare addresses under a header) and, when the last capture kept the saved
# floor (FW_ALLOW_DIR/floor-notes, fw_floor_notes_sync), a warning that names the kept
# addresses, why they are there and the two ways to drop them. Never fails.
fw_floor_report() {
    local floor="${FW_ALLOW_DIR}/floor" notes="${FW_ALLOW_DIR}/floor-notes" list="" a kept=""
    if [[ -f "$floor" && ! -L "$floor" ]]; then
        while IFS= read -r a; do
            case "$a" in
                ''|'#'*) continue ;;
            esac
            list="${list:+${list} }${a}"
        done < "$floor"
        print_info "P2P committee allowlist floor: ${list:-no address} (bootstrap-peers.yaml, the genesis committee.yaml and trusted-nodes.yaml; a source that stops naming one keeps it until a sync with --accept-floor-shrink)"
    fi
    if [[ -f "$notes" && ! -L "$notes" ]]; then
        kept="$(grep -m1 '^KEPT=' "$notes" 2>/dev/null)" || kept=""
        kept="${kept#KEPT=}"
        [[ "$kept" =~ ^[A-Za-z0-9._:,-]*$ ]] || kept=""
        if [[ -n "$kept" ]]; then
            print_warn "P2P committee allowlist floor keeps ${kept//,/ }, which none of its source files names now (a validator or hub that left, or a data dir that is not mounted). If they left on purpose, drop them with: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync --accept-floor-shrink"
        fi
    fi
    return 0
}

# fw_committee_mode_report -- the status screen's lines for the P2P committee
# allowlist: off, an off that did not finish (fw_allow_off_unfinished: one error
# line naming the rerun of off, never sync), or on with what the tool reports.
# The tool's status file
# (FW_ALLOW_DIR/status) and `tn-p2p-allow-sync status`, which adds the live keys
# (LOADED, AGE_SECS, STALE, the counters), are read key by key (fw_allow_kv), the
# live answer first. As in check-node, rpc-method-missing, snapshot-version-*,
# epoch-regressed and state-invalid warn at once (they need the operator, or may
# take epochs to clear), and so do a failed last sync (RESULT=error, its
# STALE_REASON named) and, when the status names none, a failed last run of the
# sync unit (fw_allow_unit_why), both in check-node's words; any other reason
# once the tool reports STALE=true.
fw_committee_mode_report() {
    local mode text="" live="" st="${FW_ALLOW_DIR}/status" bin loaded age stale result reason since acc drop why
    local fix="sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync"
    if ! mode="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)"; then
        print_warn "P2P committee allowlist: unknown; P2P_COMMITTEE is set more than once in .node-meta"
        return 0
    fi
    if [[ "$mode" != "on" ]]; then
        print_info "P2P committee allowlist: off (sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee on turns it on)"
        if [[ "$(addon_meta_get P2P_PER_SOURCE on 2>/dev/null)" == "off" ]] && text="$(addon_meta_get P2P_ALLOW_FROM 2>/dev/null)" && [[ -n "$text" ]]; then
            print_info "P2P source list: P2P_ALLOW_FROM (${text}) feeds only the allowlist since --p2p-committee off, so the P2P ports stay open to every source; --enable --p2p-from applies a list to ufw again"
        fi
        return 0
    fi
    # An unfinished off: a sync would bring the allowlist back, so the lines
    # below, which name sync, would send the operator the wrong way.
    if fw_allow_off_unfinished; then
        print_error "P2P committee allowlist: $(fw_allow_off_unfinished_text)"
        return 0
    fi
    bin="${TN_P2P_ALLOW_BIN:-}"
    if [[ -n "$bin" && -f "$bin" && -x "$bin" ]] && declare -F _tn_exec_closed >/dev/null 2>&1; then
        live="$(fw_allow_run status 2>/dev/null)" || live=""
    else
        print_error "P2P committee allowlist: tn-p2p-allow-sync is missing; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync"
    fi
    if [[ -f "$st" && ! -L "$st" ]]; then
        text="$(cat -- "$st" 2>/dev/null)" || text=""
    fi
    text="${live}"$'\n'"${text}"
    loaded="$(fw_allow_kv LOADED "$text")" || loaded=""
    case "$loaded" in
        true)
            print_ok "P2P committee allowlist: on; table inet tn_p2p_allow holds $(fw_allow_kv ALLOWED_V4 "$text" || echo '?') IPv4 and $(fw_allow_kv ALLOWED_V6 "$text" || echo '?') IPv6 sources ($(fw_allow_kv KEYS "$text" || echo '?') keys, $(fw_allow_kv FLOOR "$text" || echo '?') floor), epoch $(fw_allow_kv EPOCH "$text" || echo '?')" ;;
        false)
            print_error "P2P committee allowlist: on, but table inet tn_p2p_allow is not loaded, so P2P is open to every source; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync" ;;
        *)
            print_warn "P2P committee allowlist: on; tn-p2p-allow-sync status did not say whether the table is loaded" ;;
    esac
    result="$(fw_allow_kv RESULT "$text")" || result=""
    age="$(fw_allow_kv AGE_SECS "$text")" || age=""
    stale="$(fw_allow_kv STALE "$text")" || stale=""
    if [[ -n "$result" || -n "$age" ]]; then
        print_info "Last sync: ${result:-unknown}${age:+; last good one ${age}s ago}"
    fi
    reason="$(fw_allow_kv STALE_REASON "$text")" || reason=""
    since="$(fw_allow_kv STALE_SINCE "$text")" || since=""
    case "${result}/${reason}" in
        */rpc-method-missing|*/snapshot-version-*|*/epoch-regressed|*/state-invalid)
            print_warn "P2P committee allowlist: $(fw_allow_reason_text "$reason"); the last-good set stays loaded" ;;
        error/*)
            why="$reason"
            [[ -z "$since" ]] || why="${why:+${why}, }failing since ${since}"
            print_warn "P2P committee allowlist: its last sync failed${why:+ (${why})}, so it keeps its last-good set until a sync succeeds; see journalctl -u ${FW_ALLOW_SYNC_SVC} -n 20, then run: ${fix}" ;;
        *)
            if [[ "$stale" == "true" ]]; then
                print_warn "P2P committee allowlist: stale${since:+ since ${since}}: $(fw_allow_reason_text "$reason"); the last-good set stays loaded"
            fi ;;
    esac
    # systemd's last run of the sync unit: a timer run can fail before the tool
    # writes a status (in the unit's sandbox, on an unsafe state dir, without
    # nft). A failed run the status names (RESULT=error) was said above.
    if [[ "$result" != "error" ]] \
        && why="$(fw_allow_unit_why "$(systemctl show -p Result -p ExecMainStatus "$FW_ALLOW_SYNC_SVC" < /dev/null 2>/dev/null)")"; then
        print_warn "P2P committee allowlist: the last run of ${FW_ALLOW_SYNC_SVC} failed (${why}), so the allowlist keeps its last-good set until a sync succeeds; see journalctl -u ${FW_ALLOW_SYNC_SVC} -n 20, then run: ${fix}"
    fi
    fw_floor_report
    acc="$(fw_allow_kv COUNTER_ACCEPT_PACKETS "$text")" || acc=""
    drop="$(fw_allow_kv COUNTER_DROP_PACKETS "$text")" || drop=""
    if [[ -n "$acc" || -n "$drop" ]]; then
        print_info "P2P committee allowlist counters: ${acc:-?} packets accepted from listed sources, ${drop:-?} dropped from others"
    fi
    if systemctl is-enabled "$FW_ALLOW_TIMER" >/dev/null 2>&1 && systemctl is-active "$FW_ALLOW_TIMER" >/dev/null 2>&1; then
        print_ok "P2P committee allowlist sync: ${FW_ALLOW_TIMER} enabled and active"
    else
        print_warn "P2P committee allowlist sync: ${FW_ALLOW_TIMER} is not enabled and active, so the allowlist no longer follows the committee; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync"
    fi
    if ! systemctl is-enabled "$FW_ALLOW_SVC" >/dev/null 2>&1; then
        print_warn "P2P committee allowlist at boot: ${FW_ALLOW_SVC} is not enabled, so a reboot would not load it; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync"
    fi
    return 0
}

# fw_allow_on_exit RC -- the run is ending (exit RC) while fw_committee_on or
# fw_committee_off was changing the mode (FW_ALLOW_INFLIGHT). An unfinished on
# is undone (fw_allow_undo_on), unless P2P_COMMITTEE=on was written already; an
# unfinished off is finished (fw_p2p_set_aside, fw_committee_teardown open,
# P2P_COMMITTEE=off). Then the
# host baseline, when the binary, the new-flow limit or the mode changed.
# Reported with fw_error either way. Never fails.
fw_allow_on_exit() {
    local rc="$1" what="$FW_ALLOW_INFLIGHT" nodes mode urc=0 arc=0 refresh=true
    FW_ALLOW_INFLIGHT=""
    nodes="$(detect_installed_nodes)"
    case "$what" in
        on)
            mode="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)" || mode=""
            if [[ "$mode" == "on" ]]; then
                fw_error "Stopped (exit ${rc}) after P2P committee mode was turned on; check it with: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee sync"
            elif fw_allow_undo_on "$nodes" >/dev/null 2>&1; then
                if [[ "$FW_ALLOW_BIN_CHANGED" != "upgraded" && "$FW_LIMIT_CHANGED" != "true" ]]; then
                    refresh=false
                fi
                fw_error "Stopped (exit ${rc}) while P2P committee mode was being turned on; it was turned off again, and the P2P ufw rules and the new-flow limit are as they were."
            else
                fw_error "Stopped (exit ${rc}) while P2P committee mode was being turned on, and turning it off again did not finish; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee off"
            fi ;;
        off)
            fw_p2p_set_aside >/dev/null 2>&1 || arc=1
            fw_committee_teardown "$nodes" open >/dev/null 2>&1 || urc=$?
            if [[ "$urc" -ne 2 && "$arc" -eq 0 ]] && meta_set P2P_COMMITTEE off >/dev/null 2>&1; then
                fw_error "Stopped (exit ${rc}) while P2P committee mode was being turned off; the removal was finished."
            else
                fw_error "Stopped (exit ${rc}) while P2P committee mode was being turned off, and the removal did not finish; run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --p2p-committee off"
            fi ;;
        *)
            return 0 ;;
    esac
    if [[ "$refresh" == "true" ]]; then
        fw_baseline_refresh >/dev/null 2>&1 || true
    fi
    return 0
}

# fw_on_gce -- 0 on a Google Compute Engine VM (DMI product name), where IAP TCP
# forwarding is the console SSH path.
fw_on_gce() {
    grep -qi "Google Compute Engine" "${TN_ROOT_PREFIX:-}/sys/class/dmi/id/product_name" 2>/dev/null
}

# fw_sshd_bin -- the sshd binary, or nothing.
fw_sshd_bin() {
    if command -v sshd >/dev/null 2>&1; then
        command -v sshd
    elif [[ -x /usr/sbin/sshd ]]; then
        printf '%s\n' /usr/sbin/sshd
    fi
}

# fw_ssh_ports -- the ports sshd listens on, one per line: `sshd -T` (the
# effective configuration), else the Port lines of sshd_config, else 22. rc 1 when
# a value is not a port 1-65535.
fw_ssh_ports() {
    local bin out ports="" p
    bin="$(fw_sshd_bin)"
    if [[ -n "$bin" ]] && out="$("$bin" -T 2>/dev/null)"; then
        ports="$(awk 'tolower($1) == "port" { print $2 }' <<< "$out")"
    fi
    [[ -n "$ports" ]] || ports="$(get_ssh_port)"
    [[ -n "$ports" ]] || ports=22
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        fw_port_ok "$p" || return 1
        printf '%s\n' "$p"
    done <<< "$(printf '%s\n' "$ports" | sort -un)"
}

# fw_gw_upstream_guard RESET -- refuse (fw_error, rc 1) a run that would leave the
# node's wildcard binds without their guard. While .node-meta GATEWAY_UPSTREAM is
# set (edit-config.sh --set gateway_upstream), the node's RPC and health listener
# are bound to every interface for those worker gateways, and only the ufw rules
# of GATEWAY_ALLOW_FROM under the default-deny policy keep everyone else out. So
# --reset is refused (it turns ufw off while it re-applies the rules), and so is
# a --gateway-from list, or none, that leaves out a host GATEWAY_UPSTREAM names
# (compared as ufw compares sources, fw_src_in). A plain --enable re-applies the
# stored list and passes. Run once FW_GW_SRCS is filled. rc 0 otherwise.
fw_gw_upstream_guard() {
    local do_reset="${1:-}" up u miss="" list reset=false
    [[ "$FW_GW_ONLY" != "true" ]] || return 0
    [[ "$do_reset" == "--reset" || "$do_reset" == "reset" ]] && reset=true
    [[ "$reset" == "true" || -n "$FW_GW_FROM" || "$FW_GW_NONE" == "true" ]] || return 0
    if ! up="$(addon_meta_get GATEWAY_UPSTREAM 2>/dev/null)"; then
        fw_error "GATEWAY_UPSTREAM is set more than once in .node-meta; remove the extra lines and run this again. Nothing was changed."
        return 1
    fi
    up="${up//[[:space:]]/}"
    [[ -n "$up" ]] || return 0
    if [[ "$reset" == "true" ]]; then
        list="$(printf '%s\n' ${FW_GW_SRCS[@]+"${FW_GW_SRCS[@]}"} | paste -sd, -)"
        fw_error "--reset is refused while GATEWAY_UPSTREAM is set (${up}): a reset turns ufw off while it re-applies the rules, and the node's RPC and health listener are bound to every interface for that worker gateway. Run instead, in order: sudo bash ${FW_CMD_DIR}/edit-config.sh --set gateway_upstream=off; sudo bash ${FW_CMD_DIR}/firewall-setup.sh --reset; sudo bash ${FW_CMD_DIR}/firewall-setup.sh --enable --gateway-from ${list:-<list>}; sudo bash ${FW_CMD_DIR}/edit-config.sh --set gateway_upstream=${up}. A plain --enable is allowed. Nothing was changed."
        return 1
    fi
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        fw_src_in "$u" ${FW_GW_SRCS[@]+"${FW_GW_SRCS[@]}"} || miss="${miss:+${miss},}${u}"
    done <<< "$(printf '%s\n' "$up" | tr ',' '\n')"
    [[ -n "$miss" ]] || return 0
    fw_error "GATEWAY_UPSTREAM in .node-meta names ${miss}: the node's RPC and health listener are bound to every interface for that worker gateway, and this run would delete its rules. First run: sudo bash ${FW_CMD_DIR}/edit-config.sh --set gateway_upstream=off (or =<a new upstream list>), then this again. Nothing was changed."
    return 1
}

# fw_preflight -- check everything apply_recommended_firewall needs before it
# changes anything: ufw present, sshd ports valid, SSH, P2P and worker gateway
# source lists valid (--gateway-from only with a node here, and with a gateway
# list the node RPC port valid), the stored health sources valid on testnet,
# every P2P port valid, and on mainnet an SSH source list (or --ssh-anywhere).
# Fills FW_SSH_PORTS, FW_SSH_SRCS, FW_P2P_SRCS, FW_GW_SRCS and FW_GW_RPC_PORT, and
# sets FW_COMMITTEE_ACTIVE from P2P_COMMITTEE in .node-meta (refused when the key
# is set more than once). With GATEWAY_UPSTREAM set, a reset and a gateway list
# that drops an upstream host are refused (fw_gw_upstream_guard). RESET is
# apply_recommended_firewall's argument. rc 1 with an error (fw_error) when
# anything is wrong.
fw_preflight() {
    local do_reset="${1:-}" list s port label rc
    if ! command -v ufw >/dev/null 2>&1; then
        fw_error "ufw is not installed; nothing was changed."
        return 1
    fi
    if ! s="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)"; then
        fw_error "P2P_COMMITTEE is set more than once in .node-meta; remove the extra lines and run this again. Nothing was changed."
        return 1
    fi
    FW_COMMITTEE_ACTIVE=false
    if [[ "$s" == "on" ]]; then
        FW_COMMITTEE_ACTIVE=true
    fi
    if ! list="$(fw_ssh_ports)"; then
        fw_error "sshd reports a listen port outside 1-65535; nothing was changed."
        return 1
    fi
    FW_SSH_PORTS=()
    while IFS= read -r s; do
        [[ -n "$s" ]] && FW_SSH_PORTS+=("$s")
    done <<< "$list"
    if ! list="$(fw_sources ssh)"; then
        fw_error "The SSH source list is not usable; nothing was changed."
        return 1
    fi
    FW_SSH_SRCS=()
    while IFS= read -r s; do
        [[ -n "$s" ]] && FW_SSH_SRCS+=("$s")
    done <<< "$list"
    FW_P2P_LOADED=false
    if ! fw_load_p2p_srcs; then
        fw_error "The P2P source list is not usable; nothing was changed."
        return 1
    fi
    # The worker gateway sources: --gateway-from needs a node here (tn_gateway_from_list
    # rc 1 = no node), and their rules need the node's RPC port.
    if [[ -n "$FW_GW_FROM" || "$FW_GW_NONE" == "true" ]]; then
        rc=0
        tn_gateway_from_list >/dev/null 2>&1 || rc=$?
        if [[ "$rc" -eq 1 ]]; then
            fw_error "--gateway-from needs a node installed on this server (there is no .node-meta); nothing was changed."
            return 1
        fi
    fi
    if ! list="$(fw_sources gw)"; then
        fw_error "The worker gateway source list is not usable; nothing was changed."
        return 1
    fi
    FW_GW_SRCS=()
    while IFS= read -r s; do
        [[ -n "$s" ]] && FW_GW_SRCS+=("$s")
    done <<< "$list"
    FW_GW_RPC_PORT=""
    if [[ ${#FW_GW_SRCS[@]} -gt 0 || -n "$FW_GW_FROM" || "$FW_GW_NONE" == "true" ]]; then
        if ! FW_GW_RPC_PORT="$(fw_gw_rpc_port)"; then
            fw_error "The node RPC port (RPC_PORT in .node-meta) is set more than once or is not 1-65535; nothing was changed."
            return 1
        fi
    fi
    fw_gw_upstream_guard "$do_reset" || return 1
    FW_SSH_STALE=()
    FW_P2P_STALE=()
    FW_GW_STALE=()
    while IFS= read -r s; do
        [[ -n "$s" ]] && FW_SSH_STALE+=("$s")
    done <<< "$(fw_stale_sources ssh)"
    while IFS= read -r s; do
        [[ -n "$s" ]] && FW_P2P_STALE+=("$s")
    done <<< "$(fw_stale_sources p2p)"
    while IFS= read -r s; do
        [[ -n "$s" ]] && FW_GW_STALE+=("$s")
    done <<< "$(fw_stale_sources gw)"
    if [[ "${NETWORK:-}" == "mainnet" && ${#FW_SSH_SRCS[@]} -eq 0 && "$FW_SSH_ANYWHERE" != "true" ]]; then
        fw_error "Mainnet: give the SSH sources with --ssh-from CIDR[,CIDR] (or --ssh-anywhere to keep SSH open to every address); nothing was changed."
        return 1
    fi
    if is_testnet_like; then
        if ! list="$(kuma_extra_list)"; then
            fw_error "KUMA_EXTRA_SRC cannot be read; nothing was changed."
            return 1
        fi
        local -a extras=()
        read -r -a extras <<< "$list" || true
        for s in ${extras[@]+"${extras[@]}"}; do
            if ! validate_health_src "$s"; then
                fw_error "KUMA_EXTRA_SRC holds '${s}', which is not an address or a CIDR of /8 or narrower; remove it (Manage node ports) first. Nothing was changed."
                return 1
            fi
        done
    fi
    while read -r port label; do
        [[ -n "$port" ]] || continue
        if ! fw_port_ok "$port"; then
            fw_error "The ${label} P2P port '${port}' is not 1-65535; nothing was changed."
            return 1
        fi
    done < <(fw_p2p_ports)
    fw_p2p_limit_load || return 1
    return 0
}

# fw_snapshot -- copy ufw's rule files, ufw.conf and /etc/default/ufw into a new
# root-only directory (mktemp -d under TN_FW_SNAP_PARENT, default /run) and set
# FW_SNAP to its path, in this shell, so fw_on_exit can see it. rc 1 when the
# copy fails (FW_SNAP empty, nothing left behind).
fw_snapshot() {
    local f
    FW_SNAP="$(mktemp -d "${TN_FW_SNAP_PARENT:-/run}/tn-fw.XXXXXX")" || { FW_SNAP=""; return 1; }
    for f in "$FW_UFW_DIR"/*.rules "$FW_UFW_DIR"/ufw.conf; do
        [[ -f "$f" ]] || continue
        cp -p -- "$f" "$FW_SNAP/" || { fw_snapshot_drop; return 1; }
    done
    if [[ -f "$FW_UFW_DEFAULT" ]]; then
        cp -p -- "$FW_UFW_DEFAULT" "$FW_SNAP/default-ufw" || { fw_snapshot_drop; return 1; }
    fi
    return 0
}

# fw_snapshot_drop -- remove the saved rule files (FW_SNAP) and forget them.
fw_snapshot_drop() {
    [[ -n "$FW_SNAP" ]] && rm -rf -- "$FW_SNAP"
    FW_SNAP=""
}

# fw_restore SNAPSHOT WAS_ACTIVE -- put the saved files back, then return ufw to
# the state it had: `ufw --force enable` (which reloads the restored rules) when it
# was active or the restored ufw.conf says ENABLED=yes, `ufw --force disable`
# otherwise. rc 1 when any step fails.
fw_restore() {
    local d="$1" was_active="$2" f rc=0
    for f in "$d"/*; do
        [[ -f "$f" ]] || continue
        if [[ "${f##*/}" == "default-ufw" ]]; then
            cp -p -- "$f" "$FW_UFW_DEFAULT" || rc=1
        else
            cp -p -- "$f" "$FW_UFW_DIR/" || rc=1
        fi
    done
    [[ "$rc" -eq 0 ]] || return 1
    if [[ "$was_active" == "true" ]] || grep -q '^ENABLED=yes' "$FW_UFW_DIR/ufw.conf" 2>/dev/null; then
        ufw --force enable >/dev/null 2>&1 || return 1
    else
        ufw --force disable >/dev/null 2>&1 || return 1
    fi
    return 0
}

# fw_error MSG -- report a failure: an error event in --json mode (fw_on_exit and the
# done event repeat it), an [ERROR] line otherwise.
fw_error() {
    if [[ "${JSON_MODE:-false}" == "true" ]]; then
        json_event error "$1"
    else
        print_error "$1"
    fi
}

# fw_try DESC CMD... -- run CMD with its output dropped. When it fails, report "DESC
# failed (exit N)." with fw_error and return N. apply_recommended_firewall runs every
# rule through this, so a rule that cannot be added stops it before
# `ufw --force enable`, whatever the errexit state of its caller.
fw_try() {
    local desc="$1" rc=0
    shift
    "$@" &>/dev/null || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        fw_error "${desc} failed (exit ${rc})."
    fi
    return "$rc"
}

# fw_lib_check -- warn when lib/common.sh is older than 1.6.0: without its
# node-info.yaml readers fw_p2p_ports finds the primary and worker 0 ports in the
# launch files only (else 49590 and 49594) and cannot see workers 1 and up. Called
# once per screen and once per --json run; prints nothing on a current library.
fw_lib_check() {
    if declare -F tn_node_info_field >/dev/null 2>&1 && declare -F tn_node_info_worker_ports >/dev/null 2>&1; then
        return 0
    fi
    print_warn "lib/common.sh ${COMMON_VERSION:-unknown} cannot read node-info.yaml, so only the primary and worker 0 P2P ports are checked (from the launch file, else ${DEFAULT_P2P_PORT} and ${DEFAULT_WORKER_PORT}). Run update-scripts.sh to update the library."
    return 0
}

# =============================================================================
# VIEW CURRENT STATUS
# =============================================================================

view_status() {
    print_header "Current Firewall Status"

    # UFW status
    print_step "Firewall (ufw)..."
    if ! ufw_installed; then
        print_warn "ufw is not installed"
    elif ufw_active; then
        print_ok "Firewall is active"
        local default_in
        # Real ufw verbose form: "Default: deny (incoming), allow (outgoing), ...". A
        # pattern that finds nothing must not end the script (set -e with pipefail).
        default_in=$(ufw status verbose 2>/dev/null | grep -oE '(deny|allow|reject) \(incoming\)' | awk '{print $1}' | head -1 || true)
        if [[ "$default_in" == "deny" ]]; then
            print_ok "Default inbound policy: deny (recommended)"
        else
            print_warn "Default inbound policy: ${default_in:-unknown} (recommend: deny)"
        fi
    else
        print_warn "Firewall is installed but NOT active"
    fi

    # Current rules
    echo ""
    print_step "Current firewall rules..."
    if ufw_active; then
        ufw status numbered 2>/dev/null | grep -v "^Status\|^To\|^--" | grep -v "^$" | \
            while IFS= read -r line; do
                print_info "$line"
            done
    else
        print_info "No active rules (firewall not enabled)"
    fi

    # SSH status
    echo ""
    print_step "SSH configuration..."
    local ssh_port password_auth root_login
    ssh_port=$(get_ssh_port)
    password_auth=$(get_ssh_password_auth)
    root_login=$(get_ssh_root_login)

    printf "  %-30s %s\n" "SSH port:" "$ssh_port"

    if [[ "$password_auth" == "no" ]]; then
        print_ok "Password authentication: disabled (keys only)"
    else
        print_warn "Password authentication: enabled (recommend: disable)"
    fi

    if [[ "$root_login" == "no" ]]; then
        print_ok "Root login: disabled"
    else
        print_warn "Root login: ${root_login} (recommend: disable)"
    fi

    # Check if SSH is open to world
    if ufw_active; then
        if ufw status 2>/dev/null | grep -q "${ssh_port}.*ALLOW.*Anywhere"; then
            print_warn "SSH (port ${ssh_port}) is open to the entire internet"
            print_info "Consider whitelisting specific IPs only"
        else
            print_ok "SSH access appears to be restricted"
        fi
    fi

    # Node ports
    echo ""
    print_step "Node ports..."
    local nodes
    nodes=$(detect_installed_nodes)

    if [[ "$nodes" == "none" ]]; then
        print_info "No Telcoin nodes detected on this server"
    else
        print_info "Installed node: ${nodes}"
        fw_lib_check
        echo ""

        # Every node binds its P2P listen ports at the initial epoch, and no new
        # networking is provisioned when a node joins the committee -- so a node
        # that stakes/activates behind a closed firewall is unreachable. The role is
        # decided on-chain, not here, so we expect these open on every install.
        local p2p port label what nworkers
        p2p="$(fw_p2p_ports)"
        nworkers="$(grep -c ' worker-' <<< "$p2p" || true)"
        print_info "Node P2P -- UDP $(fw_p2p_port_text /) required inbound for consensus"
        if ufw_active; then
            while read -r port label; do
                [[ -n "$port" ]] || continue
                what="$(fw_p2p_what "$label" "$nworkers")"
                if ufw_has_allow "$port" udp; then
                    print_ok "UDP ${port} is open (${what})"
                else
                    print_error "UDP ${port} (${what}) is CLOSED -- node will be unreachable for consensus P2P"
                fi
            done <<< "$p2p"
        fi
        fw_p2p_limit_report
        fw_committee_report

        # Uptime Kuma health monitoring is a testnet add-on (the Telcoin Association
        # monitor probes testnet and devnet nodes); on any other network the port
        # stays closed by design, so only an open one is worth a line (the worker
        # gateway sources below are the exception, unless the port is also open to
        # Anywhere).
        local gw_list gw_rpc gs
        gw_list="$(fw_sources gw 2>/dev/null)" || gw_list="unusable"
        echo ""
        if is_testnet_like; then
            print_info "Uptime Kuma health monitoring -- TCP ${UPTIME_KUMA_PORT}"
            if ufw_active; then
                case "$(kuma_rule_state)" in
                    restricted) print_ok    "TCP ${UPTIME_KUMA_PORT} $(kuma_restricted_desc)" ;;
                    anywhere)   print_warn  "TCP ${UPTIME_KUMA_PORT} open to Anywhere -- consider restricting to ${TN_KUMA_SRC} (menu: Manage node ports)" ;;
                    closed)     print_error "TCP ${UPTIME_KUMA_PORT} is CLOSED -- health monitoring will fail" ;;
                esac
            fi
        elif ufw_active && [[ "$(kuma_rule_state)" == "anywhere" ]]; then
            # Open to every address: worth the warning even with gateway sources.
            print_warn "Health port TCP ${UPTIME_KUMA_PORT} is open, although no monitor uses it on this network; Manage node ports (or --enable) closes it"
        elif [[ -n "$gw_list" && "$gw_list" != "unusable" ]]; then
            print_info "Health port TCP ${UPTIME_KUMA_PORT}: no monitor uses it on this network; only the worker gateway sources below reach it"
        elif ufw_active && [[ "$(kuma_rule_state)" != "closed" ]]; then
            print_warn "Health port TCP ${UPTIME_KUMA_PORT} is open, although no monitor uses it on this network; Manage node ports (or --enable) closes it"
        else
            print_info "Health port TCP ${UPTIME_KUMA_PORT} stays closed: health monitoring is a testnet-only add-on"
        fi

        # Worker gateways that forward to this node (GATEWAY_ALLOW_FROM): each source
        # reaches the node RPC port and the health port.
        if [[ "$gw_list" == "unusable" ]]; then
            echo ""
            print_warn "Worker gateway sources: GATEWAY_ALLOW_FROM in .node-meta is not usable (set more than once or an invalid entry); every enable refuses until it is fixed"
        elif [[ -n "$gw_list" ]]; then
            echo ""
            gw_rpc="$(fw_gw_rpc_port)" || gw_rpc=""
            print_info "Worker gateway sources -- TCP ${gw_rpc:-?} (RPC) and ${TN_KUMA_PORT} (health)"
            while IFS= read -r gs; do
                [[ -n "$gs" ]] || continue
                if [[ -z "$gw_rpc" ]]; then
                    print_warn "${gs}: the node RPC port (RPC_PORT in .node-meta) is not usable"
                elif ! ufw_active; then
                    print_info "${gs}: listed (ufw is inactive)"
                elif fw_gw_rule_present "$gs" "$gw_rpc" && fw_gw_rule_present "$gs" "$TN_KUMA_PORT"; then
                    print_ok "${gs}: TCP ${gw_rpc} and ${TN_KUMA_PORT} allowed"
                else
                    print_error "${gs}: TCP ${gw_rpc} or ${TN_KUMA_PORT} is not allowed -- the gateway cannot reach this node; run --enable"
                fi
            done <<< "$gw_list"
        fi
    fi

    # Expected configuration (desired-state) + drift -- only meaningful with ufw active.
    if ufw_active; then
        echo ""
        print_step "Expected configuration for this node..."
        local spec label source missing=0 unexpected=0
        while IFS=$'\t' read -r spec label source; do
            [[ -n "$spec" ]] || continue
            if fw_rule_satisfied "$spec"; then
                print_ok "${label} (${spec})"
            else
                print_warn "${label} (${spec}) -- MISSING (expected${source:+ from $source})"
                missing=$((missing+1))
            fi
        done < <(desired_firewall_rules)

        local ureason
        while IFS=$'\t' read -r spec ureason; do
            [[ -n "$spec" ]] || continue
            print_warn "Unexpected: ${spec} -- ${ureason}"
            unexpected=$((unexpected+1))
        done < <(fw_unexpected_rules)

        if (( missing == 0 && unexpected == 0 )); then
            print_ok "Firewall matches the expected configuration"
        else
            print_info "Drift detected -- re-run 'Enable recommended defaults' to reconcile (it keeps your custom rules)."
        fi
    fi

    # Current session IP
    echo ""
    local current_ip
    current_ip=$(get_current_ip)
    if [[ -n "$current_ip" ]]; then
        print_info "Your current session IP: ${current_ip}"
        print_info "Make sure this IP is whitelisted before restricting SSH access"
    fi

    echo ""
    read -r -p "  Press Enter to return to menu..."
}

# =============================================================================
# ENABLE FIREWALL WITH RECOMMENDED DEFAULTS
# =============================================================================

# apply_recommended_firewall [--reset] — stage the lockout-safe ruleset and enable
# ufw, with NO prompt. Shared by the interactive enable_firewall, `--enable`,
# `--reset` and `--json --enable`.
#
# Before anything changes, fw_preflight checks every input (ufw present, sshd
# ports from `sshd -T`, the SSH and P2P source lists, the stored health sources,
# the P2P ports; on mainnet an SSH source list or --ssh-anywhere); a failure
# there is rc 1 with nothing changed. Then ufw's rule files are saved
# (fw_snapshot) and the rules go in this order: SSH (per source when a list is
# set, the IAP range on GCE and the overlay admin range on a VPN host first; else
# the blanket port rule), the health port (testnet and devnet only; on any other
# network an old monitor rule is deleted), the load-balancer health ranges, the
# overlay SSH rule, the node RPC and health ports per worker gateway source
# (GATEWAY_ALLOW_FROM, every network), the node P2P ports (per source with
# P2P_ALLOW_FROM), 80/443 when Caddy serves the public edge here, and only then
# the default policies, the deletion of the blanket SSH rule (with a source
# list), the deletion of the rules of sources a replaced --ssh-from / --p2p-from
# / --gateway-from list no longer holds, and
# `ufw --force enable`. Every allow comes before the default deny, so there is
# never a window with SSH closed. Once ufw is complete, fw_p2p_limit_sync writes
# the per-source new-flow limit on the P2P ports (nftables table inet tn_p2p) and
# the unit that loads it at boot, or deletes both when a P2P source list is set;
# that step only warns, and a failed ufw step never reaches it, so the table
# changes only with a complete rule set. In P2P committee mode the P2P ports keep
# their open rules and the limit stays off (fw_preflight reads P2P_COMMITTEE);
# the callers resync the allowlist (fw_committee_sync quiet) after they have
# recorded this run's source lists, because its config takes P2P_ALLOW_FROM
# from .node-meta.
#
# RECONCILE by default: it only ENSURES the managed rules + policies exist, so a
# re-run keeps an operator's custom rules. "--reset" first runs `ufw --force
# reset` for a clean slate (all rules removed, except that 80/443 come back when
# Caddy serves the public edge here).
#
# rc 0 done; 1 refused by the preflight (nothing changed); 2 a step failed and the
# previous rule files and ufw state were put back; 3 a step failed and putting
# them back failed too: ufw may now be DISABLED (the message says where the saved
# files are).
apply_recommended_firewall() {
    local do_reset="${1:-}"
    local nodes keep_web=false web_was_open=false snap
    fw_preflight "$do_reset" || return 1
    nodes=$(detect_installed_nodes)
    # Before a reset wipes the rules: is Caddy serving the public edge on this box, and
    # does the running firewall already let it in?
    if caddy_serves_public_edge; then
        keep_web=true
        if ufw_active && ufw_has_allow 80 tcp && ufw_has_allow 443 tcp; then
            web_was_open=true
        fi
    fi
    FW_WAS_ACTIVE=false
    if ufw_active; then
        FW_WAS_ACTIVE=true
    fi
    if ! fw_snapshot; then
        fw_error "Could not save the current ufw rule files; nothing was changed."
        return 1
    fi
    FW_APPLY_INFLIGHT=true
    if ! fw_apply_rules "$do_reset" "$nodes" "$keep_web"; then
        if fw_restore "$FW_SNAP" "$FW_WAS_ACTIVE"; then
            FW_APPLY_INFLIGHT=false
            fw_snapshot_drop
            if [[ "$FW_WAS_ACTIVE" == "true" ]]; then
                fw_error "Stopped at that step; the previous ufw rules were put back and ufw is active again."
            else
                fw_error "Stopped at that step; the previous ufw rules were put back and ufw stays inactive, as it was."
            fi
            return 2
        fi
        # Keep the saved files for the operator: fw_on_exit must not remove them.
        snap="$FW_SNAP"
        FW_APPLY_INFLIGHT=false
        FW_SNAP=""
        fw_error "Stopped at that step, and the previous ufw rules could not be put back: ufw may now be DISABLED. The saved rule files are in ${snap}. Fix the cause and run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --reset"
        return 3
    fi
    FW_APPLY_INFLIGHT=false
    fw_snapshot_drop
    if [[ "$do_reset" == "--reset" || "$do_reset" == "reset" ]]; then
        fw_p2p_limit_sync "$nodes" always
    else
        fw_p2p_limit_sync "$nodes"
    fi
    if [[ "$keep_web" == "true" ]]; then
        if [[ "$web_was_open" == "true" ]]; then
            print_info "Kept TCP 80/443 open -- Caddy serves the public RPC/dashboard on this box."
        else
            print_info "Allowed TCP 80/443 -- Caddy serves the public RPC/dashboard on this box."
        fi
        print_info "To close them, turn that access off with install-caddy.sh (sudo bash ${FW_CMD_DIR}/install-caddy.sh);"
        print_info "  it closes 80/443 once no site remains."
    fi
    return 0
}

# fw_apply_rules RESET NODES KEEP_WEB -- the rule sequence of
# apply_recommended_firewall (see there for the order). Needs fw_preflight first.
# rc 1 at the first step that fails (reported by fw_try).
fw_apply_rules() {
    local do_reset="$1" nodes="$2" keep_web="$3" p s krc label
    local -a fixed=()
    if [[ "$do_reset" == "--reset" || "$do_reset" == "reset" ]]; then
        fw_try "ufw --force reset" ufw --force reset || return 1
    fi
    if [[ ${#FW_SSH_SRCS[@]} -gt 0 ]]; then
        if fw_on_gce; then
            fixed+=("$FW_IAP_SSH_CIDR")
        fi
        if is_testnet_like && vpn_active; then
            fixed+=("$TN_OVERLAY_ADMIN_CIDR")
        fi
    fi
    for p in "${FW_SSH_PORTS[@]}"; do
        if [[ ${#FW_SSH_SRCS[@]} -gt 0 ]]; then
            for s in ${fixed[@]+"${fixed[@]}"} "${FW_SSH_SRCS[@]}"; do
                fw_try "ufw allow from ${s} to any port ${p} proto tcp" ufw allow from "$s" to any port "$p" proto tcp || return 1
            done
        else
            fw_try "ufw allow ${p}/tcp" ufw allow "${p}/tcp" || return 1
        fi
    done
    if is_testnet_like; then
        # A worker gateway with no node here has no health port to open.
        if [[ "$FW_GW_ONLY" != "true" ]]; then
            fw_try "The health-port rule (${UPTIME_KUMA_PORT}/tcp from ${TN_KUMA_SRC})" apply_kuma_rule || return 1
            # LB health-check ranges (no-op unless TN_LB_HC_RANGES set)
            fw_try "The load-balancer health-check rules" apply_lb_hc_rule || return 1
        fi
        if vpn_active; then
            fw_try "The overlay SSH rule (from ${TN_OVERLAY_ADMIN_CIDR})" allow_overlay_ssh || return 1
        fi
    else
        # Not a testnet: the health port stays closed; delete a monitor rule left from
        # before. rc 1 is that normal outcome; rc 2 is a delete that failed.
        krc=0
        apply_kuma_rule >/dev/null 2>&1 || krc=$?
        if [[ "$krc" -eq 2 ]]; then
            fw_error "Deleting the health-port ${UPTIME_KUMA_PORT}/tcp rules failed."
            return 1
        fi
    fi
    # The worker gateway sources (GATEWAY_ALLOW_FROM), on every network: the node RPC
    # port and the health port, per source. They come after the health-port block,
    # so its deletes (every rule of the monitor, its extras and the open rule on a
    # network other than testnet and devnet) cannot take them away.
    for s in ${FW_GW_SRCS[@]+"${FW_GW_SRCS[@]}"}; do
        for p in "$FW_GW_RPC_PORT" "$TN_KUMA_PORT"; do
            fw_try "ufw allow from ${s} to any port ${p} proto tcp" ufw allow from "$s" to any port "$p" proto tcp || return 1
        done
    done
    # Every installed node needs P2P open inbound: the role is decided on-chain at
    # each epoch and no networking is provisioned when a node joins the committee,
    # so a node that activates behind a closed firewall would be unreachable.
    if [[ "$nodes" != "none" ]]; then
        fw_p2p_allow || return 1
    fi
    # Allow the public edge BEFORE enable, so neither a plain enable (ufw off until now,
    # with no 80/443 rules staged) nor --reset leaves a site Caddy serves unreachable.
    if [[ "$keep_web" == "true" ]]; then
        fw_try "ufw allow 80/tcp" ufw allow 80/tcp || return 1
        fw_try "ufw allow 443/tcp" ufw allow 443/tcp || return 1
    fi
    fw_try "ufw default deny incoming" ufw default deny incoming || return 1
    fw_try "ufw default allow outgoing" ufw default allow outgoing || return 1
    # With a source list, drop the blanket rule (one delete removes the IPv4 and IPv6
    # rules) after the per-source rules are in, so SSH is never closed in between.
    if [[ ${#FW_SSH_SRCS[@]} -gt 0 ]]; then
        for p in "${FW_SSH_PORTS[@]}"; do
            fw_try "ufw delete allow ${p}/tcp" ufw delete allow "${p}/tcp" || return 1
        done
    fi
    # A replaced source list: drop the rules of the sources it no longer holds, now
    # that the new rules are in (a reset has removed them already). The GCE and
    # overlay ranges added above stay.
    if [[ "$do_reset" != "--reset" && "$do_reset" != "reset" ]]; then
        for s in ${FW_SSH_STALE[@]+"${FW_SSH_STALE[@]}"}; do
            # ufw deletes 35.235.240.1/20 as the IAP range 35.235.240.0/20.
            fw_src_in "$s" ${fixed[@]+"${fixed[@]}"} && continue
            for p in "${FW_SSH_PORTS[@]}"; do
                fw_try "ufw delete allow from ${s} to any port ${p} proto tcp" ufw delete allow from "$s" to any port "$p" proto tcp || return 1
            done
        done
        for s in ${FW_P2P_STALE[@]+"${FW_P2P_STALE[@]}"}; do
            while read -r p label; do
                [[ -n "$p" ]] || continue
                fw_try "ufw delete allow from ${s} to any port ${p} proto udp" ufw delete allow from "$s" to any port "$p" proto udp || return 1
            done < <(fw_p2p_ports)
        done
        # A health-port rule the health block itself keeps for that source stays.
        for s in ${FW_GW_STALE[@]+"${FW_GW_STALE[@]}"}; do
            for p in "$FW_GW_RPC_PORT" "$TN_KUMA_PORT"; do
                if [[ "$p" == "$TN_KUMA_PORT" ]] && fw_health_keeps "$s"; then
                    continue
                fi
                fw_try "ufw delete allow from ${s} to any port ${p} proto tcp" ufw delete allow from "$s" to any port "$p" proto tcp || return 1
            done
        done
    fi
    fw_try "ufw --force enable" ufw --force enable || return 1
    return 0
}

# fw_persist_sources -- record the source lists given on this run in .node-meta
# (SSH_ALLOW_FROM, P2P_ALLOW_FROM, GATEWAY_ALLOW_FROM as comma lists;
# --ssh-anywhere / --p2p-anywhere / --gateway-from none remove the key), so a
# later enable keeps them; --p2p-from and --p2p-anywhere also remove the kill
# switch's P2P_PER_SOURCE=off (fw_p2p_set_aside). On a host with a worker gateway and no node
# (FW_GW_ONLY) only the SSH list is kept, as SSH_ALLOW_FROM in gateway.meta (it
# goes with the gateway: setup-gateway.sh --remove deletes that file). Call
# fw_meta_lock first. rc 1 when a write failed (warned).
fw_persist_sources() {
    local rc=0 v gm
    if [[ "$FW_GW_ONLY" == "true" ]]; then
        gm="$(tn_gateway_meta_path)"
        if [[ -n "$FW_SSH_FROM" ]]; then
            v="$(printf '%s\n' ${FW_SSH_SRCS[@]+"${FW_SSH_SRCS[@]}"} | paste -sd, -)"
            meta_set SSH_ALLOW_FROM "$v" "$gm" || rc=1
        elif [[ "$FW_SSH_ANYWHERE" == "true" ]]; then
            meta_unset SSH_ALLOW_FROM "$gm" || rc=1
        fi
        if [[ "$rc" -ne 0 ]]; then
            print_warn "The SSH source list could not be saved in ${gm}; give the same flags again on the next run." >&2
        elif [[ -n "$FW_SSH_FROM" ]]; then
            print_info "The SSH source list is kept in ${gm}; setup-gateway.sh --remove removes it with the gateway." >&2
        fi
        return "$rc"
    fi
    if [[ -n "$FW_SSH_FROM" ]]; then
        v="$(printf '%s\n' ${FW_SSH_SRCS[@]+"${FW_SSH_SRCS[@]}"} | paste -sd, -)"
        meta_set SSH_ALLOW_FROM "$v" || rc=1
    elif [[ "$FW_SSH_ANYWHERE" == "true" ]]; then
        meta_unset SSH_ALLOW_FROM || rc=1
    fi
    if [[ -n "$FW_P2P_FROM" ]]; then
        v="$(printf '%s\n' ${FW_P2P_SRCS[@]+"${FW_P2P_SRCS[@]}"} | paste -sd, -)"
        meta_set P2P_ALLOW_FROM "$v" || rc=1
    elif [[ "$FW_P2P_ANYWHERE" == "true" ]]; then
        meta_unset P2P_ALLOW_FROM || rc=1
    fi
    # A P2P list given again (or none) ends the kill switch's set-aside.
    if [[ -n "$FW_P2P_FROM" || "$FW_P2P_ANYWHERE" == "true" ]]; then
        meta_unset P2P_PER_SOURCE || rc=1
    fi
    if [[ -n "$FW_GW_FROM" ]]; then
        v="$(printf '%s\n' ${FW_GW_SRCS[@]+"${FW_GW_SRCS[@]}"} | paste -sd, -)"
        meta_set GATEWAY_ALLOW_FROM "$v" || rc=1
    elif [[ "$FW_GW_NONE" == "true" ]]; then
        meta_unset GATEWAY_ALLOW_FROM || rc=1
    fi
    if [[ "$rc" -ne 0 ]]; then
        print_warn "The source lists could not be saved in .node-meta; give the same flags again on the next run." >&2
    fi
    return "$rc"
}

# fw_wants_meta_write -- 0 when this run will change a stored source list, or
# P2P_COMMITTEE (--p2p-committee on, off, auto or tick). On a host with a worker gateway and
# no node (FW_GW_ONLY), only the SSH list, which gateway.meta keeps.
fw_wants_meta_write() {
    if [[ "$FW_GW_ONLY" == "true" ]]; then
        [[ -n "$FW_SSH_FROM" || "$FW_SSH_ANYWHERE" == "true" ]]
        return
    fi
    [[ -n "$FW_SSH_FROM" || -n "$FW_P2P_FROM" || "$FW_SSH_ANYWHERE" == "true" || "$FW_P2P_ANYWHERE" == "true" \
        || -n "$FW_GW_FROM" || "$FW_GW_NONE" == "true" \
        || "$FW_COMMITTEE_VERB" == "on" || "$FW_COMMITTEE_VERB" == "off" || "$FW_COMMITTEE_VERB" == "auto" || "$FW_COMMITTEE_VERB" == "tick" ]] || return 1
    node_meta_path >/dev/null 2>&1
}

# fw_meta_lock -- take the update lock for an apply: every enable, --reset and
# "Manage node ports" change holds it around ufw, the new-flow limit and its boot
# copy, so two runs never interleave (fw_on_exit releases it; the interactive
# paths release it when their change is done). When this run will write
# .node-meta, also migrate an old ownership layout (addon_meta_write_begin; not
# for gateway.meta on a host with no node, which has no node layout). rc 1
# when refused: another run holds the lock (said; an error event in --json mode),
# or the migration refused.
fw_meta_lock() {
    if [[ -z "${TN_UPDATE_LOCK_KIND:-}" ]] && ! tn_acquire_update_lock; then
        if [[ "${JSON_MODE:-false}" == "true" ]]; then
            json_event error "Another update is already running${TN_UPDATE_LOCK_HOLDER:+ (PID ${TN_UPDATE_LOCK_HOLDER})}, or the update lock cannot be taken; nothing was changed. Run this again when it has finished."
        fi
        return 1
    fi
    fw_wants_meta_write || return 0
    [[ "$FW_GW_ONLY" != "true" ]] || return 0
    addon_meta_write_begin
}

# fw_baseline_say <step|log|warn> <msg> -- the printer handed to
# tn_host_baseline_refresh: an event of that kind in a --json run (log for the
# others), a print_* line otherwise.
fw_baseline_say() {
    if [[ "${JSON_MODE:-false}" == "true" ]]; then
        case "${1:-}" in
            step|warn) json_event "$1" "${2:-}" ;;
            *)         json_event log "${2:-}" ;;
        esac
    else
        case "${1:-}" in
            step) print_step "${2:-}" ;;
            warn) print_warn "${2:-}" ;;
            *)    print_info "${2:-}" ;;
        esac
    fi
    return 0
}

# fw_baseline_refresh -- after a change of this run went through that wrote a file
# the host baseline covers (/etc/telcoin/p2p-limit.nft, or the source lists and
# KUMA_EXTRA_SRC in .node-meta): make the baseline again (tn_host_baseline_refresh,
# a no-op without HOST_BASELINE=true in .node-meta or with a lib/common.sh that
# lacks it). In a --json run its lines are events before the done event. Never fails.
fw_baseline_refresh() {
    if declare -F tn_host_baseline_refresh >/dev/null 2>&1; then
        tn_host_baseline_refresh fw_baseline_say
    fi
    return 0
}

# fw_menu_p2p_apply NODES OPEN -- the change of "Manage node ports", under the update
# lock: open the P2P ports when OPEN is true (fw_p2p_allow), then bring the
# new-flow limit and its boot copy in line with the ports (fw_p2p_limit_sync, so a
# changed port set always reaches the table), both for the P2P committee mode
# that P2P_COMMITTEE in .node-meta records (FW_COMMITTEE_ACTIVE). The lock is
# released after. rc 1 when the lock is held elsewhere, P2P_COMMITTEE is set
# more than once, the P2P source list cannot be read or a ufw rule failed (said).
fw_menu_p2p_apply() {
    local nodes="$1" open="$2" rc=0 s
    if ! fw_meta_lock; then
        # fw_meta_lock can fail after it took the lock (the ownership migration
        # refused): never keep it for the rest of the menu session.
        tn_release_update_lock
        return 1
    fi
    # Read under the lock: in P2P committee mode the open rules stay and the
    # limit stays off, as on every other path (fw_preflight).
    if ! s="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)"; then
        print_error "P2P_COMMITTEE is set more than once in .node-meta; remove the extra lines first. Nothing was changed."
        tn_release_update_lock
        return 1
    fi
    FW_COMMITTEE_ACTIVE=false
    if [[ "$s" == "on" ]]; then
        FW_COMMITTEE_ACTIVE=true
    fi
    if [[ "$open" == "true" ]]; then
        if ! fw_p2p_allow; then
            rc=1
        fi
    elif ! fw_load_p2p_srcs; then
        print_error "P2P_ALLOW_FROM in .node-meta cannot be read; the new-flow limit was not changed."
        rc=1
    fi
    if [[ "$rc" -eq 0 ]]; then
        fw_p2p_limit_sync "$nodes"
        # The table or its boot copy changed: make the host baseline again, under the
        # lock. An unchanged limit (FW_LIMIT_CHANGED false) wrote nothing AIDE watches.
        if [[ "$FW_LIMIT_CHANGED" == "true" ]]; then
            fw_baseline_refresh
        fi
    fi
    tn_release_update_lock
    return "$rc"
}

enable_firewall() {
    print_header "Enable Firewall with Recommended Defaults"

    if ! ufw_installed; then
        print_step "Installing ufw..."
        apt-get install -y ufw &>/dev/null
        print_ok "ufw installed"
    fi

    local ssh_port nodes p2p_text=""
    ssh_port=$(get_ssh_port)
    nodes=$(detect_installed_nodes)
    if [[ "$nodes" != "none" ]]; then
        fw_lib_check
        p2p_text="$(fw_p2p_port_text)"
    fi

    # SSH sources: a stored list is kept unless a new one is typed. On mainnet SSH
    # open to every address needs an explicit yes.
    local cur_src new_src
    cur_src="$(fw_sources ssh | paste -sd, -)" || cur_src=""
    echo ""
    print_info "SSH is allowed from: ${cur_src:-anywhere}"
    read -r -p "  Restrict SSH to these sources (comma-separated IPs/CIDRs; Enter keeps the current setting): " new_src
    if [[ -n "$new_src" ]]; then
        if ! fw_src_list "$new_src" >/dev/null; then
            echo ""; read -r -p "  Press Enter to return to menu..."
            return
        fi
        FW_SSH_FROM="$new_src"
        cur_src="$(fw_src_list "$new_src" | paste -sd, -)"
    elif [[ -z "$cur_src" && "${NETWORK:-}" == "mainnet" ]]; then
        print_warn "Mainnet: SSH open to every address is not the default."
        if confirm "Keep SSH open to every address anyway?"; then
            FW_SSH_ANYWHERE=true
        else
            print_info "Cancelled -- no changes made."
            echo ""; read -r -p "  Press Enter to return to menu..."
            return
        fi
    fi

    echo ""
    print_info "This will apply the following settings:"
    echo "  - Default inbound policy: DENY"
    echo "  - Default outbound policy: ALLOW"
    echo "  - Allow established connections"
    if [[ -n "$cur_src" ]]; then
        echo "  - Allow SSH on port ${ssh_port} from ${cur_src} only (the open SSH rule is removed)"
    else
        echo "  - Allow SSH on port ${ssh_port}"
    fi
    if is_testnet_like; then
        echo "  - Allow TCP ${UPTIME_KUMA_PORT} (Uptime Kuma) from the Association monitor only (${TN_KUMA_SRC})"
    fi
    if [[ "$nodes" != "none" ]]; then
        echo "  - Allow UDP ${p2p_text} (node P2P -- required for consensus)"
    fi
    if caddy_serves_public_edge; then
        echo "  - Allow TCP 80 and 443 (Caddy serves the public RPC/dashboard on this server)"
    fi
    if [[ "$nodes" == "none" ]]; then
        echo ""
        print_info "No Telcoin node installed yet. Re-run this option after running"
        print_info "setup-node.sh to also open the node P2P ports."
    fi
    echo ""
    print_warn "Ensure your SSH access IP is whitelisted (option 5) before enabling"
    print_warn "or you may lose access to this server."
    echo ""

    local current_ip
    current_ip=$(get_current_ip)
    if [[ -n "$current_ip" ]]; then
        print_info "Your current session IP is: ${current_ip}"
        print_info "Add it to the whitelist first if you haven't already."
        echo ""
    fi

    if ! confirm "Apply recommended firewall defaults?"; then
        print_info "Cancelled -- no changes made."
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    # Reconcile by default (keeps any custom rules). Offer a clean-slate reset as an
    # explicit, gated choice -- it removes ALL existing rules, including ones you added
    # by hand (e.g. a manual 443). Default is No.
    local reset_arg=""
    print_warn "Reset wipes ALL existing ufw rules (including custom ones you added)."
    if confirm "Reset to a clean slate first? (No keeps existing custom rules)"; then
        reset_arg="--reset"
    fi

    # Stage the lockout-safe ruleset + enable (shared with --json --enable). SSH + overlay +
    # kuma are allowed before enable, so this can't sever the IAP door or the overlay.
    if ! fw_meta_lock || ! apply_recommended_firewall "$reset_arg"; then
        tn_release_update_lock
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    if fw_wants_meta_write; then
        fw_persist_sources || true
    fi
    fw_committee_sync quiet || true
    fw_baseline_refresh
    tn_release_update_lock

    print_ok "Firewall enabled with recommended defaults"
    [[ -n "$reset_arg" ]] && print_info "Existing rules were reset to a clean slate"
    print_ok "SSH port ${ssh_port}/tcp allowed from ${cur_src:-anywhere}"
    if is_testnet_like; then
        print_ok "Uptime Kuma port ${UPTIME_KUMA_PORT}/tcp allowed from ${TN_KUMA_SRC} (Association monitor)"
    fi
    if [[ "$nodes" != "none" ]]; then
        print_ok "Node P2P UDP ${p2p_text} allowed"
    fi
    print_warn "Test your SSH connection in a new terminal before closing this one"
    echo ""
    read -r -p "  Press Enter to return to menu..."
}

# =============================================================================
# MANAGE SSH ACCESS
# =============================================================================

manage_ssh() {
    print_header "Manage SSH Access"

    local ssh_port password_auth root_login
    ssh_port=$(get_ssh_port)
    password_auth=$(get_ssh_password_auth)
    root_login=$(get_ssh_root_login)

    echo "  Current SSH configuration:"
    printf "  %-30s %s\n" "Port:" "$ssh_port"
    printf "  %-30s %s\n" "Password authentication:" "$password_auth"
    printf "  %-30s %s\n" "Root login:" "$root_login"
    echo ""
    echo "  1) Disable password authentication (keys only)"
    echo "  2) Disable root login"
    echo "  3) Change SSH port"
    echo "  4) Back to main menu"
    echo ""

    local choice
    read -r -p "  Enter choice [1-4]: " choice
    case "$choice" in
        1)
            if [[ "$password_auth" == "no" ]]; then
                print_ok "Password authentication is already disabled"
            else
                echo ""
                print_warn "Ensure you have SSH key access before disabling passwords"
                print_warn "You will be locked out if you only use password login"
                echo ""
                if confirm "Disable password authentication?"; then
                    if fw_sshd_harden "PasswordAuthentication no" "KbdInteractiveAuthentication no"; then
                        print_ok "Password authentication disabled (${FW_SSHD_DROPIN})"
                    fi
                else
                    print_info "Cancelled -- no changes made"
                fi
            fi
            ;;
        2)
            if [[ "$root_login" == "no" ]]; then
                print_ok "Root login is already disabled"
            else
                if confirm "Disable root login via SSH?"; then
                    if fw_sshd_harden "PermitRootLogin no"; then
                        print_ok "Root login disabled (${FW_SSHD_DROPIN})"
                    fi
                else
                    print_info "Cancelled -- no changes made"
                fi
            fi
            ;;
        3)
            echo ""
            print_warn "Changing SSH port requires updating your firewall rules"
            print_warn "and reconnecting on the new port. Do not close this session"
            print_warn "until you have confirmed access on the new port."
            echo ""
            local new_port
            read -r -p "  New SSH port (current: ${ssh_port}): " new_port
            if ! [[ "$new_port" =~ ^[0-9]+$ ]] || (( new_port < 1 || new_port > 65535 )); then
                print_warn "Invalid port number"
                echo ""
                read -r -p "  Press Enter to return to menu..."
                return
            fi
            if [[ "$new_port" == "$ssh_port" ]]; then
                print_info "Already on port ${new_port}; nothing to do."
                echo ""
                read -r -p "  Press Enter to return to menu..."
                return
            fi
            if ! confirm "Change SSH port to ${new_port}?"; then
                print_info "Cancelled -- no changes made"
                echo ""
                read -r -p "  Press Enter to return to menu..."
                return
            fi

            # Atomic transition:
            #   1. Back up sshd_config.
            #   2. Make sshd listen on BOTH old and new ports.
            #   3. Open new port in ufw.
            #   4. Operator confirms a new SSH session works on the new port.
            #   5. Only then remove the old Port directive and old ufw rule.
            # If the operator cannot confirm we roll back to the original state.
            local ts backup
            ts=$(date -u '+%Y%m%d-%H%M%S')
            backup="${SSH_CONFIG}.bak.${ts}"
            if ! cp -p "$SSH_CONFIG" "$backup"; then
                print_error "Could not back up ${SSH_CONFIG}. Aborting."
                echo ""
                read -r -p "  Press Enter to return to menu..."
                return
            fi
            print_info "Backup written: ${backup}"

            # Add new Port directive (without removing the old one). Append
            # rather than replace so both ports listen during the transition.
            printf '\nPort %s\n' "$new_port" >> "$SSH_CONFIG"

            if ufw_active; then
                ufw allow "${new_port}/tcp" &>/dev/null
                print_ok "ufw: allowed ${new_port}/tcp"
            fi

            if ! systemctl reload sshd 2>/dev/null && ! service ssh reload 2>/dev/null; then
                print_error "sshd reload failed -- rolling back."
                cp -p "$backup" "$SSH_CONFIG"
                ufw_active && ufw delete allow "${new_port}/tcp" &>/dev/null
                echo ""
                read -r -p "  Press Enter to return to menu..."
                return
            fi
            print_ok "sshd now listening on BOTH port ${ssh_port} and port ${new_port}"

            echo ""
            print_warn "================================================================"
            print_warn "  ACTION REQUIRED -- TEST THE NEW PORT FROM A SECOND TERMINAL"
            print_warn "================================================================"
            print_info "Open a NEW terminal on your local machine and run:"
            print_info "    ssh -p ${new_port} <user>@<this-server>"
            print_info ""
            print_info "Only confirm CONFIRMED once that NEW session is logged in."
            print_info "If you cannot connect, type anything else to roll back."
            print_warn "================================================================"
            echo ""

            local confirm_text
            read -r -p "  Type CONFIRMED to finalise the port change: " confirm_text
            if [[ "$confirm_text" != "CONFIRMED" ]]; then
                print_warn "Rolling back to original sshd configuration..."
                cp -p "$backup" "$SSH_CONFIG"
                ufw_active && ufw delete allow "${new_port}/tcp" &>/dev/null
                systemctl reload sshd 2>/dev/null || service ssh reload 2>/dev/null
                print_ok "Reverted. SSH still listening on port ${ssh_port} only."
                echo ""
                read -r -p "  Press Enter to return to menu..."
                return
            fi

            # Finalise: remove old Port directive(s) and old ufw rule.
            # Use a tmp file to safely remove the original Port lines while
            # keeping the appended new one.
            local tmp
            tmp=$(mktemp)
            awk -v keep="$new_port" '
                /^[[:space:]]*Port[[:space:]]/ {
                    n=$2
                    if (n == keep) { print; next } else { next }
                }
                { print }
            ' "$SSH_CONFIG" > "$tmp"
            mv "$tmp" "$SSH_CONFIG"
            chmod --reference="$backup" "$SSH_CONFIG" 2>/dev/null || chmod 644 "$SSH_CONFIG"

            if ufw_active; then
                ufw delete allow "${ssh_port}/tcp" &>/dev/null
                print_ok "ufw: removed allow rule for old port ${ssh_port}/tcp"
            fi
            systemctl reload sshd 2>/dev/null || service ssh reload 2>/dev/null
            print_ok "SSH port changed to ${new_port} (old port ${ssh_port} closed)"
            ;;
        4) return ;;
        *) print_warn "Invalid choice" ;;
    esac

    echo ""
    read -r -p "  Press Enter to return to menu..."
}

# =============================================================================
# MANAGE NODE PORTS
# =============================================================================

manage_node_ports() {
    print_header "Manage Node Ports"

    local nodes
    nodes=$(detect_installed_nodes)

    if [[ "$nodes" == "none" ]]; then
        print_warn "No Telcoin nodes detected on this server"
        print_info "Run setup-node.sh first"
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    if ! ufw_installed || ! ufw_active; then
        print_warn "Firewall is not active -- enable it first (option 2)"
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    print_info "Detected node: ${nodes}"
    fw_lib_check
    echo ""

    local p2p_text
    p2p_text="$(fw_p2p_port_text)"
    echo "  Every node needs UDP ports ${p2p_text} open inbound for consensus P2P."
    echo "  The role is decided on-chain -- a node that stakes must already be reachable."
    echo ""
    # The new-flow rate and burst first: a bad value refuses before any change.
    if ! fw_p2p_limit_load; then
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi
    if fw_p2p_all_open; then
        print_ok "UDP ports ${p2p_text} are already open"
        fw_menu_p2p_apply "$nodes" false || true
    elif confirm "Open UDP ports ${p2p_text} for node P2P?"; then
        if fw_menu_p2p_apply "$nodes" true; then
            print_ok "UDP ports ${p2p_text} opened"
        fi
    fi
    echo ""

    echo ""
    print_info "Uptime Kuma health monitoring -- TCP ${UPTIME_KUMA_PORT}."
    if ! is_testnet_like; then
        # Mainnet (or no node yet): the health port is never opened.
        local krc=0
        apply_kuma_rule >/dev/null 2>&1 || krc=$?
        if [[ "$krc" -eq 2 ]]; then
            print_error "A health-port ${UPTIME_KUMA_PORT}/tcp rule could not be deleted; check: sudo ufw status numbered"
        fi
        print_info "Health monitoring is a testnet-only add-on; TCP ${UPTIME_KUMA_PORT} stays closed here."
        manage_node_ports_web
        return
    fi
    print_info "The Telcoin Association uptime monitor probes this port to confirm your node is up."
    local kstate; kstate="$(kuma_rule_state)"
    case "$kstate" in
        restricted) print_ok   "TCP ${UPTIME_KUMA_PORT} is $(kuma_restricted_desc)" ;;
        anywhere)   print_warn "TCP ${UPTIME_KUMA_PORT} is open to ANYWHERE (any host can probe it)" ;;
        closed)     print_info "TCP ${UPTIME_KUMA_PORT} is currently closed" ;;
    esac
    echo ""
    echo "  How should the health port be reachable?"
    echo "    1) Association monitor only        -- from ${TN_KUMA_SRC}  [recommended]"
    echo "    2) Association monitor + your IPs  -- TA plus a list you manage"
    echo "    3) Leave as-is"
    echo "  (The health port is never opened to every address.)"
    echo ""
    local kchoice
    read -r -p "  Enter choice [1-3]: " kchoice
    case "$kchoice" in
        1)
            apply_kuma_rule &>/dev/null
            print_ok "TCP ${UPTIME_KUMA_PORT} restricted to ${TN_KUMA_SRC}"
            # An open-to-Anywhere rule, if present, shadows the restriction -- offer to delete it.
            kuma_offer_anywhere_cleanup
            ;;
        2)
            # TA stays the always-on baseline; operator-chosen sources layer on top and
            # are persisted so they survive a `ufw --force reset` (see apply_kuma_rule).
            apply_kuma_rule &>/dev/null
            print_ok "TCP ${UPTIME_KUMA_PORT} restricted to ${TN_KUMA_SRC} (Association baseline)"
            manage_health_extra_ips
            # A lingering open-to-Anywhere rule would still override the restriction.
            kuma_offer_anywhere_cleanup
            ;;
        *)
            print_info "Left ${UPTIME_KUMA_PORT}/tcp as-is."
            ;;
    esac
    manage_node_ports_web
}

# manage_node_ports_web -- the 80/443 part of manage_node_ports.
manage_node_ports_web() {
    echo ""
    print_info "Public dashboard (HTTP/HTTPS -- TCP 80/443):"
    # 443 is owned by Caddy now (install-caddy.sh opens/closes 80+443 with the
    # reverse proxy). The firewall only REFLECTS that state here -- no independent
    # toggle, so the two can't drift.
    if caddy_managed_active; then
        print_ok "Caddy is active -- TCP 80/443 are managed by Caddy (install-caddy.sh)."
    elif ufw_has_allow 443 tcp || ufw_has_allow 80 tcp; then
        print_warn "TCP 80/443 are open but Caddy is not managing them."
        print_info "80/443 are owned by Caddy now. Enable/disable external access with"
        print_info "  sudo bash install-caddy.sh   (it opens/closes these ports)."
    else
        print_info "Not enabled. Run install-caddy.sh to serve the dashboard over HTTPS;"
        print_info "it opens 80/443 itself. The firewall no longer toggles them here."
    fi

    echo ""
    read -r -p "  Press Enter to return to menu..."
}

# manage_health_extra_ips -- add/remove operator-chosen sources for the health port.
# The Association monitor stays the always-on baseline (apply_kuma_rule); these layer on
# top and are persisted in .node-meta (KUMA_EXTRA_SRC), so they survive the ufw reset
# that "Enable recommended defaults" performs. Modeled on manage_whitelist.
manage_health_extra_ips() {
    while true; do
        echo ""
        print_step "Additional health-port (${UPTIME_KUMA_PORT}/tcp) sources"
        local extras; extras="$(kuma_extra_list)"
        if [[ -n "$extras" ]]; then
            print_info "Allowed in addition to the Association monitor (${TN_KUMA_SRC}):"
            local s
            for s in $extras; do print_info "  - ${s}"; done
        else
            print_info "No additional sources yet -- only the Association monitor (${TN_KUMA_SRC}) can probe."
        fi
        echo ""
        echo "  1) Add an IP / CIDR"
        echo "  2) Remove an IP / CIDR"
        echo "  3) Done"
        echo ""
        local c; read -r -p "  Enter choice [1-3]: " c
        case "$c" in
            1)
                echo ""
                local current_ip; current_ip="$(get_current_ip)"
                [[ -n "$current_ip" ]] && print_info "Your current session IP: ${current_ip}"
                print_info "Accepts a single IPv4, IPv6, or CIDR (e.g. 203.0.113.5 or 203.0.113.0/24)."
                local new_src
                read -r -p "  Enter IP/CIDR to allow on ${UPTIME_KUMA_PORT}/tcp: " new_src
                if [[ -z "$new_src" ]]; then
                    print_warn "No input -- nothing added."
                elif kuma_extra_add "$new_src"; then
                    print_ok "Allowed ${new_src} -> ${UPTIME_KUMA_PORT}/tcp (persisted)"
                    fw_baseline_refresh
                else
                    print_warn "Invalid IP/CIDR: ${new_src} -- not added."
                fi
                ;;
            2)
                local extras2; extras2="$(kuma_extra_list)"
                if [[ -z "$extras2" ]]; then
                    print_info "No additional sources to remove."
                else
                    echo ""
                    local del_src
                    read -r -p "  Enter the exact IP/CIDR to remove: " del_src
                    if [[ -n "$del_src" ]] && printf '%s\n' $extras2 | grep -qxF "$del_src"; then
                        kuma_extra_remove "$del_src"
                        print_ok "Removed ${del_src} from ${UPTIME_KUMA_PORT}/tcp"
                        fw_baseline_refresh
                    else
                        print_warn "Not in the list: ${del_src}"
                    fi
                fi
                ;;
            3) return ;;
            *) print_warn "Invalid choice" ;;
        esac
    done
}

# =============================================================================
# MANAGE TRUSTED IP WHITELIST
# =============================================================================

manage_whitelist() {
    print_header "Manage Trusted IP Whitelist"

    if ! ufw_installed || ! ufw_active; then
        print_warn "Firewall is not active -- enable it first (option 2)"
        echo ""
        read -r -p "  Press Enter to return to menu..."
        return
    fi

    local ssh_port
    ssh_port=$(get_ssh_port)

    echo "  Current SSH whitelist entries:"
    echo ""
    local entries
    entries=$(ufw status numbered 2>/dev/null | grep "${ssh_port}" | grep -v "Anywhere on")
    if [[ -z "$entries" ]]; then
        print_info "No specific IP whitelist entries for SSH (port ${ssh_port})"
        print_info "SSH is either open to all or blocked"
    else
        echo "$entries" | while IFS= read -r line; do
            print_info "$line"
        done
    fi

    echo ""
    echo "  1) Add trusted IP for SSH access"
    echo "  2) Remove a whitelist entry"
    echo "  3) Show all firewall rules"
    echo "  4) Back to main menu"
    echo ""

    local choice
    read -r -p "  Enter choice [1-4]: " choice
    case "$choice" in
        1)
            echo ""
            local current_ip
            current_ip=$(get_current_ip)
            [[ -n "$current_ip" ]] && print_info "Your current session IP: ${current_ip}"
            echo ""
            read -r -p "  Enter IP address or CIDR range to whitelist: " new_ip
            if [[ -n "$new_ip" ]]; then
                if confirm "Allow SSH access from ${new_ip}?"; then
                    ufw allow from "$new_ip" to any port "$ssh_port" proto tcp &>/dev/null
                    print_ok "Whitelisted: ${new_ip} -> SSH port ${ssh_port}"
                    # If the VPN overlay is active, keep it allowed so restricting SSH to
                    # specific IPs doesn't lock out the Association's admin access.
                    if vpn_active && ! ufw status 2>/dev/null | grep -q "${TN_OVERLAY_CIDR}"; then
                        if allow_overlay_ssh &>/dev/null; then
                            print_info "Kept overlay SSH (${TN_OVERLAY_CIDR}) so VPN admin access survives the whitelist."
                        fi
                    fi
                fi
            else
                print_warn "No IP entered"
            fi
            ;;
        2)
            echo ""
            print_info "Current rules (with numbers):"
            ufw status numbered 2>/dev/null | while IFS= read -r line; do
                print_info "$line"
            done
            echo ""
            local rule_num
            read -r -p "  Enter rule number to remove: " rule_num
            if [[ "$rule_num" =~ ^[0-9]+$ ]]; then
                print_warn "Removing rule ${rule_num}. Ensure you won't lose SSH access."
                # Extra guard: removing the overlay rule while VPN is active cuts off the
                # Telcoin Association's admin path -- call it out explicitly first.
                local rule_line
                rule_line="$(ufw status numbered 2>/dev/null | grep -E "^\[ *${rule_num}\]" || true)"
                if vpn_active && printf '%s' "$rule_line" | grep -q "${TN_OVERLAY_CIDR}"; then
                    print_warn "Rule ${rule_num} is the WireGuard overlay (${TN_OVERLAY_CIDR})."
                    print_warn "Removing it cuts off the Telcoin Association's VPN admin access to this node."
                fi
                if confirm "Remove rule ${rule_num}?"; then
                    ufw --force delete "$rule_num" &>/dev/null
                    print_ok "Rule ${rule_num} removed"
                fi
            else
                print_warn "Invalid rule number"
            fi
            ;;
        3)
            echo ""
            ufw status verbose 2>/dev/null | while IFS= read -r line; do
                print_info "$line"
            done
            ;;
        4) return ;;
        *) print_warn "Invalid choice" ;;
    esac

    echo ""
    read -r -p "  Press Enter to return to menu..."
}

# =============================================================================
# MAIN MENU
# =============================================================================

# vpn_active -- the WireGuard overlay is configured on this node (wg0 exists, or
# .node-meta records ENABLE_VPN=true). Used to keep overlay SSH from being locked out.
# vpn_active -- wg0 is up, or ENABLE_VPN=true in .node-meta. A duplicated
# ENABLE_VPN counts as not active (no overlay rule is added) and is reported.
vpn_active() {
    local v
    ip link show wg0 >/dev/null 2>&1 && return 0
    v="$(addon_meta_get ENABLE_VPN false)" || return 1
    [[ "$v" == "true" ]]
}

# fw_is_testnet -- this host runs a testnet node (gates the add-on menu item).
fw_is_testnet() {
    [[ "${NETWORK:-}" == "testnet" ]]
}

# =============================================================================
# DESIRED-STATE / DRIFT
#
# One source of truth for "what ports SHOULD be open on THIS node", derived from
# the node type, VPN state and Caddy state. Shared by view_status (CLI) and the
# JSON status the dashboard renders, so both report the same expected-vs-actual.
# =============================================================================

# caddy_managed_active -- 0 (true) when OUR Caddy reverse proxy is the active web
# server and owns 80/443. Distinguishes a Telcoin-managed Caddyfile (carries our
# marker) from a foreign one. 443 is owned by Caddy now, so the firewall treats
# 80/443 as "expected open" only when this is true.
caddy_managed_active() {
    command -v systemctl >/dev/null 2>&1 || return 1
    systemctl is-active --quiet caddy 2>/dev/null || return 1
    [[ -f "$FW_CADDYFILE" ]] || return 1
    grep -q "Managed by the Telcoin Node Manager" "$FW_CADDYFILE" 2>/dev/null
}

# caddy_serves_public_edge -- 0 (true) when Caddy fronts the public RPC and/or dashboard
# here, so every enable (plain or --reset) must allow 80/443. Detects the managed Caddyfile
# the way install-caddy.sh writes it (our marker as the FIRST line, or a tn-rpc /
# tn-dashboard fence per vhost) with Caddy installed. Unlike caddy_managed_active it
# additionally requires `caddy` on PATH and does not look at the service state, so an
# enable while Caddy is briefly down/restarting cannot close the edge. The marker only
# counts on line 1, so an operator's own Caddyfile that merely mentions the phrase in a
# comment is not treated as ours. Deliberately NOT "caddy is active" alone: after
# install-caddy.sh disables the last vhost Caddy keeps running on a disabled stub (no
# marker), and a foreign Caddy config is a custom rule that --reset is documented to wipe.
caddy_serves_public_edge() {
    command -v caddy >/dev/null 2>&1 || return 1
    local first_line
    first_line="$(head -n 1 "$FW_CADDYFILE" 2>/dev/null || true)"
    [[ "$first_line" == *"Managed by the Telcoin Node Manager"* ]] && return 0
    # The worker gateway's fence (TN_CADDY_GW_BEGIN) counts too; an empty value
    # must not become a pattern that matches every line.
    local -a fences=(-e "# >>> tn-rpc >>>" -e "# >>> tn-dashboard >>>")
    [[ -z "${TN_CADDY_GW_BEGIN:-}" ]] || fences+=(-e "$TN_CADDY_GW_BEGIN")
    grep -qF "${fences[@]}" "$FW_CADDYFILE" 2>/dev/null
}

# desired_firewall_rules -- print the rule set THIS host should have, one per line:
#   <spec>\t<label>\t<source>
# <spec> is "<port>/<proto>" or the literal "overlay-ssh"; <source> is a hint
# (anywhere|restricted|<cidr>[,<cidr>...]): the SSH and the P2P rows name their
# source list (--ssh-from / --p2p-from of this run, else SSH_ALLOW_FROM /
# P2P_ALLOW_FROM in .node-meta, which the kill switch can set aside, see
# fw_sources) joined with commas, say anywhere without one, and
# say "unknown (... source list not usable)" when the list cannot be read (a key
# set more than once, an invalid entry), which every enable also refuses. In P2P
# committee mode (P2P_COMMITTEE=on in .node-meta) the P2P rows say "committee
# allowlist": ufw keeps them open and the allowlist decides the sources.
# Node P2P (one rule per fw_p2p_ports line) on every install; overlay SSH only
# when the VPN is active; 80/443 only when Caddy manages the dashboard. Each
# worker gateway source (GATEWAY_ALLOW_FROM) gives two rows, spec "<RPC
# port>/tcp from <source>" and "<health port>/tcp from <source>"; an unusable
# list (or RPC port) gives one row, spec "gateway-from", that is never satisfied.
desired_firewall_rules() {
    local ssh_port has_node=false p2p port label nworkers cmode
    ssh_port="$(get_ssh_port)"
    if tn_resolve_service >/dev/null 2>&1; then
        has_node=true
    fi

    local ssh_src
    ssh_src="$(fw_sources ssh 2>/dev/null | paste -sd, -)" || ssh_src="unknown (SSH source list not usable)"
    printf '%s\t%s\t%s\n' "${ssh_port}/tcp"         "SSH"                "${ssh_src:-anywhere}"
    if is_testnet_like && [[ "$FW_GW_ONLY" != "true" ]]; then
        printf '%s\t%s\t%s\n' "${UPTIME_KUMA_PORT}/tcp" "Uptime Kuma health" "restricted"
    fi
    if [[ "$has_node" == "true" ]]; then
        local p2p_src
        if ! cmode="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)"; then
            p2p_src="unknown (P2P_COMMITTEE set more than once)"
        elif [[ "$cmode" == "on" ]]; then
            p2p_src="committee allowlist"
        else
            p2p_src="$(fw_sources p2p 2>/dev/null | paste -sd, -)" || p2p_src="unknown (P2P source list not usable)"
        fi
        p2p="$(fw_p2p_ports)"
        nworkers="$(grep -c ' worker-' <<< "$p2p" || true)"
        while read -r port label; do
            [[ -n "$port" ]] || continue
            printf '%s\t%s\t%s\n' "${port}/udp" "Node P2P ($(fw_p2p_what "$label" "$nworkers"))" "${p2p_src:-anywhere}"
        done <<< "$p2p"
    fi
    local gw_src gw_rpc s
    if ! gw_src="$(fw_sources gw 2>/dev/null)"; then
        printf '%s\t%s\t%s\n' "gateway-from" "Worker gateway sources" "unknown (gateway source list not usable)"
    elif [[ -n "$gw_src" ]] && ! gw_rpc="$(fw_gw_rpc_port)"; then
        printf '%s\t%s\t%s\n' "gateway-from" "Worker gateway sources" "unknown (node RPC port not usable)"
    elif [[ -n "$gw_src" ]]; then
        while IFS= read -r s; do
            [[ -n "$s" ]] || continue
            printf '%s\t%s\t%s\n' "${gw_rpc}/tcp from ${s}" "Worker gateway RPC" "$s"
            printf '%s\t%s\t%s\n' "${TN_KUMA_PORT}/tcp from ${s}" "Worker gateway health" "$s"
        done <<< "$gw_src"
    fi
    if vpn_active; then
        printf '%s\t%s\t%s\n' "overlay-ssh" "SSH from WireGuard overlay" "${TN_OVERLAY_ADMIN_CIDR}"
    fi
    if caddy_managed_active; then
        printf '%s\t%s\t%s\n' "80/tcp"  "Caddy HTTP (ACME)"       "anywhere"
        printf '%s\t%s\t%s\n' "443/tcp" "Caddy HTTPS (dashboard)" "anywhere"
    fi
}

# fw_rule_satisfied <spec> -- 0 if the live ufw config already provides <spec>.
# kuma counts as satisfied when restricted OR anywhere (just not closed); overlay
# SSH is matched on the overlay CIDR.
fw_rule_satisfied() {
    local spec="$1"
    case "$spec" in
        *" from "*)
            # A worker gateway row: "<port>/tcp from <source>".
            fw_gw_rule_present "${spec#* from }" "${spec%%/*}" ;;
        overlay-ssh)
            ufw status 2>/dev/null | grep -F "$TN_OVERLAY_ADMIN_CIDR" | grep -q ALLOW ;;
        "${UPTIME_KUMA_PORT}/tcp")
            [[ "$(kuma_rule_state)" != "closed" ]] ;;
        */tcp|*/udp)
            ufw_has_allow "${spec%/*}" "${spec#*/}" ;;
        *) return 1 ;;
    esac
}

# fw_unexpected_rules -- print managed ports OPEN but NOT desired here, one per
# line "<spec>\t<reason>": 80/443 open without Caddy managing them (now that Caddy
# owns 443). Node P2P (fw_p2p_ports) is desired on every install, so it is never
# flagged here.
fw_unexpected_rules() {
    if ! caddy_managed_active; then
        ufw_has_allow 443 tcp && printf '%s\t%s\n' "443/tcp" "open but Caddy is not managing it"
        ufw_has_allow 80  tcp && printf '%s\t%s\n' "80/tcp"  "open but Caddy is not managing it"
    fi
}

# manage_addon_rules -- testnet add-on firewall rules: overlay SSH + Kuma health port.
manage_addon_rules() {
    print_header "Manage testnet add-on firewall rules"
    if ! ufw_installed || ! ufw_active; then
        print_warn "Firewall is not active -- enable it first (option 2)."
        echo ""; read -r -p "  Press Enter to return to menu..."; return
    fi
    local ssh_port; ssh_port="$(get_ssh_port)"

    print_step "Current add-on rule status"
    case "$(kuma_rule_state)" in
        restricted) print_ok   "Health ${UPTIME_KUMA_PORT}/tcp: $(kuma_restricted_desc)" ;;
        anywhere)   print_warn "Health ${UPTIME_KUMA_PORT}/tcp: open to Anywhere" ;;
        closed)     print_info "Health ${UPTIME_KUMA_PORT}/tcp: closed" ;;
    esac
    if ufw status 2>/dev/null | grep -qF "${TN_OVERLAY_CIDR}"; then
        print_warn "Overlay SSH: allowed from the whole overlay ${TN_OVERLAY_CIDR}; option 1 narrows it to ${TN_OVERLAY_ADMIN_CIDR}."
    elif ufw status 2>/dev/null | grep -qF "${TN_OVERLAY_ADMIN_CIDR}"; then
        print_ok "Overlay SSH: allowed from ${TN_OVERLAY_ADMIN_CIDR}"
    else
        print_info "Overlay SSH: not allowed"
        vpn_active && print_warn "VPN is active but overlay SSH is missing -- option 1 restores core-team access."
    fi
    echo ""
    echo "  1) Allow SSH from the maintainer overlay range (${TN_OVERLAY_ADMIN_CIDR})"
    echo "  2) Restrict health port ${UPTIME_KUMA_PORT}/tcp to the Association monitor (${TN_KUMA_SRC})"
    echo "  3) Remove the overlay SSH allowance"
    echo "  4) Back"
    echo ""
    print_info "To allow your OWN monitoring hosts on ${UPTIME_KUMA_PORT}/tcp, use main menu -> Manage node ports."
    echo ""
    local c; read -r -p "  Enter choice [1-4]: " c
    case "$c" in
        1) allow_overlay_ssh &>/dev/null && print_ok "Allowed SSH from ${TN_OVERLAY_ADMIN_CIDR}" ;;
        2) apply_kuma_rule  &>/dev/null && print_ok "Restricted ${UPTIME_KUMA_PORT}/tcp to ${TN_KUMA_SRC}" ;;
        3)
            vpn_active && print_warn "VPN is active -- removing overlay SSH cuts off Association admin access."
            if confirm "Remove the overlay SSH allowance (${TN_OVERLAY_ADMIN_CIDR} -> ${ssh_port})?"; then
                ufw delete allow from "${TN_OVERLAY_CIDR}" to any port "${ssh_port}" proto tcp &>/dev/null || true
                ufw delete allow from "${TN_OVERLAY_ADMIN_CIDR}" to any port "${ssh_port}" proto tcp &>/dev/null \
                    && print_ok "Removed" || print_warn "No matching rule found"
            fi
            ;;
        4) return ;;
        *) print_warn "Invalid choice" ;;
    esac
    echo ""; read -r -p "  Press Enter to return to menu..."
}

main_menu() {
    while true; do
        clear
        print_header "Telcoin Network -- Server Firewall Setup  v${SCRIPT_VERSION}"

        # Quick status summary at top of menu
        if ufw_active; then
            print_ok "Firewall: active"
        else
            print_warn "Firewall: inactive"
        fi

        local ssh_port
        ssh_port=$(get_ssh_port)
        if ufw_active && ufw status 2>/dev/null | grep -q "${ssh_port}.*ALLOW.*Anywhere"; then
            print_warn "SSH (port ${ssh_port}): open to internet"
        elif ufw_active; then
            print_ok "SSH (port ${ssh_port}): restricted"
        else
            print_info "SSH (port ${ssh_port}): firewall not active"
        fi

        echo ""
        echo "  1) View current firewall status"
        echo "  2) Enable firewall with recommended defaults"
        echo "  3) Manage SSH access"
        echo "  4) Manage node ports"
        echo "  5) Manage trusted IP whitelist"
        local max_choice=6
        if fw_is_testnet; then
            echo "  6) Manage testnet add-on rules (VPN overlay / health port)"
            echo "  7) Exit"
            max_choice=7
        else
            echo "  6) Exit"
        fi
        echo ""

        local choice
        read -r -p "  Enter choice [1-${max_choice}]: " choice
        case "$choice" in
            1) view_status ;;
            2) enable_firewall ;;
            3) manage_ssh ;;
            4) manage_node_ports ;;
            5) manage_whitelist ;;
            6) if [[ "$max_choice" == "7" ]]; then manage_addon_rules; else echo ""; print_info "Exiting."; exit 0; fi ;;
            7) if [[ "$max_choice" == "7" ]]; then echo ""; print_info "Exiting."; exit 0; else print_warn "Please enter 1-${max_choice}."; fi ;;
            *) print_warn "Please enter 1-${max_choice}." ;;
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
#
# Scope is deliberately narrow: read-only STATUS, open/close for ONLY the three
# node ports below, and a lockout-safe ENABLE that applies the FIXED recommended
# defaults (it cannot set arbitrary rules, change SSH/password/root policy, or
# disable the firewall -- SSH + overlay + kuma are pre-allowed before enable, so it
# still can never lock an operator out).
#
#   firewall-setup.sh --json --status
#   firewall-setup.sh --json --enable                         (recommended lockout-safe defaults)
#   firewall-setup.sh --json --port <port>/<proto> <on|off>   (node ports only)
#
# The P2P committee allowlist (--p2p-committee on|off|auto|tick|sync|status) has no --json
# action: it is turned on and off on the server only, and --json --status reports
# it in its "p2p_committee" object.
# =============================================================================

# The only ports the UI is allowed to toggle. 49590/49594 udp = node P2P,
# 43174/tcp = Uptime Kuma health endpoint. Anything else is refused. These are
# also the keys of the status "ports" object; the node's actual P2P ports, which
# differ on a node set up with other ports or more workers, are reported in
# "p2p_ports" (fw_p2p_ports) and opened by --enable.
readonly -a JSON_NODE_PORTS=( "49590/udp" "49594/udp" "${UPTIME_KUMA_PORT}/tcp" )

# Set by main for a --json run. JSON_DONE_SENT records that the final answer went out
# (the status object, or a done event), so fw_on_exit never adds a second one;
# JSON_LAST_ERROR is the last error event, which fw_on_exit repeats.
JSON_MODE=false
JSON_DONE_SENT=false
JSON_LAST_ERROR=""

json_setup_fds() {
    exec 3>&1   # fd3 = original stdout: JSON is written here
    exec 1>&2   # stdout now aliases stderr: print_*/ufw output is benign noise
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/ }"; s="${s//$'\r'/ }"; s="${s//$'\t'/ }"
    printf '%s' "$s"
}

json_emit() {
    case "$1" in
        '{"event":"done"'*) JSON_DONE_SENT=true ;;
    esac
    printf '%s\n' "$1" >&3
}
json_event() {
    if [[ "$1" == "error" ]]; then
        JSON_LAST_ERROR="${2:-}"
    fi
    json_emit "{\"event\":\"${1}\",\"msg\":\"$(json_escape "${2:-}")\"}"
}

# fw_on_exit -- the EXIT trap of every run, installed by main first (TERM, INT and
# HUP are turned into an exit, so they end here too). When the run ends while
# apply_recommended_firewall is changing rules (FW_APPLY_INFLIGHT), it puts the
# saved rule files back and returns ufw to its earlier state (fw_restore), then
# removes them; when that fails it keeps them and names them. When it ends while
# fw_p2p_limit_sync is changing the new-flow limit (FW_LIMIT_INFLIGHT), it
# finishes or reports that change (fw_p2p_limit_on_exit). When it ends while
# --p2p-committee on or off is changing the mode (FW_ALLOW_INFLIGHT), it turns an
# unfinished on off again and finishes an unfinished off (fw_allow_on_exit).
# Then it releases the update lock. In --json mode, when the run ends without its final answer
# (a signal, a failing command, not root), it sends {"event":"done","ok":false,
# "error":...,"msg":...} with the last error event's message, so every --json run
# ends with one parseable answer; the "error" key is what the UI's firewall card
# shows when status is unavailable.
fw_on_exit() {
    local rc=$? msg
    trap '' TERM INT HUP
    # The signal may land inside a call whose output is dropped: report on the
    # stderr main saved as fd 4.
    if [[ "$FW_STDERR_SAVED" == "true" ]]; then
        exec 2>&4
    fi
    if [[ "$FW_APPLY_INFLIGHT" == "true" && -n "$FW_SNAP" ]]; then
        FW_APPLY_INFLIGHT=false
        if fw_restore "$FW_SNAP" "$FW_WAS_ACTIVE"; then
            fw_snapshot_drop
            fw_error "Stopped (exit ${rc}) while the firewall rules were being applied; the previous ufw rules were put back."
        else
            fw_error "Stopped (exit ${rc}) while the firewall rules were being applied, and the previous ufw rules could not be put back: ufw may now be DISABLED. The saved rule files are in ${FW_SNAP}. Fix the cause and run: sudo bash ${FW_CMD_DIR}/firewall-setup.sh --reset"
            FW_SNAP=""
        fi
    fi
    fw_snapshot_drop
    if [[ -n "$FW_LIMIT_INFLIGHT" ]]; then
        fw_p2p_limit_on_exit "$rc"
    fi
    if [[ -n "$FW_ALLOW_INFLIGHT" ]]; then
        fw_allow_on_exit "$rc"
    fi
    if [[ -n "${TN_UPDATE_LOCK_KIND:-}" ]]; then
        tn_release_update_lock 2>/dev/null || true
    fi
    if [[ "$JSON_MODE" == "true" && "$JSON_DONE_SENT" != "true" ]]; then
        msg="$JSON_LAST_ERROR"
        if [[ -z "$msg" ]]; then
            msg="firewall-setup.sh stopped before reporting a result (exit ${rc}); the reason is on its stderr."
        fi
        json_emit "{\"event\":\"done\",\"ok\":false,\"error\":\"$(json_escape "$msg")\",\"msg\":\"$(json_escape "$msg")\"}" 2>/dev/null || true
    fi
    return "$rc"
}

# json_fw_committee -- the "p2p_committee" object of --json --status: four keys
# of its own first, then the keys of tn-p2p-allow-sync. enabled is true when
# P2P_COMMITTEE is on in .node-meta, false when it is not, and null when it is
# set more than once; persistent is true when telcoin-p2p-allow.service is
# there and enabled, so a reboot loads the allowlist; timer is true when
# telcoin-p2p-allow-sync.timer is there, enabled and active, so the allowlist
# follows the committee. With committee mode on, reason is null and the one
# line of `tn-p2p-allow-sync status --json` (fw_allow_run) follows it, spliced
# into the same object. Otherwise only the four keys are sent and reason says
# why: "off", "unreadable" (P2P_COMMITTEE is set more than once),
# "tool-missing" (the binary is not there) or "tool-error" (it exited non-zero,
# or its answer is not one line holding a single object whose members are
# "key":value, the value true, false, null, an integer, a string in the grammar
# of its status values or one nested object of such scalar members, or it
# carries one of the four keys, which the tool never sends). The shape check is
# structural, one regular expression over the whole line, and keeps a bad
# answer from breaking the whole status object, since nothing here parses JSON.
json_fw_committee() {
    local mode enabled persistent=false timer=false reason="" bin json="" rc=0 re v m
    if ! mode="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)"; then
        enabled=null
        reason="unreadable"
    elif [[ "$mode" == "on" ]]; then
        enabled=true
    else
        enabled=false
        reason="off"
    fi
    if [[ -f "$(fw_allow_unit_path "$FW_ALLOW_SVC")" ]] && systemctl is-enabled "$FW_ALLOW_SVC" >/dev/null 2>&1; then
        persistent=true
    fi
    if [[ -f "$(fw_allow_unit_path "$FW_ALLOW_TIMER")" ]] && systemctl is-enabled "$FW_ALLOW_TIMER" >/dev/null 2>&1 \
        && systemctl is-active "$FW_ALLOW_TIMER" >/dev/null 2>&1; then
        timer=true
    fi
    if [[ "$enabled" == "true" ]]; then
        bin="${TN_P2P_ALLOW_BIN:-}"
        if [[ -n "$bin" && -f "$bin" && -x "$bin" ]] && declare -F _tn_exec_closed >/dev/null 2>&1; then
            json="$(fw_allow_run status --json 2>/dev/null)" || rc=$?
            v='(true|false|null|-?[0-9]+|"[A-Za-z0-9._:-]*")'
            m='"[a-z0-9_]+":('"$v"'|[{]"[a-z0-9_]+":'"$v"'(,"[a-z0-9_]+":'"$v"')*[}])'
            re='^[{]'"$m"'(,'"$m"')*[}]$'
            if [[ $rc -eq 0 && "$json" =~ $re ]]; then
                case "$json" in
                    *'"enabled":'*|*'"persistent":'*|*'"timer":'*|*'"reason":'*) reason="tool-error" ;;
                esac
            else
                reason="tool-error"
            fi
        else
            reason="tool-missing"
        fi
    fi
    if [[ -n "$reason" ]]; then
        printf '{"enabled":%s,"persistent":%s,"timer":%s,"reason":"%s"}' "$enabled" "$persistent" "$timer" "$reason"
    else
        printf '{"enabled":true,"persistent":%s,"timer":%s,"reason":null,%s' "$persistent" "$timer" "${json#\{}"
    fi
}

# Single-object status: installed/active, default inbound policy, ssh port (read
# only -- shown for context, never changed), the open/closed state of each
# JSON_NODE_PORTS port, and "p2p_ports": one object per fw_p2p_ports line, in
# order, {"port":49590,"proto":"udp","label":"primary","allowed":true}, where
# allowed is true/false from the ufw rule table, or null when ufw is inactive or
# not installed (the table cannot be read then) or when no node is installed (the
# default ports are listed; nothing is expected to be allowed yet). A default
# policy that cannot be read is "unknown". "p2p_new_flow_limit" is the per-source
# limit on new P2P flows (fw_p2p_limit_live, fw_p2p_limit_boot):
# {"active":true,"rate":20,"burst":40,"reason":null,"persistent":P,
# "persistent_reason":Q} when nftables table inet tn_p2p holds it (rate: packets of
# new, not yet answered flows per minute from one IPv4 address or IPv6 /64, burst:
# the packets one source may send before the rate applies, both as nft lists
# them), else {"active":false,"rate":null,"burst":null,"reason":R,"persistent":P,
# "persistent_reason":Q} with R one of "committee" (P2P committee mode is on),
# "p2p-list", "nft-missing", "not-applied", "unreadable". P is true when telcoin-p2p-limit.service is enabled,
# /etc/telcoin/p2p-limit.nft is there and, while the table is loaded, holds its
# rate, burst and ports, so a reboot loads the same limit; Q is then null, else
# one of "boot-file-missing", "unit-not-enabled", "boot-copy-differs".
# "p2p_committee", the last key, is the P2P committee allowlist
# (json_fw_committee): {"enabled":E,"persistent":P,"timer":T,"reason":null,
# "loaded":...,"counters":{...}} with tn-p2p-allow-sync's status keys after the
# four of its own while committee mode is on, else the four alone with reason
# "off", "unreadable", "tool-missing" or "tool-error".
json_fw_status() {
    local installed=false active=false default_in="" ssh_port
    if ufw_installed; then installed=true; fi
    if ufw_active;    then active=true;    fi
    if [[ "$active" == "true" ]]; then
        # Real ufw verbose form: "Default: deny (incoming), allow (outgoing), ...". A
        # pattern that finds nothing must not end the run (set -e with pipefail).
        default_in=$(ufw status verbose 2>/dev/null | grep -oE '(deny|allow|reject) \(incoming\)' | awk '{print $1}' | head -1 || true)
        [[ -n "$default_in" ]] || default_in="unknown"
    fi
    ssh_port=$(get_ssh_port)

    local ports_json="" first=true pp port proto open
    for pp in "${JSON_NODE_PORTS[@]}"; do
        port="${pp%/*}"; proto="${pp#*/}"; open=false
        if [[ "$active" == "true" ]] && ufw_has_allow "$port" "$proto"; then open=true; fi
        [[ "$first" == "true" ]] || ports_json+=","
        ports_json+="\"${pp}\":${open}"
        first=false
    done

    local p2p_json="" pfirst=true plabel allowed has_node=false
    if tn_resolve_service >/dev/null 2>&1; then
        has_node=true
    fi
    while read -r port plabel; do
        [[ -n "$port" ]] || continue
        allowed=null
        if [[ "$active" == "true" && "$has_node" == "true" ]]; then
            if ufw_has_allow "$port" udp; then allowed=true; else allowed=false; fi
        fi
        [[ "$pfirst" == "true" ]] || p2p_json+=","
        p2p_json+="{\"port\":${port},\"proto\":\"udp\",\"label\":\"$(json_escape "$plabel")\",\"allowed\":${allowed}}"
        pfirst=false
    done < <(fw_p2p_ports)

    # Desired-state manifest + drift (single source of truth: desired_firewall_rules).
    # Computed only when active; otherwise empty (nothing is enforced).
    local desired_json="" unexpected_json="" caddy_managed=false
    if [[ "$active" == "true" ]]; then
        caddy_managed_active && caddy_managed=true
        local dfirst=true dspec dlabel dsource dok
        while IFS=$'\t' read -r dspec dlabel dsource; do
            [[ -n "$dspec" ]] || continue
            if fw_rule_satisfied "$dspec"; then dok=true; else dok=false; fi
            [[ "$dfirst" == "true" ]] || desired_json+=","
            desired_json+="{\"spec\":\"$(json_escape "$dspec")\",\"label\":\"$(json_escape "$dlabel")\",\"source\":\"$(json_escape "$dsource")\",\"ok\":${dok}}"
            dfirst=false
        done < <(desired_firewall_rules)

        local ufirst=true uspec ureason
        while IFS=$'\t' read -r uspec ureason; do
            [[ -n "$uspec" ]] || continue
            [[ "$ufirst" == "true" ]] || unexpected_json+=","
            unexpected_json+="{\"spec\":\"$(json_escape "$uspec")\",\"reason\":\"$(json_escape "$ureason")\"}"
            ufirst=false
        done < <(fw_unexpected_rules)
    fi

    local kuma_state="closed"
    [[ "$active" == "true" ]] && kuma_state="$(kuma_rule_state)"

    local limit_json llive lboot lwhat la lb lok lwhy persistent=false preason=null
    llive="$(fw_p2p_limit_live)"
    lboot="$(fw_p2p_limit_boot "$llive")"
    read -r lwhat la lb _ <<< "$llive"
    read -r lok lwhy <<< "$lboot"
    if [[ "$lok" == "yes" ]]; then
        persistent=true
    else
        preason="\"$(json_escape "$lwhy")\""
    fi
    if [[ "$lwhat" == "on" ]]; then
        limit_json="{\"active\":true,\"rate\":${la},\"burst\":${lb},\"reason\":null,\"persistent\":${persistent},\"persistent_reason\":${preason}}"
    else
        limit_json="{\"active\":false,\"rate\":null,\"burst\":null,\"reason\":\"$(json_escape "$la")\",\"persistent\":${persistent},\"persistent_reason\":${preason}}"
    fi

    local committee_json
    committee_json="$(json_fw_committee)"

    # Operator-chosen health sources (layered on top of the TA baseline), as a JSON array.
    local kuma_extra_json="" efirst=true esrc
    for esrc in $(kuma_extra_list); do
        [[ "$efirst" == "true" ]] || kuma_extra_json+=","
        kuma_extra_json+="\"$(json_escape "$esrc")\""
        efirst=false
    done

    # The worker gateway sources (GATEWAY_ALLOW_FROM), as a JSON array; empty when
    # none is stored, no node is installed, or the list is not usable (the desired
    # list then holds a "gateway-from" row that is not ok).
    local gw_json="" gfirst=true gsrc
    while IFS= read -r gsrc; do
        [[ -n "$gsrc" ]] || continue
        [[ "$gfirst" == "true" ]] || gw_json+=","
        gw_json+="\"$(json_escape "$gsrc")\""
        gfirst=false
    done <<< "$(fw_sources gw 2>/dev/null || true)"

    json_emit "{\"installed\":${installed},\"active\":${active},\"default_incoming\":\"$(json_escape "${default_in}")\",\"ssh_port\":\"$(json_escape "${ssh_port}")\",\"kuma\":\"$(json_escape "${kuma_state}")\",\"kuma_extra\":[${kuma_extra_json}],\"caddy_managed\":${caddy_managed},\"desired\":[${desired_json}],\"unexpected\":[${unexpected_json}],\"ports\":{${ports_json}},\"p2p_ports\":[${p2p_json}],\"p2p_new_flow_limit\":${limit_json},\"gateway_from\":[${gw_json}],\"p2p_committee\":${committee_json}}"
    JSON_DONE_SENT=true
}

# Open/close ONE node port. Refuses any port not in JSON_NODE_PORTS, and opening a
# P2P port while a P2P source list is set, unless P2P committee mode is on.
json_fw_port() {
    local spec="$1" pstate="$2" allowed=false pp cmode
    for pp in "${JSON_NODE_PORTS[@]}"; do [[ "$pp" == "$spec" ]] && allowed=true; done
    [[ "$allowed" == "true" ]] || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"port not permitted from UI: $(json_escape "$spec") (allowed: ${JSON_NODE_PORTS[*]})\"}"; return 1; }
    case "$pstate" in on|off) ;; *) json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"state must be on|off\"}"; return 1 ;; esac
    ufw_installed || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"ufw not installed\"}"; return 1; }
    ufw_active    || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"ufw is not active -- enable it via firewall-setup.sh on the server first\"}"; return 1; }

    if [[ "$pstate" == "on" ]]; then
        json_event step "Opening ${spec}"
        if [[ "$spec" == "${UPTIME_KUMA_PORT}/tcp" ]]; then
            is_testnet_like || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"the health port is a testnet-only add-on and stays closed on this network\"}"; return 1; }
            # The health port must NEVER be open to the world: source-restrict it to the
            # Association monitor (TN_KUMA_SRC) instead of `ufw allow 43174/tcp` (Anywhere).
            apply_kuma_rule >/dev/null 2>&1 || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"ufw allow failed for $(json_escape "$spec")\"}"; return 1; }
        else
            fw_load_p2p_srcs 2>/dev/null || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"P2P_ALLOW_FROM in .node-meta cannot be read\"}"; return 1; }
            # In P2P committee mode the open rule is what ufw keeps (the allowlist
            # drops unlisted sources, P2P_ALLOW_FROM among its static entries).
            cmode="$(addon_meta_get P2P_COMMITTEE off 2>/dev/null)" || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"P2P_COMMITTEE is set more than once in .node-meta\"}"; return 1; }
            if [[ ${#FW_P2P_SRCS[@]} -gt 0 && "$cmode" != "on" ]]; then
                json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"the P2P ports are limited to P2P_ALLOW_FROM; run firewall-setup.sh --enable on the server to apply that list\"}"
                return 1
            fi
            ufw allow "$spec" >/dev/null 2>&1 || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"ufw allow failed for $(json_escape "$spec")\"}"; return 1; }
        fi
    else
        json_event step "Closing ${spec}"
        if [[ "$spec" == "${UPTIME_KUMA_PORT}/tcp" ]]; then
            # Remove the source-restricted rule (and any stale Anywhere rule) for the health port.
            ufw delete allow from "${TN_KUMA_SRC}" to any port "${UPTIME_KUMA_PORT}" proto tcp >/dev/null 2>&1 || true
            ufw delete allow "$spec" >/dev/null 2>&1 || true
        else
            ufw delete allow "$spec" >/dev/null 2>&1 || { json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"ufw delete failed for $(json_escape "$spec")\"}"; return 1; }
        fi
    fi
    json_emit "{\"event\":\"done\",\"ok\":true,\"port\":\"$(json_escape "$spec")\",\"state\":\"$(json_escape "$pstate")\",\"msg\":\"firewall updated\"}"
}

# Enable ufw non-interactively with the recommended lockout-safe defaults (automation /
# scripted node bring-up). Applies the SAME fixed ruleset as the interactive enable -- it
# cannot set arbitrary rules or disable SSH, and SSH + overlay + kuma are pre-allowed before
# enable, so it preserves the "can never lock an operator out" guarantee. 80/443 are allowed
# here only when Caddy already serves the public RPC/dashboard (caddy_serves_public_edge);
# otherwise install-caddy.sh (this repo) adds them when it enables that access.
json_fw_enable() {
    local ssh_port active=false rc
    if ! ufw_installed; then
        fw_try "apt-get install -y ufw" apt-get install -y ufw || return 1
    fi
    ssh_port=$(get_ssh_port)
    fw_meta_lock || return 1
    rc=0
    apply_recommended_firewall || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        if ufw_active; then
            active=true
        fi
        json_emit "{\"event\":\"done\",\"ok\":false,\"action\":\"enable\",\"rc\":${rc},\"ssh_port\":\"$(json_escape "${ssh_port}")\",\"active\":${active},\"msg\":\"$(json_escape "${JSON_LAST_ERROR:-A firewall rule could not be added.}")\"}"
        return "$rc"
    fi
    if fw_wants_meta_write; then
        fw_persist_sources || true
    fi
    fw_committee_sync quiet || true
    fw_baseline_refresh
    ufw_active && active=true
    json_emit "{\"event\":\"done\",\"ok\":${active},\"action\":\"enable\",\"ssh_port\":\"$(json_escape "${ssh_port}")\",\"active\":${active},\"msg\":\"ufw enabled with recommended lockout-safe defaults (SSH + overlay + kuma pre-allowed)\"}"
}

# =============================================================================
# MAIN
# =============================================================================

# fw_require_lib JSON -- exit 2 before anything else when lib/common.sh lacks a
# helper this script calls (scripts updated without the library). One message
# names update-scripts.sh; with JSON=true it also comes as the done event.
fw_require_lib() {
    local fn missing="" msg
    for fn in addon_meta_get addon_meta_write_begin tn_write_root_file tn_root_dir_ok \
              tn_acquire_update_lock tn_release_update_lock validate_health_src \
              apply_kuma_rule allow_overlay_ssh is_testnet_like \
              tn_gateway_installed tn_gateway_meta_get tn_gateway_from_list; do
        declare -F "$fn" >/dev/null 2>&1 || missing="${missing:+${missing}, }${fn}"
    done
    [[ -z "$missing" ]] && return 0
    msg="lib/common.sh is older than this script (it lacks ${missing}): run update-scripts.sh, then this again. Nothing was changed."
    print_error "$msg"
    if [[ "${1:-false}" == "true" ]]; then
        printf '{"event":"done","ok":false,"error":"%s","msg":"%s"}\n' "$(json_escape "$msg")" "$(json_escape "$msg")"
    fi
    exit 2
}

# fw_load_network -- set NETWORK from .node-meta ("" when no node is installed).
# With no node but a worker gateway here (tn_gateway_installed), set FW_GW_ONLY
# and take NETWORK from gateway.meta instead. rc 1 when the key is set more than
# once.
fw_load_network() {
    local n
    if ! n="$(addon_meta_get NETWORK 2>/dev/null)"; then
        fw_error "NETWORK is set more than once in .node-meta; remove the extra lines and run this again."
        return 1
    fi
    NETWORK="$n"
    FW_GW_ONLY=false
    if ! node_meta_path >/dev/null 2>&1 && tn_gateway_installed; then
        if ! n="$(tn_gateway_meta_get NETWORK 2>/dev/null)"; then
            fw_error "NETWORK is set more than once in the worker gateway's gateway.meta; remove the extra lines and run this again."
            return 1
        fi
        NETWORK="$n"
        FW_GW_ONLY=true
    fi
}

main() {
    local json_mode=false action="" fw_port="" fw_state="" reset_mode=false committee=false rc
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json)   json_mode=true; shift ;;
            --status) action="status"; shift ;;
            --enable) action="enable"; shift ;;
            --reset)  reset_mode=true; shift ;;
            --port)   action="port"; fw_port="${2:-}"; fw_state="${3:-}"
                      shift; [[ $# -gt 0 ]] && shift; [[ $# -gt 0 ]] && shift ;;
            --p2p-committee)   committee=true; FW_COMMITTEE_VERB="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --p2p-committee=*) committee=true; FW_COMMITTEE_VERB="${1#*=}"; shift ;;
            --accept-floor-shrink) FW_FLOOR_SHRINK=true; shift ;;
            --drop-floor-from)   FW_FLOOR_DROP_FROM="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --drop-floor-from=*) FW_FLOOR_DROP_FROM="${1#*=}"; shift ;;
            --ssh-from)     FW_SSH_FROM="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --ssh-from=*)   FW_SSH_FROM="${1#*=}"; shift ;;
            --p2p-from)     FW_P2P_FROM="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --p2p-from=*)   FW_P2P_FROM="${1#*=}"; shift ;;
            --ssh-anywhere) FW_SSH_ANYWHERE=true; shift ;;
            --p2p-anywhere) FW_P2P_ANYWHERE=true; shift ;;
            --gateway-from)   FW_GW_FROM="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --gateway-from=*) FW_GW_FROM="${1#*=}"; shift ;;
            *) shift ;;
        esac
    done
    # `--gateway-from none` drops the stored list, as --p2p-anywhere does for P2P.
    if [[ "$FW_GW_FROM" == "none" ]]; then
        FW_GW_FROM=""
        FW_GW_NONE=true
    fi
    fw_require_lib "$json_mode"
    if [[ -n "$FW_SSH_FROM" && "$FW_SSH_ANYWHERE" == "true" ]] || [[ -n "$FW_P2P_FROM" && "$FW_P2P_ANYWHERE" == "true" ]]; then
        print_error "--ssh-from/--p2p-from and --ssh-anywhere/--p2p-anywhere cannot be combined."
        exit 1
    fi
    if [[ "$committee" == "true" ]]; then
        case "$FW_COMMITTEE_VERB" in
            on|off|auto|tick|sync|status) ;;
            *)
                print_error "--p2p-committee takes on, off, auto, tick, sync or status${FW_COMMITTEE_VERB:+ (not ${FW_COMMITTEE_VERB})}."
                exit 1 ;;
        esac
        if [[ "$json_mode" == "true" || -n "$action" || "$reset_mode" == "true" || -n "$FW_SSH_FROM" || -n "$FW_P2P_FROM" \
              || "$FW_SSH_ANYWHERE" == "true" || "$FW_P2P_ANYWHERE" == "true" || -n "$FW_GW_FROM" || "$FW_GW_NONE" == "true" ]]; then
            print_error "--p2p-committee goes alone: not with --json, --status, --enable, --reset, --port or a source flag (--ssh-from, --p2p-from, --ssh-anywhere, --p2p-anywhere, --gateway-from)."
            exit 1
        fi
    fi

    # One exit path for every mode: fw_on_exit puts the old rules back when the run
    # ends mid-apply, and releases the update lock (taken only when a source list is
    # stored), which therefore must not replace this trap.
    TN_EXIT_TRAP_OWNED=1
    exec 4>&2
    FW_STDERR_SAVED=true
    trap fw_on_exit EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    trap 'exit 129' HUP

    if [[ "$json_mode" == "true" ]]; then
        JSON_MODE=true
        json_setup_fds
        check_root
        fw_load_network || exit 1
        case "$action" in
            status) fw_lib_check; json_fw_status ;;
            enable) fw_lib_check; json_fw_enable ;;
            port)   json_fw_port "$fw_port" "$fw_state" ;;
            *)      json_emit "{\"event\":\"done\",\"ok\":false,\"msg\":\"unknown or missing --json action\"}"; exit 1 ;;
        esac
        exit $?
    fi

    # Non-interactive CLI: --reset (clean slate) or --enable (reconcile) re-apply the
    # lockout-safe recommended defaults. Exit codes are apply_recommended_firewall's.
    if [[ "$reset_mode" == "true" || "$action" == "enable" ]]; then
        check_root
        fw_load_network || exit 1
        fw_lib_check
        fw_meta_lock || exit 1
        if [[ "$reset_mode" == "true" ]]; then
            print_warn "Resetting ufw -- ALL existing rules (including custom ones) will be removed."
            rc=0
            apply_recommended_firewall --reset || rc=$?
        else
            rc=0
            apply_recommended_firewall || rc=$?
        fi
        if [[ "$rc" -ne 0 ]]; then
            exit "$rc"
        fi
        if fw_wants_meta_write; then
            fw_persist_sources || true
        fi
        fw_committee_sync quiet || true
        fw_baseline_refresh
        if [[ "$reset_mode" == "true" ]]; then
            print_ok "Firewall reset to a clean slate and re-enabled with recommended defaults"
        else
            print_ok "Firewall enabled with recommended defaults"
        fi
        exit 0
    fi
    if [[ -n "$FW_SSH_FROM$FW_P2P_FROM$FW_GW_FROM" || "$FW_SSH_ANYWHERE" == "true" || "$FW_P2P_ANYWHERE" == "true" \
          || "$FW_GW_NONE" == "true" ]]; then
        print_error "--ssh-from, --p2p-from, --ssh-anywhere, --p2p-anywhere and --gateway-from go with --enable or --reset."
        exit 1
    fi

    # --p2p-committee VERB: each verb takes the update lock itself, and its exit
    # code is the run's (on: 0 on, 1 refused, 2 undone or an older library, 3
    # partial; off: 0, 1, 3; auto: 0 reconciled and the timer installed, 1
    # refused, the status unreadable, the timer not installed or the installed
    # tool not the pin, 2 and 3 as on and off; sync: 0 fresh, 1 refused, 2
    # failed or an older library, 3 stale or busy, 4 synced with the saved
    # floor, which keeps addresses until --accept-floor-shrink, 5 refused
    # because an off did not finish; status: 0).
    if [[ "$committee" == "true" ]]; then
        check_root
        if [[ -n "$FW_FLOOR_DROP_FROM" ]]; then
            if [[ "$FW_COMMITTEE_VERB" != "sync" ]]; then
                print_error "--drop-floor-from goes with --p2p-committee sync only."
                exit 1
            fi
            if [[ "$FW_FLOOR_DROP_FROM" != /* || -L "$FW_FLOOR_DROP_FROM" || ! -f "$FW_FLOOR_DROP_FROM" ]]; then
                print_error "--drop-floor-from takes the absolute path of a regular file (the trusted-nodes.yaml an edit replaced), not a link or a directory: ${FW_FLOOR_DROP_FROM}"
                exit 1
            fi
        fi
        fw_load_network || exit 1
        fw_lib_check
        rc=0
        case "$FW_COMMITTEE_VERB" in
            on)     fw_committee_on || rc=$? ;;
            off)    fw_committee_off || rc=$? ;;
            auto)   fw_committee_auto || rc=$? ;;
            tick)   fw_committee_tick || rc=$? ;;
            sync)   fw_committee_sync || rc=$? ;;
            status) fw_committee_report || rc=$? ;;
        esac
        exit "$rc"
    fi

    check_root
    fw_load_network || exit 1
    main_menu
}

main "$@"
