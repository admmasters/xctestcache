import ArgumentParser
import Foundation
import XCTestCacheKit

@main
struct XCTestCacheCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "xctestcache",
        abstract: "Run only the Xcode test targets affected by a change.",
        subcommands: [Run.self, Explain.self, Graph.self]
    )
}

struct CommonOptions: ParsableArguments {
    @Option(help: "Repository root (default: the git root of the current directory).")
    var root: String?

    @Flag(help: "Skip the configured prepare command (e.g. xcodegen generate).")
    var noPrepare = false

    func load() throws -> (root: URL, config: Config, graph: TargetGraph) {
        let (root, config, graph, _) = try loadWithEntry()
        return (root, config, graph)
    }

    func loadWithEntry() throws -> (root: URL, config: Config, graph: TargetGraph, entry: Entry) {
        let start = URL(fileURLWithPath: root ?? FileManager.default.currentDirectoryPath)
        let repoRoot = try ChangeSet.repoRoot(from: start)
        let config = try Config.load(repoRoot: repoRoot)
        if !noPrepare, let command = config.prepare.command {
            try Shell.runLine(command, in: repoRoot)
        }
        let entry = try Entry.resolve(config: config, repoRoot: repoRoot)
        let paths = RepoPaths(root: repoRoot)
        let graph = try GraphBuilder(paths: paths, projectInputs: config.prepare.inputs).build(entry)
        return (repoRoot, config, graph, entry)
    }
}

struct Explain: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show which test targets a change affects and why. Runs nothing."
    )

    @OptionGroup var common: CommonOptions

    @Option(help: "Git ref to compare from (default: merge-base with main).")
    var base: String?

    @Option(help: "Git ref to compare to (default: the working tree, including untracked files).")
    var head: String?

    @Flag(help: "Print JSON.")
    var json = false

    @Flag(name: .shortAndLong, help: "Show ignored files and every unowned file.")
    var verbose = false

    func run() throws {
        let (root, config, graph) = try common.load()
        let changes = try ChangeSet.fromGit(repoRoot: root, base: base, head: head)
        let paths = RepoPaths(root: root)
        let analysis = AffectedAnalysis(graph: graph, ignore: config.ignore) {
            FileManager.default.fileExists(atPath: paths.absolute($0).path)
        }
        let result = analysis.analyze(changes.files)
        print(json ? try ExplainReport.json(result, changes: changes) : ExplainReport.text(result, changes: changes, verbose: verbose))
    }
}

struct Graph: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print the target graph, for debugging.")

    @OptionGroup var common: CommonOptions

    func run() throws {
        let (_, _, graph) = try common.load()
        for target in graph.targets.values.sorted(by: { $0.id < $1.id }) {
            print("\(target.id) [\(target.kind.rawValue)]")
            for dep in target.dependencies.sorted() { print("  → \(dep)") }
            for ext in target.external.sorted(by: { ($0.package, $0.product) < ($1.package, $1.product) }) {
                print("  → external \(ext.package):\(ext.product)")
            }
        }
    }
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run test targets whose cache key has no recorded pass, and record the passes."
    )

    @OptionGroup var common: CommonOptions

    @Option(help: "xcodebuild-style destination (default: `destination` in the config).")
    var destination: String?

    @Flag(help: "Show what would run and what is cached, without running anything.")
    var dryRun = false

    @Flag(help: "Ignore cached passes and run every test target. Passes are still recorded.")
    var noCache = false

    @Flag(help: "Don't record passes.")
    var noRecord = false

    @Flag(help: "Leave out UI test bundles.")
    var skipUI = false

    @Flag(name: .shortAndLong, help: "Show full xcodebuild output and cache keys.")
    var verbose = false

    func run() throws {
        let (root, config, graph, entry) = try common.loadWithEntry()
        guard let spec = destination ?? config.destination else {
            throw ValidationError("Set `destination` in \(Config.fileName) or pass --destination, e.g. 'platform=iOS Simulator,name=iPhone 17e'.")
        }
        let resolved = try DestinationResolver.resolve(spec)
        let cache = LocalCache()
        let workspace = GeneratedWorkspace(repoRoot: root)
        let plan = try RunPlanner(graph: graph, paths: RepoPaths(root: root), entry: entry, config: config, workspace: workspace)
            .plan(destination: resolved, cache: cache, skipUI: skipUI, ignoreCache: noCache)

        print(RunReportText.plan(plan, verbose: verbose))
        if dryRun || plan.toRun.isEmpty { return }

        let runner = TestRunner(workspace: workspace, repoRoot: root, config: config, cache: cache, record: !noRecord, verbose: verbose)
        let report = try runner.run(plan) { print($0) }
        print(RunReportText.result(report))
        if !report.succeeded { throw ExitCode.failure }
    }
}
