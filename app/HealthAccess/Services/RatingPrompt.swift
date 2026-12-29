import Foundation

/// When the app asks iOS for its own rating prompt. Not before somebody has put a second plan on the Watch, at most
/// once in four months, and never over the ten seconds of Undo. iOS shows it at most three times a year on its own count,
/// and never to people who switched such prompts off. The app has no prompt of its own and does not know the answer.
enum RatingPrompt {
    static let plansNeeded = 2
    static let pause: TimeInterval = 120 * 86400
    /// After Put on Watch: the ten seconds of Undo and a moment more.
    static let delay: Duration = .seconds(11)

    static func due(plansOnWatch: Int, askedAt: Date?, now: Date = Date()) -> Bool {
        guard plansOnWatch >= plansNeeded else { return false }
        return askedAt.map { now.timeIntervalSince($0) >= pause } ?? true
    }
}
