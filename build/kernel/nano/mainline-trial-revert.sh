#!/usr/bin/env bash
# Installed as /usr/local/sbin/mainline-trial-revert; run at boot by mainline-trial-revert.service,
# only while trial-boot.sh's flag exists. Restores the saved DEFAULT and clears the flag.
set -euo pipefail
EXT=/boot/extlinux/extlinux.conf
FLAG=/boot/extlinux/mainline-trial
LOG=/var/log/mainline-trial.log
[[ -f $FLAG ]] || exit 0
ORIG=$(head -1 "$FLAG")
[[ $ORIG =~ ^[A-Za-z0-9_.-]+$ ]] || ORIG=primary
sed -i "s/^DEFAULT[ \t].*/DEFAULT $ORIG/" "$EXT"
rm -f "$FLAG"
sync
echo "$(date -Is) booted $(uname -r) to userspace; DEFAULT restored to $ORIG" | tee -a "$LOG"
