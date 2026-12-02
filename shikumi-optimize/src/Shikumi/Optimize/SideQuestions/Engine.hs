{-# LANGUAGE ScopedTypeVariables #-}

-- | The engine behind the side-question optimizers: it probes the decision
-- model through run-local replay, scores every possible answer with the metric,
-- fits combiners, and chooses per output between the student's answer, a
-- recalibrated answer and the combined answer on held-out examples.
--
-- Supported programs have exactly one node with probability-backed decision
-- outputs, every output of that node is such a field, and the node runs exactly
-- once per example. Others are refused with 'ValidationFailure'.
--
-- Every pass runs through one 'ReplayStore' placed above the session's
-- admission: a request seen before is answered from the store and consumes a
-- candidate slot but no operation. Answer fixing (the passes that build the
-- answer-score table) replaces the decision node's reply with local evidence
-- that never reaches a provider or a cache.
module Shikumi.Optimize.SideQuestions.Engine
  ( -- * The engine
    Engine,
    EngineOptions (..),
    defaultEngineOptions,
    newEngine,
    checkQuestions,
    engineDecisionFields,
    engineTaskState,
    engineFitSize,
    engineTables,
    engineBaselineScores,
    engineReanchored,
    engineDecisionCalls,
    seededShuffle,

    -- * Evaluating a list of side questions
    EvaluationSet (..),
    ListEvaluation (..),
    ExampleRow (..),
    FieldRow (..),
    evaluateList,

    -- * Selection and the returned program
    FieldOption (..),
    CheckScores (..),
    SideQuestionsReport (..),
    selectAndBuild,
    stoppedReport,
  )
where

import Baikai (Options, Response)
import Control.Lens ((^.))
import Control.Monad (foldM, unless, when)
import Data.Aeson (ToJSON (..), Value (..), object)
import Data.Aeson.KeyMap qualified as KM
import Data.Generics.Labels ()
import Data.List (nub, sortOn, transpose, zip5)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, isJust)
import Data.Ord (Down (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Vector qualified as V
import Data.Word (Word64)
import Effectful (Eff, (:>))
import Effectful.Concurrent (Concurrent)
import Effectful.Error.Static (Error, throwError)
import Effectful.Prim.IORef (IORef, Prim, modifyIORef', newIORef, readIORef, writeIORef)
import GHC.Generics (Generic)
import Shikumi.Adapter (metaDecisionStateKey)
import Shikumi.Compile.Types (CompiledProgram (..))
import Shikumi.Decision (ChoiceEvidence (..), FieldEvidence (..), Judgment (..), JudgmentKind (..), NoulEvidence (..), ScoreEvidence (..))
import Shikumi.Decision.Runtime (evidenceResponse)
import Shikumi.Decision.Setting (DecisionSetting (..))
import Shikumi.Decision.Side
import Shikumi.Effect.Time (Time)
import Shikumi.Error (ShikumiError (..))
import Shikumi.Eval (Dataset, Example (..), FailurePolicy (..), Metric, dataset, datasetExamples, datasetSize)
import Shikumi.LLM (LLM)
import Shikumi.Optimize.Execution
import Shikumi.Optimize.ReAnchor.Replay
import Shikumi.Optimize.Report qualified as R
import Shikumi.Optimize.SideQuestions.Fit
import Shikumi.Program (NodeFields (..), Program, clearDecisionSetting, decisionSettingFor, foldParams, mapParamsAt, nodeDecisionFieldsIndexed, nodeFieldsIndexed, responseEvidence, setCombiner, setDecisionSetting, setSideQuestions)
import Shikumi.Program qualified as P
import Shikumi.Trace.Node (NodePath, programNodePaths)

-- ---------------------------------------------------------------------------
-- Types
-- ---------------------------------------------------------------------------

data EngineOptions = EngineOptions
  { -- | The logistic @C@; 'Nothing' chooses it per output by cross-fitting.
    penalty :: !(Maybe Double),
    classWeight :: !ClassWeight,
    -- | Folds for cross-fitting; at least two.
    foldCount :: !Int
  }
  deriving stock (Eq, Show, Generic)

defaultEngineOptions :: EngineOptions
defaultEngineOptions = EngineOptions Nothing UniformClasses 5

-- | Which examples 'evaluateList' scores: positions in the fit set, scored with
-- combiners fitted without each position's fold, or other examples, scored
-- with the combiners fitted on the whole fit set.
data EvaluationSet i o = FitRows ![Int] | HeldOut !(Dataset i o)

-- | One example as the reflection model sees it.
data ExampleRow = ExampleRow
  { -- | The decision node's @inputs@ object.
    item :: !Value,
    fields :: ![FieldRow],
    -- | Each side question's yes-probability.
    sideAnswers :: ![(Text, Double)],
    score :: !Double
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

-- | One decision output of one example. @correctAnswer@ is the best answer by
-- the answer-score table (a boolean, a label or a level), or @null@ for a
-- held-out example, which has no table. @readerAnswer@ and @finalAnswer@ are
-- the model's own and the combined answer in a compact form: the
-- yes-probability, the label probabilities, or the expected level.
data FieldRow = FieldRow {outputField :: !Text, correctAnswer :: !Value, readerAnswer :: !Value, finalAnswer :: !Value}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

data ListEvaluation = ListEvaluation
  { questions :: ![SideQuestion],
    -- | Per decision output with an informative answer-score table.
    fits :: !(Map Text FieldFit),
    -- | Per question, the largest absolute weight any output's full combiner
    -- gives it. Exactly zero means the question did not help.
    sideWeights :: ![Double],
    -- | Per example, in the order requested.
    scores :: ![Double],
    rows :: ![ExampleRow],
    candidates :: ![CandidateId]
  }

data FieldOption = StudentAnswer | ReanchorOnly | WithSideQuestions
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass (ToJSON)

-- | Scores on the check set. @reanchorOnlyScore@ and @sideQuestionsScore@ score the
-- assignments that give every output that option where it is available.
data CheckScores = CheckScores
  { checkExamples :: !Int,
    studentScore :: !Double,
    reanchorOnlyScore :: !(Maybe Double),
    sideQuestionsScore :: !(Maybe Double),
    selectedScore :: !Double,
    metricName :: !Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

data SideQuestionsReport = SideQuestionsReport
  { chosen :: !(Map Text FieldOption),
    check :: !CheckScores,
    -- | What the returned program asks.
    questions :: ![SideQuestion],
    -- | Per output that uses side questions, in the order of @questions@.
    weights :: !(Map Text [Double]),
    reanchored :: !(Map Text DecisionSetting),
    penalties :: !(Map Text Double),
    -- | Distinct decision requests sent.
    decisionCalls :: !Int,
    stoppedEarly :: !Bool,
    acceptedLists :: !Int,
    searchScores :: ![Double],
    proposerCalls :: !Int
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

data Probe = Probe
  { probeEvidence :: ![Map Text FieldEvidence],
    probeSides :: ![[Double]],
    probeFits :: !(Map Text FieldFit)
  }

data Engine es i o = Engine
  { eSession :: !(SearchSession es),
    eOptions :: !EngineOptions,
    eMetric :: !(Metric o),
    eStudent :: !(Program i o),
    eExamples :: ![Example i o],
    eReplay :: !ReplayStore,
    eNode :: !Int,
    ePath :: !NodePath,
    eFields :: ![Judgment],
    eOutputs :: ![Text],
    eState :: !Value,
    eItems :: ![Value],
    eBaseline :: ![Map Text FieldEvidence],
    eBaselineScores :: ![Double],
    eTables :: !(Map Text [[Double]]),
    eFolds :: !(Maybe [Int]),
    eReanchored :: !(Map Text DecisionSetting),
    eProbes :: !(IORef (Map String Probe))
  }

type Effects es = (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es)

-- | The decision node's probability-backed fields, in declaration order.
engineDecisionFields :: Engine es i o -> [Judgment]
engineDecisionFields = eFields

-- | The @instructions@ and @input_fields@ of the decision node's request.
engineTaskState :: Engine es i o -> Value
engineTaskState e = case eState e of
  Object o -> Object (KM.filterWithKey (\k _ -> k `elem` ["instructions", "input_fields"]) o)
  _ -> object []

engineFitSize :: Engine es i o -> Int
engineFitSize = length . eExamples

-- | Per decision output, the answer-score table: one row per fit example and
-- one column per possible answer.
engineTables :: Engine es i o -> Map Text [[Double]]
engineTables = eTables

-- | The student's metric scores on the fit set.
engineBaselineScores :: Engine es i o -> [Double]
engineBaselineScores = eBaselineScores

-- | Per decision output, the best plain setting with no side questions.
engineReanchored :: Engine es i o -> Map Text DecisionSetting
engineReanchored = eReanchored

-- | Distinct decision requests sent so far.
engineDecisionCalls :: (Prim :> es) => Engine es i o -> Eff es Int
engineDecisionCalls = replayStoreSize . eReplay

-- ---------------------------------------------------------------------------
-- Building the engine
-- ---------------------------------------------------------------------------

-- | The decision node: its index, path, fields and output names.
decisionNode :: Program i o -> Either ShikumiError (Int, NodePath, [Judgment], [Text])
decisionNode program =
  case [(ix, path, js, outputFieldNames nf, ps) | (ix, path, js, nf, ps) <- zip5 [0 ..] (programNodePaths program) (nodeDecisionFieldsIndexed program) (nodeFieldsIndexed program) (foldParams program), not (null js)] of
    [(ix, path, js, outs, ps)]
      | not (null (P.sideQuestions ps) && Map.null (P.combiners ps)) -> refuse "the decision node already has side questions or combiners"
      | any (`notElem` map judgmentField js) outs -> refuse "every output of the decision node must be a probability-backed decision field"
      | otherwise -> Right (ix, path, js, outs)
    [] -> refuse "the program has no node with probability-backed decision outputs"
    _ -> refuse "the program has more than one node with decision outputs; exactly one is supported"
  where
    refuse = Left . ValidationFailure . ("side questions: " <>)

-- | Check a program and a list of side questions without any model call.
checkQuestions :: Program i o -> [SideQuestion] -> Either ShikumiError ()
checkQuestions program qs = do
  (_, _, _, outs) <- decisionNode program
  either (Left . ValidationFailure) Right (validateSideQuestions outs qs)

-- | Check the program, run the student over the fit set, build the
-- answer-score tables, fix the folds and recalibrate each output. 'Nothing'
-- when the session refuses a pass.
newEngine :: (Effects es) => EngineOptions -> SearchSession es -> Metric o -> Program i o -> Dataset i o -> Eff es (Maybe (Engine es i o))
newEngine opts@(EngineOptions _ _ folds) session metric program fit = do
  let exs = datasetExamples fit
      n = length exs
  when (null exs) (throwError (ValidationFailure "side questions: the fit set is empty"))
  when (folds < 2) (throwError (ValidationFailure "side questions: the fold count must be at least two"))
  (ix, path, js, outs) <- either throwError pure (decisionNode program)
  store <- newReplayStore
  probes <- newIORef Map.empty
  let partial = Engine session opts metric program exs store ix path js outs Null [] [] [] Map.empty Nothing Map.empty probes
  base <- runPass partial "baseline" program exs pure
  case base of
    Nothing -> pure Nothing
    Just pass -> do
      evidence <- traverse (either throwError pure . responseEvidence js) (passReplies pass)
      let columnPass j a =
            fmap passScores
              <$> runPass
                partial
                ("answer " <> judgmentField j <> "=" <> T.pack (show a))
                (mapParamsAt ix (clearDecisionSetting (judgmentField j)) program)
                exs
                (either throwError pure . fixAnswer js j a)
      columns <- allOrNothing [allOrNothing [columnPass j a | a <- [0 .. answerCount j - 1]] | j <- js]
      case columns of
        Nothing -> pure Nothing
        Just perField -> do
          let tables = Map.fromList [(judgmentField j, transpose cols) | (j, cols) <- zip js perField]
              informativeFields = [j | j <- js, informative (tables Map.! judgmentField j)]
              labels = case informativeFields of
                j : _ -> bestAnswers (judgmentKind j) (tables Map.! judgmentField j)
                [] -> replicate n 0
              assigned = assignFolds (deterministicSeed (sessionLimits session)) folds labels
              built =
                partial
                  { eState = case passStates pass of s : _ -> s; [] -> Null,
                    eItems = map itemOf (passStates pass),
                    eBaseline = evidence,
                    eBaselineScores = passScores pass,
                    eTables = tables,
                    eFolds = assigned
                  }
          settings <-
            traverse
              ( \j -> do
                  r <- either (throwError . ValidationFailure) pure (reanchorSetting (fitOptionsFor built j) j [ev Map.! judgmentField j | ev <- evidence] (tables Map.! judgmentField j))
                  pure ((judgmentField j,) <$> r)
              )
              informativeFields
          pure (Just built {eReanchored = Map.fromList (catMaybes settings)})

answerCount :: Judgment -> Int
answerCount j = case judgmentKind j of
  JudgeBoolean {} -> 2
  JudgeChoice labels -> length labels
  JudgeOrdered levels -> length levels

-- | A table is informative when some example's answers do not all score the same.
informative :: [[Double]] -> Bool
informative = any (\row -> not (null row) && maximum row - minimum row > 1e-12)

-- | The decision node's reply with one output's evidence replaced by all
-- probability on one answer. The node decodes it with that output's setting
-- cleared, so the default rule derives exactly that answer.
fixAnswer :: [Judgment] -> Judgment -> Int -> Response -> Either ShikumiError Response
fixAnswer js j a response = do
  evidence <- responseEvidence js response
  let onehot k = if k == a then 1 else 0
      fixed = case judgmentKind j of
        JudgeBoolean {} -> FieldNoul (NoulEvidence (onehot 1))
        JudgeChoice labels -> FieldChoice (ChoiceEvidence (Map.fromList [(l, onehot k) | (k, (l, _)) <- zip [0 ..] labels]) Nothing)
        JudgeOrdered levels -> FieldScore (ScoreEvidence (V.fromList [onehot k | k <- [0 .. length levels - 1]]) Nothing)
  pure (evidenceResponse (Map.toList (Map.insert (judgmentField j) fixed evidence)))

fitOptionsFor :: Engine es i o -> Judgment -> FitOptions
fitOptionsFor e j = FitOptions pen cw (eFolds e) cuts
  where
    EngineOptions pen cw _ = eOptions e
    cuts = case judgmentKind j of
      JudgeOrdered _ -> case decisionSettingFor (judgmentField j) (foldParams (eStudent e) !! eNode e) of
        Just (ScoreSetting cs) -> Just cs
        _ -> Nothing
      _ -> Nothing

-- | The fields that get combiners: those with an informative table.
fittedFields :: Engine es i o -> [Judgment]
fittedFields e = [j | j <- eFields e, maybe False informative (Map.lookup (judgmentField j) (eTables e))]

-- ---------------------------------------------------------------------------
-- Passes
-- ---------------------------------------------------------------------------

data Pass o = Pass
  { passId :: !CandidateId,
    passScores :: ![Double],
    passStates :: ![Value],
    passReplies :: ![Response],
    passOutputs :: ![Maybe o]
  }

-- | One scoring pass: reserve, annotate, evaluate through replay. The decision
-- node's real reply is recorded and the node decodes @transform@ of it.
runPass :: forall es i o. (Effects es) => Engine es i o -> Text -> Program i o -> [Example i o] -> (Response -> Eff es Response) -> Eff es (Maybe (Pass o))
runPass e role program exs transform = do
  reservation <- reserveCandidate (eSession e)
  case reservation of
    Nothing -> pure Nothing
    Just ident -> do
      annotateCandidate (eSession e) ident (Map.fromList [("optimizer", "side-questions"), ("role", role)])
      records <- newIORef []
      outputs <- newIORef []
      report <-
        evaluateCandidate
          (eSession e)
          ident
          (dataset exs)
          ( \input -> do
              local <- newIORef []
              let onReply nodePath opts response
                    | nodePath == ePath e = do
                        modifyIORef' local ((decisionState opts, response) :)
                        transform response
                    | otherwise = pure response
              result <- runResponsesWith (eReplay e) onReply program input
              mine <- readIORef local
              modifyIORef' records (reverse mine :)
              modifyIORef' outputs (either (const Nothing) Just result :)
              pure (result, [])
          )
          (const FailAbort)
          (eMetric e)
          R.qualityPolicy
          (scalarObjectives (eMetric e))
      if R.candidateStatus report /= R.CandidateCompleted
        then pure Nothing
        else do
          perExample <- reverse <$> readIORef records
          outs <- reverse <$> readIORef outputs
          once <-
            traverse
              ( \case
                  [r] -> pure r
                  rs -> throwError (ValidationFailure ("side questions: the decision node must run exactly once per example; it ran " <> T.pack (show (length rs)) <> " times"))
              )
              perExample
          pure (Just (Pass ident (map snd (R.exampleScores report)) (map fst once) (map snd once) outs))

decisionState :: Options -> Value
decisionState opts = Map.findWithDefault Null metaDecisionStateKey (opts ^. #metadata)

itemOf :: Value -> Value
itemOf = \case
  Object o | Just v <- KM.lookup "inputs" o -> v
  _ -> Null

allOrNothing :: (Monad m) => [m (Maybe a)] -> m (Maybe [a])
allOrNothing [] = pure (Just [])
allOrNothing (m : ms) =
  m >>= \case
    Nothing -> pure Nothing
    Just a -> fmap (a :) <$> allOrNothing ms

-- | The student with the given side questions, combiners and settings on the
-- decision node. A yes/no or choice output with a combiner has its threshold or
-- weights cleared; a score keeps its cuts, which its knots map onto.
configured :: Engine es i o -> [SideQuestion] -> Map Text Combiner -> Map Text DecisionSetting -> Program i o
configured e qs cs ss = mapParamsAt (eNode e) adjust (eStudent e)
  where
    adjust ps0 = foldr (uncurry setDecisionSetting) (foldr install (setSideQuestions qs ps0) (Map.toList cs)) (Map.toList ss)
    install (f, c) ps = let ps' = setCombiner f c ps in if keepsSetting f then ps' else clearDecisionSetting f ps'
    keepsSetting f = case [judgmentKind j | j <- eFields e, judgmentField j == f] of
      JudgeOrdered _ : _ -> True
      _ -> False

-- ---------------------------------------------------------------------------
-- Probing and evaluating a list
-- ---------------------------------------------------------------------------

-- | Ask the list on the fit set (once per list) and fit every output.
probeList :: (Effects es) => Engine es i o -> [SideQuestion] -> Eff es (Maybe Probe)
probeList e qs = do
  either (throwError . ValidationFailure) pure (validateSideQuestions (eOutputs e) qs)
  let key = show qs
      n = length (eExamples e)
      names = map judgmentField (eFields e)
  cached <- Map.lookup key <$> readIORef (eProbes e)
  case cached of
    Just p -> pure (Just p)
    Nothing -> do
      gathered <-
        if null qs
          then pure (Just (eBaseline e, replicate n []))
          else do
            pass <- runPass e "probe" (configured e qs Map.empty Map.empty) (eExamples e) pure
            case pass of
              Nothing -> pure Nothing
              Just p -> do
                evs <- traverse (either throwError pure . responseEvidence (eFields e ++ map sideJudgment qs)) (passReplies p)
                sides <- traverse (sideAnswersOf qs) evs
                pure (Just (map (Map.filterWithKey (\k _ -> k `elem` names)) evs, sides))
      case gathered of
        Nothing -> pure Nothing
        Just (evs, sides) -> do
          fitted <-
            traverse
              ( \j -> do
                  let f = judgmentField j
                  r <- either (throwError . ValidationFailure) pure (fitField (fitOptionsFor e j) j [ev Map.! f | ev <- evs] sides (eTables e Map.! f))
                  pure (f, r)
              )
              (fittedFields e)
          let p = Probe evs sides (Map.fromList fitted)
          modifyIORef' (eProbes e) (Map.insert key p)
          pure (Just p)

sideAnswersOf :: (Error ShikumiError :> es) => [SideQuestion] -> Map Text FieldEvidence -> Eff es [Double]
sideAnswersOf qs ev =
  traverse
    ( \(SideQuestion n _ _ _) -> case Map.lookup n ev of
        Just (FieldNoul (NoulEvidence p)) -> pure p
        _ -> throwError (MissingField n)
    )
    qs

fullCombiners :: Probe -> Map Text Combiner
fullCombiners p = Map.map (\(FieldFit c _ _) -> c) (probeFits p)

foldCombiners' :: Probe -> Int -> Map Text Combiner
foldCombiners' p k = Map.map pick (probeFits p)
  where
    pick (FieldFit c _ ff) = case ff of
      Just (FoldFits _ cs) | k < length cs -> cs !! k
      _ -> c

largestWeights :: Int -> Map Text Combiner -> [Double]
largestWeights count cs = [maximum (0 : [abs w | c <- Map.elems cs, (q', w) <- zip [0 ..] (combinerSideWeights c), q' == q]) | q <- [0 .. count - 1]]

-- | Ask a list of side questions, fit combiners, and score the target. Asking is
-- replayed: a second call with the same list sends no new request.
evaluateList :: (Effects es) => Engine es i o -> [SideQuestion] -> EvaluationSet i o -> Eff es (Maybe ListEvaluation)
evaluateList e qs target = do
  probed <- probeList e qs
  case probed of
    Nothing -> pure Nothing
    Just p -> do
      let full = fullCombiners p
          summary = ListEvaluation qs (probeFits p) (largestWeights (length qs) full)
      case target of
        FitRows ixs -> do
          let n = length (eExamples e)
          unless (all (\i -> i >= 0 && i < n) ixs) (throwError (ValidationFailure "side questions: a fit row is out of range"))
          let foldOf i = maybe 0 (!! i) (eFolds e)
              groups = Map.toList (Map.fromListWith (flip (++)) [(foldOf i, [i]) | i <- nub ixs])
          results <-
            allOrNothing
              [ fmap (k,members,)
                  <$> runPass e ("fit rows, fold " <> T.pack (show k)) (configured e qs (foldCombiners' p k) Map.empty) [eExamples e !! i | i <- members] pure
              | (k, members) <- groups
              ]
          case results of
            Nothing -> pure Nothing
            Just rs -> do
              let scoreAt = Map.fromList [(i, s) | (_, members, pass) <- rs, (i, s) <- zip members (passScores pass)]
                  combinersAt = Map.fromList [(i, foldCombiners' p k) | (k, members, _) <- rs, i <- members]
                  row i =
                    exampleRow
                      e
                      qs
                      (combinersAt Map.! i)
                      (eItems e !! i)
                      (probeEvidence p !! i)
                      (probeSides p !! i)
                      (Just i)
                      (scoreAt Map.! i)
              pure (Just (summary [scoreAt Map.! i | i <- ixs] (map row ixs) [passId pass | (_, _, pass) <- rs]))
        HeldOut ds -> do
          pass <- runPass e "held out" (configured e qs full Map.empty) (datasetExamples ds) pure
          case pass of
            Nothing -> pure Nothing
            Just ps -> do
              evs <- traverse (either throwError pure . responseEvidence (eFields e ++ map sideJudgment qs)) (passReplies ps)
              sides <- traverse (sideAnswersOf qs) evs
              let rs = [exampleRow e qs full (itemOf st) ev sd Nothing sc | (st, ev, sd, sc) <- zip4' (passStates ps) evs sides (passScores ps)]
              pure (Just (summary (passScores ps) rs [passId ps]))
  where
    zip4' (a : as) (b : bs) (c : cs) (d : ds') = (a, b, c, d) : zip4' as bs cs ds'
    zip4' _ _ _ _ = []

exampleRow :: Engine es i o -> [SideQuestion] -> Map Text Combiner -> Value -> Map Text FieldEvidence -> [Double] -> Maybe Int -> Double -> ExampleRow
exampleRow e qs cs inputs evidence sides fitIndex sc =
  ExampleRow inputs [fieldRow j | j <- eFields e] [(n, p) | (SideQuestion n _ _ _, p) <- zip qs sides] sc
  where
    fieldRow j =
      let f = judgmentField j
          reader = maybe Null (compactEvidence j) (Map.lookup f evidence)
          final = case (Map.lookup f cs, Map.lookup f evidence) of
            (Just c, Just ev) -> either (const reader) compactCorrected (applyCombiner j c ev sides)
            _ -> reader
          correct = case (fitIndex, Map.lookup f (eTables e)) of
            (Just i, Just table) -> answerValue j (head' (bestAnswers (judgmentKind j) [table !! i]))
            _ -> Null
       in FieldRow f correct reader final
    head' = \case x : _ -> x; [] -> 0

answerValue :: Judgment -> Double -> Value
answerValue j best = case judgmentKind j of
  JudgeBoolean {} -> Bool (best >= 0.5)
  JudgeChoice labels -> case drop (round best) labels of
    (l, _) : _ -> String l
    [] -> Null
  JudgeOrdered _ -> toJSON best

compactEvidence :: Judgment -> FieldEvidence -> Value
compactEvidence _ = \case
  FieldNoul (NoulEvidence p) -> toJSON (roundTo 3 p)
  FieldChoice (ChoiceEvidence ps _) -> toJSON (Map.map (roundTo 3) ps)
  FieldScore (ScoreEvidence ps _) ->
    let total = V.sum ps
     in toJSON (roundTo 2 (if total > 0 then sum [fromIntegral k * p | (k, p) <- zip [0 :: Int ..] (V.toList ps)] / total else 0))

compactCorrected :: Corrected -> Value
compactCorrected = \case
  CorrectedNoul p -> toJSON (roundTo 3 p)
  CorrectedChoice ps -> toJSON (Map.fromList [(l, roundTo 3 p) | (l, p) <- ps])
  CorrectedScore v -> toJSON (roundTo 2 v)

roundTo :: Int -> Double -> Double
roundTo digits x = fromIntegral (round (x * 10 ^ digits) :: Integer) / 10 ^ digits

-- ---------------------------------------------------------------------------
-- Selection
-- ---------------------------------------------------------------------------

type Assignment = Map Text FieldOption

-- | Choose per output between the student's answer, the recalibrated answer and
-- the combined answer by greedy search on the check set; drop questions no
-- chosen combiner uses; measure the returned program on the check set; fall
-- back to the best choice without side questions, or the student, when it does
-- not strictly beat the student.
selectAndBuild :: forall es i o. (Effects es) => Engine es i o -> Maybe ([(o, o)] -> Double) -> [SideQuestion] -> Dataset i o -> Eff es (CompiledProgram i o, SideQuestionsReport)
selectAndBuild e datasetMetric qs checkSet = do
  when (datasetSize checkSet == 0) (throwError (ValidationFailure "side questions: the check set is empty"))
  either (throwError . ValidationFailure) pure (validateSideQuestions (eOutputs e) qs)
  halted <- newIORef False
  probed <- if null qs then pure Nothing else probeList e qs
  when (not (null qs) && not (isJust probed)) (writeIORef halted True)
  memo <- newIORef Map.empty
  let names = map judgmentField (eFields e)
      fitted = maybe Map.empty probeFits probed
      sideCombiner f = (\(FieldFit c _ _) -> c) <$> Map.lookup f fitted
      usable f = maybe False (any ((> 1e-6) . abs) . combinerSideWeights) (sideCombiner f)
      available f = StudentAnswer : [ReanchorOnly | Map.member f (eReanchored e)] ++ [WithSideQuestions | usable f]
      settingsOf assignment = Map.fromList [(f, s) | (f, ReanchorOnly) <- Map.toList assignment, Just s <- [Map.lookup f (eReanchored e)]]
      combinersOf assignment = Map.fromList [(f, c) | (f, WithSideQuestions) <- Map.toList assignment, Just c <- [sideCombiner f]]
      programOf assignment =
        let usesSide = WithSideQuestions `elem` Map.elems assignment
         in configured e (if usesSide then qs else []) (combinersOf assignment) (settingsOf assignment)
      expected = [o | Example _ o <- datasetExamples checkSet]
      valueOf pass = case datasetMetric of
        Just dm | all isJust (passOutputs pass), length (passOutputs pass) == length expected -> dm (zip expected (catMaybes (passOutputs pass)))
        _ -> mean (passScores pass)
      scoreProgram role program = do
        pass <- runPass e role program (datasetExamples checkSet) pure
        case pass of
          Nothing -> writeIORef halted True >> pure Nothing
          Just p -> pure (Just (valueOf p, passId p))
      scoreOf assignment = do
        known <- Map.lookup assignment <$> readIORef memo
        case known of
          Just r -> pure (Just r)
          Nothing -> do
            r <- scoreProgram ("check: " <> describe assignment) (programOf assignment)
            mapM_ (modifyIORef' memo . Map.insert assignment) r
            pure r
      studentAssignment = Map.fromList [(f, StudentAnswer) | f <- names]
      everywhere opt = Map.fromList [(f, if opt `elem` available f then opt else StudentAnswer) | f <- names]
      offered opt = any (\f -> opt `elem` available f) names
      metricLabel = maybe "mean metric" (const "dataset metric") datasetMetric
      penaltiesOf = Map.map (\(FieldFit _ c _) -> c) fitted
  base <- scoreOf studentAssignment
  case base of
    Nothing -> do
      setSelectedCandidate (eSession e) Nothing "side questions: budget exhausted before the student was scored on the check set"
      calls <- engineDecisionCalls e
      pure (CompiledProgram (eStudent e), (stoppedReport names metricLabel) {decisionCalls = calls, check = CheckScores (datasetSize checkSet) 0 Nothing Nothing 0 metricLabel})
    Just studentResult@(studentScore, _) -> do
      reanchorScore <- if offered ReanchorOnly then fmap fst <$> scoreOf (everywhere ReanchorOnly) else pure Nothing
      sideScore <- if offered WithSideQuestions then fmap fst <$> scoreOf (everywhere WithSideQuestions) else pure Nothing
      let attempt f (current, best@(s, _)) o
            | Map.lookup f current == Just o = pure (current, best)
            | otherwise = do
                let candidate = Map.insert f o current
                r <- scoreOf candidate
                pure $ case r of
                  Just r'@(s', _) | s' > s + 1e-12 -> (candidate, r')
                  _ -> (current, best)
          visit state f = foldM (attempt f) state [o | o <- [StudentAnswer, ReanchorOnly, WithSideQuestions], o `elem` available f]
          rounds :: Int -> (Assignment, (Double, CandidateId)) -> Eff es (Assignment, (Double, CandidateId))
          rounds k state
            | k >= 2 = pure state
            | otherwise = do
                state' <- foldM visit state names
                if fst state' == fst state then pure state' else rounds (k + 1) state'
      (assignment, result) <- rounds 0 (studentAssignment, studentResult)
      let fallback = do
            known <- readIORef memo
            let plain = [(a, r) | (a, r@(s, _)) <- Map.toList known, WithSideQuestions `notElem` Map.elems a, s > studentScore + 1e-12]
                ranked = sortOn (\(a, (s, _)) -> (Down s, length (filter (/= StudentAnswer) (Map.elems a)))) plain
            pure $ case ranked of
              (a, r) : _ -> (a, programOf a, [], Map.empty, r)
              [] -> (studentAssignment, eStudent e, [], Map.empty, studentResult)
          sideFields = [f | (f, WithSideQuestions) <- Map.toList assignment]
      (finalAssignment, finalProgram, finalQuestions, finalCombiners, (finalScore, finalId)) <-
        if null sideFields
          then pure (assignment, programOf assignment, [], Map.empty, result)
          else do
            let combs = combinersOf assignment
                keep = [k | k <- [0 .. length qs - 1], any (\c -> any (\(k', w) -> k' == k && abs w > 1e-6) (zip [0 ..] (combinerSideWeights c))) (Map.elems combs)]
            if length keep == length qs
              then pure (assignment, programOf assignment, qs, combs, result)
              else do
                let kept = [qs !! k | k <- keep]
                    shrunk = Map.map (keepSideQuestions keep) combs
                    program = configured e kept shrunk (settingsOf assignment)
                measured <- scoreProgram "check: returned program" program
                case measured of
                  Just r@(s, _) | s > studentScore + 1e-12 -> pure (assignment, program, kept, shrunk, r)
                  _ -> fallback
      setSelection (eSession e) "side questions: per-output choice on held-out check examples" R.qualityPolicy
      setSelectedCandidate (eSession e) (Just finalId) "side questions: the returned program, measured on the check set"
      calls <- engineDecisionCalls e
      stopped <- (||) <$> readIORef halted <*> sessionStopped (eSession e)
      pure
        ( CompiledProgram finalProgram,
          SideQuestionsReport
            { chosen = finalAssignment,
              check = CheckScores (datasetSize checkSet) studentScore reanchorScore sideScore finalScore metricLabel,
              questions = finalQuestions,
              weights = Map.map combinerSideWeights finalCombiners,
              reanchored = settingsOf finalAssignment,
              penalties = penaltiesOf,
              decisionCalls = calls,
              stoppedEarly = stopped,
              acceptedLists = 0,
              searchScores = [],
              proposerCalls = 0
            }
        )
  where
    describe assignment = T.intercalate ", " [f <> "=" <> T.pack (show o) | (f, o) <- Map.toList assignment]

mean :: [Double] -> Double
mean [] = 0
mean xs = sum xs / fromIntegral (length xs)

-- | The report of a run that returns the student because the budget ran out.
stoppedReport :: [Text] -> Text -> SideQuestionsReport
stoppedReport names metricLabel =
  SideQuestionsReport
    { chosen = Map.fromList [(f, StudentAnswer) | f <- names],
      check = CheckScores 0 0 Nothing Nothing 0 metricLabel,
      questions = [],
      weights = Map.empty,
      reanchored = Map.empty,
      penalties = Map.empty,
      decisionCalls = 0,
      stoppedEarly = True,
      acceptedLists = 0,
      searchScores = [],
      proposerCalls = 0
    }

-- | A deterministic shuffle: repeatedly draw a remaining position with a
-- linear congruential generator seeded by @seed@.
seededShuffle :: Int -> [a] -> [a]
seededShuffle seed = go (fromIntegral seed * 2654435761 + 7)
  where
    go :: Word64 -> [a] -> [a]
    go _ [] = []
    go s xs =
      let s' = s * 6364136223846793005 + 1442695040888963407
          ix = fromIntegral ((s' `div` 65536) `mod` fromIntegral (length xs))
          (a, b) = splitAt ix xs
       in case b of
            y : ys -> y : go s' (a ++ ys)
            [] -> []
