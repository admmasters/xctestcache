# Validation

## Phase 1 — replay on Pawsitive (2026-12-08)

`scripts/replay.py` over the last 40 first-parent commits of Pawsitive (`7686439` back to `9faff3a`),
comparing `xctestcache explain --base C~1 --head C` with `scripts/test-affected.py --ui`.

Config used:

```yaml
project: Pawsitive.xcodeproj
prepare: { command: xcodegen generate --quiet, inputs: [project.yml] }
ignore: [docs/**, specs/**, "*.md", .swiftlint.yml, .gitignore, .xctestcache.yml, scripts/**, Makefile]
```

| Result | Commits |
|---|---|
| Identical selection | 39 / 40 |
| Different | 1 (`a4af2e7`) |
| Full runs forced | 0 |
| Commits where xctestcache selected a target the script didn't | 0 |

**`a4af2e7`**: the script also selected `InsightsTab`, `OnboardingJourney`, `SettingsTab` tests because
their packages declare a dependency on `PawsitiveSnapshotTesting`; none of their *test targets* use it
(spike finding 1). xctestcache selected `PawsitiveUI:PawsitiveUITests`, which XcodeSelectiveTesting missed
(spike finding 2).

Hand-checked: `a5574f5` (PawsitiveHealth change → TodayTab, SettingsTab, app tests; 14 skipped), `19380ea`
(specs only → nothing), `7686439` (Makefile + scripts, ignored → nothing).

Graph load for Pawsitive including `xcodegen generate`: ~1.5 s.

## Phase 2 — `xctestcache run` on Pawsitive (2026-12-08)

Pawsitive at `7686439` plus two local changes: `swift-snapshot-testing` pinned `exact: "1.19.7"`, and the
snapshot helper's device check accepting simulator clones ("Clone N of iPhone 17e"). Config as in Phase 1, plus
`destination: platform=iOS Simulator,name=iPhone 17e` and `parallelTesting: true`. Xcode 27.2 (27B52),
iPhone 17e simulator, iOS 27.2 (24B8117). Times are wall-clock for the whole command, including `xcodegen`,
graph loading and hashing. The generated workspace's DerivedData was warm after the first run.

| Run | Ran | Cached | Result | Time |
|---|---|---|---|---|
| Everything, parallel testing **on**, before the clone fix | 19 | 0 | 14 passed, 5 failed (see below) | 437 s |
| Everything, parallel testing **off** | 19 | 0 | 19 passed, 629 tests | 987 s |
| Repeat with nothing changed | 0 | 19 | — | 1.5 s |
| Everything, parallel testing **on**, with the clone fix | 19 | 0 | 19 passed, 629 tests, no flaky | 355 s |
| Repeat with nothing changed | 0 | 19 | — | 1.8 s |
| One test file in `PawsitiveCore` changed | 1 | 18 | passed | 22 s |

UI tests (`Pawsitive.xcodeproj:PawsitiveUITests`, 59 tests) are most of the full-run time: their test
cases add up to ~1,030 s, which parallel testing on clones brings down to roughly a third.

**What failed in the first run.** Pawsitive's snapshot helper stops the process unless the simulator is
named exactly "iPhone 17e", and parallel testing runs on clones named "Clone N of iPhone 17e". Every
snapshot-test package crashed. The tool now leaves parallel testing off unless `parallelTesting: true`, with
`serialTargets` for targets that can't run on clones, and Pawsitive's check accepts clones.
`ActivityTimelineTests/testTheDayShowsEachLogAndFilteringNarrowsIt` failed an accessibility audit
("Potentially inaccessible text") in that run and passed in both later ones; worth watching.

**Two Xcode behaviours that shaped the runner:**

- `xcodebuild` can't see the test targets of a local package the project only reaches through another
  package. Running `CoreTests` in the SampleApp fixture through the app's project failed with "Unable to find a
  destination". Hence the generated workspace that references every project and local package.
- Two test modules with the same name can't build in one `xcodebuild` run ("duplicate output file"). Pawsitive
  has `PawsitiveUITests` twice, so it runs in two batches.
