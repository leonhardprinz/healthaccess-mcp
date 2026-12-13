import XCTest
@testable import HealthAccess

/// A read that never answers must not hold the sync: `Deadline.run` gives up on it and the caller moves on.
final class DeadlineTests: XCTestCase {
    /// Like a stuck Apple call: it ignores cancellation and never resumes.
    private static func never() async -> Int {
        await withUnsafeContinuation { (_: UnsafeContinuation<Int, Never>) in }
    }

    func testAStuckCallTimesOutAndNamesTheStep() async {
        let started = Date()
        do {
            _ = try await Deadline.run("plan id", seconds: 0.3) { await Self.never() }
            XCTFail("a call that never answers returned")
        } catch let timeout as Deadline.TimedOut {
            XCTAssertEqual(timeout.step, "plan id")
            XCTAssertEqual(timeout.localizedDescription, "plan id gave no answer within 0 s")
        } catch {
            XCTFail("wrong error: \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testAnAnswerInTimeComesThrough() async throws {
        let value = try await Deadline.run("heart rate", seconds: 5) {
            try await Task.sleep(for: .milliseconds(20))
            return 42
        }
        XCTAssertEqual(value, 42)
    }

    func testAnErrorInTimeIsTheCallsOwnError() async {
        struct Locked: Error {}
        do {
            _ = try await Deadline.run("Health check", seconds: 5) { () async throws -> Int in throw Locked() }
            XCTFail("no error")
        } catch {
            XCTAssertTrue(error is Locked)
        }
    }

    func testSeveralStuckCallsInARowEachEndOnTime() async {
        // A sync with three stuck reads in one workout still ends.
        let started = Date()
        for step in ["plan id", "effort", "series"] {
            _ = try? await Deadline.run(step, seconds: 0.2) { await Self.never() }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }
}
