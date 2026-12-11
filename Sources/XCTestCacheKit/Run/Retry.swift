import Foundation

/// Retries run only the failed tests, each attempt in a new `xcodebuild` and so a new test process.
///
/// xcodebuild's own retry (`-retry-tests-on-failure`) can't do that. Swift Testing repeats the
/// whole run inside one process, passing tests too, even with `-test-repetition-relaunch-enabled`.
/// In that second pass swift-snapshot-testing, which numbers assertions per process, looks for
/// `name.2.png`, finds none, and writes one next to every snapshot in the target.
public enum Retry {
    /// A target with failed tests that a retry could clear. A failure with no failed test (a build
    /// failure, or a crash before any test reported) has nothing to rerun, and one no failed test
    /// explains (a crash that stopped other tests running) can't be cleared by rerunning them, so
    /// both stay failed.
    public static func isRetryable(_ result: BundleResult) -> Bool {
        !result.passed && !result.failedTestIdentifiers.isEmpty && !result.unexplainedFailure
    }

    /// `-only-testing` arguments for every retryable failure.
    public static func onlyTestingArguments(_ results: [BundleResult]) -> [String] {
        results.filter(isRetryable).flatMap { $0.failedTestIdentifiers.map { "-only-testing:\($0)" } }
    }

    /// `result` after a retry of its failed tests. A failed test that passed in `retry` becomes
    /// flaky; one that failed again, or didn't run (no result for it), stays failed. The target
    /// passes once no failed test is left. A retry with a failure no test explains (a crash after
    /// the test passed, a failing class tearDown) counts as no retry: its passes can't be trusted.
    public static func merge(_ result: BundleResult, retry: BundleResult?) -> BundleResult {
        guard isRetryable(result), let retry, !retry.unexplainedFailure else { return result }
        let passedNow = Set(retry.passedTestIdentifiers)
        var flaky = result.flakyTests
        var failed: [String] = []
        var failedIDs: [String] = []
        for (name, id) in zip(result.failedTests, result.failedTestIdentifiers) {
            if passedNow.contains(id) {
                flaky.append(name)
            } else {
                failed.append(name)
                failedIDs.append(id)
            }
        }
        return BundleResult(
            containerName: result.containerName,
            name: result.name,
            passed: failedIDs.isEmpty,
            testCount: result.testCount,
            durationSeconds: result.durationSeconds + retry.durationSeconds,
            flakyTests: flaky,
            failedTests: failed,
            failedTestIdentifiers: failedIDs,
            passedTestIdentifiers: result.passedTestIdentifiers + result.failedTestIdentifiers.filter(passedNow.contains),
            skippedTestIdentifiers: result.skippedTestIdentifiers,
            unexplainedFailure: result.unexplainedFailure
        )
    }
}
