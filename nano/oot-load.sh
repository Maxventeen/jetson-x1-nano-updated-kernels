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
# GPU frequency governor. nvgpu registers with the in-kernel simple_ondemand (patch 0014), which
# only scales up above 90% load: a GL frame loop alternates CPU and GPU work, so it sits at the
# lowest clock (glmark2 382 vs 1342 pinned at 921.6 MHz). NVIDIA's podgov with a 40% load target
# (stock: 70%) tracks such loads. NANO_GPU_GOVERNOR / NANO_GPU_LOAD_TARGET (per mille) override.
DF=/sys/class/devfreq/57000000.gpu
# nvgpu registers its devfreq device a few seconds after insmod (on first power-on).
if grep -q '^nvgpu ' /proc/modules; then
  for i in $(seq 1 30); do [[ -d $DF ]] && break; sleep 0.5; done
fi
if [[ -d $DF ]]; then
  gov=${NANO_GPU_GOVERNOR:-nvhost_podgov}
  if grep -qw "$gov" $DF/available_governors && echo "$gov" > $DF/governor; then
    pod=/sys/kernel/debug/57000000.gpu_scaling
    [[ $gov == nvhost_podgov && -w $pod/load_target ]] && echo "${NANO_GPU_LOAD_TARGET:-400}" > $pod/load_target
    echo "== GPU governor: $(cat $DF/governor)${pod:+ (load_target $(cat $pod/load_target 2>/dev/null))}"
  else
    echo "== GPU governor: $gov unavailable, staying on $(cat $DF/governor)"
  fi
fi
echo
echo "loaded: ${ORDER[*]}"
ls -l /dev/dri/ /dev/nvmap 2>&1 | sed 's/^/   /'
