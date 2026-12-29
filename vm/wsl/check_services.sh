#!/bin/bash
# Asks each service on this VM whether it is up. Run it inside the VM, or from
# Windows: wsl -d homecloud-vm --exec bash /mnt/c/.../vm/wsl/check_services.sh
set -uo pipefail

checks=(
  "Emby|http://127.0.0.1:8096/System/Info/Public"
  "Ombi|http://127.0.0.1:5000/api/v1/Status"
  "Sonarr|http://127.0.0.1:8989/ping"
  "Radarr|http://127.0.0.1:7878/ping"
  "Readarr|http://127.0.0.1:8787/ping"
  "Calibre-Web|http://127.0.0.1:8083/login"
  "Bazarr|http://127.0.0.1:6767/"
  "Prowlarr|http://127.0.0.1:9696/ping"
  "qBittorrent|http://127.0.0.1:8080/"
  "Immich|http://127.0.0.1:2283/api/server/ping"
  "Actual|http://127.0.0.1:5006/health"
  "Paperless|http://127.0.0.1:8000/accounts/login/"
  "Gitea|http://127.0.0.1:3000/api/healthz"
  "Proxy|http://127.0.0.1:80/"
  "Metrics|http://127.0.0.1:9100/"
  "cAdvisor|http://127.0.0.1:8081/healthz"
)

failed=0
for check in "${checks[@]}"; do
  name="${check%%|*}"
  url="${check#*|}"
  code=000
  # Services take a while after a cold start
  for _ in $(seq 1 30); do
    code=$(curl --silent --output /dev/null --max-time 5 --write-out '%{http_code}' "$url") || true
    [[ "$code" =~ ^(2|3) ]] && break
    sleep 4
  done
  if [[ "$code" =~ ^(2|3) ]]; then
    printf '  ok    %-11s %s\n' "$name" "$code"
  else
    printf '  FAIL  %-11s %s  %s\n' "$name" "$code" "$url"
    failed=1
  fi
done

echo
docker ps --format 'table {{.Names}}\t{{.Status}}'
exit "$failed"
