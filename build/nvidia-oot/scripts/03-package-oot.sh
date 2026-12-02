#!/usr/bin/env bash
# bundle the OOT modules the T210 bring-up needs, plus the Nano-side scripts:
#   out/nano-oot-r<ver>-<kernelrelease>.tar.gz
#     opt/nano-oot/<rel>/*.ko      loaded by hand (oot-load.sh): not in /lib/modules, so nothing
#                                  autoloads them and the in-tree host1x/tegra-drm stay distinct
#     nano/oot-load.sh
# Unpack on the Nano with: sudo tar -xzf <bundle> -C / ./opt
set -euo pipefail
P2="$(cd "$(dirname "$0")/.." && pwd)"
source "$P2/../kernel/scripts/env.sh"
L4T=${L4T:-36.5.2}
SRC="$P2/src/r$L4T"
REL=$(make -s -C "$KSRC" O="$KOUT" kernelrelease)
MODS=(nvhwpm host1x host1x-fence host1x-nvhost nvsciipc mc-utils nvmap tegra-drm governor_pod_scaling nvgpu)
STAGE="$P2/out/stage"; rm -rf "$STAGE"; mkdir -p "$STAGE/opt/nano-oot/$REL" "$STAGE/nano"
for m in "${MODS[@]}"; do
  f=$(find "$SRC" -path "$SRC/out" -prune -o -name "$m.ko" -print | head -1)
  [[ -n $f ]] || { echo "!! $m.ko not built: run 02-build-oot.sh" >&2; exit 1; }
  vm=$(modinfo -F vermagic "$f" | cut -d' ' -f1)
  [[ $vm == "$REL" ]] || { echo "!! $m.ko is for $vm, kernel is $REL" >&2; exit 1; }
  "${CROSS_COMPILE}strip" --strip-debug -o "$STAGE/opt/nano-oot/$REL/$m.ko" "$f"
done
cp "$P2/../../nano/oot-load.sh" "$STAGE/nano/"
TAR="$P2/out/nano-oot-r$L4T-$REL.tar.gz"
tar -C "$STAGE" --owner=0 --group=0 -czf "$TAR" .
( cd "$P2/out" && sha256sum "$(basename "$TAR")" > "$(basename "$TAR").sha256" )
du -sh "$STAGE/opt/nano-oot/$REL" "$TAR"
