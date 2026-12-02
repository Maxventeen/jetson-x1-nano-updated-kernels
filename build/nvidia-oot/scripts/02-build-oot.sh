#!/usr/bin/env bash
# build NVIDIA's r36.x (default r36.5.2) out-of-tree module set (hwpm, nvidia-oot, nvgpu) against the
# mainline 6.12 tree from build/kernel, with the same pinned cross compiler. Logs to results/.
# The Makefile's last stage, nvidia-display (Orin's nvdisplay; not shipped here, and T210 uses
# tegra-drm instead), is replaced by a no-op from skip-nvdisplay.mk.
# KEEP_GOING=1 passes -k, to map every failure instead of stopping at the first.
set -uo pipefail
P2="$(cd "$(dirname "$0")/.." && pwd)"
P1="$P2/../kernel"
source "$P1/scripts/env.sh"                       # ARCH, CROSS_COMPILE, KSRC, KOUT
L4T=${L4T:-36.5.2}
SRC="$P2/src/r$L4T"
LOG="$P2/results/build-oot-r$L4T.log"
[[ -f $KOUT/Module.symvers ]] || { echo "!! build the kernel first (build/kernel) ($KOUT/Module.symvers missing)" >&2; exit 1; }

start=$SECONDS
make -C "$SRC" -f Makefile -f "$P2/scripts/skip-nvdisplay.mk" KERNEL_HEADERS="$KSRC" KERNEL_OUTPUT="$KOUT" CROSS_COMPILE="$CROSS_COMPILE" \
     NPROC="$(nproc)" ${KEEP_GOING:+-k} modules >"$LOG" 2>&1
rc=$?
echo "make exit $rc after $((SECONDS - start))s — log: $LOG"
echo "stages reached:"; grep -oE '^make modules - [a-z-]+' "$LOG" | uniq
echo "modules built:"; find "$SRC" -name '*.ko' | sed "s|$SRC/||" | sort | tee "$P2/results/oot-modules-r$L4T.txt" | wc -l
echo "errors (first 30):"; grep -nE ': error:|Error [0-9]+|undefined!' "$LOG" | head -30 || true
