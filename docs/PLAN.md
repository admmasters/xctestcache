# xctestcache — plan

Open-source Swift CLI that runs only the test targets affected by a change in an
Xcode project, and shares pass results across machines. iOS first.

Decided 2026-12-08 in a design grilling session.

## Decisions

| Area | Decision |
|---|---|
| Build vs adopt | Build our own; parse projects with [XcodeProj](https://github.com/tuist/XcodeProj). Phase 0 spikes Tuist selective testing and XcodeSelectiveTesting to record their gaps. |
| Granularity | Per test **target**. Results cached per target. Test-case / coverage-based selection is a later optional layer — keep the data model open to it. |
| Change detection | **Content hashing** per target (inputs below). Git diff only as a cheap pre-filter. |
| Project types (v1) | `.xcodeproj`, `.xcworkspace`, local SPM packages. Remote SPM keyed on the **resolved** pins after `prepare` + resolution (a committed `Package.resolved` is not required — see spike finding 5); CocoaPods keyed on `Podfile.lock` (opaque). Generated projects (XcodeGen/Tuist) via a configurable `prepare` command, then read the real `.xcodeproj`. Carthage out of scope. |
| Cache | Local per-machine cache + shared S3-compatible store (S3 / R2 / MinIO). **CI writes, developers read-only.** Entry = small JSON keyed by target hash: status, Xcode build, commit, timestamp, run link. 30-day lifecycle expiry. |
| UI tests | Just another hashed target (hash includes the host app graph). `--skip-ui` for local runs. |
| Unowned changed files | Force a full run, unless matched by the config ignore list (`docs/**`, `*.md`, …). Fail safe. |
| Execution | *(revised in Phase 2)* A generated workspace per repo, outside the repo (`~/Library/Caches/xctestcache/workspaces/…`), references every project and local package, with a per-user scheme listing the test targets to run → `xcodebuild test`. Needed because `xcodebuild` can't see test targets of packages the project only reaches transitively; also keeps the user's repo untouched and DerivedData warm. Same-named test modules can't share a build, so targets are split into batches with unique names (usually one). Parse `.xcresult` and record each target's result independently. |
| Flaky tests | `-retry-tests-on-failure -test-iterations 2`. Pass-after-retry is cached but flagged flaky. Failures never cached. Config `quarantine` list. |
| Where | Local dev and CI, same command. Nightly full (no-skip) run on `main`. GitHub Actions first, AWS via OIDC. |
| Distribution | Swift package CLI via Homebrew + Mint; thin GitHub Action. Config `.xctestcache.yml` at repo root; zero-config for a single-scheme `.xcodeproj`. |
| Reporting | Per target: ran (with reason) / skipped (cache hit, link to the run that passed it) / forced. Outputs: terminal, `xctestcache explain` (dry run), Markdown job summary, JSON. |
| Out of scope v1 | Build-product caching, coverage-based selection, non-GitHub CI providers. |

### Hash inputs (per target)

- Contents of source files, resources, `Info.plist`, entitlements, asset catalogs
- Raw target build settings from the project + contents of referenced `.xcconfig` files (not `-showBuildSettings` — too slow)
- Hashes of all dependencies, recursively (so a hosted unit-test target includes its host app)
- Pinned remote package versions
- Xcode build number, Swift version
- Full destination (device model + OS version)
- Scheme / test plan configuration (env vars, launch args, language/region)
- Extra files / env vars declared in config
- xctestcache's own version

## Reference projects

- **Pawsitive** (`~/Developer/repos/Pawsitive`): XcodeGen, 18 local SPM packages, app + 2 extensions, `PawsitiveTests`, `PawsitiveUITests`. Existing `scripts/test-affected.py` (git-diff, package-level, no cache) is the correctness oracle: on replayed history the new tool must select a **superset** of what the script selects, with any extras explained.
- A public modular sample project (TBD in Phase 4).

## Phases

0. ✅ **Spike** — done 2026-12-08, see `docs/spike.md`. Pawsitive pins `swift-snapshot-testing` exactly instead of committing `Package.resolved`.
1. ✅ **Graph** — done 2026-12-08. Package skeleton, `prepare` hook, XcodeProj loading, local packages via `swift package dump-package` (offline, no resolution), file→target ownership, `explain` in git-diff mode. Exit check passed: see `docs/validation.md`.
2. ✅ **Hashing + local cache** — done 2026-12-08. Target hashes, local cache, generated workspace + scheme, `.xcresult` parsing, per-target recording, `xctestcache run`. Parallel testing is opt-in (`parallelTesting`, `serialTargets`, `parallelWorkers`). See `docs/validation.md`.
3. **Shared cache + CI**
   - 3a: S3 backend developed and tested locally against **MinIO in Docker**. No AWS.
   - 3b: AWS bucket + IAM/OIDC (infra as code), GitHub Action, Markdown summary, nightly full run, Pawsitive CI.
4. **Hardening** — retries/quarantine, Homebrew/Mint release, public sample project, docs, retire `test-affected.py`.

## Future

Per-test-case result caching, coverage-based selection, build caching, other CI providers. Running batches concurrently on separate simulators (each needs its own DerivedData, so shared targets build twice; ~60 s gain on Pawsitive, so deferred in favour of CI sharding).
