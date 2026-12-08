import ArgumentParser
import Foundation
import XCTestCacheKit

@main
struct XCTestCacheCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "xctestcache",
        abstract: "Run only the Xcode test targets affected by a change.",
        subcommands: [Explain.self, Graph.self]
    )
}

struct CommonOptions: ParsableArguments {
    @Option(help: "Repository root (default: the git root of the current directory).")
    var root: String?

    @Flag(help: "Skip the configured prepare command (e.g. xcodegen generate).")
    var noPrepare = false

    func load() throws -> (root: URL, config: Config, graph: TargetGraph) {
        let start = URL(fileURLWithPath: root ?? FileManager.default.currentDirectoryPath)
        let repoRoot = try ChangeSet.repoRoot(from: start)
        let config = try Config.load(repoRoot: repoRoot)
        if !noPrepare, let command = config.prepare.command {
            try Shell.runLine(command, in: repoRoot)
        }
        let entry = try Entry.resolve(config: config, repoRoot: repoRoot)
        let paths = RepoPaths(root: repoRoot)
        let graph = try GraphBuilder(paths: paths, projectInputs: config.prepare.inputs).build(entry)
        return (repoRoot, config, graph)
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
