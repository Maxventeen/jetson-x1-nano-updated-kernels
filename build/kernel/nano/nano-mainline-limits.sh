#!/bin/sh
# Boot-time CPU/GPU clock caps, on both kernels (stock 4.9 and mainline *-nano).
# The board runs from a 5 V 3 A (15 W) supply, which also feeds the fan, USB devices and the
# display. Tegra210 has no power-limit control in watts, so capping the clocks is how the
# peak draw is kept down: sustained load has powered the board off (stock and mainline,
# 2026-12-01), and the GPU browned out at 921.6 MHz under glmark2 (2026-11-30).
# Settings (/etc/default/nano-mainline-limits):
#   NANO_CPU_MAX_KHZ   CPU cap, both kernels (e.g. 1224000). Unset: no cap.
#   NANO_CPU_ONLINE    CPU cores to keep on, 1-4 (cpu0 always stays on). Unset: all.
#   NANO_GPU_MAX_HZ    GPU cap on stock 4.9 (e.g. 614400000). Unset: no cap. On mainline the
#                      GPU is capped by nano-mainline-gpu (/etc/default/nano-mainline-gpu),
#                      because nvgpu loads later there.
# Mainline's DFLL table reaches 1912.5 MHz (stock MAXN: 1479 MHz); without a cap, soctherm's
# hardware throttle (90 C, kernel patch 0002 + the mainline DTB) still protects the chip.
# Runs after nvpmodel, whose MAXN profile writes "no limit" to these files.
[ -r /etc/default/nano-mainline-limits ] && . /etc/default/nano-mainline-limits
# only when set: unset leaves the cores as they are (on stock, nvpmodel's 5 W mode uses two)
if [ -n "${NANO_CPU_ONLINE:-}" ]; then
    for c in /sys/devices/system/cpu/cpu[1-9]*; do
        n=${c##*/cpu}
        [ -w "$c/online" ] || continue
        if [ "$n" -lt "$NANO_CPU_ONLINE" ]; then echo 1; else echo 0; fi > "$c/online"
    done
fi
for p in /sys/devices/system/cpu/cpufreq/policy*; do
    max=${NANO_CPU_MAX_KHZ:-$(cat "$p/cpuinfo_max_freq")}
    [ -w "$p/scaling_max_freq" ] && echo "$max" > "$p/scaling_max_freq"
done
msg="CPU max $(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq 2>/dev/null) kHz, cores $(cat /sys/devices/system/cpu/online)"
case "$(uname -r)" in
*-nano) ;;
*)  g=/sys/devices/57000000.gpu/devfreq/57000000.gpu
    if [ -n "${NANO_GPU_MAX_HZ:-}" ] && [ -w "$g/max_freq" ]; then
        # highest table step at or below the cap
        f=$(tr ' ' '\n' < "$g/available_frequencies" | awk -v c="$NANO_GPU_MAX_HZ" '$1 && $1 <= c' | sort -n | tail -1)
        [ -n "$f" ] && echo "$f" > "$g/max_freq"
        msg="$msg, GPU max $(cat "$g/max_freq") Hz"
    fi ;;
esac
echo "nano-mainline-limits: $msg"
