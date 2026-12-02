---
type: Architecture Decision Record
title: Pin a model for a scope beneath ambient routing
description: Let withModel route the requests of a lexical scope to a chosen model by realizing them once for that model and marking them, so the ambient router passes them through and request defaults follow the pinned model while unmarked requests are unchanged.
docId: ADR-20
status: Accepted
date: 2026-12-02
timestamp: 2026-12-02T12:00:00Z
generated:
  by: agent:anthropic/claude-opus-5-5
  at: 2026-12-02T12:00:00Z
---

# Pin a model for a scope beneath ambient routing

## Context

`runRouting` gives a whole run one ambient model, and `routeLLM` realizes each
request for it: wire options, native schema and the continuation check
([ADR-14](0014-separate-schema-enforcement-from-tool-calling-capability.md)).
Request defaults are filled beneath the router for the routed model
([ADR-12](0012-apply-request-defaults-before-cache-and-observation.md)). Some
runs need two models at once. The side-question search
([ADR-19](0019-ask-side-questions-in-the-decision-request-and-combine-locally.md))
runs a judgment-only student and asks a generative model to reflect on its
mistakes. A nested `runRouting` cannot do this: the ambient router sits outside
the program, so an inner routing effect is never consulted.

## Decision

`Shikumi.Routing.withModel model action` interposes on `LLM` for the duration of
`action`. Each request made inside it is realized for `model` exactly as
`routeLLM` would realize it (`translateForWire`, then
`validateRequestContinuation`), marked with a private metadata key, and re-sent
with `model`. `routeLLM` passes a marked request through untranslated after
removing the mark; `translateForWire` also strips it. A marked request is never
translated twice, so an outer `withModel` passes an inner one's request through
and the innermost scope wins.

Requests without the mark are routed exactly as before; no existing routing,
cache-key or request-default expectation changes. Interpreters beneath the
router see the pinned model, so request defaults and capability selection follow
it. `withModel` chooses a model only: provider configuration, credentials, retry,
rate-limit and budget policies come from the installed interpreters and apply to
pinned requests like any others.

## Consequences

Part of a run can use a different model with no change to `runProgram`'s
signature or to `Program` values. Optimizers take an optional model for their
reflection calls and wrap those calls in `withModel`. A scope is lexical, so it
cannot leak into requests made after it. A pinned scope used without `routeLLM`
leaves the private mark in the request's metadata.
