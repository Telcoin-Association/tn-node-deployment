#!/usr/bin/env bash
# =============================================================================
# lib/backup.sh -- encrypted key backups: this host encrypts its own keys to the
# operator's age recipients and uploads them, with its own write-only identity,
# to a destination the operator names. Telcoin is not a recipient and no
# default recipient exists.
#
# Sourced by setup-backup.sh after lib/common.sh (not by common.sh itself), so
# it works on a host that setup-node.sh never touched: it reads no .node-meta.
# Function definitions and plain variables only; no top-level side effects
# beyond sourcing lib/tn-key-backup.sh (the runner, whose kb_* checks it
# shares). setup-backup.sh holds the update lock around bk_apply and
# bk_disable.
#
# What an enable installs, every file root-owned and written through the
# primitives of lib/common.sh:
#   /usr/local/lib/telcoin/backup/bin/age      root 0755: age, pinned (BK_AGE_*)
#   /usr/local/lib/telcoin/backup/bin/rclone   root 0755: rclone, pinned (BK_RCLONE_*)
#   /usr/local/lib/telcoin/backup/pins         root 0644: per tool, the version,
#                                              archive name and sha256, and the
#                                              installed binary's sha256
#   /usr/local/libexec/telcoin/tn-key-backup   root 0755: lib/tn-key-backup.sh
#   /etc/telcoin/backup/backup.env             root 0644: ROLE NODE_NAME DATA_DIR
#                                              DESTINATION MIN_RECIPIENTS [S3_OBJECT_LOCK_*]
#   /etc/telcoin/backup/recipients             root 0644: the age public keys
#   /etc/systemd/system/telcoin-key-backup.service   oneshot, root, read-only
#   /etc/systemd/system/telcoin-key-backup.path      the role's files and the config
#   /etc/systemd/system/telcoin-key-backup.timer     daily, randomized, persistent
# The service keeps its state in /var/lib/telcoin-key-backup (StateDirectory=).
# An operator may add /etc/telcoin/backup/rclone.conf (root 0600) for a remote
# that needs a stored credential; nothing here writes or removes it.
#
# age and rclone come from their upstream GitHub releases, linux amd64 or arm64,
# and are installed only when the archive's sha256 equals the pin below and the
# binary reports the pinned version. A pin moves only in a reviewed change.
#
# A host backs up one role. Paths are under ${TN_ROOT_PREFIX:-} so the fixture
# tests can point them at a private tree; the unit texts always name the real
# paths. bash 3.2 safe.
# =============================================================================

# Version (tracked by update-scripts.sh). Plain, not readonly, so a second
# source cannot trip on a readonly redefinition.
# shellcheck disable=SC2034  # read by update-scripts.sh
BACKUP_VERSION="1.1.1"

__BACKUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

if [[ -f "${__BACKUP_DIR}/tn-key-backup.sh" ]]; then
    # shellcheck source=lib/tn-key-backup.sh
    source "${__BACKUP_DIR}/tn-key-backup.sh"
fi

# The pinned tools: the sha256 of each release archive as published upstream
# (rclone's SHA256SUMS; age's release assets), checked before anything is
# unpacked.
BK_AGE_VERSION="v1.4.0"
BK_AGE_SHA256_AMD64="63d2f666efd5456eff86c956449ecb322f2b6eb6c5a5af4714ebb318650867cd"
BK_AGE_SHA256_ARM64="2d6f8a8c3eb30f365103993601a71fce71e57eeccf6a4c43c42192f899eab436"
BK_RCLONE_VERSION="v1.76.0"
BK_RCLONE_SHA256_AMD64="b00f00b3266c3764413afe599d3ec316f6f43b3e0ea8a0bc1d186d2133e46df7"
BK_RCLONE_SHA256_ARM64="ee169016675e23a69d77240565133ff7dbc9b33d16fa8f7053d4af39f1eaeb78"
BK_AGE_URL="https://github.com/FiloSottile/age/releases/download"
BK_RCLONE_URL="https://github.com/rclone/rclone/releases/download"

# The real paths (the unit texts use these; bk_p adds the prefix).
BK_LIB_DIR="/usr/local/lib/telcoin/backup"
BK_RUNNER="/usr/local/libexec/telcoin/tn-key-backup"
BK_SERVICE="telcoin-key-backup.service"
BK_PATH_UNIT="telcoin-key-backup.path"
BK_TIMER="telcoin-key-backup.timer"

# Results for the caller.
BK_ERR=""
BK_ARCH=""
BK_RECIPIENTS_FILE=""
# bk_disable: the warning about a tree it kept because the archives are in it.
BK_KEPT=""
# The download dir of bk_deps_install while it exists; setup-backup.sh removes
# it on exit (bk_work_remove), also after a signal.
BK_WORK=""

bk_p() { printf '%s\n' "${TN_ROOT_PREFIX:-}$1"; }

_bk_is_root() {
    [[ "$(id -u 2>/dev/null)" == "0" ]]
}

# bk_arch -- BK_ARCH (amd64 or arm64) from uname -m. rc 1 with BK_ERR otherwise.
bk_arch() {
    local m
    m="$(uname -m 2>/dev/null)" || m=""
    case "$m" in
        x86_64|amd64) BK_ARCH=amd64 ;;
        aarch64|arm64) BK_ARCH=arm64 ;;
        *)
            BK_ERR="this CPU (${m:-unknown}) is not supported: age and rclone are pinned for amd64 and arm64 only"
            return 1
            ;;
    esac
    return 0
}

# _bk_env_value KEY -- KEY's value in the installed backup.env; empty when absent.
_bk_env_value() {
    kb_state_get "$1" "$(bk_p "$KB_ETC_DIR")/backup.env"
}

# bk_server_room DEST -- rc 0 when DEST is a kind of storage this host can
# usually read and delete from (a local or mounted path, a file server, or a
# named rclone.conf remote of such a type).
bk_server_room() {
    local d="$1" name conf
    case "$d" in
        /* | :local:* | :local,* | :sftp:* | :sftp,* | :smb:* | :smb,* | :ftp:* | :ftp,* | :webdav:* | :webdav,*)
            return 0 ;;
        :*) return 1 ;;
    esac
    [[ "$d" == *:* ]] || return 1
    name="${d%%:*}"
    conf="$(bk_p "$KB_ETC_DIR")/rclone.conf"
    [[ -r "$conf" ]] || return 1
    awk -v want="[$name]" '
        $0 == want { inside = 1; next }
        /^\[/ { inside = 0 }
        inside && $1 == "type" && $2 == "=" && $3 ~ /^(local|sftp|smb|ftp|webdav)$/ { found = 1 }
        END { exit found ? 0 : 1 }
    ' "$conf" 2>/dev/null
}

# bk_local_dir DEST -- print the directory of a local destination (an absolute
# path or a :local: path) with repeated and trailing slashes removed; rc 1 when
# DEST is not one. A named remote of type local is not seen here (bk_conf_local).
bk_local_dir() {
    local d
    case "$1" in
        /*) d="$1" ;;
        :local:* | :local,*) d="${1#:local}"; d="${d#*:}" ;;
        *) return 1 ;;
    esac
    d="$(printf '%s' "$d" | tr -s /)"
    while [[ "$d" == */ && "$d" != / ]]; do d="${d%/}"; done
    printf '%s\n' "$d"
}

# bk_conf_local DEST -- rc 0 when DEST names a remote whose section in
# rclone.conf has type = local, or type = alias with a remote that is a local
# path (/... or :local:...).
bk_conf_local() {
    local name conf
    case "$1" in
        :* | /*) return 1 ;;
        *:*) name="${1%%:*}" ;;
        *) return 1 ;;
    esac
    conf="$(bk_p "$KB_ETC_DIR")/rclone.conf"
    [[ -r "$conf" ]] || return 1
    awk -v want="[$name]" '
        { l = $0; gsub(/[ \t\r]/, "", l) }
        l == want { inside = 1; next }
        l ~ /^\[/ { inside = 0 }
        inside && l ~ /^type=/ { type = substr(l, 6) }
        inside && l ~ /^remote=/ { remote = substr(l, 8) }
        END { exit (type == "local" || (type == "alias" && remote ~ /^(\/|:local[:,])/)) ? 0 : 1 }
    ' "$conf" 2>/dev/null
}

# _bk_realpath PATH -- print the absolute PATH with every symlink in it
# resolved: its deepest part that exists as a directory goes through cd -P and
# pwd -P (shell builtins, so it needs no GNU realpath), and the missing rest is
# added as written. Repeated slashes are squeezed in what it prints too: after
# a symlink to /, bash's pwd -P prints a leading //, which no prefix test
# matches. rc 1, nothing printed, when PATH is not absolute or has a . or ..
# part, when a part of the missing rest exists (a file, or a symlink that leads
# nowhere), or when a directory cannot be entered.
_bk_realpath() {
    local p="$1" rest="" base
    [[ "$p" == /* ]] || return 1
    case "/${p}/" in
        */./* | */../*) return 1 ;;
    esac
    p="$(printf '%s' "$p" | tr -s /)"
    while [[ "$p" == */ && "$p" != / ]]; do p="${p%/}"; done
    while [[ ! -d "$p" ]]; do
        [[ ! -e "$p" && ! -L "$p" ]] || return 1
        rest="/${p##*/}${rest}"
        p="${p%/*}"
        [[ -n "$p" ]] || p=/
    done
    base="$(cd -P -- "$p" 2>/dev/null && pwd -P)" || return 1
    [[ "$base" == /* ]] || return 1
    p="$(printf '%s' "${base}${rest}" | tr -s /)"
    while [[ "$p" == */ && "$p" != / ]]; do p="${p%/}"; done
    printf '%s\n' "${p:-/}"
}

# bk_resolve DIR -- the absolute DIR as the file system resolves it
# (_bk_realpath), looked up under TN_ROOT_PREFIX like every path here and
# printed without it (a symlink that leads out of the prefix prints the real
# path it reaches). rc 1 when it cannot be resolved.
bk_resolve() {
    local r pre
    r="$(_bk_realpath "$(bk_p "$1")")" || return 1
    if [[ -n "${TN_ROOT_PREFIX:-}" ]]; then
        pre="$(_bk_realpath "$TN_ROOT_PREFIX")" || return 1
        pre="${pre%/}"
        if [[ -n "$pre" && "$r" == "$pre" ]]; then
            r=/
        elif [[ -n "$pre" && "$r" == "$pre"/* ]]; then
            r="${r#"$pre"}"
        fi
    fi
    printf '%s\n' "$r"
}

# bk_dest_tree DEST [TREE...] -- rc 0 and print TREE when the local destination
# DEST (bk_local_dir) is TREE or lies inside it, with the symlinks on both sides
# followed (bk_resolve). rc 1 when DEST is not a local path or lies in none of
# them; rc 2 when DEST cannot be resolved, or lies in no tree that can and a
# tree cannot (the first such tree printed), which bk_precheck takes as inside
# and refuses. bk_disable asks it only to word the warning about a directory it
# keeps.
#
# The trees default to every directory the node scripts own and remove, or
# remove files from: the backup's state and lib dirs (setup-backup.sh disable
# removes the files it put there, and remove-node.sh runs it), the backup's
# data dir and the default one, and the directories remove-node.sh removes
# (remove_leftovers, remove_shared_components, remove_node_host_files,
# _rm_p2p_allow, remove_alerts, remove_testnet_addons, remove_ui_components).
# A directory remove-node.sh starts to remove joins this list.
bk_dest_tree() {
    local dir real t tp bad=""
    dir="$(bk_local_dir "$1")" || return 1
    shift
    if [[ $# -eq 0 ]]; then
        set -- "$KB_STATE_DIR" "$BK_LIB_DIR" "${KB_DATA_DIR:-$KB_DEFAULT_DATA_DIR}" "$KB_DEFAULT_DATA_DIR" \
            /etc/telcoin /usr/local/libexec/telcoin /opt/telcoin /opt/telcoin-source /var/log/telcoin \
            /var/backups/telcoin /var/lib/telcoin-staging /var/lib/tn-build /var/lib/telcoin-p2p-allow \
            /var/lib/telcoin-p2p-committee /var/lib/private/telcoin-heartbeat /var/lib/telcoin-heartbeat \
            /var/lib/telcoin-alloy /etc/wgvpn /opt/telcoin-ui /opt/telcoin-ui-venv /opt/telcoin-ui-update \
            /etc/telcoin-ui /var/lib/telcoin-ui
    fi
    real="$(bk_resolve "$dir")" || return 2
    for t in "$@"; do
        if ! tp="$(bk_resolve "$t")"; then
            [[ -n "$bad" ]] || bad="$t"
            continue
        fi
        if [[ "${real%/}/" == "${tp%/}/"* ]]; then
            printf '%s\n' "$t"
            return 0
        fi
    done
    if [[ -n "$bad" ]]; then
        printf '%s\n' "$bad"
        return 2
    fi
    return 1
}

# _bk_dest_unseen DIR -- why the backup service cannot use the local directory
# DIR, as a clause that follows "DESTINATION <dir> is"; rc 1 when it can.
_bk_dest_unseen() {
    case "$1" in
        /tmp | /tmp/* | /var/tmp | /var/tmp/*)
            printf '%s\n' "under /tmp or /var/tmp, which the backup service sees as its own empty directory, removed after each run (PrivateTmp=yes)" ;;
        /home | /home/* | /root | /root/* | /run/user | /run/user/*)
            printf '%s\n' "under /home, /root or /run/user, which the backup service cannot see (ProtectHome=yes)" ;;
        *) return 1 ;;
    esac
}

BK_SERVER_ROOM_WARNING="this destination (a local path or a file server) can be read and deleted from this host, so whoever takes over the host can remove its backups. Prefer an S3-compatible store with Object Lock and a write-only key (docs/key-backup.md)."

# --- environment detection (setup-backup.sh detect and enable only) -----------
#
# Guidance, never a choice: detect reports where this host runs and which
# identity it has, so the operator can pick a destination and give that
# identity write access; enable warns when a destination that signs in with
# the host's identity (env_auth) cannot work here. Nothing is chosen from it,
# and the runner never probes. Only the link-local metadata address is asked,
# with no proxy, 1 s to connect and 2 s in all per request:
#   AWS    an IMDSv2 token (PUT), then the instance role's name from the
#          iam/security-credentials/ listing. The role's credentials are never
#          requested, and the token never reaches an argv or the output.
#   GCP    the instance id, then the default service account's email and its
#          access scopes (Metadata-Flavor: Google).
#   Azure  the instance's azEnvironment (Metadata: true). Azure has no
#          documented way to see a managed identity without requesting a
#          token, so the identity is reported as not checked.
# Results: BK_DETECT_ENV (aws, gcp, azure or none), BK_DETECT_ID (the role, the
# service account, or empty), BK_DETECT_ID_STATE (found, missing or unknown),
# BK_DETECT_SCOPES (GCP, short names) and BK_DETECT_PROBLEM (what blocks a
# host-identity upload here, or empty).
BK_MD="http://169.254.169.254"
BK_DETECT_ENV=""
BK_DETECT_ID=""
BK_DETECT_ID_STATE=""
BK_DETECT_SCOPES=""
BK_DETECT_PROBLEM=""

# _bk_md ARGS... -- one metadata request; the body on stdout, curl's rc.
_bk_md() {
    curl -q -sf --noproxy '*' --proto '=http' --connect-timeout 1 --max-time 2 \
        --max-filesize 65536 "$@" 2>/dev/null
}

# _bk_detect_aws -- rc 1 when no IMDSv2 token comes back (not AWS).
_bk_detect_aws() {
    local tok out="" rc=0 nl=$'\n'
    tok="$(_bk_md -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' "${BK_MD}/latest/api/token")" || return 1
    # (No {1,512}: macOS regcomp allows at most 255 repeats.)
    [[ ${#tok} -le 512 && "$tok" =~ ^[A-Za-z0-9+/=_-]+$ ]] || return 1
    BK_DETECT_ENV=aws
    # The token goes through -K: /proc/<pid>/cmdline is world-readable.
    out="$(_bk_md -K <(printf 'header = "X-aws-ec2-metadata-token: %s"\n' "$tok") \
        "${BK_MD}/latest/meta-data/iam/security-credentials/")" || rc=$?
    tok=""
    out="${out%%"$nl"*}"
    if [[ $rc -eq 0 && "$out" =~ ^[A-Za-z0-9+=,.@_-]{1,128}$ ]]; then
        BK_DETECT_ID="$out"
        BK_DETECT_ID_STATE=found
    elif [[ $rc -eq 22 ]]; then
        BK_DETECT_ID_STATE=missing
        BK_DETECT_PROBLEM="no instance role is attached to this instance"
    fi
    return 0
}

# _bk_detect_gcp -- rc 1 when the GCP metadata server does not answer.
_bk_detect_gcp() {
    local out="" rc=0 s w=0 sa="${BK_MD}/computeMetadata/v1/instance/service-accounts/default"
    _bk_md -H 'Metadata-Flavor: Google' "${BK_MD}/computeMetadata/v1/instance/id" > /dev/null || return 1
    BK_DETECT_ENV=gcp
    out="$(_bk_md -H 'Metadata-Flavor: Google' "${sa}/email")" || rc=$?
    if [[ $rc -eq 22 ]]; then
        BK_DETECT_ID_STATE=missing
        BK_DETECT_PROBLEM="no service account is attached to this VM"
        return 0
    fi
    [[ $rc -eq 0 && "$out" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$ ]] || return 0
    BK_DETECT_ID="$out"
    BK_DETECT_ID_STATE=found
    out="$(_bk_md -H 'Metadata-Flavor: Google' "${sa}/scopes")" || return 0
    while IFS= read -r s; do
        [[ "$s" =~ ^https://www\.googleapis\.com/auth/[a-z0-9._-]+$ ]] || continue
        s="${s#https://www.googleapis.com/auth/}"
        BK_DETECT_SCOPES="${BK_DETECT_SCOPES:+${BK_DETECT_SCOPES} }${s}"
        case "$s" in
            cloud-platform|devstorage.read_write|devstorage.full_control) w=1 ;;
        esac
    done <<< "$out"
    if [[ $w -eq 0 ]]; then
        BK_DETECT_PROBLEM="the VM's access scopes do not allow writes to Cloud Storage (it needs cloud-platform or devstorage.read_write)"
    fi
    return 0
}

# _bk_detect_azure -- rc 1 when Azure IMDS does not answer.
_bk_detect_azure() {
    _bk_md -H 'Metadata: true' \
        "${BK_MD}/metadata/instance/compute/azEnvironment?api-version=2021-02-01&format=text" > /dev/null || return 1
    BK_DETECT_ENV=azure
    BK_DETECT_ID_STATE=unknown
    return 0
}

# bk_detect -- probe the metadata address (AWS, then GCP, then Azure) and set
# the BK_DETECT_* results. rc 0, or 2 with BK_ERR when curl is missing.
bk_detect() {
    BK_DETECT_ENV=none
    BK_DETECT_ID=""
    BK_DETECT_ID_STATE=unknown
    BK_DETECT_SCOPES=""
    BK_DETECT_PROBLEM=""
    if ! command -v curl > /dev/null 2>&1; then
        BK_ERR="curl is not installed; detect needs it to ask the cloud metadata service"
        return 2
    fi
    _bk_detect_aws || _bk_detect_gcp || _bk_detect_azure || true
    return 0
}

# bk_env_label ENV -- the cloud's name for messages.
bk_env_label() {
    case "$1" in
        aws) printf 'AWS\n' ;;
        gcp) printf 'Google Cloud\n' ;;
        azure) printf 'Azure\n' ;;
        *) printf 'a server room or another cloud\n' ;;
    esac
}

# bk_doc_section ENV -- where docs/key-backup.md sets that environment up.
bk_doc_section() {
    case "$1" in
        aws|azure) printf 'docs/key-backup.md, "%s"\n' "$(bk_env_label "$1")" ;;
        gcp) printf 'docs/key-backup.md, "Google Cloud"\n' ;;
        *) printf 'docs/key-backup.md, "Server room or another cloud"\n' ;;
    esac
}

# bk_dest_template ENV NODE -- a destination for ENV with placeholders; NODE
# (default <node-name>) is the last path element.
bk_dest_template() {
    local n="${2:-<node-name>}"
    case "$1" in
        aws) printf ':s3,env_auth,provider=AWS,region=<region>:<bucket>/%s\n' "$n" ;;
        gcp) printf ':gcs,env_auth,bucket_policy_only=true:<bucket>/%s\n' "$n" ;;
        azure) printf ':azureblob,env_auth,account=<storage-account>:<container>/%s\n' "$n" ;;
        *) printf '<remote>:<bucket>/%s\n' "$n" ;;
    esac
}

# bk_detect_report [NODE] -- print what bk_detect found and what to do with it.
bk_detect_report() {
    local env="$BK_DETECT_ENV" id
    case "$env" in
        aws) printf 'Environment:  aws (the EC2 instance metadata service answered)\n' ;;
        gcp) printf 'Environment:  gcp (the Compute Engine metadata server answered)\n' ;;
        azure) printf 'Environment:  azure (the Azure Instance Metadata Service answered)\n' ;;
        *) printf 'Environment:  none (no cloud metadata service answered: a server room, another cloud, or metadata access is off)\n' ;;
    esac
    case "${env}:${BK_DETECT_ID_STATE}" in
        aws:found) id="instance role ${BK_DETECT_ID}" ;;
        gcp:found) id="service account ${BK_DETECT_ID}" ;;
        aws:missing) id="none: no instance role is attached to this instance" ;;
        gcp:missing) id="none: no service account is attached to this VM" ;;
        azure:*) id="not checked: Azure offers no way to see a managed identity without requesting a token; check the VM's Identity page" ;;
        none:*) id="none (the credential of a server-room store lives in /etc/telcoin/backup/rclone.conf)" ;;
        *) id="unknown: the metadata service did not say" ;;
    esac
    printf 'Identity:     %s\n' "$id"
    if [[ "$env" == gcp && -n "$BK_DETECT_SCOPES" ]]; then
        printf 'Scopes:       %s\n' "$BK_DETECT_SCOPES"
    fi
    printf 'Destination:  %s\n' "$(bk_dest_template "$env" "${1:-}")"
    if [[ "$env" == none ]]; then
        printf '              where <remote> is an S3-compatible store with Object Lock and a write-only\n'
        printf '              key, set up in /etc/telcoin/backup/rclone.conf (root 0600). A local path or\n'
        printf '              SFTP also works, with a warning: this host could delete those backups.\n'
    fi
    printf 'Permissions:  %s\n' "$(bk_doc_section "$env")"
    if [[ -n "$BK_DETECT_PROBLEM" ]]; then
        printf 'Problem:      %s\n' "$BK_DETECT_PROBLEM"
    fi
}

# bk_dest_cloud DEST -- the cloud whose host identity DEST signs in with: aws,
# gcp or azure for an rclone connection string with env_auth (s3 only with
# provider AWS or no provider); nothing for anything else.
bk_dest_cloud() {
    local spec backend p i env_auth=0 provider=""
    local -a parts
    [[ "$1" == :* ]] || return 0
    spec="${1#:}"
    spec="$(printf '%s' "${spec%%:*}" | tr '[:upper:]' '[:lower:]')"
    IFS=, read -r -a parts <<< "$spec"
    [[ ${#parts[@]} -gt 0 ]] || return 0
    backend="${parts[0]}"
    for ((i = 1; i < ${#parts[@]}; i++)); do
        p="${parts[$i]}"
        case "$p" in
            env_auth|env_auth=true) env_auth=1 ;;
            env_auth=*) env_auth=0 ;;
            provider=*) provider="${p#provider=}" ;;
        esac
    done
    [[ $env_auth -eq 1 ]] || return 0
    case "$backend" in
        s3) if [[ -z "$provider" || "$provider" == aws ]]; then printf 'aws\n'; fi ;;
        gcs) printf 'gcp\n' ;;
        azureblob) printf 'azure\n' ;;
    esac
    return 0
}

# bk_dest_mismatch WANT -- after bk_detect: why a destination that signs in
# with WANT's host identity cannot work here, or nothing.
bk_dest_mismatch() {
    local want="$1"
    if [[ "$BK_DETECT_ENV" == none ]]; then
        printf 'no cloud metadata service answered on this host\n'
    elif [[ "$BK_DETECT_ENV" != "$want" ]]; then
        printf 'this host runs on %s\n' "$(bk_env_label "$BK_DETECT_ENV")"
    elif [[ -n "$BK_DETECT_PROBLEM" ]]; then
        printf '%s\n' "$BK_DETECT_PROBLEM"
    fi
    return 0
}

# bk_precheck RECIPIENTS_FILE -- check everything enable needs before it changes
# anything: the KB_* settings the caller set (kb_config_check), the recipient
# list (kb_recipients_read), the role's files (kb_role_check), a local
# destination the service can write, the CPU (bk_arch) and that no other role is
# enabled here. rc 0 (BK_RECIPIENTS_FILE names the file read), or 1 with BK_ERR.
bk_precheck() {
    local have dir real tree why rc=0 use
    BK_ERR=""
    if ! kb_config_check || ! kb_recipients_read "$1" "$KB_MIN_RECIPIENTS" || ! kb_role_check; then
        BK_ERR="$KB_ERR"
        return 1
    fi
    BK_RECIPIENTS_FILE="$1"
    use="use a directory such as /mnt/backups/${KB_NODE_NAME}"
    # The service sees /tmp and /var/tmp as its own empty directories, removed
    # after each run (PrivateTmp=yes), and /home, /root and /run/user not at all
    # (ProtectHome=yes); it may write only the directory of a local destination.
    # A directory of the node scripts (bk_dest_tree) is no place for archives:
    # remove-node.sh deletes some with everything in them, and disable keeps its
    # own directories only by leaving them behind. The path is checked as
    # written and as the file system resolves it (repeated slashes squeezed),
    # so a symlink cannot lead around a check.
    if dir="$(bk_local_dir "$KB_DESTINATION")"; then
        case "$dir" in
            /) BK_ERR="DESTINATION / would let the backup service write to the whole file system; ${use}" ;;
            */./* | */. | */../* | */..) BK_ERR="a local DESTINATION must be an absolute path without . or .. parts: ${dir}" ;;
            /*) ;;
            *) BK_ERR="a local DESTINATION must be an absolute path without . or .. parts: ${dir:-(empty)}" ;;
        esac
        if [[ -z "$BK_ERR" ]] && why="$(_bk_dest_unseen "$dir")"; then
            BK_ERR="DESTINATION ${dir} is ${why}; ${use}"
        elif [[ -z "$BK_ERR" ]] && ! real="$(bk_resolve "$dir")"; then
            BK_ERR="DESTINATION ${dir} cannot be resolved: a part of it is a file or a broken symlink, or cannot be entered; ${use}"
        elif [[ -z "$BK_ERR" ]]; then
            tree="$(bk_dest_tree "$dir")" || rc=$?
            if [[ $rc -eq 0 ]]; then
                why=""
                [[ "$real" == "$dir" ]] || why=" resolves to ${real} and"
                BK_ERR="DESTINATION ${dir}${why} would put the archives in ${tree}, which belongs to the node scripts: remove-node.sh or setup-backup.sh disable removes it or files in it; ${use}"
            elif [[ $rc -eq 2 && -n "$tree" ]]; then
                BK_ERR="DESTINATION ${dir} cannot be checked against ${tree}, which belongs to the node scripts, because ${tree} cannot be resolved: a part of it is a file or a broken symlink, or cannot be entered; ${use}"
            elif [[ $rc -eq 2 ]]; then
                BK_ERR="DESTINATION ${dir} cannot be resolved: a part of it is a file or a broken symlink, or cannot be entered; ${use}"
            elif [[ "$real" == / ]]; then
                BK_ERR="DESTINATION ${dir} resolves to /, which would let the backup service write to the whole file system; ${use}"
            elif why="$(_bk_dest_unseen "$real")"; then
                BK_ERR="DESTINATION ${dir} resolves to ${real}, ${why}; ${use}"
            fi
        fi
        [[ -z "$BK_ERR" ]] || return 1
    elif bk_conf_local "$KB_DESTINATION"; then
        BK_ERR="DESTINATION ${KB_DESTINATION} names a remote in ${KB_ETC_DIR}/rclone.conf that writes to a local path, and the backup service may write only to a path given as the destination itself; give the path itself as --destination, such as /mnt/backups/${KB_NODE_NAME}"
        return 1
    fi
    bk_arch || return 1
    have="$(_bk_env_value ROLE)"
    if [[ -n "$have" && "$have" != "$KB_ROLE" ]]; then
        BK_ERR="backups are enabled here for the ${have} role, and a host backs up one role; run setup-backup.sh disable first to switch to ${KB_ROLE}"
        return 1
    fi
    return 0
}

# _bk_same FILE MODE TEXT -- rc 0 when FILE is a regular file with MODE holding TEXT.
_bk_same() {
    local m
    [[ -f "$1" && ! -L "$1" ]] || return 1
    m="$(stat -c %a -- "$1" 2>/dev/null)" || return 1
    [[ "$m" == "${2#0}" ]] || return 1
    [[ "$(cat -- "$1" 2>/dev/null)" == "$3" ]]
}

# _bk_write FILE MODE TEXT -- write TEXT to FILE (root, MODE) unless it holds it
# already. rc of tn_write_root_file; BK_WROTE=1 when it wrote.
_bk_write() {
    BK_WROTE=0
    _bk_same "$1" "$2" "$3" && return 0
    BK_WROTE=1
    tn_write_root_file "$1" "$2" <<< "$3"
}

# bk_fetch URL OUT -- download URL to OUT over https only.
bk_fetch() {
    curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --connect-timeout 20 --max-time 900 -o "$2" "$1"
}

# _bk_pins_expected -- per tool, the name, version, archive and archive sha256
# (the start of each pins line) for BK_ARCH.
_bk_pins_expected() {
    local a="$BK_ARCH" as rs
    if [[ "$a" == arm64 ]]; then
        as="$BK_AGE_SHA256_ARM64"
        rs="$BK_RCLONE_SHA256_ARM64"
    else
        as="$BK_AGE_SHA256_AMD64"
        rs="$BK_RCLONE_SHA256_AMD64"
    fi
    printf '%s\n' "age ${BK_AGE_VERSION} age-${BK_AGE_VERSION}-linux-${a}.tar.gz ${as}" \
        "rclone ${BK_RCLONE_VERSION} rclone-${BK_RCLONE_VERSION}-linux-${a}.zip ${rs}"
}

# bk_deps_ok -- rc 0 when the pins file matches the pins for BK_ARCH and each
# installed binary still has the sha256 it was installed with.
bk_deps_ok() {
    local pins bin line want tool sha
    pins="$(bk_p "$BK_LIB_DIR")/pins"
    bin="$(bk_p "$KB_BIN_DIR")"
    [[ -f "$pins" && ! -L "$pins" ]] || return 1
    [[ "$(cut -d' ' -f1-4 < "$pins" 2>/dev/null)" == "$(_bk_pins_expected)" ]] || return 1
    while IFS= read -r line; do
        tool="${line%% *}"
        want="${line##* }"
        [[ -f "$bin/$tool" && ! -L "$bin/$tool" && -x "$bin/$tool" ]] || return 1
        sha="$(kb_sha256 < "$bin/$tool")" || return 1
        [[ "$sha" == "$want" ]] || return 1
    done < "$pins"
    return 0
}

# bk_work_remove -- remove BK_WORK when it is set.
bk_work_remove() {
    if [[ -n "$BK_WORK" ]]; then
        rm -rf -- "$BK_WORK"
        BK_WORK=""
    fi
}

# _bk_owned KIND NAME -- the files the scripts write in BK_LIB_DIR (KIND lib),
# in its bin dir (bin), in a download dir of bk_deps_install (deps) and in the
# state dir (state), by name: prints "file", or "bin" or "deps" for a directory
# of ours of that KIND; rc 1 for a name that is not ours. bk_disable removes
# only these, so any other file keeps its directory in place. The list: pins and
# the temp file tn_write_root_file writes it through (.tn.XXXXXX); bin/age and
# bin/rclone with the temp files of tn_install_root_binary (<name>.new.<pid>);
# the download dirs (deps.XXXXXXXX, mktemp -d) with the two archives and the two
# binaries unpacked from them; the runner's status and uploaded and their .tmp
# files (lib/tn-key-backup.sh: kb_status_write, kb_run; its scratch dir is in
# TMPDIR). A file newly written in one of these directories joins this list, or
# disable leaves it, and its directory, behind with a warning.
_bk_owned() {
    # Every character listed: a range such as [A-Za-z] follows the locale.
    local c='[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]' d='[0123456789]'
    # shellcheck disable=SC2254  # $c and $d are patterns on purpose
    case "$1/$2" in
        lib/pins | lib/.tn.$c$c$c$c$c$c) printf 'file\n' ;;
        lib/bin) printf 'bin\n' ;;
        lib/deps.$c$c$c$c$c$c$c$c) printf 'deps\n' ;;
        bin/age | bin/rclone | bin/age.new.$d* | bin/rclone.new.$d*) printf 'file\n' ;;
        deps/age | deps/rclone | deps/age-v*-linux-*.tar.gz | deps/rclone-v*-linux-*.zip) printf 'file\n' ;;
        state/status | state/status.tmp | state/uploaded | state/uploaded.tmp) printf 'file\n' ;;
        *) return 1 ;;
    esac
}

# _bk_empty DIR -- rc 0 when DIR holds no entry (dot files included).
_bk_empty() {
    local e
    for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [[ -e "$e" || -L "$e" ]] && return 1
    done
    return 0
}

# _bk_only_ours DIR KIND -- rc 0 when every entry of DIR is a file (or a
# symlink) that _bk_owned names for KIND.
_bk_only_ours() {
    local e k
    for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [[ -e "$e" || -L "$e" ]] || continue
        k="$(_bk_owned "$2" "${e##*/}")" || return 1
        [[ "$k" == file && ( -L "$e" || ! -d "$e" ) ]] || return 1
    done
    return 0
}

# _bk_rm_owned DIR KIND TOP REL -- remove the entries of DIR (a path with the
# prefix) that _bk_owned names for KIND, then DIR itself with rmdir when nothing
# is left in it. Nothing is followed: a symlink is removed as a symlink, and the
# bin dir, when it is a real directory, is emptied the same way first. A
# download dir goes only when it is a real directory that holds nothing but the
# download's files, so a directory of the operator's that only looks like one
# is left whole. TOP is the real path of the directory bk_disable removes and
# REL the path of DIR under it ("" or "bin/").
# Works on bk_disable's locals: an entry that is not ours stays and joins
# _bk_foreign (its path under TOP, one per line); one of ours that cannot be
# removed joins _bk_left; _bk_did becomes 1 when anything went.
_bk_rm_owned() {
    local dir="$1" kind="$2" top="$3" rel="$4" e n k
    for e in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [[ -e "$e" || -L "$e" ]] || continue
        n="${e##*/}"
        k="$(_bk_owned "$kind" "$n")" || k=""
        if [[ "$k" == file && ( -L "$e" || ! -d "$e" ) ]] || [[ "$k" == bin && -L "$e" ]]; then
            if rm -f -- "$e" 2>/dev/null; then
                _bk_did=1
            else
                _bk_left="${_bk_left} ${top}/${rel}${n}"
            fi
        elif [[ "$k" == bin && -d "$e" ]]; then
            _bk_rm_owned "$e" bin "$top" "${rel}${n}/"
        elif [[ "$k" == deps && -d "$e" && ! -L "$e" ]] && _bk_only_ours "$e" deps; then
            _bk_rm_owned "$e" deps "$top" "${rel}${n}/"
        else
            _bk_foreign="${_bk_foreign}${rel}${n}"$'\n'
        fi
    done
    _bk_empty "$dir" || return 0
    if rmdir -- "$dir" 2>/dev/null; then
        _bk_did=1
    else
        _bk_left="${_bk_left} ${top}${rel:+/${rel%/}}"
    fi
}

# _bk_names LINES -- up to three of LINES, comma-separated, then "and N more".
_bk_names() {
    local l out="" n=0
    while IFS= read -r l; do
        [[ -n "$l" ]] || continue
        n=$((n + 1))
        [[ $n -gt 3 ]] || out="${out:+${out}, }${l}"
    done <<< "$1"
    [[ $n -le 3 ]] || out="${out} and $((n - 3)) more"
    printf '%s\n' "$out"
}

# bk_deps_install -- install the pinned age and rclone for BK_ARCH unless they
# are installed already (bk_deps_ok). Both archives are downloaded and checked
# against the pins, and both binaries against the pinned version, before either
# is installed. The download dir (BK_WORK, 0700) is in BK_LIB_DIR, not in
# TMPDIR: a /tmp mounted noexec would stop the version check. rc 0; 2 with
# BK_ERR (nothing installed by this call).
bk_deps_install() {
    local work a="$BK_ARCH" age_file rcl_file f want got v member rc=0 pins_text
    BK_ERR=""
    if bk_deps_ok; then
        print_ok "age ${BK_AGE_VERSION} and rclone ${BK_RCLONE_VERSION} are installed and unchanged"
        return 0
    fi
    age_file="age-${BK_AGE_VERSION}-linux-${a}.tar.gz"
    rcl_file="rclone-${BK_RCLONE_VERSION}-linux-${a}.zip"
    member="rclone-${BK_RCLONE_VERSION}-linux-${a}/rclone"
    if ! work="$(mktemp -d "$(bk_p "$BK_LIB_DIR")/deps.XXXXXXXX")"; then
        BK_ERR="a download dir cannot be made in ${BK_LIB_DIR}"
        return 2
    fi
    BK_WORK="$work"
    print_info "Downloading ${age_file} and ${rcl_file}"
    if ! bk_fetch "${BK_AGE_URL}/${BK_AGE_VERSION}/${age_file}" "${work}/${age_file}" \
        || ! bk_fetch "${BK_RCLONE_URL}/${BK_RCLONE_VERSION}/${rcl_file}" "${work}/${rcl_file}"; then
        bk_work_remove
        BK_ERR="the download from github.com failed; check this host's https access and run enable again"
        return 2
    fi
    while IFS=' ' read -r _ _ f want; do
        got="$(kb_sha256 < "${work}/${f}")" || got=""
        if [[ "$got" != "$want" ]]; then
            bk_work_remove
            BK_ERR="the sha256 of ${f} is ${got:-unreadable}, not the pinned ${want}; nothing was installed"
            return 2
        fi
    done <<< "$(_bk_pins_expected)"
    if ! tar -xzOf "${work}/${age_file}" age/age > "${work}/age"; then
        rc=2
    elif command -v unzip >/dev/null 2>&1; then
        unzip -p "${work}/${rcl_file}" "$member" > "${work}/rclone" || rc=2
    elif command -v python3 >/dev/null 2>&1; then
        python3 -I -c 'import sys, zipfile
sys.stdout.buffer.write(zipfile.ZipFile(sys.argv[1]).read(sys.argv[2]))' "${work}/${rcl_file}" "$member" > "${work}/rclone" || rc=2
    else
        bk_work_remove
        BK_ERR="unzip or python3 is needed to unpack rclone (apt-get install unzip)"
        return 2
    fi
    if [[ $rc -ne 0 ]]; then
        bk_work_remove
        BK_ERR="age or rclone could not be unpacked from the checked archives"
        return 2
    fi
    chmod 0755 "${work}/age" "${work}/rclone"
    v="$("${work}/age" --version 2>/dev/null)" || v=""
    if [[ "$v" != "$BK_AGE_VERSION" ]]; then
        bk_work_remove
        BK_ERR="the unpacked age reports '${v}', not ${BK_AGE_VERSION}"
        return 2
    fi
    v="$("${work}/rclone" version 2>/dev/null)" || v=""
    if [[ "${v%%$'\n'*}" != "rclone ${BK_RCLONE_VERSION}" ]]; then
        bk_work_remove
        BK_ERR="the unpacked rclone reports '${v%%$'\n'*}', not rclone ${BK_RCLONE_VERSION}"
        return 2
    fi
    pins_text="$(_bk_pins_expected | {
        read -r l1
        read -r l2
        printf '%s %s\n%s %s\n' "$l1" "$(kb_sha256 < "${work}/age")" "$l2" "$(kb_sha256 < "${work}/rclone")"
    })"
    if ! tn_install_root_binary "${work}/age" "$(bk_p "$KB_BIN_DIR")/age" \
        || ! tn_install_root_binary "${work}/rclone" "$(bk_p "$KB_BIN_DIR")/rclone" \
        || ! tn_write_root_file "$(bk_p "$BK_LIB_DIR")/pins" 0644 <<< "$pins_text"; then
        bk_work_remove
        BK_ERR="age and rclone could not be installed in ${KB_BIN_DIR}"
        return 2
    fi
    bk_work_remove
    print_ok "Installed age ${BK_AGE_VERSION} and rclone ${BK_RCLONE_VERSION} (sha256 checked) in ${KB_BIN_DIR}"
    return 0
}

# bk_recipients_check -- encrypt nothing to each recipient in KB_RECIPIENTS with
# the installed age, which also checks what kb_recipients_read cannot (the
# bech32 checksum). rc 0; 1 with BK_ERR naming the first line of
# BK_RECIPIENTS_FILE that age refuses.
bk_recipients_check() {
    local age k n line
    age="$(bk_p "$KB_BIN_DIR")/age"
    for k in "${KB_RECIPIENTS[@]}"; do
        "$age" -e -r "$k" -o /dev/null < /dev/null 2>/dev/null && continue
        n=0
        while IFS= read -r line || [[ -n "$line" ]]; do
            n=$((n + 1))
            line="${line%$'\r'}"
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%"${line##*[![:space:]]}"}"
            [[ "$line" == "$k" ]] && break
        done < "$BK_RECIPIENTS_FILE"
        BK_ERR="line ${n} of ${BK_RECIPIENTS_FILE} is a recipient that age refuses (${k:0:20}...): check it for a typo; the recipients, backup.env and the units were not changed"
        return 1
    done
    return 0
}

# bk_install_runner -- check lib/tn-key-backup.sh with bash -n and install it as
# BK_RUNNER, root 0755, unless the installed copy is the same. rc 0; 2 with BK_ERR.
bk_install_runner() {
    local src="${__BACKUP_DIR}/tn-key-backup.sh" dest
    dest="$(bk_p "$BK_RUNNER")"
    if [[ ! -f "$src" || -L "$src" ]] || ! bash -n "$src" 2>/dev/null; then
        BK_ERR="lib/tn-key-backup.sh is missing or does not parse; run update-scripts.sh"
        return 2
    fi
    if [[ -f "$dest" && ! -L "$dest" && -x "$dest" ]] && cmp -s -- "$src" "$dest"; then
        return 0
    fi
    if ! tn_install_root_binary "$src" "$dest"; then
        BK_ERR="${BK_RUNNER} could not be installed"
        return 2
    fi
    return 0
}

# bk_env_text -- backup.env for the KB_* settings.
bk_env_text() {
    printf '%s\n' "# setup-backup.sh writes this file; change it with setup-backup.sh enable." \
        "ROLE=${KB_ROLE}" "NODE_NAME=${KB_NODE_NAME}" "DATA_DIR=${KB_DATA_DIR}" \
        "DESTINATION=${KB_DESTINATION}" "MIN_RECIPIENTS=${KB_MIN_RECIPIENTS}"
    if [[ -n "$KB_LOCK_MODE" ]]; then
        printf '%s\n' "S3_OBJECT_LOCK_MODE=${KB_LOCK_MODE}" "S3_OBJECT_LOCK_RETAIN_DAYS=${KB_LOCK_DAYS}"
    fi
}

# bk_recipients_text -- the recipients file for KB_RECIPIENTS (keys only).
bk_recipients_text() {
    printf '%s\n' "# age recipients (public keys), one per line. setup-backup.sh writes this file." \
        "${KB_RECIPIENTS[@]}"
}

# bk_service_text -- telcoin-key-backup.service: a oneshot as root (node-keys/
# belongs to the service user, 0700) that can read every file and write only its
# own state dir, /tmp and the directory of a local destination, cannot see the
# BLS passphrase or the TPM, and keeps only the capability to read and search.
# The - lets a run start when that directory is gone (an unmounted share), so
# the run fails and status says so.
bk_service_text() {
    local dir
    printf '%s\n' \
        '[Unit]' \
        'Description=Telcoin encrypted key backup' \
        'Wants=network-online.target' \
        'After=network-online.target' \
        '' \
        '[Service]' \
        'Type=oneshot' \
        "ExecStart=${BK_RUNNER} run" \
        'UnsetEnvironment=TN_BLS_PASSPHRASE' \
        'StateDirectory=telcoin-key-backup' \
        'StateDirectoryMode=0755' \
        'UMask=0077' \
        'TimeoutStartSec=900' \
        'SyslogIdentifier=tn-key-backup' \
        'Nice=10' \
        'IOSchedulingClass=idle' \
        'CapabilityBoundingSet=CAP_DAC_READ_SEARCH' \
        'NoNewPrivileges=yes' \
        'ProtectSystem=strict' \
        'ProtectHome=yes' \
        'PrivateTmp=yes' \
        'PrivateDevices=yes' \
        'InaccessiblePaths=-/etc/telcoin/bls-passphrase -/etc/telcoin/bls-passphrase.cred' \
        'RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6' \
        'ProtectKernelTunables=yes' \
        'ProtectKernelModules=yes' \
        'ProtectKernelLogs=yes' \
        'ProtectControlGroups=yes' \
        'ProtectClock=yes' \
        'ProtectHostname=yes' \
        'RestrictNamespaces=yes' \
        'RestrictRealtime=yes' \
        'RestrictSUIDSGID=yes' \
        'LockPersonality=yes' \
        'SystemCallArchitectures=native' \
        'LimitCORE=0'
    if dir="$(bk_local_dir "$KB_DESTINATION")"; then
        printf '%s\n' "ReadWritePaths=-${dir}"
    fi
}

# bk_path_text -- telcoin-key-backup.path: start the service when the role's
# files, the recipients or backup.env change.
bk_path_text() {
    local w
    printf '%s\n' '[Unit]' 'Description=Telcoin encrypted key backup: start on a key or config change' '' '[Path]'
    if [[ "$KB_ROLE" == gateway ]]; then
        printf '%s\n' "PathChanged=${KB_GATEWAY_DIR}"
    else
        printf '%s\n' "PathChanged=${KB_DATA_DIR}/node-keys" "PathChanged=${KB_DATA_DIR}/node-info.yaml"
    fi
    for w in recipients backup.env; do
        printf '%s\n' "PathChanged=${KB_ETC_DIR}/${w}"
    done
    printf '%s\n' "Unit=${BK_SERVICE}" '' '[Install]' 'WantedBy=paths.target'
}

# bk_timer_text -- telcoin-key-backup.timer: once a day within a random hour, and
# at boot when a day was missed.
bk_timer_text() {
    printf '%s\n' '[Unit]' 'Description=Telcoin encrypted key backup: daily check' '' '[Timer]' \
        'OnCalendar=daily' 'RandomizedDelaySec=1h' 'Persistent=true' "Unit=${BK_SERVICE}" '' \
        '[Install]' 'WantedBy=timers.target'
}

# _bk_dir DIR MODE [always] -- make a root directory: always (our own dirs), or
# only when it is missing (shared dirs keep their owner and mode).
_bk_dir() {
    local d
    d="$(bk_p "$1")"
    if [[ "${3:-}" == always || ! -d "$d" ]]; then
        _tn_root_layout_dir "$d" root "$2" || return 2
    fi
    return 0
}

# bk_status_line KEY -- KEY from the runner's status file.
bk_status_line() {
    kb_state_get "$1" "$(bk_p "$KB_STATE_DIR")/status"
}

# bk_apply -- install and start everything for the KB_* settings (after
# bk_precheck). rc 0; 1 age refuses a recipient (only age and rclone may have
# been installed); 2 a step failed (BK_ERR says what is left); 3 installed, but
# the first backup run failed.
bk_apply() {
    local path_had=0 path_wrote=0 sysd result dir
    BK_ERR=""
    sysd="$(bk_p /etc/systemd/system)"
    print_step "Installing encrypted key backups (${KB_ROLE}, ${KB_NODE_NAME})"
    # The service cannot make a local destination's directory (ProtectSystem=strict).
    if dir="$(bk_local_dir "$KB_DESTINATION")" && ! _bk_dir "$dir" 0700; then
        BK_ERR="the destination directory ${dir} could not be made; nothing else was changed"
        return 2
    fi
    if ! _bk_dir /etc/telcoin 0755 || ! _bk_dir "$KB_ETC_DIR" 0755 always \
        || ! _bk_dir /usr/local/lib/telcoin 0755 || ! _bk_dir "$BK_LIB_DIR" 0755 always \
        || ! _bk_dir "$KB_BIN_DIR" 0755 always || ! _bk_dir /usr/local/libexec/telcoin 0755; then
        BK_ERR="a root directory could not be made; nothing else was changed"
        return 2
    fi
    bk_deps_install || return 2
    bk_recipients_check || return 1
    bk_install_runner || return 2
    if ! _bk_write "$(bk_p "$KB_ETC_DIR")/recipients" 0644 "$(bk_recipients_text)" \
        || ! _bk_write "$(bk_p "$KB_ETC_DIR")/backup.env" 0644 "$(bk_env_text)"; then
        BK_ERR="${KB_ETC_DIR} could not be written; run setup-backup.sh disable to remove what was installed"
        return 2
    fi
    [[ -f "${sysd}/${BK_PATH_UNIT}" ]] && path_had=1
    if ! _bk_write "${sysd}/${BK_SERVICE}" 0644 "$(bk_service_text)" \
        || ! _bk_write "${sysd}/${BK_TIMER}" 0644 "$(bk_timer_text)" \
        || ! _bk_write "${sysd}/${BK_PATH_UNIT}" 0644 "$(bk_path_text)"; then
        BK_ERR="the systemd units could not be written; run setup-backup.sh disable to remove what was installed"
        return 2
    fi
    path_wrote="$BK_WROTE"
    if ! systemctl daemon-reload || ! systemctl enable --now "$BK_PATH_UNIT" "$BK_TIMER"; then
        BK_ERR="systemd could not enable ${BK_PATH_UNIT} and ${BK_TIMER}; run setup-backup.sh disable to remove what was installed"
        return 2
    fi
    if [[ $path_had == 1 && $path_wrote == 1 ]]; then
        systemctl restart "$BK_PATH_UNIT" || true
    fi
    if declare -F tn_host_baseline_refresh >/dev/null 2>&1; then
        tn_host_baseline_refresh || true
    fi
    print_ok "Installed: ${BK_PATH_UNIT} (on a key or config change) and ${BK_TIMER} (daily)"
    print_info "Running the first backup now"
    # Forget the last upload, so that the first run uploads to the destination
    # as it is now, also when the inputs did not change.
    rm -f -- "$(bk_p "$KB_STATE_DIR")/uploaded"
    if ! systemctl start "$BK_SERVICE"; then
        BK_ERR="the first backup run failed: $(bk_status_line last_error). See setup-backup.sh status and journalctl -u ${BK_SERVICE}"
        return 3
    fi
    result="$(bk_status_line result)"
    if [[ "$result" == unchanged ]]; then
        print_ok "First run: unchanged since the last upload ($(bk_status_line last_archive))"
    else
        print_ok "First run: ${result:-done}: $(bk_status_line last_archive) and its .sha256 are at ${KB_DESTINATION}"
    fi
    return 0
}

# bk_disable -- stop and remove everything bk_apply installed and the state dir.
# It never deletes archives, whatever backup.env says or whether it is there:
# in BK_LIB_DIR and in the state dir it removes only the files the scripts put
# there (_bk_owned), never following a symlink, and then each directory with
# rmdir. A directory that still holds anything else stays, with one warning
# each: when backup.env (read before it goes) records a local destination that
# is there, inside it (bk_dest_tree; enable refuses that now, but a host may
# have been set up before), the warning names the destination, otherwise up to
# three of the files. BK_KEPT holds the warnings, and the closing line names only what
# went, so a second run is safe and says what is still there. Archives
# elsewhere are not touched; rclone.conf stays. rc 0, also with a directory
# kept; 2 when a file of ours could not be removed (BK_ERR).
bk_disable() {
    local sysd f left="" etc dest ddir t d kind w stays=""
    local _bk_left="" _bk_foreign="" _bk_did=0
    BK_ERR=""
    BK_KEPT=""
    sysd="$(bk_p /etc/systemd/system)"
    etc="$(bk_p "$KB_ETC_DIR")"
    print_step "Removing encrypted key backups from this host"
    # Where the archives go, read before backup.env is removed.
    dest="$(_bk_env_value DESTINATION)"
    systemctl disable --now "$BK_PATH_UNIT" "$BK_TIMER" >/dev/null 2>&1 || true
    systemctl stop "$BK_SERVICE" >/dev/null 2>&1 || true
    for f in "${sysd}/${BK_SERVICE}" "${sysd}/${BK_PATH_UNIT}" "${sysd}/${BK_TIMER}" \
        "$(bk_p "$BK_RUNNER")" "${etc}/backup.env" "${etc}/recipients"; do
        [[ -e "$f" || -L "$f" ]] || continue
        if rm -f -- "$f" 2>/dev/null; then
            _bk_did=1
        else
            left="${left} ${f}"
        fi
    done
    for t in "$BK_LIB_DIR" "$KB_STATE_DIR"; do
        d="$(bk_p "$t")"
        if [[ -L "$d" ]]; then
            if rm -f -- "$d" 2>/dev/null; then
                _bk_did=1
            else
                left="${left} ${t}"
            fi
            continue
        fi
        [[ -d "$d" ]] || continue
        kind=lib
        [[ "$t" != "$KB_STATE_DIR" ]] || kind=state
        _bk_foreign=""
        _bk_rm_owned "$d" "$kind" "$t" ""
        [[ -d "$d" && -n "$_bk_foreign" ]] || continue
        stays="${stays:+${stays} and }${t}"
        if [[ -n "$dest" ]] && ddir="$(bk_local_dir "$dest")" && [[ -d "$(bk_p "$ddir")" ]] \
            && bk_dest_tree "$dest" "$t" >/dev/null; then
            w="${t} stays: it holds the backup destination ${dest}, and removing it would delete the archives there. Move the archives out of it, then remove ${t} yourself."
        else
            w="${t} stays: it holds files setup-backup.sh did not install there ($(_bk_names "$_bk_foreign")). Move them out of it, then remove ${t} yourself."
        fi
        print_warn "$w"
        BK_KEPT="${BK_KEPT:+${BK_KEPT} }${w}"
    done
    left="${left}${_bk_left}"
    systemctl daemon-reload || true
    systemctl reset-failed "$BK_SERVICE" >/dev/null 2>&1 || true
    if [[ -f "${etc}/rclone.conf" ]]; then
        print_info "${KB_ETC_DIR}/rclone.conf stays (it may hold a credential): remove it yourself when it is no longer needed"
    else
        rmdir -- "$etc" 2>/dev/null || true
    fi
    if declare -F tn_host_baseline_refresh >/dev/null 2>&1; then
        tn_host_baseline_refresh || true
    fi
    if [[ -n "$left" ]]; then
        # shellcheck disable=SC2034  # setup-backup.sh prints it
        BK_ERR="could not remove:${left}"
        return 2
    fi
    case "$stays" in
        "") ;;
        *" and "*) stays=" ${stays} stay." ;;
        *) stays=" ${stays} stays." ;;
    esac
    if [[ $_bk_did -eq 1 ]]; then
        print_ok "Removed the units, the runner, age, rclone, the config and the state.${stays} Uploaded archives are not touched."
    else
        print_ok "The units, the runner, age, rclone, the config and the state were removed already.${stays} Uploaded archives are not touched."
    fi
    return 0
}

# _bk_time EPOCH -- "YYYY-MM-DD HH:MM:SS UTC", "never" when empty.
_bk_time() {
    if [[ ! "${1:-}" =~ ^[0-9]+$ ]]; then
        printf 'never\n'
        return 0
    fi
    date -u -d "@$1" '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null \
        || date -u -r "$1" '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null \
        || printf '%s\n' "$1"
}

# bk_status -- print the backup's settings, units, last run and the version of
# the runner that made it (with a hint when this checkout holds another one).
# rc 0 when it is on, both units are active and the last run uploaded or found
# nothing changed; 1 otherwise. Needs no root.
bk_status() {
    local env pu tm res err n rv ok=0
    env="$(bk_p "$KB_ETC_DIR")/backup.env"
    if [[ ! -f "$env" ]]; then
        printf '%s\n' "Key backup: off (not enabled on this host)"
        return 1
    fi
    if ! kb_env_read "$env"; then
        printf '%s\n' "Key backup: on, but backup.env is not valid: ${KB_ERR}"
        return 1
    fi
    if kb_recipients_read "$(bk_p "$KB_ETC_DIR")/recipients" "$KB_MIN_RECIPIENTS"; then
        n="${KB_NRECIPIENTS} (minimum ${KB_MIN_RECIPIENTS})"
    else
        n="not valid: ${KB_ERR}"
        ok=1
    fi
    pu="$(systemctl is-active "$BK_PATH_UNIT" 2>/dev/null)" || true
    tm="$(systemctl is-active "$BK_TIMER" 2>/dev/null)" || true
    res="$(bk_status_line result)"
    err="$(bk_status_line last_error)"
    rv="$(bk_status_line version)"
    printf '%s\n' "Key backup: on" \
        "  role:          ${KB_ROLE}" \
        "  node:          ${KB_NODE_NAME}" \
        "  destination:   ${KB_DESTINATION}" \
        "  recipients:    ${n}" \
        "  path unit:     ${pu:-unknown}" \
        "  timer:         ${tm:-unknown}" \
        "  last result:   ${res:-never}" \
        "  last run:      $(_bk_time "$(bk_status_line last_run)")" \
        "  last upload:   $(_bk_time "$(bk_status_line last_upload)")" \
        "  last archive:  $(bk_status_line last_archive)" \
        "  last error:    ${err:-none}"
    if [[ -n "$rv" && "$rv" != "$KEY_BACKUP_VERSION" ]]; then
        printf '%s\n' "  runner:        ${rv} (this checkout has ${KEY_BACKUP_VERSION})" \
            "                 run setup-backup.sh enable again with the same options to install it"
    else
        printf '%s\n' "  runner:        ${rv:-no run yet}"
    fi
    if [[ -n "$KB_LOCK_MODE" ]]; then
        printf '%s\n' "  object lock:   ${KB_LOCK_MODE}, ${KB_LOCK_DAYS} days"
    fi
    if bk_server_room "$KB_DESTINATION"; then
        printf '%s\n' "  warning:       ${BK_SERVER_ROOM_WARNING}"
    fi
    [[ "$pu" == active && "$tm" == active ]] || ok=1
    case "$res" in
        uploaded|unchanged) ;;
        *) ok=1 ;;
    esac
    return "$ok"
}
