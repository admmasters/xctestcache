import Foundation

/// The files that changed between two points in git history.
public struct ChangeSet: Sendable, Equatable {
    public let files: [String]
    /// Human-readable description of what was compared.
    public let label: String

    public init(files: [String], label: String) {
        self.files = files
        self.label = label
    }

    /// Changes from `base` to `head`. With no `head`, compares against the working
    /// tree and includes untracked files. With no `base`, uses the merge-base with
    /// `main` (or `origin/main`).
    ///
    /// Renames are reported as a delete plus an add, so both paths are seen.
    public static func fromGit(repoRoot: URL, base: String?, head: String?) throws -> ChangeSet {
        let baseSHA: String
        let baseLabel: String
        if let base {
            baseSHA = try git(["rev-parse", "--verify", base + "^{commit}"], repoRoot)
            baseLabel = base
        } else {
            (baseSHA, baseLabel) = try defaultBase(repoRoot: repoRoot)
        }

        var files = Set<String>()
        if let head {
            let headSHA = try git(["rev-parse", "--verify", head + "^{commit}"], repoRoot)
            lines(try git(["diff", "--name-only", "--no-renames", baseSHA, headSHA], repoRoot)).forEach { files.insert($0) }
            return ChangeSet(files: files.sorted(), label: "\(baseLabel)..\(head)")
        }
        lines(try git(["diff", "--name-only", "--no-renames", baseSHA], repoRoot)).forEach { files.insert($0) }
        lines(try git(["ls-files", "--others", "--exclude-standard"], repoRoot)).forEach { files.insert($0) }
        return ChangeSet(files: files.sorted(), label: "\(baseLabel)..working tree")
    }

    public static func repoRoot(from directory: URL) throws -> URL {
        URL(fileURLWithPath: try git(["rev-parse", "--show-toplevel"], directory))
    }

    private static func defaultBase(repoRoot: URL) throws -> (String, String) {
        for candidate in ["main", "origin/main", "master", "origin/master"] {
            if (try? git(["rev-parse", "--verify", candidate + "^{commit}"], repoRoot)) != nil,
               let mergeBase = try? git(["merge-base", candidate, "HEAD"], repoRoot) {
                return (mergeBase, "merge-base(\(candidate), HEAD)")
            }
        }
        return (try git(["rev-parse", "HEAD"], repoRoot), "HEAD")
    }

    private static func git(_ args: [String], _ dir: URL) throws -> String {
        try Shell.run(["git"] + args, in: dir).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func lines(_ s: String) -> [String] {
        s.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
