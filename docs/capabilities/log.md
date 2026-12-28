# Bundle Update Log

## 2026-12-28
* **Update**: First releases of CAP-48 in `shikumi` 0.6.0.0 and CAP-49 in `shikumi-optimize` 0.5.0.0. The CAP-29 session changes ship in `shikumi-tools` 0.6.0.0.
* **Update**: Record two limits of the Baikai 0.12 upgrade. CAP-8 hits clear the per-invocation tool report, and CAP-7 attempts do not vary by temperature on Claude models.
* **No catalog change**: The other packages release for new dependency bounds only. New Claude and GPT models, policy inputs and asynchronous tool results belong to `mori://shinzui/baikai`; Shikumi's agent loops do not run asynchronous tools.
* **Update**: Refine CAP-29 for the unreleased `shikumi-tools` changes: protocol selection from an explicit model, step and run results, and session programs; replace its evidence that named the unrelated code-execution session suite. Correct CAP-18, which said adapter schema capability chooses the tool protocol. No new capability IDs, and `since` values stay fixed.

## 2026-12-02
* **Added**: CAP-48 for scoped model pinning (`withModel`) in the unreleased `shikumi` 0.6.0.0, built on CAP-4's ambient routing, and CAP-49 for side-question optimization in the unreleased `shikumi-optimize` 0.5.0.0. CAP-49 requires CAP-41, CAP-40 and CAP-48.

## 2026-11-30
* **Added**: CAP-47 for remote MCP tools in `shikumi-tools` 0.5.0.0, built on
CAP-28's runtime tool registration and `mori://shinzui/baikai/packages/baikai-mcp`.

## 2026-11-23
* **Update**: Record CAP-45's first release in `shikumi-evidence` 0.1.0.0 and
add CAP-46 for stored critiques in `shikumi-optimize` 0.4.0.0. A GEPA caller can
adopt stored critiques independently of the evidence job. CAP-45 uses CAP-46,
which grows CAP-35's failure-aware feedback.
* **No catalog change**: The nine Baikai compatibility patches add no Shikumi
capability. Responses function-call item preservation comes from
`mori://shinzui/baikai/packages/baikai-openai` and is now covered by a Shikumi
checkpoint-resume integration test.

## 2026-11-19
* **Update**: Added CAP-45 for production-evidence optimization and promotion reports in the unreleased shikumi-evidence 0.1.0.0 and shikumi-optimize 0.4.0.0: sealed evidence datasets, protected-holdout comparisons, replayable reports and stored critiques with human and inferred provenance. It requires CAP-12, CAP-33 and CAP-35; their since values stay fixed.

## 2026-11-03
* **Update**: Add CAP-42 for streamed judgment parity and CAP-43 for acknowledged attempt evidence in shikumi 0.5.1.0; add CAP-44 for cross-mode structured replay in shikumi-trace 0.3.2.0. Refine existing streaming, replay, settings and billing limits without moving their since versions.
* **Update**: Added user-guide evidence for CAP-22 and CAP-39–41, including a
complete offline decision example, local threshold changes over cached responses,
answer-focused metrics, ReAnchor fitting and persistence, and OKF manifest usage.
Linked the usage entry points from the catalog and the later decision calibration
capability from CAP-16; refreshed CAP-2's parameter-state explanation and clarified
CAP-5's released streaming limits. No new capability IDs, release provenance,
or runtime scope changes. Decision streaming
remains pending in this released-API documentation.

## 2026-11-02
* **Update**: Added CAP-39 and CAP-40 for `shikumi 0.5.0.0`: typed
probability-backed decisions and persistent settings applied after retrieval.
Added CAP-41 for `shikumi-optimize 0.3.1.0`: ReAnchor calibration with
response replay, fold acceptance and accepted-candidate reporting. Each new
record links its requirements; existing handles and `since` values stay fixed.
* **Update**: Refined CAP-24 limits for judgment-only request defaults and
CAP-8 limits to distinguish transport-call evidence from reusable decision
probability content.
* **No catalog change**: The remaining dependent packages widen bounds or add
compatibility tests. Structured-data omission from agent summaries refines the
existing safe summary behavior rather than adding an adoption surface. Provider
transport changes belong to `mori://shinzui/baikai`.

## 2026-10-16
* **No catalog change**: Audited the ten-package Baikai compatibility patch
release. The new dependency bounds, Haddock corrections, and atomic optimizer
test-fixture observations add no Shikumi provision or adoption surface. Provider
pricing, catalog, and subprocess cleanup belong to `mori://shinzui/baikai`.
CAP-1 … CAP-38 keep their claims and `since` values; all repository-relative
evidence paths were checked and the bundle validates with 38 records.

## 2026-09-30
* **Update**: Added CAP-37 and CAP-38 for `shikumi` 0.4.1.0. CAP-37 covers
schema-enforced structured output on the `claude` and `codex` subscription CLIs.
CAP-38 covers JSON shape lines for structured fields in the fallback prompt. Both
grow CAP-3 and require it; CAP-3's `since` stays at 0.1.0.0. `shikumi-tools`
0.4.1.0 changes no consumer-visible behavior (ReAct's tool-protocol choice only
moved to its own check), so CAP-18 is unchanged.

## 2026-09-08
* **Update**: Added CAP-23 … CAP-36 for the 2026-09-08 multi-package release.
Five records cover new `shikumi` 0.4.0.0 provision (per-attempt transport
billing observation, invocation-scoped request defaults, reasoning continuation
guards, bounded nested XML decoding, opt-in typed prediction capture); three
cover `shikumi-tools` 0.4.0.0 (rich tool outputs with runtime tool registration,
resumable ReAct sessions, bounded recursive language-model sessions); one covers
`shikumi-compile` 0.2.1.0 (typed structure registries); one covers
`shikumi-trace` 0.3.0.0 (isolated node observation with rejection lineage);
four cover `shikumi-optimize` 0.3.0.0 (validated optimizer execution with
lifecycle reports, structure search, failure-aware feedback, and node-local
bootstrap pools).
* **Correction**: CAP-16's body and `interface` had been grown in place by the
two preceding commits to describe `Shikumi.Optimize.Execution`, `.Report`,
`.Feedback` and `.Structure` while its `since` stayed `0.1.0.0` — modules that
ship for the first time in `shikumi-optimize` 0.3.0.0. A consumer pinned to
0.2.1.3 would have read that record as a promise of behavior it does not have.
CAP-16 was returned to its 0.1.0.0 provision and that growth now lives in
CAP-33, CAP-34, CAP-35 (failure-aware optimizer feedback) and CAP-36 (node-local
bootstrap demonstration pools), each `since: 0.3.0.0` and each requiring CAP-16.
* **Update**: Growth was recorded as new records that `require` the older
capability rather than by moving any existing `since` forward, per the profile.
CAP-3, CAP-4, CAP-8, CAP-11, CAP-13, CAP-14, CAP-16, CAP-17, CAP-18 and CAP-19
keep their `since` values; their bodies were refreshed in place where this
release changed a stated limit.
* **Update**: Refreshed the index prose to say that this release raised six
packages to new major versions at once, which the previous "breaking minor
releases" wording understated.
* **No catalog change**: `shikumi-cache-redis` 0.1.3.0, `shikumi-cache-postgres`
0.1.3.0 and `shikumi-okf` 0.2.1.0 ship no consumer-visible provision — they were
released only to widen internal dependency bounds across the breaking core
release, so CAP-9, CAP-10 and CAP-22 are unchanged. `shikumi-trace-otel` 0.1.2.0
adds transport-attempt and billing-quality attributes to existing exported spans
rather than a new adoption surface, so it refined CAP-13 in place.

## 2026-09-07
* **Update**: Document failure-aware GEPA attribution, evidence, and budget limits.
* **Update**: Document node-local bootstrap demonstrations, capture requirements, validated mappings and opaque Embed limits for CAP-16.

## 2026-08-30
* **Adoption**: Authored the initial capability catalog against the shared
`coordination.capabilities` profile from `mori://shinzui/okf-profiles` v0.9.0.
The 22
capabilities (CAP-1 … CAP-22) were derived from public modules, user guides,
hermetic tests, worked examples, package changelogs, git release tags, and
Hackage release history. Every evidence resource was checked to exist, and
the bundle was registered in `mori.dhall`.
* **Release-history note**: All library `since` values name published Hackage
releases. `shikumi-cli` is marked `unreleased` because its package exists and
is tested in the repository but has no Hackage release.
