import XCTest
@testable import HealthAccess

/// Two drives at once, through the app's own connect code. Needs `scripts/webdav-test-server.sh start` (port 8765)
/// and `scripts/cloud-test-server.py` (see there), or it is skipped.
@MainActor
final class TwoDrivesTests: XCTestCase {
    private var model: AppModel { AppModel.shared }
    private let s3 = ["bucket": "test-bucket", "accessKey": "testkey", "secretKey": "testsecret", "prefix": "health-access", "endpoint": "http://127.0.0.1:8767"]
    private let dav = ["address": "http://127.0.0.1:8765/files", "user": "anna", "password": "test-password"]

    private func up(_ port: Int) async -> Bool {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        request.timeoutInterval = 2
        return (try? await URLSession.shared.data(for: request)) != nil
    }

    override func setUp() async throws {
        for port in [8765, 8767, 8768] { let there = await up(port); try XCTSkipUnless(there, "no test server on \(port)") }
        for kind in CloudKind.allCases { model.cloud.disconnect(kind) }
        for kind in CloudKind.allCases { model.stopCloud(kind) }
        model.keepFolderHereForCloud()
        let days = try XCTUnwrap(model.folder).root.appendingPathComponent("days")
        try FileManager.default.createDirectory(at: days, withIntermediateDirectories: true)
        for i in 1...120 { try Data("{\"synthetic\":\(i)}".utf8).write(to: days.appendingPathComponent("synthetic-\(i).json")) }
    }

    override func tearDown() async throws {
        for kind in [CloudKind.s3, .webdav] { model.cloud.disconnect(kind) }
        for kind in CloudKind.allCases { model.stopCloud(kind) }
    }

    /// What the sheet does when the user taps Connect. Returns the text it would show.
    @discardableResult
    private func connect(_ kind: CloudKind, _ fields: [String: String]) async throws -> String? {
        model.requestCloudConnect(kind, fields: fields)
        let confirmation = try XCTUnwrap(model.confirmation)
        let problem = await confirmation.attempt()
        model.confirmation = nil
        return problem
    }

    private func eventually(_ seconds: Double, _ what: String, _ check: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if check() { return }; try? await Task.sleep(for: .milliseconds(50)) }
        XCTFail("not within \(seconds) s: \(what)")
    }

    func testASecondDriveStartsWhileTheFirstStillUploads() async throws {
        try await connect(.s3, s3)
        await eventually(5, "S3 uploads") { (self.model.cloud.state(.s3).progress?.done ?? 0) > 2 }
        try await connect(.webdav, dav)
        XCTAssertTrue(model.cloud.state(.s3).connected, "the first drive must stay connected")
        XCTAssertTrue(model.cloud.state(.webdav).connected, "\(String(describing: model.results["cloud:webdav"]))")
        XCTAssertTrue(model.cloud.state(.s3).busy, "the slow drive is still at it")
        await eventually(4, "WebDAV uploads next to S3") { (self.model.cloud.state(.webdav).progress?.done ?? 0) > 0 || self.model.cloud.state(.webdav).files > 0 }
        await eventually(40, "both have every file") { self.model.cloud.state(.s3).files >= 120 && self.model.cloud.state(.webdav).files >= 120 }
    }

    func testASilentServerIsReportedWithinSecondsAndStoresNothing() async throws {
        let start = Date()
        let problem = try await connect(.webdav, ["address": "http://127.0.0.1:8766/x", "user": "anna", "password": "p"])
        XCTAssertLessThan(Date().timeIntervalSince(start), CloudCheck.timeout + 5)
        XCTAssertTrue(problem?.contains("127.0.0.1 did not answer on port 8766 within 15 seconds") == true, problem ?? "nil")
        XCTAssertFalse(model.cloud.state(.webdav).connected)
        XCTAssertNil(CloudKeychain.load(.webdav))
    }

    func testCancelStopsTheCheckAtOnce() async throws {
        model.requestCloudConnect(.webdav, fields: ["address": "http://127.0.0.1:8766/x", "user": "anna", "password": "p"])
        let confirmation = try XCTUnwrap(model.confirmation)
        XCTAssertTrue(confirmation.canStop)
        let task = Task { await confirmation.attempt() }
        try await Task.sleep(for: .seconds(1))
        let start = Date()
        task.cancel()
        let problem = await task.value
        model.confirmation = nil
        XCTAssertNil(problem)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertFalse(model.cloud.state(.webdav).connected)
        XCTAssertNil(CloudKeychain.load(.webdav))
    }

    func testEveryMistakeHasItsOwnSentence() async throws {
        func problem(_ address: String, _ password: String = "p", user: String = "anna") async throws -> String {
            let text = try await connect(.webdav, ["address": address, "user": user, "password": password])
            XCTAssertFalse(model.cloud.state(.webdav).connected, address)
            return text ?? "connected"
        }
        let cases = [("http://127.0.0.1:8768/401", "did not accept that user name and password"),
                     ("http://127.0.0.1:8768/403/files", "does not allow this user name to open that folder"),
                     ("http://127.0.0.1:8768/404/files", "the folder /404/files is not there"),
                     ("http://127.0.0.1:8768/405", "not as a WebDAV server"),
                     ("http://127.0.0.1:8768/500", "has a problem of its own (error 500)"),
                     ("http://127.0.0.1:8768/html", "not as a WebDAV server"),
                     ("http://127.0.0.1:8768/readonly", "not write into it"),
                     ("http://127.0.0.1:8769/x", "refused the connection on port 8769"),
                     ("https://127.0.0.1:8768/ok", "did not answer with https on port 8768"),
                     ("https://no-such-server.invalid/dav", "No server is known as no-such-server.invalid")]
        for (address, expected) in cases {
            let text = try await problem(address)
            XCTAssertTrue(text.contains(expected), "\(address): \(text)")
        }
        let wrong = try await problem("http://127.0.0.1:8765/files", "wrong")
        XCTAssertTrue(wrong.contains("did not accept"), wrong)
        let missing = try await problem("http://127.0.0.1:8765/nothing-here", "test-password")
        XCTAssertTrue(missing.contains("/nothing-here is not there"), missing)
        XCTAssertTrue(CloudCheck.reachHint("pi.tail1234.ts.net").contains("Tailscale"))
        XCTAssertTrue(CloudCheck.reachHint("100.101.2.3").contains("Tailscale"))
        XCTAssertTrue(CloudCheck.reachHint("nas.local").contains("Wi-Fi"))
    }

    func testAServerThatGoesSilentDoesNotHoldUpTheOther() async throws {
        try await connect(.webdav, dav)
        await eventually(20, "WebDAV has every file") { self.model.cloud.state(.webdav).files >= 120 && !self.model.cloud.state(.webdav).busy }
        // The storage it was connected to stops answering. Same keychain entry, dead address.
        try await connect(.s3, s3)
        model.stopCloud(.s3)
        model.cloud.disconnect(.s3)
        var dead = s3
        dead["endpoint"] = "http://127.0.0.1:8766"
        CloudKeychain.save(try CloudSecrets.encode(dead), for: .s3)
        model.cloud.pretendConnectedForTests(.s3)
        let days = try XCTUnwrap(model.folder).root.appendingPathComponent("days")
        try Data("{\"synthetic\":\"new\"}".utf8).write(to: days.appendingPathComponent("synthetic-new-\(UUID().uuidString).json"))
        let before = model.cloud.state(.webdav).files
        model.kickCloud()
        await eventually(5, "the living drive has the new file") { self.model.cloud.state(.webdav).files > before }
        XCTAssertTrue(model.cloud.state(.s3).busy, "the dead one is still waiting: \(model.cloud.state(.s3)) \(String(describing: CloudSecrets.load(.s3)?["endpoint"]))")
    }

    func testBothStayConnectedAfterARestart() async throws {
        try await connect(.webdav, dav)
        try await connect(.s3, s3)
        let again = CloudCenter()
        XCTAssertEqual(Set(again.connected.filter { $0 == .webdav || $0 == .s3 }), [.webdav, .s3])
    }
}
