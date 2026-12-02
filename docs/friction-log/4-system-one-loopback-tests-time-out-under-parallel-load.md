---
type: Friction Entry
title: "System One loopback tests time out under parallel load"
description: "The shikumi-tools loopback fixtures use a 1000 ms TypeSafe timeout, so under a busy machine and tasty's default parallelism several lifecycle cases fail with a transient timeout unrelated to the change under test."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T05:44:31Z"
frictionId: FRIC-4
status: "promoted"
impact: slowdown
kind: environment
origin: "mori://shinzui/shikumi"
affects: "mori://shinzui/shikumi"
plan: "docs/plans/71-ask-side-questions-and-combine-their-evidence-in-decision-programs.md"
workaround: "cabal test shikumi-tools --test-options='-j1' passes all 181"
promotedTo: "mori://shinzui/shikumi/okf/improvement-requests/concepts/IR-7"
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-02T06:43:09Z"
    change: "The same loopback timeout failed cabal test all under EP-71, EP-73 and EP-74; promoted to IR-7."
---
# System One loopback tests time out under parallel load

## Attempted

cabal test all to accept EP-71 milestone 3

## Encountered

2 to 6 of 181 shikumi-tools cases failed with TypeSafe call exceeded timeoutMs=1000, different cases each run, also with the new side-question case removed

```text
ProviderError (BaikaiError {category = TransientError, message = "TypeSafe call exceeded timeoutMs=1000"}); load average 33.87
```

## Workaround

cabal test shikumi-tools --test-options='-j1' passes all 181
