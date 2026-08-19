{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wunused-imports #-}

-- | 純粋関数のテスト。ネットワークもブラウザも使わない。
--
-- 実行: runghc Spec.hs
module Spec (main) where

import Data.Aeson (Value (..))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LBS
import Data.ByteString.Lazy.Char8 qualified as LBS8
import Data.List qualified as List
import Data.Maybe (isJust, isNothing)
import Data.Text (Text)
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Runkeeper.Gpx (parseGpx)
import Runkeeper.Metrics (earthRadiusM, haversine, summarize, toSamples)
import Runkeeper.Model
  ( ActivityId (..),
    ActivitySummary (..),
    Sample (..),
    SampleOptions (..),
    Track (..),
    TrackPoint (..),
    UserId (..),
    defaultSampleOptions,
  )
import Runkeeper.Output (Format (..), encodeSamples, sampleToJson)
import Runkeeper.Url (activityUrl, parseActivityRef)
import Test.Hspec (Spec, describe, hspec, it, shouldBe, shouldSatisfy)

main :: IO ()
main = hspec $ do
  urlSpec
  gpxSpec
  haversineSpec
  samplesSpec
  summarySpec
  outputSpec
  fixtureSpec

---------------------------------------------------------------------------
-- テスト用のデータ組み立て
---------------------------------------------------------------------------

-- | 2025-11-26T00:00:00Z からの経過秒で時刻を作る。
at :: Integer -> UTCTime
at seconds =
  UTCTime (fromGregorian 2025 11 26) (secondsToDiffTime (fromIntegral seconds))

-- | 赤道上で経度1度は約 111195.08m。指定した距離(m)に相当する経度を返す。
metersAsLon :: Double -> Double
metersAsLon meters = meters / (earthRadiusM * pi / 180)

-- | 赤道上を東へ一定間隔で進む点列。
--
-- 距離と速度が手計算できるので、派生値の検証に使う。
straightSegment :: Double -> Integer -> Int -> [TrackPoint]
straightSegment stepM startSec count =
  [ TrackPoint
      { tpTime = at (startSec + fromIntegral i),
        tpLat = 0,
        tpLon = metersAsLon (stepM * fromIntegral i),
        tpEle = Just 100
      }
  | i <- [0 .. count - 1]
  ]

trackOf :: [[TrackPoint]] -> Track
trackOf segments =
  Track
    { trkName = "test",
      trkStart = maybe (at 0) tpTime (firstPoint segments),
      trkSegments = segments
    }
  where
    firstPoint segs = case concat segs of
      (p : _) -> Just p
      [] -> Nothing

-- | 丸め誤差を許して比較する。
closeTo :: Double -> Double -> Bool
closeTo expected actual = abs (expected - actual) < 0.01

gpxWith :: LBS.ByteString -> LBS.ByteString
gpxWith body =
  "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
  \<gpx version=\"1.1\" creator=\"test\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n\
  \<trk><name><![CDATA[Sample Run]]></name><time>2025-11-26T06:55:38Z</time>\n"
    <> body
    <> "</trk></gpx>"

---------------------------------------------------------------------------
-- Runkeeper.Url
---------------------------------------------------------------------------

urlSpec :: Spec
urlSpec = describe "Runkeeper.Url.parseActivityRef" $ do
  it "ユーザ ID 付きのフル URL から両方の ID を取れる" $ do
    parseActivityRef "https://runkeeper.com/user/3914514526/activity/2620121300?activityList=true&"
      `shouldBe` Right (Just (UserId 3914514526), ActivityId "2620121300")

  it "クエリ無しのフル URL も読める" $ do
    parseActivityRef "https://runkeeper.com/user/3914514526/activity/2620121300"
      `shouldBe` Right (Just (UserId 3914514526), ActivityId "2620121300")

  it "ユーザ ID を含まない URL では activity ID だけ取れる" $ do
    parseActivityRef "https://runkeeper.com/activity/2620121300"
      `shouldBe` Right (Nothing, ActivityId "2620121300")

  it "裸の数字を activity ID として受ける" $ do
    parseActivityRef "2620121300" `shouldBe` Right (Nothing, ActivityId "2620121300")

  it "前後の空白を無視する" $ do
    parseActivityRef "  2620121300  " `shouldBe` Right (Nothing, ActivityId "2620121300")

  it "フラグメント付きでも読める" $ do
    parseActivityRef "https://runkeeper.com/activity/2620121300#map"
      `shouldBe` Right (Nothing, ActivityId "2620121300")

  it "activity を含まない URL は失敗する" $ do
    parseActivityRef "https://runkeeper.com/user/3914514526" `shouldSatisfy` isLeft

  it "空文字は失敗する" $ do
    parseActivityRef "" `shouldSatisfy` isLeft

  it "activityUrl は parseActivityRef で往復できる" $ do
    let url = activityUrl (UserId 3914514526) (ActivityId "2620121300")
    parseActivityRef url `shouldBe` Right (Just (UserId 3914514526), ActivityId "2620121300")

isLeft :: Either a b -> Bool
isLeft (Left _) = True
isLeft _ = False

---------------------------------------------------------------------------
-- Runkeeper.Gpx
---------------------------------------------------------------------------

gpxSpec :: Spec
gpxSpec = describe "Runkeeper.Gpx.parseGpx" $ do
  it "名前・開始時刻・区間・点を読める" $ do
    let gpx =
          gpxWith
            "<trkseg>\
            \<trkpt lat=\"36.956290000\" lon=\"139.829620000\"><ele>601.7</ele><time>2025-11-26T06:55:38Z</time></trkpt>\
            \<trkpt lat=\"36.956430000\" lon=\"139.829790000\"><ele>602.1</ele><time>2025-11-26T06:55:39Z</time></trkpt>\
            \</trkseg>"
    case parseGpx gpx of
      Left err -> fail err
      Right track -> do
        trkName track `shouldBe` "Sample Run"
        trkStart track `shouldBe` UTCTime (fromGregorian 2025 11 26) (secondsToDiffTime (6 * 3600 + 55 * 60 + 38))
        length (trkSegments track) `shouldBe` 1
        length (concat (trkSegments track)) `shouldBe` 2
        fmap tpLat (headMay (concat (trkSegments track))) `shouldBe` Just 36.95629
        fmap tpLon (headMay (concat (trkSegments track))) `shouldBe` Just 139.82962
        fmap tpEle (headMay (concat (trkSegments track))) `shouldBe` Just (Just 601.7)

  it "区間の区切りを潰さずに保つ" $ do
    let gpx =
          gpxWith
            "<trkseg><trkpt lat=\"0\" lon=\"0\"><time>2025-11-26T06:55:38Z</time></trkpt></trkseg>\
            \<trkseg><trkpt lat=\"1\" lon=\"1\"><time>2025-11-26T06:56:38Z</time></trkpt></trkseg>"
    fmap (length . trkSegments) (parseGpx gpx) `shouldBe` Right 2

  it "空の区間は落とす" $ do
    let gpx =
          gpxWith
            "<trkseg><trkpt lat=\"0\" lon=\"0\"><time>2025-11-26T06:55:38Z</time></trkpt></trkseg>\
            \<trkseg></trkseg>"
    fmap (length . trkSegments) (parseGpx gpx) `shouldBe` Right 1

  it "<ele> が無い点は Nothing になる" $ do
    let gpx = gpxWith "<trkseg><trkpt lat=\"0\" lon=\"0\"><time>2025-11-26T06:55:38Z</time></trkpt></trkseg>"
    fmap (fmap tpEle . headMay . concat . trkSegments) (parseGpx gpx) `shouldBe` Right (Just Nothing)

  it "負の経度を読める" $ do
    let gpx = gpxWith "<trkseg><trkpt lat=\"37.77\" lon=\"-122.41\"><time>2025-11-26T06:55:38Z</time></trkpt></trkseg>"
    fmap (fmap tpLon . headMay . concat . trkSegments) (parseGpx gpx) `shouldBe` Right (Just (-122.41))

  it "XML でなければ失敗する" $ do
    parseGpx "this is not xml" `shouldSatisfy` isLeft

  it "<trk> が無ければ失敗する" $ do
    parseGpx "<?xml version=\"1.0\"?><gpx></gpx>" `shouldSatisfy` isLeft

  it "<time> の無い <trkpt> は失敗する" $ do
    parseGpx (gpxWith "<trkseg><trkpt lat=\"0\" lon=\"0\"></trkpt></trkseg>") `shouldSatisfy` isLeft

  it "lat 属性が数値でなければ失敗する" $ do
    parseGpx (gpxWith "<trkseg><trkpt lat=\"x\" lon=\"0\"><time>2025-11-26T06:55:38Z</time></trkpt></trkseg>")
      `shouldSatisfy` isLeft

headMay :: [a] -> Maybe a
headMay [] = Nothing
headMay (x : _) = Just x

---------------------------------------------------------------------------
-- Runkeeper.Metrics.haversine
---------------------------------------------------------------------------

haversineSpec :: Spec
haversineSpec = describe "Runkeeper.Metrics.haversine" $ do
  it "同一地点は 0" $ do
    haversine (36.95629, 139.82962) (36.95629, 139.82962) `shouldBe` 0

  it "赤道上の経度1度は約 111195.08m" $ do
    haversine (0, 0) (0, 1) `shouldSatisfy` closeTo 111195.08

  it "緯度1度も約 111195.08m" $ do
    haversine (0, 0) (1, 0) `shouldSatisfy` closeTo 111195.08

  it "対称である" $ do
    let a = (36.95629, 139.82962)
        b = (36.95643, 139.82979)
    haversine a b `shouldSatisfy` closeTo (haversine b a)

  it "日付変更線をまたいでも短い方を返す" $ do
    haversine (0, 179.5) (0, -179.5) `shouldSatisfy` closeTo 111195.08

  it "metersAsLon で作った点の距離が指定どおりになる" $ do
    haversine (0, 0) (0, metersAsLon 50) `shouldSatisfy` closeTo 50

---------------------------------------------------------------------------
-- Runkeeper.Metrics.toSamples
---------------------------------------------------------------------------

samplesSpec :: Spec
samplesSpec = describe "Runkeeper.Metrics.toSamples" $ do
  let noSmoothing = defaultSampleOptions {soSmoothWindowS = 0}

  it "点の数だけレコードを作る" $ do
    let samples = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 4])
    length samples `shouldBe` 4

  it "区間の先頭点は距離も速度も Nothing" $ do
    let samples = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 3])
    fmap smDistM (headMay samples) `shouldBe` Just Nothing
    fmap smSpeedMps (headMay samples) `shouldBe` Just Nothing
    fmap smPaceSPerKm (headMay samples) `shouldBe` Just Nothing

  it "2点目以降は距離と速度が入る" $ do
    let samples = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 3])
    case drop 1 samples of
      (s : _) -> do
        smDistM s `shouldSatisfy` maybe False (closeTo 5)
        smSpeedMps s `shouldSatisfy` maybe False (closeTo 5)
        -- 5 m/s は 200 s/km
        smPaceSPerKm s `shouldSatisfy` maybe False (closeTo 200)
      [] -> fail "2点目が無い"

  it "区間をまたいだ距離は計上しない" $ do
    -- 区間1の終点と区間2の始点は 1000m 離れているが、これは一時停止中の移動。
    let segment1 = straightSegment 5 0 3
        segment2 =
          [ TrackPoint (at 600) 0 (metersAsLon 1000) (Just 100),
            TrackPoint (at 601) 0 (metersAsLon 1005) (Just 100)
          ]
        samples = toSamples noSmoothing Nothing (trackOf [segment1, segment2])
        firstOfSecond = drop 3 samples
    case firstOfSecond of
      (s : _) -> do
        smSeg s `shouldBe` 1
        smDistM s `shouldBe` Nothing
        smSpeedMps s `shouldBe` Nothing
        -- 区間1の 10m を引き継いだまま
        smCumDistM s `shouldSatisfy` closeTo 10
      [] -> fail "区間2が無い"

  it "累積距離は単調非減少" $ do
    let samples = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 5, straightSegment 5 600 5])
        cums = map smCumDistM samples
    and (zipWith (<=) cums (drop 1 cums)) `shouldBe` True

  it "経過秒はトラック開始からの秒数" $ do
    let samples = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 3])
    map smElapsedS samples `shouldBe` [0, 1, 2]

  it "区間インデックスが振られる" $ do
    let samples = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 2, straightSegment 5 600 2])
    map smSeg samples `shouldBe` [0, 0, 1, 1]

  describe "外れ値" $ do
    -- 1秒で 100m は 100 m/s。GPS の測位ノイズで実データにも出る。
    let jumpy =
          trackOf
            [ [ TrackPoint (at 0) 0 0 (Just 100),
                TrackPoint (at 1) 0 (metersAsLon 100) (Just 100),
                TrackPoint (at 2) 0 (metersAsLon 105) (Just 100)
              ]
            ]

    it "上限を超えた点に印を付ける" $ do
      let samples = toSamples noSmoothing Nothing jumpy
      map smOutlier samples `shouldBe` [False, True, False]

    it "外れ値を累積距離に足さない" $ do
      let samples = toSamples noSmoothing Nothing jumpy
      -- 100m のジャンプは捨て、その次の 5m だけが乗る
      fmap smCumDistM (lastMay samples) `shouldSatisfy` maybe False (closeTo 5)

    it "外れ値でも生の距離と速度は隠さず残す" $ do
      let samples = toSamples noSmoothing Nothing jumpy
      case drop 1 samples of
        (s : _) -> do
          smDistM s `shouldSatisfy` maybe False (closeTo 100)
          smSpeedMps s `shouldSatisfy` maybe False (closeTo 100)
        [] -> fail "2点目が無い"

    it "上限を無効にすると全部計上する" $ do
      let samples = toSamples (noSmoothing {soMaxSpeedMps = Nothing}) Nothing jumpy
      map smOutlier samples `shouldBe` [False, False, False]
      fmap smCumDistM (lastMay samples) `shouldSatisfy` maybe False (closeTo 105)

  describe "平滑化" $ do
    it "窓幅 0 なら平滑値を出さない" $ do
      let samples = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 10])
      all (isNothing . smSpeedMpsSmooth) samples `shouldBe` True

    it "等速なら平滑値も同じ速度になる" $ do
      let samples = toSamples defaultSampleOptions Nothing (trackOf [straightSegment 5 0 30])
      case drop 15 samples of
        (s : _) -> smSpeedMpsSmooth s `shouldSatisfy` maybe False (closeTo 5)
        [] -> fail "点が足りない"

    it "先頭点にも平滑値が付く" $ do
      let samples = toSamples defaultSampleOptions Nothing (trackOf [straightSegment 5 0 30])
      fmap smSpeedMpsSmooth (headMay samples) `shouldSatisfy` maybe False isJust

    it "平滑ペースは平滑速度と整合する" $ do
      let samples = toSamples defaultSampleOptions Nothing (trackOf [straightSegment 5 0 30])
      case drop 15 samples of
        (s : _) -> smPaceSPerKmSmooth s `shouldSatisfy` maybe False (closeTo 200)
        [] -> fail "点が足りない"

    it "1点しかない区間では平滑値を出せない" $ do
      let single = [TrackPoint (at 0) 0 0 (Just 100)]
          samples = toSamples defaultSampleOptions Nothing (trackOf [single])
      fmap smSpeedMpsSmooth (headMay samples) `shouldBe` Just Nothing

lastMay :: [a] -> Maybe a
lastMay [] = Nothing
lastMay xs = Just (last xs)

---------------------------------------------------------------------------
-- Runkeeper.Metrics.summarize
---------------------------------------------------------------------------

summarySpec :: Spec
summarySpec = describe "Runkeeper.Metrics.summarize" $ do
  let noSmoothing = defaultSampleOptions {soSmoothWindowS = 0}
      summaryOf track = summarize Nothing track (toSamples noSmoothing Nothing track)

  it "総距離は最終点の累積距離" $ do
    let track = trackOf [straightSegment 5 0 5]
    asDistanceM (summaryOf track) `shouldSatisfy` closeTo 20

  it "総経過時間は一時停止を含む" $ do
    -- 区間1 は 0..4 秒、区間2 は 600..604 秒
    let track = trackOf [straightSegment 5 0 5, straightSegment 5 600 5]
    asDurationS (summaryOf track) `shouldSatisfy` closeTo 604

  it "実走時間は一時停止を除く" $ do
    let track = trackOf [straightSegment 5 0 5, straightSegment 5 600 5]
    asMovingTimeS (summaryOf track) `shouldSatisfy` closeTo 8

  it "点数と区間数を数える" $ do
    let track = trackOf [straightSegment 5 0 5, straightSegment 5 600 3]
        summary = summaryOf track
    asPoints summary `shouldBe` 8
    asSegments summary `shouldBe` 2

  it "平均ペースは実走時間ベース" $ do
    -- 距離 20m、実走 4秒 -> 5 m/s -> 200 s/km
    let track = trackOf [straightSegment 5 0 5]
    asAvgPaceSPerKm (summaryOf track) `shouldSatisfy` maybe False (closeTo 200)

  it "距離 0 なら平均ペースは Nothing" $ do
    let track = trackOf [[TrackPoint (at 0) 0 0 (Just 100), TrackPoint (at 1) 0 0 (Just 100)]]
    asAvgPaceSPerKm (summaryOf track) `shouldBe` Nothing

  describe "標高" $ do
    let elevated es =
          trackOf
            [ [ TrackPoint (at (fromIntegral i)) 0 (metersAsLon (5 * fromIntegral i)) (Just e)
              | (i, e) <- zip [(0 :: Int) ..] es
              ]
            ]

    it "最小と最大を取る" $ do
      let summary = summaryOf (elevated [100, 110, 105])
      asEleMinM summary `shouldBe` Just 100
      asEleMaxM summary `shouldBe` Just 110

    it "獲得標高と消失標高を分けて数える" $ do
      let summary = summaryOf (elevated [100, 110, 105])
      asElevGainM summary `shouldSatisfy` closeTo 10
      asElevLossM summary `shouldSatisfy` closeTo 5

    it "1m 未満の上下は GPS ノイズとして数えない" $ do
      let summary = summaryOf (elevated [100, 100.4, 100.0, 100.3, 100])
      asElevGainM summary `shouldSatisfy` closeTo 0
      asElevLossM summary `shouldSatisfy` closeTo 0

    it "標高が無ければ最小最大は Nothing" $ do
      let track = trackOf [[TrackPoint (at 0) 0 0 Nothing, TrackPoint (at 1) 0 (metersAsLon 5) Nothing]]
          summary = summaryOf track
      asEleMinM summary `shouldBe` Nothing
      asEleMaxM summary `shouldBe` Nothing

---------------------------------------------------------------------------
-- Runkeeper.Output
---------------------------------------------------------------------------

outputSpec :: Spec
outputSpec = describe "Runkeeper.Output" $ do
  let noSmoothing = defaultSampleOptions {soSmoothWindowS = 0}
      samples = toSamples noSmoothing (Just (ActivityId "42")) (trackOf [straightSegment 5 0 3])
      firstJson = fmap sampleToJson (headMay samples)

  it "全てのキーを常に出す" $ do
    let expected =
          [ "activity_id",
            "seg",
            "time",
            "time_ms",
            "elapsed_s",
            "lat",
            "lon",
            "ele_m",
            "dist_m",
            "cum_dist_m",
            "speed_mps",
            "speed_mps_smooth",
            "pace_s_per_km",
            "pace_s_per_km_smooth",
            "outlier"
          ]
    -- KeyMap.keys はソート順で返すので、順序ではなく集合として比べる。
    fmap keysOf firstJson `shouldBe` Just (List.sort (map Key.fromText expected))

  it "未定義の数値は 0 ではなく null" $ do
    -- 区間の先頭点は速度が定義できない。0 を入れると Grafana のグラフが
    -- 区間ごとにゼロまで落ちてしまう。
    lookupKey "dist_m" firstJson `shouldBe` Just Null
    lookupKey "speed_mps" firstJson `shouldBe` Just Null
    lookupKey "pace_s_per_km" firstJson `shouldBe` Just Null

  it "時刻を RFC3339 の UTC で出す" $ do
    lookupKey "time" firstJson `shouldBe` Just (String "2025-11-26T00:00:00Z")

  it "epoch ミリ秒も併記する" $ do
    lookupKey "time_ms" firstJson `shouldBe` Just (Number 1764115200000)

  it "activity_id を全行に持たせる" $ do
    -- 複数アクティビティを1ファイルに混ぜても切り分けられるようにするため。
    let ids = map (lookupKey "activity_id" . Just . sampleToJson) samples
    ids `shouldBe` replicate 3 (Just (String "42"))

  it "activity_id が無ければ null" $ do
    let anonymous = toSamples noSmoothing Nothing (trackOf [straightSegment 5 0 1])
    map (lookupKey "activity_id" . Just . sampleToJson) anonymous `shouldBe` [Just Null]

  it "ndjson は1点1行" $ do
    length (LBS8.lines (encodeSamples FormatNdjson samples)) `shouldBe` 3

  it "ndjson の各行が単体で JSON として読める" $ do
    let decoded = map Aeson.decode (LBS8.lines (encodeSamples FormatNdjson samples)) :: [Maybe Value]
    all isJust decoded `shouldBe` True

  it "json は配列として読める" $ do
    (Aeson.decode (encodeSamples FormatJson samples) :: Maybe [Value])
      `shouldSatisfy` maybe False ((== 3) . length)

  it "空入力でも壊れない" $ do
    encodeSamples FormatJson [] `shouldBe` "[]\n"
    encodeSamples FormatNdjson [] `shouldBe` ""

keysOf :: Value -> [Key.Key]
keysOf (Object o) = KeyMap.keys o
keysOf _ = []

lookupKey :: Text -> Maybe Value -> Maybe Value
lookupKey key (Just (Object o)) = KeyMap.lookup (Key.fromText key) o
lookupKey _ _ = Nothing

---------------------------------------------------------------------------
-- 実データ(testdata/sample.gpx)での確認
---------------------------------------------------------------------------

fixtureSpec :: Spec
fixtureSpec = describe "testdata/sample.gpx" $ do
  it "Runkeeper が実際に吐いた GPX を最後まで読める" $ do
    raw <- LBS.readFile "testdata/sample.gpx"
    case parseGpx raw of
      Left err -> fail err
      Right track -> do
        trkName track `shouldBe` "Running 11/26/25 3:55 pm"
        length (trkSegments track) `shouldBe` 7
        length (concat (trkSegments track)) `shouldBe` 267

  it "全区間の先頭点で距離が Nothing になる" $ do
    raw <- LBS.readFile "testdata/sample.gpx"
    case parseGpx raw of
      Left err -> fail err
      Right track -> do
        let samples = toSamples defaultSampleOptions Nothing track
            segmentHeads = [s | s <- samples, smElapsedS s == firstElapsedOf (smSeg s) samples]
            firstElapsedOf seg ss = minimum [smElapsedS x | x <- ss, smSeg x == seg]
        length segmentHeads `shouldBe` 7
        all (isNothing . smDistM) segmentHeads `shouldBe` True

  it "走り出しの測位ノイズを外れ値として除ける" $ do
    raw <- LBS.readFile "testdata/sample.gpx"
    case parseGpx raw of
      Left err -> fail err
      Right track -> do
        let withFilter = toSamples defaultSampleOptions Nothing track
            without = toSamples (defaultSampleOptions {soMaxSpeedMps = Nothing}) Nothing track
            distanceOf ss = maybe 0 smCumDistM (lastMay ss)
        -- 実データでは冒頭の数点が 20m/s 超で、100m 以上を水増ししていた
        any smOutlier withFilter `shouldBe` True
        (distanceOf without - distanceOf withFilter) `shouldSatisfy` (> 100)

  it "実データでも累積距離が単調非減少" $ do
    raw <- LBS.readFile "testdata/sample.gpx"
    case parseGpx raw of
      Left err -> fail err
      Right track -> do
        let cums = map smCumDistM (toSamples defaultSampleOptions Nothing track)
        and (zipWith (<=) cums (drop 1 cums)) `shouldBe` True

  it "平滑化した速度が人間の走行として妥当な範囲に収まる" $ do
    raw <- LBS.readFile "testdata/sample.gpx"
    case parseGpx raw of
      Left err -> fail err
      Right track -> do
        let speeds = [v | s <- toSamples defaultSampleOptions Nothing track, Just v <- [smSpeedMpsSmooth s]]
        -- 生値は 24 m/s(時速 86km)まで振れるが、平滑後は歩行〜走行の範囲に収まるはず
        maximum speeds `shouldSatisfy` (< 8)

  it "集計が Runkeeper の表示と矛盾しない" $ do
    raw <- LBS.readFile "testdata/sample.gpx"
    case parseGpx raw of
      Left err -> fail err
      Right track -> do
        let summary = summarize Nothing track (toSamples defaultSampleOptions Nothing track)
        asSegments summary `shouldBe` 7
        asPoints summary `shouldBe` 267
        -- 約 2.9km を 19分24秒(1164秒)ほど、実走 1160 秒
        asDistanceM summary `shouldSatisfy` \d -> d > 2500 && d < 3200
        asMovingTimeS summary `shouldSatisfy` \t -> t > 1000 && t < 1300
        asAvgPaceSPerKm summary `shouldSatisfy` maybe False (\p -> p > 300 && p < 500)
