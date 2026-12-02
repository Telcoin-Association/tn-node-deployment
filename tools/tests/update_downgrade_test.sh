#!/usr/bin/env bash
# tools/tests/update_downgrade_test.sh -- update-node.sh when the running
# release is not recorded (issue #96). installed_binary_version reads the
# release from the installed binary's --version (the "Version:" field first,
# else the first x.y.z); update_downgrade_check falls back to it when there is
# no version marker, refuses an unknown running release on mainnet (also with
# --allow-downgrade) and only warns on other networks. A marker, a Docker
# install or a target without x.y.z never runs the binary. The binary and the
# marker sit under TN_ROOT_PREFIX; the ownership test and the network are
# stubbed. A copy of update-node.sh without its last line is sourced at the top
# level. Maintainer tooling (not updater-tracked). bash 3.2 safe.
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

# Fixture files are not owned by root, and stat -c is GNU-only, so the
# ownership test checks only for a regular file that is not a symlink. The
# network comes from FAKE_NET; node_meta_path names the fixture .node-meta.
root_owned_regular_file() { [[ -n "${1:-}" && -f "$1" && ! -L "$1" ]]; }
detect_network() { printf '%s\n' "${FAKE_NET:-testnet}"; }
_tn_guard_network() { printf '%s\n' "${FAKE_NET:-testnet}"; }
node_meta_path() { printf '%s\n' "$T/root/etc/telcoin/.node-meta"; }

# The fake binary logs its arguments to FAKE_RUNLOG, prints FAKE_VERSION_OUT
# (printf %b, so \n makes lines) and exits FAKE_VERSION_RC.
D="$T/root/opt/telcoin"
BIN="$D/telcoin-network"
MARK="$D/telcoin-network.version"
mkdir -p "$D"
cat > "$BIN" <<'EOB'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_RUNLOG"
printf '%b' "$FAKE_VERSION_OUT"
exit "${FAKE_VERSION_RC:-0}"
EOB
chmod +x "$BIN"
export FAKE_RUNLOG="$T/runs" FAKE_VERSION_OUT="" FAKE_VERSION_RC=0

# dg_reset -- no marker, no run log, testnet, plain output, no override.
dg_reset() {
    rm -f "$FAKE_RUNLOG" "$MARK"
    FAKE_NET=testnet
    JSON_MODE=false
    ALLOW_DOWNGRADE=false
    FAKE_VERSION_OUT=""
    FAKE_VERSION_RC=0
}
# dg ARGS... -- update_downgrade_check ARGS with stdout, stderr and fd 3 (the
# JSON stream) in OUT and its rc in RC.
dg() {
    OUT="$(update_downgrade_check "$@" 3>&1 2>&1)"
    RC=$?
}
# dg_has TEXT STRING -- yes when STRING appears in TEXT, else no.
dg_has() {
    case "$1" in
        *"$2"*) printf 'yes\n' ;;
        *) printf 'no\n' ;;
    esac
}
# dg_count TEXT STRING -- the number of lines of TEXT that contain STRING.
dg_count() {
    awk -v s="$2" 'index($0, s) { n++ } END { print n + 0 }' <<< "$1"
}
# dg_ran -- the run log (the binary's arguments, one run per line), or none.
dg_ran() {
    if [[ -f "$FAKE_RUNLOG" ]]; then
        cat "$FAKE_RUNLOG"
    else
        printf 'none\n'
    fi
}

REFUSE_BIN="could not be read from the installed binary, so whether v0.17.1 is older cannot be checked; on mainnet that is refused. Nothing was changed."
WAY_BIN="Record the running release first: write one line vX.Y.Z to ${DEFAULT_INSTALL_DIR}/telcoin-network.version (root, 0644), then run this again."
WARN_UNKNOWN="The running release is not recorded (no version marker or release tag), so whether v0.17.1 is older cannot be checked."
LOG_BIN="No version marker is recorded; the installed binary reports v0.17.2."

# --- installed_binary_version ------------------------------------------------
dg_reset
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
v="$(installed_binary_version)"; rc=$?
check "binary version: one-line output" "v0.17.2" "$v"
check_rc "binary version: one-line output rc" 0 "$rc"
check "binary version: runs the prefixed binary with --version" "--version" "$(dg_ran)"

dg_reset
FAKE_VERSION_OUT='telcoin-network\nBuild: 2026-01-01 rustc 1.80.0\nVersion: 0.17.2\n'
v="$(installed_binary_version)"; rc=$?
check "binary version: the Version: field wins over an earlier x.y.z" "v0.17.2" "$v"
check_rc "binary version: Version: field rc" 0 "$rc"

dg_reset
FAKE_VERSION_OUT='telcoin-network dev build\n'
v="$(installed_binary_version)"; rc=$?
check "binary version: no x.y.z prints nothing" "" "$v"
check_rc "binary version: no x.y.z rc" 1 "$rc"

dg_reset
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
FAKE_VERSION_RC=3
v="$(installed_binary_version)"; rc=$?
check "binary version: a failing binary prints nothing" "" "$v"
check_rc "binary version: a failing binary rc" 1 "$rc"

dg_reset
mv "$BIN" "$BIN.off"
v="$(installed_binary_version)"; rc=$?
mv "$BIN.off" "$BIN"
check "binary version: absent binary prints nothing" "" "$v"
check_rc "binary version: absent binary rc" 1 "$rc"
check "binary version: absent binary runs nothing" "none" "$(dg_ran)"

# --- no marker: the binary's release is the running release ------------------
dg_reset
FAKE_NET=mainnet
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.17.1
check_rc "fallback: mainnet downgrade below the binary's release refused" 1 "$RC"
check "fallback: refusal names the binary's release" yes \
    "$(dg_has "$OUT" "v0.17.1 is older than the running v0.17.2: downgrades are refused. Nothing was changed.")"
check "fallback: logs where the release came from" yes "$(dg_has "$OUT" "$LOG_BIN")"

dg_reset
FAKE_NET=mainnet
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.18.0
check_rc "fallback: mainnet upgrade past the binary's release goes ahead" 0 "$RC"
check "fallback: upgrade logs where the release came from" yes "$(dg_has "$OUT" "$LOG_BIN")"
check_lacks "fallback: upgrade is not called older" "is older than" "$OUT"

dg_reset
FAKE_NET=mainnet
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.17.2
check_rc "fallback: the same release is not a downgrade" 0 "$RC"

# --- the binary tells nothing -------------------------------------------------
dg_reset
FAKE_NET=mainnet
dg "" v0.17.1
check_rc "unknown: mainnet refused" 1 "$RC"
check "unknown: mainnet refusal text" yes "$(dg_has "$OUT" "The running release is not recorded and ${REFUSE_BIN}")"
check "unknown: mainnet way-out names the marker" yes "$(dg_has "$OUT" "$WAY_BIN")"
check "unknown: the binary was asked" "--version" "$(dg_ran)"

dg_reset
FAKE_NET=testnet
dg "" v0.17.1
check_rc "unknown: testnet goes ahead" 0 "$RC"
check "unknown: testnet warns" yes "$(dg_has "$OUT" "$WARN_UNKNOWN")"
check_lacks "unknown: testnet has no way-out" "Record the running release first" "$OUT"

dg_reset
FAKE_NET=mainnet
ALLOW_DOWNGRADE=true
dg "" v0.17.1
check_rc "unknown: --allow-downgrade does not lift the mainnet refusal" 1 "$RC"
check "unknown: --allow-downgrade refusal text" yes "$(dg_has "$OUT" "on mainnet that is refused")"

dg_reset
FAKE_NET=testnet
ALLOW_DOWNGRADE=true
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.17.1
check_rc "fallback: testnet --allow-downgrade lets the binary-read downgrade through" 0 "$RC"
check "fallback: testnet --allow-downgrade warns" yes "$(dg_has "$OUT" "Downgrade from v0.17.2 to v0.17.1, allowed by --allow-downgrade.")"

# --- a marker means the binary never runs -------------------------------------
dg_reset
FAKE_NET=mainnet
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
printf 'v0.18.0\n' > "$MARK"
check "marker: read under TN_ROOT_PREFIX" "v0.18.0" "$(installed_source_ref)"
dg "$(installed_source_ref)" v0.17.5
check_rc "marker: its release is the running one" 1 "$RC"
check "marker: refusal names the marker's release" yes \
    "$(dg_has "$OUT" "v0.17.5 is older than the running v0.18.0: downgrades are refused.")"
check_lacks "marker: no binary log line" "installed binary reports" "$OUT"
check "marker: the binary never runs" "none" "$(dg_ran)"

# --- Docker kind never runs the binary ----------------------------------------
dg_reset
FAKE_NET=mainnet
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.17.1 docker
check_rc "docker: mainnet unknown refused" 1 "$RC"
check "docker: refusal text" yes "$(dg_has "$OUT" "The running release is not recorded (no release tag for the running image), so whether v0.17.1 is older cannot be checked; on mainnet that is refused. Nothing was changed.")"
check "docker: way-out names RELEASE_TAG" yes "$(dg_has "$OUT" "set RELEASE_TAG to its release tag and DOCKER_IMAGE_DIGEST")"
check "docker: way-out names the fixture .node-meta" yes "$(dg_has "$OUT" "$T/root/etc/telcoin/.node-meta")"
check "docker: the binary never runs" "none" "$(dg_ran)"

dg_reset
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.17.1 docker
check_rc "docker: testnet unknown goes ahead" 0 "$RC"
check "docker: testnet warns" yes "$(dg_has "$OUT" "$WARN_UNKNOWN")"
check "docker: testnet never runs the binary" "none" "$(dg_ran)"

# --- a target without x.y.z ---------------------------------------------------
dg_reset
FAKE_NET=mainnet
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" main
check_rc "no x.y.z target: goes ahead" 0 "$RC"
check "no x.y.z target: says nothing" "" "$OUT"
check "no x.y.z target: the binary never runs" "none" "$(dg_ran)"

# --- --json ---------------------------------------------------------------------
dg_reset
FAKE_NET=mainnet
JSON_MODE=true
dg "" v0.17.1 binary apply
check_rc "json: mainnet unknown refused" 1 "$RC"
check "json: one error event" 1 "$(dg_count "$OUT" '"event":"error"')"
check "json: one done event" 1 "$(dg_count "$OUT" '"event":"done"')"
done_line="$(awk 'index($0, "\"event\":\"done\"")' <<< "$OUT")"
check "json: done carries PHASE apply" yes "$(dg_has "$done_line" '"ok":false,"phase":"apply","downgrade":false,"storage_downgrade":false,')"
check "json: done carries the refusal" yes "$(dg_has "$done_line" "$REFUSE_BIN")"
check_lacks "json: no [ERROR] line" "[ERROR]" "$OUT"

dg_reset
FAKE_NET=mainnet
JSON_MODE=true
dg "" v0.17.1
check "json: default PHASE one done event" 1 "$(dg_count "$OUT" '"event":"done"')"
check "json: done carries PHASE prepare by default" yes "$(dg_has "$OUT" '"phase":"prepare","downgrade":false,"storage_downgrade":false')"

dg_reset
FAKE_NET=mainnet
JSON_MODE=true
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.17.1
check "json fallback: log event" 1 "$(dg_count "$OUT" "{\"event\":\"log\",\"msg\":\"${LOG_BIN}\"}")"
check "json fallback: one error event" 1 "$(dg_count "$OUT" '"event":"error"')"
check "json fallback: one done event, a downgrade" yes "$(dg_has "$OUT" '"phase":"prepare","downgrade":true,"storage_downgrade":false')"

# --- without the fallback the same node is refused ----------------------------
# Defined last: it replaces the real reader for the rest of the file.
installed_binary_version() { return 1; }
dg_reset
FAKE_NET=mainnet
FAKE_VERSION_OUT='telcoin-network 0.17.2\n'
dg "" v0.17.1
check_rc "no fallback: mainnet refused" 1 "$RC"
check "no fallback: refused as unknown" yes "$(dg_has "$OUT" "$REFUSE_BIN")"
check_lacks "no fallback: not called a downgrade" "is older than the running" "$OUT"
dg "" v0.18.0
check_rc "no fallback: mainnet upgrade refused too" 1 "$RC"

finish
