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
