-- | Fit a fixed list of side questions against a metric.
--
-- A decision program can ask extra yes\/no questions (/side questions/) in the
-- same request as its own and blend their answers into an output through a
-- /combiner/. Given a list of side questions, a training set and a metric,
-- 'fitSideQuestionsWith' asks the model the questions on the training
-- examples, works out how well every possible answer would have scored, fits a
-- combiner per decision output, and then chooses per output, on held-out
-- /check/ examples, between the student's own answer, a recalibrated answer
-- with no side questions, and the combined answer. Questions no chosen
-- combiner uses are dropped from the returned program.
--
-- Supported programs have exactly one node with probability-backed decision
-- outputs, every output of that node is such a field, and the node runs once
-- per example; others are refused with 'ValidationFailure' before any request.
--
-- Sizing the session. A run needs about @1 + A + (k + 2) + 4 * F + 4@
-- candidate slots, where @A@ is the total number of possible answers across
-- the decision outputs, @k@ the fold count and @F@ the number of decision
-- outputs; set @candidateLimit@ to at least 500. For a single-node program it
-- sends about @2 * (fit + check) + check@ decision requests, each admitted as
-- one operation; every other pass is replayed and costs a candidate slot only.
-- When the budget runs out the student is returned unchanged and the report's
-- @stoppedEarly@ is set.
module Shikumi.Optimize.SideQuestions
  ( SideQuestionsConfig (..),
    defaultSideQuestionsConfig,
    fitSideQuestionsWith,
    fitSideQuestions,
    SideQuestionsReport (..),
    CheckScores (..),
    FieldOption (..),
    ClassWeight (..),
  )
where

import Control.Monad (when)
import Data.Text qualified as T
import Effectful (Eff, (:>))
import Effectful.Concurrent (Concurrent)
import Effectful.Error.Static (Error, throwError)
import Effectful.Prim (Prim)
import Shikumi.Compile.Types (CompiledProgram (..))
import Shikumi.Decision (judgmentField)
import Shikumi.Decision.Side (SideQuestion)
import Shikumi.Effect.Time (Time)
import Shikumi.Error (ShikumiError (..))
import Shikumi.Eval (Dataset, Metric, dataset, datasetExamples, datasetSize)
import Shikumi.LLM (LLM)
import Shikumi.Optimize.Execution
import Shikumi.Optimize.SideQuestions.Engine
import Shikumi.Optimize.SideQuestions.Fit (ClassWeight (..))
import Shikumi.Optimize.Types (ConfiguredOptimizer (..))
import Shikumi.Program (Program, nodeDecisionFieldsIndexed)

data SideQuestionsConfig i o = SideQuestionsConfig
  { -- | Held-out examples for the final comparison.
    checkSet :: !(Maybe (Dataset i o)),
    -- | Examples for the reflection search; used as the check set here when
    -- 'checkSet' is absent.
    validation :: !(Maybe (Dataset i o)),
    -- | Reflection search: the share of 'validation' held out as the check set.
    checkFraction :: !Double,
    -- | 'Nothing' means 10 for one decision output, 15 for several.
    maxQuestions :: !(Maybe Int),
    -- | Reflection search: proposals to make.
    maxProposals :: !Int,
    -- | Reflection search: fit rows shown per proposal.
    reflectionBatch :: !Int,
    -- | The logistic @C@; 'Nothing' chooses it per output by cross-fitting.
    penalty :: !(Maybe Double),
    classWeight :: !ClassWeight,
    foldCount :: !Int,
    -- | Scores @(expected, predicted)@ pairs; replaces the mean of the metric
    -- in the comparisons on the check set.
    datasetMetric :: !(Maybe ([(o, o)] -> Double))
  }

defaultSideQuestionsConfig :: SideQuestionsConfig i o
defaultSideQuestionsConfig = SideQuestionsConfig Nothing Nothing 0.5 Nothing 3 60 Nothing UniformClasses 5 Nothing

-- | Fit and select a fixed list of side questions. The check set is
-- 'checkSet', else 'validation', else a third of the training examples chosen
-- by a shuffle seeded with the session's @deterministicSeed@; combiners are fitted
-- on the rest of the training examples.
fitSideQuestionsWith ::
  (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es) =>
  SideQuestionsConfig i o ->
  [SideQuestion] ->
  SearchSession es ->
  Dataset i o ->
  Metric o ->
  Program i o ->
  Eff es (CompiledProgram i o, SideQuestionsReport)
fitSideQuestionsWith config qs session train metric program = do
  let SideQuestionsConfig checkConfigured validationConfigured _ maxQ _ _ pen cw folds dm = config
      outputs = case [js | js <- nodeDecisionFieldsIndexed program, not (null js)] of
        js : _ -> js
        [] -> []
      cap = maybe (if length outputs > 1 then 15 else 10) id maxQ
  either throwError pure (checkQuestions program qs)
  when (length qs > cap) (throwError (ValidationFailure ("side questions: at most " <> T.pack (show cap) <> " questions, got " <> T.pack (show (length qs)))))
  let exs = datasetExamples train
      seed = deterministicSeed (sessionLimits session)
      (fitExamples, checkData) = case (checkConfigured, validationConfigured) of
        (Just c, _) -> (exs, c)
        (Nothing, Just v) -> (exs, v)
        (Nothing, Nothing) ->
          let held = take (length exs `div` 3) (seededShuffle seed [0 .. length exs - 1])
           in ([x | (k, x) <- zip [0 ..] exs, k `notElem` held], dataset [x | (k, x) <- zip [0 ..] exs, k `elem` held])
  when (datasetSize checkData == 0) (throwError (ValidationFailure "side questions: the check set is empty"))
  engine <- newEngine (EngineOptions pen cw folds) session metric program (dataset fitExamples)
  case engine of
    Nothing -> do
      setSelectedCandidate session Nothing "side questions: budget exhausted before the engine was built"
      pure (CompiledProgram program, stoppedReport (map judgmentField outputs) (maybe "mean metric" (const "dataset metric") dm))
    Just e -> selectAndBuild e dm qs checkData

-- | 'fitSideQuestionsWith' as a configured optimizer, discarding the report.
fitSideQuestions :: SideQuestionsConfig i o -> [SideQuestion] -> ConfiguredOptimizer i o
fitSideQuestions config qs = ConfiguredOptimizer $ \session ds metric program -> fst <$> fitSideQuestionsWith config qs session ds metric program
