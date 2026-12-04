#!/usr/bin/env bash
# Run ON THE NANO as root (any kernel):  sudo bash build-egl-wayland.sh
# Native Wayland GL clients (es2gears_wayland, GTK4 GL, ...) on NVIDIA's EGL under GNOME 42.
# r36's egl-wayland 1.1.11 finds the GPU only through the compositor's wl_drm global, which
# GNOME 42 does not offer with NVIDIA's EGL, so eglInitialize fails. 1.1.13 reads the
# linux-dmabuf v4 feedback main device instead. Builds NVIDIA's open-source egl-wayland 1.1.13
# inside /opt/jammy, installs it under /usr/local and points NVIDIA's Wayland EGL platform file
# at it (r36's original is kept as nvidia_wayland.json.r36; restore it to undo).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
JAMMY_SH=${JAMMY_SH:-$HERE/jammy.sh}
# JAMMY_ROOT: build in another 22.04 tree instead of /opt/jammy (the native image build on the
# PC passes its root and runs rootless, with JAMMY_SH=pc/jammy-pc.sh and JAMMY_PC=<root>).
[[ $EUID -eq 0 || -n ${JAMMY_ROOT:-} ]] || { echo "run with sudo" >&2; exit 1; }
J=${JAMMY_ROOT:-/opt/jammy}
V=1.1.13
SHA=667561d794561d55d85b1273b2fe4def3f360e0ad27833d099e4f100f2244e48
SRC=$J/root/src
T=$SRC/egl-wayland-$V.tar.gz
mkdir -p "$SRC"
[[ -f $T ]] || curl -fsSL -o "$T" "https://github.com/NVIDIA/egl-wayland/archive/refs/tags/$V.tar.gz"
echo "$SHA  $T" | sha256sum -c -
rm -rf "$SRC/egl-wayland-$V"
tar -xzf "$T" -C "$SRC"

"$JAMMY_SH" bash -c "set -e
  export DEBIAN_FRONTEND=noninteractive
  apt-get install -y --no-install-recommends meson ninja-build pkg-config libwayland-dev \
      libwayland-egl-backend-dev wayland-protocols libegl-dev eglexternalplatform-dev libdrm-dev >/dev/null
  cd /root/src/egl-wayland-$V
  rm -rf build
  meson setup build --prefix=/usr/local --buildtype=release >/dev/null
  ninja -C build >/dev/null
  ninja -C build install >/dev/null
  ldconfig"

LIB=/usr/local/lib/aarch64-linux-gnu/libnvidia-egl-wayland.so.1
[[ -e $J$LIB ]] || { echo "!! $LIB was not installed" >&2; exit 1; }
F=$J/usr/share/egl/egl_external_platform.d/nvidia_wayland.json
[[ -f $F.r36 ]] || cp "$F" "$F.r36"
cat > "$F" <<EOF
{
    "file_format_version" : "1.0.0",
    "ICD" : {
        "library_path" : "$LIB"
    }
}
EOF
echo "egl-wayland $V installed: $(readlink -f "$J$LIB" | sed "s|^$J||")"
echo "NVIDIA Wayland EGL platform -> $LIB (undo: cp $F.r36 $F)"
