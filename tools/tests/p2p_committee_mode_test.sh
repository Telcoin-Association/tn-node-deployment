#!/usr/bin/env bash
# =============================================================================
# tools/tests/p2p_committee_mode_test.sh -- firewall-setup.sh --p2p-committee
# on|sync|off|status (fw_committee_on, fw_committee_sync, fw_committee_off,
# fw_committee_report, fw_allow_on_exit), the three unit texts, and how the
# verbs meet the ufw P2P rules and the new-flow limit, against the
# tools/tests/fwstub.sh stubs (ufw, systemctl, nft, tn-p2p-allow-sync) plus a
# flock stub, under a fixture TN_ROOT_PREFIX.
#
#   bash tools/tests/p2p_committee_mode_test.sh
#   docker run --rm -v "$PWD:/w" -w /w bash:3.2 bash tools/tests/p2p_committee_mode_test.sh
#   docker run --rm -v "$PWD:/w" -w /w ubuntu:24.04 bash tools/tests/p2p_committee_mode_test.sh
#
# The first part sources firewall-setup.sh without its main call and drives the
# verb functions; the second runs `firewall-setup.sh --p2p-committee VERB` (and
# --enable, --reset, --json, the menu's node ports and the status screen) as
# its own process through a driver that replaces check_root and the host probes.
# Both replace tn_write_root_file (logs PATH MODE; WRITE_FAIL=PATH fails that
# write; in the driver KILL_AT=PATH sends TERM to the run after that write) and
# tn_p2p_allow_install (logs the call, INSTALL_RC, else copies the stub tool to
# the install path; its real download and verify are p2p_allow_install_test.sh's).
# The tool's own apply is simulated by loading a fixed table program into the
# nft stub.
#
# The tool's lock: the flock stub takes a lock call on fd 8 (FW_ALLOW_DIR/lock
# in fw_allow_uninstall) as holding that lock until `flock -u 8` and exits
# FLOCK_RC there (default 0). The stub tool on the install path first runs
# `flock -n FW_ALLOW_DIR/lock true`, which fails while the lock is held, and
# records "free" or "held" with its arguments, so every tool call shows whether
# bash held the tool's lock while it ran (it never may: the tool takes the lock
# itself and exits 4 when it is busy).
#
# Cases: on (tool calls, exact config bytes, writes, units, the limit gone, the
# open P2P rules kept and nothing deleted, P2P_COMMITTEE=on), the unit texts
# whole, sync (one plain sync, units rewritten only when they differ, a pin
# change or a --version the install's check refuses reinstalls, stale, busy and
# error codes, the reason= named), an exit 0 without result=applied or
# result=unchanged failing on and sync, the host baseline after an install or
# upgrade on every return, TN_BLS_PASSPHRASE kept from the tool, the mode of a
# lock off creates, the status report, off (the
# kill switch: user.rules and the limit files byte-identical to before on
# without a static list, and with one the open rules and the limit of a host
# without a list, P2P_ALLOW_FROM kept and set aside by P2P_PER_SOURCE=off until
# --enable --p2p-from, the binary, units and state dir gone, no tool call,
# under flock -w 30; a stored list it cannot use only warns, every open rule
# goes in before any per-source rule goes and a failed ufw call is carried past
# and named, the table goes without a lock it cannot take, and an unfinished
# off is never undone by --enable, --reset, sync or on), on refusals that
# change nothing (no snapshot, no
# node, ufw inactive, no /usr/sbin/nft with an nft on PATH, no nft on PATH, no
# flock, an older library, a refused install), the reason texts (the
# rpc-method-missing line byte for byte, the four reasons the report warns of at
# once), a
# missing binary installed, a failed step undone, a busy lock on off, an
# in-flight on or off finished by fw_allow_on_exit, the dispatch with its
# refusals and its exit codes, a TERM in flight, --enable and --reset with
# committee mode on (the limit stays off, config rewritten, one resync), the
# menu's node ports, the preflight, the status screen, and the p2p_committee
# object of --json --status (the splice, a bad or failing tool, no binary).
#
# auto and tick (fw_committee_auto, fw_committee_tick): the reconcile from the
# registry status, the record of each run, the engine copy, its runner and
# units, the checkout record whose path a timer run prints in its commands, and
# a tool that is not the pin (a tick refuses it; auto says so and exits 1).
#
# Maintainer tooling (not updater-tracked, no sidecar). bash 3.2 safe.
# =============================================================================
set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tools/tests/fwstub.sh
. "${TN_TEST_DIR}/fwstub.sh"
T="$TN_TEST_TMP"
export TN_ROOT_PREFIX="$T/root"
export UFW_LOG="$T/ufw.log"
export NFT_LOG="$T/nft.log"
export SYSTEMCTL_LOG="$T/systemctl.log"
export TN_FW_SNAP_PARENT="$T/snap"
export TN_UPDATE_LOCK_FILE="$T/lock/update.lock"
export REC="$T/rec"
R="$TN_ROOT_PREFIX"
mkdir -p "$R/etc/telcoin" "$R/etc/ufw" "$R/etc/default" "$R/etc/ssh" "$R/etc/systemd/system" \
    "$R/var/lib/telcoin/genesis" "$R/var/lib" "$R/usr/local/libexec/telcoin" "$T/fw" "$T/lock" "$TN_FW_SNAP_PARENT"
fw_stub_install "$T/bin"
# flock stub: logs its arguments. A lock call on fd 8 (the tool's lock) exits
# FLOCK_RC (default 0) and, when it succeeds, holds that lock until `-u 8`;
# `-n /PATH ...` (the stub tool's probe) fails while it is held; every other
# call exits 0 (the update lock uses fd 9).
cat > "$T/bin/flock" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${FLOCK_LOG:-/dev/null}"
case "$*" in
    "-u 8") rm -f "$FLOCK_HELD"; exit 0 ;;
    *" 8")
        rc="${FLOCK_RC:-0}"
        [ "$rc" -ne 0 ] || : > "$FLOCK_HELD"
        exit "$rc" ;;
    "-n /"*) [ ! -e "$FLOCK_HELD" ]; exit $? ;;
esac
exit 0
STUB
# the stub tool: probe the tool's lock, record the result, then the fwstub stub.
mv "$T/bin/tn-p2p-allow-sync" "$T/tool.stub"
cat > "$T/bin/tn-p2p-allow-sync" <<'STUB'
#!/bin/sh
if "$FLOCK_BIN" -n "$TN_ROOT_PREFIX/var/lib/telcoin-p2p-allow/lock" true; then s=free; else s=held; fi
printf '%s %s\n' "$s" "$*" >> "$LOCK_REC"
exec "$TOOL_STUB" "$@"
STUB
chmod +x "$T/bin/flock" "$T/bin/tn-p2p-allow-sync"
export FLOCK_LOG="$T/flock.log"
export FLOCK_HELD="$T/flock.held"
export FLOCK_BIN="$T/bin/flock"
export LOCK_REC="$T/lockrec"
export TOOL_STUB="$T/tool.stub"
PATH="$T/bin:/usr/local/bin:/usr/bin:/bin"

grep -v '^main "\$@"$' "${TN_TEST_REPO}/firewall-setup.sh" > "$T/fw/firewall-setup.sh"
ln -s "${TN_TEST_REPO}/lib" "$T/fw/lib"
# shellcheck source=/dev/null
source "$T/fw/firewall-setup.sh"
set +e
WRITES="$T/writes"
tn_write_root_file() {
    printf '%s %s\n' "$1" "$2" >> "$WRITES"
    if [[ -n "${WRITE_FAIL:-}" && "$1" == "$WRITE_FAIL" ]]; then
        cat > /dev/null
        return 2
    fi
    mkdir -p "${1%/*}"
    cat > "$1"
}
tn_migrate_ownership() { return 0; }
_tn_root_layout_dir() { printf 'layout %s %s %s\n' "$1" "$2" "$3" >> "$WRITES"; mkdir -p "$1" && chmod "$3" "$1"; }
INSTALLS="$T/installs"
tn_p2p_allow_install() {
    printf 'install %s\n' "${1:-}" >> "$INSTALLS"
    [[ "${INSTALL_RC:-0}" -eq 0 ]] || return "$INSTALL_RC"
    cp "$T/bin/tn-p2p-allow-sync" "$TN_P2P_ALLOW_BIN"
}
detect_installed_nodes() { echo "telcoin.service"; }
fw_p2p_ports() { printf '49590 primary\n49594 worker-0\n'; }
caddy_serves_public_edge() { return 1; }
ip() { return 1; }
: > "$R/etc/systemd/system/telcoin.service"
printf 'peers:\n  - /ip4/192.0.2.1/udp/49590/quic-v1\n' > "$R/etc/telcoin/bootstrap-peers.yaml"
META="$R/etc/telcoin/.node-meta"
D="$FW_ALLOW_DIR"
BOOTU="$R/etc/systemd/system/telcoin-p2p-allow.service"
SYNCU="$R/etc/systemd/system/telcoin-p2p-allow-sync.service"
TIMERU="$R/etc/systemd/system/telcoin-p2p-allow-sync.timer"
# the nft the tool runs and the boot unit names (FW_ALLOW_NFT); the fixture keeps
# a copy of the nft stub there, under $R, and the PATH nft stays $T/bin/nft.
NFTBIN="/usr/sbin/nft"
# what a successful tool sync loads (the program shape of the tool's render).
ALLOW_PROG='table inet tn_p2p_allow {
    set allow_v4 { type ipv4_addr; }
    set allow_v6 { type ipv6_addr; }
    set static_v4 { type ipv4_addr; flags interval; }
    set static_v6 { type ipv6_addr; flags interval; }
    counter tn_accept_p2p_listed { }
    counter tn_drop_p2p_unlisted { }
}
flush table inet tn_p2p_allow
flush set inet tn_p2p_allow allow_v4
flush set inet tn_p2p_allow allow_v6
flush set inet tn_p2p_allow static_v4
flush set inet tn_p2p_allow static_v6
table inet tn_p2p_allow {
    chain input {
        type filter hook input priority -20; policy accept;
        udp dport { 49590 } ip saddr @allow_v4 counter name "tn_accept_p2p_listed" accept
        udp dport { 49590 } ip saddr @static_v4 counter name "tn_accept_p2p_listed" accept
        udp dport { 49590 } ip6 saddr @allow_v6 counter name "tn_accept_p2p_listed" accept
        udp dport { 49590 } ip6 saddr @static_v6 counter name "tn_accept_p2p_listed" accept
        udp dport { 49590 } counter name "tn_drop_p2p_unlisted" drop
    }
}
add element inet tn_p2p_allow allow_v4 {
    192.0.2.10,
    198.51.100.7
}
add element inet tn_p2p_allow allow_v6 { 2001:db8::1 }
add element inet tn_p2p_allow static_v4 { 203.0.113.0/24 }
add element inet tn_p2p_allow static_v6 {
    2001:db8:1::/48,
    2001:db8:2::5
}'
export TN_P2P_STUB_OUT_SYNC="result=applied reason= epoch=42 v4=10 v6=2 static=0 floor=1 keys=7 dns_skipped=0 unparsed=0"

# fixture META_LINES -- a fresh host: ufw on with blanket SSH and open P2P, no
# allowlist, the stub tool installed, the limit loaded as --enable leaves it.
fixture() {
    rm -rf "$R/.nft.table" "$R/.nft.allow" "$R/.systemctl.enabled" "$D" "$BOOTU" "$SYNCU" "$TIMERU" "$R/etc/telcoin/p2p-limit.nft" \
        "$R/etc/systemd/system/telcoin-p2p-limit.service" "$R/.ufw.n"
    printf 'allow 22/tcp\nallow 49590/udp\nallow 49594/udp\n' > "$R/etc/ufw/user.rules"
    printf 'ENABLED=yes\n' > "$R/etc/ufw/ufw.conf"
    printf 'DEFAULT_INPUT_POLICY="DROP"\n' > "$R/etc/default/ufw"
    printf '%s\n' "OWNERSHIP_LAYOUT=2" "NETWORK=mainnet" "RPC_PORT=8645" "$@" > "$META"
    cp "$T/bin/tn-p2p-allow-sync" "$TN_P2P_ALLOW_BIN"
    mkdir -p "$R/usr/sbin" && cp -f "$T/bin/nft" "${R}${NFTBIN}" && chmod 0755 "${R}${NFTBIN}"
    : > "$UFW_LOG"; : > "$NFT_LOG"; : > "$SYSTEMCTL_LOG"; : > "$WRITES"; : > "$INSTALLS"; : > "$FLOCK_LOG"; : > "$LOCK_REC"
    rm -f "$REC.log" "$FLOCK_HELD"
    FW_P2P_LOADED=false; FW_P2P_SRCS=(); FW_P2P_FROM=""; FW_COMMITTEE_ACTIVE=false; FW_ALLOW_INFLIGHT=""; FW_ALLOW_BIN_CHANGED=""
    unset TN_UPDATE_LOCK_KIND
    fw_p2p_limit_load
    fw_p2p_limit_sync telcoin.service > /dev/null 2>&1
    : > "$UFW_LOG"; : > "$NFT_LOG"; : > "$SYSTEMCTL_LOG"; : > "$WRITES"
}
# simulate_apply -- what the real tool's successful sync does to nft.
simulate_apply() { nft -f - <<< "$ALLOW_PROG" > /dev/null 2>&1; printf 'x\n' > "$D/current.nft"; }
snap() { cat "$R/etc/ufw/user.rules" "$R/etc/telcoin/p2p-limit.nft" "$R/etc/systemd/system/telcoin-p2p-limit.service" 2>/dev/null; cat "$R/.nft.table" 2>/dev/null; }
run() { RC=0; "$@" > "$T/out" 2>&1 || RC=$?; OUT="$(cat "$T/out")"; tn_release_update_lock > /dev/null 2>&1 || true; unset TN_UPDATE_LOCK_KIND; }
reclog() { grep -vx -- "--version" "$REC.log" 2>/dev/null; }
flocks() { grep " 8$" "$FLOCK_LOG"; }
# lock_held -- the tool calls that found the tool's lock held ("" when none did).
lock_held() { grep -v '^free ' "$LOCK_REC"; }
# enabled -- the units the systemctl stub has enabled; its `enable --now U`
# records --now as a unit too, which is not one.
enabled() { grep -vx -- "--now" "$R/.systemctl.enabled" 2>/dev/null; }
# check_in NAME STRING TEXT -- STRING appears somewhere in TEXT.
check_in() {
    CHECKS=$((CHECKS + 1))
    if grep -qF -- "$2" <<< "$3"; then
        printf "ok    %s\n" "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf "FAIL  %s\n      missing: %s\n      in:\n" "$1" "$2"
    printf "%s\n" "$3" | sed "s/^/        /"
    return 1
}

# --- the verb goes alone: the parser refuses every other flag before anything runs ----
# Run as a process (not root): the refusal comes before the root check.
parse_run() { PRC=0; POUT="$(bash "$TN_TEST_REPO/firewall-setup.sh" "$@" 2>&1)" || PRC=$?; }
parse_run --p2p-committee status --p2p-from 203.0.113.0/24
check "parser: --p2p-committee with --p2p-from exits 1" 1 "$PRC"
check_in "parser: --p2p-committee with --p2p-from is refused" "goes alone" "$POUT"
parse_run --p2p-committee on --ssh-anywhere
check "parser: --p2p-committee with --ssh-anywhere exits 1" 1 "$PRC"
check_in "parser: --p2p-committee with --ssh-anywhere is refused" "goes alone" "$POUT"
parse_run --p2p-committee status --json
check "parser: --p2p-committee with --json exits 1" 1 "$PRC"
check_in "parser: --p2p-committee with --json is refused" "goes alone" "$POUT"
parse_run --p2p-committee
check "parser: --p2p-committee without a verb exits 1" 1 "$PRC"
check_in "parser: --p2p-committee without a verb is refused" "takes on, off, auto, tick, sync or status" "$POUT"
parse_run --p2p-committee follow
check "parser: an unknown verb exits 1" 1 "$PRC"
check_in "parser: an unknown verb is named with the six" "takes on, off, auto, tick, sync or status (not follow)" "$POUT"
parse_run --p2p-committee auto --json
check "parser: auto with --json exits 1" 1 "$PRC"
check_lacks "parser: auto is a verb" "takes on, off" "$POUT"
check_in "parser: auto goes alone" "goes alone" "$POUT"
parse_run --p2p-committee=auto --json
check_lacks "parser: =auto is a verb" "takes on, off" "$POUT"

# --- on: happy path -------------------------------------------------------------
fixture
before="$(snap)"
run fw_committee_on
check_rc "on: rc 0" 0 "$RC"
check "on: tool calls (capture-floor, then one authoritative sync)" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --require-authoritative --wait 30" "$(reclog)"
check "on: config exact bytes" "# tn-p2p-allow-sync config, written by firewall-setup.sh
CONFIG_VERSION=1
RPC_PORT=8645
P2P_PORTS=49590,49594
P2P_ALLOW_FROM=" "$(cat "$D/config")"
check "on: state dir made root 0700" "layout ${D} root 0700" "$(grep '^layout' "$WRITES")"
check "on: writes (config 0600, three units 0644, meta)" "${D}/config 0600
${BOOTU} 0644
${SYNCU} 0644
${TIMERU} 0644
${META} 0600" "$(grep -v '^layout' "$WRITES")"
# the units first, then the limit teardown (fw_p2p_limit_sync in committee mode)
check "on: systemctl calls" "daemon-reload
enable telcoin-p2p-allow.service
enable --now telcoin-p2p-allow-sync.timer
disable --now telcoin-p2p-limit.service
daemon-reload" "$(grep -v '^is-' "$SYSTEMCTL_LOG")"
check "on: limit table gone" "no" "$(grep -qx 'table inet tn_p2p' <<< "$(nft list tables)" && echo yes || echo no)"
check "on: limit file and unit gone" "no" "$([[ -e "$R/etc/telcoin/p2p-limit.nft" || -e "$R/etc/systemd/system/telcoin-p2p-limit.service" ]] && echo yes || echo no)"
check "on: open P2P rules kept, nothing deleted" "allow 22/tcp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "on: no ufw delete" "delete" "$(cat "$UFW_LOG")"
check "on: limit reason committee" "off committee" "$(fw_p2p_limit_live)"
check_has "on: desired P2P hint" "49590/udp	Node P2P (primary)	committee allowlist" "$(desired_firewall_rules)"
check_has "on: P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
check "on: not in flight" "" "$FW_ALLOW_INFLIGHT"
check "on: no install (binary current)" "" "$(cat "$INSTALLS")"
check_in "on: summary line" "epoch 42: 10 IPv4 and 2 IPv6 sources (7 keys, 1 floor, 0 static)" "$OUT"
check "on: no flock (the tool locks itself)" "" "$(flocks)"
check_has "on: the tool's lock probed at the sync" "free --state-dir ${D} sync --require-authoritative --wait 30" "$(cat "$LOCK_REC")"
check "on: the tool's lock was free at every tool call" "" "$(lock_held)"
check "on: boot unit and timer enabled, the limit unit not" "telcoin-p2p-allow.service
telcoin-p2p-allow-sync.timer" "$(enabled)"
check "boot unit text" "# Written by firewall-setup.sh: loads the P2P committee allowlist (nftables
# table inet tn_p2p_allow) at boot from the program tn-p2p-allow-sync last
# applied. firewall-setup.sh --p2p-committee off removes it.
[Unit]
Description=Telcoin Network P2P committee allowlist (nftables table inet tn_p2p_allow)
After=ufw.service network-pre.target
Before=telcoin.service
RequiresMountsFor=/var/lib/telcoin-p2p-allow
ConditionPathExists=/var/lib/telcoin-p2p-allow/current.nft

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /var/lib/telcoin-p2p-allow/current.nft
ExecStop=-/usr/sbin/nft delete table inet tn_p2p_allow
CapabilityBoundingSet=CAP_NET_ADMIN
RestrictAddressFamilies=AF_NETLINK AF_UNIX
IPAddressDeny=any
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
NoNewPrivileges=yes
ProtectProc=invisible
ProtectKernelTunables=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictNamespaces=yes
RestrictRealtime=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
LimitCORE=0

[Install]
WantedBy=multi-user.target" "$(cat "$BOOTU")"
check "sync unit text" "# Written by firewall-setup.sh: one tn-p2p-allow-sync run, which brings the
# P2P committee allowlist in line with the admission snapshot of the node.
# telcoin-p2p-allow-sync.timer starts it; firewall-setup.sh --p2p-committee off
# removes it.
[Unit]
Description=Telcoin Network P2P committee allowlist sync (tn-p2p-allow-sync)
After=network-online.target telcoin.service telcoin-p2p-allow.service

[Service]
Type=oneshot
ExecStart=/usr/local/libexec/telcoin/tn-p2p-allow-sync sync
ExecStartPost=-/usr/bin/sed -n 's/^KEPT=/P2P floor keeps addresses that no source file names now: /p' /var/lib/telcoin-p2p-allow/floor-notes
SuccessExitStatus=3 4
UnsetEnvironment=TN_BLS_PASSPHRASE
UMask=0077
TimeoutStartSec=90
SyslogIdentifier=tn-p2p-allow
ProtectSystem=strict
ReadWritePaths=/var/lib/telcoin-p2p-allow
ReadOnlyPaths=-/var/lib/telcoin-p2p-allow/config -/var/lib/telcoin-p2p-allow/floor
InaccessiblePaths=/etc/telcoin -/var/lib/telcoin
CapabilityBoundingSet=CAP_NET_ADMIN
AmbientCapabilities=CAP_NET_ADMIN
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
IPAddressDeny=any
IPAddressAllow=localhost
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
NoNewPrivileges=yes
ProtectProc=invisible
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictNamespaces=yes
RestrictRealtime=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
MemoryMax=128M
CPUQuota=20%
TasksMax=32
LimitCORE=0" "$(cat "$SYNCU")"
check "timer unit text" "# Written by firewall-setup.sh: starts telcoin-p2p-allow-sync.service two minutes
# after boot, then five minutes after each run.
[Unit]
Description=Telcoin Network P2P committee allowlist sync timer

[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
AccuracySec=15s
RandomizedDelaySec=30s
Unit=telcoin-p2p-allow-sync.service

[Install]
WantedBy=timers.target" "$(cat "$TIMERU")"
check_has "boot: ConditionPathExists" "ConditionPathExists=/var/lib/telcoin-p2p-allow/current.nft" "$(cat "$BOOTU")"
check_has "boot: Before node" "Before=telcoin.service" "$(cat "$BOOTU")"
check_has "boot: ExecStart" "ExecStart=/usr/sbin/nft -f /var/lib/telcoin-p2p-allow/current.nft" "$(cat "$BOOTU")"
check_has "boot: ExecStop" "ExecStop=-/usr/sbin/nft delete table inet tn_p2p_allow" "$(cat "$BOOTU")"
check_lacks "boot: not the nft on PATH" "$(command -v nft)" "$(cat "$BOOTU")"
check_lacks "boot: no ProtectKernelModules" "ProtectKernelModules" "$(cat "$BOOTU")"
check_has "boot: WantedBy" "WantedBy=multi-user.target" "$(cat "$BOOTU")"
check_has "sync: After" "After=network-online.target telcoin.service telcoin-p2p-allow.service" "$(cat "$SYNCU")"
check_has "sync: ExecStart" "ExecStart=/usr/local/libexec/telcoin/tn-p2p-allow-sync sync" "$(cat "$SYNCU")"
check_has "sync: SuccessExitStatus" "SuccessExitStatus=3 4" "$(cat "$SYNCU")"
check_has "sync: AmbientCapabilities" "AmbientCapabilities=CAP_NET_ADMIN" "$(cat "$SYNCU")"
check_has "sync: InaccessiblePaths" "InaccessiblePaths=/etc/telcoin -/var/lib/telcoin" "$(cat "$SYNCU")"
check_has "sync: ReadOnlyPaths" "ReadOnlyPaths=-/var/lib/telcoin-p2p-allow/config -/var/lib/telcoin-p2p-allow/floor" "$(cat "$SYNCU")"
check_lacks "sync: no [Install]" "[Install]" "$(cat "$SYNCU")"
check_has "timer: OnUnitActiveSec" "OnUnitActiveSec=5min" "$(cat "$TIMERU")"
check_lacks "units: no fixture prefix" "$R" "$(cat "$BOOTU" "$SYNCU" "$TIMERU")"

# --- sync: units unchanged, one plain sync ------------------------------------------
: > "$SYSTEMCTL_LOG"; : > "$WRITES"; rm -f "$REC.log"; : > "$LOCK_REC"
run fw_committee_sync
check_rc "sync: rc 0" 0 "$RC"
check "sync: tool calls" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --wait 30" "$(reclog)"
check_has "sync: the tool's lock probed at the sync" "free --state-dir ${D} sync --wait 30" "$(cat "$LOCK_REC")"
check "sync: the tool's lock was free at every tool call" "" "$(lock_held)"
check "sync: no flock" "" "$(flocks)"
check "sync: config rewritten only" "${D}/config 0600" "$(grep -v '^layout' "$WRITES")"
check_lacks "sync: no daemon-reload when the units are current" "daemon-reload" "$(cat "$SYSTEMCTL_LOG")"
check_in "sync: report" "P2P committee allowlist applied: epoch 42" "$OUT"
# a unit that differs is rewritten, then daemon-reload
printf 'old\n' > "$TIMERU"; : > "$SYSTEMCTL_LOG"; : > "$WRITES"
run fw_committee_sync quiet
check_rc "sync quiet: rc 0" 0 "$RC"
check "sync quiet: says nothing" "" "$OUT"
check "sync quiet: only the timer rewritten" "${D}/config 0600
${TIMERU} 0644" "$(grep -v '^layout' "$WRITES")"
check_has "sync quiet: daemon-reload" "daemon-reload" "$(cat "$SYSTEMCTL_LOG")"
# a pin change reinstalls, then syncs once
rm -f "$REC.log"
TN_P2P_STUB_VERSION=0.0.9 run fw_committee_sync
check "sync: pin differs -> install" "install fw_baseline_say" "$(cat "$INSTALLS")"
check "sync: pin differs -> one plain sync after the install" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --wait 30" "$(reclog)"
: > "$INSTALLS"
# stale and busy are rc 3
rm -f "$REC.log"
TN_P2P_STUB_RC_SYNC=3 TN_P2P_STUB_OUT_SYNC="result=stale reason=rpc-unreachable epoch=42 v4=10 v6=2 static=0 floor=1 keys=7 dns_skipped=0 unparsed=0" run fw_committee_sync
check_rc "sync: stale rc 3" 3 "$RC"
check_in "sync: stale says why" "kept its last-good set: the node RPC does not answer" "$OUT"
TN_P2P_STUB_RC_SYNC=4 run fw_committee_sync
check_rc "sync: busy rc 3" 3 "$RC"
TN_P2P_STUB_RC_SYNC=2 run fw_committee_sync
check_rc "sync: error rc 2" 2 "$RC"
# the nft the tool runs gone: sync writes no unit, runs no sync, and names the path
rm -f "$REC.log"; rm -f "${R}${NFTBIN}"
run fw_committee_sync
check_rc "sync: no /usr/sbin/nft rc 2" 2 "$RC"
check_in "sync: no /usr/sbin/nft names it" "/usr/sbin/nft is missing or not executable (the path tn-p2p-allow-sync runs), so the P2P committee allowlist units were not written" "$OUT"
check_lacks "sync: no /usr/sbin/nft, no sync run" " sync " " $(reclog) "
mkdir -p "$R/usr/sbin" && cp -f "$T/bin/nft" "${R}${NFTBIN}" && chmod 0755 "${R}${NFTBIN}"
# on while on is a resync; a stale one is still rc 0
rm -f "$REC.log"
TN_P2P_STUB_RC_SYNC=3 run fw_committee_on
check_rc "on while on: stale resync rc 0" 0 "$RC"
check "on while on: one plain sync" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --wait 30" "$(reclog)"
# a resync whose floor would lose an address it has keeps the saved floor (no
# capture into the state dir), names the address and --accept-floor-shrink, and
# still rewrites the units and syncs with that floor: rc 4, quiet or not, and 4
# over a stale or busy sync; on while on is rc 0. With that flag (FW_FLOOR_SHRINK)
# the capture goes through, and so does one whose floor only grows
printf '# floor 1\n192.0.2.50\n198.18.0.77\n' > "$D/floor"
rm -f "$REC.log" "$SYNCU"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" run fw_committee_sync
check_rc "sync, the floor would shrink: rc 4" 4 "$RC"
check_in "sync, the floor would shrink: the address named, the sync goes on" "so it keeps 198.18.0.77: none of the files it is taken from (/etc/telcoin/bootstrap-peers.yaml) holds them now. The sync goes on with the floor it had, so they stay allowed" "$OUT"
check_in "sync, the floor would shrink: the flag named" "firewall-setup.sh --p2p-committee sync --accept-floor-shrink" "$OUT"
check_lacks "sync, the floor would shrink: never says the inputs were not written" "inputs could not be written" "$OUT"
check "sync, the floor would shrink: no capture into the state dir, one sync, the floor kept, the unit rewritten" "0|1|192.0.2.50 198.18.0.77|yes" \
    "$(reclog | grep -c -- "^--state-dir ${D} capture-floor")|$(reclog | grep -c -- "^--state-dir ${D} sync --wait 30$")|$(grep -v '^#' "$D/floor" | tr '\n' ' ' | sed 's/ $//')|$([[ -e "$SYNCU" ]] && echo yes || echo no)"
check_in "sync, the floor would shrink: the sync's own line" "P2P committee allowlist applied: epoch 42" "$OUT"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" run fw_committee_sync quiet
check "sync quiet, the floor would shrink: rc 4, still said" "4|yes" "$RC|$(grep -qF 'so it keeps 198.18.0.77' <<< "$OUT" && echo yes || echo no)"
TN_P2P_STUB_RC_SYNC=3 TN_P2P_STUB_OUT_SYNC="result=stale reason=rpc-unreachable epoch=42 v4=10 v6=2 static=0 floor=1 keys=7 dns_skipped=0 unparsed=0" \
    TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" run fw_committee_sync
check_rc "sync, the floor would shrink, stale: rc 4" 4 "$RC"
TN_P2P_STUB_RC_SYNC=2 TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" run fw_committee_sync
check_rc "sync, the floor would shrink, the sync fails: rc 2" 2 "$RC"
rm -f "$REC.log"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" run fw_committee_on
check "on while on, the floor would shrink: rc 0, one sync, the floor kept" "0|1|192.0.2.50 198.18.0.77" \
    "$RC|$(reclog | grep -c -- "^--state-dir ${D} sync --wait 30$")|$(grep -v '^#' "$D/floor" | tr '\n' ' ' | sed 's/ $//')"
rm -f "$REC.log"
FW_FLOOR_SHRINK=true TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" run fw_committee_sync
check_rc "sync --accept-floor-shrink: rc 0" 0 "$RC"
check "sync --accept-floor-shrink: one capture, one sync, the smaller floor" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --wait 30|192.0.2.50" "$(reclog)|$(grep -v '^#' "$D/floor")"
rm -f "$REC.log"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50
198.18.0.77" run fw_committee_sync
check_rc "sync, the floor grows: rc 0" 0 "$RC"
check "sync, the floor grows: captured, then one sync" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --wait 30" "$(reclog | sed 1d)"
rm -f "$D/floor"

# --- status report --------------------------------------------------------------------
printf 'STATUS_VERSION=1\nRESULT=applied\nEPOCH=42\nALLOWED_V4=10\nALLOWED_V6=2\nKEYS=7\nFLOOR=1\nSTALE_SINCE=\nSTALE_REASON=\n' > "$D/status"
TN_P2P_STUB_OUT_STATUS="$(printf 'RESULT=applied\nEPOCH=42\nALLOWED_V4=10\nALLOWED_V6=2\nKEYS=7\nFLOOR=1\nLOADED=true\nAGE_SECS=31\nSTALE=false\nCOUNTER_ACCEPT_PACKETS=5\nCOUNTER_DROP_PACKETS=9')" run fw_committee_report
check_in "report: loaded" "table inet tn_p2p_allow holds 10 IPv4 and 2 IPv6 sources (7 keys, 1 floor), epoch 42" "$OUT"
check_in "report: counters" "5 packets accepted from listed sources, 9 dropped" "$OUT"
check_in "report: age" "last good one 31s ago" "$OUT"
printf '# floor 1\n192.0.2.50\n198.18.0.77\n' > "$D/floor"
printf 'KEPT=198.18.0.77,192.0.2.1\n' > "$D/floor-notes"
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nFLOOR=2')" run fw_committee_report
check_in "report: the floor's addresses" "allowlist floor: 192.0.2.50 198.18.0.77 (" "$OUT"
check_in "report: a kept floor warns with the address, why and the flag" "floor keeps 198.18.0.77 192.0.2.1, which none of its source files names now" "$OUT"
check_in "report: a kept floor names the flag" "--p2p-committee sync --accept-floor-shrink" "$OUT"
rm -f "$D/floor-notes"
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nFLOOR=2')" run fw_committee_report
check_lacks "report: no note, no kept-floor warning" "floor keeps" "$OUT"
rm -f "$D/floor"
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=false\nSTALE=true\nSTALE_SINCE=1700000000\nSTALE_REASON=rpc-method-missing')" run fw_committee_report
check_in "report: not loaded is an error" "is not loaded, so P2P is open to every source" "$OUT"
check_in "report: rpc-method-missing at once" "P2P committee allowlist: this node release lacks tn_admissionSnapshot, or tn is not in its --http.api; update the node or add tn to --http.api; the last-good set stays loaded" "$OUT"
check "reason text: rpc-method-missing byte for byte" \
    "this node release lacks tn_admissionSnapshot, or tn is not in its --http.api; update the node or add tn to --http.api" \
    "$(fw_allow_reason_text rpc-method-missing)"
# the four reasons check-node reports at once warn here at once too, before the
# tool reports STALE=true; any other reason waits for it.
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nSTALE=false\nSTALE_SINCE=1700000000\nSTALE_REASON=epoch-regressed')" run fw_committee_report
check_in "report: epoch-regressed at once" "P2P committee allowlist: the node reports an epoch below the one the allowlist was built from (epoch-regressed); it clears by itself once the node's tracked epoch is back at or above the applied one (after a startup record-sync replay); if it persists past 2 epochs, recover with --p2p-committee off, then --p2p-committee on; the last-good set stays loaded" "$OUT"
check_lacks "report: epoch-regressed is not reported as stale" "stale since" "$OUT"
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nSTALE=false\nSTALE_SINCE=1700000000\nSTALE_REASON=state-invalid')" run fw_committee_report
check_in "report: state-invalid at once" "P2P committee allowlist: tn-p2p-allow-sync cannot read its own state.json (state-invalid), so every sync fails; recover with --p2p-committee off, then --p2p-committee on; the last-good set stays loaded" "$OUT"
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nSTALE=false\nSTALE_SINCE=1700000000\nSTALE_REASON=snapshot-version-2')" run fw_committee_report
check_in "report: snapshot-version-* at once" "P2P committee allowlist: the node serves a snapshot version this tool does not read (snapshot-version-2)" "$OUT"
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nSTALE=false\nSTALE_SINCE=1700000000\nSTALE_REASON=rpc-unreachable')" run fw_committee_report
check_lacks "report: another reason waits for STALE=true" "rpc-unreachable" "$OUT"
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nSTALE=true\nSTALE_SINCE=1700000000\nSTALE_REASON=rpc-unreachable')" run fw_committee_report
check_in "report: another reason once STALE=true" "stale since 1700000000: the node RPC does not answer on 127.0.0.1 (rpc-unreachable)" "$OUT"
# A failed last sync (RESULT=error, from the status file when the live answer has
# none) warns at once with its reason, in check-node's words, before the tool
# reports STALE=true; the unit's failed run is then not said again.
FIX="sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee sync"
printf 'STATUS_VERSION=1\nRESULT=error\nEPOCH=42\nSTALE_SINCE=1700000000\nSTALE_REASON=nft-apply-failed\n' > "$D/status"
export SYSTEMCTL_SHOW='Result=exit-code
ExecMainStatus=2'
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nSTALE=false')" run fw_committee_report
check_in "report: RESULT=error at once, its reason named" "[WARN] P2P committee allowlist: its last sync failed (nft-apply-failed, failing since 1700000000), so it keeps its last-good set until a sync succeeds; see journalctl -u telcoin-p2p-allow-sync.service -n 20, then run: ${FIX}" "$OUT"
check_lacks "report: RESULT=error: the failed unit run is not said again" "the last run of" "$OUT"
TN_P2P_STUB_OUT_STATUS="$(printf 'RESULT=error\nLOADED=true\nSTALE=true\nSTALE_SINCE=1700000000\nSTALE_REASON=config-invalid')" run fw_committee_report
check_in "report: RESULT=error with STALE=true: the failed sync" "its last sync failed (config-invalid, failing since 1700000000)" "$OUT"
check_lacks "report: RESULT=error with STALE=true: not also stale" "stale since" "$OUT"
TN_P2P_STUB_OUT_STATUS="$(printf 'RESULT=error\nLOADED=true\nSTALE=false\nSTALE_SINCE=\nSTALE_REASON=')" run fw_committee_report
check_in "report: RESULT=error without a reason" "P2P committee allowlist: its last sync failed, so it keeps its last-good set until a sync succeeds; see journalctl" "$OUT"
TN_P2P_STUB_OUT_STATUS="$(printf 'RESULT=error\nLOADED=true\nSTALE=false\nSTALE_SINCE=1700000000\nSTALE_REASON=state-invalid')" run fw_committee_report
check_in "report: RESULT=error state-invalid: its own words" "tn-p2p-allow-sync cannot read its own state.json (state-invalid)" "$OUT"
check_lacks "report: RESULT=error state-invalid: said once" "its last sync failed" "$OUT"
check_lacks "report: RESULT=error state-invalid: no unit line" "the last run of" "$OUT"
# A failed run of the sync unit that left no RESULT=error (in the sandbox, on an
# unsafe state dir) warns at once too, in check-node's words; exit 3 (stale), 4
# (busy) and 0 are the unit's success.
printf 'STATUS_VERSION=1\nRESULT=applied\nEPOCH=42\nSTALE_SINCE=\nSTALE_REASON=\n' > "$D/status"
LIVE_OK="$(printf 'LOADED=true\nSTALE=false\nAGE_SECS=31')"
TN_P2P_STUB_OUT_STATUS="$LIVE_OK" run fw_committee_report
check_in "report: failed unit run (exit 2) at once" "[WARN] P2P committee allowlist: the last run of telcoin-p2p-allow-sync.service failed (it exited with status 2), so the allowlist keeps its last-good set until a sync succeeds; see journalctl -u telcoin-p2p-allow-sync.service -n 20, then run: ${FIX}" "$OUT"
check_lacks "report: failed unit run: no failed sync line" "its last sync failed" "$OUT"
check_in "report: the unit read asks systemctl for Result and ExecMainStatus" "show -p Result -p ExecMainStatus telcoin-p2p-allow-sync.service" "$(cat "$SYSTEMCTL_LOG")"
export SYSTEMCTL_SHOW='ExecMainStatus=9
Result=signal'
TN_P2P_STUB_OUT_STATUS="$LIVE_OK" run fw_committee_report
check_in "report: failed unit run (signal)" "telcoin-p2p-allow-sync.service failed (it was killed by signal 9), so" "$OUT"
export SYSTEMCTL_SHOW='Result=timeout
ExecMainStatus=0'
TN_P2P_STUB_OUT_STATUS="$LIVE_OK" run fw_committee_report
check_in "report: failed unit run (systemd result)" "telcoin-p2p-allow-sync.service failed (systemd result timeout), so" "$OUT"
for u in 'Result=exit-code ExecMainStatus=3' 'Result=exit-code ExecMainStatus=4' 'Result=exit-code ExecMainStatus=0' 'Result=success ExecMainStatus=0' 'ExecMainStatus=1'; do
    export SYSTEMCTL_SHOW="${u% *}
${u#* }"
    TN_P2P_STUB_OUT_STATUS="$LIVE_OK" run fw_committee_report
    check_lacks "report: no unit warning for ${u}" "the last run of" "$OUT"
done
unset SYSTEMCTL_SHOW
TN_P2P_STUB_OUT_STATUS="$LIVE_OK" run fw_committee_report
check_lacks "report: no unit warning when systemd says nothing" "the last run of" "$OUT"

# --- off: kill switch ------------------------------------------------------------------
simulate_apply
rm -f "$REC.log"; : > "$SYSTEMCTL_LOG"; : > "$NFT_LOG"
run fw_committee_off
check_rc "off: rc 0" 0 "$RC"
check "off: never runs the tool" "" "$(reclog)"
check "off: user.rules and limit files as before on" "$before" "$(snap)"
check "off: units gone" "no" "$([[ -e "$BOOTU" || -e "$SYNCU" || -e "$TIMERU" ]] && echo yes || echo no)"
check "off: state dir gone" "no" "$([[ -e "$D" ]] && echo yes || echo no)"
check "off: binary gone" "no" "$([[ -e "$TN_P2P_ALLOW_BIN" ]] && echo yes || echo no)"
check_lacks "off: table gone" "tn_p2p_allow" "$(nft list tables)"
check "off: flock -w 30 on fd 8, then unlock" "-w 30 8
-u 8" "$(flocks)"
check "off: the tool's lock released" "no" "$([[ -e "$FLOCK_HELD" ]] && echo yes || echo no)"
check "off: the limit unit enabled again, the allowlist units not" "telcoin-p2p-limit.service" "$(enabled)"
# the limit and its boot unit come back before the allowlist units go
check "off: systemctl order" "daemon-reload
enable telcoin-p2p-limit.service
disable --now telcoin-p2p-allow-sync.timer
stop telcoin-p2p-allow-sync.service
disable --now telcoin-p2p-allow.service
daemon-reload" "$(grep -v '^is-' "$SYSTEMCTL_LOG")"
check_has "off: P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check_lacks "off: P2P_COMMITTEE=on gone" "P2P_COMMITTEE=on" "$(cat "$META")"
run fw_committee_off
check_rc "off again: rc 0" 0 "$RC"
check_in "off again: nothing to do" "off already" "$OUT"
# the stub tool's probe sees a lock that is held
: > "$LOCK_REC"; : > "$FLOCK_HELD"
"$T/bin/tn-p2p-allow-sync" --version > /dev/null 2>&1
rm -f "$FLOCK_HELD"
check "lock probe: a held lock is seen" "held --version" "$(cat "$LOCK_REC")"

# --- on/off with a static list: off opens P2P to every source ---------------------------
# The host took only the list on P2P before committee mode; the kill switch must
# not cut off the committee peers the allowlist admitted, so it ends where a
# host without a list starts: open rules and the new-flow limit.
fixture
open_before="$(snap)"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
before="$(snap)"
: > "$UFW_LOG"
run fw_committee_on
check_rc "on (list): rc 0" 0 "$RC"
check_has "on (list): config static list" "P2P_ALLOW_FROM=203.0.113.0/24" "$(cat "$D/config")"
check "on (list): open rules added, per-source rules kept" "allow 22/tcp
allow from 203.0.113.0/24 to any port 49590 proto udp
allow from 203.0.113.0/24 to any port 49594 proto udp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "on (list): no ufw delete" "delete" "$(cat "$UFW_LOG")"
simulate_apply
: > "$UFW_LOG"
run fw_committee_off
check_rc "off (list): rc 0" 0 "$RC"
check "off (list): open rules and the limit, as a host without a list" "$open_before" "$(snap)"
check "off (list): every open rule goes in before any per-source rule goes" "allow 49590/udp
allow 49594/udp
delete allow from 203.0.113.0/24 to any port 49590 proto udp
delete allow from 203.0.113.0/24 to any port 49594 proto udp" "$(cat "$UFW_LOG")"
check_has "off (list): P2P_ALLOW_FROM kept" "P2P_ALLOW_FROM=203.0.113.0/24" "$(cat "$META")"
check_has "off (list): P2P_PER_SOURCE=off recorded" "P2P_PER_SOURCE=off" "$(cat "$META")"
check_in "off (list): says P2P is open to every source" "UDP 49590 and 49594 are open to every source" "$OUT"
check_in "off (list): names the command that applies the list again" "--enable --p2p-from 203.0.113.0/24" "$OUT"
check "off (list): the P2P source list of later runs is empty" "" "$(fw_sources p2p)"
FW_P2P_FROM="198.51.100.0/24"
check "off (list): a --p2p-from list still counts" "198.51.100.0/24" "$(fw_sources p2p)"
FW_P2P_FROM=""

# --- off without a list: no P2P_PER_SOURCE ----------------------------------------------
fixture
run fw_committee_on
simulate_apply
run fw_committee_off
check_rc "off (no list): rc 0" 0 "$RC"
check_lacks "off (no list): no P2P_PER_SOURCE" "P2P_PER_SOURCE" "$(cat "$META")"
check_in "off (no list): says P2P is open to every source" "UDP 49590 and 49594 are open to every source" "$OUT"
check_in "off (no list): names the command for a list" "--enable --p2p-from <list>" "$OUT"

# --- on with a static list, a step after the sync fails: the per-source rules come back -
# The undo of an unfinished on is not the kill switch: P2P goes back to the list.
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
before="$(snap)"
WRITE_FAIL="$SYNCU" run fw_committee_on
check_rc "on (list) undone: rc 2" 2 "$RC"
check "on (list) undone: user.rules and limit files as before" "$before" "$(snap)"
check_lacks "on (list) undone: no P2P_PER_SOURCE" "P2P_PER_SOURCE" "$(cat "$META")"

# --- off with a static list, .node-meta not writable: open now, P2P_COMMITTEE stays on --
fixture
open_before="$(snap)"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
run fw_committee_on
simulate_apply
WRITE_FAIL="$META" run fw_committee_off
check_rc "off (list, meta write fails): rc 3" 3 "$RC"
check_in "off (list, meta write fails): says P2P_PER_SOURCE=off was not written" "P2P_PER_SOURCE=off could not be written" "$OUT"
check "off (list, meta write fails): P2P open all the same" "$open_before" "$(snap)"
check_has "off (list, meta write fails): P2P_COMMITTEE stays on" "P2P_COMMITTEE=on" "$(cat "$META")"
run fw_committee_off
check_rc "off (list, meta write fails): the rerun finishes, rc 0" 0 "$RC"
check_has "off (list, meta write fails): the rerun records P2P_PER_SOURCE=off" "P2P_PER_SOURCE=off" "$(cat "$META")"
check_has "off (list, meta write fails): the rerun records P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"

# --- off with a stored list it cannot use: P2P opens all the same -----------------------
# off applies no list, so neither an invalid entry nor the key set twice may
# stop it; the stored value stays as it is, and a warning says so.
fixture
open_before="$(snap)"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
run fw_committee_on
simulate_apply
meta_set P2P_ALLOW_FROM "203.0.113.0/24,10.0.0.0300" > /dev/null 2>&1
FW_P2P_LOADED=false
run fw_committee_off
check_rc "off (invalid list): rc 0" 0 "$RC"
check "off (invalid list): open rules and the limit, as a host without a list" "$open_before" "$(snap)"
check_lacks "off (invalid list): table gone" "tn_p2p_allow" "$(nft list tables)"
check_has "off (invalid list): P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check_has "off (invalid list): the stored value stays as it was" "P2P_ALLOW_FROM=203.0.113.0/24,10.0.0.0300" "$(cat "$META")"
check_in "off (invalid list): warns that the list is not usable" "P2P_ALLOW_FROM in .node-meta is not usable" "$OUT"
check_lacks "off (invalid list): never offers the bad list as the way back" "--p2p-from 203.0.113.0/24,10.0.0.0300" "$OUT"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
run fw_committee_on
simulate_apply
printf 'P2P_ALLOW_FROM=203.0.113.0/24\n' >> "$META"
FW_P2P_LOADED=false
run fw_committee_off
check_rc "off (list set twice): rc 0" 0 "$RC"
check "off (list set twice): open rules in, per-source rules left" "allow 22/tcp
allow from 203.0.113.0/24 to any port 49590 proto udp
allow from 203.0.113.0/24 to any port 49594 proto udp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "off (list set twice): table gone" "tn_p2p_allow" "$(nft list tables)"
check "off (list set twice): the limit is back" "yes" "$([[ -e "$R/etc/telcoin/p2p-limit.nft" ]] && echo yes || echo no)"
check_has "off (list set twice): P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check "off (list set twice): both lines stay" "2" "$(grep -c '^P2P_ALLOW_FROM=' "$META")"
check_in "off (list set twice): warns that the list is not usable" "P2P_ALLOW_FROM in .node-meta is not usable" "$OUT"

# --- off: a failed ufw call does not stop the other P2P rules -----------------------------
# A ufw shim in front of the stub refuses the one call UFW_REFUSE names. The open
# rules were removed by hand, so the ports depend on off adding them.
mkdir -p "$T/ufwshim"
cat > "$T/ufwshim/ufw" <<'STUB'
#!/bin/sh
[ "$*" = "${UFW_REFUSE:-}" ] && exit 1
exec "$UFW_STUB" "$@"
STUB
chmod +x "$T/ufwshim/ufw"
export UFW_STUB="$T/bin/ufw"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
run fw_committee_on
simulate_apply
ufw delete allow 49590/udp > /dev/null; ufw delete allow 49594/udp > /dev/null; : > "$UFW_LOG"
UFW_REFUSE="delete allow from 203.0.113.0/24 to any port 49590 proto udp" PATH="$T/ufwshim:$PATH" run fw_committee_off
check_rc "off (a per-source delete fails): rc 3" 3 "$RC"
check "off (a per-source delete fails): both open rules first" "allow 49590/udp
allow 49594/udp" "$(sed -n 1,2p "$UFW_LOG")"
check_has "off (a per-source delete fails): 49590 open" "allow 49590/udp" "$(cat "$R/etc/ufw/user.rules")"
check_has "off (a per-source delete fails): 49594 open" "allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "off (a per-source delete fails): the next delete still ran" "allow from 203.0.113.0/24 to any port 49594 proto udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "off (a per-source delete fails): table gone" "tn_p2p_allow" "$(nft list tables)"
check_has "off (a per-source delete fails): P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check_in "off (a per-source delete fails): names the rule left and its delete" "Delete them with: sudo ufw delete allow from 203.0.113.0/24 to any port 49590 proto udp" "$OUT"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
run fw_committee_on
simulate_apply
ufw delete allow 49590/udp > /dev/null; ufw delete allow 49594/udp > /dev/null; : > "$UFW_LOG"
UFW_REFUSE="allow 49590/udp" PATH="$T/ufwshim:$PATH" run fw_committee_off
check_rc "off (an open rule fails): rc 3" 3 "$RC"
check_has "off (an open rule fails): the next port still opened" "allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_has "off (an open rule fails): its per-source rule kept" "allow from 203.0.113.0/24 to any port 49590 proto udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "off (an open rule fails): the opened port's per-source rule gone" "allow from 203.0.113.0/24 to any port 49594 proto udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "off (an open rule fails): table gone, it only ever drops" "tn_p2p_allow" "$(nft list tables)"
check_in "off (an open rule fails): names the port and the command" "ufw allow failed for UDP 49590" "$OUT"
check_in "off (an open rule fails): the command that adds it" "--enable" "$OUT"

# --- on refusals: nothing changed -------------------------------------------------------
fixture
before="$(snap)"
TN_P2P_STUB_RC_SYNC=1 TN_P2P_STUB_OUT_SYNC="result=stale reason=rpc-method-missing epoch= v4=0 v6=0 static=0 floor=1 keys=0 dns_skipped=0 unparsed=0" run fw_committee_on
check_rc "on refused (rpc-method-missing): rc 1" 1 "$RC"
check_in "on refused: the message" "P2P committee mode was not turned on: this node release lacks tn_admissionSnapshot, or tn is not in its --http.api; update the node or add tn to --http.api. Nothing was changed." "$OUT"
check "on refused: state dir removed" "no" "$([[ -e "$D" ]] && echo yes || echo no)"
check "on refused: no unit" "no" "$([[ -e "$BOOTU" || -e "$SYNCU" || -e "$TIMERU" ]] && echo yes || echo no)"
check "on refused: no ufw call" "" "$(grep -v '^status' "$UFW_LOG")"
check "on refused: rules and limit as before" "$before" "$(snap)"
check_lacks "on refused: no P2P_COMMITTEE" "P2P_COMMITTEE" "$(cat "$META")"
check "on refused: binary kept (it was there)" "yes" "$([[ -x "$TN_P2P_ALLOW_BIN" ]] && echo yes || echo no)"
TN_P2P_STUB_RC_SYNC=1 TN_P2P_STUB_OUT_SYNC="result=stale reason=empty-set epoch=42 v4=0 v6=0 static=0 floor=1 keys=0 dns_skipped=0 unparsed=0" run fw_committee_on
check_in "on refused (empty-set): the message" "the snapshot lists no addresses beyond the floor and static list" "$OUT"
# the binary missing: installed, and removed again by a refusal
rm -f "$TN_P2P_ALLOW_BIN"
TN_P2P_STUB_RC_SYNC=1 run fw_committee_on
check "on refused (fresh install): installed once" "install fw_baseline_say" "$(cat "$INSTALLS")"
check "on refused (fresh install): binary removed again" "no" "$([[ -e "$TN_P2P_ALLOW_BIN" ]] && echo yes || echo no)"
# install refused: nothing changed
: > "$INSTALLS"
rm -f "$REC.log"; rm -f "$TN_P2P_ALLOW_BIN"
INSTALL_RC=1 run fw_committee_on
check_rc "on: install refused rc 1" 1 "$RC"
check "on: install refused, no tool call" "" "$(reclog | grep -v '^--version$')"
check "on: install refused, no state dir" "no" "$([[ -e "$D" ]] && echo yes || echo no)"
cp "$T/bin/tn-p2p-allow-sync" "$TN_P2P_ALLOW_BIN"
# the binary missing: installed, then on goes through
fixture
rm -f "$TN_P2P_ALLOW_BIN"
run fw_committee_on
check_rc "on (binary missing): rc 0" 0 "$RC"
check "on (binary missing): installed once" "install fw_baseline_say" "$(cat "$INSTALLS")"
check "on (binary missing): at the libexec path" "${R}/usr/local/libexec/telcoin/tn-p2p-allow-sync yes" \
    "${TN_P2P_ALLOW_BIN} $([[ -x "$TN_P2P_ALLOW_BIN" ]] && echo yes || echo no)"
check "on (binary missing): then capture-floor and one authoritative sync" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --require-authoritative --wait 30" "$(reclog)"
check_has "on (binary missing): P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
# preconditions
fixture
detect_installed_nodes() { echo "none"; }
run fw_committee_on
check_rc "on: no node rc 1" 1 "$RC"
detect_installed_nodes() { echo "telcoin.service"; }
printf 'ENABLED=no\n' > "$R/etc/ufw/ufw.conf"
run fw_committee_on
check_rc "on: ufw inactive rc 1" 1 "$RC"
printf 'ENABLED=yes\n' > "$R/etc/ufw/ufw.conf"
# a tool taken off PATH (hash -r: bash would still find it at the old path)
mv "$T/bin/nft" "$T/nft.off"; hash -r
if command -v nft > /dev/null 2>&1; then
    skip "on: no nft rc 1" "an nft outside the fixture is on PATH ($(command -v nft))"
else
    run fw_committee_on
    check_rc "on: no nft on PATH rc 1" 1 "$RC"
    check_in "on: no nft on PATH says why" "nft is not on PATH (not found), and firewall-setup.sh runs it from there" "$OUT"
fi
mv "$T/nft.off" "$T/bin/nft"; hash -r
# the nft on PATH is there, the one the tool runs is not: on refuses and names it
rm -f "${R}${NFTBIN}"
run fw_committee_on
check_rc "on: no /usr/sbin/nft rc 1" 1 "$RC"
check_in "on: no /usr/sbin/nft says why" "The P2P committee allowlist needs /usr/sbin/nft (the path tn-p2p-allow-sync runs); install the nftables package (sudo apt-get install nftables) and run this again. Nothing was changed." "$OUT"
check "on: no /usr/sbin/nft, no tool call" "" "$(reclog)"
check "on: no /usr/sbin/nft, no state dir" "no" "$([[ -e "$D" ]] && echo yes || echo no)"
# not executable counts as missing
printf '#!/bin/sh\n' > "${R}${NFTBIN}"; chmod 0644 "${R}${NFTBIN}"
run fw_committee_on
check_rc "on: /usr/sbin/nft not executable rc 1" 1 "$RC"
check_in "on: /usr/sbin/nft not executable says why" "needs /usr/sbin/nft (the path tn-p2p-allow-sync runs)" "$OUT"
mkdir -p "$R/usr/sbin" && cp -f "$T/bin/nft" "${R}${NFTBIN}" && chmod 0755 "${R}${NFTBIN}"
# no flock: the host's own flock is hidden behind a directory that links every
# other command of the fixture PATH.
mkdir -p "$T/pathx"
for dir in /usr/local/bin /usr/bin /bin; do
    [[ -d "$dir" ]] && ln -s "$dir"/* "$T/pathx/" 2>/dev/null
done
rm -f "$T/pathx/flock"
mv "$T/bin/flock" "$T/flock.off"
PATH="$T/bin:$T/pathx"; hash -r
if command -v flock > /dev/null 2>&1; then
    skip "on: no flock rc 1" "a flock outside the fixture is on PATH ($(command -v flock))"
else
    run fw_committee_on
    check_rc "on: no flock rc 1" 1 "$RC"
    check_in "on: no flock says why" "flock is not installed, so P2P committee mode cannot be turned on" "$OUT"
fi
mv "$T/flock.off" "$T/bin/flock"
PATH="$T/bin:/usr/local/bin:/usr/bin:/bin"; hash -r
( unset -f tn_p2p_allow_install; RC=0; fw_committee_on > "$T/out" 2>&1 || RC=$?; echo "$RC" > "$T/rc" )
check_rc "on: older library rc 2" 2 "$(cat "$T/rc")"
check_in "on: older library names update-scripts.sh" "update-scripts.sh" "$(cat "$T/out")"
check "on: preconditions changed nothing" "" "$(reclog)$(grep -v '^status' "$UFW_LOG")"
check "on: preconditions left no state dir" "no" "$([[ -e "$D" ]] && echo yes || echo no)"

# --- on: a step after the sync fails -> undone (rc 2) -------------------------------
fixture
before="$(snap)"
WRITE_FAIL="$SYNCU" run fw_committee_on
check_rc "on: unit write fails rc 2" 2 "$RC"
check_in "on: unit write fails, said undone" "It was turned off again" "$OUT"
check "on: unit write fails, units gone" "no" "$([[ -e "$BOOTU" || -e "$SYNCU" || -e "$TIMERU" ]] && echo yes || echo no)"
check "on: unit write fails, state dir gone" "no" "$([[ -e "$D" ]] && echo yes || echo no)"
check "on: unit write fails, rules and limit as before" "$before" "$(snap)"
check_lacks "on: unit write fails, no P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
check "on: unit write fails, binary kept" "yes" "$([[ -x "$TN_P2P_ALLOW_BIN" ]] && echo yes || echo no)"
fixture
TN_P2P_STUB_RC_SYNC=2 run fw_committee_on
check_rc "on: sync error rc 2" 2 "$RC"
check "on: sync error, state dir gone" "no" "$([[ -e "$D" ]] && echo yes || echo no)"

# --- off: lock not free -> partial, the table goes all the same --------------------------
# The units are stopped first, so the table is deleted without the lock; the
# state dir stays for the rerun, and nothing reinstalls the allowlist meanwhile.
fixture
run fw_committee_on
simulate_apply
FLOCK_RC=1 run fw_committee_off
check_rc "off: lock busy rc 3" 3 "$RC"
check "off: lock busy, state dir stays" "yes" "$([[ -d "$D" ]] && echo yes || echo no)"
check_has "off: lock busy, P2P_COMMITTEE stays on" "P2P_COMMITTEE=on" "$(cat "$META")"
check_lacks "off: lock busy, table deleted without the lock" "tn_p2p_allow" "$(nft list tables)"
check_in "off: lock busy, says the table went without the lock" "so table inet tn_p2p_allow was deleted without the lock and /var/lib/telcoin-p2p-allow was left in place" "$OUT"
check_in "off: lock busy, names the rerun" "--p2p-committee off" "$OUT"
run fw_committee_report
check_in "off: lock busy, the status names the rerun of off" "a --p2p-committee off did not finish (the allowlist timer is gone; the table is gone" "$OUT"
run fw_committee_sync quiet
check "off: lock busy, a later quiet sync installs nothing" "no" "$([[ -e "$TIMERU" || -e "$TN_P2P_ALLOW_BIN" ]] && echo yes || echo no)"
check_lacks "off: lock busy, a later quiet sync loads no table" "tn_p2p_allow" "$(nft list tables)"
run fw_committee_off
check_rc "off: rerun rc 0" 0 "$RC"
check "off: rerun, state dir gone" "no" "$([[ -e "$D" ]] && echo yes || echo no)"

# --- an in-flight on or off is finished by fw_allow_on_exit -----------------------------
fixture
before="$(snap)"
run fw_committee_on
simulate_apply
meta_unset P2P_COMMITTEE > /dev/null 2>&1
FW_ALLOW_INFLIGHT=on
RC=0; fw_allow_on_exit 143 > "$T/out" 2>&1 || RC=$?
check_rc "on_exit (on): rc 0" 0 "$RC"
check_in "on_exit (on): said" "it was turned off again" "$(cat "$T/out")"
check "on_exit (on): state dir gone" "no" "$([[ -e "$D" ]] && echo yes || echo no)"
check_lacks "on_exit (on): table gone" "tn_p2p_allow" "$(nft list tables)"
check "on_exit (on): rules and limit as before" "$before" "$(snap)"
fixture
run fw_committee_on
simulate_apply
FW_ALLOW_INFLIGHT=off
RC=0; fw_allow_on_exit 130 > "$T/out" 2>&1 || RC=$?
check_in "on_exit (off): said" "the removal was finished" "$(cat "$T/out")"
check_has "on_exit (off): P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check "on_exit (off): state dir gone" "no" "$([[ -e "$D" ]] && echo yes || echo no)"
# an unfinished off on a host with a static list ends open, as off does
fixture
open_before="$(snap)"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
run fw_committee_on
simulate_apply
FW_P2P_LOADED=false
FW_ALLOW_INFLIGHT=off
RC=0; fw_allow_on_exit 130 > "$T/out" 2>&1 || RC=$?
check_in "on_exit (off, list): said" "the removal was finished" "$(cat "$T/out")"
check "on_exit (off, list): open rules and the limit" "$open_before" "$(snap)"
check_has "on_exit (off, list): P2P_PER_SOURCE=off recorded" "P2P_PER_SOURCE=off" "$(cat "$META")"

# --- the sync unit hides a data dir elsewhere -------------------------------------------
check_has "sync text: data dir elsewhere hidden" "InaccessiblePaths=/etc/telcoin -/var/lib/telcoin -/data/tn" "$(fw_allow_unit_sync_text telcoin.service /data/tn/)"
check_has "sync text: data dir under /var/lib/telcoin not repeated" "InaccessiblePaths=/etc/telcoin -/var/lib/telcoin
" "$(fw_allow_unit_sync_text telcoin.service /var/lib/telcoin/x)
"
check_has "sync text: a parent of the state dir is not hidden" "InaccessiblePaths=/etc/telcoin -/var/lib/telcoin
" "$(fw_allow_unit_sync_text telcoin.service /var/lib)
"
check_has "sync text: a path with a space is not hidden" "InaccessiblePaths=/etc/telcoin -/var/lib/telcoin
" "$(fw_allow_unit_sync_text telcoin.service '/data/t n')
"

# --- sync quiet while off is a no-op ------------------------------------------------------
fixture
rm -f "$REC.log"
run fw_committee_sync quiet
check_rc "sync quiet (off): rc 0" 0 "$RC"
check "sync quiet (off): nothing" "" "$OUT$(reclog)$(cat "$WRITES")"
run fw_committee_sync
check_rc "sync (off): rc 1" 1 "$RC"

# --- the sync line decides: exit 0 needs result=applied or result=unchanged --------------
LINE_TAIL="epoch=42 v4=10 v6=2 static=0 floor=1 keys=7 dns_skipped=0 unparsed=0"
fixture
before="$(snap)"
TN_P2P_STUB_OUT_SYNC="" run fw_committee_on
check_rc "on: exit 0 without a result line rc 2" 2 "$RC"
check_in "on: exit 0 without a result line, said and undone" "P2P committee mode was not turned on: tn-p2p-allow-sync sync exited 0 without a result=applied or result=unchanged line. It was turned off again" "$OUT"
check "on: exit 0 without a result line, no state dir, no unit" "no no" \
    "$([[ -e "$D" ]] && echo yes || echo no) $([[ -e "$BOOTU" || -e "$SYNCU" || -e "$TIMERU" ]] && echo yes || echo no)"
check "on: exit 0 without a result line, rules and limit as before" "$before" "$(snap)"
check_lacks "on: exit 0 without a result line, no P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
fixture
TN_P2P_STUB_OUT_SYNC="result=stale reason=rpc-unreachable ${LINE_TAIL}" run fw_committee_on
check_rc "on: exit 0 with result=stale rc 2" 2 "$RC"
check_in "on: exit 0 with result=stale names the reason" "without a result=applied or result=unchanged line (reason=rpc-unreachable). It was turned off again" "$OUT"
fixture
TN_P2P_STUB_RC_SYNC=3 TN_P2P_STUB_OUT_SYNC="result=stale reason=rpc-unreachable ${LINE_TAIL}" run fw_committee_on
check_rc "on: exit 3 under --require-authoritative rc 2" 2 "$RC"
check_in "on: exit 3 names the reason" "tn-p2p-allow-sync sync failed (exit 3, reason=rpc-unreachable). It was turned off again" "$OUT"
fixture
TN_P2P_STUB_OUT_SYNC="result=unchanged reason= ${LINE_TAIL}" run fw_committee_on
check_rc "on: result=unchanged rc 0" 0 "$RC"
check_has "on: result=unchanged, P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
simulate_apply
TN_P2P_STUB_OUT_SYNC="" run fw_committee_sync
check_rc "sync: exit 0 without a result line rc 2" 2 "$RC"
check_in "sync: exit 0 without a result line, said" "tn-p2p-allow-sync sync exited 0 without a result=applied or result=unchanged line; the P2P committee allowlist keeps the table it has loaded." "$OUT"
check_lacks "sync: exit 0 without a result line, no ok line" "[OK]" "$OUT"
TN_P2P_STUB_OUT_SYNC="" run fw_committee_sync quiet
check_rc "sync quiet: exit 0 without a result line rc 2, said" "2 yes" \
    "$RC $(grep -qF 'exited 0 without a result=applied or result=unchanged line' <<< "$OUT" && echo yes || echo no)"
TN_P2P_STUB_RC_SYNC=2 TN_P2P_STUB_OUT_SYNC="result=error reason=config-invalid ${LINE_TAIL}" run fw_committee_sync
check_rc "sync: exit 2 rc 2" 2 "$RC"
check_in "sync: exit 2 names the reason" "tn-p2p-allow-sync sync failed (exit 2, reason=config-invalid);" "$OUT"
TN_P2P_STUB_OUT_SYNC="result=unchanged reason= ${LINE_TAIL}" run fw_committee_sync
check_rc "sync: result=unchanged rc 0" 0 "$RC"
check_in "sync: result=unchanged said" "P2P committee allowlist unchanged: epoch 42" "$OUT"
run fw_committee_off

# --- the host baseline after this run installed or upgraded the binary ------------------
REFRESH="$T/refresh"
fw_baseline_refresh() { printf 'refresh\n' >> "$REFRESH"; }
# old_bin -- an installed binary of another release, which fw_allow_bin_ensure replaces
old_bin() { printf '#!/bin/sh\necho "tn-p2p-allow-sync 0.0.9"\n' > "$TN_P2P_ALLOW_BIN"; chmod +x "$TN_P2P_ALLOW_BIN"; }
refreshes() { if [[ -e "$REFRESH" ]]; then wc -l < "$REFRESH" | tr -d ' '; else echo 0; fi; }
fixture; old_bin; rm -f "$REFRESH"
_tn_root_layout_dir() { return 1; }
run fw_committee_on
_tn_root_layout_dir() { printf 'layout %s %s %s\n' "$1" "$2" "$3" >> "$WRITES"; mkdir -p "$1" && chmod "$3" "$1"; }
check "on: state dir refused after an upgrade: rc 2, installed, one refresh" "2|install fw_baseline_say|1" "$RC|$(cat "$INSTALLS")|$(refreshes)"
fixture; old_bin; rm -f "$REFRESH"
TN_P2P_STUB_RC_CAPTURE_FLOOR=2 run fw_committee_on
check "on: capture-floor fails after an upgrade: rc 2, upgrade kept, one refresh" "2|install fw_baseline_say|yes|1" \
    "$RC|$(cat "$INSTALLS")|$(cmp -s "$TN_P2P_ALLOW_BIN" "$T/bin/tn-p2p-allow-sync" && echo yes || echo no)|$(refreshes)"
fixture; rm -f "$TN_P2P_ALLOW_BIN" "$REFRESH"
TN_P2P_STUB_RC_CAPTURE_FLOOR=2 run fw_committee_on
check "on: capture-floor fails after a fresh install: rc 2, binary removed, no refresh" "2|no|0" \
    "$RC|$([[ -e "$TN_P2P_ALLOW_BIN" ]] && echo yes || echo no)|$(refreshes)"
fixture; old_bin; rm -f "$REFRESH"
TN_P2P_STUB_RC_SYNC=1 TN_P2P_STUB_OUT_SYNC="result=stale reason=empty-set ${LINE_TAIL}" run fw_committee_on
check "on: refused after an upgrade: rc 1, one refresh" "1|1" "$RC|$(refreshes)"
fixture; run fw_committee_on; simulate_apply
old_bin; rm -f "$REFRESH"; : > "$INSTALLS"
TN_P2P_STUB_RC_CAPTURE_FLOOR=2 run fw_committee_sync
check "sync: capture-floor fails after an upgrade: rc 2, one refresh" "2|install fw_baseline_say|1" "$RC|$(cat "$INSTALLS")|$(refreshes)"
old_bin; rm -f "$REFRESH"; printf 'old\n' > "$TIMERU"
WRITE_FAIL="$TIMERU" run fw_committee_sync
check "sync: a unit write fails after an upgrade: rc 2, one refresh" "2|1" "$RC|$(refreshes)"
old_bin; rm -f "$REFRESH"
TN_P2P_STUB_RC_CAPTURE_FLOOR=2 run fw_committee_sync quiet
check "sync quiet: a step fails after an upgrade: rc 2, the caller refreshes" "2|0" "$RC|$(refreshes)"
rm -f "$REFRESH"
TN_P2P_STUB_RC_CAPTURE_FLOOR=2 run fw_committee_sync
check "sync: a step fails, binary unchanged: no refresh" "2|0" "$RC|$(refreshes)"
old_bin; rm -f "$REFRESH"
run fw_committee_sync
check "sync: through after an upgrade: one refresh" "0|1" "$RC|$(refreshes)"
run fw_committee_off
eval "$(sed -n '/^fw_baseline_refresh() {$/,/^}$/p' "$T/fw/firewall-setup.sh")"

# --- the installed binary is judged by the install's own --version check ----------------
fixture; run fw_committee_on; simulate_apply
: > "$INSTALLS"
TN_P2P_STUB_VERSION_TEXT="tn-p2p-allow-sync ${TN_P2P_ALLOW_VERSION#v}
commit 0123456789abcdef0123456789abcdef01234567
target x86_64-unknown-linux-musl
snapshot-versions 1
config-version 2" run fw_committee_sync
check "sync: the pinned version with config-version 2 is replaced" "install fw_baseline_say" "$(cat "$INSTALLS")"
: > "$INSTALLS"
TN_P2P_STUB_VERSION_TEXT="tn-p2p-allow-sync ${TN_P2P_ALLOW_VERSION#v}
commit 0123456789abcdef0123456789abcdef01234567
config-version 1" run fw_committee_sync
check "sync: no snapshot-versions line is replaced" "install fw_baseline_say" "$(cat "$INSTALLS")"
: > "$INSTALLS"
run fw_committee_sync
check "sync: the pinned release is kept" "" "$(cat "$INSTALLS")"
run fw_committee_off
( unset -f _tn_p2p_allow_version_ok; RC=0; fw_committee_on > "$T/out" 2>&1 || RC=$?; echo "$RC" > "$T/rc" )
check "on: a library without _tn_p2p_allow_version_ok rc 2, named" "2 yes" \
    "$(cat "$T/rc") $(grep -qF '_tn_p2p_allow_version_ok' "$T/out" && echo yes || echo no)"

# --- the tool never sees TN_BLS_PASSPHRASE ----------------------------------------------
fixture
export TN_BLS_PASSPHRASE="not-for-the-tool"
run fw_allow_capture_floor
check "capture-floor: rc 0, the tool's environment lacks TN_BLS_PASSPHRASE" "0|no" \
    "$RC|$(grep -q '^TN_BLS_PASSPHRASE=' "$REC.env" && echo yes || echo no)"
run fw_allow_bin_ensure
check "--version probe: the tool's environment lacks TN_BLS_PASSPHRASE" "0|--version|no" \
    "$RC|$(cat "$REC.argv")|$(grep -q '^TN_BLS_PASSPHRASE=' "$REC.env" && echo yes || echo no)"
unset TN_BLS_PASSPHRASE

# --- off makes a missing tool lock 0600 whatever the caller's umask ----------------------
fixture; run fw_committee_on; simulate_apply
rm -f "$D/lock"
umask_before="$(umask)"
umask 022
FLOCK_RC=1 run fw_allow_uninstall keep-binary
check "off: a lock it creates is 0600 under umask 022, and the umask is back" "2|600|0022" \
    "$RC|$(stat -c '%a' "$D/lock" 2>/dev/null)|$(umask)"
umask "$umask_before"
run fw_committee_off

# --- off opens only a missing or regular lock --------------------------------------------
# A FIFO at the lock would block the open for good, a directory would print a raw
# shell error (and end a POSIX-mode shell), a symlink is never followed: each is
# refused and said; the table is deleted without the lock and the state dir
# stays. A hang is cut off after 10 seconds.
LOCK_OPEN_FW="/var/lib/telcoin-p2p-allow/lock cannot be opened, so table inet tn_p2p_allow was deleted without the lock and /var/lib/telcoin-p2p-allow was left in place."
for kind in fifo dir dir-posix symlink; do
    fixture; run fw_committee_on; simulate_apply
    rm -f "$D/lock"
    case "$kind" in
        fifo) mkfifo "$D/lock" ;;
        dir*) mkdir "$D/lock" ;;
        symlink) ln -s "$T/lock-target" "$D/lock" ;;
    esac
    : > "$FLOCK_LOG"
    ( [[ "$kind" != *-posix ]] || set -o posix
      RC=0; fw_allow_uninstall keep-binary || RC=$?; echo "rc=$RC" ) > "$T/out" 2>&1 &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [[ $n -lt 10 ]]; do sleep 1; n=$((n + 1)); done
    if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; echo "HUNG" >> "$T/out"; fi
    wait "$pid" 2>/dev/null
    OUT="$(cat "$T/out")"
    check "off, ${kind} lock: no hang, rc 2" "no yes" \
        "$(grep -q HUNG <<< "$OUT" && echo yes || echo no) $(grep -qx 'rc=2' <<< "$OUT" && echo yes || echo no)"
    check_in "off, ${kind} lock: said" "$LOCK_OPEN_FW" "$OUT"
    check_lacks "off, ${kind} lock: no raw shell error" "Is a directory" "$OUT"
    check "off, ${kind} lock: no lock taken" "" "$(flocks)"
    check "off, ${kind} lock: the table goes, the state dir stays" "no yes" \
        "$(grep -qx 'table inet tn_p2p_allow' <<< "$(nft list tables)" && echo yes || echo no) $([[ -d "$D" ]] && echo yes || echo no)"
    check "off, ${kind} lock: nothing made through a symlink" "no" "$([[ -e "$T/lock-target" ]] && echo yes || echo no)"
    rm -rf "$D/lock"
    run fw_committee_off
done

# =============================================================================
# the real dispatch: firewall-setup.sh --p2p-committee VERB as its own
# process, through a driver that replaces check_root and the same host probes as
# above; then committee mode on the other paths (--enable, --reset, --json,
# Manage node ports, the status screen, the preflight).
# =============================================================================
export WRITES INSTALLS
export STUB_TOOL="$T/bin/tn-p2p-allow-sync"
export KILL_MARK="$T/killed"
cat > "$T/fw/driver.sh" <<'DRV'
# shellcheck shell=bash
# The engine copy reads its checkout record while it is sourced, after
# lib/common.sh defines tn_root_dir_ok and before the stubs below. A RETURN
# trap runs each time a sourced file ends, so this one puts a stub in place as
# soon as lib/common.sh is done: the record directory, and no other path,
# passes the root test unless AUTOD_OK=false. The tn_root_dir_ok stub below
# takes over after it.
trap 'tn_root_dir_ok() { [[ "${1-}" == "${TN_ROOT_PREFIX}/var/lib/telcoin-p2p-committee" && "${AUTOD_OK:-true}" == true ]]; }' RETURN
# shellcheck source=/dev/null
source "${FW_UNDER_TEST:-$(dirname "$0")}/firewall-setup.sh"
trap - RETURN
check_root() { :; }
tn_migrate_ownership() { printf 'migrate\n' >> "$WRITES"; return 0; }
# KILL_AT=PATH: that write goes through, then the run gets TERM (once per KILL_MARK).
tn_write_root_file() {
    printf '%s %s\n' "$1" "$2" >> "$WRITES"
    if [[ -n "${WRITE_FAIL:-}" && "$1" == "$WRITE_FAIL" ]]; then
        cat > /dev/null
        return 2
    fi
    mkdir -p "${1%/*}"
    cat > "$1"
    if [[ -n "${KILL_AT:-}" && "$1" == "$KILL_AT" && ! -e "$KILL_MARK" ]]; then
        : > "$KILL_MARK"
        kill -TERM $$
    fi
    return 0
}
_tn_root_layout_dir() { printf 'layout %s %s %s\n' "$1" "$2" "$3" >> "$WRITES"; mkdir -p "$1" && chmod "$3" "$1"; }
tn_p2p_allow_install() {
    printf 'install %s\n' "${1:-}" >> "$INSTALLS"
    [[ "${INSTALL_RC:-0}" -eq 0 ]] || return "$INSTALL_RC"
    cp "$STUB_TOOL" "$TN_P2P_ALLOW_BIN"
}
detect_installed_nodes() { echo "telcoin.service"; }
fw_p2p_ports() { printf '49590 primary\n49594 worker-0\n'; }
caddy_serves_public_edge() { return 1; }
ip() { return 1; }
# --p2p-committee auto: the registry read, the libexec parent's root test, the
# engine copy's install and the runner's --check are stubs
node_stake_status() { printf '%s\n' "${STAKE_LINE:-}"; return "${STAKE_RC:-0}"; }
tn_root_dir_ok() { return 0; }
fw_auto_engine_put() { install -m "$3" "$1" "$2"; }
fw_auto_runner_check() { [[ "${CHECK_OK:-true}" == true ]]; }
if [[ -n "${OLDLIB:-}" ]]; then
    unset -f tn_p2p_allow_install
fi
main "$@"
DRV
# drun ARG... -- run the driver; RC and OUT (stdout and stderr).
# FW_UNDER_TEST=DIR drun ARG... sources DIR/firewall-setup.sh in place of the
# checkout's (the engine copy, as its runner runs it) for that one run; it is
# unset here, so a value from the environment changes no other run. Likewise
# AUTOD_OK=false drun ARG... fails the root test of the record directory while
# the script is sourced (the driver's RETURN trap).
unset FW_UNDER_TEST AUTOD_OK
drun() { RC=0; bash "$T/fw/driver.sh" "$@" > "$T/out" 2>&1 < /dev/null || RC=$?; OUT="$(cat "$T/out")"; }
limit_present() { [[ -e "$R/etc/telcoin/p2p-limit.nft" || -e "$R/etc/systemd/system/telcoin-p2p-limit.service" ]] || grep -qx 'table inet tn_p2p' <<< "$(nft list tables)"; }
allow_present() { [[ -e "$D" || -e "$BOOTU" || -e "$SYNCU" || -e "$TIMERU" || -e "$TN_P2P_ALLOW_BIN" ]]; }
yn() { if "$@"; then echo yes; else echo no; fi; }

# --- dispatch: on, status, sync, off; kill switch without a list ------------------
fixture
before="$(snap)"
drun --p2p-committee on
check_rc "dispatch on: rc 0" 0 "$RC"
check "dispatch on: capture-floor, then one authoritative sync" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --require-authoritative --wait 30" "$(reclog)"
check_has "dispatch on: the tool's lock probed at the sync" "free --state-dir ${D} sync --require-authoritative --wait 30" "$(cat "$LOCK_REC")"
check "dispatch on: the tool's lock was free at every tool call" "" "$(lock_held)"
check_has "dispatch on: P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
check_has "dispatch on: ownership migration first (fw_wants_meta_write on)" "migrate" "$(cat "$WRITES")"
check "dispatch on: limit table, file and unit gone" "no" "$(yn limit_present)"
check "dispatch on: open P2P rules kept" "allow 22/tcp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check "dispatch on: units written" "yes" "$(yn test -f "$BOOTU" -a -f "$SYNCU" -a -f "$TIMERU")"
check_in "dispatch on: summary" "P2P committee mode is on" "$OUT"
simulate_apply
TN_P2P_STUB_OUT_STATUS="$(printf 'LOADED=true\nALLOWED_V4=10\nALLOWED_V6=2\nKEYS=7\nFLOOR=1\nEPOCH=42')" drun --p2p-committee status
check_rc "dispatch status: rc 0" 0 "$RC"
check_in "dispatch status: the report" "P2P committee allowlist: on; table inet tn_p2p_allow holds 10 IPv4 and 2 IPv6 sources" "$OUT"
drun --p2p-committee=status
check_rc "dispatch --p2p-committee=status: rc 0" 0 "$RC"
rm -f "$REC.log"
drun --p2p-committee sync
check_rc "dispatch sync: rc 0" 0 "$RC"
check "dispatch sync: one plain sync" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --wait 30" "$(reclog)"
check "dispatch sync: the tool's lock was free at every tool call" "" "$(lock_held)"
TN_P2P_STUB_RC_SYNC=3 drun --p2p-committee sync
check_rc "dispatch sync: stale passed through as 3" 3 "$RC"
TN_P2P_STUB_RC_SYNC=2 drun --p2p-committee sync
check_rc "dispatch sync: error passed through as 2" 2 "$RC"
rm -f "$REC.log"; : > "$WRITES"
drun --p2p-committee off
check_rc "dispatch off: rc 0" 0 "$RC"
check "dispatch off: never runs the tool" "" "$(reclog)"
check "dispatch off: user.rules and limit files byte-identical to before on" "$before" "$(snap)"
check "dispatch off: binary, state dir and units gone" "no" "$(yn allow_present)"
check_has "dispatch off: P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check_has "dispatch off: ownership migration first (fw_wants_meta_write off)" "migrate" "$(cat "$WRITES")"
drun --p2p-committee off
check_rc "dispatch off again: rc 0" 0 "$RC"

# --- dispatch: kill switch with a static list -----------------------------------------
fixture
open_before="$(snap)"
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
drun --p2p-committee on
check_rc "dispatch on (list): rc 0" 0 "$RC"
check "dispatch on (list): open rules added, per-source rules kept" "allow 22/tcp
allow from 203.0.113.0/24 to any port 49590 proto udp
allow from 203.0.113.0/24 to any port 49594 proto udp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_has "dispatch on (list): static list in config" "P2P_ALLOW_FROM=203.0.113.0/24" "$(cat "$D/config")"
simulate_apply
rm -f "$REC.log"
drun --p2p-committee off
check_rc "dispatch off (list): rc 0" 0 "$RC"
check "dispatch off (list): open rules and the limit, as a host without a list" "$open_before" "$(snap)"
check "dispatch off (list): never runs the tool" "" "$(reclog)"
check "dispatch off (list): binary, state dir and units gone" "no" "$(yn allow_present)"
check_has "dispatch off (list): P2P_ALLOW_FROM kept" "P2P_ALLOW_FROM=203.0.113.0/24" "$(cat "$META")"
check_in "dispatch off (list): says P2P is open to every source" "UDP 49590 and 49594 are open to every source" "$OUT"
check_in "dispatch off (list): names the command that applies the list again" "--enable --p2p-from 203.0.113.0/24" "$OUT"
# on again: the kept list is a static entry of the allowlist once more
drun --p2p-committee on
check_rc "dispatch on again (list set aside): rc 0" 0 "$RC"
check_has "dispatch on again (list set aside): static list in config" "P2P_ALLOW_FROM=203.0.113.0/24" "$(cat "$D/config")"
simulate_apply
drun --p2p-committee off
check_rc "dispatch off again (list set aside): rc 0" 0 "$RC"
check "dispatch off again (list set aside): open rules and the limit" "$open_before" "$(snap)"

# --- --enable, --reset and --json with committee mode on -------------------------------
fixture
drun --p2p-committee on
simulate_apply
: > "$WRITES"; rm -f "$REC.log"; : > "$UFW_LOG"
drun --enable --ssh-anywhere
check_rc "enable (committee on): rc 0" 0 "$RC"
check "enable (committee on): limit stays off" "no" "$(yn limit_present)"
check_lacks "enable (committee on): no P2P rule deleted" "delete allow 4959" "$(cat "$UFW_LOG")"
check_has "enable (committee on): config rewritten" "${D}/config 0600" "$(cat "$WRITES")"
check "enable (committee on): resynced" "--state-dir ${D} capture-floor ${R}/etc/telcoin/bootstrap-peers.yaml
--state-dir ${D} sync --wait 30" "$(reclog)"
check "enable (committee on): the tool's lock was free at every tool call" "" "$(lock_held)"
: > "$WRITES"; rm -f "$REC.log"
drun --reset --ssh-anywhere
check_rc "reset (committee on): rc 0" 0 "$RC"
check "reset (committee on): limit stays off" "no" "$(yn limit_present)"
check "reset (committee on): open P2P rules back" "allow 22/tcp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_has "reset (committee on): config rewritten" "${D}/config 0600" "$(cat "$WRITES")"
check_in "reset (committee on): resynced" "sync --wait 30" "$(reclog)"
rm -f "$REC.log"
drun --enable --ssh-anywhere --p2p-from 198.51.100.7
check_rc "enable --p2p-from (committee on): rc 0" 0 "$RC"
check_has "enable --p2p-from (committee on): the new list recorded" "P2P_ALLOW_FROM=198.51.100.7" "$(cat "$META")"
check_has "enable --p2p-from (committee on): config takes the new list" "P2P_ALLOW_FROM=198.51.100.7" "$(cat "$D/config")"
check_lacks "enable --p2p-from (committee on): no per-source ufw rule" "198.51.100.7" "$(cat "$R/etc/ufw/user.rules")"
check_has "enable --p2p-from (committee on): open rule kept" "allow 49590/udp" "$(cat "$R/etc/ufw/user.rules")"
check "enable --p2p-from (committee on): limit stays off" "no" "$(yn limit_present)"
# a floor shrink pending (an address of the saved floor no file holds now): the
# NAT-peer remedy still finishes its resync, with the saved floor, and says so;
# so does --p2p-committee sync, which exits 4
printf '# floor 1\n192.0.2.50\n198.18.0.77\n' > "$D/floor"
rm -f "$REC.log" "$SYNCU"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" drun --enable --ssh-anywhere --p2p-from 198.51.100.9
check_rc "enable --p2p-from, a shrink pending: rc 0" 0 "$RC"
check_has "enable --p2p-from, a shrink pending: config takes the new list" "P2P_ALLOW_FROM=198.51.100.9" "$(cat "$D/config")"
check "enable --p2p-from, a shrink pending: no capture into the state dir, one sync, the floor kept, the unit rewritten" \
    "0|1|192.0.2.50 198.18.0.77|yes" \
    "$(reclog | grep -c -- "^--state-dir ${D} capture-floor")|$(reclog | grep -c -- "^--state-dir ${D} sync --wait 30$")|$(grep -v '^#' "$D/floor" | tr '\n' ' ' | sed 's/ $//')|$(yn test -e "$SYNCU")"
check_lacks "enable --p2p-from, a shrink pending: never says the inputs were not written" "inputs could not be written" "$OUT"
check_in "enable --p2p-from, a shrink pending: the floor kept, the sync goes on" "so it keeps 198.18.0.77: none of the files it is taken from (/etc/telcoin/bootstrap-peers.yaml) holds them now. The sync goes on with the floor it had" "$OUT"
check_in "enable --p2p-from, a shrink pending: names --accept-floor-shrink" "--p2p-committee sync --accept-floor-shrink" "$OUT"
rm -f "$REC.log"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" drun --p2p-committee sync
check_rc "sync, a shrink pending: rc 4" 4 "$RC"
check "sync, a shrink pending: one sync, the floor kept" "1|192.0.2.50 198.18.0.77" \
    "$(reclog | grep -c -- "^--state-dir ${D} sync --wait 30$")|$(grep -v '^#' "$D/floor" | tr '\n' ' ' | sed 's/ $//')"
rm -f "$REC.log"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" drun --p2p-committee sync --accept-floor-shrink
check "sync --accept-floor-shrink: rc 0, the smaller floor" "0|192.0.2.50" "$RC|$(grep -v '^#' "$D/floor")"
# --drop-floor-from FILE (edit-config's resync after a trusted nodes edit): only what that old file named leaves
OLDT="$TN_TEST_TMP/old-trusted-nodes.yaml"
printf 'x: {}\n' > "$OLDT"
printf '# floor 1\n192.0.2.50\n198.18.0.77\n' > "$D/floor"
rm -f "$REC.log"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" TN_P2P_STUB_FLOOR_OLD="# floor 1
198.18.0.77" drun --p2p-committee sync --drop-floor-from "$OLDT"
check "sync --drop-floor-from: rc 0, only the departed address left" "0|192.0.2.50" "$RC|$(grep -v '^#' "$D/floor")"
printf '# floor 1\n192.0.2.50\n198.18.0.77\n203.0.113.9\n' > "$D/floor"
TN_P2P_STUB_FLOOR="# floor 1
192.0.2.50" TN_P2P_STUB_FLOOR_OLD="# floor 1
198.18.0.77" drun --p2p-committee sync --drop-floor-from "$OLDT"
check "sync --drop-floor-from: an address the old file did not name keeps the floor, rc 4" "4|192.0.2.50 198.18.0.77 203.0.113.9" "$RC|$(grep -v '^#' "$D/floor" | tr '\n' ' ' | sed 's/ $//')"
drun --p2p-committee sync --drop-floor-from relative.yaml
check_rc "sync --drop-floor-from a relative path: refused" 1 "$RC"
drun --p2p-committee on --drop-floor-from "$OLDT"
check_rc "--drop-floor-from with another verb: refused" 1 "$RC"
printf '# floor 1\n192.0.2.50\n' > "$D/floor"
drun --enable --ssh-anywhere --p2p-from 198.51.100.7
rm -f "$REC.log"
drun --json --enable --ssh-anywhere
check_rc "json enable (committee on): rc 0" 0 "$RC"
check_in "json enable (committee on): done ok" '"event":"done","ok":true' "$OUT"
check_in "json enable (committee on): resynced" "sync --wait 30" "$(reclog)"
drun --json --port 49590/udp on
check_rc "json port on (committee on, list): rc 0" 0 "$RC"
check_in "json port on (committee on, list): done ok" '"ok":true' "$OUT"
check_in "json status (committee on): limit reason committee" '"reason":"committee"' "$(bash "$T/fw/driver.sh" --json --status 2>/dev/null)"
# The list was given while committee mode was on (a peer behind NAT); the kill
# switch still leaves P2P open to every source, and every later run keeps it so.
drun --p2p-committee off
check_rc "off (list): rc 0" 0 "$RC"
check "off (list given in committee mode): open P2P rules only" "allow 22/tcp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check "off (list given in committee mode): the limit is back" "yes" "$(yn limit_present)"
drun --json --port 49590/udp on
check_rc "json port on (after off, list set aside): rc 0" 0 "$RC"
check_in "json status (after off): limit active" '"p2p_new_flow_limit":{"active":true' "$(bash "$T/fw/driver.sh" --json --status 2>/dev/null)"
check_in "json status (after off): the P2P rows want anywhere" '"label":"Node P2P (primary)","source":"anywhere"' "$(bash "$T/fw/driver.sh" --json --status 2>/dev/null)"
drun --p2p-committee status
check_in "status (after off): says the list feeds only the allowlist" "P2P_ALLOW_FROM (198.51.100.7) feeds only the allowlist" "$OUT"
: > "$UFW_LOG"
drun --enable --ssh-anywhere
check_rc "enable (after off, list set aside): rc 0" 0 "$RC"
check "enable (after off, list set aside): P2P stays open" "allow 22/tcp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "enable (after off, list set aside): no P2P rule deleted" "delete allow 4959" "$(cat "$UFW_LOG")"
drun --reset --ssh-anywhere
check "reset (after off, list set aside): P2P stays open" "allow 22/tcp
allow 49590/udp
allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_has "reset (after off, list set aside): P2P_PER_SOURCE=off stays" "P2P_PER_SOURCE=off" "$(cat "$META")"
drun --enable --ssh-anywhere --p2p-from 198.51.100.7
check_rc "enable --p2p-from (after off): rc 0" 0 "$RC"
check "enable --p2p-from (after off): the list applied to ufw again" "allow 22/tcp
allow from 198.51.100.7 to any port 49590 proto udp
allow from 198.51.100.7 to any port 49594 proto udp" "$(cat "$R/etc/ufw/user.rules")"
check_lacks "enable --p2p-from (after off): P2P_PER_SOURCE removed" "P2P_PER_SOURCE" "$(cat "$META")"
drun --json --port 49590/udp on
check_rc "json port on (committee off, list): refused" 1 "$RC"
check_in "json port on (committee off, list): says why" "limited to P2P_ALLOW_FROM" "$OUT"

# --- dispatch: an off that did not finish is never undone by a later run ----------------
# off was killed right after the table delete: the units are gone, the state dir
# and the binary stay, P2P_PER_SOURCE=off is written and P2P_COMMITTEE is still
# on. --enable, --reset, sync, on and the status must leave the allowlist off and
# name the rerun of off, which finishes it.
partial_off() {
    drun --p2p-committee on
    simulate_apply
    meta_set P2P_PER_SOURCE off > /dev/null 2>&1
    FW_P2P_SRCS=(); FW_P2P_LOADED=true; fw_p2p_open > /dev/null 2>&1; fw_allow_units_remove; nft delete table inet tn_p2p_allow
    : > "$INSTALLS"; rm -f "$REC.log"
}
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
partial_off
for args in "--enable --ssh-anywhere" "--reset --ssh-anywhere" "--p2p-committee sync" "--p2p-committee on"; do
    # shellcheck disable=SC2086
    drun $args
    check "partial off, then ${args}: no unit written again" "no" "$(yn test -e "$BOOTU" -o -e "$SYNCU" -o -e "$TIMERU")"
    check_lacks "partial off, then ${args}: no table loaded again" "tn_p2p_allow" "$(nft list tables)"
    check "partial off, then ${args}: no tool call, no install" "" "$(reclog)$(cat "$INSTALLS")"
    check_in "partial off, then ${args}: says the off did not finish" "a --p2p-committee off did not finish" "$OUT"
    check_in "partial off, then ${args}: names the rerun of off" "--p2p-committee off" "$OUT"
    check_has "partial off, then ${args}: P2P stays open" "allow 49590/udp" "$(cat "$R/etc/ufw/user.rules")"
done
check_rc "partial off, then on: refused" 1 "$RC"
drun --p2p-committee sync
check_rc "partial off, then sync: refused, rc 5" 5 "$RC"
drun --p2p-committee status
check_in "partial off, status: says the off did not finish" "a --p2p-committee off did not finish (the allowlist timer is gone; the table is gone" "$OUT"
check_lacks "partial off, status: never names sync" "--p2p-committee sync" "$OUT"
# the table still loaded, and nft unable to list the tables: never "gone"
nft -f - <<< "$ALLOW_PROG" > /dev/null 2>&1
drun --p2p-committee status
check_in "partial off, table loaded, status: says it is loaded" "the allowlist timer is gone; table inet tn_p2p_allow is still loaded" "$OUT"
NFT_LIST_FAIL=1 drun --p2p-committee status
check_in "partial off, nft cannot list, status: not checked" "the allowlist timer is gone; nft could not list the tables, so whether table inet tn_p2p_allow is still loaded was not checked" "$OUT"
check_lacks "partial off, nft cannot list, status: never says gone" "the table is gone" "$OUT"
nft delete table inet tn_p2p_allow > /dev/null 2>&1
drun --p2p-committee off
check_rc "partial off, a second off: rc 0" 0 "$RC"
check_has "partial off, a second off: P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check "partial off, a second off: binary and state dir gone" "no" "$(yn allow_present)"
# .node-meta was not writable during off: everything is removed but
# P2P_COMMITTEE stays on and P2P_PER_SOURCE=off is missing.
fixture "P2P_ALLOW_FROM=203.0.113.0/24"
fw_p2p_allow > /dev/null 2>&1; fw_p2p_limit_sync telcoin.service > /dev/null 2>&1; FW_P2P_LOADED=false
drun --p2p-committee on
simulate_apply
WRITE_FAIL="$META" drun --p2p-committee off
check_rc "off, meta not writable: rc 3" 3 "$RC"
: > "$INSTALLS"; rm -f "$REC.log"
drun --enable --ssh-anywhere
check "off, meta not writable, then --enable: no tool installed again" "no" "$(yn allow_present)"
check_lacks "off, meta not writable, then --enable: no table" "tn_p2p_allow" "$(nft list tables)"
check "off, meta not writable, then --enable: no install" "" "$(cat "$INSTALLS")"
check_has "off, meta not writable, then --enable: P2P stays open" "allow 49594/udp" "$(cat "$R/etc/ufw/user.rules")"
check_in "off, meta not writable, then --enable: names the rerun of off" "a --p2p-committee off did not finish" "$OUT"
drun --p2p-committee off
check_rc "off, meta not writable, a second off: rc 0" 0 "$RC"
check_has "off, meta not writable, a second off: P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"

# --- dispatch: refusals change nothing -----------------------------------------------
fixture
before="$(snap)"
for args in "--p2p-committee" "--p2p-committee bogus" "--p2p-committee on --enable" "--json --p2p-committee status" \
    "--p2p-committee=on --reset" "--status --p2p-committee on" "--p2p-committee on --p2p-from 198.51.100.7"; do
    : > "$UFW_LOG"; rm -f "$REC.log"
    # shellcheck disable=SC2086
    drun $args
    check_rc "dispatch refuses '${args}': rc 1" 1 "$RC"
    check "dispatch refuses '${args}': nothing run" "" "$(grep -v '^status' "$UFW_LOG")$(reclog)"
done
check "dispatch refusals: rules and limit as before" "$before" "$(snap)"
check_lacks "dispatch refusals: no P2P_COMMITTEE" "P2P_COMMITTEE" "$(cat "$META")"
OLDLIB=1 drun --p2p-committee on
check_rc "dispatch on, older library: rc 2" 2 "$RC"
check_in "dispatch on, older library: names update-scripts.sh" "update-scripts.sh" "$OUT"
check "dispatch on, older library: nothing changed" "$before" "$(snap)"
check "dispatch on, older library: no tool call, no state dir" "no" "$(yn test -n "$(reclog)" -o -e "$D")"
OLDLIB=1 drun --p2p-committee status
check_rc "dispatch status, older library: rc 0" 0 "$RC"

# --- dispatch: a stop in flight is finished by fw_on_exit ------------------------------
fixture
before="$(snap)"
rm -f "$KILL_MARK"
KILL_AT="$SYNCU" drun --p2p-committee on
check_rc "dispatch on stopped (TERM at a unit write): rc 143" 143 "$RC"
check_in "dispatch on stopped: said" "Stopped (exit 143) while P2P committee mode was being turned on; it was turned off again" "$OUT"
check "dispatch on stopped: binary kept, state dir and units gone" "yes no" "$(yn test -x "$TN_P2P_ALLOW_BIN") $(yn test -e "$D" -o -e "$BOOTU" -o -e "$SYNCU" -o -e "$TIMERU")"
check_lacks "dispatch on stopped: no P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
check "dispatch on stopped: rules and limit as before" "$before" "$(snap)"
drun --p2p-committee on
check_rc "dispatch on after the stop: rc 0" 0 "$RC"
simulate_apply
rm -f "$KILL_MARK"
KILL_AT="$R/etc/telcoin/p2p-limit.nft" drun --p2p-committee off
check_rc "dispatch off stopped (TERM at the limit boot copy): rc 143" 143 "$RC"
check_in "dispatch off stopped: said" "while P2P committee mode was being turned off; the removal was finished" "$OUT"
check_has "dispatch off stopped: P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check "dispatch off stopped: binary, state dir and units gone" "no" "$(yn allow_present)"
check "dispatch off stopped: rules and limit as before on" "$before" "$(snap)"
rm -f "$KILL_MARK"

# --- Manage node ports, the preflight and the status screen in committee mode ------------
fixture "P2P_ALLOW_FROM=203.0.113.0/24" "P2P_COMMITTEE=on"
: > "$UFW_LOG"
run fw_menu_p2p_apply telcoin.service true
check_rc "menu (committee on, list): rc 0" 0 "$RC"
check "menu (committee on, list): open rules only, nothing deleted" "allow 49590/udp
allow 49594/udp" "$(grep -v '^status' "$UFW_LOG")"
check "menu (committee on, list): limit off" "no" "$(yn limit_present)"
fixture "P2P_COMMITTEE=on"
run fw_menu_p2p_apply telcoin.service false
check_rc "menu (committee on): rc 0" 0 "$RC"
check "menu (committee on): the limit is taken off" "no" "$(yn limit_present)"
fixture "P2P_COMMITTEE=on" "P2P_COMMITTEE=off"
run fw_menu_p2p_apply telcoin.service true
check_rc "menu: P2P_COMMITTEE twice refused" 1 "$RC"
check "menu: P2P_COMMITTEE twice, no ufw call" "" "$(grep -v '^status' "$UFW_LOG")"
run fw_preflight
check_rc "preflight: P2P_COMMITTEE twice refused" 1 "$RC"
check_in "preflight: says why" "P2P_COMMITTEE is set more than once" "$OUT"
check "limit reason: P2P_COMMITTEE twice is unreadable" "off unreadable" "$(printf 'table inet tn_p2p\ndelete table inet tn_p2p\n' | nft -f - > /dev/null 2>&1; fw_p2p_limit_live)"
fixture "P2P_COMMITTEE=on"
FW_SSH_ANYWHERE=true
run fw_preflight
FW_SSH_ANYWHERE=false
check_rc "preflight (committee on): rc 0" 0 "$RC"
check "preflight (committee on): FW_COMMITTEE_ACTIVE" "true" "$FW_COMMITTEE_ACTIVE"
FW_COMMITTEE_ACTIVE=false
# the units on writes before P2P_COMMITTEE=on (without them it is an unfinished off)
: > "$TIMERU"
run view_status < /dev/null
check_in "status screen: the committee report" "P2P committee allowlist: on" "$OUT"
fixture
run view_status < /dev/null
check_in "status screen (off): the committee line" "P2P committee allowlist: off" "$OUT"

# --- --json --status: the p2p_committee object -------------------------------------------
# the last key of the status object: firewall-setup.sh's four keys come first,
# then, with committee mode on, the one line the tool prints for `status --json`
# spliced into the same object; otherwise the four alone, with reason saying
# why; nothing parses JSON here: the exact bytes are compared, each key is
# counted, and tn_json_field (the library's JSON matcher) reads every value back.
# pc TEXT -- the p2p_committee object of a --json --status line (the last key).
pc() { local s="$1"; s="${s#*\"p2p_committee\":}"; printf '%s\n' "${s%\}}"; }
jstatus() { JS="$(bash "$T/fw/driver.sh" --json --status 2>/dev/null)"; PC="$(pc "$JS")"; }
# jfields OBJ KEY... -- what tn_json_field reads for each KEY in OBJ, "-" where it
# reads nothing (null, an object, an array or no such key).
jfields() {
    local o="$1" k v out=""
    shift
    for k in "$@"; do
        v="$(tn_json_field "$o" "$k")" || v="-"
        out="$out $v"
    done
    printf '%s\n' "${out# }"
}
# shape TEXT -- one line, as many "{" as "}" and "[" as "]", no empty member.
shape() {
    local s="$1" ob cb os cs
    ob="${s//[!\{]/}"; cb="${s//[!\}]/}"; os="${s//[!\[]/}"; cs="${s//[!\]]/}"
    if [[ "$s" == *$'\n'* || ${#ob} -ne ${#cb} || ${#os} -ne ${#cs} || "$s" == *',}'* || "$s" == *'{,'* || "$s" == *',,'* ]]; then
        echo bad
    else
        echo ok
    fi
}
TOOL_LINE='{"loaded":true,"epoch":42,"allowed_v4":10,"allowed_v6":2,"static":3,"floor":1,"keys":7,"dns_skipped":0,"last_good":1762300000,"age_secs":120,"stale":false,"stale_since":null,"stale_reason":null,"counters":{"accepted":1234,"dropped":56}}'
ALL_KEYS="enabled persistent timer reason loaded epoch allowed_v4 allowed_v6 static floor keys dns_skipped last_good age_secs stale stale_since stale_reason counters accepted dropped"
fixture
jstatus
check "json committee off: four keys only, reason off" '{"enabled":false,"persistent":false,"timer":false,"reason":"off"}' "$PC"
check "json committee off: the line keeps its shape" ok "$(shape "$JS")"
check "json committee off: read back" "false false false off" "$(jfields "$PC" enabled persistent timer reason)"
check "json committee off: no tool call" "" "$(reclog)"
check_in "json committee off: the limit is on" '"p2p_new_flow_limit":{"active":true,"rate":20,"burst":40,"reason":null' "$JS"
drun --p2p-committee on
check_rc "json committee on: rc 0" 0 "$RC"
simulate_apply
rm -f "$REC.log"
export TN_P2P_STUB_OUT_STATUS_JSON="$TOOL_LINE"
jstatus
check "json committee on: the four keys first, then the tool's line" '{"enabled":true,"persistent":true,"timer":true,"reason":null,'"${TOOL_LINE#\{}" "$PC"
check "json committee on: the line keeps its shape" ok "$(shape "$JS")"
check "json committee on: one status --json call" "--state-dir ${D} status --json" "$(reclog)"
check "json committee on: the tool's lock was free" "" "$(lock_held)"
check_in "json committee on: limit reason committee" '"p2p_new_flow_limit":{"active":false,"rate":null,"burst":null,"reason":"committee"' "$JS"
for k in $ALL_KEYS; do
    n="$(grep -o "\"$k\":" <<< "$PC" | wc -l | tr -d ' ')"
    check "json committee on: key $k once" 1 "$n"
done
# shellcheck disable=SC2086
check "json committee on: read back" "true true true - true 42 10 2 3 1 7 0 1762300000 120 false - - - 1234 56" "$(jfields "$PC" $ALL_KEYS)"
# a line that is not one object in the grammar of the tool's values, or that
# carries one of the four keys, is never spliced.
for bad in '' '{}' ' {"loaded":true}' "$(printf '{"loaded":true}\n{"loaded":false}')" '{"loaded":true,"reason":"x"}' \
    '{"loaded":true,"timer":1}' '{"enabled":false}' '{"loaded":true,"persistent":true}' '{"loaded":true' 'loaded=true' \
    '{"loaded":"a b"}' '{"loaded":"a\"b"}' '{"loaded":true,"counters":{"accepted":1}' '{"loaded":true}}' \
    '{"a":1},{"b":2}' '{"loaded":true,}' '{"loaded":}' '{"loaded"}' '{"loaded":tru}' '{"loaded":true"x":1}' \
    '{"loaded"::true}' '{"loaded":"}' '{"a":{,"b":1}}' '{"a":1}{"b":2}'; do
    export TN_P2P_STUB_OUT_STATUS_JSON="$bad"
    jstatus
    check "json committee on, line [$bad]: tool-error" '{"enabled":true,"persistent":true,"timer":true,"reason":"tool-error"}' "$PC"
    check "json committee on, line [$bad]: the line keeps its shape" ok "$(shape "$JS")"
done
export TN_P2P_STUB_OUT_STATUS_JSON="$TOOL_LINE"
for rc in 1 2 3 4 101; do
    TN_P2P_STUB_RC_STATUS_JSON=$rc jstatus
    check "json committee on, tool exit $rc: tool-error" '{"enabled":true,"persistent":true,"timer":true,"reason":"tool-error"}' "$PC"
done
mv "$TN_P2P_ALLOW_BIN" "$T/bin.away"
rm -f "$REC.log"
jstatus
check "json committee on, binary missing: tool-missing" '{"enabled":true,"persistent":true,"timer":true,"reason":"tool-missing"}' "$PC"
check "json committee on, binary missing: read back" "true true true tool-missing" "$(jfields "$PC" enabled persistent timer reason)"
check "json committee on, binary missing: no tool call" "" "$(reclog)"
mv "$T/bin.away" "$TN_P2P_ALLOW_BIN"
printf 'P2P_COMMITTEE=on\n' >> "$META"
jstatus
check "json P2P_COMMITTEE twice: unreadable, enabled null" '{"enabled":null,"persistent":true,"timer":true,"reason":"unreadable"}' "$PC"
check "json P2P_COMMITTEE twice: the line keeps its shape" ok "$(shape "$JS")"
grep -v '^P2P_COMMITTEE=on$' "$META" > "$T/meta.tmp"
printf 'P2P_COMMITTEE=on\n' >> "$T/meta.tmp"
cat "$T/meta.tmp" > "$META"
# the systemctl stub answers is-active for every unit, so disabling is what
# makes the timer read false.
systemctl disable "$FW_ALLOW_TIMER" > /dev/null
systemctl disable "$FW_ALLOW_SVC" > /dev/null
jstatus
check "json committee on, units disabled: persistent and timer false" '{"enabled":true,"persistent":false,"timer":false,"reason":null,'"${TOOL_LINE#\{}" "$PC"
rm -f "$TIMERU"
systemctl enable "$FW_ALLOW_TIMER" > /dev/null
jstatus
check "json committee on, timer unit file gone: timer false" '{"enabled":true,"persistent":false,"timer":false,"reason":null,'"${TOOL_LINE#\{}" "$PC"
unset TN_P2P_STUB_OUT_STATUS_JSON

# --- auto: off removes the timer, status reports it, auto reconciles ---------------------
# node_stake_status, tn_root_dir_ok (the libexec parent), fw_auto_engine_put
# (install -m, as this user) and fw_auto_runner_check (CHECK_OK) are stubs; the
# runner, the units and the record go through the fixture's tn_write_root_file,
# so WRITES and the files under $R show what auto wrote. The engine copy is
# built for real under $R from the fixture checkout. STAKE_LINE, STAKE_RC and
# CHECK_OK are exported for the driver's stubs too.
AUTOU="$R/etc/systemd/system/telcoin-p2p-committee.service"
AUTOT="$R/etc/systemd/system/telcoin-p2p-committee.timer"
AUTOR="$R/usr/local/libexec/telcoin/tn-p2p-committee-auto"
AUTOE="$R/usr/local/libexec/telcoin/tn-p2p-committee-engine"
AUTOD="$R/var/lib/telcoin-p2p-committee"
ENGINE_PATH=/usr/local/libexec/telcoin/tn-p2p-committee-engine
STAKE_CALLS="$T/stake.calls"
ADDR=0x1111111111111111111111111111111111111111
export STAKE_LINE="" STAKE_RC=0 CHECK_OK=true
node_stake_status() { printf '%s\n' "$*" >> "$STAKE_CALLS"; printf '%s\n' "${STAKE_LINE:-}"; return "${STAKE_RC:-0}"; }
tn_root_dir_ok() { printf '%s\n' "${1-}" >> "$T/rootdir.calls"; [[ "${ROOT_OK:-true}" == true ]]; }
fw_auto_engine_put() { install -m "$3" "$1" "$2"; }
fw_auto_runner_check() { [[ "${CHECK_OK:-true}" == true ]]; }
auto_present() { [[ -e "$AUTOU" || -e "$AUTOT" || -e "$AUTOR" || -e "$AUTOD" || -e "$AUTOE" ]]; }
auto_fixture() { fixture "$@"; rm -rf "$AUTOU" "$AUTOT" "$AUTOR" "$AUTOD" "$AUTOE"; : > "$STAKE_CALLS"; FW_AUTO_INFLIGHT=""; FW_AUTO_UNITS_REMOVED=false; STAKE_LINE=""; STAKE_RC=0; CHECK_OK=true; }
auto_units_put() { echo x > "$AUTOU"; echo x > "$AUTOT"; echo x > "$AUTOR"; mkdir -p "$AUTOD" "$AUTOE/lib"; echo x > "$AUTOE/firewall-setup.sh"; printf '2026-11-25T10:00:00Z Active on 0\n' > "$AUTOD/last"; }
last_rec() { cut -d' ' -f2- "$AUTOD/last" 2>/dev/null; }

# the host baseline in the auto rows: fw_baseline_refresh is counted again
# (refreshes) until the real one is put back after the last of them
fw_baseline_refresh() { printf 'refresh\n' >> "$REFRESH"; }
# an operator's off removes the timer, its service, the runner, the engine copy
# and the record (the fixture's copy of the sync binary counts as an allowlist
# leftover, so it goes first and off has nothing else to do)
auto_fixture
auto_units_put
rm -f "$TN_P2P_ALLOW_BIN" "$REFRESH"
run fw_committee_off
check_rc "off (auto installed, mode off): rc 0" 0 "$RC"
check "off (auto installed, mode off): everything of auto gone" "no" "$(yn auto_present)"
check_in "off (auto installed, mode off): says the timer went" "off already; the auto timer was removed" "$OUT"
check_in "off (auto installed, mode off): says the engine copy went" "Removed ${ENGINE_PATH}" "$OUT"
check "off (auto installed, mode off): systemctl order" "disable --now telcoin-p2p-committee.timer
stop telcoin-p2p-committee.service
daemon-reload" "$(grep -v '^is-' "$SYSTEMCTL_LOG")"
check "off (auto installed, mode off): the host baseline made again once" "1" "$(refreshes)"
# nothing of auto installed: nothing removed, no refresh
auto_fixture
rm -f "$TN_P2P_ALLOW_BIN" "$REFRESH"
run fw_committee_off
check_rc "off (no auto, mode off): rc 0" 0 "$RC"
check_in "off (no auto, mode off): nothing to do" "off already; nothing to do" "$OUT"
check "off (no auto, mode off): no refresh" "0" "$(refreshes)"
# only the timer and the record: off says the timer went, but neither is in the
# directory the host baseline covers, so no refresh; only the runner, or only
# the engine copy: one
auto_fixture
echo x > "$AUTOT"; mkdir -p "$AUTOD"; printf '2026-11-25T10:00:00Z Active on 1\n' > "$AUTOD/last"
rm -f "$TN_P2P_ALLOW_BIN" "$REFRESH"
run fw_committee_off
check_rc "off (only the timer and the record, mode off): rc 0" 0 "$RC"
check "off (only the timer and the record, mode off): both gone" "no" "$(yn auto_present)"
check_in "off (only the timer and the record, mode off): says the timer went" "off already; the auto timer was removed" "$OUT"
check "off (only the timer and the record, mode off): no refresh" "0" "$(refreshes)"
auto_fixture
echo x > "$AUTOR"
rm -f "$TN_P2P_ALLOW_BIN" "$REFRESH"
run fw_committee_off
check "off (only the runner, mode off): rc 0, the runner gone" "0|no" "$RC|$(yn auto_present)"
check "off (only the runner, mode off): the host baseline made again once" "1" "$(refreshes)"
auto_fixture
mkdir -p "$AUTOE/lib"; echo x > "$AUTOE/firewall-setup.sh"
rm -f "$TN_P2P_ALLOW_BIN" "$REFRESH"
run fw_committee_off
check "off (only the engine copy, mode off): rc 0, the copy gone" "0|no" "$RC|$(yn auto_present)"
check "off (only the engine copy, mode off): the host baseline made again once" "1" "$(refreshes)"
# auto's own off keeps them
auto_fixture
auto_units_put
rm -f "$TN_P2P_ALLOW_BIN" "$REFRESH"
FW_AUTO_INFLIGHT=true
run fw_committee_off
FW_AUTO_INFLIGHT=""
check_rc "off (auto in flight): rc 0" 0 "$RC"
check "off (auto in flight): everything of auto kept" "yes" "$(yn auto_present)"
check "off (auto in flight): the engine copy kept" "yes" "$(yn test -f "$AUTOE/firewall-setup.sh")"
check_in "off (auto in flight): nothing to do" "off already; nothing to do" "$OUT"
check_lacks "off (auto in flight): the auto units not touched" "telcoin-p2p-committee" "$(cat "$SYSTEMCTL_LOG")"
check "off (auto in flight): no refresh" "0" "$(refreshes)"
# the kill switch with the mode on: the allowlist goes, and so does auto
auto_fixture
run fw_committee_on
simulate_apply
auto_units_put
: > "$SYSTEMCTL_LOG"
rm -f "$REFRESH"
run fw_committee_off
check_rc "off (auto installed, mode on): rc 0" 0 "$RC"
check "off (auto installed, mode on): everything of auto gone" "no" "$(yn auto_present)"
check_has "off (auto installed, mode on): P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check_has "off (auto installed, mode on): the auto timer stopped" "disable --now telcoin-p2p-committee.timer" "$(cat "$SYSTEMCTL_LOG")"
check "off (auto installed, mode on): the host baseline made again once, not twice" "1" "$(refreshes)"

# --- status: the Auto and Engine lines --------------------------------------------------------
auto_fixture
run fw_committee_report
check_rc "report (auto not installed): rc 0" 0 "$RC"
check_in "report (auto not installed): how to install it" "Auto: not installed (sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee auto follows the ConsensusRegistry)" "$OUT"
check_lacks "report (auto not installed): no engine line" "Engine:" "$OUT"
echo x > "$AUTOT"
run fw_committee_report
check_in "report (timer, no record): no run yet" "Auto: telcoin-p2p-committee.timer installed; no run recorded yet" "$OUT"
check_in "report (timer, no engine copy): says so" "Engine: ${ENGINE_PATH} is not installed; run sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee auto" "$OUT"
mkdir -p "$AUTOD"; printf '2026-11-25T10:00:00Z Active on 0\n' > "$AUTOD/last"
run fw_committee_report
check_in "report (timer, a record): the last run" "Auto: telcoin-p2p-committee.timer installed; last run 2026-11-25T10:00:00Z: registry status Active, mode on, exit 0" "$OUT"
printf '2026-11-25T10:30:00Z unreadable none 1\n' > "$AUTOD/last"
run fw_committee_report
check_in "report (timer, an unreadable run): mode unchanged" "last run 2026-11-25T10:30:00Z: registry status unreadable, mode unchanged, exit 1" "$OUT"
printf '2026-11-25T11:00:00Z Active tool-mismatch 1\n' > "$AUTOD/last"
run fw_committee_report
check_in "report (timer, a tool mismatch): says so" "last run 2026-11-25T11:00:00Z: registry status Active, mode tool-mismatch, exit 1" "$OUT"

# --- dispatch: auto, through main with the real on and off ------------------------------------
auto_fixture "VALIDATOR_ADDRESS=$ADDR"
STAKE_LINE="3 0 0 0"
drun --p2p-committee auto
check_rc "dispatch auto (Active): rc 0" 0 "$RC"
check_has "dispatch auto (Active): P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
check "dispatch auto (Active): the runner and the units written" "yes" "$(yn test -f "$AUTOR" -a -f "$AUTOU" -a -f "$AUTOT")"
check "dispatch auto (Active): the engine copy holds the script, the library and the keys" "yes" \
    "$(yn test -f "$AUTOE/firewall-setup.sh" -a -f "$AUTOE/lib/common.sh" -a -f "$AUTOE/lib/fallback.sh" -a -f "$AUTOE/lib/testnet-addons.env" -a -f "$AUTOE/lib/release-keys/MavenRain.asc")"
check "dispatch auto (Active): the record" "Active on 0" "$(last_rec)"
check_has "dispatch auto (Active): ownership migration first (fw_wants_meta_write auto)" "migrate" "$(cat "$WRITES")"
check_in "dispatch auto (Active): summary" "P2P committee auto: registry status Active; mode on; engine installed; timer installed; exit 0" "$OUT"
simulate_apply
STAKE_LINE="5 0 0 0"
drun --p2p-committee=auto
check_rc "dispatch --p2p-committee=auto (Exited): rc 0" 0 "$RC"
check_has "dispatch auto (Exited): P2P_COMMITTEE=off" "P2P_COMMITTEE=off" "$(cat "$META")"
check "dispatch auto (Exited): the allowlist gone, the auto units and the engine copy kept" "no yes" "$(yn allow_present) $(yn test -f "$AUTOT" -a -f "$AUTOU" -a -f "$AUTOR" -a -f "$AUTOE/firewall-setup.sh")"
check "dispatch auto (Exited): the record" "Exited off 0" "$(last_rec)"
check_in "dispatch auto (Exited): summary" "registry status Exited; mode off; engine unchanged; timer installed; exit 0" "$OUT"
# tick through main: the mode follows, nothing of auto is installed
auto_fixture "VALIDATOR_ADDRESS=$ADDR"
STAKE_LINE="3 0 0 0"
drun --p2p-committee tick
check_rc "dispatch tick (Active): rc 0" 0 "$RC"
check_has "dispatch tick (Active): P2P_COMMITTEE=on" "P2P_COMMITTEE=on" "$(cat "$META")"
check "dispatch tick (Active): no runner, unit or engine copy" "no" "$(yn test -e "$AUTOR" -o -e "$AUTOU" -o -e "$AUTOT" -o -e "$AUTOE")"
check "dispatch tick (Active): the record" "Active on 0" "$(last_rec)"
check_has "dispatch tick (Active): ownership migration first (fw_wants_meta_write tick)" "migrate" "$(cat "$WRITES")"
check_in "dispatch tick (Active): summary" "P2P committee tick: registry status Active; mode on; exit 0" "$OUT"

# --- the commands a timer run prints name the scripts checkout --------------------------------
# auto records the checkout it ran from in ${AUTOD}/checkout. The engine copy
# (FW_UNDER_TEST=$AUTOE through the driver, as the runner runs it) names that
# checkout in the commands it prints. With no record, or one that is not a
# single safe absolute path outside the copy, or one in a directory that fails
# the root test (AUTOD_OK=false), it names ~/telcoin-node-scripts, and the value
# it refused is not printed.
auto_fixture "VALIDATOR_ADDRESS=$ADDR"
STAKE_LINE="1 0 0 0"
drun --p2p-committee auto
check_rc "auto records the checkout: rc 0" 0 "$RC"
check "auto records the checkout: one line, the checkout" "1|$T/fw" "$(wc -l < "$AUTOD/checkout" | tr -d ' ')|$(cat "$AUTOD/checkout")"
check "auto records the checkout: written once, 0644, through tn_write_root_file" "${AUTOD}/checkout 0644" "$(grep -F "${AUTOD}/checkout" "$WRITES")"
# the tick turns the mode on, so on's closing line and the empty floor's warning
# both print a command
: > "$WRITES"
STAKE_LINE="2 0 0 0"
TN_P2P_STUB_FLOOR="# floor 1" FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check "tick as the engine copy: FW_UNDER_TEST is gone after the run" "unset" "${FW_UNDER_TEST-unset}"
check_rc "tick as the engine copy: rc 0" 0 "$RC"
check_in "tick as the engine copy: mode on" "P2P committee tick: registry status PendingActivation; mode on; exit 0" "$OUT"
check_in "tick as the engine copy: the off command names the checkout" "syncs it every 5 minutes; sudo bash $T/fw/firewall-setup.sh --p2p-committee off opens the P2P ports" "$OUT"
check_in "tick as the engine copy: the floor warning names the checkout's edit-config.sh" "(sudo bash $T/fw/edit-config.sh --set bootstrap_peers=FILE)" "$OUT"
check_lacks "tick as the engine copy: no command names the copy" "${ENGINE_PATH}/" "$OUT"
check_lacks "tick as the engine copy: nor the fixture's copy" "${AUTOE}/" "$OUT"
check_lacks "tick as the engine copy: nor ~/telcoin-node-scripts" "sudo bash ~/telcoin-node-scripts" "$OUT"
check "tick as the engine copy: the checkout record not written" "" "$(grep -F "${AUTOD}/checkout" "$WRITES")"
check "tick as the engine copy: the checkout record unchanged" "1|$T/fw" "$(wc -l < "$AUTOD/checkout" | tr -d ' ')|$(cat "$AUTOD/checkout")"
# auto from another checkout records that one instead
mkdir -p "$T/fw2"
cp "$T/fw/firewall-setup.sh" "$T/fw2/"
ln -s "${TN_TEST_REPO}/lib" "$T/fw2/lib"
: > "$WRITES"
STAKE_LINE="3 0 0 0"
FW_UNDER_TEST="$T/fw2" drun --p2p-committee auto
check_rc "auto (another checkout): rc 0" 0 "$RC"
check "auto (another checkout): the record names it" "1|$T/fw2" "$(wc -l < "$AUTOD/checkout" | tr -d ' ')|$(cat "$AUTOD/checkout")"
check "auto (another checkout): the record written once" "${AUTOD}/checkout 0644" "$(grep -F "${AUTOD}/checkout" "$WRITES")"
# auto run from the engine copy itself records nothing and leaves the record
: > "$WRITES"
FW_UNDER_TEST="$AUTOE" drun --p2p-committee auto
check_rc "auto (run from the engine copy): rc 0" 0 "$RC"
check "auto (run from the engine copy): the record as it was, not written" "1|$T/fw2|" "$(wc -l < "$AUTOD/checkout" | tr -d ' ')|$(cat "$AUTOD/checkout")|$(grep -F "${AUTOD}/checkout" "$WRITES")"
check_lacks "auto (run from the engine copy): no word about a path not recorded" "is not recorded for the timer" "$OUT"
# a record that holds shell syntax: the copy neither runs it nor prints it
printf '%s\n' "/srv/zqhostile;\$(touch $T/zqran)\`touch $T/zqran\`" > "$AUTOD/checkout"
TN_P2P_STUB_FLOOR="# floor 1" FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check_rc "tick as the engine copy (a hostile record): rc 0" 0 "$RC"
check_in "tick as the engine copy (a hostile record): names ~/telcoin-node-scripts" "(sudo bash ~/telcoin-node-scripts/edit-config.sh --set bootstrap_peers=FILE)" "$OUT"
check_lacks "tick as the engine copy (a hostile record): its value not printed" "zqhostile" "$OUT"
check "tick as the engine copy (a hostile record): nothing of it run" "no" "$(yn test -e "$T/zqran")"
# a symlink in place of the record, to a file that holds a good path
printf '%s\n' "/srv/zqlinked/telcoin-node-scripts" > "$T/zqlinked.rec"
rm -f "$AUTOD/checkout"
ln -s "$T/zqlinked.rec" "$AUTOD/checkout"
TN_P2P_STUB_FLOOR="# floor 1" FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check_in "tick as the engine copy (a symlinked record): names ~/telcoin-node-scripts" "(sudo bash ~/telcoin-node-scripts/edit-config.sh --set bootstrap_peers=FILE)" "$OUT"
check_lacks "tick as the engine copy (a symlinked record): its target not printed" "zqlinked" "$OUT"
# auto from a checkout whose path cannot be recorded (a space): it says so,
# writes no record and removes the older one, so a tick names the fallback
rm -f "$AUTOD/checkout"
printf '%s\n' "$T/fw" > "$AUTOD/checkout"
mkdir -p "$T/zq dir/fw"
cp "$T/fw/firewall-setup.sh" "$T/zq dir/fw/"
ln -s "${TN_TEST_REPO}/lib" "$T/zq dir/fw/lib"
: > "$WRITES"
FW_UNDER_TEST="$T/zq dir/fw" drun --p2p-committee auto
check_rc "auto (a checkout path with a space): rc 0" 0 "$RC"
check_in "auto (a checkout path with a space): says it is not recorded" "This checkout's path is not recorded for the timer's runs, so the commands they print name ~/telcoin-node-scripts instead. A recorded path holds only ASCII letters, digits and . _ / @ + -, at most 1024 characters." "$OUT"
check "auto (a checkout path with a space): no record written" "" "$(grep -F "${AUTOD}/checkout" "$WRITES")"
check "auto (a checkout path with a space): the older record removed" "no" "$(yn test -e "$AUTOD/checkout" -o -L "$AUTOD/checkout")"
check_in "auto (a checkout path with a space): summary" "registry status Active; mode unchanged; engine unchanged; timer installed; exit 0" "$OUT"
TN_P2P_STUB_FLOOR="# floor 1" FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check_rc "tick as the engine copy (no record): rc 0" 0 "$RC"
check_in "tick as the engine copy (no record): names ~/telcoin-node-scripts" "(sudo bash ~/telcoin-node-scripts/edit-config.sh --set bootstrap_peers=FILE)" "$OUT"
check_lacks "tick as the engine copy (no record): no command names a directory of this host" "sudo bash /" "$OUT"
# the engine copy cannot go in (a regular file where its directory goes): auto
# stops before the record, so none is written and the older one stays as it was
rm -rf "$AUTOE"
: > "$AUTOE"
printf '%s\n' "/srv/zqkept/s" > "$AUTOD/checkout"
: > "$WRITES"
drun --p2p-committee auto
check_rc "auto (the engine copy cannot go in): rc 1" 1 "$RC"
check "auto (the engine copy cannot go in): no record written" "" "$(grep -F "${AUTOD}/checkout" "$WRITES")"
check "auto (the engine copy cannot go in): the older record as it was" "1|/srv/zqkept/s" "$(wc -l < "$AUTOD/checkout" | tr -d ' ')|$(cat "$AUTOD/checkout")"
rm -f "$AUTOE"
# the record cannot be written: auto warns and removes the older record, so a
# tick names ~/telcoin-node-scripts and not another checkout; the exit status
# stays 0 and the units still go in after it
printf '%s\n' "/srv/zqolder/s" > "$AUTOD/checkout"
rm -f "$AUTOT"
: > "$WRITES"
WRITE_FAIL="${AUTOD}/checkout" drun --p2p-committee auto
check_rc "auto (the record cannot be written): rc 0" 0 "$RC"
check_in "auto (the record cannot be written): says so" "/var/lib/telcoin-p2p-committee/checkout could not be written, so this checkout was not recorded for the commands the timer's runs print." "$OUT"
check "auto (the record cannot be written): the write tried once" "${AUTOD}/checkout 0644" "$(grep -F "${AUTOD}/checkout" "$WRITES")"
check "auto (the record cannot be written): the older record removed" "no" "$(yn test -e "$AUTOD/checkout" -o -L "$AUTOD/checkout")"
check "auto (the record cannot be written): the timer written" "yes|${AUTOT} 0644" "$(yn test -f "$AUTOT")|$(grep -F "$AUTOT" "$WRITES")"
check_in "auto (the record cannot be written): summary" "timer installed; exit 0" "$OUT"
TN_P2P_STUB_FLOOR="# floor 1" FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check_in "tick as the engine copy (after a record that could not be written): names ~/telcoin-node-scripts" "(sudo bash ~/telcoin-node-scripts/edit-config.sh --set bootstrap_peers=FILE)" "$OUT"
check_lacks "tick as the engine copy (after a record that could not be written): not the older record" "zqolder" "$OUT"
# a record in a directory that fails the root test (AUTOD_OK=false) is not
# taken, though it names the checkout the first tick named; with the test
# passing again it is
printf '%s\n' "$T/fw" > "$AUTOD/checkout"
AUTOD_OK=false TN_P2P_STUB_FLOOR="# floor 1" FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check_rc "tick as the engine copy (the record directory fails the root test): rc 0" 0 "$RC"
check_in "tick as the engine copy (the record directory fails the root test): names ~/telcoin-node-scripts" "(sudo bash ~/telcoin-node-scripts/edit-config.sh --set bootstrap_peers=FILE)" "$OUT"
check_lacks "tick as the engine copy (the record directory fails the root test): not the record" "sudo bash $T/fw/" "$OUT"
TN_P2P_STUB_FLOOR="# floor 1" FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check_in "tick as the engine copy (the record directory passes again): names the record" "(sudo bash $T/fw/edit-config.sh --set bootstrap_peers=FILE)" "$OUT"

# the record case by case: fw_auto_checkout_read here, then the engine copy's
# own top level in a new bash (sourced without main), which prints the Auto line
# (no timer) and the words for an unfinished off. Its root test of the record
# directory is the driver's stub, put in place by the same RETURN trap
# (AUTOD_OK=false copyrun fails it).
rm -f "$AUTOT"
AUTOD_STUB='tn_root_dir_ok() { [[ "${1-}" == "${TN_ROOT_PREFIX}/var/lib/telcoin-p2p-committee" && "${AUTOD_OK:-true}" == true ]]; }'
copyrun() { OUT="$(bash -c 'trap "$2" RETURN; source "$1/firewall-setup.sh"; trap - RETURN; fw_auto_report; fw_allow_off_unfinished_text' _ "$AUTOE" "$AUTOD_STUB" 2>&1)"; }
LONG="$(printf '%01024d' 0 | tr 0 a)"
# put_rec CASE -- write the record of CASE (none: no record); TOK is a part of
# its value that no output may show ("" when it has none)
put_rec() {
    rm -rf "$AUTOD/checkout"
    TOK=""
    case "$1" in
        none) ;;
        empty) : > "$AUTOD/checkout" ;;
        "an empty line") printf '\n' > "$AUTOD/checkout" ;;
        relative) TOK="zqrel/telcoin-node-scripts" ;;
        "a semicolon") TOK="/srv/zqsemi;id" ;;
        "a space") TOK="/srv/zq space/s" ;;
        "a command substitution") TOK='/srv/$(zqcmd)/s' ;;
        "a backquote") TOK='/srv/`zqcmd`/s' ;;
        "an escape") printf '/srv/zq\033zqesc/s\n' > "$AUTOD/checkout"; TOK="zqesc" ;;
        "two lines") printf '/srv/zqfirst/s\n/srv/zqsecond/s\n' > "$AUTOD/checkout"; TOK="zqfirst" ;;
        "an empty second line") printf '/srv/zqsecond/s\n\n' > "$AUTOD/checkout"; TOK="zqsecond" ;;
        "no newline") printf '/srv/zqnonl/s' > "$AUTOD/checkout"; TOK="zqnonl" ;;
        "a .. component") TOK="/srv/zqdot/../s" ;;
        "a . component") TOK="/srv/zqdot/./s" ;;
        "an empty component") TOK="/srv//zqdbl/s" ;;
        "a trailing slash") TOK="/srv/zqtrail/s/" ;;
        "/ alone") printf '/\n' > "$AUTOD/checkout" ;;
        "the engine copy") TOK="$AUTOE" ;;
        "a path under the engine copy") TOK="$AUTOE/zqsub" ;;
        "1025 characters") TOK="/${LONG}" ;;
        # the read takes these 1025 characters whole, so only the bound refuses them
        "1025 characters, no newline") printf '/%s' "$LONG" > "$AUTOD/checkout"; TOK="/${LONG}" ;;
        "a symlink") printf '/srv/zqlinked/s\n' > "$T/zqlinked.rec"; ln -s "$T/zqlinked.rec" "$AUTOD/checkout"; TOK="zqlinked" ;;
        "a directory") mkdir "$AUTOD/checkout" ;;
    esac
    if [[ -n "$TOK" && ! -e "$AUTOD/checkout" && ! -L "$AUTOD/checkout" ]]; then
        printf '%s\n' "$TOK" > "$AUTOD/checkout"
    fi
}
for c in none empty "an empty line" relative "a semicolon" "a space" "a command substitution" "a backquote" "an escape" "two lines" \
    "an empty second line" "no newline" "a .. component" "a . component" "an empty component" "a trailing slash" \
    "/ alone" "the engine copy" "a path under the engine copy" "1025 characters" "1025 characters, no newline" \
    "a symlink" "a directory"; do
    put_rec "$c"
    RC=0; v="$(fw_auto_checkout_read)" || RC=$?
    check "checkout record (${c}): refused, nothing printed" "1|" "$RC|$v"
    copyrun
    check_in "checkout record (${c}): the copy's Auto line names ~/telcoin-node-scripts" "Auto: not installed (sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee auto follows" "$OUT"
    check_in "checkout record (${c}): so do the words for an unfinished off" "finish it with: sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee off" "$OUT"
    if [[ -n "$TOK" ]]; then
        check_lacks "checkout record (${c}): its value not printed" "$TOK" "$OUT"
    fi
done
# a FIFO is not a regular file: never opened (a writer waits on it, so a read
# would not block; it is killed after)
rm -rf "$AUTOD/checkout"
mkfifo "$AUTOD/checkout"
( printf '/srv/zqfifo/s\n' > "$AUTOD/checkout" ) 2>/dev/null &
FIFO_PID=$!
RC=0; v="$(fw_auto_checkout_read)" || RC=$?
check "checkout record (a FIFO): refused, nothing printed" "1|" "$RC|$v"
{ kill "$FIFO_PID"; wait "$FIFO_PID"; } 2>/dev/null
rm -f "$AUTOD/checkout"
# records the copy takes: each is read back and named in both messages
for c in "a plain path" "every sign allowed" "1024 characters"; do
    case "$c" in
        "a plain path") good="/home/operator/telcoin-node-scripts" ;;
        "every sign allowed") good="/home/op_x/a.b@c+d-e/S9" ;;
        *) good="/${LONG#a}" ;;
    esac
    rm -rf "$AUTOD/checkout"
    printf '%s\n' "$good" > "$AUTOD/checkout"
    RC=0; v="$(fw_auto_checkout_read)" || RC=$?
    check "checkout record (${c}): read" "0|${good}" "$RC|$v"
    copyrun
    check_in "checkout record (${c}): the copy's Auto line names it" "Auto: not installed (sudo bash ${good}/firewall-setup.sh --p2p-committee auto follows" "$OUT"
    check_in "checkout record (${c}): so do the words for an unfinished off" "finish it with: sudo bash ${good}/firewall-setup.sh --p2p-committee off" "$OUT"
done
# the last of them in a directory that fails the root test is not taken
AUTOD_OK=false copyrun
check_in "checkout record (its directory fails the root test): the copy's Auto line names ~/telcoin-node-scripts" "Auto: not installed (sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee auto follows" "$OUT"
check_in "checkout record (its directory fails the root test): so do the words for an unfinished off" "finish it with: sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee off" "$OUT"
check_lacks "checkout record (its directory fails the root test): its value not printed" "${good}" "$OUT"
# a non-ASCII letter (e with an acute accent, written as its UTF-8 bytes). In a
# UTF-8 locale on glibc a range such as a-z takes it, and the list of
# fw_auto_checkout_ok does not. The rows run in the first locale here where a
# range takes it, and first show that it does; where no locale does (musl in
# bash:3.2, perhaps macOS), a range and the list cannot be told apart there, so
# they are skipped.
EACUTE="$(printf '\303\251')"
UTF8_LOC=""
for loc in en_US.UTF-8 en_US.utf8 C.UTF-8; do
    if ( export LC_ALL="$loc"; re='^[a-z]$'; [[ "$EACUTE" =~ $re ]] ) 2>/dev/null; then
        UTF8_LOC="$loc"
        break
    fi
done
if [[ -n "$UTF8_LOC" ]]; then
    printf '/srv/zqacute%s/s\n' "$EACUTE" > "$AUTOD/checkout"
    v="$(export LC_ALL="$UTF8_LOC"; re='^/srv/zqacute[a-z]/s$'; p="$(cat "$AUTOD/checkout")"
        if [[ "$p" =~ $re ]]; then printf 'a range takes it|'; else printf 'a range refuses it|'; fi
        rc=0; out="$(fw_auto_checkout_read)" || rc=$?
        printf '%s|%s' "$rc" "$out")"
    check "checkout record (a non-ASCII letter, ${UTF8_LOC}): a range takes it, the record is refused, nothing printed" "a range takes it|1|" "$v"
    LC_ALL="$UTF8_LOC" copyrun
    check_in "checkout record (a non-ASCII letter, ${UTF8_LOC}): the copy's Auto line names ~/telcoin-node-scripts" "Auto: not installed (sudo bash ~/telcoin-node-scripts/firewall-setup.sh --p2p-committee auto follows" "$OUT"
    check_lacks "checkout record (a non-ASCII letter, ${UTF8_LOC}): its value not printed" "zqacute" "$OUT"
    RC=0; ( export LC_ALL="$UTF8_LOC"; fw_auto_checkout_ok "/srv/zqacute${EACUTE}/s" ) || RC=$?
    check_rc "checkout path (a non-ASCII letter, ${UTF8_LOC}): is not recorded" 1 "$RC"
    # and one character that each of the other two ranges would take
    for pair in 'A-Z:\303\211' '0-9:\302\262'; do
        rng="${pair%%:*}"
        ch="$(printf "${pair#*:}")"
        v="$(export LC_ALL="$UTF8_LOC"; re="^[${rng}]\$"
            if [[ "$ch" =~ $re ]]; then printf 'a range takes it|'; else printf 'a range refuses it|'; fi
            rc=0; ( fw_auto_checkout_ok "/srv/zq${ch}/s" ) || rc=$?; printf '%s' "$rc")"
        check "checkout path (a non-ASCII character in ${rng}, ${UTF8_LOC}): is not recorded" "a range takes it|1" "$v"
    done
else
    skip "checkout record (a non-ASCII letter)" "no locale here lets a range such as a-z take a non-ASCII letter, so a range and the list of fw_auto_checkout_ok cannot be told apart"
fi
printf '%s\n' "$good" > "$AUTOD/checkout"
# auto holds the path of its own checkout to the same bound before it records it
RC=0; fw_auto_checkout_ok "/${LONG#a}" || RC=$?
check_rc "checkout path (1024 characters): may be recorded" 0 "$RC"
RC=0; fw_auto_checkout_ok "/${LONG}" || RC=$?
check_rc "checkout path (1025 characters): is not recorded" 1 "$RC"
# from a checkout the record is not used: the commands name that checkout
OUT="$(bash -c 'source "$1/firewall-setup.sh"; fw_auto_report; fw_allow_off_unfinished_text' _ "$T/fw" 2>&1)"
check_in "from the checkout (a record names another): the Auto line names the checkout" "Auto: not installed (sudo bash $T/fw/firewall-setup.sh --p2p-committee auto follows" "$OUT"
check_in "from the checkout (a record names another): so do the words for an unfinished off" "finish it with: sudo bash $T/fw/firewall-setup.sh --p2p-committee off" "$OUT"
check_lacks "from the checkout (a record names another): the record not used" "${good}" "$OUT"
# the script's text: no command is built from SCRIPT_DIR; 40 use FW_CMD_DIR
# (counted with awk: busybox grep -o prints one match per line), and the printf
# of the unfinished off, which a search for "bash ${...}/" cannot see, is fed
# FW_CMD_DIR
check "commands: none built from SCRIPT_DIR" "0" "$(grep -cF 'bash ${SCRIPT_DIR}/' "$T/fw/firewall-setup.sh")"
check "commands: FW_CMD_DIR used 41 times" "41" \
    "$(awk -v s='${FW_CMD_DIR}/' '{ while ((i = index($0, s)) > 0) { n++; $0 = substr($0, i + length(s)) } } END { print n + 0 }' "$T/fw/firewall-setup.sh")"
check_in "commands: the unfinished off's printf is fed FW_CMD_DIR" "finish it with: sudo bash %s/firewall-setup.sh --p2p-committee off' \"\$left\" \"\$FW_CMD_DIR\"" \
    "$(grep -F 'finish it with: sudo bash %s/' "$T/fw/firewall-setup.sh")"

# --- auto that leaves a tool of another version: said, exit 1 ---------------------------------
# through the driver, with the real on. A tick that wants on refuses a tool that
# is not the pin, so auto, which installs the pin, says so when the tool is still
# not the pin after it, and ends with 1 in place of 0; 2 and 3 stay. The record
# stays what the reconcile did. TN_P2P_STUB_VERSION makes the stub tool report
# another version; old_bin is a tool that prints only that.
TOOL_PIN_LINE="not the pin ${TN_P2P_ALLOW_VERSION#v}, so the timer's runs will not turn P2P committee mode on or resync it until the tool is the pinned version; run: sudo bash $T/fw/firewall-setup.sh --p2p-committee auto"
# the mode on and the install fails: on syncs with the installed tool
auto_fixture "VALIDATOR_ADDRESS=$ADDR"
STAKE_LINE="3 0 0 0"
drun --p2p-committee auto
simulate_apply
: > "$INSTALLS"
TN_P2P_STUB_VERSION=0.0.9 INSTALL_RC=2 drun --p2p-committee auto
check_rc "auto (mode on, the install fails): rc 1" 1 "$RC"
check_in "auto (mode on, the install fails): on synced with the installed tool" "could not be installed; syncing with the installed binary." "$OUT"
check_in "auto (mode on, the install fails): names both versions and the rerun" "The installed tn-p2p-allow-sync reports \"tn-p2p-allow-sync 0.0.9\", ${TOOL_PIN_LINE}" "$OUT"
check "auto (mode on, the install fails): one install" "install fw_baseline_say" "$(cat "$INSTALLS")"
check "auto (mode on, the install fails): the record is what the reconcile did" "Active on 0" "$(last_rec)"
check_in "auto (mode on, the install fails): summary" "P2P committee auto: registry status Active; mode unchanged; engine unchanged; timer installed; exit 1" "$OUT"
check_in "auto (mode on, the install fails): the summary is a warning" "[WARN]" "$(grep -F 'P2P committee auto:' <<< "$OUT")"
check "auto (mode on, the install fails): the tool line after the engine line, before the summary" "engine tool summary" \
    "$(awk '/The engine copy .* is unchanged/ { printf "engine " } /The installed tn-p2p-allow-sync reports/ { printf "tool " } /P2P committee auto:/ { printf "summary" }' <<< "$OUT")"
# the mode off and the install fails: on's own 2 stays
auto_fixture "VALIDATOR_ADDRESS=$ADDR"
STAKE_LINE="3 0 0 0"
old_bin
INSTALL_RC=2 drun --p2p-committee auto
check_rc "auto (mode off, the install fails): rc 2, on's" 2 "$RC"
check_in "auto (mode off, the install fails): names both versions and the rerun" "The installed tn-p2p-allow-sync reports \"tn-p2p-allow-sync 0.0.9\", ${TOOL_PIN_LINE}" "$OUT"
check "auto (mode off, the install fails): one install" "install fw_baseline_say" "$(cat "$INSTALLS")"
check "auto (mode off, the install fails): the record" "Active on 2" "$(last_rec)"
check_in "auto (mode off, the install fails): summary" "registry status Active; mode unchanged; engine installed; timer installed; exit 2" "$OUT"
# the install works again: the pin goes in, exit 0, nothing said of the tool
: > "$INSTALLS"
drun --p2p-committee auto
check_rc "auto (the install works again): rc 0" 0 "$RC"
check "auto (the install works again): one install" "install fw_baseline_say" "$(cat "$INSTALLS")"
check_lacks "auto (the install works again): no tool line" "The installed tn-p2p-allow-sync reports" "$OUT"
check "auto (the install works again): the record" "Active on 0" "$(last_rec)"
check_in "auto (the install works again): summary" "registry status Active; mode on; engine unchanged; timer installed; exit 0" "$OUT"
# a tick of the engine copy that finds a tool of another version names the
# rerun of auto from the recorded checkout, and installs nothing
: > "$INSTALLS"
TN_P2P_STUB_VERSION=0.0.9 FW_UNDER_TEST="$AUTOE" drun --p2p-committee tick
check_rc "tick as the engine copy (a tool of another version): rc 1" 1 "$RC"
check_in "tick as the engine copy (a tool of another version): names the rerun from the checkout" "The installed tn-p2p-allow-sync reports \"tn-p2p-allow-sync 0.0.9\", not the pin ${TN_P2P_ALLOW_VERSION#v} of this engine copy, so this tick changed nothing; run: sudo bash $T/fw/firewall-setup.sh --p2p-committee auto" "$OUT"
check_lacks "tick as the engine copy (a tool of another version): no command names the copy" "${ENGINE_PATH}/" "$OUT"
check_lacks "tick as the engine copy (a tool of another version): nor the fixture's copy" "${AUTOE}/" "$OUT"
check "tick as the engine copy (a tool of another version): the record" "Active tool-mismatch 1" "$(last_rec)"
check "tick as the engine copy (a tool of another version): nothing installed" "" "$(cat "$INSTALLS")"
# the registry wants off: off removes the tool, so no other version is left to name
auto_fixture "VALIDATOR_ADDRESS=$ADDR"
STAKE_LINE="5 0 0 0"
old_bin
drun --p2p-committee auto
check "auto (Exited, a tool of another version): rc 0, off removed the tool" "0|no" "$RC|$(yn test -e "$TN_P2P_ALLOW_BIN")"
check_lacks "auto (Exited, a tool of another version): no tool line" "The installed tn-p2p-allow-sync reports" "$OUT"
check "auto (Exited, a tool of another version): the record" "Exited off 0" "$(last_rec)"

# --- auto: reconcile (on and off are counted stubs from here on) ------------------------------
ON_CALLS=0; OFF_CALLS=0; OFF_INFLIGHT=""; ON_RC=0
fw_committee_on() {
    ON_CALLS=$((ON_CALLS + 1))
    if [[ "${ON_RC:-0}" -eq 0 ]] && ! grep -q '^P2P_COMMITTEE=on$' "$META"; then printf 'P2P_COMMITTEE=on\n' >> "$META"; fi
    return "${ON_RC:-0}"
}
fw_committee_off() { OFF_CALLS=$((OFF_CALLS + 1)); OFF_INFLIGHT="$FW_AUTO_INFLIGHT"; return 0; }
auto_case() { auto_fixture "VALIDATOR_ADDRESS=$ADDR" "$@"; ON_CALLS=0; OFF_CALLS=0; OFF_INFLIGHT=""; ON_RC=0; }
for st in 2:PendingActivation 3:Active 4:PendingExit; do
    auto_case
    STAKE_LINE="${st%%:*} 0 0 0"
    run fw_committee_auto
    check_rc "auto (${st#*:}): rc 0" 0 "$RC"
    check "auto (${st#*:}): on once, off never" "1 0" "$ON_CALLS $OFF_CALLS"
    check "auto (${st#*:}): the record" "${st#*:} on 0" "$(last_rec)"
    check "auto (${st#*:}): one stake read" "$ADDR" "$(cat "$STAKE_CALLS")"
    check "auto (${st#*:}): the record, the runner and the units written" "${AUTOD}/last 0644
${AUTOD}/checkout 0644
${AUTOR} 0755
${AUTOU} 0644
${AUTOT} 0644" "$(grep 'p2p-committee' "$WRITES" | grep -v '^layout')"
    check "auto (${st#*:}): the record dir laid out root 0755" "layout ${AUTOD} root 0755" "$(grep '^layout' "$WRITES")"
    check "auto (${st#*:}): the engine copy installed" "yes" "$(yn test -f "$AUTOE/firewall-setup.sh")"
    check "auto (${st#*:}): daemon-reload, then the timer enabled" "daemon-reload
enable --now telcoin-p2p-committee.timer" "$(grep -v '^is-' "$SYSTEMCTL_LOG")"
    check_in "auto (${st#*:}): summary" "P2P committee auto: registry status ${st#*:}; mode on; engine installed; timer installed; exit 0" "$OUT"
done
for st in 5:Exited 0:Undefined 1:Staked 6:Retired none:NoConsensusNFT; do
    auto_case
    STAKE_LINE="${st%%:*} 0 0 0"
    run fw_committee_auto
    check_rc "auto (${st#*:}): rc 0" 0 "$RC"
    check "auto (${st#*:}): off once with FW_AUTO_INFLIGHT, on never" "0 1 true" "$ON_CALLS $OFF_CALLS $OFF_INFLIGHT"
    check "auto (${st#*:}): the record" "${st#*:} off 0" "$(last_rec)"
    check "auto (${st#*:}): the timer installed" "yes" "$(yn test -f "$AUTOT")"
    check_in "auto (${st#*:}): summary" "registry status ${st#*:}; mode unchanged; engine installed; timer installed; exit 0" "$OUT"
done
# the status cannot be read: nothing changes, the copy and the timer still go in, exit 1
auto_case
STAKE_LINE="unknown rpc-error 429 too many requests"; STAKE_RC=2
run fw_committee_auto
check_rc "auto (unreadable): rc 1" 1 "$RC"
check "auto (unreadable): neither on nor off" "0 0" "$ON_CALLS $OFF_CALLS"
check "auto (unreadable): the record" "unreadable none 1" "$(last_rec)"
check_in "auto (unreadable): says so and tries again" "could not be read from the ConsensusRegistry over the local RPC (unknown rpc-error 429 too many requests); P2P committee mode stays as it is, and the next auto run tries again" "$OUT"
check "auto (unreadable): the copy and the timer still installed" "yes" "$(yn test -f "$AUTOT" -a -f "$AUTOE/firewall-setup.sh")"
check_in "auto (unreadable): summary" "registry status unreadable; mode unchanged; engine installed; timer installed; exit 1" "$OUT"
# a bad address: refused, nothing changed, no timer
auto_case
STAKE_LINE="unknown bad-address"; STAKE_RC=1
run fw_committee_auto
check_rc "auto (bad address): rc 1" 1 "$RC"
check "auto (bad address): nothing called, nothing written" "0 0 no" "$ON_CALLS $OFF_CALLS $(yn auto_present)"
check_in "auto (bad address): says so" "VALIDATOR_ADDRESS in .node-meta is not an address (${ADDR})" "$OUT"
# no VALIDATOR_ADDRESS: refused before any read
auto_fixture
ON_CALLS=0; OFF_CALLS=0
run fw_committee_auto
check_rc "auto (no VALIDATOR_ADDRESS): rc 1" 1 "$RC"
check "auto (no VALIDATOR_ADDRESS): no stake read, nothing called, nothing written" " 0 0 no" "$(cat "$STAKE_CALLS") $ON_CALLS $OFF_CALLS $(yn auto_present)"
check_in "auto (no VALIDATOR_ADDRESS): says so" "VALIDATOR_ADDRESS is not in .node-meta (prepare-stake.sh writes it), so --p2p-committee auto has nothing to follow" "$OUT"
auto_fixture "VALIDATOR_ADDRESS=$ADDR" "VALIDATOR_ADDRESS=$ADDR"
run fw_committee_auto
check_rc "auto (VALIDATOR_ADDRESS twice): rc 1" 1 "$RC"
check_in "auto (VALIDATOR_ADDRESS twice): says so" "set more than once" "$OUT"
# an older library: refused with 2
auto_case
unset -f node_stake_status
run fw_committee_auto
check_rc "auto (older library): rc 2" 2 "$RC"
check_in "auto (older library): names the function" "lacks node_stake_status" "$OUT"
node_stake_status() { printf '%s\n' "$*" >> "$STAKE_CALLS"; printf '%s\n' "${STAKE_LINE:-}"; return "${STAKE_RC:-0}"; }
# the runner's --check refuses the engine copy: the mode still follows, the copy
# and the runner are there, the units do not go in
auto_case
STAKE_LINE="3 0 0 0"; CHECK_OK=false
run fw_committee_auto
check_rc "auto (--check refused): rc 1" 1 "$RC"
check "auto (--check refused): on still ran" "1 0" "$ON_CALLS $OFF_CALLS"
check "auto (--check refused): no unit" "no" "$(yn test -e "$AUTOT" -o -e "$AUTOU")"
check "auto (--check refused): the copy and the runner written" "yes" "$(yn test -f "$AUTOR" -a -f "$AUTOE/firewall-setup.sh")"
check "auto (--check refused): the record" "Active on 0" "$(last_rec)"
check_in "auto (--check refused): names the check" "/usr/local/libexec/telcoin/tn-p2p-committee-auto --check refused the engine copy, so the P2P committee auto timer was not installed." "$OUT"
check_in "auto (--check refused): summary" "registry status Active; mode on; engine installed; timer not installed; exit 1" "$OUT"
check_lacks "auto (--check refused): no chown advice" "chown" "$OUT"
# a symlink where the engine copy goes: refused, no runner, no unit
auto_case
STAKE_LINE="3 0 0 0"
mkdir -p "$T/elsewhere" "${AUTOE%/*}"; ln -s "$T/elsewhere" "$AUTOE"
run fw_committee_auto
check_rc "auto (engine path is a symlink): rc 1" 1 "$RC"
check "auto (engine path is a symlink): nothing of the timer written" "no" "$(yn test -e "$AUTOT" -o -e "$AUTOU" -o -e "$AUTOR")"
check "auto (engine path is a symlink): the symlink left alone" "yes" "$(yn test -L "$AUTOE")"
check_in "auto (engine path is a symlink): says so" "${ENGINE_PATH} is not a real directory, so the engine copy was not installed" "$OUT"
check_in "auto (engine path is a symlink): summary" "engine not installed; timer not installed; exit 1" "$OUT"
rm -f "$AUTOE"
# on fails: its code comes through, the copy and the timer still go in
auto_case
STAKE_LINE="3 0 0 0"; ON_RC=2
run fw_committee_auto
check_rc "auto (on failed): rc 2" 2 "$RC"
check "auto (on failed): the record" "Active on 2" "$(last_rec)"
check_in "auto (on failed): summary" "registry status Active; mode unchanged; engine installed; timer installed; exit 2" "$OUT"
ON_RC=0

# --- tick: reconcile and record, install nothing, refuse a tool mismatch --------------------
auto_case
STAKE_LINE="3 0 0 0"
run fw_committee_tick
check_rc "tick (Active): rc 0" 0 "$RC"
check "tick (Active): on once, off never" "1 0" "$ON_CALLS $OFF_CALLS"
check "tick (Active): the record" "Active on 0" "$(last_rec)"
check "tick (Active): only the record written" "${AUTOD}/last 0644" "$(grep 'p2p-committee' "$WRITES" | grep -v '^layout')"
check "tick (Active): no runner, unit or engine copy" "no" "$(yn test -e "$AUTOR" -o -e "$AUTOU" -o -e "$AUTOT" -o -e "$AUTOE")"
check_lacks "tick (Active): no systemctl" "telcoin-p2p-committee" "$(cat "$SYSTEMCTL_LOG")"
check_in "tick (Active): summary" "P2P committee tick: registry status Active; mode on; exit 0" "$OUT"
auto_case
STAKE_LINE="5 0 0 0"
run fw_committee_tick
check_rc "tick (Exited): rc 0" 0 "$RC"
check "tick (Exited): off once with FW_AUTO_INFLIGHT, on never" "0 1 true" "$ON_CALLS $OFF_CALLS $OFF_INFLIGHT"
check "tick (Exited): the record" "Exited off 0" "$(last_rec)"
check_in "tick (Exited): summary" "P2P committee tick: registry status Exited; mode unchanged; exit 0" "$OUT"
# the installed tool is not the pin: a tick that wants on changes nothing
auto_case
STAKE_LINE="3 0 0 0"
TN_P2P_STUB_VERSION=0.0.9 run fw_committee_tick
check_rc "tick (tool mismatch, Active): rc 1" 1 "$RC"
check "tick (tool mismatch, Active): neither on nor off" "0 0" "$ON_CALLS $OFF_CALLS"
check "tick (tool mismatch, Active): the record" "Active tool-mismatch 1" "$(last_rec)"
check_in "tick (tool mismatch, Active): names both versions and the fix" "The installed tn-p2p-allow-sync reports \"tn-p2p-allow-sync 0.0.9\", not the pin ${TN_P2P_ALLOW_VERSION#v} of this engine copy, so this tick changed nothing; run: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee auto" "$OUT"
check_in "tick (tool mismatch, Active): summary" "P2P committee tick: registry status Active; mode unchanged; exit 1" "$OUT"
check "tick (tool mismatch, Active): nothing installed" "" "$(cat "$INSTALLS")"
# the same mismatch when off is wanted: off runs (it removes the tool anyway)
auto_case
STAKE_LINE="5 0 0 0"
TN_P2P_STUB_VERSION=0.0.9 run fw_committee_tick
check_rc "tick (tool mismatch, Exited): rc 0" 0 "$RC"
check "tick (tool mismatch, Exited): off once" "0 1" "$ON_CALLS $OFF_CALLS"
# no tool installed: on installs it as before
auto_case
STAKE_LINE="3 0 0 0"
rm -f "$TN_P2P_ALLOW_BIN"
TN_P2P_STUB_VERSION=0.0.9 run fw_committee_tick
check_rc "tick (no tool, Active): rc 0" 0 "$RC"
check "tick (no tool, Active): on once" "1 0" "$ON_CALLS $OFF_CALLS"
check "tick (no tool, Active): the record" "Active on 0" "$(last_rec)"
# auto with the same mismatch runs on: the operator's checkout is the truth. The
# counted on installs nothing, so the tool is still not the pin after it: said,
# exit 1; an on that ends with 3 keeps its 3
auto_case
STAKE_LINE="3 0 0 0"
TN_P2P_STUB_VERSION=0.0.9 run fw_committee_auto
check_rc "auto (tool mismatch, Active): rc 1" 1 "$RC"
check "auto (tool mismatch, Active): on once" "1 0" "$ON_CALLS $OFF_CALLS"
check_in "auto (tool mismatch, Active): names both versions and the rerun" "The installed tn-p2p-allow-sync reports \"tn-p2p-allow-sync 0.0.9\", not the pin ${TN_P2P_ALLOW_VERSION#v}, so the timer's runs will not turn P2P committee mode on or resync it until the tool is the pinned version; run: sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee auto" "$OUT"
check_in "auto (tool mismatch, Active): summary" "registry status Active; mode on; engine installed; timer installed; exit 1" "$OUT"
auto_case
STAKE_LINE="3 0 0 0"; ON_RC=3
TN_P2P_STUB_VERSION=0.0.9 run fw_committee_auto
check_rc "auto (tool mismatch, on partial): rc 3 stays" 3 "$RC"
check_in "auto (tool mismatch, on partial): names the tool" "The installed tn-p2p-allow-sync reports \"tn-p2p-allow-sync 0.0.9\", not the pin" "$OUT"
ON_RC=0
# the runner's --check fails, so the timer is not installed: 1 for that, and
# the tool is still named
auto_case
STAKE_LINE="3 0 0 0"; CHECK_OK=false
TN_P2P_STUB_VERSION=0.0.9 run fw_committee_auto
CHECK_OK=true
check_rc "auto (tool mismatch, the timer not installed): rc 1" 1 "$RC"
check_in "auto (tool mismatch, the timer not installed): names the tool" "The installed tn-p2p-allow-sync reports \"tn-p2p-allow-sync 0.0.9\", not the pin" "$OUT"
check_in "auto (tool mismatch, the timer not installed): summary" "timer not installed; exit 1" "$OUT"
# tick refused before any read: no VALIDATOR_ADDRESS
auto_fixture
ON_CALLS=0; OFF_CALLS=0
run fw_committee_tick
check_rc "tick (no VALIDATOR_ADDRESS): rc 1" 1 "$RC"
check_in "tick (no VALIDATOR_ADDRESS): names the verb" "so --p2p-committee tick has nothing to follow" "$OUT"
check_lacks "tick (no VALIDATOR_ADDRESS): no summary" "P2P committee tick:" "$OUT"

# --- the engine copy, the runner and the units: what they hold; a second run rewrites nothing --
auto_case
STAKE_LINE="3 0 0 0"
rm -f "$REFRESH"
run fw_committee_auto
check_rc "engine: auto rc 0" 0 "$RC"
check "engine: firewall-setup.sh byte-identical to the checkout, executable" "yes" "$(yn test -x "$AUTOE/firewall-setup.sh")$(cmp -s "$SCRIPT_DIR/firewall-setup.sh" "$AUTOE/firewall-setup.sh" || echo " differs")"
check "engine: lib/common.sh byte-identical to the checkout, not executable" "yes" "$(yn test -f "$AUTOE/lib/common.sh" -a ! -x "$AUTOE/lib/common.sh")$(cmp -s "$SCRIPT_DIR/lib/common.sh" "$AUTOE/lib/common.sh" || echo " differs")"
check "engine: every lib/*.sh, lib/*.env and lib/release-keys/*.asc of the checkout" "$(cd "$SCRIPT_DIR" && ls lib/*.sh lib/*.env lib/release-keys/*.asc | sort)" "$(cd "$AUTOE" && find lib -type f | sort)"
check "engine: no key checksum, README or other file copied" "no" "$(yn test -e "$AUTOE/lib/release-keys/README" -o -e "$AUTOE/lib/release-keys/MavenRain.asc.sha256")"
check "engine: no temp tree left beside it" "" "$(ls -d "$AUTOE".* "${AUTOE%/*}"/.tn-p2p-committee-engine.* 2>/dev/null)"
check_in "engine: said" "Engine copy installed: ${ENGINE_PATH}" "$OUT"
check "runner: bash -n" 0 "$(bash -n "$AUTOR" 2>/dev/null; echo $?)"
check_has "runner: the engine copy, not the checkout" "dir='${ENGINE_PATH}'" "$(cat "$AUTOR")"
check_has "runner: runs tick from it" 'exec /bin/bash "$dir/firewall-setup.sh" --p2p-committee tick' "$(cat "$AUTOR")"
check_has "runner: --check runs the rule alone" 'if [ "${1:-}" = --check ]; then' "$(cat "$AUTOR")"
check_in "runner: the write-bit test" '*[2367]?|*[2367])' "$(cat "$AUTOR")"
check_in "runner: the find over every entry" 'find "$dir" -mindepth 1 \( -type l -o ! -uid 0 -o -perm /022 \)' "$(cat "$AUTOR")"
check_lacks "runner: no checkout path" "$SCRIPT_DIR" "$(cat "$AUTOR")"
check_lacks "runner: no chown" "chown" "$(cat "$AUTOR")"
check_has "service: ExecStart" "ExecStart=/usr/local/libexec/telcoin/tn-p2p-committee-auto" "$(cat "$AUTOU")"
check_has "service: Type" "Type=oneshot" "$(cat "$AUTOU")"
check_lacks "service: no [Install]" "[Install]" "$(cat "$AUTOU")"
check_has "timer: OnBootSec" "OnBootSec=5min" "$(cat "$AUTOT")"
check_has "timer: OnUnitActiveSec" "OnUnitActiveSec=30min" "$(cat "$AUTOT")"
check_has "timer: Unit" "Unit=telcoin-p2p-committee.service" "$(cat "$AUTOT")"
check_has "timer: WantedBy" "WantedBy=timers.target" "$(cat "$AUTOT")"
check_lacks "auto units: no fixture prefix" "$R" "$(cat "$AUTOU" "$AUTOT" "$AUTOR")"
check "engine: first install, the host baseline made again once" "1" "$(refreshes)"
# the real runner's --check on this box (not root, no engine copy at the real
# path): one stderr line, exit 1, and nothing is run (the rule's own branches
# run on the VM, as root: tools/tests/vm.d/P0-p2p-allow.sh step 9)
RC=0; ERR="$(bash "$AUTOR" --check 2>&1 >/dev/null)" || RC=$?
check_rc "runner --check (this box): rc 1" 1 "$RC"
check "runner --check (this box): one stderr line" "1" "$(printf '%s\n' "$ERR" | wc -l | tr -d ' ')"
check_in "runner --check (this box): says what was not run and the fix" ", so --p2p-committee tick was not run; run firewall-setup.sh --p2p-committee auto from the scripts checkout" "$ERR"
OUT="$(bash "$AUTOR" 2>&1)"; RC=$?
check_rc "runner (no argument, this box): refuses before the exec" 1 "$RC"
check_lacks "runner (no argument, this box): tick not run" "P2P committee tick" "$OUT"
# a second run: the copy is unchanged, only the record is written
: > "$WRITES"; : > "$SYSTEMCTL_LOG"
rm -f "$REFRESH"
run fw_committee_auto
check_rc "auto again: rc 0" 0 "$RC"
check "auto again: only the record written" "${AUTOD}/last 0644" "$(grep -v '^layout' "$WRITES")"
check "auto again: no daemon-reload, the timer enabled again" "enable --now telcoin-p2p-committee.timer" "$(grep -v '^is-' "$SYSTEMCTL_LOG")"
check_in "auto again: the copy unchanged" "The engine copy ${ENGINE_PATH} is unchanged." "$OUT"
check_in "auto again: summary" "registry status Active; mode unchanged; engine unchanged; timer installed; exit 0" "$OUT"
check "auto again: no refresh" "0" "$(refreshes)"
# status: the copy matches, then a copy that differs names the auto run; the next auto refreshes it
run fw_committee_report
check_in "report (copy matches)" "Engine: ${ENGINE_PATH} matches this checkout" "$OUT"
printf '# stale\n' >> "$AUTOE/lib/fallback.sh"
run fw_committee_report
check_in "report (copy differs): names the auto run" "Engine: the copy ${ENGINE_PATH} differs from this checkout: run sudo bash ${SCRIPT_DIR}/firewall-setup.sh --p2p-committee auto" "$OUT"
rm -f "$REFRESH"
run fw_committee_auto
check_rc "auto (copy differs): rc 0" 0 "$RC"
check_in "auto (copy differs): the copy replaced" "Engine copy installed: ${ENGINE_PATH}" "$OUT"
check "auto (copy differs): lib/fallback.sh fresh again" "yes" "$(cmp -s "$SCRIPT_DIR/lib/fallback.sh" "$AUTOE/lib/fallback.sh" && echo yes)"
check "auto (copy differs): the old tree gone" "" "$(ls -d "${AUTOE%/*}"/.tn-p2p-committee-engine.* 2>/dev/null)"
check "auto (copy differs): the host baseline made again once" "1" "$(refreshes)"
run fw_committee_report
check_in "report (copy refreshed)" "Engine: ${ENGINE_PATH} matches this checkout" "$OUT"
# the copy matches and only the runner's text differs: auto writes the runner
# again and the host baseline is made again
printf '# stale\n' >> "$AUTOR"
: > "$WRITES"; rm -f "$REFRESH"
run fw_committee_auto
check_rc "auto (runner differs): rc 0" 0 "$RC"
check_in "auto (runner differs): the copy unchanged" "The engine copy ${ENGINE_PATH} is unchanged." "$OUT"
check_has "auto (runner differs): the runner written" "${AUTOR} 0755" "$(cat "$WRITES")"
check "auto (runner differs): the host baseline made again once" "1" "$(refreshes)"
eval "$(sed -n '/^fw_baseline_refresh() {$/,/^}$/p' "$T/fw/firewall-setup.sh")"
# an extra file in the copy counts as a difference too
: > "$AUTOE/lib/extra.sh"
run fw_committee_report
check_in "report (extra file in the copy): differs" "differs from this checkout" "$OUT"

# --- the runner's rule, run for real: the walk up to / and the scan of the copy --------------
# The runner under test is fw_auto_runner_text with its dir= line pointed at a
# copy under $S, every other line as written. It runs under env -i, so lib.sh's
# exported stat shim stays out, with $S/bin first on PATH: a stat and a find
# there answer each path's owner and mode from $S/table (tab-separated
# "PATH UID MODE" lines; a path not listed is uid 0, mode 755; the uid "fail"
# makes stat fail on that path). So the rule's branches run as any user, as
# root in bash:3.2 and on macOS. $S is a physical path: the walk refuses a
# symlinked parent, and on macOS /var and /tmp are symlinks. Each case starts
# from the all-root state, which passes, and changes one thing. The find
# stand-in is not a parser. It takes the runner's one call and tests -type l,
# ! -uid 0 and -perm /MASK on every entry, so a dropped test stops matching; a
# dropped -o or dropped parentheses shows only in the text pin above ("runner:
# the find over every entry"). The real stat and find on a root-owned copy are
# the VM suite's (tools/tests/vm.d/P0-p2p-allow.sh step 9).
S="$(cd "$T" && pwd -P)/rule"
SCOPY="$S/engine"
mkdir -p "$S/bin"
# stat -c '%u %a' -- PATH, the runner's one call: the table's answer; a missing
# path fails as stat does; any other call exits 2.
{
    printf '#!/bin/sh\ntable=%s\n' "'$S/table'"
    cat <<'STUB'
[ "$#" -eq 4 ] && [ "$1" = -c ] && [ "$2" = '%u %a' ] && [ "$3" = -- ] || exit 2
[ -e "$4" ] || [ -L "$4" ] || exit 1
tab="$(printf '\t')"
while IFS="$tab" read -r p u m; do
    if [ "$p" = "$4" ]; then [ "$u" != fail ] || exit 1; echo "$u $m"; exit 0; fi
done < "$table"
echo "0 755"
STUB
} > "$S/bin/stat"
# find ROOT -mindepth 1 \( -type l -o ! -uid N -o -perm /MASK \) -print, its
# tokens in any order: each entry the real find lists that a present test
# matches (-type l a symlink, ! -uid N another uid in the table, -perm /MASK a
# table mode with a MASK bit); ROOT itself only without -mindepth 1. Any other
# token exits 2.
{
    printf '#!/bin/sh\ntable=%s\nreal=%s\n' "'$S/table'" "'$(PATH=/usr/bin:/bin type -P find)'"
    cat <<'STUB'
root="$1"
shift
min="" link="" uid="" mask=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -mindepth) [ "${2-}" = 1 ] || exit 2; min=1; shift ;;
        -type) [ "${2-}" = l ] || exit 2; link=1; shift ;;
        '!') [ "${2-}" = -uid ] && [ -n "${3-}" ] || exit 2; uid="$3"; shift 2 ;;
        -perm) case "${2-}" in /[0-7]*) mask="${2#/}" ;; *) exit 2 ;; esac; shift ;;
        '(' | ')' | -o | -print) ;;
        *) exit 2 ;;
    esac
    shift
done
tab="$(printf '\t')"
"$real" "$root" -print | while IFS= read -r e; do
    if [ -n "$min" ] && [ "$e" = "$root" ]; then continue; fi
    u=0 m=755
    while IFS="$tab" read -r p pu pm; do
        if [ "$p" = "$e" ]; then u="$pu" m="$pm"; fi
    done < "$table"
    if { [ -n "$link" ] && [ -L "$e" ]; } || { [ -n "$uid" ] && [ "$u" != "$uid" ]; } \
        || { [ -n "$mask" ] && [ $((0$m & 0$mask)) -ne 0 ]; }; then
        printf '%s\n' "$e"
    fi
done
STUB
} > "$S/bin/find"
chmod 0755 "$S/bin/stat" "$S/bin/find"
# rule_point DIR -- stdin with its dir='...' line set to dir='DIR'; RULE_N counts the lines set.
rule_point() {
    local line
    RULE_N=0
    while IFS= read -r line; do
        case "$line" in
            "dir='"*) printf "dir='%s'\n" "$1"; RULE_N=$((RULE_N + 1)) ;;
            *) printf '%s\n' "$line" ;;
        esac
    done
}
# rule_reset -- the all-root state: an empty table, and a copy that holds two
# files under lib/ and a firewall-setup.sh that writes its arguments to $S/ran.
rule_reset() {
    rm -rf "$SCOPY" "$S/moved" "$S/ran"
    mkdir -p "$SCOPY/lib/release-keys"
    printf '%s\n' "printf '%s\\n' \"\$*\" > '$S/ran'" > "$SCOPY/firewall-setup.sh"
    : > "$SCOPY/lib/common.sh"
    : > "$SCOPY/lib/release-keys/x.asc"
    : > "$S/table"
}
# rule_entry PATH UID MODE -- what the stat and find stand-ins say of PATH.
rule_entry() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$S/table"; }
# rule_run [ARG] -- the runner on the copy: RC, ERR (its stderr) and RAN (the
# arguments the copy's firewall-setup.sh ran with, or "none").
rule_run() {
    rm -f "$S/ran"
    RC=0
    ERR="$(env -i PATH="$S/bin:/usr/bin:/bin" "$BASH" "$S/runner" "$@" 2>&1 >/dev/null)" || RC=$?
    RAN="$(cat "$S/ran" 2>/dev/null || echo none)"
}
# rule_refuses CASE PATH REASON -- --check refuses: rc 1, one stderr line, the
# copy not run, and the line says PATH REASON.
rule_refuses() {
    rule_run --check
    check "runner rule ($1): rc 1, one stderr line, the copy not run" "1 1 none" "$RC $(printf '%s\n' "$ERR" | wc -l | tr -d ' ') $RAN"
    check_in "runner rule ($1): names the path and the reason" "tn-p2p-committee-auto: $2 $3, so" "$ERR"
    rule_run
    check "runner rule ($1), no argument: rc 1, the copy not run" "1 none" "$RC $RAN"
}
fw_auto_runner_text > "$S/runner.real"
rule_point "$SCOPY" < "$S/runner.real" > "$S/runner"
check "runner rule: one dir= line pointed at the copy" "1" "$RULE_N"
rule_point "$FW_AUTO_ENGINE_PATH" < "$S/runner" > "$S/runner.back"
check "runner rule: every other line as fw_auto_runner_text writes it" "same" "$(cmp -s "$S/runner.real" "$S/runner.back" && echo same)"
rule_reset
rule_run --check
check "runner rule (all root): --check rc 0, no stderr, the copy not run" "0||none" "$RC|$ERR|$RAN"
if [[ -x /bin/bash ]]; then
    rule_run
    check "runner rule (all root): no argument runs the copy's --p2p-committee tick" "0||--p2p-committee tick" "$RC|$ERR|$RAN"
else
    skip "runner rule (all root): no argument runs the copy's --p2p-committee tick" "no /bin/bash, which the runner's exec names"
fi
rule_reset; rule_entry "$S" 0 775
rule_refuses "a parent mode 775" "$S" "is group- or world-writable"
check_in "runner rule: says what was not run and the fix" ", so --p2p-committee tick was not run; run firewall-setup.sh --p2p-committee auto from the scripts checkout" "$ERR"
rule_reset; rule_entry / 0 757
rule_refuses "/ mode 757" / "is group- or world-writable"
rule_reset; rule_entry "${S%/*}" 1000 755
rule_refuses "a parent owned by uid 1000" "${S%/*}" "is not root-owned"
rule_reset; rule_entry "$SCOPY" 1000 755
rule_refuses "the copy owned by uid 1000" "$SCOPY" "is not root-owned"
rule_reset; mv "$SCOPY" "$S/moved"; ln -s moved "$SCOPY"
rule_refuses "the copy a symlink to a directory" "$SCOPY" "is not a real directory"
rule_reset; rm -rf "$SCOPY"
rule_refuses "the copy missing" "$SCOPY" "is not a real directory"
rule_reset; rule_entry "$SCOPY/lib/common.sh" 0 664
rule_refuses "a file mode 664" "$SCOPY/lib/common.sh" "is a symlink, not root-owned, or group- or world-writable"
rule_reset; rule_entry "$SCOPY/lib/common.sh" 0 646
rule_refuses "a file mode 646" "$SCOPY/lib/common.sh" "is a symlink, not root-owned, or group- or world-writable"
rule_reset; ln -s common.sh "$SCOPY/lib/link.sh"
rule_refuses "a symlink in the copy" "$SCOPY/lib/link.sh" "is a symlink, not root-owned, or group- or world-writable"
rule_reset; rule_entry "$SCOPY/lib" 1000 755
rule_refuses "a directory in the copy owned by uid 1000" "$SCOPY/lib" "is a symlink, not root-owned, or group- or world-writable"
rule_reset; rule_entry "$SCOPY/firewall-setup.sh" 0 775
rule_refuses "the copy's firewall-setup.sh mode 775" "$SCOPY/firewall-setup.sh" "is a symlink, not root-owned, or group- or world-writable"
rule_reset; rule_entry "$S" fail -
check "stat stand-in: a fail entry makes stat fail" "1" "$(env -i PATH="$S/bin:/usr/bin:/bin" stat -c '%u %a' -- "$S" >/dev/null 2>&1; echo $?)"
rule_refuses "stat fails on a parent" "$S" "is not root-owned"
rule_reset; rule_entry "$S" 0 2775
rule_refuses "a parent mode 2775" "$S" "is group- or world-writable"
rule_reset; rule_entry "$SCOPY/lib/release-keys/x.asc" 1000 644
rule_refuses "a file two levels down owned by uid 1000" "$SCOPY/lib/release-keys/x.asc" "is a symlink, not root-owned, or group- or world-writable"
rule_reset
rule_run --check
check "runner rule (all root again): --check rc 0, no stderr" "0|" "$RC|$ERR"

# --- the engine copy's installer: its root test and its source files, run for real ----------
# The tn_root_dir_ok stub above logs each directory it is asked about to
# $T/rootdir.calls, and fails only while ROOT_OK is false; a row sets ROOT_OK
# for one call and unsets it after. The installer must test the libexec
# directory (the parent of the engine copy) and stop when that test fails. The
# source rows set SCRIPT_DIR to a checkout under $T for one call each, never
# under $T/fw/lib: that is a symlink into the repository.
INST_CALLS="$T/rootdir.calls"
INST_SAVED="$SCRIPT_DIR"
INST_CO="$T/inst/checkout"
# inst_left -- the engine copy and any temporary tree beside it ("" when none).
inst_left() { ls -d "$AUTOE" "$AUTOE".* "${AUTOE%/*}"/.tn-p2p-committee-engine.* 2>/dev/null; }
# inst_install DIR -- fw_auto_engine_install with no engine copy yet, an empty
# root-test log, and SCRIPT_DIR set to DIR for the call (run's RC and OUT).
inst_install() {
    rm -rf "$AUTOE"
    : > "$INST_CALLS"
    : > "$T/put.calls"
    SCRIPT_DIR="$1"
    run fw_auto_engine_install
    SCRIPT_DIR="$INST_SAVED"
}
inst_install "$INST_SAVED"
check_rc "installer: rc 0" 0 "$RC"
check "installer: one root test, of the libexec directory" "${AUTOE%/*}" "$(cat "$INST_CALLS")"
check "installer: the engine copy installed" "yes" "$(yn test -f "$AUTOE/firewall-setup.sh")"
ROOT_OK=false
inst_install "$INST_SAVED"
unset ROOT_OK
check_rc "installer (root test fails): rc 2" 2 "$RC"
check "installer (root test fails): one root test, of the libexec directory" "${AUTOE%/*}" "$(cat "$INST_CALLS")"
check_in "installer (root test fails): says why" "${ENGINE_PATH%/*} is not a root-owned directory with no group or world write bit, up to /, so the engine copy was not installed." "$OUT"
check "installer (root test fails): no engine copy, no temp tree" "" "$(inst_left)"
# auto with the root test failing: the reconcile runs, but no copy, runner or
# unit goes in, and the run ends 1 (auto turns the installer's 2 into 1)
auto_case
STAKE_LINE="3 0 0 0"
ROOT_OK=false
run fw_committee_auto
unset ROOT_OK
check_rc "auto (root test fails): rc 1" 1 "$RC"
check_in "auto (root test fails): says why" "${ENGINE_PATH%/*} is not a root-owned directory with no group or world write bit, up to /, so the engine copy was not installed." "$OUT"
check_in "auto (root test fails): summary" "engine not installed; timer not installed; exit 1" "$OUT"
check "auto (root test fails): no engine copy, temp tree, runner or unit" "" "$(inst_left; ls -d "$AUTOR" "$AUTOU" "$AUTOT" 2>/dev/null)"
# a source file that is a symlink (to a file of the same checkout) is refused
# before anything is copied; the same file as a regular file goes in. The put
# stub logs each source it copies from here on.
fw_auto_engine_put() { printf '%s\n' "$1" >> "$T/put.calls"; install -m "$3" "$1" "$2"; }
mkdir -p "$INST_CO/lib"
printf '#!/bin/bash\n' > "$INST_CO/firewall-setup.sh"
printf '# a library\n' > "$INST_CO/lib/common.sh"
ln -s common.sh "$INST_CO/lib/link.sh"
inst_install "$INST_CO"
check_rc "installer (a symlinked source): rc 2" 2 "$RC"
check_in "installer (a symlinked source): names it" "${INST_CO}/lib/link.sh is not a regular file, so the engine copy was not installed." "$OUT"
check "installer (a symlinked source): no engine copy, no temp tree" "" "$(inst_left)"
check "installer (a symlinked source): nothing copied" "" "$(cat "$T/put.calls")"
rm -f "$INST_CO/lib/link.sh"
cp "$INST_CO/lib/common.sh" "$INST_CO/lib/link.sh"
inst_install "$INST_CO"
check_rc "installer (the same file, not a symlink): rc 0" 0 "$RC"
check "installer (the same file, not a symlink): the put stub logged its three copies" "3" "$(wc -l < "$T/put.calls" | tr -d ' ')"
check "installer (the same file, not a symlink): the copy holds that checkout's files" "./firewall-setup.sh
./lib/common.sh
./lib/link.sh" "$(cd "$AUTOE" && find . -type f | sort)"
# a source that is a directory (fw_auto_engine_files lists what exists): the same refusal
rm -f "$INST_CO/lib/link.sh"
mkdir "$INST_CO/lib/dir.sh"
inst_install "$INST_CO"
check_rc "installer (a directory as a source): rc 2" 2 "$RC"
check_in "installer (a directory as a source): names it" "${INST_CO}/lib/dir.sh is not a regular file, so the engine copy was not installed." "$OUT"
check "installer (a directory as a source): no engine copy, no temp tree" "" "$(inst_left)"
check "installer rows: SCRIPT_DIR is the fixture's checkout again" "$INST_SAVED" "$SCRIPT_DIR"

finish

