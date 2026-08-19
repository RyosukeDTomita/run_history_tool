{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wunused-imports #-}

-- | GPX を Grafana 向けのフラットな JSON に変換する CLI。
--
-- GPX の取得自体はこのツールの担当ではない。Runkeeper のログインは ASICS ID の
-- bot 対策で自動化できないため、ブラウザで落とした .gpx をここに food する。
--
-- 実行: runghc Main.hs --help
module Main (main) where

import Control.Monad (forM)
import Data.ByteString.Lazy qualified as LBS
import Data.List qualified as List
import Data.Text qualified as Text
import Options.Applicative
import Runkeeper.Gpx (parseGpx)
import Runkeeper.Metrics (summarize, toSamples)
import Runkeeper.Model
  ( ActivityId (..),
    SampleOptions (..),
    Track,
    defaultSampleOptions,
  )
import Runkeeper.Output (Format (..), encodeSamples, encodeSummaries, parseFormat)
import Runkeeper.Url (parseActivityRef)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, listDirectory)
import System.Exit (exitFailure)
import System.FilePath (takeBaseName, takeExtension, (</>))
import System.IO (hPutStrLn, stderr)

---------------------------------------------------------------------------
-- オプション
---------------------------------------------------------------------------

data Options = Options
  { -- | 変換する .gpx ファイル、またはそれを含むディレクトリ。
    optInputs :: [FilePath],
    -- | activity_id の明示指定。省略時はファイル名から決める。
    optActivityId :: Maybe String,
    optFormat :: Format,
    optOutput :: Maybe FilePath,
    optSummary :: Bool,
    -- | 指定するとアクティビティごとに1ファイルずつ書き出す。
    optSplitDir :: Maybe FilePath,
    optSampleOptions :: SampleOptions
  }

optionsParser :: Parser Options
optionsParser =
  Options
    <$> some
      ( strArgument
          ( metavar "GPX..."
              <> help ".gpx ファイル、またはそれを含むディレクトリ"
          )
      )
    <*> optional
      ( strOption
          ( long "activity-id"
              <> metavar "ID|URL"
              <> help
                "出力に載せる activity_id。Runkeeper の URL を渡すと ID を抜き出す。\
                \省略時はファイル名(拡張子なし)を使う"
          )
      )
    <*> option
      (eitherReader parseFormat)
      ( long "format"
          <> metavar "json|ndjson"
          <> value FormatJson
          <> showDefaultWith (const "json")
          <> help "出力形式。複数アクティビティを1ファイルにまとめるなら ndjson"
      )
    <*> optional
      ( strOption
          ( long "output"
              <> short 'o'
              <> metavar "FILE"
              <> help "出力先。省略すると標準出力"
          )
      )
    <*> switch
      ( long "summary"
          <> help "トラックポイントではなく、1アクティビティ1行の集計を出す"
      )
    <*> optional
      ( strOption
          ( long "split-dir"
              <> metavar "DIR"
              <> help
                "アクティビティごとに <activity_id> 名のファイルを DIR に書き出す。\
                \1本あたりが小さくなるので Grafana から引くのに向く"
          )
      )
    <*> sampleOptionsParser

sampleOptionsParser :: Parser SampleOptions
sampleOptionsParser =
  SampleOptions
    <$> option
      auto
      ( long "smooth"
          <> metavar "SEC"
          <> value (soSmoothWindowS defaultSampleOptions)
          <> showDefault
          <> help "速度平滑化の窓幅(秒)。0 で平滑化しない"
      )
    <*> fmap
      toMaxSpeed
      ( option
          auto
          ( long "max-speed"
              <> metavar "MPS"
              <> value (maybe 0 id (soMaxSpeedMps defaultSampleOptions))
              <> showDefault
              <> help "この速度(m/s)を超える点を GPS ノイズとみなし累積距離から除く。0 で無効"
          )
      )
  where
    toMaxSpeed :: Double -> Maybe Double
    toMaxSpeed v = if v > 0 then Just v else Nothing

main :: IO ()
main = do
  options <-
    execParser $
      info
        (optionsParser <**> helper)
        ( fullDesc
            <> progDesc "Runkeeper の GPX を Grafana 向けのフラットな JSON にする"
            <> header "runkeeper-cli - gpx to json for grafana"
        )
  run options

---------------------------------------------------------------------------
-- 実行
---------------------------------------------------------------------------

run :: Options -> IO ()
run options = do
  files <- fmap concat $ traverse expandInput (optInputs options)
  case files of
    [] -> die ".gpx ファイルが1つも見つからない"
    _ -> pure ()
  explicit <- traverse resolveActivityId (optActivityId options)
  tracks <- forM files $ \path -> do
    raw <- LBS.readFile path
    track <- orDie (\err -> "[" <> path <> "] " <> err) (parseGpx raw)
    -- 明示指定が無ければファイル名を識別子にする。
    -- Runkeeper が落とす GPX は 2025-11-26-155538.gpx のように一意な名前になっている。
    let activityId = maybe (ActivityId (Text.pack (takeBaseName path))) id explicit
    pure (Just activityId, track)
  case optSplitDir options of
    Just directory -> emitSplit options directory tracks
    Nothing -> emit options tracks
  hPutStrLn stderr $ show (length files) <> " 件のアクティビティを変換した。"

-- | ディレクトリなら中の .gpx を集める。ファイルならそのまま。
expandInput :: FilePath -> IO [FilePath]
expandInput path = do
  isDirectory <- doesDirectoryExist path
  if not isDirectory
    then pure [path]
    else do
      entries <- listDirectory path
      pure $ List.sort [path </> e | e <- entries, isGpx e]
  where
    isGpx name = Text.toLower (Text.pack (takeExtension name)) == ".gpx"

-- | --activity-id は裸の ID でも Runkeeper の URL でも受ける。
resolveActivityId :: String -> IO ActivityId
resolveActivityId raw
  | "http" `List.isPrefixOf` raw =
      fmap snd $ orDie id $ parseActivityRef (Text.pack raw)
  | otherwise = pure $ ActivityId (Text.pack raw)

-- | アクティビティごとに1ファイルずつ書き出す。
--
-- 全部を1ファイルにすると数十MBになり、Grafana が毎クエリで読むには重すぎる。
-- 分割しておけば、ダッシュボード変数で選んだ1本だけを引ける。
emitSplit :: Options -> FilePath -> [(Maybe ActivityId, Track)] -> IO ()
emitSplit options directory tracks = do
  createDirectoryIfMissing True directory
  mapM_ writeOne tracks
  hPutStrLn stderr $ "分割して書き出した: " <> directory
  where
    extension = case optFormat options of
      FormatJson -> ".json"
      FormatNdjson -> ".ndjson"

    writeOne (activityId, track) = do
      let name = maybe "unknown" (Text.unpack . unActivityId) activityId
          samples = toSamples (optSampleOptions options) activityId track
          body
            | optSummary options =
                encodeSummaries (optFormat options) [summarize activityId track samples]
            | otherwise = encodeSamples (optFormat options) samples
      LBS.writeFile (directory </> name <> extension) body

emit :: Options -> [(Maybe ActivityId, Track)] -> IO ()
emit options tracks = write encoded
  where
    prepared =
      [ (activityId, track, toSamples (optSampleOptions options) activityId track)
      | (activityId, track) <- tracks
      ]

    encoded
      | optSummary options =
          encodeSummaries (optFormat options) $
            map (\(activityId, track, samples) -> summarize activityId track samples) prepared
      | otherwise =
          encodeSamples (optFormat options) $
            concatMap (\(_, _, samples) -> samples) prepared

    write body = case optOutput options of
      Nothing -> LBS.putStr body
      Just path -> do
        LBS.writeFile path body
        hPutStrLn stderr $ "書き出した: " <> path

orDie :: (String -> String) -> Either String a -> IO a
orDie _ (Right ok) = pure ok
orDie decorate (Left err) = die (decorate err)

die :: String -> IO a
die message = do
  hPutStrLn stderr message
  exitFailure
