{-# LANGUAGE DataKinds #-}

module SideQuestionsSearchSpec (tests) where

import Baikai qualified
import Baikai.Models.Generated (openai_gpt_4o_mini)
import Control.Lens ((^.))
import Data.Aeson (Value (..), toJSON)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KM
import Data.Char (isAsciiLower, isDigit)
import Data.Generics.Labels ()
import Data.IORef (IORef, atomicModifyIORef', modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Effectful (Eff, IOE, liftIO, runEff, (:>))
import Effectful.Concurrent (runConcurrent)
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Error.Static (runErrorNoCallStack)
import Effectful.Prim (runPrim)
import Shikumi.Compile.Types (CompiledProgram (..))
import Shikumi.Decision
import Shikumi.Decision.Side (SideQuestion (..))
import Shikumi.Effect.Time (runTime)
import Shikumi.Error
import Shikumi.Eval qualified as E
import Shikumi.LLM (LLM (..))
import Shikumi.Optimize.Execution
import Shikumi.Optimize.Report qualified as R
import Shikumi.Optimize.SideQuestions
import Shikumi.Program
import Shikumi.Routing
import Shikumi.Schema (unField)
import Shikumi.Testing.DecisionFixtures
import Shikumi.Testing.Response (mkTextResponse)
import Shikumi.Testing.SideQuestionFixtures
import Shikumi.Testing.StubLLM (runStubRequestLLM)
import Shikumi.Testing.SystemOne (requestJudgmentNames, systemOneModel)
import Test.Tasty
import Test.Tasty.HUnit

urgentOf :: Assessment -> Bool
urgentOf (Assessment u _ _) = case unField u of Noul v _ _ -> v

urgentMetric :: E.Metric Assessment
urgentMetric expected actual = E.boolScore (urgentOf expected == urgentOf (E.predictionPrimary actual))

datasetOf :: [(Ticket, Bool)] -> E.Dataset Ticket Assessment
datasetOf xs = E.dataset [E.example t (expectedAssessment l) | (t, l) <- xs]

studentProgram :: Program Ticket Assessment
studentProgram = Predict assessmentSig emptyParams

judgmentOnly :: Baikai.Model
judgmentOnly = systemOneModel "jev-latest"

proposalJSON :: [(Text, Text)] -> Text
proposalJSON qs =
  "{\"factors\": \"service state\", \"mistakes\": \"outages\", \"questions\": ["
    <> T.intercalate ", " ["{\"name\": " <> quote n <> ", \"question\": " <> quote q <> ", \"yesMeans\": \"\", \"noMeans\": \"\", \"targets\": \"outage\"}" | (n, q) <- qs]
    <> "]}"
  where
    quote t = "\"" <> t <> "\""

noiseReply, helpfulReply :: Text
noiseReply = proposalJSON [("Formal Tone!", "Is the `ticket` written formally?"), ("9 words", "Does the `ticket` have nine words?")]
helpfulReply = proposalJSON [("mentions_outage", "Does the `ticket` report a service outage?"), ("polite", "Is the `ticket` polite?")]

-- | What the stub saw.
data Seen = Seen
  { reflectionTexts :: IORef [Text],
    reflectionModels :: IORef [Text],
    decisionModels :: IORef [Text],
    decisionNames :: IORef [[Text]]
  }

newSeen :: IO Seen
newSeen = Seen <$> newIORef [] <*> newIORef [] <*> newIORef [] <*> newIORef []

schemaProperties :: Baikai.Options -> [Text]
schemaProperties opts = case opts ^. #responseFormat of
  Just (Baikai.JsonSchema format)
    | Object root <- format ^. #schema,
      Just (Object props) <- KM.lookup "properties" root ->
        map Key.toText (KM.keys props)
  _ -> []

-- | Decision requests go to the fixture; reflection requests (recognised by
-- their response schema) are answered from the script in order.
stub :: (IOE :> es) => Seen -> IORef [Text] -> (Baikai.Context -> Baikai.Options -> Baikai.Response) -> Eff (LLM : es) a -> Eff es a
stub seen script decide = interpret $ \_ -> \case
  Complete m ctx opts
    | "factors" `elem` schemaProperties opts -> liftIO $ do
        modifyIORef' (reflectionModels seen) (++ [m ^. #modelId])
        modifyIORef' (reflectionTexts seen) (++ [T.pack (show (toJSON ctx))])
        reply <- atomicModifyIORef' script (\case r : rs -> (rs, r); [] -> ([], "{}"))
        pure (mkTextResponse reply)
    | otherwise -> liftIO $ do
        modifyIORef' (decisionModels seen) (++ [m ^. #modelId])
        modifyIORef' (decisionNames seen) (++ [requestJudgmentNames opts ++ schemaProperties opts])
        pure (decide ctx opts)
  Stream {} -> pure []

runSearch ::
  Baikai.Model ->
  (Baikai.Context -> Baikai.Options -> Baikai.Response) ->
  RunLimits ->
  [Text] ->
  SideQuestionsConfig Ticket Assessment ->
  [(Ticket, Bool)] ->
  IO (Either ShikumiError (Either ShikumiError (CompiledProgram Ticket Assessment, SideQuestionsReport), R.OptimizationReport), Seen)
runSearch ambient decide lims replies config train = do
  seen <- newSeen
  script <- newIORef replies
  result <-
    runEff . runPrim . runTime . runConcurrent . runErrorNoCallStack @ShikumiError . runRouting ambient . stub seen script decide . routeLLM $
      runSearchSession defaultRunConfig {runLimits = lims} (\s -> findSideQuestionsWith config sideQuestionProposer s (datasetOf train) urgentMetric studentProgram)
  pure (result, seen)

expectRun :: Either ShikumiError (Either ShikumiError a, R.OptimizationReport) -> IO a
expectRun = \case
  Right (Right a, _) -> pure a
  Right (Left err, _) -> assertFailure (show err) >> undefined
  Left err -> assertFailure (show err) >> undefined

urgencyAccuracy :: Program Ticket Assessment -> [(Ticket, Bool)] -> IO Double
urgencyAccuracy program xs = do
  r <-
    runEff . runPrim . runTime . runConcurrent . runErrorNoCallStack @ShikumiError . runRouting judgmentOnly . runStubRequestLLM (sideFixtureResponder Planted) . routeLLM $
      traverse (\(t, l) -> (\a -> if urgentOf a == l then 1 else 0) <$> runProgram program t) xs
  either (\err -> assertFailure (show err) >> pure 0) (\hits -> pure (sum hits / fromIntegral (length xs))) r

askedQuestions :: Program i o -> [[Text]]
askedQuestions program = [[n | SideQuestion n _ _ _ <- qs] | Params _ _ _ qs _ <- foldParams program]

limits :: RunLimits
limits = RunLimits 3000 500 1 11

twoModels :: SideQuestionsConfig Ticket Assessment
twoModels = defaultSideQuestionsConfig {maxProposals = 2, reflectionModel = Just openai_gpt_4o_mini}

grammatical :: Text -> Bool
grammatical t = case T.uncons t of
  Just (c, rest) -> isAsciiLower c && T.length t <= 40 && T.all (\x -> isAsciiLower x || isDigit x || x == '_') rest
  Nothing -> False

tests :: TestTree
tests =
  testGroup
    "SideQuestionsSearch"
    [ testCase "reflection finds the helpful question across two proposals, on its own model" $ do
        (result, seen) <- runSearch judgmentOnly (sideFixtureResponder Planted) limits [noiseReply, helpfulReply] twoModels (sideQuestionExamples 21 180)
        (CompiledProgram tuned, report) <- expectRun result
        askedQuestions tuned @?= [["mentions_outage"]]
        let SideQuestionsReport chosenOptions _ _ _ _ _ _ _ accepted scoresSeen calls = report
        Map.lookup "urgent" chosenOptions @?= Just WithSideQuestions
        accepted @?= 2
        calls @?= 2
        (emptyScore, firstScore) <- case scoresSeen of
          [a, b, c] -> do
            assertBool (show scoresSeen) (c == maximum scoresSeen && c > a)
            pure (a, b)
          other -> assertFailure (show other) >> pure (0, 0)
        accuracy <- urgencyAccuracy tuned (sideQuestionExamples 22 200)
        assertBool (show accuracy) (accuracy > 0.8)
        readIORef (reflectionModels seen) >>= (@?= replicate 2 (openai_gpt_4o_mini ^. #modelId))
        models <- readIORef (decisionModels seen)
        assertBool "decision requests stay on the judgment model" (not (null models) && all (== judgmentOnly ^. #modelId) models)
        names <- concat <$> readIORef (decisionNames seen)
        assertBool (show (filter (not . grammatical) names)) (all grammatical names)
        texts <- readIORef (reflectionTexts seen)
        case texts of
          [firstText, secondText] -> do
            assertBool "the first reflection sees no questions yet" ("None yet." `T.isInfixOf` firstText)
            if firstScore > emptyScore
              then assertBool "the second reflection sees the first list with weights" ("formal_tone" `T.isInfixOf` secondText && "weight" `T.isInfixOf` secondText)
              else assertBool "the second reflection keeps the empty parent" ("None yet." `T.isInfixOf` secondText)
          other -> assertFailure ("expected two reflection requests, got " <> show (length other)),
      testCase "a reflection reply that fails to decode is counted and skipped" $ do
        (result, _) <- runSearch judgmentOnly (sideFixtureResponder Planted) limits ["this is not json", helpfulReply] twoModels (sideQuestionExamples 21 180)
        (CompiledProgram tuned, report) <- expectRun result
        let SideQuestionsReport _ _ _ _ _ _ _ _ accepted _ calls = report
        calls @?= 2
        accepted @?= 1
        askedQuestions tuned @?= [["mentions_outage"]],
      testCase "no proposals equals fitting the empty list" $ do
        let train = sideQuestionExamples 23 120
            checkData = datasetOf (sideQuestionExamples 24 40)
            searchData = datasetOf (sideQuestionExamples 25 40)
        (searched, _) <- runSearch judgmentOnly (sideFixtureResponder WrongCutoff) limits [] twoModels {maxProposals = 0, checkSet = Just checkData, validation = Just searchData} train
        (CompiledProgram fromSearch, _) <- expectRun searched
        fitted <-
          runEff . runPrim . runTime . runConcurrent . runErrorNoCallStack @ShikumiError . runRouting judgmentOnly . runStubRequestLLM (sideFixtureResponder WrongCutoff) . routeLLM $
            runSearchSession defaultRunConfig {runLimits = limits} (\s -> fitSideQuestionsWith defaultSideQuestionsConfig {checkSet = Just checkData} [] s (datasetOf train) urgentMetric studentProgram)
        (CompiledProgram fromFit, _) <- expectRun fitted
        foldParams fromSearch @?= foldParams fromFit,
      testCase "a budget that ends during the second proposal returns a valid program" $ do
        (result, _) <- runSearch judgmentOnly (sideFixtureResponder Planted) (RunLimits 330 500 1 11) [noiseReply, helpfulReply] twoModels (sideQuestionExamples 21 180)
        (CompiledProgram tuned, report) <- expectRun result
        let SideQuestionsReport _ _ _ _ _ _ _ stopped _ _ _ = report
        stopped @?= True
        assertBool "a program the student's shape accepts" (length (foldParams tuned) == 1),
      testCase "reflection on the ambient generative model" $ do
        (result, seen) <- runSearch openai_gpt_4o_mini (sideFixtureJSONResponder Planted) limits [helpfulReply] defaultSideQuestionsConfig {maxProposals = 1} (sideQuestionExamples 21 180)
        (CompiledProgram tuned, _) <- expectRun result
        askedQuestions tuned @?= [["mentions_outage"]]
        readIORef (reflectionModels seen) >>= (@?= [openai_gpt_4o_mini ^. #modelId])
    ]
