import Foundation
import Testing
@testable import XCTestCacheKit

/// A UI test target split by two plans: Pay selects PayUITests, Login selects one method of
/// LoginUITests. SettingsUITests is in no plan, so it's in the remainder.
@Suite struct TestGroupsTests {
    let root: URL
    let target = Target(
        id: TargetID(container: "App.xcodeproj", name: "AppUITests"), kind: .uiTests,
        owned: [.directory("UITests")]
    )

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("xctestcache-groups-\(UUID().uuidString)")
        try write("UITests/Pay/PayUITests.swift", "final class PayUITests: XCTestCase {}")
        try write("UITests/Login/LoginUITests.swift", "@MainActor\nclass LoginUITests: BaseUITest {}")
        try write("UITests/SettingsUITests.swift", "class SettingsUITests: XCTestCase {}")
        try write("UITests/Shared/Helpers.swift", "extension XCUIApplication {}")
        try write("Packages/Pay/PayUITests.xctestplan", Self.plan(["PayUITests"]))
        try write("Packages/Login/LoginUITests.xctestplan", Self.plan(["LoginUITests/testSignIn()"]))
        try write("Packages/Other/Unrelated.xctestplan", Self.plan(["X"], target: "OtherTests"))
        try write("Packages/Skips/Skips.xctestplan", Self.plan(skipped: ["PayUITests"]))
    }

    static func plan(
        _ selected: [String] = [], skipped: [String] = [], target: String = "AppUITests",
        container: String = "container:App.xcodeproj"
    ) -> String {
        var entry: [String: Any] = ["target": ["name": target, "containerPath": container]]
        if !selected.isEmpty { entry["selectedTests"] = selected }
        if !skipped.isEmpty { entry["skippedTests"] = skipped }
        let data = try! JSONSerialization.data(withJSONObject: ["testTargets": [entry]])
        return String(decoding: data, as: UTF8.self)
    }

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func repoFiles() -> [String] {
        let paths = RepoPaths(root: root)
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        return enumerator.compactMap { ($0 as? URL).map { paths.relative($0.path) } }
            .filter { !$0.hasSuffix("/") && $0.contains(".") }
    }

    func groups() -> [TestGroup] {
        let paths = RepoPaths(root: root)
        let hasher = TargetHasher(graph: TargetGraph(targets: [target]), paths: paths, pins: [:])
        return TestGroups.load(
            target: target, planGlobs: [Glob("Packages/**/*UITests.xctestplan"), Glob("Packages/**/Skips.xctestplan")],
            repoFiles: repoFiles(), targetFiles: hasher.ownedFiles(target.id), paths: paths
        )
    }

    func keys() -> [String: String] {
        let groups = groups()
        let hasher = TargetHasher(graph: TargetGraph(targets: [target]), paths: RepoPaths(root: root), pins: [:])
        let claimed = Set(groups.flatMap(\.files))
        return Dictionary(uniqueKeysWithValues: groups.map {
            ($0.name, hasher.key(target.id, group: $0, claimed: claimed, context: "ctx"))
        })
    }

    @Test func onePlanGroupPerSelectingPlanPlusTheRemainder() {
        let groups = groups()
        #expect(groups.map(\.name) == ["LoginUITests", "PayUITests", "other"])
        // Login selects one method, so LoginUITests' other tests are in the remainder: its file is shared.
        #expect(groups[0].files.isEmpty)
        #expect(groups[1].files == ["UITests/Pay/PayUITests.swift"])
        #expect(groups[2].isRemainder && groups[2].files.isEmpty)
        #expect(Set(groups[2].selections) == ["LoginUITests/testSignIn()", "PayUITests"])
    }

    /// The plans name `container:App.xcodeproj`, so a package's same-named test target isn't split by them.
    @Test func aPlanOnlySplitsTheTargetInItsContainer() throws {
        let paths = RepoPaths(root: root)
        let globs = [Glob("Packages/**/*UITests.xctestplan")]
        let package = Target(id: TargetID(container: "Packages/UI", name: "AppUITests"), kind: .packageTests)
        #expect(TestGroups.load(target: package, planGlobs: globs, repoFiles: repoFiles(), targetFiles: [], paths: paths).isEmpty)
        let nested = Target(id: TargetID(container: "Apps/App.xcodeproj", name: "AppUITests"), kind: .uiTests)
        try write("Apps/Plans/Nested.xctestplan", Self.plan(["PayUITests"], container: "container:../App.xcodeproj"))
        #expect(TestGroups.load(
            target: nested, planGlobs: [Glob("Apps/**/*.xctestplan")], repoFiles: repoFiles(), targetFiles: [], paths: paths
        ).count == 2)
        #expect(TestGroups.load(target: target, planGlobs: globs, repoFiles: repoFiles(), targetFiles: [], paths: paths).count == 3)
    }

    @Test func matchesContainerPathsTheWayXcodeWritesThem() {
        func matches(_ containerPath: String?, _ container: String, plan: String = "Tests/All.xctestplan") -> Bool {
            TestGroups.containerMatches(containerPath, container: container, plan: plan)
        }
        #expect(matches(nil, "Packages/UI"))
        #expect(matches("container:App.xcodeproj", "App.xcodeproj"))
        #expect(matches("container:Examples/Examples.xcodeproj", "Examples/Examples.xcodeproj"))
        #expect(matches("container:App.xcodeproj", "Apps/App.xcodeproj"))
        #expect(matches("container:../App.xcodeproj", "App.xcodeproj"))
        #expect(matches("container:", "Packages/UI") && matches("container:", ""))
        #expect(!matches("container:", "App.xcodeproj"))
        #expect(!matches("container:App.xcodeproj", "Packages/UI"))
        #expect(!matches("container:Packages/UI", "Packages/OtherUI"))
    }

    @Test func noSelectingPlanMeansNoSplit() throws {
        let paths = RepoPaths(root: root)
        let none = TestGroups.load(
            target: target, planGlobs: [Glob("Packages/Other/*.xctestplan"), Glob("Packages/Skips/*.xctestplan")],
            repoFiles: repoFiles(), targetFiles: [], paths: paths
        )
        #expect(none.isEmpty)
    }

    @Test func testsBelongToTheGroupThatSelectsThem() {
        let groups = groups()
        let login = groups[0], pay = groups[1], other = groups[2]
        #expect(pay.contains(identifier: "AppUITests/PayUITests/testPay()"))
        #expect(login.contains(identifier: "AppUITests/LoginUITests/testSignIn()"))
        #expect(!login.contains(identifier: "AppUITests/LoginUITests/testSignOut()"))
        #expect(other.contains(identifier: "AppUITests/LoginUITests/testSignOut()"))
        #expect(other.contains(identifier: "AppUITests/SettingsUITests/testTheme()"))
        #expect(!other.contains(identifier: "AppUITests/PayUITests/testPay()"))
        #expect(!pay.contains(identifier: "AppUITests/PayUITestsExtra/testX()"))
    }

    @Test func editingAGroupsOwnTestRerunsOnlyThatGroup() throws {
        let before = keys()
        try write("UITests/Pay/PayUITests.swift", "final class PayUITests: XCTestCase { func testPay() {} }")
        let after = keys()
        #expect(before["PayUITests"] != after["PayUITests"])
        #expect(before["LoginUITests"] == after["LoginUITests"])
        #expect(before["other"] == after["other"])
    }

    /// LoginUITests/testSignOut() is in the remainder, though the Login plan selects another
    /// method of the same class.
    @Test func editingATestInAPartlySelectedClassRerunsTheRemainder() throws {
        let before = keys()
        try write("UITests/Login/LoginUITests.swift", "@MainActor\nclass LoginUITests: BaseUITest { func testSignOut() {} }")
        let after = keys()
        #expect(before.allSatisfy { after[$0.key] != $0.value })
    }

    @Test func aFileWithTestsOutsideTheGroupStaysShared() throws {
        try write("UITests/Pay/PayUITests.swift", "final class PayUITests: XCTestCase {}\nfinal class RefundUITests: XCTestCase {}")
        #expect(groups()[1].files.isEmpty)
        let before = keys()
        try write("UITests/Pay/PayUITests.swift", "final class PayUITests: XCTestCase {}\nfinal class RefundUITests: XCTestCase { func testRefund() {} }")
        let after = keys()
        #expect(before["other"] != after["other"])
    }

    @Test func aFileWithTopLevelHelpersStaysShared() throws {
        try write("UITests/Pay/PayUITests.swift", "final class PayUITests: XCTestCase {}\n\n@MainActor func payHelper() {}")
        #expect(groups()[1].files.isEmpty)
        try write("UITests/Pay/PayUITests.swift", "final class PayUITests: XCTestCase {}\nextension XCUIApplication {}")
        #expect(groups()[1].files.isEmpty)
    }

    /// RefundUITests (in the remainder) subclasses PayUITests, so it runs PayUITests' setUp and
    /// tests: editing PayUITests.swift must rerun the remainder too.
    @Test func aClassUsedFromAnotherFileStaysShared() throws {
        try write("UITests/RefundUITests.swift", "final class RefundUITests: PayUITests {}")
        #expect(groups()[1].files.isEmpty)
        let before = keys()
        try write("UITests/Pay/PayUITests.swift", "final class PayUITests: XCTestCase { override func setUp() {} }")
        #expect(keys()["other"] != before["other"])
    }

    @Test func aClassUsedFromObjectiveCStaysShared() throws {
        try write("UITests/RefundUITests.m", "@interface RefundUITests : PayUITests\n@end")
        #expect(groups()[1].files.isEmpty)
    }

    @Test func membersAndNestedTypesDoNotStopAClaim() throws {
        try write("UITests/Pay/PayUITests.swift", """
            import XCTest

            @MainActor
            final class PayUITests: XCTestCase {
                class func setUpOnce() {}
                class var name: String { "" }
                private enum Card { case visa }
                func testPay() {}
            }
            """)
        #expect(groups()[1].files == ["UITests/Pay/PayUITests.swift"])
    }

    @Test func editingASharedFileRerunsEveryGroup() throws {
        let before = keys()
        try write("UITests/Shared/Helpers.swift", "extension XCUIApplication { func tapAll() {} }")
        let after = keys()
        #expect(before.allSatisfy { after[$0.key] != $0.value })
    }

    @Test func editingAPlanRerunsThatGroupAndTheRemainder() throws {
        let before = keys()
        try write("Packages/Pay/PayUITests.xctestplan", Self.plan(["PayUITests", "PayUITests/testPay()"]))
        let after = keys()
        #expect(before["PayUITests"] != after["PayUITests"])
        #expect(before["other"] != after["other"])
        #expect(before["LoginUITests"] == after["LoginUITests"])
    }

    /// A plan that takes a class (and its file) from the remainder changes what every group
    /// shares, so every group reruns once. Conservative, and plan edits are rare.
    @Test func aPlanThatClaimsAnotherFileRerunsEveryGroup() throws {
        let before = keys()
        try write("Packages/Pay/PayUITests.xctestplan", Self.plan(["PayUITests", "SettingsUITests"]))
        let after = keys()
        #expect(before.allSatisfy { after[$0.key] != $0.value })
    }

    func bundle(passed: Bool, failed: [String], passedTests: [String], skipped: [String] = []) -> BundleResult {
        BundleResult(
            containerName: "App", name: "AppUITests", passed: passed, testCount: failed.count + passedTests.count,
            durationSeconds: 100, flakyTests: ["PayUITests/testFlaky()"], failedTests: failed,
            failedTestIdentifiers: failed.map { "AppUITests/\($0)" }, passedTestIdentifiers: passedTests.map { "AppUITests/\($0)" },
            skippedTestIdentifiers: skipped.map { "AppUITests/\($0)" }
        )
    }

    @Test func aBundleResultSplitsIntoGroups() throws {
        let groups = groups()
        let result = bundle(
            passed: false, failed: ["SettingsUITests/testTheme()"],
            passedTests: ["PayUITests/testPay()", "PayUITests/testFlaky()", "LoginUITests/testSignIn()"]
        )
        let pay = try #require(TestGroups.slice(result, for: groups[1]))
        #expect(pay.passed && pay.testCount == 2 && pay.flakyTests == ["PayUITests/testFlaky()"])
        #expect(pay.durationSeconds == 50)
        let other = try #require(TestGroups.slice(result, for: groups[2]))
        #expect(!other.passed && other.failedTests == ["SettingsUITests/testTheme()"])
        #expect(TestGroups.slice(result, for: groups[0])?.passed == true)
    }

    /// A crash or build failure isn't any one group's fault, so no group may pass on it.
    @Test func aFailureNoTestExplainsFailsEveryGroup() {
        let crashed = bundle(passed: false, failed: [], passedTests: ["PayUITests/testPay()"])
        #expect(groups().allSatisfy { TestGroups.slice(crashed, for: $0) == nil })
    }

    /// A crash in one group's test may have stopped every group's tests, so none of them passes.
    @Test func anUnexplainedFailureFailsEveryGroup() {
        var crashed = bundle(passed: false, failed: ["SettingsUITests/testTheme()"], passedTests: ["PayUITests/testPay()"])
        crashed.unexplainedFailure = true
        #expect(groups().allSatisfy { TestGroups.slice(crashed, for: $0) == nil })
    }

    @Test func skippedTestsAreCountedApartAndAGroupOfOnlySkippedTestsPasses() throws {
        let result = bundle(
            passed: true, failed: [], passedTests: ["PayUITests/testPay()"],
            skipped: ["PayUITests/testFlaky()", "LoginUITests/testSignIn()"]
        )
        let pay = try #require(TestGroups.slice(result, for: groups()[1]))
        #expect(pay.testCount == 1 && pay.skippedTestIdentifiers == ["AppUITests/PayUITests/testFlaky()"])
        let login = try #require(TestGroups.slice(result, for: groups()[0]))
        #expect(login.passed && login.testCount == 0 && login.skippedTestIdentifiers.count == 1)
    }

    @Test func aGroupWithNoTestsInTheRunHasNoResult() {
        let result = bundle(passed: true, failed: [], passedTests: ["PayUITests/testPay()"])
        #expect(TestGroups.slice(result, for: groups()[0]) == nil)
    }

    @Test func filtersRunOnlyTheGroupsThatChanged() {
        let groups = groups()
        #expect(TestGroups.filterArguments(bundle: "AppUITests", running: [groups[1]], all: groups) == [
            "-only-testing:AppUITests/PayUITests",
        ])
        #expect(TestGroups.filterArguments(bundle: "AppUITests", running: [groups[2]], all: groups) == [
            "-only-testing:AppUITests",
            "-skip-testing:AppUITests/LoginUITests/testSignIn()",
            "-skip-testing:AppUITests/PayUITests",
        ])
        #expect(TestGroups.filterArguments(bundle: "AppUITests", running: [groups[1], groups[2]], all: groups) == [
            "-only-testing:AppUITests", "-skip-testing:AppUITests/LoginUITests/testSignIn()",
        ])
    }

    /// A skip of a cached group's selection must not take out a test a running group needs,
    /// whether the skip is the needed test's class or one of the needed class's methods.
    @Test func skipsNeverCoverATestARunningGroupNeeds() {
        let whole = TestGroup(name: "A", plan: "A.xctestplan", selections: ["LoginTests"])
        let method = TestGroup(name: "B", plan: "B.xctestplan", selections: ["LoginTests/testA()", "PayTests"])
        let other = TestGroup(name: "other", plan: nil, selections: ["LoginTests", "LoginTests/testA()", "PayTests"], isRemainder: true)
        let all = [whole, method, other]

        // B and the remainder run, A is cached: skipping LoginTests would skip B's testA().
        #expect(TestGroups.filterArguments(bundle: "UI", running: [method, other], all: all) == ["-only-testing:UI"])
        // A and the remainder run, B is cached: skipping LoginTests/testA() would skip one of A's tests.
        #expect(TestGroups.filterArguments(bundle: "UI", running: [whole, other], all: all) == [
            "-only-testing:UI", "-skip-testing:UI/PayTests",
        ])
    }

    @Test func parsesUITestGroupsConfig() throws {
        let config = try Config.parse("uiTestGroups:\n  - target: AppUITests\n    plans: [\"Packages/**/*UITests.xctestplan\"]\n")
        #expect(config.uiTestGroups == [Config.TestGroupSplit(target: "AppUITests", plans: ["Packages/**/*UITests.xctestplan"])])
    }
}
