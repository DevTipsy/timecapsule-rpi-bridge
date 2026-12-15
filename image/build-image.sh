#!/bin/bash
# =============================================================================
#  Fabrique l'image « prête à flasher » du pont Time Capsule.
#  Builds the ready-to-flash Raspberry Pi image.
#
#  Part de Raspberry Pi OS Lite 64 bits officiel, y installe le pont (scripts,
#  services, afpfs-ng compilé, page web) et nomme le Pi « timecapsule ».
#  Au premier démarrage, la page http://timecapsule.local/ propose l'assistant.
#
#  À lancer en root sur une machine Linux arm64 (un Pi, ou ubuntu-24.04-arm
#  dans GitHub Actions) : le chroot exécute directement les binaires arm64.
#
#  Usage : sudo bash image/build-image.sh [dossier_de_sortie]
# =============================================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$(realpath -m "${1:-$REPO_DIR/dist}")"
BASE_URL="${BASE_URL:-https://downloads.raspberrypi.com/raspios_lite_arm64_latest}"
HOSTNAME_IMG=timecapsule
GROW_MB=1536
VERSION="$(git -C "$REPO_DIR" describe --tags --always 2>/dev/null || echo dev)"

[ "$(id -u)" -eq 0 ] || { echo "À lancer en root (sudo)" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "Machine arm64 requise (chroot natif)" >&2; exit 1; }
for c in curl xz losetup parted resize2fs e2fsck sha256sum; do
    command -v "$c" >/dev/null || { echo "Outil manquant : $c" >&2; exit 1; }
done

W="$(mktemp -d /tmp/tcimg.XXXXXX)"
MNT="$W/root"
LOOP=""
cleanup() {
    set +e
    for m in dev/pts dev proc sys run boot/firmware; do mountpoint -q "$MNT/$m" && umount -l "$MNT/$m"; done
    mountpoint -q "$MNT" && umount -l "$MNT"
    [ -n "$LOOP" ] && losetup -d "$LOOP"
    rm -rf "$W"
}
trap cleanup EXIT

echo "== Téléchargement de Raspberry Pi OS Lite (arm64)"
# L'adresse « latest » redirige vers l'image du moment ; sa somme SHA-256 est publiée à côté.
real_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$BASE_URL")"
curl -fsSL -o "$W/base.img.xz" "$real_url"
curl -fsSL -o "$W/base.sha256" "$real_url.sha256"
(cd "$W" && echo "$(awk '{print $1}' base.sha256)  base.img.xz" | sha256sum -c -)
echo "   $(basename "$real_url")"

echo "== Préparation de l'image"
xz -d -T0 "$W/base.img.xz"
IMG="$W/base.img"
truncate -s +"${GROW_MB}M" "$IMG"
parted -s "$IMG" resizepart 2 100%
LOOP="$(losetup -P --show -f "$IMG")"
e2fsck -fy "${LOOP}p2" >/dev/null || true
resize2fs "${LOOP}p2" >/dev/null
mkdir -p "$MNT"
mount "${LOOP}p2" "$MNT"
mount "${LOOP}p1" "$MNT/boot/firmware"
for m in dev dev/pts proc sys run; do mount --bind "/$m" "$MNT/$m"; done
# DNS pour apt dans le chroot (le fichier d'origine est remis ensuite)
cp -a "$MNT/etc/resolv.conf" "$W/resolv.conf.orig" 2>/dev/null || true
rm -f "$MNT/etc/resolv.conf"; cp /etc/resolv.conf "$MNT/etc/resolv.conf"

echo "== Installation du pont"
install -d "$MNT/opt/timecapsule-bridge"
tar -C "$REPO_DIR" --exclude=./dist --exclude=./installers --exclude='*.pdf' -cf - . | tar -C "$MNT/opt/timecapsule-bridge" -xf -
# Pas de démarrage de services pendant les apt-get du chroot
printf '#!/bin/sh\nexit 101\n' > "$MNT/usr/sbin/policy-rc.d"; chmod 755 "$MNT/usr/sbin/policy-rc.d"
chroot "$MNT" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LANG=C.UTF-8 TC_WEB_PORT=80 \
    bash -c 'apt-get update -q && apt-get install -y -q git && \
             bash /opt/timecapsule-bridge/scripts/timecapsule-setup install-base --repo /opt/timecapsule-bridge --no-start'

echo "== Nettoyage"
chroot "$MNT" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin DEBIAN_FRONTEND=noninteractive bash -c '
    apt-get purge -y -q build-essential libfuse-dev libreadline-dev libgcrypt20-dev dpkg-dev >/dev/null
    apt-get autoremove -y -q --purge >/dev/null
    apt-get clean
    rm -rf /var/lib/apt/lists/* /var/cache/timecapsule /tmp/* /root/.cache'
rm -f "$MNT/usr/sbin/policy-rc.d"
# Laisse le dépôt (pour les mises à jour) mais pas son historique git
rm -rf "$MNT/opt/timecapsule-bridge/.git"
echo "$VERSION" > "$MNT/usr/local/share/timecapsule/VERSION"

echo "== Réglages du Pi"
echo "$HOSTNAME_IMG" > "$MNT/etc/hostname"
sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$HOSTNAME_IMG/" "$MNT/etc/hosts"
grep -q "127.0.1.1" "$MNT/etc/hosts" || printf '127.0.1.1\t%s\n' "$HOSTNAME_IMG" >> "$MNT/etc/hosts"
# Raspberry Pi Imager peut encore changer le nom, le Wi-Fi, SSH et le compte au premier démarrage.
cat > "$MNT/etc/motd" <<'EOF'

  Pont Time Capsule : ouvrez http://timecapsule.local/ depuis un Mac du même réseau.
  Commandes : sudo timecapsule-ctl status | report | logs -f

EOF
rm -f "$MNT/etc/resolv.conf"
[ -e "$W/resolv.conf.orig" ] || [ -L "$W/resolv.conf.orig" ] && cp -a "$W/resolv.conf.orig" "$MNT/etc/resolv.conf"
# Vérifications : tout ce qu'il faut est bien dans l'image
for f in /usr/local/bin/timecapsule-setup /usr/local/bin/timecapsule-web /usr/bin/afpfsd \
         /etc/systemd/system/timecapsule-web.service /etc/avahi/services/timecapsule-web.service; do
    [ -e "$MNT$f" ] || { echo "MANQUANT dans l'image : $f" >&2; exit 1; }
done
[ -L "$MNT/etc/systemd/system/multi-user.target.wants/timecapsule-web.service" ] || { echo "page web non activée" >&2; exit 1; }
grep -aq "DSI request timed out after" "$MNT"/usr/lib/libafpclient.so.0* || { echo "afpfs-ng sans correctifs" >&2; exit 1; }

echo "== Compression"
for m in dev/pts dev proc sys run boot/firmware; do umount "$MNT/$m"; done
umount "$MNT"
e2fsck -fy "${LOOP}p2" >/dev/null || true
losetup -d "$LOOP"; LOOP=""
mkdir -p "$OUT_DIR"
NAME="timecapsule-bridge-$VERSION-arm64.img"
mv "$IMG" "$W/$NAME"
xz -T0 -6 -c "$W/$NAME" > "$OUT_DIR/$NAME.xz"
(cd "$OUT_DIR" && sha256sum "$NAME.xz" > "$NAME.xz.sha256")
ls -lh "$OUT_DIR/$NAME.xz"
echo "IMAGE_READY $OUT_DIR/$NAME.xz"
