import Foundation

/// Pure local phrase generation, fair normalization, match status, VoiceOver transition gating,
/// and opt-in preference lock for Harder early-stop typing challenges (`foqos#529`).
///
/// Offline, local-first, zero network calls, zero saved transcripts.
public enum FlintTypingChallenge {
    /// Minimum and maximum allowed phrase length for the bundled pool.
    public static let phraseLengthRange = 48...80

    /// Transition-only VoiceOver announcement posted once when input changes from unmatched to matched.
    public static let matchedAnnouncement = "Phrase matched. End session early is now available."

    /// Live match evaluation for `HarderTypingChallengeView`.
    public enum MatchStatus: Equatable, Sendable {
        case empty(totalCharacters: Int)
        case inProgress(remainingCharacters: Int)
        case mismatch
        case matched

        public var isMatched: Bool {
            if case .matched = self { return true }
            return false
        }

        public var message: String {
            switch self {
            case let .empty(total):
                return "0 of \(total) characters"
            case let .inProgress(remaining):
                return remaining == 1 ? "1 character left" : "\(remaining) characters left"
            case .mismatch:
                return "Doesn’t match yet. Check your wording."
            case .matched:
                return "Phrase matched. You can end the session now."
            }
        }
    }

    /// 20 calm, non-judgmental, plain-ASCII local phrases (each 48–80 characters, no contractions,
    /// no numbers, no unusual symbols) so iOS keyboards and iOS Dictation match reliably.
    public static let phrases: [String] = [
        "I am choosing to end this focus session early and step back in.",
        "I can return to my focus block once I finish what needs attention.",
        "Ending early is my choice right now, and I will reset afterward.",
        "I am pausing my focus block on purpose to handle something real.",
        "I want to stop this session now and come back with a clear head.",
        "I have waited through the pause and still choose to end early.",
        "Stopping this block is deliberate, and I know what I am opening.",
        "I will finish what pulled me away and return to quiet focus soon.",
        "I am ending this focus session now because my plan has changed.",
        "Taking this exit is my call, and I can begin a fresh block later.",
        "I waited for the timer and still want to leave this focus session.",
        "I am stepping out of focus on purpose rather than on autopilot.",
        "This early stop is intentional, and I will protect my next block.",
        "I need my apps right now and will start another session afterward.",
        "I am leaving this focus block early with a clear reason in mind.",
        "I waited a moment, checked in with myself, and choose to stop now.",
        "I am closing this focus session early to take care of other work.",
        "My focus block can end here, and I will return when I am ready.",
        "I chose to pause, reflect, and end this Harder focus block early.",
        "I am stopping now by choice and will keep my next block steady."
    ]

    /// Generates a phrase from the local pool using an injectable RNG. When `excluding` is provided
    /// and matches a pool entry, picks from the remaining phrases so repeated attempts stay fresh.
    public static func nextPhrase<R: RandomNumberGenerator>(
        using generator: inout R,
        excluding previous: String? = nil
    ) -> String {
        let candidates: [String]
        if let previous {
            let filtered = phrases.filter { $0 != previous }
            candidates = filtered.isEmpty ? phrases : filtered
        } else {
            candidates = phrases
        }
        let index = Int.random(in: 0..<candidates.count, using: &generator)
        return candidates[index]
    }

    /// Generates a phrase from the local pool using the system RNG.
    public static func nextPhrase(excluding previous: String? = nil) -> String {
        var rng = SystemRandomNumberGenerator()
        return nextPhrase(using: &rng, excluding: previous)
    }

    /// Fairly normalizes user input or target phrases so honest typing and iOS Dictation never
    /// fail due to smart quotes, curly apostrophes, smart dashes, non-breaking spaces, casing, or
    /// extra whitespace, while still requiring every word, letter, and punctuation mark.
    public static func normalize(_ text: String) -> String {
        var mapped = String()
        mapped.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2018, 0x2019: // ‘ ’
                mapped.append("'")
            case 0x201C, 0x201D: // “ ”
                mapped.append("\"")
            case 0x2013, 0x2014: // – —
                mapped.append("-")
            case 0x00A0: // non-breaking space
                mapped.append(" ")
            default:
                mapped.unicodeScalars.append(scalar)
            }
        }
        let collapsed = mapped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.lowercased()
    }

    /// Returns `true` only when `input` matches `target` after fair normalization and `target` is non-empty.
    public static func matches(input: String, target: String) -> Bool {
        let normalizedTarget = normalize(target)
        guard !normalizedTarget.isEmpty else { return false }
        return normalize(input) == normalizedTarget
    }

    /// Evaluates live typing progress against `target` without leaking or persisting `input`.
    public static func status(input: String, target: String) -> MatchStatus {
        let normalizedTarget = normalize(target)
        let normalizedInput = normalize(input)
        guard !normalizedTarget.isEmpty else { return .mismatch }
        if normalizedInput.isEmpty {
            return .empty(totalCharacters: normalizedTarget.count)
        }
        if normalizedInput == normalizedTarget {
            return .matched
        }
        if normalizedTarget.hasPrefix(normalizedInput) {
            let remaining = max(1, normalizedTarget.count - normalizedInput.count)
            return .inProgress(remainingCharacters: remaining)
        }
        return .mismatch
    }

    /// Pure transition-only VoiceOver announcement helper: emits `matchedAnnouncement` once on
    /// `false -> true` and returns `nil` on every other state transition or keystroke.
    public static func matchAnnouncement(wasMatched: Bool, isMatched: Bool) -> String? {
        guard !wasMatched && isMatched else { return nil }
        return matchedAnnouncement
    }
}

/// Stateful transition gate ensuring VoiceOver announces a phrase match once on `false -> true`
/// without per-keystroke chatter.
public struct FlintTypingChallengeAnnouncementGate: Equatable, Sendable {
    public private(set) var wasMatched = false

    public init() {}

    public mutating func update(isMatched: Bool) -> String? {
        let message = FlintTypingChallenge.matchAnnouncement(wasMatched: wasMatched, isMatched: isMatched)
        wasMatched = isMatched
        return message
    }

    public mutating func reset() {
        wasMatched = false
    }
}

/// Local opt-in preference and mid-session anti-bypass disable lock for Harder early-stop typing checks.
public enum FlintTypingChallengePreference {
    public static let key = "flint.harderTypingChallenge.enabled"

    /// Opt-in, off by default (`false`).
    public static var isEnabled: Bool {
        isEnabled(in: .standard)
    }

    public static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: key)
    }

    public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: key)
    }

    /// Mid-session anti-bypass lock: turning the preference OFF is disallowed while an active
    /// Harder session has frozen `typingChallenge == true`. Idle, Easy, Hardcore, or Harder
    /// sessions without `typingChallenge` always allow disabling.
    public static func canDisable(activeSession: FlintActiveSession?) -> Bool {
        guard let activeSession else { return true }
        return !activeSession.requiresTypingChallenge
    }

    /// Updates the preference while enforcing the mid-session disable lock. Turning ON for future
    /// sessions is always allowed; turning OFF while locked returns `false` without mutating storage.
    @discardableResult
    public static func setEnabled(
        _ enabled: Bool,
        activeSession: FlintActiveSession?,
        in defaults: UserDefaults = .standard
    ) -> Bool {
        if !enabled && !canDisable(activeSession: activeSession) {
            return false
        }
        defaults.set(enabled, forKey: key)
        return true
    }
}
