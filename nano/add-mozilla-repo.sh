#!/usr/bin/env bash
# Run ON THE NANO as root: sudo bash add-mozilla-repo.sh
# Mozilla's official APT repository in the 22.04 tree (/opt/jammy), so Firefox installs as a
# real .deb (Ubuntu 22.04's "firefox" package is only a transition to the Snap, and snaps are not
# available in the GNOME 42 session). Steps as Mozilla documents them; the signing key's
# fingerprint is checked, and a pin makes Mozilla's packages win over Ubuntu's.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
JAMMY_SH=${JAMMY_SH:-$HERE/jammy.sh}
# JAMMY_ROOT set: another 22.04 tree, entered with JAMMY_SH (the native image build on the PC).
[[ $EUID -eq 0 || -n ${JAMMY_ROOT:-} ]] || { echo "run with sudo" >&2; exit 1; }
"$JAMMY_SH" bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get install -y --no-install-recommends wget gnupg >/dev/null
install -d -m 0755 /etc/apt/keyrings
K=/etc/apt/keyrings/packages.mozilla.org.asc
wget -q https://packages.mozilla.org/apt/repo-signing-key.gpg -O $K
FP=$(gpg -n -q --import --import-options import-show $K 2>/dev/null | awk "/pub/{getline; gsub(/^ +| +\$/,\"\"); print}")
[ "$FP" = 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3 ] || { echo "Mozilla key fingerprint mismatch: $FP" >&2; rm -f $K; exit 1; }
echo "deb [signed-by=$K] https://packages.mozilla.org/apt mozilla main" > /etc/apt/sources.list.d/mozilla.list
printf "Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n" > /etc/apt/preferences.d/mozilla
apt-get update >/dev/null
apt-cache policy firefox | sed -n 1,3p'
