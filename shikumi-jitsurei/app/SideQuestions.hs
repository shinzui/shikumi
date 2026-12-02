{-# LANGUAGE DataKinds #-}

-- | Find side questions with a reflection model, fully offline.
--
-- The student asks a judgment-only model whether a ticket is urgent; on this
-- fixture the model's own answer is a coin flip. The optimizer shows a
-- reflection model (pinned to a second, generative model) the tickets the
-- student gets wrong; the scripted reflection model first proposes two useless
-- questions, then a helpful one. The returned program asks only the helpful
-- question and its held-out accuracy rises well above the student's.
module Main (main) where

import Baikai qualified
import Baikai.Models.Generated (openai_gpt_4o_mini)
import Control.Lens ((^.))
import Data.Aeson (Value (..))
import Data.Aeson.KeyMap qualified as KM
import Data.Generics.Labels ()
import Data.IORef (IORef, atomicModifyIORef', newIORef)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Effectful (Eff, IOE, liftIO, runEff, (:>))
import Effectful.Concurrent (runConcurrent)
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Error.Static (runErrorNoCallStack)
import Effectful.Prim (runPrim)
import Shikumi.Compile.Types (CompiledProgram (..))
import Shikumi.Decision (NoulWith (..))
import Shikumi.Decision.Side (SideQuestion (..))
import Shikumi.Effect.Time (runTime)
import Shikumi.Error (ShikumiError)
import Shikumi.Eval (Dataset, Metric, boolScore, dataset, example, predictionPrimary)
import Shikumi.LLM (LLM (..))
import Shikumi.Optimize.Execution (RunConfig (..), RunLimits (..), defaultRunConfig, runSearchSession)
import Shikumi.Optimize.SideQuestions
import Shikumi.Program (Program (Predict), emptyParams, runProgram)
import Shikumi.Routing (routeLLM, runRouting)
import Shikumi.Schema (unField)
import Shikumi.Testing.DecisionFixtures (Assessment (..), Ticket, assessmentSig)
import Shikumi.Testing.Response (mkTextResponse)
import Shikumi.Testing.SideQuestionFixtures (SideFixture (..), expectedAssessment, sideFixtureResponder, sideQuestionExamples)
import Shikumi.Testing.SystemOne (systemOneModel)
import Text.Printf (printf)

student :: Program Ticket Assessment
student = Predict assessmentSig emptyParams

isUrgent :: Assessment -> Bool
isUrgent (Assessment u _ _) = case unField u of Noul v _ _ -> v

metric :: Metric Assessment
metric expected predicted = boolScore (isUrgent expected == isUrgent (predictionPrimary predicted))

tickets :: Int -> Int -> Dataset Ticket Assessment
tickets seed n = dataset [example t (expectedAssessment l) | (t, l) <- sideQuestionExamples seed n]

-- | Two scripted reflection replies: useless questions, then a helpful one.
reflectionReplies :: [Text]
reflectionReplies =
  [ proposal [("formal_tone", "Is the `ticket` written formally?"), ("long_ticket", "Is the `ticket` longer than a sentence?")],
    proposal [("mentions_outage", "Does the `ticket` report a service outage?"), ("polite", "Is the `ticket` polite?")]
  ]
  where
    proposal qs =
      "{\"factors\": \"whether service is down\", \"mistakes\": \"outages read as routine\", \"questions\": ["
        <> T.intercalate ", " ["{\"name\": \"" <> n <> "\", \"question\": \"" <> q <> "\", \"yesMeans\": \"\", \"noMeans\": \"\", \"targets\": \"outage\"}" | (n, q) <- qs]
        <> "]}"

-- | The offline model: reflection requests (their response schema has a
-- @factors@ property) are answered from the script; decision requests by the
-- fixture.
offline :: (IOE :> es) => IORef [Text] -> Eff (LLM : es) a -> Eff es a
offline script = interpret $ \_ -> \case
  Complete _ ctx opts
    | isReflection opts -> liftIO (mkTextResponse <$> atomicModifyIORef' script (\case r : rs -> (rs, r); [] -> ([], "{}")))
    | otherwise -> pure (sideFixtureResponder Planted ctx opts)
  Stream {} -> pure []
  where
    isReflection opts = case opts ^. #responseFormat of
      Just (Baikai.JsonSchema format)
        | Object root <- format ^. #schema,
          Just (Object props) <- KM.lookup "properties" root ->
            KM.member "factors" props
      _ -> False

-- | Urgency accuracy of a program on labelled tickets.
accuracy :: Program Ticket Assessment -> [(Ticket, Bool)] -> IO Double
accuracy program pairs = do
  script <- newIORef []
  result <-
    runEff . runErrorNoCallStack @ShikumiError . runRouting (systemOneModel "jev-latest") . offline script . routeLLM $
      traverse (\(t, l) -> (\a -> if isUrgent a == l then 1 else 0) <$> runProgram program t) pairs
  pure (either (const 0) (\hits -> sum hits / fromIntegral (length pairs)) result)

main :: IO ()
main = do
  script <- newIORef reflectionReplies
  let config = defaultSideQuestionsConfig {maxProposals = 2, reflectionModel = Just openai_gpt_4o_mini}
      limits = RunLimits {operationLimit = 3000, candidateLimit = 500, evaluationConcurrency = 1, deterministicSeed = 11}
  outcome <-
    runEff . runPrim . runTime . runConcurrent . runErrorNoCallStack @ShikumiError . runRouting (systemOneModel "jev-latest") . offline script . routeLLM $
      runSearchSession defaultRunConfig {runLimits = limits} $ \session ->
        findSideQuestionsWith config sideQuestionProposer session (tickets 1 180) metric student
  case outcome of
    Right (Right (CompiledProgram compiled, report), _) -> do
      let SideQuestionsReport chosenOptions _ asked weightsByField _ _ _ _ accepted scoresSeen calls = report
          held = sideQuestionExamples 2 200
      before <- accuracy student held
      after <- accuracy compiled held
      printf "student accuracy (held out):   %.2f\n" before
      printf "compiled accuracy (held out):  %.2f\n" after
      mapM_ (\(f, o) -> putStrLn ("chosen: " <> T.unpack f <> " -> " <> show o)) (Map.toList chosenOptions)
      putStrLn "questions:"
      let ws = concat (Map.elems weightsByField)
      mapM_ (\(SideQuestion n _ _ _, w) -> printf "  %-18s weight %.2f\n" (T.unpack n) w) (zip asked ws)
      printf "search scores: %s   accepted lists: %d   proposer calls: %d\n" (show (map (\x -> fromIntegral (round (x * 100) :: Int) / 100 :: Double) scoresSeen)) accepted calls
    Right (Left err, _) -> putStrLn ("optimizer failed: " <> show err)
    Left err -> putStrLn ("run failed: " <> show err)
