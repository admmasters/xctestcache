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
