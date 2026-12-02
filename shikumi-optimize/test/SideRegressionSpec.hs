module SideRegressionSpec (tests, uniforms, mix) where

import Data.Bits (shiftR, xor)
import Data.Word (Word64)
import Shikumi.Optimize.SideQuestions.Regression
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

-- | A deterministic stream of uniforms in [0, 1): a Weyl sequence passed
-- through the SplitMix64 finalizer, so streams from nearby seeds are unrelated.
uniforms :: Word64 -> [Double]
uniforms seed = [toUnit (mix (mix seed + fromIntegral i * 0x9e3779b97f4a7c15)) | i <- [1 :: Int ..]]
  where
    toUnit s = fromIntegral (s `shiftR` 11) / 9007199254740992

mix :: Word64 -> Word64
mix z0 =
  let z1 = (z0 `xor` (z0 `shiftR` 30)) * 0xbf58476d1ce4e5b9
      z2 = (z1 `xor` (z1 `shiftR` 27)) * 0x94d049bb133111eb
   in z2 `xor` (z2 `shiftR` 31)

chunks :: Int -> [a] -> [[a]]
chunks k xs = case splitAt k xs of
  (a, rest) | length a == k -> a : chunks k rest
  _ -> []

-- | Rows of four features in [-1, 1]: two predictive, one weakly related, one noise.
features :: Word64 -> Int -> [[Double]]
features seed n = take n (chunks 4 (map (\u -> 2 * u - 1) (uniforms seed)))

rowWeights :: Word64 -> Int -> [Double]
rowWeights seed n = take n (map (+ 0.5) (uniforms seed))

linearTargets :: [[Double]] -> [Double]
linearTargets rows = [2 * a - b + 0.3 + 0.2 * (u - 0.5) | ([a, b, _, _], u) <- zip rows (uniforms 99)]

logisticLabels :: [[Double]] -> [Bool]
logisticLabels rows = [u < 1 / (1 + exp (negate (3 * a - 2 * b + 0.5))) | ([a, b, _, _], u) <- zip rows (uniforms 7)]

multinomialLabels :: [[Double]] -> [Int]
multinomialLabels rows = [pick u [2 * a, 2 * b, 0.4] | ([a, b, _, _], u) <- zip rows (uniforms 11)]
  where
    pick u zs =
      let es = map exp zs
          cum = scanl1 (+) (map (/ sum es) es)
       in length (takeWhile (< u) cum)

gapBelow :: Problem -> [Fitted] -> IO ()
gapBelow problem fits = do
  let g = optimalityGap problem fits
  assertBool ("optimality gap " <> show g <> " for " <> show fits) (g < 1e-5)

close :: Double -> Double -> Bool
close a b = abs (a - b) < 1e-7

closeFits :: [Fitted] -> [Fitted] -> Bool
closeFits xs ys = length xs == length ys && and [and (zipWith close a b) && close c d | (Fitted a c, Fitted b d) <- zip xs ys]

tests :: TestTree
tests =
  testGroup
    "SideRegression"
    [ testCase "lasso meets the optimality conditions across penalties" $ do
        let rows = features 1 150
            ys = linearTargets rows
            ws = rowWeights 2 150
        mapM_ (\alpha -> gapBelow (LassoProblem alpha rows ys ws) [lasso alpha rows ys ws]) [0.001, 0.01, 0.1],
      testCase "lasso: a huge penalty leaves the weighted mean" $ do
        let rows = features 1 150
            ys = linearTargets rows
            ws = rowWeights 2 150
            Fitted b c = lasso 100 rows ys ws
        b @?= [0, 0, 0, 0]
        assertBool (show c) (close c (sum (zipWith (*) ws ys) / sum ws)),
      testCase "lasso: noise gets exactly zero, signal does not" $ do
        let rows = features 1 150
            Fitted b _ = lasso 0.05 rows (linearTargets rows) (rowWeights 2 150)
        assertBool (show b) (b !! 0 /= 0 && b !! 1 /= 0)
        b !! 3 @?= 0.0,
      testCase "lasso: zero-weight rows do not change the answer" $ do
        let rows = features 1 150
            extra = features 5 20
            ys = linearTargets rows
            base = lasso 0.01 rows ys (rowWeights 2 150)
            padded = lasso 0.01 (rows ++ extra) (ys ++ replicate 20 50) (rowWeights 2 150 ++ replicate 20 0)
        assertBool (show (base, padded)) (closeFits [base] [padded]),
      testCase "logistic meets the optimality conditions across penalties" $ do
        let rows = features 3 200
            ls = logisticLabels rows
            ws = rowWeights 4 200
        mapM_ (\c -> gapBelow (LogisticProblem c rows ls ws) [l1Logistic c rows ls ws]) [0.1, 1, 10],
      testCase "logistic: a huge penalty leaves the weighted base rate" $ do
        let rows = features 3 200
            ls = logisticLabels rows
            ws = rowWeights 4 200
            Fitted b c = l1Logistic 1e-6 rows ls ws
            yes = sum [w | (w, True) <- zip ws ls]
            no = sum [w | (w, False) <- zip ws ls]
        b @?= [0, 0, 0, 0]
        assertBool (show c) (abs (c - log (yes / no)) < 1e-6),
      testCase "logistic: noise gets exactly zero, signal does not" $ do
        let rows = features 3 200
            Fitted b _ = l1Logistic 0.1 rows (logisticLabels rows) (rowWeights 4 200)
        assertBool (show b) (b !! 0 > 0 && b !! 1 < 0)
        b !! 3 @?= 0.0,
      testCase "logistic: zero-weight rows do not change the answer" $ do
        let rows = features 3 200
            extra = features 6 20
            ls = logisticLabels rows
            base = l1Logistic 1 rows ls (rowWeights 4 200)
            padded = l1Logistic 1 (rows ++ extra) (ls ++ replicate 20 True) (rowWeights 4 200 ++ replicate 20 0)
        assertBool (show (base, padded)) (closeFits [base] [padded]),
      testCase "multinomial meets the optimality conditions across penalties" $ do
        let rows = features 8 240
            ls = multinomialLabels rows
            ws = rowWeights 9 240
        mapM_ (\c -> gapBelow (MultinomialProblem c 3 rows ls ws) (l1Multinomial c 3 rows ls ws)) [0.1, 1, 10],
      testCase "multinomial: a huge penalty leaves the class log-frequencies" $ do
        let rows = features 8 240
            ls = multinomialLabels rows
            ws = rowWeights 9 240
            fits = l1Multinomial 1e-6 3 rows ls ws
            mass k = sum [w | (w, l) <- zip ws ls, l == k]
            cs = [c | Fitted _ c <- fits]
        [b | Fitted b _ <- fits] @?= replicate 3 [0, 0, 0, 0]
        assertBool (show cs) (abs ((cs !! 1 - cs !! 0) - log (mass 1 / mass 0)) < 1e-6 && abs ((cs !! 2 - cs !! 0) - log (mass 2 / mass 0)) < 1e-6),
      testCase "multinomial: noise gets exactly zero in every class; an absent class is pinned low" $ do
        let rows = features 8 240
            fits = l1Multinomial 0.05 4 rows (multinomialLabels rows) (rowWeights 9 240)
        [b !! 3 | Fitted b _ <- fits] @?= [0, 0, 0, 0]
        assertBool "signal" (any (\(Fitted b _) -> b !! 0 /= 0) fits)
        fits !! 3 @?= Fitted [0, 0, 0, 0] (-1000),
      testCase "multinomial: zero-weight rows do not change the answer" $ do
        let rows = features 8 240
            extra = features 10 20
            ls = multinomialLabels rows
            base = l1Multinomial 1 3 rows ls (rowWeights 9 240)
            padded = l1Multinomial 1 3 (rows ++ extra) (ls ++ replicate 20 2) (rowWeights 9 240 ++ replicate 20 0)
            -- Intercepts are identified only up to a shared constant.
            shift fs = case fs of Fitted _ c0 : _ -> [Fitted b (c - c0) | Fitted b c <- fs]; [] -> []
        assertBool (show (base, padded)) (closeFits (shift base) (shift padded))
    ]
