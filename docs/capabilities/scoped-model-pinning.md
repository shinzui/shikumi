---
title: "Scoped model pinning"
type: Capability
description: "Run part of a program on a different model from the ambient one by wrapping it in withModel, with requests realized for the pinned model and request defaults following it."
generated:
  by: agent:anthropic/claude-opus-5-5
  at: "2026-12-02T12:00:00Z"
capabilityId: CAP-48
provider: mori://shinzui/shikumi
status: shipped
stability: experimental
since: "0.6.0.0"
packages:
  - shikumi
interface:
  - Shikumi.Routing
requires:
  - CAP-4
evidence:
  - kind: test
    resource: shikumi/test/RoutingSpec.hs
    proves: Requests inside a withModel scope reach the base interpreter with the pinned model and options realized for it, nested scopes use the innermost model, and requests outside every scope are unchanged.
  - kind: test
    resource: shikumi/test/RequestDefaultsSpec.hs
    proves: A pinned model's requests receive that model's request defaults rather than the ambient model's.
  - kind: test
    resource: shikumi-optimize/test/SideQuestionsSearchSpec.hs
    proves: In one run, reflection requests pinned to a generative model reach that model while the student's decision requests stay on the ambient judgment-only model.
  - kind: guide
    resource: docs/user/effects-and-runtime.md
    proves: Documents where to install withModel, its lexical scope, nesting and limits.
---

# Scoped model pinning

`withModel` runs part of a program on a different model from the ambient one
that [CAP-4](resilient-runtime-routing.md) supplies. A typical use is a
generative reflection or judge model beside a judgment-only student in the same
run.

The scope is lexical: it covers the requests made inside the wrapped action and
nothing after it. When scopes nest, the innermost model wins. Each request in
the scope is realized once for the pinned model, exactly as the ambient router
would realize it (wire options, native schema, the continuation check), marked,
and passed through the ambient router untranslated. Request defaults and
capability selection beneath the router therefore follow the pinned model.
Requests outside every scope are unchanged. The decision is
[ADR-20](../adr/0020-pin-a-model-for-a-scope-beneath-ambient-routing.md).

## Limits

- It chooses a model only. Provider configuration and credentials still come
  from the installed interpreter.
- Retry, rate-limit and budget policies apply to pinned requests like any others.
- Install it inside `routeLLM`, which removes the pinned mark before transport.
