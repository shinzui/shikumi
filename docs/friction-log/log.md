# Bundle Update Log

## 2026-12-02

* **Update**: FRIC-6 promoted: The same loopback timeout failed cabal test all under EP-71, EP-73 and EP-74; promoted to IR-7.


* **Update**: FRIC-5 promoted: The same loopback timeout failed cabal test all under EP-71, EP-73 and EP-74; promoted to IR-7.


* **Update**: FRIC-4 promoted: The same loopback timeout failed cabal test all under EP-71, EP-73 and EP-74; promoted to IR-7.


* **Addition**: FRIC-6 records slowdown environment friction with mori://shinzui/shikumi: System One loopback tests time out under parallel load (third time)


* **Addition**: FRIC-5 records slowdown environment friction with mori://shinzui/shikumi: System One loopback tests time out under parallel load (again)

* **Addition**: FRIC-4 records slowdown environment friction with mori://shinzui/shikumi: System One loopback tests time out under parallel load

## 2026-11-19

* **Update**: FRIC-3 accepted: Accepted: a local build-cache defect with a cheap workaround, not a repository surface to change.

* **Addition**: FRIC-3 records detour tooling friction with mori://shinzui/shikumi: Cabal configure assertion after a package version bump

## 2026-11-03
* **Update**: FRIC-2 accepted: Retain the shell behavior and document the release-command workaround
* **Addition**: FRIC-2 records nuisance environment friction with mori://shinzui/shikumi: Package-directory dev shells bootstrap separate database clusters
* **Update**: FRIC-1 accepted: Accepted the pre-existing strict review-metadata diagnostics outside the runtime and release gates
* **Addition**: FRIC-1 records nuisance documentation friction with mori://shinzui/shikumi/okf/improvement-requests: Strict improvement-request validation requires historical review metadata
* **Adoption**: Adopt the `friction-log` profile (`coordination.frictionLog`) from https://raw.githubusercontent.com/shinzui/okf-profiles/v0.23.0/package.dhall.
