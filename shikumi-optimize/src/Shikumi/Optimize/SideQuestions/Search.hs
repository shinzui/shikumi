{-# LANGUAGE ScopedTypeVariables #-}

-- | The reflection search over side-question lists: propose a list from the
-- examples the program gets wrong, measure it on search examples, show the
-- reflection model the result, and propose again; then select through the
-- engine on held-out check examples.
module Shikumi.Optimize.SideQuestions.Search
  ( findSideQuestionsWith,
    findSideQuestions,
  )
where

import Control.Monad (when)
import Data.List (sortOn)
import Data.Ord (Down (..))
import Effectful (Eff, (:>))
import Effectful.Concurrent (Concurrent)
import Effectful.Error.Static (Error, throwError)
import Effectful.Prim (Prim)
import Shikumi.Compile.Types (CompiledProgram (..))
import Shikumi.Decision (judgmentField)
import Shikumi.Decision.Side (SideQuestion (..))
import Shikumi.Effect.Time (Time)
import Shikumi.Error (ShikumiError (..))
import Shikumi.Eval (Dataset, Metric, dataset, datasetExamples)
import Shikumi.Eval.Evaluate (tryShikumi)
import Shikumi.LLM (LLM)
import Shikumi.Optimize.Execution
import Shikumi.Optimize.SideQuestions.Config
import Shikumi.Optimize.SideQuestions.Engine
import Shikumi.Optimize.SideQuestions.Propose
import Shikumi.Optimize.Types (ConfiguredOptimizer (..))
import Shikumi.Program (Program, runProgram)
import Shikumi.Routing (withModel)
import Shikumi.Schema (field)

-- | One list measured on the search examples.
data Candidate = Candidate {candidateQuestions :: ![SideQuestion], candidateMean :: !Double, candidateWeights :: ![Double]}

-- | Search for side questions with a reflection proposer and return the
-- selected program. The training examples are split, with shuffles seeded by
-- the session's @deterministicSeed@, into a fit set (combiners are fitted on
-- it), search examples (lists are compared on them) and check examples (the
-- final per-output selection uses them): see t'SideQuestionsConfig'.
--
-- Up to 'maxProposals' times: the list with the highest mean search score so far
-- (the earliest on ties) is the parent; a batch of fit rows is scored with it;
-- the proposer sees the task, the decision outputs, the parent's questions with
-- their weights and those rows worst first; its questions are cleaned; a new,
-- non-empty list is measured on the search examples. A failed proposer call is
-- counted and skipped. The search stops early when the session's budget runs
-- out. The list with the best mean search score (fewer questions, then the
-- earliest, on ties) goes through 'selectAndBuild'.
findSideQuestionsWith ::
  forall es i o.
  (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es) =>
  SideQuestionsConfig i o ->
  Program ProposeIn ProposeOut ->
  SearchSession es ->
  Dataset i o ->
  Metric o ->
  Program i o ->
  Eff es (CompiledProgram i o, SideQuestionsReport)
findSideQuestionsWith config proposer session train metric program = do
  let SideQuestionsConfig checkConfigured validationConfigured fraction maxQ proposals batch pen cw folds dm reflection = config
      seed = deterministicSeed (sessionLimits session)
      exs = datasetExamples train
      n = length exs
  either throwError pure (checkQuestions program [])
  let (fitExamples, validationExamples) = case validationConfigured of
        Just v -> (exs, datasetExamples v)
        Nothing ->
          let held = take (n `div` 3) (seededShuffle seed [0 .. n - 1])
           in ([x | (k, x) <- zip [0 ..] exs, k `notElem` held], [x | (k, x) <- zip [0 ..] exs, k `elem` held])
      (searchExamples, checkExamples, shared) = case checkConfigured of
        Just c -> (validationExamples, datasetExamples c, False)
        Nothing ->
          let count = round (fraction * fromIntegral (length validationExamples)) :: Int
              checkIx = take count (seededShuffle (seed + 1) [0 .. length validationExamples - 1])
           in if count == 0
                then (validationExamples, validationExamples, True)
                else ([x | (k, x) <- zip [0 ..] validationExamples, k `notElem` checkIx], [x | (k, x) <- zip [0 ..] validationExamples, k `elem` checkIx], False)
      label = maybe "mean metric" (const "dataset metric") dm <> if shared then " (check set shared with search)" else ""
      relabel (compiled, report) = (compiled, report {check = (check report) {metricName = label}})
  when (null fitExamples) (throwError (ValidationFailure "side questions: the fit set is empty"))
  when (null searchExamples) (throwError (ValidationFailure "side questions: the search set is empty"))
  when (null checkExamples) (throwError (ValidationFailure "side questions: the check set is empty"))
  built <- newEngine (EngineOptions pen cw folds) session metric program (dataset fitExamples)
  case built of
    Nothing -> do
      setSelectedCandidate session Nothing "side questions: budget exhausted before the engine was built"
      pure (CompiledProgram program, stoppedReport [] label)
    Just e -> do
      let outputs = engineDecisionFields e
          names = map judgmentField outputs
          cap = maybe (if length outputs > 1 then 15 else 10) id maxQ
          searchSet = HeldOut (dataset searchExamples)
          fitSize = engineFitSize e
          measure qs = fmap (\ev -> Candidate qs (mean (scores ev)) (sideWeights ev)) <$> evaluateList e qs searchSet
          sameList a b = [(i, t, f) | SideQuestion _ i t f <- a] == [(i, t, f) | SideQuestion _ i t f <- b]
          propose :: Int -> [Candidate] -> Int -> Eff es ([Candidate], Int)
          propose k candidates calls
            | k >= proposals = pure (candidates, calls)
            | otherwise = do
                halted <- sessionStopped session
                if halted
                  then pure (candidates, calls)
                  else do
                    let parent = bestBy (\(i, c) -> (Down (candidateMean c), i)) candidates
                        rowsIx = take (min batch fitSize) (seededShuffle (seed + k + 2) [0 .. fitSize - 1])
                    parentRows <- evaluateList e (candidateQuestions parent) (FitRows rowsIx)
                    case parentRows of
                      Nothing -> pure (candidates, calls)
                      Just ev -> do
                        let input =
                              ProposeIn
                                (field (renderTask (engineTaskState e)))
                                (field (renderQuestion outputs))
                                (field (renderQuestionsSoFar (candidateQuestions parent) (candidateWeights parent)))
                                (field (renderExamples (rows ev)))
                                cap
                        reply <- tryShikumi (maybe id withModel reflection (runProgram proposer input))
                        let cleaned = case reply of
                              Right (ProposeOut _ _ proposed) -> cleanQuestions cap names proposed
                              Left _ -> []
                        if null cleaned || any (sameList cleaned . candidateQuestions) candidates
                          then propose (k + 1) candidates (calls + 1)
                          else do
                            measured <- measure cleaned
                            case measured of
                              Nothing -> pure (candidates, calls + 1)
                              Just c -> propose (k + 1) (candidates ++ [c]) (calls + 1)
      first <- measure []
      case first of
        Nothing -> relabel <$> selectAndBuild e dm [] (dataset checkExamples)
        Just c0 -> do
          (candidates, calls) <- propose 0 [c0] 0
          let best = bestBy (\(i, c) -> (Down (candidateMean c), length (candidateQuestions c), i)) candidates
          (compiled, report) <- selectAndBuild e dm (candidateQuestions best) (dataset checkExamples)
          pure (relabel (compiled, report {acceptedLists = length candidates - 1, searchScores = map candidateMean candidates, proposerCalls = calls}))
  where
    mean [] = 0
    mean xs = sum xs / fromIntegral (length xs)
    bestBy :: (Ord k) => ((Int, Candidate) -> k) -> [Candidate] -> Candidate
    bestBy key cs = case sortOn key (zip [0 ..] cs) of
      (_, c) : _ -> c
      [] -> Candidate [] 0 []

-- | 'findSideQuestionsWith' as a configured optimizer, discarding the report.
findSideQuestions :: SideQuestionsConfig i o -> Program ProposeIn ProposeOut -> ConfiguredOptimizer i o
findSideQuestions config proposer = ConfiguredOptimizer $ \session ds metric program -> fst <$> findSideQuestionsWith config proposer session ds metric program
