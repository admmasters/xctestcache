import Foundation

public enum RunReportText {
    public static func plan(_ plan: RunPlan, verbose: Bool) -> String {
        var out = ["Destination: \(plan.destination.description)", "Xcode: \(plan.xcodeBuild)"]
        if verbose, !plan.unownedFiles.isEmpty {
            out.append("Unowned files in every key (\(plan.unownedFiles.count)):")
            out += plan.unownedFiles.map { "  - \($0)" }
        }
        out += plan.warnings.map { "warning: \($0)" }
        out.append("")
        if !plan.cached.isEmpty {
            out.append("Cached (\(plan.cached.count)):")
            for p in plan.cached {
                let hit = p.hit!
                let commit = String(hit.commit.prefix(8)) + (hit.dirty ? "+dirty" : "")
                out.append("  ✓ \(p.label)  — passed \(relative(hit.recordedAt)) at \(commit)\(verbose ? "  [\(p.key.prefix(12))]" : "")")
            }
            out.append("")
        }
        if plan.toRun.isEmpty {
            out.append("Nothing to run: every test target has a cached pass.")
        } else {
            out.append("To run (\(plan.toRun.count)):")
            for p in plan.toRun {
                out.append("  ▶ \(p.label)\(verbose ? "  [\(p.key.prefix(12))]" : "")")
                if verbose, let group = p.group {
                    let what = group.isRemainder ? "\(group.selections.count) selections left out" : "\(group.selections.count) selections"
                    out.append("      \(what), \(group.files.count) files of its own")
                }
            }
        }
        return out.joined(separator: "\n")
    }

    public static func result(_ report: RunReport) -> String {
        var out = ["", "Results:"]
        var ran = 0, cached = 0, failed = 0
        for (planned, outcome) in report.outcomes {
            switch outcome {
            case .cached:
                cached += 1
                out.append("  ✓ \(planned.label)  (cached)")
            case let .passed(r):
                ran += 1
                let skipped = r.skippedTestIdentifiers.isEmpty ? "" : ", \(r.skippedTestIdentifiers.count) skipped"
                out.append("  ✓ \(planned.label)  \(r.testCount) tests\(skipped)")
                for t in r.flakyTests { out.append("      flaky: \(t) passed on retry") }
            case let .failed(r):
                ran += 1; failed += 1
                out.append("  ✗ \(planned.label)  \(r.failedTests.count) failed")
                for t in r.failedTests.prefix(10) { out.append("      \(t)") }
                for t in r.flakyTests { out.append("      flaky: \(t) passed on retry") }
            case .noResult:
                ran += 1; failed += 1
                out.append("  ✗ \(planned.label)  no result (build failure, or no tests)")
            }
        }
        out.append("")
        out.append("\(ran) ran, \(cached) cached, \(failed) failed.")
        if failed > 0 {
            out.append("Result bundles: " + report.resultBundles.map(\.path).joined(separator: " "))
        }
        return out.joined(separator: "\n")
    }

    static func relative(_ date: Date) -> String {
        let s = Int(Date().timeIntervalSince(date))
        switch s {
        case ..<60: return "just now"
        case ..<3600: return "\(s / 60)m ago"
        case ..<86400: return "\(s / 3600)h ago"
        default: return "\(s / 86400)d ago"
        }
    }
}
