# xctestcache

**Stop re-running tests that can't have changed.**

`xctestcache` runs only the test targets in your Xcode project that are affected by your changes. It
remembers what already passed, so the second run of an unchanged project takes seconds, not minutes.

```text
$ xctestcache run
Destination: iPhone 17e (iOS Simulator 27.2, 24B8117)
Xcode: Xcode 27.2 Build version 27B52

Cached (18):
  ✓ Packages/Core:CoreTests  — passed 2h ago at 4c30d22a
  ✓ Packages/Settings:SettingsTests  — passed 2h ago at 4c30d22a
  …

To run (1):
  ▶ Packages/Profile:ProfileTests

Results:
  ✓ Packages/Profile:ProfileTests  46 tests

1 ran, 18 cached, 0 failed.
```

On a real app with 19 test targets and 629 tests (UI tests included), the numbers were:

| Scenario | Time |
|---|---|
| Run everything | 355 s |
| Run again, nothing changed | **1.8 s** |
| Change one package's test file | **22 s** |

> **Status:** early, and works locally. It runs on your Mac and in CI with a local cache; a shared S3
> cache (so CI and your teammates reuse each other's passes) is next. See the [roadmap](#roadmap).

---

## Contents

1. [Quick start (5 minutes)](#quick-start-5-minutes)
2. [How it decides what to run](#how-it-decides-what-to-run)
3. [Set up your project](#set-up-your-project): XcodeGen/Tuist, workspaces, ignoring files, parallel tests
4. [Use it in CI](#use-it-in-ci)
5. [Everyday commands](#everyday-commands)
6. [Configuration reference](#configuration-reference)
7. [Troubleshooting](#troubleshooting)
8. [FAQ](#faq)
9. [Roadmap](#roadmap)

---

## Quick start (5 minutes)

### What you need

- macOS 14 or later
- Xcode, with the simulator you test on installed (developed against Xcode 27.2)
- A git repository with an `.xcodeproj`, an `.xcworkspace` or a `Package.swift`

### 1. Install

There's no Homebrew or Mint release yet, so build from source:

```sh
git clone https://github.com/admmasters/xctestcache.git
cd xctestcache
swift build -c release
mkdir -p ~/.local/bin && cp .build/release/xctestcache ~/.local/bin/
```

Make sure `~/.local/bin` is on your `PATH`, then check it works:

```sh
xctestcache --help
```

### 2. Tell it which simulator to use

Create `.xctestcache.yml` in the root of your repo:

```yaml
destination: platform=iOS Simulator,name=iPhone 17e
```

Use a simulator you have installed (`xcrun simctl list devices available`).
xctestcache finds your `.xcworkspace` or `.xcodeproj` at the repo root by itself. If there's more than
one, see [Set up your project](#set-up-your-project).

### 3. Look before you leap

```sh
xctestcache run --dry-run
```

This lists every test target it found and what it would run. Nothing is built or run. The first time,
everything is in **To run**, because nothing has passed yet.

### 4. Run

```sh
xctestcache run
```

The first run builds and tests everything, just like your normal test run. Then run it again:

```sh
xctestcache run
# Nothing to run: every test target has a cached pass.
```

Change a file and run again: only the test targets that depend on that file run.

**That's it.** The rest of this page covers specific setups and the details.

---

## How it decides what to run

xctestcache works out which files belong to which target, and which targets depend on which. It reads
your Xcode project and every local Swift package, including packages that are only used by other
packages.

Each test target gets a **cache key**, a fingerprint of everything that could change its result:

- the contents of its own files, and of every target it depends on, all the way down (build-tool plugins
  it uses count as dependencies)
- the exact versions of remote Swift packages it uses
- your Xcode version
- the simulator's device type and iOS build
- your run settings (retries, parallel testing, extra `xcodebuild` arguments)

If a test target **passed** before with the same key, it's skipped. Otherwise it runs. Only passes are
remembered; failures always run again.

Some examples, for an app that depends on a `Feature` package, which depends on `Core`:

| You change… | What runs |
|---|---|
| A file in `Core` | `CoreTests`, `FeatureTests` and the app's tests: everything that uses `Core` |
| A file in `Feature` | `FeatureTests` and the app's tests |
| A test file in `CoreTests` | Only `CoreTests` |
| An app source file | Only the app's unit and UI tests |
| `README.md` (if [ignored](#ignore-files-that-cant-affect-tests)) | Nothing |
| A file no target owns, e.g. `scripts/ci.sh` | **Everything.** When in doubt, it runs. |

### It never touches your project

xctestcache doesn't edit your project, your schemes or your test plans. To run the selected tests, it
generates its own workspace and scheme in `~/Library/Caches/xctestcache/` and points `xcodebuild` at
those.

---

## Set up your project

Everything below goes in `.xctestcache.yml` at the root of your repo.

### Several projects or workspaces at the root

Name the one to use:

```yaml
workspace: MyApp.xcworkspace   # or:
# project: MyApp.xcodeproj
# package: .                   # a repo that is just a Swift package
```

CocoaPods projects should point at the `.xcworkspace`.

### XcodeGen or Tuist (generated projects)

If your `.xcodeproj` is generated, tell xctestcache how to generate it, and which file describes it:

```yaml
project: MyApp.xcodeproj
prepare:
  command: xcodegen generate --quiet   # or: tuist generate --no-open
  inputs: [project.yml]                # changing this reruns every target in the project
```

The `prepare` command runs before every `run` and `explain`. Skip it with `--no-prepare` if you've
just generated.

### Ignore files that can't affect tests

By default, a changed file that no target owns (a script, a Makefile, a docs page) reruns
**everything**, to be safe. List the ones that can't affect your tests:

```yaml
ignore:
  - docs/**          # a folder and everything in it
  - "*.md"           # no slash: matches the file name in any folder
  - Makefile
  - scripts/**
  - .github/**
  - .xctestcache.yml
```

Not sure which files are triggering full runs? Run this and look at the "Unowned files" list:

```sh
xctestcache run --dry-run -v
```

### Run tests in parallel

Parallel testing on simulator clones is usually much faster, especially for UI tests. It's **off by
default**, because some tests can't cope with it. Turn it on with:

```yaml
parallelTesting: true
```

If some test targets can't run in parallel, keep just those serial:

```yaml
parallelTesting: true
serialTargets:
  - LegacyTests                      # by target name
  - Packages/Payments:PaymentsTests  # or container:name, if two targets share a name
  - Packages/**                      # globs work too
parallelWorkers: 4                   # optional: how many simulator clones (default: Xcode decides)
```

> **Snapshot tests:** parallel runs use simulator clones called "Clone 1 of iPhone 17e" and so on.
> They render exactly like the original device. But if your snapshot helper checks the simulator's
> *name*, it will reject them. Strip the `Clone N of ` prefix before comparing.

### Retries and flaky tests

A failing test is retried once by default. If it passes on the retry, the target counts as passed
and is cached, and the test is reported as **flaky** so you can fix it:

```text
  ✓ Packages/Feature:FeatureTests  12 tests
      flaky: checkout() passed on retry
```

Change the number of attempts, or turn retries off:

```yaml
testIterations: 1   # 1 = no retry, 2 = one retry (default)
```

A retry reruns only the tests that failed, with `xcodebuild test-without-building -only-testing:…`,
so each attempt gets a new test process. xctestcache doesn't use xcodebuild's own
`-retry-tests-on-failure`: Swift Testing repeats the whole run inside one process, passing tests
too, and snapshot libraries that number assertions per process (swift-snapshot-testing) then
look for `name.2.png` and write one next to every snapshot in the target.

A retry can clear only failures that belong to particular tests. If the result reports a failure no
test explains, such as a crash reported on a suite or on the whole bundle, other tests may not have run.
The target then fails without a retry. The same goes for the retry run itself: if it has such a
failure, its passes don't count. A test with no result (one that never finished) counts as failed, not
passed.

### Things outside your code that affect tests

If your tests read a file, a folder or an environment variable that isn't part of any target, add it to every
cache key:

```yaml
hash:
  files: [Config/test.env]
  env: [API_STAGE]
```

### Extra `xcodebuild` arguments

```yaml
xcodebuildArguments: [-skipMacroValidation, -skipPackagePluginValidation]
```

If your project has no `Debug` configuration, name the one your tests normally use. Otherwise the app
targets fall back to the project's default configuration while local packages build as `Debug`, into a
different folder, and the build fails with "unable to resolve module dependency". Pick a configuration
whose name contains "Debug", so packages build with testability:

```yaml
xcodebuildArguments: [-configuration, MyApp Debug]
```

xctestcache always adds `ONLY_ACTIVE_ARCH=YES` and `-collect-test-diagnostics never`. Neither changes a
test result, so neither is part of the cache key. Your arguments come after them, so a build setting you
list, such as `ONLY_ACTIVE_ARCH=NO`, takes precedence.

Before each batch, xctestcache also deletes the copies of package resource bundles
(`<Package>_<Target>.bundle`) inside the test bundles it's about to run, and inside the host app for
app-hosted tests, so Xcode copies them again. After a `Package.swift` change, an incremental build can
update a resource bundle without updating those copies, and tests then miss newly added resources (a
new `.strings` table returns its keys). It finds the build folder from `-derivedDataPath` if you pass
one, otherwise from Xcode's DerivedData folder for the generated workspace.

### Leave out test targets

Some test targets can't run on the simulator, for example a macOS-only tool package in the repo, or a test
target that no longer compiles. One failing build stops the whole batch, so leave them out:

```yaml
excludeTargets:
  - Tools/Lint:*        # container:name, globs work
  - LegacyTests         # or just the name
```

Excluded targets are never run or cached, and they aren't part of any cache key.

### Split a big UI test target

A UI test target usually holds every UI test and depends on the whole app, so any change reruns all of it.
If your test plans already divide it (one `.xctestplan` per feature, each with `selectedTests`), xctestcache
can cache each plan's tests on its own:

```yaml
uiTestGroups:
  - target: AppUITests                           # name, container:name or glob
    plans: ["Packages/**/*UITests.xctestplan"]
```

Each plan that selects tests from the target becomes a group (a plan entry must match the target's
container as well as its name, so a package test target with the same name isn't split by it), and the tests no plan selects form one more
group, `other`. A run then shows `AppUITests [PaymentsUITests]` and so on, and filters `xcodebuild` to the
groups that need running.

What a group's key covers, and so what reruns it:

| Change | Reruns |
|---|---|
| App code, or anything the UI test target depends on | Every group |
| A file that holds only classes plans select whole, one of them the group's, and that no other file names | That group (and any other group selecting those classes) |
| A group's plan | That group, and `other` |
| Any other file in the UI test target (shared helpers, classes in no plan, a class a plan selects only some methods of, a file that also declares a top-level helper, a class another file subclasses or calls) | Every group |

This stays correct because every group still depends on the whole app. It saves time when you work on the
UI tests themselves, and a failing group no longer stops the others being cached. A group's classes are
found by their `class Name` declarations. To get the most from groups, keep each plan's test classes in
files of their own, selected whole, and helpers in separate files.

UI tests often need settings the plan gives them. Pass test environment variables with xcodebuild's
`TEST_RUNNER_` prefix, and add them to the key:

```sh
TEST_RUNNER_TEST_SUITE=smoke xctestcache run
```

```yaml
hash:
  env: [TEST_RUNNER_TEST_SUITE]
```

Tests that skip themselves (`XCTSkip`) are reported apart, as in `AppUITests [PaymentsUITests]  3 tests, 40 skipped`,
and don't fail a group. A group whose tests all skipped passes and is cached. If a variable decides what skips,
it must be in `hash.env`; otherwise a pass recorded with it set would be reused when the skipped tests should run.
Every key includes `hash.env`, so adding a variable reruns every target once.

---

## Use it in CI

`xctestcache run` exits with a non-zero status if any test fails, so it can replace your
`xcodebuild test` step directly.

Until the shared S3 cache arrives, you can carry the local cache between CI runs with your CI's cache
feature. A GitHub Actions sketch (not yet battle-tested):

```yaml
- name: Restore test cache
  uses: actions/cache@v4
  with:
    path: ${{ runner.temp }}/xctestcache/v1/results
    key: xctestcache-${{ github.run_id }}
    restore-keys: xctestcache-

- name: Test
  run: xctestcache run
  env:
    XCTESTCACHE_DIR: ${{ runner.temp }}/xctestcache
```

Notes:

- The cache key includes the simulator's device type and iOS build, and your Xcode version. A runner
  with a different Xcode or simulator has different keys, so it reruns everything instead of trusting
  results from another setup.
- Keep a scheduled full run on your main branch as a safety net: `xctestcache run --no-cache`.

---

## Everyday commands

| Command | What it does |
|---|---|
| `xctestcache run` | Run every test target without a cached pass, and record the new passes |
| `xctestcache run --dry-run` | Show what's cached and what would run. Runs nothing |
| `xctestcache run --dry-run -v` | Same, plus cache keys and files that trigger full runs |
| `xctestcache run --no-cache` | Run everything anyway (passes are still recorded) |
| `xctestcache run --skip-ui` | Leave out UI test bundles, for a quick local check |
| `xctestcache run --destination 'platform=iOS Simulator,name=iPhone 17 Pro'` | Use another simulator this time |
| `xctestcache run -v` | Show the full `xcodebuild` output |
| `xctestcache explain` | Git view: which test targets your branch affects, and **why** |
| `xctestcache explain --base HEAD~1 --head HEAD` | The same for one commit |
| `xctestcache graph` | Print every target and its dependencies |

`explain` gives you the reasoning, for example:

```text
Run (2):
  ✓ Packages/Settings:SettingsTests
      Health changed (Packages/Health/Sources/Health/ReadAccess.swift) → Settings → SettingsTests
```

### Start fresh

```sh
rm -rf ~/Library/Caches/xctestcache
```

---

## Configuration reference

Every field is optional, except that `run` needs a `destination` from the config or `--destination`.

| Field | Default | What it does |
|---|---|---|
| `workspace` / `project` / `package` | auto-detected | What to read and test. Auto-detection looks at the repo root for one `.xcworkspace`, then one `.xcodeproj`, then `Package.swift` |
| `prepare.command` | none | Shell command run first, e.g. `xcodegen generate --quiet` |
| `prepare.inputs` | `[]` | Files that define the project (e.g. `project.yml`); changing one reruns every target in the project |
| `ignore` | `[]` | Glob patterns for files that can't affect tests |
| `destination` | none | Simulator, in `xcodebuild -destination` form. `OS=latest` is the default |
| `testIterations` | `2` | Attempts for a failing test; `1` turns retries off |
| `parallelTesting` | `false` | Run tests on simulator clones |
| `serialTargets` | `[]` | Targets kept serial when `parallelTesting` is on (name, `container:name` or glob) |
| `parallelWorkers` | Xcode decides | Number of simulator clones |
| `excludeTargets` | `[]` | Test targets never run (name, `container:name` or glob) |
| `xcodebuildArguments` | `[]` | Extra arguments for `xcodebuild test` |
| `hash.files` | `[]` | Extra files or directories (every file in them) included in every cache key |
| `hash.env` | `[]` | Environment variables included in every cache key |
| `uiTestGroups` | `[]` | Test targets to cache in groups, one per test plan (`target`, `plans` globs) |

Environment variable: `XCTESTCACHE_DIR` moves the cache and generated workspaces from
`~/Library/Caches/xctestcache` to another directory.

A complete example:

```yaml
project: MyApp.xcodeproj
prepare:
  command: xcodegen generate --quiet
  inputs: [project.yml]
ignore: [docs/**, "*.md", Makefile, scripts/**, .github/**, .xctestcache.yml]
destination: platform=iOS Simulator,name=iPhone 17e
parallelTesting: true
serialTargets: [LegacyTests]
```

---

## Troubleshooting

**Everything runs every time.**
A file that changes on every build or checkout is probably in the keys. Run
`xctestcache run --dry-run -v` and look at "Unowned files". Add anything that can't affect tests to
`ignore`. A generated file inside a target folder (not under `.build`, `DerivedData` or `xcuserdata`)
also changes the key.

**"No available simulator matches destination".**
The simulator in `destination` isn't installed. List what you have with
`xcrun simctl list devices available`.

**A target shows "no result (build failure, or no tests)".**
Either the build failed (run with `-v` to see the `xcodebuild` output), or the target has no tests.
Targets without a result are never cached, so they run every time.

**Tests pass with `xcodebuild` but crash under `xctestcache` with parallel testing on.**
Those tests can't run on simulator clones. Add them to `serialTargets`, or set
`parallelTesting: false`. See the [snapshot tests note](#run-tests-in-parallel).

**"Found several candidates".**
There's more than one project or workspace at the repo root. Name one in the config
([see above](#several-projects-or-workspaces-at-the-root)).

**Every target fails with "no result", but only one has a build error.**
All selected targets build in one `xcodebuild` run, so one target that doesn't compile stops them all.
Run with `-v` to find it, then fix it or add it to `excludeTargets`.

**A run takes 10 minutes longer than its tests.**
Check the gaps between test bundles in the result bundle. With an app-hosted test bundle, `xcodebuild`
can wait about 600 seconds when it boots the simulator itself. xctestcache boots the destination first
and leaves it booted to avoid this. A test that crashes can also leave the runner hanging until a timeout;
the crash shows as "Test crashed with signal" in the result bundle.

**It runs two `xcodebuild` passes ("Batch 1/2").**
Two test targets have the same name, for example a package's `UITests` and your app's `UITests`.
Xcode can't build both in one go, so they run separately. That's expected.

---

## FAQ

**Is it safe? Could it skip a test that should run?**
It's built to fail safe. A target is skipped only if it passed before with the same cache key: the same
code in it and everything below it, the same package versions, Xcode, simulator and settings. Files it
can't place in a target rerun everything unless you ignore them. There are known gaps (below), so keep a
regular full run with `--no-cache`.

**Does it change my project?**
No. It uses its own generated workspace and scheme in `~/Library/Caches/xctestcache/`.

**Does it work with Swift Testing and XCTest?**
Yes, both, including retries and flaky detection.

**Does it cache builds?**
No, only test results. Building is still done by Xcode, using its normal incremental builds.

**Known gaps:**
- An Xcode 16+ synchronized folder counts as entirely belonging to its target. That can run more than
  needed, never less.
- A target that links another target's framework *without* listing it as a dependency won't be seen as
  depending on it.
- Results are cached per test target, not per individual test.

**Project layouts it handles:** local packages added as package references, as folder references, or
just by living inside an Xcode 16+ synchronized folder; a package whose only target of a type keeps its
sources directly in `Sources/` or `Tests/`; and a dependency path that points nowhere, which SwiftPM
tolerates when another package reaches the same package by a valid path.

---

## Roadmap

- [x] Work out affected test targets from the project and package graph (`explain`)
- [x] Cache passes locally and run only what's needed (`run`)
- [ ] Shared S3-compatible cache, so CI and teammates reuse each other's passes (CI writes, laptops read)
- [ ] GitHub Action, Markdown job summary, Homebrew and Mint releases

The full plan and design decisions are in [docs/PLAN.md](docs/PLAN.md). Validation on a real app is in
[docs/validation.md](docs/validation.md).

---

## Contributing

```sh
swift build
swift test
```

`scripts/replay.py <repo> -n 40 --reference '<other selector, with {base}>'` replays a repo's recent
commits and compares xctestcache's choices with another tool's. That's how Phase 1 was validated.
