#if canImport(AppIntents) && canImport(FamilyControls)
import AppIntents
import FlintCore

/// A saved app/site preset (`FlintAppGroup`) surfaced to iOS's Focus settings UI so the user can
/// pick *which* preset a Focus blocks. Only `id` + `name` cross the AppIntents boundary; the opaque
/// FamilyControls selection is re-resolved from the id at block time (see `FocusFilterController`),
/// because tokens aren't representable as intent parameters.
struct FlintAppGroupEntity: AppEntity, Identifiable {
    let id: String
    let name: String

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    init(_ group: FlintAppGroup) {
        self.init(id: group.id, name: group.name)
    }

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Preset"

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    static var defaultQuery = FlintAppGroupQuery()
}

/// Feeds the preset picker from the saved app groups in the shared App Group. Read-only — the user
/// creates presets in Block Now; here they only choose among them.
enum FlintAppGroupQueryError: LocalizedError, Equatable {
    case unavailable
    case missingGroup

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Flint couldn’t read your saved app groups right now. Open Flint to check."
        case .missingGroup:
            return "The chosen app group is no longer available. Pick another group in Flint or update this shortcut."
        }
    }
}

/// Feeds the preset picker from the saved app groups in the shared App Group. Read-only — the user
/// creates presets in Start focus; here they only choose among them.
struct FlintAppGroupQuery: EntityQuery {
    private let loadGroups: @Sendable () -> [FlintAppGroup]?

    init() {
        self.loadGroups = { FlintSavedGroupReader.loadIfAvailable() }
    }

    init(loadGroups: @escaping @Sendable () -> [FlintAppGroup]?) {
        self.loadGroups = loadGroups
    }

    func entities(for identifiers: [String]) async throws -> [FlintAppGroupEntity] {
        let groups = try savedGroups()
        var resolved: [FlintAppGroupEntity] = []
        resolved.reserveCapacity(identifiers.count)
        for id in identifiers {
            guard let group = groups.first(where: { $0.id == id }) else {
                throw FlintAppGroupQueryError.missingGroup
            }
            resolved.append(FlintAppGroupEntity(group))
        }
        return resolved
    }

    func suggestedEntities() async throws -> [FlintAppGroupEntity] {
        try savedGroups().map(FlintAppGroupEntity.init)
    }

    private func savedGroups() throws -> [FlintAppGroup] {
        guard let groups = loadGroups() else {
            throw FlintAppGroupQueryError.unavailable
        }
        return groups
    }
}

/// AppIntents-facing mirror of `BreakLevel`. `BreakLevel` lives in FlintCore (shared with the
/// extensions) and can't adopt `AppEnum` there, so this enum carries the same cases for the Focus
/// settings picker and converts both ways.
enum FocusFilterBreakLevel: String, AppEnum {
    case easy
    case harder
    case hardcore

    init(_ level: BreakLevel) {
        self = FocusFilterBreakLevel(rawValue: level.rawValue) ?? .easy
    }

    var breakLevel: BreakLevel { BreakLevel(rawValue: rawValue) ?? .easy }

    /// Short label for the filter summary line.
    var label: String {
        switch self {
        case .easy: return "Easy to stop"
        case .harder: return "Harder to stop"
        case .hardcore: return "Hardcore"
        }
    }

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Strictness"

    static var caseDisplayRepresentations: [FocusFilterBreakLevel: DisplayRepresentation] = [
        .easy: DisplayRepresentation(title: "Easy", subtitle: "Stop anytime"),
        .harder: DisplayRepresentation(title: "Harder", subtitle: "A speed bump before you stop"),
        .hardcore: DisplayRepresentation(title: "Hardcore", subtitle: "Runs until the set end unless you use Emergency Pass."),
    ]
}
#endif
