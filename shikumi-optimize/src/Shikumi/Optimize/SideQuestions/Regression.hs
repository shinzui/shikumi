-- | Small, deterministic sparse regressions for fitting side-question combiners.
--
-- Three problems, each with an unpenalized intercept and unstandardized
-- features:
--
--   * 'lasso': @(1 \/ (2 W)) * sum_i w_i (y_i - c - x_i . b)^2 + alpha * |b|_1@,
--     where @W@ is the sum of the row weights;
--   * 'l1Logistic': @|b|_1 + C * sum_i w_i * log (1 + exp (-s_i (c + x_i . b)))@
--     for labels @s_i@ of plus or minus one;
--   * 'l1Multinomial': one weight vector and intercept per class,
--     @sum_k |b_k|_1 + C * sum_i w_i * (-log softmax_i(y_i))@.
--
-- The lasso is solved by coordinate descent. The two logistic problems are
-- solved by Newton steps whose quadratic models are minimized by the same
-- coordinate descent (the method of glmnet), each step damped by a backtracking
-- line search on the true objective. Soft-thresholding gives exact zeros, which
-- is how a useless side question is recognized. 'optimalityGap' measures how far
-- a proposed solution is from the first-order optimality conditions, so the
-- solvers can be checked without a reference implementation.
module Shikumi.Optimize.SideQuestions.Regression
  ( Fitted (..),
    lasso,
    l1Logistic,
    l1Multinomial,
    Problem (..),
    optimalityGap,
  )
where

import Data.Vector qualified as V
import Data.Vector.Unboxed (Vector)
import Data.Vector.Unboxed qualified as U
import GHC.Generics (Generic)
import Numeric (log1p)

-- | One fitted linear predictor.
data Fitted = Fitted {weights :: ![Double], intercept :: !Double}
  deriving stock (Eq, Show, Generic)

-- | A regression problem, for 'optimalityGap'.
data Problem
  = -- | @alpha@, rows, targets, row weights.
    LassoProblem !Double ![[Double]] ![Double] ![Double]
  | -- | @C@, rows, labels, row weights.
    LogisticProblem !Double ![[Double]] ![Bool] ![Double]
  | -- | @C@, class count, rows, class per row, row weights.
    MultinomialProblem !Double !Int ![[Double]] ![Int] ![Double]
  deriving stock (Eq, Show, Generic)

-- ---------------------------------------------------------------------------
-- Columns and the shared weighted lasso
-- ---------------------------------------------------------------------------

-- | Column-major copy of the rows; @d@ is the width of the first row.
columns :: [[Double]] -> [Vector Double]
columns rows = case rows of
  [] -> []
  r : _ -> [U.fromList [x !! j | x <- rows] | j <- [0 .. length r - 1]]

width :: [[Double]] -> Int
width = \case [] -> 0; r : _ -> length r

-- | @eta_i = c + x_i . b@.
linear :: Int -> [Vector Double] -> [Double] -> Double -> Vector Double
linear n cols b c = foldl' (\acc (col, bj) -> if bj == 0 then acc else U.zipWith (\a x -> a + bj * x) acc col) (U.replicate n c) (zip cols b)

softThreshold :: Double -> Double -> Double
softThreshold x t
  | x > t = x - t
  | x < negate t = x + t
  | otherwise = 0

-- | Minimize @(1/2) sum_i h_i (z_i - c - x_i . b)^2 + lambda * |b|_1@ by cyclic
-- coordinate descent from @b0@, with the intercept unpenalized. Columns are
-- centred by their @h@-weighted means so the intercept separates, and the
-- sweeps use covariance updates: the weighted Gram matrix of the centred columns
-- is formed once, so a sweep costs @O(d^2)@ rather than @O(n d)@.
weightedLasso :: Double -> Int -> Double -> [Vector Double] -> Vector Double -> Vector Double -> [Double] -> ([Double], Double)
weightedLasso lambda maxSweeps tol cols z h b0
  | hsum <= 0 = (map (const 0) b0, 0)
  | otherwise = (bFinal, zbar - sum (zipWith (*) means bFinal))
  where
    d = length cols
    hsum = U.sum h
    wmean v = U.sum (U.zipWith (*) h v) / hsum
    means = map wmean cols
    centred = V.fromList (zipWith (\col m -> U.map (subtract m) col) cols means)
    zbar = wmean z
    zc = U.map (subtract zbar) z
    hx = V.map (U.zipWith (*) h) centred
    gram = V.generate d (\j -> U.generate d (\k -> U.sum (U.zipWith (*) (hx V.! j) (centred V.! k))))
    q = U.generate d (\j -> U.sum (U.zipWith (*) (hx V.! j) zc))
    start = U.fromList b0
    s0 = U.generate d (\j -> U.sum (U.zipWith (*) (gram V.! j) start))
    bFinal = U.toList (go 0 start s0)
    go :: Int -> Vector Double -> Vector Double -> Vector Double
    go sweep b s
      | sweep >= maxSweeps = b
      | otherwise =
          let (b', s', change) = foldl' step (b, s, 0) [0 .. d - 1]
           in if change < tol then b' else go (sweep + 1) b' s'
    step (b, s, change) j =
      let gjj = (gram V.! j) U.! j
          bj = b U.! j
          new
            | gjj <= 1e-300 = 0
            | otherwise = softThreshold ((q U.! j) - (s U.! j) + gjj * bj) lambda / gjj
          delta = new - bj
       in if delta == 0
            then (b, s, change)
            else (b U.// [(j, new)], U.zipWith (\si gk -> si + delta * gk) s (gram V.! j), max change (abs delta))

-- ---------------------------------------------------------------------------
-- Lasso
-- ---------------------------------------------------------------------------

-- | Weighted least squares with an L1 penalty @alpha@ on the weights:
-- @lasso alpha rows targets rowWeights@.
lasso :: Double -> [[Double]] -> [Double] -> [Double] -> Fitted
lasso alpha rows ys ws
  | total <= 0 || null rows = Fitted (replicate (width rows) 0) 0
  | otherwise = uncurry Fitted (weightedLasso alpha 10000 1e-12 (columns rows) (U.fromList ys) (U.fromList [w / total | w <- ws]) (replicate (width rows) 0))
  where
    total = sum ws

-- ---------------------------------------------------------------------------
-- Logistic regressions
-- ---------------------------------------------------------------------------

softplus :: Double -> Double
softplus z
  | z > 0 = z + log1p (exp (negate z))
  | otherwise = log1p (exp z)

sigmoid :: Double -> Double
sigmoid z
  | z >= 0 = 1 / (1 + exp (negate z))
  | otherwise = let e = exp z in e / (1 + e)

-- | Two-class logistic regression with an L1 penalty:
-- @l1Logistic c rows labels rowWeights@ minimizes
-- @|b|_1 + c * sum_i w_i * log (1 + exp (-s_i (intercept + x_i . b)))@.
l1Logistic :: Double -> [[Double]] -> [Bool] -> [Double] -> Fitted
l1Logistic c rows labels ws
  | null rows || c <= 0 = Fitted (replicate d 0) 0
  | otherwise = newton 0 (replicate d 0) 0
  where
    d = width rows
    n = length rows
    cols = columns rows
    y = U.fromList [if l then 1 else 0 | l <- labels]
    w = U.fromList ws
    lambda = 1 / c
    -- The objective divided by c: the smooth part plus lambda * |b|_1.
    objective b b0 = smooth (linear n cols b b0) + lambda * sum (map abs b)
    smooth eta = U.sum (U.zipWith3 (\wi yi e -> wi * softplus (if yi > 0 then negate e else e)) w y eta)
    newton :: Int -> [Double] -> Double -> Fitted
    newton iter b b0
      | iter >= 200 = Fitted b b0
      | otherwise =
          let eta = linear n cols b b0
              p = U.map sigmoid eta
              g = U.zipWith3 (\wi pi' yi -> wi * (pi' - yi)) w p y
              h = U.zipWith (\wi pi' -> wi * max (pi' * (1 - pi')) 1e-5) w p
              z = U.zipWith3 (\e gi hi -> if hi > 0 then e - gi / hi else e) eta g h
              (bNew, b0New) = weightedLasso lambda 10000 1e-13 cols z h b
              db = zipWith (-) bNew b
              db0 = b0New - b0
              gradDot = sum [U.sum (U.zipWith (*) g col) * dj | (col, dj) <- zip cols db] + U.sum g * db0
              decrease = gradDot + lambda * (sum (map abs bNew) - sum (map abs b))
              size = maximum (abs db0 : map abs db)
           in case lineSearch (objective b b0) decrease (\s -> (zipWith (\bj dj -> bj + s * dj) b db, b0 + s * db0)) (uncurry objective) of
                Nothing -> Fitted b b0
                Just ((b', b0'), s)
                  | s * size < 1e-11 -> Fitted b' b0'
                  | otherwise -> newton (iter + 1) b' b0'

-- | Many-class logistic regression with an L1 penalty:
-- @l1Multinomial c classes rows classPerRow rowWeights@ returns one t'Fitted'
-- per class. A class with no rows gets zero weights and an intercept of -1000.
l1Multinomial :: Double -> Int -> [[Double]] -> [Int] -> [Double] -> [Fitted]
l1Multinomial c k rows labels ws
  | null rows || c <= 0 || k <= 0 = replicate k (Fitted (replicate d 0) 0)
  | otherwise = [if cls `elem` present then fitted !! cls else Fitted (replicate d 0) (-1000) | cls <- [0 .. k - 1]]
  where
    d = width rows
    n = length rows
    cols = columns rows
    w = U.fromList ws
    present = [cls | cls <- [0 .. k - 1], cls `elem` labels]
    onehot cls = U.fromList [if l == cls then 1 else 0 | l <- labels]
    lambda = 1 / c
    initial = [Fitted (replicate d 0) (if cls `elem` present then 0 else -1000) | cls <- [0 .. k - 1]]
    labelV = U.fromList labels
    etas ps = [linear n cols b b0 | Fitted b b0 <- ps]
    -- The smooth part from the linear predictors of every class.
    smoothFrom es =
      let ev = V.fromList es
          lse = foldr1 (U.zipWith logAddExp) es
          picked = U.imap (\i l -> (ev V.! l) U.! i) labelV
       in U.sum (U.zipWith3 (\wi l e -> wi * (l - e)) w lse picked)
    l1 ps = lambda * sum [sum (map abs b) | Fitted b _ <- ps]
    fitted = sweeps 0 initial
    sweeps :: Int -> [Fitted] -> [Fitted]
    sweeps iter ps
      | iter >= 500 = ps
      | otherwise =
          let (ps', _) = foldl' updateClass (ps, etas ps) present
              centred = recentre ps'
              moved = maximum (0 : [max (abs (c1 - c0)) (maximum (0 : map abs (zipWith (-) b1 b0))) | (Fitted b0 c0, Fitted b1 c1) <- zip ps centred])
           in if moved < 1e-11 then centred else sweeps (iter + 1) centred
    -- The objective is unchanged by a shift shared by every present class's
    -- intercept; pin that direction so convergence is measurable.
    recentre ps =
      let shift = sum [c | (cls, Fitted _ c) <- zip [0 ..] ps, cls `elem` present] / fromIntegral (length present)
       in [if cls `elem` present then Fitted b (c - shift) else f | (cls, f@(Fitted b c)) <- zip [0 :: Int ..] ps]
    -- One damped Newton step on a single class, holding the others fixed. The
    -- quadratic model uses that class's exact block Hessian.
    updateClass (ps, es) cls =
      let lse = foldr1 (U.zipWith logAddExp) es
          Fitted b b0 = ps !! cls
          eta = es !! cls
          p = U.zipWith (\e l -> exp (e - l)) eta lse
          y = onehot cls
          g = U.zipWith3 (\wi pi' yi -> wi * (pi' - yi)) w p y
          h = U.zipWith (\wi pi' -> wi * max (pi' * (1 - pi')) 1e-5) w p
          z = U.zipWith3 (\e gi hi -> if hi > 0 then e - gi / hi else e) eta g h
          (bNew, b0New) = weightedLasso lambda 10000 1e-13 cols z h b
          db = zipWith (-) bNew b
          db0 = b0New - b0
          dEta = linear n cols db db0
          gradDot = U.sum (U.zipWith (*) g dEta)
          decrease = gradDot + lambda * (sum (map abs bNew) - sum (map abs b))
          penaltyRest = l1 ps - lambda * sum (map abs b)
          trial s =
            let b' = zipWith (\bj dj -> bj + s * dj) b db
                eta' = U.zipWith (\e de -> e + s * de) eta dEta
             in (b', b0 + s * db0, eta')
          value (b', _, eta') = smoothFrom (replaceAt cls eta' es) + penaltyRest + lambda * sum (map abs b')
       in case lineSearch (smoothFrom es + l1 ps) decrease trial value of
            Nothing -> (ps, es)
            Just ((b', c', eta'), _) -> (replaceAt cls (Fitted b' c') ps, replaceAt cls eta' es)

replaceAt :: Int -> a -> [a] -> [a]
replaceAt i x xs = [if j == i then x else y | (j, y) <- zip [0 ..] xs]

logAddExp :: Double -> Double -> Double
logAddExp a b
  | a >= b = a + log1p (exp (b - a))
  | otherwise = b + log1p (exp (a - b))

-- | Backtracking from a full step. Accept the first step size @s@ whose
-- objective is at most @f0 + 1e-4 * s * decrease@; give up after 60 halvings.
lineSearch :: Double -> Double -> (Double -> a) -> (a -> Double) -> Maybe (a, Double)
lineSearch f0 decrease at value = go (0 :: Int) 1
  where
    go k s
      | k >= 60 = Nothing
      | decrease >= 0 = Nothing
      | not (isNaN f) && f <= f0 + 1e-4 * s * decrease + 1e-14 * abs f0 = Just (point, s)
      | otherwise = go (k + 1) (s / 2)
      where
        point = at s
        f = value point

-- ---------------------------------------------------------------------------
-- Optimality
-- ---------------------------------------------------------------------------

-- | The largest violation of the first-order optimality conditions of a
-- proposed solution, on the objective as stated for each problem: for a nonzero
-- weight the gradient of the smooth part must equal minus the penalty times the
-- weight's sign; for a zero weight its absolute value must not exceed the
-- penalty; every intercept's gradient must be zero. For a multinomial problem,
-- classes with no rows are skipped.
optimalityGap :: Problem -> [Fitted] -> Double
optimalityGap problem fits = case (problem, fits) of
  (LassoProblem alpha rows ys ws, [Fitted b b0]) ->
    let total = sum ws
        r = [y - b0 - dot x b | (x, y) <- zip rows ys]
        gradB = [negate (sum [w * xj * ri | (w, xj, ri) <- zip3 ws (map (!! j) rows) r]) / total | j <- [0 .. length b - 1]]
        gradC = negate (sum (zipWith (*) ws r)) / total
     in maximum (abs gradC : zipWith (violation alpha) b gradB)
  (LogisticProblem c rows labels ws, [Fitted b b0]) ->
    let resid = [c * w * (sigmoid (b0 + dot x b) - (if l then 1 else 0)) | (x, l, w) <- zip3 rows labels ws]
        gradB = [sum [ri * (x !! j) | (x, ri) <- zip rows resid] | j <- [0 .. length b - 1]]
     in maximum (abs (sum resid) : zipWith (violation 1) b gradB)
  (MultinomialProblem c k rows labels ws, _)
    | length fits == k ->
        let etas = [[b0 + dot x b | Fitted b b0 <- fits] | x <- rows]
            probs = [let m = maximum e; ex = map (\v -> exp (v - m)) e in map (/ sum ex) ex | e <- etas]
            classGap cls =
              let Fitted b _ = fits !! cls
                  resid = [c * w * (p !! cls - (if l == cls then 1 else 0)) | (p, l, w) <- zip3 probs labels ws]
                  gradB = [sum [ri * (x !! j) | (x, ri) <- zip rows resid] | j <- [0 .. length b - 1]]
               in maximum (abs (sum resid) : zipWith (violation 1) b gradB)
         in maximum (0 : [classGap cls | cls <- [0 .. k - 1], cls `elem` labels])
  _ -> 1 / 0
  where
    dot x b = sum (zipWith (*) x b)
    violation penalty bj g
      | bj > 0 = abs (g + penalty)
      | bj < 0 = abs (g - penalty)
      | otherwise = max 0 (abs g - penalty)
