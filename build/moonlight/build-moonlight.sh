#!/usr/bin/env bash
# Build a Moonlight client that decodes on NVDEC, inside an Ubuntu 22.04 arm64 tree with
# NVIDIA's r36.5 userspace. Two places it can run:
#   On the PC (fast, recommended), in the twin tree from pc/make-jammy-pc.sh:
#     JOBS=$(nproc) build/moonlight/build-moonlight.sh --pc
#   On the Nano as root, in /opt/jammy (slow; full load has powered the board off):
#     sudo bash build/moonlight/build-moonlight.sh [SRC]
# Steps:
#   1. build dependencies (Qt 6.2, SDL2, opus, ...);
#   2. NVIDIA's r36.5 Jetson Multimedia API headers (unpacked from NVIDIA's deb);
#   3. libnvmpi from Keylost/jetson-ffmpeg (NVIDIA's V4L2 decoder -> FFmpeg), with
#      build/moonlight/jetson-ffmpeg-*.patch;
#   4. FFmpeg (FF_TAG) patched with ffpatch.sh, --enable-nvmpi: decoders h264_nvmpi and
#      hevc_nvmpi, which moonlight-qt already tries;
#   5. moonlight-qt: SRC (a checkout on the host, or a git URL) at ML_REF.
# Everything installs under /usr/local in the tree. Each step leaves a stamp in
# <tree>/root/build/.stamps, so a rerun resumes after the last finished step.
# Log: <tree>/root/build/build.log. Install on the Nano with pc/push-moonlight.sh.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
if [[ ${1:-} == --pc ]]; then
  shift
  J=${JAMMY_PC:-$HOME/nano-build/jammy}
  JAMMY=${JAMMY_SH:-$HERE/../../pc/jammy-pc.sh}
  SRC=${1:-https://github.com/moonlight-stream/moonlight-qt.git}
else
  [[ $EUID -eq 0 ]] || { echo "run with sudo (or --pc on the PC)" >&2; exit 1; }
  J=/opt/jammy
  JAMMY=${JAMMY_SH:-$HERE/../../nano/jammy.sh}
  SRC=${1:-https://github.com/moonlight-stream/moonlight-qt.git}
fi
B=$J/root/build
JOBS=${JOBS:-4}
FF_TAG=${FF_TAG:-n7.1}
ML_REF=${ML_REF:-990229fb}          # the Nano's checkout (v6.2.0-94-g990229fb)
MMAPI_VER=${MMAPI_VER:-36.5.2-20260716114719}
mkdir -p "$B/.stamps"
exec > >(tee -a "$B/build.log") 2>&1
jr() { "$JAMMY" bash -c "set -euo pipefail; export PKG_CONFIG_PATH=/usr/local/lib/pkgconfig; $*"; }
step() { [[ -e "$B/.stamps/$1" ]] && { echo "== $1: done earlier"; return 1; }; echo "== $1 ($(date +%T))"; }
done_() { touch "$B/.stamps/$1"; }

if step deps; then
  jr "export DEBIAN_FRONTEND=noninteractive; apt-get update -qq
      apt-get install -y -q --no-install-recommends build-essential cmake git pkg-config ca-certificates \
        libdrm-dev libegl-dev libgles-dev libwayland-dev libx11-dev libssl-dev libopus-dev \
        libsdl2-dev libsdl2-ttf-dev \
        qt6-base-dev qt6-base-dev-tools libqt6opengl6-dev qt6-declarative-dev libqt6svg6-dev qt6-wayland \
        qml6-module-qtquick-controls qml6-module-qtquick-templates qml6-module-qtquick-layouts \
        qml6-module-qtqml-workerscript qml6-module-qtquick-window qml6-module-qtquick >/dev/null
      apt-get clean"
  done_ deps
fi

if step mmapi; then
  jr "test -e /usr/src/jetson_multimedia_api/include/NvVideoDecoder.h || {
        mkdir -p /var/cache/l4t; cd /var/cache/l4t
        apt-get download -q nvidia-l4t-jetson-multimedia-api=$MMAPI_VER
        dpkg-deb -x nvidia-l4t-jetson-multimedia-api_*.deb /; }
      ls /usr/src/jetson_multimedia_api/include/NvVideoDecoder.h"
  done_ mmapi
fi

if step nvmpi; then
  # our fixes to jetson-ffmpeg (build/moonlight/jetson-ffmpeg-*.patch)
  rm -rf "$B/patches"; mkdir -p "$B/patches"; cp "$HERE"/jetson-ffmpeg-*.patch "$B/patches/"
  jr "cd /root/build; rm -rf jetson-ffmpeg; git clone -q --depth 1 https://github.com/Keylost/jetson-ffmpeg.git
      cd jetson-ffmpeg; git log -1 --format='jetson-ffmpeg %h %cd' --date=short
      for p in /root/build/patches/jetson-ffmpeg-*.patch; do git apply \$p; echo applied \$(basename \$p); done
      mkdir build; cd build; cmake -DCMAKE_INSTALL_PREFIX=/usr/local .. >/dev/null
      make -j$JOBS >/dev/null; make install >/dev/null; ldconfig"
  done_ nvmpi
fi

if step ffmpeg; then
  jr "cd /root/build; rm -rf ffmpeg; git clone -q --depth 1 -b $FF_TAG https://github.com/FFmpeg/FFmpeg.git ffmpeg
      cd jetson-ffmpeg; ./ffpatch.sh ../ffmpeg
      cd ../ffmpeg; ./configure --prefix=/usr/local --enable-shared --disable-static --disable-doc \
        --enable-nvmpi --enable-libdrm >/dev/null
      make -j$JOBS >/dev/null; make install >/dev/null; ldconfig
      /usr/local/bin/ffmpeg -hide_banner -decoders 2>/dev/null | grep nvmpi"
  done_ ffmpeg
fi

if step moonlight; then
  rm -rf "$B/moonlight-qt"
  if [[ -d $SRC ]]; then
    git clone -q "$SRC" "$B/moonlight-qt"
  else
    jr "git clone -q $SRC /root/build/moonlight-qt"
  fi
  jr "cd /root/build/moonlight-qt; git checkout -q $ML_REF; git submodule update --init --recursive -q
      git log -1 --format='moonlight-qt %h %cd' --date=short
      qmake6 PREFIX=/usr/local moonlight-qt.pro >/dev/null
      make -j$JOBS >/dev/null; make install >/dev/null"
  done_ moonlight
fi

echo "== all done ($(date +%T)): <tree>/usr/local/bin/moonlight"
