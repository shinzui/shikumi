---
type: Architecture Decision Record
title: Adapt remote MCP tools through an owned registry
description: Surface Model Context Protocol tools as dynamic tools with adapter-owned names, keep tool-reported errors model-visible, end the loop on every other failure without replay, and track name ownership per exact server.
docId: ADR-18
status: Accepted
date: 2026-11-30
timestamp: 2026-11-30T23:55:00Z
generated:
  by: agent:anthropic/claude-opus-5-5
  at: 2026-11-30T23:55:00Z
---

# Adapt remote MCP tools through an owned registry

## Context

Remote Model Context Protocol (MCP) servers advertise tools whose input schemas arrive
at run time, so they cannot become typed `Tool i o` values. Baikai's released client,
`mori://shinzui/baikai/packages/baikai-mcp`, lists descriptors, invokes a call bound to
the descriptor the host approved and reports every failure with a delivery state:
not sent, answered, or uncertain (the tool may have run). It never retries. Shikumi
already has a rich dynamic-tool seam: `mkDynTool` with a lossless `ToolOutput`
([plan 54](../plans/54-add-structured-resumable-react-history.md)).

Dispatch turns most errors a tool body throws into a `ToolRunFailed` observation, so
the model can try again. For a remote call whose outcome is uncertain, that invites the
model to repeat a side effect. Names are also shared: several servers and local tools
end up in one `ToolRegistry`, whose `mkRegistry` silently keeps the last tool on a name
clash. Sanitizing and truncating server and tool names can merge distinct identities.
A name's prefix therefore cannot prove which server it belongs to.

## Decision

`Shikumi.Tool.Mcp` adapts one descriptor into a dynamic tool. The model sees an
adapter-owned name, `mcp__<server>__<tool>` sanitized to ASCII letters, digits, `_` and
`-` and cut to 64 characters, together with the original description and input schema.
A caller-chosen public name, for example a host's overlay name, goes through the same
single-tool seam. The server receives its native name and the model's argument object
unchanged; its own validation stays authoritative.

A completed result becomes a `ToolOutput`. Text and decodable images are native
blocks. Structured content, including a present `null`, is its own field, and every
other block keeps its original JSON. A result the tool marked `isError` stays a
model-visible error, even when empty. Arguments that are not an object, or that cannot
be mirrored into required headers, are a `ToolArgsInvalid` observation; nothing was
sent. Everything else is an infrastructure failure. That covers a failed or refused
request, descriptor drift, an output that violates or escapes its declared contract,
a malformed result and an unfinished interim result. Each raises a non-retryable
`ProviderError`, because an outer retry of the program would run the tool again. A
call is therefore sent at most once. Asynchronous exceptions, including cancellation,
pass through.

To let those errors escape dispatch, `SomeTool`'s dynamic constructor carries a
`DynErrorPolicy`. `mkDynTool` keeps the typed-tool policy (`ObserveRecoverableErrors`).
`mkDynToolWith PropagateErrors` lets every thrown error escape, for bodies that return
each model-visible failure as a value. The policy is in `shikumi-tools`, not in
`ShikumiError`, so typed tools and the core error type are unchanged.

`McpRegistry` is an immutable handle. It holds the caller's local tools, the tools each
exact server name contributed, and the materialized `ToolRegistry`. Registration and
refresh validate the whole replacement before returning a new handle. They reject a
repeated native tool, a name already held by a local tool or another server's tool,
and two server names that sanitize to the same segment. They never disambiguate or
overwrite. A refresh replaces exactly one server's entry. Connections stay the
caller's: the adapter never opens, closes or re-lists on its own. A host replaces an
agent's registry only between sessions, because a checkpointed session refuses a
changed tool set.

## Consequences

Adding the policy field changes `SomeTool`'s exported constructor, so this ships as
`shikumi-tools` 0.5.0.0. Code that only uses `mkDynTool` is unaffected. Because
`shikumi-tools` depends on `baikai-mcp`, its users build the MCP client even if they
never connect to a server.

A host that wants a different outcome policy wraps the client's `callTool` in its own
invocation closure before adapting. One example is accepting outputs whose schema the
client cannot check; the adapter's own policy stays fixed. Ownership queries use the
handle (`mcpRegistryOwner`), never a name prefix. The declared-tool consumer,
`mori://shinzui/shikigami/plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider`,
binds approved descriptors through the single-tool seam under its own names instead of
receiving a bare registry.
