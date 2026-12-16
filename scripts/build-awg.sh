#!/bin/bash
# Build the AmneziaWG kernel module (amnezia-vpn/amneziawg-linux-kernel-module)
# against this tree and install it into the staging directory, so that
# scripts/build-deb.sh packages it with the kernel.
#
# The repository publishes tags (no GitHub Releases objects); the newest tag
# is used when AWG_VERSION is empty or "latest".
#
# Environment:
#   AWG_VERSION  tag to build (default: latest tag)
#   AWG_URL      tarball override (default: GitHub tag archive)
#   AWG_SHA256   expected sha256 of the tarball (optional; the build refuses
#                a mismatching tarball when set)
#   O            kernel build directory (default: <tree>/out)
#   STAGE        modules_install root (default: $O/stage)
set -euo pipefail

SRC=$(cd "$(dirname "$0")/.." && pwd)
O=${O:-$SRC/out}
STAGE=${STAGE:-$O/stage}
BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT

[ -s "$O/include/config/kernel.release" ] || { echo "build-awg: $O not built (run make modules first)" >&2; exit 1; }
KREL=$(cat "$O/include/config/kernel.release")

if [ -z "${AWG_VERSION:-}" ] || [ "${AWG_VERSION}" = "latest" ]; then
    AWG_VERSION=$(wget -qO- https://api.github.com/repos/amnezia-vpn/amneziawg-linux-kernel-module/tags | grep '"name"' | head -n 1 | sed -E 's/.*"name": *"([^"]+)".*/\1/')
    [ -n "$AWG_VERSION" ] || { echo "build-awg: cannot resolve the latest tag" >&2; exit 1; }
    echo "build-awg: latest tag is $AWG_VERSION"
fi
AWG_URL=${AWG_URL:-https://github.com/amnezia-vpn/amneziawg-linux-kernel-module/archive/refs/tags/${AWG_VERSION}.tar.gz}

wget -q -O "$BUILD/awg.tar.gz" "$AWG_URL"
if [ -n "${AWG_SHA256:-}" ]; then
    echo "${AWG_SHA256}  $BUILD/awg.tar.gz" | sha256sum -c - || { echo "build-awg: sha256 mismatch for $AWG_URL" >&2; exit 1; }
fi
mkdir -p "$BUILD/src"
tar -xzf "$BUILD/awg.tar.gz" -C "$BUILD/src" --strip-components=1
# wireguard-linux-compat layout: the module sources are under src/
[ -d "$BUILD/src/src" ] || { echo "build-awg: unexpected tarball layout (no src/)" >&2; exit 1; }

make -C "$O" M="$BUILD/src/src" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     WIREGUARD_VERSION="1.0.0" modules
make -C "$O" M="$BUILD/src/src" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     INSTALL_MOD_PATH="$STAGE" modules_install

found=$(find "$STAGE/lib/modules/$KREL" -name 'amneziawg.ko' | head -n 1)
[ -n "$found" ] || { echo "build-awg: amneziawg.ko not installed into $STAGE" >&2; exit 1; }
echo "build-awg: $AWG_VERSION -> $found ($(wc -c < "$found") bytes)"
