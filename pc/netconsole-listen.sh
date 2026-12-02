#!/usr/bin/env bash
# on the build host: receive the Nano's netconsole stream (install-on-nano.sh --netconsole)
# and log it to ./netconsole-<time>.log (or $LOG_DIR). Start it BEFORE the Nano reboots; Ctrl-C to stop.
#   pc/netconsole-listen.sh [port]      (default 6666)
set -euo pipefail

PORT=${1:-6666}
LOG="${LOG_DIR:-$PWD}/netconsole-$(date +%Y%m%d-%H%M%S).log"
command -v socat >/dev/null || { echo "!! socat missing: sudo pacman -S socat" >&2; exit 1; }
echo "listening on UDP $PORT -> $LOG"
socat -u "UDP-RECV:$PORT,reuseaddr" STDOUT | tee "$LOG"
