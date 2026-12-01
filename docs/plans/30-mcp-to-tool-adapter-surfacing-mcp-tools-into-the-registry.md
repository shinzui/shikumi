---
id: 30
slug: mcp-to-tool-adapter-surfacing-mcp-tools-into-the-registry
title: "MCP-to-Tool adapter surfacing MCP tools into the registry"
kind: exec-plan
created_at: 2026-06-27T17:57:56Z
intention: "intention_01kw53nf6hez4va3gyhwbh03zv"
master_plan: "mori://shinzui/baikai/masterplans/6-mcp-support-across-the-agent-stack"
provenance:
  revisions:
    - model: "gpt-6.2-astra"
      harness: "codex-cli"
      at: 2026-11-30T21:39:03Z
      mode: "update"
      note: "Reconcile the delivered rich-output seam, current notification protocol and remote consumer handoff."
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-01T05:55:05Z
      mode: "implement"
      note: "Implemented the MCP adapter, dynamic error policy and owned registry against baikai-mcp 0.1.0.0; release pending"
---

# MCP-to-Tool adapter surfacing MCP tools into the registry


This ExecPlan is a living document. Maintain implementation evidence and distill durable decisions into ADRs before completion.

## Purpose / Big Picture


A caller with a live MCP connection will discover remote tools, register them beside typed Haskell tools, and let a ReAct agent invoke them. MCP means Model Context Protocol, the wire protocol through which a tool server advertises schemas and accepts JSON calls. Successful text, structured JSON (including present null), mixed content and model-visible errors will survive adaptation. Replacing a server's tool list will never remove another server's tools or silently overwrite a local tool.

This remains child C5 of `mori://shinzui/baikai/masterplans/6-mcp-support-across-the-agent-stack`, with its existing intention. `docs/masterplans/10-dspy-informed-optimizer-and-agent-evolution.md` tracks it as an external workstream; it does not reparent it.

## Progress


- [x] (2026-11-30) Verify released Baikai MCP transport/discovery APIs against local plan 54's delivered generic tool-output seam. `baikai-mcp` 0.1.0.0 is on Hackage (tag `baikai-mcp-0.1.0.0`), and the build resolves it from Hackage.
- [x] (2026-11-30) Implement faithful single-tool adaptation and collision validation.
- [x] (2026-11-30) Implement owned registry discovery, registration and refresh.
- [x] (2026-11-30) Verify complete ReAct invocation and structured/error results, wire package/docs, and distill ADR decisions. All 180 `shikumi-tools` tests pass, `cabal build all` succeeds, and ADR-18 is recorded.
- [x] (2026-11-30) Tag and publish `shikumi-tools` 0.5.0.0 (tag `shikumi-tools-0.5.0.0`, https://hackage.haskell.org/package/shikumi-tools-0.5.0.0), recorded as CAP-47, and hand off to the Shikigami consumer.

## Surprises & Discoveries


2026-09-06 planning review: no `Baikai.Mcp` implementation was found in the Mori-located Baikai source. The existing plan assumed version bounds `>=0.2 && <0.3`; the actual shikumi-tools bound is `>=0.6 && <0.7`. Implementation remains pending external APIs, rather than being validated by a fake library shim.

2026-09-06 planning review: sanitization and truncation can merge distinct names, and prefix-based deletion cannot establish server ownership. The original collision-free claim was incorrect; explicit ownership and collision rejection replace it.

2026-11-30: dispatch could not let a transport failure escape. `runErasedOutput` turned every non-infrastructure `ShikumiError` a dynamic body threw into a `ToolRunFailed` observation, and `isInfraToolError` recognizes only budget and context-window exhaustion. A thrown MCP failure would therefore have become a model-visible "tool failed" line, inviting the model to repeat an uncertain call. Fixed with a per-tool `DynErrorPolicy` (see the Decision Log); this is a breaking change to `SomeTool`'s exported constructor.

2026-11-30: `ProviderError` with a retryable Baikai category counts as transient (`isTransient`). Reusing the client's underlying transport error (often `TransientError`) would let an outer retry of the program replay the tool. The adapter builds its own `OtherError`.

2026-11-30: a tools/call request on the wire carries the protocol `_meta` beside `name` and `arguments`. The real-connection test compares the parameters without it.

## Decision Log


Decision (2026-06-27, retained): the adapter forwards native tool names and raw JSON arguments to the server; the model sees adapter-owned `mcp__<server>__<tool>` names and the original input schema. Server validation remains authoritative.

Decision (2026-06-27, retained): a bound connection performs IO through a narrow adapter using `unsafeEff_` because `Program.Embed` only permits `LLM` and `Error ShikumiError`. Live remote actions are not replay-safe. Typed infrastructure errors bubble out; remote model-visible errors remain observations. Cancellation must remain cancellation, not be swallowed as a tool result.

Decision (2026-09-06, supersedes original dynamic-tool implementation ownership): `docs/plans/54-add-structured-resumable-react-history.md` owns generic `ToolOutput`, dynamic tools and rich dispatch. This adapter consumes them and has a hard dependency on that plan. It does not duplicate its output types or modify the legacy text dispatch contract.

Decision (2026-09-06, supersedes original result flattening): preserve structured JSON and all original extension blocks in `ToolOutput`. Its shared projection controls how providers see unsupported rich data; structured-only results must not become empty strings.

Decision (2026-09-06, supersedes original naming/refresh assumptions): reject collisions before changing a registry and retain exact ownership in an opaque MCP registry handle. Truncated names are not evidence of ownership. No fake `Baikai.Mcp` library or inferred release bound is acceptable.

Decision (2026-11-30): `SomeTool`'s dynamic constructor carries a `DynErrorPolicy`. `mkDynTool` keeps the typed-tool policy; `mkDynToolWith PropagateErrors` lets every thrown error escape dispatch. The alternatives were rejected: widening `isInfraToolError` would change typed tools, a new `ShikumiError` constructor would force a core release, and a Haskell exception would leave the typed error channel. `shikumi-tools` becomes 0.5.0.0.

Decision (2026-11-30): only a completed result and argument problems are observations. A completed result, including `isError`, becomes a `ToolOutput`. Arguments that are not an object, or that the client cannot mirror into headers, become `ToolArgsInvalid`. Every other outcome raises a non-retryable `ProviderError` naming the public and native tool and the delivery state: a request failure in any delivery state, descriptor drift (`-32020`), an output schema violation or an unverifiable output, a malformed result, or an unfinished interim result. This follows IR-1: protocol and transport failures belong in the infrastructure channel. Hosts that want another policy wrap `callTool` in their own `McpInvoke` closure.

Decision (2026-11-30): the planned `mcpToolsFrom`/`mcpTools`, `newMcpRegistry`, `mcpRegistryTools`, `registerMcpTools` and `refreshMcpTools` signatures are kept. Pure `registerMcpToolsFrom`/`refreshMcpToolsFrom` take an `McpDiscovery` so tests and hosts can register a listing they made themselves. `mcpToolNamed` gives the Shikigami consumer its own public names. `registerMcpTools` fails on an already-registered server, and `refreshMcpTools` fails on an unknown one. Server names whose sanitized segments match are rejected even when their tool names differ. `unregisterMcpTools` and `mcpRegistryOwner` were added for connection teardown and ownership queries.

## Outcomes & Retrospective


2026-11-30: the adapter is implemented against the released `baikai-mcp` 0.1.0.0 as `shikumi-tools` 0.5.0.0, awaiting publication. `Shikumi.Tool.Mcp` adapts descriptors as dynamic tools and keeps native names, argument objects, text, images, structured content (a present `null` included) and other blocks. Tool-reported errors stay model-visible; every other failure ends the loop once, without a retry. `McpRegistry` tracks which server owns each name, rejects collisions before any change, and refreshes one server at a time.

`shikumi-tools/test/McpAdapterSpec.hs` adds 21 tests, and all 180 tests in the package pass. Three of them run over a real `baikai-mcp` connection to an in-memory 2026-07-28 stdio server:

- A scripted ReAct run discovers `echo`, `add` and `flaky`, calls `mcp__fixture__echo` and submits a typed answer. The server receives the native name and the argument object unchanged. The next model request offers the original schemas and carries the text and structured result under the matching call ID.
- `add` returns structured-only output that is checked against its declared output schema.
- `flaky` drops the connection mid-call. That ends the run with a non-transient error after exactly one call and one model request.

`cabal build all` succeeds, and the existing typed-tool and dynamic-tool tests pass unchanged. ADR-18 records the naming, ownership and failure boundaries. The user guide's "Dynamic and remote tools" section documents the connection-owned usage and refresh flow.

Released as `shikumi-tools` 0.5.0.0 on 2026-11-30 and recorded as [CAP-47](../capabilities/remote-mcp-tools.md). The Shikigami consumer binds approved descriptors through `mcpToolNamed`, and its own invocation closure decides the outcome policy.

## Context and Orientation


`shikumi-tools/src/Shikumi/Tool.hs` exposes `mkDynTool` and `runToolCallOutput`. `shikumi-tools/src/Shikumi/Tool/Output.hs` preserves structured content and extension blocks. The generic tool-output prerequisite is complete. See [its acceptance evidence](54-add-structured-resumable-react-history.md).

Mori identifies the provider dependency as `mori://shinzui/baikai`; curated documentation is `mori://shinzui/baikai/docs/tools`. Core `ToolResult` can carry text/image blocks and an error flag, but current provider mappings reject image tool results. The shared shikumi output representation also stores `structuredContent :: Maybe Value` and `extensionBlocks :: [Value]`. This is why the adapter must not promise universal multimedia delivery. Source artifact URI coverage is pending: the corresponding Baikai files are project-relative `baikai/src/Baikai/Message.hs` and `baikai/src/Baikai/Content.hs` under canonical project `mori://shinzui/baikai`.

Hard external dependencies are `mori://shinzui/baikai/plans/30-mcp-transport-and-json-rpc-client-core` and `mori://shinzui/baikai/plans/31-mcp-tool-discovery-and-invocation`. They own connection lifecycle, tool listing and invocation. Their interfaces are requirements below, not claims that code currently exists. [ADR-1](../adr/0001-use-profile-governed-architecture-decisions.md) now governs decision records: allocate stable ADR-N handles, preserve decision/provenance metadata, update the bundle index/log, and run `just check-adr`. No earlier feature-specific ADR was found during the initial review. Record result ownership, naming and side-effect boundaries as an ADR during implementation.

## Plan of Work


### Milestone 1: verify dependencies and adapt one real tool type


Resolve both external plans with Mori, read their delivered source and verify the package version on Hackage against upstream release tags before selecting any bound. Require actual exported MCP types and functions for connection name, listing, invocation, native name, input schema, optional description, content blocks, optional structured content and error flag. If structured content is absent, report that external dependency as incomplete and do not claim full acceptance. Do not expose production imports that require a test-only shim. Independent pure name/projection helpers can be developed without falsely marking the transport dependency complete.

Create `shikumi-tools/src/Shikumi/Tool/Mcp.hs`. `mcpToolFor` accepts a server identity, advertised real tool value and a bound invocation closure. Pass original arguments/native names unchanged; use `mkDynTool` for runtime schemas. Map normal content into `ToolOutput`, preserve structured JSON as its own field, keep unsupported original blocks as JSON extension values, and preserve error flags even when content is empty. Remote errors become a rich error result visible to the model; malformed arguments remain `ToolError`. Transport failures become `ShikumiError` without replaying the tool. Add `shikumi-tools/test/McpAdapterSpec.hs` using real dependency types with scripted closures. One successful text result, one structured-only result and one error result must pass the package test command below.

### Milestone 2: checked names and exact ownership


Generate names by ASCII sanitization of server/tool segments, prefixing `mcp__`, and applying a documented 64-character ceiling. Validate the complete discovered set against duplicates, already registered names and existing server identities before constructing any registry. Reject collisions with `McpAdapterError` including both original identities; never silently disambiguate or overwrite. Test servers `a.b` and `a_b`, native names that sanitize identically, names identical after truncation, delimiter-containing names and collisions with manually registered tools.

Introduce opaque `McpRegistry` containing the materialized `ToolRegistry`, immutable local tool set and a map from exact server identity to registered native/public names and tools. Construct it once from an existing registry. Registration and refresh consume/return this handle; expose a read-only `mcpRegistryTools` accessor for the agent. Do not infer ownership from prefixes and do not allow mutation of the materialized registry outside this handle. Run the package tests: a collision returns an error and leaves the caller's previous handle unchanged.

### Milestone 3: discovery and atomic refresh


Implement `mcpToolsFrom` as the connection-free seam over actual advertised types, and `mcpTools` as the listing wrapper. Implement registration and refresh against `McpRegistry`. Discover and validate the complete replacement set before returning a new registry. Refresh replaces only the exact server entry in the ownership map; unrelated tools remain intact. A discovery failure returns an error with the previous handle untouched. Multiple calls with identical discovery produce the same public names and ownership state.

A caller supplies the live connection; this module never opens or closes it. For MCP 2026-07-28 a caller may opt into `subscriptions/listen` and receive `notifications/tools/list_changed`, or explicitly request fresh discovery. Only replace a registry between sessions. The declared-tool consumer discovers under fresh authority per page, binds approved native descriptors through the single-tool seam and keeps its overlay names and pinned schema. It may then start a new validated agent session with the new schemas; do not mutate schemas inside a checkpointed ReAct session. Verify removed tools disappear, retained/new tools behave correctly, and similarly named servers and ordinary local tools remain untouched.

### Milestone 4: integration, documentation and consumer contract


Expose `Shikumi.Tool.Mcp`, register McpAdapterSpec in `shikumi-tools/shikumi-tools.cabal` and the existing test entry point, and adjust dependencies only after release verification. Run a real scripted ReAct conversation using the shared rich dispatch/session API: discover `echo` and `add`, invoke prefixed `echo`, inspect its preserved native arguments and structured result in the next model request, and submit a typed answer. Test recoverable server error versus bubbling transport failure and ensure an uncertain failed call executes once.

Document a complete connection-owned usage example and refresh flow under `docs/user/`. Coordinate the handle-returning interface with dependent `mori://shinzui/shikigami/plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider`; the original proposed bare-registry signature cannot safely support ownership. Record that required consumer adjustment in the external master plan during implementation when that work is authorized. Complete local tests and full build before declaring this adapter ready.

## Concrete Steps


Run from the repository root:

```bash
mori registry show shinzui/baikai --full
mori registry docs shinzui/baikai
mori path mori://shinzui/baikai/plans/30-mcp-transport-and-json-rpc-client-core
mori path mori://shinzui/baikai/plans/31-mcp-tool-discovery-and-invocation
nix develop .#ghc9124 -c cabal build shikumi-tools
nix develop .#ghc9124 -c cabal test shikumi-tools
nix develop .#ghc9124 -c cabal build all
```

Read the resolved dependency sources, check Hackage and release tags, and record the verified release before changing bounds. Planning verification returned artifact-not-found for the external master, C1/C2 plans, and declaration-layer consumer URI. Keep these intended canonical references; their current resolution is unverified. A URI resolution failure may require a registry refresh; it does not authorize guessing an API. Successful tests report the shikumi-tools suite passing including McpAdapterSpec. If MCP source is still absent, record the unmet prerequisite and retain working independent changes without a fake library dependency.

## Validation and Acceptance


A scripted two-tool discovery and complete agent invocation proves the public capability. The model sees prefixed names and original schemas; the server closure receives the native name and identical JSON arguments; the next request contains matching call IDs and nonempty structured-only output. Mixed text, structured JSON, images and unknown extension blocks are preserved locally; provider limitations are explicit and no block is silently dropped.

Collisions from sanitization/truncation, duplicate discovery entries and collisions with local tools all fail before registry replacement. Refresh changes exactly one owner's tools, remains idempotent for identical input, and preserves the old state after failed discovery. Remote `isError` remains model-visible, transport failures bubble once, cancellation propagates, and no adapter-level automatic replay occurs. Legacy typed tools continue passing their existing tests. Passing helper tests alone does not satisfy acceptance while real released MCP APIs remain unavailable.

## Idempotence and Recovery


Registry construction and replacement return new immutable handles. Retain the previous handle until discovery, validation and construction all succeed. Duplicate refresh notifications are harmless. Tool execution itself may have remote side effects and is not idempotent; uncertain outcomes require caller reconciliation rather than automatic retries. A checkpoint cannot prove whether a tool completed during an interrupted exchange. Connection setup and shutdown remain the caller's responsibility.

## Interfaces and Dependencies


The hard local prerequisite is `docs/plans/54-add-structured-resumable-react-history.md`. Consume its `ToolOutput` with `result :: Baikai.ToolResult`, `structuredContent :: Maybe Value`, `extensionBlocks :: [Value]`, `mkDynTool` and `runToolCallOutput`; do not create a second rich-output representation. It owns message projection and typed compatibility.

External C1/C2 must provide an opaque connection, exact server identity, `listTools`, `callTool`, advertised input schema, native names, result content/structuredContent/error flag and typed transport failures. Confirm final symbols against their source rather than treating proposed `Baikai.Mcp.Client`/`Baikai.Mcp.Tool` names as implemented. The adapter must expose `McpAdapterError` for collision, discovery and configuration errors; `mcpToolFor` and `mcpToolsFrom` accept connection-bound calls for hermetic tests.

The planned lifecycle functions are `newMcpRegistry :: ToolRegistry -> McpRegistry`, `mcpRegistryTools :: McpRegistry -> ToolRegistry`, `registerMcpTools :: McpConnection -> McpRegistry -> IO (Either McpAdapterError McpRegistry)` and `refreshMcpTools` with the same type. `McpConnection` denotes the actual upstream opaque type once delivered. The returned handle makes the ownership map available on the next refresh. `mcpToolsFrom` returns checked tool descriptors with native/public identities, and `mcpToolFor` returns either an adapter error or a dynamic tool.

Use existing `aeson`, `text`, `containers`, `vector`, `effectful` and Baikai dependencies. Keep arbitrary IO embedding isolated to invoking the caller-owned connection and translate synchronous transport faults consistently; never catch asynchronous cancellation indiscriminately. The external declaration-layer consumer remains `mori://shinzui/shikigami/plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider`.

Revision (2026-09-06): refreshed the entire pending plan against current source, retained intention and external master identity using canonical Mori URIs, moved generic output ownership to plan 54, preserved structured results, replaced unsafe name/refresh assumptions with explicit ownership, and removed the speculative shim/release-bound pathway.

Revision (2026-09-06): linked the newly bootstrapped ADR bundle and its authoring/check contract; implementation status is unchanged.

Revision (2026-11-30). Confirmed the rich-output dependency is delivered and aligned discovery and the remote consumer with the July protocol and the existing declared-tool provider.
