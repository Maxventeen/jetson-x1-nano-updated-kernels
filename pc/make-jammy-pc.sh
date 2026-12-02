#!/usr/bin/env bash
# Run ON THE PC as your normal user: build a PC-side twin of the Nano's /opt/jammy (Ubuntu
# 22.04.5 arm64 base, NVIDIA's r36.5 repo) for building arm64 software with jammy-pc.sh,
# without loading the Nano. Same base tarball, sources and L4T version as
# nano/make-jammy.sh. The L4T libraries are unpacked, not installed (their maintainer
# scripts expect an Orin board). Idempotent.
#   pc/make-jammy-pc.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
R=${JAMMY_PC:-$HOME/nano-build/jammy}
DL=${JAMMY_PC_DL:-$HOME/nano-build/downloads}
L4T_VER=36.5.2-20260716114719
BASE=ubuntu-base-22.04.5-base-arm64.tar.gz
URL=https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release
mkdir -p "$DL" "$R"; cd "$DL"

echo "== Ubuntu base"
[[ -s $BASE ]] || curl -fsSLO "$URL/$BASE"
curl -fsSL -o SHA256SUMS "$URL/SHA256SUMS"
grep " \*\?$BASE\$" SHA256SUMS | sed 's/ \*/  /' | sha256sum -c -
if [[ ! -x $R/bin/bash ]]; then
  # extract as namespace root so file owners come out right
  unshare --map-auto --map-root-user -- tar -xzf "$DL/$BASE" -C "$R"
fi
cat > "$R/etc/apt/sources.list" <<'SRC'
deb http://ports.ubuntu.com/ubuntu-ports jammy main universe
deb http://ports.ubuntu.com/ubuntu-ports jammy-updates main universe
deb http://ports.ubuntu.com/ubuntu-ports jammy-security main universe
SRC
J() { "$HERE/jammy-pc.sh" "$@"; }

echo "== base packages"
J apt-get update -q
J env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    ca-certificates curl gnupg build-essential git cmake pkg-config file

echo "== NVIDIA Jetson r36.5 repo"
curl -fsSL https://repo.download.nvidia.com/jetson/jetson-ota-public.asc -o "$R/etc/apt/trusted.gpg.d/jetson-ota-public.asc"
cat > "$R/etc/apt/sources.list.d/nvidia-l4t-r36.5.list" <<'SRC'
deb https://repo.download.nvidia.com/jetson/common r36.5 main
deb https://repo.download.nvidia.com/jetson/t234 r36.5 main
SRC
J apt-get update -q
J env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends cuda-cudart-dev-12-6
[[ -e $R/usr/local/cuda || -L $R/usr/local/cuda ]] || ln -s cuda-12.6 "$R/usr/local/cuda"

echo "== L4T r36.5.2 libraries for linking (unpacked)"
J sh -c "mkdir -p /var/cache/l4t && cd /var/cache/l4t && for p in nvidia-l4t-core nvidia-l4t-cuda \
    nvidia-l4t-multimedia nvidia-l4t-multimedia-utils nvidia-l4t-jetson-multimedia-api; do
  ls \${p}_*.deb >/dev/null 2>&1 || apt-get download -q \$p=$L4T_VER; done
  for d in /var/cache/l4t/*.deb; do dpkg-deb -x \$d /; done
  echo /usr/lib/aarch64-linux-gnu/nvidia > /etc/ld.so.conf.d/nvidia-tegra.conf; ldconfig
  ls /usr/lib/aarch64-linux-gnu/nvidia/libnvbufsurface.so /usr/src/jetson_multimedia_api/include/NvVideoDecoder.h"
du -sh "$R" 2>/dev/null || true
