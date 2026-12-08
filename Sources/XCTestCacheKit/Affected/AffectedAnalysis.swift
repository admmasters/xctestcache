import Foundation

/// Which test targets a set of changed files affects, and why.
public struct AffectedResult: Sendable, Codable {
    public struct Selection: Sendable, Codable {
        public let target: TargetID
        public let kind: TargetKind
        /// The first reason found, e.g. "Core changed (Core/Sources/Core/A.swift) → Feature → FeatureTests".
        public let reason: String
    }

    public let changedFiles: [String]
    public let ignoredFiles: [String]
    /// Changed files no target owns and no ignore pattern matches. Any of these forces a full run.
    public let unownedFiles: [String]
    public let fullRun: Bool
    public let selected: [Selection]
    public let notSelected: [TargetID]
}

public struct AffectedAnalysis {
    public let graph: TargetGraph
    public let ignore: [Glob]
    /// Answers whether a repo-relative path exists, to spot deleted files.
    public let exists: (String) -> Bool

    public init(graph: TargetGraph, ignore: [String], exists: @escaping (String) -> Bool) {
        self.graph = graph
        self.ignore = ignore.map(Glob.init)
        self.exists = exists
    }

    public func analyze(_ changedFiles: [String]) -> AffectedResult {
        var ignored: [String] = []
        var unowned: [String] = []
        // Changed target → the file that changed it (first one, for the reason text).
        var changedTargets: [TargetID: String] = [:]

        for file in changedFiles {
            let owners = graph.owners(of: file, existsOnDisk: exists(file))
            if owners.isEmpty {
                if ignore.contains(where: { $0.matches(file) }) {
                    ignored.append(file)
                } else {
                    unowned.append(file)
                }
                continue
            }
            for owner in owners where changedTargets[owner] == nil {
                changedTargets[owner] = file
            }
        }

        let tests = graph.testTargets
        if !unowned.isEmpty {
            let reason = "full run: \(unowned.count) changed file(s) not owned by any target, e.g. \(unowned[0])"
            return AffectedResult(
                changedFiles: changedFiles, ignoredFiles: ignored, unownedFiles: unowned, fullRun: true,
                selected: tests.map { .init(target: $0.id, kind: $0.kind, reason: reason) },
                notSelected: []
            )
        }

        // Breadth-first over reverse dependencies, remembering how each target was reached.
        let dependents = graph.dependents()
        var via: [TargetID: TargetID] = [:]
        var reached = Set(changedTargets.keys)
        var queue = changedTargets.keys.sorted()
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            for dependent in (dependents[current] ?? []).sorted() where !reached.contains(dependent) {
                reached.insert(dependent)
                via[dependent] = current
                queue.append(dependent)
            }
        }

        var selected: [AffectedResult.Selection] = []
        var notSelected: [TargetID] = []
        for test in tests {
            guard reached.contains(test.id) else {
                notSelected.append(test.id)
                continue
            }
            var chain = [test.id]
            while let previous = via[chain[0]] { chain.insert(previous, at: 0) }
            let origin = chain[0]
            let file = changedTargets[origin] ?? "?"
            var reason = "\(origin.name) changed (\(file))"
            if chain.count > 1 {
                reason += " → " + chain.dropFirst().map(\.name).joined(separator: " → ")
            }
            selected.append(.init(target: test.id, kind: test.kind, reason: reason))
        }

        return AffectedResult(
            changedFiles: changedFiles, ignoredFiles: ignored, unownedFiles: [], fullRun: false,
            selected: selected, notSelected: notSelected
        )
    }
}
