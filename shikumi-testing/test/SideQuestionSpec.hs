module SideQuestionSpec (tests) where

import Baikai (Context, Model, Options)
import Baikai.Models.Generated (openai_gpt_4o_mini)
import Data.Aeson (Value, toJSON)
import Data.IORef (newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Vector qualified as V
import Effectful (runEff)
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Error.Static (runErrorNoCallStack)
import Shikumi.Decision
import Shikumi.Decision.Setting
import Shikumi.Decision.Side
import Shikumi.Error
import Shikumi.LLM (LLM (..))
import Shikumi.Program
import Shikumi.Routing
import Shikumi.Schema (field, unField)
import Shikumi.Stream (atomicEventsFromResponse, streamProgram)
import Shikumi.Testing.DecisionFixtures
import Shikumi.Testing.Fixtures (Question (..), instructedSig)
import Shikumi.Testing.Response (evidenceJSONResponse, evidenceMarkerResponse)
import Shikumi.Testing.StubLLM
import Shikumi.Testing.SystemOne
import Test.Tasty
import Test.Tasty.HUnit

loginQuestion :: SideQuestion
loginQuestion = SideQuestion "cannot_log_in" "Does the ticket say that customers cannot log in?" (Just "Customers cannot log in") Nothing

modelEvidence :: [(Text, FieldEvidence)]
modelEvidence =
  [ ("urgent", FieldNoul (NoulEvidence 0.4)),
    ("severity", FieldScore (ScoreEvidence (V.fromList [0.1, 0.3, 0.6]) (Just 0.55))),
    ("category", FieldChoice (ChoiceEvidence (Map.fromList [("billing", 0.2), ("technical", 0.8)]) (Just 0.65)))
  ]

-- | Answers the node's own questions from 'modelEvidence' and the side question
-- with 0.95, by name.
answer :: [Text] -> Value -> [(Text, FieldEvidence)]
answer names _ = [(n, e) | n <- names, Just e <- [lookup n (modelEvidence ++ [("cannot_log_in", FieldNoul (NoulEvidence 0.95))])]]

withLogin :: Params
withLogin = setSideQuestions [loginQuestion] emptyParams

expectedUrgent :: Double
expectedUrgent = 1 / (1 + exp (negate (log (0.4 / 0.6) + 3.8)))

type Captured = [(Model, Context, Options)]

-- | Run the assessment node on the judgment-only route, capturing what reaches
-- the stub after routing.
runSystemOne :: Params -> IO (Either ShikumiError Assessment, Captured)
runSystemOne ps = do
  seen <- newIORef []
  result <-
    runEff . runErrorNoCallStack @ShikumiError . runRouting (systemOneModel "jev-latest") . runStubRequestLLM (systemOneSideResponder answer) . captureLLMRequests seen . routeLLM $
      runProgram (Predict assessmentSig ps) (Ticket (field "x"))
  (result,) <$> readIORef seen

payload :: FieldEvidence -> Value
payload = \case FieldNoul e -> toJSON e; FieldChoice e -> toJSON e; FieldScore e -> toJSON e

generativeFields :: [(Text, Value)]
generativeFields = [(k, payload e) | (k, e) <- modelEvidence ++ [("cannot_log_in", FieldNoul (NoulEvidence 0.95))]]

-- | Run on the generative route: routed JSON evidence, or unrouted marker text.
runGenerative :: Bool -> Params -> (Assessment -> a) -> IO (Either ShikumiError a)
runGenerative marker ps view = do
  result <-
    if marker
      then runEff . runErrorNoCallStack @ShikumiError . runStubLLM (const (evidenceMarkerResponse generativeFields)) $ runProgram (Predict assessmentSig ps) (Ticket (field "x"))
      else runEff . runErrorNoCallStack @ShikumiError . runRouting openai_gpt_4o_mini . runStubLLM (const (evidenceJSONResponse generativeFields)) . routeLLM $ runProgram (Predict assessmentSig ps) (Ticket (field "x"))
  pure (view <$> result)

urgentOf :: Assessment -> (Bool, Double)
urgentOf (Assessment u _ _) = case unField u of Noul v p _ -> (v, p)

near :: Double -> Double -> Bool
near a b = abs (a - b) < 1e-6

expectOk :: (Show e) => Either e a -> IO a
expectOk = either (\e -> assertFailure (show e) >> error "unreachable") pure

isValidation :: Either ShikumiError a -> Bool
isValidation = \case Left (ValidationFailure _) -> True; _ -> False

tests :: TestTree
tests =
  testGroup
    "SideQuestion"
    [ testCase "a combiner corrects urgent from the side answer in one request" $ do
        (result, calls) <- runSystemOne (setCombiner "urgent" (NoulCombiner 1 [4] 0) withLogin)
        (v, p) <- urgentOf <$> expectOk result
        v @?= True
        assertBool (show p) (near p expectedUrgent)
        case calls of
          [(_, _, opts)] -> requestJudgmentNames opts @?= ["urgent", "severity", "category", "cannot_log_in"]
          _ -> assertFailure ("expected one request, got " <> show (length calls))
        (plain, plainCalls) <- runSystemOne withLogin
        urgentOf <$> plain @?= Right (False, 0.4)
        plainCalls @?= calls,
      testCase "the generative route applies the same combiner from JSON and marker text" $ do
        let ps = setCombiner "urgent" (NoulCombiner 1 [4] 0) withLogin
        json <- runGenerative False ps urgentOf >>= expectOk
        marker <- runGenerative True ps urgentOf >>= expectOk
        fst json @?= True
        assertBool (show json) (near (snd json) expectedUrgent)
        marker @?= json
        runGenerative False withLogin urgentOf >>= (@?= Right (False, 0.4)),
      testCase "choice and score combiners follow their formulas; score keeps raw levels" $ do
        let rows = [ChoiceRow "billing" [1, 0] [5] 0, ChoiceRow "technical" [0, 1] [0] 0]
            ps = setCombiner "category" (ChoiceCombiner rows) (setCombiner "severity" (ScoreCombiner 1 [-1] 0 []) withLogin)
            zs = [log 0.2 + 4.75, log 0.8]
            expected = [exp z / sum (map exp zs) | z <- zs]
            check (Assessment _ s c) = do
              case unField c of
                Choice label ps' conf -> do
                  label @?= Billing
                  assertBool (show ps') (and (zipWith near (map (ps' Map.!) ["billing", "technical"]) expected))
                  assertBool (show conf) (maybe False (near ((maximum expected - 0.5) / 0.5)) conf)
              case unField s of
                Score value lvl levels conf -> do
                  assertBool (show value) (near value 0.55)
                  lvl @?= 1
                  levels @?= V.fromList [0.1, 0.3, 0.6]
                  conf @?= Just 0.55
        (result, _) <- runSystemOne ps
        expectOk result >>= check
        runGenerative False ps id >>= expectOk >>= check,
      testCase "a streamed decision with a combiner equals the blocking result" $ do
        let response = systemOneResponse (modelEvidence ++ [("cannot_log_in", FieldNoul (NoulEvidence 0.95))])
            ps = setCombiner "urgent" (NoulCombiner 1 [4] 0) withLogin
            handler = interpret $ \_ -> \case
              Complete {} -> pure response
              Stream {} -> maybe (error "fixture") pure (atomicEventsFromResponse response)
            execute streaming =
              runEff . runErrorNoCallStack @ShikumiError . runRouting (systemOneModel "jev-latest") . handler . routeLLM $
                if streaming then streamProgram (Predict assessmentSig ps) (Ticket (field "x")) (const (pure ())) else runProgram (Predict assessmentSig ps) (Ticket (field "x"))
        blocking <- execute False
        streamed <- execute True
        streamed @?= blocking
        (v, p) <- urgentOf <$> expectOk streamed
        v @?= True
        assertBool (show p) (near p expectedUrgent),
      testCase "a threshold still applies on top of a corrected probability" $ do
        (result, _) <- runSystemOne (setDecisionSetting "urgent" (NoulSetting 0.98) (setCombiner "urgent" (NoulCombiner 1 [4] 0) withLogin))
        (v, p) <- urgentOf <$> expectOk result
        v @?= False
        assertBool (show p) (near p expectedUrgent),
      testCase "side questions without a combiner leave every answer unchanged" $ do
        (asked, _) <- runSystemOne withLogin
        (plain, _) <- runSystemOne emptyParams
        asked @?= plain
        assertBool "success" (either (const False) (const True) plain)
        json <- runGenerative False withLogin id
        jsonPlain <- runGenerative False emptyParams id
        json @?= jsonPlain,
      testCase "invalid side questions and combiners fail before the model is called" $ do
        let bad =
              [ setSideQuestions [loginQuestion {name = "Bad-Name"}] emptyParams,
                setSideQuestions [loginQuestion {name = "urgent"}] emptyParams,
                setSideQuestions [loginQuestion, loginQuestion] emptyParams,
                setCombiner "urgent" (NoulCombiner 1 [4, 1] 0) withLogin,
                setCombiner "urgent" (ScoreCombiner 1 [4] 0 []) withLogin,
                setCombiner "missing" (NoulCombiner 1 [4] 0) withLogin
              ]
        mapM_
          ( \ps -> do
              (result, calls) <- runSystemOne ps
              assertBool (show result) (isValidation result)
              calls @?= []
          )
          bad
        seen <- newIORef []
        free <-
          runEff . runErrorNoCallStack @ShikumiError . runStubLLM (const (evidenceJSONResponse [])) . captureLLMRequests seen $
            runProgram (Predict instructedSig withLogin) (Question "q")
        assertBool (show free) (isValidation free)
        readIORef seen >>= (@?= ([] :: Captured))
    ]
