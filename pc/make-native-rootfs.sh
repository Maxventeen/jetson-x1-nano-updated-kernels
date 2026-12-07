#!/usr/bin/env bash
# Run ON THE PC (Linux x86_64) as your normal user, no sudo. Builds an Ubuntu 22.04 arm64 root
# filesystem that boots the Jetson Nano natively on the mainline 6.12 kernel: no L4T 18.04 and no
# 4.9 kernel underneath. pc/make-native-image.sh then turns it into an SD card image.
# arm64 programs run through qemu-user (Arch/Manjaro: qemu-user-static qemu-user-static-binfmt;
# Debian/Ubuntu: qemu-user-static binfmt-support), in the rootless container of pc/jammy-pc.sh.
#
#   pc/make-native-rootfs.sh [options]
#     --user NAME          the login user (in sudo, video, render, ...); default: nano. Asks for
#                          a password when the user is new, unless --password-hash is given.
#     --password-hash H    crypt(3) hash for the user, e.g. from: openssl passwd -6
#     --set-password       ask for the password again (the user already exists in the tree)
#     --hostname NAME      default: jetson-nano
#     --timezone ZONE      default: this PC's time zone, else Etc/UTC
#     --mac XX:XX:XX:XX:XX:XX
#                          the board's Ethernet MAC (on stock L4T: cat /sys/class/net/eth0/address).
#                          Default: from the bootloader, or a stable generated one (first boot).
#     --kernel FILE        kernel bundle nano-6.12.119-nano.tar.gz      default: next to this
#     --oot FILE           driver bundle nano-oot-r36.5.2-6.12.119-nano.tar.gz   repository, or
#                                                                      its GitHub release
#     --no-clock-caps      no CPU/GPU clock caps (only with a 5 V 4 A supply)
#     --no-desktop         headless: no GNOME, gdm or Firefox (CUDA, SSH and video decode stay)
#     --no-firefox
#     --no-extra-repos     leave out the extra package sources of nano/add-extra-repos.sh (Flathub,
#                          multiverse/backports, Docker, Kitware, deadsnakes, Node.js, git, Tailscale,
#                          VS Code: sources only, nothing from them is installed)
#
# NATIVE_ROOT: the tree (default ~/nano-build/native). Downloads are cached in ~/nano-build/downloads.
# Each step leaves a stamp in $NATIVE_ROOT.stamps, so a rerun resumes after the last finished
# step; the final settings step (user, hostname, ...) always runs. Start over: delete both.
# Log: $NATIVE_ROOT.log
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
R=${NATIVE_ROOT:-$HOME/nano-build/native}
STAMPS=$R.stamps
DL=${NATIVE_DL:-$HOME/nano-build/downloads}
GH=https://github.com/Maxventeen/jetson-x1-nano-updated-kernels/releases/latest/download
KREL=6.12.119-nano
L4T_VER=36.5.2-20260716114719
FW_DEB=nvidia-l4t-firmware_32.7.6-20241104234540_arm64.deb     # L4T 32.7.6: GPU + engine firmware
FW_SHA=0404d7ddea8eda64c492f2c4e329c1f92a346d927eaa6926ec47233e70069eff
BASE=ubuntu-base-22.04.5-base-arm64.tar.gz
BASE_URL=https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release

die() { echo "!! $*" >&2; exit 1; }
USERNAME=nano; PWHASH=; HOST=jetson-nano; TZONE=; MAC=; KBUNDLE=; OBUNDLE=
CAPS=1; DESKTOP=1; FIREFOX=1; EXTRA=1; SETPW=0
while (($#)); do
  case $1 in
    --user) USERNAME=${2:-}; shift 2 ;;
    --password-hash) PWHASH=${2:-}; shift 2 ;;
    --set-password) SETPW=1; shift ;;
    --hostname) HOST=${2:-}; shift 2 ;;
    --timezone) TZONE=${2:-}; shift 2 ;;
    --mac) MAC=${2:-}; shift 2 ;;
    --kernel) KBUNDLE=$(realpath "${2:-}"); shift 2 ;;
    --oot) OBUNDLE=$(realpath "${2:-}"); shift 2 ;;
    --no-clock-caps) CAPS=0; shift ;;
    --no-desktop) DESKTOP=0; FIREFOX=0; shift ;;
    --no-firefox) FIREFOX=0; shift ;;
    --no-extra-repos) EXTRA=0; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done
[[ $USERNAME =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "bad --user (lowercase letters, digits, - and _)"
[[ $USERNAME != root ]] || die "--user cannot be root"
[[ $HOST =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,62}$ ]] || die "bad --hostname"
[[ -z $MAC || $MAC =~ ^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$ ]] || die "bad --mac (want XX:XX:XX:XX:XX:XX)"
[[ -z $TZONE ]] && TZONE=$(timedatectl show -p Timezone --value 2>/dev/null || true)
TZONE=${TZONE:-Etc/UTC}
[[ $EUID -ne 0 ]] || die "run as your normal user, not root (the build is rootless)"
[[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]] || die "no qemu-aarch64 binfmt handler: install qemu-user-static (+ qemu-user-static-binfmt on Arch)"
for t in unshare curl sha256sum tar; do command -v $t >/dev/null || die "$t missing"; done

mkdir -p "$R" "$STAMPS" "$DL"
exec > >(tee -a "$R.log") 2>&1
echo "=== $(date -Is) make-native-rootfs: $R"

export JAMMY_PC=$R                      # pc/jammy-pc.sh enters this tree
export JAMMY_SH=$HERE/jammy-pc.sh       # for the nano/ scripts reused here
export JAMMY_ROOT=$R
J() { "$HERE/jammy-pc.sh" "$@"; }
apt_in() { J env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "$@"; }
step() { [[ -e $STAMPS/$1 ]] && { echo "== $1: done earlier"; return 1; }; echo "== $1 ($(date +%T))"; }
done_() { touch "$STAMPS/$1"; }

# Bundles: given, next to the repository (README, method 1 step 2), or from the GitHub release.
bundle() {   # name -> path of a checked bundle
  local f=$1 p
  for p in "$REPO/$f" "$DL/$f"; do [[ -s $p ]] && break; done
  if [[ ! -s $p ]]; then
    p=$DL/$f; curl -fL --retry 3 -o "$p" "$GH/$f" && curl -fsSL -o "$p.sha256" "$GH/$f.sha256" ||
      die "could not get $f: pass --kernel/--oot, or build it (README: Building from source)"
  fi
  [[ -s $p.sha256 ]] && (cd "$(dirname "$p")" && sha256sum -c --quiet "$f.sha256") >&2
  echo "$p"
}
[[ -n $KBUNDLE ]] || KBUNDLE=$(bundle "nano-$KREL.tar.gz")
[[ -n $OBUNDLE ]] || OBUNDLE=$(bundle "nano-oot-r36.5.2-$KREL.tar.gz")
[[ -s $KBUNDLE && -s $OBUNDLE ]] || die "kernel or driver bundle missing"
echo "kernel bundle: $KBUNDLE"; echo "driver bundle: $OBUNDLE"

# Password: asked now, so a long build does not stop for it later.
NEWUSER=0; [[ -x $R/bin/bash ]] && grep -q "^$USERNAME:" "$R/etc/passwd" 2>/dev/null || NEWUSER=1
PW=
if [[ ( $NEWUSER == 1 || $SETPW == 1 ) && -z $PWHASH ]]; then
  read -rsp "Password for $USERNAME on the Nano: " PW; echo
  read -rsp "Again: " PW2; echo
  [[ -n $PW && $PW == "$PW2" ]] || die "passwords empty or different"
fi

# No service starts while packages install in the tree (removed again at the end).
nopolicy() { rm -f "$R/usr/sbin/policy-rc.d"; }
policy() { [[ -d $R/usr/sbin ]] && printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d" && chmod 755 "$R/usr/sbin/policy-rc.d"; }

# ---------------------------------------------------------------------------------------------
policy || true
if step base; then
  cd "$DL"
  [[ -s $BASE ]] || curl -fsSLO "$BASE_URL/$BASE"
  curl -fsSL -o SHA256SUMS "$BASE_URL/SHA256SUMS"
  grep " \*\?$BASE\$" SHA256SUMS | sed 's/ \*/  /' | sha256sum -c -
  cd - >/dev/null
  [[ -x $R/bin/bash ]] || unshare --map-auto --map-root-user -- tar -xzf "$DL/$BASE" -C "$R"
  policy
  cat > "$R/etc/apt/sources.list" <<'SRC'
deb http://ports.ubuntu.com/ubuntu-ports jammy main restricted universe
deb http://ports.ubuntu.com/ubuntu-ports jammy-updates main restricted universe
deb http://ports.ubuntu.com/ubuntu-ports jammy-security main restricted universe
SRC
  J apt-get update -q
  J env DEBIAN_FRONTEND=noninteractive apt-get -y -q dist-upgrade
  apt_in systemd systemd-sysv systemd-timesyncd udev kmod dbus dbus-user-session libpam-systemd \
    libnss-systemd iproute2 iputils-ping netbase network-manager wpasupplicant \
    openssh-server sudo ca-certificates curl wget gnupg nano less vim-tiny bash-completion \
    locales tzdata xkb-data keyboard-configuration cloud-guest-utils gdisk fdisk e2fsprogs \
    usbutils pciutils device-tree-compiler avahi-daemon libnss-mdns rsync htop file xz-utils \
    zstd unzip rfkill acl policykit-1 build-essential pkg-config git \
    gstreamer1.0-tools gstreamer1.0-plugins-base gstreamer1.0-plugins-good
  done_ base
fi

if step nvidia; then
  curl -fsSL https://repo.download.nvidia.com/jetson/jetson-ota-public.asc -o "$R/etc/apt/trusted.gpg.d/jetson-ota-public.asc"
  cat > "$R/etc/apt/sources.list.d/nvidia-l4t-r36.5.list" <<'SRC'
deb https://repo.download.nvidia.com/jetson/common r36.5 main
deb https://repo.download.nvidia.com/jetson/t234 r36.5 main
SRC
  J apt-get update -q
  # CUDA 12.6 (board-independent packages from the r36.5 repo) and GL/EGL headers. nvml-dev is
  # only the header (no NVML on Tegra): llama.cpp's CUDA backend includes it and loads NVML at run time.
  apt_in cuda-nvcc-12-6 cuda-cudart-dev-12-6 cuda-driver-dev-12-6 cuda-nvml-dev-12-6 libegl-dev libgles-dev libglvnd-dev
  [[ -e $R/usr/local/cuda || -L $R/usr/local/cuda ]] || ln -s cuda-12.6 "$R/usr/local/cuda"
  printf 'PATH="/usr/local/cuda/bin:$PATH"\n' > "$R/etc/profile.d/cuda.sh"
  # NVIDIA r36.5.2 driver libraries, UNPACKED: their maintainer scripts expect an Orin. Not
  # nvidia-l4t-init: it enables Orin boot services (one rewrites the bootloader); only its
  # device permissions and NvSciIpc settings are taken.
  J sh -c "set -e; mkdir -p /var/cache/l4t && cd /var/cache/l4t
    for p in nvidia-l4t-core nvidia-l4t-cuda nvidia-l4t-3d-core nvidia-l4t-wayland nvidia-l4t-x11 \
             nvidia-l4t-gbm nvidia-l4t-multimedia nvidia-l4t-multimedia-utils nvidia-l4t-gstreamer \
             nvidia-l4t-init; do
      ls \${p}_$L4T_VER*.deb >/dev/null 2>&1 || apt-get download -q \$p=$L4T_VER; done
    for d in *_$L4T_VER*.deb; do case \$d in nvidia-l4t-init_*) continue ;; esac; dpkg-deb -x \$d /; done
    rm -rf /tmp/init && mkdir /tmp/init && dpkg-deb -x nvidia-l4t-init_*.deb /tmp/init
    install -m 0644 /tmp/init/etc/udev/rules.d/99-tegra-devices.rules /etc/udev/rules.d/
    install -m 0644 /tmp/init/etc/nvsciipc.cfg /etc/
    install -m 0644 /tmp/init/etc/sysctl.d/60-nvsciipc.conf /etc/sysctl.d/
    rm -rf /tmp/init
    rm -f /etc/X11/xorg.conf /etc/X11/xorg.conf.d/tegra-drm-outputclass.conf   # NVIDIA Xorg driver config
    echo /usr/lib/aarch64-linux-gnu/nvidia > /etc/ld.so.conf.d/nvidia-tegra.conf
    echo /usr/lib/aarch64-linux-gnu/tegra-egl > /etc/ld.so.conf.d/zz-nvidia-tegra-egl.conf
    mkdir -p /usr/share/glvnd/egl_vendor.d
    [ -e /usr/share/glvnd/egl_vendor.d/10_nvidia.json ] || cp /usr/lib/aarch64-linux-gnu/tegra-egl/nvidia.json /usr/share/glvnd/egl_vendor.d/10_nvidia.json
    ldconfig"
  # GPU (gm20b) and NVDEC/NVENC/NVJPG/VIC firmware: L4T 32.7.6's nvidia-l4t-firmware
  [[ -s $DL/$FW_DEB ]] || curl -fL --retry 3 -o "$DL/$FW_DEB" "https://repo.download.nvidia.com/jetson/t210/pool/main/n/nvidia-l4t-firmware/$FW_DEB"
  echo "$FW_SHA  $DL/$FW_DEB" | sha256sum -c -
  cp "$DL/$FW_DEB" "$R/var/cache/l4t/"
  J sh -c "set -e; rm -rf /tmp/fw && mkdir /tmp/fw && dpkg-deb -x /var/cache/l4t/$FW_DEB /tmp/fw
    mkdir -p /lib/firmware && cp -a /tmp/fw/lib/firmware/tegra21x /tmp/fw/lib/firmware/gm20b /lib/firmware/
    rm -rf /tmp/fw /var/cache/l4t/$FW_DEB
    D=/lib/firmware/nvidia/tegra210; mkdir -p \$D
    ln -sfn ../../tegra21x/nvhost_nvdec020_ns.fw \$D/nvdec.bin
    ln -sfn ../../tegra21x/nvhost_nvenc050.fw    \$D/nvenc.bin
    ln -sfn ../../tegra21x/nvhost_nvjpg010.fw    \$D/nvjpg.bin
    ln -sfn ../../tegra21x/vic04_ucode.bin       \$D/vic04_ucode.bin
    ls /lib/firmware/gm20b | wc -l"
  done_ nvidia
fi

if [[ $DESKTOP == 1 ]] && step desktop; then
  apt_in gdm3 gnome-session gnome-shell gnome-settings-daemon gnome-terminal nautilus \
    gnome-control-center xwayland bubblewrap dbus-x11 at-spi2-core gnome-keyring \
    libpam-gnome-keyring yaru-theme-gtk yaru-theme-icon yaru-theme-gnome-shell yaru-theme-sound \
    fonts-ubuntu fonts-cantarell fonts-dejavu-core adwaita-icon-theme-full gsettings-desktop-schemas \
    gnome-shell-extension-ubuntu-dock mesa-utils librsvg2-common glib-networking \
    xdg-desktop-portal xdg-desktop-portal-gnome xdg-desktop-portal-gtk ubuntu-session ubuntu-settings \
    gnome-screenshot gnome-system-monitor gedit eog xdg-user-dirs xdg-user-dirs-gtk \
    gnome-software gnome-software-plugin-flatpak packagekit packagekit-tools appstream flatpak
  done_ desktop
fi

if [[ $DESKTOP == 1 ]] && step gpu-userspace; then
  # gbm-modifier-shim (LINEAR scanout buffers), egl-wayland 1.1.13, Vulkan loader + WSI layer
  apt_in libgbm-dev libdrm-dev
  mkdir -p "$R/opt/nano-gpu" "$R/root/nano-src"
  cp "$REPO/nano/gbm-modifier-shim.c" "$R/root/nano-src/"
  J gcc -O2 -Wall -shared -fPIC -o /opt/nano-gpu/libgbm-modifier-shim.so /root/nano-src/gbm-modifier-shim.c -ldl
  bash "$REPO/nano/build-egl-wayland.sh"
  bash "$REPO/nano/install-vulkan.sh"
  done_ gpu-userspace
fi

if [[ $FIREFOX == 1 ]] && step firefox; then
  bash "$REPO/nano/add-mozilla-repo.sh"
  apt_in firefox
  done_ firefox
fi

if step power-app; then
  # Nano Power (power per rail, CPU/GPU limits) and the INA3221 power monitor in the DTB
  # (kernel bundles built before build/kernel/dt-overlays/40-ina3221.dtso lack it)
  N=$REPO/nano/power
  install -m 0755 "$N/nano-power" "$R/usr/local/bin/nano-power"
  install -m 0755 "$N/nano-power-set" "$R/usr/local/sbin/nano-power-set"
  install -D -m 0644 "$N/io.github.maxventeen.nanopower.policy" "$R/usr/share/polkit-1/actions/io.github.maxventeen.nanopower.policy"
  [[ $DESKTOP == 1 ]] && { apt_in python3-gi gir1.2-gtk-4.0 gir1.2-adw-1
    install -m 0644 "$N/io.github.maxventeen.NanoPower.desktop" "$R/usr/share/applications/"; }
  cp "$REPO/nano/add-power-monitor.sh" "$REPO/build/kernel/dt-overlays/40-ina3221.dtso" "$R/tmp/"
  J env OVERLAY=/tmp/40-ina3221.dtso bash /tmp/add-power-monitor.sh "/boot/dtb/$KREL/tegra210-p3450-0000.dtb"
  rm -f "$R/tmp/add-power-monitor.sh" "$R/tmp/40-ina3221.dtso"
  done_ power-app
fi

if [[ $EXTRA == 1 ]] && step extra-repos; then
  bash "$REPO/nano/add-extra-repos.sh"
  done_ extra-repos
fi

if step kernel; then
  # kernel, DTB, modules, xusb firmware; NVIDIA's drivers to /opt/nano-oot (as on the dual-boot card)
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  tar -xzf "$KBUNDLE" -C "$T"
  [[ $(cat "$T/nano/KERNELRELEASE") == "$KREL" ]] || die "kernel bundle is not $KREL"
  mkdir -p "$R/boot/dtb" "$R/lib/modules" "$R/lib/firmware"
  install -m 0644 "$T/boot/Image-$KREL" "$R/boot/"
  rm -rf "$R/boot/dtb/$KREL" "$R/lib/modules/$KREL"
  cp -a "$T/boot/dtb/$KREL" "$R/boot/dtb/"
  cp -a "$T/lib/modules/$KREL" "$R/lib/modules/"
  cp -a "$T/lib/firmware/." "$R/lib/firmware/"
  # (from this repository rather than the kernel bundle: the bundle's copy can be older)
  install -m 0755 "$REPO/build/kernel/nano/nano-mainline-limits.sh" "$R/usr/local/sbin/nano-mainline-limits"
  install -m 0644 "$REPO/build/kernel/nano/nano-mainline-limits.service" "$R/etc/systemd/system/"
  install -m 0755 "$T/nano/mainline-check.sh" "$R/usr/local/sbin/nano-mainline-check" 2>/dev/null || true
  rm -rf "$T"; trap - EXIT
  tar -xzf "$OBUNDLE" -C "$R" ./opt
  J depmod -a "$KREL"
  done_ kernel
fi

if step integrate; then
  N=$REPO/nano
  # boot services: NVIDIA display stack, GPU + RAM clock, CPU caps, first boot
  install -m 0755 "$N/oot-load.sh" "$R/usr/local/sbin/nano-oot-load"
  install -m 0755 "$N/nano-mainline-display" "$R/usr/local/sbin/nano-mainline-display"
  install -m 0755 "$N/nano-mainline-gpu" "$R/usr/local/sbin/nano-mainline-gpu"
  install -m 0755 "$N/nano-gpu-devfreq" "$R/usr/local/sbin/nano-gpu-devfreq"
  install -m 0755 "$N/native/nano-firstboot" "$R/usr/local/sbin/nano-firstboot"
  install -m 0644 "$N/nano-mainline-display.service" "$N/nano-mainline-gpu.service" \
    "$N/native/nano-firstboot.service" "$R/etc/systemd/system/"
  install -m 0644 "$N/99-nano-mainline-gpu.rules" "$R/etc/udev/rules.d/"
  # NetworkManager manages Ethernet too (Ubuntu's default leaves it to netplan); hostname.local
  mkdir -p "$R/etc/NetworkManager/conf.d"
  : > "$R/etc/NetworkManager/conf.d/10-globally-managed-devices.conf"
  if [[ $DESKTOP == 1 ]]; then
    mkdir -p "$R/etc/systemd/system/gdm.service.d" "$R/etc/environment.d"
    install -m 0644 "$N/native/gdm-nano-gpu.conf" "$R/etc/systemd/system/gdm.service.d/nano-gpu.conf"
    install -m 0644 "$N/native/90-nano-gpu.conf" "$R/etc/environment.d/"
    if [[ ! -e $R/usr/bin/gnome-shell.real ]]; then
      J dpkg-divert --local --rename --divert /usr/bin/gnome-shell.real --add /usr/bin/gnome-shell
    fi
    install -m 0755 "$N/native/gnome-shell-nano" "$R/usr/bin/gnome-shell"
  fi
  J sh -c "set -e
    getent group debug >/dev/null || groupadd -r debug
    systemctl enable nano-mainline-display.service nano-mainline-gpu.service \
      nano-mainline-limits.service nano-firstboot.service ssh.service NetworkManager.service \
      avahi-daemon.service systemd-resolved.service systemd-timesyncd.service
    mkdir -p /var/log/journal"
  [[ $DESKTOP == 1 ]] && J systemctl enable gdm.service
  if [[ $DESKTOP == 1 ]]; then J systemctl set-default graphical.target; else J systemctl set-default multi-user.target; fi
  # board's MAC into the DTB now (else nano-firstboot picks one)
  if [[ -n $MAC ]]; then
    # shellcheck disable=SC2046
    J fdtput -t bx "/boot/dtb/$KREL/tegra210-p3450-0000.dtb" /pcie@1003000/pci@2,0/ethernet@0,0 \
      local-mac-address $(echo "$MAC" | tr ':' ' ')
    echo "MAC $MAC written to the DTB"
  fi
  done_ integrate
fi

# --- settings: every run ----------------------------------------------------------------------
echo "== settings ($(date +%T))"
if [[ $CAPS == 1 ]]; then
  printf 'NANO_CPU_MAX_KHZ=1224000\nNANO_GPU_MAX_HZ=614400000\n' > "$R/etc/default/nano-mainline-limits"
  echo 'NANO_GPU_MAX_HZ=614400000' > "$R/etc/default/nano-mainline-gpu"
else
  rm -f "$R/etc/default/nano-mainline-limits" "$R/etc/default/nano-mainline-gpu"
fi
echo "$HOST" > "$R/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n::1\tlocalhost ip6-localhost ip6-loopback\nff02::1\tip6-allnodes\nff02::2\tip6-allrouters\n' "$HOST" > "$R/etc/hosts"
[[ -e $R/usr/share/zoneinfo/$TZONE ]] || die "unknown time zone $TZONE"
ln -sfn "/usr/share/zoneinfo/$TZONE" "$R/etc/localtime"; echo "$TZONE" > "$R/etc/timezone"
J sh -c "set -e
  grep -q '^en_US.UTF-8 UTF-8' /etc/locale.gen || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
  locale-gen >/dev/null; update-locale LANG=en_US.UTF-8"
J sh -c "set -e
  id $USERNAME >/dev/null 2>&1 || useradd -m -s /bin/bash $USERNAME
  for g in sudo adm video render audio plugdev input netdev lpadmin debug; do
    getent group \$g >/dev/null && usermod -aG \$g $USERNAME; done
  if id gdm >/dev/null 2>&1; then usermod -aG video,render gdm; fi
  id $USERNAME"
if [[ -n $PWHASH ]]; then J usermod -p "$PWHASH" "$USERNAME"
elif [[ -n $PW ]]; then printf '%s:%s\n' "$USERNAME" "$PW" | J chpasswd; fi
unset PW PW2
# Per card, made on the first boot: machine ID, SSH host keys. No build-time leftovers.
: > "$R/etc/machine-id"
rm -f "$R"/etc/ssh/ssh_host_*
J apt-get clean
nopolicy
du -sh "$R" 2>/dev/null | tail -1 || true
echo "=== rootfs ready: $R. Next: pc/make-native-image.sh"
