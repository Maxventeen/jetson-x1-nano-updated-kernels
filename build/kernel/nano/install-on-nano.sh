#!/usr/bin/env bash
# Run ON THE NANO, as root, while booted into the stock 4.9 kernel.
#   sudo ./install-on-nano.sh [--netconsole <host-ip>] [--append "<kernel args>"]
#   (run from the unpacked tarball's nano/ folder)
#
# Adds the mainline kernel ALONGSIDE the stock one. It never overwrites the stock kernel,
# its modules or its DTBs, and it does NOT change DEFAULT in extlinux.conf: an unattended
# reboot still boots stock 4.9. To boot mainline: pick it at the U-Boot menu over serial,
# or, with no serial console, run trial-boot.sh (boots it once, then falls back to stock).
#
# --netconsole <host-ip>  stream the mainline kernel log over UDP to <host-ip>:6666
#                         (run scripts/netconsole-listen.sh there). For boards without serial.
# --append "<args>"       extra kernel arguments for the mainline entry, e.g. the NVIDIA drivers'
#                         "modprobe.blacklist=host1x,tegra_drm" (keeps the in-tree drivers out of
#                         the way of NVIDIA's OOT host1x/tegra-drm).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"              # unpacked tarball root (boot/, lib/, nano/)
REL=$(cat "$HERE/KERNELRELEASE")
EXT=/boot/extlinux/extlinux.conf
DTB=tegra210-p3450-0000.dtb
ETH_NODE=/pcie@1003000/pci@2,0/ethernet@0,0   # matches the "ethernet" alias in the mainline DTS
STAMP=$(date +%Y%m%d-%H%M%S)

die() { echo "!! $*" >&2; exit 1; }
NC_HOST=; EXTRA_ARGS=
while (($#)); do
  case $1 in
    --netconsole) NC_HOST=${2:-}; [[ -n $NC_HOST ]] || die "--netconsole needs the host's IP"; shift 2 ;;
    --append) EXTRA_ARGS=${2:-}; [[ -n $EXTRA_ARGS ]] || die "--append needs kernel arguments"; shift 2 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "run with sudo"
tr -d '\0' </proc/device-tree/compatible | grep -q 'nvidia,tegra210' || die "this is not a Tegra210 board"
[[ -f $EXT ]] || die "$EXT not found"
[[ -f $SRC/boot/Image-$REL ]] || die "payload missing: $SRC/boot/Image-$REL"
uname -r | grep -q -- "$REL" && die "already running $REL; boot stock 4.9 to (re)install"
command -v fdtput >/dev/null || die "fdtput missing: sudo apt install device-tree-compiler"

ROOTDEV=$(findmnt -no SOURCE /)
PARTUUID=$(blkid -s PARTUUID -o value "$ROOTDEV")
[[ -n $PARTUUID ]] || die "could not read PARTUUID of $ROOTDEV"
MAC=$(cat /sys/class/net/eth0/address)
echo "root: $ROOTDEV  PARTUUID=$PARTUUID   eth0 MAC: $MAC"

NETCONSOLE_ARGS=; SERIAL_ARGS=" console=ttyS0,115200n8"; EARLYCON=" earlycon"
if [[ -n $NC_HOST ]]; then
  SRC_IP=$(ip -4 -o addr show eth0 | awk '{sub(/\/.*/,"",$4); print $4; exit}')
  [[ -n $SRC_IP ]] || die "eth0 has no IPv4 address"
  ping -c1 -W2 "$NC_HOST" >/dev/null 2>&1 || true          # fill the ARP cache
  NC_MAC=$(ip neigh show "$NC_HOST" dev eth0 | awk '/lladdr/{print $3; exit}')
  [[ -n $NC_MAC ]] || die "no ARP entry for $NC_HOST on eth0: is it on this LAN and up?"
  # netpoll waits for carrier before sending; gigabit autoneg can outlast the 4 s default.
  # ignore_loglevel: Ubuntu's sysctl drops the console level to warnings early in boot.
  NETCONSOLE_ARGS=" netconsole=6665@$SRC_IP/eth0,6666@$NC_HOST/$NC_MAC netpoll.carrier_timeout=15 ignore_loglevel"
  # No serial console in this mode: with ignore_loglevel every message would also be written
  # synchronously to an unconnected 115200-baud UART (~13 ms a line), stalling the system.
  SERIAL_ARGS=""; EARLYCON=""
  echo "netconsole: $SRC_IP:6665 -> $NC_HOST:6666 ($NC_MAC)"
fi
# One modprobe.blacklist= only: fold any from --append into the nouveau one.
BLACKLIST=nouveau; REST=
for a in $EXTRA_ARGS; do
  if [[ $a == modprobe.blacklist=* ]]; then BLACKLIST+=",${a#modprobe.blacklist=}"; else REST+=" $a"; fi
done
echo "installing $REL"

# 1. kernel + DTB (own names/folder: stock /boot/Image and /boot/dtb/* untouched).
#    The RTL8168H on this board has no MAC of its own (stock r8168 also takes it from the DT),
#    so put this board's MAC in the mainline DTB: same MAC, same DHCP lease as on stock.
install -m 0644 "$SRC/boot/Image-$REL" "/boot/Image-$REL"
mkdir -p "/boot/dtb/$REL"
install -m 0644 "$SRC/boot/dtb/$REL/"*.dtb "/boot/dtb/$REL/"
# shellcheck disable=SC2086
fdtput -t bx "/boot/dtb/$REL/$DTB" "$ETH_NODE" local-mac-address ${MAC//:/ }

# 2. modules (own folder: /lib/modules/4.9.337-tegra untouched)
rm -rf "/lib/modules/$REL"
cp -a "$SRC/lib/modules/$REL" /lib/modules/
depmod -a "$REL"

# 3. firmware — mainline file names; back up anything already at those exact paths
( cd "$SRC/lib/firmware" && find . -type f ) | while read -r f; do
  dst="/lib/firmware/${f#./}"
  mkdir -p "$(dirname "$dst")"
  if [[ -e $dst ]] && ! cmp -s "$SRC/lib/firmware/$f" "$dst"; then cp -a "$dst" "$dst.bak-$STAMP"; fi
  install -m 0644 "$SRC/lib/firmware/$f" "$dst"
done

# 4. trial-boot fallback unit (does nothing unless trial-boot.sh armed it), NetworkManager fix-up
install -m 0755 "$HERE/mainline-trial-revert.sh" /usr/local/sbin/mainline-trial-revert
install -m 0644 "$HERE/mainline-trial-revert.service" /etc/systemd/system/
install -m 0755 "$HERE/nano-mainline-limits.sh" /usr/local/sbin/nano-mainline-limits
install -m 0644 "$HERE/nano-mainline-limits.service" /etc/systemd/system/
# netconsole leaves eth0 up before NetworkManager starts; without this NM skips DHCP (no IPv4)
mkdir -p /etc/systemd/system/NetworkManager.service.d
install -m 0644 "$HERE/netconsole-nm.conf" /etc/systemd/system/NetworkManager.service.d/
systemctl daemon-reload
systemctl enable mainline-trial-revert.service >/dev/null 2>&1
systemctl enable nano-mainline-limits.service >/dev/null 2>&1

# 5. persistent journal, so a mainline boot's logs can be read after returning to stock
#    (journalctl --list-boots; journalctl -b -1). Ubuntu 18.04 keeps it in RAM by default.
if [[ ! -d /var/log/journal ]]; then
  mkdir -p /var/log/journal
  systemd-tmpfiles --create --prefix /var/log/journal
  systemctl restart systemd-journald
  echo "journal: now persistent (/var/log/journal)"
fi

# 6. extlinux.conf — back up, drop any previous "mainline" entry, append a fresh one
cp -a "$EXT" "$EXT.bak-$STAMP"
awk '/^LABEL[ \t]+mainline[ \t]*$/ {skip=1; next} /^LABEL[ \t]/ {skip=0} !skip' "$EXT.bak-$STAMP" > "$EXT"
cat >> "$EXT" <<EOF

LABEL mainline
      MENU LABEL mainline $REL
      LINUX /boot/Image-$REL
      FDT /boot/dtb/$REL/$DTB
      APPEND root=PARTUUID=$PARTUUID rw rootwait rootfstype=ext4$SERIAL_ARGS console=tty0$EARLYCON loglevel=7 fbcon=map:0 net.ifnames=0 modprobe.blacklist=$BLACKLIST$NETCONSOLE_ARGS$REST
EOF
sync

echo
echo "done. extlinux.conf backed up to $EXT.bak-$STAMP"
grep -E '^(DEFAULT|LABEL)' "$EXT"
echo
echo "DEFAULT is unchanged — a plain reboot still boots stock 4.9."
echo "To test with serial: at U-Boot's 'Enter choice:' prompt, type the number for 'mainline $REL'."
echo "To test without serial: sudo $HERE/trial-boot.sh"
