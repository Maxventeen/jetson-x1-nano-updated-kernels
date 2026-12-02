#!/usr/bin/env bash
# Run ON THE NANO. Collects mainline boot checks into one report file.
# Run it on stock 4.9 first (baseline), then on mainline, and compare the two reports.
#   sudo ./mainline-check.sh
set -uo pipefail
REL=$(uname -r)
OUT="$HOME/mainline-check-$REL-$(date +%Y%m%d-%H%M%S).txt"
[[ -n ${SUDO_USER:-} ]] && OUT="$(getent passwd "$SUDO_USER" | cut -d: -f6)/$(basename "$OUT")"

pass=0; fail=0
check() {   # check "label" command...
  local label=$1; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $label"; ((pass++)); else echo "FAIL  $label"; ((fail++)); fi
}
section() { echo; echo "===== $*"; }

{
echo "mainline check — $(date -Is)"
echo "kernel:  $(uname -a)"
echo "cmdline: $(cat /proc/cmdline)"
echo "model:   $(tr -d '\0' </proc/device-tree/model)"

section "GATE"
check "kernel is mainline (not -tegra)"     bash -c '! uname -r | grep -q tegra'
check "root fs on SD card (mmcblk)"         bash -c 'findmnt -no SOURCE / | grep -q mmcblk'
check "root fs mounted read-write"          bash -c 'findmnt -no OPTIONS / | grep -qw rw'
check "serial console ttyS0 present"        test -c /dev/ttyS0
check "all 4 CPUs online"                   bash -c '[ "$(nproc --all)" -eq 4 ]'
check "USB 3 host (xhci) bound"             bash -c 'ls /sys/bus/platform/drivers/tegra-xusb/ 2>/dev/null | grep -q 70090000'
check "USB devices enumerated"              bash -c 'ls /sys/bus/usb/devices/ | grep -qE "^[0-9]+-[0-9]"'
check "ethernet eth0 exists"                test -e /sys/class/net/eth0
check "ethernet link up"                    bash -c '[ "$(cat /sys/class/net/eth0/carrier)" = 1 ]'
check "ethernet has IPv4 address"           bash -c 'ip -4 -br addr show eth0 | grep -q "[0-9]\."'
check "default gateway reachable"           bash -c 'ping -c2 -W2 "$(ip route | awk "/^default/{print \$3; exit}")"'
echo "passed $pass, failed $fail"

section "storage";      lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,PARTUUID
section "usb";          for d in /sys/bus/usb/devices/*; do [ -f "$d/product" ] && echo "$(basename "$d"): $(cat "$d/idVendor"):$(cat "$d/idProduct") $(cat "$d/product")"; done
section "network";      ip -br link; ip -br addr; ip route
section "memory";       free -m
section "thermal";      for z in /sys/class/thermal/thermal_zone*; do echo "$(cat "$z/type" 2>/dev/null): $(( $(cat "$z/temp" 2>/dev/null || echo 0) / 1000 ))C"; done
section "cpufreq";      cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo "no cpufreq"
section "loaded modules"; lsmod | sort
section "firmware / xusb / r8169 messages"; dmesg | grep -iE 'firmware|xusb|r8169|eth0' | tail -40
section "failed systemd units"; systemctl --failed --no-legend --plain 2>/dev/null
section "kernel errors and warnings"; dmesg --level=emerg,alert,crit,err,warn 2>/dev/null | tail -80
section "full dmesg";   dmesg
} > "$OUT" 2>&1

sed -n '/===== GATE/,/^passed/p' "$OUT"
echo
echo "full report: $OUT"
