# shared settings. Sourced by the other scripts.
P1="${P1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
KVER_TAG=v6.12.119
NANO_SUFFIX=-nano                          # must match CONFIG_LOCALVERSION in config/nano.config
# Empty but set: kbuild then adds no SCM suffix ("-dirty", "+") to the release, which our own
# patches (patches/*.patch) would otherwise trigger: the release stays exactly 6.12.119-nano.
export LOCALVERSION=
GCC_VER=14.4.0

KSRC="$P1/linux"                          # pristine source tree
KOUT="$P1/build"                          # out-of-tree build dir (O=)
STAGE="$P1/out/stage"                     # files laid out as they go onto the Nano
export ARCH=arm64
# Default: the pinned kernel.org GCC from 00-toolchain.sh. To use pacman's instead:
#   CROSS_COMPILE=aarch64-linux-gnu- scripts/02-configure.sh   (and the same for 03/04)
export CROSS_COMPILE="${CROSS_COMPILE:-$P1/toolchain/gcc-$GCC_VER-nolibc/aarch64-linux/bin/aarch64-linux-}"
DTB_NAME=tegra210-p3450-0000.dtb
