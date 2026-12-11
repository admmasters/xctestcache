import Foundation
import Testing
@testable import XCTestCacheKit

@Suite struct RetryTests {
    func result(
        _ name: String = "FeatureTests", passed: Bool, failed: [String] = [], passedTests: [String] = [],
        flaky: [String] = [], duration: Double = 1
    ) -> BundleResult {
        BundleResult(
            containerName: "Feature", name: name, passed: passed, testCount: failed.count + passedTests.count,
            durationSeconds: duration, flakyTests: flaky,
            failedTests: failed.map { "Suite/\($0)" }, failedTestIdentifiers: failed.map { "\(name)/Suite/\($0)" },
            passedTestIdentifiers: passedTests.map { "\(name)/Suite/\($0)" }, skippedTestIdentifiers: []
        )
    }

    @Test func retriesOnlyTheFailedTests() {
        let results = [
            result(passed: false, failed: ["a()", "b()"], passedTests: ["c()"]),
            result("CoreTests", passed: true, passedTests: ["d()"]),
        ]
        #expect(Retry.onlyTestingArguments(results) == [
            "-only-testing:FeatureTests/Suite/a()", "-only-testing:FeatureTests/Suite/b()",
        ])
    }

    @Test func aFailureWithNoFailedTestIsNotRetried() {
        let crashed = result(passed: false)
        #expect(!Retry.isRetryable(crashed))
        #expect(Retry.onlyTestingArguments([crashed]).isEmpty)
        #expect(Retry.merge(crashed, retry: result(passed: true, passedTests: ["a()"])) == crashed)
    }

    @Test func passOnRetryMakesTheTargetPassAndTheTestFlaky() {
        let first = result(passed: false, failed: ["a()"], passedTests: ["c()"], duration: 5)
        let merged = Retry.merge(first, retry: result(passed: true, passedTests: ["a()"], duration: 2))
        #expect(merged.passed)
        #expect(merged.flakyTests == ["Suite/a()"])
        #expect(merged.failedTests.isEmpty && merged.failedTestIdentifiers.isEmpty)
        #expect(merged.testCount == 2)
        #expect(merged.durationSeconds == 7)
    }

    @Test func failingAgainKeepsTheTargetFailed() {
        let first = result(passed: false, failed: ["a()", "b()"])
        let merged = Retry.merge(first, retry: result(passed: false, failed: ["b()"], passedTests: ["a()"]))
        #expect(!merged.passed)
        #expect(merged.flakyTests == ["Suite/a()"])
        #expect(merged.failedTests == ["Suite/b()"])
        #expect(merged.failedTestIdentifiers == ["FeatureTests/Suite/b()"])
    }

    /// A crash that stopped other tests running isn't cleared by the crashed test passing alone.
    @Test func anUnexplainedFailureIsNotRetriedOrCleared() {
        var crashed = result(passed: false, failed: ["a()"], passedTests: ["c()"])
        crashed.unexplainedFailure = true
        #expect(!Retry.isRetryable(crashed))
        #expect(Retry.onlyTestingArguments([crashed]).isEmpty)
        #expect(!Retry.merge(crashed, retry: result(passed: true, passedTests: ["a()"])).passed)
    }

    /// The retried test passed, but the retry run then crashed or failed outside any test.
    @Test func aRetryWithAnUnexplainedFailureClearsNothing() {
        let first = result(passed: false, failed: ["a()"], passedTests: ["c()"])
        var retry = result(passed: false, passedTests: ["a()"])
        retry.unexplainedFailure = true
        let merged = Retry.merge(first, retry: retry)
        #expect(merged == first && !merged.passed && Retry.isRetryable(merged))
    }

    /// A retry that didn't run a test (build failure, or no result bundle) must not count as a pass.
    @Test func aTestTheRetryDidNotRunStaysFailed() {
        let first = result(passed: false, failed: ["a()"])
        #expect(Retry.merge(first, retry: nil) == first)
        #expect(!Retry.merge(first, retry: result(passed: true, passedTests: ["other()"])).passed)
    }
}
