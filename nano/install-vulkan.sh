#!/usr/bin/env bash
# Run ON THE NANO as root (any kernel), from the repository's nano/ folder:
#   sudo bash install-vulkan.sh
# Vulkan for the GNOME 42 session (22.04 userspace in /opt/jammy) on NVIDIA's r36 driver:
#   - the Vulkan loader and tools (libvulkan1, vulkan-tools), build deps for the layer;
#   - VK_LAYER_NANO_wsi (nano-wsi-layer.c): an implicit layer that does window-system
#     integration (Wayland wl_shm, X11) itself, because r36's Tegra WSI needs the legacy Tegra
#     display controller (libnvdc, /dev/tegra_dc_ctrl), which mainline does not have.
#     Disable per process with NANO_WSI_DISABLE=1; NANO_WSI_DEBUG=1 logs.
#   - test programs in /opt/nano-gpu: vk-probe (compute), vk-present (swapchain, wayland|xcb).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
JAMMY_SH=${JAMMY_SH:-$HERE/jammy.sh}
# JAMMY_ROOT: build in another 22.04 tree instead of /opt/jammy (the native image build on the
# PC passes its root and runs rootless, with JAMMY_SH=pc/jammy-pc.sh and JAMMY_PC=<root>).
[[ $EUID -eq 0 || -n ${JAMMY_ROOT:-} ]] || { echo "run with sudo" >&2; exit 1; }
J=${JAMMY_ROOT:-/opt/jammy}
mkdir -p $J/root/nano-src $J/opt/nano-gpu $J/usr/share/vulkan/implicit_layer.d
cp "$HERE"/{nano-wsi-layer.c,vk-probe.c,vk-probe.comp,vk-present.c} $J/root/nano-src/
install -m 0644 "$HERE/nano_wsi_layer.json" $J/usr/share/vulkan/implicit_layer.d/

"$JAMMY_SH" bash -c "set -e
  export DEBIAN_FRONTEND=noninteractive
  apt-get install -y --no-install-recommends libvulkan1 libvulkan-dev vulkan-tools glslang-tools \
      libwayland-dev libwayland-bin wayland-protocols libxcb1-dev libx11-dev libx11-xcb-dev >/dev/null
  cd /root/nano-src
  gcc -O2 -Wall -shared -fPIC -fvisibility=hidden -o /opt/nano-gpu/libVkLayer_nano_wsi.so \
      nano-wsi-layer.c -lwayland-client -lxcb -ldl -lpthread
  glslangValidator -V vk-probe.comp -o /opt/nano-gpu/vk-probe.spv >/dev/null
  gcc -O2 -Wall -o /opt/nano-gpu/vk-probe vk-probe.c -lvulkan
  X=/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml
  wayland-scanner client-header \$X xdg-shell-client-protocol.h
  wayland-scanner private-code \$X xdg-shell-protocol.c
  gcc -O2 -Wall -o /opt/nano-gpu/vk-present vk-present.c xdg-shell-protocol.c -lvulkan -lwayland-client -lxcb -lm"

echo "installed: VK_LAYER_NANO_wsi (/opt/nano-gpu/libVkLayer_nano_wsi.so), vk-probe, vk-present"
echo "test (in the GNOME 42 session, e.g. over SSH):"
echo "  WAYLAND_DISPLAY=wayland-0 XDG_RUNTIME_DIR=/run/user/\$(id -u) nano-gnome42 --run /opt/nano-gpu/vk-present wayland"
