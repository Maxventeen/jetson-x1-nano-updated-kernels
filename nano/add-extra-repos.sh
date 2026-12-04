#!/usr/bin/env bash
# Run ON THE NANO as root: sudo bash nano/add-extra-repos.sh [NAME ...]
# Adds package sources known to work on Ubuntu 22.04 arm64. Only the sources: install what you
# want from them afterwards (see the README's "Extra package sources"). NAME: any of
#   flathub     Flathub app store (needs flatpak; apps use software rendering)
#   ubuntu      Ubuntu's multiverse component and jammy-backports
#   docker      Docker CE                      apt install docker-ce docker-ce-cli containerd.io docker-compose-plugin
#   kitware     current CMake                  apt install cmake
#   deadsnakes  Python 3.11 and newer          apt install python3.13 python3.13-venv
#   nodejs      Node.js (NodeSource)           apt install nodejs
#   git         latest git (git-core PPA)      apt install git
#   tailscale   Tailscale VPN                  apt install tailscale
#   vscode      Visual Studio Code             apt install code
# Default: all of them. NANO_NODE_MAJOR picks the Node.js line (default 26, the current LTS).
# Each signing key's fingerprint is checked (Kitware's rotates yearly: its own keyring package
# keeps it current instead). Safe to run again.
# Native card: runs directly. Dual-boot card: adds them to the 22.04 tree in /opt/jammy (only the
# desktop apps are useful there; Docker and Tailscale need the 22.04 system running natively).
# The native image build (pc/make-native-rootfs.sh) runs it with JAMMY_ROOT/JAMMY_SH set.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ALL=(flathub ubuntu docker kitware deadsnakes nodejs git tailscale vscode)
(($#)) && SEL=("$@") || SEL=("${ALL[@]}")
for n in "${SEL[@]}"; do [[ " ${ALL[*]} " == *" $n "* ]] || { echo "unknown source '$n' (one of: ${ALL[*]})" >&2; exit 1; }; done
[[ $EUID -eq 0 || -n ${JAMMY_ROOT:-} ]] || { echo "run with sudo" >&2; exit 1; }
if [[ -n ${JAMMY_SH:-} ]]; then RUN=("$JAMMY_SH")                       # image build
elif grep -q 'VERSION_ID="22.04"' /etc/os-release; then RUN=()            # native card
else RUN=("$HERE/jammy.sh"); fi                                          # dual-boot: /opt/jammy

BODY='
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
NODE=$1; shift; SEL=" $* "
want() { [[ $SEL == *" $1 "* ]]; }
apt-get install -y -q --no-install-recommends curl gnupg ca-certificates >/dev/null
install -d -m 0755 /etc/apt/keyrings
fpr() {   # first primary key fingerprint (awk reads everything: an early exit would SIGPIPE gpg)
  gpg -n -q --import --import-options import-show "$1" 2>/dev/null | awk "/^pub/ && !d {getline; gsub(/ /,\"\"); print; d=1}" || true
}
key() {   # url file fingerprint: download a signing key and check it
  curl -fsSL "$1" -o "$2.new"
  local f; f=$(fpr "$2.new")
  [[ $f == "$3" ]] || { echo "!! key $1: fingerprint $f, expected $3" >&2; rm -f "$2.new"; exit 1; }
  mv "$2.new" "$2"; chmod 0644 "$2"
}
list() { echo "$2" > "/etc/apt/sources.list.d/$1"; echo "   $1"; }

if want ubuntu; then
  sed -i -E "/^deb .*ubuntu(-ports)?\/? jammy(-updates|-security)? /{/multiverse/!s/\$/ multiverse/}" /etc/apt/sources.list
  M=$(awk "/^deb .* jammy /{print \$2; exit}" /etc/apt/sources.list)
  grep -q "jammy-backports" /etc/apt/sources.list /etc/apt/sources.list.d/* 2>/dev/null ||
    list ubuntu-backports.list "deb ${M:-http://ports.ubuntu.com/ubuntu-ports} jammy-backports main restricted universe multiverse"
  echo "   multiverse on"
fi
if want docker; then
  key https://download.docker.com/linux/ubuntu/gpg /etc/apt/keyrings/docker.asc 9DC858229FC7DD38854AE2D88D81803C0EBFCD88
  list docker.list "deb [arch=arm64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu jammy stable"
fi
if want kitware; then
  if ! dpkg -s kitware-archive-keyring >/dev/null 2>&1; then
    curl -fsSL https://apt.kitware.com/keys/kitware-archive-latest.asc | gpg --dearmor --yes -o /usr/share/keyrings/kitware-archive-keyring.gpg
  fi
  list kitware.list "deb [signed-by=/usr/share/keyrings/kitware-archive-keyring.gpg] https://apt.kitware.com/ubuntu/ jammy main"
fi
if want deadsnakes; then
  key "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0xF23C5A6CF475977595C89F51BA6932366A755776" \
    /etc/apt/keyrings/deadsnakes.asc F23C5A6CF475977595C89F51BA6932366A755776
  list deadsnakes.list "deb [signed-by=/etc/apt/keyrings/deadsnakes.asc] https://ppa.launchpadcontent.net/deadsnakes/ppa/ubuntu jammy main"
fi
if want nodejs; then
  key https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key /etc/apt/keyrings/nodesource.asc 6F71F525282841EEDAF851B42F59B5F99B1BE0B4
  list nodesource.list "deb [arch=arm64 signed-by=/etc/apt/keyrings/nodesource.asc] https://deb.nodesource.com/node_$NODE.x nodistro main"
fi
if want git; then
  key "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0xE1DD270288B4E6030699E45FA1715D88E1DF1F24" \
    /etc/apt/keyrings/git-core.asc E1DD270288B4E6030699E45FA1715D88E1DF1F24
  list git-core.list "deb [signed-by=/etc/apt/keyrings/git-core.asc] https://ppa.launchpadcontent.net/git-core/ppa/ubuntu jammy main"
fi
if want tailscale; then
  key https://pkgs.tailscale.com/stable/ubuntu/jammy.noarmor.gpg /usr/share/keyrings/tailscale-archive-keyring.gpg 2596A99EAAB33821893C0A79458CA832957F5868
  list tailscale.list "deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/ubuntu jammy main"
fi
if want vscode; then
  # The names Microsoft uses, so the code package does not add a second copy of the source
  key https://packages.microsoft.com/keys/microsoft.asc /usr/share/keyrings/microsoft.asc BC528686B50D79E339D3721CEB3E94ADBE1229CF
  gpg --dearmor --yes -o /usr/share/keyrings/microsoft.gpg /usr/share/keyrings/microsoft.asc; rm -f /usr/share/keyrings/microsoft.asc
  rm -f /etc/apt/sources.list.d/vscode.list
  printf "Types: deb\nURIs: https://packages.microsoft.com/repos/code\nSuites: stable\nComponents: main\nArchitectures: amd64,arm64,armhf\nSigned-By: /usr/share/keyrings/microsoft.gpg\n" \
    > /etc/apt/sources.list.d/vscode.sources; echo "   vscode.sources"
  echo "code code/add-microsoft-repo boolean false" | debconf-set-selections
fi
# retried: under qemu-user (the image build on the PC) apt sometimes fails reading a list with
# "Cannot allocate memory", on a different file each time
for i in 1 2 3; do apt-get update -q >/dev/null && break; [[ $i == 3 ]] && exit 1; echo "   apt-get update failed, retrying"; sleep 2; done
if want kitware && ! dpkg -s kitware-archive-keyring >/dev/null 2>&1; then
  rm -f /usr/share/keyrings/kitware-archive-keyring.gpg   # as Kitware documents: the package owns it
  apt-get install -y -q kitware-archive-keyring >/dev/null
fi
if want flathub; then
  if command -v flatpak >/dev/null; then
    flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo && echo "   flathub (flatpak)"
  else echo "   flathub skipped: flatpak is not installed"; fi
fi
echo "newest versions now available:"
for p in docker-ce cmake python3.13 nodejs git tailscale code; do
  v=$(apt-cache policy "$p" 2>/dev/null | awk "/Candidate:/{print \$2}")
  [[ -n $v && $v != "(none)" ]] && printf "   %-10s %s\n" "$p" "$v"
done
true
'
"${RUN[@]}" bash -c "$BODY" add-extra-repos "${NANO_NODE_MAJOR:-26}" "${SEL[@]}"
