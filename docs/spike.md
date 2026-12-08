# Phase 0 spike — existing tools on Pawsitive

Date: 2026-12-08 · Xcode 27.2 (27B52) · Swift 6.4.2

## Method

Replayed the last 20 first-parent commits of Pawsitive. For each commit `C`:
regenerate with XcodeGen, then compare the test bundles selected for `git diff C~1 C` by:

- `scripts/test-affected.py --ui` (Pawsitive's in-repo script: git diff, package-level, regex parsing)
- `xcode-selective-test` 0.16.3 (XcodeSelectiveTesting; target-level, reads the `.xcodeproj` + local packages)

Tuist 4.219.0 was checked by reading its CLI and docs, not run end to end (see below).

## Results

| Commit | Files | Script | XST | Notes |
|---|---|---|---|---|
| 19 of 20 commits | | = | = | Identical selections |
| `a4af2e7` | 40 | 10 | 6 | See finding 1 and 2 |
| `7686439`, `e220594`, `1ae3f4d` | 2 / 4 / 11 | 0 | 0 | See finding 3 |

### Finding 1 — package-level propagation over-selects

`a4af2e7` changed `PawsitiveSnapshotTesting` (a test-support package). The script propagates at package
level, so it selected `InsightsTab`, `OnboardingJourney`, `SettingsTab` tests — whose test targets don't
depend on `PawsitiveSnapshotTesting` at all. **Target-level graphs are worth it**: the package manifest
declares the dependency, but only one target uses it.

### Finding 2 — XcodeSelectiveTesting misses test-only package dependencies (false negative)

Changing only `PawsitiveSnapshotTesting/Sources/.../PawsitiveSnapshotTesting.swift` makes XST select
**nothing**. But `PawsitiveUI`'s test target (`PawsitiveUITests`) depends on it, as do other packages'
snapshot test targets. A package referenced only by `.testTarget` dependencies, and not by the Xcode
project, is not in XST's graph.

Also note: the `PawsitiveUI` package test target is named `PawsitiveUITests`, **the same name as the
app's XCUITest bundle**. Our tool must identify targets by (container, name), never by name alone.

### Finding 3 — unowned files select nothing in both tools

- `7686439` changed `Makefile` and `scripts/test-affected.py` → 0 tests. Probably fine, but neither tool
  knows that; it's a silent assumption.
- `e220594`, `1ae3f4d`: docs/specs/CLAUDE.md only → 0 tests. Correct.

Matches plan decision: unowned files force a full run unless on the config ignore list. Pawsitive's
ignore list would be roughly `docs/**`, `specs/**`, `**/*.md`, `.swiftlint.yml`, `scripts/**`, `Makefile`.

### Finding 4 — Tuist selective testing needs a Tuist server

`tuist xcodebuild test` (the path for non-Tuist-generated projects) gets its selective-testing and
results data from a Tuist server (tuist-hosted or self-hosted) and needs `tuist auth`. It can't use a
plain S3/MinIO bucket we own. Not a fit for "test locally, then bring our own S3".

### Finding 5 — `Package.resolved` can't simply be committed in an XcodeGen project

Plan Q12 assumed Pawsitive would commit `Package.resolved`. But for an XcodeGen project the app-level
`Package.resolved` lives inside the generated (gitignored) `.xcodeproj`, and each local package resolves
on its own when tested standalone. `swift-snapshot-testing` is declared `from: "1.17.0"`, so its resolved
version can move with no git change.

→ The tool must **always hash the resolved pins after `prepare` + package resolution**, whether or not a
lockfile is committed. The fallback becomes the default path. Pinning `exact:` in Pawsitive is a separate,
optional choice.

## What we keep from each

- From XST: reading the `.xcodeproj` with XcodeProj plus local packages works well, and its `--json`/`--dot`
  outputs are good models for `explain`.
- From the script: transitive propagation through *every* manifest dependency, including test-only ones.
- Neither caches results; neither hashes build settings, toolchain or destination.

## Oracle for Phase 1

The script over-selects (finding 1), so "superset of the script" is too strict as an exit check.
Revised: on replayed history the new tool must select **every test target whose transitive target-level
dependency closure contains a changed file**, verified against a hand-checked set of replayed commits.
Any test target the script selects that we don't must be explained by finding 1.
