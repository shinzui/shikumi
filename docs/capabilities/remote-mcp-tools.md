---
title: "Remote MCP tools in the tool registry"
type: Capability
description: "Register Model Context Protocol server tools beside local tools under owned, collision-checked names, and let a ReAct agent call them without replaying uncertain calls."
generated:
  by: agent:anthropic/claude-opus-5-5
  at: "2026-11-30T23:59:00Z"
capabilityId: CAP-47
provider: mori://shinzui/shikumi
status: shipped
stability: experimental
since: "0.5.0.0"
packages:
  - shikumi-tools
interface:
  - Shikumi.Tool.Mcp
  - Shikumi.Tool
requires:
  - CAP-28
evidence:
  - kind: test
    resource: shikumi-tools/test/McpAdapterSpec.hs
    proves: Over a real baikai-mcp connection, a scripted ReAct run discovers prefixed tools, forwards native names and arguments unchanged, sees structured results, and ends after exactly one call when the connection drops mid-call; name collisions are rejected before any registry change and refresh replaces one server's tools.
---

# Remote MCP tools in the tool registry

A caller with a live connection from `mori://shinzui/baikai/packages/baikai-mcp`
registers a server's tools in an `McpRegistry`. Each tool becomes a [runtime-registered
tool](rich-tool-outputs.md) named `mcp__<server>__<tool>`, with the server's own input
schema. Calls send the server's native name and the model's argument object unchanged.
Results keep text, images, structured content and other blocks. A tool-reported error
is visible to the model. Every other failure ends the run with a non-retryable error,
so an uncertain call runs at most once. The decision is
[ADR-18](../adr/0018-adapt-remote-mcp-tools-through-an-owned-registry.md).

## Limits

- The caller opens and closes connections and decides when to refresh; replace an
  agent's registry only between sessions.
- Colliding names are rejected, never renamed. Use `mcpToolNamed` to choose names.
- Outputs that break or escape their declared schema end the run. A different policy
  needs a caller-supplied invocation closure.
- Providers may still refuse image tool results.
