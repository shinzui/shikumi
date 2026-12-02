---
id: 71
slug: ask-side-questions-and-combine-their-evidence-in-decision-programs
title: "Ask side questions and combine their evidence in decision programs"
kind: exec-plan
created_at: 2026-12-01T23:53:44Z
intention: "intention_01m8t0egjqe97tbcp63tqm0rdw"
master_plan: "docs/masterplans/13-optimize-decision-programs-with-side-questions.md"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-12-01T23:53:44Z
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T05:25:23Z
      mode: "implement"
      note: "implement side questions and combiners in the decision runtime"
---

# Ask side questions and combine their evidence in decision programs

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A Shikumi program can already return *decisions*: a yes/no judgment, a choice among labels, or a rating on ordered levels, each carrying the probability evidence a model reported for it. Today a decision node asks the model exactly the questions its output record declares, and turns each question's evidence into an answer on its own.

After this change a decision node can also ask extra yes/no questions, called *side questions*, in the same request, and can blend their answers into the answer of one of its real outputs through a small weighted formula called a *combiner*. Both are stored in the node's serialized parameters, so they can be written by hand, by a future optimizer, or loaded from a saved program. The program's output type does not change.

To see it working, take the support-ticket fixture whose `urgent` output a stub model answers with probability 0.4 (so the answer is "not urgent"). Add one side question, "Does the ticket say that customers cannot log in?", which the stub answers with probability 0.95, and a combiner for `urgent` that gives that side question a weight of 4. Run the program again: `urgent` is now true with a probability near 0.97, the request the stub received contains two questions, and removing the combiner (keeping the question) returns the original answer without changing the request.

This plan delivers only the runtime. Fitting combiners and inventing side questions are separate plans (`docs/plans/72-fit-sparse-combiners-from-metric-scores.md`, `docs/plans/73-fit-and-select-side-questions-against-a-metric.md`, `docs/plans/74-propose-and-search-side-question-lists-by-reflection.md`); none of them is needed to implement or verify this one.


## Progress

- [x] Milestone 1: the pure module `Shikumi.Decision.Side` and `deriveFieldCorrected` exist, and the core test suite proves the feature rules, the three combiner formulas, validation, and JSON round trips. (2026-12-01: `cabal test shikumi` passes 311 tests, 11 of them in the new `DecisionSide` group; the side-question cap is exported as `maxSideQuestions`.)
- [x] Milestone 2: a blocking decision node with side questions and combiners in its `Params` asks them in its one request and returns corrected answers on the judgment-only route (through the loopback fixture and Baikai's judgment compiler) and on the generative route; request identity changes with the questions and not with the weights. (2026-12-01: `cabal test shikumi-testing` passes 43 tests including the six `SideQuestion` cases on the judgment-only, JSON and marker routes; `cabal test shikumi-cache` passes 37 including "Side questions enter cache identity while combiner weights do not" on all three routes; the loopback case in `cabal test shikumi-tools -p SystemOne` passes, so Baikai 0.11 accepts the extended schema.)
- [x] Milestone 3: streamed predictions, compiled-program save and load, and trace replay behave the same; ReAnchor reads evidence through the shared reader; the user guide and the new ADR are written and `just check-adr` passes. (2026-12-01: streamed parity in `SideQuestionSpec`, the compiled round-trip and byte-stability cases in `shikumi-compile`, four replay cases in `DecisionReplaySpec`; ReAnchor reads through `responseEvidence` and `cabal test shikumi-optimize` passes 144 unchanged; ADR-19 written, ADR-15 points to it, `just check-adr` and `just check-haddock shikumi` pass. `cabal test all` passes every suite except transient loopback timeouts in `shikumi-tools` under machine load, FRIC-4; that suite passes all 181 with `-j1`.)


## Surprises & Discoveries

- 2026-12-01: TypeSafe's request body carries `questions` as a JSON object keyed by question name, so the order of questions is not observable on the wire. The loopback case therefore asserts the exact body (every original and side question with its criteria) and the order is asserted where it exists, in the stamped answer schema (`requestJudgmentNames` returns `urgent, severity, category, cannot_log_in`).
- 2026-12-01: The test stubs in `shikumi-testing` answer from the request `Context` only, which after routing holds just the decision state, not the question names. The side responder needs the names, so `runStubRequestLLM` (a stub that also receives `Options`) and `requestJudgmentNames` (names from the stamped or routed schema) were added beside `systemOneSideResponder`.


## Decision Log

- Decision: Keep `renderEvidenceRequest`'s name and add a side-question argument; keep `evidenceObject` and add `evidenceObjectWith`; keep `parseResponseWithSettings` as a wrapper over `parseResponseWithParams`.
  Rationale: The existing exported functions stay usable where they are already called; only `renderEvidenceRequest` changes arity, as the plan prescribes, and its one test call site passes `[]`.
  Date: 2026-12-01

- Decision: A combiner that cannot be applied at decode time (for example evidence of the wrong kind) is a `SchemaMismatch` prefixed with `combiner`; a combiner that does not fit the node (wrong field, wrong side count) is a `ValidationFailure`, checked both before the request and again at decode.
  Rationale: Decoding can be reached without `preparePredict` (trace replay, a caller using `parseResponseWithParams`), so the parameters are revalidated there with the same error kind the request path raises.
  Date: 2026-12-01

- Decision: Side questions and combiners are fields of `Params`, applied inside the existing prepare and decode functions, not a wrapper program.
  Rationale: The output record's type is fixed at compile time, so side questions cannot be extra output fields. `Params` is the serialized overlay that already carries decision settings applied at the same point.
  Date: 2026-12-01

- Decision: Side questions are always yes/no, are limited to 32 per node, and their names must match `[a-z][a-z0-9_]{0,39}`, be unique, and differ from every output field name.
  Rationale: Names become JSON property names in a provider request and may come from a model. A fixed grammar and a bound keep an untrusted list from producing an invalid or unbounded request. TypeSafe documents no per-request question limit, so 32 is Shikumi's own ceiling.
  Date: 2026-12-01

- Decision: A corrected Choice reports the corrected probabilities and a confidence recomputed from them; a corrected Score keeps the model's level probabilities and confidence and changes only its value and level.
  Rationale: A Choice combiner outputs a full distribution, so the old confidence no longer describes what selected the answer. A Score combiner outputs one number, not a distribution, so there is nothing to replace the level probabilities with. This matches the reference implementation.
  Date: 2026-12-01

- Decision: The typed output never carries the side answers.
  Rationale: There is no field for them in `o`. They remain visible in the raw response, in traces and to optimizers through `responseEvidence`.
  Date: 2026-12-01


## Outcomes & Retrospective

Completed 2026-12-01. A decision node now carries `sideQuestions` and `combiners` in its `Params`; it asks the side questions in its one request on both routes, combines their evidence locally for blocking and streamed predictions, and returns the unchanged output type. Every interface listed in Interfaces and Dependencies exists with the stated name, plus `maxSideQuestions`, `evidenceObjectWith`, `withSideQuestions`, and, in `shikumi-testing`, `runStubRequestLLM`, `systemOneSideResponder` and `requestJudgmentNames`.

The representative route check passed on the first attempt: Baikai 0.11's TypeSafe provider accepts the extended answer schema, and the HTTP body carries every side question with its criteria. Request identity behaves as planned (side questions change the cache key, combiner weights do not), and replay with a changed combiner makes no call.

What remains for the initiative: EP-72 can fit `Combiner` values through `originalFeatures`; EP-73 can read side evidence with `responseEvidence` and fix answers with `evidenceResponse`.

Friction: FRIC-4 (loopback tests time out under parallel load) stays `logged`; it is environmental and will be triaged at the initiative's end if it recurs under EP-73 or EP-74, whose acceptance also runs `cabal test all`.


## Context and Orientation

This repository is a Haskell framework for typed language-model programs. It is a multi-package Cabal project; the packages that matter here are `shikumi` (the core), `shikumi-testing` (offline stub interpreters and fixtures), `shikumi-cache`, `shikumi-compile` (saving and loading programs), `shikumi-trace` (tracing and replay), `shikumi-tools` (which hosts the loopback integration test for the judgment route) and `shikumi-optimize`. Build inside the development shell: the system compiler is the wrong version.

A *program* is a value of type `Program i o` defined in `shikumi/src/Shikumi/Program.hs`. Its leaves are `Predict` nodes: one model call that renders an input `i` and decodes an output record `o`. Every node has a `Params` value, defined in the same file, which is the serialized overlay optimizers edit: an optional instruction override, few-shot demonstrations, and `decisionSettings`. `Params` has hand-written JSON instances that omit `decisionSettings` when it is empty so that older saved programs keep their exact bytes.

A *decision* is an output field whose type is `Noul` (yes/no), `Choice a` (one of the labels of `a`) or `Score levels` (one of 2 to 10 ordered levels), all defined in `shikumi/src/Shikumi/Decision.hs`. That module also defines the *evidence* records, which are what a model actually returns: `NoulEvidence { pTrue }`, `ChoiceEvidence { probabilities, confidence }` keyed by label, `ScoreEvidence { levelProbabilities, confidence }`, and the wrapper `FieldEvidence = FieldNoul | FieldChoice | FieldScore`. A `Judgment { judgmentField, judgmentInstruction, judgmentKind }` describes one question: `JudgeBoolean trueCriterion falseCriterion`, `JudgeChoice [(label, criterion)]` or `JudgeOrdered [levelDescription]`. `judgmentsInSchema` reads the judgments back out of an output record's JSON schema, and `questionJSON` renders one judgment for a prompt.

The answer is always derived locally from evidence. `shikumi/src/Shikumi/Decision/Setting.hs` defines the per-field `DecisionSetting` (`NoulSetting { threshold }`, `ScoreSetting { cuts }`, `ChoiceSetting { weights }`) and `deriveField :: Judgment -> Maybe DecisionSetting -> FieldEvidence -> Either ShikumiError Value`. `deriveField` returns the evidence object with a private key `x-shikumi-derived` holding the derived answer; the decoders for `Noul`, `Choice` and `Score` in `Shikumi.Decision` read that key. For a Noul the derived pair is (value, confidence); for a Choice it is the label; for a Score it is (value, level).

There are two ways evidence arrives. A *judgment-only* model (TypeSafe's Jev, called "System One") answers only declared questions and returns a structured block of probabilities; `evidenceOf` in `shikumi/src/Shikumi/Decision/Runtime.hs` reads that block, where a yes/no field has keys `true` and `false`, a choice has its labels, and a score has decimal level indices. A *generative* model is instead asked for a JSON object of probabilities; `decodeDecisionEvidence` in the same file reads one field of it. `evidenceObject` there assembles the object the typed decoder consumes.

Requests are built in `preparePredict` in `Shikumi.Program`. When the output record has probability-backed fields (`evidenceFields`, defined in `shikumi/src/Shikumi/Adapter.hs`, returns them), it calls `renderEvidenceRequest` in `Shikumi.Adapter`, which builds the generative prompt and stamps three private metadata values on the request options: the *evidence schema* under the ordinary response-schema key (each decision field replaced by a closed object of probabilities, built by `evidenceSchema`), the list of evidence fields under `metaDecisionEvidenceKey`, and the *original answer schema* under `metaDecisionSchemaKey`. `preparePredict` also stamps a JSON *state* (instructions, inputs, demonstrations) under `metaDecisionStateKey` using `renderDecisionState`. The router in `shikumi/src/Shikumi/Routing.hs` (`translateForWire`) then decides by model: for a judgment-only model it takes the original answer schema and the state, checks with `judgmentsInSchema` that every field is a judgment, and sends one structured message that Baikai (the provider library this project depends on) compiles into provider questions; for a generative model it sends the prompt with the evidence schema. All private stamps are stripped before transport.

Responses are decoded by `parseResponseWithSettings` in `Shikumi.Program`, which tries `evidenceOf` first and the generative JSON or marker text second, and passes the result through `evidenceObject` and the typed decoder. Streamed predictions in `shikumi/src/Shikumi/Stream.hs` call the same `preparePredict` and `parseResponseWithSettings` (around line 264).

Relevant decisions already recorded: [ADR-15](../adr/0015-derive-decision-answers-from-probability-evidence.md) states that answers are derived locally, that settings are serialized `Params` applied after the response is retrieved and never enter request identity, that the judgment schema uses ordinary boolean, string-constant and integer-constant shapes with yes/no criteria in the constant branches' descriptions, and that the private marker `x-shikumi-decision` is stripped before transport. [ADR-8](../adr/0008-restore-typed-structures-through-trusted-recipe-registries.md) requires compiled parameter serialization to stay backward compatible. [ADR-9](../adr/0009-centralize-offline-harness-and-diverse-fixtures.md) puts reusable fixtures in `shikumi-testing`, while pure tests stay in the core test suite. No existing ADR covers side questions; this plan creates one.

The design follows the DSPy optimizer package `mori://cmpnd-ai/dspy-side-questions` (not in the local Mori registry; artifact-level URIs pending; project-relative paths `src/dspy_side_questions/combiner.py` and `program.py`). Everything needed from it is restated below.


## Plan of Work

### Milestone 1: the pure combiner module

Create `shikumi/src/Shikumi/Decision/Side.hs`, a leaf module that imports only `Shikumi.Decision` and base libraries, and add it to `exposed-modules` in `shikumi/shikumi.cabal`. It defines the following.

A side question is a record `SideQuestion { name :: Text, instructions :: Text, whenTrue :: Maybe Text, whenFalse :: Maybe Text }`. Its JSON form is an object with keys `name`, `instructions`, and optional `true` and `false`. `sideJudgment` turns it into a `Judgment` with kind `JudgeBoolean` whose criteria are the two optional texts. `validateSideQuestions outputFieldNames questions` fails with a message naming the offending question when a name does not match `[a-z][a-z0-9_]{0,39}`, repeats, equals an output field name, when instructions are blank, or when there are more than 32 questions.

A combiner is a sum type with one constructor per decision kind:

```haskell
data Combiner
  = NoulCombiner {originalWeight :: !Double, sideWeights :: ![Double], intercept :: !Double}
  | ChoiceCombiner {rows :: ![ChoiceRow]}
  | ScoreCombiner {originalWeight :: !Double, sideWeights :: ![Double], intercept :: !Double, knots :: ![(Double, Double)]}

data ChoiceRow = ChoiceRow {label :: !Text, originalWeights :: ![Double], sideWeights :: ![Double], intercept :: !Double}
```

Its JSON form is an object tagged with `"kind"` equal to `"noul"`, `"choice"` or `"score"`. Use `DuplicateRecordFields` as the neighbouring modules do.

The *features* of a field are the numbers the combiner multiplies by its weights. `featureEpsilon` is `1e-4`. `originalFeatures judgment evidence` returns: for a Noul, one number, the log-odds `log (p / (1 - p))` of `pTrue` clipped into `[featureEpsilon, 1 - featureEpsilon]`; for a Choice, one number per declared label in declared order, the natural log of that label's probability clipped into `[featureEpsilon, 1]`; for a Score, one number, the expected level index `sum (i * p_i) / max (sum p_i) featureEpsilon`. It fails when the evidence kind does not match the judgment or a declared label is missing. The side features are the side questions' yes-probabilities, unchanged, in question order.

`applyCombiner judgment combiner evidence sideProbabilities` returns a `Corrected` value:

```haskell
data Corrected = CorrectedNoul !Double | CorrectedChoice ![(Text, Double)] | CorrectedScore !Double
```

For a Noul it computes `z = originalWeight * feature + sum (sideWeights * side) + intercept` and returns `1 / (1 + exp (-z))`. For a Choice it computes one such `z` per row (the row's `originalWeights` are multiplied by all the label features), subtracts the largest `z` from each for numerical safety, exponentiates and normalizes so the results sum to one, and returns them paired with labels in declared order. For a Score it computes `z`, clips it into `[0, levels - 1]`, and then applies the knots: with no knots the result is `z`; otherwise the knots are pairs `(fittedCut, targetCut)` in increasing order, `z` between two fitted cuts is mapped by straight-line interpolation to the corresponding point between their target cuts, `z` below the first fitted cut maps to `firstTarget + (z - firstFitted)`, `z` above the last maps to `lastTarget + (z - lastFitted)`, and the result is clipped into `[0, levels - 1]` again. Knots exist so that a regression, which pulls its outputs toward the middle level, can still land on the standard cut points.

`identityCombiner judgment sideCount` is the combiner that reproduces the model's own answer: weight one on the original feature (for a Choice, one on each label's own feature and zero elsewhere), zero side weights, zero intercepts, no knots. `combinerSideWeights` returns one number per side question: the signed weight for Noul and Score, the largest absolute weight across rows for a Choice. `keepSideQuestions indices combiner` keeps only the side weights at those positions. `validateCombiner judgment sideCount combiner` checks that the constructor matches the judgment kind, every side weight list has `sideCount` entries, a Choice has exactly the declared labels in declared order with one original weight per label, every number is finite, and knots are either empty or exactly `levels - 1` pairs that strictly increase in both coordinates.

In `shikumi/src/Shikumi/Decision/Setting.hs` add `deriveFieldCorrected :: Judgment -> Maybe DecisionSetting -> Corrected -> FieldEvidence -> Either ShikumiError Value`. It validates the setting exactly as `deriveField` does and returns the same annotated shape, with these rules. For a Noul it derives from `NoulEvidence correctedProbability`, so the result's probability, value and confidence all follow the corrected number. For a Choice it derives from a `ChoiceEvidence` holding the corrected probabilities and a confidence recomputed as `clip ((max p - 1/n) / (1 - 1/n)) 0 1` for `n` labels (one when `n` is 1), then applies the weights as today. For a Score it keeps the model's evidence object unchanged and annotates it with the pair (corrected value, level), where the level is the number of cuts less than or equal to the corrected value, the same rule `deriveScore` uses. If `Setting` cannot import `Side` without a cycle, put `Corrected` in `Shikumi.Decision` and re-export it from `Side`.

Add `shikumi/test/DecisionSideSpec.hs`, register it in `shikumi/test/Main.hs` and in the test suite's `other-modules`, next to the existing `DecisionDeriveSpec`. It proves by worked example: the identity combiner returns the model's probability for a Noul (within `1e-9` for probabilities inside the clip range), the model's distribution renormalized for a Choice, and the expected level for a Score; a Noul with probability 0.4, one side answer 0.95 and side weight 4 gives `1 / (1 + exp (-(log (0.4/0.6) + 3.8)))`, about 0.9675; a two-knot Score mapping lands exactly on the target cuts; each validation rule rejects one bad value with a message naming the field or question; and every type round-trips through JSON.

### Milestone 2: asking and combining on both routes

Add `sideQuestions :: ![SideQuestion]` and `combiners :: !(Map Text Combiner)` to `Params` in `shikumi/src/Shikumi/Program.hs`, with `setSideQuestions`, `setCombiner` and `clearCombiner`. Extend the hand-written JSON instances the same way `decisionSettings` is handled: each key is written only when non-empty and defaults to empty when absent. Update `emptyParams` and every construction site (search the repository for `Params Nothing`).

In `preparePredict`, after the existing settings validation, validate the side questions against the output field names and each combiner against its field's judgment and the number of side questions. A combiner must name a field returned by `evidenceFields`; side questions require at least one such field. Failures are `ValidationFailure` and happen before any request is sent.

Extend the request. In `shikumi/src/Shikumi/Adapter.hs` add a function that appends side questions to an answer schema: one property per question, of the plain boolean shape when it has no criteria and of the `anyOf` of two `const` branches with descriptions when it has (the same shapes the `ToSchema` instance for `NoulWith` emits, without the private marker), with the question's instructions as the property `description`, and with the names appended to the schema's `required` array in question order so that declared order is preserved. Change `renderEvidenceRequest` to take the side questions and to: build the evidence schema from the extended schema over the original evidence fields followed by the side judgments; list the side questions in both prompt guides after the output fields, each with its `questionJSON`; append them to the `metaDecisionEvidenceKey` list; and stamp the *extended* answer schema under `metaDecisionSchemaKey`. `translateForWire` needs no change, because it reads whatever schema is stamped. The state stamped by `renderDecisionState` is unchanged: demonstrations do not carry side answers.

Decode. Add `parseResponseWithParams :: Params -> Signature i o -> Response -> Either ShikumiError o` and make `parseResponseWithSettings` a wrapper for it with no side questions. It reads evidence for the original fields and the side judgments together, takes the side yes-probabilities in question order, and for each original field calls `deriveFieldCorrected` when the field has a combiner and `deriveField` otherwise. Only original fields go into the object handed to the typed decoder; on the generative route the side keys are removed from the raw object before it is merged. Refactor `evidenceObject` in `shikumi/src/Shikumi/Decision/Runtime.hs` to take the per-field deriving function rather than duplicating it. `runPredict` calls the new function with the node's `Params`.

Export two helpers other packages need. From `Shikumi.Program`, `responseEvidence :: [Judgment] -> Response -> Either ShikumiError (Map Text FieldEvidence)`, which reads the named judgments' evidence from either route; it is the logic the decoder itself now uses, and it generalizes the private `readEvidence` at the bottom of `shikumi-optimize/src/Shikumi/Optimize/ReAnchor.hs`. From `Shikumi.Decision.Runtime`, `evidenceResponse :: [(Text, FieldEvidence)] -> Response`, which builds a local response whose structured block carries exactly that evidence (the inverse of `evidenceOf`; move the body of `systemOneResponse` from `shikumi-testing/src/Shikumi/Testing/SystemOne.hs` into core and make the test helper call it).

In `shikumi-testing`, add a responder for side questions: a variant of `systemOneResponder` that receives the list of question names found in the request along with the state, so a test can answer side questions by name. Add `shikumi-testing/test/SideQuestionSpec.hs` using the `Ticket` and `Assessment` fixtures in `shikumi-testing/src/Shikumi/Testing/DecisionFixtures.hs`. It proves, on the judgment-only stub and on a generative stub replying with JSON evidence and with marker sections: the scenario in Purpose; a Choice and a Score combiner each change the answer as their formulas say while the Score keeps its raw level probabilities; a threshold setting still applies on top of a corrected probability; side questions with no combiner leave every answer equal to the run without them; and each validation failure is raised before the stub is called.

Extend the decision tests in `shikumi-cache/test/Main.hs` (next to "Decision settings reuse evidence with identical cache keys") to show that changing a combiner's weights produces a cache hit and that adding, removing or rewording a side question produces a different cache key.

Finally, the representative route check. In `shikumi-tools/test/SystemOneIntegrationSpec.hs`, which drives the real router and Baikai's TypeSafe provider against a local HTTP fixture, add a case with two side questions, one with criteria. It asserts that the captured request body contains the original questions followed by the two side questions in order, that the criteria appear on the side question that declared them, and that the typed result reflects the combiner. If Baikai refuses the extended schema, stop and record the refusal in Surprises & Discoveries before continuing: every later plan depends on this route.

### Milestone 3: streaming, persistence, replay, and records

Switch `shikumi/src/Shikumi/Stream.hs` to `parseResponseWithParams` and add a case to `shikumi/test/StreamSpec.hs` (or the streamed-judgment test it already has) showing a streamed decision with a combiner equals the blocking result. Add a case to the serialization tests in `shikumi-compile/test/Main.hs` showing a program with side questions and combiners saves and loads to an equal program, and that a document saved before this change still loads and re-encodes to the same bytes. Add a case to `shikumi-trace/test/DecisionReplaySpec.hs` showing a recorded run replays with a changed combiner and yields the new answer with no new call.

Replace ReAnchor's private `readEvidence` with `responseEvidence`; `shikumi-optimize/test/ReAnchorSpec.hs` must pass unchanged.

Add a section "Ask side questions" to `docs/user/decisions-and-calibration.md` after "Manage settings per node": what a side question and a combiner are, the three formulas in words, how to set them by hand, what the result fields mean after correction, and the limits (yes/no only, 32 per node, never in the typed output).

Create the ADR. Allocate its handle with `okf id next docs/adr --profile docs/adr/profile.dhall ADR` (ADR-19 was the next free handle on 2026-12-01), write `docs/adr/00NN-ask-side-questions-in-the-decision-request-and-combine-locally.md` with the same frontmatter fields as `docs/adr/0015-derive-decision-answers-from-probability-evidence.md`, and record: side questions are node parameters that enter request identity; combiners are node parameters that do not; both apply on both evidence routes and to streams; the name grammar and the bound; what corrected results report; and that the typed output never carries side answers. Add one paragraph to ADR-15 pointing to it and advance ADR-15's `timestamp`. Record each change with `okf log add` as the ADR guide in `agents/skills/exec-plan/ADR.md` describes, then run `just check-adr`.


## Concrete Steps

Work from the repository root inside the development shell.

```bash
nix develop .#ghc9124
cabal build shikumi
cabal test shikumi --test-options='-p DecisionSide'
```

After milestone 1 the last command prints the new group with every case passing:

```text
  DecisionSide
    identity combiner reproduces the model answer:   OK
    noul combiner worked example:                    OK
    ...
All N tests passed
```

After milestone 2:

```bash
cabal test shikumi-testing --test-options='-p SideQuestion'
cabal test shikumi-cache
cabal test shikumi-tools --test-options='-p SystemOne'
```

After milestone 3:

```bash
cabal test all
just check-adr
just check-haddock shikumi
```

`cabal test all` skips the Redis backend test when no Redis socket is reachable; that is expected.


## Validation and Acceptance

The change is accepted when all of the following hold.

Running the Purpose scenario in `SideQuestionSpec` yields `urgent` true with probability within `1e-6` of `1 / (1 + exp (-(log (0.4/0.6) + 3.8)))`, and the stub recorded exactly one request containing two questions. Removing the combiner and keeping the question yields `urgent` false with probability 0.4 from a request identical to the previous one.

The loopback case in `SystemOneIntegrationSpec` shows the side questions in the HTTP body Baikai produced, in order, with criteria, and the typed result corrected.

The cache tests show equal keys across combiner changes and different keys across side question changes.

A program saved before this change loads, and saving it again produces the same bytes. A program with side questions and combiners round-trips.

Streamed and blocking results agree, and replay with a changed combiner makes no call.

`cabal test all`, `just check-adr` and `just check-haddock shikumi` pass. The existing `ReAnchorSpec`, `DecisionParamsSpec`, `DecisionEvidenceSpec` and `DecisionReplaySpec` pass without modification to their expectations.


## Idempotence and Recovery

Every step is an additive source edit and can be repeated. The `Params` change is the only one with a compatibility risk: if any existing serialization test changes its expected bytes, the JSON instance is writing an empty field and must be fixed rather than the expectation updated. Allocate the ADR handle only once; if the file already exists, edit it. If the loopback check fails because Baikai refuses the extended schema, do not work around it by hiding side questions from the answer schema; record the refusal and resolve the schema shape first.


## Interfaces and Dependencies

No new package dependency. The interfaces other plans rely on, which must exist with these names when this plan is complete:

```haskell
-- shikumi/src/Shikumi/Decision/Side.hs
data SideQuestion = SideQuestion {name :: !Text, instructions :: !Text, whenTrue :: !(Maybe Text), whenFalse :: !(Maybe Text)}
sideJudgment :: SideQuestion -> Judgment
validateSideQuestions :: [Text] -> [SideQuestion] -> Either Text ()
data Combiner = NoulCombiner {..} | ChoiceCombiner {..} | ScoreCombiner {..}
data ChoiceRow = ChoiceRow {..}
data Corrected = CorrectedNoul !Double | CorrectedChoice ![(Text, Double)] | CorrectedScore !Double
featureEpsilon :: Double
originalFeatures :: Judgment -> FieldEvidence -> Either Text [Double]
identityCombiner :: Judgment -> Int -> Combiner
combinerSideWeights :: Combiner -> [Double]
keepSideQuestions :: [Int] -> Combiner -> Combiner
validateCombiner :: Judgment -> Int -> Combiner -> Either Text ()
applyCombiner :: Judgment -> Combiner -> FieldEvidence -> [Double] -> Either Text Corrected

-- shikumi/src/Shikumi/Decision/Setting.hs
deriveFieldCorrected :: Judgment -> Maybe DecisionSetting -> Corrected -> FieldEvidence -> Either ShikumiError Value

-- shikumi/src/Shikumi/Decision/Runtime.hs
evidenceResponse :: [(Text, FieldEvidence)] -> Response

-- shikumi/src/Shikumi/Program.hs
setSideQuestions :: [SideQuestion] -> Params -> Params
setCombiner :: Text -> Combiner -> Params -> Params
clearCombiner :: Text -> Params -> Params
responseEvidence :: [Judgment] -> Response -> Either ShikumiError (Map Text FieldEvidence)
parseResponseWithParams :: (FromModel o, ToSchema o, Validatable o, ToPrompt i, ToPrompt o) => Params -> Signature i o -> Response -> Either ShikumiError o
```

`docs/plans/72-fit-sparse-combiners-from-metric-scores.md` may begin once milestone 1 is accepted. This plan is a child of `docs/masterplans/13-optimize-decision-programs-with-side-questions.md` and has no prerequisite of its own.
