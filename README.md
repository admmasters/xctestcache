# xctestcache

Run only the Xcode test targets affected by a change. iOS first.

> Status: Phase 1 of [the plan](docs/PLAN.md). `explain` works; running tests and caching results come in Phase 2.

## Usage

```sh
swift build
.build/debug/xctestcache explain              # merge-base with main → working tree
.build/debug/xctestcache explain --base HEAD~1 --head HEAD --json
.build/debug/xctestcache graph                # print the target graph
```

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
```

## Development

```sh
swift test
scripts/replay.py <repo> -n 40 --reference '<other selector, with {base}>'   # compare against another selector on real history
```
