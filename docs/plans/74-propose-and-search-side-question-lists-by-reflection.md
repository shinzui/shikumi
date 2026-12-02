---
id: 74
slug: propose-and-search-side-question-lists-by-reflection
title: "Propose and search side question lists by reflection"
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
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-02T01:54:24Z
      mode: "update"
      note: "add a capability record for scoped model pinning (withModel)"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T06:26:27Z
      mode: "implement"
      note: "EP-74 implementation started"
---

# Propose and search side question lists by reflection

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A Shikumi decision program asks a fast, cheap judgment model a closed question and derives the answer from the probabilities it reports. Such models do not reason: they read the input once and answer. When the model ranks inputs poorly, the remedy is to ask it more yes/no questions about the same input, called *side questions*, in the same request, and combine the answers. Shikumi can already run such programs and can already fit and select a list of side questions someone supplies. What is missing is the part that invents the questions.

After this change a user calls one optimizer with a training set and a metric:

```haskell
(compiled, report) <- sideQuestionsWith config sideQuestionProposer session trainSet metric student
```

The optimizer runs the student, shows a *reflection model* (an ordinary generative model, which may be a different model from the one the student uses) the examples the student got wrong, asks it to write yes/no questions whose answers would reveal the right answer, measures how much each question helps, shows the reflection model the result, and asks again a few times. It returns the student with the best list built in, or the student recalibrated or unchanged if no list helps on held-out examples.

The behaviour is visible in an offline example, `cabal run jitsurei-side-questions`, and in tests where a scripted reflection model first proposes useless and malformed questions and then a helpful one: the returned program asks only the helpful question, its held-out accuracy rises from about one half to above 0.8, and nothing the reflection model wrote reaches the decision model without being cleaned.


## Progress

- [x] Milestone 1: a scope can pin its model with `withModel`; the proposer program, the cleaning of proposed questions, and the rendering of the reflection inputs exist and are tested without any optimizer. (2026-12-02: `withModel` is in `Shikumi.Routing`; the two new routing cases and the pinned request-defaults case pass beside all existing routing and request-default tests; `cabal test shikumi-optimize -p SidePropose` passes four cases.)
- [x] Milestone 2: `findSideQuestionsWith` (named `sideQuestionsWith` in the original plan; see the Decision Log) searches across proposals and returns the best list through the engine's selection; the scripted-reflection tests pass, including a run where the student and the reflection model are different models. (2026-12-02: `cabal test shikumi-optimize -p SideQuestionsSearch` passes five cases; the full optimize suite passes 187.)
- [x] Milestone 3: the user guide, the two capability records (scoped model pinning and side-question optimization), the runnable example and the ADRs are complete, and the cross-plan acceptance gate passes. (2026-12-02: `cabal run jitsurei-side-questions` prints held-out accuracy 0.46 for the student and 0.88 for the compiled program; CAP-48 and CAP-49, ADR-20, and the ADR-19 and ADR-5 amendments are in; `cabal build all` succeeds; `cabal test all` passes every suite except `shikumi-tools`, whose 7 loopback timeouts under a load average of 37 are FRIC-6, and which passes 181 of 181 with `+RTS -N1`; `just check-adr`, `just check-haddock shikumi-optimize shikumi shikumi-testing` and the capability bundle validation pass.)


## Surprises & Discoveries

- 2026-12-02: The test stub cannot tell reflection requests from decision requests "by the presence of the decision state", because the router strips the state before the interpreter sees a request. It recognises a reflection request by its response schema having a `factors` property, which only `ProposeOut` has.
- 2026-12-02: The example's `student` and `urgent` clashed with `CheckScores`' `student` field and the fixture's `urgent` field. Every user of `Shikumi.Optimize.SideQuestions` who names a program `student`, as the guides do, would meet the same ambiguity, so `CheckScores`' fields were renamed (see the Decision Log).
- 2026-12-02: `okf validate docs/capabilities --strict` fails before and after this plan because every one of the bundle's records lacks the profile-recommended `reviews` field; without `--strict` the bundle validates (49 concepts). The new records follow the bundle's existing shape.
- 2026-12-02: Whether the second proposal's parent is the empty list or the first list depends on which scored higher on the search examples, so the test of the second reflection request's text checks for whichever parent the report's `searchScores` say was chosen.


## Decision Log

- Decision: Add `withModel` to `Shikumi.Routing`, which routes the requests of a scope to a given model and marks them so the ambient router passes them through.
  Rationale: Routing today has one ambient model for a whole run (`runRouting`), and the router overwrites the model of every request. This optimizer needs two models in one run: a judgment-only model for the student and a generative model for reflection. A marker on already-routed requests is the smallest change that cannot affect existing callers, because only marked requests behave differently.
  Date: 2026-12-01

- Decision: Give `withModel` its own capability record, `docs/capabilities/scoped-model-pinning.md`, separate from the side-question optimization record.
  Rationale: Requested by the user on 2026-12-01. `withModel` is usable by any program that needs two models in one run (a judge beside a student, a cheap first pass beside a strong second), so a consumer should be able to find it without reading about this optimizer. The optimizer's record lists it under `requires`.
  Date: 2026-12-01

- Decision: Each proposal's parent is the list with the highest mean score on the search examples so far, and every cleaned, new proposal is evaluated on all search examples.
  Rationale: The reference delegates the loop to the GEPA engine, which samples a parent from a Pareto frontier and rejects a child whose minibatch score does not improve. With the default of three proposals the frontier adds little, and this repository's ADR-5 already says a proposal is not rejected for a training-score regression because held-out examples may rank it higher.
  Date: 2026-12-01

- Decision: The default reflection prompt is written for this repository from the rules listed in this plan, not copied from the reference.
  Rationale: The reference is MIT licensed, so adapting it is permitted, but an original text needs no bundled notice and can use this project's field names. The module header credits the source of the method.
  Date: 2026-12-01

- Decision: Proposed questions are treated as untrusted input: names are rewritten to a fixed grammar, text is length-bounded, duplicates and reserved names are removed, and the list is capped, before any question can enter a request.
  Rationale: The text comes from a model and becomes JSON property names and instructions in a provider request.
  Date: 2026-12-01

- Decision: The field of `FieldRow` that names the output is `outputField`, not `field`.
  Rationale: A `field` record field clashes with `Shikumi.Schema.field`, which every caller that builds typed values imports; the first test module to import both failed to compile. Plan 73's interface text was updated in the same change.
  Date: 2026-12-02

- Decision: `prettyJSON` in the proposer module renders the reflection inputs with two-space indentation; keys appear in `KeyMap` order (alphabetical), not insertion order.
  Rationale: No pretty-printing package is a dependency, and the plan forbids new ones. A dozen lines suffice.
  Date: 2026-12-02

- Decision: Name the search entry points `findSideQuestionsWith` and `findSideQuestions` instead of `sideQuestionsWith` and `sideQuestions`.
  Rationale: `sideQuestions` is already a field of `Params` (imported by nearly every caller) and of `CheckScores`; a function of that name exported from `Shikumi.Optimize` beside `CheckScores (..)` is a conflicting export and would be ambiguous for callers. `find` pairs with `fitSideQuestionsWith`, the fixed-list optimizer.
  Date: 2026-12-02

- Decision: `SideQuestionsConfig` moves to `Shikumi.Optimize.SideQuestions.Config` (re-exported unchanged from `Shikumi.Optimize.SideQuestions`), and gains `reflectionModel`.
  Rationale: The public module re-exports the search, and the search needs the configuration, so keeping the record in the public module would create an import cycle.
  Date: 2026-12-02

- Decision: The search splits validation examples into search and check sets with a shuffle seeded by `deterministicSeed + 1`, and draws each proposal's fit rows with seed `deterministicSeed + proposal + 2`.
  Rationale: Distinct seeds keep the three shuffles (fit/validation, search/check, batches) independent while remaining deterministic.
  Date: 2026-12-02

- Decision: Rename `CheckScores`' fields to `checkExamples`, `studentScore`, `reanchorOnlyScore`, `sideQuestionsScore` and `selectedScore` (keeping `metricName`).
  Rationale: The unprefixed names `student`, `examples`, `sideQuestions` and `selected` are exported from `Shikumi.Optimize` and collide with the names users give their programs and datasets and with `Params`' `sideQuestions`. The type is unreleased, so the rename breaks nobody; plans 73 and 74 were updated.
  Date: 2026-12-02

- Decision: The capability records give `since` as the next release of each package: `shikumi` 0.6.0.0 (CAP-48; `Params` gained fields, a breaking change) and `shikumi-optimize` 0.5.0.0 (CAP-49).
  Rationale: The bundle records unreleased work as `shipped` with the version it will first appear in, as CAP-45 did for `shikumi-evidence` 0.1.0.0.
  Date: 2026-12-02

- Decision: The guide's `findSideQuestionsWith` code is the call the runnable example makes, with the same configuration and limits, so building the example checks it; the `withModel` snippet in the runtime guide is illustrative and its behaviour is checked by `RoutingSpec`.
  Rationale: The plan asks for guide code to be compiled somewhere; duplicating it in a test would add nothing the example does not.
  Date: 2026-12-02

- Decision: Metric feedback text is not passed to the reflection model in this version.
  Rationale: `Shikumi.Eval.Metric` returns only a score. Supporting text would need the engine to expose typed outputs to this layer. The reflection model already sees each example's correct answer, the model's answer, the combined answer and the score.
  Date: 2026-12-01


## Outcomes & Retrospective

2026-12-02. Complete. A decision program's side questions can now be invented, not only fitted: `findSideQuestionsWith` asks a reflection model, pinned to its own model with the new `Shikumi.Routing.withModel`, for lists of yes/no questions from the examples the student gets wrong, measures each on search examples and sends the best through the fit-and-select engine of plan 73. On the planted fixture the student's held-out urgency accuracy is 0.46 and the compiled program's 0.88, keeping only `mentions_outage` from two proposals that offered four questions, and the reflection requests reach the generative model while every decision request stays on the judgment-only one. The search adds no new budget rules: proposals are admitted operations, and a budget that ends mid-search returns a valid program.

Compared with the plan: the entry points are `findSideQuestionsWith`/`findSideQuestions` and the configuration moved to its own module (name clashes and an import cycle); `CheckScores`' fields were renamed for the same reason. Nothing in the plan was dropped.

Lessons. Name clashes with `Params`' and users' own names surfaced only when the example was written; exported record fields of report types are best given specific names from the start. The test stub recognises reflection requests by response schema, because the router strips the decision state before interpreters see it.

Friction: FRIC-6 (the shikumi-tools loopback timeout failing `cabal test all` under load, the third occurrence after FRIC-4 and FRIC-5) was promoted with them to IR-7 (`docs/improvement-requests/make-loopback-fixtures-reliable-under-parallel-load.md`).


## Context and Orientation

This repository is a Haskell framework for typed language-model programs, built as a multi-package Cabal project. This plan works in the core package `shikumi` (one routing function), `shikumi-optimize` (the proposer and the search), `shikumi-jitsurei` (runnable examples) and the documentation under `docs/`. Build inside the development shell; the system compiler is the wrong version.

Decisions and side questions. A *decision* output is a yes/no judgment (`Noul`), a choice among labels (`Choice`) or a level on a scale (`Score`), described at run time by a `Judgment` (`shikumi/src/Shikumi/Decision.hs`) with a field name, an optional instruction and a kind: `JudgeBoolean trueCriterion falseCriterion`, `JudgeChoice [(label, criterion)]` or `JudgeOrdered [levelDescription]`. A *side question* is an extra yes/no question a decision node asks in the same request: `SideQuestion { name, instructions, whenTrue, whenFalse }` in `shikumi/src/Shikumi/Decision/Side.hs`, where `validateSideQuestions outputFieldNames questions` enforces that names match `[a-z][a-z0-9_]{0,39}`, are unique, differ from the output field names, that instructions are not blank and that there are at most 32. That module is created by the first milestone of `docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md`, which must be accepted before this plan's first milestone.

The engine. `docs/plans/73-fit-and-select-side-questions-against-a-metric.md` must be complete before this plan's second milestone. It provides `Shikumi.Optimize.SideQuestions.Engine`:

```haskell
newEngine :: EngineOptions -> SearchSession es -> Metric o -> Program i o -> Dataset i o -> Eff es (Maybe (Engine es i o))
evaluateList :: Engine es i o -> [SideQuestion] -> EvaluationSet i o -> Eff es (Maybe ListEvaluation)
selectAndBuild :: Engine es i o -> Maybe ([(o, o)] -> Double) -> [SideQuestion] -> Dataset i o -> Eff es (CompiledProgram i o, SideQuestionsReport)
engineDecisionFields :: Engine es i o -> [Judgment]
engineTaskState :: Engine es i o -> Value
data EvaluationSet i o = FitRows ![Int] | HeldOut !(Dataset i o)
```

`newEngine` takes the *fit set* (the training examples combiners are fitted on) and returns `Nothing` if the session's budget ran out. `evaluateList` asks the decision model a list of side questions, fits a weighted formula (a *combiner*) per decision output, and scores either some rows of the fit set (with combiners fitted without each row's group, so the scores are honest) or a held-out dataset. Its result has `scores` (one per example), `sideWeights` (one per question, the largest absolute weight any output gives it; exactly zero means the question did not help) and `rows`, one `ExampleRow { item, fields, sideAnswers, score }` per example, where `item` is the node's input as a JSON object and each `FieldRow { outputField, correctAnswer, readerAnswer, finalAnswer }` gives the best answer by the metric, the model's own answer and the combined answer. All requests are replayed from a run-local store, so evaluating a list twice costs nothing. `selectAndBuild` compares, on held-out *check* examples, the student, a recalibrated student and the combiner per output, and returns the program and a `SideQuestionsReport`, whose fields `acceptedLists`, `searchScores` and `proposerCalls` are reserved for this plan. `engineTaskState` is a JSON object with the keys `instructions` and `input_fields` taken from the decision node's request. The public module `Shikumi.Optimize.SideQuestions` has `SideQuestionsConfig` with the fields `checkSet`, `validation`, `checkFraction`, `maxQuestions`, `maxProposals`, `reflectionBatch`, `penalty`, `classWeight`, `foldCount` and `datasetMetric`.

Sessions and budgets. Optimizers run inside a `SearchSession` (`shikumi-optimize/src/Shikumi/Optimize/Execution.hs`). Every model request made inside `runSearchSession`, including a proposer's, is admitted against `operationLimit`; `sessionStopped` reports whether the budget has been exhausted. The session's `deterministicSeed` (in `sessionLimits`) seeds every shuffle. `tryShikumi` in `shikumi-eval/src/Shikumi/Eval/Evaluate.hs` catches a typed `ShikumiError`.

Routing. A program's nodes issue requests against a placeholder model. `shikumi/src/Shikumi/Routing.hs` supplies the real one: `runRouting model` provides a single ambient model and `routeLLM` rewrites every request to it, translating private request metadata (schemas, prompts, decision state) into wire options through `translateForWire` and checking continuations with `validateRequestContinuation`. There is no way today to send part of a run to a second model. An existing reflective optimizer, `shikumi-optimize/src/Shikumi/Optimize/GEPA.hs`, defines its proposer as an ordinary program (`reflectiveProposer :: Program ReflectIn ReflectOut`) and is the model to follow for defining typed proposer inputs and outputs with `Generic`-derived `ToSchema`, `FromModel`, `ToPrompt` and `Validatable` instances.

Relevant ADRs. [ADR-5](../adr/0005-own-optimizer-admission-and-diagnostic-reports-in-search-sessions.md): optimizers run in the shared session; reflection sees only bounded training evidence; a proposal is not rejected solely for a training-score regression. [ADR-14](../adr/0014-separate-schema-enforcement-from-tool-calling-capability.md) and [ADR-12](../adr/0012-apply-request-defaults-before-cache-and-observation.md): how a request is realized for the routed model and that request defaults are filled after routing; `withModel` must keep both true for pinned requests. [ADR-9](../adr/0009-centralize-offline-harness-and-diverse-fixtures.md): fixtures live in `shikumi-testing`. The side-questions ADR created by plan 71 (find it in `docs/adr/index.md`) records the runtime and selection boundaries; this plan completes it. No cross-repository ADR applies.

The method follows the MIT-licensed DSPy package `mori://cmpnd-ai/dspy-side-questions` (not in the local Mori registry; artifact-level URIs pending; project-relative paths `src/dspy_side_questions/reflection.py`, `questions.py`, `adapter.py` and `optimizer.py`). Everything needed is restated here.


## Plan of Work

### Milestone 1: a pinned model, the proposer, and cleaning

Pinning a model. In `shikumi/src/Shikumi/Routing.hs` add a private metadata key, `metaPinnedKey = "shikumi.route.pinned"`, and:

```haskell
withModel :: (LLM :> es, Error ShikumiError :> es) => Model -> Eff es a -> Eff es a
```

It interposes on the `LLM` effect for its scope. A request not yet marked is realized for the given model exactly as `routeLLM` does (`translateForWire`, then `validateRequestContinuation`), marked with `metaPinnedKey`, and re-sent with that model. A request already marked passes through unchanged, so the innermost pin wins. Change `routeLLM` so that a marked request has its mark removed and is dispatched with the model and options it already carries, without translation; unmarked requests behave exactly as before. Add `metaPinnedKey` to the list of keys `translateForWire` strips. Extend `shikumi/test/RoutingSpec.hs`: inside `runRouting a . routeLLM`, a program run under `withModel b` reaches the base interpreter with model `b`, with wire options realized for `b` and no private keys left; a program outside the scope still reaches it with model `a`; nested pins use the inner model; and every existing routing test passes unchanged. Add a case to `shikumi/test/RequestDefaultsSpec.hs` showing request defaults are filled for the pinned model.

The proposer. Create `shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Propose.hs` and expose it. Define the typed input and output of one reflection call:

```haskell
data ProposeIn = ProposeIn
  { task :: Field "The task description and the item fields the reader sees." Text
  , question :: Field "Their question, its answer type, and its answer options." Text
  , questionsSoFar :: Field "Your questions asked so far, each with a weight showing how strongly its answers moved the final answer. A weight near zero means no effect." Text
  , examples :: Field "Items, worst first, as JSON." Text
  , maxQuestions :: Int
  }
data ProposedQuestion = ProposedQuestion
  { name :: Field "Short snake_case identifier." Text
  , question :: Field "The yes/no question, asked about the item." Text
  , yesMeans :: Field "Optional: what a yes answer means, if not obvious." Text
  , noMeans :: Field "Optional: what a no answer means, if not obvious." Text
  , targets :: Field "Which factor this question covers." Text
  }
data ProposeOut = ProposeOut
  { factors :: Field "The factors that decide the answer, one per line, written before reading the examples." Text
  , mistakes :: Field "The factors and kinds of item the reader gets wrong, one per line." Text
  , questions :: [ProposedQuestion]
  }
```

`sideQuestionProposer :: Program ProposeIn ProposeOut` is a single predict node whose instruction you write. It must convey all of the following. The situation: someone needs one question answered for each of many items; a reader sees the task description and one item, reads once, and answers yes/no questions; the reader has good common sense but cannot look things up, take notes or work step by step; the reader often gets the main question wrong; the main question cannot be changed, but more yes/no questions can be added, each answered separately without sight of the others, and the answers are combined afterwards. The goal: questions whose answers reveal the most about the right answer, like a game of twenty questions in which all questions must be written before any is answered, so that the list covers the space. Three aims: each question applies to nearly every item with a sizeable share of yes answers; each splits the items along a dimension that matters for the main question (an element of a rule in the task, the topic, the parties, the setting, the kind of document); each reveals something the main question and the other questions do not, and none merely rewords the main question. How to work: list the deciding factors before reading the examples; compare badly scored items with well scored ones; write the list, giving more questions to the factors behind the mistakes; review the questions asked so far by their weights, replacing those near zero and keeping those with large weights unless the examples show they mislead. How to write a question: one judgment per question, splitting anything joined by "and"; a short list of alternatives is fine when they are examples of one idea; phrase it so that yes means the property is present, with no negations; ask about the item directly and name the item's field in backticks; make the boundary between yes and no clear; ask whether something holds, not how much; fill in the yes and no meanings only when the boundary is subtle; no counting, arithmetic, numeric comparison or date ordering; do not quote or closely paraphrase any one item. Finally: return at most `maxQuestions`, and return the current list unchanged if it cannot be improved. Credit the method to the reference package in the module header.

Cleaning. `cleanQuestions :: Int -> [Text] -> [ProposedQuestion] -> [SideQuestion]` takes the cap and the reserved output field names. For each proposal in order: skip it if the question text is blank after trimming; truncate the question to 500 characters and each meaning to 300; build the name from the proposed name, or from the first 40 characters of the question when the name is blank, by lower-casing, replacing every run of characters outside `a-z`, `0-9` and `_` with one underscore, trimming underscores, using `q` if nothing is left, prefixing `q_` if it does not start with a letter, and truncating to 40 characters; skip it if an earlier kept question has the same text and meanings; if the name is reserved or already used, append `_2`, `_3` and so on (shortening the base to stay within 40 characters) until it is free; stop when the cap is reached. Empty meanings become `Nothing`. The result always passes `validateSideQuestions`.

Rendering. Three pure functions build the proposer's text inputs as pretty-printed JSON. `renderQuestion :: [Judgment] -> Text`: for one decision output, an object with `question` (the instruction, or the field name), `answer_type` (`"yes/no"`, `"pick one option"` or `"position on an ordered scale, lowest first"`) and `answer_options` (the criteria: the two meanings, the labels with descriptions, or the level descriptions); for several, an object whose `question` says several questions are asked about each item and that the new questions serve all of them, and whose `answer_options` maps each field name to such an object. `renderQuestionsSoFar :: [SideQuestion] -> [Double] -> Text`: the string `None yet.` for an empty list, otherwise a list of objects with `name`, `question`, optional `yes_means` and `no_means`, and `weight` rounded to three decimals. `renderExamples :: [ExampleRow] -> Text`: the rows sorted by ascending score; for one decision output each is an object with `item`, `correct_answer`, `reader_answer`, `answers_to_your_questions`, `final_answer` and `score`; for several, `item`, `their_questions` (per field, the three answers), `answers_to_your_questions` and `score`. Truncate every string value inside `item` to 4,000 characters. `renderTask :: Value -> Text` turns the engine's task state into `Task description: ...` followed by `Input fields:` and the field list. `ExampleRow` comes from the engine module of plan 73; if that plan is not yet complete when this milestone is implemented, write these functions against the record shapes quoted in Context and Orientation and import them once they exist.

Add `shikumi-optimize/test/SideProposeSpec.hs`, registered in `test/Main.hs` and the Cabal `other-modules`. It asserts: the proposer program decodes a scripted JSON reply into `ProposeOut`; `cleanQuestions` turns a hostile list (a name with spaces, capitals and quotation marks; a blank question; a duplicate; a name equal to an output field; a name starting with a digit; 50 entries) into a list that passes `validateSideQuestions`, has no more than the cap, and preserves order; and each rendering function produces the keys above for a one-field and a three-field case, with rows worst first.

### Milestone 2: the search

Create `shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Search.hs`, expose it, and re-export its two entry points from `Shikumi.Optimize.SideQuestions` and `Shikumi.Optimize`. Add one field to `SideQuestionsConfig`, `reflectionModel :: !(Maybe Model)`, defaulting to `Nothing`, meaning the ambient model.

`sideQuestionsWith config proposer session train metric student` proceeds as follows.

Split the data with shuffles seeded by the session's `deterministicSeed`. If `validation` is absent, one third of the training examples become the validation examples and the rest are the fit set; otherwise the whole training set is the fit set. If `checkSet` is given, all validation examples are *search* examples. Otherwise `round (checkFraction * validationSize)` validation examples become the check set and the rest are search examples; if that count is zero, the validation examples serve as both, which favours side questions and is noted in the report's metric name. Empty fit or search sets are a `ValidationFailure`.

Build the engine on the fit set; if it returns `Nothing`, return the student with `stoppedEarly` set. Evaluate the empty list on the search examples: it is the first candidate. The effective cap is `maxQuestions`, or 10 for one decision output and 15 for several.

Then, up to `maxProposals` times, and stopping early when `sessionStopped` is true or an evaluation returns `Nothing`: take as parent the candidate with the highest mean search score, the earliest on ties; choose `min reflectionBatch fitSize` fit rows by a shuffle seeded with the seed plus the proposal number; evaluate the parent on those rows to get honest scores and rows; build `ProposeIn` from `renderTask`, `renderQuestion`, `renderQuestionsSoFar` with the parent's `sideWeights`, `renderExamples` and the cap; run the proposer program with `runProgram`, inside `withModel` when `reflectionModel` is set, catching a typed error with `tryShikumi`; count the call. If the call failed, or `cleanQuestions` returns an empty list, or the cleaned list has the same question texts and meanings in the same order as an existing candidate, move to the next proposal. Otherwise evaluate the cleaned list on the search examples and add it as a candidate.

Choose the candidate with the highest mean search score; on ties prefer fewer questions, then the earliest. Call `selectAndBuild` with it and the check set, and fill the report: `acceptedLists` is the number of candidates beyond the empty list, `searchScores` their mean search scores in creation order starting with the empty list, `proposerCalls` the number of reflection calls made. `sideQuestions config proposer` wraps this as a `ConfiguredOptimizer` and discards the report.

Extend the module Haddock's sizing note: each proposal adds about `k + 2` candidate slots (`k` folds) and `fit + search` decision requests plus one reflection request.

Tests go in `shikumi-optimize/test/SideQuestionsSearchSpec.hs`, using the planted fixture from `shikumi-testing/src/Shikumi/Testing/SideQuestionFixtures.hs` (added by plan 73: the model's own answer is uninformative, a side question named `mentions_outage` is answered helpfully, any other side question randomly). The stub interpreter must serve two kinds of request: decision requests, answered by the fixture's responder, and reflection requests, answered from a script of `ProposeOut` JSON replies; distinguish them by model when a reflection model is pinned and by the presence of the decision state otherwise. Assert: with a script whose first reply proposes only noise questions and a malformed name, and whose second proposes `mentions_outage` among others, the returned program asks exactly `mentions_outage`, `acceptedLists` is 2, `searchScores` has three entries with the last the largest, and accuracy on unseen test examples exceeds 0.8; the text of the second reflection request contains the first list's names with their weights and the examples in ascending score order; no request to the decision stub ever contains a property name outside the name grammar; a reflection reply that fails to decode is counted in `proposerCalls` and the run still returns a valid program; `maxProposals = 0` returns the same program as `fitSideQuestionsWith` with an empty list; a budget that ends during the second proposal returns the best program found so far or the student, never an error; and, with `reflectionModel` set to a generative model while the ambient model is the judgment-only stub model, reflection requests arrive with the generative model and decision requests with the judgment-only one.

### Milestone 3: documentation, example, records, and the gate

User guide. In `docs/user/decisions-and-calibration.md` add a section "Find side questions with an optimizer" after the ReAnchor section: when it helps (the model ranks inputs poorly) and when recalibration alone is enough (it ranks them well and only the cut-off is wrong); a complete call with a pinned reflection model; what each `SideQuestionsConfig` field does and its default; how to read every field of the report; how to size `operationLimit` and `candidateLimit`; how to reuse a found list on another model with `fitSideQuestionsWith`; saving and loading; and the limits (one decision node run once per example, yes/no side questions only, side answers never in the typed output, no metric feedback text). Add the two optimizers to the table or list of optimizers in `docs/user/evaluation-and-optimization.md`, and document `withModel` in `docs/user/effects-and-runtime.md` where routing is explained.

Example. Add `shikumi-jitsurei/app/SideQuestions.hs` and an executable stanza `jitsurei-side-questions` in `shikumi-jitsurei/shikumi-jitsurei.cabal` modelled on `jitsurei-gepa-objectives` (see `shikumi-jitsurei/app/GepaObjectives.hs`), and list it in `shikumi-jitsurei/app/Main.hs`. It runs fully offline on the planted fixture with a scripted reflection model and prints the student's and the compiled program's held-out accuracy, the chosen option per output, and the surviving questions with their weights.

Capability records. Two records, written in this order because the second requires the first. Allocate each handle with `okf id next docs/capabilities --profile docs/capabilities/profile.dhall CAP` immediately before creating its file (CAP-48 was next on 2026-12-01, so the two are expected to be CAP-48 and CAP-49).

First, `docs/capabilities/scoped-model-pinning.md`, titled "Scoped model pinning", for `withModel`. Use `docs/capabilities/resilient-runtime-routing.md` (CAP-4, ambient routing) as the template for frontmatter and sections. Its `packages` is `shikumi`, its `interface` is `Shikumi.Routing`, and its `requires` is CAP-4. Set `status`, `stability` and `since` the way the most recently added record in the bundle does for work that is merged but not yet released. Its evidence is the `withModel` cases this plan's milestone 1 adds to `shikumi/test/RoutingSpec.hs` (a pinned scope reaches the base interpreter with the pinned model and with options realized for it; unmarked requests are unchanged), the two-model test of milestone 2 as a second test entry, and the `withModel` passage in `docs/user/effects-and-runtime.md` as the guide entry. The body says, in plain terms: what it is for (running part of a program on a different model from the ambient one, for example a generative reflection or judge model beside a judgment-only student); that the scope is lexical (it covers the requests made inside the wrapped action and nothing after it); that the innermost `withModel` wins when scopes nest; that pinned requests are realized once for the pinned model and then passed through by the ambient router, so request defaults and capability selection follow the pinned model; and the limits (it chooses a model, not a provider configuration or credentials, which still come from the installed interpreter; it does not change retry, rate-limit or budget policy, which apply to pinned requests like any others). If milestone 1's implementation settled any of these differently, the record states what the code does and this plan's Decision Log records the difference.

Second, `docs/capabilities/side-question-optimization.md`, using `docs/capabilities/reanchor-decision-calibration.md` as the template. List the interface modules, the tests and guide as evidence, the capabilities it requires (the ReAnchor record, the persistent-settings record, and the scoped model pinning record just created), and the limits.

Add both records to `docs/capabilities/index.md` and record each with `okf log add` in the way the bundle's `log.md` shows for earlier records. Validate the bundle with the same `okf validate` invocation `just check-adr` uses, pointed at `docs/capabilities` and its profile.

ADRs. Create a short ADR for the routing change (allocate with `okf id next docs/adr --profile docs/adr/profile.dhall ADR`): a scope may pin its model; pinned requests are realized once, marked, and passed through by the ambient router; unmarked requests are unaffected; request defaults and capability selection follow the pinned model. Complete the side-questions ADR with the search rule (best-mean parent, every cleaned new proposal evaluated on the search examples, ties to fewer questions) and the treatment of proposed text as untrusted input. Add a sentence to ADR-5 pointing to it. Record each change with `okf log add` as `agents/skills/exec-plan/ADR.md` describes.

Changelogs. Under `## Unreleased` in the `CHANGELOG.md` of `shikumi`, `shikumi-testing`, `shikumi-optimize` and `shikumi-jitsurei`, add entries for everything the four plans of this initiative added that is not already listed there. No version bump or release is in scope.

The gate. Confirm no `cabal.project.local` override is in effect, then run the full suite, the Haddock check and both bundle validations, and update the parent MasterPlan's Progress.


## Concrete Steps

From the repository root, inside the development shell:

```bash
nix develop .#ghc9124
cabal test shikumi --test-options='-p Routing'
cabal test shikumi-optimize --test-options='-p SidePropose'
cabal test shikumi-optimize --test-options='-p SideQuestionsSearch'
cabal run jitsurei-side-questions
```

The example should print something of this shape (numbers depend on the fixture's seed):

```text
student accuracy (held out):   0.52
compiled accuracy (held out):  0.88
chosen: urgent -> WithSideQuestions
questions:
  mentions_outage   weight 3.41
search scores: [0.50, 0.51, 0.87]   accepted lists: 2   proposer calls: 2
```

The gate:

```bash
test ! -e cabal.project.local || echo "remove the local override before the gate"
cabal build all
cabal test all
just check-haddock
just check-adr
okf validate docs/capabilities --strict --profile docs/capabilities/profile.dhall --profile-enforce
```

`cabal test all` skips the Redis backend test when no Redis socket is reachable; that is expected. If the capabilities bundle is validated with additional flags elsewhere in the repository (search the `justfile` and `.github/`), use those.


## Validation and Acceptance

Milestone 1 is accepted when the routing tests show a pinned scope reaching the base interpreter with the pinned model and correctly realized options while all pre-existing routing and request-default tests pass unchanged, and when the cleaning test shows a hostile list reduced to a valid one.

Milestone 2 is accepted when the scripted-reflection tests pass as described, in particular: the returned program asks exactly the helpful question; held-out accuracy exceeds 0.8 against a student near 0.5; a failed reflection reply and an exhausted budget both yield a valid returned program; and the two-model test shows each kind of request reaching its own model.

Milestone 3 is accepted when `cabal run jitsurei-side-questions` prints a compiled accuracy above the student's, both capability records exist with every evidence path resolving to a file in the working tree and the side-question record naming the scoped model pinning record's handle under `requires`, the guide's code compiles (place it in a test or the example so it is checked), both bundle validations pass, and the gate commands succeed with no local dependency override. Live provider calls are not part of acceptance.


## Idempotence and Recovery

Every change is additive except the edit to `routeLLM`, which must leave unmarked requests byte-for-byte as before; if any existing routing, cache-key or request-default test changes its expectation, the pass-through condition is wrong and must be fixed rather than the expectation. Handles for the ADR and the capability are allocated once; if the files exist, edit them. The example and the tests are offline and can be rerun freely.


## Interfaces and Dependencies

No new package dependency. Prerequisites: milestone 1 of `docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md` for this plan's milestone 1; all of `docs/plans/73-fit-and-select-side-questions-against-a-metric.md` for milestones 2 and 3. The parent is `docs/masterplans/13-optimize-decision-programs-with-side-questions.md`, whose cross-plan gate this plan's last milestone discharges.

Interfaces that must exist when this plan is complete:

```haskell
-- shikumi/src/Shikumi/Routing.hs
withModel :: (LLM :> es, Error ShikumiError :> es) => Model -> Eff es a -> Eff es a

-- shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Propose.hs
data ProposeIn = ProposeIn {..}
data ProposeOut = ProposeOut {..}
data ProposedQuestion = ProposedQuestion {..}
sideQuestionProposer :: Program ProposeIn ProposeOut
cleanQuestions :: Int -> [Text] -> [ProposedQuestion] -> [SideQuestion]
renderTask :: Value -> Text
renderQuestion :: [Judgment] -> Text
renderQuestionsSoFar :: [SideQuestion] -> [Double] -> Text
renderExamples :: [ExampleRow] -> Text

-- shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Search.hs, re-exported from Shikumi.Optimize.SideQuestions
sideQuestionsWith :: (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es) => SideQuestionsConfig i o -> Program ProposeIn ProposeOut -> SearchSession es -> Dataset i o -> Metric o -> Program i o -> Eff es (CompiledProgram i o, SideQuestionsReport)
sideQuestions :: SideQuestionsConfig i o -> Program ProposeIn ProposeOut -> ConfiguredOptimizer i o
```
