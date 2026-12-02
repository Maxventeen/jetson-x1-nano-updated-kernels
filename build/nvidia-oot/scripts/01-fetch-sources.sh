#!/usr/bin/env bash
# fetch a Jetson Linux r36.x public sources release (default r36.5.2, JetPack 6.2.x, CUDA 12.6) and unpack the
# out-of-tree driver set (nvidia-oot, nvgpu, hwpm, ...) into a fresh src/r<ver>/, then apply
# patches/r<ver>/*.patch.
# The archive has no published checksum on the download server: its SHA256 is recorded in
# results/ on first download, and checked against that on later runs.
set -euo pipefail
P2="$(cd "$(dirname "$0")/.." && pwd)"
cd "$P2"                                   # results/*.sha256 hold paths relative to build/nvidia-oot/
L4T=${L4T:-36.5.2}                         # e.g. L4T=36.5.2 scripts/01-fetch-sources.sh
URL=https://developer.download.nvidia.com/embedded/L4T/r36_Release_v${L4T#36.}/sources/public_sources.tbz2
DL="downloads/public_sources-r$L4T.tbz2"
SUM="$P2/results/public_sources-r$L4T.sha256"

mkdir -p downloads
[[ -s $DL ]] || { curl -fL --retry 3 -o "$DL.part" "$URL" && mv "$DL.part" "$DL"; }
if [[ -s $SUM ]]; then sha256sum -c "$SUM"
else sha256sum "$DL" > "$SUM"; echo "recorded $(cat "$SUM")"; fi

# public_sources.tbz2 holds one tarball per component, each with a .sha1sum. Take the OOT
# module set, check NVIDIA's sha1, unpack it to src/r<ver>/ (nvidia-oot/, nvgpu/, hwpm/, ...).
OUT="$P2/src/r$L4T"
rm -rf "$OUT"                               # always a fresh, pristine tree + our patches
mkdir -p "$OUT/tmp"
tar -tjf "$DL" > "$P2/results/public_sources-r$L4T.contents.txt"
tar -xjf "$DL" -C "$OUT/tmp" --strip-components=2 \
    Linux_for_Tegra/source/kernel_oot_modules_src.tbz2 Linux_for_Tegra/source/kernel_oot_modules_src.tbz2.sha1sum
# NVIDIA's .sha1sum names a path on their build machine: compare the hash value only.
want=$(awk '{print $1}' "$OUT/tmp/kernel_oot_modules_src.tbz2.sha1sum")
have=$(sha1sum "$OUT/tmp/kernel_oot_modules_src.tbz2" | awk '{print $1}')
[[ $want == "$have" ]] || { echo "!! kernel_oot_modules_src.tbz2 sha1 $have, NVIDIA says $want" >&2; exit 1; }
echo "kernel_oot_modules_src.tbz2: sha1 OK ($have)"
tar -xjf "$OUT/tmp/kernel_oot_modules_src.tbz2" -C "$OUT"
rm -rf "$OUT/tmp"

# Our fixes for newer kernel APIs, in order: patches/r<ver>/NNNN-*.patch
shopt -s nullglob
for p in "$P2/patches/r$L4T"/*.patch; do
  patch -d "$OUT" -p1 --forward --quiet < "$p" || { echo "!! $(basename "$p") does not apply" >&2; exit 1; }
  echo "applied $(basename "$p")"
done
ls "$OUT"
