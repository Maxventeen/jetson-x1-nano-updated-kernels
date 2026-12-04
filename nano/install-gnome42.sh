#!/usr/bin/env bash
# Run ON THE NANO as root (any kernel), from the repository's nano/ folder:
#   sudo bash nano/install-gnome42.sh [--enable]
# The desktop runs as the user who ran sudo; set NANO_USER=<name> to pick another. Installs the GNOME 42 on NVIDIA GL session for the mainline kernel:
#   /etc/udev/rules.d/99-nano-mainline-gpu.rules   nvgpu nodes for the video group
#   /opt/jammy/opt/nano-gpu/libgbm-modifier-shim.so  built inside the 22.04 tree
#   /usr/local/bin/nano-gnome42, /etc/systemd/system/nano-gnome42.service
#   /usr/local/sbin/nano-mainline-gpu (+ .service, enabled), /usr/local/sbin/nano-oot-load,
#   /usr/local/sbin/nano-gpu-devfreq (GPU governor + clock cap, run by the udev rule)
#   nano-mainline-flag.service (/run/nano-mainline on *-nano), nano-jammy-packagekit.service
#   (22.04 PackageKit for GNOME Software / pkcon on mainline), /opt/jammy/opt/nano-gpu/bin/sudo
#   (apt through PackageKit inside the session sandbox), the polkit password bridge
# GNOME 42 itself must already be installed in /opt/jammy (see the README's install steps).
#   --enable   mainline boots start GNOME 42 instead of gdm (flag /etc/nano-gnome42.enable).
#              Without it the units are installed but nothing changes at boot.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
JAMMY_SH=${JAMMY_SH:-$HERE/jammy.sh}
[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
NANO_USER=${NANO_USER:-${SUDO_USER:-}}
[[ -n $NANO_USER && $NANO_USER != root ]] && id "$NANO_USER" >/dev/null 2>&1 ||
  { echo "run with sudo as the desktop user, or set NANO_USER=<name>" >&2; exit 1; }
J=/opt/jammy
install -m 0644 "$HERE/99-nano-mainline-gpu.rules" /etc/udev/rules.d/
udevadm control --reload
udevadm trigger --subsystem-match=nvidia-gpu-v2 --subsystem-match=nvidia-gpu-v2-power --action=add || true

mkdir -p $J/opt/nano-gpu $J/root/nano-src
cp "$HERE/gbm-modifier-shim.c" $J/root/nano-src/
chroot $J gcc -O2 -Wall -shared -fPIC -o /opt/nano-gpu/libgbm-modifier-shim.so /root/nano-src/gbm-modifier-shim.c -ldl

install -m 0755 "$HERE/nano-gnome42" /usr/local/bin/nano-gnome42
sed "s/^User=.*/User=$NANO_USER/" "$HERE/nano-gnome42.service" > /etc/systemd/system/nano-gnome42.service
chmod 0644 /etc/systemd/system/nano-gnome42.service
install -m 0644 "$HERE/nano-gnome42-select.service" /etc/systemd/system/
mkdir -p /etc/systemd/system/gdm.service.d
install -m 0644 "$HERE/gdm-nano-gnome42.conf" /etc/systemd/system/gdm.service.d/nano-gnome42.conf
install -m 0755 "$HERE/oot-load.sh" /usr/local/sbin/nano-oot-load
install -m 0755 "$HERE/nano-mainline-gpu" /usr/local/sbin/nano-mainline-gpu
install -m 0755 "$HERE/nano-gpu-devfreq" /usr/local/sbin/nano-gpu-devfreq
install -m 0644 "$HERE/nano-mainline-gpu.service" /etc/systemd/system/
install -m 0644 "$HERE/nano-mainline-flag.service" "$HERE/nano-jammy-packagekit.service" /etc/systemd/system/
mkdir -p $J/opt/nano-gpu/bin
install -m 0755 "$HERE/nano-jammy-sudo" $J/opt/nano-gpu/bin/sudo
"$JAMMY_SH" bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    gnome-software packagekit packagekit-tools appstream \\
    flatpak gnome-software-plugin-flatpak xdg-desktop-portal xdg-desktop-portal-gnome xdg-desktop-portal-gtk >/dev/null"

# polkit password bridge (password prompts in GNOME Software, sudo in the session). nano-gnome42
# bind-mounts the helper into the session, so the session cannot start without it.
install -m 0755 "$HERE/nano-polkit-helper-bridge" /usr/local/sbin/
install -m 0644 "$HERE/nano-polkit-helper.socket" "$HERE/nano-polkit-helper@.service" /etc/systemd/system/
cp "$HERE/polkit-helper-client.c" $J/root/nano-src/
chroot $J gcc -O2 -o /opt/nano-gpu/bin/polkit-agent-helper-1 /root/nano-src/polkit-helper-client.c

systemctl daemon-reload
systemctl enable nano-mainline-gpu.service nano-gnome42.service nano-gnome42-select.service \
    nano-mainline-flag.service nano-jammy-packagekit.service nano-polkit-helper.socket
if [[ ${1:-} == --enable ]]; then
  touch /etc/nano-gnome42.enable
  echo "mainline boots now start GNOME 42 on NVIDIA GL instead of gdm (undo: rm /etc/nano-gnome42.enable)"
fi
echo "done. Try it now (mainline): sudo touch /run/nano-gnome42-active; sudo systemctl stop gdm; sudo systemctl start nano-gnome42"
