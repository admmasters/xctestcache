import Foundation

/// A test target (or one group of a split target) with its cache key and, if it already passed
/// under that key, the entry.
public struct PlannedTarget: Sendable {
    public let target: Target
    public let key: String
    public let hit: CacheEntry?
    /// Set when the target is split (`uiTestGroups`): the part of it this entry stands for.
    public var group: TestGroup? = nil

    public var label: String {
        group.map { "\(target.id) [\($0.name)]" } ?? target.id.description
    }
}

public struct RunPlan: Sendable {
    public let targets: [PlannedTarget]
    public let destination: ResolvedDestination
    public let xcodeBuild: String
    /// Changed-or-not, these files are in every key because no target owns them.
    public let unownedFiles: [String]
    /// Every group of each split target, cached or not.
    public var groups: [TargetID: [TestGroup]] = [:]
    /// Problems that didn't stop planning, such as a cache entry that couldn't be read.
    public var warnings: [String] = []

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

        let repoFiles = try ChangeSet.paths(["ls-files", "-co", "--exclude-standard"], in: paths.root)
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
        context += Self.hashFileLines(config.hash.files, hasher: hasher)
        for name in config.hash.env.sorted() {
            context.append("env \(name)=\(ProcessInfo.processInfo.environment[name] ?? "<unset>")")
        }
        let contextString = context.joined(separator: "\n")

        let policy = ParallelPolicy(config: config)
        let excluded = config.excludeTargets.map(Glob.init)
        var planned: [PlannedTarget] = []
        var groupsByTarget: [TargetID: [TestGroup]] = [:]
        var warnings: [String] = []
        func hit(_ key: String) -> CacheEntry? {
            ignoreCache ? nil : Self.lookup(key, in: cache, warnings: &warnings)
        }
        for target in graph.testTargets where !(skipUI && target.kind == .uiTests) {
            if Self.isExcluded(target, by: excluded) { continue }
            // Per target, so marking one target serial doesn't invalidate the rest.
            let targetContext = contextString + "\nparallel \(policy.isParallel(target))"
            let groups = splitGroups(for: target, repoFiles: repoFiles, hasher: hasher)
            if groups.isEmpty {
                let key = hasher.key(target.id, context: targetContext)
                planned.append(PlannedTarget(target: target, key: key, hit: hit(key)))
                continue
            }
            groupsByTarget[target.id] = groups
            let claimed = Set(groups.flatMap(\.files))
            for group in groups {
                let key = hasher.key(target.id, group: group, claimed: claimed, context: targetContext)
                planned.append(PlannedTarget(
                    target: target, key: key, hit: hit(key), group: group
                ))
            }
        }
        var plan = RunPlan(targets: planned, destination: destination, xcodeBuild: xcodeBuild, unownedFiles: unowned.files)
        plan.groups = groupsByTarget
        plan.warnings = warnings
        return plan
    }

    /// The cached pass for `key`. An entry that can't be read (corrupt, unreadable) is a miss, so
    /// the target runs again, and a warning: one bad file mustn't stop the whole run.
    static func lookup(_ key: String, in cache: ResultCache, warnings: inout [String]) -> CacheEntry? {
        do {
            return try cache.get(key)
        } catch {
            warnings.append("Couldn't read the cached result \(key.prefix(12)), so it runs again: \(error)")
            return nil
        }
    }

    /// Key lines for `hash.files`. A directory has no contents of its own to digest, so every
    /// file in it gets a line.
    static func hashFileLines(_ files: [String], hasher: TargetHasher) -> [String] {
        var lines: [String] = []
        for file in files.sorted() {
            lines.append("file \(file) \(hasher.digest(of: file))")
            for inner in hasher.files(under: file) {
                lines.append("  \(inner) \(hasher.digest(of: inner))")
            }
        }
        return lines
    }

    /// The groups `uiTestGroups` splits `target` into, or none.
    func splitGroups(for target: Target, repoFiles: [String], hasher: TargetHasher) -> [TestGroup] {
        guard let split = config.uiTestGroups.first(where: { Self.matches(target, [Glob($0.target)]) }) else { return [] }
        return TestGroups.load(
            target: target, planGlobs: split.plans.map(Glob.init), repoFiles: repoFiles,
            targetFiles: hasher.ownedFiles(target.id), paths: paths
        )
    }

    /// How failed tests are retried, for the cache key: only the failed tests, each attempt in a
    /// new `xcodebuild` process (see `Retry`).
    static let retryStrategy = "only-failed new-process"

    /// `excludeTargets` patterns match a target's name or its `container:name`, like `serialTargets`.
    static func isExcluded(_ target: Target, by patterns: [Glob]) -> Bool {
        matches(target, patterns)
    }

    /// Whether a target pattern (name or `container:name`) matches `target`.
    static func matches(_ target: Target, _ patterns: [Glob]) -> Bool {
        patterns.contains { $0.matches(target.id.name) || $0.matches(target.id.description) }
    }

    /// Resolved remote package versions of the generated workspace (what actually
    /// gets built), resolving first if needed: when there are none yet, or the project's own
    /// `Package.resolved` changed and was copied in again (it may lack pins the workspace needs).
    func pins() throws -> [String: String] {
        let reseeded = try workspace.write(
            containers: GeneratedWorkspace.containers(of: graph), seedResolved: ResolvedPins.file(for: entry)
        )
        let file = workspace.resolvedFile
        let needsPins = graph.targets.values.contains { !$0.external.isEmpty }
        if needsPins, reseeded || !FileManager.default.fileExists(atPath: file.path) {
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
        let whole = plan.toRun.filter { $0.group == nil }
        let byID = Dictionary(uniqueKeysWithValues: whole.map { ($0.target.id, $0) })
        // A split target's groups run together, in their own batch, filtered to those groups.
        let grouped = Dictionary(grouping: plan.toRun.filter { $0.group != nil }, by: \.target.id)
        let batches = Batches.split(whole.map(\.target))
        let batchCount = batches.count + grouped.count
        let outDir = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let commit = Self.commit(repoRoot)
        var bundles: [URL] = []

        if batchCount > 0 {
            // When xcodebuild boots the simulator itself, an app-hosted test bundle can wait
            // ~600s before or after running (one target on a large app: 677s vs 157s).
            // Booting it first, and leaving it booted, avoids that.
            log("Booting \(plan.destination.name)…")
            _ = try? Shell.run(["xcrun", "simctl", "bootstatus", plan.destination.udid, "-b"], in: repoRoot)
        }
        let derivedData = DerivedData.locate(
            workspace: workspace.url, xcodebuildArguments: config.xcodebuildArguments, repoRoot: repoRoot
        )
        let batch = Batch(runner: self, plan: plan, derivedData: derivedData, outDir: outDir)

        func store(_ planned: PlannedTarget, _ result: BundleResult?) {
            guard let result else { return outcomes.append((planned, .noResult)) }
            guard result.passed else { return outcomes.append((planned, .failed(result))) }
            outcomes.append((planned, .passed(result)))
            if record {
                Self.record(CacheEntry(
                    key: planned.key, target: planned.target.id, flakyTests: result.flakyTests,
                    testCount: result.testCount, durationSeconds: result.durationSeconds,
                    xcodeBuild: plan.xcodeBuild, destination: plan.destination.description,
                    commit: commit.sha, dirty: commit.dirty, recordedAt: Date()
                ), label: planned.label, in: cache, log: log)
            }
        }

        for (index, targets) in batches.enumerated() {
            if batchCount > 1 {
                log("Batch \(index + 1)/\(batchCount): \(targets.map(\.id.description).joined(separator: ", "))")
            }
            let results = try batch.run(targets, number: index + 1, bundles: &bundles, log: log)
            for target in targets {
                guard let planned = byID[target.id] else { continue }
                // Names are unique within a batch (see Batches.split).
                store(planned, results.first { $0.name == target.id.name })
            }
        }
        for (offset, (id, running)) in grouped.sorted(by: { $0.key < $1.key }).enumerated() {
            let target = running[0].target
            let groups = running.compactMap(\.group)
            let number = batches.count + offset + 1
            if batchCount > 1 {
                log("Batch \(number)/\(batchCount): \(id) [\(groups.map(\.name).joined(separator: ", "))]")
            }
            let filter = TestGroups.filterArguments(bundle: id.name, running: groups, all: plan.groups[id] ?? groups)
            let results = try batch.run([target], number: number, filter: filter, bundles: &bundles, log: log)
            let result = results.first { $0.name == id.name }
            for planned in running {
                store(planned, result.flatMap { TestGroups.slice($0, for: planned.group!) })
            }
        }
        outcomes.sort { ($0.0.target.id, $0.0.label) < ($1.0.target.id, $1.0.label) }
        return RunReport(outcomes: outcomes, resultBundles: bundles)
    }

    /// Records a pass. A failed write (a full disk, say) is logged and the run goes on: the pass
    /// still counts, it just runs again next time.
    static func record(_ entry: CacheEntry, label: String, in cache: ResultCache, log: (String) -> Void) {
        do {
            try cache.put(entry)
        } catch {
            log("warning: couldn't record the pass for \(label), so it runs again next time: \(error)")
        }
    }

    /// One `xcodebuild test` run and its retries.
    struct Batch {
        let runner: TestRunner
        let plan: RunPlan
        let derivedData: URL?
        let outDir: URL

        /// Runs `targets` (with `filter`, if any), retries failed tests, and returns the results.
        func run(
            _ targets: [Target], number: Int, filter: [String] = [], bundles: inout [URL], log: (String) -> Void
        ) throws -> [BundleResult] {
            let config = runner.config
            let policy = ParallelPolicy(config: config)
            if let derivedData {
                let stale = StaleResources.bundles(for: targets.map(\.id.name), derivedData: derivedData)
                for bundle in stale { try? FileManager.default.removeItem(at: bundle) }
                if runner.verbose, !stale.isEmpty { log("Removed \(stale.count) embedded resource bundles so Xcode copies them again") }
            }
            try runner.workspace.writeScheme(targets, parallelizable: policy.isParallel)
            let resultBundle = outDir.appendingPathComponent("batch-\(number).xcresult")
            bundles.append(resultBundle)
            if !filter.isEmpty { log("Running \(filter.count) test filter(s) for the groups that changed") }
            runner.runXcodebuild("test", resultBundle: resultBundle, plan: plan, policy: policy, extra: filter, log: log)
            var results = (try? ResultBundle.read(resultBundle)) ?? []

            // Retries rerun only the failed tests, each attempt in a new process (see Retry).
            if config.testIterations > 1 {
                for attempt in 2...config.testIterations {
                    let onlyTesting = Retry.onlyTestingArguments(results)
                    if onlyTesting.isEmpty { break }
                    log("Retrying \(onlyTesting.count) failed test(s), attempt \(attempt) of \(config.testIterations)…")
                    let retryBundle = outDir.appendingPathComponent("batch-\(number)-retry-\(attempt).xcresult")
                    bundles.append(retryBundle)
                    runner.runXcodebuild("test-without-building", resultBundle: retryBundle, plan: plan, policy: policy,
                                         extra: onlyTesting, log: log)
                    let retried = (try? ResultBundle.read(retryBundle)) ?? []
                    results = results.map { result in
                        Retry.merge(result, retry: retried.first { $0.name == result.name })
                    }
                }
            }
            return results
        }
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
