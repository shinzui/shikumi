-- | Test entry point for shikumi. Drives the hermetic specs through one tasty
-- 'defaultMain'; the live spec (M5) is gated at runtime on @SHIKUMI_LIVE@.
module Main (main) where

import AdapterSpec qualified
import AttemptEvidenceSpec qualified
import CliSchemaSpec qualified
import CombinatorSpec qualified
import ConstraintSpec qualified
import ContinuationSpec qualified
import DecisionDeriveSpec qualified
import DecisionSideSpec qualified
import EndToEndSpec qualified
import ErrorSpec qualified
import FallbackGuideSpec qualified
import LLMSpec qualified
import LiveSpec qualified
import ModuleSpec qualified
import MultimodalAdapterSpec qualified
import MultimodalEndToEndSpec qualified
import MultimodalSpec qualified
import ProgramAcceptanceSpec qualified
import ProgramSpec qualified
import RefineSpec qualified
import RequestDefaultsSpec qualified
import ResilienceSpec qualified
import ResponsesSpec qualified
import RoutingSpec qualified
import SchemaSpec qualified
import SerializeSpec qualified
import Shikumi.Effect.TimeSpec qualified
import SignatureSpec qualified
import StreamSpec qualified
import Test.Tasty (defaultMain, testGroup)
import TwoStepSpec qualified
import XmlAdapterSpec qualified

main :: IO ()
main =
  defaultMain $
    testGroup
      "shikumi"
      [ AttemptEvidenceSpec.tests,
        ResponsesSpec.tests,
        DecisionDeriveSpec.tests,
        DecisionSideSpec.tests,
        RequestDefaultsSpec.tests,
        ContinuationSpec.tests,
        ErrorSpec.tests,
        SchemaSpec.tests,
        SignatureSpec.tests,
        AdapterSpec.tests,
        CliSchemaSpec.tests,
        FallbackGuideSpec.tests,
        EndToEndSpec.tests,
        LLMSpec.tests,
        ResilienceSpec.tests,
        ProgramSpec.tests,
        RoutingSpec.tests,
        SerializeSpec.tests,
        ModuleSpec.tests,
        ProgramAcceptanceSpec.tests,
        CombinatorSpec.tests,
        RefineSpec.tests,
        MultimodalSpec.tests,
        MultimodalAdapterSpec.tests,
        MultimodalEndToEndSpec.tests,
        XmlAdapterSpec.tests,
        ConstraintSpec.tests,
        TwoStepSpec.tests,
        StreamSpec.tests,
        Shikumi.Effect.TimeSpec.tests,
        LiveSpec.tests
      ]
