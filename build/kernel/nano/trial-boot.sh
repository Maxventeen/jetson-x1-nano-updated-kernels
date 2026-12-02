#!/usr/bin/env bash
# Run ON THE NANO, as root, on stock 4.9, after install-on-nano.sh. For boards with no serial console.
#   sudo ./trial-boot.sh [--reboot]
#
# Boots the "mainline" extlinux entry ONCE: sets DEFAULT mainline and arms a flag. The first
# boot that reaches userspace, on any kernel, runs mainline-trial-revert.service, which
# puts DEFAULT back and clears the flag, so the NEXT reboot is stock 4.9 again.
#
# If mainline dies before userspace (no shell, no SSH), the flag can't be cleared: every boot
# goes to mainline. Recover by putting the SD card in the build host and running
# scripts/recover-sd.sh there.
set -euo pipefail
EXT=/boot/extlinux/extlinux.conf
FLAG=/boot/extlinux/mainline-trial
die() { echo "!! $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run with sudo"
[[ ${1:-} == "" || ${1:-} == --reboot ]] || die "usage: $0 [--reboot]"
grep -qE '^LABEL[ \t]+mainline[ \t]*$' "$EXT" || die "no 'LABEL mainline' in $EXT: run install-on-nano.sh first"
systemctl is-enabled --quiet mainline-trial-revert.service || die "mainline-trial-revert.service not enabled: run install-on-nano.sh first"
[[ -e $FLAG ]] && die "a trial is already armed ($FLAG holds '$(cat "$FLAG")')"
ORIG=$(awk '$1=="DEFAULT"{print $2; exit}' "$EXT")
[[ -n $ORIG ]] || die "no DEFAULT line in $EXT"
[[ $ORIG != mainline ]] || die "DEFAULT is already mainline: nothing to try once"

cp -a "$EXT" "$EXT.bak-trial-$(date +%Y%m%d-%H%M%S)"
echo "$ORIG" > "$FLAG"
sed -i 's/^DEFAULT[ \t].*/DEFAULT mainline/' "$EXT"
sync
echo "armed: next boot is mainline, then back to '$ORIG'."
grep -E '^DEFAULT' "$EXT"
if [[ ${1:-} == --reboot ]]; then echo "rebooting"; systemctl reboot; fi
