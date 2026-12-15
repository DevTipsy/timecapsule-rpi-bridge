#!/bin/bash
# Compile afpfs-ng (client AFP) et en fait un paquet .deb, sans Docker.
# Builds afpfs-ng into a .deb natively (no Docker).
#
# Usage : sudo bash tools/build-afpfs-ng.sh [dossier_de_sortie]
#
# Sources figées (mêmes versions que celles testées) :
#   - afpfs-ng de simonvetter (avec DHX2 via libgcrypt)
#   - les correctifs de compilation de rc2dev/afpfs-ng-deb
#   - nos correctifs configs/afpfs-ng-*.patch (dsi_recv, délai de 5 min)
#   - allow_other / changeuid, pour que Samba puisse lire le montage
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$REPO_DIR/dist}"
AFPFS_URL=https://github.com/simonvetter/afpfs-ng
AFPFS_COMMIT=f6e24eb73c9283732c3b5d9cb101a1e2e4fade3e
DEB_PATCHES_URL=https://github.com/rc2dev/afpfs-ng-deb
DEB_PATCHES_COMMIT=aec349e53dd09cfadb972b95bb0662e50747d05a
VERSION=0.8.2-tc3

export DEBIAN_FRONTEND=noninteractive
apt-get install -y -q --no-install-recommends git ca-certificates build-essential \
    libfuse-dev libreadline-dev libgcrypt20-dev dpkg-dev lsb-release patch >/dev/null

W=$(mktemp -d /tmp/afpfs-build.XXXXXX)
trap 'rm -rf "$W"' EXIT
git clone -q "$AFPFS_URL" "$W/src"
git -C "$W/src" checkout -q "$AFPFS_COMMIT"
git clone -q "$DEB_PATCHES_URL" "$W/deb"
git -C "$W/deb" checkout -q "$DEB_PATCHES_COMMIT"

cd "$W/src"
for p in "$W"/deb/patches/*.patch "$REPO_DIR"/configs/afpfs-ng-*.patch; do
    echo "== $(basename "$p")"
    patch -p0 --forward < "$p"
done
sed -i "s/static int changeuid=0/static int changeuid=1/" fuse/client.c
sed -i "s/if (arg->changeuid) {/if (1) {/" fuse/commands.c
grep -q 'if (1) {' fuse/commands.c
grep -q "DSI reply too large" lib/dsi.c
grep -q "define DSI_DEFAULT_TIMEOUT 300" include/afpfs-ng/dsi.h

# Code de 2008 : on garde les avertissements de GCC 14 comme avertissements
CFLAGS="-O2 -g -fcommon -Wno-implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=int-conversion" \
    ./configure --prefix=/usr >/dev/null
make -j"$(nproc)" >/dev/null
ARCH=$(dpkg --print-architecture)
ROOT="$W/pkg"
make install DESTDIR="$ROOT" >/dev/null
rm -f "$ROOT"/usr/lib/*.la

mkdir -p "$ROOT/DEBIAN"
cat > "$ROOT/DEBIAN/control" <<CTL
Package: afpfs-ng
Version: $VERSION
Section: utils
Priority: optional
Architecture: $ARCH
Depends: fuse3 | fuse, libfuse2t64 | libfuse2, libgcrypt20, libgmp10, libreadline8t64 | libreadline8
Maintainer: timecapsule-rpi-bridge <noreply@github.com>
Description: Client for the Apple Filing Protocol (Time Capsule bridge build)
 afpfs-ng with DHX2 authentication, allow_other, the dsi_recv overflow fix
 and a 5 minute AFP request timeout.
CTL
cat > "$ROOT/DEBIAN/postinst" <<'SH'
#!/bin/sh
ldconfig
SH
chmod 755 "$ROOT/DEBIAN/postinst"

mkdir -p "$OUT_DIR"
DEB="$OUT_DIR/afpfs-ng_${VERSION}_${ARCH}.deb"
dpkg-deb --root-owner-group --build "$ROOT" "$DEB" >/dev/null
echo "$DEB"
