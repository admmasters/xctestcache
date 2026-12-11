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
    /// Repo-relative files that hold only tests plan groups select whole, including this
    /// group's. The target's other files are shared by every group, the remainder included.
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
                  let selections = selectedTests(inPlan: data, target: target.id, plan: plan),
                  !selections.isEmpty
            else { continue }
            selectionsByPlan.append((plan, selections))
        }
        guard !selectionsByPlan.isEmpty else { return [] }

        // A file can be left out of the shared hash only if no other group has tests in it or uses
        // it: every class it declares is selected whole by some plan, no other source file names
        // one of those classes (a subclass inherits its tests and setUp, a call uses its helpers),
        // and it declares nothing at top level (a helper, an extension) that other tests could use.
        // Otherwise editing it could leave the remainder, or another group, with a stale pass.
        let wholeClasses = Set(selectionsByPlan.flatMap { $0.selections.filter { !$0.contains("/") } })
        let declared = declarations(in: targetFiles, paths: paths)
        let claimable = declared.filter { file, declarations in
            !declarations.hasOtherDeclarations && !declarations.classes.isEmpty
                && declarations.classes.isSubset(of: wholeClasses)
                && !declared.contains { $0.key != file && !$0.value.identifiers.isDisjoint(with: declarations.classes) }
        }
        var names = Set<String>()
        var groups: [TestGroup] = []
        for (plan, selections) in selectionsByPlan {
            var name = ((plan as NSString).lastPathComponent as NSString).deletingPathExtension
            if names.contains(name) || name == TestGroup.remainderName { name = plan }
            names.insert(name)
            let classes = Set(selections.map { String($0.split(separator: "/").first ?? "") })
            let files = claimable.filter { !$0.value.classes.isDisjoint(with: classes) }.map(\.key).sorted()
            groups.append(TestGroup(name: name, plan: plan, selections: selections, files: files))
        }
        let all = Array(Set(groups.flatMap(\.selections))).sorted()
        groups.append(TestGroup(name: TestGroup.remainderName, plan: nil, selections: all, isRemainder: true))
        return groups
    }

    /// `selectedTests` for `target` in a test plan, or nil if the plan doesn't select tests from it
    /// (it doesn't include the target, or it uses `skippedTests`). An entry must name the target's
    /// container as well as its name: test targets' names aren't unique.
    static func selectedTests(inPlan data: Data, target: TargetID, plan: String) -> [String]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for entry in root["testTargets"] as? [[String: Any]] ?? [] {
            guard let ref = entry["target"] as? [String: Any], ref["name"] as? String == target.name,
                  containerMatches(ref["containerPath"] as? String, container: target.container, plan: plan)
            else { continue }
            return entry["selectedTests"] as? [String]
        }
        return nil
    }

    /// Whether a plan's `container:<path>` names `container`. Xcode writes the path from the root
    /// it opened (`container:` alone is the root package), which may be a subfolder of the repo, so
    /// a path from the repo root, from the plan's folder, or a trailing part of `container` all
    /// count. A plan that names no container matches any.
    static func containerMatches(_ containerPath: String?, container: String, plan: String) -> Bool {
        guard let containerPath else { return true }
        let path = containerPath.hasPrefix("container:") ? String(containerPath.dropFirst("container:".count)) : containerPath
        if path.isEmpty {
            return !container.hasSuffix(".xcodeproj") && !container.hasSuffix(".xcworkspace")
        }
        let planDir = (plan as NSString).deletingLastPathComponent
        let candidates = [normalize(path), normalize(planDir.isEmpty ? path : planDir + "/" + path)]
        return candidates.contains(container) || container.hasSuffix("/" + normalize(path))
    }

    /// A repo-relative path with `.` and `..` resolved.
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == "..", !parts.isEmpty, parts.last != ".." { parts.removeLast() } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    /// What a Swift file declares, as far as claiming it for a group goes.
    struct Declarations: Equatable {
        /// Every `class Name` in the file, nested or not, and in comments too. Extra names only keep
        /// a file shared, which is the safe side.
        var classes: Set<String> = []
        /// Whether it declares anything else at top level (a line starting with `struct`,
        /// `extension`, `func` and so on), which tests outside the file could depend on.
        var hasOtherDeclarations = false
        /// Every identifier in the file, to find uses of another file's classes.
        var identifiers: Set<String> = []
    }

    /// Source files whose text can name a test class: Swift, and Objective-C (which can subclass one).
    static let sourceExtensions: Set<String> = ["swift", "m", "mm", "h"]

    /// Not class names: `class func`, `class var` and the like declare members.
    static let classMemberKeywords: Set<String> = [
        "func", "var", "let", "subscript", "init", "deinit", "override", "final", "static", "typealias",
        "public", "internal", "private", "fileprivate", "open", "nonisolated",
    ]

    /// What each source file declares, and the identifiers it uses, by file.
    static func declarations(in files: [String], paths: RepoPaths) -> [String: Declarations] {
        let classRegex = try! NSRegularExpression(pattern: #"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)"#)
        // Top level by convention: at the start of a line, after any attributes and modifiers.
        let otherRegex = try! NSRegularExpression(
            pattern: #"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^)\n]*\))?[ \t]+)*(?:(?:public|internal|private|fileprivate|open|final|nonisolated|package)[ \t]+)*(?:struct|enum|actor|protocol|extension|func|let|var|typealias|macro)\b"#,
            options: [.anchorsMatchLines]
        )
        let identifierRegex = try! NSRegularExpression(pattern: #"[A-Za-z_][A-Za-z0-9_]*"#)
        var result: [String: Declarations] = [:]
        for file in files where sourceExtensions.contains((file as NSString).pathExtension) {
            guard let text = try? String(contentsOf: paths.absolute(file), encoding: .utf8) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            let identifiers = Set(identifierRegex.matches(in: text, range: range).compactMap { match in
                Range(match.range, in: text).map { String(text[$0]) }
            })
            // Objective-C can't be claimed (its declarations aren't parsed), only name a class.
            guard file.hasSuffix(".swift") else {
                result[file] = Declarations(hasOtherDeclarations: true, identifiers: identifiers)
                continue
            }
            let names = classRegex.matches(in: text, range: range).compactMap { match in
                Range(match.range(at: 1), in: text).map { String(text[$0]) }
            }.filter { !classMemberKeywords.contains($0) }
            result[file] = Declarations(
                classes: Set(names), hasOtherDeclarations: otherRegex.firstMatch(in: text, range: range) != nil,
                identifiers: identifiers
            )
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
            // A skip that overlaps a needed selection is dropped, so a test a running group needs
            // always runs: a class two plans select, a class whose method another plan selects, or
            // a method of a class another plan selects whole. The extra tests run but go to no group.
            let skipped = Set(all.filter { !$0.isRemainder && !running.contains($0) }.flatMap(\.selections))
                .filter { skip in !needed.contains { $0 == skip || $0.hasPrefix(skip + "/") || skip.hasPrefix($0 + "/") } }
            return ["-only-testing:\(bundle)"] + skipped.sorted().map { "-skip-testing:\(bundle)/\($0)" }
        }
        return needed.sorted().map { "-only-testing:\(bundle)/\($0)" }
    }
}
