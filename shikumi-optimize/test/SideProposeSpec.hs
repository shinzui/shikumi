{-# LANGUAGE DataKinds #-}

module SideProposeSpec (tests) where

import Data.Aeson (Value (..), object, (.=))
import Data.Text (Text)
import Data.Text qualified as T
import Effectful (runEff)
import Effectful.Error.Static (runErrorNoCallStack)
import Shikumi.Decision (judgmentField)
import Shikumi.Decision.Side (SideQuestion (..), validateSideQuestions)
import Shikumi.Error (ShikumiError)
import Shikumi.Optimize.SideQuestions.Engine (ExampleRow (..), FieldRow (..))
import Shikumi.Optimize.SideQuestions.Propose
import Shikumi.Program (Program (Predict), emptyParams, nodeDecisionFieldsIndexed, runProgram)
import Shikumi.Schema (field)
import Shikumi.Testing.DecisionFixtures (assessmentSig)
import Shikumi.Testing.Response (mkTextResponse)
import Shikumi.Testing.StubLLM (runStubLLM)
import Test.Tasty
import Test.Tasty.HUnit

proposal :: Text -> Text -> ProposedQuestion
proposal n q = ProposedQuestion (field n) (field q) (field "") (field "") (field "a factor")

reserved :: [Text]
reserved = ["urgent", "severity", "category"]

positionOf :: Text -> Text -> Int
positionOf needle haystack = T.length (fst (T.breakOn needle haystack))

tests :: TestTree
tests =
  testGroup
    "SidePropose"
    [ testCase "the proposer decodes a scripted JSON reply" $ do
        let reply =
              "{\"factors\": \"outage\", \"mistakes\": \"misses outages\", \"questions\": [{\"name\": \"mentions_outage\", \"question\": \"Does the `ticket` report an outage?\", \"yesMeans\": \"\", \"noMeans\": \"\", \"targets\": \"outage\"}]}"
            input = ProposeIn (field "task") (field "question") (field "None yet.") (field "[]") 10
        result <- runEff . runErrorNoCallStack @ShikumiError . runStubLLM (const (mkTextResponse reply)) $ runProgram sideQuestionProposer input
        result @?= Right (ProposeOut (field "outage") (field "misses outages") [ProposedQuestion (field "mentions_outage") (field "Does the `ticket` report an outage?") (field "") (field "") (field "outage")]),
      testCase "cleaning turns a hostile list into a valid, capped, ordered one" $ do
        let hostile =
              [ proposal "Mentions \"Outage\" Now!" "Does the `ticket` report an outage?",
                proposal "blank" "   ",
                proposal "copy" "Does the `ticket` report an outage?",
                proposal "urgent" "Is a customer blocked?",
                proposal "9lives" "Does the `ticket` name a product?",
                proposal "" "Is the tone angry, rude or upset?"
              ]
                ++ [proposal "extra" ("Extra question number " <> T.pack (show k) <> "?") | k <- [1 .. 50 :: Int]]
            cleaned = cleanQuestions 10 reserved hostile
            names = [n | SideQuestion n _ _ _ <- cleaned]
        validateSideQuestions reserved cleaned @?= Right ()
        length cleaned @?= 10
        take 7 names @?= ["mentions_outage_now", "urgent_2", "q_9lives", "is_the_tone_angry_rude_or_upset", "extra", "extra_2", "extra_3"]
        [i | SideQuestion _ i _ _ <- take 2 cleaned] @?= ["Does the `ticket` report an outage?", "Is a customer blocked?"]
        let long = cleanQuestions 3 reserved [ProposedQuestion (field (T.replicate 80 "x")) (field (T.replicate 900 "q")) (field (T.replicate 400 "y")) (field " ") (field "")]
        case long of
          [SideQuestion n i y no] -> do
            T.length n @?= 40
            T.length i @?= 500
            fmap T.length y @?= Just 300
            no @?= Nothing
          other -> assertFailure (show other),
      testCase "rendering one and three decision outputs" $ do
        let js = case filter (not . null) (nodeDecisionFieldsIndexed (Predict assessmentSig emptyParams)) of
              x : _ -> x
              [] -> []
            urgent = [j | j <- js, judgmentField j == "urgent"]
            one = renderQuestion urgent
            three = renderQuestion js
        mapM_ (\k -> assertBool (T.unpack k) (k `T.isInfixOf` one)) ["\"question\"", "\"answer_type\": \"yes/no\"", "\"answer_options\""]
        mapM_ (\k -> assertBool (T.unpack k) (k `T.isInfixOf` three)) ["\"urgent\"", "\"severity\"", "\"category\"", "pick one option", "position on an ordered scale, lowest first", "Several questions"]
        renderQuestionsSoFar [] [] @?= "None yet."
        let soFar = renderQuestionsSoFar [SideQuestion "mentions_outage" "Outage?" (Just "an outage") Nothing] [3.14159]
        mapM_ (\k -> assertBool (T.unpack k) (k `T.isInfixOf` soFar)) ["\"name\": \"mentions_outage\"", "\"weight\": 3.142", "\"yes_means\": \"an outage\""]
        assertBool "no_means omitted" (not ("no_means" `T.isInfixOf` soFar))
        renderTask (object ["instructions" .= ("Assess." :: Text), "input_fields" .= ("1. `ticket`" :: Text)]) @?= "Task description: Assess.\n\nInput fields:\n1. `ticket`",
      testCase "examples render worst first with the per-output keys" $ do
        let row s ident = ExampleRow (object ["ticket" .= (ident <> T.replicate 5000 "z")]) [FieldRow "urgent" (Bool True) (Number 0.5) (Number 0.9)] [("mentions_outage", 0.9)] s
            single = renderExamples [row 1 "good", row 0 "bad"]
        assertBool "worst first" (positionOf "bad" single < positionOf "good" single)
        mapM_ (\k -> assertBool (T.unpack k) (k `T.isInfixOf` single)) ["\"item\"", "\"correct_answer\"", "\"reader_answer\"", "\"answers_to_your_questions\"", "\"final_answer\"", "\"score\""]
        assertBool "item strings truncated" (not (T.replicate 4001 "z" `T.isInfixOf` single))
        let several = renderExamples [ExampleRow Null [FieldRow "urgent" (Bool True) (Number 0.5) (Number 0.9), FieldRow "category" (String "billing") Null Null] [] 0.5]
        mapM_ (\k -> assertBool (T.unpack k) (k `T.isInfixOf` several)) ["\"their_questions\"", "\"urgent\"", "\"category\"", "\"answers_to_your_questions\"", "\"score\""]
        assertBool "no single-output keys" (not ("\"final_answer\": 0.9,\n    \"item\"" `T.isInfixOf` several))
    ]
