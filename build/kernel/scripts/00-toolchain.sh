#!/usr/bin/env bash
# fetch kernel.org's prebuilt aarch64 cross-compiler (no sudo, nothing system-wide).
# Signature: kernel.org crosstool tarballs are signed by Arnd Bergmann; the .sign covers the
# *uncompressed* tar. Verified with a project-local GPG home so the user's keyring is untouched.
set -euo pipefail

P1="$(cd "$(dirname "$0")/.." && pwd)"
GCC_VER=14.4.0
BASE=https://mirrors.edge.kernel.org/pub/tools/crosstool/files/bin/x86_64/$GCC_VER
TARBALL=x86_64-gcc-$GCC_VER-nolibc-aarch64-linux.tar.xz
SIGN=x86_64-gcc-$GCC_VER-nolibc-aarch64-linux.tar.sign
SIGNER=arnd@arndb.de

DL="$P1/downloads"; TC="$P1/toolchain"
export GNUPGHOME="$TC/.gnupg"
mkdir -p "$DL" "$TC" "$GNUPGHOME"; chmod 700 "$GNUPGHOME"

[[ -s $DL/$TARBALL ]] || curl -fsS -o "$DL/$TARBALL" "$BASE/$TARBALL"
[[ -s $DL/$SIGN    ]] || curl -fsS -o "$DL/$SIGN"    "$BASE/$SIGN"

gpg --batch --quiet --auto-key-locate clear,wkd,keyserver --locate-keys "$SIGNER" >/dev/null 2>&1 \
  || gpg --batch --quiet --keyserver hkps://keyserver.ubuntu.com --search-keys "$SIGNER" </dev/null >/dev/null 2>&1 || true
if xz -dc "$DL/$TARBALL" | gpg --batch --verify "$DL/$SIGN" - 2>"$P1/results/toolchain-gpg.txt"; then
  echo "signature OK: $(grep -m1 -o 'Good signature from .*' "$P1/results/toolchain-gpg.txt")"
else
  cat "$P1/results/toolchain-gpg.txt" >&2
  echo "!! toolchain signature did NOT verify — refusing to extract" >&2; exit 1
fi

rm -rf "$TC/gcc-$GCC_VER-nolibc"
tar -xf "$DL/$TARBALL" -C "$TC"
CC="$TC/gcc-$GCC_VER-nolibc/aarch64-linux/bin/aarch64-linux-gcc"
"$CC" --version | head -1
echo "CROSS_COMPILE=$TC/gcc-$GCC_VER-nolibc/aarch64-linux/bin/aarch64-linux-"
