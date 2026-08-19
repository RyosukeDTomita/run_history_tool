# run_history_tool

[![License: MIT](https://img.shields.io/badge/License-MIT-0a0a0a?style=for-the-badge&labelColor=ffffff)](./LICENSE)
[![技術者倫理 遵守済み](https://img.shields.io/badge/%E6%8A%80%E8%A1%93%E8%80%85%E5%80%AB%E7%90%86-%E9%81%B5%E5%AE%88%E6%B8%88%E3%81%BF-0a0a0a?style=for-the-badge&labelColor=ffffff)](https://xn--zwqt06btym6jly7j.com)

[Runkeeper](https://runkeeper.com/ja/)のランニング履歴を[Grafana](https://grafana.com/ja/)で可視化するツール一式。

![sample](./assets/sample.png)

---

## ENVIRONMENT

- Haskell(GHC 9.12.2): convert gpx to json
- Nix-Flake
- Podman
- Ubuntu 24.04: Host OS

---

## HOW TO USE

以降のコマンドはリポジトリのルートで実行する。

### 0. 開発シェルに入る

`direnv`を使っているなら不要

```sh
nix develop
```

### 1. データを用意する

<https://runkeeper.com/exportData> から手動で一括エクスポートして解凍する。

![dl](./assets/dl.png)
下側のDownload your dataのほうが確実。

```shell
unzip runkeeper-data-export.zip -d export/
```

### 2. GPX を JSON に変換する

`grafana/data/` が Grafana から読ませるディレクトリなので、そこに出力する。

```sh
mkdir -p grafana/data

# 集計(1アクティビティ = 1行)。ダッシュボードの Activity 変数と一覧パネルが引く。
runghc Main.hs export/ --summary --format json -o grafana/data/summary.json

# トラックポイントをアクティビティごとのファイルに分割する。
runghc Main.hs export/ --format json --split-dir grafana/data/points
```

`Main.hs` の主なオプションは次のとおり。`--help` でも出る。

`activity_id` は GPX のファイル名(拡張子なし)。Runkeeper が落とす GPX は
`2025-11-26-155538.gpx` のように一意な名前になっているのでそのまま使える。

| オプション | 内容 |
| --- | --- |
| `--summary` | トラックポイントではなく1アクティビティ1行の集計を出す |
| `--format json\|ndjson` | 出力形式。複数アクティビティを1ファイルにまとめるなら ndjson (default: json) |
| `-o FILE` | 出力先。省略すると標準出力 |
| `--split-dir DIR` | アクティビティごとに DIR 配下へ分割出力する |
| `--smooth SEC` | 速度平滑化の窓幅(秒)。`0` で平滑化しない (default: 15) |
| `--max-speed MPS` | この速度(m/s)を超える点を GPS ノイズとみなし累積距離から除く。`0` で無効 (default: 10) |

### 3. Grafana を起動する

nginxで作成したデータを配信し、grafanaがそれを取得する。

```sh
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
```

### 4. ダッシュボードを開く

<http://localhost:3000/d/runkeeper-runs>

認証は無効にしてあるのでそのまま見られる。

### 5. 停止する

```sh
podman pod rm -f runkeeper
```

---

## INFO

GPX が持っているのは緯度・経度・標高・時刻の4つだけなので、距離・速度・ペースは
こちらで計算している。その際に効いている判断は以下のとおり。

- **未定義の数値は `0` ではなく `null`**。区間の先頭点では速度が定義できず、
  `0` を入れると Grafana のグラフが区間ごとにゼロまで落ちてしまう。
- **キーは値が `null` でも常に全部出す**。列の集合がファイルごとにブレると
  Grafana の列検出が不安定になる。
- **区間をまたいで距離・速度を計算しない**。一時停止をまたぐとワープ扱いになり
  異常な速度が出る。実データも1本が7区間に分かれ、最大2分13秒の中断が挟まっていた。
- **平滑化は区間ごとに独立**。またぐと一時停止の時間が分母に入り速度を過小評価する。
- **走り出しの測位ノイズを外れ値として除く**。実データでは冒頭の数点が 20m/s 超
  (時速 70km 超)で、累積距離を 128m ほど水増ししていた。
  生の値は `speed_mps` に残し、`cum_dist_m` からだけ除いている。

---

## For Developer

```sh
runghc Spec.hs # テスト
nix fmt # treefmt(ormolu + nixfmt + mdformat)
```
