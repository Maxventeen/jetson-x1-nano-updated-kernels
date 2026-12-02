#!/usr/bin/env bash
# Run ON THE NANO as root, on either kernel: installs the mainline display setup. Changes
# nothing on stock 4.9 boots (the service exits at once there).
#   sudo ./install-display.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
[[ $EUID -eq 0 ]] || { echo "!! run with sudo" >&2; exit 1; }
install -m 0644 "$HERE/xorg.conf.mainline" /etc/X11/xorg.conf.mainline
install -m 0755 "$HERE/nano-mainline-display" /usr/local/sbin/nano-mainline-display
install -m 0644 "$HERE/nano-mainline-display.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable nano-mainline-display.service
echo "installed. On a mainline boot it runs before gdm; now: systemctl start nano-mainline-display && systemctl restart gdm"
