---
id: 69
slug: improve-react-session-protocol-selection-and-program-ergonomics
title: "Improve ReAct session protocol selection and program ergonomics"
kind: exec-plan
created_at: 2026-11-03T23:28:37Z
intention: intention_01maxg3w55e7kstpg4eygbg4qa
provenance:
  created_by:
    model: "gpt-6.1-sol"
    harness: "codex-cli"
    at: 2026-11-03T23:28:37Z
  reviews:
    - model: "claude-fable-5-1"
      harness: "claude-code"
      at: 2026-11-05T04:46:28Z
      verdict: "changes-requested"
      note: "API idiom review against the ReAct session source: shared SessionOutcome had unreachable pause reasons on the run and program path, synonym constructors, no Functor or checkpoint projection; fixes applied in the same-session revision"
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T03:57:06Z
      verdict: "changes-requested"
      note: "M4 strict validation already fails on 49 existing records. M1 and M3 need a first-party provider fixture, echoed response identity and an explicit routing contract under ADR-20."
  revisions:
    - model: "claude-fable-5-1"
      harness: "claude-code"
      at: 2026-11-05T04:46:28Z
      mode: "update"
      note: "Replace SessionOutcome and Detailed operations with a flat SessionStep and advanceSessionStep; programs return SessionResult; add Functor/Traversable, checkpoint projections, private pinned protocol type"
    - model: "claude-fable-5-1"
      harness: "claude-code"
      at: 2026-11-05T04:57:07Z
      mode: "update"
      note: "Follow-up at the user's direction: dedicated run-level SessionOutcome (SessionAnswered, SessionExhausted) from runSessionOutcome and the program constructors; SessionResult left untouched"
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T03:57:20Z
      mode: "update"
      note: "Clarify protocol selection versus routing, define executable fixture and checkpoint proofs, and compare strict capability diagnostics against the existing baseline."
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-28T04:57:34Z
      mode: "implement"
      note: "Implement M1-M4: pinned protocol selection, step and run results, session programs, docs and ADRs"
---

# Improve ReAct session protocol selection and program ergonomics

This ExecPlan is a living document. Keep Progress, Surprises & Discoveries, Decision Log, and Outcomes & Retrospective current. Distill durable decisions into `docs/adr/` before completion. Follow `.codex/skills/exec-plan/FRICTION.md` when recording implementation friction.


## Purpose / Big Picture


Let an application choose a tool protocol automatically when it starts a ReAct (reason and act) session with a model, then run that session through an ordinary Shikumi `Program`. Native calls use the provider's structured tool messages. The prompt protocol asks for JSON in assistant text. The session remembers the choice across saves and restores. Runtime routing still supplies the full model configuration.

A checkpoint is the conversation value that can be saved and resumed. A proposal is one assistant response requesting tools or submitting the final answer. A caller taking one step can distinguish a completed tool exchange, a rejected proposal, an accepted answer and a spent iteration limit. A caller running the loop needs only the answer or the exhausted checkpoint.

These three improvements belong together because protocol selection determines how the session starts, step results describe its execution, and the new program constructor composes both. Demonstrate them with an offline program that requests two tools, preserves their IDs, and submits a validated answer in two assistant exchanges, with no separate answer-extraction call. With a one-exchange budget, the same program must report that its iteration limit is exhausted and return a resumable checkpoint.

The implementation scope is these three API improvements and their tests and documentation. Execution journaling, concurrent tool dispatch, forced final submission, new provider support, optimizer support for embedded agents, and release publication are outside this plan. Creating this plan does not implement it.


## Progress


- [x] M1: Explicit-model sessions choose the expected protocol at startup. Checkpoints retain that choice across advancement, continuation and restoration. Explicit overrides still work. Done 2026-12-27: the new automatic-selection case recorded `"prompt"` before the change and `"native"` after. All 192 package tests pass, including 9 protocol-selection and 2 policy cases.
- [x] M2: `SessionStep` reports one exchange, rejection, accepted final or spent limit. `SessionOutcome` reports an answer or exhaustion. Existing `advanceSession` and `runSession` callers see the same results from the shared engine. Done 2026-12-27: 10 new result cases cover all four step results, both run outcomes, zero and negative limits, and agreement with the existing operations on identical scripts. All 202 package tests pass with no existing expectation edited.
- [x] M3: Both session programs return a `SessionOutcome` through `runProgram`. A compiled offline example demonstrates a validated answer and resumption after exhaustion without repeating tools. Done 2026-12-27: 8 program cases pass, including the documented program and budget-extension examples. Both use exactly two proposal requests and run each tool once. All 210 package tests pass and `cabal build all` succeeds.
- [x] M4: Guides, capability records, changelog and ADRs agree with the compiled example. Package tests, workspace build, Haddock, formatting and ADR checks pass. Capability validation meets the baseline criteria in Concrete Steps. Done 2026-12-27: the guide embeds the compiled example verbatim, and CAP-18, CAP-29, ADR-6, ADR-14 and the changelog are updated. Haddock, formatting, ADR and capability profile and log checks pass. The strict capability run reports the same 49 missing-`reviews` diagnostics as before the edits (empty diff).

Review baseline on 2026-12-27 at `1579bba` — all 181 existing `shikumi-tools` tests passed, including 32 AgentHistory and 7 Protocol tests. Start M1 with the explicit-model automatic selection case below. The existing tests pass even though that path selects prompt.


## Surprises & Discoveries


2026-11-04 (API review, before implementation): A run can pause for only one reason. The `runSession` loop in `shikumi-tools/src/Shikumi/Agent/ReAct.hs` advances every `SessionPaused` checkpoint again while budget remains, so a pause it returns always means the per-user-turn limit is spent. A reason attached to a run-level pause therefore has a single reachable value, and the three-way distinction exists only for a single step. This split the shared `SessionOutcome` and `SessionPauseReason` design into a step-level type and a separate run-level type.

2026-12-27: The native tests in `shikumi-tools/test/AgentHistorySpec.hs` force `ProtocolNative`. Their `B.mkModel` fixtures default the provider to a transport name such as `"openai-responses"`, while `nativeToolCalling` matches `"openai"`. The shared response builders also leave the model empty. An automatic native test needs both an explicit provider and a matching model on each scripted response.

2026-12-27: Before edits, strict capability validation exited 1 with 49 diagnostics, all for the recommended `reviews` field. Profile and log enforcement without strict mode passed for all 49 records. This is the same baseline recorded in [plan 74](74-propose-and-search-side-question-lists-by-reflection.md).


## Decision Log


2026-11-03: Combine the three requested improvements in one standalone plan. The completed session runtime from plan 54 is already present; no new MasterPlan or dependency feature is needed.

2026-11-03: Keep `SessionResult`, `advanceSession`, `runSession`, `react`, and `reactWithTrajectory` source-compatible. Introduce a separate detailed result and operations, and have legacy operations project from the shared implementation. This avoids changing constructor arities or silently changing legacy extraction.

2026-11-03: Resolve automatic protocol selection from an explicit model at construction and store the concrete protocol in the checkpoint. Automatic configuration accepts that stored choice on resume; it never renegotiates existing history. Model-free construction retains the conservative prompt fallback because the actual ambient model is unavailable in the session effect row.

2026-11-03: Return the detailed outcome from new `Program` constructors so an exhausted session remains available to the caller. Pause reasons describe an invocation's result, remain outside serialized checkpoints, and require no new checkpoint version.

2026-11-04: Give each operation a result type that holds exactly its reachable cases. A single step returns a new flat `SessionStep o` with four constructors. A run and the new program constructors return a new flat `SessionOutcome o` with two, `SessionAnswered` and `SessionExhausted`. This refines the 2026-11-03 decision to return a detailed outcome from the program constructors. The original shared `SessionOutcome` left `ExchangeCompleted` and `ProposalRejected` unreachable for a run, so a consumer compiling with `-Wall` had to write impossible branches or a wildcard.

2026-11-04: The user chose a dedicated run-level type during the API review. `SessionExhausted` names the cause of the pause. A future stop reason can carry its own payload in a new constructor. Exhaustive matches then receive an incomplete-pattern warning under `-Wall`. `SessionResult` stays unchanged and the existing operations project from the new ones.

2026-11-04: Name constructors by meaning and the new operations by their result types. `SessionSuspended` and `SessionCompleted` were synonyms of the existing `SessionPaused` and `SessionFinished`, and "completed" described both a pause (`ExchangeCompleted`) and the terminal state. The terminal step is `FinalAccepted`, the counterpart of `ProposalRejected`. The run constructors are `SessionAnswered` and `SessionExhausted`. "Exhausted" follows `RLMExhausted` in `Shikumi.CodeExec.RLM` and the existing guide, and avoids "budget", which `ShikumiError` already uses for cost in `BudgetExceeded`. "Answered" is used because a submitted final can still be rejected. The new operations are `advanceSessionStep` and `runSessionOutcome`: each is the existing operation's name followed by its result type, in the way `readMaybe` and `eitherDecode` are named after their results, in place of a `Detailed` suffix.

2026-11-04: Make results composable and follow the module's conventions. `SessionStep` and `SessionOutcome` use strict positional fields to avoid partial record selectors and make strictness explicit. The package warns about partial fields and does not enable `StrictData`. Both new types derive `Functor`, `Foldable`, and `Traversable`, so `FMap (fmap f)` transforms the answer of a session program. Every constructor carries the checkpoint a caller must persist, so total projections `stepCheckpoint` and `outcomeCheckpoint` are exported. `SessionResult` gains nothing.

2026-11-04: Keep the rejection payload as the `Text` correction recorded in audit history. A typed rejection taxonomy would need a matching checkpoint field to survive restoration, which is outside this plan.

2026-11-04: Model the pinned protocol inside `Shikumi.Agent.ReAct` as a private closed type with one total compatibility function, in place of further string comparison. `resolveProtocolKind` keeps its exported type, and `sessionProtocol` stays `Text` as the persisted form.

2026-12-27: Keep model routing under caller control. The explicit constructor selects a protocol and records the expected public identity. Wrapping the whole program in an implicit `withModel` would hide mismatched ambient routes and redirect tool-owned calls and summaries. Callers can opt into that scope themselves.

2026-12-27: Run strict capability validation before and after M4. Require profile and log validation to pass and allow only pre-existing missing-review diagnostics. A bundle-wide review is outside this change.


## Outcomes & Retrospective


Completed 2026-12-27. All three improvements are in `Shikumi.Agent.ReAct`. A session started with an explicit first-party model selects native tools under automatic configuration and keeps that protocol across restore. `SessionStep` and `SessionOutcome` report one step and one run. `reactSession` and `reactSessionWithModel` run a session through `runProgram`. The combined example returns `Answer "Paris, France"` in two exchanges with no extraction call. With one iteration it returns a checkpoint that finishes under a larger limit without repeating either tool.

The package suite grew from 181 to 210 tests, all passing, and no existing expectation changed. The interfaces match the plan. The one behavior change for existing callers is the intended one: `startSessionWithModel` with `ProtocolAuto` now starts native for first-party hosts, and the changelog says how to keep the prompt protocol. The error for a conflicting protocol is now separate from the signature and registry error and names the pinned protocol.

CAP-29 had cited `shikumi-tools/test/SessionSpec.hs`, the unrelated code-execution suite, as session evidence. It now cites the AgentHistory and Responses integration suites. The 49 strict-mode capability diagnostics for missing `reviews` remain and predate this plan. No live provider was called, and the change is unreleased.

Durable decisions went to ADR-6 (protocol pinned at construction, result types limited to reachable cases, routing owned by the caller) and ADR-14 (automatic selection reads the provider table only for an explicit model). No friction entries were recorded under this plan.


## Context and Orientation


`shikumi-tools/src/Shikumi/Agent/ReAct.hs` contains both the legacy loop and the completed-exchange session runtime. Legacy `react` and `reactWithTrajectory` build a `Program` using `embed` and perform separate typed answer extraction. The session functions are `startSession`, `startSessionWithModel`, `advanceSession`, `continueSession`, and `runSession`. Sessions accept final arguments through `shikumi_submit_final`, applying schema decoding and semantic validation, and dispatch ordinary tools sequentially.

`resolveProtocolKind` distinguishes native tool calling from the prompt protocol, which encodes calls as JSON text. Its automatic policy permits first-party OpenAI Chat Completions, OpenAI Responses, and Anthropic Messages, and falls back for CLI and other transports. However, `protocolText` always calls that resolver with `emptyModel`. `startSessionWithModel` calls `startSession` before binding the model origin, so an explicit supported model still gets the prompt protocol under `ProtocolAuto`. `checkSession` repeats the empty-model resolution; changing construction alone would reject a new native checkpoint on its first advance.

`shikumi-tools/src/Shikumi/Agent/History.hs` owns the opaque `ReActSession`, exact signature and registry compatibility values, concrete `sessionProtocol`, full audit history, compacted request history, and versioned JSON persistence. It writes version 2 and reads versions 1 and 2. In `Shikumi.Agent.ReAct`, `SessionResult o` is `SessionPaused ReActSession` or `SessionFinished o ReActSession`. All nonterminal cases share the same pause constructor. `runSession` keeps advancing rejected and successful ordinary exchanges until final submission or the per-user iteration limit, so a pause it returns always means that limit is spent. Only `advanceSession` uses the one pause constructor for three different causes. `continueSession` appends input and resets that limit. Raising `maxIters` permits more advancement without inserting a user message.

`shikumi-tools/shikumi-tools.cabal` compiles with `GHC2024`, `-Wall`, `-Wpartial-fields`, and `-Wmissing-deriving-strategies`, and does not enable `StrictData`. Follow the module’s explicit `deriving stock` convention. The new types make strictness explicit with `!` on each field. `Shikumi.Agent.ReAct` already exports the legacy trajectory type `Step`. `shikumi-tools/src/Shikumi/CodeExec/Session.hs` exports an unrelated `SessionResult`, `stepSession`, and `newSession` for the code-execution session, so new names must not add to those collisions. Operations that return more than their base are named for what they return, as in `reactWithTrajectory`, `rlmWithReport`, and `runLLMWithEvidence`.

`shikumi/src/Shikumi/Program.hs` defines `Program i o` and `embed`, which wraps a function needing only model calls (`LLM`) and typed errors (`Error ShikumiError`). Embedded agents expose no optimizer parameters and appear as `ShapeEmbed`. `FMap` applies a pure function to the program result.

`shikumi/src/Shikumi/LLM/Continuation.hs` defines the public request origin (provider, API, model ID and endpoint). `requestOrigin` rejects incomplete identities and endpoints containing query strings, fragments or user information. `originModel` reconstructs only a minimal target. `validateRequestContinuation` checks the routed origin and the protected prefix, the saved system prompt, ordered tools and prior messages that must survive replay. A custom interpreter must perform this check too.

In `shikumi/src/Shikumi/Routing.hs`, `runRouting` supplies the default model and `routeLLM` selects it for ordinary requests. [ADR-20](../adr/0020-pin-a-model-for-a-scope-beneath-ambient-routing.md) lets a caller use `withModel` inside the router to select another model for a block of calls. Both paths validate continuation against the selected model. Choosing the session's protocol neither installs a router nor persists runtime credentials.

`shikumi-tools/test/AgentHistorySpec.hs` is the primary session suite, covering exact replay, malformed proposals, final validation, persistence, compaction, and infrastructure failures. `shikumi-tools/test/SessionSpec.hs` tests a separate bounded code-execution session and is not the target suite. `shikumi-tools/test/ProtocolSpec.hs` covers protocol policy. `shikumi-tools/test/ReActSessionExample.hs` is compiled and executed by the documented continuation test. `shikumi-testing/src/Shikumi/Testing.hs` exposes reusable offline helpers. `shikumi-tools/test/ResponsesIntegrationSpec.hs` shows a routed checkpoint round-trip with a local HTTP server and exact call IDs. `shikumi-tools/test/Main.hs` and `shikumi-tools/shikumi-tools.cabal` register tests and examples.

[ADR-6](../adr/0006-preserve-completed-react-exchanges-in-versioned-sessions.md) requires complete exchanges, original native IDs, validated final submission, guarded continuation, and a separate legacy extraction path. [ADR-14](../adr/0014-separate-schema-enforcement-from-tool-calling-capability.md) keeps native tools independent of schema enforcement and excludes CLI tools from automatic native selection. [ADR-9](../adr/0009-centralize-offline-harness-and-diverse-fixtures.md) places reusable scripted interpreters in `shikumi-testing`. [ADR-11](../adr/0011-preserve-provider-errors-and-centralize-retry-policy.md) preserves provider errors and cancellation. [ADR-12](../adr/0012-apply-request-defaults-before-cache-and-observation.md) preserves routing, defaults, cache, and transport ordering. Extend ADR-6 and ADR-14 during implementation with the protocol-pinning and additive API rules. Existing `docs/adr/profile.dhall` and `just check-adr` govern ADR edits.

[ADR-18](../adr/0018-adapt-remote-mcp-tools-through-an-owned-registry.md) distinguishes a tool-reported error from an uncertain remote call. In `shikumi-tools/src/Shikumi/Tool.hs`, `runToolCallOutput` lets thrown errors from `mkDynToolWith PropagateErrors` escape. Keep the regression in `shikumi-tools/test/McpAdapterSpec.hs` where a lost call ends the run after a single send.

The dependency guides are `mori://shinzui/baikai/docs/tools` and `mori://shinzui/baikai/docs/models-and-providers`. Under `mori://shinzui/baikai`, project-relative `baikai/src/Baikai/Model.hs` defines `mkModel` and `baikai/src/Baikai/Api.hs` defines `renderApi` (artifact-level source URIs pending). No dependency bounds or pins change here. If a dependency change becomes necessary, use Mori to discover source and verify the authoritative package registry release and upstream tag before choosing bounds.


## Plan of Work


### M1: Resolve explicit-model protocols once and preserve compatibility


Refactor construction in `shikumi-tools/src/Shikumi/Agent/ReAct.hs` so both start functions share validation and history creation, but `startSessionWithModel` resolves `protocol cfg` against its supplied model before creating the session. `startSession` continues resolving against `emptyModel`. Keep `resolveProtocolKind` source-compatible. Preserve the `requestOrigin` validation and `H.bindSessionOrigin` in the explicit path. Both starts must make zero calls. Explicit `ProtocolNative` and `ProtocolPrompt` still override automatic policy, including deliberately forced native mode with a custom interpreter.

Separate configuration compatibility from initial resolution. For an existing session, explicit native or prompt configuration must equal the stored concrete protocol; automatic configuration accepts the stored valid native or prompt choice. Origin and protected-prefix validation remain enforced independently. Do not reconstruct protocol from an old origin, promote a restored prompt checkpoint to native, or rewrite assistant history. Version-1 checkpoints and pre-change checkpoints keep their stored protocol. An explicit conflicting choice fails before any model or tool call.

Use the private `PinnedProtocol` helpers in Interfaces and Dependencies. Retain `nativeToolCalling` as the single provider table. Derive `resolveProtocolKind` from `pinProtocol` and keep the legacy loop's `emptyModel` input. Write the concrete selection to `H.newSession`. After `H.validateSession`, parse the stored text and apply `protocolAdmits` in `checkSession`. Reject unknown values. Use the checked selection consistently for `parseCalls`, `requestContext` and `#toolChoice` in the step, including sealing the protected prefix and retrying after compaction. Preserve the request rendering for each existing protocol.

Start with a failing case in `shikumi-tools/test/AgentHistorySpec.hs`. Use its `registry`, `firstTurn`, `finalTurn` and imports. The local `cfg` forces native mode, so explicitly switch it to automatic selection.

```haskell
let model = B.mkModel B.OpenAIResponses "session-test" "https://example.invalid"
              & #provider .~ "openai"
    auto = cfg {protocol = ProtocolAuto}
    replies = map (\response -> Right (response & #model .~ model)) [firstTurn, finalTurn]
```

Before the fix, `startSessionWithModel` records `"prompt"` and the first request has no tools. Afterward assert `"native"`, the registry tools followed by `shikumi_submit_final`, and `Just B.ToolChoiceAuto`. Advance once, round-trip through `encode` and `eitherDecode` around `encodeSession` and `decodeSession` as in `shikumi-tools/test/ReActSessionExample.hs`, append a user turn with `continueSession` and finish under `auto`. Assert the exact second request including the assistant message and the ordered results for `call-A` and `call-B`. Only A and B run, once each.

Use `shikumi-tools/test/ProtocolSpec.hs` for the pure policy table. Cover the three supported pairs, both CLI tags, a custom transport, a third-party host using a first-party API and both explicit overrides. In the session suite, force prompt on the same supported model, complete a prompt exchange, then restore under automatic configuration. This produces a valid old-style checkpoint with a real protected prefix. Expect no native tools, no tool choice and unchanged synthetic IDs. Check both directions of explicit conflict on advance and continuation. Keep forced native mode on a custom interpreter working.

Test routing separately. The existing `recording` fixes its effect list to `[LLM, Error ShikumiError, IOE]`. Factor its interpreter so a routed variant can install `runRouting target . interpret handler . routeLLM` inside the existing error and IO handlers. Capture the model, context and options reaching the handler, separating nested `dispatch:` calls. Use the matching model for success and change only the routed model ID for failure. The latter must raise `ValidationFailure` with zero requests reaching the handler and zero tools dispatched. A mismatched response model is a different failure, after one request but before any tool. Also check that caller-supplied `withModel model` inside `routeLLM` can select the matching full model under a different ambient target. Run both focused groups and the package suite.


### M2: Expose step and run results through one session engine


Add `SessionStep`, `SessionOutcome`, `stepCheckpoint`, `outcomeCheckpoint`, `advanceSessionStep`, and `runSessionOutcome` to `Shikumi.Agent.ReAct` as specified in Interfaces and Dependencies. Move execution into `advanceSessionStep`, taking rejection reasons directly from the rejection branch. An ordinary accepted exchange returns `ExchangeCompleted checkpoint`, including recoverable tool-error results. A rejected proposal returns `ProposalRejected reason checkpoint`, with the same correction text retained in audit history. Advancing on an already exhausted budget returns `IterationLimitReached original` without a model call. Keep compatibility and finished-state checks ahead of the budget test, even for zero and negative limits. A valid final returns `FinalAccepted answer checkpoint`.

Implement `runSessionOutcome` as the driver over `advanceSessionStep`, using an exhaustive match with no wildcard arm. It continues after `ExchangeCompleted` and `ProposalRejected`, returns `SessionExhausted` for `IterationLimitReached`, and returns `SessionAnswered` for `FinalAccepted`. Exactly one arm produces `SessionExhausted`, so it means the iteration limit is spent by construction. The step that consumes the final iteration still reports what it did. The driver's next step then observes the spent budget without a model or tool call, so request and dispatch counts do not change, and the exchange or rejection remains in the audit. A step reports what it did, whereas a run reports where it stopped. Document and test this distinction. Advancing a finished session still raises the existing validation error until a new user turn is appended.

Implement `advanceSession` and `runSession` as `advanceSessionStep` and `runSessionOutcome` followed by private total projections to the unchanged `SessionResult`. Do not infer reasons by parsing diagnostic strings or rerun tools to determine a result. Provider failures, infrastructure exceptions, cancellation, incompatible checkpoints, and unsafe reasoning recovery keep their existing error paths. Step results and run outcomes describe one invocation; neither checkpoint JSON nor `HistoryEntry` needs a new field.

Verify all four step results across an ordinary exchange, a recoverable tool error, invalid final arguments, malformed calls, a mixed final/tool proposal, a valid final, and a zero budget. Verify that `runSessionOutcome` returns `SessionExhausted` after the final consumed iteration, that a rejected proposal followed by a valid final returns `SessionAnswered` within budget, and that a valid final on the last allowed iteration succeeds. Compare `advanceSession` and `runSession` with `advanceSessionStep` and `runSessionOutcome` against identical fresh scripts: answers, checkpoints, request order, dispatch counts, and proposal counts must agree. Check `stepCheckpoint` and `outcomeCheckpoint` against every constructor, and check that `fmap` changes only the answer. Existing run, compaction, and legacy ReAct regressions remain green with their expectations unedited. This milestone is independently accepted by focused AgentHistory tests and the package suite.


### M3: Add program constructors and a combined consumer example


Add `reactSession` and `reactSessionWithModel` in `shikumi-tools/src/Shikumi/Agent/ReAct.hs` with the signatures below. Each embeds its corresponding start operation followed by `runSessionOutcome`. Leave `withModel` to the caller and exercise the explicit program under the routes from M1. Exhaustion returns normally, so composition can decide what follows. `FMap (fmap f)` transforms only the answer and `outcomeCheckpoint` yields the value to persist in either case. Existing `react` and `reactWithTrajectory` retain extraction, output types and trajectory semantics.

Extend `shikumi-tools/test/ReActSessionExample.hs` with a second exported example using `reactSessionWithModel` and `runProgram`, keeping the original continuation example callable. Reuse the M1 identity and the local city types. Have two tools return Paris and France in the first exchange. In the second, submit `{"answer":"Paris, France"}` to `shikumi_submit_final` and expect `Answer "Paris, France"`. Echo the model on both responses. Reject extra requests and check that the script is consumed. Use the session tests' nested `dispatch:` technique for tool counts because the tool body has only model and error effects. The shared `runScriptLLM` returns empty text on exhaustion, so by itself it cannot enforce the call count. Compare the program with direct start plus `runSessionOutcome` under fresh identical scripts.

Run the same program with `maxIters = 1`. It must return `SessionExhausted checkpoint` after both tools have resolved. Encode/decode it, increase `maxIters`, and call `runSessionOutcome` to finish without redispatching either tool. Assert `(sessionTurns, sessionIterations)` counts of `(1, 1)` at exhaustion and `(2, 2)` after raising `maxIters` to 2. The second request must match the uninterrupted run. Separately call `continueSession` on the exhausted checkpoint and verify `(1, 0)` before the next call and `(2, 1)` after the answer. Test the model-free constructor with a prompt script. Register the example checks in `shikumi-tools/test/AgentHistorySpec.hs`. The existing modules are already part of the test suite.

Run the package suite and workspace build. Assert `programShape program == ShapeEmbed` and `programShape (FMap (fmap f) program) == ShapeFMap ShapeEmbed`. Run both via `runProgram`. Mapping must change only the accepted answer and leave the exhausted outcome intact. Require zero extraction calls and equal direct and program outcomes before mapping. The two-tool program is the early combined consumer proof before expanding documentation variants.


### M4: Document and validate the public contract


Update both the protocols section and the explicit-model routing advice in `docs/user/resumable-react-sessions.md`. Show the compiled example, automatic selection at construction, pinned protocol on restore, step and run results, and budget extension. Model-free sessions and legacy ReAct still choose prompt under automatic configuration even inside a routing scope. Show how to use a matching runtime model, with caller-controlled `withModel` inside `routeLLM` when the ambient model differs. Link the entry points from `docs/user/tools-and-agents.md` and `README.md`. Correct the claim in the configuration guide and CAP-18 that adapter schema capability chooses the tool protocol. Explain that callers relying on prompt behavior for a new first-party explicit-model session can set `ProtocolPrompt`. Distinguish legacy extraction from session final submission.

Capture the capability baseline in Concrete Steps before editing `docs/capabilities/resumable-react-sessions.md` (CAP-29) and `docs/capabilities/react-agents.md` (CAP-18). Preserve the IDs, update evidence and follow the bundle index and log conventions. Add an unreleased entry to `shikumi-tools/CHANGELOG.md`. Update the module-level Haddock in `Shikumi.Agent.ReAct`, whose opening currently implies every agent extracts an answer. Give every new export and each constructor of `SessionStep` and `SessionOutcome` its own Haddock comment. During implementation, update ADR-6 for session compatibility and ADR-14 for the automatic selection rule. Inspect `mori show --full` and type-check `docs/adr/profile.dhall` before editing. Preserve IDs and record changed timestamps with `okf log add`.

Run final checks in Concrete Steps and record actual evidence in Progress and Outcomes & Retrospective. Completion requires all three requested behaviors and compatibility obligations, plus documentation that allows a reader to choose the appropriate entry point and handle its result.


## Concrete Steps


Run the following from the repository root. The development shell supplies GHC 9.12.4 and Cabal. A first build may fetch dependencies. Test scripts and local loopback servers require no provider account or paid calls.

```bash
cd "$(git rev-parse --show-toplevel)"
mori registry list
mori registry search baikai
mori registry show shinzui/baikai --full
mori registry docs shinzui/baikai
mori path mori://shinzui/baikai/docs/tools
mori path mori://shinzui/baikai/docs/models-and-providers
nix develop .#ghc9124
```

Inside that shell, run Protocol and AgentHistory at M1, AgentHistory at M2 and M3, and the full package suite at each milestone boundary. Verify that the selected groups ran a nonzero number of tests. The full suite includes the existing remote tool and Responses replay checks. Build the workspace at M3 and repeat at M4 if code changed.

```bash
cabal test shikumi-tools --test-options='-p Protocol'
cabal test shikumi-tools --test-options='-p AgentHistory'
cabal test shikumi-tools
cabal build all
```

Before changing the documentation in M4, inspect the bundle paths and save the strict diagnostics in a temporary directory. Keep this shell open for the comparison.

```bash
mori show --full
dhall type --file docs/adr/profile.dhall
checks=$(mktemp -d)
capability_check() {
  okf validate docs/capabilities --profile docs/capabilities/profile.dhall --profile-enforce --log-enforce "$@"
}
capability_check --strict > "$checks/before" 2>&1
cat "$checks/before"
```

After editing the guides, records and logs, run the following from the same shell.

```bash
capability_check
capability_check --strict > "$checks/after" 2>&1
cat "$checks/after"
diff -u "$checks/before" "$checks/after"
just check-adr
just check-haddock shikumi-tools
nix fmt -- --fail-on-change
git diff --check
```

Require a successful `capability_check` with profile and log enforcement. The strict run should pass or report only missing `reviews` on records already flagged before the edits. An unchanged baseline produces an empty diff. Inspect any differences, fix new diagnostics and record residual warnings explicitly. Never manufacture review history. ADR validation, Haddock and formatting must pass. The formatter writes changes if it finds any, so inspect the diff and rerun until clean. `git diff --check` should print nothing.

Successful package output includes the equivalent of the following, with the actual test total recorded rather than this placeholder:

```text
All <actual count> tests passed
Test suite shikumi-tools-test: PASS
```

The combined example asserts its full typed fixture answer and two cumulative assistant exchanges. Its one-iteration variant returns `SessionExhausted` with a checkpoint whose audit holds both tool results. Restoration and budget extension finish with both original dispatch counts still equal to one. Compare the full city answer in the compiled example and `expectedWeather` from `shikumi-tools/test/Fixtures.hs` in the weather tests.


## Validation and Acceptance


The primary consumer proof runs `runProgram (reactSessionWithModel model signature registry defaultReActConfig) input` under a strict script. For a supported first-party HTTP identity, requests advertise native tools and retain original assistant/tool messages. The final value passes `Validatable`, and exactly two proposal responses are consumed. No extraction or protocol-discovery request is allowed. Nested tool-owned LLM calls used to record dispatch count separately from proposals.

The step proof feeds one valid ordinary exchange, one malformed proposal, one valid final, and one zero-budget session separately into `advanceSessionStep`. They return `ExchangeCompleted`, `ProposalRejected reason`, `FinalAccepted answer`, and `IterationLimitReached`, each with its checkpoint. The raw rejection reason equals the correction in the last audit exchange. Only the request view adds the `Protocol correction: ` prefix. The rejected assistant message stays out of the next request, no tools run and both counters advance once. A zero or negative limit on a fresh session produces zero calls and returns the original checkpoint. `runSessionOutcome` continues through rejection if budget permits and returns `SessionExhausted` otherwise. A valid final on the last allowed iteration succeeds.

The persistence proof starts a native automatic session, records `call-A` and `call-B`, serializes/restores it, and continues under automatic configuration. Results remain paired with original IDs and neither tool repeats. An older prompt checkpoint stays prompt even when its origin is first-party HTTP. An explicitly conflicting protocol or incompatible routed model fails before dispatch. The immutable version-1 fixture still decodes with unknown origin and re-encodes as version 2. Current checkpoints round-trip unchanged. Step results and run outcomes never appear in checkpoint bytes.

The compatibility proof retains compilation of existing `SessionPaused checkpoint` and `SessionFinished answer checkpoint` matches. `SessionResult` gains no constructors or instances, and no existing test expectation changes. Legacy `react` retains extraction, while new constructors use final submission. Ordinary tool errors stay model-visible. Infrastructure failures and provider refusals remain failures rather than pauses. Existing compaction, reasoning guards, context-window retry limits, and request-default behavior remain intact.

These checks establish local protocol selection, request construction, and session semantics. They do not establish new provider capabilities or exactly-once external effects. No new live provider test or performance benchmark is required for these API changes.


## Idempotence and Recovery


The tests are repeatable without live providers. If the full suite reports loopback timeouts under load, rerun `cabal test shikumi-tools --test-options="+RTS -N1 -RTS"` in the development shell and record both results. Entry points are additive, allowing incremental adoption. No storage migration, checkpoint rewrite, or automatic promotion of existing prompt history is needed. Preserve original checkpoint bytes when diagnosing restore failures.

A returned checkpoint contains only complete exchanges and may contain none when the limit is zero. An infrastructure failure or crash during dispatch may leave external effects without a returned checkpoint. This plan adds no execution journal and must not retry uncertain side effects automatically. Increasing the iteration limit continues from the last returned checkpoint; appending a user turn is an explicit alternative with its documented budget reset. Error and cancellation paths retain current behavior.

Keep dependency bounds and current branch unchanged. Publication and changes to other repositories are separate tasks. Implementation commits follow Conventional Commits and include an `ExecPlan:` trailer naming this file. Record provenance and friction according to the exec-plan skill and triage implementation friction before completion.


## Interfaces and Dependencies


All new API belongs in `Shikumi.Agent.ReAct`, package `shikumi-tools`. The new exports are `SessionStep (..)`, `SessionOutcome (..)`, `stepCheckpoint`, `outcomeCheckpoint`, `advanceSessionStep`, `runSessionOutcome`, `reactSession`, and `reactSessionWithModel`. `Text` is `Data.Text.Text`; `ReActSession` is the existing opaque history type.

`SessionStep` is the result of one step and `SessionOutcome` is the result of a run. Their fields are strict and positional, and every constructor carries the resulting checkpoint. `SessionResult` is not changed.

```haskell
-- | What one 'advanceSessionStep' did. 'stepCheckpoint' projects the
-- checkpoint that every constructor carries.
data SessionStep o
  = -- | An ordinary proposal was accepted and all of its tool results are
    -- recorded, including recoverable tool errors. The task is not finished.
    ExchangeCompleted !ReActSession
  | -- | The response was rejected before any tool ran. The text is the
    -- correction stored in audit history and sent with the next request.
    ProposalRejected !Text !ReActSession
  | -- | The per-user-turn budget was already spent. Nothing was called and
    -- the checkpoint is returned unchanged.
    IterationLimitReached !ReActSession
  | -- | A final submission decoded and passed validation.
    FinalAccepted !o !ReActSession
  deriving stock (Eq, Show, Functor, Foldable, Traversable)

-- | Where one 'runSessionOutcome' stopped. 'outcomeCheckpoint' projects the
-- checkpoint that every constructor carries.
data SessionOutcome o
  = -- | A final submission was accepted.
    SessionAnswered !o !ReActSession
  | -- | The per-user-turn iteration limit was spent before a final
    -- submission. The checkpoint is complete and resumable.
    SessionExhausted !ReActSession
  deriving stock (Eq, Show, Functor, Foldable, Traversable)

-- | The checkpoint to persist, whatever the step did.
stepCheckpoint :: SessionStep o -> ReActSession

-- | The checkpoint to persist, wherever the run stopped.
outcomeCheckpoint :: SessionOutcome o -> ReActSession
```

Expose the step and run operations and the two program constructors. `i` is fixed by the signature even though advancement receives no new input. The explicit `forall` on the step is needed because its body uses `Proxy @o`.

```haskell
advanceSessionStep ::
  forall i o es.
  (ToSchema o, FromModel o, Validatable o, LLM :> es, Error ShikumiError :> es) =>
  Signature i o ->
  ToolRegistry ->
  ReActConfig ->
  ReActSession ->
  Eff es (SessionStep o)

runSessionOutcome ::
  (ToSchema o, FromModel o, Validatable o, LLM :> es, Error ShikumiError :> es) =>
  Signature i o ->
  ToolRegistry ->
  ReActConfig ->
  ReActSession ->
  Eff es (SessionOutcome o)

reactSession ::
  (ToPrompt i, ToSchema o, FromModel o, Validatable o) =>
  Signature i o ->
  ToolRegistry ->
  ReActConfig ->
  Program i (SessionOutcome o)

reactSessionWithModel ::
  (ToPrompt i, ToSchema o, FromModel o, Validatable o) =>
  Model ->
  Signature i o ->
  ToolRegistry ->
  ReActConfig ->
  Program i (SessionOutcome o)
```

Use this exhaustive driver for `runSessionOutcome`. A new `SessionStep` constructor will trigger an incomplete-pattern warning under the package’s `-Wall` settings.

```haskell
runSessionOutcome sig reg cfg s =
  advanceSessionStep sig reg cfg s >>= \case
    ExchangeCompleted next -> runSessionOutcome sig reg cfg next
    ProposalRejected _ next -> runSessionOutcome sig reg cfg next
    IterationLimitReached next -> pure (SessionExhausted next)
    FinalAccepted answer next -> pure (SessionAnswered answer next)
```

`advanceSession` and `runSession` keep their signatures and results. Each is the new operation followed by one of these private total projections to `SessionResult`:

```haskell
stepResult :: SessionStep o -> SessionResult o
stepResult = \case
  ExchangeCompleted s -> SessionPaused s
  ProposalRejected _ s -> SessionPaused s
  IterationLimitReached s -> SessionPaused s
  FinalAccepted answer s -> SessionFinished answer s

outcomeResult :: SessionOutcome o -> SessionResult o
outcomeResult = \case
  SessionAnswered answer s -> SessionFinished answer s
  SessionExhausted s -> SessionPaused s
```

The program constructors use the existing start operations followed by `runSessionOutcome` inside `embed`. A consumer handles two cases and persists the checkpoint without matching:

```haskell
outcome <- runProgram (reactSessionWithModel model signature registry config) input
let bytes = encode (encodeSession (outcomeCheckpoint outcome))
case outcome of
  SessionAnswered answer _ -> useAnswer answer
  SessionExhausted checkpoint -> extendLimitOrContinue checkpoint
```

`useAnswer` and `extendLimitOrContinue` stand for application code. After exhaustion the application either raises `maxIters` and calls `runSessionOutcome` again, or appends a user turn with `continueSession`.

`ExchangeCompleted` means every ordinary tool result is recorded, not that the task is finished. `ProposalRejected` means the response is audit-only and its correction enters the request view. `IterationLimitReached` means the budget was already spent when the step was requested, so the step called nothing. `FinalAccepted` is the only step that yields an answer. `SessionExhausted` holds a resumable checkpoint and returns normally. A future stop reason for a run is added as a new `SessionOutcome` constructor, not as a field on an existing one. Finished state and cumulative/per-user counters remain session properties. No new `ReActConfig` field, `Program` node, effect, provider policy, or checkpoint version is needed.

The pinned protocol used by M1 is private to `Shikumi.Agent.ReAct` and is not exported:

```haskell
data PinnedProtocol = PinnedNative | PinnedPrompt
  deriving stock (Eq, Show)

-- | Resolve a configured selection against a model. Reads the provider table.
pinProtocol :: ToolProtocol -> Model -> PinnedProtocol

-- | The persisted form, "native" or "prompt", and its inverse.
pinnedProtocolText :: PinnedProtocol -> Text
parsePinnedProtocol :: Text -> Maybe PinnedProtocol

-- | 'ProtocolAuto' admits either pinned protocol; an explicit selection
-- admits only its own.
protocolAdmits :: ToolProtocol -> PinnedProtocol -> Bool
```

The prerequisites are the completed [plan 54](54-add-structured-resumable-react-history.md), [plan 59](59-guard-reasoning-state-across-session-compaction-and-model-changes.md), and [plan 67](67-enforce-typed-output-schemas-on-cli-providers.md). There is no pending cross-plan prerequisite or external API work. Use already-declared dependency versions and canonical Mori URIs for durable cross-repository references.

Revision note, 2026-11-04: The first API review separated `SessionStep` from the run result because only single steps expose exchange and rejection details. It introduced strict fields, mapping and traversal, total checkpoint projections and a private protocol type. Its proposal to reuse `SessionResult` for programs was superseded below.

Revision note, 2026-11-04: At the user's direction, a dedicated run-level type replaced the reuse of `SessionResult` described in the previous note. `runSessionOutcome` and both program constructors return a flat `SessionOutcome` with `SessionAnswered` and `SessionExhausted`, so a later stop reason can be added as a constructor. `SessionResult`, `advanceSession`, and `runSession` are untouched and become projections. The instances and `resultCheckpoint` that the previous note added to `SessionResult` were withdrawn in favor of `outcomeCheckpoint`.

Revision note, 2026-12-27: Refreshed the native fixture, routing and failure checks for ADR-18 and ADR-20, made resume and program assertions concrete, and added a comparison for the existing capability validation failures so M4 can detect regressions.
