import Foundation
import Yams

/// `.xctestcache.yml` at the repo root. Every field is optional.
///
/// ```yaml
/// project: Pawsitive.xcodeproj      # or `workspace:`, or `package: .`
/// prepare:
///   command: xcodegen generate
///   inputs: [project.yml]            # files that define the project
/// ignore:
///   - docs/**
///   - "*.md"
/// ```
public struct Config: Sendable, Equatable {
    public struct Prepare: Sendable, Equatable, Decodable {
        public var command: String?
        public var inputs: [String]

        public init(command: String? = nil, inputs: [String] = []) {
            self.command = command
            self.inputs = inputs
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            command = try c.decodeIfPresent(String.self, forKey: .command)
            inputs = try c.decodeIfPresent([String].self, forKey: .inputs) ?? []
        }

        enum CodingKeys: String, CodingKey { case command, inputs }
    }

    public var workspace: String?
    public var project: String?
    public var package: String?
    public var prepare: Prepare
    public var ignore: [String]

    public static let fileName = ".xctestcache.yml"

    public init(workspace: String? = nil, project: String? = nil, package: String? = nil, prepare: Prepare = Prepare(), ignore: [String] = []) {
        self.workspace = workspace
        self.project = project
        self.package = package
        self.prepare = prepare
        self.ignore = ignore
    }

    public static func load(repoRoot: URL) throws -> Config {
        let url = repoRoot.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return Config() }
        return try parse(try String(contentsOf: url, encoding: .utf8))
    }

    public static func parse(_ yaml: String) throws -> Config {
        struct Raw: Decodable {
            var workspace: String?
            var project: String?
            var package: String?
            var prepare: Prepare?
            var ignore: [String]?
        }
        guard !yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Config() }
        let raw = try YAMLDecoder().decode(Raw.self, from: yaml)
        return Config(workspace: raw.workspace, project: raw.project, package: raw.package, prepare: raw.prepare ?? Prepare(), ignore: raw.ignore ?? [])
    }
}

/// What the tool reads the target graph from.
public enum Entry: Equatable, Sendable {
    case workspace(URL)
    case project(URL)
    case package(URL)

    /// Uses the config if it names an entry; otherwise looks at the repo root for a
    /// single workspace, then a single project, then a `Package.swift`.
    public static func resolve(config: Config, repoRoot: URL) throws -> Entry {
        if let w = config.workspace { return .workspace(repoRoot.appendingPathComponent(w)) }
        if let p = config.project { return .project(repoRoot.appendingPathComponent(p)) }
        if let p = config.package { return .package(repoRoot.appendingPathComponent(p)) }

        let names = (try? FileManager.default.contentsOfDirectory(atPath: repoRoot.path)) ?? []
        let workspaces = names.filter { $0.hasSuffix(".xcworkspace") }
        let projects = names.filter { $0.hasSuffix(".xcodeproj") }
        if workspaces.count == 1 { return .workspace(repoRoot.appendingPathComponent(workspaces[0])) }
        if workspaces.isEmpty, projects.count == 1 { return .project(repoRoot.appendingPathComponent(projects[0])) }
        if workspaces.isEmpty, projects.isEmpty, names.contains("Package.swift") { return .package(repoRoot) }
        throw EntryError(found: workspaces + projects)
    }

    public struct EntryError: Error, CustomStringConvertible {
        let found: [String]
        public var description: String {
            found.isEmpty
                ? "No .xcworkspace, .xcodeproj or Package.swift at the repo root. Set `workspace`, `project` or `package` in \(Config.fileName)."
                : "Found several candidates (\(found.joined(separator: ", "))). Set `workspace` or `project` in \(Config.fileName)."
        }
    }
}
