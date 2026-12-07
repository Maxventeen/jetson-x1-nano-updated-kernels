# Jetson Nano on mainline Linux 6.12: CUDA 12.6, GNOME 42, hardware video

Runs the original **Jetson Nano 4GB developer kit** on **mainline Linux 6.12.119**. NVIDIA's last release for it is kernel 4.9, Ubuntu 18.04 and CUDA 10.2. The GPU keeps working: NVIDIA's JetPack 6 (r36.5.2) drivers, patched to support the Nano's Tegra X1 again, run on top of the mainline kernel. On top of that come an **Ubuntu 22.04 desktop (GNOME 42)**, **CUDA 12.6**, NVIDIA OpenGL/Vulkan, **hardware video decode**

> **Status: working, experimental.** Tested on one board (B01 carrier, DisplayPort monitor).

There are two ways to install it:

| | Native Ubuntu 22.04 card | Dual-boot with NVIDIA's stock system |
|---|---|---|
| On the card | Ubuntu 22.04 and Linux 6.12 only | stock Ubuntu 18.04 + kernel 4.9, with Linux 6.12 and a 22.04 desktop added |
| How | build an image on a Linux PC, flash it | flash NVIDIA's image, then install on the Nano |
| Desktop | normal Ubuntu 22.04 GNOME (gdm login screen) | GNOME 42 started from a 22.04 tree in `/opt/jammy` |
| Status | **new: booted on a board**: GNOME on NVIDIA GL, first boot, Ubuntu updates checked; less mileage than dual-boot | **tested**: everything in "What works" was measured on it |

## Contents

- [What works](#what-works)
- [How it fits on the card](#how-it-fits-on-the-card)
- [What you need](#what-you-need)
- [Install: native Ubuntu 22.04 card](#install-native-ubuntu-2204-card)
- [Install: dual-boot with the stock system](#install-dual-boot-with-the-stock-system)
- [Day-to-day use](#day-to-day-use)
- [Recovery](#recovery)
- [Building from source](#building-from-source)
- [Repository layout](#repository-layout)

## What works

### Works

| Area | Status | Notes |
|---|---|---|
| Boot | ✅ mainline 6.12.119 from SD | one-shot trial boots, or as the default |
| CPU, RAM, USB, Ethernet, SD | ✅ | 4 cores with frequency scaling, RAM at 1600 MHz, USB 3 |
| Display | ✅ DisplayPort | tested at 1280x1024@60 |
| Desktop | ✅ GNOME Shell 42.9 (Wayland), GPU-composited | NVIDIA GLES 3.2 on the Maxwell GPU |
| OpenGL | ✅ OpenGL 4.6 (X11 apps), GLES 3.2 (Wayland apps) | glmark2 score 669 |
| Vulkan | ✅ Vulkan 1.3 | windows through a small WSI layer (one CPU copy per frame) |
| CUDA | ✅ CUDA 12.6, `sm_53` | `deviceQuery` and cuda-samples pass |
| GPU clock scaling, thermal | ✅ | fan, hardware throttling at 90 °C |
| Hardware video decode | ✅ H.264 and HEVC (8-bit) | GStreamer `nvv4l2decoder`; FFmpeg `h264_nvmpi`/`hevc_nvmpi`, ~97 fps at 1080p |
| Moonlight streaming | ✅ 1080p60 HEVC from a Sunshine PC | hardware decode, native Wayland |
| Installing apps | ✅ GNOME Software and `sudo apt` (Ubuntu 22.04 packages), Firefox, Flatpak | |

### Partly working

| Area | Status |
|---|---|
| Flatpak apps (e.g. Chromium) | run, but with **software rendering**: Flatpak runtimes have no NVIDIA Tegra GL |
| GPU performance | GL texture compression is off (it corrupted the desktop), costing 20–35% in heavy scenes |
| Vulkan | no vsync on X11; `VK_KHR_display` (no compositor) fails |
| Video in browsers | software decode only: browsers can't use NVDEC |
| Audio | no sound server in the desktop; Moonlight audio not set up |
| Power | **a 5 V 3 A supply is marginal.** The board has powered off under load. Clock caps below keep it stable; a 4 A supply is better |

### Not working / not done

NVENC (hardware encode), CSI camera, HDMI (untested, DisplayPort only), Wi-Fi/Bluetooth/suspend (untested), 10-bit HEVC, Snaps, Google Chrome (no ARM64 Linux build). On the dual-boot card a few stock L4T services fail harmlessly on mainline (`nvargus-daemon`, `nvphs`, ...).

## How it fits on the card

The Nano's bootloader lives in flash on the module. It reads `/boot/extlinux/extlinux.conf` from the card's first partition (`APP`) and boots what that lists. Nothing else on the card is needed to boot.

**Native card:** `APP` holds a normal Ubuntu 22.04 system with Linux 6.12, NVIDIA's drivers in `/opt/nano-oot`, and NVIDIA's r36.5.2 libraries (GL, Vulkan, CUDA 12.6, video) installed system-wide. Boot services load the drivers before the gdm login screen starts.

**Dual-boot card:** you start from NVIDIA's stock SD card image and add three things. The stock system is never replaced:

```
SD card (one ext4 partition)
├── stock L4T 32.7.6: Ubuntu 18.04 + kernel 4.9     ← boot entry "primary" (default)
├── /boot/Image-6.12.119-nano, /lib/modules/...     ← boot entry "mainline": the new kernel
├── /opt/nano-oot/6.12.119-nano/                    ← NVIDIA's GPU/display/video drivers, patched
└── /opt/jammy/                                     ← Ubuntu 22.04: GNOME 42, CUDA 12.6,
                                                      NVIDIA GL/Vulkan/video libraries, apps
```

On a mainline boot, the 18.04 system's systemd loads the drivers and then starts GNOME 42 from `/opt/jammy` in a sandbox instead of the 18.04 login screen. **It isn't a native 22.04 install:** 18.04 is still the base system underneath. Everything you use in the desktop (apps, `apt`, GNOME Software) is 22.04.

## What you need

- **Jetson Nano Developer Kit 4GB, B01 carrier**, with a fan.
- **Power:** a 5 V **4 A** barrel supply with the J48 jumper fitted. A 3 A supply works with the clock caps in step 3, but has powered the board off.
- **microSD card, 64 GB** or larger. The finished card uses about 25 GB.
- **DisplayPort monitor** (HDMI is untested), **Ethernet**, keyboard and mouse.
- A PC to flash the card and to SSH into the Nano. Building the native image, building from source and building Moonlight need a Linux x86_64 PC (native image: about 15 GB free).

## Install: native Ubuntu 22.04 card

> **New.** Booted on a board: the GNOME desktop runs on NVIDIA's GL, the first boot fills the card, and Ubuntu's own updates install cleanly. It has had less use than the dual-boot method below, which is the fallback if something doesn't work.

**The board's bootloader must be from JetPack 4.6 (L4T 32.7).** It lives in flash on the module, not on the card. A board that has run an updated JetPack 4.6 card already has it. If you're not sure, do step 1 of the dual-boot method once (flash NVIDIA's image, boot it, `sudo apt full-upgrade`, reboot), then come back here.

### 1. Build the image (on a Linux PC)

Everything runs as your normal user, with no `sudo` except for installing qemu. Arm64 programs run under qemu. It takes about 20 minutes, mostly downloads.

```bash
sudo pacman -S qemu-user-static qemu-user-static-binfmt      # Arch/Manjaro
# sudo apt install qemu-user-static binfmt-support           # Debian/Ubuntu
git clone https://github.com/Maxventeen/jetson-x1-nano-updated-kernels.git
cd jetson-x1-nano-updated-kernels
pc/make-native-rootfs.sh        # asks for the password of the user "nano"
pc/make-native-image.sh         # → ~/nano-build/jetson-nano-native.img (about 4.2 GB)
```

`make-native-rootfs.sh` downloads the kernel and driver bundles from this repository's Releases page, or uses the ones you pass with `--kernel`/`--oot` (see [Building from source](#building-from-source)). Options:

| Option | Default |
|---|---|
| `--user NAME` | `nano` |
| `--hostname NAME` | `jetson-nano` |
| `--timezone ZONE` | the PC's time zone |
| `--mac XX:XX:XX:XX:XX:XX` | the board's MAC from the bootloader, or a stable generated one. To keep your stock system's address, run `cat /sys/class/net/eth0/address` on it and pass that |
| `--no-clock-caps` | caps on: CPU 1224 MHz, GPU 614.4 MHz, for a 3 A supply. Use this only with a 4 A supply |
| `--no-desktop` | desktop on. Headless: CUDA, SSH and video decode, no GNOME |
| `--no-firefox` | Firefox (Mozilla's .deb) on |
| `--no-extra-repos` | extra package sources on: Flathub, Docker, Node.js and more (see [Optional extras](#4-optional-extras)). Only the sources are added, nothing is installed from them |
| `--set-password` | ask for the password again on a rebuild |

Steps that finished are skipped on a rerun, so changing an option and rerunning only redoes the settings. To start over, delete `~/nano-build/native` and `~/nano-build/native.stamps`.

### 2. Flash it

With [balenaEtcher](https://etcher.balena.io/), or on Linux (replace `/dev/sdX` with your card; `lsblk` shows it, and everything on it is erased):
```bash
sudo dd if=~/nano-build/jetson-nano-native.img of=/dev/sdX bs=4M conv=fsync status=progress
```

### 3. First boot

Put the card in the Nano with the monitor and Ethernet connected, and power it on. The first boot takes a minute longer. It grows the partition to fill the card, creates SSH keys and a 2 GB swapfile, and sets the Ethernet MAC. Then the Ubuntu login screen appears: log in as `nano`.

Over the network: `ssh nano@jetson-nano.local`, or use the address your router shows. Check the GPU driver:
```bash
uname -r                  # 6.12.119-nano
ls /dev/nvgpu/igpu0/      # the GPU driver is up
nvcc --version            # CUDA 12.6
```

### 4. Optional extras

- **Extra package sources.** The image comes with these sources set up, but nothing is installed from them. Install what you want:

  | Source | Install with |
  |---|---|
  | Flathub (apps use software rendering) | `flatpak install flathub org.videolan.VLC`, or GNOME Software |
  | Ubuntu multiverse and jammy-backports | `sudo apt install unrar` etc. |
  | Docker | `sudo apt install docker-ce docker-ce-cli containerd.io docker-compose-plugin`, then `sudo usermod -aG docker $USER` |
  | Kitware (current CMake) | `sudo apt install cmake` |
  | deadsnakes (Python 3.11 and newer) | `sudo apt install python3.13 python3.13-venv` (the system Python stays 3.10) |
  | NodeSource (Node.js 26 LTS) | `sudo apt install nodejs` |
  | git-core PPA (latest git) | comes with the next update |
  | Tailscale | `sudo apt install tailscale`, then `sudo tailscale up` |
  | VS Code | `sudo apt install code` |

  A card built without them, or with `--no-extra-repos`, can add them later: `sudo bash nano/add-extra-repos.sh` from a copy of this repository on the Nano, or only some, e.g. `... add-extra-repos.sh docker nodejs`. Skip `nvidia-jetpack`, `nvidia-l4t-*`, TensorRT, cuDNN, VPI and `nvidia-container-toolkit` from NVIDIA's r36.5 source: they are built for Orin, and some L4T packages change the boot setup. From that source, use only the CUDA 12.6 packages (`cuda-*-12-6`, `libcublas-dev-12-6`, ...). Also avoid Mesa PPAs (kisak, oibaf): they replace the GBM library the desktop depends on.
- **Moonlight:** build it on the PC as in [dual-boot step 6](#6-optional-moonlight-game-streaming). On the Nano, install its runtime libraries with `sudo apt install --no-install-recommends` and the same package list as there. Then, on the PC, run `pc/push-moonlight.sh --native nano@jetson-nano.local`.
- **Clock caps:** set them in the Nano Power app (see [Power and clock limits](#power-and-clock-limits)), or edit `/etc/default/nano-mainline-limits` (CPU, cores) and `/etc/default/nano-mainline-gpu` (GPU). Delete both for no caps.

## Install: dual-boot with the stock system

Commands marked **On the Nano** run on the Nano, over SSH or in a terminal there. Steps 1–3 run on the stock system.

### 1. Flash the stock image

1. Download the **Jetson Nano Developer Kit SD Card Image** (JetPack 4.6.x) from NVIDIA's [Jetson download center](https://developer.nvidia.com/embedded/downloads).
2. Flash it with [balenaEtcher](https://etcher.balena.io/), or on Linux (replace `/dev/sdX` with your card; `lsblk` shows it, and everything on it is erased):
   ```bash
   unzip -p jetson-nano-jp46*-sd-card-image.zip | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
   ```
3. Boot the Nano, finish the first-boot setup (the user you create here becomes the desktop user), then update to the final release, L4T 32.7.6:

   **On the Nano:**
   ```bash
   sudo apt update && sudo apt full-upgrade -y
   sudo apt install -y git device-tree-compiler curl
   cat /etc/nv_tegra_release        # should say R32 (release), REVISION: 7.6
   sudo reboot
   ```

### 2. Get this repository and the kernel bundles

**On the Nano:**
```bash
git clone https://github.com/Maxventeen/jetson-x1-nano-updated-kernels.git ~/jetson-x1-nano-updated-kernels
cd ~/jetson-x1-nano-updated-kernels
R=https://github.com/Maxventeen/jetson-x1-nano-updated-kernels/releases/latest/download
for f in nano-6.12.119-nano.tar.gz nano-oot-r36.5.2-6.12.119-nano.tar.gz; do
  curl -fLO "$R/$f" && curl -fLO "$R/$f.sha256"
done
sha256sum -c nano-6.12.119-nano.tar.gz.sha256 nano-oot-r36.5.2-6.12.119-nano.tar.gz.sha256
```
To build the bundles yourself instead, see [Building from source](#building-from-source), then copy the two `.tar.gz` files and their `.sha256` files to `~/jetson-x1-nano-updated-kernels` on the Nano.

### 3. Install the kernel and drivers, then test boot

**On the Nano**, in `~/jetson-x1-nano-updated-kernels`:
```bash
# Kernel, modules and device tree (adds a "mainline" boot entry; stock stays the default).
# The in-tree host1x/tegra-drm are blacklisted so NVIDIA's drivers can take over.
mkdir -p ~/nano-mainline && tar -xzf nano-6.12.119-nano.tar.gz -C ~/nano-mainline
sudo ~/nano-mainline/nano/install-on-nano.sh --append "modprobe.blacklist=host1x,tegra_drm"

# NVIDIA drivers (/opt/nano-oot), display service, video engine firmware names
sudo tar -xzf nano-oot-r36.5.2-6.12.119-nano.tar.gz -C / ./opt
sudo nano/install-display.sh
sudo nano/install-video-firmware.sh
```

**With a 3 A power supply**, cap the clocks (applies to both kernels). Skip this with a 4 A supply:
```bash
printf 'NANO_CPU_MAX_KHZ=1224000\nNANO_GPU_MAX_HZ=614400000\n' | sudo tee /etc/default/nano-mainline-limits
echo 'NANO_GPU_MAX_HZ=614400000' | sudo tee /etc/default/nano-mainline-gpu
```

**Test boot** the new kernel once. If anything goes wrong, the next reboot goes back to stock:
```bash
sudo ~/nano-mainline/nano/trial-boot.sh --reboot
```
SSH comes back on the same address; `uname -r` should print `6.12.119-nano`. If the board doesn't come back within about 3 minutes, see [Recovery](#recovery).

### 4. Install Ubuntu 22.04 and the GNOME 42 desktop

This takes a while; `/opt/jammy` ends up around 9 GB. **On the Nano** (either kernel), in `~/jetson-x1-nano-updated-kernels`:

```bash
# Ubuntu 22.04 base, CUDA 12.6 and NVIDIA's r36.5.2 core libraries in /opt/jammy
sudo nano/make-jammy.sh
```

NVIDIA's graphics and video libraries (unpacked rather than installed: their install scripts expect a newer Jetson):
```bash
V=36.5.2-20260716114719
sudo mkdir -p /opt/jammy/root/nano-src/debs && sudo cp nano/* /opt/jammy/root/nano-src/
sudo nano/jammy.sh sh -c "cd /root/nano-src/debs && apt-get download \
  nvidia-l4t-3d-core=$V nvidia-l4t-wayland=$V nvidia-l4t-x11=$V nvidia-l4t-init=$V nvidia-l4t-gbm=$V \
  nvidia-l4t-multimedia=$V nvidia-l4t-multimedia-utils=$V nvidia-l4t-gstreamer=$V &&
  for d in *.deb; do dpkg-deb -x \$d /; done && bash /root/nano-src/setup-3d.sh"
```

GNOME 42:
```bash
sudo nano/jammy.sh bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  gnome-session gnome-shell gnome-settings-daemon gnome-terminal nautilus gnome-control-center \
  xwayland bubblewrap dbus-x11 at-spi2-core gnome-keyring yaru-theme-gtk yaru-theme-icon \
  yaru-theme-gnome-shell yaru-theme-sound fonts-ubuntu fonts-cantarell adwaita-icon-theme-full \
  gsettings-desktop-schemas gnome-shell-extension-ubuntu-dock mesa-utils mesa-utils-extra \
  librsvg2-common glib-networking xdg-desktop-portal-gnome ubuntu-session gnome-screenshot \
  gstreamer1.0-tools gstreamer1.0-plugins-base gstreamer1.0-plugins-good"
```

The desktop session, GPU services, native Wayland GL and Vulkan. Run `install-gnome42.sh` with `sudo` as the user who will use the desktop:
```bash
sudo bash nano/install-gnome42.sh --enable    # mainline boots now start GNOME 42
sudo bash nano/build-egl-wayland.sh           # egl-wayland 1.1.13 (native Wayland GL apps)
sudo bash nano/install-vulkan.sh              # Vulkan loader + the WSI layer
```

Boot into the desktop:
```bash
sudo ~/nano-mainline/nano/trial-boot.sh --reboot
```

### 5. Optional: Firefox and Flatpak

**On the Nano:**
```bash
sudo bash nano/add-mozilla-repo.sh    # then, in a desktop terminal: sudo apt install firefox
```
In a terminal **inside the GNOME 42 desktop**, as your user (adds Flathub; apps use software rendering):
```bash
sh ~/jetson-x1-nano-updated-kernels/nano/setup-flatpak.sh
```

Optional: `sudo bash ~/jetson-x1-nano-updated-kernels/nano/add-extra-repos.sh` over SSH or from the 18.04 desktop (not inside GNOME 42, where `sudo` goes through PackageKit) adds the native card's [extra package sources](#4-optional-extras) to the 22.04 tree. Only the desktop apps are useful there; Docker and Tailscale need 22.04 running natively.

### 6. Optional: Moonlight game streaming

Moonlight is built on the PC: a full compile on the Nano can power it off. The PC builds in an arm64 copy of the 22.04 tree under qemu.

**On the PC** (Linux x86_64), in a clone of this repository:
```bash
sudo pacman -S qemu-user-static qemu-user-static-binfmt          # Arch/Manjaro
# sudo apt install qemu-user-static binfmt-support               # Debian/Ubuntu
pc/make-jammy-pc.sh                                              # → ~/nano-build/jammy
JOBS=$(nproc) build/moonlight/build-moonlight.sh --pc            # libnvmpi + FFmpeg 7.1 + moonlight-qt
```

**On the Nano**, install Moonlight's runtime libraries into the 22.04 tree (about 300 MB):
```bash
sudo nano/jammy.sh bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  libdrm-dev libegl-dev libgles-dev libwayland-dev libx11-dev libssl-dev libopus-dev \
  libsdl2-dev libsdl2-ttf-dev qt6-base-dev libqt6opengl6-dev qt6-declarative-dev libqt6svg6-dev \
  qt6-wayland qml6-module-qtquick-controls qml6-module-qtquick-templates \
  qml6-module-qtquick-layouts qml6-module-qtqml-workerscript qml6-module-qtquick-window \
  qml6-module-qtquick && apt-get clean"
```

**On the PC**, copy it over. This needs SSH key login and `sudo` without a password prompt on the Nano:
```bash
pc/push-moonlight.sh <user>@<nano-ip>
```
Moonlight appears in the app grid. Add your PC running [Sunshine](https://github.com/LizardByte/Sunshine), pair, and stream. Ctrl+Alt+Shift+S shows the decoder in use (`hevc_nvmpi`/`h264_nvmpi`).

## Day-to-day use

**Native card:** it's an ordinary Ubuntu 22.04 system. Use `sudo apt` and GNOME Software, and Settings for users, network and displays. Don't install Ubuntu's own kernel packages: the board boots only the kernel listed in `/boot/extlinux/extlinux.conf`.

### Power and clock limits

**Nano Power** (in the app grid, native card) shows the board's power use and sets the CPU and GPU limits:

- **Power, measured:** the module's 5 V input, the GPU rail and the CPU rail, from the module's INA3221 power monitor, with a 2-minute graph, the peak, and the lowest input voltage. If the input drops below 4.85 V, the supply or its cable can't keep up: that is what powers the board off under load.
- **Limits:** CPU maximum clock, number of CPU cores, GPU maximum clock, or a preset (Low power, 5 V 3 A supply, Balanced, Stock maximum, Max clocks). Max clocks runs the CPU at 1912.5 MHz, above NVIDIA's 1479 MHz rating: the mainline kernel's table goes that high, but whether a given chip is stable there is luck of the draw. The app shows the estimated draw at full load for the chosen limits. **Apply** asks for your password; **Keep after reboot** saves them.
- **In a terminal:** `nano-power status` (one reading) or `nano-power watch`; set limits with `sudo nano-power-set --cpu-max 1224000 --cores 4 --gpu-max 614400000 [--save]`.

Measured on one board with a fan, all 4 CPU cores busy in `stress-ng --verify` and the GPU in gpu-burn:

| CPU / GPU clocks | Load | Module input | GPU rail | CPU rail |
|---|---|---|---|---|
| any | Idle, desktop running | 2.5 W | 0.04 W (power-gated) | 0.6 W |
| 1224 / 614.4 MHz | GPU only | 5.3 W | 2.5 W | 0.6 W |
| 1224 / 614.4 MHz | GPU and CPU | 7.2 W | 2.5 W | 2.4 W |
| 1428 / 921.6 MHz (stock maximum) | GPU and CPU | 11.2 W | 5.5 W | 3.0 W |
| 1734 / 921.6 MHz | GPU and CPU | 13.0 W | 5.6 W | 4.8 W |
| 1912.5 MHz | CPU only | 8.1 W | 0.1 W | 5.8 W |

A 5 V 3 A micro-USB supply sagged to 4.67 V at only 4 W, and the board powered off under the 7 W load. A 5 V 6 A barrel-jack supply (with the J48 jumper fitted) handled the stock maximum. At 13 W it sagged to about 4.7 V, so at full CPU and GPU load past the stock maximum, the cable's thickness and length matter as much as the supply's rating.

The power monitor needs a device tree entry that mainline lacks. Kernel bundles built from this repository include it (`build/kernel/dt-overlays/40-ina3221.dtso`); on a card from an older bundle, `sudo bash nano/install-nano-power.sh` installs the app and adds it (`nano/add-power-monitor.sh`); reboot once. Without it, the app estimates power from clocks and load.

**Dual-boot card:**

- **Boot mainline once:** `sudo ~/nano-mainline/nano/trial-boot.sh --reboot`. The next reboot is stock again.
- **Make mainline the default:**
  ```bash
  sudo sed -i 's/^DEFAULT .*/DEFAULT mainline/' /boot/extlinux/extlinux.conf
  ```
  Undo with `DEFAULT primary`. Stock stays on the card either way.
- **Turn off the GNOME 42 desktop on mainline:** `sudo rm /etc/nano-gnome42.enable`. Stock always gets its own 18.04 desktop.
- **Install software:** GNOME Software, or `sudo apt install ...` in a desktop terminal (22.04 packages).

### Known issues (dual-boot card)

- If mainline dies before it reaches userspace, every boot keeps going to mainline until you fix the card from a PC (see [Recovery](#recovery)).
- One boot hung while the GPU driver loaded; a power cycle fixed it.
- After you log out of GNOME 42, the 18.04 login screen (gdm) comes back. To start GNOME 42 again without rebooting, stop gdm, wait a few seconds, then: `sudo touch /run/nano-gnome42-active; sudo systemctl start nano-gnome42`.

## Recovery

**Native card:** if it doesn't boot, put the card in a Linux PC and mount its partition. You can fix `/boot/extlinux/extlinux.conf` there (for example, add kernel arguments to the `APPEND` line), and read the failed boot's log with `journalctl -D <mountpoint>/var/log/journal -b -1`. Or flash the image again.

**Dual-boot card:** if a mainline boot never comes back, power off and put the card in a Linux PC. Find it with `lsblk`, then run, from a clone of this repository:
```bash
sudo pc/recover-sd.sh /dev/sdX                          # boot entry back to stock
sudo pc/recover-sd.sh /dev/sdX --restore-dtb <suffix>   # also restore a saved device tree
```
Device-tree updates keep the previous DTB as `tegra210-p3450-0000.dtb.<suffix>`. Boot stock, then `journalctl -b -1` shows the failed boot's log, if it got that far.

**No serial console?** The kernel log can be streamed over the network. Install with `install-on-nano.sh --netconsole <pc-ip> ...` in step 3, and run `pc/netconsole-listen.sh` on the PC (needs `socat`) before you reboot. It logs to `./netconsole-<time>.log`.

## Building from source

The release bundles are built from mainline Linux 6.12.119 and NVIDIA's r36.5.2 public sources, with the patches in this repository. To build them yourself you need a Linux x86_64 PC with about 30 GB free, git, make, gcc, bc, flex, bison, openssl, zstd, curl and gpg. Tested on Manjaro. The kernel's packaging step takes `xusb.bin` from the PC's `/usr/lib/firmware` (the `linux-firmware` package, zstd-compressed as on Arch).

```bash
# Kernel 6.12.119 + device tree → build/kernel/out/nano-6.12.119-nano.tar.gz
cd build/kernel
scripts/00-toolchain.sh        # kernel.org GCC 14.4 cross compiler (signature checked)
scripts/01-fetch-kernel.sh     # linux-stable v6.12.119 + patches/
scripts/02-configure.sh        # arm64 defconfig + config/nano.config
scripts/03-build.sh
scripts/04-package.sh

# NVIDIA r36.5.2 drivers + patches → build/nvidia-oot/out/nano-oot-r36.5.2-6.12.119-nano.tar.gz
cd ../nvidia-oot
scripts/01-fetch-sources.sh    # public_sources.tbz2 (sha256 pinned in results/)
scripts/02-build-oot.sh
scripts/03-package-oot.sh
```

## Repository layout

| Folder | What | Runs on |
|---|---|---|
| `nano/` | install scripts, services and helpers for the board; `nano/native/` holds the native card's extra files (first-boot setup, gdm and GNOME Shell GPU settings), `nano/power/` the Nano Power app | the Nano |
| `pc/` | native image build (`make-native-rootfs.sh`, `make-native-image.sh`), recovery, netconsole listener, Moonlight build tree and push | the PC |
| `build/kernel/` | kernel build: scripts, config fragment, device tree, 3 kernel patches, and the scripts bundled into the kernel tarball (`nano/`: install, trial boot, clock caps) | the PC |
| `build/nvidia-oot/` | NVIDIA driver build: scripts and 26 patches that bring Tegra210 back to the r36.5.2 drivers | the PC |
| `build/moonlight/` | Moonlight + FFmpeg (NVDEC) build script and a jetson-ffmpeg patch | PC or Nano |

No NVIDIA binaries, kernel sources or Ubuntu packages are stored here. The scripts download them from kernel.org, NVIDIA and Ubuntu and check their checksums.

## Disclaimer

This is an unofficial hobby project, not affiliated with or supported by NVIDIA. Flashing the native image erases the card. The dual-boot install keeps the stock system on the card as the default boot entry, but keep a backup of anything on the card that matters.
