#!/usr/bin/env bash
# =============================================================================
# tools/tests/update_apply_recheck_test.sh -- update-node.sh runs the release
# floor and downgrade checks again at apply time (apply_recheck, issue #96) in
# apply_source_update, json_apply_source, apply_docker_update and
# json_apply_docker: after the pending state is read and before any backup,
# storage_migration_begin, epoch wait or stop. A refusal returns 1 and leaves
# the pending state and the node alone; in --json mode it ends with exactly one
# done event with "phase":"apply". The two source paths also back up the launch
# files before the epoch wait and the stop, while the node still runs.
#
#   bash tools/tests/update_apply_recheck_test.sh
#   docker run --rm -v "$PWD:/w" -w /w bash:3.2 bash tools/tests/update_apply_recheck_test.sh
#
# Every function the four paths call up to the stop is a stand-in that writes
# its name to an order log and its arguments to an argument log; the floor and
# downgrade stand-ins refuse on request the way the real ones report. The
# install (source) and image swap (docker) stand-ins fail, so each path ends
# right after the stop and nothing touches the host. A copy of update-node.sh
# without its last line is sourced at the top level. DEFAULT_INSTALL_DIR is a
# readonly /opt/telcoin, so in the copy the installed binary path of the two
# source applies gets the fixture prefix (TN_ROOT_PREFIX). Maintainer tooling
# (not updater-tracked). bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
T="$TN_TEST_TMP"
mkdir -p "$T/h" "$T/root/etc/telcoin" "$T/root/opt/telcoin" "$T/built"
# shellcheck disable=SC2016
INST_OLD='local installed="${DEFAULT_INSTALL_DIR}/telcoin-network"'
# shellcheck disable=SC2016
INST_NEW='local installed="${TN_ROOT_PREFIX}${DEFAULT_INSTALL_DIR}/telcoin-network"'
awk -v old="$INST_OLD" -v new="$INST_NEW" '
    $0 == "main \"$@\"" { next }
    {
        i = index($0, old)
        if (i > 0) {
            $0 = substr($0, 1, i - 1) new substr($0, i + length(old))
        }
        print
    }
' "$TN_TEST_REPO/update-node.sh" > "$T/h/update-node.sh"
ln -s "$TN_TEST_REPO/lib" "$T/h/lib"
TN_ROOT_PREFIX="$T/root"
tn_test_pre_common
# shellcheck source=/dev/null
source "$T/h/update-node.sh"
tn_test_post_common
: > "$T/root/etc/telcoin/.node-meta"

# run CMD [ARG...] -- OUT, ERR and RC get the command's stdout, stderr and rc.
run() {
    OUT="$("$@" 2>"$T/.err")"
    RC=$?
    ERR="$(cat "$T/.err")"
}
has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}
# count FILE TEXT -- the number of lines of FILE that contain TEXT.
count() { awk -v p="$2" 'index($0, p) > 0 { n++ } END { print n + 0 }' "$1"; }
# order -- the order log on one line; order_to_stop -- the same up to the stop.
order() { awk '{ printf "%s%s", s, $0; s = " " } END { print "" }' "$T/order"; }
order_to_stop() {
    awk '{ printf "%s%s", s, $0; s = " " } $0 == "stop" { exit } END { print "" }' "$T/order"
}
# before A B -- yes when A is in the order log before the first B.
before() {
    awk -v a="$1" -v b="$2" '
        $0 == a && ia == 0 { ia = NR }
        $0 == b && ib == 0 { ib = NR }
        END { if (ia > 0 && ib > 0 && ia < ib) print "yes"; else print "no" }
    ' "$T/order"
}
# args NAME -- the arguments each call of the stand-in NAME got, one per line.
args() { awk -v n="$1" 'index($0, n " ") == 1 { print substr($0, length(n) + 2) }' "$T/args"; }
# done_lines -- the done events of a --json run; done_before_stop -- how many
# of them came before the stop step.
done_lines() { awk 'index($0, "{\"event\":\"done\"") == 1' "$T/json.log"; }
done_before_stop() {
    awk 'index($0, "\"msg\":\"Stopping ") > 0 { exit }
         index($0, "{\"event\":\"done\"") == 1 { n++ }
         END { print n + 0 }' "$T/json.log"
}
json_lines() { awk 'END { print NR }' "$T/json.log"; }

# -----------------------------------------------------------------------------
# Stand-ins
# -----------------------------------------------------------------------------
FLOOR_RC=0
DOWN_RC=0
note() { printf '%s\n' "$1" >> "$T/order"; }
# The real floor checks report a refusal through update_fail (an error event
# in --json mode, no done event) and return 1.
floor_standin() {
    local name="$1"
    shift
    note floor
    printf '%s %s|%s\n' "$name" "${1-}" "${2-}" >> "$T/args"
    if [[ "$FLOOR_RC" -ne 0 ]]; then
        update_fail "floor stand-in: ${1-} is below the floor. Nothing was changed."
        return 1
    fi
    return 0
}
update_floor_check() { floor_standin update_floor_check "$@"; }
docker_floor_check() { floor_standin docker_floor_check "$@"; }
# The real downgrade check sends its own error and done events in --json mode.
update_downgrade_check() {
    local msg
    note downgrade
    printf 'update_downgrade_check %s|%s|%s|%s\n' "${1-}" "${2-}" "${3-}" "${4-}" >> "$T/args"
    if [[ "$DOWN_RC" -eq 0 ]]; then
        return 0
    fi
    msg="downgrade stand-in: ${2-} is older than ${1-}."
    if [[ "$JSON_MODE" == "true" ]]; then
        json_event error "$msg"
        json_emit "{\"event\":\"done\",\"ok\":false,\"phase\":\"$(json_escape "${4:-prepare}")\",\"downgrade\":true,\"storage_downgrade\":false,\"msg\":\"$(json_escape "$msg")\"}"
    else
        print_error "$msg"
    fi
    return 1
}
detect_network() { printf 'net-bin\n'; }
image_network() { printf 'net-img\n'; }
detect_current_docker_image() { printf 'reg.example/tn:v0.9.0-cur\n'; }
docker_current_tag() {
    printf 'docker_current_tag %s\n' "${1-}" >> "$T/args"
    printf 'v0.9.0-cur\n'
}
installed_source_ref() { printf 'v0.9.0-inst\n'; }
read_pending_state() { cat "$(pending_state_path)"; }
storage_migration_begin() { note storage; return 0; }
validator_downtime_warning_if_applicable() { note downtime; return 0; }
apply_root_dir_refusal() { return 1; }
backup_installed_binary() { note bin_backup; BIN_BK_PATH="$T/bk/telcoin-network"; return 0; }
launch_backup_all() { note launch_backup; return 0; }
docker_launch_file() { printf '%s\n' "$T/launch"; }
update_swap_precheck() { return 0; }
backup_unit_file() { note unit_backup; return 0; }
update_epoch_wait() { note epoch; return 0; }
wait_for_service_stopped() { note stop; return 0; }
tn_install_root_binary() { note install; return 1; }
update_swap_image() { note swap; return 1; }
restore_unit_file() { note unit_restore; return 0; }
restore_installed_binary() { note bin_restore; return 0; }
storage_migration_mark_started() { note mark_started; return 0; }
start_service() { note start; return 0; }
systemctl() { return 0; }

# -----------------------------------------------------------------------------
# Fixtures
# -----------------------------------------------------------------------------
check "copy: both source applies take the installed binary under the fixture" 2 \
    "$(count "$T/h/update-node.sh" "$INST_NEW")"
printf 'old\n' > "$T/root/opt/telcoin/telcoin-network"
printf 'new\n' > "$T/built/telcoin-network"
BUILT_HASH="$(sha256sum "$T/built/telcoin-network" | awk '{print $1}')"
P="$(pending_state_path)"
SRC_STATE="PHASE=build_complete
INSTALL_METHOD=source
OLD_REF=v0.9.0
NEW_REF=v0.10.0
NEW_VERSION=telcoin-network 0.10.0
BUILT_BINARY=$T/built/telcoin-network
BUILT_HASH=$BUILT_HASH
PREPARED_AT=2026-12-01T10:00:00Z"
DOCKER_STATE="PHASE=pull_complete
INSTALL_METHOD=docker
OLD_IMAGE=reg.example/tn:v0.9.0
NEW_IMAGE=reg.example/tn:v0.10.0
PULLED_IMAGE_ID=sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
OLD_REF=v0.9.0
NEW_REF=v0.10.0"

# drive FN MODE STATE -- plant STATE as the pending update and run the apply
# path FN (MODE plain or json) with empty logs.
drive() {
    printf '%s\n' "$3" > "$P"
    : > "$T/order"
    : > "$T/args"
    : > "$T/json.log"
    if [[ "$2" == "json" ]]; then
        exec 3>"$T/json.log"
        JSON_MODE=true
        run "$1"
        JSON_MODE=false
        exec 3>&-
    else
        run "$1"
    fi
}

# recheck_cases FN MODE STATE KIND EXPECT -- the pass, floor refusal and
# downgrade refusal runs of one apply path. EXPECT is the order log up to the
# stop when both checks pass.
recheck_cases() {
    local n="$1" mode="$2" state="$3" kind="$4" expect="$5"

    FLOOR_RC=0
    DOWN_RC=0
    drive "$n" "$mode" "$state"
    check "$n: floor and downgrade run before any backup, epoch wait or stop" "$expect" "$(order_to_stop)"
    if [[ "$kind" == "docker" ]]; then
        check "$n: docker_floor_check gets the pending tag and the image network" \
            "v0.10.0|net-img" "$(args docker_floor_check)"
        check "$n: docker_current_tag gets the running image" \
            "reg.example/tn:v0.9.0-cur" "$(args docker_current_tag)"
        check "$n: update_downgrade_check gets the running tag, the pending tag, docker, apply" \
            "v0.9.0-cur|v0.10.0|docker|apply" "$(args update_downgrade_check)"
    else
        check "$n: update_floor_check gets the pending ref and the node network" \
            "v0.10.0|net-bin" "$(args update_floor_check)"
        check "$n: update_downgrade_check gets the installed ref, the pending ref, binary, apply" \
            "v0.9.0-inst|v0.10.0|binary|apply" "$(args update_downgrade_check)"
        check "$n: the launch files are backed up before the epoch wait" yes "$(before launch_backup epoch)"
        check "$n: the launch files are backed up before the stop" yes "$(before launch_backup stop)"
    fi
    if [[ "$mode" == "json" ]]; then
        check "$n: no done event before the stop when both checks pass" 0 "$(done_before_stop)"
    fi

    FLOOR_RC=1
    drive "$n" "$mode" "$state"
    FLOOR_RC=0
    check_rc "$n: floor refusal returns 1" 1 "$RC"
    check "$n: floor refusal ends at the floor check (no backup, epoch wait or stop)" floor "$(order)"
    check "$n: floor refusal keeps the pending state" "$state" "$(cat "$P")"
    if [[ "$mode" == "json" ]]; then
        check "$n: floor refusal sends one error event" 1 "$(count "$T/json.log" '"event":"error"')"
        check "$n: floor refusal sends exactly one done event, phase apply, with the error text" \
            '{"event":"done","ok":false,"phase":"apply","msg":"floor stand-in: v0.10.0 is below the floor. Nothing was changed."}' \
            "$(done_lines)"
        check "$n: floor refusal sends nothing else" 2 "$(json_lines)"
    else
        check "$n: floor refusal prints the reason" yes \
            "$(has "$ERR" "floor stand-in: v0.10.0 is below the floor")"
    fi

    DOWN_RC=1
    drive "$n" "$mode" "$state"
    DOWN_RC=0
    check_rc "$n: downgrade refusal returns 1" 1 "$RC"
    check "$n: downgrade refusal ends at the downgrade check (no backup, epoch wait or stop)" \
        "floor downgrade" "$(order)"
    check "$n: downgrade refusal keeps the pending state" "$state" "$(cat "$P")"
    if [[ "$mode" == "json" ]]; then
        check "$n: downgrade refusal sends one error event" 1 "$(count "$T/json.log" '"event":"error"')"
        check "$n: downgrade refusal sends exactly one done event" 1 "$(done_lines | awk 'END { print NR }')"
        check "$n: downgrade refusal done event has phase apply" yes "$(has "$(done_lines)" '"phase":"apply"')"
        check "$n: downgrade refusal sends nothing else" 2 "$(json_lines)"
    else
        check "$n: downgrade refusal prints the reason" yes \
            "$(has "$ERR" "downgrade stand-in: v0.10.0 is older than")"
    fi
}

# -----------------------------------------------------------------------------
# The four apply paths
# -----------------------------------------------------------------------------
recheck_cases apply_source_update plain "$SRC_STATE" binary \
    "floor downgrade storage downtime bin_backup launch_backup epoch stop"
recheck_cases json_apply_source json "$SRC_STATE" binary \
    "floor downgrade storage bin_backup launch_backup epoch stop"
recheck_cases apply_docker_update plain "$DOCKER_STATE" docker \
    "floor downgrade storage downtime unit_backup epoch stop"
recheck_cases json_apply_docker json "$DOCKER_STATE" docker \
    "floor downgrade storage unit_backup epoch stop"

# A digest pull records no release tag: the floor check gets the pending image.
DIGEST_IMAGE="reg.example/tn@sha256:89abcdef0123456789abcdef0123456789abcdef0123456789abcdef01234567"
drive apply_docker_update plain "PHASE=pull_complete
INSTALL_METHOD=docker
OLD_IMAGE=reg.example/tn:v0.9.0
NEW_IMAGE=${DIGEST_IMAGE}
PULLED_IMAGE_ID=sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
check "apply_docker_update: with no NEW_REF the floor check gets the pending image" \
    "${DIGEST_IMAGE}|net-img" "$(args docker_floor_check)"
check "apply_docker_update: with no NEW_REF the downgrade check gets an empty target" \
    "v0.9.0-cur||docker|apply" "$(args update_downgrade_check)"
rm -f "$P"

finish
