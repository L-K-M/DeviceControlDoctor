import DoctorCore
import XCTest
@testable import DeviceControlDoctor

/// What makes the store report a new identity and drop the recorded test.
@MainActor final class DoctorStoreTests: XCTestCase {
    /// Answers for `codesign` and `tccutil`. Nothing is run, and nothing is reset.
    private final class Tools: CommandRunning, @unchecked Sendable {
        var team = "TEAM000001"
        var displayTimesOut = false
        func run(_ executable: String, _ arguments: [String]) async -> CommandResult {
            switch (executable, arguments.first) {
            case ("/usr/bin/codesign", "--display"):
                if displayTimesOut { return CommandResult(output: "", exitCode: 15, timedOut: true) }
                return CommandResult(output: "Identifier=com.example.App\nTeamIdentifier=\(team)", exitCode: 0)
            case ("/usr/bin/codesign", _): return CommandResult(output: "", exitCode: 0)
            case ("/usr/bin/tccutil", "reset"): return CommandResult(output: "tccutil: Failed to reset", exitCode: 77)
            default: return CommandResult(output: "usage: tccutil reset SERVICE [BUNDLE_ID]", exitCode: 64)
            }
        }
    }

    private let tools = Tools()
    private var folder: URL!
    private var bundle: URL!
    private var store: DoctorStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        bundle = folder.appendingPathComponent("Example.app")
        let contents = bundle.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.App", "CFBundleName": "Example", "CFBundleShortVersionString": "1.0"], format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        store = DoctorStore(storageURL: folder.appendingPathComponent("watchlist.json"), runner: tools)
        try await finishCheck()   // the store begins with a check of the empty list
        store.addApps([try XCTUnwrap(AppCatalog.app(at: bundle))])
        try await finishCheck()
        store.recordTest(appID: store.apps[0].id, outcome: .passed, note: "")
        XCTAssertEqual(store.apps[0].identity.teamIdentifier, "TEAM000001")
    }

    override func tearDown() async throws {
        store = nil
        try FileManager.default.removeItem(at: folder)
    }

    private func finishCheck() async throws {
        for _ in 0..<1000 where store.isChecking { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(store.isChecking)
    }

    private func check() async throws {
        store.refresh()
        try await finishCheck()
    }

    func testANewSignatureIsNoticedAlsoAfterTheAppWasMissing() async throws {
        let elsewhere = folder.appendingPathComponent("Elsewhere.app")
        try FileManager.default.moveItem(at: bundle, to: elsewhere)
        try await check()
        XCTAssertEqual(store.apps[0].identity, AppIdentity())
        XCTAssertNil(store.apps[0].identityChangedAt)

        try FileManager.default.moveItem(at: elsewhere, to: bundle)
        tools.team = "TEAM000002"
        try await check()
        XCTAssertNotNil(store.apps[0].identityChangedAt)
    }

    func testTheSameSignatureAfterTheAppWasMissingIsNoChange() async throws {
        let elsewhere = folder.appendingPathComponent("Elsewhere.app")
        try FileManager.default.moveItem(at: bundle, to: elsewhere)
        try await check()
        try FileManager.default.moveItem(at: elsewhere, to: bundle)
        try await check()
        XCTAssertNil(store.apps[0].identityChangedAt)
        XCTAssertEqual(store.apps[0].identity.teamIdentifier, "TEAM000001")
    }

    func testASignatureCheckThatTimesOutIsNoChange() async throws {
        tools.displayTimesOut = true
        try await check()
        XCTAssertEqual(store.apps[0].identity.signatureDetail, "Signature check timed out")
        XCTAssertNil(store.apps[0].identityChangedAt)
        XCTAssertEqual(store.apps[0].functionalTest?.outcome, .passed)

        tools.displayTimesOut = false
        try await check()
        XCTAssertNil(store.apps[0].identityChangedAt)
        XCTAssertEqual(store.apps[0].functionalTest?.outcome, .passed)
    }

    func testAResetThatFailsKeepsTheRecordedTest() async throws {
        let done = await store.reset(appID: store.apps[0].id, services: [.accessibility], quitFirst: false, reopen: false)
        try await finishCheck()
        XCTAssertFalse(done)
        XCTAssertEqual(store.apps[0].functionalTest?.outcome, .passed)
    }
}
