---
id: 73
slug: fit-and-select-side-questions-against-a-metric
title: "Fit and select side questions against a metric"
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
      at: 2026-12-02T06:25:50Z
      mode: "implement"
      note: "EP-73 implemented: engine, selection, fixtures, ADR-5 and ADR-19 amended"
---

# Fit and select side questions against a metric

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A Shikumi decision program asks a model a closed question (yes/no, one of several labels, or a level on a scale) and derives the answer from the probabilities the model reports. Such a program can also ask extra yes/no questions, called *side questions*, in the same request and blend their answers into a real output through a weighted formula called a *combiner*. Until now a person has to write the combiner's weights by hand.

After this change a user who has a list of side questions, a training set and a metric can call one optimizer and get back a program that uses those questions only where they demonstrably help:

```haskell
(compiled, report) <- fitSideQuestionsWith defaultSideQuestionsConfig questions session trainSet metric student
```

The optimizer asks the model the side questions on the training examples, works out how well every possible answer would have scored, fits a combiner for each decision output, and then, on examples it held back, chooses for each output between three options: the student's own answer, the student's answer with a recalibrated threshold (or cut points, or label weights) and no side questions, or the combiner. Questions that earned no weight are dropped from the returned program. The report says what was chosen and why.

The behaviour is visible in an offline test: on a fixture where the model's own answer is uninformative, one supplied question is helpful and one is noise, the returned program asks only the helpful question and its held-out accuracy rises from about one half to above 0.8; on a fixture where the model ranks inputs well but its cut-off is wrong, the optimizer returns a recalibrated program with no side questions; on a fixture that is already right, it returns the student unchanged.

Inventing the questions with a reflection model is a separate plan, `docs/plans/74-propose-and-search-side-question-lists-by-reflection.md`, which builds on the engine this plan exports.


## Progress

- [x] Milestone 1: the engine probes the model through replay, builds the answer-score table by fixing the decision node's answer, and fits combiners; a test shows the planted question earning weight, the noise question earning none, and a repeated evaluation making no new model call. (2026-12-02: `engine: planted question earns weight, noise earns zero` passes: the urgent table equals the 0/1 table, the noise weight is exactly `0.0`, cross-fitted fit-row accuracy is above 0.8 against a baseline near 0.5, and the second evaluation sends no request.)
- [x] Milestone 2: `fitSideQuestionsWith` selects per output on held-out examples, drops unused questions, verifies the returned program, and reports; the three fixture outcomes in Purpose pass on the judgment-only stub and the planted case passes on a generative stub. (2026-12-02: the planted, wrong cut-off, already-right, several-outputs, dataset-metric and generative cases pass.)
- [x] Milestone 3: unsupported programs and exhausted budgets are handled as specified, the returned program survives save and load, ADR-5 and the side-questions ADR are amended, and the full suite passes. (2026-12-02: the refusal, budget and save-and-load cases pass; ADR-5 and ADR-19 are amended; `cabal test shikumi-optimize` passes 178 tests, `just check-adr` and `just check-haddock shikumi-optimize shikumi-testing` pass.)


## Surprises & Discoveries

- 2026-12-02: With the penalty chosen at the lowest cross-fitted loss (the rule EP-72 shipped), the noise question kept a weight of about 0.9 on the planted fixture, so the returned program asked both questions in the three-output case. Plan 72's Surprises had predicted that a noise question could survive the cross-fitted penalty. The fix was in plan 72's code: `fitField` now uses the one-standard-error rule (the strongest penalty within one standard error of the lowest loss), after which the noise weight is exactly zero in every case here and plan 72's own tests still pass.
- 2026-12-02: On the generative route the routed request carries no decision-schema stamp, so `requestJudgmentNames` returns nothing and a stub cannot tell which side questions were asked from it. The JSON fixture responder reads the property names of the request's response schema instead.
- 2026-12-02: Selecting needs no cross-fitted pass over the fit rows: the probe alone yields the fits, and every comparison is made on the check set. `fitSideQuestionsWith` therefore calls `selectAndBuild` directly rather than evaluating the list on fit rows first, which saves `k` candidate slots.


## Decision Log

- Decision: Support only programs with exactly one node that has decision outputs, where that node runs exactly once per example; refuse others with `ValidationFailure` before any model call.
  Rationale: Scoring "every possible answer" by fixing a node's reply is well defined for one node run once. The reference implementation has the same limit.
  Date: 2026-12-01

- Decision: Build the answer-score table by replacing the decision node's reply with local synthetic evidence that puts all probability on one answer, with that field's decision setting cleared for the pass.
  Rationale: This reuses the program's own decoder to build a typed output for any record type, and lets the rest of the program run so the metric sees what the whole program would return. With the default setting, all probability on one answer always derives that answer.
  Date: 2026-12-01

- Decision: An output that uses a combiner has its Noul threshold or Choice weights cleared in the returned program; a Score keeps its cuts.
  Rationale: The Noul and Choice fits target the best answer directly, which corresponds to the default threshold and unit weights. The Score fit maps its output onto the student's cuts through knots, so those cuts must stay.
  Date: 2026-12-01

- Decision: Every option is scored by running the program that would be returned for it, and the finally returned program is run on the held-out examples before being returned; if it does not strictly beat the student there, the best option without side questions (or the student) is returned instead.
  Rationale: The reference scores the combiner with the full question list and then drops zero-weight questions without asking again. On a generative model, dropping questions changes the request and can change the answers. The reported number must be the returned program's own.
  Date: 2026-12-01

- Decision: Refuse a program whose decision node has an output that is not a probability-backed decision field (including a native boolean or enum).
  Rationale: Answer fixing hands the node a reply built with `evidenceResponse`, which carries only decision evidence; decoding it would fail on any other output. Refusing before any request is better than failing mid-run. Found while implementing.
  Date: 2026-12-02

- Decision: Fit combiners only for outputs whose answer-score table is informative (some example's answers score differently); other outputs keep the student's answer and are not recalibrated. The folds are stratified by the best answers of the first informative output.
  Rationale: A metric that ignores an output gives it a constant table, from which nothing can be fitted; fitting would only add noise.
  Date: 2026-12-02

- Decision: Evaluating the empty list installs the combiners fitted with no side columns (a recalibration of the model's own answer); `correctAnswer` is `null` for held-out rows.
  Rationale: The empty list is plan 74's first search candidate and must be scored like any other list. Held-out examples have no answer-score table.
  Date: 2026-12-02

- Decision: When a returned program must be measured again (questions were dropped) and does not beat the student, fall back to the best measured assignment without side questions, preferring fewer recalibrated outputs on ties, then the student.
  Rationale: Every candidate in that fallback set was already measured on the check set, so no further pass is needed.
  Date: 2026-12-02

- Decision: Identify examples by their position in the dataset, and score cross-fitted predictions with one pass per fold.
  Rationale: The optimizer is polymorphic in the input type and cannot hash inputs. A pass per fold needs no per-example state.
  Date: 2026-12-01


## Outcomes & Retrospective

Completed 2026-12-02. `Shikumi.Optimize.SideQuestions` (`fitSideQuestionsWith`, `fitSideQuestions`, `SideQuestionsConfig`, `SideQuestionsReport`) and `Shikumi.Optimize.SideQuestions.Engine` (`newEngine`, `evaluateList`, `selectAndBuild`, `engineDecisionFields`, `engineTaskState`, plus accessors and `seededShuffle` for plan 74) exist; `Shikumi.Testing.SideQuestionFixtures` provides the generator and three responders. On the planted fixture the returned program asks only `mentions_outage` and its accuracy on unseen tickets is above 0.8 against a student near 0.5; the wrong cut-off case returns a threshold between 0.15 and 0.35; the already-right case returns the student's parameters unchanged. The report's `selected` equals an independent evaluation of the returned program on the check set, and `decisionCalls` equals the stub's request count.

The interface differs from the plan in small ways: `newEngine` takes `EngineOptions` with `defaultEngineOptions`; `runResponsesWith` was added to the replay module alongside `replayStoreSize`; `checkQuestions`, `stoppedReport` and the `engine*` accessors are extra exports.

The lesson for plan 74: the penalty rule matters more than the solver for whether useless questions vanish, and the one-standard-error rule is now the default. No friction entries were recorded under this plan.


## Context and Orientation

This repository is a Haskell framework for typed language-model programs, built as a multi-package Cabal project. This plan works in `shikumi-optimize` (the optimizers) and adds one fixture module to `shikumi-testing`. Build inside the development shell; the system compiler is the wrong version.

Programs and parameters. A program is a `Program i o` (`shikumi/src/Shikumi/Program.hs`). Its `Predict` nodes each make one model call and each carry a `Params` overlay. `foldParams` lists the overlays in a fixed traversal order; `mapParamsAt index f` edits one; `nodeDecisionFieldsIndexed` returns, in the same order, each node's probability-backed decision fields as `Judgment` values (`shikumi/src/Shikumi/Decision.hs`: a field name, an instruction and a kind, `JudgeBoolean`, `JudgeChoice labels` or `JudgeOrdered levels`); `programNodePaths` in `shikumi-trace/src/Shikumi/Trace/Node.hs` gives each node's `NodePath`. A model's reply to one question is `FieldEvidence`: a yes-probability, label probabilities or level probabilities. Per-field decision settings (`NoulSetting`, `ScoreSetting`, `ChoiceSetting` in `shikumi/src/Shikumi/Decision/Setting.hs`) turn evidence into an answer and are read and written with `decisionSettingFor`, `setDecisionSetting` and `clearDecisionSetting`.

Side questions at run time. The plan `docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md` must be complete. It provides, in `shikumi/src/Shikumi/Decision/Side.hs`, the `SideQuestion` record, `sideJudgment`, `validateSideQuestions`, the `Combiner` type, `combinerSideWeights` and `keepSideQuestions`; in `Shikumi.Program`, `setSideQuestions`, `setCombiner`, `clearCombiner` and `responseEvidence :: [Judgment] -> Response -> Either ShikumiError (Map Text FieldEvidence)`, which reads evidence for named questions from either kind of model reply; and in `shikumi/src/Shikumi/Decision/Runtime.hs`, `evidenceResponse :: [(Text, FieldEvidence)] -> Response`, which builds a local reply carrying exactly the given evidence. A node whose `Params` hold side questions asks them in its one request; a node with side questions and no combiner returns the same answers as without them. Side questions change the request and therefore its cache key; combiner weights and decision settings do not.

Fitting. The plan `docs/plans/72-fit-sparse-combiners-from-metric-scores.md` must be complete. It provides `Shikumi.Optimize.SideQuestions.Fit` with `fitField`, `FieldFit { combiner, chosenPenalty, foldFits }`, `FoldFits { assignment, foldCombiners }`, `FitOptions`, `ClassWeight`, `assignFolds`, `bestAnswers` and `reanchorSetting`. `fitField` takes, per example, the output's evidence, the side questions' yes-probabilities and an *answer-score row*: the metric's score for each possible answer to that output (for a Noul, "no" then "yes"; for a Choice, the labels in declared order; for a Score, the levels). It returns a combiner fitted on all examples and, when given a fold assignment, one combiner per fold fitted without that fold. `reanchorSetting` returns the best plain decision setting with no side questions, or `Nothing`.

Evaluation and the optimizer session. A `Dataset i o` (`shikumi-eval/src/Shikumi/Eval/Types.hs`) is a list of examples with an input and an expected output. A `Metric o` is `o -> Prediction o -> Score`, expected first. Optimizers run inside a `SearchSession` (`shikumi-optimize/src/Shikumi/Optimize/Execution.hs`), which enforces two ceilings: `operationLimit`, the number of model requests admitted, and `candidateLimit`, the number of scoring passes. A scoring pass is: `reserveCandidate` (which returns `Nothing` when the ceiling is reached), `annotateCandidate` with a small text map describing its role, then `evaluateCandidate` with a function that runs one input. `setSelection` and `setSelectedCandidate` record which pass the strategy finally chose. An optimizer is packaged as a `ConfiguredOptimizer i o` (`shikumi-optimize/src/Shikumi/Optimize/Types.hs`).

Replay. `shikumi-optimize/src/Shikumi/Optimize/ReAnchor/Replay.hs` provides a run-local `ReplayStore` keyed by request identity and `runResponses store seen program input`, which runs a program, answers any request it has seen before from the store without consuming an operation, and appends each node's `(NodePath, Response)` to `seen`. It is built on `walkProgramWith` from `shikumi-trace/src/Shikumi/Trace/Program.hs`, whose leaf callback receives each node together with its path. The existing optimizer `shikumi-optimize/src/Shikumi/Optimize/ReAnchor.hs` is the closest model for this work: read its local `score` helper to see the reserve, annotate, evaluate, read-back sequence, and its handling of a denied reservation.

Request state. When a decision node issues a request, its options carry, under the private metadata key `metaDecisionStateKey` (`shikumi/src/Shikumi/Adapter.hs`), a JSON object with the keys `instructions`, `input_fields`, `inputs` and optionally `demos`. An interposed `LLM` handler sees these options before the router strips them. This is the only place the optimizer can see the node's input as JSON, because it is polymorphic in the input type.

Relevant ADRs. [ADR-5](../adr/0005-own-optimizer-admission-and-diagnostic-reports-in-search-sessions.md) requires optimizers to run in the shared session, describes replay placed above admission (replayed requests consume a candidate slot but no operation), and says a strategy with its own acceptance gate pins its winner with `setSelectedCandidate`; this plan follows it and amends it. [ADR-15](../adr/0015-derive-decision-answers-from-probability-evidence.md) says answers are always derived locally from evidence. [ADR-9](../adr/0009-centralize-offline-harness-and-diverse-fixtures.md) puts reusable fixtures in `shikumi-testing`. The side-questions ADR created by plan 71 (find it in `docs/adr/index.md`) records the runtime boundaries; this plan extends it. No cross-repository ADR applies.

The method follows the MIT-licensed DSPy package `mori://cmpnd-ai/dspy-side-questions` (not in the local Mori registry; artifact-level URIs pending; project-relative path `src/dspy_side_questions/optimizer.py`). Everything needed is restated here.


## Plan of Work

### Milestone 1: the engine

Create `shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Engine.hs` and expose it in `shikumi-optimize/shikumi-optimize.cabal`. Add a small accessor to `ReAnchor/Replay.hs`, `replayStoreSize`, returning how many distinct requests the store holds; it is the count of real decision requests a run made.

`newEngine options session metric program fitSet` checks the program and prepares shared state. It throws `ValidationFailure` when the fit set is empty, when the number of nodes with a non-empty entry in `nodeDecisionFieldsIndexed` is not exactly one, or when that node's `Params` already hold side questions or combiners. It then runs the *baseline pass*: the student over the fit set through `runResponses`. From the responses recorded at the decision node's path it reads, per example, the evidence for every decision field with `responseEvidence`, and from the request options it reads the `inputs` object. If the number of responses recorded at that path differs from the number of examples, the node ran more or less than once per example and the engine throws `ValidationFailure` saying so. If the session denies the reservation or the pass does not complete, `newEngine` returns `Nothing`.

Next it builds the *answer-score table* for each decision field. For field `f` and each possible answer `a`, it runs one pass over the fit set with a variant of `runResponses` whose leaf, at the decision node only, lets the node's real request go through replay (it is the student's request, so it is answered from the store), reads the evidence from the reply, replaces field `f`'s evidence with all probability on answer `a` (yes-probability 0 or 1; probability 1 on one label and 0 on the others; probability 1 on one level), and hands the node `evidenceResponse` of the result instead. For that pass the node's `Params` have field `f`'s decision setting cleared, so the default rule derives exactly answer `a`; the other fields keep the student's settings and evidence, so they keep the student's answers. The pass's per-example metric scores are column `a` of field `f`'s table. Other nodes in the program run normally, so the metric sees the whole program's output; nodes after the decision node may issue new requests, which consume operations.

The engine then fixes the fold assignment with `assignFolds seed foldCount labels`, where the seed is the session's `deterministicSeed` and the labels are `bestAnswers` of the first decision field, and computes each field's `reanchorSetting` from the baseline evidence and its table.

`evaluateList engine questions target` evaluates one list of side questions. The target is either `FitRows indices` (a subset of the fit set, scored with cross-fitted combiners) or `HeldOut dataset` (other examples, scored with the full-fit combiners). On first sight of a list (key the cache by the list's JSON), it validates the list with `validateSideQuestions`, runs a *probe pass* over the whole fit set with the side questions set on the decision node and no combiner, reads each example's field evidence and side yes-probabilities from the replies, and calls `fitField` per field with the shared folds, the configured penalty and class weighting, and the student's cuts as `targetCuts` for a Score. With an empty list it uses the baseline evidence and skips the probe. To score `FitRows`, it groups the requested rows by fold and runs one pass per fold with that fold's combiners installed; to score `HeldOut`, it runs one pass with the full combiners. In both cases a field with a combiner has its Noul threshold or Choice weights cleared, per the Decision Log. It returns `Nothing` if the session stops, otherwise:

```haskell
data ListEvaluation = ListEvaluation
  { questions :: ![SideQuestion]
  , fits :: !(Map Text FieldFit)
  , sideWeights :: ![Double]        -- per question, the largest absolute weight any field gives it
  , scores :: ![Double]             -- per example, in the order requested
  , rows :: ![ExampleRow]
  , candidates :: ![CandidateId]
  }
data ExampleRow = ExampleRow {item :: !Value, fields :: ![FieldRow], sideAnswers :: ![(Text, Double)], score :: !Double}
data FieldRow = FieldRow {outputField :: !Text, correctAnswer :: !Value, readerAnswer :: !Value, finalAnswer :: !Value}
```

`item` is the node's `inputs` object. `correctAnswer` is the best answer by the table (a boolean, a label, or a level number). `readerAnswer` and `finalAnswer` are the model's own answer and the combined answer in a compact form: for a Noul the yes-probability rounded to three decimals; for a Choice an object of label probabilities rounded to three decimals; for a Score the expected level rounded to two decimals. These rows exist for the reflection model in plan 74; this plan only tests that they are filled correctly.

Add the fixture module `shikumi-testing/src/Shikumi/Testing/SideQuestionFixtures.hs`. It reuses `Ticket` and `Assessment` from `Shikumi.Testing.DecisionFixtures` and exports: a generator of labelled examples from a seed (the ticket text encodes the hidden facts, as `ReAnchorSpec` encodes a number in the ticket); a judgment-only stub responder, built on the side-question responder plan 71 added to `Shikumi.Testing.SystemOne`, that answers `urgent` with an uninformative probability near 0.5, answers a side question named `mentions_outage` with 0.9 when the hidden label is yes and 0.1 otherwise in nine cases out of ten, and answers any other side question pseudo-randomly from the ticket text; a second responder for the "wrong cut-off" case, whose `urgent` probability is 0.35 for yes examples and 0.15 for no examples; and a third that is simply right.

Add `shikumi-optimize/test/SideQuestionsSpec.hs`, registered in `test/Main.hs` and the Cabal `other-modules`. For this milestone it asserts, with the planted responder and the two questions `mentions_outage` and `noise`: the answer-score table equals the 0/1 table implied by the labels; the fitted side weight for `mentions_outage` is positive and for `noise` is exactly zero; cross-fitted scores on the fit set average above 0.8 while the baseline averages near 0.5; every `ExampleRow` has the ticket's inputs, a `correctAnswer` equal to the label, and two side answers; and calling `evaluateList` a second time with the same arguments leaves the stub's call counter unchanged.

### Milestone 2: selection, the returned program and the report

Create `shikumi-optimize/src/Shikumi/Optimize/SideQuestions.hs`, expose it, and re-export it from `shikumi-optimize/src/Shikumi/Optimize.hs` as the other optimizers are. It defines the configuration, with fields that plan 74 will use already present and ignored here:

```haskell
data SideQuestionsConfig i o = SideQuestionsConfig
  { checkSet :: !(Maybe (Dataset i o))     -- held-out examples for the final comparison
  , validation :: !(Maybe (Dataset i o))   -- plan 74: examples for the search
  , checkFraction :: !Double               -- plan 74: share of validation held out as the check set; default 0.5
  , maxQuestions :: !(Maybe Int)           -- Nothing means 10 for one decision field, 15 for several
  , maxProposals :: !Int                   -- plan 74; default 3
  , reflectionBatch :: !Int                -- plan 74; default 60
  , penalty :: !(Maybe Double)             -- Nothing chooses per field by cross-fitting
  , classWeight :: !ClassWeight
  , foldCount :: !Int                      -- default 5
  , datasetMetric :: !(Maybe ([(o, o)] -> Double)) -- (expected, predicted) pairs; replaces the mean of the metric in the final comparison
  }
```

`fitSideQuestionsWith config questions session train metric student` works as follows. The check set is `checkSet` when given, otherwise `validation` when given, otherwise one third of the training examples chosen by a shuffle seeded with the session's `deterministicSeed`; the rest of the training examples are the fit set. An empty check set is a `ValidationFailure`. A list longer than the effective `maxQuestions` is a `ValidationFailure`. It builds the engine on the fit set, evaluates the list once to obtain the fits, and then calls the engine's `selectAndBuild`, which plan 74 also calls.

`selectAndBuild engine questions check` decides, per decision field, between `StudentAnswer`, `ReanchorOnly` (available when `reanchorSetting` returned a setting) and `WithSideQuestions` (available when the list is non-empty and the field's combiner gives some question an absolute weight above `1e-6`). An *assignment* gives each field one option. The program for an assignment is the student with: the side questions set when any field uses them; each such field's combiner installed and its Noul threshold or Choice weights cleared; each recalibrated field's setting installed. The score of an assignment is the mean metric score of its program over the check set, or `datasetMetric` applied to the expected and predicted outputs when configured (collect the outputs inside the pass's run function). Every such pass goes through replay, so after the student and the probe have each run once on the check set, the passes consume candidate slots but no operations.

Selection is greedy. Start with every field at `StudentAnswer`. For at most two rounds, visit the fields in declaration order and, for each, try the other available options in the order student, recalibrated, side questions; switch only when the assignment's score exceeds the current score by more than `1e-12`. Stop when a round changes nothing. Ties therefore keep the simpler option.

Then build what is returned. If no field chose `WithSideQuestions`, the program is the student with the recalibrated settings. Otherwise keep only the questions to which some chosen combiner gives an absolute weight above `1e-6`, shrink the combiners with `keepSideQuestions`, and build the program. If any question was dropped, run this final program over the check set (its request is new, so this consumes one operation per check example) and take that as its score. If the final program's score does not exceed the student's by more than `1e-12`, or the session stops during this pass, fall back to the best assignment that uses no side questions, whose score is already known, and to the student if that does not beat the student either. Call `setSelection` with a one-line description of the rule and `setSelectedCandidate` with the pass that scored the returned program.

The report:

```haskell
data FieldOption = StudentAnswer | ReanchorOnly | WithSideQuestions
data CheckScores = CheckScores
  { checkExamples :: !Int, studentScore :: !Double, reanchorOnlyScore :: !(Maybe Double), sideQuestionsScore :: !(Maybe Double)
  , selectedScore :: !Double, metricName :: !Text }
data SideQuestionsReport = SideQuestionsReport
  { chosen :: !(Map Text FieldOption)
  , check :: !CheckScores
  , questions :: ![SideQuestion]              -- what the returned program asks
  , weights :: !(Map Text [Double])           -- per field that uses side questions, in the order of questions
  , reanchored :: !(Map Text DecisionSetting)
  , penalties :: !(Map Text Double)
  , decisionCalls :: !Int                     -- distinct requests sent, from replayStoreSize
  , stoppedEarly :: !Bool
  , acceptedLists :: !Int, searchScores :: ![Double], proposerCalls :: !Int  -- plan 74; 0, [] and 0 here
  }
```

`reanchorOnly` and `sideQuestions` in `CheckScores` score the assignments that give every field that option where it is available and the student's answer elsewhere; they are `Nothing` when no field has the option. `selected` is the returned program's score. Give the report a `ToJSON` instance. `fitSideQuestions config questions` wraps the function as a `ConfiguredOptimizer` and discards the report.

State in the module's Haddock how to size the session: a run needs about `1 + A + (k + 2) + 4 * F + 4` candidate slots, where `A` is the total number of possible answers across decision fields, `k` the fold count and `F` the number of decision fields, and about `2 * (fit + check) + check` operations for a single-node program; recommend `candidateLimit` of at least 500.

Extend `SideQuestionsSpec` with the three outcomes from Purpose, each checked on a fresh set of test examples the optimizer never saw: the planted case returns `WithSideQuestions` for `urgent`, a returned question list of exactly `mentions_outage`, `selected` greater than `student`, and test accuracy above 0.8; the wrong-cut-off case returns `ReanchorOnly`, a returned program with no side questions and a threshold between 0.15 and 0.35; the already-right case returns a program whose `foldParams` equal the student's. Add a case with the three-field `Assessment` record in which only one field is helped, asserting the other fields stay at `StudentAnswer`; a case configured with a `datasetMetric`; and the planted case again with a generative stub that replies with JSON evidence (see `evidenceJSONResponse` in `shikumi-testing/src/Shikumi/Testing/Response.hs` and its use in `ReAnchorSpec`).

### Milestone 3: refusals, budgets, persistence and records

Add tests for the edges. A program with two decision nodes, and a program whose decision node is wrapped in a combinator that samples it several times, each fail with `ValidationFailure` and the stub's call counter stays at zero or at the baseline pass respectively. With an `operationLimit` too small to finish the probe, the optimizer returns the student unchanged with `stoppedEarly` true and does not throw. With a `candidateLimit` of zero it returns the student. The returned planted program, saved with the functions in `shikumi-compile/src/Shikumi/Compile/Serialize.hs` and loaded onto the student, produces the same outputs on the test examples.

Amend ADR-5 (`docs/adr/0005-own-optimizer-admission-and-diagnostic-reports-in-search-sessions.md`) with a paragraph describing this optimizer's use of the session: replay above admission for every pass; answer fixing with local synthetic evidence that never reaches a provider or cache; one decision node run once per example; the returned program measured on held-out examples before return; fallback to the student on a budget stop. Extend the side-questions ADR with the selection rule and the clearing of thresholds and weights under a combiner. Advance both timestamps, record the changes with `okf log add` as `agents/skills/exec-plan/ADR.md` describes, and run `just check-adr`.


## Concrete Steps

From the repository root, inside the development shell:

```bash
nix develop .#ghc9124
cabal build shikumi-testing shikumi-optimize
cabal test shikumi-optimize --test-options='-p SideQuestions'
```

Expected shape after milestone 2:

```text
  SideQuestions
    engine: planted question earns weight, noise earns zero:   OK
    engine: repeated evaluation makes no new call:              OK
    planted task returns the helpful question only:             OK
    wrong cut-off returns a recalibrated program:               OK
    already right returns the student:                          OK
    several outputs choose independently:                       OK
    generative evidence:                                        OK
```

Before finishing:

```bash
cabal test all
just check-haddock shikumi-optimize shikumi-testing
just check-adr
```

`cabal test all` skips the Redis backend test when no Redis socket is reachable; that is expected.


## Validation and Acceptance

The plan is accepted when the tests named in the three milestones pass, and in particular when: the planted program's accuracy on unseen test examples exceeds 0.8 against a student near 0.5; the returned program's `Params` hold exactly one side question; the report's `selected` equals the score obtained by independently evaluating the returned program on the check set; the stub's call counter after the planted run equals the report's `decisionCalls`; the refusal cases spend nothing; and the budget cases return the student. `ReAnchorSpec` must still pass, since the replay module it shares gained an accessor. `just check-adr` passes.


## Idempotence and Recovery

All work is additive: new modules, one new accessor, new tests and fixtures. Any step can be repeated. If the prerequisites are missing (the `Shikumi.Decision.Side` module, `responseEvidence`, `evidenceResponse`, or the `Fit` module), stop rather than stubbing them here. If a fixture test is flaky, the fixture is not deterministic: every pseudo-random value must be a pure function of the ticket text or the seed.


## Interfaces and Dependencies

No new package dependency. Prerequisites: all of `docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md` and all of `docs/plans/72-fit-sparse-combiners-from-metric-scores.md`. The parent is `docs/masterplans/13-optimize-decision-programs-with-side-questions.md`.

Interfaces that must exist when this plan is complete; plan 74 consumes the engine:

```haskell
-- shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Engine.hs
data Engine es i o
data EngineOptions = EngineOptions {penalty :: !(Maybe Double), classWeight :: !ClassWeight, foldCount :: !Int}
data EvaluationSet i o = FitRows ![Int] | HeldOut !(Dataset i o)
newEngine :: (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es) => EngineOptions -> SearchSession es -> Metric o -> Program i o -> Dataset i o -> Eff es (Maybe (Engine es i o))
evaluateList :: (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es) => Engine es i o -> [SideQuestion] -> EvaluationSet i o -> Eff es (Maybe ListEvaluation)
selectAndBuild :: (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es) => Engine es i o -> Maybe ([(o, o)] -> Double) -> [SideQuestion] -> Dataset i o -> Eff es (CompiledProgram i o, SideQuestionsReport)
engineDecisionFields :: Engine es i o -> [Judgment]
engineTaskState :: Engine es i o -> Value     -- the instructions and input_fields of the decision request

-- shikumi-optimize/src/Shikumi/Optimize/SideQuestions.hs
data SideQuestionsConfig i o = SideQuestionsConfig {..}
defaultSideQuestionsConfig :: SideQuestionsConfig i o
data SideQuestionsReport = SideQuestionsReport {..}
fitSideQuestionsWith :: (LLM :> es, Concurrent :> es, Error ShikumiError :> es, Time :> es, Prim :> es) => SideQuestionsConfig i o -> [SideQuestion] -> SearchSession es -> Dataset i o -> Metric o -> Program i o -> Eff es (CompiledProgram i o, SideQuestionsReport)
fitSideQuestions :: SideQuestionsConfig i o -> [SideQuestion] -> ConfiguredOptimizer i o

-- shikumi-optimize/src/Shikumi/Optimize/ReAnchor/Replay.hs
replayStoreSize :: (Prim :> es) => ReplayStore -> Eff es Int

-- shikumi-testing/src/Shikumi/Testing/SideQuestionFixtures.hs
-- labelled example generator and the three stub responders described in milestone 1
```

`SideQuestionsReport` lives in the engine module if `selectAndBuild` needs it there to avoid an import cycle, and is re-exported from the public module.
