#!/usr/bin/env bash
# Run INSIDE /opt/jammy. Adds JetPack 6's 3D driver (r36.5.2 nvidia-l4t-3d-core, unpacked: its
# maintainer scripts expect Orin) behind glvnd, plus EGL/GLES development headers.
set -euo pipefail
DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends libegl-dev libgles-dev libglvnd-dev >/dev/null
cd /root/nano-src/debs && dpkg-deb -x nvidia-l4t-3d-core_*.deb /
echo /usr/lib/aarch64-linux-gnu/tegra-egl > /etc/ld.so.conf.d/zz-nvidia-tegra-egl.conf
mkdir -p /usr/share/glvnd/egl_vendor.d
[ -e /usr/share/glvnd/egl_vendor.d/10_nvidia.json ] || cp /usr/lib/aarch64-linux-gnu/tegra-egl/nvidia.json /usr/share/glvnd/egl_vendor.d/10_nvidia.json
ldconfig
ldconfig -p | grep -E "libEGL_nvidia|libGLESv2_nvidia|libnvidia-eglcore" | head
cd /root/nano-src && gcc -O2 -o egl-probe egl-probe.c -lEGL -lGLESv2 && echo built egl-probe
