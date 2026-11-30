#!/usr/bin/env bash
# =============================================================================
# terraform/first-boot/first-boot-validator.sh -- first boot of the validator
# host a Terraform root under terraform/ creates
#
# cloud-init runs this once, as root, from /usr/local/libexec/telcoin-first-boot.
# It leaves a ready host, not a running node: the operator generates the keys
# from a Session Manager or IAP shell with the commands the deployment prints,
# so no passphrase or key ever passes through user data, metadata or Terraform.
# This script never runs setup-node.sh or firewall-setup.sh.
#
# Steps, in order (first-boot-lib.sh has the env file, the log and the markers):
#   env             check /etc/telcoin-first-boot/first-boot.env
#   trusted-nodes   TN_FB_TRUSTED_NODES, when set, is a readable file
#   apt-lock        apt waits up to 15 minutes for the dpkg lock
#   cve-2026-31431  the algif_aead modprobe line; unload the module if loaded
#   swap            swap off
#   data-disk       wait up to 10 minutes for TN_FB_DATA_DEVICE; format it only
#                   when blkid finds nothing on it and it reads back as blank
#                   (fbv_data_disk says how), refuse anything but ext4, mount it
#                   by UUID (nofail) at /var/lib/telcoin
#   node-scripts    the published installer, as TN_FB_LOGIN_USER, three tries
#   scripts-release the installed release is TN_FB_MIN_RELEASE or newer
#
# USAGE:
#   sudo bash /usr/local/libexec/telcoin-first-boot/first-boot-validator.sh
#   Run it again after a fix: it starts at the top and formats only a disk it
#   can read and finds blank.
#
# Exit status: 0 the host is ready (/var/lib/telcoin-first-boot/done); 1 a step
# failed (/var/lib/telcoin-first-boot/failed names it and says why).
# =============================================================================

set -euo pipefail

FB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=terraform/first-boot/first-boot-lib.sh
. "${FB_DIR}/first-boot-lib.sh"

readonly FB_DATA_DIR=/var/lib/telcoin

# fbv_is_block PATH -- PATH is a block device (or, under TN_FB_ROOT, a file).
fbv_is_block() {
    [ -b "$1" ] && return 0
    [ -n "$FB_ROOT" ] && [ -f "$1" ]
}

# fbv_untouched SEEN -- stop without formatting the data disk.
fbv_untouched() {
    fb_fail "The data disk was left untouched: ${1}. If it is a disk you kept, do not format it: terraform/README.md (First boot) says how to check it. If you are certain it holds nothing to keep, format it by hand (sudo mkfs.ext4 -E nodiscard ${TN_FB_DATA_DEVICE})."
}

# fbv_zero DEV BLOCK WHAT -- the MiB at 512-byte block BLOCK of DEV reads back
# in full as zero bytes, or stop. A failed read stops first (pipefail). Each NUL
# becomes a line, so a short read or a byte that is not zero gives fewer lines.
fbv_zero() {
    local n
    n="$(dd if="$1" bs=512 skip="$2" count=2048 2> /dev/null | LC_ALL=C tr '\n\000' 'x\n' | wc -l)" \
        || fbv_untouched "its ${3} could not be read"
    [ "$n" -eq 1048576 ] || fbv_untouched "its ${3} does not read back in full as zeros"
}

# fbv_data_disk -- the data disk at /var/lib/telcoin. setup-node.sh takes the
# mount point as it is (root-owned, holding only lost+found) and hands it to
# the node's service user.
fbv_data_disk() {
    local dev limit waited=0 probe=0 size w fstype uuid mnt fstab nl re='^[0-9A-Fa-f-]+$' num='^[1-9][0-9]*$'
    fb_step data-disk "the data disk ${TN_FB_DATA_DEVICE} at ${FB_DATA_DIR}"
    dev="${FB_ROOT}${TN_FB_DATA_DEVICE}"
    limit="${TN_FB_DEVICE_TIMEOUT:-600}"
    # The disk can attach after the instance starts.
    until fbv_is_block "$dev"; do
        [ "$waited" -lt "$limit" ] \
            || fb_fail "The data device ${TN_FB_DATA_DEVICE} did not appear within ${limit} s; check that the data disk is attached to this instance."
        fb_sleep 5
        waited=$((waited + 5))
    done
    udevadm settle || fb_fail "udevadm settle failed."

    # blkid -p exit 0: a filesystem, kept as it is. Exit 2 means it found none,
    # but also that it could not read the disk, or that an ext4 primary
    # superblock is damaged. So exit 2 formats only a disk of 2 MiB or more whose
    # first MiB, last MiB and MiB at 128 MiB (where ext4 with 4 KiB blocks keeps
    # its first backup superblock) read back as zeros and that wipefs -n finds
    # nothing on. Anything else stops with the disk untouched. A new cloud disk
    # holds nothing to discard.
    blkid -p "$dev" > /dev/null 2>&1 || probe=$?
    if [ "$probe" = 0 ]; then
        fb_log "The data disk already carries a filesystem; it is not formatted."
    else
        [ "$probe" = 2 ] || fbv_untouched "blkid -p could not tell what it holds (exit ${probe})"
        size="$(blockdev --getsize64 "$dev" 2> /dev/null)" || size=""
        [[ "$size" =~ $num ]] && [ "$size" -ge 2097152 ] \
            || fbv_untouched "its size is unknown or under 2 MiB (blockdev --getsize64 gave: ${size:-nothing})"
        fbv_zero "$dev" 0 "first MiB"
        [ "$size" -lt 135266304 ] || fbv_zero "$dev" 262144 "MiB at 128 MiB"
        fbv_zero "$dev" $((size / 512 - 2048)) "last MiB"
        w="$(wipefs -n "$dev" 2>&1)" || fbv_untouched "wipefs -n failed on it (exit $?)"
        [ -z "$w" ] || fbv_untouched "wipefs -n finds something ($(printf '%s' "$w" | tr '\n' ' '))"
        fb_log "The data disk is blank; formatting it as ext4."
        mkfs.ext4 -q -E nodiscard "$dev" || fb_fail "mkfs.ext4 failed on ${TN_FB_DATA_DEVICE}."
    fi
    fstype="$(blkid -p -s TYPE -o value "$dev" 2> /dev/null)" || fstype=""
    if [ "$fstype" != ext4 ]; then
        fb_fail "The data disk holds no ext4 filesystem (found: ${fstype:-none}); it was left untouched."
    fi
    uuid="$(blkid -p -s UUID -o value "$dev" 2> /dev/null)" || uuid=""
    [[ "$uuid" =~ $re ]] || fb_fail "The filesystem on the data disk has no usable UUID (found: ${uuid:-none})."

    # By UUID, because device names can change between boots; nofail keeps a
    # boot without the disk out of emergency mode.
    mnt="${FB_ROOT}${FB_DATA_DIR}"
    fstab="${FB_ROOT}/etc/fstab"
    mkdir -p "$mnt" || fb_fail "Could not create ${FB_DATA_DIR}."
    if ! grep -q "^UUID=${uuid} " "$fstab" 2> /dev/null; then
        # A last line without its newline would run into the new one.
        nl=""
        [ ! -s "$fstab" ] || [ -z "$(tail -c 1 "$fstab")" ] || nl='\n'
        printf "${nl}UUID=%s %s ext4 defaults,nofail 0 2\n" "$uuid" "$FB_DATA_DIR" >> "$fstab" \
            || fb_fail "Could not add the data disk to /etc/fstab."
    fi
    systemctl daemon-reload || fb_fail "systemctl daemon-reload failed."
    mountpoint -q "$mnt" || mount "$mnt" || fb_fail "mount ${FB_DATA_DIR} failed."
    mountpoint -q "$mnt" || fb_fail "The data disk did not mount at ${FB_DATA_DIR}."
}

# fbv_trusted_nodes -- the hubs file the printed key generation names, checked
# with the env file, before the data disk or anything else changes.
fbv_trusted_nodes() {
    local f
    fb_step trusted-nodes "the trusted nodes file ${TN_FB_TRUSTED_NODES:-(none given)}"
    if [ -z "$TN_FB_TRUSTED_NODES" ]; then
        fb_log "No trusted nodes file was given; copy it to this host before key generation and name its path there."
        return 0
    fi
    f="${FB_ROOT}${TN_FB_TRUSTED_NODES}"
    if [ ! -f "$f" ] || [ ! -r "$f" ] || [ ! -s "$f" ]; then
        fb_fail "The trusted nodes file ${TN_FB_TRUSTED_NODES} is missing, unreadable or empty." nochange
    fi
}

main() {
    fb_init validator
    fbv_trusted_nodes
    fb_apt_lock_timeout
    fb_cve_2026_31431
    fb_swap_off
    fbv_data_disk
    fb_install_node_scripts setup-node.sh
    fb_done "The host is ready: the data disk is mounted at ${FB_DATA_DIR} and the node scripts are in ${FB_SCRIPTS_DIR#"$FB_ROOT"}. Next: the key generation and firewall commands that terraform output next_steps prints, run on this host."
}

main "$@"
