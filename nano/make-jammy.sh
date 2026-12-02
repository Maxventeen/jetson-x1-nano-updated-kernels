#!/usr/bin/env bash
# Run ON THE NANO as root. Builds the userspace: Ubuntu 22.04.5 arm64 base in /opt/jammy
# (the 18.04 system is untouched), CUDA 12.6 from NVIDIA's r36.5 Jetson repo, and the r36.5.2
# L4T driver libraries (libcuda, libnvrm_*) UNPACKED rather than installed: their maintainer
# scripts expect an Orin (t234) board. Idempotent; logs to stdout.
#   sudo ./make-jammy.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
R=/opt/jammy
L4T_VER=36.5.2-20260716114719
BASE=ubuntu-base-22.04.5-base-arm64.tar.gz
URL=https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release
DL=/opt/jammy-downloads
[[ $EUID -eq 0 ]] || { echo "!! run with sudo" >&2; exit 1; }
mkdir -p "$DL"; cd "$DL"

echo "== Ubuntu base"
[[ -s $BASE ]] || curl -fsSLO "$URL/$BASE"
curl -fsSL -o SHA256SUMS "$URL/SHA256SUMS"; curl -fsSL -o SHA256SUMS.gpg "$URL/SHA256SUMS.gpg"
if gpgv --keyring /usr/share/keyrings/ubuntu-archive-keyring.gpg SHA256SUMS.gpg SHA256SUMS 2>/dev/null; then
  echo "SHA256SUMS: good signature (ubuntu-archive-keyring)"
else
  echo "SHA256SUMS: signature NOT verified with ubuntu-archive-keyring (checksum still checked)"
fi
grep " \*\?$BASE\$" SHA256SUMS | sed 's/ \*/  /' | sha256sum -c -

if [[ ! -x $R/bin/bash ]]; then
  mkdir -p "$R"; tar -xzf "$BASE" -C "$R"
fi
cat > "$R/etc/apt/sources.list" <<'SRC'
deb http://ports.ubuntu.com/ubuntu-ports jammy main universe
deb http://ports.ubuntu.com/ubuntu-ports jammy-updates main universe
deb http://ports.ubuntu.com/ubuntu-ports jammy-security main universe
SRC
J() { "$HERE/jammy.sh" "$@"; }

echo "== base packages"
J apt-get update -q
DEBIAN_FRONTEND=noninteractive J apt-get install -y -q --no-install-recommends \
    ca-certificates curl gnupg build-essential strace file pciutils

echo "== NVIDIA Jetson r36.5 repo"
curl -fsSL https://repo.download.nvidia.com/jetson/jetson-ota-public.asc -o "$R/etc/apt/trusted.gpg.d/jetson-ota-public.asc"
cat > "$R/etc/apt/sources.list.d/nvidia-l4t-r36.5.list" <<'SRC'
deb https://repo.download.nvidia.com/jetson/common r36.5 main
deb https://repo.download.nvidia.com/jetson/t234 r36.5 main
SRC
J apt-get update -q

echo "== CUDA 12.6 toolkit pieces (board-independent packages)"
DEBIAN_FRONTEND=noninteractive J apt-get install -y -q --no-install-recommends \
    cuda-nvcc-12-6 cuda-cudart-dev-12-6 cuda-driver-dev-12-6
[[ -e $R/usr/local/cuda ]] || ln -s cuda-12.6 "$R/usr/local/cuda"

echo "== L4T r36.5.2 driver libraries (unpacked, maintainer scripts NOT run)"
mkdir -p "$R/var/cache/l4t"
for p in nvidia-l4t-core nvidia-l4t-cuda; do
  J sh -c "cd /var/cache/l4t && apt-get download -q $p=$L4T_VER"
done
for d in "$R"/var/cache/l4t/*.deb; do dpkg-deb -x "$d" "$R"; echo "unpacked $(basename "$d")"; done
echo /usr/lib/aarch64-linux-gnu/nvidia > "$R/etc/ld.so.conf.d/nvidia-tegra.conf"
J ldconfig
J sh -c 'ldconfig -p | grep -E "libcuda\.so|libnvrm_gpu|libnvrm_mem|libnvrm_host1x" ; nvcc --version | tail -2'
du -sh "$R"
