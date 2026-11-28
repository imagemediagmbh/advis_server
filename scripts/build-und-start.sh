#!/usr/bin/env bash
# Website bauen und (neu) starten. Aufruf als root: /srv/advis/scripts/build-und-start.sh
set -euo pipefail
APP=/srv/advis/app/advis-next
LOG=/srv/advis/logs/build.log
cd "$APP"
# Upload-Verknüpfung fürs Bauen entfernen (Turbopack/Tailwind lehnt Pfade ausserhalb des Projekts ab)
[ -L media ] && rm media
echo "── $(date "+%F %T") Build-Start" >> "$LOG"
if sudo -u advis -H bash -c "set -a; . /srv/advis/.env; set +a; export NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 NODE_OPTIONS=--max-old-space-size=1536; npx next build" >> "$LOG" 2>&1; then
  RC=0; echo "── $(date "+%F %T") Build ok" >> "$LOG"
else
  RC=$?; echo "── $(date "+%F %T") Build FEHLGESCHLAGEN ($RC)" >> "$LOG"
fi
ln -sfn /srv/advis/uploads/media media && chown -h advis:advis media
[ "$RC" -eq 0 ] || exit "$RC"
systemctl restart advis-web
# Warten, bis die Website antwortet, dann Kartenübersicht und Firmenliste vorwärmen
for i in $(seq 1 60); do curl -fs -o /dev/null http://127.0.0.1:3000/api/health && break; sleep 2; done
curl -s -o /dev/null "http://127.0.0.1:3000/api/placements/clusters?zoom=2&bbox=-80%2C-180%2C85%2C180" || true
curl -s -o /dev/null http://127.0.0.1:3000/api/placements/facets || true
curl -s -o /dev/null http://127.0.0.1:3000/firmen || true
systemctl is-active advis-web
