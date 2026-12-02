---
type: Architecture Decision Record
title: Ask side questions in the decision request and combine locally
description: Store yes/no side questions and per-field combiners in a decision node's Params, ask the questions in the node's one request so they enter request identity, and apply combiners locally after retrieval on every evidence route without exposing side answers in the typed output.
docId: ADR-19
status: Accepted
date: 2026-12-01
timestamp: 2026-12-02T12:00:00Z
generated:
  by: agent:anthropic/claude-opus-5-5
  at: 2026-12-01T23:59:00Z
---

# Ask side questions in the decision request and combine locally

## Context

[ADR-15](0015-derive-decision-answers-from-probability-evidence.md) derives every
decision answer locally from probability evidence and keeps decision settings as
serialized `Params` that never enter request identity. A judgment-only model
reads its input once and answers any number of declared questions against that
reading, so extra yes/no questions are cheap and their answers can correct a
poorly ranked output. A program's output record is a fixed Haskell type, so
extra questions cannot become output fields the way they do in DSPy's
`SideQuestions` optimizer (`mori://cmpnd-ai/dspy-side-questions`, artifact-level
URI pending). The initiative that introduced them is
[MasterPlan 13](../masterplans/13-optimize-decision-programs-with-side-questions.md).

## Decision

`Params` carries two more fields: `sideQuestions`, an ordered list of yes/no
`SideQuestion` values, and `combiners`, a map from output field name to a
`Combiner`. Both are written to JSON only when non-empty and default to empty
when absent, so documents saved earlier keep their bytes
([ADR-8](0008-restore-typed-structures-through-trusted-recipe-registries.md)).
The pure values, the feature rules and `applyCombiner` live in the leaf module
`Shikumi.Decision.Side`; fitting code elsewhere calls `originalFeatures` rather
than restating it.

Side questions are part of the request. The evidence request appends them,
after the output fields and in order, to the stamped answer schema (as ordinary
boolean or two-`const` yes/no properties, without the private marker), to the
evidence schema, to both prompt guides and to the evidence-field list. The
router needs no change because it reads whatever answer schema is stamped. Side
questions therefore enter the cache key and replay identity. TypeSafe's request
body keys questions by name, so their order is preserved in the stamped schema
but not observable on that wire.

Combiners are not part of the request. They are applied after the response is
retrieved, on the judgment-only and generative routes and for blocking and
streamed predictions alike, so a cached or recorded response yields a newly
combined answer with no new call. Decision settings apply on top of a corrected
answer through `deriveFieldCorrected`.

A corrected `Noul` reports the corrected probability; a corrected `Choice`
reports the corrected distribution and a confidence recomputed as
`clip ((max p - 1/n) / (1 - 1/n))`; a corrected `Score` keeps the model's level
probabilities and confidence and changes only its value and level, because a
score combiner produces a number, not a distribution. The typed output never
carries side answers; they remain in the raw response, in traces and available
through `Shikumi.Program.responseEvidence`.

Side question names must match `[a-z][a-z0-9_]{0,39}`, be unique and differ from
every output field; instructions must not be blank; a node asks at most 32
(`maxSideQuestions`). TypeSafe documents no per-request question limit, so the
bound is Shikumi's own. A combiner must name a probability-backed decision field
and carry one side weight per side question; side questions require at least
one such field. These are `ValidationFailure`s raised before any request and
rechecked at decode time, because decoding can be reached without request
preparation (replay, `parseResponseWithParams`).

Combiners are fitted in `shikumi-optimize` by solvers written in this
repository (`Shikumi.Optimize.SideQuestions.Regression`): a coordinate-descent
lasso for scores and damped Newton steps over the same coordinate descent for
the two- and many-class L1 logistic regressions. The intercept is unpenalized
and features are not standardized, so fitted weights are not expected to match
scikit-learn's `liblinear`, which penalizes the intercept; the contract is
behavioural (exact zero weights for unhelpful questions at an adequate penalty,
held-out improvement), checked against first-order optimality conditions. No
numeric library is a dependency. Fitting calls core's `originalFeatures`,
`applyCombiner` and `applyKnots` rather than restating them. When the penalty is
chosen by cross-fitting, the strongest penalty whose cross-fitted loss is within
one standard error of the lowest is used (glmnet's `lambda.1se`): the
lowest-loss penalty routinely leaves a weak weight on a question that is pure
noise.

The optimizer that fits a fixed list (`fitSideQuestionsWith`) chooses per output,
on held-out check examples, between the student's answer, a recalibrated answer
with no side questions and the combined answer, by greedy search in which a
change must raise the check score by more than `1e-12`, so ties keep the simpler
option. An output that uses a combiner has its yes/no threshold or choice
weights cleared, because those fits target the best answer directly; a score
keeps its cuts, which the combiner's knots map onto. Questions no chosen
combiner weights above `1e-6` are dropped, and the program is measured again
when any were.

The reflection search (`findSideQuestionsWith`) splits the examples into a fit
set, search examples and check examples with shuffles seeded by the session's
`deterministicSeed`. Each proposal's parent is the list with the highest mean
search score so far, the earliest on ties. Every cleaned, non-empty list that
differs from those already measured is evaluated on the search examples; a list
is never rejected for scoring below its parent. The list with the best mean
search score, then the fewest questions, then the earliest, goes through the
fixed-list selection, so the check examples are used once. Reflection calls may
go to their own model through `withModel`
([ADR-20](0020-pin-a-model-for-a-scope-beneath-ambient-routing.md)).

Proposed questions are untrusted input. Names are rewritten to the side-question
grammar and deduplicated, names equal to an output field are removed, text is
bounded, and at most the configured number of questions is kept, all before any
question is asked. A reply that fails to decode is counted as a proposer call and
skipped. The reflection model sees only training rows and the metric's score, not
check examples.

## Consequences

A node's side questions and combiners can be written by hand, loaded from a
saved program, or produced by an optimizer without any new persistence path.
Changing combiner weights is free against cached evidence; changing questions
costs a new request. Optimizers reuse `responseEvidence` to read side evidence
from either route and `Shikumi.Decision.Runtime.evidenceResponse` to build local
synthetic responses; ReAnchor reads its evidence through the same reader.

Side questions are always yes/no in this version. Choice or Score side questions
and exposing side answers in `o` are outside this decision.
