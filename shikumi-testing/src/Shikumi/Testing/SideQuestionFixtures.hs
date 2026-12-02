{-# LANGUAGE DataKinds #-}

-- | Offline fixtures for side-question optimizers. Each ticket's text encodes
-- its hidden facts (@case-\<seed\>-\<n\> urgent=yes@), and every stub answer is a
-- pure function of that text, so runs are deterministic.
module Shikumi.Testing.SideQuestionFixtures
  ( SideFixture (..),
    sideQuestionExamples,
    expectedAssessment,
    ticketFacts,
    fixtureEvidence,
    sideFixtureResponder,
    sideFixtureJSONResponder,
    outageQuestion,
    noiseQuestion,
  )
where

import Baikai (Context, Options, Response, ResponseFormat (..))
import Control.Lens ((^.))
import Data.Aeson (Value (..), encode, toJSON)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KM
import Data.Bits (shiftR, xor)
import Data.ByteString.Lazy qualified as BL
import Data.Char (isAlphaNum, ord)
import Data.Generics.Labels ()
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8)
import Data.Vector qualified as V
import Data.Word (Word64)
import Shikumi.Decision
import Shikumi.Decision.Side (SideQuestion (..))
import Shikumi.Schema (field)
import Shikumi.Testing.DecisionFixtures (Assessment (..), Category (..), Ticket (..))
import Shikumi.Testing.Response (evidenceJSONResponse)
import Shikumi.Testing.SystemOne (requestJudgmentNames, systemOneSideResponder)

-- | How the stub model answers @urgent@.
data SideFixture
  = -- | Uninformative: a probability between 0.45 and 0.55. The side question
    -- @mentions_outage@ is right nine times in ten.
    Planted
  | -- | Ranks well but is cut off wrongly: 0.35 for yes, 0.15 for no.
    WrongCutoff
  | -- | Already right: 0.8 for yes, 0.2 for no.
    AlreadyRight
  deriving stock (Eq, Show)

-- | @n@ tickets with their hidden urgency, drawn from @seed@.
sideQuestionExamples :: Int -> Int -> [(Ticket, Bool)]
sideQuestionExamples seed n =
  [ (Ticket (field (ident <> " urgent=" <> if label then "yes" else "no")), label)
  | k <- [1 .. n],
    let ident = "case-" <> T.pack (show seed) <> "-" <> T.pack (show k)
        label = unit ident "label" < 0.5
  ]

-- | The output the metric expects: the urgency, with severity and category the
-- stub always gets right.
expectedAssessment :: Bool -> Assessment
expectedAssessment label =
  Assessment
    (field (Noul label (if label then 1 else 0) 1))
    (field (Score 1 1 (V.fromList [0, 1, 0]) Nothing))
    (field (Choice Technical (Map.fromList [("billing", 0), ("technical", 1)]) Nothing))

-- | The ticket identifier and hidden urgency found in a request's text.
ticketFacts :: Text -> Maybe (Text, Bool)
ticketFacts blob =
  let (_, rest) = T.breakOn "case-" blob
      ident = T.takeWhile (\c -> isAlphaNum c || c == '-') rest
   in if T.null ident then Nothing else Just (ident, " urgent=yes" `T.isPrefixOf` T.drop (T.length ident) rest)

-- | The stub's evidence for the named questions about the ticket in @blob@.
fixtureEvidence :: SideFixture -> [Text] -> Text -> [(Text, FieldEvidence)]
fixtureEvidence kind names blob = [(n, answer n) | n <- names]
  where
    (ident, label) = maybe ("", False) id (ticketFacts blob)
    noul = FieldNoul . NoulEvidence
    answer = \case
      "urgent" -> noul $ case kind of
        Planted -> 0.45 + 0.1 * unit ident "urgent"
        WrongCutoff -> if label then 0.35 else 0.15
        AlreadyRight -> if label then 0.8 else 0.2
      "severity" -> FieldScore (ScoreEvidence (V.fromList [0.1, 0.8, 0.1]) Nothing)
      "category" -> FieldChoice (ChoiceEvidence (Map.fromList [("billing", 0.3), ("technical", 0.7)]) Nothing)
      "mentions_outage" -> noul (if label == (unit ident "outage" < 0.9) then 0.9 else 0.1)
      other -> noul (0.05 + 0.9 * unit ident other)

-- | A judgment-only responder for 'Shikumi.Testing.StubLLM.runStubRequestLLM'.
sideFixtureResponder :: SideFixture -> Context -> Options -> Response
sideFixtureResponder kind = systemOneSideResponder (\names state -> fixtureEvidence kind names (render state))

-- | A generative responder replying with JSON evidence for every property of
-- the request's response schema (a routed native request), or for the
-- judgments it asks otherwise.
sideFixtureJSONResponder :: SideFixture -> Context -> Options -> Response
sideFixtureJSONResponder kind ctx opts =
  evidenceJSONResponse [(k, payload e) | (k, e) <- fixtureEvidence kind names (render (toJSON ctx))]
  where
    names = case opts ^. #responseFormat of
      Just (JsonSchema format)
        | Object root <- format ^. #schema,
          Just (Object props) <- KM.lookup "properties" root ->
            map Key.toText (KM.keys props)
      _ -> requestJudgmentNames opts
    payload = \case
      FieldNoul e -> toJSON e
      FieldChoice (ChoiceEvidence ps _) -> toJSON (ChoiceEvidence ps (Just 0.8))
      FieldScore (ScoreEvidence ps _) -> toJSON (ScoreEvidence ps (Just 0.8))

-- | The helpful question.
outageQuestion :: SideQuestion
outageQuestion = SideQuestion "mentions_outage" "Does the ticket report a service outage?" Nothing Nothing

-- | A question unrelated to urgency.
noiseQuestion :: SideQuestion
noiseQuestion = SideQuestion "noise" "Is the ticket written in a formal tone?" Nothing Nothing

render :: Value -> Text
render = decodeUtf8 . BL.toStrict . encode

-- | A uniform in [0, 1) from a ticket and a salt: FNV-1a, then the SplitMix64
-- finalizer.
unit :: Text -> Text -> Double
unit ident salt = fromIntegral (mix (T.foldl' step 14695981039346656037 (ident <> "/" <> salt)) `shiftR` 11) / 9007199254740992
  where
    step h c = (h `xor` fromIntegral (ord c)) * 1099511628211
    mix :: Word64 -> Word64
    mix z0 =
      let z1 = (z0 `xor` (z0 `shiftR` 30)) * 0xbf58476d1ce4e5b9
          z2 = (z1 `xor` (z1 `shiftR` 27)) * 0x94d049bb133111eb
       in z2 `xor` (z2 `shiftR` 31)
