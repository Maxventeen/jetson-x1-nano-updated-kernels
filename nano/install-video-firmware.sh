#!/usr/bin/env bash
# Run ON THE NANO as root (either kernel). NVIDIA's r36 tegra-drm loads the T210 engine firmware
# under mainline-style names; L4T 32.7.6 (nvidia-l4t-firmware) ships the same engines' firmware
# under its own names in /lib/firmware/tegra21x/. Adds symlinks; changes nothing for stock 4.9.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "!! run with sudo" >&2; exit 1; }
S=/lib/firmware/tegra21x; D=/lib/firmware/nvidia/tegra210
mkdir -p "$D"
for m in "nvdec.bin:nvhost_nvdec020_ns.fw" "nvenc.bin:nvhost_nvenc050.fw" \
         "nvjpg.bin:nvhost_nvjpg010.fw" "vic04_ucode.bin:vic04_ucode.bin"; do
  dst=${m%%:*}; src=${m#*:}
  [[ -f $S/$src ]] || { echo "!! missing $S/$src" >&2; exit 1; }
  ln -sfn "../../tegra21x/$src" "$D/$dst"
  echo "$D/$dst -> $src ($(stat -Lc %s "$D/$dst") bytes)"
done
