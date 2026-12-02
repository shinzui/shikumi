---
title: "Side-question optimization"
type: Capability
description: "Find or fit yes/no side questions for a decision node, fit sparse combiners from metric scores, and keep them only for outputs where they beat the student and a recalibrated student on held-out examples."
generated:
  by: agent:anthropic/claude-opus-5-5
  at: "2026-12-02T12:00:00Z"
capabilityId: CAP-49
provider: mori://shinzui/shikumi
status: shipped
stability: experimental
since: "0.5.0.0"
packages:
  - shikumi-optimize
interface:
  - Shikumi.Optimize.SideQuestions
  - Shikumi.Optimize.SideQuestions.Engine
  - Shikumi.Optimize.SideQuestions.Fit
  - Shikumi.Optimize.SideQuestions.Regression
requires:
  - CAP-41
  - CAP-40
  - CAP-48
evidence:
  - kind: test
    resource: shikumi-optimize/test/SideQuestionsSpec.hs
    proves: A planted helpful question is kept and a noise question dropped, a wrong cut-off is fixed by recalibration alone, an already-right student is returned unchanged, several outputs and dataset metrics are supported, refusals spend nothing, budget stops return a valid program, and the result survives save and load.
  - kind: test
    resource: shikumi-optimize/test/SideQuestionsSearchSpec.hs
    proves: The reflection search finds the helpful question across proposals on its own pinned model, counts and skips undecodable replies, equals the fixed-list optimizer when it makes no proposals, and stops cleanly when the budget ends mid-run.
  - kind: test
    resource: shikumi-optimize/test/SideRegressionSpec.hs
    proves: The penalized regressions recover planted weights and zero out noise features.
  - kind: test
    resource: shikumi-optimize/test/SideFitSpec.hs
    proves: Combiners of the three kinds are fitted from metric scores, with the penalty chosen by cross-fitting and the one-standard-error rule.
  - kind: guide
    resource: docs/user/decisions-and-calibration.md
    proves: Documents when side questions help, the configuration and report, session sizing and the limits.
  - kind: example
    resource: shikumi-jitsurei/app/SideQuestions.hs
    proves: An offline run raises held-out urgency accuracy from about 0.46 to about 0.88 by keeping one proposed question.
---

# Side-question optimization

`findSideQuestionsWith` shows a reflection model the examples a decision program
gets wrong and asks it for yes/no side questions the decision model can answer in
the same request. Each proposed list is measured on search examples; the best
goes through the same fit-and-select engine as `fitSideQuestionsWith`, which
takes a fixed list instead. The reflection calls can go to their own model
through [CAP-48 scoped model pinning](scoped-model-pinning.md).

The engine scores every possible answer of each decision output with the user's
metric and fits a sparse combiner per output, choosing the penalty by cross-fitting
and the one-standard-error rule. On held-out check examples it then chooses per
output between the student's answer, a recalibrated answer
([CAP-41](reanchor-decision-calibration.md)) and the combined answer. A change
must raise the check score. Unused questions are dropped. The returned program
stores questions, combiners and [CAP-40](persistent-decision-settings.md)
settings in its `Params`. All passes share run-local replay inside the search
session, so repeated requests cost no operations. The decision is
[ADR-19](../adr/0019-ask-side-questions-in-the-decision-request-and-combine-locally.md).

## Limits

- The program must have exactly one node with probability-backed decision outputs,
  all of its outputs must be such fields, and it must run once per example.
- Side questions are yes/no only. The metric's score is the only feedback the
  reflection model sees, and proposed text is treated as untrusted input.
- Held-out selection is empirical evidence, not a guarantee on unseen inputs;
  small check sets make the choice noisy.
- When the budget runs out the result is the best program measured so far, or the
  student.
