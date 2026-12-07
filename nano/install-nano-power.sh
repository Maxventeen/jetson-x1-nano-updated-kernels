#!/usr/bin/env bash
# Run ON THE NANO (native Ubuntu 22.04 card) as root, from a copy of this repository:
#   sudo bash nano/install-nano-power.sh
# Installs Nano Power (power use per rail, CPU/GPU limits; "Nano Power" in the app grid, or
# nano-power status / nano-power watch in a terminal):
#   /usr/local/bin/nano-power, /usr/local/sbin/nano-power-set (+ polkit action, desktop entry)
#   /usr/local/sbin/nano-mainline-limits   newer copy (keeps the CPU core count at boot)
# and adds the INA3221 power monitor to the device tree (nano/add-power-monitor.sh) if the
# kernel bundle predates it; reboot once afterwards for measured watts.
# New native images built with pc/make-native-rootfs.sh already have all of this.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
grep -q 'VERSION_ID="22.04"' /etc/os-release ||
  { echo "for the native Ubuntu 22.04 card (on the dual-boot card the desktop runs in a sandbox)" >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive
apt-get install -y -q --no-install-recommends python3-gi gir1.2-gtk-4.0 gir1.2-adw-1 policykit-1 \
  device-tree-compiler >/dev/null
P=$HERE/power
install -m 0755 "$P/nano-power" /usr/local/bin/nano-power
install -m 0755 "$P/nano-power-set" /usr/local/sbin/nano-power-set
install -m 0644 "$P/io.github.maxventeen.nanopower.policy" /usr/share/polkit-1/actions/
install -m 0644 "$P/io.github.maxventeen.NanoPower.desktop" /usr/share/applications/
install -m 0755 "$REPO/build/kernel/nano/nano-mainline-limits.sh" /usr/local/sbin/nano-mainline-limits
update-desktop-database -q /usr/share/applications 2>/dev/null || true
echo "installed: nano-power, nano-power-set"
bash "$HERE/add-power-monitor.sh"
if grep -q ina3221 /sys/class/hwmon/*/name 2>/dev/null; then
  echo "power monitor active: nano-power status"
else
  echo "reboot once for measured power (until then the app estimates)"
fi
