#!/usr/bin/env bash
# tools/tests/setup_passphrase_test.sh -- setup-node.sh keeps the BLS passphrase out of
# every child's environment and argv: --passphrase-stdin is read once, a passphrase that
# fails tn_passphrase_ok stops the run before the root check (so before any write),
# TN_BLS_PASSPHRASE is dropped from setup's own environment before anything runs, keytool
# gets the passphrase on stdin only, and keygen keeps only a wrapped key (bls.kw). Also:
# a SIGTERM ends a --json run with a done event that names it; --network mainnet sets
# the network for the run and applies the mainnet passphrase rule; finalize refuses empty listeners
# (Docker included) before it writes anything.
#
# A copy of setup-node.sh without its last line (`main "$@"`) is sourced at the top level
# (the lib is linked beside it), then the steps that touch the host are replaced: the
# root check records that it was reached, step_preflight runs apt-get and cargo shims
# that record their environment, tn_as_service_user runs the command as is (it must not
# hide a leaked variable), tn_write_root_file writes into the test dir. The real
# step_generate_keys and tn_keytool run against a recording telcoin-network stub.
# Maintainer tooling (not updater-tracked). bash 3.2 safe.
# shellcheck source=tools/tests/lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
T="$TN_TEST_TMP"
REC="$T/rec"
export REC
mkdir -p "$T/sn" "$T/bin" "$REC" "$T/written" "$T/root"
grep -v '^main "\$@"$' "$TN_TEST_REPO/setup-node.sh" > "$T/sn/setup-node.sh"
# The block at the top of setup-node.sh that moves TN_BLS_PASSPHRASE into TN_SETUP_PASS
# runs once at source time; run_main runs it again, in the subshell, before main.
sed -n '/^unset TN_SETUP_PASS TN_KEYTOOL_PASS/,/^unset TN_BLS_PASSPHRASE$/p' \
    "$TN_TEST_REPO/setup-node.sh" > "$T/sn/pre.sh"
ln -s "$TN_TEST_REPO/lib" "$T/sn/lib"

# Recording stubs: the node binary (keytool) and two package tools.
cat > "$T/bin/telcoin-network" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$REC/keytool.calls"
: > "$REC/keytool.argv"
dd=""
prev=""
for a in "$@"; do
    printf '%s\n' "$a" >> "$REC/keytool.argv"
    [ "$prev" = "--datadir" ] && dd="$a"
    prev="$a"
done
cat > "$REC/keytool.stdin"
env > "$REC/keytool.env"
mkdir -p "$dd/node-keys"
: > "$dd/node-keys/bls.kw"
[ -z "${STUB_CLEARTEXT:-}" ] || : > "$dd/node-keys/bls.key"
# A BLS public key of the shape keytool writes, so a mainnet keygen can derive its
# default RPC name from it.
printf 'name: stub\nbls_public_key: 2Xq7Y%s\n' "$(printf '%0127d' 0 | tr 0 a)" > "$dd/node-info.yaml"
STUB
printf '#!/bin/sh\nenv > "$REC/$(basename "$0").env"\n' > "$T/bin/apt-get"
cp "$T/bin/apt-get" "$T/bin/cargo"
chmod 0755 "$T/bin/telcoin-network" "$T/bin/apt-get" "$T/bin/cargo"
PATH="$T/bin:$PATH"

TN_ROOT_PREFIX="$T/root"
tn_test_pre_common
# shellcheck source=/dev/null
source "$T/sn/setup-node.sh"
set +e
if [[ "$(id -u)" == 0 ]]; then
    SERVICE_USER=nobody
    SERVICE_GROUP="$(id -gn nobody 2>/dev/null || echo nogroup)"
else
    SERVICE_USER="$(id -un)"
    SERVICE_GROUP="$(id -gn)"
fi
TN_UPDATE_LOCK_FILE="$T/update.lock"

check_root() { : > "$REC/root-reached"; }
step_preflight() {
    apt-get install -y build-essential
    cargo build --release
    cat > "$REC/stdin-rest"
}
step_config() { :; }
step_create_infrastructure() {
    mkdir -p "$DATA_DIR"
    if [[ "$(id -u)" == 0 ]]; then chown nobody "$DATA_DIR"; fi
}
tn_as_service_user() { "$@"; }
tn_write_root_file() { cat > "$T/written/${1##*/}"; }
# .node-meta writes are recorded, not made (the stdin form: PASSPHRASE_METHOD=stdin).
write_node_meta() { printf '%s\n' "$@" >> "$REC/meta.log"; }
meta_unset() { printf 'unset %s\n' "$1" >> "$REC/meta.log"; }

display_node_info() { :; }

KG=(--json --phase=keygen --network testnet --install-method existing
    --binary-path "$T/bin/telcoin-network"
    --address 0x1111111111111111111111111111111111111111
    --external-primary /ip4/1.2.3.4/udp/49590/quic-v1
    --external-worker /ip4/1.2.3.4/udp/49595/quic-v1
    --listener-primary /ip4/10.0.0.1/udp/49590/quic-v1
    --listener-worker /ip4/10.0.0.1/udp/49595/quic-v1
    --data-dir "$T/data")

# reset: a clean data dir and no recordings.
reset() {
    rm -rf "${T:?}/data" "${T:?}/update.lock" "${T:?}/update.lock.d"
    rm -f "${REC:?}"/* "${T:?}/written"/*
}
# run_main INPUT-FILE ARGS... -- main in a subshell, stdin from INPUT-FILE; JSON on
# $T/out, the rest on $T/err. Prints main's exit status.
run_main() {
    local in="$1" rc=0
    shift
    # shellcheck source=/dev/null
    ( . "$T/sn/pre.sh"; main "$@" ) < "$in" > "$T/out" 2> "$T/err" || rc=$?
    printf '%s\n' "$rc"
}
# all_child_env -- every environment a child recorded.
all_child_env() { cat "$REC"/*.env 2>/dev/null; }

# ---- --passphrase-stdin: read once, on stdin only --------------------------------------
PASS="stdin-pass-Q1w2e3"
reset
printf '%s\nleftover-line\n' "$PASS" > "$T/in"
rc="$(run_main "$T/in" "${KG[@]}" --passphrase-stdin)"
check_rc "stdin: keygen rc" 0 "$rc"
check_has "stdin: done ok" "yes" "$(grep -q '"event":"done","ok":true,"phase":"keygen"' "$T/out" && echo yes)"
check "stdin: one line read, the rest left on stdin" "leftover-line" "$(cat "$REC/stdin-rest")"
check "stdin: keytool got the passphrase on stdin" "$PASS" "$(cat "$REC/keytool.stdin")"
check_has "stdin: keytool --bls-passphrase-source" "--bls-passphrase-source" "$(cat "$REC/keytool.argv")"
check_has "stdin: keytool source stdin" "stdin" "$(cat "$REC/keytool.argv")"
check_lacks "stdin: passphrase in no argv" "$PASS" "$(cat "$REC/keytool.argv")"
check_lacks "stdin: passphrase in no child env" "$PASS" "$(all_child_env)"
check "stdin: three children recorded an env" "3" "$(ls "$REC"/*.env | wc -l | tr -d ' ')"
check "stdin: passphrase file content" "$PASS" "$(cat "$T/written/bls-passphrase")"
check_has "stdin: PASSPHRASE_METHOD=stdin recorded" "PASSPHRASE_METHOD=stdin" "$(cat "$REC/meta.log" 2>/dev/null)"
# Only a mainnet keygen gives worker 0 a default RPC name: testnet runs no set-rpc and
# records no RPC owner.
check "stdin: a testnet keygen runs no keytool set-rpc" "no" "$(grep -q 'set-rpc' "$REC/keytool.calls" && echo yes || echo no)"
check_lacks "stdin: a testnet keygen records no RPC owner" "RPC_ADVERTISED_VIA" "$(cat "$REC/meta.log" 2>/dev/null)"

check "stdin: wrapped key kept" "yes no" \
    "$([[ -f "$T/data/node-keys/bls.kw" ]] && echo yes || echo no) $([[ -e "$T/data/node-keys/bls.key" ]] && echo yes || echo no)"

# ---- TN_BLS_PASSPHRASE: dropped from the environment before any child runs ---------------
ENVPASS="env-pass-Z9x8c7"
reset
rc="$( export TN_BLS_PASSPHRASE="$ENVPASS" TN_SETUP_PASS="inherited-junk-1" TN_KEYTOOL_PASS="inherited-junk-2"
       run_main /dev/null "${KG[@]}" )"
check_rc "env: keygen rc" 0 "$rc"
check "env: keytool got it on stdin" "$ENVPASS" "$(cat "$REC/keytool.stdin")"
check_lacks "env: TN_BLS_PASSPHRASE in no child env" "TN_BLS_PASSPHRASE" "$(all_child_env)"
check_lacks "env: TN_SETUP_PASS in no child env" "TN_SETUP_PASS" "$(all_child_env)"
check_lacks "env: TN_KEYTOOL_PASS in no child env" "TN_KEYTOOL_PASS" "$(all_child_env)"
check_lacks "env: passphrase in no child env" "$ENVPASS" "$(all_child_env)"
check_lacks "env: passphrase in no argv" "$ENVPASS" "$(cat "$REC/keytool.argv")"

# ---- one trailing CR is dropped ----------------------------------------------------------
reset
printf 'crlf-pass-9\r\n' > "$T/in"
rc="$(run_main "$T/in" "${KG[@]}" --passphrase-stdin)"
check_rc "crlf: keygen rc" 0 "$rc"
check "crlf: CR dropped" "crlf-pass-9" "$(cat "$REC/keytool.stdin")"

# ---- refusals: non-zero before the root check, nothing written --------------------------
# refused NAME INPUT-FILE ARGS... -- main fails, never reaches check_root, takes no lock,
# runs no child and writes nothing.
refused() {
    local name="$1" in="$2" rc
    shift 2
    reset
    rc="$(run_main "$in" "$@")"
    check_rc "$name: rc" 1 "$rc"
    check "$name: stopped before the root check, no lock, no child, no write" "no no no no" \
        "$([[ -e "$REC/root-reached" ]] && echo yes || echo no) $([[ -e "$T/update.lock" || -e "$T/update.lock.d" ]] && echo yes || echo no) $(ls "$REC"/*.env >/dev/null 2>&1 && echo yes || echo no) $(ls "$T/written"/* >/dev/null 2>&1 && echo yes || echo no)"
    check_has "$name: done ok:false" "yes" "$(grep -q '"event":"done","ok":false' "$T/out" && echo yes)"
}
printf ' lead-secret-x\n' > "$T/in"
refused "stdin leading space" "$T/in" "${KG[@]}" --passphrase-stdin
check_lacks "stdin leading space: secret not echoed" "lead-secret-x" "$(cat "$T/out" "$T/err")"
printf 'trail-secret-y \n' > "$T/in"
refused "stdin trailing space" "$T/in" "${KG[@]}" --passphrase-stdin
refused "stdin empty" /dev/null "${KG[@]}" --passphrase-stdin
printf '\n' > "$T/in"
refused "stdin empty line" "$T/in" "${KG[@]}" --passphrase-stdin
reset
printf 'tab\there\n' > "$T/in"
check_rc "stdin interior tab is fine" 0 "$(run_main "$T/in" "${KG[@]}" --passphrase-stdin)"
printf 'both-pass-1\n' > "$T/in"
export TN_BLS_PASSPHRASE="both-pass-2"
refused "env and stdin both" "$T/in" "${KG[@]}" --passphrase-stdin
check_has "env and stdin both: message" "yes" "$(grep -q 'one way' "$T/out" && echo yes)"
export TN_BLS_PASSPHRASE="env-bad-z "
refused "env trailing space" /dev/null "${KG[@]}"
check_lacks "env trailing space: secret not echoed" "env-bad-z" "$(cat "$T/out" "$T/err")"
unset TN_BLS_PASSPHRASE
refused "no passphrase at all" /dev/null "${KG[@]}"

# ---- the mainnet length rule (json_check_keygen_inputs) ----------------------------------
# keygen_inputs PASS NETWORK -- json_check_keygen_inputs' status for PASS on NETWORK.
keygen_inputs() {
    local rc=0
    ( JSON_MODE=false; JSON_PHASE=keygen; NETWORK="$2"; TN_SETUP_PASS="$1"
      VALIDATOR_ADDRESS=0x1111111111111111111111111111111111111111
      PRIMARY_MULTIADDR=a; WORKER_MULTIADDR=b; PRIMARY_LISTENER_MULTIADDR=c; WORKER_LISTENER_MULTIADDR=d
      json_check_keygen_inputs ) >/dev/null 2>&1 || rc=$?
    printf '%s\n' "$rc"
}
check_rc "mainnet: 15 bytes refused" 1 "$(keygen_inputs abcdefghijklmno mainnet)"
check_rc "mainnet: 16 bytes accepted" 0 "$(keygen_inputs abcdefghijklmnop mainnet)"
check_rc "testnet: 3 bytes accepted" 0 "$(keygen_inputs abc testnet)"

# ---- keygen that leaves a cleartext bls.key fails and removes the keys -------------------
reset
printf 'clear-pass-1\n' > "$T/in"
export STUB_CLEARTEXT=1
# New keys get the passphrase stored before the keytool runs, and a failed keygen
# shreds it again: here the shred removes the file tn_write_root_file's stand-in wrote.
rc="$( _tn_shred() { command rm -f -- "$T/written/${1##*/}"; }; run_main "$T/in" "${KG[@]}" --passphrase-stdin )"
unset STUB_CLEARTEXT
check_rc "cleartext key: rc" 1 "$rc"
check "cleartext key: keys dir removed, the stored passphrase taken back" "no no" \
    "$([[ -e "$T/data/node-keys" ]] && echo yes || echo no) $([[ -e "$T/written/bls-passphrase" ]] && echo yes || echo no)"

# ---- the interactive prompt (twice, checked, asked again) --------------------------------
# prompt INPUT-FILE NETWORK -- setup_keygen_passphrase at the prompt; prints its rc and
# leaves the value it settled on in $REC/prompt.
prompt() {
    local rc=0
    ( JSON_MODE=false; NETWORK="$2"; TN_SETUP_PASS=""; TN_SETUP_PASS_SRC=""
      setup_keygen_passphrase >/dev/null 2>&1 || exit $?
      printf '%s' "$TN_SETUP_PASS" > "$REC/prompt" ) < "$1" || rc=$?
    printf '%s\n' "$rc"
}
reset
printf 'one\ntwo\n lead\n lead\n\n\ngood-pass\ngood-pass\n' > "$T/in"
check_rc "prompt: rc" 0 "$(prompt "$T/in" testnet)"
check "prompt: mismatch, whitespace and empty asked again" "good-pass" "$(cat "$REC/prompt")"
reset
printf 'short-pass\nshort-pass\nlong-enough-pass-16\nlong-enough-pass-16\n' > "$T/in"
check_rc "prompt mainnet: rc" 0 "$(prompt "$T/in" mainnet)"
check "prompt mainnet: short one asked again" "long-enough-pass-16" "$(cat "$REC/prompt")"
check_rc "prompt: end of input stops" 1 "$(prompt /dev/null testnet)"

# ---- --network mainnet: recorded, and the mainnet passphrase rule applies -----------------
# The shipped library offers mainnet (TN_MAINNET_ENABLED=1). With the switch at 0
# (tn_mainnet_enabled overridden to say no, in a subshell) json_set_network refuses it;
# from here on the shipped answer, yes, stands (network_detect_test.sh covers the gate
# itself).
check "switch 0: mainnet, not enabled: json_set_network refuses" "1" "$( (tn_mainnet_enabled() { return 1; }; json_set_network mainnet) >/dev/null 2>&1; echo $? )"
check "mainnet: json_set_network" "mainnet 731" "$( json_set_network mainnet; printf '%s %s' "$NETWORK" "$CHAIN_ID" )"
KGM=()
for a in "${KG[@]}"; do
    if [[ "$a" == testnet ]]; then KGM+=(mainnet); else KGM+=("$a"); fi
done
reset
printf 'abcdefghijklmno\n' > "$T/in"
refused "mainnet: a 15-byte passphrase" "$T/in" "${KGM[@]}" --passphrase-stdin
check_has "mainnet: the 16-byte rule is named" "yes" "$(grep -q '16' "$T/out" && echo yes)"
reset
printf 'abcdefghijklmnop\n' > "$T/in"
step_config() { printf '%s %s\n' "$NETWORK" "$CHAIN_ID" > "$REC/network"; }
check_rc "mainnet: keygen with 16 bytes rc" 0 "$(run_main "$T/in" "${KGM[@]}" --passphrase-stdin)"
check "mainnet: the steps run with NETWORK=mainnet, chain 731" "mainnet 731" "$(cat "$REC/network" 2>/dev/null)"
step_config() { :; }

# ---- finalize refuses empty listeners before it writes anything (Docker too) --------------
step_write_config() { : > "$REC/wrote-config"; }
step_create_service() { : > "$REC/wrote-service"; }
json_refuse_installed() { :; }
# finalize runs the recorded image's build-feature check (docker_image_test.sh and
# setup_release_test.sh test it); here it passes without running docker. docker
# itself is a stub that leaves a marker: keygen recorded the same image as the
# flag names, so finalize pulls nothing.
tn_docker_image_network_ok() { return 0; }
docker() { : > "$REC/docker-ran"; return 1; }
FZ=(--json --phase=finalize --network testnet --install-method docker
    --docker-image "$DEFAULT_DOCKER_IMAGE" --data-dir "$T/data")
# What keygen leaves for finalize: the passphrase form in .node-meta and the stored
# passphrase (finalize checks both after the listeners, so the listener refusal
# here is not one of theirs either way).
CONFIG_DIR_SAVED="$CONFIG_DIR"
CONFIG_DIR="$T/cfg"
mkdir -p "$CONFIG_DIR"
printf 'PASSPHRASE_METHOD=stdin\nINSTALL_METHOD=docker\nDOCKER_IMAGE=%s\n' "$DEFAULT_DOCKER_IMAGE" > "$CONFIG_DIR/.node-meta"
: > "$CONFIG_DIR/bls-passphrase"
for case_args in none empty; do
    reset
    if [[ "$case_args" == none ]]; then
        rc="$(run_main /dev/null "${FZ[@]}")"
    else
        rc="$(run_main /dev/null "${FZ[@]}" --listener-primary "" --listener-worker "")"
    fi
    check_rc "finalize docker, listeners ${case_args}: rc" 1 "$rc"
    check_has "finalize docker, listeners ${case_args}: refused with the listener message" "yes" \
        "$(grep -q '"event":"done","ok":false,"msg":"finalize needs --listener-primary and --listener-worker' "$T/out" && echo yes)"
    check "finalize docker, listeners ${case_args}: no config, no start script or unit written" "no no" \
        "$([[ -e "$REC/wrote-config" ]] && echo yes || echo no) $([[ -e "$REC/wrote-service" ]] && echo yes || echo no)"
    check "finalize docker, listeners ${case_args}: the recorded image is not pulled again" no \
        "$([[ -e "$REC/docker-ran" ]] && echo yes || echo no)"
done
unset -f docker
CONFIG_DIR="$CONFIG_DIR_SAVED"

# ---- a signal ends the run: the done event names it, with the status ---------------------
reset
printf 'sig-pass-1\n' > "$T/in"
step_preflight() {
    : > "$REC/blocked"
    sleep 30 &
    printf '%s\n' "$!" > "$REC/sleep.pid"
    wait "$!"
}
# shellcheck source=/dev/null
( . "$T/sn/pre.sh"; main "${KG[@]}" --passphrase-stdin ) < "$T/in" > "$T/out" 2> "$T/err" &
pid=$!
n=0
while [[ ! -e "$REC/blocked" && $n -lt 100 ]]; do
    n=$((n + 1))
    sleep 0.1 2>/dev/null || sleep 1
done
kill -TERM "$pid" 2>/dev/null
rc=0
wait "$pid" || rc=$?
kill "$(cat "$REC/sleep.pid" 2>/dev/null)" 2>/dev/null
check_rc "signal: SIGTERM ends setup with rc 143" 143 "$rc"
check "signal: one done event, naming SIGTERM and rc 143" '{"event":"done","ok":false,"msg":"setup stopped by SIGTERM (rc=143)"}' \
    "$(grep '"event":"done"' "$T/out")"
check "signal: the lock is free again" "free" \
    "$( ( TN_EXIT_TRAP_OWNED=1; tn_acquire_update_lock >/dev/null 2>&1 && echo free || echo held ) )"

# ---- nothing before main sees the passphrase ---------------------------------------------
# The real setup-node.sh (--help: it parses, prints the header and exits) under PATH shims
# that record the environment of every command it starts, from its first line on (dirname,
# the library's own commands, the version check).
check "pre-main: the capture block is three lines" "3" "$(wc -l < "$T/sn/pre.sh" | tr -d ' ')"
mkdir -p "$T/pre-bin" "$REC/pre"
ENV_BIN="$(type -P env)"
for t in dirname basename sort head tail sed awk grep cat cut tr id uname date mktemp stat readlink ls wc; do
    real="$(type -P "$t")" || continue
    printf '#!/bin/sh\n%s > "%s/pre/$$.%s.env"\nexec %s "$@"\n' "$ENV_BIN" "$REC" "$t" "$real" > "$T/pre-bin/$t"
    chmod 0755 "$T/pre-bin/$t"
done
( export TN_BLS_PASSPHRASE="pre-main-sentinel-41" TN_SETUP_PASS="pre-inherited-1" TN_KEYTOOL_PASS="pre-inherited-2" \
         TN_CRED_PASS="pre-inherited-3"
  PATH="$T/pre-bin:$PATH" "$BASH" "$TN_TEST_REPO/setup-node.sh" --help ) > /dev/null 2>&1
pre_env="$(cat "$REC"/pre/*.env 2>/dev/null)"
check "pre-main: dirname ran under the recording shim" "yes" \
    "$(ls "$REC"/pre/*.dirname.env > /dev/null 2>&1 && echo yes || echo no)"
check_lacks "pre-main: the passphrase in no child env" "pre-main-sentinel-41" "$pre_env"
check_lacks "pre-main: TN_BLS_PASSPHRASE in no child env" "TN_BLS_PASSPHRASE" "$pre_env"
check_lacks "pre-main: an inherited TN_SETUP_PASS in no child env" "pre-inherited-1" "$pre_env"
check_lacks "pre-main: an inherited TN_KEYTOOL_PASS in no child env" "pre-inherited-2" "$pre_env"
check_lacks "pre-main: an inherited TN_CRED_PASS in no child env" "pre-inherited-3" "$pre_env"

finish
