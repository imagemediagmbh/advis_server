#!/usr/bin/env bash
# Nächtliche Datenbank-Sicherung → /srv/advis/backups/datenbank (14 Tage). Läuft per cron um 03:15.
set -uo pipefail
set -a; . /srv/advis/.env; set +a
ZIEL=/srv/advis/backups/datenbank/advis-$(date +%F).archive.gz
LOG=/srv/advis/logs/backup.log
if docker run --rm --network host --entrypoint mongodump mongodb/mongodb-atlas-local:latest \
     --uri "mongodb://$MONGO_ROOT_USER:$MONGO_ROOT_PASSWORD@127.0.0.1:27017/?authSource=admin&directConnection=true" \
     --db advis --archive --gzip > "$ZIEL.tmp" 2>>"$LOG"; then
  mv "$ZIEL.tmp" "$ZIEL"; chown advis:advis "$ZIEL"
  echo "$(date "+%F %T") ok $(du -h "$ZIEL" | cut -f1) $ZIEL" >> "$LOG"
  find /srv/advis/backups/datenbank -name "advis-*.archive.gz" -mtime +14 -delete
else
  rm -f "$ZIEL.tmp"; echo "$(date "+%F %T") FEHLGESCHLAGEN" >> "$LOG"; exit 1
fi
