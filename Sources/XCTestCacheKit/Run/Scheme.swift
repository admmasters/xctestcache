import Foundation

/// The workspace xctestcache builds and tests in.
///
/// `xcodebuild` only sees test targets of packages a project references
/// directly, so a package reached only through other packages can't be tested
/// from the user's own project. This workspace references every project and
/// every local package in the graph, so all their test targets are visible in
/// one build. It lives outside the repo, at a stable path per repo so Xcode's
/// DerivedData stays warm between runs, and holds a per-user scheme listing
/// exactly the selected test targets.
public struct GeneratedWorkspace {
    public static let schemeName = "xctestcache"

    public let repoRoot: URL
    public let url: URL

    /// - Parameter baseDirectory: defaults to `~/Library/Caches/xctestcache`, or `$XCTESTCACHE_DIR`.
    public init(repoRoot: URL, baseDirectory: URL = CachePaths.base) {
        self.repoRoot = repoRoot.standardizedFileURL
        let id = String(TargetHasher.sha(self.repoRoot.path).prefix(16))
        url = baseDirectory
            .appendingPathComponent("workspaces/\(repoRoot.lastPathComponent)-\(id)/xctestcache.xcworkspace")
    }

    public var schemeFile: URL {
        url.appendingPathComponent("xcuserdata/\(NSUserName()).xcuserdatad/xcschemes/\(Self.schemeName).xcscheme")
    }

    public var resolvedFile: URL {
        url.appendingPathComponent("xcshareddata/swiftpm/Package.resolved")
    }

    /// Containers (projects and package directories) that hold the graph's targets.
    public static func containers(of graph: TargetGraph) -> [String] {
        Set(graph.targets.keys.map(\.container)).sorted()
    }

    public func contents(containers: [String]) -> String {
        let refs = containers.map { container in
            let path = repoRoot.appendingPathComponent(container).path
            return "   <FileRef location = \"absolute:\(Self.escape(path))\"></FileRef>\n"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <Workspace version = "1.0">
        \(refs)</Workspace>

        """
    }

    /// Digest of the `Package.resolved` last copied in from the project, so a change to it is seen.
    var seedDigestFile: URL {
        url.deletingLastPathComponent().appendingPathComponent("resolved-seed.sha256")
    }

    /// Writes the workspace, and seeds its `Package.resolved` from `seedResolved` so remote
    /// packages resolve to the versions the project uses. It seeds again whenever the project's
    /// file changes (a version bump, say); otherwise it keeps the workspace's own file, which
    /// resolution may have added pins to.
    ///
    /// - Returns: whether it (re)seeded, so the pins need resolving again.
    @discardableResult
    public func write(containers: [String], seedResolved: URL?) throws -> Bool {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let data = url.appendingPathComponent("contents.xcworkspacedata")
        let text = contents(containers: containers)
        if (try? String(contentsOf: data, encoding: .utf8)) != text {
            try text.write(to: data, atomically: true, encoding: .utf8)
        }
        guard let seed = seedResolved, let seedData = try? Data(contentsOf: seed) else { return false }
        let digest = TargetHasher.sha(seedData)
        if FileManager.default.fileExists(atPath: resolvedFile.path),
           (try? String(contentsOf: seedDigestFile, encoding: .utf8)) == digest {
            return false
        }
        try FileManager.default.createDirectory(at: resolvedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try seedData.write(to: resolvedFile, options: .atomic)
        try digest.write(to: seedDigestFile, atomically: true, encoding: .utf8)
        return true
    }

    public func schemeXML(for targets: [Target], parallelizable: (Target) -> Bool) -> String {
        let base = url.deletingLastPathComponent()
        var testables = ""
        for target in targets {
            guard let b = target.buildable else { continue }
            let container = Self.relativePath(from: base, to: repoRoot.appendingPathComponent(target.id.container))
            testables += """
                     <TestableReference skipped = "NO" parallelizable = "\(parallelizable(target) ? "YES" : "NO")">
                        <BuildableReference
                           BuildableIdentifier = "primary"
                           BlueprintIdentifier = "\(Self.escape(b.blueprintID))"
                           BuildableName = "\(Self.escape(b.buildableName))"
                           BlueprintName = "\(Self.escape(target.id.name))"
                           ReferencedContainer = "container:\(Self.escape(container))">
                        </BuildableReference>
                     </TestableReference>

            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <Scheme LastUpgradeVersion = "2700" version = "1.7">
           <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
           </BuildAction>
           <TestAction
              buildConfiguration = "Debug"
              selectedDebuggerIdentifier = ""
              selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
              shouldUseLaunchSchemeArgsEnv = "YES">
              <Testables>
        \(testables)      </Testables>
           </TestAction>
        </Scheme>

        """
    }

    public func writeScheme(_ targets: [Target], parallelizable: (Target) -> Bool) throws {
        try FileManager.default.createDirectory(at: schemeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try schemeXML(for: targets, parallelizable: parallelizable).write(to: schemeFile, atomically: true, encoding: .utf8)
    }

    /// `container:` references are relative to the workspace's directory.
    static func relativePath(from base: URL, to target: URL) -> String {
        let from = base.standardizedFileURL.pathComponents
        let to = target.standardizedFileURL.pathComponents
        var common = 0
        while common < min(from.count, to.count), from[common] == to[common] { common += 1 }
        let ups = Array(repeating: "..", count: from.count - common)
        return (ups + to[common...]).joined(separator: "/")
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

public enum Batches {
    /// Splits targets so no batch has two with the same name. Same-named test
    /// modules can't be built in one `xcodebuild` run: their outputs collide.
    public static func split(_ targets: [Target]) -> [[Target]] {
        var batches: [[Target]] = []
        for target in targets.sorted(by: { $0.id < $1.id }) {
            if let i = batches.firstIndex(where: { !$0.contains { $0.id.name == target.id.name } }) {
                batches[i].append(target)
            } else {
                batches.append([target])
            }
        }
        return batches
    }
}
