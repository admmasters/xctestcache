import Foundation
import Testing
@testable import XCTestCacheKit

@Suite struct GlobTests {
    @Test(arguments: [
        ("docs/**", "docs/a/b.md", true),
        ("docs/**", "docs", false),
        ("docs/**", "src/docs/a.md", false),
        ("*.md", "README.md", true),
        ("*.md", "a/b/CLAUDE.md", true),
        ("*.md", "a/b.swift", false),
        ("Packages/*/README.md", "Packages/Core/README.md", true),
        ("Packages/*/README.md", "Packages/Core/x/README.md", false),
        ("**/__Snapshots__/**", "P/Tests/__Snapshots__/x.png", true),
        ("Makefile", "Makefile", true),
        ("Makefile", "sub/Makefile", true),
        ("file?.txt", "file1.txt", true),
    ])
    func matches(pattern: String, path: String, expected: Bool) {
        #expect(Glob(pattern).matches(path) == expected)
    }
}

@Suite struct ManifestParsingTests {
    @Test func parsesDependenciesTargetsAndProducts() throws {
        let json = #"""
        {
          "name": "Feature",
          "dependencies": [
            {"fileSystem": [{"identity": "core", "nameForTargetDependencyResolutionOnly": "Core", "path": "/x/Core"}]},
            {"sourceControl": [{"identity": "swift-snapshot-testing", "location": {"remote": [{"urlString": "https://github.com/pointfreeco/swift-snapshot-testing"}]}}]}
          ],
          "targets": [
            {"name": "Feature", "type": "regular", "dependencies": [{"byName": ["Core", null]}]},
            {"name": "FeatureTests", "type": "test", "path": "Tests/Custom",
             "dependencies": [{"target": ["Feature", null]}, {"product": ["SnapshotTesting", "swift-snapshot-testing", null, null]}]}
          ],
          "products": [{"name": "Feature", "targets": ["Feature"], "type": {"library": ["automatic"]}}]
        }
        """#
        let m = try PackageManifest.parse(Data(json.utf8))
        #expect(m.name == "Feature")
        #expect(m.targets.map(\.name) == ["Feature", "FeatureTests"])
        #expect(m.targets[0].dependencies == [.byName("Core")])
        #expect(m.targets[1].path == "Tests/Custom")
        #expect(m.targets[1].dependencies == [.target("Feature"), .product(name: "SnapshotTesting", package: "swift-snapshot-testing")])
        #expect(m.products.map(\.targets) == [["Feature"]])
        guard case .remote("swift-snapshot-testing", _) = m.dependencies[1] else {
            Issue.record("expected a remote dependency")
            return
        }
    }
}

@Suite struct ConfigTests {
    @Test func parsesFullConfig() throws {
        let config = try Config.parse("""
        project: App.xcodeproj
        prepare:
          command: xcodegen generate
          inputs: [project.yml]
        ignore:
          - docs/**
        """)
        #expect(config == Config(project: "App.xcodeproj", prepare: .init(command: "xcodegen generate", inputs: ["project.yml"]), ignore: ["docs/**"]))
    }

    @Test func emptyConfigIsDefault() throws {
        #expect(try Config.parse("") == Config())
    }
}

@Suite struct ChangeSetTests {
    @Test func reportsRenamesAsBothPathsAndIncludesUntrackedFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func git(_ args: String...) throws { try Shell.run(["git"] + args, in: dir) }
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "test@example.com")
        try git("config", "user.name", "Test")
        try "a".write(to: dir.appendingPathComponent("old.swift"), atomically: true, encoding: .utf8)
        try git("add", ".")
        try git("commit", "-q", "-m", "one")
        try git("mv", "old.swift", "new.swift")
        try git("commit", "-q", "-m", "two")
        try "u".write(to: dir.appendingPathComponent("untracked.swift"), atomically: true, encoding: .utf8)

        let committed = try ChangeSet.fromGit(repoRoot: dir, base: "HEAD~1", head: "HEAD")
        #expect(committed.files == ["new.swift", "old.swift"])

        let working = try ChangeSet.fromGit(repoRoot: dir, base: "HEAD~1", head: nil)
        #expect(working.files == ["new.swift", "old.swift", "untracked.swift"])
    }

    /// git quotes these paths by default (`"D\303\251faut.json"`), and then they match no file.
    @Test func pathsWithNonASCIIOrSpacesComeBackAsTheyAreOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func git(_ args: String...) throws { try Shell.run(["git"] + args, in: dir) }
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "test@example.com")
        try git("config", "user.name", "Test")
        try "a".write(to: dir.appendingPathComponent("Défaut.json"), atomically: true, encoding: .utf8)
        try git("add", ".")
        try git("commit", "-q", "-m", "one")
        try "b".write(to: dir.appendingPathComponent("Défaut.json"), atomically: true, encoding: .utf8)
        try "c".write(to: dir.appendingPathComponent(" spaced .swift"), atomically: true, encoding: .utf8)

        let working = try ChangeSet.fromGit(repoRoot: dir, base: "HEAD", head: nil)
        #expect(working.files == [" spaced .swift", "Défaut.json"])
        let listed = try ChangeSet.paths(["ls-files", "-co", "--exclude-standard"], in: dir)
        #expect(Set(listed) == [" spaced .swift", "Défaut.json"])
        #expect(listed.allSatisfy { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) })
    }
}
