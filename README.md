# run_history_tool

[![License: MIT](https://img.shields.io/badge/License-MIT-0a0a0a?style=for-the-badge&labelColor=ffffff)](./LICENSE)
[![技術者倫理 遵守済み](https://img.shields.io/badge/%E6%8A%80%E8%A1%93%E8%80%85%E5%80%AB%E7%90%86-%E9%81%B5%E5%AE%88%E6%B8%88%E3%81%BF-0a0a0a?style=for-the-badge&labelColor=ffffff)](https://技術者倫理.com)

[Runkeeper](https://runkeeper.com/ja/)のランニング履歴を[Grafana](https://grafana.com/ja/)で可視化するツール一式。

![sample](./assets/sample.png)

---

## ENVIRONMENT

- Haskell(GHC 9.12.2): convert gpx to json
- Nix-Flake
- Podman

## HOW TO USE

### 1. データを用意する

<https://runkeeper.com/exportData> から手動で一括エクスポートして解凍する。

![dl](./assets/dl.png)

```shell
unzip runkeeper-data-export.zip -d export/
```

### 2. 変換して起動する

```sh
./run.sh all export/
```

<http://localhost:3000/d/runkeeper-runs>を開く
認証は無効にしてあるのでそのまま見られる。

個別に実行する場合は次のとおり。

```sh
./run.sh convert export/   # GPX -> JSON
./run.sh up                # Grafana 起動
./run.sh down              # 停止して片付け
./run.sh logs              # Grafana のログ
./run.sh test              # テスト
```

### 3. 停止する

```sh
./run.sh down
```

中身は `podman pod rm -f runkeeper` で、pod(nginx + Grafana)をまとめて削除する。
状態は `podman pod ps` と `podman ps -a --pod` で確認できる。

変換済みの JSON は `grafana/data/` にそのまま残るので、次に見たいときは
`./run.sh up` だけでよい。データも消したい場合は `grafana/data/` を手で削除する。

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

## Grafana Dashboard

`grafana/dashboards/runkeeper.json` を provisioning で登録している。

| パネル | 内容 |
| --- | --- |
| Stat 6枚 | 選択したアクティビティの距離・実走時間・平均ペース・獲得標高・点数・区間数 |
| Geomap | ルート。色は平滑化した速度 |
| Time series | 標高(左軸)とペース(右軸) |
| 距離の推移 | 全アクティビティの1回あたり距離 |
| ペースの推移 | 全アクティビティの平均ペース |
| 一覧 | 全アクティビティのテーブル |

上部の `Activity` 変数で対象を切り替える。変数の一覧は `summary.json` から引いている。

全アクティビティのトラックポイントを1ファイルにすると約19MBになり毎クエリで読むには重いので、
`--split-dir` でアクティビティごとに分割し(1本あたり数十KB)、選択された1本だけを引く構成にしている。

---

## For Developer

```sh
nix develop        # GHC 9.12.2 + aeson / hspec / optparse-applicative / xml-conduit
./run.sh test      # runghc Spec.hs
nix fmt            # treefmt (ormolu + nixfmt + mdformat)
```

テストは純粋関数(GPX パース、距離・速度の計算、集計、JSON 出力、URL パース)を
`testdata/sample.gpx` の実データ込みで検証する。

---
