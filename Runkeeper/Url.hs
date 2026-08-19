{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wunused-imports #-}

-- | Runkeeper の URL から ID を取り出す。
module Runkeeper.Url
  ( parseActivityRef,
    activityUrl,
  )
where

import Data.Char (isDigit)
import Data.Text (Text)
import Data.Text qualified as Text
import Runkeeper.Model (ActivityId (..), UserId (..))
import Text.Read (readMaybe)

-- | アクティビティの指定を受け取る。
--
-- 以下のどれでも受ける。
--
-- * https://runkeeper.com/user/3914514526/activity/2620121300?activityList=true&
-- * https://runkeeper.com/activity/2620121300
-- * 2620121300
parseActivityRef :: Text -> Either String (Maybe UserId, ActivityId)
parseActivityRef raw
  | Text.null trimmed = Left "アクティビティの指定が空"
  | Text.all isDigit trimmed = Right (Nothing, ActivityId trimmed)
  | otherwise = do
      activity <-
        maybe (Left $ "URL から activity ID を取り出せない: " <> Text.unpack raw) Right $
          segmentAfter "activity" parts
      let userId = segmentAfter "user" parts >>= toIntegerMaybe
      pure (fmap UserId userId, ActivityId activity)
  where
    trimmed = Text.strip raw
    -- クエリ文字列とフラグメントを落としてからパス要素に割る。
    parts =
      filter (not . Text.null) $
        Text.splitOn "/" $
          Text.takeWhile (\c -> c /= '?' && c /= '#') trimmed

-- | 与えられたキーの直後にあるパス要素のうち、数字だけのものを返す。
segmentAfter :: Text -> [Text] -> Maybe Text
segmentAfter key parts =
  case dropWhile (/= key) parts of
    (_ : value : _) | not (Text.null value) && Text.all isDigit value -> Just value
    _ -> Nothing

toIntegerMaybe :: Text -> Maybe Integer
toIntegerMaybe t = either (const Nothing) Just $ readInteger t

readInteger :: Text -> Either String Integer
readInteger t = case readMaybe (Text.unpack t) of
  Just n -> Right n
  Nothing -> Left $ "数値として読めない: " <> Text.unpack t

activityUrl :: UserId -> ActivityId -> Text
activityUrl (UserId u) (ActivityId a) =
  "https://runkeeper.com/user/" <> Text.pack (show u) <> "/activity/" <> a
