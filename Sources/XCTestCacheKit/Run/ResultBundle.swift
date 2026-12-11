import Foundation

/// Per-bundle outcomes read from an `.xcresult`.
public struct BundleResult: Sendable, Equatable {
    /// Container (project or package name) from the node URL, when present.
    public let containerName: String?
    public let name: String
    public let passed: Bool
    /// Tests that ran (passed or failed). Skipped tests aren't counted.
    public let testCount: Int
    public let durationSeconds: Double
    /// Tests that passed only after a failed earlier attempt.
    public let flakyTests: [String]
    public let failedTests: [String]
    /// `-only-testing` identifiers (`<Bundle>/<nodeIdentifier>`), in the same order as `failedTests`.
    public let failedTestIdentifiers: [String]
    /// `-only-testing` identifiers of the tests that passed.
    public let passedTestIdentifiers: [String]
    /// `-only-testing` identifiers of the tests that skipped themselves (`XCTSkip`, a disabled trait).
    /// Not failures, so they don't stop a target passing, but they didn't run either.
    public let skippedTestIdentifiers: [String]
    /// Whether the bundle reported a failure no test case explains: a failure message on the
    /// bundle or a suite (a crash, a failing class setUp), or a failed suite with no failed test.
    /// Tests may not have run, so passing its failed tests on a retry can't make it pass.
    public var unexplainedFailure = false
}

public enum ResultBundle {
    /// Reads `xcresulttool get test-results tests`.
    public static func read(_ xcresult: URL) throws -> [BundleResult] {
        let json = try Shell.run(
            ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", xcresult.path],
            in: URL(fileURLWithPath: "/")
        )
        return try parse(Data(json.utf8))
    }

    public static func parse(_ data: Data) throws -> [BundleResult] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var bundles: [BundleResult] = []

        func visit(_ node: [String: Any]) {
            let type = node["nodeType"] as? String ?? ""
            if type == "Unit test bundle" || type == "UI test bundle" {
                bundles.append(bundle(node))
                return
            }
            for child in node["children"] as? [[String: Any]] ?? [] { visit(child) }
        }
        for node in root["testNodes"] as? [[String: Any]] ?? [] { visit(node) }
        return bundles
    }

    private static func bundle(_ node: [String: Any]) -> BundleResult {
        let name = node["name"] as? String ?? "?"
        var count = 0
        var duration = 0.0
        var flaky: [String] = []
        var failed: [String] = []
        var failedIDs: [String] = []
        var passedIDs: [String] = []
        var skippedIDs: [String] = []
        var unexplained = false

        /// Returns the number of failed tests under `n`.
        @discardableResult
        func visit(_ n: [String: Any], path: [String]) -> Int {
            let type = n["nodeType"] as? String ?? ""
            let testName = n["name"] as? String ?? "?"
            if type == "Test Case" {
                duration += n["durationInSeconds"] as? Double ?? 0
                let id = (path + [testName]).joined(separator: "/")
                let identifier = name + "/" + (n["nodeIdentifier"] as? String ?? id)
                let result = n["result"] as? String ?? ""
                let repetitions = (n["children"] as? [[String: Any]] ?? []).filter { $0["nodeType"] as? String == "Repetition" }
                if result == "Skipped" {
                    skippedIDs.append(identifier)
                    return 0
                }
                count += 1
                // Only a positive result is a pass: "unknown", or none, is a test that didn't finish.
                guard result == "Passed" || result == "Expected Failure" else {
                    failed.append(id)
                    failedIDs.append(identifier)
                    return 1
                }
                passedIDs.append(identifier)
                if repetitions.contains(where: { $0["result"] as? String == "Failed" }) {
                    flaky.append(id)
                }
                return 0
            }
            if type == "Failure Message" {
                unexplained = true
                return 0
            }
            let next = type == "Test Suite" ? path + [testName] : path
            var failures = 0
            for child in n["children"] as? [[String: Any]] ?? [] { failures += visit(child, path: next) }
            if type == "Test Suite", n["result"] as? String == "Failed", failures == 0 { unexplained = true }
            return failures
        }
        for child in node["children"] as? [[String: Any]] ?? [] { visit(child, path: []) }
        let result = node["result"] as? String ?? ""
        if result == "Failed", failed.isEmpty { unexplained = true }

        // test://com.apple.xcode/<container>/<bundle>
        var container: String?
        if let url = node["nodeIdentifierURL"] as? String {
            let parts = url.replacingOccurrences(of: "test://", with: "").split(separator: "/")
            if parts.count >= 3 { container = String(parts[parts.count - 2]) }
        }

        // A bundle whose every test skipped itself reports "Skipped": nothing failed, so it passes.
        return BundleResult(
            containerName: container,
            name: name,
            passed: ["Passed", "Expected Failure", "Skipped"].contains(result) && failed.isEmpty && !unexplained,
            testCount: count,
            durationSeconds: duration,
            flakyTests: flaky,
            failedTests: failed,
            failedTestIdentifiers: failedIDs,
            passedTestIdentifiers: passedIDs,
            skippedTestIdentifiers: skippedIDs,
            unexplainedFailure: unexplained
        )
    }
}
