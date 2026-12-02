#!/bin/sh
# Run ON THE NANO as your user (not root), mainline booted with the GNOME 42 session running:
#   sh setup-flatpak.sh
# Flathub as a per-user Flatpak remote for the GNOME 42 session (no root service needed; apps go
# to ~/.local/gnome42-nano/share/flatpak, whose exports nano-gnome42 adds to XDG_DATA_DIRS).
# Flatpak apps get their runtime's Mesa (software rendering: no NVIDIA Tegra GL in Flatpak), so
# the session's NVIDIA-only settings are removed for them: inside a runtime they point at files
# that do not exist and would break GL entirely.
set -e
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0} XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
R=/usr/local/bin/nano-gnome42
$R --run flatpak --user remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
$R --run flatpak --user override --unset-env=__EGL_VENDOR_LIBRARY_FILENAMES --unset-env=__GLX_VENDOR_LIBRARY_NAME \
    --unset-env=LD_PRELOAD --unset-env=NANO_GBM_SHIM_LINEAR
$R --run flatpak --user remotes
echo "Flathub ready: install from GNOME Software, or: nano-gnome42 --run flatpak --user install flathub APP-ID"
