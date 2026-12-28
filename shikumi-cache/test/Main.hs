-- | EP-6 acceptance: the content-addressed cache key (integration point #7,
-- golden-pinned), the in-memory backend round-trip, the SQLite backend
-- round-trip and cross-process restart durability, the @cachedLLM@ memoizer (the
-- headline one-provider-call behaviour) via a counting stub, and
-- versioning\/invalidation. The server-backed Redis\/Postgres backends are tested
-- in their own packages (@shikumi-cache-redis@/@shikumi-cache-postgres@).
--
-- The SQLite restart test re-executes this binary as a subprocess in a "write"
-- and a "read" phase against the same temp file (selected by the
-- @SHIKUMI_SQLITE_PHASE@ / @SHIKUMI_SQLITE_FILE@ env vars), proving the entry
-- survives on disk across OS processes — not merely across handles in one
-- process.
module Main (main) where

import Baikai
  ( Compat (CompatAnthropicMessages),
    Context,
    Model,
    Options,
    Response,
    StopReason (ErrorReason),
    defaultAnthropicMessagesCompat,
    emptyContext,
    emptyModel,
    emptyOptions,
    emptyResponse,
    user,
    userAt,
  )
import Baikai qualified as B
import Baikai.Cost qualified as BC
import Baikai.Evidence qualified as E
import Baikai.Models.Generated (openai_gpt_4o_mini)
import Baikai.Speed (Speed (..))
import Baikai.ThinkingLevel (ThinkingLevel (..))
import Baikai.Usage qualified as BU
import Control.Exception (bracket)
import Control.Lens ((&), (.~), (^.))
import Data.Aeson (Result (..), Value (..), eitherDecode, encode, fromJSON, object, toJSON, (.=))
import Data.Aeson.KeyMap qualified as KM
import Data.Generics.Labels ()
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (nub)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Time.Clock (UTCTime)
import Data.Vector qualified as V
import Database.SQLite3 (Database, SQLData (SQLText), StepResult (Done))
import Database.SQLite3 qualified as SQL
import Effectful (Eff, IOE, liftIO, runEff, type (:>))
import Effectful.Concurrent (runConcurrent)
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Error.Static (runErrorNoCallStack)
import Shikumi.Cache
  ( CacheKey (..),
    CachedResponse (..),
    cacheKey,
    cachedLLM,
    cachedLLMWith,
    currentKeyVersion,
    defaultCacheConfig,
    entryTTL,
    lookupCache,
    storeCache,
  )
import Shikumi.Cache.Backend.Memory (newMemoryCache, runCacheMemory)
import Shikumi.Cache.Backend.SQLite (runCacheSQLite, withSQLiteCache)
import Shikumi.Cache.Key (canonicalJSON, requestToCanonicalValueVersioned, stripMessageTimestamps)
import Shikumi.Cache.ResponseJSON ()
import Shikumi.Decision
import Shikumi.Decision.Setting
import Shikumi.Decision.Side (Combiner (..), SideQuestion (..))
import Shikumi.Effect.Time (runTime)
import Shikumi.Error (ShikumiError (..))
import Shikumi.LLM (LLM (..), complete)
import Shikumi.LLM qualified as L
import Shikumi.LLM.Continuation (contextIdentity, requestOrigin, stampContinuation)
import Shikumi.LLM.Defaults
import Shikumi.Program qualified as P
import Shikumi.Routing (routeLLM, runRouting)
import Shikumi.Schema (field)
import Shikumi.Stream (atomicEventsFromResponse)
import Shikumi.Testing.DecisionFixtures
import Shikumi.Testing.Response (evidenceJSONResponse, evidenceMarkerResponse)
import Shikumi.Testing.StubLLM (captureLLMRequests)
import Shikumi.Testing.SystemOne (systemOneModel, systemOneResponder, systemOneResponse)
import System.Environment (getEnvironment, getExecutablePath, lookupEnv)
import System.Exit (ExitCode (ExitSuccess), exitFailure, exitSuccess)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess (env), proc, readCreateProcessWithExitCode)
import Test.Tasty (TestTree, defaultMain, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------

fixModel :: Model
fixModel = emptyModel & #modelId .~ "claude-sonnet-4-6" & #provider .~ "anthropic"

fixCtx :: Context
fixCtx =
  emptyContext
    & #systemPrompt .~ Just "You are helpful."
    & #messages .~ V.singleton (user "ping")

fixOpts :: Options
fixOpts = emptyOptions & #temperature .~ Just 0.0 & #maxTokens .~ Just 1024

-- | The pinned cache key for @(fixModel, fixCtx, fixOpts)@ — the value EP-7 must
-- reproduce. Captured from a first run; any drift in field set, canonical JSON,
-- or hash breaks this test.
pinnedKey :: T.Text
pinnedKey = "b31fd70140abbd0198c6b7caec748a8389bf93be909164bdcc340731b7032564"

stubResponse :: Response
stubResponse = emptyResponse

someTime :: UTCTime
someTime = read "2026-06-08 00:00:00 UTC"

-- | A counting stub interpreter of EP-1's @LLM@: every completion bumps the
-- counter and returns a fixed response. (The streaming op is unused.)
runCountingLLM :: (IOE :> es) => IORef Int -> Response -> Eff (LLM : es) a -> Eff es a
runCountingLLM ref resp = interpret $ \_ -> \case
  Complete {} -> liftIO (modifyIORef' ref (+ 1)) >> pure resp
  Stream {} -> pure []

-- ---------------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------------

-- | The fixed key/entry the SQLite restart test writes and reads back. Both the
-- write and read subprocess phases derive them identically from the fixtures.
restartKey :: CacheKey
restartKey = cacheKey fixModel fixCtx fixOpts

restartEntry :: CachedResponse
restartEntry = CachedResponse stubResponse someTime currentKeyVersion

main :: IO ()
main = do
  -- The SQLite restart test re-executes this binary with SHIKUMI_SQLITE_PHASE
  -- set, so a "write" then a "read" run hit the same on-disk file as distinct
  -- OS processes. These short-circuit before tasty runs.
  phase <- lookupEnv "SHIKUMI_SQLITE_PHASE"
  case phase of
    Just "write" -> sqliteWritePhase
    Just "read" -> sqliteReadPhase
    _ ->
      defaultMain $
        testGroup
          "shikumi-cache"
          [ testCase "decision cache hits clear evidence while evidence requests and streams dispatch" $ do
              cache <- newMemoryCache
              calls <- newIORef 0
              let ev =
                    E.baseEvidence
                      (E.evidenceRequest "historical")
                      "historical-call"
                      (E.EndpointIdentity "fixture" "custom" E.TransportHttpApi Nothing "fixture" Nothing)
                      "model"
                      E.noThinkingRequested
                      someTime
                      someTime
                      E.CallSucceeded
                      "digest"
                      "config"
                  response = systemOneResponse [("flag", FieldNoul (NoulEvidence 0.8))] & #evidence .~ Just ev
                  interpreter = interpret $ \_ -> \case
                    Complete {} -> liftIO (modifyIORef' calls (+ 1)) >> pure response
                    Stream {} -> liftIO (modifyIORef' calls (+ 1)) >> maybe (error "fixture") pure (atomicEventsFromResponse response)
                  requested = fixOpts & #evidence .~ Just (E.evidenceRequest "new")
              result <- runEff . runConcurrent . runTime . runErrorNoCallStack @ShikumiError . interpreter . runCacheMemory cache . cachedLLM $ do
                first <- complete fixModel fixCtx fixOpts
                hit <- complete fixModel fixCtx fixOpts
                fresh <- complete fixModel fixCtx requested
                events <- L.stream fixModel fixCtx fixOpts
                pure (first, hit, fresh, events)
              case result of
                Right (first, hit, fresh, events) -> do
                  first ^. #evidence @?= Just ev
                  hit ^. #evidence @?= Nothing
                  hit ^. #message . #content @?= first ^. #message . #content
                  fresh ^. #evidence @?= Just ev
                  assertBool "stream still dispatched" (not (null events))
                  eitherDecode (encode first) @?= Right (first & #evidence .~ Nothing)
                Left err -> assertFailure (show err)
              readIORef calls >>= (@?= 3),
            testCase "Decision settings reuse evidence with identical cache keys on all backends" $ do
              let fields = [("urgent", FieldNoul (NoulEvidence 0.6)), ("severity", FieldScore (ScoreEvidence (V.fromList [0.1, 0.3, 0.6]) (Just 0.8))), ("category", FieldChoice (ChoiceEvidence (Map.fromList [("billing", 0.2), ("technical", 0.8)]) (Just 0.8)))]
                  payload = \case FieldNoul e -> toJSON e; FieldChoice e -> toJSON e; FieldScore e -> toJSON e
                  values = [(k, payload e) | (k, e) <- fields]
              mapM_
                ( \(model, response) -> do
                    cache <- newMemoryCache
                    calls <- newIORef 0
                    seen <- newIORef []
                    let program = P.Predict assessmentSig P.emptyParams
                    result <- runEff . runConcurrent . runTime . runErrorNoCallStack @ShikumiError . runRouting model . runCountingLLM calls response . runCacheMemory cache . cachedLLM . captureLLMRequests seen . routeLLM $ do
                      a <- P.runProgram program (Ticket (field "x"))
                      b <- P.runProgram (P.mapParams (P.setDecisionSetting "urgent" (NoulSetting 0.7)) program) (Ticket (field "x"))
                      pure (a, b)
                    case result of
                      Right (a, b) -> assertBool "threshold flips result" (a /= b)
                      Left err -> assertFailure (show err)
                    readIORef calls >>= (@?= 1)
                    requests <- readIORef seen
                    case [cacheKey m c o | (m, c, o) <- requests] of
                      [a, b] -> a @?= b
                      _ -> assertFailure "expected two logical requests"
                )
                [(systemOneModel "jev-latest", systemOneResponse fields), (openai_gpt_4o_mini, evidenceJSONResponse values), (emptyModel, evidenceMarkerResponse values)],
            testCase "Side questions enter cache identity while combiner weights do not" $ do
              let fields = [("urgent", FieldNoul (NoulEvidence 0.4)), ("severity", FieldScore (ScoreEvidence (V.fromList [0.1, 0.3, 0.6]) (Just 0.8))), ("category", FieldChoice (ChoiceEvidence (Map.fromList [("billing", 0.2), ("technical", 0.8)]) (Just 0.8))), ("cannot_log_in", FieldNoul (NoulEvidence 0.95)), ("outage", FieldNoul (NoulEvidence 0.1))]
                  payload = \case FieldNoul e -> toJSON e; FieldChoice e -> toJSON e; FieldScore e -> toJSON e
                  values = [(k, payload e) | (k, e) <- fields]
                  login = SideQuestion "cannot_log_in" "Does the ticket say that customers cannot log in?" Nothing Nothing
                  outage = SideQuestion "outage" "Does the ticket report an outage?" Nothing Nothing
                  node qs ws = P.Predict assessmentSig (P.setCombiner "urgent" (NoulCombiner 1 ws 0) (P.setSideQuestions qs P.emptyParams))
                  plain = P.Predict assessmentSig P.emptyParams
              mapM_
                ( \(model, response) -> do
                    cache <- newMemoryCache
                    calls <- newIORef 0
                    seen <- newIORef []
                    result <- runEff . runConcurrent . runTime . runErrorNoCallStack @ShikumiError . runRouting model . runCountingLLM calls response . runCacheMemory cache . cachedLLM . captureLLMRequests seen . routeLLM $ do
                      a <- P.runProgram (node [login] [4]) (Ticket (field "x"))
                      b <- P.runProgram (node [login] [-4]) (Ticket (field "x"))
                      _ <- P.runProgram (node [login, outage] [4, 0]) (Ticket (field "x"))
                      _ <- P.runProgram (node [login {instructions = "Can customers not sign in?"}] [4]) (Ticket (field "x"))
                      _ <- P.runProgram plain (Ticket (field "x"))
                      pure (a, b)
                    case result of
                      Right (a, b) -> assertBool "weights change the answer" (a /= b)
                      Left err -> assertFailure (show err)
                    readIORef calls >>= (@?= 4)
                    requests <- readIORef seen
                    case [cacheKey m c o | (m, c, o) <- requests] of
                      [k1, k2, k3, k4, k5] -> do
                        k1 @?= k2
                        assertBool "adding, rewording and removing a question change the key" (length (nub [k1, k3, k4, k5]) == 4)
                      _ -> assertFailure "expected five logical requests"
                )
                [(systemOneModel "jev-latest", systemOneResponse fields), (openai_gpt_4o_mini, evidenceJSONResponse values), (emptyModel, evidenceMarkerResponse values)],
            testCase "Decision AssistantData cache codec round-trip" $ do
              let response = systemOneResponse [("flag", FieldNoul (NoulEvidence 0.8))]
              eitherDecode (encode response) @?= Right response,
            defaultsTests,
            keyTests,
            memoryTests,
            sqliteTests,
            memoizeTests,
            versioningTests
          ]

-- | Subprocess phase: store the fixed entry into the SQLite file named by
-- @SHIKUMI_SQLITE_FILE@, then exit. Nothing lingers in this process's memory.
sqliteWritePhase :: IO ()
sqliteWritePhase = do
  file <- requireEnv "SHIKUMI_SQLITE_FILE"
  withSQLiteCache file $ \c ->
    runEff . runCacheSQLite c $ storeCache restartKey restartEntry
  exitSuccess

-- | Subprocess phase: open the same file fresh and read the entry back; exit 0
-- iff it decodes to exactly the written entry.
sqliteReadPhase :: IO ()
sqliteReadPhase = do
  file <- requireEnv "SHIKUMI_SQLITE_FILE"
  got <- withSQLiteCache file $ \c -> runEff . runCacheSQLite c $ lookupCache restartKey
  if got == Just restartEntry then exitSuccess else exitFailure

requireEnv :: String -> IO String
requireEnv name =
  lookupEnv name >>= maybe (error ("missing env var: " <> name)) pure

keyTests :: TestTree
keyTests =
  testGroup
    "cache key"
    [ testCase "is a 64-char lowercase hex digest" $ do
        let CacheKey hex = cacheKey fixModel fixCtx fixOpts
        T.length hex @?= 64
        assertBool "all lowercase hex" (T.all (`elem` ("0123456789abcdef" :: String)) hex),
      testCase "is deterministic" $
        cacheKey fixModel fixCtx fixOpts @?= cacheKey fixModel fixCtx fixOpts,
      testCase "matches the pinned digest (the contract EP-7 reproduces)" $ do
        let CacheKey hex = cacheKey fixModel fixCtx fixOpts
        hex @?= pinnedKey,
      testCase "a different request yields a different key" $
        assertBool
          "temperature change must change the key"
          (cacheKey fixModel fixCtx fixOpts /= cacheKey fixModel fixCtx (fixOpts & #temperature .~ Just 0.7)),
      testCase "speed preference changes the key" $ do
        let standard = cacheKey fixModel fixCtx (fixOpts & #speed .~ Just SpeedStandard)
            fast = cacheKey fixModel fixCtx (fixOpts & #speed .~ Just SpeedFast)
        assertBool "explicit speed must be part of the key" (standard /= fast && fast /= cacheKey fixModel fixCtx fixOpts),
      testCase "baseUrl changes the key" $
        assertBool
          "endpoint routing must be part of the key"
          (cacheKey fixModel fixCtx fixOpts /= cacheKey (fixModel & #baseUrl .~ "https://proxy.internal") fixCtx fixOpts),
      testCase "model headers change the key" $
        assertBool
          "model default headers must be part of the key"
          ( cacheKey fixModel fixCtx fixOpts
              /= cacheKey (fixModel & #headers .~ Map.singleton "anthropic-beta" "context-1m-2025-08-07") fixCtx fixOpts
          ),
      testCase "options headers change the key" $
        assertBool
          "per-call headers must be part of the key"
          ( cacheKey fixModel fixCtx fixOpts
              /= cacheKey fixModel fixCtx (fixOpts & #headers .~ Map.singleton "anthropic-beta" "output-128k-2025-02-19")
          ),
      testCase "compat shim changes the key" $
        assertBool
          "compat request-shaping flags must be part of the key"
          ( cacheKey fixModel fixCtx fixOpts
              /= cacheKey (fixModel & #compat .~ CompatAnthropicMessages defaultAnthropicMessagesCompat) fixCtx fixOpts
          ),
      testCase "a declared wait tool changes the key" $ do
        let keyFor w = cacheKey fixModel (fixCtx & #waitTool .~ w) fixOpts
            unlimited = keyFor (Just B.defaultWaitTool)
            limited = keyFor (Just (B.WaitTool (Just 60)))
        assertBool "the wait tool and its limit must be part of the key" (unlimited /= keyFor Nothing && limited /= unlimited),
      testCase "message timestamps do not affect the key" $ do
        let t1 = read "2026-01-01 00:00:00 UTC" :: UTCTime
            t2 = read "2026-06-30 12:34:56 UTC" :: UTCTime
            ctxAt t = fixCtx & #messages .~ V.singleton (userAt t "ping")
        cacheKey fixModel (ctxAt t1) fixOpts @?= cacheKey fixModel (ctxAt t2) fixOpts
        cacheKey fixModel fixCtx fixOpts @?= cacheKey fixModel (ctxAt t1) fixOpts,
      testCase "stripMessageTimestamps removes only the payload-level timestamp" $ do
        let msg inner =
              object
                [ "tag" .= ("UserMessage" :: T.Text),
                  "contents"
                    .= object
                      [ "timestamp" .= ("2026-01-01T00:00:00Z" :: T.Text),
                        "content" .= [object ["args" .= object ["timestamp" .= inner]]]
                      ]
                ]
            stripped x = stripMessageTimestamps (toJSON [msg (x :: T.Text)])
        assertBool "nested timestamps still discriminate" (stripped "a" /= stripped "b")
        stripped "a" @?= stripped "a"
    ]

memoryTests :: TestTree
memoryTests =
  testGroup
    "memory backend"
    [ testCase "store-then-lookup returns the entry" $ do
        tv <- newMemoryCache
        let key = cacheKey fixModel fixCtx fixOpts
            entry = CachedResponse stubResponse someTime currentKeyVersion
        got <- runEff . runConcurrent . runCacheMemory tv $ (storeCache key entry >> lookupCache key)
        got @?= Just entry,
      testCase "an absent key returns Nothing" $ do
        tv <- newMemoryCache
        got <- runEff . runConcurrent . runCacheMemory tv $ lookupCache (CacheKey "deadbeef")
        got @?= Nothing
    ]

sqliteTests :: TestTree
sqliteTests =
  testGroup
    "sqlite"
    [ testCase "store-then-lookup round-trips a CachedResponse" $
        withSystemTempDirectory "shikumi-sqlite" $ \dir -> do
          let file = dir </> "cache.db"
          got <-
            withSQLiteCache file $ \c ->
              runEff . runCacheSQLite c $ (storeCache restartKey restartEntry >> lookupCache restartKey)
          got @?= Just restartEntry,
      testCase "billing metadata survives response JSON" $ do
        let response =
              emptyResponse
                & #message . #usage . #cost . #basis .~ BC.CostBasis (Set.singleton BC.StandardTokenRates) (Set.singleton BC.CacheWriteUsageNotReported)
                & #message . #usage . #availability .~ Just (BU.UsageAvailability (Set.singleton BU.CacheWriteUsage) False (Set.singleton (BU.BillingSpeed "fast")))
        eitherDecode (encode response) @?= Right response,
      testCase "tool reports are never written to response JSON" $ do
        let report = B.ToolReport (B.Reported [B.RefusedTool Nothing (Just (B.Command "secret-command"))]) B.ClaudeSuccess
            response = emptyResponse & #toolReport .~ report
        toJSON response @?= toJSON emptyResponse
        eitherDecode (encode response) @?= Right emptyResponse,
      testCase "legacy usage JSON without billing metadata still decodes" $ do
        let legacy = case toJSON BU.zeroUsage of
              Object fields -> Object (KM.delete "availability" (KM.mapWithKey (\k v -> if k == "cost" then stripBasis v else v) fields))
              other -> other
            stripBasis (Object fields) = Object (KM.delete "basis" fields)
            stripBasis other = other
        fromJSON legacy @?= Success BU.zeroUsage,
      testCase "an absent key returns Nothing" $
        withSystemTempDirectory "shikumi-sqlite" $ \dir -> do
          let file = dir </> "cache.db"
          got <- withSQLiteCache file $ \c -> runEff . runCacheSQLite c $ lookupCache (CacheKey "deadbeef")
          got @?= Nothing,
      testCase "restart: an entry written by one OS process is read by another from disk" $
        withSystemTempDirectory "shikumi-sqlite" $ \dir -> do
          let file = dir </> "restart.db"
          exe <- getExecutablePath
          baseEnv <- getEnvironment
          let runPhase ph =
                readCreateProcessWithExitCode
                  (proc exe []) {env = Just (baseEnv ++ [("SHIKUMI_SQLITE_PHASE", ph), ("SHIKUMI_SQLITE_FILE", file)])}
                  ""
          (wc, _, werr) <- runPhase "write"
          assertBool ("write phase failed: " <> werr) (wc == ExitSuccess)
          (rc, _, rerr) <- runPhase "read"
          assertBool ("read phase did not find the on-disk entry: " <> rerr) (rc == ExitSuccess),
      testCase "a corrupt row decodes as a MISS" $
        withSystemTempDirectory "shikumi-sqlite" $ \dir -> do
          let file = dir </> "corrupt.db"
          got <- withSQLiteCache file $ \c -> do
            insertRawSQLiteRow file restartKey "not json"
            runEff . runCacheSQLite c $ lookupCache restartKey
          got @?= Nothing,
      testCase "a dropped table degrades lookup/store to MISS / no-op" $
        withSystemTempDirectory "shikumi-sqlite" $ \dir -> do
          let file = dir </> "dropped.db"
          withSQLiteCache file $ \c -> do
            withRawSQLite file (`SQL.exec` "DROP TABLE shikumi_cache;")
            got <- runEff . runCacheSQLite c $ lookupCache restartKey
            got @?= Nothing
            runEff . runCacheSQLite c $ storeCache restartKey restartEntry
    ]

withRawSQLite :: FilePath -> (Database -> IO a) -> IO a
withRawSQLite file = bracket (SQL.open (T.pack file)) SQL.close

insertRawSQLiteRow :: FilePath -> CacheKey -> T.Text -> IO ()
insertRawSQLiteRow file key rawValue =
  withRawSQLite file $ \db ->
    bracket
      ( SQL.prepare
          db
          """
          INSERT OR REPLACE INTO shikumi_cache (key, value, stored_at)
          VALUES (?, ?, ?);
          """
      )
      SQL.finalize
      $ \stmt -> do
        SQL.bind stmt [SQLText (unCacheKey key), SQLText rawValue, SQLText "2026-06-08T00:00:00Z"]
        res <- SQL.step stmt
        res @?= Done

memoizeTests :: TestTree
memoizeTests =
  testGroup
    "memoize"
    [ testCase "routing then guarded cache preserves a compatible warm hit" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let model = B.mkModel B.AnthropicMessages "test" "https://provider.example"
            ctx = fixCtx & #messages .~ V.fromList [B.user "ping", B.AssistantMessage (stubResponse ^. #message & #content .~ V.singleton (B.AssistantThinking (B.ThinkingContent "" (Just "signature") False Nothing)))]
            opts = stampContinuation (requestOrigin model) (Just (contextIdentity ctx)) fixOpts
        result <- runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runRouting model . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLM . routeLLM $ do
          a <- complete emptyModel ctx opts
          b <- complete emptyModel ctx opts
          pure (a == b)
        result @?= Right True
        readIORef ref >>= (@?= 1),
      testCase "warm cache cannot bypass changed continuation origin or prefix" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let expected = fixModel & #api .~ B.AnthropicMessages & #baseUrl .~ "https://original.example"
            actual = expected & #modelId .~ "different"
            opts = stampContinuation (requestOrigin expected) (Just (contextIdentity fixCtx)) fixOpts
            key = cacheKey actual fixCtx opts
        runEff . runConcurrent . runCacheMemory tv $ storeCache key (CachedResponse stubResponse someTime currentKeyVersion)
        result <- runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLM $ complete actual fixCtx opts
        case result of
          Left (ValidationFailure _) -> pure ()
          _ -> assertFailure "cache bypassed continuation guard"
        readIORef ref >>= (@?= 0),
      testCase "same request twice contacts the provider once with equal outputs" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        Right (r1, r2) <-
          runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLM $ do
            a <- complete fixModel fixCtx fixOpts
            b <- complete fixModel fixCtx fixOpts
            pure (a, b)
        n <- readIORef ref
        n @?= 1
        r1 @?= r2,
      testCase "an in-memory hit does not replay the original call's tool report" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let report = B.ToolReport (B.Reported []) B.ClaudeSuccess
        result <-
          runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref (stubResponse & #toolReport .~ report) . cachedLLM $ do
            a <- complete fixModel fixCtx fixOpts
            b <- complete fixModel fixCtx fixOpts
            pure (a ^. #toolReport, b ^. #toolReport)
        result @?= Right (report, B.emptyToolReport),
      testCase "two different requests contact the provider twice" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        _ <-
          runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLM $ do
            _ <- complete fixModel fixCtx fixOpts
            complete fixModel fixCtx (fixOpts & #temperature .~ Just 0.7)
        n <- readIORef ref
        n @?= 2,
      testCase "an in-band error response is not memoized" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let errResp = stubResponse & #message . #stopReason .~ ErrorReason
        _ <-
          runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref errResp . cachedLLM $ do
            _ <- complete fixModel fixCtx fixOpts
            complete fixModel fixCtx fixOpts
        n <- readIORef ref
        n @?= 2,
      testCase "an entry older than entryTTL is a MISS; the refetched entry is a HIT" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let key = cacheKey fixModel fixCtx fixOpts
            cfg = defaultCacheConfig {entryTTL = Just 3600}
        runEff . runConcurrent . runCacheMemory tv $
          storeCache key (CachedResponse stubResponse someTime currentKeyVersion)
        _ <-
          runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLMWith cfg $
            complete fixModel fixCtx fixOpts
        _ <-
          runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLMWith cfg $
            complete fixModel fixCtx fixOpts
        n <- readIORef ref
        n @?= 1
    ]

versioningTests :: TestTree
versioningTests =
  testGroup
    "versioning"
    [ testCase "a current-version entry is a HIT (no provider call)" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let key = cacheKey fixModel fixCtx fixOpts
        runEff . runConcurrent . runCacheMemory tv $ storeCache key (CachedResponse stubResponse someTime currentKeyVersion)
        _ <- runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLM $ complete fixModel fixCtx fixOpts
        n <- readIORef ref
        n @?= 0,
      testCase "an entry with a foreign keyVersion is ignored (MISS, provider called)" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let key = cacheKey fixModel fixCtx fixOpts
        runEff . runConcurrent . runCacheMemory tv $ storeCache key (CachedResponse stubResponse someTime "shikumi-cache/v0")
        _ <- runEff . runErrorNoCallStack @ShikumiError . runConcurrent . runTime . runCacheMemory tv . runCountingLLM ref stubResponse . cachedLLM $ complete fixModel fixCtx fixOpts
        n <- readIORef ref
        n @?= 1,
      testCase "bumping the namespace version changes the hashed bytes" $
        assertBool
          "current and next-version canonical serializations must differ"
          ( canonicalJSON (requestToCanonicalValueVersioned currentKeyVersion fixModel fixCtx fixOpts)
              /= canonicalJSON (requestToCanonicalValueVersioned "shikumi-cache/v3" fixModel fixCtx fixOpts)
          )
    ]

defaultsTests :: TestTree
defaultsTests =
  testGroup
    "defaults and cache ordering"
    [ testCase "empty and equivalent explicit defaults have identical cache bytes" $ do
        let d = emptyRequestDefaults {defaultSpeed = Just SpeedFast, defaultThinking = Just ThinkingHigh}
            explicit = fixOpts & #speed .~ Just SpeedFast & #thinking .~ Just ThinkingHigh
        cacheKey fixModel fixCtx (applyRequestDefaults emptyRequestDefaults fixOpts) @?= cacheKey fixModel fixCtx fixOpts
        cacheKey fixModel fixCtx (applyRequestDefaults d fixOpts) @?= cacheKey fixModel fixCtx explicit,
      testCase "correct order separates effective speeds and reasoning then reuses equal options" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let fast = emptyRequestDefaults {defaultSpeed = Just SpeedFast}
            standard = emptyRequestDefaults {defaultSpeed = Just SpeedStandard}
            thinking = fast {defaultThinking = Just ThinkingHigh}
        r <- runEff
          . runErrorNoCallStack @ShikumiError
          . runConcurrent
          . runTime
          . runRouting fixModel
          . runCacheMemory tv
          . runCountingLLM ref stubResponse
          . cachedLLM
          $ do
            _ <- withRequestDefaults fast . routeLLM $ complete emptyModel fixCtx fixOpts
            _ <- withRequestDefaults standard . routeLLM $ complete emptyModel fixCtx fixOpts
            _ <- withRequestDefaults thinking . routeLLM $ complete emptyModel fixCtx fixOpts
            _ <- withRequestDefaults fast . routeLLM $ complete emptyModel fixCtx (fixOpts & #thinking .~ Just ThinkingHigh)
            pure ()
        r @?= Right ()
        readIORef ref >>= (@?= 3),
      testCase "misplaced cache masks changed defaults (documented counterexample)" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let run speed =
              runEff
                . runErrorNoCallStack @ShikumiError
                . runConcurrent
                . runTime
                . runCacheMemory tv
                . runCountingLLM ref stubResponse
                . withRequestDefaults (emptyRequestDefaults {defaultSpeed = Just speed})
                . cachedLLM
                $ complete fixModel fixCtx fixOpts
        _ <- run SpeedFast
        _ <- run SpeedStandard
        readIORef ref >>= (@?= 1),
      testCase "direct and default strict evidence bypass warm reads and writes" $ do
        tv <- newMemoryCache
        ref <- newIORef 0
        let evidence = (E.evidenceRequest "strict") {E.strictness = E.EvidenceRequired E.EvidenceFullyObserved}
            opts = fixOpts & #evidence .~ Just evidence
            key = cacheKey fixModel fixCtx opts
            entry = CachedResponse stubResponse someTime currentKeyVersion
            d = emptyRequestDefaults {defaultEvidence = Just evidence}
        runEff . runConcurrent . runCacheMemory tv $ storeCache key entry
        r <- runEff
          . runErrorNoCallStack @ShikumiError
          . runConcurrent
          . runTime
          . runCacheMemory tv
          . runCountingLLM ref stubResponse
          . cachedLLM
          $ do
            _ <- complete fixModel fixCtx opts
            _ <- withRequestDefaults d $ complete fixModel fixCtx fixOpts
            pure ()
        r @?= Right ()
        readIORef ref >>= (@?= 2)
        -- A write would replace the old timestamp even if the response is equal.
        got <- runEff . runConcurrent . runCacheMemory tv $ lookupCache key
        got @?= Just entry
        freshCache <- newMemoryCache
        _ <-
          runEff
            . runErrorNoCallStack @ShikumiError
            . runConcurrent
            . runTime
            . runCacheMemory freshCache
            . runCountingLLM ref stubResponse
            . cachedLLM
            . withRequestDefaults d
            $ complete fixModel fixCtx fixOpts
        absent <- runEff . runConcurrent . runCacheMemory freshCache $ lookupCache key
        absent @?= Nothing
    ]
