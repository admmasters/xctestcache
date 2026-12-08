import Foundation

public enum ExplainReport {
    public static func text(_ result: AffectedResult, changes: ChangeSet, verbose: Bool) -> String {
        var out: [String] = []
        out.append("Compared \(changes.label): \(result.changedFiles.count) changed file(s), \(result.ignoredFiles.count) ignored.")
        if verbose, !result.ignoredFiles.isEmpty {
            out.append("Ignored:")
            out += result.ignoredFiles.map { "  - \($0)" }
        }
        if result.fullRun {
            out.append("")
            out.append("FULL RUN — these changed files are not owned by any target and not ignored:")
            out += result.unownedFiles.prefix(verbose ? .max : 10).map { "  - \($0)" }
            if !verbose, result.unownedFiles.count > 10 { out.append("  … and \(result.unownedFiles.count - 10) more") }
            out.append("Add them to `ignore` in \(Config.fileName) if they can't affect tests.")
        }
        out.append("")
        if result.selected.isEmpty {
            out.append("No test targets affected.")
        } else {
            out.append("Run (\(result.selected.count)):")
            for s in result.selected {
                out.append("  ✓ \(s.target)")
                if !result.fullRun { out.append("      \(s.reason)") }
            }
        }
        if !result.notSelected.isEmpty {
            out.append("")
            out.append("Skip (\(result.notSelected.count)):")
            out += result.notSelected.map { "  · \($0)" }
        }
        return out.joined(separator: "\n")
    }

    public static func json(_ result: AffectedResult, changes: ChangeSet) throws -> String {
        struct Payload: Encodable {
            let compared: String
            let result: AffectedResult
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(Payload(compared: changes.label, result: result)), as: UTF8.self)
    }
}
