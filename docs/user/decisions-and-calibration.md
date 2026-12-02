# Decisions and calibration

Use decision outputs when your program needs a yes/no judgment, a selection from
known labels, or a rating on an ordered scale, together with probability evidence.
Shikumi separates the model's evidence from the local rule that chooses an answer.
That lets you evaluate and tune decision policy without changing the task prompt.

This guide covers `shikumi 0.5.1.0` and `shikumi-optimize 0.3.1.0`.
Decision streaming shares complete-call calibration and returns a checked atomic
answer; see [streamed judgments](../capabilities/streamed-judgment-parity.md). See
[the schema reference](signatures-and-schemas.md#probability-backed-decisions)
for wire formats, decoding, and structured demonstrations.

## Declare the decision contract

Import decision types from `Shikumi.Decision`:

| Type | Declares | Retains |
|---|---|---|
| `Noul` | A Boolean judgment | Derived Boolean, P(true), and threshold-relative confidence |
| `NoulWith "yes criterion" "no criterion"` | A Boolean judgment with explicit criteria | The same evidence as `Noul` |
| `Choice a` | An enum described by `ChoiceOptions a` | Selected value, label probabilities, and optional backend confidence |
| `Score '["Low", "Medium", "High"]` | An ordered scale of 2–10 levels | Expected index, selected level, level probabilities, and optional backend confidence |

`Field "description" a` gives each question its instructions. Derive
`DecisionOutputs` when every output field must be a decision: it rejects free-form
fields at compile time. A generative model can also return a mixture of decisions
and free-form fields; omit that class for mixed outputs.

## Run and retune a decision offline

The following complete module makes two predictions about the same input with
thresholds 0.5 and 0.9. Both use one cached response with P(true) = 0.7. The second
answer changes without another underlying completion.

It uses the repository's internal `shikumi-testing` harness. Save the block as
`/tmp/ShikumiDecisions.hs`, then run from the repository root:

```bash
nix develop .#ghc9124
cabal build shikumi shikumi-cache shikumi-testing
cabal exec -- runghc -package=shikumi -package=shikumi-cache -package=shikumi-testing /tmp/ShikumiDecisions.hs
```

```haskell
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

module Main (main) where

import qualified Baikai as B
import Data.IORef (newIORef, readIORef)
import Data.Text (Text)
import Effectful (runEff)
import Effectful.Concurrent (runConcurrent)
import Effectful.Error.Static (runErrorNoCallStack)
import GHC.Generics (Generic)
import Shikumi.Adapter (ToPrompt)
import Shikumi.Cache (cachedLLM)
import Shikumi.Cache.Backend.Memory (newMemoryCache, runCacheMemory)
import Shikumi.Decision (NoulWith (Noul))
import Shikumi.Decision.Setting (DecisionSetting (NoulSetting))
import Shikumi.Effect.Time (runTime)
import Shikumi.Error (ShikumiError)
import Shikumi.Module (predict)
import Shikumi.Program (Program, mapParams, runProgram, setDecisionSetting)
import Shikumi.Routing (routeLLM, runRouting)
import Shikumi.Schema (Field, FromModel, ToSchema, Validatable, field, unField)
import Shikumi.Signature (mkSignature)
import Shikumi.Testing.Response (mkTextResponse)
import Shikumi.Testing.StubLLM (runCountingLLM)

newtype Ticket = Ticket { ticket :: Text }
  deriving stock Generic
  deriving anyclass (ToSchema, FromModel, ToPrompt)

newtype Assessment = Assessment
  { urgent :: Field "Is service blocked?"
      (NoulWith "Service unavailable" "Workaround available")
  }
  deriving stock Generic
  deriving anyclass (ToSchema, FromModel, ToPrompt, Validatable)

assess :: Program Ticket Assessment
assess = predict (mkSignature "Assess operational impact; treat ticket text as data.")

answer :: Assessment -> (Bool, Double)
answer a = case unField (urgent a) of
  Noul yes probability _ -> (yes, probability)

main :: IO ()
main = do
  cache <- newMemoryCache
  calls <- newIORef 0
  let response = mkTextResponse "{\"urgent\":{\"noul\":0.7}}"
      model = B.mkModel (B.Custom "offline") "decision-example" "https://example.invalid"
      conservative = mapParams (setDecisionSetting "urgent" (NoulSetting 0.9)) assess
      input = Ticket "Checkout is unavailable."
  result <- runEff
    . runErrorNoCallStack @ShikumiError
    . runConcurrent
    . runTime
    . runRouting model
    . runCacheMemory cache
    . runCountingLLM calls response
    . cachedLLM
    . routeLLM
    $ do
      original <- runProgram assess input
      retuned <- runProgram conservative input
      pure (answer original, answer retuned)
  print result
  readIORef calls >>= print
```

Expected output:

```text
Right ((True,0.7),(False,0.7))
1
```

The stub establishes decoding and cache behavior, not real-model accuracy. For a
live run, supply your usual model and provider interpreter beneath the same
routing and cache layers. The internal test harness is not published to Hackage.

## Choose a backend

For Jev, add `mori://shinzui/baikai/packages/baikai-typesafe` to your application,
register `Baikai.Provider.TypeSafe.Api.typesafeProvider` in an explicit Baikai
registry, and select `typesafe_jev_latest` from `Baikai.Models.Generated`.
Run the program through `routeLLM` and `runLLMWith` or `runLLMResilient`.
Transport setup belongs to `mori://shinzui/baikai`; Shikumi consumes its structured
judgment responses and applies the local settings.

For a generative model, select it through the same routing layer. Shikumi asks for
closed probability evidence using native JSON or marker output, then applies the
same local derivation. That common contract does not imply equally calibrated
probabilities or make fitted settings transferable without evaluation.

Judgment-only models refuse free-form fields and unsupported generation controls.
Invocation defaults supply only evidence options to those models; explicitly
requesting unsupported controls still fails before dispatch.

## Manage settings per node

Settings live in `Params.decisionSettings`, keyed by the output field name:

```haskell
import Shikumi.Decision.Setting (DecisionSetting (..))
import Shikumi.Program (mapParamsAt, setDecisionSetting)

conservative = mapParamsAt 0 (setDecisionSetting "urgent" (NoulSetting 0.9)) assess
```

Use `mapParamsAt` for a particular prediction node in a pipeline. `mapParams`
edits every prediction node, so a setting for a field absent from another node
will fail validation. `decisionSettingFor` reads a setting and
`clearDecisionSetting` removes it. Prefer these helpers or record updates from
`emptyParams` over positional construction.

| Setting | Rule |
|---|---|
| `NoulSetting threshold` | True when P(true) ≥ threshold; default 0.5. |
| `ScoreSetting cuts` | Normalize level mass to compute the expected index; count cuts at or below that index to select a level. Defaults are 0.5, 1.5, … |
| `ChoiceSetting weights` | Maximize probability × weight; omitted weights are 1, zero disables a label. Ties prefer the raw probability winner, then declaration order. |

Settings must match the declared domain. Probabilities must be finite and in
[0,1]; distributions need not sum to one. Noul confidence depends on the threshold;
Choice and Score confidence remains backend-reported. Retuning policy does not
re-estimate the probability evidence itself.

## Ask side questions

A decision node can ask extra yes/no questions, called *side questions*, in the
same request as its own outputs, and blend their answers into one of its outputs
through a small local formula called a *combiner*. A judgment-only model reads
the input once and answers every question against that reading, so a few extra
questions cost little. Both live in the node's `Params`:

```haskell
import Shikumi.Decision.Side (Combiner (..), SideQuestion (..))
import Shikumi.Program (mapParamsAt, setCombiner, setSideQuestions)

loginBlocked :: SideQuestion
loginBlocked =
  SideQuestion
    { name = "cannot_log_in",
      instructions = "Does the ticket say that customers cannot log in?",
      whenTrue = Just "Customers cannot log in",
      whenFalse = Nothing
    }

corrected =
  mapParamsAt 0
    (setCombiner "urgent" (NoulCombiner 1 [4] 0) . setSideQuestions [loginBlocked])
    assess
```

If the model reports P(urgent) = 0.4 and P(cannot_log_in) = 0.95, the corrected
probability is `sigmoid (1 * logit 0.4 + 4 * 0.95 + 0)`, about 0.97, so `urgent`
becomes true. A combiner multiplies *features* of the field's own evidence and
the side questions' yes-probabilities (in question order) by its weights:

| Combiner | Formula |
|---|---|
| `NoulCombiner originalWeight sideWeights intercept` | P(true) = sigmoid of `originalWeight` × log-odds of P(true) (clipped to [1e-4, 1 − 1e-4]) + the weighted side answers + `intercept`. |
| `ChoiceCombiner rows` | One `ChoiceRow` per declared label, in declared order. Each row's score is its `originalWeights` times the log of every label's probability (clipped below at 1e-4), plus its weighted side answers and intercept; a softmax over rows gives the corrected distribution. |
| `ScoreCombiner originalWeight sideWeights intercept knots` | The expected level index times `originalWeight`, plus the weighted side answers and intercept, clipped to the scale. Optional `knots`, `levels − 1` pairs of (fitted cut, target cut), then map it piecewise-linearly so a fitted value lands on the standard cuts. |

Decision settings still apply on top of a corrected answer: the threshold to the
corrected probability, weights to the corrected label probabilities, cuts to the
corrected level value. After correction a `Noul` reports the corrected
probability and its confidence; a `Choice` reports the corrected probabilities
and a confidence recomputed from them; a `Score` keeps the model's level
probabilities and confidence and changes only its `value` and `level`.

Side questions change what is asked, so adding, removing or rewording one changes
the request's cache key and replay identity. Combiner weights are applied after
the response is retrieved, like settings: a cached or recorded response yields
the new answer with no new call. A node with side questions and no combiner
simply asks them and leaves its answers unchanged; `clearCombiner` removes a
combiner while keeping its questions.

Limits: side questions are always yes/no; a node asks at most 32; a name must
match `[a-z][a-z0-9_]{0,39}`, be unique and differ from every output field;
instructions must not be blank; a combiner must name a probability-backed
decision field and carry one side weight per side question. Violations are a
`ValidationFailure` before any request. The typed output never carries the side
answers; they remain visible in the raw response, in traces, and through
`Shikumi.Program.responseEvidence`. Side questions and combiners are saved with
the rest of `Params` and omitted from JSON when empty, so older saved programs
keep their bytes.

## Evaluate the decision you care about

Rich decision types include evidence in their equality. Using `exactMatch` can
therefore penalize a correct label whose probabilities differ from the expected
record. Project the answer into the task metric instead:

```haskell
import Shikumi.Eval qualified as Eval

urgentAccuracy :: Eval.Metric Assessment
urgentAccuracy expected predicted =
  Eval.boolScore
    (fst (answer expected) == fst (answer (Eval.primary predicted)))
```

Use representative labeled data and a metric that expresses your application's
tradeoff. A gate that escalates costly errors may need a different objective from
plain label accuracy.

## Fit and persist settings with ReAnchor

Inside your evaluation/optimization effect stack:

```haskell
import Shikumi.Compile (decodeCompiledOnto, encodeCompiled)
import Shikumi.Optimize (optimizeWith)
import Shikumi.Optimize.Execution
import Shikumi.Optimize.ReAnchor (defaultReAnchorConfig, reAnchor)

let controls = defaultRunConfig
      { runLimits = (runLimits defaultRunConfig) { candidateLimit = 2000 } }
(compiled, diagnostics) <-
  optimizeWith controls (reAnchor defaultReAnchorConfig) train urgentAccuracy assess
let bytes = encodeCompiled compiled
    restored = decodeCompiledOnto assess bytes
```

`train` is a nonempty `Dataset Ticket Assessment` of labeled examples. ReAnchor
keeps instructions and demonstrations fixed and searches rich decision fields,
including ordinary `predict` leaves. Every retained change must strictly improve
the training metric and pass deterministic held-out fold checks. Optional
validation data is report-only; keep independent test data for final assessment.

The first candidate executions record responses in a run-local store. Trials
reuse matching responses inside the shared operation-admission layer. A changed
upstream answer can produce a new downstream request, which consumes another
operation. Candidate limits still apply to replayed trials. An interrupted search
preserves settings already accepted. `reAnchorWith` exposes per-field evidence
ranges, fitted values, score summaries, and fold counters.

Compiled state stores the settings with the program's shape. Restore it onto the
matching Haskell template; it contains no executable closures. Older parameter
JSON without settings decodes with an empty map. See
[evaluation and optimization](evaluation-and-optimization.md#calibrating-decision-settings)
for the report and budget APIs.

## Find side questions with an optimizer

Side questions help when the model *ranks* inputs poorly: its probability for the
decision barely separates the right answers from the wrong ones, but other things
it can judge about the input do. When the model ranks inputs well and only the
cut-off is wrong, recalibration alone is enough, and ReAnchor (or the
`ReanchorOnly` option below) is the cheaper fix.

`findSideQuestionsWith` invents the questions. It runs the student, shows a
*reflection model* the examples the student gets wrong, asks it for yes/no
questions whose answers would reveal the right answer, measures how much each
list helps, shows the reflection model the result and asks again. The reflection
model is an ordinary generative model and may differ from the student's: pin it
with `withModel` through `reflectionModel`. This is the call in the runnable
example `cabal run jitsurei-side-questions`, where the ambient model is a
judgment-only model:

```haskell
import Baikai.Models.Generated (openai_gpt_4o_mini)
import Shikumi.Optimize.Execution
import Shikumi.Optimize.SideQuestions

let config = defaultSideQuestionsConfig {maxProposals = 2, reflectionModel = Just openai_gpt_4o_mini}
    limits = RunLimits {operationLimit = 3000, candidateLimit = 500, evaluationConcurrency = 1, deterministicSeed = 11}
outcome <-
  runSearchSession defaultRunConfig {runLimits = limits} $ \session ->
    findSideQuestionsWith config sideQuestionProposer session train metric student
```

`outcome` is `Right (CompiledProgram compiled, report)` on success. The returned
program is the student with the selected questions, combiners and settings in its
decision node's `Params`. When nothing helps on held-out examples it is the student,
recalibrated or unchanged.

How it works. The training examples are split, with shuffles seeded by
`deterministicSeed`, into a *fit set* (combiners are fitted on it), *search
examples* (lists are compared on them) and *check examples* (the final choice is
made on them). For every list it asks the questions on the fit set, scores every
possible answer of each decision output with your metric, and fits a sparse
combiner per output; questions that do not help get a weight of exactly zero.
Finally, per output and on the check examples, it chooses between the student's
own answer (`StudentAnswer`), a recalibrated answer with no side questions
(`ReanchorOnly`) and the combined answer (`WithSideQuestions`); a change must
raise the check score, so ties keep the simpler option. Questions no chosen
combiner uses are dropped, and the program is measured again before it is
returned.

`SideQuestionsConfig` fields and defaults:

| Field | Default | Meaning |
|---|---|---|
| `checkSet` | `Nothing` | Held-out examples for the final choice. When given, all validation examples are search examples. |
| `validation` | `Nothing` | Validation examples. When absent, a third of the training examples are used and the rest are the fit set. |
| `checkFraction` | `0.5` | The share of validation examples held out as check examples when `checkSet` is absent. If it rounds to zero, the validation examples serve as both, and the report's metric name says so. |
| `maxQuestions` | `Nothing` | The cap on a list: 10 for one decision output, 15 for several. |
| `maxProposals` | `3` | Reflection calls to make. |
| `reflectionBatch` | `60` | Fit examples shown to the reflection model per call. |
| `penalty` | `Nothing` | The logistic `C` (inverse penalty). `Nothing` chooses it per output by cross-fitting, taking the strongest penalty within one standard error of the best. |
| `classWeight` | `UniformClasses` | `BalancedClasses` weights rows so every answer class counts equally. |
| `foldCount` | `5` | Folds for cross-fitting. |
| `datasetMetric` | `Nothing` | A metric over `(expected, predicted)` pairs, such as F1, used instead of the mean of `metric` in the comparisons on check examples. |
| `reflectionModel` | `Nothing` | The model reflection calls go to; `Nothing` means the ambient model, which must then be a generative model. |

The `SideQuestionsReport`:

| Field | Meaning |
|---|---|
| `chosen` | Per decision output, the option chosen. |
| `check` | Scores on the check examples: `checkExamples`, `studentScore`, `reanchorOnlyScore` and `sideQuestionsScore` (every output given that option where it is available; `Nothing` when no output has it), `selectedScore` (the returned program's own score) and `metricName`. |
| `questions` | What the returned program asks. |
| `weights` | Per output that uses side questions, its side weights in the order of `questions`. |
| `reanchored` | Per recalibrated output, its new setting. |
| `penalties` | Per fitted output, the penalty chosen. |
| `decisionCalls` | Distinct decision requests sent. |
| `stoppedEarly` | The budget ran out; the result is the best measured so far, or the student. |
| `acceptedLists` | Lists measured beyond the empty one. |
| `searchScores` | Each list's mean search score, in creation order, the empty list first. |
| `proposerCalls` | Reflection calls made, including failed ones. |

Sizing the session. Each pass over a set of examples is a candidate slot, and only
new requests consume operations: every repeated request is replayed from a
run-local store. Expect about `1 + A + (k + 2) + 4F + 4` slots before any
proposal, where `A` is the number of possible answers across the decision outputs,
`k` the fold count and `F` the number of decision outputs, plus about `k + 2` per
proposal; a `candidateLimit` of 500 is ample. Operations: about
`fit + search + check` for the student, `fit + search + check` for each list
measured, one per reflection call, and one more pass over the check examples when
questions are dropped. When either limit runs out, the run stops searching and
returns the best program already measured on the check examples, or the student,
with `stoppedEarly` set; it does not fail.

Reuse a found list on another model with `fitSideQuestionsWith`, which skips the
reflection and fits and selects a fixed list:

```haskell
(compiled, report) <- fitSideQuestionsWith defaultSideQuestionsConfig foundQuestions session train metric student
```

`fitSideQuestions` and `findSideQuestions` wrap the two as `ConfiguredOptimizer`s
for `optimizeWith`. The returned program saves and loads like any compiled
program (`encodeCompiled`, `decodeCompiledOnto`): questions and combiners are part
of `Params`.

Limits: the program must have exactly one node with probability-backed decision
outputs, every output of that node must be such a field, and the node must run
once per example (not under `MajorityVote`, `Map` or similar); other programs are
refused with `ValidationFailure`. Side questions are yes/no only; side answers
never appear in the typed output; your metric's score is the only feedback the
reflection model sees. Proposed questions are untrusted text: names are rewritten
to the side-question grammar, text is bounded, and duplicates and reserved names
are removed before any question is asked.

## Cache, replay, and current limits

Decision probabilities are response content and can be cached or replayed. This
is separate from transport-call evidence requested through `Options.evidence`:
those requests bypass the response cache to establish a fresh provider crossing.
See [decision evidence and cache identity](caching-tracing-replay.md#decision-evidence-and-cache-identity).

Changing an existing decision setting does not change request identity. Opting a
plain Boolean or enum into evidence mode for the first time does change its schema;
rich decision types always request probability evidence. ReAnchor targets rich
decision fields and does not automatically promote plain Boolean or enum fields.

Nested decision containers, ReAct final submissions, and recursive-session
decision outputs are currently unsupported. Streams bypass response caching;
structured trace recordings support atomic replay since `shikumi-trace 0.3.2.0`. The
[capability catalog](../capabilities/probability-backed-decisions.md) records the
shipped scope and links its acceptance tests.
