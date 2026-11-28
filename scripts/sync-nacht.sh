#!/usr/bin/env bash
# Nächtlicher Datenabgleich auf dem Live-Server (03:45, nach der Sicherung um 03:15).
# IMAGEMEDIA-Werbenetz von imagemedia.ch (Upsert; bricht bei < 100 Standorten ohne Änderung ab).
set -uo pipefail
LOG=/srv/advis/logs/sync.log
cd /srv/advis/app/advis-next || exit 1
echo "── $(date "+%F %T") Abgleich" >> "$LOG"
sudo -u advis -H bash -c "set -a; . /srv/advis/.env; set +a; export NODE_OPTIONS=--max-old-space-size=768; npm run --silent seed:imagemedia" >> "$LOG" 2>&1
echo "· seed:imagemedia exit=$?" >> "$LOG"
