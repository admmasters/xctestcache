import Foundation
import Testing
@testable import XCTestCacheKit

@Suite struct DerivedDataTests {
    let workspace = URL(fileURLWithPath: "/cache/workspaces/App-1234/xctestcache.xcworkspace")
    let repoRoot = URL(fileURLWithPath: "/repo")

    func root(with folders: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-dd-\(UUID().uuidString)")
        for (name, workspacePath) in folders {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let plist = try PropertyListSerialization.data(
                fromPropertyList: ["WorkspacePath": workspacePath], format: .xml, options: 0
            )
            try plist.write(to: folder.appendingPathComponent("info.plist"))
        }
        return root
    }

    @Test func findsTheFolderWhoseInfoPlistNamesTheWorkspace() throws {
        let root = try root(with: [
            "xctestcache-aaaa": "/cache/workspaces/Other-9999/xctestcache.xcworkspace",
            "xctestcache-bbbb": workspace.path,
        ])
        let found = DerivedData.locate(workspace: workspace, xcodebuildArguments: [], repoRoot: repoRoot, root: root)
        #expect(found?.lastPathComponent == "xctestcache-bbbb")
    }

    @Test func nothingBeforeTheFirstBuild() throws {
        let root = try root(with: ["xctestcache-aaaa": "/cache/workspaces/Other-9999/xctestcache.xcworkspace"])
        #expect(DerivedData.locate(workspace: workspace, xcodebuildArguments: [], repoRoot: repoRoot, root: root) == nil)
    }

    @Test func derivedDataPathArgumentWins() throws {
        let root = try root(with: ["xctestcache-bbbb": workspace.path])
        let absolute = DerivedData.locate(
            workspace: workspace, xcodebuildArguments: ["-derivedDataPath", "/tmp/dd"], repoRoot: repoRoot, root: root
        )
        let relative = DerivedData.locate(
            workspace: workspace, xcodebuildArguments: ["-derivedDataPath", "build/dd"], repoRoot: repoRoot, root: root
        )
        #expect(absolute?.path == "/tmp/dd")
        #expect(relative?.path == "/repo/build/dd")
    }
}

/// The layout mirrors a real `Build/Products` folder from the SampleApp fixture: Core's resource
/// bundle is copied into each test bundle, into the app, and into the app-hosted AppTests.
@Suite struct StaleResourcesTests {
    let derivedData: URL

    init() throws {
        derivedData = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-stale-\(UUID().uuidString)")
        let config = "Build/Products/Debug-iphonesimulator"
        for path in [
            "Core_Core.bundle",
            "CoreTests.xctest/Core_Core.bundle",
            "FeatureTests.xctest/Core_Core.bundle",
            "FeatureTests.xctest/Feature_Feature.bundle",
            "App.app/Core_Core.bundle",
            "App.app/PlugIns/AppTests.xctest/Core_Core.bundle",
        ] {
            try FileManager.default.createDirectory(
                at: derivedData.appendingPathComponent("\(config)/\(path)"), withIntermediateDirectories: true
            )
        }
    }

    func bundles(_ names: [String]) -> [String] {
        // Resolved on both sides: directory listings give /private/var for the /var temp folder.
        let prefix = derivedData.appendingPathComponent("Build/Products/Debug-iphonesimulator").resolvingSymlinksInPath().path + "/"
        return StaleResources.bundles(for: names, derivedData: derivedData).map {
            $0.resolvingSymlinksInPath().path.replacingOccurrences(of: prefix, with: "")
        }
    }

    @Test func removesTheCopiesInsideTheTestBundle() {
        #expect(bundles(["FeatureTests"]) == ["FeatureTests.xctest/Core_Core.bundle", "FeatureTests.xctest/Feature_Feature.bundle"])
    }

    @Test func neverRemovesTheBundleXcodeCopiesFrom() {
        #expect(!bundles(["CoreTests", "FeatureTests", "AppTests"]).contains("Core_Core.bundle"))
    }

    @Test func leavesOtherTargetsAlone() {
        #expect(bundles(["CoreTests"]) == ["CoreTests.xctest/Core_Core.bundle"])
    }

    /// App-hosted tests run inside the app, where package code finds its resources in the
    /// app's own copy, so that copy is refreshed too.
    @Test func appHostedTestsAlsoRefreshTheHostApp() {
        #expect(bundles(["AppTests"]) == ["App.app/Core_Core.bundle", "App.app/PlugIns/AppTests.xctest/Core_Core.bundle"])
    }

    @Test func nothingForATargetThatWasNeverBuilt() {
        #expect(bundles(["NewTests"]).isEmpty)
    }
}
