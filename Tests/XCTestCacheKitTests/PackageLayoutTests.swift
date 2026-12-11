import Foundation
import Testing
@testable import XCTestCacheKit

/// Layouts found in a large real app that the sample app doesn't cover.
@Suite struct PackageLayoutTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func target(_ name: String, type: String) -> PackageManifest.Target {
        PackageManifest.Target(name: name, type: type, path: nil, dependencies: [])
    }

    /// Xcode doesn't say which local package a product comes from, so with two packages vending
    /// `Utilities`, a target using it depends on both: a change in either reruns it.
    @Test func aProductTwoPackagesVendBringsInBoth() throws {
        let root = try tempDir()
        func package(_ name: String) -> LoadedPackage {
            LoadedPackage(
                directory: root.appendingPathComponent("Packages/\(name)"),
                manifest: PackageManifest(
                    name: name, dependencies: [], targets: [target("\(name)Utilities", type: "regular")],
                    products: [PackageManifest.Product(name: "Utilities", targets: ["\(name)Utilities"])]
                )
            )
        }
        let packages = PackageTargets(packages: [package("A"), package("B")], paths: RepoPaths(root: root))
        #expect(Set(packages.targets(forProduct: "Utilities")) == [
            TargetID(container: "Packages/A", name: "AUtilities"), TargetID(container: "Packages/B", name: "BUtilities"),
        ])
        #expect(packages.targets(forProduct: "Utilities", packageDirectory: root.appendingPathComponent("Packages/B"))
            == [TargetID(container: "Packages/B", name: "BUtilities")])
        #expect(packages.targets(forProduct: "Missing").isEmpty)
    }

    /// A build-tool plugin generates code into the targets that use it, so editing a local plugin,
    /// or bumping a remote one, has to change their hashes.
    @Test func aTargetDependsOnThePluginsItUses() throws {
        let json = #"""
        {"name": "Core", "dependencies": [
           {"sourceControl": [{"identity": "swiftgen-plugin", "location": {"remote": [{"urlString": "https://github.com/x/swiftgen-plugin"}]}}]}],
         "products": [],
         "targets": [
           {"name": "Core", "type": "regular", "dependencies": [],
            "pluginUsages": [{"plugin": ["GenPlugin", null]}, {"plugin": ["RemoteGen", "swiftgen-plugin"]}]},
           {"name": "CoreTests", "type": "test", "dependencies": [{"byName": ["Core", null]}],
            "pluginUsages": [{"plugin": ["GenPlugin", null]}]},
           {"name": "GenPlugin", "type": "plugin", "dependencies": [], "pluginUsages": null}]}
        """#
        let manifest = try PackageManifest.parse(Data(json.utf8))
        #expect(manifest.targets[0].dependencies == [.byName("GenPlugin"), .product(name: "RemoteGen", package: "swiftgen-plugin")])

        let root = try tempDir()
        let packages = PackageTargets(
            packages: [LoadedPackage(directory: root.appendingPathComponent("Core"), manifest: manifest)],
            paths: RepoPaths(root: root)
        )
        let core = try #require(packages.targets.first { $0.id.name == "Core" })
        #expect(core.dependencies == [TargetID(container: "Core", name: "GenPlugin")])
        #expect(core.external == [ExternalDependency(package: "swiftgen-plugin", product: "RemoteGen")])
        let tests = try #require(packages.targets.first { $0.id.name == "CoreTests" })
        #expect(tests.dependencies.contains(TargetID(container: "Core", name: "GenPlugin")))
    }

    @Test func soleTargetCanKeepItsSourcesDirectlyInSources() throws {
        let pkg = try tempDir()
        try write("", to: pkg.appendingPathComponent("Sources/Components/Button.swift"))
        let dir = PackageTargets.targetDirectory(target("UI", type: "regular"), in: pkg, soleOfKind: true)
        #expect(dir.lastPathComponent == "Sources")
    }

    @Test func soleTestTargetCanKeepItsSourcesDirectlyInTests() throws {
        let pkg = try tempDir()
        try write("", to: pkg.appendingPathComponent("Tests/FlagTests.swift"))
        let dir = PackageTargets.targetDirectory(target("FlagsTests", type: "test"), in: pkg, soleOfKind: true)
        #expect(dir.lastPathComponent == "Tests")
    }

    @Test func namedFolderWinsOverTheSoleTargetFallback() throws {
        let pkg = try tempDir()
        try write("", to: pkg.appendingPathComponent("Sources/UI/Button.swift"))
        let dir = PackageTargets.targetDirectory(target("UI", type: "regular"), in: pkg, soleOfKind: true)
        #expect(dir.lastPathComponent == "UI")
    }

    @Test func oneOfSeveralTargetsDoesNotClaimTheWholeSourcesFolder() throws {
        let pkg = try tempDir()
        try write("", to: pkg.appendingPathComponent("Sources/Other/A.swift"))
        let dir = PackageTargets.targetDirectory(target("UI", type: "regular"), in: pkg, soleOfKind: false)
        #expect(dir.path.hasSuffix("Sources/UI"))
    }

    @Test func findsPackagesInASynchronizedFolderWithoutDescendingIntoThem() throws {
        let root = try tempDir()
        try write("", to: root.appendingPathComponent("A/Package.swift"))
        try write("", to: root.appendingPathComponent("A/Nested/Package.swift"))
        try write("", to: root.appendingPathComponent("Group/B/Package.swift"))
        try write("", to: root.appendingPathComponent("Group/B/.build/checkouts/X/Package.swift"))
        try write("", to: root.appendingPathComponent(".hidden/C/Package.swift"))
        try write("", to: root.appendingPathComponent("App.xcodeproj/D/Package.swift"))
        let base = root.resolvingSymlinksInPath().path + "/"
        let found = XcodeProjectLoader.packages(under: root).map {
            $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "")
        }
        #expect(Set(found) == ["A", "Group/B"])
    }

    @Test func dependencyPathWithNoPackageIsSkipped() throws {
        let root = try tempDir()
        try write("""
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(name: "Core", targets: [.target(name: "Core")])
        """, to: root.appendingPathComponent("Core/Package.swift"))
        try write("", to: root.appendingPathComponent("Core/Sources/Core/Core.swift"))
        try write("""
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(
            name: "Feature",
            dependencies: [.package(path: "../Core"), .package(name: "Typo", path: "../Missing/Core")],
            targets: [.target(name: "Feature", dependencies: ["Core"])]
        )
        """, to: root.appendingPathComponent("Feature/Package.swift"))
        try write("", to: root.appendingPathComponent("Feature/Sources/Feature/Feature.swift"))

        let packages = try SwiftPackageLoader.load(roots: [root.appendingPathComponent("Feature")])
        #expect(Set(packages.map(\.directory.lastPathComponent)) == ["Core", "Feature"])
    }

    @Test func parsesExcludeTargets() throws {
        let config = try Config.parse("excludeTargets: [Tools/Lint:*, LegacyTests]")
        #expect(config.excludeTargets == ["Tools/Lint:*", "LegacyTests"])
    }

    @Test func excludeMatchesByNameOrByContainerAndName() {
        let lint = Target(id: TargetID(container: "Tools/Lint", name: "LintTests"), kind: .packageTests,
                          buildable: Buildable(blueprintID: "LintTests", buildableName: "LintTests", containerName: "Lint"))
        let core = Target(id: TargetID(container: "Packages/Core", name: "CoreTests"), kind: .packageTests,
                          buildable: Buildable(blueprintID: "CoreTests", buildableName: "CoreTests", containerName: "Core"))
        let byContainer = [Glob("Tools/Lint:*")]
        #expect(RunPlanner.isExcluded(lint, by: byContainer))
        #expect(!RunPlanner.isExcluded(core, by: byContainer))
        #expect(RunPlanner.isExcluded(core, by: [Glob("CoreTests")]))
    }
}
