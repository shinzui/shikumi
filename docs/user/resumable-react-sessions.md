# Resumable ReAct sessions

Use the session API when an agent must pause after tools, save its conversation,
and accept another user turn. The legacy `react` and `reactWithTrajectory` APIs
remain ordinary `Program` constructors; they retain their separate extraction call:

```haskell
legacy = react signature registry defaultReActConfig
-- runProgram legacy input runs proposals followed by typed answer extraction.
```

Those programs always use the prompt protocol under `ProtocolAuto`. The session
API has three levels. Pick the highest one that gives you enough control:

| Entry point | Runs | Returns |
| --- | --- | --- |
| `reactSession`, `reactSessionWithModel` | a new session, as a `Program` | `SessionOutcome o` |
| `runSessionOutcome` | an existing checkpoint, until it stops | `SessionOutcome o` |
| `advanceSessionStep` | at most one assistant exchange | `SessionStep o` |

`startSession` and `startSessionWithModel` build a validated checkpoint without
calling the model. `continueSession` validates compatibility and appends new input
without calling the model or tools.

## Results

A run answers or runs out of iterations:

```haskell
outcome <- runProgram (reactSessionWithModel model signature registry config) input
let bytes = encode (encodeSession (outcomeCheckpoint outcome))
case outcome of
  SessionAnswered answer _ -> useAnswer answer
  SessionExhausted checkpoint -> extendLimitOrContinue checkpoint
```

`useAnswer` and `extendLimitOrContinue` stand for your code. Exhaustion is an
ordinary result, not an error, and its checkpoint is complete. To go on, either:

- raise `maxIters` and pass the checkpoint to `runSessionOutcome`, which adds no
  user message; or
- append a user turn with `continueSession`, which resets the per-turn count.

Neither runs an earlier tool again.

A step says what it did:

| `SessionStep o` | Meaning |
| --- | --- |
| `ExchangeCompleted checkpoint` | Every tool result is recorded, including ordinary tool errors. The task is not finished. |
| `ProposalRejected reason checkpoint` | The response was invalid and no tool ran. `reason` is the correction the model sees next. |
| `IterationLimitReached checkpoint` | The limit was already spent. Nothing was called. |
| `FinalAccepted answer checkpoint` | A final submission passed validation. |

The step that spends the last iteration still reports its own exchange or
rejection; only the next step returns `IterationLimitReached`. A run reports where
it stopped, so the same exchange ends a run as `SessionExhausted`.

`stepCheckpoint` and `outcomeCheckpoint` give the checkpoint to save in every case.
Both result types are functors over the answer, so `FMap (fmap f) program` changes
only an accepted answer. Provider failures, infrastructure errors and incompatible
checkpoints are still thrown as `ShikumiError`.

`advanceSession` and `runSession` are the same operations with a coarser result:
`SessionPaused checkpoint` or `SessionFinished answer checkpoint`.

## Complete offline examples

These examples are compiled and run as
[ReActSessionExample.hs](../../shikumi-tools/test/ReActSessionExample.hs) by the
package test suite. The scripted interpreter fails on any unexpected extra model
call, so a separate extraction call would fail them. Run them from the repository
root with:

```bash
nix develop .#ghc9124 -c cabal test shikumi-tools --test-options='-p documented'
```

- `programExample` runs a session program. The model requests two tools in one
  exchange and submits `Answer "Paris, France"` in the second.
- `extendedExample` gives the same program one iteration. It saves the exhausted
  checkpoint, then finishes with a larger limit. Each tool still runs once.
- `example` takes one step, encodes and decodes the checkpoint bytes, appends a
  follow-up question, and returns `Right ("Paris, France", 2)`: the answer and two
  cumulative assistant exchanges.

A production caller can save the bytes to its own storage and supply the same tool
registry bodies after decoding.

```haskell
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE OverloadedLabels #-}
{-# LANGUAGE OverloadedStrings #-}

-- | Offline examples compiled and executed by the shikumi-tools test suite.
module ReActSessionExample
  ( main,

    -- * Continuing a saved session
    example,

    -- * A session as a program
    programExample,
    extendedExample,
    program,
    model,
    signature,
    cities,
    cityQuestion,
    cityScript,
    Question (..),
    Answer (..),

    -- * The scripted model
    Run (..),
    scripted,
    restore,
  )
where

import Baikai qualified as B
import Control.Lens ((&), (.~), (^.))
import Data.Aeson (Value, eitherDecode, encode, object, (.=))
import Data.Generics.Labels ()
import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Vector qualified as V
import Effectful (Eff, IOE, liftIO, runEff, (:>))
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Error.Static (Error, runErrorNoCallStack, throwError)
import GHC.Generics (Generic)
import Shikumi.Adapter (ToPrompt)
import Shikumi.Agent.History (ReActSession, decodeSession, encodeSession, sessionTurns)
import Shikumi.Agent.ReAct
import Shikumi.Error (ShikumiError (..))
import Shikumi.LLM (LLM (..), complete)
import Shikumi.LLM.Continuation (validateRequestContinuation)
import Shikumi.Program (Program, runProgram)
import Shikumi.Schema (FromModel, ToSchema, Validatable)
import Shikumi.Signature (Signature, mkSignature)
import Shikumi.Tool (ToolRegistry, mkDynTool, mkRegistry)
import Shikumi.Tool.Output (textToolOutput)

newtype Question = Question {question :: Text}
  deriving stock (Generic)
  deriving anyclass (ToPrompt)

newtype Answer = Answer {answer :: Text}
  deriving stock (Generic, Show, Eq)
  deriving anyclass (ToSchema, FromModel)

instance Validatable Answer

signature :: Signature Question Answer
signature = mkSignature "Use the lookup tools and answer the question."

-- | The identity the session expects. A first-party provider and API make
-- 'ProtocolAuto' select native tool calls.
model :: B.Model
model = B.mkModel B.OpenAIResponses "session-example" "https://example.invalid" & #provider .~ "openai"

cityQuestion :: Question
cityQuestion = Question "Which city is stored, and in which country?"

-- | Two tools. Each makes a nested model call, which 'scripted' records.
cities :: ToolRegistry
cities = mkRegistry [stored "city" "Paris", stored "country" "France"]
  where
    stored name value = mkDynTool name ("Return the stored " <> name <> ".") (object []) $ \_ -> do
      _ <- complete B.emptyModel (B.emptyContext & #systemPrompt .~ Just ("dispatch:" <> name)) B.emptyOptions
      pure (Right (textToolOutput value))

-- | Both lookups in one exchange, then the final submission.
cityScript :: [B.Response]
cityScript =
  [ replying model [("call-A", "city", object []), ("call-B", "country", object [])],
    replying model [("final-A", finalToolName, object ["answer" .= ("Paris, France" :: Text)])]
  ]

program :: ReActConfig -> Program Question (SessionOutcome Answer)
program = reactSessionWithModel model signature cities

-- | Run the program to its validated answer.
programExample :: IO (Run (SessionOutcome Answer))
programExample = scripted cityScript (runProgram (program defaultReActConfig) cityQuestion)

-- | Spend a one-exchange budget, save the checkpoint, then finish it with a
-- larger budget. The tools are not run again.
extendedExample :: IO (Run (SessionOutcome Answer))
extendedExample = scripted cityScript $ do
  outcome <- runProgram (program defaultReActConfig {maxIters = 1}) cityQuestion
  case outcome of
    SessionAnswered _ _ -> pure outcome
    SessionExhausted checkpoint -> do
      saved <- restore checkpoint
      runSessionOutcome signature cities defaultReActConfig {maxIters = 2} saved

-- | Returns the typed answer and cumulative assistant exchange count.
example :: IO (Either ShikumiError (Text, Int))
example = do
  let registry = mkRegistry [mkDynTool "lookup" "Return the stored city." (object []) (\_ -> pure (Right (textToolOutput "Paris")))]
      cfg = defaultReActConfig {protocol = ProtocolNative}
      custom = B.mkModel (B.Custom "session-example") "example" "https://example.invalid"
      script =
        [ replying custom [("call-A", "lookup", object [])],
          replying custom [("final-A", finalToolName, object ["answer" .= ("Paris, France" :: Text)])]
        ]
  run <- scripted script $ do
    initial <- startSessionWithModel custom signature registry cfg (Question "Which city is stored?")
    first <- advanceSession signature registry cfg initial
    checkpoint <- case first of
      SessionPaused s -> pure s
      _ -> throwError (ValidationFailure "Expected a checkpoint")
    saved <- restore checkpoint
    resumed <- continueSession signature registry cfg (Question "Include the country too.") saved
    finished <- runSession signature registry cfg resumed
    case finished of
      SessionFinished (Answer text) s -> pure (text, sessionTurns s)
      SessionPaused _ -> throwError (ValidationFailure "Iteration budget exhausted")
  pure (result run)

-- | Write a checkpoint to bytes and read it back. An application would keep the
-- bytes in its own storage in between.
restore :: (Error ShikumiError :> es) => ReActSession -> Eff es ReActSession
restore checkpoint = do
  let bytes = encode (encodeSession checkpoint)
      decoded = eitherDecode bytes >>= either (Left . show) Right . decodeSession
  either (throwError . ValidationFailure . T.pack) pure decoded

-- | A reply that echoes the requested model, as conforming providers do.
replying :: B.Model -> [(Text, Text, Value)] -> B.Response
replying target calls =
  B.emptyResponse
    & #model .~ target
    & #message . #content .~ V.fromList [B.AssistantToolCall (B.ToolCall callId name args) | (callId, name, args) <- calls]

-- | A scripted run: its result, the requests sent to the model, the tools run in
-- order, and the number of replies left unused.
data Run a = Run
  { result :: !(Either ShikumiError a),
    requests :: ![B.Context],
    dispatched :: ![Text],
    unused :: !Int
  }
  deriving stock (Show)

-- | Answer model calls from a script, failing on any extra one.
scripted :: [B.Response] -> Eff '[LLM, Error ShikumiError, IOE] a -> IO (Run a)
scripted script action = do
  replies <- newIORef script
  sent <- newIORef []
  tools <- newIORef []
  outcome <-
    runEff
      . runErrorNoCallStack
      . interpret
        ( \_ -> \case
            Complete target ctx opts
              | Just name <- T.stripPrefix "dispatch:" =<< ctx ^. #systemPrompt -> do
                  liftIO (modifyIORef' tools (<> [name]))
                  pure B.emptyResponse
              | otherwise -> do
                  either throwError pure (validateRequestContinuation target ctx opts)
                  liftIO (modifyIORef' sent (<> [ctx]))
                  next <- liftIO . atomicModifyIORef' replies $ \case
                    [] -> ([], Nothing)
                    reply : rest -> (rest, Just reply)
                  maybe (throwError (ProviderFailure "Unexpected extra model call")) pure next
            Stream {} -> pure []
        )
      $ action
  Run outcome <$> readIORef sent <*> readIORef tools <*> (length <$> readIORef replies)

main :: IO ()
main = do
  example >>= print
  answered <- programExample
  print (fmap (() <$) (result answered))
```

## Protocols, validation, and call accounting

A session uses one tool protocol for its whole life. It is chosen at construction:

| `protocol` | `startSessionWithModel`, `reactSessionWithModel` | `startSession`, `reactSession` |
| --- | --- | --- |
| `ProtocolAuto` (default) | native for `openai` over Chat Completions or Responses and `anthropic` over Messages; prompt for every other model, including CLI, third-party and custom hosts | prompt |
| `ProtocolNative` | native | native |
| `ProtocolPrompt` | prompt | prompt |

The model-free constructors cannot see a surrounding router's model, so they choose
prompt under `ProtocolAuto` even inside a routing scope. Legacy `react` does the same.
If you relied on prompt behavior for an explicit first-party model, set
`ProtocolPrompt`.

The checkpoint stores the concrete choice. On resume, `ProtocolAuto` accepts
whichever protocol is stored and never converts it, so older prompt checkpoints stay
prompt. An explicit `ProtocolNative` or `ProtocolPrompt` must match the stored
protocol; a conflict fails with `ValidationFailure` before any model or tool call.

Native requests preserve the exact assistant payload, original IDs, thinking
signatures, and ordered tool results.

The reserved tool `shikumi_submit_final` receives arguments matching the output
record's `ToSchema`. `FromModel` and `Validatable` must both accept the arguments.
A valid submission returns immediately with no extraction call. A final mixed
with other calls, empty/duplicate IDs, or cut-off arguments rejects the entire
proposal before any tool runs. The original response remains in `auditHistory`;
`promptMessages` instead contains a corrective user message. Ordinary tool errors
produce error-flagged tool results. Infrastructure exceptions propagate.

Prompt sessions request this JSON grammar (including for final submission):

```json
{"calls":[{"tool":"shikumi_submit_final","args":{"answer":"Paris, France"}}]}
```

Prompt actions receive session-local IDs `prompt-<cumulative turn>-<action index>`.
They are stored for validation and audit; prompt requests use textual observations.
Native IDs are never manufactured. The final name must not appear in the registry.

Without compaction or retries, each advance uses one proposal call. Tools can make
their own nested model calls. Each summary adds one model call; context-window
recovery retries the proposal at most once. `maxIters` limits assistant exchanges
per user turn; exhaustion returns a checkpoint without extracting a guess.
Continuation resets that limit. Advancing a finished session requires a new user
turn first. `sessionTurns` counts all exchanges, including rejected proposals.

## Rich output and persistence

`mkDynTool` takes a runtime name, description, input schema, and effectful body
returning `Either ToolError ToolOutput`. The body is responsible for validating
its runtime arguments. `ToolOutput` retains `result` (native blocks and error flag),
`structuredContent`, and raw `extensionBlocks`. `runToolCallOutput` preserves these
fields; `runToolCall` projects to text for legacy callers. Structured JSON and
extension blocks become explicitly labeled text blocks in model messages.
Error flags become explicit `Tool error:` labels in text projections.
Images remain native image blocks; text projection includes labeled image JSON.
Current providers may reject image tool results: preservation is not transport
support, and session code does not silently remove images.

`encodeSession` produces version-2 JSON; encode that `Value` with Aeson for storage.
`decodeSession` validates the completed-exchange structure. Unknown versions,
unresolved exchanges, mismatched results, duplicate accepted IDs, and invalid
metadata are rejected. It preserves supported user/assistant blocks, timestamps,
usage, exact rational costs, outputs, and compaction state using local parsers.

Compatibility compares instruction, input-field metadata, output schema, and
registry names, schemas, and descriptions exactly, and requires a configuration that
admits the stored protocol. A schema or tool
menu change requires an explicit `startSession`; no additional tools are silently
admitted on continuation. Registry bodies, connections, and credentials are never
serialized. The caller must restore compatible implementations; body behavior
cannot be inferred from schemas. Like legacy ReAct, sessions do not use signature
demonstrations.

Compaction replaces only whole completed entries in the request view. Full audit
history remains available, while `promptMessages` exposes the summary and retained
tail. A retained assistant's tool results always stay with that assistant.

## Recovery boundary

A returned checkpoint contains every result of its accepted exchange. Resuming
it never executes those tools again. A crash or exception during dispatch, or
before a completed checkpoint is returned and saved, can leave external effects
without a durable checkpoint. Reconcile those effects before retrying; sessions
do not guarantee exactly-once side effects across that boundary. Checkpoints are
caller-owned conversation data, and structural validation does not authenticate
an edited checkpoint. Store and retain them according to your application's needs.


## Reasoning continuation and checkpoint migration

Version 2 records the resolved request provider, API, model ID and endpoint, plus
an exact protected system/tools/message prefix when the request view contains
opaque reasoning. This is request identity, not an attested provider model:
Baikai responses echo the requested model. Optional observed-model evidence is
separate and an alias need not equal that reported model string. Responses replay
API/model scope must agree with the echoed request identity before tools run.
Headers and API keys are never included in checkpoint origin fields. Endpoints
with userinfo, query strings or fragments remain unknown rather than persisting
potential credentials; use a credential-free endpoint for resumable reasoning.

`startSessionWithModel model signature registry config input` establishes a
requested identity before the first call and resolves `ProtocolAuto` against it. It
stores only that public identity and the chosen protocol, and it does not route.
Use `runRouting model . runLLMWith providers . routeLLM` around the session action
to supply the full model configuration, including compatibility settings and
credentials. Without routing, session calls use a minimal model built from that
identity.

The routed model must match the session's. Otherwise the first call fails with
`ValidationFailure` before a request is sent. When the ambient model is a different
one, select the session's model yourself with
[`withModel`](effects-and-runtime.md) inside `routeLLM`:

```haskell
runRouting ambientModel . runLLMWith providers . routeLLM $
  withModel sessionModel $
    runProgram (reactSessionWithModel sessionModel signature registry config) input
```

That scope also covers model calls made by tools and by compaction summaries, which
is why the session does not install it for you.

The supported order from the action toward the provider is routing, continuation
validation, cache/trace, final validation and private-metadata removal, transport.
For example, the wrappers inside the error, routing, cache and time handlers are
`runLLMWith providers . cachedLLM . routeLLM`. `routeLLM` and both cache memoizers
now require `Error ShikumiError` in their effect row. The metadata key
`shikumi.continuation.v1` is reserved and must survive intermediate wrappers.
Custom interpreters that bypass the built-in boundaries must call
`validateRequestContinuation` after resolving their model and before returning
cached output or dispatching transport, then remove private metadata at transport
with `stripContinuationMetadata`. They must echo the resolved request model in a
conforming response. Framework checks cannot enforce a custom interpreter that
ignores this contract.

Version-1 checkpoints still decode. Their origin is explicitly unknown: plain
histories bind only after a resolved request and conforming response. Old opaque
histories require an explicit restart; selecting today's ambient model never
blesses their old signatures. Future unknown checkpoint versions fail locally.
Changing provider, API, model, endpoint, system, tools or protected message order
fails with `ValidationFailure` before the provider or new tools execute. Appending
new user turns is supported; changing message construction timestamps is harmless.

A signed thinking block, redacted block or Responses replay item protects its
prefix even when its visible text is empty. Proactive compaction defers whenever
it would replace the prefix of a retained opaque exchange. Context-overflow
recovery in that situation fails with a restart diagnostic without calling a
summarizer or retrying the invalid request. Plain histories retain bounded
compaction and retry behavior.

`renderSessionSummaryInput old` supplies readable audit text for separately
obtaining a summary: it excludes signatures, encrypted replay, redacted thinking,
images and uninterpreted extension blocks structurally. Readable assistant text,
non-redacted thinking, tool arguments, native text results and structured results
remain. Automatic summaries use the same projection. The original checkpoint
retains every opaque byte.

After reviewing a plain-text summary, create a separate conversation:

```haskell
fresh = restartSessionFromSummary "Caller-approved account of prior work" old
```

This pure operation returns `Either HistoryError ReActSession`, performs no model
or tool calls, and leaves `old` available for audit. The result has no old native
exchanges and no bound origin. Store it separately; restart never silently
rewrites an archive or modifies a signed exchange.

## Verified Responses checkpoint workflow

`jitsurei-responses` demonstrates a completed lookup exchange, checkpoint JSON
encoding/decoding, a new user turn and a validated native final submission.
Run it with the [offline command](effects-and-runtime.md#a-complete-responses-workflow).
The real adapter test captures outgoing JSON and compares the full reasoning
item, including its empty summary, encrypted continuation and unknown extension
fields. It checks distinct item IDs and `call_id` values, tool-result ordering,
and exactly one tool execution across resume.

An empty reasoning summary does not mean there is no state to preserve. Replay
opaque items exactly with their original provider/API/model/endpoint and protected
prefix. Changing the routed model or API fails before another HTTP request;
compacting away a prefix while retaining dependent opaque state also fails.
Use `restartSessionFromSummary` with caller-approved text to create a fresh,
separate conversation when changing origin. Keep the original audit independently;
never reconstruct encrypted continuation from the human-readable summary.

The example reports whether it sent opaque continuation on resume, without printing
the payload. Exact wire replay is proved by the loopback tests. A live final answer
alone, especially one with no continuation, is not that proof.
