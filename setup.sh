#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# ADVIS-Server einrichten (Ubuntu 24.04, z. B. Hetzner CPX22)
#
#   curl -fsSL https://raw.githubusercontent.com/imagemediagmbh/advis_server/main/setup.sh -o setup.sh
#   bash setup.sh
#
# Richtet ein:
#   · System-Updates, automatische Sicherheitsupdates, Zeitzone Europe/Zurich
#   · 4 GB Auslagerungsspeicher (Swap)
#   · Firewall (ufw): öffentlich nur SSH, HTTP, HTTPS — alles andere nur über Tailscale
#   · fail2ban gegen Passwort-Raten per SSH
#   · Tailscale (privates Netz) — fragt einmal nach dem Login im Browser
#   · Finder-Freigabe (Samba/SMB) für /srv/advis — NUR über Tailscale erreichbar
#   · Docker + MongoDB Atlas Local (inkl. Suche/Vektorsuche, wie lokal), nur auf localhost
#   · Node.js 24, Caddy (Webserver mit automatischem HTTPS), systemd-Dienst «advis-web»
#
# Mehrfach ausführbar: bereits Eingerichtetes wird übersprungen.
# Zugangsdaten: Das Datenbank-Passwort wird auf dem Server erzeugt und liegt nur in
# /srv/advis/.env (lesbar nur für root und advis). Es steht nirgends in diesem Repo.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

APP_USER="advis"
BASE="/srv/advis"
TS_HOSTNAME="advis-prod"
SHARE_NAME="advis"
MONGO_IMAGE="mongodb/mongodb-atlas-local:latest"
# Öffentlicher SSH-Schlüssel des ADVIS-Macs (öffentlich = unbedenklich), damit die
# weitere Einrichtung und Deploys per Schlüssel statt Passwort laufen.
MAC_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE45Vvkaxrgs5BMOk9DtWK1m4LXyR8dJQQaftCgY91Rd advis-mac"

schritt() { printf '\n\033[1;36m▸ %s\033[0m\n' "$*"; }
ok()      { printf '  \033[32m✓\033[0m %s\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "Bitte als root ausführen (oder: sudo bash setup.sh)"; exit 1; }
. /etc/os-release
[ "${ID:-}" = "ubuntu" ] || { echo "Dieses Skript ist für Ubuntu gedacht (gefunden: ${PRETTY_NAME:-?})"; exit 1; }
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

# ── 1 · System ───────────────────────────────────────────────────────────────
schritt "System aktualisieren"
apt-get update -q
apt-get -y -q -o Dpkg::Options::=--force-confold upgrade
apt-get install -y -q ca-certificates curl gnupg git jq htop ufw fail2ban unattended-upgrades samba
timedatectl set-timezone Europe/Zurich || true
dpkg-reconfigure -f noninteractive unattended-upgrades
ok "Updates installiert, automatische Sicherheitsupdates aktiv, Zeitzone Europe/Zurich"

schritt "Swap (4 GB)"
if ! swapon --show | grep -q '/swapfile'; then
  fallocate -l 4G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
echo 'vm.swappiness=10' > /etc/sysctl.d/99-advis.conf
sysctl -q -p /etc/sysctl.d/99-advis.conf
ok "Swap aktiv: $(swapon --show --noheadings | awk '{print $3}' | head -1)"

schritt "SSH-Schlüssel des Macs"
for H in /root; do
  mkdir -p "$H/.ssh"; chmod 700 "$H/.ssh"; touch "$H/.ssh/authorized_keys"
  grep -qF "$MAC_KEY" "$H/.ssh/authorized_keys" || echo "$MAC_KEY" >> "$H/.ssh/authorized_keys"
  chmod 600 "$H/.ssh/authorized_keys"
done
ok "Mac-Schlüssel für root hinterlegt"

schritt "Benutzer und Ordner"
id "$APP_USER" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$APP_USER"
mkdir -p /home/$APP_USER/.ssh && touch /home/$APP_USER/.ssh/authorized_keys
grep -qF "$MAC_KEY" /home/$APP_USER/.ssh/authorized_keys || echo "$MAC_KEY" >> /home/$APP_USER/.ssh/authorized_keys
chmod 700 /home/$APP_USER/.ssh && chmod 600 /home/$APP_USER/.ssh/authorized_keys
chown -R $APP_USER:$APP_USER /home/$APP_USER/.ssh
mkdir -p "$BASE"/{app,uploads/media,backups/datenbank,backups/uploads,logs,import,export,scripts,config,mongo/db,mongo/configdb,mongo/mongot}
chown -R $APP_USER:$APP_USER "$BASE"/{app,uploads,backups,logs,import,export,scripts,config}
chown $APP_USER:$APP_USER "$BASE"
# atlas-local läuft im Container als UID 1000
chown -R 1000:1000 "$BASE/mongo"
ok "Benutzer «$APP_USER», Ordner $BASE/{app,uploads,backups,logs,import,export,scripts,config}"

# ── 2 · Firewall ─────────────────────────────────────────────────────────────
schritt "Firewall (ufw)"
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
ufw allow 22/tcp comment 'SSH' >/dev/null
ufw allow 80/tcp comment 'HTTP' >/dev/null
ufw allow 443/tcp comment 'HTTPS' >/dev/null
ufw allow 443/udp comment 'HTTP/3' >/dev/null
ufw allow 41641/udp comment 'Tailscale direkt' >/dev/null
ufw allow in on tailscale0 comment 'alles aus dem Tailscale-Netz' >/dev/null
ufw --force enable >/dev/null
ok "öffentlich offen: 22, 80, 443 — Finder/SMB und Datenbank nur über Tailscale"

cat > /etc/fail2ban/jail.d/advis.local <<'EOF'
[sshd]
enabled = true
maxretry = 5
findtime = 10m
bantime = 1h
EOF
systemctl enable --now fail2ban >/dev/null 2>&1
systemctl restart fail2ban
ok "fail2ban schützt SSH"

# ── 3 · Docker + MongoDB ─────────────────────────────────────────────────────
schritt "Docker"
if ! command -v docker >/dev/null; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -q
  apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-compose-plugin
fi
mkdir -p /etc/docker
[ -f /etc/docker/daemon.json ] || echo '{ "log-driver": "json-file", "log-opts": { "max-size": "20m", "max-file": "3" } }' > /etc/docker/daemon.json
systemctl enable --now docker >/dev/null 2>&1
usermod -aG docker "$APP_USER"
ok "Docker $(docker --version | awk '{print $3}' | tr -d ,)"

schritt "Zugangsdaten (nur auf diesem Server)"
ENV_FILE="$BASE/.env"
if [ ! -f "$ENV_FILE" ]; then
  MONGO_PW="$(openssl rand -hex 24)"
  cat > "$ENV_FILE" <<EOF
# ADVIS Produktion — nur auf dem Server, nie committen
MONGO_ROOT_USER=advis
MONGO_ROOT_PASSWORD=$MONGO_PW
DATABASE_URL="mongodb://advis:$MONGO_PW@127.0.0.1:27017/advis?authSource=admin&directConnection=true"
PAYLOAD_SECRET=$(openssl rand -hex 32)
NODE_ENV=production
PORT=3000
# Noch eintragen: NEXT_PUBLIC_SITE_URL, RESEND_API_KEY, STRIPE_* …
EOF
fi
chown root:$APP_USER "$ENV_FILE"; chmod 640 "$ENV_FILE"
set -a; . "$ENV_FILE"; set +a
ok "$ENV_FILE (Datenbank-Passwort und PAYLOAD_SECRET neu erzeugt)"

schritt "MongoDB Atlas Local (mit Suche)"
if ! docker ps -a --format '{{.Names}}' | grep -qx advis-mongo; then
  docker pull -q "$MONGO_IMAGE" >/dev/null
  # --memory: begrenzt mongod + Suchdienst (mongot) zusammen; mongod richtet seinen Cache danach aus.
  docker run -d --name advis-mongo --restart unless-stopped \
    --memory 2560m --memory-swap 3584m \
    -p 127.0.0.1:27017:27017 \
    -e DO_NOT_TRACK=1 \
    -e MONGODB_INITDB_ROOT_USERNAME="$MONGO_ROOT_USER" \
    -e MONGODB_INITDB_ROOT_PASSWORD="$MONGO_ROOT_PASSWORD" \
    -v "$BASE/mongo/db:/data/db" \
    -v "$BASE/mongo/configdb:/data/configdb" \
    -v "$BASE/mongo/mongot:/data/mongot" \
    "$MONGO_IMAGE" >/dev/null
fi
printf '  warte auf die Datenbank '
for i in $(seq 1 60); do
  [ "$(docker inspect -f '{{.State.Health.Status}}' advis-mongo 2>/dev/null)" = "healthy" ] && break
  printf '.'; sleep 3
done; echo
if [ "$(docker inspect -f '{{.State.Health.Status}}' advis-mongo 2>/dev/null)" != "healthy" ]; then
  echo "  ✗ Datenbank nicht bereit — letzte Meldungen:"; docker logs --tail 30 advis-mongo; exit 1
fi
ok "advis-mongo: healthy — nur auf 127.0.0.1:27017"

# ── 4 · Node.js, Caddy, Web-Dienst ───────────────────────────────────────────
schritt "Node.js 24"
if ! command -v node >/dev/null || [ "$(node -v | cut -d. -f1)" != "v24" ]; then
  curl -fsSL https://deb.nodesource.com/setup_24.x | bash - >/dev/null
  apt-get install -y -q nodejs
fi
ok "Node $(node -v), npm $(npm -v)"

schritt "Caddy (Webserver, HTTPS automatisch)"
if ! command -v caddy >/dev/null; then
  apt-get install -y -q debian-keyring debian-archive-keyring apt-transport-https
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  chmod o+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q
  apt-get install -y -q caddy
fi
if ! grep -q 'ADVIS' /etc/caddy/Caddyfile 2>/dev/null; then
  cat > /etc/caddy/Caddyfile <<'EOF'
# ADVIS — sobald die Domain feststeht, «:80» durch die Domain ersetzen
# (z. B. «advis.media, www.advis.media»); Caddy holt das HTTPS-Zertifikat selbst.
:80 {
	encode zstd gzip
	reverse_proxy 127.0.0.1:3000
}
EOF
  systemctl reload caddy || systemctl restart caddy
fi
ok "Caddy läuft (Port 80 → ADVIS auf 3000)"

schritt "Dienst advis-web (startet, sobald die App unter $BASE/app liegt)"
cat > /etc/systemd/system/advis-web.service <<EOF
[Unit]
Description=ADVIS Web (Next.js)
After=network-online.target docker.service
Wants=network-online.target
ConditionPathExists=$BASE/app/advis-next/.next/BUILD_ID

[Service]
User=$APP_USER
WorkingDirectory=$BASE/app/advis-next
EnvironmentFile=$BASE/.env
Environment=NODE_OPTIONS=--max-old-space-size=768
ExecStart=/usr/bin/node node_modules/next/dist/bin/next start -p 3000 -H 127.0.0.1
Restart=always
RestartSec=5
StandardOutput=append:$BASE/logs/web.log
StandardError=append:$BASE/logs/web.log

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable advis-web >/dev/null 2>&1
ok "advis-web eingerichtet"

# ── 5 · Tailscale + Finder (interaktiv) ──────────────────────────────────────
schritt "Tailscale"
command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
systemctl enable --now tailscaled >/dev/null 2>&1
if ! tailscale status >/dev/null 2>&1; then
  echo "  → Gleich erscheint ein Link. Im Browser öffnen und mit deinem Tailscale-Konto bestätigen."
  tailscale up --hostname="$TS_HOSTNAME"
fi
TS_IP="$(tailscale ip -4 | head -1)"
ok "Tailscale verbunden: $TS_IP ($TS_HOSTNAME)"

schritt "Finder-Freigabe (SMB, nur über Tailscale)"
[ -f /etc/samba/smb.conf.original ] || cp /etc/samba/smb.conf /etc/samba/smb.conf.original
cat > /etc/samba/smb.conf <<EOF
[global]
   server string = ADVIS
   workgroup = WORKGROUP
   server role = standalone server
   # Nur Tailscale-Adressen und der Server selbst (zusätzlich zur Firewall)
   hosts allow = 100.64.0.0/10 fd7a:115c:a1e0::/48 127.0.0.1 ::1
   hosts deny = 0.0.0.0/0 ::/0
   server min protocol = SMB3
   smb encrypt = desired
   map to guest = never
   restrict anonymous = 2
   disable netbios = yes
   smb ports = 445
   load printers = no
   printing = bsd
   printcap name = /dev/null
   disable spoolss = yes
   # macOS-Finder: Metadaten, Umlaute, Tags
   vfs objects = catia fruit streams_xattr
   fruit:metadata = stream
   fruit:model = MacSamba
   fruit:posix_rename = yes
   fruit:veto_appledouble = no
   fruit:nfs_aces = no
   fruit:wipe_intentionally_left_blank_rfork = yes
   fruit:delete_empty_adfiles = yes

[$SHARE_NAME]
   path = $BASE
   valid users = $APP_USER
   read only = no
   force user = $APP_USER
   create mask = 0664
   directory mask = 0775
   # Datenbank-Dateien und Zugangsdaten nie über den Finder
   veto files = /.env/mongo/
   hide dot files = yes
EOF
testparm -s >/dev/null 2>&1 || { echo "Samba-Konfiguration fehlerhaft:"; testparm -s; exit 1; }
if ! pdbedit -L 2>/dev/null | grep -q "^$APP_USER:"; then
  echo "  → Lege jetzt das Passwort für den Finder-Zugang fest (Benutzer «$APP_USER»):"
  smbpasswd -a "$APP_USER"
fi
systemctl enable --now smbd >/dev/null 2>&1
systemctl restart smbd
systemctl disable --now nmbd >/dev/null 2>&1 || true
ok "Freigabe «$SHARE_NAME» → $BASE"

# ── Fertig ───────────────────────────────────────────────────────────────────
cat <<EOF

$(printf '\033[1;32m')✓ ADVIS-Server eingerichtet$(printf '\033[0m')

  Finder (Mac mit Tailscale verbunden):
    Finder → Gehe zu → Mit Server verbinden (⌘K)
    smb://$TS_IP/$SHARE_NAME        (oder smb://$TS_HOSTNAME/$SHARE_NAME)
    Benutzer: $APP_USER  ·  Passwort: das eben festgelegte

  SSH über Tailscale:  ssh root@$TS_IP

  Ordner:  $BASE/app (Code) · uploads · backups · logs
  Datenbank: advis-mongo (nur localhost) · Zugangsdaten in $BASE/.env
  Web: Caddy auf Port 80 → advis-web (startet nach dem ersten Deploy)

EOF
