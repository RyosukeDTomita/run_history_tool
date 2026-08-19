{-# OPTIONS_GHC -Wunused-imports #-}

-- | 'Track' から Grafana 向けの平坦なレコード列を作る。全て純粋関数。
--
-- GPX が持っているのは緯度・経度・標高・時刻だけなので、距離・速度・ペースは
-- ここで計算して列として足す。実質的な中身はこのモジュール。
module Runkeeper.Metrics
  ( earthRadiusM,
    haversine,
    toSamples,
    summarize,
  )
where

import Data.Function (on)
import Data.List (groupBy)
import Data.Maybe (mapMaybe)
import Data.Time (UTCTime, diffUTCTime)
import Data.Vector qualified as Vector
import Runkeeper.Model
  ( ActivityId,
    ActivitySummary (..),
    Sample (..),
    SampleOptions (..),
    Track (..),
    TrackPoint (..),
    trackPoints,
  )

-- | IUGG 平均地球半径(m)。
earthRadiusM :: Double
earthRadiusM = 6371008.8

-- | 獲得標高を数えるときの最小差分(m)。これ未満の上下は GPS ノイズとみなす。
elevationThresholdM :: Double
elevationThresholdM = 1.0

-- | 2地点間の大円距離(m)。
haversine :: (Double, Double) -> (Double, Double) -> Double
haversine (lat1, lon1) (lat2, lon2) =
  2 * earthRadiusM * asin (min 1 (sqrt a))
  where
    toRad :: Double -> Double
    toRad d = d * pi / 180
    dLat = toRad $ lat2 - lat1
    dLon = toRad $ lon2 - lon1
    a =
      sin (dLat / 2) ** 2
        + cos (toRad lat1) * cos (toRad lat2) * sin (dLon / 2) ** 2

secondsBetween :: UTCTime -> UTCTime -> Double
secondsBetween from to = realToFrac $ diffUTCTime to from

paceOf :: Double -> Maybe Double
paceOf speed
  | speed > 0 = Just $ 1000 / speed
  | otherwise = Nothing

-- | 'Track' を1点=1レコードに平坦化し、派生値を埋める。
--
-- 累積距離は区間をまたいで持ち越すが、区間の先頭点では直前点を持たないため
-- 距離と速度は Nothing になる(一時停止をまたいだワープを速度として数えない)。
toSamples :: SampleOptions -> Maybe ActivityId -> Track -> [Sample]
toSamples options activityId track =
  smoothAll (soSmoothWindowS options) $
    walkSegments (trkStart track) 0 $
      zip [0 ..] (trkSegments track)
  where
    walkSegments :: UTCTime -> Double -> [(Int, [TrackPoint])] -> [Sample]
    walkSegments _ _ [] = []
    walkSegments start cum ((segIx, points) : rest) =
      let (samples, cum') = walkSegment start segIx cum points
       in samples <> walkSegments start cum' rest

    walkSegment :: UTCTime -> Int -> Double -> [TrackPoint] -> ([Sample], Double)
    walkSegment start segIx = go Nothing
      where
        go :: Maybe TrackPoint -> Double -> [TrackPoint] -> ([Sample], Double)
        go _ cum [] = ([], cum)
        go previous cum (point : points) =
          let distance = fmap (\q -> haversine (tpLat q, tpLon q) (tpLat point, tpLon point)) previous
              delta = fmap (\q -> secondsBetween (tpTime q) (tpTime point)) previous
              speed = do
                d <- distance
                dt <- delta
                if dt > 0 then Just (d / dt) else Nothing
              -- 外れ値は生の値としては残すが、累積距離には足さない。
              outlier = case (soMaxSpeedMps options, speed) of
                (Just limit, Just v) -> v > limit
                _ -> False
              cum' = if outlier then cum else cum + maybe 0 id distance
              sample =
                Sample
                  { smActivityId = activityId,
                    smSeg = segIx,
                    smTime = tpTime point,
                    smElapsedS = secondsBetween start (tpTime point),
                    smLat = tpLat point,
                    smLon = tpLon point,
                    smEleM = tpEle point,
                    smDistM = distance,
                    smCumDistM = cum',
                    smSpeedMps = speed,
                    smSpeedMpsSmooth = Nothing,
                    smPaceSPerKm = speed >>= paceOf,
                    smPaceSPerKmSmooth = Nothing,
                    smOutlier = outlier
                  }
              (rest, final) = go (Just point) cum' points
           in (sample : rest, final)

-- | 区間ごとに独立して平滑化する。
--
-- 区間をまたいで窓を取ると、一時停止の時間が分母に入って速度を過小評価する。
smoothAll :: Double -> [Sample] -> [Sample]
smoothAll windowS samples
  | windowS <= 0 = samples
  | otherwise = concatMap (smoothSegment windowS) $ groupBy ((==) `on` smSeg) samples

-- | 各点を中心に前後 windowS/2 秒の窓を取り、その区間の平均速度を割り当てる。
--
-- 中心窓なので平滑化による時間方向のずれが出ない。窓は同一区間内に限られ、
-- 累積距離の差 ÷ 経過時間で求めるため、間引かれた点があっても破綻しない。
smoothSegment :: Double -> [Sample] -> [Sample]
smoothSegment windowS samples = map at [0 .. count - 1]
  where
    vector = Vector.fromList samples
    count = Vector.length vector
    half = windowS / 2

    timeAt :: Int -> UTCTime
    timeAt i = smTime $ vector Vector.! i

    cumAt :: Int -> Double
    cumAt i = smCumDistM $ vector Vector.! i

    at :: Int -> Sample
    at i =
      let sample = vector Vector.! i
          low = expandLow i i
          high = expandHigh i i
          span' = secondsBetween (timeAt low) (timeAt high)
          speed =
            if span' > 0
              then Just $ (cumAt high - cumAt low) / span'
              else Nothing
       in sample
            { smSpeedMpsSmooth = speed,
              smPaceSPerKmSmooth = speed >>= paceOf
            }

    expandLow :: Int -> Int -> Int
    expandLow center j
      | j > 0 && secondsBetween (timeAt (j - 1)) (timeAt center) <= half = expandLow center (j - 1)
      | otherwise = j

    expandHigh :: Int -> Int -> Int
    expandHigh center j
      | j < count - 1 && secondsBetween (timeAt center) (timeAt (j + 1)) <= half = expandHigh center (j + 1)
      | otherwise = j

-- | 1アクティビティぶんの集計。
summarize :: Maybe ActivityId -> Track -> [Sample] -> ActivitySummary
summarize activityId track samples =
  ActivitySummary
    { asActivityId = activityId,
      asName = trkName track,
      asStart = trkStart track,
      asEnd = maybe (trkStart track) smTime (lastOf samples),
      asPoints = length samples,
      asSegments = length (trkSegments track),
      asDistanceM = distance,
      asDurationS = maybe 0 smElapsedS (lastOf samples),
      asMovingTimeS = movingTime,
      asAvgPaceSPerKm =
        if distance > 0 && movingTime > 0
          then Just $ movingTime / (distance / 1000)
          else Nothing,
      asElevGainM = gain,
      asElevLossM = loss,
      asEleMinM = if null elevations then Nothing else Just (minimum elevations),
      asEleMaxM = if null elevations then Nothing else Just (maximum elevations)
    }
  where
    distance = maybe 0 smCumDistM $ lastOf samples

    -- 一時停止を除いた実走時間。各区間の先頭点から末尾点までを足す。
    movingTime =
      sum
        [ secondsBetween (tpTime first) (tpTime final)
        | segment <- trkSegments track,
          Just first <- [firstOf segment],
          Just final <- [lastOf segment]
        ]

    elevations = mapMaybe tpEle $ trackPoints track

    -- 獲得/消失標高は区間ごとに、閾値を超えた差分だけを数える。
    (gain, loss) = foldr addDelta (0, 0) $ concatMap segmentDeltas (trkSegments track)

    segmentDeltas :: [TrackPoint] -> [Double]
    segmentDeltas points =
      let es = mapMaybe tpEle points
       in zipWith subtract es (drop 1 es)

    addDelta :: Double -> (Double, Double) -> (Double, Double)
    addDelta d (up, down)
      | d >= elevationThresholdM = (up + d, down)
      | d <= negate elevationThresholdM = (up, down - d)
      | otherwise = (up, down)

firstOf :: [a] -> Maybe a
firstOf [] = Nothing
firstOf (x : _) = Just x

lastOf :: [a] -> Maybe a
lastOf [] = Nothing
lastOf xs = Just $ last xs
