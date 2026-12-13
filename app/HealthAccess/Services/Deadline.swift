import Foundation

/// Runs one step with a time limit. Apple's calls can wait forever: on a swim the Watch saved after its battery ran out,
/// one read for that workout never answered, and the sync showed "Syncing" until the app was killed, and again after
/// each launch. A task group would wait for the stuck call as well, so the step runs in a task of its own and the caller
/// moves on when the time is up. The stuck call is left behind; while it waits it costs nothing.
enum Deadline {
    struct TimedOut: LocalizedError, Sendable {
        let step: String
        let seconds: Double
        var errorDescription: String? { "\(step) gave no answer within \(Int(seconds)) s" }
    }

    static func run<T: Sendable>(_ step: String, seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let gate = Gate()
        return try await withCheckedThrowingContinuation { continuation in
            let worker = Task {
                do {
                    let value = try await work()
                    if gate.claim() { continuation.resume(returning: value) }
                } catch {
                    if gate.claim() { continuation.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if gate.claim() {
                    worker.cancel()
                    continuation.resume(throwing: TimedOut(step: step, seconds: seconds))
                }
            }
        }
    }

    /// The first of the two tasks to claim it resumes the continuation; the other one finds it taken.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }
    }
}
