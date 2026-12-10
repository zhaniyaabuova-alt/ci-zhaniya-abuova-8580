#!/bin/bash
# Sends a request every 0.2 s for N seconds and counts the HTTP codes (evidence for rollouts and drills).
# Usage: scripts/probe.sh [seconds] [path]      000 = no answer / timeout
cd "$(dirname "$0")/.."
SEC=${1:-120}
P=${2:-/readyz}
URL=$(cd infra && terraform output -raw app_url)
END=$(($(date +%s) + SEC))
OUT=$(mktemp)
echo "probing $URL$P for $SEC s ..."
while [ "$(date +%s)" -lt "$END" ]; do
  curl -sk -o /dev/null -m 3 -w "%{http_code}\n" "$URL$P" >>"$OUT"
  sleep 0.2
done
echo "requests: $(wc -l <"$OUT")"
echo "by HTTP code:"
sort "$OUT" | uniq -c
rm -f "$OUT"
