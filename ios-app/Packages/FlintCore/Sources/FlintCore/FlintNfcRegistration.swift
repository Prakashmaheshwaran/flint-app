//
//  FlintNfcRegistration.swift
//  Flint NFC — S2 registration record, registry store, target resolver, trigger coordinator
//  (iOS/Swift production port)
//
//  Ports the decisions from `nfc-contract/swift-conformance/Sources/FlintNfcContract/Contract.swift`
//  (registry + resolver + debounce + typed outcomes) and the behaviour from
//  `android-app/core/core-nfc/src/main/kotlin/com/flint/peakfocus/core/nfc/`
//  (NfcTagRegistration, NfcTagRegistry, NfcTargetResolver, NfcTriggerCoordinator,
//  NfcTriggerOutcome, NfcStartResult, NfcAvailability, NfcCapability, NfcReaderLifecycle).
//
//  Storage: App Group UserDefaults suite `group.com.flint.peakfocus` (FlintGroupStore's suite),
//  dot-namespaced key `flint.nfc.tags` — the D-17 iOS spelling of the registry container.
//  Encoding: JSON array of the schema-2 record (D-17 platform placement).

import Foundation

/// Break level a tag may start. HARDCORE is deliberately excluded: it requires explicit
/// confirmation, so it cannot be a tag's default tier (mirrors `NfcBreakLevel` on Android).
public enum FlintNfcBreakLevel: String, Codable, Equatable, Sendable, CaseIterable {
    case easy = "easy"
    case harder = "harder"
}

/// Schema-2 registration record. The token is the identity: it is written on the sticker and is the
/// registry key. It is **not** authentication — a copied sticker carries the same token, and impact
/// is tiered instead (mirrors `NfcTagRegistration`).
public struct FlintNfcRegistration: Codable, Equatable, Sendable {

    public var tokenHex: String
    public var alias: String
    public var targetGroupId: String
    public var durationMinutes: Int
    public var breakLevel: FlintNfcBreakLevel
    public var enabled: Bool
    public var createdAtMs: Int64
    public var uidHintHex: String?
    public var schemaVersion: Int

    public init(tokenHex: String, alias: String, targetGroupId: String, durationMinutes: Int = 25,
                breakLevel: FlintNfcBreakLevel = .easy, enabled: Bool = true, createdAtMs: Int64 = 0,
                uidHintHex: String? = nil, schemaVersion: Int = 2) {
        self.tokenHex = tokenHex
        self.alias = alias
        self.targetGroupId = targetGroupId
        self.durationMinutes = durationMinutes
        self.breakLevel = breakLevel
        self.enabled = enabled
        self.createdAtMs = createdAtMs
        self.uidHintHex = uidHintHex
        self.schemaVersion = schemaVersion
    }

    public static func validate(_ registration: FlintNfcRegistration) -> FlintNfcValidationError? {
        if registration.schemaVersion != 2 { return .schemaUnsupported }
        if FlintNfcPayload.canonicaliseTokenHex(registration.tokenHex) == nil { return .tokenInvalid }
        if registration.alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .aliasEmpty }
        if FlintNfcPayload.scalarCount(registration.alias) > FlintNfcPayload.maxAliasScalars { return .aliasTooLong }
        if registration.alias.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return .aliasControlChars }
        if registration.targetGroupId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .targetEmpty }
        if registration.durationMinutes < 1 || registration.durationMinutes > 1440 { return .durationRange }
        if registration.breakLevel != .easy && registration.breakLevel != .harder { return .breakLevelInvalid }
        if let uidHintHex = registration.uidHintHex,
           uidHintHex.count % 2 != 0 || uidHintHex.count > 14 || !isHexLowerString(uidHintHex) {
            return .uidHintInvalid
        }
        return nil
    }

    private static func isHexLowerString(_ text: String) -> Bool {
        text.allSatisfy { character in
            let value = character.unicodeScalars.first?.value ?? 0
            return (value >= 0x30 && value <= 0x39) || (value >= 0x61 && value <= 0x66)
        }
    }
}

public enum FlintNfcValidationError: String, Equatable, Sendable {
    case tokenInvalid = "token_invalid"
    case aliasEmpty = "alias_empty"
    case aliasTooLong = "alias_too_long"
    case aliasControlChars = "alias_control_chars"
    case targetEmpty = "target_empty"
    case durationRange = "duration_range"
    case breakLevelInvalid = "break_level_invalid"
    case uidHintInvalid = "uid_hint_invalid"
    case schemaUnsupported = "schema_unsupported"
}

public enum FlintNfcRegistryError: Error, Equatable {
    case duplicateToken
    case invalidRecord
    case notFound
    case corrupt
}

// MARK: - Registry store (App Group UserDefaults)

public final class FlintNfcRegistry {

    public static let appGroupSuiteName = FlintGroupStore.appGroupID
    private static let storageKey = "flint.nfc.tags"

    private let suiteName: String
    private let defaults: UserDefaults

    public init?(suiteName: String = FlintNfcRegistry.appGroupSuiteName) {
        guard !suiteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.suiteName = suiteName
        self.defaults = defaults
    }

    public convenience init?() { self.init(suiteName: FlintNfcRegistry.appGroupSuiteName) }

    // MARK: Whole-document read (corrupt -> reject whole load, keep bytes)

    public func loadAll() throws -> [FlintNfcRegistration] {
        guard let data = defaults.data(forKey: FlintNfcRegistry.storageKey) else { return [] }
        return try Self.decode(data)
    }

    public func get(tokenHex: String?) throws -> FlintNfcRegistration? {
        let records = try loadAll()
        guard let key = FlintNfcPayload.canonicaliseTokenHex(tokenHex) else { return nil }
        return records.first { $0.tokenHex == key }
    }

    public func all() throws -> [FlintNfcRegistration] { try loadAll() }

    public func add(_ registration: FlintNfcRegistration) throws -> FlintNfcRegistryError? {
        if FlintNfcRegistration.validate(registration) != nil { throw FlintNfcRegistryError.invalidRecord }
        let key = FlintNfcPayload.canonicaliseTokenHex(registration.tokenHex) ?? ""
        let current = try loadAll()
        if current.contains(where: { $0.tokenHex == key }) { throw FlintNfcRegistryError.duplicateToken }
        var records = current
        records.append(registration)
        try write(records)
        return nil
    }

    public func reassign(tokenHex: String, replacement: FlintNfcRegistration) throws -> FlintNfcRegistryError? {
        let key = FlintNfcPayload.canonicaliseTokenHex(tokenHex) ?? ""
        // `var`, not `let`: Array is a value type and the replacement is assigned through the subscript.
        var current = try loadAll()
        guard let index = current.firstIndex(where: { $0.tokenHex == key }) else { throw FlintNfcRegistryError.notFound }
        if FlintNfcRegistration.validate(replacement) != nil { throw FlintNfcRegistryError.invalidRecord }
        current[index] = replacement
        try write(current)
        return nil
    }

    public func setEnabled(tokenHex: String, enabled: Bool) throws -> FlintNfcRegistryError? {
        let key = FlintNfcPayload.canonicaliseTokenHex(tokenHex) ?? ""
        // `var`, not `let`: the record's `enabled` field is mutated in place.
        var current = try loadAll()
        guard let index = current.firstIndex(where: { $0.tokenHex == key }) else { throw FlintNfcRegistryError.notFound }
        current[index].enabled = enabled
        try write(current)
        return nil
    }

    public func remove(tokenHex: String) -> Bool {
        let key = FlintNfcPayload.canonicaliseTokenHex(tokenHex) ?? ""
        let current = (try? loadAll()) ?? []
        let remaining = current.filter { $0.tokenHex != key }
        if remaining.count == current.count { return false }
        try? write(remaining)
        return true
    }

    public func clear() {
        defaults.removeObject(forKey: FlintNfcRegistry.storageKey)
    }

    // MARK: - JSON codec (schema 2 array; all-or-nothing on decode)

    private func write(_ records: [FlintNfcRegistration]) throws {
        let data = try JSONEncoder().encode(records)
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func decode(_ data: Data) throws -> [FlintNfcRegistration] {
        do {
            return try JSONDecoder().decode([FlintNfcRegistration].self, from: data)
        } catch {
            throw FlintNfcRegistryError.corrupt
        }
    }
}

// MARK: - Target resolution (D-20: count-based, never first-match)

public enum FlintNfcTargetResolution {
    case single(FlintAppGroup)
    case deleted
    case ambiguous
}

public enum FlintNfcTargetError {
    case missing
    case ambiguous
}

public enum FlintNfcTargetResolver {

    /// Count-based resolution over the saved app-group list. Zero matches -> deleted, more than
    /// one -> ambiguous (never first-match).
    public static func resolve(groups: [FlintAppGroup], targetGroupId: String) -> FlintNfcTargetResolution {
        if targetGroupId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .deleted }
        let matches = groups.filter { $0.id == targetGroupId }
        switch matches.count {
        case 0: return .deleted
        case 1: return .single(matches[0])
        default: return .ambiguous
        }
    }

    /// Registration / reassignment gate: refuse a target that is missing or not unique.
    public static func checkRegistrationTarget(groups: [FlintAppGroup], targetGroupId: String) -> FlintNfcTargetError? {
        switch resolve(groups: groups, targetGroupId: targetGroupId) {
        case .single: return nil
        case .deleted: return .missing
        case .ambiguous: return .ambiguous
        }
    }
}

// MARK: - Debounce (per token, 2 s, in-memory, monotonic now, no sliding window)

public final class FlintNfcDebounce {

    public let windowMs: Int64
    private var lastTap: [String: Int64] = [:]

    public init(windowMs: Int64) { self.windowMs = windowMs }

    public func isSuppressed(_ key: String, nowMs: Int64) -> Bool {
        guard let last = lastTap[key] else { return false }
        return nowMs - last < windowMs
    }

    public func record(_ key: String, nowMs: Int64) { lastTap[key] = nowMs }

    public func clear() { lastTap.removeAll() }
}

// MARK: - Typed trigger outcomes (mirror of Android `NfcTriggerOutcome`)

public enum FlintNfcTriggerOutcome: Equatable, Sendable {
    case started(String)
    case noOpUnknown
    case noOpDisabled
    case noOpDeletedTarget
    case noOpAmbiguousTarget
    case refusedEmptySelection
    case refusedMalformed
    case refusedDuplicateTap
    case refused(String)
}

public func FlintNfcTriggerOutcomeMessage(_ outcome: FlintNfcTriggerOutcome) -> String {
    switch outcome {
    case .started(let alias): return "Started \"\(alias)\"."
    case .noOpUnknown: return "This sticker isn't registered on this device."
    case .noOpDisabled: return "This tag is turned off. Enable it in NFC tags."
    case .noOpDeletedTarget: return "This tag points to a selection that no longer exists. Reassign or remove it."
    case .noOpAmbiguousTarget: return "Two selections share an identifier, so this tag can't run safely. Delete the duplicate."
    case .refusedEmptySelection: return "This tag's selection has no apps."
    case .refusedMalformed: return "Not a Flint tag."
    case .refusedDuplicateTap: return "This tap was already handled."
    case .refused(let message): return message
    }
}

// MARK: - Trigger coordinator (decision order: decode -> debounce -> lookup -> enabled -> target ->
//      empty selection -> start; never first-match, fail closed)

public final class FlintNfcTriggerCoordinator {

    public static let debounceWindowMs: Int64 = 2_000

    private let registry: FlintNfcRegistry
    private let groups: () -> [FlintAppGroup]
    private let session: FlintNfcSessionStartPort
    private let debounce: FlintNfcDebounce
    private let nowMs: () -> Int64
    private let inFlightLock = NSLock()
    private var inFlightTokens = Set<String>()

    public init(registry: FlintNfcRegistry, groups: @escaping () -> [FlintAppGroup],
                session: FlintNfcSessionStartPort, debounce: FlintNfcDebounce = FlintNfcDebounce(windowMs: FlintNfcTriggerCoordinator.debounceWindowMs),
                nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) * 1000 }) {
        self.registry = registry
        self.groups = groups
        self.session = session
        self.debounce = debounce
        self.nowMs = nowMs
    }

    public func handle(payload: Data?) -> FlintNfcTriggerOutcome {
        guard case .ok(let decoded) = FlintNfcPayload.decode(payload) else { return .refusedMalformed }
        let key = FlintNfcPayload.canonicalTokenHex(decoded.token) ?? ""
        // In-flight reservation: the decision suspends on storage and on the session engine, so
        // two callbacks for the same sticker could both pass a debounce check before either records.
        // The second concurrent tap is refused; the window is recorded only when a start is attempted.
        guard acquire(key) else { return .refusedDuplicateTap }
        defer { release(key) }
        return evaluate(key: key)
    }

    private func evaluate(key: String) -> FlintNfcTriggerOutcome {
        let now = nowMs()
        if debounce.isSuppressed(key, nowMs: now) { return .refusedDuplicateTap }

        let registration: FlintNfcRegistration?
        do { registration = try registry.get(tokenHex: key) } catch { return .noOpUnknown }
        guard let registration else { return .noOpUnknown }
        guard registration.enabled else { return .noOpDisabled }
        switch FlintNfcTargetResolver.resolve(groups: groups(), targetGroupId: registration.targetGroupId) {
        case .deleted:
            return .noOpDeletedTarget
        case .ambiguous:
            return .noOpAmbiguousTarget
        case .single(let group):
            if group.itemCount == 0 { return .refusedEmptySelection }
            // Record before starting: a refused start still counts as an attempt, so holding the
            // phone against the tag cannot hammer the safety gate.
            debounce.record(key, nowMs: now)
            switch session.start(groupId: registration.targetGroupId, alias: registration.alias,
                                 durationMinutes: registration.durationMinutes, breakLevel: registration.breakLevel) {
            case .started: return .started(registration.alias)
            case .refused(let message): return .refused(message)
            }
        }
    }

    private func acquire(_ key: String) -> Bool {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        if inFlightTokens.contains(key) { return false }
        inFlightTokens.insert(key)
        return true
    }

    private func release(_ key: String) {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        inFlightTokens.remove(key)
    }
}
