#!/usr/bin/env bash
# Selbstüberwachung (alle 5 min): antwortet die Website zweimal hintereinander nicht,
# wird sie neu gestartet. Abstürze fängt systemd (Restart=always) ohnehin sofort ab —
# das hier deckt «hängt, läuft aber» ab.
STATE=/run/advis-watchdog.fails
LOG=/srv/advis/logs/watchdog.log
if curl -fs -o /dev/null --max-time 25 http://127.0.0.1:3000/api/health; then
  rm -f "$STATE"; exit 0
fi
n=$(( $(cat "$STATE" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STATE"
echo "$(date "+%F %T") Health fehlgeschlagen ($n)" >> "$LOG"
if [ "$n" -ge 2 ]; then
  systemctl restart advis-web && echo "$(date "+%F %T") advis-web neu gestartet" >> "$LOG"
  rm -f "$STATE"
fi
