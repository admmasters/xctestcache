import Foundation

/// Identifies a target by the container that defines it and its name.
///
/// Names alone are not unique: a package test target can share a name with an
/// Xcode test bundle (Pawsitive has two `PawsitiveUITests`).
public struct TargetID: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    /// Repo-relative path of the `.xcodeproj` or package directory.
    public let container: String
    public let name: String

    public init(container: String, name: String) {
        self.container = container
        self.name = name
    }

    public var description: String { "\(container):\(name)" }

    public static func < (lhs: TargetID, rhs: TargetID) -> Bool {
        (lhs.container, lhs.name) < (rhs.container, rhs.name)
    }
}

public enum TargetKind: String, Sendable, Codable {
    case application
    case appExtension
    case framework
    case library
    case unitTests
    case uiTests
    case packageTests
    case other

    public var isTest: Bool {
        switch self {
        case .unitTests, .uiTests, .packageTests: true
        default: false
        }
    }
}

/// A path a target owns. Paths are repo-relative and normalised (no `./`, no trailing `/`).
public enum OwnedPath: Hashable, Sendable, Codable {
    /// Exactly this file.
    case file(String)
    /// This directory and everything under it.
    case directory(String)

    public func matches(_ path: String) -> Bool {
        switch self {
        case let .file(file):
            return path == file
        case let .directory(dir):
            return dir.isEmpty || path == dir || path.hasPrefix(dir + "/")
        }
    }
}

/// A dependency on something outside the repo, e.g. a remote Swift package product.
public struct ExternalDependency: Hashable, Sendable, Codable {
    public let package: String
    public let product: String

    public init(package: String, product: String) {
        self.package = package
        self.product = product
    }
}

/// What a generated scheme needs to reference a target, and what `.xcresult`
/// calls its container (`test://com.apple.xcode/<containerName>/<bundle>`).
public struct Buildable: Hashable, Sendable, Codable {
    /// Xcode object ID for project targets; the target name for package targets.
    public let blueprintID: String
    /// `Foo.xctest` for project targets; the target name for package targets.
    public let buildableName: String
    /// Project name (without `.xcodeproj`) or package name.
    public let containerName: String

    public init(blueprintID: String, buildableName: String, containerName: String) {
        self.blueprintID = blueprintID
        self.buildableName = buildableName
        self.containerName = containerName
    }
}

public struct Target: Sendable, Codable {
    public let id: TargetID
    public let kind: TargetKind
    public var buildable: Buildable?
    public var owned: Set<OwnedPath>
    public var dependencies: Set<TargetID>
    public var external: Set<ExternalDependency>
    /// Directories that hold this target's files. A deleted file found in one of
    /// these is attributed to the target, since it no longer appears in the project.
    public var sourceDirectories: Set<String>

    public init(
        id: TargetID,
        kind: TargetKind,
        owned: Set<OwnedPath> = [],
        dependencies: Set<TargetID> = [],
        external: Set<ExternalDependency> = [],
        sourceDirectories: Set<String> = [],
        buildable: Buildable? = nil
    ) {
        self.id = id
        self.kind = kind
        self.buildable = buildable
        self.owned = owned
        self.dependencies = dependencies
        self.external = external
        self.sourceDirectories = sourceDirectories
    }
}

public struct TargetGraph: Sendable {
    public private(set) var targets: [TargetID: Target]

    public init(targets: [Target] = []) {
        self.targets = [:]
        for target in targets { insert(target) }
    }

    public mutating func insert(_ target: Target) {
        if var existing = targets[target.id] {
            existing.owned.formUnion(target.owned)
            existing.dependencies.formUnion(target.dependencies)
            existing.external.formUnion(target.external)
            existing.sourceDirectories.formUnion(target.sourceDirectories)
            existing.buildable = existing.buildable ?? target.buildable
            targets[target.id] = existing
        } else {
            targets[target.id] = target
        }
    }

    public var testTargets: [Target] {
        targets.values.filter { $0.kind.isTest }.sorted { $0.id < $1.id }
    }

    /// Targets that directly depend on each target.
    public func dependents() -> [TargetID: Set<TargetID>] {
        var result: [TargetID: Set<TargetID>] = [:]
        for target in targets.values {
            for dep in target.dependencies {
                result[dep, default: []].insert(target.id)
            }
        }
        return result
    }

    /// Every target owning `path`, either through an owned path or, for files
    /// missing on disk, through a source directory.
    public func owners(of path: String, existsOnDisk: Bool) -> Set<TargetID> {
        var result = Set(targets.values.filter { $0.owned.contains { $0.matches(path) } }.map(\.id))
        if result.isEmpty, !existsOnDisk {
            let dir = (path as NSString).deletingLastPathComponent
            result = Set(targets.values.filter { $0.sourceDirectories.contains(dir) }.map(\.id))
        }
        return result
    }
}
