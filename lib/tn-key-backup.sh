#!/bin/bash
# =============================================================================
# lib/tn-key-backup.sh -- the encrypted key backup runner
#
# setup-backup.sh installs this file as /usr/local/libexec/telcoin/tn-key-backup
# (root 0755). telcoin-key-backup.path starts telcoin-key-backup.service when
# the role's files, the recipient list or backup.env change, and
# telcoin-key-backup.timer starts it once a day; the service runs
# `tn-key-backup run` once as root (it must read node-keys/) and it exits.
#
#   tn-key-backup run
#   tn-key-backup pack --role ROLE --node-name NAME --data-dir DIR
#                      --recipients-file FILE --output-dir DIR [--min-recipients N]
#
# run reads /etc/telcoin/backup/backup.env (KEY=value lines, read key by key and
# never sourced) and /etc/telcoin/backup/recipients, then:
#   1. hashes the role's files, the recipients, the destination, the Object
#      Lock settings and the rclone.conf the run uses; when the hash equals the
#      one of the last successful upload and that upload is younger than the
#      refresh period (KB_REFRESH_DAYS) it records an unchanged check and exits 0;
#   2. refuses (exit 1, nothing uploaded) on fewer recipients than
#      MIN_RECIPIENTS, a recipient that is not a native age key (post-quantum
#      age1pq1 or X25519 age1), a list that mixes the two kinds, or a refusal
#      of the role (below);
#   3. streams the role's files through tar, gzip and age (one -r per recipient)
#      into a private temp dir: <node>-<role>-<UTC time>-<random>.tar.gz.age and
#      its .sha256. The plaintext never touches the disk;
#   4. checks the age header (the magic line, one stanza of the recipients' kind
#      per recipient and nothing else, the MAC line) and the checksum;
#   5. uploads the archive, then the .sha256, with rclone copyto to
#      DESTINATION/<file>, with flags that need no read, list or head permission
#      (KB_RCLONE_WRITE_ONLY) and, when S3_OBJECT_LOCK_MODE is set, the Object
#      Lock mode and retain-until date. rclone uses /etc/telcoin/backup/rclone.conf
#      when it exists (a remote that needs a stored credential, such as SFTP),
#      else an empty in-memory config (env_auth: the host's own identity);
#   6. records the hash of a successful upload and removes the temp dir.
# Every run ends by writing the status file (kb_status_write).
#
# pack does steps 2 to 4 into --output-dir and prints the archive path; it reads
# no config, uploads nothing and keeps no state.
#
# Roles: validator and observer archive <data dir>/node-keys/ and, when present,
# <data dir>/node-info.yaml; they refuse a cleartext node-keys/bls.key, a missing
# node-keys/bls.kw, a symlinked node-keys/ or node-info.yaml, and anything in
# node-keys/ that is neither a regular file nor a directory. gateway archives
# /etc/telcoin/gateway/ and, when present, Caddy's data dir (TLS keys and the
# ACME account key) by their paths from /; it refuses when gateway.meta is
# missing.
#
# The tools: age and rclone from /usr/local/lib/telcoin/backup/bin (the pinned
# copies setup-backup.sh installs). run fails (exit 2) when either is missing;
# pack falls back to age on PATH.
#
# State: STATE_DIRECTORY (systemd sets it; default /var/lib/telcoin-key-backup):
#   uploaded   the inputs hash of the last successful upload (0600)
#   status     KEY=value lines (0644, no secret): version role node result
#              (uploaded, unchanged, refused or failed) last_run last_ok
#              last_upload last_archive last_error; times are epoch seconds
#
# Output: one line per event on stderr with a journald priority prefix
# ("<6>uploaded ...", "<3>refused: ..."); pack prints the archive path on stdout.
#
# Exit status: 0 uploaded or unchanged; 1 refused (nothing uploaded); 2 failed
# (packing, the header check or the upload).
#
# Sourcing: lib/backup.sh sources this file for the kb_* checks it shares with
# setup-backup.sh. Sourcing defines the functions and the version only; kb_main
# runs only when the file is executed. This file sources nothing.
#
# Test hooks (tools/tests/key_backup_test.sh): TN_ROOT_PREFIX (the etc, bin,
# gateway and Caddy paths), STATE_DIRECTORY, TMPDIR, and age and rclone
# stand-ins.
#
# bash 3.2 safe; POSIX awk; no python.
# =============================================================================

# Version (tracked by update-scripts.sh). Plain, not readonly, so a second
# source of this file cannot trip on a readonly redefinition.
KEY_BACKUP_VERSION="1.2.0"

KB_ETC_DIR="/etc/telcoin/backup"
KB_BIN_DIR="/usr/local/lib/telcoin/backup/bin"
KB_STATE_DIR="/var/lib/telcoin-key-backup"
KB_GATEWAY_DIR="/etc/telcoin/gateway"
KB_CADDY_DATA_DIR="/var/lib/caddy/.local/share/caddy"
KB_DEFAULT_DATA_DIR="/var/lib/telcoin"
KB_DEFAULT_MIN_RECIPIENTS=2
KB_MAX_RECIPIENTS=32
# With unchanged inputs a run uploads again once the last upload is this many
# days old (half the Object Lock days, at least 1, when that is less). The runs
# never read the destination, so this is how a store that lost the archive
# (emptied, recreated, a lifecycle rule) gets one again. The daily timer
# (OnCalendar=daily, RandomizedDelaySec=1h) starts the run that finds the period
# over up to about a day and an hour after it ends. With a lock of 3 days or
# more, the period plus that delay stays inside the lock, so the next archive is
# locked before the last one's retention ends, as long as the host is up and
# the runs succeed. With 1 or 2 days the period is 1 day, and the next upload
# can come up to about 2 days and an hour after the last: for up to about a day
# and an hour (1 day) or an hour (2 days) no archive is locked.
KB_REFRESH_DAYS=30
KB_ENV_KEYS="ROLE NODE_NAME DATA_DIR DESTINATION MIN_RECIPIENTS S3_OBJECT_LOCK_MODE S3_OBJECT_LOCK_RETAIN_DAYS"
# No read, list or head: the destination is never checked, the bucket or
# container is never checked or created, and an uploaded object is not read
# back. A flag for another backend is ignored.
KB_RCLONE_WRITE_ONLY=(--no-check-dest --s3-no-check-bucket --s3-no-head --gcs-no-check-bucket --azureblob-no-check-container)

# A native age recipient: X25519 ("age1" and 58 bech32 characters, stanza
# X25519) or post-quantum hybrid ML-KEM-768 + X25519 ("age1pq1" and 1952,
# stanza mlkem768x25519), which age-keygen makes by default in age 1.4. The
# post-quantum length is checked apart from the alphabet: some regex engines
# cap a {n} count at 255. Plugin (age1<plugin>1...) and ssh recipients do not
# match.
KB_RECIPIENT_RE='^age1[023456789acdefghjklmnpqrstuvwxyz]{58}$'
KB_RECIPIENT_PQ_PREFIX="age1pq1"
KB_RECIPIENT_PQ_LEN=1959
KB_BECH32_RE='^[023456789acdefghjklmnpqrstuvwxyz]+$'
KB_NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$'
KB_PATH_RE='^/[A-Za-z0-9._/-]*$'
KB_DEST_RE='^[A-Za-z0-9:/._@+=,-]+$'
# A connection-string option that holds a credential or an account detail,
# matched in the lower-cased destination: every option name that rclone 1.76.0
# marks as a password or as sensitive (`rclone config providers`: IsPassword or
# Sensitive). The pattern takes every name that ends in key, keys, token, pass,
# password, passphrase, secret or credentials (a digit may follow), and
# KB_DEST_SECRET_NAMES the marked names it misses. account (the Azure storage
# account in the documented destination), sse_kms_key_id (a KMS key's id) and
# host, user and url (named by the documented SFTP and WebDAV destinations) are
# marked as sensitive, but they are identifiers, not credentials, so they stay
# allowed.
KB_DEST_SECRET_NAMES="access_grant|access_key_id|account_id|api_url|app_id|apple_id"
KB_DEST_SECRET_NAMES+="|application_credential_id|application_credential_name|authorization"
KB_DEST_SECRET_NAMES+="|base_folder_uuid|client_id|client_uid|cloud_name|compartment"
KB_DEST_SECRET_NAMES+="|connection_string|cookies|deleted_id|device_id|domain|drive_id|email"
KB_DEST_SECRET_NAMES+="|impersonate|impersonate_admin|key_pem|mnemonic|msi_client_id"
KB_DEST_SECRET_NAMES+="|msi_mi_res_id|msi_object_id|namenode|namespace|plex_username"
KB_DEST_SECRET_NAMES+="|project_number|root_folder_id|root_folder_slug|root_id|sas_url"
KB_DEST_SECRET_NAMES+="|service_principal_name|session_id|spn|sse_customer_key_base64"
KB_DEST_SECRET_NAMES+="|sse_customer_key_md5|team_drive|tenant|tenant_domain|tenant_id"
KB_DEST_SECRET_NAMES+="|user_id|user_project|username|workspace_id|workstation"
KB_DEST_SECRET_RE="(^|[,:])([a-z0-9_.]*(key|keys|token|pass|password|passphrase|secret|credentials)[0-9]*|${KB_DEST_SECRET_NAMES})="

# What the functions leave for their caller.
KB_ERR=""
KB_ROLE=""
KB_NODE_NAME=""
KB_DATA_DIR=""
KB_DESTINATION=""
KB_MIN_RECIPIENTS=""
KB_LOCK_MODE=""
KB_LOCK_DAYS=""
KB_RECIPIENTS=()
KB_NRECIPIENTS=0
KB_RECIPIENT_KIND=""
KB_TAR_BASE=""
KB_TAR_MEMBERS=()
KB_ARCHIVE=""

# kb_log PRIO MSG -- one journal line on stderr: <PRIO>MSG.
kb_log() {
    printf '<%s>%s\n' "$1" "$2" >&2
}

# kb_sha256 -- the sha256 of stdin, hex only. rc 1 when no tool is installed.
kb_sha256() {
    local h
    if command -v sha256sum >/dev/null 2>&1; then
        h="$(sha256sum)" || return 1
    elif command -v shasum >/dev/null 2>&1; then
        h="$(shasum -a 256)" || return 1
    else
        return 1
    fi
    printf '%s\n' "${h%% *}"
}

# kb_config_check [pack] -- check KB_ROLE, KB_NODE_NAME, KB_DATA_DIR,
# KB_DESTINATION (not for pack), KB_MIN_RECIPIENTS and the lock settings (which
# need an S3 destination, kb_dest_is_s3); fill in the defaults of an empty data
# dir and minimum. rc 0, or 1 with KB_ERR.
kb_config_check() {
    local re lower
    KB_ERR=""
    case "$KB_ROLE" in
        validator|observer|gateway) ;;
        *) KB_ERR="the role must be validator, observer or gateway, not '${KB_ROLE}' (ROLE)"; return 1 ;;
    esac
    re="$KB_NAME_RE"
    if [[ ! "$KB_NODE_NAME" =~ $re ]]; then
        KB_ERR="the node name must be 1 to 63 letters, digits, '.', '_' or '-', starting with a letter or digit (NODE_NAME)"
        return 1
    fi
    [[ -n "$KB_DATA_DIR" ]] || KB_DATA_DIR="$KB_DEFAULT_DATA_DIR"
    re="$KB_PATH_RE"
    if [[ ! "$KB_DATA_DIR" =~ $re || "/${KB_DATA_DIR}/" == */../* || "/${KB_DATA_DIR}/" == */./* ]]; then
        KB_ERR="the data dir must be an absolute path of letters, digits, '.', '_', '-' and '/' (DATA_DIR)"
        return 1
    fi
    [[ -n "$KB_MIN_RECIPIENTS" ]] || KB_MIN_RECIPIENTS="$KB_DEFAULT_MIN_RECIPIENTS"
    if [[ ! "$KB_MIN_RECIPIENTS" =~ ^[0-9]{1,2}$ ]] || (( 10#$KB_MIN_RECIPIENTS < 1 || 10#$KB_MIN_RECIPIENTS > KB_MAX_RECIPIENTS )); then
        KB_ERR="the minimum number of recipients must be 1 to ${KB_MAX_RECIPIENTS} (MIN_RECIPIENTS)"
        return 1
    fi
    KB_MIN_RECIPIENTS=$((10#$KB_MIN_RECIPIENTS))
    case "$KB_LOCK_MODE" in
        "")
            if [[ -n "$KB_LOCK_DAYS" ]]; then
                KB_ERR="S3_OBJECT_LOCK_RETAIN_DAYS needs S3_OBJECT_LOCK_MODE (GOVERNANCE or COMPLIANCE)"
                return 1
            fi
            ;;
        GOVERNANCE|COMPLIANCE)
            if [[ ! "$KB_LOCK_DAYS" =~ ^[0-9]{1,5}$ ]] || (( 10#$KB_LOCK_DAYS < 1 || 10#$KB_LOCK_DAYS > 36500 )); then
                KB_ERR="S3_OBJECT_LOCK_MODE needs S3_OBJECT_LOCK_RETAIN_DAYS, 1 to 36500"
                return 1
            fi
            KB_LOCK_DAYS=$((10#$KB_LOCK_DAYS))
            ;;
        *) KB_ERR="S3_OBJECT_LOCK_MODE must be GOVERNANCE or COMPLIANCE, not '${KB_LOCK_MODE}'"; return 1 ;;
    esac
    [[ "${1:-}" == pack ]] && return 0
    if [[ -z "$KB_DESTINATION" ]]; then
        KB_ERR="DESTINATION is empty: name where the archives go (an rclone remote path)"
        return 1
    fi
    if [[ "$KB_DESTINATION" == -* ]]; then
        KB_ERR="DESTINATION must not start with '-'"
        return 1
    fi
    re="$KB_DEST_RE"
    if [[ ! "$KB_DESTINATION" =~ $re ]]; then
        KB_ERR="DESTINATION may hold only letters, digits and : / . _ @ + = , -"
        return 1
    fi
    lower="$(printf '%s' "$KB_DESTINATION" | tr '[:upper:]' '[:lower:]')"
    re="$KB_DEST_SECRET_RE"
    if [[ "$lower" =~ $re ]]; then
        KB_ERR="DESTINATION carries a credential or an account detail (${BASH_REMATCH[2]}); keep it in ${KB_ETC_DIR}/rclone.conf (root 0600) and name its remote instead"
        return 1
    fi
    # rclone passes the --s3-object-lock-* flags to S3 only; any other backend
    # ignores them and the archive would have no retention.
    if [[ -n "$KB_LOCK_MODE" ]] && ! kb_dest_is_s3; then
        KB_ERR="S3_OBJECT_LOCK_MODE works only with an S3 destination: an :s3 path, or a remote whose section in ${KB_ETC_DIR}/rclone.conf has type = s3; for other storage, drop the Object Lock settings and turn on the storage's own retention"
        return 1
    fi
    return 0
}

# kb_dest_is_s3 -- rc 0 when KB_DESTINATION is an on-the-fly :s3 path, or names
# a remote whose section in rclone.conf has type = s3. A local path, another
# backend, or a remote missing from rclone.conf (or no rclone.conf) is rc 1.
kb_dest_is_s3() {
    local d="$KB_DESTINATION" conf="${TN_ROOT_PREFIX:-}${KB_ETC_DIR}/rclone.conf"
    case "$d" in
        :s3:* | :s3,*) return 0 ;;
        :* | /*) return 1 ;;
        *:*) ;;
        *) return 1 ;;
    esac
    [[ -f "$conf" && -r "$conf" ]] || return 1
    LC_ALL=C awk -v want="[${d%%[,:]*}]" '
        { line = $0; sub(/\r$/, "", line); sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line) }
        substr(line, 1, 1) == "[" { inside = (line == want); next }
        inside { gsub(/[ \t]/, "", line); if (line == "type=s3") found = 1 }
        END { exit found ? 0 : 1 }
    ' "$conf" 2>/dev/null
}

# kb_env_read FILE -- read backup.env key by key into the KB_* settings and check
# them (kb_config_check). Unknown or repeated keys are refused. rc 0, or 1 with
# KB_ERR.
kb_env_read() {
    local f="$1" line key val n=0 seen=" "
    KB_ERR=""
    KB_ROLE=""
    KB_NODE_NAME=""
    KB_DATA_DIR=""
    KB_DESTINATION=""
    KB_MIN_RECIPIENTS=""
    KB_LOCK_MODE=""
    KB_LOCK_DAYS=""
    if [[ ! -f "$f" || -L "$f" || ! -r "$f" ]]; then
        KB_ERR="${f} (backup.env) is missing, a symlink or unreadable; run setup-backup.sh enable"
        return 1
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        line="${line%$'\r'}"
        if [[ -z "$line" || "$line" == \#* ]]; then
            continue
        fi
        key="${line%%=*}"
        val="${line#*=}"
        if [[ "$line" != *=* || ! "$key" =~ ^[A-Z0-9_]+$ ]]; then
            KB_ERR="line ${n} of backup.env is not KEY=value"
            return 1
        fi
        case " ${KB_ENV_KEYS} " in
            *" ${key} "*) ;;
            *) KB_ERR="backup.env: unknown key ${key}"; return 1 ;;
        esac
        case "$seen" in
            *" ${key} "*) KB_ERR="backup.env: ${key} is set twice"; return 1 ;;
        esac
        seen="${seen}${key} "
        case "$key" in
            ROLE) KB_ROLE="$val" ;;
            NODE_NAME) KB_NODE_NAME="$val" ;;
            DATA_DIR) KB_DATA_DIR="$val" ;;
            DESTINATION) KB_DESTINATION="$val" ;;
            MIN_RECIPIENTS) KB_MIN_RECIPIENTS="$val" ;;
            S3_OBJECT_LOCK_MODE) KB_LOCK_MODE="$val" ;;
            S3_OBJECT_LOCK_RETAIN_DAYS) KB_LOCK_DAYS="$val" ;;
        esac
    done < "$f"
    kb_config_check
}

# kb_recipients_read FILE MIN -- KB_RECIPIENTS, KB_NRECIPIENTS and
# KB_RECIPIENT_KIND (the age stanza type: X25519 or mlkem768x25519) from FILE:
# one native age key per line; blank lines, "#" lines and the spaces around a
# key are ignored. Refused (rc 1, KB_ERR): FILE missing, a symlink or
# unreadable, a line that is not such a key, post-quantum and X25519 keys in one
# file (age refuses to encrypt to both), a duplicate, fewer than MIN keys.
kb_recipients_read() {
    local f="$1" min="$2" line n=0 seen=" " re="$KB_RECIPIENT_RE" b32="$KB_BECH32_RE" kind
    KB_ERR=""
    KB_RECIPIENTS=()
    KB_NRECIPIENTS=0
    KB_RECIPIENT_KIND=""
    if [[ ! -f "$f" || -L "$f" || ! -r "$f" ]]; then
        KB_ERR="the recipients file ${f} is missing, a symlink or unreadable"
        return 1
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        if [[ -z "$line" || "$line" == \#* ]]; then
            continue
        fi
        if [[ "$line" =~ $re ]]; then
            kind="X25519"
        elif [[ "$line" == "$KB_RECIPIENT_PQ_PREFIX"* && ${#line} -eq $KB_RECIPIENT_PQ_LEN \
            && "${line#"$KB_RECIPIENT_PQ_PREFIX"}" =~ $b32 ]]; then
            kind="mlkem768x25519"
        else
            KB_ERR="line ${n} of ${f} is not a native age recipient (age1pq1 and 1952 characters, or age1 and 58); plugin and ssh recipients are not supported"
            return 1
        fi
        if [[ -n "$KB_RECIPIENT_KIND" && "$kind" != "$KB_RECIPIENT_KIND" ]]; then
            KB_ERR="line ${n} of ${f} mixes post-quantum (age1pq1...) and X25519 (age1...) recipients; age refuses to encrypt to both, so use one kind"
            return 1
        fi
        KB_RECIPIENT_KIND="$kind"
        case "$seen" in
            *" ${line} "*) KB_ERR="line ${n} of ${f} is a duplicate recipient"; return 1 ;;
        esac
        seen="${seen}${line} "
        KB_RECIPIENTS+=("$line")
        KB_NRECIPIENTS=$((KB_NRECIPIENTS + 1))
    done < "$f"
    if (( KB_NRECIPIENTS < min )); then
        KB_ERR="${f} has ${KB_NRECIPIENTS} recipient(s); the minimum is ${min}"
        return 1
    fi
    if (( KB_NRECIPIENTS > KB_MAX_RECIPIENTS )); then
        KB_ERR="${f} has ${KB_NRECIPIENTS} recipients; at most ${KB_MAX_RECIPIENTS} are supported"
        return 1
    fi
    return 0
}

# kb_role_check -- check the files of KB_ROLE and set KB_TAR_BASE and
# KB_TAR_MEMBERS (what tar archives, relative to the base). rc 0, or 1 with
# KB_ERR (see the header for the refusals).
kb_role_check() {
    local d="$KB_DATA_DIR" k bad root="${TN_ROOT_PREFIX:-}" g c
    KB_ERR=""
    KB_TAR_BASE=""
    KB_TAR_MEMBERS=()
    if [[ "$KB_ROLE" == gateway ]]; then
        g="${root}${KB_GATEWAY_DIR}"
        c="${root}${KB_CADDY_DATA_DIR}"
        if [[ -L "$g" || ! -d "$g" || -L "$g/gateway.meta" || ! -f "$g/gateway.meta" ]]; then
            KB_ERR="the gateway is not set up here: ${KB_GATEWAY_DIR}/gateway.meta is missing"
            return 1
        fi
        KB_TAR_BASE="${root}/"
        KB_TAR_MEMBERS=("${KB_GATEWAY_DIR#/}")
        if [[ -d "$c" && ! -L "$c" ]]; then
            KB_TAR_MEMBERS+=("${KB_CADDY_DATA_DIR#/}")
        fi
        return 0
    fi
    k="${d}/node-keys"
    if [[ -L "$k" ]]; then
        KB_ERR="${k} is a symlink; back up the real node-keys directory"
        return 1
    fi
    if [[ ! -d "$k" ]]; then
        KB_ERR="${k} is missing: there are no node keys to back up"
        return 1
    fi
    if [[ -e "$k/bls.key" || -L "$k/bls.key" ]]; then
        KB_ERR="${k}/bls.key is a cleartext BLS key; only a wrapped key (bls.kw) is backed up"
        return 1
    fi
    if [[ -L "$k/bls.kw" || ! -f "$k/bls.kw" ]]; then
        KB_ERR="${k}/bls.kw is missing: there is no wrapped BLS key to back up"
        return 1
    fi
    if ! bad="$(find "$k" ! -type d ! -type f -print -quit 2>/dev/null)"; then
        KB_ERR="${k} cannot be read"
        return 1
    fi
    if [[ -n "$bad" ]]; then
        KB_ERR="${bad} is not a regular file (a symlink, socket or device)"
        return 1
    fi
    KB_TAR_BASE="$d"
    KB_TAR_MEMBERS=(node-keys)
    if [[ -L "$d/node-info.yaml" ]] || { [[ -e "$d/node-info.yaml" ]] && [[ ! -f "$d/node-info.yaml" ]]; }; then
        KB_ERR="${d}/node-info.yaml is a symlink or not a regular file"
        return 1
    fi
    if [[ -f "$d/node-info.yaml" ]]; then
        KB_TAR_MEMBERS+=(node-info.yaml)
    fi
    return 0
}

# _kb_hash_each -- for each NUL-terminated path on stdin, "<sha256>  <path>".
_kb_hash_each() {
    local f h
    while IFS= read -r -d '' f; do
        h="$(kb_sha256 < "$f")" || return 1
        printf '%s  %s\n' "$h" "$f"
    done
}

# kb_inputs_hash [CONF] covers the role, node name, destination, Object Lock
# policy, the content of CONF (the rclone.conf the run uses, if any),
# recipients and every archived file. Returns 1 when a file cannot be read.
kb_inputs_hash() {
    local list conf=""
    list="$(cd "$KB_TAR_BASE" && find "${KB_TAR_MEMBERS[@]}" -type f -print0 | LC_ALL=C sort -z | _kb_hash_each)" || return 1
    if [[ -n "${1:-}" ]]; then
        conf="$(kb_sha256 < "$1")" || return 1
    fi
    {
        printf 'role=%s\nnode=%s\ndestination=%s\n' "$KB_ROLE" "$KB_NODE_NAME" "$KB_DESTINATION"
        printf 's3_object_lock_mode=%s\ns3_object_lock_days=%s\n' "$KB_LOCK_MODE" "$KB_LOCK_DAYS"
        printf 'rclone_conf=%s\n' "$conf"
        printf 'recipient=%s\n' "${KB_RECIPIENTS[@]}"
        printf '%s\n' "$list"
    } | kb_sha256
}

# kb_verify_header FILE N [KIND] -- rc 0 when FILE starts with an age v1 header
# holding exactly N stanzas of KIND (KB_RECIPIENT_KIND: X25519, the default, or
# mlkem768x25519), no other stanza, and the MAC line. The first 64 KiB hold the
# header of KB_MAX_RECIPIENTS post-quantum stanzas (about 1.6 KB each).
kb_verify_header() {
    LC_ALL=C awk -v want="$2" -v kind="${3:-X25519}" '
        NR == 1 { if ($0 != "age-encryption.org/v1") { exit } ; magic = 1; next }
        /^-> / { if ($2 == kind && NF == 3) x++; else other++; next }
        /^---/ { mac = ($1 == "---" && NF == 2); exit }
        END { exit (magic && mac && !other && x == want) ? 0 : 1 }
    ' < <(head -c 65536 "$1" 2>/dev/null)
}

# kb_pack OUTDIR AGE -- tar, gzip and encrypt the role's files to every
# recipient into OUTDIR, check the header, write the .sha256 and check it. Sets
# KB_ARCHIVE. rc 0; 2 a step failed (KB_ERR), nothing left in OUTDIR. Needs
# pipefail (kb_main sets it).
kb_pack() {
    local outdir="${1%/}" age="$2" ts rand name file r h got args
    KB_ERR=""
    KB_ARCHIVE=""
    ts="$(date -u +%Y%m%dT%H%M%SZ)"
    rand="$(od -An -N6 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
    if [[ ! "$rand" =~ ^[0-9a-f]{12}$ ]]; then
        KB_ERR="/dev/urandom cannot be read"
        return 2
    fi
    name="${KB_NODE_NAME}-${KB_ROLE}-${ts}-${rand}.tar.gz.age"
    file="${outdir}/${name}"
    args=()
    for r in "${KB_RECIPIENTS[@]}"; do
        args+=(-r "$r")
    done
    if ! (cd "$KB_TAR_BASE" && tar --create --gzip --numeric-owner --file - "${KB_TAR_MEMBERS[@]}") \
        | "$age" -e "${args[@]}" -o "$file"; then
        rm -f -- "$file"
        KB_ERR="tar or age failed; nothing was uploaded"
        return 2
    fi
    if ! kb_verify_header "$file" "$KB_NRECIPIENTS" "$KB_RECIPIENT_KIND"; then
        rm -f -- "$file"
        KB_ERR="the archive's age header is not one ${KB_RECIPIENT_KIND:-X25519} stanza per recipient and a MAC; nothing was uploaded"
        return 2
    fi
    h="$(kb_sha256 < "$file")" || h=""
    if [[ -z "$h" ]] || ! printf '%s  %s\n' "$h" "$name" > "${file}.sha256"; then
        rm -f -- "$file" "${file}.sha256"
        KB_ERR="the archive's checksum cannot be written"
        return 2
    fi
    got="$(kb_sha256 < "$file")" || got=""
    if [[ "$(cat "${file}.sha256" 2>/dev/null)" != "${got}  ${name}" ]]; then
        rm -f -- "$file" "${file}.sha256"
        KB_ERR="the archive changed after its checksum was taken"
        return 2
    fi
    KB_ARCHIVE="$file"
    return 0
}

# kb_pinned_tool NAME prints the installed executable's path or returns 1.
kb_pinned_tool() {
    local p="${TN_ROOT_PREFIX:-}${KB_BIN_DIR}/$1"
    if [[ -f "$p" && ! -L "$p" && -x "$p" ]]; then
        printf '%s\n' "$p"
        return 0
    fi
    return 1
}

# kb_dest_join DEST NAME -- DEST/NAME (no slash after a bare "remote:").
kb_dest_join() {
    case "$1" in
        *: | */) printf '%s%s\n' "$1" "$2" ;;
        *) printf '%s/%s\n' "$1" "$2" ;;
    esac
}

# kb_upload FILE RCLONE CONF -- rclone copyto FILE to KB_DESTINATION/<its name>
# with the write-only flags, CONF as the config ("" = in memory) and the lock
# flags when set. Returns rclone's exit code.
kb_upload() {
    local flags
    flags=(--config "$3" "${KB_RCLONE_WRITE_ONLY[@]}")
    if [[ -n "$KB_LOCK_MODE" ]]; then
        flags+=(--s3-object-lock-mode "$KB_LOCK_MODE" --s3-object-lock-retain-until-date "${KB_LOCK_DAYS}d")
    fi
    "$2" copyto "$1" "$(kb_dest_join "$KB_DESTINATION" "${1##*/}")" "${flags[@]}"
}

# kb_state_get KEY FILE -- the value of KEY in a KEY=value FILE; empty when absent.
kb_state_get() {
    local line
    [[ -f "$2" && ! -L "$2" ]] || return 0
    line="$(grep -m1 -E "^${1}=" "$2" 2>/dev/null)" || line=""
    printf '%s\n' "${line#*=}"
}

# kb_status_write DIR RESULT [ERROR] -- rewrite DIR/status (0644): RESULT and
# this run's time, the last good check and upload (kept from the last status
# when this run had none), and ERROR on one line. Never fails the run.
kb_status_write() {
    local dir="$1" result="$2" err="${3:-}" f now ok up arch
    f="${dir}/status"
    now="$(date -u +%s)"
    ok="$(kb_state_get last_ok "$f")"
    up="$(kb_state_get last_upload "$f")"
    arch="$(kb_state_get last_archive "$f")"
    case "$result" in
        uploaded) ok="$now"; up="$now"; arch="${KB_ARCHIVE##*/}" ;;
        unchanged) ok="$now" ;;
    esac
    err="$(printf '%s' "$err" | tr '\n\r' '  ')"
    if ! printf '%s\n' "version=${KEY_BACKUP_VERSION}" "role=${KB_ROLE}" "node=${KB_NODE_NAME}" \
            "result=${result}" "last_run=${now}" "last_ok=${ok}" "last_upload=${up}" \
            "last_archive=${arch}" "last_error=${err}" > "${f}.tmp" \
        || ! chmod 0644 "${f}.tmp" || ! mv -f "${f}.tmp" "$f"; then
        rm -f -- "${f}.tmp"
        kb_log 4 "the status file ${f} could not be written"
    fi
    return 0
}

# kb_run -- one backup run from the installed config (see the header).
kb_run() {
    local etc="${TN_ROOT_PREFIX:-}${KB_ETC_DIR}" state hash last age rclone conf f tmp up now period days
    state="${STATE_DIRECTORY:-${TN_ROOT_PREFIX:-}${KB_STATE_DIR}}"
    if [[ ! -d "$state" ]] && ! mkdir -p -- "$state"; then
        kb_log 3 "failed: the state dir ${state} cannot be made"
        return 2
    fi
    if ! kb_env_read "${etc}/backup.env" \
        || ! kb_recipients_read "${etc}/recipients" "$KB_MIN_RECIPIENTS" \
        || ! kb_role_check; then
        kb_log 3 "refused: ${KB_ERR}"
        kb_status_write "$state" refused "$KB_ERR"
        return 1
    fi
    if ! age="$(kb_pinned_tool age)" || ! rclone="$(kb_pinned_tool rclone)"; then
        KB_ERR="the pinned age or rclone executable is missing or unusable; run setup-backup.sh enable"
        kb_log 3 "failed: ${KB_ERR}"
        kb_status_write "$state" failed "$KB_ERR"
        return 2
    fi
    conf=""
    if [[ -f "${etc}/rclone.conf" ]]; then
        conf="${etc}/rclone.conf"
    fi
    if ! hash="$(kb_inputs_hash "$conf")" || [[ -z "$hash" ]]; then
        KB_ERR="the ${KB_ROLE} files${conf:+ or ${conf}} cannot be read"
        kb_log 3 "failed: ${KB_ERR}"
        kb_status_write "$state" failed "$KB_ERR"
        return 2
    fi
    last="$(cat "${state}/uploaded" 2>/dev/null)" || last=""
    if [[ "$hash" == "$last" ]]; then
        # A last upload that is missing, unreadable or in the future is due.
        up="$(kb_state_get last_upload "${state}/status")"
        now="$(date -u +%s)"
        period="$KB_REFRESH_DAYS"
        if [[ -n "$KB_LOCK_MODE" ]] && (( KB_LOCK_DAYS / 2 < period )); then
            period=$(( KB_LOCK_DAYS / 2 ))
            (( period >= 1 )) || period=1
        fi
        if [[ "$up" =~ ^[0-9]{1,12}$ && "$now" =~ ^[0-9]+$ ]] && (( 10#$up <= now )); then
            days=$(( (now - 10#$up) / 86400 ))
            if (( now - 10#$up < period * 86400 )); then
                kb_log 6 "unchanged since the last upload ($(kb_state_get last_archive "${state}/status")), which is ${days} days old"
                kb_status_write "$state" unchanged
                return 0
            fi
            kb_log 6 "the inputs are unchanged and the last upload is ${days} days old; uploading again (every ${period} days)"
        else
            kb_log 6 "the inputs are unchanged and the time of the last upload is missing or in the future; uploading again"
        fi
    fi
    tmp="${TMPDIR:-/tmp}"
    if ! KB_SCRATCH="$(mktemp -d "${tmp%/}/tn-key-backup.XXXXXXXX")"; then
        KB_ERR="a temp dir cannot be made in ${tmp}"
        kb_log 3 "failed: ${KB_ERR}"
        kb_status_write "$state" failed "$KB_ERR"
        return 2
    fi
    trap 'rm -rf -- "$KB_SCRATCH"' EXIT
    if ! kb_pack "$KB_SCRATCH" "$age"; then
        kb_log 3 "failed: ${KB_ERR}"
        kb_status_write "$state" failed "$KB_ERR"
        return 2
    fi
    for f in "$KB_ARCHIVE" "${KB_ARCHIVE}.sha256"; do
        if ! kb_upload "$f" "$rclone" "$conf"; then
            KB_ERR="the upload of ${f##*/} to ${KB_DESTINATION} failed (see the rclone lines above)"
            kb_log 3 "failed: ${KB_ERR}"
            kb_status_write "$state" failed "$KB_ERR"
            return 2
        fi
    done
    if ! printf '%s\n' "$hash" > "${state}/uploaded.tmp" || ! mv -f "${state}/uploaded.tmp" "${state}/uploaded"; then
        kb_log 4 "the upload worked but ${state}/uploaded could not be written; the next run uploads again"
    fi
    kb_log 6 "uploaded ${KB_ARCHIVE##*/} and its .sha256 to ${KB_DESTINATION}"
    kb_status_write "$state" uploaded
    return 0
}

# kb_pack_cmd ARGS -- the pack mode (see the header).
kb_pack_cmd() {
    local out="" rfile="" a
    KB_ROLE=""
    KB_NODE_NAME=""
    KB_DATA_DIR=""
    KB_MIN_RECIPIENTS=""
    KB_DESTINATION=""
    KB_LOCK_MODE=""
    KB_LOCK_DAYS=""
    while [[ $# -gt 0 ]]; do
        a="$1"
        case "$a" in
            --role|--node-name|--data-dir|--recipients-file|--output-dir|--min-recipients)
                if [[ $# -lt 2 ]]; then
                    kb_log 3 "refused: ${a} needs a value"
                    return 1
                fi
                case "$a" in
                    --role) KB_ROLE="$2" ;;
                    --node-name) KB_NODE_NAME="$2" ;;
                    --data-dir) KB_DATA_DIR="$2" ;;
                    --recipients-file) rfile="$2" ;;
                    --output-dir) out="$2" ;;
                    --min-recipients) KB_MIN_RECIPIENTS="$2" ;;
                esac
                shift 2
                ;;
            *)
                kb_log 3 "refused: unknown option ${a}"
                return 1
                ;;
        esac
    done
    if ! kb_config_check pack; then
        kb_log 3 "refused: ${KB_ERR}"
        return 1
    fi
    if [[ -z "$out" || -L "$out" || ! -d "$out" ]]; then
        kb_log 3 "refused: --output-dir must name an existing directory (not a symlink)"
        return 1
    fi
    if ! kb_recipients_read "$rfile" "$KB_MIN_RECIPIENTS" || ! kb_role_check; then
        kb_log 3 "refused: ${KB_ERR}"
        return 1
    fi
    if ! KB_AGE="$(kb_pinned_tool age || command -v age 2>/dev/null)"; then
        kb_log 3 "failed: age is not installed"
        return 2
    fi
    if ! kb_pack "$out" "$KB_AGE"; then
        kb_log 3 "failed: ${KB_ERR}"
        return 2
    fi
    printf '%s\n' "$KB_ARCHIVE"
    return 0
}

kb_usage() {
    printf '%s\n' \
        "usage: tn-key-backup run" \
        "       tn-key-backup pack --role validator|observer|gateway --node-name NAME" \
        "                          --data-dir DIR --recipients-file FILE --output-dir DIR" \
        "                          [--min-recipients N]"
}

kb_main() {
    local cmd="${1:-}"
    set -u
    set -o pipefail
    umask 077
    [[ $# -eq 0 ]] || shift
    case "$cmd" in
        run)
            if [[ $# -ne 0 ]]; then
                kb_usage >&2
                return 1
            fi
            kb_run
            ;;
        pack) kb_pack_cmd "$@" ;;
        -h|--help|help) kb_usage ;;
        *)
            kb_usage >&2
            return 1
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    kb_main "$@"
    exit $?
fi
