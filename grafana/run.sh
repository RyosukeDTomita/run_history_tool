#!/usr/bin/env bash
# Grafana と静的配信を podman の pod で立てる。
#
# pod 内はネットワーク名前空間を共有するので、Grafana から
# http://localhost:8080 で JSON を引ける。公開するのは 3000 だけ。
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POD=runkeeper
GRAFANA_PORT="${GRAFANA_PORT:-3000}"

case "${1:-up}" in
  up)
    podman pod exists "$POD" && { echo "既に起動している。down してから up する。"; exit 1; }
    podman pod create --name "$POD" -p "${GRAFANA_PORT}:3000"

    podman run -d --pod "$POD" --name "${POD}-data" \
      -v "$HERE/data:/data:ro,Z" \
      -v "$HERE/nginx.conf:/etc/nginx/nginx.conf:ro,Z" \
      docker.io/library/nginx:alpine

    podman run -d --pod "$POD" --name "${POD}-grafana" \
      -e GF_INSTALL_PLUGINS=yesoreyeram-infinity-datasource \
      -e GF_AUTH_ANONYMOUS_ENABLED=true \
      -e GF_AUTH_ANONYMOUS_ORG_ROLE=Admin \
      -e GF_AUTH_DISABLE_LOGIN_FORM=true \
      -e GF_USERS_DEFAULT_THEME=dark \
      -v "$HERE/provisioning:/etc/grafana/provisioning:ro,Z" \
      -v "$HERE/dashboards:/var/lib/grafana/dashboards:ro,Z" \
      docker.io/grafana/grafana:latest

    echo "起動中... http://localhost:${GRAFANA_PORT}/d/runkeeper-runs"
    ;;
  down)
    podman pod rm -f "$POD"
    ;;
  logs)
    podman logs -f "${POD}-grafana"
    ;;
  *)
    echo "usage: $0 [up|down|logs]" >&2
    exit 1
    ;;
esac
