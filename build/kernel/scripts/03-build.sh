#!/usr/bin/env bash
# build Image, the Nano DTB and modules; log to results/.
# The DTB keeps its symbols (DTC_FLAGS=-@) so dt-overlays/*.dtso can refer to labels like &mc.
set -euo pipefail
P1="$(cd "$(dirname "$0")/.." && pwd)"
source "$P1/scripts/env.sh"
[[ -f $KOUT/.config ]] || { echo "!! run scripts/02-configure.sh first" >&2; exit 1; }

log="$P1/results/build-$KVER_TAG$NANO_SUFFIX.log"
start=$SECONDS
if ! make -C "$KSRC" O="$KOUT" -j"$(nproc)" DTC_FLAGS=-@ Image modules nvidia/$DTB_NAME >"$log" 2>&1; then
  grep -nE 'error|Error [0-9]' "$log" | head -20 >&2
  echo "!! build failed — full log: $log" >&2; exit 1
fi
echo "built $(make -s -C "$KSRC" O="$KOUT" kernelrelease) in $((SECONDS - start))s"
ls -la "$KOUT/arch/arm64/boot/Image" "$KOUT/arch/arm64/boot/dts/nvidia/$DTB_NAME"
echo "compiler warnings: $(grep -cE ' warning: ' "$log" || true)"
