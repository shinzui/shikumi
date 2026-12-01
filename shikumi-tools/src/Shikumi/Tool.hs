{-# LANGUAGE GADTs #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Typed tools and their lowering to baikai's wire tool — the MasterPlan's
-- integration point #8, owned here and nowhere else.
--
-- A @t'Tool' i o@ is a named function from an input record @i@ to an output @o@,
-- runnable in any effect stack that has the @LLM@ and @Error ShikumiError@
-- capabilities (so a tool body may itself call sub-models and may signal failure
-- through the typed error channel — see the plan's Decision Log on why the row is
-- @(LLM, Error ShikumiError)@ rather than @IOE@). From a tool shikumi derives the
-- JSON Schema of @i@ (reusing "Shikumi.Schema"), lowers it to baikai's untyped
-- @Baikai.Tool { name, description, parameters }@, decodes the model's argument
-- JSON into a typed @i@ (or a t'ToolError', never a crash), runs the body, and
-- encodes the @o@ result back to observation text.
--
-- Heterogeneity is handled by the t'SomeTool' existential: it hides @i@/@o@ while
-- retaining, at wrap time, the schema\/decode\/encode dictionaries the wire boundary
-- needs. A t'ToolRegistry' is a name-keyed map of t'SomeTool's that a ReAct loop
-- dispatches against by the tool name the model emits at run time.
module Shikumi.Tool
  ( -- * Typed tools
    Tool (..),
    mkTool,
    toolSchemaOf,
    lowerTool,

    -- * Heterogeneous tools and the registry
    SomeTool (..),
    someToolName,
    someToolDescription,
    someToolSchema,
    lowerSomeTool,
    runErased,
    mkDynTool,
    DynErrorPolicy (..),
    mkDynToolWith,
    runErasedOutput,
    runToolCallOutput,
    ToolRegistry,
    mkRegistry,
    registryLookup,
    registryBaikai,
    registryNames,
    registryTools,

    -- * The typed error and the wire round-trip
    ToolError (..),
    isInfraToolError,
    renderToolError,
    runToolCall,
  )
where

import Baikai (ToolCall, emptyTool)
import Baikai qualified as B
import Control.Lens ((&), (.~), (^.))
import Data.Aeson (ToJSON, Value, encode)
import Data.ByteString.Lazy qualified as LBS
import Data.Generics.Labels ()
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Proxy (Proxy (..))
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8)
import Data.Vector (Vector)
import Data.Vector qualified as V
import Effectful (Eff, (:>))
import Effectful.Error.Static (Error, catchError, throwError)
import Shikumi.Error (ShikumiError (..), renderShikumiError)
import Shikumi.LLM (LLM)
import Shikumi.Schema (FromModel, ToSchema, Validatable, fromModelChecked, toSchema)
import Shikumi.Tool.Output (ToolOutput, renderToolOutput, textToolOutput)

-- ---------------------------------------------------------------------------
-- The typed tool
-- ---------------------------------------------------------------------------

-- | A typed tool: a named function from an input record @i@ to an output @o@. The
-- body is rank-2 over the effect row so the same value can run in any stack that
-- has @LLM@ and @Error ShikumiError@ — the exact row 'Shikumi.Program.runProgram'
-- provides, which is what lets a ReAct agent (built on the @Embed@ program node)
-- execute its tools without widening that row.
data Tool i o = Tool
  { name :: !Text,
    description :: !Text,
    run :: !(forall es. (LLM :> es, Error ShikumiError :> es) => i -> Eff es o)
  }

-- | Build a tool from a name, a description, and an effectful body. A pure tool is
-- just @\\i -> pure (f i)@. The schema\/decode\/encode dictionaries are not needed
-- here — they are captured later, at t'SomeTool' wrap time.
mkTool ::
  Text ->
  Text ->
  (forall es. (LLM :> es, Error ShikumiError :> es) => i -> Eff es o) ->
  Tool i o
mkTool = Tool

-- | The JSON Schema of a tool's input record, derived from @i@.
toolSchemaOf :: forall i o. (ToSchema i) => Tool i o -> Value
toolSchemaOf _ = toSchema (Proxy @i)

-- | Lower a typed tool to baikai's untyped wire tool, putting the derived input
-- schema into @parameters@. This is the single sanctioned typed -> wire lowering.
lowerTool :: forall i o. (ToSchema i) => Tool i o -> B.Tool
lowerTool t =
  emptyTool
    & #name .~ name t
    & #description .~ description t
    & #parameters .~ toolSchemaOf t

-- ---------------------------------------------------------------------------
-- The existential and the registry
-- ---------------------------------------------------------------------------

-- | A tool with its @i@/@o@ hidden, retaining the dictionaries needed to (a)
-- derive its input schema, (b) decode arguments from JSON into @i@, and (c) encode
-- its @o@ result to text — all captured at wrap time.
data SomeTool where
  SomeTool ::
    (ToSchema i, FromModel i, Validatable i, ToJSON o) =>
    Tool i o ->
    SomeTool
  DynTool ::
    Text ->
    Text ->
    Value ->
    DynErrorPolicy ->
    (forall es. (LLM :> es, Error ShikumiError :> es) => Value -> Eff es (Either ToolError ToolOutput)) ->
    SomeTool

-- | What dispatch does with a t'ShikumiError' a dynamic tool's body throws.
data DynErrorPolicy
  = -- | The typed-tool policy: infrastructure errors ('isInfraToolError')
    -- abort the loop and every other error becomes a 'ToolRunFailed'
    -- observation.
    ObserveRecoverableErrors
  | -- | Every thrown error aborts the loop. For a body that already returns
    -- each failure the model may see as a value, so anything it throws is an
    -- infrastructure fault: for example a remote call whose outcome is
    -- uncertain and must not be offered back to the model for a retry.
    PropagateErrors
  deriving stock (Eq, Show)

-- | Register a runtime schema and rich-result body without an input Haskell type.
-- Thrown errors follow 'ObserveRecoverableErrors'.
mkDynTool ::
  Text ->
  Text ->
  Value ->
  (forall es. (LLM :> es, Error ShikumiError :> es) => Value -> Eff es (Either ToolError ToolOutput)) ->
  SomeTool
mkDynTool n d s = DynTool n d s ObserveRecoverableErrors

-- | 'mkDynTool' with an explicit policy for thrown errors.
mkDynToolWith ::
  DynErrorPolicy ->
  Text ->
  Text ->
  Value ->
  (forall es. (LLM :> es, Error ShikumiError :> es) => Value -> Eff es (Either ToolError ToolOutput)) ->
  SomeTool
mkDynToolWith policy n d s = DynTool n d s policy

-- | The name of an erased tool.
someToolName :: SomeTool -> Text
someToolName (SomeTool t) = name t
someToolName (DynTool n _ _ _ _) = n

-- | The description of an erased tool.
someToolDescription :: SomeTool -> Text
someToolDescription (SomeTool t) = description t
someToolDescription (DynTool _ d _ _ _) = d

-- | The derived input JSON Schema of an erased tool.
someToolSchema :: SomeTool -> Value
someToolSchema (SomeTool t) = toolSchemaOf t
someToolSchema (DynTool _ _ s _ _) = s

-- | Lower an erased tool to baikai's wire tool.
lowerSomeTool :: SomeTool -> B.Tool
lowerSomeTool (SomeTool t) = lowerTool t
lowerSomeTool (DynTool n d s _ _) = emptyTool & #name .~ n & #description .~ d & #parameters .~ s

-- | Run an erased tool against a raw JSON arguments object: decode to the hidden
-- @i@, run the body, encode the @o@ to text. A decode failure becomes
-- 'ToolArgsInvalid', a body that throws a recoverable t'ShikumiError' becomes
-- 'ToolRunFailed', and a body that throws an infrastructure error
-- ('isInfraToolError') rethrows to abort the caller's loop.
runErased ::
  (LLM :> es, Error ShikumiError :> es) =>
  SomeTool ->
  Value ->
  Eff es (Either ToolError Text)
runErased st args = fmap (fmap renderToolOutput) (runErasedOutput st args)

-- | Rich dispatch. Typed tools and 'ObserveRecoverableErrors' dynamic tools
-- share the infrastructure error policy; a 'PropagateErrors' tool's thrown
-- errors always escape.
runErasedOutput :: (LLM :> es, Error ShikumiError :> es) => SomeTool -> Value -> Eff es (Either ToolError ToolOutput)
runErasedOutput (DynTool _ _ _ PropagateErrors body) args = body args
runErasedOutput (DynTool n _ _ ObserveRecoverableErrors body) args =
  body args `catchError` \_cs e ->
    if isInfraToolError e
      then throwError e
      else pure (Left (ToolRunFailed n (shikumiErrorText e)))
runErasedOutput (SomeTool t) args =
  case fromModelChecked args of
    Left err -> pure (Left (ToolArgsInvalid (name t) (shikumiErrorText err)))
    Right i ->
      (Right . textToolOutput . encodeText <$> run t i)
        `catchError` \_cs e ->
          if isInfraToolError e
            then throwError e
            else pure (Left (ToolRunFailed (name t) (shikumiErrorText e)))

-- | A heterogeneous tool set, keyed by tool name for O(log n) dispatch.
newtype ToolRegistry = ToolRegistry (Map Text SomeTool)

-- | Build a registry from a list of erased tools (last wins on a name clash).
mkRegistry :: [SomeTool] -> ToolRegistry
mkRegistry = ToolRegistry . Map.fromList . map (\st -> (someToolName st, st))

-- | Look a tool up by the name the model emitted.
registryLookup :: Text -> ToolRegistry -> Maybe SomeTool
registryLookup nm (ToolRegistry m) = Map.lookup nm m

-- | Every tool lowered to baikai's wire form, for @Context.tools@.
registryBaikai :: ToolRegistry -> Vector B.Tool
registryBaikai (ToolRegistry m) = V.fromList (map lowerSomeTool (Map.elems m))

-- | The names of the registered tools (the tool menu).
registryNames :: ToolRegistry -> [Text]
registryNames (ToolRegistry m) = Map.keys m

-- | The erased tools, in name order.
registryTools :: ToolRegistry -> [SomeTool]
registryTools (ToolRegistry m) = Map.elems m

-- ---------------------------------------------------------------------------
-- The typed error and the wire round-trip
-- ---------------------------------------------------------------------------

-- | A tool-call failure carried as a /value/. The agent feeds the rendered text
-- back to the model as an observation so it can recover, and records it in the
-- trajectory; infrastructure faults ('isInfraToolError': budget and
-- context-window exhaustion) bubble up as a t'ShikumiError' and abort the loop.
data ToolError
  = -- | the model named a tool the registry does not have
    ToolNotFound !Text
  | -- | tool name, decode-error message: the arguments did not match @i@
    ToolArgsInvalid !Text !Text
  | -- | tool name, failure message: the body signalled a t'ShikumiError'
    ToolRunFailed !Text !Text
  deriving stock (Show, Eq)

-- | Render a t'ToolError' as the observation text fed back to the model.
renderToolError :: ToolError -> Text
renderToolError = \case
  ToolNotFound nm -> "Error: no such tool \"" <> nm <> "\"."
  ToolArgsInvalid nm msg -> "Error: invalid arguments for \"" <> nm <> "\": " <> msg
  ToolRunFailed nm msg -> "Error: tool \"" <> nm <> "\" failed: " <> msg

-- | Find the named tool, decode, run, encode. The entry point the ReAct loop uses.
runToolCall ::
  (LLM :> es, Error ShikumiError :> es) =>
  ToolRegistry ->
  ToolCall ->
  Eff es (Either ToolError Text)
runToolCall reg tc =
  case registryLookup (tc ^. #name) reg of
    Nothing -> pure (Left (ToolNotFound (tc ^. #name)))
    Just st -> runErased st (tc ^. #arguments)

-- | Dispatch without projecting away structured result fields.
runToolCallOutput :: (LLM :> es, Error ShikumiError :> es) => ToolRegistry -> ToolCall -> Eff es (Either ToolError ToolOutput)
runToolCallOutput reg tc = case registryLookup (tc ^. #name) reg of
  Nothing -> pure (Left (ToolNotFound (tc ^. #name)))
  Just st -> runErasedOutput st (tc ^. #arguments)

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- | Compact-encode a JSON-serializable result to text for an observation.
encodeText :: (ToJSON a) => a -> Text
encodeText = decodeUtf8 . LBS.toStrict . encode

-- | Shared human-readable error rendering for tool observations.
shikumiErrorText :: ShikumiError -> Text
shikumiErrorText = renderShikumiError

-- | Which t'ShikumiError's must escape the agent loop rather than become
-- observations. Budget and context-window exhaustion are infrastructure faults:
-- the model cannot recover from them by reading an observation, and continuing
-- the loop would either overspend (budget) or deterministically re-fail
-- (context window). Everything else is a tool-level failure the model may route
-- around, so it is fed back as a 'ToolRunFailed' observation.
isInfraToolError :: ShikumiError -> Bool
isInfraToolError = \case
  BudgetExceeded {} -> True
  ContextWindowExceeded {} -> True
  _ -> False
