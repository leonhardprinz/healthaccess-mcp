import Foundation

/// Words for Health values that come as numbers. Swift prints Apple's own enums as `HKStateOfMindLabel(rawValue: 17)`,
/// which is what day files carried for moods, assessments and audiograms before 1.1.7. The lists follow the order of
/// Apple's headers; a value Apple adds later is written as `value_<n>`.
enum HealthWords {
    static let valence = ["very_unpleasant", "unpleasant", "slightly_unpleasant", "neutral", "slightly_pleasant", "pleasant", "very_pleasant"]

    static let moodLabel = [
        "amazed", "amused", "angry", "anxious", "ashamed", "brave", "calm", "content", "disappointed", "discouraged",
        "disgusted", "embarrassed", "excited", "frustrated", "grateful", "guilty", "happy", "hopeless", "irritated", "jealous",
        "joyful", "lonely", "passionate", "peaceful", "proud", "relieved", "sad", "scared", "stressed", "surprised",
        "worried", "annoyed", "confident", "drained", "hopeful", "indifferent", "overwhelmed", "satisfied",
    ]

    static let moodAssociation = [
        "community", "current_events", "dating", "education", "family", "fitness", "friends", "health", "hobbies", "identity",
        "money", "partner", "self_care", "spirituality", "tasks", "travel", "work", "weather",
    ]

    static let gad7Risk = ["none_to_minimal", "mild", "moderate", "severe"]
    static let phq9Risk = ["none_to_minimal", "mild", "moderate", "moderately_severe", "severe"]

    static let doseStatus = ["not_interacted", "notification_not_sent", "snoozed", "taken", "skipped", "not_logged"]
    static let doseSchedule = ["as_needed", "scheduled"]

    /// `first` is the raw value of the list's first word: 1 for all of the above, 0 for the audiogram's ear and conduction.
    static func word(_ raw: Int, _ words: [String], first: Int = 1) -> String {
        words.indices.contains(raw - first) ? words[raw - first] : "value_\(raw)"
    }
}
