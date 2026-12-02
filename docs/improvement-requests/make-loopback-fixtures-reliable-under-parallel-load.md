---
type: Improvement Request
title: Make loopback fixtures reliable under parallel load
description: >-
  Keep the System One and Responses loopback fixtures from failing on a loaded
  machine, so cabal test all is a reliable acceptance gate without a serial rerun.
timestamp: "2026-12-02T12:00:00Z"
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T12:00:00Z"
requestId: IR-7
status: proposed
origin: mori://shinzui/shikumi
---

# Improvement Request: Make loopback fixtures reliable under parallel load

## Status

Proposed. Raised at the friction triage of
[MasterPlan 13](../masterplans/13-optimize-decision-programs-with-side-questions.md).

## Context

`shikumi-tools`' integration tests run released provider adapters against local
loopback servers from `shikumi-testing` with a 1000 ms provider timeout
(`fixtureOptions` in `Shikumi.Testing.Responses`, and the System One fixture).
On a machine with a load average above about 30, `cabal test all` failed 7 of
181 cases three times in two days (FRIC-4, FRIC-5, FRIC-6), each with no change
to `shikumi-tools`: calls exceeded the timeout, and receipt-count assertions
then saw no attempt. Every case passed with `+RTS -N1`.

## Requested Change

Make the fixtures' timing independent of machine load: a generous timeout for
cases that do not test timeouts, and explicit, separately tuned values for cases
that do.

## Acceptance

1. `cabal test all` passes for `shikumi-tools` at a load average of about 35
   without `+RTS -N1`.
2. Cases that exercise timeout or cancellation behaviour still fail when that
   behaviour regresses.
