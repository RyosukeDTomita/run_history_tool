{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wunused-imports #-}

-- | GPX(XML)を 'Track' に変換する。
--
-- Runkeeper が吐く GPX は名前空間付き(http://www.topografix.com/GPX/1/1)だが、
-- 他所の GPX も食えるように 'laxElement' で名前空間を無視して要素名だけで照合する。
module Runkeeper.Gpx
  ( parseGpx,
    parseGpxFile,
  )
where

import Control.Exception (SomeException)
import Data.ByteString.Lazy qualified as LBS
import Data.Maybe (listToMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import Data.Time.Format.ISO8601 (iso8601ParseM)
import Runkeeper.Model (Track (..), TrackPoint (..))
import Text.Read (readMaybe)
import Text.XML qualified as Xml
import Text.XML.Cursor (Cursor, ($/), (&/))
import Text.XML.Cursor qualified as Cursor

-- | ファイルから読んでパースする。
parseGpxFile :: FilePath -> IO (Either String Track)
parseGpxFile path = fmap parseGpx $ LBS.readFile path

-- | GPX のバイト列を 'Track' にする。
parseGpx :: LBS.ByteString -> Either String Track
parseGpx bytes = do
  doc <- either (Left . showParseError) Right $ Xml.parseLBS Xml.def bytes
  let root = Cursor.fromDocument doc
  trk <-
    maybe (Left "gpx: <trk> 要素が見つからない") Right $
      listToMaybe $
        root $/ Cursor.laxElement "trk"
  segments <- traverse parseSegment $ trk $/ Cursor.laxElement "trkseg"
  let nonEmpty = filter (not . null) segments
  start <- trackStart trk nonEmpty
  pure $
    Track
      { trkName = firstChildText "name" trk,
        trkStart = start,
        trkSegments = nonEmpty
      }

showParseError :: SomeException -> String
showParseError e = "gpx: XML としてパースできない: " <> show e

-- | <trk> 直下の <time> を開始時刻とする。無ければ最初のトラックポイントの時刻。
trackStart :: Cursor -> [[TrackPoint]] -> Either String UTCTime
trackStart trk segments =
  case listToMaybe (trk $/ Cursor.laxElement "time" &/ Cursor.content) of
    Just raw -> parseTime raw
    Nothing ->
      maybe (Left "gpx: トラックポイントが1点も無く開始時刻を決められない") (Right . tpTime) $
        listToMaybe (concat segments)

parseSegment :: Cursor -> Either String [TrackPoint]
parseSegment seg = traverse parsePoint $ seg $/ Cursor.laxElement "trkpt"

parsePoint :: Cursor -> Either String TrackPoint
parsePoint c = do
  lat <- requiredAttrDouble "lat" c
  lon <- requiredAttrDouble "lon" c
  raw <-
    maybe (Left "gpx: <trkpt> に <time> が無い") Right $
      listToMaybe (c $/ Cursor.laxElement "time" &/ Cursor.content)
  time <- parseTime raw
  pure $
    TrackPoint
      { tpTime = time,
        tpLat = lat,
        tpLon = lon,
        tpEle = childDouble "ele" c
      }

-- | 2025-11-26T06:55:38Z 形式。
parseTime :: Text -> Either String UTCTime
parseTime raw =
  let s = Text.unpack $ Text.strip raw
   in maybe (Left $ "gpx: 時刻をパースできない: " <> s) Right $ iso8601ParseM s

requiredAttrDouble :: Xml.Name -> Cursor -> Either String Double
requiredAttrDouble name c =
  case listToMaybe (Cursor.attribute name c) of
    Nothing -> Left $ "gpx: 属性 " <> show name <> " が無い"
    Just raw -> case readDouble raw of
      Nothing -> Left $ "gpx: 属性 " <> show name <> " が数値でない: " <> Text.unpack raw
      Just d -> Right d

childDouble :: Text -> Cursor -> Maybe Double
childDouble name c =
  listToMaybe (c $/ Cursor.laxElement name &/ Cursor.content) >>= readDouble

firstChildText :: Text -> Cursor -> Text
firstChildText name c =
  Text.strip $ Text.concat $ c $/ Cursor.laxElement name &/ Cursor.content

readDouble :: Text -> Maybe Double
readDouble = readMaybe . Text.unpack . Text.strip
