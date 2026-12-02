#!/usr/bin/env bash
# on the build host: undo an armed trial boot when mainline never reached userspace
# (so mainline-trial-revert.service never ran and every boot still goes to mainline).
# Put the Nano's SD card in this host, find it with lsblk, then:
#   sudo pc/recover-sd.sh /dev/sdX [--restore-dtb SUFFIX]
# Mounts the card's APP (root) partition, restores extlinux.conf's DEFAULT, clears the flag.
# --restore-dtb SUFFIX: also put back the mainline DTB saved as <dtb>.SUFFIX (e.g. before-nvdec),
# when a device-tree change is what kills mainline.
set -euo pipefail
die() { echo "!! $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run with sudo"
DEV=${1:-}; [[ -b $DEV ]] || die "usage: $0 /dev/sdX [--restore-dtb SUFFIX]   (the whole SD card; check with lsblk)"
DTB_SUFFIX=""
[[ ${2:-} == --restore-dtb ]] && { DTB_SUFFIX=${3:-}; [[ $DTB_SUFFIX =~ ^[A-Za-z0-9_.-]+$ ]] || die "bad DTB suffix"; }
PART=$(lsblk -lnpo NAME,PARTLABEL "$DEV" | awk '$2=="APP"{print $1; exit}')
[[ -n $PART ]] || die "no partition labelled APP on $DEV: is this the Nano's card?"
findmnt -rno TARGET "$PART" >/dev/null && die "$PART is mounted: unmount it first"

MNT=$(mktemp -d)
trap 'umount "$MNT" 2>/dev/null; rmdir "$MNT"' EXIT
mount "$PART" "$MNT"
EXT=$MNT/boot/extlinux/extlinux.conf
FLAG=$MNT/boot/extlinux/mainline-trial
[[ -f $EXT ]] || die "$PART has no /boot/extlinux/extlinux.conf"
ORIG=primary
[[ -f $FLAG ]] && ORIG=$(head -1 "$FLAG")
[[ $ORIG =~ ^[A-Za-z0-9_.-]+$ ]] || ORIG=primary
cp -a "$EXT" "$EXT.bak-recover-$(date +%Y%m%d-%H%M%S)"
sed -i "s/^DEFAULT[ \t].*/DEFAULT $ORIG/" "$EXT"
rm -f "$FLAG"
if [[ -n $DTB_SUFFIX ]]; then
  for b in "$MNT"/boot/dtb/*-nano/*.dtb."$DTB_SUFFIX"; do
    [[ -f $b ]] || die "no mainline DTB saved as *.dtb.$DTB_SUFFIX"
    cp -a "${b%.$DTB_SUFFIX}" "${b%.$DTB_SUFFIX}.failed-$(date +%Y%m%d-%H%M%S)"
    cp -a "$b" "${b%.$DTB_SUFFIX}"
    echo "restored mainline DTB: ${b#$MNT} -> ${b%.$DTB_SUFFIX}"
  done
fi
sync
grep -E '^DEFAULT' "$EXT"
echo "restored. Put the card back in the Nano: it will boot '$ORIG'."
echo "The failed boot's netconsole log (if any) is in the netconsole-*.log that pc/netconsole-listen.sh wrote."
