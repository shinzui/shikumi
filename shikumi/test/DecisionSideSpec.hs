module DecisionSideSpec (tests) where

import Data.Aeson (Value (..), eitherDecode, encode, toJSON)
import Data.Aeson.KeyMap qualified as KM
import Data.Either (isLeft)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Vector qualified as V
import Shikumi.Decision
import Shikumi.Decision.Setting
import Shikumi.Decision.Side
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

noul :: Judgment
noul = Judgment "urgent" Nothing (JudgeBoolean Nothing Nothing)

score :: Judgment
score = Judgment "severity" Nothing (JudgeOrdered [toJSON ("Minor" :: Text), toJSON ("Disruptive" :: Text), toJSON ("Blocking" :: Text)])

choice :: Judgment
choice = Judgment "category" Nothing (JudgeChoice [("billing", Nothing), ("technical", Nothing), ("other", Nothing)])

near :: Double -> Double -> Double -> Bool
near tol a b = abs (a - b) <= tol

expectRight :: (Show e) => Either e a -> IO a
expectRight = either (\e -> assertFailure (show e) >> error "unreachable") pure

rejects :: Text -> Either Text () -> IO ()
rejects needle result = case result of
  Left msg -> assertBool (T.unpack ("message names " <> needle <> ": " <> msg)) (needle `T.isInfixOf` msg)
  Right () -> assertFailure ("expected rejection naming " <> T.unpack needle)

loginQuestion :: SideQuestion
loginQuestion = SideQuestion "cannot_log_in" "Does the ticket say that customers cannot log in?" (Just "Login is blocked") Nothing

tests :: TestTree
tests =
  testGroup
    "DecisionSide"
    [ testCase "identity combiner reproduces the model answer" $ do
        CorrectedNoul p <- expectRight (applyCombiner noul (identityCombiner noul 2) (FieldNoul (NoulEvidence 0.4)) [0.9, 0.1])
        assertBool "noul" (near 1e-9 p 0.4)
        let ps = Map.fromList [("billing", 0.2), ("technical", 0.5), ("other", 0.2)]
        CorrectedChoice cs <- expectRight (applyCombiner choice (identityCombiner choice 1) (FieldChoice (ChoiceEvidence ps Nothing)) [0.3])
        map fst cs @?= ["billing", "technical", "other"]
        assertBool "renormalized" (and (zipWith (near 1e-9) (map snd cs) [0.2 / 0.9, 0.5 / 0.9, 0.2 / 0.9]))
        CorrectedScore v <- expectRight (applyCombiner score (identityCombiner score 0) (FieldScore (ScoreEvidence (V.fromList [0.1, 0.3, 0.6]) Nothing)) [])
        assertBool "expected level" (near 1e-9 v 1.5),
      testCase "noul combiner worked example" $ do
        CorrectedNoul p <- expectRight (applyCombiner noul (NoulCombiner 1 [4] 0) (FieldNoul (NoulEvidence 0.4)) [0.95])
        let expected = 1 / (1 + exp (negate (log (0.4 / 0.6) + 3.8)))
        assertBool (show p) (near 1e-12 p expected)
        assertBool "about 0.9675" (near 1e-4 p 0.9675),
      testCase "choice combiner is a softmax over rows" $ do
        let rows = [ChoiceRow "billing" [1, 0, 0] [0] 0, ChoiceRow "technical" [0, 1, 0] [-3] 0, ChoiceRow "other" [0, 0, 1] [2] 0]
            ps = Map.fromList [("billing", 0.3), ("technical", 0.5), ("other", 0.2)]
        CorrectedChoice cs <- expectRight (applyCombiner choice (ChoiceCombiner rows) (FieldChoice (ChoiceEvidence ps Nothing)) [1])
        let zs = [log 0.3, log 0.5 - 3, log 0.2 + 2]
            total = sum (map exp zs)
        assertBool (show cs) (and (zipWith (near 1e-9) (map snd cs) [exp z / total | z <- zs]))
        assertBool "sums to one" (near 1e-12 (sum (map snd cs)) 1),
      testCase "score knots land exactly on the target cuts" $ do
        let c = ScoreCombiner 1 [] 0 [(0.8, 0.5), (1.2, 1.5)]
            at v = do
              let total = 1
                  -- Two-level mixtures whose expected index is exactly v.
                  ev = FieldScore (ScoreEvidence (V.fromList [1 - v / 2, 0, v / 2]) Nothing)
              CorrectedScore out <- expectRight (applyCombiner score c ev [])
              pure (out / total)
        a <- at 0.8
        b <- at 1.2
        mid <- at 1.0
        lowTail <- at 0.4
        highTail <- at 1.6
        assertBool (show a) (near 1e-12 a 0.5)
        assertBool (show b) (near 1e-12 b 1.5)
        assertBool (show mid) (near 1e-12 mid 1.0)
        assertBool (show lowTail) (near 1e-12 lowTail 0.1)
        assertBool (show highTail) (near 1e-12 highTail 1.9),
      testCase "score value is clipped to the scale" $ do
        CorrectedScore v <- expectRight (applyCombiner score (ScoreCombiner 1 [5] 0 []) (FieldScore (ScoreEvidence (V.fromList [0, 0, 1]) Nothing)) [1])
        v @?= 2,
      testCase "original features follow the documented rules" $ do
        originalFeatures noul (FieldNoul (NoulEvidence 0)) @?= Right [log (featureEpsilon / (1 - featureEpsilon))]
        fs <- expectRight (originalFeatures choice (FieldChoice (ChoiceEvidence (Map.fromList [("billing", 0), ("technical", 1), ("other", 0.5)]) Nothing)))
        fs @?= [log featureEpsilon, 0, log 0.5]
        assertBool "missing label" (isLeft (originalFeatures choice (FieldChoice (ChoiceEvidence (Map.fromList [("billing", 1)]) Nothing))))
        assertBool "kind mismatch" (isLeft (originalFeatures noul (FieldScore (ScoreEvidence (V.fromList [1, 0]) Nothing)))),
      testCase "side weights, keeping questions and the identity" $ do
        combinerSideWeights (NoulCombiner 1 [0, 2, -1] 0) @?= [0, 2, -1]
        combinerSideWeights (ChoiceCombiner [ChoiceRow "a" [1] [0, -3] 0, ChoiceRow "b" [1] [2, 1] 0]) @?= [2, 3]
        keepSideQuestions [0, 2] (NoulCombiner 1 [5, 6, 7] 0) @?= NoulCombiner 1 [5, 7] 0
        keepSideQuestions [1] (ScoreCombiner 1 [5, 6] 0 []) @?= ScoreCombiner 1 [6] 0 [],
      testCase "side question validation names the offending question" $ do
        validateSideQuestions ["urgent"] [loginQuestion] @?= Right ()
        rejects "Bad" (validateSideQuestions [] [loginQuestion {name = "Bad"}])
        rejects "x1234567890123456789012345678901234567890" (validateSideQuestions [] [loginQuestion {name = "x1234567890123456789012345678901234567890"}])
        rejects "cannot_log_in" (validateSideQuestions [] [loginQuestion, loginQuestion])
        rejects "urgent" (validateSideQuestions ["urgent"] [loginQuestion {name = "urgent"}])
        rejects "cannot_log_in" (validateSideQuestions [] [loginQuestion {instructions = "  "}])
        rejects "at most 32" (validateSideQuestions [] [loginQuestion {name = "q" <> T.pack (show k)} | k <- [1 .. 33 :: Int]]),
      testCase "combiner validation names the field" $ do
        validateCombiner noul 1 (NoulCombiner 1 [4] 0) @?= Right ()
        rejects "urgent" (validateCombiner noul 2 (NoulCombiner 1 [4] 0))
        rejects "urgent" (validateCombiner noul 1 (ScoreCombiner 1 [4] 0 []))
        rejects "urgent" (validateCombiner noul 1 (NoulCombiner (0 / 0) [4] 0))
        rejects "category" (validateCombiner choice 0 (ChoiceCombiner [ChoiceRow "technical" [1, 0, 0] [] 0, ChoiceRow "billing" [0, 1, 0] [] 0, ChoiceRow "other" [0, 0, 1] [] 0]))
        rejects "category" (validateCombiner choice 0 (ChoiceCombiner [ChoiceRow "billing" [1] [] 0, ChoiceRow "technical" [0, 1, 0] [] 0, ChoiceRow "other" [0, 0, 1] [] 0]))
        validateCombiner score 0 (ScoreCombiner 1 [] 0 [(0.8, 0.5), (1.2, 1.5)]) @?= Right ()
        rejects "severity" (validateCombiner score 0 (ScoreCombiner 1 [] 0 [(0.8, 0.5)]))
        rejects "severity" (validateCombiner score 0 (ScoreCombiner 1 [] 0 [(1.2, 0.5), (0.8, 1.5)])),
      testCase "corrected derivation applies settings on top" $ do
        Object o <- expectRight (deriveFieldCorrected noul (Just (NoulSetting 0.99)) (CorrectedNoul 0.97) (FieldNoul (NoulEvidence 0.4)))
        KM.lookup "noul" o @?= Just (toJSON (0.97 :: Double))
        KM.lookup "x-shikumi-derived" o @?= Just (toJSON (deriveNoul 0.99 (NoulEvidence 0.97)))
        Object c <- expectRight (deriveFieldCorrected choice Nothing (CorrectedChoice [("billing", 0.1), ("technical", 0.7), ("other", 0.2)]) (FieldChoice (ChoiceEvidence (Map.fromList [("billing", 0.6), ("technical", 0.3), ("other", 0.1)]) (Just 0.9))))
        KM.lookup "x-shikumi-derived" c @?= Just (String "technical")
        case KM.lookup "confidence" c of
          Just v -> v @?= toJSON ((0.7 - 1 / 3) / (1 - 1 / 3) :: Double)
          Nothing -> assertFailure "confidence"
        let raw = ScoreEvidence (V.fromList [0.6, 0.3, 0.1]) (Just 0.4)
        Object s <- expectRight (deriveFieldCorrected score (Just (ScoreSetting [0.5, 1.6])) (CorrectedScore 1.7) (FieldScore raw))
        KM.lookup "x-shikumi-derived" s @?= Just (toJSON (1.7 :: Double, 2 :: Int))
        KM.delete "x-shikumi-derived" s @?= (case toJSON raw of Object r -> r; _ -> KM.empty),
      testCase "every type round-trips through JSON" $ do
        eitherDecode (encode loginQuestion) @?= Right loginQuestion
        encode (SideQuestion "q" "Ask?" Nothing Nothing) @?= "{\"instructions\":\"Ask?\",\"name\":\"q\"}"
        let cs =
              [ NoulCombiner 1 [4, 0] (-0.5),
                ChoiceCombiner [ChoiceRow "billing" [1, 0] [0.5] 0, ChoiceRow "technical" [0, 1] [-0.5] 0.25],
                ScoreCombiner 0.8 [1] 0.1 [(0.8, 0.5), (1.2, 1.5)]
              ]
        mapM_ (\c -> eitherDecode (encode c) @?= Right c) cs
    ]
