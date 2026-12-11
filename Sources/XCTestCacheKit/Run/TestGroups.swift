import Foundation

/// Part of a test target that is cached on its own: the tests one test plan selects, or the
/// tests no plan selects (the remainder).
public struct TestGroup: Sendable, Equatable {
    public let name: String
    /// Repo-relative `.xctestplan`; nil for the remainder.
    public let plan: String?
    /// `Class` or `Class/method()` entries. For the remainder, every plan group's entries: the
    /// tests it leaves out.
    public let selections: [String]
    public let isRemainder: Bool
    /// Repo-relative files that declare this group's classes. The target's other files are
    /// shared by every group.
    public let files: [String]

    public static let remainderName = "other"

    public init(name: String, plan: String?, selections: [String], isRemainder: Bool = false, files: [String] = []) {
        self.name = name
        self.plan = plan
        self.selections = selections
        self.isRemainder = isRemainder
        self.files = files
    }

    /// Whether this group has a test, given as `Class/method()` (a result's display name, or an
    /// `-only-testing` identifier without its bundle).
    public func contains(test: String) -> Bool {
        let selected = selections.contains { test == $0 || test.hasPrefix($0 + "/") }
        return isRemainder ? !selected : selected
    }

    /// Whether this group has a test given as `<Bundle>/Class/method()`.
    public func contains(identifier: String) -> Bool {
        guard let slash = identifier.firstIndex(of: "/") else { return false }
        return contains(test: String(identifier[identifier.index(after: slash)...]))
    }
}

public enum TestGroups {
    /// The groups for `target`: one per plan matching `planGlobs` that selects some of its tests,
    /// plus the remainder. Empty when no plan does, so the target isn't split.
    public static func load(
        target: Target, planGlobs: [Glob], repoFiles: [String], targetFiles: [String], paths: RepoPaths
    ) -> [TestGroup] {
        let plans = repoFiles.filter { file in file.hasSuffix(".xctestplan") && planGlobs.contains { $0.matches(file) } }.sorted()
        var selectionsByPlan: [(plan: String, selections: [String])] = []
        for plan in plans {
            guard let data = try? Data(contentsOf: paths.absolute(plan)),
                  let selections = selectedTests(inPlan: data, target: target.id.name),
                  !selections.isEmpty
            else { continue }
            selectionsByPlan.append((plan, selections))
        }
        guard !selectionsByPlan.isEmpty else { return [] }

        let declarations = classDeclarations(in: targetFiles, paths: paths)
        var names = Set<String>()
        var groups: [TestGroup] = []
        for (plan, selections) in selectionsByPlan {
            var name = ((plan as NSString).lastPathComponent as NSString).deletingPathExtension
            if names.contains(name) || name == TestGroup.remainderName { name = plan }
            names.insert(name)
            let classes = Set(selections.map { String($0.split(separator: "/").first ?? "") })
            let files = declarations.filter { !$0.value.isDisjoint(with: classes) }.map(\.key).sorted()
            groups.append(TestGroup(name: name, plan: plan, selections: selections, files: files))
        }
        let all = Array(Set(groups.flatMap(\.selections))).sorted()
        groups.append(TestGroup(name: TestGroup.remainderName, plan: nil, selections: all, isRemainder: true))
        return groups
    }

    /// `selectedTests` for `target` in a test plan, or nil if the plan doesn't select tests from it
    /// (it doesn't include the target, or it uses `skippedTests`).
    static func selectedTests(inPlan data: Data, target: String) -> [String]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for entry in root["testTargets"] as? [[String: Any]] ?? [] {
            guard (entry["target"] as? [String: Any])?["name"] as? String == target else { continue }
            return entry["selectedTests"] as? [String]
        }
        return nil
    }

    /// Class names each Swift file declares, by file.
    static func classDeclarations(in files: [String], paths: RepoPaths) -> [String: Set<String>] {
        // Ordinary declarations: `class Name`, `final class Name`, with any attributes before.
        let regex = try! NSRegularExpression(pattern: #"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)"#)
        var result: [String: Set<String>] = [:]
        for file in files where file.hasSuffix(".swift") {
            guard let text = try? String(contentsOf: paths.absolute(file), encoding: .utf8) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            let names = regex.matches(in: text, range: range).compactMap { match in
                Range(match.range(at: 1), in: text).map { String(text[$0]) }
            }
            if !names.isEmpty { result[file] = Set(names) }
        }
        return result
    }

    /// The part of a test bundle's result that belongs to `group`, or nil when there's none: the
    /// group had no tests in the run, or the bundle failed in a way no test explains (a crash, a
    /// build failure), which can't be put on one group.
    public static func slice(_ result: BundleResult, for group: TestGroup) -> BundleResult? {
        if result.unexplainedFailure || (!result.passed && result.failedTestIdentifiers.isEmpty) { return nil }
        let failed = zip(result.failedTests, result.failedTestIdentifiers).filter { group.contains(identifier: $0.1) }
        let passed = result.passedTestIdentifiers.filter { group.contains(identifier: $0) }
        let skipped = result.skippedTestIdentifiers.filter { group.contains(identifier: $0) }
        let count = failed.count + passed.count
        // A group whose tests all skipped themselves passes, as a whole bundle does. Put whatever
        // decides the skipping (an env var, say) in `hash.env`, or the pass outlives it.
        guard count + skipped.count > 0 else { return nil }
        // The result has no per-test durations, so the group gets its share of the bundle's.
        let share = result.testCount > 0 ? Double(count) / Double(result.testCount) : 0
        return BundleResult(
            containerName: result.containerName,
            name: result.name,
            passed: failed.isEmpty,
            testCount: count,
            durationSeconds: result.durationSeconds * share,
            flakyTests: result.flakyTests.filter { group.contains(test: $0) },
            failedTests: failed.map(\.0),
            failedTestIdentifiers: failed.map(\.1),
            passedTestIdentifiers: passed,
            skippedTestIdentifiers: skipped,
            unexplainedFailure: false
        )
    }

    /// `xcodebuild` test filters that run `running` and nothing else of `bundle`. The remainder
    /// can't be listed, so when it runs the whole bundle runs, minus the groups that don't.
    public static func filterArguments(bundle: String, running: [TestGroup], all: [TestGroup]) -> [String] {
        let needed = Set(running.filter { !$0.isRemainder }.flatMap(\.selections))
        if running.contains(where: \.isRemainder) {
            // A class two plans select stays in if either of their groups runs.
            let skipped = Set(all.filter { !$0.isRemainder && !running.contains($0) }.flatMap(\.selections))
                .subtracting(needed)
            return ["-only-testing:\(bundle)"] + skipped.sorted().map { "-skip-testing:\(bundle)/\($0)" }
        }
        return needed.sorted().map { "-only-testing:\(bundle)/\($0)" }
    }
}
