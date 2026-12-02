#!/usr/bin/env bash
# lay out everything that goes onto the Nano and bundle it as one tarball.
#   out/stage/boot/Image-<rel>                     kernel
#   out/stage/boot/dtb/<rel>/tegra210-p3450-0000.dtb   mainline DTB + dt-overlays/*.dtso (own folder; L4T's DTBs untouched)
#   out/stage/lib/modules/<rel>/                    stripped modules
#   out/stage/lib/firmware/nvidia/tegra210/xusb.bin USB 3 firmware (mainline name; L4T lacks it)
#   out/stage/lib/firmware/rtl_nic/rtl8168h-*.fw    Ethernet firmware patch (optional, avoids a warning)
#   out/stage/nano/                                 install, trial-boot and gate-check scripts
set -euo pipefail
P1="$(cd "$(dirname "$0")/.." && pwd)"
source "$P1/scripts/env.sh"

REL=$(make -s -C "$KSRC" O="$KOUT" kernelrelease)
rm -rf "$STAGE"; mkdir -p "$STAGE/boot/dtb/$REL" "$STAGE/nano"

cp "$KOUT/arch/arm64/boot/Image"                    "$STAGE/boot/Image-$REL"
# Base DTB: dt/nano.dts = mainline's board DTS + labels for overlays, with symbols (-@).
# Then device-tree overlays (dt-overlays/NN-*.dtso, in order), merged with the kernel's own
# dtc/fdtoverlay. Both are preprocessed like in-tree DTS, so dt-bindings headers work.
DTC="$KOUT/scripts/dtc/dtc"; FDTOVL="$KOUT/scripts/dtc/fdtoverlay"
dtcpp() { "${CROSS_COMPILE}gcc" -E -nostdinc -undef -D__DTS__ -x assembler-with-cpp -P \
              -I "$KSRC/include" -I "$KSRC/arch/arm64/boot/dts" "$1"; }
dtcpp "$P1/dt/nano.dts" | "$DTC" -q -@ -I dts -O dtb -o "$STAGE/boot/dtb/$REL/$DTB_NAME" -
shopt -s nullglob
for o in "$P1"/dt-overlays/*.dtso; do
  b="$KOUT/$(basename "${o%.dtso}").dtbo"
  dtcpp "$o" | "$DTC" -q -@ -I dts -O dtb -o "$b" -
  "$FDTOVL" -i "$STAGE/boot/dtb/$REL/$DTB_NAME" -o "$STAGE/boot/dtb/$REL/$DTB_NAME.tmp" "$b"
  mv "$STAGE/boot/dtb/$REL/$DTB_NAME.tmp" "$STAGE/boot/dtb/$REL/$DTB_NAME"
  echo "overlay: $(basename "$o")"
done
make -C "$KSRC" O="$KOUT" INSTALL_MOD_PATH="$STAGE" INSTALL_MOD_STRIP=1 DEPMOD=/bin/true modules_install >/dev/null
rm -f "$STAGE/lib/modules/$REL/build"               # symlink to this host's build dir; meaningless on the Nano

# Firmware from this host's linux-firmware packages (decompressed: no FW_LOADER_COMPRESS needed)
FW=/usr/lib/firmware
mkdir -p "$STAGE/lib/firmware/nvidia/tegra210" "$STAGE/lib/firmware/rtl_nic"
zstd -dqf "$FW/nvidia/tegra210/xusb.bin.zst" -o "$STAGE/lib/firmware/nvidia/tegra210/xusb.bin"
for f in "$FW"/rtl_nic/rtl8168h-*.fw.zst; do
  zstd -dqf "$f" -o "$STAGE/lib/firmware/rtl_nic/$(basename "${f%.zst}")"
done

cp "$P1"/nano/{install-on-nano.sh,mainline-check.sh,trial-boot.sh,mainline-trial-revert.sh,mainline-trial-revert.service,netconsole-nm.conf,nano-mainline-limits.sh,nano-mainline-limits.service} "$STAGE/nano/"
echo "$REL" > "$STAGE/nano/KERNELRELEASE"

TAR="$P1/out/nano-$REL.tar.gz"
tar -C "$STAGE" --owner=0 --group=0 -czf "$TAR" .
( cd "$P1/out" && sha256sum "$(basename "$TAR")" > "$(basename "$TAR").sha256" )
echo "packaged $REL"
du -sh "$STAGE/boot/Image-$REL" "$STAGE/lib/modules/$REL" "$TAR"
