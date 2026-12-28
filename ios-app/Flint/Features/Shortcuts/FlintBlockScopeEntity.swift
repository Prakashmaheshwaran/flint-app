#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import AppIntents
import FamilyControls
import FlintCore
import Foundation

/// Keep opaque selections out of the Shortcut. Resolve the latest list on each run.
struct FlintBlockScopeEntity: AppEntity {
    let id: String
    let name: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Block List"
    static var defaultQuery = FlintBlockScopeQuery()

    var displayRepresentation: DisplayRepresentation {
        if id.hasPrefix("schedule:") {
            return DisplayRepresentation(title: "\(name)", subtitle: "Schedule")
        }
        return DisplayRepresentation(title: "\(name)", subtitle: "App Group")
    }
}

struct FlintBlockScopeQuery: EntityQuery {
    func suggestedEntities() async throws -> [FlintBlockScopeEntity] {
        try FlintBlockScopeResolver.live.choicesOrThrow()
    }

    func entities(for identifiers: [String]) async throws -> [FlintBlockScopeEntity] {
        let choices = try FlintBlockScopeResolver.live.choicesOrThrow()
        return try identifiers.map { id in
            guard let choice = choices.first(where: { $0.id == id }) else {
                throw FlintBlockScopeResolver.ScopeError.unavailable
            }
            return choice
        }
    }
}

struct FlintBlockScopeResolver {
    struct Scope {
        let name: String
        let selection: FamilyActivitySelection
    }

    enum ScopeError: LocalizedError {
        case unavailable
        case allowList

        var errorDescription: String? {
            switch self {
            case .unavailable: return "This saved list is unavailable. Choose another list in Shortcuts."
            case .allowList: return "Choose a block list. Allow-list schedules can’t be used for this action."
            }
        }
    }

    let schedules: () -> [FlintScheduleRule]?
    let groups: () -> [FlintAppGroup]?
    let fallback: () -> FamilyActivitySelection?

    init(
        schedules: @escaping () -> [FlintScheduleRule]?,
        groups: @escaping () -> [FlintAppGroup]?,
        fallback: @escaping () -> FamilyActivitySelection?
    ) {
        self.schedules = schedules
        self.groups = groups
        self.fallback = fallback
    }

    static var live: Self {
        Self(schedules: { FlintSchedulesController().rulesIfAvailable() },
             groups: { FlintSavedGroupReader.loadIfAvailable() },
             fallback: { FlintGroupStore()?.loadSelection() })
    }

    func choices() -> [FlintBlockScopeEntity] {
        let rules = (schedules() ?? []).filter { !$0.allowListMode }
        return rules.map { FlintBlockScopeEntity(id: "schedule:" + $0.id, name: $0.name) }
            + (groups() ?? []).map { FlintBlockScopeEntity(id: "group:" + $0.id, name: $0.name) }
    }

    func choicesOrThrow() throws -> [FlintBlockScopeEntity] {
        let loadedSchedules = schedules()
        let loadedGroups = groups()
        if loadedSchedules == nil && loadedGroups == nil {
            throw ScopeError.unavailable
        }
        let rules = (loadedSchedules ?? []).filter { !$0.allowListMode }
        let savedGroups = loadedGroups ?? []
        return rules.map { FlintBlockScopeEntity(id: "schedule:" + $0.id, name: $0.name) }
            + savedGroups.map { FlintBlockScopeEntity(id: "group:" + $0.id, name: $0.name) }
    }

    func resolve(_ id: String?) throws -> Scope {
        let scope: Scope
        if let id {
            if id.hasPrefix("schedule:") {
                guard let loadedSchedules = schedules(),
                      let rule = loadedSchedules.first(where: { "schedule:" + $0.id == id }) else {
                    throw ScopeError.unavailable
                }
                guard !rule.allowListMode else { throw ScopeError.allowList }
                scope = Scope(name: rule.name, selection: rule.selection)
            } else if id.hasPrefix("group:") {
                guard let loadedGroups = groups(),
                      let group = loadedGroups.first(where: { "group:" + $0.id == id }) else {
                    throw ScopeError.unavailable
                }
                scope = Scope(name: group.name, selection: group.selection)
            } else {
                throw ScopeError.unavailable
            }
        } else {
            guard let selection = fallback() else { throw FlintDelayedBlockError.emptySelection }
            scope = Scope(name: "Last selection", selection: selection)
        }
        let selection = scope.selection
        guard !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty
                || !selection.webDomainTokens.isEmpty else { throw FlintDelayedBlockError.emptySelection }
        return scope
    }
}
#endif
