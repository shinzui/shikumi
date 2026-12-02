---
id: 13
slug: optimize-decision-programs-with-side-questions
title: "Optimize decision programs with side questions"
kind: master-plan
created_at: 2026-12-01T23:53:44Z
intention: "intention_01m8t0egjqe97tbcp63tqm0rdw"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-12-01T23:53:44Z
  revisions:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-02T01:54:24Z
      mode: "update"
      note: "add a capability record for scoped model pinning (withModel)"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T05:25:23Z
      mode: "implement"
      note: "track child plan implementation status"
---

# Optimize decision programs with side questions

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

Shikumi already lets a user declare outputs that are *decisions*: a yes/no judgment (`Noul`), a choice among declared labels (`Choice`), or a rating on ordered levels (`Score`). A decision result carries the probability evidence behind the answer, and the answer is derived locally from that evidence. The evidence comes either from a *System One* model (a judgment-only model such as TypeSafe's Jev, which reads its input once and returns a probability for every question asked, and cannot reason step by step) or from an ordinary generative model asked to report probabilities as JSON. The existing optimizer for such programs, ReAnchor, tunes only the local numbers that turn evidence into an answer (a threshold, cut points, label weights).

ReAnchor cannot help when the model ranks inputs poorly, because moving a threshold only helps when the ranking is already right. This initiative adds a second optimizer for that case, modelled on the DSPy optimizer `SideQuestions`. The idea is that a System One model reads the task and the input once and answers any number of questions against that one reading, so asking ten extra yes/no questions costs about twice one question, not eleven times. The optimizer therefore:

1. runs the program on training examples and scores each output with the user's metric;
2. shows a reflection model (an ordinary generative model) the mistakes and asks it to write extra yes/no questions, called *side questions*, whose answers might reveal the right answer;
3. asks the decision model those side questions on the training examples, in the same request as the program's own questions;
4. fits, for each decision output, a small sparse regression called a *combiner* that turns the original answer's evidence plus the side answers into a corrected answer, giving useless questions a weight of exactly zero;
5. repeats the proposal a few times, keeping the best list;
6. on examples the search never saw, decides per output whether to keep the student's answer, a recalibrated answer with no side questions, or the side-question combiner, and returns a program that asks only the questions that earned a nonzero weight.

When the initiative is complete a Shikumi user can write the following (names are fixed in Integration Points) and get back a `CompiledProgram i o` whose output type is unchanged but whose decision node asks the winning side questions in its one request and combines their evidence locally:

```haskell
(compiled, report) <-
  sideQuestionsWith defaultSideQuestionsConfig sideQuestionProposer session trainSet metric student
```

The student and the reflection model are usually different models (a judgment-only model and a generative one), so the initiative also lets one scope of a run be routed to a second model. The user can also supply a fixed list of side questions (for example a list found on another model) and only fit and select, save the compiled program as JSON and load it later, and read a report that states which option each output chose, the held-out scores of every option, the surviving questions and their weights.

In scope: side questions and combiners as serialized node parameters in the core `shikumi` package, applied on both the System One and the generative evidence path, for blocking and streamed predictions; the pure regression and fitting code; the fit-and-select engine inside the shared optimizer session; the reflection proposer and the search loop; user documentation, capability records for the optimizer and for scoped model pinning, a runnable offline example, and the ADR that records the durable boundaries.

Explicitly excluded: side questions of kind Choice or Score (side questions are always yes/no); programs with more than one node that has decision outputs, or whose decision node runs more than once per example; exposing side answers in the typed output `o`; evolving the program's own question wording or its demonstrations (other optimizers do that); passing metric feedback text to the reflection model (the metric type carries only a score); a dependency on scikit-learn, BLAS or any numeric library; bit-for-bit parity with the reference's fitted weights; running live provider calls in CI; a `shikumi-cli` command (the CLI exposes no optimizer today).

The reference implementation is `mori://cmpnd-ai/dspy-side-questions` (not registered in the local Mori registry; artifact-level URIs pending), MIT licensed, published at `https://github.com/cmpnd-ai/dspy-side-questions`, read at commit `daa0c11` from the local checkout `~/Keikaku/hub/agents/dspy-side-questions`. The project-relative paths that matter are `src/dspy_side_questions/combiner.py` (features, prediction, regression), `fitting.py` (targets, cross-fitting, penalty choice, score cuts, recalibration), `optimizer.py` (splits, search, per-output selection, report), `reflection.py` (the proposer prompt and the example records it reads), `questions.py` (sanitizing proposed questions) and `program.py` (the runtime module). Child plans restate every rule they need; the checkout is a convenience, not a prerequisite.


## Decomposition Strategy

The work splits into four child plans by capability. Each produces a behaviour that is demonstrable offline with the `shikumi-testing` stub interpreters.

- **EP-71, runtime.** A decision node can carry side questions and combiners in its `Params`. It asks the side questions in its one request, combines their evidence locally and returns the unchanged output type. Demonstrable alone with hand-written parameters.
- **EP-72, fitting.** Pure numeric code: sparse regressions, the conversion from metric scores to regression targets, cross-fitting, penalty choice, score cut search and recalibration. No model calls. Demonstrable alone on synthetic data.
- **EP-73, fit and select.** Given a *fixed* list of side questions, an optimizer probes the decision model, scores every possible answer with the metric, fits combiners through EP-72, compares the three options per output on held-out examples, and returns the compiled program with a report. This is useful on its own: it is how a list found on one model is reused on another.
- **EP-74, propose and search.** The reflection proposer program, the example records it reads, the search loop that evolves a list across a few proposals, the small routing addition that lets the reflection calls go to a different model from the student's, and the user-facing documentation, example and capability records: one for the optimizer and one for scoped model pinning (`withModel`), which is usable on its own.

The guiding principles were: one owner per shared interface; a pure layer that can be tested without a model; and an optimizer that is already useful before any reflection model is involved.

Alternatives considered:

- **One plan.** Rejected: the parameter and wire change in core, the numeric solvers and the optimizer have different risks and different tests, and a single plan would be hard to resume.
- **Merging EP-73 and EP-74.** Rejected: the engine has a self-contained acceptance (a planted helpful question earns weight, a noise question is dropped, an output that cannot be improved keeps the student's answer), and the proposal loop is a thin layer above it. Keeping them apart also keeps the reflection prompt, the part most likely to be revised, away from the accounting-sensitive engine.
- **Putting the regression inside core.** Rejected: core needs only to *apply* a combiner (a dot product and a squashing function). Fitting belongs with the optimizers, which is where every other search procedure lives.
- **Reusing the existing `Shikumi.Optimize.GEPA` loop.** Rejected: it mutates per-node instruction text from node feedback. Here the candidate is one list of questions, scoring is replayed evidence plus a refit, and the selection has an extra per-output gate. Only `Shikumi.Optimize.Pareto` and the session are shared.
- **A fifth plan for the routing addition.** Rejected: `withModel` is one function and one pass-through branch in the router, needed only by the reflection call. It is EP-74's first milestone and has no dependency, so it can still be implemented early.
- **Reusing `reAnchorWith` for the "recalibrate only" option.** Rejected for the first version: it would spend many candidate slots inside the same session and couple two reports. EP-72 derives recalibrated settings from the no-side-question fit, as the reference does. A user can still run ReAnchor before or after.

Relevant local ADRs:

- [ADR-15](../adr/0015-derive-decision-answers-from-probability-evidence.md): decision answers are always derived locally from evidence; decision settings are serialized `Params` and never enter request identity; the judgment schema uses ordinary boolean, string-constant and integer-constant shapes; private stamps are stripped before transport. Side questions *do* enter request identity (they change what is asked) while combiner weights do not. EP-71 amends ADR-15 with that distinction.
- [ADR-5](../adr/0005-own-optimizer-admission-and-diagnostic-reports-in-search-sessions.md): new optimizers run inside the shared `SearchSession`; ReAnchor places run-local response replay above admission so replayed requests consume candidate slots but no operations; a strategy that has its own acceptance gate pins its winner with `setSelectedCandidate`. EP-73 and EP-74 follow the same pattern and amend ADR-5.
- [ADR-8](../adr/0008-restore-typed-structures-through-trusted-recipe-registries.md): compiled parameter serialization is independent of reports and must stay backward compatible. The new `Params` fields are omitted when empty, so existing documents keep their bytes.
- [ADR-9](../adr/0009-centralize-offline-harness-and-diverse-fixtures.md): reusable offline interpreters and fixtures belong in `shikumi-testing`.
- [ADR-12](../adr/0012-apply-request-defaults-before-cache-and-observation.md) and [ADR-14](../adr/0014-separate-schema-enforcement-from-tool-calling-capability.md): unchanged; cited because the judgment-only route they describe is the route side questions travel.

No ADR covers side questions yet. EP-71 creates one (the next free handle on 2026-12-01 was ADR-19; allocate with `okf id next`), and EP-72, EP-73 and EP-74 extend it. EP-74 creates a second, short ADR for pinning a model within a run. No cross-repository ADR applies: `mori registry concepts --search 'side questions'` returned nothing on 2026-12-01, and Baikai and `typesafe-hs` need no change.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 71 | Ask side questions and combine their evidence in decision programs | [71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md](../plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md) | None | None | Complete |
| 72 | Fit sparse combiners from metric scores | [72-fit-sparse-combiners-from-metric-scores.md](../plans/72-fit-sparse-combiners-from-metric-scores.md) | EP-71 M1 (the `Shikumi.Decision.Side` types and `applyCombiner`) | None | Complete |
| 73 | Fit and select side questions against a metric | [73-fit-and-select-side-questions-against-a-metric.md](../plans/73-fit-and-select-side-questions-against-a-metric.md) | EP-71, EP-72 | None | Complete |
| 74 | Propose and search side question lists by reflection | [74-propose-and-search-side-question-lists-by-reflection.md](../plans/74-propose-and-search-side-question-lists-by-reflection.md) | EP-71 M1 (the `SideQuestion` type, for its milestone 1); EP-73 (for milestones 2 and 3) | None | Complete |

Status values: Not Started, In Progress, Complete, Cancelled.


## Dependency Graph

EP-71 has no prerequisite. Its first milestone defines the pure types and functions in a new core module `Shikumi.Decision.Side`: the side question, the combiner, the feature rules and `applyCombiner`. Its later milestones wire those into request preparation, decoding, serialization and streaming.

EP-72 needs only EP-71's first milestone, because it produces `Combiner` values and must compute features exactly the way core applies them; it calls core's feature function rather than restating it. It can therefore run in parallel with the rest of EP-71.

EP-73 needs all of EP-71 (it runs programs whose parameters hold side questions, and reads their evidence) and all of EP-72 (it fits through it). This is a genuine whole-child dependency on both.

EP-74's first milestone (pinning a model for a scope, the proposer program and the cleaning of proposed questions) needs only the `SideQuestion` type from EP-71's first milestone and can run in parallel with EP-72 and EP-73; the routing function within it needs nothing at all. Its second and third milestones drive EP-73's engine and need EP-73 complete.

Recommended order: EP-71 M1; then EP-72, the rest of EP-71 and EP-74 M1 in parallel; then EP-73; then the remainder of EP-74. A single contributor can simply take the plans in numeric order.

One representative producer/consumer check is scheduled early because the shared behaviour is uncertain: EP-71's second milestone ends with a test that sends a request with two side questions through the real judgment-only route (`Shikumi.Routing` and Baikai's judgment compiler, against the loopback fixture in `shikumi-testing`) and reads the evidence back. That proves the extended schema is one Baikai accepts before EP-73 builds on it. EP-71 owns it.


## Integration Points

**Reconciled names.** The child plans were drafted together against the names below. If landed code differs, the implementer renames in every affected plan and in this section in the same change.

**`Shikumi.Decision.Side` (new, core `shikumi` package; EP-71 owns it).** It defines:

- `SideQuestion { name, instructions, whenTrue, whenFalse }`, a yes/no question with optional criteria for each answer, and `sideJudgment :: SideQuestion -> Judgment`;
- `validateSideQuestions :: [Text] -> [SideQuestion] -> Either Text ()`, where the first argument is the node's output field names, which side question names must not reuse;
- `Combiner`, a sum type with one constructor per decision kind: `NoulCombiner { originalWeight, sideWeights, intercept }`, `ChoiceCombiner { rows :: [ChoiceRow] }` with `ChoiceRow { label, originalWeights, sideWeights, intercept }` in declared label order, and `ScoreCombiner { originalWeight, sideWeights, intercept, knots :: [(Double, Double)] }`;
- `featureEpsilon :: Double` (the value `1e-4`) and `originalFeatures :: Judgment -> FieldEvidence -> Either Text [Double]`: for a Noul the log-odds of the clipped probability; for a Choice the natural log of each label's clipped probability in declared order; for a Score the expected level index;
- `identityCombiner :: Judgment -> Int -> Combiner`, `combinerSideWeights :: Combiner -> [Double]`, `keepSideQuestions :: [Int] -> Combiner -> Combiner`, `validateCombiner :: Judgment -> Int -> Combiner -> Either Text ()`;
- `Corrected = CorrectedNoul Double | CorrectedChoice [(Text, Double)] | CorrectedScore Double` and `applyCombiner :: Judgment -> Combiner -> FieldEvidence -> [Double] -> Either Text Corrected`, where the list is the side questions' yes-probabilities in question order.

EP-72 produces `Combiner` values and calls `originalFeatures` and `applyCombiner`; it must not restate the feature rules. EP-73 and EP-74 read and write these values only through this module and the `Params` accessors.

**`Params` (`shikumi/src/Shikumi/Program.hs`; EP-71 alone changes it).** Two fields are added: `sideQuestions :: [SideQuestion]` and `combiners :: Map Text Combiner` keyed by output field name, with accessors `setSideQuestions`, `setCombiner` and `clearCombiner`. Both are omitted from JSON when empty, and a document without them decodes (ADR-8). A node with side questions and no combiner is valid and simply asks them; EP-73 relies on that to collect answers.

**Request identity.** Side questions change the request, so they change its cache key and replay identity. Combiner weights, like decision settings, are applied after the response is retrieved and never enter request identity. EP-71 proves both by test; EP-73's replay depends on both.

**Reading evidence from a response (EP-71 owns, EP-73 consumes).** EP-71 exports from `Shikumi.Program` a function `responseEvidence :: [Judgment] -> Response -> Either ShikumiError (Map Text FieldEvidence)` that reads evidence for the named judgments from either backend (the structured block of a judgment-only model, or the JSON or marker text of a generative model). It replaces the private `readEvidence` in `shikumi-optimize/src/Shikumi/Optimize/ReAnchor.hs`, which EP-71 switches over. EP-71 also exports `evidenceResponse :: [(Text, FieldEvidence)] -> Response` from `Shikumi.Decision.Runtime`, the inverse of `evidenceOf`: a local response that carries exactly the given evidence. EP-73 uses it to fix a node's answer when it scores every possible answer with the metric. It is local synthetic evidence and never reaches a provider or a cache.

**Derivation with a corrected answer (EP-71 owns).** `Shikumi.Decision.Setting` gains `deriveFieldCorrected :: Judgment -> Maybe DecisionSetting -> Corrected -> FieldEvidence -> Either ShikumiError Value`. Settings still apply on top of a corrected answer: the threshold to a corrected probability, weights to corrected label probabilities, cuts to a corrected level value.

**`Shikumi.Optimize.SideQuestions.Regression` and `Shikumi.Optimize.SideQuestions.Fit` (new, `shikumi-optimize`; EP-72 owns both).** `Fit` exports `FitOptions { penalty, classWeight, folds, targetCuts }`, `ClassWeight`, `metricTargets`, `bestAnswers`, `assignFolds`, `fitField`, `FieldFit { combiner, chosenPenalty, foldFits }`, `FoldFits { assignment, foldCombiners }` and `reanchorSetting`. One fold assignment is shared by every output of a program and supplied by the caller, because EP-73 scores cross-fitted predictions with one program run per fold. EP-73 is the only consumer. The answer-score matrix it passes has one row per example and one column per possible answer (two for a Noul in the order false then true, one per label for a Choice in declared order, one per level for a Score).

**`Shikumi.Optimize.SideQuestions.Engine` and `Shikumi.Optimize.SideQuestions` (new, `shikumi-optimize`; EP-73 owns both).** The engine exports `Engine`, `EngineOptions`, `EvaluationSet`, `newEngine`, `evaluateList`, `ListEvaluation`, `ExampleRow`, `FieldRow`, `selectAndBuild`, `engineDecisionFields` and `engineTaskState`. The public module exports `SideQuestionsConfig`, `defaultSideQuestionsConfig`, `SideQuestionsReport`, `fitSideQuestions` and `fitSideQuestionsWith`. EP-74 adds `Shikumi.Optimize.SideQuestions.Propose` and `Shikumi.Optimize.SideQuestions.Search` and re-exports `sideQuestions`, `sideQuestionsWith` and `sideQuestionProposer` from the public module; it uses the search fields EP-73 already reserves in `SideQuestionsConfig` and `SideQuestionsReport` (`validation`, `checkFraction`, `maxProposals`, `reflectionBatch`; `acceptedLists`, `searchScores`, `proposerCalls`) and adds exactly one config field, `reflectionModel :: Maybe Model`. EP-73 leaves those report fields at zero or empty.

**`Shikumi.Routing` (`shikumi/src/Shikumi/Routing.hs`; EP-74 alone changes it).** EP-74 adds `withModel :: Model -> Eff es a -> Eff es a`, which realizes a scope's requests for the given model and marks them, and a pass-through for marked requests in `routeLLM`. Unmarked requests must behave exactly as before. EP-71 relies on the router reading whatever answer schema is stamped and does not edit this file, so the two plans do not collide.

**The shared optimizer session (`shikumi-optimize/src/Shikumi/Optimize/Execution.hs`).** Neither EP-73 nor EP-74 changes it. Both reserve a candidate for every scoring pass, annotate it with a role, replay responses above admission with the existing `Shikumi.Optimize.ReAnchor.Replay` store, and pin the final winner with `setSelectedCandidate`. EP-73 states in its module documentation how many candidate slots and operations a run needs; EP-74 extends that note for proposals and repeats it in the user guide.

**Fixtures (ADR-9).** EP-71 adds to `shikumi-testing` a System One responder that answers side questions from a caller-supplied function. EP-73 adds a fixture task with one planted helpful side question; EP-74 reuses it.

**Documentation.** EP-71 documents the runtime parameters in `docs/user/decisions-and-calibration.md`. EP-74 owns the optimizer section in that guide and in `docs/user/evaluation-and-optimization.md`, the two capability records in `docs/capabilities/` (side-question optimization, and scoped model pinning for `withModel`), and the offline example in `shikumi-jitsurei/app/`.

Decisions that deserve ADR records, and their owners:

- side questions are node parameters that enter request identity, combiners are node parameters that do not, and both are applied on both evidence paths (new ADR, EP-71);
- the typed output never carries side answers; a corrected Choice reports corrected probabilities and a recomputed confidence, a corrected Score keeps its raw level probabilities (same ADR, EP-71);
- combiners are fitted by solvers written in this repository with an unpenalized intercept, so weights are not expected to match scikit-learn's (same ADR, EP-72);
- the optimizer supports exactly one decision node that runs once per example, fixes answers with local synthetic evidence, and measures the returned program on the held-out examples before returning it (ADR-5 amendment, EP-73);
- proposed questions are untrusted model output that is cleaned, capped and deduplicated before it can enter a request (same new ADR, EP-74);
- a scope of a run may pin its model, and pinned requests are realized once and passed through by the ambient router (second new ADR, EP-74).


## Progress

All four child plans are complete: EP-71 (2026-12-01), EP-72, EP-73 and EP-74 (2026-12-02). The runtime, the fitting code, the fit-and-select optimizer and the reflection search are in place, with `withModel`, CAP-48, CAP-49, ADR-20 and the ADR-5 and ADR-19 amendments.

- [x] Cross-plan gate (2026-12-02; `shikumi-tools` needed `+RTS -N1` under load, IR-7): the end-to-end offline acceptance in EP-74 passes with the published dependency cohort and no local override, `just check-adr` passes, and the full repository test suite passes.


## Surprises & Discoveries

- 2026-12-02 (EP-73): Choosing the penalty at the lowest cross-fitted loss left a noise question with a weight near 0.9 on EP-73's planted fixture, so the returned program asked it. EP-72's `fitField` now uses the one-standard-error rule; ADR-19 records it. EP-74's search relies on `sideWeights` being exactly zero for useless questions, which this rule makes the usual outcome.
- 2026-12-02 (EP-74): The function name `sideQuestions` foreseen above did clash, and so did `CheckScores`' unprefixed fields with the names users give programs (`student`). EP-74 named its entry points `findSideQuestionsWith`/`findSideQuestions` and renamed `CheckScores`' fields with a `Score` suffix; neither was released.
- 2026-12-02 (EP-74): The loopback timeout failed `cabal test all` a third time (FRIC-6). FRIC-4, FRIC-5 and FRIC-6 were promoted to IR-7 (`docs/improvement-requests/make-loopback-fixtures-reliable-under-parallel-load.md`).
- 2026-12-02 (EP-73): The shikumi-tools loopback timeouts recurred under a second child (FRIC-4 under EP-71, FRIC-5 under EP-73): the same 1000 ms fixture timeout fails `cabal test all` on a loaded machine with no change to that package. Recurrence makes it a candidate for promotion at the initiative's friction triage.
- 2026-12-02 (EP-73): `Shikumi.Optimize.SideQuestions.Engine` exports, besides the planned interface, `EngineOptions`/`defaultEngineOptions`, `checkQuestions`, `seededShuffle`, `stoppedReport` and `engine*` accessors, and the replay module gained `runResponsesWith`. EP-74 should use `seededShuffle` for its splits and `stoppedReport` when the engine cannot be built.

- 2026-12-01: TypeSafe's OpenAPI 0.2.0 document (vendored in `mori://shinzui/typesafe-hs` at project-relative path `spec/openapi.json`; artifact-level URI pending) declares no maximum number of questions per request; its only size limits are 255 labels per choice and 10 levels per score. Baikai's `Baikai.Judgment` enforces the same two and nothing else. The side question cap is therefore Shikumi's own choice (10 for one output, 15 for several, following the reference), not a provider constraint.
- 2026-12-01: The reference fits with scikit-learn's `liblinear` solver, which penalizes the intercept along with the weights. Shikumi has no numeric dependency, and EP-72 writes its own solvers with an unpenalized intercept. Fitted weights will differ from the reference's; the behavioural contract (sparsity, held-out improvement, zero weight for noise) is what the acceptance tests check.
- 2026-12-01: `Shikumi.Eval.Metric o` is `o -> Prediction o -> Score`, with no feedback text, and the optimizer is polymorphic in the input type, so it can neither hash inputs nor show them. Consequences: metric feedback text for the reflection model is excluded from this initiative; examples are identified by their position in a dataset; and the reflection model is shown each item's inputs as read from the decision request's own JSON state.
- 2026-12-01: Routing has a single ambient model for a whole run. `Shikumi.Routing.routeLLM` overwrites the model of every request with the one `runRouting` supplies, and no existing API sends part of a run elsewhere. The existing reflective optimizer (GEPA) never needed one because its student and its reflection model are the same generative model. Here the student is normally a judgment-only model, which cannot write questions, so EP-74 adds `withModel`.


- 2026-12-01 (EP-71): TypeSafe's request body keys `questions` by name, so question order is not observable on that wire; order is carried by the stamped answer schema's `required` array, which is what Shikumi reads back. No consumer relies on wire order.
- 2026-12-01 (EP-71): `Params` now has a record field named `sideQuestions`, and EP-74 plans a public function `sideQuestions` in `Shikumi.Optimize.SideQuestions`. A module importing both `Shikumi.Program (Params (..))` and the optimizer unqualified would see an ambiguous name. EP-74 should either import qualified in its examples or keep the function and document the clash; it does not affect EP-72 or EP-73.
- 2026-12-01 (EP-72): With the penalty chosen by cross-fitting, a noise side question can keep a small nonzero weight when the planted signal is strong (exact zeros appear at a moderate fixed penalty). EP-73 must not assume that every unhelpful question is dropped by the fit; its held-out comparison of the three options is what protects the returned program. `FieldFit`'s field is `chosenPenalty` (renamed from `penalty` to avoid an ambiguous record update with `FitOptions`); this section and EP-73 were updated.
- 2026-12-01 (EP-71): FRIC-4: the `shikumi-tools` loopback fixtures use a one-second TypeSafe timeout, and under a heavily loaded machine `cabal test all` fails a few of them transiently; `-j1` passes. The cross-plan gate runs `cabal test all`, so EP-73 and EP-74 will meet it too.


## Decision Log

- Decision: Side questions and combiners live in the node's `Params`, in the core package, instead of in a wrapper program around the node.
  Rationale: The output type `o` is fixed by the Haskell record, so extra questions cannot be new output fields the way they are in DSPy. `Params` is already the serialized, type-agnostic overlay every optimizer writes, it already holds the decision settings applied at the same point in decoding, and it makes saving and loading work with no new mechanism.
  Date: 2026-12-01

- Decision: Split "fit and select a fixed list" (EP-73) from "propose and search" (EP-74).
  Rationale: The first is independently useful (reusing a list on another model) and independently verifiable, and it isolates the accounting-sensitive engine from the reflection prompt.
  Date: 2026-12-01

- Decision: Write the sparse regressions in Haskell with no new dependency, and accept that fitted weights differ from the reference's.
  Rationale: The problems are tiny (at most a few hundred rows and sixteen features). A BLAS or Python dependency would be a larger cost to every user of `shikumi-optimize` than a few hundred lines of coordinate descent and proximal gradient, and optimality can be checked directly from the first-order conditions.
  Date: 2026-12-01

- Decision: Support exactly one decision node per program, run once per example, in the first version.
  Rationale: The reference has the same limit. Fixing a node's answer to score "every possible answer" is well defined for one node; with several it needs a joint search that nothing here requires yet. The optimizer refuses other programs with a typed error before spending anything.
  Date: 2026-12-01

- Decision: Put the routing addition (`withModel`) in EP-74 rather than in EP-71 or a plan of its own.
  Rationale: Only the reflection call needs it. It is small, has no dependency, and its acceptance (a pinned scope reaches its own model while everything else is unchanged) is naturally exercised by EP-74's two-model test.
  Date: 2026-12-01

- Decision: Before returning, measure the program that will actually be returned on the held-out examples, and return the student unchanged if it does not beat the student there.
  Rationale: The reference scores the side-question option with the full list and then drops zero-weight questions without asking again. On a System One model answers are independent, so nothing changes; on a generative model dropping questions changes the request and can change the answers. One extra pass over the held-out examples makes the reported number the returned program's own.
  Date: 2026-12-01


## Outcomes & Retrospective

2026-12-02. Complete. Decision programs can ask yes/no side questions in their one request and combine the answers locally (EP-71), fit sparse combiners from metric scores (EP-72), keep a fixed list only for the outputs where it beats the student and a recalibrated student on held-out examples (EP-73), and find the list with a reflection model on its own pinned model (EP-74). On the offline planted fixture, held-out urgency accuracy rises from about 0.46 to 0.88 with one kept question; a wrong cut-off is fixed by recalibration alone, and an already-right student is returned unchanged. Everything runs inside the shared search session with run-local replay, so repeated requests cost no operations and budget stops never fail a run.

Against the original vision: the boundaries held. Side questions live in `Params`; fitting has no numeric dependency; one decision node per program; the returned program is measured before return. Two choices changed during implementation: the penalty is chosen by the one-standard-error rule, because the lowest-loss penalty left noise questions in (recorded in ADR-19), and the multinomial solver needed covariance updates and cached linear predictors to be fast enough for tests (an implementation detail, left in EP-72). The public names changed to avoid clashes with `Params`.

Lessons. Exported report fields need specific names. A selection rule that prefers simpler options on ties, plus a final measurement of the exact returned program, made the optimizer's behaviour on hard fixtures predictable. Recurring friction: the `shikumi-tools` loopback timeout under machine load cost a serial rerun under three children (FRIC-4, FRIC-5, FRIC-6) and is now IR-7.
