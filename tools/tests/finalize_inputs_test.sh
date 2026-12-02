#!/usr/bin/env bash
# tools/tests/finalize_inputs_test.sh -- the inputs of setup-node.sh --json
# --phase=finalize (finalize_install_inputs). The install method, data dir,
# docker image and binary path come from the finalize flags or, when a flag
# leaves one out, from what keygen recorded in .node-meta; a flag that differs
# from the recorded value stops finalize before anything is written, except
# --docker-image, which goes to the override that replaces the recorded image, as
# --release-tag does for a docker install. An
# installed node is refused before the update lock and its layout migration
# (run_json_mode). On mainnet an existing binary also gets the mainnet build
# rule (check_binary_mainnet), and a recorded stdin passphrase is refused.
# finalize_network_check refuses a finalize on another network than keygen
# recorded; run_json_mode asks it before the lock, for finalize only. A copy of
# setup-node.sh without its last line is sourced at the top level. Maintainer tooling (not updater-tracked). bash 3.2 safe.
# shellcheck source=tools/tests/lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
T="$TN_TEST_TMP"
mkdir -p "$T/sn" "$T/conf" "$T/root"
grep -v '^main "\$@"$' "$TN_TEST_REPO/setup-node.sh" > "$T/sn/setup-node.sh"
ln -s "$TN_TEST_REPO/lib" "$T/sn/lib"
TN_ROOT_PREFIX="$T/root"
tn_test_pre_common
# shellcheck source=/dev/null
source "$T/sn/setup-node.sh"
set +e  # setup-node.sh makes SERVICE_NAME readonly; tn_test_post_common would assign it

# shellcheck disable=SC2034  # read by setup-node.sh
NETWORK=testnet
CONFIG_DIR="$T/conf"
printf 'stored\n' > "$CONFIG_DIR/bls-passphrase"
check_binary_path() { return 0; }
# check_binary_mainnet runs the binary's --version (mainnet_keygen_test.sh tests it):
# here it only records what it was asked.
check_binary_mainnet() { printf 'cbm %s\n' "$BINARY_PATH" >> "$T/cbm"; }
# The recorded image's build-feature check runs the image (docker_image_test.sh and
# setup_release_test.sh test it): here it only records what it was asked.
tn_docker_image_network_ok() { printf '%s %s\n' "$1" "$2" >> "$T/featcheck"; return 0; }
# Images run by digest (TN_DOCKER_REQUIRE_DIGEST defaults to 1); IMG_TAG is the
# older tag form, which a keygen record may still hold and finalize refuses.
IMG="${GAR_IMAGE_BASE}@sha256:1111111111111111111111111111111111111111111111111111111111111111"
IMG_OTHER="${GAR_IMAGE_BASE}@sha256:2222222222222222222222222222222222222222222222222222222222222222"
IMG_TAG="${GAR_IMAGE_BASE}:v0.16.0-adiri"
BIN=/opt/telcoin/telcoin-network

has() {
    case "$1" in
        *"$2"*) echo yes ;;
        *) echo no ;;
    esac
}

# keygen_meta LINE... -- .node-meta as a keygen run left it.
keygen_meta() { printf '%s\n' "PASSPHRASE_METHOD=stdin" "$@" > "$CONFIG_DIR/.node-meta"; }
# fin [VAR=VALUE...] -- finalize_install_inputs in a subshell with the finalize
# flags given (unset ones as main leaves them); RC, ERR, and GOT =
# "method|data dir|image|binary" as finalize resolved them.
# (The body is a function of its own: bash 3.2 misreads a case inside $(...).)
fin_body() {
    local kv
    INSTALL_METHOD="" DATA_DIR="$DEFAULT_DATA_DIR" DOCKER_IMAGE="" BINARY_PATH="" RELEASE_TAG="" NETWORK=testnet
    for kv in "$@"; do
        case "$kv" in
            NETWORK=*) NETWORK="${kv#*=}" ;;
            INSTALL_METHOD=*) INSTALL_METHOD="${kv#*=}" ;;
            RELEASE_TAG=*) RELEASE_TAG="${kv#*=}" ;;
            DATA_DIR=*) DATA_DIR="${kv#*=}" ;;
            DOCKER_IMAGE=*) DOCKER_IMAGE="${kv#*=}" ;;
            BINARY_PATH=*) BINARY_PATH="${kv#*=}" ;;
        esac
    done
    finalize_install_inputs >/dev/null 2>"$T/err" || exit $?
    printf '%s|%s|%s|%s' "$INSTALL_METHOD" "$DATA_DIR" "$DOCKER_IMAGE" "$BINARY_PATH"
}
fin() {
    : > "$T/err"
    GOT="$(fin_body "$@")"
    RC=$?
    ERR="$(cat "$T/err")"
}

# A docker keygen with a custom data dir.
keygen_meta "INSTALL_METHOD=docker" "DATA_DIR=/mnt/tn" "DOCKER_IMAGE=${IMG}"
fin
check "docker: no flags take the keygen record" "0 docker|/mnt/tn|${IMG}|" "$RC $GOT"
check "docker: the recorded image gets the build-feature check" "testnet ${IMG}" "$(cat "$T/featcheck" 2>/dev/null)"
fin INSTALL_METHOD=docker DATA_DIR=/mnt/tn DOCKER_IMAGE="$IMG"
check "docker: the same values as flags pass" "0 docker|/mnt/tn|${IMG}|" "$RC $GOT"
fin INSTALL_METHOD=source
check_rc "docker keygen, --install-method source: refused" 1 "$RC"
check "the refusal names both values" yes "$(has "$ERR" "--install-method source differs from docker")"
check "the refusal says nothing changed" yes "$(has "$ERR" "Nothing was changed")"
fin DATA_DIR=/mnt/other
check_rc "--data-dir other than keygen's: refused" 1 "$RC"
check "data dir refusal names both" yes "$(has "$ERR" "--data-dir /mnt/other differs from /mnt/tn")"
# A --docker-image other than keygen's replaces it (finalize_docker_override, tested
# in setup_release_test.sh): handed over with the recorded image and the flag; the
# recorded image's own checks do not run. So does --release-tag.
finalize_docker_override() { printf '%s %s %s\n' "$1" "$2" "$3" > "$T/override"; }
: > "$T/featcheck"
fin DOCKER_IMAGE="$IMG_OTHER"
check "--docker-image other than keygen's: handed to the override with the recorded image" \
    "0 ${IMG} --docker-image ${IMG_OTHER}" "$RC $(cat "$T/override" 2>/dev/null)"
check "--docker-image other than keygen's: the recorded image is not checked" "" "$(cat "$T/featcheck")"
rm -f "$T/override"
fin DOCKER_IMAGE="$IMG"
check "--docker-image equal to keygen's: no override" "0 none" "$RC $(cat "$T/override" 2>/dev/null || echo none)"
: > "$T/featcheck"
fin RELEASE_TAG=v0.17.0-adiri
check "--release-tag, docker install: handed to the override with the recorded image" \
    "0 ${IMG} --release-tag v0.17.0-adiri" "$RC $(cat "$T/override" 2>/dev/null)"
check "--release-tag, docker install: the recorded image is not checked" "" "$(cat "$T/featcheck")"
rm -f "$T/override"
unset -f finalize_docker_override
# A keygen record that names the image by tag is refused, pointing at the digest form.
keygen_meta "INSTALL_METHOD=docker" "DATA_DIR=/mnt/tn" "DOCKER_IMAGE=${IMG_TAG}"
fin
check_rc "docker: a tag-form keygen record refused" 1 "$RC"
check "tag-form refusal names the record and the digest form" yes \
    "$(has "$ERR" "DOCKER_IMAGE=${IMG_TAG} in $CONFIG_DIR/.node-meta is not an image reference such as ${DEFAULT_DOCKER_IMAGE}")"
keygen_meta "INSTALL_METHOD=docker" "DATA_DIR=/mnt/tn" "DOCKER_IMAGE=${IMG}"

# An existing-binary keygen with the default data dir.
keygen_meta "INSTALL_METHOD=existing" "DATA_DIR=${DEFAULT_DATA_DIR}" "DOCKER_IMAGE=" "BINARY_PATH=${BIN}"
fin
check "existing: no flags take the keygen record" "0 existing|${DEFAULT_DATA_DIR}||${BIN}" "$RC $GOT"
fin BINARY_PATH=/usr/local/bin/telcoin-network
check_rc "--binary-path other than keygen's: refused" 1 "$RC"
check "binary refusal names both" yes "$(has "$ERR" "--binary-path /usr/local/bin/telcoin-network differs from ${BIN}")"
fin DATA_DIR=/mnt/tn
check_rc "--data-dir set where keygen used the default: refused" 1 "$RC"

# A keygen from before the data dir was recorded: the flag is used as given.
keygen_meta "INSTALL_METHOD=existing" "BINARY_PATH=${BIN}"
fin DATA_DIR=/mnt/tn
check "no recorded data dir: the flag is used" "0 existing|/mnt/tn||${BIN}" "$RC $GOT"

# A recorded value gets the checks a flag gets.
keygen_meta "INSTALL_METHOD=existing" "DATA_DIR=/mnt/x y" "BINARY_PATH=${BIN}"
fin
check_rc "a recorded data dir with a space: refused" 1 "$RC"

# On mainnet an existing binary also gets the mainnet build rule; on testnet it does
# not. The passphrase is recorded as a credential here: a recorded stdin is refused
# on mainnet (below).
cred_meta() { printf '%s\n' "PASSPHRASE_METHOD=credential" "$@" > "$CONFIG_DIR/.node-meta"; }
: > "$CONFIG_DIR/bls-passphrase.cred"
cred_meta "INSTALL_METHOD=existing" "DATA_DIR=${DEFAULT_DATA_DIR}" "BINARY_PATH=${BIN}"
: > "$T/cbm"
fin NETWORK=mainnet
check "existing on mainnet: the mainnet build rule runs once" "0 cbm ${BIN}" "$RC $(cat "$T/cbm")"
: > "$T/cbm"
fin
check "existing on testnet: no mainnet build rule" "0 " "$RC $(cat "$T/cbm")"
check_binary_mainnet() { setup_fail "Refusing the node binary at ${BINARY_PATH}: it is not a mainnet build (test)."; }
fin NETWORK=mainnet
check_rc "existing on mainnet, not a mainnet build: refused" 1 "$RC"
check "the binary refusal says why" yes "$(has "$ERR" "it is not a mainnet build")"
check_binary_mainnet() { printf 'cbm %s\n' "$BINARY_PATH" >> "$T/cbm"; }
rm -f "$CONFIG_DIR/bls-passphrase.cred"

# A recorded stdin passphrase is refused on mainnet; testnet takes it.
keygen_meta "INSTALL_METHOD=existing" "DATA_DIR=${DEFAULT_DATA_DIR}" "BINARY_PATH=${BIN}"
fin NETWORK=mainnet
check_rc "recorded stdin on mainnet: refused" 1 "$RC"
check "the stdin refusal names the record" yes "$(has "$ERR" "PASSPHRASE_METHOD=stdin is recorded in")"
check "the stdin refusal names the encrypted credential" yes "$(has "$ERR" "encrypted credential")"
fin
check_rc "recorded stdin on testnet: taken" 0 "$RC"

# fnc NETWORK -- finalize_network_check in a subshell for a finalize on NETWORK; RC, ERR.
fnc() {
    : > "$T/err"
    RC=0
    ( NETWORK="$1"; finalize_network_check ) >/dev/null 2>"$T/err" || RC=$?
    ERR="$(cat "$T/err")"
}
keygen_meta "NETWORK=testnet" "INSTALL_METHOD=existing" "BINARY_PATH=${BIN}"
fnc mainnet
check_rc "network check: a mainnet finalize over a testnet record is refused" 1 "$RC"
check "network check: the refusal names the record" yes "$(has "$ERR" "differs from NETWORK=testnet")"
fnc testnet
check_rc "network check: the recorded network passes" 0 "$RC"
keygen_meta "INSTALL_METHOD=existing" "BINARY_PATH=${BIN}"
fnc mainnet
check_rc "network check: no record passes" 0 "$RC"

# run_json_mode refuses an installed node before the update lock and the layout
# migration it brings, so an older install is left as it is; with no unit the
# lock, the migration and the phase run in that order.
json_set_network() { :; }
json_check_install_flags() { :; }
json_check_keygen_inputs() { :; }
json_require_root() { :; }
tn_acquire_update_lock() { printf 'lock\n' >> "$T/ev"; return 0; }
tn_release_update_lock() { return 0; }
tn_migrate_ownership() { printf 'migrate\n' >> "$T/ev"; return 0; }
json_phase_finalize() { printf 'phase\n' >> "$T/ev"; }
json_phase_keygen() { printf 'phase\n' >> "$T/ev"; }
evs() {
    local e
    e="$(tr '\n' ' ' < "$T/ev" | sed 's/ $//')"
    printf '%s' "${e:-none}"
}
mkdir -p "$TN_ROOT_PREFIX/etc/systemd/system"
printf '[Service]\nExecStart=/opt/telcoin/start-telcoin.sh\n' > "$TN_ROOT_PREFIX/etc/systemd/system/telcoin.service"
keygen_meta "INSTALL_METHOD=existing" "BINARY_PATH=${BIN}"
cp "$CONFIG_DIR/.node-meta" "$T/meta.before"
for phase in finalize keygen; do
    : > "$T/ev"
    rc=0; ( JSON_PHASE="$phase" run_json_mode ) > "$T/out" 2>&1 || rc=$?
    check "installed node, --phase=${phase}: refused before the lock and the migration" "1 none" \
        "$rc $(evs)"
done
check "installed node: .node-meta unchanged" same "$(cmp -s "$T/meta.before" "$CONFIG_DIR/.node-meta" && echo same || echo changed)"
check "installed node: the refusal says why" yes "$(has "$(cat "$T/out")" "already installed")"
rm -f "$TN_ROOT_PREFIX/etc/systemd/system/telcoin.service"
: > "$T/ev"
rc=0; ( JSON_PHASE=finalize run_json_mode ) > "$T/out" 2>&1 || rc=$?
check "no unit: lock, migration, then the phase" "0 lock migrate phase" "$rc $(evs)"
# For finalize the network record check runs after the keys' network check and
# before the lock; keygen does not run it.
setup_keys_network_check() { printf 'keysnet\n' >> "$T/ev"; }
finalize_network_check() { printf 'netcheck\n' >> "$T/ev"; }
setup_keygen_keys_refuse() { :; }
: > "$T/ev"
rc=0; ( JSON_PHASE=finalize run_json_mode ) > "$T/out" 2>&1 || rc=$?
check "finalize: the network record check runs between the network check and the lock" \
    "0 keysnet netcheck lock migrate phase" "$rc $(evs)"
: > "$T/ev"
rc=0; ( JSON_PHASE=keygen run_json_mode ) > "$T/out" 2>&1 || rc=$?
check "keygen: no network record check" "0 keysnet lock migrate phase" "$rc $(evs)"
finish
