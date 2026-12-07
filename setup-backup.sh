#!/usr/bin/env bash
# =============================================================================
# setup-backup.sh -- encrypted key backups from this host to storage you own
#
# This host encrypts its own keys with age to the public keys you list (your
# recipients) and uploads the archive with rclone to the destination you name,
# using the host's own identity (an instance role, a VM service account, a
# managed identity) or, in a server room, a remote you set up. It runs by itself:
# when the keys or the backup config change, and once a day. Only ciphertext
# leaves the host. There is no default recipient: nobody but the holders of your
# recipients' private keys can decrypt an archive, the Telcoin Association
# included.
#
# What each role backs up:
#   validator, observer   <data dir>/node-keys/ and <data dir>/node-info.yaml.
#                         Refused: a cleartext node-keys/bls.key, no bls.kw, or
#                         anything in node-keys/ that is not a regular file.
#   gateway               /etc/telcoin/gateway/ and Caddy's data dir (TLS and
#                         ACME account keys) when Caddy is installed.
# A host backs up one role.
#
# USAGE:
#   sudo bash setup-backup.sh enable --role validator|observer|gateway \
#       --node-name NAME --destination RCLONE_PATH --recipients-file FILE \
#       [--min-recipients N] [--data-dir DIR] \
#       [--s3-object-lock-mode GOVERNANCE|COMPLIANCE --s3-object-lock-retain-days DAYS] \
#       --yes
#   sudo bash setup-backup.sh run        # back up now (only when something changed)
#   bash setup-backup.sh status          # settings, units and the last run
#   bash setup-backup.sh detect          # where this host runs, its identity, a
#                                        # destination template and the docs
#   sudo bash setup-backup.sh disable [--yes]
#
#   --recipients-file   one age public key per line, all post-quantum
#                       (age1pq1...) or all X25519 (age1...); "#" lines are
#                       comments. At least --min-recipients (default 2).
#                       Plugin and ssh recipients are not supported.
#   --destination       an rclone path; the archive goes to <destination>/<file>.
#                       AWS: :s3,env_auth,provider=AWS,region=REGION:BUCKET/NODE
#                       GCP: :gcs,env_auth,bucket_policy_only=true:BUCKET/NODE
#                       Azure: :azureblob,env_auth,account=ACCOUNT:CONTAINER/NODE
#                       A remote with a stored credential (SFTP, MinIO) goes in
#                       /etc/telcoin/backup/rclone.conf (root 0600); never put a
#                       credential in the destination. Required with --yes; at
#                       a terminal without it, enable shows what detect found
#                       and asks for one.
#   --data-dir          the node's data dir (default /var/lib/telcoin)
#   --s3-object-lock-*  S3 Object Lock retention for each uploaded object
#   --yes               no confirmation (needed without a terminal)
#
# detect and enable ask only the link-local cloud metadata address (1 s to
# connect, 2 s in all per request) and never choose a destination: detect
# reports, and enable warns when a destination that signs in with the host's
# identity (env_auth) cannot work here. The backup runs never probe.
#
# Uploads need no read, list or head permission: give the host's identity
# write access to its own prefix only. enable downloads age v1.4.0 and rclone
# v1.76.0 from GitHub and installs them only when their sha256 matches the pins
# in lib/backup.sh. Re-running enable with the same inputs changes nothing and
# repairs a damaged install. Works on a host setup-node.sh did not install: it
# needs only this file, lib/common.sh, lib/fallback.sh, lib/backup.sh and
# lib/tn-key-backup.sh. See docs/key-backup.md for recipients and restore.
#
# Exit status: 0 done; 1 refused, nothing changed (or status: off or unhealthy;
# detect: a problem it can see, such as no identity); 2 the libraries are
# missing or a step failed (the message says what is left); 3 installed, but
# the first backup run failed.
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "${SCRIPT_DIR}/lib/backup.sh" || ! -f "${SCRIPT_DIR}/lib/tn-key-backup.sh" ]]; then
    echo "setup-backup.sh: lib/backup.sh or lib/tn-key-backup.sh is missing; run update-scripts.sh first" >&2
    exit 2
fi
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/backup.sh
source "${SCRIPT_DIR}/lib/backup.sh"

readonly SCRIPT_VERSION="1.0.1"

sb_usage() {
    printf '%s\n' \
        "usage: setup-backup.sh enable --role validator|observer|gateway --node-name NAME" \
        "                              --destination RCLONE_PATH --recipients-file FILE" \
        "                              [--min-recipients N] [--data-dir DIR]" \
        "                              [--s3-object-lock-mode GOVERNANCE|COMPLIANCE" \
        "                               --s3-object-lock-retain-days DAYS] --yes" \
        "       setup-backup.sh run | status | detect | disable [--yes]" \
        "(setup-backup.sh ${SCRIPT_VERSION}; see the header of this file and docs/key-backup.md)"
}

# sb_refuse MSG -- an error, then exit 1 (nothing changed).
sb_refuse() {
    print_error "$1"
    exit 1
}

# sb_fail MSG -- an error, then exit 2 (a step could not run).
sb_fail() {
    print_error "$1"
    exit 2
}

# shellcheck disable=SC2329  # run by the EXIT trap (sb_lock)
sb_on_exit() {
    bk_work_remove || true
    tn_remove_inflight_tmp || true
    tn_release_update_lock || true
}

# sb_confirm QUESTION YES -- rc 0 when YES is 1 or the operator answers y at a
# terminal; refuses without a terminal.
sb_confirm() {
    local ans=""
    [[ "$2" == 1 ]] && return 0
    if [[ ! -t 0 ]]; then
        sb_refuse "No terminal to confirm on: pass --yes."
    fi
    read -r -p "  $1 [y/N] " ans || ans=""
    case "$ans" in
        y|Y|yes|YES) return 0 ;;
    esac
    sb_refuse "Cancelled; nothing changed."
}

sb_lock() {
    TN_EXIT_TRAP_OWNED=1
    trap sb_on_exit EXIT
    tn_acquire_update_lock || sb_refuse "Another update holds the lock; nothing changed. Run this again when it is done."
}

main() {
    local action="" yes=0 rfile="" a rc=0 opts="" detected=0 want why
    KB_ROLE=""
    KB_NODE_NAME=""
    KB_DATA_DIR=""
    KB_DESTINATION=""
    KB_MIN_RECIPIENTS=""
    KB_LOCK_MODE=""
    KB_LOCK_DAYS=""
    while [[ $# -gt 0 ]]; do
        a="$1"
        case "$a" in
            enable|disable|status|run|detect)
                [[ -z "$action" ]] || sb_refuse "Give one action, not '${action}' and '${a}'."
                action="$a"
                shift
                ;;
            -h|--help)
                sb_usage
                exit 0
                ;;
            --yes)
                yes=1
                opts="${opts} ${a}"
                shift
                ;;
            --role|--node-name|--destination|--recipients-file|--min-recipients|--data-dir|--s3-object-lock-mode|--s3-object-lock-retain-days)
                [[ $# -ge 2 ]] || sb_refuse "${a} needs a value."
                case "$a" in
                    --role) KB_ROLE="$2" ;;
                    --node-name) KB_NODE_NAME="$2" ;;
                    --destination) KB_DESTINATION="$2" ;;
                    --recipients-file) rfile="$2" ;;
                    --min-recipients) KB_MIN_RECIPIENTS="$2" ;;
                    --data-dir) KB_DATA_DIR="$2" ;;
                    --s3-object-lock-mode) KB_LOCK_MODE="$2" ;;
                    --s3-object-lock-retain-days) KB_LOCK_DAYS="$2" ;;
                esac
                opts="${opts} ${a}"
                shift 2
                ;;
            *)
                sb_usage >&2
                sb_refuse "unknown option or action: ${a}"
                ;;
        esac
    done
    if [[ -z "$action" ]]; then
        sb_usage >&2
        exit 1
    fi
    if [[ "$action" != enable && -n "${opts// --yes/}" ]]; then
        sb_refuse "${action} takes no option but --yes:${opts}"
    fi

    case "$action" in
        status)
            bk_status
            exit $?
            ;;
        detect)
            bk_detect || sb_fail "$BK_ERR"
            bk_detect_report
            [[ -z "$BK_DETECT_PROBLEM" ]] || exit 1
            exit 0
            ;;
        run)
            _bk_is_root || sb_refuse "run needs root: sudo bash setup-backup.sh run"
            [[ -f "$(bk_p "$KB_ETC_DIR")/backup.env" ]] || sb_refuse "Key backup is not enabled on this host."
            print_step "Running the key backup now"
            systemctl start "$BK_SERVICE" || rc=2
            bk_status || true
            if [[ $rc -ne 0 ]]; then
                print_error "The backup run failed: $(bk_status_line last_error). See journalctl -u ${BK_SERVICE}"
            fi
            exit "$rc"
            ;;
        disable)
            _bk_is_root || sb_refuse "disable needs root: sudo bash setup-backup.sh disable"
            sb_confirm "Remove encrypted key backups from this host? Uploaded archives stay." "$yes"
            sb_lock
            bk_disable || rc=$?
            tn_release_update_lock
            if [[ $rc -ne 0 ]]; then
                print_error "$BK_ERR"
            fi
            exit "$rc"
            ;;
    esac

    _bk_is_root || sb_refuse "enable needs root: sudo bash setup-backup.sh enable ..."
    if [[ -z "$KB_DESTINATION" ]]; then
        if [[ "$yes" == 1 || ! -t 0 ]]; then
            sb_refuse "--destination is required: the rclone path the archives go to. bash setup-backup.sh detect suggests one for this host."
        fi
        bk_detect || sb_fail "$BK_ERR"
        detected=1
        print_step "Where this host runs"
        bk_detect_report "$KB_NODE_NAME"
        read -r -p "  Destination (an rclone path; replace the <...> parts of the template above): " KB_DESTINATION || KB_DESTINATION=""
        [[ -n "$KB_DESTINATION" ]] || sb_refuse "--destination is required: the rclone path the archives go to."
    fi
    [[ -n "$rfile" ]] || sb_refuse "--recipients-file is required: there is no default recipient."
    bk_precheck "$rfile" || sb_refuse "$BK_ERR"
    print_step "Encrypted key backup for ${KB_NODE_NAME}"
    print_info "role ${KB_ROLE}, ${KB_NRECIPIENTS} recipients (minimum ${KB_MIN_RECIPIENTS}), destination ${KB_DESTINATION}"
    if bk_server_room "$KB_DESTINATION"; then
        print_warn "Warning: ${BK_SERVER_ROOM_WARNING}"
    fi
    want="$(bk_dest_cloud "$KB_DESTINATION")"
    if [[ -n "$want" ]]; then
        if [[ $detected -eq 0 ]]; then
            bk_detect || sb_fail "$BK_ERR"
        fi
        why="$(bk_dest_mismatch "$want")"
        if [[ -n "$why" ]]; then
            print_warn "Warning: this destination signs in with this host's $(bk_env_label "$want") identity (env_auth), but ${why}. The first backup run will fail until that is fixed; see $(bk_doc_section "$want") and bash setup-backup.sh detect."
        fi
    fi
    sb_confirm "Enable encrypted key backups with these settings?" "$yes"
    sb_lock
    bk_apply || rc=$?
    tn_release_update_lock
    if [[ $rc -eq 0 ]]; then
        print_ok "Encrypted key backups are on. Check them with: bash setup-backup.sh status"
    else
        print_error "$BK_ERR"
    fi
    exit "$rc"
}

main "$@"
