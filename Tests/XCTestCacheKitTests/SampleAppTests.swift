import Foundation
import Testing
@testable import XCTestCacheKit

/// Graph loading and selection against the SampleApp fixture:
///
///   App (XcodeGen) ─► Feature ─► Core
///       └──────────► AppUI ───► Core
///   AppTests, AppUITests (Xcode) ─► App
///   FeatureTests ─► Feature, TestSupport   (TestSupport is only used by tests)
///   AppUI package test target is *also* named AppUITests.
@Suite struct SampleAppTests {
    static let fixture: (root: URL, graph: TargetGraph) = {
        let source = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/SampleApp")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xctestcache-\(UUID().uuidString)")
        try! FileManager.default.copyItem(at: source, to: root)
        let paths = RepoPaths(root: root)
        let graph = try! GraphBuilder(paths: paths, projectInputs: ["project.yml"])
            .build(.project(root.appendingPathComponent("SampleApp.xcodeproj")))
        return (paths.root, graph)
    }()

    static let app = TargetID(container: "SampleApp.xcodeproj", name: "App")
    static let appTests = TargetID(container: "SampleApp.xcodeproj", name: "AppTests")
    static let appUITests = TargetID(container: "SampleApp.xcodeproj", name: "AppUITests")
    static let coreTests = TargetID(container: "Packages/Core", name: "CoreTests")
    static let featureTests = TargetID(container: "Packages/Feature", name: "FeatureTests")
    static let appUIPackageTests = TargetID(container: "Packages/AppUI", name: "AppUITests")

    func selected(_ files: [String], ignore: [String] = ["docs/**", "*.md"]) -> AffectedResult {
        let root = Self.fixture.root
        return AffectedAnalysis(graph: Self.fixture.graph, ignore: ignore) {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }.analyze(files)
    }

    func ids(_ result: AffectedResult) -> Set<TargetID> { Set(result.selected.map(\.target)) }

    @Test func loadsEveryTestTargetWithDistinctIDsForSameNames() {
        let tests = Set(Self.fixture.graph.testTargets.map(\.id))
        #expect(tests == [Self.appTests, Self.appUITests, Self.coreTests, Self.featureTests, Self.appUIPackageTests])
    }

    @Test func resolvesXcodeAndPackageDependencies() {
        let g = Self.fixture.graph.targets
        #expect(g[Self.appTests]?.dependencies.contains(Self.app) == true)
        #expect(g[Self.appUITests]?.dependencies.contains(Self.app) == true)
        #expect(g[Self.app]?.dependencies == [
            TargetID(container: "Packages/Feature", name: "Feature"),
            TargetID(container: "Packages/AppUI", name: "AppUI"),
        ])
        #expect(g[Self.featureTests]?.dependencies.contains(TargetID(container: "Packages/TestSupport", name: "TestSupport")) == true)
    }

    @Test func coreChangeReachesEverythingAbove() {
        let result = selected(["Packages/Core/Sources/Core/Core.swift"])
        #expect(!result.fullRun)
        #expect(ids(result) == [Self.coreTests, Self.featureTests, Self.appUIPackageTests, Self.appTests, Self.appUITests])
    }

    @Test func testOnlyPackageChangeSelectsOnlyItsTestUsers() {
        // The XcodeSelectiveTesting false negative from the spike.
        let result = selected(["Packages/TestSupport/Sources/TestSupport/TestSupport.swift"])
        #expect(ids(result) == [Self.featureTests])
    }

    @Test func appChangeSelectsOnlyAppTests() {
        #expect(ids(selected(["App/SampleApp.swift"])) == [Self.appTests, Self.appUITests])
    }

    @Test func appUIPackageTestChangeDoesNotSelectTheAppUIBundle() {
        let result = selected(["Packages/AppUI/Tests/AppUITests/AppUITests.swift"])
        #expect(ids(result) == [Self.appUIPackageTests])
    }

    @Test func manifestChangeAffectsTheWholePackage() {
        #expect(ids(selected(["Packages/Feature/Package.swift"])) == [Self.featureTests, Self.appTests, Self.appUITests])
    }

    @Test func projectInputChangeAffectsEveryProjectTarget() {
        #expect(ids(selected(["project.yml"])) == [Self.appTests, Self.appUITests])
    }

    @Test func infoPlistIsOwnedByTheApp() {
        #expect(ids(selected(["App/Info.plist"])) == [Self.appTests, Self.appUITests])
    }

    @Test func deletedFileIsAttributedToItsSourceDirectory() {
        #expect(ids(selected(["App/Deleted.swift"])) == [Self.appTests, Self.appUITests])
    }

    @Test func ignoredFilesSelectNothing() {
        let result = selected(["docs/readme.md", "README.md"])
        #expect(result.selected.isEmpty)
        #expect(result.ignoredFiles == ["docs/readme.md", "README.md"])
    }

    @Test func unownedFileForcesFullRun() {
        let result = selected(["scripts/ci.sh"])
        #expect(result.fullRun)
        #expect(result.unownedFiles == ["scripts/ci.sh"])
        #expect(ids(result).count == 5)
    }

    @Test func reasonNamesTheChainFromTheChangedFile() throws {
        let result = selected(["Packages/Core/Sources/Core/Core.swift"])
        let appTests = try #require(result.selected.first { $0.target == Self.appTests })
        #expect(appTests.reason.hasPrefix("Core changed (Packages/Core/Sources/Core/Core.swift) → "))
        #expect(appTests.reason.hasSuffix("→ App → AppTests"))
    }
}
