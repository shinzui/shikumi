module SideFitSpec (tests) where

import Data.Aeson (toJSON)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Vector qualified as V
import Data.Word (Word64)
import Shikumi.Decision
import Shikumi.Decision.Setting (DecisionSetting (..), validateSetting)
import Shikumi.Decision.Side
import Shikumi.Optimize.SideQuestions.Fit
import SideRegressionSpec (mix, uniforms)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

noulJ :: Judgment
noulJ = Judgment "urgent" Nothing (JudgeBoolean Nothing Nothing)

choiceJ :: Judgment
choiceJ = Judgment "category" Nothing (JudgeChoice [("billing", Nothing), ("technical", Nothing), ("other", Nothing)])

scoreJ :: Judgment
scoreJ = Judgment "severity" Nothing (JudgeOrdered (map (\t -> toJSON (t :: Text)) ["None", "Minor", "Major", "Blocking"]))

expectRight :: (Show e) => Either e a -> IO a
expectRight = either (\e -> assertFailure (show e) >> error "unreachable") pure

-- | Draws in [0,1) for example @i@, slot @k@, from one seed.
draw :: Word64 -> Int -> Int -> Double
draw seed i k = case uniforms (mix (mix (mix seed + fromIntegral i) + fromIntegral k)) of u : _ -> u; [] -> 0

clamp :: Double -> Double
clamp = max 0.001 . min 0.999

-- | A planted yes/no problem: an uninformative model, one side question right
-- nine times in ten, one random side question; a 0/1 table.
plantedNoul :: Int -> ([Bool], [FieldEvidence], [[Double]], [[Double]])
plantedNoul n = unzip4 [example i | i <- [0 .. n - 1]]
  where
    example i =
      let y = draw 1 i 0 < 0.5
          p = 0.4 + 0.2 * draw 2 i 0
          agrees = draw 3 i 0 < 0.9
          s1 = if y == agrees then 0.9 else 0.1
          s2 = draw 4 i 0
       in (y, FieldNoul (NoulEvidence p), [s1, s2], [if y then 0 else 1, if y then 1 else 0])

unzip4 :: [(a, b, c, d)] -> ([a], [b], [c], [d])
unzip4 xs = ([a | (a, _, _, _) <- xs], [b | (_, b, _, _) <- xs], [c | (_, _, c, _) <- xs], [d | (_, _, _, d) <- xs])

-- | Predict every example with the combiner fitted without its fold.
crossFitted :: Judgment -> FieldFit -> [FieldEvidence] -> [[Double]] -> IO [Corrected]
crossFitted j (FieldFit _ _ fits) evidence sides = case fits of
  Just (FoldFits assignment perFold) ->
    expectRight (traverse (\(k, ev, s) -> applyCombiner j (perFold !! k) ev s) (zip3 assignment evidence sides))
  Nothing -> assertFailure "expected fold fits" >> pure []

foldsFor :: Judgment -> [[Double]] -> [Int]
foldsFor j table = fromMaybe [] (assignFolds 0 5 (bestAnswers (judgmentKind j) table))

argmax :: [Double] -> Int
argmax xs = snd (maximum (zip xs [0 ..]))

tests :: TestTree
tests =
  testGroup
    "SideFit"
    [ testCase "metric targets: a 0/1 metric gives one unit row per example" $ do
        metricTargets (judgmentKind noulJ) [[0, 1], [1, 0], [1, 1]] @?= [(0, 1, 1), (1, 0, 1)]
        metricTargets (judgmentKind choiceJ) [[0, 1, 0], [0, 0, 1]] @?= [(0, 1, 1), (1, 2, 1)],
      testCase "metric targets: margins weight every better answer, scaled to mean one" $ do
        metricTargets (judgmentKind choiceJ) [[0, 0.5, 1]] @?= [(0, 1, 2 / 3), (0, 2, 4 / 3)]
        metricTargets (judgmentKind scoreJ) [[0, 1, 1, 0], [0.2, 0.2, 0.2, 0.2], [3, 2, 1, 0]] @?= [(0, 1.5, 1 / 2), (2, 0, 3 / 2)]
        bestAnswers (judgmentKind scoreJ) [[0, 1, 1, 0]] @?= [1.5]
        bestAnswers (judgmentKind choiceJ) [[0, 1, 1]] @?= [1],
      testCase "folds spread each label and need two folds" $ do
        assignFolds 0 5 [0] @?= Nothing
        case assignFolds 3 4 (concat (replicate 10 [0, 1])) of
          Just fs -> do
            length fs @?= 20
            let count k l = length [() | (f, l') <- zip fs (cycle [0, 1 :: Int]), f == k, l' == l]
            assertBool (show fs) (and [count k l `elem` [2, 3] | k <- [0 .. 3], l <- [0, 1]])
          Nothing -> assertFailure "expected folds",
      testCase "a single target class yields the identity combiner" $ do
        FieldFit c _ _ <- expectRight (fitField defaultFitOptions noulJ (replicate 4 (FieldNoul (NoulEvidence 0.3))) (replicate 4 [0.5]) (replicate 4 [0, 1]))
        c @?= identityCombiner noulJ 1,
      testCase "noul: planted question earns weight, noise earns zero at a moderate penalty" $ do
        let (labels, evidence, sides, table) = plantedNoul 200
            fs = foldsFor noulJ table
        fit@(FieldFit c chosen _) <- expectRight (fitField defaultFitOptions {folds = Just fs} noulJ evidence sides table)
        assertBool (show chosen) (chosen `elem` penaltyGrid)
        case combinerSideWeights c of
          [w1, w2] -> assertBool (show (chosen, c)) (w1 > 0 && abs w2 < w1 / 3)
          ws -> assertFailure (show ws)
        validateCombiner noulJ 2 c @?= Right ()
        preds <- crossFitted noulJ fit evidence sides
        let right = length [() | (CorrectedNoul p, y) <- zip preds labels, (p >= 0.5) == y]
        assertBool (show right) (fromIntegral right / 200 > (0.8 :: Double))
        FieldFit moderate _ _ <- expectRight (fitField defaultFitOptions {penalty = Just 0.1} noulJ evidence sides table)
        case combinerSideWeights moderate of
          [w1, w2] -> do
            assertBool (show moderate) (w1 > 0)
            w2 @?= 0.0
          ws -> assertFailure (show ws),
      testCase "choice: planted questions earn weight, noise earns zero at a moderate penalty" $ do
        let n = 150
            example i =
              let t = floor (3 * draw 11 i 0) :: Int
                  raw = [0.2 + draw 12 i k | k <- [0 .. 2]]
                  ps = Map.fromList (zip ["billing", "technical", "other"] (map (/ sum raw) raw))
                  agrees k = draw (13 + fromIntegral k) i 0 < 0.9
                  planted k = if (t == k) == agrees k then 0.9 else 0.1
               in (t, FieldChoice (ChoiceEvidence ps Nothing), [planted 0, planted 1, draw 16 i 0], [if a == t then 1 else 0 | a <- [0 .. 2]])
            (labels, evidence, sides, table) = unzip4 (map example [0 .. n - 1])
            fs = foldsFor choiceJ table
        fit@(FieldFit c chosen _) <- expectRight (fitField defaultFitOptions {folds = Just fs} choiceJ evidence sides table)
        case combinerSideWeights c of
          [w1, w2, w3] -> assertBool (show (chosen, c)) (w1 > 0 && w2 > 0 && w3 < min w1 w2 / 3)
          ws -> assertFailure (show ws)
        validateCombiner choiceJ 3 c @?= Right ()
        preds <- crossFitted choiceJ fit evidence sides
        let right = length [() | (CorrectedChoice ps, t) <- zip preds labels, argmax (map snd ps) == t]
        assertBool (show right) (fromIntegral right / fromIntegral n > (0.8 :: Double))
        FieldFit moderate _ _ <- expectRight (fitField defaultFitOptions {penalty = Just 0.1} choiceJ evidence sides table)
        case combinerSideWeights moderate of
          [w1, w2, w3] -> do
            assertBool (show moderate) (w1 > 0 && w2 > 0)
            w3 @?= 0.0
          ws -> assertFailure (show ws),
      testCase "score: planted question earns weight, noise earns zero at a moderate penalty, knots help" $ do
        let n = 240
            example i =
              let t = floor (4 * draw 21 i 0) :: Int
                  raw = [0.2 + draw 22 i k | k <- [0 .. 3]]
                  s1 = clamp (fromIntegral t / 3 + 0.5 * (draw 23 i 0 - 0.5))
               in (t, FieldScore (ScoreEvidence (V.fromList (map (/ sum raw) raw)) Nothing), [s1, draw 24 i 0], [1 - abs (fromIntegral (a - t)) / 3 | a <- [0 .. 3 :: Int]])
            (_, evidence, sides, table) = unzip4 (map example [0 .. n - 1])
            fs = foldsFor scoreJ table
        fit@(FieldFit c chosen foldFits) <- expectRight (fitField defaultFitOptions {folds = Just fs} scoreJ evidence sides table)
        case combinerSideWeights c of
          [w1, w2] -> assertBool (show (chosen, c)) (w1 > 0 && abs w2 < w1 / 3)
          ws -> assertFailure (show ws)
        validateCombiner scoreJ 2 c @?= Right ()
        FieldFit moderate _ _ <- expectRight (fitField defaultFitOptions {penalty = Just 0.1} scoreJ evidence sides table)
        case combinerSideWeights moderate of
          [w1, w2] -> do
            assertBool (show moderate) (w1 > 0)
            w2 @?= 0.0
          ws -> assertFailure (show ws)
        withKnots <- crossFitted scoreJ fit evidence sides
        let stripped = case foldFits of
              Just (FoldFits a cs) -> Just (FoldFits a [ScoreCombiner w sw b [] | ScoreCombiner w sw b _ <- cs])
              Nothing -> Nothing
        withoutKnots <- crossFitted scoreJ (FieldFit c 1 stripped) evidence sides
        let quality preds = sum [row !! length (filter (<= v) [0.5, 1.5, 2.5]) | (CorrectedScore v, row) <- zip preds table] / fromIntegral n :: Double
        case c of
          ScoreCombiner _ _ _ ks -> assertBool "knots were fitted" (not (null ks))
          _ -> assertFailure "expected a score combiner"
        assertBool (show (quality withKnots, quality withoutKnots)) (quality withKnots > quality withoutKnots),
      testCase "noul recalibration finds the separating probability" $ do
        let n = 400
            example i =
              let p = clamp (draw 31 i 0)
                  z = 4 * (log (p / (1 - p)) - log (0.3 / 0.7))
                  y = draw 32 i 0 < 1 / (1 + exp (negate z))
               in (FieldNoul (NoulEvidence p), [if y then 0 else 1, if y then 1 else 0])
            (evidence, table) = unzip (map example [0 .. n - 1])
        setting <- expectRight (reanchorSetting defaultFitOptions noulJ evidence table)
        case setting of
          Just s@(NoulSetting t) -> do
            assertBool (show t) (abs (t - 0.3) < 0.05)
            validateSetting noulJ s @?= Right s
          other -> assertFailure (show other),
      testCase "evidence that points the wrong way cannot be recalibrated" $ do
        let n = 200
            example i =
              let p = clamp (draw 41 i 0)
                  y = p < 0.5
               in (FieldNoul (NoulEvidence p), [if y then 0 else 1, if y then 1 else 0])
            (evidence, table) = unzip (map example [0 .. n - 1])
        result <- expectRight (reanchorSetting defaultFitOptions noulJ evidence table)
        result @?= Nothing,
      testCase "choice recalibration raises the weight of an under-rated label" $ do
        let n = 300
            example i =
              let t = floor (3 * draw 51 i 0) :: Int
                  raw = [(if k == t then 1.5 else 0.5) * (0.5 + draw 52 i k) * (if k == 2 then 0.3 else 1) | k <- [0 .. 2]]
                  ps = Map.fromList (zip ["billing", "technical", "other"] (map (/ sum raw) raw))
               in (FieldChoice (ChoiceEvidence ps Nothing), [if a == t then 1 else 0 | a <- [0 .. 2]])
            (evidence, table) = unzip (map example [0 .. n - 1])
        setting <- expectRight (reanchorSetting defaultFitOptions choiceJ evidence table)
        case setting of
          Just s@(ChoiceSetting ws) -> do
            assertBool (show ws) (ws Map.! "other" > ws Map.! "billing" && ws Map.! "other" > ws Map.! "technical")
            validateSetting choiceJ s @?= Right s
          other -> assertFailure (show other),
      testCase "score recalibration returns valid cuts" $ do
        let n = 240
            example i =
              let t = floor (4 * draw 61 i 0) :: Int
                  -- The model rates one level too low, except at the bottom.
                  shown = max 0 (t - 1)
                  raw = [if k == shown then 3 else 0.2 + draw 62 i k | k <- [0 .. 3]]
               in (FieldScore (ScoreEvidence (V.fromList (map (/ sum raw) raw)) Nothing), [1 - abs (fromIntegral (a - t)) / 3 | a <- [0 .. 3 :: Int]])
            (evidence, table) = unzip (map example [0 .. n - 1])
            fs = foldsFor scoreJ table
        setting <- expectRight (reanchorSetting defaultFitOptions {folds = Just fs} scoreJ evidence table)
        case setting of
          Just s@(ScoreSetting cuts) -> do
            validateSetting scoreJ s @?= Right s
            let quality cs = sum [row !! lvl | (FieldScore e, row) <- zip evidence table, Right (_, lvl) <- [deriveScore cs e]] / fromIntegral n :: Double
            assertBool (show (cuts, quality cuts, quality [0.5, 1.5, 2.5])) (quality cuts > quality [0.5, 1.5, 2.5])
          other -> assertFailure (show other)
    ]
