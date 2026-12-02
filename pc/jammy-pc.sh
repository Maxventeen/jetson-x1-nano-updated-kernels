#!/usr/bin/env bash
# Run ON THE PC (x86_64) as your normal user: enter an Ubuntu 22.04 arm64 tree (a PC-side
# twin of the Nano's /opt/jammy) in a rootless container. arm64 binaries run through
# qemu-user via binfmt (Arch/Manjaro: sudo pacman -S qemu-user-static qemu-user-static-binfmt).
#   pc/jammy-pc.sh                  interactive shell
#   pc/jammy-pc.sh <command...>     run one command
# JAMMY_PC: the tree (default ~/nano-build/jammy); create it with make-jammy-pc.sh.
# Inside you are root of a user namespace with your subordinate id range mapped
# (/etc/subuid), so apt/dpkg can set file owners; nothing touches the PC's real root.
set -euo pipefail
R=${JAMMY_PC:-$HOME/nano-build/jammy}
[[ -x $R/bin/sh ]] || { echo "!! $R missing: run pc/make-jammy-pc.sh" >&2; exit 1; }
[[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]] || {
  echo "!! no qemu-aarch64 binfmt handler: sudo pacman -S qemu-user-static qemu-user-static-binfmt" >&2; exit 1; }
if (($#)); then set -- "$@"; else set -- /bin/bash -l; fi
exec unshare --map-auto --map-root-user --mount --pid --fork --kill-child -- \
  /bin/sh -c '
    R=$1; shift
    mkdir -p "$R/dev" "$R/proc" "$R/tmp" "$R/run" "$R/etc"
    mount --rbind /dev "$R/dev"
    mount -t proc proc "$R/proc"
    mount -t tmpfs tmpfs "$R/tmp"
    mount -t tmpfs tmpfs "$R/run"
    rm -f "$R/etc/resolv.conf"; cp -L /etc/resolv.conf "$R/etc/resolv.conf"
    exec chroot "$R" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm}" LANG=C.UTF-8 \
      PATH=/usr/local/cuda/bin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      PKG_CONFIG_PATH=/usr/local/lib/pkgconfig "$@"
  ' jammy-pc "$R" "$@"
