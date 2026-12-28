{-# LANGUAGE DataKinds #-}

module AgentHistorySpec (tests) where

import Baikai qualified as B
import Baikai.Cost qualified as BC
import Baikai.Error (contentFiltered)
import Baikai.Usage qualified as BU
import Control.Lens ((&), (.~), (^.))
import Data.Aeson (Value (..), eitherDecode, encode, object, toJSON, (.=))
import Data.Aeson.Key qualified
import Data.Aeson.KeyMap qualified as KM
import Data.Generics.Labels ()
import Data.IORef
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Vector qualified as V
import Effectful (Eff, IOE, liftIO, runEff, (:>))
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Error.Static (Error, runErrorNoCallStack, throwError)
import Fixtures
import GHC.Generics (Generic)
import ReActSessionExample qualified as Example
import Shikumi.Adapter qualified
import Shikumi.Agent.History
import Shikumi.Agent.ReAct
import Shikumi.Compaction (CompactionConfig (..))
import Shikumi.Error (ShikumiError (..))
import Shikumi.LLM (LLM (..), complete)
import Shikumi.LLM.Continuation qualified as C
import Shikumi.Program (Program (FMap), ProgramShape (..), programShape, runProgram)
import Shikumi.Routing (Routing, routeLLM, runRouting, withModel)
import Shikumi.Schema (FromModel, ToSchema, Validatable (..))
import Shikumi.Signature (Signature, mkSignature, setInstruction)
import Shikumi.Testing (mkTextResponse, mkToolCallResponse, mkToolCallsResponse)
import Shikumi.Tool
import Shikumi.Tool.Output
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

newtype Positive = Positive {value :: Int}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToSchema, FromModel)

instance Validatable Positive where
  validate x@(Positive n) = if n > 0 then Right x else Left "must be positive"

cfg :: ReActConfig
cfg = defaultReActConfig {protocol = ProtocolNative, compaction = CompactionConfig 0 4 False}

rich :: ToolOutput
rich = ToolOutput (B.toolResultImage (B.ImageContent "image bytes" "image/png")) (Just (object ["n" .= (42 :: Int)])) [object ["resource" .= String "uri"]]

registry :: ToolRegistry
registry = mkRegistry [dynamic "A", dynamic "B"]
  where
    dynamic name = mkDynTool name "test" (object []) $ \_ -> do
      _ <- complete B.emptyModel (B.emptyContext & #systemPrompt .~ Just ("dispatch:" <> name)) B.emptyOptions
      pure (Right rich)

firstTurn :: B.Response
firstTurn = mkToolCallsResponse [("call-A", "A", object []), ("call-B", "B", object [])]

finalTurn :: B.Response
finalTurn = mkToolCallResponse "final-1" finalToolName (toJSON expectedWeather)

-- | One model request as it reached the interpreter, after any routing.
data Request = Request {target :: B.Model, context :: B.Context, options :: B.Options}

data Recorder = Recorder
  { scriptRef :: IORef [Either ShikumiError B.Response],
    requestsRef :: IORef [Request],
    dispatchesRef :: IORef [Text]
  }

-- The test interpreter observes dispatch via a nested LLM operation, respecting
-- tool bodies' rank-polymorphic effect boundary without unsafe IO in a tool.
interpretRecorded :: (Error ShikumiError :> es, IOE :> es) => Recorder -> Eff (LLM : es) a -> Eff es a
interpretRecorded recorder =
  interpret
    ( \_ -> \case
        Complete model ctx opts -> case ctx ^. #systemPrompt of
          Just sys | "dispatch:" `T.isPrefixOf` sys -> do
            liftIO (modifyIORef' (dispatchesRef recorder) (<> [T.drop 9 sys]))
            pure (mkTextResponse "done")
          _ -> do
            either throwError pure (C.validateRequestContinuation model ctx opts)
            liftIO (modifyIORef' (requestsRef recorder) (<> [Request model ctx opts]))
            next <-
              liftIO
                ( atomicModifyIORef'
                    (scriptRef recorder)
                    ( \xs -> case xs of
                        [] -> ([], Left (ProviderFailure "unexpected model call"))
                        x : rest -> (rest, x)
                    )
                )
            either throwError pure next
        Stream {} -> pure []
    )

withRecorder :: [Either ShikumiError B.Response] -> (Recorder -> IO a) -> IO (a, [Request], [Text])
withRecorder script run = do
  recorder <- Recorder <$> newIORef script <*> newIORef [] <*> newIORef []
  result <- run recorder
  (result,,) <$> readIORef (requestsRef recorder) <*> readIORef (dispatchesRef recorder)

recordingRequests :: [Either ShikumiError B.Response] -> Eff '[LLM, Error ShikumiError, IOE] a -> IO (Either ShikumiError a, [Request], [Text])
recordingRequests script action =
  withRecorder script $ \recorder -> runEff . runErrorNoCallStack . interpretRecorded recorder $ action

recording :: [Either ShikumiError B.Response] -> Eff '[LLM, Error ShikumiError, IOE] a -> IO (Either ShikumiError a, [B.Context], [Text])
recording script action = do
  (result, requests, dispatched) <- recordingRequests script action
  pure (result, map context requests, dispatched)

-- | The same recorder beneath a real router with the given ambient model.
recordingRouted :: B.Model -> [Either ShikumiError B.Response] -> Eff '[LLM, Routing, Error ShikumiError, IOE] a -> IO (Either ShikumiError a, [Request], [Text])
recordingRouted ambient script action =
  withRecorder script $ \recorder ->
    runEff . runErrorNoCallStack . runRouting ambient . interpretRecorded recorder . routeLLM $ action

start :: Eff '[LLM, Error ShikumiError, IOE] ReActSession
start = startSession weatherSignature registry cfg weatherQuestion

paused :: (Error ShikumiError :> es) => SessionResult o -> Eff es ReActSession
paused (SessionPaused s) = pure s
paused _ = throwError (ValidationFailure "expected paused session")

restored :: (Error ShikumiError :> es) => ReActSession -> Eff es ReActSession
restored s = either (throwError . ValidationFailure . T.pack . show) pure (decodeSession (encodeSession s))

-- | Restore through stored JSON bytes, as a separate process would.
restoredBytes :: (Error ShikumiError :> es) => ReActSession -> Eff es ReActSession
restoredBytes s = either (throwError . ValidationFailure . T.pack) pure (eitherDecode (encode (encodeSession s)) >>= either (Left . show) Right . decodeSession)

-- | Automatic selection. The shared 'cfg' forces native mode.
auto :: ReActConfig
auto = cfg {protocol = ProtocolAuto}

-- | A complete first-party identity. 'B.mkModel' alone names the transport as
-- its provider, which is not in the native tool table.
firstParty :: B.Model
firstParty = B.mkModel B.OpenAIResponses "session-test" "https://example.invalid" & #provider .~ "openai"

-- | Script replies that echo the request identity, as conforming transports do.
echoing :: B.Model -> [B.Response] -> [Either ShikumiError B.Response]
echoing model = map (\response -> Right (response & #model .~ model))

promptProposal, promptFinal :: B.Response
promptProposal = mkTextResponse "{\"calls\":[{\"tool\":\"A\",\"args\":{}},{\"tool\":\"B\",\"args\":{}}]}"
promptFinal = mkTextResponse "{\"calls\":[{\"tool\":\"shikumi_submit_final\",\"args\":{\"tempC\":12,\"summary\":\"mild\"}}]}"

assertValidationFailure :: (Show a) => String -> Either ShikumiError a -> Assertion
assertValidationFailure _ (Left (ValidationFailure _)) = pure ()
assertValidationFailure label other = assertFailure (label <> ": expected ValidationFailure, got " <> show other)

assertFinished :: Either ShikumiError (SessionResult WeatherResp) -> Assertion
assertFinished (Right (SessionFinished answer _)) = answer @?= expectedWeather
assertFinished other = assertFailure (show other)

mutate :: Text -> Value -> Value -> Value
mutate key v (Object o) = Object (KM.insert (fromStringKey key) v o)
  where
    fromStringKey = Data.Aeson.Key.fromText
mutate _ _ v = v

tests :: TestTree
tests =
  testGroup
    "AgentHistory"
    [ testGroup "protocol selection" protocolTests,
      testGroup "step and run results" resultTests,
      testGroup "session programs" programTests,
      testCase "documented continuation example" $ do
        Example.example >>= (@?= Right ("Paris, France", 2)),
      testCase "native two-tool checkpoint resumes with exact messages and no extraction" $ do
        (answer, requests, dispatched) <- recording (map Right [firstTurn, finalTurn]) $ do
          s <- start >>= advanceSession weatherSignature registry cfg >>= paused
          copy <- restored s
          if copy == s then pure () else throwError (ValidationFailure "round-trip differs")
          resumed <- continueSession weatherSignature registry cfg weatherQuestion copy
          advanceSession weatherSignature registry cfg resumed
        assertFinished answer
        dispatched @?= ["A", "B"]
        length requests @?= 2
        case requests of
          [_, second] ->
            second ^. #messages
              @?= V.fromList
                [ B.user (Shikumi.Adapter.toPrompt weatherQuestion),
                  B.AssistantMessage (firstTurn ^. #message),
                  toolOutputMessage (B.ToolCall "call-A" "A" (object [])) rich,
                  toolOutputMessage (B.ToolCall "call-B" "B" (object [])) rich,
                  B.user (Shikumi.Adapter.toPrompt weatherQuestion)
                ]
          _ -> assertFailure "wrong request count",
      testCase "resumed and uninterrupted next requests are identical" $ do
        let execute restore = recording (map Right [firstTurn, finalTurn]) $ do
              s <- start >>= advanceSession weatherSignature registry cfg >>= paused
              copy <- if restore then restored s else pure s
              next <- continueSession weatherSignature registry cfg weatherQuestion copy
              advanceSession weatherSignature registry cfg next
        (_, uninterrupted, _) <- execute False
        (_, resumed, _) <- execute True
        resumed @?= uninterrupted,
      testCase "message metadata, thinking signature and rich blocks survive JSON bytes" $ do
        let replay = B.ThinkingReplay B.OpenAIResponses "test-model" (V.singleton (object ["opaque" .= ("replay" :: String)]))
            thinking = B.ThinkingContent "opaque" (Just "signature") True (Just replay)
            response = firstTurn & #message . #content .~ V.cons (B.AssistantThinking thinking) (firstTurn ^. #message . #content)
        (result, _, _) <- recording [Right response] (start >>= advanceSession weatherSignature registry cfg >>= paused)
        case result of
          Right s -> (eitherDecode (encode (encodeSession s)) >>= either (Left . show) Right . decodeSession) @?= Right s
          Left e -> assertFailure (show e),
      testCase "separate Claude and Responses continuations survive resume exactly" $ do
        mapM_
          ( \(model, thinking) -> do
              let response = firstTurn & #model .~ model & #message . #content .~ V.cons (B.AssistantThinking thinking) (firstTurn ^. #message . #content)
              (answer, requests, dispatched) <- recording [Right response, Right (finalTurn & #model .~ model)] $ do
                s <- startSessionWithModel model weatherSignature registry cfg weatherQuestion >>= advanceSession weatherSignature registry cfg >>= paused >>= restored
                advanceSession weatherSignature registry cfg s
              assertFinished answer
              dispatched @?= ["A", "B"]
              case requests of
                [_, ctx] -> assertBool "exact assistant" (B.AssistantMessage (response ^. #message) `elem` V.toList (ctx ^. #messages))
                _ -> assertFailure "wrong requests"
          )
          reasoningFixtures,
      testCase "safe summary excludes opaque sentinels while audit preserves them" $ do
        let thinking = B.ThinkingContent "SECRET-REDACTED" (Just "SECRET-SIGNATURE") True (Just (B.ThinkingReplay B.OpenAIResponses "m" (V.singleton (String "SECRET-REPLAY"))))
            payload = firstTurn ^. #message & #content .~ V.cons (B.AssistantThinking thinking) (firstTurn ^. #message . #content)
            built = newSession "native" (object []) (object []) "question" >>= appendExchange payload [(B.ToolCall "call-A" "A" (object []), rich), (B.ToolCall "call-B" "B" (object []), rich)] Nothing False
        case built of
          Left e -> assertFailure (show e)
          Right s -> do
            let rendered = renderSessionSummaryInput s
                audit = show (encodeSession s)
            mapM_
              ( \secret -> do
                  assertBool "absent from summary" (not (secret `T.isInfixOf` rendered))
                  assertBool "present in audit" (secret `T.isInfixOf` T.pack audit)
              )
              ["SECRET-REDACTED", "SECRET-SIGNATURE", "SECRET-REPLAY"]
            assertBool "tool names retained" ("A" `T.isInfixOf` rendered)
            decodeSession (encodeSession s) @?= Right s,
      testCase "opaque compaction defers proactively and overflow makes no summary call" $ do
        let (model, thinking) = claudeFixture
            compactCfg = cfg {compaction = CompactionConfig 0 1 True}
            response = firstTurn & #model .~ (model & #contextWindow .~ 10) & #message . #usage . #inputTokens .~ 10 & #message . #content .~ V.cons (B.AssistantThinking thinking) (firstTurn ^. #message . #content)
        (result, requests, dispatched) <- recording [Right response, Left (ContextWindowExceeded "full")] $ do
          s <- startSessionWithModel model weatherSignature registry compactCfg weatherQuestion >>= advanceSession weatherSignature registry compactCfg >>= paused
          if sessionCompactedThrough s == 0 then pure () else throwError (ValidationFailure "unexpected compaction")
          advanceSession weatherSignature registry compactCfg s
        case result of
          Left (ValidationFailure message) -> assertBool "actionable" ("restart" `T.isInfixOf` message)
          _ -> assertFailure (show result)
        length requests @?= 2
        dispatched @?= ["A", "B"],
      testCase "automatic summary requests contain no discarded opaque payload" $ do
        mapM_
          ( \(model, thinking) -> do
              let compactCfg = cfg {compaction = CompactionConfig 0 1 True}
                  response = firstTurn & #model .~ model & #message . #content .~ V.cons (B.AssistantThinking thinking) (firstTurn ^. #message . #content)
                  later = mkToolCallResponse "call-C" "A" (object []) & #model .~ (model & #contextWindow .~ 10) & #message . #usage . #inputTokens .~ 10
              (result, requests, dispatched) <- recording [Right response, Right later, Right (mkTextResponse "safe summary")] $ do
                s <- startSessionWithModel model weatherSignature registry compactCfg weatherQuestion >>= advanceSession weatherSignature registry compactCfg >>= paused
                advanceSession weatherSignature registry compactCfg s >>= paused
              case result of
                Left e -> assertFailure (show e)
                Right s -> do
                  sessionCompactedThrough s @?= 2
                  length (auditHistory s) @?= 3
              dispatched @?= ["A", "B", "A"]
              case reverse requests of
                summaryRequest : _ -> do
                  let rendered = T.pack (show (toJSON summaryRequest))
                  mapM_ (\secret -> assertBool "opaque absent from actual summary request" (not (secret `T.isInfixOf` rendered))) ["signature-bytes", "encrypted-bytes", "redacted-secret"]
                _ -> assertFailure "no summary request"
              length requests @?= 3
          )
          (reasoningFixtures <> [(B.mkModel B.AnthropicMessages "claude-test" "https://claude.example", B.ThinkingContent "redacted-secret" Nothing True Nothing)]),
      testCase "response request mismatch rejects before tool dispatch" $ do
        let (model, _) = claudeFixture
        (result, requests, dispatched) <- recording [Right (firstTurn & #model .~ (model & #modelId .~ "changed"))] $ do
          s <- startSessionWithModel model weatherSignature registry cfg weatherQuestion
          advanceSession weatherSignature registry cfg s
        assertBool "mismatch rejected" (isLeft result)
        length requests @?= 1
        dispatched @?= [],
      testCase "legacy opaque origin is unknown; explicit restart leaves audit unchanged" $ do
        let (model, thinking) = claudeFixture
            response = firstTurn & #model .~ model & #message . #content .~ V.cons (B.AssistantThinking thinking) (firstTurn ^. #message . #content)
        (built, _, _) <- recording [Right response] (startSessionWithModel model weatherSignature registry cfg weatherQuestion >>= advanceSession weatherSignature registry cfg >>= paused)
        case built of
          Left e -> assertFailure (show e)
          Right old -> do
            let legacy = mutate "version" (Number 1) (encodeSession old)
            case decodeSession legacy of
              Left e -> assertFailure (show e)
              Right unknown -> do
                sessionOrigin unknown @?= Nothing
                (rejected, requests, dispatched) <- recording [] (advanceSession weatherSignature registry cfg unknown)
                assertBool "legacy rejected" (isLeft rejected)
                requests @?= []
                dispatched @?= []
                case restartSessionFromSummary "Caller approved summary" unknown of
                  Left e -> assertFailure (show e)
                  Right fresh -> do
                    sessionOrigin fresh @?= Nothing
                    sessionTurns fresh @?= 0
                    length (auditHistory fresh) @?= 1
                    assertBool "no native old messages" (not (C.hasOpaqueContinuation (promptMessages fresh)))
                    length (auditHistory unknown) @?= 2
                    decodeSession (encodeSession old) @?= Right old
                    (answer, freshRequests, freshDispatch) <- recording [Right finalTurn] (advanceSession weatherSignature registry cfg fresh)
                    assertFinished answer
                    length freshRequests @?= 1
                    freshDispatch @?= [],
      testCase "immutable version-one checkpoint reads and upgrades losslessly" $ do
        let bytes = "{\"version\":1,\"protocol\":\"prompt\",\"fingerprint\":{},\"tools\":{},\"turns\":0,\"iterations\":0,\"finished\":false,\"history\":[{\"kind\":\"user\",\"content\":[{\"type\":\"user_text\",\"data\":{\"text\":\"question\"}}],\"timestamp\":null}],\"compactedThrough\":0,\"summary\":null}"
        (eitherDecode bytes >>= either (Left . show) Right . decodeSession) @?= either (Left . show) Right (newSession "prompt" (object []) (object []) "question"),
      testCase "version-one plain session binds only after a resolved response" $ do
        (result, _, _) <- recording [] start
        case result of
          Left e -> assertFailure (show e)
          Right initial -> case decodeSession (mutate "version" (Number 1) (encodeSession initial)) of
            Left e -> assertFailure (show e)
            Right legacy -> do
              sessionOrigin legacy @?= Nothing
              let (model, _) = claudeFixture
              (answer, _, _) <- recording [Right (firstTurn & #model .~ model)] (advanceSession weatherSignature registry cfg legacy >>= paused)
              case answer of
                Right bound -> sessionOrigin bound @?= C.requestOrigin model
                Left e -> assertFailure (show e),
      testCase "all invalid native proposals are audit-only and dispatch nothing" $ do
        let invalid =
              [ mkToolCallsResponse [("", "A", object []), ("ok", "B", object [])],
                mkToolCallsResponse [("same", "A", object []), ("same", "B", object [])],
                mkToolCallsResponse [("ok", "A", object []), ("cut", "B", String "{")],
                mkToolCallsResponse [("a", "A", object []), ("f", finalToolName, toJSON expectedWeather)],
                mkToolCallResponse "bad-final" finalToolName (object [])
              ]
        mapM_
          ( \response -> do
              (result, requests, dispatched) <- recording [Right response, Right finalTurn] $ do
                s <- start >>= advanceSession weatherSignature registry cfg >>= paused
                copy <- restored s
                advanceSession weatherSignature registry cfg copy
              assertFinished result
              dispatched @?= []
              case requests of
                [_, ctx] -> do
                  assertBool "invalid assistant omitted" (not (B.AssistantMessage (response ^. #message) `elem` V.toList (ctx ^. #messages)))
                  assertBool "no orphan tool results" (null [() | B.ToolResultMessage _ <- V.toList (ctx ^. #messages)])
                _ -> assertFailure "wrong requests"
          )
          invalid,
      testCase "IDs cannot be reused in later accepted exchanges" $ do
        (result, _, dispatched) <- recording (map Right [firstTurn, firstTurn, finalTurn]) $ do
          s <- start >>= advanceSession weatherSignature registry cfg >>= paused
          next <- advanceSession weatherSignature registry cfg s >>= paused
          advanceSession weatherSignature registry cfg next
        assertFinished result
        dispatched @?= ["A", "B"],
      testCase "unknown versions, unresolved exchanges and corrupt JSON are rejected" $ do
        (result, _, _) <- recording [Right firstTurn] (start >>= advanceSession weatherSignature registry cfg >>= paused)
        case result of
          Right s -> do
            assertBool "version" (isLeft (decodeSession (mutate "version" (Number 99) (encodeSession s))))
            let corruptResults (Object o) = case KM.lookup "history" o of
                  Just (Array entries) ->
                    Object
                      ( KM.insert
                          "history"
                          ( Array
                              ( V.map
                                  ( \e -> case e of
                                      Object fields | KM.lookup "kind" fields == Just (String "exchange") -> Object (KM.insert "results" (Array V.empty) fields)
                                      _ -> e
                                  )
                                  entries
                              )
                          )
                          o
                      )
                  _ -> Object o
                corruptResults v = v
            assertBool "unresolved" (isLeft (decodeSession (corruptResults (encodeSession s))))
            assertBool "invalid JSON" (isLeft (eitherDecode "{" :: Either String Value))
          Left e -> assertFailure (show e),
      testCase "signature and registry mismatch fail before any execution" $ do
        (result, requests, dispatched) <- recording [] $ do
          s <- start
          advanceSession (setInstruction "changed" weatherSignature) registry cfg s
        assertBool "signature rejected" (isLeft result)
        requests @?= []
        dispatched @?= []
        (changed, reqs, _) <- recording [] $ do
          s <- start
          advanceSession weatherSignature (mkRegistry []) cfg s
        assertBool "registry rejected" (isLeft changed)
        reqs @?= [],
      testCase "reserved final tool collision is rejected at startup" $ do
        (result, requests, _) <- recording [] (startSession weatherSignature (mkRegistry [mkDynTool finalToolName "" (object []) (\_ -> pure (Right rich))]) cfg weatherQuestion)
        assertBool "collision" (isLeft result)
        requests @?= [],
      testCase "iteration exhaustion returns a checkpoint without another call" $ do
        let limited = cfg {maxIters = 1}
        (result, requests, dispatched) <- recording [Right firstTurn] $ do
          s <- startSession weatherSignature registry limited weatherQuestion
          runSession weatherSignature registry limited s
        case result of
          Right (SessionPaused s) -> sessionTurns s @?= 1
          _ -> assertFailure (show result)
        length requests @?= 1
        dispatched @?= ["A", "B"],
      testCase "prompt fallback preserves continuation and synthetic IDs" $ do
        let promptCfg = cfg {protocol = ProtocolPrompt}
            proposal = mkTextResponse "{\"calls\":[{\"tool\":\"A\",\"args\":{}},{\"tool\":\"B\",\"args\":{}}]}"
            final = mkTextResponse "{\"calls\":[{\"tool\":\"shikumi_submit_final\",\"args\":{\"tempC\":12,\"summary\":\"mild\"}}]}"
        (result, requests, dispatched) <- recording (map Right [proposal, final]) $ do
          s <- startSession weatherSignature registry promptCfg weatherQuestion >>= advanceSession weatherSignature registry promptCfg >>= paused >>= restored
          next <- continueSession weatherSignature registry promptCfg weatherQuestion s
          advanceSession weatherSignature registry promptCfg next
        assertFinished result
        dispatched @?= ["A", "B"]
        length requests @?= 2,
      testCase "context retry compacts whole exchanges without redispatch" $ do
        let compactCfg = cfg {compaction = CompactionConfig 0 1 True}
        (result, requests, dispatched) <- recording [Right firstTurn, Left (ContextWindowExceeded "full"), Right (mkTextResponse "Earlier question"), Right finalTurn] $ do
          s <- startSession weatherSignature registry compactCfg weatherQuestion >>= advanceSession weatherSignature registry compactCfg >>= paused
          advanceSession weatherSignature registry compactCfg s
        assertFinished result
        dispatched @?= ["A", "B"]
        length requests @?= 4
        case result of
          Right (SessionFinished _ s) -> do
            decodeSession (encodeSession s) @?= Right s
            length (auditHistory s) @?= 3
          _ -> pure (),
      testCase "usage compaction retains complete exchanges across restore" $ do
        let compactCfg = cfg {compaction = CompactionConfig 0 1 True}
            large = firstTurn & #model . #contextWindow .~ 10 & #message . #usage . #inputTokens .~ 10
        (result, requests, dispatched) <- recording (map Right [large, mkTextResponse "question summary", finalTurn]) $ do
          s <- startSession weatherSignature registry compactCfg weatherQuestion >>= advanceSession weatherSignature registry compactCfg >>= paused >>= restored
          advanceSession weatherSignature registry compactCfg s
        assertFinished result
        dispatched @?= ["A", "B"]
        length requests @?= 3
        case reverse requests of
          ctx : _ -> do
            length [() | B.AssistantMessage _ <- V.toList (ctx ^. #messages)] @?= 1
            length [() | B.ToolResultMessage _ <- V.toList (ctx ^. #messages)] @?= 2
          _ -> assertFailure "missing request",
      testCase "tool infrastructure failure aborts remaining dispatch without retry" $ do
        let failing = mkRegistry [mkDynTool "A" "" (object []) (\_ -> throwError (BudgetExceeded "tool budget")), mkDynTool "B" "" (object []) (\_ -> pure (Right rich))]
        (result, requests, dispatched) <- recording [Right firstTurn] $ do
          s <- startSession weatherSignature failing cfg weatherQuestion
          advanceSession weatherSignature failing cfg s
        result @?= Left (BudgetExceeded "tool budget")
        length requests @?= 1
        dispatched @?= [],
      testCase "provider error payload is never dispatched" $ do
        let failed = firstTurn & #message . #stopReason .~ B.ErrorReason & #message . #errorMessage .~ Just "transport failed"
        (result, _, dispatched) <- recording [Right failed] (start >>= advanceSession weatherSignature registry cfg)
        result @?= Left (ProviderFailure "transport failed")
        dispatched @?= [],
      testCase "structured refusal preserves error and never dispatches partial calls" $ do
        let err = contentFiltered "refused"
            failed = firstTurn & #message . #stopReason .~ B.ErrorReason & #errorInfo .~ Just err
        (result, requests, dispatched) <- recording [Right failed] (start >>= advanceSession weatherSignature registry cfg)
        result @?= Left (ProviderError err)
        length requests @?= 1
        dispatched @?= [],
      testCase "ordinary tool failures are error-flagged model messages" $ do
        let unknown = mkToolCallResponse "unknown-id" "unknown-tool" (object [])
        (result, requests, _) <- recording (map Right [unknown, finalTurn]) $ do
          s <- start >>= advanceSession weatherSignature registry cfg >>= paused
          advanceSession weatherSignature registry cfg s
        assertFinished result
        case reverse requests of
          ctx : _ -> [p ^. #isError | B.ToolResultMessage p <- V.toList (ctx ^. #messages)] @?= [True]
          _ -> assertFailure "missing request",
      testCase "checkpoint rejects altered result names and duplicate results" $ do
        (result, _, _) <- recording [Right firstTurn] (start >>= advanceSession weatherSignature registry cfg >>= paused)
        case result of
          Right s -> case auditHistory s of
            [_, Exchange payload results Nothing] -> do
              let base = newSession "native" (sessionFingerprint s) (sessionTools s) "question"
                  changed = case results of
                    (call, output) : rest -> (call & #name .~ "different", output) : rest
                    [] -> []
              assertBool "name mismatch" (isLeft (base >>= appendExchange payload changed Nothing False))
              assertBool "duplicate result" (isLeft (base >>= appendExchange payload (results <> results) Nothing False))
            _ -> assertFailure "unexpected audit"
          Left err -> assertFailure (show err),
      testCase "schema changes under an existing tool name require restart" $ do
        let changed = mkRegistry [mkDynTool "A" "test" (object ["type" .= String "string"]) (\_ -> pure (Right rich)), mkDynTool "B" "test" (object []) (\_ -> pure (Right rich))]
        (result, requests, _) <- recording [] $ do
          s <- start
          continueSession weatherSignature changed cfg weatherQuestion s
        assertBool "schema rejected" (isLeft result)
        requests @?= [],
      testCase "fenced prompt uses identical dispatch and persistence parsing" $ do
        let promptCfg = cfg {protocol = ProtocolPrompt}
            proposal = mkTextResponse "```json\n{\"calls\":[{\"tool\":\"A\",\"args\":{}}]}"
        (result, _, dispatched) <- recording [Right proposal] $ do
          s <- startSession weatherSignature registry promptCfg weatherQuestion
          advanceSession weatherSignature registry promptCfg s >>= paused >>= restored
        assertBool "checkpoint returned" (not (isLeft result))
        dispatched @?= ["A"],
      testCase "final submission runs custom semantic validation" $ do
        let sig = mkSignature "Return a positive value" :: Signature AnswerWeatherQuestion Positive
            bad = mkToolCallResponse "bad" finalToolName (object ["value" .= (-1 :: Int)])
            good = mkToolCallResponse "good" finalToolName (object ["value" .= (2 :: Int)])
        (result, requests, dispatched) <- recording (map Right [bad, good]) $ do
          s <- startSession sig registry cfg weatherQuestion
          runSession sig registry cfg s
        case result of
          Right (SessionFinished answer s) -> do
            answer @?= Positive 2
            sessionTurns s @?= 2
          _ -> assertFailure (show result)
        length requests @?= 2
        dispatched @?= [],
      testCase "exact rational costs and timestamps survive checkpoint encoding" $ do
        let cost = BC.Cost (1 / 3) (BC.CostBreakdown (1 / 7) (2 / 9) (1 / 11) (1 / 13)) (BC.CostBasis (Set.singleton BC.StandardTokenRates) (Set.singleton BC.CacheWriteUsageNotReported))
            response =
              firstTurn
                & #message . #usage . #cost .~ cost
                & #message . #usage . #reasoningTokens .~ Just 5
                & #message . #usage . #availability .~ Just (BU.UsageAvailability (Set.singleton BU.CacheWriteUsage) False (Set.singleton (BU.BillingServiceTier "standard")))
                & #message . #timestamp .~ Just (read "2026-09-07 01:00:00 UTC")
                & #message . #errorMessage .~ Just "nonfatal diagnostic"
        (result, _, _) <- recording [Right response] (start >>= advanceSession weatherSignature registry cfg >>= paused)
        case result of
          Right s -> (eitherDecode (encode (encodeSession s)) >>= either (Left . show) Right . decodeSession) @?= Right s
          Left err -> assertFailure (show err),
      testCase "legacy checkpoints without billing metadata still decode" $ do
        let stripBilling (Object fields) = Object (KM.mapWithKey (\_ -> stripBilling) (KM.delete "basis" (KM.delete "availability" fields)))
            stripBilling (Array values) = Array (V.map stripBilling values)
            stripBilling other = other
        (result, _, _) <- recording [Right firstTurn] (start >>= advanceSession weatherSignature registry cfg >>= paused)
        case result of
          Right s -> decodeSession (stripBilling (encodeSession s)) @?= Right s
          Left err -> assertFailure (show err),
      testCase "tool progress round-trips and is omitted when finished" $ do
        let checkpoint progress = do
              let output = rich {result = result rich & #progress .~ progress}
              s <- newSession "native" Null Null "question"
              appendExchange (firstTurn ^. #message) [(c, output) | B.AssistantToolCall c <- V.toList (firstTurn ^. #message . #content)] Nothing False s
            mentions t = T.isInfixOf t . T.pack . show . encodeSession
        case (,) <$> checkpoint B.ToolFinished <*> checkpoint B.ToolRunning of
          Right (finished, running) -> do
            decodeSession (encodeSession finished) @?= Right finished
            decodeSession (encodeSession running) @?= Right running
            assertBool "finished results keep the existing encoding" (not (mentions "progress" finished))
            assertBool "running results are recorded" (mentions "running" running)
          Left err -> assertFailure (show err),
      testCase "context retry is bounded" $ do
        let compactCfg = cfg {compaction = CompactionConfig 0 1 True}
        (result, requests, dispatched) <- recording [Right firstTurn, Left (ContextWindowExceeded "full"), Right (mkTextResponse "summary"), Left (ContextWindowExceeded "again")] $ do
          s <- startSession weatherSignature registry compactCfg weatherQuestion >>= advanceSession weatherSignature registry compactCfg >>= paused
          advanceSession weatherSignature registry compactCfg s
        result @?= Left (ContextWindowExceeded "again")
        length requests @?= 4
        dispatched @?= ["A", "B"]
    ]
  where
    isLeft (Left _) = True
    isLeft _ = False

-- Separate API-valid shapes; neither mixes Claude signatures and Responses items.
reasoningFixtures :: [(B.Model, B.ThinkingContent)]
reasoningFixtures =
  [ claudeFixture,
    (B.mkModel B.OpenAIResponses "responses-test" "https://responses.example", B.ThinkingContent "" Nothing False (Just (B.ThinkingReplay B.OpenAIResponses "responses-test" (V.singleton (object ["type" .= String "reasoning", "id" .= String "rs_1", "encrypted_content" .= String "encrypted-bytes", "summary" .= ([] :: [Value])])))))
  ]

claudeFixture :: (B.Model, B.ThinkingContent)
claudeFixture = (B.mkModel B.AnthropicMessages "claude-test" "https://claude.example", B.ThinkingContent "" (Just "signature-bytes") False Nothing)

protocolTests :: [TestTree]
protocolTests =
  [ testCase "an explicit first-party model starts native and stays native across restore" $ do
      (started, startRequests, _) <- recordingRequests [] (startSessionWithModel firstParty weatherSignature registry auto weatherQuestion)
      fmap sessionProtocol started @?= Right "native"
      length startRequests @?= 0
      (answer, requests, dispatched) <- recordingRequests (echoing firstParty [firstTurn, finalTurn]) $ do
        s <- startSessionWithModel firstParty weatherSignature registry auto weatherQuestion >>= advanceSession weatherSignature registry auto >>= paused
        copy <- restoredBytes s
        if copy == s then pure () else throwError (ValidationFailure "round-trip differs")
        continueSession weatherSignature registry auto weatherQuestion copy >>= advanceSession weatherSignature registry auto
      assertFinished answer
      dispatched @?= ["A", "B"]
      case requests of
        [one, two] -> do
          mapM_ assertNative [one, two]
          context two ^. #messages
            @?= V.fromList
              [ B.user (Shikumi.Adapter.toPrompt weatherQuestion),
                B.AssistantMessage (firstTurn ^. #message),
                toolOutputMessage (B.ToolCall "call-A" "A" (object [])) rich,
                toolOutputMessage (B.ToolCall "call-B" "B" (object [])) rich,
                B.user (Shikumi.Adapter.toPrompt weatherQuestion)
              ]
        _ -> assertFailure "wrong request count",
    testCase "construction resolves automatic, explicit and model-free selections" $ do
      let cli = B.mkModel B.AnthropicMessagesCli "claude-test" "https://example.invalid" & #provider .~ "claude-cli"
          thirdParty = firstParty & #provider .~ "deepseek"
          selected model selection = do
            (result, requests, _) <- recording [] (startSessionWithModel model weatherSignature registry cfg {protocol = selection} weatherQuestion)
            requests @?= []
            pure (sessionProtocol <$> result)
      selected firstParty ProtocolAuto >>= (@?= Right "native")
      selected firstParty ProtocolPrompt >>= (@?= Right "prompt")
      selected cli ProtocolAuto >>= (@?= Right "prompt")
      selected thirdParty ProtocolAuto >>= (@?= Right "prompt")
      selected thirdParty ProtocolNative >>= (@?= Right "native")
      (modelFree, requests, _) <- recording [] (startSession weatherSignature registry auto weatherQuestion)
      requests @?= []
      fmap sessionProtocol modelFree @?= Right "prompt",
    testCase "a stored prompt checkpoint stays prompt under automatic selection" $ do
      let promptCfg = cfg {protocol = ProtocolPrompt}
          thinking = B.ThinkingContent "" Nothing False (Just (B.ThinkingReplay B.OpenAIResponses "session-test" (V.singleton (object ["type" .= String "reasoning"]))))
          -- Opaque reasoning gives the checkpoint a real protected prefix.
          opaque = promptProposal & #message . #content .~ V.cons (B.AssistantThinking thinking) (promptProposal ^. #message . #content)
      (answer, requests, dispatched) <- recordingRequests (echoing firstParty [opaque, promptFinal]) $ do
        s <- startSessionWithModel firstParty weatherSignature registry promptCfg weatherQuestion >>= advanceSession weatherSignature registry promptCfg >>= paused >>= restoredBytes
        if sessionPrefix s == Nothing then throwError (ValidationFailure "expected a protected prefix") else pure ()
        continueSession weatherSignature registry auto weatherQuestion s >>= advanceSession weatherSignature registry auto
      assertFinished answer
      dispatched @?= ["A", "B"]
      length requests @?= 2
      mapM_ (\r -> (V.length (context r ^. #tools), options r ^. #toolChoice) @?= (0, Nothing)) requests
      case answer of
        Right (SessionFinished _ s) -> do
          sessionProtocol s @?= "prompt"
          [c ^. #id_ | Exchange _ results Nothing <- auditHistory s, (c, _) <- results] @?= ["prompt-1-1", "prompt-1-2", "prompt-2-1"]
        _ -> pure (),
    testCase "an explicit conflict fails before any call on advance and continuation" $
      mapM_
        ( \(startWith, resumeWith) -> do
            let from = cfg {protocol = startWith}
                to = cfg {protocol = resumeWith}
                begin = startSessionWithModel firstParty weatherSignature registry from weatherQuestion
            (advanced, requests, dispatched) <- recording [] (begin >>= advanceSession weatherSignature registry to)
            assertValidationFailure "advance" advanced
            (requests, dispatched) @?= ([], [])
            (continued, moreRequests, moreDispatched) <- recording [] (begin >>= continueSession weatherSignature registry to weatherQuestion)
            assertValidationFailure "continue" continued
            (moreRequests, moreDispatched) @?= ([], [])
        )
        [(ProtocolNative, ProtocolPrompt), (ProtocolPrompt, ProtocolNative), (ProtocolAuto, ProtocolPrompt)],
    testCase "forced native mode still works with a custom interpreter" $ do
      let custom = B.mkModel (B.Custom "session-test") "custom" "https://example.invalid"
      (answer, requests, dispatched) <- recordingRequests (echoing custom [firstTurn, finalTurn]) (startSessionWithModel custom weatherSignature registry cfg weatherQuestion >>= runSession weatherSignature registry cfg)
      assertFinished answer
      dispatched @?= ["A", "B"]
      mapM_ assertNative requests,
    testCase "a matching ambient route supplies the full model" $ do
      let full = firstParty & #contextWindow .~ 4096
      (answer, requests, dispatched) <- recordingRouted full (echoing full [firstTurn, finalTurn]) runAuto
      assertFinished answer
      dispatched @?= ["A", "B"]
      map target requests @?= [full, full]
      mapM_ assertNative requests,
    testCase "a mismatched ambient route fails before any request or tool" $ do
      (answer, requests, dispatched) <- recordingRouted otherModel (echoing firstParty [firstTurn, finalTurn]) runAuto
      assertValidationFailure "route" answer
      (length requests, dispatched) @?= (0, []),
    testCase "a mismatched response model fails after one request and before any tool" $ do
      (answer, requests, dispatched) <- recordingRouted firstParty (echoing otherModel [firstTurn]) runAuto
      assertValidationFailure "response" answer
      (length requests, dispatched) @?= (1, []),
    testCase "caller-supplied withModel selects the matching model under another route" $ do
      let full = firstParty & #contextWindow .~ 4096
      (answer, requests, dispatched) <- recordingRouted otherModel (echoing full [firstTurn, finalTurn]) (withModel full runAuto)
      assertFinished answer
      dispatched @?= ["A", "B"]
      map target requests @?= [full, full]
  ]
  where
    otherModel = firstParty & #modelId .~ "another-model"
    runAuto :: (LLM :> es, Error ShikumiError :> es) => Eff es (SessionResult WeatherResp)
    runAuto = startSessionWithModel firstParty weatherSignature registry auto weatherQuestion >>= runSession weatherSignature registry auto

programTests :: [TestTree]
programTests =
  [ testCase "documented program example answers in two exchanges with no extraction" $ do
      run <- Example.programExample
      answeredWith (Example.Answer "Paris, France") (2, 2) run
      Example.dispatched run @?= ["city", "country"]
      (length (Example.requests run), Example.unused run) @?= (2, 0)
      case Example.requests run of
        [_, second] -> do
          map (^. #name) (V.toList (second ^. #tools)) @?= ["city", "country", finalToolName]
          [p ^. #toolCallId | B.ToolResultMessage p <- V.toList (second ^. #messages)] @?= ["call-A", "call-B"]
        _ -> assertFailure "wrong request count",
    testCase "the program equals a direct start and run on an identical script" $ do
      viaProgram <- Example.programExample
      direct <- Example.scripted Example.cityScript $ startCity defaultReActConfig >>= runSessionOutcome Example.signature Example.cities defaultReActConfig
      Example.result viaProgram @?= Example.result direct
      Example.requests viaProgram @?= Example.requests direct
      Example.dispatched viaProgram @?= Example.dispatched direct,
    testCase "an exhausted program returns a checkpoint holding both tool results" $ do
      run <- Example.scripted Example.cityScript (runProgram (Example.program limited) Example.cityQuestion)
      (Example.dispatched run, Example.unused run) @?= (["city", "country"], 1)
      case Example.result run of
        Right (SessionExhausted s) -> do
          counters s @?= (1, 1)
          [map ((^. #id_) . fst) results | Exchange _ results Nothing <- auditHistory s] @?= [["call-A", "call-B"]]
        other -> assertFailure (show other),
    testCase "documented budget extension finishes without repeating tools" $ do
      uninterrupted <- Example.programExample
      run <- Example.extendedExample
      answeredWith (Example.Answer "Paris, France") (2, 2) run
      Example.dispatched run @?= ["city", "country"]
      (Example.requests run, Example.unused run) @?= (Example.requests uninterrupted, 0),
    testCase "continuing an exhausted checkpoint resets the per-turn budget" $ do
      run <- Example.scripted Example.cityScript $ do
        outcome <- runProgram (Example.program limited) Example.cityQuestion
        saved <- Example.restore (outcomeCheckpoint outcome)
        resumed <- continueSession Example.signature Example.cities limited (Example.Question "Answer now.") saved
        (counters resumed,) <$> runSessionOutcome Example.signature Example.cities limited resumed
      Example.dispatched run @?= ["city", "country"]
      case Example.result run of
        Right (before, SessionAnswered answer s) -> do
          answer @?= Example.Answer "Paris, France"
          (before, counters s) @?= ((1, 0), (2, 1))
        other -> assertFailure (show other),
    testCase "mapping a program changes only the accepted answer" $ do
      let render (Example.Answer text) = T.toUpper text
          mapped limits = FMap (fmap render) (Example.program limits)
          runMapped limits = Example.result <$> Example.scripted Example.cityScript (runProgram (mapped limits) Example.cityQuestion)
          runPlain limits = Example.result <$> Example.scripted Example.cityScript (runProgram (Example.program limits) Example.cityQuestion)
      programShape (Example.program limited) @?= ShapeEmbed
      programShape (mapped limited) @?= ShapeFMap ShapeEmbed
      answered <- runMapped defaultReActConfig
      plainAnswered <- runPlain defaultReActConfig
      answered @?= fmap (fmap render) plainAnswered
      case answered of
        Right (SessionAnswered text _) -> text @?= "PARIS, FRANCE"
        other -> assertFailure (show other)
      exhausted <- runMapped limited
      plainExhausted <- runPlain limited
      fmap outcomeCheckpoint exhausted @?= fmap outcomeCheckpoint plainExhausted
      case exhausted of
        Right (SessionExhausted _) -> pure ()
        other -> assertFailure (show other),
    testCase "the model-free program uses the prompt protocol" $ do
      (outcome, requests, dispatched) <- recordingRequests (map Right [promptProposal, promptFinal]) (runProgram (reactSession weatherSignature registry auto) weatherQuestion)
      assertAnswered outcome
      dispatched @?= ["A", "B"]
      map (\r -> (V.length (context r ^. #tools), options r ^. #toolChoice)) requests @?= [(0, Nothing), (0, Nothing)],
    testCase "the explicit program follows the caller's route" $ do
      let explicit = reactSessionWithModel firstParty weatherSignature registry auto
          other = firstParty & #modelId .~ "another-model"
          script = echoing firstParty [firstTurn, finalTurn]
      (matching, requests, dispatched) <- recordingRouted firstParty script (runProgram explicit weatherQuestion)
      assertAnswered matching
      (length requests, dispatched) @?= (2, ["A", "B"])
      mapM_ assertNative requests
      (mismatched, none, noTools) <- recordingRouted other script (runProgram explicit weatherQuestion)
      assertValidationFailure "route" mismatched
      (length none, noTools) @?= (0, [])
      (pinned, pinnedRequests, _) <- recordingRouted other script (withModel firstParty (runProgram explicit weatherQuestion))
      assertAnswered pinned
      map target pinnedRequests @?= [firstParty, firstParty]
  ]
  where
    limited = defaultReActConfig {maxIters = 1}
    startCity config = startSessionWithModel Example.model Example.signature Example.cities config Example.cityQuestion
    counters s = (sessionTurns s, sessionIterations s)
    answeredWith expected counts run = case Example.result run of
      Right (SessionAnswered answer s) -> (answer, counters s) @?= (expected, counts)
      other -> assertFailure (show other)
    assertAnswered (Right (SessionAnswered answer _)) = answer @?= expectedWeather
    assertAnswered other = assertFailure (show other)

resultTests :: [TestTree]
resultTests =
  [ testCase "an ordinary exchange completes and records every tool result" $ do
      (result, requests, dispatched) <- step cfg [Right firstTurn]
      case result of
        Right (before, reported@(ExchangeCompleted s)) -> do
          stepCheckpoint reported @?= s
          counters s @?= (1, 1)
          length (auditHistory s) @?= length (auditHistory before) + 1
        other -> assertFailure (show other)
      (length requests, dispatched) @?= (1, ["A", "B"]),
    testCase "a recoverable tool error still completes the exchange" $ do
      (result, _, _) <- step cfg [Right (mkToolCallResponse "unknown-id" "unknown-tool" (object []))]
      case result of
        Right (_, ExchangeCompleted s) -> case reverse (auditHistory s) of
          Exchange _ [(_, output)] Nothing : _ -> Shikumi.Tool.Output.result output ^. #isError @?= True
          other -> assertFailure (show other)
        other -> assertFailure (show other),
    testCase "every rejection reports the audited correction and dispatches nothing" $
      mapM_
        ( \(label, using, response) -> do
            (result, requests, dispatched) <- recording [Right response, Right finalTurn] $ do
              s <- startSession weatherSignature registry using weatherQuestion
              first <- advanceSessionStep weatherSignature registry using s
              _ <- requestAgain using (stepCheckpoint first)
              pure first
            dispatched @?= []
            case result of
              Right reported@(ProposalRejected reason s) -> do
                stepCheckpoint reported @?= s
                counters s @?= (1, 1)
                case reverse (auditHistory s) of
                  Exchange payload [] correction : _ -> (payload, correction) @?= (response ^. #message, Just reason)
                  other -> assertFailure (label <> ": " <> show other)
                case requests of
                  [_, second] -> do
                    assertBool (label <> ": rejected message stays out") (B.AssistantMessage (response ^. #message) `notElem` V.toList (second ^. #messages))
                    V.last (second ^. #messages) @?= B.user ("Protocol correction: " <> reason)
                  _ -> assertFailure (label <> ": wrong request count")
              other -> assertFailure (label <> ": " <> show other)
        )
        [ ("invalid final", cfg, mkToolCallResponse "bad-final" finalToolName (object [])),
          ("duplicate IDs", cfg, mkToolCallsResponse [("same", "A", object []), ("same", "B", object [])]),
          ("no calls", cfg, mkTextResponse "just text"),
          ("mixed final", cfg, mkToolCallsResponse [("a", "A", object []), ("f", finalToolName, toJSON expectedWeather)]),
          ("malformed prompt JSON", cfg {protocol = ProtocolPrompt}, mkTextResponse "not json")
        ],
    testCase "a valid final is accepted once and needs a user turn to advance again" $ do
      (result, requests, dispatched) <- recording [Right finalTurn] $ do
        s <- start
        advanceSessionStep weatherSignature registry cfg s
      case result of
        Right reported@(FinalAccepted answer s) -> do
          answer @?= expectedWeather
          stepCheckpoint reported @?= s
          sessionFinished s @?= True
          -- The finished check precedes the budget check.
          mapM_
            ( \limit -> do
                (again, more, _) <- recording [] (advanceSessionStep weatherSignature registry cfg {maxIters = limit} s)
                assertValidationFailure "finished" again
                more @?= []
            )
            [6, 0, -1]
        other -> assertFailure (show other)
      (length requests, dispatched) @?= (1, []),
    testCase "a zero or negative limit returns the original checkpoint without a call" $
      mapM_
        ( \limit -> do
            let limited = cfg {maxIters = limit}
            (result, requests, dispatched) <- step limited []
            (requests, dispatched) @?= ([], [])
            case result of
              Right (before, reported@(IterationLimitReached s)) -> (s, stepCheckpoint reported) @?= (before, before)
              other -> assertFailure (show other)
            (ran, more, _) <- recording [] (start >>= \s -> (s,) <$> runSessionOutcome weatherSignature registry limited s)
            more @?= []
            case ran of
              Right (before, outcome) -> outcome @?= SessionExhausted before
              other -> assertFailure (show other)
            -- Compatibility checks precede the budget check.
            (incompatible, _, _) <- recording [] (start >>= advanceSessionStep weatherSignature (mkRegistry []) limited)
            assertValidationFailure "incompatible" incompatible
        )
        [0, -1],
    testCase "a run is exhausted after its last exchange, while the step reports the exchange" $ do
      let limited = cfg {maxIters = 1}
      (stepped, _, _) <- step limited [Right firstTurn]
      (ran, requests, dispatched) <- recording [Right firstTurn] (start >>= runSessionOutcome weatherSignature registry limited)
      case (stepped, ran) of
        (Right (_, ExchangeCompleted s), Right outcome) -> do
          outcome @?= SessionExhausted s
          outcomeCheckpoint outcome @?= s
        other -> assertFailure (show other)
      (length requests, dispatched) @?= (1, ["A", "B"]),
    testCase "a rejection on the last iteration exhausts the run and stays audited" $ do
      (ran, requests, _) <- recording [Right (mkTextResponse "just text")] (start >>= runSessionOutcome weatherSignature registry cfg {maxIters = 1})
      length requests @?= 1
      case ran of
        Right (SessionExhausted s) -> case reverse (auditHistory s) of
          Exchange _ [] (Just _) : _ -> counters s @?= (1, 1)
          other -> assertFailure (show other)
        other -> assertFailure (show other),
    testCase "a run continues past a rejection and may answer on its last iteration" $ do
      (ran, requests, dispatched) <- recording (map Right [mkTextResponse "just text", finalTurn]) (start >>= runSessionOutcome weatherSignature registry cfg {maxIters = 2})
      case ran of
        Right outcome@(SessionAnswered answer s) -> do
          answer @?= expectedWeather
          outcomeCheckpoint outcome @?= s
          counters s @?= (2, 2)
        other -> assertFailure (show other)
      (length requests, dispatched) @?= (2, []),
    testCase "paused-or-finished operations agree with the detailed ones" $ do
      let rejected = mkTextResponse "just text"
          both script limited old new = do
            one <- recording (map Right script) (start >>= old limited)
            two <- recording (map Right script) (start >>= new limited)
            one @?= two
          stepped limited s = coarseStep <$> advanceSessionStep weatherSignature registry limited s
          ran limited s = coarseOutcome <$> runSessionOutcome weatherSignature registry limited s
      mapM_
        (\(script, limit) -> both script cfg {maxIters = limit} (advanceSession weatherSignature registry) stepped)
        [([firstTurn], 6), ([rejected], 6), ([finalTurn], 6), ([], 0)]
      mapM_
        (\(script, limit) -> both script cfg {maxIters = limit} (runSession weatherSignature registry) ran)
        [([firstTurn, finalTurn], 6), ([firstTurn, finalTurn], 2), ([rejected, firstTurn, finalTurn], 6), ([firstTurn], 1), ([rejected], 1), ([], 0)],
    testCase "mapping changes only the answer" $ do
      (built, _, _) <- recording [] start
      case built of
        Left err -> assertFailure (show err)
        Right s -> do
          let n = 1 :: Int
          map (fmap (+ 1)) [ExchangeCompleted s, ProposalRejected "r" s, IterationLimitReached s, FinalAccepted n s]
            @?= [ExchangeCompleted s, ProposalRejected "r" s, IterationLimitReached s, FinalAccepted 2 s]
          map (fmap (+ 1)) [SessionAnswered n s, SessionExhausted s] @?= [SessionAnswered 2 s, SessionExhausted s]
          traverse (\_ -> Nothing :: Maybe Int) (SessionAnswered n s) @?= Nothing
          traverse (\_ -> Nothing :: Maybe Int) (SessionExhausted s) @?= Just (SessionExhausted s)
  ]
  where
    counters s = (sessionTurns s, sessionIterations s)
    -- The starting checkpoint and the result of one step from it.
    step using script = recording script $ do
      s <- startSession weatherSignature registry using weatherQuestion
      (s,) <$> advanceSessionStep weatherSignature registry using s
    -- Issue the next request; its scripted reply need not suit the protocol.
    requestAgain using = advanceSessionStep weatherSignature registry using
    coarseStep = \case
      ExchangeCompleted s -> SessionPaused s
      ProposalRejected _ s -> SessionPaused s
      IterationLimitReached s -> SessionPaused s
      FinalAccepted answer s -> SessionFinished answer s
    coarseOutcome = \case
      SessionAnswered answer s -> SessionFinished answer s
      SessionExhausted s -> SessionPaused s

assertNative :: Request -> Assertion
assertNative request = do
  let tools = V.toList (context request ^. #tools)
  map (^. #name) tools @?= ["A", "B", finalToolName]
  take 2 tools @?= V.toList (registryBaikai registry)
  options request ^. #toolChoice @?= Just B.ToolChoiceAuto
