#!/usr/bin/env bash
# Runkeeper のエクスポートを変換して Grafana で見るまでを一括で行う。
#
#   ./run.sh convert <エクスポートを解凍したディレクトリ>
#   ./run.sh up
#   ./run.sh down
#   ./run.sh all <エクスポートを解凍したディレクトリ>
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA="$HERE/grafana/data"

# nix develop 経由で runghc を叩く。direnv が効いていれば直接でもよい。
hs() {
  if command -v runghc >/dev/null 2>&1 && ghc-pkg list 2>/dev/null | grep -q xml-conduit; then
    (cd "$HERE" && runghc "$@")
  else
    (cd "$HERE" && nix develop --command runghc "$@")
  fi
}

convert() {
  local source_dir="${1:-}"
  if [[ -z "$source_dir" || ! -d "$source_dir" ]]; then
    echo "エクスポートを解凍したディレクトリを渡してほしい。" >&2
    echo "  ./run.sh convert ~/Downloads/runkeeper-data-export/" >&2
    exit 1
  fi
  mkdir -p "$DATA"
  echo "== 集計を生成 =="
  hs Main.hs "$source_dir" --summary --format json -o "$DATA/summary.json"
  echo "== アクティビティごとのトラックポイントを生成 =="
  hs Main.hs "$source_dir" --format json --split-dir "$DATA/points"
  echo "生成先: $DATA"
}

case "${1:-}" in
  convert) shift; convert "${1:-}" ;;
  up|down|logs) "$HERE/grafana/run.sh" "$1" ;;
  all)
    shift
    convert "${1:-}"
    "$HERE/grafana/run.sh" up
    ;;
  test) hs Spec.hs ;;
  *)
    cat >&2 <<'USAGE'
usage:
  ./run.sh convert <DIR>   エクスポートを解凍したディレクトリを JSON に変換する
  ./run.sh up              Grafana を podman で起動する (http://localhost:3000)
  ./run.sh down            停止して片付ける
  ./run.sh logs            Grafana のログを見る
  ./run.sh all <DIR>       変換して起動するところまで一気に
  ./run.sh test            テストを実行する
USAGE
    exit 1
    ;;
esac
