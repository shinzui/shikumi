---
title: "Resumable ReAct sessions with versioned checkpoints"
type: Capability
description: "Drive a ReAct agent as an explicit session value that can be checkpointed to JSON, restored in a later process, compacted, and continued without losing completed tool exchanges or native call identity."
generated:
  by: claude/opus-5
  at: "2026-09-08T19:15:51Z"
capabilityId: CAP-29
provider: mori://shinzui/shikumi
status: shipped
stability: experimental
since: "0.4.0.0"
packages:
  - shikumi-tools
interface:
  - Shikumi.Agent.History
  - Shikumi.Agent.ReAct
requires:
  - CAP-18
  - CAP-25
evidence:
  - kind: test
    resource: shikumi-tools/test/AgentHistorySpec.hs
    proves: Sessions append completed exchanges, validate tool calls, encode and decode as version-2 checkpoints while still reading version 1, and reject malformed or inconsistent histories.
  - kind: test
    resource: shikumi-tools/test/AgentHistorySpec.hs
    proves: An explicit first-party model selects native tools under automatic configuration, checkpoints keep their protocol across restore, conflicting protocols and mismatched routes fail before any request or tool, and step and run results report every way a session can stop.
  - kind: test
    resource: shikumi-tools/test/ResponsesIntegrationSpec.hs
    proves: Routed sessions preserve original native call IDs and reasoning items through checkpoint bytes, validate the final submission, and reject a continuation whose routed model or API does not match.
  - kind: example
    resource: shikumi-tools/test/ReActSessionExample.hs
    proves: Runnable sessions checkpoint, restore and complete against a scripted model, including a session program that answers in two exchanges and one that resumes after exhausting its iteration limit without repeating tools.
  - kind: guide
    resource: docs/user/resumable-react-sessions.md
    proves: Documents session construction, checkpoint versioning, compaction safety, and restart-from-summary for consumers.
---

# Resumable ReAct sessions with versioned checkpoints

Where [CAP-18 native and prompt-protocol ReAct agents](react-agents.md) runs an
agent loop to completion inside one call, this capability exposes the loop's
state as an explicit `ReActSession` value. A consumer starts a session, advances
it one exchange at a time, encodes it to JSON, stores it, and continues it in a
different process. `reactSession` and `reactSessionWithModel` package the same run as
a [CAP-2 Program](composable-program-values.md).

A session fixes its tool protocol when it starts. Given an explicit model, automatic
configuration selects native tool calls for first-party HTTP hosts and the prompt
protocol elsewhere. The checkpoint keeps that choice. `advanceSessionStep` reports a
completed exchange, a rejected proposal, a spent iteration limit or an accepted answer;
`runSessionOutcome` and the programs report an answer or exhaustion. Each result carries
the checkpoint to save.

Checkpoints are versioned. This release writes version 2 — the reasoning-safe
format — while still reading version 1, so an existing stored checkpoint keeps
working. A session records *completed exchanges*: an assistant turn together
with the tool outputs answering it, never a half-dispatched turn. Original
native call IDs are preserved across the round trip, which is what lets a
provider match a restored tool result to the call it answered.

Continuation is guarded rather than assumed. Before dispatch, a session whose
origin or prompt prefix does not match is rejected via
[CAP-25 reasoning continuation guards](reasoning-continuation-guards.md), so a
checkpoint captured against one model or prompt cannot be silently resumed
against another. Compaction is likewise explicit: `compactionSafe` reports
whether a session may be compacted, and unsafe compaction is deferred rather
than performed. `restartSessionFromSummary` offers a pure restart when
continuation is not available.

## Limits

- Registries and handler closures stay caller-owned. A checkpoint stores history
  and identity, not the tools; restoring a session means supplying the same
  registry again.
- Without an explicit model, automatic configuration selects the prompt protocol, even
  inside a routing scope.
- A session does not route its calls. The caller's router must supply the model the
  session was started with.
- Compaction is refused, not forced, when reasoning state makes it unsafe. A
  session that cannot be compacted may need a summary restart instead.
- Version 2 is written and versions 1 and 2 are read; older readers cannot read
  a version-2 checkpoint.
- A checkpoint is not provider attestation. Restoring proves the history matches,
  not that the provider still holds any server-side state.
