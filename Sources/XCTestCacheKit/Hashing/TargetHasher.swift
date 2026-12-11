import CryptoKit
import Foundation

public enum XCTestCacheVersion {
    /// Part of every cache key. Bump when hashing or result semantics change.
    public static let current = "0.1.2"
}

/// Content hashes for targets.
///
/// A target's hash covers the files it owns, the hashes of everything it depends
/// on (recursively), and the resolved versions of its remote dependencies. A test
/// target's cache key adds the run context (toolchain, simulator, config).
public final class TargetHasher {
    public let graph: TargetGraph
    public let paths: RepoPaths
    /// Remote package identity → resolved revision/version.
    public let pins: [String: String]

    private var fileDigests: [String: String] = [:]
    private var targetHashes: [TargetID: String] = [:]
    private var inProgress: Set<TargetID> = []

    /// Directory entries that never affect a build.
    static let skippedNames: Set<String> = [".build", ".swiftpm", "DerivedData", "xcuserdata", ".DS_Store", ".git"]

    public init(graph: TargetGraph, paths: RepoPaths, pins: [String: String]) {
        self.graph = graph
        self.paths = paths
        self.pins = pins
    }

    public func hash(_ id: TargetID) -> String {
        if let cached = targetHashes[id] { return cached }
        let result = hash(id, excluding: [])
        targetHashes[id] = result
        return result
    }

    /// The target's hash with some of its own files left out (dependencies are hashed in full).
    public func hash(_ id: TargetID, excluding excluded: Set<String>) -> String {
        guard let target = graph.targets[id] else { return Self.sha("missing-target:\(id)") }
        guard !inProgress.contains(id) else { return Self.sha("cycle:\(id)") }
        inProgress.insert(id)
        defer { inProgress.remove(id) }

        var lines = ["target \(id)", "kind \(target.kind.rawValue)"]
        for owned in target.owned.sorted(by: Self.order) {
            switch owned {
            case let .file(path):
                if excluded.contains(path) { continue }
                lines.append("file \(path) \(digest(of: path))")
            case let .directory(path):
                lines.append("dir \(path)")
                for file in files(under: path) where !excluded.contains(file) {
                    lines.append("  \(file) \(digest(of: file))")
                }
            }
        }
        for dep in target.dependencies.sorted() {
            lines.append("dep \(dep) \(hash(dep))")
        }
        for ext in target.external.sorted(by: { ($0.package, $0.product) < ($1.package, $1.product) }) {
            // An identity with no pin (an unknown package, or one guessed from a product or
            // package name that isn't the pin's) could be any of them: key on every pin.
            let pin = pins[ext.package] ?? allPins
            lines.append("external \(ext.package):\(ext.product) \(pin)")
        }
        return Self.sha(lines.joined(separator: "\n"))
    }

    /// The cache key for a test target in a run context.
    public func key(_ id: TargetID, context: String) -> String {
        Self.sha("xctestcache \(XCTestCacheVersion.current)\n\(hash(id))\n\(context)")
    }

    /// The cache key for one group of a split test target: the target with every group's own
    /// files (`claimed`) left out, plus this group's files, its selection and its plan.
    public func key(_ id: TargetID, group: TestGroup, claimed: Set<String>, context: String) -> String {
        var lines = ["group \(group.name) remainder \(group.isRemainder)", "target \(hash(id, excluding: claimed))"]
        if let plan = group.plan { lines.append("plan \(plan) \(digest(of: plan))") }
        lines += group.selections.sorted().map { "select \($0)" }
        lines += group.files.sorted().map { "file \($0) \(digest(of: $0))" }
        return Self.sha("xctestcache \(XCTestCacheVersion.current)\n\(lines.joined(separator: "\n"))\n\(context)")
    }

    /// Repo-relative paths of the files a target owns directly.
    public func ownedFiles(_ id: TargetID) -> [String] {
        guard let target = graph.targets[id] else { return [] }
        var result = Set<String>()
        for owned in target.owned {
            switch owned {
            case let .file(path): result.insert(path)
            case let .directory(path): result.formUnion(files(under: path))
            }
        }
        return result.sorted()
    }

    /// Digest of files no target owns and no ignore pattern matches. They go into
    /// every key, so changing one reruns everything (fail safe).
    public func unownedDigest(repoFiles: [String], ignore: [Glob]) -> (digest: String, files: [String]) {
        let unowned = repoFiles.filter { file in
            !ignore.contains { $0.matches(file) } && graph.owners(of: file, existsOnDisk: true).isEmpty
        }.sorted()
        var lines: [String] = []
        for file in unowned {
            lines.append("\(file) \(digest(of: file))")
            for inner in submoduleFiles(file) {
                lines.append("  \(inner) \(digest(of: inner))")
            }
        }
        return (Self.sha(lines.joined(separator: "\n")), unowned)
    }

    /// git lists a submodule as one path, a directory, whose own digest says nothing of its
    /// contents. These are its files, as its own git lists them so its ignored build output stays
    /// out, or every file under it if that fails.
    func submoduleFiles(_ relativePath: String) -> [String] {
        var isDirectory: ObjCBool = false
        let url = paths.absolute(relativePath)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }
        guard let listed = try? ChangeSet.paths(["ls-files", "-co", "--exclude-standard"], in: url) else {
            return files(under: relativePath)
        }
        return listed.map { relativePath + "/" + $0 }.sorted()
    }

    public func digest(of relativePath: String) -> String {
        if let d = fileDigests[relativePath] { return d }
        let url = paths.absolute(relativePath)
        let d: String
        if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            d = Self.sha(data)
        } else if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            d = Self.sha("symlink:\(dest)")
        } else {
            d = "missing"
        }
        fileDigests[relativePath] = d
        return d
    }

    private var allPins: String {
        pins.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    /// Repo-relative paths of the files under a directory, sorted. A symlink is listed itself
    /// (its digest is its destination's contents, or the destination path) and, when it points
    /// at a directory, so is everything under it, at paths through the link: a change in a
    /// linked folder is a change to the target.
    func files(under relativeDir: String) -> [String] {
        var result: [String] = []
        var visited: Set<String> = []
        collectFiles(under: paths.absolute(relativeDir), as: relativeDir, into: &result, visited: &visited)
        return result.sorted()
    }

    private func collectFiles(under dir: URL, as relativeDir: String, into result: inout [String], visited: inout Set<String>) {
        guard let real = realpath(dir.path, nil) else { return }
        let realPath = String(cString: real)
        free(real)
        // A link back to a directory already listed (a cycle) adds nothing new.
        guard visited.insert(realPath).inserted,
              let enumerator = FileManager.default.enumerator(atPath: realPath)
        else { return }
        while let sub = enumerator.nextObject() as? String {
            let url = URL(fileURLWithPath: realPath).appendingPathComponent(sub)
            if Self.skippedNames.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            let relative = relativeDir.isEmpty ? sub : relativeDir + "/" + sub
            switch enumerator.fileAttributes?[.type] as? FileAttributeType {
            case .typeRegular?:
                result.append(relative)
            case .typeSymbolicLink?:
                result.append(relative)
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    collectFiles(under: url, as: relative, into: &result, visited: &visited)
                }
            default:
                break
            }
        }
    }

    static func order(_ a: OwnedPath, _ b: OwnedPath) -> Bool {
        func k(_ p: OwnedPath) -> String {
            switch p {
            case let .file(f): "f:" + f
            case let .directory(d): "d:" + d
            }
        }
        return k(a) < k(b)
    }

    public static func sha(_ string: String) -> String { sha(Data(string.utf8)) }

    public static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Reads resolved remote package versions.
public enum ResolvedPins {
    /// Where Xcode keeps `Package.resolved` for an entry point.
    public static func file(for entry: Entry) -> URL {
        switch entry {
        case let .workspace(url): url.appendingPathComponent("xcshareddata/swiftpm/Package.resolved")
        case let .project(url): url.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        case let .package(url): url.appendingPathComponent("Package.resolved")
        }
    }

    /// identity → "version@revision" (or branch/revision when unversioned).
    public static func parse(_ data: Data) throws -> [String: String] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        // v2/v3: {"pins": [...]}; v1: {"object": {"pins": [...]}}
        let pins = root["pins"] as? [[String: Any]]
            ?? (root["object"] as? [String: Any])?["pins"] as? [[String: Any]]
            ?? []
        var result: [String: String] = [:]
        for pin in pins {
            let identity = (pin["identity"] as? String ?? (pin["package"] as? String)?.lowercased() ?? "")
            guard !identity.isEmpty else { continue }
            let state = pin["state"] as? [String: Any] ?? [:]
            let version = state["version"] as? String ?? state["branch"] as? String ?? "-"
            let revision = state["revision"] as? String ?? "-"
            result[identity] = "\(version)@\(revision)"
        }
        return result
    }
}
