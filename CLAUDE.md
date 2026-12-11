# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`xctestcache` is a Swift CLI (macOS 14+, swift-tools 6.0) that runs only the Xcode/SPM test targets
affected by a change, and caches passes per test target, keyed by a content hash.

Docs to read before acting:

- `docs/PLAN.md`: read before starting a phase or changing a design decision (hash inputs, cache scope,
  CI). Its "Phases" list is the source of truth for what is done and what is next.
- `README.md`: the user-facing config reference and behaviour. Update it in the same change whenever a
  config key, CLI flag or run behaviour changes.
- `docs/validation.md`: read before changing selection or run behaviour, and add a section when a change
  is validated on a real app. `docs/spike.md` records why the existing tools were not enough.

## Commands

```sh
swift build                                   # debug build
swift build -c release                        # release binary at .build/release/xctestcache
swift test                                    # all tests
swift test --filter SampleAppTests            # one suite
swift test --filter "SampleAppTests/coreChangeReachesEverythingAbove"   # one test
swift run xctestcache run --dry-run -v        # try the CLI (run inside a repo with .xctestcache.yml)
```

Tests use **Swift Testing** (`@Suite`, `@Test`, `#expect`), not XCTest. Graph tests shell out to
`swift package dump-package` and `git`, so they need a toolchain. They copy
`Tests/XCTestCacheKitTests/Fixtures/SampleApp` (an XcodeGen app plus local packages) to a temp dir first.
The result-bundle tests parse a captured JSON fixture (`Fixtures/xcresult/flaky-and-failing.json`), so no
simulator is needed. There is no linter configured.

`scripts/replay.py <repo> -n 40 --reference '<cmd with {base}>'` replays a repo's recent commits through
`xctestcache explain` and diffs the selections against another selector. Run it on a disposable worktree,
because it checks out each commit.

## Architecture

Two targets. `Sources/xctestcache` is a thin ArgumentParser CLI (`run`, `explain`, `graph`). It loads
`.xctestcache.yml`, runs the `prepare` command and builds the graph. Everything else is in `XCTestCacheKit`.

Pipeline:

1. **Config** (`Config/`): parses `.xctestcache.yml` (Yams) and auto-detects the entry: one `.xcworkspace`,
   then one `.xcodeproj`, then `Package.swift`.
2. **Graph** (`Graph/`): `GraphBuilder` walks the entry and produces a `TargetGraph` of `Target`s with
   owned files or directories and dependencies. Xcode projects are read with XcodeProj. Local packages are
   read with `swift package dump-package`, which is offline and does no resolution, and `PackageTargets`
   applies SwiftPM's source-layout rules. Targets are identified by `TargetID(container, name)`, because
   names are not unique (a package test target can share a name with an Xcode test bundle).
3. **Affected** (`Changes/`, `Affected/`): used by `explain`. Maps the git-diff files to their owning
   targets, then walks reverse dependencies. A changed file that no target owns and no `ignore` glob
   matches forces a full run (fail safe).
4. **Hashing** (`Hashing/TargetHasher`): a target's hash covers its owned file contents, its dependencies'
   hashes (recursively) and the resolved remote package pins. A test target's cache **key** adds a
   context string built in `RunPlanner.plan`: Xcode build, destination, iterations, retry strategy,
   xcodebuild args, a digest of the unowned files, `hash.files`/`hash.env`, and per-target parallelism.
5. **Run** (`Run/`): `RunPlanner` splits the test targets into cached and to-run. `TestRunner` writes a
   generated workspace and scheme under `~/Library/Caches/xctestcache` (`$XCTESTCACHE_DIR`) and never
   touches the user's repo. It then runs `xcodebuild test` in batches: same-named test modules can't share
   a build, so `Batches.split` separates them. Targets split by `uiTestGroups` (`TestGroups`) get their own
   batch, with `-only-testing`/`-skip-testing` filters. After each batch, `ResultBundle` parses the
   `.xcresult`. `Retry` reruns only the failed tests via `test-without-building -only-testing`, and
   `ParallelPolicy` and `StaleResources` handle parallelism and the copied package resource bundles.
6. **Cache** (`Cache/ResultCache`): the `ResultCache` protocol, with `LocalCache` (one JSON file per key)
   as its only implementation so far. Only passes are stored, including passes on retry (which are
   flagged flaky).
7. **Report** (`Report/`): text output for `run` and `explain`.

### Invariants to preserve

- **Fail safe:** when unsure, run more, never less. A selection must stay a superset of what's affected.
- Anything that can change a test result must be in the cache key. Anything that can't (like
  `ONLY_ACTIVE_ARCH=YES` or `-collect-test-diagnostics never`, which are always added) must stay out of it,
  so it doesn't cause needless reruns.
- Bump `XCTestCacheVersion.current` (`Hashing/TargetHasher.swift`) whenever hashing or result semantics
  change, so passes recorded under the old meaning run again.
- Retries deliberately avoid xcodebuild's `-retry-tests-on-failure`: Swift Testing reruns passing tests
  in-process, which breaks per-process snapshot numbering. See the README's "Retries and flaky tests"
  section.
- The reference real-world project in the docs is Pawsitive (XcodeGen, 18 local packages). Its
  `test-affected.py` is the correctness oracle for replay validation.

## Commits and pull requests

- Branch from an up-to-date `main` and open a PR into it.
- Use Conventional Commit subjects: `feat:`, `fix:` or `docs:`, then a lowercase imperative summary
  (`fix: retry only the failed tests, each attempt in a new process`).
- In the body, explain the problem the change solves and why this approach. State whether the change
  alters the cache key or result semantics, and so whether earlier passes will rerun.
