#!/usr/bin/env bash
# =============================================================================
# tools/tests/setup_backup_test.sh -- setup-backup.sh and lib/backup.sh: the
# encrypted key backup add-on.
#
#   pins       lib/backup.sh pins age v1.4.0 and rclone v1.76.0 with the
#              published sha256 of each linux amd64 and arm64 archive;
#   refusals   every bad input (no --yes without a terminal, a missing, short or
#              bad recipient list, a bad role, no destination, a credential in
#              the destination, lock mode without days, a cleartext bls.key, a
#              gateway that is not set up, an unknown option, not root, an
#              unsupported CPU) exits 1 before anything is written or downloaded;
#   enable     downloads the two archives for the CPU, checks them against the
#              pins, installs age, rclone, the pins file, the runner, backup.env,
#              the recipients, the three units, reloads systemd, enables the path
#              unit and the timer, takes and releases the update lock, refreshes
#              the host baseline and runs the first backup (which uploads);
#   idempotent a second enable with the same inputs downloads nothing, rewrites
#              nothing, uploads a new archive and exits 0 (run with the same
#              inputs uploads nothing); a damaged install is
#              repaired; a download that does not match its pin exits 2 and
#              installs nothing; a first run that fails exits 3;
#   status     on and off, as root and not, the server-room warning;
#   detect     with a stand-in metadata service per cloud (SBT_CLOUD none, aws,
#              gcp, azure; SBT_IDENTITY, SBT_SCOPES): the environment, the
#              identity or its absence, the template and the doc section, exit
#              1 on a problem; every probe has the 1 s / 2 s timeouts and no
#              proxy; the IMDSv2 token never reaches an argv or the output; no
#              role credentials or Azure token are requested; an interactive
#              enable without --destination (on a pty from python3) shows the
#              template and takes the typed destination; enable warns when an
#              env_auth destination cannot work on this host, probes nothing for
#              other destinations, and a run never probes;
#   run, disable, the gateway role (one role per host: a second is refused),
#              Object Lock settings;
#   host files a directory with only setup-backup.sh, lib/common.sh,
#              lib/fallback.sh, lib/backup.sh and lib/tn-key-backup.sh (the
#              real library, no stand-ins) runs status and refuses cleanly;
#              without lib/backup.sh it exits 2 naming update-scripts.sh.
#
# The copy of setup-backup.sh runs beside a lib/common.sh that sources the real
# lib/common.sh and then replaces the update lock, the host baseline refresh
# and the root-write primitives with stand-ins that log to $T/calls (they write
# without chown, so the test needs no root). The copy of lib/backup.sh gets the
# fixture archives' sha256 appended in place of the real pins. Stand-ins on
# PATH: id (SBT_UID, default 0), uname -m (SBT_ARCH, default x86_64), curl
# (serves $T/dl and logs each URL; answers 169.254.169.254 as SBT_CLOUD and
# logs those requests to $T/md.log and their argv to $T/md.argv), systemctl (logs; start runs the installed
# runner like the unit would; is-active answers active), and the age and rclone
# inside the fixture archives (as in key_backup_test.sh).
#
#   bash tools/tests/setup_backup_test.sh
#
# Maintainer tooling (not updater-tracked, no sidecar). bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$TN_TEST_TMP"
R="$T/root"
export TN_ROOT_PREFIX="$R"
export SBT_DIR="$T"
SH="${BASH:-bash}"
REAL_UNAME="$(command -v uname)"
export REAL_UNAME
mkdir -p "$T/sb/lib" "$T/bin" "$T/dl" "$T/tmp" "$T/remote" "$T/fx" \
    "$R/etc/systemd/system" "$R/usr/local/libexec" "$R/usr/local/lib" "$R/var/lib"
: > "$T/calls"
: > "$T/curl.log"
: > "$T/md.log"
: > "$T/md.argv"
: > "$T/systemctl.log"
: > "$T/rclone.argv"
: > "$T/age.argv"
: > "$T/exec.log"

sha() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum < "$1" | cut -d' ' -f1
    else
        shasum -a 256 < "$1" | cut -d' ' -f1
    fi
}
lines() { wc -l < "$1" | tr -d ' '; }

# --- pins (the real file) -----------------------------------------------------

pins="$(grep -E '^BK_(AGE|RCLONE)_(VERSION|SHA256_AMD64|SHA256_ARM64)=' "$TN_TEST_REPO/lib/backup.sh")"
check "pins: age 1.4.0 and rclone 1.76.0, amd64 and arm64" "$(printf '%s\n' \
    'BK_AGE_VERSION="v1.4.0"' \
    'BK_AGE_SHA256_AMD64="63d2f666efd5456eff86c956449ecb322f2b6eb6c5a5af4714ebb318650867cd"' \
    'BK_AGE_SHA256_ARM64="2d6f8a8c3eb30f365103993601a71fce71e57eeccf6a4c43c42192f899eab436"' \
    'BK_RCLONE_VERSION="v1.76.0"' \
    'BK_RCLONE_SHA256_AMD64="b00f00b3266c3764413afe599d3ec316f6f43b3e0ea8a0bc1d186d2133e46df7"' \
    'BK_RCLONE_SHA256_ARM64="ee169016675e23a69d77240565133ff7dbc9b33d16fa8f7053d4af39f1eaeb78"')" "$pins"

# --- fixture archives ---------------------------------------------------------

mkdir -p "$T/fx/age"
cat > "$T/fx/age/age" <<'STUB'
#!/bin/sh
out=""; n=0; line=""
while [ $# -gt 0 ]; do
    case "$1" in
        --version) echo "$0" >> "$SBT_DIR/exec.log"; echo v1.4.0; exit 0 ;;
        -o) out="$2"; line="$line -o OUT"; shift 2; continue ;;
        -r)
            if [ -n "${SBT_AGE_REFUSE:-}" ] && [ "$2" = "$SBT_AGE_REFUSE" ]; then
                echo "age: error: malformed recipient \"$2\": invalid checksum" >&2
                exit 1
            fi
            n=$((n + 1)); line="$line -r $2"; shift 2; continue ;;
        *) line="$line $1" ;;
    esac
    shift
done
echo "age$line" >> "$SBT_DIR/age.argv"
cat > "$SBT_DIR/plain.tgz"
B=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
{
    echo "age-encryption.org/v1"
    i=0
    while [ $i -lt $n ]; do echo "-> X25519 $B"; echo "$B"; i=$((i + 1)); done
    echo "--- $B"
    cat "$SBT_DIR/plain.tgz"
} > "$out"
STUB
printf '#!/bin/sh\necho keygen\n' > "$T/fx/age/age-keygen"
chmod 0755 "$T/fx/age/age" "$T/fx/age/age-keygen"
(cd "$T/fx" && tar -czf "$T/dl/age-v1.4.0-linux-amd64.tar.gz" age)
cp "$T/dl/age-v1.4.0-linux-amd64.tar.gz" "$T/dl/age-v1.4.0-linux-arm64.tar.gz"

mk_rclone_zip() { # ARCH
    local d="$T/fx/rclone-v1.76.0-linux-$1"
    mkdir -p "$d"
    cat > "$d/rclone" <<'STUB'
#!/bin/sh
case "$1" in version|--version) echo "$0" >> "$SBT_DIR/exec.log"; echo "rclone v1.76.0"; exit 0 ;; esac
{ printf '%s|' "$@"; echo; } | sed "s#$SBT_DIR/tmp/[^/|]*/#SCRATCH/#g" >> "$SBT_DIR/rclone.argv"
if [ -n "${SBT_RCLONE_FAIL:-}" ]; then echo "rclone: stand-in failure" >&2; exit 1; fi
if [ "$1" = copyto ]; then cp "$2" "$SBT_DIR/remote/${3##*/}"; fi
exit 0
STUB
    chmod 0755 "$d/rclone"
    rm -f "$T/dl/rclone-v1.76.0-linux-$1.zip"
    if command -v zip >/dev/null 2>&1; then
        (cd "$T/fx" && zip -q -r "$T/dl/rclone-v1.76.0-linux-$1.zip" "rclone-v1.76.0-linux-$1")
    else
        (cd "$T/fx" && python3 -I -c 'import sys, zipfile
z = zipfile.ZipFile(sys.argv[1], "w")
z.write(sys.argv[2] + "/rclone")
z.close()' "$T/dl/rclone-v1.76.0-linux-$1.zip" "rclone-v1.76.0-linux-$1")
    fi
}
HAVE_ZIP=1
if command -v zip >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1; then
    mk_rclone_zip amd64
    mk_rclone_zip arm64
else
    HAVE_ZIP=0
fi
HAVE_UNZIP=0
if command -v unzip >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1; then
    HAVE_UNZIP=1
fi

# --- the copy under test ------------------------------------------------------

cp "$TN_TEST_REPO/setup-backup.sh" "$T/sb/setup-backup.sh"
cp "$TN_TEST_REPO/lib/backup.sh" "$TN_TEST_REPO/lib/tn-key-backup.sh" "$T/sb/lib/"
if [[ $HAVE_ZIP == 1 ]]; then
    {
        printf 'BK_AGE_SHA256_AMD64=%s\n' "$(sha "$T/dl/age-v1.4.0-linux-amd64.tar.gz")"
        printf 'BK_AGE_SHA256_ARM64=%s\n' "$(sha "$T/dl/age-v1.4.0-linux-arm64.tar.gz")"
        printf 'BK_RCLONE_SHA256_AMD64=%s\n' "$(sha "$T/dl/rclone-v1.76.0-linux-amd64.zip")"
        printf 'BK_RCLONE_SHA256_ARM64=%s\n' "$(sha "$T/dl/rclone-v1.76.0-linux-arm64.zip")"
    } >> "$T/sb/lib/backup.sh"
fi
printf 'source %q\n' "$TN_TEST_REPO/lib/common.sh" > "$T/sb/lib/common.sh"
cat >> "$T/sb/lib/common.sh" <<'STUB'
_sbt_log() { printf '%s\n' "$*" >> "$SBT_DIR/calls"; }
tn_acquire_update_lock() { _sbt_log lock; TN_UPDATE_LOCK_KIND=test; return "${SBT_LOCK_RC:-0}"; }
tn_release_update_lock() { if [[ -n "${TN_UPDATE_LOCK_KIND:-}" ]]; then _sbt_log release; fi; TN_UPDATE_LOCK_KIND=""; return 0; }
tn_host_baseline_refresh() { _sbt_log baseline; return 0; }
tn_write_root_file() {
    local tmp
    _sbt_log "write ${1#"$TN_ROOT_PREFIX"} $2"
    [[ -d "${1%/*}" ]] || return 1
    tmp="$(mktemp "${1%/*}/.tn.XXXXXX")" || return 2
    cat > "$tmp" && chmod "$2" "$tmp" && mv -f "$tmp" "$1"
}
tn_install_root_binary() {
    _sbt_log "install ${2#"$TN_ROOT_PREFIX"}"
    [[ -f "$1" && ! -L "$1" && -d "${2%/*}" ]] || return 1
    cp "$1" "$2.new" && chmod 0755 "$2.new" && mv -f "$2.new" "$2"
}
_tn_root_layout_dir() {
    _sbt_log "dir ${1#"$TN_ROOT_PREFIX"} $3"
    mkdir -p "$1" && chmod "$3" "$1"
}
STUB

# --- stand-ins on PATH ----------------------------------------------------------

# shellcheck disable=SC2016  # the stand-in expands it
printf '#!/bin/sh\necho "${SBT_UID:-0}"\n' > "$T/bin/id"
cat > "$T/bin/uname" <<'STUB'
#!/bin/sh
if [ "${1:-}" = -m ]; then echo "${SBT_ARCH:-x86_64}"; exit 0; fi
exec "$REAL_UNAME" "$@"
STUB
cat > "$T/bin/curl" <<'STUB'
#!/bin/sh
out=""; url=""; method=GET; hdrs=""
case "$*" in
    *http://169.254.169.254/*)
        # A metadata probe: log the argv (one line), then answer as SBT_CLOUD.
        echo "$*" >> "$SBT_DIR/md.argv"
        while [ $# -gt 0 ]; do
            case "$1" in
                -X) method="$2"; shift 2; continue ;;
                -H) hdrs="$hdrs|$2"; shift 2; continue ;;
                -K) hdrs="$hdrs|$(sed -n 's/^header = "\(.*\)"$/\1/p' "$2")"; shift 2; continue ;;
                http://*) url="$1" ;;
            esac
            shift
        done
        echo "$method $url" >> "$SBT_DIR/md.log"
        md=http://169.254.169.254
        case "${SBT_CLOUD:-none}" in
            aws)
                case "$method $url" in
                    "PUT $md/latest/api/token")
                        case "$hdrs" in *"|X-aws-ec2-metadata-token-ttl-seconds: "[0-9]*) printf 'FAKE-IMDS-TOKEN==' ; exit 0 ;; esac
                        exit 22 ;;
                    "GET $md/latest/meta-data/iam/security-credentials/")
                        case "$hdrs" in *"|X-aws-ec2-metadata-token: FAKE-IMDS-TOKEN=="*) ;; *) exit 22 ;; esac
                        [ -n "${SBT_IDENTITY:-}" ] || exit 22
                        printf '%s\n' "$SBT_IDENTITY"; exit 0 ;;
                esac
                exit 22 ;;
            gcp)
                case "$hdrs" in *"|Metadata-Flavor: Google"*) ;; *) exit 22 ;; esac
                case "$url" in
                    $md/computeMetadata/v1/instance/id) echo 1234567890; exit 0 ;;
                    $md/computeMetadata/v1/instance/service-accounts/default/email)
                        [ -n "${SBT_IDENTITY:-}" ] || exit 22
                        echo "$SBT_IDENTITY"; exit 0 ;;
                    $md/computeMetadata/v1/instance/service-accounts/default/scopes)
                        [ -n "${SBT_IDENTITY:-}" ] || exit 22
                        printf '%s\n' ${SBT_SCOPES:-https://www.googleapis.com/auth/cloud-platform}; exit 0 ;;
                esac
                exit 22 ;;
            azure)
                case "$hdrs" in *"|Metadata: true"*) ;; *) exit 22 ;; esac
                case "$url" in
                    "$md/metadata/instance/compute/azEnvironment?api-version="*"&format=text") echo AzurePublicCloud; exit 0 ;;
                esac
                exit 22 ;;
        esac
        exit 7 ;;
esac
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2; continue ;;
        https://*) url="$1" ;;
    esac
    shift
done
echo "$url" >> "$SBT_DIR/curl.log"
echo "$out" >> "$SBT_DIR/exec.log"
[ -n "${SBT_CURL_FAIL:-}" ] && exit 22
# The installer is stopped (systemctl stop, Ctrl-C) during the download.
if [ -n "${SBT_CURL_TERM:-}" ]; then kill -TERM "$PPID"; exit 22; fi
[ -f "$SBT_DIR/dl/${url##*/}" ] || exit 22
cp "$SBT_DIR/dl/${url##*/}" "$out"
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/bin/sh
echo "$*" >> "$SBT_DIR/systemctl.log"
case "$1" in
    is-active) echo "${SBT_ACTIVE:-active}"; exit 0 ;;
    is-enabled) echo enabled; exit 0 ;;
    start)
        if [ "$2" = telcoin-key-backup.service ]; then
            st="$TN_ROOT_PREFIX/var/lib/telcoin-key-backup"
            mkdir -p "$st"
            STATE_DIRECTORY="$st" TMPDIR="$SBT_DIR/tmp" bash "$TN_ROOT_PREFIX/usr/local/libexec/telcoin/tn-key-backup" run
            exit $?
        fi
        ;;
esac
exit 0
STUB
chmod 0755 "$T/bin/id" "$T/bin/uname" "$T/bin/curl" "$T/bin/systemctl"
export PATH="$T/bin:$PATH"

# --- fixtures -------------------------------------------------------------------

Q57=""
while [ ${#Q57} -lt 57 ]; do Q57="${Q57}q"; done
K1="age1${Q57}p"
K2="age1${Q57}z"
K3="age1${Q57}r"
printf '%s\n' "# key holders (fake keys)" "$K1" "$K2" "" "$K3" > "$T/rcp-main"
printf '%s\n' "$K1" > "$T/rcp1"
mkdir -p "$T/data/node-keys"
printf 'wrapped\n' > "$T/data/node-keys/bls.kw"
printf 'primary\n' > "$T/data/node-keys/primary.key"
printf 'name: example-validator-1\n' > "$T/data/node-info.yaml"

DEST=":s3,env_auth,provider=AWS,region=example-region-1:example-bucket/example-validator-1"
# sb ARGS -- run the copy; stdout in $T/out, stderr in $T/err; stdin is not a terminal.
sb() { "$SH" "$T/sb/setup-backup.sh" "$@" > "$T/out" 2> "$T/err" < /dev/null; }
enable() {
    sb enable --role validator --node-name example-validator-1 --data-dir "$T/data" --destination "$DEST" \
        --recipients-file "$T/rcp-main" "$@"
}
says() { # NAME PATTERN -- stdout or stderr has PATTERN
    if grep -q -- "$2" "$T/out" "$T/err"; then
        check_rc "$1" 0 0
    else
        check "$1" "$2" "$(cat "$T/out" "$T/err")"
    fi
}
changes() { grep -c -E '^(write|install|dir) ' "$T/calls" | tr -d ' '; }

# --- help -----------------------------------------------------------------------

sb --help
check_rc "help: exits 0" 0 "$?"
says "help: shows the enable usage" "setup-backup.sh enable --role"

# --- refusals (rc 1, nothing written, nothing downloaded) ---------------------------

# refused NAME PATTERN ARGS... -- setup-backup.sh ARGS exits 1, writes and
# downloads nothing, and says PATTERN.
refused() {
    local nm="$1" pat="$2" w c rc
    shift 2
    w="$(changes)"
    c="$(lines "$T/curl.log")"
    sb "$@"
    rc=$?
    check_rc "refuse: ${nm}: exits 1" 1 "$rc"
    check "refuse: ${nm}: writes nothing" "$w" "$(changes)"
    check "refuse: ${nm}: downloads nothing" "$c" "$(lines "$T/curl.log")"
    says "refuse: ${nm}: says why" "$pat"
}
E=(enable --role validator --node-name example-validator-1 --data-dir "$T/data" --destination "$DEST")
refused "no --yes without a terminal" "--yes" "${E[@]}" --recipients-file "$T/rcp-main"
refused "no recipients file" "recipients" "${E[@]}" --recipients-file "$T/nope" --yes
refused "one recipient, minimum 2" "minimum" "${E[@]}" --recipients-file "$T/rcp1" --yes
refused "a raised minimum" "minimum" "${E[@]}" --recipients-file "$T/rcp-main" --min-recipients 4 --yes
refused "a bad role" "role" enable --role signer --node-name example-validator-1 --data-dir "$T/data" --destination "$DEST" --recipients-file "$T/rcp-main" --yes
refused "no destination" "destination" enable --role validator --node-name example-validator-1 --data-dir "$T/data" --recipients-file "$T/rcp-main" --yes
refused "a credential in the destination" "rclone.conf" enable --role validator --node-name example-validator-1 --data-dir "$T/data" \
    --destination ":s3,access_key_id=FAKEKEYID,secret_access_key=fake-not-a-secret:bucket/example-validator-1" --recipients-file "$T/rcp-main" --yes
refused "a lock mode without days" "S3_OBJECT_LOCK_RETAIN_DAYS" "${E[@]}" --recipients-file "$T/rcp-main" --s3-object-lock-mode GOVERNANCE --yes
refused "an unknown option" "unknown" "${E[@]}" --recipients-file "$T/rcp-main" --bogus --yes
refused "no action" "usage" --yes
SBT_UID=1000 refused "not root" "root" "${E[@]}" --recipients-file "$T/rcp-main" --yes
SBT_ARCH=riscv64 refused "an unsupported CPU" "riscv64" "${E[@]}" --recipients-file "$T/rcp-main" --yes
printf 'cleartext\n' > "$T/data/node-keys/bls.key"
refused "a cleartext bls.key" "bls.key" "${E[@]}" --recipients-file "$T/rcp-main" --yes
rm -f "$T/data/node-keys/bls.key"
refused "a gateway that is not set up" "gateway.meta" enable --role gateway --node-name example-gateway-1 --destination "$DEST" --recipients-file "$T/rcp-main" --yes
# A directory of the node scripts (bk_dest_tree: the backup's state and lib
# dirs, the data dirs and every directory remove-node.sh removes or removes
# files from) is refused as written and as resolved: through a symlink, a
# symlink to / included, with // or a trailing slash, and when the destination
# does not exist yet. The tree under the prefix is the same before and after. A
# symlink to /tmp, /home or / is refused too.
snap() { (cd "$R" && find . -print | LC_ALL=C sort && find . -type f -print | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done); }
mkdir -p "$R/var/lib/telcoin-key-backup" "$R/usr/local/lib/telcoin/backup" "$R/mnt/links" "$R/tmp" "$R/home"
ln -s "$R/var/lib/telcoin-key-backup" "$R/mnt/links/kb"
ln -s "$R/usr/local/lib/telcoin" "$R/mnt/links/lib"
ln -s "$R/tmp" "$R/mnt/links/tmp"
ln -s "$R/home" "$R/mnt/links/home"
ln -s "$R" "$R/mnt/links/root"
ln -s "$R/nowhere" "$R/mnt/links/dangling"
printf 'file\n' > "$R/mnt/links/file"
OWNED_WHY="which belongs to the node scripts: remove-node.sh or setup-backup.sh disable removes it or files in it"
OWNED="${OWNED_WHY}; use a directory such as /mnt/backups/example-validator-1"
KBT="would put the archives in /var/lib/telcoin-key-backup, ${OWNED}"
for c in "/var/lib/telcoin-key-backup/archives|DESTINATION /var/lib/telcoin-key-backup/archives ${KBT}" \
    "/var/lib/telcoin-key-backup/|DESTINATION /var/lib/telcoin-key-backup ${KBT}" \
    "//var//lib/telcoin-key-backup//archives|DESTINATION /var/lib/telcoin-key-backup/archives ${KBT}" \
    ":local:/var/lib/telcoin-key-backup/archives/|DESTINATION /var/lib/telcoin-key-backup/archives ${KBT}" \
    "/mnt/links/kb/archives|DESTINATION /mnt/links/kb/archives resolves to /var/lib/telcoin-key-backup/archives and ${KBT}" \
    "/mnt/links/kb/new/archives|DESTINATION /mnt/links/kb/new/archives resolves to /var/lib/telcoin-key-backup/new/archives and ${KBT}" \
    "/usr/local/lib/telcoin/backup/archives|would put the archives in /usr/local/lib/telcoin/backup, which" \
    "/mnt/links/lib/backup/new/archives|resolves to /usr/local/lib/telcoin/backup/new/archives and would put the archives in /usr/local/lib/telcoin/backup, which" \
    "/etc/telcoin|would put the archives in /etc/telcoin, which" \
    "/etc/telcoin/backup/archives|would put the archives in /etc/telcoin, which" \
    "/usr/local/libexec/telcoin/archives|would put the archives in /usr/local/libexec/telcoin, which" \
    "/mnt/links/tmp/backups|DESTINATION /mnt/links/tmp/backups resolves to /tmp/backups, under /tmp or /var/tmp, which the backup service sees as its own empty directory, removed after each run (PrivateTmp=yes); use a directory such as /mnt/backups/example-validator-1" \
    "/mnt/links/home/keys|resolves to /home/keys, under /home, /root or /run/user, which the backup service cannot see (ProtectHome=yes)" \
    "/mnt/links/root|DESTINATION /mnt/links/root resolves to /, which would let the backup service write to the whole file system" \
    "/mnt/links/dangling/backups|DESTINATION /mnt/links/dangling/backups cannot be resolved: a part of it is a file or a broken symlink" \
    "/mnt/links/file/backups|DESTINATION /mnt/links/file/backups cannot be resolved"; do
    before="$(snap)"
    refused "owned tree: ${c%%|*}" "${c#*|}" enable --role validator --node-name example-validator-1 --data-dir "$T/data" \
        --destination "${c%%|*}" --recipients-file "$T/rcp-main" --yes
    check "refuse: owned tree: ${c%%|*}: the tree is the same" "$before" "$(snap)"
done
# Every other directory of the node scripts, one case each; the default data
# dir stays on the list while --data-dir names another one.
for t in /var/lib/telcoin /opt/telcoin /opt/telcoin-source /var/log/telcoin /var/backups/telcoin \
    /var/lib/telcoin-staging /var/lib/tn-build /var/lib/telcoin-p2p-allow /var/lib/telcoin-p2p-committee \
    /var/lib/private/telcoin-heartbeat /var/lib/telcoin-heartbeat /var/lib/telcoin-alloy /etc/wgvpn \
    /opt/telcoin-ui /opt/telcoin-ui-venv /opt/telcoin-ui-update /etc/telcoin-ui /var/lib/telcoin-ui; do
    refused "owned tree: ${t}/keys" "DESTINATION ${t}/keys would put the archives in ${t}, ${OWNED}" enable --role validator \
        --node-name example-validator-1 --data-dir "$T/data" --destination "${t}/keys" --recipients-file "$T/rcp-main" --yes
done
# A symlink to the real / followed by the prefix's own absolute path reaches
# the tree as a symlink to / does on a host: bash's pwd -P prints a leading //
# after it, which the check squeezes.
ln -s / "$R/mnt/links/realroot"
for t in /var/lib/telcoin-key-backup /etc/telcoin /var/backups/telcoin; do
    before="$(snap)"
    refused "owned tree: a symlink to the real / and ${t}" \
        "DESTINATION /mnt/links/realroot${R}${t}/archives resolves to ${t}/archives and would put the archives in ${t}, ${OWNED}" \
        enable --role validator --node-name example-validator-1 --data-dir "$T/data" \
        --destination "/mnt/links/realroot${R}${t}/archives" --recipients-file "$T/rcp-main" --yes
    check "refuse: owned tree: a symlink to the real / and ${t}: the tree is the same" "$before" "$(snap)"
done
# A tree that cannot be resolved is named, and the destination is refused.
ln -s "$R/nowhere" "$R/etc/wgvpn"
refused "owned tree: a tree that cannot be resolved" \
    "DESTINATION /mnt/backups/example-validator-1 cannot be checked against /etc/wgvpn, which belongs to the node scripts, because /etc/wgvpn cannot be resolved" \
    enable --role validator --node-name example-validator-1 --data-dir "$T/data" \
    --destination /mnt/backups/example-validator-1 --recipients-file "$T/rcp-main" --yes
refused "owned tree: a tree that cannot be resolved, the destination in another" "${KBT}" \
    enable --role validator --node-name example-validator-1 --data-dir "$T/data" \
    --destination /var/lib/telcoin-key-backup/archives --recipients-file "$T/rcp-main" --yes
rm -f "$R/etc/wgvpn"
# The real /tmp through a symlink (where /tmp is not itself one: on macOS it
# resolves to /private/tmp).
if [[ "$(cd -P /tmp 2>/dev/null && pwd -P)" == /tmp ]]; then
    ln -s /tmp "$R/mnt/links/realtmp"
    refused "owned tree: a symlink to the real /tmp" "resolves to /tmp/backups, under /tmp or /var/tmp" enable --role validator \
        --node-name example-validator-1 --data-dir "$T/data" --destination /mnt/links/realtmp/backups --recipients-file "$T/rcp-main" --yes
    refused "owned tree: a symlink to the real / and /tmp" "DESTINATION /mnt/links/realroot/tmp/backups resolves to /tmp/backups, under /tmp or /var/tmp" \
        enable --role validator --node-name example-validator-1 --data-dir "$T/data" \
        --destination /mnt/links/realroot/tmp/backups --recipients-file "$T/rcp-main" --yes
else
    skip "owned tree: a symlink to the real /tmp" "/tmp is a symlink here"
fi
rm -f "$R/mnt/links/realroot"
# The node's data dir, given with --data-dir (with the gateway role, whose
# files are under the prefix; the data dir is a tree for every role).
mkdir -p "$R/etc/telcoin/gateway"
printf 'MODE=caddy\n' > "$R/etc/telcoin/gateway/gateway.meta"
before="$(snap)"
refused "owned tree: the data dir" \
    "DESTINATION /srv/telcoin-data/archives would put the archives in /srv/telcoin-data, ${OWNED_WHY}; use a directory such as /mnt/backups/example-gateway-1" \
    enable --role gateway --node-name example-gateway-1 --data-dir /srv/telcoin-data --destination /srv/telcoin-data/archives \
    --recipients-file "$T/rcp-main" --yes
check "refuse: owned tree: the data dir: the tree is the same" "$before" "$(snap)"
rm -f "$R/etc/telcoin/gateway/gateway.meta"
rmdir "$R/etc/telcoin/gateway"
check "refuse: no lock was taken" "" "$(grep -E '^lock' "$T/calls")"

# --- disable on files laid by hand (needs no zip or unzip) ------------------------------------
# In /usr/local/lib/telcoin/backup and /var/lib/telcoin-key-backup disable removes
# only the files the scripts put there, by name and never through a symlink, and
# then each directory when nothing else is in it. Archives in either directory
# stay byte for byte, whatever backup.env says, also when it is gone, and across
# two runs.
cp "$T/calls" "$T/calls.keep"
cp "$T/systemctl.log" "$T/systemctl.keep" 2>/dev/null || : > "$T/systemctl.keep"
KL="$R/usr/local/lib/telcoin/backup"
KS="$R/var/lib/telcoin-key-backup"
KE="$R/etc/telcoin/backup"
KE_HAD=0
[[ ! -d "$KE" ]] || KE_HAD=1
ARCH1="example-validator-1-validator-20261201T000000Z-0.tar.gz.age"
CLOSE_TAIL="Uploaded archives are not touched."
CLOSE_GONE="Removed the units, the runner, age, rclone, the config and the state."
CLOSE_AGAIN="The units, the runner, age, rclone, the config and the state were removed already."
# lay ENV -- the files an enable and a run leave, with backup.env as ENV says:
# dest:<DESTINATION>, missing or empty.
lay() {
    local u
    mkdir -p "$R/etc/systemd/system" "$R/usr/local/libexec/telcoin" "$KE" "$KL/bin" "$KS"
    for u in service path timer; do printf '[Unit]\n' > "$R/etc/systemd/system/telcoin-key-backup.$u"; done
    printf 'runner\n' > "$R/usr/local/libexec/telcoin/tn-key-backup"
    printf '%s\n' "$K1" > "$KE/recipients"
    case "$1" in
        dest:*) printf 'ROLE=validator\nNODE_NAME=example-validator-1\nDESTINATION=%s\nMIN_RECIPIENTS=1\n' "${1#dest:}" > "$KE/backup.env" ;;
        empty) : > "$KE/backup.env" ;;
        missing) rm -f "$KE/backup.env" ;;
    esac
    printf 'age v1.4.0\n' > "$KL/pins"
    printf 'age\n' > "$KL/bin/age"
    printf 'rclone\n' > "$KL/bin/rclone"
    printf 'result=uploaded\n' > "$KS/status"
    printf 'hash\n' > "$KS/uploaded"
}
# ents DIR -- every path under DIR, sorted.
ents() { (cd "$1" 2>/dev/null && find . -print | grep -v '^\.$' | LC_ALL=C sort); }
# present PATH... -- the first of PATH that is there (as a file, dir or symlink), or nothing.
present() {
    local p
    for p in "$@"; do
        if [[ -e "$p" || -L "$p" ]]; then
            printf '%s\n' "${p#"$R"}"
            return 0
        fi
    done
}
BK_THE_REST=("$R/etc/systemd/system/telcoin-key-backup.service" "$R/etc/systemd/system/telcoin-key-backup.path"
    "$R/etc/systemd/system/telcoin-key-backup.timer" "$R/usr/local/libexec/telcoin/tn-key-backup" "$KE/backup.env" "$KE/recipients")

# A normal disable removes both directories completely, the leftovers of an
# interrupted enable or run included; a symlink named like a file of ours goes
# as a symlink and its target stays.
lay "dest:${DEST}"
mkdir -p "$KL/deps.Ab3dE9xZ"
for f in age-v1.4.0-linux-amd64.tar.gz rclone-v1.76.0-linux-amd64.zip age rclone; do printf 'dl\n' > "$KL/deps.Ab3dE9xZ/$f"; done
printf 'tmp\n' > "$KL/.tn.aB12xY"
printf 'tmp\n' > "$KL/bin/age.new.4242"
printf 'tmp\n' > "$KS/status.tmp"
printf 'tmp\n' > "$KS/uploaded.tmp"
printf 'operator file\n' > "$T/pins-target"
mkdir -p "$T/up-target"
printf 'operator dir\n' > "$T/up-target/keep"
rm -f "$KL/pins" "$KS/uploaded"
ln -s "$T/pins-target" "$KL/pins"
ln -s "$T/up-target" "$KS/uploaded"
sb disable --yes
check_rc "disable by hand: exits 0" 0 "$?"
check "disable by hand: the lib dir is removed" "" "$(present "$KL")"
check "disable by hand: the state dir is removed" "" "$(present "$KS")"
check "disable by hand: the units, the runner and the config are removed" "" "$(present "${BK_THE_REST[@]}")"
check "disable by hand: a symlink's target file stays" "operator file" "$(cat "$T/pins-target" 2>/dev/null)"
check "disable by hand: a symlink's target dir stays" "operator dir" "$(cat "$T/up-target/keep" 2>/dev/null)"
says "disable by hand: says what went" "${CLOSE_GONE} ${CLOSE_TAIL}"
check "disable by hand: no warning" 0 "$(grep -c 'WARN' "$T/out")"
sb disable --yes
check_rc "disable by hand, again: exits 0" 0 "$?"
says "disable by hand, again: says nothing was left" "${CLOSE_AGAIN} ${CLOSE_TAIL}"
check "disable by hand, again: no warning" 0 "$(grep -c 'WARN' "$T/out")"

# dis_hand NAME ENV ARCHIVE_DIR KEPT OTHER WARNING [RUNS] -- lay the files with
# backup.env as ENV says, put two archives in ARCHIVE_DIR (under KEPT) and run
# disable RUNS times (default 1). Each run exits 0 and keeps the archives byte
# for byte; KEPT stays with nothing of ours in it, OTHER and the rest go. The
# first run warns WARNING and says what went; a second one warns about the
# files and says that nothing was left.
dis_hand() {
    local nm="$1" adir="$R$3" keep="$4" other="$5" warn="$6" runs="${7:-1}" sums i=0 w
    lay "$2"
    mkdir -p "$adir"
    printf 'ciphertext\n' > "$adir/$ARCH1"
    printf 'sum\n' > "$adir/$ARCH1.sha256"
    sums="$(cd "$adir" && cksum ./*)"
    w="$warn"
    while [[ $i -lt $runs ]]; do
        i=$((i + 1))
        sb disable --yes
        check_rc "disable by hand, ${nm}, run ${i}: exits 0" 0 "$?"
        check "disable by hand, ${nm}, run ${i}: the archives are byte-identical" "$sums" "$(cd "$adir" 2>/dev/null && cksum ./*)"
        says "disable by hand, ${nm}, run ${i}: warns" "$w"
        check "disable by hand, ${nm}, run ${i}: one warning" 1 "$(grep -c 'WARN' "$T/out")"
        if [[ $i -eq 1 ]]; then
            says "disable by hand, ${nm}, run 1: says what went" "${CLOSE_GONE} ${keep} stays. ${CLOSE_TAIL}"
        else
            says "disable by hand, ${nm}, run ${i}: says nothing was left" "${CLOSE_AGAIN} ${keep} stays. ${CLOSE_TAIL}"
        fi
        w="${keep} stays: it holds files setup-backup.sh did not install there (archives). Move them out of it, then remove ${keep} yourself."
    done
    check "disable by hand, ${nm}: ${keep} holds the archives and nothing of ours" \
        "$(printf '%s\n' ./archives "./archives/$ARCH1" "./archives/$ARCH1.sha256")" "$(ents "$R$keep")"
    check "disable by hand, ${nm}: ${other} is removed" "" "$(present "$R$other")"
    check "disable by hand, ${nm}: the units, the runner and the config are removed" "" "$(present "${BK_THE_REST[@]}")"
    rm -f "$adir/$ARCH1" "$adir/$ARCH1.sha256"
    rmdir "$adir" "$R$keep"
}
WS="/var/lib/telcoin-key-backup stays: it holds the backup destination /var/lib/telcoin-key-backup/archives, and removing it would delete the archives there. Move the archives out of it, then remove /var/lib/telcoin-key-backup yourself."
WL="/usr/local/lib/telcoin/backup stays: it holds the backup destination /usr/local/lib/telcoin/backup/archives, and removing it would delete the archives there. Move the archives out of it, then remove /usr/local/lib/telcoin/backup yourself."
FS="/var/lib/telcoin-key-backup stays: it holds files setup-backup.sh did not install there (archives). Move them out of it, then remove /var/lib/telcoin-key-backup yourself."
FL="/usr/local/lib/telcoin/backup stays: it holds files setup-backup.sh did not install there (archives). Move them out of it, then remove /usr/local/lib/telcoin/backup yourself."
KSR=/var/lib/telcoin-key-backup
KLR=/usr/local/lib/telcoin/backup
dis_hand "backup.env names the state dir" dest:$KSR/archives $KSR/archives $KSR $KLR "$WS"
dis_hand "backup.env names the lib dir" dest:$KLR/archives $KLR/archives $KLR $KSR "$WL"
dis_hand "backup.env names the state dir through a symlink" dest:/mnt/links/kb/archives $KSR/archives $KSR $KLR \
    "${KSR} stays: it holds the backup destination /mnt/links/kb/archives, and removing it would delete the archives there."
dis_hand "backup.env missing, archives in the state dir" missing $KSR/archives $KSR $KLR "$FS"
dis_hand "backup.env missing, archives in the lib dir" missing $KLR/archives $KLR $KSR "$FL"
dis_hand "backup.env empty" empty $KSR/archives $KSR $KLR "$FS"
dis_hand "a remote destination" "dest:${DEST}" $KLR/archives $KLR $KSR "$FL"
dis_hand "a destination that cannot be resolved" dest:/mnt/links/dangling/backups $KSR/archives $KSR $KLR "$FS"
dis_hand "two runs, backup.env names the state dir" dest:$KSR/archives $KSR/archives $KSR $KLR "$WS" 2
dis_hand "two runs, backup.env names the lib dir" dest:$KLR/archives $KLR/archives $KLR $KSR "$WL" 2

# backup.env names a destination in the state dir that is not there, and a file
# of the operator's keeps the state dir: the warning names the file, not the
# destination.
lay "dest:${KSR}/archives"
printf 'operator\n' > "$KS/notes.txt"
sb disable --yes
check_rc "disable by hand, a destination that is not there: exits 0" 0 "$?"
says "disable by hand, a destination that is not there: names the file" \
    "${KSR} stays: it holds files setup-backup.sh did not install there (notes.txt). Move them out of it, then remove ${KSR} yourself."
check "disable by hand, a destination that is not there: does not name it" 0 "$(grep -c 'backup destination' "$T/out" "$T/err" | awk -F: '{ n += $NF } END { print n }')"
check "disable by hand, a destination that is not there: the file stays" "./notes.txt" "$(ents "$KS")"
rm -f "$KS/notes.txt"
rmdir "$KS"

# A directory that only looks like a download dir, a symlink with a download
# dir's name and a bin dir with a file of the operator's stay whole; up to three
# of what stays are named.
lay "dest:${DEST}"
mkdir -p "$KL/deps.archives" "$T/deps-target"
printf 'ciphertext\n' > "$KL/deps.archives/$ARCH1"
printf 'looks like ours\n' > "$KL/deps.archives/age"
ln -s "$T/deps-target" "$KL/deps.zyxwvuts"
printf 'operator\n' > "$KL/bin/notes"
for f in f1 f2 f3 f4 f5; do printf 'x\n' > "$KS/$f"; done
sb disable --yes
check_rc "disable by hand, look-alikes: exits 0" 0 "$?"
check "disable by hand, look-alikes: only the operator's files are left" "$(printf '%s\n' ./bin ./bin/notes ./deps.archives \
    ./deps.archives/age "./deps.archives/$ARCH1" ./deps.zyxwvuts)" "$(ents "$KL")"
check "disable by hand, look-alikes: their contents are unchanged" "ciphertext looks like ours operator" \
    "$(cat "$KL/deps.archives/$ARCH1" "$KL/deps.archives/age" "$KL/bin/notes" | tr '\n' ' ' | sed 's/ $//')"
says "disable by hand, look-alikes: names them" \
    "${KLR} stays: it holds files setup-backup.sh did not install there (bin/notes, deps.archives, deps.zyxwvuts). Move them out of it, then remove ${KLR} yourself."
says "disable by hand, look-alikes: names three and counts the rest" \
    "${KSR} stays: it holds files setup-backup.sh did not install there (f1, f2, f3 and 2 more)."
check "disable by hand, look-alikes: the state dir holds only the operator's files" "$(printf './f%s\n' 1 2 3 4 5)" "$(ents "$KS")"
says "disable by hand, look-alikes: says both stay" "${CLOSE_GONE} ${KLR} and ${KSR} stay. ${CLOSE_TAIL}"
rm -f "$KL/deps.archives/$ARCH1" "$KL/deps.archives/age" "$KL/deps.zyxwvuts" "$KL/bin/notes" "$KS"/f[12345]
rmdir "$KL/deps.archives" "$KL/bin" "$KL" "$KS" "$T/deps-target"

# A file of ours that cannot be removed: exit 2 with its path, and a second
# disable, once it can, finishes the job. Root removes it anyway, so the case
# runs only where a read-only directory stops this user.
lay "dest:${DEST}"
chmod 0555 "$KL/bin"
if ( : > "$KL/bin/.probe" ) 2>/dev/null; then
    rm -f "$KL/bin/.probe"
    chmod 0755 "$KL/bin"
    skip "disable by hand: a file that cannot be removed" "a read-only directory does not stop this user (root)"
    sb disable --yes
else
    sb disable --yes
    check_rc "disable by hand, cannot remove: exits 2" 2 "$?"
    says "disable by hand, cannot remove: names the file" "could not remove: /usr/local/lib/telcoin/backup/bin/age"
    chmod 0755 "$KL/bin"
    sb disable --yes
    check_rc "disable by hand, cannot remove, then again: exits 0" 0 "$?"
    check "disable by hand, cannot remove, then again: the lib dir is removed" "" "$(present "$KL")"
fi
# As the refusals left it: both directories there and empty, the config dir as it was.
mkdir -p "$KL" "$KS"
[[ $KE_HAD -eq 0 ]] || mkdir -p "$KE"
cat "$T/calls.keep" > "$T/calls"
cat "$T/systemctl.keep" > "$T/systemctl.log"

# --- detect (link-local metadata only, guidance only) ---------------------------------

# detect_in CLOUD [IDENTITY] -- run detect as a host on CLOUD (none, aws, gcp,
# azure) whose identity is IDENTITY (none when empty); fresh probe logs.
detect_in() {
    : > "$T/md.log"
    : > "$T/md.argv"
    SBT_CLOUD="$1" SBT_IDENTITY="${2:-}" SBT_UID=1000 sb detect
}
detect_in none
check_rc "detect: none: exits 0" 0 "$?"
says "detect: none: names the environment" "Environment:  none"
says "detect: none: suggests a remote in rclone.conf" "/etc/telcoin/backup/rclone.conf"
says "detect: none: points at the server-room section" 'docs/key-backup.md, "Server room or another cloud"'
check "detect: none: probes AWS, GCP and Azure, nothing else" "$(printf '%s\n' \
    "PUT http://169.254.169.254/latest/api/token" \
    "GET http://169.254.169.254/computeMetadata/v1/instance/id" \
    "GET http://169.254.169.254/metadata/instance/compute/azEnvironment?api-version=2021-02-01&format=text")" "$(cat "$T/md.log")"
bad=""
while IFS= read -r l; do
    case "$l" in
        *"--connect-timeout 1 "*"--max-time 2 "*) ;;
        *) bad="$bad [$l]" ;;
    esac
    case "$l" in *"--noproxy *"*) ;; *) bad="$bad [no --noproxy: $l]" ;; esac
done < "$T/md.argv"
check "detect: every probe has a 1 s connect and 2 s total timeout and skips proxies" "" "$bad"

detect_in aws example-backup-role
check_rc "detect: aws with a role: exits 0" 0 "$?"
says "detect: aws: names the environment" "Environment:  aws"
says "detect: aws: names the role" "instance role example-backup-role"
says "detect: aws: the S3 template" ":s3,env_auth,provider=AWS,region=<region>:<bucket>/<node-name>"
says "detect: aws: points at the AWS section" 'docs/key-backup.md, "AWS"'
check "detect: aws: asks for a token, then lists the role name only" "$(printf '%s\n' \
    "PUT http://169.254.169.254/latest/api/token" \
    "GET http://169.254.169.254/latest/meta-data/iam/security-credentials/")" "$(cat "$T/md.log")"
check_lacks "detect: aws: the token never reaches an argv" "FAKE-IMDS-TOKEN" "$(cat "$T/md.argv")"
check_lacks "detect: aws: the token is never printed" "FAKE-IMDS-TOKEN" "$(cat "$T/out" "$T/err")"
detect_in aws
check_rc "detect: aws without a role: exits 1" 1 "$?"
says "detect: aws without a role: says so" "no instance role is attached"

detect_in gcp backup-writer@example-project.iam.gserviceaccount.com
check_rc "detect: gcp with a service account: exits 0" 0 "$?"
says "detect: gcp: names the environment" "Environment:  gcp"
says "detect: gcp: names the service account" "service account backup-writer@example-project.iam.gserviceaccount.com"
says "detect: gcp: the scopes allow the upload" "Scopes:       cloud-platform"
says "detect: gcp: the GCS template" ":gcs,env_auth,bucket_policy_only=true:<bucket>/<node-name>"
says "detect: gcp: points at the Google Cloud section" 'docs/key-backup.md, "Google Cloud"'
SBT_SCOPES="https://www.googleapis.com/auth/devstorage.read_only https://www.googleapis.com/auth/logging.write" \
    detect_in gcp backup-writer@example-project.iam.gserviceaccount.com
check_rc "detect: gcp with read-only scopes: exits 1" 1 "$?"
says "detect: gcp with read-only scopes: says so" "access scopes do not allow writes to Cloud Storage"
detect_in gcp
check_rc "detect: gcp without a service account: exits 1" 1 "$?"
says "detect: gcp without a service account: says so" "no service account is attached"

detect_in azure
check_rc "detect: azure: exits 0" 0 "$?"
says "detect: azure: names the environment" "Environment:  azure"
says "detect: azure: the identity is not probed" "not checked"
says "detect: azure: the Blob template" ":azureblob,env_auth,account=<storage-account>:<container>/<node-name>"
says "detect: azure: points at the Azure section" 'docs/key-backup.md, "Azure"'
check_lacks "detect: azure: never asks for a managed identity token" "/metadata/identity" "$(cat "$T/md.log")"
refused "detect takes no options" "takes no option" detect --role validator

check_lacks "runner: never probes cloud metadata" "169.254" "$(cat "$TN_TEST_REPO/lib/tn-key-backup.sh")"

# The interactive enable needs a terminal: a pty from python3.
# sbtty ANSWERS ARGS -- run the copy on a pty; ANSWERS holds one line per
# prompt, each sent when a prompt (": " or "] " at the end of the output so far)
# appears. Output in $T/out; killed after 20 s.
sbtty() {
    local answers="$1"
    shift
    python3 -I -c '
import os, pty, select, signal, sys, time
answers = sys.argv[1].split("\n")
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
out = b""
seen = 0
deadline = time.time() + 20
while True:
    left = deadline - time.time()
    if left <= 0:
        os.kill(pid, signal.SIGKILL)
        out += b"\n[sbtty: timed out]\n"
        break
    r, _, _ = select.select([fd], [], [], min(left, 0.2))
    if r:
        try:
            b = os.read(fd, 4096)
        except OSError:
            break
        if not b:
            break
        out += b
    raw = out[seen:]
    if answers and not r and (raw.endswith(b": ") or raw.endswith(b"] ")):
        os.write(fd, answers.pop(0).encode() + b"\n")
        seen = len(out)
_, st = os.waitpid(pid, 0)
sys.stdout.write(out.decode("utf-8", "replace"))
sys.exit(os.WEXITSTATUS(st) if os.WIFEXITED(st) else 128)
' "$answers" "$SH" "$T/sb/setup-backup.sh" "$@" > "$T/out" 2> "$T/err" < /dev/null
}
if command -v python3 >/dev/null 2>&1; then
    : > "$T/md.log"
    w="$(changes)"
    SBT_CLOUD=aws SBT_IDENTITY=example-backup-role sbtty "$(printf '%s\n%s' "$DEST" n)" \
        enable --role validator --node-name example-validator-1 --data-dir "$T/data" --recipients-file "$T/rcp-main"
    check_rc "interactive enable: cancelled at the prompt exits 1" 1 "$?"
    says "interactive enable: shows the detected environment" "Environment:  aws"
    says "interactive enable: suggests the template with the node name" ":s3,env_auth,provider=AWS,region=<region>:<bucket>/example-validator-1"
    says "interactive enable: takes the typed destination" "destination ${DEST}"
    says "interactive enable: then asks to confirm" "Cancelled; nothing changed."
    check "interactive enable: probes once" "2" "$(lines "$T/md.log")"
    check "interactive enable: writes nothing" "$w" "$(changes)"
    SBT_CLOUD=none sbtty "" \
        enable --role validator --node-name example-validator-1 --data-dir "$T/data" --recipients-file "$T/rcp-main"
    check_rc "interactive enable: an empty destination is refused" 1 "$?"
    says "interactive enable: an empty destination says why" "destination is required"
else
    skip "interactive enable" "python3 is not installed (it provides the pty)"
fi

# --- enable ---------------------------------------------------------------------------

if [[ $HAVE_ZIP == 0 || $HAVE_UNZIP == 0 ]]; then
    skip "enable and everything after it" "neither zip/unzip nor python3 is installed"
    finish
fi

enable --yes
rc=$?
check_rc "enable: exits 0" 0 "$rc"
check "enable: downloads the amd64 archives of the pinned releases" "$(printf '%s\n' \
    https://github.com/FiloSottile/age/releases/download/v1.4.0/age-v1.4.0-linux-amd64.tar.gz \
    https://github.com/rclone/rclone/releases/download/v1.76.0/rclone-v1.76.0-linux-amd64.zip)" "$(cat "$T/curl.log")"
B="$R/usr/local/lib/telcoin/backup"
check "enable: installs age from the archive" "$(cat "$T/fx/age/age")" "$(cat "$B/bin/age" 2>/dev/null)"
check "enable: installs rclone from the archive" "$(cat "$T/fx/rclone-v1.76.0-linux-amd64/rclone")" "$(cat "$B/bin/rclone" 2>/dev/null)"
check "enable: records the pins and the installed binaries" "$(printf '%s\n' \
    "age v1.4.0 age-v1.4.0-linux-amd64.tar.gz $(sha "$T/dl/age-v1.4.0-linux-amd64.tar.gz") $(sha "$T/fx/age/age")" \
    "rclone v1.76.0 rclone-v1.76.0-linux-amd64.zip $(sha "$T/dl/rclone-v1.76.0-linux-amd64.zip") $(sha "$T/fx/rclone-v1.76.0-linux-amd64/rclone")")" \
    "$(cat "$B/pins" 2>/dev/null)"
check "enable: installs the runner" "$(cat "$TN_TEST_REPO/lib/tn-key-backup.sh")" "$(cat "$R/usr/local/libexec/telcoin/tn-key-backup" 2>/dev/null)"
check "enable: writes backup.env" "$(printf '%s\n' "# setup-backup.sh writes this file; change it with setup-backup.sh enable." \
    ROLE=validator NODE_NAME=example-validator-1 "DATA_DIR=$T/data" "DESTINATION=$DEST" MIN_RECIPIENTS=2)" \
    "$(cat "$R/etc/telcoin/backup/backup.env" 2>/dev/null)"
check "enable: writes the recipients, keys only" "$(printf '%s\n' "# age recipients (public keys), one per line. setup-backup.sh writes this file." \
    "$K1" "$K2" "$K3")" "$(cat "$R/etc/telcoin/backup/recipients" 2>/dev/null)"
svc="$(cat "$R/etc/systemd/system/telcoin-key-backup.service" 2>/dev/null)"
check_has "service: oneshot" "Type=oneshot" "$svc"
check_has "service: runs the runner" "ExecStart=/usr/local/libexec/telcoin/tn-key-backup run" "$svc"
check_has "service: its own state dir" "StateDirectory=telcoin-key-backup" "$svc"
check_has "service: reads only, as root with read-search only" "CapabilityBoundingSet=CAP_DAC_READ_SEARCH" "$svc"
check_has "service: a read-only system" "ProtectSystem=strict" "$svc"
check_has "service: cannot see the BLS passphrase" "InaccessiblePaths=-/etc/telcoin/bls-passphrase -/etc/telcoin/bls-passphrase.cred" "$svc"
check_has "service: no passphrase in its environment" "UnsetEnvironment=TN_BLS_PASSPHRASE" "$svc"
path="$(cat "$R/etc/systemd/system/telcoin-key-backup.path" 2>/dev/null)"
check "path unit: watches node-keys, node-info.yaml, the recipients and backup.env" "$(printf '%s\n' \
    "PathChanged=$T/data/node-keys" "PathChanged=$T/data/node-info.yaml" \
    "PathChanged=/etc/telcoin/backup/recipients" "PathChanged=/etc/telcoin/backup/backup.env")" \
    "$(grep '^PathChanged=' <<< "$path")"
check_has "path unit: starts the service" "Unit=telcoin-key-backup.service" "$path"
timer="$(cat "$R/etc/systemd/system/telcoin-key-backup.timer" 2>/dev/null)"
check_has "timer: daily" "OnCalendar=daily" "$timer"
check_has "timer: randomized" "RandomizedDelaySec=1h" "$timer"
check_has "timer: catches a missed run" "Persistent=true" "$timer"
check "enable: reloads, enables the path unit and timer, runs the first backup" "$(printf '%s\n' daemon-reload \
    "enable --now telcoin-key-backup.path telcoin-key-backup.timer" "start telcoin-key-backup.service")" "$(cat "$T/systemctl.log")"
check "enable: the first run uploaded the archive and its .sha256" "2" "$(find "$T/remote" -type f | wc -l | tr -d ' ')"
check "enable: age got the three recipients" "age -e -r $K1 -r $K2 -r $K3 -o OUT" "$(tail -n1 "$T/age.argv")"
check "enable: takes and releases the lock, refreshes the baseline" "$(printf '%s\n' lock baseline release)" \
    "$(grep -E '^(lock|release|baseline)' "$T/calls")"
# The archives are downloaded, and the binaries run for their version check, in
# a directory under the install dir (a /tmp mounted noexec cannot stop them).
check "enable: downloads and checks the tools in the install dir" "4 under $B/" \
    "$(grep -c "^$B/[^/]*/[^/]*\$" "$T/exec.log") under $B/"
check "enable: removes the download dir" "bin pins" "$(cd "$B" && echo *)"

# A recipient in the right format that age refuses (a typo in its checksum)
# stops enable on a new host before the runner, the recipients, backup.env or a
# unit is written.
KT="age1${Q57}y"
printf '%s\n' "# key holders (fake keys)" "$K1" "" "  $KT" "$K2" > "$T/rcp-typo"
F="$T/fresh"
mkdir -p "$F/etc/systemd/system"
: > "$T/systemctl.log"
TN_ROOT_PREFIX="$F" SBT_AGE_REFUSE="$KT" enable --recipients-file "$T/rcp-typo" --yes
check_rc "a recipient age refuses: exits 1" 1 "$?"
says "a recipient age refuses: names the line and the start of the key" "line 4 of $T/rcp-typo is a recipient that age refuses (${KT:0:20}"
left=""
for f in usr/local/libexec/telcoin/tn-key-backup etc/telcoin/backup/recipients etc/telcoin/backup/backup.env \
    etc/systemd/system/telcoin-key-backup.service etc/systemd/system/telcoin-key-backup.path \
    etc/systemd/system/telcoin-key-backup.timer; do
    if [[ -e "$F/$f" ]]; then left="$left $f"; fi
done
check "a recipient age refuses: writes no runner, recipients, backup.env or unit" "" "$left"
check "a recipient age refuses: enables and starts nothing" "" "$(cat "$T/systemctl.log")"

# --- idempotent re-enable -----------------------------------------------------------------

c="$(lines "$T/curl.log")"
u="$(lines "$T/rclone.argv")"
: > "$T/calls"
enable --yes
check_rc "re-enable: exits 0" 0 "$?"
check "re-enable: downloads nothing" "$c" "$(lines "$T/curl.log")"
check "re-enable: the first run uploads the archive and its .sha256 again" "$((u + 2))" "$(lines "$T/rclone.argv")"
check "re-enable: rewrites no file" "" "$(grep -E '^(write|install) ' "$T/calls")"
says "re-enable: says where the archive is" "First run: uploaded"
u="$(lines "$T/rclone.argv")"
sb run
check_rc "run with the same inputs: exits 0" 0 "$?"
check "run with the same inputs: uploads nothing" "$u" "$(lines "$T/rclone.argv")"

rm -f "$B/bin/rclone"
enable --yes
check_rc "repair: exits 0" 0 "$?"
check "repair: downloads again" "$((c + 2))" "$(lines "$T/curl.log")"
check "repair: rclone is back" "$(cat "$T/fx/rclone-v1.76.0-linux-amd64/rclone")" "$(cat "$B/bin/rclone" 2>/dev/null)"
printf 'tampered\n' >> "$B/bin/age"
enable --yes
check_rc "repair: a changed binary is replaced" 0 "$?"
check "repair: age is the pinned one again" "$(cat "$T/fx/age/age")" "$(cat "$B/bin/age" 2>/dev/null)"

rm -f "$B/bin/rclone"
cp "$T/dl/rclone-v1.76.0-linux-amd64.zip" "$T/rclone.good"
printf 'x' >> "$T/dl/rclone-v1.76.0-linux-amd64.zip"
enable --yes
check_rc "pin mismatch: exits 2" 2 "$?"
says "pin mismatch: names the sha256 check" "sha256"
check "pin mismatch: installs no rclone" "absent" "$([[ -e "$B/bin/rclone" ]] && echo present || echo absent)"
mv -f "$T/rclone.good" "$T/dl/rclone-v1.76.0-linux-amd64.zip"
enable --yes
check_rc "pin mismatch: the next enable repairs it" 0 "$?"

# enable stopped with SIGTERM during the download leaves no download directory
# behind and releases the lock.
rm -f "$B/bin/rclone"
mkdir -p "$T/tmpdir"
: > "$T/calls"
SBT_CURL_TERM=1 TMPDIR="$T/tmpdir" enable --yes 2>/dev/null
check_rc "a stopped download: exits 143" 143 "$?"
check "a stopped download: leaves nothing in the install dir or TMPDIR" "bin pins|" \
    "$(cd "$B" && echo *)|$(ls -A "$T/tmpdir")"
check "a stopped download: releases the lock" "$(printf '%s\n' lock release)" "$(grep -E '^(lock|release)' "$T/calls")"
enable --yes
check_rc "a stopped download: the next enable repairs it" 0 "$?"

# --- status -------------------------------------------------------------------------------

sb run
sb status
check_rc "status: exits 0 when on and the last run worked" 0 "$?"
o="$(cat "$T/out")"
check_has "status: on" "Key backup: on" "$o"
check_has "status: role" "  role:          validator" "$o"
check_has "status: node" "  node:          example-validator-1" "$o"
check_has "status: destination" "  destination:   $DEST" "$o"
check_has "status: recipients" "  recipients:    3 (minimum 2)" "$o"
check_has "status: path unit" "  path unit:     active" "$o"
check_has "status: timer" "  timer:         active" "$o"
check_has "status: last result" "  last result:   unchanged" "$o"
check_has "status: last archive" "  last archive:  $(grep -m1 '^last_archive=' "$R/var/lib/telcoin-key-backup/status" | cut -d= -f2-)" "$o"
check_has "status: last error" "  last error:    none" "$o"
check_lacks "status: no server-room warning for S3" "warning" "$o"
SBT_UID=1000 sb status
check_rc "status: works without root" 0 "$?"

# status names the installed runner's version (from its status file) and, when
# this checkout holds another one, says how to install it.
KV="$(grep -m1 '^KEY_BACKUP_VERSION=' "$TN_TEST_REPO/lib/tn-key-backup.sh" | cut -d'"' -f2)"
ST="$R/var/lib/telcoin-key-backup/status"
check_has "status: the runner's version" "  runner:        ${KV}" "$o"
check_lacks "status: no hint when the runner is this checkout's" "enable again" "$o"
cp "$ST" "$T/status.saved"
sed 's/^version=.*/version=0.9.0/' "$T/status.saved" > "$ST"
sb status
check_rc "status: an older runner: still exits 0" 0 "$?"
o="$(cat "$T/out")"
check_has "status: an older runner: both versions" "  runner:        0.9.0 (this checkout has ${KV})" "$o"
check_has "status: an older runner: how to install this checkout's" \
    "                 run setup-backup.sh enable again with the same options to install it" "$o"
rm -f "$ST"
sb status
check_has "status: no run yet" "  runner:        no run yet" "$(cat "$T/out")"
mv -f "$T/status.saved" "$ST"

# --- run ------------------------------------------------------------------------------------

: > "$T/systemctl.log"
printf 'primary2\n' > "$T/data/node-keys/primary.key"
u="$(lines "$T/rclone.argv")"
sb run
check_rc "run: exits 0" 0 "$?"
check_has "run: starts the service" "start telcoin-key-backup.service" "$(cat "$T/systemctl.log")"
check "run: uploads the changed keys" "$((u + 2))" "$(lines "$T/rclone.argv")"
SBT_UID=1000 sb run
check_rc "run: refused without root" 1 "$?"

printf 'primary3\n' > "$T/data/node-keys/primary.key"
SBT_RCLONE_FAIL=1 sb run
check_rc "run: a failed run exits 2" 2 "$?"
SBT_RCLONE_FAIL=1 sb status
check_rc "status: exits 1 after a failed run" 1 "$?"
check_has "status: the failed result" "  last result:   failed" "$(cat "$T/out")"

printf 'primary4\n' > "$T/data/node-keys/primary.key"
SBT_RCLONE_FAIL=1 enable --yes
check_rc "enable: a failed first run exits 3" 3 "$?"
says "enable: a failed first run points at status" "setup-backup.sh status"

# --- Object Lock, server-room destination ---------------------------------------------------

enable --s3-object-lock-mode GOVERNANCE --s3-object-lock-retain-days 30 --yes
check_rc "object lock: exits 0" 0 "$?"
check "object lock: backup.env carries mode and days" "$(printf '%s\n' S3_OBJECT_LOCK_MODE=GOVERNANCE S3_OBJECT_LOCK_RETAIN_DAYS=30)" \
    "$(grep '^S3_OBJECT_LOCK' "$R/etc/telcoin/backup/backup.env")"
check_has "object lock: reaches rclone" "copyto" "$(tail -n1 "$T/rclone.argv" | tr '|' '\n' | head -n1)"
case "$(tail -n1 "$T/rclone.argv")" in
    *"|--s3-object-lock-mode|GOVERNANCE|--s3-object-lock-retain-until-date|30d|"*) check_rc "object lock: the flags" 0 0 ;;
    *) check "object lock: the flags" "*--s3-object-lock-mode|GOVERNANCE|...|30d|*" "$(tail -n1 "$T/rclone.argv")" ;;
esac

SVC="$R/etc/systemd/system/telcoin-key-backup.service"
check "local path: an S3 destination opens no path for writing" "" "$(grep '^ReadWritePaths' "$SVC")"
: > "$T/calls"
DEST="/mnt/backups/example-validator-1" enable --yes
check_rc "server room: a local path is allowed" 0 "$?"
says "server room: enable warns" "can be read and deleted"
check "local path: enable makes the missing directory, root 0700" "dir /mnt/backups/example-validator-1 0700" \
    "$(grep '^dir /mnt/' "$T/calls")"
check "local path: the directory is 0700" 700 "$(stat -c %a "$R/mnt/backups/example-validator-1" 2>/dev/null)"
check "local path: the service may write there, and nowhere else" "ReadWritePaths=-/mnt/backups/example-validator-1" \
    "$(grep '^ReadWritePaths' "$SVC")"
sb status
says "server room: status warns" "can be read and deleted"
: > "$T/calls"
DEST=":local:/mnt/backups/example-validator-2/" enable --yes
check_rc "local path: a :local: path is allowed" 0 "$?"
check "local path: :local: makes the directory" "dir /mnt/backups/example-validator-2 0700" "$(grep '^dir /mnt/' "$T/calls")"
check "local path: :local: opens the directory for writing" "ReadWritePaths=-/mnt/backups/example-validator-2" \
    "$(grep '^ReadWritePaths' "$SVC")"
# A directory the service cannot see, or one that is not a plain absolute path,
# is refused before anything changes.
for c in "/tmp/backups|PrivateTmp=yes" "/var/tmp|PrivateTmp=yes" "//tmp//backups/|PrivateTmp=yes" ":local:/tmp/backups|PrivateTmp=yes" \
    ":local,nounc=true:/var/tmp/backups|PrivateTmp=yes" "/home/backup/keys|ProtectHome=yes" \
    "/root/backups|ProtectHome=yes" "/run/user/0/backups|ProtectHome=yes" "/home|ProtectHome=yes" \
    "/mnt/../tmp/backups|absolute path" ":local:backups|absolute path" "/mnt/./backups|absolute path" \
    "/|whole file system"; do
    : > "$T/calls"
    DEST="${c%%|*}" enable --yes
    check_rc "local path: ${c%%|*} is refused" 1 "$?"
    says "local path: ${c%%|*}: says why" "${c#*|}"
    check "local path: ${c%%|*}: changes nothing" 0 "$(changes)"
done
# A directory next to a tree is not inside it.
for d in /var/lib/telcoin-key-backup-archives /var/lib/telcoin-key-backup2 /var/backups/telcoin2 /var/lib/telcoin2; do
    DEST="$d" enable --yes
    check_rc "owned tree: ${d}, next to a tree, is allowed" 0 "$?"
    check "owned tree: ${d}, next to a tree: opened for writing" "ReadWritePaths=-${d}" "$(grep '^ReadWritePaths' "$SVC")"
done
# A remote in rclone.conf that writes to a local path is refused before
# anything changes: the service may write only to a path given as the
# destination itself. A remote of another type is allowed.
printf '%s\n' "[nas]" "type = local" "" "[nas-alias]" "type=alias" "remote = /mnt/backups" "" \
    "[store]" "type = s3" "provider = Minio" > "$R/etc/telcoin/backup/rclone.conf"
for c in "nas:/mnt/backups/example-validator-1" "nas-alias:example-validator-1"; do
    : > "$T/calls"
    DEST="$c" enable --yes
    check_rc "local remote: $c is refused" 1 "$?"
    says "local remote: $c: says to give the path itself" "give the path itself as --destination"
    check "local remote: $c: changes nothing" 0 "$(changes)"
done
DEST="store:example-bucket/example-validator-1" enable --yes
check_rc "local remote: a remote of type s3 is allowed" 0 "$?"
rm -f "$R/etc/telcoin/backup/rclone.conf"
DEST=":sftp,host=backup.example.invalid,user=backup:/srv/backups/example-validator-1" enable --yes
says "server room: sftp warns" "can be read and deleted"
check "local path: a remote opens no path for writing" "" "$(grep '^ReadWritePaths' "$SVC")"

# --- enable checks the destination against the environment (a warning, never a choice) ----

DEST=":s3,env_auth,provider=AWS,region=example-region-1:example-bucket/example-validator-1"
: > "$T/md.log"
SBT_CLOUD=aws SBT_IDENTITY=example-backup-role enable --yes
check_rc "environment: S3 on AWS with a role: exits 0" 0 "$?"
check_lacks "environment: S3 on AWS with a role: no warning" "Warning" "$(cat "$T/out" "$T/err")"
check "environment: enable probes AWS only" "$(printf '%s\n' \
    "PUT http://169.254.169.254/latest/api/token" \
    "GET http://169.254.169.254/latest/meta-data/iam/security-credentials/")" "$(cat "$T/md.log")"
SBT_CLOUD=aws enable --yes
check_rc "environment: S3 on AWS without a role still enables" 0 "$?"
says "environment: S3 on AWS without a role warns" "no instance role is attached"
SBT_CLOUD=gcp SBT_IDENTITY=backup-writer@example-project.iam.gserviceaccount.com enable --yes
says "environment: S3 from a GCP host warns" "this host runs on Google Cloud"
SBT_CLOUD=none enable --yes
says "environment: S3 from a server room warns" "no cloud metadata service answered"
says "environment: the warning says the first run fails" "first backup run"
DEST=":gcs,env_auth,bucket_policy_only=true:example-bucket/example-validator-1" \
    SBT_SCOPES="https://www.googleapis.com/auth/devstorage.read_only" \
    SBT_CLOUD=gcp SBT_IDENTITY=backup-writer@example-project.iam.gserviceaccount.com enable --yes
says "environment: GCS with read-only scopes warns" "access scopes do not allow writes to Cloud Storage"
: > "$T/md.log"
DEST="/mnt/backups/example-validator-1" SBT_CLOUD=aws enable --yes
check "environment: a server-room destination is not probed" "" "$(cat "$T/md.log")"
: > "$T/md.log"
DEST=":s3,env_auth=false,provider=Minio,endpoint=https://store.example.invalid:example-bucket/example-validator-1" SBT_CLOUD=aws enable --yes
check "environment: an S3-compatible store is not probed" "" "$(cat "$T/md.log")"
: > "$T/md.log"
sb run
check "environment: a run never probes" "" "$(cat "$T/md.log")"

# --- gateway --------------------------------------------------------------------------------

mkdir -p "$R/etc/telcoin/gateway"
printf 'MODE=caddy\n' > "$R/etc/telcoin/gateway/gateway.meta"
refused "a second role on the same host" "one role" enable --role gateway --node-name example-gateway-1 --destination "$DEST" --recipients-file "$T/rcp-main" --yes
sb disable --yes
check_rc "gateway: disable the validator role first" 0 "$?"
sb enable --role gateway --node-name example-gateway-1 --destination "$DEST" --recipients-file "$T/rcp-main" --yes
check_rc "gateway: exits 0" 0 "$?"
check "gateway: the path unit watches the gateway dir and the config" "$(printf '%s\n' \
    "PathChanged=/etc/telcoin/gateway" "PathChanged=/etc/telcoin/backup/recipients" "PathChanged=/etc/telcoin/backup/backup.env")" \
    "$(grep '^PathChanged=' "$R/etc/systemd/system/telcoin-key-backup.path")"
check_has "gateway: backup.env role" "ROLE=gateway" "$(cat "$R/etc/telcoin/backup/backup.env")"
check "gateway: the archive holds the gateway dir" "$(printf '%s\n' etc/telcoin/gateway/ etc/telcoin/gateway/gateway.meta)" \
    "$(tar -tzf "$T/plain.tgz" | LC_ALL=C sort)"

# --- disable --------------------------------------------------------------------------------

: > "$T/systemctl.log"
: > "$T/calls"
sb disable
check_rc "disable: refused without --yes or a terminal" 1 "$?"
sb disable --yes
check_rc "disable: exits 0" 0 "$?"
check_has "disable: stops and disables the path unit and timer" "disable --now telcoin-key-backup.path telcoin-key-backup.timer" "$(cat "$T/systemctl.log")"
check_has "disable: reloads systemd" "daemon-reload" "$(cat "$T/systemctl.log")"
left=""
for f in etc/systemd/system/telcoin-key-backup.service etc/systemd/system/telcoin-key-backup.path \
    etc/systemd/system/telcoin-key-backup.timer usr/local/libexec/telcoin/tn-key-backup \
    usr/local/lib/telcoin/backup etc/telcoin/backup/backup.env etc/telcoin/backup/recipients var/lib/telcoin-key-backup; do
    if [[ -e "$R/$f" ]]; then left="$left $f"; fi
done
check "disable: removes units, runner, binaries, config and state" "" "$left"
check "disable: takes and releases the lock" "$(printf '%s\n' lock baseline release)" "$(grep -E '^(lock|release|baseline)' "$T/calls")"
says "disable: says what went" "Removed the units, the runner, age, rclone, the config and the state. Uploaded archives are not touched."
check "disable: no warning" 0 "$(grep -c 'WARN' "$T/out")"
sb status
check_rc "status: exits 1 when off" 1 "$?"
check_has "status: off" "Key backup: off (not enabled on this host)" "$(cat "$T/out")"
sb disable --yes
check_rc "disable: again is fine" 0 "$?"
# A host set up before enable refused a destination in the state dir or the
# lib dir: disable keeps that directory with the archives in it byte for byte,
# removes everything of ours in it and everything else, warns, and its closing
# line says the directory stays.
# dis_kept NAME DESTINATION ARCHIVE_DIR KEPT_TREE OTHER_TREE CLOSING NOT_SAID
dis_kept() {
    local nm="$1" dest="$2" adir="$R$3" keep="$4" other="$5" sums f left=""
    DEST="/mnt/backups/example-validator-1" enable --yes
    check_rc "disable, ${nm}: enabled first" 0 "$?"
    { grep -v '^DESTINATION=' "$R/etc/telcoin/backup/backup.env"; printf 'DESTINATION=%s\n' "$dest"; } > "$T/env.new"
    cat "$T/env.new" > "$R/etc/telcoin/backup/backup.env"
    mkdir -p "$adir"
    printf 'ciphertext\n' > "$adir/example-validator-1-validator-20261201T000000Z-0.tar.gz.age"
    printf 'sum\n' > "$adir/example-validator-1-validator-20261201T000000Z-0.tar.gz.age.sha256"
    sums="$(cd "$adir" && cksum ./*)"
    sb disable --yes
    check_rc "disable, ${nm}: exits 0" 0 "$?"
    check "disable, ${nm}: the archives are byte-identical" "$sums" "$(cd "$adir" 2>/dev/null && cksum ./*)"
    check "disable, ${nm}: ${keep} stays" yes "$([[ -d "$R$keep" ]] && echo yes || echo no)"
    check "disable, ${nm}: ${other} is removed" no "$([[ -e "$R$other" || -L "$R$other" ]] && echo yes || echo no)"
    check "disable, ${nm}: ${keep} holds the archives and nothing of ours" \
        "$(printf '%s\n' ./archives ./archives/example-validator-1-validator-20261201T000000Z-0.tar.gz.age \
        ./archives/example-validator-1-validator-20261201T000000Z-0.tar.gz.age.sha256)" "$(ents "$R$keep")"
    for f in etc/systemd/system/telcoin-key-backup.service etc/systemd/system/telcoin-key-backup.path \
        etc/systemd/system/telcoin-key-backup.timer usr/local/libexec/telcoin/tn-key-backup \
        etc/telcoin/backup/backup.env etc/telcoin/backup/recipients; do
        if [[ -e "$R/$f" ]]; then left="$left $f"; fi
    done
    check "disable, ${nm}: removes the units, the runner and the config" "" "$left"
    says "disable, ${nm}: warns" "${keep} stays: it holds the backup destination ${dest}, and removing it would delete the archives there. Move the archives out of it, then remove ${keep} yourself."
    says "disable, ${nm}: says what went" "$6"
    check "disable, ${nm}: does not say ${7}" 0 "$(grep -c -- "$7" "$T/out")"
    rm -f "$adir/example-validator-1-validator-20261201T000000Z-0.tar.gz.age" \
        "$adir/example-validator-1-validator-20261201T000000Z-0.tar.gz.age.sha256"
    rmdir "$adir"
}
dis_kept "destination in the state dir" /var/lib/telcoin-key-backup/archives /var/lib/telcoin-key-backup/archives \
    /var/lib/telcoin-key-backup /usr/local/lib/telcoin/backup \
    "Removed the units, the runner, age, rclone, the config and the state. /var/lib/telcoin-key-backup stays. Uploaded archives are not touched." \
    "were removed already"
dis_kept "destination in the state dir through a symlink" /mnt/links/kb/archives /var/lib/telcoin-key-backup/archives \
    /var/lib/telcoin-key-backup /usr/local/lib/telcoin/backup \
    "Removed the units, the runner, age, rclone, the config and the state. /var/lib/telcoin-key-backup stays. Uploaded archives are not touched." \
    "were removed already"
dis_kept "destination in the lib dir" /usr/local/lib/telcoin/backup/archives /usr/local/lib/telcoin/backup/archives \
    /usr/local/lib/telcoin/backup /var/lib/telcoin-key-backup \
    "Removed the units, the runner, age, rclone, the config and the state. /usr/local/lib/telcoin/backup stays. Uploaded archives are not touched." \
    "were removed already"

# --- the host files -------------------------------------------------------------------------

mkdir -p "$T/min/lib" "$T/bare"
cp "$TN_TEST_REPO/setup-backup.sh" "$T/min/"
cp "$TN_TEST_REPO/lib/common.sh" "$TN_TEST_REPO/lib/fallback.sh" "$TN_TEST_REPO/lib/backup.sh" "$TN_TEST_REPO/lib/tn-key-backup.sh" "$T/min/lib/"
TN_ROOT_PREFIX="$T/bare" SBT_UID=1000 "$SH" "$T/min/setup-backup.sh" status > "$T/out" 2> "$T/err"
check_rc "host files: status runs on the five files" 1 "$?"
check_has "host files: status says off" "Key backup: off (not enabled on this host)" "$(cat "$T/out")"
check "host files: status prints no error" "" "$(cat "$T/err")"
TN_ROOT_PREFIX="$T/bare" "$SH" "$T/min/setup-backup.sh" enable --role validator --node-name example-validator-1 --data-dir "$T/data" \
    --destination "$DEST" --recipients-file "$T/rcp1" --yes > "$T/out" 2> "$T/err"
check_rc "host files: a refusal exits 1" 1 "$?"
says "host files: the refusal says why" "minimum"
check_lacks "host files: nothing is missing" "No such file" "$(cat "$T/out" "$T/err")"

mkdir -p "$T/gap/lib"
cp "$TN_TEST_REPO/setup-backup.sh" "$T/gap/"
cp "$TN_TEST_REPO/lib/common.sh" "$TN_TEST_REPO/lib/fallback.sh" "$T/gap/lib/"
"$SH" "$T/gap/setup-backup.sh" status > "$T/out" 2> "$T/err"
check_rc "library gap: exits 2" 2 "$?"
says "library gap: names update-scripts.sh" "update-scripts.sh"

finish
