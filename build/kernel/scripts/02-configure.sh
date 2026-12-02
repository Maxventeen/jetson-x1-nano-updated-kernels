#!/usr/bin/env bash
# arm64 defconfig + config/nano.config, built out-of-tree in build/.
# Fails if any option in the fragment didn't end up as requested (e.g. a dependency was missing).
set -euo pipefail
P1="$(cd "$(dirname "$0")/.." && pwd)"
source "$P1/scripts/env.sh"
command -v bc >/dev/null || { echo "!! 'bc' is required: sudo pacman -S bc" >&2; exit 1; }
command -v "${CROSS_COMPILE}gcc" >/dev/null || { echo "!! cross compiler missing (${CROSS_COMPILE}gcc): run scripts/00-toolchain.sh" >&2; exit 1; }
"${CROSS_COMPILE}gcc" --version | head -1

mkdir -p "$KOUT"

# Firmware embedded in the Image (CONFIG_EXTRA_FIRMWARE in nano.config): r8169's RTL8168H patch,
# decompressed from this host's linux-firmware into firmware/. The path is host-specific, so it
# goes in a generated fragment, not in nano.config.
FWDIR="$P1/firmware"
mkdir -p "$FWDIR/rtl_nic"
for f in $(sed -n 's/^CONFIG_EXTRA_FIRMWARE="\(.*\)"$/\1/p' "$P1/config/nano.config"); do
  src=/usr/lib/firmware/$f.zst
  [[ -f $src ]] || { echo "!! $src missing (linux-firmware-realtek package?)" >&2; exit 1; }
  zstd -dqf "$src" -o "$FWDIR/$f"
done
echo "CONFIG_EXTRA_FIRMWARE_DIR=\"$FWDIR\"" > "$KOUT/host.config"

make -C "$KSRC" O="$KOUT" defconfig
"$KSRC/scripts/kconfig/merge_config.sh" -m -O "$KOUT" "$KOUT/.config" "$P1/config/nano.config" "$KOUT/host.config"
make -C "$KSRC" O="$KOUT" olddefconfig

# Verify every fragment line landed.
bad=0
while IFS= read -r line; do
  [[ $line =~ ^(CONFIG_[A-Z0-9_]+)=(.*)$ ]] || [[ $line =~ ^#\ (CONFIG_[A-Z0-9_]+)\ is\ not\ set$ ]] || continue
  sym=${BASH_REMATCH[1]}
  if [[ $line == \#* ]]; then
    grep -qE "^$sym=" "$KOUT/.config" && { echo "!! $sym should be unset"; bad=1; }
  else
    grep -qxF "$line" "$KOUT/.config" || { echo "!! wanted '$line', got '$(grep -E "^(# )?$sym[= ]" "$KOUT/.config")'"; bad=1; }
  fi
done < "$P1/config/nano.config"
((bad)) && exit 1
cp "$KOUT/.config" "$P1/results/config-$KVER_TAG$NANO_SUFFIX"
# (not "make kernelrelease": include/config/auto.conf is only refreshed by the build's syncconfig)
echo "config OK -> results/config-$KVER_TAG$NANO_SUFFIX ($(make -s -C "$KSRC" O="$KOUT" kernelversion)$(sed -n 's/^CONFIG_LOCALVERSION="\(.*\)"$/\1/p' "$KOUT/.config"))"
