import Foundation

/// A test target with its cache key and, if it already passed under that key, the entry.
public struct PlannedTarget: Sendable {
    public let target: Target
    public let key: String
    public let hit: CacheEntry?
}

public struct RunPlan: Sendable {
    public let targets: [PlannedTarget]
    public let destination: ResolvedDestination
    public let xcodeBuild: String
    /// Changed-or-not, these files are in every key because no target owns them.
    public let unownedFiles: [String]

    public var toRun: [PlannedTarget] { targets.filter { $0.hit == nil } }
    public var cached: [PlannedTarget] { targets.filter { $0.hit != nil } }
}

public struct RunPlanner {
    public let graph: TargetGraph
    public let paths: RepoPaths
    public let entry: Entry
    public let config: Config

    public let workspace: GeneratedWorkspace

    public init(graph: TargetGraph, paths: RepoPaths, entry: Entry, config: Config, workspace: GeneratedWorkspace) {
        self.graph = graph
        self.paths = paths
        self.entry = entry
        self.config = config
        self.workspace = workspace
    }

    public func plan(destination: ResolvedDestination, cache: ResultCache, skipUI: Bool, ignoreCache: Bool) throws -> RunPlan {
        let xcodeBuild = try Self.xcodeBuild()
        let hasher = TargetHasher(graph: graph, paths: paths, pins: try pins())

        let repoFiles = try Shell.run(["git", "ls-files", "-co", "--exclude-standard"], in: paths.root)
            .split(separator: "\n").map(String.init)
        let unowned = hasher.unownedDigest(repoFiles: repoFiles, ignore: config.ignore.map(Glob.init))

        var context = [
            "xcode \(xcodeBuild)",
            "toolchains \(ProcessInfo.processInfo.environment["TOOLCHAINS"] ?? "-")",
            "destination \(destination.hashInput)",
            "iterations \(config.testIterations)",
            // Part of the key: it changes what a pass on retry means.
            "retry \(config.testIterations > 1 ? Self.retryStrategy : "-")",
            "args \(config.xcodebuildArguments.joined(separator: " "))",
            "unowned \(unowned.digest)",
        ]
        for file in config.hash.files.sorted() {
            context.append("file \(file) \(hasher.digest(of: file))")
        }
        for name in config.hash.env.sorted() {
            context.append("env \(name)=\(ProcessInfo.processInfo.environment[name] ?? "<unset>")")
        }
        let contextString = context.joined(separator: "\n")

        let policy = ParallelPolicy(config: config)
        let excluded = config.excludeTargets.map(Glob.init)
        var planned: [PlannedTarget] = []
        for target in graph.testTargets where !(skipUI && target.kind == .uiTests) {
            if Self.isExcluded(target, by: excluded) { continue }
            // Per target, so marking one target serial doesn't invalidate the rest.
            let key = hasher.key(target.id, context: contextString + "\nparallel \(policy.isParallel(target))")
            let hit = ignoreCache ? nil : try cache.get(key)
            planned.append(PlannedTarget(target: target, key: key, hit: hit))
        }
        return RunPlan(targets: planned, destination: destination, xcodeBuild: xcodeBuild, unownedFiles: unowned.files)
    }

    /// How failed tests are retried, for the cache key: only the failed tests, each attempt in a
    /// new `xcodebuild` process (see `Retry`).
    static let retryStrategy = "only-failed new-process"

    /// `excludeTargets` patterns match a target's name or its `container:name`, like `serialTargets`.
    static func isExcluded(_ target: Target, by patterns: [Glob]) -> Bool {
        patterns.contains { $0.matches(target.id.name) || $0.matches(target.id.description) }
    }

    /// Resolved remote package versions of the generated workspace (what actually
    /// gets built), resolving first if needed.
    func pins() throws -> [String: String] {
        try workspace.write(containers: GeneratedWorkspace.containers(of: graph), seedResolved: ResolvedPins.file(for: entry))
        let file = workspace.resolvedFile
        let needsPins = graph.targets.values.contains { !$0.external.isEmpty }
        if needsPins, !FileManager.default.fileExists(atPath: file.path) {
            // A workspace needs a scheme to resolve; the run overwrites it per batch.
            try workspace.writeScheme(graph.testTargets, parallelizable: ParallelPolicy(config: config).isParallel)
            try Shell.run([
                "xcodebuild", "-resolvePackageDependencies",
                "-workspace", workspace.url.path, "-scheme", GeneratedWorkspace.schemeName,
            ], in: paths.root)
        }
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return try ResolvedPins.parse(data)
    }

    static func xcodeBuild() throws -> String {
        let out = try Shell.run(["xcodebuild", "-version"], in: URL(fileURLWithPath: "/"))
        let lines = out.split(separator: "\n").map(String.init)
        return lines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// What happened to one target in a run.
public enum TargetOutcome: Sendable {
    case cached(CacheEntry)
    case passed(BundleResult)
    case failed(BundleResult)
    /// No result for this bundle, e.g. the build failed or it has no tests.
    case noResult
}

public struct RunReport: Sendable {
    public let outcomes: [(PlannedTarget, TargetOutcome)]
    public let resultBundles: [URL]

    public var succeeded: Bool {
        outcomes.allSatisfy {
            switch $0.1 {
            case .cached, .passed: true
            case .failed, .noResult: false
            }
        }
    }
}

public struct TestRunner {
    public let workspace: GeneratedWorkspace
    public let repoRoot: URL
    public let config: Config
    public let cache: ResultCache
    public let record: Bool
    public let verbose: Bool

    public init(workspace: GeneratedWorkspace, repoRoot: URL, config: Config, cache: ResultCache, record: Bool, verbose: Bool) {
        self.workspace = workspace
        self.repoRoot = repoRoot
        self.config = config
        self.cache = cache
        self.record = record
        self.verbose = verbose
    }

    public func run(_ plan: RunPlan, log: (String) -> Void) throws -> RunReport {
        var outcomes: [(PlannedTarget, TargetOutcome)] = plan.cached.map { ($0, .cached($0.hit!)) }
        let byID = Dictionary(uniqueKeysWithValues: plan.toRun.map { ($0.target.id, $0) })
        let policy = ParallelPolicy(config: config)
        let batches = Batches.split(plan.toRun.map(\.target))
        let outDir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let commit = Self.commit(repoRoot)
        var bundles: [URL] = []

        if !batches.isEmpty {
            // When xcodebuild boots the simulator itself, an app-hosted test bundle can wait
            // ~600s before or after running (one target on a large app: 677s vs 157s).
            // Booting it first, and leaving it booted, avoids that.
            log("Booting \(plan.destination.name)…")
            _ = try? Shell.run(["xcrun", "simctl", "bootstatus", plan.destination.udid, "-b"], in: repoRoot)
        }
        let derivedData = DerivedData.locate(
            workspace: workspace.url, xcodebuildArguments: config.xcodebuildArguments, repoRoot: repoRoot
        )

        for (index, batch) in batches.enumerated() {
            if batches.count > 1 {
                log("Batch \(index + 1)/\(batches.count): \(batch.map(\.id.description).joined(separator: ", "))")
            }
            if let derivedData {
                let stale = StaleResources.bundles(for: batch.map(\.id.name), derivedData: derivedData)
                for bundle in stale { try? FileManager.default.removeItem(at: bundle) }
                if verbose, !stale.isEmpty { log("Removed \(stale.count) embedded resource bundles so Xcode copies them again") }
            }
            try workspace.writeScheme(batch, parallelizable: policy.isParallel)
            let resultBundle = outDir.appendingPathComponent("batch-\(index + 1).xcresult")
            bundles.append(resultBundle)
            runXcodebuild("test", resultBundle: resultBundle, plan: plan, policy: policy, log: log)
            var results = (try? ResultBundle.read(resultBundle)) ?? []

            // Retries rerun only the failed tests, each attempt in a new process (see Retry).
            if config.testIterations > 1 {
                for attempt in 2...config.testIterations {
                    let onlyTesting = Retry.onlyTestingArguments(results)
                    if onlyTesting.isEmpty { break }
                    log("Retrying \(onlyTesting.count) failed test(s), attempt \(attempt) of \(config.testIterations)…")
                    let retryBundle = outDir.appendingPathComponent("batch-\(index + 1)-retry-\(attempt).xcresult")
                    bundles.append(retryBundle)
                    runXcodebuild("test-without-building", resultBundle: retryBundle, plan: plan, policy: policy,
                                  extra: onlyTesting, log: log)
                    let retried = (try? ResultBundle.read(retryBundle)) ?? []
                    results = results.map { result in
                        Retry.merge(result, retry: retried.first { $0.name == result.name })
                    }
                }
            }

            for target in batch {
                guard let planned = byID[target.id] else { continue }
                // Names are unique within a batch (see Batches.split).
                guard let result = results.first(where: { $0.name == target.id.name }) else {
                    outcomes.append((planned, .noResult))
                    continue
                }
                if result.passed {
                    outcomes.append((planned, .passed(result)))
                    if record {
                        try cache.put(CacheEntry(
                            key: planned.key, target: target.id, flakyTests: result.flakyTests,
                            testCount: result.testCount, durationSeconds: result.durationSeconds,
                            xcodeBuild: plan.xcodeBuild, destination: plan.destination.description,
                            commit: commit.sha, dirty: commit.dirty, recordedAt: Date()
                        ))
                    }
                } else {
                    outcomes.append((planned, .failed(result)))
                }
            }
        }
        outcomes.sort { $0.0.target.id < $1.0.target.id }
        return RunReport(outcomes: outcomes, resultBundles: bundles)
    }

    /// Runs `xcodebuild <action>` for the current scheme, writing `resultBundle`.
    func runXcodebuild(
        _ action: String, resultBundle: URL, plan: RunPlan, policy: ParallelPolicy,
        extra: [String] = [], log: (String) -> Void
    ) {
        var args = ["xcodebuild", action, "-workspace", workspace.url.path,
            "-scheme", GeneratedWorkspace.schemeName,
            "-destination", plan.destination.xcodebuildArgument,
            "-resultBundlePath", resultBundle.path,
        ]
        args += policy.xcodebuildArguments
        if !verbose { args.append("-quiet") }
        // Tests run on one architecture. Local packages in the generated workspace
        // only build the active one, so a project target that builds every
        // architecture can't import them. Before user arguments, so they can override.
        args.append("ONLY_ACTIVE_ARCH=YES")
        // Diagnostics don't change results, and after a failure collecting them from the
        // simulator can hang until xcodebuild's 600s timeout.
        args += ["-collect-test-diagnostics", "never"]
        args += config.xcodebuildArguments
        // `extra` (a possibly long -only-testing list) is left out of the log; callers log a count.
        log("$ " + args.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " "))
        _ = Self.runInheritingOutput(args + extra, in: repoRoot)
    }

    static func commit(_ root: URL) -> (sha: String, dirty: Bool) {
        let sha = (try? Shell.run(["git", "rev-parse", "HEAD"], in: root))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        let status = (try? Shell.run(["git", "status", "--porcelain"], in: root)) ?? ""
        return (sha, !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    static func runInheritingOutput(_ args: [String], in dir: URL) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = args
        process.currentDirectoryURL = dir
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
