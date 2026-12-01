#!/usr/bin/env bash
# tools/tests/finalize_keys_test.sh -- what setup-node.sh --json --phase=finalize
# proves before it writes and before it reports done. finalize_keys_ready: the
# keys keygen made are in the data dir, and the stored passphrase (the encrypted
# credential or the root-only file) opens the BLS key, with keytool verify when
# the release has it. The passphrase reaches keytool only through TN_KEYTOOL_PASS,
# never exported, and no message holds it. finalize_chain_configs: the pinned
# chain configs are fetched, or --genesis-dir is taken as it is.
# setup_confirm_started: the unit stays active and its RPC answers within
# TN_CRED_HEALTH_SECS. systemctl, tn_rpc_call, sleep, tn_keytool and
# tn_keytool_has are stubs, and systemd-creds is a stub on PATH: no test waits.
# A copy of setup-node.sh without its last line is sourced at the top level.
# Maintainer tooling (not updater-tracked). bash 3.2 safe.
# shellcheck source=tools/tests/lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
T="$TN_TEST_TMP"
mkdir -p "$T/sn" "$T/conf" "$T/root" "$T/bin" "$T/data"
awk '$0 != "main \"$@\""' "$TN_TEST_REPO/setup-node.sh" > "$T/sn/setup-node.sh"
ln -s "$TN_TEST_REPO/lib" "$T/sn/lib"
TN_ROOT_PREFIX="$T/root"
tn_test_pre_common
# shellcheck source=/dev/null
source "$T/sn/setup-node.sh"
set +e  # setup-node.sh makes SERVICE_NAME readonly; tn_test_post_common would assign it

# shellcheck disable=SC2034  # read by setup-node.sh
NETWORK=testnet
CONFIG_DIR="$T/conf"
DATA_DIR="$T/data"
BIN=/opt/telcoin/telcoin-network
PASS="fixture-pass-0123456789"

has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}

# systemd-creds: records its arguments, prints creds.out, exits with creds.rc.
cat > "$T/bin/systemd-creds" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TN_TEST_CREDS/creds.argv"
cat "$TN_TEST_CREDS/creds.out" 2>/dev/null
exit "$(cat "$TN_TEST_CREDS/creds.rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$T/bin/systemd-creds"
export TN_TEST_CREDS="$T"
PATH="$T/bin:$PATH"
# The test box's files are not root's: only the file form is checked here.
_tn_cred_plain_ok() { [[ -f "${1:-}" && ! -L "${1:-}" ]]; }
# tn_keytool_has answers has.rc; tn_keytool records its arguments, the passphrase
# it would write to keytool's stdin and how TN_KEYTOOL_PASS is declared, prints
# keytool.say as its first line and exits with keytool.rc.
tn_keytool_has() { printf '%s %s\n' "$1" "$2" >> "$T/has"; return "$(cat "$T/has.rc" 2>/dev/null || echo 0)"; }
tn_keytool() {
    printf '%s\n' "$*" > "$T/keytool.argv"
    printf '%s\n' "${TN_KEYTOOL_PASS:-}" > "$T/keytool.stdin"
    declare -p TN_KEYTOOL_PASS 2>/dev/null | awk '{ print $2; exit }' > "$T/keytool.decl"
    cat "$T/keytool.say" 2>/dev/null
    printf 'second line %s\n' "${TN_KEYTOOL_PASS:-}"
    return "$(cat "$T/keytool.rc" 2>/dev/null || echo 0)"
}

# kr -- finalize_keys_ready in a subshell; RC, OUT (stdout and stderr), and AFTER
# ("set" when TN_KEYTOOL_PASS is still set once it returned).
kr_body() {
    finalize_keys_ready > "$T/err" 2>&1 || exit $?
    printf '%s' "${TN_KEYTOOL_PASS+set}"
}
kr() {
    rm -f "$T/keytool.argv" "$T/keytool.stdin" "$T/keytool.decl" "$T/has" "$T/creds.argv"
    : > "$T/err"
    AFTER="$(kr_body)"
    RC=$?
    OUT="$(cat "$T/err")"
}
ran() { [[ -e "$1" ]] && echo yes || echo no; }

mkdir -p "$DATA_DIR/node-keys"
: > "$DATA_DIR/node-keys/bls.kw"
: > "$DATA_DIR/node-info.yaml"
INSTALL_METHOD=existing
BINARY_PATH="$BIN"

# The credential decrypts and keytool verify passes.
PASSPHRASE_METHOD=credential
printf '%s\n' "$PASS" > "$T/creds.out"
printf '0\n' > "$T/creds.rc"
kr
check "credential: verify passes" "0 " "$RC $AFTER"
check "credential: systemd-creds decrypts the stored credential" \
    "decrypt --name=${TN_CRED_NAME} ${CONFIG_DIR}/bls-passphrase.cred -" "$(cat "$T/creds.argv")"
check "credential: keytool verify runs the binary on the data dir" \
    "binary:${BIN} ${DATA_DIR} verify" "$(cat "$T/keytool.argv")"
check "credential: keytool gets the decrypted passphrase" "$PASS" "$(cat "$T/keytool.stdin")"
check "credential: TN_KEYTOOL_PASS is a plain variable, not exported" "--" "$(cat "$T/keytool.decl")"
check "credential: the pass is logged" yes "$(has "$OUT" "keytool verify: the stored passphrase opens the BLS key in ${DATA_DIR}")"
check_lacks "credential: the output never holds the passphrase" "$PASS" "$OUT"

# keytool verify runs and fails.
printf '1\n' > "$T/keytool.rc"
kr
check_rc "verify exit 1: refused" 1 "$RC"
check "verify exit 1: the refusal says it does not open" yes \
    "$(has "$OUT" "The stored passphrase does not open the BLS key in ${DATA_DIR} (keytool verify, exit 1)")"
check_lacks "verify exit 1: the refusal never holds the passphrase" "$PASS" "$OUT"

# keytool cannot run; its first line is shown, unless it holds the passphrase.
printf '127\n' > "$T/keytool.rc"
printf 'no such file\n' > "$T/keytool.say"
kr
check_rc "verify exit 127: refused" 1 "$RC"
check "verify exit 127: could not run, with keytool's first line" yes \
    "$(has "$OUT" "keytool verify could not run (exit 127: no such file); nothing was written.")"
printf 'bad passphrase %s\n' "$PASS" > "$T/keytool.say"
kr
check "verify exit 127, first line holds the passphrase: not shown" yes \
    "$(has "$OUT" "keytool verify could not run (exit 127); nothing was written.")"
check_lacks "verify exit 127: the refusal never holds the passphrase" "$PASS" "$OUT"
rm -f "$T/keytool.say"
printf '0\n' > "$T/keytool.rc"

# A release without keytool verify: skipped with a log line; a probe that cannot
# run: skipped with a warning.
printf '1\n' > "$T/has.rc"
kr
check "no keytool verify: goes on" "0 " "$RC $AFTER"
check "no keytool verify: the log line" yes \
    "$(has "$OUT" "keytool verify is not in this release; the stored passphrase is not checked against the key before the start.")"
check "no keytool verify: keytool does not run" no "$(ran "$T/keytool.argv")"
printf '4\n' > "$T/has.rc"
kr
check "probe cannot run: goes on" "0 " "$RC $AFTER"
check "probe cannot run: a warning" yes "$(has "$OUT" "keytool verify; the stored passphrase is not checked")"
printf '0\n' > "$T/has.rc"

# The credential does not decrypt, or decrypts to nothing.
printf '1\n' > "$T/creds.rc"
kr
check_rc "credential that does not decrypt: refused" 1 "$RC"
check "credential that does not decrypt: the refusal says so" yes \
    "$(has "$OUT" "The stored passphrase credential ${CONFIG_DIR}/bls-passphrase.cred does not decrypt on this host")"
check "credential that does not decrypt: keytool does not run" "no no" "$(ran "$T/has") $(ran "$T/keytool.argv")"
check_lacks "credential that does not decrypt: no passphrase in the output" "$PASS" "$OUT"
printf '0\n' > "$T/creds.rc"
: > "$T/creds.out"
kr
check_rc "credential that decrypts to nothing: refused" 1 "$RC"
check "credential that decrypts to nothing: does not decrypt" yes "$(has "$OUT" "does not decrypt on this host")"
printf '%s\n' "$PASS" > "$T/creds.out"

# The stdin form reads the one line of the root-only file.
PASSPHRASE_METHOD=stdin
printf '%s\n' "$PASS" > "$CONFIG_DIR/bls-passphrase"
kr
check "stdin: verify passes" "0 " "$RC $AFTER"
check "stdin: keytool gets the line of the file" "$PASS" "$(cat "$T/keytool.stdin")"
check "stdin: systemd-creds is not asked" no "$(ran "$T/creds.argv")"
printf '%s\nmore\n' "$PASS" > "$CONFIG_DIR/bls-passphrase"
kr
check_rc "stdin: a file of two lines is refused" 1 "$RC"
check "stdin: the refusal names the file" yes "$(has "$OUT" "The stored passphrase file ${CONFIG_DIR}/bls-passphrase must be")"
check_lacks "stdin: the refusal never holds the passphrase" "$PASS" "$OUT"
check "stdin: keytool does not run" no "$(ran "$T/keytool.argv")"
PASSPHRASE_METHOD=credential

# The runner keytool verify uses: the recorded image, or the release binary.
INSTALL_METHOD=docker
DOCKER_IMAGE="${GAR_IMAGE_BASE}@sha256:1111111111111111111111111111111111111111111111111111111111111111"
kr
check "docker: keytool verify runs the image" "0 docker:${DOCKER_IMAGE} ${DATA_DIR} verify" "$RC $(cat "$T/keytool.argv")"
INSTALL_METHOD=release
DOCKER_IMAGE=""
BINARY_PATH=""
kr
check "release without a recorded binary: the installed binary" \
    "0 binary:${INSTALL_DIR}/telcoin-network ${DATA_DIR} verify" "$RC $(cat "$T/keytool.argv")"
INSTALL_METHOD=existing
BINARY_PATH="$BIN"

# A key file keygen made is missing.
rm -f "$DATA_DIR/node-keys/bls.kw"
kr
check_rc "no bls.kw: refused" 1 "$RC"
check "no bls.kw: the refusal names the file and what keygen left" yes \
    "$(has "$OUT" "finalize needs the keys keygen made, and ${DATA_DIR}/node-keys/bls.kw is missing. An earlier keygen did not finish")"
check "no bls.kw: nothing is decrypted or run" "no no" "$(ran "$T/creds.argv") $(ran "$T/keytool.argv")"
: > "$DATA_DIR/node-keys/bls.kw"
rm -f "$DATA_DIR/node-info.yaml"
kr
check_rc "no node-info.yaml: refused" 1 "$RC"
check "no node-info.yaml: the refusal names the file" yes \
    "$(has "$OUT" "and ${DATA_DIR}/node-info.yaml is missing.")"
rm -rf "$DATA_DIR/node-keys"
kr
check "no node-keys at all: run keygen first" yes "$(has "$OUT" "node-keys/bls.kw is missing: run --phase=keygen first.")"
mkdir -p "$DATA_DIR/node-keys"
: > "$DATA_DIR/node-keys/bls.kw"
: > "$DATA_DIR/node-info.yaml"

# finalize_chain_configs: --genesis-dir is taken as given; a network without a pin
# is left to step_write_config; a pinned one is fetched, and a refusal or a failure
# names --genesis-dir.
tn_chain_configs_tag() { cat "$T/tag" 2>/dev/null; return 0; }
ensure_chain_configs_available() { printf '%s\n' "$1" >> "$T/ensure"; return "$(cat "$T/ensure.rc" 2>/dev/null || echo 0)"; }
json_event() { printf '%s %s\n' "$1" "${2:-}" >> "$T/events"; }
fcc() {
    rm -f "$T/ensure" "$T/events"
    RC=0
    finalize_chain_configs > "$T/err" 2>&1 || RC=$?
    OUT="$(cat "$T/err")"
}
TN_GENESIS_DIR=/srv/genesis
printf 'v9.9.9\n' > "$T/tag"
fcc
check "genesis dir: nothing is fetched" "0 no" "$RC $(ran "$T/ensure")"
check "genesis dir: said so" yes "$(has "$OUT" "Chain configs come from --genesis-dir /srv/genesis; nothing is fetched.")"
TN_GENESIS_DIR=""
: > "$T/tag"
fcc
check "no pinned tag: nothing is fetched" "0 no" "$RC $(ran "$T/ensure")"
printf 'v9.9.9\n' > "$T/tag"
printf '0\n' > "$T/ensure.rc"
fcc
check "pinned tag: fetched for the network" "0 testnet" "$RC $(cat "$T/ensure")"
check "pinned tag: a step event names the tag" "step Getting the testnet chain configs at v9.9.9" "$(cat "$T/events")"
printf '1\n' > "$T/ensure.rc"
( finalize_chain_configs ) > "$T/err" 2>&1; RC=$?
OUT="$(cat "$T/err")"
check_rc "pinned tag, refused: rc 1" 1 "$RC"
check "pinned tag, refused: names --genesis-dir" yes \
    "$(has "$OUT" "The testnet chain configs were refused (see above); nothing was copied. Finalize can also take --genesis-dir <dir>")"
printf '2\n' > "$T/ensure.rc"
( finalize_chain_configs ) > "$T/err" 2>&1; RC=$?
OUT="$(cat "$T/err")"
check_rc "pinned tag, failed: rc 1" 1 "$RC"
check "pinned tag, failed: names --genesis-dir" yes \
    "$(has "$OUT" "Could not get the testnet chain configs (see above). Finalize can also take --genesis-dir <dir>")"

# setup_confirm_started: a round is one is-active and one RPC call; sleep records
# each wait. is-active reads the file active; the RPC answers once rpc.after waits
# have passed.
TN_CRED_HEALTH_SECS=9
sleep() { printf '%s\n' "$1" >> "$T/sleeps"; }
systemctl() {
    case "${1:-}" in
        is-active) [[ "$(cat "$T/active" 2>/dev/null)" == yes ]] ;;
        *) return 0 ;;
    esac
}
tn_rpc_call() {
    local n
    n="$(wc -l < "$T/sleeps" | tr -d ' ')"
    [[ "$n" -ge "$(cat "$T/rpc.after")" ]]
}
scs() {
    : > "$T/sleeps"
    RC=0
    ( setup_confirm_started telcoin "http://127.0.0.1:8545" > "$T/err" 2>&1
      r=$?
      printf '%s' "$SETUP_START_WHY" > "$T/why"
      exit "$r" ) || RC=$?
    WHY="$(cat "$T/why")"
    OUT="$(cat "$T/err")"
    SLEPT="$(wc -l < "$T/sleeps" | tr -d ' ')"
}
printf 'yes\n' > "$T/active"
printf '1\n' > "$T/rpc.after"
scs
check "active, RPC on round 2: rc 0 after one wait" "0 1" "$RC $SLEPT"
check "active, RPC on round 2: logged" yes "$(has "$OUT" "telcoin is running and answering RPC: it read its key.")"
printf 'no\n' > "$T/active"
scs
check "inactive on round 1: rc 1 at once, stopped" "1 0 stopped" "$RC $SLEPT $WHY"
printf 'yes\n' > "$T/active"
printf '99\n' > "$T/rpc.after"
scs
check "active, RPC never: rc 1 at the limit" "1 3 no RPC within 9 s" "$RC $SLEPT $WHY"
TN_CRED_HEALTH_SECS=bad
printf '2\n' > "$T/rpc.after"
scs
check "a bad TN_CRED_HEALTH_SECS falls back to 300" "0 2" "$RC $SLEPT"
finish
