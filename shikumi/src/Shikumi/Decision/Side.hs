-- | Side questions and combiners: extra yes/no questions a decision node asks in
-- its one request, and the small local formulas that blend their answers into
-- the answer of one of the node's real outputs.
--
-- Everything here is pure. A t'SideQuestion' is rendered into the request as an
-- ordinary yes/no judgment ('sideJudgment'); a t'Combiner' is applied after the
-- response is retrieved ('applyCombiner') and never enters request identity.
-- The feature rules ('originalFeatures') are the single definition shared with
-- the fitting code in @shikumi-optimize@, which must not restate them.
module Shikumi.Decision.Side
  ( -- * Side questions
    SideQuestion (..),
    sideJudgment,
    validateSideQuestions,
    maxSideQuestions,

    -- * Combiners
    Combiner (..),
    ChoiceRow (..),
    Corrected (..),
    featureEpsilon,
    originalFeatures,
    identityCombiner,
    combinerSideWeights,
    keepSideQuestions,
    validateCombiner,
    applyCombiner,
    applyKnots,
  )
where

import Data.Aeson (FromJSON (..), ToJSON (..), Value (..), object, withObject, (.:), (.:?), (.=))
import Data.Aeson.Types (Parser)
import Data.Char (isAsciiLower, isDigit)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Vector qualified as V
import GHC.Generics (Generic)
import Shikumi.Decision (ChoiceEvidence (..), FieldEvidence (..), Judgment (..), JudgmentKind (..), NoulEvidence (..), ScoreEvidence (..))

-- ---------------------------------------------------------------------------
-- Side questions
-- ---------------------------------------------------------------------------

-- | A yes/no question asked alongside a node's own outputs. The optional
-- criteria describe what a yes and a no mean. JSON: an object with @name@,
-- @instructions@ and optional @true@ and @false@.
data SideQuestion = SideQuestion
  { name :: !Text,
    instructions :: !Text,
    whenTrue :: !(Maybe Text),
    whenFalse :: !(Maybe Text)
  }
  deriving stock (Eq, Ord, Show, Generic)

instance ToJSON SideQuestion where
  toJSON (SideQuestion n i t f) =
    object (["name" .= n, "instructions" .= i] ++ ["true" .= c | Just c <- [t]] ++ ["false" .= c | Just c <- [f]])

instance FromJSON SideQuestion where
  parseJSON = withObject "SideQuestion" $ \o ->
    SideQuestion <$> o .: "name" <*> o .: "instructions" <*> o .:? "true" <*> o .:? "false"

-- | The judgment a side question is asked as: a yes/no question whose criteria
-- are the question's optional texts.
sideJudgment :: SideQuestion -> Judgment
sideJudgment (SideQuestion n i t f) = Judgment n (Just i) (JudgeBoolean (String <$> t) (String <$> f))

-- | The most side questions one node may ask. TypeSafe documents no per-request
-- question limit; this is Shikumi's own bound on an untrusted list.
maxSideQuestions :: Int
maxSideQuestions = 32

-- | Check a node's side questions against its output field names: each name
-- matches @[a-z][a-z0-9_]{0,39}@, is unique and is not an output field; each
-- question has non-blank instructions; there are at most 'maxSideQuestions'.
validateSideQuestions :: [Text] -> [SideQuestion] -> Either Text ()
validateSideQuestions outputs questions = do
  if length questions > maxSideQuestions
    then Left ("side questions: at most " <> T.pack (show maxSideQuestions) <> " are allowed, got " <> T.pack (show (length questions)))
    else pure ()
  mapM_ check (zip [0 :: Int ..] questions)
  where
    names = map (\(SideQuestion n _ _ _) -> n) questions
    check (ix, SideQuestion n i _ _)
      | not (validName n) = bad n "name must match [a-z][a-z0-9_]{0,39}"
      | n `elem` take ix names = bad n "name is repeated"
      | n `elem` outputs = bad n "name reuses an output field name"
      | T.null (T.strip i) = bad n "instructions must not be blank"
      | otherwise = Right ()
    bad n rule = Left ("side question " <> n <> ": " <> rule)

validName :: Text -> Bool
validName n = case T.uncons n of
  Just (c, rest) -> isAsciiLower c && T.length rest <= 39 && T.all (\x -> isAsciiLower x || isDigit x || x == '_') rest
  Nothing -> False

-- ---------------------------------------------------------------------------
-- Combiners
-- ---------------------------------------------------------------------------

-- | A local formula that turns one output's evidence plus the side questions'
-- yes-probabilities into a corrected answer. One constructor per decision kind.
-- JSON: an object tagged with @kind@ equal to @noul@, @choice@ or @score@.
data Combiner
  = -- | @sigmoid (originalWeight * logit p + sideWeights . sides + intercept)@.
    NoulCombiner {originalWeight :: !Double, sideWeights :: ![Double], intercept :: !Double}
  | -- | One row per declared label, in declared order; a softmax over rows.
    ChoiceCombiner {rows :: ![ChoiceRow]}
  | -- | A linear value on the level scale, clipped, then mapped through knots.
    ScoreCombiner {originalWeight :: !Double, sideWeights :: ![Double], intercept :: !Double, knots :: ![(Double, Double)]}
  deriving stock (Eq, Show, Generic)

-- | The weights of one label in a choice combiner. @originalWeights@ multiplies
-- every label's feature, in declared label order.
data ChoiceRow = ChoiceRow
  { label :: !Text,
    originalWeights :: ![Double],
    sideWeights :: ![Double],
    intercept :: !Double
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ChoiceRow where
  toJSON (ChoiceRow l ow sw b) = object ["label" .= l, "originalWeights" .= ow, "sideWeights" .= sw, "intercept" .= b]

instance FromJSON ChoiceRow where
  parseJSON = withObject "ChoiceRow" $ \o ->
    ChoiceRow <$> o .: "label" <*> o .: "originalWeights" <*> o .: "sideWeights" <*> o .: "intercept"

instance ToJSON Combiner where
  toJSON = \case
    NoulCombiner w sw b -> object ["kind" .= ("noul" :: Text), "originalWeight" .= w, "sideWeights" .= sw, "intercept" .= b]
    ChoiceCombiner rs -> object ["kind" .= ("choice" :: Text), "rows" .= rs]
    ScoreCombiner w sw b ks -> object ["kind" .= ("score" :: Text), "originalWeight" .= w, "sideWeights" .= sw, "intercept" .= b, "knots" .= ks]

instance FromJSON Combiner where
  parseJSON = withObject "Combiner" $ \o -> do
    kind <- o .: "kind" :: Parser Text
    case kind of
      "noul" -> NoulCombiner <$> o .: "originalWeight" <*> o .: "sideWeights" <*> o .: "intercept"
      "choice" -> ChoiceCombiner <$> o .: "rows"
      "score" -> ScoreCombiner <$> o .: "originalWeight" <*> o .: "sideWeights" <*> o .: "intercept" <*> o .: "knots"
      _ -> fail "unknown combiner kind"

-- | A combiner's answer before decision settings are applied: a probability of
-- yes, a distribution over the declared labels in declared order, or a value on
-- the level scale.
data Corrected
  = CorrectedNoul !Double
  | CorrectedChoice ![(Text, Double)]
  | CorrectedScore !Double
  deriving stock (Eq, Show, Generic)

-- | Probabilities are clipped away from zero (and from one for a yes/no) by this
-- amount before a logarithm is taken.
featureEpsilon :: Double
featureEpsilon = 1e-4

-- | The numbers a combiner multiplies by its original weights. For a yes/no, the
-- log-odds of the clipped probability; for a choice, the natural log of each
-- declared label's clipped probability in declared order; for a score, the
-- expected level index.
originalFeatures :: Judgment -> FieldEvidence -> Either Text [Double]
originalFeatures j ev = case (judgmentKind j, ev) of
  (JudgeBoolean {}, FieldNoul (NoulEvidence p)) ->
    let q = clip featureEpsilon (1 - featureEpsilon) p in Right [log (q / (1 - q))]
  (JudgeChoice labels, FieldChoice (ChoiceEvidence ps _)) ->
    traverse
      (\(l, _) -> maybe (located ("missing probability for label " <> l)) (Right . log . clip featureEpsilon 1) (Map.lookup l ps))
      labels
  (JudgeOrdered _, FieldScore (ScoreEvidence ps _)) ->
    let xs = V.toList ps
     in Right [sum (zipWith (*) [0 ..] xs) / max (sum xs) featureEpsilon]
  _ -> located "evidence kind does not match judgment"
  where
    located :: Text -> Either Text a
    located msg = Left (judgmentField j <> ": " <> msg)

-- | The combiner that reproduces the model's own answer: weight one on the
-- original feature (for a choice, on each label's own feature), zero elsewhere.
identityCombiner :: Judgment -> Int -> Combiner
identityCombiner j n = case judgmentKind j of
  JudgeBoolean {} -> NoulCombiner 1 zeros 0
  JudgeChoice labels ->
    ChoiceCombiner [ChoiceRow l [if k == i then 1 else 0 | k <- [0 .. length labels - 1]] zeros 0 | (i, (l, _)) <- zip [0 :: Int ..] labels]
  JudgeOrdered _ -> ScoreCombiner 1 zeros 0 []
  where
    zeros = replicate n 0

-- | One number per side question: the signed weight for a yes/no or a score,
-- the largest absolute weight across rows for a choice.
combinerSideWeights :: Combiner -> [Double]
combinerSideWeights = \case
  NoulCombiner _ sw _ -> sw
  ScoreCombiner _ sw _ _ -> sw
  ChoiceCombiner rs -> case [sw | ChoiceRow _ _ sw _ <- rs] of
    [] -> []
    ws -> map (maximum . map abs) (transpose' ws)
  where
    transpose' ws
      | any null ws = []
      | otherwise = map head' ws : transpose' (map (drop 1) ws)
    head' = \case x : _ -> x; [] -> 0

-- | Keep only the side weights at the given 0-based positions, in their original
-- order. Positions out of range are ignored.
keepSideQuestions :: [Int] -> Combiner -> Combiner
keepSideQuestions keep = \case
  NoulCombiner w sw b -> NoulCombiner w (select sw) b
  ScoreCombiner w sw b ks -> ScoreCombiner w (select sw) b ks
  ChoiceCombiner rs -> ChoiceCombiner [ChoiceRow l ow (select sw) b | ChoiceRow l ow sw b <- rs]
  where
    select ws = [w | (i, w) <- zip [0 ..] ws, i `elem` keep]

-- | Check a combiner against its field's judgment and the node's number of side
-- questions: matching kind, one side weight per side question, a choice row per
-- declared label in declared order with one original weight per label, finite
-- numbers, and knots that are empty or exactly @levels - 1@ strictly increasing
-- pairs.
validateCombiner :: Judgment -> Int -> Combiner -> Either Text ()
validateCombiner j n combiner = case (judgmentKind j, combiner) of
  (JudgeBoolean {}, NoulCombiner w sw b) -> do
    sides sw
    finiteAll (w : b : sw)
  (JudgeChoice labels, ChoiceCombiner rs) -> do
    if [l | ChoiceRow l _ _ _ <- rs] == map fst labels then pure () else bad "choice rows must name the declared labels in declared order"
    mapM_
      ( \(ChoiceRow l ow sw b) -> do
          if length ow == length labels then pure () else bad ("row " <> l <> " must have one original weight per label")
          sides sw
          finiteAll (b : ow ++ sw)
      )
      rs
  (JudgeOrdered levels, ScoreCombiner w sw b ks) -> do
    sides sw
    finiteAll (w : b : sw ++ concat [[x, y] | (x, y) <- ks])
    let ok = and (zipWith (\(x0, y0) (x1, y1) -> x0 < x1 && y0 < y1) ks (drop 1 ks))
    if null ks || (length ks == length levels - 1 && ok) then pure () else bad "knots must be empty or exactly N-1 strictly increasing pairs"
  _ -> bad "combiner kind does not match the decision field"
  where
    bad rule = Left (judgmentField j <> ": " <> rule)
    sides sw = if length sw == n then pure () else bad ("combiner must have " <> T.pack (show n) <> " side weights, got " <> T.pack (show (length sw)))
    finiteAll xs = if all (\x -> not (isNaN x || isInfinite x)) xs then pure () else bad "combiner weights must be finite"

-- | Apply a combiner to one output's evidence and the side questions'
-- yes-probabilities (in question order).
applyCombiner :: Judgment -> Combiner -> FieldEvidence -> [Double] -> Either Text Corrected
applyCombiner j combiner ev sides = do
  validateCombiner j (length sides) combiner
  features <- originalFeatures j ev
  case (judgmentKind j, combiner) of
    (JudgeBoolean {}, NoulCombiner w sw b) ->
      Right (CorrectedNoul (sigmoid (w * sum features + dot sw sides + b)))
    (JudgeChoice labels, ChoiceCombiner rs) -> do
      let zs = [dot ow features + dot sw sides + b | ChoiceRow _ ow sw b <- rs]
          top = maximum zs
          es = [exp (z - top) | z <- zs]
          total = sum es
      Right (CorrectedChoice (zip (map fst labels) [e / total | e <- es]))
    (JudgeOrdered levels, ScoreCombiner w sw b ks) -> do
      let top = fromIntegral (length levels - 1)
          z = clip 0 top (w * sum features + dot sw sides + b)
      Right (CorrectedScore (clip 0 top (applyKnots ks z)))
    _ -> Left (judgmentField j <> ": combiner kind does not match the decision field")

-- | Piecewise-linear map through @(fittedCut, targetCut)@ pairs; outside the
-- first and last pair the map continues with slope one.
applyKnots :: [(Double, Double)] -> Double -> Double
applyKnots [] z = z
applyKnots ks@((f0, t0) : _) z
  | z <= f0 = t0 + (z - f0)
  | otherwise = go ks
  where
    go = \case
      [(fk, tk)] -> tk + (z - fk)
      (fa, ta) : rest@((fb, tb) : _)
        | z <= fb -> ta + (z - fa) * (tb - ta) / (fb - fa)
        | otherwise -> go rest
      [] -> z

sigmoid :: Double -> Double
sigmoid z
  | z >= 0 = 1 / (1 + exp (negate z))
  | otherwise = let e = exp z in e / (1 + e)

dot :: [Double] -> [Double] -> Double
dot xs ys = sum (zipWith (*) xs ys)

clip :: Double -> Double -> Double -> Double
clip lo hi = max lo . min hi
