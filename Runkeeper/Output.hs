{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wunused-imports #-}

-- | Grafana が直接読める形に書き出す。
--
-- Grafana はどのパネルでも最終的に「1行=1観測、time 列 + 数値列のフラットなテーブル」に
-- 落として扱う。GPX の trk > trkseg > trkpt というネストはそこから最も遠いので、
-- ここで完全に平坦化する。
--
-- 未定義の数値は 0 ではなく null で出す。区間の先頭点で速度は定義できず、
-- 0 を入れると Grafana のグラフが区間ごとにゼロまで落ちてしまう。
-- キーは値が null でも必ず全て出す(列の集合がファイルごとにブレると Grafana の
-- 列検出が不安定になるため)。
module Runkeeper.Output
  ( Format (..),
    parseFormat,
    encodeSamples,
    encodeSummaries,
    sampleToJson,
    summaryToJson,
  )
where

import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as LBS
import Data.ByteString.Lazy.Char8 qualified as LBS8
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.Time.Format.ISO8601 (iso8601Show)
import Runkeeper.Model
  ( ActivityId (..),
    ActivitySummary (..),
    Sample (..),
  )

-- | 出力形式。
data Format
  = -- | JSON 配列。1ファイル1アクティビティ向け。
    FormatJson
  | -- | 1行1オブジェクト。複数アクティビティを1ファイルに追記していくならこちら。
    FormatNdjson
  deriving (Eq, Show)

parseFormat :: String -> Either String Format
parseFormat "json" = Right FormatJson
parseFormat "ndjson" = Right FormatNdjson
parseFormat other = Left $ "未知の形式: " <> other <> " (json か ndjson)"

encodeSamples :: Format -> [Sample] -> LBS.ByteString
encodeSamples format = encodeValues format . map sampleToJson

encodeSummaries :: Format -> [ActivitySummary] -> LBS.ByteString
encodeSummaries format = encodeValues format . map summaryToJson

-- | JSON 配列は1行1要素で組み立てる。
--
-- aeson の encode をそのまま使うと数千点が1行になって grep も diff も効かないため、
-- 要素ごとに改行を入れる。
encodeValues :: Format -> [Value] -> LBS.ByteString
encodeValues FormatNdjson values =
  LBS8.unlines $ map Aeson.encode values
encodeValues FormatJson values =
  case values of
    [] -> "[]\n"
    _ ->
      LBS8.concat $
        ["[\n"]
          <> [LBS8.intercalate ",\n" (map (\v -> "  " <> Aeson.encode v) values)]
          <> ["\n]\n"]

sampleToJson :: Sample -> Value
sampleToJson s =
  object
    [ "activity_id" .= fmap unActivityId (smActivityId s),
      "seg" .= smSeg s,
      "time" .= isoText (smTime s),
      "time_ms" .= epochMillis (smTime s),
      "elapsed_s" .= roundTo 3 (smElapsedS s),
      "lat" .= smLat s,
      "lon" .= smLon s,
      "ele_m" .= fmap (roundTo 2) (smEleM s),
      "dist_m" .= fmap (roundTo 3) (smDistM s),
      "cum_dist_m" .= roundTo 3 (smCumDistM s),
      "speed_mps" .= fmap (roundTo 4) (smSpeedMps s),
      "speed_mps_smooth" .= fmap (roundTo 4) (smSpeedMpsSmooth s),
      "pace_s_per_km" .= fmap (roundTo 2) (smPaceSPerKm s),
      "pace_s_per_km_smooth" .= fmap (roundTo 2) (smPaceSPerKmSmooth s),
      "outlier" .= smOutlier s
    ]

summaryToJson :: ActivitySummary -> Value
summaryToJson a =
  object
    [ "activity_id" .= fmap unActivityId (asActivityId a),
      "name" .= asName a,
      "time" .= isoText (asStart a),
      "time_ms" .= epochMillis (asStart a),
      "end_time" .= isoText (asEnd a),
      "points" .= asPoints a,
      "segments" .= asSegments a,
      "distance_m" .= roundTo 1 (asDistanceM a),
      "distance_km" .= roundTo 3 (asDistanceM a / 1000),
      "duration_s" .= roundTo 1 (asDurationS a),
      "moving_time_s" .= roundTo 1 (asMovingTimeS a),
      "avg_pace_s_per_km" .= fmap (roundTo 2) (asAvgPaceSPerKm a),
      "elev_gain_m" .= roundTo 1 (asElevGainM a),
      "elev_loss_m" .= roundTo 1 (asElevLossM a),
      "ele_min_m" .= fmap (roundTo 2) (asEleMinM a),
      "ele_max_m" .= fmap (roundTo 2) (asEleMaxM a)
    ]

-- | 2025-11-26T06:55:38Z 形式。Grafana の time 列としてそのまま解釈できる。
isoText :: UTCTime -> Text
isoText t = Text.pack $ iso8601Show t

-- | epoch ミリ秒。Infinity datasource の time 解析設定が環境で揺れるための保険。
epochMillis :: UTCTime -> Integer
epochMillis t = floor $ utcTimeToPOSIXSeconds t * 1000

-- | 小数桁を丸める。出力ファイルを無用に太らせないため。
roundTo :: Int -> Double -> Double
roundTo digits x = fromIntegral (round (x * factor) :: Integer) / factor
  where
    factor = 10 ^^ digits
