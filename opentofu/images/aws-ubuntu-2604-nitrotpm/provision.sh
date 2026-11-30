#!/usr/bin/env bash
# Runs as root on the builder. Upgrades the OS, installs the TPM userspace
# libraries systemd-creds needs, then clones the root disk onto the surrogate
# volume that becomes the AMI root. Any unmet expectation fails the build.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
APT=(apt-get -y -o DPkg::Lock::Timeout=300)

die() {
  echo "FATAL: $*" >&2
  exit 1
}

cloud-init status --wait >/dev/null || true
"${APT[@]}" update
"${APT[@]}" upgrade

# Resolve the current package name of each library (the t64 suffix and the
# versioned esys name change between releases) and refuse to guess.
resolve() {
  local regex=$1 cand
  mapfile -t found < <(apt-cache pkgnames | grep -E "$regex" | sort -u)
  [ "${#found[@]}" -eq 1 ] || die "expected exactly one package matching ${regex}, found: ${found[*]:-none}"
  cand=$(apt-cache policy "${found[0]}" | awk '/Candidate:/ {print $2}')
  { [ -n "$cand" ] && [ "$cand" != "(none)" ]; } || die "${found[0]} has no install candidate"
  printf '%s\n' "${found[0]}"
}
PKGS=(
  "$(resolve '^libtss2-esys-[0-9.]+-0(t64)?$')"
  "$(resolve '^libtss2-rc0(t64)?$')"
  "$(resolve '^libtss2-tcti-device0(t64)?$')"
)
echo "Installing: ${PKGS[*]}"
"${APT[@]}" install --no-install-recommends "${PKGS[@]}"

for p in "${PKGS[@]}"; do
  dpkg-query -W -f='${Status}\n' "$p" | grep -q '^install ok installed$' || die "$p is not installed"
done
for so in libtss2-esys.so.0 libtss2-rc.so.0 libtss2-tcti-device.so.0; do
  ldconfig -p | grep -q "$so" || die "$so is not in the loader cache"
done
command -v systemd-creds >/dev/null || die "systemd-creds is not installed on this image"

# Clone the live root disk onto the surrogate volume.
root_part=$(findmnt -no SOURCE /)
src=/dev/$(lsblk -no PKNAME "$root_part")
mapfile -t others < <(lsblk -dnpo NAME,TYPE | awk -v s="$src" '$2 == "disk" && $1 != s {print $1}')
[ "${#others[@]}" -eq 1 ] || die "expected exactly one surrogate disk, found: ${others[*]:-none}"
dst=${others[0]}
[ "$(blockdev --getsize64 "$src")" -eq "$(blockdev --getsize64 "$dst")" ] ||
  die "surrogate disk size differs from the source root disk; set root_volume_size_gib to match"

sync
dd if="$src" of="$dst" bs=4M conv=fsync status=none
partprobe "$dst"
udevadm settle

dst_root="${dst}p$(cat "/sys/class/block/$(basename "$root_part")/partition")"
[ "$(blkid -s TYPE -o value "$dst_root")" = "ext4" ] || die "$dst_root is not ext4"
# The copy was taken from a mounted filesystem: replay and check it.
e2fsck -fp "$dst_root"

# Strip build-time state from the copy only.
mnt=$(mktemp -d)
mount "$dst_root" "$mnt"
rm -f "$mnt"/etc/ssh/ssh_host_* "$mnt"/home/*/.ssh/authorized_keys "$mnt"/root/.ssh/authorized_keys \
  "$mnt"/home/*/.bash_history "$mnt"/root/.bash_history
rm -rf "$mnt"/var/lib/cloud/* "$mnt"/var/log/cloud-init*.log "$mnt"/var/lib/apt/lists/* \
  "$mnt"/var/cache/apt/archives/*.deb "$mnt"/var/log/journal/*
: >"$mnt/etc/machine-id"
[ -L "$mnt/var/lib/dbus/machine-id" ] || rm -f "$mnt/var/lib/dbus/machine-id"
sync
umount "$mnt"
rmdir "$mnt"
echo "Surrogate root ready on $dst_root"
