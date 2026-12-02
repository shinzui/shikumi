{-# LANGUAGE DataKinds #-}

module SideQuestionsSpec (tests) where

import Baikai qualified
import Baikai.Models.Generated (openai_gpt_4o_mini)
import Data.Aeson (Value (..), object, (.=))
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Effectful (Eff, IOE, liftIO, runEff, (:>))
import Effectful.Concurrent (Concurrent, runConcurrent)
import Effectful.Dispatch.Dynamic (interpose)
import Effectful.Error.Static (Error, runErrorNoCallStack)
import Effectful.Prim (Prim, runPrim)
import Shikumi.Compile.Serialize (decodeCompiledOnto, encodeCompiled)
import Shikumi.Compile.Types (CompiledProgram (..))
import Shikumi.Decision
import Shikumi.Decision.Setting
import Shikumi.Decision.Side (SideQuestion)
import Shikumi.Effect.Time (Time, runTime)
import Shikumi.Error
import Shikumi.Eval qualified as E
import Shikumi.LLM (LLM (..), complete, stream)
import Shikumi.Optimize.Execution
import Shikumi.Optimize.Report qualified as R
import Shikumi.Optimize.SideQuestions
import Shikumi.Optimize.SideQuestions.Engine
import Shikumi.Program
import Shikumi.Routing
import Shikumi.Schema (unField)
import Shikumi.Signature (mkSignature)
import Shikumi.Testing.DecisionFixtures
import Shikumi.Testing.SideQuestionFixtures
import Shikumi.Testing.StubLLM (runStubRequestLLM)
import Shikumi.Testing.SystemOne (systemOneModel)
import Test.Tasty
import Test.Tasty.HUnit

urgentOf :: Assessment -> Bool
urgentOf (Assessment u _ _) = case unField u of Noul v _ _ -> v

levelOf :: Assessment -> Int
levelOf (Assessment _ s _) = case unField s of Score _ l _ _ -> l

categoryOf :: Assessment -> Category
categoryOf (Assessment _ _ c) = case unField c of Choice v _ _ -> v

urgentMetric :: E.Metric Assessment
urgentMetric expected actual = E.boolScore (urgentOf expected == urgentOf (E.predictionPrimary actual))

-- | All three outputs, equally weighted.
allMetric :: E.Metric Assessment
allMetric expected actual =
  let a = E.predictionPrimary actual
      hit b = if b then 1 else 0 :: Double
   in E.mkScore ((hit (urgentOf expected == urgentOf a) + hit (levelOf expected == levelOf a) + hit (categoryOf expected == categoryOf a)) / 3)

tickets :: Int -> Int -> [(Ticket, Bool)]
tickets = sideQuestionExamples

datasetOf :: [(Ticket, Bool)] -> E.Dataset Ticket Assessment
datasetOf xs = E.dataset [E.example t (expectedAssessment l) | (t, l) <- xs]

studentProgram :: Program Ticket Assessment
studentProgram = Predict assessmentSig emptyParams

questionsUsed :: [SideQuestion]
questionsUsed = [outageQuestion, noiseQuestion]

limits :: RunLimits
limits = RunLimits 2000 500 1 7

-- | Run a session on the judgment-only route (or the given model) with a
-- request counter below routing.
inSession ::
  Baikai.Model ->
  (Baikai.Context -> Baikai.Options -> Baikai.Response) ->
  RunLimits ->
  IORef Int ->
  (forall es. (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es, IOE :> es) => SearchSession es -> Eff es a) ->
  IO (Either ShikumiError (Either ShikumiError a, R.OptimizationReport))
inSession model responder lims calls action =
  runEff . runPrim . runTime . runConcurrent . runErrorNoCallStack @ShikumiError . runRouting model . runStubRequestLLM responder . interpose (\_ -> \case Complete m c o -> liftIO (modifyIORef' calls (+ 1)) >> complete m c o; Stream m c o -> stream m c o) . routeLLM $
    runSearchSession defaultRunConfig {runLimits = lims} action

judgmentOnly :: Baikai.Model
judgmentOnly = systemOneModel "jev-latest"

-- | Run a program over tickets with the stub and return the urgency accuracy.
urgencyAccuracy :: (Baikai.Context -> Baikai.Options -> Baikai.Response) -> Program Ticket Assessment -> [(Ticket, Bool)] -> IO Double
urgencyAccuracy responder program xs = do
  r <-
    runEff . runPrim . runTime . runConcurrent . runErrorNoCallStack @ShikumiError . runRouting judgmentOnly . runStubRequestLLM responder . routeLLM $
      traverse (\(t, l) -> (\a -> if urgentOf a == l then 1 else 0) <$> runProgram program t) xs
  case r of
    Right hits -> pure (sum hits / fromIntegral (length xs))
    Left err -> assertFailure (show err) >> pure 0

expectSession :: Either ShikumiError (Either ShikumiError a, R.OptimizationReport) -> IO (a, R.OptimizationReport)
expectSession = \case
  Right (Right a, report) -> pure (a, report)
  Right (Left err, _) -> assertFailure (show err) >> undefined
  Left err -> assertFailure (show err) >> undefined

mean :: [Double] -> Double
mean [] = 0
mean xs = sum xs / fromIntegral (length xs)

runFit ::
  (Baikai.Context -> Baikai.Options -> Baikai.Response) ->
  Baikai.Model ->
  SideQuestionsConfig Ticket Assessment ->
  E.Metric Assessment ->
  [(Ticket, Bool)] ->
  IO ((CompiledProgram Ticket Assessment, SideQuestionsReport), R.OptimizationReport, Int)
runFit responder model config metric train = do
  calls <- newIORef 0
  result <- inSession model responder limits calls (\s -> fitSideQuestionsWith config questionsUsed s (datasetOf train) metric studentProgram)
  (a, report) <- expectSession result
  n <- readIORef calls
  pure (a, report, n)

tests :: TestTree
tests =
  testGroup
    "SideQuestions"
    [ testCase "engine: planted question earns weight, noise earns zero" $ do
        calls <- newIORef 0
        let fitSet = tickets 1 120
        result <-
          inSession judgmentOnly (sideFixtureResponder Planted) limits calls $ \s -> do
            built <- newEngine defaultEngineOptions s urgentMetric studentProgram (datasetOf fitSet)
            case built of
              Nothing -> pure Nothing
              Just e -> do
                evaluated <- evaluateList e questionsUsed (FitRows [0 .. engineFitSize e - 1])
                before <- liftIO (readIORef calls)
                again <- evaluateList e questionsUsed (FitRows [0 .. engineFitSize e - 1])
                afterCalls <- liftIO (readIORef calls)
                pure (Just (engineTables e, engineBaselineScores e, evaluated, fmap scoresOf again, before, afterCalls))
        (outcome, _) <- expectSession result
        case outcome of
          Just (tables, baseline, Just ev, Just againScores, before, afterCalls) -> do
            Map.lookup "urgent" tables @?= Just [if l then [0, 1] else [1, 0] | (_, l) <- fitSet]
            case sideWeightsOf ev of
              [w1, w2] -> do
                assertBool (show (w1, w2)) (w1 > 0)
                w2 @?= 0
              ws -> assertFailure (show ws)
            assertBool (show (mean (scoresOf ev))) (mean (scoresOf ev) > 0.8)
            assertBool (show (mean baseline)) (abs (mean baseline - 0.5) < 0.15)
            let rs = rowsOf ev
            length rs @?= length fitSet
            mapM_
              ( \(ExampleRow inputs fs answers _, (Ticket t, l)) -> do
                  inputs @?= object ["ticket" .= unField t]
                  [c | FieldRow "urgent" c _ _ <- fs] @?= [Bool l]
                  map fst answers @?= ["mentions_outage", "noise"]
              )
              (zip rs fitSet)
            afterCalls @?= before
            againScores @?= scoresOf ev
          other -> assertFailure ("engine stopped: " <> show (fmap (\(_, _, e, _, b, a) -> (fmap scoresOf e, b, a)) other)),
      testCase "planted task returns the helpful question only" $ do
        let fitSet = tickets 3 100
            checkData = tickets 4 60
            config = defaultSideQuestionsConfig {checkSet = Just (datasetOf checkData)}
        ((CompiledProgram tuned, report), diagnostics, calls) <- runFit (sideFixtureResponder Planted) judgmentOnly config urgentMetric fitSet
        Map.lookup "urgent" (chosenOf report) @?= Just WithSideQuestions
        questionsOf report @?= [outageQuestion]
        map sideQuestionsOf (foldParams tuned) @?= [[outageQuestion]]
        let CheckScores n studentScore _ _ selectedScore _ = checkOf report
        n @?= 60
        assertBool (show (studentScore, selectedScore)) (selectedScore > studentScore)
        independent <- urgencyAccuracy (sideFixtureResponder Planted) tuned checkData
        assertBool (show (independent, selectedScore)) (abs (independent - selectedScore) < 1e-9)
        testAccuracy <- urgencyAccuracy (sideFixtureResponder Planted) tuned (tickets 5 200)
        assertBool (show testAccuracy) (testAccuracy > 0.8)
        studentAccuracy <- urgencyAccuracy (sideFixtureResponder Planted) studentProgram (tickets 5 200)
        assertBool (show studentAccuracy) (abs (studentAccuracy - 0.5) < 0.15)
        decisionCallsOf report @?= calls
        assertBool "selected candidate" (R.selectedCandidate diagnostics /= Nothing)
        -- The returned program survives save and load.
        case decisionSettingFor "urgent" (head' (foldParams tuned)) of
          Nothing -> pure ()
          Just s -> assertFailure ("a combined yes/no keeps no threshold: " <> show s)
        case decodeCompiledOnto studentProgram (encodeCompiled (CompiledProgram tuned)) of
          Right (CompiledProgram loaded) -> do
            foldParams loaded @?= foldParams tuned
            reloaded <- urgencyAccuracy (sideFixtureResponder Planted) loaded (tickets 5 200)
            reloaded @?= testAccuracy
          Left err -> assertFailure err,
      testCase "wrong cut-off returns a recalibrated program" $ do
        let config = defaultSideQuestionsConfig {checkSet = Just (datasetOf (tickets 7 60))}
        ((CompiledProgram tuned, report), _, _) <- runFit (sideFixtureResponder WrongCutoff) judgmentOnly config urgentMetric (tickets 6 100)
        Map.lookup "urgent" (chosenOf report) @?= Just ReanchorOnly
        questionsOf report @?= []
        map sideQuestionsOf (foldParams tuned) @?= [[]]
        case decisionSettingFor "urgent" (head' (foldParams tuned)) of
          Just (NoulSetting t) -> assertBool (show t) (t > 0.15 && t < 0.35)
          other -> assertFailure (show other)
        accuracy <- urgencyAccuracy (sideFixtureResponder WrongCutoff) tuned (tickets 8 100)
        accuracy @?= 1,
      testCase "already right returns the student" $ do
        let config = defaultSideQuestionsConfig {checkSet = Just (datasetOf (tickets 10 60))}
        ((CompiledProgram tuned, report), _, _) <- runFit (sideFixtureResponder AlreadyRight) judgmentOnly config urgentMetric (tickets 9 100)
        foldParams tuned @?= foldParams studentProgram
        Map.elems (chosenOf report) @?= [StudentAnswer, StudentAnswer, StudentAnswer],
      testCase "several outputs choose independently" $ do
        let config = defaultSideQuestionsConfig {checkSet = Just (datasetOf (tickets 12 60))}
        ((CompiledProgram tuned, report), _, _) <- runFit (sideFixtureResponder Planted) judgmentOnly config allMetric (tickets 11 100)
        chosenOf report @?= Map.fromList [("category", StudentAnswer), ("severity", StudentAnswer), ("urgent", WithSideQuestions)]
        map sideQuestionsOf (foldParams tuned) @?= [[outageQuestion]],
      testCase "a dataset metric replaces the mean" $ do
        let accuracyOf pairs = mean [if urgentOf e == urgentOf p then 1 else 0 | (e, p) <- pairs]
            config = defaultSideQuestionsConfig {checkSet = Just (datasetOf (tickets 14 60)), datasetMetric = Just accuracyOf}
        ((_, report), _, _) <- runFit (sideFixtureResponder Planted) judgmentOnly config urgentMetric (tickets 13 100)
        let CheckScores _ _ _ _ _ name = checkOf report
        name @?= "dataset metric"
        Map.lookup "urgent" (chosenOf report) @?= Just WithSideQuestions,
      testCase "generative evidence" $ do
        let config = defaultSideQuestionsConfig {checkSet = Just (datasetOf (tickets 4 60))}
        ((CompiledProgram tuned, report), _, calls) <- runFit (sideFixtureJSONResponder Planted) openai_gpt_4o_mini config urgentMetric (tickets 3 100)
        Map.lookup "urgent" (chosenOf report) @?= Just WithSideQuestions
        questionsOf report @?= [outageQuestion]
        map sideQuestionsOf (foldParams tuned) @?= [[outageQuestion]]
        decisionCallsOf report @?= calls,
      testCase "two decision nodes are refused before any request" $ do
        calls <- newIORef 0
        let program = Compose (Predict assessmentSig emptyParams) (Predict (mkSignature "Downstream decision") emptyParams) :: Program Ticket Assessment
        result <- inSession judgmentOnly (sideFixtureResponder Planted) limits calls (\s -> fitSideQuestionsWith defaultSideQuestionsConfig questionsUsed s (datasetOf (tickets 1 30)) urgentMetric program)
        assertBool "refused" (isValidationFailure result)
        readIORef calls >>= (@?= 0),
      testCase "a sampled decision node is refused after the baseline" $ do
        calls <- newIORef 0
        let program = MajorityVote 3 (TempFixed [0.1, 0.5, 0.9]) (\(a :| _) -> a) studentProgram
        result <- inSession judgmentOnly (sideFixtureResponder Planted) limits calls (\s -> fitSideQuestionsWith defaultSideQuestionsConfig questionsUsed s (datasetOf (tickets 1 30)) urgentMetric program)
        assertBool "refused" (isValidationFailure result)
        n <- readIORef calls
        assertBool (show n) (n > 0 && n <= 3 * 20),
      testCase "an exhausted operation budget returns the student" $ do
        calls <- newIORef 0
        let config = defaultSideQuestionsConfig {checkSet = Just (datasetOf (tickets 4 60))}
        result <- inSession judgmentOnly (sideFixtureResponder Planted) (RunLimits 130 500 1 7) calls (\s -> fitSideQuestionsWith config questionsUsed s (datasetOf (tickets 3 100)) urgentMetric studentProgram)
        ((CompiledProgram tuned, report), _) <- expectSession result
        foldParams tuned @?= foldParams studentProgram
        stoppedEarlyOf report @?= True,
      testCase "no candidate slots returns the student" $ do
        calls <- newIORef 0
        result <- inSession judgmentOnly (sideFixtureResponder Planted) (RunLimits 1000 0 1 7) calls (\s -> fitSideQuestionsWith defaultSideQuestionsConfig questionsUsed s (datasetOf (tickets 3 90)) urgentMetric studentProgram)
        ((CompiledProgram tuned, report), _) <- expectSession result
        foldParams tuned @?= foldParams studentProgram
        stoppedEarlyOf report @?= True
        readIORef calls >>= (@?= 0)
    ]
  where
    head' = \case p : _ -> p; [] -> emptyParams
    isValidationFailure = \case
      Right (Left (ValidationFailure _), _) -> True
      _ -> False

scoresOf :: ListEvaluation -> [Double]
scoresOf (ListEvaluation _ _ _ s _ _) = s

sideWeightsOf :: ListEvaluation -> [Double]
sideWeightsOf (ListEvaluation _ _ w _ _ _) = w

rowsOf :: ListEvaluation -> [ExampleRow]
rowsOf (ListEvaluation _ _ _ _ r _) = r

chosenOf :: SideQuestionsReport -> Map.Map T.Text FieldOption
chosenOf (SideQuestionsReport c _ _ _ _ _ _ _ _ _ _) = c

checkOf :: SideQuestionsReport -> CheckScores
checkOf (SideQuestionsReport _ c _ _ _ _ _ _ _ _ _) = c

questionsOf :: SideQuestionsReport -> [SideQuestion]
questionsOf (SideQuestionsReport _ _ q _ _ _ _ _ _ _ _) = q

decisionCallsOf :: SideQuestionsReport -> Int
decisionCallsOf (SideQuestionsReport _ _ _ _ _ _ n _ _ _ _) = n

stoppedEarlyOf :: SideQuestionsReport -> Bool
stoppedEarlyOf (SideQuestionsReport _ _ _ _ _ _ _ b _ _ _) = b

sideQuestionsOf :: Params -> [SideQuestion]
sideQuestionsOf (Params _ _ _ qs _) = qs
