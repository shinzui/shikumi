---
type: Friction Entry
title: "System One loopback tests time out under parallel load (third time)"
description: "The shikumi-tools loopback fixtures' 1000 ms TypeSafe timeout made cabal test all fail while accepting EP-74, with no shikumi-tools change in the diff."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T06:42:54Z"
frictionId: FRIC-6
status: "promoted"
impact: slowdown
kind: environment
origin: "mori://shinzui/shikumi"
affects: "mori://shinzui/shikumi"
plan: "docs/plans/74-propose-and-search-side-question-lists-by-reflection.md"
workaround: "cabal test shikumi-tools --test-options='+RTS -N1 -RTS'"
tags:
  - "flaky-test"
promotedTo: "mori://shinzui/shikumi/okf/improvement-requests/concepts/IR-7"
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-02T06:43:11Z"
    change: "The same loopback timeout failed cabal test all under EP-71, EP-73 and EP-74; promoted to IR-7."
---
# System One loopback tests time out under parallel load (third time)

## Attempted

cabal test all for EP-74's cross-plan gate

## Encountered

7 of 181 shikumi-tools cases failed at a load average of 37 (TypeSafe call exceeded timeoutMs=1000 and missing receipts); all 181 passed with +RTS -N1

## Workaround

cabal test shikumi-tools --test-options='+RTS -N1 -RTS'
