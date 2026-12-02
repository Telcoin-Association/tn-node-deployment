#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
#
# helper_test.sh -- tests for ui/telcoin-ui-helper.sh (helper API 2).
#
#   /bin/bash ui/tests/helper_test.sh     # macOS bash 3.2
#   bash ui/tests/helper_test.sh          # bash 5
#
# No network, no root, no sudo; everything happens in one temp dir. The test
# sources the helper (sourcing must not run a subcommand), points the helper's
# path variables at a fake node tree, replaces the engine scripts with fakes
# that record their argv, and puts recording shims for systemctl, journalctl and
# docker first on PATH. Each call runs the helper's main in a subshell under
# set -euo pipefail, as the executed helper does. Exits 1 on any failure and
# prints expected (<) against actual (>) for each one.
#
set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER_SRC="${TEST_DIR}/../telcoin-ui-helper.sh"

CHECKS=0
FAILS=0

# macOS sets TMPDIR with a trailing slash; strip it so no path holds "//".
TMP_BASE="${TMPDIR:-/tmp}"
T="$(mktemp -d "${TMP_BASE%/}/helper_test.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

# check <name> <expected> <actual>
check() {
    CHECKS=$((CHECKS + 1))
    if [[ "$2" == "$3" ]]; then
        printf 'ok    %s\n' "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      expected (<) vs actual (>):\n' "$1"
    printf '%s\n' "$2" > "$T/expected"
    printf '%s\n' "$3" > "$T/actual"
    diff "$T/expected" "$T/actual" | sed 's/^/      /'
    return 1
}

# check_has <name> <line> <text> -- <text> contains <line> as a whole line.
check_has() {
    CHECKS=$((CHECKS + 1))
    if printf '%s\n' "$3" | grep -qxF -- "$2"; then
        printf 'ok    %s\n' "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      missing line: %s\n      in:\n' "$1" "$2"
    printf '%s\n' "$3" | sed 's/^/        /'
    return 1
}

# check_lacks <name> <string> <text> -- <string> appears nowhere in <text>.
check_lacks() {
    CHECKS=$((CHECKS + 1))
    if ! printf '%s\n' "$3" | grep -qF -- "$2"; then
        printf 'ok    %s\n' "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      unexpected: %s\n      in:\n' "$1" "$2"
    printf '%s\n' "$3" | sed 's/^/        /'
    return 1
}

# ---- Sourcing runs nothing ----------------------------------------------------
# If main ran, `helper-version` would print 2, and a call without arguments would
# die with "unknown subcommand".
# shellcheck source=../telcoin-ui-helper.sh
out="$(source "$HELPER_SRC" helper-version 2>&1; echo "rc=$?")"
check "sourcing with arguments runs nothing" "rc=0" "$out"
# shellcheck source=../telcoin-ui-helper.sh
out="$(source "$HELPER_SRC" 2>&1; echo "rc=$?")"
check "sourcing without arguments runs nothing" "rc=0" "$out"

# Top level, not inside a function: bash 3.2 loses some globals otherwise.
# shellcheck source=../telcoin-ui-helper.sh
source "$HELPER_SRC"
# The helper turns on errexit and pipefail. This harness checks every status
# itself; the helper calls get them back inside trace.
set +e +o pipefail

# ---- Fake node tree, engines and shims ------------------------------------------
# The helper reads these paths at call time (they are plain assignments).
# shellcheck disable=SC2034
{
    UNIT_DIR="$T/root/etc/systemd/system"
    ETC_DIR="$T/root/etc/telcoin"
    VAR_DIR="$T/root/var/lib/telcoin"
    LOG_DIR="$T/root/var/log/telcoin"
    OPT_DIR="$T/root/opt/telcoin"
    UPDATE_SCRIPT="$T/engine/update-node.sh"
    CONFIG_SCRIPT="$T/engine/edit-config.sh"
    SETUP_SCRIPT="$T/engine/setup-node.sh"
    CADDY_SCRIPT="$T/engine/install-caddy.sh"
    FIREWALL_SCRIPT="$T/engine/firewall-setup.sh"
    LOGROTATE_CONF="$T/root/etc/logrotate.d/telcoin"
    LIBEXEC_DIR="$T/root/usr/local/libexec/telcoin"
    # The engine library: the checkout's lib/common.sh behind a wrapper (below)
    # that records the two calls needing root or a live node. The tests own the
    # copy, so the root-ownership check is off; the library cases at the end
    # turn it back on and take the library away.
    HELPER_LIB="$T/lib/common.sh"
    LIB_REQUIRE_ROOT=0
    AUDIT_LOG="$T/audit/audit.log"
    AUDIT_LOGGER=""
}
mkdir -p "$T/bin" "$T/engine" "$T/lib"
: > "$T/all-calls.log"
# shellcheck disable=SC2034  # read by the wrapper library below
HT_CALLS="$T/calls.log"
# The wrapper library: tn_install_logrotate (writes /etc as root) and
# tn_committee_down_guard (asks the node's RPC) record their call in calls.log
# and return TN_TEST_LIB_RC (default 0); the guard says so on stderr. meta_set
# (a root write) records its call and edits the fake .node-meta in place.
printf 'source "%s"\n' "${TEST_DIR}/../../lib/common.sh" > "$T/lib/common.sh"
# shellcheck disable=SC2016
cat >> "$T/lib/common.sh" <<'EOF'
tn_install_logrotate() {
    { printf 'lib tn_install_logrotate'; for a in "$@"; do printf ' [%s]' "$a"; done
      printf ' file=[%s]\n' "${TN_LOGROTATE_FILE:-}"; } >> "$HT_CALLS"
    return "${TN_TEST_LIB_RC:-0}"
}
meta_set() {
    printf 'lib meta_set [%s] [%s]\n' "$1" "$2" >> "$HT_CALLS"
    sed -i "/^$1=/d" "$3" && printf '%s=%s\n' "$1" "$2" >> "$3"
}
tn_committee_down_guard() {
    local rc="${TN_TEST_LIB_RC:-0}"
    if [[ -n "${TN_TEST_GUARD2_RC:-}" ]] && grep -q '^lib tn_committee_down_guard' "$HT_CALLS"; then
        rc="$TN_TEST_GUARD2_RC"
    fi
    printf 'lib tn_committee_down_guard [%s] allow=[%s]\n' "$1" "${TN_ALLOW_QUORUM_RISK:-}" >> "$HT_CALLS"
    echo "guard says ${rc}" >&2
    return "$rc"
}
tn_wait_restart_window() {
    printf 'lib tn_wait_restart_window [%s]\n' "$1" >> "$HT_CALLS"
    if [[ -n "${TN_TEST_WAIT_SLEEP:-}" ]]; then
        sleep "$TN_TEST_WAIT_SLEEP" &
        wait $!
    fi
    "${2:-true}" log "waited for the epoch boundary"
    return 0
}
tn_write_root_file() {
    printf 'lib tn_write_root_file [%s] [%s] [%s]\n' "$1" "$2" "${3:-root}" >> "$HT_CALLS"
    cat > "$1.ht-tmp" && mv -f "$1.ht-tmp" "$1"
}
# tn_mainnet_enabled answers TN_TEST_MAINNET_RC when a case sets it, else the
# library's own answer (rc 0 in this release, where TN_MAINNET_ENABLED is 1; rc 1
# in the switch 0 copy the mainnet cases build, where it is 0).
if [[ -n "${TN_TEST_MAINNET_RC:-}" ]]; then
    tn_mainnet_enabled() { return "$TN_TEST_MAINNET_RC"; }
fi
EOF

# make_fake <path> <label> [shell line] -- a command that appends
# "<label> [arg] [arg] ..." to calls.log, then runs the optional line.
make_fake() {
    # shellcheck disable=SC2016
    {
        printf '#!/bin/sh\n'
        printf '{ printf %%s %s; for a in "$@"; do printf " [%%s]" "$a"; done; echo; } >> "%s"\n' "$2" "$T/calls.log"
        printf '%s\n' "${3:-exit 0}"
    } > "$1"
    chmod +x "$1"
}
make_fake "$T/engine/update-node.sh"    update-node
make_fake "$T/engine/edit-config.sh"    edit-config
# The engine scripts know the stdin flags (the helper greps for them).
make_fake "$T/engine/setup-node.sh"     setup-node    '# --passphrase-stdin --release-tag --log-target --genesis-dir'
make_fake "$T/engine/install-caddy.sh"  install-caddy '# --password-stdin'
make_fake "$T/engine/firewall-setup.sh" firewall-setup
# systemctl also records whether the update lock is held while it runs.
make_fake "$T/bin/systemctl" systemctl \
    "if command -v flock >/dev/null 2>&1; then if flock -n \"\$TN_UPDATE_LOCK_FILE\" true 2>/dev/null; then s=free; else s=held; fi; elif [ -d \"\$TN_UPDATE_LOCK_FILE.d\" ]; then s=held; else s=free; fi; echo \"lock [\$s]\" >> \"$T/calls.log\"; exit 0"
# The update lock the helper takes for a stop or restart (the library's
# tn_acquire_update_lock, pointed at the temp tree).
mkdir -p "$T/run"
export TN_UPDATE_LOCK_FILE="$T/run/update.lock"
# lock_state -- held or free, the way the systemctl shim tells.
lock_state() {
    if command -v flock >/dev/null 2>&1; then
        if flock -n "$TN_UPDATE_LOCK_FILE" true 2>/dev/null; then echo free; else echo held; fi
    elif [[ -d "${TN_UPDATE_LOCK_FILE}.d" ]]; then
        echo held
    else
        echo free
    fi
}
# Image repositories the library recognises (TN_GHCR_LEGACY_IMAGE_REPO, the old
# single package, and TN_TESTNET_LEGACY_IMAGE_REPO for testnet; the per-network
# packages TN_TESTNET_IMAGE_REPO and TN_MAINNET_IMAGE_REPO).
GHCR_REPO="ghcr.io/telcoin-association/telcoin-network"
LEGACY_REPO="us-docker.pkg.dev/telcoin-network/tn-public/adiri"
TESTNET_PKG="ghcr.io/telcoin-association/tn-testnet"
MAINNET_PKG="ghcr.io/telcoin-association/tn-mainnet"
DEV_PKG="ghcr.io/telcoin-association/tn-dev"
# docker ps lists five Telcoin Network containers: tn-node runs the old ghcr.io
# package by digest, observer a legacy image by tag, tnt the testnet package by
# tag, tnm the mainnet package by digest and tnd the dev package (TN_DEV_IMAGE_REPO,
# on the devnet list) by digest. fork runs a look-alike repository and other an
# unrelated image.
DOCKER_PS="$(printf 'tn-node\t%s@sha256:%064d\nobserver\t%s:v0.16.0-adiri\ntnt\t%s:v0.17.0-adiri\ntnm\t%s@sha256:%064d\ntnd\t%s@sha256:%064d\nfork\t%s-fork:v0.16.0-adiri\nother\tbusybox:latest' \
    "$GHCR_REPO" 0 "$LEGACY_REPO" "$TESTNET_PKG" "$MAINNET_PKG" 1 "$DEV_PKG" 2 "$GHCR_REPO")"
printf '%s\n' "$DOCKER_PS" > "$T/docker-ps.out"
# shellcheck disable=SC2016
make_fake "$T/bin/docker" docker \
    "[ \"\$1\" = ps ] && cat '$T/docker-ps.out'; exit 0"
# The journal reports two starts of whatever unit it is asked about.
# shellcheck disable=SC2016
make_fake "$T/bin/journalctl" journalctl \
    '[ "$1" = "-u" ] && printf "Started %s.service\nStarted %s.service\n" "$2" "$2"; exit 0'

# The helper edits files with GNU `sed -i`, which takes no suffix argument. BSD
# sed (macOS) reads the next argument as the backup suffix, so give it an empty one.
REAL_SED="$(command -v sed)"
if ! "$REAL_SED" --version >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nif [ "$1" = "-i" ]; then shift; exec "%s" -i "" "$@"; fi\nexec "%s" "$@"\n' \
        "$REAL_SED" "$REAL_SED" > "$T/bin/sed"
    chmod +x "$T/bin/sed"
fi
# The helper reads owners and modes with GNU `stat [-L] -c FORMAT`. BSD stat
# (macOS) takes -f with other directives; map the ones the helper uses (%a is
# the permission bits only there: no setuid, setgid or sticky).
REAL_STAT="$(command -v stat)"
if ! "$REAL_STAT" -c %u / >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    printf '#!/bin/sh
l=""
if [ "$1" = "-L" ]; then l="-L"; shift; fi
case "$1" in
-c) f="$2"; shift 2 ;;
-c?*) f="${1#-c}"; shift ;;
*) exec "%s" $l "$@" ;;
esac
f="$(printf "%%s" "$f" | "%s" -e "s/%%a/%%Lp/g" -e "s/%%U/%%Su/g" -e "s/%%G/%%Sg/g" -e "s/%%s/%%z/g" -e "s/%%n/%%N/g" -e "s/%%h/%%l/g" -e "s/%%y/%%Sm/g")"
exec "%s" $l -f "$f" "$@"
' \
        "$REAL_STAT" "$REAL_SED" "$REAL_STAT" > "$T/bin/stat"
    chmod +x "$T/bin/stat"
fi
PATH="$T/bin:$PATH"

# The fake data and log dirs belong to the test user; the helper takes them for
# the node's service account "svc". Running a command as that account is
# recorded as "run_as [svc] [cmd] ..." and then runs as the test user.
path_owner() { echo "svc:svc"; }
_run_as() {
    local u="$1"
    shift 2
    { printf 'run_as [%s]' "$u"; for a in "$@"; do printf ' [%s]' "$a"; done; echo; } >> "$T/calls.log"
    "$@"
}

unset TN_SETUP_NETWORK TN_SETUP_INSTALL_METHOD TN_SETUP_PASSPHRASE_METHOD TN_SETUP_ADDRESS \
      TN_SETUP_BUILD_REF TN_SETUP_DOCKER_IMAGE TN_SETUP_EXT_PRIMARY TN_SETUP_EXT_WORKER \
      TN_SETUP_LIS_PRIMARY TN_SETUP_LIS_WORKER TN_SETUP_PUBLIC_IP TN_SETUP_RPC_DOMAIN \
      TN_SETUP_RPC_PUBLIC TN_SETUP_INSTANCE TN_SETUP_SERVICE_USER TN_SETUP_SERVICE_GROUP \
      TN_SETUP_ADVERTISED_NAME TN_SETUP_DATA_DIR TN_CADDY_PASSWORD TN_BLS_PASSPHRASE \
      TN_SETUP_LOG_TARGET TN_SETUP_ALLOW_NO_TPM TN_SETUP_GENESIS_DIR

# add_unit <unit> [traced] -- a unit file, the wrapper its ExecStart names (with
# tracing flags when "traced"), and the log its StandardOutput appends to.
add_unit() {
    local u="$1" flags=""
    if [[ "${2:-}" == traced ]]; then
        flags=" --tracing-url http://127.0.0.1:4317 --node-name telcoin-observer"
    fi
    mkdir -p "$UNIT_DIR" "$OPT_DIR" "$LOG_DIR"
    printf '[Service]\nExecStart=%s\nStandardOutput=append:%s\n' \
        "${OPT_DIR}/start-${u}.sh" "${LOG_DIR}/${u}.log" > "${UNIT_DIR}/${u}.service"
    printf '#!/bin/bash\nexec /opt/telcoin/telcoin-network node%s --datadir /var/lib/telcoin --http\n' \
        "$flags" > "${OPT_DIR}/start-${u}.sh"
    printf 'a log line\n' > "${LOG_DIR}/${u}.log"
}

# add_meta <role|-> [data-dir] -- a .node-meta: the unified one for "-", else the
# one in the legacy role dir, with DATA_DIR when given.
add_meta() {
    local dir="$ETC_DIR"
    if [[ "$1" != "-" ]]; then
        dir="${ETC_DIR}/$1"
    fi
    mkdir -p "$dir"
    printf 'NETWORK=testnet\nREGION=us-east1\n' > "${dir}/.node-meta"
    if [[ -n "${2:-}" ]]; then
        printf 'DATA_DIR=%s\n' "$2" >> "${dir}/.node-meta"
    fi
}

# fixture <layout> -- rebuild the fake node tree from scratch.
fixture() {
    rm -rf "$T/root"
    mkdir -p "$ETC_DIR" "$VAR_DIR/observer" "$VAR_DIR/validator" "$T/root/data/custom" \
        "${LOGROTATE_CONF%/*}"
    printf 'built_at=2026-09-30T12:00:00Z\n' > "${ETC_DIR}/build-info"
    case "$1" in
        unified)        add_unit telcoin; add_meta - ;;
        unified-traced) add_unit telcoin traced; add_meta - ;;
        observer)       add_unit telcoin-observer; add_meta observer ;;
        validator)      add_unit telcoin-validator; add_meta validator ;;
        both)           add_unit telcoin-observer; add_unit telcoin-validator
                        add_meta observer; add_meta validator ;;
        mixed)          add_unit telcoin-observer; add_meta - "$T/root/data/custom" ;;
        mixed-meta)     add_unit telcoin; add_meta observer ;;
        none)           ;;
        *)              echo "unknown fixture: $1" >&2; exit 2 ;;
    esac
}

# trace <args...> -- run `telcoin-ui-helper <args>` and print what it did: the
# exit status, its output, the recorded engine and shim calls, and every file in
# the fake node tree (wrapper backups left out; their names carry the time).
trace() {
    local out rc f
    : > "$T/calls.log"
    out="$( (set -euo pipefail; main "$@") 2>&1 )"
    rc=$?
    cat "$T/calls.log" >> "$T/all-calls.log"
    printf 'rc=%s\n%s\n--- calls\n' "$rc" "$out"
    cat "$T/calls.log"
    printf -- '--- files\n'
    find "$T/root" -type f ! -name '*.bak.*' | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s:\n' "${f#"$T/root"}"
        cat "$f"
    done
}

# refused <name> <args...> -- the call exits non-zero and runs no engine or shim.
refused() {
    local name="$1" t
    shift
    t="$(trace "$@")"
    CHECKS=$((CHECKS + 1))
    if [[ "$(printf '%s\n' "$t" | head -1)" != "rc=0" && ! -s "$T/calls.log" ]]; then
        printf 'ok    %s\n' "$name"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      expected a refusal with no calls, got:\n' "$name"
    printf '%s\n' "$t" | sed 's/^/        /'
    return 1
}

# same_with_tokens <layout> <subcommand> [args...] -- run the call on a fresh
# tree, then again with observer and with validator in front of the arguments
# (the form ui/server.py before 1.9.0 sends), and check the three traces are
# identical. Leaves the token-free trace in BASE.
BASE=""
same_with_tokens() {
    local layout="$1" sub="$2" tok other
    shift 2
    fixture "$layout"
    BASE="$(trace "$sub" "$@")"
    for tok in observer validator; do
        fixture "$layout"
        other="$(trace "$sub" "$tok" "$@")"
        check "$sub: '$tok' in front changes nothing ($layout)" "$BASE" "$other"
    done
}

# resolve -- what the helper resolves on the current tree: unit|meta|data dir.
resolve() {
    local u m d
    u="$(node_service)"
    m="$(node_meta_path)"
    d="$(node_data_dir)"
    printf '%s|%s|%s' "$u" "${m#"$T/root"}" "${d#"$T/root"}"
}

# ---- helper-version --------------------------------------------------------------
fixture none
check "helper-version prints 3" "3" "$( (set -euo pipefail; main helper-version) 2>&1 )"
refused "an unknown subcommand is refused" bogus-subcommand

# ---- The 14 node subcommands: the old role argument changes nothing ------------
same_with_tokens unified tracing-enable
check_has "tracing-enable restarts the resolved unit" "systemctl [restart] [telcoin]" "$BASE"
check_has "tracing-enable writes --node-name telcoin" \
    "exec /opt/telcoin/telcoin-network node --datadir /var/lib/telcoin --http --tracing-url http://127.0.0.1:4317 --node-name telcoin" "$BASE"

same_with_tokens unified-traced tracing-disable
check_has "tracing-disable strips the tracing flags" \
    "exec /opt/telcoin/telcoin-network node --datadir /var/lib/telcoin --http" "$BASE"
check_has "tracing-disable restarts the resolved unit" "systemctl [restart] [telcoin]" "$BASE"

same_with_tokens unified update-check
check_has "update-check argv" "update-node [--json] [--check]" "$BASE"

same_with_tokens unified update-prepare v0.15.0-adiri
check_has "update-prepare argv" "update-node [--json] [--prepare] [--ref] [v0.15.0-adiri]" "$BASE"

same_with_tokens unified update-apply
check_has "update-apply argv" "update-node [--json] [--apply] [--yes]" "$BASE"

same_with_tokens unified update-discard
check_has "update-discard argv" "update-node [--json] [--discard]" "$BASE"

same_with_tokens unified restart-count
check_has "restart-count asks the journal about the resolved unit" \
    "journalctl [-u] [telcoin] [--since] [2026-09-30 12:00:00] [--no-pager]" "$BASE"
check_has "restart-count prints the count" "2" "$BASE"

same_with_tokens unified log-clear
check_has "log-clear prints ok" "ok" "$BASE"
check "log-clear empties the unit's log" "0" "$(wc -c < "${LOG_DIR}/telcoin.log" | tr -d ' ')"

same_with_tokens unified config-set verbosity -vvv
check_has "config-set argv" "edit-config [--json] [--set] [verbosity=-vvv]" "$BASE"

same_with_tokens unified set-hostname mynode
check_has "set-hostname writes network-config" 'hostname: "mynode"' "$BASE"
check_has "set-hostname records the name in .node-meta" "ADVERTISED_NODE_NAME=mynode" "$BASE"
check_has "set-hostname records it through the library's meta_set" "lib meta_set [ADVERTISED_NODE_NAME] [mynode]" "$BASE"
check_has "set-hostname restarts the resolved unit" "systemctl [restart] [telcoin]" "$BASE"

same_with_tokens unified addons-status
check_has "addons-status reads the resolved meta" \
    '{"network":"testnet","region":"us-east1","health":{"enabled":false,"responding":false,"port":43174,"extra_src":""},"logging":{"enabled":false,"running":false},"vpn":{"state":"false","wg_up":false,"handshake":false,"overlay_ip":"","pubkey":""}}' "$BASE"

same_with_tokens unified meta-cat
check_has "meta-cat prints the resolved meta" "REGION=us-east1" "$BASE"


# The token never steers resolution on a legacy box either.
same_with_tokens observer tracing-enable
check_has "observer-only box: tracing-enable restarts telcoin-observer" \
    "systemctl [restart] [telcoin-observer]" "$BASE"
same_with_tokens both set-hostname node-b
check_has "both legacy units: set-hostname restarts telcoin-validator" \
    "systemctl [restart] [telcoin-validator]" "$BASE"
check_has "both legacy units: the name lands in the validator data dir" \
    "/var/lib/telcoin/validator/network-config:" "$BASE"

# ---- Only a surplus leading role argument is dropped -----------------------------
fixture unified
t="$(trace set-hostname validator)"
check_has "set-hostname validator keeps its argument" 'hostname: "validator"' "$t"
check_has "set-hostname validator succeeds" "rc=0" "$t"
fixture unified
t="$(trace update-prepare observer)"
check_has "update-prepare with one argument takes it as the ref (and refuses it)" \
    "ref must be a release tag of testnet (vX.Y.Z-adiri); branches and commit ids are refused: observer" "$t"
fixture unified
t="$(trace docker-status observer)"
check_has "docker-status observer keeps its argument" \
    "docker [inspect] [--format] [${DOCKER_STATUS_FORMAT}] [observer]" "$t"
fixture unified
t="$(trace tracing-enable observer extra)"
check_has "a surplus argument after the token is refused" "too many arguments for tracing-enable: extra" "$t"
refused "tracing-enable observer extra runs nothing" tracing-enable observer extra
refused "tracing-enable with a non-role argument is refused" tracing-enable foo
refused "config-set with a third argument is refused" config-set verbosity -vvv extra
refused "config-set with a token and a third argument is refused" config-set observer verbosity -vvv extra

# ---- Node resolution matrix ------------------------------------------------------
fixture unified
check "resolve: unified only" "telcoin|/etc/telcoin/.node-meta|/var/lib/telcoin" "$(resolve)"
fixture observer
check "resolve: observer only" \
    "telcoin-observer|/etc/telcoin/observer/.node-meta|/var/lib/telcoin/observer" "$(resolve)"
fixture validator
check "resolve: validator only" \
    "telcoin-validator|/etc/telcoin/validator/.node-meta|/var/lib/telcoin/validator" "$(resolve)"
fixture both
check "resolve: both legacy units -> validator" \
    "telcoin-validator|/etc/telcoin/validator/.node-meta|/var/lib/telcoin/validator" "$(resolve)"
fixture mixed
check "resolve: legacy unit with the unified meta and its DATA_DIR" \
    "telcoin-observer|/etc/telcoin/.node-meta|/data/custom" "$(resolve)"
fixture mixed-meta
check "resolve: unified unit with a legacy meta" \
    "telcoin|/etc/telcoin/observer/.node-meta|/var/lib/telcoin/observer" "$(resolve)"
fixture none
check "resolve: nothing installed" "telcoin|/etc/telcoin/.node-meta|/var/lib/telcoin" "$(resolve)"

# The subcommands act on what resolve reports: the unit restarted and the
# wrapper edited are the resolved unit's.
for c in "unified telcoin" "observer telcoin-observer" "validator telcoin-validator" \
         "both telcoin-validator" "mixed telcoin-observer" "mixed-meta telcoin"; do
    layout="${c% *}"
    unit="${c#* }"
    fixture "$layout"
    t="$(trace tracing-enable)"
    check_has "tracing-enable on '$layout' restarts $unit" "systemctl [restart] [$unit]" "$t"
    check_has "tracing-enable on '$layout' edits the $unit wrapper" \
        "exec /opt/telcoin/telcoin-network node --datadir /var/lib/telcoin --http --tracing-url http://127.0.0.1:4317 --node-name telcoin" \
        "$(cat "${OPT_DIR}/start-${unit}.sh")"
done
fixture both
t="$(trace tracing-enable)"
check_lacks "both legacy units: the observer wrapper is left alone" "--tracing-url" \
    "$(cat "${OPT_DIR}/start-telcoin-observer.sh")"
fixture mixed
t="$(trace set-hostname node-m)"
check_has "mixed: set-hostname writes to the DATA_DIR of the unified meta" "/data/custom/network-config:" "$t"
fixture unified
printf 'DATA_DIR=%s\n' "$T/root/data/missing" >> "${ETC_DIR}/.node-meta"
t="$(trace set-hostname node-x)"
check_has "a recorded DATA_DIR that does not exist is reported, not replaced" \
    "data dir not found: $T/root/data/missing" "$t"

# ---- Stops and restarts: lock, committee check, epoch wait, check again -----------
# service, tracing-* and set-hostname take the update lock, run the committee
# check, the epoch wait and the check again, and only then call systemctl, with
# the lock still held. A refusal leaves the node and its files as they were and
# releases the lock.
REFUSED_DONE='{"event":"done","ok":false,"msg":"Not restarted: the committee check refused it (other committee members look down, or the committee could not be read). Try again later, or override the check for a restart the fleet has coordinated.","quorum":true}'
ORDER="lib tn_committee_down_guard [http://127.0.0.1:8545] allow=[0]
lib tn_wait_restart_window [http://127.0.0.1:8545]
lib tn_committee_down_guard [http://127.0.0.1:8545] allow=[0]"
for act in stop restart; do
    fixture unified
    t="$(trace service "$act")"
    check_has "service $act succeeds" "rc=0" "$t"
    check "service $act: check, wait, check, then systemctl $act with the lock held" \
        "${ORDER}
systemctl [${act}] [telcoin]
lock [held]" "$(sed -n '/^--- calls$/,/^--- files$/p' <<<"$t" | sed '1d;$d')"
    past=restarted
    [[ "$act" == stop ]] && past=stopped
    check_has "service $act ends with a done event" "{\"event\":\"done\",\"ok\":true,\"msg\":\"telcoin ${past}\"}" "$t"
    check "service $act releases the lock" "free" "$(lock_state)"
done
fixture validator
t="$(trace service stop)"
check_has "service stop acts on the resolved unit" "systemctl [stop] [telcoin-validator]" "$t"
fixture unified
t="$(trace service restart allow-quorum-risk)"
check_has "allow-quorum-risk reaches the committee check" \
    "lib tn_committee_down_guard [http://127.0.0.1:8545] allow=[1]" "$t"
check_lacks "allow-quorum-risk is not passed on as an argument" "[allow-quorum-risk]" "$t"
check "the override is in the audit log" "yes" \
    "$(grep -q '"sub":"service","args":"restart allow-quorum-risk","phase":"start"' "$AUDIT_LOG" && echo yes)"
fixture unified
printf 'RPC_PORT=9545\n' >> "${ETC_DIR}/.node-meta"
t="$(trace service restart)"
check_has "the checks ask the node's own RPC port" "lib tn_wait_restart_window [http://127.0.0.1:9545]" "$t"
fixture none
refused "service with nothing installed is refused" service stop
fixture unified
refused "service start is not a helper call" service start
refused "service with no action is refused" service
refused "service with a bad action is refused" service reload
refused "service with two actions is refused" service stop restart
refused "allow-quorum-risk alone is not an action" service allow-quorum-risk

# The first check refuses: no wait, no systemctl, a done event the page can offer
# to override, the lock released.
fixture unified
export TN_TEST_LIB_RC=1
t="$(trace service restart)"
unset TN_TEST_LIB_RC
check_has "a committee refusal fails the call" "rc=1" "$t"
check "a committee refusal stops after the first check" \
    "lib tn_committee_down_guard [http://127.0.0.1:8545] allow=[0]" \
    "$(sed -n '/^--- calls$/,/^--- files$/p' <<<"$t" | sed '1d;$d')"
check_has "a committee refusal ends in a done event marked quorum" "$REFUSED_DONE" "$t"
check "a committee refusal releases the lock" "free" "$(lock_state)"

# The check after the wait refuses: the tracing edit is put back.
fixture unified
before="$(cat "${OPT_DIR}/start-telcoin.sh")"
export TN_TEST_GUARD2_RC=2
t="$(trace tracing-enable)"
unset TN_TEST_GUARD2_RC
check "a refusal after the wait: check, wait, check, no systemctl" \
    "$(printf 'lib tn_write_root_file [%s] [0644] [%s]\nlib tn_write_root_file [%s] [0644] [%s]\n' \
        "${OPT_DIR}/start-telcoin.sh" "$(id -g)" "${OPT_DIR}/start-telcoin.sh" "$(id -g)")
${ORDER}
lib tn_write_root_file [${OPT_DIR}/start-telcoin.sh] [0644] [$(id -g)]" \
    "$(sed -n '/^--- calls$/,/^--- files$/p' <<<"$t" | sed '1d;$d')"
check "a refusal after the wait puts the start script back" "$before" "$(cat "${OPT_DIR}/start-telcoin.sh")"
check_has "a refusal after the wait says so" "$REFUSED_DONE" "$t"
check "a refusal after the wait releases the lock" "free" "$(lock_state)"

# set-hostname refused after the wait: network-config back as it was, .node-meta
# untouched, no restart.
fixture unified
printf 'hostname: "old-name"\nother: 1\n' > "${VAR_DIR}/network-config"
export TN_TEST_GUARD2_RC=1
t="$(trace set-hostname new-name)"
unset TN_TEST_GUARD2_RC
check "a refused set-hostname puts network-config back" 'hostname: "old-name"
other: 1' "$(cat "${VAR_DIR}/network-config")"
check_lacks "a refused set-hostname records no name" "ADVERTISED_NODE_NAME" "$(cat "${ETC_DIR}/.node-meta")"
check_lacks "a refused set-hostname restarts nothing" "systemctl [" "$t"
fixture unified
export TN_TEST_LIB_RC=1
t="$(trace set-hostname first-name)"
unset TN_TEST_LIB_RC
check "a refused first set-hostname leaves no network-config" "absent" \
    "$([[ -e "${VAR_DIR}/network-config" ]] && echo present || echo absent)"

# The call is stopped during the epoch wait (the page went away): the edit is put
# back, nothing is restarted, the lock is released.
fixture unified
before="$(cat "${OPT_DIR}/start-telcoin.sh")"
: > "$T/calls.log"
export TN_TEST_WAIT_SLEEP=10
( set -euo pipefail; main tracing-enable ) > "$T/cancel.out" 2>&1 &
job=$!
unset TN_TEST_WAIT_SLEEP
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
    grep -q '^lib tn_wait_restart_window' "$T/calls.log" && break
    sleep 0.2
done
kill -TERM "$job"
wait "$job"
check "a cancelled call fails" "1" "$?"
check "a cancelled call puts the start script back" "$before" "$(cat "${OPT_DIR}/start-telcoin.sh")"
check_lacks "a cancelled call restarts nothing" "systemctl [" "$(cat "$T/calls.log")"
check_has "a cancelled call says so" \
    '{"event":"done","ok":false,"msg":"Cancelled before the node was touched; nothing was stopped or restarted."}' \
    "$(cat "$T/cancel.out")"
check "a cancelled call releases the lock" "free" "$(lock_state)"

# Another holder of the update lock: refused before any edit or check.
hold_lock() {
    if command -v flock >/dev/null 2>&1; then
        exec 8>>"$TN_UPDATE_LOCK_FILE"
        flock -n 8
    else
        mkdir "${TN_UPDATE_LOCK_FILE}.d" && echo "$$" > "${TN_UPDATE_LOCK_FILE}.d/pid"
    fi
}
drop_lock() {
    if command -v flock >/dev/null 2>&1; then
        flock -u 8
        exec 8>&-
    else
        rm -rf "${TN_UPDATE_LOCK_FILE}.d"
    fi
}
fixture unified
before="$(cat "${OPT_DIR}/start-telcoin.sh")"
hold_lock
t1="$(trace service restart)"
c1="$(cat "$T/calls.log")"
t2="$(trace tracing-enable)"
c2="$(cat "$T/calls.log")"
drop_lock
check_has "service restart is refused while the update lock is held" "rc=1" "$t1"
check "a held lock: nothing checked or restarted" "" "$c1"
check_has "a held lock: the page is told why" \
    '{"event":"done","ok":false,"msg":"An update or another node change is running (it holds the update lock); try again when it has finished."}' "$t1"
check_has "tracing-enable is refused while the update lock is held" "rc=1" "$t2"
check "a held lock: the start script is not edited" "" "$c2"
check "a held lock: the start script is unchanged" "$before" "$(cat "${OPT_DIR}/start-telcoin.sh")"

# ---- Tracing edits: the library's launch editor, any start-script form ------------
# The generated Docker start script, and an existing install whose binary has
# another name; the edit goes through tn_write_root_file and leaves no copy.
add_launch() {
    local file="$1" body="$2"
    mkdir -p "$UNIT_DIR" "$LIBEXEC_DIR" "$LOG_DIR"
    printf '[Service]\nExecStart=%s\nStandardOutput=append:%s\n' "$file" "${LOG_DIR}/telcoin.log" \
        > "${UNIT_DIR}/telcoin.service"
    printf '#!/bin/bash\nset -euo pipefail\n%s\n' "$body" > "$file"
}
DOCKER_LINE="exec docker run --rm --name telcoin-node --network host -v /var/lib/telcoin:/home/nonroot/data ${GHCR_REPO}@sha256:0123 telcoin node --datadir /home/nonroot/data --http --http.port 8545"
fixture none
add_meta -
add_launch "${LIBEXEC_DIR}/tn-start-docker" "$DOCKER_LINE"
t="$(trace tracing-enable)"
check_has "Docker start script: tracing-enable succeeds" "rc=0" "$t"
check_has "Docker start script: the flags join the node command" \
    "${DOCKER_LINE} --tracing-url http://127.0.0.1:4317 --node-name telcoin" "$(cat "${LIBEXEC_DIR}/tn-start-docker")"
check_has "Docker start script: written through tn_write_root_file" \
    "lib tn_write_root_file [${LIBEXEC_DIR}/tn-start-docker] [0644] [$(id -g)]" "$t"
t="$(trace tracing-disable)"
check "Docker start script: tracing-disable gives the line back" \
    "$(printf '#!/bin/bash\nset -euo pipefail\n%s' "$DOCKER_LINE")" "$(cat "${LIBEXEC_DIR}/tn-start-docker")"
check "Docker start script: no copy is left beside it" "" "$(find "$LIBEXEC_DIR" -name '*.bak*' -o -name '.tn.*')"

BIN_LINE='exec /usr/local/bin/tn-mainnet-node node --datadir /var/lib/telcoin \
    --http --http.port 8545'
fixture none
add_meta -
add_launch "${LIBEXEC_DIR}/tn-start" "$BIN_LINE"
t="$(trace tracing-enable)"
check_has "renamed binary: tracing-enable succeeds" "rc=0" "$t"
check "renamed binary: the flags go on the --http line, before nothing else" \
    "$(printf '#!/bin/bash\nset -euo pipefail\nexec /usr/local/bin/tn-mainnet-node node --datadir /var/lib/telcoin \\\n    --http --http.port 8545 --tracing-url http://127.0.0.1:4317 --node-name telcoin')" \
    "$(cat "${LIBEXEC_DIR}/tn-start")"
t="$(trace tracing-enable)"
check_has "tracing already on: nothing to do" '{"event":"done","ok":true,"msg":"Tracing is already on; the node was not restarted."}' "$t"
check_lacks "tracing already on: no restart" "systemctl [" "$t"
check_lacks "tracing already on: no committee check" "tn_committee_down_guard" "$t"
check "renamed binary: no copy is left beside it" "" "$(find "$LIBEXEC_DIR" -name '*.bak*' -o -name '.tn.*')"

# A start script the editor cannot read is refused untouched.
fixture none
add_meta -
add_launch "${LIBEXEC_DIR}/tn-start" 'exec /usr/local/bin/tn node --datadir /d 2>&1 | tee /tmp/x'
before="$(cat "${LIBEXEC_DIR}/tn-start")"
t="$(trace tracing-enable)"
check_has "an unreadable node command fails the call" "rc=1" "$t"
check_lacks "an unreadable node command restarts nothing" "systemctl [" "$t"
check "an unreadable node command leaves the script alone" "$before" "$(cat "${LIBEXEC_DIR}/tn-start")"
check "a failed edit releases the lock" "free" "$(lock_state)"

# ---- Setup: refusals, settings and the passphrase on stdin ------------------------
# Each export below lasts only for its own $(...) subshell. A fresh box (no unit,
# no .node-meta) unless a case says otherwise. The second fake setup-node.sh
# records the line it reads on stdin; a third one, from before --passphrase-stdin,
# is refused.
make_fake "$T/engine/setup-node-stdin.sh" setup-node-stdin \
    '# --passphrase-stdin
IFS= read -r p; printf "stdin [%s]\n" "$p" >> "'"$T"'/calls.log"; exit 0'
export TN_SETUP_NETWORK=testnet
FIN_ARGS="[--listener-primary] [/ip4/10.0.0.5/udp/49590/quic-v1] [--listener-worker] [/ip4/10.0.0.5/udp/49594/quic-v1]"
fixture none
t="$(printf 'a good passphrase\n' | trace setup-keygen)"
check_has "setup-keygen calls setup-node.sh directly" \
    "setup-node [--json] [--phase=keygen] [--network] [testnet] [--passphrase-stdin]" "$t"
check_lacks "setup-keygen never puts the passphrase in an argument" "a good passphrase" "$t"
t="$(printf 'a good passphrase\n' | trace setup-keygen validator)"
check_has "setup-keygen token form" "setup-node [--json] [--phase=keygen] [--network] [testnet] [--passphrase-stdin]" "$t"
t="$(SETUP_SCRIPT="$T/engine/setup-node-stdin.sh"; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "setup-keygen sends --passphrase-stdin when the engine has it" \
    "setup-node-stdin [--json] [--phase=keygen] [--network] [testnet] [--passphrase-stdin]" "$t"
check_has "the engine reads the passphrase on its stdin" "stdin [a good passphrase]" "$t"
make_fake "$T/engine/setup-node-old.sh" setup-node-old
t="$(SETUP_SCRIPT="$T/engine/setup-node-old.sh"; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "setup-keygen refuses an engine without --passphrase-stdin" \
    "setup-node-old.sh in the engine copy has no --passphrase-stdin (it is older than this helper): run update-scripts.sh, then try again" "$t"
check_lacks "an old setup engine is never run" "setup-node-old [" "$t"
check_lacks "the passphrase never goes to the environment" "TN_BLS_PASSPHRASE" "$(sed -n '/^main()/,$p' "$HELPER_SRC")"
t="$(export TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize </dev/null)"
check_has "setup-finalize calls setup-node.sh directly" \
    "setup-node [--json] [--phase=finalize] [--network] [testnet] ${FIN_ARGS}" "$t"
t="$(export TN_SETUP_RPC_DOMAIN=x.example.org; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "TN_SETUP_RPC_DOMAIN becomes --rpc-domain" \
    "setup-node [--json] [--phase=keygen] [--network] [testnet] [--rpc-domain] [x.example.org] [--passphrase-stdin]" "$t"
t="$(export TN_SETUP_RPC_DOMAIN=x.example.org TN_SETUP_RPC_PUBLIC=true TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize validator </dev/null)"
check_has "token form with TN_SETUP_RPC_DOMAIN" \
    "setup-node [--json] [--phase=finalize] [--network] [testnet] ${FIN_ARGS} [--rpc-domain] [x.example.org]" "$t"
t="$(export TN_SETUP_RPC_PUBLIC=true TN_SETUP_INSTANCE=3 TN_SETUP_PASSPHRASE_METHOD=tpm TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize </dev/null)"
check_has "TN_SETUP_RPC_PUBLIC, TN_SETUP_INSTANCE, TN_SETUP_PASSPHRASE_METHOD from an old server are ignored" \
    "setup-node [--json] [--phase=finalize] [--network] [testnet] ${FIN_ARGS}" "$t"
t="$(export TN_SETUP_RPC_DOMAIN=localhost; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "an invalid TN_SETUP_RPC_DOMAIN is refused" "invalid rpc domain: localhost" "$t"
t="$(export TN_SETUP_DATA_DIR=/var/lib/telcoin/node-1; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "a data dir under /var/lib/telcoin is accepted" \
    "setup-node [--json] [--phase=keygen] [--network] [testnet] [--data-dir] [/var/lib/telcoin/node-1] [--passphrase-stdin]" "$t"
t="$(export TN_SETUP_GENESIS_DIR=/opt/tn/chain-configs TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize </dev/null)"
check_has "TN_SETUP_GENESIS_DIR becomes --genesis-dir on finalize" \
    "setup-node [--json] [--phase=finalize] [--network] [testnet] ${FIN_ARGS} [--genesis-dir] [/opt/tn/chain-configs]" "$t"
t="$(export TN_SETUP_GENESIS_DIR=/opt/tn/chain-configs; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "keygen leaves TN_SETUP_GENESIS_DIR out" \
    "setup-node [--json] [--phase=keygen] [--network] [testnet] [--passphrase-stdin]" "$t"
check_lacks "keygen never sends --genesis-dir" "--genesis-dir" "$t"
t="$(SETUP_SCRIPT="$T/engine/setup-node-old.sh"; export TN_SETUP_GENESIS_DIR=/opt/tn/chain-configs TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize </dev/null)"
check_has "setup-finalize refuses --genesis-dir to an engine without it" \
    "setup-node-old.sh in the engine copy has no --genesis-dir (it is older than this helper): run update-scripts.sh, then try again" "$t"
check_lacks "that old engine is never run" "setup-node-old [" "$t"
t="$(export TN_SETUP_GENESIS_DIR=chain-configs TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize </dev/null)"
check_has "a relative TN_SETUP_GENESIS_DIR is refused" \
    "invalid genesis directory (an absolute path of letters, digits and . _ / - only, without ..): chain-configs" "$t"
setup_calls="$(grep '^setup-node' "$T/all-calls.log")"
check "setup-node.sh ran for every accepted setup call" "10" "$(printf '%s\n' "$setup_calls" | grep -c .)"
check_lacks "--rpc-public never appears in a setup argv" "--rpc-public" "$setup_calls"
check_lacks "--passphrase-method never appears in a setup argv" "--passphrase-method" "$setup_calls"

# Refusals, each before setup-node.sh runs.
refused_in() { local name="$1"; shift; refused "$name" "$@" < "$T/pass-in"; }
printf 'a good passphrase\n' > "$T/pass-in"
fixture none
unset TN_SETUP_NETWORK; refused_in "setup-keygen without a network" setup-keygen; export TN_SETUP_NETWORK=testnet
export TN_SETUP_NETWORK=devnet; refused_in "setup-keygen on devnet" setup-keygen; export TN_SETUP_NETWORK=testnet
export TN_SETUP_SERVICE_USER=root; refused_in "setup-keygen as root" setup-keygen; unset TN_SETUP_SERVICE_USER
export TN_SETUP_SERVICE_USER=telcoin-ui; refused_in "setup-keygen as telcoin-ui" setup-keygen; unset TN_SETUP_SERVICE_USER
export TN_SETUP_SERVICE_GROUP=root; refused_in "setup-keygen with group root" setup-keygen; unset TN_SETUP_SERVICE_GROUP
export TN_SETUP_SERVICE_USER=Bad; refused_in "setup-keygen with an upper-case user" setup-keygen; unset TN_SETUP_SERVICE_USER
export TN_SETUP_DATA_DIR=/usr/local/sbin; refused_in "setup-keygen data dir /usr/local/sbin" setup-keygen; unset TN_SETUP_DATA_DIR
export TN_SETUP_DATA_DIR=/etc/telcoin; refused_in "setup-keygen data dir /etc/telcoin" setup-keygen; unset TN_SETUP_DATA_DIR
export TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1
export TN_SETUP_GENESIS_DIR=chain-configs; refused_in "setup-finalize genesis dir chain-configs (not absolute)" setup-finalize; unset TN_SETUP_GENESIS_DIR
export TN_SETUP_GENESIS_DIR=/opt/tn/../etc; refused_in "setup-finalize genesis dir with .." setup-finalize; unset TN_SETUP_GENESIS_DIR
export TN_SETUP_GENESIS_DIR='/opt/tn dir'; refused_in "setup-finalize genesis dir with a space" setup-finalize; unset TN_SETUP_GENESIS_DIR
export TN_SETUP_GENESIS_DIR="/$(printf '%0512d' 0)"; refused_in "setup-finalize genesis dir over 512 characters" setup-finalize; unset TN_SETUP_GENESIS_DIR
unset TN_SETUP_LIS_PRIMARY TN_SETUP_LIS_WORKER
export TN_SETUP_GENESIS_DIR=chain-configs; refused_in "setup-keygen genesis dir chain-configs (checked in every phase)" setup-keygen; unset TN_SETUP_GENESIS_DIR
export TN_SETUP_DATA_DIR=/var/lib/telcoin/../x; refused_in "setup-keygen data dir with .." setup-keygen; unset TN_SETUP_DATA_DIR
for d in /var/lib/telcoin-ui /var/lib/telcoin-staging/x /srv/telcoin /data/telcoin; do
    export TN_SETUP_DATA_DIR="$d"; refused_in "setup-keygen data dir $d" setup-keygen; unset TN_SETUP_DATA_DIR
done
export TN_SETUP_LIS_PRIMARY="/ip4/10.0.0.5
PASSPHRASE_METHOD=env/udp/49590/quic-v1"; refused_in "setup-keygen multiaddr with a newline" setup-keygen; unset TN_SETUP_LIS_PRIMARY
export TN_SETUP_EXT_PRIMARY="/ip4/10.0.0.5 --x/udp/49590/quic-v1"; refused_in "setup-keygen multiaddr with a space" setup-keygen; unset TN_SETUP_EXT_PRIMARY
export TN_SETUP_EXT_WORKER="$(printf '/ip4/10.0.0.5\t/udp/49594/quic-v1')"; refused_in "setup-keygen multiaddr with a tab" setup-keygen; unset TN_SETUP_EXT_WORKER
export TN_SETUP_INSTALL_METHOD=source TN_SETUP_BUILD_REF=main; refused_in "setup-keygen build ref main" setup-keygen; unset TN_SETUP_INSTALL_METHOD; unset TN_SETUP_BUILD_REF
export TN_SETUP_INSTALL_METHOD=source TN_SETUP_BUILD_REF=v0.16.0; refused_in "setup-keygen mainnet tag on testnet" setup-keygen; unset TN_SETUP_INSTALL_METHOD; unset TN_SETUP_BUILD_REF
export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE=docker.io/library/busybox:latest; refused_in "setup-keygen foreign image" setup-keygen; unset TN_SETUP_INSTALL_METHOD; unset TN_SETUP_DOCKER_IMAGE
export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${GHCR_REPO}:latest"; refused_in "setup-keygen image tag latest" setup-keygen; unset TN_SETUP_INSTALL_METHOD; unset TN_SETUP_DOCKER_IMAGE
export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${LEGACY_REPO}:latest"; refused_in "setup-keygen legacy image tag latest" setup-keygen; unset TN_SETUP_INSTALL_METHOD; unset TN_SETUP_DOCKER_IMAGE
export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${GHCR_REPO}:v0.16.0-devnet"; refused_in "setup-keygen devnet image tag" setup-keygen; unset TN_SETUP_INSTALL_METHOD; unset TN_SETUP_DOCKER_IMAGE
refused "setup-keygen without a passphrase on stdin" setup-keygen < /dev/null
printf ' padded \n' > "$T/pass-bad"
refused "setup-keygen with a padded passphrase" setup-keygen < "$T/pass-bad"
export TN_SETUP_NETWORK=mainnet TN_TEST_MAINNET_RC=0; printf 'short-pass\n' > "$T/pass-short"
refused "mainnet setup-keygen with a 10-byte passphrase" setup-keygen < "$T/pass-short"
check_has "the 10-byte mainnet passphrase is what is refused" \
    "the BLS passphrase is not usable (no line breaks, no spaces or tabs at either end, 16 bytes or more on mainnet)" \
    "$(trace setup-keygen < "$T/pass-short")"
unset TN_TEST_MAINNET_RC; export TN_SETUP_NETWORK=testnet
# Mainnet only when the engine library offers it (tn_mainnet_enabled): refused
# by the library's own answer at 0, when the function returns 1, and when the
# library has no such function (rc 127). This release ships TN_MAINNET_ENABLED=1,
# so the first case runs the switch 0 copy: the wrapper above over a copy of the
# library with the constant at 0 ($T/lib0-src), standing for the releases before
# the launch.
export TN_SETUP_NETWORK=mainnet TN_SETUP_INSTALL_METHOD=release TN_SETUP_BUILD_REF=v1.0.0
printf 'a good mainnet passphrase\n' > "$T/pass-main"
mkdir -p "$T/lib0"
cp -R "${TEST_DIR}/../../lib" "$T/lib0-src"
sed 's/^readonly TN_MAINNET_ENABLED=1$/readonly TN_MAINNET_ENABLED=0/' "${TEST_DIR}/../../lib/common.sh" > "$T/lib0-src/common.sh"
{ printf 'source "%s"\n' "$T/lib0-src/common.sh"; sed 1d "$T/lib/common.sh"; } > "$T/lib0/common.sh"
check "the switch 0 copy sets TN_MAINNET_ENABLED=0" "yes" \
    "$(grep -qx 'readonly TN_MAINNET_ENABLED=0' "$T/lib0-src/common.sh" && echo yes)"
HELPER_LIB="$T/lib0/common.sh"
refused "switch 0 copy: mainnet setup-keygen refused while TN_MAINNET_ENABLED is 0" setup-keygen < "$T/pass-main"
check_has "switch 0 copy: the mainnet refusal names the library constant" \
    "mainnet is not enabled in this script release (TN_MAINNET_ENABLED in ${T}/lib0/common.sh); nothing was changed" \
    "$(trace setup-keygen < "$T/pass-main")"
HELPER_LIB="$T/lib/common.sh"
MAINNET_OFF="mainnet is not enabled in this script release (TN_MAINNET_ENABLED in ${HELPER_LIB}); nothing was changed"
t="$(trace setup-keygen < "$T/pass-main")"
check_has "mainnet setup-keygen runs setup-node.sh by the shipped library's own answer (TN_MAINNET_ENABLED is 1)" \
    "setup-node [--json] [--phase=keygen] [--network] [mainnet] [--install-method] [release] [--release-tag] [v1.0.0] [--log-target] [journal] [--passphrase-stdin]" "$t"
export TN_TEST_MAINNET_RC=1
refused "mainnet setup-keygen refused when tn_mainnet_enabled returns 1" setup-keygen < "$T/pass-main"
check_has "tn_mainnet_enabled rc 1: the refusal names the constant" "$MAINNET_OFF" "$(trace setup-keygen < "$T/pass-main")"
t="$(export TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize </dev/null)"
check_has "mainnet setup-finalize refused when tn_mainnet_enabled returns 1" "$MAINNET_OFF" "$t"
check_lacks "mainnet setup-finalize: setup-node.sh never runs" "setup-node [" "$t"
unset TN_TEST_MAINNET_RC
mkdir -p "$T/lib-old"
printf 'source "%s"\nunset -f tn_mainnet_enabled\n' "$T/lib/common.sh" > "$T/lib-old/common.sh"
HELPER_LIB="$T/lib-old/common.sh"
check "an engine library without tn_mainnet_enabled: _lib_call gives 127" "127" \
    "$(_lib_call tn_mainnet_enabled >/dev/null 2>&1; echo $?)"
refused "mainnet setup-keygen refused when the library has no tn_mainnet_enabled" setup-keygen < "$T/pass-main"
check_has "rc 127: the refusal names the constant" \
    "mainnet is not enabled in this script release (TN_MAINNET_ENABLED in ${T}/lib-old/common.sh); nothing was changed" \
    "$(trace setup-keygen < "$T/pass-main")"
HELPER_LIB="$T/lib/common.sh"
t="$(export TN_TEST_MAINNET_RC=0; trace setup-keygen < "$T/pass-main")"
check_has "mainnet setup-keygen runs setup-node.sh when tn_mainnet_enabled says yes" \
    "setup-node [--json] [--phase=keygen] [--network] [mainnet] [--install-method] [release] [--release-tag] [v1.0.0] [--log-target] [journal] [--passphrase-stdin]" "$t"
unset TN_SETUP_INSTALL_METHOD TN_SETUP_BUILD_REF; export TN_SETUP_NETWORK=testnet
refused "setup-finalize without listener multiaddrs (NC-2)" setup-finalize < /dev/null
DIGEST="$(printf '%064d' 0 | tr 0 a)"
t="$(export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${TESTNET_PKG}@sha256:${DIGEST}"; trace setup-keygen < "$T/pass-in")"
check_has "setup-keygen accepts the testnet package image by digest" "rc=0" "$t"
# The pull rule, as setup-node applies it: the old single package is recognised in
# a running container but never pulled, so setup-keygen refuses it; the mainnet
# and dev packages are not testnet's.
export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${GHCR_REPO}@sha256:${DIGEST}"
refused_in "setup-keygen refuses the old single ghcr package (never pulled)" setup-keygen
check_has "setup-keygen names the old-package image it refuses" \
    "invalid docker image for testnet (its repository by digest; a release goes in TN_SETUP_BUILD_REF): ${GHCR_REPO}@sha256:${DIGEST}" \
    "$(trace setup-keygen < "$T/pass-in")"
export TN_SETUP_DOCKER_IMAGE="${MAINNET_PKG}@sha256:${DIGEST}"
refused_in "setup-keygen refuses the mainnet package on testnet" setup-keygen
export TN_SETUP_DOCKER_IMAGE="ghcr.io/telcoin-association/tn-dev@sha256:${DIGEST}"
refused_in "setup-keygen refuses the dev package on testnet" setup-keygen
unset TN_SETUP_INSTALL_METHOD TN_SETUP_DOCKER_IMAGE
t="$(export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${LEGACY_REPO}@sha256:${DIGEST}"; trace setup-keygen < "$T/pass-in")"
check_has "setup-keygen accepts a legacy testnet image by digest" "rc=0" "$t"
export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${GHCR_REPO}-fork@sha256:${DIGEST}"; refused_in "setup-keygen refuses a look-alike repository" setup-keygen
check_has "setup-keygen names the look-alike image it refuses" \
    "invalid docker image for testnet (its repository by digest; a release goes in TN_SETUP_BUILD_REF): ${GHCR_REPO}-fork@sha256:${DIGEST}" \
    "$(trace setup-keygen < "$T/pass-in")"
unset TN_SETUP_INSTALL_METHOD; unset TN_SETUP_DOCKER_IMAGE
export TN_SETUP_NETWORK=mainnet TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${LEGACY_REPO}@sha256:${DIGEST}" TN_TEST_MAINNET_RC=0
refused_in "setup-keygen refuses the legacy repository on mainnet" setup-keygen
check_has "setup-keygen names the legacy image it refuses on mainnet" \
    "invalid docker image for mainnet (its repository by digest; a release goes in TN_SETUP_BUILD_REF): ${LEGACY_REPO}@sha256:${DIGEST}" \
    "$(trace setup-keygen < "$T/pass-in")"
for img in "${TESTNET_PKG}" "${GHCR_REPO}" "ghcr.io/telcoin-association/tn-dev"; do
    export TN_SETUP_DOCKER_IMAGE="${img}@sha256:${DIGEST}"
    refused_in "setup-keygen refuses ${img##*/} on mainnet" setup-keygen
done
t="$(export TN_SETUP_DOCKER_IMAGE="${MAINNET_PKG}@sha256:${DIGEST}"; trace setup-keygen < "$T/pass-main")"
check_has "setup-keygen accepts the mainnet package image by digest on mainnet" "rc=0" "$t"
unset TN_SETUP_INSTALL_METHOD TN_SETUP_DOCKER_IMAGE TN_TEST_MAINNET_RC; export TN_SETUP_NETWORK=testnet
fixture unified
refused_in "setup-keygen refused on an installed node" setup-keygen
export TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1
refused "setup-finalize refused on an installed node" setup-finalize < /dev/null
unset TN_SETUP_LIS_PRIMARY TN_SETUP_LIS_WORKER
for layout in validator observer; do
    fixture "$layout"
    refused_in "setup-keygen refused on a legacy ${layout} node" setup-keygen
    export TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1
    refused "setup-finalize refused on a legacy ${layout} node" setup-finalize < /dev/null
    unset TN_SETUP_LIS_PRIMARY TN_SETUP_LIS_WORKER
done
fixture none
add_unit telcoin-validator
refused_in "setup-keygen refused on a legacy unit without .node-meta" setup-keygen
fixture none
add_meta validator
refused_in "setup-keygen refused on a legacy .node-meta without a unit" setup-keygen
fixture none
add_meta -
refused_in "setup-keygen refused once keygen wrote .node-meta" setup-keygen
t="$(export TN_SETUP_LIS_PRIMARY=/ip4/10.0.0.5/udp/49590/quic-v1 TN_SETUP_LIS_WORKER=/ip4/10.0.0.5/udp/49594/quic-v1; trace setup-finalize </dev/null)"
check_has "setup-finalize runs after keygen wrote .node-meta" "rc=0" "$t"
unset TN_SETUP_NETWORK

# Release installs, the log target, --allow-no-tpm and the Docker image.
fixture none
t="$(export TN_SETUP_NETWORK=mainnet TN_SETUP_INSTALL_METHOD=release TN_SETUP_BUILD_REF=v1.0.0 TN_TEST_MAINNET_RC=0; printf 'a good mainnet passphrase\n' | trace setup-keygen)"
check_has "mainnet release keygen: --release-tag and the journal by default" \
    "setup-node [--json] [--phase=keygen] [--network] [mainnet] [--install-method] [release] [--release-tag] [v1.0.0] [--log-target] [journal] [--passphrase-stdin]" "$t"
t="$(export TN_SETUP_NETWORK=mainnet TN_SETUP_INSTALL_METHOD=release TN_SETUP_BUILD_REF=v1.0.0 TN_SETUP_LOG_TARGET=file TN_SETUP_ALLOW_NO_TPM=1 TN_TEST_MAINNET_RC=0; printf 'a good mainnet passphrase\n' | trace setup-keygen)"
check_has "mainnet: an explicit file target and --allow-no-tpm" \
    "setup-node [--json] [--phase=keygen] [--network] [mainnet] [--install-method] [release] [--release-tag] [v1.0.0] [--log-target] [file] [--allow-no-tpm] [--passphrase-stdin]" "$t"
t="$(export TN_SETUP_NETWORK=testnet TN_SETUP_INSTALL_METHOD=release TN_SETUP_BUILD_REF=v0.16.0-adiri TN_SETUP_ALLOW_NO_TPM=1; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "testnet: no log target unless asked, no --allow-no-tpm" \
    "setup-node [--json] [--phase=keygen] [--network] [testnet] [--install-method] [release] [--release-tag] [v0.16.0-adiri] [--passphrase-stdin]" "$t"
t="$(export TN_SETUP_NETWORK=testnet TN_SETUP_INSTALL_METHOD=docker TN_SETUP_BUILD_REF=v0.16.0-adiri; printf 'a good passphrase\n' | trace setup-keygen)"
check_has "a Docker install by release tag sends --release-tag" \
    "setup-node [--json] [--phase=keygen] [--network] [testnet] [--install-method] [docker] [--release-tag] [v0.16.0-adiri] [--passphrase-stdin]" "$t"
export TN_SETUP_NETWORK=testnet
export TN_SETUP_LOG_TARGET=syslog; refused_in "setup-keygen refuses a log target other than journal or file" setup-keygen; unset TN_SETUP_LOG_TARGET
export TN_SETUP_ALLOW_NO_TPM=yes; refused_in "setup-keygen refuses TN_SETUP_ALLOW_NO_TPM=yes" setup-keygen; unset TN_SETUP_ALLOW_NO_TPM
export TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${GHCR_REPO}:v0.16.0-adiri"
refused_in "setup-keygen refuses an image by tag (a tag goes in TN_SETUP_BUILD_REF)" setup-keygen
export TN_SETUP_DOCKER_IMAGE="${GHCR_REPO}@sha256:${DIGEST}" TN_SETUP_BUILD_REF=v0.16.0-adiri
refused_in "setup-keygen refuses an image digest and a release tag together" setup-keygen
unset TN_SETUP_INSTALL_METHOD TN_SETUP_DOCKER_IMAGE TN_SETUP_BUILD_REF
make_fake "$T/engine/setup-node-norel.sh" setup-node-norel '# --passphrase-stdin'
t="$(export TN_SETUP_INSTALL_METHOD=release TN_SETUP_BUILD_REF=v0.16.0-adiri; SETUP_SCRIPT="$T/engine/setup-node-norel.sh"; trace setup-keygen < "$T/pass-in")"
check_has "a release tag needs an engine with --release-tag" \
    "setup-node-norel.sh in the engine copy has no --release-tag (it is older than this helper): run update-scripts.sh, then try again" "$t"
unset TN_SETUP_NETWORK
check_lacks "--build-ref is never sent" "[--build-ref]" "$(cat "$T/all-calls.log")"

# ---- Strict hostname rule ---------------------------------------------------------
l61="$(printf '%061d' 0 | tr 0 a)"
l62="$(printf '%062d' 0 | tr 0 a)"
l63="$(printf '%063d' 0 | tr 0 a)"
l64="$(printf '%064d' 0 | tr 0 a)"
h253="${l63}.${l63}.${l63}.${l61}"
h254="${l63}.${l63}.${l63}.${l62}"
check "the 253-character name is 253 long" "253" "${#h253}"
check "the 254-character name is 254 long" "254" "${#h254}"

# label <host> -- a short name for a host in check names.
label() {
    if [[ ${#1} -gt 40 ]]; then
        printf '%s... (%s chars)' "${1:0:12}" "${#1}"
    else
        printf "'%s'" "$1"
    fi
}

bad_hosts=( localhost 1.2.3.4 a..b -x.example "$h254" "${l64}.example.org" ""
            x.example.org. under_score.example.org x-.example.org https://x.example.org
            x.example.org:443 10.0.0.1 )
good_hosts=( node7.adiri.telcoin.network a.b "${l63}.example.org" "$h253" Node7.Example.ORG
             123.example.org x-1.example.org )

for h in "${bad_hosts[@]}"; do
    r=accepted
    valid_hostname "$h" || r=refused
    check "valid_hostname refuses $(label "$h")" refused "$r"
done
for h in "${good_hosts[@]}"; do
    r=refused
    valid_hostname "$h" && r=accepted
    check "valid_hostname accepts $(label "$h")" accepted "$r"
done

printf 'a-dashboard-password-1\n' > "$T/caddy-pass"
fixture none
for h in localhost 1.2.3.4 a..b -x.example "$h254" "${l64}.example.org"; do
    refused "caddy-dns-check refuses $(label "$h")" caddy-dns-check "$h"
    refused "rpc-dns-check refuses $(label "$h")" rpc-dns-check "$h"
    refused "caddy-enable refuses $(label "$h")" caddy-enable "$h" admin < "$T/caddy-pass"
    refused "rpc-enable refuses $(label "$h")" rpc-enable "$h"
done
for h in node7.adiri.telcoin.network "$h253"; do
    t="$(trace caddy-dns-check "$h")"
    check_has "caddy-dns-check accepts $(label "$h")" \
        "install-caddy [--json] [--phase=check-dns] [--domain] [$h]" "$t"
    t="$(trace rpc-dns-check "$h" 203.0.113.7)"
    check_has "rpc-dns-check accepts $(label "$h")" \
        "install-caddy [--json] [--phase=rpc-check-dns] [--rpc-domain] [$h] [--public-ip] [203.0.113.7]" "$t"
    t="$(trace caddy-enable "$h" admin < "$T/caddy-pass")"
    check_has "caddy-enable accepts $(label "$h")" \
        "install-caddy [--json] [--phase=enable] [--domain] [$h] [--username] [admin] [--password-stdin]" "$t"
done
check_lacks "the dashboard password never reaches an argument" "a-dashboard-password-1" "$(cat "$T/all-calls.log")"
refused "caddy-enable without a password on stdin" caddy-enable node7.example.org admin < /dev/null
printf 'short-pass\n' > "$T/caddy-short"
refused "caddy-enable with a password under 16 characters" caddy-enable node7.example.org admin < "$T/caddy-short"
printf 'fifteen-chars!!\n' > "$T/caddy-15"
refused "caddy-enable with a 15-character password" caddy-enable node7.example.org admin < "$T/caddy-15"
printf 'a-dashboard\tpassword-1\n' > "$T/caddy-tab"
refused "caddy-enable with a tab in the password" caddy-enable node7.example.org admin < "$T/caddy-tab"
printf 'sixteen-chars-ok\n' > "$T/caddy-16"
t="$(trace caddy-enable node7.example.org admin < "$T/caddy-16")"
check_has "caddy-enable accepts a 16-character password" \
    "install-caddy [--json] [--phase=enable] [--domain] [node7.example.org] [--username] [admin] [--password-stdin]" "$t"
make_fake "$T/engine/install-caddy-old.sh" install-caddy-old
t="$(CADDY_SCRIPT="$T/engine/install-caddy-old.sh"; trace caddy-enable node7.example.org admin < "$T/caddy-16")"
check_has "caddy-enable refuses an engine without --password-stdin" \
    "install-caddy-old.sh in the engine copy has no --password-stdin (it is older than this helper): run update-scripts.sh, then try again" "$t"
check_lacks "an old caddy engine is never run" "install-caddy-old [" "$t"

# ---- rpc-enable argv shapes ---------------------------------------------------------
fixture none
t="$(trace rpc-enable node7.example.org)"
check_has "rpc-enable <host>" \
    "install-caddy [--json] [--phase=rpc-enable] [--rpc-domain] [node7.example.org]" "$t"
t="$(trace rpc-enable node7.example.org 203.0.113.7)"
check_has "rpc-enable <host> <ip>" \
    "install-caddy [--json] [--phase=rpc-enable] [--rpc-domain] [node7.example.org] [--public-ip] [203.0.113.7]" "$t"
t="$(trace rpc-enable node7.example.org - dashboard.node7.example.org)"
check_has "rpc-enable <host> - <dash>" \
    "install-caddy [--json] [--phase=rpc-enable] [--rpc-domain] [node7.example.org] [--move-dashboard-to] [dashboard.node7.example.org]" "$t"
t="$(trace rpc-enable node7.example.org 203.0.113.7 dashboard.node7.example.org)"
check_has "rpc-enable <host> <ip> <dash>" \
    "install-caddy [--json] [--phase=rpc-enable] [--rpc-domain] [node7.example.org] [--public-ip] [203.0.113.7] [--move-dashboard-to] [dashboard.node7.example.org]" "$t"
t="$(trace rpc-enable node7.example.org -)"
check_has "rpc-enable <host> - (no dash) is the plain call" \
    "install-caddy [--json] [--phase=rpc-enable] [--rpc-domain] [node7.example.org]" "$t"
refused "rpc-enable refuses a dashboard host equal to the RPC host" \
    rpc-enable node7.example.org - node7.example.org
refused "rpc-enable compares the two hosts without case" \
    rpc-enable node7.example.org 203.0.113.7 NODE7.Example.org
refused "rpc-enable refuses an invalid dashboard host" rpc-enable node7.example.org - localhost
refused "rpc-enable refuses an invalid inbound IP" rpc-enable node7.example.org not-an-ip
refused "rpc-enable refuses a fourth argument" rpc-enable node7.example.org - dash.example.org extra

# ---- config-set fields (edit-config 1.3.0) ------------------------------------------
# The same rows as ConfigSetTest in ui/test_server_contract.py. An accepted value
# reaches edit-config.sh as field=value; a refused one runs nothing.
fixture unified
for fv in "primary_listener=/ip4/0.0.0.0/udp/49590/quic-v1" \
          "worker_listener=/ip6/::/udp/49594/quic-v1" \
          "metrics=127.0.0.1:9101" "metrics=off" "verbosity=-v" "verbosity=-vvv" \
          "bootstrap_peers=none" "bootstrap_peers=/home/ubuntu/peers.yaml" \
          "state_export=off" "state_export=unlimited" "state_export=1" "state_export=999999" \
          "allow_private_forward_targets=true" "allow_private_forward_targets=false"; do
    t="$(trace config-set "${fv%%=*}" "${fv#*=}")"
    check_has "config-set accepts ${fv}" "edit-config [--json] [--set] [${fv}]" "$t"
done
for fv in "metrics=on" "metrics=OFF" "metrics=127.0.0.1" "verbosity=-vvvvvv" "docker_image=adiri" \
          "metrics=0.0.0.0:9101" "metrics=10.0.0.5:9101" "verbosity=-vvvv" "verbosity=-vvvvv" \
          "docker_image=${GHCR_REPO}:v0.15.0-adiri" \
          "bootstrap_peers=peers.yaml" "bootstrap_peers=None" "bootstrap_peers=/tmp/peers file.yaml" \
          'bootstrap_peers=/tmp/$(id).yaml' "bootstrap_peers=" \
          "state_export=0" "state_export=01" "state_export=1000000" "state_export=-1" \
          "state_export=Unlimited" \
          "allow_private_forward_targets=yes" "allow_private_forward_targets=1" \
          "allow_private_forward_targets=TRUE" "not_a_field=1"; do
    refused "config-set refuses ${fv}" config-set "${fv%%=*}" "${fv#*=}"
done
# A listener keeps the UDP port of the external address .node-meta records for
# it (edit-config.sh's rule and messages); no recorded address passes.
fixture unified
printf 'EXTERNAL_PRIMARY_ADDR=/ip4/203.0.113.7/udp/49590/quic-v1\nEXTERNAL_WORKER_ADDR=/dns4/n.example.org/udp/49594/quic-v1\n' >> "${ETC_DIR}/.node-meta"
t="$(trace config-set primary_listener /ip4/0.0.0.0/udp/49590/quic-v1)"
check_has "config-set takes a primary listener on the advertised port" \
    "edit-config [--json] [--set] [primary_listener=/ip4/0.0.0.0/udp/49590/quic-v1]" "$t"
t="$(trace config-set worker_listener /ip6/::/udp/49594/quic-v1)"
check_has "config-set takes a worker listener on the advertised port" \
    "edit-config [--json] [--set] [worker_listener=/ip6/::/udp/49594/quic-v1]" "$t"
t="$(trace config-set primary_listener /ip4/0.0.0.0/udp/49600/quic-v1)"
check_has "config-set refuses a primary listener on another port, with edit-config's message" \
    "the primary listener port 49600 must match the advertised external port 49590 (EXTERNAL_PRIMARY_ADDR in .node-meta), which is the port peers dial. If a NAT or port forward maps external UDP 49590 to local UDP 49600, allow the mismatch: edit-config.sh --allow-port-mismatch (TN_ALLOW_PORT_MISMATCH=1), or confirm it in the Node Manager" "$t"
refused "a listener on another port runs nothing" config-set worker_listener /ip4/0.0.0.0/udp/49590/quic-v1
t="$(trace config-set worker_listener /ip4/0.0.0.0/udp/049594/quic-v1)"
check_has "a port of more than five digits has no port to compare, as in edit-config" \
    "the worker listener port ? must match the advertised external port 49594 (EXTERNAL_WORKER_ADDR in .node-meta), which is the port peers dial. If a NAT or port forward maps external UDP 49594 to local UDP ?, allow the mismatch: edit-config.sh --allow-port-mismatch (TN_ALLOW_PORT_MISMATCH=1), or confirm it in the Node Manager" "$t"
fixture unified
printf 'EXTERNAL_PRIMARY_ADDR=/ip4/203.0.113.7/tcp/49590\n' >> "${ETC_DIR}/.node-meta"
t="$(trace config-set primary_listener /ip4/0.0.0.0/udp/49590/quic-v1)"
check_has "a recorded address without a UDP port refuses" \
    "EXTERNAL_PRIMARY_ADDR in .node-meta (/ip4/203.0.113.7/tcp/49590) has no UDP port to compare the primary listener with" "$t"
fixture unified
printf 'EXTERNAL_WORKER_ADDR=/ip4/203.0.113.7/udp/49594/quic-v1\nEXTERNAL_WORKER_ADDR=/ip4/203.0.113.7/udp/49595/quic-v1\n' >> "${ETC_DIR}/.node-meta"
t="$(trace config-set worker_listener /ip4/0.0.0.0/udp/49594/quic-v1)"
check_has "a recorded address set twice refuses" \
    "EXTERNAL_WORKER_ADDR is set more than once in .node-meta; remove the extra lines first" "$t"
t="$(trace config-set primary_listener /ip4/0.0.0.0/udp/49600/quic-v1)"
check_has "the other listener is checked on its own key" \
    "edit-config [--json] [--set] [primary_listener=/ip4/0.0.0.0/udp/49600/quic-v1]" "$t"
same_with_tokens unified config-set state_export 5
check_has "config-set state_export 5 argv" "edit-config [--json] [--set] [state_export=5]" "$BASE"
# allow-port-mismatch (the operator confirmed a NAT or port forward): a listener
# on another port goes to edit-config.sh with --allow-port-mismatch.
make_fake "$T/engine/edit-config.sh" edit-config '# --allow-port-mismatch'
fixture unified
printf 'EXTERNAL_PRIMARY_ADDR=/ip4/203.0.113.7/udp/49590/quic-v1\nEXTERNAL_WORKER_ADDR=/ip4/203.0.113.7/udp/49594/quic-v1\n' >> "${ETC_DIR}/.node-meta"
t="$(trace config-set primary_listener /ip4/0.0.0.0/udp/49600/quic-v1 allow-port-mismatch)"
check_has "allow-port-mismatch: the mismatch reaches edit-config with the flag" \
    "edit-config [--json] [--allow-port-mismatch] [--set] [primary_listener=/ip4/0.0.0.0/udp/49600/quic-v1]" "$t"
t="$(trace config-set worker_listener /ip4/0.0.0.0/udp/49594/quic-v1 allow-port-mismatch)"
check_has "allow-port-mismatch on a matching port still passes the flag" \
    "edit-config [--json] [--allow-port-mismatch] [--set] [worker_listener=/ip4/0.0.0.0/udp/49594/quic-v1]" "$t"
refused "allow-port-mismatch still needs a UDP port" config-set worker_listener /ip4/0.0.0.0/udp/049594/quic-v1 allow-port-mismatch
refused "allow-port-mismatch is for the listeners only" config-set metrics off allow-port-mismatch
refused "config-set takes no other option" config-set primary_listener /ip4/0.0.0.0/udp/49600/quic-v1 allow
refused "config-set takes at most three arguments" config-set primary_listener /ip4/0.0.0.0/udp/49600/quic-v1 allow-port-mismatch x
make_fake "$T/engine/edit-config.sh" edit-config
t="$(trace config-set primary_listener /ip4/0.0.0.0/udp/49600/quic-v1 allow-port-mismatch)"
check_has "allow-port-mismatch refuses an engine without the flag" \
    "edit-config.sh in the engine copy has no --allow-port-mismatch (it is older than this helper): run update-scripts.sh, then try again" "$t"

# ---- credential: migrate or reseal, nothing else ---------------------------------------
# shellcheck disable=SC2016
make_fake "$T/engine/edit-config.sh" edit-config \
    '# --migrate-credential --reseal
[ -t 0 ] || { IFS= read -r line && echo "stdin [$line]" >> "'"$T"'/calls.log"; }; exit 0'
fixture unified
t="$(trace credential migrate < "$T/pass-in")"
check_has "credential migrate runs edit-config.sh --json --migrate-credential" \
    "edit-config [--json] [--migrate-credential]" "$t"
check_lacks "credential migrate closes the engine's stdin" "stdin [" "$t"
t="$(trace credential reseal)"
check_has "credential reseal runs edit-config.sh --json --reseal" "edit-config [--json] [--reseal]" "$t"
for v in "" Migrate seal tpm --reseal "migrate extra"; do
    # shellcheck disable=SC2086
    refused "credential refuses '${v}'" credential $v
done
refused "credential refuses a second argument" credential migrate reseal
make_fake "$T/engine/edit-config-old.sh" edit-config-old
t="$(CONFIG_SCRIPT="$T/engine/edit-config-old.sh"; trace credential reseal)"
check_has "credential refuses an engine without --reseal" \
    "edit-config-old.sh in the engine copy has no --reseal (it is older than this helper): run update-scripts.sh, then try again" "$t"
rm -rf "$T/audit"
trace credential migrate >/dev/null
check "credential is audited" "1" "$(grep -c '"sub":"credential","args":"migrate","phase":"start"' "$T/audit/audit.log" 2>/dev/null)"
make_fake "$T/engine/edit-config.sh" edit-config

# ---- Other subcommands keep working -------------------------------------------------
fixture unified
t="$(trace firewall-port 49590/udp on)"
check_has "firewall-port argv" "firewall-setup [--json] [--port] [49590/udp] [on]" "$t"
refused "firewall-port refuses a port outside the list" firewall-port 22/tcp on
t="$(trace firewall-status)"
check_has "firewall-status argv" "firewall-setup [--json] [--status]" "$t"
t="$(trace caddy-status)"
check_has "caddy-status argv" "install-caddy [--json] [--phase=status]" "$t"
t="$(trace rpc-disable)"
check_has "rpc-disable argv" "install-caddy [--json] [--phase=rpc-disable]" "$t"
t="$(trace docker-logs tn-node 50)"
check_has "docker-logs argv" "docker [logs] [--tail] [50] [tn-node]" "$t"
t="$(trace set-logrotate 2G)"
check_has "set-logrotate hands the size and the config path to tn_install_logrotate" \
    "lib tn_install_logrotate [2G] file=[${LOGROTATE_CONF}]" "$t"
check_has "set-logrotate prints ok" "ok" "$t"
printf 'old\n' > "${LOG_DIR}/telcoin.log.1"
t="$(trace clear-rotated)"
check_has "clear-rotated removes rotated logs only" "removed 1" "$t"
check_has "clear-rotated leaves the live log" "/var/log/telcoin/telcoin.log:" "$t"

# ---- firewall-enable: the engine's defaults, with a checked SSH source list -------------
# shellcheck disable=SC2016
make_fake "$T/engine/firewall-setup.sh" firewall-setup '# --ssh-from
echo "cwd [$(pwd)]" >> "'"$T"'/calls.log"'
fixture unified
t="$(trace firewall-enable)"
check_has "firewall-enable without sources" "firewall-setup [--json] [--enable]" "$t"
check_has "firewall-enable runs the engine from /" "cwd [/]" "$t"
t="$(trace firewall-enable 203.0.113.7)"
check_has "firewall-enable with one address" "firewall-setup [--json] [--enable] [--ssh-from] [203.0.113.7]" "$t"
t="$(trace firewall-enable 203.0.113.0/24,198.51.100.7/32,2001:db8::/32)"
check_has "firewall-enable with three sources" \
    "firewall-setup [--json] [--enable] [--ssh-from] [203.0.113.0/24,198.51.100.7/32,2001:db8::/32]" "$t"
sixteen="$(printf '10.0.0.%s,' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)"
t="$(trace firewall-enable "${sixteen%,}")"
check_has "firewall-enable takes 16 sources" "rc=0" "$t"
seventeen="${sixteen}10.0.0.17"
for bad in 0.0.0.0/0 0.0.0.0 ::/0 :: 10.0.0.0/7 10.0.0.0/0 010.0.0.1 10.0.0.256 10.0.0.1/33 \
           10.0.0.1/08 2001:db8::/129 /etc/passwd etc/passwd 10.0.0.1,,10.0.0.2 ,10.0.0.1 10.0.0.1, \
           "10.0.0.1;id" 'a$(id)' "$seventeen" "10.0.0.1/8/8"; do
    refused "firewall-enable refuses '$(label "$bad")'" firewall-enable "$bad"
done
refused "firewall-enable refuses a third argument" firewall-enable 10.0.0.1 10.0.0.2 10.0.0.3
refused "firewall-enable refuses --ssh-anywhere" firewall-enable --ssh-anywhere
make_fake "$T/engine/firewall-old.sh" firewall-old
t="$(FIREWALL_SCRIPT="$T/engine/firewall-old.sh"; trace firewall-enable 10.0.0.1)"
check_has "firewall-enable with sources refuses an engine without --ssh-from" \
    "firewall-old.sh in the engine copy has no --ssh-from (it is older than this helper): run update-scripts.sh, then try again" "$t"
t="$(HELPER_LIB="$T/nolib/common.sh"; trace firewall-enable 10.0.0.1)"
check_has "firewall-enable with sources needs the library check" \
    "the engine library ($T/nolib/common.sh) is missing or has no validate_health_src: run update-scripts.sh, then try again" "$t"
make_fake "$T/engine/firewall-setup.sh" firewall-setup

# ---- Generic argument check ----------------------------------------------------------
fixture unified
refused "an argument with a space is refused" set-hostname "a b"
refused "an argument with a newline is refused" set-hostname "$(printf 'a\nb')"
refused "an argument with a tab is refused" config-set state_export "$(printf '5\t')"
refused "a leading dash is refused" update-prepare --force
refused "a leading dash is refused (set-hostname)" set-hostname -x
refused "a surplus argument is refused (journal-tail)" journal-tail 5 6
refused "an argument to a no-argument subcommand is refused" quorum-check extra
long="$(printf '%0600d' 0)"
refused "an argument over 512 bytes is refused" set-hostname "$long"

# ---- update-prepare takes only a release tag of the node's network -------------------
fixture unified
t="$(trace update-prepare v0.16.0-adiri)"
check_has "update-prepare accepts a testnet release tag" \
    "update-node [--json] [--prepare] [--ref] [v0.16.0-adiri]" "$t"
t="$(trace update-prepare v0.17.0-adiri-rc1)"
check_has "update-prepare accepts a named testnet release candidate" \
    "update-node [--json] [--prepare] [--ref] [v0.17.0-adiri-rc1]" "$t"
for r in main feature/x v0.16.0 v0.16.0-adiri-hotfix v0.16-adiri 5535ef1f0425973bd81ef3162f3d07219c3456d0 \
         V0.16.0-adiri "v0.16.0-adiri/../x" v0.17.0-adiri-rc0 v0.17.0-adiri-rc01 v0.17.0-adiri-rc v0.17.0-rc1; do
    refused "update-prepare refuses $r on testnet" update-prepare "$r"
done
printf 'NETWORK=mainnet\n' > "${ETC_DIR}/.node-meta"
t="$(trace update-prepare v1.0.0)"
check_has "update-prepare accepts a mainnet release tag" "update-node [--json] [--prepare] [--ref] [v1.0.0]" "$t"
refused "update-prepare refuses a testnet tag on mainnet" update-prepare v1.0.0-adiri
refused "update-prepare refuses a release candidate on mainnet" update-prepare v1.0.0-rc1
printf 'NETWORK=devnet\n' > "${ETC_DIR}/.node-meta"
refused "update-prepare refuses on devnet" update-prepare v1.0.0
printf 'NETWORK=testnet\nNETWORK=mainnet\n' > "${ETC_DIR}/.node-meta"
refused "update-prepare refuses a duplicated NETWORK" update-prepare v1.0.0

# ---- Audit trail ---------------------------------------------------------------------
rm -rf "$T/audit"
fixture unified
trace config-set state_export 7 >/dev/null
trace config-set metrics 0.0.0.0:9101 >/dev/null
trace meta-cat >/dev/null
audit="$(cat "$T/audit/audit.log" 2>/dev/null)"
check "audit: one start line per mutating call, one refused line per refusal" "3" "$(printf '%s\n' "$audit" | grep -c .)"
check_has "audit: the accepted call" \
    "$(printf '%s\n' "$audit" | grep '"args":"state_export 7","phase":"start"')" "$audit"
check "audit: the refusal names its reason" "1" \
    "$(printf '%s\n' "$audit" | grep -c '"phase":"refused","sudo_uid":"[^"]*","detail":"invalid metrics address')"
check_lacks "audit: read-only calls are not logged" '"sub":"meta-cat"' "$audit"
check "audit: the log is not group or world readable" "600" "$(stat -c %a "$T/audit/audit.log" 2>/dev/null)"
rm -rf "$T/audit"
trace update-prepare "$(printf 'a b\tc')" >/dev/null
trace config-set verbosity -vvv "$(printf 'ex\ttra')" x >/dev/null
trace meta-cat "$(printf 'x\ty')" >/dev/null
audit="$(cat "$T/audit/audit.log" 2>/dev/null)"
check "audit: a call refused by the generic checks leaves one refused line each" "2" \
    "$(printf '%s\n' "$audit" | grep -c '"phase":"refused"')"
check_has "audit: the generic refusal names the subcommand, not the arguments" \
    "$(printf '%s\n' "$audit" | grep '"sub":"update-prepare","args":"","phase":"refused"')" "$audit"
check "audit: a control character in a refused call is written as a space" "1" \
    "$(printf '%s\n' "$audit" | grep -c '"detail":"too many arguments for config-set: verbosity -vvv ex tra x"')"
check_lacks "audit: a refused read-only call is not logged" '"sub":"meta-cat"' "$audit"

# ---- Read-only views --------------------------------------------------------------------
fixture unified
printf 'PRIMARY_LISTENER_MULTIADDR=/ip4/10.0.0.5/udp/49590/quic-v1\nWORKER_LISTENER_MULTIADDR=/ip4/10.0.0.5/udp/49594/quic-v1\nTN_RPC_ADDR=127.0.0.1\nOTHER=x\n' > "${ETC_DIR}/node.env"
t="$(trace node-env-cat)"
check_has "node-env-cat prints the primary listener" "PRIMARY_LISTENER_MULTIADDR=/ip4/10.0.0.5/udp/49590/quic-v1" "$t"
check_has "node-env-cat prints TN_RPC_ADDR" "TN_RPC_ADDR=127.0.0.1" "$t"
check "node-env-cat prints only the three keys" "3" "$( (set -euo pipefail; main node-env-cat) | grep -c .)"
t="$(trace journal-tail 50)"
check_has "journal-tail argv" "journalctl [-u] [telcoin] [-o] [cat] [-n] [50] [--no-pager]" "$t"
t="$(trace journal-follow)"
check_has "journal-follow argv" "journalctl [-u] [telcoin] [-o] [cat] [-n] [0] [-f] [--no-pager]" "$t"
for n in 0 abc 200001 01; do
    refused "journal-tail refuses $n" journal-tail "$n"
done
t="$(trace quorum-check)"
check_has "quorum-check asks the library guard about the local RPC, never overriding it" \
    "lib tn_committee_down_guard [http://127.0.0.1:8545] allow=[0]" "$t"
check_has "quorum-check reports the guard's answer" '{"available":true,"rc":0,"detail":"guard says 0"}' "$t"
t="$(export TN_TEST_LIB_RC=1; trace quorum-check)"
check_has "quorum-check reports a refusal" '{"available":true,"rc":1,"detail":"guard says 1"}' "$t"

# ---- host-audit: check-node.sh --audit, read-only, no secret in its output ----------
# The real check-node.sh and library against a fake root (TN_ROOT_PREFIX) whose
# node keeps its passphrase in the root-only file: the audit names the method
# and the files, never the value.
fixture unified
make_fake "$T/engine/check-node.sh" check-node '# --audit'
t="$(CHECK_SCRIPT="$T/engine/check-node.sh"; trace host-audit)"
check_has "host-audit runs check-node.sh --audit" "check-node [--audit]" "$t"
refused "host-audit takes no argument" host-audit extra
make_fake "$T/engine/check-old.sh" check-old
t="$(CHECK_SCRIPT="$T/engine/check-old.sh"; trace host-audit)"
check_has "host-audit refuses a check-node.sh without --audit" \
    "check-old.sh in the engine copy has no --audit (it is older than this helper): run update-scripts.sh, then try again" "$t"
t="$(CHECK_SCRIPT="$T/nocheck/check-node.sh"; trace host-audit)"
check_has "host-audit without check-node.sh says so" "check script not found: $T/nocheck/check-node.sh (run update-scripts.sh)" "$t"
AUD_SECRET="Zq7-audit-secret-passphrase-4411"
mkdir -p "$T/audroot/etc/telcoin"
printf 'NETWORK=testnet\nPASSPHRASE_METHOD=stdin\nVALIDATOR_ADDRESS=0x%040d\n' 0 > "$T/audroot/etc/telcoin/.node-meta"
printf '%s\n' "$AUD_SECRET" > "$T/audroot/etc/telcoin/bls-passphrase"
printf 'TN_BLS_PASSPHRASE=%s\n' "$AUD_SECRET" > "$T/audroot/etc/telcoin/bls-passphrase.env"
chmod 600 "$T/audroot/etc/telcoin/bls-passphrase" "$T/audroot/etc/telcoin/bls-passphrase.env"
t="$(export TN_ROOT_PREFIX="$T/audroot"; CHECK_SCRIPT="${TEST_DIR}/../../check-node.sh"; trace host-audit)"
check_has "host-audit reports the passphrase method" \
    "warn  BLS passphrase: plaintext root-only file; encrypt it with edit-config.sh --migrate-credential" "$t"
check_lacks "host-audit never prints the passphrase" "$AUD_SECRET" "$t"
check_lacks "host-audit prints no part of it either" "audit-secret" "$t"

# ---- Start-script resolution (current layout) ---------------------------------------
fixture none
mkdir -p "$UNIT_DIR" "$LIBEXEC_DIR"
printf '[Service]\nExecStart=%s\n' "${LIBEXEC_DIR}/tn-start" > "${UNIT_DIR}/telcoin.service"
printf '#!/bin/bash\nexec /usr/local/bin/telcoin-network node --http\n' > "${LIBEXEC_DIR}/tn-start"
check "node_wrapper resolves the libexec start script" "${LIBEXEC_DIR}/tn-start" "$(node_wrapper)"
printf '[Service]\nExecStart=%s\n' "${LIBEXEC_DIR}/tn-start-docker" > "${UNIT_DIR}/telcoin.service"
printf '#!/bin/bash\nexec docker run x\n' > "${LIBEXEC_DIR}/tn-start-docker"
check "node_wrapper resolves the Docker start script" "${LIBEXEC_DIR}/tn-start-docker" "$(node_wrapper)"
printf '[Service]\nExecStart=/usr/bin/evil\n' > "${UNIT_DIR}/telcoin.service"
check "node_wrapper ignores another ExecStart" "${OPT_DIR}/start-telcoin.sh" "$(node_wrapper)"

# ---- Logs: clear, rotation ---------------------------------------------------------------
fixture unified
mv "${LOG_DIR}/telcoin.log" "${LOG_DIR}/real.log"
ln -s "${LOG_DIR}/real.log" "${LOG_DIR}/telcoin.log"
refused "log-clear refuses a symlinked log file" log-clear
check "log-clear left the symlink target alone" "a log line" "$(cat "${LOG_DIR}/real.log")"
fixture unified
t="$(trace log-clear)"
check_has "log-clear in a dir the root check refuses runs as its owner" \
    "run_as [svc] [truncate] [-s] [0] [--] [${LOG_DIR}/telcoin.log]" "$t"
refused "set-logrotate refuses 10X" set-logrotate 10X
refused "set-logrotate refuses 1g" set-logrotate 1g
refused "set-logrotate refuses an empty size" set-logrotate ""
fixture unified
t="$(trace logrotate-seed)"
check_has "logrotate-seed calls tn_install_logrotate without a size (keep or default)" \
    "lib tn_install_logrotate file=[${LOGROTATE_CONF}]" "$t"
# The library refuses (rc 1) while the telcoin-log group is missing: the call
# still fails, and says to run the ownership migration.
t="$(_lib_call() { return 1; }; getent() { return 2; }; trace set-logrotate 1G)"
check_has "set-logrotate without the log group fails" "rc=1" "$t"
check_has "set-logrotate without the log group says how to migrate" \
    "could not write ${LOGROTATE_CONF}: the telcoin-log group does not exist yet. Run update-node.sh or edit-config.sh once (as root) to migrate the node's file ownership, then try again." "$t"
t="$(_lib_call() { return 1; }; getent() { return 2; }; trace logrotate-seed)"
check_has "logrotate-seed without the log group says how to migrate" \
    "could not write ${LOGROTATE_CONF}: the telcoin-log group does not exist yet. Run update-node.sh or edit-config.sh once (as root) to migrate the node's file ownership, then try again." "$t"
t="$(_lib_call() { return 1; }; getent() { return 0; }; trace set-logrotate 1G)"
check_has "another library failure keeps the plain message" "could not write ${LOGROTATE_CONF} (rc 1)" "$t"

# ---- set-hostname writes as the service account ------------------------------------------
fixture unified
printf 'listen: x\nhostname: "old"\nother: y\n' > "${VAR_DIR}/network-config"
t="$(trace set-hostname newname)"
check_has "set-hostname reads network-config as the service account" \
    "run_as [svc] [cat] [--] [${VAR_DIR}/network-config]" "$t"
check_has "set-hostname writes network-config as the service account" \
    "run_as [svc] [mv] [-f] [--] [${VAR_DIR}/network-config.tn-new] [${VAR_DIR}/network-config]" "$t"
check "set-hostname replaces only the hostname line" \
    "$(printf 'listen: x\nhostname: "newname"\nother: y')" "$(cat "${VAR_DIR}/network-config")"
path_owner() { echo "root:root"; }
refused "set-hostname refuses a root-owned data dir" set-hostname other
path_owner() { echo "svc:svc"; }

# ---- Docker views: only a detected Telcoin Network container ----------------------------
fixture unified
# refused_after_ps <name> <args...> -- refused, with docker ps the only call.
refused_after_ps() {
    local name="$1" t
    shift
    t="$(trace "$@")"
    CHECKS=$((CHECKS + 1))
    if [[ "$(printf '%s\n' "$t" | head -1)" != "rc=0" ]] && ! grep -v '^docker \[ps\]' "$T/calls.log" | grep -q .; then
        printf 'ok    %s\n' "$name"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n' "$name"
    printf '%s\n' "$t" | sed 's/^/        /'
    return 1
}
t="$(trace docker-detect)"
check "docker-detect lists the containers of the library's repositories, by digest or by tag" \
    "$(printf 'rc=0\ntn-node\nobserver\ntnt\ntnm\ntnd')" "$(printf '%s\n' "$t" | sed -n '1,/^--- calls$/p' | sed '$d')"
refused_after_ps "docker-status refuses a container docker-detect does not list" docker-status other
refused_after_ps "docker-status refuses a look-alike repository" docker-status fork
t="$(trace docker-status observer)"
check_has "docker-status takes a legacy-repository container" "rc=0" "$t"
t="$(trace docker-status tnd)"
check_has "docker-status takes a dev package container" "rc=0" "$t"
refused_after_ps "docker-logs refuses an unknown container" docker-logs nope 10
refused_after_ps "docker-logs refuses a zero line count" docker-logs tn-node 0
t="$(trace docker-status tn-node)"
check_lacks "docker-status never asks for Config.Env" "Env" "$t"
t="$(trace docker-logs-full tn-node)"
check_has "docker-logs-full is capped" "docker [logs] [--tail] [200000] [tn-node]" "$t"

# ---- Jaeger publishes on loopback only ---------------------------------------------------
fixture none
t="$(trace jaeger-start)"
check_has "jaeger-start binds loopback ports, drops capabilities" \
    "docker [run] [-d] [--name] [jaeger] [--restart] [no] [-p] [127.0.0.1:16686:16686] [-p] [127.0.0.1:4317:4317] [--memory] [512m] [--pids-limit] [256] [--cap-drop] [ALL] [--security-opt] [no-new-privileges] [${JAEGER_IMAGE}]" "$t"

# ---- The shared library: required, root-owned ----------------------------------------------
LIB_SAVE="$HELPER_LIB"
LIB_REQUIRE_ROOT=1
# A copy of the library owned by someone other than root, whoever runs the test
# (as root, the copy is handed to uid 65534; the checkout itself may be root's).
mkdir -p "$T/lib-not-root"
cp "${TEST_DIR}/../../lib/common.sh" "$T/lib-not-root/common.sh"
if [[ $EUID -eq 0 ]]; then
    chown 65534 "$T/lib-not-root" "$T/lib-not-root/common.sh"
fi
HELPER_LIB="$T/lib-not-root/common.sh"
check "a library not owned by root is not used" "unusable" "$(_lib_usable && echo usable || echo unusable)"
LIB_REQUIRE_ROOT=0
HELPER_LIB="${TEST_DIR}/../../lib/common.sh"
check "_lib_call reports a missing function as 127" "127" "$(_lib_call tn_no_such_function; echo $?)"
# Without the library (or with one lacking the function) each check the engine
# owns refuses the call and names the fix; nothing runs.
LIB_MSG="is missing or has no"
for c in "update-prepare|v0.16.0-adiri|tn_release_tag_ok" "set-logrotate|1G|tn_install_logrotate" \
         "logrotate-seed||tn_install_logrotate" "quorum-check||tn_committee_down_guard"; do
    sub="${c%%|*}"; rest="${c#*|}"; arg="${rest%%|*}"; fn="${rest#*|}"
    for lib in "$T/nolib/common.sh" "$T/lib-not-root/common.sh"; do
        HELPER_LIB="$lib"
        [[ "$lib" == "$T/nolib/common.sh" ]] || LIB_REQUIRE_ROOT=1
        fixture unified
        if [[ -n "$arg" ]]; then t="$(trace "$sub" "$arg")"; else t="$(trace "$sub")"; fi
        check_has "$sub without a usable library refuses ($(basename "${lib%/*}"))" \
            "the engine library (${lib}) ${LIB_MSG} ${fn}: run update-scripts.sh, then try again" "$t"
        check_lacks "$sub without a usable library runs nothing ($(basename "${lib%/*}"))" "[" \
            "$(printf '%s\n' "$t" | sed -n '/^--- calls$/,/^--- files$/p' | sed '1d;$d')"
        LIB_REQUIRE_ROOT=0
    done
done
HELPER_LIB="$T/nolib/common.sh"
fixture none
t="$(export TN_SETUP_NETWORK=testnet; trace setup-keygen < "$T/pass-in")"
check_has "setup-keygen without the library refuses" \
    "the engine library (${HELPER_LIB}) ${LIB_MSG} tn_service_user_ok: run update-scripts.sh, then try again" "$t"
t="$(export TN_SETUP_NETWORK=testnet TN_SETUP_INSTALL_METHOD=docker TN_SETUP_DOCKER_IMAGE="${GHCR_REPO}@sha256:${DIGEST}"; trace setup-keygen < "$T/pass-in")"
check_lacks "setup-keygen without the library never reaches setup-node" "setup-node [" "$t"
HELPER_LIB="${TEST_DIR}/../../lib/common.sh"
check "with the library: passphrase_ok refuses a 15-byte mainnet value" "1" \
    "$(passphrase_ok abcdefghijklmno mainnet; echo $?)"
check "with the library: passphrase_ok takes a 16-byte mainnet value" "0" \
    "$(passphrase_ok abcdefghijklmnop mainnet; echo $?)"
# One writer for the rotation config: set-logrotate and logrotate-seed write
# exactly what a direct tn_install_logrotate call writes. The library writes as
# root into a root-owned directory and needs the telcoin-log group, so this runs
# only as root in a throwaway container (TN_UI_TEST_ROOT=1, group present); it
# writes under /var/lib and removes what it made.
if [[ $EUID -eq 0 && "${TN_UI_TEST_ROOT:-}" == 1 ]] && getent group telcoin-log >/dev/null 2>&1; then
    RD="$(mktemp -d /var/lib/tn-ui-logrotate.XXXXXX)"
    LOGROTATE_CONF="${RD}/via-helper"
    t="$(trace set-logrotate 2G)"
    check_has "set-logrotate with the real library succeeds" "rc=0" "$t"
    # shellcheck source=/dev/null
    (source "$HELPER_LIB" >/dev/null 2>&1; TN_LOGROTATE_FILE="${RD}/via-lib" tn_install_logrotate 2G) >/dev/null 2>&1
    check "set-logrotate writes what tn_install_logrotate writes" "$(cat "${RD}/via-lib" 2>/dev/null)" "$(cat "${RD}/via-helper" 2>/dev/null)"
    check_has "the rotation config carries the size" "    size 2G" "$(cat "${RD}/via-helper" 2>/dev/null)"
    rm -f "${RD}/via-helper" "${RD}/via-lib"
    trace logrotate-seed >/dev/null
    # shellcheck source=/dev/null
    (source "$HELPER_LIB" >/dev/null 2>&1; TN_LOGROTATE_FILE="${RD}/via-lib" tn_install_logrotate) >/dev/null 2>&1
    check "logrotate-seed writes what tn_install_logrotate writes" "$(cat "${RD}/via-lib" 2>/dev/null)" "$(cat "${RD}/via-helper" 2>/dev/null)"
    trace set-logrotate 3G >/dev/null
    trace logrotate-seed >/dev/null
    check_has "logrotate-seed keeps a size set before" "    size 3G" "$(cat "${RD}/via-helper" 2>/dev/null)"
    ln -s /etc/passwd "${RD}/evil"
    LOGROTATE_CONF="${RD}/evil" refused "set-logrotate refuses a symlinked config" set-logrotate 1G
    check_lacks "the symlink target was not written" "size 1G" "$(cat /etc/passwd)"
    rm -rf "$RD"
    LOGROTATE_CONF="$T/root/etc/logrotate.d/telcoin"
else
    printf 'SKIP  set-logrotate vs tn_install_logrotate (needs root, TN_UI_TEST_ROOT=1 and the telcoin-log group)\n'
fi
HELPER_LIB="$LIB_SAVE"

# UI-S firewall
# ---- firewall-enable: a P2P source list after the SSH one -----------------------------
# The second argument is the P2P list, passed as --p2p-from with the SSH list's
# checks; "-" (or nothing) in the first place means no SSH list. A list that
# starts with / is refused before the per-entry checks: the engine would read it
# as a file.
# shellcheck disable=SC2016
make_fake "$T/engine/firewall-setup.sh" firewall-setup '# --ssh-from --p2p-from
echo "cwd [$(pwd)]" >> "'"$T"'/calls.log"'
fixture unified
t="$(trace firewall-enable 203.0.113.7)"
check_has "firewall-enable with SSH only" "firewall-setup [--json] [--enable] [--ssh-from] [203.0.113.7]" "$t"
check_lacks "firewall-enable with SSH only passes no P2P list" "[--p2p-from]" "$t"
t="$(trace firewall-enable 203.0.113.0/24 198.51.100.0/24,2001:db8::/32)"
check_has "firewall-enable with SSH and P2P lists" \
    "firewall-setup [--json] [--enable] [--ssh-from] [203.0.113.0/24] [--p2p-from] [198.51.100.0/24,2001:db8::/32]" "$t"
check_has "firewall-enable with a P2P list runs the engine from /" "cwd [/]" "$t"
t="$(trace firewall-enable - 198.51.100.7)"
check_has "firewall-enable with a P2P list alone ('-' for SSH)" \
    "firewall-setup [--json] [--enable] [--p2p-from] [198.51.100.7]" "$t"
t="$(trace firewall-enable "" 198.51.100.7)"
check_has "firewall-enable with a P2P list alone (empty SSH)" \
    "firewall-setup [--json] [--enable] [--p2p-from] [198.51.100.7]" "$t"
t="$(trace firewall-enable -)"
check_has "firewall-enable with '-' alone gives no list" "firewall-setup [--json] [--enable]" "$t"
check_lacks "firewall-enable with '-' alone passes no --ssh-from" "[--ssh-from]" "$t"
t="$(trace firewall-enable - "${sixteen%,}")"
check_has "firewall-enable takes 16 P2P sources" "rc=0" "$t"
for bad in 0.0.0.0/0 0.0.0.0 ::/0 :: 10.0.0.0/7 010.0.0.1 10.0.0.256 10.0.0.1/33 2001:db8::/129 \
           etc/passwd 10.0.0.1,,10.0.0.2 ,10.0.0.1 10.0.0.1, "10.0.0.1;id" 'a$(id)' "$seventeen" \
           "10.0.0.1/8/8" - --p2p-anywhere /etc/passwd /10.0.0.0/8 /; do
    refused "firewall-enable refuses the P2P list '$(label "$bad")'" firewall-enable 203.0.113.7 "$bad"
done
t="$(trace firewall-enable 203.0.113.7 /etc/tn-p2p-sources)"
check_has "a P2P list that starts with / is refused as a file path" \
    "invalid P2P source list: /etc/tn-p2p-sources (a file path is not taken here; give addresses or CIDRs joined by commas)" "$t"
check_lacks "a P2P file path never reaches the engine" "firewall-setup [" "$t"
t="$(trace firewall-enable /etc/tn-ssh-sources)"
check_has "an SSH list that starts with / is refused as a file path" \
    "invalid SSH source list: /etc/tn-ssh-sources (a file path is not taken here; give addresses or CIDRs joined by commas)" "$t"
t="$(trace firewall-enable - 10.0.0.1,,10.0.0.2)"
check_has "a P2P value that is not a comma list is refused" \
    "invalid P2P source list (addresses or CIDRs joined by commas): 10.0.0.1,,10.0.0.2" "$t"
t="$(trace firewall-enable - 10.0.0.0/7)"
check_has "a bad P2P entry is named" \
    "invalid P2P source: 10.0.0.0/7 (an address, or a CIDR of /8 or narrower; never /0)" "$t"
t="$(trace firewall-enable - "$seventeen")"
check_has "seventeen P2P sources are refused" "too many P2P sources: 17 (at most 16)" "$t"
t="$(trace firewall-enable 0.0.0.0/0 198.51.100.7)"
check_has "a bad SSH list is refused before the P2P list" \
    "invalid SSH source: 0.0.0.0/0 (an address, or a CIDR of /8 or narrower; never /0)" "$t"
check_lacks "a bad SSH list with a good P2P list runs nothing" "firewall-setup [" "$t"
make_fake "$T/engine/firewall-ssh-only.sh" firewall-ssh-only '# --ssh-from'
t="$(FIREWALL_SCRIPT="$T/engine/firewall-ssh-only.sh"; trace firewall-enable 10.0.0.1 10.0.0.2)"
check_has "firewall-enable with a P2P list refuses an engine without --p2p-from" \
    "firewall-ssh-only.sh in the engine copy has no --p2p-from (it is older than this helper): run update-scripts.sh, then try again" "$t"
check_lacks "an engine without --p2p-from is not run" "firewall-ssh-only [" "$t"
t="$(HELPER_LIB="$T/nolib/common.sh"; trace firewall-enable - 10.0.0.1)"
check_has "firewall-enable with a P2P list needs the library check" \
    "the engine library ($T/nolib/common.sh) is missing or has no validate_health_src: run update-scripts.sh, then try again" "$t"
t="$(trace firewall-enable 203.0.113.7 198.51.100.7)"
check "the audit log records both lists" "yes" \
    "$(grep -q '"sub":"firewall-enable","args":"203.0.113.7 198.51.100.7","phase":"start"' "$AUDIT_LOG" && echo yes)"
make_fake "$T/engine/firewall-setup.sh" firewall-setup

# ---- No engine call carries a role flag ---------------------------------------------
all_calls="$(cat "$T/all-calls.log")"
check_lacks "no recorded call carries --observer" "[--observer]" "$all_calls"
check_lacks "no recorded call carries --validator" "[--validator]" "$all_calls"

printf '\n%s checks, %s failed (bash %s)\n' "$CHECKS" "$FAILS" "$BASH_VERSION"
if [[ $FAILS -ne 0 ]]; then
    exit 1
fi
