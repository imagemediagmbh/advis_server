# advis_server

Einrichtung des ADVIS-Produktionsservers (Ubuntu 24.04) mit einem Befehl.
Enthält keine Zugangsdaten. Passwörter werden auf dem Server erzeugt bzw. beim Ausführen abgefragt.

## Ausführen (als root auf dem Server)

```bash
curl -fsSL https://raw.githubusercontent.com/imagemediagmbh/advis_server/main/setup.sh -o setup.sh
bash setup.sh
```

Unterwegs fragt das Skript zweimal nach:

1. **Tailscale:** Es zeigt einen Link. Den öffnest du im Browser und bestätigst den Server in deinem Tailscale-Konto.
2. **Finder-Passwort:** Du legst das Passwort für den Benutzer `advis` fest.

## Danach

- **Finder:** ⌘K → `smb://<Tailscale-IP>/advis` (oder `smb://advis-prod/advis`)
- **SSH:** `ssh root@<Tailscale-IP>`

Öffentlich erreichbar sind nur die Ports 22, 80 und 443. Die Finder-Freigabe und die Datenbank sind nur über Tailscale erreichbar.

## Was eingerichtet wird

- Updates, automatische Sicherheitsupdates, Swap (4 GB)
- Firewall (ufw) und fail2ban
- Tailscale und Samba (SMB3, nur für Tailscale-Adressen)
- Docker und MongoDB Atlas Local mit Volltext- und Vektorsuche, nur auf localhost, Zugangsdaten in `/srv/advis/.env`
- Node.js 24, Caddy (HTTPS automatisch, sobald eine Domain eingetragen ist)
- systemd-Dienst `advis-web` für die Next.js-App

Das Skript lässt sich mehrfach ausführen. Was schon eingerichtet ist, überspringt es.
