//
//  FlintMode.swift
//  FlintCore
//
//  S5.3E.1B.1 - Native iOS Mode domain model, built-in templates, and validation.
//  Model-only stage: no persistence, no UI, no session launcher, no NFC sidecar.
//

import Foundation

/// Kind of Mode. Built-ins are seeded from fixed templates; custom modes are user-owned.
public enum FlintModeKind: String, Codable, Equatable, Sendable, CaseIterable {
    case builtIn = "built_in"
    case custom = "custom"
}

/// Stable built-in template definition. Templates are data-only; seeding/persistence is a later stage.
public struct FlintModeTemplate: Equatable, Sendable {
    public let templateId: String
    public let modeId: String
    public let name: String
    public let defaultDurationMinutes: Int
    public let breakLevel: BreakLevel

    public init(
        templateId: String,
        modeId: String,
        name: String,
        defaultDurationMinutes: Int,
        breakLevel: BreakLevel = .easy
    ) {
        self.templateId = templateId
        self.modeId = modeId
        self.name = name
        self.defaultDurationMinutes = defaultDurationMinutes
        self.breakLevel = breakLevel
    }
}

/// Validation failures for a Mode. These represent invalid stored/model state, not missing configuration.
public enum FlintModeValidationError: String, Equatable, Sendable, CaseIterable {
    case idInvalid = "id_invalid"
    case reservedId = "reserved_id"
    case nameEmpty = "name_empty"
    case nameTooLong = "name_too_long"
    case nameControlChars = "name_control_chars"
    case durationRange = "duration_range"
    case durationStep = "duration_step"
    case breakLevelUnsupported = "break_level_unsupported"
    case appGroupIdInvalid = "app_group_id_invalid"
    case schemaUnsupported = "schema_unsupported"
    case kindTemplateMismatch = "kind_template_mismatch"
    case templateMissing = "template_missing"
    case templateInvalid = "template_invalid"
}

/// Readiness distinguishes configured-valid, setup-required, and invalid modes.
/// Missing appGroupId is setup-required, not invalid. Group existence is not checked here.
public enum FlintModeReadiness: Equatable, Sendable {
    case validConfigured
    case setupRequired
    case invalid([FlintModeValidationError])

    public var isValid: Bool {
        switch self {
        case .validConfigured, .setupRequired:
            return true
        case .invalid:
            return false
        }
    }

    public var isReadyToLaunch: Bool {
        if case .validConfigured = self { return true }
        return false
    }

    public var isSetupRequired: Bool {
        if case .setupRequired = self { return true }
        return false
    }
}

/// Native iOS Mode model. Stores a stable app-group reference only; no FamilyActivitySelection snapshot.
public struct FlintMode: Codable, Equatable, Sendable, Identifiable {
    public static let schemaVersionCurrent: Int = 1
    public static let maxNameScalars: Int = 40
    public static let minDurationMinutes: Int = 5
    public static let maxDurationMinutes: Int = 1440
    public static let durationStepMinutes: Int = 5
    public static let maxAppGroupIdScalars: Int = 128
    /// Intentional iOS divergence: custom IDs are strict `mode.custom.<lowercase-uuid>`.
    /// Android core-mode currently allows any non-blank, non-reserved custom ID.
    public static let customIdPrefix: String = "mode.custom."

    public let id: String
    public var name: String
    public var durationMinutes: Int
    /// Stable reference to an existing FlintAppGroup. Nil means saved-but-unconfigured (Setup Required).
    public var appGroupId: String?
    public var breakLevel: BreakLevel
    public let kind: FlintModeKind
    public let templateId: String?
    public let createdAtMs: Int64
    public var updatedAtMs: Int64
    public var schemaVersion: Int

    public init(
        id: String,
        name: String,
        durationMinutes: Int,
        appGroupId: String? = nil,
        breakLevel: BreakLevel = .easy,
        kind: FlintModeKind = .custom,
        templateId: String? = nil,
        createdAtMs: Int64 = 0,
        updatedAtMs: Int64 = 0,
        schemaVersion: Int = schemaVersionCurrent
    ) {
        self.id = id
        self.name = name
        self.durationMinutes = durationMinutes
        self.appGroupId = appGroupId
        self.breakLevel = breakLevel
        self.kind = kind
        self.templateId = templateId
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
        self.schemaVersion = schemaVersion
    }

    /// Stable built-in IDs aligned with Android core-mode source of truth.
    public enum BuiltInID {
        public static let study = "mode_study"
        public static let work = "mode_work"
        public static let gym = "mode_gym"
        public static let sleep = "mode_sleep"
        public static let reading = "mode_reading"
        public static let digitalDetox = "mode_detox"

        public static let all: [String] = [study, work, gym, sleep, reading, digitalDetox]
    }

    /// Six built-in templates. Blocklist semantics; allowlist deferred. No app group seeded.
    public static let builtInTemplates: [FlintModeTemplate] = [
        FlintModeTemplate(templateId: "study", modeId: BuiltInID.study, name: "Study", defaultDurationMinutes: 120),
        FlintModeTemplate(templateId: "work", modeId: BuiltInID.work, name: "Work", defaultDurationMinutes: 90),
        FlintModeTemplate(templateId: "gym", modeId: BuiltInID.gym, name: "Gym", defaultDurationMinutes: 60),
        FlintModeTemplate(templateId: "sleep", modeId: BuiltInID.sleep, name: "Sleep", defaultDurationMinutes: 480),
        FlintModeTemplate(templateId: "reading", modeId: BuiltInID.reading, name: "Reading", defaultDurationMinutes: 45),
        FlintModeTemplate(templateId: "detox", modeId: BuiltInID.digitalDetox, name: "Digital Detox", defaultDurationMinutes: 120),
    ]

    public static func builtInTemplate(forModeId modeId: String) -> FlintModeTemplate? {
        builtInTemplates.first(where: { $0.modeId == modeId })
    }

    public static func builtInTemplate(forTemplateId templateId: String) -> FlintModeTemplate? {
        builtInTemplates.first(where: { $0.templateId == templateId })
    }

    /// Generates a stable, unique custom Mode ID. IDs are generated once and never reused.
    public static func generateCustomId(uuid: UUID = UUID()) -> String {
        customIdPrefix + uuid.uuidString.lowercased()
    }

    /// Creates a built-in Mode from a template. No app group is assigned by default.
    public static func makeBuiltIn(from template: FlintModeTemplate, nowMs: Int64 = 0) -> FlintMode {
        FlintMode(
            id: template.modeId,
            name: template.name,
            durationMinutes: template.defaultDurationMinutes,
            appGroupId: nil,
            breakLevel: template.breakLevel,
            kind: .builtIn,
            templateId: template.templateId,
            createdAtMs: nowMs,
            updatedAtMs: nowMs,
            schemaVersion: schemaVersionCurrent
        )
    }

    /// Readiness validation. Distinguishes valid-configured, setup-required, and invalid.
    /// Group existence is intentionally not checked at model-only validation.
    public func readiness() -> FlintModeReadiness {
        let errors = Self.validationErrors(for: self)
        if !errors.isEmpty {
            return .invalid(errors)
        }
        if Self.isMissingAppGroup(appGroupId) {
            return .setupRequired
        }
        return .validConfigured
    }

    public func validationErrors() -> [FlintModeValidationError] {
        Self.validationErrors(for: self)
    }

    public static func validationErrors(for mode: FlintMode) -> [FlintModeValidationError] {
        var errors: [FlintModeValidationError] = []

        if mode.schemaVersion != schemaVersionCurrent {
            errors.append(.schemaUnsupported)
        }

        if let idError = idValidationError(id: mode.id, kind: mode.kind) {
            errors.append(idError)
        }

        if let nameError = nameValidationError(mode.name) {
            errors.append(nameError)
        }

        if let durationError = durationValidationError(mode.durationMinutes) {
            errors.append(durationError)
        }

        if let breakLevelError = breakLevelValidationError(mode.breakLevel) {
            errors.append(breakLevelError)
        }

        if let groupError = appGroupIdValidationError(mode.appGroupId) {
            errors.append(groupError)
        }

        if let templateError = templateValidationError(kind: mode.kind, id: mode.id, templateId: mode.templateId) {
            errors.append(templateError)
        }

        return deduplicated(errors)
    }

    public static func idValidationError(id: String, kind: FlintModeKind) -> FlintModeValidationError? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed != id {
            return .idInvalid
        }
        if containsControlChars(id) {
            return .idInvalid
        }
        if scalarCount(id) > 128 {
            return .idInvalid
        }

        let isBuiltInId = BuiltInID.all.contains(id)
        switch kind {
        case .custom:
            if isBuiltInId { return .reservedId }
            if !isValidCustomId(id) { return .idInvalid }
        case .builtIn:
            if !isBuiltInId { return .idInvalid }
        }
        return nil
    }

    public static func nameValidationError(_ name: String) -> FlintModeValidationError? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .nameEmpty
        }
        if scalarCount(name) > maxNameScalars {
            return .nameTooLong
        }
        if containsControlChars(name) {
            return .nameControlChars
        }
        return nil
    }

    public static func durationValidationError(_ durationMinutes: Int) -> FlintModeValidationError? {
        if durationMinutes < minDurationMinutes || durationMinutes > maxDurationMinutes {
            return .durationRange
        }
        if durationMinutes % durationStepMinutes != 0 {
            return .durationStep
        }
        return nil
    }

    public static func breakLevelValidationError(_ breakLevel: BreakLevel) -> FlintModeValidationError? {
        switch breakLevel {
        case .easy, .harder:
            return nil
        case .hardcore:
            return .breakLevelUnsupported
        }
    }

    /// Syntactic appGroupId validation only. Nil/blank is not invalid; it means Setup Required.
    /// Existence of the referenced FlintAppGroup is checked by future store/launcher integration.
    public static func appGroupIdValidationError(_ appGroupId: String?) -> FlintModeValidationError? {
        guard let appGroupId else { return nil }
        let trimmed = appGroupId.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .appGroupIdInvalid
        }
        if trimmed != appGroupId {
            return .appGroupIdInvalid
        }
        if containsControlChars(appGroupId) {
            return .appGroupIdInvalid
        }
        if appGroupId.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return .appGroupIdInvalid
        }
        if scalarCount(appGroupId) > maxAppGroupIdScalars {
            return .appGroupIdInvalid
        }
        return nil
    }

    public static func templateValidationError(kind: FlintModeKind, id: String, templateId: String?) -> FlintModeValidationError? {
        switch kind {
        case .builtIn:
            guard let templateId else { return .templateMissing }
            guard let template = builtInTemplate(forTemplateId: templateId) else { return .templateInvalid }
            if template.modeId != id { return .templateInvalid }
            return nil
        case .custom:
            if BuiltInID.all.contains(id) { return .reservedId }
            guard let templateId else { return nil }
            if templateId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .templateInvalid
            }
            if builtInTemplate(forTemplateId: templateId) == nil {
                // Unknown non-empty templateId is allowed as provenance only when syntactically sane.
                if containsControlChars(templateId) || scalarCount(templateId) > 128 {
                    return .templateInvalid
                }
                return nil
            }
            // Android-aligned: custom mode may reference a known built-in template ID as provenance.
            // It must still have a custom ID and kind == .custom.
            return nil
        }
    }

    public static func isMissingAppGroup(_ appGroupId: String?) -> Bool {
        guard let appGroupId else { return true }
        return appGroupId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func isValidCustomId(_ id: String) -> Bool {
        guard id.hasPrefix(customIdPrefix) else { return false }
        let suffix = String(id.dropFirst(customIdPrefix.count))
        guard let uuid = UUID(uuidString: suffix) else { return false }
        return uuid.uuidString.lowercased() == suffix
    }

    public static func scalarCount(_ text: String) -> Int {
        text.unicodeScalars.count
    }

    public static func containsControlChars(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F
        }
    }

    private static func deduplicated(_ errors: [FlintModeValidationError]) -> [FlintModeValidationError] {
        var seen = Set<FlintModeValidationError>()
        var result: [FlintModeValidationError] = []
        for error in errors where seen.insert(error).inserted {
            result.append(error)
        }
        return result
    }
}
