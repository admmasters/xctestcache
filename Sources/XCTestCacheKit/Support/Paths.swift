import Foundation

/// Converts paths to normalised repo-relative form.
public struct RepoPaths: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Repo-relative path for an absolute path, or the normalised absolute path
    /// when it lies outside the repo.
    public func relative(_ absolute: String) -> String {
        let url = URL(fileURLWithPath: absolute).standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.path
        let path = url.path
        if path == rootPath { return "" }
        if path.hasPrefix(rootPath + "/") {
            return String(path.dropFirst(rootPath.count + 1))
        }
        return path
    }

    public func absolute(_ relative: String) -> URL {
        relative.hasPrefix("/") ? URL(fileURLWithPath: relative) : root.appendingPathComponent(relative)
    }
}

/// Glob matching for config patterns: `**` crosses directories, `*` and `?` do not.
/// A pattern without `/` matches the file name at any depth (`*.md`).
public struct Glob: Sendable {
    public let pattern: String
    private let regex: NSRegularExpression

    public init(_ pattern: String) {
        self.pattern = pattern
        let effective = pattern.contains("/") ? pattern : "**/" + pattern
        var out = "^"
        var chars = Array(effective)[...]
        while let c = chars.popFirst() {
            switch c {
            case "*":
                if chars.first == "*" {
                    chars.removeFirst()
                    if chars.first == "/" {
                        chars.removeFirst()
                        out += "(?:.*/)?"
                    } else {
                        out += ".*"
                    }
                } else {
                    out += "[^/]*"
                }
            case "?":
                out += "[^/]"
            default:
                out += NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        out += "$"
        // Patterns are built from escaped input, so this cannot fail.
        regex = try! NSRegularExpression(pattern: out)
    }

    public func matches(_ path: String) -> Bool {
        regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }
}
