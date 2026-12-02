#!/usr/bin/env bash
# tools/tests/update_exit_trap_test.sh -- update-node.sh between the stop and
# the start of the node (issue #96). wait_for_service_stopped marks the node as
# stopped by this run and ignores a terminal hang-up; start_service clears both.
# When the run ends in that window, update_on_exit puts the previous binary and
# launch files back and starts the node; after a one-way update reached its
# first start it puts nothing back and starts the node; when the binary cannot
# be put back the node stays stopped and the output gives the manual recovery.
# Two runs in their own bash processes take a real HUP (the run goes on to its
# end, then the EXIT trap starts the node) and a real TERM (the run ends and the
# EXIT trap starts the node). A copy of update-node.sh without its last line is
# sourced at the top level. Maintainer tooling (not updater-tracked). bash 3.2
# safe.
# shellcheck source=tools/tests/lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
T="$TN_TEST_TMP"
mkdir -p "$T/h" "$T/root/etc/telcoin" "$T/root/etc/systemd/system"
grep -v '^main "\$@"$' "$TN_TEST_REPO/update-node.sh" > "$T/h/update-node.sh"
ln -s "$TN_TEST_REPO/lib" "$T/h/lib"
TN_ROOT_PREFIX="$T/root"
tn_test_pre_common
# shellcheck source=/dev/null
source "$T/h/update-node.sh"
tn_test_post_common

UNIT_FILE="$T/root/etc/systemd/system/telcoin.service"
: > "$UNIT_FILE"
BK="$T/backup"

# Stand-ins, in a file of their own so that the two runs below source the same
# ones. systemctl keeps the unit's state in $T/state and logs the calls that
# matter to $T/log; the restore helpers log what they would put back. $T is the
# directory of the shell that sources the file.
cat > "$T/stubs.sh" <<'EOS'
LOG="$T/log"
ST="$T/state"
START_RC=0
BIN_RC=0
systemctl() {
    case "$1" in
        stop) echo inactive > "$ST" ;;
        start)
            echo start >> "$LOG"
            if [[ "$START_RC" -ne 0 ]]; then
                return "$START_RC"
            fi
            echo active > "$ST"
            ;;
        is-active)
            if [[ "$(cat "$ST")" == "active" ]]; then
                return 0
            fi
            return 3
            ;;
        reset-failed|daemon-reload) echo "$1" >> "$LOG" ;;
    esac
    return 0
}
restore_installed_binary() { echo bin >> "$LOG"; echo "binary restore note"; return "$BIN_RC"; }
launch_restore_all() { echo launch >> "$LOG"; return 0; }
restore_unit_file() { echo "unit $1" >> "$LOG"; return 0; }
binary_restore_hint() { printf 'RESTORE-HINT %s' "$1"; }
tn_release_update_lock() { :; }
tn_remove_inflight_tmp() { :; }
EOS
# shellcheck source=/dev/null
. "$T/stubs.sh"
SERVICE_NAME=telcoin

# xt_has TEXT PART -- "yes" when PART appears in TEXT, else "no".
xt_has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}

# xt_log [FILE] -- the call log (default $LOG) on one line.
xt_log() {
    local words="" line
    while IFS= read -r line; do
        words="${words:+$words }$line"
    done < "${1:-$LOG}"
    printf '%s\n' "$words"
}

# xt_reset STATE -- an empty call log, the unit in STATE, and the run state of
# a run that stopped the node and backed up nothing.
xt_reset() {
    echo "$1" > "$ST"
    : > "$LOG"
    UPDATE_STOPPED_NODE=true
    BIN_BK_PATH="" LAUNCH_BACKED=false UNIT_BK_PATH="" UNIT_BK_TARGET=""
    STORAGE_MIGRATION_STARTED=false BIN_RC=0 START_RC=0
    JSON_MODE=false JSON_DONE_SENT=false JSON_ACTION="" JSON_LAST_ERROR=""
}

# xt_exit RC -- update_on_exit as the EXIT trap of a run that ends with RC, in
# a subshell: its stdout, stderr and fd 3 (the JSON stream), then "rc N" with
# the code it returns.
xt_exit() {
    (
        exec 3>&1
        (exit "$1")
        update_on_exit 2>&1
        printf 'rc %s\n' "$?"
    )
}

# (a) Only the node's own unit opens the window: the flag and the ignored HUP.
xt_reset active
UPDATE_STOPPED_NODE=false
wait_for_service_stopped telcoin-other >/dev/null 2>&1
trap -p HUP > "$T/trap"
check "(a) another unit: flag false, HUP not ignored" "false|" "$UPDATE_STOPPED_NODE|$(cat "$T/trap")"
xt_reset active
UPDATE_STOPPED_NODE=false
wait_for_service_stopped telcoin >/dev/null 2>&1
trap -p HUP > "$T/trap"
check "(a) node unit stopped: flag true" true "$UPDATE_STOPPED_NODE"
check_has "(a) node unit stopped: HUP ignored" "trap -- '' SIGHUP" "$(cat "$T/trap")"

# (b) start_service closes the window and returns the start's rc.
rc=0
start_service >/dev/null 2>&1 || rc=$?
trap -p HUP > "$T/trap"
check "(b) start_service: rc 0, flag false, HUP trap cleared" "0 false|" "$rc $UPDATE_STOPPED_NODE|$(cat "$T/trap")"
xt_reset inactive
START_RC=5
rc=0
start_service >/dev/null 2>&1 || rc=$?
check "(b) failed start: its rc, flag false" "5 false" "$rc $UPDATE_STOPPED_NODE"

# (c) A run that fails in the window: binary, launch files, daemon-reload, start.
xt_reset inactive
BIN_BK_PATH="$BK/telcoin-network" LAUNCH_BACKED=true
UNIT_BK_PATH="$BK/telcoin.service" UNIT_BK_TARGET="$UNIT_FILE"
out="$(xt_exit 3)"
check "(c) puts the binary and the launch files back, then starts" \
    "bin launch daemon-reload reset-failed start" "$(xt_log)"
check_has "(c) rc unchanged" "rc 3" "$out"
check "(c) says it is started again on the previous files" yes \
    "$(xt_has "$out" "(rc 3); it is started again on the previous files.")"
check "(c) says the pending update is kept" yes "$(xt_has "$out" "The pending update is kept")"
check_has "(c) prints the helpers' notes" "binary restore note" "$out"
check_lacks "(c) no is-stopped warning" "is stopped: this run ended" "$out"
check "(c) unit active" active "$(cat "$ST")"

# (d) The binary cannot be put back: nothing else runs and the node stays down.
xt_reset inactive
BIN_BK_PATH="$BK/telcoin-network" LAUNCH_BACKED=true BIN_RC=1
out="$(xt_exit 3)"
check "(d) failed binary restore: no launch restore, no start" bin "$(xt_log)"
check "(d) says the node stays stopped" yes \
    "$(xt_has "$out" "the previous binary could not be put back, so it stays stopped.")"
check "(d) gives the manual recovery" yes \
    "$(xt_has "$out" "Recover manually: RESTORE-HINT ${DEFAULT_INSTALL_DIR}/telcoin-network && sudo systemctl start telcoin")"
check_lacks "(d) does not say started again" "started again" "$out"
check "(d) the is-stopped warning follows" yes \
    "$(xt_has "$out" "telcoin is stopped: this run ended before starting it again.")"

# (e) This run did not stop the node: today's warning only.
xt_reset inactive
UPDATE_STOPPED_NODE=false BIN_BK_PATH="$BK/telcoin-network"
out="$(xt_exit 3)"
check "(e) flag false: nothing put back, no start" "" "$(xt_log)"
check "(e) the is-stopped warning" yes \
    "$(xt_has "$out" "telcoin is stopped: this run ended before starting it again.")"
check_lacks "(e) does not say started again" "started again" "$out"

# (f) A one-way update reached its first start: nothing put back, start.
xt_reset inactive
STORAGE_MIGRATION_STARTED=true BIN_BK_PATH="$BK/telcoin-network" LAUNCH_BACKED=true
UNIT_BK_PATH="$BK/telcoin.service" UNIT_BK_TARGET="$UNIT_FILE"
out="$(xt_exit 3)"
check "(f) storage migration started: no restore, start" "reset-failed start" "$(xt_log)"
check "(f) says it is started again on the new release's files" yes \
    "$(xt_has "$out" "it is started again on the new release's files")"

# (g) Only the unit file was backed up: it goes back, then daemon-reload, start.
xt_reset inactive
UNIT_BK_PATH="$BK/telcoin.service" UNIT_BK_TARGET="$UNIT_FILE"
out="$(xt_exit 3)"
check "(g) unit file back, daemon-reload, start" \
    "unit $UNIT_FILE daemon-reload reset-failed start" "$(xt_log)"

# (h) --json: the message is an error event, before the done the trap sends.
xt_reset inactive
JSON_MODE=true JSON_ACTION=apply BIN_BK_PATH="$BK/telcoin-network"
out="$(xt_exit 143)"
order="$(printf '%s\n' "$out" | awk '
    /"event":"error"/ && !e { e = NR }
    /"event":"done"/ && !d { d = NR }
    END { if (e && d && e < d) print "error before done"; else print "error line " e ", done line " d }')"
check "(h) json: error event before the done" "error before done" "$order"
check "(h) json: the error event says started again" yes \
    "$(xt_has "$out" '{"event":"error","msg":"telcoin was stopped by this run, which ended before starting it again (rc 143); it is started again on the previous files.')"
check "(h) json: started" "bin daemon-reload reset-failed start" "$(xt_log)"

# The node runs already (not this run's doing): nothing put back, no start.
xt_reset active
BIN_BK_PATH="$BK/telcoin-network" LAUNCH_BACKED=true
out="$(xt_exit 3)"
check "unit active: nothing put back, no start" "" "$(xt_log)"

# Real signals. Each run sources the script copy and the stand-ins, takes the
# EXIT trap of main, stops the node, reports that it is in the window and
# sleeps. The test sends HUP to one run and TERM to the other. The two runs go
# in parallel, so the file takes about one run's time.
cat > "$T/runner.sh" <<'EOR'
# runner.sh SHARED RUN -- SHARED holds the script copy, the stand-ins and the
# unit file; RUN holds this run's call log, unit state and markers.
S="$1"
T="$2"
TN_ROOT_PREFIX="$S/root"
# shellcheck source=/dev/null
source "$S/h/update-node.sh"
# shellcheck source=/dev/null
source "$S/stubs.sh"
echo active > "$ST"
: > "$LOG"
trap update_on_exit EXIT
SERVICE_NAME=telcoin
BIN_BK_PATH="$S/backup/telcoin-network"
wait_for_service_stopped telcoin
: > "$T/ready"
sleep 6
echo ran-to-end >> "$LOG"
echo ran-to-end > "$T/marker"
EOR
mkdir -p "$T/hup" "$T/term"
"$BASH" "$T/runner.sh" "$T" "$T/hup" > "$T/hup/out" 2>&1 &
hup_pid=$!
"$BASH" "$T/runner.sh" "$T" "$T/term" > "$T/term/out" 2>&1 &
term_pid=$!
tries=0
while [[ ! -f "$T/hup/ready" || ! -f "$T/term/ready" ]] && (( tries < 10 )); do
    sleep 1
    tries=$((tries + 1))
done
kill -HUP "$hup_pid" 2>/dev/null
kill -TERM "$term_pid" 2>/dev/null
hup_rc=0
term_rc=0
# The redirection keeps the shell's "Terminated" job notice out of the output.
{
    wait "$hup_pid"
    hup_rc=$?
    wait "$term_pid"
    term_rc=$?
} 2>/dev/null
check "HUP in the window: the run goes on to its end" ran-to-end "$(cat "$T/hup/marker" 2>/dev/null)"
check "HUP: the EXIT trap starts the node after the end" \
    "ran-to-end bin daemon-reload reset-failed start" "$(xt_log "$T/hup/log")"
check_rc "HUP: rc 0" 0 "$hup_rc"
term_end=no
if [[ -f "$T/term/marker" ]]; then
    term_end=yes
fi
check "TERM in the window: the run does not reach its end" no "$term_end"
check "TERM: the log ends with start" start "$(tail -n 1 "$T/term/log")"
check "TERM: the EXIT trap puts the binary back, then starts" \
    "bin daemon-reload reset-failed start" "$(xt_log "$T/term/log")"
check_rc "TERM: rc 143" 143 "$term_rc"

finish
