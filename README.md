# xctestcache

Run only the Xcode test targets affected by a change. iOS first.

> Status: Phase 2 of [the plan](docs/PLAN.md). `run` and `explain` work with a local cache; the shared S3 cache comes in Phase 3.

## Usage

```sh
swift build
.build/debug/xctestcache run                  # run test targets with no cached pass, record passes
.build/debug/xctestcache run --dry-run -v     # show what's cached and what would run, with keys
.build/debug/xctestcache explain              # git view: merge-base with main → working tree
.build/debug/xctestcache explain --base HEAD~1 --head HEAD --json
.build/debug/xctestcache graph                # print the target graph
```

`run` gives each test target a cache key from the content of everything it depends on, the resolved
remote package versions, the Xcode build, the simulator (device type + OS build) and the run settings.
Targets with a recorded pass under their key are skipped; the rest run in one `xcodebuild test` through a
generated workspace that lives outside your repo (`~/Library/Caches/xctestcache/workspaces/`), so even test
targets of packages your project only reaches indirectly can run. Only passes are recorded; a test that
passes on retry is recorded but reported as flaky. The cache is at `~/Library/Caches/xctestcache/v1/results`
(override the base with `XCTESTCACHE_DIR`).

`explain` reads the target graph from your project and local Swift packages, maps changed
files to the targets that own them, and selects every test target that depends on those
targets, directly or indirectly.

- A changed file no target owns forces a **full run**, unless it matches `ignore`.
- A deleted file is attributed to the target whose source folder it was in.
- Targets are identified by container + name, so a package test target and an Xcode test
  bundle with the same name are kept apart.

## Config

Optional `.xctestcache.yml` at the repo root. With no config, the tool uses the single
`.xcworkspace` or `.xcodeproj` (or `Package.swift`) it finds at the root.

```yaml
project: Pawsitive.xcodeproj        # or workspace: / package:
prepare:
  command: xcodegen generate --quiet  # run before reading the project
  inputs: [project.yml]               # files that define the project; owned by every project target
ignore:
  - docs/**
  - "*.md"                            # no slash = match the file name at any depth
destination: platform=iOS Simulator,name=iPhone 17e   # required for `run`
testIterations: 2                     # attempts for a failing test (1 = no retry)
parallelTesting: true                 # run on simulator clones (default false)
serialTargets: [Packages/UI:UITests]  # keep these serial; name or container:name, globs allowed
parallelWorkers: 4                    # clones to use (default: Xcode decides)
xcodebuildArguments: [-skipMacroValidation]
hash:                                 # extra inputs to every key
  files: [.env.test]
  env: [API_STAGE]
```

## Development

```sh
swift test
scripts/replay.py <repo> -n 40 --reference '<other selector, with {base}>'   # compare against another selector on real history
```
