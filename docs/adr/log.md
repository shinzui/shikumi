# Bundle Update Log

## 2026-12-28

* **Update**: ADR-14: automatic tool-protocol selection reads the first-party table only for sessions started with an explicit model; legacy and model-free sessions fall back to prompt.

* **Update**: ADR-6: pin a session's tool protocol at construction, keep one engine with result types that hold only reachable cases, and leave model routing to the caller.

## 2026-12-02

* **Update**: ADR-19 records the side-question reflection search rule (best-mean parent, every new cleaned list measured on search examples, ties to fewer questions then the earliest) and the treatment of proposed text as untrusted input. ADR-5 points to it for the reflection search's place in the shared session.


* **Added**: ADR-20 records scoped model pinning: `withModel` realizes a scope's requests once for the pinned model and marks them, `routeLLM` passes marked requests through, and unmarked requests are unchanged.


* **Update**: ADR-19: record the one-standard-error penalty rule, the per-output selection rule, and the clearing of thresholds and weights under a combiner.


* **Update**: ADR-5: describe the side-question optimizer's use of the search session: replay for every pass, local answer fixing, one decision node run once per example, the returned program measured on check examples, and fallback on a budget stop.

* **Update**: ADR-19: record that combiners are fitted by in-repository solvers with an unpenalized intercept and unstandardized features, so weights differ from scikit-learn's.

## 2026-12-01
* **Added**: ADR-19: ask yes/no side questions in the decision request (entering request identity) and apply per-field combiners locally after retrieval; ADR-15 points to it.

## 2026-11-30
* **Added**: ADR-18: adapt remote MCP tools as dynamic tools with adapter-owned names, model-visible tool errors, non-retryable infrastructure failures and per-server name ownership.

## 2026-11-19
* **Decision**: Record ADR-17: digested evidence envelopes, holdout isolation, ordered-outcome record/replay, and the fixed conclusion order for promotion reports. ADR-5 now points to ADR-17 for sealed datasets, the protected holdout and promotion reports.

## 2026-11-03
* **Update**: Revise ADR-13–15 for acknowledged evidence and atomic judgment streams; add ADR-16 for observer failure, retry provenance and cancellation boundaries.

## 2026-10-25
* **Update**: Distill ADR-14 judgment routing and ADR-15 generative evidence/schema/demo boundaries; clarify ADR-5 accepted selection frontier.
* **Update**: Extend ADR-5 for ReAnchor replay placement, held-out selection and accepted reservation reporting.
* **Update**: Extend ADR-15 with local settings, persistent Params compatibility and evidence normalization.
* **Update**: Amend ADR-12 for judgment-only request defaults and ADR-15 for structured evidence routing and compiler parity.
* **Added**: ADR-15: derive decision answers locally from probability evidence and preserve judgment schema and state boundaries.

## 2026-09-30
* **Added**: ADR-14: separate schema enforcement from tool-calling capability; CLI transports route natively.

## 2026-09-08
* **Update**: Extend ADR-9 with released-adapter loopback fixtures, bounded worker cleanup, consumer test ownership and explicit live gates.
* **Update**: Added ADR-13 for bounded transport billing, separate logical accounting, and explicit uncertainty.
* **Added**: ADR-12: fill-only request defaults, effective request ordering and evidence cache bypass.
* **Update**: Extend completed-session decision with reasoning-safe version-2 continuation, summary and restart boundaries.
* **Added**: ADR-11: Preserve provider errors and centralize retry policy.

## 2026-09-07
* **Update**: ADR-10: record explicit output serialization for Field wrappers, verified by the adapters example build.
* **Added**: ADR-10: bounded schema-guided XML fragments and structured demonstration compatibility.
* **Update**: Added ADR-9: centralize the internal offline harness and diverse fixture ownership.
* **Decision**: Record ADR-8: trusted typed recipe registries, shared finite search and exact experimental artifact restoration.
* **Decision**: Record ADR-7: invocation-local recursive sessions, bounded observations and exact logical subquery admission.
* **Update**: ADR-6: Share proposal and checkpoint parsing and preserve error flags in text projections.
* **Added**: ADR-6: Preserve completed ReAct exchanges in versioned sessions.
* **Update**: Refine ADR-5 with admission-time per-example collectors and executable training-screen semantics.
* **Update**: Add ADR-5 for shared optimizer admission, validation objectives, and diagnostic reporting.
* **Update**: Record indexed feedback, explicit attribution, redaction, and typed failure boundaries.
* **Decision**: Record ADR-3: validated per-node bootstrap mapping, selection and legacy compatibility.
* **Decision**: Record ADR-2: template-owned capture codecs and isolated invocation evidence with rejection lineage.
* **Adoption**: Bootstrap the shared architecture-decision profile and record ADR-1.
