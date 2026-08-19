#!/bin/bash

# 集計(1アクティビティ = 1行)。ダッシュボードの Activity 変数と一覧パネルが引く。
runghc Main.hs export/ --summary --format json -o grafana/data/summary.json
# トラックポイントをアクティビティごとのファイルに分割する。
runghc Main.hs export/ --format json --split-dir grafana/data/points


podman pod create --name runkeeper -p 3000:3000
# grafana/data/ を :8080 で配る nginx
podman run -d --pod runkeeper --name runkeeper-data \
  -v "$PWD/grafana/data:/data:ro,Z" \
  -v "$PWD/grafana/nginx.conf:/etc/nginx/nginx.conf:ro,Z" \
  docker.io/library/nginx:alpine
# データソースとダッシュボードは provisioning で登録済み
podman run -d --pod runkeeper --name runkeeper-grafana \
  -e GF_INSTALL_PLUGINS=yesoreyeram-infinity-datasource \
  -e GF_AUTH_ANONYMOUS_ENABLED=true \
  -e GF_AUTH_ANONYMOUS_ORG_ROLE=Admin \
  -e GF_AUTH_DISABLE_LOGIN_FORM=true \
  -e GF_USERS_DEFAULT_THEME=dark \
  -v "$PWD/grafana/provisioning:/etc/grafana/provisioning:ro,Z" \
  -v "$PWD/grafana/dashboards:/var/lib/grafana/dashboards:ro,Z" \
  docker.io/grafana/grafana:latest

