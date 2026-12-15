#!/bin/bash
# =============================================================================
#  Time Capsule + Raspberry Pi : pont AFP -> SMB pour Time Machine
#  Installateur automatique / Automatic installer
#
#  Usage (sur le Raspberry Pi / on the Raspberry Pi) :
#       sudo bash install.sh
#
#  SÉCURITÉ : cet installateur ne lit, ne stocke et n'affiche AUCUN mot de passe.
#   - mot de passe de la capsule : demandé par `timecapsule-ctl set-password`,
#     chiffré par systemd-creds (jamais en clair sur disque, jamais dans `ps`)
#   - mot de passe Samba : demandé directement par `smbpasswd`
# =============================================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOUNT_POINT="/mnt/timecapsule"
CONF_DIR="/etc/timecapsule"
LIB_DIR="/usr/local/lib/timecapsule"

bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
info()  { printf '\033[34m==>\033[0m %s\n' "$*"; }
ok()    { printf '\033[32m OK\033[0m %s\n' "$*"; }
warn()  { printf '\033[33m !!\033[0m %s\n' "$*"; }
die()   { printf '\033[31mERREUR / ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# Remplace @CLE@ par une valeur (sans interpréter &, \ ou /)
render() {
    local text="$1" out key val; shift
    while [ $# -gt 0 ]; do
        key="@$1@"; val="$2"; out=""
        while [[ "$text" == *"$key"* ]]; do
            out="$out${text%%"$key"*}$val"
            text="${text#*"$key"}"
        done
        text="$out$text"
        shift 2
    done
    printf '%s\n' "$text"
}

ask() { # ask "Question" "défaut" -> $REPLY
    local prompt="$1" default="${2:-}" answer
    if [ -n "$default" ]; then
        read -r -p "$prompt [$default] : " answer
        REPLY="${answer:-$default}"
    else
        read -r -p "$prompt : " answer
        REPLY="$answer"
    fi
}

ask_yn() { # ask_yn "Question" o|n -> 0 si oui
    local def="$2" answer
    read -r -p "$1 [$( [ "$def" = o ] && echo 'O/n' || echo 'o/N' )] : " answer
    answer="${answer:-$def}"
    [[ "$answer" =~ ^[oOyY]$ ]]
}

# ---------------------------------------------------------------- vérifications
[ "$(id -u)" -eq 0 ] || exec sudo -E bash "$0" "$@"
[ -t 0 ] || die "Lancez ce script dans un terminal interactif (les mots de passe sont saisis à la main)."

for f in scripts/timecapsule-lib.sh scripts/timecapsule-mount.sh scripts/timecapsule-keepalive.sh \
         scripts/timecapsule-watchdog.sh scripts/timecapsule-ctl scripts/timecapsule-dsi-probe scripts/timecapsule-disktest \
         scripts/timecapsule-setup web/timecapsule-web web/index.html tools/build-afpfs-ng.sh \
         configs/afpfs-ng-04-fix-dsi-recv-overflow.patch configs/afpfs-ng-05-dsi-timeout.patch \
         configs/timecapsule-web.service configs/avahi-timecapsule-web.service \
         configs/timecapsule.conf.template configs/smb-global.conf.template \
         configs/smb-share.conf.template configs/avahi-timecapsule.service \
         configs/timecapsule-mount.service configs/timecapsule-keepalive.service configs/timecapsule-keepalive.timer \
         configs/timecapsule-watchdog.service configs/timecapsule-watchdog.timer configs/smbd-override.conf \
         configs/journald-persistent.conf configs/timecapsule.logrotate configs/timecapsule-tmpfiles.conf \
         configs/99-timecapsule-keepalive.conf; do
    [ -f "$REPO_DIR/$f" ] || die "Fichier manquant / missing file: $f (dézippez tout le dossier / unzip the whole folder)"
done

command -v apt-get >/dev/null || die "Ce script est prévu pour Raspberry Pi OS / Debian."
command -v systemctl >/dev/null || die "systemd requis."
case "$(uname -m)" in
    aarch64|arm64|x86_64) ;;
    *) warn "Architecture $(uname -m) non testée / untested architecture." ;;
esac

bold "
 Time Capsule -> Raspberry Pi -> Time Machine (SMB)
 ---------------------------------------------------
 Ce script installe et configure le pont AFP -> SMB, avec surveillance et journaux.
 This script installs the AFP -> SMB bridge, with monitoring and detailed logs.
"

# ---------------------------------------------------------------- questions
DEFAULT_USER="${TC_SMB_USER:-${SUDO_USER:-}}"
[ "$DEFAULT_USER" = "root" ] && DEFAULT_USER=""

while true; do
    ask "IP de la Time Capsule / Time Capsule IP (ex: 192.168.1.15)" "${TC_CAPSULE_IP:-}"
    CAPSULE_IP="$REPLY"
    [[ "$CAPSULE_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && break
    warn "Adresse IP invalide / invalid IP address"
done

while true; do
    ask "Nom du volume de la capsule, SANS espaces / Volume name, NO spaces (ex: AirPortTimeCapsule)" "${TC_VOLUME_NAME:-}"
    VOLUME_NAME="$REPLY"
    [[ "$VOLUME_NAME" =~ ^[A-Za-z0-9._-]+$ ]] && break
    warn "Pas d'espaces ni de caractères spéciaux : renommez le disque dans Utilitaire AirPort / no spaces or special characters: rename the disk in AirPort Utility"
done

while true; do
    ask "Nom d'utilisateur Samba (compte Linux existant du Pi) / Samba username (existing Pi user)" "$DEFAULT_USER"
    SMB_USER="$REPLY"
    [ -n "$SMB_USER" ] && id "$SMB_USER" >/dev/null 2>&1 && break
    warn "L'utilisateur '$SMB_USER' n'existe pas sur ce Pi / user does not exist on this Pi"
done

ask "Nom d'utilisateur AFP de la capsule (souvent vide ; sinon celui du Trousseau d'accès, ex: AirportTimeCapsule) / AFP username (often empty)" "${TC_CAPSULE_USER:-}"
CAPSULE_USER="$REPLY"

ask "Taille max de la sauvegarde Time Machine (ex: 1500G, '-' = illimitée) / Max backup size ('-' = unlimited)" "${TC_MAX_SIZE:--}"
MAX_SIZE="$REPLY"; [ "$MAX_SIZE" = "-" ] && MAX_SIZE=""

echo
bold "Mot de passe de la capsule / Capsule password"
cat <<'E'
  Il ne sera JAMAIS écrit en clair. Deux modes :
   1) chiffré sur le Pi par systemd (remontage automatique après un redémarrage ou une coupure)  [recommandé]
   2) en mémoire seulement : perdu au redémarrage, à ressaisir avec `sudo timecapsule-ctl mount`
  It is never stored in clear text. Mode 1: encrypted by systemd (auto-remount). Mode 2: RAM only.
E
if ask_yn "Chiffrer et mémoriser pour le remontage automatique ? / Store encrypted for auto-remount?" o; then
    SECRET_MODE=persistent
else
    SECRET_MODE=ephemeral
fi

NETBIOS_NAME="$(hostname -s | cut -c1-15)"

# ---------------------------------------------------------------- installation (paquets, scripts, services, afpfs-ng, page web)
# Tout le travail est fait par scripts/timecapsule-setup, le même moteur que la page web et l'image Pi.
info "Installation des paquets, des scripts et d'afpfs-ng (la compilation peut prendre quelques minutes)..."
if ! bash "$REPO_DIR/scripts/timecapsule-setup" install-base --repo "$REPO_DIR" --no-start | sed 's/^/   /'; then
    die "Installation interrompue (voir le message ci-dessus)"
fi
ok "Base installée"

# ---------------------------------------------------------------- nettoyage de l'ancienne installation (cron + mot de passe en clair)
LEGACY=no
if crontab -l 2>/dev/null | grep -q timecapsule || [ -e /etc/cron.d/timecapsule ] || [ -e /usr/local/bin/timecapsule-watchdog.sh.bak ]; then
    LEGACY=yes
    info "Ancienne installation détectée : suppression des tâches cron et des fichiers contenant un mot de passe en clair..."
    crontab -l 2>/dev/null | grep -v timecapsule | crontab - || true
    rm -f /etc/cron.d/timecapsule
    for old in /usr/local/bin/timecapsule-watchdog.sh.bak /usr/local/bin/timecapsule-*.bak; do
        [ -e "$old" ] && shred -u "$old" 2>/dev/null || rm -f "$old"
    done
    # 1. libère tous les accès bloqués sur le montage mort, 2. tue afpfsd, 3. seulement ensuite arrête les services
    #    (sinon l'ancien ExecStop attend 90 s sur un montage gelé)
    pid="$(pgrep -x afpfsd | head -n1 || true)"
    IN_CRON=no
    [ -n "$pid" ] && grep -q cron.service "/proc/$pid/cgroup" 2>/dev/null && IN_CRON=yes
    # IMPORTANT : tuer d'abord les anciens scripts cron encore bloqués. Si on libérait le montage avant,
    # ils se réveilleraient et relanceraient chacun un remontage (mot de passe en clair dans `ps`,
    # sortie illimitée dans /tmp qui est en RAM).
    pkill -9 -f 'timecapsule-(watchdog|keepalive)\.sh' 2>/dev/null || true
    pkill -9 -x afp_client 2>/dev/null || true
    for c in /sys/fs/fuse/connections/*/abort; do
        [ -w "$c" ] && echo 1 > "$c" 2>/dev/null || true
    done
    pkill -9 -x afpfsd 2>/dev/null || true
    systemctl stop smbd timecapsule-mount.service 2>/dev/null || true
    if [ "$IN_CRON" = yes ]; then
        systemctl restart cron
        ok "afpfsd retiré de cron.service (les processus bloqués sont libérés)"
    fi
    TC_LIB="$LIB_DIR/timecapsule-lib.sh" /usr/local/bin/timecapsule-mount.sh clean || true
fi

# ---------------------------------------------------------------- réglage pour cette capsule
# Les mots de passe sont saisis directement dans timecapsule-ctl set-password et smbpasswd : ce script ne les voit pas.
CONFIGURE_ARGS=(--ip "$CAPSULE_IP" --volume "$VOLUME_NAME" --smb-user "$SMB_USER")
[ -n "$CAPSULE_USER" ] && CONFIGURE_ARGS+=(--capsule-user "$CAPSULE_USER")
[ -n "$MAX_SIZE" ] && CONFIGURE_ARGS+=(--max-size "$MAX_SIZE")
[ "$SECRET_MODE" = ephemeral ] && CONFIGURE_ARGS+=(--ephemeral)
if ! /usr/local/bin/timecapsule-setup configure "${CONFIGURE_ARGS[@]}"; then
    warn "Le montage a échoué. Vérifiez l'IP, le nom du volume et le mot de passe (sudo timecapsule-ctl set-password), puis :"
    warn "  sudo timecapsule-ctl mount     (journal : sudo timecapsule-ctl logs)"
fi
systemctl restart systemd-journald avahi-daemon timecapsule-web.service 2>/dev/null || true
. /etc/timecapsule/web.conf 2>/dev/null || TC_WEB_PORT=80
WEB_URL="http://$NETBIOS_NAME.local$([ "$TC_WEB_PORT" = 80 ] || echo ":$TC_WEB_PORT")/"

# Vérification allow_other (accès sans root)
if timeout 15 mountpoint -q "$MOUNT_POINT" && ! sudo -u "$SMB_USER" timeout 15 ls "$MOUNT_POINT" >/dev/null 2>&1; then
    warn "Le montage n'est pas lisible sans root : le patch allow_other n'est pas actif (voir README, Dépannage)."
fi

echo
/usr/local/bin/timecapsule-ctl audit || true

bold "
 Terminé / Done !

 Sur le Mac : Réglages Système > Général > Time Machine > +
 puis choisissez « TimeMachine » sur « $NETBIOS_NAME.local »
 Identifiants : $SMB_USER + le mot de passe Samba que vous venez de définir.
 On the Mac: System Settings > General > Time Machine > + > pick \"TimeMachine\" on \"$NETBIOS_NAME.local\".

 Tableau de bord / Dashboard : $WEB_URL

 Protections actives / Active protections :
   1. TCP keepalive noyau (sysctl)
   2. Sonde en lecture seule chaque minute (timecapsule-keepalive.timer), sans réveiller le disque
   3. Watchdog chaque minute (timecapsule-watchdog.timer), avec dossier d'incident

 Commandes utiles / Useful commands :
   sudo timecapsule-ctl status      état actuel et depuis combien de temps
   sudo timecapsule-ctl report      historique des pannes : durées connecté, causes, avant/après
   sudo timecapsule-ctl logs -f     journal en direct
   sudo timecapsule-ctl mount       remonter à la main (demande le mot de passe au terminal)
   sudo timecapsule-ctl audit       vérifications de sécurité

 Une première sauvegarde complète peut durer plusieurs jours (les suivantes prennent quelques minutes).
"
