#!/usr/bin/env bash
# Run ON THE NANO, as root, booted into mainline with the in-tree host1x/tegra_drm blacklisted
# (install-on-nano.sh --append "modprobe.blacklist=host1x,tegra_drm"). Loads NVIDIA's r36 OOT
# modules from /opt/nano-oot/<release>/ one at a time, in dependency order, and stops at the
# first failure. Prints the kernel messages each module produced.
#   sudo ./oot-load.sh [--with-nvgpu]
set -uo pipefail
REL=$(uname -r)
DIR=/opt/nano-oot/$REL
die() { echo "!! $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run with sudo"
[[ -d $DIR ]] || die "$DIR missing: unpack the OOT bundle first"

# Plan §6.1: never mix upstream and OOT host1x/tegra-drm.
for m in host1x tegra_drm; do
  if [[ -d /sys/module/$m ]]; then
    src=$(modinfo -n "$m" 2>/dev/null)
    grep -q "^$m " /proc/modules && [[ $(cat /sys/module/$m/srcversion 2>/dev/null) != $(modinfo -F srcversion "$DIR/${m//_/-}.ko" 2>/dev/null) ]] \
      && die "in-tree $m is loaded ($src): boot with modprobe.blacklist=host1x,tegra_drm"
  fi
done

# In-tree helpers tegra-drm links against (insmod does not resolve dependencies).
for m in drm drm_kms_helper drm_display_helper cec drm_dp_aux_bus; do modprobe "$m" || die "modprobe $m failed"; done

ORDER=(nvhwpm host1x host1x-fence host1x-nvhost nvsciipc nvmap tegra-drm)
# mc-utils: link-time dependency of nvgpu only. governor_pod_scaling: NVIDIA's GPU governor
# ("nvhost_podgov", as stock uses), which nvgpu is switched to below.
[[ ${1:-} == --with-nvgpu ]] && ORDER+=(mc-utils governor_pod_scaling nvgpu)
for m in "${ORDER[@]}"; do
  mod=${m//-/_}
  if grep -q "^$mod " /proc/modules; then echo "== $m: already loaded"; continue; fi
  before=$(dmesg | wc -l)
  args=""; [[ $m == nvgpu ]] && args=${NANO_NVGPU_PARAMS:-}   # e.g. "gm20b_compression=0"
  # shellcheck disable=SC2086
  if insmod "$DIR/$m.ko" $args; then echo "== $m: loaded"; else echo "== $m: FAILED (insmod exit $?)"; fail=1; fi
  dmesg | tail -n +$((before + 1)) | sed 's/^/   /'
  [[ ${fail:-0} == 1 ]] && exit 1
done
# GPU frequency governor and clock cap: nvgpu registers its devfreq device only when the GPU
# first powers on, so nano-gpu-devfreq does that from a udev rule (99-nano-mainline-gpu.rules).
# If the device is already there (nvgpu was up before), apply them now.
DF=/sys/class/devfreq/57000000.gpu
if [[ -d $DF ]]; then
  for g in /usr/local/sbin/nano-gpu-devfreq "$(dirname "$0")/nano-gpu-devfreq"; do
    [[ -x $g ]] && { "$g" | sed 's/^/== /'; break; }
  done
fi
echo
echo "loaded: ${ORDER[*]}"
ls -l /dev/dri/ /dev/nvmap 2>&1 | sed 's/^/   /'
