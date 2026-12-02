# Changelog

## Unreleased

- Add `jitsurei-side-questions`: an offline run of `findSideQuestionsWith` with a
  scripted reflection model pinned to a second model, raising held-out accuracy by
  keeping one proposed question.

- Upgrade `mori://shinzui/baikai/packages/baikai` to `>=0.11.0.0 && <0.12`.
- Upgrade `mori://shinzui/baikai/packages/baikai-openai` to `>=0.7.4.0 && <0.8`.

- Upgrade `mori://shinzui/baikai/packages/baikai` to `>=0.10.0.0 && <0.11`, `mori://shinzui/baikai/packages/baikai-openai` to `>=0.7.3.0 && <0.8`.

- Upgrade `mori://shinzui/baikai/packages/baikai` to `>=0.8.0.0 && <0.9`, `mori://shinzui/baikai/packages/baikai-openai` to `>=0.7.1.1 && <0.8`.

- Move the dependency on `mori://shinzui/baikai/packages/baikai` to `>=0.7.1.0 && <0.8`. Bounds only; no source changed.

- Add `jitsurei-responses`: a default loopback typed/checkpoint workflow with separate transport billing and explicitly gated, bounded live mode. CI now smoke-tests all 16 examples.

- Add the offline `jitsurei-request-defaults` executable demonstrating routing, defaults, trace, cache and evidence bypass.

- Upgrade the dependency on `mori://shinzui/baikai/packages/baikai` to `>=0.7.0.0 && <0.8`.

- Extend `jitsurei-adapters` with nested XML decoding and an escaped demonstration round-trip.

- Add `jitsurei-structure-search`, a hermetic select/save/load/run example with measured admission and restored request/output equality.

- Add `jitsurei-gepa-objectives`, an offline example of validation-selected GEPA, declared quality/cost objectives, and admitted-operation reporting.
