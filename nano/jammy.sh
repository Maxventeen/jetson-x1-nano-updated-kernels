#!/usr/bin/env bash
# Run ON THE NANO as root. Enter the Ubuntu 22.04 (JetPack 6 userspace) chroot at /opt/jammy,
# with /proc, /sys, /dev (incl. /dev/nvhost-*, /dev/nvmap, /dev/dri) and /run bound in.
#   sudo ./jammy.sh                 interactive shell
#   sudo ./jammy.sh <command...>    run one command
set -euo pipefail
R=${JAMMY:-/opt/jammy}
[[ -x $R/bin/bash ]] || { echo "!! $R missing: run make-jammy.sh" >&2; exit 1; }
for m in proc sys dev dev/pts run; do
  findmnt -rno TARGET "$R/$m" >/dev/null 2>&1 && continue
  case $m in
    proc) mount -t proc proc "$R/proc" ;;
    sys)  mount --rbind /sys "$R/sys"; mount --make-rslave "$R/sys" ;;
    dev)  mount --rbind /dev "$R/dev"; mount --make-rslave "$R/dev" ;;
    dev/pts) : ;;
    run)  mount --bind /run "$R/run" ;;
  esac
done
cp -L /etc/resolv.conf "$R/etc/resolv.conf" 2>/dev/null || true
if (($#)); then exec chroot "$R" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm}" PATH=/usr/local/cuda/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@"
else exec chroot "$R" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm}" PATH=/usr/local/cuda/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/bash -l; fi
