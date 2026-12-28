import Foundation

/// Read state of the optional personal reminder note shown on Flint's blocked shield screen.
/// Distinguishes an absent default note from unreadable or corrupt App Group storage so
/// Settings can surface storage failures honestly without altering enforcement.
public enum FlintShieldReminderNoteReadState: Equatable, Sendable {
    /// Storage is readable and no custom note is saved (default reminder applies).
    case defaultNote
    /// Storage is readable and holds a validated custom note (`1...70` graphemes, `<= 512` UTF-8 bytes).
    case custom(String)
    /// App Group storage is unavailable or the persisted payload is corrupt/oversized.
    case unavailable

    public var customNote: String? {
        if case let .custom(note) = self { return note }
        return nil
    }
}

/// Outcome of saving an optional blocked-screen reminder note from the host app.
public enum FlintShieldReminderNoteSaveResult: Equatable, Sendable {
    case saved(String)
    case clearedToDefault
    case unavailable
}

/// Pure, deterministic sanitization and budget constants for the opt-in personal reminder note
/// shown on `ShieldConfigurationExtension` (`foqos#188`).
///
/// Privacy & safety invariants:
/// - Never logs raw or sanitized note text.
/// - Strips line breaks, control characters, and Unicode bidi overrides so pasted input cannot
///   corrupt rule-name or deadline rendering.
/// - Enforces both a 70-grapheme display cap and a 512-byte UTF-8 defensive ceiling.
public enum FlintShieldReminderNote {
    public static let storageKey = "flint.shieldReminderNote.v1"
    public static let maxCharacters = 70
    public static let maxUTF8Bytes = 512
    public static let maxCombinedSubtitleCharacters = 90
    public static let defaultReminderText = "Notice the reach, then let it pass."

    public struct SanitizedInput: Equatable, Sendable {
        public let text: String?
        public let wasClipped: Bool

        public init(text: String?, wasClipped: Bool) {
            self.text = text
            self.wasClipped = wasClipped
        }
    }

    /// Sanitizes raw input identically on host save and extension read.
    /// Returns `nil` for blank/whitespace-only/control-only input or payloads exceeding
    /// `maxUTF8Bytes` (`512` bytes) after 70-grapheme truncation.
    public static func sanitize(_ raw: String) -> String? {
        sanitizeWithMetadata(raw).text
    }

    /// Runs the full sanitization pipeline and reports whether grapheme truncation occurred.
    public static func sanitizeWithMetadata(_ raw: String) -> SanitizedInput {
        var filtered = String.UnicodeScalarView()
        filtered.reserveCapacity(min(raw.unicodeScalars.count, maxUTF8Bytes))

        for scalar in raw.unicodeScalars {
            if isLineBreakOrTab(scalar) {
                filtered.append(" ")
            } else if isStrippedControlOrBidi(scalar) {
                continue
            } else {
                filtered.append(scalar)
            }
        }

        // Collapse consecutive whitespace (including non-ASCII spaces) into a single ASCII space
        // and trim leading/trailing whitespace.
        var collapsed = ""
        collapsed.reserveCapacity(min(filtered.count, maxCharacters + 4))
        var pendingSpace = false
        for ch in String(filtered) {
            if isWhitespaceCharacter(ch) {
                if !collapsed.isEmpty {
                    pendingSpace = true
                }
            } else {
                if pendingSpace {
                    collapsed.append(" ")
                    pendingSpace = false
                }
                collapsed.append(ch)
            }
        }

        guard !collapsed.isEmpty else {
            return SanitizedInput(text: nil, wasClipped: false)
        }

        let wasClipped = collapsed.count > maxCharacters
        var bounded = wasClipped ? String(collapsed.prefix(maxCharacters)) : collapsed
        while bounded.last == " " {
            bounded.removeLast()
        }

        guard !bounded.isEmpty, bounded.utf8.count <= maxUTF8Bytes else {
            return SanitizedInput(text: nil, wasClipped: wasClipped)
        }
        return SanitizedInput(text: bounded, wasClipped: wasClipped)
    }

    /// Live-editing normalizer for the host Settings text field: replaces line breaks/tabs with
    /// spaces, strips control and bidi characters, collapses consecutive spaces, trims leading
    /// whitespace, preserves a single trailing space while the person types between words, and
    /// clamps to `maxCharacters` grapheme clusters.
    public static func normalizeLiveDraft(_ raw: String) -> (text: String, wasClipped: Bool) {
        var filtered = String.UnicodeScalarView()
        filtered.reserveCapacity(min(raw.unicodeScalars.count, maxUTF8Bytes))

        for scalar in raw.unicodeScalars {
            if isLineBreakOrTab(scalar) {
                filtered.append(" ")
            } else if isStrippedControlOrBidi(scalar) {
                continue
            } else {
                filtered.append(scalar)
            }
        }

        var collapsed = ""
        collapsed.reserveCapacity(min(filtered.count, maxCharacters + 4))
        var lastWasSpace = false
        for ch in String(filtered) {
            if isWhitespaceCharacter(ch) {
                if !collapsed.isEmpty && !lastWasSpace {
                    collapsed.append(" ")
                    lastWasSpace = true
                }
            } else {
                collapsed.append(ch)
                lastWasSpace = false
            }
        }

        let wasClipped = collapsed.count > maxCharacters
        var bounded = wasClipped ? String(collapsed.prefix(maxCharacters)) : collapsed
        if bounded.utf8.count > maxUTF8Bytes {
            while !bounded.isEmpty && bounded.utf8.count > maxUTF8Bytes {
                bounded.removeLast()
            }
            return (bounded, true)
        }
        return (bounded, wasClipped)
    }

    private static func isLineBreakOrTab(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0085, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }

    private static func isStrippedControlOrBidi(_ scalar: Unicode.Scalar) -> Bool {
        // Use Unicode General Category `.control` (Cc) rather than Foundation's
        // `CharacterSet.controlCharacters` (which includes Cf format scalars like U+200D ZWJ
        // and would split multi-scalar emoji such as "👩‍💻").
        if scalar.properties.generalCategory == .control {
            return true
        }
        switch scalar.value {
        case 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C:
            return true
        default:
            return false
        }
    }

    private static func isWhitespaceCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}

/// Isolated App Group `UserDefaults` store for the opt-in personal blocked-screen reminder note.
///
/// Uses only `"flint.shieldReminderNote.v1"` in `UserDefaults.flintGroup` (never
/// `UserDefaults.standard` and never any enforcement ledger, rule store, or cross-process lock).
/// `loadNote()` is strictly non-mutating with zero file I/O and zero JSON decoding so it stays
/// safely inside `ShieldConfigurationExtension`'s tight memory ceiling.
public final class FlintShieldReminderNoteStore {
    public static let storageKey = FlintShieldReminderNote.storageKey
    public static let shared = FlintShieldReminderNoteStore()

    private let defaultsProvider: () -> UserDefaults?

    public init(defaults: @escaping () -> UserDefaults? = { .flintGroup }) {
        self.defaultsProvider = defaults
    }

    /// Fast, non-mutating read path for `ShieldConfigurationExtension`.
    /// Returns `nil` when absent, unavailable, non-`String`, oversized (`> 512` UTF-8 bytes),
    /// or blank after sanitization. Never writes or migrates storage.
    public func loadNote() -> String? {
        guard let defaults = defaultsProvider(),
              let raw = defaults.object(forKey: Self.storageKey) as? String,
              raw.utf8.count <= FlintShieldReminderNote.maxUTF8Bytes else {
            return nil
        }
        return FlintShieldReminderNote.sanitize(raw)
    }

    /// Host-app read path that distinguishes default absence from unreadable/corrupt storage.
    public func readState() -> FlintShieldReminderNoteReadState {
        guard let defaults = defaultsProvider() else {
            return .unavailable
        }
        guard let rawObject = defaults.object(forKey: Self.storageKey) else {
            return .defaultNote
        }
        guard let rawString = rawObject as? String,
              rawString.utf8.count <= FlintShieldReminderNote.maxUTF8Bytes else {
            return .unavailable
        }
        guard let sanitized = FlintShieldReminderNote.sanitize(rawString) else {
            return .defaultNote
        }
        return .custom(sanitized)
    }

    /// Whether the underlying App Group suite is currently reachable for writes/resets.
    public var isStorageReachable: Bool {
        defaultsProvider() != nil
    }

    /// Host-app write path. Sanitizes before writing; blank input deletes the key cleanly.
    @discardableResult
    public func save(_ raw: String) -> FlintShieldReminderNoteSaveResult {
        guard let defaults = defaultsProvider() else {
            return .unavailable
        }
        guard let sanitized = FlintShieldReminderNote.sanitize(raw) else {
            defaults.removeObject(forKey: Self.storageKey)
            return .clearedToDefault
        }
        defaults.set(sanitized, forKey: Self.storageKey)
        return .saved(sanitized)
    }

    /// Removes `"flint.shieldReminderNote.v1"` (including any corrupt payload) from App Group storage.
    @discardableResult
    public func clear() -> Bool {
        guard let defaults = defaultsProvider() else {
            return false
        }
        defaults.removeObject(forKey: Self.storageKey)
        return true
    }
}
