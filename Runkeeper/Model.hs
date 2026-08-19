{-# OPTIONS_GHC -Wunused-imports #-}

-- | CLI 全体で共有するデータ型。
--
-- GPX が実際に持っている情報 (Track/TrackPoint) と、Grafana に渡すために
-- 平坦化・計算済みの情報 (Sample/ActivitySummary) を分けて持つ。
module Runkeeper.Model
  ( ActivityId (..),
    UserId (..),
    TrackPoint (..),
    Track (..),
    Sample (..),
    ActivitySummary (..),
    SampleOptions (..),
    defaultSampleOptions,
    trackPoints,
  )
where

import Data.Text (Text)
import Data.Time (UTCTime)

-- | アクティビティの識別子。
--
-- Runkeeper の URL 由来の数値 ID でも、GPX のファイル名(2025-11-26-155538 など)でもよい。
-- Grafana では単に行を切り分けるキーとして使うので文字列で持つ。
newtype ActivityId = ActivityId {unActivityId :: Text}
  deriving (Eq, Ord, Show)

-- | Runkeeper のユーザ ID。URL の /user/<id> の部分。
newtype UserId = UserId {unUserId :: Integer}
  deriving (Eq, Ord, Show)

-- | GPX の <trkpt> 1点。GPX が持っているのは実質この4つだけ。
data TrackPoint = TrackPoint
  { tpTime :: UTCTime,
    tpLat :: Double,
    tpLon :: Double,
    -- | <ele> は欠けうる
    tpEle :: Maybe Double
  }
  deriving (Eq, Show)

-- | GPX の <trk>。
--
-- <trkseg> の区切りは潰さずに [[TrackPoint]] のまま保つ。Runkeeper の GPX は
-- 一時停止のたびに区間が分かれており、区間をまたいで距離を計算すると
-- ワープ扱いになって異常な速度が出るため、境界の情報が必要になる。
data Track = Track
  { trkName :: Text,
    trkStart :: UTCTime,
    trkSegments :: [[TrackPoint]]
  }
  deriving (Eq, Show)

-- | 区間の区切りを無視して全トラックポイントを時刻順に並べる。
trackPoints :: Track -> [TrackPoint]
trackPoints track = concat $ trkSegments track

-- | 出力1行ぶんのフラットなレコード。Grafana はこの形をそのままテーブルとして読む。
--
-- 未定義の値を 0 ではなく Nothing にしてあるのは意図的で、区間の先頭点や
-- Δt=0 の点では速度が定義できない。0 を入れると Grafana のグラフが
-- 区間ごとにゼロまで落ちてしまう。
data Sample = Sample
  { smActivityId :: Maybe ActivityId,
    -- | <trkseg> のインデックス(0 始まり)
    smSeg :: Int,
    smTime :: UTCTime,
    -- | トラック開始からの経過秒
    smElapsedS :: Double,
    smLat :: Double,
    smLon :: Double,
    smEleM :: Maybe Double,
    -- | 同一区間内の直前点からの距離。区間先頭では Nothing。
    smDistM :: Maybe Double,
    smCumDistM :: Double,
    -- | 生の瞬間速度。GPS のノイズがそのまま乗るので表示には向かない。
    smSpeedMps :: Maybe Double,
    -- | 移動窓で平滑化した速度。Grafana ではこちらを使う。
    smSpeedMpsSmooth :: Maybe Double,
    smPaceSPerKm :: Maybe Double,
    smPaceSPerKmSmooth :: Maybe Double,
    -- | 人間の走行としてありえない速度が出た点。GPS の測位ノイズ。
    --
    -- 生の値 (smDistM/smSpeedMps) は隠さずそのまま残し、
    -- 累積距離 smCumDistM からだけ除外する。
    smOutlier :: Bool
  }
  deriving (Eq, Show)

-- | 'Runkeeper.Metrics.toSamples' の調整つまみ。
data SampleOptions = SampleOptions
  { -- | 速度平滑化の窓幅(秒)。0 以下で平滑化しない。
    soSmoothWindowS :: Double,
    -- | この速度(m/s)を超える点を外れ値として累積距離から除く。Nothing で無効。
    soMaxSpeedMps :: Maybe Double
  }
  deriving (Eq, Show)

-- | 既定値。
--
-- 窓幅 15 秒。生の1秒サンプルの GPS は極端にノイジーで、実データにも1秒で 20m
-- 動いたことになっている点がある(= 72km/h)ため、平滑化しないと Grafana で読めない。
--
-- 上限 10 m/s は 2分47秒/km 相当で、市民ランナーの上限を大きく超える。
-- 実データでは走り出しの測位が安定するまでの数点がこれを超え、
-- 累積距離を 90m ほど水増ししていた。
defaultSampleOptions :: SampleOptions
defaultSampleOptions =
  SampleOptions
    { soSmoothWindowS = 15,
      soMaxSpeedMps = Just 10
    }

-- | 1アクティビティ = 1行の集計。Grafana の Stat/Table パネル用。
data ActivitySummary = ActivitySummary
  { asActivityId :: Maybe ActivityId,
    asName :: Text,
    asStart :: UTCTime,
    asEnd :: UTCTime,
    asPoints :: Int,
    asSegments :: Int,
    asDistanceM :: Double,
    -- | 最終点 - 開始点。一時停止を含む総経過時間。
    asDurationS :: Double,
    -- | 区間内の時間だけを足したもの。一時停止を除いた実走時間。
    asMovingTimeS :: Double,
    asAvgPaceSPerKm :: Maybe Double,
    asElevGainM :: Double,
    asElevLossM :: Double,
    asEleMinM :: Maybe Double,
    asEleMaxM :: Maybe Double
  }
  deriving (Eq, Show)
