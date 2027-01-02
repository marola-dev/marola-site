module Main (main) where

import Data.Aeson (Value (..), eitherDecode, (.:))
import Data.Aeson.Types (parseEither)
import Data.Text qualified as T
import Data.Time (fromGregorian)
import Marola.Tools.Alerts qualified as Alerts
import Marola.Tools.DesignCheck qualified as DesignCheck
import Marola.Tools.ElmFixtures (elmString)
import Marola.Tools.JsCheck (Entry (..), check, parse)
import Marola.Tools.Platforms qualified as Platforms
import Marola.Tools.Water qualified as Water
import Test.Hspec

main :: IO ()
main = hspec $ do
  describe "water-refresh" $ do
    let checkDate feed snapshot = do
          source <- eitherDecode feed
          old <- eitherDecode snapshot
          parseEither (Water.update (fromGregorian 2027 1 2) source) old >>= parseEither (.: "sampled_on")
    it "uses the classified IMA date even when a suspended point is newer" $
      checkDate
        "[{\"PONTO_NOME\":\"P\",\"LATITUDE\":\"-27\",\"LONGITUDE\":\"-48\",\"ULTIMA_COLETA\":\"2026-12-28\",\"CONDICAO\":\"IMPR\\u00d3PRIO\"},{\"PONTO_NOME\":\"Q\",\"LATITUDE\":\"-28\",\"LONGITUDE\":\"-48\",\"ULTIMA_COLETA\":\"2026-12-29\",\"CONDICAO\":\"SUSPENSO\"}]"
        "{\"area\":\"floripa\",\"points\":[{\"point\":\"P\",\"lat\":-27,\"lon\":-48,\"sampled_on\":\"2026-12-16\"},{\"point\":\"Q\",\"lat\":-28,\"lon\":-48,\"sampled_on\":\"2026-12-16\"}]}"
        `shouldBe` Right (String "2026-12-28")
    it "ignores the announced but unpublished IAT slot" $
      checkDate
        "{\"features\":[{\"attributes\":{\"cod\":\"P\",\"b3\":\"Pr\\u00f3prio\",\"b3_data\":1798772400000,\"b4_data\":1799377200000,\"situacao_atual\":\"Pr\\u00f3prio\"}}]}"
        "{\"area\":\"parana\",\"points\":[{\"point\":\"P\",\"sampled_on\":\"2026-12-18\"}]}"
        `shouldBe` Right (String "2027-01-01")
  describe "design-check" $
    it "fails each rule on its bad fixture and passes the good pair" $
      DesignCheck.selfTest `shouldReturn` True
  describe "alerts" $
    it "parses a bulletin, joins the region table and round-trips the snapshot" $
      Alerts.selfTest `shouldReturn` True
  describe "platforms" $
    it "parses the ANP CSV, extracts the update date and round-trips the snapshot" $
      Platforms.selfTest `shouldReturn` True
  describe "elm-fixtures" $ do
    it "escapes what an Elm string literal cannot hold" $
      elmString "a\"b\\c\nd\te\r\x01" `shouldBe` "\"a\\\"b\\\\c\\nd\\te\\r\\u{0001}\""
    it "keeps every other character as it is" $
      elmString "Itapuã — ok" `shouldBe` "\"Itapuã — ok\""
  describe "js-check" $ do
    let entries = [Entry "front/ports.js" "the ports Elm needs", Entry "front/public/vendor/" "vendored MapLibre and PMTiles"]
    it "passes listed files and vendored folders" $
      check entries ["front/ports.js", "front/public/vendor/maplibre/maplibre-gl.mjs", "README.md"] `shouldBe` []
    it "fails a JavaScript file that is not listed" $
      check entries ["front/ports.js", "front/public/vendor/x.js", "scripts/new.mjs"] `shouldSatisfy` any (T.isInfixOf "not allowed: scripts/new.mjs")
    it "fails an entry that matches no file" $
      check entries ["front/public/vendor/x.js"] `shouldSatisfy` any (T.isInfixOf "unused entry: front/ports.js")
    it "refuses an entry with no reason" $
      parse "front/ports.js\t\n" `shouldSatisfy` either (const True) (const False)
    it "skips comments and blank lines" $
      parse "# why\n\nfront/ports.js\tthe ports Elm needs\n" `shouldBe` Right [Entry "front/ports.js" "the ports Elm needs"]
