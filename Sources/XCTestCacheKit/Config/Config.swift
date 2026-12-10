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
/// destination: platform=iOS Simulator,name=iPhone 17e,OS=latest
/// testIterations: 2                  # 1 + retries for a failing test
/// parallelTesting: false             # run tests on simulator clones (off, as in Xcode's default)
/// serialTargets: [Packages/UI:UITests] # keep these serial when parallelTesting is on
/// parallelWorkers: 4                 # simulator clones to use (default: Xcode decides)
/// excludeTargets: [Tools/Lint:LintTests] # never run these, e.g. macOS-only tool packages
/// xcodebuildArguments: [-skipMacroValidation]
/// hash:                              # extra inputs for every test target's cache key
///   files: [.env.test]
///   env: [API_STAGE]
/// uiTestGroups:                      # cache a big test target in parts, one per test plan
///   - target: AppUITests
///     plans: ["Packages/**/*UITests.xctestplan"]
/// ```
public struct Config: Sendable, Equatable {
    /// Splits one test target into groups, one per test plan that selects some of its tests,
    /// plus one for the tests no plan selects. Each group is cached on its own.
    public struct TestGroupSplit: Sendable, Equatable, Decodable {
        /// Test target name, or `container:name`, as in `serialTargets`.
        public var target: String
        /// Globs for `.xctestplan` files. Plans that don't use `selectedTests` for the target are skipped.
        public var plans: [String]

        public init(target: String, plans: [String]) {
            self.target = target
            self.plans = plans
        }
    }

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

    public struct HashInputs: Sendable, Equatable, Decodable {
        public var files: [String]
        public var env: [String]

        public init(files: [String] = [], env: [String] = []) {
            self.files = files
            self.env = env
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
            env = try c.decodeIfPresent([String].self, forKey: .env) ?? []
        }

        enum CodingKeys: String, CodingKey { case files, env }
    }

    public var workspace: String?
    public var project: String?
    public var package: String?
    public var prepare: Prepare
    public var ignore: [String]
    public var destination: String?
    public var testIterations: Int
    public var parallelTesting: Bool
    public var serialTargets: [String]
    public var parallelWorkers: Int?
    public var excludeTargets: [String]
    public var xcodebuildArguments: [String]
    public var hash: HashInputs
    public var uiTestGroups: [TestGroupSplit]

    public static let fileName = ".xctestcache.yml"

    public init(
        workspace: String? = nil,
        project: String? = nil,
        package: String? = nil,
        prepare: Prepare = Prepare(),
        ignore: [String] = [],
        destination: String? = nil,
        testIterations: Int = 2,
        parallelTesting: Bool = false,
        serialTargets: [String] = [],
        parallelWorkers: Int? = nil,
        excludeTargets: [String] = [],
        xcodebuildArguments: [String] = [],
        hash: HashInputs = HashInputs(),
        uiTestGroups: [TestGroupSplit] = []
    ) {
        self.workspace = workspace
        self.project = project
        self.package = package
        self.prepare = prepare
        self.ignore = ignore
        self.destination = destination
        self.testIterations = testIterations
        self.parallelTesting = parallelTesting
        self.serialTargets = serialTargets
        self.parallelWorkers = parallelWorkers
        self.excludeTargets = excludeTargets
        self.xcodebuildArguments = xcodebuildArguments
        self.hash = hash
        self.uiTestGroups = uiTestGroups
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
            var destination: String?
            var testIterations: Int?
            var parallelTesting: Bool?
            var serialTargets: [String]?
            var parallelWorkers: Int?
            var excludeTargets: [String]?
            var xcodebuildArguments: [String]?
            var hash: HashInputs?
            var uiTestGroups: [TestGroupSplit]?
        }
        guard !yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Config() }
        let raw = try YAMLDecoder().decode(Raw.self, from: yaml)
        return Config(
            workspace: raw.workspace,
            project: raw.project,
            package: raw.package,
            prepare: raw.prepare ?? Prepare(),
            ignore: raw.ignore ?? [],
            destination: raw.destination,
            testIterations: raw.testIterations ?? 2,
            parallelTesting: raw.parallelTesting ?? false,
            serialTargets: raw.serialTargets ?? [],
            parallelWorkers: raw.parallelWorkers,
            excludeTargets: raw.excludeTargets ?? [],
            xcodebuildArguments: raw.xcodebuildArguments ?? [],
            hash: raw.hash ?? HashInputs(),
            uiTestGroups: raw.uiTestGroups ?? []
        )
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
