---
type: Friction Entry
title: "System One loopback tests time out under parallel load (again)"
description: "The shikumi-tools loopback fixtures' 1000 ms TypeSafe timeout made cabal test all fail again while accepting EP-73, with no shikumi-tools change in the diff."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T06:25:37Z"
frictionId: FRIC-5
status: "promoted"
impact: slowdown
kind: environment
origin: "mori://shinzui/shikumi"
affects: "mori://shinzui/shikumi"
affectedVersion: "unreleased"
plan: "docs/plans/73-fit-and-select-side-questions-against-a-metric.md"
workaround: "cabal test shikumi-tools --test-options='+RTS -N1 -RTS'"
tags:
  - "flaky-test"
promotedTo: "mori://shinzui/shikumi/okf/improvement-requests/concepts/IR-7"
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-02T06:43:10Z"
    change: "The same loopback timeout failed cabal test all under EP-71, EP-73 and EP-74; promoted to IR-7."
---
# System One loopback tests time out under parallel load (again)

## Attempted

cabal test all to accept EP-73 milestone 3

## Encountered

7 of 181 shikumi-tools cases failed under cabal test all and 2 when the suite ran alone, at a load average of 34; all 181 passed with +RTS -N1

## Workaround

cabal test shikumi-tools --test-options='+RTS -N1 -RTS'
