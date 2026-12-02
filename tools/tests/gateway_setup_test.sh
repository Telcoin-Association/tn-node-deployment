#!/usr/bin/env bash
# =============================================================================
# tools/tests/gateway_setup_test.sh -- lib/gateway.sh and setup-gateway.sh, the
# worker gateway's installer:
#
#   library   the argument line and the unit text, literally, for same-host +
#             caddy, same-host + none and standalone + caddy; every refusal of
#             --enable leaves the tree byte-identical and runs neither systemctl
#             nor docker run; the image trust rule (tags, the devnet allow-list,
#             the testnet/mainnet pins and the telcoin-network release recorded
#             beside each, a pin that cannot be used, an image whose --help
#             lacks a flag); a second enable with the same inputs writes and
#             restarts nothing but still runs the Caddy phase; a failed first
#             enable leaves nothing, a failed change over an installation puts
#             the unit and meta back byte for byte, a failed put-back is rc 2;
#             refresh, also to a new pin; the mainnet query URL's chain (asked
#             on mainnet only and never with --no-redirect-queries; another
#             chain or no answer is refused, the script's exit and done line
#             included, and is a warning, said once a run, in a copy with
#             TN_MAINNET_ENABLED at 0); remove; status, also without root; the
#             node's unit never reaches systemctl; no query endpoint
#             (--no-redirect-queries): the line without --redirect-queries, the
#             flag and a URL together refused, enable, idempotence, status (also
#             without root), refresh restating the warning, a switch to and from
#             a redirect, a gateway.meta without REDIRECT_QUERIES;
#   script    --help, no action, two actions, an unknown argument, a missing
#             value, a flag outside its action (one done line each with --json);
#             the done line's field names and JSON types; exit 1, 2, 3 and 143;
#             consent with --yes and without a terminal; --network on a node host
#             and on a host without a node; --no-redirect-queries: the warning
#             (--json and plain), redirect_queries null, its refusals, an older
#             library without gw_routing_text.
#
#   bash tools/tests/run.sh tools/tests/gateway_setup_test.sh
#   docker run --rm --network none -v "$PWD:/w:ro" -w /w bash:3.2 bash tools/tests/run.sh tools/tests/gateway_setup_test.sh
#
# docker, systemctl, curl and sleep are PATH stubs that log to $T and keep the
# unit's state in $T/sd/<tree>; install-caddy.sh is a stand-in that writes a
# tn-gateway block and answers one done event on fd 3. The root primitives
# (tn_write_root_file, _tn_root_layout_dir, tn_backup_file, tn_restore_backup),
# the update lock and the host baseline are stand-ins, the same in this shell and
# in the setup-gateway.sh copy (its lib/common.sh sources the real one, then
# them). An `id` stand-in answers SGT_UID (default 0) for the script.
# Maintainer tooling (not updater-tracked). bash 3.2 safe.
# =============================================================================
set -u
umask 022
# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
T="$TN_TEST_TMP"
NODE="$T/node"   # a devnet node host (launch file with --healthcheck)
SA="$T/sa"       # a host without a node
export TN_ROOT_PREFIX="$NODE"
export TN_UPDATE_LOCK_FILE="$T/update.lock"
export TN_EXIT_TRAP_OWNED=1
export GW_HEALTH_WAIT=1
export GWT_DIR="$T"
mkdir -p "$T/bin" "$T/sgbin" "$T/sd" "$T/backups" "$T/sg/lib" \
    "$NODE/etc/telcoin" "$NODE/etc/systemd/system" "$NODE/usr/local/libexec/telcoin" \
    "$SA/etc/systemd/system"

# --- stubs ----------------------------------------------------------------------
cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GWT_DIR/docker.log"
d="$GWT_DIR/sd/${TN_ROOT_PREFIX##*/}"
last=""
for a in "$@"; do last="$a"; done
case "${1:-}" in
    info) [ -f "$GWT_DIR/docker-down" ] && exit 1; exit 0 ;;
    image) grep -qxF -- "$last" "$GWT_DIR/held" 2>/dev/null && printf '%s\n' "$last"; exit 0 ;;
    pull) printf '%s\n' "$2" >> "$GWT_DIR/held"; exit 0 ;;
    run)
        lacks="$(cat "$GWT_DIR/help-lacks" 2>/dev/null)"
        printf 'Usage: worker-gateway [OPTIONS]\n'
        for f in --listen-addr --probe-addr --metrics --upstream-rpc-url --upstream-readiness-url \
                 --worker-id --redirect-queries --rate-limit-submissions --trusted-proxies; do
            [ "$f" = "$lacks" ] && continue
            printf '      %s <VALUE>\n' "$f"
        done
        exit 0 ;;
    container) [ -f "$d/active" ]; exit $? ;;
    *) exit 0 ;;
esac
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GWT_DIR/systemctl.log"
printf '%s\n' "$*" >> "$GWT_DIR/systemctl.all"
d="$GWT_DIR/sd/${TN_ROOT_PREFIX##*/}"
mkdir -p "$d"
case "${1:-}" in
    is-enabled) [ -f "$d/enabled" ]; exit $? ;;
    is-active) [ -f "$d/active" ]; exit $? ;;
    enable) : > "$d/enabled"; exit 0 ;;
    disable) rm -f "$d/enabled"; [ "${2:-}" = --now ] && rm -f "$d/active"; exit 0 ;;
    restart|start)
        [ -f "$GWT_DIR/selfkill" ] && kill -TERM "$PPID"
        : > "$d/active"; exit 0 ;;
    stop) rm -f "$d/active"; exit 0 ;;
    *) exit 0 ;;
esac
STUB
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
u=""
for a in "$@"; do u="$a"; done
printf '%s\n' "$u" >> "$GWT_DIR/curl.log"
printf '%s\n' "$*" >> "$GWT_DIR/curl.args"
# The query URL's eth_chainId (lib/gateway.sh _gw_redirect_chain_check): the id
# in query-chain-id, or no answer (exit 7) without it.
if [[ "$*" == *eth_chainId* && "$u" == https://rpc.example.org/ ]]; then
    [ -f "$GWT_DIR/query-chain-id" ] || exit 7
    printf '{"jsonrpc":"2.0","id":1,"result":"%s"}\n200' "$(cat "$GWT_DIR/query-chain-id")"
    exit 0
fi
# The upstream's eth_chainId (lib/gateway.sh _gw_chain_ask): the id in chain-id.
case "$u" in
    http://*:*/)
        if [ -f "$GWT_DIR/chain-id" ]; then
            printf '{"jsonrpc":"2.0","id":1,"result":"%s"}\n' "$(cat "$GWT_DIR/chain-id")"
            exit 0
        fi ;;
esac
[ -f "$GWT_DIR/sd/${TN_ROOT_PREFIX##*/}/active" ] || exit 7
[ -f "$GWT_DIR/health-fails" ] && exit 22
case "$u" in */ready|*/ready/any) [ -f "$GWT_DIR/not-ready" ] && exit 22 ;; esac
exit 0
STUB
# timeout: logs its arguments; help-hangs makes it end as a timeout would (124).
cat > "$T/bin/timeout" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GWT_DIR/timeout.log"
[ -f "$GWT_DIR/help-hangs" ] && exit 124
shift
exec "$@"
STUB
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
printf '#!/bin/sh\nif [ "${1:-}" = -u ]; then echo "${SGT_UID:-0}"; exit 0; fi\nexec /usr/bin/id "$@"\n' > "$T/sgbin/id"
# install-caddy.sh stand-in: the gateway phases only, one done event on fd 3.
cat > "$T/install-caddy.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GWT_DIR/caddy.log"
if [ -f "$GWT_DIR/caddy-fails" ]; then printf '{"event":"done","ok":false,"msg":"stand-in refusal"}\n' >&3; exit 1; fi
cf="${TN_ROOT_PREFIX}/etc/caddy/Caddyfile"
phase=""
prev=""
for a in "$@"; do [ "$prev" = --phase ] && phase="$a"; prev="$a"; done
mkdir -p "${cf%/*}"
case "$phase" in
    gateway-enable)
        want="$(printf '# >>> tn-gateway >>>\n# %s\n# <<< tn-gateway <<<' "$*")"
        if [ "$(cat "$cf" 2>/dev/null)" != "$want" ]; then printf '%s\n' "$want" > "$cf"; m="block written"; else m="block current"; fi ;;
    gateway-disable) : > "$cf"; m="block removed" ;;
    *) m="phase ${phase}" ;;
esac
echo "human text on stderr" >&2
printf '{"event":"done","ok":true,"msg":"%s"}\n' "$m" >&3
STUB
chmod 0755 "$T/bin/"* "$T/sgbin/id" "$T/install-caddy.sh"
export PATH="$T/bin:$PATH"

# Root primitives, lock and baseline: the same stand-ins here and in the script.
cat > "$T/standins.sh" <<'STUB'
# shellcheck shell=bash
tn_write_root_file() {
    local tmp
    printf '%s %s\n' "${1#"$TN_ROOT_PREFIX"}" "${2:-}" >> "$GWT_DIR/writes"
    tmp="$(mktemp "${1%/*}/.tn.XXXXXX")" || return 2
    if ! cat > "$tmp" || ! chmod "$2" "$tmp" || ! mv -f "$tmp" "$1"; then
        rm -f "$tmp"
        return 2
    fi
}
_tn_root_layout_dir() { mkdir -p "$1" && chmod "$3" "$1"; }
tn_root_dir_ok() { [[ -d "$1" && ! -L "$1" ]]; }
_tn_root_file_ok() { [[ ! -L "$1" ]]; }
tn_backup_file() {
    local b
    [[ -f "$1" && ! -L "$1" ]] || return 1
    b="$GWT_DIR/backups/${2:-${1##*/}}.$$.$RANDOM"
    cp -- "$1" "$b" || return 1
    printf '%s %s\n' "$b" "$(cksum < "$b" | cut -d' ' -f1)"
}
tn_restore_backup() {
    [[ ! -f "$GWT_DIR/restore-fails" ]] || return 1
    cp -- "$1" "$3" && chmod "$4" "$3"
}
addon_meta_lock() { printf 'lock\n' >> "$GWT_DIR/lock.log"; TN_UPDATE_LOCK_KIND=test; return 0; }
tn_release_update_lock() {
    if [[ -n "${TN_UPDATE_LOCK_KIND:-}" ]]; then printf 'release\n' >> "$GWT_DIR/lock.log"; fi
    TN_UPDATE_LOCK_KIND=""
    return 0
}
tn_host_baseline_refresh() { printf 'baseline\n' >> "$GWT_DIR/baseline.log"; return 0; }
_gw_is_root() { [[ "${SGT_UID:-0}" == 0 ]]; }
STUB

# --- the fixture node (devnet, --http.port 8544, --healthcheck 127.0.0.1:43180) ----
NMETA="$NODE/etc/telcoin/.node-meta"
START="$NODE/usr/local/libexec/telcoin/tn-start"
FLAGS_STD="--http --http.addr 0.0.0.0 --http.port 8544 --healthcheck 127.0.0.1:43180"
node_meta() {
    printf 'NETWORK=%s\nOWNERSHIP_LAYOUT=2\nINSTALL_METHOD=binary\nDATA_DIR=/var/lib/telcoin\n' "$1" > "$NMETA"
    chmod 0600 "$NMETA"
}
start_script() {
    printf '#!/bin/bash\nset -euo pipefail\nexec /opt/telcoin/telcoin-network node --datadir /var/lib/telcoin %s\n' "$1" > "$START"
    chmod 0755 "$START"
}
node_meta devnet
start_script "$FLAGS_STD"
printf '[Service]\nExecStart=/usr/local/libexec/telcoin/tn-start\n' > "$NODE/etc/systemd/system/telcoin.service"

eval "$(tn_test_source_common)"
if ! declare -F gw_enable >/dev/null 2>&1; then
    echo "lib/gateway.sh was not sourced by lib/common.sh" >&2
    exit 1
fi
# shellcheck source=/dev/null
. "$T/standins.sh"

# --- helpers --------------------------------------------------------------------
IMG="us-docker.pkg.dev/telcoin-network/tn-public/worker-gateway@sha256:$(printf '%064d' 0 | tr 0 a)"
IMG2="us-docker.pkg.dev/telcoin-network/tn-public/worker-gateway@sha256:$(printf '%064d' 0 | tr 0 b)"
OTHER="us-docker.pkg.dev/telcoin-network/tn-public/adiri@sha256:$(printf '%064d' 0 | tr 0 a)"
# Testnet and mainnet pins: images in GW_RELEASE_IMAGE_REPO, each with the
# telcoin-network release it comes from. IMG and IMG2 stay devnet images.
PIMG="ghcr.io/telcoin-association/tn-worker-gateway@sha256:$(printf '%064d' 0 | tr 0 c)"
PIMG2="ghcr.io/telcoin-association/tn-worker-gateway@sha256:$(printf '%064d' 0 | tr 0 d)"
PREL_T="v0.18.0-adiri"
PREL_M="v1.0.0"
RQ="https://rpc.example.org/"
D="$T/bin/docker"
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_CADDY_SCRIPT="$T/install-caddy.sh"
has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}
exists() { if [[ -e "$1" || -L "$1" ]]; then echo yes; else echo no; fi; }
quiet() { printf '%s %s\n' "$1" "$2" >> "$T/say.log"; }
host() { export TN_ROOT_PREFIX="$1"; }
sd() { printf '%s\n' "$T/sd/${TN_ROOT_PREFIX##*/}"; }
# gin K=V... -- every GW_IN_* empty but IMAGE ($IMG) and REDIRECT ($RQ), then K=V
# (NO_REDIRECT=1 REDIRECT= for --no-redirect-queries).
# shellcheck disable=SC2034  # GW_IN_* are read by lib/gateway.sh
gin() {
    local kv
    GW_IN_MODE="" GW_IN_NETWORK="" GW_IN_IMAGE="$IMG" GW_IN_DOMAIN="" GW_IN_FRONT=""
    GW_IN_UPSTREAM="" GW_IN_RPC_PORT="" GW_IN_HEALTH_PORT="" GW_IN_REDIRECT="$RQ"
    GW_IN_LISTEN_PORT="" GW_IN_PROBE_PORT="" GW_IN_METRICS_PORT="" GW_IN_TRUSTED_PROXIES=""
    GW_IN_RATE_LIMIT_SUBMISSIONS="" GW_IN_NO_REDIRECT=""
    for kv in "$@"; do
        printf -v "GW_IN_${kv%%=*}" '%s' "${kv#*=}"
    done
}
logs_reset() {
    : > "$T/systemctl.log"
    : > "$T/docker.log"
    : > "$T/caddy.log"
    : > "$T/curl.log"
    : > "$T/lock.log"
}
# snap -- one checksum over the tree: every path, every file's bytes and modes.
snap() {
    (
        cd "$TN_ROOT_PREFIX" || exit 1
        find . | LC_ALL=C sort
        find . -type f -exec cksum {} + | LC_ALL=C sort
        find . -exec ls -ld {} + | awk '{ print $1, $NF }' | LC_ALL=C sort
    ) 2>&1 | cksum
}
fsum() { if [[ -f "$1" ]]; then cksum < "$1"; else echo absent; fi; }
mode_of() { ls -ld -- "$1" 2>/dev/null | cut -c1-10; }
# The systemctl calls that change something, and the docker run calls.
sys_changes() { grep -E '^(daemon-reload|enable|disable|start|stop|restart|reset-failed)( |$)' "$T/systemctl.log" | tr '\n' ';'; }
docker_runs() { grep -c '^run ' "$T/docker.log"; }
UNIT_P() { printf '%s\n' "$TN_ROOT_PREFIX/etc/systemd/system/telcoin-gateway.service"; }
META_P() { printf '%s\n' "$TN_ROOT_PREFIX/etc/telcoin/gateway/gateway.meta"; }
# want_unit MODE FRONT IMAGE ARGS -- the unit contract 3.3 describes.
want_unit() {
    printf '%s\n' \
        "# Written by setup-gateway.sh. Change it with setup-gateway.sh, not by hand." \
        "[Unit]" \
        "Description=Telcoin worker gateway ($1, front $2)" \
        "After=network-online.target docker.service" \
        "Wants=network-online.target" \
        "Requires=docker.service" \
        "" \
        "[Service]" \
        "Type=simple" \
        "ExecStartPre=-${D} rm -f telcoin-gateway" \
        "ExecStart=${D} run --rm --name telcoin-gateway --network=host --user 1101:1101 --read-only --cap-drop ALL --security-opt no-new-privileges --pull=never --stop-timeout 60 $3 $4" \
        "ExecStop=${D} stop -t 60 telcoin-gateway" \
        "Restart=on-failure" \
        "RestartSec=5" \
        "TimeoutStopSec=75" \
        "" \
        "[Install]" \
        "WantedBy=multi-user.target"
}
# refuse NAME NEEDLE K=V... -- gw_enable with these inputs: rc 1, GW_ERR names
# NEEDLE, the tree byte-identical, no systemctl call, no docker run.
refuse() {
    local name="$1" needle="$2" before rc=0
    shift 2
    gin "$@"
    before="$(snap)"
    logs_reset
    gw_enable quiet || rc=$?
    check_rc "refusal, ${name}: rc 1" 1 "$rc"
    check "refusal, ${name}: GW_ERR says why" yes "$(has "$GW_ERR" "$needle")"
    check "refusal, ${name}: the tree is byte-identical" "$before" "$(snap)"
    check "refusal, ${name}: no systemctl call" "" "$(cat "$T/systemctl.log")"
    check "refusal, ${name}: no docker run" 0 "$(docker_runs)"
}

ARGS_SH_CADDY="--listen-addr 127.0.0.1:8655 --probe-addr 127.0.0.1:8656 --metrics 127.0.0.1:9655 --upstream-rpc-url http://127.0.0.1:8544 --upstream-readiness-url http://127.0.0.1:43180/health/workers --worker-id 0 --redirect-queries ${RQ} --rate-limit-submissions 300 --trusted-proxies 127.0.0.1/32"
ARGS_SH_NONE="--listen-addr 0.0.0.0:8655 --probe-addr 127.0.0.1:8656 --metrics 127.0.0.1:9655 --upstream-rpc-url http://127.0.0.1:8544 --upstream-readiness-url http://127.0.0.1:43180/health/workers --worker-id 0 --redirect-queries ${RQ} --rate-limit-submissions 300"
ARGS_SA_CADDY="--listen-addr 127.0.0.1:8655 --probe-addr 127.0.0.1:8656 --metrics 127.0.0.1:9655 --upstream-rpc-url http://10.0.0.12:8545 --upstream-readiness-url http://10.0.0.12:43174/health/workers --worker-id 0 --redirect-queries ${RQ} --rate-limit-submissions 300 --trusted-proxies 127.0.0.1/32"
# ARGS_SH_CADDY as scripts-v2.2.0 rendered it: no --rate-limit-submissions.
ARGS_SH_CADDY_V220="${ARGS_SH_CADDY/ --rate-limit-submissions 300/}"
# --no-redirect-queries: no query endpoint, so no --redirect-queries at all.
ARGS_SH_CADDY_NOQ="--listen-addr 127.0.0.1:8655 --probe-addr 127.0.0.1:8656 --metrics 127.0.0.1:9655 --upstream-rpc-url http://127.0.0.1:8544 --upstream-readiness-url http://127.0.0.1:43180/health/workers --worker-id 0 --rate-limit-submissions 300 --trusted-proxies 127.0.0.1/32"
ARGS_SH_NONE_NOQ="--listen-addr 0.0.0.0:8655 --probe-addr 127.0.0.1:8656 --metrics 127.0.0.1:9655 --upstream-rpc-url http://127.0.0.1:8544 --upstream-readiness-url http://127.0.0.1:43180/health/workers --worker-id 0 --rate-limit-submissions 300"
# The warning a gateway with no query endpoint gets (gw_routing_text), on the node host.
NOQ_WARN="No query is redirected (--no-redirect-queries): the worker gateway forwards every request to the node's worker at http://127.0.0.1:8544, reads included. It still refuses tn_, debug_, trace_ and admin_ methods."

# =============================================================================
# library: the pins this scripts release ships
# =============================================================================
for sp_nw in testnet:TESTNET mainnet:MAINNET; do
    sp_net="${sp_nw%%:*}"
    sp_pin_var="GW_${sp_nw#*:}_IMAGE_PIN" sp_rel_var="GW_${sp_nw#*:}_PIN_RELEASE"
    sp_pin="${!sp_pin_var}" sp_rel="${!sp_rel_var}"
    check "shipped pins: the ${sp_net} pin and its release are set together or not at all" yes \
        "$([[ -z "$sp_pin" && -z "$sp_rel" || -n "$sp_pin" && -n "$sp_rel" ]] && echo yes || echo no)"
    if [[ -n "$sp_pin" || -n "$sp_rel" ]]; then
        rc=0; _gw_pin_ok "$sp_net" "$sp_pin" "$sp_rel" || rc=$?
        check_rc "shipped pins: the ${sp_net} pin and its release pass _gw_pin_ok" 0 "$rc" || printf '      %s\n' "$GW_ERR"
    fi
done
# The cases below start with no pin on either network and set the pins they need.
GW_TESTNET_IMAGE_PIN="" GW_TESTNET_PIN_RELEASE=""
GW_MAINNET_IMAGE_PIN="" GW_MAINNET_PIN_RELEASE=""

# =============================================================================
# library: the argument line and the unit text
# =============================================================================
host "$NODE"
gin MODE=same-host DOMAIN=gw.example.org
rc=0; gw_validate_inputs quiet || rc=$?
check_rc "library: same-host + caddy validates" 0 "$rc"
check "library: same-host + caddy renders the contract's argument line" "$ARGS_SH_CADDY" "$(gw_render_args)"
check "library: same-host + caddy renders the contract's unit" \
    "$(want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY")" "$(gw_unit_text)"
check_has "library: the unit runs docker with the contract's options in order" \
    "ExecStart=${D} run --rm --name telcoin-gateway --network=host --user 1101:1101 --read-only --cap-drop ALL --security-opt no-new-privileges --pull=never --stop-timeout 60 ${IMG} ${ARGS_SH_CADDY}" \
    "$(gw_unit_text)"
check_has "library: the unit gives docker 75 s to stop" "TimeoutStopSec=75" "$(gw_unit_text)"
check_has "library: the unit restarts on failure" "Restart=on-failure" "$(gw_unit_text)"

gin MODE=same-host FRONT=none
rc=0; gw_validate_inputs quiet || rc=$?
check_rc "library: same-host + none validates" 0 "$rc"
check "library: same-host + none listens on 0.0.0.0 and passes no --trusted-proxies" "$ARGS_SH_NONE" "$(gw_render_args)"
check_lacks "library: same-host + none has no --trusted-proxies in the unit" "--trusted-proxies" "$(gw_unit_text)"
check "library: same-host + none renders the contract's unit" \
    "$(want_unit same-host none "$IMG" "$ARGS_SH_NONE")" "$(gw_unit_text)"
# --rpc-port on a node host: the launch file's --http.port, else .node-meta RPC_PORT,
# else 8545; given, it wins.
gin MODE=same-host FRONT=none RPC_PORT=8600
gw_validate_inputs quiet
check "library: same-host takes a given --rpc-port over the launch file" "8600" "$GW_V_RPC_PORT"
start_script "--http --http.addr 0.0.0.0 --healthcheck 127.0.0.1:43180"
printf 'RPC_PORT=8547\n' >> "$NMETA"
gin MODE=same-host FRONT=none
gw_validate_inputs quiet
check "library: same-host without --http.port takes .node-meta RPC_PORT" "8547" "$GW_V_RPC_PORT"
node_meta devnet
gin MODE=same-host FRONT=none
gw_validate_inputs quiet
check "library: same-host without --http.port or RPC_PORT takes 8545" "8545" "$GW_V_RPC_PORT"
start_script "$FLAGS_STD"

host "$SA"
gin MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
rc=0; gw_validate_inputs quiet || rc=$?
check_rc "library: standalone + caddy validates on a host without a node" 0 "$rc"
check "library: standalone + caddy renders the contract's argument line" "$ARGS_SA_CADDY" "$(gw_render_args)"
check "library: standalone + caddy renders the contract's unit" \
    "$(want_unit standalone caddy "$IMG" "$ARGS_SA_CADDY")" "$(gw_unit_text)"

# The submission reservation: 300 a second by default, any whole number, 0 off.
host "$NODE"
gin MODE=same-host FRONT=none RATE_LIMIT_SUBMISSIONS=0
rc=0; gw_validate_inputs quiet || rc=$?
check "library: --rate-limit-submissions 0 validates and renders the flag off" \
    "0 ${ARGS_SH_NONE/ --rate-limit-submissions 300/ --rate-limit-submissions 0}" "${rc} $(gw_render_args)"
gin MODE=same-host FRONT=none RATE_LIMIT_SUBMISSIONS=1200
rc=0; gw_validate_inputs quiet || rc=$?
check "library: --rate-limit-submissions 1200 renders that rate" \
    "0 ${ARGS_SH_NONE/ --rate-limit-submissions 300/ --rate-limit-submissions 1200}" "${rc} $(gw_render_args)"

# No query endpoint (--no-redirect-queries): GW_V_REDIRECT stays empty and the
# line has no --redirect-queries; the lines with a URL above are unchanged.
gin MODE=same-host FRONT=none
rc=0; gw_validate_inputs quiet || rc=$?
check "library: a redirect URL validates into GW_V_REDIRECT" "0 ${RQ}" "${rc} ${GW_V_REDIRECT}"
gin MODE=same-host FRONT=none NO_REDIRECT=1 REDIRECT=
rc=0; gw_validate_inputs quiet || rc=$?
check "library: --no-redirect-queries without a URL validates with an empty GW_V_REDIRECT" "0 " "${rc} ${GW_V_REDIRECT}"
check "library: same-host + none without a redirect renders the line without --redirect-queries" "$ARGS_SH_NONE_NOQ" "$(gw_render_args)"
check_lacks "library: without a redirect the line has no --redirect-queries" "--redirect-queries" "$(gw_render_args)"
check "library: without a redirect the line still has --rate-limit-submissions" yes "$(has "$(gw_render_args)" " --rate-limit-submissions 300")"
gin MODE=same-host DOMAIN=gw.example.org NO_REDIRECT=1 REDIRECT=
rc=0; gw_validate_inputs quiet || rc=$?
check "library: same-host + caddy without a redirect validates and renders --trusted-proxies last" \
    "0 ${ARGS_SH_CADDY_NOQ}" "${rc} $(gw_render_args)"
check "library: same-host + caddy without a redirect renders the contract's unit" \
    "$(want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY_NOQ")" "$(gw_unit_text)"
check "library: gw_routing_text without a redirect is the warning" "$NOQ_WARN" "$(gw_routing_text)"
gin MODE=same-host DOMAIN=gw.example.org
gw_validate_inputs quiet
check "library: gw_routing_text with a redirect names the worker and the URL" \
    "Transaction submissions go to the node's worker at http://127.0.0.1:8544; every other call is proxied to ${RQ}." "$(gw_routing_text)"

# =============================================================================
# library: every refusal of --enable (contract 3.1, amendment A-1(b))
# =============================================================================
host "$NODE"
refuse "standalone on a node host" "this host runs one" MODE=standalone UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
refuse "no mode" "give --mode" DOMAIN=gw.example.org
refuse "a network other than the node's" "is not this node's network" MODE=same-host NETWORK=testnet DOMAIN=gw.example.org
refuse "--upstream with same-host" "--upstream is for --mode standalone" MODE=same-host UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
refuse "front caddy without a domain" "--front caddy needs --domain" MODE=same-host
refuse "a domain with front none" "--domain is for --front caddy" MODE=same-host FRONT=none DOMAIN=gw.example.org
refuse "a domain that is not a hostname" "is not a hostname" MODE=same-host DOMAIN=gw_example
refuse "a rate that is not a number" "--rate-limit-submissions takes a whole number" MODE=same-host DOMAIN=gw.example.org RATE_LIMIT_SUBMISSIONS=abc
refuse "a negative rate" "--rate-limit-submissions takes a whole number" MODE=same-host DOMAIN=gw.example.org RATE_LIMIT_SUBMISSIONS=-1
refuse "a rate with a leading zero" "--rate-limit-submissions takes a whole number" MODE=same-host DOMAIN=gw.example.org RATE_LIMIT_SUBMISSIONS=0300
refuse "a rate with a fraction" "--rate-limit-submissions takes a whole number" MODE=same-host DOMAIN=gw.example.org RATE_LIMIT_SUBMISSIONS=1.5
refuse "a rate of seven digits" "--rate-limit-submissions takes a whole number" MODE=same-host DOMAIN=gw.example.org RATE_LIMIT_SUBMISSIONS=1000000
refuse "listen port 0" "is not a port" MODE=same-host DOMAIN=gw.example.org LISTEN_PORT=0
refuse "listen port 65536" "is not a port" MODE=same-host DOMAIN=gw.example.org LISTEN_PORT=65536
refuse "a port with a leading zero" "is not a port" MODE=same-host DOMAIN=gw.example.org PROBE_PORT=08656
refuse "listen port equal to the probe port" "three different ports" MODE=same-host DOMAIN=gw.example.org LISTEN_PORT=8656
refuse "metrics port equal to the probe port" "three different ports" MODE=same-host DOMAIN=gw.example.org METRICS_PORT=8656
refuse "listen port on the node's RPC port" "the node's RPC or health port" MODE=same-host DOMAIN=gw.example.org LISTEN_PORT=8544
refuse "probe port on the node's health port" "the node's RPC or health port" MODE=same-host DOMAIN=gw.example.org PROBE_PORT=43180
refuse "no redirect URL" "give --redirect-queries" MODE=same-host DOMAIN=gw.example.org REDIRECT=
check "refusal, no redirect URL: GW_ERR also offers --no-redirect-queries" yes \
    "$(has "$GW_ERR" "or --no-redirect-queries to send every call to the worker")"
refuse "--no-redirect-queries with a redirect URL" "give --redirect-queries <url> or --no-redirect-queries, not both" \
    MODE=same-host DOMAIN=gw.example.org NO_REDIRECT=1
refuse "a redirect URL that is not http(s)" "must be http(s)" MODE=same-host DOMAIN=gw.example.org REDIRECT=ftp://rpc.example.org/
refuse "a redirect URL with a query string" "must be http(s)" MODE=same-host DOMAIN=gw.example.org "REDIRECT=https://rpc.example.org/?a=1"
refuse "a trusted-proxies list with a stray character" "comma list" MODE=same-host DOMAIN=gw.example.org "TRUSTED_PROXIES=10.0.0.0/8;x"
refuse "an image tag" "tags are refused" MODE=same-host DOMAIN=gw.example.org IMAGE=us-docker.pkg.dev/telcoin-network/tn-public/worker-gateway:latest
refuse "no image on devnet" "give the worker-gateway image" MODE=same-host DOMAIN=gw.example.org IMAGE=
: > "$T/docker-down"
refuse "a docker daemon that does not answer" "docker daemon does not answer" MODE=same-host DOMAIN=gw.example.org
rm -f "$T/docker-down"
start_script "--http --http.addr 0.0.0.0 --http.port 8544"
refuse "same-host with a node launched without --healthcheck" "--healthcheck" MODE=same-host DOMAIN=gw.example.org
start_script "$FLAGS_STD"
node_meta mainnet
refuse "same-host on mainnet" "on mainnet the gateway runs on its own host" MODE=same-host DOMAIN=gw.example.org
printf 'NETWORK=devnet\nNETWORK=testnet\nINSTALL_METHOD=binary\n' > "$NMETA"
refuse "a .node-meta with NETWORK twice" "more than once" MODE=same-host DOMAIN=gw.example.org
node_meta devnet
SGT_UID=1000
refuse "not root" "needs root" MODE=same-host DOMAIN=gw.example.org
SGT_UID=0

host "$SA"
refuse "same-host on a host without a node" "needs the node on this host" MODE=same-host NETWORK=devnet DOMAIN=gw.example.org
refuse "standalone without --upstream" "needs --upstream" MODE=standalone NETWORK=devnet DOMAIN=gw.example.org
refuse "a public upstream" "is not a private IPv4" MODE=standalone NETWORK=devnet UPSTREAM=8.8.8.8 DOMAIN=gw.example.org
refuse "a loopback upstream" "is not a private IPv4" MODE=standalone NETWORK=devnet UPSTREAM=127.0.0.1 DOMAIN=gw.example.org
refuse "an upstream with a leading zero" "is not a private IPv4" MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.012 DOMAIN=gw.example.org
refuse "no network on a host without a node" "give --network" MODE=standalone UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
refuse "testnet while its pin is empty" "pins no worker-gateway image for testnet" MODE=standalone NETWORK=testnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
refuse "mainnet while its pin is empty" "pins no worker-gateway image for mainnet" MODE=standalone NETWORK=mainnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org IMAGE=

# =============================================================================
# image trust (contract 3.4)
# =============================================================================
rc=0; gw_image_allowed "${IMG%@*}:latest" devnet || rc=$?
check_rc "image trust: a tag reference is refused" 1 "$rc"
rc=0; gw_image_allowed "$OTHER" devnet || rc=$?
check_rc "image trust: a devnet repository outside the allow-list is refused" 1 "$rc"
rc=0; gw_image_allowed "$IMG" devnet || rc=$?
check_rc "image trust: the allow-listed devnet repository by digest is taken" 0 "$rc"
rc=0; gw_image_allowed "$IMG" testnet || rc=$?
check_rc "image trust: testnet is refused while its pin is empty" 1 "$rc"
check "image trust: the testnet refusal names the empty pin" "this scripts release pins no worker-gateway image for testnet yet (a later scripts release pins the image of a signed telcoin-network release; update-scripts.sh brings it)" "$GW_ERR"
rc=0; gw_image_allowed "$IMG" mainnet || rc=$?
check_rc "image trust: mainnet is refused while its pin is empty" 1 "$rc"
GW_TESTNET_IMAGE_PIN="$PIMG" GW_TESTNET_PIN_RELEASE="$PREL_T"
GW_MAINNET_IMAGE_PIN="$PIMG2" GW_MAINNET_PIN_RELEASE="$PREL_M"
rc=0; gw_image_allowed "$PIMG" testnet || rc=$?
check_rc "image trust: with a testnet pin the pinned reference is taken" 0 "$rc"
rc=0; gw_image_allowed "$PIMG2" testnet || rc=$?
check_rc "image trust: with a testnet pin another digest is refused" 1 "$rc"
check "image trust: the testnet mismatch names the pin and its release" \
    "image refused: testnet runs only the worker-gateway image this scripts release pins (${PIMG}, from telcoin-network v0.18.0-adiri)" "$GW_ERR"
rc=0; gw_image_allowed "$PIMG2" mainnet || rc=$?
check_rc "image trust: with a mainnet pin the pinned reference is taken" 0 "$rc"
rc=0; gw_image_allowed "$PIMG" mainnet || rc=$?
check_rc "image trust: with a mainnet pin another digest is refused" 1 "$rc"
check "image trust: the mainnet mismatch names the pin and its release" yes \
    "$(has "$GW_ERR" "pins (${PIMG2}, from telcoin-network ${PREL_M})")"
gin MODE=standalone NETWORK=testnet UPSTREAM=10.0.0.12 FRONT=none IMAGE=
rc=0; gw_validate_inputs quiet || rc=$?
check_rc "image trust: testnet without --image validates once a pin is set" 0 "$rc"
check "image trust: testnet without --image takes the pin" "$PIMG" "$GW_V_IMAGE"
# A pin _gw_pin_ok refuses is a defect of the scripts release: not even the
# pinned reference itself is taken.
GW_TESTNET_IMAGE_PIN="$IMG"
rc=0; gw_image_allowed "$IMG" testnet || rc=$?
check "image trust: a testnet pin outside GW_RELEASE_IMAGE_REPO cannot be used" "1 yes" \
    "${rc} $(has "$GW_ERR" "pin cannot be used")"
GW_TESTNET_IMAGE_PIN="$PIMG" GW_TESTNET_PIN_RELEASE=""
rc=0; gw_image_allowed "$PIMG" testnet || rc=$?
check "image trust: a testnet pin with no release recorded cannot be used" "1 yes" \
    "${rc} $(has "$GW_ERR" "no telcoin-network release is recorded")"
GW_TESTNET_PIN_RELEASE="v1.0.0"
rc=0; gw_image_allowed "$PIMG" testnet || rc=$?
check "image trust: a testnet pin recorded with a mainnet tag cannot be used" "1 yes" \
    "${rc} $(has "$GW_ERR" "is not a testnet release tag")"
GW_MAINNET_PIN_RELEASE="v1.0.0-rc1"
rc=0; gw_image_allowed "$PIMG2" mainnet || rc=$?
check_rc "image trust: a mainnet pin recorded with a release candidate cannot be used" 1 "$rc"
check "image trust: the refusal says the scripts release must be corrected" \
    "this scripts release's mainnet worker-gateway pin cannot be used: the release recorded beside the pin, 'v1.0.0-rc1', is not a mainnet release tag; a corrected scripts release is needed (update-scripts.sh)" "$GW_ERR"
for r in ghcr.io/telcoin-association/tn-dev ghcr.io/telcoin-association/tn-worker-gateway; do
    rc=0; gw_image_allowed "${r}@sha256:$(printf '%064d' 0 | tr 0 e)" devnet || rc=$?
    check_rc "image trust: devnet takes ${r} by digest" 0 "$rc"
done
rc=0; gw_image_allowed "ghcr.io/telcoin-association/tn-testnet@sha256:$(printf '%064d' 0 | tr 0 e)" devnet || rc=$?
check_rc "image trust: devnet still refuses ghcr.io/telcoin-association/tn-testnet" 1 "$rc"
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_TESTNET_IMAGE_PIN="" GW_TESTNET_PIN_RELEASE=""
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_MAINNET_IMAGE_PIN="" GW_MAINNET_PIN_RELEASE=""

: > "$T/help-lacks"
printf '%s' "--trusted-proxies" > "$T/help-lacks"
gin MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
before="$(snap)"
logs_reset
rc=0; gw_enable quiet || rc=$?
check_rc "image trust: an image whose --help lacks one flag is refused" 1 "$rc"
check "image trust: the refusal names the missing flag" yes "$(has "$GW_ERR" "lacks --trusted-proxies")"
check "image trust: the --help refusal leaves the tree byte-identical" "$before" "$(snap)"
check "image trust: the --help refusal calls no systemctl" "" "$(cat "$T/systemctl.log")"
check "image trust: the only docker run is the offline --help probe" \
    "run --rm --network=none --read-only --cap-drop ALL --user 1101:1101 --pull=never ${IMG} --help" \
    "$(grep '^run ' "$T/docker.log")"
check "image trust: the image was pulled by digest before the probe" "pull ${IMG}" "$(grep '^pull ' "$T/docker.log")"
printf '%s' "--rate-limit-submissions" > "$T/help-lacks"
before="$(snap)"
logs_reset
rc=0; gw_enable quiet || rc=$?
check_rc "image trust: an image whose --help lacks --rate-limit-submissions is refused" 1 "$rc"
check "image trust: the refusal names --rate-limit-submissions" yes "$(has "$GW_ERR" "lacks --rate-limit-submissions")"
check "image trust: the --rate-limit-submissions refusal leaves the tree byte-identical" "$before" "$(snap)"
rm -f "$T/help-lacks"

# =============================================================================
# library: not installed; enable; idempotence; status
# =============================================================================
host "$NODE"
rc=0; gw_status quiet || rc=$?
check_rc "status: not installed is rc 0" 0 "$rc"
check "status: not installed says installed false" "false/0/" "${GW_ST_INSTALLED}/${GW_ST_ISSUES}/${GW_ST_MODE}${GW_ST_IMAGE}${GW_ST_LISTEN}${GW_ST_CADDY_BLOCK}"

NMETA_SUM="$(fsum "$NMETA")"
gin MODE=same-host DOMAIN=gw.example.org
logs_reset
rc=0; gw_enable quiet || rc=$?
check_rc "enable: same-host + caddy on a node host" 0 "$rc"
check "enable: applied enabled and caddy" "enabled caddy" "$GW_APPLIED"
check "enable: the unit file is the rendered unit" "$(want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY")" "$(cat "$(UNIT_P)")"
check "enable: gateway.meta holds the contract's keys" "GATEWAY_META_VERSION=1
NETWORK=devnet
MODE=same-host
FRONT=caddy
DOMAIN=gw.example.org
IMAGE=${IMG}
UPSTREAM_HOST=127.0.0.1
RPC_PORT=8544
HEALTH_PORT=43180
LISTEN_PORT=8655
PROBE_PORT=8656
METRICS_PORT=9655
REDIRECT_QUERIES=${RQ}
TRUSTED_PROXIES=127.0.0.1/32
RATE_LIMIT_SUBMISSIONS=300" "$(cat "$(META_P)")"
check "enable: gateway.meta is 0600" "-rw-------" "$(mode_of "$(META_P)")"
check "enable: the unit is 0644" "-rw-r--r--" "$(mode_of "$(UNIT_P)")"
check "enable: systemctl reloads, enables and restarts the gateway only" \
    "daemon-reload;enable telcoin-gateway.service;restart telcoin-gateway.service;" "$(sys_changes)"
check "enable: the Caddy phase gets the domain and both ports" \
    "--json --phase gateway-enable --gateway-domain gw.example.org --gateway-port 8655 --gateway-probe-port 8656" \
    "$(cat "$T/caddy.log")"
check "enable: the update lock is taken and released" "lock release" "$(tr '\n' ' ' < "$T/lock.log" | sed 's/ $//')"
check "enable: .node-meta untouched" "$NMETA_SUM" "$(fsum "$NMETA")"

before="$(snap)"
logs_reset
rc=0; gw_enable quiet || rc=$?
check_rc "idempotence: a second enable with the same inputs is rc 0" 0 "$rc"
check "idempotence: a second enable applies nothing" "" "$GW_APPLIED"
check "idempotence: a second enable writes nothing" "$before" "$(snap)"
check "idempotence: a second enable restarts nothing" "" "$(sys_changes)"
check "idempotence: a second enable pulls nothing" "" "$(grep '^pull ' "$T/docker.log")"
check "idempotence: the Caddy phase still runs once" "1" "$(grep -c -- '--phase gateway-enable' "$T/caddy.log")"

rc=0; gw_status quiet || rc=$?
check_rc "status: installed and healthy is rc 0" 0 "$rc"
check "status: installed and healthy, the booleans" \
    "installed=true enabled=true active=true held=true health=true ready=true ready_any=true caddy=true issues=0" \
    "installed=${GW_ST_INSTALLED} enabled=${GW_ST_ENABLED} active=${GW_ST_ACTIVE} held=${GW_ST_IMAGE_HELD} health=${GW_ST_HEALTH} ready=${GW_ST_READY} ready_any=${GW_ST_READY_ANY} caddy=${GW_ST_CADDY_BLOCK} issues=${GW_ST_ISSUES}"
check "status: installed and healthy, the strings" \
    "same-host|caddy|gw.example.org|${IMG}|127.0.0.1:8655|127.0.0.1:8656|127.0.0.1:9655|http://127.0.0.1:8544|http://127.0.0.1:43180/health/workers|${RQ}" \
    "${GW_ST_MODE}|${GW_ST_FRONT}|${GW_ST_DOMAIN}|${GW_ST_IMAGE}|${GW_ST_LISTEN}|${GW_ST_PROBE}|${GW_ST_METRICS}|${GW_ST_UPSTREAM_RPC}|${GW_ST_UPSTREAM_READINESS}|${GW_ST_REDIRECT_QUERIES}"
: > "$T/not-ready"
rc=0; gw_status quiet || rc=$?
check "status: a worker that is not ready is no issue" "0 false" "${rc} ${GW_ST_READY}"
rm -f "$T/not-ready"
rm -f "$(sd)/active"
rc=0; gw_status quiet || rc=$?
check_rc "status: a stopped unit counts one issue" 1 "$rc"
check "status: a stopped unit, issues and active" "1 false false" "${GW_ST_ISSUES} ${GW_ST_ACTIVE} ${GW_ST_HEALTH}"
: > "$(sd)/active"
if [[ "$(id -u)" == 0 ]]; then
    skip "status: without root" "root reads a 0000 file; run as a user to cover it"
else
    chmod 0000 "$(META_P)"
    SGT_UID=1000
    rc=0; gw_status quiet || rc=$?
    # shellcheck disable=SC2034  # SGT_UID is read by the stand-in _gw_is_root
    SGT_UID=0
    chmod 0600 "$(META_P)"
    check_rc "status: without root and an unreadable gateway.meta is rc 0" 0 "$rc"
    check "status: without root the values come from the unit" \
        "true|same-host|caddy|${IMG}|127.0.0.1:8655|http://127.0.0.1:43180/health/workers|true" \
        "${GW_ST_INSTALLED}|${GW_ST_MODE}|${GW_ST_FRONT}|${GW_ST_IMAGE}|${GW_ST_LISTEN}|${GW_ST_UPSTREAM_READINESS}|${GW_ST_CADDY_BLOCK}"
fi

# =============================================================================
# library: refresh
# =============================================================================
before="$(snap)"
logs_reset
GW_IN_IMAGE=""
rc=0; gw_refresh quiet || rc=$?
check_rc "refresh: no change is rc 0" 0 "$rc"
check "refresh: no change applies nothing" "" "$GW_APPLIED"
check "refresh: no change writes nothing" "$before" "$(snap)"
check "refresh: no change restarts nothing" "" "$(sys_changes)"
logs_reset
GW_IN_IMAGE="$IMG2"
rc=0; gw_refresh quiet || rc=$?
check_rc "refresh: a new image is rc 0" 0 "$rc"
check "refresh: a new image applies refreshed" "refreshed" "$GW_APPLIED"
check "refresh: a new image restarts the gateway once" "daemon-reload;restart telcoin-gateway.service;" "$(sys_changes)"
check "refresh: a new image is written to gateway.meta" "$IMG2" "$(tn_gateway_meta_get IMAGE)"
check "refresh: a new image is the unit's" "$(want_unit same-host caddy "$IMG2" "$ARGS_SH_CADDY")" "$(cat "$(UNIT_P)")"
GW_IN_IMAGE="$OTHER"
before="$(snap)"
rc=0; gw_refresh quiet || rc=$?
check "refresh: an image outside the allow-list is refused, nothing written" "1 yes" "${rc} $([[ "$before" == "$(snap)" ]] && echo yes || echo no)"
# shellcheck disable=SC2034  # GW_IN_IMAGE is read by lib/gateway.sh
GW_IN_IMAGE="$IMG"
rc=0; gw_refresh quiet || rc=$?
check_rc "refresh: back to the first image" 0 "$rc"

# A gateway.meta and unit as scripts-v2.2.0 left them: no RATE_LIMIT_SUBMISSIONS
# line and no --rate-limit-submissions flag. The meta loads with the default,
# status says the unit differs, and one refresh writes the key and the flag.
grep -v '^RATE_LIMIT_SUBMISSIONS=' "$(META_P)" > "$T/meta.v220"
cat "$T/meta.v220" > "$(META_P)"
want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY_V220" > "$(UNIT_P)"
rc=0; gw_status quiet || rc=$?
check "refresh: a scripts-v2.2.0 gateway.meta: status counts the unit that differs" "1 1" "${rc} ${GW_ST_ISSUES}"
logs_reset
GW_IN_IMAGE=""
rc=0; gw_refresh quiet || rc=$?
check_rc "refresh: a scripts-v2.2.0 gateway.meta is rc 0" 0 "$rc"
check "refresh: a scripts-v2.2.0 gateway.meta applies refreshed" "refreshed" "$GW_APPLIED"
check "refresh: a scripts-v2.2.0 gateway.meta restarts the gateway once" "daemon-reload;restart telcoin-gateway.service;" "$(sys_changes)"
check "refresh: a scripts-v2.2.0 gateway.meta gets the default reservation" 300 "$(tn_gateway_meta_get RATE_LIMIT_SUBMISSIONS)"
check "refresh: a scripts-v2.2.0 unit gets --rate-limit-submissions 300" "$(want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY")" "$(cat "$(UNIT_P)")"
rc=0; gw_status quiet || rc=$?
check "refresh: after it the status has no issue" "0 0" "${rc} ${GW_ST_ISSUES}"
printf 'RATE_LIMIT_SUBMISSIONS=300\n' >> "$(META_P)"
before="$(snap)"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "refresh: RATE_LIMIT_SUBMISSIONS twice in gateway.meta is refused, nothing written" "1 yes yes" \
    "${rc} $(has "$GW_ERR" "more than once") $([[ "$before" == "$(snap)" ]] && echo yes || echo no)"
check "refresh: the duplicate key refusal restarts nothing" "" "$(sys_changes)"
{ cat "$T/meta.v220"; printf 'RATE_LIMIT_SUBMISSIONS=abc\n'; } > "$(META_P)"
before="$(snap)"
rc=0; gw_refresh quiet || rc=$?
check "refresh: a RATE_LIMIT_SUBMISSIONS this release does not write is refused, nothing written" "1 yes yes" \
    "${rc} $(has "$GW_ERR" "holds a value this release does not write") $([[ "$before" == "$(snap)" ]] && echo yes || echo no)"
{ cat "$T/meta.v220"; printf 'RATE_LIMIT_SUBMISSIONS=300\n'; } > "$(META_P)"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "refresh: the restored gateway.meta is no change again" "0 " "${rc} ${GW_APPLIED}"

# =============================================================================
# library: no query endpoint (--no-redirect-queries), on the node host; the
# gateway with a redirect installed above is the starting point and the end
# =============================================================================
# st_user -- gw_status as a user who cannot read gateway.meta (rc, say.log).
st_user() {
    : > "$T/say.log"
    chmod 0000 "$(META_P)"
    SGT_UID=1000
    rc=0; gw_status quiet || rc=$?
    # shellcheck disable=SC2034  # SGT_UID is read by the stand-in _gw_is_root
    SGT_UID=0
    chmod 0600 "$(META_P)"
}
# The /ready log line with a redirect: submissions get 503 (the control of the
# line without one below).
: > "$T/not-ready"
: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
rm -f "$T/not-ready"
check "no query endpoint: with a redirect the status holds the URL, no issue" "0 ${RQ}" "${rc} ${GW_ST_REDIRECT_QUERIES}"
check_has "no query endpoint: with a redirect a worker not ready means submissions get 503" \
    "log The gateway's /ready is not 200: the worker at http://127.0.0.1:43180/health/workers is not accepting transactions (the node may be down or catching up); submissions get 503 until it is." \
    "$(cat "$T/say.log")"

gin MODE=same-host DOMAIN=gw.example.org NO_REDIRECT=1 REDIRECT=
: > "$T/say.log"
logs_reset
rc=0; gw_enable quiet || rc=$?
check_rc "no query endpoint: enable over the gateway with a redirect is rc 0" 0 "$rc"
check "no query endpoint: enable applies enabled" "enabled" "$GW_APPLIED"
check "no query endpoint: enable restarts the gateway once" "daemon-reload;restart telcoin-gateway.service;" "$(sys_changes)"
check "no query endpoint: the unit has the line without --redirect-queries" \
    "$(want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY_NOQ")" "$(cat "$(UNIT_P)")"
# Over an installation gateway.meta is written key by key: compare the lines sorted.
check "no query endpoint: gateway.meta keeps REDIRECT_QUERIES, empty (lines sorted)" "$(LC_ALL=C sort <<< "GATEWAY_META_VERSION=1
NETWORK=devnet
MODE=same-host
FRONT=caddy
DOMAIN=gw.example.org
IMAGE=${IMG}
UPSTREAM_HOST=127.0.0.1
RPC_PORT=8544
HEALTH_PORT=43180
LISTEN_PORT=8655
PROBE_PORT=8656
METRICS_PORT=9655
REDIRECT_QUERIES=
TRUSTED_PROXIES=127.0.0.1/32
RATE_LIMIT_SUBMISSIONS=300")" "$(LC_ALL=C sort "$(META_P)")"
check_has "no query endpoint: gateway.meta has the line REDIRECT_QUERIES= exactly" "REDIRECT_QUERIES=" "$(cat "$(META_P)")"
check_has "no query endpoint: the enable's ok line says every call goes to the worker" \
    "ok The worker gateway is enabled: listen 127.0.0.1:8655 (https://gw.example.org/ through Caddy), worker http://127.0.0.1:8544 for every call (no query redirect). The node was not restarted." \
    "$(cat "$T/say.log")"

before="$(snap)"
logs_reset
rc=0; gw_enable quiet || rc=$?
check "no query endpoint: the same enable again is rc 0 and applies nothing" "0 " "${rc} ${GW_APPLIED}"
check "no query endpoint: the same enable again writes nothing" "$before" "$(snap)"
check "no query endpoint: the same enable again restarts nothing" "" "$(sys_changes)"

: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
check "no query endpoint: status is rc 0 with no issue and an empty GW_ST_REDIRECT_QUERIES" "0 0 " \
    "${rc} ${GW_ST_ISSUES} ${GW_ST_REDIRECT_QUERIES}"
check_has "no query endpoint: the status ok line says every call goes to the worker" \
    "ok Worker gateway: same-host, front caddy, ready; listen 127.0.0.1:8655 (https://gw.example.org/ through Caddy), worker http://127.0.0.1:8544 for every call (no query redirect)." \
    "$(cat "$T/say.log")"
: > "$T/not-ready"
: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
rm -f "$T/not-ready"
check "no query endpoint: a worker that is not ready is no issue" "0 false" "${rc} ${GW_ST_READY}"
check_has "no query endpoint: a worker not ready means every call gets 503" \
    "log The gateway's /ready is not 200: the worker at http://127.0.0.1:43180/health/workers is not accepting transactions (the node may be down or catching up); every call gets 503 until it is." \
    "$(cat "$T/say.log")"

if [[ "$(id -u)" == 0 ]]; then
    skip "no query endpoint: status without root" "root reads a 0000 file; run as a user to cover it"
else
    st_user
    check "no query endpoint: status without root reads the unit: installed, no issue, no redirect" "0 true 0 " \
        "${rc} ${GW_ST_INSTALLED} ${GW_ST_ISSUES} ${GW_ST_REDIRECT_QUERIES}"
    check_has "no query endpoint: status without root says every call goes to the worker" \
        "ok Worker gateway: same-host, front caddy, ready; listen 127.0.0.1:8655, worker http://127.0.0.1:8544 for every call (no query redirect)." \
        "$(cat "$T/say.log")"
fi

# --refresh with no input renders from gateway.meta alone and restates the
# warning, on the no-op path and on the applied path.
meta_sum="$(fsum "$(META_P)")"
gin IMAGE= REDIRECT=
before="$(snap)"
: > "$T/say.log"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "no query endpoint: refresh with nothing to change is rc 0, applies nothing, writes nothing" "0  yes" \
    "${rc} ${GW_APPLIED} $([[ "$before" == "$(snap)" ]] && echo yes || echo no)"
check "no query endpoint: refresh with nothing to change restarts nothing" "" "$(sys_changes)"
check_has "no query endpoint: refresh with nothing to change restates the warning" "warn ${NOQ_WARN}" "$(cat "$T/say.log")"
check_has "no query endpoint: ... and says the gateway is current" "ok The worker gateway is current; nothing had to change." "$(cat "$T/say.log")"
rm -f "$(UNIT_P)"
: > "$T/say.log"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "no query endpoint: refresh of a missing unit is rc 0 and applies refreshed" "0 refreshed" "${rc} ${GW_APPLIED}"
check "no query endpoint: refresh restarts the gateway once" "daemon-reload;restart telcoin-gateway.service;" "$(sys_changes)"
check "no query endpoint: refresh writes the unit without --redirect-queries from gateway.meta" \
    "$(want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY_NOQ")" "$(cat "$(UNIT_P)")"
check "no query endpoint: refresh leaves gateway.meta as it was" "$meta_sum" "$(fsum "$(META_P)")"
check_has "no query endpoint: refresh that applies restates the warning" "warn ${NOQ_WARN}" "$(cat "$T/say.log")"
check_has "no query endpoint: ... and its ok line says every call goes to the worker" \
    "ok The worker gateway was refreshed: listen 127.0.0.1:8655 (https://gw.example.org/ through Caddy), worker http://127.0.0.1:8544 for every call (no query redirect). The node was not restarted." \
    "$(cat "$T/say.log")"
# A refresh that fails does not restate the warning: it comes only once the
# refresh went through (the two refreshes above are the control).
rm -f "$(UNIT_P)"
: > "$T/health-fails"
: > "$T/say.log"
logs_reset
rc=0; gw_refresh quiet || rc=$?
rm -f "$T/health-fails"
check "no query endpoint: a refresh whose gateway does not answer /health is rc 1 and says so" "1 yes" \
    "${rc} $(has "$GW_ERR" "did not answer GET /health")"
check_lacks "no query endpoint: a failed refresh does not restate the warning" "No query is redirected" "$(cat "$T/say.log")"
rc=0; gw_refresh quiet || rc=$?
check "no query endpoint: the refresh after it is rc 0 and applies refreshed" "0 refreshed" "${rc} ${GW_APPLIED}"

# A gateway.meta without the REDIRECT_QUERIES line is refused; the same file
# with the line empty (the control) is taken.
cp "$(META_P)" "$T/meta.noq"
grep -v '^REDIRECT_QUERIES=' "$T/meta.noq" > "$T/meta.noq.lacks"
cat "$T/meta.noq.lacks" > "$(META_P)"
before="$(snap)"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "no query endpoint: a gateway.meta without REDIRECT_QUERIES is refused" "1 yes" \
    "${rc} $(has "$GW_ERR" "lacks REDIRECT_QUERIES")"
check "no query endpoint: refused, the tree is byte-identical, nothing restarted" "$before " "$(snap) $(sys_changes)"
cat "$T/meta.noq" > "$(META_P)"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "no query endpoint: the same gateway.meta with REDIRECT_QUERIES= is taken, no change" "0  1" \
    "${rc} ${GW_APPLIED} $(grep -cx 'REDIRECT_QUERIES=' "$(META_P)")"
# A value that is neither empty nor a URL this release writes is refused too.
sed 's|^REDIRECT_QUERIES=.*$|REDIRECT_QUERIES=ftp://rpc.example.org/|' "$T/meta.noq" > "$T/meta.noq.bad"
cat "$T/meta.noq.bad" > "$(META_P)"
before="$(snap)"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "no query endpoint: a gateway.meta with REDIRECT_QUERIES=ftp://... is refused" "1 yes 1" \
    "${rc} $(has "$GW_ERR" "holds a value this release does not write") $(grep -cx 'REDIRECT_QUERIES=ftp://rpc.example.org/' "$(META_P)")"
check "no query endpoint: ... the tree is byte-identical, nothing restarted" "$before " "$(snap) $(sys_changes)"
cat "$T/meta.noq" > "$(META_P)"

# redirect -> none -> redirect: three enables in a row, each a change.
nq_i=0
for nq_kind in redirect none redirect; do
    nq_i=$((nq_i + 1))
    if [[ "$nq_kind" == "none" ]]; then
        gin MODE=same-host DOMAIN=gw.example.org NO_REDIRECT=1 REDIRECT=
        nq_args="$ARGS_SH_CADDY_NOQ" nq_line="REDIRECT_QUERIES="
    else
        gin MODE=same-host DOMAIN=gw.example.org
        nq_args="$ARGS_SH_CADDY" nq_line="REDIRECT_QUERIES=${RQ}"
    fi
    logs_reset
    rc=0; gw_enable quiet || rc=$?
    check "no query endpoint: switch ${nq_i} (${nq_kind}) is rc 0 and applies enabled" "0 yes" \
        "${rc} $(has " ${GW_APPLIED} " " enabled ")"
    check "no query endpoint: switch ${nq_i} (${nq_kind}) restarts the gateway" yes \
        "$(has "$(sys_changes)" "restart telcoin-gateway.service;")"
    check "no query endpoint: switch ${nq_i} (${nq_kind}) leaves its unit" \
        "$(want_unit same-host caddy "$IMG" "$nq_args")" "$(cat "$(UNIT_P)")"
    check "no query endpoint: switch ${nq_i} (${nq_kind}) leaves its REDIRECT_QUERIES line" \
        "$nq_line" "$(grep '^REDIRECT_QUERIES' "$(META_P)")"
done

# The controls with the redirect back: a refresh has no warning; status without
# root reads the URL from the unit.
gin IMAGE= REDIRECT=
: > "$T/say.log"
rc=0; gw_refresh quiet || rc=$?
check "no query endpoint, control: a refresh with a redirect is rc 0 and says it is current" "0 yes" \
    "${rc} $(has "$(cat "$T/say.log")" "ok The worker gateway is current; nothing had to change.")"
check_lacks "no query endpoint, control: a refresh with a redirect has no warning" "No query is redirected" "$(cat "$T/say.log")"
check "no query endpoint, control: a refresh with a redirect says no warning of any kind" "" "$(grep '^warn ' "$T/say.log")"
if [[ "$(id -u)" == 0 ]]; then
    skip "no query endpoint, control: status without root with a redirect" "root reads a 0000 file; run as a user to cover it"
else
    st_user
    check "no query endpoint, control: status without root reads the URL from the unit" "0 ${RQ}" \
        "${rc} ${GW_ST_REDIRECT_QUERIES}"
    check "no query endpoint, control: ... and its ok line names it" yes \
        "$(has "$(cat "$T/say.log")" "worker http://127.0.0.1:8544, queries to ${RQ}.")"
fi
# A gateway.meta without the REDIRECT_QUERIES line and no unit file: status
# cannot tell whether there is a query endpoint, so its line for a worker that
# is not ready names the submissions only, as it does with one.
cp "$(META_P)" "$T/meta.unk"
cp "$(UNIT_P)" "$T/unit.unk"
grep -v '^REDIRECT_QUERIES=' "$T/meta.unk" > "$T/meta.unk.lacks"
cat "$T/meta.unk.lacks" > "$(META_P)"
rm -f "$(UNIT_P)"
: > "$T/not-ready"
: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
rm -f "$T/not-ready"
check "no query endpoint: status with no REDIRECT_QUERIES line and no unit reports both" "yes yes" \
    "$(has "$(cat "$T/say.log")" "lacks REDIRECT_QUERIES") $(has "$(cat "$T/say.log")" "The unit file telcoin-gateway.service is missing")"
check_has "no query endpoint: ... and says that submissions get 503, not every call" \
    "log The gateway's /ready is not 200: the worker at http://127.0.0.1:43180/health/workers is not accepting transactions (the node may be down or catching up); submissions get 503 until it is." \
    "$(cat "$T/say.log")"
cat "$T/meta.unk" > "$(META_P)"
cp "$T/unit.unk" "$(UNIT_P)"

# =============================================================================
# library: rollback (a host without a node)
# =============================================================================
host "$SA"
gin MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
before="$(snap)"
: > "$T/health-fails"
logs_reset
rc=0; gw_enable quiet || rc=$?
rm -f "$T/health-fails"
check_rc "rollback: a first enable whose /health never answers is rc 1" 1 "$rc"
check "rollback: the error names /health" yes "$(has "$GW_ERR" "GET /health")"
check "rollback: no unit is left" no "$(exists "$(UNIT_P)")"
check "rollback: no gateway.meta and no /etc/telcoin is left" "no no" "$(exists "$(META_P)") $(exists "$SA/etc/telcoin")"
check "rollback: the unit is not enabled and not running" "no no" "$(exists "$(sd)/enabled") $(exists "$(sd)/active")"
check "rollback: the tree is as before" "$before" "$(snap)"

rc=0; gw_enable quiet || rc=$?
check_rc "rollback: the same enable with /health answering" 0 "$rc"
unit_sum="$(fsum "$(UNIT_P)")"
meta_sum="$(fsum "$(META_P)")"
before="$(snap)"
gin MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org LISTEN_PORT=8700
: > "$T/health-fails"
rc=0; gw_enable quiet || rc=$?
rm -f "$T/health-fails"
check_rc "rollback: a change over an installation that never answers is rc 1" 1 "$rc"
check "rollback: the previous unit is back byte for byte" "$unit_sum" "$(fsum "$(UNIT_P)")"
check "rollback: the previous gateway.meta is back byte for byte" "$meta_sum" "$(fsum "$(META_P)")"
check "rollback: the tree is as before the change" "$before" "$(snap)"
check "rollback: the previous gateway is enabled and running again" "yes yes" "$(exists "$(sd)/enabled") $(exists "$(sd)/active")"

: > "$T/health-fails"
: > "$T/restore-fails"
rc=0; gw_enable quiet || rc=$?
rm -f "$T/health-fails" "$T/restore-fails"
check_rc "rollback: a put-back that fails is rc 2" 2 "$rc"
check "rollback: a failed put-back says so" yes "$(has "$GW_ERR" "putting the previous state back failed too")"
gin MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
rc=0; gw_enable quiet || rc=$?
check "rollback: an enable after a failed put-back repairs it" "0 ${unit_sum}" "${rc} $(fsum "$(UNIT_P)")"

# =============================================================================
# library: remove (the node host, front caddy)
# =============================================================================
host "$NODE"
logs_reset
rc=0; gw_remove quiet || rc=$?
check_rc "remove: rc 0" 0 "$rc"
check "remove: applied removed" "removed" "$GW_APPLIED"
check "remove: the unit and /etc/telcoin/gateway are gone" "no no" "$(exists "$(UNIT_P)") $(exists "$NODE/etc/telcoin/gateway")"
check "remove: the container is removed" "1" "$(grep -c '^rm -f telcoin-gateway$' "$T/docker.log")"
check "remove: the unit is neither enabled nor running" "no no" "$(exists "$(sd)/enabled") $(exists "$(sd)/active")"
check "remove: Caddy gateway-disable runs with front caddy" "--json --phase gateway-disable" "$(cat "$T/caddy.log")"
check "remove: .node-meta untouched" "$NMETA_SUM" "$(fsum "$NMETA")"
logs_reset
rc=0; gw_remove quiet || rc=$?
check "remove: nothing installed is rc 0 and applies nothing" "0 " "${rc} ${GW_APPLIED}"
check "remove: nothing installed calls no Caddy phase" "" "$(cat "$T/caddy.log")"
gin MODE=same-host DOMAIN=gw.example.org
before="$(snap)"
: > "$T/caddy-fails"
rc=0; gw_enable quiet || rc=$?
rm -f "$T/caddy-fails"
check_rc "rollback: a first enable whose Caddy phase fails is rc 1" 1 "$rc"
check "rollback: a failed Caddy phase leaves no unit, no meta, nothing enabled or running" "no no no no" \
    "$(exists "$(UNIT_P)") $(exists "$(META_P)") $(exists "$(sd)/enabled") $(exists "$(sd)/active")"
check "rollback: a failed Caddy phase leaves the tree as before" "$before" "$(snap)"

check_lacks "library: the node's unit never reaches systemctl" "telcoin.service" "$(cat "$T/systemctl.all")"
check "library: systemctl never names the node service" "0" \
    "$(grep -cE '(^| )telcoin( |$)' "$T/systemctl.all")"

# =============================================================================
# script: setup-gateway.sh (a copy beside a lib/common.sh that sources the real
# one, then the stand-ins; SGT_OLDLIB=1 drops gw_status and gw_refresh,
# SGT_OLDLIB=routing drops gw_routing_text alone)
# =============================================================================
cp "$TN_TEST_REPO/setup-gateway.sh" "$T/sg/setup-gateway.sh"
cp "$T/install-caddy.sh" "$T/sg/install-caddy.sh"
{
    printf 'source %q\n' "$TN_TEST_REPO/lib/common.sh"
    printf 'source %q\n' "$T/standins.sh"
    printf '%s\n' 'if [[ "${SGT_OLDLIB:-}" == routing ]]; then unset -f gw_routing_text; elif [[ -n "${SGT_OLDLIB:-}" ]]; then unset -f gw_status gw_refresh; fi'
} > "$T/sg/lib/common.sh"
SGS="$T/sg/setup-gateway.sh"
# sg [K=V... --] ARGS... -- run the copy without a terminal: RC, OUT (stdout), ERR
# (stderr), NDONE (done lines on stdout) and DONE (the last one).
sg() {
    local n=0 a
    for a in "$@"; do
        [[ "$a" == "--" ]] && break
        n=$((n + 1))
    done
    RC=0
    if [[ $n -lt $# ]]; then
        env PATH="$T/sgbin:$PATH" "${@:1:$n}" bash "$SGS" "${@:$((n + 2))}" < /dev/null > "$T/so" 2> "$T/se" || RC=$?
    else
        env PATH="$T/sgbin:$PATH" bash "$SGS" "$@" < /dev/null > "$T/so" 2> "$T/se" || RC=$?
    fi
    OUT="$(cat "$T/so")"
    ERR="$(cat "$T/se")"
    NDONE="$(grep -c '^{"event":"done"' "$T/so")"
    DONE="$(grep '^{"event":"done"' "$T/so" | tail -n 1)"
}
nonjson() { grep -vc '^{"event":"' "$T/so"; }
# jparse LINE -- one "key<TAB>type<TAB>raw value" line per member of a flat JSON
# object (strings, booleans, null, numbers, arrays of strings).
jparse() {
    local s="$1" k t v re_k re_s re_n
    re_k='^[,{]"([a-z_]+)":(.*)$'
    re_s='^("([^"\\]|\\.)*")(.*)$'
    re_n='^([0-9]+)(.*)$'
    s="${s%\}}"
    while [[ "$s" =~ $re_k ]]; do
        k="${BASH_REMATCH[1]}"
        s="${BASH_REMATCH[2]}"
        case "$s" in
            \"*) [[ "$s" =~ $re_s ]] || break; t=str; v="${BASH_REMATCH[1]}"; s="${BASH_REMATCH[3]}" ;;
            true*) t=bool; v=true; s="${s#true}" ;;
            false*) t=bool; v=false; s="${s#false}" ;;
            null*) t=null; v=null; s="${s#null}" ;;
            \[*) t=arr; v="${s%%]*}]"; s="${s#*]}" ;;
            [0-9]*) [[ "$s" =~ $re_n ]] || break; t=num; v="${BASH_REMATCH[1]}"; s="${BASH_REMATCH[2]}" ;;
            *) break ;;
        esac
        printf '%s\t%s\t%s\n' "$k" "$t" "$v"
    done
}
jshape() { jparse "$1" | awk -F'\t' '{ printf "%s%s:%s", (NR > 1 ? " " : ""), $1, $2 }'; }
jval() { jparse "$2" | awk -F'\t' -v k="$1" '$1 == k && !f { print $3; f = 1 }'; }
# shape_ok NETWORK STRINGS CADDY_BLOCK DOMAIN -- contract 3.2's success line, by type.
shape_ok() {
    printf '%s' "event:str ok:bool applied:arr network:$1 installed:bool enabled:bool active:bool mode:$2 front:$2 domain:$4 image:$2 image_held:bool listen:$2 probe:$2 metrics:$2 upstream_rpc:$2 upstream_readiness:$2 redirect_queries:$2 health:bool ready:bool ready_any:bool caddy_block:$3 issues:num msg:str"
}
FAIL_SHAPE="event:str ok:bool msg:str"
# argfail NAME NEEDLE ARGS... -- a command line refused before anything runs, with
# --json (one done line, JSON only, names NEEDLE, ends "Nothing was changed.") and
# without (exit 1, no done line); the tree unchanged.
argfail() {
    local name="$1" needle="$2" before
    shift 2
    before="$(snap)"
    sg --json "$@"
    check_rc "script: ${name} (--json) exits 1" 1 "$RC"
    check "script: ${name} (--json) prints exactly one done line" 1 "$NDONE"
    check "script: ${name} (--json) prints JSON events only" 0 "$(nonjson)"
    check "script: ${name} (--json) ends with the failure shape" "$FAIL_SHAPE" "$(jshape "$DONE")"
    check "script: ${name} (--json) names why and ends Nothing was changed." "yes yes" \
        "$(has "$DONE" "$needle") $(has "$DONE" 'Nothing was changed."}')"
    sg "$@"
    check "script: ${name} (plain) exits 1 with no done line and says why" "1 0 yes" \
        "${RC} ${NDONE} $(has "${ERR}${OUT}" "$needle")"
    check "script: ${name} leaves the tree unchanged" "$before" "$(snap)"
}

host "$NODE"
sg --help
check "script: --help exits 0 and prints the usage" "0 yes" "${RC} $(has "$OUT" "setup-gateway.sh --enable")"
sg --json --help
check "script: --help with --json prints the usage and no done line" "0 0 yes" "${RC} ${NDONE} $(has "$OUT" "setup-gateway.sh --status")"
sg
check "script: no argument prints the usage and exits 0" "0 yes" "${RC} $(has "$OUT" "setup-gateway.sh --refresh")"
sg --yes
check "script: no action without --json prints the usage and exits 0" "0 0 yes" "${RC} ${NDONE} $(has "$OUT" "setup-gateway.sh --remove")"
sg --json
check_rc "script: no action with --json exits 1" 1 "$RC"
check "script: no action with --json prints exactly one done line, the failure shape" "1 ${FAIL_SHAPE}" "${NDONE} $(jshape "$DONE")"
check "script: no action with --json says one action is needed" yes "$(has "$DONE" "needs one action")"
argfail "two actions" "Give one action" --enable --status
argfail "an unknown argument" "Unknown argument: --bogus" --status --bogus
argfail "an unknown argument with a value" "Unknown argument: --bogus" --status --bogus=x
argfail "a missing value" "--mode needs a value" --enable --mode
argfail "an empty --flag=value" "--mode needs a value" --enable --mode=
argfail "a flag outside its action" "--domain goes with --enable" --status --domain gw.example.org
argfail "--image with --remove" "--image goes with --enable or --refresh" --remove --image "$IMG"
argfail "--yes with --status" "--yes goes with" --status --yes
argfail "a mode outside its words" "--mode takes same-host or standalone" --enable --mode both
argfail "a bad --rate-limit-submissions" "--rate-limit-submissions takes a whole number" --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --rate-limit-submissions abc --yes
argfail "a front outside its words" "--front takes caddy or none" --enable --front nginx
argfail "a network outside its words" "--network takes devnet, testnet or mainnet" --enable --network devnet2
argfail "a port with a leading zero" "takes a port number" --enable --listen-port 08655
argfail "an image tag" "a tag is refused" --enable --image "${IMG%@*}:latest"
argfail "--no-redirect-queries with --status" "--no-redirect-queries goes with --enable" --no-redirect-queries --status
argfail "--no-redirect-queries with a value" "--no-redirect-queries takes no value" --enable --no-redirect-queries=x

# --status, nothing installed: the success shape with null strings.
sg --json --status
check "script: --status with nothing installed exits 0 with one done line, JSON only" "0 1 0" "${RC} ${NDONE} $(nonjson)"
check "script: the not-installed done line has contract 3.2's fields and types" "$(shape_ok str null null null)" "$(jshape "$DONE")"
check "script: the not-installed done line, the values" "true [] \"devnet\" false 0" \
    "$(jval ok "$DONE") $(jval applied "$DONE") $(jval network "$DONE") $(jval installed "$DONE") $(jval issues "$DONE")"

# --enable on the node host, then the same again.
: > "$T/baseline.log"
sg --json --enable --mode same-host --domain=gw.example.org --image "$IMG" --redirect-queries "$RQ"
check "script: --enable same-host exits 0 with one done line, JSON only" "0 1 0" "${RC} ${NDONE} $(nonjson)"
check "script: the enable done line has contract 3.2's fields and types" "$(shape_ok str str bool str)" "$(jshape "$DONE")"
check "script: the enable done line, applied" '["gateway:enabled","gateway:caddy"]' "$(jval applied "$DONE")"
check "script: the enable done line, the values" "\"devnet\" true true true \"127.0.0.1:8655\" true true 0" \
    "$(jval network "$DONE") $(jval installed "$DONE") $(jval enabled "$DONE") $(jval active "$DONE") $(jval listen "$DONE") $(jval health "$DONE") $(jval caddy_block "$DONE") $(jval issues "$DONE")"
check "script: --enable refreshes the host baseline after a change" yes "$([[ -s "$T/baseline.log" ]] && echo yes || echo no)"
before="$(snap)"
sg --json --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --network devnet
check "script: the same --enable (with the node's --network) applies nothing" "0 1 []" "${RC} ${NDONE} $(jval applied "$DONE")"
check "script: the same --enable says nothing had to change" yes "$(has "$DONE" "nothing had to change")"
check "script: the same --enable writes nothing" "$before" "$(snap)"
sg --json --refresh
check "script: --refresh with nothing new applies nothing" "0 1 []" "${RC} ${NDONE} $(jval applied "$DONE")"
sg --json --refresh --image "$IMG2" --yes
check "script: --refresh --image applies gateway:refreshed" "0 1 [\"gateway:refreshed\"] \"${IMG2}\"" \
    "${RC} ${NDONE} $(jval applied "$DONE") $(jval image "$DONE")"
sg --json --refresh --image "$IMG"
check_rc "script: --refresh back to the first image" 0 "$RC"

# Refusals and exits.
sg --json --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --network testnet
check "script: --network other than the node's is refused (exit 1, one done line)" "1 1 yes" \
    "${RC} ${NDONE} $(has "$DONE" "differs from the node")"
sg --json --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --redirect-queries "$RQ"
check "script: a library refusal exits 1 with one done line" "1 1 ${FAIL_SHAPE}" "${RC} ${NDONE} $(jshape "$DONE")"
check "script: a library refusal names it and ends Nothing was changed." "yes yes" \
    "$(has "$DONE" "this host runs one") $(has "$DONE" 'Nothing was changed."}')"
sg SGT_UID=1000 -- --json --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ"
check "script: --enable without root exits 1 with one done line" "1 1 yes" "${RC} ${NDONE} $(has "$DONE" "as root")"
if [[ "$(id -u)" == 0 ]]; then
    skip "script: --status without root" "root reads a 0000 file; run as a user to cover it"
else
    chmod 0000 "$(META_P)"
    sg SGT_UID=1000 -- --json --status
    chmod 0600 "$(META_P)"
    check "script: --status without root and an unreadable gateway.meta exits 0, one done line" "0 1" "${RC} ${NDONE}"
    check "script: --status without root still sees the installation" "true \"devnet\" \"same-host\"" \
        "$(jval installed "$DONE") $(jval network "$DONE") $(jval mode "$DONE")"
fi

# Consent: plain mode asks; no terminal and no --yes is a refusal.
before="$(snap)"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --listen-port 8700
check "script: plain --enable without a terminal or --yes is refused" "1 yes" "${RC} $(has "${ERR}${OUT}" "needs your consent")"
check "script: the refused consent changes nothing" "$before" "$(snap)"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --listen-port 8700 --yes
check "script: plain --enable with --yes applies the change" "0 yes" "${RC} $(has "$(cat "$(UNIT_P)")" "--listen-addr 127.0.0.1:8700 ")"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --yes
check_rc "script: plain --enable --yes back to the default ports" 0 "$RC"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --rate-limit-submissions=500 --yes
check "script: --rate-limit-submissions=500 reaches the unit and gateway.meta" "0 yes 500" \
    "${RC} $(has "$(cat "$(UNIT_P)")" "--rate-limit-submissions 500 ") $(tn_gateway_meta_get RATE_LIMIT_SUBMISSIONS)"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --yes
check "script: plain --enable --yes back to the default reservation" "0 300" "${RC} $(tn_gateway_meta_get RATE_LIMIT_SUBMISSIONS)"
sg --remove
check "script: plain --remove of an installation without --yes is refused" "1 yes yes" \
    "${RC} $(has "${ERR}${OUT}" "needs your consent") $(exists "$(UNIT_P)")"
sg --json --remove
check "script: --remove --json removes it" "0 1 [\"gateway:removed\"] false" \
    "${RC} ${NDONE} $(jval applied "$DONE") $(jval installed "$DONE")"
sg --remove
check "script: plain --remove with nothing installed asks nothing and exits 0" 0 "$RC"

# --no-redirect-queries on the node host, nothing installed: with a URL too it is
# refused; alone it enables, with the warning before the change (a warn event
# with --json, a warning line without), and redirect_queries is null.
NOQ_SHAPE="$(shape_ok str str bool str)"
NOQ_SHAPE="${NOQ_SHAPE/redirect_queries:str/redirect_queries:null}"
before="$(snap)"
sg --json --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --no-redirect-queries --yes
check "script: --redirect-queries and --no-redirect-queries (--json) exit 1 with one done line, the failure shape" \
    "1 1 ${FAIL_SHAPE}" "${RC} ${NDONE} $(jshape "$DONE")"
check "script: --redirect-queries and --no-redirect-queries (--json) say not both and end Nothing was changed." "yes yes" \
    "$(has "$DONE" "or --no-redirect-queries, not both") $(has "$DONE" 'Nothing was changed."}')"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --no-redirect-queries --redirect-queries "$RQ" --yes
check "script: --no-redirect-queries and --redirect-queries (plain) exit 1, say not both and Nothing was changed." "1 yes yes" \
    "${RC} $(has "${ERR}${OUT}" "or --no-redirect-queries, not both") $(has "${ERR}${OUT}" "Nothing was changed.")"
check "script: --redirect-queries and --no-redirect-queries leave the tree unchanged" "$before" "$(snap)"
sg --json --enable --mode same-host --domain gw.example.org --image "$IMG" --no-redirect-queries --yes
check "script: --enable --no-redirect-queries --yes --json exits 0 with one done line, JSON only" "0 1 0" "${RC} ${NDONE} $(nonjson)"
check "script: --no-redirect-queries (--json): a warn event carries the warning" yes \
    "$(has "$(grep '^{"event":"warn"' "$T/so")" "\"msg\":\"The worker gateway answers JSON-RPC from anyone on the internet at https://gw.example.org/, through this host's Caddy. ${NOQ_WARN} There is no auth")"
check "script: --no-redirect-queries (--json): the done line has redirect_queries null, the rest as contract 3.2" \
    "$NOQ_SHAPE" "$(jshape "$DONE")"
check "script: --no-redirect-queries (--json): the done line, the values" "[\"gateway:enabled\",\"gateway:caddy\"] true null 0" \
    "$(jval applied "$DONE") $(jval installed "$DONE") $(jval redirect_queries "$DONE") $(jval issues "$DONE")"
check "script: --no-redirect-queries: the unit has no --redirect-queries" \
    "$(want_unit same-host caddy "$IMG" "$ARGS_SH_CADDY_NOQ")" "$(cat "$(UNIT_P)")"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --no-redirect-queries --yes
check "script: plain --enable --no-redirect-queries --yes exits 0 and prints the warning" "0 yes" \
    "${RC} $(has "${OUT}${ERR}" "$NOQ_WARN")"
sg --json --status
check "script: --status --json with no query endpoint exits 0 with one done line" "0 1" "${RC} ${NDONE}"
check "script: --status --json with no query endpoint: redirect_queries null, the rest as contract 3.2" \
    "$NOQ_SHAPE" "$(jshape "$DONE")"
check "script: --status --json with no query endpoint: installed, redirect_queries null, no issue" "true null 0" \
    "$(jval installed "$DONE") $(jval redirect_queries "$DONE") $(jval issues "$DONE")"
# The controls: with --redirect-queries the summary says where every other call
# goes, never the warning, and redirect_queries is the URL.
sg --json --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ"
check "script, control: --enable --redirect-queries (--json) exits 0, its warn event names the URL" "0 yes" \
    "${RC} $(has "$(grep '^{"event":"warn"' "$T/so")" "every other call is proxied to ${RQ}.")"
check_lacks "script, control: --enable --redirect-queries (--json) has no no-redirect warning" "No query is redirected" "$(cat "$T/so")"
check "script, control: --enable --redirect-queries (--json): redirect_queries is the URL" "\"${RQ}\"" "$(jval redirect_queries "$DONE")"
sg --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --yes
check "script, control: plain --enable --redirect-queries --yes exits 0 and names the URL" "0 yes" \
    "${RC} $(has "${OUT}${ERR}" "every other call is proxied to ${RQ}.")"
check_lacks "script, control: plain --enable --redirect-queries has no no-redirect warning" "No query is redirected" "${OUT}${ERR}"
# The inputs come from the command line only: GW_IN_NO_REDIRECT=1 in the
# environment does not turn a run with --redirect-queries into "not both".
sg GW_IN_NO_REDIRECT=1 -- --json --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ"
check "script: GW_IN_NO_REDIRECT=1 in the environment does not reach the run" "0 \"${RQ}\"" \
    "${RC} $(jval redirect_queries "$DONE")"
sg --json --remove
check "script: --remove after the --no-redirect-queries cases" "0 1 false" "${RC} ${NDONE} $(jval installed "$DONE")"

# A host without a node: --network is required; front none; exit 3; exit 143.
host "$SA"
sg --json --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --redirect-queries "$RQ"
check "script: no --network on a host without a node is refused" "1 1 yes" "${RC} ${NDONE} $(has "$DONE" "give --network")"
sg --json --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --redirect-queries "$RQ" --network devnet
check "script: standalone + none with --network exits 0 with one done line" "0 1 0" "${RC} ${NDONE} $(nonjson)"
check "script: the front none done line has domain and caddy_block null" "$(shape_ok str str null null)" "$(jshape "$DONE")"
rc=0; gw_status quiet || rc=$?
check "status: front none leaves GW_ST_CADDY_BLOCK empty (A-1(a))" "0 none " "${rc} ${GW_ST_FRONT} ${GW_ST_CADDY_BLOCK}"
sg --json --status
check "script: --status on a host without a node takes the network from gateway.meta" "0 \"devnet\" \"standalone\"" \
    "${RC} $(jval network "$DONE") $(jval mode "$DONE")"
: > "$T/health-fails"
: > "$T/restore-fails"
sg --json --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --redirect-queries "$RQ" --network devnet --listen-port 8700
rm -f "$T/health-fails" "$T/restore-fails"
check "script: a failed put-back exits 3 with one done line, the failure shape" "3 1 ${FAIL_SHAPE}" "${RC} ${NDONE} $(jshape "$DONE")"
sg --json --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --redirect-queries "$RQ" --network devnet
check_rc "script: --enable repairs a failed put-back" 0 "$RC"
if [[ "$(id -u)" == 0 ]]; then
    skip "script: --status without root on a host without a node" "root reads a 0000 file; run as a user to cover it"
else
    chmod 0000 "$(META_P)"
    sg SGT_UID=1000 -- --json --status
    chmod 0600 "$(META_P)"
    check "script: --status without root on a host without a node (gateway.meta unreadable) exits 0, installed" \
        "0 1 true \"standalone\"" "${RC} ${NDONE} $(jval installed "$DONE") $(jval mode "$DONE")"
fi
sg SGT_OLDLIB=1 -- --json --status
check "script: an older library exits 2 with one done line" "2 1" "${RC} ${NDONE}"
check "script: the older-library done line carries error" "event:str ok:bool error:str msg:str" "$(jshape "$DONE")"
check "script: the older-library done line names update-scripts.sh" yes "$(has "$DONE" "update-scripts.sh")"
sg SGT_OLDLIB=1 -- --status
check "script: an older library without --json exits 2 and names update-scripts.sh" "2 yes" "${RC} $(has "${ERR}${OUT}" "update-scripts.sh")"
check "script: the older library (SGT_OLDLIB=1) lacks gw_refresh and gw_status, not gw_routing_text" "yes no" \
    "$(has "${ERR}${OUT}" "(it lacks gw_refresh, gw_status)") $(has "${ERR}${OUT}" "gw_routing_text")"
# A library that has everything but gw_routing_text (what --enable now prints).
before="$(snap)"
sg SGT_OLDLIB=routing -- --json --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --no-redirect-queries --network devnet
check "script: a library without gw_routing_text exits 2 with one done line" "2 1" "${RC} ${NDONE}"
check "script: ... the done line names gw_routing_text alone and update-scripts.sh" "yes yes" \
    "$(has "$DONE" "lib/gateway.sh is older than this script (it lacks gw_routing_text)") $(has "$DONE" "update-scripts.sh")"
sg SGT_OLDLIB=routing -- --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --no-redirect-queries --network devnet --yes
check "script: a library without gw_routing_text (plain) exits 2, names it and update-scripts.sh" "2 yes yes" \
    "${RC} $(has "${ERR}${OUT}" "lib/gateway.sh is older than this script (it lacks gw_routing_text)") $(has "${ERR}${OUT}" "update-scripts.sh")"
check "script: a library without gw_routing_text changes nothing" "$before" "$(snap)"
: > "$T/selfkill"
sg --json --enable --mode standalone --upstream 10.0.0.12 --front none --image "$IMG" --redirect-queries "$RQ" --network devnet --listen-port 8701
rm -f "$T/selfkill"
check "script: SIGTERM during --enable exits 143 with exactly one done line" "143 1 ${FAIL_SHAPE}" "${RC} ${NDONE} $(jshape "$DONE")"
sg --json --remove
check "script: --remove after an interrupted --enable" "0 1" "${RC} ${NDONE}"

# =============================================================================
# review R1b fixes: value checks, the --help time limit, the network check (M1),
# the pin move (M2), the status after a change and the extra file on --remove
# =============================================================================
host "$NODE"
LONGIMG="localhost:5000/worker-gateway@sha256:$(printf '%064d' 0 | tr 0 a)"
refuse "a redirect port above 65535" "a port 1-65535" MODE=same-host DOMAIN=gw.example.org REDIRECT=http://q.example.org:99999
refuse "a redirect host of dashes" "--redirect-queries must be" MODE=same-host DOMAIN=gw.example.org REDIRECT=http://-
refuse "a redirect host of dots" "--redirect-queries must be" MODE=same-host DOMAIN=gw.example.org REDIRECT=http://...
refuse "an IPv4 address as --domain" "is not a hostname" MODE=same-host DOMAIN=1.2.3.4
refuse "a redirect at the node's own RPC" "the worker's own RPC" MODE=same-host DOMAIN=gw.example.org REDIRECT=http://127.0.0.1:8544
refuse "a redirect at the node's readiness port" "the worker's readiness port" MODE=same-host DOMAIN=gw.example.org REDIRECT=http://localhost:43180/
refuse "a redirect at the gateway itself" "this gateway itself" MODE=same-host DOMAIN=gw.example.org REDIRECT=http://127.0.0.1:8655
refuse "an image with a registry port" "registry host:port" MODE=same-host DOMAIN=gw.example.org IMAGE="$LONGIMG"
gin MODE=same-host DOMAIN=gw.example.org REDIRECT=https://q.example.org:8545/rpc
rc=0; gw_validate_inputs quiet || rc=$?
check_rc "value checks: a redirect with a valid port and path still validates" 0 "$rc"

: > "$T/timeout.log"
: > "$T/help-hangs"
rc=0; gw_image_probe "$IMG" quiet || rc=$?
rm -f "$T/help-hangs"
check "--help probe: a probe that times out is refused and says so" "1 yes" "${rc} $(has "$GW_ERR" "within 60 s")"
check "--help probe: it runs under timeout 60" yes "$(grep -q '^60 docker run ' "$T/timeout.log" && echo yes || echo no)"

# The status after a change says nothing in plain mode, and the host baseline
# is refreshed once per change.
: > "$T/baseline.log"
sg --json --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ"
check "after a change: one --enable refreshes the host baseline once" "0 1" "${RC} $(grep -c baseline "$T/baseline.log")"
sg --yes --enable --mode same-host --domain gw.example.org --image "$IMG" --redirect-queries "$RQ" --listen-port 8702
check "after a change: plain --enable prints no status lines after it" "0 no" "${RC} $(has "${OUT}${ERR}" "Worker gateway: same-host")"

# M1 on a node host: gateway.meta NETWORK must be the node's.
sed 's/^NETWORK=devnet$/NETWORK=testnet/' "$(META_P)" > "$T/m.edit" && cat "$T/m.edit" > "$(META_P)"
before="$(snap)"
logs_reset
rc=0; GW_IN_IMAGE=""; gw_refresh quiet || rc=$?
check "M1 node host: --refresh with gateway.meta NETWORK not the node's is refused" "1 yes" "${rc} $(has "$GW_ERR" "says NETWORK=testnet and the node on this host runs devnet")"
check "M1 node host: refused refresh, the tree is byte-identical, nothing restarted" "$before " "$(snap) $(sys_changes)"
: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
check "M1 node host: status counts it as an issue" "yes yes" "$([[ "$rc" -ge 1 ]] && echo yes) $(has "$(cat "$T/say.log")" "says NETWORK=testnet and the node on this host runs devnet")"
sed 's/^NETWORK=testnet$/NETWORK=devnet/' "$(META_P)" > "$T/m.edit" && cat "$T/m.edit" > "$(META_P)"
rc=0; gw_status quiet || rc=$?
check_rc "M1 node host: with the node's network again, no issue" 0 "$rc"

# M1 on a host without a node: the upstream's eth_chainId, when it answers.
chain() { _GW_CHAIN_KEY=""; rm -f "$T/chain-id"; if [[ -n "${1:-}" ]]; then printf '%s' "$1" > "$T/chain-id"; fi; }
host "$SA"
chain 0x2db
: > "$T/curl.args"
gin MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
before="$(snap)"
logs_reset
rc=0; gw_enable quiet || rc=$?
check "M1 no node: --enable devnet with the upstream on the mainnet chain is refused, naming both" "1 yes yes" \
    "${rc} $(has "$GW_ERR" "chain 731 (mainnet)") $(has "$GW_ERR" "the network given is devnet")"
check "M1 no node: refused, the tree is byte-identical, no change, no docker run" "$before  0" "$(snap) $(sys_changes) $(docker_runs)"
check "M1 no node: one eth_chainId POST, to the upstream, no proxy, no redirect, 3 s" "1 yes yes" \
    "$(grep -c eth_chainId "$T/curl.args") $(has "$(grep eth_chainId "$T/curl.args")" "-q -sS --noproxy * --proto =http --max-redirs 0 --connect-timeout 2 --max-time 3") $(has "$(grep eth_chainId "$T/curl.args")" " http://10.0.0.12:8545/")"
chain ""
: > "$T/say.log"
rc=0; gw_enable quiet || rc=$?
check_rc "M1 no node: an upstream that does not answer: --enable goes on" 0 "$rc"
check "M1 no node: ... with a warning that the network could not be confirmed" yes "$(has "$(cat "$T/say.log")" "warn The network could not be confirmed")"
chain 0x2db
: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
check "M1 no node: status counts an upstream on another chain, naming both" "1 yes" \
    "${rc} $(has "$(cat "$T/say.log")" "says NETWORK=devnet but the upstream http://10.0.0.12:8545 is on chain 731 (mainnet)")"
before="$(snap)"
logs_reset
GW_IN_IMAGE=""
rc=0; gw_refresh quiet || rc=$?
check "M1 no node: --refresh with the upstream on another chain is refused" "1 yes" "${rc} $(has "$GW_ERR" "chain 731 (mainnet)")"
check "M1 no node: refused refresh, the tree is byte-identical, nothing restarted" "$before " "$(snap) $(sys_changes)"
chain 0x7e1d
rc=0; gw_status quiet || rc=$?
check_rc "M1 no node: an upstream on a devnet chain fits devnet" 0 "$rc"
# 487, the mainnet id before #1716, is a devnet genesis id upstream now.
chain 0x1e7
: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
check "M1 no node: an upstream on chain 487 (the old mainnet id) fits devnet" "0 no" \
    "${rc} $(has "$(cat "$T/say.log")" "(mainnet)")"

# M2: a scripts release that changes the pin.
gw_remove quiet
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_TESTNET_IMAGE_PIN="$PIMG" GW_TESTNET_PIN_RELEASE="$PREL_T"
chain 0x7e1
gin MODE=standalone NETWORK=testnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org IMAGE=
rc=0; gw_enable quiet || rc=$?
check_rc "M2: testnet with pin A enables" 0 "$rc"
GW_TESTNET_IMAGE_PIN="$PIMG2" GW_TESTNET_PIN_RELEASE="v0.18.1-adiri"
: > "$T/say.log"
rc=0; gw_status quiet || rc=$?
check "M2: once the release pins B, status counts the running image A as an issue" "1 yes" \
    "${rc} $(has "$(cat "$T/say.log")" "runs an image this scripts release does not allow")"
GW_IN_IMAGE=""
: > "$T/say.log"
rc=0; gw_refresh quiet || rc=$?
check "M2: --refresh without --image moves to the new pin" "0 refreshed" "${rc} ${GW_APPLIED}"
check "M2: ... and says from which image to which" yes "$(has "$(cat "$T/say.log")" "from ${PIMG} to ${PIMG2}")"
check "M2: ... and from which telcoin-network release" yes "$(has "$(cat "$T/say.log")" "the image of telcoin-network v0.18.1-adiri")"
check "M2: the unit runs the new pin" yes "$(has "$(cat "$(UNIT_P)")" "--stop-timeout 60 ${PIMG2} ")"
check "M2: gateway.meta IMAGE is the new pin" "$PIMG2" "$(tn_gateway_meta_get IMAGE '')"
rc=0; gw_status quiet || rc=$?
check_rc "M2: status after the move: no issue" 0 "$rc"
GW_IN_IMAGE="$PIMG"
rc=0; gw_refresh quiet || rc=$?
check_rc "M2: --refresh --image with a digest other than the pin is still refused" 1 "$rc"
check "M2: ... because it is not the pin" yes \
    "$(has "$GW_ERR" "runs only the worker-gateway image this scripts release pins (${PIMG2}, from telcoin-network v0.18.1-adiri)")"
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_IN_IMAGE=""
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_TESTNET_IMAGE_PIN="" GW_TESTNET_PIN_RELEASE=""

# The query URL's chain (_gw_redirect_chain_check). query ID: the chain id the
# query URL ($RQ) answers ("" = no answer), and a new run for the warning that
# is said once a run. QREFUSE is the refusal of this scripts release, which
# enables mainnet; QW the warning of a release that does not (the copy with
# TN_MAINNET_ENABLED=0 below). reads counts the requests to the query URL since
# logs_reset.
query() { _GW_REDIRECT_WARNED=0; rm -f "$T/query-chain-id"; if [[ -n "${1:-}" ]]; then printf '%s\n' "$1" > "$T/query-chain-id"; fi; }
QW="The query URL ${RQ} (--redirect-queries) did not answer eth_chainId with chain 731 (mainnet). Going on only because this scripts release does not enable mainnet yet. The scripts release that enables mainnet refuses setup-gateway.sh --enable and --refresh until that URL answers chain 731."
QREFUSE="--redirect-queries must answer eth_chainId with chain 731; give a reachable read RPC for mainnet"
reads() { grep -cxF "$RQ" "$T/curl.log"; }
# Off mainnet the query URL is never asked, even when it would answer.
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_TESTNET_IMAGE_PIN="$PIMG" GW_TESTNET_PIN_RELEASE="$PREL_T"
query 0x7e1
for qnet in testnet devnet; do
    if [[ "$qnet" == testnet ]]; then
        chain 0x7e1
        gin MODE=standalone NETWORK=testnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org IMAGE=
    else
        chain 0x1e7
        gin MODE=standalone NETWORK=devnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org
    fi
    logs_reset
    rc=0; gw_enable quiet || rc=$?
    rc2=0; gw_refresh quiet || rc2=$?
    check "query URL, ${qnet}: --enable and --refresh go on and never ask the query URL" "0 0 0" "${rc} ${rc2} $(reads)"
    gw_remove quiet
done
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_TESTNET_IMAGE_PIN="" GW_TESTNET_PIN_RELEASE=""
# Mainnet: the mainnet pin PIMG from the mainnet release PREL_M.
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_MAINNET_IMAGE_PIN="$PIMG" GW_MAINNET_PIN_RELEASE="$PREL_M"
chain 0x2db
gin MODE=standalone NETWORK=mainnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org IMAGE=
# A query URL on another chain, or one that does not answer, is refused before
# anything on the host changes.
for qcase in "another chain:0x7e1" "no answer:"; do
    query "${qcase#*:}"
    before="$(snap)"
    logs_reset
    : > "$T/say.log"
    rc=0; gw_enable quiet || rc=$?
    check "query URL, ${qcase%%:*}: --enable is refused with the read RPC message" "1 ${QREFUSE}" "${rc} ${GW_ERR}"
    check "query URL, ${qcase%%:*}: ... after one request, and the host is unchanged" "1 $before  0" \
        "$(reads) $(snap) $(sys_changes) $(docker_runs)"
    check_lacks "query URL, ${qcase%%:*}: ... with no warning" "The query URL" "$(cat "$T/say.log")"
done
query 0x2db
: > "$T/say.log"
rc=0; gw_enable quiet || rc=$?
check "query URL: chain 731 passes, and the gateway is enabled with the mainnet pin" "0 yes" \
    "${rc} $(has "$(cat "$(UNIT_P)")" "--stop-timeout 60 ${PIMG} ")"
check_lacks "query URL: ... with no warning" "The query URL" "$(cat "$T/say.log")"
# A refresh that would move to a new pin. --refresh takes no --redirect-queries:
# the URL it asks is the stored one.
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_MAINNET_IMAGE_PIN="$PIMG2"
GW_IN_REDIRECT=""
query 0x7e1
before="$(snap)"
logs_reset
rc=0; gw_refresh quiet || rc=$?
check "query URL: --refresh with another chain is refused before it moves to a new pin" "1 ${QREFUSE}" "${rc} ${GW_ERR}"
check "query URL: ... and the gateway runs unchanged" "$before  0" "$(snap) $(sys_changes) $(docker_runs)"
query 0x2db
: > "$T/say.log"
rc=0; gw_refresh quiet || rc=$?
check "query URL: --refresh with chain 731 moves to the new pin" "0 refreshed yes" \
    "${rc} ${GW_APPLIED} $(has "$(cat "$(UNIT_P)")" "--stop-timeout 60 ${PIMG2} ")"
check_lacks "query URL: ... with no warning" "The query URL" "$(cat "$T/say.log")"
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_MAINNET_IMAGE_PIN="$PIMG"
gw_remove quiet
# With no query endpoint (--no-redirect-queries) there is no URL to ask: a
# mainnet --enable and --refresh ask nothing and are not refused, whatever the
# query URL would answer.
query 0x7e1
gin MODE=standalone NETWORK=mainnet UPSTREAM=10.0.0.12 DOMAIN=gw.example.org IMAGE= NO_REDIRECT=1 REDIRECT=
logs_reset
: > "$T/say.log"
rc=0; gw_enable quiet || rc=$?
rc2=0; gw_refresh quiet || rc2=$?
check "no query endpoint, mainnet: --enable and --refresh go on and ask no query URL" "0 0 0" "${rc} ${rc2} $(reads)"
check "no query endpoint, mainnet: the gateway runs the mainnet pin" yes "$(has "$(cat "$(UNIT_P)")" "--stop-timeout 60 ${PIMG} ")"
check_lacks "no query endpoint, mainnet: ... and nothing is said of a query URL" "The query URL" "$(cat "$T/say.log")"
gw_remove quiet
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_IN_NO_REDIRECT="" GW_IN_REDIRECT="$RQ"

# setup-gateway.sh --enable on mainnet with the pins it ships: a query URL on
# another chain is refused with the script's exit status and done line, and
# one on chain 731 enables.
QSG="--enable --mode standalone --upstream 10.0.0.12 --network mainnet --domain gw.example.org --redirect-queries ${RQ}"
query 0x7e1
before="$(snap)"
# shellcheck disable=SC2086  # QSG is a word list
sg --json $QSG
check "script, another chain (--json): exits 1 with one done line, the read RPC refusal" \
    "1 1 {\"event\":\"done\",\"ok\":false,\"msg\":\"${QREFUSE}. Nothing was changed.\"}" "${RC} ${NDONE} ${DONE}"
check_lacks "script, another chain: ... with no warning" "The query URL" "$OUT"
# shellcheck disable=SC2086
sg $QSG --yes
check "script, another chain (plain): exits 1, no done line, the read RPC refusal" "1 0" "${RC} ${NDONE}"
check_has "script, another chain: ... says the refusal" "  [ERROR] ${QREFUSE}. Nothing was changed." "${OUT}"$'\n'"${ERR}"
check "script, another chain: the refusals leave the tree unchanged" "$before" "$(snap)"
query 0x2db
# shellcheck disable=SC2086
sg --json $QSG
check "script, query URL on chain 731: --enable (--json) exits 0 with an ok done line" "0 1 true" "${RC} ${NDONE} $(jval ok "$DONE")"
check_lacks "script, query URL on chain 731: ... and no warning" "The query URL" "$OUT"
gw_remove quiet
query 0x7e1
sg --json --enable --mode standalone --upstream 10.0.0.12 --network mainnet --domain gw.example.org --no-redirect-queries
check "script, no query endpoint on mainnet (--json): exits 0 with an ok done line, redirect_queries null" "0 1 true null" \
    "${RC} ${NDONE} $(jval ok "$DONE") $(jval redirect_queries "$DONE")"
gw_remove quiet

# $T/off is a copy of lib/ with TN_MAINNET_ENABLED=0, standing for a scripts
# release that does not enable mainnet: there a query URL on another chain, or
# one that does not answer, is a warning said once a run, and the gateway goes
# on. Each case runs in a child bash, as this shell has the library loaded.
mkdir -p "$T/off"
cp -R "$TN_TEST_REPO/lib" "$T/off/lib"
sed 's/^readonly TN_MAINNET_ENABLED=1$/readonly TN_MAINNET_ENABLED=0/' "$TN_TEST_REPO/lib/common.sh" > "$T/off/lib/common.sh"
check "switch 0: the copy sets TN_MAINNET_ENABLED=0" yes \
    "$(grep -qx 'readonly TN_MAINNET_ENABLED=0' "$T/off/lib/common.sh" && echo yes || echo no)"
# off_gw PIN ACTION... -- in the switch-0 copy on this host: standalone mainnet,
# upstream 10.0.0.12, query URL $RQ (none for refresh, which asks the stored
# one), the mainnet pin PIN from PREL_M; gw_ACTION for each ACTION in one run
# (validate_inputs, enable or refresh), then the rc of each. What they say goes
# to say.log.
off_gw() {
    # shellcheck disable=SC2016
    "$BASH" -c 'source "$1/lib/common.sh" >/dev/null 2>&1; source "$2"; set +e
        quiet() { printf "%s %s\n" "$1" "$2" >> "$GWT_DIR/say.log"; }
        GW_CADDY_SCRIPT="$GWT_DIR/install-caddy.sh"
        GW_MAINNET_IMAGE_PIN="$3" GW_MAINNET_PIN_RELEASE="$4"
        GW_IN_MODE=standalone GW_IN_NETWORK=mainnet GW_IN_UPSTREAM=10.0.0.12
        GW_IN_DOMAIN=gw.example.org GW_IN_REDIRECT="$5"
        shift 5
        out=""
        for a in "$@"; do
            [ "$a" != refresh ] || GW_IN_REDIRECT=""
            rc=0; "gw_$a" quiet || rc=$?
            out="${out}${out:+ }${rc}"
        done
        printf "%s\n" "$out"' _ "$T/off" "$T/standins.sh" "$1" "$PREL_M" "$RQ" "${@:2}" 2>/dev/null
}
# setup-gateway.sh --enable validates twice (before consent, then under the
# lock), as here.
chain 0x2db
query 0x7e1
: > "$T/say.log"
OUT="$(off_gw "$PIMG" validate_inputs enable)"
check "switch 0: another chain is no refusal, and the gateway is enabled with the mainnet pin" "0 0 yes" \
    "${OUT} $(has "$(cat "$(UNIT_P)")" "--stop-timeout 60 ${PIMG} ")"
check "switch 0: another chain is a warning that names the URL, chain 731 and the release that refuses, once for two validations" \
    "warn ${QW}" "$(grep -F 'The query URL' "$T/say.log")"
gw_remove quiet
query ""
: > "$T/say.log"
OUT="$(off_gw "$PIMG" enable)"
check "switch 0: a query URL that does not answer is no refusal either" "0 yes" \
    "${OUT} $(has "$(cat "$(UNIT_P)")" "--stop-timeout 60 ${PIMG} ")"
check "switch 0: ... and gives the same warning" "warn ${QW}" "$(grep -F 'The query URL' "$T/say.log")"
query 0x7e1
: > "$T/say.log"
OUT="$(off_gw "$PIMG2" refresh)"
check "switch 0: --refresh with another chain goes on to the new pin" "0 yes" \
    "${OUT} $(has "$(cat "$(UNIT_P)")" "--stop-timeout 60 ${PIMG2} ")"
check "switch 0: ... and gives the warning once" "warn ${QW}" "$(grep -F 'The query URL' "$T/say.log")"
gw_remove quiet
# setup-gateway.sh beside the switch-0 copy ($T/sgoff): a query URL on another
# chain gives the warning once, and the exit status and last line of a run
# where it answers chain 731.
mkdir -p "$T/sgoff/lib"
cp "$TN_TEST_REPO/setup-gateway.sh" "$T/install-caddy.sh" "$T/sgoff/"
{
    printf 'source %q\n' "$T/off/lib/common.sh"
    printf 'source %q\n' "$T/standins.sh"
} > "$T/sgoff/lib/common.sh"
SGS="$T/sgoff/setup-gateway.sh"
query 0x2db
# shellcheck disable=SC2086
sg --json $QSG
QDONE="$DONE"
check "script, switch 0, chain 731: --enable (--json) exits 0 with an ok done line" "0 1 true" "${RC} ${NDONE} $(jval ok "$DONE")"
gw_remove quiet
query 0x7e1
# shellcheck disable=SC2086
sg --json $QSG
check "script, switch 0: another chain (--json) gives the exit status and done line of a chain 731 run" "0 ${QDONE}" "${RC} ${DONE}"
check "script, switch 0: ... and the warning once, as a warn event" "{\"event\":\"warn\",\"msg\":\"${QW}\"}" \
    "$(grep -F 'The query URL' "$T/so")"
gw_remove quiet
query 0x2db
# shellcheck disable=SC2086
sg $QSG --yes
QLAST="$(tail -n 1 "$T/so")"
gw_remove quiet
query 0x7e1
# shellcheck disable=SC2086
sg $QSG --yes
check "script, switch 0: another chain (plain) gives the exit status and last line of a chain 731 run" "0 ${QLAST}" \
    "${RC} $(tail -n 1 "$T/so")"
check "script, switch 0: ... and the warning once" "  [WARN] ${QW}" "$(grep -F 'The query URL' <<< "${OUT}"$'\n'"${ERR}")"
SGS="$T/sg/setup-gateway.sh"
query ""
# shellcheck disable=SC2034  # read by lib/gateway.sh
GW_MAINNET_IMAGE_PIN="" GW_MAINNET_PIN_RELEASE=""

# An extra file in /etc/telcoin/gateway: --remove removes the gateway, names the file.
printf 'note\n' > "$SA/etc/telcoin/gateway/NOTES"
: > "$T/say.log"
rc=0; gw_remove quiet || rc=$?
check "remove, extra file: rc 0, removed" "0 removed" "${rc} ${GW_APPLIED}"
check "remove, extra file: the file stays and is named" "yes yes" "$(exists "$SA/etc/telcoin/gateway/NOTES") $(has "$(cat "$T/say.log")" "(NOTES)")"
check "remove, extra file: gateway.meta and the unit are gone" "no no" "$(exists "$(META_P)") $(exists "$(UNIT_P)")"
rc=0; gw_remove quiet || rc=$?
check "remove, extra file: a second --remove has nothing to remove" "0 " "${rc} ${GW_APPLIED}"
rm -rf "$SA/etc/telcoin/gateway"
chain ""

check_lacks "script: the node's unit never reaches systemctl" "telcoin.service" "$(cat "$T/systemctl.all")"


finish
