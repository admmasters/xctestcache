import Foundation

/// Which test targets run in parallel on simulator clones.
///
/// Off unless `parallelTesting: true`: a tool shouldn't assume tests are safe to
/// run on clones (Pawsitive's snapshot tests checked the simulator's name).
/// `serialTargets` keeps individual targets serial; a pattern matches a target's
/// name or its `container:name`, so `Packages/AppUI:AppUITests` picks one of two
/// same-named targets.
public struct ParallelPolicy: Sendable {
    public let enabled: Bool
    public let workers: Int?
    private let serial: [Glob]

    public init(config: Config) {
        enabled = config.parallelTesting
        workers = config.parallelWorkers
        serial = config.serialTargets.map(Glob.init)
    }

    public func isParallel(_ target: Target) -> Bool {
        enabled && !serial.contains { $0.matches(target.id.name) || $0.matches(target.id.description) }
    }

    /// Worker count only affects speed, not results, so it is not part of the cache key.
    public var xcodebuildArguments: [String] {
        guard enabled, let workers else { return [] }
        return ["-parallel-testing-worker-count", String(workers)]
    }
}
