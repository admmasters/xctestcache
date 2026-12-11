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
            try paths(["diff", "--name-only", "--no-renames", baseSHA, headSHA], in: repoRoot).forEach { files.insert($0) }
            return ChangeSet(files: files.sorted(), label: "\(baseLabel)..\(head)")
        }
        try paths(["diff", "--name-only", "--no-renames", baseSHA], in: repoRoot).forEach { files.insert($0) }
        try paths(["ls-files", "--others", "--exclude-standard"], in: repoRoot).forEach { files.insert($0) }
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

    /// Paths a git command lists, read with `-z`. Without it git quotes a path with non-ASCII
    /// characters (`"D\303\251faut.json"`), which then matches no file and no target.
    /// `args` starts with the subcommand; `-z` goes straight after it.
    static func paths(_ args: [String], in dir: URL) throws -> [String] {
        let command = ["git", args[0], "-z"] + args.dropFirst()
        return try Shell.run(command, in: dir).split(separator: "\0").map(String.init)
    }
}
