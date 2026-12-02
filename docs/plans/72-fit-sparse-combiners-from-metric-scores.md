---
id: 72
slug: fit-sparse-combiners-from-metric-scores
title: "Fit sparse combiners from metric scores"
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
      at: 2026-12-02T05:50:07Z
      mode: "implement"
      note: "implement the sparse combiner fitting code"
---

# Fit sparse combiners from metric scores

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Shikumi decision programs can ask extra yes/no questions, called *side questions*, alongside their real questions, and blend the answers into a real output through a weighted formula called a *combiner*. Someone still has to choose the weights. This plan adds the pure numeric code that does so: given, for a set of training examples, the model's evidence for an output, the model's answers to the side questions, and a table saying how well each possible answer would have scored, it returns the combiner that best reproduces the high-scoring answers while giving unhelpful side questions a weight of exactly zero.

Nothing here calls a model. The result is visible through tests on synthetic data: a planted side question that predicts the right answer earns a positive weight, a random side question earns exactly zero, held-out accuracy rises from chance to above 0.8, and every regression's solution is checked against the mathematical conditions that define the optimum.

The optimizer that feeds this code real evidence is a separate plan, `docs/plans/73-fit-and-select-side-questions-against-a-metric.md`. It is not needed to implement or verify this one.


## Progress

- [x] Milestone 1: `Shikumi.Optimize.SideQuestions.Regression` solves the weighted L1-penalized least squares, two-class logistic and many-class logistic problems, and its tests verify each solution against the optimality conditions on fixed synthetic data. (2026-12-01: `cabal test shikumi-optimize -p SideRegression` passes 12 cases in 0.5 s; every gap is below `1e-5` at three penalties per solver.)
- [x] Milestone 2: `Shikumi.Optimize.SideQuestions.Fit` turns answer scores into targets, fits a combiner per decision kind, cross-fits, chooses the penalty, and fits Score knots; the planted-question tests pass for Noul, Choice and Score. (2026-12-01: `cabal test shikumi-optimize -p SideFit` passes; cross-fitted accuracy exceeds 0.8 on the planted yes/no and choice problems, a noise question's weight is exactly `0.0` at C = 0.1, and knots raise the score problem's mean table score.)
- [x] Milestone 3: `reanchorSetting` converts a fit with no side questions into a decision setting for each kind, every returned setting passes `validateSetting`, and the ADR records the solver choice. (2026-12-02: the four recalibration cases pass, including a threshold within 0.05 of 0.3 and a recalibrated Score that beats the default cuts; ADR-19 records the solvers; `cabal test shikumi-optimize` passes 167 in 1.7 s; `just check-adr` and `just check-haddock shikumi-optimize` pass.)


## Surprises & Discoveries

- 2026-12-01: With the penalty chosen by cross-fitting on strongly planted synthetic problems (a side question right nine times in ten), the loss keeps falling as the penalty weakens, the grid picks C = 3, and a random side question keeps a small nonzero weight (for example -1.30 against +6.14 for the planted one). That is correct L1 behaviour for the data, not a solver defect: the optimality gap is below `1e-5`. The exact-zero property holds at a moderate penalty (C = 0.1). The planted tests therefore check the cross-fitted fit for accuracy and a dominant planted weight, and check exact zeros at C = 0.1. Consequence for `docs/plans/73-fit-and-select-side-questions-against-a-metric.md`: a noise question may survive the cross-fitted penalty with a small weight; the held-out comparison, not the zero weight, is what keeps it from hurting.
- 2026-12-01: The first test generator derived each draw's seed linearly from the example index and slot and used one LCG step, so streams from nearby seeds were linearly related and the "random" side question was a function of the label. The tests now hash seeds through the SplitMix64 finalizer.
- 2026-12-01: Block coordinate descent for the many-class problem needs about 100 sweeps at C = 3 or 10, so one choice fit on 200 rows takes about 80 ms and a full cross-fitted penalty search about 1.5 s. Per-sweep costs were cut by covariance updates (a d-by-d Gram matrix per Newton step) and by line-search trials that move only the changed class's predictor.


## Decision Log

- Decision: Solve both logistic problems by damped Newton steps whose quadratic models are minimized by the lasso's coordinate descent (the glmnet method), instead of proximal gradient descent.
  Rationale: The plan names this method as the fallback if proximal gradient misses the gap tolerance. Choosing it from the start costs no extra code (the weighted lasso is shared by all three solvers), converges in tens of steps rather than thousands, and soft-thresholding yields exact zeros. Each Newton step is accepted only after an Armijo backtracking test on the true objective, so the objective never rises. A multinomial step updates one class at a time with the exact Hessian of that class's block.
  Date: 2026-12-01

- Decision: `FieldFit`'s penalty field is named `chosenPenalty`, not `penalty`.
  Rationale: `FitOptions` also has a `penalty` field; with both in one module every `defaultFitOptions {penalty = ...}` update is an ambiguous record update, which GHC warns will stop compiling. The master plan's Integration Points and `docs/plans/73-fit-and-select-side-questions-against-a-metric.md` were updated in the same change.
  Date: 2026-12-01

- Decision: Core's `Shikumi.Decision.Side` exports `applyKnots`, which the knot search calls.
  Rationale: The knot search must map values exactly as the runtime does; exporting the existing function is the way to reuse it rather than restating it.
  Date: 2026-12-01

- Decision: The planted tests assert exact zero weights at a fixed moderate penalty (C = 0.1), and with the cross-fitted penalty assert cross-fitted accuracy and that the noise weight is under a third of the planted weight.
  Rationale: See Surprises & Discoveries: the cross-fitted penalty legitimately keeps a small noise weight on these data. The acceptance criterion "a noise column's weight is exactly `0.0`" is met where it is a property of the solver.
  Date: 2026-12-01

- Decision: `reanchorSetting` fits at the supplied penalty when one is given and at C = 1 otherwise, and forces Score cuts strictly inside the range in two passes (forward for increase, backward for the upper bound).
  Rationale: The reference uses the configured penalty for its side-free fit; with none it is 1. A single forward nudge can push the last cut past `levels - 1` when several cuts pile up at the top.
  Date: 2026-12-01

- Decision: Choose the penalty by the one-standard-error rule (the smallest C whose cross-fitted loss is within one standard error of the lowest), not by the lowest loss.
  Rationale: Found while implementing `docs/plans/73-fit-and-select-side-questions-against-a-metric.md`: at the lowest-loss penalty a noise question kept a weight of about 0.9 on that plan's planted fixture, so the returned program asked it. This is glmnet's `lambda.1se` rule; standard errors use Kish's effective sample size of the weighted target rows. The planted tests in this plan still pass.
  Date: 2026-12-02

- Decision: `optimalityGap` takes a `Problem` value (`LassoProblem`, `LogisticProblem`, `MultinomialProblem`) and the fitted predictors.
  Rationale: The plan does not fix its signature; one function over a closed sum keeps the three objectives' conditions side by side.
  Date: 2026-12-01

- Decision: Implement the solvers in Haskell over plain lists or unboxed vectors, with no new package dependency.
  Rationale: The problems have at most a few hundred rows and about sixteen columns. A numeric dependency (BLAS, or a Python bridge to scikit-learn) would burden every user of `shikumi-optimize` for a few hundred lines of code whose correctness can be checked directly.
  Date: 2026-12-01

- Decision: Leave the intercept unpenalized in all three regressions, and do not standardize features.
  Rationale: The reference uses scikit-learn's `liblinear` solver, which penalizes the intercept as a side effect of its formulation. An unpenalized intercept is the textbook objective and has clean optimality conditions to test. Features are not standardized because the reference does not standardize them and the penalty grid is tuned to these feature scales. Fitted weights therefore differ numerically from the reference; the behavioural tests are the contract.
  Date: 2026-12-01

- Decision: One fold assignment is shared by every output of a program, supplied by the caller, rather than one assignment per output.
  Rationale: The caller scores cross-fitted predictions by running the program once per fold. With a separate assignment per output, an example's outputs would come from different folds and the number of distinct programs would grow multiplicatively.
  Date: 2026-12-01


## Outcomes & Retrospective

Completed 2026-12-02. `Shikumi.Optimize.SideQuestions.Regression` and `Shikumi.Optimize.SideQuestions.Fit` exist with the interfaces in Interfaces and Dependencies (with `FieldFit`'s field renamed to `chosenPenalty`, plus `penaltyGrid` and `defaultFitOptions`). All three solvers meet the first-order optimality conditions to `1e-5`; fitting reuses core's feature rules, `applyCombiner` and `applyKnots`; no package dependency was added.

The main lesson is about the contract rather than the code: "useless questions get exactly zero weight" is a property of the solver at an adequate penalty, but the cross-fitted penalty choice may legitimately keep a weak noise weight when the planted signal is strong. EP-73's held-out comparison is the guard against such a question hurting the returned program.

No friction entries were recorded under this plan.


## Context and Orientation

This repository is a Haskell framework for typed language-model programs, built as a multi-package Cabal project. This plan works in `shikumi-optimize` (the optimizers) and reads types from the core package `shikumi`. Build inside the development shell; the system compiler is the wrong version.

The vocabulary, defined from scratch:

A *decision* is a program output that is a yes/no judgment (`Noul`), a choice among declared labels (`Choice`) or a rating on 2 to 10 ordered levels (`Score`). A `Judgment`, defined in `shikumi/src/Shikumi/Decision.hs`, describes one such question; its `judgmentKind` is `JudgeBoolean _ _`, `JudgeChoice [(label, _)]` or `JudgeOrdered [level]`. The model's reply to one question is *evidence*: `FieldNoul (NoulEvidence pTrue)`, `FieldChoice (ChoiceEvidence probabilitiesByLabel _)` or `FieldScore (ScoreEvidence levelProbabilities _)`, the constructors of `FieldEvidence` in the same file.

A *decision setting*, defined in `shikumi/src/Shikumi/Decision/Setting.hs`, is the local number that turns evidence into an answer: `NoulSetting { threshold }` (answer yes when the probability is at least the threshold, default 0.5), `ScoreSetting { cuts }` (the level is the number of cut points at or below the expected level index; the defaults are 0.5, 1.5, and so on), `ChoiceSetting { weights }` (pick the label with the largest probability times weight, default weight one). `validateSetting` checks one against a judgment: a threshold in `[0,1]`; exactly `levels - 1` cuts, each strictly inside `(0, levels - 1)` and strictly increasing; non-negative weights naming declared labels.

A *combiner* and its inputs are defined in the core module `shikumi/src/Shikumi/Decision/Side.hs`, which `docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md` creates in its first milestone. That milestone must be accepted before this plan starts. The parts used here are:

```haskell
data Combiner
  = NoulCombiner {originalWeight :: !Double, sideWeights :: ![Double], intercept :: !Double}
  | ChoiceCombiner {rows :: ![ChoiceRow]}
  | ScoreCombiner {originalWeight :: !Double, sideWeights :: ![Double], intercept :: !Double, knots :: ![(Double, Double)]}
data ChoiceRow = ChoiceRow {label :: !Text, originalWeights :: ![Double], sideWeights :: ![Double], intercept :: !Double}
data Corrected = CorrectedNoul !Double | CorrectedChoice ![(Text, Double)] | CorrectedScore !Double
featureEpsilon :: Double                                              -- 1e-4
originalFeatures :: Judgment -> FieldEvidence -> Either Text [Double]
identityCombiner :: Judgment -> Int -> Combiner
applyCombiner :: Judgment -> Combiner -> FieldEvidence -> [Double] -> Either Text Corrected
```

`originalFeatures` gives the numbers a combiner multiplies by its original weights: for a Noul, the log-odds of the clipped yes-probability; for a Choice, the log of each label's clipped probability in declared order; for a Score, the expected level index. The *side features* are the side questions' yes-probabilities, one per question. A *feature row* is the original features followed by the side features. `applyCombiner` computes, for a Noul, the logistic function of the weighted sum plus intercept; for a Choice, one weighted sum per label passed through softmax (exponentiate and normalize); for a Score, the weighted sum clipped to the level range and then mapped through the knots, a piecewise-linear relabelling of the axis. This plan must call `originalFeatures` and `applyCombiner` rather than restate those formulas, so that fitting and running can never disagree.

An *answer-score table* has one row per example and one column per possible answer: two columns for a Noul, in the order "no" then "yes"; one per label for a Choice in declared order; one per level for a Score. Entry `[i][a]` is the user's metric score if example `i` were given answer `a`. Building the table is the caller's job.

*L1 penalty* means adding the sum of the absolute values of the weights to the quantity being minimized. Its useful property is that it drives weak weights to exactly zero, which is how useless side questions are identified. *Cross-fitting* means splitting the examples into groups called *folds*, fitting on all folds but one, and predicting the held-out fold with that fit, so every example gets a prediction from a model that never saw it.

Existing neighbours worth reading for style: `shikumi-optimize/src/Shikumi/Optimize/ReAnchor/Fit.hs` (pure, deterministic candidate generation with a hand-rolled seeded shuffle) and its tests in `shikumi-optimize/test/ReAnchorSpec.hs`.

Relevant ADRs: [ADR-15](../adr/0015-derive-decision-answers-from-probability-evidence.md) fixes the evidence and setting vocabulary used above. The ADR for side questions is created by the plan at `docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md` (look for the record titled about asking side questions in `docs/adr/index.md`); this plan appends the solver decision to it. No other ADR is relevant, and no cross-repository ADR applies.

The algorithms follow the MIT-licensed DSPy package `mori://cmpnd-ai/dspy-side-questions` (not in the local Mori registry; artifact-level URIs pending; project-relative paths `src/dspy_side_questions/combiner.py` and `fitting.py`). Every rule needed is restated here.


## Plan of Work

### Milestone 1: three small solvers

Create `shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Regression.hs` and add it to `exposed-modules` in `shikumi-optimize/shikumi-optimize.cabal`. Inputs are a list of feature rows, a target per row and a non-negative weight per row. Each solver returns the weights and an intercept. All three are deterministic and bounded.

Least squares with an L1 penalty (`lasso`). Minimize, over weights `b` and intercept `c`, the quantity `(1 / (2 W)) * sum_i w_i * (y_i - c - x_i . b)^2 + alpha * sum_j |b_j|`, where `W` is the sum of the row weights. Solve by coordinate descent: subtract the weighted mean from each column and from the targets, then repeatedly update one weight at a time to `softThreshold rho_j alpha / v_j`, where `v_j` is the weighted mean of the squared column, `rho_j` is the weighted mean of the column times the residual computed without that column's contribution, and `softThreshold x t` is `sign x * max 0 (|x| - t)`. A column with zero variance gets weight zero. Stop when the largest change in a sweep is below `1e-9` or after 10,000 sweeps. The intercept is the weighted target mean minus the weighted column means dotted with the weights.

Two-class logistic regression with an L1 penalty (`l1Logistic`). With targets `s_i` of plus or minus one, minimize `sum_j |b_j| + C * sum_i w_i * log (1 + exp (-s_i * (c + x_i . b)))`. Solve by proximal gradient descent with backtracking: compute the gradient of the second term, take a step of size `t` against it, apply `softThreshold` with threshold `t` to the weights only (not the intercept), and halve `t` until the objective's smooth part satisfies the standard sufficient-decrease test; begin each iteration from the last accepted `t` doubled. Stop when the largest parameter change is below `1e-8` or after 5,000 iterations. Compute `log (1 + exp z)` in a way that does not overflow for large `|z|`.

Many-class logistic regression with an L1 penalty (`l1Multinomial`). One weight vector and intercept per class; minimize the sum of absolute weights plus `C` times the weighted sum of `-log` of the softmax probability of each row's class. Same proximal gradient method.

Export a helper for tests, `optimalityGap`, that returns the largest violation of the first-order optimality conditions for a proposed solution: for a nonzero weight the gradient of the smooth part must equal minus the penalty times the weight's sign; for a zero weight its absolute value must not exceed the penalty; the intercept's gradient must be zero.

Add `shikumi-optimize/test/SideRegressionSpec.hs`, register it in `shikumi-optimize/test/Main.hs` and the test suite's `other-modules`. Generate data with a small deterministic pseudo-random generator written in the test (as `ReAnchor/Fit.hs` does), not with a random library. For each solver assert: `optimalityGap` is below `1e-5` on two or three fixed problems across penalties; a huge penalty (tiny `C`, or large `alpha`) yields all-zero weights and the intercept that reproduces the weighted base rate; a column unrelated to the target gets weight exactly `0.0` at a moderate penalty while a predictive column does not; and zero-weight rows do not affect the answer.

### Milestone 2: targets, fitting, cross-fitting, penalty, knots

Create `shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Fit.hs` and expose it.

`metricTargets kind table` converts an answer-score table into regression rows `(exampleIndex, target, weight)`. For a Noul or a Choice, an example contributes one row for every answer whose score exceeds that example's worst score by more than `1e-12`, with that answer's index as the target and the excess as the weight. For a Score, an example whose best and worst scores differ by more than `1e-12` contributes one row whose target is the mean of the level indices tied for best (two scores are tied when they differ by at most `1e-8 + 1e-5 * |best|`) and whose weight is the difference. Examples whose answers all score the same contribute nothing. Finally divide all weights by their mean. A metric that gives 1 for the right label and 0 otherwise therefore yields exactly one row per example with weight one. `bestAnswers kind table` returns, per example, the first highest-scoring answer index for Noul and Choice and the tied mean for Score.

`assignFolds seed requested labels` returns `Nothing` when fewer than two folds are possible, otherwise a fold index per example: shuffle the indices with a generator seeded by `seed`, stable-sort them by label so each label is spread evenly, and assign positions round-robin over `min requested n` folds.

`fitCombiner options judgment evidence sides table` fits on all rows. Build each example's feature row from `originalFeatures` and its side probabilities, take the rows named by `metricTargets`, and: for a Noul, if the targets do not include both answers return `identityCombiner`, otherwise run `l1Logistic` and put the first weight in `originalWeight`, the rest in `sideWeights`; for a Choice, if fewer than two labels appear as targets return the identity, otherwise run `l1Multinomial` over the labels that appear and give every label that never appears zero weights and an intercept of `-1000`; for a Score, run `lasso` with `alpha = 1 / (C * rowCount)` against the real-valued targets. When `classWeight` is `BalancedClasses`, multiply each Noul or Choice row's weight by `rowCount / (classCount * rowsInItsClass)` first.

`fitField` is the entry point. Its options are:

```haskell
data ClassWeight = UniformClasses | BalancedClasses
data FitOptions = FitOptions
  { penalty :: !(Maybe Double)      -- C; Nothing chooses it by cross-fitting
  , classWeight :: !ClassWeight
  , folds :: !(Maybe [Int])         -- fold index per example, from assignFolds
  , targetCuts :: !(Maybe [Double]) -- Score only: the cuts answers will be read against
  }
data FoldFits = FoldFits {assignment :: ![Int], foldCombiners :: ![Combiner]}
data FieldFit = FieldFit {combiner :: !Combiner, chosenPenalty :: !Double, foldFits :: !(Maybe FoldFits)}
fitField :: FitOptions -> Judgment -> [FieldEvidence] -> [[Double]] -> [[Double]] -> Either Text FieldFit
```

It chooses the penalty, fits the full combiner, and, when folds are given, fits one combiner per fold on the other folds' examples. The penalty rule: a supplied `C` is used as is; with no folds or no side questions `C` is 1; otherwise each `C` in the grid 0.01, 0.03, 0.1, 0.3, 1, 3, 10 is scored by the cross-fitted loss and the lowest loss wins, comparing losses rounded to six decimals and preferring the smaller `C` on ties. The cross-fitted loss predicts every example with the combiner fitted without its fold and averages, over the `metricTargets` rows with their weights: for a Noul, the cross-entropy between target and predicted yes-probability clipped to `[featureEpsilon, 1 - featureEpsilon]`; for a Choice, minus the log of the predicted probability of the target label clipped below at `featureEpsilon`; for a Score, the squared difference.

For a Score with folds, fit knots last. Take the cross-fitted values (before any knots). The *target cuts* are the supplied `targetCuts`, or 0.5, 1.5, and so on. Define the quality of a list of fitted cuts as the mean, over examples, of the table entry for the level each example lands on, where the level is the number of target cuts at or below the value after mapping through knots built by pairing the fitted cuts with the target cuts. Search by coordinates: the candidate positions are the 49 quantiles of the values at evenly spaced probabilities from 0.01 to 0.99 (linear interpolation between order statistics), rounded to four decimals, together with the target cuts; starting from the target cuts, for up to three rounds, try moving each cut to every candidate strictly between its neighbours and keep a move only when quality rises by more than `1e-12`. If nothing moved the knots are empty; otherwise they are the fitted cuts paired with the target cuts. Put the same knots on the full combiner and on every fold combiner.

Add `shikumi-optimize/test/SideFitSpec.hs`. Build synthetic evidence with a deterministic generator. The central cases are *planted* problems: for a Noul, 200 examples with a true yes/no label, model yes-probabilities scattered around 0.5 regardless of the label, a first side question whose yes-probability is 0.9 when the label is yes and 0.1 otherwise in nine cases out of ten, and a second side question that is random; a 0/1 answer-score table. Assert that the fitted first side weight is positive, the second is exactly `0.0`, the chosen penalty is in the grid, and that predicting each example with its fold's combiner and thresholding at 0.5 is right for more than 80 percent of examples. Give the equivalent planted case for a three-label Choice and for a four-level Score scored by closeness to the true level, where a regression pulled toward the middle is shown to need knots. Also assert the `metricTargets` rules above by small hand-written tables, that a table with a single target class yields the identity combiner, and that every returned combiner passes core's `validateCombiner`.

### Milestone 3: recalibration without side questions

Add `reanchorSetting :: FitOptions -> Judgment -> [FieldEvidence] -> [[Double]] -> Either Text (Maybe DecisionSetting)` to the `Fit` module. It answers "what is the best plain decision setting for this output, with no side questions?" and returns `Nothing` when the fit says the model's answer should be reversed, which no setting can express.

For a Noul, fit the combiner with no side questions at `C = 1`. With slope `originalWeight` and bias `intercept`: a negative slope gives `Nothing`; a zero slope gives threshold 0 when the bias is non-negative and 1 otherwise; a positive slope gives threshold `1 / (1 + exp (bias / slope))`, the probability at which the fitted yes-probability crosses one half.

For a Score, fit the same way including knots. A negative slope gives `Nothing`. Otherwise, for each target cut find by bisection (60 halvings on `[0, levels - 1]`) the expected level index at which the combiner's output reaches that cut, using a level-probability vector that puts its mass on the two adjacent levels so its mean is the trial index; use 0 when the output already reaches the cut at index 0 and `levels - 1` when it never does. Then force the cuts strictly inside the range and strictly increasing by nudging with `1e-6`.

For a Choice, fit a restricted model: one shared positive scale on the log-probabilities plus one bias per label, minimizing the weighted `-log` softmax probability of the target labels plus `0.001` times the sum of squared biases, by gradient descent with backtracking from scale 1 and biases 0 (at most 2,000 iterations, tolerance `1e-8`). If there are no target rows or the scale ends at or below `1e-6`, return `Nothing`. Otherwise each label's weight is `exp (bias / scale)`, divided by the largest so the maximum weight is one.

Tests, in the same spec file: a Noul whose labels are best separated at probability 0.3 yields a threshold within 0.05 of 0.3; evidence that points the wrong way yields `Nothing`; a Choice where the model systematically under-rates one label yields a larger weight for that label than for the others; and every `Just` result passes `validateSetting` for its judgment.

Append to the side-questions ADR a short paragraph: combiners are fitted by solvers in this repository with an unpenalized intercept and unstandardized features, so weights are not expected to match scikit-learn's; record the change with `okf log add` and run `just check-adr`.


## Concrete Steps

From the repository root, inside the development shell:

```bash
nix develop .#ghc9124
cabal build shikumi-optimize
cabal test shikumi-optimize --test-options='-p SideRegression'
cabal test shikumi-optimize --test-options='-p SideFit'
```

Expected shape of the output after milestone 2:

```text
  SideFit
    metric targets: 0/1 metric gives one unit row per example:  OK
    noul: planted question earns weight, noise earns zero:      OK
    choice: planted question earns weight, noise earns zero:    OK
    score: knots recover the outer levels:                      OK
    ...
All N tests passed
```

Before finishing:

```bash
cabal test shikumi-optimize
just check-haddock shikumi-optimize
just check-adr
```


## Validation and Acceptance

Acceptance is the behaviour of the tests described in each milestone, and specifically: every solver's `optimalityGap` is below `1e-5` on the fixed problems; a noise column's weight is exactly `0.0` (compare with `==`, not a tolerance, because exact zeros are what lets the caller stop asking a question); the planted Noul case reaches more than 80 percent cross-fitted accuracy against a baseline near 50 percent; the Score case shows a strictly higher mean table score with knots than without; and every recalibrated setting is valid. The whole `shikumi-optimize` suite still passes and takes no noticeably longer than before: if a solver test takes more than a few seconds, the iteration cap or the data size is wrong.

If the proximal gradient method fails to reach the gap tolerance within its cap on the planted problems, that is a material discovery: record the evidence in Surprises & Discoveries and switch that solver to coordinate descent on a quadratic approximation (the method used by `glmnet`), keeping the same objective and tests.


## Idempotence and Recovery

All changes are new pure modules and new tests; repeating any step is harmless and nothing existing is modified apart from the Cabal module lists and the test `Main`. If the core module `Shikumi.Decision.Side` is missing or its names differ, stop: the prerequisite milestone is not accepted, and this plan must not define its own copy of the combiner type.


## Interfaces and Dependencies

No new package dependency; `shikumi-optimize` already depends on `shikumi`, `containers`, `vector` and `text`.

Prerequisite: milestone 1 of `docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md` (the `Shikumi.Decision.Side` module). The parent is `docs/masterplans/13-optimize-decision-programs-with-side-questions.md`.

Interfaces that must exist when this plan is complete, consumed by `docs/plans/73-fit-and-select-side-questions-against-a-metric.md`:

```haskell
-- shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Regression.hs
data Fitted = Fitted {weights :: ![Double], intercept :: !Double}
lasso :: Double -> [[Double]] -> [Double] -> [Double] -> Fitted
l1Logistic :: Double -> [[Double]] -> [Bool] -> [Double] -> Fitted
l1Multinomial :: Double -> Int -> [[Double]] -> [Int] -> [Double] -> [Fitted]

-- shikumi-optimize/src/Shikumi/Optimize/SideQuestions/Fit.hs
data ClassWeight = UniformClasses | BalancedClasses
data FitOptions = FitOptions {penalty :: !(Maybe Double), classWeight :: !ClassWeight, folds :: !(Maybe [Int]), targetCuts :: !(Maybe [Double])}
defaultFitOptions :: FitOptions
data FoldFits = FoldFits {assignment :: ![Int], foldCombiners :: ![Combiner]}
data FieldFit = FieldFit {combiner :: !Combiner, chosenPenalty :: !Double, foldFits :: !(Maybe FoldFits)}
metricTargets :: JudgmentKind -> [[Double]] -> [(Int, Double, Double)]
bestAnswers :: JudgmentKind -> [[Double]] -> [Double]
assignFolds :: Int -> Int -> [Double] -> Maybe [Int]
fitField :: FitOptions -> Judgment -> [FieldEvidence] -> [[Double]] -> [[Double]] -> Either Text FieldFit
reanchorSetting :: FitOptions -> Judgment -> [FieldEvidence] -> [[Double]] -> Either Text (Maybe DecisionSetting)
```

In `fitField` the three list arguments are, per example and in the same order: the output's evidence, the side questions' yes-probabilities, and the answer-score row.
