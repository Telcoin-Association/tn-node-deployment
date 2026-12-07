#!/usr/bin/env bash
# =============================================================================
# tools/tests/key_backup_test.sh -- lib/tn-key-backup.sh, the key backup runner.
#
# Library mode: sourcing the file under set -euo pipefail defines the kb_*
# functions and runs nothing.
#
# pack mode (`bash lib/tn-key-backup.sh pack ...`): the archive lands in the
# output dir with its .sha256 and only its path is printed; age gets one -r per
# recipient and the plaintext tar of the role's files on stdin; every refusal
# (a cleartext bls.key, no bls.kw, a non-regular file or a symlinked node-keys/,
# too few, duplicate, mixed (post-quantum and X25519) or non-native recipients,
# a bad role or node name, a
# gateway that is not set up) exits 1 before age runs and leaves nothing; every
# header the check must reject (wrong magic, an extra stanza or one of another
# kind, no MAC line, age failing) exits 2 and leaves nothing. Post-quantum
# recipients (age1pq1...) get mlkem768x25519 stanzas of their real size.
#
# run mode (`bash lib/tn-key-backup.sh run`, TN_ROOT_PREFIX at a private tree,
# STATE_DIRECTORY and TMPDIR private): the first run uploads the archive, then
# its .sha256, with the write-only rclone flags and an in-memory config; an
# unchanged second run uploads nothing; a changed key or recipient list uploads
# again; Object Lock flags and rclone.conf reach rclone; unchanged inputs upload
# again once the last upload is 30 days old (half the lock days when that is
# less, at least 1) or its time is missing or ahead; a new, changed or removed
# rclone.conf uploads again; a failed upload exits
# 2, keeps the last good upload in the status file and is retried next run; a
# refusal and every bad backup.env (unknown key, a destination that starts with
# "-" or carries a credential, lock mode without days, lock settings on a
# destination that is not S3: another backend, a local path, a remote of another
# type or missing from rclone.conf) exit 1 and upload nothing; the same
# destinations without a lock, and :s3 or a type = s3 remote with one, pass;
# a change to the lock settings alone uploads again; run uses only the pinned
# binaries and exits 2 without them, even when nothing changed; the scratch dir
# is removed. A destination that sets any option rclone 1.76.0 marks as a
# password or as sensitive is refused, in any case, first or last; account,
# sse_kms_key_id, host, user, url and the other options the documents use are
# allowed.
#
# age and rclone never run for real: stand-ins first on PATH log their argv to
# $T/age.argv and $T/rclone.argv. The age stand-in keeps the plaintext it was
# fed in $T/plain.tgz and writes an age-shaped header (AGE_STUB_MODE breaks it
# on purpose); the rclone stand-in copies a copyto source to $T/remote and fails
# when RCLONE_STUB_FAIL is set. The recipients are fake: the right length and
# alphabet, not real keys.
#
#   bash tools/tests/key_backup_test.sh
#
# Maintainer tooling (not updater-tracked, no sidecar). bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$TN_TEST_TMP"
RUNNER="$TN_TEST_REPO/lib/tn-key-backup.sh"
SH="${BASH:-bash}"
R="$T/root"
export KBT_DIR="$T"
mkdir -p "$T/bin" "$T/tmp" "$T/remote" "$T/state" "$R/etc/telcoin/backup"
: > "$T/age.argv"
: > "$T/rclone.argv"

sha() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum < "$1" | cut -d' ' -f1
    else
        shasum -a 256 < "$1" | cut -d' ' -f1
    fi
}
lines() { wc -l < "$1" | tr -d ' '; }
# matches NAME TEXT ERE -- TEXT matches the extended regular expression ERE.
matches() {
    local re="$3"
    if [[ "$2" =~ $re ]]; then
        check_rc "$1" 0 0
    else
        check "$1" "$re" "$2"
    fi
}

# --- stand-ins --------------------------------------------------------------

# mk_age DEST TAG -- an age stand-in that logs "TAG argv" (the -o path as OUT).
mk_age() {
    cat > "$1" <<STUB
#!/bin/sh
tag='$2'
STUB
    cat >> "$1" <<'STUB'
out=""; n=0; kinds=""; line="$tag"
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; line="$line -o OUT"; shift 2; continue ;;
        -r) n=$((n + 1)); line="$line -r $2"
            case "$2" in age1pq1*) kinds="$kinds P" ;; *) kinds="$kinds X" ;; esac
            shift 2; continue ;;
        --version) echo v1.4.0; exit 0 ;;
        *) line="$line $1" ;;
    esac
    shift
done
echo "$line" >> "$KBT_DIR/age.argv"
cat > "$KBT_DIR/plain.tgz"
if [ "${AGE_STUB_MODE:-}" = fail ]; then echo "age: stand-in failure" >&2; exit 1; fi
[ -n "$out" ] || exit 9
B=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
# A post-quantum stanza argument is 1494 base64 characters.
L="$(printf '%1494s' '' | tr ' ' A)"
{
    if [ "${AGE_STUB_MODE:-}" = badmagic ]; then echo "age-encryption.org/v2"; else echo "age-encryption.org/v1"; fi
    for k in $kinds; do
        if [ "$k" = P ] && [ "${AGE_STUB_MODE:-}" != wrongkind ]; then echo "-> mlkem768x25519 $L"; else echo "-> X25519 $B"; fi
        echo "$B"
    done
    case "${AGE_STUB_MODE:-}" in
        extra) echo "-> X25519 $B"; echo "$B" ;;
        scrypt) echo "-> scrypt $B 18"; echo "$B" ;;
    esac
    [ "${AGE_STUB_MODE:-}" = nomac ] || echo "--- $B"
    cat "$KBT_DIR/plain.tgz"
} > "$out"
STUB
    chmod 0755 "$1"
}

# mk_rclone DEST TAG -- an rclone stand-in that logs "TAG|arg|arg|..." with the
# scratch dir shown as SCRATCH/, and copies a copyto source to $T/remote.
mk_rclone() {
    cat > "$1" <<STUB
#!/bin/sh
tag='$2'
STUB
    cat >> "$1" <<'STUB'
{ printf '%s|' "$tag" "$@"; echo; } | sed "s#$KBT_DIR/tmp/[^/|]*/#SCRATCH/#g" >> "$KBT_DIR/rclone.argv"
if [ -n "${RCLONE_STUB_FAIL:-}" ]; then echo "rclone: stand-in failure" >&2; exit 1; fi
if [ "$1" = copyto ]; then cp "$2" "$KBT_DIR/remote/${3##*/}"; fi
exit 0
STUB
    chmod 0755 "$1"
}

mk_age "$T/bin/age" path
mk_rclone "$T/bin/rclone" path
export PATH="$T/bin:$PATH"

# --- fixtures ---------------------------------------------------------------

Q57=""
while [ ${#Q57} -lt 57 ]; do Q57="${Q57}q"; done
K1="age1${Q57}p"
K2="age1${Q57}z"
K3="age1${Q57}r"
printf '%s\n' "# key holders (fake keys)" "$K1" "" "  $K2  " "$K3" > "$T/rcp-main"
printf '%s\n' "$K1" > "$T/rcp1"
printf '%s\n' "$K1" "$K2" "$K3" > "$T/rcp3"
printf '%s\n' "$K1" "$K2" "$K1" > "$T/rcp-dup"
printf '%s\n' "$K1" "age1fakeplugin1q${Q57}qq" > "$T/rcp-plugin"
printf '%s\n' "$K1" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKE x@y" > "$T/rcp-ssh"
# Post-quantum keys: "age1pq1" and 1952 characters, fake like K1 to K3.
Q1951="$(printf '%1951s' '' | tr ' ' q)"
P1="age1pq1${Q1951}p"
P2="age1pq1${Q1951}z"
P3="age1pq1${Q1951}r"
printf '%s\n' "# key holders (fake post-quantum keys)" "$P1" "$P2" "$P3" > "$T/rcp-pq"
printf '%s\n' "$K1" "$P1" > "$T/rcp-mix"
printf '%s\n' "$P1" "age1pq1${Q1951}" > "$T/rcp-pqshort"
# 32 (KB_MAX_RECIPIENTS) distinct post-quantum keys: a header past 8 KiB.
: > "$T/rcp-pq32"
for c in q p z r y 9 x 8 g f 2 t v d w 0 s 3 j n 5 4 k h c e 6 m u a 7 l; do
    printf '%s\n' "age1pq1${Q1951}${c}" >> "$T/rcp-pq32"
done

mk_data() {
    rm -rf "$T/data"
    mkdir -p "$T/data/node-keys"
    printf 'wrapped\n' > "$T/data/node-keys/bls.kw"
    printf 'primary\n' > "$T/data/node-keys/primary.key"
    printf 'network\n' > "$T/data/node-keys/network.key"
    printf 'name: example-validator-1\n' > "$T/data/node-info.yaml"
}

# pack ARGS... -- run pack into a fresh $T/out; stdout in $T/stdout, stderr in $T/err.
pack() {
    rm -rf "$T/out"
    mkdir -p "$T/out"
    "$SH" "$RUNNER" pack "$@" > "$T/stdout" 2> "$T/err"
}
vpack() { pack --role validator --node-name example-validator-1 --data-dir "$T/data" --output-dir "$T/out" "$@"; }
outfiles() { ls -A "$T/out"; }

# --- library mode -----------------------------------------------------------

# shellcheck disable=SC2016  # the child shell expands it
out="$("$SH" -c 'set -euo pipefail; source "$1"; declare -F kb_main >/dev/null && printf "sourced %s\n" "$KEY_BACKUP_VERSION"' _ "$RUNNER" 2>&1)"
check_rc "sourcing under set -euo pipefail succeeds" 0 "$?"
check "sourcing defines the functions and runs nothing" "sourced 1.1.0" "$out"

# --- pack: success ----------------------------------------------------------

mk_data
vpack --recipients-file "$T/rcp-main"
rc=$?
check_rc "pack: exits 0" 0 "$rc"
path="$(cat "$T/stdout")"
name="${path##*/}"
check "pack: prints only the archive path" "$T/out/$name" "$path"
matches "pack: named node-role-timestamp-random" "$name" '^example-validator-1-validator-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{12}\.tar\.gz\.age$'
check "pack: the archive and its .sha256 are all it leaves" "$(printf '%s\n%s' "$name" "$name.sha256")" "$(outfiles)"
check "pack: the .sha256 names the archive" "$(sha "$path")  $name" "$(cat "$path.sha256" 2>/dev/null)"
check "pack: age gets -e, one -r per recipient and -o" "path -e -r $K1 -r $K2 -r $K3 -o OUT" "$(tail -n1 "$T/age.argv")"
check "pack: age is fed node-keys/ and node-info.yaml" "$(printf '%s\n' node-info.yaml node-keys/ node-keys/bls.kw node-keys/network.key node-keys/primary.key)" \
    "$(tar -tzf "$T/plain.tgz" | LC_ALL=C sort)"
check "pack: the archive starts with the age header" "age-encryption.org/v1" "$(head -n1 "$path")"

printf '%s\n' "$K1" "$K2" > "$T/rcp2"
rm -f "$T/data/node-info.yaml"
vpack --recipients-file "$T/rcp2"
check_rc "pack: node-info.yaml is optional" 0 "$?"
check "pack: without node-info.yaml only node-keys/ is fed" "$(printf '%s\n' node-keys/ node-keys/bls.kw node-keys/network.key node-keys/primary.key)" \
    "$(tar -tzf "$T/plain.tgz" | LC_ALL=C sort)"

# --- pack: post-quantum recipients --------------------------------------------

# header_bytes FILE -- the size of FILE's age header, up to and with the MAC line.
header_bytes() { LC_ALL=C awk '/^---/ { print c + length($0) + 1; exit } { c += length($0) + 1 }' "$1"; }

mk_data
vpack --recipients-file "$T/rcp-pq"
check_rc "pack pq: exits 0" 0 "$?"
path="$(cat "$T/stdout")"
check "pack pq: age gets one -r per post-quantum recipient" "path -e -r $P1 -r $P2 -r $P3 -o OUT" "$(tail -n1 "$T/age.argv")"
check "pack pq: one mlkem768x25519 stanza per recipient" "3" "$(grep -a -c '^-> mlkem768x25519 ' "$path")"
vpack --recipients-file "$T/rcp-pq32" --min-recipients 32
check_rc "pack pq: 32 recipients exit 0" 0 "$?"
path="$(cat "$T/stdout")"
check "pack pq: 32 recipients, 32 stanzas" "32" "$(grep -a -c '^-> mlkem768x25519 ' "$path")"
check "pack pq: 32 recipients make a header past 8 KiB" "yes" "$(test "$(header_bytes "$path")" -gt 8192 && echo yes)"

# --- pack: refusals (rc 1, age never runs, nothing left) ----------------------

# refused NAME PATTERN ARGS... -- pack ARGS exits 1, leaves nothing, never runs
# age, and says PATTERN on stderr.
refused() {
    local nm="$1" pat="$2" before rc
    shift 2
    before="$(lines "$T/age.argv")"
    pack "$@"
    rc=$?
    check_rc "refuse: ${nm}: exits 1" 1 "$rc"
    check "refuse: ${nm}: leaves nothing" "" "$(outfiles)"
    check "refuse: ${nm}: age never runs" "$before" "$(lines "$T/age.argv")"
    if grep -q -- "$pat" "$T/err"; then
        check_rc "refuse: ${nm}: says why" 0 0
    else
        check "refuse: ${nm}: says why" "$pat" "$(cat "$T/err")"
    fi
}
V=(--role validator --node-name example-validator-1 --data-dir "$T/data" --output-dir "$T/out")

mk_data
printf 'cleartext\n' > "$T/data/node-keys/bls.key"
refused "a cleartext bls.key" "bls.key" "${V[@]}" --recipients-file "$T/rcp-main"
mk_data
rm -f "$T/data/node-keys/bls.kw"
refused "no bls.kw" "bls.kw" "${V[@]}" --recipients-file "$T/rcp-main"
mk_data
ln -s /etc/hostname "$T/data/node-keys/link.key"
refused "a symlink inside node-keys" "not a regular file" "${V[@]}" --recipients-file "$T/rcp-main"
mk_data
mv "$T/data/node-keys" "$T/data/real-keys"
ln -s real-keys "$T/data/node-keys"
refused "a symlinked node-keys" "node-keys" "${V[@]}" --recipients-file "$T/rcp-main"
mk_data
rm -f "$T/data/node-info.yaml"
ln -s /etc/hostname "$T/data/node-info.yaml"
refused "a symlinked node-info.yaml" "node-info.yaml" "${V[@]}" --recipients-file "$T/rcp-main"
mk_data
rm -rf "$T/data/node-keys"
refused "no node-keys" "node-keys" "${V[@]}" --recipients-file "$T/rcp-main"

mk_data
refused "one recipient, default minimum 2" "minimum" "${V[@]}" --recipients-file "$T/rcp1"
refused "three recipients, minimum 4" "minimum" "${V[@]}" --recipients-file "$T/rcp3" --min-recipients 4
refused "a duplicate recipient" "duplicate" "${V[@]}" --recipients-file "$T/rcp-dup"
refused "a plugin recipient" "native age recipient" "${V[@]}" --recipients-file "$T/rcp-plugin"
refused "an ssh recipient" "native age recipient" "${V[@]}" --recipients-file "$T/rcp-ssh"
refused "post-quantum and X25519 recipients together" "mixes" "${V[@]}" --recipients-file "$T/rcp-mix"
refused "a post-quantum recipient one character short" "native age recipient" "${V[@]}" --recipients-file "$T/rcp-pqshort"
refused "no recipients file" "recipients" "${V[@]}" --recipients-file "$T/nope"
refused "a bad role" "role" --role signer --node-name example-validator-1 --data-dir "$T/data" --output-dir "$T/out" --recipients-file "$T/rcp-main"
refused "a bad node name" "node name" --role validator --node-name ../example-validator-1 --data-dir "$T/data" --output-dir "$T/out" --recipients-file "$T/rcp-main"
refused "a bad minimum" "minimum" "${V[@]}" --recipients-file "$T/rcp-main" --min-recipients 0
refused "an unknown option" "unknown" "${V[@]}" --recipients-file "$T/rcp-main" --bogus

# --- pack: header checks (rc 2, nothing left) --------------------------------

for mode in badmagic extra scrypt nomac fail; do
    AGE_STUB_MODE="$mode" vpack --recipients-file "$T/rcp-main"
    check_rc "header: ${mode}: exits 2" 2 "$?"
    check "header: ${mode}: leaves nothing" "" "$(outfiles)"
    check "header: ${mode}: prints no path" "" "$(cat "$T/stdout")"
done
AGE_STUB_MODE=wrongkind vpack --recipients-file "$T/rcp-pq"
check_rc "header: X25519 stanzas for post-quantum recipients: exits 2" 2 "$?"
check "header: X25519 stanzas for post-quantum recipients: leaves nothing" "" "$(outfiles)"
check "header: X25519 stanzas for post-quantum recipients: says which kind" "1" "$(grep -c 'not one mlkem768x25519 stanza per recipient' "$T/err")"

# --- pack: gateway ----------------------------------------------------------

GWP=(--role gateway --node-name example-gateway-1 --output-dir "$T/out" --recipients-file "$T/rcp-main")
refused "a gateway that is not set up" "gateway.meta" "${GWP[@]}"
mkdir -p "$R/etc/telcoin/gateway" "$R/var/lib/caddy/.local/share/caddy/certificates/acme" "$R/var/lib/caddy/.local/share/caddy/acme"
printf 'MODE=caddy\n' > "$R/etc/telcoin/gateway/gateway.meta"
printf 'key\n' > "$R/var/lib/caddy/.local/share/caddy/certificates/acme/rpc.example.org.key"
printf 'acct\n' > "$R/var/lib/caddy/.local/share/caddy/acme/account.key"
TN_ROOT_PREFIX="$R" pack "${GWP[@]}"
check_rc "gateway: exits 0" 0 "$?"
check "gateway: the gateway dir and Caddy's data dir, by their paths from /" \
    "$(printf '%s\n' etc/telcoin/gateway/ etc/telcoin/gateway/gateway.meta var/lib/caddy/.local/share/caddy/ \
        var/lib/caddy/.local/share/caddy/acme/ var/lib/caddy/.local/share/caddy/acme/account.key \
        var/lib/caddy/.local/share/caddy/certificates/ var/lib/caddy/.local/share/caddy/certificates/acme/ \
        var/lib/caddy/.local/share/caddy/certificates/acme/rpc.example.org.key)" \
    "$(tar -tzf "$T/plain.tgz" | LC_ALL=C sort)"
matches "gateway: the archive is named for the gateway role" "$(cat "$T/stdout")" '/example-gateway-1-gateway-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{12}\.tar\.gz\.age$'
rm -rf "$R/var/lib/caddy"
TN_ROOT_PREFIX="$R" pack "${GWP[@]}"
check_rc "gateway: without Caddy only the gateway dir" 0 "$?"
check "gateway: without Caddy, its contents" "$(printf '%s\n' etc/telcoin/gateway/ etc/telcoin/gateway/gateway.meta)" \
    "$(tar -tzf "$T/plain.tgz" | LC_ALL=C sort)"

# --- run mode ---------------------------------------------------------------

PINNED="$R/usr/local/lib/telcoin/backup/bin"
mkdir -p "$PINNED"
mk_age "$PINNED/age" pinned
mk_rclone "$PINNED/rclone" pinned

DEST=":s3,env_auth,provider=AWS,region=example-region-1:example-bucket/example-validator-1"
WRITE_ONLY="--no-check-dest|--s3-no-check-bucket|--s3-no-head|--gcs-no-check-bucket|--azureblob-no-check-container|"
write_env() {
    printf '%s\n' "ROLE=validator" "NODE_NAME=example-validator-1" "DATA_DIR=$T/data" "DESTINATION=$DEST" "MIN_RECIPIENTS=${MINR:-2}" "$@" \
        > "$R/etc/telcoin/backup/backup.env"
}
run() {
    TN_ROOT_PREFIX="$R" STATE_DIRECTORY="$T/state" TMPDIR="$T/tmp" "$SH" "$RUNNER" run > "$T/stdout" 2> "$T/err"
}
status_get() { grep -m1 "^$1=" "$T/state/status" 2>/dev/null | cut -d= -f2-; }
# remote_name -- the archive the newest upload pair sent (field 3 of its first line).
remote_name() { tail -n2 "$T/rclone.argv" | head -n1 | cut -d'|' -f3 | sed 's#^SCRATCH/##'; }
# rclone_tail N -- the last N rclone lines with the newest archive name as NAME.
rclone_tail() { tail -n "$1" "$T/rclone.argv" | sed "s#$(remote_name)#NAME#g"; }

mk_data
write_env
cp "$T/rcp-main" "$R/etc/telcoin/backup/recipients"
run
check_rc "run: the first run exits 0" 0 "$?"
check "run: the archive, then its .sha256, write-only flags, in-memory config" \
    "$(printf '%s\n' "pinned|copyto|SCRATCH/NAME|${DEST}/NAME|--config||${WRITE_ONLY}" \
        "pinned|copyto|SCRATCH/NAME.sha256|${DEST}/NAME.sha256|--config||${WRITE_ONLY}")" \
    "$(rclone_tail 2)"
first="$(remote_name)"
check "run: the uploaded .sha256 matches the uploaded archive" "$(sha "$T/remote/$first")  $first" "$(cat "$T/remote/$first.sha256")"
check "run: status result uploaded" "uploaded" "$(status_get result)"
check "run: status names the archive" "$first" "$(status_get last_archive)"
check "run: status has no error" "" "$(status_get last_error)"
check "run: the scratch dir is removed" "" "$(ls -A "$T/tmp")"
matches "run: status has the upload time" "$(status_get last_upload)" '^[0-9]+$'

n_rc="$(lines "$T/rclone.argv")"
n_age="$(lines "$T/age.argv")"
run
check_rc "unchanged: exits 0" 0 "$?"
check "unchanged: nothing uploaded" "$n_rc" "$(lines "$T/rclone.argv")"
check "unchanged: age never runs" "$n_age" "$(lines "$T/age.argv")"
check "unchanged: status result unchanged" "unchanged" "$(status_get result)"
check "unchanged: the last archive stays" "$first" "$(status_get last_archive)"

printf 'primary2\n' > "$T/data/node-keys/primary.key"
run
check_rc "changed key: exits 0" 0 "$?"
check "changed key: uploads again" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"

printf '%s\n' "$K1" "$K2" > "$R/etc/telcoin/backup/recipients"
run
check_rc "changed recipients: exits 0" 0 "$?"
check "changed recipients: uploads again" "$((n_rc + 4))" "$(lines "$T/rclone.argv")"
check "changed recipients: age gets the new list" "pinned -e -r $K1 -r $K2 -o OUT" "$(tail -n1 "$T/age.argv")"

n_rc="$(lines "$T/rclone.argv")"
write_env S3_OBJECT_LOCK_MODE=GOVERNANCE S3_OBJECT_LOCK_RETAIN_DAYS=30
run
check_rc "object lock: exits 0" 0 "$?"
check "object lock: policy alone uploads a new archive" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
check "object lock: mode and retain-until reach rclone" \
    "pinned|copyto|SCRATCH/NAME|${DEST}/NAME|--config||${WRITE_ONLY}--s3-object-lock-mode|GOVERNANCE|--s3-object-lock-retain-until-date|30d|" \
    "$(rclone_tail 2 | head -n1)"
write_env S3_OBJECT_LOCK_MODE=COMPLIANCE S3_OBJECT_LOCK_RETAIN_DAYS=30
run
check_rc "object lock: changing only the mode exits 0" 0 "$?"
check "object lock: changing only the mode uploads again" "$((n_rc + 4))" "$(lines "$T/rclone.argv")"
write_env S3_OBJECT_LOCK_MODE=COMPLIANCE S3_OBJECT_LOCK_RETAIN_DAYS=60
run
check_rc "object lock: changing only the duration exits 0" 0 "$?"
check "object lock: changing only the duration uploads again" "$((n_rc + 6))" "$(lines "$T/rclone.argv")"

printf 'primary4\n' > "$T/data/node-keys/primary.key"
write_env
printf '[sftp1]\ntype = sftp\n' > "$R/etc/telcoin/backup/rclone.conf"
run
check_rc "rclone.conf: exits 0" 0 "$?"
check "rclone.conf: used as the config" "pinned|copyto|SCRATCH/NAME|${DEST}/NAME|--config|$R/etc/telcoin/backup/rclone.conf|${WRITE_ONLY}" \
    "$(rclone_tail 2 | head -n1)"
rm -f "$R/etc/telcoin/backup/rclone.conf"

# --- refresh: unchanged inputs upload again once the last upload is old -------

# last_upload_back DAYS -- move the status file's last_upload DAYS days back
# (a negative DAYS puts it ahead of now).
last_upload_back() {
    local t
    t=$(( $(date -u +%s) - $1 * 86400 ))
    sed "s/^last_upload=.*/last_upload=${t}/" "$T/state/status" > "$T/state/status.new" \
        && mv "$T/state/status.new" "$T/state/status"
}
# err_has NAME TEXT -- the run's journal lines hold TEXT.
err_has() {
    case "$(cat "$T/err")" in *"$2"*) check_rc "$1" 0 0 ;; *) check "$1" "*$2*" "$(cat "$T/err")" ;; esac
}

printf 'primary4r\n' > "$T/data/node-keys/primary.key"
run
check_rc "refresh: a changed key uploads" 0 "$?"
n_rc="$(lines "$T/rclone.argv")"
last_upload_back 29
run
check_rc "refresh: 29 days after the last upload: exits 0" 0 "$?"
check "refresh: 29 days after the last upload: nothing uploaded" "$n_rc" "$(lines "$T/rclone.argv")"
check "refresh: 29 days after the last upload: status result unchanged" "unchanged" "$(status_get result)"
err_has "refresh: 29 days after the last upload: the journal says how old it is" "29 days old"
last_upload_back 31
run
check_rc "refresh: 31 days after the last upload: exits 0" 0 "$?"
check "refresh: 31 days after the last upload: a new archive and its .sha256" \
    "$(printf '%s\n' "pinned|copyto|SCRATCH/NAME|${DEST}/NAME|--config||${WRITE_ONLY}" \
        "pinned|copyto|SCRATCH/NAME.sha256|${DEST}/NAME.sha256|--config||${WRITE_ONLY}")" \
    "$(rclone_tail 2)"
check "refresh: 31 days after the last upload: two uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
check "refresh: 31 days after the last upload: status result uploaded" "uploaded" "$(status_get result)"
err_has "refresh: 31 days after the last upload: the journal says why" "the inputs are unchanged and the last upload is 31 days old"
n_rc="$(lines "$T/rclone.argv")"
run
check "refresh: right after the refresh: nothing uploaded" "$n_rc" "$(lines "$T/rclone.argv")"
sed '/^last_upload=/d' "$T/state/status" > "$T/state/status.new" && mv "$T/state/status.new" "$T/state/status"
run
check "refresh: no last_upload in the status file: uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
n_rc="$(lines "$T/rclone.argv")"
rm -f "$T/state/status"
run
check "refresh: no status file: uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
n_rc="$(lines "$T/rclone.argv")"
last_upload_back -2
run
check "refresh: a last_upload in the future: uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"

# A lock of 20 days: a new archive every 10 days, before the last one's
# retention ends. A lock of 1 day: every day, not every run.
write_env S3_OBJECT_LOCK_MODE=GOVERNANCE S3_OBJECT_LOCK_RETAIN_DAYS=20
run
n_rc="$(lines "$T/rclone.argv")"
last_upload_back 9
run
check "refresh: lock 20 days, 9 days after the last upload: nothing uploaded" "$n_rc" "$(lines "$T/rclone.argv")"
last_upload_back 11
run
check "refresh: lock 20 days, 11 days after the last upload: uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
check "refresh: lock 20 days: the new archive gets the lock" \
    "pinned|copyto|SCRATCH/NAME|${DEST}/NAME|--config||${WRITE_ONLY}--s3-object-lock-mode|GOVERNANCE|--s3-object-lock-retain-until-date|20d|" \
    "$(rclone_tail 2 | head -n1)"
write_env S3_OBJECT_LOCK_MODE=GOVERNANCE S3_OBJECT_LOCK_RETAIN_DAYS=1
run
n_rc="$(lines "$T/rclone.argv")"
run
check "refresh: lock 1 day, right after the last upload: nothing uploaded" "$n_rc" "$(lines "$T/rclone.argv")"
last_upload_back 1
run
check "refresh: lock 1 day, a day after the last upload: uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
write_env

# The rclone.conf the run uses is part of what decides an upload: a remote
# moved to another store under the same name gets an archive at the next run.
run
n_rc="$(lines "$T/rclone.argv")"
printf '[store]\ntype = s3\nendpoint = https://store-a.example\n' > "$R/etc/telcoin/backup/rclone.conf"
run
check "rclone.conf: a new rclone.conf uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
n_rc="$(lines "$T/rclone.argv")"
run
check "rclone.conf: the same rclone.conf uploads nothing" "$n_rc" "$(lines "$T/rclone.argv")"
printf '[store]\ntype = s3\nendpoint = https://store-b.example\n' > "$R/etc/telcoin/backup/rclone.conf"
run
check_rc "rclone.conf: a changed rclone.conf exits 0" 0 "$?"
check "rclone.conf: a changed rclone.conf uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
n_rc="$(lines "$T/rclone.argv")"
rm -f "$R/etc/telcoin/backup/rclone.conf"
run
check "rclone.conf: removing rclone.conf uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"

good="$(status_get last_archive)"
good_hash="$(cat "$T/state/uploaded")"
printf 'primary5\n' > "$T/data/node-keys/primary.key"
RCLONE_STUB_FAIL=1 run
check_rc "upload fails: exits 2" 2 "$?"
check "upload fails: status result failed" "failed" "$(status_get result)"
check "upload fails: the last good archive stays" "$good" "$(status_get last_archive)"
check "upload fails: the uploaded hash stays" "$good_hash" "$(cat "$T/state/uploaded")"
case "$(status_get last_error)" in *upload*) check_rc "upload fails: status says the upload failed" 0 0 ;;
    *) check "upload fails: status says the upload failed" "*upload*" "$(status_get last_error)" ;; esac
check "upload fails: the scratch dir is removed" "" "$(ls -A "$T/tmp")"
n_rc="$(lines "$T/rclone.argv")"
run
check_rc "upload fails: the next run exits 0" 0 "$?"
check "upload fails: the next run uploads" "$((n_rc + 2))" "$(lines "$T/rclone.argv")"
check "upload fails: the next run clears the error" "" "$(status_get last_error)"

# run_refused NAME PATTERN -- run exits 1, uploads nothing, status refused.
run_refused() {
    local before rc
    before="$(lines "$T/rclone.argv")"
    run
    rc=$?
    check_rc "run refuse: ${1}: exits 1" 1 "$rc"
    check "run refuse: ${1}: uploads nothing" "$before" "$(lines "$T/rclone.argv")"
    check "run refuse: ${1}: status result refused" "refused" "$(status_get result)"
    case "$(status_get last_error)" in *"$2"*) check_rc "run refuse: ${1}: status says why" 0 0 ;;
        *) check "run refuse: ${1}: status says why" "*$2*" "$(status_get last_error)" ;; esac
}
printf 'cleartext\n' > "$T/data/node-keys/bls.key"
run_refused "a cleartext bls.key" "bls.key"
rm -f "$T/data/node-keys/bls.key"
write_env FOO=bar
run_refused "an unknown key in backup.env" "FOO"
DEST="-x" write_env
run_refused "a destination that starts with -" "DESTINATION"
DEST=":s3,env_auth=false,access_key_id=FAKEKEYID,secret_access_key=fake-not-a-secret:bucket/example-validator-1" write_env
run_refused "a credential in the destination" "rclone.conf"
DEST=":s3,env_auth,provider=AWS,bearer_token=fake-not-a-token:bucket/example-validator-1" write_env
run_refused "a bearer token in the destination" "(bearer_token)"

# Every option name that rclone 1.76.0 marks as a password or as sensitive
# (`rclone config providers`: IsPassword or Sensitive), and account_key, which
# the check refused before, is refused in a destination. account (the Azure
# storage account of the documented destination), sse_kms_key_id (a KMS key's
# id) and host, user and url (named by the documented SFTP and WebDAV
# destinations) are marked too, and stay allowed with the other options the
# documents use.
SECRET_NAMES="access_grant access_key_id access_token account_id account_key api_key api_password
api_secret api_url app_id app_token apple_id application_credential_id
application_credential_name application_credential_secret auth_token authorization
base_folder_uuid bearer_token client_access_token client_certificate_password client_id
client_refresh_token client_salted_key_pass client_secret client_uid cloud_name compartment
config_credentials connection_string cookies deleted_id device_id domain drive_id email
file_password folder_password impersonate impersonate_admin key key_file_pass key_pem
library_key link_password mailbox_password master_key master_keys mnemonic msi_client_id
msi_mi_res_id msi_object_id namenode namespace otp_secret_key pass passphrase password
password2 permanent_token plex_password plex_token plex_username private_access_key
private_key project_number public_key refresh_token resource_key root_folder_id
root_folder_slug root_id sas_url secret secret_access_key service_account_credentials
service_principal_name session_id session_token spn sse_customer_key
sse_customer_key_base64 sse_customer_key_md5 team_drive tenant tenant_domain tenant_id
token trust_token user_id user_project username workspace_id workstation"
ALLOWED_NAMES="env_auth region endpoint provider sse_kms_key_id key_file service_account_file
server_side_encryption storage_class location account bucket_policy_only host user url"
# dest_check NAME... -- "NAME RC" per NAME: kb_config_check's rc for an :s3
# destination that sets NAME, as the last option and as the first.
dest_check() {
    # shellcheck disable=SC2016  # the child shell expands it
    "$SH" -c '
        source "$1" || exit 9
        shift
        for n in "$@"; do
            for d in ":s3,env_auth,provider=AWS,${n}=example:bucket/x" ":s3,${n}=example,env_auth:bucket/x"; do
                KB_ROLE=validator KB_NODE_NAME=example-validator-1 KB_DATA_DIR="" KB_MIN_RECIPIENTS=""
                KB_LOCK_MODE="" KB_LOCK_DAYS="" KB_DESTINATION="$d"
                kb_config_check
                printf "%s %s\n" "$n" "$?"
            done
        done' _ "$RUNNER" "$@"
}
# shellcheck disable=SC2086  # one word per name
n_names="$(printf '%s\n' $SECRET_NAMES | wc -l | tr -d ' ')"
check "destination: the refused names are rclone's 98 marked, less 5, and account_key" 94 "$n_names"
# shellcheck disable=SC2086
dest_check $SECRET_NAMES > "$T/dest.rc"
check "destination: two results per refused name" "$((n_names * 2))" "$(lines "$T/dest.rc")"
while read -r n rc; do
    check_rc "destination: ${n}= is refused" 1 "$rc"
done < "$T/dest.rc"
upper="$(printf '%s' "$SECRET_NAMES" | tr '[:lower:]' '[:upper:]')"
# shellcheck disable=SC2086
dest_check $upper > "$T/dest.rc"
check "destination: the refused names in capitals: two results each" "$((n_names * 2))" "$(lines "$T/dest.rc")"
check "destination: the refused names in capitals are refused" "" "$(grep -v ' 1$' "$T/dest.rc")"
# shellcheck disable=SC2086
dest_check $ALLOWED_NAMES > "$T/dest.rc"
check "destination: two results per allowed name" 30 "$(lines "$T/dest.rc")"
while read -r n rc; do
    check_rc "destination: ${n}= is allowed" 0 "$rc"
done < "$T/dest.rc"
# The on-the-fly SFTP destination passes with host and user, not with a password.
# shellcheck disable=SC2016  # the child shell expands it
sftp_rc="$("$SH" -c '
    source "$1" || exit 9
    KB_ROLE=validator KB_NODE_NAME=example-validator-1 KB_DATA_DIR="" KB_MIN_RECIPIENTS=""
    KB_LOCK_MODE="" KB_LOCK_DAYS=""
    for KB_DESTINATION in ":sftp,host=h,user=u:/path" ":sftp,host=h,user=u,pass=x:/path"; do
        kb_config_check
        printf "%s " "$?"
    done' _ "$RUNNER")"
check "destination: :sftp with host and user passes, with pass= it is refused" "0 1 " "$sftp_rc"

write_env S3_OBJECT_LOCK_MODE=GOVERNANCE
run_refused "a lock mode without days" "S3_OBJECT_LOCK_RETAIN_DAYS"
MINR=5 write_env
run_refused "fewer recipients than MIN_RECIPIENTS" "minimum"
rm -f "$R/etc/telcoin/backup/backup.env"
run_refused "no backup.env" "backup.env"

# --- Object Lock settings need an S3 destination ------------------------------

printf '%s\n' "[store]" "type = s3" "provider = Minio" "" "[dav]" "type = webdav" "url = https://dav.example" \
    > "$R/etc/telcoin/backup/rclone.conf"
for d in ":gcs,env_auth,bucket_policy_only=true:example-bucket/example-validator-1" "dav:example-validator-1" \
    "missing:example-bucket/example-validator-1" "/mnt/backups/example-validator-1"; do
    DEST="$d" write_env S3_OBJECT_LOCK_MODE=COMPLIANCE S3_OBJECT_LOCK_RETAIN_DAYS=30
    run_refused "object lock on ${d}" "type = s3"
    DEST="$d" write_env
    run
    check_rc "no object lock on ${d}: exits 0" 0 "$?"
done
for d in ":s3:example-bucket/example-validator-1" "store:example-bucket/example-validator-1" \
    "store,region=example-region-1:example-bucket/example-validator-1"; do
    DEST="$d" write_env S3_OBJECT_LOCK_MODE=COMPLIANCE S3_OBJECT_LOCK_RETAIN_DAYS=30
    run
    check_rc "object lock on ${d}: exits 0" 0 "$?"
    check "object lock on ${d}: the lock reaches rclone" \
        "pinned|copyto|SCRATCH/NAME|${d}/NAME|--config|$R/etc/telcoin/backup/rclone.conf|${WRITE_ONLY}--s3-object-lock-mode|COMPLIANCE|--s3-object-lock-retain-until-date|30d|" \
        "$(rclone_tail 2 | head -n1)"
    DEST="$d" write_env
    run
    check_rc "no object lock on ${d}: exits 0" 0 "$?"
done
rm -f "$R/etc/telcoin/backup/rclone.conf"
DEST="store:example-bucket/example-validator-1" write_env S3_OBJECT_LOCK_MODE=COMPLIANCE S3_OBJECT_LOCK_RETAIN_DAYS=30
run_refused "object lock on a named remote with no rclone.conf" "type = s3"

write_env
printf 'primary6\n' > "$T/data/node-keys/primary.key"
run
check_rc "pinned: exits 0" 0 "$?"
check "pinned: age from the pinned dir" "pinned" "$(tail -n1 "$T/age.argv" | cut -d' ' -f1)"
check "pinned: rclone from the pinned dir" "pinned" "$(tail -n1 "$T/rclone.argv" | cut -d'|' -f1)"

n_rc="$(lines "$T/rclone.argv")"
n_age="$(lines "$T/age.argv")"
for tool in age rclone; do
    mv "$PINNED/$tool" "$PINNED/$tool.saved"
    run
    check_rc "missing pinned $tool with unchanged inputs: exits 2" 2 "$?"
    check "missing pinned $tool: status is failed" "failed" "$(status_get result)"
    check "missing pinned $tool: never invokes age from PATH" "$n_age" "$(lines "$T/age.argv")"
    check "missing pinned $tool: never invokes rclone from PATH" "$n_rc" "$(lines "$T/rclone.argv")"
    mv "$PINNED/$tool.saved" "$PINNED/$tool"
done

finish
