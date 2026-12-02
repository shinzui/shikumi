-- | Fitting one decision output's combiner from metric scores. Pure: no model
-- calls. The caller supplies, per example and in the same order, the output's
-- evidence, the side questions' yes-probabilities and an /answer-score row/: the
-- metric's score for every possible answer (no then yes for a yes/no, each label
-- in declared order for a choice, each level for a score).
--
-- Features come from core's 'originalFeatures' and predictions from core's
-- 'applyCombiner', so fitting and running can never disagree.
module Shikumi.Optimize.SideQuestions.Fit
  ( ClassWeight (..),
    FitOptions (..),
    defaultFitOptions,
    FoldFits (..),
    FieldFit (..),
    penaltyGrid,
    metricTargets,
    bestAnswers,
    assignFolds,
    fitField,
    reanchorSetting,
  )
where

import Data.List (nub, sort, sortOn)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Vector qualified as V
import Data.Word (Word64)
import GHC.Generics (Generic)
import Shikumi.Decision (FieldEvidence (..), Judgment (..), JudgmentKind (..), ScoreEvidence (..))
import Shikumi.Decision.Setting (DecisionSetting (..))
import Shikumi.Decision.Side (ChoiceRow (..), Combiner (..), Corrected (..), applyCombiner, applyKnots, featureEpsilon, identityCombiner, originalFeatures)
import Shikumi.Optimize.SideQuestions.Regression (Fitted (..), l1Logistic, l1Multinomial, lasso)

-- | Row weighting by class for yes/no and choice fits.
data ClassWeight
  = UniformClasses
  | -- | Multiply each row's weight by @rows / (classes * rowsInItsClass)@.
    BalancedClasses
  deriving stock (Eq, Show, Generic)

data FitOptions = FitOptions
  { -- | The logistic @C@ (inverse penalty); 'Nothing' chooses it from
    -- 'penaltyGrid' by cross-fitted loss.
    penalty :: !(Maybe Double),
    classWeight :: !ClassWeight,
    -- | One fold index per example, from 'assignFolds'. Enables cross-fitting,
    -- penalty choice and score knots.
    folds :: !(Maybe [Int]),
    -- | Score only: the cuts answers will be read against; default 0.5, 1.5, ...
    targetCuts :: !(Maybe [Double])
  }
  deriving stock (Eq, Show, Generic)

-- | Choose the penalty, uniform classes, no folds, default cuts.
defaultFitOptions :: FitOptions
defaultFitOptions = FitOptions Nothing UniformClasses Nothing Nothing

-- | The combiners fitted without each fold: @foldCombiners !! k@ was fitted on
-- every example whose @assignment@ is not @k@.
data FoldFits = FoldFits {assignment :: ![Int], foldCombiners :: ![Combiner]}
  deriving stock (Eq, Show, Generic)

data FieldFit = FieldFit {combiner :: !Combiner, chosenPenalty :: !Double, foldFits :: !(Maybe FoldFits)}
  deriving stock (Eq, Show, Generic)

-- | The candidate values of @C@ when the penalty is chosen by cross-fitting.
penaltyGrid :: [Double]
penaltyGrid = [0.01, 0.03, 0.1, 0.3, 1, 3, 10]

-- ---------------------------------------------------------------------------
-- Targets
-- ---------------------------------------------------------------------------

-- | Regression rows @(exampleIndex, target, weight)@ from an answer-score
-- table. Yes/no and choice: one row per answer that beats the example's worst
-- answer, weighted by the margin. Score: one row per example at its best level
-- (the mean of tied levels), weighted by the spread. Examples whose answers all
-- score the same are left out. Weights are scaled to a mean of one.
metricTargets :: JudgmentKind -> [[Double]] -> [(Int, Double, Double)]
metricTargets kind table = [(i, t, w / meanWeight) | (i, t, w) <- raw]
  where
    raw = case kind of
      JudgeOrdered _ ->
        [ (i, tiedBest row, spread)
        | (i, row) <- zip [0 ..] table,
          not (null row),
          let spread = maximum row - minimum row,
          spread > 1e-12
        ]
      _ ->
        [ (i, fromIntegral a, margin)
        | (i, row) <- zip [0 ..] table,
          not (null row),
          let worst = minimum row,
          (a, score) <- zip [0 :: Int ..] row,
          let margin = score - worst,
          margin > 1e-12
        ]
    meanWeight = case raw of
      [] -> 1
      _ -> sum [w | (_, _, w) <- raw] / fromIntegral (length raw)

-- | The best answer per example: the first highest-scoring index for yes/no
-- and choice, the mean of the tied best levels for a score.
bestAnswers :: JudgmentKind -> [[Double]] -> [Double]
bestAnswers kind = map best
  where
    best [] = 0
    best row = case kind of
      JudgeOrdered _ -> tiedBest row
      _ -> fromIntegral (fst (foldl1 (\a b -> if snd b > snd a then b else a) (zip [0 :: Int ..] row)))

tiedBest :: [Double] -> Double
tiedBest row =
  let top = maximum row
      tied = [fromIntegral i | (i, x) <- zip [0 :: Int ..] row, abs (x - top) <= 1e-8 + 1e-5 * abs top]
   in sum tied / fromIntegral (length tied)

-- | A fold index per example, spreading each label evenly: shuffle with a
-- generator seeded by @seed@, stable-sort by label, assign round-robin over
-- @min requested n@ folds. 'Nothing' when fewer than two folds are possible.
assignFolds :: Int -> Int -> [Double] -> Maybe [Int]
assignFolds seed requested labels
  | k < 2 = Nothing
  | otherwise = Just (map snd (sortOn fst [(i, pos `mod` k) | (pos, i) <- zip [0 :: Int ..] ordered]))
  where
    n = length labels
    k = min requested n
    labelV = V.fromList labels
    ordered = sortOn (labelV V.!) (shuffle (fromIntegral seed * 2654435761 + 1) [0 .. n - 1])
    shuffle :: Word64 -> [Int] -> [Int]
    shuffle _ [] = []
    shuffle s xs =
      let s' = s * 6364136223846793005 + 1442695040888963407
          ix = fromIntegral ((s' `div` 65536) `mod` fromIntegral (length xs))
          (a, b) = splitAt ix xs
       in case b of y : ys -> y : shuffle s' (a ++ ys); [] -> []

-- ---------------------------------------------------------------------------
-- Fitting
-- ---------------------------------------------------------------------------

-- | Fit one output's combiner: choose the penalty, fit on all examples, and,
-- when folds are given, fit one combiner per fold on the other folds' examples.
-- A score fitted with folds also gets knots from its cross-fitted values. The
-- list arguments are, per example: the output's evidence, the side questions'
-- yes-probabilities, and the answer-score row.
fitField :: FitOptions -> Judgment -> [FieldEvidence] -> [[Double]] -> [[Double]] -> Either Text FieldFit
fitField opts@(FitOptions supplied cw foldsOpt _) j evidence sides table = do
  let n = length evidence
  if length sides /= n || length table /= n then Left (judgmentField j <> ": evidence, side answers and scores must have one entry per example") else pure ()
  case foldsOpt of
    Just fs | length fs /= n || any (< 0) fs -> Left (judgmentField j <> ": folds must have one non-negative entry per example")
    _ -> pure ()
  feats <- V.fromList <$> traverse (\(ev, s) -> (++ s) <$> originalFeatures j ev) (zip evidence sides)
  let tableV = V.fromList table
      evidenceV = V.fromList evidence
      sidesV = V.fromList sides
      nSide = case sides of s : _ -> length s; [] -> 0
      fitOn c ixs = fitCombiner c cw j nSide [feats V.! i | i <- ixs] [tableV V.! i | i <- ixs]
      every = [0 .. n - 1]
      perFoldAt c fs = [fitOn c [i | (i, f) <- zip every fs, f /= k] | k <- [0 .. maximum (0 : map (+ 1) fs) - 1]]
      crossPredict perFold fs =
        traverse (\(i, k) -> applyCombiner j (perFold !! k) (evidenceV V.! i) (sidesV V.! i)) (zip every fs)
  c <- case (supplied, foldsOpt) of
    (Just c, _) -> Right c
    (Nothing, Just fs) | nSide > 0 -> do
      scored <- traverse (\c -> (\preds -> (c, fitLosses (judgmentKind j) table preds)) <$> crossPredict (perFoldAt c fs) fs) penaltyGrid
      Right (oneStandardError scored)
    _ -> Right 1
  let full = fitOn c every
  case foldsOpt of
    Nothing -> Right (FieldFit full c Nothing)
    Just fs -> do
      let perFold = perFoldAt c fs
      case judgmentKind j of
        JudgeOrdered levels -> do
          values <- crossPredict perFold fs
          let ks = fitKnots (length levels) (fromMaybe (defaultCuts (length levels)) (targetCuts opts)) table [v | CorrectedScore v <- values]
          Right (FieldFit (withKnots ks full) c (Just (FoldFits fs (map (withKnots ks) perFold))))
        _ -> Right (FieldFit full c (Just (FoldFits fs perFold)))

defaultCuts :: Int -> [Double]
defaultCuts levels = [fromIntegral k + 0.5 | k <- [0 .. levels - 2]]

withKnots :: [(Double, Double)] -> Combiner -> Combiner
withKnots ks = \case
  ScoreCombiner w sw b _ -> ScoreCombiner w sw b ks
  other -> other

roundTo :: Int -> Double -> Double
roundTo digits x = fromInteger (round (x * 10 ^ digits)) / 10 ^ digits

-- | Fit on the given feature rows and answer-score rows.
fitCombiner :: Double -> ClassWeight -> Judgment -> Int -> [[Double]] -> [[Double]] -> Combiner
fitCombiner c cw j nSide feats table = case judgmentKind j of
  JudgeBoolean {}
    | length present < 2 -> identity
    | otherwise ->
        let Fitted ws b = l1Logistic c rows [t > 0.5 | t <- targets] (balance weights)
         in NoulCombiner (headOr ws) (drop 1 ws) b
  JudgeChoice labels
    | length present < 2 -> identity
    | otherwise ->
        let k = length labels
            index = Map.fromList (zip present [0 :: Int ..])
            fits = l1Multinomial c (length present) rows [index Map.! round t | t <- targets] (balance weights)
         in ChoiceCombiner
              [ case Map.lookup a index of
                  Just cls -> let Fitted ws b = fits !! cls in ChoiceRow l (take k ws) (drop k ws) b
                  Nothing -> ChoiceRow l (replicate k 0) (replicate nSide 0) (-1000)
              | (a, (l, _)) <- zip [0 :: Int ..] labels
              ]
  JudgeOrdered _
    | null rowsT -> identity
    | otherwise ->
        let Fitted ws b = lasso (1 / (c * fromIntegral (length rowsT))) rows targets weights
         in ScoreCombiner (headOr ws) (drop 1 ws) b []
  where
    identity = identityCombiner j nSide
    rowsT = metricTargets (judgmentKind j) table
    featV = V.fromList feats
    rows = [featV V.! i | (i, _, _) <- rowsT]
    targets = [t | (_, t, _) <- rowsT]
    weights = [w | (_, _, w) <- rowsT]
    present = nub (sort [round t :: Int | t <- targets])
    headOr = \case x : _ -> x; [] -> 0
    balance ws = case cw of
      UniformClasses -> ws
      BalancedClasses ->
        let total = fromIntegral (length targets) :: Double
            classes = fromIntegral (length present)
            count t = fromIntegral (length (filter (== (round t :: Int)) (map round targets)))
         in [w * total / (classes * count t) | (w, t) <- zip ws targets]

-- | The strongest penalty (smallest @C@) whose cross-fitted loss is within one
-- standard error of the lowest loss: glmnet's @lambda.1se@ rule, which keeps
-- the fit sparse when weaker penalties gain only noise. Losses are compared
-- after rounding to six digits, so ties go to the stronger penalty.
oneStandardError :: [(Double, [(Double, Double)])] -> Double
oneStandardError scored = case sortOn fst [(roundTo 6 m, c) | (c, m, _) <- stats] of
  [] -> 1
  (best, _) : _ ->
    let se = maximum (0 : [e | (_, m, e) <- stats, roundTo 6 m == best])
     in minimum (1e300 : [c | (c, m, _) <- stats, roundTo 6 m <= best + se])
  where
    stats = [(c, m, e) | (c, ls) <- scored, let (m, e) = weightedMeanAndError ls]

-- | The weighted mean of @(loss, weight)@ pairs and its standard error, using
-- Kish's effective sample size.
weightedMeanAndError :: [(Double, Double)] -> (Double, Double)
weightedMeanAndError ls
  | total <= 0 = (0, 0)
  | otherwise = (m, if effective > 1 then sqrt (variance / effective) else 0)
  where
    total = sum (map snd ls)
    m = sum [l * w | (l, w) <- ls] / total
    variance = sum [w * (l - m) ^ (2 :: Int) | (l, w) <- ls] / total
    effective = total * total / sum [w * w | (_, w) <- ls]

-- | Per 'metricTargets' row, the loss of the prediction and the row's weight.
fitLosses :: JudgmentKind -> [[Double]] -> [Corrected] -> [(Double, Double)]
fitLosses kind table preds = [(loss (predV V.! i) t, w) | (i, t, w) <- rowsT]
  where
    rowsT = metricTargets kind table
    predV = V.fromList preds
    loss predicted t = case predicted of
      CorrectedNoul p ->
        let q = max featureEpsilon (min (1 - featureEpsilon) p)
         in negate (t * log q + (1 - t) * log (1 - q))
      CorrectedChoice ps -> negate (log (max featureEpsilon (min 1 (maybe 0 snd (lookupIndex (round t) ps)))))
      CorrectedScore v -> (v - t) ^ (2 :: Int)
    lookupIndex :: Int -> [a] -> Maybe a
    lookupIndex i xs = case drop i xs of x : _ | i >= 0 -> Just x; _ -> Nothing

-- | Score knots by coordinate search over quantiles of the cross-fitted values.
-- Each fitted cut is paired with its target cut; a move is kept only when the
-- mean table score of the levels the examples land on rises. Empty when the
-- target cuts are already best.
fitKnots :: Int -> [Double] -> [[Double]] -> [Double] -> [(Double, Double)]
fitKnots levels target table values
  | null values || null target = []
  | otherwise = if cuts == target then [] else zip cuts target
  where
    top = fromIntegral (levels - 1)
    tableV = V.fromList (map V.fromList table)
    quality cs =
      let ks = zip cs target
          scored = [row V.!? length (filter (<= mapped) target) | (row, v) <- zip (V.toList tableV) values, let mapped = max 0 (min top (applyKnots ks v))]
       in sum (map (fromMaybe 0) scored) / fromIntegral (length values)
    grid = nub (sort (map (roundTo 4) (quantiles values [0.01 + 0.98 * fromIntegral i / 48 | i <- [0 .. 48 :: Int]]) ++ target))
    cuts = search (3 :: Int) target (quality target)
    search 0 cs _ = cs
    search rounds cs best =
      let (cs', best', improved) = foldl coordinate (cs, best, False) [0 .. length cs - 1]
       in if improved then search (rounds - 1) cs' best' else cs'
    coordinate (cs, best, improved) jx =
      let lo = if jx == 0 then -1 / 0 else cs !! (jx - 1)
          hi = if jx + 1 < length cs then cs !! (jx + 1) else 1 / 0
       in foldl
            ( \(cur, b, imp) g ->
                if lo < g && g < hi && g /= cur !! jx
                  then
                    let trial = take jx cur ++ [g] ++ drop (jx + 1) cur
                        s = quality trial
                     in if s > b + 1e-12 then (trial, s, True) else (cur, b, imp)
                  else (cur, b, imp)
            )
            (cs, best, improved)
            grid

-- | Linearly interpolated quantiles, as numpy's default.
quantiles :: [Double] -> [Double] -> [Double]
quantiles values qs = map at qs
  where
    xs = V.fromList (sort values)
    n = V.length xs
    at q =
      let h = q * fromIntegral (n - 1)
          lo = floor h :: Int
          hiIx = min (n - 1) (lo + 1)
       in (xs V.! lo) + (h - fromIntegral lo) * ((xs V.! hiIx) - (xs V.! lo))

-- ---------------------------------------------------------------------------
-- Recalibration without side questions
-- ---------------------------------------------------------------------------

-- | The best plain decision setting for this output with no side questions, or
-- 'Nothing' when the fit says the model's answer should be reversed, which no
-- setting can express. Yes/no and score convert the side-free combiner exactly;
-- choice fits one shared positive scale on the log-probabilities plus a bias
-- per label and converts the biases into weights.
reanchorSetting :: FitOptions -> Judgment -> [FieldEvidence] -> [[Double]] -> Either Text (Maybe DecisionSetting)
reanchorSetting opts j evidence table = case judgmentKind j of
  JudgeBoolean {} -> do
    FieldFit comb _ _ <- fitField opts j evidence noSides table
    case comb of
      NoulCombiner slope _ bias
        | slope < 0 -> Right Nothing
        | slope == 0 -> Right (Just (NoulSetting (if bias >= 0 then 0 else 1)))
        | otherwise -> Right (Just (NoulSetting (1 / (1 + exp (bias / slope)))))
      _ -> Left (judgmentField j <> ": unexpected combiner kind")
  JudgeOrdered levels -> do
    FieldFit comb _ _ <- fitField opts j evidence noSides table
    let count = length levels
        top = fromIntegral (count - 1)
        target = fromMaybe (defaultCuts count) (targetCuts opts)
        value x = case applyCombiner j comb (FieldScore (ScoreEvidence (V.fromList (levelVector count x)) Nothing)) [] of
          Right (CorrectedScore v) -> Right v
          Right _ -> Left (judgmentField j <> ": unexpected corrected kind")
          Left e -> Left e
        invert tc = do
          atLow <- value 0
          atHigh <- value top
          if atLow >= tc
            then Right 0
            else
              if atHigh < tc
                then Right top
                else bisect (60 :: Int) 0 top
          where
            bisect 0 _ hi = Right hi
            bisect k lo hi = do
              let mid = (lo + hi) / 2
              v <- value mid
              if v >= tc then bisect (k - 1) lo mid else bisect (k - 1) mid hi
    case comb of
      ScoreCombiner slope _ _ _
        | slope < 0 -> Right Nothing
        | otherwise -> Just . ScoreSetting . strictlyInside top <$> traverse invert target
      _ -> Left (judgmentField j <> ": unexpected combiner kind")
  JudgeChoice labels -> do
    feats <- traverse (originalFeatures j) evidence
    let rowsT = metricTargets (judgmentKind j) table
    Right $ case rowsT of
      [] -> Nothing
      _ ->
        let featV = V.fromList feats
            total = sum [w | (_, _, w) <- rowsT]
            samples = [(featV V.! i, round t, w / total) | (i, t, w) <- rowsT]
            (scale, biases) = choiceScale (length labels) samples
         in if scale <= 1e-6
              then Nothing
              else
                let logw = map (/ scale) biases
                    top = maximum logw
                 in Just (ChoiceSetting (Map.fromList (zip (map fst labels) [exp (x - top) | x <- logw])))
  where
    noSides = map (const []) evidence

-- | A probability vector over the levels whose mean index is @x@.
levelVector :: Int -> Double -> [Double]
levelVector count x
  | lo >= count - 1 = replicate (count - 1) 0 ++ [1]
  | otherwise = [if i == lo then 1 - frac else if i == lo + 1 then frac else 0 | i <- [0 .. count - 1]]
  where
    lo = max 0 (floor x)
    frac = x - fromIntegral lo

-- | Force cuts strictly inside @(0, top)@ and strictly increasing.
strictlyInside :: Double -> [Double] -> [Double]
strictlyInside top cuts = backward (forward cuts)
  where
    eps = 1e-6
    forward = go Nothing
      where
        go _ [] = []
        go prev (x : xs) =
          let x0 = min (max x eps) (top - eps)
              x1 = maybe x0 (\p -> if x0 <= p then p + eps else x0) prev
           in x1 : go (Just x1) xs
    backward xs = reverse (go Nothing (reverse xs))
      where
        go _ [] = []
        go next (x : rest) =
          let x' = maybe (min x (top - eps)) (\nx -> if x >= nx then nx - eps else x) next
           in x' : go (Just x') rest

-- | Fit @softmax (scale * logp + bias)@ to the target labels by gradient
-- descent with backtracking, with a small ridge on the biases. Each sample is
-- (log-probability features, target label, normalized weight).
choiceScale :: Int -> [([Double], Int, Double)] -> (Double, [Double])
choiceScale k samples = go (0 :: Int) 1 (1, replicate k 0)
  where
    ridge = 1e-3
    objective (scale, bias) =
      sum [w * (logSumExp zs - zs !! y) | (l, y, w) <- samples, let zs = zipWith (\li bi -> scale * li + bi) l bias]
        + ridge * sum (map (^ (2 :: Int)) bias)
    gradient (scale, bias) =
      let parts =
            [ (sum (zipWith (*) d l), d)
            | (l, y, w) <- samples,
              let zs = zipWith (\li bi -> scale * li + bi) l bias
                  m = maximum zs
                  es = map (\z -> exp (z - m)) zs
                  ps = map (/ sum es) es
                  d = [w * (p - (if i == y then 1 else 0)) | (i, p) <- zip [0 ..] ps]
            ]
          gScale = sum (map fst parts)
          gBias = zipWith (+) (foldr (zipWith (+) . snd) (replicate k 0) parts) (map (* (2 * ridge)) bias)
       in (gScale, gBias)
    go iter t theta@(scale, bias)
      | iter >= 2000 = theta
      | otherwise =
          let (gs, gb) = gradient theta
              norm2 = gs * gs + sum (map (^ (2 :: Int)) gb)
              f0 = objective theta
              try s = (scale - s * gs, zipWith (\b g -> b - s * g) bias gb)
              backtrack :: Int -> Double -> Maybe (Double, (Double, [Double]))
              backtrack n s
                | n >= 60 = Nothing
                | objective (try s) <= f0 - 1e-4 * s * norm2 = Just (s, try s)
                | otherwise = backtrack (n + 1) (s / 2)
           in case backtrack 0 t of
                Nothing -> theta
                Just (s, next@(scale', bias'))
                  | maximum (abs (scale' - scale) : zipWith (\a b -> abs (a - b)) bias' bias) < 1e-8 -> next
                  | otherwise -> go (iter + 1) (min 1e6 (s * 2)) next
    logSumExp zs = let m = maximum zs in m + log (sum (map (\z -> exp (z - m)) zs))
