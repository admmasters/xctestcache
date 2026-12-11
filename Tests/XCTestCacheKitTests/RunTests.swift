import Foundation
import Testing
@testable import XCTestCacheKit

@Suite struct CacheErrorTests {
    struct BrokenCache: ResultCache {
        struct Failure: Error {}
        func get(_ key: String) throws -> CacheEntry? { throw Failure() }
        func put(_ entry: CacheEntry) throws { throw Failure() }
    }

    static let entry = CacheEntry(
        key: "abc", target: TargetID(container: "App.xcodeproj", name: "AppTests"), flakyTests: [], testCount: 1,
        durationSeconds: 1, xcodeBuild: "Xcode", destination: "sim", commit: "sha", dirty: false, recordedAt: Date()
    )

    @Test func anUnreadableEntryIsAMissWithAWarning() throws {
        var warnings: [String] = []
        #expect(RunPlanner.lookup("abcdef0123456789", in: BrokenCache(), warnings: &warnings) == nil)
        #expect(warnings.count == 1 && warnings[0].contains("abcdef012345"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-corrupt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "{ not json".write(to: dir.appendingPathComponent("abc.json"), atomically: true, encoding: .utf8)
        #expect(RunPlanner.lookup("abc", in: LocalCache(directory: dir), warnings: &warnings) == nil)
        #expect(warnings.count == 2)
    }

    @Test func aFailedWriteIsLoggedAndTheRunGoesOn() {
        var logged: [String] = []
        TestRunner.record(Self.entry, label: "App.xcodeproj:AppTests", in: BrokenCache()) { logged.append($0) }
        #expect(logged.count == 1 && logged[0].hasPrefix("warning:") && logged[0].contains("App.xcodeproj:AppTests"))
    }
}

@Suite struct ResultBundleTests {
    /// Captured from a real run: AppTests has a failing and a flaky XCTest,
    /// FeatureTests has a flaky Swift Testing test, AppUITests passes.
    static let bundles: [BundleResult] = {
        let url = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/xcresult/flaky-and-failing.json")
        return try! ResultBundle.parse(Data(contentsOf: url))
    }()

    func bundle(_ name: String) throws -> BundleResult {
        try #require(Self.bundles.first { $0.name == name })
    }

    @Test func readsEveryBundleWithItsContainer() {
        #expect(Set(Self.bundles.map(\.name)) == ["AppTests", "AppUITests", "FeatureTests"])
        #expect(Self.bundles.first { $0.name == "FeatureTests" }?.containerName == "Feature")
        #expect(Self.bundles.first { $0.name == "AppTests" }?.containerName == "SampleApp")
    }

    @Test func failingBundleIsNotPassedAndNamesTheFailure() throws {
        let app = try bundle("AppTests")
        #expect(!app.passed)
        #expect(app.failedTests == ["AppTests/testBroken()"])
        #expect(app.flakyTests == ["AppTests/testFlaky()"])
        #expect(app.testCount == 3)
    }

    @Test func passOnRetryIsPassedButFlaky() throws {
        let feature = try bundle("FeatureTests")
        #expect(feature.passed)
        #expect(feature.flakyTests == ["flaky()"])
        #expect(feature.failedTests.isEmpty)
    }

    /// Skipped tests didn't run, so they're listed apart and not counted; they don't fail the bundle,
    /// even one where every test skipped (xcresulttool reports that bundle as "Skipped").
    @Test func skippedTestsAreListedApartAndDoNotFail() throws {
        func testCase(_ name: String, _ result: String) -> String {
            #"{"name":"\#(name)","nodeIdentifier":"UITests/\#(name)","nodeType":"Test Case","result":"\#(result)"}"#
        }
        func bundle(_ name: String, _ result: String, _ cases: [String]) -> String {
            #"{"name":"\#(name)","nodeType":"UI test bundle","result":"\#(result)","nodeIdentifierURL":"test://com.apple.xcode/App/\#(name)","#
                + #""children":[{"name":"UITests","nodeType":"Test Suite","children":[\#(cases.joined(separator: ","))]}]}"#
        }
        let json = #"{"testNodes":[{"nodeType":"Test Plan","children":["#
            + bundle("SomeRan", "Passed", [testCase("testA()", "Passed"), testCase("testB()", "Skipped")]) + ","
            + bundle("NoneRan", "Skipped", [testCase("testC()", "Skipped")])
            + "]}]}"
        let bundles = try ResultBundle.parse(Data(json.utf8))
        let someRan = try #require(bundles.first { $0.name == "SomeRan" })
        #expect(someRan.passed && someRan.testCount == 1)
        #expect(someRan.passedTestIdentifiers == ["SomeRan/UITests/testA()"])
        #expect(someRan.skippedTestIdentifiers == ["SomeRan/UITests/testB()"])
        let noneRan = try #require(bundles.first { $0.name == "NoneRan" })
        #expect(noneRan.passed && noneRan.testCount == 0 && noneRan.skippedTestIdentifiers.count == 1)
    }

    static func parse(bundleResult: String, suiteResult: String, cases: [(String, String?)], suiteChildren: [String] = []) throws -> BundleResult {
        let caseJSON = cases.map { name, result in
            let field = result.map { #","result":"\#($0)""# } ?? ""
            return #"{"name":"\#(name)","nodeIdentifier":"Suite/\#(name)","nodeType":"Test Case"\#(field)}"#
        }
        let json = #"{"testNodes":[{"nodeType":"Test Plan","children":[{"name":"T","nodeType":"Unit test bundle","result":"\#(bundleResult)","#
            + #""children":[{"name":"Suite","nodeType":"Test Suite","result":"\#(suiteResult)","children":["#
            + (caseJSON + suiteChildren).joined(separator: ",") + "]}]}]}]}"
        return try #require(ResultBundle.parse(Data(json.utf8)).first)
    }

    /// A test that didn't finish (a crash, a hang) has no positive result. It's a failure, not a pass.
    @Test func aTestWithNoPositiveResultIsAFailure() throws {
        let result = try Self.parse(bundleResult: "Failed", suiteResult: "Failed", cases: [
            ("a()", "Passed"), ("b()", "unknown"), ("c()", nil), ("d()", "Expected Failure"),
        ])
        #expect(!result.passed && !result.unexplainedFailure)
        #expect(result.failedTestIdentifiers == ["T/Suite/b()", "T/Suite/c()"])
        #expect(result.passedTestIdentifiers == ["T/Suite/a()", "T/Suite/d()"])
    }

    /// A crash reported on the suite may have stopped other tests running, so no retry of the
    /// failed tests can clear it.
    @Test func aFailureOnTheSuiteIsUnexplained() throws {
        let message = #"{"name":"Crash: T at <external symbol>","nodeType":"Failure Message"}"#
        let crashed = try Self.parse(
            bundleResult: "Failed", suiteResult: "Failed", cases: [("a()", "Failed")], suiteChildren: [message]
        )
        #expect(!crashed.passed && crashed.unexplainedFailure && !Retry.isRetryable(crashed))
    }

    @Test func aFailedSuiteOrBundleWithNoFailedTestIsUnexplained() throws {
        let suite = try Self.parse(bundleResult: "Failed", suiteResult: "Failed", cases: [("a()", "Passed")])
        #expect(!suite.passed && suite.unexplainedFailure)
        let bundle = try Self.parse(bundleResult: "Failed", suiteResult: "Passed", cases: [("a()", "Passed")])
        #expect(!bundle.passed && bundle.unexplainedFailure)
    }

    @Test func cleanPassHasNoFlakes() throws {
        let ui = try bundle("AppUITests")
        #expect(ui.passed && ui.flakyTests.isEmpty && ui.testCount == 1)
    }

    /// `-only-testing` takes `<Bundle>/<nodeIdentifier>`: `Class/method()` for XCTest, the
    /// function (with any suites) for Swift Testing.
    @Test func identifiersAreOnlyTestingArguments() throws {
        let app = try bundle("AppTests")
        #expect(app.failedTestIdentifiers == ["AppTests/AppTests/testBroken()"])
        #expect(Set(app.passedTestIdentifiers) == ["AppTests/AppTests/testExample()", "AppTests/AppTests/testFlaky()"])
        #expect(Set(try bundle("FeatureTests").passedTestIdentifiers) == ["FeatureTests/flaky()", "FeatureTests/greeting()"])
    }
}

@Suite struct DestinationTests {
    static let runtimes = Data(#"""
    {"runtimes": [
      {"identifier": "rt.iOS-26-0", "platform": "iOS", "version": "26.0", "buildversion": "23A100", "isAvailable": true},
      {"identifier": "rt.iOS-27-2", "platform": "iOS", "version": "27.2", "buildversion": "24B8117", "isAvailable": true}
    ]}
    """#.utf8)
    static let devices = Data(#"""
    {"devices": {
      "rt.iOS-26-0": [{"udid": "OLD", "name": "iPhone 17e", "deviceTypeIdentifier": "dt.iPhone-17e"}],
      "rt.iOS-27-2": [{"udid": "NEW", "name": "iPhone 17e", "deviceTypeIdentifier": "dt.iPhone-17e"},
                      {"udid": "PRO", "name": "iPhone 17 Pro", "deviceTypeIdentifier": "dt.iPhone-17-Pro"}]
    }}
    """#.utf8)

    func resolve(_ spec: String) throws -> ResolvedDestination {
        try DestinationResolver.resolve(fields: DestinationResolver.parse(spec), devicesJSON: Self.devices, runtimesJSON: Self.runtimes)
    }

    @Test func picksNewestOSByDefault() throws {
        let d = try resolve("platform=iOS Simulator,name=iPhone 17e")
        #expect(d.udid == "NEW")
        #expect(d.hashInput == "iOS Simulator|dt.iPhone-17e|27.2|24B8117")
        #expect(d.xcodebuildArgument == "id=NEW")
    }

    @Test func honoursExplicitOS() throws {
        #expect(try resolve("platform=iOS Simulator,name=iPhone 17e,OS=26.0").udid == "OLD")
    }

    @Test func resolvesByID() throws {
        #expect(try resolve("id=PRO").name == "iPhone 17 Pro")
    }

    @Test func hashInputDoesNotDependOnTheMachine() throws {
        // Same device type and OS on another Mac has another UDID but the same key input.
        let d = try resolve("name=iPhone 17e")
        #expect(!d.hashInput.contains(d.udid))
    }

    @Test func noMatchThrows() {
        #expect(throws: DestinationResolver.ResolveError.self) { try resolve("name=iPad") }
    }
}

@Suite struct BatchTests {
    @Test func sameNamedTargetsGoToDifferentBatches() {
        let a = Target(id: TargetID(container: "App.xcodeproj", name: "AppUITests"), kind: .uiTests)
        let b = Target(id: TargetID(container: "Packages/AppUI", name: "AppUITests"), kind: .packageTests)
        let c = Target(id: TargetID(container: "Packages/Core", name: "CoreTests"), kind: .packageTests)
        let batches = Batches.split([a, b, c])
        #expect(batches.count == 2)
        #expect(batches.allSatisfy { Set($0.map(\.id.name)).count == $0.count })
        #expect(batches.flatMap { $0 }.count == 3)
    }
}

@Suite struct WorkspaceTests {
    @Test func containerPathsAreRelativeToTheWorkspaceDirectory() {
        let rel = GeneratedWorkspace.relativePath(
            from: URL(fileURLWithPath: "/Users/me/Library/Caches/xctestcache/workspaces/repo-1"),
            to: URL(fileURLWithPath: "/Users/me/src/repo/Packages/Core")
        )
        #expect(rel == "../../../../../src/repo/Packages/Core")
    }

    @Test func schemeReferencesPackageAndProjectTestTargets() {
        let ws = GeneratedWorkspace(repoRoot: URL(fileURLWithPath: "/r"), baseDirectory: URL(fileURLWithPath: "/c"))
        let xml = ws.schemeXML(for: [
            Target(id: TargetID(container: "App.xcodeproj", name: "AppTests"), kind: .unitTests,
                   buildable: Buildable(blueprintID: "ABC123", buildableName: "AppTests.xctest", containerName: "App")),
            Target(id: TargetID(container: "Packages/Core", name: "CoreTests"), kind: .packageTests,
                   buildable: Buildable(blueprintID: "CoreTests", buildableName: "CoreTests", containerName: "Core")),
        ], parallelizable: { _ in false })
        #expect(xml.contains(#"parallelizable = "NO""#))
        #expect(xml.contains(#"BlueprintIdentifier = "ABC123""#))
        #expect(xml.contains(#"ReferencedContainer = "container:../../../r/App.xcodeproj""#))
        #expect(xml.contains(#"ReferencedContainer = "container:../../../r/Packages/Core""#))
    }

    /// A version bump in the project's Package.resolved must reach the workspace, but pins that
    /// resolution added to the workspace's own copy stay while the project's file is unchanged.
    @Test func packageResolvedIsSeededAgainWhenTheProjectsChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ws = GeneratedWorkspace(repoRoot: dir.appendingPathComponent("repo"), baseDirectory: dir.appendingPathComponent("cache"))
        let seed = dir.appendingPathComponent("Package.resolved")
        func resolved() throws -> String { try String(contentsOf: ws.resolvedFile, encoding: .utf8) }

        #expect(try !ws.write(containers: [], seedResolved: seed))
        #expect(!FileManager.default.fileExists(atPath: ws.resolvedFile.path))

        try "v1".write(to: seed, atomically: true, encoding: .utf8)
        #expect(try ws.write(containers: [], seedResolved: seed))
        #expect(try resolved() == "v1")

        try "v1 plus resolved".write(to: ws.resolvedFile, atomically: true, encoding: .utf8)
        #expect(try !ws.write(containers: [], seedResolved: seed))
        #expect(try resolved() == "v1 plus resolved")

        try "v2".write(to: seed, atomically: true, encoding: .utf8)
        #expect(try ws.write(containers: [], seedResolved: seed))
        #expect(try resolved() == "v2")

        try FileManager.default.removeItem(at: ws.resolvedFile)
        #expect(try ws.write(containers: [], seedResolved: seed))
        #expect(try resolved() == "v2")
    }

    @Test func workspacePathIsStablePerRepo() {
        let a = GeneratedWorkspace(repoRoot: URL(fileURLWithPath: "/src/app"), baseDirectory: URL(fileURLWithPath: "/c"))
        let b = GeneratedWorkspace(repoRoot: URL(fileURLWithPath: "/src/app"), baseDirectory: URL(fileURLWithPath: "/c"))
        let other = GeneratedWorkspace(repoRoot: URL(fileURLWithPath: "/src/other/app"), baseDirectory: URL(fileURLWithPath: "/c"))
        #expect(a.url == b.url)
        #expect(a.url != other.url)
    }
}

@Suite struct ResolvedPinsTests {
    @Test func parsesV2Pins() throws {
        let json = #"""
        {"pins": [{"identity": "swift-snapshot-testing", "kind": "remoteSourceControl",
                   "location": "https://github.com/pointfreeco/swift-snapshot-testing",
                   "state": {"revision": "abc", "version": "1.19.7"}}], "version": 2}
        """#
        #expect(try ResolvedPins.parse(Data(json.utf8)) == ["swift-snapshot-testing": "1.19.7@abc"])
    }
}

@Suite struct LocalCacheTests {
    @Test func roundTripsAnEntry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-cache-\(UUID().uuidString)")
        let cache = LocalCache(directory: dir)
        let entry = CacheEntry(
            key: "k1", target: TargetID(container: "P", name: "T"), flakyTests: ["a()"], testCount: 3,
            durationSeconds: 1.5, xcodeBuild: "27B52", destination: "iPhone", commit: "abc", dirty: false,
            recordedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(try cache.get("k1") == nil)
        try cache.put(entry)
        #expect(try cache.get("k1") == entry)
    }
}

/// Cache keys over the SampleApp fixture.
@Suite struct HashingTests {
    static func fixtureCopy() throws -> (URL, TargetGraph) {
        let source = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/SampleApp")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-hash-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: source, to: root)
        let paths = RepoPaths(root: root)
        let graph = try GraphBuilder(paths: paths, projectInputs: ["project.yml"])
            .build(.project(root.appendingPathComponent("SampleApp.xcodeproj")))
        return (paths.root, graph)
    }

    func keys(_ root: URL, _ graph: TargetGraph, context: String = "ctx") -> [TargetID: String] {
        let hasher = TargetHasher(graph: graph, paths: RepoPaths(root: root), pins: [:])
        return Dictionary(uniqueKeysWithValues: graph.testTargets.map { ($0.id, hasher.key($0.id, context: context)) })
    }

    func changed(_ a: [TargetID: String], _ b: [TargetID: String]) -> Set<String> {
        Set(a.keys.filter { a[$0] != b[$0] }.map(\.description))
    }

    /// `Sources/Feature/Resources` links to `Shared/Resources`: a change in the linked folder is a
    /// change to Feature, and a link cycle doesn't loop.
    @Test func filesInASymlinkedDirectoryAreHashed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Shared/Resources"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Sources/Feature"), withIntermediateDirectories: true)
        try "1".write(to: root.appendingPathComponent("Shared/Resources/strings.json"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("Sources/Feature/A.swift"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("Sources/Feature/Resources").path,
                                  withDestinationPath: "../../Shared/Resources")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("Shared/Resources/loop").path,
                                  withDestinationPath: "..")

        let id = TargetID(container: "Pkg", name: "Feature")
        let graph = TargetGraph(targets: [Target(id: id, kind: .library, owned: [.directory("Sources/Feature")])])
        func hasher() -> TargetHasher { TargetHasher(graph: graph, paths: RepoPaths(root: root), pins: [:]) }
        let files = hasher().files(under: "Sources/Feature")
        #expect(files.contains("Sources/Feature/A.swift"))
        #expect(files.contains("Sources/Feature/Resources"))
        #expect(files.contains("Sources/Feature/Resources/strings.json"))

        let before = hasher().hash(id)
        try "2".write(to: root.appendingPathComponent("Shared/Resources/strings.json"), atomically: true, encoding: .utf8)
        #expect(hasher().hash(id) != before)
    }

    @Test func aDirectoryInHashFilesIsHashedFileByFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-hashdir-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Config/env"), withIntermediateDirectories: true)
        try "a".write(to: root.appendingPathComponent("Config/env/test.env"), atomically: true, encoding: .utf8)
        try "k".write(to: root.appendingPathComponent("key.txt"), atomically: true, encoding: .utf8)
        func lines() -> [String] {
            let hasher = TargetHasher(graph: TargetGraph(targets: []), paths: RepoPaths(root: root), pins: [:])
            return RunPlanner.hashFileLines(["key.txt", "Config"], hasher: hasher)
        }
        let before = lines()
        #expect(before.count == 3 && before[1].hasPrefix("  Config/env/test.env "))
        try "b".write(to: root.appendingPathComponent("Config/env/test.env"), atomically: true, encoding: .utf8)
        #expect(lines() != before)
        // A plain file adds no lines of its own beyond its digest.
        #expect(TargetHasher(graph: TargetGraph(targets: []), paths: RepoPaths(root: root), pins: [:]).files(under: "key.txt").isEmpty)
    }

    @Test func anUnownedSubmoduleIsHashedByItsContents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-submodule-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = dir.appendingPathComponent("lib"), app = dir.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        func git(_ args: String..., in url: URL) throws {
            try Shell.run(["git", "-c", "user.email=t@e", "-c", "user.name=t", "-c", "protocol.file.allow=always"] + args, in: url)
        }
        try git("init", "-q", "-b", "main", in: lib)
        try "A = 1".write(to: lib.appendingPathComponent("config.xcconfig"), atomically: true, encoding: .utf8)
        try git("add", ".", in: lib)
        try git("commit", "-q", "-m", "v1", in: lib)
        try git("init", "-q", "-b", "main", in: app)
        try git("submodule", "add", "-q", "../lib", "Vendor/Config", in: app)

        func digest() throws -> String {
            let hasher = TargetHasher(graph: TargetGraph(targets: []), paths: RepoPaths(root: app), pins: [:])
            let files = try ChangeSet.paths(["ls-files", "-co", "--exclude-standard"], in: app)
            #expect(files.contains("Vendor/Config"))
            return hasher.unownedDigest(repoFiles: files, ignore: []).digest
        }
        let before = try digest()
        try "A = 2".write(to: app.appendingPathComponent("Vendor/Config/config.xcconfig"), atomically: true, encoding: .utf8)
        #expect(try digest() != before)
    }

    /// A remote whose identity was guessed (`snapshottesting`) and matches no pin
    /// (`swift-snapshot-testing`) must still change the key when the pins change.
    @Test func aRemoteMissingFromThePinsIsKeyedOnEveryPin() {
        let id = TargetID(container: "Packages/Feature", name: "FeatureTests")
        let graph = TargetGraph(targets: [Target(
            id: id, kind: .packageTests,
            external: [ExternalDependency(package: "snapshottesting", product: "SnapshotTesting")]
        )])
        let root = RepoPaths(root: FileManager.default.temporaryDirectory)
        func hash(_ pins: [String: String]) -> String { TargetHasher(graph: graph, paths: root, pins: pins).hash(id) }
        #expect(hash(["swift-snapshot-testing": "1.17.0@a"]) != hash(["swift-snapshot-testing": "1.18.0@b"]))
        // A pin that does match is all that counts: other pins moving leave the key alone.
        let matched = TargetGraph(targets: [Target(
            id: id, kind: .packageTests,
            external: [ExternalDependency(package: "swift-snapshot-testing", product: "SnapshotTesting")]
        )])
        func matchedHash(_ pins: [String: String]) -> String { TargetHasher(graph: matched, paths: root, pins: pins).hash(id) }
        #expect(matchedHash(["swift-snapshot-testing": "1@a", "other": "1@x"]) == matchedHash(["swift-snapshot-testing": "1@a", "other": "2@y"]))
    }

    /// A and B depend on each other and T depends on B. Hashing A first must not cache B with a
    /// stand-in for A, or T's key misses A's files.
    @Test func everyTargetInACycleReachesTheKeyWhateverTheOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-cycle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["A", "B", "T"] {
            try name.write(to: dir.appendingPathComponent("\(name).swift"), atomically: true, encoding: .utf8)
        }
        func id(_ name: String) -> TargetID { TargetID(container: "P", name: name) }
        let graph = TargetGraph(targets: [
            Target(id: id("A"), kind: .library, owned: [.file("A.swift")], dependencies: [id("B")]),
            Target(id: id("B"), kind: .library, owned: [.file("B.swift")], dependencies: [id("A")]),
            Target(id: id("T"), kind: .unitTests, owned: [.file("T.swift")], dependencies: [id("B")]),
        ])
        func keyOfT() -> String {
            let hasher = TargetHasher(graph: graph, paths: RepoPaths(root: dir), pins: [:])
            _ = hasher.hash(id("A"))
            return hasher.hash(id("T"))
        }
        let before = keyOfT()
        #expect(before == TargetHasher(graph: graph, paths: RepoPaths(root: dir), pins: [:]).hash(id("T")))
        try "A2".write(to: dir.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        #expect(keyOfT() != before)
    }

    @Test func keysAreStableAndFollowTheGraph() throws {
        let (root, graph) = try Self.fixtureCopy()
        let before = keys(root, graph)
        #expect(before == keys(root, graph))

        let file = root.appendingPathComponent("Packages/TestSupport/Sources/TestSupport/TestSupport.swift")
        try (String(contentsOf: file, encoding: .utf8) + "\n// change").write(to: file, atomically: true, encoding: .utf8)
        #expect(changed(before, keys(root, graph)) == ["Packages/Feature:FeatureTests"])
    }

    @Test func coreChangeInvalidatesEverythingAbove() throws {
        let (root, graph) = try Self.fixtureCopy()
        let before = keys(root, graph)
        let file = root.appendingPathComponent("Packages/Core/Sources/Core/Core.swift")
        try (String(contentsOf: file, encoding: .utf8) + "\n// change").write(to: file, atomically: true, encoding: .utf8)
        #expect(changed(before, keys(root, graph)).count == 5)
    }

    @Test func contextChangesEveryKey() throws {
        let (root, graph) = try Self.fixtureCopy()
        #expect(changed(keys(root, graph, context: "a"), keys(root, graph, context: "b")).count == 5)
    }

    @Test func buildDirectoriesAreNotHashed() throws {
        let (root, graph) = try Self.fixtureCopy()
        let before = keys(root, graph)
        let junk = root.appendingPathComponent("Packages/Core/Sources/Core/.build")
        try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
        try "x".write(to: junk.appendingPathComponent("junk"), atomically: true, encoding: .utf8)
        #expect(before == keys(root, graph))
    }

    @Test func remotePinIsPartOfTheKey() {
        let id = TargetID(container: "P", name: "Tests")
        let graph = TargetGraph(targets: [
            Target(id: id, kind: .packageTests, external: [ExternalDependency(package: "dep", product: "Dep")]),
        ])
        let paths = RepoPaths(root: URL(fileURLWithPath: "/nonexistent"))
        let a = TargetHasher(graph: graph, paths: paths, pins: ["dep": "1.0.0@a"]).key(id, context: "")
        let b = TargetHasher(graph: graph, paths: paths, pins: ["dep": "1.0.1@b"]).key(id, context: "")
        #expect(a != b)
    }
}

@Suite struct ParallelismTests {
    static let appUI = Target(
        id: TargetID(container: "App.xcodeproj", name: "AppUITests"), kind: .uiTests,
        buildable: Buildable(blueprintID: "UI1", buildableName: "AppUITests.xctest", containerName: "App"))
    static let packageUI = Target(
        id: TargetID(container: "Packages/AppUI", name: "AppUITests"), kind: .packageTests,
        buildable: Buildable(blueprintID: "AppUITests", buildableName: "AppUITests", containerName: "AppUI"))
    static let core = Target(
        id: TargetID(container: "Packages/Core", name: "CoreTests"), kind: .packageTests,
        buildable: Buildable(blueprintID: "CoreTests", buildableName: "CoreTests", containerName: "Core"))

    @Test func offByDefault() {
        let policy = ParallelPolicy(config: Config())
        #expect(!policy.isParallel(Self.core))
    }

    @Test func serialTargetsMatchByNameOrByContainerAndName() {
        let byName = ParallelPolicy(config: Config(parallelTesting: true, serialTargets: ["CoreTests"]))
        #expect(!byName.isParallel(Self.core))
        #expect(byName.isParallel(Self.appUI))

        // A bare name matches every target with that name; container:name picks one.
        let scoped = ParallelPolicy(config: Config(parallelTesting: true, serialTargets: ["Packages/AppUI:AppUITests"]))
        #expect(!scoped.isParallel(Self.packageUI))
        #expect(scoped.isParallel(Self.appUI))

        let globbed = ParallelPolicy(config: Config(parallelTesting: true, serialTargets: ["Packages/**"]))
        #expect(!globbed.isParallel(Self.core))
        #expect(globbed.isParallel(Self.appUI))
    }

    @Test func schemeMarksEachTestableFromThePolicy() {
        let ws = GeneratedWorkspace(repoRoot: URL(fileURLWithPath: "/r"), baseDirectory: URL(fileURLWithPath: "/c"))
        let policy = ParallelPolicy(config: Config(parallelTesting: true, serialTargets: ["CoreTests"]))
        let xml = ws.schemeXML(for: [Self.appUI, Self.core], parallelizable: policy.isParallel)
        let appLine = try! #require(xml.components(separatedBy: "\n").first { $0.contains("TestableReference") })
        #expect(appLine.contains(#"parallelizable = "YES""#))
        #expect(xml.components(separatedBy: #"parallelizable = "NO""#).count == 2)
    }

    @Test func workersBecomeAnXcodebuildArgument() {
        #expect(ParallelPolicy(config: Config(parallelTesting: true, parallelWorkers: 3)).xcodebuildArguments
            == ["-parallel-testing-worker-count", "3"])
        #expect(ParallelPolicy(config: Config(parallelTesting: true)).xcodebuildArguments.isEmpty)
        #expect(ParallelPolicy(config: Config(parallelTesting: false, parallelWorkers: 3)).xcodebuildArguments.isEmpty)
    }

    @Test func parsesParallelismConfig() throws {
        let config = try Config.parse("""
        parallelTesting: true
        parallelWorkers: 4
        serialTargets: [Pawsitive.xcodeproj:PawsitiveUITests]
        """)
        #expect(config.parallelTesting && config.parallelWorkers == 4)
        #expect(config.serialTargets == ["Pawsitive.xcodeproj:PawsitiveUITests"])
    }
}
