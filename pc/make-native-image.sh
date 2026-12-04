#!/usr/bin/env bash
# Run ON THE PC as your normal user, after pc/make-native-rootfs.sh. Packs the native root
# filesystem into an SD card image: GPT with one ext4 partition "APP" at the same place as in
# NVIDIA's SD card image (the board's bootloader lives in its QSPI flash and reads
# /boot/extlinux/extlinux.conf from partition 1), plus the boot menu entry for it.
#   pc/make-native-image.sh [OUT.img]          default: ~/nano-build/jetson-nano-native.img
# Then flash it with balenaEtcher, or: sudo dd if=OUT.img of=/dev/sdX bs=4M conv=fsync status=progress
# The image is only as big as its contents; the first boot grows it to fill the card.
# NANO_APPEND="<args>": extra kernel arguments.
set -euo pipefail
R=${NATIVE_ROOT:-$HOME/nano-build/native}
OUT=${1:-$HOME/nano-build/jetson-nano-native.img}
KREL=6.12.119-nano
START=28672          # first sector of APP, as in NVIDIA's image
die() { echo "!! $*" >&2; exit 1; }
[[ $EUID -ne 0 ]] || die "run as your normal user, not root"
for t in mke2fs dumpe2fs e2fsck sfdisk unshare dd; do command -v $t >/dev/null || die "$t missing"; done
[[ -s $R/boot/Image-$KREL ]] || die "$R has no kernel: run pc/make-native-rootfs.sh first"
[[ ! -e $R/usr/sbin/policy-rc.d ]] || die "$R is unfinished (a make-native-rootfs.sh run did not complete)"
U() { unshare --map-auto --map-root-user -- "$@"; }   # as the tree's root: its owners come out right

PARTUUID=$(cat /proc/sys/kernel/random/uuid)
mkdir -p "$R/boot/extlinux"
cat > "$R/boot/extlinux/extlinux.conf" <<EOF
TIMEOUT 30
DEFAULT ubuntu

MENU TITLE Jetson Nano boot options

LABEL ubuntu
      MENU LABEL Ubuntu 22.04, Linux $KREL
      LINUX /boot/Image-$KREL
      FDT /boot/dtb/$KREL/tegra210-p3450-0000.dtb
      APPEND root=PARTUUID=$PARTUUID rw rootwait rootfstype=ext4 console=ttyS0,115200n8 console=tty0 earlycon loglevel=4 fbcon=map:0 net.ifnames=0 modprobe.blacklist=nouveau,host1x,tegra_drm${NANO_APPEND:+ $NANO_APPEND}
EOF
printf 'PARTUUID=%s\t/\text4\tdefaults,errors=remount-ro\t0\t1\n' "$PARTUUID" > "$R/etc/fstab"
ln -sfn ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"   # the build used the PC's
ln -sfn /etc/machine-id "$R/var/lib/dbus/machine-id"

# Size: contents + 10% + 1 GiB, in MiB
USED=$(U du -sxm "$R" | cut -f1)
MB=$(( USED + USED / 10 + 1024 ))
echo "contents ${USED} MiB -> partition ${MB} MiB"

# ext4 with the stock card's feature set: no 64bit/metadata_csum (the bootloader's U-Boot
# 2020.04 reads it) and nothing newer than Ubuntu 22.04's e2fsprogs 1.46 can check.
FS=$OUT.ext4
rm -f "$FS" "$OUT"
U mke2fs -q -F -t ext4 -b 4096 -I 256 \
  -O ^64bit,^metadata_csum,^metadata_csum_seed,^orphan_file,uninit_bg -d "$R" "$FS" "${MB}M"
FEAT=$(dumpe2fs -h "$FS" 2>/dev/null | sed -n 's/^Filesystem features: *//p')
for f in $FEAT; do
  case $f in has_journal|ext_attr|resize_inode|dir_index|filetype|extent|flex_bg|sparse_super|\
large_file|huge_file|uninit_bg|dir_nlink|extra_isize|needs_recovery) ;;
    *) rm -f "$FS"; die "unexpected ext4 feature '$f' (not in the stock card's set)" ;;
  esac
done
e2fsck -fn "$FS" >/dev/null || die "e2fsck found problems in $FS"
echo "ext4: $FEAT"

# GPT image: APP at $START, the filesystem copied in (sparse)
SECT=$(( MB * 2048 ))
truncate -s $(( (START + SECT + 2048) * 512 )) "$OUT"
sfdisk -q "$OUT" <<EOF
label: gpt
first-lba: 34
start=$START, size=$SECT, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, uuid=$PARTUUID, name="APP"
EOF
dd if="$FS" of="$OUT" bs=1M seek=$(( START / 2048 )) conv=sparse,notrunc status=none
rm -f "$FS"
sfdisk -l "$OUT" | tail -2
echo "image: $OUT ($(( $(stat -c %s "$OUT") / 1048576 )) MiB, root PARTUUID $PARTUUID)"
echo "flash: balenaEtcher, or  sudo dd if=$OUT of=/dev/sdX bs=4M conv=fsync status=progress"
