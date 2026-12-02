#!/usr/bin/env bash
# shallow-clone the pinned stable kernel tag, then apply patches/*.patch.
set -euo pipefail
P1="$(cd "$(dirname "$0")/.." && pwd)"
source "$P1/scripts/env.sh"

if [[ -d $KSRC/.git ]]; then
  echo "kernel tree exists: $(git -C "$KSRC" describe --tags)"
else
  git clone --depth 1 -b "$KVER_TAG" \
    https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git "$KSRC"
fi
git -C "$KSRC" describe --tags

# Our kernel fixes (patches/NNNN-*.patch), applied once: skipped if already in the tree.
shopt -s nullglob
for p in "$P1"/patches/*.patch; do
  if git -C "$KSRC" apply --reverse --check "$p" 2>/dev/null; then
    echo "already applied: $(basename "$p")"
  else
    git -C "$KSRC" apply "$p" && echo "applied: $(basename "$p")"
  fi
done
ls "$KSRC/arch/arm64/boot/dts/nvidia/tegra210-p3450-0000.dts"
