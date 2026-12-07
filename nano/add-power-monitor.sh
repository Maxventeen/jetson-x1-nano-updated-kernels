#!/usr/bin/env bash
# Run ON THE NANO as root: sudo bash nano/add-power-monitor.sh [DTB]
# Adds the module's INA3221 power monitor to the mainline device tree (overlay
# build/kernel/dt-overlays/40-ina3221.dtso), for kernel bundles built before it was part of
# them. Takes effect at the next boot; then nano-power shows measured watts per rail.
# DTB: default /boot/dtb/6.12.119-nano/tegra210-p3450-0000.dtb. Keeps a copy as DTB.orig the
# first time; does nothing if the DTB already has the node. Needs dtc/fdtoverlay
# (apt install device-tree-compiler). OVERLAY=<.dtso>: another overlay file.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KREL=6.12.119-nano
DTB=${1:-/boot/dtb/$KREL/tegra210-p3450-0000.dtb}
OVERLAY=${OVERLAY:-$HERE/../build/kernel/dt-overlays/40-ina3221.dtso}
NODE=/host1x@50000000/i2c@546c0000   # the VI I2C bus, where the INA3221 sits
die() { echo "!! $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run with sudo"
for t in dtc fdtoverlay fdtget; do command -v $t >/dev/null || die "$t missing: apt install device-tree-compiler"; done
[[ -f $DTB ]] || die "no $DTB"
[[ -f $OVERLAY ]] || die "no $OVERLAY"
if fdtget -l "$DTB" $NODE 2>/dev/null | grep -qx 'power-sensor@40'; then
  echo "$DTB already has the power monitor"; exit 0
fi
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
dtc -q -@ -I dts -O dtb -o "$T/o.dtbo" "$OVERLAY"
fdtoverlay -i "$DTB" -o "$T/new.dtb" "$T/o.dtbo"
fdtget -l "$T/new.dtb" $NODE | grep -qx 'power-sensor@40' || die "overlay did not apply"
[[ -e $DTB.orig ]] || cp -p "$DTB" "$DTB.orig"
cp "$T/new.dtb" "$DTB.new" && sync && mv "$DTB.new" "$DTB" && sync
echo "power monitor added to $DTB (original: $DTB.orig); reboot to use it"
