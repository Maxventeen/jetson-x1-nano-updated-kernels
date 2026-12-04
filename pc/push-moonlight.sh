#!/usr/bin/env bash
# Run ON THE PC as your normal user, after JOBS=$(nproc) build/moonlight/build-moonlight.sh --pc:
# copy what it installed under /usr/local in the PC tree (libnvmpi, FFmpeg with nvmpi,
# moonlight-qt) into the Nano's /opt/jammy/usr/local, then refresh the linker cache there.
# Also installs nano-moonlight as /usr/local/bin/moonlight (Wayland launcher; the binary
# becomes moonlight.bin) and the
# session's ALSA default (jammy-asound.conf -> /opt/jammy/etc/asound.conf).
# CUDA (also under /usr/local in the PC tree) is left out: the Nano's tree has its own.
# The Nano's tree must already have the runtime packages (build-moonlight.sh's deps step,
# run once on the Nano, installs them; so does: sudo bash build-moonlight.sh, stopped after
# "== mmapi").
#   pc/push-moonlight.sh user@nano-host             dual-boot card (/opt/jammy)
#   pc/push-moonlight.sh --native user@nano-host    native Ubuntu 22.04 card (/usr/local, /etc)
set -euo pipefail
T=/opt/jammy; IN="sudo chroot /opt/jammy"
[[ ${1:-} == --native ]] && { T=; IN=sudo; shift; }
NANO=${1:?usage: $0 [--native] user@nano-host}
R=${JAMMY_PC:-$HOME/nano-build/jammy}
[[ -x $R/usr/local/bin/moonlight ]] || { echo "!! $R/usr/local/bin/moonlight missing: build first" >&2; exit 1; }
ssh -o ConnectTimeout=10 "$NANO" true || { echo "!! cannot reach $NANO" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
scp -q "$HERE/../nano/nano-moonlight" "$HERE/../nano/jammy-asound.conf" "$NANO:/tmp/"
tar -C "$R/usr/local" --exclude='./cuda' --exclude='./cuda-*' -czf - . |
  ssh "$NANO" "sudo tar -C $T/usr/local --no-same-owner -xzf - &&
               B=$T/usr/local/bin &&
               sudo mv -f \$B/moonlight \$B/moonlight.bin &&
               sudo install -m 0755 /tmp/nano-moonlight \$B/moonlight &&
               sudo rm -f \$B/nano-moonlight &&
               sudo install -m 0644 /tmp/jammy-asound.conf $T/etc/asound.conf &&
               sudo sed -i 's|^Exec=nano-moonlight|Exec=moonlight|' $T/usr/local/share/applications/com.moonlight_stream.Moonlight.desktop &&
               $IN ldconfig &&
               $IN sh -c 'ls -la /usr/local/bin/moonlight /usr/local/bin/moonlight.bin; ldd /usr/local/bin/moonlight.bin | grep -c \"not found\" || true'"
