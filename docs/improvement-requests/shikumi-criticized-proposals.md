---
title: "Evaluate competing actant explanations against a pinned evidence selection"
type: Improvement Request
description: "Evaluate candidate and critic programs on conflicting evidence."
timestamp: "2026-11-26T14:45:23Z"
generated:
  by: codex-cli/gpt-6.2-astra
  at: "2026-11-26T14:45:23Z"
requestId: IR-6
status: proposed
reviews: []
origin: mori://shinzui/shikumi
dependencies:
  - ref: mori://shinzui/kansoku/okf/improvement-requests/concepts/IR-22
    kind: integration
    reason: Verify the upstream contract against the owner scenario.
acceptanceCriteria:
  - id: AC-1
    statement: "Retain incompatible explanations, missing evidence and evaluation revision in a typed result."
    verification: "Run a held-out delay fixture with a vendor confounder and missing testimony. Check that both explanations survive and neither is accepted automatically."
links:
  - mori://shinzui/kikan/docs/estuarine-framework
  - mori://shinzui/kikan/masterplans/5-operationalize-the-estuarine-framework-across-kikan-bounded-contexts
  - mori://shinzui/kikan/okf/use-cases/concepts/UC-44
---

# Evaluate competing actant explanations against a pinned evidence selection

## Context

Shikumi owns evaluated programs. Handan can supply a named critic. The portfolio identified this behavior under `shikumi-criticized-proposals` in mori://shinzui/kikan/masterplans/5-operationalize-the-estuarine-framework-across-kikan-bounded-contexts.

## Requested change

Produce typed candidate and critic results with program/model revisions, supporting and opposed evidence, alternatives and abstention. Preserve disagreement across runs and distinguish unavailable evidence from negative findings.

## Acceptance

Run a held-out delay fixture with a vendor confounder and missing testimony. Check that both explanations survive and neither is accepted automatically.

## Dependencies

mori://shinzui/kansoku/okf/improvement-requests/concepts/IR-22.

## Non-goals

Shikigami owns continuous scheduling and Keiei accepts meaning.
