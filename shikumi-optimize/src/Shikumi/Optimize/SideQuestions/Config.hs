-- | Configuration shared by the side-question optimizers
-- ("Shikumi.Optimize.SideQuestions").
module Shikumi.Optimize.SideQuestions.Config
  ( SideQuestionsConfig (..),
    defaultSideQuestionsConfig,
  )
where

import Baikai (Model)
import Shikumi.Eval (Dataset)
import Shikumi.Optimize.SideQuestions.Fit (ClassWeight (..))

data SideQuestionsConfig i o = SideQuestionsConfig
  { -- | Held-out examples for the final comparison.
    checkSet :: !(Maybe (Dataset i o)),
    -- | Validation examples. 'Shikumi.Optimize.SideQuestions.findSideQuestionsWith' splits them into search
    -- and check examples; 'Shikumi.Optimize.SideQuestions.fitSideQuestionsWith' uses them as the check set when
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
    datasetMetric :: !(Maybe ([(o, o)] -> Double)),
    -- | The model reflection calls go to, through 'Shikumi.Routing.withModel';
    -- 'Nothing' means the ambient model.
    reflectionModel :: !(Maybe Model)
  }

defaultSideQuestionsConfig :: SideQuestionsConfig i o
defaultSideQuestionsConfig = SideQuestionsConfig Nothing Nothing 0.5 Nothing 3 60 Nothing UniformClasses 5 Nothing Nothing
