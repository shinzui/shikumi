---
okf_version: "0.2"
---

# Files

- [profile.dhall](profile.dhall)

# Friction Entry

- [Strict improvement-request validation requires historical review metadata](1-strict-improvement-request-validation-requires-historical-review-metadata.md) - Strict validation of the improvement-request bundle fails on missing recommended review provenance in existing requests, beyond the runtime changes being implemented.
- [Package-directory dev shells bootstrap separate database clusters](2-package-directory-dev-shells-bootstrap-separate-database-clusters.md) - Running the release skill cabal-check commands from package directories causes the dev-shell hook to create an ignored database cluster under each package.
- [Cabal configure assertion after a package version bump](3-cabal-configure-assertion-after-a-package-version-bump.md) - cabal configure of a bumped local package aborted with an mkPackageIndex assertion until stale in-place registrations of older versions were removed from dist-newstyle/packagedb.
- [System One loopback tests time out under parallel load](4-system-one-loopback-tests-time-out-under-parallel-load.md) - The shikumi-tools loopback fixtures use a 1000 ms TypeSafe timeout, so under a busy machine and tasty's default parallelism several lifecycle cases fail with a transient timeout unrelated to the change under test.
- [System One loopback tests time out under parallel load (again)](5-system-one-loopback-tests-time-out-under-parallel-load-again.md) - The shikumi-tools loopback fixtures' 1000 ms TypeSafe timeout made cabal test all fail again while accepting EP-73, with no shikumi-tools change in the diff.
- [System One loopback tests time out under parallel load (third time)](6-system-one-loopback-tests-time-out-under-parallel-load-third-time.md) - The shikumi-tools loopback fixtures' 1000 ms TypeSafe timeout made cabal test all fail while accepting EP-74, with no shikumi-tools change in the diff.
