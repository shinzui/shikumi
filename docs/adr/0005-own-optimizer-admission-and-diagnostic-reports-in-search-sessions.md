---
type: Architecture Decision Record
title: Own optimizer admission and diagnostic reports in search sessions
description: Separate shared operation admission and candidate lifecycle from search algorithms and validation objective selection.
docId: ADR-5
status: Accepted
date: 2026-09-07
timestamp: 2026-12-02T12:00:00Z
generated:
  by: process:codex
  at: 2026-09-07T04:01:05Z
---

# Own optimizer admission and diagnostic reports in search sessions

## Context

Predicted node counts cannot enforce a hard ceiling around retries, critics, or
opaque embedded programs. Training feedback and selection evidence also serve
different purposes. A shared driver is needed by both parameter optimizers and
future structure search, without introducing a dependency on GEPA mutation logic.

## Decision

`Shikumi.Optimize.Execution` owns an explicit `SearchSession es`. Configured
optimizers quantify over the same effect row as their session. `runSearchSession`
returns the original typed error alongside a diagnostic report; `optimizeWith`
propagates infrastructure errors, with terminal metadata available to the observer.
Opaque legacy adapters receive run-level accounting and explicitly unavailable
candidate detail. Compiled parameter serialization remains independent of reports.

Atomically admit every Shikumi Complete/Stream before dispatch. Admitted failures
consume a slot. A session latch distinguishes its own admission stop from ordinary
caller BudgetExceeded errors, and prevents a caught denial from making a partial
candidate eligible. An exception-safe dispatch semaphore is independent of the
bounded candidate scheduler, so a recursive evaluator never holds a permit while
waiting for nested calls. Candidate examples run sequentially in isolated usage
and latency collectors. Per-dispatch collectors increment at admission, so failed
admitted calls count while calls cancelled waiting for a permit do not. Provider transport retries and dollars are different units.

Reserve opaque candidate identities before scheduling. Identities belong to one
session and execute once. Candidate and selection folds use creation order, even
when workers finish in reverse order. A seed determines parent scheduling, not live
model responses or which concurrent worker reaches the final dispatch slot first.
Serializing every operation across opaque callbacks would prevent barrier-dependent
workers from making progress, so physical dispatch order is not promised.

Reports own versioned metadata, declared objective policy, actual admission counts,
separate predicted work, indexed scalar scores, objective aggregates, frontier,
selection reason and terminal candidate states. Events contain no raw requests,
datasets, tool payloads or exception messages. CandidateEnded carries an explicit
completed, failed or incomplete state. Synchronous observer exceptions are counted
without changing scores; cancellation propagates with structured cleanup. Observers
are trusted callbacks and must not indefinitely block.

GEPA reflects only on bounded training evidence. A minibatch rejects proposals with no successful training execution;
it does not reject a candidate solely for a training-score regression, because
validation may rank it higher. Every validation position is required for eligibility.
Explicit empty validation is invalid; omission is labeled training-as-validation.
Caller callbacks are trusted code, not isolated by a security sandbox.

Named objectives declare units, direction, deterministic aggregation, missing-value
policy and optional bounds. Nonfinite/missing-required metrics fail candidates;
bounds exclude them before Pareto selection. Primary objective, ordered ties and
creation order choose one frontier member. Unscored baselines and partial validation
are never represented as completed winners. A budget stop retains an eligible
completed winner, otherwise the original student.

ReAnchor places run-local response replay inside each candidate runner, above
admission, so replay hits consume candidate slots but no operations. New downstream
requests still cross admission. Node-path response capture supports ordinary
Predict leaves without adding typed capture requirements. Training trials fit
only serialized decision settings; validation is report-only. Strict gain and a
deterministic held-out fold check decide retention, restoring an absent entry
exactly on rejection. setSelectedCandidate pins that accepted completed reservation
so generic objective ranking cannot override an additional strategy gate. The
reported frontier contains that retained reservation; validation-only candidates
and rejected training trials remain diagnostic.

The side-question optimizer (`Shikumi.Optimize.SideQuestions`) follows the same
pattern. Every pass, including the student's baseline, the probe that asks a
list of side questions and every comparison on check examples, runs through one
run-local replay store above admission; the store's size is the number of real
decision requests the run sent. The passes that score every possible answer
replace the decision node's reply with local synthetic evidence that puts all
probability on one answer; that reply never reaches a provider, the cache or
admission. Answer fixing is well defined only for one node with decision outputs
that runs once per example, so other programs are refused with
`ValidationFailure`, before any request when the shape shows it and after the
baseline pass when the count of decision replies does. The program it returns is
measured on held-out check examples before return, and that measuring pass is
the one pinned with `setSelectedCandidate`. When the budget stops a pass, the
run returns the best already-measured choice without side questions, or the
student, rather than failing. Its reflection search
(`findSideQuestionsWith`) runs in the same session: reflection calls are
admitted operations like any other, a proposed list is measured on search
examples and never rejected solely for scoring below its parent, and the
reflection model sees only training rows; the search rule is recorded in
[ADR-19](0019-ask-side-questions-in-the-decision-request-and-combine-locally.md).

## Consequences

New search algorithms reuse admission, evaluation and reports without importing
GEPA. Generation width one preserves adaptive single-child scheduling; wider
search uses a frontier snapshot between generations. Reports remain diagnostic:
they do not authorize promotion, seal datasets, or evaluate a protected final holdout.
[ADR-17](0017-seal-production-evidence-and-decide-promotion-by-replayable-reports.md)
supplies those pieces on top of the session without changing its semantics.

[Plan 53](../plans/53-add-validated-multi-objective-gepa-execution-and-lifecycle-events.md)
records offline objective, split, counter, concurrency, lifecycle and compatibility
regressions. [ADR-4](0004-separate-feedback-attribution-from-execution-evidence.md)
continues to govern execution evidence, feedback attribution and failure policy.
