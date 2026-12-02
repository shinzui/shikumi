---
okf_version: "0.2"
---

# Files

- [profile.dhall](profile.dhall)

# Architecture Decision Record

- [Use profile-governed architecture decisions](0001-use-profile-governed-architecture-decisions.md) - Keep durable Shikumi decisions in a flat OKF bundle with stable ADR handles and strict profile validation.
- [Keep capture codecs in templates and isolate observations](0002-keep-capture-codecs-in-templates-and-isolate-observations.md) - Capture typed predictor values with explicit template-owned codecs and retain invocation evidence with failed-scope rejection lineage.
- [Validate bootstrap demonstrations at student nodes](0003-validate-bootstrap-demonstrations-at-student-nodes.md) - Recover accepted teacher invocations into explicit student-node pools with schema preflight and target decoding rather than broadcasting outer examples.
- [Separate feedback attribution from execution evidence](0004-separate-feedback-attribution-from-execution-evidence.md) - Preserve indexed failed executions while requiring explicit node attribution and bounded redacted reflection evidence.
- [Own optimizer admission and diagnostic reports in search sessions](0005-own-optimizer-admission-and-diagnostic-reports-in-search-sessions.md) - Separate shared operation admission and candidate lifecycle from search algorithms and validation objective selection.
- [Preserve completed ReAct exchanges in versioned sessions](0006-preserve-completed-react-exchanges-in-versioned-sessions.md) - Keep rich tool results and full assistant exchanges in validated checkpoints while compacting only the provider-facing history.
- [Bound recursive sessions at the LLM operation boundary](0007-bound-recursive-sessions-at-the-llm-operation-boundary.md) - Keep documents and variables private to an invocation and distinguish exact logical subquery admission from optimistic model spending.
- [Restore typed structures through trusted recipe registries](0008-restore-typed-structures-through-trusted-recipe-registries.md) - Select finite typed implementations with shared validation and restore experimental artifacts through caller-owned registry identity and revisions.
- [Centralize offline harness and diverse fixtures](0009-centralize-offline-harness-and-diverse-fixtures.md) - Own reusable offline LLM interpreters and nontrivial fixture shapes in an internal package below consumer libraries and tests.
- [Use bounded schema-guided XML fragments](0010-use-bounded-schema-guided-xml-fragments.md) - Decode a bounded XML vocabulary through the existing typed decoder and use JSON serialization for structured XML demonstrations.
- [Preserve provider errors and centralize retry policy](0011-preserve-provider-errors-and-centralize-retry-policy.md) - Preserve structured transport failures and share terminal refusal policy across blocking and streaming calls.
- [Apply request defaults before cache and observation](0012-apply-request-defaults-before-cache-and-observation.md) - Fill a finite set of invocation-scoped request preferences after routing and bypass memoization whenever evidence is requested.
- [Separate transport billing from logical usage](0013-separate-transport-billing-from-logical-usage.md) - Observe bounded run-local transport attempts independently of logical call usage and preserve billing uncertainty without inventing attribution.
- [Separate schema enforcement from tool-calling capability](0014-separate-schema-enforcement-from-tool-calling-capability.md) - Derive native-schema routing from Baikai's declared structured-output support while keeping provider-native tool calling on its own first-party table.
- [Derive decision answers from probability evidence](0015-derive-decision-answers-from-probability-evidence.md) - Keep closed decision domains, probability evidence, local answer derivation and provider-facing judgment schemas separate.
- [Acknowledge provider evidence before retry or return](0016-acknowledge-provider-evidence-before-retry-or-return.md) - Deliver original attempt evidence through a separate effectful acknowledgement boundary before retry, failure or successful return.
- [Seal production evidence and decide promotion by replayable reports](0017-seal-production-evidence-and-decide-promotion-by-replayable-reports.md) - Wrap evidence datasets, programs, policies, recordings and comparison reports in digested envelopes, isolate the protected holdout, and decide comparisons by a fixed order from replayable inputs.
- [Adapt remote MCP tools through an owned registry](0018-adapt-remote-mcp-tools-through-an-owned-registry.md) - Surface Model Context Protocol tools as dynamic tools with adapter-owned names, keep tool-reported errors model-visible, end the loop on every other failure without replay, and track name ownership per exact server.
- [Ask side questions in the decision request and combine locally](0019-ask-side-questions-in-the-decision-request-and-combine-locally.md) - Store yes/no side questions and per-field combiners in a decision node's Params, ask the questions in the node's one request so they enter request identity, and apply combiners locally after retrieval on every evidence route without exposing side answers in the typed output.
- [Pin a model for a scope beneath ambient routing](0020-pin-a-model-for-a-scope-beneath-ambient-routing.md) - Let withModel route the requests of a lexical scope to a chosen model by realizing them once for that model and marking them, so the ambient router passes them through and request defaults follow the pinned model while unmarked requests are unchanged.
